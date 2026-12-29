import {test} from 'node:test';
import assert from 'node:assert/strict';
import {LanStore} from './store.mjs';
import {DatabaseSync} from 'node:sqlite';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {mkdtempSync,rmSync} from 'node:fs';

test('encoded pages use current SQLite rows even after external changes, deletion and reuse',()=>{
  const dir=mkdtempSync(join(tmpdir(),'gd-page-')),path=join(dir,'a.sqlite');
  const a=new LanStore(path,'a'),b=new LanStore(':memory:','b'),external=new DatabaseSync(path);
  try{
    for(const store of [a,b]){
      const write=(collection,id)=>({collection,id,base:0,body:{id,tenantId:store.tenant,stockQuantity:1}});
      store.commit({id:'one',writes:[write('products','p'),write('contracts','c')]});
    }
    const page=(store,module)=>JSON.parse(store.encodedPage(0,module).json);
    for(const store of [a,b,a])for(const module of ['pos','cars']){
      assert.deepEqual(page(store,module),store.changes(0).filter(r=>(r.collection==='contracts')===(module==='cars')));
      assert.equal(store.encodedPage(0,module).cursor,2);
    }
    external.exec("UPDATE documents SET body=json_set(body,'$.stockQuantity',7) WHERE id='p'");
    assert.equal(page(a,'pos')[0].body.stockQuantity,7);
    external.exec("UPDATE documents SET body=NULL WHERE id='p'");
    assert.equal(page(a,'pos')[0].body,null);
    assert.equal(page(b,'pos')[0].body.stockQuantity,1);
    assert.throws(()=>a.encodedPage(0,'other'));
    assert.equal(a.encodedPage(2,'pos').json,'[]');
  }finally{external.close();a.db.close();b.db.close();rmSync(dir,{recursive:true,force:true});}
});
