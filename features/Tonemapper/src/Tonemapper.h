#pragma once

#include "Feature.h"
#include "FeatureCategories.h"
#include "ShaderDefines.h"
#include "TonemapperSettings.h"

#include <array>
#include <atomic>
#include <cstdint>
#include <winrt/base.h>

struct ID3D11Buffer;
struct ID3D11Device;
struct ID3D11DeviceContext;
struct IDXGIAdapter;

namespace cs::features
{
	class Tonemapper : public ShaderFeature<tonemapper_shader::kShaderDefines>
	{
	public:
		using Settings = tonemapper::Settings;
		using Mode = tonemapper::Mode;

		static Tonemapper* GetSingleton();

		std::string_view GetName() const override { return "Tonemapper"; }
		std::string_view GetDisplayName() const override { return "Tonemapper"; }
		std::string GetCategory() const override { return FeatureCategories::kDisplay; }
		std::string GetFeatureSummary() const override
		{
			return "Replaces Fallout 4's vanilla Hable filmic curve in ISHDR with 18 selectable SDR/HDR tone mapping operators including GT7, OpenDRT, AgX Minimal, ACES, Frostbite, Uchimura, Lottes, Neutwo, and more.";
		}

		void Load() override;
		void OnD3D11Ready(IDXGIAdapter* a_adapter, ID3D11Device* a_device) override;
		void DrawSettings() override;

	private:
		settings::LiveSettingsAccess* GetLiveSettings() override { return &_live; }

		bool ValidateInjectionPrerequisites(std::string& a_error) override;
		void BindConstants(ID3D11DeviceContext* a_context);
		Tonemapper() = default;

		struct alignas(16) Constants
		{
			std::uint32_t mode = 0;
			float exposureScale = 1.0f;
			float contrast = 1.0f;
			float saturation = 1.0f;

			float agxPower = 1.15f;
			float agxSat = 1.15f;
			float openDrtContrast = 1.66f;
			float openDrtFlare = 0.005f;

			std::uint32_t hdrActive = 0;
			float paperWhiteNits = 203.0f;
			float peakNits = 1000.0f;
			std::uint32_t enabled = 0;

			float frostbiteRolloffStart = 0.25f;
			float frostbiteSatBoost = 0.30f;
			float frostbiteHueCorrect = 0.60f;
			float reinhardWhitePoint = 2.0f;
		};
		static_assert(sizeof(Constants) == 64);

		winrt::com_ptr<ID3D11Buffer> _constants;
		std::atomic_bool _ready{ false };
		Constants _lastUploaded{};
		bool _hasUploaded = false;

		settings::LiveSettings<tonemapper::kSchema> _live;
		const Settings& _settings = _live.Get();
	};
}
