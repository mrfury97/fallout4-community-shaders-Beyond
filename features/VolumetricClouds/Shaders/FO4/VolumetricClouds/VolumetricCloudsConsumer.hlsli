// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef FO4_VOLUMETRIC_CLOUDS_CONSUMER_HLSLI
#define FO4_VOLUMETRIC_CLOUDS_CONSUMER_HLSLI

#ifdef VOLUMETRIC_CLOUDS
#	include "FO4/LinearSampler.hlsli"

Texture2D<float4> VolCloudColorTex : register(t82);
Texture2D<float> VolCloudDepthTex : register(t83);
TextureCube<float4> VolCloudCubeTex : register(t84);
Texture2D<float4> VolCloudShadowTex : register(t85);

namespace FO4VolumetricClouds
{
	bool IsActive()
	{
		return SharedData::physSkyData.enableVolumetricClouds != 0u && !SharedData::InInterior && !SharedData::HideSky;
	}

	bool ShouldHideVanillaClouds()
	{
		return IsActive() && SharedData::physSkyData.enableVanillaClouds == 0u;
	}

	float3 CompositeSky(float3 skyColor, float3 rayDirWS, float2 screenUV, bool inWorld)
	{
		float4 cloud;
		if (inWorld) {
			cloud = VolCloudColorTex.SampleLevel(LinearSampler, saturate(screenUV), 0);
		} else {
			cloud = VolCloudCubeTex.SampleLevel(LinearSampler, normalize(rayDirWS), 0);
		}
		return max(cloud.rgb + skyColor * saturate(cloud.a), 0.0f);
	}

	float SampleCloudTransmittance(float2 screenUV)
	{
		return saturate(VolCloudColorTex.SampleLevel(LinearSampler, saturate(screenUV), 0).a);
	}

	float SampleCloudShadow(float3 relWorldPos)
	{
		const SharedData::PhysSkyData d = SharedData::physSkyData;
		float strength = d.cloudShadowRemapRange.x;
		float halfExtentKm = max(d.cloudShadowRemapRange.y, 1.0f);
		if (strength <= 1e-4f || d.sunDir.z <= 0.06f)
			return 1.0f;

		float lowSunFade = smoothstep(0.06f, 0.24f, d.sunDir.z);
		float3 worldKm = (relWorldPos + FrameBuffer::CameraPosAdjust.xyz) * (1.0f / 70000.0f);
		float dz = max(d.volCloudLowBottom - worldKm.z, 0.0f);
		float2 hitXyKm = worldKm.xy + d.sunDir.xy * (dz / max(d.sunDir.z, 0.35f));
		float2 uv = (hitXyKm - d.volCloudScatter.xy) / (halfExtentKm * 2.0f) + 0.5f;
		if (any(uv <= 0.0f) || any(uv >= 1.0f))
			return 1.0f;

		float edge = min(min(uv.x, 1.0f - uv.x), min(uv.y, 1.0f - uv.y));
		float fade = smoothstep(0.0f, 0.08f, edge);

		// 4-tap PCF over the 512x512 RDR2 deep cloud shadow map (.b = transmittance).
		const float o = 1.5f / 512.0f;
		float tr = (
			VolCloudShadowTex.SampleLevel(LinearSampler, uv + float2(-o, -o), 0).b +
			VolCloudShadowTex.SampleLevel(LinearSampler, uv + float2( o, -o), 0).b +
			VolCloudShadowTex.SampleLevel(LinearSampler, uv + float2(-o,  o), 0).b +
			VolCloudShadowTex.SampleLevel(LinearSampler, uv + float2( o,  o), 0).b) * 0.25f;
		return lerp(1.0f, saturate(tr), strength * fade * lowSunFade);
	}
}
#endif

#endif  // FO4_VOLUMETRIC_CLOUDS_CONSUMER_HLSLI
