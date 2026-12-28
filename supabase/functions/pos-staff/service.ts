// All database and identity operations are injected so the same handler can run against the emulator.
type Row = Record<string, any>;
type Services = {
  db: string;
  request: (path: string, method?: string, body?: unknown) => Promise<Response>;
  rpc: (name: string, data: Row) => Promise<any>;
  owner: (token: string) => Promise<boolean>;
};
const json = (status: number, data: Row) =>
  Response.json(data, { status, headers: { "Cache-Control": "no-store" } });
const validId = (v: unknown) =>
  typeof v === "string" && /^[a-zA-Z0-9_-]{1,150}$/.test(v);
const deny = () => json(403, { error: "denied" });
async function hash(text: string) {
  const bytes = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(text),
  );
  return Array.from(
    new Uint8Array(bytes),
    (b) => b.toString(16).padStart(2, "0"),
  ).join("");
}
function encode(v: any): Row {
  if (v == null) return { nullValue: null };
  if (typeof v === "string") return { stringValue: v };
  if (typeof v === "boolean") return { booleanValue: v };
  if (typeof v === "number" && Number.isFinite(v)) {
    return Number.isSafeInteger(v)
      ? { integerValue: String(v) }
      : { doubleValue: v };
  }
  if (Array.isArray(v) && v.every((s) => typeof s === "string")) {
    return { arrayValue: { values: v.map(encode) } };
  }
  throw Error("Unsupported value");
}
function decode(v: Row): any {
  if ("integerValue" in v) return Number(v.integerValue);
  if ("arrayValue" in v) return (v.arrayValue.values ?? []).map(decode);
  return v.stringValue ?? v.timestampValue ?? v.booleanValue ?? v.doubleValue ??
    null;
}
function fields(row: Row) {
  return Object.fromEntries(
    Object.entries(row).map(([k, v]) => [k, encode(v)]),
  );
}
function unpack(doc: Row) {
  return {
    ...Object.fromEntries(
      Object.keys(doc.fields).map((k) => [k, decode(doc.fields[k])]),
    ),
    id: doc.name.split("/").pop(),
  } as Row;
}
function manager(s: Row, roles: Row[]) {
  if (s.isActive === false || !s.pinCode) return false;
  const name = String(s.roleName ?? s.role ?? "").toLowerCase();
  const role = roles.find((r) => String(r.name).toLowerCase() === name);
  return role
    ? role.permissions?.includes("manageSettings") === true
    : name === "admin";
}
export async function handleStaff(
  req: Request,
  svc: Services,
): Promise<Response> {
  if (req.method !== "POST") return json(405, {});
  try {
    const d = await req.json();
    const shop = d.tenant;
    if (
      d.module !== "pos" || typeof shop !== "string" || !shop.trim() ||
      shop.length > 150 || shop.includes("/")
    ) return deny();
    const base = { p_tenant: shop, p_module: "pos" };
    const ticket = svc.db + "/pos_manager_setup/" + await hash(shop);
    async function read(name: string) {
      const r = await svc.request(name);
      if (r.status === 404) return null;
      if (!r.ok) throw Error("Read failed");
      return await r.json();
    }
    async function list(table: string) {
      const r = await svc.request(svc.db + ":runQuery", "POST", {
        structuredQuery: {
          from: [{ collectionId: table }],
          where: {
            fieldFilter: {
              field: { fieldPath: "tenantId" },
              op: "EQUAL",
              value: encode(shop),
            },
          },
        },
      });
      if (!r.ok) throw Error("Query failed");
      const rows = (await r.json()).filter((v: Row) => v.document).map((
        v: Row,
      ) => unpack(v.document)) as Row[];
      if (rows.some((v) => v.tenantId !== shop)) throw Error("Wrong shop");
      return rows;
    }
    async function commit(writes: Row[]) {
      const r = await svc.request(svc.db + ":commit", "POST", { writes });
      if (!r.ok) throw Error("Write failed");
    }
    if (d.op === "issue" || d.op === "preflight") {
      const token = req.headers.get("x-firebase-token");
      if (!token || !await svc.owner(token)) return deny();
      const plan = await svc.rpc("gd_transfer", {
        ...base,
        p_device_hash: null,
        p_input: { op: "status" },
      });
      if (
        plan?.active !== true || plan.pending !== false ||
        (plan.expiry && !(Date.parse(plan.expiry) > Date.now()))
      ) return deny();
      if (d.op === "preflight") {
        await read(ticket);
        return json(200, { available: true });
      }
      const code = crypto.randomUUID().replaceAll("-", "").slice(0, 20)
        .toUpperCase();
      const expires = Date.now() + 900000;
      await commit([{
        update: {
          name: ticket,
          fields: fields({
            digest: await hash(code),
            expires,
            tier: plan.tier,
          }),
        },
      }]);
      return json(200, { code, expires });
    }
    if (typeof d.device !== "string" || !/^[a-f0-9]{64}$/.test(d.device)) {
      return deny();
    }
    const device = { ...base, p_device_hash: await hash(d.device) };
    // Never provision a seat from a staff request.
    const seat = await svc.rpc("gd_device_seat", {
      ...device,
      p_code_hash: null,
    });
    if (seat?.allowed !== true) return deny();
    const job = await svc.rpc("gd_transfer", {
      ...device,
      p_input: { op: "status" },
    });
    if (!job || job.error || typeof job.pending !== "boolean") return deny();
    const cloud = seat.tier === "D";
    const importing = job.pending && job.target === "D" &&
      job.selected === true && job.remaining === 0;
    if (d.op === "bootstrap") {
      if (
        job.pending || d.tier !== seat.tier || typeof d.code !== "string" ||
        !/^[A-F0-9]{20}$/.test(d.code)
      ) return deny();
      const grant = await read(ticket);
      if (!grant) return deny();
      const info = unpack(grant);
      if (
        info.tier !== seat.tier || !(info.expires > Date.now()) ||
        info.digest !== await hash(d.code)
      ) return deny();
      const id = crypto.randomUUID();
      const writes: Row[] = [{
        delete: ticket,
        currentDocument: { updateTime: grant.updateTime },
      }];
      if (cloud) {
        if (
          typeof d.name !== "string" || !d.name.trim() || d.name.length > 120 ||
          typeof d.pin !== "string" || !/^\d{4,6}$/.test(d.pin)
        ) return deny();
        const roles = await list("roles");
        if (
          (await list("staff")).some((s) => manager(s, roles)) ||
          !manager({ roleName: "admin", pinCode: d.pin }, roles)
        ) return deny();
        const row = {
          tenantId: shop,
          name: d.name.trim(),
          roleName: "admin",
          pinCode: d.pin,
          isActive: true,
          createdAt: new Date().toISOString(),
        };
        writes.push({
          update: { name: svc.db + "/staff/" + id, fields: fields(row) },
          currentDocument: { exists: false },
        });
      }
      await commit(writes);
      return json(200, { id });
    }
    if (!cloud && !importing) return deny();
    if (d.table === "attendance") {
      const op = d.op;
      if (!["list", "checkIn", "checkOut", "import"].includes(op)) {
        return deny();
      }
      if (
        op === "import" ? !importing : op !== "list" && (!cloud || job.pending)
      ) return deny();
      const run = (input: Row) =>
        svc.rpc("gd_pos_attendance", {
          p_tenant: shop,
          p_device_hash: device.p_device_hash,
          p_input: input,
        });
      const payload: Row = { op };
      if (op === "list") {
        if (Number.isSafeInteger(d.since) && d.since >= 0) {
          payload.since = d.since;
        }
      } else {
        const r = d.row;
        if (
          !r || !validId(r.id) || !validId(r.staffId) || r.tenantId !== shop
        ) return deny();
        if (op === "checkIn") {
          if (r.checkOut != null) return deny();
          const staffDoc = await read(svc.db + "/staff/" + r.staffId);
          if (!staffDoc) return deny();
          const person = unpack(staffDoc);
          if (person.tenantId !== shop || person.isActive === false) {
            return deny();
          }
          r.staffName = person.name;
        }
        if (
          op !== "checkOut" &&
          (!Number.isFinite(Date.parse(r.checkIn)) ||
            typeof r.staffName !== "string")
        ) return deny();
        if (
          (op === "checkOut" || r.checkOut != null) &&
          !Number.isFinite(Date.parse(r.checkOut))
        ) return deny();
        payload.row = op === "checkOut"
          ? { id: r.id, staffId: r.staffId, checkOut: r.checkOut }
          : {
            id: r.id,
            tenantId: shop,
            staffId: r.staffId,
            staffName: r.staffName,
            checkIn: r.checkIn,
            checkOut: r.checkOut ?? null,
            note: r.note ?? null,
          };
      }
      let result = await run(payload);
      if (result.seed === true) {
        // Read the old store once on first access. A failed legacy read is not an empty store.
        const rows = (await list("attendance")).map((r) => ({
          ...r,
          checkOut: r.checkOut ?? null,
          note: r.note ?? null,
        }));
        const seed = await run({ op: "seed", rows });
        if (seed.error) return json(409, { error: seed.error });
        result = await run(payload);
      }
      if (result.error) {
        return result.error === "denied"
          ? deny()
          : json(409, { error: result.error });
      }
      if (result.saved !== true) throw Error("Attendance unavailable");
      // Only trusted DB rows can enter the backup path. Never overwrite another store's record.
      for (const { body, revision } of result.backup ?? []) {
        try {
          if (!validId(body.id) || body.tenantId !== shop) {
            throw Error("Invalid backup");
          }
          const name = svc.db + "/attendance/" + body.id;
          const prev = await read(name);
          if (prev && unpack(prev).tenantId !== shop) continue;
          if (prev && unpack(prev).checkOut != null && body.checkOut == null) {
            continue;
          }
          await commit([{
            update: { name, fields: fields(body) },
            currentDocument: prev
              ? { updateTime: prev.updateTime }
              : { exists: false },
          }]);
          await run({ op: "ack", id: body.id, revision });
        } catch {
          // Keep the durable pending flag and retry on the next read/write.
          break;
        }
      }
      delete result.backup;
      return json(200, result);
    }
    if (!["staff", "roles"].includes(d.table)) return deny();
    if (d.op === "list") return json(200, { rows: await list(d.table) });
    if (!validId(d.id)) return deny();
    const path = svc.db + "/" + d.table + "/" + d.id;
    const prior = await read(path);
    if (prior && unpack(prior).tenantId !== shop) return deny();
    if (d.op === "import") {
      if (!importing || prior) return deny();
    } else {
      if (
        job.pending || !["save", "delete"].includes(d.op) || !validId(d.actor)
      ) return deny();
      const actor = await read(svc.db + "/staff/" + d.actor);
      if (!actor) return deny();
      const s = unpack(actor);
      if (
        s.tenantId !== shop || !s.pinCode || s.pinCode !== d.pin ||
        !manager(s, await list("roles"))
      ) return deny();
      if (
        d.table === "staff" && d.id === d.actor &&
        (d.op === "delete" || d.row?.isActive === false ||
          d.row?.roleName !== s.roleName)
      ) return deny();
      if (d.op === "delete") {
        if (!prior) return deny();
        await commit([{
          delete: path,
          currentDocument: { updateTime: prior.updateTime },
        }]);
        return json(200, { saved: true });
      }
    }
    const row = d.row;
    if (
      !row || row.id !== d.id || row.tenantId !== shop ||
      typeof row.name !== "string" || !row.name.trim()
    ) return deny();
    if (
      d.table === "roles" &&
      (!Array.isArray(row.permissions) ||
        !row.permissions.every((v: unknown) => typeof v === "string"))
    ) return deny();
    if (d.table === "staff" && typeof row.roleName !== "string") return deny();
    if (
      d.op !== "import" && d.table === "roles" &&
      ["admin", "manager", "cashier"].includes(row.name.trim().toLowerCase())
    ) return deny();
    if (
      d.op !== "import" && d.table === "staff" &&
      manager({ ...row, pinCode: "check" }, await list("roles")) &&
      (typeof row.pinCode !== "string" || !/^\d{4,6}$/.test(row.pinCode))
    ) return deny();
    await commit([{
      update: { name: path, fields: fields(row) },
      currentDocument: prior
        ? { updateTime: prior.updateTime }
        : { exists: false },
    }]);
    return json(200, { saved: true });
  } catch {
    return json(503, { error: "staff_unavailable" });
  }
}
