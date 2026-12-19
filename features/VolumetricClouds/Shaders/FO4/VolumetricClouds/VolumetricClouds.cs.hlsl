// SPDX-License-Identifier: GPL-3.0-or-later
// RDR2 SIGGRAPH 2019-inspired volumetric cloud passes:
//   PASS_ID 0: 512x512 Deep/Exponential Cloud Shadow Map (RGBA16F: tau, minAltKm, transmittance, 1)
//   PASS_ID 1: Sparse 2x2 (High) / 4x4 (Performance) raymarch trace (RGBA16F color + R16F dist)
//   PASS_ID 2: Full-res temporal reconstruction with unjittered reprojection & silhouette bleed
//   PASS_ID 3: Amortized 64x64x6 temporal cloud cubemap for SkyReflectionCube / IBL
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

SamplerState LinearClampSamp : register(s0);
SamplerState LinearWrapSamp : register(s1);

Texture3D<float4> BaseNoiseTex : register(t0);
Texture3D<float4> DetailNoiseTex : register(t1);
Texture2D<float4> CloudMapTex : register(t2);
Texture2D<float4> UpperMapTex : register(t3);
Texture2D<float4> PhysSkyTrLut : register(t4);
Texture2D<float4> PhysSkySkyViewLut : register(t5);

// RDR2/Schneider 5 cone-offset near taps + 1 long-range macro shadow tap along light direction.
float LightOpticalDepthCone(float3 posKm, float3 lightDir)
{
	float3 up = abs(lightDir.z) < 0.99f ? float3(0.0f, 0.0f, 1.0f) : float3(1.0f, 0.0f, 0.0f);
	float3 t1 = normalize(cross(up, lightDir));
	float3 t2 = cross(lightDir, t1);

	static const float kDist[5] = { 0.08f, 0.20f, 0.40f, 0.72f, 1.20f };
	static const float kDt[5] = { 0.11f, 0.18f, 0.29f, 0.44f, 0.65f };
	static const float2 kCone[5] = {
		float2( 0.00f,  0.00f),
		float2( 0.62f,  0.34f),
		float2(-0.55f,  0.58f),
		float2( 0.28f, -0.76f),
		float2(-0.74f, -0.30f)
	};

	float tau = 0.0f;
	[unroll] for (uint i = 0u; i < 5u; ++i)
	{
		float d = kDist[i];
		float3 offset = (t1 * kCone[i].x + t2 * kCone[i].y) * (d * 0.28f);
		float3 p = posKm + lightDir * d + offset;
		tau += VolCloudMath::SampleLowDensity(p, BaseNoiseTex, DetailNoiseTex, CloudMapTex, LinearWrapSamp, false) * kDt[i];
	}
	// Long-range macro tap for dramatic cloud-to-cloud shadows across wide formations.
	float3 farP = posKm + lightDir * 3.0f;
	tau += VolCloudMath::SampleLowDensity(farP, BaseNoiseTex, DetailNoiseTex, CloudMapTex, LinearWrapSamp, false) * 1.15f;
	return tau * 0.95f;
}

