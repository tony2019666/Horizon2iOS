// SPDX-License-Identifier: GPL-3.0-only
// Original depth-based ray tracing for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

// Trace the camera's visible depth. This mesh has no geometry behind
// the camera or behind foreground surfaces. A miss contributes no light.
#include <metal_stdlib>
#include <metal_raytracing>
#include "grid.h"
using namespace metal;
using namespace raytracing;
struct Params {
    float4 view, sun;
    uint4 flags;
};
constant uint cols=FH2_RAY_COLS, rows=FH2_RAY_ROWS;
constant uint2 dims=uint2(FH2_RAY_WIDTH,FH2_RAY_HEIGHT);
constant float2 rayStep=1.f/float2(FH2_RAY_WIDTH,FH2_RAY_HEIGHT);
inline float axial(texture2d<float,access::read> depth,float2 uv,constant Params& c) {
    uint2 size=uint2(depth.get_width(),depth.get_height());
    float r=depth.read(min(uint2(saturate(uv)*float2(size)),size-1)).x;
    if(!isfinite(r)||r<=0.f||(c.sun.w==0.f&&r>1.f))return 0.f;
    float z=c.sun.w>0.f?r:1.f/(c.view.z*r+c.view.w);
    return z>=.08f&&z<=350.f ? z : 0.f;
}
inline float3 point(texture2d<float,access::read> depth,float2 uv,constant Params& c) {
    return float3((uv.x*2.f-1.f)*c.view.x*c.view.y,(1.f-2.f*uv.y)*c.view.x,1.f)*axial(depth,uv,c);
}
inline bool adjacent(float a,float b) {
    return min(a,b)>0.f&&abs(a-b)<max(.025f,min(a,b)*.065f);
}
inline void trianglePatch(device packed_float3* p,float3 a,float3 b,float3 c) {
    bool connected=adjacent(a.z,b.z)&&adjacent(a.z,c.z)&&adjacent(b.z,c.z);
    // Degenerate triangles are replaced every build, never refitted.
    p[0]=a;p[1]=connected?b:a;p[2]=connected?c:a;
}
kernel void liveMesh(texture2d<float,access::read> d [[texture(0)]],
                     device packed_float3* vertices [[buffer(0)]],
                     constant Params& c [[buffer(1)]],
                     uint2 p [[thread_position_in_grid]]) {
    if(p.x>=cols||p.y>=rows)return;
    float2 scale=1.f/float2(cols,rows),uv=float2(p)*scale;
    float3 a=point(d,uv,c),b=point(d,uv+float2(scale.x,0),c);
    float3 e=point(d,uv+float2(0,scale.y),c),f=point(d,uv+scale,c);
    device packed_float3* dst=vertices+(p.y*cols+p.x)*6;
    trianglePatch(dst,a,b,e);trianglePatch(dst+3,e,b,f);
}
inline float3 reflectedColor(float3 incoming,float3 normal,float3 sample,float tag) {
    float angle=saturate(1.f+dot(incoming,normal));
    float edge=angle*angle;edge*=edge*angle;
    // Linear reflectance with a modest glass/clearcoat distinction. A
    // mixed-material car mask must still show reflections at grazing angles.
    float base=tag<.375f?.075f:tag<.75f?.14f:.09f;
    float reflectance=mix(base,tag<.375f?.38f:.56f,edge);
    float3 rgb=max(sample,0.f)*reflectance;
    float peak=max(max(rgb.x,rgb.y),rgb.z);
    // Preserve the hue of overbright sources. A failed ray never overrides
    // the unmodified game surface.
    return rgb*(1.25f/max(1.25f,peak));
}
kernel void liveTrace(primitive_acceleration_structure accel [[buffer(0)]],
                      constant Params& c [[buffer(1)]],
                      device atomic_uint* counts [[buffer(2)]],
                      texture2d<float,access::read> d [[texture(0)]],
                      texture2d<half,access::read> scene [[texture(1)]],
                      texture2d<half,access::read> mask [[texture(2)]],
                      texture2d<half,access::write> indirect [[texture(3)]],
                      uint2 p [[thread_position_in_grid]]) {
    if(any(p>=dims))return;
    bool shadows=bool(c.flags.x),stats=bool(c.flags.y);
    float tag=float(mask.read(p).x);
    bool glossy=tag>=.125f;
    if((!shadows&&!glossy)||any(p==0)||any(p==dims-1)){
        indirect.write(half4(0),p);return;
    }
    float2 uv=(float2(p)+.5f)*rayStep;
    float3 a=point(d,uv,c);
    if(a.z<=0){indirect.write(half4(0),p);return;}
    // Two depth pixels in each direction. Require a continuous surface
    // on *both* sides so outlines do not create artificial mirror slopes.
    float2 x=float2(.5f*rayStep.x,0),y=float2(0,.5f*rayStep.y);
    float3 l=point(d,uv-x,c),r=point(d,uv+x,c),t=point(d,uv-y,c),b=point(d,uv+y,c);
    if(!adjacent(a.z,l.z)||!adjacent(a.z,r.z)||!adjacent(a.z,t.z)||!adjacent(a.z,b.z)){
        indirect.write(half4(0),p);return;
    }
    float3 n=cross(r-l,b-t);
    if(dot(n,n)<1.e-17f){indirect.write(half4(0),p);return;}
    n=normalize(n);
    if(dot(n,a)>0.f)n=-n;
    float bias=max(.012f,a.z*.003f);
    float3 origin=a+n*bias;
    intersector<triangle_data> engine;
    engine.assume_geometry_type(geometry_type::triangle);
    engine.force_opacity(forced_opacity::opaque);
    float shade=0.f;
    if(shadows&&dot(n,c.sun.xyz)>.05f){
        if(stats)atomic_fetch_add_explicit(counts+3,1u,memory_order_relaxed);
        engine.accept_any_intersection(true);
        ray sunRay(origin,c.sun.xyz,bias,120.f);
        auto block=engine.intersect(sunRay,accel);
        if(block.type==intersection_type::triangle){
            shade=1.f;
            if(stats)atomic_fetch_add_explicit(counts+1,1u,memory_order_relaxed);
        }
    }
    float3 rgb=0.f;
    if(glossy){
        if(stats)atomic_fetch_add_explicit(counts,1u,memory_order_relaxed);
        engine.accept_any_intersection(false);
        float3 incoming=normalize(a),dir=reflect(incoming,n);
        ray shine(origin,dir,2.f*bias,100.f);
        auto hit=engine.intersect(shine,accel);
        if(hit.type==intersection_type::triangle){
            float3 q=origin+dir*hit.distance;
            float2 at=float2(q.x/(c.view.x*c.view.y),-q.y/c.view.x)*(.5f/max(q.z,.08f))+.5f;
            if(q.z>=.08f&&all(at>=0)&&all(at<1)&&adjacent(q.z,axial(d,at,c))){
                uint2 size=uint2(scene.get_width(),scene.get_height());
                half4 v=scene.read(min(uint2(at*float2(size)),size-1));
                if(v.a==1.h&&all(isfinite(v.rgb))&&all(v.rgb>=0.h)){
                    rgb=reflectedColor(incoming,n,float3(v.rgb),tag);
                    if(stats)atomic_fetch_add_explicit(counts+2,1u,memory_order_relaxed);
                }
            }
        }
    }
    indirect.write(half4(half3(rgb),half(shade)),p);
}
