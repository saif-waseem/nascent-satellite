import {readFileSync} from 'node:fs';
import {dirname,join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {LanStore} from './store.mjs';
import {remote,metadata,status,restore} from './monthly.mjs';

const [serverFile,module,action,id,confirm]=process.argv.slice(2);
const json=file=>JSON.parse(readFileSync(file,'utf8').replace(/^\uFEFF/,''));
if(!['status','list','list-json','restore','restore-local'].includes(action))throw Error('Use status, list, restore ID --confirm or restore-local FILE --confirm');
const server=json(serverFile),config=json(server.monthlyFile)[module];
if(!config)throw Error('Monthly backups are not configured for this module');
const store=new LanStore(server.database,server.tenant);
metadata(store.db);
try{
  if(action==='status'){const state=status(store.db,module);console.table({'آخر رفع مؤكد':state.last?new Date(state.last).toLocaleString('ar-IQ'):'لم تُرفع نسخة بعد','موعد الرفع القادم':new Date(state.due).toLocaleString('ar-IQ')});}
  else if(action==='list-json'){console.log(JSON.stringify(await (await remote(config,server.tenant,module)).list()));}
  else if(action==='list'){console.table((await (await remote(config,server.tenant,module)).list()).map(id=>({date:new Date(Number(id.slice(0,13))).toISOString(),id})));}
  else{
    if(confirm!=='--confirm')throw Error('Restore replaces the current module data. Pass --confirm to proceed.');
    const bytes=action==='restore-local'?readFileSync(id):await (await remote(config,server.tenant,module)).get(id);
    const safety=join(dirname(server.database),'before-restore-'+module+'-'+randomUUID()+'.gdb');
    restore(store,module,Buffer.from(config.recoveryKey,'hex'),bytes,safety);
    console.log('Restored. Previous data saved at',safety);
  }
}finally{store.db.close();}
