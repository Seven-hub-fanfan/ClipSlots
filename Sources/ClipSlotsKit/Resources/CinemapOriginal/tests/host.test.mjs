import assert from "node:assert/strict";
import {promises as fs} from "node:fs";
import path from "node:path";
import os from "node:os";
import {fileURLToPath} from "node:url";
import {createHash,randomUUID} from "node:crypto";
import {spawn} from "node:child_process";
import {once} from "node:events";
import {gunzipSync} from "node:zlib";
import {adaptClientResource} from "../host-compatibility.mjs";
const root=path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const sandbox=await fs.mkdtemp(path.join(process.env.CLIPSLOTS_TEST_DIR??os.tmpdir(),"cinemap-host-"));
const workspaces=path.join(sandbox,"workspace-teams.json");
const manifest=JSON.parse(await fs.readFile(path.join(root,"manifest.json")));
const storage=JSON.parse(await fs.readFile(path.join(root,"storage-manifest.json")).catch(()=>'{"stored":{},"previewAliases":{},"hdPreviews":[]}'));
const localModels=JSON.parse(await fs.readFile(path.join(root,"local-models.json")).catch(()=>'[]'));
const effective=record=>manifest.find(r=>r.relative===storage.previewAliases[record.relative])??record;
async function resource(record){
  const selected=effective(record),entry=storage.stored[selected.relative];
  const raw=await fs.readFile(path.join(root,"www",entry?.relative??selected.relative));
  if(entry){
    assert.equal(raw.length,entry.storedBytes);
    assert.equal(hash(raw),entry.storedSHA256);
  }
  return entry?gunzipSync(raw):raw;
}
const hash=data=>createHash("sha256").update(data).digest("hex");
let server;
let peer;
const checks=[];
function check(name,value){assert.ok(value,name);checks.push(name);}
async function start(){
  server=spawn(process.execPath,[path.join(root,"server.mjs"),"--data",sandbox,"--workspaces",workspaces],{stdio:["ignore","pipe","ignore"]});
  return await new Promise((resolve,reject)=>{
    let data="";
    const timeout=setTimeout(()=>reject(new Error("Host startup timed out")),5000);
    server.once("error",reject);
    server.once("exit",code=>reject(new Error("Host exited "+code)));
    server.stdout.on("data",chunk=>{
      data+=chunk;
      if(data.includes("\n")){clearTimeout(timeout);resolve(new URL(JSON.parse(data.split("\n")[0]).url).origin);}
    });
  });
}
async function stop(){
  if(server?.exitCode===null){const closed=once(server,"exit");server.kill("SIGTERM");await closed;}
}
async function startPeer(){
  peer=spawn(process.execPath,[path.join(root,"server.mjs"),"--data",sandbox],{stdio:["ignore","pipe","ignore"]});
  return await new Promise((resolve,reject)=>{
    let data="";
    const timeout=setTimeout(()=>reject(new Error("Second host startup timed out")),5000);
    peer.once("error",reject);
    peer.once("exit",code=>reject(new Error("Second host exited "+code)));
    peer.stdout.on("data",chunk=>{
      data+=chunk;
      if(data.includes("\n")){clearTimeout(timeout);resolve(new URL(JSON.parse(data.split("\n")[0]).url).origin);}
    });
  });
}
try{
  for(const record of manifest){
    const data=await resource(record),selected=effective(record);
    assert.equal(data.length,selected.bytes,record.path);
    assert.equal(hash(data),selected.sha256,record.path);
    if(record.bytes && /^\/kit-files\/[0-9a-f]{32}\.glb$/.test(record.path)){
      assert.equal(record.path,"/kit-files/"+record.sha256.slice(0,32)+".glb",
        "The original model address must match its actual content hash");
    }
    if(!record.bytes) check("Partial cached video is superseded by a complete official response "+record.path,
      record.status===206&&manifest.some(r=>r.bytes&&r.originalRedirectPath===record.path));
  }
  check("Every served original body matches its provenance hash, including declared official compact previews",true);
  for(const model of localModels){
    const body=await resource(model);
    check("Original procedural cover export is a complete local GLB "+model.id,
      body.toString("ascii",0,4)==="glTF"&&body.readUInt32LE(4)===2
        &&body.readUInt32LE(8)===body.length&&hash(body)===model.sha256
        &&model.meshes>1&&model.triangles>1000&&model.originalMissingGLBRecovered===false);
  }
  const navRoot=path.join(root,"desktop-navigation");
  const navProvenance=JSON.parse(await fs.readFile(path.join(navRoot,"provenance.json")));
  for(const record of navProvenance.filter(r=>r.path)){
    const data=await fs.readFile(path.join(navRoot,record.path));
    assert.equal(data.length,record.bytes,record.path);
    assert.equal(hash(data),record.sha256,record.path);
  }
  check("Original desktop JavaScript, CSS and React match their provenance hashes",true);
  const navSource=await fs.readFile(path.join(navRoot,"original/desktop-shell-v2-C5teb5Pv.js"),"utf8");
  const original=navSource.slice(navSource.indexOf("function kt("),navSource.indexOf("function jt("));
  const component=await fs.readFile(path.join(navRoot,"original-component.mjs"),"utf8");
  check("Original React navigation function body is verbatim",component.includes(original));
  const definition=navSource.slice(navSource.indexOf("const ut=80"),navSource.indexOf("function jt("));
  check("Original navigation constants and helper are verbatim",
    definition.startsWith("const ut=80")&&component.includes(definition));
  let origin=await start();
  const request=async(route,body,headers={})=>fetch(origin+route,{method:body===undefined?"GET":"POST",
    headers:{"Content-Type":"application/json",...headers},body:body===undefined?undefined:JSON.stringify(body)});
  for(const name of ["tutorial-dio","tutorial-dio.en","tutorial-dio.ja","tutorial-dio.ko","tutorial-seaside"]){
    const snapshotURL=origin+"/template-worlds/"+name+".json";
    const snapshot=await fetch(snapshotURL).then(r=>r.json());
    const {ground,objects}=snapshot;
    const terrain=await fetch(new URL(ground.url,snapshotURL));
    check("Offline tutorial "+name+" serves its terrain dependency",terrain.ok&&objects.length>0);
    const encoded=Buffer.from(await terrain.arrayBuffer());
    const decoded=gunzipSync(encoded,{maxOutputLength:ground.bytes});
    check("Original "+name+" terrain matches snapshot ground metadata",
      decoded.length===ground.bytes&&decoded.toString("ascii",0,4)==="GRD1"
        &&(!ground.hash||hash(encoded.toString("base64"))===ground.hash));
  }
  for (const name of ["town-tutorial.css", "tutorial-showcase.css"]) {
    const stylesheet = await request("/v/8cf146fc4a/app/procgen/shell/" + name);
    check("Offline editor serves the tutorial stylesheet " + name, stylesheet.ok
      && stylesheet.headers.get("content-type")?.startsWith("text/css")
      && (await stylesheet.text()).trim().length > 0);
  }
  const assetPhrases = await request("/api/engine/assets/split", {query:"塔楼、木船"});
  check("Scene asset search accepts explicit phrase separators locally", assetPhrases.ok &&
    JSON.stringify((await assetPhrases.json()).out) === '["塔楼","木船"]');
  for(const record of manifest.filter(r=>r.bytes&&[
      "/v/8cf146fc4a/app/home/cloud-e3gyjkp0.js",
      "/horizon/horizon.css","/fonts/geist/Geist-Variable.ttf",
      "/app/engine-baked/04baa2a1c3e57157.gz","/app/engine-baked/482efcb1fc3fb332.gz",
      "/api/templates/in_room_cafe/media/preview"].includes(r.path))){
    const response=await request(record.path);
    const adapted=adaptClientResource(record.relative,await resource(record));
    check("HTTP serves verified original body with declared compatibility "+record.path,
      response.status===200&&hash(new Uint8Array(await response.arrayBuffer()))===hash(adapted));
  }
  const video=manifest.find(r=>r.path.endsWith("/turntable-video"));
  const range=await fetch(origin+video.path,{headers:{Range:"bytes=0-63"}});
  check("Original video supports native byte range loading",range.status===206
    &&range.headers.get("Content-Range")===`bytes 0-63/${video.bytes}`&&(await range.arrayBuffer()).byteLength===64);
  for(const model of localModels){
    const response=await request(model.path);
    check("Covered original model is available offline "+model.id,
      response.ok&&hash(new Uint8Array(await response.arrayBuffer()))===model.sha256);
    const metadata=await request("/api/engine/assets/od",{keys:["kit:"+model.id]}).then(r=>r.json());
    check("Original catalog resolves the explicit cover model without changing its identity "+model.id,
      metadata.items["kit:"+model.id]?.kit?.loc===model.sha256.slice(0,32)
        &&metadata.items["kit:"+model.id]?.kit?.file===model.originalKitFile);
  }
  if(storage.hdPreviews.length){
    const preview=manifest.find(r=>r.path===storage.hdPreviews[0].path);
    const small=effective(preview);
    check("Compact preview retains the exact official small video",
      hash(new Uint8Array(await request(preview.path).then(r=>r.arrayBuffer())))===small.sha256);
    const invalid=path.join(sandbox,"previews-hd",storage.hdPreviews[0].relative);
    await fs.mkdir(path.dirname(invalid),{recursive:true});
    await fs.writeFile(invalid,Buffer.alloc(preview.bytes));
    check("A damaged optional HD preview falls back to the intact offline preview",
      hash(new Uint8Array(await request(preview.path).then(r=>r.arrayBuffer())))===small.sha256);
    if(process.env.CLIPSLOTS_CINEMAP_HD_FIXTURE){
      const full=await fs.readFile(process.env.CLIPSLOTS_CINEMAP_HD_FIXTURE);
      assert.equal(hash(full),preview.sha256);
      await fs.writeFile(invalid,full);
      check("An intact optional HD preview serves the exact original high resolution body",
        hash(new Uint8Array(await request(preview.path).then(r=>r.arrayBuffer())))===preview.sha256);
      const range=await fetch(origin+preview.path,{headers:{Range:"bytes=-64"}});
      check("Optional HD preview preserves native suffix byte ranges",
        range.status===206&&range.headers.get("Content-Range")===`bytes ${full.length-64}-${full.length-1}/${full.length}`
          &&Buffer.from(await range.arrayBuffer()).equals(full.subarray(full.length-64)));
    }
    await fs.rm(path.join(sandbox,"previews-hd"),{recursive:true});
  }
  check("Original navigation host is available",(await request("/_host/navigation/index.html")).ok);
  const films=manifest.filter(r=>r.path==="/api/agent/filmset"&&r.requestBody&&r.bytes);
  for(const record of films){
    const response=await request(record.path,record.requestBody);
    check("Fixed film preset serves exact original compilation "+record.requestBody.id,
      response.ok&&hash(new Uint8Array(await response.arrayBuffer()))===record.sha256);
  }
  if(films.length){
    check("An unrecovered film preset cannot receive another preset's geometry",
      (await request("/api/agent/filmset",{id:"clipslots-unknown-preset"})).status===503);
    check("Additional film compilation parameters cannot silently reuse a fixed result",
      (await request("/api/agent/filmset",{...films[0].requestBody,custom:"unknown"})).status===400);
    check("Fixed film compilation preserves the original POST-only contract",
      (await request("/api/agent/filmset")).status===405);
    check("Cross origin film compilation requests remain rejected",
      (await request("/api/agent/filmset",films[0].requestBody,{Origin:"https://example.com"})).status===403);
  }
  for(const record of manifest.filter(r=>r.requestQuery)){
    const response=await request(record.path+"?"+new URLSearchParams(record.requestQuery));
    check("Runtime query selects exact original part "+JSON.stringify(record.requestQuery),
      response.ok&&hash(new Uint8Array(await response.arrayBuffer()))===record.sha256);
  }
  if(manifest.some(r=>r.path==="/api/engine/western/terrain"&&r.requestQuery)){
    check("An uncached terrain seed does not receive a different original world",
      (await request("/api/engine/western/terrain?seed=2&size=4096&grid=1024&part=0")).status===503);
  }
  for(const record of manifest.filter(r=>r.path==="/api/engine/assets/od"&&r.requestBody)){
    const original=JSON.parse(await fs.readFile(path.join(root,"www",record.relative)));
    const keys=record.requestBody.keys.slice(0,3);
    const response=await request(record.path,{keys,partial:1});
    const subset=await response.json();
    check("Original catalog lookup preserves recorded metadata and relocates only verified GLBs "+keys.join(","),
      response.ok&&keys.every(key=>{
        const delivered=structuredClone(subset.items[key]),recorded=original.items[key];
        const mesh=manifest.find(r=>r.originalKitFile===recorded?.kit?.file&&r.bytes)
          ??localModels.find(r=>r.originalKitFile===recorded?.kit?.file);
        if(mesh){
          if(delivered.kit.loc!==mesh.sha256.slice(0,32))return false;
          if(recorded.kit.loc===undefined)delete delivered.kit.loc;
          else delivered.kit.loc=recorded.kit.loc;
        }
        return JSON.stringify(delivered)===JSON.stringify(recorded);
      })&&Object.keys(subset.items).every(key=>keys.includes(key)));
  }
  check("Unknown catalog lookup cannot produce fabricated metadata",
    (await request("/api/engine/assets/od",{keys:["kit:clipslots-uncached-test"],partial:1})).status===503);
  const knownCatalogKey="kit:wb_rail_handcar",unknownCatalogKey="kit:clipslots-uncached-test";
  const mixedCatalog=await request("/api/engine/assets/od",
    {keys:[knownCatalogKey,unknownCatalogKey],partial:1});
  const mixedData=await mixedCatalog.json();
  check("Partial restore lookup keeps verified Western metadata beside an uncached key",
    mixedCatalog.ok&&mixedData.items[knownCatalogKey]?.kit?.file==="kit-v5-western-backlot/wb_rail_handcar/model.glb"
      &&!Object.hasOwn(mixedData.items,unknownCatalogKey)
      &&mixedData.unavailable.length===1&&mixedData.unavailable[0]===unknownCatalogKey);
  check("An uncached key still rejects an all-or-nothing catalog lookup",
    (await request("/api/engine/assets/od",{keys:[knownCatalogKey,unknownCatalogKey]})).status===503);
  const id=randomUUID();
  let response=await request("/api/scenes",{action:"create",id,name:"本机测试",starter:"in_room_cafe"});
  check("Local project accepts original template ID",response.ok&&(await response.json()).data.starter==="in_room_cafe");
  response=await request("/api/scenes",{action:"update",id,revision:1,name:"已保存"});
  check("Local save increments original revision contract",response.ok&&(await response.json()).data.revision===2);
  check("Successful saves acknowledge their exact persisted scene and revision without altering JSON",
    response.headers.get("X-ClipSlots-Scene-ID")===id
      &&response.headers.get("X-ClipSlots-Scene-Revision")==="2");
  response=await request("/api/scenes",{action:"update",id,revision:1,name:"旧写入"});
  check("Stale project write is rejected",response.status===409&&(await response.json()).conflict===true);
  check("Rejected writes cannot acknowledge another writer's revision",
    !response.headers.has("X-ClipSlots-Scene-ID")&&!response.headers.has("X-ClipSlots-Scene-Revision"));
  response=await request("/api/scenes",{action:"duplicate",id});
  const duplicate=await response.json();
  check("Duplicate receives its own project identity",response.ok&&duplicate.data.id!==id);
  const teamID=randomUUID(), teamProjectID=randomUUID();
  await fs.writeFile(workspaces,JSON.stringify({active:teamID,teams:[{id:teamID,name:"本机团队"}]}));
  const teamCreation=await request("/api/scenes",{action:"create",id:teamProjectID,name:"团队项目"});
  const teamProjects=await request("/api/scenes").then(r=>r.json());
  check("Team switch scopes the Cinemap home to projects created in that space",
    teamCreation.ok&&teamProjects.total===1&&teamProjects.data[0]?.id===teamProjectID);
  await fs.writeFile(workspaces,JSON.stringify({active:"personal",teams:[{id:teamID,name:"本机团队"}]}));
  const personalProjects=await request("/api/scenes").then(r=>r.json());
  check("Switching back preserves the personal listing without adding team projects",
    personalProjects.data.some(row=>row.id===id)&&!personalProjects.data.some(row=>row.id===teamProjectID));
  const denied=await request("/api/scenes",{action:"delete",id},{Origin:"https://example.com"});
  check("Cross origin writes are rejected",denied.status===403);
  const unsupported=await request("/api/engine/unavailable");
  check("Missing original backend is explicit",unsupported.status===503
    &&(await unsupported.json()).code==="ORIGINAL_BACKEND_UNAVAILABLE");
  await stop();
  origin=await start();
  response=await request("/api/scenes?id="+encodeURIComponent(id));
  const restored=await response.json();
  check("Original project document survives local host restart",response.ok
    &&restored.data.name==="已保存"&&restored.data.revision===2);
  const peerOrigin=await startPeer();
  const peerRequest=body=>fetch(peerOrigin+"/api/scenes",{method:"POST",
    headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});
  const firstID=randomUUID(),secondID=randomUUID();
  const concurrent=await Promise.all([
    request("/api/scenes",{action:"create",id:firstID,name:"第一个窗口",starter:"blank"}),
    peerRequest({action:"create",id:secondID,name:"第二个窗口",starter:"blank"})]);
  const shared=await request("/api/scenes").then(r=>r.json());
  check("Concurrent independent native hosts preserve both projects",
    concurrent.every(r=>r.ok)&&shared.data.some(r=>r.id===firstID)&&shared.data.some(r=>r.id===secondID));
  const updated=await peerRequest({action:"update",id:firstID,revision:1,name:"另一窗口已保存"});
  const stale=await request("/api/scenes",{action:"update",id:firstID,revision:1,name:"陈旧状态"});
  check("Cross process revision conflicts cannot overwrite a newer save",
    updated.ok&&stale.status===409&&(await stale.json()).conflict===true);
  const sharedDocument=await request("/api/scenes?id="+firstID).then(r=>r.json());
  check("An existing host reads the other window's current saved document",
    sharedDocument.data.name==="另一窗口已保存"&&sharedDocument.data.revision===2);
  const world = {app:"whitebox-workshop",objects:[{id:"tree-1",kind:"tree",pos:[1,0,2]}],custom:"preserve"};
  await request("/api/scenes",{action:"update",id,revision:2,data:world});
  const reset = await request("/api/scenes",{action:"reset",id,revision:3}).then(r=>r.json());
  check("Reset retains the exact edited world as an independent project",
    reset.backup.id!==id && (await request("/api/scenes?id="+reset.backup.id).then(r=>r.json())).data.data.custom==="preserve");
  check("Reset uses the original project starter through the original pending entry contract",
    reset.data.starter==="in_room_cafe" && reset.data.data.pending===true
      && reset.data.data.starter==="in_room_cafe" && reset.data.revision===4);
  check("A stale pre-reset editor cannot overwrite the restored template",
    (await request("/api/scenes",{action:"update",id,revision:3,data:world})).status===409);
  await request("/api/scenes",{action:"delete",id:reset.backup.id,revision:1});
  check("Deleted projects leave the active list and appear in Cinemap Trash",
    (await request("/api/scenes?id="+reset.backup.id)).status===404
      && (await request("/api/scenes?trash=1").then(r=>r.json())).data.some(r=>r.id===reset.backup.id));
  check("A stale save cannot resurrect a deleted world",
    (await request("/api/scenes",{action:"update",id:reset.backup.id,revision:1,data:world})).status===404);
  await request("/api/scenes",{action:"restore",id:reset.backup.id});
  const recovered = await request("/api/scenes?id="+reset.backup.id).then(r=>r.json());
  check("Trash restores the original identity and exact world at a new revision",
    recovered.data.id===reset.backup.id && recovered.data.revision===2
      && JSON.stringify(recovered.data.data)===JSON.stringify(world));
  const report={checks,passed:checks.length,failed:0,originalFiles:manifest.length,
    originalBytes:manifest.reduce((n,r)=>n+r.bytes,0),pixelEquivalenceVerified:false};
  if(process.env.CLIPSLOTS_CINEMAP_HOST_REPORT){
    await fs.writeFile(process.env.CLIPSLOTS_CINEMAP_HOST_REPORT,JSON.stringify(report,null,2)+"\n");
  }
  console.log(JSON.stringify(report,null,2));
}finally{
  if(peer?.exitCode===null){const closed=once(peer,"exit");peer.kill("SIGTERM");await closed;}
  await stop();await fs.rm(sandbox,{recursive:true,force:true});
}
