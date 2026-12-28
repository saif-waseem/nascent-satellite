// Run via Test-PackagedClients.ps1 with a locally built, trusted Windows package.
import assert from 'node:assert/strict';
import test from 'node:test';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import {tmpdir} from 'node:os';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import https from 'node:https';

const bundle=process.argv[2];
const load=name=>import(pathToFileURL(join(bundle,name)).href);
const {LanStore}=await load('store.mjs');
const {serve}=await load('server.mjs');
const {transfer}=await load('transfer.mjs');
const shop='QA206';
const read=file=>JSON.parse(readFileSync(file,'utf8').replace(/^\uFEFF/,''));
const write=(collection,id,body,base=0)=>({collection,id,base,body:{...body,id,tenantId:shop}});

test('Two paired clients per module preserve receipt, balance, stock, shifts and contract numbers',async()=>{
  const dir=mkdtempSync(join(tmpdir(),'gd-acceptance-'));
  let store,server;
  async function stop(){
    if(server?.listening){
      server.closeAllConnections();
      await new Promise(resolve=>server.close(resolve));
    }
    store?.db.close();
    store=null;
  }
  try{
    const pair=module=>read(execFileSync('pwsh',['-NoProfile','-File',join(bundle,'New-Pairing.ps1'),
      '-Tenant',shop,'-Address','127.0.0.1','-Module',module,'-Directory',dir],{encoding:'utf8'}).trim());
    const profiles=['pos','pos','cars','cars'].map(pair);
    const config=read(join(dir,shop,'server.json'));
    async function start(){
      store=new LanStore(config.database,shop);
      server=serve(store,{key:readFileSync(config.key),cert:readFileSync(config.cert)},config.devices,{},join(dir,shop));
      await new Promise((resolve,reject)=>server.once('error',reject).listen(0,'127.0.0.1',resolve));
    }
    await start();
    function request(client,command,expected=200){
      const profile=profiles[client];
      return new Promise((resolve,reject)=>{
        const req=https.request({
          host:'127.0.0.1',port:server.address().port,agent:false,ca:profile.certificate,
          path:command?'/v1/commit':'/v1/changes?after=0',method:command?'POST':'GET',
          headers:{authorization:'Bearer '+profile.token},
        },res=>{
          let body='';res.setEncoding('utf8');
          res.on('data',chunk=>body+=chunk);
          res.on('end',()=>{
            try{assert.equal(res.statusCode,expected,body);resolve(JSON.parse(body).rows);}
            catch(e){reject(e);}
          });
        });
        req.setTimeout(5000,()=>req.destroy(Error('local request timed out')));
        req.on('error',reject);
        req.end(command?JSON.stringify({tenant:shop,...command}):null);
      });
    }
    const commit=(n,id,...writes)=>request(n,{id,writes});
    const records=async n=>(await request(n)).filter(r=>r.body!=null);
    const seed=await commit(0,'seed',write('products','book',{stockQuantity:7}),write('customers','buyer',{balance:20}));
    assert.deepEqual(await records(1),seed);
    const invoice={id:'sell',sale:{id:'s1',tenantId:shop,customerId:'buyer',paidAmount:15,totalAmount:35,
      items:[{productId:'book',quantity:2}]}};
    const sale=await request(1,invoice);
    const [ca,cb]=await Promise.all([2,3].map(i=>commit(i,'contract',write('contracts','car'+i,{name:'عقد تجريبي'}))));
    assert.deepEqual([ca[0].body.contractNumber,cb[0].body.contractNumber].sort(),['1','2']);
    const car=ca[0];
    const update=write('contracts',car.id,{...car.body,name:'تعديل',contractNumber:'99'},car.revision);
    const changed=await commit(3,'change',update);
    assert.equal(changed[0].body.contractNumber,car.body.contractNumber);
    await request(2,{id:'stale',writes:[update]},409);
    await request(0,{id:'other',writes:[update]},403);
    await request(3,{id:'other',writes:[write('products','other',{})]},403);
    await commit(1,'shift',write('shifts','shift',{staffId:'s',openedAt:'2026-01-01T10:00:00Z'}));
    await stop(); await start();
    assert.deepEqual(await request(1,invoice),sale);
    const pos=await records(0),cars=await records(2);
    assert.deepEqual(await records(1),pos);
    assert.deepEqual(await records(3),cars);
    assert.equal(pos.find(r=>r.collection==='customers').body.balance,40);
    assert.equal(pos.find(r=>r.collection==='products').body.stockQuantity,5);
    assert.equal(pos.filter(r=>r.collection==='sales').length,1);
    assert.equal(pos.filter(r=>r.collection==='shifts').length,1);
    assert.equal(pos.some(r=>r.collection==='contracts'),false);
    assert.equal(cars.length,2);
    assert.ok(cars.every(r=>r.collection==='contracts'));
    assert.equal(cars.find(r=>r.id===car.id).body.name,'تعديل');
    for(const module of ['pos','cars']){
      const snapshot=transfer(store,module);
      const replacement=new LanStore(':memory:',shop);
      try {
        assert.deepEqual(transfer(replacement,module,snapshot),snapshot);
        assert.deepEqual(transfer(replacement,module,snapshot),snapshot);
        assert.deepEqual(transfer(replacement,module==='pos'?'cars':'pos'),[]);
      }finally{replacement.db.close();}
    }
  }finally{
    await stop();
    rmSync(dir,{recursive:true,force:true});
  }
});
