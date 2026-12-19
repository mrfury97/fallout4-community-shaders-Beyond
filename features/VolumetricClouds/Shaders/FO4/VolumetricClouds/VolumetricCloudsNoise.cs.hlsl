// SPDX-License-Identifier: GPL-3.0-or-later
// One-time GPU procedural 3D Perlin-Worley / Worley noise baker + dirty-only NDF & Upper cloud maps.
// Zero external DDS assets required.
#ifndef COMPUTESHADER
#	define COMPUTESHADER
#endif
#ifndef PASS_ID
#	define PASS_ID 0
#endif

#ifndef FRAMEBUFFER_REGISTER
#	define FRAMEBUFFER_REGISTER b4
#endif
#include "Common/FrameBuffer.hlsli"
#include "Common/SharedData.hlsli"
#include "FO4/VolumetricClouds/VolumetricCloudsCommon.hlsli"

// Periodic integer hashes for seamless tileable 3D and 2D noise.
float3 Hash33(float3 p, float period)
{
	p = p - floor(p / period) * period;
	p = float3(
		dot(p, float3(127.1f, 311.7f, 74.7f)),
		dot(p, float3(269.5f, 183.3f, 246.1f)),
		dot(p, float3(113.5f, 271.9f, 124.6f)));
	return frac(sin(p) * 43758.5453123f);
}

float2 Hash22(float2 p, float period)
{
	p = p - floor(p / period) * period;
	p = float2(
		dot(p, float2(127.1f, 311.7f)),
		dot(p, float2(269.5f, 183.3f)));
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
	[unroll] for (int i = 0; i < 4; ++i)
	{
		sum += GradientNoise3D(uvw, f) * amp;
		norm += amp;
		f *= 2.0f;
		amp *= 0.5f;
	}
	return saturate(sum / max(norm, 1e-5f));
}

float Worley3D(float3 uvw, float period)
{
	float3 p = uvw * period;
	float3 i = floor(p);
	float3 f = frac(p);
	float minDistSq = 10.0f;
	[unroll] for (int z = -1; z <= 1; ++z)
	[unroll] for (int y = -1; y <= 1; ++y)
	[unroll] for (int x = -1; x <= 1; ++x)
	{
		float3 offs = float3(x, y, z);
		float3 pt = offs + Hash33(i + offs, period) - f;
		minDistSq = min(minDistSq, dot(pt, pt));
	}
	return saturate(1.0f - sqrt(minDistSq));
}

float WorleyFbm3D(float3 uvw, float baseFreq)
{
	return saturate(
		Worley3D(uvw, baseFreq) * 0.625f +
		Worley3D(uvw, baseFreq * 2.0f) * 0.25f +
		Worley3D(uvw, baseFreq * 4.0f) * 0.125f);
}

float ValueNoise2D(float2 uv, float period)
{
	float2 p = uv * period;
	float2 i = floor(p);
	float2 f = frac(p);
	float2 u = f * f * (3.0f - 2.0f * f);
	float a = Hash22(i + float2(0, 0), period).x;
	float b = Hash22(i + float2(1, 0), period).x;
	float c = Hash22(i + float2(0, 1), period).x;
	float d = Hash22(i + float2(1, 1), period).x;
	return lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y);
}

float Fbm2D(float2 uv, float baseFreq, int octaves)
{
	float sum = 0.0f, amp = 0.5f, norm = 0.0f, f = baseFreq;
	[loop] for (int i = 0; i < octaves; ++i)
	{
		sum += ValueNoise2D(uv, f) * amp;
		norm += amp;
		f *= 2.0f;
		amp *= 0.5f;
	}
	return saturate(sum / max(norm, 1e-5f));
}

float Worley2D(float2 uv, float period)
{
	float2 p = uv * period;
	float2 i = floor(p);
	float2 f = frac(p);
	float minD = 10.0f;
	[unroll] for (int y = -1; y <= 1; ++y)
	[unroll] for (int x = -1; x <= 1; ++x)
	{
		float2 offs = float2(x, y);
		float2 pt = offs + Hash22(i + offs, period) - f;
		minD = min(minD, dot(pt, pt));
	}
	return saturate(1.0f - sqrt(minD));
}

#if PASS_ID == 0
// 128^3 Perlin-Worley + 3-octave Worley base shape noise
RWTexture3D<float4> OutNoise3D : register(u0);

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid >= 128u))
		return;
	float3 uvw = (float3(tid) + 0.5f) / 128.0f;
	float perlin = PerlinFbm3D(uvw, 4.0f);
	float w1 = WorleyFbm3D(uvw, 4.0f);
	float pw = VolCloudMath::RemapClamped(perlin, -(1.0f - w1), 1.0f, 0.0f, 1.0f);
	float w2 = WorleyFbm3D(uvw, 8.0f);
	float w3 = WorleyFbm3D(uvw, 16.0f);
	OutNoise3D[tid] = float4(pw, w1, w2, w3);
}