void TraceCloudRay(
	float3 rayDir,
	float jitter,
	uint lowSteps,
	bool useDetail,
	out float4 outColor,
	out float outDistKm)
{
	outColor = float4(0.0f, 0.0f, 0.0f, 1.0f);
	outDistKm = 0.0f;
	if (rayDir.z <= -0.02f)
		return;

	const SharedData::PhysSkyData d = SharedData::physSkyData;
	float3 camWorldUnits = FrameBuffer::ViewToWorld(float3(0.0f, 0.0f, 0.0f), true) + FrameBuffer::CameraPosAdjust.xyz;
	float camAltKm = max(camWorldUnits.z * VolCloudMath::kGameUnitToKm, 0.002f);
	float3 camWorldKm = float3(camWorldUnits.xy * VolCloudMath::kGameUnitToKm, camAltKm);
	float3 posPlanet = float3(0.0f, 0.0f, VolCloudMath::kPlanetRadiusKm + camAltKm);

	float3 sunDir = normalize(d.sunDir);
	float3 moonDir = normalize(d.masserDir);
	float3 sunLight, moonLight, skyZenith, skyHorizon, groundBounce;
	VolCloudMath::GetCloudLightEnvironment(
		VC_LowBaseKm + VC_LowThicknessKm * 0.5f,
		PhysSkyTrLut, PhysSkySkyViewLut, LinearClampSamp,
		sunLight, moonLight, skyZenith, skyHorizon, groundBounce);

	float3 wTint = float3(VC_WeatherTintR, VC_WeatherTintG, VC_WeatherTintB);
	float wDarken = clamp(VC_WeatherDarken, 0.35f, 1.25f);
	float lightning = max(VC_LightningFlash, 0.0f);

	float cosSun = dot(rayDir, sunDir);
	float cosMoon = dot(rayDir, moonDir);
	bool moonActive = any(moonLight > 1e-5f);
	float dayFactor = smoothstep(-0.04f, 0.12f, sunDir.z);

	float3 inscatter = 0.0f;
	float T = 1.0f;
	float distSum = 0.0f;
	float weightSum = 0.0f;

	// Layer 1: Low RDR2 CloudMap shell (stratus / stratocumulus / cumulus / cumulonimbus anvil).
	float2 lowShell = VolCloudMath::IntersectShellFromGround(
		posPlanet, rayDir,
		VolCloudMath::kPlanetRadiusKm + VC_LowBaseKm,
		VolCloudMath::kPlanetRadiusKm + VC_LowBaseKm + VC_LowThicknessKm);

	if (lowShell.y > lowShell.x && lowShell.x < VolCloudMath::kMaxCloudDistKm) {
		float t0 = lowShell.x;
		float t1 = min(lowShell.y, VolCloudMath::kMaxCloudDistKm);
		float stepScale = (lowSteps < 48u) ? (64.0f / max(float(lowSteps), 1.0f)) : 1.0f;
		float dtInit = clamp(0.06f + t0 * 0.015f, 0.06f, 2.2f) * stepScale;
		float t = t0 + jitter * dtInit;
		bool inCloud = false;
		int emptyCount = 0;

		[loop] for (uint i = 0u; i < lowSteps; ++i)
		{
			if (t >= t1 || T <= 0.015f)
				break;
			float dtBase = clamp(0.06f + t * 0.015f, 0.06f, 2.2f) * stepScale;
			if (!inCloud) {
				// Coarse empty-space skipping using cheap macro CloudMap + baseNoise check.
				float dtCoarse = dtBase * 2.0f;
				float3 pCoarse = camWorldKm + rayDir * (t + 0.5f * dtCoarse);
				float macro = VolCloudMath::SampleLowDensity(pCoarse, BaseNoiseTex, DetailNoiseTex, CloudMapTex, LinearWrapSamp, false);
				if (macro > 1e-4f) {
					t = max(t - dtBase, t0);
					inCloud = true;
					emptyCount = 0;
					continue;
				}
				t += dtCoarse;
				continue;
			}

			float dt = dtBase;
			float3 pKm = camWorldKm + rayDir * (t + 0.5f * dt);
			float sigma = VolCloudMath::SampleLowDensity(pKm, BaseNoiseTex, DetailNoiseTex, CloudMapTex, LinearWrapSamp, useDetail);
			if (sigma > 1e-4f) {
				emptyCount = 0;
				float tauSun = LightOpticalDepthCone(pKm, sunDir);
				float msSun = VolCloudMath::DirectMultiScatter(tauSun, cosSun, VC_SilverLining, VC_PowderStrength);
				float3 direct = sunLight * msSun * VC_CloudBrightness;

				if (moonActive) {
					float tauMoon = LightOpticalDepthCone(pKm, moonDir);
					direct += moonLight * VolCloudMath::DirectMultiScatter(tauMoon, cosMoon, 0.45f, 0.25f) * VC_CloudBrightness;
				}

				float hNorm = saturate((pKm.z - VC_LowBaseKm) / max(VC_LowThicknessKm, 0.1f));
				float3 coolBase = skyZenith * 0.62f + skyHorizon * 0.34f + groundBounce * 0.14f;
				float3 warmTop = skyZenith * 0.80f + skyHorizon * 0.48f;
				// Preserve subtle ambient skyglow on night clouds so they never crush to black ink blots.
				float heightRamp = lerp(0.92f, lerp(0.56f, 1.0f, smoothstep(0.0f, 0.85f, hNorm)), dayFactor);
				float3 ambient = lerp(coolBase, warmTop, hNorm) * heightRamp * VC_AmbientStrength;
				float3 L = (direct * 0.165f + ambient * 0.46f * wDarken) * wTint;
				if (lightning > 0.01f) {
					L += float3(0.75f, 0.88f, 1.05f) * wTint * lightning * exp(-tauSun * 0.35f) * 0.55f;
				}

				float stepTr = exp(-sigma * dt);
				float w = T * (1.0f - stepTr);
				inscatter += w * L;
				distSum += w * t;
				weightSum += w;
				T *= stepTr;
			} else {
				emptyCount++;
				if (emptyCount >= 4)
					inCloud = false;
			}
			t += dt;
		}
	}

	// Layer 2: Mid Altocumulus slab (lightweight 4-step pass).
	if (T > 0.04f && VC_MidCoverage > 0.01f) {
		float midBase = VC_LowBaseKm + VC_LowThicknessKm + 0.7f;
		float2 midShell = VolCloudMath::IntersectShellFromGround(
			posPlanet, rayDir,
			VolCloudMath::kPlanetRadiusKm + midBase,
			VolCloudMath::kPlanetRadiusKm + midBase + 1.1f);
		if (midShell.y > midShell.x && midShell.x < VolCloudMath::kMaxCloudDistKm) {
			float t0 = midShell.x;
			float t1 = min(midShell.y, VolCloudMath::kMaxCloudDistKm);
			float dt = (t1 - t0) * 0.25f;
			float t = t0 + jitter * dt;
			[unroll] for (uint m = 0u; m < 4u; ++m)
			{
				if (T <= 0.03f)
					break;
				float3 pKm = camWorldKm + rayDir * (t + 0.5f * dt);
				float sigma = VolCloudMath::SampleMidDensity(pKm, BaseNoiseTex, UpperMapTex, LinearWrapSamp);
				if (sigma > 1e-4f) {
					float phase = VolCloudMath::DirectMultiScatter(0.18f, cosSun, VC_SilverLining * 0.7f, 0.2f);
					float3 L = (sunLight * phase * 0.095f * VC_CloudBrightness + (skyZenith * 0.62f + skyHorizon * 0.30f) * VC_AmbientStrength * 0.52f * wDarken) * lerp(float3(1.0f, 1.0f, 1.0f), wTint, 0.75f);
					if (moonActive)
						L += moonLight * 0.35f * wTint;
					float stepTr = exp(-sigma * dt);
					float w = T * (1.0f - stepTr);
					inscatter += w * L;
					distSum += w * t;
					weightSum += w;
					T *= stepTr;
				}
				t += dt;
			}
		}
	}

	// Layer 3: High Cirrus analytic sheet (single sphere intersection).
	if (T > 0.04f && VC_CirrusCoverage > 0.01f && rayDir.z > 0.02f) {
		float tCirrus = PhysSkyMath::RaySphereIntersect(posPlanet, rayDir, VolCloudMath::kPlanetRadiusKm + VolCloudMath::kCirrusAltKm).y;
		if (tCirrus > 0.0f && tCirrus < 110.0f) {
			float3 pKm = camWorldKm + rayDir * tCirrus;
			float sigma = VolCloudMath::SampleCirrusDensity(pKm.xy, UpperMapTex, LinearWrapSamp);
			if (sigma > 1e-4f) {
				float cPhase = VolCloudMath::DirectMultiScatter(0.12f, cosSun, VC_SilverLining * 0.9f, 0.1f);
				float3 L = (sunLight * cPhase * 0.095f * VC_CloudBrightness + skyZenith * 0.52f * VC_AmbientStrength * wDarken) * lerp(float3(1.0f, 1.0f, 1.0f), wTint, 0.60f);
				if (moonActive)
					L += moonLight * 0.35f * wTint;
				float stepTr = exp(-sigma);
				float w = T * (1.0f - stepTr);
				inscatter += w * L;
				distSum += w * tCirrus;
				weightSum += w;
				T *= stepTr;
			}
		}
	}

	// Exact Bruneton (2017) atmospheric transmittance + SkyView inscatter between camera and cloud.
	float opacity = saturate(1.0f - T);
	if (weightSum > 1e-5f) {
		outDistKm = distSum / weightSum;
		if (VC_PhysSkyActive != 0u) {
			float3 camToCloudTr = VolCloudMath::ComputeCameraToCloudTransmittance(
				posPlanet, rayDir, outDistKm, PhysSkyTrLut, LinearClampSamp, d);
			float2 sUv = PhysSkyMath::SkyViewDirToUv(normalize(float3(rayDir.x, rayDir.y, max(rayDir.z, 0.01f))), d.rPlanet, d.zCameraPlanet);
			float3 skyAlongRay = PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, sUv.x, sUv.y);
			inscatter = inscatter * camToCloudTr + skyAlongRay * (1.0f - camToCloudTr) * opacity;
		}
	}

	float horizonFade = smoothstep(-0.01f, 0.035f, rayDir.z);
	inscatter *= horizonFade;
	T = lerp(1.0f, T, horizonFade);

	outColor = float4(clamp(inscatter, 0.0f, 32.0f), saturate(T));
}

