function x(n,d){return n=n-0,b()[n]}import*as t from"three";const S=x(0),A=x(1);function b(){const n=[`
attribute vec4 iPos; // xyz 中心，w 大小（米）
attribute vec4 iCol; // rgb，a 透明度
varying vec2 vUv; varying vec4 vCol;
void main() {
  vUv = uv; vCol = iCol;
  vec4 mv = viewMatrix * vec4(iPos.xyz, 1.0);
  mv.xy += position.xy * iPos.w;
  gl_Position = projectionMatrix * mv;
}`,`
uniform float uSoft;
varying vec2 vUv; varying vec4 vCol;
void main() {
  float d = length(vUv - 0.5) * 2.0; if (d > 1.0) discard;
  float a = vCol.a * pow(1.0 - d, uSoft);
  gl_FragColor = vec4(vCol.rgb, a);
}`,"InstancedBufferGeometry","PlaneGeometry","setAttribute","position","attributes","InstancedBufferAttribute","setUsage","DynamicDrawUsage","instanceCount","ShaderMaterial","AdditiveBlending","NormalBlending","toneMapped","frustumCulled","renderOrder","raycast","userData","clearUpdateRanges","addUpdateRange","needsUpdate","visible","dispose"];return b=function(){return n},b()}function B(n,{cap:d=600,additive:u=!1,soft:e=1.5,name:h="粒子",order:y=8}={}){const r=new t[x(2)],l=new t[x(3)](1,1);r.index=l.index,r[x(4)](x(5),l[x(6)][x(5)]),r[x(4)]("uv",l[x(6)].uv);const s=new Float32Array(d*4),c=new Float32Array(d*4),m=new t[x(7)](s,4)[x(8)](t[x(9)]),g=new t[x(7)](c,4)[x(8)](t[x(9)]);r[x(4)]("iPos",m),r[x(4)]("iCol",g),r[x(10)]=0;const f=new t[x(11)]({uniforms:{uSoft:{value:e}},vertexShader:S,fragmentShader:A,transparent:!0,depthWrite:!1,blending:u?t[x(12)]:t[x(13)]});f[x(14)]=!1;const a=new t.Mesh(r,f);a.name=h,a[x(15)]=!1,a[x(16)]=y,a[x(17)]=()=>{},a[x(18)].fx=!0,n.add(a);let o=0;return{mesh:a,get count(){return o},cap:d,begin(){o=0},push(v,w,C,p,M,U,P,_){if(o>=d||_<=.002||p<=0)return;const i=o*4;s[i]=v,s[i+1]=w,s[i+2]=C,s[i+3]=p,c[i]=M,c[i+1]=U,c[i+2]=P,c[i+3]=_,o++},end(){r[x(10)]=o;for(const v of[m,g])v[x(19)]?.(),v[x(20)]?.(0,Math.max(4,o*4)),v[x(21)]=!0;a[x(22)]=o>0},dispose(){a.parent?.remove(a),r[x(23)](),f[x(23)](),l[x(23)]()}}}function D(n,d=0,u=0){let e=Math.imul((n|0)^2654435769,2246822507)^Math.imul((d|0)+2135587861,3266489909)^Math.imul((u|0)+374761393,668265263);return e^=e>>>15,e=Math.imul(e,739982445),e^=e>>>12,(e>>>0)/4294967296}export{D as h3,B as particlePool};
