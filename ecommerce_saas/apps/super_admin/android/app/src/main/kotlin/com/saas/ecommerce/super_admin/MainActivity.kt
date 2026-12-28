package com.saas.ecommerce.super_admin

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.*
import com.google.android.gms.tasks.Tasks
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.auth.FirebaseAuth
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.net.URL
import java.util.concurrent.TimeUnit
import javax.net.ssl.HttpsURLConnection

private const val CHANNEL = "gd_owner_faults"
private const val JOB = "gd.health.periodic"
private const val OPEN = "gd.health.open"
private fun Context.store() = getSharedPreferences("gd.health.v1", Context.MODE_PRIVATE)
private fun Context.enabled(): Boolean {
    val manager = NotificationManagerCompat.from(this)
    return manager.areNotificationsEnabled() && (Build.VERSION.SDK_INT < 26 ||
        manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE)
}

class MainActivity : FlutterActivity() {
    private var bridge: MethodChannel? = null
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.action == OPEN) bridge?.invokeMethod("open", null)
    }
    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        bridge = MethodChannel(engine.dartExecutor.binaryMessenger, "gd/health")
        bridge!!.setMethodCallHandler { call, result ->
            try {
                when(call.method) {
                    "setup" -> {
                        if(Build.VERSION.SDK_INT >= 26) {
                            getSystemService(NotificationManager::class.java).createNotificationChannel(
                                NotificationChannel(CHANNEL,"أعطال التطبيقات",NotificationManager.IMPORTANCE_HIGH))
                        }
                        val prefs = store()
                        val id = call.argument<String>("uid")!!
                        val edit = prefs.edit()
                        if(prefs.getString("uid", null) != id) {
                            NotificationManagerCompat.from(this).cancel(713)
                            edit.clear().putString("last",call.argument<String>("last"))
                        }
                        for(k in listOf("uid","appId","apiKey","projectId","publishable","bucket","sender")) edit.putString(k,call.argument<String>(k)!!)
                        edit.apply()
                        val job = PeriodicWorkRequest.Builder(HealthWorker::class.java,15,TimeUnit.MINUTES)
                            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                            .build()
                        WorkManager.getInstance(this).enqueueUniquePeriodicWork(JOB,ExistingPeriodicWorkPolicy.KEEP,job)
                        if(Build.VERSION.SDK_INT >= 33 && !enabled() && !prefs.getBoolean("asked",false)){
                            prefs.edit().putBoolean("asked",true).apply()
                            requestPermissions(arrayOf("android.permission.POST_NOTIFICATIONS"),712)
                        }
                        result.success(enabled())
                    }
                    "consume" -> {
                        val open = intent.action == OPEN
                        if(open) intent.action = Intent.ACTION_MAIN
                        result.success(open)
                    }
                    "read" -> {
                        val last = call.argument<String>("last")!!
                        val prefs = store()
                        if(last >= (prefs.getString("last","") ?: "")) {
                            prefs.edit().putString("last",last).apply()
                            NotificationManagerCompat.from(this).cancel(713)
                        }
                        result.success(null)
                    }
                    "enabled" -> result.success(enabled())
                    "settings" -> {
                        startActivity(if(Build.VERSION.SDK_INT >= 26)
                          Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE,packageName)
                        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,android.net.Uri.parse("package:"+packageName)))
                        result.success(null)
                    }
                    "test" -> {
                        val job = OneTimeWorkRequest.Builder(HealthWorker::class.java)
                            .setInputData(Data.Builder().putBoolean("test",true).build())
                            .setInitialDelay(30,TimeUnit.SECONDS)
                            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
                        WorkManager.getInstance(this).enqueueUniqueWork("gd.health.test",ExistingWorkPolicy.REPLACE,job)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch(e:Exception) { result.error("health","تعذّر تشغيل الإشعارات",null) }
        }
    }
}

