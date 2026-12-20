Shader "RealtimeGI/SurfaceLit"
{
    Properties
    {
        _Color ("Base Color", Color) = (0.8, 0.8, 0.8, 1)
        _MainTex ("Albedo", 2D) = "white" {}
        _GIIntensity ("GI Intensity", Range(0, 4)) = 1.5
        _Ambient ("Base Ambient", Color) = (0.04, 0.04, 0.05, 1)
    }
    SubShader
    {
        Tags { "RenderType"="Opaque" "Queue"="Geometry" }
        LOD 200

        Pass
        {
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
            float4 _Ambient;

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

                // Simple directional direct light + Realtime LPV GI
                float ndotl = saturate(dot(n, _WorldSpaceLightPos0.xyz));
                float3 direct = _LightColor0.rgb * ndotl;
                float3 gi = sampleRealtimeGI(i.worldPos, n) * _GIIntensity;

                float3 col = albedo * (_Ambient.rgb + direct + gi);
                return float4(col, 1.0);
            }
            ENDCG
        }
    }
}
