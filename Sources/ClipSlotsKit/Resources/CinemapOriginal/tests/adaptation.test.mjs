import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {promises as fs} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {randomUUID} from 'node:crypto';
import {gunzipSync} from 'node:zlib';
import {WebSocket} from '../vendor/ws/wrapper.mjs';
const resource=fileURLToPath(new URL('../',import.meta.url));
const output=process.env.CLIPSLOTS_TEST_DIR;
assert(output,'Set a guarded test output directory.');
const data=output+'/api-fixture-'+randomUUID();
await fs.mkdir(data,{recursive:true});
const checks=[],hosts=[];
const check=(ok,name)=>{assert(ok,name);checks.push(name);};
async function host() {
  const child=spawn(process.execPath,[resource+'server.mjs','--data',data],{stdio:['ignore','pipe','pipe']});
  const lines=createInterface({input:child.stdout});let errors='';
  child.stderr.on('data',d=>errors+=d);
  const origin=await new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>reject(Error('Startup timeout '+errors)),10000);
    child.once('exit',code=>{clearTimeout(timer);reject(Error('Startup exit '+code+' '+errors));});
    lines.once('line',line=>{clearTimeout(timer);resolve(new URL(JSON.parse(line).url).origin);});
  });
  const request=async(route,body)=>{
    const response=await fetch(origin+route,body===undefined?{}:{method:'POST',
      headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
    return {status:response.status,value:await response.json()};
  };
  const stop=async()=>{
    if(child.exitCode!==null)return;
    const done=once(child,'exit');child.kill();await done;lines.close();
    await fs.appendFile(output+'/api-host.log',errors);
  };
  const result={origin,request,stop};hosts.push(result);return result;
}
async function socket(host,origin=host.origin) {
  const ws=new WebSocket(host.origin.replace('http:','ws:')+'/api/agent/agent',{origin});
  const events=[],listeners=new Set();
  ws.on('message',buffer=>{const event=JSON.parse(buffer);events.push(event);for(const fn of listeners)fn(event);});
  const wait=fn=>{
    const prior=events.find(fn);if(prior)return Promise.resolve(prior);
    return new Promise((resolve,reject)=>{
      const timer=setTimeout(()=>{listeners.delete(receive);reject(Error('Socket event deadline '+JSON.stringify(events)));},10000);
      const receive=e=>{if(fn(e)){clearTimeout(timer);listeners.delete(receive);resolve(e);}};
      listeners.add(receive);
    });
  };
  await once(ws,'open');
  return {ws,events,wait,send:value=>ws.send(JSON.stringify(value)),
    close:async()=>{if(ws.readyState===WebSocket.CLOSED)return;const done=once(ws,'close');ws.close();await done;}};
}
try {
  const h=await host(),get=route=>h.request(route),post=(route,body)=>h.request(route,body);
  const cards=(await get('/api/engine/assets/cards')).value;
  check(cards.cards.length>1000&&cards.cards.length<5489,'Card index excludes unsupported recorded assets');
  const version=(await get('/v/8cf146fc4a/app/procgen/agent/assets/version.json')).value;
  check(version.built===cards.built,'Search index and version agree');
  const baked=JSON.parse(gunzipSync(Buffer.from(await (await fetch(h.origin+'/app/engine-baked/939a249ed17e6a5c.gz')).arrayBuffer())));
  check(baked.refsHash===cards.refsHash&&baked.cards.length===cards.cards.length,'Original baked loader receives the filtered card index');
  const opts={k:5,scope:'procedural',lang:'zh'};
  const fast=(await post('/api/engine/assets/fast',{items:[{q:'高层塔楼',opts},{q:'不存在的火星量子海豚飞船',opts}]})).value;
  check(JSON.stringify(fast.results[0].opts)===JSON.stringify(opts),'Fast response preserves original cache key options');
  check(fast.results[0].r.items[0]?.ref==='kind:tower','Chinese exact name finds executable tower');
  check(fast.results[1].r.items.length===0&&fast.results[1].r.confidence==='low','Unknown query does not invent confident matches');
  const expansion=(await post('/api/engine/assets/fast',{items:[],expand:{q:'玻璃塔冠',opts}})).value;
  check(expansion.results[0].r.items[0]?.ref==='kind:tower@玻璃塔冠','Expansion preserves exact original preset reference');
  const scoped=(await post('/api/engine/assets/search',{q:'tower',opts:{scope:'kit'}})).value;
  check(scoped.r.items.every(c=>c.type==='kit'),'Kit scope never returns procedural objects');
  const detail=(await post('/api/engine/assets/cards',{refs:['kind:tower','kind:tower@玻璃塔冠','kind:missing']})).value;
  check(detail.cards['kind:tower@玻璃塔冠']?.parent==='kind:tower'&&!detail.cards['kind:missing'],'Expanded cards preserve parent and omit missing refs');
  check((await post('/api/engine/assets/fast',{items:new Array(25).fill({q:'tower'})})).status===400,'Oversized search batch is rejected');
  const thumbs=(await get('/v/8cf146fc4a/app/procgen/shell/thumbs/variants.json')).value;
  check(thumbs.tower._localSprite===false&&thumbs.f_bed._localSprite===true,'Sprite metadata distinguishes absent and bundled images');
  check((await get('/api/health')).value.voice.ready===false,'Unavailable voice service is reported honestly');
  check((await get('/api/agent/jobs/health')).value.threeD===false,'Unavailable cloud 3D service is reported honestly');
  check((await get('/api/agent/jobs/catalog')).value.enabled===false,'Cloud job catalog is disabled without fake assets');
  const intent=await post('/api/agent/jev/intent',{text:'生成一个小方块'});
  check(intent.status===200&&intent.value.src==='off'&&intent.value.pieces.length===0,
    'Disabled fast intent uses the original intent contract');
  const route=await post('/api/agent/jev/route',{text:'生成一个小方块'});
  check(route.status===503&&!Object.hasOwn(route.value,'reply'),
    'Unimplemented quick route triggers original Agent fallback instead of empty successful reply');
  const answer=(await post('/api/agent/model',{text:'这是什么场景？'})).value;
  check(answer.ok===false&&answer.error.includes('模型配置中心'),'Answer-only mode reports unavailable model without false success');
  const thread={project:'shared',summary:'fixture',turns:[{t:1,text:'添加方块',reply:'已完成',ok:true}],updated:100,agentAt:50,v:1};
  check((await post('/api/agent/thread',thread)).value.ok,'Thread snapshot is saved');
  const peer=await host();
  check((await peer.request('/api/agent/thread?project=shared')).value.turns.length===1,'Second host reads durable thread');
  check((await peer.request('/api/agent/thread',{...thread,updated:99})).status===409,'Stale window cannot overwrite newer conversation');
  check((await get('/api/agent/thread?project=other')).value.turns.length===0,'Conversation records are isolated by project');
  const s=await socket(h);
  try {
    check((await s.wait(e=>e.type==='ready')).key===true,'Original socket handshake succeeds');
    s.send({type:'hello',tools:[{name:'add_object'}]});
    s.send({type:'start',project:'socket',runId:'cube',text:'添加一个小方块'});
    const call=await s.wait(e=>e.type==='tool_call');
    check(call.name==='add_object'&&call.args.kind==='kit:clipflow_cube','Socket emits actual executor tool call');
    check(!s.events.some(e=>e.kind==='final'),'Assistant never finalizes before tool feedback');
    s.send({type:'tool_result',callId:call.callId,result:{ok:true,id:'actual-fixture-object'}});
    const final=await s.wait(e=>e.kind==='final');
    check(final.text.includes('放置小方块')&&final.cost===0,'Tool feedback leads to accurate local completion');
    s.send({type:'start',project:'socket',runId:'cube',text:'添加一个小方块'});
    await s.wait(e=>e.type==='error'&&e.error.includes('编号已使用'));
    check(s.events.filter(e=>e.type==='tool_call').length===1,'Duplicate run cannot reissue executed mutation');
    s.send({type:'start',project:'socket',runId:'stop',text:'添加一个小方块'});
    await s.wait(e=>e.type==='tool_call'&&e.runId==='stop');
    s.send({type:'stop'});
    await s.wait(e=>e.kind==='stopped'&&e.runId==='stop');
    check(true,'Socket stop interrupts task');
    s.send({type:'start',project:'socket',runId:'no-model',text:'帮我布置餐厅'});
    const missing=await s.wait(e=>e.kind==='error'&&e.runId==='no-model');
    check(missing.error.includes('模型配置中心'),'Missing model returns actionable error through original socket');
    s.send({type:'start',project:'socket',runId:'disconnect',text:'添加一个小方块'});
    await s.wait(e=>e.type==='tool_call'&&e.runId==='disconnect');
  } finally {await s.close();}
  const rejection=await new Promise(resolve=>{
    const ws=new WebSocket(h.origin.replace('http:','ws:')+'/api/agent/agent',{origin:'https://untrusted.example'});
    ws.on('error',()=>{});
    ws.on('unexpected-response',(_,response)=>{resolve(response.statusCode);response.resume();ws.terminate();});
  });
  check(rejection===403,'Cross-origin socket upgrade is rejected');
  await h.stop();await peer.stop();
  const restarted=await host();
  check((await restarted.request('/api/agent/thread?project=shared')).value.summary==='fixture','Conversation survives full host restart');
  const tasks=await fs.readdir(data+'/assistant-tasks');
  const records=await Promise.all(tasks.filter(x=>x.endsWith('.json')).map(x=>fs.readFile(data+'/assistant-tasks/'+x,'utf8').then(JSON.parse)));
  check(['stopped','failed'].includes(records.find(t=>t.runId==='disconnect').status),'Disconnected execution is not silently replayed');
  const report={passed:true,checks:checks.length,names:checks,cards:cards.counts,nativeModel:'No live provider calls in this suite'};
  await fs.writeFile(output+'/api-verification.json',JSON.stringify(report,null,2));
  console.log(JSON.stringify(report));
} finally {for(const h of hosts)await h.stop();}
