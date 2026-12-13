Shader "Infinite Azure/Daylight"
{
    Properties
    {
        _Sun ("Sun (UV, radius)", Vector) = (0.69, 0.68, 0.043, 0)
    }
    SubShader
    {
        Tags { "Queue"="Background" "RenderType"="Background" "PreviewType"="Skybox" }
        Cull Off ZWrite Off
        Pass
        {
            HLSLPROGRAM
            #pragma vertex Vert
            #pragma fragment Frag
            #pragma target 3.0
            #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"

            CBUFFER_START(UnityPerMaterial)
                float4 _Sun;
            CBUFFER_END

            struct Varyings
            {
                float4 positionCS : SV_POSITION;
                float4 screen : TEXCOORD0;
            };

            Varyings Vert(float3 positionOS : POSITION)
            {
                Varyings o;
                o.positionCS = TransformObjectToHClip(positionOS);
                o.screen = ComputeScreenPos(o.positionCS);
                return o;
            }

            float Hash21(float2 p)
            {
                float3 h = frac(p.xyx * float3(0.1031, 0.1030, 0.0973));
                h += dot(h, h.yzx + 33.33);
                return frac((h.x + h.y) * h.z);
            }

            float ValueNoise(float2 p)
            {
                float2 i = floor(p);
                float2 f = frac(p);
                f = f * f * (3.0 - 2.0 * f);
                return lerp(lerp(Hash21(i), Hash21(i + float2(1, 0)), f.x),
                            lerp(Hash21(i + float2(0, 1)), Hash21(i + 1), f.x), f.y);
            }

            float Ellipse(float2 p, float2 centre, float2 radius)
            {
                return 1.0 - length((p - centre) / radius);
            }

            // Stable starter mask. Its shape is independent of sun direction.
            float CloudDensity(float2 p)
            {
                float mass = Ellipse(p, float2(-0.15, -0.003), float2(0.29, 0.051));
                mass = max(mass, Ellipse(p, float2(-0.21, 0.05), float2(0.117, 0.10)));
                mass = max(mass, Ellipse(p, float2(-0.073, 0.04), float2(0.115, 0.074)));
                mass = max(mass, Ellipse(p, float2(-0.32, 0.024), float2(0.103, 0.061)));
                mass = max(mass, Ellipse(p, float2(0.07, 0.004), float2(0.123, 0.025)));
                float n = ValueNoise(p * 21.0 + 1.5) * 0.54
                        + ValueNoise(p * 47.0 + 3.2) * 0.26
                        + ValueNoise(p * 96.0 + 7.7) * 0.14
                        + ValueNoise(p * 176.0) * 0.06;
                return smoothstep(-0.32, 0.55, mass + (n - 0.5) * 1.2) * (0.58 + 0.65 * n);
            }

            half4 Frag(Varyings input) : SV_Target
            {
                float2 uv = input.screen.xy / input.screen.w;
                float2 size = _ScaledScreenParams.xy;
                float2 scale = size / min(size.x, size.y);
                float2 delta = (_Sun.xy - uv) * scale;
                float distanceToSun = length(delta);
                float3 viewRay = normalize(float3((uv - 0.5) * scale, 0.96));
                float3 sunRay = normalize(float3((_Sun.xy - 0.5) * scale, 0.96));
                float alignment = saturate(dot(viewRay, sunRay));

                float day = smoothstep(0.06, 0.58, _Sun.y);
                float3 horizon = lerp(float3(1.0, 0.35, 0.095), float3(0.98, 0.88, 0.69), day);
                float3 mid = lerp(float3(0.42, 0.22, 0.39), float3(0.23, 0.55, 0.88), day);
                float3 top = lerp(float3(0.046, 0.062, 0.19), float3(0.04, 0.245, 0.63), day);
                float3 sky = lerp(horizon, mid, smoothstep(-0.08, 0.54, uv.y));
                sky = lerp(sky, top, smoothstep(0.36, 1.13, uv.y));
                float3 warmth = lerp(float3(1.0, 0.37, 0.105), float3(1.0, 0.89, 0.65), day);
                float radius = _Sun.z;
                float aa = max(fwidth(distanceToSun), 0.0001);
                float disc = 1.0 - smoothstep(radius - aa, radius + aa, distanceToSun);
                sky += warmth * (0.31 * pow(alignment, 22.0) + 0.46 * exp(-distanceToSun * 12.0));
                sky = lerp(sky, lerp(float3(1.45, 0.79, 0.26), float3(1.45, 1.31, 0.97), day), disc);

                float2 p = (uv - float2(0.45, 0.43)) * scale;
                if (abs(p.y - 0.05) < 0.21 && abs(p.x + 0.15) < 0.56)
                {
                    float density = CloudDensity(p);
                    float transmission = exp(-4.3 * density);
                    float2 towardsSun = delta / max(0.001, distanceToSun);
                    float blocker = CloudDensity(p + 0.028 * towardsSun);
                    float edge = saturate((density - blocker) * 2.0);
                    float3 ambient = lerp(float3(0.19, 0.095, 0.16), float3(0.47, 0.61, 0.76), day);
                    float3 cloud = ambient + warmth * (0.20 + 0.34 * exp(-2.2 * blocker)
                                  + 0.48 * edge + 0.65 * pow(alignment, 23.0) * (1.0 - density));
                    sky = lerp(cloud, sky, transmission);
                }
                return half4(sky, 1.0);
            }
            ENDHLSL
        }
    }
}
