Shader "BeamViewer/OpticalBoundary"
{
    SubShader
    {
        Tags { "Queue"="Overlay+100" "RenderType"="Transparent" "DisableBatching"="True" }
        Pass
        {
            Cull Off ZWrite Off ZTest Always
            CGPROGRAM
            #pragma target 3.0
            #pragma vertex vert
            #pragma fragment frag
            #pragma multi_compile_instancing
            #include "UnityCG.cginc"
            struct Input { float4 vertex : POSITION; UNITY_VERTEX_INPUT_INSTANCE_ID };
            struct Output { float4 position : SV_POSITION; float2 edge : TEXCOORD0; UNITY_VERTEX_OUTPUT_STEREO };
            Output vert(Input v)
            {
                Output o;
                UNITY_SETUP_INSTANCE_ID(v);
                UNITY_INITIALIZE_VERTEX_OUTPUT_STEREO(o);
                o.position=float4(v.vertex.xy,.5,1);
                o.edge=v.vertex.xy;
                return o;
            }
            fixed4 frag(Output i) : SV_Target
            {
                UNITY_SETUP_STEREO_EYE_INDEX_POST_VERTEX(i);
                float2 edge=.5*(1-abs(i.edge));
                float d=min(edge.x,edge.y);
                // Show the rendered limits in cyan and an inset reference at 5%.
                if(d<.006) return fixed4(.17,.95,1,1);
                if(max(edge.x,edge.y)<.125 && abs(d-.05)<.003) return fixed4(1,.78,.21,1);
                discard;
                return 0;
            }
            ENDCG
        }
    }
}
