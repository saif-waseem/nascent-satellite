import { versions } from './service.ts';
import {firebaseIdentity,firestoreClient,staffDatabase} from '../buyer-account/service.ts';
const read=firestoreClient(async()=>atob(Deno.env.get('GD_POS_FIREBASE_SA_B64')!));
const key=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
Deno.serve(req=>versions(req,{
 owner:Deno.env.get('GD_SUPER_ADMIN_UID'),
 identity:firebaseIdentity,
 async admin(uid,tenant){
   const res=await read(staffDatabase+'/gd_access/'+encodeURIComponent(uid));
   if(!res.ok)return false;
   const f=(await res.json()).fields;
   return f?.tenantId?.stringValue===tenant && f?.role?.stringValue==='admin' &&
      f?.enabled?.booleanValue===true && Date.parse(f?.expiresAt?.timestampValue)>Date.now();
 },
 async rpc(name,args){
   const r=await fetch(Deno.env.get('SUPABASE_URL')+'/rest/v1/rpc/'+name,{
     method:'POST',headers:{apikey:key,Authorization:'Bearer '+key,'content-type':'application/json'},
     body:JSON.stringify(args)
   });
   if(!r.ok)throw Error('unavailable');
   return r.json();
 }
}));
