import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {LanStore,Conflict} from './store.mjs';

test('old files gain an open-shift lookup without changing revisions or blocking the next shift',()=>{
  const dir=mkdtempSync(join(tmpdir(),'gd-index-'));
  const file=join(dir,'old.sqlite');
  let store=new LanStore(file,'qa');
  try{
    store.db.exec('DROP INDEX IF EXISTS attendance_open_staff');
    const punch={tenantId:'qa',staffId:'s',staffName:'Test',checkIn:'2026-12-01T09:00Z'};
    const record=(id,body,base=0)=>({collection:'attendance',id,base,body:{...body,id}});
    store.commit({id:'first',writes:[
      {collection:'staff',id:'s',base:0,body:{id:'s',tenantId:'qa'}},
      record('a',punch)
    ]});
    store.db.prepare("INSERT INTO documents(collection,id,body) VALUES('attendance','past',?)")
      .run(JSON.stringify({...punch,id:'past',checkOut:'2026-12-01T11:00Z'}));
    const before=store.changes(0);
    store.db.close();store=new LanStore(file,'qa');
    assert.deepEqual(store.changes(0),before);
    const plans=[];
    const prepare=store.db.prepare.bind(store.db);
    store.db.prepare=sql=>{
      if(sql.startsWith('SELECT 1 FROM documents')&&sql.includes('attendance')){
        plans.push(...prepare('EXPLAIN QUERY PLAN '+sql).all('b','s').map(row=>row.detail));
      }
      return prepare(sql);
    };
    const open={id:'next',writes:[record('b',{...punch,checkOut:null})]};
    assert.throws(()=>store.commit(open),Conflict);
    store.commit({id:'end',writes:[record('a',{...punch,checkOut:'2026-12-01T12:00Z'},before[1].revision)]});
    const [second]=store.commit(open);
    assert.equal(second.body.id,'b');
    assert.throws(()=>store.commit({id:'third',writes:[record('c',punch)]}),Conflict);
    assert.match(plans.join(';'),/SEARCH documents USING (?:COVERING )?INDEX attendance_open_staff/);
  }finally{store.db.close();rmSync(dir,{recursive:true,force:true});}
});
