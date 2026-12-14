// SPDX-License-Identifier: GPL-3.0-only
// Original depth-based ray tracing for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#import "FH2LiveRays.h"
#include "grid.h"
#include <algorithm>
#include "cadence.h"
#include <cstring>
#include <cassert>
#ifdef NDEBUG
#error "Run the tests with assertions enabled."
#endif
#include <cmath>
#include <cstdio>
#include <vector>
using namespace std;
static void checkCadence(){
    for(int fps:{30,40,60,90,120}) {
        fh2rt::Cadence clock;
        int samples=0;
        for(int frame=0;frame<10*fps;++frame){
            double t=double(frame)/fps;
            bool trace=!clock.continuous(t)||clock.due(t);
            samples+=trace;
            clock.submit(t,trace);
        }
        assert(samples==150);
        assert(!clock.continuous(11.)&&clock.due(11.));
        clock.submit(11.,true);
        assert(!clock.due(11.01));
        assert(!clock.continuous(3.)&&clock.due(3.));
    }
    puts("PASS 15 Hz scheduling, gap and clock reset");
}
int main(int argc, char** argv){@autoreleasepool{
    checkCadence();
    if(argc!=2){fprintf(stderr,"Usage: test rays.metallib\n");return 1;}
    auto dev=MTLCreateSystemDefaultDevice();
    if(!dev.supportsRaytracing||![dev supportsFamily:MTLGPUFamilyApple9]){
        puts("SKIP GPU checks need Apple GPU family 9 and Metal ray tracing support");
        return 0;
    }
    NSError* error=nil;
    auto path=[NSString stringWithUTF8String:argv[1]];
    auto library=[dev newLibraryWithURL:[NSURL fileURLWithPath:path] error:&error];
    if(!library){NSLog(@"Could not load ray library %@",error);return 1;}
    auto queue=[dev newCommandQueue];
    assert(queue);
    assert(![[FH2LiveRays alloc] initWithDevice:dev library:nil]);
    auto rt=[[FH2LiveRays alloc] initWithDevice:dev library:library];assert(rt);
    constexpr size_t X=FH2_RAY_WIDTH,Y=FH2_RAY_HEIGHT,W=X*4,H=Y*4;
    auto make=[&](MTLPixelFormat fmt,NSUInteger w,NSUInteger h) {
        auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt width:w height:h mipmapped:NO];
        desc.storageMode=MTLStorageModeShared;desc.usage=MTLTextureUsageShaderRead;
        return [dev newTextureWithDescriptor:desc];
    };
    auto scene=make(MTLPixelFormatRGBA16Float,W,H);
    auto mask=make(MTLPixelFormatR8Unorm,X,Y);
    auto depth=make(MTLPixelFormatR32Float,W,H);
    auto stats=[dev newBufferWithLength:16 options:MTLResourceStorageModeShared];
    auto readback=[dev newBufferWithLength:X*Y*8 options:MTLResourceStorageModeShared];
    assert(scene&&mask&&depth&&stats&&readback);
    vector<_Float16> hdr(W*H*4,1);
    vector<float> z(W*H,6);
    vector<unsigned char> receivers(X*Y,0);
    FH2Camera cam={{.45f,16.f/9.f,3.333333f,.0001f},{.60f,0.f,-.80f,0.f}};
    auto bad=[queue commandBuffer];
    auto invalid=cam;invalid.view.x=NAN;
    assert(![rt encode:bad depth:depth scene:scene receivers:mask camera:invalid occlusion:NO]);
    assert(![rt encode:bad depth:scene scene:scene receivers:mask camera:cam occlusion:NO]);
    assert(![rt encode:bad depth:depth scene:scene receivers:nil camera:cam occlusion:NO]);
    assert(![rt encode:bad depth:depth scene:scene receivers:mask camera:cam occlusion:NO statistics:[dev newBufferWithLength:8 options:0]]);
    [bad commit];[bad waitUntilCompleted];
    assert(![rt encode:bad depth:depth scene:scene receivers:mask camera:cam occlusion:NO]);
    auto fill=[&](int tag,bool object,bool invalidColor,bool sky,bool extreme,bool mirror){
        for(unsigned y=0;y<H;y++)for(unsigned x=0;x<W;x++){
            size_t i=y*W+x;
            unsigned u=mirror?W-1-x:x;
            bool wall=object&&u>W*.735&&u<W*.85&&y>H*.25&&y<H*.75;
            float meters=wall?3.f:6.f;
            z[i]=cam.sun.w?meters:(1.f/meters-cam.view.w)/cam.view.z;
            if(sky)z[i]=x<W/4?0:x<W/2?NAN:x<W*3/4?INFINITY:-1.f;
            hdr[4*i]=wall?(extreme?200.f:3.f):0.f;
            hdr[4*i+1]=wall?0.f:1.f;hdr[4*i+2]=0.f;
            hdr[4*i+3]=invalidColor&&wall?0:1;
        }
        for(unsigned y=0;y<Y;y++)for(unsigned x=0;x<X;x++){
            unsigned u=mirror?X-1-x:x;
            receivers[y*X+x]=(u>X*.55&&u<X*.64&&y>Y*.38&&y<Y*.62)?tag:0;
        }
        auto region=MTLRegionMake2D(0,0,W,H);
        [scene replaceRegion:region mipmapLevel:0 withBytes:hdr.data() bytesPerRow:W*8];
        [depth replaceRegion:region mipmapLevel:0 withBytes:z.data() bytesPerRow:W*4];
        [mask replaceRegion:MTLRegionMake2D(0,0,X,Y) mipmapLevel:0 withBytes:receivers.data() bytesPerRow:X];
    };
    auto run=[&](bool shade,bool telemetry){
        @autoreleasepool{
            auto cb=[queue commandBuffer];
            if(telemetry)assert([rt encode:cb depth:depth scene:scene receivers:mask camera:cam occlusion:shade statistics:stats]);
            else assert([rt encode:cb depth:depth scene:scene receivers:mask camera:cam occlusion:shade]);
            auto blit=[cb blitCommandEncoder];
            [blit copyFromTexture:rt.indirect sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                    sourceSize:MTLSizeMake(X,Y,1) toBuffer:readback destinationOffset:0 destinationBytesPerRow:X*8 destinationBytesPerImage:X*Y*8];
            [blit endEncoding];
            [cb commit];[cb waitUntilCompleted];
            if(cb.error)NSLog(@"%@",cb.error);
            assert(cb.status==MTLCommandBufferStatusCompleted);
        }
    };
    auto check=[&](const char* label,int tag,bool object,bool shadows,bool invalidColor=false,bool sky=false,bool extreme=false,bool mirror=false){
        fill(tag,object,invalidColor,sky,extreme,mirror);
        run(shadows,true);
        auto n=static_cast<const unsigned*>(stats.contents);
        printf("%s: reflection rays=%u hits=%u shadow rays=%u hits=%u\n",label,n[0],n[2],n[3],n[1]);fflush(stdout);
        if(!tag||sky)assert(n[0]==0);else assert(n[0]>500);
        if(!shadows||sky)assert(!n[3]&&!n[1]);else assert(n[3]>50000);
        if(!object||!shadows||sky)assert(!n[1]);else assert(n[1]>50);
        if(!tag||!object||invalidColor||sky)assert(!n[2]);else assert(n[2]>50);
        unsigned reds=0,occluded=0;
        auto px=static_cast<const _Float16*>(readback.contents);
        float peak=0;
        for(unsigned i=0;i<X*Y;i++){
            for(unsigned ch=0;ch<4;ch++)assert(isfinite(float(px[4*i+ch])));
            assert(!px[4*i+1]&&!px[4*i+2]);
            if(px[4*i]>0){
                assert(receivers[i]);
                float u=(i%X+.5f)/X;
                if(mirror)u=1.f-u;
                assert(u>.57f&&u<.625f);
                ++reds;
                peak=max(peak,float(px[4*i]));
            }
            if(px[4*i+3]>0){assert(px[4*i+3]==1);++occluded;}
        }
        assert(reds==n[2]&&occluded==n[1]);
        assert(peak<=1.25f);
        if(extreme)assert(peak==1.25f);
        vector<unsigned char> reference(X*Y*8);
        memcpy(reference.data(),readback.contents,reference.size());
        run(shadows,false);
        assert(!memcmp(reference.data(),readback.contents,reference.size()));
        return peak;
    };
    check("flat",255,false,true);
    check("shadows-only",0,true,true);
    check("empty",0,true,false);
    float paint=check("paint",255,true,false);
    float glass=check("glass",128,true,true);
    float general=check("mixed",64,true,true);
    assert(glass>paint&&paint>general&&general>0);
    check("mirrored",255,true,false,false,false,false,true);
    check("invalid radiance",255,true,true,true);
    check("invalid depth",255,true,true,false,true);
    check("bounded HDR",255,true,true,false,false,true);
    cam.sun.w=1.f;check("direct axial",64,true,true);
    cam.sun.w=0.f;
    // Sloped panel at six metres. Its vertical slope reflects view rays
    // toward a luminous sign at ten metres behind and above the panel.
    // Moving the sign outside the reflection path must remove that color.
    for(bool signAbove:{true,false}){
        for(unsigned y=0;y<H;y++)for(unsigned x=0;x<W;x++){
            size_t i=y*W+x;
            float u=float(x)/W,v=float(y)/H;
            bool panel=fabsf(u-.5f)<.08f&&fabsf(v-.5f)<.05f;
            bool sign=fabsf(u-.5f)<.18f&&fabsf(v-(signAbove?.255f:.745f))<.065f;
            float meters=panel?6.f/(1.f-3.88f*.90f*(.50f-v)):10.f;
            z[i]=(1.f/meters-cam.view.w)/cam.view.z;
            hdr[4*i]=0.f;hdr[4*i+1]=0.f;hdr[4*i+2]=sign?5.f:0.f;hdr[4*i+3]=1.f;
        }
        for(unsigned y=0;y<Y;y++)for(unsigned x=0;x<X;x++){
            receivers[y*X+x]=fabsf(x+.5f-X*.5f)<12&&fabsf(y+.5f-Y*.5f)<4?128:0;
        }
        auto region=MTLRegionMake2D(0,0,W,H);
        [scene replaceRegion:region mipmapLevel:0 withBytes:hdr.data() bytesPerRow:W*8];
        [depth replaceRegion:region mipmapLevel:0 withBytes:z.data() bytesPerRow:W*4];
        [mask replaceRegion:MTLRegionMake2D(0,0,X,Y) mipmapLevel:0 withBytes:receivers.data() bytesPerRow:X];
        run(false,true);
        auto n=static_cast<const unsigned*>(stats.contents);
        auto px=static_cast<const _Float16*>(readback.contents);
        unsigned blue=0;
        for(unsigned i=0;i<X*Y;i++){
            assert(!px[4*i]&&!px[4*i+1]&&!px[4*i+3]);
            if(px[4*i+2]>0){assert(receivers[i]);++blue;}
        }
        printf("sloped glass: %s sign, %u rays, %u hits, %u blue pixels\n",signAbove?"overhead":"lower",n[0],n[2],blue);
        fflush(stdout);
        assert(n[0]==192&&n[2]>120);
        if(signAbove)assert(blue>80);else assert(!blue);
    }
    fill(64,true,false,false,false,false);
    // Consecutive buffers, no wait between them. After the final command
    // completes, each saved snapshot must match its own masking mode.
    {
        auto off=make(MTLPixelFormatR8Unorm,X,Y);
        vector<unsigned char> zero(X*Y);
        [off replaceRegion:MTLRegionMake2D(0,0,X,Y) mipmapLevel:0 withBytes:zero.data() bytesPerRow:X];
        auto snapshots=[dev newBufferWithLength:X*Y*8*8 options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> commands[8];
        for(unsigned k=0;k<8;k++){
            auto cmd=commands[k]=[queue commandBuffer];
            assert([rt encode:cmd depth:depth scene:scene receivers:(k&1?mask:off) camera:cam occlusion:k&2]);
            auto read=[cmd blitCommandEncoder];
            [read copyFromTexture:rt.indirect sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                sourceSize:MTLSizeMake(X,Y,1) toBuffer:snapshots destinationOffset:X*Y*8*k destinationBytesPerRow:X*8 destinationBytesPerImage:X*Y*8];
            [read endEncoding];[cmd commit];
        }
        [commands[7] waitUntilCompleted];
        for(unsigned k=0;k<8;k++){
            assert(commands[k].status==MTLCommandBufferStatusCompleted);
            auto px=static_cast<const _Float16*>(snapshots.contents)+X*Y*4*k;
            bool red=false,shade=false;
            for(unsigned i=0;i<X*Y;i++){red|=px[4*i]>0;shade|=px[4*i+3]>0;}
            assert(red==bool(k&1)&&shade==bool(k&2));
        }
        puts("PASS eight queued buffers with alternating mask and occlusion");
    }
    puts("PASS direct/reciprocal depth, orientation, mask, reflection, occlusion, bounds, invalid inputs and telemetry");
}}
