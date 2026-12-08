/* Commands cross into the original live editor, never into a second scene model. */
(() => {
  if(window.top!==window)return;
  const client=crypto.randomUUID();
  let active=!document.hidden,stopped=false,busy=false;
  const frame=()=>document.getElementById('studio')?.contentWindow;
  const agent=()=>frame()?.__agent;
  const app=()=>window.__cloudApp;
  const scene=()=>app()?.current?.();
  const ready=()=>!!scene()?.id&&app()?.entryDiagnostics?.()?.status==='interactive'
    &&typeof agent()?.runTool==='function'&&!window.ClipSlotsCinemapHost?.navigating;
  const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
  async function post(route,body) {
    const response=await fetch('/api/local-agent/'+route,{method:'POST',
      headers:{'Content-Type':'application/json','X-ClipFlow-Editor':'1'},
      body:JSON.stringify({client,...body}),signal:AbortSignal.timeout(20_000)});
    const result=await response.json();
    if(!response.ok)throw Error(result.error??'Cinemap bridge failed');
    return result;
  }
  function state() {
    let tools=[];
    try{tools=agent()?.schemas?.().map(row=>row.name)??[];}catch{}
    const current=scene();
    return {active,busy,ready:ready(),scene:current?{id:current.id,name:current.name}:null,tools};
  }
  async function heartbeat() {
    if(stopped)return;
    try{await post('heartbeat',state());}catch{}
    if(!stopped)setTimeout(heartbeat,2000);
  }
  async function waitForEditor(id) {
    const end=Date.now()+40_000;
    while(Date.now()<end) {
      if(scene()?.id===id&&ready())return;
      await delay(100);
    }
    throw Error('指定世界尚未完成加载，请查询操作状态后再继续。');
  }
  function assertScene(id) {
    if(!active||scene()?.id!==id||!ready())throw Error('活动世界已改变或编辑器未就绪，已停止执行。');
  }
  async function saved(id) {
    assertScene(id);
    if(typeof app().saveNow!=='function')throw Error('编辑器保存接口未加载。');
    const result=await app().saveNow();
    if(result!==true)throw Error('编辑器尚未确认保存成功；请保留当前世界检查保存提示。');
    assertScene(id);
    const response=await fetch('/api/scenes?id='+encodeURIComponent(id),{signal:AbortSignal.timeout(10_000)});
    if(!response.ok)throw Error('保存后回读失败。');
    const {data}=await response.json();
    if(data.id!==id||data.data?.pending||!Number.isInteger(data.revision))throw Error('场景保存尚未完成。');
    return {scene_id:id,saved_revision:data.revision,object_count:data.data?.objects?.length??null};
  }
  async function execute(op) {
    const id=op.scene_id;
    if(op.name==='cinemap_create'||op.name==='cinemap_open') {
      if(!active)throw Error('Cinemap 工作区未激活。');
      if(scene()?.id!==id) {
        if(scene()?.id)await saved(scene().id);
        app()?.closeHomePages?.();
        await app().openProject(id);
      }
      await waitForEditor(id);
      return {ok:true,...await saved(id)};
    }
    assertScene(id);
    let toolReceipt;
    if(op.name==='cinemap_frame') {
      const w=agent().ctx?.w;
      if(!w?.camera||!w.controls)throw Error('原生相机尚未就绪。');
      const direction=w.camera.position.clone().sub(w.controls.target);
      if(direction.length()<0.01)direction.set(1,1,1);
      direction.normalize().multiplyScalar(op.arguments.distance);
      w.controls.target.fromArray(op.arguments.center);
      w.camera.position.copy(w.controls.target).add(direction);
      w.controls.update();
      await delay(150);
      toolReceipt={result:{ok:true,center:w.controls.target.toArray(),position:w.camera.position.toArray()}};
    }
    if(op.name==='cinemap_execute') {
      const current=agent();
      if(current.S?.running||current.S?.busy)throw Error('内置助手正在运行，请等待完成。');
      toolReceipt=await current.runTool(op.arguments.tool,op.arguments.arguments,{caller:'external-agent'});
      const result=toolReceipt?.result;
      if(!result||result.ok===false||result.error) {
        return {ok:false,scene_id:id,tool_receipt:toolReceipt,
          error:result?.error??'原版工具没有返回成功执行回执。'};
      }
    }
    return {ok:true,tool_receipt:toolReceipt,...await saved(id)};
  }
  async function loop() {
    while(!stopped) {
      try {
        if(!app()){await delay(1000);continue;}
        await post('heartbeat',state());
        const {operation}=await post('next',{});
        if(!operation)continue;
        busy=true;
        let result;
        try{result=await execute(operation);}
        catch(error){result={ok:false,scene_id:operation.scene_id,error:String(error.message??error),
          outcome:'Inspect the current scene before submitting a different operation.'};}
        // Retry a receipt only, never repeat the scene command.
        for(let attempt=0;attempt<3;attempt++) {
          try{await post('result',{operation_id:operation.operation_id,result});break;}
          catch{await delay(1000);}
        }
        busy=false;
      } catch{busy=false;await delay(1500);}
    }
  }
  window.addEventListener('clipslots:active',event=>{active=event.detail===true;});
  document.addEventListener('visibilitychange',()=>{active=!document.hidden;});
  window.addEventListener('pagehide',()=>{stopped=true;});
  window.ClipFlowCinemapAgent=Object.freeze({get busy(){return busy;}});
  heartbeat();loop();
})();
