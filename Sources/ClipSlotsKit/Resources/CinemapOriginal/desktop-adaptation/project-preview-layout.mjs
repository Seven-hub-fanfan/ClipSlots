const sampleWidth=96,sampleHeight=64;
const measured=new WeakMap();
const full={x:0,y:0,w:1,h:1};
let sampler;

export function projectPreviewBounds(image,crop) {
  if(!image?.naturalWidth)return full;
  const source=(image.currentSrc||image.src)+(crop?crop.join(','):'');
  const prior=measured.get(image);
  if(prior?.source===source)return prior.bounds;
  try{
    if(!sampler){
      const canvas=document.createElement('canvas');
      canvas.width=sampleWidth;canvas.height=sampleHeight;
      sampler=canvas.getContext('2d',{willReadFrequently:true});
    }
    sampler.clearRect(0,0,sampleWidth,sampleHeight);
    if(crop)sampler.drawImage(image,...crop,0,0,sampleWidth,sampleHeight);
    else sampler.drawImage(image,0,0,sampleWidth,sampleHeight);
    const rgba=sampler.getImageData(0,0,sampleWidth,sampleHeight).data;
    const cols=new Uint8Array(sampleWidth),rows=new Uint8Array(sampleHeight);
    for(let y=0;y<sampleHeight;y++)for(let x=0;x<sampleWidth;x++){
      // Ignore the cutout's faint drop shadow and compression fringe.
      if(rgba[(y*sampleWidth+x)*4+3]>=160){cols[x]++;rows[y]++;}
    }
    const span=axis=>{
      let start=0,end=axis.length;
      while(start<end&&axis[start]<2)start++;
      while(end>start&&axis[end-1]<2)end--;
      return [start/axis.length,(end-start)/axis.length];
    };
    const [x,w]=span(cols),[y,h]=span(rows);
    const bounds=w>.12&&h>.12?{x,y,w,h}:full;
    measured.set(image,{source,bounds});
    return bounds;
  }catch{return full;}
}

// Cover and video occupy the same relative stage. Fit the visual silhouette,
// then cap the full rotating image to leave room for wider angles.
export function projectPreviewBox(width,height,imageWidth,imageHeight,bounds,scale=1) {
  const bw=bounds.w*imageWidth,bh=bounds.h*imageHeight;
  const fit=scale*Math.min(width*.80/bw,height*.70/bh,width*.98/imageWidth,height*.94/imageHeight);
  const w=imageWidth*fit,h=imageHeight*fit;
  const x=Math.max(0,Math.min(width-w,width*.5-(bounds.x+bounds.w/2)*w));
  const y=Math.max(0,Math.min(height-h,height*.52-(bounds.y+bounds.h/2)*h));
  return [x,y,w,h];
}

export function placeProjectCover(stage,image) {
  const {clientWidth:w,clientHeight:h}=stage,iw=image.naturalWidth,ih=image.naturalHeight;
  if(!w||!h||!iw||!ih||image.classList.contains('plate'))return;
  const box=projectPreviewBox(w,h,iw,ih,projectPreviewBounds(image),.86);
  for(const [i,field] of ['left','top','width','height'].entries()){
    const value=(box[i]/(i%2?h:w)*100).toFixed(3)+'%';
    if(image.style[field]!==value)image.style[field]=value;
  }
  image.dataset.clipflowCoverFit='';
}

export function resetProjectCover(image) {
  delete image.dataset.clipflowCoverFit;
  for(const field of ['left','top','width','height'])image.style.removeProperty(field);
}
