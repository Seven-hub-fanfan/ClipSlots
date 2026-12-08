import {promises as fs} from 'node:fs';
import path from 'node:path';
import {randomUUID,createHash} from 'node:crypto';
import {EventEmitter} from 'node:events';
import {sceneTools as specs,toolProblem} from './scene-tool-contracts.mjs';
const fail=(status,message)=>Object.assign(new Error(message),{status});
const live=pid=>{try{process.kill(pid,0);return true;}catch{return false;}};
const terminal=t=>['done','failed','stopped'].includes(t.status);
export async function createAssistantService(dataRoot, model, catalog) {
  const folder=path.join(dataRoot,'assistant-tasks');await fs.mkdir(folder,{recursive:true,mode:0o700});
  const tasks=new Map(),events=new EventEmitter();events.setMaxListeners(100);
  const disk=t=>path.join(folder,createHash('sha256').update(t.project+'\0'+t.runId).digest('hex')+'.json');
  async function save(t) {
    const copy={...t,controller:undefined,busy:undefined};const temp=disk(t)+'.'+randomUUID()+'.tmp';
    await fs.writeFile(temp,JSON.stringify(copy),{mode:0o600});await fs.rename(temp,disk(t));
  }
  const key=(project,runId)=>project+'\0'+runId;
  async function claim(t) {
    const lock=disk(t)+'.owner',candidate=lock+'.'+randomUUID()+'.tmp';
    await fs.writeFile(candidate,JSON.stringify({pid:process.pid}),{mode:0o600,flag:'wx'});
    try {
      for(let attempt=0;attempt<3;attempt++) {
        try {await fs.link(candidate,lock);return;}
        catch(error) {
          if(error.code!=='EEXIST')throw error;
          try {
            const before=await fs.stat(lock),owner=JSON.parse(await fs.readFile(lock));
            if(live(owner.pid))throw fail(409,'同一任务已由另一个窗口接收。');
            const after=await fs.stat(lock);
            if(before.ino===after.ino&&before.mtimeMs===after.mtimeMs)await fs.unlink(lock);
          } catch(error) {if(error.code!=='ENOENT')throw error;}
        }
      }
      throw fail(409,'任务正在由另一个窗口接收，请稍后重试。');
    } finally {await fs.unlink(candidate);}
  }
  for(const name of await fs.readdir(folder)) {
    if(!/^[a-f0-9]{64}\.json$/.test(name))continue;
    const t=JSON.parse(await fs.readFile(path.join(folder,name)));
    if(!t.events||!t.project||!t.runId)throw new Error('助手任务记录损坏，已停止写入。');
    tasks.set(key(t.project,t.runId),t);
    if(!terminal(t)&&!(t.owner&&live(t.owner))) {
      // Never replay a tool whose prior execution may already have changed the scene.
      t.owner=process.pid;t.status='failed';t.pending={};t.events.push({id:randomUUID(),type:'agent.message',text:'上次任务中断，已保留场景修改。请提交新任务继续。',
        at:new Date().toISOString(),runId:t.runId,msg:t.msgId});
      t.events.push({id:randomUUID(),type:'session.status_idle',stop:'end_turn',at:new Date().toISOString(),runId:t.runId,msg:t.msgId});
      await save(t);
    }
  }
  async function emit(t,type,fields={}) {
    const at=new Date(Math.max(Date.now(),Date.parse(t.events.at(-1)?.at??0)+1)).toISOString();
    const e={id:randomUUID(),type,at,runId:t.runId,msg:t.msgId,...fields};
    t.events.push(e);await save(t);events.emit(t.sid,e);return e;
  }
  const receipt=t=>({sid:t.sid,token:t.token,msgId:t.msgId,sendAt:t.sendAt,reused:false,budgetCents:t.budgetCents,
    spentCents:t.spentCents??null,toolsHash:t.toolsHash,tier:{keep:1},steps:{local:true,costKnown:t.spentCents!=null},
    rejected:[],unknown:[],warm:null,warmDead:[]});
  function authorized(body) {
    const t=[...tasks.values()].find(t=>t.sid===body.sid&&t.project===String(body.project??'local'));
    if(!t||t.token!==body.token)throw fail(403,'managed_task_token_invalid');
    if(t.owner!==process.pid&&!terminal(t)&&live(t.owner))throw fail(409,'该任务仍在另一个窗口执行，请回到该窗口继续。');
    return t;
  }
  async function finish(t,text,status='done') {
    if(t.status==='stopped')return;
    t.status=status;await emit(t,'agent.message',{text});await emit(t,'session.status_idle',{stop:'end_turn'});
  }
  async function plan(t) {
    if(t.busy||['done','failed','stopped'].includes(t.status))return;
    t.busy=true;t.controller=new AbortController();
    try {
      await emit(t,'session.status_running');
      if(t.local) {
        if(t.turns) {
          const result=t.messages.at(-1)?.content??'';
          let value;try{value=JSON.parse(result);}catch{value={error:result};}
          const free=value.nearest_free?.at;
          if((value.error||value.ok===false)&&t.turns<3&&Array.isArray(free)&&free.length===2&&free.every(Number.isFinite)) {
            t.localAt=free;await emit(t,'agent.message',{text:'原位置被占用，正在尝试附近的空白位置。'});
          } else {
            await finish(t,value.error||value.ok===false?'本机形体未能放置：'+(value.error??'请换一个空白位置。'):'已用本机基础形体放置小方块。');
            return;
          }
        }
      }
      if(++t.turns>12) {await finish(t,'已达到本次任务的 12 轮上限，场景修改已保留。','failed');return;}
      if(!t.local&&t.spentCents!=null&&t.budgetCents>0&&t.spentCents>=t.budgetCents) {
        t.status='paused';await emit(t,'agent.message',{text:'已达到配置价格估算的任务预算，可追加预算后继续。'});
        await emit(t,'session.status_idle',{stop:'budget_reached'});return;
      }
      await emit(t,'span.model_request_start');
      const tools=t.tools.filter(name=>specs[name]).map(name=>({type:'function',function:{name,description:specs[name][0],parameters:specs[name][1]}}));
      const assistant=t.local ? {role:'assistant',content:'使用本机基础形体放置小方块。',
        tool_calls:[{id:randomUUID(),type:'function',function:{name:'add_object',
          arguments:JSON.stringify({kind:'kit:clipflow_cube',x:t.localAt?.[0]??0,z:t.localAt?.[1]??0})}}]} :
        await model('complete',{messages:t.messages,tools},t.controller.signal);
      if(t.status==='stopped')return;
      const calls=assistant?.tool_calls??[];
      if(!Array.isArray(calls)||calls.length>16)throw new Error('模型返回了过多操作。');
      const actions=calls.map(call=>{
        const name=call.function?.name;if(!t.tools.includes(name)||!specs[name])throw new Error('模型请求了当前不支持的操作。');
        const input=JSON.parse(call.function.arguments??'{}');
        if(!input||typeof input!=='object'||Array.isArray(input))throw new Error('模型操作参数无效。');
        const problem=toolProblem(name,input);
        if(problem)throw new Error(problem);
        const id=call.id??randomUUID();
        if(typeof id!=='string'||id.length>128||t.received.includes(id))throw new Error('模型重复使用已执行的操作编号。');
        call.id=id;return {id,name,input};
      });
      if(new Set(actions.map(a=>a.id)).size!==actions.length)throw new Error('模型返回了重复的操作编号。');
      const cost=assistant._costCents;delete assistant._costCents;
      t.spentCents=Number.isFinite(cost)?(t.spentCents??0)+cost:t.local?0:null;
      t.messages.push(assistant);await emit(t,'span.model_request_end',{cost:Number.isFinite(cost)?cost/100:t.local?0:null});
      if(assistant.content)await emit(t,'agent.message',{text:assistant.content});
      if(!actions.length){await finish(t,assistant.content||'本次任务已结束。');return;}
      t.status='waiting';t.pending=Object.fromEntries(actions.map(a=>[a.id,a]));
      for(const a of actions)await emit(t,'agent.custom_tool_use',a);
      await emit(t,'session.status_idle',{stop:'requires_action'});
    } catch(error) {
      if(t.status!=='stopped')await finish(t,error.message,'failed');
    } finally {t.busy=false;t.controller=null;}
  }
  function stream(res,subs,started=null) {
    res.writeHead(200,{'Content-Type':'text/event-stream','Cache-Control':'no-store','X-Accel-Buffering':'no'});
    const ctl=(ev,data)=>res.write('event: '+ev+'\ndata: '+JSON.stringify(data)+'\n\n');
    if(started)ctl('started',receipt(started));
    const listeners=[];
    for(const sub of subs) {
      const t=authorized(sub);
      const send=e=>res.write('data: '+JSON.stringify({s:t.sid,e})+'\n\n');
      for(const e of t.events)if(e.at>(sub.after??''))send(e);
      ctl('caught',{s:t.sid,runId:t.runId,started:true});
      const listener=e=>{send(e);};
      events.on(t.sid,listener);listeners.push([t.sid,listener]);
    }
    const timer=setTimeout(()=>{ctl('segment',{});res.end();},25_000);
    const heartbeat=setInterval(()=>res.write(': keepalive\n\n'),8_000);
    res.on('close',()=>{clearTimeout(timer);clearInterval(heartbeat);for(const [sid,fn] of listeners)events.off(sid,fn);});
  }
  return {
    busy:project=>[...tasks.values()].some(t=>t.project===project&&!terminal(t)),
    subscribe(body,listener) {
      const t=authorized(body);
      for(const event of t.events)listener(event);
      events.on(t.sid,listener);
      return ()=>events.off(t.sid,listener);
    },
    status(body) {
      const t=authorized(body);
      return {status:t.status,turns:t.turns,cost:t.spentCents==null?null:t.spentCents/100,
        ms:Date.now()-Date.parse(t.sendAt)};
    },
    async handle(route,body,req,res) {
      const project=String(body.project??'local');
      if(route==='/health')return {status:'ok',local:true,capabilities:{basicShapes:true,model:await model('capabilities').catch(()=>({available:false}))}};
      if(route==='/model') {
        if(typeof body.text!=='string'||!body.text.trim()||body.text.length>16000)throw fail(400,'问题文本无效。');
        if(body.images?.length)throw fail(422,'本机问答暂不支持图片输入，请使用文字描述。');
        const controller=new AbortController(),cancel=()=>controller.abort(),start=Date.now();
        res?.once('close',cancel);
        try {
          const reply=await model('complete',{messages:[
            {role:'system',content:'你是本机 Cinemap 的文字问答助手。只能依据文本场景资料回答，没有接收截图；不能修改场景或声称执行操作。'},
            {role:'user',content:body.text+'\n场景资料：\n'+String(body.pack??'').slice(0,150000)}
          ],tools:[]},controller.signal);
          if(reply?.tool_calls?.length)throw Error('问答模式不能执行场景操作。');
          return {ok:true,text:String(reply?.content??''),ms:Date.now()-start,firstEvent:Date.now()-start,
            cost:Number.isFinite(reply?._costCents)?reply._costCents/100:null};
        } catch(error) {return {ok:false,error:error.message,ms:Date.now()-start};}
        finally {res?.off('close',cancel);}
      }
      if(route==='/task/start') {
        const runId=body.runId??body.taskId;
        if(typeof runId!=='string'||runId.length>128||typeof body.text!=='string'||!body.text.trim()||body.text.length>16000)throw fail(400,'任务文本或编号无效。');
        let t=tasks.get(key(project,runId));
        if(!t) {
          try {t=JSON.parse(await fs.readFile(disk({project,runId})));tasks.set(key(project,runId),t);}
          catch(error){if(error.code!=='ENOENT')throw error;}
        }
        if(!t) {
          const active=[...tasks.values()].filter(x=>!['done','failed','stopped'].includes(x.status)).length;
          if(active>=4)throw fail(429,'已有 4 个任务正在执行，请等待完成。');
          if(!Array.isArray(body.tools)||body.tools.length>200)throw fail(400,'工具列表无效。');
          const allowed=body.tools.map(x=>typeof x==='string'?x:x?.name).filter(x=>Object.hasOwn(specs,x));
          const local=/^(?:请|帮我)?(?:生成|添加|放(?:置)?|创建|做)(?:一个|一|1个?)?(?:白色的?)?(?:小)?(?:方块|立方体|cube)[。.!！]?$/iu.test(body.text.trim())&&allowed.includes('add_object');
          const instruction='你是本机 Cinemap 场景助手。仅使用提供的工具修改当前场景；先读取场景并使用真实对象 ID。'+
            '你只接收文本场景资料，未接收自动视角截图。'+
            '按用户要求操作，禁止在工具成功回执前声称完成；遇到错误或部分成功，根据回执调整。'+
            '不要生成 shell 命令，不访问私有服务。已知可用资源：'+catalog.slice(0,100).join(', ')+'。'+
            '白色小方块可用 kit:clipflow_cube。请求不支持的图片/3D模型生成时请如实说明。';
          await claim({project,runId});
          t={project,runId,owner:process.pid,sid:randomUUID(),token:randomUUID(),msgId:randomUUID(),sendAt:new Date().toISOString(),
            status:'running',events:[],turns:0,pending:{},received:[],tools:[...new Set(allowed)],toolsHash:body.toolsHash??null,
            budgetCents:Math.round(Math.max(0,Number(body.budgetUsd)||0)*100),local,
            messages:[{role:'system',content:instruction},{role:'user',content:body.text+'\n场景资料：\n'+String(body.pack??'').slice(0,150000)}]};
          t.spentCents=local?0:null;
          tasks.set(key(project,runId),t);await save(t);
          await emit(t,'user.message',{id:t.msgId,text:body.text});
          setImmediate(()=>plan(t));
        }
        if(t.owner!==process.pid&&!terminal(t)&&live(t.owner))throw fail(409,'该任务仍在另一个窗口执行，请回到该窗口继续。');
        if(body.stream){stream(res,[{project,sid:t.sid,token:t.token}],t);return null;}
        return receipt(t);
      }
      if(route==='/task/watch') {
        if(body.lookup) {const t=tasks.get(key(project,body.lookup.runId));return {found:!!t,pending:false,started:t?receipt(t):null};}
        const subs=body.subs??[];if(!Array.isArray(subs)||subs.length>8)throw fail(400,'订阅无效。');
        for(const sub of subs)authorized({...sub,project});
        stream(res,subs.map(x=>({...x,project})));return null;
      }
      if(route==='/task/result') {
        const t=authorized(body),accepted=[];
        if(!Array.isArray(body.results)||body.results.length>16)throw fail(400,'回执无效。');
        for(const result of body.results) {
          if(t.received.includes(result.id)){accepted.push(result.id);continue;}
          if(!t.pending[result.id]||t.status==='stopped')continue;
          const text=String(result.text??'').slice(0,64000);
          t.messages.push({role:'tool',tool_call_id:result.id,content:text});
          t.received.push(result.id);delete t.pending[result.id];accepted.push(result.id);
          await emit(t,'user.custom_tool_result',{use:result.id,text,error:!!result.error});
        }
        if(t.status==='waiting'&&!Object.keys(t.pending).length){t.status='running';await save(t);setImmediate(()=>plan(t));}
        return {ok:true,accepted};
      }
      if(route==='/task/stop') {
        const t=authorized(body);t.status='stopped';t.controller?.abort();t.pending={};
        await emit(t,'user.interrupt');await emit(t,'session.status_idle',{stop:'end_turn'});return {ok:true};
      }
      if(route==='/task/say') {
        const t=authorized(body);if(['done','failed','stopped'].includes(t.status))throw fail(409,'该任务已结束，请提交新任务。');
        t.messages.push({role:'user',content:String(body.text??'').slice(0,16000)});await save(t);return {ok:true,msgId:t.msgId,sayAt:new Date().toISOString()};
      }
      if(route==='/task/budget'||route==='/task/touch') {
        const t=authorized(body);
        if(route==='/task/budget') {
          if(!Number.isFinite(body.addUsd)||body.addUsd<=0||body.addUsd>1000)throw fail(400,'追加预算无效。');
          t.budgetCents+=Math.round(body.addUsd*100);await save(t);
          if(t.status==='paused'){t.status='running';setImmediate(()=>plan(t));}
        }
        return {ok:true,budgetCents:t.budgetCents,spentCents:t.spentCents??null};
      }
      if(route==='/task/prewarm')return {ok:true,warm:[],tasks:[]};
      if(route==='/state'||route==='/task/state') {
        const stateFolder=path.join(dataRoot,'assistant-state');await fs.mkdir(stateFolder,{recursive:true,mode:0o700});
        if(body.put!=null&&(!Array.isArray(body.put)||body.put.length>100))throw fail(400,'任务状态无效。');
        for(const row of body.put??[]) {
          if(typeof row.key!=='string'||row.key.length>200||JSON.stringify(row).length>500000)throw fail(400,'任务状态过大或缺少编号。');
          const filename=createHash('sha256').update(project+'\0'+row.kind+'\0'+row.key).digest('hex')+'.json';
          const temp=path.join(stateFolder,filename+'.'+randomUUID()+'.tmp');
          await fs.writeFile(temp,JSON.stringify({...row,project,updated_at:new Date().toISOString()}),{mode:0o600});
          await fs.rename(temp,path.join(stateFolder,filename));
        }
        const rows=[];
        for(const name of await fs.readdir(stateFolder))if(/^[a-f0-9]{64}\.json$/.test(name)) {
          const row=JSON.parse(await fs.readFile(path.join(stateFolder,name)));if(row.project===project)rows.push(row);
        }
        return {ok:true,store:'local',now:Date.now(),tasks:rows.filter(x=>x.kind==='task'),pool:{items:rows.filter(x=>x.kind!=='task')}};
      }
      // The original client uses two different contracts here. Empty intent
      // pieces disable the fast parser, but a successful /route response without
      // a tier becomes an empty successful reply ("好了") and swallows the text.
      // A route failure explicitly hands the original request to the Agent.
      if(route==='/jev/intent')return {pieces:[],src:'off'};
      if(route==='/jev/route')throw fail(503,'本机快捷路由未启用，已转交场景助手。');
      if(route.startsWith('/jev/'))throw fail(503,'本机尚未提供此快捷服务。');
      throw fail(422,'本机助手暂不支持此操作。');
    },
    close(){for(const t of tasks.values())if(t.owner===process.pid)t.controller?.abort();},
  };
}
