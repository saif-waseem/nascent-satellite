import {readFile,writeFile,unlink} from 'node:fs/promises';
import {Worker,workerData,parentPort} from 'node:worker_threads';
import {DatabaseSync} from 'node:sqlite';
import { createHash, createCipheriv, createDecipheriv, randomBytes, randomUUID } from 'node:crypto';
import { gzipSync, gunzipSync } from 'node:zlib';
import { writeFileSync } from 'node:fs';

function scope(module) {
  if (module === 'pos') return "collection <> 'contracts'";
  if (module === 'cars') return "collection = 'contracts'";
  throw Error('Unknown module');
}
export function metadata(db) {
  db.exec('CREATE TABLE IF NOT EXISTS backup_pending(module TEXT PRIMARY KEY,generation TEXT NOT NULL,due TEXT NOT NULL,fingerprint TEXT NOT NULL,id TEXT NOT NULL,checksum TEXT NOT NULL)');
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
// Snapshot work runs off the HTTPS thread. The SQLite reader sees one WAL snapshot.
if(workerData?.task==='gd-monthly-v1'){
  const {file,tenant,module,key,generation,due}=workerData;
  const db=new DatabaseSync(file,{readOnly:true});
  try{
    db.exec('BEGIN');
    if(db.prepare('SELECT tenant FROM identity').get()?.tenant!==tenant ||
       !db.prepare('SELECT 1 FROM backup_state WHERE module=? AND generation=? AND due=?').get(module,generation,due))
      throw Error('Backup generation changed');
    const data=capture({db,tenant},module);
    db.exec('COMMIT');
    const encrypted=Uint8Array.from(encrypt(data,key));
    parentPort.postMessage(encrypted,[encrypted.buffer]);
  }finally{db.close();}
}

function backgroundSnapshot(store,module,key,state){
  const file=store.db.location();
  if(!file)return Promise.resolve(snapshot(store,module,key)); // in-memory fixtures
  return new Promise((resolve,reject)=>{
    const worker=new Worker(new URL(import.meta.url),{workerData:{
      task:'gd-monthly-v1',file,tenant:store.tenant,module,key,generation:state.generation,due:state.due
    }});
    let bytes;
    worker.once('message',value=>{bytes=Buffer.from(value.buffer,value.byteOffset,value.byteLength);});
    worker.once('error',reject);
    worker.once('exit',code=>code===0&&bytes?resolve(bytes):reject(Error('Snapshot failed')));
  });
}

export async function uploadDue(store,module,key,connect=()=>{},now=new Date(),report=()=>{}) {
  const {db}=store;
  const state=status(db,module);
  if(now.toISOString()<state.due)return false;
  const progress=(phase,bytes)=>{try{report({module,phase,bytes});}catch{/* Diagnostics must not affect backups. */}};
  progress('connecting');
  const cloud=await connect();
  const {generation,due}=state;
  const fingerprint=createHash('sha256').update(key).digest('hex');
  // Only encrypted bytes are persisted. Reuse the object name after a lost response.
  const params=[module,generation,due,fingerprint];
  const current=()=>db.prepare('SELECT 1 FROM backup_state WHERE module=? AND generation=? AND due=?')
    .get(module,generation,due);
  const getJob=()=>db.prepare('SELECT id,checksum FROM backup_pending WHERE module=? AND generation=? AND due=? AND fingerprint=?').get(...params);
  const folder=db.location();
  if(!folder)throw Error('Monthly upload needs a persistent database');
  const fileFor=id=>{
    if(!/^\d{13}-[a-f0-9-]{36}\.gdb$/.test(id))throw Error('Invalid pending job');
    return folder+'.'+module+'.'+id+'.pending';
  };
  if(!current())throw Error('Backup generation changed');
  let job=getJob(),verified=false,bytes;
  const checksum=b=>createHash('sha256').update(b).digest('hex');
  if(job){
    progress('checking previous upload');
    try{verified=checksum(await cloud.get(job.id))===job.checksum;}catch{/* Retry the original create-only object. */}
    if(!verified){
      bytes=await readFile(fileFor(job.id));
      if(checksum(bytes)!==job.checksum)throw Error('Pending backup is damaged');
    }
  }else{
    progress('capturing');
    bytes=await backgroundSnapshot(store,module,key,state);
    const id=String(now.getTime())+'-'+randomUUID()+'.gdb';
    const file=fileFor(id);
    const sum=checksum(bytes);
    let prior;
    await writeFile(file,bytes,{flag:'wx',mode:0o600,flush:true});
    try{
      db.exec('BEGIN IMMEDIATE');
      if(!current()||getJob())throw Error('Backup generation or job changed');
      prior=db.prepare('SELECT id FROM backup_pending WHERE module=?').get(module);
      db.prepare('INSERT OR REPLACE INTO backup_pending(module,generation,due,fingerprint,id,checksum) VALUES(?,?,?,?,?,?)')
        .run(...params,id,sum);
      job=getJob();
      db.exec('COMMIT');
    }catch(e){
      if(db.isTransaction)db.exec('ROLLBACK');
      await unlink(file).catch(()=>{});
      throw e;
    }
    if(prior)await unlink(fileFor(prior.id)).catch(()=>{});
  }
  if(!verified){
    if(!current()||getJob()?.id!==job.id)throw Error('Backup generation changed');
    progress('uploading',bytes.length);
    await cloud.put(job.id,bytes);
    progress('verifying',bytes.length);
    if(!(await cloud.get(job.id)).equals(bytes))throw Error('Backup verification failed');
  }
  db.exec('BEGIN IMMEDIATE');
  try{
    if(!current()||db.prepare('DELETE FROM backup_pending WHERE module=? AND id=?').run(module,job.id).changes!==1)
      throw Error('Backup generation changed');
    const captured=new Date(Number(job.id.slice(0,13)));
    db.prepare('UPDATE backup_state SET last=?,due=? WHERE module=?').run(captured.toISOString(),nextMonth(captured),module);
    db.exec('COMMIT');
  }catch(e){if(db.isTransaction)db.exec('ROLLBACK');throw e;}
  await unlink(fileFor(job.id)).catch(()=>{});
  progress('verified');
  return true;
}
