// SPDX-License-Identifier: GPL-3.0-only
#ifndef FO4_WORLD_SHADOW_CONSUMER
#define FO4_WORLD_SHADOW_CONSUMER

#if defined(TERRAIN_SHADOWS) || defined(CLOUD_SHADOWS) || defined(VOLUMETRIC_CLOUDS)
#	define FO4_WORLD_SHADOW

#	include "FO4/FO4ShaderData.hlsli"
#	if defined(TERRAIN_SHADOWS) || defined(CLOUD_SHADOWS)
#		include "FO4/ShadowSamplingConsumer.hlsli"
#	endif
#	ifdef VOLUMETRIC_CLOUDS
#		include "FO4/VolumetricClouds/VolumetricCloudsConsumer.hlsli"
#	endif

namespace WorldShadow
{
	// Upstream's GetWorldShadow: terrain and cloud shadows of the sun.
	float GetMultFromWorldPosition(float3 worldPosition)
	{
		// FO4: a disabled feature writes no settings, so the lookup skips its cost.
		bool active = false;
#	ifdef TERRAIN_SHADOWS
		active = SharedData::terraOccSettings.EnableTerrainShadow != 0;
#	endif
#	ifdef CLOUD_SHADOWS
		active = active || SharedData::cloudShadowsSettings.Opacity > 0.0;
#	endif
#	ifdef VOLUMETRIC_CLOUDS
		active = active || FO4VolumetricClouds::IsActive();
#	endif
		[branch] if (!active) return 1.0;
		// FO4: b4 supplies the absolute origin for upstream heightfield sampling.
#	if defined(TERRAIN_SHADOWS) || defined(CLOUD_SHADOWS)
		float shadow = ShadowSampling::GetWorldShadow(worldPosition, FrameBuffer::CameraPosAdjust.xyz);
#	else
		float shadow = 1.0;
#	endif
#	ifdef VOLUMETRIC_CLOUDS
		[branch] if (FO4VolumetricClouds::IsActive())
			shadow *= FO4VolumetricClouds::SampleCloudShadow(worldPosition);
#	endif
		return shadow;
	}

	float GetMultFromViewPosition(float3 viewPosition)
	{
		return GetMultFromWorldPosition(FrameBuffer::ViewToWorld(viewPosition));
	}
}
#endif
#endif
