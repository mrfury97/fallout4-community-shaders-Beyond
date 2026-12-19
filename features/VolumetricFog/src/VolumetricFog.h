// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "Feature.h"
#include "FeatureCategories.h"
#include "Render/SharedFeatureData.h"
#include "ShaderDefines.h"
#include "Utils/CSBuffer.h"
#include "VolumetricFogSettings.h"
#include "World/WeatherVariableRegistry.h"

#include <DirectXMath.h>
#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <type_traits>
#include <winrt/base.h>

struct ID3D11ComputeShader;
struct ID3D11Device;
struct ID3D11DeviceContext;
struct ID3D11SamplerState;
struct ID3D11ShaderResourceView;
struct IDXGIAdapter;

namespace cs::features
{
	class VolumetricFog : public ShaderFeature<volumetric_fog_shader::kShaderDefines>
	{
	public:
		using Settings = volumetric_fog::Settings;

		static VolumetricFog* GetSingleton();

		std::string_view GetName() const override { return "VolumetricFog"; }
		std::string_view GetDisplayName() const override { return "Volumetric Fog"; }
		std::string GetCategory() const override { return FeatureCategories::kLighting; }
		std::string GetFeatureSummary() const override
		{
			return "Modern AAA hybrid froxel volumetric fog (96x54x48 to 160x90x64) with 3-cascade sun shafts, 512^2 cloud shadow modulation, LightLimitFix clustered local lights & local shadows, PhysicalSky scattering, 64^3 curl-warped noise, temporal reprojection, seamless 2-layer far height fog, and 7 debug views.";
		}

		bool Configure(const toml::table& a_config, std::string& a_error) override;
		void Load() override;
		void OnD3D11Ready(IDXGIAdapter* a_adapter, ID3D11Device* a_device) override;
		void DrawSettings() override;
		bool HasDebugUI() const override { return true; }
		void DrawDebug() override;

		std::span<const FeatureDebugView> GetDebugViews() const noexcept override;
		void OnDebugViewSelected(std::uint32_t a_index) noexcept override;

		weather::Profiles* GetWeatherProfiles() override { return &_weather; }
		void WriteSharedData(render::SharedFeatureDataCB& a_feature, render::FO4SharedDataCB& a_fo4) override;

	private:
		bool ValidateInjectionPrerequisites(std::string& a_error) override;
		VolumetricFog() = default;

		settings::LiveSettingsAccess* GetLiveSettings() override { return &_live; }

		enum class DebugMode : std::uint32_t
		{
			kNone = 0,
			kDensity = 1,
			kScattering = 2,
			kExtinction = 3,
			kTransmittance = 4,
			kLighting = 5,
			kShadows = 6,
			kFinal = 7
		};

		struct alignas(16) FogCBParams
		{
			std::uint32_t gridW = 160;
			std::uint32_t gridH = 90;
			std::uint32_t gridD = 64;
			std::uint32_t quality = 2;

			float nearUnits = 35.0f;
			float farUnits = 12600.0f;
			float depthExp = 1.85f;
			float fogDensity = 1.0f;

			float groundMistDensity = 0.65f;
			float heightFalloffUnits = 0.00114f;
			float baseHeightUnits = 0.0f;
			float anisotropy = 0.62f;

			float multiScatter = 0.35f;
			float sunlightStrength = 1.15f;
			float localLightStrength = 1.0f;
			float ambientStrength = 0.85f;

			float noiseStrength = 0.45f;
			float noiseScaleUnits = 1960.0f;
			float temporalBlend = 0.88f;
			float weatherDarken = 1.0f;

			float weatherTintR = 1.0f;
			float weatherTintG = 1.0f;
			float weatherTintB = 1.0f;
			float lightningFlash = 0.0f;

			float windOffsetX = 0.0f;
			float windOffsetY = 0.0f;
			float windOffsetZ = 0.0f;
			float farFogDensity = 0.35f;

			std::uint32_t clusterSizeX = 0;
			std::uint32_t clusterSizeY = 0;
			std::uint32_t clusterSizeZ = 0;
			std::uint32_t flags = 0;

			float cloudShadowCenterX = 0.0f;
			float cloudShadowCenterY = 0.0f;
			float cloudShadowHalfExtentKm = 16.0f;
			float cloudShadowStrength = 0.0f;

			std::uint32_t frameCount = 0;
			std::uint32_t debugMode = 0;
			float debugSliceDepthUnits = 1400.0f;
			float vanillaFogReduction = 0.70f;

			float sunDirX = 0.0f;
			float sunDirY = 0.0f;
			float sunDirZ = 1.0f;
			float sunColorR = 1.0f;

			float sunColorG = 1.0f;
			float sunColorB = 1.0f;
			float interiorLocalBoost = 1.35f;
			float fogAlbedoScale = 0.92f;

