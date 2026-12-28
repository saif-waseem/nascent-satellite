package art.gd.orders

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.*
import com.google.android.gms.tasks.Tasks
import com.google.firebase.Timestamp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.Source
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

private const val JOB="gd.order.check"
private const val CHANNEL="gd_order_changes"
private const val ALERT=841
private fun Context.settings()=getSharedPreferences("gd.orders",Context.MODE_PRIVATE)
private fun Context.active(tenant:String,buyer:String):Boolean{
    val session=getSharedPreferences("FlutterSharedPreferences",Context.MODE_PRIVATE)
    if(buyer.isEmpty())return session.getString("flutter.tenant_id",null)==tenant &&
        session.getString("flutter.orders_verified",null)==tenant
    val phone=session.getString("flutter.user_phone",null)?:return false
    return tenant+"_"+phone==buyer
}
object OrderChannel{
    fun attach(a:Activity,messenger:BinaryMessenger,admin:Boolean){
        MethodChannel(messenger,"gd/orders").setMethodCallHandler{call,result->
            try{
                val p=a.settings()
                val tenant=call.argument<String>("tenant")?:""
                val buyer=call.argument<String>("buyer")?:""
                val field=call.argument<String>("field")?:""
                val uid=FirebaseAuth.getInstance().currentUser?.uid
                val job=WorkManager.getInstance(a)
                if(call.method!="watch" || uid==null || tenant.isBlank() || admin!=buyer.isEmpty() ||
                   !field.matches(Regex("gd[ab][0-9a-f]{64}")) || !a.active(tenant,buyer)){
                    p.edit().clear().apply()
                    job.cancelUniqueWork(JOB)
                    NotificationManagerCompat.from(a).cancel(ALERT)
                    result.success(call.method=="clear")
                    return@setMethodCallHandler
                }else{
                    val changed=field!=p.getString("field",null)||uid!=p.getString("uid",null)
                    if(changed){
                        NotificationManagerCompat.from(a).cancel(ALERT)
                        val now=Timestamp.now()
                        p.edit().clear().putString("tenant",tenant).putString("buyer",buyer)
                            .putString("uid",uid).putString("field",field)
                            .putLong("sec",now.seconds).putInt("nano",now.nanoseconds).apply()
                    }
                    if(Build.VERSION.SDK_INT>=26)a.getSystemService(NotificationManager::class.java)
                        .createNotificationChannel(NotificationChannel(CHANNEL,if(admin)"طلبات جديدة" else "حالة طلباتي",NotificationManager.IMPORTANCE_HIGH))
                    val jobRequest=PeriodicWorkRequest.Builder(OrderWorker::class.java,15,TimeUnit.MINUTES)
                       .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
                    job.enqueueUniquePeriodicWork(JOB,if(changed)ExistingPeriodicWorkPolicy.CANCEL_AND_REENQUEUE else ExistingPeriodicWorkPolicy.KEEP,jobRequest)
                }
                result.success(true)
            }catch(_:Exception){result.error("orders","تعذّر جدولة الإشعارات",null)}
        }
    }
}
class OrderWorker(private val ctx:Context,params: WorkerParameters):Worker(ctx,params){
    @android.annotation.SuppressLint("MissingPermission")
    override fun doWork():Result{
        val prefs=ctx.settings()
        val field=prefs.getString("field",null)?:return Result.success()
        val tenant=prefs.getString("tenant",null)?:return Result.success()
        val buyer=prefs.getString("buyer",null)?:return Result.success()
        val uid=prefs.getString("uid",null)?:return Result.success()
        val admin=buyer.isEmpty()
        fun valid()=prefs.getString("field",null)==field && prefs.getString("uid",null)==uid &&
            ctx.active(tenant,buyer) && FirebaseAuth.getInstance().currentUser?.uid==uid && !isStopped
        return try{
            val manager=NotificationManagerCompat.from(ctx)
            if(!valid()||!manager.areNotificationsEnabled())return Result.success()
            if(Build.VERSION.SDK_INT>=26 && manager.getNotificationChannel(CHANNEL)?.importance==NotificationManager.IMPORTANCE_NONE)return Result.success()
            val db=FirebaseFirestore.getInstance()
            val cursor=Timestamp(prefs.getLong("sec",0),prefs.getInt("nano",0))
            val timestamp=if(admin)"gdOrderCreatedAt" else "gdOrderStatusAt"
            val tenantOrders=db.collection("orders").whereEqualTo("tenantId",tenant)
            val allowed=if(admin)tenantOrders else tenantOrders.whereEqualTo("userId",buyer)
            val snapshot=Tasks.await(allowed.whereGreaterThan(timestamp,cursor)
                .orderBy(timestamp,com.google.firebase.firestore.Query.Direction.DESCENDING)
                .limit(20).get(Source.SERVER),25,TimeUnit.SECONDS)
            if(snapshot.isEmpty)return Result.success()
            val profile=Tasks.await(db.collection(if(admin)"tenants" else "users").document(if(admin)tenant else buyer)
                .get(Source.SERVER),20,TimeUnit.SECONDS)
            if(!profile.exists()||!valid())return Result.success()
            if(admin && profile.getBoolean("isActive")!=true)return Result.success()
            if(!admin && (profile.getString("accountState")=="pendingDeletion" ||
                (profile.getString("identityUid")?.let{it!=uid}==true)))return Result.success()
            val rows=snapshot.documents.filter{it.getString("tenantId")==tenant &&
                (if(admin)it.getBoolean("isHiddenForAdmin")!=true else it.getString("userId")==buyer && it.getBoolean("isHiddenForUser")!=true)}
            val last=snapshot.documents.first().getTimestamp(timestamp)?:return Result.success()
            if(rows.isNotEmpty()){
                val first=rows.first()
                val status=when(first.getString("status")?.lowercase()){
                    "cancelled"->"أُلغي طلبك"
                    "completed"->"اكتمل طلبك"
                    else->when(first.getString("tracking")?.lowercase()){
                        "delivered"->"تم تسليم طلبك"
                        "shipped"->"تم شحن طلبك"
                        "processing","preparing"->"يجري تجهيز طلبك"
                        "pending"->"طلبك قيد الانتظار"
                        else->"تغيّرت حالة طلبك"
                    }
                }
                val title=if(admin)"وصل طلب جديد" else status
                val body=if(rows.size>1)"توجد عدة تحديثات. افتح الطلبات للاطلاع عليها." else "افتح الطلبات للاطلاع على التفاصيل"
                val intent=ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?:return Result.failure()
                val pending=PendingIntent.getActivity(ctx,ALERT,intent,PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                val note=NotificationCompat.Builder(ctx,CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_info)
                    .setContentTitle(title).setContentText(body).setAutoCancel(true).setContentIntent(pending)
                    .setPriority(NotificationCompat.PRIORITY_HIGH).setVisibility(NotificationCompat.VISIBILITY_PRIVATE).build()
                if(!valid())return Result.success()
                manager.notify(ALERT,note)
            }
            if(valid())prefs.edit().putLong("sec",last.seconds).putInt("nano",last.nanoseconds).commit()
            Result.success()
        }catch(_:Exception){if(runAttemptCount<2)Result.retry()else Result.failure()}
    }
}
