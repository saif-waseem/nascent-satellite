import https from 'node:https';
import { readFileSync, statSync, unlinkSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createHash, timingSafeEqual } from 'node:crypto';
import { pathToFileURL } from 'node:url';
import { LanStore, Conflict } from './store.mjs';

import { metadata, status, remote, uploadDue } from './monthly.mjs';
import {pairing,discover} from './pairing.mjs';
// The first manager is approved on the Windows primary. The desktop writes a
// short-lived, local receipt only after the owner code was redeemed successfully.
function allowPersonnel(store, data, configFolder, local) {
  const writes=data.writes;
  if (!Array.isArray(writes)||!writes.some(w=>['staff','roles'].includes(w.collection)))return true;
  if (writes.length!==1 || data.sale) return false;
  const w=writes[0], auth=data.personnel;
  if(!auth)return false;
  const records=table=>store.db.prepare('SELECT body FROM documents WHERE collection=? AND body IS NOT NULL').all(table).map(r=>JSON.parse(r.body));
  const roles=records('roles');
  const managers=records('staff').filter(s=>{
    if(!s.pinCode||s.isActive===false||s.tenantId!==store.tenant)return false;
    const name=String(s.roleName).toLowerCase();
    const custom=roles.find(r=>String(r.name).toLowerCase()===name);
    return custom?custom.permissions?.includes('manageSettings'):name==='admin';
  });
  if(auth.bootstrap===true){
    if(!local||!configFolder||managers.length||w.collection!=='staff'||w.base!==0||
       w.body?.roleName!=='admin'||!/^\d{4,6}$/.test(w.body?.pinCode??'')||!/^[a-f0-9-]{36}$/.test(w.id))return false;
    try{
      const receipt=join(configFolder,'manager-'+w.id+'.approval');
      const age=Date.now()-statSync(receipt).mtimeMs;
      if(age<0||age>60000||readFileSync(receipt,'utf8')!==w.id)return false;
      unlinkSync(receipt);
      return true;
    }catch{return false;}
  }
  const actor=managers.find(s=>s.id===auth.id&&s.pinCode===auth.pin);
  if(!actor)return false;
  if(w.collection==='staff' && w.id===actor.id && (w.body?.roleName!==actor.roleName || w.body?.isActive===false))return false;
  if(w.collection==='roles'&&w.body&&['admin','manager','cashier'].includes(String(w.body.name).trim().toLowerCase()))return false;
  return true;
}
export function serve(store, tls, devices, monthly = {}, configFolder = null) {
  metadata(store.db);
  const manager=pairing(store.db);
  const server = https.createServer(tls, async (req, res) => {
    function reply(status, data) {
      res.writeHead(status, {'content-type':'application/json; charset=utf-8','cache-control':'no-store'});
      res.end(JSON.stringify(data));
    }
    try {
      if(req.url==='/v1/pair' && req.method==='POST'){
        let size=0;const chunks=[];
        for await(const chunk of req){size+=chunk.length;if(size>1024)return reply(413,{});chunks.push(chunk);}
        const input=JSON.parse(Buffer.concat(chunks).toString());
        const token=input.tenant===store.tenant && manager.redeem(input.module,input.pin,input.name);
        return token?reply(200,{token}):reply(403,{error:'رمز غير صالح أو منتهي'});
      }
      const credential = String(req.headers.authorization ?? '').match(/^Bearer ([a-f0-9]{64})$/)?.[1];
      const hash = createHash('sha256').update(credential ?? '').digest();
      const device = credential && (devices.find(d => timingSafeEqual(Buffer.from(d.digest,'hex'),hash)) || manager.device(hash.toString('hex')));
      if (!device) return reply(403,{error:'الجهاز غير مقترن بالرئيسي'});
      const url = new URL(req.url,'https://localhost');
      if (url.pathname === '/v1/info' && req.method === 'GET') return reply(200,{tenant:store.tenant,module:device.module,personnel:device.module==='pos'?1:0});
      const allowed = c => device.module === 'cars' ? c === 'contracts' : c !== 'contracts';
      if (url.pathname === '/v1/changes' && req.method === 'GET') {
        const state=status(store.db,device.module);
        const page=store.encodedPage(Number(url.searchParams.get('after') ?? '0'),device.module);
        const header=JSON.stringify({generation:state.generation,backup:monthly[device.module]?{last:state.last,due:state.due}:null,cursor:page.cursor,more:page.more});
        res.writeHead(200,{'content-type':'application/json; charset=utf-8','cache-control':'no-store'});
        // page.json is made exclusively from JSON.stringify of database rows.
        return res.end(header.slice(0,-1)+',"rows":'+page.json+'}');
      }
      if (!['/v1/commit','/v1/personnel'].includes(url.pathname) || req.method !== 'POST') return reply(404,{error:'Unknown route'});
      let size=0;
      const chunks=[];
      for await (const chunk of req) {
        size+=chunk.length;
        if(size>8*1024*1024) return reply(413,{error:'Transaction too large'});
        chunks.push(chunk);
      }
      const data=JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if(data.tenant!==store.tenant || typeof data.id!=='string' || !data.id.length || (data.sale ? device.module!=='pos' : (!Array.isArray(data.writes) || data.writes.some(w=>!allowed(w.collection))))) return reply(403,{error:'بيانات اشتراك مختلف'});
      if((monthly[device.module] || data.generation) && data.generation!==status(store.db,device.module).generation)
        return reply(409,{error:'تغيّرت قاعدة الرئيسي. راجع المسودة قبل إعادة إدخالها.'});
      const personnel=Array.isArray(data.writes)&&data.writes.some(w=>['staff','roles'].includes(w.collection));
      if(personnel!==(url.pathname==='/v1/personnel'))return reply(403,{error:'استخدم مسار الموظفين المعتمد'});
      if(!allowPersonnel(store,data,configFolder,req.socket.localAddress===req.socket.remoteAddress))
        return reply(403,{error:'تحتاج صلاحية مدير معتمد لإدارة الموظفين'});
      delete data.personnel;
      return reply(200,{rows:store.commit({...data,id:device.digest+':'+data.id},data.generation?{value:data.generation,module:device.module}:null)});
    } catch(e) {
      reply(e instanceof Conflict ? 409 : e instanceof SyntaxError ? 400 : 500,{error:e instanceof Conflict ? e.message : 'تعذر تنفيذ المعاملة'});
    }
  });
  server.requestTimeout=15000;
  server.headersTimeout=10000;
  return server;
}

