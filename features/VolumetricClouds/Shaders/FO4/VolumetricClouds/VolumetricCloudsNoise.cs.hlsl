// SPDX-License-Identifier: GPL-3.0-or-later
// RDR2 SIGGRAPH 2019-inspired procedural GPU baker (zero external DDS assets):
//   PASS_ID 0: 128^3 high-contrast Perlin-Worley + 3-octave Worley billows
//   PASS_ID 1: 64^3 Worley erosion billows (RG) + finite-difference 3D curl warp (BA)
//   PASS_ID 2: 512^2 smooth quintic gradient RDR2 CloudMap (R=coverage, G=cloudType, B=wetness/density, A=1)
//   PASS_ID 3: 512^2 upper altocumulus (R) + cirrus warp (GB) + fine cirrus streaks (A)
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

float2 GradDir2D(float2 p, float period)
{
	float ang = Hash22(p, period).x * 6.28318530718f;
	float s, c;
	sincos(ang, s, c);
	return float2(c, s);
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

// Contrast-stretched cellular Worley billow spanning [0..1] for crisp cauliflower domes.
float WorleyBillow3D(float3 uvw, float period)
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
	return saturate(((1.0f - sqrt(minDistSq)) - 0.18f) / 0.72f);
}

// True 2D quintic gradient noise (replaces blocky ValueNoise2D for smooth organic weather fronts).
float GradNoise2D(float2 uv, float period)
{
	float2 p = uv * period;
	float2 i = floor(p);
	float2 f = frac(p);
	float2 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);

	float a = dot(GradDir2D(i + float2(0, 0), period), f - float2(0, 0));
	float b = dot(GradDir2D(i + float2(1, 0), period), f - float2(1, 0));
	float c = dot(GradDir2D(i + float2(0, 1), period), f - float2(0, 1));
	float d = dot(GradDir2D(i + float2(1, 1), period), f - float2(1, 1));
	return saturate(lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y) * 0.7071f + 0.5f);
}

float GradFbm2D(float2 uv, float baseFreq, int octaves)
{
	float sum = 0.0f, amp = 0.5f, norm = 0.0f, f = baseFreq;
	[loop] for (int i = 0; i < octaves; ++i)
	{
		sum += GradNoise2D(uv, f) * amp;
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
	return saturate(((1.0f - sqrt(minD)) - 0.14f) / 0.76f);
}

#if PASS_ID == 0
// 128^3 high-contrast Perlin-Worley (R) + 3-octave Worley billows (GBA).
RWTexture3D<float4> OutNoise3D : register(u0);

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid >= 128u))
		return;
	float3 uvw = (float3(tid) + 0.5f) / 128.0f;
	// Contrast-stretch Perlin fBm to full [0..1] before positive Worley carving (fixes flat gray lump bug).
	float p = saturate((PerlinFbm3D(uvw, 4.0f) - 0.22f) / 0.56f);
	float w1 = WorleyBillow3D(uvw, 4.0f);
	float w2 = WorleyBillow3D(uvw, 8.0f);
	float w3 = WorleyBillow3D(uvw, 16.0f);
	float wFbm = w1 * 0.625f + w2 * 0.25f + w3 * 0.125f;
	float pw = VolCloudMath::RemapClamped(p, (1.0f - wFbm) * 0.75f, 1.0f, 0.0f, 1.0f);
	OutNoise3D[tid] = float4(pw, w1, w2, w3);
}

#elif PASS_ID == 1
// 64^3 Worley erosion billows (RG) + finite-difference 3D curl warp offsets (BA).
RWTexture3D<float4> OutNoise3D : register(u0);

float CurlPotentialA(float3 uvw)
{
	return PerlinFbm3D(uvw + float3(0.17f, 0.43f, 0.29f), 3.0f);
}

