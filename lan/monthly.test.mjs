import test from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import {mkdtempSync,existsSync,readFileSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {LanStore} from './store.mjs';
import {metadata,status,uploadDue,restore,nextMonth} from './monthly.mjs';

test('verified monthly primary backup, offline retry and isolated restore to an existing and replacement master',async()=>{
  const root=mkdtempSync(join(tmpdir(),'gd-monthly-'));
  const store=new LanStore(join(root,'master'),'test'),replacement=new LanStore(join(root,'replacement'),'test');
  try{
    for(const s of [store,replacement])metadata(s.db);
    const add=(collection,id)=>store.commit({id,writes:[{collection,id,base:0,body:{id,tenantId:'test'}}]});
    add('customers','first');add('contracts','contract');
    store.commit({id:'clock',writes:[
      {collection:'staff',id:'worker',base:0,body:{id:'worker',tenantId:'test'}},
      {collection:'attendance',id:'time',base:0,body:{id:'time',tenantId:'test',staffId:'worker',staffName:'employee',checkIn:'2026-12-27T08:30:00Z',checkOut:null}}
    ]});
    const key=randomBytes(32),now=new Date(status(store.db,'pos').due);
    let saved,puts=0;
    const cloud={async put(id,bytes){saved=bytes;puts++},async get(){return saved;}};
    await assert.rejects(uploadDue(store,'pos',key,async()=>{throw Error('offline')},now));
    assert.equal(status(store.db,'pos').last,null);
    await assert.rejects(uploadDue(store,'pos',key,async()=>({...cloud,get:async()=>Buffer.from('broken')}),now));
    assert.equal(status(store.db,'pos').last,null);
    await uploadDue(store,'pos',key,async()=>cloud,now);
    assert.equal(await uploadDue(store,'pos',key,async()=>cloud,now),false);
    assert.equal(puts,1); // previously stored bytes verified on retry
    assert.equal(nextMonth('2028-01-31T12:00:00Z'),'2028-02-29T12:00:00.000Z');
    add('customers','second');const previous=status(store.db,'pos').generation;
    const safety=join(root,'safety');
    assert.throws(()=>restore(store,'cars',key,saved,safety));
    assert.throws(()=>restore(store,'pos',randomBytes(32),saved,safety));
    assert.equal(existsSync(safety),false);
    restore(store,'pos',key,saved,safety);
    assert.notEqual(status(store.db,'pos').generation,previous);
    const ids=s=>s.db.prepare('SELECT id FROM documents ORDER BY id').all().map(r=>r.id);
    assert.deepEqual(ids(store),['contract','first','time','worker']);
    restore(replacement,'pos',key,saved,join(root,'safety-new'));
    assert.deepEqual(ids(replacement),['first','time','worker']);
    const open=replacement.changes(0).find(r=>r.collection==='attendance');
    assert.equal(open.body.staffId,'worker');
    assert.equal(open.body.checkOut,null);
    replacement.commit({id:'end',writes:[{collection:'attendance',id:'time',base:open.revision,body:{...open.body,checkOut:'2026-12-27T12:30:00Z'}}]});
    restore(store,'pos',key,readFileSync(safety),join(root,'safety-again'));
    assert.deepEqual(ids(store),['contract','first','second','time','worker']);
  }finally{store.db.close();replacement.db.close();rmSync(root,{recursive:true,force:true});}
});

test('restart after lost ACK verifies the same encrypted object, generation change cancels completion',async()=>{
  const root=mkdtempSync(join(tmpdir(),'gd-retry-')),file=join(root,'master');
  let store=new LanStore(file,'test');
  try{
    metadata(store.db);
    const key=randomBytes(32),now=new Date(status(store.db,'pos').due);
    const objects=new Map();
    let attempts=0;
    const put=async(id,b)=>{objects.set(id,b);attempts++;throw Error('lost ACK');};
    await assert.rejects(uploadDue(store,'pos',key,async()=>({put}),now),/lost ACK/);
    assert.equal(status(store.db,'pos').last,null);
    store.db.close();
    store=new LanStore(file,'test');metadata(store.db);
    assert.equal(await uploadDue(store,'pos',key,async()=>({put,get:async id=>objects.get(id)}),now),true);
    assert.equal(attempts,1);
    const later=new Date(status(store.db,'pos').due);
    const update=async(id,b)=>{
      objects.set(id,b);
      store.db.exec("UPDATE backup_state SET generation='new' WHERE module='pos'");
    };
    await assert.rejects(uploadDue(store,'pos',key,async()=>({put:update,get:async id=>objects.get(id)}),later),/generation/);
    assert.equal(status(store.db,'pos').due,later.toISOString());
  }finally{store.db.close();rmSync(root,{recursive:true,force:true});}
});
