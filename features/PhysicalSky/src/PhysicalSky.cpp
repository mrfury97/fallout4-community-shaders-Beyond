// SPDX-License-Identifier: GPL-3.0-or-later
#include "PhysicalSky.h"

#include "Log.h"
#include "Menu/SettingsEdit.h"
#include "Render/Annotation.h"
#include "Render/Engine.h"
#include "Render/FeatureShaderBindings.h"
#include "Render/FrameState.h"
#include "Render/RendererContext.h"
#include "Render/ShaderInjection.h"
#include "Render/SharedData.h"
#include "Render/SubstrateSlots.h"
#include "Utils/CSUtil.h"
#include "World/Moon.h"
#include "World/Sky.h"

#include "RE/M/Moon.h"
#include "RE/S/Sky.h"

#include <DearModdingUI/Client.h>
#include <d3d11.h>
#include <toml++/toml.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <numbers>

namespace cs::features
{
	namespace
	{
		auto* L = cs::log::Get("cs.feature.physicalsky");

		constexpr std::uint32_t kTransmittanceW = 256;
		constexpr std::uint32_t kTransmittanceH = 64;
		constexpr std::uint32_t kMultiScatSize = 32;
		constexpr std::uint32_t kSkyViewW = 192;
		constexpr std::uint32_t kSkyViewH = 108;
		constexpr std::uint32_t kApSize = 32;
		constexpr std::uint32_t kHorizonRingW = 256;

		constexpr float kPlanetRadiusKm = 6360.0f;
		constexpr float kAtmosphereRadiusKm = 6460.0f;
		constexpr float kGameUnitToKm = 1.0f / 70000.0f;  // ~70 Bethesda units per meter
		constexpr float kSunAngularRadiusRad = 0.004675f;
		constexpr float kMoonAngularRadiusRad = 0.0045f;
		constexpr float kBaseSunRadiometricScale = 4.5f;
		constexpr float kTwilightRadiometricBoost = 1.8f;
		constexpr float kBaseMoonRadiometricScale = 3.5f;
		constexpr float kMaxSunInputLuminance = 6.0f;

		cs::AutoRegister<PhysicalSky> g_autoRegisterPhysicalSky;

		DirectX::XMFLOAT3 NormalizeOrDefault(const DirectX::XMFLOAT3& a_v, const DirectX::XMFLOAT3& a_fallback) noexcept
		{
			const float lenSq = a_v.x * a_v.x + a_v.y * a_v.y + a_v.z * a_v.z;
			if (!(lenSq > 1e-8f) || !std::isfinite(lenSq))
				return a_fallback;
			const float invLen = 1.0f / std::sqrt(lenSq);
			return { a_v.x * invLen, a_v.y * invLen, a_v.z * invLen };
		}

		float Luma709(const DirectX::XMFLOAT3& a_c) noexcept
		{
			return 0.2126f * a_c.x + 0.7152f * a_c.y + 0.0722f * a_c.z;
		}
	}

	PhysicalSky* PhysicalSky::GetSingleton()
	{
		static PhysicalSky instance;
		return &instance;
	}

	bool PhysicalSky::Configure(const toml::table& a_config, std::string& a_error)
	{
		return _live.Configure(a_config, a_error) && _weather.Configure(a_config.get("weather"), a_error);
	}

	void PhysicalSky::Load()
	{
		if (!engine::RegisterFeatureShaderBindings(*this, [this](engine::ShaderReplacementRegistration& registration) {
				registration.bind = [this](ID3D11DeviceContext* a_context) { BindConsumer(a_context); };
				registration.bindWhileDisabled = true;
			})) {
			FailLoad("PhysicalSky shader contribution registration failed.");
			return;
		}
		L->info("PhysicalSky registered (LUT slots t{}-t{}).",
			render::kPhysicalSkyLutSlot.first,
			render::kPhysicalSkyLutSlot.first + render::kPhysicalSkyLutSlot.count - 1);
	}

