// SPDX-License-Identifier: GPL-3.0-or-later
// One-time GPU bake of tileable 64^3 3D Perlin-Worley (R), fine Worley (G), and curl offsets (BA).
#ifndef COMPUTESHADER
#	define COMPUTESHADER
#endif

RWTexture3D<float4> OutFogNoise : register(u0);

float3 Hash33(float3 p, float period)
{
	p = p - floor(p / period) * period;
	p = float3(
		dot(p, float3(127.1f, 311.7f, 74.7f)),
		dot(p, float3(269.5f, 183.3f, 246.1f)),
		dot(p, float3(113.5f, 271.9f, 124.6f)));
	return frac(sin(p) * 43758.5453123f);
}

float GradientNoise3D(float3 uvw, float period)
{
	float3 p = uvw * period;
	float3 i = floor(p);
	float3 f = frac(p);
	float3 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);

	float n000 = dot(Hash33(i + float3(0, 0, 0), period) * 2.0f - 1.0f, f - float3(0, 0, 0));
	float n100 = dot(Hash33(i + float3(1, 0, 0), period) * 2.0f - 1.0f, f - float3(1, 0, 0));
	float n010 = dot(Hash33(i + float3(0, 1, 0), period) * 2.0f - 1.0f, f - float3(0, 1, 0));
	float n110 = dot(Hash33(i + float3(1, 1, 0), period) * 2.0f - 1.0f, f - float3(1, 1, 0));
	float n001 = dot(Hash33(i + float3(0, 0, 1), period) * 2.0f - 1.0f, f - float3(0, 0, 1));
	float n101 = dot(Hash33(i + float3(1, 0, 1), period) * 2.0f - 1.0f, f - float3(1, 0, 1));
	float n011 = dot(Hash33(i + float3(0, 1, 1), period) * 2.0f - 1.0f, f - float3(0, 1, 1));
	float n111 = dot(Hash33(i + float3(1, 1, 1), period) * 2.0f - 1.0f, f - float3(1, 1, 1));

	return lerp(
		lerp(lerp(n000, n100, u.x), lerp(n010, n110, u.x), u.y),
		lerp(lerp(n001, n101, u.x), lerp(n011, n111, u.x), u.y),
		u.z) * 0.5f + 0.5f;
}

float PerlinFbm3D(float3 uvw, float baseFreq)
{
	float sum = 0.0f, amp = 0.5f, norm = 0.0f, f = baseFreq;
	[unroll] for (int i = 0; i < 3; ++i)
	{
		sum += GradientNoise3D(uvw, f) * amp;
		norm += amp;
		f *= 2.0f;
		amp *= 0.5f;
	}
	return saturate((sum / max(norm, 1e-5f) - 0.22f) / 0.56f);
}

float Worley3D(float3 uvw, float period)
{
	float3 p = uvw * period;
	float3 i = floor(p);
	float3 f = frac(p);
	float minD = 10.0f;
	[unroll] for (int z = -1; z <= 1; ++z)
	[unroll] for (int y = -1; y <= 1; ++y)
	[unroll] for (int x = -1; x <= 1; ++x)
	{
		float3 offs = float3(x, y, z);
		float3 pt = offs + Hash33(i + offs, period) - f;
		minD = min(minD, dot(pt, pt));
	}
	return saturate(((1.0f - sqrt(minD)) - 0.16f) / 0.72f);
}

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid >= 64u))
		return;
	float3 uvw = (float3(tid) + 0.5f) / 64.0f;
	float p = PerlinFbm3D(uvw, 3.0f);
	float w1 = Worley3D(uvw, 4.0f);
	float w2 = Worley3D(uvw, 8.0f);
	float pw = saturate(lerp(p, w1, 0.45f));

	const float eps = 1.0f / 64.0f;
	float dAz = PerlinFbm3D(uvw + float3(0, 0, eps) + 0.17f, 2.0f) - PerlinFbm3D(uvw - float3(0, 0, eps) + 0.17f, 2.0f);
	float dAy = PerlinFbm3D(uvw + float3(0, eps, 0) + 0.17f, 2.0f) - PerlinFbm3D(uvw - float3(0, eps, 0) + 0.17f, 2.0f);
	float curlX = saturate(dAz * 8.0f * 0.5f + 0.5f);
	float curlY = saturate(dAy * 8.0f * 0.5f + 0.5f);

	OutFogNoise[tid] = float4(pw, w2, curlX, curlY);
}
