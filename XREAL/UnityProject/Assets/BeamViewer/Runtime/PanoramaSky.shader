Shader "BeamViewer/MonoPanorama"
{
    Properties
    {
        _MainTex ("Full equirectangular panorama", 2D) = "grey" {}
        _Rotation ("Yaw origin (degrees)", Float) = 0
        _Exposure ("Exposure", Range(0, 4)) = 1
    }
    SubShader
    {
        Tags { "Queue"="Background" "RenderType"="Background" "PreviewType"="Skybox" }
        Cull Off ZWrite Off
        Pass
        {
            CGPROGRAM
            #pragma vertex vert
            #pragma fragment frag
            #pragma target 3.0
            #pragma multi_compile_instancing
            #include "UnityCG.cginc"
            sampler2D _MainTex;
            float _Rotation, _Exposure, _BeamViewSpan;
            float4x4 _BeamBasis;
            struct appdata { float4 vertex : POSITION; UNITY_VERTEX_INPUT_INSTANCE_ID };
            struct v2f { float4 position : SV_POSITION; float3 direction : TEXCOORD0; UNITY_VERTEX_OUTPUT_STEREO };
            v2f vert(appdata v)
            {
                v2f o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(o);
                o.position = UnityObjectToClipPos(v.vertex);
                // Skybox cube directions have no viewer translation or artificial stereo baseline.
                // Change only the sampled ray. The cube still covers every pixel.
                float3 axis = -UNITY_MATRIX_V[2].xyz;
                float3 ray = v.vertex.xyz;
                float span = max(1.0, _BeamViewSpan);
                o.direction = span * ray + (1.0 - span) * dot(ray, axis) * axis;
                return o;
            }
            fixed4 frag(v2f i) : SV_Target
            {
                UNITY_SETUP_STEREO_EYE_INDEX_POST_VERTEX(i);
                float3 ray = mul((float3x3)_BeamBasis,i.direction);
                float3 d = normalize(dot(ray,ray) > .001 ? ray : i.direction);
                float angle = radians(_Rotation);
                float s = sin(angle), c = cos(angle);
                d.xz = float2(c*d.x - s*d.z, s*d.x + c*d.z);
                float2 uv = float2(atan2(d.x, d.z) / (2*UNITY_PI) + 0.5,
                                  asin(clamp(d.y, -1, 1)) / UNITY_PI + 0.5);
                return fixed4(tex2D(_MainTex, uv).rgb * _Exposure, 1);
            }
            ENDCG
        }
    }
}
