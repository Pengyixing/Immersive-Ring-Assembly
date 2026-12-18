Shader "TSJY/Target"
{
    Properties
    {
        _MainTex ("Surface", 2D) = "white" {}
        _Color ("Tint",Color) = (1,1,1,1)
    }
    SubShader
    {
        Tags { "Queue"="Transparent" "RenderType"="Transparent" }
        Cull Back
        Blend SrcAlpha OneMinusSrcAlpha
        ZWrite Off
        Pass
        {
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma multi_compile_instancing
            #pragma target 3.0
            #include "UnityCG.cginc"
            sampler2D _MainTex;
            fixed4 _Color;
            float4x4 _SiteBasis;
            float _BeamViewSpan;
            struct Input { float4 vertex : POSITION; float3 normal : NORMAL; float2 uv : TEXCOORD0; UNITY_VERTEX_INPUT_INSTANCE_ID };
            struct Output { float4 position : SV_POSITION; float2 uv : TEXCOORD0; float3 n : TEXCOORD1; float3 view : TEXCOORD2; UNITY_VERTEX_OUTPUT_STEREO };
            Output vert(Input v)
            {
                Output o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(o);
                // Keep the SDK's per-eye off-axis projection and depth range.
                float3 eye=UnityObjectToViewPos(v.vertex.xyz);
                eye.xy/=max(1.0,_BeamViewSpan);
                o.position=mul(UNITY_MATRIX_P,float4(eye,1));
                o.n=UnityObjectToWorldNormal(v.normal);
                o.view=WorldSpaceViewDir(v.vertex);
                o.uv=v.uv;
                return o;
            }
            fixed4 frag(Output i) : SV_Target
            {
                UNITY_SETUP_STEREO_EYE_INDEX_POST_VERTEX(i);
                half3 n=normalize(i.n);
                half facing=abs(dot(n,normalize(i.view)));
                return fixed4(.12,.93,.84,.14+.54*pow(1-facing,2));
            }
            ENDCG
        }
    }
}
