import {createInterface} from 'node:readline';
import {randomUUID} from 'node:crypto';
export function createModelBridge(enabled) {
  const pending=new Map();
  if(enabled)createInterface({input:process.stdin}).on('line',line=>{
    if(line.length>2*1024*1024)return;
    let value;try{value=JSON.parse(line);}catch{return;}
    const request=pending.get(value.id);if(!request)return;
    pending.delete(value.id);clearTimeout(request.timer);
    value.error ? request.reject(new Error(value.error)) : request.resolve(value.result);
  }).on('close',()=>{
    for(const request of pending.values()){clearTimeout(request.timer);request.reject(new Error('本机模型连接已关闭。'));}
    pending.clear();
  });
  return (operation,fields={},signal)=>{
    if(!enabled)return Promise.reject(new Error('请在模型配置中心选择默认文本模型；本机基础形体命令可直接使用。'));
    return new Promise((resolve,reject)=>{
      const id=randomUUID();
      const finish=error=>{
        if(!pending.delete(id))return;
        clearTimeout(timer);signal?.removeEventListener('abort',abort);
        process.stdout.write(JSON.stringify({modelRequest:{id,operation:'cancel'}})+'\n');reject(error);
      };
      const abort=()=>finish(new Error('任务已停止。'));
      const timer=setTimeout(()=>finish(new Error('模型请求超时，请检查默认文本模型连接。')),90_000);
      pending.set(id,{timer,reject:error=>{signal?.removeEventListener('abort',abort);reject(error);},
        resolve:result=>{signal?.removeEventListener('abort',abort);resolve(result);}});
      if(signal?.aborted){abort();return;}
      signal?.addEventListener('abort',abort,{once:true});
      process.stdout.write(JSON.stringify({modelRequest:{id,operation,fields}})+'\n');
    });
  };
}
