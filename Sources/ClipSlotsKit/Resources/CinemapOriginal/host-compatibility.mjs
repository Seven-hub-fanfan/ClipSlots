/* Compatibility for the pinned original client; stored client bytes stay intact. */
import {addPreviewCapture} from './preview-capture-adapter.mjs';
const cloudPath = 'v/8cf146fc4a/app/home/cloud-e3gyjkp0.js';
const horizonPath = 'v/8cf146fc4a/app/home/c-mtmbtzlm.js';
const tutorialHomePath = 'v/8cf146fc4a/app/home/c-drch0b5l.js';
const shotRuntimePath = 'v/8cf146fc4a/app/procgen/_b/c-biba51ul.js';
const voiceBarPath = 'v/8cf146fc4a/app/procgen/_b/c-dm6wwegu.js';
const workshopPath = 'v/8cf146fc4a/app/procgen/_b/editor-inline-0-m2s45r6y.js';
const spriteInterpolation = 'j===m?D0(m,1,0):L0<=0?D0(m,1,F*I0):L0>=1?D0(j,1,-(1-F)*I0):(x[e(121)]=e(126),D0(m,1-L0,F*I0),D0(j,L0,-(1-F)*I0),x[e(121)]=e(122))';
const projectCover = 'Et(U,{maxSize:768,signal:$.signal}).then(l0=>{Q()&&(Bt(),E[e(137)].add("swap"),requestAnimationFrame(()=>{Q()&&(_[e(137)].remove("plate"),_.src=V0(l0)?G0():l0,requestAnimationFrame(()=>{Q()&&E[e(137)].remove("swap")}))}))}),Hx();return}';
const turntableInit = 'const E0=Pn(E),ra=';
// A stale thumbnail is the last good cover for this same project. Its scene
// has newer edits, but replacing the cover with an empty plate hides the project.
// Only templates animate; the editor replaces saved covers on its next capture.
const staticProjectCover = `Bt();
    clipFlowCoverSelection=Q;
    E.classList.add("clipflow-project");
    E.classList.remove("swap");
    _.classList.add("plate");
    _.src=G0();
    if(U&&!V0(U))Et(U,{maxSize:768,signal:$.signal}).then(async l0=>{
      if(!Q()||!l0||V0(l0))return;
      const cover=new Image();
      cover.fetchPriority="high";
      cover.src=l0;
      await cover.decode();
      if(!Q())return;
      _.classList.remove("plate");
      _.src=l0;
    }).catch(()=>{});
    Hx();return}`;
const coverAssignment = 'r[e(269)]=!!C,r.hold=';
const preserveCover = 'r[e(269)]||=!!C,r.hold=';
const replaceStudio = 'function Me(W){const Y=new URL(W,location.href).href,pe=x("studio"),je=pe[e(1294)](!1);je.name=e(1295)+crypto[e(357)](),je.src=Y,pe[e(1296)](je)}';
const navigateStudio = 'function Me(W){const Y=new URL(W,location.href).href,pe=x("studio"),je=pe[e(1294)](!1);je.name=e(1295)+crypto[e(357)](),je.src=Y,window.ClipSlotsCinemapHost.replaceStudio(pe,je)}';
const projectExports = 'newProject:fi,projects:()=>lt';
const homePageExports = 'newProject:fi,closeHomePages:()=>o0?.closePages?.(),saveNow:()=>kx({force:true,why:"external-agent"}),projects:()=>lt';
const interiorPath = 'v/8cf146fc4a/app/procgen/_b/c-bwy1m8no.js';
const inspectorPath = 'v/8cf146fc4a/app/procgen/_b/c-k20325s1.js';
const interiorRepairs = [
  ['h=Ce(x);if(h&&!pe(h.id)&&(h=null),!h&&o)',
   'h=Ce(x);const stale=h?.id?.startsWith("bld-")&&h.kind==="building"&&!h.entry&&!h.outsideDoor&&!h._local?h:null;const oldRooms=stale?s.objects.filter(v=>v.kind?.id==="in_room"&&!v.dying&&(stale.objects?.includes(v.uid)||stale.spaces?.some(q=>q.poly&&e0(q.poly,v.g.position.x,v.g.position.z)))):[];if(stale)h=null;if(h&&!pe(h.id)&&(h=null),!h&&o&&!stale)'],
  ['h[e(306)]={uid:x.uid,kind:x.kind?.id??null}',
   'if(stale&&h?.entry&&h?.outsideDoor){for(const room of oldRooms)s.eraseObj(room,!1);T0.list=T0.list.filter(v=>v.id!==stale.id)}h[e(306)]={uid:x.uid,kind:x.kind?.id??null}'],
];

