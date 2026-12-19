// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "Feature.h"
#include "FeatureCategories.h"
#include "Render/SharedFeatureData.h"
#include "ShaderDefines.h"
#include "Utils/CSBuffer.h"
#include "VolumetricCloudsSettings.h"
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
struct ID3D11Texture2D;
struct ID3D11UnorderedAccessView;
struct IDXGIAdapter;

namespace cs::features
{
	class VolumetricClouds : public ShaderFeature<volumetric_clouds_shader::kShaderDefines>
	{
	public:
		using Settings = volumetric_clouds::Settings;

		static VolumetricClouds* GetSingleton();

		std::string_view GetName() const override { return "VolumetricClouds"; }
		std::string_view GetDisplayName() const override { return "Volumetric Clouds"; }
		std::string GetCategory() const override { return FeatureCategories::kLighting; }
		std::string GetFeatureSummary() const override
		{
			return "RDR2 SIGGRAPH 2019-inspired volumetric clouds: GPU-baked 128^3 Perlin-Worley + 64^3 Worley/curl noise, 512^2 gradient CloudMap, 6-tap cone light march + bright multi-scattering, cloud-altitude transmittance, Bruneton AP, 512^2 deep cloud shadow map, and 2x2/4x4 temporal recon.";
		}

		bool Configure(const toml::table& a_config, std::string& a_error) override;
		void Load() override;
		void OnD3D11Ready(IDXGIAdapter* a_adapter, ID3D11Device* a_device) override;
		void DrawSettings() override;
		bool HasDebugUI() const override { return true; }
		void DrawDebug() override;

		weather::Profiles* GetWeatherProfiles() override { return &_weather; }
		void WriteSharedData(render::SharedFeatureDataCB& a_feature, render::FO4SharedDataCB& a_fo4) override;

		[[nodiscard]] ID3D11ShaderResourceView* GetShadowMapSRV() const noexcept { return _shadowMapTex ? _shadowMapTex->srv.get() : nullptr; }
		[[nodiscard]] bool IsActiveThisFrame() const noexcept { return _resourcesReady.load(std::memory_order_acquire) && _frame.active; }

	private:
		bool ValidateInjectionPrerequisites(std::string& a_error) override;
		VolumetricClouds() = default;

		settings::LiveSettingsAccess* GetLiveSettings() override { return &_live; }

		struct alignas(16) CloudCBParams
		{
			float coverage = 0.52f;
			float cloudType = 0.55f;
			float midCoverage = 0.35f;
			float cirrusCoverage = 0.35f;

			float densityScale = 1.0f;
			float detailErosion = 0.32f;
			float cloudBrightness = 1.0f;
			float silverLining = 0.75f;

			float powderStrength = 0.55f;
			float ambientStrength = 1.0f;
			float shadowStrength = 0.75f;
			float temporalBlend = 0.90f;

			float lowBaseKm = 1.5f;
			float lowThicknessKm = 2.6f;
			float windOffsetKmX = 0.0f;
			float windOffsetKmY = 0.0f;

			float windDeltaKmX = 0.0f;
			float windDeltaKmY = 0.0f;
			float shadowCenterKmX = 0.0f;
			float shadowCenterKmY = 0.0f;

			std::uint32_t fullW = 1920;
			std::uint32_t fullH = 1080;
			std::uint32_t traceW = 480;
			std::uint32_t traceH = 270;

			std::uint32_t phaseX = 0;
			std::uint32_t phaseY = 0;
			std::uint32_t resetHistory = 1;
			std::uint32_t physSkyActive = 0;

			float prevCamDeltaX = 0.0f;
			float prevCamDeltaY = 0.0f;
			float prevCamDeltaZ = 0.0f;
			float shadowHalfExtentKm = 12.0f;

			std::uint32_t frameCount = 0;
			std::uint32_t cubePhase = 0;
			std::uint32_t traceStride = 2;
			std::uint32_t lowSteps = 72;

			float windDirX = 0.819152f;
			float windDirY = 0.573576f;
			float lightningFlash = 0.0f;
			float weatherTintStrength = 0.45f;

			float weatherTintR = 1.0f;
			float weatherTintG = 1.0f;
			float weatherTintB = 1.0f;
			float weatherDarken = 1.0f;
		};
		static_assert(sizeof(CloudCBParams) == 176);

		struct NdfParams
		{
			float coverage = -1.0f;
			float cloudType = -1.0f;
			float midCoverage = -1.0f;
			float cirrusCoverage = -1.0f;
		};

