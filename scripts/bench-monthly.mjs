// Measure main-thread stalls while taking a verified backup. Fake remote only.
import {LanStore} from '../lan/store.mjs';
import {metadata,uploadDue} from '../lan/monthly.mjs';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes} from 'node:crypto';
import {setTimeout as delay} from 'node:timers/promises';
import assert from 'node:assert/strict';
const dir=mkdtempSync(join(tmpdir(),'gd-snapshot-'));
const store=new LanStore(join(dir,'qa.sqlite'),'test');
try{
  metadata(store.db);
  const put=store.db.prepare("INSERT INTO documents(collection,id,body) VALUES('sales',?,?)");
  store.db.exec('BEGIN');
  for(let i=0;i<25000;i++)put.run(String(i),JSON.stringify({id:String(i),tenantId:'test',receipt:i,items:[{productId:'p'+(i%50),quantity:2}],totalAmount:50}));
  store.db.exec('COMMIT');
  let gap=0,last=performance.now(),saved;
  const clock=setInterval(()=>{const now=performance.now();gap=Math.max(gap,now-last);last=now;},5);
  try{
    await delay(25);
    const start=performance.now();
    assert.equal(await uploadDue(store,'pos',randomBytes(32),async()=>({put:async(id,b)=>{saved=b;},get:async()=>saved}),new Date(Date.now()+1000)),true);
    const elapsed=performance.now()-start;
    await delay(25);
    console.log({backupMs:Math.round(elapsed),worstTimerGapMs:Math.round(gap),bytes:saved.length});
  }finally{clearInterval(clock);}
}finally{store.db.close();rmSync(dir,{recursive:true,force:true});}
