import assert from 'node:assert/strict';
import {test} from 'node:test';
import {LanStore} from './store.mjs';
import {serve} from './server.mjs';
import {createHash, randomBytes} from 'node:crypto';
import {readFileSync,mkdtempSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import https from 'node:https';
import {execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

test('two independent TLS clients, one remaining item, ACK retry, restart and tenant isolation', async t=>{
  const dir=mkdtempSync(join(tmpdir(),'gd-lan-'));

  const script=fileURLToPath(new URL('./New-Pairing.ps1',import.meta.url));
  const p=JSON.parse(readFileSync(execFileSync('pwsh',['-NoProfile','-File',script,'-Tenant','test','-Address','127.0.0.1','-Directory',dir],{encoding:'utf8'}).trim(),'utf8'));
  const cfg=JSON.parse(readFileSync(join(dir,'test','server.json'),'utf8'));
  const token2=randomBytes(32).toString('hex');
  cfg.devices.push({module:'pos',digest:createHash('sha256').update(token2).digest('hex')});
  let db,server,port;
  async function start(){
    db=new LanStore(cfg.database,'test');
    server=serve(db,{key:readFileSync(cfg.key),cert:p.certificate},cfg.devices);
    await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
    port=server.address().port;
  }
  const stop=async()=>{server.closeAllConnections();await new Promise(r=>server.close(r));db.db.close();};
  await start();t.after(async()=>{await stop();rmSync(dir,{force:true,recursive:true});});
  function request(token,command,path='/v1/commit'){
    return new Promise((resolve,reject)=>{
      const req=https.request({host:'127.0.0.1',port,path,method:command?'POST':'GET',ca:p.certificate,agent:false,headers:{authorization:'Bearer '+token}},res=>{
        let text='';res.on('data',chunk=>text+=chunk);res.on('end',()=>resolve({status:res.statusCode,...JSON.parse(text)}));
      });req.on('error',reject);req.end(command?JSON.stringify(command):null);
    });
  }
  const seed={tenant:'test',id:'add',writes:[{collection:'products',id:'book',base:0,body:{id:'book',tenantId:'test',stockQuantity:1}}]};
  assert.equal((await request(p.token,seed)).status,200);
  const personnel={tenant:'test',id:'staff-save',writes:[
    {collection:'roles',id:'r',base:0,body:{id:'r',tenantId:'test',name:'reports',permissions:['viewReports']}},
    {collection:'staff',id:'s',base:0,body:{id:'s',tenantId:'test',roleName:'reports'}}
  ]};
  assert.equal((await request(p.token,personnel)).status,200);
  const branch=await request(token2,null,'/v1/changes?after=0');
  const role=branch.rows.find(r=>r.collection==='roles');
  assert.equal(role.body.name,branch.rows.find(r=>r.collection==='staff').body.roleName);
  assert.equal((await request(token2,{tenant:'test',id:'role-edit',writes:[
    {collection:'roles',id:'r',base:role.revision,body:{...role.body,permissions:[]}}
  ]})).status,200);
  const commands=[0,1].map(n=>({tenant:'test',id:'invoice'+n,sale:{id:'sale'+n,tenantId:'test',items:[{productId:'book',quantity:1}]}}));
  const tokens=[p.token,token2];
  const results=await Promise.all(commands.map((c,i)=>request(tokens[i],c)));
  assert.deepEqual(results.map(r=>r.status).sort(),[200,409]);
  const winner=results.findIndex(r=>r.status===200);
  const serial=results[winner].rows.at(-1).body.receiptNumber;
  await stop();await start();
  const retry=await request(tokens[winner],commands[winner]);
  assert.equal(retry.rows.at(-1).body.receiptNumber,serial);
  const snapshot=await request(token2,null,'/v1/changes?after=0');
  assert.deepEqual((await request(p.token,null,'/v1/changes?after=0')).rows.find(r=>r.collection==='roles').body.permissions,[]);
  assert.equal(snapshot.rows.find(r=>r.collection==='products').body.stockQuantity,0);
  assert.equal(snapshot.rows.filter(r=>r.collection==='sales').length,1);
  assert.equal((await request('invalid',seed)).status,403);
  assert.equal((await request(p.token,{...seed,tenant:'other'})).status,403);
});
