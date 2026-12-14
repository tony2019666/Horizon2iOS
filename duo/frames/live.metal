// SPDX-License-Identifier: GPL-3.0-only
// Standalone MetalFX interpolation demo, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

#include <metal_stdlib>
using namespace metal;
kernel void prepareFrame(texture2d<half,access::read> guest [[texture(0)]],
                         texture2d<float,access::read> rawDepth [[texture(1)]],
                         texture2d<half,access::read> rawMotion [[texture(2)]],
                         texture2d<half,access::read> confidence [[texture(3)]],
                         texture2d<half,access::read> previous [[texture(4)]],
                         texture2d<half,access::write> current [[texture(5)]],
                         texture2d<float,access::write> depth [[texture(6)]],
                         texture2d<half,access::write> motion [[texture(7)]],
                         constant uint &reset [[buffer(0)]],
                         uint2 p [[thread_position_in_grid]]) {
    // Guest output already faces the player. Only the geometry needs
    // turning. A 180 degree rotation maps p+v to R(p)-v.
    uint2 q=uint2(1279,719)-p;
    half3 rgb=guest.read(p).rgb;
    current.write(half4(rgb,1.h),p);
    float z=rawDepth.read(q).r;
    half2 mv=-rawMotion.read(q).xy;
    // Integer exponent checks work under Metal's default fast math too.
    if ((as_type<uint>(z)>=0x7f800000u) || z<=0.f || z>1.f) z=0.f;
    if (!z || reset || confidence.read(q).r<.45h ||
        any((as_type<ushort2>(mv)&0x7fffu)>=0x7c00u) ||
        any(abs(mv)>half2(640.h,360.h))) mv=half2(0);
    // Preserve screen-fixed text and HUD pixels over moving terrain. Only
    // test the HUD bands, leaving the road itself available for motion.
    bool band=p.y<72u||p.y>=681u||(p.y>=460u&&(p.x<312u||p.x>=968u));
    if (band && !reset && all(abs(rgb-previous.read(p).rgb)<half3(.013h))) {
        mv=half2(0);
    }
    depth.write(float4(z),p);
    motion.write(half4(mv,0.h,0.h),p);
}
