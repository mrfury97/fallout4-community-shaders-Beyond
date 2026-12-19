// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef FO4_VOLUMETRIC_FOG_CONSUMER_HLSLI
#define FO4_VOLUMETRIC_FOG_CONSUMER_HLSLI

#ifdef VOLUMETRIC_FOG
#	include "FO4/LinearSampler.hlsli"
#	include "FO4/VolumetricFog/VolumetricFogCommon.hlsli"

Texture3D<float4> VolFogIntegratedTex : register(t86);

namespace FO4VolumetricFog
{
	bool IsActive()
	{
		return SharedData::viewAtmosphereSettings.enabled != 0u;
	}

	float AttenuateVanillaFog(float vanillaFogAmount, float3 viewPos)
	{
		float reduce = saturate(SharedData::exponentialHeightFogSettings.originalFogColorAmount);
		float dist = length(viewPos);
		float nearFade = smoothstep(35.0f, 450.0f, dist);
		return vanillaFogAmount * saturate(1.0f - reduce * nearFade);
	}

	float2 ViewToUnjitteredUV(float3 viewPos)
	{
		float4 clip = mul(FrameBuffer::CameraProjUnjittered, float4(viewPos, 1.0f));
		return (clip.xy / max(abs(clip.w), 1e-6f)) * float2(0.5f, -0.5f) + 0.5f;
	}

	float SampleTransmittance(float3 viewPos, float2 screenUV)
	{
		const SharedData::ExponentialHeightFogSettings ehf = SharedData::exponentialHeightFogSettings;
		const SharedData::ViewAtmosphereSettings va = SharedData::viewAtmosphereSettings;
		if (va.enabled == 0u || va.localRange <= va.nearRange)
			return 1.0f;

		float dist = length(viewPos);
		if (dist <= va.nearRange)
			return 1.0f;

		float w = VolFogMath::DistUnitsToSlice(min(dist, va.localRange), va.nearRange, va.localRange, max(va.depthDistribution, 1.0f));
		float totalTr = saturate(VolFogIntegratedTex.SampleLevel(LinearSampler, float3(saturate(screenUV), w), 0).a);

		if (dist > va.localRange && ehf.enabled == 0u && (ehf.fogDensity > 1e-5f || ehf.fogDensity2 > 1e-5f)) {
			float remDist = dist - va.localRange;
			float3 dirWS = FrameBuffer::ViewToWorld(viewPos / max(dist, 1e-4f), false);
			float camZ = FrameBuffer::ViewToWorld(float3(0.0f, 0.0f, 0.0f), true).z + FrameBuffer::CameraPosAdjust.z;
			float startZ = camZ + dirWS.z * va.localRange;
			float od1 = VolFogMath::OpticalDepthHeightLayer(startZ, dirWS.z, ehf.fogHeight, ehf.fogHeightFalloff, ehf.fogDensity * 0.000060f, remDist);
			float od2 = VolFogMath::OpticalDepthHeightLayer(startZ, dirWS.z, ehf.fogHeight2, ehf.fogHeightFalloff2, ehf.fogDensity2 * 0.000030f, remDist);
			totalTr *= saturate(exp(-(od1 + od2)));
		}
		return totalTr;
	}

	// Seamless hybrid fog: trilinear froxel grid (0..localRange) + 2-layer analytical exponential height fog beyond.
	void EvaluateVolumetricFog(float3 viewPos, float worldZ, float2 screenUV, out float3 outInscatter, out float outTr)
	{
		const SharedData::ExponentialHeightFogSettings ehf = SharedData::exponentialHeightFogSettings;
		const SharedData::ViewAtmosphereSettings va = SharedData::viewAtmosphereSettings;
		if (va.enabled == 0u || va.localRange <= va.nearRange) {
			outInscatter = 0.0f;
			outTr = 1.0f;
			return;
		}

		float dist = length(viewPos);
		if (dist <= va.nearRange) {
			outInscatter = 0.0f;
			outTr = 1.0f;
			return;
		}

		float w = VolFogMath::DistUnitsToSlice(min(dist, va.localRange), va.nearRange, va.localRange, max(va.depthDistribution, 1.0f));
		float4 fog = VolFogIntegratedTex.SampleLevel(LinearSampler, float3(saturate(screenUV), w), 0);
		float3 totalInscatter = max(fog.rgb, 0.0f);
		float totalTr = saturate(fog.a);

		// Analytical 2-layer exponential height fog continuation beyond the froxel grid (zero seam!).
		if (dist > va.localRange && ehf.enabled == 0u && (ehf.fogDensity > 1e-5f || ehf.fogDensity2 > 1e-5f)) {
			float remDist = dist - va.localRange;
			float3 dirWS = FrameBuffer::ViewToWorld(viewPos / max(dist, 1e-4f), false);
			float camZ = FrameBuffer::ViewToWorld(float3(0.0f, 0.0f, 0.0f), true).z + FrameBuffer::CameraPosAdjust.z;
			float startZ = camZ + dirWS.z * va.localRange;

			float od1 = VolFogMath::OpticalDepthHeightLayer(startZ, dirWS.z, ehf.fogHeight, ehf.fogHeightFalloff, ehf.fogDensity * 0.000060f, remDist);
			float od2 = VolFogMath::OpticalDepthHeightLayer(startZ, dirWS.z, ehf.fogHeight2, ehf.fogHeightFalloff2, ehf.fogDensity2 * 0.000030f, remDist);
			float farTr = saturate(exp(-(od1 + od2)));
			float3 farCol = max(ehf.fogInscatteringColor.rgb, 0.0f) * max(ehf.inscatteringTint.w, 0.85f) * 0.90f;

			// Gentle directional sun glare in far height fog.
			float sunCos = max(dot(dirWS, SharedData::SunDirection.xyz), 0.0f);
			farCol += max(SharedData::DirLightColor.rgb, 0.0f) * pow(sunCos, 6.0f) * ehf.directionalInscatteringMultiplier * 0.08f;

			totalInscatter += totalTr * farCol * (1.0f - farTr);
			totalTr *= farTr;
		}

		outInscatter = max(totalInscatter, 0.0f);
		outTr = saturate(totalTr);
	}

	float3 ApplyVolumetricFog(float3 sceneColor, float3 viewPos, float worldZ, float2 screenUV)
	{
		float3 totalInscatter;
		float totalTr;
		EvaluateVolumetricFog(viewPos, worldZ, screenUV, totalInscatter, totalTr);
		return max(sceneColor * totalTr + totalInscatter, 0.0f);
	}
}
#endif

#endif  // FO4_VOLUMETRIC_FOG_CONSUMER_HLSLI
