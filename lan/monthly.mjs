import { createCipheriv, createDecipheriv, randomBytes, randomUUID } from 'node:crypto';
import { gzipSync, gunzipSync } from 'node:zlib';
import { writeFileSync } from 'node:fs';

function scope(module) {
  if (module === 'pos') return "collection <> 'contracts'";
  if (module === 'cars') return "collection = 'contracts'";
  throw Error('Unknown module');
}
export function metadata(db) {
  db.exec('CREATE TABLE IF NOT EXISTS backup_state(module TEXT PRIMARY KEY, generation TEXT NOT NULL, last TEXT, due TEXT NOT NULL)');
}
export function status(db,module) {
  scope(module);
  const lookup=db.prepare('SELECT generation,last,due FROM backup_state WHERE module=?');
  const existing=lookup.get(module);
  if(existing)return existing;
  db.prepare('INSERT OR IGNORE INTO backup_state VALUES(?,?,NULL,?)').run(module,randomUUID(),new Date().toISOString());
  return lookup.get(module);
}
function capture(store,module) {
  const db=store.db, where=scope(module);
  return {version:1,tenant:store.tenant,module,documents:db.prepare('SELECT collection,id,body FROM documents WHERE '+where).all(),
    sequences:db.prepare('SELECT * FROM sequences WHERE '+where).all(),
    applied:db.prepare("SELECT * FROM applied WHERE "+where.replace('collection',"json_extract(result,'$[0].collection')")).all()};
}
function encrypt(payload,key) {
  const iv=randomBytes(12), cipher=createCipheriv('aes-256-gcm',key,iv);
  const content=Buffer.concat([cipher.update(gzipSync(JSON.stringify(payload))),cipher.final()]);
  return Buffer.concat([iv,cipher.getAuthTag(),content]);
}
export function snapshot(store,module,key) {
  store.db.exec('BEGIN');
  try {const data=capture(store,module);store.db.exec('COMMIT');return encrypt(data,key);}
  catch(e){if(store.db.isTransaction)store.db.exec('ROLLBACK');throw e;}
}
export function restore(store,module,key,bytes,safetyFile) {
  const cipher=createDecipheriv('aes-256-gcm',key,bytes.subarray(0,12));
  cipher.setAuthTag(bytes.subarray(12,28));
  const data=JSON.parse(gunzipSync(Buffer.concat([cipher.update(bytes.subarray(28)),cipher.final()])));
  if(data.version!==1 || data.tenant!==store.tenant || data.module!==module)throw Error('Backup belongs to another subscription');
  const db=store.db, where=scope(module);
  db.exec('BEGIN IMMEDIATE');
  try {
    writeFileSync(safetyFile,encrypt(capture(store,module),key),{flag:'wx',mode:0o600,flush:true});
    db.exec('DELETE FROM documents WHERE '+where);
    const put=db.prepare('INSERT INTO documents(collection,id,body) VALUES(?,?,?)');
    for(const r of data.documents)put.run(r.collection,r.id,r.body);
    for(const r of data.sequences)db.prepare('INSERT INTO sequences VALUES(?,?) ON CONFLICT(collection) DO UPDATE SET number=max(number,excluded.number)').run(r.collection,r.number);
    // Never replay acknowledged operations, including sales after the restored date.
    for(const r of data.applied)db.prepare('INSERT OR IGNORE INTO applied VALUES(?,?,?)').run(r.id,r.hash,r.result);
    status(db,module);
    db.prepare('UPDATE backup_state SET generation=? WHERE module=?').run(randomUUID(),module);
    db.exec('COMMIT');
  }catch(e){db.exec('ROLLBACK');throw e;}
}
export function nextMonth(date) {
  const next=new Date(date),day=next.getUTCDate();
  next.setUTCDate(1);next.setUTCMonth(next.getUTCMonth()+1);
  const end=new Date(next);end.setUTCMonth(end.getUTCMonth()+1,0);
  next.setUTCDate(Math.min(day,end.getUTCDate()));return next.toISOString();
}
export async function remote(config,tenant,module) {
  const {url,publishableKey,email,password}=config;
  if(new URL(url).protocol!=='https:')throw Error('HTTPS required');
  async function request(path,options,token) {
    const r=await fetch(new URL(path,url),{...options,redirect:'error',signal:AbortSignal.timeout(120000),
      headers:{apikey:publishableKey,...(token?{Authorization:'Bearer '+token}:{}),...options.headers}});
    if(!r.ok)throw Error('Supabase HTTP '+r.status);
    return r;
  }
  const session=await (await request('/auth/v1/token?grant_type=password',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({email,password})})).json();
  const authorized=await(await request('/rest/v1/rpc/gd_backup_authorized',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({p_tenant:tenant,p_module:module})},session.access_token)).json();
  if(authorized!==true)throw Error('Master backup account is not authorized for this subscription');
  const prefix=session.user.id,base='/storage/v1/object/',bucket='gd-master-backups/';
  const call=(p,opt={})=>request(base+p,opt,session.access_token);
  const name=id=>{
    if(!/^\d{13}-[a-f0-9-]{36}\.gdb$/.test(id))throw Error('Invalid backup ID');
    return bucket+prefix+'/'+id;
  };
  return {
    async put(id,bytes){await call(name(id),{method:'POST',headers:{'Content-Type':'application/octet-stream'},body:bytes});},
    async get(id){return Buffer.from(await (await call('authenticated/'+name(id))).arrayBuffer());},
    async list(){const ids=[];for(let offset=0;;offset+=100){
      const rows=await(await call('list/gd-master-backups',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({prefix,offset,limit:100,sortBy:{column:'name',order:'desc'}})})).json();
      ids.push(...rows.map(r=>r.name));if(rows.length<100)return ids;
    }}
  };
}
export async function uploadDue(store,module,key,connect=()=>{},now=new Date()) {
  const state=status(store.db,module);
  if(now.toISOString()<state.due)return false;
  const cloud=await connect(), bytes=snapshot(store,module,key);
  const id=String(now.getTime())+'-'+randomUUID()+'.gdb';
  await cloud.put(id,bytes);
  if(!(await cloud.get(id)).equals(bytes))throw Error('Backup verification failed');
  store.db.prepare('UPDATE backup_state SET last=?,due=? WHERE module=?').run(now.toISOString(),nextMonth(now),module);
  return true;
}
