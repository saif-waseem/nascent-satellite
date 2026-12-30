// Authenticate using the existing cars device secret. The RPC checks the
// matching live seat, shop and tier for every request, including reads.
const reply = (status: number, value: unknown) =>
  Response.json(value, {status, headers: {'cache-control': 'no-store'}});
Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') return reply(405, {});
  const limit = 7300000;
  if (Number(req.headers.get('content-length')) > limit) return reply(413, {});
  try {
    const bytes = await req.arrayBuffer();
    if (bytes.byteLength > limit) return reply(413, {});
    const data = JSON.parse(new TextDecoder().decode(bytes));
    if (typeof data?.device !== 'string' || !/^[a-f0-9]{64}$/.test(data.device) ||
        typeof data.tenant !== 'string' || !data.tenant.trim() || data.tenant.length > 150 ||
        !['pull','put','delete'].includes(data.op)) return reply(400, {});
    if (data.op === 'pull' ? (!Number.isSafeInteger(data.after) || data.after < 0) :
        (typeof data.id !== 'string' || typeof data.operation !== 'string' ||
         !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(data.operation))) return reply(400, {});
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(data.device));
    const hash = Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, '0')).join('');
    const role = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const result = await fetch(Deno.env.get('SUPABASE_URL') + '/rest/v1/rpc/gd_cars_sync', {
      method: 'POST',
      headers: {apikey: role, authorization: 'Bearer ' + role, 'content-type': 'application/json'},
      body: JSON.stringify({p_tenant: data.tenant, p_device_hash: hash,
        p_input: {op:data.op, id:data.id, operation:data.operation, after:data.after, body:data.body}}),
    });
    if (!result.ok) return reply(503, {});
    const obj = await result.json();
    return reply(obj.error === 'denied' ? 403 : obj.error === 'conflict' ? 409 : obj.error ? 400 : 200, obj);
  } catch (e) {
    return reply(e instanceof SyntaxError ? 400 : 503, {});
  }
});
