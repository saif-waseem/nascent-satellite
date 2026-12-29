// Synthetic loopback only. Node 24 and pwsh. No real database, pairing or external endpoint.
import assert from 'node:assert/strict';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync,fork} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {createHash,randomBytes} from 'node:crypto';
import {once} from 'node:events';
import https from 'node:https';
import {LanStore} from '../lan/store.mjs';
import {serve} from '../lan/server.mjs';

const tenant='TEST013', host='127.0.0.1', script=fileURLToPath(import.meta.url);
const read=p=>JSON.parse(readFileSync(p,'utf8').replace(/^\uFEFF/,''));
const round=n=>Math.round(n*100)/100;
const now=()=>performance.now();

async function serverMain(){
  const [{dir,n}]=await once(process,'message');
  const cfg=read(join(dir,tenant,'server.json'));
  assert.equal(cfg.address,host);
  const store=new LanStore(join(dir,'test-'+n+'.sqlite'),tenant);
  const db=store.db;
  const server=serve(store,{key:readFileSync(cfg.key),cert:readFileSync(cfg.cert)},[]);
  const keys=Array.from({length:n},()=>randomBytes(32).toString('hex'));
  const grant=db.prepare("INSERT INTO lan_devices VALUES(?,'pos',?,?)");
  const put=db.prepare('INSERT INTO documents(collection,id,body) VALUES(?,?,?)');
  const seed=(collection,id,body)=>put.run(collection,id,JSON.stringify({...body,id,tenantId:tenant}));
  db.exec('BEGIN');
  keys.forEach((key,i)=>grant.run(createHash('sha256').update(key).digest('hex'),'qa'+i,Date.now()));
  for(let i=0;i<20000;i++)seed('attendance','old'+i,{staffId:'past'+i%200,staffName:'Test',checkIn:'2026-01-01T08:00Z',checkOut:'2026-01-01T16:00Z'});
  for(let i=0;i<1000;i++)seed('products','p'+i,{stockQuantity:5000,name:'synthetic product '+i,price:25});
  for(let i=0;i<1000;i++)seed('staff','s'+i,{isActive:true,name:'Synthetic '+i});
  seed('customers','buyer',{balance:0});
  db.exec('COMMIT');
  const cursor=db.prepare('SELECT max(revision) r FROM documents').get().r;
  let dbMs=0,attMs=0;
  for(const fn of ['commit','changes','validateAttendance',...(store.encodedPage?['encodedPage']:[])]){
    const original=store[fn];
    store[fn]=function(...args){
      const t=now();
      try{return original.apply(this,args);}
      finally{if(fn==='validateAttendance')attMs+=now()-t;else dbMs+=now()-t;}
    };
  }
  server.listen(0,host);await once(server,'listening');
  process.send({keys,port:server.address().port,cursor});
  await once(process,'message');
  dbMs=attMs=0;
  const cpu=process.cpuUsage(),start=now();
  let rss=process.memoryUsage.rss();
  const timer=setInterval(()=>rss=Math.max(rss,process.memoryUsage.rss()),50);
  process.send('ready');
  await once(process,'message');
  clearInterval(timer);
  const elapsed=now()-start,c=process.cpuUsage(cpu);
  const result={cpuPctOneCore:round((c.user+c.system)/10/elapsed),rssMiB:round(Math.max(rss,process.memoryUsage.rss())/1048576),
    storeBusyPct:round(100*dbMs/elapsed),attendanceMs:round(attMs)};
  server.closeAllConnections();server.close();db.close();
  const reopened=new LanStore(join(dir,'test-'+n+'.sqlite'),tenant);
  const q=sql=>reopened.db.prepare(sql).get();
  const totals=q(`SELECT count(*) sales,count(distinct json_extract(body,'$.receiptNumber')) receipts
    FROM documents WHERE collection='sales'`);
  const stocks=q("SELECT sum(5000-json_extract(body,'$.stockQuantity')) deducted FROM documents WHERE collection='products'");
  const balance=q("SELECT json_extract(body,'$.balance') owed FROM documents WHERE collection='customers'");
  const checks=q("SELECT count(*) clocks FROM documents WHERE collection='attendance' AND id LIKE 'clock%'");
  const ops=q('SELECT count(*) ops FROM applied');
  const ids=reopened.db.prepare("SELECT id FROM documents WHERE collection IN ('sales','attendance') AND id NOT LIKE 'old%'").all().map(r=>r.id);
  reopened.db.close();
  process.send({result,totals:{...totals,...stocks,...balance,...checks,...ops},ids});process.disconnect();
}

