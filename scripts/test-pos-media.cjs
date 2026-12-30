// Node 24 + PGlite. No network or production credentials.
const {PGlite}=require('@electric-sql/pglite');
const assert=require('node:assert/strict');
const {stripTypeScriptTypes}=require('node:module');
const load=path=>require('node:fs').readFileSync(path,'utf8');
(async()=>{
 const db=new PGlite();
 try{
 await db.exec(`create role anon;create role authenticated;create role service_role;
 create schema storage; create table storage.objects(bucket_id text,name text);
 alter table storage.objects enable row level security;
 create policy legacy on storage.objects for all using(true) with check(true);
 grant usage on schema storage to anon,authenticated;
 grant all on storage.objects to anon,authenticated;
 insert into storage.objects values('product-media','pos-v1/x');
 `);
 await db.exec(load('docs/DEVICE_SEATS.sql'));
 await db.exec(load('supabase/migrations/20261230122259_gd_pos_media.sql'));
 for(const role of ['anon','authenticated']){
   await db.exec('set role '+role);
   await assert.rejects(db.exec("insert into storage.objects values('product-media','pos-v1/y')"),/row-level/);
   await db.exec("delete from storage.objects where name='pos-v1/x';update storage.objects set name='another' where name='pos-v1/x'");
   assert.equal((await db.query("select * from storage.objects where name='pos-v1/x'")).rows.length,1);
   await db.exec("insert into storage.objects values('product-media','old-app/file'); reset role");
 }
 await db.exec(`select gd_set_plan('shop a','pos','D',2,true,'2099-01-01','ok');
 select gd_set_plan('shop b','pos','D',2,true,'2099-01-01','ok');
 insert into license_private.devices(tenant,module,device_hash) values('shop a','pos',encode(sha256(convert_to(repeat('a',64),'UTF8')),'hex'));`);
 let handler,fail=false;
 const paths=[];
 const local=async(url,opts)=>{
   if(url.endsWith('rpc/gd_device_seat')){
     const d=JSON.parse(opts.body);
     const r=await db.query('select gd_device_seat($1,$2,$3,$4) seat',[d.p_tenant,d.p_module,d.p_device_hash,d.p_code_hash]);
     return Response.json(r.rows[0].seat);
   }
   assert.equal(opts.headers['content-type'],'image/png');
   const key=url.split('object/')[1];
   assert.match(key,/^product-media\/pos-v1\/[0-9a-f]{64}\/products\/[0-9a-f]{64}\.png$/);
   paths.push(key);
   return fail?new Response('',{status:503}):Response.json({Key:key});
 };
 new Function('Deno','fetch',stripTypeScriptTypes(load('supabase/functions/pos-media/index.ts')))({serve:f=>handler=f,env:{get:()=> 'http://local'}},local);
 const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aY4AAAAASUVORK5CYII=','base64');
 async function send(status,tenant='shop a',device='a',kind='products',file=png,size=file.length){
   const res=await handler(new Request('http://localhost?'+new URLSearchParams({tenant,kind}),{method:'POST',body:file,
     headers:{'x-pos-device':device.repeat(64),'content-length':String(size)}}));
   assert.equal(res.status,status);return res.json();
 }
 await send(403,'shop b');await send(403,'shop a','b');await send(403,'shop a','a','../other');
 await send(413,'shop a','a','products',png,7*1024*1024);
 await send(415,'shop a','a','products',Buffer.alloc(32));
 assert.equal((await db.query('select * from license_private.devices')).rows.length,1);
 assert.equal(paths.length,0);
 fail=true;await send(503);fail=false;
 const url=(await send(200)).url;
 assert.equal((await send(200)).url,url);
 assert.equal(new Set(paths).size,1);
 for (const tier of ['A','B','C_MONTHLY']){
    await db.query("update license_private.plans set tier=$1",[tier]);await send(403);
 }
 await db.exec("update license_private.plans set tier='D';update license_private.devices set revoked=true");await send(403);
 assert.equal(paths.length,3);
 console.log('PASS: registered D only, no new seat, wrong shop, revoked device, size, type, immutable prefix and retry');
 }finally{await db.close()}
})().catch(e=>{console.error(e.stack?.slice(0,480));process.exitCode=1});
