// Run only against an in-process synthetic DB. No connection options accepted.
import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';
const sql=name=>readFileSync('docs/'+name+'.sql','utf8').replace(/^\uFEFF/,'');
const schema=sql('MASTER_SCHEMA_RUN_IN_SUPABASE');
async function setup(){
  const db=new PGlite();
  await db.exec('create role anon;create role authenticated;create role service_role;');
  await db.exec(schema.slice(0,schema.indexOf('CREATE TABLE IF NOT EXISTS public.tenant_subscriptions_log')));
  await db.exec("insert into tenants(id,name) values ('a','A'),('b','B');");
  return db;
}

test('release gate: unaffiliated readers must not see private sales rows',async t=>{
  const db=await setup();t.after(()=>db.close());
  const tables=['customers','orders','sales_invoices'];
  for(const name of tables){
    const rules=schema.split('\n').filter(s=>s.startsWith('CREATE POLICY')&&s.includes(' ON public.'+name+' '));
    assert.ok(rules.length>0);
    await db.exec('ALTER TABLE '+name+' ENABLE ROW LEVEL SECURITY; GRANT SELECT ON '+name+' TO anon,authenticated;'+rules.join('\n'));
  }
  await db.exec(`insert into customers(id,tenant_id,name) values ('x','b','synthetic');
     insert into orders(id,tenant_id,order_number) values ('y','b','1');
     insert into sales_invoices(id,tenant_id,invoice_number) values ('z','b','1');`);
  if(!process.env.GD_TEST_LEGACY) {
    // Only this in-memory fixture simulates PostgREST's authenticated subject.
    await db.exec(`create schema auth;
      create table auth.users(id uuid primary key);
      create function auth.uid() returns uuid language sql stable as $$
        select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
      grant usage on schema auth to authenticated;
      insert into auth.users values('00000000-0000-0000-0000-000000000001'),
        ('00000000-0000-0000-0000-000000000002');
      grant insert,update,delete on customers,orders,sales_invoices to anon,authenticated;
      alter role service_role bypassrls;
      grant select on customers,orders,sales_invoices to service_role;
      set gd.staging_private_ledger='isolated-fixture';`);
    await db.exec(sql('STAGING_PRIVATE_LEDGER'));
    await db.exec(sql('STAGING_PRIVATE_LEDGER'));
    for(const name of tables) {
      await db.exec(`insert into gd_ledger_private.membership values
       ('00000000-0000-0000-0000-000000000001','b','${name}',true),
       ('00000000-0000-0000-0000-000000000002','a','${name}',false);`);
    }
  }
  const failed=[];
  for(const role of ['anon','authenticated']){
    await db.exec('SET ROLE '+role);
    for(const name of tables){
      if((await db.query('select count(*) as n from '+name)).rows[0].n>0)failed.push(role+'/'+name);
    }
    await db.exec('RESET ROLE');
  }
  assert.deepEqual(failed,[],'Do not deploy this legacy schema while the private-read gate fails: '+failed.join(', '));
  const subject=async n=>db.exec(`reset role;set request.jwt.claim.sub='00000000-0000-0000-0000-00000000000${n}';set role authenticated`);
  const denied=async statement=>assert.rejects(db.exec(statement),e=>e.code==='42501');
  for(const [name,field] of [['customers','name'],['orders','order_number'],['sales_invoices','invoice_number']]){
    const add=(id,tenant)=>`insert into ${name}(id,tenant_id,${field}) values ('${id}','${tenant}','sample')`;
    await db.exec('reset role;'+add('a1','a')+';set role anon');
    await denied(add('bad','a'));
    await subject(1);
    await denied("update gd_ledger_private.membership set can_write=true");
    assert.deepEqual((await db.query('select tenant_id from '+name)).rows,[{tenant_id:'b'}]);
    await denied(add('bad','a'));
    await db.exec(add('own','b'));
    assert.equal((await db.query(`update ${name} set ${field}='ok' where id='own' returning id`)).rows.length,1);
    assert.equal((await db.query(`delete from ${name} where tenant_id='a' returning id`)).rows.length,0);
    await denied(`update ${name} set tenant_id='a' where id='own'`);
    await subject(2);
    assert.deepEqual((await db.query('select tenant_id from '+name)).rows,[{tenant_id:'a'}]);
    assert.equal((await db.query(`update ${name} set ${field}='bad' returning id`)).rows.length,0);
    await denied(add('bad','a'));
    await db.exec(`reset role;insert into gd_ledger_private.membership values('00000000-0000-0000-0000-000000000001','a','${name}',true)`);
    await subject(1);
    await denied(`update ${name} set tenant_id='a' where id='own'`);
    await db.exec(`delete from ${name} where id='own';reset role;set role service_role`);
    assert.equal((await db.query('select * from '+name)).rows.length,2);
  }
});

test('confirmed order RPC preserves quantity on replay, edit, rollback, cancellation and tenant mismatch',async t=>{
  const db=await setup();t.after(()=>db.close());
  await db.exec(sql('SYNC_CONFIRMED_STORE_ORDERS'));
  await db.exec("insert into products(id,tenant_id,name,stock_quantity) values ('p','a','first',10),('other','b','second',9);");
  const apply=(id,version,lines,tenant='a')=>db.query('select sync_confirmed_order_stock($1,$2,$3,$4::jsonb)',
    [id,tenant,'2026-01-0'+version+'T00:00:00Z',JSON.stringify(lines.map(([id,qty])=>({id,qty,color:'Default',size:'Default'})))]);
  const stock=async()=> (await db.query('select stock_quantity as n from products order by tenant_id')).rows.map(r=>r.n);
  await apply('order',1,[['p',2]]);await apply('order',1,[['p',2]]);
  assert.deepEqual(await stock(),[8,9]);
  await apply('order',2,[['p',3]]);await apply('order',1,[['p',2]]);
  assert.deepEqual(await stock(),[7,9]);
  await assert.rejects(apply('order',3,[['other',1]],'b'),/tenant changed/);
  await assert.rejects(apply('bad',1,[['p',1],['z',1]]));
  await assert.rejects(apply('low',1,[['p',8]]),/Insufficient/);
  await assert.rejects(apply('mix',1,[['other',1]]));
  assert.deepEqual(await stock(),[7,9]);
  await apply('order',3,[]);await apply('order',3,[]);
  assert.deepEqual(await stock(),[10,9]);
});
