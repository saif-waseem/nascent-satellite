// Loopback fixture for po/test/attendance_lan_integration.dart. All files live in the test's temporary directory.
import {execFileSync} from 'node:child_process';
import {readFileSync} from 'node:fs';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {createInterface} from 'node:readline';
import {createHash, randomBytes} from 'node:crypto';
import https from 'node:https';
import {LanStore} from '../lan/store.mjs';
import {serve} from '../lan/server.mjs';

const [, , dir, tier] = process.argv;
if (!dir || !['B','C_MONTHLY'].includes(tier)) throw Error('Missing fixture directory or tier');
const shop='test-'+tier;
const script=fileURLToPath(new URL('../lan/New-Pairing.ps1',import.meta.url));
const file=execFileSync('pwsh',['-NoProfile','-File',script,'-Tenant',shop,'-Address','127.0.0.1','-Directory',dir],{encoding:'utf8'}).trim();
const profile=JSON.parse(readFileSync(file,'utf8'));
const cfg=JSON.parse(readFileSync(join(dir,shop,'server.json'),'utf8'));
const other=randomBytes(32).toString('hex');
cfg.devices.push({module:'pos',digest:createHash('sha256').update(other).digest('hex')});
const db=new LanStore(cfg.database,shop);
db.commit({id:'setup',writes:[{collection:'staff',id:'s',base:0,body:{id:'s',tenantId:shop,name:'موظف',isActive:true}}]});
const server=serve(db,{key:readFileSync(cfg.key),cert:profile.certificate},cfg.devices,{pos:tier==='C_MONTHLY'},dir);
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
profile.url='https://127.0.0.1:'+server.address().port;
const request=(path,body)=>new Promise((resolve,reject)=>{
  const req=https.request(profile.url+path,{method:body?'POST':'GET',ca:profile.certificate,agent:false,headers:{authorization:'Bearer '+other}},res=>{
    let text='';res.setEncoding('utf8');res.on('data',s=>text+=s);res.on('end',()=>res.statusCode===200?resolve(JSON.parse(text)):reject(Error('Unexpected HTTP '+res.statusCode)));
  });
  req.on('error',reject);req.end(body?JSON.stringify(body):null);
});
const commands=createInterface({input:process.stdin});
console.log(JSON.stringify(profile));
try {
  for await (const line of commands){
    if (line==='stop')break;
    const state=await request('/v1/changes?after=0');
    const r=state.rows.find(r=>r.collection==='attendance' && r.id===line);
    if(!r || r.body.staffName!=='موظف' || r.body.checkOut!=null)throw Error('Second client did not see the original open punch');
    const result=await request('/v1/commit',{id:'close',tenant:shop,generation:state.generation,writes:[
      {collection:'attendance',base:r.revision,id:r.id,body:{...r.body,checkOut:'2026-12-01T17:00:00.000'}}
    ]});
    console.log(result.rows[0].body.id);
  }
} finally {
  server.closeAllConnections();
  await new Promise(resolve=>server.close(resolve));
  db.db.close();
}
