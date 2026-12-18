#pragma once

#include "Settings/SettingsSchema.h"

#include <array>
#include <cstdint>

namespace cs::features::tonemapper
{
	enum class Mode : std::uint32_t
	{
		kVanillaHable = 0,
		kAgXMinimal = 1,
		kGT7 = 2,
		kOpenDRT = 3,
		kPBRNeutral = 4,
		kNeutwo = 5,
		kACESFitted = 6,
		kACESRenoDX = 7,
		kFrostbite = 8,
		kUchimura = 9,
		kLottes = 10,
		kUncharted2 = 11,
		kHejlBurgessDawson = 12,
		kDayInsomniac = 13,
		kMelon = 14,
		kKajiya = 15,
		kHermiteSpline = 16,
		kReinhardExtended = 17
	};

	inline constexpr std::array<settings::Choice<Mode>, 18> kModeChoices{ {
		{ "Vanilla (Hable)", Mode::kVanillaHable },
		{ "AgX Minimal", Mode::kAgXMinimal },
		{ "GT7", Mode::kGT7 },
		{ "OpenDRT", Mode::kOpenDRT },
		{ "Khronos PBR Neutral", Mode::kPBRNeutral },
		{ "RenoDX Neutwo", Mode::kNeutwo },
		{ "ACES Filmic (Fitted)", Mode::kACESFitted },
		{ "ACES (RenoDX RRT+ODT)", Mode::kACESRenoDX },
		{ "Frostbite", Mode::kFrostbite },
		{ "Uchimura (GT Sport)", Mode::kUchimura },
		{ "Lottes (AMD)", Mode::kLottes },
		{ "Uncharted 2 (Hable)", Mode::kUncharted2 },
		{ "Hejl-Burgess-Dawson", Mode::kHejlBurgessDawson },
		{ "Day (Insomniac)", Mode::kDayInsomniac },
		{ "Melon", Mode::kMelon },
		{ "Kajiya", Mode::kKajiya },
		{ "Hermite Spline", Mode::kHermiteSpline },
		{ "Reinhard Extended", Mode::kReinhardExtended },
	} };

	struct Settings
	{
		Mode mode = Mode::kGT7;
		float exposureEV = 0.0f;
		float contrast = 1.0f;
		float saturation = 1.0f;
		float agxPower = 1.15f;
		float agxSat = 1.15f;
		float openDrtContrast = 1.66f;
		float openDrtFlare = 0.005f;
		float frostbiteRolloffStart = 0.25f;
		float frostbiteSatBoost = 0.30f;
		float frostbiteHueCorrect = 0.60f;
		float reinhardWhitePoint = 2.0f;
	};

	inline constexpr settings::Schema kSchema{
		std::tuple{
			settings::ChoiceField{ "mode", "Tonemapper", &Settings::mode, kModeChoices }.Help("Tone mapping operator applied in ISHDR. Vanilla keeps Fallout 4's Hable curve."),
			settings::Field{ "exposureEV", "Exposure (EV)", &Settings::exposureEV, settings::Range{ -4.0f, 4.0f } }.Help("Exposure trim in stops applied before tone mapping."),
			settings::Field{ "contrast", "Contrast", &Settings::contrast, settings::Range{ 0.5f, 1.8f } }.Help("Mid-gray-pivoted contrast applied after tone mapping."),
			settings::Field{ "saturation", "Saturation", &Settings::saturation, settings::Range{ 0.0f, 2.0f } }.Help("Color saturation multiplier applied after tone mapping."),
			settings::Field{ "agxPower", "AgX Power", &Settings::agxPower, settings::Range{ 0.5f, 2.5f } }.Help("CDL power contrast for AgX Minimal."),
			settings::Field{ "agxSat", "AgX Saturation", &Settings::agxSat, settings::Range{ 0.5f, 2.0f } }.Help("CDL saturation boost for AgX Minimal."),
			settings::Field{ "openDrtContrast", "OpenDRT Contrast", &Settings::openDrtContrast, settings::Range{ 0.8f, 2.5f } }.Help("Tonescale contrast (tn_con) for OpenDRT."),
			settings::Field{ "openDrtFlare", "OpenDRT Flare", &Settings::openDrtFlare, settings::Range{ 0.0f, 0.05f } }.Help("Shadow flare offset (tn_off) for OpenDRT."),
			settings::Field{ "frostbiteRolloffStart", "Frostbite Rolloff Start", &Settings::frostbiteRolloffStart, settings::Range{ 0.0f, 1.0f } }.Help("Linear segment end before shoulder compression in Frostbite."),
			settings::Field{ "frostbiteSatBoost", "Frostbite Saturation Boost", &Settings::frostbiteSatBoost, settings::Range{ 0.0f, 1.0f } }.Help("Post-compression ICtCp saturation recovery in Frostbite."),
			settings::Field{ "frostbiteHueCorrect", "Frostbite Hue Correction", &Settings::frostbiteHueCorrect, settings::Range{ 0.0f, 1.0f } }.Help("Blend between per-channel and hue-preserving compression in Frostbite."),
			settings::Field{ "reinhardWhitePoint", "Reinhard White Point", &Settings::reinhardWhitePoint, settings::Range{ 0.5f, 10.0f } }.Help("Smallest luminance mapped to 1.0 in Reinhard Extended.") }
	};
}
