/* One project sidebar; Canvas and Cinemap supply separate project collections. */
const notify = body => window.webkit?.messageHandlers?.cinemap?.postMessage(body);
const projects = document.getElementById("projects"), empty = document.getElementById("empty");
const error = document.getElementById("error"), search = document.getElementById("search");
let state = {dark:true,active:false,mode:"cinemap",teamID:"personal",project:{home:true},canvasProject:{home:true},canvasProjects:[],collapsed:false,language:"zh-Hans",assetEntry:""};
let worlds = [], showingTrash = false, refreshPromise, refreshAgain = false, rendered = "", context;
const trash = {canvas:[],cinemap:[]}, canvasRequests = new Map(), selected = new Set();
const trashTools=document.getElementById("trash-tools"), selectTrash=document.getElementById("select-trash");
const trashButton=document.getElementById("trash-projects"), purging=document.getElementById("purging");
let busy = false, loading = false, trashEpoch = 0, trashError = "";
const words = {
  new:["新建","New"], search:["搜索","Search"],
  searchProjects:["搜索项目","Search projects"], assets:["资产库","Asset library"], templates:["工作流","Workflows"],
  projects:["项目","Projects"], returnHome:["返回首页","Back to home"], all:["全部","All projects"],
  create:["新建项目","New project"], rename:["重命名","Rename"], renameTitle:["重命名项目","Rename project"],
  projectName:["项目名称","Project name"], cancel:["取消","Cancel"], save:["保存","Save"],
  delete:["删除项目","Delete project"], deleteTitle:["删除项目？","Delete project?"],
  deleteHint:["项目及其私有内容将移入回收站。","The project and its private content move to Trash."],
  worldDeleteHint:["项目将移入 Cinemap 回收站，可从侧栏恢复。","The project moves to Cinemap Trash and can be restored from the sidebar."],
  trash:["回收站","Trash"], restore:["恢复项目","Restore project"], more:["更多","More"],
  restoreShort:["恢复","Restore"], selectAll:["全选","Select all"], purge:["彻底删除","Delete permanently"],
  purgeTitle:["彻底删除项目？","Permanently delete projects?"], purgeHint:["彻底删除后无法恢复。","This cannot be undone."],
  trashEmpty:["回收站为空","Trash is empty"], loading:["正在读取项目…","Loading projects…"],
  trashError:["回收站操作未完成，请重试。","Could not complete the Trash operation. Please retry."],
  reset:["恢复初始模板","Reset to initial template"], resetTitle:["恢复初始模板？","Reset to initial template?"],
  resetHint:["当前世界会先保留为副本，再恢复到创建项目时的初始模板。","Keep a copy of the current world, then reset to the template used to create this project."],
  empty:["新建你的第一个项目","Create your first project"], noMatches:["没有匹配的项目","No matching projects"],
  loadError:["项目列表读取失败，请重试。","Could not read projects. Please retry."]
};
const t = key => words[key]?.[state.language==="en"?1:0] ?? key;
const icons = {
  canvas:'<path d="M3 7h7l2 3h9v10H3zM3 7V4h7l2 3"/>',
  cinemap:'<path d="m12 3 9 5v8l-9 5-9-5V8zM3 8l9 5 9-5M12 13v8"/>'
};
const current = () => state.mode==="canvas"?state.canvasProject:state.project;
const collections = () => [
  ...(showingTrash ? trash[state.mode].map(row=>({...row,mode:state.mode,trashed:true})) : [
  ...state.canvasProjects.map(row=>({...row,mode:"canvas"})),
  ...worlds.map(row=>({...row,mode:"cinemap"}))])
];
const visibleRows = (query=search.value.trim().toLocaleLowerCase()) =>
  collections().filter(row=>(query||row.mode===state.mode)&&row.name.toLocaleLowerCase().includes(query));
