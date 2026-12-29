import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {PGlite} from '@electric-sql/pglite';

const sql=file=>readFileSync('docs/'+file+'.sql','utf8').replace(/^\uFEFF/,'');
test('cloud POS provisioning creates only missing catalog parents without exposing license data',async t=>{
  const db=new PGlite();
  t.after(()=>db.close());
  await db.exec('create role anon; create role authenticated; create role service_role;');
  const schema=sql('MASTER_SCHEMA_RUN_IN_SUPABASE');
  await db.exec(schema.slice(0,schema.indexOf('CREATE TABLE IF NOT EXISTS public.tenant_subscriptions_log')));
  await db.exec(sql('DEVICE_SEATS'));
  const plan=(id,module='pos',tier='D',active=true,until='2099-01-01')=>db.query(
    'select gd_set_plan($1,$2,$3,2,$4,$5,$6)',[id,module,tier,active,until,'fixture']);
  await plan('pending');
  const product="insert into public.products(id,tenant_id,name) values('sku','pending','test')";
  const category="insert into public.categories(id,tenant_id,name) values('c','pending','demo')";
  for(const statement of [product,category]) await assert.rejects(db.exec(statement),e=>e.code==='23503');
  await db.exec(sql('ENSURE_POS_CATALOG_PARENT'));
  await db.exec(sql('ENSURE_POS_CATALOG_PARENT'));
  await db.exec("insert into tenants(id,name,is_store_enabled)values('existing','keep',true);set role authenticated");
  await assert.rejects(plan('forbidden'),e=>e.code==='42501');
  await db.exec('reset role;set role service_role');
  for(const tier of ['A','B','C_MONTHLY']) await plan(tier,'pos',tier);
  await plan('cars','cars');
  await plan('disabled','pos','D',false);
  await plan('expired','pos','D',true,'2000-01-01');
  await plan('existing');
  await db.exec('reset role');
  assert.deepEqual((await db.query("select id,name,is_store_enabled from tenants")).rows,
    [{id:'existing',name:'keep',is_store_enabled:true}]);
  await db.exec('set role service_role');
  await plan('pending');
  await plan('pending');
  await plan('new');
  await plan('B');
  await db.exec('reset role');
  assert.deepEqual((await db.query("select id from tenants where is_pos_enabled and not is_store_enabled and not is_cars_enabled and pos_tier='D' and pos_device_limit=2 and pos_activation_code is null and activation_code is null and cardinality(admin_ids)=0 order by id")).rows.map(r=>r.id),['B','new','pending']);
  await db.exec(product+';'+category);
  await plan('pending','pos','D',false);
  assert.equal((await db.query('select count(*) n from products')).rows[0].n,1);
  assert.equal((await db.query('select count(*) n from categories')).rows[0].n,1);
});
