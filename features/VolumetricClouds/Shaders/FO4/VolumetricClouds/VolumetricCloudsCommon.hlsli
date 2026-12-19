// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room hybrid NDF 3-layer volumetric cloud helpers (Nubis / Schneider / Wrenninge / Hillaire).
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
	uint VC_Pad1;
	uint VC_Pad2;
};

namespace VolCloudMath
{
	static const float kPi = 3.14159265359f;
	static const float kRcpPi = 0.31830988618f;
	static const float kGameUnitToKm = 1.0f / 70000.0f;
	static const float kKmToGameUnit = 70000.0f;
	static const float kPlanetRadiusKm = 6360.0f;
	static const float kCirrusAltKm = 8.5f;
	static const float kNdfTileKm = 18.0f;
	static const float kBaseNoiseTileKm = 2.6f;
	static const float kDetailNoiseTileKm = 0.42f;
	static const float kMidTileKm = 16.0f;
	static const float kCirrusTileKm = 24.0f;
	static const float kMaxCloudDistKm = 40.0f;

	float Remap(float v, float inMin, float inMax, float outMin, float outMax)
	{
		return outMin + (v - inMin) * (outMax - outMin) / max(inMax - inMin, 1e-5f);
	}

	float RemapClamped(float v, float inMin, float inMax, float outMin, float outMax)
	{
		return clamp(Remap(v, inMin, inMax, outMin, outMax), min(outMin, outMax), max(outMin, outMax));
	}

	float IGN(float2 px, uint frame)
	{
		float2 p = px + float(frame & 63u) * float2(47.0f, 17.0f) * 0.6180339f;
		return frac(52.9829189f * frac(dot(p, float2(0.06711056f, 0.00583715f))));
	}

	// Returns (tNear, tFar) for a ray inside a spherical shell centered at origin, or (-1, -1) if missed.
	float2 IntersectShellFromGround(float3 posPlanet, float3 dir, float rInner, float rOuter)
	{
		float2 hIn = PhysSkyMath::RaySphereIntersect(posPlanet, dir, rInner);
		float2 hOut = PhysSkyMath::RaySphereIntersect(posPlanet, dir, rOuter);
		if (hOut.y <= 0.0f)
			return float2(-1.0f, -1.0f);
		float t0 = (hIn.y > 0.0f && length(posPlanet) < rInner) ? hIn.y : max(hOut.x, 0.0f);
		float t1 = hOut.y;
		if (dir.z < -0.02f && length(posPlanet) >= rInner)
			return float2(-1.0f, -1.0f);
		if (t1 <= t0)
			return float2(-1.0f, -1.0f);
		return float2(t0, t1);
	}

	// Analytical vertical profile shaping (stratus=0, cumulus=0.5, cumulonimbus/anvil=1.0).
	float EvalVerticalProfile(float h, float cloudType)
	{
		float bot = smoothstep(0.0f, lerp(0.18f, 0.07f, cloudType), h);
		float stratusTop = 1.0f - smoothstep(0.28f, 0.62f, h);
		float cumulusTop = 1.0f - smoothstep(0.45f, 0.96f, h);
		float anvilBase = 1.0f - smoothstep(0.55f, 0.98f, h);
		float anvilShelf = smoothstep(0.70f, 0.84f, h) * (1.0f - smoothstep(0.88f, 0.99f, h)) * 0.65f;
		float anvilTop = saturate(max(anvilBase, anvilShelf));

		float topShape = cloudType < 0.5f
			? lerp(stratusTop, cumulusTop, cloudType * 2.0f)
			: lerp(cumulusTop, anvilTop, (cloudType - 0.5f) * 2.0f);
		return saturate(bot * topShape);
	}

	float HenyeyGreenstein(float cosTheta, float g)
	{
		float g2 = g * g;
		float denom = pow(max(1.0f + g2 - 2.0f * g * cosTheta, 1e-4f), 1.5f);
		return (1.0f - g2) / max(4.0f * kPi * denom, 1e-5f);
	}

	float DualLobePhase(float cosTheta, float silverLining)
	{
		float backBroad = HenyeyGreenstein(cosTheta, -0.22f) * 0.30f;
		float midBroad = HenyeyGreenstein(cosTheta, 0.28f) * 0.45f;
		float forwardPeak = HenyeyGreenstein(cosTheta, 0.80f) * 0.25f * max(silverLining, 0.0f);
		return min(backBroad + midBroad + forwardPeak, 2.2f);
	}

