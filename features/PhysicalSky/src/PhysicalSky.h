// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "Feature.h"
#include "FeatureCategories.h"
#include "PhysicalSkySettings.h"
#include "Render/SharedFeatureData.h"
#include "ShaderDefines.h"
#include "Utils/CSBuffer.h"
#include "World/WeatherVariableRegistry.h"

#include <DirectXMath.h>
#include <atomic>
#include <cstdint>
#include <memory>
#include <type_traits>
#include <winrt/base.h>

struct ID3D11ComputeShader;
struct ID3D11Device;
struct ID3D11DeviceContext;
struct IDXGIAdapter;

namespace cs::features
{
	class PhysicalSky : public ShaderFeature<physical_sky_shader::kShaderDefines>
	{
	public:
		using Settings = physical_sky::Settings;

		static PhysicalSky* GetSingleton();

		std::string_view GetName() const override { return "PhysicalSky"; }
		std::string_view GetDisplayName() const override { return "Physical Sky"; }
		std::string GetCategory() const override { return FeatureCategories::kLighting; }
		std::string GetFeatureSummary() const override
		{
			return "Physically based Hillaire (2020) / Bruneton (2017) atmospheric scattering sky dome, limb-darkened sun/moon disc, horizon ring, and 32x32x32 frustum aerial perspective feeding SkyReflectionCube and IBL.";
		}

		bool Configure(const toml::table& a_config, std::string& a_error) override;
		void Load() override;
		void OnD3D11Ready(IDXGIAdapter* a_adapter, ID3D11Device* a_device) override;
		void Prepass() override;
		void DrawSettings() override;
		bool HasDebugUI() const override { return true; }
		void DrawDebug() override;

		weather::Profiles* GetWeatherProfiles() override { return &_weather; }

		void WriteSharedData(render::SharedFeatureDataCB& a_feature, render::FO4SharedDataCB& a_fo4) override;

		[[nodiscard]] ID3D11ShaderResourceView* GetTransmittanceSRV() const noexcept { return _transmittanceLUT ? _transmittanceLUT->srv.get() : nullptr; }
		[[nodiscard]] ID3D11ShaderResourceView* GetSkyViewSRV() const noexcept { return _skyViewLUT ? _skyViewLUT->srv.get() : nullptr; }
		[[nodiscard]] bool IsActiveThisFrame() const noexcept { return _resourcesReady.load(std::memory_order_acquire) && _frame.active; }

	private:
		bool ValidateInjectionPrerequisites(std::string& a_error) override;
		PhysicalSky() = default;

		settings::LiveSettingsAccess* GetLiveSettings() override { return &_live; }

		struct StaticMediumParams
		{
			DirectX::XMFLOAT3 rayleighScatter{};
			float rayleighFalloff = 0.0f;
			DirectX::XMFLOAT3 aerosolScatter{};
			float aerosolFalloff = 0.0f;
			DirectX::XMFLOAT3 aerosolAbsorption{};
			float aerosolPhaseG = 0.0f;
			DirectX::XMFLOAT3 ozoneAbsorption{};
			float ozoneAltitude = 0.0f;
			DirectX::XMFLOAT3 groundAlbedo{};
			float ozoneThickness = 0.0f;
			float rPlanet = 0.0f;
			float rAtmosphere = 0.0f;
		};

		struct FrameState
		{
			std::uint32_t frame = UINT32_MAX;
			Settings settings{};
			bool sceneDisabled = false;
			bool active = false;
			DirectX::XMFLOAT3 sunDir{ 0.0f, 0.0f, 1.0f };
			DirectX::XMFLOAT3 sunColor{ 1.0f, 1.0f, 1.0f };
			DirectX::XMFLOAT3 masserDir{ 0.0f, 0.0f, -1.0f };
			DirectX::XMFLOAT3 masserColor{ 0.0f, 0.0f, 0.0f };
			float zCameraPlanet = 6360.01f;
		};

		const FrameState& EvaluateFrame();
		void BindConsumer(ID3D11DeviceContext* a_context);

		settings::LiveSettings<physical_sky::kSchema> _live;
		const Settings& _settings = _live.Get();
		weather::VariableRegistry<std::remove_cv_t<decltype(physical_sky::kWeatherSchema)>> _weather{
			physical_sky::kWeatherSchema, physical_sky::kWeatherVariables
		};
		FrameState _frame;
		StaticMediumParams _lastStaticParams{};
		bool _hasStaticParams = false;
		bool _staticLutsDirty = true;

		std::unique_ptr<buffer::Texture2D> _transmittanceLUT;
		std::unique_ptr<buffer::Texture2D> _multiScatLUT;
		std::unique_ptr<buffer::Texture2D> _skyViewLUT;
		std::unique_ptr<buffer::Texture3D> _aerialPerspectiveLUT;
		std::unique_ptr<buffer::Texture2D> _horizonRingLUT;

		winrt::com_ptr<ID3D11ComputeShader> _transmittanceCS;
		winrt::com_ptr<ID3D11ComputeShader> _multiScatCS;
		winrt::com_ptr<ID3D11ComputeShader> _skyViewCS;
		winrt::com_ptr<ID3D11ComputeShader> _aerialPerspectiveCS;
		winrt::com_ptr<ID3D11ComputeShader> _horizonRingCS;

		std::atomic_bool _resourcesReady{ false };
		std::atomic<std::uint64_t> _staticLutRebuilds{ 0 };
		std::atomic<std::uint64_t> _frameDispatches{ 0 };
	};
}
