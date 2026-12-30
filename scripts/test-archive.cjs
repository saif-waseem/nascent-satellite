const {PGlite}=require('@electric-sql/pglite');
const {stripTypeScriptTypes}=require('node:module');
const assert=require('node:assert/strict');
const load=p=>require('node:fs').readFileSync(p,'utf8').replace(/^\uFEFF/,'');
(async()=>{
 const db=new PGlite();
 try{
 const schema=load('docs/MASTER_SCHEMA_RUN_IN_SUPABASE.sql');
 await db.exec('create role anon; create role authenticated; create role service_role;');
 await db.exec(schema.slice(0,schema.indexOf('CREATE TABLE IF NOT EXISTS public.tenant_subscriptions_log')));
 await db.exec(load('docs/DEVICE_SEATS.sql'));
 const transfer=load('docs/TIER_TRANSFER.sql');
 await db.exec(transfer.slice(transfer.indexOf('CREATE TABLE'),transfer.indexOf('CREATE TABLE IF NOT EXISTS license_private.transfer_chunks')));
 const lock=load('docs/LOCK_PRIVATE_LEDGER.sql');
 await db.exec(`insert into tenants(id,name,cars_activation_code) values('a','A','CAR-TEST'),('b','B',null);
 insert into customers(id,name,tenant_id) select 'a'||lpad(i::text,4,'0'),'fake','a' from generate_series(1,251) i;
 insert into customers(id,name,tenant_id) values('other','other','b');
 insert into sales_invoices(id,tenant_id,invoice_number)values('1','a','1'),('2','b','2');
 select gd_set_plan('a','pos','D',1,true,'2099-01-01','fixture');
 select gd_set_plan('b','pos','D',1,true,'2099-01-01','fixture');
 select gd_set_plan('a','cars','A',1,true,'2099-01-01',gd_activation_digest('a','cars','CAR-TEST'));
 insert into license_private.devices(tenant,module,device_hash) values('a','pos',encode(sha256(convert_to(repeat('a',64),'UTF8')),'hex'));`);
 const tables=['tenants','customers','orders','sales_invoices'];
 for(const t of tables){
   await db.exec('alter table '+t+' enable row level security; grant all on '+t+' to anon,authenticated; create policy old on '+t+' using(true) with check(true)');
 }
 await db.exec('set role anon');
 assert.equal((await db.query('select count(*) n from customers')).rows[0].n,252);
 await db.exec('reset role');
 await db.exec(load('supabase/migrations/20261230071525_gd_protected_ledger.sql'));
 await assert.rejects(db.exec(lock),/verified/);
 await db.exec("set gd.archive_cutover='clients_verified'");
 await db.exec(lock);await db.exec(lock);
 for(const role of ['anon','authenticated']){
   await db.exec('set role '+role);
   await assert.rejects(db.exec('select gd_archive_read(null,null,null,null,null)'),/permission denied/);
   for(const t of tables) await assert.rejects(db.exec('select * from '+t),/permission denied/);
   await db.exec('reset role');
 }
 await db.exec("grant select,update,delete,insert on tenants,customers,sales_invoices,orders to anon;set role anon");
 for(const t of tables) assert.equal((await db.query('select * from '+t)).rows.length,0);
 await assert.rejects(db.exec("insert into customers(id,tenant_id,name) values('bad','b','x')"),/row-level/);
 await db.exec('reset role;set role service_role');
 let handle;
 const call=async(_,opts)=>{
    const d=JSON.parse(opts.body);
    const r=await db.query('select gd_archive_read($1,$2,$3,$4,$5) as data',[d.shop,d.device,d.resource,d.cursor_id,d.code]);
    return Response.json(r.rows[0].data);
 };
 new Function('Deno','fetch',stripTypeScriptTypes(load('supabase/functions/ledger-read/index.ts')))({serve:f=>handle=f,env:{get:()=> 'mock'}},call);
 async function read(data,status=200){
    const r=await handle(new Request('http://localhost',{method:'POST',body:JSON.stringify({tenant:'a',device:'a'.repeat(64),resource:'customers',...data})}));
    assert.equal(r.status,status);return r.json();
 }
 await read({tenant:'b'},403);await read({resource:'orders'},400);
 await read({resource:'car_profile'},403);await read({resource:'car_profile',code:'BAD'},403);
 const {profile}=await read({resource:'car_profile',code:'CAR-TEST'});
 assert.equal(profile.id,'a');assert(!JSON.stringify(profile).includes('CAR-TEST'));
 const {rows}=await read({});assert.equal(rows.length,250);
 const last=await read({after:rows.at(-1).id});assert.equal(last.rows.length,1);
 assert.equal((await read({resource:'sales_invoices'})).rows.length,1);
 await db.exec("reset role;update license_private.plans set tier='B'; set role service_role");await read({},403);
 await db.exec("reset role;insert into license_private.transfers(tenant,module,source,target,capacity,selected) select tenant,module,'B','D',1,device_hash from license_private.devices; set role service_role");
 assert.equal((await read({})).rows.length,250);
 await db.exec("reset role;update license_private.devices set revoked=true; set role service_role");await read({},403);
 console.log('PASS: private ledger, protected activation, 251 records, transfer, revocation, direct roles and re-grants');
 }finally{await db.close();}
})().catch(e=>{console.error(e.message,e.stack?.split('\n')[1]);process.exitCode=1});
