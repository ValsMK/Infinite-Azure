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

            // Single scattering. Distances in km, extinction coefficients in km^-1.
            static const float Earth = 6371.0;
            static const float3 Rayleigh = float3(0.0058, 0.0135, 0.0331);
            static const float Mie = 0.004;
            static const float2 Heights = float2(8.0, 1.2);

            float3 Extinction(float2 column)
            {
                return exp(-Rayleigh * column.x - Mie * column.y);
            }

            // Approximate outward Chapman integral: H/mu at high elevation,
            // sqrt(pi*R*H/2) for a tangent ray. This canvas only looks above ground.
            float3 Sunlight(float radius, float mu, float2 density)
            {
                float2 lengthKm = 2.0 * Heights /
                    (mu + sqrt(mu * mu + (8.0 / PI) * Heights / radius));
                return Extinction(density * lengthKm);
            }

            float3 Direction(float2 uv, float aspect)
            {
                // Compress the lowest strip so a fully draggable disc reaches sunset.
                float elevation = uv.y * smoothstep(0.0, 0.135, uv.y) * 1.17;
                float azimuth = (uv.x - 0.5) * min(aspect * 1.17, 4.5);
                return float3(sin(azimuth) * cos(elevation), sin(elevation),
                              cos(azimuth) * cos(elevation));
            }

            float3 Atmosphere(float3 ray, float3 sun, float cosine)
            {
                float horizonProjection = Earth * ray.y;
                float path = sqrt(horizonProjection * horizonProjection +
                                  80.0 * (2.0 * Earth + 80.0)) - horizonProjection;
                float2 column = 0;
                float3 air = 0, haze = 0;
                // Quadratic spacing resolves the dense lowest kilometres first.
                const int steps = 14;
                [loop]
                for (int i = 0; i < steps; i++)
                {
                    float dt = path * (2 * i + 1) / (steps * steps);
                    float t = path * i * i / (steps * steps) + 0.5 * dt;
                    float r = sqrt(Earth * Earth + t * (2.0 * horizonProjection + t));
                    float2 density = exp((Earth - r) / Heights);
                    float2 segment = density * dt;
                    float mu = (Earth * sun.y + t * cosine) / r;
                    float3 incident = Sunlight(r, max(mu, 0.0), density);
                    if (mu < 0.0)
                    {
                        // A far-side sample may see the sun below its local horizontal.
                        // Subtract the outward half-line from the full tangent chord.
                        float tangent = r * sqrt(saturate(1.0 - mu * mu));
                        float2 chord = sqrt(2.0 * PI * tangent * Heights)
                            * exp(min(0.0, Earth - tangent) / Heights);
                        incident = tangent < Earth ? 0.0 :
                            Extinction(chord) / max(Sunlight(r, -mu, density), 1e-8);
                    }
                    float3 weight = incident * Extinction(column + segment * 0.5);
                    air += weight * segment.x;
                    haze += weight * segment.y;
                    column += segment;
                }
                const float g = 0.76;
                float phaseR = 3.0 * (1.0 + cosine * cosine) / (16.0 * PI);
                float phaseM = (1.0 - g * g) /
                    (4.0 * PI * pow(1.0 + g * g - 2.0 * g * cosine, 1.5));
                return 22.0 * (air * Rayleigh * phaseR + haze * Mie * 0.9 * phaseM);
            }

            half4 Frag(Varyings input) : SV_Target
            {
                float2 uv = input.screen.xy / input.screen.w;
                float2 size = _ScaledScreenParams.xy;
                float2 scale = size / min(size.x, size.y);
                float2 delta = (_Sun.xy - uv) * scale;
                float distanceToSun = length(delta);
                float3 viewRay = Direction(uv, size.x / size.y);
                float3 sunRay = Direction(_Sun.xy, size.x / size.y);
                float cosine = clamp(dot(viewRay, sunRay), -1.0, 1.0);
                float3 sky = Atmosphere(viewRay, sunRay, cosine);
                // Cheap diffuse fill for light arriving from the upper atmosphere.
                // An artistic approximation, not an additional scattering integral.
                float grazing = exp(-12.0 * sunRay.y);
                sky *= lerp(float3(0.82, 1.0, 1.19), float3(1.35, 0.53, 0.86), grazing);
                sky += grazing * float3(0.044, 0.080, 0.24) * smoothstep(0.0, 0.55, viewRay.y);
                float3 direct = Sunlight(Earth, sunRay.y, float2(1, 1));
                float aa = max(fwidth(distanceToSun), 0.0001);
                float disc = 1.0 - smoothstep(0.39 * _Sun.z - aa, 0.39 * _Sun.z + aa, distanceToSun);
                sky += direct * (45.0 * disc + 1.25 * exp(-distanceToSun * 24.0));

                float2 p = (uv - float2(0.45, 0.43)) * scale;
                if (abs(p.y - 0.05) < 0.21 && abs(p.x + 0.15) < 0.56)
                {
                    float density = CloudDensity(p);
                    if (density > 0.001)
                    {
                        // A thin, painted layer at 2 km. Trace the mask toward the light
                        // to distinguish exposed wisps from shadowed folds.
                        float2 stepUV = delta / max(0.001, distanceToSun);
                        float depth = 0.42 * density + CloudDensity(p + stepUV * 0.014)
                            + 0.74 * CloudDensity(p + stepUV * 0.037)
                            + 0.43 * CloudDensity(p + stepUV * 0.079);
                        float3 beam = Sunlight(Earth + 2.0, sunRay.y, exp(-2.0 / Heights));
                        float forward = pow(saturate(cosine), 24.0);
                        float3 ambient = min(sky, 1.0) * 0.31 + float3(0.09, 0.11, 0.16);
                        float3 cloud = ambient + beam * (0.24 + (2.4 + 5.0 * forward)
                            * exp(-1.32 * depth));
                        sky = lerp(cloud, sky, exp(-5.3 * density));
                    }
                }
                // Leave HDR highlights intact for the scene volume tone mapper.
                return half4(sky, 1.0);
            }
            ENDHLSL
        }
    }
}
