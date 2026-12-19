// SPDX-License-Identifier: GPL-3.0-or-later
// RDR2 SIGGRAPH 2019-inspired volumetric cloud helpers (Fabian Bauer / Schneider / Wrenninge / Bruneton).
// Distances in kilometers, extinction coefficients in km^-1.
#ifndef FO4_VOLUMETRIC_CLOUDS_COMMON_HLSLI
#define FO4_VOLUMETRIC_CLOUDS_COMMON_HLSLI

#include "FO4/PhysicalSky/PhysicalSkyCommon.hlsli"

cbuffer VolCloudCB : register(b1)
{
	float VC_Coverage;
	float VC_CloudType;
	float VC_MidCoverage;
	float VC_CirrusCoverage;

	float VC_DensityScale;
	float VC_DetailErosion;
	float VC_CloudBrightness;
	float VC_SilverLining;

	float VC_PowderStrength;
	float VC_AmbientStrength;
	float VC_ShadowStrength;
	float VC_TemporalBlend;

	float VC_LowBaseKm;
	float VC_LowThicknessKm;
	float VC_WindOffsetKmX;
	float VC_WindOffsetKmY;

	float VC_WindDeltaKmX;
	float VC_WindDeltaKmY;
	float VC_ShadowCenterKmX;
	float VC_ShadowCenterKmY;

	uint VC_FullW;
	uint VC_FullH;
	uint VC_TraceW;
	uint VC_TraceH;

	uint VC_PhaseX;
	uint VC_PhaseY;
	uint VC_ResetHistory;
	uint VC_PhysSkyActive;

	float VC_PrevCamDeltaX;
	float VC_PrevCamDeltaY;
	float VC_PrevCamDeltaZ;
	float VC_ShadowHalfExtentKm;

	uint VC_FrameCount;
	uint VC_CubePhase;
	uint VC_TraceStride;
	uint VC_LowSteps;

	float VC_WindDirX;
	float VC_WindDirY;
	float VC_LightningFlash;
	float VC_WeatherTintStrength;

	float VC_WeatherTintR;
	float VC_WeatherTintG;
	float VC_WeatherTintB;
	float VC_WeatherDarken;
};

namespace VolCloudMath
{
	static const float kPi = 3.14159265359f;
	static const float kRcpPi = 0.31830988618f;
	static const float kGameUnitToKm = 1.0f / 70000.0f;
	static const float kKmToGameUnit = 70000.0f;
	static const float kPlanetRadiusKm = 6360.0f;
	static const float kCirrusAltKm = 8.5f;
	static const float kCloudMapTileKm = 48.0f;
	static const float kBaseNoiseTileKm = 3.6f;
	static const float kDetailNoiseTileKm = 0.55f;
	static const float kMidTileKm = 26.0f;
	static const float kCirrusTileKm = 56.0f;
	static const float kMaxCloudDistKm = 120.0f;

	float Remap(float v, float inMin, float inMax, float outMin, float outMax)
	{
		return outMin + (v - inMin) * (outMax - outMin) / max(inMax - inMin, 1e-5f);
	}

	float RemapClamped(float v, float inMin, float inMax, float outMin, float outMax)
	{
		return clamp(Remap(v, inMin, inMax, outMin, outMax), min(outMin, outMax), max(outMin, outMax));
	}

	// 8x8 ordered Bayer threshold + golden-ratio temporal offset (avoids IGN diagonal streaks).
	float CloudJitter(uint2 px, uint frame)
	{
		static const uint kBayer8[64] = {
			 0, 32,  8, 40,  2, 34, 10, 42,
			48, 16, 56, 24, 50, 18, 58, 26,
			12, 44,  4, 36, 14, 46,  6, 38,
			60, 28, 52, 20, 62, 30, 54, 22,
			 3, 35, 11, 43,  1, 33,  9, 41,
			51, 19, 59, 27, 49, 17, 57, 25,
			15, 47,  7, 39, 13, 45,  5, 37,
			63, 31, 55, 23, 61, 29, 53, 21
		};
		uint idx = ((px.y & 7u) << 3u) | (px.x & 7u);
		float b = (float(kBayer8[idx]) + 0.5f) * (1.0f / 64.0f);
		return frac(b + float(frame & 63u) * 0.61803398875f);
	}

