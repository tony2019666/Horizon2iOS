// SPDX-License-Identifier: GPL-3.0-only
// Original HDR module for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

fragment half4 fh2presentRT(Stage in [[stage_in]],texture2d<half> color [[texture(0)]],
             texture2d<half> high [[texture(1)]],texture2d<half> light [[texture(2)]],
             constant FH2Calibration& cal [[buffer(0)]]) {
    constexpr sampler bilinear(coord::normalized,filter::linear,address::clamp_to_edge);
    float3 lin=linearRGB(color.sample(bilinear,in.uv).rgb);
    half4 base=compose(lin,float(high.sample(bilinear,in.uv).x),in.uv,FH2_MASTER_HEADROOM);
    float weight=sceneWeight(in.uv);
    if(weight>0.f) {
        half4 ray=light.sample(bilinear,1.f-in.uv);
        // A modest contact shadow term. Keep the guest shadow, existing
        // highlights, very dark pixels and white UI elements intact.
        float3 c=float3(base.rgb);
        float lum=dot(c,weights);
        float shade=.24f*float(ray.a)*smoothstep(.012f,.11f,lum)*(1.f-smoothstep(.62f,.96f,lum));
        // Reflected samples arrive pre-grade in filmic-white units. Restore
        // the faint end of that response without amplifying the brightest rays.
        // Limit the addition on strongly colored paint, preserve hue and
        // leave misses, existing superwhites and the shadow term untouched.
        float3 indirect=max(float3(ray.rgb),0.f);
        float rp=peak(indirect);
        float limit=mix(.32f,.16f,saturate(peak(c)-min(c.x,min(c.y,c.z))));
        float3 add=indirect*(4.f*limit/(limit+4.f*rp))*(1.f-smoothstep(.76f,1.12f,lum));
        base.rgb=half3(min(c*(1.f-weight*shade)+weight*add,FH2_MASTER_HEADROOM));
    }
    return calibrated(base,cal);
}
