/**
 * Local adapter for the original interior/set contract. Architectural reference
 * plans and furniture come from recorded original responses, not private APIs.
 * Furniture keeps its measured dimensions and is fitted again after resizing.
 */
import {readFile} from 'node:fs/promises';
import {gunzipSync} from 'node:zlib';
const round = n => Math.round(n * 1000) / 1000;
const clamp = (n, lo, hi) => Math.max(lo, Math.min(hi, n));
const number = (n, fallback) => Number.isFinite(Number(n)) && n != null ? Number(n) : fallback;
const references = {
  office: 'office_floor', cafe: 'cafe_back', restaurant: 'restaurant',
  home: 'apt_2b1l', hotel: 'hotel_corridor', school: 'school_corridor',
  clinic: 'ward_area', shop: 'store_back', gym: 'studio',
};
export async function createInteriorService(root, manifest) {
  const plans = new Map();
  for (const row of manifest.filter(x => x.path?.includes('engine-baked/') && x.path.endsWith('.gz'))) {
    const bytes = gunzipSync(await readFile(new URL(row.relative, root)));
    if (bytes[0] !== 123) continue; // CBW1 is the original binary mesh cache.
    const value = JSON.parse(bytes);
    if (value.real?.spaces && value.layouts && value.def?.template) plans.set(value.def.template, value);
  }
  // Some baked responses are indexed as static files rather than manifest URLs.
  if (!plans.size) {
    const index = JSON.parse(await readFile(new URL('v/8cf146fc4a/app/engine-baked/index.json', root)));
    for (const filename of new Set(Object.values(index).filter(x => typeof x === 'string'))) {
      const value = JSON.parse(gunzipSync(await readFile(new URL(filename.replace(/^\//, ''), root))));
      if (value.real?.spaces && value.layouts && value.def?.template) plans.set(value.def.template, value);
    }
  }
  if (!plans.has('office_floor')) throw new Error('Original interior references are incomplete.');
  function plan(body) {
    const type = Object.hasOwn(references, body.btype) ? body.btype : 'home';
    const source = plans.get(references[type]) ?? plans.get('apt_2b1l');
    const w = clamp(number(body.w, source.real.w), 3, 60);
    const d = clamp(number(body.d, source.real.d), 3, 60);
    const h = clamp(number(body.h, 3.2), 2.8, 4.2);
    const doorSide = ['n','e','s','w'].includes(body.doorSide) ? body.doorSide : 's';
    const length = ['n','s'].includes(doorSide) ? w : d;
    const doors = (Array.isArray(body.doorAt) ? body.doorAt : [number(body.doorAt, 0)])
      .filter(Number.isFinite).slice(0, 8).map(x => round(clamp(x, -length/2 + .7, length/2 - .7)));
    return {...structuredClone(source.def), w, d, h, type,
      name: String(body.name || source.def.name).slice(0, 200),
      name_en: body.name_en ?? source.def.name_en, era: body.era ?? null,
      seed: body.seed ?? 1, doorSide, doorAt: doors.length ? doors : [0],
      cells: [], localInterior: 1, template: source.def.template};
  }
  function set(body) {
    let def = body.def;
    if (!def) {
      const key = String(body.id ?? '').replace(/^set:/, '');
      const source = plans.get(key);
      if (!source) throw Object.assign(new Error('本机没有这个内景模板。'), {status: 422});
      const size = clamp(number(body.params?.size, 1), .3, 3);
      def = plan({...source.def, btype: source.def.type, w: source.real.w * size, d: source.real.d * size});
      def.template = key;
    }
    const source = plans.get(def.template);
    if (!source) throw Object.assign(new Error('内景平面缺少本机模板。'), {status: 422});
    def = {...def, w:clamp(number(def.w, 12),3,60), d:clamp(number(def.d,10),3,60),
      h:clamp(number(def.h,3.2),2.8,4.2)};
    const sx = def.w/source.real.w, sz = def.d/source.real.d;
    // Small footprints get one usable furnished room instead of tiny corridors.
    const entranceX = source.real.outsideDoor?.p?.[0] * sx;
    const single = Math.min(sx, sz) < .8 || def.doorSide !== 's'
      || def.doorAt?.length !== 1 || Math.abs(def.doorAt[0] - entranceX) > .1
      || source.real.shells.some(sh => sh.p.w*sx > 14 || sh.p.d*sz > 14);
    const real = single ? oneRoom(def) : resizeArchitecture(source.real, def, sx, sz);
    const layouts = {};
    for (const space of real.spaces) {
      let candidates = single
        ? source.real.spaces.filter(s => s.type === def.type || /office|living|bedroom|cafe|dining|shop|class/.test(s.type))
            .flatMap(s => source.layouts[s.id]?.items ?? [])
        : source.layouts[space.id]?.items ?? [];
      if (single && !candidates.length) candidates = Object.values(source.layouts).flatMap(x=>x.items??[]);
      layouts[space.id] = {items: body.furnish === false ? [] : fitFurniture(candidates, space, single ? 1 : sx, single ? 1 : sz),
        notes: [], era: body.era ?? def.era ?? 'modern', eraFrom:'building', type:space.type, via:'local-reference'};
    }
    return {def, real, layouts, kinds:[...new Set(Object.values(layouts).flatMap(x=>x.items.map(i=>i.kind)))],
      eraCtx:{said:body.era ?? def.era ?? null,memoryEra:body.memoryEra ?? null,ground:body.ground ?? null},
      names:real.spaces.map(x=>({id:x.id,name:x.name,name_en:x.name_en}))};
  }
  return {
    plan, set, templates:[...plans.keys()],
    piece(body) {
      const space=body.space,kind=String(body.ref??'').replace(/^kind:/,'').split('@')[0];
      if(!space||!(space.w>0&&space.w<=60&&space.d>0&&space.d<=60))throw Object.assign(new Error('房间尺寸无效。'),{status:400});
      const reference=[...plans.values()].flatMap(x=>Object.values(x.layouts).flatMap(y=>y.items??[]))
        .find(x=>x.kind===kind&&x.mount==='floor'&&!(x.y>.2||x.lift>.2));
      if(!reference)return {item:null,reason:'missing'};
      const item=structuredClone(reference);
      if(Array.isArray(body.focus)&&body.focus.every(Number.isFinite)){item.x=body.focus[0];item.z=body.focus[1];}
      const existing=(body.existing??[]).filter(x=>x.place==='ground'&&!x.soft).slice(0,500)
        .map(x=>({x:x.cx,z:x.cz,...bounds({face:x.face,dims:{w:x.w,d:x.d}})}));
      return {item:fitFurniture([item],space,1,1,existing)[0]??null,reason:'full'};
    },
    furnish(body) {
      const space = body.space, type = body.opts?.type ?? space?.type ?? 'home';
      if (!space || !(space.w > 0 && space.d > 0)) throw Object.assign(new Error('房间尺寸无效。'), {status:400});
      const result = set({def:plan({btype:type,w:space.w,d:space.d,h:body.opts?.h}), furnish:true});
      return {out:{...Object.values(result.layouts)[0], type}, names:body.names ?? []};
    },
    roomTemplate(body) {
      const type = body.type ?? 'home';
      const source = plans.get(references[type]) ?? plans.get('apt_2b1l');
      const items = source.real.spaces.filter(x=>x.type===type).flatMap(x=>source.layouts[x.id]?.items ?? []);
      const refs = [...new Set(items.filter(x=>x.mount==='floor').map(x=>'kind:'+x.kind))].slice(0,8);
      return {tpl:{id:'local-'+type,passage:.8,slots:refs.map(ref=>({role:'wall',items:[ref]}))}};
    },
  };
}
function oneRoom(def) {
  const {w,d,h,doorSide} = def, t=.15;
  // The original in_room geometry normalizer clamps each clear span to 14 m.
  // Subdivide larger footprints instead of leaving the entry camera outside
  // a silently clamped mesh. All neighboring rooms share open, aligned doors.
  let nx=Math.ceil(w/14),nz=Math.ceil(d/14);
  const horizontal=['n','s'].includes(doorSide),doorAt=def.doorAt?.[0]??0;
  const nearSeam=(span,count)=>count>1&&Array.from({length:count-1},(_,i)=>-span/2+span*(i+1)/count)
    .some(x=>Math.abs(x-doorAt)<.9);
  if(horizontal&&nearSeam(w,nx))nx++;
  if(!horizontal&&nearSeam(d,nz))nz++;
  const cw=w/nx,cd=d/nz,iw=cw-2*t,id=cd-2*t;
  const cells=Array.from({length:nx*nz},(_,k)=>{
    const i=k%nx,j=Math.floor(k/nx);
    return {i,j,k,cx:-w/2+cw*(i+.5),cz:-d/2+cd*(j+.5),ops:[],apertures:[]};
  });
  const edge=cells.filter(c=>doorSide==='n'?c.j===0:doorSide==='s'?c.j===nz-1:doorSide==='e'?c.i===nx-1:c.i===0);
  const main=edge.reduce((a,b)=>Math.abs((horizontal?a.cx:a.cz)-doorAt)<=Math.abs((horizontal?b.cx:b.cz)-doorAt)?a:b);
  for(const cell of cells)cell.name=cell===main?'main':'room-'+cell.k;
  const doors=[];
  const opening=(cell,side,p,outside=false)=>{
    const at=side==='n'?p[0]-(cell.cx-iw/2):side==='s'?cell.cx+iw/2-p[0]
      :side==='e'?p[1]-(cell.cz-id/2):cell.cz+id/2-p[1];
    cell.ops.push({wall:side,a0:round(at-.6),a1:round(at+.6),type:'door',outside,w:1.2});
    cell.apertures.push({wall:side,at:round(at),w:1.2,h:2.2,type:'door',style:'double',open:1,panel:'panel'});
  };
  for(const cell of cells)for(const [di,dj,side,opposite] of [[1,0,'e','w'],[0,1,'s','n']]){
    const other=cells.find(c=>c.i===cell.i+di&&c.j===cell.j+dj);
    if(!other)continue;
    const p=[round((cell.cx+other.cx)/2),round((cell.cz+other.cz)/2)];
    opening(cell,side,p);opening(other,opposite,p);
    doors.push({id:'join-'+cell.k+'-'+other.k,a:cell.name,b:other.name,p,w:1.2,kind:'inside'});
  }
  const offset=clamp(doorAt,horizontal?main.cx-iw/2+.7:main.cz-id/2+.7,
    horizontal?main.cx+iw/2-.7:main.cz+id/2-.7);
  const p=doorSide==='n'?[offset,-d/2+t]:doorSide==='s'?[offset,d/2-t]
    :doorSide==='e'?[w/2-t,offset]:[-w/2+t,offset];
  opening(main,doorSide,p,true);
  const normal = doorSide==='n' ? [0,-1] : doorSide==='s' ? [0,1] : doorSide==='e' ? [1,0] : [-1,0];
  doors.push({id:'entry',a:'main',b:null,p,w:1.2,kind:'outside',outside:true,wall:doorSide});
  return {w,d,h,t,tp:.1,floorMat:def.floorMat??'plain',floorY:.1,
    shells:cells.map(c=>({id:'sh'+c.k,i:c.i,j:c.j,line:[c.cx-cw/2,c.cz-cd/2,c.cx+cw/2,c.cz+cd/2],
      rect:[c.cx-iw/2,c.cz-id/2,c.cx+iw/2,c.cz+id/2],center:[c.cx,c.cz],apertures:c.apertures,
      p:{shape:'rect',w:iw,d:id,h,t,floor:true,floorMat:def.floorMat??'plain',ceiling:false,skirting:true,
        fill:true,cutH:.12,apertures:c.apertures,cut:[],detail:'std'}})),partitions:[],
    spaces:cells.map(c=>({id:c.name,name:c===main?def.name:def.name+' '+(c.k+1),name_en:def.name_en,
      type:def.type,use:null,era:def.era,buildingEra:def.era,tplRoom:null,furnish:{type:def.type,density:1},
      piece:c.name,shell:c.k,cell:[c.cx-cw/2,c.cz-cd/2,c.cx+cw/2,c.cz+cd/2],
      rect:[c.cx-iw/2,c.cz-id/2,c.cx+iw/2,c.cz+id/2],w:iw,d:id,cx:c.cx,cz:c.cz,
      walls:Object.fromEntries(['n','e','s','w'].map(side=>{
        const len=['n','s'].includes(side)?iw:id;
        return [side,{len,segs:[{a0:0,a1:len,kind:'ext'}],ops:c.ops.filter(x=>x.wall===side)}];
      })),ext:['n','e','s','w'],connected:true})),
    doors,entry:{space:'main',p:[p[0]-normal[0]*1.1,1.7,p[1]-normal[1]*1.1],look:[main.cx,1.4,main.cz]},
    outsideDoor:{p,n:normal,w:1.2,space:'main'},order:[main.name,...cells.filter(c=>c!==main).map(c=>c.name)],notes:[]};
}
function resizeArchitecture(input, def, sx, sz) {
  const r=structuredClone(input), pt=p=>[round(p[0]*sx),round(p[1]*sz)];
  const rect=p=>[round(p[0]*sx),round(p[1]*sz),round(p[2]*sx),round(p[3]*sz)];
  r.w=def.w;r.d=def.d;r.h=def.h;
  for(const sh of r.shells) {
    sh.center=pt(sh.center);sh.line=rect(sh.line);sh.rect=rect(sh.rect);
    sh.p.w=round(sh.p.w*sx);sh.p.d=round(sh.p.d*sz);sh.p.h=def.h;
    for(const ap of sh.apertures ?? []) {
      const scale=['n','s'].includes(ap.wall)?sx:sz;
      ap.at=round(ap.at*scale);ap.w=round(clamp(ap.w*scale,.8,Math.max(.8,(['n','s'].includes(ap.wall)?sh.p.w:sh.p.d)-.3)));
      ap.h=Math.min(ap.h,def.h-.3);
    }
    sh.p.apertures=structuredClone(sh.apertures);
  }
  for(const p of r.partitions) {
    p.center=pt(p.center);const scale=p.axis==='z'?sx:sz, across=p.axis==='z'?sz:sx;
    p.c=round(p.c*across);p.s0=round(p.s0*scale);p.s1=round(p.s1*scale);
    p.p.len=round(p.p.len*scale);p.p.h=def.h;p.p.doorAt=round(p.p.doorAt*scale);
    p.p.doorW=round(clamp(p.p.doorW*scale,.8,p.p.len-.15));
  }
  for(const s of r.spaces) {
    s.cell=rect(s.cell);s.rect=rect(s.rect);s.w=round(s.w*sx);s.d=round(s.d*sz);
    s.cx=round(s.cx*sx);s.cz=round(s.cz*sz);s.buildingEra=def.era;s.era=def.era;
    for(const [side,wall] of Object.entries(s.walls)) {
      const scale=['n','s'].includes(side)?sx:sz;wall.len=round(wall.len*scale);
      for(const segment of [...wall.segs,...wall.ops]) {segment.a0=round(segment.a0*scale);segment.a1=round(segment.a1*scale);}
    }
  }
  for(const d of r.doors) {d.p=pt(d.p);if(d.w)d.w=round(d.w*(['n','s'].includes(d.wall)?sx:sz));}
  const pose=p=>[round(p[0]*sx),p[1],round(p[2]*sz)];
  if(r.entry?.p)r.entry.p=pose(r.entry.p);
  if(r.entry?.look)r.entry.look=pose(r.entry.look);
  if(r.outsideDoor?.p)r.outsideDoor.p=pt(r.outsideDoor.p);
  return r;
}
function bounds(item) {
  const a=(item.face??0)*Math.PI/180, w=number(item.dims?.w,number(item.p?.w,.6)), d=number(item.dims?.d,number(item.p?.d,.6));
  return {w:Math.abs(Math.cos(a))*w+Math.abs(Math.sin(a))*d,
    d:Math.abs(Math.sin(a))*w+Math.abs(Math.cos(a))*d};
}
export function fitFurniture(input, space, sx=1, sz=1, fixed=[]) {
  const placed=[], occupied=[...fixed], doors=Object.entries(space.walls??{}).flatMap(([wall,data])=>
    (data.ops??[]).filter(x=>x.type==='door'||x.type==='open').map(x=>({wall,at:(x.a0+x.a1)/2})));
  const dedup=new Set();
  for(const original of input.slice(0,500)) {
    // Wall and hanging details need a valid original wall pose. Floor furniture
    // is sufficient to restore a useful room, and retains natural dimensions.
    if(original.mount!=='floor' || original.y > .2 || original.lift > .2) continue;
    const item=structuredClone(original), b=bounds(item);
    if(b.w>space.w-.2 || b.d>space.d-.2) continue;
    const signature=JSON.stringify([item.kind,item.p,item.x,item.z]);
    if(dedup.has(signature))continue;dedup.add(signature);
    const px=clamp(number(item.x,0)*sx,-space.w/2+b.w/2+.1,space.w/2-b.w/2-.1);
    const pz=clamp(number(item.z,0)*sz,-space.d/2+b.d/2+.1,space.d/2-b.d/2-.1);
    const candidates=[[px,pz]];
    for(let x=-space.w/2+b.w/2+.15;x<=space.w/2-b.w/2-.1;x+=.5)
      for(let z=-space.d/2+b.d/2+.15;z<=space.d/2-b.d/2-.1;z+=.5)candidates.push([x,z]);
    candidates.sort((a,c)=>Math.hypot(a[0]-px,a[1]-pz)-Math.hypot(c[0]-px,c[1]-pz));
    const point=candidates.find(([x,z])=>!occupied.some(o=>Math.abs(x-o.x)<(b.w+o.w)/2+.03&&Math.abs(z-o.z)<(b.d+o.d)/2+.03)
      && !doors.some(d=>{
        const dx=d.wall==='n'?d.at-space.w/2:d.wall==='s'?space.w/2-d.at:d.wall==='e'?space.w/2:-space.w/2;
        const dz=d.wall==='n'?-space.d/2:d.wall==='s'?space.d/2:d.wall==='e'?d.at-space.d/2:space.d/2-d.at;
        return Math.abs(x-dx)<b.w/2+.7 && Math.abs(z-dz)<b.d/2+.7;
      }));
    if(!point)continue;
    item.x=round(point[0]);item.z=round(point[1]);placed.push(item);occupied.push({x:item.x,z:item.z,...b});
    if(placed.length>=120)break;
  }
  return placed;
}