			std::uint32_t screenW = 1920;
			std::uint32_t screenH = 1080;
			float camNear = 15.0f;
			float camFar = 100000.0f;

			float fogTintR = 0.85f;
			float fogTintG = 0.90f;
			float fogTintB = 0.98f;
			float pad0 = 0.0f;
		};
		static_assert(sizeof(FogCBParams) == 224);

		struct WeatherFogProfile
		{
			float densityMult = 1.0f;
			float mistMult = 1.0f;
			float farMult = 1.0f;
			float darken = 1.0f;
		};

		struct FrameState
		{
			std::uint32_t frame = UINT32_MAX;
			Settings settings{};
			bool sceneDisabled = false;
			bool active = false;
			bool isInterior = false;
			DirectX::XMFLOAT3 camOrigin{};
			float fogAnchorZ = 0.0f;
			DirectX::XMFLOAT3 weatherTint{ 1.0f, 1.0f, 1.0f };
			DirectX::XMFLOAT3 engineFogColor{ 0.75f, 0.82f, 0.92f };
			float weatherDarken = 1.0f;
			float lightningFlash = 0.0f;
			float effectiveWindSpeed = 10.0f;
			float effectiveWindDirDeg = 35.0f;
			float effectiveFogDensity = 1.0f;
			float effectiveMistDensity = 0.65f;
			float effectiveFarDensity = 0.35f;
			std::string weatherLabel;
		};

		const FrameState& EvaluateFrame();
		bool EnsureFroxelBuffers(ID3D11Device* a_device, std::uint32_t a_w, std::uint32_t a_h, std::uint32_t a_d);
		void DispatchMediaPass(ID3D11DeviceContext* a_context, bool a_sunShadowLive);
		void RenderMediaAndSunShadows();
		void RenderLightingAndIntegrate();
		void BindConsumer(ID3D11DeviceContext* a_context);
		FeatureDebugTexture GetDebugTextureForMode(DebugMode a_mode) const;

		settings::LiveSettings<volumetric_fog::kSchema> _live;
		const Settings& _settings = _live.Get();
		weather::VariableRegistry<std::remove_cv_t<decltype(volumetric_fog::kWeatherSchema)>> _weather{
			volumetric_fog::kWeatherSchema, volumetric_fog::kWeatherVariables
		};

		FrameState _frame;
		WeatherFogProfile _prevWeatherProfile{};
		WeatherFogProfile _currWeatherProfile{};
		std::string _lastWeatherKey;
		bool _hasWeatherProfile = false;

		double _windOffsetX = 0.0;
		double _windOffsetY = 0.0;
		DirectX::XMFLOAT3 _prevCamOrigin{};
		const void* _prevWorldSpace = nullptr;
		bool _prevInterior = false;
		std::uint32_t _lastValidFrame = UINT32_MAX;
		std::uint32_t _mediaFrame = UINT32_MAX;
		std::uint32_t _currHistory = 0;
		bool _historyValid = false;
		bool _noiseBaked = false;
		bool _sunShadowValidThisFrame = false;

		std::uint32_t _gridW = 0;
		std::uint32_t _gridH = 0;
		std::uint32_t _gridD = 0;

		buffer::CachedConstantBuffer<FogCBParams> _fogCB;
		winrt::com_ptr<ID3D11SamplerState> _linearWrapSampler;

		std::unique_ptr<buffer::Texture3D> _noiseTex;
		std::unique_ptr<buffer::Texture3D> _mediaTex;
		std::array<std::unique_ptr<buffer::Texture3D>, 2> _historyTex;
		std::unique_ptr<buffer::Texture3D> _integratedTex;

		winrt::com_ptr<ID3D11Texture2D> _debugPreviewTex;
		winrt::com_ptr<ID3D11ShaderResourceView> _debugPreviewSRV;
		winrt::com_ptr<ID3D11UnorderedAccessView> _debugPreviewUAV;
		std::uint32_t _debugW = 0;
		std::uint32_t _debugH = 0;
		std::atomic_bool _debugPopulated{ false };

		winrt::com_ptr<ID3D11ComputeShader> _noiseCS;
		winrt::com_ptr<ID3D11ComputeShader> _mediaCS;
		winrt::com_ptr<ID3D11ComputeShader> _lightCS;
		winrt::com_ptr<ID3D11ComputeShader> _integrateCS;
		winrt::com_ptr<ID3D11ComputeShader> _debugCS;

		std::atomic_bool _resourcesReady{ false };
		std::atomic<std::uint64_t> _mediaDispatches{ 0 };
		std::atomic<std::uint64_t> _frameDispatches{ 0 };
		std::atomic<std::uint32_t> _activeLocalLights{ 0 };
		std::atomic_bool _lastSunShadowLive{ false };
		std::atomic_bool _lastLocalShadowLive{ false };
	};
}
