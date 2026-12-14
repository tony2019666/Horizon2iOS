// SPDX-License-Identifier: GPL-3.0-only
// Standalone MetalFX interpolation demo, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#include "LiveEngine.mm"
#include <algorithm>
#include <vector>
#include <cassert>
#include <cstdio>
#include <cstdlib>
using namespace std;
#define PTR(x) ((__bridge void*)(x))
static constexpr int w=1280,h=720;
struct Fixture {
    id<MTLDevice> d=MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> q=[d newCommandQueue];
    Tex guest=nil,m=nil,z=nil,c=nil;
    void* engine=nullptr;
    const float proj[16]={1.125f,0,0,0,0,2.f,0,0,1.003f,-.3009f};
    Tex make(MTLPixelFormat f) {
        auto td=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
        td.storageMode=MTLStorageModeShared;
        td.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
        return [d newTextureWithDescriptor:td];
    }
    void setup() {
        if (!d || ![MTLFXFrameInterpolatorDescriptor supportsDevice:d]) {
            fprintf(stderr, "MetalFX frame interpolation unavailable on this device.\n");
            exit(77);
        }
        z=make(depth);m=make(motion);c=make(MTLPixelFormatR8Unorm);
        engine=Fh2CreateInterpolator(PTR(d));assert(engine);
    }
    void input(int i,int dx,int dy){
        vector<uint32_t> color(w*h);
        vector<float> sceneDepth(w*h);
        vector<__fp16> velocity(2*w*h);
        vector<uint8_t> confidence(w*h,255);
        for(int y=0;y<h;y++)for(int x=0;x<w;x++){
            const int u=x-450-i*dx,v=y-345-i*dy;
            bool obj=abs(u)<113&&abs(v)<76;
            bool hud=(x>85&&x<160&&y>560&&y<640);
            unsigned a=obj?u:x,b=obj?v:y;
            unsigned detail=(a*1237u^b*1097u^(a*b)*8347u)%38;
            unsigned r=obj?190+detail:10,g=hud?230:(obj?20:20+detail),bcol=obj?5:25+detail;
            if(guest.pixelFormat==MTLPixelFormatRGB10A2Unorm)
                color[y*w+x]=(3u<<30)|(bcol<<22)|(g<<12)|(r<<2);
            else{
                if(guest.pixelFormat==MTLPixelFormatBGRA8Unorm)swap(r,bcol);
                color[y*w+x]=(255u<<24)|(bcol<<16)|(g<<8)|r;
            }
            // Generate rotated geometry independently of the color texture.
            const int raw=(h-1-y)*w+w-1-x;
            sceneDepth[raw]=(obj||hud)?.0625f:.00390625f;
            // Bad motion on a fixed HUD and a low-confidence strip tests suppression.
            bool moving=obj||hud||x<8;
            velocity[2*raw]=moving?dx:0;
            velocity[2*raw+1]=moving?dy:0;
            if(x<8)confidence[raw]=0;
        }
        const auto region=MTLRegionMake2D(0,0,w,h);
        [guest replaceRegion:region mipmapLevel:0 withBytes:color.data() bytesPerRow:w*4];
        [z replaceRegion:region mipmapLevel:0 withBytes:sceneDepth.data() bytesPerRow:w*4];
        [m replaceRegion:region mipmapLevel:0 withBytes:velocity.data() bytesPerRow:w*4];
        [c replaceRegion:region mipmapLevel:0 withBytes:confidence.data() bytesPerRow:w];
    }
    id<MTLBuffer> read(id<MTLCommandBuffer> cb, Tex texture,unsigned bpp) {
        auto b=[d newBufferWithLength:w*h*bpp options:MTLResourceStorageModeShared];
        auto e=[cb blitCommandEncoder];
        [e copyFromTexture:texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
            sourceSize:MTLSizeMake(w,h,1) toBuffer:b destinationOffset:0
            destinationBytesPerRow:w*bpp destinationBytesPerImage:w*h*bpp];
        [e endEncoding];return b;
    }
    void run(MTLPixelFormat fmt,int dx,int dy) {
        guest=make(fmt);
        for(int i=0;i<7;++i) @autoreleasepool{
            input(i,dx,dy);
            auto cb=[q commandBuffer];
            auto mid=(__bridge Tex)Fh2Interpolate(engine,PTR(cb),PTR(guest),PTR(z),PTR(m),PTR(c),proj,.025f,i==0);
            assert((mid!=nil)==(i>=3));
            id<MTLBuffer> rgba=nil,zOut=nil,mOut=nil;
            if(mid){
                assert(mid.pixelFormat==color&&mid.width==w&&mid.height==h);
                rgba=read(cb,mid,8);
                if(i==3){
                    auto e=static_cast<Engine*>(engine);
                    zOut=read(cb,e->z,4);mOut=read(cb,e->mv,4);
                }
            }
            assert(cb.status==MTLCommandBufferStatusNotEnqueued);
            [cb commit];[cb waitUntilCompleted];
            if(cb.error)fprintf(stderr,"%s\n",cb.error.localizedDescription.UTF8String);
            assert(!cb.error);
            double ms=1000*(cb.GPUEndTime-cb.GPUStartTime);
            if(!mid){printf("priming %d %.3fms\n",i,ms);continue;}
            int xc=450+i*dx,yc=345+i*dy;
            if(i==3) {
                int k=yc*w+xc;
                auto zz=(float*)zOut.contents;auto mm=(__fp16*)mOut.contents;
                assert(zz[k]==.0625f && zz[0]==.00390625f);
                assert(mm[2*k]==-dx && mm[2*k+1]==-dy);
                assert(mm[(600*w+120)*2]==0 && mm[(600*w+120)*2+1]==0);
                assert(mm[2*340*w]==0 && mm[2*340*w+1]==0);
                printf("Guest motion at object (%g,%g) and fixed HUD (0,0)\n",double(mm[2*k]),double(mm[2*k+1]));
            }
            double x=0,y=0,n=0;auto pixels=(__fp16*)rgba.contents;
            for(int j=0;j<w*h;++j){
                float r=pixels[j*4],g=pixels[j*4+1],b=pixels[j*4+2];
                assert(isfinite(r+g+b));
                if(r>.55f&&g<.3f){x+=j%w;y+=j/w;n++;}
            }
            assert(n>30000&&n<37000);
            double offset=hypot(x/n-xc+.5*dx,y/n-yc+.5*dy);
            printf("fmt=%lu frame=%d gpuWithReadback=%.3f ms midpoint=(%.2f, %.2f) expected=(%.2f, %.2f) distance=%.3fpx\n",
                   (unsigned long)fmt,i,ms,x/n,y/n,xc-.5*dx,yc-.5*dy,offset);
            assert(offset<2.f);
        }
    }
};
static void queueTest(Fixture& f) {
    auto other=[f.d newCommandQueue];
    assert(other);
    auto call=[&](id<MTLCommandBuffer> cb,const float* camera,float dt){
        return Fh2Interpolate(f.engine,PTR(cb),PTR(f.guest),PTR(f.z),PTR(f.m),PTR(f.c),camera,dt,false);
    };
    assert(!call([other commandBuffer],f.proj,.025f));
    assert(!call([f.q commandBuffer],nullptr,.025f));
    // History must warm up again after rejection and a gap over 100 ms.
    for (int i=0;i<8;++i) {
        auto cb=[f.q commandBuffer];
        auto mid=call(cb,f.proj,i==4?.2f:.025f);
        assert((mid!=nullptr)==(i%4==3));
        [cb commit];
        [cb waitUntilCompleted];
        assert(cb.status==MTLCommandBufferStatusCompleted);
    }
    puts("PASS queue validation, invalid camera, gap reset and recovery");
}
int main(){@autoreleasepool{
    setbuf(stdout,nullptr);
    assert(!Fh2CreateInterpolator(nullptr));
    Fixture f;f.setup();
    f.run(MTLPixelFormatRGB10A2Unorm,18,8);
    f.run(MTLPixelFormatRGBA8Unorm,-20,12);
    f.run(MTLPixelFormatBGRA8Unorm,16,-10);
    queueTest(f);
    Fh2DestroyInterpolator(f.engine);
    Fh2DestroyInterpolator(nullptr);
    puts("PASS native 720p generation, orientation, motion, depth, HUD, priming and formats");
}}
