// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef FO4_PHYSICAL_SKY_CONSUMER_HLSLI
#define FO4_PHYSICAL_SKY_CONSUMER_HLSLI

#ifdef PHYSICAL_SKY
#	include "FO4/LinearSampler.hlsli"
#	include "FO4/PhysicalSky/PhysicalSkyCommon.hlsli"

Texture2D<float4> PhysSkyTransmittanceLUT : register(t78);
Texture2D<float4> PhysSkySkyViewLUT : register(t79);
Texture3D<float4> PhysSkyAerialPerspectiveLUT : register(t80);
Texture2D<float4> PhysSkyHorizonRingLUT : register(t81);

namespace FO4PhysicalSky
{
	bool IsActive()
	{
		return SharedData::physSkyData.enabled != 0u && !SharedData::InInterior && !SharedData::HideSky;
	}

	float3 EvaluateSkyDome(float3 rayDirWS, float3 vanillaSky)
	{
		const SharedData::PhysSkyData d = SharedData::physSkyData;
		float3 dir = normalize(rayDirWS);
		float2 svUv = PhysSkyMath::SkyViewDirToUv(dir, d.rPlanet, d.zCameraPlanet);
		float3 sky = PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLUT, LinearSampler, svUv.x, svUv.y);

		// Subtle smoothed horizon-ring grounding near the astronomical horizon.
		float horizonHaze = d.dirLightDisc.w;
		if (horizonHaze > 1e-4f) {
			float3 ring = PhysSkyMath::SampleHorizonRingWrap(PhysSkyHorizonRingLUT, LinearSampler, svUv.x);
			float blend = horizonHaze * 0.35f * exp(-abs(dir.z) * 18.0f);
			sky = lerp(sky, ring, saturate(blend));
		}

		// Physical limb-darkened solar disc (capped to prevent box-bloom blowouts).
		float sunDiskIntensity = d.dirLightDisc.y;
		float sunCosAngle = dot(dir, d.sunDir);
		if (sunDiskIntensity > 0.0f && d.sunDiskCos > 0.0f && sunCosAngle > d.sunDiskCos - 0.002f) {
			float aa = max(fwidth(sunCosAngle), 1e-5f);
			float mask = smoothstep(d.sunDiskCos - aa, d.sunDiskCos + aa, sunCosAngle);
			if (mask > 0.0f) {
				float ang = acos(clamp(sunCosAngle, -1.0f, 1.0f));
				float normR = saturate(ang / max(d.diskAngularRadius.x, 1e-5f));
				float3 limb = PhysSkyMath::SolarLimbDarkening(normR);
				float3 posPlanet = float3(0.0f, 0.0f, max(d.zCameraPlanet, d.rPlanet + 0.001f));
				float3 trSun = PhysSkyMath::SampleTransmittanceToLight(
					PhysSkyTransmittanceLUT, LinearSampler, posPlanet, d.sunDir, d.diskAngularRadius.x, d);
				float3 discRad = min(d.sunlightColor * trSun * limb * sunDiskIntensity, 60.0f);
				sky += discRad * mask;
			}
		}

		// Soft lunar aureole for night clarity (leaves vanilla moon texture intact).
		if (any(d.masserColor > 1e-5f)) {
			float moonCos = max(dot(dir, d.masserDir), 0.0f);
			float glow = pow(moonCos, 384.0f) * 2.5f + pow(moonCos, 48.0f) * 0.12f;
			sky += d.masserColor * glow;
		}

		float3 blended = lerp(max(sky, 0.0f), max(vanillaSky, 0.0f), saturate(d.vanillaMix));
		return clamp(blended, 0.0f, 60000.0f);
	}

	float4 SampleAerialPerspective(float2 screenUV, float distKm)
	{
		float w = PhysSkyMath::ApDistKmToUvW(distKm);
		float4 ap = PhysSkyAerialPerspectiveLUT.SampleLevel(LinearSampler, float3(saturate(screenUV), w), 0);
		float nearFade = saturate(distKm / 0.025f);
		return float4(max(ap.rgb, 0.0f) * nearFade, lerp(1.0f, saturate(ap.a), nearFade));
	}

	float AttenuateVanillaFog(float vanillaFogAmount, float3 viewPos)
	{
		float distKm = length(viewPos) * PhysSkyMath::kGameUnitToKm;
		float reduce = SharedData::physSkyData.trMix * smoothstep(0.05f, 0.60f, distKm);
		return vanillaFogAmount * saturate(1.0f - reduce);
	}

	void EvaluateAerialPerspective(float3 viewPos, out float3 outInscatter, out float outTr)
	{
		const SharedData::PhysSkyData d = SharedData::physSkyData;
		float distUnits = length(viewPos);
		float distKm = distUnits * PhysSkyMath::kGameUnitToKm;
		if (distKm <= 0.002f) {
			outInscatter = 0.0f;
			outTr = 1.0f;
			return;
		}
		float2 uv = FrameBuffer::ViewToUV(viewPos, true);
		float4 ap = SampleAerialPerspective(uv, distKm);
		outTr = lerp(1.0f, ap.a, saturate(d.apTrMix));
		outInscatter = ap.rgb * max(d.apLumMix, 0.0f);
	}

	float3 ApplyAerialPerspectivePostFog(float3 color, float3 viewPos)
	{
		float3 apIn;
		float apTr;
		EvaluateAerialPerspective(viewPos, apIn, apTr);
		return max(color * apTr + apIn, 0.0f);
	}
}
#endif

#endif  // FO4_PHYSICAL_SKY_CONSUMER_HLSLI
