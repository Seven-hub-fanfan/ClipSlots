// Lift the pinned client's camera, crop, terrain base, lighting and shader
// preparation verbatim. Only the frame sink/scheduling differs: one RGBA frame
// at a time goes to the native movie writer instead of four sparse JPEG sheets.
export function addPreviewCapture(source) {
  const restore='G=new Date,V=v?ie:E(ie,{now:G});';
  if(source.split(restore).length!==2)throw Error('Preview scene restore contract changed.');
  // A project card depicts the persisted scene; the editor still follows local
  // time when opened. Keep the saved clock for loading time-dependent layers.
  source=source.replace(restore,'G=new Date,V=v||new URLSearchParams(location.search).has("clipflow-preview")?ie:E(ie,{now:G});');
  const start=source.indexOf('function tx('),end=source.indexOf('const l0=',start);
  if(start<0||end<start||source.indexOf('function tx(',start+1)>=0)throw Error('Turntable renderer contract changed.');
  let kernel=source.slice(start,end);
  const change=(before,after)=>{
    if(kernel.split(before).length!==2)throw Error('Turntable frame contract changed: '+before.slice(0,48));
    kernel=kernel.replace(before,after);
  };
  change('function tx(','async function clipFlowCapture(');
  change('at:M=0}={})','at:M=0,onFrame,signal}={})');
  change('m[e(108)](d,1)','m[e(108)](d,0)');
  change('const k=M+w;', 'const k=onFrame?0:M+w;');
  change('P[e(70)]((c,w)=>{const C=Re(c);Object.assign(C,{left:-O,right:O,top:he,bottom:-he}),C[e(103)](),m.render(z,C);',
    `await (async()=>{
    for(const [w,c] of P.entries()){if(signal?.aborted||document.hidden)throw new DOMException("Preview cancelled","AbortError");
    const C=Re(c);Object.assign(C,{left:-O,right:O,top:he,bottom:-he}),C[e(103)](),m.render(z,C);`);
  change('Math.floor(k/s)*L,X,L)}),ce[e(146)]',
    `Math.floor(k/s)*L,X,L);
    if(!onFrame){
      if((w&3)===3)await new Promise(resolve=>setTimeout(resolve,0));
      continue;
    }
    const pixels=Ue.getImageData(0,0,X,L),rgba=pixels.data;
    if(w===0){let transparent=0,opaque=0;
      for(let i=3;i<rgba.length;i+=4){transparent+=rgba[i]===0;opaque+=rgba[i]>128;}
      if(!transparent||!opaque)throw Error("Preview renderer did not produce a transparent model");
    }
    await onFrame(w,new Uint8Array(rgba.buffer),ee);
    }})(),ce[e(146)]`);
  change('console.warn(e(147),J),le=null','throw J');
  change('const Ue=ee[e(84)]("2d"),x=Re(0);',`const Ue=ee[e(84)]("2d",{willReadFrequently:!!onFrame}),x=Re(0);
    if(onFrame)Ue.globalCompositeOperation="copy";else Ue.clearRect(0,0,ee.width,ee.height);`);
  change('if(!ue){m[e(113)][e(56)]=!0;try{m.render(z,t.camera)}catch{}}','');
  const marker='turntable:a0,about:Ne';
  if(source.split(marker).length!==2)throw Error('Turntable bridge export changed.');
  return source.slice(0,end)+kernel+source.slice(end).replace(marker,`turntable:a0,
    async capturePreview(options){
      if(!new URLSearchParams(location.search).has("clipflow-preview"))throw Error("Preview worker required");
      We("preview capture");
      const renderer=o.renderer,overlayVisible=k?.visible;
      // unpack uses a tween and the workshop clock can advance during shader
      // warmup. Apply the authored hour synchronously before lighting the cutout.
      if(Number.isFinite(options.hour))o.startHour(options.hour);
      // The framing kernel suspends atmosphere updates. Settle the original
      // sky and light at the saved hour before freezing them for the orbit.
      const atmosphere=o.ambience;
      if(atmosphere?.on&&atmosphere.pump){
        const previous=atmosphere.still;
        atmosphere.still=true;
        try{
          for(let i=0;i<24;i++){
            options.signal?.throwIfAborted();
            atmosphere.pump();
            const sky=atmosphere.atmo;
            if(!sky||sky.ready||sky.failed)break;
            await new Promise(resolve=>setTimeout(resolve,50));
          }
        }finally{atmosphere.still=previous;}
      }
      if(k)k.visible=false;
      renderer.setAnimationLoop(null);
      const size=renderer.getSize(new S.Vector2()),ratio=renderer.getPixelRatio();
      renderer.setPixelRatio(1);
      renderer.setSize(options.w,options.h,false);
      try{
        for(let attempt=0;attempt<20;attempt++){
          if(options.signal?.aborted)throw new DOMException("Preview cancelled","AbortError");
          const result=await clipFlowCapture(o,Me,{...options,cols:options.cols??1,rows:options.rows??1});
          if(result)return {width:result.w,height:result.h,ms:ce.lastMs,frameMs:ce.frameMs,
            canvas:options.onFrame?undefined:result.canvas};
          if(!ce.defer)throw Error("Original scene is not ready");
          await new Promise(resolve=>setTimeout(resolve,50));
        }throw Error("Preview shaders did not become ready");
      }finally{
        renderer.setAnimationLoop(null);
        renderer.setPixelRatio(ratio);
        renderer.setSize(size.x,size.y,false);
        if(k)k.visible=overlayVisible;
      }
    },about:Ne`);
}
