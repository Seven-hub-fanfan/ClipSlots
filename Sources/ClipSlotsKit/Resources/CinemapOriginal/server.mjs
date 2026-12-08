/**
 * Local filesystem/API host for unchanged original Cinemap client bytes.
 * This is ClipSlots adapter code, not the original TapNow server implementation.
 */
import http from 'node:http';
import {promises as fs} from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {randomUUID} from 'node:crypto';
import {gunzipSync,gzipSync} from 'node:zlib';
import {createHash} from 'node:crypto';
import {adaptClientResource} from './host-compatibility.mjs';
import {createInteriorService} from './interior-service.mjs';
import {createAssistantService} from './assistant-service.mjs';
import {createModelBridge} from './model-bridge.mjs';
import {localCube} from './local-primitives.mjs';
import {createAssetSearch} from './asset-search.mjs';
import {attachAssistantSocket} from './assistant-socket.mjs';
import {createThreadStore} from './assistant-thread.mjs';
import {createLocalAgent} from './local-agent.mjs';
import {createProjectPreviewStore,projectPreviewKey} from './project-preview-store.mjs';
const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, 'www');
const args = process.argv.slice(2);
const argument = (key, fallback) => args.includes(key) ? args[args.indexOf(key) + 1] : fallback;
const dataRoot = path.resolve(argument('--data', path.join(here, '.local-data')));
const workspaceIndex = argument('--workspaces', null);
const theme = argument('--theme', 'dark');
const user = {id: 'clipslots-local-cinemap', displayName: '本机项目', loginName: 'local'};
const templates = JSON.parse(await fs.readFile(path.join(root, '_responses/api/templates.json')));
const allowed = new Set(['blank', ...templates.map(t => t.id)]);
const config = JSON.parse(await fs.readFile(path.join(here, 'public-config.json')));
const manifest = JSON.parse(await fs.readFile(path.join(here, 'manifest.json')));
const storagePath = path.join(here, 'storage-manifest.json');
let storage = {stored: {}, previewAliases: {}, hdPreviews: []};
try { storage = JSON.parse(await fs.readFile(storagePath)); }
catch (error) { if (error.code !== 'ENOENT') throw error; }
async function readResource(relative) {
  const effective = storage.previewAliases[relative] ?? relative;
  const entry = storage.stored[effective];
  const data = await fs.readFile(path.join(root, entry?.relative ?? effective));
  return entry ? gunzipSync(data, {maxOutputLength: entry.bytes}) : data;
}
const localModels = JSON.parse(await fs.readFile(path.join(here, 'local-models.json')).catch(error => {
  if (error.code !== 'ENOENT') throw error;
  return '[]';
}));
const localMeshes = new Map(localModels.map(r => [r.originalKitFile, r]));
const hdRoot = path.join(dataRoot, 'previews-hd');
async function readHD(relative) {
  const expected = storage.hdPreviews.find(r => r.path === relative);
  if (!expected) return null;
  try {
    const data = await fs.readFile(path.join(hdRoot, expected.relative));
    if (data.length !== expected.bytes) return null;
    if (createHash('sha256').update(data).digest('hex') !== expected.sha256) return null;
    return data;
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
    return null;
  }
}
const assets = new Map(manifest.filter(r => !r.requestQuery && !r.requestBody).map(r => [r.path, r]));
const thumbnailRoot='v/8cf146fc4a/app/procgen/shell/thumbs/';
const availableResource=async relative=>{
  const effective=storage.previewAliases[relative]??relative;
  try{await fs.access(path.join(root,storage.stored[effective]?.relative??effective));return true;}
  catch{return false;}
};
const thumbKinds=JSON.parse(await readResource(thumbnailRoot+'index.json'));
const thumbVariants=JSON.parse(await readResource(thumbnailRoot+'variants.json'));
const presentKinds=[];
for(const id of thumbKinds)
  if(await availableResource(thumbnailRoot+'k/'+id+'.webp'))presentKinds.push(id);
