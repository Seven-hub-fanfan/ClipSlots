const route='/_host/project-preview/';
const pause=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const draftProfile={w:384,h:256,cols:8,rows:6,n:48};
const draftUrl=job=>route+'draft?job='+job;
let active,templates,handoff=Promise.resolve();
const coolDown=new Map();

function wait(ms,signal) {
  signal.throwIfAborted();
  return new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>{signal.removeEventListener('abort',stop);resolve();},ms);
    const stop=()=>{clearTimeout(timer);reject(signal.reason);};
    signal.addEventListener('abort',stop,{once:true});
  });
}
async function request(path,signal,options) {
  const response=await fetch(path,{...options,signal});
  const result=await response.json();
  if(!response.ok)throw Object.assign(new Error(result.error??'Preview unavailable'),{status:response.status});
  return result;
}
const info=(id,signal,summary=false)=>request(route+'info?id='+encodeURIComponent(id)+(summary?'&summary=1':''),signal);
const post=(path,token,body,signal)=>request(route+path+'?token='+token,signal,{method:'POST',body});
const starterIndex=()=>templates??=request('/api/templates').then(rows=>
  new Map((Array.isArray(rows)?rows:rows.data??[]).map(row=>[row.id,row]))
).catch(error=>{templates=undefined;throw error;});
const png=canvas=>new Promise(resolve=>canvas.toBlob(resolve,'image/png'));
const asDataURL=blob=>new Promise((resolve,reject)=>{
  const reader=new FileReader();
  reader.onload=()=>resolve(reader.result);
  reader.onerror=()=>reject(reader.error);
  reader.readAsDataURL(blob);
});

export const cancelProjectPreview=()=>active?.abort();

async function renderSelected(id,posterOnly,signal,onDraft){
  const bridge=window.webkit?.messageHandlers?.cinemapPreview;
  const job=crypto.randomUUID();
  const draft=!!onDraft&&!posterOnly;
  const reader=new AbortController();
  const stop=()=>{
    reader.abort();
    bridge?.postMessage({action:'cancel',job}).catch(()=>{});
  };
  if(draft)fetch(draftUrl(job),{signal:reader.signal}).then(async response=>{
    if(response.status!==200)return;
    const image=await response.blob();
    if(!reader.signal.aborted&&!signal.aborted){
      await onDraft({key:'project-draft:'+job,meta:{...draftProfile,draft:true}},image);
    }
  }).catch(()=>{});
  signal.addEventListener('abort',stop,{once:true});
  try{
    if(!bridge)return await renderProjectPreview(id,{signal,posterOnly,draft:draft?job:null});
    return await bridge.postMessage({action:'render',job,id,posterOnly,draft});
  }finally{
    reader.abort();
    signal.removeEventListener('abort',stop);
  }
}

// Only the visible selection can generate a preview. Cache hits skip the
// workshop; cold selections share one teardown barrier, never a work queue
// of other projects. An aborted selection must not launch after the barrier.
export async function projectTurntable(project,{signal,onCover,onDraft,posterOnly=false}={}) {
  const cached=await info(project.id,signal,true);
  signal.throwIfAborted();
  if(cached.preview)return cached.preview;
  if((coolDown.get(cached.key)??0)>performance.now())return null;
  await wait(180,signal);
  cancelProjectPreview();
  const owner=new AbortController(),life=owner.signal;
  const stop=()=>owner.abort(signal.reason);
  signal.addEventListener('abort',stop,{once:true});
  active=owner;
  const task=handoff.then(async()=>{
    life.throwIfAborted();
    return renderSelected(project.id,posterOnly,life,onDraft);
  });
  handoff=task.catch(()=>{});
  try{
    const result=await task;
    life.throwIfAborted();
    if(result.cover)onCover?.(result.cover);
    return result.preview;
  }catch(error){
    if(life.aborted)throw life.reason;
    if(error.status!==409){
      if(coolDown.size>=32)coolDown.delete(coolDown.keys().next().value);
      coolDown.set(cached.key,performance.now()+60000);
    }
    throw error;
  }finally{
    signal.removeEventListener('abort',stop);
    if(active===owner)active=null;
  }
}

