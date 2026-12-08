import {promises as fs} from 'node:fs';
import path from 'node:path';
import {createHash,randomBytes} from 'node:crypto';
import {sceneTools,toolProblem} from './scene-tool-contracts.mjs';

const fail=(status,message,code)=>Object.assign(Error(message),{status,code});
const text=value=>typeof value==='string'&&value.length>0&&value.length<=200;
const hash=value=>createHash('sha256').update(value).digest('hex');
const stable=value=>Array.isArray(value)?value.map(stable):value&&typeof value==='object'
  ?Object.fromEntries(Object.keys(value).sort().map(key=>[key,stable(value[key])])):value;
const terminal=op=>['succeeded','failed','unknown'].includes(op.status);

export async function createLocalAgent({dataRoot,projects,create,read,model,assets,assistantBusy=()=>false}) {
  const token=randomBytes(32).toString('hex'),clients=new Map(),operations=new Map();
  const folder=path.join(dataRoot,'agent-operations'),descriptor=path.join(dataRoot,'agent-bridge.json');
  await fs.mkdir(folder,{recursive:true,mode:0o700});
  const save=async op=>{
    const filename=path.join(folder,hash(op.operation_id)+'.json'),temp=filename+'.tmp';
    await fs.writeFile(temp,JSON.stringify(op),{mode:0o600});await fs.rename(temp,filename);
  };
  for(const name of await fs.readdir(folder)) {
    if(!/^[a-f0-9]{64}\.json$/.test(name))continue;
    const op=JSON.parse(await fs.readFile(path.join(folder,name)));
    if(!terminal(op)) {
      op.status='unknown';op.ok=false;op.error='宿主在回执前退出；请检查原场景，操作不会自动重放。';
      await save(op);
    }
    operations.set(op.operation_id,op);
  }
  let serial=Promise.resolve();
  const lock=fn=>{const next=serial.then(fn);serial=next.catch(()=>{});return next;};
  const online=()=>[...clients.values()].filter(c=>Date.now()-c.seen<12_000&&c.active);
  const editor=()=>{
    const available=online();
    if(available.length!==1)throw fail(409,available.length?'有多个活动 Cinemap 窗口，请只保留一个活动编辑器。':'请先打开 ClipFlow 的 Cinemap 工作区。','EDITOR_UNAVAILABLE');
    return available[0];
  };
  const schemas=client=>Object.entries(sceneTools).filter(([name])=>client.tools?.includes(name))
    .map(([name,[description,inputSchema]])=>({name,description,inputSchema}));
  const receipt=op=>({...op,request:undefined,fingerprint:undefined,client:undefined});
  async function call(name,args) {
    await lock(async()=>{
      for(const op of operations.values()) {
        if(terminal(op)||Date.now()-Date.parse(op.created_at)<120_000)continue;
        op.status='unknown';op.ok=false;
        op.error='未在两分钟内收到完整回执；请检查当前场景。原操作不会自动重放。';
        await save(op);
      }
    });
    if(!args||typeof args!=='object'||Array.isArray(args))throw fail(400,'参数必须为对象。');
    if(name==='cinemap_context') {
      const available=online();
      return {ok:true,editors:available.map(({id,scene,ready})=>({id,scene,ready})),
        external_agent_requires_model:false,model:await model('capabilities').catch(()=>({available:false})),
        local_cube:'kit:clipflow_cube',schema_source:'host-reviewed subset of pinned editor tools'};
    }
    if(name==='cinemap_projects')return {ok:true,projects:await projects()};
    if(name==='cinemap_assets') {
      if(!text(args.query))throw fail(400,'请提供不超过200字的资源查询。');
      return {ok:true,...await assets(args.query)};
    }
    if(name==='cinemap_operation') {
      if(!text(args.operation_id))throw fail(400,'缺少 operation_id。');
      const op=operations.get(args.operation_id);
      if(!op)throw fail(404,'没有此操作记录。','OPERATION_NOT_FOUND');
      return receipt(op);
    }
    if(name==='cinemap_tools') {
      const client=editor();
      if(!client.ready||client.scene?.id!==args.scene_id)throw fail(409,'请先打开指定世界并等待编辑器就绪。','SCENE_MISMATCH');
      return {ok:true,scene_id:args.scene_id,tools:schemas(client),
        original_tool_count:client.tools.length,schema_source:'host-reviewed subset',
        note:'Only these audited local tools are executable through this bridge; original cloud capabilities are not implied.'};
    }
    if(!['cinemap_create','cinemap_open','cinemap_execute','cinemap_save','cinemap_frame'].includes(name))
      throw fail(404,'没有此 Cinemap 工具。');
    if(!text(args.operation_id)||name==='cinemap_create'&&!text(args.name)
       ||name!=='cinemap_create'&&!text(args.scene_id))throw fail(400,'缺少有效操作编号、世界编号或名称。');
    const fingerprint=hash(JSON.stringify(stable({name,args})));
    let op=await lock(async()=>{
      const previous=operations.get(args.operation_id);
      if(previous) {
        if(previous.fingerprint!==fingerprint)throw fail(409,'同一 operation_id 不能用于不同操作。','IDEMPOTENCY_CONFLICT');
        return previous;
      }
      const client=editor();
      if(assistantBusy(client.scene?.id))throw fail(409,'内置助手正在操作此世界，请等待完成。','EDITOR_BUSY');
      if(client.busy&&[...operations.values()].some(op=>op.client===client.id&&op.status==='unknown'))
        throw fail(409,'编辑器仍在执行结果未明的命令，请查询它的回执。','EDITOR_BUSY');
      if(name==='cinemap_execute'||name==='cinemap_save'||name==='cinemap_frame') {
        if(!client.ready||client.scene?.id!==args.scene_id)throw fail(409,'活动世界已改变或尚未就绪。','SCENE_MISMATCH');
        if(name==='cinemap_execute') {
          const problem=toolProblem(args.tool,args.arguments);
          if(problem)throw fail(422,problem,'INVALID_TOOL_ARGUMENTS');
          if(!client.tools?.includes(args.tool))throw fail(422,'当前编辑器没有加载此工具。','TOOL_UNAVAILABLE');
        }
        if(name==='cinemap_frame'&&(!Array.isArray(args.center)||args.center.length!==3
           ||!args.center.every(n=>Number.isFinite(n)&&Math.abs(n)<=10000)
           ||!Number.isFinite(args.distance)||args.distance<3||args.distance>1000))
          throw fail(422,'相机中心需为三个有限坐标；距离应为3至1000米。','INVALID_ARGUMENTS');
      }
      if([...operations.values()].some(row=>!terminal(row)))
        throw fail(409,'上一项场景操作尚未结束，请先查询它的回执。','EDITOR_BUSY');
      const row={operation_id:args.operation_id,fingerprint,name,request:args,client:client.id,
        status:'queued',ok:false,created_at:new Date().toISOString()};
      // Durable intent precedes creation and dispatch; uncertain effects never replay.
      operations.set(row.operation_id,row);await save(row);
      if(name==='cinemap_create') {
        try {
          const scene=await create(args.name);
          row.scene_id=scene.id;await save(row);
        } catch(error) {
          row.status='failed';row.error=error.message;await save(row);
        }
      } else row.scene_id=args.scene_id;
      client.wake?.();
      return row;
    });
    if(!terminal(op))await new Promise(resolve=>{
      const end=Date.now()+55_000;
      const timer=setInterval(()=>{
        if(terminal(op)||Date.now()>end){clearInterval(timer);resolve();}
      },100);
    });
    return receipt(op);
  }
  return {
    busy:sceneId=>[...operations.values()].some(op=>!terminal(op)&&op.scene_id===sceneId),
    async start(origin) {
      const temp=descriptor+'.'+process.pid+'.tmp';
      await fs.writeFile(temp,JSON.stringify({origin,token,pid:process.pid,protocol:1}),{mode:0o600});
      await fs.rename(temp,descriptor);
    },
    async handle(route,body,req) {
      if(route==='call') {
        if(req.headers.authorization!=='Bearer '+token)throw fail(403,'Agent token rejected.','UNAUTHORIZED');
        return call(body.name,body.arguments);
      }
      // A custom header plus strict server Origin checks prevents cross-site form/fetch writes.
      if(req.headers['x-clipflow-editor']!=='1'||req.headers['sec-fetch-site']==='cross-site')
        throw fail(403,'Editor origin rejected.');
      if(!text(body.client))throw fail(400,'编辑器会话编号无效。');
      let client=clients.get(body.client);
      if(route==='heartbeat') {
        if(!client){client={id:body.client};clients.set(body.client,client);}
        Object.assign(client,{seen:Date.now(),active:body.active===true,ready:body.ready===true,
          busy:body.busy===true,
          scene:body.scene,tools:Array.isArray(body.tools)?body.tools.filter(text).slice(0,500):[]});
        return {ok:true};
      }
      if(!client)throw fail(409,'编辑器会话已过期。');
      if(route==='next') {
        const find=()=>[...operations.values()].find(op=>op.client===client.id&&op.status==='queued');
        if(!find())await new Promise(resolve=>{
          const timer=setTimeout(resolve,10_000);
          client.wake=()=>{clearTimeout(timer);resolve();};
        });
        client.wake=null;
        return lock(async()=>{
          const op=find();
          if(!op)return {ok:true,operation:null};
          if(!client.active||Date.now()-client.seen>=12_000)return {ok:true,operation:null};
          op.status='dispatched';op.dispatched_at=new Date().toISOString();await save(op);
          return {ok:true,operation:{operation_id:op.operation_id,name:op.name,scene_id:op.scene_id,arguments:op.request}};
        });
      }
      if(route==='result')return lock(async()=>{
        const op=operations.get(body.operation_id);
        if(!op||op.client!==client.id)throw fail(409,'操作与编辑器会话不匹配。');
        if(terminal(op)&&op.status!=='unknown')return {ok:true};
        const result=body.result;
        if(!result||typeof result!=='object')throw fail(400,'缺少执行回执。');
        let persisted;
        if(result.ok&&op.scene_id) {
          persisted=await read(op.scene_id);
          if(result.scene_id!==op.scene_id||!Number.isInteger(result.saved_revision)
             ||persisted.revision<result.saved_revision)
            throw fail(409,'未能核实同一场景的保存回执。','SAVE_UNVERIFIED');
        }
        op.result=result;op.status=result.ok?'succeeded':'failed';op.ok=result.ok===true;
        op.finished_at=new Date().toISOString();await save(op);return {ok:true};
      });
      throw fail(404,'Unknown local Agent endpoint.');
    },
    async close() {
      for(const client of clients.values())client.wake?.();
      try {
        const value=JSON.parse(await fs.readFile(descriptor));
        if(value.token===token)await fs.unlink(descriptor);
      } catch(error){if(error.code!=='ENOENT')throw error;}
    },
  };
}