#if PASS_ID == 0
// 512x512 RDR2-style Deep/Exponential Cloud Shadow Map (R=opticalDepth, G=minAltKm, B=transmittance, A=1).
RWTexture2D<float4> OutShadow2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= 512u || tid.y >= 512u)
		return;
	float2 uv = (float2(tid.xy) + 0.5f) / 512.0f;
	float2 xyKm = float2(VC_ShadowCenterKmX, VC_ShadowCenterKmY) + (uv - 0.5f) * (VC_ShadowHalfExtentKm * 2.0f);
	float3 sunDir = normalize(SharedData::physSkyData.sunDir);
	float sunZ = max(sunDir.z, 0.35f);

	float3 baseKm = float3(xyKm, VC_LowBaseKm);
	float sliceDz = VC_LowThicknessKm / 16.0f;
	float stepDist = sliceDz / sunZ;
	float tau = 0.0f;
	float minAltKm = VC_LowBaseKm + VC_LowThicknessKm;

	[unroll] for (uint k = 0u; k < 16u; ++k)
	{
		float alt = VC_LowBaseKm + (float(k) + 0.5f) * sliceDz;
		float t = (alt - VC_LowBaseKm) / sunZ;
		float3 p = baseKm + sunDir * t;
		float sigma = VolCloudMath::SampleLowDensity(p, BaseNoiseTex, DetailNoiseTex, CloudMapTex, LinearWrapSamp, false);
		if (sigma > 1e-4f) {
			minAltKm = min(minAltKm, alt);
			tau += sigma * stepDist;
		}
	}

	float tr = saturate(exp(-tau * 0.42f));
	OutShadow2D[tid.xy] = float4(tau, minAltKm, tr, 1.0f);
}

