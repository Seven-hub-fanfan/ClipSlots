// Host-reviewed parameter contracts. The pinned client exposes names, not JSON
// schemas; never label these as schemas supplied by the original server.
const object=properties=>({type:'object',properties,additionalProperties:false});
const string={type:'string'},number={type:'number'},ids={type:'array',items:string,maxItems:100};
const boolean={type:'boolean'},integer={type:'integer',minimum:0};
const point={type:'array',items:number,minItems:2,maxItems:2};
const label={type:'string',maxLength:80};
const duration={type:'number',minimum:0,maximum:120};
const required=(schema,...fields)=>({...schema,required:fields});
const sequence=(items,maxItems,minItems=1)=>({type:'array',items,maxItems,minItems});
const action=required(object({
  to:point, go:{type:'string',enum:['walk','run']}, hold:{type:'number',minimum:0,maximum:30},
}),'to');
const actor=required(object({id:label,name:label,at:point,actions:sequence(action,12)}),'id','at');
const cameraSize={type:'string',enum:['wide','medium','close']};
const editorIndex={type:'integer',minimum:1,maximum:100};
const cameraRef={anyOf:[label,editorIndex]};
const shooting={
  list:object({}),
  techniques:object({}),
  make:required(object({subject:{anyOf:[string,point]},technique:string,name:label,
    dur:{type:'number',minimum:1,maximum:30}}),'subject','technique'),
};
const shootSchemas=Object.entries(shooting).map(([op,schema])=>required(object({
  op:{type:'string',enum:[op]},...schema.properties,
}),'op',...(schema.required??[])));
export const sceneTools={
  describe_scene:['Describe the current scene before making changes. Use scope:"world" for the whole world.',object({scope:string,limit:{type:'integer',minimum:1,maximum:200},since:integer,spots:boolean})],
  query_objects:['Find existing objects and use returned IDs for edits. kinds is an array. ref only names editor selections, not object IDs. scope:"world" searches the entire world.',object({name:string,
    ref:{type:'string',enum:['selection','here','picks','region','last_batch','task']},kinds:ids,
    category:ids,scope:string,limit:{type:'integer',minimum:1,maximum:300},offset:integer,
    sort:{type:'string',enum:['near','far','size','height','x','z']},
    owner:{type:'string',enum:['user','agent','any']},ids_only:boolean,visible:boolean})],
  add_object:['Add one known original kind or catalog ref at x,z in metres. A local cube is kit:clipflow_cube.',object({kind:string,x:number,z:number,params:{type:'object'}})],
  update_object:['Edit existing object IDs, position, rotation, scale, or tint.',object({id:string,ids,x:number,z:number,
    rotation_deg:number,rotate_by_deg:number,scale:{type:'number',minimum:0.2,maximum:5},
    size:object({w:number,d:number,h:number}),lift:number,on:string,defy:boolean,snap:boolean,name:string,
    tint:string,params:{type:'object'},move_by:{type:'array',items:number,minItems:2,maxItems:2}})],
  remove_object:['Remove only objects explicitly requested by the user.',object({ids})],
  place:['Place an original room/set or catalog ref, using where.at for position.',object({asset:string,count:{type:'integer',minimum:1,maximum:20},
    params:{type:'object'},where:object({at:{type:'array',items:number,minItems:2,maxItems:2}})})],
  interior_state:['Inspect current interior.',object({})],
  interior_build:['Enter a building using its existing ID, or place a known interior template.',object({template:string,building:string})],
  interior_furnish:['Furnish an existing interior room.',object({space:string,type:string})],
  find_assets:['Search the locally available asset catalog. Use a returned ref with place or add_object.',
    object({query:string,k:{type:'integer',minimum:1,maximum:20}})],
  block_state:['Read cast and movement tracks for the current film scene before planning a change.',object({})],
  block_plan:['Add or update multiple actors in the current film scene. Use existing actor IDs for edits; each route is a list of [x,z] movement targets. Keep mode "patch".',
    required(object({mode:{type:'string',enum:['patch']},people:sequence(actor,8),stay:boolean}),'mode','people')],
  scene:['List, create, or select film scenes. Each scene has its own actors, cameras and cuts.',
    required(object({do:{type:'string',enum:['list','new','select']},name:label,id:label,n:editorIndex}),'do')],
  cam_add:['Add a camera for an actor from block_state. Use their actor ID, a shot size and focal length in mm.',
    required(object({who:cameraRef,name:label,size:cameraSize,mm:{type:'number',minimum:8,maximum:300}}),'who')],
  cam_state:['Read cameras and cut state for the current film scene. Use returned camera identifiers when cutting.',
    object({cam:cameraRef,t0:duration,t1:duration})],
  cut:['Timeline: use set with an ordered list of camera IDs and start times in seconds, show to inspect edits, play to preview, stop to end playback.',
    required(object({op:{type:'string',enum:['set','show','play','stop']},
      list:sequence(required(object({cam:cameraRef,t:duration}),'cam','t'),30),name:label,t:duration}),'op')],
  shoot:['For standalone shots use list/techniques/make and an exact technique ID. For multi-camera work use scene, cam_add, cam_state, and cut.',
    {type:'object',anyOf:shootSchemas}],
};
for(const [name,fields] of Object.entries({add_object:['kind','x','z'],remove_object:['ids'],place:['asset'],interior_furnish:['space'],find_assets:['query']}))
  sceneTools[name][1].required=fields;
