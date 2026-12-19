// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "Settings/SettingsSchema.h"

#include <array>
#include <string_view>
#include <tuple>

namespace cs::features::volumetric_clouds
{
	struct Settings
	{
		// Weather-only; the framework enabled state gates the feature.
		bool EnableVolumetricClouds = true;
		bool HideVanillaClouds = true;
		int Quality = 1;  // 0 = Performance (4x4 16-phase), 1 = High (2x2 4-phase)
		float Coverage = 0.54f;
		float CloudType = 0.42f;
		float MidCoverage = 0.34f;
		float CirrusCoverage = 0.36f;
		float DensityScale = 1.45f;
		float DetailErosion = 0.58f;
		float CloudBrightness = 1.0f;
		float SilverLining = 1.15f;
		float PowderStrength = 0.72f;
		float AmbientStrength = 0.82f;
		float ShadowStrength = 0.75f;
		float WindSpeed = 12.0f;
		float WindDirectionDeg = 35.0f;
		float LowBaseAltitudeKm = 1.35f;
		float LowThicknessKm = 2.4f;
		float TemporalBlend = 0.86f;
		bool DisableInLoadingScreen = true;
	};

	inline constexpr std::array<std::string_view, 12> kWeatherVariables{
		"EnableVolumetricClouds",
		"Coverage",
		"CloudType",
		"MidCoverage",
		"CirrusCoverage",
		"DensityScale",
		"CloudBrightness",
		"SilverLining",
		"PowderStrength",
		"AmbientStrength",
		"ShadowStrength",
		"WindSpeed"
	};

	inline constexpr settings::Schema kSchema{
		std::tuple{
			settings::Field{ "HideVanillaClouds", "Hide Vanilla Clouds", &Settings::HideVanillaClouds }.Help("Hides flat vanilla sky cloud cards while volumetric clouds are active."),
			settings::Field{ "Quality", "Trace Quality (0=4x4, 1=2x2)", &Settings::Quality, settings::Range{ 0, 1 } }.Help("0 = Performance (4x4 16-phase), 1 = High (2x2 4-phase, sharper wisps & less ghosting)."),
			settings::Field{ "Coverage", "Low Cloud Coverage", &Settings::Coverage, settings::Range{ 0.0f, 1.0f } }.Help("Global coverage for the procedural NDF stratocumulus/stratus layer."),
			settings::Field{ "CloudType", "Cloud Type (Stratus..Anvil)", &Settings::CloudType, settings::Range{ 0.0f, 1.0f } }.Help("0.2-0.35 = flat broken stratus, 0.4-0.6 = stratocumulus, 0.8+ = tall cumulus/anvil."),
			settings::Field{ "MidCoverage", "Mid Altocumulus Coverage", &Settings::MidCoverage, settings::Range{ 0.0f, 1.0f } }.Help("Coverage for the mid-altitude altocumulus layer."),
			settings::Field{ "CirrusCoverage", "High Cirrus Coverage", &Settings::CirrusCoverage, settings::Range{ 0.0f, 1.0f } }.Help("Coverage for the high-altitude wispy cirrus sheet."),
			settings::Field{ "DensityScale", "Density Scale", &Settings::DensityScale, settings::Range{ 0.1f, 3.0f } }.Help("Extinction density multiplier for volumetric cloud mass."),
			settings::Field{ "DetailErosion", "Detail Erosion", &Settings::DetailErosion, settings::Range{ 0.0f, 0.8f } }.Help("High-frequency 3D Worley erosion carving wispy edges."),
			settings::Field{ "CloudBrightness", "Cloud Brightness", &Settings::CloudBrightness, settings::Range{ 0.2f, 3.0f } }.Help("Overall scattering brightness multiplier."),
			settings::Field{ "SilverLining", "Silver Lining", &Settings::SilverLining, settings::Range{ 0.0f, 2.0f } }.Help("Forward-scattering Mie peak strength around the sun."),
			settings::Field{ "PowderStrength", "Beer-Powder Depth", &Settings::PowderStrength, settings::Range{ 0.0f, 1.0f } }.Help("Darkens thin sunlit creases for sculptural volume depth."),
			settings::Field{ "AmbientStrength", "Sky Ambient Fill", &Settings::AmbientStrength, settings::Range{ 0.0f, 3.0f } }.Help("Strength of PhysicalSky/ambient fill inside cloud shadows."),
			settings::Field{ "ShadowStrength", "Cloud Shadow Strength", &Settings::ShadowStrength, settings::Range{ 0.0f, 1.0f } }.Help("Opacity of 3D volumetric cloud shadows cast onto terrain and water."),
			settings::Field{ "WindSpeed", "Wind Speed (m/s)", &Settings::WindSpeed, settings::Range{ 0.0f, 80.0f } }.Help("Horizontal cloud advection speed in meters per second."),
			settings::Field{ "WindDirectionDeg", "Wind Direction (deg)", &Settings::WindDirectionDeg, settings::Range{ 0.0f, 360.0f } }.Help("Compass heading for cloud drift."),
			settings::Field{ "LowBaseAltitudeKm", "Cloud Base Altitude (km)", &Settings::LowBaseAltitudeKm, settings::Range{ 0.6f, 4.0f } }.Help("Bottom altitude of the low NDF cloud deck."),
			settings::Field{ "LowThicknessKm", "Cloud Deck Thickness (km)", &Settings::LowThicknessKm, settings::Range{ 0.8f, 5.0f } }.Help("Vertical thickness of the low NDF cloud deck."),
			settings::Field{ "TemporalBlend", "Temporal Accumulation", &Settings::TemporalBlend, settings::Range{ 0.0f, 0.96f } }.Help("History weight for the full-res temporal cloud reconstruction."),
			settings::Field{ "DisableInLoadingScreen", "Disable in loading screens", &Settings::DisableInLoadingScreen }.Help("Skips volumetric cloud updates during loading screens and main menu.") }
	};

	inline constexpr settings::Schema kWeatherSchema{
		std::tuple_cat(
			kSchema.fields,
			std::tuple{ settings::Field{ "EnableVolumetricClouds", "Enable Volumetric Clouds", &Settings::EnableVolumetricClouds } })
	};
}
