import {createHash,randomInt,randomBytes,X509Certificate} from 'node:crypto';
import dgram from 'node:dgram';
import {readFileSync} from 'node:fs';
import {hostname} from 'node:os';
import {pathToFileURL} from 'node:url';
import {DatabaseSync} from 'node:sqlite';

export function pairing(db){
  db.exec(`CREATE TABLE IF NOT EXISTS lan_invites(module TEXT PRIMARY KEY,hash TEXT,until INTEGER,tries INTEGER);
    CREATE TABLE IF NOT EXISTS lan_devices(digest TEXT PRIMARY KEY,module TEXT,name TEXT,seen INTEGER);`);
  return {
    issue(module){
      if(!['pos','cars'].includes(module))throw Error('Invalid module');
      const pin=String(randomInt(1000000)).padStart(6,'0');
      db.prepare('INSERT OR REPLACE INTO lan_invites VALUES(?,?,?,5)').run(module,hash(pin),Date.now()+300000);
      return pin;
    },
    redeem(module,pin,name){
      if(!/^\d{6}$/.test(pin)||typeof name!=='string'||!name.trim()||name.length>60)return null;
      db.exec('BEGIN IMMEDIATE');
      try{
        const row=db.prepare('UPDATE lan_invites SET tries=tries-1 WHERE module=? AND until>? AND tries>0 RETURNING hash').get(module,Date.now());
        let token=null;
        if(row?.hash===hash(pin)){
          db.prepare('DELETE FROM lan_invites WHERE module=?').run(module);
          token=randomBytes(32).toString('hex');
          db.prepare('INSERT INTO lan_devices VALUES(?,?,?,?)').run(hash(token),module,name.trim(),Date.now());
        }
        db.exec('COMMIT');return token;
      }catch(e){db.exec('ROLLBACK');throw e;}
    },
    device(digest){
      const d=db.prepare('SELECT * FROM lan_devices WHERE digest=?').get(digest);
      if(d && Date.now()-d.seen>5000)db.prepare('UPDATE lan_devices SET seen=? WHERE digest=?').run(Date.now(),digest);
      return d;
    }
  };
}
const hash=value=>createHash('sha256').update(value).digest('hex');
export function discover(cfg){
  const socket=dgram.createSocket({type:'udp4',reuseAddr:true});
  socket.on('error',()=>socket.close());
  socket.on('message',(bytes,peer)=>{
    if(bytes.toString()!=='GDART/1 '+cfg.tenant)return;
    socket.send(Buffer.from(JSON.stringify({name:hostname(),port:cfg.port,tenant:cfg.tenant})),peer.port,peer.address);
  });
  socket.bind(18743);
  return socket;
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  const [file,module,action]=process.argv.slice(2);
  const cfg=JSON.parse(readFileSync(file,'utf8').replace(/^\uFEFF/,''));
  const db=new DatabaseSync(cfg.database);db.exec('PRAGMA busy_timeout=5000');
  const manager=pairing(db);
  const cert=new X509Certificate(readFileSync(cfg.cert));
  const fingerprint=cert.fingerprint256.replaceAll(':','').slice(0,16);
  console.log(JSON.stringify({address:cfg.address+':'+cfg.port,fingerprint,name:hostname(),pin:action==='issue'?manager.issue(module):null,
    devices:db.prepare('SELECT name,seen FROM lan_devices WHERE module=? ORDER BY seen DESC').all(module)}));db.close();
}