float CurlPotentialB(float3 uvw)
{
	return PerlinFbm3D(uvw + float3(0.71f, 0.13f, 0.61f), 3.0f);
}

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid >= 64u))
		return;
	float3 uvw = (float3(tid) + 0.5f) / 64.0f;
	float w1 = WorleyBillow3D(uvw, 4.0f);
	float w2 = WorleyBillow3D(uvw, 8.0f);

	// Central finite differences for smooth divergence-free-like 3D curl displacement.
	const float eps = 1.0f / 64.0f;
	float dAz = CurlPotentialA(uvw + float3(0, 0, eps)) - CurlPotentialA(uvw - float3(0, 0, eps));
	float dAy = CurlPotentialA(uvw + float3(0, eps, 0)) - CurlPotentialA(uvw - float3(0, eps, 0));
	float dBx = CurlPotentialB(uvw + float3(eps, 0, 0)) - CurlPotentialB(uvw - float3(eps, 0, 0));
	float dBz = CurlPotentialB(uvw + float3(0, 0, eps)) - CurlPotentialB(uvw - float3(0, 0, eps));

	float curlX = saturate((dAz - dBz) * 10.0f * 0.5f + 0.5f);
	float curlY = saturate((dBx - dAy) * 10.0f * 0.5f + 0.5f);
	OutNoise3D[tid] = float4(w1, w2, curlX, curlY);
}

#elif PASS_ID == 2
// 512^2 RDR2 CloudMap (R=coverage, G=cloudType, B=wetness/density, A=1.0) built with smooth gradient noise.
RWTexture2D<float4> OutNdf2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid.xy >= 512u))
		return;
	float2 uv = (float2(tid.xy) + 0.5f) / 512.0f;

	float2 warp = float2(
		GradFbm2D(uv, 3.0f, 3),
		GradFbm2D(uv + float2(0.37f, 0.23f), 3.0f, 3)) - 0.5f;
	float2 wuv = uv + warp * 0.11f;

	// Broad sweeping weather fronts with large clear sky openings (avoid polka-dot circles).
	float front = GradFbm2D(wuv, 2.0f, 4) * 0.52f + GradFbm2D(wuv + float2(0.19f, 0.53f), 4.0f, 4) * 0.30f + GradFbm2D(wuv + float2(0.67f, 0.11f), 8.0f, 3) * 0.18f;
	float cells = Worley2D(wuv, 3.0f) * 0.58f + Worley2D(wuv + float2(0.31f, 0.73f), 6.0f) * 0.42f;
	float field = lerp(front, cells, 0.38f);

	// Smooth broad weather coverage shaping (~45-55% broken cumulus/stratocumulus at Coverage=0.48).
	float thresh = lerp(0.86f, 0.20f, saturate(VC_Coverage));
	float cov = smoothstep(thresh - 0.11f, thresh + 0.13f, field);

	// Smooth meteorological cloud-type distribution: 0=stratus, 0.45=stratocumulus, 0.75=cumulus, 1=anvil.
	float typeField = GradFbm2D(wuv + float2(0.41f, 0.17f), 2.0f, 4);
	float cType = saturate(VC_CloudType + (typeField - 0.5f) * 0.42f);

	// Wetness / core density: thicker inside dense weather fronts.
	float wetNoise = GradFbm2D(wuv + float2(0.83f, 0.29f), 4.0f, 3);
	float wetness = saturate(0.35f + 0.65f * lerp(wetNoise, cov, 0.55f));

	OutNdf2D[tid.xy] = float4(cov, cType, wetness, 1.0f);
}

#elif PASS_ID == 3
// 512^2 Mid Altocumulus (R) + Cirrus Warp (GB) + Fine Cirrus Streaks (A)
RWTexture2D<float4> OutUpper2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (any(tid.xy >= 512u))
		return;
	float2 uv = (float2(tid.xy) + 0.5f) / 512.0f;
	float midMacro = GradFbm2D(uv + float2(0.11f, 0.73f), 4.0f, 4);
	float midCells = Worley2D(uv, 8.0f) * 0.60f + Worley2D(uv + float2(0.29f, 0.57f), 16.0f) * 0.40f;
	float mid = saturate(lerp(midMacro, midCells, 0.50f));

	float warpX = GradFbm2D(uv + float2(0.31f, 0.17f), 3.0f, 3);
	float warpY = GradFbm2D(uv + float2(0.79f, 0.53f), 3.0f, 3);
	float2 warped = uv + (float2(warpX, warpY) - 0.5f) * 0.04f;
	float streaks = GradFbm2D(float2(warped.x * 2.0f, warped.y * 0.8f), 6.0f, 5);
	streaks = smoothstep(0.42f, 0.80f, streaks);

	OutUpper2D[tid.xy] = float4(mid, warpX, warpY, streaks);
}
#endif
