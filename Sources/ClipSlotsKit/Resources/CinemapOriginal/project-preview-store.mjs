import {promises as fs,createReadStream} from 'node:fs';
import path from 'node:path';
import {createHash,randomUUID} from 'node:crypto';
import {spawn} from 'node:child_process';
import {createInterface} from 'node:readline';

// Preview only. Neither an editor camera move nor a cache eviction changes a scene.
export const previewProfile=Object.freeze({version:3,width:768,height:512,fps:30,frames:720});
const limit=192*1024*1024;
const maxAge=30*24*60*60*1000;
const fail=(status,message)=>Object.assign(new Error(message),{status});
const hash=value=>createHash('sha256').update(value).digest('hex');
export function projectPreviewKey(row) {
  const data={...row.data};
  for(const key of ['t','ms','camera','clock'])delete data[key];
  if(!data.hourByHand)delete data.hour;
  return hash(JSON.stringify([previewProfile.version,row.id,row.starter,data]));
}
async function bytesOf(req,maximum) {
  const parts=[];let length=0;
  for await(const part of req){
    length+=part.length;
    if(length>maximum)throw fail(413,'Preview packet is too large.');
    parts.push(part);
  }
  return Buffer.concat(parts,length);
}
const json=(res,value,status=200)=>{
  res.writeHead(status,{'Content-Type':'application/json','Cache-Control':'no-store'});
  res.end(JSON.stringify(value));
};
export async function createProjectPreviewStore(dataRoot,{readProject,encoder}) {
  const root=path.join(dataRoot,'project-previews');
  await fs.mkdir(root,{recursive:true});
  for(const name of await fs.readdir(root)) {
    if(!/^\.pending-[a-f0-9-]{36}$/.test(name))continue;
    let alive=false;
    try{
      const {pid}=JSON.parse(await fs.readFile(path.join(root,name,'owner.json'),'utf8'));
      if(Number.isSafeInteger(pid)&&pid>1){process.kill(pid,0);alive=true;}
    }catch{}
    if(!alive)await fs.rm(path.join(root,name),{recursive:true,force:true});
  }
  let active=null,starting=false;
  // One ephemeral same-origin image stream for the selected preview. Drafts
  // never enter the persistent movie cache or survive the selection.
  const draftReceivers=new Map();
  function receiveDraft(req,res,url){
    const job=url.searchParams.get('job');
    if(!/^[a-f0-9-]{36}$/.test(job??''))throw fail(400,'Invalid draft identifier.');
    if(req.method==='GET'){
      if(draftReceivers.has(job)||draftReceivers.size>=4)throw fail(409,'Draft reader unavailable.');
      const finish=()=>{
        clearTimeout(timer);
        if(draftReceivers.get(job)===res)draftReceivers.delete(job);
      };
      const timer=setTimeout(()=>{
        finish();res.writeHead(204,{'Cache-Control':'no-store'});res.end();
      },18000);
      res.once('close',finish);
      draftReceivers.set(job,res);
      return;
    }
    if(req.method!=='POST')throw fail(405,'Draft operation rejected.');
    return (async()=>{
      const bytes=await bytesOf(req,8*1024*1024);
      if(bytes.subarray(0,8).toString('hex')!=='89504e470d0a1a0a')throw fail(400,'Invalid draft image.');
      const target=draftReceivers.get(job);
      if(target&&!target.destroyed&&!target.headersSent){
        draftReceivers.delete(job);
        target.writeHead(200,{'Content-Type':'image/png','Content-Length':bytes.length,
          'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'});
        target.end(bytes);
      }
      res.writeHead(204,{'Cache-Control':'no-store'});res.end();
    })();
  }
  const scene=async id=>{
    if(typeof id!=='string'||!id||id.length>180)throw fail(400,'Invalid project.');
    const row=await readProject(id);
    if(!row)throw fail(404,'Project no longer exists.');
    return row;
  };
  async function cached(key) {
    try {
      const dir=path.join(root,key),manifest=JSON.parse(await fs.readFile(path.join(dir,'manifest.json'),'utf8'));
      const movie=await fs.stat(path.join(dir,'turntable.mp4'));
      await fs.access(path.join(dir,'poster.png'));
      if(!manifest||manifest.key!==key||!manifest.profile
        ||Object.entries(previewProfile).some(([field,value])=>manifest.profile[field]!==value)
        ||movie.size!==manifest.bytes)return null;
      const now=new Date();await fs.utimes(dir,now,now);
      return manifest;
    }catch(error){if(error.code!=='ENOENT'&&!(error instanceof SyntaxError))throw error;return null;}
  }
  async function prune(keep) {
    const folders=[];
    for(const name of await fs.readdir(root)) {
      if(!/^[a-f0-9]{64}$/.test(name))continue;
      const dir=path.join(root,name);
      try {
        const stat=await fs.stat(dir);
        let size=0;for(const file of await fs.readdir(dir))size+=(await fs.stat(path.join(dir,file))).size;
        folders.push({name,dir,size,at:stat.mtimeMs});
      }catch(error){if(error.code!=='ENOENT')throw error;}
    }
    let total=folders.reduce((sum,x)=>sum+x.size,0);
    for(const item of folders.sort((a,b)=>a.at-b.at)){
      if(item.name!==keep&&(total>limit||Date.now()-item.at>maxAge)){
        await fs.rm(item.dir,{recursive:true,force:true});total-=item.size;
      }
    }
  }
  async function cancel(job=active) {
    if(!job)return;
    if(active===job)active=null;
    job.cancelled=true;
    clearTimeout(job.timer);
    job.child.kill('SIGTERM');
    for(const reject of job.rejectors.values())reject(fail(409,'Preview was cancelled.'));
    job.rejectors.clear();
    await job.closed;
    await fs.rm(job.dir,{recursive:true,force:true});
  }
  function waitFor(job,key,timeout=20000) {
    if(job.cancelled)return Promise.reject(fail(409,'Preview was cancelled.'));
    if(job.exited)return Promise.reject(fail(500,job.error||'Preview encoder stopped.'));
    return new Promise((resolve,reject)=>{
      const timer=setTimeout(()=>{job.waiters.delete(key);job.rejectors.delete(key);reject(fail(504,'Preview encoder timed out.'));},timeout);
      job.waiters.set(key,value=>{clearTimeout(timer);job.waiters.delete(key);job.rejectors.delete(key);resolve(value);});
      job.rejectors.set(key,error=>{clearTimeout(timer);job.waiters.delete(key);job.rejectors.delete(key);reject(error);});
    });
  }
  const description=manifest=>{
    const base='/_host/project-preview/media/'+manifest.key;
    return {key:'project:'+manifest.project+':'+manifest.key,meta:{
      n:manifest.profile.frames,
      video:{url:base+'/turntable.mp4',poster:base+'/poster.png',w:manifest.profile.width,
        h:manifest.profile.height,fps:manifest.profile.fps,frames:manifest.profile.frames}
    },sheets:[]};
  };
  await prune(null);
  return {
    async discardProjects(ids) {
      if (active && ids.has(active.project)) await cancel(active);
      for (const key of await fs.readdir(root)) {
        if (!/^[a-f0-9]{64}$/.test(key)) continue;
        const dir=path.join(root,key);
        const manifest=await fs.readFile(path.join(dir,'manifest.json'),'utf8')
          .then(JSON.parse).catch(()=>null);
        if (manifest?.key===key && ids.has(manifest.project)) await fs.rm(dir,{recursive:true,force:true});
      }
    },
    close:()=>{
      for(const res of draftReceivers.values())res.destroy();
      draftReceivers.clear();
      return cancel();
    },
    async handle(req,res,url) {
      const route=url.pathname.slice('/_host/project-preview/'.length);
      if(route==='draft')return receiveDraft(req,res,url);
      if(route.startsWith('media/')){
        if(req.method!=='GET'&&req.method!=='HEAD')throw fail(405,'Method rejected.');
        const match=/^media\/([a-f0-9]{64})\/(turntable\.mp4|poster\.png)$/.exec(route);
        if(!match)throw fail(404,'Unknown preview.');
        const file=path.join(root,match[1],match[2]),stat=await fs.stat(file);
        const headers={'Content-Type':match[2].endsWith('.mp4')?'video/mp4':'image/png',
          'Cache-Control':'private,max-age=31536000,immutable','Accept-Ranges':'bytes','X-Content-Type-Options':'nosniff'};
        let start=0,end=stat.size-1,status=200;
        if(req.headers.range){
          const range=/^bytes=(\d*)-(\d*)$/.exec(req.headers.range);
          if(!range||(!range[1]&&!range[2]))throw fail(416,'Invalid range.');
          start=range[1]?Number(range[1]):Math.max(0,stat.size-Number(range[2]));
          end=range[1]&&range[2]?Math.min(Number(range[2]),end):end;
          if(start>end||start>=stat.size)throw fail(416,'Range exceeds movie.');
          headers['Content-Range']=`bytes ${start}-${end}/${stat.size}`;status=206;
        }
        res.writeHead(status,{...headers,'Content-Length':end-start+1});
        if(req.method==='HEAD')res.end();
        else {
          const stream=createReadStream(file,{start,end});
          stream.on('error',()=>res.destroy());res.on('close',()=>stream.destroy());stream.pipe(res);
        }
        return;
      }
      if(route==='info'&&req.method==='GET'){
        const row=await scene(url.searchParams.get('id')),key=projectPreviewKey(row),hit=await cached(key);
        json(res,{key,profile:previewProfile,preview:hit?description(hit):null,
          scene:hit||url.searchParams.has('summary')?undefined:row});
        return;
      }
      if(route==='begin'&&req.method==='POST'){
        if(starting)throw fail(409,'Another preview is starting.');
        starting=true;
        try {
        const body=JSON.parse((await bytesOf(req,2048)).toString()),row=await scene(body.id);
        const key=projectPreviewKey(row);
        if(body.key!==key)throw fail(409,'Project changed before preview generation.');
        const hit=await cached(key);
        if(hit){json(res,{preview:description(hit)});return;}
        if(!encoder)throw fail(503,'Preview encoder is unavailable.');
        await cancel();
        await fs.rm(path.join(root,key),{recursive:true,force:true});
        const token=randomUUID(),dir=path.join(root,'.pending-'+token);
        await fs.mkdir(dir);
        await fs.writeFile(path.join(dir,'owner.json'),JSON.stringify({pid:process.pid}));
        const p=previewProfile;
        const child=spawn(encoder,['--cinemap-preview-encode',path.join(dir,'turntable.mp4'),
          String(p.width),String(p.height),String(p.fps),String(p.frames)],{stdio:['pipe','pipe','pipe']});
        const job={token,key,project:row.id,dir,child,index:0,waiters:new Map(),rejectors:new Map(),cancelled:false,error:null,writing:false};
        active=job;
        job.timer=setTimeout(()=>cancel(job).catch(()=>{}),120000);
        job.timer.unref();
        child.stderr.on('data',data=>{job.error=(job.error??'').slice(-1000)+data.toString().slice(0,1000);});
        child.stdin.on('error',error=>{job.error=error.message;});
        const stopped=error=>{
          job.exited=true;
          if(error)job.error=error.message;
          if(!job.complete)for(const reject of [...job.rejectors.values()])
            reject(fail(500,job.error||'Preview encoder stopped.'));
        };
        job.closed=new Promise(resolve=>{
          child.on('error',error=>{stopped(error);resolve();});
          child.on('close',code=>{
            stopped(code!==0?new Error(job.error||'Preview encoder stopped.'):null);
            resolve();
          });
        });
        createInterface({input:child.stdout}).on('line',line=>{
          try {
            const value=JSON.parse(line);
            if(value.complete)job.complete=true;
            job.waiters.get(value.complete?'complete':value.frame)?.(value);
          }catch{}
        });
        json(res,{token,key,profile:p});return;
        }finally{starting=false;}
      }
      const job=active;
      if(!job||url.searchParams.get('token')!==job.token)throw fail(409,'Preview session is no longer active.');
      const requireActive=()=>{
        if(active!==job||job.cancelled)throw fail(409,'Preview session is no longer active.');
      };
      if(route==='cancel'&&req.method==='POST'){await cancel(job);json(res,{cancelled:true});return;}
      if(route==='poster'&&req.method==='POST'){
        const bytes=await bytesOf(req,4*1024*1024);
        requireActive();
        if(bytes.subarray(0,8).toString('hex')!=='89504e470d0a1a0a')throw fail(400,'Invalid preview poster.');
        await fs.writeFile(path.join(job.dir,'poster.png'),bytes);
        json(res,{ok:true});return;
      }
      if(route==='frame'&&req.method==='POST'){
        const index=Number(url.searchParams.get('index')),p=previewProfile;
        if(job.writing||index!==job.index||index>=p.frames)throw fail(409,'Unexpected preview frame.');
        job.writing=true;
        try{
          const bytes=await bytesOf(req,p.width*p.height*4);
          requireActive();
          if(bytes.length!==p.width*p.height*4)throw fail(400,'Incorrect preview pixels.');
          const ack=waitFor(job,index),header=Buffer.alloc(4);header.writeUInt32BE(bytes.length);
          job.child.stdin.write(header);job.child.stdin.write(bytes);
          await ack;job.index++;
          requireActive();
          clearTimeout(job.timer);
          job.timer=setTimeout(()=>cancel(job).catch(()=>{}),45000);
          job.timer.unref();
          json(res,{frame:index});
        }finally{job.writing=false;}
        return;
      }
      if(route==='commit'&&req.method==='POST'){
        if(job.committing)throw fail(409,'Preview commit is already running.');
        job.committing=true;
        try{
        if(job.index!==previewProfile.frames)throw fail(409,'Preview frames are incomplete.');
        if(!job.complete)await waitFor(job,'complete',35000);
        await job.closed;
        requireActive();
        const row=await scene(job.project);
        if(projectPreviewKey(row)!==job.key){await cancel(job);throw fail(409,'Project changed while rendering.');}
        const movie=await fs.stat(path.join(job.dir,'turntable.mp4'));
        await fs.access(path.join(job.dir,'poster.png'));
        const manifest={project:job.project,key:job.key,profile:previewProfile,bytes:movie.size};
        await fs.writeFile(path.join(job.dir,'manifest.json'),JSON.stringify(manifest));
        await fs.rm(path.join(job.dir,'owner.json'),{force:true});
        requireActive();
        await fs.rename(job.dir,path.join(root,job.key));
        clearTimeout(job.timer);if(active===job)active=null;await prune(job.key);
        json(res,{preview:description(manifest)});return;
        }finally{job.committing=false;}
      }
      throw fail(405,'Preview operation rejected.');
    }
  };
}
