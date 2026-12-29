const url=Deno.env.get('SUPABASE_URL')!;
const role=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const owner=Deno.env.get('GD_SUPER_ADMIN_UID');
const firebaseKey='AIzaSyCjmGWBANCyPt3sFF6L7Cxp1N1I_w_E5Ws';
const response=(status:number,value:unknown)=>Response.json(value,{status,headers:{'Cache-Control':'no-store'}});
async function digest(value:string){
  const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value));
  return Array.from(new Uint8Array(bytes),x=>x.toString(16).padStart(2,'0')).join('');
}
class TransferConflict extends Error {}
async function rpc(name:string,body:unknown){
  const r=await fetch(url+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:role,Authorization:'Bearer '+role,'content-type':'application/json'},body:JSON.stringify(body)});
  if(!r.ok){
    if(name==='gd_set_plan' && r.status===400){
      const detail=await r.json().catch(()=>null);
      if(detail?.code==='P0001'){
        if(detail.message==='Pending transfer')throw new TransferConflict('pending_transfer');
        if(detail.message==='Transfer required')throw new TransferConflict('transfer_required');
      }
    }
    console.error('license.rpc',{operation:name,status:r.status});
    throw Error('Licensing database unavailable');
  }
  const text=await r.text();return text?JSON.parse(text):null;
}
Deno.serve(async req=>{
  if(req.method!=='POST')return response(405,{error:'POST required'});
  try{
    const d=await req.json().catch(()=>null);
    if(!d || typeof d!=='object')return response(400,{error:'Invalid request'});
    if(typeof d.tenant!=='string'||!d.tenant.length||d.tenant.length>150||!['pos','cars'].includes(d.module))return response(400,{error:'Invalid subscription'});
    const base={p_tenant:d.tenant,p_module:d.module};
    const code=typeof d.code==='string'?d.code.trim().toUpperCase():'';
    if(code.length>128)return response(400,{error:'Invalid code'});
    const codeHash=async()=>code?await rpc('gd_activation_digest',{...base,p_code:code}):null;
    if(d.action==='configure'||d.action==='manageTransfer'){
      const token=req.headers.get('x-firebase-token');
      if(!token)return response(403,{error:'Super admin required'});
      const identity=await fetch('https://identitytoolkit.googleapis.com/v1/accounts:lookup?key='+firebaseKey,
        {method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({idToken:token})});
      if(identity.status===429 || identity.status>=500){
        console.error('license.identity',{status:identity.status});
        return response(503,{error:'Identity service unavailable'});
      }
      const user=identity.ok?(await identity.json()).users?.[0]:null;
      if(!user?.localId||user.disabled||(owner ? user.localId!==owner : await rpc('gd_is_license_owner',{p_uid:user.localId})!==true))return response(403,{error:'Super admin required'});
      if(d.action==='manageTransfer'){
        if(!['status','begin','cancel','waive','assign','archives','download'].includes(d.op))return response(400,{error:'Invalid operation'});
        return response(200,await rpc('gd_transfer',{...base,p_device_hash:null,p_input:d}));
      }
      const hash=await codeHash();
      if(!['A','B','C_MONTHLY','D'].includes(d.tier)||!Number.isInteger(d.capacity)||(d.capacity<1&&d.capacity!==-1)||typeof d.active!=='boolean'||(d.active&&!hash))return response(400,{error:'Invalid plan'});
      await rpc('gd_set_plan',{...base,p_tier:d.tier,p_capacity:d.capacity,p_active:d.active,p_expiry:d.expiry??null,p_code_hash:hash??''});
      return response(200,{saved:true});
    }
    if(!['seat','transfer'].includes(d.action)||!/^([a-f0-9]{64})$/.test(d.device??''))return response(400,{error:'Invalid device'});
    const deviceHash=await digest(d.device);
    if(d.action==='transfer'){
      if(!['status','ready','select','progress','attention','part','read','finish'].includes(d.op))return response(400,{error:'Invalid operation'});
      return response(200,await rpc('gd_transfer',{...base,p_device_hash:deviceHash,p_input:d}));
    }
    const hash=await codeHash();
    const decision=await rpc('gd_device_seat',{...base,p_device_hash:await digest(d.device),p_code_hash:hash});
    if(decision?.allowed){
      const transfer=await rpc('gd_transfer',{...base,p_device_hash:deviceHash,p_input:{op:'status'}});
      if(transfer?.pending)decision.transfer=transfer;
    }
    return response(decision?.allowed?200:403,decision);
  }catch(error){
    if(error instanceof TransferConflict)return response(409,{reason:error.message});
    return response(503,{error:'Licensing service unavailable'});
  }
});
