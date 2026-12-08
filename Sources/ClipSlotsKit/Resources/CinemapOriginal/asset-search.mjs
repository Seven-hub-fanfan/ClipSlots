// Lexical search over recorded cards, constrained to bundled executable assets.
// This does not claim to reproduce TapNow's private vector search.
import {createHash} from 'node:crypto';
import {gunzipSync} from 'node:zlib';
const fail=message=>Object.assign(new Error(message),{status:400});
const normalize=value=>String(value??'').normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]+/gu,' ').trim();
function expand(card,classes) {
  const result={ref:card.r,type:card.y,name:card.n};
  for(const [short,long]of Object.entries({e:'en',p:'parent',a:'eras',d:'dims',l:'place',t:'t',w:'swatch',z:'zhc',h:'zh',g:'ena'}))
    if(card[short]!=null)result[long]=card[short];
  if(card.c!=null)result.cls=classes[card.c];
  return result;
}
export async function createAssetSearch({read,available,hasMesh,catalogItems}) {
  const original=JSON.parse(gunzipSync(await read('app/engine-baked/939a249ed17e6a5c.gz')));
  const prefix='v/8cf146fc4a/app/';
  const manifest=JSON.parse(await read(prefix+'procgen/kinds/manifest.json'));
  const catalog=JSON.parse(await read(prefix+'catalog.json'));
  const kinds=new Map(),kits=new Map(catalog.map(x=>['kit:'+x.id,x]));
  for(const [file,entries]of Object.entries(manifest.meta)){
    if(manifest.od[file])continue;
    if(!await available(prefix+'procgen/'+(manifest.packs[file]??file)))continue;
    for(const entry of entries)kinds.set('kind:'+entry.id,entry);
  }
  const executable=card=>{
    const kind=kinds.get(card.p??card.r);
    if(card.y==='kind')return !!kind;
    if(card.y==='preset')return !!kind&&kind.presets?.includes(card.r.slice(card.r.indexOf('@')+1));
    if(card.y==='kit'){
      const kit=kits.get(card.r),record=catalogItems.get(card.r);
      return !!kit&&(!kit.od||!!record)&&hasMesh(record?.kit??kit);
    }
    return false;
  };
  const compact=original.cards.filter(executable);
  const cards=compact.map(card=>expand(card,original.classes));
  const byRef=new Map(cards.map(c=>[c.ref,c]));
  const refsHash=createHash('sha256').update(cards.map(c=>c.ref).join('\n')).digest('hex').slice(0,16);
  const index={...original,cards:compact,refsHash,built:original.built+':local:'+refsHash,
    counts:Object.fromEntries(['kind','preset','kit'].map(type=>[type,cards.filter(c=>c.type===type).length]))};
  const searchable=cards.map(card=>{
    const kit=kits.get(card.ref),parent=byRef.get(card.parent);
    return {card,names:[card.name,card.en,...card.zh??[],...card.ena??[],...kit?.aliases??[]].map(normalize).filter(Boolean),
      context:normalize([parent?.name,parent?.en,card.cls,...kit?.tags??[]].filter(Boolean).join(' '))};
  });
  const scopeMatches=(c,scope)=>{
    if(Array.isArray(scope))return scope.includes(c.type);
    if(!scope||scope==='all'||scope==='objects')return true;
    if(scope==='procedural')return c.type==='kind'||c.type==='preset';
    if(scope==='kit')return c.type==='kit';
    if(scope==='ground')return c.place==='ground'||byRef.get(c.parent)?.place==='ground';
    return false;
  };
  function search(q,opts={}) {
    if(typeof q!=='string'||q.length>1000||!opts||typeof opts!=='object'||Array.isArray(opts))throw fail('搜索参数无效。');
    const start=performance.now(),query=normalize(q),terms=query.split(/\s+/).filter(Boolean);
    const filters=opts.filters??{};
    if(!filters||typeof filters!=='object'||Array.isArray(filters))throw fail('搜索筛选无效。');
    const filterKeys=new Set(['cls','class','type','place','era','eraPrefer']);
    const supported=Object.keys(filters).every(k=>filterKeys.has(k));
    const equals=(actual,wanted)=>wanted==null||(Array.isArray(wanted)?wanted.includes(actual):actual===wanted);
    const items=[];
    if(query&&supported)for(const entry of searchable){
      const c=entry.card;
      if(!scopeMatches(c,opts.scope)||!equals(c.cls,filters.cls??filters.class)
          ||!equals(c.type,filters.type)||!equals(c.place??byRef.get(c.parent)?.place,filters.place)
          ||filters.era&&!(c.eras??byRef.get(c.parent)?.eras??[]).some(e=>e==='any'||e===filters.era))continue;
      let score=0,why='';
      if(q===c.ref||entry.names.includes(query)){score=.98;why='名称精确匹配';}
      else if(entry.names.some(n=>n.includes(query))){score=.76;why='名称包含查询';}
      else if(terms.length>1&&terms.every(t=>entry.names.some(n=>n.includes(t)))){score=.69;why='名称词项匹配';}
      else if(query.length>=2&&entry.context.includes(query)){score=.4;why='分类或上级名称匹配';}
      if(!score)continue;
      const era=opts.eraPrefer??filters.eraPrefer;
      if(era&&c.eras?.length&&!c.eras.includes(era)&&!c.eras.includes('any'))score*=.8;
      items.push({...c,score,why});
    }
    items.sort((a,b)=>b.score-a.score||a.ref.localeCompare(b.ref));
    const k=Number.isFinite(+opts.k)?Math.max(1,Math.min(60,Math.round(+opts.k))):12;
    const top=items.slice(0,k),best=top[0]?.score??0;
    return {query:q,items:top,terms,confidence:best>=.98&&(top[1]?.score??0)<.98?'high':best>=.69?'medium':'low',
      ms:Math.round(performance.now()-start),tier:'fast',slow:'skipped'};
  }
  return {
    index,version:{built:index.built},refs:cards.map(c=>c.ref),
    cards(body) {
      if(!Array.isArray(body.refs)||body.refs.length>40||body.refs.some(r=>typeof r!=='string'))throw fail('资源卡片查询无效。');
      return {cards:Object.fromEntries(body.refs.filter(r=>byRef.has(r)).map(r=>[r,byRef.get(r)]))};
    },
    fast(body) {
      if(!Array.isArray(body.items)||body.items.length>24)throw fail('资源搜索批量参数无效。');
      const items=[...body.items];
      if(body.expand)items.push({q:body.expand.q,opts:body.expand.opts??{}});
      return {results:items.map(item=>{
        if(!item||typeof item!=='object')throw fail('搜索条目无效。');
        const opts=item.opts??{};return {q:item.q,opts,r:search(item.q,opts)};
      })};
    },
    search(body){return {r:search(body.q,body.opts??{})};},
  };
}