#elif PASS_ID == 1
// Sparse 2x2 (High) / 4x4 (Performance) raymarch trace with 8x8 Bayer + golden-ratio jitter.
RWTexture2D<float4> OutTraceColor : register(u0);
RWTexture2D<float> OutTraceDepth : register(u1);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= VC_TraceW || tid.y >= VC_TraceH)
		return;
	uint stride = max(VC_TraceStride, 1u);
	uint2 px = min(tid.xy * stride + uint2(VC_PhaseX, VC_PhaseY), uint2(VC_FullW - 1u, VC_FullH - 1u));
	float rawDepth = SharedData::DepthTexture.Load(int3(px, 0)).r;
	if (rawDepth < 0.99999f) {
		OutTraceColor[tid.xy] = float4(0.0f, 0.0f, 0.0f, 1.0f);
		// Negative depth marks skipped foreground geometry so Recon never blurs tree silhouettes.
		OutTraceDepth[tid.xy] = -1.0f;
		return;
	}

	float2 uv = (float2(px) + 0.5f) / float2(VC_FullW, VC_FullH);
	float2 ndc = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
	float4 viewFar = mul(FrameBuffer::CameraProjUnjitteredInverse, float4(ndc, 0.5f, 1.0f));
	float3 rayView = normalize(viewFar.xyz / max(abs(viewFar.w), 1e-6f));
	float3 rayDir = normalize(FrameBuffer::ViewToWorld(rayView, false));

	float jitter = VolCloudMath::CloudJitter(px, VC_FrameCount);
	float4 col;
	float distKm;
	TraceCloudRay(rayDir, jitter, max(VC_LowSteps, 40u), true, col, distKm);

	OutTraceColor[tid.xy] = col;
	OutTraceDepth[tid.xy] = distKm;
}