export function adaptClientResource(relative, content) {
  if(relative==='v/8cf146fc4a/app/bridge/editor-bridge-gk8o3yk8.js')
    return Buffer.from(addPreviewCapture(content.toString('utf8')));
  if (relative === tutorialHomePath) {
    const source = content.toString('utf8');
    const original = 'Qe(Xe(n)??(pe===void 0?Hx():pe)??e(653))';
    if (source.split(original).length !== 2) throw Error('Original tutorial selector contract changed.');
    // The loopback host has no rollout assignment. Use the existing town lesson
    // for its default while keeping explicit versions and persisted assignments.
    return Buffer.from(source.replace(original, 'Qe(Xe(n)??(pe===void 0?Hx():pe)??"town")'));
  }
  if (relative === shotRuntimePath) {
    const source = content.toString('utf8');
    const original = 'list:()=>n.shots.map(qe)';
    if (source.split(original).length !== 2) throw Error('Original shot list contract changed.');
    // The native panel hydrates pending shots on enter. Agent reads should
    // use the same loader without taking over the user's camera or opening UI.
    return Buffer.from(source.replace(original, 'list:()=>(P0(),n.shots.map(qe))'));
  }
  if (relative === voiceBarPath) {
    const source = content.toString('utf8');
    const original = 'function ta(){if(Pe.text&&!c.always)';
    if (source.split(original).length !== 2) throw Error('Original voice hint contract changed.');
    return Buffer.from(source.replace(original,
      'function ta(){if(window.ClipFlowNativeSpeech&&!Pe.text)return window.ClipFlowNativeSpeech.hint();if(Pe.text&&!c.always)'));
  }
  if(relative===workshopPath){
    const source=content.toString('utf8'),clock='{let e=-1,t=ox.hour,a=!1;setInterval(';
    if(source.split(clock).length!==2)throw Error('Preview lighting clock contract changed.');
    // Do not let the live-world clock relight the scene partway through the movie.
    return Buffer.from(source.replace(clock,'if(!new URLSearchParams(location.search).has("clipflow-preview"))'+clock));
  }
  if (relative === horizonPath) {
    let source=content.toString('utf8');
    const replacements = [
      // Safari may finish metadata preload without producing loadeddata. The
      // upstream renderer only calls play after that event: explicitly request
      // decoding for the selected template.
      ['c.src=x.meta.video.url,x.v.el=c',
       'c.width=x.meta.video.w,c.height=x.meta.video.h*2,c.preload="auto",c.src=x.meta.video.url,x.v.el=c,c.load()'],
      // Avoid an automatic seek before the first GOP is decoded. The angle
      // can drift while the new movie is still opening, even without a drag.
      ['F.v.shown=!1}if(!J(F))', 'F.v.shown=!1;F.v.opening=true}if(!J(F))'],
      ['const M=(i.angle%1+1)%1;x!==i.cur||M*c[e(106)]',
       `const first=x.v.opening&&!i.drag&&!i.vel;
        x.v.opening=false;
        if(first&&x===i.cur)i.angle=0;
        const M=(i.angle%1+1)%1;x!==i.cur||M*c[e(106)]`],
      ['M.paused&&!M[e(109)]&&(u0(v,i.angle),M.play().catch(()=>{}))',
       'M.paused&&!M[e(109)]&&M.play().catch(()=>{})'],
      // Keep the same dissolve, using the outgoing composited pixels. The
      // old decoder is retired before the new template starts decoding.
      ['const o0=i.cur;i.prev=y?y[e(118)]?p0(y):null:o0,i.cur=F',
       `const o0=i.cur;
        let outgoing=o0;
        if(!y&&o0?.v?.el){
          const still=document.createElement("canvas");
          still.width=w;still.height=l;
          still.getContext("2d").drawImage(a,0,0);
          outgoing={still:true,im:still,box:[0,0,w,l]};
          V(o0);
        }
        i.prev=y?y[e(118)]?p0(y):null:outgoing,i.cur=F`],
      // The fallback is also used for the outgoing blank plate. Paint a real
      // captured angle there, without shearing or blending two buildings.
      [spriteInterpolation, 'D0(F<=.5?m:j,1,0)'],
      ['b0(i.cur),(i.drag', '(i.drag'],
      ['const O=H.keys().next().value;if(O===i.cur?.key||O===i.prev?.key)break;',
       'const O=[...H.keys()].find(key=>key!==i.cur?.key&&key!==i.prev?.key);if(O===undefined)break;'],
      ['Y(F),S()}finally{j===_', 'Y(F,!0),S()}finally{j===_'],
      ['c?.video?.url&&!Mt()&&On()', 'c?.video?.url&&(!Mt()||!y.length)&&On()'],
      ['if(J(x)){if(c)return K(x);', 'if(J(x)){if(Mt())return;if(c)return K(x);'],
      ['spin(x){i.auto=i[e(127)]=x?1:0,S()}',
       'spin(x){i.auto=i[e(127)]=x?1:0;x||(i.spinK=0,i.cur?.v?.el?.pause());S()}'],
      // Detached media in WKWebView can advance currentTime for a whole loop
      // without another video-frame callback. Pull the decoded frame on the
      // original animation clock as well; don't seek or recreate the player.
      ['M?v.v.fresh||Number.isNaN(i.drawn):',
       'M?v.v.fresh||Number.isNaN(i.drawn)||Math.abs(i.angle-i.drawn)*M.duration>=1/(v.meta.video.fps||30):'],
      // Repeated fractional-rate changes flush WebKit's decoder during the
      // first second. Keep movie time at the authored rate.
      ['const O=Math.max(.0625,Math.min(1,i.spinK));', 'const O=1;'],
      ['r=z&&z.id+":"+(t||"");', 'r=z&&z.id+":"+(t||"")+":"+(z.p?.revision??z.p?.updated_at??"");'],
      ['if(B0=r,Kt?.abort(),Kt=null,j0(),', 'if(B0=r,Kt?.abort(),clipFlowCoverSelection&&Bt(),clipFlowCoverSelection=null,clipFlowPaused=false,E.classList.remove("clipflow-project"),E.classList.remove("swap"),clipFlowResetCover(_),Kt=null,j0(),'],
      ['jx=t=>{E[e(137)].add("swap"),requestAnimationFrame(()=>{_[e(137)].toggle("plate",!t),_.src=t||G0(),requestAnimationFrame(()=>E[e(137)].remove("swap"))})}',
       'jx=t=>{const selection=B0;E[e(137)].add("swap"),requestAnimationFrame(()=>{if(B0!==selection)return;_[e(137)].toggle("plate",!t),_.src=t||G0(),requestAnimationFrame(()=>{if(B0===selection)E[e(137)].remove("swap")})})}'],
      ['}).catch(()=>{Bt(),_.src=d||G0()}),Hx()', '}).catch(()=>{if(B0===r){Bt();_.src=d||G0()}}),Hx()'],
      [turntableInit, `const E0=Pn(E);
      let clipFlowPaused=false,clipFlowActive=true,clipFlowCoverSelection=null;
      _.fetchPriority="high";
      const clipFlowStyle=G("style");
      clipFlowStyle.textContent=".hz-mon.clipflow-project .hz-island:not([data-clipflow-cover-fit]){scale:.86;transform-origin:50% 52%}";
      document.head.append(clipFlowStyle);
      const clipFlowFitCover=()=>{
        if(clipFlowCoverSelection?.())clipFlowPlaceCover(E,_);
      };
      _.addEventListener("load",clipFlowFitCover);
      new ResizeObserver(clipFlowFitCover).observe(E);
      const clipFlowMotion=matchMedia("(prefers-reduced-motion: reduce)");
      const clipFlowPause=G("button",{type:"button",class:"hz-mon-go",
        "data-testid":"clipflow-turntable-pause"});
      Object.assign(clipFlowPause.style,{left:"auto",right:"14px",padding:"0",width:"32px",
        height:"32px",justifyContent:"center",background:"var(--cm-pop-bg)",color:"var(--cm-ink)",display:"none"});
      const clipFlowSpin=want=>{
        E0.spin(want&&clipFlowCanSpin()&&clipFlowActive&&!clipFlowPaused&&!clipFlowMotion.matches);
        const label=clipFlowPaused?I("Play rotation","播放旋转"):I("Pause rotation","暂停旋转");
        clipFlowPause.textContent=clipFlowPaused?"▶":"Ⅱ";
        clipFlowPause.setAttribute("aria-label",label);
        clipFlowPause.title=label;
        clipFlowPause.style.display=E.classList.contains("turning")&&!clipFlowMotion.matches?"":"none";
      };
      const clipFlowCanSpin=()=>E.classList.contains("turning")&&!document.hidden&&!clipFlowHome?.hidden
        &&!document.documentElement.classList.contains("hz-all-open")
        &&!document.documentElement.classList.contains("hz-assets-open");
      clipFlowPause.addEventListener("click",event=>{
        event.stopPropagation();clipFlowPaused=!clipFlowPaused;clipFlowSyncSpin();
      });
      E.append(clipFlowPause);
      window.addEventListener("clipslots:active",event=>{
        clipFlowActive=event.detail;clipFlowSyncSpin();
      });
      const clipFlowHome=document.getElementById("home");
      const clipFlowSyncSpin=()=>clipFlowSpin(!J0());
      document.addEventListener("visibilitychange",clipFlowSyncSpin);
      if(clipFlowHome)new MutationObserver(clipFlowSyncSpin).observe(clipFlowHome,{attributes:true,attributeFilter:["hidden"]});
      new MutationObserver(clipFlowSyncSpin).observe(document.documentElement,{attributes:true,attributeFilter:["class"]});
      clipFlowMotion.addEventListener("change",clipFlowSyncSpin);
      const ra=`],
      [projectCover, staticProjectCover],
      ['E0.clear(),Y0.clear()},jx=', 'E0.clear(),Y0.clear(),clipFlowSpin(false)},jx='],
    ];
    for(const [before,after] of replacements) {
      if(source.split(before).length!==2)throw new Error('The original Horizon cover and template contract changed: '+before.slice(0,70));
      source=source.replace(before,after);
    }
    return Buffer.from('import{placeProjectCover as clipFlowPlaceCover,resetProjectCover as clipFlowResetCover}from"/_host/adaptation/project-preview-layout.mjs";'
      +source.replaceAll('E0.spin(!J0())','clipFlowSpin(!J0())'));
  }
  if (relative === inspectorPath) {
    let source=content.toString('utf8');
    const begin=source.indexOf('function zx(e,t,a){'),end=source.indexOf('function Ao(e,t,a){',begin);
    if(begin<0||end<begin||source.indexOf('function zx(e,t,a){',begin+1)>=0)
      throw new Error('The original inspector thumbnail contract changed.');
    source=source.slice(0,begin)
      +'function zx(e,t,a){return clipflowPreview(e,t,a,_0(e))}'
      +'function Fo(e,t){let m=_0(e.id);const n=clipflowPreview(e.id,t>=0?m?.p?.[t]:null,44,m,e);n.classList.add("iv-head-img");return n}'
      +source.slice(end);
    return Buffer.from('import{inspectorPreview as clipflowPreview}from"/_host/adaptation/previews.mjs";'+source);
  }
  if (relative === interiorPath) {
    let source=content.toString('utf8');
    for(const [before,after] of interiorRepairs) {
      if(source.split(before).length!==2)throw new Error('The original building-entry compatibility contract changed.');
      source=source.replace(before,after);
    }
    return Buffer.from(source);
  }
  if (relative !== cloudPath) return content;
  const source = content.toString('utf8');
  if (source.split(coverAssignment).length !== 2) {
    throw new Error('The original entry-cover compatibility contract changed.');
  }
  // begin() calls J() immediately when document.hidden, marking the cover ready.
  // Its later still-image assignment overwrites that flag with false. WebKit
  // suspends the animation while occluded, so ready() then waits indefinitely.
  // Preserve a completed cover, including the original visibility callback.
  if (source.split(replaceStudio).length !== 2) {
    throw new Error('The original studio navigation compatibility contract changed.');
  }
  if (source.split(projectExports).length !== 2) {
    throw new Error('The original home-page navigation compatibility contract changed.');
  }
  // Keep the original fresh-frame contract, with a bounded WebKit teardown
  // grace period for late imports in the outgoing editor.
  return Buffer.from(source.replace(coverAssignment, preserveCover)
    .replace(replaceStudio, navigateStudio)
    .replace(projectExports, homePageExports));
}
