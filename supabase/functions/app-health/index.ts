const url=Deno.env.get('SUPABASE_URL')!;
const role=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const owner=Deno.env.get('GD_SUPER_ADMIN_UID');
const firebaseKey='AIzaSyCjmGWBANCyPt3sFF6L7Cxp1N1I_w_E5Ws';
const response=(status:number,value:unknown)=>Response.json(value,{status,headers:{'Cache-Control':'no-store'}});
async function rpc(name:string,body:unknown){
  const r=await fetch(url+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:role,Authorization:'Bearer '+role,'content-type':'application/json'},body:JSON.stringify(body)});
  if(!r.ok)throw Error('Licensing database unavailable');
  const text=await r.text();return text?JSON.parse(text):null;
}
Deno.serve(async req=>{
 if(req.method!=='POST'||req.headers.get('apikey')!=='sb_publishable_wVnAoc2K3TewY6Wpb0-D4Q_fX94VBMH')return response(403,{});
 if(Number(req.headers.get('content-length')??9999)>512)return response(413,{});
 try{
 const d=await req.json();
 if(d.action==='list'){
 const token=req.headers.get('x-firebase-token');
 if(!token)return response(403,{});
 const r=await fetch('https://identitytoolkit.googleapis.com/v1/accounts:lookup?key='+firebaseKey,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({idToken:token})});
 const u=r.ok?(await r.json()).users?.[0]:null;
 if(!u?.localId||u.disabled||(owner?u.localId!==owner:await rpc('gd_is_license_owner',{p_uid:u.localId})!==true))return response(403,{});
 return response(200,await rpc('gd_app_health',{p_report:null}));
 }
 if(d.action!=='report'||!['pos','cars','store','admin','super','test'].includes(d.app)||!['windows','android','ios','macos','other'].includes(d.platform)||!['framework','uncaught','license','sync','save','startup','timeout','format','state','network','test'].includes(d.category)||!Number.isInteger(d.build)||d.build<0||d.build>999999||Object.keys(d).length!==5)return response(400,{});
 return response(200,await rpc('gd_app_health',{p_report:{app:d.app,category:d.category,platform:d.platform,build:d.build}}));
 }catch{return response(503,{});}
});