	// Returns (tNear, tFar) for a ray inside a spherical shell centered at origin, or (-1, -1) if missed.
	float2 IntersectShellFromGround(float3 posPlanet, float3 dir, float rInner, float rOuter)
	{
		float2 hIn = PhysSkyMath::RaySphereIntersect(posPlanet, dir, rInner);
		float2 hOut = PhysSkyMath::RaySphereIntersect(posPlanet, dir, rOuter);
		if (hOut.y <= 0.0f)
			return float2(-1.0f, -1.0f);
		float rCam = length(posPlanet);
		float t0 = (hIn.y > 0.0f && rCam < rInner) ? hIn.y : max(hOut.x, 0.0f);
		float t1 = hOut.y;
		if (dir.z < -0.02f && rCam >= rInner)
			return float2(-1.0f, -1.0f);
		if (t1 <= t0)
			return float2(-1.0f, -1.0f);
		return float2(t0, t1);
	}

	// Continuous meteorological height-density profiles:
	//   cloudType 0.00 = flat stratus (0.08..0.34)
	//   cloudType 0.45 = stratocumulus (0.10..0.68)
	//   cloudType 1.00 = towering cumulus / cumulonimbus anvil (0.08..0.98 + anvil shelf 0.76..1.0)
	float GetHeightDensityProfile(float h, float cloudType)
	{
		float stratus = smoothstep(0.02f, 0.08f, h) * (1.0f - smoothstep(0.22f, 0.34f, h));
		float stratocumulus = smoothstep(0.03f, 0.10f, h) * (1.0f - smoothstep(0.38f, 0.68f, h));
		float cumulusBody = smoothstep(0.03f, 0.08f, h) * (1.0f - smoothstep(0.68f, 0.98f, h));
		float anvilShelf = smoothstep(0.76f, 0.86f, h) * (1.0f - smoothstep(0.92f, 1.0f, h)) * 0.72f;
		float cumulonimbus = saturate(max(cumulusBody, anvilShelf));

		float wStratus = saturate(1.0f - cloudType / 0.45f);
		float wCumulus = saturate((cloudType - 0.45f) / 0.55f);
		float wStratocu = saturate(1.0f - wStratus - wCumulus);
		return saturate(stratus * wStratus + stratocumulus * wStratocu + cumulonimbus * wCumulus);
	}

	float HenyeyGreenstein(float cosTheta, float g)
	{
		float g2 = g * g;
		float denom = pow(max(1.0f + g2 - 2.0f * g * cosTheta, 1e-4f), 1.5f);
		return (1.0f - g2) / max(4.0f * kPi * denom, 1e-5f);
	}

	// Two-stage RDR2/Schneider volumetric cloud density in km^-1.
	float SampleLowDensity(
		float3 posKm,
		Texture3D<float4> baseNoise,
		Texture3D<float4> detailNoise,
		Texture2D<float4> cloudMap,
		SamplerState wrapSamp,
		bool includeDetail)
	{
		float alt = posKm.z - VC_LowBaseKm;
		float h = alt / max(VC_LowThicknessKm, 0.1f);
		if (h <= 0.0f || h >= 1.0f)
			return 0.0f;

		float2 wind = float2(VC_WindOffsetKmX, VC_WindOffsetKmY);
		float2 shear = float2(VC_WindDirX, VC_WindDirY) * (h * 0.55f);
		float2 mapUv = (posKm.xy - wind) / kCloudMapTileKm;
		float4 wm = cloudMap.SampleLevel(wrapSamp, mapUv, 0);
		float cov = wm.r;
		if (cov <= 0.01f)
			return 0.0f;

		float cType = wm.g;
		float wetness = wm.b;
		float heightGrad = GetHeightDensityProfile(h, cType);
		if (heightGrad <= 1e-4f)
			return 0.0f;

		// Stage 1: Isotropic 3D macro Perlin-Worley + Worley billow shape.
		float3 baseCoord = float3((posKm.xy - wind - shear) / kBaseNoiseTileKm, alt / kBaseNoiseTileKm);
		float4 bn = baseNoise.SampleLevel(wrapSamp, baseCoord, 0);
		float lowFreqFbm = bn.g * 0.625f + bn.b * 0.25f + bn.a * 0.125f;
		float baseCloud = RemapClamped(bn.r, -(1.0f - lowFreqFbm) * 0.35f, 1.0f, 0.0f, 1.0f) * heightGrad;

		float baseWithCov = RemapClamped(baseCloud, 1.0f - cov, 1.0f, 0.0f, 1.0f) * cov;
		if (baseWithCov <= 1e-4f)
			return 0.0f;

		float finalCloud = baseWithCov;
		if (includeDetail && VC_DetailErosion > 1e-3f) {
			// Stage 2: 64^3 curl-displaced Worley erosion with Schneider/Bauer height inversion
			// (wispy base bottoms, plump billowing cauliflower tops).
			float3 detailCoord = float3((posKm.xy - wind * 1.15f - shear * 1.25f) / kDetailNoiseTileKm, alt / kDetailNoiseTileKm);
			float4 dn = detailNoise.SampleLevel(wrapSamp, detailCoord, 0);
			float2 curlOff = (dn.ba * 2.0f - 1.0f) * 0.14f;
			float2 dnW = detailNoise.SampleLevel(wrapSamp, detailCoord + float3(curlOff, curlOff.x * 0.35f), 0).rg;
			float highFreqFbm = dnW.r * 0.65f + dnW.g * 0.35f;
			float highFreqMod = lerp(highFreqFbm, 1.0f - highFreqFbm, saturate(h * 4.0f));
			finalCloud = RemapClamped(baseWithCov, highFreqMod * VC_DetailErosion * 0.54f, 1.0f, 0.0f, 1.0f);
		}

		// Smooth base density ramp weighted by weather wetness/density.
		float altDensityRamp = saturate(h * 2.5f);
		return max(finalCloud * altDensityRamp * lerp(0.75f, 1.35f, wetness) * VC_DensityScale * 8.0f, 0.0f);
	}

