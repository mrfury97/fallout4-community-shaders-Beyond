// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "Settings/SettingsSchema.h"

#include <array>
#include <string_view>
#include <tuple>

namespace cs::features::physical_sky
{
	struct Settings
	{
		// Weather-only; the framework enabled state gates the feature.
		bool EnablePhysicalSky = true;
		float SkyBrightness = 1.0f;
		float VanillaSkyMix = 0.0f;
		float AerialPerspectiveIntensity = 0.45f;
		float AerialPerspectiveTransmittance = 0.65f;
		float VanillaFogReduction = 0.55f;
		float RayleighScale = 1.0f;
		float MieScale = 1.0f;
		float MieAnisotropy = 0.80f;
		float OzoneScale = 1.0f;
		float SunDiskIntensity = 4.0f;
		float SunDiskScale = 1.0f;
		float MoonBrightness = 1.0f;
		float NightSkyBrightness = 1.0f;
		float GroundAlbedoScale = 1.0f;
		float HorizonHaze = 0.35f;
		bool DisableInLoadingScreen = true;
	};

	inline constexpr std::array<std::string_view, 12> kWeatherVariables{
		"EnablePhysicalSky",
		"SkyBrightness",
		"VanillaSkyMix",
		"AerialPerspectiveIntensity",
		"AerialPerspectiveTransmittance",
		"VanillaFogReduction",
		"RayleighScale",
		"MieScale",
		"MieAnisotropy",
		"OzoneScale",
		"NightSkyBrightness",
		"HorizonHaze"
	};

	inline constexpr settings::Schema kSchema{
		std::tuple{
			settings::Field{ "SkyBrightness", "Sky Brightness", &Settings::SkyBrightness, settings::Range{ 0.1f, 5.0f } }.Help("Overall radiometric multiplier for the physical sky and aerial perspective."),
			settings::Field{ "VanillaSkyMix", "Vanilla Sky Mix", &Settings::VanillaSkyMix, settings::Range{ 0.0f, 1.0f } }.Help("Blends the physical sky dome back toward Fallout 4's vanilla sky gradient."),
			settings::Field{ "AerialPerspectiveIntensity", "Aerial Perspective Inscatter", &Settings::AerialPerspectiveIntensity, settings::Range{ 0.0f, 2.0f } }.Help("Scales physical atmospheric inscattering applied over distant geometry and water."),
			settings::Field{ "AerialPerspectiveTransmittance", "Aerial Perspective Transmittance", &Settings::AerialPerspectiveTransmittance, settings::Range{ 0.0f, 1.0f } }.Help("Controls how strongly physical atmospheric extinction attenuates distant scenes."),
			settings::Field{ "VanillaFogReduction", "Vanilla Fog Reduction", &Settings::VanillaFogReduction, settings::Range{ 0.0f, 1.0f } }.Help("Reduces vanilla distance fog when physical aerial perspective is active to avoid double fogging."),
			settings::Field{ "RayleighScale", "Rayleigh Scattering", &Settings::RayleighScale, settings::Range{ 0.0f, 4.0f } }.Help("Multiplier for molecular Rayleigh scattering (blue sky / warm sunset)."),
			settings::Field{ "MieScale", "Mie Scattering", &Settings::MieScale, settings::Range{ 0.0f, 5.0f } }.Help("Multiplier for aerosol Mie scattering and absorption (haze and solar aureole)."),
			settings::Field{ "MieAnisotropy", "Mie Anisotropy (g)", &Settings::MieAnisotropy, settings::Range{ 0.0f, 0.95f } }.Help("Cornette-Shanks phase anisotropy controlling how tightly Mie scattering hugs the sun."),
			settings::Field{ "OzoneScale", "Ozone Absorption", &Settings::OzoneScale, settings::Range{ 0.0f, 4.0f } }.Help("Multiplier for Chappuis-band stratospheric ozone absorption (deep twilight zenith blues)."),
			settings::Field{ "SunDiskIntensity", "Sun Disc Intensity", &Settings::SunDiskIntensity, settings::Range{ 0.0f, 20.0f } }.Help("Radiance multiplier for the limb-darkened physical solar disc."),
			settings::Field{ "SunDiskScale", "Sun Disc Size", &Settings::SunDiskScale, settings::Range{ 0.25f, 4.0f } }.Help("Angular radius multiplier relative to the real solar disc (0.268 deg)."),
			settings::Field{ "MoonBrightness", "Moon Brightness", &Settings::MoonBrightness, settings::Range{ 0.0f, 5.0f } }.Help("Multiplier for lunar scattering and soft atmospheric halo."),
			settings::Field{ "NightSkyBrightness", "Night Sky Brightness", &Settings::NightSkyBrightness, settings::Range{ 0.0f, 2.0f } }.Help("Multiplier for physical night airglow floor when the sun is below the horizon."),
			settings::Field{ "GroundAlbedoScale", "Ground Albedo Bounce", &Settings::GroundAlbedoScale, settings::Range{ 0.0f, 2.0f } }.Help("Scales planet surface albedo bounce contributing to multi-scattering and the lower hemisphere."),
			settings::Field{ "HorizonHaze", "Horizon Ring Blend", &Settings::HorizonHaze, settings::Range{ 0.0f, 1.0f } }.Help("Strength of smoothed horizon-ring grounding near the astronomical horizon."),
			settings::Field{ "DisableInLoadingScreen", "Disable in loading screens", &Settings::DisableInLoadingScreen }.Help("Disables physical sky updates during loading screens and the main menu.") }
	};

	inline constexpr settings::Schema kWeatherSchema{
		std::tuple_cat(
			kSchema.fields,
			std::tuple{ settings::Field{ "EnablePhysicalSky", "Enable Physical Sky", &Settings::EnablePhysicalSky } })
	};
}