class HealthWorker(private val ctx:Context, params: WorkerParameters):Worker(ctx,params) {
    private val prefs = ctx.store()
    private fun field(k:String) = requireNotNull(prefs.getString(k,null))
    private fun load():JSONArray {
        val app = try { FirebaseApp.getInstance() } catch(_:IllegalStateException) {
            FirebaseApp.initializeApp(ctx,FirebaseOptions.Builder().setApplicationId(field("appId"))
                .setApiKey(field("apiKey")).setProjectId(field("projectId")).setStorageBucket(field("bucket")).setGcmSenderId(field("sender")).build())
        }
        val user = FirebaseAuth.getInstance(app).currentUser ?: error("session")
        check(user.uid == field("uid"))
        val token = Tasks.await(user.getIdToken(false),20,TimeUnit.SECONDS).token ?: error("auth")
        val c = URL("https://axcdhxubqzbzjpbhyvvf.supabase.co/functions/v1/app-health").openConnection() as HttpsURLConnection
        try {
            c.instanceFollowRedirects=false
            c.connectTimeout=12000
            c.readTimeout=12000
            c.requestMethod="POST"
            c.setRequestProperty("Content-Type","application/json")
            c.setRequestProperty("apikey",field("publishable"))
            c.setRequestProperty("x-firebase-token",token)
            c.doOutput=true
            val body=JSONObject().put("action","list").toString().toByteArray()
            c.setFixedLengthStreamingMode(body.size)
            c.outputStream.use{it.write(body)}
            check(c.responseCode==200)
            return JSONArray(c.inputStream.bufferedReader().use{it.readText()})
        } finally { c.disconnect() }
    }
    @android.annotation.SuppressLint("MissingPermission")
    override fun doWork(): Result {
        val test=inputData.getBoolean("test",false)
        if(!ctx.enabled())return Result.success()
        return try {
            val owner=field("uid")
            val rows=load()
            val last=prefs.getString("last","") ?: ""
            val fresh=(0 until rows.length()).map{rows.getJSONObject(it)}
                .filter{it.getString("last_seen")>last && it.optString("app")!="test"}
            if(!test && fresh.isEmpty())return Result.success()
            val title = if(test)"اختبار تنبيهات سوبر أدمن" else "تنبيه أعطال التطبيقات"
            val message=if(test)"نجح الاتصال واستلام التنبيهات في الخلفية" else {
                val row=fresh.first()
                val app=when(row.optString("app")){
                    "pos"->"الكاشير"; "cars"->"عقود السيارات"; "admin"->"الأدمن"; "super"->"سوبر أدمن"; "store"->"المتجر"; else->"التطبيق"
                }
                val issue=when(row.optString("category")){
                    "sync"->"خلل في المزامنة"; "license"->"خطأ ترخيص"; "save"->"خطأ حفظ"; "startup"->"خطأ بدء التشغيل"; "framework"->"خطأ واجهة"; else->"خطأ غير معالج"
                }
                "$app · $issue" + (if(fresh.size>1)" • وبلاغات أخرى" else "")
            }
            val open=PendingIntent.getActivity(ctx,713,Intent(ctx,MainActivity::class.java)
                .setAction(OPEN).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val n=NotificationCompat.Builder(ctx,CHANNEL).setSmallIcon(R.drawable.ic_fault)
                .setContentTitle(title).setContentText(message).setContentIntent(open)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).setAutoCancel(true)
                .setPriority(NotificationCompat.PRIORITY_HIGH).build()
            if(!ctx.enabled() || isStopped || prefs.getString("uid",null)!=owner ||
                FirebaseAuth.getInstance().currentUser?.uid!=owner)return Result.success()
            NotificationManagerCompat.from(ctx).notify(if(test)714 else 713,n)
            if(!test)prefs.edit().putString("last",fresh.first().getString("last_seen")).commit()
            Result.success()
        } catch(_:Exception) { if(runAttemptCount<2)Result.retry() else Result.failure() }
    }
}
