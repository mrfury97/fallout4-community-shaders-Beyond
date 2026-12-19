// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "Settings/SettingsSchema.h"

#include <array>
#include <string_view>
#include <tuple>

namespace cs::features::volumetric_fog
{
	struct Settings
	{
		// Weather-only; the framework enabled state gates the feature.
		bool EnableVolumetricFog = true;
		int Quality = 2;  // 0=Low (96x54x48), 1=Medium (128x72x64), 2=High (160x90x64)
		bool MatchGameWeather = true;
		bool EnableInInteriors = true;
		float FogDensity = 1.0f;
		float GroundMistDensity = 0.65f;
		float HeightFalloff = 0.08f;
		float BaseHeightOffsetM = 0.0f;
		float MaxDistanceM = 180.0f;
		float Anisotropy = 0.62f;
		float MultiScatterStrength = 0.35f;
		float SunlightStrength = 1.15f;
		float LocalLightStrength = 1.0f;
		float AmbientStrength = 0.85f;
		float NoiseStrength = 0.45f;
		float NoiseScaleM = 28.0f;
		float TemporalBlend = 0.88f;
		float InteriorDensity = 0.35f;
		float InteriorLocalLightBoost = 1.35f;
		float VanillaFogReduction = 0.70f;
		float FarHeightFogDensity = 0.35f;
		bool DisableInLoadingScreen = true;
	};

	inline constexpr std::array<std::string_view, 12> kWeatherVariables{
		"EnableVolumetricFog",
		"FogDensity",
		"GroundMistDensity",
		"HeightFalloff",
		"MaxDistanceM",
		"Anisotropy",
		"MultiScatterStrength",
		"SunlightStrength",
		"LocalLightStrength",
		"AmbientStrength",
		"NoiseStrength",
		"FarHeightFogDensity"
	};

	inline constexpr settings::Schema kSchema{
		std::tuple{
			settings::Field{ "Quality", "Froxel Quality (0=Low,1=Med,2=High)", &Settings::Quality, settings::Range{ 0, 2 } }.Help("0 = 96x54x48, 1 = 128x72x64, 2 = 160x90x64 froxel grid resolution."),
			settings::Field{ "MatchGameWeather", "Match Game Weather", &Settings::MatchGameWeather }.Help("Automatically adapts fog density, height falloff, and tint from active RE::Sky/TESWeather."),
			settings::Field{ "EnableInInteriors", "Enable in Interiors", &Settings::EnableInInteriors }.Help("Enables subtle room-scale volumetric haze and local shadowed light cones indoors."),
			settings::Field{ "FogDensity", "Base Fog Density", &Settings::FogDensity, settings::Range{ 0.0f, 5.0f } }.Help("Global exterior atmospheric fog extinction scale."),
			settings::Field{ "GroundMistDensity", "Ground / Valley Mist", &Settings::GroundMistDensity, settings::Range{ 0.0f, 4.0f } }.Help("Height-concentrated exponential mist hugging low terrain and valleys."),
			settings::Field{ "HeightFalloff", "Height Falloff (1/m)", &Settings::HeightFalloff, settings::Range{ 0.005f, 0.5f } }.Help("Exponential vertical density decay rate in inverse meters."),
			settings::Field{ "BaseHeightOffsetM", "Mist Base Height Offset (m)", &Settings::BaseHeightOffsetM, settings::Range{ -50.0f, 100.0f } }.Help("Vertical offset of the ground-mist reference plane relative to camera elevation."),
			settings::Field{ "MaxDistanceM", "Froxel Max Distance (m)", &Settings::MaxDistanceM, settings::Range{ 40.0f, 320.0f } }.Help("Distance covered by the 3D volumetric froxel grid before seamless analytical far fog takes over."),
			settings::Field{ "Anisotropy", "Phase Anisotropy (g)", &Settings::Anisotropy, settings::Range{ 0.0f, 0.92f } }.Help("Forward-scattering Mie anisotropy controlling sun shafts and local light halos."),
			settings::Field{ "MultiScatterStrength", "Multi-Scattering Fill", &Settings::MultiScatterStrength, settings::Range{ 0.0f, 1.0f } }.Help("Approximates higher-order multiple scattering so dense fog stays luminous instead of flat grey."),
			settings::Field{ "SunlightStrength", "Sunlight Shaft Strength", &Settings::SunlightStrength, settings::Range{ 0.0f, 4.0f } }.Help("Directional sun/moon in-scattering multiplier through sun cascades and cloud shadows."),
			settings::Field{ "LocalLightStrength", "Local Light Scattering", &Settings::LocalLightStrength, settings::Range{ 0.0f, 4.0f } }.Help("Point and spot light scattering intensity from LightLimitFix clustered lights."),
			settings::Field{ "AmbientStrength", "Sky Ambient Fill", &Settings::AmbientStrength, settings::Range{ 0.0f, 3.0f } }.Help("PhysicalSky/SH ambient illumination inside shadowed participating media."),
			settings::Field{ "NoiseStrength", "3D Noise Modulation", &Settings::NoiseStrength, settings::Range{ 0.0f, 1.0f } }.Help("Strength of GPU-baked 64^3 curl-warped Perlin-Worley density variation."),
			settings::Field{ "NoiseScaleM", "3D Noise Scale (m)", &Settings::NoiseScaleM, settings::Range{ 5.0f, 120.0f } }.Help("World-space tile size of animated volumetric fog wisps."),
			settings::Field{ "TemporalBlend", "Temporal Accumulation", &Settings::TemporalBlend, settings::Range{ 0.0f, 0.95f } }.Help("History weight for unjittered temporal froxel reprojection."),
			settings::Field{ "InteriorDensity", "Interior Haze Density", &Settings::InteriorDensity, settings::Range{ 0.0f, 3.0f } }.Help("Subtle room-scale atmospheric haze inside interior cells."),
			settings::Field{ "InteriorLocalLightBoost", "Interior Light Cone Boost", &Settings::InteriorLocalLightBoost, settings::Range{ 0.0f, 4.0f } }.Help("Extra local-light scattering multiplier inside interiors."),
			settings::Field{ "VanillaFogReduction", "Vanilla Fog Reduction", &Settings::VanillaFogReduction, settings::Range{ 0.0f, 1.0f } }.Help("Attenuates flat vanilla Bethesda distance fog to prevent double-fogging."),
			settings::Field{ "FarHeightFogDensity", "Analytical Far Height Fog", &Settings::FarHeightFogDensity, settings::Range{ 0.0f, 3.0f } }.Help("Seamless 2-layer exponential height fog continuing past Froxel Max Distance."),
			settings::Field{ "DisableInLoadingScreen", "Disable in loading screens", &Settings::DisableInLoadingScreen }.Help("Skips volumetric fog dispatches during loading screens and main menu.") }
	};

	inline constexpr settings::Schema kWeatherSchema{
		std::tuple_cat(
			kSchema.fields,
			std::tuple{ settings::Field{ "EnableVolumetricFog", "Enable Volumetric Fog", &Settings::EnableVolumetricFog } })
	};
}
