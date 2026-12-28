// Node 24. Reuse the PGlite installation from Test-StaffEmulator.ps1.
// Override GD_TEST_MODULE_DIR with a directory containing node_modules if needed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const root = process.env.GD_TEST_MODULE_DIR || join(tmpdir(), 'gd-staff-emulator');
const require = createRequire(resolve(root, 'package.json'));
const { PGlite } = require('@electric-sql/pglite');
const migration = new URL('../supabase/migrations/20261225140100_gd_bounded_app_health.sql', import.meta.url);
const report = {action:'report', app:'pos', platform:'android', category:'sync', build:206};
const list = {action:'list'};

test('app-health edge handler and real migration, offline', async t => {
  const db = new PGlite();
  t.after(async () => { delete globalThis.Deno; await db.close(); });
  await db.exec('create schema license_private; create role anon; create role authenticated; create role service_role;');
  await db.exec(readFileSync(migration, 'utf8'));
  const server = 'https://test.invalid';
  const env = {SUPABASE_URL:server, SUPABASE_SERVICE_ROLE_KEY:'demo-role'};
  let handler, unavailable = false;
  const unexpected = [];
  globalThis.Deno = {env:{get:key => env[key]}, serve:fn => {handler=fn;}};
  // No network fallback, including identity verification.
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body);
    const u = new URL(url);
    if (u.origin === 'https://identitytoolkit.googleapis.com' && u.pathname === '/v1/accounts:lookup') {
      if (body.idToken === 'invalid') return Response.json({}, {status:400});
      return Response.json({users:[{localId:body.idToken,disabled:body.idToken==='blocked'}]});
    }
    if (u.origin === server && options.headers.Authorization === 'Bearer demo-role' && options.headers.apikey === 'demo-role') {
      if (u.pathname === '/rest/v1/rpc/gd_is_license_owner') return Response.json(body.p_uid==='owner');
      if (u.pathname === '/rest/v1/rpc/gd_app_health') {
        if (unavailable) return Response.json({message:'synthetic private error'}, {status:503});
        const param = body.p_report === null ? null : JSON.stringify(body.p_report);
        const {rows} = await db.query('select public.gd_app_health($1::jsonb) as value',[param]);
        return Response.json(rows[0].value);
      }
    }
    unexpected.push(u.pathname);
    throw new Error('Unexpected request');
  });
  function loadHandler() {
    // The handler reads its owner once, during startup. Simulate a fresh process.
    const local = createRequire(import.meta.url);
    const path = local.resolve('../supabase/functions/app-health/index.ts');
    delete local.cache[path];
    handler = undefined;
    local(path);
    assert.equal(typeof handler, 'function');
  }
  loadHandler();
  // Exercise the exact public client configuration without copying it into the test.
  const dart = readFileSync(new URL('../gd_health/lib/gd_health.dart',import.meta.url),'utf8');
  const key = dart.match(/static const key = '([^']+)'/u)?.[1];
  assert.ok(key);
  async function call(data, status, token, apikey = key) {
    const body = JSON.stringify(data);
    const headers = {apikey,'content-length':String(Buffer.byteLength(body))};
    if (token) headers['x-firebase-token'] = token;
    const response = await handler(new Request(server,{method:'POST', headers, body}));
    assert.equal(response.status,status);
    assert.equal(response.headers.get('cache-control'),'no-store');
    return response.json();
  }
  const records = () => call(list,200,'owner');
  await t.test('restricted roles cannot read tables or invoke the internal RPC', async () => {
    for (const role of ['anon','authenticated','service_role']) {
      const {rows} = await db.query(`select has_function_privilege($1::name,'public.gd_app_health(jsonb)','execute') as rpc,
        has_table_privilege($1::name,'license_private.app_health','select') as direct`, [role]);
      assert.deepEqual(rows[0],{rpc:role==='service_role',direct:false});
    }
    await db.exec('set role service_role');
  });
  await t.test('only an enabled owner can list reports', async () => {
    await call(list,403,'owner','invalid');
    for (const token of [undefined,'invalid','blocked','buyer','merchant']) await call(list,403,token);
    assert.deepEqual(await records(),[]);
  });
  await t.test('unexpected fields, invalid builds and oversized reports never persist', async () => {
    for (const extra of [{name:'demo'}, {category:'customer'}, {build:-1},{build:1.5},{build:1000000},{platform:'bad'}]) {
      await call({...report,...extra},400);
    }
    await call({...report,data:'x'.repeat(513)},413);
    assert.deepEqual(await records(),[]);
  });
  await t.test('same category is deduplicated and per-app buckets remain distinct', async () => {
    for (const app of ['cars','admin','store','super','pos']) {
      await call({...report,app},200);
      await call({...report,app},200);
    }
    const rows = await records();
    assert.equal(rows.length,5);
    assert.deepEqual(rows.map(r=>r.app).sort(),['admin','cars','pos','store','super']);
    for (const {last_seen,...row} of rows) {
      assert.ok(Number.isFinite(Date.parse(last_seen)));
      assert.deepEqual(row,{app:row.app,build:206,hits:1,category:'sync',platform:'android'});
    }
  });
  async function age(interval) {
    await db.exec('reset role');
    await db.query("update license_private.app_health set last_seen=now()-$1::interval where app='pos'",[interval]);
    await db.exec('set role service_role');
  }
  await t.test('count resets on upgrade or expiry and stale rows stay out of the list', async () => {
    await age('20 seconds');
    await call(report,200);
    assert.equal((await records())[0].app,'pos');
    assert.equal((await records())[0].hits,2);
    await age('20 seconds');
    await call({...report,build:207},200);
    assert.equal((await records())[0].hits,1);
    assert.equal((await records())[0].build,207);
    await age('31 days');
    assert.equal((await records()).length,4);
    await call({...report,build:207},200);
    assert.equal((await records())[0].hits,1);
  });
  await t.test('service outage hides internal details and recovery retains records', async () => {
    unavailable = true;
    assert.deepEqual(await call(list,503,'owner'),{});
    assert.deepEqual(await call(report,503),{});
    unavailable = false;
    assert.equal((await records()).length,5);
  });
  await t.test('configured owner overrides lookup and disabled owner remains blocked', async () => {
    env.GD_SUPER_ADMIN_UID='other';
    loadHandler();
    await call(list,403,'owner');
    await call(list,200,'other');
    env.GD_SUPER_ADMIN_UID='blocked';
    loadHandler();
    await call(list,403,'blocked');
  });
  assert.deepEqual(unexpected,[]);
});
