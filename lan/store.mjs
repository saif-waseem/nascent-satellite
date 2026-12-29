import { isDeepStrictEqual } from 'node:util';
import { DatabaseSync } from 'node:sqlite';
import { createHash } from 'node:crypto';

export class Conflict extends Error {}
const fail = message => { throw new Conflict(message); };
const collections = new Set(['products','categories','customers','suppliers','expenses','contracts','sales','settings','purchases','debts','shifts','staff','roles','attendance']);
function validId(value) {
  return typeof value === 'string' && value.length > 0 && value.length <= 256;
}
export class LanStore {
  constructor(file, tenant) {
    if (!validId(tenant)) throw Error('Missing tenant');
    this.db = new DatabaseSync(file);
    this.db.exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000;
      CREATE TABLE IF NOT EXISTS identity(tenant TEXT PRIMARY KEY);
      CREATE TABLE IF NOT EXISTS documents(
        revision INTEGER PRIMARY KEY AUTOINCREMENT, collection TEXT NOT NULL,
        id TEXT NOT NULL, body TEXT, UNIQUE(collection,id));
      CREATE TABLE IF NOT EXISTS applied(id TEXT PRIMARY KEY, hash TEXT NOT NULL, result TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS sequences(collection TEXT PRIMARY KEY, number INTEGER NOT NULL);`);
    this.db.prepare('INSERT INTO identity SELECT ? WHERE NOT EXISTS(SELECT 1 FROM identity)').run(tenant);
    if (this.db.prepare('SELECT tenant FROM identity').get().tenant !== tenant) {
      this.db.close();
      throw Error('This database belongs to another shop');
    }
    // Keep historical shifts out of the live check; never cache attendance results.
    this.db.exec(`CREATE INDEX IF NOT EXISTS attendance_open_staff
      ON documents(json_extract(body,'$.staffId'),id)
      WHERE collection='attendance' AND body IS NOT NULL AND json_extract(body,'$.checkOut') IS NULL`);
    this.tenant = tenant;
  }
  // Called inside the same BEGIN IMMEDIATE transaction as the write or import.
  validateAttendance(id, body, previous, importing = false) {
    if (!body || !validId(body.staffId) || typeof body.staffName !== 'string' ||
        typeof body.checkIn !== 'string' || !Number.isFinite(Date.parse(body.checkIn)) ||
        (body.checkOut != null && (typeof body.checkOut !== 'string' ||
          !(Date.parse(body.checkOut) >= Date.parse(body.checkIn))))) {
      fail('سجل دوام غير صالح');
    }
    if (!importing) {
      if (previous) {
        // A live record can be closed once. Its original employee, times and notes are immutable.
        if (previous.checkOut != null || body.checkOut == null ||
            !isDeepStrictEqual({...previous,checkOut:body.checkOut},body)) {
          fail('تغيّر سجل الحضور. حدّث القائمة');
        }
      } else {
        const employee = this.db.prepare("SELECT body FROM documents WHERE collection='staff' AND id=?").get(body.staffId);
        const person = employee?.body && JSON.parse(employee.body);
        if (!person || person.tenantId !== this.tenant || person.isActive === false || body.checkOut != null) {
          fail('لا يمكن تسجيل الحضور لهذا الموظف');
        }
      }
    }
    if (body.checkOut == null && this.db.prepare(
      "SELECT 1 FROM documents WHERE collection='attendance' AND body IS NOT NULL AND id<>? AND json_extract(body,'$.staffId')=? AND json_extract(body,'$.checkOut') IS NULL"
    ).get(id,body.staffId)) fail('يوجد حضور مفتوح لهذا الموظف');
  }
  rawChanges(after) {
    if (!Number.isSafeInteger(after) || after < 0) fail('Invalid revision');
    return this.db.prepare('SELECT revision,collection,id,body FROM documents WHERE revision>? ORDER BY revision LIMIT 200')
      .all(after);
  }
  changes(after) {
    return this.rawChanges(after).map(r => ({...r, body: JSON.parse(r.body)}));
  }
  // Cache encoding only, scoped to this store. SQLite still decides every page
  // and every value, even when a different connection restores with the same ids.
  #encoded = new Map();
  encodedPage(after,module) {
    if(module!=='pos' && module!=='cars') fail('Invalid module');
    const rows=this.rawChanges(after), now=performance.now(), parts=[];
    for(const row of rows){
      if((row.collection==='contracts')!==(module==='cars'))continue;
      const old=this.#encoded.get(row.revision);
      if(old && old.until>now && old.collection===row.collection && old.id===row.id && old.body===row.body){
        parts.push(old.json);
        continue;
      }
      const json=JSON.stringify({...row,body:JSON.parse(row.body)});
      parts.push(json);
      if(json.length<=4096 && row.collection!=='staff' && row.collection!=='roles'){
        if(this.#encoded.size>=1024)this.#encoded.delete(this.#encoded.keys().next().value);
        this.#encoded.set(row.revision,{...row,json,until:now+5000});
      }
    }
    return {cursor:rows.at(-1)?.revision,more:rows.length===200,json:'['+parts.join(',')+']'};
  }
  // Compare every affected row, including stock and customer balance, in one transaction.
  saleWrites(invoice) {
    if (!invoice || !validId(invoice.id) || invoice.tenantId !== this.tenant ||
        !Array.isArray(invoice.items) || !invoice.items.length || invoice.isReturned) fail('فاتورة غير صالحة');
    const edits = new Map();
    const today = new Date();
    const localDay = [today.getFullYear(), String(today.getMonth()+1).padStart(2,'0'), String(today.getDate()).padStart(2,'0')].join('-');
    for (const item of invoice.items) {
      const q = item.quantity;
      if (!validId(item.productId) || !Number.isSafeInteger(q) || q <= 0) fail('كمية غير صالحة');
      let w = edits.get(item.productId);
      if (!w) {
        const row = this.db.prepare("SELECT revision,body FROM documents WHERE collection='products' AND id=?").get(item.productId);
        if (!row?.body) fail('المنتج غير موجود');
        w = {collection:'products',id:item.productId,base:row.revision,body:JSON.parse(row.body)};
        edits.set(item.productId,w);
      }
      const p = w.body;
      if (p.isArchived || p.stockQuantity < q || (!p.variants?.length && p.expiryDate?.slice(0,10)<localDay)) fail('رصيد المنتج المتاح غير كافٍ');
      if (p.variants?.length) {
        const v = p.variants.find(v => v.color === (item.variantColor ?? 'Default') && v.size === (item.variantSize ?? 'Default'));
        if (!v || v.stock < q) fail('رصيد الحجم أو الصنف غير كافٍ');
        if (v.storageLocations?.length) {
          let remaining=q;
          const lots = v.storageLocations.filter(l =>
            (!item.warehouseName || item.warehouseName===l.warehouseName) &&
            (!item.shelf || item.shelf===l.shelf) && (!item.box || item.box===l.box) &&
            (!item.batchNumber || item.batchNumber===l.batchNumber) &&
            (!item.expiryDate || item.expiryDate.slice(0,10)===l.expiryDate?.slice(0,10)) &&
            (!l.expiryDate || l.expiryDate.slice(0,10)>=localDay));
          lots.sort((a,b)=>(a.expiryDate ?? '9999').localeCompare(b.expiryDate ?? '9999'));
          for (const lot of lots) {
            const take=Math.min(remaining,lot.quantity);
            lot.quantity-=take; remaining-=take;
            if(!remaining) break;
          }
          if(remaining) fail('الكمية الصالحة للبيع غير كافية في المخزن');
        }
        v.stock -= q;
      }
      p.stockQuantity -= q;
      p.inStock = p.stockQuantity>0;
      p.salesCount = (p.salesCount ?? 0)+q;
    }
    const writes=[...edits.values()];
    if(invoice.customerId) {
      const customer=this.db.prepare("SELECT revision,body FROM documents WHERE collection='customers' AND id=?").get(invoice.customerId);
      if(!customer?.body) fail('لم يُعثر على الزبون في قاعدة الجهاز الرئيسي');
      const person=JSON.parse(customer.body);
      const config=this.db.prepare("SELECT body FROM documents WHERE collection='settings' AND id='loyalty'").get();
      const loyalty=JSON.parse(config?.body ?? '{}');
      const redeemed=Number(invoice.pointsRedeemed ?? 0);
      const paid=Number(invoice.paidAmount);
      const net=Number(invoice.totalAmount)-Number(invoice.discountAmount??0)-redeemed*Number(loyalty.pointsToCurrencyRatio??1);
      if(!Number.isSafeInteger(redeemed)||redeemed<0||redeemed>(person.loyaltyPoints??0)||!Number.isFinite(net)||!Number.isFinite(paid)||paid<0||net<0) fail('راجع رصيد الزبون ومبالغ الفاتورة');
      person.balance=(person.balance??0)+net-paid;
      person.loyaltyPoints=(person.loyaltyPoints??0)-redeemed+Math.floor(paid*Number(loyalty.purchasePointsPercent??0));
      writes.push({collection:'customers',id:invoice.customerId,base:customer.revision,body:person});
    }
    return [...writes, {collection:'sales',id:invoice.id,base:0,body:invoice}];
  }
  commit(command, expectedGeneration) {
    const {id, sale} = command;
    let writes = command.writes;
    if (!validId(id) || (!sale && (!Array.isArray(writes) || !writes.length || writes.length > 1000 || writes.some(w=>w.collection === 'sales'))) || (sale && writes !== undefined)) fail('Invalid transaction');
    const hash = createHash('sha256').update(JSON.stringify(sale ?? writes)).digest('hex');
    this.db.exec('BEGIN IMMEDIATE');
    try {
      if (expectedGeneration && this.db.prepare('SELECT generation FROM backup_state WHERE module=?').get(expectedGeneration.module)?.generation !== expectedGeneration.value)
        fail('تغيّرت قاعدة الرئيسي. راجع المسودة قبل إعادة إدخالها.');
      const previous = this.db.prepare('SELECT hash,result FROM applied WHERE id=?').get(id);
      if (previous) {
        if (previous.hash !== hash) fail('Operation ID already used for other data');
        this.db.exec('COMMIT');
        return JSON.parse(previous.result);
      }
      if (sale) writes=this.saleWrites(sale);
      const result = [];
      const seen = new Set();
      for (const w of writes) {
        if (!collections.has(w.collection) || !validId(w.id) || !Number.isSafeInteger(w.base) || w.base < 0) fail('Invalid record');
        const key = JSON.stringify([w.collection,w.id]);
        if (seen.has(key)) fail('Repeated record in transaction');
        seen.add(key);
        const current = this.db.prepare('SELECT revision,body FROM documents WHERE collection=? AND id=?').get(w.collection,w.id);
        if ((current?.revision ?? 0) !== w.base) fail('تغير السجل على الجهاز الرئيسي. راجع المسودة.');
        let body = w.body;
        if (w.collection === 'attendance') this.validateAttendance(w.id, body, current?.body && JSON.parse(current.body));
        if (body !== null) {
          if (typeof body !== 'object' || Array.isArray(body) || body.tenantId !== this.tenant || body.id !== w.id) fail('Record identity mismatch');
          body = {...body};
          if (w.collection === 'products' && (!Number.isSafeInteger(body.stockQuantity) || body.stockQuantity < 0)) fail('رصيد المخزون غير كافٍ');
          if (w.collection === 'contracts' || w.collection === 'sales') {
            const field = w.collection === 'sales' ? 'receiptNumber' : 'contractNumber';
            const priorBody = current?.body ? JSON.parse(current.body) : null;
            body[field] = priorBody?.[field] ?? String(this.db.prepare(
              'INSERT INTO sequences VALUES (?,1) ON CONFLICT(collection) DO UPDATE SET number=number+1 RETURNING number'
            ).get(w.collection).number);
          }
        }
        const row = this.db.prepare('INSERT OR REPLACE INTO documents(collection,id,body) VALUES (?,?,?) RETURNING revision')
          .get(w.collection,w.id,body === null ? null : JSON.stringify(body));
        result.push({collection:w.collection,id:w.id,revision:row.revision,body});
      }
      this.db.prepare('INSERT INTO applied VALUES (?,?,?)').run(id,hash,JSON.stringify(result));
      this.db.exec('COMMIT');
      return result;
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }
}
