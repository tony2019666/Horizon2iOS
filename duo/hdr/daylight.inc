// SPDX-License-Identifier: GPL-3.0-only
// Original HDR module for the Duo fork, 2026-12-13. See third-party/FH2-Recompiled-LICENSE.

// Shoulder for sustained high-energy sources. The raw exposure buffer is
// normalized by the filmic white point. Midday car and sky highlights
// often top out below 0.7 in that space, even when the grade clips to white.
// Recover a continuous shoulder only when both scene and grade agree.
// The lower gate leaves asphalt, shaded diffuse surfaces and dark paint alone.
// Only the small-source path above this curve can use the full peak budget.
inline float daylight(float3 light, float energy, float3 lin, float b, float agree) {
    float exposure=smoothstep(.16f,.48f,energy);
    float bright=smoothstep(.54f,.87f,b);
    float chroma=min(dot(light,weights)/energy,dot(lin,weights)/b);
    float neutral=smoothstep(.20f,.63f,chroma);
    return (1.20f*exposure+.55f*smoothstep(.48f,1.12f,energy))*
           bright*agree*mix(.3f,1.f,neutral);
}
