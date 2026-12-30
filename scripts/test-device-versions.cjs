// Node 24 + PGlite, synthetic identities only.
const {PGlite}=require('@electric-sql/pglite');
const {readFileSync}=require('node:fs');
const assert=require('node:assert/strict');
const load=p=>readFileSync(p,'utf8').replace(/^\uFEFF/,'');
(async()=>{
 const db=new PGlite();
 try{
 await db.exec('create role anon; create role authenticated; create role service_role;');
 await db.exec(load('docs/DEVICE_SEATS.sql'));
 await db.exec(load('supabase/migrations/20261230070544_gd_device_versions.sql'));
 for(const role of ['anon','authenticated']){
   await db.exec('set role '+role);
   for(const q of ["select public.gd_device_versions('list','{}')","select * from license_private.device_versions","select license_private.device_versions_api('list','{}')"]){
     await assert.rejects(db.exec(q),/permission denied/);
   }
   await db.exec('reset role');
 }
 await db.exec(`select gd_set_plan('shop','pos','B',3,true,'2099-01-01','fixture');
 select gd_set_plan('other','pos','D',1,true,'2099-01-01','fixture');
 insert into license_private.devices(tenant,module,device_hash)
   select 'shop','pos',encode(sha256(convert_to(repeat(letter,64),'UTF8')),'hex') from (values('a'),('b')) x(letter);
 set role service_role`);
 const {versions}=await import('../supabase/functions/device-versions/service.ts');
 const deps={
  identity:async t=>({localId:t,disabled:t==='disabled'}),
  admin:async(id,tenant)=>id==='admin'&&tenant==='shop',
  owner:'owner',
  rpc:async(name,args)=>{
    assert.equal(name,'gd_device_versions');
    const rows=await db.query('select gd_device_versions($1,$2) as r',[args.p_action,args.p_data]);
    return rows.rows[0].r;
  }
 };
 async function send(input,token='',expected=200){
   const r=await versions(new Request('http://localhost',{method:'POST',headers:{'x-firebase-token':token},body:JSON.stringify(input)}),deps);
   assert.equal(r.status,expected);return r.json();
 }
 const list={action:'list',offset:0};
 const job={action:'report',tenant:'shop',module:'pos',platform:'windows',version:'1.10.11',build:212,current:0,next:1,device:'a'.repeat(64)};
 const target={action:'target',module:'pos',platform:'windows',version:'1.10.11',build:212,patch:2};
 for(const token of ['','attacker','disabled','admin']){
   await send(list,token,403);await send(target,token,403);
 }
 assert.equal((await send(list,'owner')).devices.length,2);
 await send({...job,tenant:'other'},'',403);
 await send({...job,module:'cars'},'',403);
 await send({...job,current:-1},'',400);
 await send(job);
 let rows=(await send(list,'owner')).devices;
 assert.equal(rows.length,2);
 assert.equal(rows.filter(r=>r.seen_at===null).length,1);
 assert(!JSON.stringify(rows).includes('device_hash'));
 let r=rows.find(d=>d.seen_at);
 assert.equal(r.target,1);assert.equal(r.current_patch,0);assert.equal(r.next_patch,1);
 await send({...job,current:1});
 await send({...job,device:'b'.repeat(64),platform:'android'});
 await send(target,'owner');
 rows=(await send(list,'owner')).devices;
 assert.equal(rows.find(d=>d.platform==='windows').target,2);
 assert.equal(rows.find(d=>d.platform==='android').target,1);
 await send({...job,module:'admin'},'attacker',403);
 await send({...job,module:'admin',tenant:'other'},'admin',403);
 await send({...job,module:'admin',version:'0.2.6',build:8},'admin');
 assert.equal((await send(list,'owner')).devices.length,3);
 await db.exec("reset role;update license_private.devices set revoked=true;set role service_role");
 await send(job,'',403);
 assert.equal((await send(list,'owner')).devices.length,1);
 console.log('PASS: isolated identities, admin grants, application/tenant, stable targets, unknown, next, revocation');
 }finally{await db.close();}
})().catch(e=>{console.error(e.message,e.detail,e.stack?.split('\n')[1]);process.exitCode=1});
