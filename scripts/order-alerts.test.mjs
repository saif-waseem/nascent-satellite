// Firestore query contract for gd_health/order_android/OrderWorker.kt.
// Only synthetic data on the fixed loopback emulator, no Android system calls.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { initializeTestEnvironment, assertFails } from '@firebase/rules-unit-testing';
import { collection, doc, setDoc, updateDoc, getDocs, query, where, orderBy,
  limit, serverTimestamp, Timestamp } from 'firebase/firestore';

const field = (shop, buyer=null) => 'gd' + (buyer===null?'a':'b') +
  createHash('sha256').update(JSON.stringify([shop,buyer])).digest('hex');
const start = Timestamp.fromMillis(0);
const check = (db, key, since=start) => getDocs(query(collection(db,'orders'),
  where(key,'>',since),orderBy(key,'desc'),limit(20)));
const ids = snapshot => snapshot.docs.map(d=>d.id).sort();

test('orders on the local emulator', async t => {
  const env = await initializeTestEnvironment({
    projectId:'demo-gd-pos',
    firestore:{host:'127.0.0.1',port:18786,rules:readFileSync('./firestore.rules','utf8')}
  });
  t.after(()=>env.cleanup());
  await env.clearFirestore();
  const admin=env.authenticatedContext('demo-merchant').firestore();
  const buyer=env.authenticatedContext('demo-buyer').firestore();
  const other=env.authenticatedContext('demo-other').firestore();
  const shop='متجر تجريبي', user=shop+'_1', second=shop+'_2';
  const adminKey=field(shop), userKey=field(shop,user);
  const place=(db,id,tenantId,userId)=>setDoc(doc(db,'orders',id),{
    tenantId,userId,status:'pending',[field(tenantId)]:serverTimestamp()
  });
  await t.test('guest cannot subscribe to order alerts',async()=>{
    await assertFails(check(env.unauthenticatedContext().firestore(),adminKey));
  });
  await place(buyer,'first',shop,user);
  await place(other,'second',shop,second);
  await place(other,'unrelated','demo-other-shop','demo-other-shop_1');
  const inbox=await check(admin,adminKey);
  await t.test('new orders appear only in the matching merchant query',async()=>{
    assert.deepEqual(ids(inbox),['first','second']);
    assert.deepEqual(ids(await check(buyer,userKey)),[]);
  });
  const marker=inbox.docs[0].get(adminKey);
  await updateDoc(doc(admin,'orders','first'),{tracking:'shipped',[userKey]:serverTimestamp()});
  await t.test('tracking change reaches the matching buyer without another new-order alert',async()=>{
    const updates=await check(buyer,userKey);
    assert.deepEqual(ids(updates),['first']);
    assert.equal(updates.docs[0].get('tracking'),'shipped');
    assert.deepEqual(ids(await check(other,field(shop,second))),[]);
    assert.deepEqual(ids(await check(admin,adminKey,marker)),[]);
    const cursor=updates.docs[0].get(userKey);
    assert.deepEqual(ids(await check(buyer,userKey,cursor)),[]);
    await updateDoc(doc(admin,'orders','first'),{status:'completed',[userKey]:serverTimestamp()});
    const again=await check(buyer,userKey,cursor);
    assert.deepEqual(ids(again),['first']);
    assert.equal(again.docs[0].get('status'),'completed');
  });
});
