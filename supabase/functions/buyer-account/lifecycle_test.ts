import { lifecycle } from "./service.ts";
import assert from "node:assert/strict";
const db = "projects/my-store-b0723/databases/(default)/documents/";
const str = (stringValue: string) => ({ stringValue });
const user = { uid: "buyer-a", email: "a@example.invalid" };
function fixture(
  find: (name: string, where: any) => Promise<any[]> = async () => [],
) {
  const docs = new Map<string, any>();
  let v = 0;
  const set = (name: string, fields: any) =>
    docs.set(name, { name, fields, updateTime: String(v++) });
  set(db + "tenants/demo", {});
  const api = lifecycle({
    read: async (name) => docs.get(name) ?? null,
    commit: async (writes) => {
      for (const w of writes as any[]) {
        const prev = docs.get(w.update?.name ?? w.delete);
        if (w.currentDocument.exists === false) assert.ok(!prev);
        else assert.equal(w.currentDocument.updateTime, prev?.updateTime);
      }
      for (const w of writes as any[]) {
        if (w.delete) docs.delete(w.delete);
        else set(w.update.name, w.update.fields);
      }
    },
    query: find,
    request: async () => Response.json({}),
    isReviewer: async (t, e) => t === "demo" && e === "admin@example.invalid",
  });
  const act = (action: string, actor = user, extra = {}) =>
    api.act({ tenant: "demo", phone: "12345678", action, ...extra }, actor);
  return {
    docs,
    set,
    api,
    act,
    p: db + "users/demo_12345678",
    a: db + "buyer_deletions/demo_12345678",
  };
}
Deno.test("verified buyer self-service, restore once and strict expiration", async () => {
  const f = fixture();
  await f.act("register", user, { name: "Customer", address: "Demo address" });
  await assert.rejects(
    f.act("delete", { uid: "other", email: "other@example.invalid" }),
  );
  const start = Date.now();
  const result = await f.act("delete");
  const deadline = Date.parse(result.deadline!);
  assert.ok(
    deadline >= start + 10 * 86400000 && deadline <= Date.now() + 10 * 86400000,
  );
  assert.equal((await f.act("delete")).deadline, result.deadline);
  assert.equal(f.docs.get(f.p).fields.name, undefined);
  await f.act("restore");
  assert.equal(f.docs.get(f.p).fields.name.stringValue, "Customer");
  await f.act("delete");
  f.docs.get(f.a).fields.expiresAt.timestampValue = new Date(Date.now() - 1)
    .toISOString();
  await assert.rejects(f.act("restore"));
  await f.api.purge(f.docs.get(f.a));
  assert.ok(!f.docs.has(f.p) && !f.docs.has(f.a));
  await assert.rejects(f.act("restore"));
});
Deno.test("legacy deletion requires store reviewer and cannot start the timer at request time", async () => {
  const f = fixture();
  f.set(f.p, {
    tenantId: str("demo"),
    name: str("old"),
    password: str("example-only"),
  });
  await f.act("delete", user, { password: "example-only" });
  assert.ok(!f.docs.has(f.a));
  await assert.rejects(f.act("approve"));
  await f.act("approve", { uid: "admin", email: "admin@example.invalid" });
  assert.ok(f.docs.has(f.a));
  await f.act("restore");
  assert.equal(f.docs.get(f.p).fields.password, undefined);
  assert.equal(f.docs.get(f.p).fields.identityUid.stringValue, user.uid);
});
Deno.test("a mismatched shop, binding, review or archive cannot alter a buyer", async () => {
  for (const which of ["profile", "binding", "review", "archive"]) {
    const f = fixture();
    await f.act("register", user, {
      name: "Customer",
      address: "Demo address",
    });
    if (which === "profile") f.docs.get(f.p).fields.tenantId = str("other");
    if (which === "binding") {
      f.docs.get(db + "buyer_identity/demo_12345678").fields.tenant = str(
        "other",
      );
    }
    if (which === "review") {
      f.set(db + "buyer_review_requests/demo_12345678", {
        tenant: str("other"),
      });
    }
    if (which === "archive") {
      await f.act("delete");
      f.docs.get(f.a).fields.profile.mapValue.fields.tenantId = str("other");
    }
    const before = structuredClone(f.docs);
    await assert.rejects(f.act(which === "archive" ? "restore" : "delete"));
    assert.deepEqual(f.docs, before);
  }
});

Deno.test("purge filters by tenant and buyer, rejecting a mixed result before redaction", async () => {
  let mixed = true;
  const f = fixture(async (collection, condition) => {
    assert.equal(collection, "orders");
    assert.equal(condition.compositeFilter.op, "AND");
    const parts = condition.compositeFilter.filters.map((v: any) =>
      v.fieldFilter
    );
    assert.deepEqual(
      parts.map((v: any) => [v.field.fieldPath, v.op, v.value.stringValue]),
      [["tenantId", "EQUAL", "demo"], ["userId", "EQUAL", "demo_12345678"]],
    );
    return [
      f.docs.get(db + "orders/a"),
      ...(mixed ? [f.docs.get(db + "orders/b")] : []),
    ];
  });
  await f.act("register", user, { name: "Customer", address: "Demo address" });
  await f.act("delete");
  f.docs.get(f.a).fields.expiresAt.timestampValue = new Date(0).toISOString();
  for (const [id, tenant] of [["a", "demo"], ["b", "other"]]) {
    f.set(db + "orders/" + id, {
      tenantId: str(tenant),
      userId: str("demo_12345678"),
    });
  }
  const before = structuredClone(f.docs);
  await assert.rejects(f.api.purge(f.docs.get(f.a)));
  assert.deepEqual(f.docs, before);
  mixed = false;
  await f.api.purge(f.docs.get(f.a));
  assert.match(
    f.docs.get(db + "orders/a").fields.userId.stringValue,
    /^deleted-/,
  );
  assert.deepEqual(f.docs.get(db + "orders/b"), before.get(db + "orders/b"));
});
