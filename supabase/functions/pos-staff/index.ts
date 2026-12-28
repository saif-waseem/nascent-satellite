import { handleStaff } from "./service.ts";
import {
  firebaseIdentity,
  firestoreClient,
  staffDatabase,
} from "../buyer-account/service.ts";
const firestoreRequest = firestoreClient(async () => {
  const config = Deno.env.get("GD_POS_FIREBASE_SA_B64");
  if (!config) throw Error("Staff service is not configured");
  return atob(config);
});
const root = Deno.env.get("SUPABASE_URL")!;
const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ownerId = Deno.env.get("GD_SUPER_ADMIN_UID");
async function rpc(name: string, data: unknown) {
  const res = await fetch(root + "/rest/v1/rpc/" + name, {
    method: "POST",
    headers: {
      apikey: key,
      Authorization: "Bearer " + key,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(data),
  });
  if (!res.ok) throw Error("Subscription service unavailable");
  return await res.json();
}
async function owner(token: string) {
  const user = await firebaseIdentity(token);
  if (!user?.localId || user.disabled) return false;
  return ownerId
    ? user.localId === ownerId
    : await rpc("gd_is_license_owner", { p_uid: user.localId }) === true;
}
Deno.serve((req) =>
  handleStaff(req, { db: staffDatabase, request: firestoreRequest, rpc, owner })
);
