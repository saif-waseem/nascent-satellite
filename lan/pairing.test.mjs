import {test} from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import https from 'node:https';
import {execFileSync} from 'node:child_process';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
import {LanStore} from './store.mjs';
import {serve} from './server.mjs';
import {pairing} from './pairing.mjs';

test('one-use invitations, retry budget, expiry, authenticated device and persisted device name',async t=>{
  const dir=mkdtempSync(join(tmpdir(),'gd-pin-'));
  const script=fileURLToPath(new URL('New-Pairing.ps1',import.meta.url));
  const profile=JSON.parse(readFileSync(execFileSync('pwsh',['-NoProfile','-File',script,'-Tenant','shop','-Address','127.0.0.1','-Directory',dir],{encoding:'utf8'}).trim(),'utf8'));
  const config=JSON.parse(readFileSync(join(dir,'shop','server.json')));
  const store=new LanStore(config.database,'shop');
  const db=new DatabaseSync(config.database),m=pairing(db);
  const server=serve(store,{key:readFileSync(config.key),cert:profile.certificate},config.devices);
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  t.after(async()=>{await new Promise(r=>server.close(r));db.close();store.db.close();rmSync(dir,{recursive:true,force:true});});
  async function request(route,body,token){
    return new Promise((resolve,reject)=>{
      const r=https.request({hostname:'127.0.0.1',port:server.address().port,path:route,method:body?'POST':'GET',ca:profile.certificate,headers:token?{authorization:'Bearer '+token}:{},agent:false},res=>{
        let text='';res.on('data',d=>text+=d);res.on('end',()=>resolve({status:res.statusCode,...JSON.parse(text)}));
      });r.on('error',reject);r.end(body?JSON.stringify(body):null);
    });
  }
  const pin=m.issue('pos'), input={tenant:'shop',module:'pos',name:'صندوق 2',pin};
  assert.equal((await request('/v1/pair',{...input,tenant:'other'})).status,403);
  assert.equal((await request('/v1/pair',{...input,module:'cars'})).status,403);
  const replies=await Promise.all([request('/v1/pair',input),request('/v1/pair',input)]);
  assert.deepEqual(replies.map(r=>r.status).sort(),[200,403]);
  const token=replies.find(r=>r.token).token;
  assert.equal((await request('/v1/info',null,token)).tenant,'shop');
  assert.equal(db.prepare('SELECT name FROM lan_devices').get().name,input.name);
  const second=m.issue('pos'),bad=second==='000000'?'000001':'000000';
  for(let n=0;n<5;n++)assert.equal(m.redeem('pos',bad,'test'),null);
  assert.equal(m.redeem('pos',second,'test'),null);
  const expired=m.issue('pos');db.exec('UPDATE lan_invites SET until=0');
  assert.equal(m.redeem('pos',expired,'test'),null);
});
