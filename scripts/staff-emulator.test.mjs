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
 await t.test('direct access denied even to a signed-in Firebase client',async()=>{
  for(const ctx of [env.unauthenticatedContext(),env.authenticatedContext('test-device')]){
    const store=ctx.firestore();
    for(const table of ['staff','roles','pos_manager_setup']){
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
 await t.test('transfer into D only from selected device, no overwrite',async()=>{
   tier='B';job={pending:true,source:'B',target:'D',selected:false,remaining:0};
   const transfer={op:'import',table:'staff',id:'s',row:{id:'s',tenantId:tenant,roleName:'cashier',name:'demo'}};
   assert.equal((await post(transfer)).status,403);
   job.selected=true;
   assert.equal((await post(transfer)).status,200);
   assert.equal((await post(transfer)).status,403);
 });
});