#elif PASS_ID == 2
// Full-resolution temporal reconstruction with 3x3 trace variance clamp, unjittered reprojection, and silhouette bleed.
Texture2D<float4> TraceColorTex : register(t6);
Texture2D<float> TraceDepthTex : register(t7);
Texture2D<float4> HistoryColorTex : register(t8);
Texture2D<float> HistoryDepthTex : register(t9);

RWTexture2D<float4> OutColorTex : register(u0);
RWTexture2D<float> OutDepthTex : register(u1);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= VC_FullW || tid.y >= VC_FullH)
		return;
	uint2 px = tid.xy;
	float rawDepth = SharedData::DepthTexture.Load(int3(px, 0)).r;
	uint stride = max(VC_TraceStride, 1u);
	uint2 traceCoord = min(px / stride, uint2(VC_TraceW - 1u, VC_TraceH - 1u));
	bool isSky = (rawDepth >= 0.99999f);
	bool isTraced = isSky && ((px.x % stride) == VC_PhaseX) && ((px.y % stride) == VC_PhaseY);
	float4 currSample = TraceColorTex.Load(int3(traceCoord, 0));
	float currDist = TraceDepthTex.Load(int3(traceCoord, 0));
	bool currValid = isSky && (currDist >= 0.0f);

	// Gather 3x3 trace neighborhood skipping foreground geometry (-1.0) to eliminate branch halos.
	float4 nMin = float4(1e6f, 1e6f, 1e6f, 1.0f);
	float4 nMax = float4(-1e6f, -1e6f, -1e6f, 0.0f);
	float4 avgFill = 0.0f;
	float avgDist = 0.0f;
	float fillCount = 0.0f;
	[unroll] for (int dy = -1; dy <= 1; ++dy)
	[unroll] for (int dx = -1; dx <= 1; ++dx)
	{
		int2 tc = clamp(int2(traceCoord) + int2(dx, dy), int2(0, 0), int2(VC_TraceW - 1u, VC_TraceH - 1u));
		float d = TraceDepthTex.Load(int3(tc, 0));
		if (d >= 0.0f) {
			float4 s = TraceColorTex.Load(int3(tc, 0));
			nMin = min(nMin, s);
			nMax = max(nMax, s);
			avgFill += s;
			avgDist += d;
			fillCount += 1.0f;
		}
	}
	float4 bilinearFill = fillCount > 0.0f ? (avgFill / fillCount) : float4(0.0f, 0.0f, 0.0f, 1.0f);
	float fillDist = fillCount > 0.0f ? (avgDist / fillCount) : 0.0f;
	if (!isSky) {
		OutColorTex[px] = max(bilinearFill, 0.0f);
		OutDepthTex[px] = -1.0f;
		return;
	}
	if (!currValid) {
		currSample = bilinearFill;
		currDist = fillDist;
		isTraced = false;
	}
	if (nMin.x > nMax.x) {
		nMin = bilinearFill;
		nMax = bilinearFill;
	}

	float2 uv = (float2(px) + 0.5f) / float2(VC_FullW, VC_FullH);
	float2 ndc = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
	float4 viewFar = mul(FrameBuffer::CameraProjUnjitteredInverse, float4(ndc, 0.5f, 1.0f));
	float3 rayView = normalize(viewFar.xyz / max(abs(viewFar.w), 1e-6f));
	float3 rayDir = normalize(FrameBuffer::ViewToWorld(rayView, false));

	float sampleDistKm = isTraced ? currDist : fillDist;
	bool hasCloud = sampleDistKm > 1e-3f;
	float reprojDistKm = hasCloud ? sampleDistKm : 20.0f;
	float3 camRelOrigin = FrameBuffer::ViewToWorld(float3(0.0f, 0.0f, 0.0f), true);
	float3 camDelta = FrameBuffer::CameraPosAdjust.xyz - FrameBuffer::CameraPreviousPosAdjust.xyz;
	float3 cloudRelPrev = camRelOrigin + rayDir * (reprojDistKm * VolCloudMath::kKmToGameUnit)
		+ camDelta
		- float3(VC_WindDeltaKmX, VC_WindDeltaKmY, 0.0f) * VolCloudMath::kKmToGameUnit;
	float4 prevClip = mul(FrameBuffer::CameraPreviousViewProjUnjittered, float4(cloudRelPrev, 1.0f));
	bool validHist = (VC_ResetHistory == 0u) && (length(camDelta) <= 2000.0f) && (prevClip.w > 1e-4f);
	float2 prevUv = validHist ? (prevClip.xy / prevClip.w * float2(0.5f, -0.5f) + 0.5f) : float2(-1.0f, -1.0f);
	if (any(prevUv < 0.0f) || any(prevUv > 1.0f))
		validHist = false;

	float4 outCol = isTraced ? currSample : bilinearFill;
	float outDist = isTraced ? currDist : fillDist;

	if (validHist) {
		float histDist = HistoryDepthTex.SampleLevel(LinearClampSamp, prevUv, 0);
		if (histDist >= 0.0f) {
			float4 histCol = HistoryColorTex.SampleLevel(LinearClampSamp, prevUv, 0);
			float padScale = (VC_TraceStride == 4u) ? 0.15f : 0.10f;
			float4 pad = max((nMax - nMin) * padScale, float4(0.015f, 0.015f, 0.015f, 0.03f));
			float4 clampedHist = clamp(histCol, nMin - pad, nMax + pad);
			if (isTraced) {
				outCol = lerp(currSample, clampedHist, saturate(VC_TemporalBlend));
				outDist = lerp(currDist, histDist, saturate(VC_TemporalBlend));
			} else {
				outCol = clampedHist;
				outDist = histDist > 0.0f ? histDist : fillDist;
			}
		}
	}

	OutColorTex[px] = max(outCol, 0.0f);
	OutDepthTex[px] = max(outDist, 0.0f);
}