for(const [id,entry]of Object.entries(thumbVariants)){
  const key=id.replace(/[^A-Za-z0-9_\-.]/g,c=>'_'+c.codePointAt(0).toString(16));
  entry._localSprite=await availableResource(thumbnailRoot+'v/'+key+'.webp');
}
const adaptedThumbnailIndices=new Map([
  [thumbnailRoot+'index.json',Buffer.from(JSON.stringify(presentKinds))],
  [thumbnailRoot+'variants.json',Buffer.from(JSON.stringify(thumbVariants))],
]);
for (const model of localModels) assets.set(model.path, model);
const queryAssets = manifest.filter(r => r.requestQuery);
const filmResponses = new Map(manifest.filter(r => r.path === '/api/agent/filmset'
  && r.requestBody?.id && r.bytes).map(r => [r.requestBody.id, r]));
const catalogItems = new Map(), catalogUnavailable = new Set();
const catalogMeshes = new Map(manifest.filter(r => r.originalKitFile && r.bytes &&
  r.path === '/kit-files/' + r.sha256.slice(0, 32) + '.glb').map(r => [r.originalKitFile, r]));
for (const record of manifest.filter(r => r.path === '/api/engine/assets/od' && r.requestBody)) {
  const response = JSON.parse(await fs.readFile(path.join(root, record.relative)));
  for (const [key, item] of Object.entries(response.items)) catalogItems.set(key, item);
  for (const key of response.unavailable ?? []) catalogUnavailable.add(key);
}
for (const record of manifest) {
  if (record.bytes && record.originalRedirectPath) assets.set(record.originalRedirectPath, record);
}
const cube = localCube();
catalogItems.set(cube.ref, cube.item);
catalogMeshes.set(cube.mesh.originalKitFile, cube.mesh);
const interior = await createInteriorService(new URL('./www/', import.meta.url), manifest);
const model = createModelBridge(args.includes('--native-model-bridge'));
const search = await createAssetSearch({read:readResource,available:availableResource,catalogItems,
  hasMesh:kit=>catalogMeshes.has(kit.file)||localMeshes.has(kit.file)||assets.has('/kit-files/'+kit.loc+'.glb')});
const bakedSearchIndex=gzipSync(Buffer.from(JSON.stringify(search.index)));
const assistant = await createAssistantService(dataRoot, model, [...catalogItems.keys(),...search.refs]);
const regression = process.env.CLIPSLOTS_CINEMAP_REGRESSION === '1';
const regressionTrace = regression
  && process.env.CLIPSLOTS_CINEMAP_TRACE === '1';
