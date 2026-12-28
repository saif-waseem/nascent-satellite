import { fixture } from './attendance-pg.test.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { initializeTestEnvironment, assertFails } from '@firebase/rules-unit-testing';
import { doc,getDoc,setDoc,collection,getDocs,deleteDoc } from 'firebase/firestore';
import { handleStaff } from './service.ts';
const projectId='demo-gd-pos', host='127.0.0.1', port=18786;
const db='projects/'+projectId+'/databases/(default)/documents';
const tenant='test shop';
const device='1'.repeat(64);
const request=(path,method='GET',body)=>fetch('http://'+host+':'+port+'/v1/'+path,{method,headers:{authorization:'Bearer owner','content-type':'application/json'},body:JSON.stringify(body)});
const post=async (opts,owner=false)=>{
 const req=new Request('http://localhost/',{method:'POST',headers:owner?{'x-firebase-token':'demo-owner'}:{},body:JSON.stringify({device,tenant,module:'pos',...opts})});
 const res=await handleStaff(req,svc);
 return {status:res.status,...await res.json()};
};
let tier='A',job={pending:false};
const svc={db,request,owner:async t=>t==='demo-owner',rpc:async (name,args)=>{
 assert.equal(args.p_module,'pos');
 if(name==='gd_device_seat'){
   assert.equal(args.p_code_hash,null);
   return {allowed:args.p_device_hash===validHash,tier};
 }
 assert.equal(name,'gd_transfer');
 return args.p_device_hash?job:{active:true,pending:false,tier};
}};
import { createHash } from 'node:crypto';
const validHash=createHash('sha256').update(device).digest('hex');
test('staff rules and trusted service on the local Firestore emulator',async t=>{
 const env=await initializeTestEnvironment({projectId,firestore:{host,port,rules:readFileSync('./firestore.rules','utf8')}});
 t.after(()=>env.cleanup());
 await env.clearFirestore();
 await t.test('owner-only preflight reads without creating a setup ticket',async()=>{
   assert.equal((await post({op:'preflight'})).status,403);
   assert.deepEqual(await post({op:'preflight'},true),{status:200,available:true});
   await env.withSecurityRulesDisabled(async c=>{
     assert.equal((await getDocs(collection(c.firestore(),'pos_manager_setup'))).size,0);
   });
 });
 await t.test('direct access denied even to a signed-in Firebase client',async()=>{
  for(const ctx of [env.unauthenticatedContext(),env.authenticatedContext('test-device')]){
    const store=ctx.firestore();
    for(const table of ['staff','roles','attendance','pos_manager_setup']){
      const ref=doc(store,table,'fixture');
      await assertFails(getDoc(ref));
      await assertFails(getDocs(collection(store,table)));
      await assertFails(setDoc(ref,{tenantId:tenant}));
      await assertFails(deleteDoc(ref));
    }
  }
 });
 await t.test('owner only, registered devices only, scoped and single-use',async()=>{
  assert.equal((await post({op:'issue'})).status,403);
  for(tier of ['A','B','C_MONTHLY']){
    const {code}=await post({op:'issue'},true);
    assert.match(code,/^[A-F0-9]{20}$/);
    const grant={op:'bootstrap',tier,code};
    for(const wrong of [{tenant:'other'},{module:'cars'},{tier:'D'},{device:'0'.repeat(64)}]){
      assert.equal((await post({...grant,...wrong})).status,403);
    }
    assert.equal((await post(grant)).status,200);
    assert.equal((await post(grant)).status,403);
    assert.equal((await post({op:'list',table:'staff'})).status,403);
  }
 });
 await t.test('reissue invalidates previous ticket, expired tickets denied',async()=>{
   tier='A';
   const prior=await post({op:'issue'},true);
   const current=await post({op:'issue'},true);
   assert.equal((await post({op:'bootstrap',tier,code:prior.code})).status,403);
   const now=Date.now;
   try{Date.now=()=>now()+901000;assert.equal((await post({op:'bootstrap',tier,code:current.code})).status,403);}
   finally{Date.now=now;}
 });
 await t.test('D verifies actor and shop, all local activations left the cloud staff table empty',async()=>{
   tier='D';
   const list={op:'list',table:'staff'};
   assert.deepEqual((await post(list)).rows,[]);
   const {code}=await post({op:'issue'},true);
   const setup={op:'bootstrap',tier,code,name:'manager',pin:'1234'};
   assert.equal((await post({...setup,pin:''})).status,403);
   const actor=(await post(setup)).id;
   assert.ok(actor);
   assert.equal((await post(setup)).status,403);
   assert.equal((await post({...setup,code:(await post({op:'issue'},true)).code})).status,403);
   const row={id:'a',name:'clerk',tenantId:tenant,roleName:'cashier',salaryAmount:1.25,isActive:true};
   const save={op:'save',table:'staff',row,id:'a',actor,pin:'1234'};
   assert.equal((await post({...save,pin:'bad'})).status,403);
   assert.equal((await post({...save,row:{...row,tenantId:'other'}})).status,403);
   assert.equal((await post(save)).status,200);
   assert.equal((await post({...save,actor:'a'})).status,403);
   assert.equal((await post({...list,tenant:'other'})).rows.length,0);
   assert.equal((await post({...save,tenant:'other',op:'delete'})).status,403);
   assert.equal((await post(list)).rows.length,2);
   assert.equal((await post({...save,op:'delete'})).status,200);
   const r={...save,table:'roles',row:{tenantId:tenant,id:'a',name:'reports',permissions:['viewReports']}};
   assert.equal((await post(r)).status,200);
   assert.deepEqual((await post({...list,table:'roles'})).rows[0].permissions,['viewReports']);
   assert.equal((await post({...r,op:'delete'})).status,200);
   assert.equal((await post({...list,table:'users'})).status,403);
   assert.equal((await post({...list,device:'9'.repeat(64)})).status,403);
   job={pending:true,source:'D',target:'B',selected:true,remaining:0};
   assert.equal((await post(save)).status,403);
   assert.equal((await post(list)).status,200);
 });
 await t.test('D migrates a prior record once and retries a failed mirror from PostgreSQL',async()=>{
   tier='D';job={pending:false};
   const {db:pg,call}=await fixture();
   const old=svc.rpc,send=svc.request;
   let down=false;
   svc.rpc=async(name,args)=>name==='gd_pos_attendance'?call(args.p_input):old(name,args);
   svc.request=async(path,...rest)=>{
     if(down&&path.endsWith(':commit'))throw Error('offline');
     return send(path,...rest);
   };
   const fields=o=>Object.fromEntries(Object.entries(o).map(([k,v])=>[k,{stringValue:v}]));
   try{
     const legacy={tenantId:tenant,staffId:'x',staffName:'legacy',checkIn:'2026-01-01T09:15:00Z',checkOut:'2026-01-01T10:15:00Z'};
     assert.ok((await request(db+'/attendance/past','PATCH',{fields:fields(legacy)})).ok);
     assert.ok((await request(db+'/staff/clock-person','PATCH',{fields:fields({name:'clock',tenantId:tenant})})).ok);
     const q={table:'attendance',op:'list'};
     const initial=await post(q);
     assert.equal(initial.rows.length,1);
     assert.equal(initial.rows[0].id,'past');
     assert.equal((await post({...q,op:'seed'})).status,403);
     const row={tenantId:tenant,id:'new',staffId:'clock-person',checkIn:'2026-01-02T09:00:00Z'};
     down=true;
     assert.equal((await post({...q,op:'replay',row})).status,403);
     assert.equal((await post({...q,op:'checkIn',row})).status,200);
     assert.equal((await call({op:'list'})).backup.length,1);
     down=false;
     const second=await post({...q,since:initial.revision});
     assert.equal(second.rows.length,1);
     assert.equal(second.rows[0].staffName,'clock');
     assert.equal((await call({op:'list'})).backup.length,0);
     const checkOut='2026-01-02T10:00:00Z';
     assert.equal((await post({...q,op:'checkOut',row:{...row,checkOut}})).status,200);
     assert.equal((await (await request(db+'/attendance/new')).json()).fields.checkOut.stringValue,checkOut);
     tier='A';
     assert.equal((await post(q)).status,403);
     assert.equal((await post({...q,op:'checkIn',row})).status,403);
   }finally{svc.rpc=old;svc.request=send;await pg.close();}
 });
 if(process.env.GD_POS_TEST_DIRECTORY)await t.test('live loopback cashier client',async()=>{
   const {runCashier}=await import('./cashier-loopback.mjs');
   await runCashier({db,request,fixture});
 });
 await t.test('transfer into D only from selected device, no overwrite',async()=>{
   tier='B';job={pending:true,source:'B',target:'D',selected:false,remaining:0};
   const transfer={op:'import',table:'staff',id:'s',row:{id:'s',tenantId:tenant,roleName:'cashier',name:'demo'}};
   assert.equal((await post(transfer)).status,403);
   job.selected=true;
   assert.equal((await post(transfer)).status,200);
   assert.equal((await post(transfer)).status,403);
 });
});