#elif PASS_ID == 3
// Amortized 64x64x6 temporal cloud cubemap feeding SkyReflectionCube, DynamicCubemaps, and IBL.
RWTexture2DArray<float4> OutCubeArray : register(u0);

float3 CubeFaceDir(uint face, float2 uv01)
{
	float2 c = uv01 * 2.0f - 1.0f;
	float3 dir = float3(0.0f, 0.0f, 1.0f);
	if (face == 0u)      dir = float3( 1.0f, -c.y, -c.x);
	else if (face == 1u) dir = float3(-1.0f, -c.y,  c.x);
	else if (face == 2u) dir = float3( c.x,   1.0f,  c.y);
	else if (face == 3u) dir = float3( c.x,  -1.0f, -c.y);
	else if (face == 4u) dir = float3( c.x,  -c.y,  1.0f);
	else                 dir = float3(-c.x,  -c.y, -1.0f);
	return normalize(dir);
}

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	uint face = tid.z;
	if (face >= 6u)
		return;

	bool fullFill = (VC_CubePhase >= 16u);
	uint2 px;
	if (fullFill) {
		if (tid.x >= 64u || tid.y >= 64u)
			return;
		px = tid.xy;
	} else {
		if (tid.x >= 16u || tid.y >= 16u)
			return;
		uint2 off = uint2(VC_CubePhase & 3u, VC_CubePhase >> 2u);
		px = tid.xy * 4u + off;
	}

	float2 uv = (float2(px) + 0.5f) / 64.0f;
	float3 dir = CubeFaceDir(face, uv);
	float jitter = VolCloudMath::CloudJitter(px, VC_FrameCount + face * 13u);

	float4 col;
	float distKm;
	TraceCloudRay(dir, jitter, 24u, false, col, distKm);

	if (fullFill) {
		OutCubeArray[uint3(px, face)] = col;
	} else {
		float4 prev = OutCubeArray[uint3(px, face)];
		OutCubeArray[uint3(px, face)] = lerp(prev, col, 0.30f);
	}
}
#endif