export const readTools=new Set(['describe_scene','query_objects','interior_state','find_assets','block_state','cam_state']);
export function validate(value,schema) {
  if(schema.anyOf)return schema.anyOf.some(option=>validate(value,option));
  if(schema.enum&&!schema.enum.includes(value))return false;
  if(schema.type==='boolean')return typeof value==='boolean';
  if(schema.type==='object') {
    if(!value||typeof value!=='object'||Array.isArray(value))return false;
    if(schema.additionalProperties===false&&Object.keys(value).some(k=>!Object.hasOwn(schema.properties,k)))return false;
    return (schema.required??[]).every(k=>Object.hasOwn(value,k))
      &&Object.entries(value).every(([k,v])=>!schema.properties?.[k]||validate(v,schema.properties[k]));
  }
  if(schema.type==='array')return Array.isArray(value)&&value.length>=(schema.minItems??0)
    &&value.length<=(schema.maxItems??100)&&value.every(v=>validate(v,schema.items));
  if(schema.type==='string')return typeof value==='string'&&value.length<=(schema.maxLength??4096);
  return Number.isFinite(value)&&(schema.type!=='integer'||Number.isInteger(value))
    &&value>=(schema.minimum??-1e6)&&value<=(schema.maximum??1e6);
}
export function toolProblem(name,args) {
  if(!Object.hasOwn(sceneTools,name))return '本机尚未开放该场景工具。';
  if(!validate(args,sceneTools[name][1]))return '场景工具参数缺失、类型错误或包含未知字段。';
  if(name==='update_object'&&!args.id&&!args.ids?.length)return '修改操作缺少真实对象 ID。';
  if(name==='interior_build'&&!args.template&&!args.building)return '内景操作缺少建筑 ID 或模板。';
  if(name==='find_assets'&&!args.query.trim())return '请填写要搜索的素材名称。';
  if(name==='block_plan') {
    const ids=args.people.map(row=>row.id.trim());
    if(ids.some(id=>!id)||new Set(ids).size!==ids.length)return '走位中的角色编号必须非空且不重复。';
  }
  if(name==='shoot'&&args.op==='make'&&(!args.technique.trim()||!args.subject))return '创建镜头需要原版拍法 ID 和拍摄对象。';
  if(name==='scene'&&args.do==='select'&&!args.id?.trim()&&!args.n)return '请选择要切换的场次。';
  if(name==='cam_add'&&typeof args.who==='string'&&!args.who.trim())return '请选择机位拍摄的角色。';
  if(name==='cut'&&args.op==='set'&&(!args.list?.length||args.list[0].t!==0||
      args.list.some((row,i)=>i>0&&row.t<=args.list[i-1].t)))
    return '剪辑需从 0 秒开始，切换时间必须递增。';
  if(name==='cut'&&args.op!=='set'&&args.list)return '仅创建剪辑时需要提供切点。';
  return null;
}
