// Deno test with no network access. Capture the actual Edge handler.
let handler: (req:Request)=>Promise<Response>;
const serve=Deno.serve;
Object.defineProperty(Deno,"serve",{configurable:true,value:(h:typeof handler)=>{handler=h;}});
try { await import("../supabase/functions/device-license/index.ts"); }
finally {Object.defineProperty(Deno,"serve",{configurable:true,value:serve});}

const plan={action:"configure",tenant:"shop",module:"pos",tier:"B",capacity:2,active:true,code:"private-code"};
for(const [message,want,reason] of [
 ["Pending transfer",409,"pending_transfer"],
 ["Transfer required",409,"transfer_required"],
 ["private-db-failure",503,undefined],
 ["ok",200,undefined],
] as const){
 Deno.test("licensing response "+message,async()=>{
  const savedFetch=globalThis.fetch, savedError=console.error;
  const logs:string[]=[];
  console.error=(...args)=>logs.push(JSON.stringify(args));
  globalThis.fetch=(url)=> {
    const path=String(url).split("/").at(-1)!;
    const response=path.startsWith("accounts:lookup")?Response.json({users:[{localId:"owner"}]}):
      path==="gd_is_license_owner"?Response.json(true):
      path==="gd_activation_digest"?Response.json("hash"):
      path==="gd_set_plan" && message==="ok"?Response.json(null):
      Response.json({code:"P0001",message},{status:400});
    return Promise.resolve(response);
  };
  try{
    const result=await handler(new Request("https://test.invalid",{method:"POST",headers:{"x-firebase-token":"private-token"},body:JSON.stringify(plan)}));
    const body=await result.json();
    if(result.status!==want || body.reason!==reason || (body.saved===true)!==(want===200))throw Error("wrong licensing result");
    if(/private-|shop/.test(JSON.stringify([body,logs])))throw Error("disclosed sensitive detail");
    if(want===503 && !logs.join().includes("gd_set_plan"))throw Error("missing stage");
  }finally{globalThis.fetch=savedFetch;console.error=savedError;}
 });
}

Deno.test('a device cannot waive waiting for its peers',async()=>{
 for (const [action,status] of [['transfer',400],['manageTransfer',403]] as const){
  const result=await handler(new Request("https://test.invalid",{method:"POST",body:JSON.stringify({
   action,tenant:'shop',module:'pos',device:'1'.repeat(64),op:'waive',id:'job',confirmed:true})}));
  if(result.status!==status)throw Error('owner authorization missing');
 }
});