		struct WeatherCloudProfile
		{
			float coverage = 0.48f;
			float cloudType = 0.55f;
			float midCoverage = 0.25f;
			float cirrusCoverage = 0.30f;
			float densityScale = 1.15f;
			float darken = 1.0f;
		};

		struct FrameState
		{
			std::uint32_t frame = UINT32_MAX;
			Settings settings{};
			bool sceneDisabled = false;
			bool active = false;
			DirectX::XMFLOAT3 camPosAdjust{};
			float shadowCenterKmX = 0.0f;
			float shadowCenterKmY = 0.0f;
			DirectX::XMFLOAT3 weatherTint{ 1.0f, 1.0f, 1.0f };
			float weatherDarken = 1.0f;
			float lightningFlash = 0.0f;
			float effectiveWindSpeed = 10.0f;
			float effectiveWindDirDeg = 35.0f;
			std::string weatherDebugLabel;
		};

		const FrameState& EvaluateFrame();
		bool EnsureScreenBuffers(std::uint32_t a_width, std::uint32_t a_height, std::uint32_t a_stride);
		void RenderPostPrePass();
		void BindConsumer(ID3D11DeviceContext* a_context);

		settings::LiveSettings<volumetric_clouds::kSchema> _live;
		const Settings& _settings = _live.Get();
		weather::VariableRegistry<std::remove_cv_t<decltype(volumetric_clouds::kWeatherSchema)>> _weather{
			volumetric_clouds::kWeatherSchema, volumetric_clouds::kWeatherVariables
		};

		std::string _lastWeatherKey;
		std::string _prevWeatherKey;
		WeatherCloudProfile _prevWeatherProfile{};
		WeatherCloudProfile _currWeatherProfile{};
		bool _hasWeatherProfile = false;

		FrameState _frame;
		NdfParams _lastNdf{};
		bool _noiseBaked = false;
		bool _ndfDirty = true;

		// Double-precision wind integration so clouds never stutter over long sessions.
		double _windOffsetKmX = 0.0;
		double _windOffsetKmY = 0.0;
		double _prevWindOffsetKmX = 0.0;
		double _prevWindOffsetKmY = 0.0;

		DirectX::XMFLOAT3 _prevCamPosAdjust{};
		const void* _prevWorldSpace = nullptr;
		std::uint32_t _lastValidFrame = UINT32_MAX;
		std::uint32_t _phaseIndex = 0;
		std::uint32_t _currHistory = 0;
		bool _historyValid = false;
		bool _cubeValid = false;

		std::uint32_t _renderW = 0;
		std::uint32_t _renderH = 0;
		std::uint32_t _traceStride = 0;

		buffer::CachedConstantBuffer<CloudCBParams> _cloudCB;
		winrt::com_ptr<ID3D11SamplerState> _linearWrapSampler;

		std::unique_ptr<buffer::Texture3D> _baseNoiseTex;
		std::unique_ptr<buffer::Texture3D> _detailNoiseTex;
		std::unique_ptr<buffer::Texture2D> _ndfMapTex;
		std::unique_ptr<buffer::Texture2D> _upperMapTex;
		std::unique_ptr<buffer::Texture2D> _shadowMapTex;

		winrt::com_ptr<ID3D11Texture2D> _cloudCubeTex;
		winrt::com_ptr<ID3D11ShaderResourceView> _cloudCubeSRV;
		winrt::com_ptr<ID3D11UnorderedAccessView> _cloudCubeUAV;

		std::unique_ptr<buffer::Texture2D> _traceColor;
		std::unique_ptr<buffer::Texture2D> _traceDepth;
		std::array<std::unique_ptr<buffer::Texture2D>, 2> _historyColor;
		std::array<std::unique_ptr<buffer::Texture2D>, 2> _historyDepth;

		winrt::com_ptr<ID3D11ComputeShader> _noiseBaseCS;
		winrt::com_ptr<ID3D11ComputeShader> _noiseDetailCS;
		winrt::com_ptr<ID3D11ComputeShader> _ndfCS;
		winrt::com_ptr<ID3D11ComputeShader> _upperMapCS;

		winrt::com_ptr<ID3D11ComputeShader> _shadowVolCS;
		winrt::com_ptr<ID3D11ComputeShader> _traceCS;
		winrt::com_ptr<ID3D11ComputeShader> _reconCS;
		winrt::com_ptr<ID3D11ComputeShader> _cubeCS;

		std::atomic_bool _resourcesReady{ false };
		std::atomic<std::uint64_t> _ndfRebuilds{ 0 };
		std::atomic<std::uint64_t> _frameDispatches{ 0 };
	};
}
