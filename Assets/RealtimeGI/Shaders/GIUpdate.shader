Shader "RealtimeGI/GIUpdate"
{
    Properties
    {
        _Store ("Store (Prev Frame)", 2D) = "black" {}
        _OccMap ("Static Occlusion (RGB: Albedo, A: Occlusion)", 2D) = "black" {}
        _Init ("Init Flag", Float) = 0
        _Decay ("Propagation Decay", Range(0.5, 0.99)) = 0.94
        _BounceBoost ("Bounce Energy Scale", Range(0.5, 2.0)) = 1.15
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
                // Solid geometry interior blocks propagation
                if (selfOcc.a > 0.75)
                    return float4(0.0, 0.0, 0.0, 0.0);

                static const int3 dirs[6] = {
                    int3( 1,  0,  0), int3(-1,  0,  0),
                    int3( 0,  1,  0), int3( 0, -1,  0),
                    int3( 0,  0,  1), int3( 0,  0, -1)
                };

                float3 accL0 = 0.0;
                float3 accL1 = 0.0;

                [unroll]
                for (int k = 0; k < 6; k++)
                {
                    int3 nv = v + dirs[k];
                    if (any(nv < 0) || any(nv >= int3(GI_NX, GI_NY, GI_NZ)))
                        continue;

                    float4 nOcc = giPickOcc(_OccMap, nv);
                    float transmittance = saturate(1.0 - nOcc.a);
                    if (transmittance <= 0.001)
                        continue;

                    float4 nL0 = giPickFrom(_Store, nv, 0);
                    float4 nL1 = giPickFrom(_Store, nv, 1);

                    // Direction from neighbor to current voxel
                    float3 d = (float3)(-dirs[k]);
                    float nLuma = max(giLuma(nL0.rgb), 1e-4);
                    float3 nDir = nL1.xyz / nLuma;
                    float nDirLen = length(nDir);
                    if (nDirLen > 1.0) nDir /= nDirLen;

                    // Forward-biased LPV propagation kernel (stable: 6 * 0.38 * 0.38 * Decay < 1)
                    float dirWeight = 0.38 + 0.62 * saturate(dot(nDir, d));
                    float3 flux = nL0.rgb * ((dirWeight * 0.36) * _BounceBoost * transmittance);

                    accL0 += flux;
                    accL1 += d * giLuma(flux);
                }

                // Inject dynamic point lights into nearby air voxels
                float3 voxelPos = giVoxelCenterWorld(v, _VolumeMin.xyz, _VolumeSize.xyz);
                float3 voxelSize = _VolumeSize.xyz / float3(GI_NX, GI_NY, GI_NZ);
                float injectRadius = max(max(voxelSize.x, voxelSize.y), voxelSize.z) * 1.25;

                int lightCount = (int)_LightCount;
                for (int li = 0; li < GI_MAX_LIGHTS; li++)
                {
                    if (li >= lightCount) break;

                    float3 lPos = _LightPosRange[li].xyz;
                    float lRange = max(_LightPosRange[li].w, 0.001);
                    float3 lCol = _LightColorInt[li].rgb * _LightColorInt[li].w;

                    float3 toVoxel = voxelPos - lPos;
                    float dist = length(toVoxel);
                    if (dist < injectRadius && dist < lRange)
                    {
                        float atten = saturate(1.0 - dist / injectRadius);
                        float3 energy = lCol * (atten * atten);
                        accL0 += energy;
                        if (dist > 1e-4)
                            accL1 += (toVoxel / dist) * giLuma(energy);
                    }
                }

                // Clamp to keep half-precision stable
                accL0 = min(accL0 * _Decay, float3(64.0, 64.0, 64.0));
                accL1 = clamp(accL1 * _Decay, float3(-64.0, -64.0, -64.0), float3(64.0, 64.0, 64.0));

                return (elemX == 0) ? float4(accL0, 1.0) : float4(accL1, 0.0);
            }
            ENDCG
        }
    }
}
