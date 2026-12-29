import {createHash} from 'node:crypto';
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
test('owner sees pending seats only for this shop and cannot cancel a claimed transfer',async t=>{
  const {db}=await fixture();t.after(()=>db.close());
  const cmd=async (payload,seat=null)=>(await db.query("select public.gd_transfer('local','pos',$1,$2::jsonb) as result",[seat,JSON.stringify(payload)])).rows[0].result;
  const status=()=>cmd({op:'status'});
  assert.equal((await status()).devices,undefined);
  const {id}=await cmd({op:'begin',target:'D',capacity:2});
  const waiting=await status();
  assert.equal(waiting.remaining,1);
  assert.equal(waiting.devices.length,1);
  const [seat]=waiting.devices;
  assert.deepEqual(Object.keys(seat).sort(),['label','mover','ready','registeredAt']);
  assert.equal(seat.label,createHash('sha256').update('gd-label-v1|local|pos|one').digest('hex').slice(0,8).toUpperCase());
  assert.equal(seat.ready,false);
  assert.equal((await cmd({op:'status'},'one')).devices,undefined);
  assert.equal((await cmd({op:'cancel',id:'wrong'})).error,'stale');
  await cmd({op:'ready',id},'one');
  assert.equal((await status()).devices[0].ready,true);
  assert.equal((await status()).remaining,0);
  await cmd({op:'select',id},'one');
  assert.equal((await status()).claimed,true);
  assert.equal((await cmd({op:'cancel',id})).error,'claimed');
  assert.equal((await status()).pending,true);
});

test('only owner can waive waiting, still needs one checked mover and verified finish',async t=>{
  const {db}=await fixture();t.after(()=>db.close());
  const call=async (payload,seat=null)=>(await db.query("select public.gd_transfer('local','pos',$1,$2::jsonb) as result",[seat,JSON.stringify(payload)])).rows[0].result;
  await db.exec("select public.gd_device_seat('local','pos','two','sample')");
  const {id}=await call({op:'begin',target:'D',capacity:2});
  const waive={op:'waive',id,confirmed:true};
  assert.equal((await call(waive,'one')).error,'denied');
  assert.equal((await call({...waive,id:'old'})).error,'stale');
  assert.equal((await call({op:'waive',id})).error,'denied');
  assert.equal((await call(waive)).waived,true);
  assert.equal((await call({op:'select',id},'one')).error,'not_ready');
  assert.equal((await call({op:'ready',id},'one')).remaining,0);
  assert.equal((await call({op:'status'})).remaining,1);
  assert.equal((await call({op:'status'},'two')).ready,false);
  assert.equal((await call({op:'select',id},'one')).selected,true);
  assert.equal((await call({op:'finish',id},'one')).error,'unverified');
  assert.equal((await call({op:'finish',id,verified:true},'two')).error,'wait');
  assert.equal((await call({op:'finish',id,verified:true},'one')).completed,true);
  assert.equal((await call({op:'status'})).tier,'D');
  assert.equal((await call({op:'begin',target:'B',capacity:2})).remaining,2);
});

test('automatic plan saves, direct LAN cutover and selected-device counts',async t=>{
 const {db}=await fixture(); t.after(()=>db.close());
 const call=async (input,seat=null)=>(await db.query("select public.gd_transfer('local','pos',$1,$2::jsonb) as result",[seat,JSON.stringify(input)])).rows[0].result;
 const begin=target=>call({op:'begin',target,automatic:true,capacity:2});
 assert.equal((await begin('C_MONTHLY')).completed,true);
 assert.equal((await call({op:'status'})).tier,'C_MONTHLY');
 const {id}=await begin('D');
 const progress={op:'progress',id,total:8,saved:3,matched:1};
 assert.equal((await call({op:'status'},'one')).autoMover,true);
 assert.equal((await call(progress,'one')).error,'denied');
 await call({op:'ready',id},'one');await call({op:'select',id},'one');
 assert.equal((await call({...progress,saved:8},'one')).error,'invalid');
 assert.equal((await call(progress,'one')).recorded,true);
 assert.equal((await call({op:'status'})).progress.saved,3);
 assert.equal((await call({op:'status'})).tier,'C_MONTHLY');
});

test('automatic transfer accepts only the owner-designated seat and no peer confirmation', async t=>{
 const {db}=await fixture();t.after(()=>db.close());
 const call=async(input,seat=null)=>(await db.query("select public.gd_transfer('local','pos',$1,$2::jsonb) result",[seat,JSON.stringify(input)])).rows[0].result;
 await db.exec("select public.gd_device_seat('local','pos','two','sample')");
 const {id}=await call({op:'begin',target:'D',automatic:true,capacity:2});
 const label=(await call({op:'status'})).devices.find(d=>d.label==='DA93D560').label;
 const assign={op:'assign',id,confirmed:true,label};
 assert.equal((await call(assign,'one')).error,'denied');
 assert.equal((await call({...assign,id:'other'})).error,'stale');
 assert.equal((await call({...assign,label:'bad'})).error,'unknown_device');
 assert.equal((await call({op:'select',id},'two')).error,'not_mover');
 assert.equal((await call(assign)).assigned,true);
 assert.equal((await call({op:'status'})).devices.filter(d=>d.mover).length,1);
 assert.equal((await call({op:'status'},'one')).autoMover,true);
 assert.equal((await call({op:'ready',id},'two')).error,'not_mover');
 assert.equal((await call({op:'attention',id},'two')).error,'denied');
 assert.equal((await call({op:'attention',id},'one')).recorded,true);
 assert.equal((await call({op:'status'})).progress.attention,true);
 assert.equal((await call({op:'ready',id},'one')).remaining,0);
 assert.equal((await call({op:'select',id},'one')).selected,true);
 assert.equal((await call(assign)).error,'denied');
 assert.equal((await call({op:'finish',id,verified:true},'one')).completed,true);
});
