type Deps={
 rpc:(name:string,args:Record<string,unknown>)=>Promise<any>,
 identity:(token:string)=>Promise<any>,
 admin:(uid:string,tenant:string)=>Promise<boolean>,
 owner?:string
};
const reply=(s:number,x:unknown={})=>Response.json(x,{status:s,headers:{'cache-control':'no-store'}});
async function hash(input:string){
 const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(input));
 return Array.from(new Uint8Array(bytes),b=>b.toString(16).padStart(2,'0')).join('');
}
const number=(x:unknown)=>Number.isInteger(x)&&Number(x)>=0&&Number(x)<=2147483647;
export async function versions(req:Request,deps:Deps){
 if(req.method!=='POST')return reply(405);
 try{
  if(Number(req.headers.get('content-length'))>2048)return reply(413);
  const raw=await req.text();
  if(raw.length>2048)return reply(413);
  const d=JSON.parse(raw);
  if(!['list','report','target'].includes(d?.action))return reply(400);
  const {action,module,platform,version,build,tenant,current,next,patch}=d;
  if(action!=='list' && (!['admin','cars','pos'].includes(module) ||
     !['android','windows'].includes(platform) || typeof version!=='string' ||
     !/^[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}$/.test(version) || !number(build) || !build))return reply(400);
  let user;
  if(action!=='report'||module==='admin'){
    const token=req.headers.get('x-firebase-token');
    if(!token)return reply(403);
    user=await deps.identity(token);
    if(!user?.localId||user.disabled)return reply(403);
    if(action!=='report' && !(deps.owner?user.localId===deps.owner:
       await deps.rpc('gd_is_license_owner',{p_uid:user.localId})===true))return reply(403);
  }
  let args;
  if(action==='report'){
    if(typeof tenant!=='string'||!tenant.trim()||tenant.length>150||tenant.includes('/')||
       (current!==null&&!number(current)) || (next!==null&&!number(next)))return reply(400);
    let digest;
    if(module==='admin'){
      if(!await deps.admin(user.localId,tenant))return reply(403);
      digest=await hash('admin|'+tenant+'|'+user.localId);
    }else{
      if(typeof d.device!=='string'||!/^[a-f0-9]{64}$/.test(d.device))return reply(403);
      digest=await hash(d.device);
    }
    args={module,tenant,hash:digest,platform,version,build,current,next};
  }else if(action==='target'){
    if(!number(patch))return reply(400);
    args={module,platform,version,build,patch};
  }else{
    if(!number(d.offset))return reply(400);
    args={offset:d.offset};
  }
  const data=await deps.rpc('gd_device_versions',{p_action:action,p_data:args});
  return data?.allowed===false?reply(403):reply(200,data);
 }catch(e){return reply(e instanceof SyntaxError?400:503)}
}
