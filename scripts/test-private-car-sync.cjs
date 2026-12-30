// Local only. Run with Node 24 and @electric-sql/pglite on NODE_PATH.
const fs = require('node:fs'), assert = require('node:assert/strict');
const {PGlite}=require('@electric-sql/pglite');
const {stripTypeScriptTypes}=require('node:module');
(async()=>{
 const db=new PGlite();
 await db.exec(`create schema license_private; create schema realtime;
 create function realtime.send(jsonb,text,text,boolean) returns void language sql as 'select null::void';
 create role anon; create role authenticated; create role service_role;
 create table license_private.plans(tenant text,module text,tier text,active boolean,expiry timestamptz);
 create table license_private.devices(tenant text,module text,device_hash text,revoked boolean);
 insert into license_private.plans values ('a','cars','D',true,now()+interval '1 day'),('b','cars','D',true,now()+interval '1 day');
 insert into license_private.devices values('a','cars',encode(sha256(convert_to(repeat('a',64),'UTF8')),'hex'),false);`);
 await db.exec(fs.readFileSync('supabase/migrations/20261230021427_gd_private_car_sync.sql','utf8'));
 for(const role of ['anon','authenticated']){
   await db.exec('set role '+role);
   await assert.rejects(db.exec("select public.gd_cars_sync('a','x','{}')"),/permission denied/);
   await assert.rejects(db.exec('select * from license_private.car_contracts'),/permission denied/);
   await db.exec('reset role');
 }
 let handler;
 const rpc=async(_,opts)=>{
   const d=JSON.parse(opts.body);
   const r=await db.query('select public.gd_cars_sync($1,$2,$3) as obj',[d.p_tenant,d.p_device_hash,d.p_input]);
   return Response.json(r.rows[0].obj);
 };
 new Function('Deno','fetch',stripTypeScriptTypes(fs.readFileSync('supabase/functions/cars-sync/index.ts','utf8')))({serve:f=>handler=f,env:{get:()=> 'test'}},rpc);
 const run=async(data,status=200)=>{
   const r=await handler(new Request('http://localhost/',{method:'POST',body:JSON.stringify({op:'pull',after:0,tenant:'a',device:'a'.repeat(64),...data})}));
   assert.equal(r.status,status,JSON.stringify(data).slice(0,100));return r.json();
 };
 await db.exec('set role service_role');
 await run({device:''},400); await run({device:'b'.repeat(64)},403); await run({tenant:'b'},403);
 const op=crypto.randomUUID(), body={id:'x',tenantId:'a',buyerName:'test'}, item={op:'put',id:'x',body,operation:op};
 await run({...item,body:{...body,tenantId:'b'}},400);
 await run({...item,body:{...body,sellerPhotoUrl:'file'}},400);
 assert.equal((await run(item)).ack,op);assert.equal((await run(item)).ack,op);
 await run({...item,body:{...body,buyerName:'changed'}},409);
 assert.deepEqual((await run({})).rows,[{revision:1,id:'x',body}]);
 await run({...item,op:'delete',operation:crypto.randomUUID()});await run(item);
 assert.deepEqual((await run({after:1})).rows,[{revision:2,id:'x',body:null}]);
 for(let i=0;i<51;i++)await run({...item,id:String(i),operation:crypto.randomUUID(),body:{...body,id:String(i)}});
 const page=await run({after:2});assert.equal(page.more,true);assert.equal(page.rows.length,50);
 assert.equal((await run({after:page.rows.at(-1).revision})).rows.length,1);
 for(const clause of ["tier='B'","tier='D',active=false","active=true,expiry=now()-interval '1 day'","expiry=now()+interval '1 day';update license_private.devices set revoked=true"]){
   await db.exec('reset role;update license_private.plans set '+clause+';set role service_role');
   await run({},403);await run(item,403);
 }
 await db.close();console.log('PASS: synthetic cars-sync edge + SQL, roles, tenant binding, device, tiers, expiry, revocation, retry, delete and pagination');
})().catch(e=>{ console.error(e.message,e.detail);process.exitCode=1;});