#elif PASS_ID == 1
// 64^3 Worley erosion detail (RG) + smooth 3D curl/turbulence warp offsets (BA)
RWTexture3D<float4> OutNoise3D : register(u0);

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid >= 64u))
		return;
	float3 uvw = (float3(tid) + 0.5f) / 64.0f;
	float w1 = saturate((WorleyFbm3D(uvw, 3.0f) - 0.25f) / 0.62f);
	float w2 = saturate(((Worley3D(uvw, 6.0f) * 0.65f + Worley3D(uvw, 12.0f) * 0.35f) - 0.22f) / 0.65f);
	float curlX = PerlinFbm3D(uvw + float3(0.17f, 0.43f, 0.29f), 3.0f);
	float curlY = PerlinFbm3D(uvw + float3(0.71f, 0.13f, 0.61f), 3.0f);
	OutNoise3D[tid] = float4(w1, w2, curlX, curlY);
}

#elif PASS_ID == 2
// 512^2 Stretched, domain-warped stratocumulus NDF (R=coverage, G=cloudType, B=minHeight, A=maxHeight)
RWTexture2D<float4> OutNdf2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid.xy >= 512u))
		return;
	float2 uv = (float2(tid.xy) + 0.5f) / 512.0f;

	// Domain warp + anisotropic horizontal stretch for wide interconnected stratocumulus shelves.
	float2 warp = float2(
		Fbm2D(uv, 4.0f, 3),
		Fbm2D(uv + float2(0.37f, 0.23f), 4.0f, 3)) - 0.5f;
	float2 warped = uv + warp * 0.15f;
	float2 stretched = float2(warped.x * 1.0f, warped.y * 1.55f);

	float macro = Fbm2D(stretched, 3.0f, 4) * 0.50f + Fbm2D(warped + float2(0.13f, 0.51f), 7.0f, 4) * 0.50f;
	float cells = Worley2D(stretched, 6.0f) * 0.55f + Worley2D(warped + float2(0.29f, 0.71f), 12.0f) * 0.45f;
	float baseField = lerp(macro, cells, 0.55f);
	// Torn ragged openings so decks break up organically into irregular sheets instead of oval saucers.
	float tear = Fbm2D(warped * 2.4f + float2(0.61f, 0.17f), 9.0f, 4);
	baseField = saturate(baseField - max(0.52f - tear, 0.0f) * 0.60f);

	float thresh = lerp(0.84f, 0.14f, saturate(VC_Coverage));
	float cov = smoothstep(thresh - 0.08f, thresh + 0.12f, baseField);

	// Blend smoothly: 0.2-0.35 broken Metro stratus, 0.4-0.6 STALKER 2 stratocumulus, 0.8+ towering cumulus/anvil.
	float typeNoise = Fbm2D(warped + float2(0.19f, 0.61f), 3.0f, 3);
	float cType = saturate(VC_CloudType + (typeNoise - 0.5f) * 0.32f);

	float hMin = saturate(lerp(0.06f, 0.0f, cType) + (Fbm2D(warped + 0.43f, 6.0f, 2) - 0.5f) * 0.05f);
	float shelfTop = lerp(0.28f, 0.48f, saturate((cType - 0.15f) / 0.25f));
	float scTop = lerp(0.42f, 0.76f, saturate((cType - 0.35f) / 0.30f));
	float cuTop = lerp(0.72f, 0.98f, saturate((cType - 0.65f) / 0.35f));
	float targetTop = cType < 0.35f ? shelfTop : (cType < 0.65f ? scTop : cuTop);
	float hMax = saturate(targetTop * (0.68f + 0.32f * cov));
	hMax = max(hMax, hMin + 0.16f);

	OutNdf2D[tid.xy] = float4(cov, cType, hMin, hMax);
}

#elif PASS_ID == 3
// 512^2 Mid Altocumulus (R) + Cirrus Warp (GB) + Cirrus Streaks (A)
RWTexture2D<float4> OutUpper2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid.xy >= 512u))
		return;
	float2 uv = (float2(tid.xy) + 0.5f) / 512.0f;
	float midMacro = Fbm2D(uv + float2(0.11f, 0.73f), 6.0f, 4);
	float midCells = Worley2D(uv, 12.0f) * 0.65f + Worley2D(uv + 0.29f, 24.0f) * 0.35f;
	float mid = saturate(lerp(midMacro, midCells, 0.55f));

	float warpX = Fbm2D(uv + float2(0.31f, 0.17f), 4.0f, 3);
	float warpY = Fbm2D(uv + float2(0.79f, 0.53f), 4.0f, 3);
	float2 warped = uv + (float2(warpX, warpY) - 0.5f) * 0.06f;
	float streaks = Fbm2D(float2(warped.x * 2.2f, warped.y * 0.85f), 8.0f, 5);
	streaks = smoothstep(0.38f, 0.82f, streaks);

	OutUpper2D[tid.xy] = float4(mid, warpX, warpY, streaks);
}
#endif