	float SampleMidDensity(
		float3 posKm,
		Texture3D<float4> baseNoise,
		Texture2D<float4> upperMap,
		SamplerState wrapSamp)
	{
		float midBase = VC_LowBaseKm + VC_LowThicknessKm + 0.7f;
		float midThick = 1.1f;
		float h = (posKm.z - midBase) / midThick;
		if (h <= 0.0f || h >= 1.0f || VC_MidCoverage <= 0.01f)
			return 0.0f;
		float profile = smoothstep(0.0f, 0.25f, h) * (1.0f - smoothstep(0.65f, 1.0f, h));
		float2 wind = float2(VC_WindOffsetKmX, VC_WindOffsetKmY) * 1.25f;
		float macro = upperMap.SampleLevel(wrapSamp, (posKm.xy - wind) / kMidTileKm, 0).r;
		float cell = baseNoise.SampleLevel(wrapSamp, float3((posKm.xy - wind) / 5.2f, h * 0.4f + 0.3f), 0).g;
		float d = RemapClamped(macro * cell, 1.0f - VC_MidCoverage * 0.90f, 1.0f, 0.0f, 1.0f) * profile;
		return max(d * VC_DensityScale * 0.55f, 0.0f);
	}

	float SampleCirrusDensity(float2 xyKm, Texture2D<float4> upperMap, SamplerState wrapSamp)
	{
		if (VC_CirrusCoverage <= 0.01f)
			return 0.0f;
		float2 wind = float2(VC_WindOffsetKmX, VC_WindOffsetKmY) * 1.75f;
		float2 uv = (xyKm - wind) / kCirrusTileKm;
		float4 up = upperMap.SampleLevel(wrapSamp, uv, 0);
		float2 warp = (up.gb - 0.5f) * 0.03f;
		float streaks = upperMap.SampleLevel(wrapSamp, uv * float2(1.4f, 0.85f) + warp, 0).a;
		float c = RemapClamped(streaks * (0.50f + 0.50f * up.r), 1.0f - VC_CirrusCoverage * 0.82f, 1.0f, 0.0f, 1.0f);
		return max(c * 0.40f, 0.0f);
	}

	// Bright-albedo RDR2 / Wrenninge 3-octave multiple scattering + gentle Beer-Powder + thin-edge silver lining.
	float DirectMultiScatter(float tau, float cosTheta, float silverLining, float powderStrength)
	{
		float ms = 0.0f;
		float a = 1.0f, b = 1.0f, c = 1.0f;
		float pDual0 = HenyeyGreenstein(cosTheta, -0.25f) * 0.30f + HenyeyGreenstein(cosTheta, 0.75f) * 0.70f;
		[unroll] for (int o = 0; o < 3; ++o)
		{
			float beer = exp(-tau * a);
			float phase = (o == 0)
				? pDual0
				: lerp(kRcpPi * 0.25f, HenyeyGreenstein(cosTheta, 0.35f * c), 0.55f);
			ms += b * beer * phase * 2.2f;
			a *= 0.30f;
			b *= 0.55f;
			c *= 0.50f;
		}
		float powder = lerp(1.0f, lerp(0.55f, 1.0f, 1.0f - exp(-2.0f * tau)), powderStrength * (1.0f - 0.55f * saturate(cosTheta)));
		float silver = HenyeyGreenstein(cosTheta, 0.86f) * exp(-1.1f * tau) * max(silverLining, 0.0f) * 0.45f;
		return min(ms * powder + silver, 4.0f);
	}

