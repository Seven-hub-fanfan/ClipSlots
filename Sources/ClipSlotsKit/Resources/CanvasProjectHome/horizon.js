import{c as W,d as Rt,s as _t,e as Dt,f as kt,g as Ft}from"./horizon-turn.js";
const St=()=>({debug(){},info(){},error(...args){console.error(...args)},warn(...args){console.warn(...args)}});
const ut=()=>document.documentElement.classList.contains("light")?"light":"dark";
const Ct=()=>()=>{};
const vt=(fn)=>fn();
const w={white:"#ffffff",black:"#000000",n000:"#ffffff",n025:"#fafafa",n050:"#f2f2f2",n100:"#eaeaea",n150:"#e2e2e2",n200:"#dadada",n800:"#363636",n900:"#262626",n950:"#1e1e1e",n975:"#171717",n990:"#0e0e0e"};
const Mt=/swiftshader|llvmpipe|softpipe|software|basic render|microsoft basic/i,Pt=/nvidia|geforce|rtx|gtx|quadro|tesla|radeon\s*pro|radeon\s*rx|rx\s*[0-9]|arc\s*a[0-9]/i,zt=/intel|iris|uhd|hd graphics|radeon graphics|vega|apple\s*m[0-9]|adreno|mali|powervr|apple gpu/i,Ot=14e4,It=7e4,Nt=7,Bt=5;function Wt(n){const t=String(n||"");return Pt.test(t)?"discrete":zt.test(t)?"integrated":"unknown"}function qt(n){try{const t=n.getExtension("WEBGL_debug_renderer_info"),e=String(n.getParameter(t?t.UNMASKED_RENDERER_WEBGL:n.RENDERER)||"");return Wt(e)==="integrated"}catch{return!1}}function xt(n,t={}){const e=n.getContext("webgl2",{...t,failIfMajorPerformanceCaveat:!0});if(!e)return null;const i=e.getExtension("WEBGL_debug_renderer_info");return Mt.test(String(e.getParameter(i?i.UNMASKED_RENDERER_WEBGL:e.RENDERER)||""))?(e.getExtension("WEBGL_lose_context")?.loseContext(),null):e}let P=null;function Gt(){if(P!==null)return P;try{const n=xt(document.createElement("canvas"));P=!!n,n?.getExtension("WEBGL_lose_context")?.loseContext()}catch{P=!1}return P}function Ut(n,{pixels:t=14e4,minScale:e=.5,gpuMs:i=7,frameMs:s=1e3/30,onChange:r=()=>{}}={}){const a=n.getExtension("EXT_disjoint_timer_query_webgl2");let o=1,c=1,h=!1,v=null,p=!1,d=0,y=0,g=0,E=0,m=0,u=0;const A=()=>{d=y=g=E=m=0},L=x=>{const T=Math.min(1,Math.max(c*e,x));return Math.abs(T-o)<.01?!1:(o=T,A(),r(o,h),!0)},b=()=>{h=!0,r(o,h)},_=()=>{if(!v||!n.getQueryParameter(v,n.QUERY_RESULT_AVAILABLE))return;const x=n.getQueryParameter(v,n.QUERY_RESULT)/1e6;n.deleteQuery(v),v=null,!(a&&n.getParameter(a.GPU_DISJOINT_EXT))&&(d=y?d+(x-d)*.25:x,y++)},S=(x,T)=>{const f=u?x-u:0;if(u=x,f&&T&&++E>=3&&(g=g?g+(f-g)*.15:f,m=g>s*4?m+6:!a&&g>s*1.5?m+1:Math.max(0,m-1),m>18)){L(o*.7)||b();return}!a||y<(d>i*4?2:6)||(d>i*1.3?!L(o*Math.max(.5,Math.sqrt(i/d)))&&d>i*2.3&&b():d<i*.5&&y>30&&L(o*1.12))};return{get scale(){return o},get still(){return h},get atFloor(){return h||o<=c*e*1.05},resize(x,T){const f=Math.min(1,Math.sqrt(t/Math.max(1,x*T)));return o=Math.min(1,Math.max(f*e,o*f/c)),c=f,o},begin(){a&&_(),p=!!a&&!v,p&&a&&(v=n.createQuery(),n.beginQuery(a.TIME_ELAPSED_EXT,v))},end(x,T=!0){p&&a&&(n.endQuery(a.TIME_ELAPSED_EXT),p=!1),S(x,T)},pause(){u=0}}}const tt={name:"valley",glsl:()=>vt(()=>import("./horizon-scenes-valley-DSY_l4Pp.js"),[]).then(n=>n.VALLEY_GLSL),poster:"/onboarding/canvas-home/poster-valley.png",camH:.55,sway:0,ramp:["#0E3723","#1E5641","#367A63","#66A08B","#A6CABC","#DAE8E2",w.n025],water:["#08393B","#0E5552","#1A766C","#3B9A8B","#84C2B4","#CBE5DD",w.n025],uniforms:{uFloor:1,uGround:1,uRim:2,uTZ:1,uRing:[300,250,180,1]},intUniforms:{uNC:0}},Ht={...tt,name:"valley-night",glsl:()=>vt(()=>import("./horizon-scenes-valley-night-BcMPhWlI.js"),[]).then(n=>n.VALLEY_NIGHT_GLSL),poster:"/onboarding/canvas-home/poster-valley-night.png",ramp:["#040A0A","#091615","#0F2322","#16312F","#22443F","#466A63","#DDE9E6"],water:["#030A0D","#081619","#0D2328","#143136","#1F444B","#41686F","#DAE7E8"],uniforms:{...tt.uniforms,uNight:1}},wt=`
float stripZ(float f, float z){ return smoothstep(f, f + 5., z) * smoothstep(9., 4., z); }
float glowAt(vec3 q){                                                           // 四道光带的体积光（展开写，不循环套循环）
  float a = stripZ(-39.5, q.z), b = stripZ(-24.5, q.z);
  return (exp(-length(vec2(max(abs(q.x + 7.4) - .15, 0.), q.y)) * 3.) * a + exp(-length(vec2(max(abs(q.x + 2.5) - .15, 0.), q.y)) * 3.) * b
        + exp(-length(vec2(max(abs(q.x - 2.5) - .15, 0.), q.y)) * 3.) * b + exp(-length(vec2(max(abs(q.x - 7.4) - .15, 0.), q.y)) * 3.) * a) * .06;
}
vec2 shade(vec3 ro, vec3 rd, vec2 BC, vec2 FC){
  const float amb = .2;
  float tF = rd.y < -1e-4 ? -ro.y / rd.y : 1e9;
  vec3 pf = ro + rd * min(tF, 4e3);
  float w = FW(pf.x) * 1.2 + .003, wz = FW(pf.z) * 1.2 + .003;
  float L;
  if (tF < 1e8){
    float gx = 1. - smoothstep(0., w, abs(fract(pf.x / .34 + .5) - .5) * .34);
    float gz = 1. - smoothstep(0., wz, abs(fract(pf.z / 1.1 + .5) - .5) * 1.1);
    float grate = max(gx, gz * .3);
    float a = stripZ(-39.5, pf.z), b = stripZ(-24.5, pf.z), e = max(.06, w * 1.5);
    float lit = ((1. - smoothstep(.42, .42 + e, abs(pf.x + 7.4))) * a + (1. - smoothstep(.2, .2 + e, abs(pf.x + 2.5))) * b
               + (1. - smoothstep(.2, .2 + e, abs(pf.x - 2.5))) * b + (1. - smoothstep(.42, .42 + e, abs(pf.x - 7.4))) * a) * 2.6 * .6;
    L = .04 * grate + lit * (.4 + .6 * grate);
    L = mix(L, amb * 1.2, 1. - exp(-tF * .03));
  } else {
    L = amb * (.3 + .7 * exp(-abs(rd.y) * 6.)) + .6 * exp(-(1. - dot(rd, normalize(vec3(0., .55, -1.)))) * 11.);
  }
  float tv = min(tF, 52.), dt = tv / 32., j = bayer8(BC + 3.);
  for (int i = uZero; i < 32; i++){ vec3 p = ro + rd * dt * (float(i) + j); float hz = haze(p), fogD = 1. + 1.4 * exp(-max(p.y, 0.) * .45);
    L += (hz * .85 + .15) * glowAt(p) * dt * .2 * fogD + amb * hz * dt * .018 * fogD; }
  if (rd.y < 0.) L *= mix(1., .6, smoothstep(0., .05, -rd.y));
  return vec2(tonemap(L * vig(FC)), 0.);
}`;function Vt(n){return{name:"studio",glsl:`${n}${wt}`,poster:"/onboarding/canvas-home/poster-engine.png",camH:.55,sway:1,ramp:["#2A0A04","#5A1509","#8E2C0C","#B53A12","#E0561F","#F29A66","#F2EBDD"]}}function Xt(n){return{name:"studio-light",glsl:`${n}${wt}`,camH:.55,sway:1,ramp:["#D9D4CC",w.n200,w.n150,w.n100,w.n050,w.n025,w.n025],light:!0}}const st=`
float h21(vec2 p){ p = fract(p * vec2(.1031, .1030)); p += dot(p, p.yx + 33.33); return fract((p.x + p.y) * p.x); }
float h31(vec3 p){ p = fract(p * vec3(.1031, .1030, .0973)); p += dot(p, p.yxz + 33.33); return fract((p.x + p.y) * p.z); }
float n2(vec2 p){ vec2 i = floor(p), f = fract(p); f = f*f*(3.-2.*f);
  return mix(mix(h21(i), h21(i + vec2(1,0)), f.x), mix(h21(i + vec2(0,1)), h21(i + vec2(1,1)), f.x), f.y); }
float n3(vec3 p){ vec3 i = floor(p), f = fract(p); f = f*f*(3.-2.*f);
  return mix(mix(mix(h31(i),h31(i+vec3(1,0,0)),f.x), mix(h31(i+vec3(0,1,0)),h31(i+vec3(1,1,0)),f.x), f.y),
             mix(mix(h31(i+vec3(0,0,1)),h31(i+vec3(1,0,1)),f.x), mix(h31(i+vec3(0,1,1)),h31(i+vec3(1,1,1)),f.x), f.y), f.z); }
float haze(vec3 p){ float t = uTime * uMotion;
  return .55 * n3(p * .32 + vec3(t * .05, 0., t * .02)) + .45 * n3(p * 1.05 - vec3(0., t * .035, t * .06)); }
float bayer8(vec2 p){ ivec2 i = ivec2(p) & 7; int x = i.x ^ i.y, y = i.y;
  int v = ((x&1)<<5) | ((y&1)<<4) | ((x&2)<<2) | ((y&2)<<1) | ((x&4)>>1) | ((y&4)>>2); return (float(v) + .5) / 64.; }
// 画布编辑器的点阵铺在地上：q = 地面坐标（米），g = 点距；返回这一格的点亮度 0–1（远处点太密时退成平均灰）。像素按整张画布算
float dotGrid(vec2 q, float g, float r){
  vec2 c = (fract(q / g + .5) - .5) * g;
  mat2 J = mat2(dFdx(q) * uQ.x, dFdy(q) * uQ.y);
  float det = determinant(J);
  if (abs(det) < 1e-12) return 0.;
  mat2 Ji = inverse(J);
  float d = length(Ji * c);
  float sx = g * length(Ji * vec2(1., 0.)), sz = g * length(Ji * vec2(0., 1.));
  float mean = min(1., 3.14 * r * r / max(sx * sz, 1e-3));
  float w = smoothstep(2.2, 4.5, min(sx, sz));
  return mix(mean, step(d, r), w);
}
// 画面四角压暗一点（和原来的点阵背景一样）
float vig(vec2 FC){ vec2 sN = FC / uRes * 2. - 1.; return 1. - .55 * pow(clamp(length(sN * vec2(.9, 1.)) / 1.35, 0., 1.), 1.8); }
float tonemap(float L){ return 1. - exp(-max(L, 0.) * uExpo * 1.7); }
`,yt=`${st}
const float ZC = 72.9 * 1.4;                                                   // 正中那格脚下离镜头多远（眼高 × 72.9）
// 浪高：30–80 m 之间慢慢平到 0（远处的浪小于一个像素，贴着地平线看反光会每帧乱跳）
float H(vec2 q, float t){
  float amp = 1. - smoothstep(30., 80., 8.5 - q.y);
  return .5 * amp * (sin(.31 * q.x + .5 * q.y + t * .5) * .42 + sin(-.23 * q.x + .37 * q.y + t * .37) * .33
              + (n2(q * .14 + vec2(t * .04, -t * .03)) - .5) * .8);
}
vec2 shade(vec3 ro, vec3 rd, vec2 BC, vec2 FC){
  const float amb = .065;
  float t = uTime * uMotion * .45;
  float tt = 1e4; vec3 p = ro + rd * 4e3;
  vec3 N = vec3(0., 1., 0.);
  if (rd.y < -1e-4){
    // 85 m 外浪已经平了：直接按平面求交；近处逐步找，停下的条件按视线角度换算成「深度误差不到 1%」。
    // 找到交点以后，同一个循环接着做法线的 4 次采样——H() 只有这一个调用点（FXC 每个调用点内联一份）
    float tP = -ro.y / rd.y, e = .08;
    bool hit = tP > 85.;
    tt = hit ? tP : (ro.y - .6) / -rd.y;
    N = vec3(0., 2. * e, 0.);
    int nS = 0;
    for (int i = uZero; i < 60; i++){
      vec2 q = p.xz; float sg = 1.;
      if (hit){ if (nS == 0) p = ro + rd * tt; vec2 o = (nS < 2 ? vec2(e, 0.) : vec2(0., e)) * (nS % 2 == 0 ? -1. : 1.); q = p.xz + o; sg = nS % 2 == 0 ? 1. : -1.; }
      else { p = ro + rd * tt; q = p.xz; }
      float h = H(q, t);
      if (!hit){
        float d = p.y - h;
        if (d < .01 * tt * -rd.y || tt > 110. || i >= 55){ hit = true; if (tt > 110. || i >= 55){ tt = tP; } continue; }
        tt += max(d * .75, .004 * tt);
        continue;
      }
      if (nS < 2) N.x += h * sg; else N.z += h * sg;
      if (++nS == 4) break;
    }
    p = ro + rd * tt;
    N = normalize(N);
  }
`,Qt=`  float dg = dotGrid(p.xz, .3, .72);
  float L;
  if (rd.y < -1e-4){
    // 光在监视器身后、刚出地平线一点：浪面把它反射过来，正中一条宽宽的光带朝你铺过来，随浪一带一带地动
    vec3 Ls = normalize(vec3(0., .2, -1.));
    float spec = pow(max(dot(reflect(rd, N), Ls), 0.), 5.) * mix(1., .4, smoothstep(30., 100., tt));
    float pool = exp(-pow(p.x / 40., 2.) - pow((tt - ZC) / 80., 2.));
    float lit = .16 + 1.8 * spec + .3 * pool;
    float nearDim = mix(.22, 1., smoothstep(3., 24., tt));
    float far = 1. - exp(-tt * .0095);
    L = min(dg, mix(1., .35, smoothstep(30., 90., tt))) * lit * .85 * nearDim + spec * .16;
    L = mix(L, amb * 1.4 + pool * .12, far);
  } else {
    L = amb * (.3 + .7 * exp(-abs(rd.y) * 6.));
    vec3 dc = normalize(vec3(0., 6., 8.5 - ZC) - ro);
    L += .14 * exp(-(1. - max(dot(rd, dc), 0.)) * 50.);
  }
  // 连接处的 ambient 光带：轨道后面一条暖光，正中最亮，往上淡到监视器下沿
  float ex = rd.x / max(-rd.z, .05), ey = rd.y / max(length(rd.xz), 1e-3);
  float up = ey > 0. ? ey / .095 : -ey / .035;
  L += exp(-pow(ex / .55, 2.) - up * up) * (.72 + .1 * haze(ro + rd * 60.));
  float tv = min(tt, 120.), dt = tv / 28., j = bayer8(BC + 3.);
  for (int i = uZero; i < 28; i++){ vec3 q = ro + rd * dt * (float(i) + j); float hz = haze(q * .7); L += amb * hz * hz * 1.6 * dt * .028; }
  return vec2(tonemap(L * vig(FC)), 0.);
}`,Zt=`${yt}${Qt}`,$t=`  float dg = dotGrid(p.xz, .3, .72);
  vec3 Ls = normalize(vec3(0., .2, -1.));
  float spec = 0., pool = 0., far = 0.;
  if (rd.y < -1e-4){
    spec = pow(max(dot(reflect(rd, N), Ls), 0.), 5.) * mix(1., .4, smoothstep(30., 100., tt));
    pool = exp(-pow(p.x / 40., 2.) - pow((tt - ZC) / 80., 2.));
    far = 1. - exp(-tt * .0095);
  }
  // 轨道后面那条 ambient 光带（同深色）、空气里的雾（同深色的 28 步）
  float ex = rd.x / max(-rd.z, .05), ey = rd.y / max(length(rd.xz), 1e-3);
  float up = ey > 0. ? ey / .095 : -ey / .035;
  float band = exp(-pow(ex / .55, 2.) - up * up) * (.72 + .1 * haze(ro + rd * 60.));
  float tv = min(tt, 120.), dt = tv / 28., j = bayer8(BC + 3.), hzA = 0.;
  for (int i = uZero; i < 28; i++){ vec3 q = ro + rd * dt * (float(i) + j); float hz = haze(q * .7); hzA += hz * hz * dt * .028; }

  float sunG = exp(-pow(ex / .75, 2.) - pow(max(ey, 0.) / .13, 2.) - pow(min(ey, 0.) / .05, 2.));
  float dots = 0., nearDim = 1., sun = 0.;
  if (rd.y < -1e-4){
    dots = min(dg, mix(1., .3, smoothstep(30., 90., tt)));
    nearDim = mix(.3, 1., smoothstep(3., 24., tt));
    sun = clamp(1.6 * spec + .5 * pool, 0., 1.);
  }

  float ink = 0., glint = 0., spot = 0.;
  float rise = ey > 0. ? exp(-pow(ex / .42, 2.)) * exp(-ey / .032) : 0.;   // 红只贴着地平线细细一道，往上很快变成杏、奶油
  float col = ey < 0. ? exp(-pow(ex / .35, 2.) - pow(ey / .06, 2.)) : 0.;
  if (rd.y < -1e-4){
    glint = clamp(1.6 * pow(spec, 4.), 0., 1.);
    spot = smoothstep(.4, .7, .7 * n2(p.xz * .45 + vec2(.3, 1.) * uTime * uMotion * .06) + .3 * n2(p.xz * 1.1 - vec2(.2, .7) * uTime * uMotion * .08))
          * exp(-pow(ex / .62, 2.)) * smoothstep(18., 40., tt) * (1. - smoothstep(85., 120., tt));                       // 太阳照到的地上一片片光斑（b 里拿它染暖，墨点也被它洗淡）
    ink = dots * .82 * mix(.45, 1., nearDim) * (1. - .9 * .6 * glint);   // 墨点：近处淡一些，被反光洗白
    // 远处点太密、糊成一层淡墨；近处点都看得清，不该再有这层——否则 ~.004 的墨抖出来是每 8×8 格亮一个像素，
    // 句子下面就蒙了一张 16px 的规则点阵（10-29 Shan 指出）。所以这层只从中景往远处淡入
    ink = mix(ink, .07 + .05 * pool, far * .75 * smoothstep(.15, .45, far));
    ink *= 1. - .9 * max(spot, col);                  // 连远处那层淡墨一起洗淡（地平线前那条纹理带里透出光来）
  }
  ink += .07 * exp(-abs(rd.y) * 110.);
  ink *= 1. - (rd.y < 0. ? .45 : .85) * clamp(band, 0., 1.);
  if (rd.y > 0.) ink += .26 * rise * (1. - .7 * exp(-pow(ex / .35, 2.) - pow(ey / .06, 2.)));   // 朝霞：贴着地平线压暗一点，抖进暖色阶的深几档（红）；太阳那一点本身是亮的
  float cloud = 0.;
  {                                      // 天光云影：天上看云，海面看同一片天的倒影（浪只揉 35%）。云不往纸里抖蓝墨点（第五轮那样
    // 边界硬、像线），而是给 b：在灰蓝的纸和暖白的纸之间渐变，两张纸亮度很近，交界自然是软的
    vec3 cd = rd.y > 0. ? rd : reflect(rd, normalize(mix(vec3(0., 1., 0.), N, .35)));
    vec2 cq = cd.xz / max(cd.y, .03) * vec2(.2, .26) + vec2(.5, .2) * uTime * uMotion * .018;
    float cl = .55 * n2(cq) + .3 * n2(cq * 2.1 + 7.) + .15 * n2(cq * 4.3 - 3.);
    cloud = smoothstep(.36, .74, cl) * smoothstep(0., .08, abs(ey)) * (rd.y > 0. ? 1. : .55);
  }
  ink += (max(rd.y > 0. ? .05 + .075 * smoothstep(.02, .5, ey) - .07 * cloud : .06 - .04 * cloud, .012) + .03 * hzA) * (1. - .6 * clamp(band, 0., 1.));   // 满屏底纹：纸不压到最白，在最亮两档之间抖（轨道后面少一点）
  return vec2(clamp(1. - ink * vig(FC), 0., 1.), clamp(rd.y > 0. ? 2.4 * rise + .5 * exp(-pow(ey / .18, 2.)) * mix(.15, 1., exp(-pow(ex / .6, 2.))) + .35 * cloud * exp(-ey / .12) : spot + col + .15 * cloud * smoothstep(.05, .2, -ey), 0., 1.));
}`,Yt={name:"canvas",glsl:Zt,poster:"poster-canvas.png",camH:1.4,sway:1,ramp:[w.n990,w.n990,w.n950,w.n800,"#6E655A","#B8AE9E","#F2EBDD"]},jt={name:"canvas-light",glsl:`${yt}${$t}`,camH:1.4,sway:1,ramp:["#1C3F7A","#2C5A9E","#4A7CC0","#7BA3DA","#B5CDEB","#D9E5F3",w.n025],water:["#5A3238","#8A4A4A","#C26A5E","#E0907A","#EDB59C","#F6D9C6","#FDF5EE"],light:!0},bt=[Yt],M=1,Jt=tt,nt=[jt],q=1e3,Kt=.72;function te(n){const t=(n??"").trim().split(/\s+/);return t.includes("light")&&!t.includes("dark")}function et(n){return te(getComputedStyle(n).colorScheme)}function ee(n,t){let e=et(n),i=0;const s=()=>{i=0;const h=et(n);h!==e&&(e=h,t(h))},r=()=>{i||(i=requestAnimationFrame(s))},a=new MutationObserver(r),o={attributes:!0,attributeFilter:["class","style","data-theme"]};a.observe(document.documentElement,o),document.body&&a.observe(document.body,o);const c=window.matchMedia?.("(prefers-color-scheme: dark)");return c?.addEventListener?.("change",r),()=>{a.disconnect(),c?.removeEventListener?.("change",r),cancelAnimationFrame(i)}}function ie(n,t){return Math.min(1,Math.max(0,(t-n.t0)/Math.max(1,n.dur)))}function se(n,t,e,i,s){return s?{anim:null,ms:0}:t?t.toLight===e?{anim:t,ms:Math.max(0,t.t0+t.dur-i)}:{anim:{fromLight:t.toLight,toLight:e,t0:i,dur:q},ms:q}:n===e?{anim:null,ms:0}:{anim:{fromLight:n,toLight:e,t0:i,dur:q},ms:q}}function ne(n){const t=1-Math.min(1,Math.max(0,n));return Kt*t*t*t}const R=St("CanvasHomeBackground"),ft=[];function re(n){if(!ft.length)for(const t of[...n,...nt]){if(!t?.poster)continue;const e=new Image;e.src=t.poster,e.decode?.().catch(()=>{}),ft.push(e)}}const oe=(n,t,e,i)=>(t===M?i:null)??(e?nt[t]:null)??n[t],Ae={line:.0344,stick:.0824},k=2,ae=55*Math.PI/180,C=[0,.55,8.5],it=40,he=.019*it,J=1e3/30,le=.55,ce=.7,mt=.5,K={out:n=>1-(1-n)**3,io:n=>n<.5?4*n*n*n:1-(-2*n+2)**3/2,in:n=>n*n*n},pt=(n,t,e)=>{const i=Math.min(1,Math.max(0,(e-n)/(t-n)));return i*i*(3-2*i)},F=n=>(n-1)*ae,de=n=>[1,3,5].map(t=>Number.parseInt(n.slice(t,t+2),16)/255),gt=n=>new Float32Array(n.flatMap(de)),ue=`#version 300 es
in vec2 a; void main(){ gl_Position = vec4(a, 0., 1.); }`,fe=n=>`#version 300 es
precision highp float;
#define K ${n}
uniform int uZero;                       // 永远是 0（从不赋值）。循环从它起步，Windows 的着色器编译器（ANGLE → D3D11 FXC）就没法展开
uniform vec2 uRes, uQ, uMouse;            // uRes：整张画布（2 px 一格）；uQ：这一遍画在 uQ × 画布那么大的图上
uniform float uTime, uMotion, uMouseOn, uExpo, uTh, uCHo, uTurning;
uniform vec3 uCamPos, uCamTgt;
uniform vec3 uView;                       // 画面中心（格）和高（格）：画布那一侧 = 整张画布；3D / Studio 那一侧 = 原生视图的视口
uniform vec4 uSeam;                       // 接缝：两套布景方位角的正中、方向、淡入、收尾
uniform int uSide;                        // 0 = 转身前那套（画接缝这边），1 = 要转到的那套（画接缝那边，alpha = m）
out vec4 o;
#define FW(v_) (fwidth(v_) * uQ.x)
const float CZ = -31.5;
vec3 rayDir(vec2 fc){
  vec2 uv = (fc - uView.xy) / uView.z;
  vec3 f = normalize(uCamTgt - uCamPos), r = normalize(cross(f, vec3(0,1,0))), u = cross(r, f);
  return normalize(f * 1.05 + uv.x * r + uv.y * u);
}
const vec3 PIV = vec3(0., 0., 8.5);
vec3 toL(vec3 p, float th){ vec3 q = p - PIV; float c = cos(th), s = sin(th); return vec3(q.x * c + q.z * s, q.y, q.z * c - q.x * s) + PIV; }
vec3 dirL(vec3 d, float th){ float c = cos(th), s = sin(th); return vec3(d.x * c + d.z * s, d.y, d.z * c - d.x * s); }
`,me=`
void main(){
  vec2 FC = gl_FragCoord.xy / uQ, BC = floor(FC);
  vec3 rd = rayDir(FC);
  float m = 0.;
  if (uTurning > .5){
    float az = atan(rd.x, -rd.z);
    m = smoothstep(0., 1., clamp((az - uSeam.x) * uSeam.y / ${le.toFixed(2)} + .5, 0., 1.)) * uSeam.z;
    m = mix(m, 1., uSeam.w);
    if (uSide == 0 && m >= .999) discard;              // 这一格整个归新的那套：旧的不用算
    if (uSide == 1 && m <= .001) discard;              // 这一格整个归旧的那套：新的不用算
  }
  vec2 s = shade(toL(uCamPos, uTh) + vec3(0., uCHo, 0.), dirL(rd, uTh), BC, FC);
  o = vec4(s.x, uSide == 1 ? 1. : 0., s.y, uSide == 1 ? m : 1.);
}`,pe=`#version 300 es
precision highp float;
uniform sampler2D uScene; uniform vec2 uRes; uniform float uDim;
uniform vec3 uRampA[7], uRampB[7], uWaterA[7], uWaterB[7];
uniform vec2 uWet;                                     // 两套怎么用第二条色阶：0 不用；1 按 b 的比例 Bayer 抖着换；2 按 b 连续混
uniform vec2 uLite;                                    // 两套是不是浅色：浅色压暗往纸走
uniform vec3 uPaper;                                   // 浅色压到底时的颜色 = 编辑器浅色底
uniform vec2 uAdapt;                                   // 先换，再适应：还差多少（0–1）、往哪头（1 纸 / 0 夜）
out vec4 o;
float bayer8(vec2 p){ ivec2 i = ivec2(p) & 7; int x = i.x ^ i.y, y = i.y;
  int v = ((x&1)<<5) | ((y&1)<<4) | ((x&2)<<2) | ((y&2)<<1) | ((x&4)>>1) | ((y&4)>>2); return (float(v) + .5) / 64.; }
// 山谷的 b 只有 0 / 1：按比例抖就是原来的硬切
float wetOf(float mode, float b, float d){ return mode > 1.5 ? b : mode > .5 ? float(d < b) : 0.; }
void main(){
  vec2 BC = floor(gl_FragCoord.xy), FC = BC + .5;
  vec4 s = texture(uScene, FC / uRes);
  float cover = clamp(s.g, 0., 1.);
  float lite = mix(uLite.x, uLite.y, cover);
  // 浅色的反差本来只有深色的六分之一，同样的比例往纸淡看不出来（Shan 10-31：打字时深色会压暗，浅色没反应）。
  // 浅色这边按 1 − (1 − d)² 走：打字时（0.25）反差和深色一样降一半；0、1 两头不变，进画布时照样正好落在纸色
  float dm = mix(uDim, uDim * (2. - uDim), lite);
  float tn = mix(s.r, lite, dm);                       // 压暗在明暗上按比例做（亮的光带和暗处一起暗）；浅色往纸淡
  tn = mix(tn, uAdapt.y, uAdapt.x);                    // 先换，再适应：刚换过去时整体推向纸 / 夜，山海和光慢慢浮出来
  int ix = clamp(int(floor(tn * 6. + bayer8(BC))), 0, 6);
  // 第二条色阶（浅色画布的朝霞、浅色 Studio 的墨线）跟着一起浮出来，不先冒出来
  float b = clamp(s.b, 0., 1.) * (1. - uAdapt.x), d = bayer8(BC + 7.);
  vec3 a = mix(uRampA[ix], uWaterA[ix], wetOf(uWet.x, b, d));
  vec3 c = mix(a, mix(uRampB[ix], uWaterB[ix], wetOf(uWet.y, b, d)), cover);
  c = mix(c, uPaper, dm * dm * lite);                  // 浅色压到底正好是编辑器浅色底：撑开进画布时不跳色
  o = vec4(c, 1.);
}`,ge=["uRes","uQ","uMouse","uTime","uMotion","uMouseOn","uExpo","uTh","uCHo","uTurning","uCamPos","uCamTgt","uView","uSeam","uSide"],ve=["uScene","uRes","uDim","uRampA","uRampB","uWaterA","uWaterB","uWet","uLite","uPaper","uAdapt"],xe=new Float32Array([250/255,250/255,250/255]);class Se{constructor(t,e,i=0,{solo:s=!1}={}){this.canvas=t,t.removeAttribute("data-still"),t.removeAttribute("data-q"),t.style.opacity="",s||re([...this.scenes,this.cinemapDay]),this.light=et(t);const r=z(i)?i:0;this.snapStill=r!==0,this.showPoster(r);const a=Gt()&&xt(t,{antialias:!1,alpha:!1,depth:!1,stencil:!1,preserveDrawingBuffer:!1,powerPreference:"low-power"});a&&!a.isContextLost()?(this.under=document.createElement("div"),this.under.className="ch-bg",this.under.setAttribute("aria-hidden","true"),this.under.style.backgroundImage=t.style.backgroundImage,this.under.style.backgroundColor=t.style.backgroundColor,t.before(this.under),this.snapStill?Et(t,"opacity","0"):t.style.opacity="0",this.live=new we(t,a,e,this.scenes,nt,this.light,this.cinemapDay,this.cinemapLight,this.handleFail,this.emitTurn,this.snapStill,s)):(t.dataset.still="no-gpu",R.info("background: no hardware GPU, keeping the still frame")),this.stopWatch=ee(t,o=>this.setLight(o)),this.stopCinemapTheme=Ct(()=>this.setCinemapLight(ut()==="light"))}live=null;under=null;posterSide=0;dimWant=0;drawnBefore=0;snapStill=!1;light;scenes=bt;cinemapDay=Jt;cinemapLight=ut()==="light";stopWatch;stopCinemapTheme;turnListeners=new Set;setCinemapLight(t){t!==this.cinemapLight&&(this.cinemapLight=t,this.live?this.live.setCinemapLight(t):this.posterSide===M&&this.showPoster(this.posterSide))}setLight(t){return t===this.light?0:(this.light=t,this.live?this.live.setLight(t):(this.showPoster(this.posterSide),0))}setDim(t){this.dimWant=t,this.live?this.live.setDim(t):this.posterDim(t)}to(t,e=600,i="io"){return t.dim!==void 0&&(this.dimWant=t.dim),this.live?this.live.to(t,e,i):(t.dim!==void 0&&this.posterDim(t.dim),Promise.resolve())}pause(t){this.live?.pause(t)}turn(t){return this.live?this.live.turn(t):(z(t)&&t!==this.posterSide&&(this.posterSide=t,this.showPoster(t)),0)}rest(t){if(z(t)){if(this.live){this.live.hasDrawn||this.showPoster(t),this.live.rest(t);return}this.posterSide=t,this.showPoster(t)}}onTurn(t){return this.turnListeners.add(t),()=>{this.turnListeners.delete(t)}}alignNativeView(t){this.live?.alignNativeView(t)}get side(){return this.live?this.live.side:this.posterSide}get drawn(){return this.drawnBefore+(this.live?.drawn??0)}dispose(){const t=!!this.live&&!this.canvas.isConnected;this.stopWatch(),this.stopCinemapTheme(),this.live?.dispose(),this.live=null,this.under?.remove(),this.under=null,this.turnListeners.clear(),t&&this.canvas.getContext("webgl2")?.getExtension("WEBGL_lose_context")?.loseContext()}emitTurn=t=>{for(const e of[...this.turnListeners])e(t)};showPoster(t){const e=oe(this.scenes,t,this.light,this.cinemapLight?this.cinemapDay:null),i=e?.poster?`url(${e.poster})`:"",s=e&&!e.poster?e.ramp[6]??"":"";for(const r of[this.canvas,this.under])r&&(r.style.backgroundImage=i,r.style.backgroundColor=s)}posterDim(t){(this.under??this.canvas).style.opacity=t>0?String(1-Math.min(1,t)):""}handleFail=()=>{const t=this.live;if(!t)return;const e=t.turning;this.posterSide=t.side,this.drawnBefore+=t.drawn,t.dispose(),this.live=null,this.canvas.dataset.still="failed",this.canvas.style.opacity="0",this.showPoster(this.posterSide),this.posterDim(this.dimWant),e&&z(this.posterSide)&&this.emitTurn({type:"end",side:this.posterSide})}}function Et(n,t,e){const i=n.style.transition;n.style.transition="none",n.style[t]=e,n.offsetWidth,n.style.transition=i}const z=n=>Number.isInteger(n)&&n>=0&&n<bt.length&&n<=2;class we{constructor(t,e,i,s,r,a,o,c,h,v,p=!1,d=!1){this.canvas=t,this.gl=e,this.reducedMotion=i,this.onFail=h,this.onTurn=v,this.snapReveal=p,this.solo=d,this.pc=e.getExtension("KHR_parallel_shader_compile"),this.half=!!e.getExtension("EXT_color_buffer_float"),this.buffer=e.createBuffer(),e.bindBuffer(e.ARRAY_BUFFER,this.buffer),e.bufferData(e.ARRAY_BUFFER,new Float32Array([-1,-1,3,-1,-1,3]),e.STATIC_DRAW),e.enableVertexAttribArray(0),e.vertexAttribPointer(0,2,e.FLOAT,!1,0,0),this.rt={tex:e.createTexture(),fb:e.createFramebuffer(),w:0,h:0},e.activeTexture(e.TEXTURE0),e.bindTexture(e.TEXTURE_2D,this.rt.tex),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_MIN_FILTER,e.LINEAR),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_MAG_FILTER,e.LINEAR),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_WRAP_S,e.CLAMP_TO_EDGE),e.texParameteri(e.TEXTURE_2D,e.TEXTURE_WRAP_T,e.CLAMP_TO_EDGE);const y=qt(e),g=y?It:Ot,E=y?Bt:Nt,m=[...s];this.lightOf=s.map((u,A)=>{const L=r[A];return L?(m.push(L),m.length-1):-1}),this.cinemapDaySlot=o?m.push(o)-1:-1,this.cinemapLight=c,this.light=a,this.shownLight=a,this.slots=m.map((u,A)=>({scene:u,ramp:gt(u.ramp),water:gt(u.water??u.ramp),wet:u.water?u.waterMode==="mix"?2:1:0,budget:Ut(e,{pixels:g,gpuMs:E,frameMs:J,onChange:(L,b)=>this.handleBudget(A,b)}),linked:null,u:null,src:typeof u.glsl=="string"?u.glsl:null,loading:!1,ready:!1,broken:!1})),this.sway=this.slots[this.slotOf(0)]?.scene.sway??0,this.grain=this.mountGrain(),this.resizeObserver=new ResizeObserver(()=>this.resize()),this.resizeObserver.observe(t),this.visibleObserver=new IntersectionObserver(([u])=>{this.visible=!!u?.isIntersecting,this.visible&&this.kick()}),this.visibleObserver.observe(t),window.addEventListener("pointermove",this.handlePointer),document.addEventListener("pointerleave",this.handleLeave),document.addEventListener("visibilitychange",this.handleVisibility),t.addEventListener("webglcontextlost",this.handleContextLost),this.resize(),this.bootRaf=requestAnimationFrame(()=>{this.bootRaf=0,this.bootTimer=window.setTimeout(this.boot,0)})}slots;pc;half;buffer;rt;shaders=[];grain;resizeObserver;visibleObserver;mouse={x:0,y:0,sx:0,sy:0,px:-1e4,py:-1e4,on:0,son:0};camPos=new Float32Array(3);camTgt=new Float32Array(3);view=new Float32Array(3);inset=0;vs=null;dither=null;ditherU=null;glReady=!1;failed=!1;disposed=!1;compiling=-1;compileT0=0;warm=[];first=0;dimCur=0;dimWant=0;tween=null;sideIndex=0;anim=null;lightOf;cinemapDaySlot;cinemapLight;cinemapLightWait=null;light;shownLight;dawn=null;dawnWait=!1;pendingTurn=-1;paused=!1;drawnCount=0;visible=!0;raf=0;pollTimer=0;bootRaf=0;bootTimer=0;last=0;lastDraw=0;time=20;sway;dirtyA=!0;revealed=!1;chained=!1;grainStill=!1;sized=!1;setDim(t){this.endTween(),this.dimWant=t,this.reducedMotion&&(this.dimCur=t),this.kick()}to(t,e,i){const s=t.dim;return s===void 0?Promise.resolve():this.reducedMotion||e<=0?(this.setDim(s),this.dimCur=s,Promise.resolve()):new Promise(r=>{this.endTween(),this.dimWant=s;const a=performance.now();this.tween={a:this.dimCur,b:s,t0:a,ms:e,ease:K[i]??K.io,done:r},this.kick()})}pause(t){const e=!!t;e!==this.paused&&(this.paused=e,e?(this.chained=!1,this.setGrainStill(!0)):(this.lastDraw=0,this.kick()))}turn(t){if(!z(t))return 0;this.pendingTurn=-1;const e=this.anim,i=e?W(e):this.sideIndex;if(!e&&t===this.sideIndex)return 0;this.settleDawn();const s=this.slots[this.slotOf(t)];if(s.broken)return R.warn("background: scene did not compile, not turning",{scene:s.scene.name}),0;const r=this.slots[this.slotOf(this.sideIndex)];return!s.ready||!e&&!r.ready&&!r.broken?(this.pendingTurn=t,this.nextScene(),this.kick(),this.reducedMotion?0:Rt(i,t)):this.startTurn(t)}rest(t){this.pendingTurn=-1,this.anim=null,this.settleDawn(),this.cinemapLightWait!==null&&(this.cinemapLight=this.cinemapLightWait),this.cinemapLightWait=null,this.sideIndex=t,this.sway=this.slots[this.slotOf(t)].scene.sway,this.dirtyA=!0,this.sizeRT(),this.nextScene(),this.kick()}alignNativeView(t){const e=Math.max(0,t);e!==this.inset&&(this.inset=e,this.dirtyA=!0,this.kick())}setLight(t){return this.light=t,this.anim||this.pendingTurn>=0?(this.dawnWait=!0,0):this.startDawn()}setCinemapLight(t){if(this.anim){this.cinemapLightWait=t;return}this.applyCinemapLight(t)}applyCinemapLight(t){this.cinemapLightWait=null,t!==this.cinemapLight&&(this.cinemapLight=t,this.sideIndex===M&&(this.sway=this.slots[this.slotOf(M)].scene.sway),this.dirtyA=!0,this.nextScene(),this.kick())}slotOf(t,e=this.shownLight){const i=this.cinemapDaySlot;if(t===M&&this.cinemapLight&&i>=0&&!this.slots[i].broken)return i;const s=e?this.lightOf[t]??-1:-1;return s>=0&&!this.slots[s].broken?s:t}startDawn(){const t=this.sideIndex,e=this.slotOf(t,this.light);if(!this.dawn&&e===this.slotOf(t))return this.shownLight=this.light,this.dawnWait=!1,0;if(!this.slots[e].ready)return this.dawnWait=!0,this.nextScene(),this.kick(),0;this.dawnWait=!1;const i=performance.now(),s=se(this.shownLight,this.dawn,this.light,i,this.reducedMotion);return this.dawn=s.anim,this.shownLight=this.light,this.slots[e].budget.pause(),this.dirtyA=!0,this.sizeRT(),this.glReady&&!this.paused&&this.frame(i,!0),this.kick(),s.ms}settleDawn(){this.dawn&&(this.dawn=null,this.dirtyA=!0)}get side(){return this.pendingTurn>=0?this.pendingTurn:this.anim?W(this.anim):this.sideIndex}get turning(){return!!this.anim||this.pendingTurn>=0}get hasDrawn(){return this.revealed}get drawn(){return this.drawnCount}dispose(){if(this.disposed)return;this.disposed=!0,cancelAnimationFrame(this.raf),cancelAnimationFrame(this.bootRaf),window.clearTimeout(this.bootTimer),window.clearTimeout(this.pollTimer),this.resizeObserver.disconnect(),this.visibleObserver.disconnect(),window.removeEventListener("pointermove",this.handlePointer),document.removeEventListener("pointerleave",this.handleLeave),document.removeEventListener("visibilitychange",this.handleVisibility),this.canvas.removeEventListener("webglcontextlost",this.handleContextLost),this.grain.remove(),this.endTween();const t=this.gl;if(!t.isContextLost()){for(const e of this.slots)e.linked&&t.deleteProgram(e.linked.program);this.dither&&t.deleteProgram(this.dither.program);for(const e of this.shaders)t.deleteShader(e);t.deleteBuffer(this.buffer),t.deleteFramebuffer(this.rt.fb),t.deleteTexture(this.rt.tex)}}boot=()=>{if(this.bootTimer=0,!this.disposed){if(this.first=this.slotOf(0),this.startScene(this.first),this.dither=this.link(pe),!this.slots[this.first]?.linked||!this.dither){this.fail("background: could not create the shaders");return}this.kick()}};shader(t,e){const i=this.gl.createShader(t);return i?(this.gl.shaderSource(i,e),this.gl.compileShader(i),this.shaders.push(i),i):null}link(t){const e=this.gl;this.vs??=this.shader(e.VERTEX_SHADER,ue);const i=this.shader(e.FRAGMENT_SHADER,t);if(!this.vs||!i)return null;const s=e.createProgram();return e.attachShader(s,this.vs),e.attachShader(s,i),e.bindAttribLocation(s,0,"a"),e.linkProgram(s),{program:s,fs:i}}done(t){return!this.pc||!!this.gl.getProgramParameter(t,this.pc.COMPLETION_STATUS_KHR)}linked(t){return!!this.gl.getProgramParameter(t.program,this.gl.LINK_STATUS)}compileLog(t){return this.gl.getShaderInfoLog(t.fs)||this.gl.getProgramInfoLog(t.program)||""}startScene(t){const e=this.slots[t];if(!e||e.ready||e.linked||e.broken)return;const i=this.source(t);i!==null&&(this.compileT0=performance.now(),this.compiling=t,e.linked=this.link(`${fe(t)}${i}${me}`),e.linked||(this.compiling=-1,this.sceneBroken(t)))}source(t){const e=this.slots[t];if(e.src!==null)return e.src;const i=e.scene.glsl;return typeof i=="string"?(e.src=i,i):(e.loading||(e.loading=!0,i().then(s=>{e.loading=!1,e.src=s,this.kick()},s=>{e.loading=!1,R.warn("background: scene source did not load",{scene:e.scene.name,error:s}),this.sceneBroken(t),this.kick()})),null)}sceneBroken(t){const e=this.slots[t];e.linked=null,e.broken=!0,this.dawnWait&&this.slotOf(this.sideIndex,this.light)===this.slotOf(this.sideIndex)&&(this.dawnWait=!1,this.shownLight=this.light),this.pendingTurn>=0&&this.slotOf(this.pendingTurn)===t&&(this.pendingTurn=-1,this.onTurn({type:"end",side:t}))}finishScene(t){const e=this.gl,i=this.slots[t],s=i.linked;if(this.compiling=-1,!s)return!1;const r=Math.round(performance.now()-this.compileT0);if(!this.linked(s))return R.warn("background: scene shader did not compile",{scene:i.scene.name,log:this.compileLog(s)}),e.deleteProgram(s.program),this.sceneBroken(t),!1;const a={};for(const o of ge)a[o]=e.getUniformLocation(s.program,o);i.u=a,this.bind(s.program);for(const[o,c]of Object.entries(i.scene.uniforms??{})){const h=e.getUniformLocation(s.program,o);typeof c=="number"?e.uniform1f(h,c):e.uniform4fv(h,new Float32Array(c))}for(const[o,c]of Object.entries(i.scene.intUniforms??{}))e.uniform1i(e.getUniformLocation(s.program,o),c);return i.ready=!0,t!==this.first&&this.warm.push(t),R.debug("background: scene compiled",{scene:i.scene.name,ms:r}),!0}nextScene(){if(!this.glReady||this.compiling>=0)return;const t=this.sideIndex,e=[this.slotOf(t),this.pendingTurn>=0?this.slotOf(this.pendingTurn):-1,this.dawnWait?this.slotOf(t,this.light):-1].filter(r=>r>=0),i=[this.lightOf[t]>=0?this.slotOf(t,!this.shownLight):-1,0,1,2].map((r,a)=>a===0?r:this.slotOf(r)).filter(r=>r>=0),s=this.pc&&!this.solo?[...e,...i,...this.slots.keys()]:e;for(const r of s)if(this.startScene(r),this.compiling>=0)return}fail(t,e){this.failed||(this.failed=!0,R.warn(t,e),this.setGrainStill(!0),this.onFail())}startTurn(t){const e=performance.now(),i=this.anim,s=this.slots[this.slotOf(this.sideIndex)],r=!i&&s.broken?{side:t,anim:null,ms:0}:_t(this.sideIndex,i,t,e,this.reducedMotion);return this.sideIndex=r.side,this.anim=r.anim,r.anim?r.anim!==i&&this.onTurn({type:"start",to:W(r.anim),dur:r.anim.dur,progress:Dt(r.anim,e)}):(this.sway=this.slots[this.slotOf(r.side)].scene.sway,this.dirtyA=!0,this.onTurn({type:"end",side:r.side})),this.sizeRT(),this.kick(),r.ms}rtQ(){const t=this.anim;if(!t)return this.slots[this.slotOf(this.sideIndex)].budget.scale;const e=this.slots[this.slotOf(t.from)].budget,i=this.slots[this.slotOf(t.to)].budget;let s=Math.min(e.scale,i.scale);return(e.atFloor||i.atFloor)&&(s*=ce),s}sizeRT(){const t=this.gl,e=this.rt,i=this.rtQ(),s=Math.max(1,Math.round(this.canvas.width*i)),r=Math.max(1,Math.round(this.canvas.height*i));s===e.w&&r===e.h||(e.w=s,e.h=r,this.canvas.dataset.q=i.toFixed(2),t.bindTexture(t.TEXTURE_2D,e.tex),t.texImage2D(t.TEXTURE_2D,0,this.half?t.RGBA16F:t.RGBA8,s,r,0,t.RGBA,this.half?t.HALF_FLOAT:t.UNSIGNED_BYTE,null),t.bindFramebuffer(t.FRAMEBUFFER,e.fb),t.framebufferTexture2D(t.FRAMEBUFFER,t.COLOR_ATTACHMENT0,t.TEXTURE_2D,e.tex,0),t.bindFramebuffer(t.FRAMEBUFFER,null))}resize(){const t=this.canvas.getBoundingClientRect(),e=Math.max(1,Math.ceil(t.width/k)),i=Math.max(1,Math.ceil(t.height/k));if(!(this.sized&&e===this.canvas.width&&i===this.canvas.height)){this.sized=!0,this.canvas.width!==e&&(this.canvas.width=e),this.canvas.height!==i&&(this.canvas.height=i);for(const s of this.slots)s.budget.resize(e,i);this.sizeRT(),this.dirtyA=!0,this.glReady&&this.frame(performance.now(),!0)}}handleBudget(t,e){if(e){const i=this.slots.filter(s=>s.budget.still).map(s=>s.scene.name);this.canvas.dataset.still=i.join(" "),R.info("background: GPU budget exhausted, holding one frame",{scene:this.slots[t]?.scene.name})}this.sizeRT(),this.dirtyA=!0,this.kick()}handlePointer=t=>{const e=this.canvas.getBoundingClientRect();if(!e.width||!e.height)return;const i=this.mouse;i.x=(t.clientX-e.left)/e.width*2-1,i.y=(t.clientY-e.top)/e.height*2-1,i.px=t.clientX-e.left,i.py=t.clientY-e.top,i.on=i.py>0&&i.py<e.height?1:0};handleLeave=()=>{const t=this.mouse;t.on=0,t.x=t.y=0};handleVisibility=()=>{for(const t of this.slots)t.budget.pause();this.chained=!1,this.lastDraw=0,document.hidden||this.kick()};handleContextLost=()=>{this.fail("background: WebGL context lost")};mountGrain(){const t=document.createElement("canvas");t.width=t.height=192;const e=t.getContext("2d"),i=document.createElement("div");if(i.className="ch-grain",i.setAttribute("aria-hidden","true"),i.setAttribute("data-ch-backdrop",""),e){const s=e.createImageData(192,192);for(let r=0;r<s.data.length;r+=4){const a=128+(Math.random()+Math.random()+Math.random()-1.5)*150;s.data[r]=s.data[r+1]=s.data[r+2]=a,s.data[r+3]=255}e.putImageData(s,0,0),i.style.backgroundImage=`url(${t.toDataURL()})`}return this.canvas.after(i),this.reducedMotion&&(i.setAttribute("data-still",""),this.grainStill=!0),i}setGrainStill(t){t!==this.grainStill&&(this.grainStill=t,this.grain.toggleAttribute("data-still",t))}endTween(){const t=this.tween;this.tween=null,t?.done()}kick(){!this.raf&&!this.disposed&&!this.failed&&(this.raf=requestAnimationFrame(this.tick))}poll(){this.pollTimer||this.raf||this.disposed||this.failed||(this.pollTimer=window.setTimeout(()=>{this.pollTimer=0,this.kick()},J))}tick=t=>{this.raf=0,this.frame(t,!1)};bind(t){this.gl.useProgram(t)}frame(t,e){if(this.failed||this.disposed)return;const i=this.gl;if(!this.glReady){const l=this.slots[this.first]?.linked,D=this.dither;if(!l||!D||!this.done(l.program)||!this.done(D.program)){this.kick();return}if(!this.linked(D)){this.fail("background: dither shader did not compile",{log:this.compileLog(D)});return}if(!this.finishScene(this.first)){this.fail("background: first scene did not compile");return}const j={};for(const dt of ve)j[dt]=i.getUniformLocation(D.program,dt);this.ditherU=j,this.bind(D.program),i.uniform1i(j.uScene,0),this.glReady=!0,this.sizeRT(),this.nextScene()}const s=this.ditherU,r=this.dither;if(!s||!r)return;if(this.compiling>=0){const l=this.slots[this.compiling]?.linked;l&&this.done(l.program)&&this.finishScene(this.compiling)}this.nextScene();const a=this.slots[this.slotOf(this.sideIndex)];if(this.pendingTurn>=0&&this.slots[this.slotOf(this.pendingTurn)].ready&&(this.anim||a.ready||a.broken)){const l=this.pendingTurn;this.pendingTurn=-1,this.startTurn(l)}if(this.dawnWait&&!this.anim&&this.pendingTurn<0){const l=this.slots[this.slotOf(this.sideIndex,this.light)];(l.ready||l.broken)&&this.startDawn()}const o=this.slots[this.slotOf(this.sideIndex)];if(!this.anim&&!o.ready){o.broken||this.poll();return}if(this.paused&&!e){this.chained=!1,this.setGrainStill(!0);return}if(!e&&this.lastDraw&&t-this.lastDraw<J-2){this.kick();return}const c=this.last?Math.min(.05,(t-this.last)/1e3):0;this.last=t;const h=this.tween;if(h){const l=Math.min(1,Math.max(0,(t-h.t0)/h.ms));this.dimCur=h.a+(h.b-h.a)*h.ease(l),l>=1&&this.endTween()}else this.dimCur+=(this.dimWant-this.dimCur)*(1-Math.exp(-c*4));let v=1,p=this.sideIndex,d=p,y=-1;const g=this.anim;if(g&&(v=kt(g,t),p=g.from,d=g.to,Ft(g,t))){const l=W(g);this.sideIndex=l,this.anim=null,p=d=l,v=1,y=l,this.slots[this.slotOf(l)].budget.pause(),this.sizeRT(),this.dirtyA=!0}const E=this.slotOf(p),m=this.slotOf(d);let u=0;const A=this.dawn;if(!g&&A){const l=ie(A,t);l>=1?this.dawn=null:u=ne(l)}const L=!!this.dawn,b=!!this.anim,_=b&&this.slots[m].budget.scale<this.slots[E].budget.scale?this.slots[m].budget:this.slots[E].budget,S=!this.reducedMotion&&!_.still&&this.visible&&!document.hidden,x=!!this.tween||Math.abs(this.dimWant-this.dimCur)>.002,T=this.dimCur>.99&&!x&&!b,f=this.mouse,G=b?K.io(v):1,rt=F(p)+(F(d)-F(p))*G,ot=this.slots[E].scene.sway,Tt=ot+(this.slots[m].scene.sway-ot)*G;this.sway+=(Tt-this.sway)*(1-Math.exp(-c*6)),S&&!T&&(this.time+=c);const U=S?this.sway:0,H=1-Math.exp(-c*3.4);f.sx+=(f.x*U-f.sx)*H,f.sy+=(f.y*U-f.sy)*H,f.son+=(f.on-f.son)*H;const V=C[0]+Math.sin(rt)*it,X=C[2]-Math.cos(rt)*it,Q=C[0]-V,Z=C[2]-X,Lt=Math.min(1,18/Math.hypot(Q,Z)),O=(f.sx*.2+(S?Math.sin(this.time*.13)*.02*this.sway:0))*Lt,At=-f.sy*.28;this.camTgt[0]=V,this.camTgt[1]=C[1]+he,this.camTgt[2]=X,this.camPos[0]=V+Q*Math.cos(O)-Z*Math.sin(O),this.camPos[1]=Math.max(.22,C[1]+At),this.camPos[2]=X+Q*Math.sin(O)+Z*Math.cos(O);const $=l=>l===0?0:this.inset/k,at=$(p)+($(d)-$(p))*G;this.view[0]=this.canvas.width/2,this.view[1]=(this.canvas.height-at)/2,this.view[2]=Math.max(1,this.canvas.height-at);const Y={from:p,to:d,fromSlot:E,toSlot:m,p:v,turning:b,live:S,k:U},ht=e||this.dirtyA||b||this.warm.length>0||S&&this.dimCur<mt,lt=ht;lt&&(this.chained||_.pause(),_.begin());const I=this.rt;if(ht){if(i.bindFramebuffer(i.FRAMEBUFFER,I.fb),i.disable(i.BLEND),this.warm.length){i.viewport(0,0,1,1);for(const l of this.warm.splice(0))this.drawScene(l,this.sideOfSlot(l),0,Y)}i.viewport(0,0,I.w,I.h),this.drawScene(E,p,0,Y),b&&(i.enable(i.BLEND),i.blendFunc(i.SRC_ALPHA,i.ONE_MINUS_SRC_ALPHA),this.drawScene(m,d,1,Y),i.disable(i.BLEND)),this.dirtyA=!1}const N=this.slots[E],B=this.slots[m];i.bindFramebuffer(i.FRAMEBUFFER,null),i.viewport(0,0,this.canvas.width,this.canvas.height),this.bind(r.program),i.activeTexture(i.TEXTURE0),i.bindTexture(i.TEXTURE_2D,I.tex),i.uniform2f(s.uRes,this.canvas.width,this.canvas.height),i.uniform1f(s.uDim,this.dimCur),i.uniform3fv(s.uRampA,N.ramp),i.uniform3fv(s.uRampB,B.ramp),i.uniform3fv(s.uWaterA,N.water),i.uniform3fv(s.uWaterB,B.water),i.uniform2f(s.uWet,N.wet,B.wet),i.uniform2f(s.uLite,N.scene.light?1:0,B.scene.light?1:0),i.uniform3fv(s.uPaper,xe),i.uniform2f(s.uAdapt,u,this.shownLight?1:0),i.drawArrays(i.TRIANGLES,0,3),lt?(_.end(t,this.revealed),this.chained=!0):this.chained=!1,this.lastDraw=t,this.drawnCount++,this.revealed||(this.revealed=!0,this.canvas.style.backgroundImage="none",this.snapReveal?Et(this.canvas,"opacity",""):this.canvas.style.opacity="");const ct=S&&this.dimCur<mt;this.setGrainStill(!ct),b||L||x||this.pendingTurn>=0||this.compiling>=0||ct?this.kick():this.chained=!1,y>=0&&(this.onTurn({type:"end",side:y}),this.dawnWait&&this.startDawn(),this.cinemapLightWait!==null&&this.applyCinemapLight(this.cinemapLightWait))}sideOfSlot(t){if(t===this.cinemapDaySlot)return M;const e=this.lightOf.indexOf(t);return e>=0?e:t}drawScene(t,e,i,s){const r=this.gl,a=this.slots[t],o=a?.u;if(!a?.linked||!o)return;const c=this.mouse,h=this.canvas;this.bind(a.linked.program),r.uniform2f(o.uRes,h.width,h.height),r.uniform2f(o.uQ,this.rt.w/h.width,this.rt.h/h.height),r.uniform2f(o.uMouse,c.px/k,(h.height*k-c.py)/k),r.uniform1f(o.uTime,this.time),r.uniform1f(o.uMotion,s.live?1:0),r.uniform1f(o.uMouseOn,c.son*s.k),r.uniform1f(o.uExpo,1),r.uniform1f(o.uTh,F(e)),r.uniform1f(o.uCHo,a.scene.camH-C[1]),r.uniform1f(o.uTurning,s.turning?1:0),r.uniform3fv(o.uCamPos,this.camPos),r.uniform3fv(o.uCamTgt,this.camTgt),r.uniform3fv(o.uView,this.view),r.uniform4f(o.uSeam,(F(s.from)+F(s.to))/2,Math.sign(s.to-s.from)||1,s.turning?pt(0,.16,s.p):0,s.turning?pt(.5,.9,s.p):0),r.uniform1i(o.uSide,i),r.drawArrays(r.TRIANGLES,0,3)}}export{Se as H,Ae as a};
