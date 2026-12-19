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
		bool MatchGameWeather = true;
		float WeatherTintStrength = 0.45f;
		bool SyncGameWind = true;
		int Quality = 1;  // 0 = Performance (4x4 16-phase), 1 = High (2x2 4-phase)
		float Coverage = 0.48f;
		float CloudType = 0.55f;
		float MidCoverage = 0.25f;
		float CirrusCoverage = 0.30f;
		float DensityScale = 1.15f;
		float DetailErosion = 0.55f;
		float CloudBrightness = 1.0f;
		float SilverLining = 0.85f;
		float PowderStrength = 0.55f;
		float AmbientStrength = 1.0f;
		float ShadowStrength = 0.55f;
		float WindSpeed = 10.0f;
		float WindDirectionDeg = 35.0f;
		float LowBaseAltitudeKm = 1.5f;
		float LowThicknessKm = 3.2f;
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
			settings::Field{ "MatchGameWeather", "Match Game Weather", &Settings::MatchGameWeather }.Help("Automatically drives coverage, cloud type, density, and layer mix from active RE::Sky/TESWeather and vanilla RE::Clouds layers."),
			settings::Field{ "WeatherTintStrength", "Weather Cloud Tint", &Settings::WeatherTintStrength, settings::Range{ 0.0f, 1.0f } }.Help("Blends strong weather hues (Radstorm green, Glowing Sea amber) from RE::Clouds layer colors into volumetric cloud lighting."),
			settings::Field{ "SyncGameWind", "Sync Game Wind", &Settings::SyncGameWind }.Help("Ties cloud drift speed and direction to RE::Sky wind speed and heading."),
			settings::Field{ "Quality", "Trace Quality (0=4x4, 1=2x2)", &Settings::Quality, settings::Range{ 0, 1 } }.Help("0 = Performance (4x4 16-phase), 1 = High (2x2 4-phase, sharper wisps & less ghosting)."),
			settings::Field{ "Coverage", "Low Cloud Coverage", &Settings::Coverage, settings::Range{ 0.0f, 1.0f } }.Help("Global coverage for the RDR2-style 512x512 CloudMap."),
			settings::Field{ "CloudType", "Cloud Type (Stratus..Anvil)", &Settings::CloudType, settings::Range{ 0.0f, 1.0f } }.Help("0 = stratus, 0.45 = stratocumulus, 0.75 = cumulus, 1.0 = cumulonimbus anvil."),
			settings::Field{ "MidCoverage", "Mid Altocumulus Coverage", &Settings::MidCoverage, settings::Range{ 0.0f, 1.0f } }.Help("Coverage for the mid-altitude altocumulus layer."),
			settings::Field{ "CirrusCoverage", "High Cirrus Coverage", &Settings::CirrusCoverage, settings::Range{ 0.0f, 1.0f } }.Help("Coverage for the high-altitude wispy cirrus sheet."),
			settings::Field{ "DensityScale", "Density Scale", &Settings::DensityScale, settings::Range{ 0.1f, 3.0f } }.Help("Extinction density multiplier for volumetric cloud mass."),
			settings::Field{ "DetailErosion", "Detail Erosion", &Settings::DetailErosion, settings::Range{ 0.0f, 0.8f } }.Help("High-frequency 3D Worley erosion carving wispy edges."),
			settings::Field{ "CloudBrightness", "Cloud Brightness", &Settings::CloudBrightness, settings::Range{ 0.2f, 3.0f } }.Help("Overall scattering brightness multiplier."),
			settings::Field{ "SilverLining", "Silver Lining", &Settings::SilverLining, settings::Range{ 0.0f, 2.0f } }.Help("Forward-scattering Mie peak strength around the sun."),
			settings::Field{ "PowderStrength", "Beer-Powder Depth", &Settings::PowderStrength, settings::Range{ 0.0f, 1.0f } }.Help("Darkens thin sunlit creases for sculptural volume depth."),
			settings::Field{ "AmbientStrength", "Sky Ambient Fill", &Settings::AmbientStrength, settings::Range{ 0.0f, 3.0f } }.Help("Strength of PhysicalSky/ambient fill inside cloud shadows."),
			settings::Field{ "ShadowStrength", "Cloud Shadow Strength", &Settings::ShadowStrength, settings::Range{ 0.0f, 1.0f } }.Help("Opacity of 512x512 deep exponential cloud shadows cast onto terrain and water."),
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
