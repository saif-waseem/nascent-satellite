// Synthetic identities and data only. Run with Test-StaffEmulator.ps1 -WithIsolation.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {initializeTestEnvironment,assertFails,assertSucceeds} from '@firebase/rules-unit-testing';
import {onSnapshot,collectionGroup,doc,collection,query,getDocs,getDoc,setDoc,updateDoc,deleteDoc,where,writeBatch,Timestamp,deleteField} from 'firebase/firestore';

const A='متجر أ', B='متجر ب';
const a=A+'_10000001', b=B+'_10000001', a2=A+'_10000002';
const expiry=Timestamp.fromMillis(Date.now()+3600000);
const grant=(tenantId,role='admin')=>({tenantId,role,enabled:true,expiresAt:expiry});
const mine={tenantId:A, name:'a'}, theirs={tenantId:B,name:'b'};
const business=['products','categories','customers','suppliers','purchase_invoices','shift_sessions',
 'sales','sales_invoices','expenses','coupons','marketing_notifications','notifications','banners','audit_logs','car_contracts'];
const scoped=(db,path,id)=>getDocs(query(collection(db,path),where('tenantId','==',id)));
const read=(db,path)=>getDoc(doc(db,path));
const edit=(db,path,data)=>updateDoc(doc(db,path),data);
const put=(db,path,data)=>setDoc(doc(db,path),data);