async function stage(n,dir,cert){
  const child=fork(script,['worker'],{stdio:['ignore','inherit','inherit','ipc']});
  const receive=()=>new Promise((resolve,reject)=>{
    const fail=()=>reject(Error('server exited'));
    child.once('exit',fail);
    child.once('message',m=>{child.off('exit',fail);resolve(m);});
  });
  const agents=[];
  try{
    child.send({dir,n});
    const {keys,port,cursor}=await receive();
    const cursors=Array(n).fill(cursor);
    for(let i=0;i<n;i++)agents.push(new https.Agent({keepAlive:true,maxSockets:1,ca:cert}));
    const request=(i,body)=>new Promise((resolve,reject)=>{
      const req=https.request({host,port,agent:agents[i],headers:{authorization:'Bearer '+keys[i]},
        method:body?'POST':'GET',path:body?'/v1/commit':'/v1/changes?after='+cursors[i]},res=>{
        let text='';res.setEncoding('utf8');res.on('data',chunk=>text+=chunk);
        res.on('error',reject);res.on('end',()=>{
          try{
            assert.equal(res.statusCode,200,text);
            const msg=JSON.parse(text);
            if(!body && msg.cursor)cursors[i]=msg.cursor;
            resolve(msg);
          }catch(e){reject(e);}
        });
      });
      req.setTimeout(30000,()=>req.destroy(Error('timeout')));
      req.on('error',reject);req.end(body?JSON.stringify(body):null);
    });
    for(let b=0;b<n;b+=40)await Promise.all(keys.slice(b,b+40).map((_,j)=>request(b+j)));
    child.send('start');await receive();
    const times=[],expected=[],errors=[];
    let sales=0,clocks=0,replays=0;
    const t0=now();
    await Promise.all(keys.map(async(_,i)=>{
      let last;
      for(let step=0;step<Math.max(10,1000/n);step++){
        const k=(step+i)%10,uid=i+'-'+step;
        let cmd;
        if(k===0){
          const id='sale'+uid;
          cmd={tenant,id,sale:{id,tenantId:tenant,customerId:'buyer',paidAmount:20,totalAmount:25,items:[{productId:'p'+(i%5),quantity:1}]}};
          expected.push(id);sales++;last=cmd;
        }else if(k===1 && last){
          cmd=last;replays++;
        }else if(k===5 && i%2===0){
          const id='clock'+uid;
          cmd={tenant,id,writes:[{collection:'attendance',id,base:0,body:{tenantId:tenant,id,staffName:'Test',staffId:'s'+(i+n*Math.floor(step/10)),checkIn:'2026-11-01T08:00Z'}}]};
          expected.push(id);clocks++;
        }
        const start=now();
        try{await request(i,cmd);}catch(e){errors.push(e.message);}
        times.push(now()-start);
      }
    }));
    const duration=now()-t0;
    child.send('stop');
    const {totals,result,ids}=await receive();
    times.sort((a,b)=>a-b);
    const pct=f=>round(times[Math.ceil(f*times.length)-1]);
    console.log(JSON.stringify({n,requests:times.length,ms:round(duration),rps:round(times.length*1000/duration),
      p50:pct(.5),p95:pct(.95),p99:pct(.99),errors:errors.length,replays,...result,...totals}));
    assert.equal(errors.length,0,errors[0]);
    assert.deepEqual(totals,{sales,receipts:sales,deducted:sales,owed:sales*5,clocks,ops:sales+clocks});
    assert.deepEqual(ids.sort(),expected.sort());
  }finally{
    agents.forEach(a=>a.destroy());
    if(child.connected)child.kill();
    if(child.exitCode===null&&child.signalCode===null)await once(child,'exit');
  }
}

if(process.argv[2]==='worker'&&process.send)await serverMain();
else{
  const dir=mkdtempSync(join(tmpdir(),'gd-perf-'));
  try{
    const profile=read(execFileSync('pwsh',['-NoProfile','-File',fileURLToPath(new URL('../lan/New-Pairing.ps1',import.meta.url)),
      '-Tenant',tenant,'-Address',host,'-Directory',dir],{encoding:'utf8'}).trim());
    for(const n of [10,100,1000])await stage(n,dir,profile.certificate);
  }finally{rmSync(dir,{recursive:true,force:true,maxRetries:3});}
}
