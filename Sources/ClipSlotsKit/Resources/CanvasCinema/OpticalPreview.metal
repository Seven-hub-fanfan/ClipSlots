#include <metal_stdlib>
using namespace metal;

// Fixed metric studio. Scene units are metres; near mode scales the *entire*
// comparison scene explicitly and is shared by A and B.
struct Hit { float t; float3 n; float3 color; float rough; float emission; };
float hash(float2 p) { return fract(sin(dot(p,float2(127.1,311.7))) * 43758.5453); }
void sphere(float3 ro,float3 rd,float3 center,float3 radius,float3 color,float rough,thread Hit& h) {
    float3 o=(ro-center)/radius, d=rd/radius;
    float a=dot(d,d), b=dot(o,d), c=dot(o,o)-1, disc=b*b-a*c;
    if(disc<0) return;
    float t=(-b-sqrt(disc))/a;
    if(t>0.001 && t<h.t) {
        h={t,normalize((ro+rd*t-center)/(radius*radius)),color,rough,0};
    }
}
void box(float3 ro,float3 rd,float3 center,float3 extent,float3 color,float rough,thread Hit& h) {
    float3 inv=1.0/rd, q=(center-ro)*inv, r=abs(inv)*extent;
    float3 lo=q-r, hi=q+r;
    float t=max(lo.x,max(lo.y,lo.z)), end=min(hi.x,min(hi.y,hi.z));
    if(t>0.001 && t<end && t<h.t) {
        float3 n=-sign(rd)*step(lo.yzx,lo.xyz)*step(lo.zxy,lo.xyz);
        h={t,n,color,rough,0};
    }
}
Hit intersect(float3 ro,float3 rd) {
    Hit h={1000,float3(0,0,-1),float3(0.055,0.075,0.073),0.8,0};
    // Back wall and practical lights, all 7m behind the pupil.
    if(rd.z>0.0001) {
        float t=(7-ro.z)/rd.z; float3 p=ro+rd*t;
        if(t>0.001) {
            float panel=0.007*step(0.94,fract((p.x+20)*2.8));
            float3 wall=mix(float3(0.018,0.033,0.028),float3(0.05,0.095,0.075),smoothstep(-2.,2.,p.y));
            h={t,float3(0,0,-1),wall-panel,0.9,0};
            // High-frequency slats and small warm emitters visibly resolve with deep focus.
            float2 cell=float2(fract((p.x+20)*1.65)-0.5,fract((p.y+20)*1.85)-0.5);
            float glow=1-smoothstep(0.040,0.047,length(cell));
            if(p.y>-.65 && p.y<2.5 && abs(p.x)<6 && glow>0) {
                h.color=mix(h.color,float3(1.0,.67,.30),glow);
                h.emission=glow*5.5;
            }
        }
    }
    if(rd.y<-.00001) {
        float t=(-.67-ro.y)/rd.y; float3 p=ro+rd*t;
        if(t>.001 && t<h.t) {
            float seam=step(.991,fract(p.x*1.4))+step(.991,fract(p.z*1.4));
            float shadow=exp(-dot(p.xz-float2(0,3),p.xz-float2(0,3))*4.)*.32;
            float stone=hash(floor(p.xz*500.))*.008;
            h={t,float3(0,1,0),(float3(.115,.135,.12)+stone)*(1-shadow)-seam*.005,.45,0};
        }
    }
    // Plinth, sculptural ceramic bottle and brushed brass orb at the focus plane.
    box(ro,rd,float3(0,-.52,3.10),float3(.62,.15,.38),float3(.16,.20,.18),.62,h);
    box(ro,rd,float3(0,-.353,3.08),float3(.65,.018,.41),float3(.55,.57,.48),.35,h);
    sphere(ro,rd,float3(-.17,-.04,3.00),float3(.225,.31,.19),float3(.72,.29,.12),.36,h);
    box(ro,rd,float3(-.17,.22,3.0),float3(.095,.13,.085),float3(.72,.29,.12),.36,h);
    sphere(ro,rd,float3(-.17,.354,3.0),float3(.10,.018,.09),float3(.045,.036,.025),.8,h);
    sphere(ro,rd,float3(.30,-.18,2.99),float3(.17),float3(.68,.46,.14),.12,h);
    // Small textured focus card adds real detail at exactly 3m.
    box(ro,rd,float3(.12,.17,3.05),float3(.12,.14,.008),float3(.86,.86,.76),.8,h);
    if(h.t<100) {
        float3 p=ro+rd*h.t;
        if(abs(p.z-3.042)<.002 && p.x>0 && p.x<.24 && p.y>.03 && p.y<.31) {
            float rings=step(.5,fract(length((p.xy-float2(.12,.17))*float2(1,1))*110));
            h.color=mix(float3(.08,.10,.08),float3(.86,.86,.76),rings);
        }
    }
    // Near occluders: leaves and slender stems at distinct 1.4–1.8m depths.
    box(ro,rd,float3(-.64,-.18,1.7),float3(.012,.49,.012),float3(.07,.14,.10),.7,h);
    sphere(ro,rd,float3(-.65,.15,1.7),float3(.23,.075,.065),float3(.16,.31,.19),.6,h);
    sphere(ro,rd,float3(-.83,-.10,1.58),float3(.20,.085,.07),float3(.11,.24,.15),.6,h);
    sphere(ro,rd,float3(.91,-.36,1.45),float3(.34,.10,.13),float3(.12,.26,.18),.6,h);
    return h;
}
float3 radiance(float3 ro,float3 rd) {
    Hit h=intersect(ro,rd);
    if(h.emission>0) return h.color*h.emission;
    float3 p=ro+rd*h.t;
    float3 toKey=float3(-2,3,1.4)-p;
    float3 key=normalize(toKey);
    float3 fill=normalize(float3(3,1,2)-p);
    Hit shadow=intersect(p+h.n*.003,key);
    float visibility=shadow.t<length(toKey) ? .18 : 1.;
    float diffuse=.065+1.3*max(0.,dot(h.n,key))*visibility+.14*max(0.,dot(h.n,fill));
    float spec=pow(max(0.,dot(h.n,normalize(key-rd))),mix(100.,14.,h.rough))*visibility;
    float rim=pow(1-max(0.,dot(h.n,-rd)),3.)*.16;
    float3 result=h.color*diffuse+spec*float3(1.4,1.15,.8)*(1-h.rough)+rim*float3(.06,.18,.12);
    if(h.rough<.4) {
        float3 reflected=reflect(rd,h.n);
        Hit reflectedHit=intersect(p+h.n*.003,reflected);
        float3 environment=reflectedHit.color*(.3+reflectedHit.emission);
        // Large studio softboxes reflected by glossy surfaces.
        environment+=float3(1.8,1.7,1.45)*pow(max(0.,dot(reflected,normalize(float3(-1,2,-1)))),12.);
        environment+=float3(.25,.48,.45)*pow(max(0.,dot(reflected,normalize(float3(2,1,0)))),20.);
        float fresnel=.035+.965*pow(1-max(0.,dot(h.n,-rd)),5.);
        float metallic=h.rough<.2 ? .82 : 0.;
        result=mix(result,environment*mix(float3(1),h.color,metallic),max(fresnel,metallic)*(.7-h.rough));
    }
    return result;
}
float2 pupil(float i,float count,float random,float blades,float openness) {
    float theta=6.283185307*(i*.61803398875+random);
    float radius=sqrt((i+.5)/count);
    // Circular wide-open pupil; simplified polygon only when stopped down.
    if(blades>=3) {
        float a=3.14159265/blades;
        float polygon=cos(a)/cos(fmod(theta+1000*a,2*a)-a);
        radius*=mix(polygon,1.,smoothstep(.70,1.,openness));
    }
    return radius*float2(cos(theta),sin(theta));
}
kernel void cinemaPreview(device uchar4* output [[buffer(0)]],
                          constant float4* u [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    uint w=uint(u[1].x), h=uint(u[1].y);
    if(gid.x>=w || gid.y>=h) return;
    float2 uv=(float2(gid)+.5)/float2(w,h)-.5; uv.y=-uv.y;
    float3 target=float3(uv*u[0].xy*u[0].z,u[0].z);
    float3 sum=0; uint samples=uint(u[1].z);
    float random=hash(float2(gid));
    for(uint i=0;i<samples;i++) {
        float2 ap=pupil(float(i),float(samples),random,u[3].x,u[3].y);
        ap.x/=u[1].w; // Illustrative anamorphic oval pupil; not a measured PSF.
        // Helios character changes off-axis pupil, never rotates the in-focus scene.
        float field=saturate(length(uv)*1.6)*u[2].w*u[3].y*u[3].y;
        if(field>0) {
            float angle=atan2(uv.y,uv.x);
            ap.x*=1-field*.70;
            ap=float2(cos(angle)*ap.x-sin(angle)*ap.y,sin(angle)*ap.x+cos(angle)*ap.y);
        }
        float3 origin=float3(ap*u[0].w,0);
        float2 jitter=float2(hash(float2(i,gid.x)),hash(float2(gid.y,i)))-.5;
        float3 point=target+float3(jitter/float2(w,h)*u[0].xy*u[0].z,0);
        sum+=radiance(origin/u[3].w,normalize(point-origin));
    }
    float3 color=sum/float(samples);
    // Source-conditioned veiling glare / streak character; artist profiles are disclosed in UI.
    if(u[2].y>0 || u[2].z>0) {
        for(int j=-2;j<=2;j++) {
            float2 light=float2(float(j)*1.21+.30,.81);
            float2 screen=light/7./u[0].xy;
            float2 delta=uv-screen;
            color+=float3(.22,.40,.50)*u[2].y*exp(-abs(delta.y)*340.)*exp(-abs(delta.x)*3.);
            color+=float3(.65,.44,.24)*u[2].z*exp(-dot(delta,delta)*15.);
        }
    }
    color*=float3(1+u[2].x,1,1-u[2].x);
    color=color/(color+.65); // Same exposure and display transform for every preset.
    color=pow(max(color,0.),float3(1./2.2));
    color+=(hash(float2(gid)*1.17)-.5)*u[3].z*(.4+color);
    output[gid.y*w+gid.x]=uchar4(uchar3(clamp(color,0.,1.)*255.),255);
}

// Reference photograph projected on two planes at 1.5m and 7m. Shoot the
// same perspective rays for every rig. The sharply focused plate is sampled
// once and composited over the integrated, defocused background.
kernel void cinemaPhotoPreview(device uchar4* output [[buffer(0)]],
                               constant float4* u [[buffer(1)]],
                               texture2d<float> subject [[texture(0)]],
                               texture2d<float> background [[texture(1)]],
                               uint2 gid [[thread_position_in_grid]]) {
    uint w=uint(u[1].x), h=uint(u[1].y);
    if(gid.x>=w || gid.y>=h) return;
    constexpr sampler edge(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    constexpr sampler transparent(coord::normalized, address::clamp_to_zero, filter::linear, mip_filter::linear);
    const float2 plateGate=float2(36.,20.25)/(35.*1500./(1500.-35.));
    float2 uv=(float2(gid)+.5)/float2(w,h)-.5;
    float2 plateScale=u[0].xy/plateGate;
    float2 center=.5+uv*plateScale;
    float lod=max(0.,log2(max(.001,plateScale.x*float(background.get_width())/float(w))));
    // The supplied bust continues below the crop. Extend the last row to
    // preserve the silhouette when a wider camera gate fits more of the room.
    float4 fg=subject.sample(transparent,float2(center.x,min(center.y,.997)),level(lod));
    float3 scene=0;
    if(fg.a<.999) {
        float random=hash(float2(gid));
        uint samples=uint(u[1].z);
        const float relativeDepth=1./u[0].z-1./7.;
        for(uint i=0;i<samples;i++) {
            float2 ap=pupil(float(i),float(samples),random,u[3].x,u[3].y);
            ap.x/=u[1].w;
            if(u[2].w>0.) {
                float angle=atan2(uv.y,uv.x);
                ap.x*=1.-u[2].w*saturate(length(uv)*1.6)*u[3].y*u[3].y;
                ap=float2(cos(angle)*ap.x-sin(angle)*ap.y,sin(angle)*ap.x+cos(angle)*ap.y);
            }
            float2 q=center+ap*u[0].w*relativeDepth/plateGate;
            float beyond=length(q-clamp(q,0.,1.));
            // Exterior of the supplied frame has no observational image data.
            // Taper into a soft extension of the room without mirroring people.
            float3 color=background.sample(edge,q,level(lod+min(4.,beyond*24.))).rgb;
            color=mix(color,float3(.025,.036,.043),smoothstep(0.,.35,beyond)*.72);
            scene+=color;
        }
        scene/=float(samples);
    }
    float3 color=mix(scene,fg.rgb,saturate(fg.a));
    float2 lamp=center-float2(.68,.055);
    color+=float3(.22,.40,.50)*u[2].y*exp(-abs(lamp.y)*440.)*exp(-abs(lamp.x)*5.);
    color+=float3(.34,.22,.13)*u[2].z*exp(-dot(lamp,lamp)*12.);
    color*=float3(1+u[2].x,1,1-u[2].x);
    color=select(12.92*color,1.055*pow(max(color,0.),float3(1./2.4))-.055,color>.0031308);
    color+=(hash(float2(gid)*1.17)-.5)*u[3].z*(.4+color);
    output[gid.y*w+gid.x]=uchar4(uchar3(clamp(color,0.,1.)*255.),255);
}