	// Evaluate sunlight & moonlight at actual CLOUD ALTITUDE (not ground level!) + clean ambient sky fill.
	void GetCloudLightEnvironment(
		float cloudAltKm,
		Texture2D<float4> trLut,
		Texture2D<float4> skyViewLut,
		SamplerState clampSamp,
		out float3 sunLight,
		out float3 moonLight,
		out float3 skyZenith,
		out float3 skyHorizon,
		out float3 groundBounce)
	{
		const SharedData::PhysSkyData d = SharedData::physSkyData;
		if (VC_PhysSkyActive != 0u) {
			float3 cloudPosPlanet = float3(0.0f, 0.0f, d.rPlanet + cloudAltKm);
			float3 trSun = PhysSkyMath::SampleTransmittanceToLight(trLut, clampSamp, cloudPosPlanet, d.sunDir, d.diskAngularRadius.x, d);
			sunLight = d.sunlightColor * trSun;
			moonLight = any(d.masserColor > 1e-5f)
				? d.masserColor * PhysSkyMath::SampleTransmittanceToLight(trLut, clampSamp, cloudPosPlanet, d.masserDir, d.diskAngularRadius.y, d)
				: float3(0.0f, 0.0f, 0.0f);

			float2 zUv = PhysSkyMath::SkyViewDirToUv(float3(0.0f, 0.0f, 1.0f), d.rPlanet, d.zCameraPlanet);
			float2 sunXY = length(d.sunDir.xy) > 1e-4f ? normalize(d.sunDir.xy) : float2(1.0f, 0.0f);
			float2 perpXY = float2(-sunXY.y, sunXY.x);
			float2 hUvA = PhysSkyMath::SkyViewDirToUv(normalize(float3(perpXY.x, perpXY.y, 0.14f)), d.rPlanet, d.zCameraPlanet);
			float2 hUvB = PhysSkyMath::SkyViewDirToUv(normalize(float3(-perpXY.x, -perpXY.y, 0.14f)), d.rPlanet, d.zCameraPlanet);
			float2 hUvC = PhysSkyMath::SkyViewDirToUv(normalize(float3(-sunXY.x, -sunXY.y, 0.16f)), d.rPlanet, d.zCameraPlanet);
			skyZenith = PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, zUv.x, zUv.y);
			skyHorizon = (
				PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, hUvA.x, hUvA.y) +
				PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, hUvB.x, hUvB.y) +
				PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, hUvC.x, hUvC.y)) * (1.0f / 3.0f);
			groundBounce = d.groundAlbedo * 0.22f * (sunLight * max(d.sunDir.z, 0.0f) + skyZenith * 0.85f);
		} else {
			sunLight = max(SharedData::DirLightColor.rgb, 0.0f) * 3.0f;
			moonLight = float3(0.0f, 0.0f, 0.0f);
			skyZenith = max(SharedData::AmbientSHR.rgb * 0.5f, float3(0.14f, 0.18f, 0.28f));
			skyHorizon = skyZenith * 1.15f;
			groundBounce = skyZenith * 0.22f;
		}
	}

	// Exact Bruneton (2017) transmittance ratio between camera and cloud point.
	float3 ComputeCameraToCloudTransmittance(
		float3 posPlanet,
		float3 rayDir,
		float distKm,
		Texture2D<float4> trLut,
		SamplerState clampSamp,
		SharedData::PhysSkyData d)
	{
		float3 cloudPos = posPlanet + rayDir * distKm;
		float r0 = clamp(length(posPlanet), d.rPlanet, d.rAtmosphere);
		float r1 = clamp(length(cloudPos), d.rPlanet, d.rAtmosphere);
		float mu0 = dot(posPlanet, rayDir) / max(r0, 1e-4f);
		float mu1 = dot(cloudPos, rayDir) / max(r1, 1e-4f);
		float3 tr0 = trLut.SampleLevel(clampSamp, PhysSkyMath::TrLutUv(r0, max(mu0, 0.0f), d.rPlanet, d.rAtmosphere), 0).rgb;
		float3 tr1 = trLut.SampleLevel(clampSamp, PhysSkyMath::TrLutUv(r1, max(mu1, 0.0f), d.rPlanet, d.rAtmosphere), 0).rgb;
		return saturate(tr0 / max(tr1, float3(1e-4f, 1e-4f, 1e-4f)));
	}
}

#endif  // FO4_VOLUMETRIC_CLOUDS_COMMON_HLSLI