	// Sample 3-layer densities using shared noise/NDF textures.
	float SampleLowDensity(
		float3 posKm,
		Texture3D<float4> baseNoise,
		Texture3D<float4> detailNoise,
		Texture2D<float4> ndfMap,
		SamplerState wrapSamp,
		bool includeDetail)
	{
		float alt = posKm.z - VC_LowBaseKm;
		float hDeck = alt / max(VC_LowThicknessKm, 0.1f);
		if (hDeck <= 0.0f || hDeck >= 1.0f)
			return 0.0f;

		float2 wind = float2(VC_WindOffsetKmX, VC_WindOffsetKmY);
		float2 ndfUv = (posKm.xy - wind) / kNdfTileKm;
		float4 ndf = ndfMap.SampleLevel(wrapSamp, ndfUv, 0);
		float cov = ndf.r;
		if (cov <= 0.01f)
			return 0.0f;

		float cType = ndf.g;
		float hMin = ndf.b;
		float hMax = max(ndf.a, hMin + 0.12f);
		float h = (hDeck - hMin) / (hMax - hMin);
		if (h <= 0.0f || h >= 1.0f)
			return 0.0f;

		float profile = EvalVerticalProfile(h, cType);
		if (profile <= 1e-4f)
			return 0.0f;

		float3 baseCoord = float3((posKm.xy - wind) / kBaseNoiseTileKm, hDeck * 0.90f);
		float4 bn = baseNoise.SampleLevel(wrapSamp, baseCoord, 0);
		float worleyFbm = bn.g * 0.625f + bn.b * 0.25f + bn.a * 0.125f;
		// bn.r is already Perlin-Worley; blend with Worley cells for billowing lobes without double-remapping.
		float baseShape = saturate(lerp(bn.r, worleyFbm, 0.42f)) * profile;

		float shaped = RemapClamped(baseShape, 1.0f - cov * 0.92f, 1.0f, 0.0f, 1.0f);
		if (shaped <= 1e-4f)
			return 0.0f;

		if (includeDetail && VC_DetailErosion > 1e-3f) {
			float3 detailCoord = float3((posKm.xy - wind * 1.18f) / kDetailNoiseTileKm, alt / kDetailNoiseTileKm);
			float3 dn = detailNoise.SampleLevel(wrapSamp, detailCoord, 0).rgb;
			float detailFbm = dn.r * 0.625f + dn.g * 0.25f + dn.b * 0.125f;
			float detailMod = lerp(1.0f - detailFbm, detailFbm, saturate(h * 0.90f));
			shaped = RemapClamped(shaped, detailMod * VC_DetailErosion * lerp(0.95f, 0.72f, h), 1.0f, 0.0f, 1.0f);
		}

		// Airy sculpted cumulus extinction in km^-1 with defined cauliflower silhouettes.
		return max(shaped * VC_DensityScale * 2.9f, 0.0f);
	}

	float SampleMidDensity(
		float3 posKm,
		Texture3D<float4> baseNoise,
		Texture2D<float4> upperMap,
		SamplerState wrapSamp)
	{
		float midBase = VC_LowBaseKm + VC_LowThicknessKm + 0.6f;
		float midThick = 1.0f;
		float h = (posKm.z - midBase) / midThick;
		if (h <= 0.0f || h >= 1.0f || VC_MidCoverage <= 0.01f)
			return 0.0f;
		float profile = smoothstep(0.0f, 0.25f, h) * (1.0f - smoothstep(0.65f, 1.0f, h));
		float2 wind = float2(VC_WindOffsetKmX, VC_WindOffsetKmY) * 1.25f;
		float macro = upperMap.SampleLevel(wrapSamp, (posKm.xy - wind) / kMidTileKm, 0).r;
		float cell = baseNoise.SampleLevel(wrapSamp, float3((posKm.xy - wind) / 4.2f, h * 0.4f + 0.3f), 0).g;
		float d = RemapClamped(macro * cell, 1.0f - VC_MidCoverage * 0.95f, 1.0f, 0.0f, 1.0f) * profile;
		return max(d * VC_DensityScale * 0.65f, 0.0f);
	}

