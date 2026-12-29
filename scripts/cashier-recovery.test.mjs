import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
const page=readFileSync(new URL('./Cashier-Recovery.html',import.meta.url),'utf8');
const source=page.split('<script>')[1].split('</script>')[0];
new vm.Script(source);
const recover=vm.runInNewContext(source.split('const el=id')[0]+';recover');
test('offline export only reconstructs cashier changes for the exact tenant',()=>{
  const prefix='flutter.catalog_undo/cashier/shop%201/';
  const row=(id,expected)=>JSON.stringify({id,expected,restore:{secret:'old'}});
  const data={
    [prefix+'200/b']:row('p',{price:9,stock_quantity:0}),
    [prefix+'100/a']:row('p',{name:'كتاب',price:10,tenant_id:'elsewhere',secret:'hidden'}),
    [prefix+'300/c']:'bad',
    [prefix.replace('cashier','admin')+'400/d']:row('admin',{price:12}),
    [prefix.replace('%201','%2010')+'500/e']:row('other',{price:50}),
    'flutter.tenant_id':'personal'
  };
  const before=JSON.stringify(data);
  const out=recover(data,'shop 1');
  assert.equal(JSON.stringify(data),before);
  assert.equal(out.skipped,1);
  assert.deepEqual(JSON.parse(JSON.stringify(out.products)),[{id:'p',tenant_id:'shop 1',name:'كتاب',price:9,stock_quantity:0}]);
  assert.equal(recover(data,'shop').products.length,0);
  assert.throws(()=>recover(data,''));
  assert.match(page,/connect-src 'none'/);
  assert.doesNotMatch(source,/innerHTML|fetch\(|XMLHttpRequest/);
});
