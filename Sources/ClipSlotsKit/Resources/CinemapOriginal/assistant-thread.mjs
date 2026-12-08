import {promises as fs} from 'node:fs';
import path from 'node:path';
import {createHash,randomUUID} from 'node:crypto';
const fail=(status,message)=>Object.assign(new Error(message),{status});
export async function createThreadStore(dataRoot,lock) {
  const root=path.join(dataRoot,'assistant-threads');
  await fs.mkdir(root,{recursive:true,mode:0o700});
  return async(project,body)=>{
    if(typeof project!=='string'||!project||project.length>200)throw fail(400,'项目编号无效。');
    const file=path.join(root,createHash('sha256').update(project).digest('hex')+'.json');
    return lock(async()=>{
      let previous={summary:'',turns:[],updated:0,agentAt:0};
      try{previous=JSON.parse(await fs.readFile(file));}catch(e){if(e.code!=='ENOENT')throw e;}
      if(body===undefined)return previous;
      if(typeof body.summary!=='string'||body.summary.length>100000||!Array.isArray(body.turns)
          ||body.turns.length>2000||body.turns.some(t=>!t||typeof t!=='object'||Array.isArray(t))
          ||!Number.isFinite(body.updated)||body.updated<0||!Number.isFinite(body.agentAt)||body.agentAt<0
          ||JSON.stringify(body).length>2*1024*1024)throw fail(400,'对话记录无效或过大。');
      const value={summary:body.summary,turns:body.turns,updated:body.updated,agentAt:body.agentAt};
      if(value.updated<previous.updated||(value.updated===previous.updated
          &&JSON.stringify(value)!==JSON.stringify(previous)))throw fail(409,'对话已在另一个窗口更新，请重新打开后继续。');
      const temp=file+'.'+randomUUID()+'.tmp';
      await fs.writeFile(temp,JSON.stringify(value),{mode:0o600});await fs.rename(temp,file);
      return {ok:true,...value};
    });
  };
}
