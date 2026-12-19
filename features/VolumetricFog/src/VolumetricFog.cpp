// SPDX-License-Identifier: GPL-3.0-or-later
#include "VolumetricFog.h"

#include "LightLimitFix.h"
#include "Log.h"
#include "Menu/SettingsEdit.h"
#include "PhysicalSky.h"
#include "Render/Annotation.h"
#include "Render/Engine.h"
#include "Render/FeatureShaderBindings.h"
#include "Render/FrameBuffer.h"
#include "Render/FrameState.h"
#include "Render/RenderExtents.h"
#include "Render/RenderHooks.h"
#include "Render/RendererContext.h"
#include "Render/ShaderInjection.h"
#include "Render/SharedData.h"
#include "Render/SubstrateSlots.h"
#include "Render/SunShadowLights.h"
#include "Utils/CSUtil.h"
#include "VolumetricClouds.h"
#include "World/Sky.h"
#include "World/Weather.h"

#include "RE/B/BSTimer.h"
#include "RE/C/Clouds.h"
#include "RE/S/Sky.h"
#include "RE/T/TES.h"
#include "RE/T/TESWeather.h"
#include "RE/T/TESWorldSpace.h"

#include <DearModdingUI/Client.h>
#include <d3d11.h>
#include <toml++/toml.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <numbers>

namespace cs::features
{
	namespace
	{
		auto* L = cs::log::Get("cs.feature.volumetricfog");

		constexpr std::uint32_t kNoiseSize = 64;
		constexpr float kUnitsPerMeter = 70.0f;
		constexpr float kNearUnits = 35.0f;  // 0.5 m
		constexpr float kDepthExp = 1.85f;
		constexpr std::uint32_t kDebugW = 640;
		constexpr std::uint32_t kDebugH = 360;

		constexpr std::uint32_t kFlagInterior = 1u << 0;
		constexpr std::uint32_t kFlagResetHistory = 1u << 1;
		constexpr std::uint32_t kFlagPhysSky = 1u << 2;
		constexpr std::uint32_t kFlagSunShadow = 1u << 3;
		constexpr std::uint32_t kFlagCloudShadow = 1u << 4;
		constexpr std::uint32_t kFlagLLF = 1u << 5;
		constexpr std::uint32_t kFlagLLFShadows = 1u << 6;

		struct GridTier
		{
			std::uint32_t w, h, d;
		};
		constexpr std::array<GridTier, 3> kGridTiers{ {
			{ 96, 54, 48 },    // Low
			{ 128, 72, 64 },   // Medium
			{ 160, 90, 64 }    // High
		} };

		float Smoothstep(float a_e0, float a_e1, float a_x) noexcept
		{
			const float t = std::clamp((a_x - a_e0) / std::max(a_e1 - a_e0, 1e-5f), 0.0f, 1.0f);
			return t * t * (3.0f - 2.0f * t);
		}

		struct WeatherFogSample
		{
			float densityMult = 1.0f;
			float mistMult = 1.0f;
			float farMult = 1.0f;
			float darken = 1.0f;
		};

		[[nodiscard]] WeatherFogSample AnalyzeWeatherFog(const RE::TESWeather* a_weather) noexcept
		{
			WeatherFogSample p{};
			if (!a_weather)
				return p;
			const auto flags = static_cast<std::uint8_t>(a_weather->weatherData[static_cast<std::size_t>(RE::TESWeather::WeatherData::kFlags)]);
			const bool isPleasant = (flags & static_cast<std::uint8_t>(RE::TESWeather::WeatherDataFlags::kPleasant)) != 0;
			const bool isCloudy = (flags & static_cast<std::uint8_t>(RE::TESWeather::WeatherDataFlags::kCloudy)) != 0;
			const bool isRainy = (flags & static_cast<std::uint8_t>(RE::TESWeather::WeatherDataFlags::kRainy)) != 0;
			const bool isSnow = (flags & static_cast<std::uint8_t>(RE::TESWeather::WeatherDataFlags::kSnow)) != 0;
			const bool hasPrecip = a_weather->precipitationData != nullptr;
			const auto rawThunder = static_cast<std::uint8_t>(a_weather->weatherData[static_cast<std::size_t>(RE::TESWeather::WeatherData::kThunderFreq)]);
			const bool hasThunder = (isRainy || isSnow || hasPrecip) && rawThunder > 0u && rawThunder < 255u;

			if (isRainy || isSnow || hasPrecip || hasThunder) {
				p.densityMult = hasThunder ? 2.4f : 1.9f;
				p.mistMult = 2.0f;
				p.farMult = 2.1f;
				p.darken = hasThunder ? 0.70f : 0.78f;
			} else if (isCloudy) {
				p.densityMult = 1.35f;
				p.mistMult = 1.30f;
				p.farMult = 1.40f;
				p.darken = 0.90f;
			} else if (isPleasant) {
				p.densityMult = 0.65f;
				p.mistMult = 0.85f;
				p.farMult = 0.75f;
				p.darken = 1.00f;
			}
			return p;
		}

		[[nodiscard]] WeatherFogSample LerpFogProfile(const WeatherFogSample& a_a, const WeatherFogSample& a_b, float a_t) noexcept
		{
			return {
				std::lerp(a_a.densityMult, a_b.densityMult, a_t),
				std::lerp(a_a.mistMult, a_b.mistMult, a_t),
				std::lerp(a_a.farMult, a_b.farMult, a_t),
				std::lerp(a_a.darken, a_b.darken, a_t)
			};
		}

		cs::AutoRegister<VolumetricFog> g_autoRegisterVolumetricFog;
	}

	VolumetricFog* VolumetricFog::GetSingleton()
	{
		static VolumetricFog instance;
		return &instance;
	}

	bool VolumetricFog::Configure(const toml::table& a_config, std::string& a_error)
	{
		return _live.Configure(a_config, a_error) && _weather.Configure(a_config.get("weather"), a_error);
	}

