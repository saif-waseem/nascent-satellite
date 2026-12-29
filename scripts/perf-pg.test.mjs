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
  // Local specification, not a migration. Only the fixture owner sets the
  // role mapping. Production needs verified tenant/role claims per request.
  if(!process.env.GD_TEST_LEGACY) {
    await db.exec("CREATE ROLE member_b; GRANT authenticated TO member_b;");
    for(const name of tables){
      await db.exec("CREATE POLICY local_guard ON "+name+
        " AS RESTRICTIVE FOR SELECT TO public USING(current_user='member_b' AND tenant_id='b');");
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
  if(!process.env.GD_TEST_LEGACY){
    await db.exec("insert into customers(id,tenant_id,name) values ('a1','a','synthetic'); SET ROLE member_b;");
    assert.deepEqual((await db.query("select id from customers")).rows,[{id:'x'}]);
  }
  assert.deepEqual(failed,[],'Do not deploy this legacy schema while the private-read gate fails: '+failed.join(', '));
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