test('two independent shops on Firestore',async t=>{
 const env=await initializeTestEnvironment({projectId:'demo-gd-pos',
   firestore:{host:'127.0.0.1',port:18786,rules:readFileSync('./firestore.rules','utf8')}});
 t.after(()=>env.cleanup());
 await env.clearFirestore();
 const seed=async rows=>env.withSecurityRulesDisabled(async ctx=>{
   const store=ctx.firestore(), batch=writeBatch(store);
   for(const [path,data] of Object.entries(rows))batch.set(doc(store,path),data);
   await batch.commit();
 });
 const client=uid=>env.authenticatedContext(uid).firestore();
 const admin=client('ma'), foreign=client('mb'), cashier=client('cashier'), cars=client('cars');
 const buyer=client('buyer'), guest=env.unauthenticatedContext().firestore();
 const owner=env.authenticatedContext('owner',{superAdmin:true}).firestore();
 const stranger=client('unassigned');
 const rows={
  ['tenants/'+A]:{isActive:true,name:A},['tenants/'+B]:{isActive:true,name:B},
  'gd_access/ma':grant(A),'gd_access/mb':grant(B),
  'gd_access/cashier':grant(A,'pos'),'gd_access/cars':grant(A,'cars'),
  'gd_access/old':{...grant(A),expiresAt:Timestamp.fromMillis(1)},
  'gd_access/off':{...grant(A),enabled:false},
  'orders/a':{...mine,userId:a,status:'active'},'orders/b':{...theirs,userId:b,status:'active'},
  'orders/a2':{...mine,userId:a2,status:'active'},
  ['tenants/'+A+'/warehouses/local']:{name:'local'},
  ['tenants/'+B+'/warehouses/local']:{name:'other'},
  ['tenants/'+A+'/car_contracts/1']:mine,['tenants/'+B+'/car_contracts/1']:theirs,
  'customers/a/transactions/x':mine,'customers/b/transactions/x':theirs,
  'suppliers/a/transactions/x':mine,'suppliers/b/transactions/x':theirs,
  'products/a/reviews/x':mine,'products/b/reviews/x':theirs,
  'shared_carts/a':mine, 'activation_logs/b':theirs,
  'sales/old':{name:'unscoped'}
 };
 for(const [key,uid,tenant] of [[a,'buyer',A],[a2,'second',A],[b,'different',B]]){
   rows['users/'+key]={tenantId:tenant,identityUid:uid,name:'user'};
   rows['buyer_identity/'+key]={uid,tenant};
   rows['users/'+key+'/daily_stats/today']={tenantId:tenant,total:1};
 }
 for(const table of business){rows[table+'/a']=mine;rows[table+'/b']=theirs;}
 await seed(rows);
 await t.test('no private access from a guest, an unassigned session or a disabled or expired grant', async()=>{
   for(const db of [guest,stranger,client('old'),client('off')]){
     for(const path of ['tenants/'+A,'orders/a','products/a','sales/a','users/'+a,'shared_carts/a']){
       await assertFails(read(db,path));
     }
     await assertFails(put(db,'sales/new',mine));
   }
 });
 await t.test('owner-only provisioning and tenant subscriptions',async()=>{
   await assertSucceeds(getDocs(collection(owner,'tenants')));
   await assertSucceeds(put(owner,'gd_access/other',grant(B)));
   await assertSucceeds(read(client('other'),'sales/b'));
   await assertSucceeds(deleteDoc(doc(owner,'gd_access/other')));
   await assertFails(read(client('other'),'sales/b'));
   await assertFails(put(owner,'gd_access/bad',grant(A,'superAdmin')));
   for(const db of [admin,stranger,buyer]){
     await assertFails(put(db,'gd_access/ma',grant(B)));
     await assertFails(put(db,'gd_owners/ma',{enabled:true}));
     await assertFails(edit(db,'tenants/'+A,{tier:'D'}));
     await assertFails(read(db,'tenants/'+B));
     await assertFails(getDocs(collection(db,'tenants')));
     await assertFails(put(db,'activation_logs/fake',mine));
   }
 });
 for(const table of business)await t.test(table+' is bound on reads, queries, create, overwrite and delete',async()=>{
   const db=table==='car_contracts'?cars:admin;
   const own=table+'/a',other=table+'/b';
   await assertSucceeds(read(db,own));
   assert.equal((await assertSucceeds(scoped(db,table,A))).size,1);
   await assertFails(read(db,other));
   await assertFails(scoped(db,table,B));
   await assertFails(getDocs(collection(db,table)));
   await assertFails(getDocs(query(collection(db,table),where('tenantId','in',[A,B]))));
   await assertFails(put(db,table+'/new',theirs));
   await assertFails(put(db,table+'/new',{name:'missing'}));
   await assertFails(edit(db,own,{tenantId:B}));
   await assertFails(edit(db,own,{tenantId:deleteField()}));
   await assertFails(put(db,other,mine));
   await assertFails(edit(db,other,{name:'changed'}));
   await assertFails(deleteDoc(doc(db,other)));
   await assertSucceeds(put(db,table+'/new',mine));
   if(table!=='audit_logs')await assertSucceeds(edit(db,table+'/new',{name:'local'}));
 });
 await t.test('transactions, reviews, warehouses and nested contracts follow their parent',async()=>{
   for(const table of ['customers','suppliers','products']){
     const suffix=table==='products'?'/reviews/x':'/transactions/x';
     await assertSucceeds(read(admin,table+'/a'+suffix));
     await assertFails(read(admin,table+'/b'+suffix));
     await assertFails(put(admin,table+'/b'+suffix,mine));
     await assertFails(put(admin,table+'/a'+suffix,theirs));
     await assertFails(put(admin,table+'/missing'+suffix,mine));
   }
   await assertSucceeds(read(admin,'tenants/'+A+'/warehouses/local'));
   await assertFails(read(admin,'tenants/'+B+'/warehouses/local'));
   await assertSucceeds(read(cars,'tenants/'+A+'/car_contracts/1'));
   assert.equal((await read(cars,'tenants/'+A+'/car_contracts/not-yet-created')).exists(),false);
   await assertFails(read(cars,'tenants/'+B+'/car_contracts/not-yet-created'));
   await assertSucceeds(scoped(cars,'tenants/'+A+'/car_contracts',A));
   await assertFails(scoped(cars,'tenants/'+B+'/car_contracts',B));
   await assertSucceeds(scoped(admin,'customers/a/transactions',A));
   await assertFails(scoped(admin,'customers/b/transactions',B));
   await assertFails(read(cars,'tenants/'+B+'/car_contracts/1'));
   await assertFails(put(cars,'tenants/'+A+'/car_contracts/2',theirs));
   await assertFails(put(cars,'tenants/'+B+'/car_contracts/2',mine));
   await assertFails(read(cashier,'tenants/'+A+'/car_contracts/1'));
   await assertFails(read(cars,'sales/a'));
   await assertSucceeds(read(cashier,'sales/a'));
   await assertFails(read(cashier,'sales/b'));
   await assertFails(read(admin,'sales/old'));
 });
 await t.test('an order stays with its original store and customer',async()=>{
   await assertSucceeds(scoped(admin,'orders',A));
   await assertSucceeds(edit(admin,'orders/a',{tracking:'shipped'}));
   await assertFails(read(admin,'orders/b'));
   await assertFails(edit(admin,'orders/a',{userId:b}));
   await assertFails(edit(admin,'orders/a',{tenantId:B}));
   await assertFails(edit(foreign,'orders/a',{status:'completed'}));
   await assertFails(deleteDoc(doc(admin,'orders/b')));
   await assertFails(getDocs(collection(admin,'orders')));
   await assertFails(scoped(admin,'orders',B));
   await assertSucceeds(read(buyer,'orders/a'));
   await assertFails(read(buyer,'orders/a2'));
   await assertFails(read(buyer,'orders/b'));
   await assertFails(scoped(buyer,'orders',A));
   await assertFails(edit(buyer,'orders/a',{status:'completed'}));
   await assertFails(put(buyer,'orders/new',{...theirs,userId:a,status:'active'}));
   await assertFails(put(buyer,'orders/new',{...mine,userId:a2,status:'active'}));
 });
 await t.test('only the shop admin can block and unblock its buyer, including active sessions',async()=>{
   const profile='users/'+a;
   const purchase={...mine,userId:a,status:'active'};
   await assertSucceeds(put(buyer,'orders/preBlock',purchase));
   for(const db of [buyer,cashier,foreign,stranger]) await assertFails(edit(db,profile,{isBlocked:true}));
   await assertFails(edit(admin,profile,{isBlocked:'true'}));
   await assertFails(edit(admin,profile,{isBlocked:true,identityUid:'ma'}));
   await assertSucceeds(edit(admin,profile,{isBlocked:true}));
   await assertSucceeds(read(buyer,profile));
   await assertFails(edit(buyer,profile,{isBlocked:false}));
   await assertFails(edit(buyer,profile,{cart:[]}));
   await assertFails(put(buyer,'orders/blocked',purchase));
   await assertFails(edit(buyer,'orders/preBlock',{address:'new'}));
   await assertSucceeds(read(admin,'orders/preBlock'));
   await assertSucceeds(edit(admin,profile,{isBlocked:false}));
   await assertSucceeds(put(buyer,'orders/unblocked',purchase));
 });
 await t.test('customer profiles require the right shop or verified owner',async()=>{
   await assertSucceeds(read(buyer,'users/'+a));
   await assertSucceeds(read(admin,'users/'+a));
   await assertFails(read(admin,'users/'+b));
   await assertFails(read(buyer,'users/'+a2));
   await assertFails(read(buyer,'users/'+b));
   await assertFails(read(buyer,'buyer_identity/'+a));
   await assertFails(put(buyer,'buyer_identity/'+a2,{uid:'buyer',tenant:A}));
   await assertFails(edit(admin,'users/'+a,{identityUid:'ma'}));
   await assertFails(edit(admin,'users/'+a,{tenantId:B}));
   await assertFails(put(admin,'users/'+b,mine));
   await assertFails(read(admin,'users/'+b+'/daily_stats/today'));
   await assertFails(edit(buyer,'users/'+a,{loyaltyPoints:2000}));
   await seed({['users/'+a]:{...mine,identityUid:'buyer',accountState:'pendingDeletion'}});
   await assertFails(edit(admin,'users/'+a,{isBlocked:false}));
   await assertFails(read(buyer,'orders/a'));
 });
 await t.test('public projections are readable without exposing private records or allowing publishing',async()=>{
   await seed({['public_stores/'+A]:{name:A},['public_stores/'+A+'/products/p']:{name:'catalog'}});
   await assertSucceeds(read(guest,'public_stores/'+A));
   await assertSucceeds(read(guest,'public_stores/'+A+'/products/p'));
   await assertFails(getDocs(collection(guest,'public_stores')));
   await assertFails(put(admin,'public_stores/'+B+'/products/p',mine));
   await assertFails(read(guest,'tenants/'+A));
   await assertFails(read(guest,'products/a'));
   await assertFails(read(guest,'coupons/a'));
 });
 await t.test('server-only collections stay private and arbitrary auth claims are insufficient',async()=>{
   const spoof=env.authenticatedContext('unassigned2',{tenantId:A,role:'admin'}).firestore();
   await assertFails(read(spoof,'sales/a'));
   for(const path of ['gd_owners/ma','gd_access/ma','buyer_deletions/'+a,
    'buyer_review_requests/'+a,'buyer_identity/'+a,'staff/x','roles/x','attendance/x',
    'pos_manager_setup/x','shared_carts/a','unknown/a']){
     await assertFails(read(admin,path));
     await assertFails(put(admin,path,mine));
   }
   await assertSucceeds(edit(admin,'tenants/'+A,{description:'valid'}));
   await assertFails(edit(admin,'tenants/'+A,{description:'bad',activationCode:'fake'}));
   await assertFails(edit(admin,'tenants/'+B,{description:'cross'}));
   await assertFails(edit(cashier,'tenants/'+A,{description:'not an admin'}));
   await assertFails(put(stranger,'tenants/fake',{isActive:true}));
   await assertFails(read(foreign,'tenants/'+A+'/activation_logs/one'));
   await assertSucceeds(put(admin,'tenants/'+A+'/coupons/one',mine));
   await assertFails(put(admin,'tenants/'+B+'/coupons/one',mine));
   await assertFails(read(foreign,'tenants/'+A+'/coupons/one'));
 });
 await t.test('old subcollections cannot be inherited when a parent ID is reused',async()=>{
   await assertSucceeds(deleteDoc(doc(admin,'customers/a')));
   await assertSucceeds(put(foreign,'customers/a',theirs));
   await assertFails(read(foreign,'customers/a/transactions/x'));
   await assertFails(read(admin,'customers/a/transactions/x'));
   await assertFails(put(foreign,'customers/a/transactions/x',theirs));
 });
 await t.test('mixed batch is rejected atomically',async()=>{
   const batch=writeBatch(admin);
   batch.update(doc(admin,'sales/a'),{name:'bad'});
   batch.update(doc(admin,'sales/b'),{name:'bad'});
   await assertFails(batch.commit());
   assert.equal((await read(admin,'sales/a')).data().name,'a');
   assert.equal((await read(foreign,'sales/b')).data().name,'b');
 });
 await t.test('two open listeners never receive each other’s changes, revocation stops the feed',async t=>{
   const feeds=new Map();
   function listen(uid,shop){
     const session=client(uid);
     const records=[];
     feeds.set(shop,records);
     const unsub=onSnapshot(query(collection(session,'sales'),where('tenantId','==',shop)),
       {includeMetadataChanges:true},snapshot=>{
         if(!snapshot.metadata.fromCache){
           records.push(snapshot.docs.map(row=>row.data()));
         }
       },error=>records.push(error.code));
     t.after(unsub);
   }
   async function until(predicate){
     for(let i=0;i<200;i++){
       if(predicate())return;
       await new Promise(resolve=>setTimeout(resolve,50));
     }
     assert.fail('timed out waiting for an authorized snapshot or permission denial');
   }
   const saw=(shop,name)=>feeds.get(shop).some(frame=>Array.isArray(frame)&&frame.some(row=>row.name===name));
   await seed({'gd_access/watchA':grant(A),'gd_access/watchB':grant(B)});
   listen('watchA',A);
   listen('watchB',B);
   await until(()=>saw(A,'a')&&saw(B,'b'));
   await edit(foreign,'sales/b',{name:'other-1'});
   await edit(admin,'sales/a',{name:'mine-1'});
   await until(()=>saw(A,'mine-1')&&saw(B,'other-1'));
   await deleteDoc(doc(owner,'gd_access/watchA'));
   await edit(admin,'sales/a',{name:'after-revocation'});
   await edit(foreign,'sales/b',{name:'other-2'});
   await until(()=>feeds.get(A).includes('permission-denied')&&saw(B,'other-2'));
   assert.equal(saw(A,'after-revocation'),false);
   for(const [shop,records] of feeds){
     for(const frame of records){
       if(frame==='permission-denied'){assert.equal(shop,A);continue;}
       assert.ok(frame.every(row=>row.tenantId===shop));
     }
   }
 });
 await t.test('collection groups, untrusted public lookups and nested writes cannot span shops',async()=>{
   for(const key of ['transactions','car_contracts','reviews']){
     await assertFails(getDocs(collectionGroup(admin,key)));
   }
   await assertFails(getDocs(query(collection(stranger,'tenants'),where('activationCode','==','demo'))));
   await assertFails(put(admin,'tenants/'+B+'/warehouses/new',mine));
   await assertFails(put(admin,'tenants/'+A+'/warehouses/new',theirs));
   await assertFails(edit(admin,'users/'+b+'/daily_stats/today',{total:999}));
   await assertFails(put(admin,'orders/b',{...mine,userId:a}));
   await assertFails(edit(admin,'gd_access/mb',{tenantId:A}));
   await assertFails(put(foreign,'users/'+a+'/transactions/fake',theirs));
 });
 await t.test('revoking access and disabling the shop take effect on the next server read',async()=>{
   await seed({'gd_access/ma':{...grant(A),enabled:false}});
   await assertFails(read(admin,'sales/a'));
   await seed({['tenants/'+A]:{isActive:false}});
   await assertFails(read(cashier,'sales/a'));
   await assertFails(read(cars,'tenants/'+A+'/car_contracts/1'));
   await assertSucceeds(read(foreign,'sales/b'));
 });
});
