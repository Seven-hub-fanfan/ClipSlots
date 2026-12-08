import {createHash} from 'node:crypto';
// A measured local primitive, exposed through the original kit loader.
export function localCube() {
  const positions=[], normals=[];
  const faces=[
    [[1,0,0],[[.25,0,-.25],[.25,.5,-.25],[.25,.5,.25],[.25,0,.25]]],
    [[-1,0,0],[[-.25,0,.25],[-.25,.5,.25],[-.25,.5,-.25],[-.25,0,-.25]]],
    [[0,1,0],[[-.25,.5,-.25],[-.25,.5,.25],[.25,.5,.25],[.25,.5,-.25]]],
    [[0,-1,0],[[-.25,0,.25],[-.25,0,-.25],[.25,0,-.25],[.25,0,.25]]],
    [[0,0,1],[[.25,0,.25],[.25,.5,.25],[-.25,.5,.25],[-.25,0,.25]]],
    [[0,0,-1],[[-.25,0,-.25],[-.25,.5,-.25],[.25,.5,-.25],[.25,0,-.25]]],
  ];
  for(const [normal,points] of faces)for(const i of [0,1,2,0,2,3]){positions.push(...points[i]);normals.push(...normal);}
  const bin=Buffer.concat([Buffer.from(new Float32Array(positions).buffer),Buffer.from(new Float32Array(normals).buffer)]);
  const gltf={asset:{version:'2.0',generator:'ClipFlow local primitive'},scene:0,scenes:[{nodes:[0]}],
    nodes:[{mesh:0}],meshes:[{primitives:[{attributes:{POSITION:0,NORMAL:1},material:0}]}],
    materials:[{pbrMetallicRoughness:{baseColorFactor:[1,1,1,1],metallicFactor:0,roughnessFactor:.75}}],
    buffers:[{byteLength:bin.length}],bufferViews:[{buffer:0,byteOffset:0,byteLength:positions.length*4},
      {buffer:0,byteOffset:positions.length*4,byteLength:normals.length*4}],
    accessors:[{bufferView:0,componentType:5126,count:36,type:'VEC3',min:[-.25,0,-.25],max:[.25,.5,.25]},
      {bufferView:1,componentType:5126,count:36,type:'VEC3'}]};
  let json=Buffer.from(JSON.stringify(gltf));json=Buffer.concat([json,Buffer.alloc((4-json.length%4)%4,32)]);
  const header=Buffer.alloc(20);header.writeUInt32LE(0x46546c67,0);header.writeUInt32LE(2,4);
  header.writeUInt32LE(28+json.length+bin.length,8);header.writeUInt32LE(json.length,12);header.writeUInt32LE(0x4e4f534a,16);
  const chunk=Buffer.alloc(8);chunk.writeUInt32LE(bin.length);chunk.writeUInt32LE(0x004e4942,4);
  const bytes=Buffer.concat([header,json,chunk,bin]),sha256=createHash('sha256').update(bytes).digest('hex');
  const ref='kit:clipflow_cube',file='clipflow-local/cube.glb';
  const card={ref,type:'kit',name:'本机小方块',en:'Local small cube',cls:'props',eras:['any'],dims:[.5,.5,.5],place:'ground',t:'kit/clipflow_cube'};
  return {ref,bytes,path:'/kit-files/'+sha256.slice(0,32)+'.glb',mesh:{sha256,originalKitFile:file},
    item:{ref,type:'kit',card,names:{zh:card.name,en:card.en},kit:{id:'clipflow_cube',name:card.name,en:card.en,
      aliases:['小方块','白色小方块','cube'],category:'本机基础形体',group:'形体',fit:'l',size:.5,w:.5,d:.5,h:.5,tris:12,
      place:'ground',footprint:'rect',stretch:{x:'lock',y:'lock',z:'lock',keep:.3},unit_m:1,
      style:['generic'],world:['core'],scale_class:'small',complexity:'simple',face:'none',align:'none',
      clearance:.1,solid:true,stack_on:[],tags:['cube','local'],status:'pass',file,kit:'local',yaw_fix:0,od:1}}};
}