const countLabel = n => state.language==="en"?`${n} selected`:`已选 ${n} 项`;
function canvasTrash(kind, ids) {
  return new Promise((resolve,reject)=>{
    const requestID=crypto.randomUUID();
    const timer=setTimeout(()=>{canvasRequests.delete(requestID);reject(new Error(t("trashError")));},30000);
    canvasRequests.set(requestID,result=>{clearTimeout(timer);resolve(result);});
    notify({action:"canvasProjectTrash",kind,requestID,ids});
  });
}
async function cinemapTrash(kind, ids) {
  const response=kind==="list"?await fetch("/api/scenes?trash=1"):await fetch("/api/scenes",{
    method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({action:kind+"-trash",ids})
  });
  if(!response.ok)throw new Error(t("trashError"));
  const result=await response.json();
  return {rows:result.data.map(row=>({id:row.id,name:row.name,updatedAt:row.deleted_at}))};
}
async function updateTrash(kind="list",ids=[]) {
  const mode=state.mode, version=++trashEpoch;
  if(kind==="list")loading=true;else busy=true;
  trashError=""; render();
  try {
    const result=await (mode==="canvas"?canvasTrash(kind,ids):cinemapTrash(kind,ids));
    if(result.rows&&(version===trashEpoch||mode!==state.mode))trash[mode]=result.rows;
    if(version===trashEpoch)trashError=result.error??"";
    if(kind!=="list"&&mode==="cinemap"){ notify({action:"cinemapTrashChanged"}); void refresh(); }
  } catch(e) { if(version===trashEpoch)trashError=e.message; }
  finally {
    if(kind!=="list")busy=false;
    if(version===trashEpoch){loading=false;render();}
    else if(kind!=="list"){render();if(showingTrash)void updateTrash();}
  }
}
function leaveTrash() {
  showingTrash=false; ++trashEpoch; loading=false; trashError=""; selected.clear();
  if(purging.open)purging.close();
}
function openPurge(ids, origin) {
  if(busy||!ids.length)return;
  const names=trash[state.mode].filter(row=>ids.includes(row.id)).map(row=>row.name);
  purging.selection={mode:state.mode,ids};
  document.getElementById("purging-items").textContent=names.length===1?names[0]:
    (state.language==="en"?`${names.length} projects`:`${names.length} 个项目`);
  purging.returnValue="";
  origin?.focus(); purging.showModal();
}
function relativeDate(timestamp) {
  const elapsed = Math.max(0,(Date.now()-new Date(timestamp).getTime())/1000);
  if (!Number.isFinite(elapsed)) return "";
  if (elapsed<60) return state.language==="en"?"just now":"刚刚";
  const unit = elapsed<3600?"minute":elapsed<86400?"hour":"day";
  const value = -Math.floor(elapsed/(unit==="minute"?60:unit==="hour"?3600:86400));
  return new Intl.RelativeTimeFormat(state.language==="en"?"en":"zh",{numeric:"auto"}).format(value,unit);
}
function closeMenu() {
  const origin = context?.origin;
  if(context?.element.hasAttribute("popover"))context.element.hidePopover?.();
  context?.element.remove(); context = null;
  return origin;
}
function naming(row, origin) {
  closeMenu();
  const dialog = document.getElementById("naming"), input = document.getElementById("name");
  dialog.dataset.projectId = row?.id ?? "";
  dialog.dataset.mode = row?.mode ?? state.mode;
  document.getElementById("naming-title").textContent = t(row?"renameTitle":"create");
  document.getElementById("save-name").textContent = t(row?"save":"create");
  input.value = row?.name ?? "";
  dialog.origin = origin; dialog.returnValue = "";
  dialog.showModal(); input.focus(); input.select();
}
function menu(row, event, origin) {
  event.preventDefault(); event.stopPropagation(); closeMenu();
  const element = document.createElement("div"); element.className = "sidebar-context";
  element.setAttribute("role","menu");
  const button = (label, run, destructive=false) => {
    const item=document.createElement("button");item.type="button";item.textContent=t(label);
    item.setAttribute("role","menuitem");item.onclick=run;
    if(destructive)item.className="destructive";
    element.append(item);return item;
  };
  if(row.trashed) {
    button("restore",()=>{closeMenu();void updateTrash("restore",[row.id]);}).disabled=busy||loading;
    button("purge",()=>{closeMenu();openPurge([row.id],origin);},true).disabled=busy||loading;
  } else {
  button("rename",()=>naming(row,origin));
  if(row.mode==="cinemap")button("reset",()=>{
    closeMenu();const dialog=document.getElementById("resetting");
    dialog.dataset.projectId=row.id;dialog.origin=origin;dialog.returnValue="";
    document.getElementById("reset-name").textContent=row.name;dialog.showModal();
  });
  const remove = button("delete",()=>{
    closeMenu();
    const dialog=document.getElementById("deleting");
    dialog.dataset.projectId=row.id; dialog.dataset.mode=row.mode; dialog.origin=origin; dialog.returnValue="";
    document.getElementById("delete-hint").textContent=t(row.mode==="canvas"?"deleteHint":"worldDeleteHint");
    document.getElementById("delete-name").textContent=row.name; dialog.showModal();
  },true);
  remove.disabled=row.mode==="canvas"&&state.canvasProjects.length<=1;
  }
  if(typeof element.showPopover==="function")element.setAttribute("popover","manual");
  document.body.append(element); context={element,origin};
  if(element.hasAttribute("popover"))element.showPopover();
  const anchor=origin.getBoundingClientRect();
  const x=event.clientX||anchor.right, y=event.clientY||anchor.bottom;
  element.style.left=Math.max(4,Math.min(x,innerWidth-element.offsetWidth-4))+"px";
  element.style.top=Math.max(4,Math.min(y,innerHeight-element.offsetHeight-4))+"px";
  element.addEventListener("keydown",e=>{
    const items=[...element.querySelectorAll("button:not(:disabled)")],i=items.indexOf(document.activeElement);
    if(["ArrowDown","ArrowUp","Home","End"].includes(e.key)){
      e.preventDefault();items[e.key==="Home"?0:e.key==="End"?items.length-1:(i+(e.key==="ArrowDown"?1:items.length-1))%items.length]?.focus();
    }
  });
  element.querySelector("button")?.focus();
}
function render() {
  const query=search.value.trim().toLocaleLowerCase();
  const rows=visibleRows(query);
  const rowIDs=new Set(rows.map(row=>row.id));
  for(const id of selected)if(!rowIDs.has(id))selected.delete(id);
  const key=JSON.stringify([rows,state.mode,current(),query,state.language,state.collapsed,showingTrash]);
  if (rendered!==key) {
    closeMenu();
    rendered=key;
    const focused=document.activeElement?.closest("[data-project-key]")?.dataset.projectKey;
    const fragment=document.createDocumentFragment();
    for (const row of rows) {
      const item=document.createElement("div"); item.className="ia-tree-row";
      item.dataset.projectKey=row.mode+":"+row.id;
      if(row.mode==="cinemap") item.dataset.externalProject=row.id;
      if(!row.trashed&&row.mode===state.mode&&!current().home&&!current().all&&row.id===current().id) item.classList.add("is-active");
      const button=document.createElement(row.trashed?"label":"button"); button.className="ia-tree-title ia-external-project-title";
      button.title=row.name;
      if(row.trashed) {
        item.classList.add("trash-row");
        button.classList.add("trash-row-label");
        const checkbox=document.createElement("input");
        checkbox.type="checkbox"; checkbox.dataset.trashId=row.id; checkbox.setAttribute("aria-label",row.name);
        checkbox.onchange=()=>{if(checkbox.checked)selected.add(row.id);else selected.delete(row.id);render();};
        button.append(checkbox);
      } else {
        button.type="button"; button.setAttribute("aria-label",row.name+(query?" · "+(row.mode==="canvas"?"Canvas":"Cinemap"):""));
      }
      if(item.classList.contains("is-active"))button.setAttribute("aria-current","page");
      const cover=document.createElement("span"); cover.className="ia-external-project-icon";
      cover.innerHTML='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" aria-hidden="true">'+icons[row.mode]+'</svg>';
      const name=document.createElement("span"); name.className="ia-label ia-external-project-name"; name.textContent=row.name;
      if(!row.trashed)button.append(cover);
      button.append(name);
      if(!state.collapsed) {
        const time=document.createElement("span"); time.className="ia-project-time";
        time.textContent=query&&!row.trashed?(row.mode==="canvas"?"Canvas":"Cinemap"):relativeDate(row.updatedAt); button.append(time);
      }
      if(!row.trashed)button.onclick=()=>navigate("project",row.id,row.mode);
      item.append(button);
      if(!state.collapsed) {
        const more=document.createElement("button"); more.type="button"; more.className="ia-row-menu"; more.textContent="⋯";
        more.setAttribute("aria-label",row.name+" · "+t("more")); more.setAttribute("aria-haspopup","menu"); more.onclick=event=>menu(row,event,more);
        item.append(more); button.oncontextmenu=event=>menu(row,event,button);
      }
      fragment.append(item);
    }
    projects.replaceChildren(fragment);
    if(focused) {
      const row=[...projects.children].find(item=>item.dataset.projectKey===focused);
      (row?.querySelector("[data-trash-id]")??row?.firstElementChild)?.focus();
    }
  }
  if(showingTrash) {
    for(const input of projects.querySelectorAll("[data-trash-id]")) {
      input.checked=selected.has(input.dataset.trashId);
      input.disabled=busy||loading;
    }
    selectTrash.checked=rows.length>0&&selected.size===rows.length;
    selectTrash.indeterminate=selected.size>0&&selected.size<rows.length;
    selectTrash.disabled=busy||loading||!rows.length;
    document.getElementById("trash-selected").textContent=selected.size?countLabel(selected.size):"";
    for(const id of ["restore-trash","purge-trash"])document.getElementById(id).disabled=busy||loading||!selected.size;
  }
  trashTools.hidden=!showingTrash||state.collapsed;
  document.getElementById("project-tools").hidden=showingTrash;
  document.getElementById("project-heading").dataset.copy=showingTrash?"trash":"projects";
  empty.hidden=rows.length>0||state.collapsed;
  empty.textContent=showingTrash&&loading?t("loading"):collections().length?t("noMatches"):t(showingTrash?"trashEmpty":"empty");
  const home=document.querySelector('[data-testid="sidebar-nav-home"]');
  const homeActive=!showingTrash&&!!current().home&&!current().all;
  home.classList.toggle("is-active",homeActive);
  if(homeActive)home.setAttribute("aria-current","page"); else home.removeAttribute("aria-current");
  document.getElementById("return-home").hidden=!!current().home&&!current().all;
  const allProjects=document.getElementById("all-projects");
  if(!showingTrash&&current().all)allProjects.setAttribute("aria-current","page");
  else allProjects.removeAttribute("aria-current");
  for(const kind of ["assets","templates"]) {
    const entry=document.querySelector(`button[data-kind="${kind}"]`);
    entry.classList.toggle("is-active",state.assetEntry===kind);
    entry.setAttribute("aria-expanded",String(state.assetEntry===kind));
  }
  document.getElementById("create-project").hidden=state.collapsed;
  trashButton.classList.toggle("is-active",showingTrash);
  trashButton.setAttribute("aria-pressed",String(showingTrash));
  trashButton.setAttribute("aria-label",t("trash"));
  trashButton.title=t("trash");
  document.querySelectorAll("[data-copy]").forEach(element=>element.textContent=t(element.dataset.copy));
  search.placeholder=t("searchProjects");
  for(const [id,key] of [["all-projects","all"],["create-project","create"]]) {
    const element=document.getElementById(id); element.title=t(key); element.setAttribute("aria-label",t(key));
  }
  document.documentElement.lang=state.language==="en"?"en":"zh-CN";
  document.title=t("projects");
  document.querySelectorAll("[data-collapsed]").forEach(element=>element.dataset.collapsed=String(state.collapsed));
  document.querySelector("aside").dataset.expanded=String(!state.collapsed);
  document.querySelector("aside").setAttribute("aria-label",t("projects"));
  projects.dataset.projectCategory=query?"all":state.mode;
  const message=showingTrash?trashError:state.project.error||"";
  error.textContent=message;error.hidden=!message;
}
async function refresh() {
  if(refreshPromise){refreshAgain=true;return refreshPromise;}
  refreshPromise=(async()=>{
    do {
      refreshAgain=false;
      const teamID=state.teamID;
      const all=[]; let total;
      do {
        const response=await fetch("/api/scenes?offset="+all.length);
        if(!response.ok)throw new Error(t("loadError"));
        const result=await response.json(); all.push(...(result.data??[])); total=result.total??all.length;
        if(!result.data?.length)break;
      }while(all.length<total);
      if(teamID!==state.teamID)continue;
      worlds=all.map(row=>({id:row.id,name:row.name?.trim()||"Cinemap",updatedAt:row.updated_at}));
      render();
    }while(refreshAgain);
  })().catch(e=>{if(!showingTrash){error.textContent=e.message;error.hidden=false;}});
  try{await refreshPromise;}finally{refreshPromise=null;}
}
function navigate(kind,id,mode=state.mode){closeMenu();leaveTrash();render();notify({action:"navigate",kind,id,mode});}
trashButton.onclick=()=>{
  closeMenu();
  if(showingTrash&&!state.collapsed){leaveTrash();render();return;}
  showingTrash=true; selected.clear();
  if(state.collapsed)notify({action:"sidebarCollapse",collapsed:false});
  void updateTrash();
};
selectTrash.onchange=()=>{
  selected.clear();
  if(selectTrash.checked)for(const row of visibleRows())selected.add(row.id);
  render();
};
document.getElementById("restore-trash").onclick=()=>void updateTrash("restore",[...selected]);
document.getElementById("purge-trash").onclick=e=>openPurge([...selected],e.currentTarget);
purging.addEventListener("close",()=>{
  const {returnValue,selection}=purging;
  purging.returnValue=""; purging.selection=null;
  if(returnValue==="purge"&&selection?.mode===state.mode&&showingTrash&&!busy)void updateTrash("purge",selection.ids);
});
for(const button of document.querySelectorAll("[data-kind]"))button.onclick=()=>navigate(button.dataset.kind);
const searchTrigger=document.getElementById("search-trigger"), panel=document.getElementById("project-search");
searchTrigger.onclick=()=>{
  if(state.collapsed)notify({action:"sidebarCollapse",collapsed:false});
  panel.hidden=!panel.hidden; searchTrigger.setAttribute("aria-expanded",String(!panel.hidden));
  if(!panel.hidden)search.focus();else{search.value="";render();}
};
search.oninput=render;
search.onkeydown=e=>{if(e.key==="Escape"){searchTrigger.click();searchTrigger.focus();}};
document.getElementById("create-project").onclick=event=>naming(null,event.currentTarget);
for(const id of ["naming","deleting","resetting"]) document.getElementById(id).addEventListener("close",event=>{
  const dialog=event.target;
  if(dialog.returnValue==="save") {
    const name=document.getElementById("name").value.trim();
    if(name)notify({action:dialog.dataset.mode==="cinemap"?"cinemapProjectAction":"canvasProjectAction",kind:dialog.dataset.projectId?"rename":"create",id:dialog.dataset.projectId,name});
  } else if(dialog.returnValue==="delete")notify({action:dialog.dataset.mode==="cinemap"?"cinemapProjectAction":"canvasProjectAction",kind:"delete",id:dialog.dataset.projectId});
  else if(dialog.returnValue==="reset")notify({action:"cinemapProjectAction",kind:"reset",id:dialog.dataset.projectId});
  if(dialog.origin?.isConnected)dialog.origin.focus();
});
window.addEventListener("pointerdown",event=>{if(context&&!context.element.contains(event.target))closeMenu();});
window.addEventListener("keydown",event=>{if(event.key==="Escape"){const origin=closeMenu();origin?.focus();}});
window.addEventListener("focusin",event=>{if(context&&!context.element.contains(event.target))closeMenu();});
window.addEventListener("resize",closeMenu);
projects.addEventListener("scroll",closeMenu,{passive:true});
window.ClipSlotsCinemapSidebar=Object.freeze({
  update(next) {
    const previous=JSON.stringify(state.project), wasActive=state.active;
    const teamChanged=next.teamID!==state.teamID;
    if(next.mode!==state.mode||teamChanged){leaveTrash();closeMenu();}
    if(teamChanged){worlds=[];search.value="";}
    if(next.collapsed&&!state.collapsed){
      closeMenu();panel.hidden=true;search.value="";searchTrigger.setAttribute("aria-expanded","false");
    }
    if(next.language!==state.language)closeMenu();
    state={...state,...next};
    document.documentElement.classList.toggle("light",!state.dark);
    document.documentElement.style.colorScheme=state.dark?"dark":"light";
    render();
    if(teamChanged||JSON.stringify(state.project)!==previous||(!wasActive&&state.active))void refresh();
  },
  receiveTrash(result) {
    const request=canvasRequests.get(result.requestID);
    canvasRequests.delete(result.requestID); request?.(result);
  },
  inspect(){return {mode:state.mode,collapsed:state.collapsed,query:search.value,worlds:worlds.length,canvas:state.canvasProjects.length,documentID:documentID};}
});
const documentID=crypto.randomUUID();
notify({action:"sidebarReady"});
void refresh();
