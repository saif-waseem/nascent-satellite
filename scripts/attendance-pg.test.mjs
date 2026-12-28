import {PGlite} from '@electric-sql/pglite';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import assert from 'node:assert/strict';

export async function fixture(){
  const db=new PGlite();
  await db.exec(`create role anon;create role authenticated;create role service_role;
    create schema realtime;create table notices(payload jsonb,event text,topic text,private boolean);
    create function realtime.send(jsonb,text,text,boolean) returns void language sql as
    $$ insert into public.notices values ($1,$2,$3,$4) $$;`);
  const sql=name=>readFileSync(name+'.sql','utf8').replace(/^\uFEFF/,'');
  await db.exec(sql('DEVICE_SEATS').split('CREATE TABLE IF NOT EXISTS license_private.authority')[0]+'COMMIT;');
  await db.exec(sql('TIER_TRANSFER').split('SELECT cron.schedule')[0]+'COMMIT;');
  await db.exec(sql('ATTENDANCE'));
  await db.exec(sql('ATTENDANCE'));
  await db.exec(`select public.gd_set_plan('test shop','pos','D',2,true,null,'sample');
    select public.gd_device_seat('test shop','pos','one','sample');
    select public.gd_device_seat('test shop','pos','two','sample');
    select public.gd_set_plan('local','pos','B',2,true,null,'sample');
    select public.gd_device_seat('local','pos','one','sample');`);
  const call=async(payload,device='one',tenant='test shop')=>(await db.query('select public.gd_pos_attendance($1,$2,$3::jsonb) as result',[tenant,device,JSON.stringify(payload)])).rows[0].result;
  return {db,call};
}
test('registered D devices only, atomic clocks, retries, deltas and mirror acknowledgements',async t=>{
  const {db,call}=await fixture();t.after(()=>db.close());
  const seed={op:'seed',rows:[]};
  const list={op:'list'};
  for(const role of ['anon','authenticated']){
    await db.exec('set role '+role);
    await assert.rejects(call(list),/permission denied/);
    await db.exec('reset role');
  }
  assert.equal((await call(seed,'missing')).error,'denied');
  assert.equal((await call(seed,'one','local')).error,'denied');
  assert.equal((await call(list)).seed,true);
  await call(seed);
  const row={id:'r1',tenantId:'test shop',staffId:'s',staffName:'worker',checkIn:'2026-12-27T10:00:00Z',checkOut:null};
  assert.equal((await call({op:'import',row})).error,'denied');
  assert.equal((await call({op:'checkIn',row})).revision,1);
  assert.equal((await call({op:'checkIn',row})).revision,1);
  assert.equal((await call({op:'checkIn',row:{...row,id:'r2'}},'two')).error,'conflict');
  assert.deepEqual((await call({...list,since:1})).rows,[]);
  const done={...row,checkOut:'2026-12-27T11:00:00Z'};
  assert.equal((await call({op:'checkOut',row:{...done,staffId:'other'}})).error,'conflict');
  assert.equal((await call({op:'checkOut',row:done},'two')).revision,2);
  assert.equal((await call({op:'checkOut',row:done})).revision,2);
  await call({op:'ack',id:'r1',revision:1});
  const latest=await call({...list,since:1});
  assert.deepEqual(latest.rows,[done]);
  assert.equal(latest.backup.length,1);
  await call({op:'ack',id:'r1',revision:2});
  assert.deepEqual((await call(list)).backup,[]);
  const events=(await db.query('select * from notices')).rows;
  assert.equal(events.length,2);
  for(const event of events){
    assert.deepEqual(event.payload,{});
    assert.equal(event.topic,latest.topic);
    assert.equal(event.event,'changed');
  }
  await db.exec("update license_private.devices set revoked=true where device_hash='one'");
  assert.equal((await call(list)).error,'denied');
  assert.equal((await call(list,'two')).rows.length,1);
});
test('only selected device may import to D, no live writes while moving',async t=>{
  const {db,call}=await fixture();t.after(()=>db.close());
  await db.exec(`insert into license_private.transfers(tenant,module,source,target,capacity,selected)
    values('local','pos','B','D',2,'one');
    insert into license_private.transfer_ready select id,'one' from license_private.transfers;`);
  const run=p=>call(p,'one','local');
  await run({op:'seed',rows:[]});
  const row={tenantId:'local',staffId:'s',staffName:'test',checkIn:'2026-12-28T07:30:00Z',id:'legacy'};
  assert.equal((await run({op:'checkIn',row})).error,'denied');
  assert.equal((await run({op:'import',row})).saved,true);
  assert.deepEqual((await run({op:'list'})).rows,[row]);
});