// SPDX-License-Identifier: GPL-3.0-only
// Standalone MetalFX interpolation demo, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#import <dispatch/dispatch.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#include "LiveEngine.h"
#include <cmath>
#include <memory>
#include <new>
namespace {
using Tex=id<MTLTexture>;
constexpr unsigned W=1280,H=720;
constexpr auto color=MTLPixelFormatRGBA16Float;
constexpr auto motion=MTLPixelFormatRG16Float;
constexpr auto depth=MTLPixelFormatR32Float;
alignas(16) static constexpr unsigned char fh2_live_metallib[] = {
#include "live.inc"
};

struct Camera { float nearZ,farZ,fov,aspect; };
bool project(const float* p,Camera& c) {
    if(!p)return false;
    for(unsigned i=0;i<10;++i)if(!std::isfinite(p[i]))return false;
    float x=std::abs(p[0]),y=std::abs(p[5]),q=p[8],b=p[9];
    if(x<.01f||y<.01f||q<=1||q>=1.25f||b>=0||
       std::abs(p[1])+std::abs(p[2])+std::abs(p[3])+
       std::abs(p[4])+std::abs(p[6])+std::abs(p[7])>1.e-5f)return false;
    // Raw projection is Q+B/z. Geometry is reversed near=1, far=0.
    c={-b/q,-b/(q-1),114.591559f*std::atan(1.f/y),y/x};
    return c.nearZ>.001f&&c.nearZ<20.f&&c.farZ>10*c.nearZ&&c.farZ<1.e6f&&
           c.fov>10&&c.fov<130&&std::abs(c.aspect-float(W)/H)<.03f;
}
bool valid(Tex t,id<MTLDevice> device,MTLPixelFormat f) {
    return t && t.device==device && t.textureType==MTLTextureType2D &&
           t.width==W && t.height==H && t.pixelFormat==f &&
           t.sampleCount==1 && !t.framebufferOnly &&
           t.storageMode!=MTLStorageModeMemoryless &&
           (t.usage==MTLTextureUsageUnknown || (t.usage&MTLTextureUsageShaderRead));
}
struct Engine {
    id<MTLDevice> device=nil;
    id<MTLCommandQueue> queue=nil;
    id<MTLFXFrameInterpolator> fi=nil;
    id<MTLComputePipelineState> prep=nil;
    Tex endpoints[2]={},z=nil,mv=nil,mid=nil;
    unsigned prior=0,history=0;
    Camera prev{};
    MTLPixelFormat fmt=MTLPixelFormatInvalid;
    Tex make(MTLPixelFormat f,MTLTextureUsage usage,NSString* label) {
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:W height:H mipmapped:NO];
        td.storageMode=MTLStorageModePrivate;
        td.hazardTrackingMode=MTLHazardTrackingModeTracked;
        td.usage=usage|MTLTextureUsageShaderRead;
        Tex texture=[device newTextureWithDescriptor:td];
        texture.label=label;
        return texture;
    }
    bool init(id<MTLDevice> dev) {
        if(!dev||![MTLFXFrameInterpolatorDescriptor supportsDevice:dev])return false;
        device=dev;
        auto desc=[MTLFXFrameInterpolatorDescriptor new];
        desc.inputWidth=W;desc.outputWidth=W;
        desc.inputHeight=H;desc.outputHeight=H;
        desc.colorTextureFormat=color;desc.outputTextureFormat=color;
        desc.depthTextureFormat=depth;desc.motionTextureFormat=motion;
        fi=[desc newFrameInterpolatorWithDevice:dev];
        if(!fi)return false;
        NSError* error=nil;
        auto data=dispatch_data_create(fh2_live_metallib, sizeof(fh2_live_metallib),
                                       nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        auto lib=[dev newLibraryWithData:data error:&error];
        auto kernel=[lib newFunctionWithName:@"prepareFrame"];
        if(!kernel)return false;
        prep=[dev newComputePipelineStateWithFunction:kernel error:&error];
        if(!prep || prep.maxTotalThreadsPerThreadgroup<128)return false;
        auto rw=MTLTextureUsageShaderWrite;
        endpoints[0]=make(color,fi.colorTextureUsage|rw,@"FH2 real A");
        endpoints[1]=make(color,fi.colorTextureUsage|rw,@"FH2 real B");
        z=make(depth,fi.depthTextureUsage|rw,@"FH2 reversed depth");
        mv=make(motion,fi.motionTextureUsage|rw,@"FH2 screen motion");
        mid=make(color,fi.outputTextureUsage,@"FH2 generated midpoint");
        return endpoints[0]&&endpoints[1]&&z&&mv&&mid;
    }
    Tex encode(id<MTLCommandBuffer> cb,Tex guest,Tex rawZ,Tex rawMV,Tex conf,
               const float* clip,float dt,bool reset) {
        Camera cam{};
        auto format=guest.pixelFormat;
        if(!cb||cb.device!=device||cb.status>MTLCommandBufferStatusEnqueued||
           (queue&&queue!=cb.commandQueue)||!project(clip,cam)||
           (format!=MTLPixelFormatRGB10A2Unorm&&format!=MTLPixelFormatBGRA8Unorm&&format!=MTLPixelFormatRGBA8Unorm)||
           !valid(guest,device,format)||!valid(rawZ,device,depth)||
           !valid(rawMV,device,motion)||!valid(conf,device,MTLPixelFormatR8Unorm)){
            history=0;return nil;
        }
        queue=cb.commandQueue;
        reset=reset||!history||fmt!=format||!(dt>=.001f&&dt<=.1f)||
            std::abs(prev.fov-cam.fov)>4||std::abs(prev.nearZ-cam.nearZ)>.001f||
            std::abs(prev.farZ-cam.farZ)>.01f*cam.farZ;
        const unsigned next=prior^1, clear=reset;
        auto e=[cb computeCommandEncoder];
        if(!e){history=0;return nil;}
        e.label=@"FH2 720p FI inputs";
        [e setComputePipelineState:prep];
        [e setTexture:guest atIndex:0];[e setTexture:rawZ atIndex:1];
        [e setTexture:rawMV atIndex:2];[e setTexture:conf atIndex:3];
        [e setTexture:endpoints[prior] atIndex:4];[e setTexture:endpoints[next] atIndex:5];
        [e setTexture:z atIndex:6];[e setTexture:mv atIndex:7];
        [e setBytes:&clear length:sizeof(clear) atIndex:0];
        [e dispatchThreadgroups:MTLSizeMake(W/16,H/8,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)];
        [e endEncoding];
        fi.colorTexture=endpoints[next];
        fi.prevColorTexture=reset?endpoints[next]:endpoints[prior];
        fi.motionTexture=mv;fi.depthTexture=z;fi.outputTexture=mid;
        fi.motionVectorScaleX=1;fi.motionVectorScaleY=1;fi.depthReversed=YES;
        fi.jitterOffsetX=0;fi.jitterOffsetY=0;fi.nearPlane=cam.nearZ;
        fi.farPlane=cam.farZ;fi.fieldOfView=cam.fov;fi.aspectRatio=cam.aspect;
        fi.deltaTime=reset?.025f:dt;fi.shouldResetHistory=reset;
        [fi encodeToCommandBuffer:cb];
        prior=next;fmt=format;prev=cam;
        // The first two non-reset interpolations can repeat the real frame.
        if(reset)history=0;
        if(history<4)++history;
        return history>=4?mid:nil;
    }
};
}
extern "C" void* Fh2CreateInterpolator(void *dev) {
    @autoreleasepool {
        std::unique_ptr<Engine> e(new(std::nothrow) Engine);
        if(!e||!e->init((__bridge id<MTLDevice>)dev))return nullptr;
        return e.release();
    }
}
extern "C" void Fh2DestroyInterpolator(void* ctx) {
    @autoreleasepool {delete static_cast<Engine*>(ctx);}
}
extern "C" void* Fh2Interpolate(void* ctx,void* cb,void* guest,void* z,void* mv,void* conf,
                                const float* clip,float dt,bool reset){
    if(!ctx)return nullptr;
    @autoreleasepool {
        return (__bridge void*)static_cast<Engine*>(ctx)->encode((__bridge id<MTLCommandBuffer>)cb,
             (__bridge Tex)guest,(__bridge Tex)z,(__bridge Tex)mv,(__bridge Tex)conf,clip,dt,reset);
    }
}
