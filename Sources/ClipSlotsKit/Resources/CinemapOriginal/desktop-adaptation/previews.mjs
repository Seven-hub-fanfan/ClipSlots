// Use the pinned client's own mesh thumbnail renderer when a recorded sprite
// was not bundled. Parameter edits and selection remain in the original UI.
const client='/v/8cf146fc4a/app/procgen/';
let factoryPromise;
const waiting=new Map();
let cleanupFrame=0;
const visible=new IntersectionObserver(entries=>{
  for(const entry of entries)if(entry.isIntersecting){
    const render=waiting.get(entry.target);
    visible.unobserve(entry.target);waiting.delete(entry.target);
    render?.();
  }
},{rootMargin:'80px'});
function watch(node,render){
  waiting.set(node,render);visible.observe(node);
  // Rebuilding an inspector replaces its DOM. Share one observer and release
  // detached, never-visible tiles after the new panel has been attached.
  if(!cleanupFrame)cleanupFrame=requestAnimationFrame(()=>{
    cleanupFrame=0;
    for(const target of waiting.keys())if(!target.isConnected){
      visible.unobserve(target);waiting.delete(target);
    }
  });
}
const factory=()=>factoryPromise??=import(client+'_b/c-h5wzarsc.js').then(async module=>{
  module.i();
  const renderer=module.c(window.__workshop);
  await renderer.ready;
  return renderer;
});
export function inspectorPreview(id,index,size,metadata,knownKind=null) {
  const node=document.createElement('i');
  node.className='iv-img';
  node.setAttribute('aria-hidden','true');
  node.style.cssText=`width:${size}px;height:${size}px;display:block;flex-shrink:0`;
  if(metadata?._localSprite&&index>=0){
    const key=String(id).replace(/[^A-Za-z0-9_\-.]/g,c=>'_'+c.codePointAt(0).toString(16));
    node.style.backgroundImage=`url("${client}shell/thumbs/v/${key}.webp")`;
    node.style.backgroundSize=`${metadata.c*size}px auto`;
    node.style.backgroundPosition=`${-(index%metadata.c)*size}px ${-Math.floor(index/metadata.c)*size}px`;
    return node;
  }
  node.dataset.previewState='waiting';
  watch(node,async()=>{
    try {
      const workshop=window.__workshop,kind=knownKind??workshop?.KINDS?.get(id);
      if(!kind)throw new Error('Missing original kind');
      const params={...workshop.CORE.defaults(kind)};
      const preset=metadata?.p?.indexOf(index)??-1;
      if(preset>=0)Object.assign(params,kind.presets?.[preset]?.params??{});
      else if(index>=0){
        for(const [key,option]of Object.entries(metadata?.o??{})){
          const value=Object.entries(option.v??{}).find(([,slot])=>slot===index)?.[0];
          if(value!==undefined){params[key]=value;break;}
        }
      }
      const renderer=await factory();
      if(!node.isConnected)return;
      const image=renderer.thumb(kind,{params,key:'inspector:'+id+':'+(index??'default'),live:true});
      image.style.cssText='display:block;width:100%;height:100%;object-fit:contain';
      image.setAttribute('aria-hidden','true');
      image.addEventListener('load',()=>{node.dataset.previewState='ready';},{once:true});
      image.addEventListener('error',()=>{node.dataset.previewState='failed';},{once:true});
      node.replaceChildren(image);
      if(image.complete&&image.naturalWidth)node.dataset.previewState='ready';
      else node.dataset.previewState='rendering';
    } catch {
      node.dataset.previewState='failed';
    }
  });
  return node;
}
