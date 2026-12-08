// Bridge the pinned client's socket protocol to the same persisted task executor
// used by managed tasks. Do not replay mutations after a lost connection.
import {WebSocketServer,WebSocket} from './vendor/ws/wrapper.mjs';
export function attachAssistantSocket(server,origin,assistant) {
  const sockets=new WebSocketServer({noServer:true,maxPayload:2*1024*1024,perMessageDeflate:false});
  server.on('upgrade',(req,socket,head)=>{
    if(req.headers.host!==new URL(origin()).host||req.headers.origin!==origin()
        ||new URL(req.url,origin()).pathname!=='/api/agent/agent'){
      socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');return;
    }
    sockets.handleUpgrade(req,socket,head,ws=>sockets.emit('connection',ws,req));
  });
  sockets.on('connection',ws=>{
    let tools=[],active=null,unsubscribe=null,queue=Promise.resolve(),alive=true,closed=false;
    const send=value=>{if(ws.readyState===WebSocket.OPEN)ws.send(JSON.stringify(value));};
    const error=(message,runId=active?.runId)=>send({type:'error',runId,error:message,code:'LOCAL_ASSISTANT'});
    const stop=async()=>{
      if(active&&!active.ended)await assistant.handle('/task/stop',active);
    };
    const start=async body=>{
      if(active&&!active.ended)throw Error('已有任务在执行，请先停止或等待完成。');
      if(body.images?.length)
        throw Error('本机助手暂不支持图片输入，请使用文字描述场景。');
      const prior=await assistant.handle('/task/watch',{project:body.project,lookup:{runId:body.runId}});
      if(prior.found)throw Error('这个任务编号已使用；为避免重复修改，请提交新任务。');
      const list=body.tools??tools;
      const receipt=await assistant.handle('/task/start',{...body,tools:list,
        stream:false,budgetUsd:body.limits?.maxUsd??body.limits?.budgetUsd??body.budgetUsd??0});
      unsubscribe?.();
      const run=active={...receipt,project:String(body.project??'local'),runId:body.runId,ended:false};
      if(closed){await stop();return;}
      send({type:'event',runId:run.runId,kind:'start'});
      let lastText='';
      unsubscribe=assistant.subscribe(run,event=>{
        if(active!==run)return;
        const state=()=>assistant.status(run),base={type:'event',runId:run.runId};
        if(event.type==='session.status_running')send({...base,kind:'thinking',turn:state().turns+1});
        if(event.type==='agent.message'&&event.text&&event.text!==lastText){
          lastText=event.text;send({...base,kind:'text',text:event.text});
        }
        if(event.type==='span.model_request_end')send({...base,kind:'usage',cost:state().cost});
        if(event.type==='agent.custom_tool_use'){
          // Reconnection after execution has an uncertain outcome: never reissue
          // an old call. A fresh live task emits each call once.
          send({type:'tool_call',runId:run.runId,callId:event.id,name:event.name,args:event.input});
        }
        if(event.type==='session.status_idle'&&event.stop!=='requires_action'){
          run.ended=true;
          const status=state();
          const failed=['failed','paused'].includes(status.status);
          send({...base,kind:status.status==='stopped'?'stopped':failed?'error':'final',
            text:lastText,error:failed?lastText:undefined,...status});
        }
      });
    };
    ws.on('pong',()=>{alive=true;});
    const heartbeat=setInterval(()=>{if(!alive){ws.terminate();return;}alive=false;ws.ping();},25_000);
    heartbeat.unref();
    // The local basic-shape path works without a model key; provider errors are
    // reported by the executor for other requests, never represented as success.
    send({type:'ready',key:true});
    ws.on('message',(buffer,binary)=>{
      queue=queue.then(async()=>{
        if(binary)throw Error('仅支持文本消息。');
        const body=JSON.parse(buffer.toString());
        if(!body||typeof body!=='object'||Array.isArray(body))throw Error('消息格式无效。');
        if(body.type==='hello'){
          if(!Array.isArray(body.tools)||body.tools.length>200)throw Error('工具列表无效。');
          tools=body.tools;return;
        }
        if(body.type==='start'){await start(body);return;}
        if(body.type==='stop'||body.type==='reset'){await stop();return;}
        if(body.type==='warm'||body.type==='timeline')return; // Optional, no work is scheduled.
        if(!active||active.ended)throw Error('没有正在执行的任务。');
        if(body.type==='tool_result'){
          if(typeof body.callId!=='string')throw Error('缺少操作回执编号。');
          const result=body.result??{};
          await assistant.handle('/task/result',{...active,results:[{id:body.callId,
            text:JSON.stringify(result),error:!!result.error||result.ok===false}]});return;
        }
        if(body.type==='say'){
          if(body.images?.length)throw Error('本机助手暂不支持图片输入。');
          await assistant.handle('/task/say',{...active,text:body.text});return;
        }
        throw Error('本机助手暂不支持此消息类型。');
      }).catch(e=>error(e.message));
    });
    ws.on('error',()=>{});
    ws.on('close',()=>{
      closed=true;clearInterval(heartbeat);unsubscribe?.();
      queue=queue.then(stop).catch(()=>{});
    });
  });
  return {close(){for(const ws of sockets.clients)ws.terminate();sockets.close();}};
}