	void VolumetricFog::Load()
	{
		if (!engine::AcquireSunShadowLights<3>()) {
			FailLoad("VolumetricFog failed to acquire 3-cascade sun shadow light layout.");
			return;
		}
		if (!engine::RegisterFeatureShaderBindings(*this, [this](engine::ShaderReplacementRegistration& registration) {
				registration.bind = [this](ID3D11DeviceContext* a_context) { BindConsumer(a_context); };
				registration.bindWhileDisabled = true;
			})) {
			FailLoad("VolumetricFog shader contribution registration failed.");
			return;
		}
		if (!engine::RegisterPostSunShadowRender(*this, [this]() { RenderMediaAndSunShadows(); }, engine::HookPriority::Late)) {
			FailLoad("VolumetricFog PostSunShadowRender hook registration failed.");
			return;
		}
		if (!engine::RegisterPreDeferredComposite(*this, [this]() { RenderLightingAndIntegrate(); }, engine::HookPriority::Default)) {
			FailLoad("VolumetricFog PreDeferredComposite hook registration failed.");
			return;
		}
		L->info("VolumetricFog registered (SRV slot t{}).", render::kVolumetricFogSlot.first);
	}

	void VolumetricFog::OnD3D11Ready(IDXGIAdapter*, ID3D11Device* a_device)
	{
		if (!a_device)
			return;

		const D3D11_SAMPLER_DESC wrapDesc{
			.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR,
			.AddressU = D3D11_TEXTURE_ADDRESS_WRAP,
			.AddressV = D3D11_TEXTURE_ADDRESS_WRAP,
			.AddressW = D3D11_TEXTURE_ADDRESS_WRAP,
			.MipLODBias = 0.0f,
			.MaxAnisotropy = 1,
			.ComparisonFunc = D3D11_COMPARISON_NEVER,
			.MinLOD = 0.0f,
			.MaxLOD = D3D11_FLOAT32_MAX
		};
		if (FAILED(a_device->CreateSamplerState(&wrapDesc, _linearWrapSampler.put()))) {
			L->error("Failed to create VolumetricFog wrap sampler.");
			return;
		}

		_fogCB.Create("VolumetricFog/FogCB");

		const D3D11_TEXTURE3D_DESC noiseDesc{
			.Width = kNoiseSize,
			.Height = kNoiseSize,
			.Depth = kNoiseSize,
			.MipLevels = 1,
			.Format = DXGI_FORMAT_R8G8B8A8_UNORM,
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		_noiseTex = std::make_unique<buffer::Texture3D>(a_device, noiseDesc, true);
		_noiseTex->SetName("VolumetricFog/Noise64");

		const D3D11_TEXTURE2D_DESC dbgDesc{
			.Width = kDebugW,
			.Height = kDebugH,
			.MipLevels = 1,
			.ArraySize = 1,
			.Format = DXGI_FORMAT_R8G8B8A8_UNORM,
			.SampleDesc = { 1, 0 },
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		if (SUCCEEDED(a_device->CreateTexture2D(&dbgDesc, nullptr, _debugPreviewTex.put()))) {
			a_device->CreateShaderResourceView(_debugPreviewTex.get(), nullptr, _debugPreviewSRV.put());
			const D3D11_UNORDERED_ACCESS_VIEW_DESC uavDesc{
				.Format = dbgDesc.Format,
				.ViewDimension = D3D11_UAV_DIMENSION_TEXTURE2D,
				.Texture2D = { .MipSlice = 0 }
			};
			a_device->CreateUnorderedAccessView(_debugPreviewTex.get(), &uavDesc, _debugPreviewUAV.put());
			render::annotation::SetName(_debugPreviewTex.get(), "VolumetricFog/DebugPreview");
			_debugW = kDebugW;
			_debugH = kDebugH;
			_debugPopulated.store(false, std::memory_order_release);
		}

		const std::size_t qIdx = static_cast<std::size_t>(std::clamp(_settings.Quality, 0, 2));
		EnsureFroxelBuffers(a_device, kGridTiers[qIdx].w, kGridTiers[qIdx].h, kGridTiers[qIdx].d);

		constexpr const wchar_t* kNoisePath = L"Data\\Shaders\\FO4\\VolumetricFog\\VolumetricFogNoise.cs.hlsl";
		constexpr const wchar_t* kFogPath = L"Data\\Shaders\\FO4\\VolumetricFog\\VolumetricFog.cs.hlsl";
		_noiseCS = util::RequireComputeShader("VolumetricFog/Noise.CS", kNoisePath, { { "FO4CS_SUBSTRATE", "1" } });
		_mediaCS = util::RequireComputeShader("VolumetricFog/Media.CS", kFogPath, { { "PASS_ID", "0" }, { "FO4CS_SUBSTRATE", "1" } });
		_lightCS = util::RequireComputeShader("VolumetricFog/Light.CS", kFogPath, { { "PASS_ID", "1" }, { "FO4CS_SUBSTRATE", "1" } });
		_integrateCS = util::RequireComputeShader("VolumetricFog/Integrate.CS", kFogPath, { { "PASS_ID", "2" }, { "FO4CS_SUBSTRATE", "1" } });
		_debugCS = util::RequireComputeShader("VolumetricFog/Debug.CS", kFogPath, { { "PASS_ID", "3" }, { "FO4CS_SUBSTRATE", "1" } });

		_noiseBaked = false;
		_historyValid = false;
		_resourcesReady.store(true, std::memory_order_release);
		L->info("VolumetricFog GPU resources and 5 compute shaders ready (default {}x{}x{} froxels).",
			_gridW, _gridH, _gridD);
	}

	bool VolumetricFog::EnsureFroxelBuffers(ID3D11Device* a_device, std::uint32_t a_w, std::uint32_t a_h, std::uint32_t a_d)
	{
		if (!a_device || a_w == 0 || a_h == 0 || a_d == 0)
			return false;
		if (_gridW == a_w && _gridH == a_h && _gridD == a_d && _mediaTex && _integratedTex && _historyTex[0])
			return false;

		const D3D11_TEXTURE3D_DESC desc{
			.Width = a_w,
			.Height = a_h,
			.Depth = a_d,
			.MipLevels = 1,
			.Format = DXGI_FORMAT_R16G16B16A16_FLOAT,
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		_mediaTex = std::make_unique<buffer::Texture3D>(a_device, desc, true);
		_mediaTex->SetName("VolumetricFog/Media");
		_historyTex[0] = std::make_unique<buffer::Texture3D>(a_device, desc, true);
		_historyTex[0]->SetName("VolumetricFog/History0");
		_historyTex[1] = std::make_unique<buffer::Texture3D>(a_device, desc, true);
		_historyTex[1]->SetName("VolumetricFog/History1");
		_integratedTex = std::make_unique<buffer::Texture3D>(a_device, desc, true);
		_integratedTex->SetName("VolumetricFog/Integrated");

		winrt::com_ptr<ID3D11DeviceContext> context;
		a_device->GetImmediateContext(context.put());
		if (context) {
			const float zero[4]{ 0.0f, 0.0f, 0.0f, 0.0f };
			const float clearInt[4]{ 0.0f, 0.0f, 0.0f, 1.0f };
			context->ClearUnorderedAccessViewFloat(_mediaTex->uav.get(), zero);
			context->ClearUnorderedAccessViewFloat(_historyTex[0]->uav.get(), zero);
			context->ClearUnorderedAccessViewFloat(_historyTex[1]->uav.get(), zero);
			context->ClearUnorderedAccessViewFloat(_integratedTex->uav.get(), clearInt);
		}

		_gridW = a_w;
		_gridH = a_h;
		_gridD = a_d;
		_historyValid = false;
		return true;
	}

	bool VolumetricFog::ValidateInjectionPrerequisites(std::string& a_error)
	{
		if (!_resourcesReady.load(std::memory_order_acquire)) {
			a_error = "VolumetricFog resources or compute shaders are unavailable";
			return false;
		}
		return RequireSharedData(a_error, "b6 carries no VolumetricFog settings");
	}

	const VolumetricFog::FrameState& VolumetricFog::EvaluateFrame()
	{
		const auto* graphics = engine::GetGraphicsState();
		const auto frame = graphics ? graphics->frameCount : UINT32_MAX;
		if (frame != UINT32_MAX && frame == _frame.frame)
			return _frame;

		const bool isInterior = engine::IsInterior();
		const Settings evaluated = _weather.EvaluateCurrentWeather(_settings);
		const bool sceneDisabled = evaluated.DisableInLoadingScreen && render::GetFrameState().mainOrLoading;
		const bool active = IsEnabled() && evaluated.EnableVolumetricFog && !sceneDisabled && (!isInterior || evaluated.EnableInInteriors);

		WeatherFogSample blended{};
		DirectX::XMFLOAT3 weatherTint{ 1.0f, 1.0f, 1.0f };
		DirectX::XMFLOAT3 engineFogColor{ 0.72f, 0.80f, 0.92f };
		float lightningFlash = 0.0f;
		float effectiveWindSpeed = 10.0f;
		float effectiveWindDirDeg = 35.0f;
		std::string weatherLabel = isInterior ? "interior" : "manual";

		if (auto* sky = RE::Sky::GetSingleton()) {
			const auto& nearFog = sky->skyColor[static_cast<std::size_t>(RE::TESWeather::ColorTypes::kFogNear)];
			const auto& farFog = sky->skyColor[static_cast<std::size_t>(RE::TESWeather::ColorTypes::kFogFar)];
			const auto linear = [](float v) { return std::pow(std::max(v, 0.0f), 2.2f); };
			engineFogColor = {
				std::clamp(std::lerp(linear(nearFog.r), linear(farFog.r), 0.5f), 0.01f, 2.0f),
				std::clamp(std::lerp(linear(nearFog.g), linear(farFog.g), 0.5f), 0.01f, 2.0f),
				std::clamp(std::lerp(linear(nearFog.b), linear(farFog.b), 0.5f), 0.01f, 2.0f)
			};

			if (!isInterior && evaluated.MatchGameWeather) {
				const auto currKey = engine::WeatherKey(sky->currentWeather);
				const float pct = std::clamp(sky->currentWeatherPct, 0.0f, 1.0f);
				const WeatherFogSample currSample = AnalyzeWeatherFog(sky->currentWeather);

				if (!_hasWeatherProfile) {
					_currWeatherProfile = { currSample.densityMult, currSample.mistMult, currSample.farMult, currSample.darken };
					_prevWeatherProfile = _currWeatherProfile;
					_lastWeatherKey = currKey;
					_hasWeatherProfile = true;
				} else if (currKey != _lastWeatherKey && !currKey.empty()) {
					_prevWeatherProfile = _currWeatherProfile;
					_currWeatherProfile = { currSample.densityMult, currSample.mistMult, currSample.farMult, currSample.darken };
					_lastWeatherKey = currKey;
				} else {
					_currWeatherProfile = { currSample.densityMult, currSample.mistMult, currSample.farMult, currSample.darken };
				}
				if (sky->lastWeather) {
					const WeatherFogSample prevSample = AnalyzeWeatherFog(sky->lastWeather);
					_prevWeatherProfile = { prevSample.densityMult, prevSample.mistMult, prevSample.farMult, prevSample.darken };
				}

				blended = LerpFogProfile(
					{ _prevWeatherProfile.densityMult, _prevWeatherProfile.mistMult, _prevWeatherProfile.farMult, _prevWeatherProfile.darken },
					{ _currWeatherProfile.densityMult, _currWeatherProfile.mistMult, _currWeatherProfile.farMult, _currWeatherProfile.darken },
					pct);

				// Extract chroma-gated tint from live RE::Clouds layer colors (Radstorm green, Glowing Sea amber).
				if (sky->clouds) {
					float wSum = 0.0f, sR = 0.0f, sG = 0.0f, sB = 0.0f;
					const std::uint32_t lc = std::min<std::uint32_t>(sky->clouds->numLayers, static_cast<std::uint32_t>(RE::Clouds::kMaxLayers));
					for (std::uint32_t i = 0; i < lc; ++i) {
						const float a = std::clamp(sky->clouds->alphas[i], 0.0f, 1.0f);
						if (a <= 0.001f)
							continue;
						const auto& c = sky->clouds->colors[i];
						sR += linear(c.r) * a;
						sG += linear(c.g) * a;
						sB += linear(c.b) * a;
						wSum += a;
					}
					if (wSum > 1e-4f) {
						const float aR = sR / wSum, aG = sG / wSum, aB = sB / wSum;
						const float lum = std::max(0.2126f * aR + 0.7152f * aG + 0.0722f * aB, 1e-4f);
						const float maxC = std::max({ aR, aG, aB });
						const float minC = std::min({ aR, aG, aB });
						const float chroma = (maxC > 1e-4f) ? ((maxC - minC) / maxC) : 0.0f;
						const float gate = Smoothstep(0.10f, 0.30f, chroma) * 0.45f;
						weatherTint = {
							std::lerp(1.0f, std::clamp(aR / lum, 0.55f, 1.55f), gate),
							std::lerp(1.0f, std::clamp(aG / lum, 0.55f, 1.55f), gate),
							std::lerp(1.0f, std::clamp(aB / lum, 0.55f, 1.55f), gate)
						};
					}
				}

				lightningFlash = std::isfinite(sky->flash) ? std::clamp(sky->flash, 0.0f, 3.0f) : 0.0f;
				const float ws = std::isfinite(sky->windSpeed) ? std::clamp(sky->windSpeed, 0.0f, 1.5f) : 0.25f;
				effectiveWindSpeed = std::clamp(std::lerp(3.0f, 22.0f, ws), 0.0f, 60.0f);
				if (std::isfinite(sky->windAngle)) {
					float deg = sky->windAngle * (180.0f / std::numbers::pi_v<float>);
					deg = std::fmod(deg, 360.0f);
					if (deg < 0.0f)
						deg += 360.0f;
					effectiveWindDirDeg = deg;
				}
				weatherLabel = engine::DescribeWeather(sky->currentWeather);
				if (weatherLabel.empty())
					weatherLabel = "exterior";
			}
		}

		DirectX::XMFLOAT3 camOrigin{};
		auto camera = engine::GetCapturedWorldCameraRecord(frame);
		if (!camera)
			camera = engine::GetCapturedWorldCameraRecord(std::nullopt);
		if (camera)
			camOrigin = engine::CameraWorldOrigin(*camera);

		// Anchor exterior height fog to world terrain/water level rather than floating it with a flying camera.
		float fogAnchorZ = camOrigin.z;
		if (!isInterior) {
			const auto* tes = RE::TES::GetSingleton();
			const float worldWaterZ = (tes && tes->worldSpace && std::isfinite(tes->worldSpace->defaultWaterHeight))
				? tes->worldSpace->defaultWaterHeight
				: 0.0f;
			fogAnchorZ = std::min(camOrigin.z, worldWaterZ + 3200.0f);
		}

		_frame.frame = frame;
		_frame.settings = evaluated;
		_frame.sceneDisabled = sceneDisabled;
		_frame.active = active;
		_frame.isInterior = isInterior;
		_frame.camOrigin = camOrigin;
		_frame.fogAnchorZ = fogAnchorZ;
		_frame.weatherTint = weatherTint;
		_frame.engineFogColor = engineFogColor;
		_frame.weatherDarken = isInterior ? 1.0f : blended.darken;
		_frame.lightningFlash = isInterior ? 0.0f : lightningFlash;
		_frame.effectiveWindSpeed = isInterior ? 0.8f : effectiveWindSpeed;
		_frame.effectiveWindDirDeg = effectiveWindDirDeg;
		_frame.effectiveFogDensity = isInterior ? evaluated.InteriorDensity : (evaluated.FogDensity * blended.densityMult);
		_frame.effectiveMistDensity = isInterior ? 0.0f : (evaluated.GroundMistDensity * blended.mistMult);
		_frame.effectiveFarDensity = isInterior ? 0.0f : (evaluated.FarHeightFogDensity * blended.farMult);
		_frame.weatherLabel = std::move(weatherLabel);
		return _frame;
	}

	void VolumetricFog::WriteSharedData(render::SharedFeatureDataCB& a_feature, render::FO4SharedDataCB&)
	{
		const auto& f = EvaluateFrame();
		const auto& s = f.settings;

		// Reuse existing zero-filled b6 blocks (no SharedFeatureDataCB layout change).
		auto& ehf = a_feature.exponentialHeightFogSettings;
		ehf.volumetricFogEnabled = f.active ? 1u : 0u;
		ehf.volumetricFogStartDistance = kNearUnits;
		ehf.volumetricFogNearFadeInDistance = f.isInterior ? 25.0f : 60.0f;
		ehf.fogDensity = f.effectiveFarDensity;
		// Decouple broad analytical atmospheric haze falloffs from tight ground-mist froxel falloff.
		ehf.fogHeightFalloff = std::min(s.HeightFalloff * 0.22f, 0.022f) / kUnitsPerMeter;
		ehf.fogHeight = f.fogAnchorZ + s.BaseHeightOffsetM * kUnitsPerMeter;
		ehf.fogDensity2 = f.isInterior ? 0.0f : (f.effectiveFarDensity * 0.45f + f.effectiveFogDensity * 0.12f);
		ehf.fogHeightFalloff2 = 0.0045f / kUnitsPerMeter;
		ehf.fogHeight2 = f.fogAnchorZ + 45.0f * kUnitsPerMeter;
		ehf.directionalInscatteringAnisotropy = s.Anisotropy;
		ehf.directionalInscatteringMultiplier = s.SunlightStrength;
		ehf.originalFogColorAmount = s.VanillaFogReduction;
		ehf.fogInscatteringColor = { f.engineFogColor.x * f.weatherTint.x, f.engineFogColor.y * f.weatherTint.y, f.engineFogColor.z * f.weatherTint.z, 1.0f };
		ehf.inscatteringTint = { f.weatherTint.x, f.weatherTint.y, f.weatherTint.z, f.weatherDarken };
		ehf.enabled = f.isInterior ? 1u : 0u;

		auto& va = a_feature.viewAtmosphereSettings;
		va.enabled = f.active ? 1u : 0u;
		va.nearRange = kNearUnits;
		va.localRange = s.MaxDistanceM * kUnitsPerMeter;
		va.depthDistribution = kDepthExp;
		va.nearSlices = _gridD;
		va.nearPixelSize = _gridW;
		va.middlePixelSize = _gridH;
	}

	void VolumetricFog::DispatchMediaPass(ID3D11DeviceContext* a_context, bool a_sunShadowLive)
	{
		if (!a_context || !_resourcesReady.load(std::memory_order_acquire))
			return;
		const auto& f = EvaluateFrame();
		if (!f.active)
			return;

		auto* rendererData = RE::BSGraphics::GetRendererData();
		auto* device = rendererData ? reinterpret_cast<ID3D11Device*>(rendererData->device) : nullptr;
		const std::size_t qIdx = static_cast<std::size_t>(std::clamp(f.settings.Quality, 0, 2));
		if (device)
			EnsureFroxelBuffers(device, kGridTiers[qIdx].w, kGridTiers[qIdx].h, kGridTiers[qIdx].d);
		if (!_mediaTex || !_noiseTex)
			return;

		ID3D11SamplerState* linearClamp = render::GetLinearClampSampler();
		if (!linearClamp || !_linearWrapSampler)
			return;

		const auto res = render::GetRenderResolution();
		const auto* graphics = engine::GetGraphicsState();
		const std::uint32_t fullW = res.render.width > 0 ? res.render.width : (graphics ? graphics->screenWidth : 1920u);
		const std::uint32_t fullH = res.render.height > 0 ? res.render.height : (graphics ? graphics->screenHeight : 1080u);

		// Advance wind advection once per frame while world time runs.
		if (_mediaFrame != f.frame) {
			const auto frameState = render::GetFrameState();
			const bool frozen = frameState.paused || frameState.worldFrozen;
			const auto* timer = RE::BSTimer::GetSingleton();
			const double dt = (!frozen && timer) ? std::clamp(static_cast<double>(timer->realTimeDelta), 0.0, 0.25) : 0.0;
			const double windRad = static_cast<double>(f.effectiveWindDirDeg) * (std::numbers::pi_v<double> / 180.0);
			const double unitsPerSec = static_cast<double>(f.effectiveWindSpeed) * kUnitsPerMeter * 0.45;
			_windOffsetX += std::cos(windRad) * unitsPerSec * dt;
			_windOffsetY += std::sin(windRad) * unitsPerSec * dt;
		}

		DirectX::XMFLOAT3 camOrigin = f.camOrigin;
		float camNear = 15.0f, camFar = 100000.0f;
		auto camera = engine::GetCapturedWorldCameraRecord(f.frame);
		if (!camera)
			camera = engine::GetCapturedWorldCameraRecord(std::nullopt);
		if (camera) {
			camOrigin = engine::CameraWorldOrigin(*camera);
			const auto depth = engine::GetCameraDepthParameters(*camera);
			camNear = std::max(depth.y, 1.0f);
			camFar = std::max(depth.x, camNear + 1.0f);
		}

		const auto& s = f.settings;
		ID3D11ShaderResourceView* sunMapSRV = (a_sunShadowLive && !f.isInterior) ? engine::GetSunCascadeArraySRV() : nullptr;
		ID3D11ShaderResourceView* sunLightsSRV = (a_sunShadowLive && !f.isInterior) ? engine::GetSunShadowLightsSRV<3>() : nullptr;
		const bool sunShadowValid = (sunMapSRV != nullptr && sunLightsSRV != nullptr);

		const auto* volClouds = VolumetricClouds::GetSingleton();
		ID3D11ShaderResourceView* cloudShadowSRV = (volClouds && volClouds->IsActiveThisFrame() && !f.isInterior) ? volClouds->GetShadowMapSRV() : nullptr;
		const bool cloudShadowValid = (cloudShadowSRV != nullptr);

		float sunDirX = 0.0f, sunDirY = 0.0f, sunDirZ = 1.0f;
		if (!engine::TryGetSunDiscDirectionWS(sunDirX, sunDirY, sunDirZ))
			engine::TryGetSunDirectionWS(sunDirX, sunDirY, sunDirZ);
		DirectX::XMFLOAT3 sunCol{ 1.0f, 1.0f, 1.0f };
		engine::TryGetSunLightColor(sunCol);

		const auto* physSky = PhysicalSky::GetSingleton();
		const bool physSkyActive = !f.isInterior && physSky && physSky->IsActiveThisFrame() && physSky->GetTransmittanceSRV() && physSky->GetSkyViewSRV();

		std::uint32_t flags = 0u;
		if (f.isInterior)
			flags |= kFlagInterior;
		if (physSkyActive)
			flags |= kFlagPhysSky;
		if (sunShadowValid)
			flags |= kFlagSunShadow;
		if (cloudShadowValid)
			flags |= kFlagCloudShadow;

		const float shadowCellKm = 32.0f / 512.0f;
		const float shadowCenterX = std::floor((camOrigin.x / 70000.0f) / shadowCellKm) * shadowCellKm;
		const float shadowCenterY = std::floor((camOrigin.y / 70000.0f) / shadowCellKm) * shadowCellKm;

		const FogCBParams cbParams{
			.gridW = _gridW,
			.gridH = _gridH,
			.gridD = _gridD,
			.quality = static_cast<std::uint32_t>(std::clamp(s.Quality, 0, 2)),
			.nearUnits = kNearUnits,
			.farUnits = s.MaxDistanceM * kUnitsPerMeter,
			.depthExp = kDepthExp,
			.fogDensity = f.effectiveFogDensity,
			.groundMistDensity = f.effectiveMistDensity,
			.heightFalloffUnits = s.HeightFalloff / kUnitsPerMeter,
			.baseHeightUnits = f.fogAnchorZ + s.BaseHeightOffsetM * kUnitsPerMeter,
			.anisotropy = s.Anisotropy,
			.multiScatter = s.MultiScatterStrength,
			.sunlightStrength = s.SunlightStrength,
			.localLightStrength = s.LocalLightStrength,
			.ambientStrength = s.AmbientStrength,
			.noiseStrength = s.NoiseStrength,
			.noiseScaleUnits = s.NoiseScaleM * kUnitsPerMeter,
			.temporalBlend = s.TemporalBlend,
			.weatherDarken = f.weatherDarken,
			.weatherTintR = f.weatherTint.x,
			.weatherTintG = f.weatherTint.y,
			.weatherTintB = f.weatherTint.z,
			.lightningFlash = f.lightningFlash,
			.windOffsetX = static_cast<float>(_windOffsetX),
			.windOffsetY = static_cast<float>(_windOffsetY),
			.windOffsetZ = 0.0f,
			.farFogDensity = f.effectiveFarDensity,
			.flags = flags,
			.cloudShadowCenterX = shadowCenterX,
			.cloudShadowCenterY = shadowCenterY,
			.cloudShadowHalfExtentKm = 16.0f,
			.cloudShadowStrength = cloudShadowValid ? 0.72f : 0.0f,
			.frameCount = f.frame,
			.debugMode = GetDebugView(),
			.vanillaFogReduction = s.VanillaFogReduction,
			.sunDirX = sunDirX,
			.sunDirY = sunDirY,
			.sunDirZ = sunDirZ,
			.sunColorR = sunCol.x,
			.sunColorG = sunCol.y,
			.sunColorB = sunCol.z,
			.interiorLocalBoost = s.InteriorLocalLightBoost,
			.fogAlbedoScale = 0.92f,
			.screenW = fullW,
			.screenH = fullH,
			.camNear = camNear,
			.camFar = camFar,
			.fogTintR = f.engineFogColor.x,
			.fogTintG = f.engineFogColor.y,
			.fogTintB = f.engineFogColor.z
		};

		ID3D11Buffer* cb = _fogCB.Update(cbParams);
		if (!cb)
			return;

		render::ScopedComputeSharedDataBinding substrate(a_context);
		if (!substrate.IsActive())
			return;
		render::annotation::ScopedEvent event("VolumetricFog::MediaAndSunShadows");

		ID3D11SamplerState* const samplers[2]{ linearClamp, _linearWrapSampler.get() };
		ID3D11UnorderedAccessView* const nullUav[1]{ nullptr };
		ID3D11ShaderResourceView* const nullSrvs[4]{};
		ID3D11Buffer* const nullCb[1]{ nullptr };

		a_context->CSSetConstantBuffers(1, 1, &cb);
		a_context->CSSetSamplers(0, 2, samplers);

		// One-time GPU 64^3 Perlin-Worley + 3D curl noise synthesis.
		if (!_noiseBaked) {
			ID3D11UnorderedAccessView* noiseUav = _noiseTex->uav.get();
			a_context->CSSetShader(_noiseCS.get(), nullptr, 0);
			a_context->CSSetUnorderedAccessViews(0, 1, &noiseUav, nullptr);
			a_context->Dispatch(kNoiseSize / 4u, kNoiseSize / 4u, kNoiseSize / 4u);
			a_context->CSSetUnorderedAccessViews(0, 1, nullUav, nullptr);
			_noiseBaked = true;
			L->info("VolumetricFog procedural 3D noise baked on GPU (64^3).");
		}

		// Pass 0: Media density + 3-cascade sun shadows + cloud shadow modulation.
		const std::array<ID3D11ShaderResourceView*, 4> srvs{
			_noiseTex->srv.get(),
			sunMapSRV,
			sunLightsSRV,
			cloudShadowSRV
		};
		ID3D11UnorderedAccessView* mediaUav = _mediaTex->uav.get();
		a_context->CSSetShader(_mediaCS.get(), nullptr, 0);
		a_context->CSSetShaderResources(0, 4, srvs.data());
		a_context->CSSetUnorderedAccessViews(0, 1, &mediaUav, nullptr);
		a_context->Dispatch((_gridW + 3u) / 4u, (_gridH + 3u) / 4u, (_gridD + 3u) / 4u);
		a_context->CSSetUnorderedAccessViews(0, 1, nullUav, nullptr);
		a_context->CSSetShaderResources(0, 4, nullSrvs);
		a_context->CSSetConstantBuffers(1, 1, nullCb);
		a_context->CSSetShader(nullptr, nullptr, 0);

		_mediaFrame = f.frame;
		_sunShadowValidThisFrame = sunShadowValid;
		_lastSunShadowLive.store(sunShadowValid, std::memory_order_relaxed);
		_mediaDispatches.fetch_add(1, std::memory_order_relaxed);
	}

	void VolumetricFog::RenderMediaAndSunShadows()
	{
		if (!_resourcesReady.load(std::memory_order_acquire))
			return;
		auto* rendererData = RE::BSGraphics::GetRendererData();
		auto* context = rendererData ? reinterpret_cast<ID3D11DeviceContext*>(rendererData->context) : nullptr;
		if (!context)
			return;
		DispatchMediaPass(context, true);
	}

	void VolumetricFog::RenderLightingAndIntegrate()
	{
		if (!_resourcesReady.load(std::memory_order_acquire))
			return;
		const auto& f = EvaluateFrame();
		auto* rendererData = RE::BSGraphics::GetRendererData();
		auto* context = rendererData ? reinterpret_cast<ID3D11DeviceContext*>(rendererData->context) : nullptr;
		if (!context)
			return;

		if (!f.active) {
			_historyValid = false;
			return;
		}

		// Ensure media pass runs even when sun shadow pass didn't fire (e.g., interiors/night).
		if (_mediaFrame != f.frame) {
			DispatchMediaPass(context, false);
		}
		if (!_mediaTex || !_historyTex[0] || !_integratedTex)
			return;

		ID3D11SamplerState* linearClamp = render::GetLinearClampSampler();
		if (!linearClamp || !_linearWrapSampler)
			return;

		const auto res = render::GetRenderResolution();
		const auto* graphics = engine::GetGraphicsState();
		const std::uint32_t fullW = res.render.width > 0 ? res.render.width : (graphics ? graphics->screenWidth : 1920u);
		const std::uint32_t fullH = res.render.height > 0 ? res.render.height : (graphics ? graphics->screenHeight : 1080u);

		DirectX::XMFLOAT3 camOrigin = f.camOrigin;
		float camNear = 15.0f, camFar = 100000.0f;
		auto camera = engine::GetCapturedWorldCameraRecord(f.frame);
		if (!camera)
			camera = engine::GetCapturedWorldCameraRecord(std::nullopt);
		if (camera) {
			camOrigin = engine::CameraWorldOrigin(*camera);
			const auto depth = engine::GetCameraDepthParameters(*camera);
			camNear = std::max(depth.y, 1.0f);
			camFar = std::max(depth.x, camNear + 1.0f);
		}

		const auto* tes = RE::TES::GetSingleton();
		const void* worldSpace = tes ? tes->worldSpace : nullptr;
		const float dx = camOrigin.x - _prevCamOrigin.x;
		const float dy = camOrigin.y - _prevCamOrigin.y;
		const float dz = camOrigin.z - _prevCamOrigin.z;
		const bool frameContinuous = (_lastValidFrame != UINT32_MAX) && (f.frame >= _lastValidFrame) && (f.frame - _lastValidFrame <= 2u);
		const bool resetHistory = !_historyValid || !frameContinuous || worldSpace != _prevWorldSpace || f.isInterior != _prevInterior || (dx * dx + dy * dy + dz * dz) > 4.0e6f;

		const auto* physSky = PhysicalSky::GetSingleton();
		const bool physSkyActive = !f.isInterior && physSky && physSky->IsActiveThisFrame() && physSky->GetTransmittanceSRV() && physSky->GetSkyViewSRV();

		const auto llfViews = LightLimitFix::GetSingleton()->GetClusteredLightViews();
		_lastLocalShadowLive.store(llfViews.localShadowsValid, std::memory_order_relaxed);
		_activeLocalLights.store(llfViews.valid ? (llfViews.clusterDims[0] * llfViews.clusterDims[1] * llfViews.clusterDims[2]) : 0u, std::memory_order_relaxed);

		float sunDirX = 0.0f, sunDirY = 0.0f, sunDirZ = 1.0f;
		if (!engine::TryGetSunDiscDirectionWS(sunDirX, sunDirY, sunDirZ))
			engine::TryGetSunDirectionWS(sunDirX, sunDirY, sunDirZ);
		DirectX::XMFLOAT3 sunCol{ 1.0f, 1.0f, 1.0f };
		engine::TryGetSunLightColor(sunCol);

		std::uint32_t flags = 0u;
		if (f.isInterior)
			flags |= kFlagInterior;
		if (resetHistory)
			flags |= kFlagResetHistory;
		if (physSkyActive)
			flags |= kFlagPhysSky;
		if (_sunShadowValidThisFrame)
			flags |= kFlagSunShadow;
		if (llfViews.valid)
			flags |= kFlagLLF;
		if (llfViews.localShadowsValid)
			flags |= kFlagLLFShadows;

		const auto& s = f.settings;
		const FogCBParams cbParams{
			.gridW = _gridW,
			.gridH = _gridH,
			.gridD = _gridD,
			.quality = static_cast<std::uint32_t>(std::clamp(s.Quality, 0, 2)),
			.nearUnits = kNearUnits,
			.farUnits = s.MaxDistanceM * kUnitsPerMeter,
			.depthExp = kDepthExp,
			.fogDensity = f.effectiveFogDensity,
			.groundMistDensity = f.effectiveMistDensity,
			.heightFalloffUnits = s.HeightFalloff / kUnitsPerMeter,
			.baseHeightUnits = f.fogAnchorZ + s.BaseHeightOffsetM * kUnitsPerMeter,
			.anisotropy = s.Anisotropy,
			.multiScatter = s.MultiScatterStrength,
			.sunlightStrength = s.SunlightStrength,
			.localLightStrength = s.LocalLightStrength,
			.ambientStrength = s.AmbientStrength,
			.noiseStrength = s.NoiseStrength,
			.noiseScaleUnits = s.NoiseScaleM * kUnitsPerMeter,
			.temporalBlend = s.TemporalBlend,
			.weatherDarken = f.weatherDarken,
			.weatherTintR = f.weatherTint.x,
			.weatherTintG = f.weatherTint.y,
			.weatherTintB = f.weatherTint.z,
			.lightningFlash = f.lightningFlash,
			.windOffsetX = static_cast<float>(_windOffsetX),
			.windOffsetY = static_cast<float>(_windOffsetY),
			.windOffsetZ = 0.0f,
			.farFogDensity = f.effectiveFarDensity,
			.clusterSizeX = llfViews.clusterDims[0],
			.clusterSizeY = llfViews.clusterDims[1],
			.clusterSizeZ = llfViews.clusterDims[2],
			.flags = flags,
			.frameCount = f.frame,
			.debugMode = GetDebugView(),
			.vanillaFogReduction = s.VanillaFogReduction,
			.sunDirX = sunDirX,
			.sunDirY = sunDirY,
			.sunDirZ = sunDirZ,
			.sunColorR = sunCol.x,
			.sunColorG = sunCol.y,
			.sunColorB = sunCol.z,
			.interiorLocalBoost = s.InteriorLocalLightBoost,
			.fogAlbedoScale = 0.92f,
			.screenW = fullW,
			.screenH = fullH,
			.camNear = camNear,
			.camFar = camFar,
			.fogTintR = f.engineFogColor.x,
			.fogTintG = f.engineFogColor.y,
			.fogTintB = f.engineFogColor.z
		};

		ID3D11Buffer* cb = _fogCB.Update(cbParams);
		if (!cb)
			return;

		render::ScopedComputeSharedDataBinding substrate(context);
		if (!substrate.IsActive())
			return;
		render::annotation::ScopedEvent event("VolumetricFog::LightAndIntegrate");

		ID3D11SamplerState* const samplers[2]{ linearClamp, _linearWrapSampler.get() };
		ID3D11UnorderedAccessView* const nullUav[1]{ nullptr };
		ID3D11ShaderResourceView* const nullSrvs[12]{};
		ID3D11Buffer* const nullCb[1]{ nullptr };

		context->CSSetConstantBuffers(1, 1, &cb);
		context->CSSetSamplers(0, 2, samplers);

		// Pass 1: Lighting injection (Sun/Moon + PhysicalSky + LLF clustered local lights + temporal reprojection).
		const std::uint32_t prevIdx = _currHistory;
		const std::uint32_t nextIdx = _currHistory ^ 1u;
		const std::array<ID3D11ShaderResourceView*, 12> lightSrvs{
			_mediaTex->srv.get(),
			_historyTex[prevIdx]->srv.get(),
			nullptr,
			nullptr,
			physSkyActive ? physSky->GetTransmittanceSRV() : nullptr,
			physSkyActive ? physSky->GetSkyViewSRV() : nullptr,
			llfViews.valid ? llfViews.lights : nullptr,
			llfViews.valid ? llfViews.cones : nullptr,
			llfViews.valid ? llfViews.indexList : nullptr,
			llfViews.valid ? llfViews.grid : nullptr,
			llfViews.localShadowsValid ? llfViews.localShadowData : nullptr,
			llfViews.localShadowsValid ? llfViews.localShadowCache : nullptr
		};
		ID3D11UnorderedAccessView* lightUav = _historyTex[nextIdx]->uav.get();
		context->CSSetShader(_lightCS.get(), nullptr, 0);
		context->CSSetShaderResources(0, 12, lightSrvs.data());
		context->CSSetUnorderedAccessViews(0, 1, &lightUav, nullptr);
		context->Dispatch((_gridW + 3u) / 4u, (_gridH + 3u) / 4u, (_gridD + 3u) / 4u);
		context->CSSetUnorderedAccessViews(0, 1, nullUav, nullptr);
		context->CSSetShaderResources(0, 12, nullSrvs);

		// Pass 2: Front-to-back Hillaire/Frostbite analytical integration.
		const std::array<ID3D11ShaderResourceView*, 1> intSrvs{ _historyTex[nextIdx]->srv.get() };
		ID3D11UnorderedAccessView* intUav = _integratedTex->uav.get();
		context->CSSetShader(_integrateCS.get(), nullptr, 0);
		context->CSSetShaderResources(0, 1, intSrvs.data());
		context->CSSetUnorderedAccessViews(0, 1, &intUav, nullptr);
		context->Dispatch((_gridW + 7u) / 8u, (_gridH + 7u) / 8u, 1);
		context->CSSetUnorderedAccessViews(0, 1, nullUav, nullptr);
		context->CSSetShaderResources(0, 1, nullSrvs);

		// Pass 3 (on-demand): Render selected debug view directly into RGBA8 preview texture.
		if (GetDebugView() != 0u && _debugCS && _debugPreviewUAV && _debugPreviewSRV) {
			const std::array<ID3D11ShaderResourceView*, 3> dbgSrvs{
				_mediaTex->srv.get(),
				_historyTex[nextIdx]->srv.get(),
				_integratedTex->srv.get()
			};
			ID3D11UnorderedAccessView* dbgUav = _debugPreviewUAV.get();
			context->CSSetShader(_debugCS.get(), nullptr, 0);
			context->CSSetShaderResources(0, 3, dbgSrvs.data());
			context->CSSetUnorderedAccessViews(0, 1, &dbgUav, nullptr);
			context->Dispatch((_debugW + 7u) / 8u, (_debugH + 7u) / 8u, 1);
			context->CSSetUnorderedAccessViews(0, 1, nullUav, nullptr);
			context->CSSetShaderResources(0, 3, nullSrvs);
			_debugPopulated.store(true, std::memory_order_release);
		}

		context->CSSetConstantBuffers(1, 1, nullCb);
		context->CSSetShader(nullptr, nullptr, 0);

		_currHistory = nextIdx;
		_prevCamOrigin = camOrigin;
		_prevWorldSpace = worldSpace;
		_prevInterior = f.isInterior;
		_lastValidFrame = f.frame;
		_historyValid = true;
		_frameDispatches.fetch_add(1, std::memory_order_relaxed);
	}

	void VolumetricFog::BindConsumer(ID3D11DeviceContext* a_context)
	{
		if (!a_context || !_resourcesReady.load(std::memory_order_acquire))
			return;
		ID3D11ShaderResourceView* view = _integratedTex ? _integratedTex->srv.get() : nullptr;
		engine::BindInjectionShaderResources(a_context, render::kVolumetricFogSlot.first, 1, &view);
	}

	std::span<const FeatureDebugView> VolumetricFog::GetDebugViews() const noexcept
	{
		static constexpr std::array views{
			FeatureDebugView{ .id = "density", .label = "Froxel Density", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kDensity); } },
			FeatureDebugView{ .id = "scattering", .label = "Scattering Coefficients", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kScattering); } },
			FeatureDebugView{ .id = "extinction", .label = "Extinction", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kExtinction); } },
			FeatureDebugView{ .id = "transmittance", .label = "Transmittance", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kTransmittance); } },
			FeatureDebugView{ .id = "lighting", .label = "Volumetric Lighting", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kLighting); } },
			FeatureDebugView{ .id = "shadows", .label = "Shadow Contribution", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kShadows); } },
			FeatureDebugView{ .id = "final", .label = "Final Volumetric Integration", .kind = FeatureDebugViewKind::kTexturePreview, .textureProvider = [](const Feature& f) { return static_cast<const VolumetricFog&>(f).GetDebugTextureForMode(DebugMode::kFinal); } }
		};
		return views;
	}

	void VolumetricFog::OnDebugViewSelected(std::uint32_t) noexcept
	{
		_debugPopulated.store(false, std::memory_order_release);
	}

	FeatureDebugTexture VolumetricFog::GetDebugTextureForMode(DebugMode a_mode) const
	{
		FeatureDebugTexture tex{ .unavailableText = "VolumetricFog debug view not populated." };
		if (static_cast<DebugMode>(GetDebugView()) != a_mode || !_resourcesReady.load(std::memory_order_acquire) ||
			!_debugPopulated.load(std::memory_order_acquire) || !_debugPreviewSRV)
			return tex;
		tex.texture = _debugPreviewSRV.get();
		tex.width = _debugW;
		tex.height = _debugH;
		return tex;
	}

	void VolumetricFog::DrawSettings()
	{
		settings::SettingsEdit edit{ *this };
		const auto field = edit.Bind(_live);
		field(&Settings::Quality);
		field(&Settings::MatchGameWeather);
		field(&Settings::EnableInInteriors);
		field(&Settings::FogDensity, { .format = "%.2f" });
		field(&Settings::GroundMistDensity, { .format = "%.2f" });
		field(&Settings::HeightFalloff, { .format = "%.3f 1/m" });
		field(&Settings::BaseHeightOffsetM, { .format = "%.1f m" });
		field(&Settings::MaxDistanceM, { .format = "%.0f m" });
		field(&Settings::Anisotropy, { .format = "%.2f" });
		field(&Settings::MultiScatterStrength, { .format = "%.2f" });
		field(&Settings::SunlightStrength, { .format = "%.2f" });
		field(&Settings::LocalLightStrength, { .format = "%.2f" });
		field(&Settings::AmbientStrength, { .format = "%.2f" });
		field(&Settings::NoiseStrength, { .format = "%.2f" });
		field(&Settings::NoiseScaleM, { .format = "%.0f m" });
		field(&Settings::TemporalBlend, { .format = "%.2f" });
		field(&Settings::InteriorDensity, { .format = "%.2f" });
		field(&Settings::InteriorLocalLightBoost, { .format = "%.2f" });
		field(&Settings::VanillaFogReduction, { .format = "%.2f" });
		field(&Settings::FarHeightFogDensity, { .format = "%.2f" });
		field(&Settings::DisableInLoadingScreen);
	}

	void VolumetricFog::DrawDebug()
	{
		dmui::ui::Text("Active: %s | Mode: %s | Grid: %ux%ux%u",
			_frame.active ? "true" : "false", _frame.isInterior ? "interior" : "exterior", _gridW, _gridH, _gridD);
		dmui::ui::Text("Weather: %s | SunShad: %s | LocalShad: %s | Noise: %s",
			_frame.weatherLabel.c_str(),
			_lastSunShadowLive.load(std::memory_order_relaxed) ? "live" : "off",
			_lastLocalShadowLive.load(std::memory_order_relaxed) ? "live" : "off",
			_noiseBaked ? "baked" : "pending");
		dmui::ui::Text("EffDensity: %.2f | Mist: %.2f | Far: %.2f | Tint: (%.2f,%.2f,%.2f)",
			static_cast<double>(_frame.effectiveFogDensity),
			static_cast<double>(_frame.effectiveMistDensity),
			static_cast<double>(_frame.effectiveFarDensity),
			static_cast<double>(_frame.weatherTint.x),
			static_cast<double>(_frame.weatherTint.y),
			static_cast<double>(_frame.weatherTint.z));
		dmui::ui::Text("Media dispatches: %llu | Frame dispatches: %llu | LLF clusters: %u",
			static_cast<unsigned long long>(_mediaDispatches.load(std::memory_order_relaxed)),
			static_cast<unsigned long long>(_frameDispatches.load(std::memory_order_relaxed)),
			_activeLocalLights.load(std::memory_order_relaxed));
	}
}
