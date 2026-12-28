import {readFileSync,writeFileSync} from 'node:fs';
import {join,dirname} from 'node:path';
import {pathToFileURL} from 'node:url';
import {LanStore} from './store.mjs';
import {metadata,status} from './monthly.mjs';
import {randomUUID} from 'node:crypto';
import {isDeepStrictEqual} from 'node:util';

export function transfer(store,module,records){
  if(!['pos','cars'].includes(module))throw Error('module');
  const db=store.db;
  const allowed=module==='cars'?['contracts']:['sales','purchases','customers','suppliers','expenses','categories','products','staff','roles','attendance','debts','settings','shifts'];
  metadata(db);
  db.exec('BEGIN IMMEDIATE');
  try{
    const rows=()=>db.prepare('SELECT collection,id,body FROM documents WHERE body IS NOT NULL ORDER BY collection,id').all().filter(r=>allowed.includes(r.collection)).map(r=>({...r,body:JSON.parse(r.body)}));
    if(records){
      const existing=rows();
      const ids=new Set();
      const put=db.prepare('INSERT OR REPLACE INTO documents(collection,id,body) VALUES(?,?,?)');
      // Close existing punches before importing later clock-ins from the same employee.
      const open=r=>Number(r.collection==='attendance' && r.body?.checkOut==null);
      for(const {collection,id,body} of [...records].sort((a,b)=>open(a)-open(b))){
        const key=JSON.stringify([collection,id]);
        if(!allowed.includes(collection)||!id||body.id!==id||body.tenantId!==store.tenant||ids.has(key))throw Error('Invalid record');
        ids.add(key);
        const prior=db.prepare('SELECT body FROM documents WHERE collection=? AND id=?').get(collection,id);
        const changed=prior && !isDeepStrictEqual(JSON.parse(prior.body),body);
        if(changed && collection!=='attendance')throw Error('Conflicting record '+id);
        if(collection==='attendance')store.validateAttendance(id,body,changed?JSON.parse(prior.body):null,!changed);
        if(!prior || changed)put.run(collection,id,JSON.stringify(body));
        const n=Number(collection==='sales'?body.receiptNumber:collection==='contracts'?body.contractNumber:0);
        if(Number.isSafeInteger(n)&&n>0)db.prepare('INSERT INTO sequences VALUES(?,?) ON CONFLICT(collection) DO UPDATE SET number=max(number,excluded.number)').run(collection,n);
      }
      if(existing.some(r=>!ids.has(JSON.stringify([r.collection,r.id])))||rows().length!==ids.size)throw Error('Unrelated destination rows');
      status(db,module);
      db.prepare('UPDATE backup_state SET generation=? WHERE module=?').run(randomUUID(),module);
    }
    const result=rows();
    db.exec('COMMIT');return result;
  }catch(e){db.exec('ROLLBACK');throw e;}
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  const [file,module,action,output]=process.argv.slice(2);
  const config=JSON.parse(readFileSync(file,'utf8').replace(/^\uFEFF/,''));
  const store=new LanStore(config.database,config.tenant);
  try{
    const input=action==='import'?JSON.parse(readFileSync(0,'utf8')):null;
    if(input && input.tenant!==config.tenant)throw Error('Wrong tenant');
    if(input)store.db.prepare('VACUUM INTO ?').run(join(dirname(config.database),'before-tier-'+randomUUID()+'.sqlite'));
    const rows=transfer(store,module,input?.rows);
    writeFileSync(output,JSON.stringify(rows),{flag:'wx',mode:0o600});
  }finally{store.db.close();}
}