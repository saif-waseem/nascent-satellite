import {test} from 'node:test';
import assert from 'node:assert/strict';
import {LanStore} from './store.mjs';
import {transfer} from './transfer.mjs';
test('tier import is repeatable and never replays a sale or payment',t=>{
 const s=new LanStore(':memory:','t');t.after(()=>s.db.close());
 const row=(collection,id,fields)=>({collection,id,body:{id,tenantId:'t',...fields}});
 const rows=[row('sales','a',{receiptNumber:'99'}),row('customers','c',{balance:9}),row('debts','d',{account:'c',amount:3,type:'payment'})];
 const first=transfer(s,'pos',rows);
 assert.deepEqual(transfer(s,'pos',rows),first);
 assert.equal(first[0].body.balance,9);
 assert.equal(s.db.prepare("select number from sequences where collection='sales'").get().number,99);
 assert.throws(()=>transfer(s,'pos',[row('products','x',{}),row('customers','c',{balance:10})]));
 assert.throws(()=>transfer(s,'pos',[row('sales','b',{tenantId:'other'})]));
 assert.deepEqual(transfer(s,'pos'),first);
 transfer(s,'cars',[row('contracts','c',{contractNumber:'24'})]);
 assert.equal(s.commit({id:'new',writes:[{...row('contracts','e',{}),base:0}]})[0].body.contractNumber,'25');
 assert.deepEqual(transfer(s,'pos'),first);
});