	float SampleCirrusDensity(float2 xyKm, Texture2D<float4> upperMap, SamplerState wrapSamp)
	{
		if (VC_CirrusCoverage <= 0.01f)
			return 0.0f;
		float2 wind = float2(VC_WindOffsetKmX, VC_WindOffsetKmY) * 1.8f;
		float2 uv = (xyKm - wind) / kCirrusTileKm;
		float4 up = upperMap.SampleLevel(wrapSamp, uv, 0);
		float2 warp = (up.gb - 0.5f) * 0.14f;
		float streaks = upperMap.SampleLevel(wrapSamp, uv * float2(1.7f, 0.7f) + warp, 0).a;
		float c = RemapClamped(streaks * (0.45f + 0.55f * up.r), 1.0f - VC_CirrusCoverage * 0.85f, 1.0f, 0.0f, 1.0f);
		return max(c * 0.55f, 0.0f);
	}

	// 3-octave Wrenninge (2013) multi-scattering + Schneider Beer-Powder for bright-albedo cumulus with soft volumetric shadows.
	float MultiScatterEnergy(float tau, float cosTheta, float silverLining, float powderStrength)
	{
		float ms = 0.0f;
		float a = 1.0f, b = 1.0f, c = 1.0f;
		[unroll] for (int o = 0; o < 3; ++o)
		{
			float beer = exp(-tau * a);
			float phase = o == 0 ? DualLobePhase(cosTheta, silverLining) : HenyeyGreenstein(cosTheta, 0.18f * c);
			ms += b * beer * (0.22f + 0.78f * phase * 2.4f);
			a *= 0.34f;
			b *= 0.50f;
			c *= 0.45f;
		}
		float powder = lerp(1.0f, 1.0f - exp(-2.2f * tau), powderStrength * (1.0f - 0.60f * saturate(cosTheta)));
		return min(ms * max(powder, 0.26f), 3.2f);
	}

	void GetSkyLightColors(
		float3 posPlanet,
		float altKm,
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
			float3 trSun = PhysSkyMath::SampleTransmittanceToLight(trLut, clampSamp, posPlanet, d.sunDir, d.diskAngularRadius.x, d);
			sunLight = d.sunlightColor * trSun;
			moonLight = any(d.masserColor > 1e-5f)
				? d.masserColor * PhysSkyMath::SampleTransmittanceToLight(trLut, clampSamp, posPlanet, d.masserDir, d.diskAngularRadius.y, d)
				: float3(0.0f, 0.0f, 0.0f);

			float2 zUv = PhysSkyMath::SkyViewDirToUv(float3(0.0f, 0.0f, 1.0f), d.rPlanet, d.zCameraPlanet);
			// Average perpendicular and anti-solar horizon directions so sunset ambient stays cool/violet instead of neon orange.
			float2 sunXY = length(d.sunDir.xy) > 1e-4f ? normalize(d.sunDir.xy) : float2(1.0f, 0.0f);
			float2 perpXY = float2(-sunXY.y, sunXY.x);
			float2 hUvA = PhysSkyMath::SkyViewDirToUv(normalize(float3(perpXY.x, perpXY.y, 0.12f)), d.rPlanet, d.zCameraPlanet);
			float2 hUvB = PhysSkyMath::SkyViewDirToUv(normalize(float3(-perpXY.x, -perpXY.y, 0.12f)), d.rPlanet, d.zCameraPlanet);
			float2 hUvC = PhysSkyMath::SkyViewDirToUv(normalize(float3(-sunXY.x, -sunXY.y, 0.14f)), d.rPlanet, d.zCameraPlanet);
			skyZenith = PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, zUv.x, zUv.y);
			skyHorizon = (
				PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, hUvA.x, hUvA.y) +
				PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, hUvB.x, hUvB.y) +
				PhysSkyMath::SampleSkyViewWrap(skyViewLut, clampSamp, hUvC.x, hUvC.y)) * (1.0f / 3.0f);
			groundBounce = d.groundAlbedo * 0.24f * (sunLight * max(d.sunDir.z, 0.0f) + skyZenith * 0.8f);
		} else {
			sunLight = max(SharedData::DirLightColor.rgb, 0.0f) * 3.0f;
			moonLight = float3(0.0f, 0.0f, 0.0f);
			skyZenith = max(SharedData::AmbientSHR.rgb * 0.5f, float3(0.12f, 0.16f, 0.25f));
			skyHorizon = skyZenith * 1.15f;
			groundBounce = skyZenith * 0.22f;
		}
		// Ensure twilight cloud tops stay rich while high-altitude clouds brighten gently.
		float altBoost = 1.0f + saturate((altKm - 1.5f) * 0.12f);
		sunLight *= altBoost;
	}
}

#endif  // FO4_VOLUMETRIC_CLOUDS_COMMON_HLSLI
