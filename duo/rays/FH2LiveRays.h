// SPDX-License-Identifier: GPL-3.0-only
// Original depth-based ray tracing for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#pragma once
#import <Metal/Metal.h>
#import <simd/simd.h>

typedef struct FH2Camera {
    simd_float4 view;
    simd_float4 sun;
} FH2Camera;

// Prepare once on the graphics worker. Encode on one serial Metal queue.
// The consumer must copy or use indirect before the next encode on this queue.
// Keep all inputs in a common orientation. The output uses the same coordinates.
@interface FH2LiveRays : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device library:(id<MTLLibrary>)library;
// depth R32Float and exposed scene RGBA16Float, 1280 x 720.
// receivers R8Unorm, 320 x 180. 0 none, .25 general, .5 glass, 1 paint.
// cam.view = tan(fovy/2), aspect, slope, bias for 1/z = slope*depth+bias.
// cam.sun.w = 0 for reversed device depth (1 for linear meters in tests).
// sun.xyz points towards the light, view coordinates right/up/forward.
// occlusion traces all suitable surfaces, independent of the car mask.
- (BOOL)encode:(id<MTLCommandBuffer>)cb depth:(id<MTLTexture>)depth
         scene:(id<MTLTexture>)scene receivers:(id<MTLTexture>)mask
        camera:(FH2Camera)cam occlusion:(BOOL)occlusion;
// Optional shared 16-byte diagnostics, owned by caller through completion.
// Automatically cleared by GPU before this dispatch. Do not reuse while in
// flight. uint32[4] = glossy rays, occlusion hits, glossy hits, occlusion rays.
- (BOOL)encode:(id<MTLCommandBuffer>)cb depth:(id<MTLTexture>)depth
         scene:(id<MTLTexture>)scene receivers:(id<MTLTexture>)mask
        camera:(FH2Camera)cam occlusion:(BOOL)occlusion statistics:(id<MTLBuffer>)stats;
// RGBA16Float, 320 x 180. RGB carries additive scene-linear light
// with peak <= 1.25. Alpha is independent occlusion, 1 blocked, 0 otherwise.
@property(nonatomic,readonly) id<MTLTexture> indirect;
@end
