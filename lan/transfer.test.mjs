import {test} from 'node:test';
import assert from 'node:assert/strict';
import {LanStore} from './store.mjs';
import {transfer} from './transfer.mjs';
test('tier import is repeatable and never replays a sale or payment',t=>{
 const s=new LanStore(':memory:','t');t.after(()=>s.db.close());
 const row=(collection,id,fields)=>({collection,id,body:{id,tenantId:'t',...fields}});
 const rows=[row('sales','a',{receiptNumber:'99'}),row('roles','r',{name:'reports'}),row('staff','s',{roleName:'reports'}),row('customers','c',{balance:9}),row('debts','d',{account:'c',amount:3,type:'payment'})];
 const first=transfer(s,'pos',rows);
 assert.deepEqual(transfer(s,'pos',rows),first);
 assert.equal(first[0].body.balance,9);
 assert.equal(first.find(r=>r.collection==='roles').body.name,first.find(r=>r.collection==='staff').body.roleName);
 assert.equal(s.db.prepare("select number from sequences where collection='sales'").get().number,99);
 assert.throws(()=>transfer(s,'pos',[row('products','x',{}),row('customers','c',{balance:10})]));
 assert.throws(()=>transfer(s,'pos',[row('sales','b',{tenantId:'other'})]));
 assert.deepEqual(transfer(s,'pos'),first);
 transfer(s,'cars',[row('contracts','c',{contractNumber:'24'})]);
 assert.equal(s.commit({id:'new',writes:[{...row('contracts','e',{}),base:0}]})[0].body.contractNumber,'25');
 assert.deepEqual(transfer(s,'pos'),first);
});
test('attendance transfers preserve history, reject double check-in and roll back the entire import',t=>{
 const s=new LanStore(':memory:','test');t.after(()=>s.db.close());
 const record=(id,end=null)=>({collection:'attendance',id,body:{
   id,tenantId:'test',staffId:'worker',staffName:'test',checkIn:'2026-12-27T08:30:00Z',checkOut:end
 }});
 const rows=[record('a','2026-12-27T13:00:00Z'),record('b')];
 assert.deepEqual(transfer(s,'pos',rows),rows);
 assert.deepEqual(transfer(s,'pos',rows),rows);
 assert.throws(()=>transfer(s,'pos',[...rows,record('c','2026-12-27T14:00:00Z'),record('d')]));
 assert.deepEqual(transfer(s,'pos'),rows);
 assert.deepEqual(transfer(s,'cars'),[]);
});

test('a return transfer can only close the original open punch',t=>{
 const s=new LanStore(':memory:','t');t.after(()=>s.db.close());
 const entry=(id,checkOut=null)=>({collection:'attendance',id,body:{
   id,tenantId:'t',staffId:'s',staffName:'S',checkIn:'2026-12-27T09:00:00Z',checkOut
 }});
 transfer(s,'pos',[entry('a')]);
 const closed=entry('a','2026-12-27T10:00:00Z');
 const changed=structuredClone(closed);changed.body.staffId='other';
 assert.throws(()=>transfer(s,'pos',[changed]));
 assert.deepEqual(transfer(s,'pos',[entry('b'),closed]),[closed,entry('b')]);
 assert.throws(()=>transfer(s,'pos',[entry('a'),entry('b')]));
 assert.deepEqual(transfer(s,'pos'),[closed,entry('b')]);
});
