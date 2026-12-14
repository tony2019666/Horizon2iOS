// SPDX-License-Identifier: GPL-3.0-only
// Original HDR module for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

// Included by hdr.metal. Capture the matching 720p game image and the
// linear scene gain, never the system UI. No display calibration baked in.
kernel void fh2calibration(texture2d<half,access::read> color [[texture(0)]],
                           texture2d<half,access::read> gain [[texture(1)]],
                           device half4* pixels [[buffer(0)]],
                           uint2 i [[thread_position_in_grid]]) {
    if(i.x>=640 || i.y>=360)return;
    float3 sum=0.f,hot=0.f;
    for(uint y=0;y<2;++y) for(uint x=0;x<2;++x){
        uint2 p=2*i+uint2(x,y);
        float2 uv=(float2(p)+.5f)/float2(1280,720);
        float3 lin=linearRGB(color.read(p).rgb);
        half4 v=compose(lin,float(gain.read(p).x),uv,FH2_MASTER_HEADROOM);
        float3 c=valid(v)?float3(v.rgb):float3(0.f);
        sum+=c;
        if(peak(c)>peak(hot))hot=c;
    }
    // A box filter alone can erase a one-pixel lamp entirely. Retain the
    // strongest source pixel where it has measured above-white energy.
    pixels[i.y*640+i.x]=half4(half3(peak(hot)>1.f ? hot : sum*.25f),1.h);
}

// A Video menu can cover the swap image. The shader before compositing
// instead publishes a complete, exposed linear scene in inverted axes.
// Keep native bloom, preserve small bright sources, omit guest HUD & UI.
kernel void fh2livecalibration(texture2d<half,access::read> source [[texture(0)]],
                               device half4* pixels [[buffer(0)]],
                               uint2 i [[thread_position_in_grid]]) {
    if(i.x>=640 || i.y>=360)return;
    float3 sum=0.f,hot=0.f;
    bool clean=true;
    for(uint y=0;y<2;++y)for(uint x=0;x<2;++x){
        uint2 p=uint2(1279,719)-(2*i+uint2(x,y));
        half4 v=source.read(p);
        if(!valid(v)){clean=false;continue;}
        float3 c=float3(v.rgb);
        sum+=c;
        if(peak(c)>peak(hot))hot=c;
    }
    float3 c=peak(hot)>1.f ? hot : sum*.25f;
    float r=peak(c);
    if(r>FH2_MASTER_HEADROOM)c*=FH2_MASTER_HEADROOM/r;
    pixels[i.y*640+i.x]=clean?half4(half3(c),1.h):half4(0.h);
}
