import assert from 'node:assert/strict';
import {promises as fs} from 'node:fs';
import path from 'node:path';
import {createLocalAgent} from '../local-agent.mjs';
import {toolProblem} from '../scene-tool-contracts.mjs';

const root=process.argv[2];
assert(root,'Pass an isolated output directory');
await fs.mkdir(root,{recursive:true});
const dataRoot=await fs.mkdtemp(path.join(root,'bridge-unit-'));
const rows=new Map();
let count=0;
const check=(truth)=>{assert(truth);count++;};
const config={dataRoot,projects:()=>[...rows.values()],create:async name=>{
  const row={id:'world-1',name,revision:2,data:{objects:[]}};rows.set(row.id,row);return row;
},read:id=>rows.get(id),model:async()=>({available:false}),assets:async()=>({r:{items:[]}})};
let service=await createLocalAgent(config);
await service.start('http://127.0.0.1:57622');
const descriptor=JSON.parse(await fs.readFile(path.join(dataRoot,'agent-bridge.json')));
check((await fs.stat(path.join(dataRoot,'agent-bridge.json'))).mode%512===0o600);
const external={headers:{authorization:'Bearer '+descriptor.token}};
const ui={headers:{'x-clipflow-editor':'1'}};
const call=(name,args={})=>service.handle('call',{name,arguments:args},external);
const beat=(patch={})=>service.handle('heartbeat',{client:'test-editor',active:true,ready:true,
  tools:['add_object','query_objects','update_object'],scene:{id:'world-1'},...patch},ui);
await assert.rejects(()=>service.handle('call',{name:'cinemap_context',arguments:{}},{headers:{}}),/token/);count++;
await assert.rejects(()=>service.handle('heartbeat',{client:'bad'}, {headers:{'x-clipflow-editor':'1','sec-fetch-site':'cross-site'}}),/origin/);count++;
await beat();
check((await call('cinemap_context')).external_agent_requires_model===false);
check(toolProblem('query_objects',{ids:['o1']})!==null);
check(toolProblem('query_objects',{ref:'o1',scope:'world'})!==null);
check(toolProblem('query_objects',{kinds:['f_huts'],scope:'world'})===null);
check(toolProblem('update_object',{id:'o1',size:{w:2,d:3,h:4}})===null);
check(toolProblem('find_assets',{query:'灯塔',k:4})===null);
check(toolProblem('shoot',{op:'make',technique:'static_locked_wide',subject:[6,7],dur:3})===null);
check(toolProblem('shoot',{op:'make',technique:'static_locked_wide'})!==null);
check(toolProblem('shoot',{op:'export',subject:'o1'})!==null);
check(toolProblem('scene',{do:'select',id:'sc2'})===null);
check(toolProblem('scene',{do:'delete',id:'sc2'})!==null);
check(toolProblem('block_plan',{mode:'patch',people:[
  {id:'A',at:[0,0],actions:[{to:[2,3],go:'walk'}]},
  {id:'B',at:[2,0],actions:[{to:[3,0],go:'run'}]},
]})===null);
check(toolProblem('block_plan',{mode:'patch',people:[{id:'A',at:[0,0]},{id:'A',at:[2,0]}]})!==null);
check(toolProblem('cam_add',{who:'A',size:'wide',mm:28})===null);
check(toolProblem('cut',{op:'set',list:[{cam:'1',t:0},{cam:'2',t:2}]})===null);
check(toolProblem('cut',{op:'set',list:[{cam:'1',t:1},{cam:'2',t:0}]})!==null);
check(toolProblem('god_code',{code:'1'})!==null);
const args={operation_id:'create-1',name:'Test world'};
const creation=call('cinemap_create',args);
const dispatched=await service.handle('next',{client:'test-editor'},ui);
check(dispatched.operation.scene_id==='world-1');
await service.handle('result',{client:'test-editor',operation_id:'create-1',result:{ok:true,scene_id:'world-1',saved_revision:2}},ui);
const created=await creation;check(created.status==='succeeded');
check((await call('cinemap_create',args)).finished_at===created.finished_at);
check(rows.size===1);
await assert.rejects(()=>call('cinemap_create',{...args,name:'Different'}),/operation_id/);count++;
await assert.rejects(()=>call('cinemap_execute',{scene_id:'other',operation_id:'wrong-world',tool:'add_object',arguments:{kind:'kit:clipflow_cube',x:0,z:0}}),/活动世界/);count++;
await assert.rejects(()=>call('cinemap_execute',{scene_id:'world-1',operation_id:'bad-tool',tool:'god_code',arguments:{}}),/尚未开放/);count++;
await assert.rejects(()=>call('cinemap_execute',{scene_id:'world-1',operation_id:'bad-schema',tool:'query_objects',arguments:{ids:['o1']}}),/参数/);count++;
await service.handle('heartbeat',{client:'second-editor',active:true},ui);
await assert.rejects(()=>call('cinemap_tools',{scene_id:'world-1'}),/多个活动/);count++;
await service.handle('heartbeat',{client:'second-editor',active:false},ui);
await beat({busy:true}); // A terminal receipt outranks a heartbeat that arrived earlier.
const pending=call('cinemap_save',{scene_id:'world-1',operation_id:'save-2'});
await service.handle('next',{client:'test-editor'},ui);
await assert.rejects(()=>service.handle('result',{client:'test-editor',operation_id:'save-2',result:{ok:true,scene_id:'wrong',saved_revision:2}},ui),/保存回执/);count++;
await service.handle('result',{client:'test-editor',operation_id:'save-2',result:{ok:false,error:'save failed'}},ui);
check((await pending).status==='failed');
await service.close();
// Crash recovery: persist an interrupted dispatch, then restart without replaying.
const interrupted={operation_id:'crashed',fingerprint:'original',status:'dispatched',ok:false,created_at:new Date().toISOString()};
const crypto=await import('node:crypto'),filename=crypto.createHash('sha256').update('crashed').digest('hex')+'.json';
await fs.writeFile(path.join(dataRoot,'agent-operations',filename),JSON.stringify(interrupted));
service=await createLocalAgent(config);await service.start('http://127.0.0.1:57622');
const restarted=JSON.parse(await fs.readFile(path.join(dataRoot,'agent-bridge.json')));
const recovered=await service.handle('call',{name:'cinemap_operation',arguments:{operation_id:'crashed'}},
  {headers:{authorization:'Bearer '+restarted.token}});
check(recovered.status==='unknown'&&recovered.ok===false);
await service.close();
console.log(JSON.stringify({passed:true,checks:count,note:'Protocol tests use a simulated editor; actual rendering is verified separately.'}));
