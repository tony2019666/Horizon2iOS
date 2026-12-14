// SPDX-License-Identifier: GPL-3.0-only
// Original HDR module for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#import <Metal/Metal.h>
#import <Foundation/Foundation.h>
#include "range.h"
#include <array>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <vector>

using Pixel=std::array<_Float16,4>;
static void require(bool ok,const char *msg,NSError *e=nil) {
    if(!ok) {
        fprintf(stderr,"FAIL %s %s\n",msg,e ? e.localizedDescription.UTF8String : "");
        exit(1);
    }
}
struct Display { int w,h,y,viewH; };
struct Stats {
    float center=0,jump=0,deviation=0;
    float sdr=0,protectedDeviation=0,maxVertical=0,maxHorizontal=0,midpointError=0;
};

enum class Source { sky, reflection, shadow };
static Stats simulate(id<MTLCommandQueue> queue,id<MTLLibrary> lib,Display d,bool rt,Source source=Source::sky) {
    auto device=queue.device;
    auto texture=[&](int w,int h,MTLPixelFormat fmt,MTLTextureUsage use){
        auto t=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
        t.usage=use;t.storageMode=MTLStorageModeShared;
        auto tex=[device newTextureWithDescriptor:t];
        require(tex!=nil,"texture allocation");
        return tex;
    };
    auto uniform=[&](int w,int h,Pixel rgba){
        auto t=texture(w,h,MTLPixelFormatRGBA16Float,MTLTextureUsageShaderRead);
        std::vector<Pixel> v(w*h,rgba);
        [t replaceRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0 withBytes:v.data() bytesPerRow:w*sizeof(Pixel)];
        return t;
    };
    auto raw=uniform(1280,720,{.625,.625,.625,1});
    auto color=texture(1280,720,MTLPixelFormatBGRA8Unorm,MTLTextureUsageShaderRead);
    // A midtone disables sky gains to test the indirect light mask in isolation.
    std::vector<uint32_t> graded(1280*720,source==Source::sky ? 0xffe6e6e6u : 0xff888888u);
    [color replaceRegion:MTLRegionMake2D(0,0,1280,720) mipmapLevel:0 withBytes:graded.data() bytesPerRow:1280*4];
    auto high=texture(1280,720,MTLPixelFormatR16Float,MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite);
    // Sky has neither shadow nor reflection hits. Exercise both fragment functions.
    Pixel ray={0,0,0,0};
    if(source==Source::reflection) ray={.125,.125,.125,0};
    if(source==Source::shadow) ray={0,0,0,1};
    auto rays=uniform(320,180,ray);
    auto result=texture(d.w,d.h,MTLPixelFormatRGBA16Float,MTLTextureUsageRenderTarget);
    NSError *error=nil;
    auto cs=[device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"fh2high"] error:&error];
    require(cs!=nil,"compute pipeline",error);
    auto ps=[MTLRenderPipelineDescriptor new];
    ps.vertexFunction=[lib newFunctionWithName:@"fh2vert"];
    ps.fragmentFunction=[lib newFunctionWithName:rt ? @"fh2presentRT" : @"fh2present"];
    ps.colorAttachments[0].pixelFormat=result.pixelFormat;
    auto render=[device newRenderPipelineStateWithDescriptor:ps error:&error];
    require(render!=nil,"render pipeline",error);
    auto command=[queue commandBuffer];
    auto c=[command computeCommandEncoder];
    [c setComputePipelineState:cs];
    [c setTexture:raw atIndex:0]; [c setTexture:high atIndex:1]; [c setTexture:color atIndex:2];
    [c dispatchThreadgroups:MTLSizeMake(80,45,1) threadsPerThreadgroup:MTLSizeMake(16,16,1)];
    [c endEncoding];
    auto pass=[MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture=result;
    pass.colorAttachments[0].loadAction=MTLLoadActionClear;
    pass.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,1);
    pass.colorAttachments[0].storeAction=MTLStoreActionStore;
    auto e=[command renderCommandEncoderWithDescriptor:pass];
    const float box[]={-1,1.f-2.f*d.y/d.h,2,-2.f*d.viewH/d.h};
    const FH2Calibration cal={1.f,FH2_MASTER_HEADROOM,0,0};
    [e setRenderPipelineState:render];
    [e setVertexBytes:box length:sizeof box atIndex:0];
    [e setFragmentBytes:&cal length:sizeof cal atIndex:0];
    [e setFragmentTexture:color atIndex:0]; [e setFragmentTexture:high atIndex:1];
    if(rt) [e setFragmentTexture:rays atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [e endEncoding]; [command commit]; [command waitUntilCompleted];
    require(command.status==MTLCommandBufferStatusCompleted,"GPU execution",command.error);
    std::vector<Pixel> pixels(d.w*d.h);
    [result getBytes:pixels.data() bytesPerRow:d.w*sizeof(Pixel) fromRegion:MTLRegionMake2D(0,0,d.w,d.h) mipmapLevel:0];
    auto at=[&](int x,int y){return float(pixels[y*d.w+x][0]);};
    int mid=d.y+d.viewH/3;
    Stats s;
    s.center=at(d.w/2,mid);
    for(int y=d.y; y<d.y+d.viewH/2; ++y) {
        if(y>d.y) {
            float step=fabsf(at(d.w/2,y)-at(d.w/2,y-1));
            s.jump=std::max(s.jump,step);
        }
        for(int x=0;x<d.w;++x) {
            const auto& p=pixels[y*d.w+x];
            for(int i=0;i<3;++i) {
                require(std::isfinite(float(p[i])),"non-finite output");
                s.deviation=std::max(s.deviation,fabsf(float(p[i])-s.center));
            }
        }
    }
    // The bottom status area and lower side panels should still have only
    // SDR pixels. Measure every protected pixel and every horizontal and
    // vertical neighbor in the lower half, including each previous cut line.
    s.sdr=at(d.w/2,d.y+d.viewH-1);
    for(int y=d.y+d.viewH/2;y<d.y+d.viewH;++y) {
        double v=(y-d.y+.5)/d.viewH;
        for(int x=0;x<d.w;++x){
            double u=(x+.5)/d.w;
            bool hud=v>.945 || (v>.64 && (u<.245 || u>.755));
            const auto &p=pixels[y*d.w+x];
            for(int i=0;i<3;++i){
                float here=p[i];
                require(std::isfinite(here),"non-finite HUD output");
                if(hud) s.protectedDeviation=std::max(s.protectedDeviation,fabsf(here-s.sdr));
                s.maxVertical=std::max(s.maxVertical,fabsf(here-float(pixels[(y-1)*d.w+x][i])));
                if(x) s.maxHorizontal=std::max(s.maxHorizontal,fabsf(here-float(pixels[y*d.w+x-1][i])));
            }
        }
    }
    // Probe halfway through the two shoulder transitions, left and right
    // transitions and bottom transition. A flat SDR lower half must fail too.
    float half=(s.center+s.sdr)/2;
    auto midpoint=[&](float u,float v) {
        float current=at(int(d.w*u),d.y+int(d.viewH*v));
        s.midpointError=std::max(s.midpointError,fabsf(current-half));
    };
    midpoint(.1f,.61f);midpoint(.9f,.61f);
    midpoint(.265f,.8f);midpoint(.735f,.8f);midpoint(.5f,.925f);
    if(d.y)require(at(d.w/2,d.y-1)==0 && at(d.w/2,d.y+d.viewH)==0,"letterbox bars");
    return s;
}
int main(int argc,char **argv) { @autoreleasepool {
    require(argc==2,"usage: sky hdr.metallib");
    auto dev=MTLCreateSystemDefaultDevice();
    require(dev!=nil,"Metal device");
    auto queue=[dev newCommandQueue];
    require(queue!=nil,"command queue");
    NSError *error=nil;
    auto url=[NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]]];
    auto lib=[dev newLibraryWithURL:url error:&error];
    require(lib!=nil,"metallib load",error);
    const Display views[]={{1280,720,0,720},{1920,1080,0,1080},{2853,2007,200,1605}};
    for(auto d:views) for(auto source:{Source::sky,Source::reflection,Source::shadow})
    for(bool rt:{false,true}) @autoreleasepool {
        bool sky=source==Source::sky;
        bool lit=source==Source::reflection;
        if(!rt && !sky) continue;
        auto s=simulate(queue,lib,d,rt,source);
        printf("%dx%d %s center=%.5f HUD=%.5f maxRowJump=%.5f maxUpperDeviation=%.5f\n",
               d.w,d.h,sky?(rt?"sky with misses":"sky"):(lit?"reflection":"shadow"),
               s.center,s.sdr,s.jump,s.deviation);
        if(sky) require(fabsf(s.center-1.65234f)<=.002f,"unexpected sky gain");
        else require(lit?s.center-s.sdr>.1f:s.sdr-s.center>.04f,"no visible indirect contribution");
        require(s.deviation<=.002f,"nonuniform upper half");
        require(s.jump<=.002f,"row jump");
        require(fabsf(s.sdr-(sky?.79102f:.2462f))<=.002f,"changed HUD level");
        require(s.protectedDeviation<=.002f,"light in protected HUD");
        // Smoothstep has peak slope 1.5 across its transition.
        float maxGradient=fabsf(s.center-s.sdr)*1.5f/.04f;
        require(s.maxHorizontal<=maxGradient/d.w+.002f,"horizontal HUD discontinuity");
        require(s.maxVertical<=maxGradient/d.viewH+.002f,"vertical HUD discontinuity");
        require(s.midpointError<=maxGradient/d.viewH*.5f+.002f,"incorrect transition midpoint");
    }
    puts("PASS uniform sky, letterboxing, indirect light and HUD transitions");
}}