const bridgeBytes = await fs.readFile(path.join(here, 'host-bridge.js'));
const hostBridge = Buffer.concat([bridgeBytes,
  Buffer.from('\n'), await fs.readFile(path.join(here, 'local-agent-client.js')),
  Buffer.from('\n'), await fs.readFile(path.join(here, 'native-speech.js')),
  ...(regression ? [Buffer.from('\n'), await fs.readFile(path.join(here, 'tests/move-object.js'))] : []),
  ...(regressionTrace ? [Buffer.from('\n'), await fs.readFile(path.join(here, 'tests/page-trace.js'))] : [])
]);
let origin;
await fs.mkdir(dataRoot, {recursive: true});
const statePath = path.join(dataRoot, 'projects.json');
const lockPath = path.join(dataRoot, 'projects.lock');
let state;
try {state = JSON.parse(await fs.readFile(statePath));}
catch (error) {if (error.code !== 'ENOENT') throw error; state = {scenes: [], prefs: {}, activity: []};}
let writes = Promise.resolve();
let operations = Promise.resolve();
function withSharedState(action) {
  const next = operations.then(async () => {
    const token = randomUUID();
    const candidate = lockPath + '.' + token + '.candidate';
    await fs.writeFile(candidate, JSON.stringify({pid: process.pid, token}), {mode: 0o600, flag: 'wx'});
    let locked = false;
    try {
      for (let attempt = 0; attempt < 400; attempt++) {
        try {
          // A hard link publishes fully written ownership metadata atomically.
          await fs.link(candidate, lockPath);
          locked = true;
          break;
        } catch (error) {
          if (error.code !== 'EEXIST') throw error;
          try {
            const before = await fs.stat(lockPath);
            const owner = JSON.parse(await fs.readFile(lockPath, 'utf8'));
            if (Number.isInteger(owner.pid) && owner.pid > 0) {
              try {process.kill(owner.pid, 0);}
              catch (probe) {
                if (probe.code === 'ESRCH') {
                  const after = await fs.stat(lockPath);
                  if (before.ino === after.ino && before.mtimeMs === after.mtimeMs) await fs.unlink(lockPath);
                }
              }
            }
          } catch (probe) {
            if (probe.code !== 'ENOENT' && !(probe instanceof SyntaxError)) throw probe;
          }
          await new Promise(resolve => setTimeout(resolve, 10));
        }
      }
      if (!locked) throw fail(409, '另一个窗口正在保存，请稍后重试。', {conflict: true});
      try {
        try {state = JSON.parse(await fs.readFile(statePath));}
        catch (error) {if (error.code !== 'ENOENT') throw error; state = {scenes: [], prefs: {}, activity: []};}
        return await action();
      } finally {
        const owner = JSON.parse(await fs.readFile(lockPath, 'utf8'));
        if (owner.token === token) await fs.unlink(lockPath);
      }
    } finally {
      await fs.unlink(candidate);
    }
  });
  operations = next.catch(() => {});
  return next;
}
function persist() {
  const body = JSON.stringify(state);
  const next = writes.then(async () => {
    const temp = statePath + '.' + randomUUID() + '.tmp';
    await fs.writeFile(temp, body, {mode: 0o600});
    await fs.rename(temp, statePath);
  });
  writes = next.catch(() => {});
  return next;
}
const summary = ({data, ...row}) => row;
const fail = (status, message, extra = {}) => Object.assign(new Error(message), {status, ...extra});
async function bodyOf(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > 64 * 1024 * 1024) throw fail(413, '文件超过本机宿主限制。');
    chunks.push(chunk);
  }
  const buffer = Buffer.concat(chunks);
  const decoded = req.headers['x-body-encoding'] === 'gzip'
    ? gunzipSync(buffer, {maxOutputLength: 64 * 1024 * 1024}) : buffer;
  return decoded.length ? JSON.parse(decoded) : {};
}
async function activeWorkspace() {
  if (!workspaceIndex) return 'personal';
  try {
    const index = JSON.parse(await fs.readFile(workspaceIndex, 'utf8'));
    return index.teams?.some(team => team.id === index.active) ? index.active : 'personal';
  } catch (error) {
    if (error.code === 'ENOENT') return 'personal';
    throw error;
  }
}
const projectWorkspace = row => row.workspace_id ?? 'personal';
function apiSceneGet(url, workspace = 'personal') {
  if (url.searchParams.get('trash') === '1') {
    const rows = (state.sceneTrash ?? []).filter(row => projectWorkspace(row) === workspace);
    return {data: rows.map(summary), total: rows.length};
  }
  if (url.searchParams.has('id')) {
    const row = state.scenes.find(x => x.id === url.searchParams.get('id'));
    if (!row) throw fail(404, '本机没有这个项目。');
    return {data: row};
  }
  const offset = Math.max(0, Number(url.searchParams.get('offset')) || 0);
  const rows = state.scenes.filter(s => !s.is_template && projectWorkspace(s) === workspace)
    .sort((a, b) => b.updated_at.localeCompare(a.updated_at));
  return {data: rows.slice(offset, offset + 50).map(summary), total: rows.length};
}
async function apiScenePost(body, workspace) {
  if (regression) console.error(JSON.stringify({sceneAction:body.action ?? "update",id:body.id,
    requestedRevision:body.revision,currentRevision:state.scenes.find(row=>row.id===body.id)?.revision}));
  const before = structuredClone(state);
  try {
  const action = body.action;
  if (action === 'restore-trash' || action === 'purge-trash') {
    if (!Array.isArray(body.ids) || !body.ids.length ||
        body.ids.some(id => typeof id !== 'string' || !id) || new Set(body.ids).size !== body.ids.length) {
      throw fail(400, '请选择回收站中的项目。');
    }
    const ids = new Set(body.ids);
    const deleted = (state.sceneTrash ?? []).filter(row => ids.has(row.id) && projectWorkspace(row) === workspace);
    if (deleted.length !== ids.size || deleted.some(row => row.is_template || state.scenes.some(x => x.id === row.id))) {
      throw fail(409, '回收站列表已变化，请重新选择。');
    }
    if (action === 'restore-trash') {
      const now = new Date().toISOString();
      state.scenes.unshift(...deleted.map(({deleted_at, ...record}) =>
        ({...record, revision: record.revision + 1, updated_at: now})));
    }
    state.sceneTrash = state.sceneTrash.filter(row => !ids.has(row.id));
    await persist();
    if (action === 'purge-trash') {
      // Cache cleanup never rolls back a successful project database commit.
      try { await projectPreviews.discardProjects(ids); }
      catch (error) { console.error('Deleted project preview cleanup:',error.message); }
    }
    return apiSceneGet(new URL('http://localhost/api/scenes?trash=1'), workspace);
  }
  let row = body.id && state.scenes.find(x => x.id === body.id);
  let backup;
  if (action === 'restore') {
    const deleted = (state.sceneTrash ?? []).find(x => x.id === body.id);
    if (!deleted) throw fail(404, '回收站中没有这个项目。');
    if (row) throw fail(409, '这个项目已经恢复。', {conflict: true});
    const {deleted_at, ...record} = deleted;
    row = {...record, revision: record.revision + 1, updated_at: new Date().toISOString()};
    state.scenes.unshift(row);
    state.sceneTrash = state.sceneTrash.filter(x => x.id !== row.id);
  } else
  if (['create', 'from-template', 'duplicate'].includes(action) || (!body.id && !action)) {
    if (row && action !== 'duplicate') throw fail(409, 'This project changed.', {conflict: true});
    const source = action === 'duplicate' ? state.scenes.find(x => x.id === body.id)
      : action === 'from-template' ? state.scenes.find(x => x.id === body.template_id) : null;
    const starter = source?.starter ?? body.starter ?? 'blank';
    if (!allowed.has(starter)) throw fail(400, 'Unknown original template.');
    row = {
      id: action === 'duplicate' ? randomUUID() : body.id ?? randomUUID(),
      name: body.name || source?.name || '未命名世界', starter, revision: 1,
      created_at: new Date().toISOString(), updated_at: new Date().toISOString(),
      is_template: !!body.is_template,
      ...(workspace !== 'personal' ? {workspace_id: workspace} : {}),
      data: body.data ?? structuredClone(source?.data ?? {app: 'whitebox-workshop', pending: true, starter, seed: 1}),
      thumbnail: body.thumbnail ?? source?.thumbnail ?? null,
      ...(typeof body.thumbnail!=='string'&&source?.thumbnailStale?{thumbnailStale:true}:{}),
    };
    state.scenes.unshift(row);
  } else {
    if (!row) throw fail(404, '本机没有这个项目。');
    if (body.revision != null && body.revision !== row.revision) {
      throw fail(409, 'This project changed in another window.', {conflict: true});
    }
    if (['delete', 'reset'].includes(action) && row.is_template) {
      throw fail(400, '请在项目中操作，模板库保持不变。');
    }
    if (action === 'delete') {
      state.sceneTrash ??= [];
      state.sceneTrash.unshift({...structuredClone(row), deleted_at: new Date().toISOString()});
      state.scenes = state.scenes.filter(x => x.id !== row.id);
    } else if (action === 'reset') {
      if (!allowed.has(row.starter)) throw fail(400, '项目的初始模板不可用，已保留当前世界。');
      const now = new Date().toISOString();
      backup = {...structuredClone(row), id: randomUUID(), name: row.name + ' · 恢复前副本',
        revision: 1, created_at: now, updated_at: now};
      state.scenes.unshift(backup);
      row.data = {app: 'whitebox-workshop', pending: true, starter: row.starter, seed: 1};
      row.thumbnail = null;
      delete row.thumbnailStale;
      row.revision++;
      row.updated_at = now;
    }
    else {
      if (typeof body.name === 'string') row.name = body.name.slice(0, 200);
      const hasNewThumbnail=typeof body.thumbnail==='string'&&body.thumbnail!==row.thumbnail;
      if (body.data) {
        if (row.thumbnail && !hasNewThumbnail && !row.thumbnailStale
          && projectPreviewKey(row)!==projectPreviewKey({...row,data:body.data})) row.thumbnailStale=true;
        row.data = body.data;
      }
      if (hasNewThumbnail) {
        row.thumbnail = body.thumbnail;
        delete row.thumbnailStale;
      }
      row.revision++;
      row.updated_at = new Date().toISOString();
    }
  }
  await persist();
  return {data: row, ...(backup ? {backup: summary(backup)} : {})};
  } catch (error) {
    // Failed disk writes must not publish an in-memory deletion or reset.
    state = before;
    throw error;
  }
}
async function api(url, req) {
  const p = url.pathname, get = req.method === 'GET', body = get ? {} : await bodyOf(req);
  if (p === '/api/session') return user;
  if (p === '/api/config') return {...config, posthogKey: null, posthogHost: null};
  if (['/api/templates', '/api/scenes', '/api/prefs', '/api/activity'].includes(p)) {
    return withSharedState(async () => {
      if (p === '/api/templates') return [...templates, ...state.scenes.filter(s => s.is_template).map(summary)];
      if (p === '/api/scenes') {
        const workspace = await activeWorkspace();
        return get ? apiSceneGet(url, workspace) : apiScenePost(body, workspace);
      }
      if (p === '/api/prefs') {
        if (!get) {state.prefs[body.key] = body.value; await persist();}
        const key = get ? url.searchParams.get('key') : body.key;
        return {user: user.id, value: state.prefs[key] ?? null};
      }
      if (!get) {state.activity.push(body); await persist();}
      return {data: state.activity};
    });
  }
  if (p === '/api/library' || p === '/api/account/assets') return {data: [], total: 0};
  if (p === '/api/tapnow/identity/status') return {connected: false};
  if (p === '/api/logout') return {ok: true};
  if (p === '/api/account/avatar') return {};
  if (p === '/api/health') return {voice:{ready:false},local:true};
  if (p === '/api/engine/assets/cards') return get ? search.index : search.cards(body);
  if (p === '/api/engine/assets/fast' && !get) return search.fast(body);
  if (p === '/api/engine/assets/search' && !get) return search.search(body);
  if (p === '/api/engine/assets/split' && !get) {
    if (typeof body.query !== 'string' || body.query.length > 1000) throw fail(400, '搜索参数无效。');
    // The original client expects a list before lexical search. Keep individual
    // phrases intact, and only split on punctuation that the user supplied.
    const out = body.query.split(/[,，;；、\n]+/u).map(part => part.trim()).filter(Boolean);
    if (out.length > 12) throw fail(400, '请分批搜索素材。');
    return {out};
  }
  if (p === '/api/engine/interior/building-plan') return {def: interior.plan(body)};
  if (p === '/api/engine/interior/set') return interior.set(body);
  if (p === '/api/engine/interior/furnish') return interior.furnish(body);
  if (p === '/api/engine/interior/room-template') return interior.roomTemplate(body);
  if (p === '/api/engine/interior/piece') return interior.piece(body);
  if (process.env.CLIPSLOTS_CINEMAP_REGRESSION === '1'
      && ['/api/engine/assets/od', '/api/engine/assets/fast'].includes(p)) {
    console.error(JSON.stringify({originalDependencyRequest: p, body}));
  }
  if (p === '/api/engine/assets/od' && !get) {
    if (!Array.isArray(body.keys) || body.keys.length > 64 ||
        body.keys.some(key => typeof key !== 'string')) throw fail(400, 'Invalid catalog lookup.');
    const unknown = body.keys.filter(key => !catalogItems.has(key) && !catalogUnavailable.has(key));
    if (unknown.length && !(body.partial === 1 && body.keys.some(key => catalogItems.has(key)))) {
      throw fail(503, '此资源目录项尚未从原版恢复。', {code: 'ORIGINAL_CATALOG_UNAVAILABLE'});
    }
    return {items: Object.fromEntries(body.keys.filter(key => catalogItems.has(key))
      .map(key => {
        const item = catalogItems.get(key), mesh = catalogMeshes.get(item?.kit?.file)
          ?? localMeshes.get(item?.kit?.file);
        // Mechanical host relocation: the original loader supports a content-
        // addressed local GLB. Keep the recorded metadata and geometry intact.
        return [key, mesh ? {...item, kit: {...item.kit, loc: mesh.sha256.slice(0, 32)}} : item];
      })),
      unavailable: body.keys.filter(key => catalogUnavailable.has(key) || unknown.includes(key))};
  }
  throw fail(503, '此接口依赖原版服务端源码或在线服务，目前尚未恢复。', {code: 'ORIGINAL_BACKEND_UNAVAILABLE'});
}
const types = {'.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.json': 'application/json', '.gz': 'application/gzip', '.glb': 'model/gltf-binary',
  '.woff2': 'font/woff2', '.png': 'image/png', '.webp': 'image/webp', '.svg': 'image/svg+xml',
  '.wasm': 'application/wasm', '.mp3': 'audio/mpeg', '.mp4': 'video/mp4'};