export async function renderProjectPreview(id,{signal,posterOnly=false,draft=null}) {
  const owner=new AbortController(),life=owner.signal;
  const stop=()=>owner.abort();
  signal.throwIfAborted();
  signal.addEventListener('abort',stop,{once:true});
  let frame,token,committed=false;
  try{
    const source=await info(id,life);
    if(source.preview)return {preview:source.preview};
    const starters=await starterIndex();
    life.throwIfAborted();
    frame=document.createElement('iframe');
    frame.setAttribute('aria-hidden','true');
    frame.tabIndex=-1;
    frame.style.cssText='position:fixed;left:0;top:0;width:768px;height:512px;opacity:0;pointer-events:none;z-index:-1;border:0';
    frame.src='/v/8cf146fc4a/app/procgen/editor.html?workspace=paint-build&lang='
      +encodeURIComponent(document.documentElement.lang||'zh')
      +'&empty=1&project=preview-'+crypto.randomUUID()+'&clipflow-preview=1';
    document.body.append(frame);
    let bridge;
    // Let original module initialization settle before detaching its iframe
    // (interrupting this boundary previously wedged WebKit).
    for(let i=0;i<300;i++){
      bridge=frame.contentWindow?.__cloudBridge;
      if(bridge?.capturePreview)break;
      await pause(50);
    }
    life.throwIfAborted();
    if(!bridge?.capturePreview){
      const child=frame.contentWindow,doc=frame.contentDocument;
      throw Error('Project preview renderer did not start ('+(child?.location.pathname??'no frame')+
        '; '+(doc?.readyState??'no document')+'; '+(doc?.getElementById('status')?.textContent?.slice(0,180)??'no editor status')+')');
    }
    const snapshot=source.scene.data??{};
    await bridge.init(snapshot,starters.get(source.scene.starter)??{id:'blank'},{newProject:snapshot.pending===true});
    life.throwIfAborted();
    await bridge.whenReady({maxMs:12000,need:{frames:false,crowd:false},signal:life});
    life.throwIfAborted();
    frame.contentWindow?.__workshop?.renderer?.domElement?.addEventListener('webglcontextlost',stop,{once:true,signal:life});
    const savedClock=snapshot.clock;
    // The saved workshop clock records the visible instant. `hour` is the
    // last requested setting and can lead or lag it during a transition.
    const hour=Number.isFinite(savedClock)&&savedClock>=0?savedClock/3600%24:
      Number.isFinite(snapshot.hour)?snapshot.hour:null;
    if(posterOnly){
      let cover;
      await bridge.capturePreview({hour,n:source.profile.frames,frames:[0],w:source.profile.width,
        h:source.profile.height,signal:life,onFrame:async(_index,_pixels,canvas)=>{
          cover=await png(canvas);
        }});
      life.throwIfAborted();
      return {preview:null,cover:cover?await asDataURL(cover):null};
    }
    if(draft){
      try{
        const {w,h,cols,rows,n}=draftProfile,total=source.profile.frames;
        const frames=Array.from({length:n},(_,i)=>Math.floor(i*total/n));
        const result=await bridge.capturePreview({hour,n:total,frames,w,h,cols,rows,signal:life});
        const blob=result.width===w&&result.height===h&&await png(result.canvas);
        if(blob){
          await fetch(draftUrl(draft),{method:'POST',body:blob,signal:life});
          // Release atlas backing storage before processing the 720 full frames.
          result.canvas.width=result.canvas.height=1;
        }
      }catch(error){life.throwIfAborted();}
    }
    // Let begin complete so that cancellation can always dispose of the
    // token, even if the selection changes during this request.
    const begun=await request(route+'begin',undefined,{method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({id,key:source.key})});
    token=begun.token;
    life.throwIfAborted();
    if(begun.preview)return {preview:begun.preview};
    const profile=begun.profile;
    await bridge.capturePreview({hour,n:profile.frames,w:profile.width,h:profile.height,signal:life,
      onFrame:async(index,pixels,canvas)=>{
        life.throwIfAborted();
        if(index===0){
          const cover=await png(canvas);
          life.throwIfAborted();
          if(!cover)throw Error('Project preview poster unavailable');
          await post('poster',token,cover,life);
        }
        await request(route+'frame?token='+token+'&index='+index,life,{method:'POST',body:pixels});
      }});
    const result=await post('commit',token,undefined,life);
    committed=true;
    return {preview:result.preview};
  }finally{
    owner.abort();
    signal.removeEventListener('abort',stop);
    frame?.contentWindow?.__workshop?.renderer?.setAnimationLoop(null);
    frame?.remove();
    if(token&&!committed)await post('cancel',token).catch(()=>{});
  }
}