if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href) {
  const cfg=JSON.parse(readFileSync(process.argv[2],'utf8').replace(/^\uFEFF/,''));
  if(!Array.isArray(cfg.devices) || cfg.devices.some(d=>!['pos','cars'].includes(d.module)||!(/^[a-f0-9]{64}$/).test(d.digest))) throw Error('Invalid device configuration');
  const store=new LanStore(cfg.database,cfg.tenant);
  const monthly=cfg.monthlyFile?JSON.parse(readFileSync(cfg.monthlyFile,'utf8').replace(/^\uFEFF/,'')):{};
  const server=serve(store,{key:readFileSync(cfg.key),cert:readFileSync(cfg.cert),minVersion:'TLSv1.2'},cfg.devices,monthly,dirname(process.argv[2]));
  for(const [module,config] of Object.entries(monthly)){
    status(store.db,module);
    let busy=false;
    async function run(){
      if(busy)return;
      busy=true;
      try{await uploadDue(store,module,Buffer.from(config.recoveryKey,'hex'),()=>remote(config,cfg.tenant,module),new Date(),
        event=>console.log('Monthly backup',event));}
      catch(error){console.error('Monthly backup',module,error.message);}
      finally{busy=false;}
    }
    void run();setInterval(run,15*60*1000).unref();
  }
  discover(cfg);
  server.listen(cfg.port,cfg.address,()=>console.log('GD ART LAN:',server.address().address,server.address().port));
}
