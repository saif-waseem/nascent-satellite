// No production transport. Only loopback endpoints and a disposable SQL database.
import {createServer} from 'node:http';
import {createHash} from 'node:crypto';
import {spawn} from 'node:child_process';
import {WebSocketServer} from 'ws';
import assert from 'node:assert/strict';
import {handleStaff} from './service.ts';

const shop='integration';
const devices=['1','2'].map(c=>createHash('sha256').update(c.repeat(64)).digest('hex'));
export async function runCashier({db,request,fixture}){
  const {db:pg}=await fixture();
  const sql=async(q,args)=> (await pg.query(q,args)).rows[0].r;
  const run=async(name,p)=>{
    const args=[p.p_tenant,p.p_module,p.p_device_hash];
    switch(name){
      case 'gd_device_seat':
        assert.equal(p.p_code_hash,null);
        return sql('select gd_device_seat($1,$2,$3,$4) r',[...args,null]);
      case 'gd_transfer':
        return sql('select gd_transfer($1,$2,$3,$4::jsonb) r',[...args,JSON.stringify(p.p_input)]);
      case 'gd_pos_attendance':
        return sql('select gd_pos_attendance($1,$2,$3::jsonb) r',[p.p_tenant,p.p_device_hash,JSON.stringify(p.p_input)]);
      default: throw Error('Unexpected RPC');
    }
  };
  const svc={db,request,owner:async token=>token==='owner-fixture',rpc:run};
  const sockets=new WebSocketServer({noServer:true});
  const protocolErrors=[];
  let released=0;
  const server=createServer(async(req,res)=>{
    try{
      assert.equal(req.url,'/functions/v1/pos-staff');
      assert.equal(req.method,'POST');
      const parts=[];
      for await(const chunk of req)parts.push(chunk);
      const body=Buffer.concat(parts).toString();
      assert.equal(JSON.parse(body).tenant,shop);
      const response=await handleStaff(new Request('http://127.0.0.1/',{method:'POST',headers:req.headers,body}),svc);
      const notifications=await pg.query('delete from notices returning *');
      for(const n of notifications.rows){
        assert.deepEqual(n.payload,{});
        for(const socket of sockets.clients){
          if(socket.topic!=='realtime:'+n.topic)continue;
          socket.send(JSON.stringify([socket.join,null,socket.topic,'broadcast',{type:'broadcast',event:n.event,payload:n.payload}]));
          released++;
        }
      }
      res.writeHead(response.status,{'content-type':'application/json'});
      res.end(await response.text());
    }catch(err){protocolErrors.push(err);res.writeHead(500);res.end('{}');}
  });
  server.on('upgrade',(req,socket,head)=>{
    sockets.handleUpgrade(req,socket,head,client=>{
      client.on('message',msg=>{
        try{
          const [join,ref,topic,event]=JSON.parse(msg.toString());
          if(event==='phx_join'){client.join=join;client.topic=topic;}
          if(ref!=null)client.send(JSON.stringify([join,ref,topic,'phx_reply',{status:'ok',response:{}}]));
        }catch(e){protocolErrors.push(e);}
      });
    });
  });
  try{
    await pg.exec("select gd_set_plan('integration','pos','D',2,true,null,'test-only')");
    for(const device of devices){
      const result=await sql("select gd_device_seat('integration','pos',$1,'test-only') r",[device]);
      assert.equal(result.allowed,true);
    }
    await new Promise((resolve,reject)=>server.once('error',reject).listen(38974,'127.0.0.1',resolve));
    const code=await new Promise((resolve,reject)=>{
      const child=spawn('pwsh',['-NoProfile','-Command',
        'flutter test --no-pub -r expanded --dart-define=SUPABASE_URL=http://127.0.0.1:38974 --dart-define=SUPABASE_ANON_KEY=local-only test/attendance_cloud_integration.dart;exit $LASTEXITCODE'],
        {cwd:process.env.GD_POS_TEST_DIRECTORY,stdio:'inherit',windowsHide:true});
      child.on('error',reject);child.on('exit',resolve);
    });
    if(protocolErrors.length)throw protocolErrors[0];
    assert.equal(code,0);
    assert.ok(released>=2,'Missing websocket hint');
    const records=await pg.query("select body,mirrored from license_private.attendance where tenant='integration'");
    assert.equal(records.rows.length,1);
    assert.equal(records.rows[0].mirrored,true);
    const row=records.rows[0].body;
    const copy=await request(db+'/attendance/'+row.id);
    assert.equal(copy.status,200);
    assert.equal((await copy.json()).fields.checkOut.stringValue,row.checkOut);
    assert.equal((await pg.query("select count(*)::int n from license_private.devices where tenant='integration'")).rows[0].n,2);
  }finally{
    for(const c of sockets.clients)c.terminate();
    sockets.close();
    server.closeAllConnections();
    await new Promise(resolve=>server.close(resolve));
    await pg.close();
  }
}
