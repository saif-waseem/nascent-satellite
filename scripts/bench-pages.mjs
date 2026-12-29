// Synchronous server-side work only. Same cursor for a burst of 1,000 clients.
import {LanStore} from '../lan/store.mjs';
import assert from 'node:assert/strict';
const store=new LanStore(':memory:','test');
try{
  const writes=Array.from({length:200},(_,i)=>({collection:'products',id:'p'+i,base:0,body:{id:'p'+i,
    tenantId:'test',name:'test'+i,price:1000,stockQuantity:i,variants:[{color:'Default',size:'Default',stock:i}]}}));
  const rows=store.commit({id:'seed',writes});
  const expected=JSON.stringify(store.changes(0));
  assert.deepEqual(JSON.parse(expected),rows);
  const start=performance.now();
  for(let i=0;i<1000;i++){
    const result=store.encodedPage?store.encodedPage(0,'pos').json:JSON.stringify(store.changes(0));
    assert.ok(result===expected);
  }
  console.log({ms:Math.round(performance.now()-start)});
}finally{store.db.close();}
