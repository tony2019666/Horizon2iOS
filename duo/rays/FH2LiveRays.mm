// SPDX-License-Identifier: GPL-3.0-only
// Original depth-based ray tracing for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#import "FH2LiveRays.h"
#include "grid.h"
#include <cmath>
namespace {
struct Params { simd_float4 view,sun; simd_uint4 flags; };
static_assert(sizeof(Params)==48);
static bool valid(id<MTLDevice> d,id<MTLTexture> t,MTLPixelFormat fmt,NSUInteger w,NSUInteger h) {
    return t&&t.device==d&&t.width==w&&t.height==h&&t.pixelFormat==fmt&&
           t.textureType==MTLTextureType2D&&t.storageMode!=MTLStorageModeMemoryless&&
           !t.framebufferOnly&&(!t.usage||(t.usage&MTLTextureUsageShaderRead));
}
}
@implementation FH2LiveRays {
    id<MTLComputePipelineState> _mesh,_trace;
    id<MTLBuffer> _vertices,_scratch,_dummy;
    id<MTLAccelerationStructure> _as;
    MTLPrimitiveAccelerationStructureDescriptor* _desc;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library {
    if(!(self=[super init])||!device.supportsRaytracing||![device supportsFamily:MTLGPUFamilyApple9])return nil;
    if(!library || library.device!=device)return nil;
    auto pipeline=[&](NSString* name)->id<MTLComputePipelineState>{
        auto fn=[library newFunctionWithName:name];
        if(!fn)return nil;
        NSError* e=nil;
        auto p=[device newComputePipelineStateWithFunction:fn error:&e];
        if(!p)NSLog(@"FH2 Live RT pipeline %@ %@",name,e);
        return p;
    };
    _mesh=pipeline(@"liveMesh"); _trace=pipeline(@"liveTrace");
    if(!_mesh||!_trace)return nil;
    constexpr size_t triangles=FH2_RAY_COLS*FH2_RAY_ROWS*2;
    _vertices=[device newBufferWithLength:triangles*3*12 options:MTLResourceStorageModePrivate];
    _dummy=[device newBufferWithLength:16 options:MTLResourceStorageModePrivate];
    if(!_vertices||!_dummy)return nil;
    auto geom=[MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    geom.vertexBuffer=_vertices;geom.vertexFormat=MTLAttributeFormatFloat3;
    geom.vertexStride=12;geom.triangleCount=triangles;geom.opaque=YES;
    _desc=[MTLPrimitiveAccelerationStructureDescriptor descriptor];
    _desc.geometryDescriptors=@[geom];
    _desc.usage=MTLAccelerationStructureUsagePreferFastBuild;
    const auto sizes=[device accelerationStructureSizesWithDescriptor:_desc];
    _as=[device newAccelerationStructureWithSize:sizes.accelerationStructureSize];
    _scratch=[device newBufferWithLength:sizes.buildScratchBufferSize options:MTLResourceStorageModePrivate];
    auto spec=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
        width:FH2_RAY_WIDTH height:FH2_RAY_HEIGHT mipmapped:NO];
    spec.storageMode=MTLStorageModePrivate;
    spec.usage=MTLTextureUsageShaderRead|MTLTextureUsageShaderWrite;
    _indirect=[device newTextureWithDescriptor:spec];
    return _as&&_scratch&&_indirect?self:nil;
}
- (BOOL)encode:(id<MTLCommandBuffer>)cb depth:(id<MTLTexture>)d
         scene:(id<MTLTexture>)scene receivers:(id<MTLTexture>)mask
        camera:(FH2Camera)cam occlusion:(BOOL)occlusion {
    return [self encode:cb depth:d scene:scene receivers:mask camera:cam occlusion:occlusion statistics:nil];
}
- (BOOL)encode:(id<MTLCommandBuffer>)cb depth:(id<MTLTexture>)d
         scene:(id<MTLTexture>)scene receivers:(id<MTLTexture>)mask
        camera:(FH2Camera)cam occlusion:(BOOL)occlusion statistics:(id<MTLBuffer>)stats {
    id<MTLDevice> dev=_vertices.device;
    if(!cb||cb.device!=dev||cb.status>MTLCommandBufferStatusEnqueued||
       !valid(dev,d,MTLPixelFormatR32Float,1280,720)||
       !valid(dev,scene,MTLPixelFormatRGBA16Float,1280,720)||
       !valid(dev,mask,MTLPixelFormatR8Unorm,FH2_RAY_WIDTH,FH2_RAY_HEIGHT))return NO;
    for(unsigned i=0;i<4;i++)if(!std::isfinite(cam.view[i])||!std::isfinite(cam.sun[i]))return NO;
    if(cam.view.x<.12f||cam.view.x>2.f||cam.view.y<1.4f||cam.view.y>2.2f||
       (cam.sun.w!=0.f&&cam.sun.w!=1.f)||(cam.sun.w==0.f&&cam.view.z<=0.f)||
       (occlusion&&fabsf(simd_length(cam.sun.xyz)-1.f)>.001f))return NO;
    if(stats){
        if(stats.device!=dev||stats.length<16||stats.storageMode!=MTLStorageModeShared)return NO;
        auto clear=[cb blitCommandEncoder];
        if(!clear)return NO;
        [clear fillBuffer:stats range:NSMakeRange(0,16) value:0];[clear endEncoding];
    }
    const Params params={cam.view,cam.sun,{unsigned(!!occlusion),unsigned(stats!=nil),0,0}};
    auto mesh=[cb computeCommandEncoder];
    if(!mesh)return NO;
    mesh.label=@"FH2 visible depth mesh";
    [mesh setComputePipelineState:_mesh];[mesh setTexture:d atIndex:0];
    [mesh setBuffer:_vertices offset:0 atIndex:0];[mesh setBytes:&params length:sizeof(params) atIndex:1];
    [mesh dispatchThreads:MTLSizeMake(FH2_RAY_COLS,FH2_RAY_ROWS,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)];
    [mesh endEncoding];
    auto build=[cb accelerationStructureCommandEncoder];
    if(!build)return NO;
    build.label=@"FH2 visible geometry acceleration";
    [build buildAccelerationStructure:_as descriptor:_desc scratchBuffer:_scratch scratchBufferOffset:0];
    [build endEncoding];
    auto rays=[cb computeCommandEncoder];
    if(!rays)return NO;
    rays.label=@"FH2 ray-traced car reflections";
    [rays setComputePipelineState:_trace];[rays setAccelerationStructure:_as atBufferIndex:0];
    [rays setBytes:&params length:sizeof(params) atIndex:1];[rays setBuffer:stats?:_dummy offset:0 atIndex:2];
    [rays setTexture:d atIndex:0];[rays setTexture:scene atIndex:1];
    [rays setTexture:mask atIndex:2];[rays setTexture:_indirect atIndex:3];
    [rays dispatchThreads:MTLSizeMake(FH2_RAY_WIDTH,FH2_RAY_HEIGHT,1) threadsPerThreadgroup:MTLSizeMake(16,8,1)];
    [rays endEncoding];
    return YES;
}
@end
