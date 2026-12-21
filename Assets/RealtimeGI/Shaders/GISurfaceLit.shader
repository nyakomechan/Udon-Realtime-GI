Shader "RealtimeGI/SurfaceLit"
{
    Properties
    {
        _Color ("Base Color", Color) = (0.8, 0.8, 0.8, 1)
        _MainTex ("Albedo", 2D) = "white" {}
        _GIIntensity ("GI Intensity", Range(0, 4)) = 1.2
        _DirectScale ("Direct Light Scale", Range(0, 2)) = 0.75
        _Ambient ("Base Ambient", Color) = (0.04, 0.04, 0.05, 1)
        _Exposure ("Exposure", Range(0.2, 3.0)) = 1.0
    }
    SubShader
    {
        Tags { "RenderType"="Opaque" "Queue"="Geometry" }
        LOD 200

        Pass
        {
            Name "FORWARD_BASE"
            Tags { "LightMode"="ForwardBase" }
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 3.0
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "GICore.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            float4 _Color;
            float _GIIntensity;
            float _DirectScale;
            float4 _Ambient;
            float _Exposure;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldPos : TEXCOORD1;
                float3 worldNormal : TEXCOORD2;
            };

            v2f vert(appdata v)
            {
                v2f o;
                o.pos = UnityObjectToClipPos(v.vertex);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldPos = mul(unity_ObjectToWorld, v.vertex).xyz;
                o.worldNormal = UnityObjectToWorldNormal(v.normal);
                return o;
            }

            float4 frag(v2f i) : SV_Target
            {
                float3 albedo = tex2D(_MainTex, i.uv).rgb * _Color.rgb;
                float3 n = normalize(i.worldNormal);

                float ndotl = saturate(dot(n, _WorldSpaceLightPos0.xyz));
                float3 direct = _LightColor0.rgb * (ndotl * _DirectScale);
                float3 gi = sampleRealtimeGI(i.worldPos, n) * _GIIntensity;

                float3 hdr = albedo * (_Ambient.rgb + direct + gi) * _Exposure;
                return float4(giACESFilm(hdr), 1.0);
            }
            ENDCG
        }

        Pass
        {
            Name "FORWARD_ADD"
            Tags { "LightMode"="ForwardAdd" }
            Blend One One
            ZWrite Off
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 3.0
            #pragma multi_compile_fwdadd_fullshadows
            #include "UnityCG.cginc"
            #include "Lighting.cginc"
            #include "AutoLight.cginc"
            #include "GICore.cginc"

            sampler2D _MainTex;
            float4 _MainTex_ST;
            float4 _Color;
            float _DirectScale;
            float _Exposure;

            struct appdata
            {
                float4 vertex : POSITION;
                float3 normal : NORMAL;
                float2 uv : TEXCOORD0;
            };

            struct v2f
            {
                float4 pos : SV_POSITION;
                float2 uv : TEXCOORD0;
                float3 worldPos : TEXCOORD1;
                float3 worldNormal : TEXCOORD2;
                LIGHTING_COORDS(3, 4)
            };

            v2f vert(appdata v)
            {
                v2f o;
                o.pos = UnityObjectToClipPos(v.vertex);
                o.uv = TRANSFORM_TEX(v.uv, _MainTex);
                o.worldPos = mul(unity_ObjectToWorld, v.vertex).xyz;
                o.worldNormal = UnityObjectToWorldNormal(v.normal);
                TRANSFER_VERTEX_TO_FRAGMENT(o);
                return o;
            }

            float4 frag(v2f i) : SV_Target
            {
                float3 albedo = tex2D(_MainTex, i.uv).rgb * _Color.rgb;
                float3 n = normalize(i.worldNormal);

                float3 lightVec = _WorldSpaceLightPos0.xyz - i.worldPos * _WorldSpaceLightPos0.w;
                float3 lDir = normalize(lightVec);
                float ndotl = saturate(dot(n, lDir));

                UNITY_LIGHT_ATTENUATION(atten, i, i.worldPos);
                float3 direct = _LightColor0.rgb * (ndotl * atten * _DirectScale);

                // Soft roll-off on additive direct light to avoid hard clipping
                float3 hdr = albedo * direct * _Exposure;
                return float4(giACESFilm(hdr) * 0.85, 1.0);
            }
            ENDCG
        }
    }
    Fallback "Diffuse"
}