	void PhysicalSky::OnD3D11Ready(IDXGIAdapter*, ID3D11Device* a_device)
	{
		if (!a_device)
			return;

		winrt::com_ptr<ID3D11DeviceContext> context;
		a_device->GetImmediateContext(context.put());
		const float clearColor[4]{ 0.0f, 0.0f, 0.0f, 1.0f };

		const auto create2D = [&](std::unique_ptr<buffer::Texture2D>& a_tex, std::uint32_t a_w, std::uint32_t a_h, std::string_view a_name) {
			const D3D11_TEXTURE2D_DESC desc{
				.Width = a_w,
				.Height = a_h,
				.MipLevels = 1,
				.ArraySize = 1,
				.Format = DXGI_FORMAT_R16G16B16A16_FLOAT,
				.SampleDesc = { 1, 0 },
				.Usage = D3D11_USAGE_DEFAULT,
				.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
			};
			a_tex = std::make_unique<buffer::Texture2D>(desc);
			a_tex->CreateSRV();
			a_tex->CreateUAV();
			a_tex->SetName(std::string(a_name), std::string(a_name) + ".SRV", std::string(a_name) + ".UAV");
			if (context)
				context->ClearUnorderedAccessViewFloat(a_tex->uav.get(), clearColor);
		};

		create2D(_transmittanceLUT, kTransmittanceW, kTransmittanceH, "PhysicalSky/TransmittanceLUT");
		create2D(_multiScatLUT, kMultiScatSize, kMultiScatSize, "PhysicalSky/MultiScatLUT");
		create2D(_skyViewLUT, kSkyViewW, kSkyViewH, "PhysicalSky/SkyViewLUT");
		create2D(_horizonRingLUT, kHorizonRingW, 1, "PhysicalSky/HorizonRingLUT");

		const D3D11_TEXTURE3D_DESC apDesc{
			.Width = kApSize,
			.Height = kApSize,
			.Depth = kApSize,
			.MipLevels = 1,
			.Format = DXGI_FORMAT_R16G16B16A16_FLOAT,
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		_aerialPerspectiveLUT = std::make_unique<buffer::Texture3D>(a_device, apDesc, true);
		_aerialPerspectiveLUT->SetName("PhysicalSky/AerialPerspectiveLUT");
		if (context)
			context->ClearUnorderedAccessViewFloat(_aerialPerspectiveLUT->uav.get(), clearColor);

		constexpr const wchar_t* kShaderPath = L"Data\\Shaders\\FO4\\PhysicalSky\\PhysicalSkyLUTs.cs.hlsl";
		_transmittanceCS = util::RequireComputeShader("PhysicalSky/Transmittance.CS", kShaderPath, { { "PASS_ID", "0" }, { "FO4CS_SUBSTRATE", "1" } });
		_multiScatCS = util::RequireComputeShader("PhysicalSky/MultiScat.CS", kShaderPath, { { "PASS_ID", "1" }, { "FO4CS_SUBSTRATE", "1" } });
		_skyViewCS = util::RequireComputeShader("PhysicalSky/SkyView.CS", kShaderPath, { { "PASS_ID", "2" }, { "FO4CS_SUBSTRATE", "1" } });
		_aerialPerspectiveCS = util::RequireComputeShader("PhysicalSky/AerialPerspective.CS", kShaderPath, { { "PASS_ID", "3" }, { "FO4CS_SUBSTRATE", "1" } });
		_horizonRingCS = util::RequireComputeShader("PhysicalSky/HorizonRing.CS", kShaderPath, { { "PASS_ID", "4" }, { "FO4CS_SUBSTRATE", "1" } });

		_staticLutsDirty = true;
		_hasStaticParams = false;
		_resourcesReady.store(true, std::memory_order_release);
		L->info("PhysicalSky GPU LUTs and compute shaders ready.");
	}

	bool PhysicalSky::ValidateInjectionPrerequisites(std::string& a_error)
	{
		if (!_resourcesReady.load(std::memory_order_acquire)) {
			a_error = "PhysicalSky LUTs or compute shaders are unavailable";
			return false;
		}
		return RequireSharedData(a_error, "b6 carries no PhysicalSky settings");
	}

	const PhysicalSky::FrameState& PhysicalSky::EvaluateFrame()
	{
		const auto* graphics = engine::GetGraphicsState();
		const auto frame = graphics ? graphics->frameCount : UINT32_MAX;
		if (frame != UINT32_MAX && frame == _frame.frame)
			return _frame;

		const Settings evaluated = _weather.EvaluateCurrentWeather(_settings);
		const bool sceneDisabled = evaluated.DisableInLoadingScreen && render::GetFrameState().mainOrLoading;
		const bool active = IsEnabled() && evaluated.EnablePhysicalSky && !sceneDisabled && !engine::IsInterior() && !engine::IsSkyHidden();

		DirectX::XMFLOAT3 sunDir{ 0.0f, 0.0f, 1.0f };
		float sx = 0.0f, sy = 0.0f, sz = 1.0f;
		if (engine::TryGetSunDiscDirectionWS(sx, sy, sz)) {
			sunDir = NormalizeOrDefault({ sx, sy, sz }, { 0.0f, 0.0f, 1.0f });
		} else if (engine::TryGetSunDirectionWS(sx, sy, sz)) {
			sunDir = NormalizeOrDefault({ -sx, -sy, -sz }, { 0.0f, 0.0f, 1.0f });
		}

		DirectX::XMFLOAT3 sunCol{ 1.0f, 1.0f, 1.0f };
		if (!engine::TryGetSunLightColor(sunCol)) {
			sunCol = { 1.0f, 1.0f, 1.0f };
		}
		// Keep sky radiance smooth during lightning flashes or bright weather spikes.
		sunCol.x = (std::max)(sunCol.x, 0.0f);
		sunCol.y = (std::max)(sunCol.y, 0.0f);
		sunCol.z = (std::max)(sunCol.z, 0.0f);
		const float sunLuma = Luma709(sunCol);
		if (sunLuma > kMaxSunInputLuminance) {
			const float clampScale = kMaxSunInputLuminance / sunLuma;
			sunCol.x *= clampScale;
			sunCol.y *= clampScale;
			sunCol.z *= clampScale;
		}
		// Smoothly fade sun radiance below horizon while preserving rich golden twilight glow at low elevation.
		const float sunDayFade = std::clamp((sunDir.z + 0.14f) / 0.22f, 0.0f, 1.0f);
		const float lowSunT = 1.0f - std::clamp(sunDir.z, 0.0f, 1.0f);
		const float twilightBoost = 1.0f + kTwilightRadiometricBoost * (lowSunT * lowSunT * lowSunT);
		const float sunScale = kBaseSunRadiometricScale * twilightBoost * evaluated.SkyBrightness * sunDayFade;
		sunCol = { sunCol.x * sunScale, sunCol.y * sunScale, sunCol.z * sunScale };

		DirectX::XMFLOAT3 masserDir{ 0.0f, 0.0f, -1.0f };
		DirectX::XMFLOAT3 masserCol{ 0.0f, 0.0f, 0.0f };
		if (const auto* sky = RE::Sky::GetSingleton()) {
			if (sky->masser && sky->masser->root) {
				const auto dir = engine::moon::GetDirection(*sky->masser);
				masserDir = NormalizeOrDefault({ dir.x, dir.y, dir.z }, { 0.0f, 0.0f, -1.0f });
				const auto lightCol = engine::moon::GetLightColor(*sky, sky->masser, engine::moon::kMasserBaseColor).GetColor();
				const float mScale = kBaseMoonRadiometricScale * evaluated.MoonBrightness;
				masserCol = {
					std::pow((std::max)(lightCol.x, 0.0f), 2.2f) * mScale,
					std::pow((std::max)(lightCol.y, 0.0f), 2.2f) * mScale,
					std::pow((std::max)(lightCol.z, 0.0f), 2.2f) * mScale
				};
			}
		}

		float camZ = 0.0f;
		if (const auto camera = engine::GetCapturedWorldCameraRecord(frame)) {
			camZ = camera->PosAdjust.z;
		}
		const float zCameraPlanet = kPlanetRadiusKm + (std::max)(camZ * kGameUnitToKm, 0.002f);

		_frame.frame = frame;
		_frame.settings = evaluated;
		_frame.sceneDisabled = sceneDisabled;
		_frame.active = active;
		_frame.sunDir = sunDir;
		_frame.sunColor = sunCol;
		_frame.masserDir = masserDir;
		_frame.masserColor = masserCol;
		_frame.zCameraPlanet = zCameraPlanet;
		return _frame;
	}

	void PhysicalSky::WriteSharedData(render::SharedFeatureDataCB& a_feature, render::FO4SharedDataCB&)
	{
		const auto& f = EvaluateFrame();
		const auto& s = f.settings;

		const float rScale = s.RayleighScale;
		const float mScale = s.MieScale;
		const float oScale = s.OzoneScale;
		const float gScale = s.GroundAlbedoScale;

		const StaticMediumParams medium{
			.rayleighScatter = { 0.005802f * rScale, 0.013558f * rScale, 0.033100f * rScale },
			.rayleighFalloff = 8.0f,
			.aerosolScatter = { 0.003996f * mScale, 0.003996f * mScale, 0.003996f * mScale },
			.aerosolFalloff = 1.2f,
			.aerosolAbsorption = { 0.000444f * mScale, 0.000444f * mScale, 0.000444f * mScale },
			.aerosolPhaseG = std::clamp(s.MieAnisotropy, 0.0f, 0.95f),
			.ozoneAbsorption = { 0.000650f * oScale, 0.001881f * oScale, 0.000085f * oScale },
			.ozoneAltitude = 25.0f,
			.groundAlbedo = { 0.25f * gScale, 0.22f * gScale, 0.18f * gScale },
			.ozoneThickness = 15.0f,
			.rPlanet = kPlanetRadiusKm,
			.rAtmosphere = kAtmosphereRadiusKm
		};

		if (!_hasStaticParams || std::memcmp(&medium, &_lastStaticParams, sizeof(StaticMediumParams)) != 0) {
			_lastStaticParams = medium;
			_hasStaticParams = true;
			_staticLutsDirty = true;
		}

		const auto* graphics = engine::GetGraphicsState();
		const float fw = graphics && graphics->screenWidth > 0 ? static_cast<float>(graphics->screenWidth) : 1920.0f;
		const float fh = graphics && graphics->screenHeight > 0 ? static_cast<float>(graphics->screenHeight) : 1080.0f;
		const float sunAngular = kSunAngularRadiusRad * s.SunDiskScale;

		auto& out = a_feature.physSkyData;
		out = {};
		out.texDim = { static_cast<float>(kSkyViewW), static_cast<float>(kSkyViewH) };
		out.rcpTexDim = { 1.0f / static_cast<float>(kSkyViewW), 1.0f / static_cast<float>(kSkyViewH) };
		out.frameDim = { fw, fh };
		out.rcpFrameDim = { 1.0f / fw, 1.0f / fh };
		out.zCameraPlanet = f.zCameraPlanet;
		out.sunDir = f.sunDir;
		out.sunlightColor = f.sunColor;
		out.trMix = s.VanillaFogReduction;
		out.masserDir = f.masserDir;
		out.apLumMix = s.AerialPerspectiveIntensity;
		out.masserColor = f.masserColor;
		out.apTrMix = s.AerialPerspectiveTransmittance;
		out.secundaDir = { 0.0f, 0.0f, -1.0f };
		out.sunDiskCos = std::cos(sunAngular);
		out.secundaColor = { 0.0f, 0.0f, 0.0f };
		out.enabled = f.active ? 1u : 0u;
		out.vanillaMix = s.VanillaSkyMix;
		out.zBottom = 0.0f;
		out.rPlanet = kPlanetRadiusKm;
		out.rAtmosphere = kAtmosphereRadiusKm;
		out.groundAlbedo = medium.groundAlbedo;
		out.aerosolFalloff = medium.aerosolFalloff;
		out.aerosolPhaseG = medium.aerosolPhaseG;
		out.aerosolScatter = medium.aerosolScatter;
		out.aerosolAbsorption = medium.aerosolAbsorption;
		out.rayleighFalloff = medium.rayleighFalloff;
		out.rayleighScatter = medium.rayleighScatter;
		out.ozoneAltitude = medium.ozoneAltitude;
		out.ozoneThickness = medium.ozoneThickness;
		out.ozoneAbsorption = medium.ozoneAbsorption;
		out.enableVanillaClouds = 1u;
		out.enableVolumetricClouds = 0u;
		out.diskAngularRadius = { sunAngular, kMoonAngularRadiusRad, 0.0f, 0.0f };
		out.dirLightDisc = { s.SkyBrightness, s.SunDiskIntensity, s.NightSkyBrightness, s.HorizonHaze };
	}

	void PhysicalSky::Prepass()
	{
		if (!_resourcesReady.load(std::memory_order_acquire))
			return;
		const auto& f = EvaluateFrame();
		if (!f.active)
			return;

		auto* rendererData = RE::BSGraphics::GetRendererData();
		auto* context = rendererData ? reinterpret_cast<ID3D11DeviceContext*>(rendererData->context) : nullptr;
		ID3D11SamplerState* linearSamp = render::GetLinearClampSampler();
		if (!context || !linearSamp)
			return;

		render::ScopedComputeSharedDataBinding substrate(context);
		if (!substrate.IsActive())
			return;
		render::annotation::ScopedEvent event("PhysicalSky::UpdateLUTs");

		ID3D11ShaderResourceView* const nullSRVs[2]{ nullptr, nullptr };
		ID3D11UnorderedAccessView* const nullUAV[1]{ nullptr };
		ID3D11SamplerState* const nullSamp[1]{ nullptr };

		context->CSSetSamplers(0, 1, &linearSamp);

		// Static LUTs rebuild only on startup or when medium parameters change.
		if (_staticLutsDirty) {
			context->CSSetShader(_transmittanceCS.get(), nullptr, 0);
			ID3D11UnorderedAccessView* trUav = _transmittanceLUT->uav.get();
			context->CSSetUnorderedAccessViews(0, 1, &trUav, nullptr);
			context->Dispatch((kTransmittanceW + 7) / 8, (kTransmittanceH + 7) / 8, 1);
			context->CSSetUnorderedAccessViews(0, 1, nullUAV, nullptr);

			ID3D11ShaderResourceView* trSrv = _transmittanceLUT->srv.get();
			context->CSSetShader(_multiScatCS.get(), nullptr, 0);
			context->CSSetShaderResources(0, 1, &trSrv);
			ID3D11UnorderedAccessView* msUav = _multiScatLUT->uav.get();
			context->CSSetUnorderedAccessViews(0, 1, &msUav, nullptr);
			context->Dispatch((kMultiScatSize + 7) / 8, (kMultiScatSize + 7) / 8, 1);
			context->CSSetUnorderedAccessViews(0, 1, nullUAV, nullptr);
			context->CSSetShaderResources(0, 1, nullSRVs);

			_staticLutsDirty = false;
			_staticLutRebuilds.fetch_add(1, std::memory_order_relaxed);
		}

		// Per-frame SkyView LUT (192x108).
		const std::array<ID3D11ShaderResourceView*, 2> skySrvs{
			_transmittanceLUT->srv.get(),
			_multiScatLUT->srv.get()
		};
		context->CSSetShader(_skyViewCS.get(), nullptr, 0);
		context->CSSetShaderResources(0, 2, skySrvs.data());
		ID3D11UnorderedAccessView* svUav = _skyViewLUT->uav.get();
		context->CSSetUnorderedAccessViews(0, 1, &svUav, nullptr);
		context->Dispatch((kSkyViewW + 7) / 8, (kSkyViewH + 7) / 8, 1);
		context->CSSetUnorderedAccessViews(0, 1, nullUAV, nullptr);

		// Per-frame Aerial Perspective LUT (32x32x32).
		context->CSSetShader(_aerialPerspectiveCS.get(), nullptr, 0);
		ID3D11UnorderedAccessView* apUav = _aerialPerspectiveLUT->uav.get();
		context->CSSetUnorderedAccessViews(0, 1, &apUav, nullptr);
		context->Dispatch((kApSize + 7) / 8, (kApSize + 7) / 8, 1);
		context->CSSetUnorderedAccessViews(0, 1, nullUAV, nullptr);
		context->CSSetShaderResources(0, 2, nullSRVs);

		// Per-frame Horizon Ring LUT (256x1).
		ID3D11ShaderResourceView* svSrv = _skyViewLUT->srv.get();
		context->CSSetShader(_horizonRingCS.get(), nullptr, 0);
		context->CSSetShaderResources(0, 1, &svSrv);
		ID3D11UnorderedAccessView* hrUav = _horizonRingLUT->uav.get();
		context->CSSetUnorderedAccessViews(0, 1, &hrUav, nullptr);
		context->Dispatch((kHorizonRingW + 63) / 64, 1, 1);
		context->CSSetUnorderedAccessViews(0, 1, nullUAV, nullptr);
		context->CSSetShaderResources(0, 1, nullSRVs);

		context->CSSetSamplers(0, 1, nullSamp);
		context->CSSetShader(nullptr, nullptr, 0);
		_frameDispatches.fetch_add(1, std::memory_order_relaxed);
	}

	void PhysicalSky::BindConsumer(ID3D11DeviceContext* a_context)
	{
		if (!a_context || !_resourcesReady.load(std::memory_order_acquire))
			return;
		const std::array<ID3D11ShaderResourceView*, render::kPhysicalSkyLutSlot.count> views{
			_transmittanceLUT->srv.get(),
			_skyViewLUT->srv.get(),
			_aerialPerspectiveLUT->srv.get(),
			_horizonRingLUT->srv.get()
		};
		engine::BindInjectionShaderResources(
			a_context,
			render::kPhysicalSkyLutSlot.first,
			render::kPhysicalSkyLutSlot.count,
			views.data());
	}

	void PhysicalSky::DrawSettings()
	{
		settings::SettingsEdit edit{ *this };
		const auto field = edit.Bind(_live);
		field(&Settings::SkyBrightness, { .format = "%.2f" });
		field(&Settings::VanillaSkyMix, { .format = "%.2f" });
		field(&Settings::AerialPerspectiveIntensity, { .format = "%.2f" });
		field(&Settings::AerialPerspectiveTransmittance, { .format = "%.2f" });
		field(&Settings::VanillaFogReduction, { .format = "%.2f" });
		field(&Settings::RayleighScale, { .format = "%.2f" });
		field(&Settings::MieScale, { .format = "%.2f" });
		field(&Settings::MieAnisotropy, { .format = "%.2f" });
		field(&Settings::OzoneScale, { .format = "%.2f" });
		field(&Settings::SunDiskIntensity, { .format = "%.2f" });
		field(&Settings::SunDiskScale, { .format = "%.2f" });
		field(&Settings::MoonBrightness, { .format = "%.2f" });
		field(&Settings::NightSkyBrightness, { .format = "%.2f" });
		field(&Settings::GroundAlbedoScale, { .format = "%.2f" });
		field(&Settings::HorizonHaze, { .format = "%.2f" });
		field(&Settings::DisableInLoadingScreen);
	}

	void PhysicalSky::DrawDebug()
	{
		const float radToDeg = 180.0f / std::numbers::pi_v<float>;
		const float sunElev = std::asin(std::clamp(_frame.sunDir.z, -1.0f, 1.0f)) * radToDeg;
		const float moonElev = std::asin(std::clamp(_frame.masserDir.z, -1.0f, 1.0f)) * radToDeg;
		dmui::ui::Text("Active: %s (sceneDisabled: %s)", _frame.active ? "true" : "false", _frame.sceneDisabled ? "true" : "false");
		dmui::ui::Text("Sun elev: %.2f deg | Moon elev: %.2f deg", static_cast<double>(sunElev), static_cast<double>(moonElev));
		dmui::ui::Text("Sun radiance: (%.2f, %.2f, %.2f)",
			static_cast<double>(_frame.sunColor.x), static_cast<double>(_frame.sunColor.y), static_cast<double>(_frame.sunColor.z));
		dmui::ui::Text("Camera alt: %.1f m", static_cast<double>((_frame.zCameraPlanet - kPlanetRadiusKm) * 1000.0f));
		dmui::ui::Text("Static LUT rebuilds: %llu | Frame dispatches: %llu",
			static_cast<unsigned long long>(_staticLutRebuilds.load(std::memory_order_relaxed)),
			static_cast<unsigned long long>(_frameDispatches.load(std::memory_order_relaxed)));
	}
}
