#ifndef VRCHAT_REALTIME_GI_CORE_INCLUDED
#define VRCHAT_REALTIME_GI_CORE_INCLUDED

// 32x16x32 voxel grid packed into a 2D atlas with 4x4 Y-slices and 2x1 pixel packing
// elemX == 0: float4(L0_R, L0_G, L0_B, 1.0)
// elemX == 1: float4(L1_x, L1_y, L1_z, 0.0) (flux direction weighted by luminance)
#define GI_NX 32
#define GI_NY 16
#define GI_NZ 32
#define GI_TILE_X 4
#define GI_TILE_Y 4
#define GI_EW 2
#define GI_EH 1

#define GI_OCC_W (GI_NX * GI_TILE_X)
#define GI_OCC_H (GI_NZ * GI_TILE_Y)
#define GI_RT_W  (GI_OCC_W * GI_EW)
#define GI_RT_H  (GI_OCC_H * GI_EH)

#define GI_MAX_LIGHTS 8

// Global parameters distributed via VRCShader.SetGlobal*
sampler2D _UdonGI_Store;
float4 _UdonGI_Min;      // xyz = volume min
float4 _UdonGI_InvSize;  // xyz = 1 / volume size

inline float giLuma(float3 c)
{
    return dot(c, float3(0.299, 0.587, 0.114));
}

inline uint2 giVoxelToOccTexel(int3 v)
{
    v = clamp(v, int3(0, 0, 0), int3(GI_NX - 1, GI_NY - 1, GI_NZ - 1));
    uint2 tile = uint2((uint)v.y % GI_TILE_X, (uint)v.y / GI_TILE_X);
    return tile * uint2(GI_NX, GI_NZ) + uint2((uint)v.x, (uint)v.z);
}

inline uint2 giVoxelToTexel(int3 v, uint elemX)
{
    uint2 baseCoord = giVoxelToOccTexel(v);
    return baseCoord * uint2(GI_EW, GI_EH) + uint2(elemX, 0);
}

inline float4 giPickFrom(sampler2D storeTex, int3 v, uint elemX)
{
    uint2 p = giVoxelToTexel(v, elemX);
    float2 uv = (float2(p) + 0.5) / float2(GI_RT_W, GI_RT_H);
    return tex2Dlod(storeTex, float4(uv, 0.0, 0.0));
}

inline float4 giPickOcc(sampler2D occTex, int3 v)
{
    uint2 p = giVoxelToOccTexel(v);
    float2 uv = (float2(p) + 0.5) / float2(GI_OCC_W, GI_OCC_H);
    return tex2Dlod(occTex, float4(uv, 0.0, 0.0));
}

inline float3 giVoxelCenterWorld(int3 v, float3 volMin, float3 volSize)
{
    float3 uvw = (float3(v) + 0.5) / float3(GI_NX, GI_NY, GI_NZ);
    return volMin + uvw * volSize;
}

// Trilinear L1 SH sampling for world & avatar shaders
inline float3 sampleRealtimeGI(float3 worldPos, float3 worldNormal)
{
    float3 volSize = 1.0 / max(_UdonGI_InvSize.xyz, float3(1e-5, 1e-5, 1e-5));
    float3 voxelSize = volSize / float3(GI_NX, GI_NY, GI_NZ);

    // Normal bias (0.55 voxel) to reduce light leaking across thin walls
    float3 biasedPos = worldPos + normalize(worldNormal) * (voxelSize * 0.55);
    float3 uvw = (biasedPos - _UdonGI_Min.xyz) * _UdonGI_InvSize.xyz;

    if (any(uvw < 0.0) || any(uvw > 1.0))
        return float3(0.0, 0.0, 0.0);

    float3 g = uvw * float3(GI_NX, GI_NY, GI_NZ) - 0.5;
    int3 v0 = (int3)floor(g);
    float3 f = frac(g);

    float3 l0 = 0.0;
    float3 l1 = 0.0;

    [unroll]
    for (int dz = 0; dz <= 1; dz++)
    {
        float wz = (dz == 0) ? (1.0 - f.z) : f.z;
        [unroll]
        for (int dy = 0; dy <= 1; dy++)
        {
            float wy = (dy == 0) ? (1.0 - f.y) : f.y;
            [unroll]
            for (int dx = 0; dx <= 1; dx++)
            {
                float wx = (dx == 0) ? (1.0 - f.x) : f.x;
                float w = wx * wy * wz;
                int3 vc = v0 + int3(dx, dy, dz);
                l0 += giPickFrom(_UdonGI_Store, vc, 0).rgb * w;
                l1 += giPickFrom(_UdonGI_Store, vc, 1).xyz * w;
            }
        }
    }

    float luma = max(giLuma(l0), 1e-4);
    float3 fluxDir = l1 / luma;
    float fluxLen = length(fluxDir);
    float3 normDir = (fluxLen > 1e-4) ? (fluxDir / max(fluxLen, 1.0)) : float3(0.0, 0.0, 0.0);

    // Incoming light opposes surface normal
    float dirFactor = saturate(0.65 + 0.35 * dot(normDir, -normalize(worldNormal)));
    return max(l0 * dirFactor, 0.0);
}

#endif
