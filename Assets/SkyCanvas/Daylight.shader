Shader "Infinite Azure/Daylight"
{
    Properties
    {
        _Sun ("Sun (UV, interaction radius)", Vector) = (0.69, 0.68, 0.043, 0)
        [HideInInspector] _CloudNoise ("Cloud noise", 3D) = "black" {}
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
            #pragma target 4.5
            #include "Packages/com.unity.render-pipelines.universal/ShaderLibrary/Core.hlsl"

            CBUFFER_START(UnityPerMaterial)
                float4 _Sun;
            CBUFFER_END

            TEXTURE3D(_CloudNoise);
            SAMPLER(sampler_CloudNoise);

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

            // All distances in kilometres. Coefficients in inverse kilometres.
            static const float Planet = 6371.0;
            static const float2 Heights = float2(8.0, 1.2);
            static const float3 Air = float3(0.0058, 0.0135, 0.0331);
            static const float Haze = 0.006;
            static const float3 Ozone = float3(0.00065, 0.00188, 0.000085);
            static const float Base = 1.35;
            static const float Thickness = 1.65;
            static const float Extinction = 14.0;

            float3 Direction(float2 uv, float aspect)
            {
                return normalize(float3((uv.x - 0.5) * aspect, uv.y, 0.97));
            }

            float Phase(float mu, float g)
            {
                float denom = 1.0 + g * g - 2.0 * g * mu;
                return (1.0 - g * g) / (denom * sqrt(denom));
            }

            // Chapman approximation with a finite tangent column at the horizon.
            // Approximate the ozone layer by its integrated 15 km equivalent width.
            float3 Sunlight(float height, float mu)
            {
                float2 column = exp(-height / Heights) * 2.0 * Heights /
                    (mu + sqrt(mu * mu + (8.0 / PI) * Heights / (Planet + height)));
                float ozoneDepth = clamp(40.0 - height, 0.0, 15.0) /
                    sqrt(mu * mu + max(25.0 - height, 0.0) * (2.0 / Planet) + 0.0005);
                return exp(-Air * column.x - Haze * column.y - Ozone * ozoneDepth);
            }

            float3 Atmosphere(float3 ray, float3 sun, float mu)
            {
                float proj = Planet * ray.y;
                float path = sqrt(proj * proj + 80.0 * (2.0 * Planet + 80.0)) - proj;
                float3 airLight = 0, hazeLight = 0, optical = 0;
                const int samples = 14;
                [loop]
                for (int i = 0; i < samples; i++)
                {
                    float dt = path * (2 * i + 1) / (samples * samples);
                    float t = path * i * i / (samples * samples) + 0.5 * dt;
                    float r = sqrt(Planet * Planet + t * (2.0 * proj + t));
                    float h = max(0.0, r - Planet);
                    float2 segment = dt * exp(-h / Heights);
                    float3 tau = Air * segment.x + Haze * segment.y
                               + Ozone * dt * saturate(1.0 - abs(h - 25.0) / 15.0);
                    float localSun = max(0.0, (Planet * sun.y + t * mu) / r);
                    float3 energy = Sunlight(h, localSun) * exp(-optical - 0.5 * tau);
                    airLight += energy * segment.x;
                    hazeLight += energy * segment.y;
                    optical += tau;
                }
                float3 scattered = airLight * Air * (0.75 * (1.0 + mu * mu))
                                 + hazeLight * (0.90 * Haze * Phase(mu, 0.80));
                // Diffuse sky fill stands in for higher orders of scattering.
                float3 diffuse = float3(0.014, 0.031, 0.068) * (1.0 - exp(-optical * 3.0));
                // Exposure and a mild blue-sky colour response; keep highlights linear.
                float3 colour = scattered * float3(0.78, 1.03, 1.32) + diffuse;
                return colour * (1.0 + 0.34 * exp(-12.0 * sun.y));
            }

            float4 Noise(float3 uvw)
            {
                return SAMPLE_TEXTURE3D_LOD(_CloudNoise, sampler_CloudNoise, uvw, 0);
            }

            // Weather varies across kilometres, but stays fixed as the sun moves.
            // The broad field, rounded cells and fine erosion have different scales.
            float Density(float3 p, bool fine)
            {
                float h = (p.y - Base) / Thickness;
                if (h <= 0.0 || h >= 1.0) return 0.0;
                float2 wind = float2(0.24, -0.02) * h;
                p.xz -= wind;
                float cover = Noise(float3(p.xz * 0.048, 0.28) + float3(0.21, 0.37, 0)).r;
                float4 n = Noise(p * float3(0.154, 0.188, 0.154) + float3(0.15, 0.74, 0.27));
                float shape = n.r * 0.66 + n.g * 0.34 + (cover - 0.5) * 0.63;
                float baseCut = 0.46 * saturate(1.0 - 10.0 * h);
                float body = shape - 0.545 - baseCut - 0.29 * h * h;
                if (fine && body > -0.08)
                {
                    float4 detail = Noise(p.zxy * 0.78);
                    body += 0.14 * (detail.g - 0.49) + 0.09 * (detail.r - 0.5);
                    body += 0.04 * (Noise(p.yzx * 2.56).g - 0.47);
                }
                return saturate(body * 6.0) * smoothstep(0.0, 0.05, h)
                     * (1.0 - smoothstep(0.78, 1.0, h));
            }

            float ShadowDepth(float3 p, float3 sun)
            {
                // Geometric spacing resolves the nearest folds of the cloud first.
                float depth = 0.0, distance = 0.0, stepLength = 0.052;
                [unroll] for (int j = 0; j < 6; j++)
                {
                    float3 q = p + sun * (distance + 0.5 * stepLength);
                    depth += Density(q, j < 2) * stepLength;
                    distance += stepLength;
                    stepLength *= 1.72;
                }
                return Extinction * depth;
            }

            float3 MarchClouds(float3 background, float3 sky, float3 ray, float3 sun, float mu, float jitter)
            {
                const float farLimit = 38.0;
                float start = Base / max(0.001, ray.y);
                if (start >= farLimit) return background;
                float end = min((Base + Thickness) / ray.y, farLimit);
                const int count = 76;
                float ds = (end - start) / count;
                float t = start + (0.5 + 0.065 * jitter) * ds;
                float3 frontLight = Sunlight(Base, sun.y);
                float3 topLight = Sunlight(Base + Thickness, sun.y);
                float daylight = smoothstep(0.0, 0.36, sun.y);
                float3 ambient = lerp(float3(0.045, 0.060, 0.107), float3(0.26, 0.34, 0.51), daylight);
                float phase = 0.76 * Phase(mu, 0.62) + 0.24 * Phase(mu, -0.18);
                float phase2 = Phase(mu, 0.31);
                float transmission = 1.0;
                float3 light = 0.0;
                float weightedDistance = 0.0;
                [loop] for (int i = 0; i < count; i++)
                {
                    float sampleDistance = t + i * ds;
                    float3 p = ray * sampleDistance;
                    float density = Density(p, true);
                    if (density < 0.001) continue;
                    float h = saturate((p.y - Base) / Thickness);
                    float alpha = 1.0 - exp(-Extinction * density * ds);
                    float shadow = ShadowDepth(p, sun);
                    float3 beam = lerp(frontLight, topLight, h);
                    // Successive scattering orders broaden the forward lobe and
                    // let diffused light reach inside the optically thick volumes.
                    float lighting = phase * exp(-shadow)
                                   + 0.48 * phase2 * exp(-0.41 * shadow)
                                   + 0.26 * exp(-0.16 * shadow);
                    float powder = 1.0 - 0.48 * exp(-4.0 * density);
                    float3 source = ambient * (0.54 + h) + beam * (0.64 * lighting * powder);
                    float weight = transmission * alpha;
                    light += weight * source;
                    weightedDistance += weight * sampleDistance;
                    transmission *= 1.0 - alpha;
                    if (transmission < 0.004) break;
                }
                // Restore airlight between the camera and the visible cloud face.
                float distance = weightedDistance / max(0.001, 1.0 - transmission);
                float3 contrast = exp(-float3(0.036, 0.049, 0.085) * distance);
                contrast *= 1.0 - smoothstep(24.0, farLimit, distance);
                return background * transmission + lerp(sky * (1.0 - transmission), light, contrast);
            }

            // A separate thin high layer, stretched into turbulent ice-crystal streaks.
            float3 Cirrus(float3 sky, float3 ray, float3 sun, float mu)
            {
                float2 p = 7.0 * ray.xz / max(ray.y, 0.08);
                float2 shear = float2(p.x, p.y + 0.15 * p.x);
                float4 warp = Noise(float3(shear * 0.031, 0.64));
                float3 uv = float3(shear * float2(0.047, 0.146), 0.31);
                uv.y += warp.b * 0.74 + warp.g * 0.046;
                float streak = 0.53 * Noise(uv).r + 0.30 * Noise(uv * 2.73).g
                             + 0.17 * Noise(uv.yzx * 7.8).g;
                float veil = smoothstep(0.52, 0.78, streak + 0.68 * (warp.r - 0.5));
                veil *= 0.17 * smoothstep(0.08, 0.24, ray.y);
                return lerp(sky, 0.20 * sky + Sunlight(7.0, sun.y) * (0.65 + 0.35 * Phase(mu, 0.52)), veil);
            }

            half4 Frag(Varyings input) : SV_Target
            {
                float2 uv = input.screen.xy / input.screen.w;
                float aspect = _ScaledScreenParams.x / _ScaledScreenParams.y;
                float3 ray = Direction(uv, aspect);
                float3 sun = Direction(_Sun.xy, aspect);
                float mu = clamp(dot(ray, sun), -1.0, 1.0);
                float3 sky = Atmosphere(ray, sun, mu);
                float3 background = _Sun.w > 0.0 ? Cirrus(sky, ray, sun, mu) : sky;
                // The physical disc is small; preserve a forgiving grab area in C#.
                float angle = length(ray - sun);
                float radius = 0.108 * _Sun.z;
                float aa = max(fwidth(angle) * 0.65, 0.0001);
                float disc = 1.0 - smoothstep(radius - aa, radius + aa, angle);
                float glare = 2.5 / (1.0 + angle * angle * 3500.0);
                background += Sunlight(0.0, sun.y) * (170.0 * disc + glare);
                float jitter = frac(52.982 * frac(dot(input.positionCS.xy, float2(0.06711, 0.00584)))) - 0.5;
                float3 hdr = _Sun.w > 0.0 ? MarchClouds(background, sky, ray, sun, mu, jitter) : background;
                // The camera volume handles bloom and tone mapping exactly once.
                return half4(hdr, 1.0);
            }
            ENDHLSL
        }
    }
}
