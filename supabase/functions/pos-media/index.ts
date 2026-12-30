// Only product photos and logos. The caller cannot choose an object name or a bucket.
const reply=(status:number,data:unknown={})=>
  Response.json(data,{status,headers:{'cache-control':'no-store'}});
async function digest(bytes:Uint8Array<ArrayBuffer>){
  return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),
    v=>v.toString(16).padStart(2,'0')).join('');
}
const maxBytes=6*1024*1024;
Deno.serve(async(req:Request)=>{
  if(req.method!=='POST')return reply(405);
  try{
    const url=new URL(req.url);
    const shop=url.searchParams.get('tenant')??'';
    const kind=url.searchParams.get('kind');
    const device=req.headers.get('x-pos-device')??'';
    if(!/^[a-f0-9]{64}$/.test(device)||!shop.trim()||shop.length>150||
       /[\/\\\x00-\x1f]/.test(shop)|| !['products','logos'].includes(kind??''))return reply(403);
    const size=Number(req.headers.get('content-length'));
    if(!Number.isInteger(size)||size<12||size>maxBytes||!req.body)return reply(413);
    const base=Deno.env.get('SUPABASE_URL')!;
    const secret=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const headers={apikey:secret,Authorization:'Bearer '+secret};
    // Null proof makes this a check only. Unregistered devices cannot take a seat.
    const enc=new TextEncoder();
    const seat=await fetch(base+'/rest/v1/rpc/gd_device_seat',{
      method:'POST',headers:{...headers,'content-type':'application/json'},
      body:JSON.stringify({p_tenant:shop,p_module:'pos',p_device_hash:await digest(enc.encode(device)),p_code_hash:null})
    });
    if(!seat.ok)return reply(503);
    const plan=await seat.json();
    if(plan?.allowed!==true||plan.tier!=='D')return reply(403);
    const reader=req.body.getReader(),bytes=new Uint8Array(size);
    let n=0;
    for(;;){
      const {done,value}=await reader.read();
      if(done)break;
      if(n+value.length>size){await reader.cancel();return reply(413);}
      bytes.set(value,n);n+=value.length;
    }
    if(n!==size)return reply(400);
    const signature=(at:number,...v:number[])=>v.every((b,i)=>bytes[at+i]===b);
    const ext=signature(0,255,216,255)&&signature(size-2,255,217)?'jpeg':
      signature(0,137,80,78,71,13,10,26,10)&&signature(12,73,72,68,82)?'png':
      signature(0,82,73,70,70)&&signature(8,87,69,66,80)?'webp':null;
    if(!ext)return reply(415);
    const path='product-media/pos-v1/'+await digest(enc.encode(shop))+'/'+kind+'/'+await digest(bytes)+'.'+ext;
    const saved=await fetch(base+'/storage/v1/object/'+path,{
      method:'POST',headers:{...headers,'content-type':'image/'+ext,'x-upsert':'true','cache-control':'max-age=31536000'},body:bytes
    });
    if(!saved.ok|| (await saved.json()).Key!==path)return reply(503);
    return reply(200,{url:base+'/storage/v1/object/public/'+path});
  }catch{return reply(503);}
});
