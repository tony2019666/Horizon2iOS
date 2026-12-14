// SPDX-License-Identifier: GPL-3.0-only
// Original HDR module for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#include <metal_stdlib>
#include "range.h"
using namespace metal;
constant float3 weights=float3(.2126,.7152,.0722);
inline float peak(float3 c){return max(max(c.x,c.y),c.z);}
inline float3 linearRGB(half3 c){
    float3 v=saturate(float3(c));
    return select(v/12.92f,powr((v+.055f)/1.055f,float3(2.4f)),v>.04045f);
}
inline bool valid(half4 v){
    return v.a==1.h&&all(as_type<ushort3>(v.rgb)<ushort3(0x7c00));
}
// The top controls are drawn above the game, so the sky continues to
// the first row. Feather into the lower HUD from the scene side only.
inline float sceneWeight(float2 uv){
    float foot=1.f-smoothstep(.905f,.945f,uv.y);
    float sides=smoothstep(.215f,.255f,abs(uv.x-.5f));
    return foot*(1.f-sides*smoothstep(.58f,.64f,uv.y));
}
// The contrast test has a 12-texel radius. Extend the nearest texel
// outside the viewport, with matching taps on the inverted source.
inline uint2 tap(int2 p){
    return uint2(clamp(p,int2(0),int2(1279,719)));
}
inline float direct(float y,float3 lin){
    return smoothstep(.50f,.88f,dot(lin,weights))*max(0.f,min(y,FH2_MASTER_HEADROOM)/max(peak(lin),.01f)-1.f);
}
// At least three sides of a small source must be darker. This excludes
// broad skies, smooth gradients and most silhouette edges. Invalid nearby
// pre-combine pixels cannot stand in for shadow.
inline float second(float4 v){
    float2 hi=max(v.xy,v.zw),lo=min(v.xy,v.zw);
    return max(min(hi.x,hi.y),max(lo.x,lo.y));
}
#include "daylight.inc"
// The exposed input already combines linear scene and bloom under the
// guest's exposure meter and is normalized by its filmic white. Separate
// channel peaks retain saturated light that a luma-only threshold misses.
// The stored value is additional gain applied to the graded color, so no
// new hue is introduced, even when MetalFX changes the display resolution.
kernel void fh2high(texture2d<half,access::read> raw [[texture(0)]],
                    texture2d<half,access::write> out [[texture(1)]],
                    texture2d<half,access::read> color [[texture(2)]],
                    uint2 p [[thread_position_in_grid]]) {
    if(p.x>=1280 || p.y>=720)return;
    uint2 q=uint2(1279,719)-p;
    half4 v=raw.read(q);
    float3 light=float3(v.rgb);
    float energy=peak(light), gain=0;
    float2 uv=(float2(p)+.5f)/float2(1280,720);
    if(valid(v)&&energy>.12f&&sceneWeight(uv)>0.f){
        half3 center=color.read(p).rgb;
        float y=dot(light,weights);
        float3 lin=linearRGB(center);
        float b=peak(lin);
        if(y>1.f)gain=direct(y,lin);
        if(b>.37f){
            float3 hue=light/energy;
            float hueError=peak(abs(hue-lin/b));
            float agree=(1.f-smoothstep(.30f,.67f,hueError))*smoothstep(.37f,.64f,b);
            if(agree>0.f){
                gain=max(gain,daylight(light,energy,lin,b,agree));
                const int2 offset[4]={int2(12,0),int2(-12,0),int2(0,12),int2(0,-12)};
                float4 ring,graded;
                bool good=true;
                // Each lane that rejects the vertical pair has either an
                // invalid neighbor or two bright neighbors. The horizontal
                // taps cannot change the answer. Only branch when all
                // active lanes agree. Keep the normal full test below.
                for(int i=2;i<4;i++){
                    half4 n=raw.read(tap(int2(q)+offset[i]));
                    good=good&&valid(n);
                    ring[i]=peak(float3(n.rgb));
                }
                if(simd_all(!good||min(ring.z,ring.w)>=.6f*energy)){
                    out.write(half4(half(gain)),p);
                    return;
                }
                for(int i=0;i<2;i++){
                    half4 n=raw.read(tap(int2(q)+offset[i]));
                    good=good&&valid(n);
                    ring[i]=peak(float3(n.rgb));
                }
                // If the second brightest neighbor is at least 60% of
                // the center then contrast <= .40, below smoothstep's .43
                // start. Keep the direct gain and skip four graded taps.
                if(!good||second(ring)>=.6f*energy){out.write(half4(half(gain)),p);return;}
                // Require a peak in both planes. Never key off white text
                // or a bright SDR pixel in the absence of scene energy.
                float contrast=1.f-second(ring)/energy;
                float local=smoothstep(.43f,.84f,contrast);
                for(int i=0;i<4;i++)
                    graded[i]=peak(float3(color.read(tap(int2(p)-offset[i])).rgb));
                float edge=smoothstep(.04f,.24f,peak(float3(center))-second(graded));
                float shoulder=smoothstep(.12f,.31f,energy);
                float target=1.25f+1.65f*smoothstep(.16f,1.05f,energy);
                // Carry super-white source channels past the former 2x ceiling.
                // Preserve the existing response to scene peaks below 2.
                float excess=clamp(energy-2.f,0.f,FH2_MASTER_HEADROOM-2.f);
                float boost=agree*local*edge*shoulder*min(2.55f+excess/b,(target+excess)/b-1.f);
                gain=max(gain,boost);
            }
        }
    }
    out.write(half4(half(gain)),p);
}
struct Stage {float4 pos [[position]]; float2 uv;};
vertex Stage fh2vert(constant float4& rect [[buffer(0)]],uint idx [[vertex_id]]) {
    float2 uv=float2(idx&1,idx>>1);
    return {float4(rect.xy+rect.zw*uv,0,1),uv};
}
inline half4 compose(float3 lin,float gain,float2 uv,float edr) {
    // Don't interpolate a bright rim into dark areas on the scaled output.
    float b=peak(lin);
    if(edr>1.f&&gain>0.f&&b>.35f){
        // Apply the feather once, after sampling the gain at display resolution.
        float g=gain*smoothstep(.35f,.5f,b)*sceneWeight(uv);
        lin*=min(1.f+g,edr/b);
    }
    return half4(half3(min(lin,edr)),1.h);
}
// The reference scene is still 203/1000. Use the same uncalibrated
// source for the preview and output. One scalar per pixel preserves hue.
inline half4 calibrated(half4 src, constant FH2Calibration& cal) {
    float3 c=float3(src.rgb);
    float r=peak(c);
    float scale=cal.white;
    if (r>1.f) {
        float t=saturate((r-1.f)/(FH2_MASTER_HEADROOM-1.f));
        scale=mix(cal.white,cal.peak,t)/r;
    } else if(r<.25f && cal.shadows!=0.f) {
        scale*=exp2(cal.shadows*(1.f-smoothstep(0.f,.25f,r)));
    }
    return half4(half3(c*scale),1.h);
}
fragment half4 fh2present(Stage in [[stage_in]],texture2d<half> color [[texture(0)]],
             texture2d<half> high [[texture(1)]],constant FH2Calibration& cal [[buffer(0)]]) {
    constexpr sampler bilinear(coord::normalized,filter::linear,address::clamp_to_edge);
    float3 lin=linearRGB(color.sample(bilinear,in.uv).rgb);
    return calibrated(compose(lin,float(high.sample(bilinear,in.uv).x),in.uv,FH2_MASTER_HEADROOM),cal);
}
// A sparse, matched guest-grid comparison to the previous luma-only curve.
// The presenter may resample the color image. This measures signal, not nits.
kernel void fh2measure(texture2d<half,access::read> color [[texture(0)]],
                       texture2d<half,access::read> high [[texture(1)]],
                       texture2d<half,access::read> raw [[texture(2)]],
                       device atomic_uint* bins [[buffer(0)]],
                       constant FH2Calibration& cal [[buffer(1)]],
                       uint2 i [[thread_position_in_grid]]) {
    if(i.x>=320 || i.y>=180)return;
    uint2 p=i*4+uint2(2);
    half4 v=raw.read(uint2(1279,719)-p);
    if(!valid(v))return;
    float3 light=float3(v.rgb);
    float energy=peak(light);
    if(energy<=.12f)return;
    float y=dot(light,weights);
    atomic_fetch_add_explicit(bins+4,1u,memory_order_relaxed);
    atomic_fetch_max_explicit(bins+8,uint(round(energy*1000.f)),memory_order_relaxed);
    if(y>1.f)atomic_fetch_add_explicit(bins,1u,memory_order_relaxed);
    float2 uv=(float2(p)+.5f)/float2(1280,720);
    float3 lin=linearRGB(color.read(p).rgb);
    float3 c=float3(calibrated(compose(lin,float(high.read(p).x),uv,FH2_MASTER_HEADROOM),cal).rgb);
    float white=float(half(cal.white));
    float result=peak(c);
    if(result<=white){
        atomic_fetch_add_explicit(bins+6,1u,memory_order_relaxed);
        return;
    }
    atomic_fetch_add_explicit(bins+1,1u,memory_order_relaxed);
    if(dot(c,weights)>white+.0001f)atomic_fetch_add_explicit(bins+2,1u,memory_order_relaxed);
    atomic_fetch_max_explicit(bins+3,uint(round(result*1000.f)),memory_order_relaxed);
    if(y<=1.f||half(peak(lin)*(1.f+direct(y,lin)))<=1.h)
        atomic_fetch_add_explicit(bins+5,1u,memory_order_relaxed);
    if(min(min(c.x,c.y),c.z)<.6f*result)
        atomic_fetch_add_explicit(bins+7,1u,memory_order_relaxed);
}

#include "sample.inc"
#include "present.inc"