const threads=await createThreadStore(dataRoot,withSharedState);
const localAgent=await createLocalAgent({dataRoot,model,
  assets:query=>search.search({q:query,opts:{limit:12}}),
  assistantBusy:project=>assistant.busy(project),
  projects:()=>withSharedState(()=>state.scenes.filter(s=>!s.is_template).map(summary)),
  create:name=>withSharedState(async()=>(await apiScenePost({action:'create',name,starter:'blank'})).data),
  read:id=>withSharedState(()=>apiSceneGet(new URL('/api/scenes?id='+encodeURIComponent(id),'http://localhost')).data),
});
const projectPreviews=await createProjectPreviewStore(dataRoot,{
  encoder:process.env.CLIPSLOTS_PREVIEW_ENCODER,
  readProject:id=>withSharedState(()=>state.scenes.find(row=>row.id===id)),
});
const server = http.createServer(async (req, res) => {
  try {
    if (req.headers.host !== new URL(origin).host ||
        (req.headers.origin && req.headers.origin !== origin)) throw fail(403, 'Origin rejected.');
    const url = new URL(req.url, origin);
    if(url.pathname.startsWith('/_host/project-preview/')){
      await projectPreviews.handle(req,res,url);return;
    }
    if(url.pathname.startsWith('/api/local-agent/')) {
      if(req.method!=='POST')throw fail(405,'Method rejected.');
      const body=await bodyOf(req);
      if(JSON.stringify(body).length>1_500_000)throw fail(413,'Agent request too large.');
      const value=await localAgent.handle(url.pathname.slice('/api/local-agent/'.length),body,req);
      res.writeHead(200,{'Content-Type':'application/json','Cache-Control':'no-store'});
      res.end(JSON.stringify(value));return;
    }
    if (url.pathname === cube.path) {
      res.writeHead(200, {'Content-Type':'model/gltf-binary','Content-Length':cube.bytes.length});
      res.end(req.method === 'HEAD' ? undefined : cube.bytes);return;
    }
    if (url.pathname.startsWith('/api/agent/') && url.pathname !== '/api/agent/filmset') {
      const body = req.method === 'GET' ? Object.fromEntries(url.searchParams) : await bodyOf(req);
      const route=url.pathname.slice('/api/agent'.length);
      if(route==='/task/start'&&localAgent.busy(String(body.project??'local')))
        throw fail(409,'外部 Agent 正在操作此世界，请等待完成。');
      let value;
      if(route==='/thread')value=await threads(body.project,req.method==='GET'?undefined:body);
      else if(route==='/jobs/health')value={threeD:false,reason:'本机尚未接入云端 3D 生成服务。'};
      else if(route==='/jobs/catalog')value={enabled:false,items:[]};
      else if(route==='/agent')throw fail(426,'助手连接需要 WebSocket。');
      else value = await assistant.handle(route, body, req, res);
      if (value !== null) {
        res.writeHead(200, {'Content-Type':'application/json','Cache-Control':'no-store'});
        res.end(JSON.stringify(value));
      }
      return;
    }
    if(url.pathname==='/v/8cf146fc4a/app/procgen/agent/assets/version.json'){
      res.writeHead(200,{'Content-Type':'application/json','Cache-Control':'no-store'});
      res.end(JSON.stringify(search.version));return;
    }
    if (regressionTrace && url.pathname === '/_host/regression-event' && req.method === 'POST') {
      console.error(JSON.stringify({nativePageTrace: await bodyOf(req)}));
      res.writeHead(204);
      res.end();
      return;
    }
    if (url.pathname === '/_host/bridge.js') {
      res.writeHead(200, {'Content-Type': 'text/javascript'});res.end(hostBridge);return;
    }
    if (url.pathname.startsWith('/_host/navigation/') || url.pathname.startsWith('/_host/adaptation/')) {
      const prefix=url.pathname.startsWith('/_host/adaptation/')?'adaptation':'navigation';
      const navigationRoot = path.join(here, 'desktop-'+prefix);
      const file = path.resolve(navigationRoot, decodeURIComponent(url.pathname.slice(('/_host/'+prefix+'/').length)));
      if (!file.startsWith(navigationRoot + path.sep)) throw fail(403, 'Path rejected.');
      const content = await fs.readFile(file);
      res.writeHead(200, {'Content-Type': types[path.extname(file)] ?? 'application/octet-stream',
        'X-Content-Type-Options': 'nosniff', 'Content-Length': content.length});
      res.end(req.method === 'HEAD' ? undefined : content);return;
    }
    if (url.pathname === '/api/agent/filmset') {
      if (req.method !== 'POST') throw fail(405, 'Method rejected.');
      const body = await bodyOf(req);
      if (!body || typeof body !== 'object' || Array.isArray(body)
          || Object.keys(body).length !== 1 || typeof body.id !== 'string') {
        throw fail(400, 'Invalid original film preset request.');
      }
      const record = filmResponses.get(body.id);
      if (!record) throw fail(503, '此固定片场尚未从原版恢复。',
        {code: 'ORIGINAL_BACKEND_UNAVAILABLE'});
      const content = await fs.readFile(path.join(root, record.relative));
      res.writeHead(200, {'Content-Type': record.contentType, 'Cache-Control': 'no-store',
        'X-Content-Type-Options': 'nosniff', 'Content-Length': content.length});
      res.end(content);return;
    }
    const metadata = queryAssets.find(r => r.path === url.pathname
      && Object.entries(r.requestQuery).every(([key, value]) => url.searchParams.get(key) === String(value)))
      ?? assets.get(url.pathname);
    if (url.pathname.startsWith('/api/') && (!metadata || url.pathname === '/api/templates')) {
      const value = await api(url, req);
      const headers = {'Content-Type': 'application/json', 'Cache-Control': 'no-store'};
      if (url.pathname === '/api/scenes' && req.method === 'POST'
          && /^[A-Za-z0-9_-]+$/.test(value?.data?.id ?? '')
          && Number.isSafeInteger(value?.data?.revision)) {
        headers['X-ClipSlots-Scene-ID'] = value.data.id;
        headers['X-ClipSlots-Scene-Revision'] = String(value.data.revision);
      }
      res.writeHead(200, headers);
      res.end(JSON.stringify(value));return;
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') throw fail(405, 'Method rejected.');
    const isPage = url.pathname === '/' || /^\/p\/[A-Za-z0-9_-]+\/?$/.test(url.pathname);
    const relative = isPage ? 'index.html' : metadata?.relative ?? decodeURIComponent(url.pathname).slice(1);
    const file = path.resolve(root, relative);
    if (!file.startsWith(root + path.sep)) throw fail(403, 'Path rejected.');
    let content = adaptedThumbnailIndices.get(relative)
      ?? (relative==='app/engine-baked/939a249ed17e6a5c.gz'?bakedSearchIndex:null)
      ?? (metadata?.path.endsWith('/media/preview') ? await readHD(metadata.path) : null)
      ?? await readResource(relative);
    content = adaptClientResource(relative, content);
    const type = metadata?.contentType ?? types[path.extname(file)] ?? 'application/octet-stream';
    if (type.startsWith('text/html')) {
      content = Buffer.from(content.toString().replace('<head>', '<head><script src="/_host/bridge.js"></script>'));
    }
    const headers = {'Content-Type': type, 'Cache-Control': 'no-cache',
      'X-Content-Type-Options': 'nosniff', 'Accept-Ranges': 'bytes'};
    if (req.headers.range) {
      const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range);
      if (!range || !content.length || (!range[1] && !range[2])) throw fail(416, 'Invalid byte range.');
      const start = range[1] ? Number(range[1]) : Math.max(0, content.length - Number(range[2]));
      const end = range[1] && range[2] ? Math.min(Number(range[2]), content.length - 1) : content.length - 1;
      if (start > end || start >= content.length) throw fail(416, 'Byte range exceeds resource.');
      headers['Content-Range'] = `bytes ${start}-${end}/${content.length}`;
      content = content.subarray(start, end + 1);
      res.writeHead(206, {...headers, 'Content-Length': content.length});
    } else res.writeHead(200, {...headers, 'Content-Length': content.length});
    res.end(req.method === 'HEAD' ? undefined : content);
  } catch (error) {
    const status = error.status ?? (error.code === 'ENOENT' ? 404 : 500);
    const failedURL = new URL(req.url, origin);
    const terrainQuery = failedURL.pathname === '/api/engine/western/terrain'
      ? Object.fromEntries([...failedURL.searchParams].filter(([key]) => ['seed', 'size', 'grid', 'part', 'v'].includes(key))) : undefined;
    console.error(JSON.stringify({method: req.method, path: failedURL.pathname, terrainQuery, status, reason: error.message}));
    res.writeHead(status, {'Content-Type': 'application/json', 'Cache-Control': 'no-store'});
    res.end(JSON.stringify({error: error.message, code: error.code, conflict: error.conflict}));
  }
});
const assistantSocket=attachAssistantSocket(server,()=>origin,assistant);
server.listen(Number(argument('--port', '0')), '127.0.0.1', async () => {
  origin = 'http://127.0.0.1:' + server.address().port;
  await localAgent.start(origin);
  console.log(JSON.stringify({url: origin + '/?embed=tapnow&home=horizon&lang=zh&embed_contract=1.1&sw=off&theme=' + theme}));
});
process.on('SIGTERM', () => { assistantSocket.close(); assistant.close();
  Promise.allSettled([localAgent.close(),projectPreviews.close()])
    .finally(()=>server.close(() => process.exit(0))); });
