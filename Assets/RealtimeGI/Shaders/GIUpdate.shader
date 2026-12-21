Shader "RealtimeGI/GIUpdate"
{
    Properties
    {
        _Store ("Store (Prev Frame)", 2D) = "black" {}
        _OccMap ("Static Occlusion (RGB: Albedo, A: Occlusion)", 2D) = "black" {}
        _Init ("Init Flag", Float) = 0
        _Decay ("Propagation Decay", Range(0.5, 0.99)) = 0.88
        _BounceBoost ("Bounce Energy Scale", Range(0.1, 1.5)) = 0.85
    }
    SubShader
    {
        Tags { "RenderType"="Opaque" }
        // Meta Quest requires ZTest Always (or depth=0 RT) for VRCGraphics.Blit
        Cull Off
        ZWrite Off
        ZTest Always

        Pass
        {
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 3.0
            #include "GICore.cginc"

            sampler2D _Store;
            sampler2D _OccMap;
            float _Init;
            float _Decay;
            float _BounceBoost;

            float4 _VolumeMin;
            float4 _VolumeSize;
            float _LightCount;
            float4 _LightPosRange[GI_MAX_LIGHTS];
            float4 _LightColorInt[GI_MAX_LIGHTS];

            struct appdata
            {
                float4 vertex : POSITION;
                float2 uv : TEXCOORD0;
            };

            struct v2f
            {
                float2 uv : TEXCOORD0;
                float4 vertex : SV_POSITION;
            };

            v2f vert(appdata v)
            {
                v2f o;
                #if UNITY_UV_STARTS_AT_TOP
                    o.vertex = float4(v.uv.x * 2.0 - 1.0, 1.0 - v.uv.y * 2.0, 1.0, 1.0);
                #else
                    o.vertex = float4(v.uv.x * 2.0 - 1.0, v.uv.y * 2.0 - 1.0, 1.0, 1.0);
                #endif
                o.uv = v.uv;
                return o;
            }

            float4 frag(v2f i) : SV_Target
            {
                if (_Init > 0.5)
                    return float4(0.0, 0.0, 0.0, 0.0);

                uint2 iuv = (uint2)(i.uv * float2(GI_RT_W, GI_RT_H));
                uint elemX = iuv.x % GI_EW;
                uint2 cell = iuv / uint2(GI_EW, GI_EH);
                uint2 tile = cell / uint2(GI_NX, GI_NZ);
                int3 v = int3(
                    (int)(cell.x % GI_NX),
                    (int)(tile.y * GI_TILE_X + tile.x),
                    (int)(cell.y % GI_NZ)
                );

                float4 selfOcc = giPickOcc(_OccMap, v);
                // Solid geometry interior blocks propagation (alpha = 0 marks solid for trilinear filter)
                if (selfOcc.a > 0.75)
                    return float4(0.0, 0.0, 0.0, 0.0);

                static const int3 dirs[6] = {
                    int3( 1,  0,  0), int3(-1,  0,  0),
                    int3( 0,  1,  0), int3( 0, -1,  0),
                    int3( 0,  0,  1), int3( 0,  0, -1)
                };

                // 1. Direct light injection with smooth inverse-square falloff
                float3 voxelPos = giVoxelCenterWorld(v, _VolumeMin.xyz, _VolumeSize.xyz);
                float3 voxelSize = _VolumeSize.xyz / float3(GI_NX, GI_NY, GI_NZ);
                float maxVoxel = max(max(voxelSize.x, voxelSize.y), voxelSize.z);

                float3 directL0 = 0.0;
                float3 directL1 = 0.0;

                int lightCount = (int)_LightCount;
                for (int li = 0; li < GI_MAX_LIGHTS; li++)
                {
                    if (li >= lightCount) break;

                    float3 lPos = _LightPosRange[li].xyz;
                    float lRange = max(_LightPosRange[li].w, 0.001);
                    float3 lCol = _LightColorInt[li].rgb * _LightColorInt[li].w;

                    float injectRadius = min(lRange, maxVoxel * 3.5);
                    float3 toVoxel = voxelPos - lPos;
                    float dist = length(toVoxel);
                    if (dist < injectRadius)
                    {
                        float nd = dist / injectRadius;
                        float window = saturate(1.0 - nd * nd);
                        float atten = (window * window) / (1.0 + 0.35 * dist * dist);
                        float3 energy = lCol * atten;
                        directL0 += energy;
                        if (dist > 1e-4)
                            directL1 += (toVoxel / dist) * giLuma(energy);
                    }
                }

                // 2. Normalized air propagation + wall-count-averaged secondary bounce
                float3 airL0 = 0.0;
                float3 airL1 = 0.0;
                float  airWeightSum = 0.0;

                float3 wallAlbedoSum = 0.0;
                float3 wallDirSum = 0.0;
                int    wallCount = 0;

                [unroll]
                for (int k = 0; k < 6; k++)
                {
                    int3 nv = v + dirs[k];
                    if (any(nv < 0) || any(nv >= int3(GI_NX, GI_NY, GI_NZ)))
                        continue;

                    float4 nOcc = giPickOcc(_OccMap, nv);
                    float3 d = (float3)(-dirs[k]);

                    if (nOcc.a > 0.75)
                    {
                        wallAlbedoSum += nOcc.rgb;
                        wallDirSum += d;
                        wallCount++;
                        continue;
                    }

                    float transmittance = saturate(1.0 - nOcc.a);
                    if (transmittance <= 0.001)
                        continue;

                    float4 nL0 = giPickFrom(_Store, nv, 0);
                    float4 nL1 = giPickFrom(_Store, nv, 1);

                    float nLuma = max(giLuma(nL0.rgb), 1e-4);
                    float3 nDir = nL1.xyz / nLuma;
                    float nDirLen = length(nDir);
                    if (nDirLen > 1.0) nDir /= nDirLen;

                    float w = (0.35 + 0.65 * saturate(dot(nDir, d))) * transmittance;
                    airL0 += nL0.rgb * w;
                    airL1 += d * (giLuma(nL0.rgb) * w);
                    airWeightSum += w;
                }

                float3 accL0 = directL0;
                float3 accL1 = directL1;

                // Normalize air weights so total propagation gain is strictly <= 1.0
                if (airWeightSum > 1e-4)
                {
                    float norm = 1.0 / max(airWeightSum, 6.0 * 0.35);
                    accL0 += airL0 * norm;
                    accL1 += airL1 * norm;
                }

                // Average adjacent walls so 2-wall and 3-wall corners never amplify/diverge
                if (wallCount > 0)
                {
                    float3 avgAlbedo = wallAlbedoSum / (float)wallCount;
                    // Slight desaturation prevents neon corner clipping
                    avgAlbedo = lerp(giLuma(avgAlbedo).xxx, avgAlbedo, 0.85);
                    float3 prevSelfL0 = giPickFrom(_Store, v, 0).rgb;
                    float3 incoming = directL0 + prevSelfL0 * 0.30;
                    float3 wallBounce = incoming * avgAlbedo * (0.32 * _BounceBoost);
                    accL0 += wallBounce;
                    float dirLen = length(wallDirSum);
                    if (dirLen > 1e-4)
                        accL1 += (wallDirSum / dirLen) * giLuma(wallBounce);
                }

                // Apply decay and clamp for half-precision stability
                accL0 = min(accL0 * _Decay, float3(32.0, 32.0, 32.0));
                accL1 = clamp(accL1 * _Decay, float3(-32.0, -32.0, -32.0), float3(32.0, 32.0, 32.0));

                // Alpha = 1.0 marks valid air voxel for trilinear sampling
                return (elemX == 0) ? float4(accL0, 1.0) : float4(accL1, 0.0);
            }
            ENDCG
        }
    }
}
