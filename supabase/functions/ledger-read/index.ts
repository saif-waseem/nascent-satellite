const send=(s:number,d:unknown={})=>Response.json(d,{status:s,headers:{'Cache-Control':'no-store'}});
Deno.serve(async (req:Request)=>{
 if(req.method!=='POST')return send(405);
 try{
   if(Number(req.headers.get('content-length'))>4096)return send(413);
   const raw=await req.text();
   if(raw.length>4096)return send(413);
   const d=JSON.parse(raw);
   if(!['customers','sales_invoices','car_profile'].includes(d?.resource))return send(400);
   const args={shop:null as string|null,device:null as string|null,resource:d.resource,
     cursor_id:null as string|null,code:null as string|null};
   if(d.resource==='car_profile' && typeof d.code==='string'){
     const code=d.code.trim().toUpperCase();
     if(!code.length||code.length>128)return send(400);
     args.code=code;
   }else{
     if(typeof d.tenant!=='string'||!d.tenant.trim()||d.tenant.length>150||
       typeof d.device!=='string'||!/^[a-f0-9]{64}$/.test(d.device))return send(403);
     if(d.after!=null && (typeof d.after!=='string'||d.after.length>512))return send(400);
     args.shop=d.tenant;args.cursor_id=d.after??null;
     const key=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(d.device));
     args.device=Array.from(new Uint8Array(key),b=>b.toString(16).padStart(2,'0')).join('');
   }
   const role=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
   const r=await fetch(Deno.env.get('SUPABASE_URL')+'/rest/v1/rpc/gd_archive_read',{
     method:'POST',headers:{apikey:role,Authorization:'Bearer '+role,'content-type':'application/json'},
     body:JSON.stringify(args)
   });
   if(!r.ok)return send(503);
   const result=await r.json();
   return result.denied?send(403):send(200,result);
 }catch(e){return send(e instanceof SyntaxError?400:503);}
});
