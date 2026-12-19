// SPDX-License-Identifier: GPL-3.0-or-later
#include "VolumetricClouds.h"

#include "Log.h"
#include "Menu/SettingsEdit.h"
#include "PhysicalSky.h"
#include "Render/Annotation.h"
#include "Render/Engine.h"
#include "Render/FeatureShaderBindings.h"
#include "Render/FrameState.h"
#include "Render/RenderExtents.h"
#include "Render/RenderHooks.h"
#include "Render/RendererContext.h"
#include "Render/ShaderInjection.h"
#include "Render/SharedData.h"
#include "Render/SubstrateSlots.h"
#include "Utils/CSUtil.h"
#include "World/Sky.h"

#include "RE/B/BSTimer.h"
#include "RE/T/TES.h"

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
		auto* L = cs::log::Get("cs.feature.volumetricclouds");

		constexpr std::uint32_t kBaseNoiseSize = 128;
		constexpr std::uint32_t kDetailNoiseSize = 64;
		constexpr std::uint32_t kNdfSize = 512;
		constexpr std::uint32_t kShadowW = 128;
		constexpr std::uint32_t kShadowH = 128;
		constexpr std::uint32_t kShadowD = 32;
		constexpr std::uint32_t kCubeSize = 64;

		constexpr float kShadowHalfExtentKm = 12.0f;
		constexpr float kShadowCellKm = (kShadowHalfExtentKm * 2.0f) / static_cast<float>(kShadowW);
		constexpr float kGameUnitToKm = 1.0f / 70000.0f;

		// 4-phase 2x2 Bayer permutation (High quality) and 16-phase 4x4 (Performance).
		constexpr std::array<std::array<std::uint32_t, 2>, 4> kPhaseOrder2x2{ {
			{ 0, 0 }, { 1, 1 }, { 1, 0 }, { 0, 1 }
		} };
		constexpr std::array<std::array<std::uint32_t, 2>, 16> kPhaseOrder{ {
			{ 0, 0 }, { 2, 2 }, { 2, 0 }, { 0, 2 },
			{ 1, 1 }, { 3, 3 }, { 3, 1 }, { 1, 3 },
			{ 1, 0 }, { 3, 2 }, { 3, 0 }, { 1, 2 },
			{ 0, 1 }, { 2, 3 }, { 2, 1 }, { 0, 3 }
		} };

		cs::AutoRegister<VolumetricClouds> g_autoRegisterVolumetricClouds;
	}

	VolumetricClouds* VolumetricClouds::GetSingleton()
	{
		static VolumetricClouds instance;
		return &instance;
	}

	bool VolumetricClouds::Configure(const toml::table& a_config, std::string& a_error)
	{
		return _live.Configure(a_config, a_error) && _weather.Configure(a_config.get("weather"), a_error);
	}

	void VolumetricClouds::Load()
	{
		if (!engine::RegisterFeatureShaderBindings(*this, [this](engine::ShaderReplacementRegistration& registration) {
				registration.bind = [this](ID3D11DeviceContext* a_context) { BindConsumer(a_context); };
				registration.bindWhileDisabled = true;
			})) {
			FailLoad("VolumetricClouds shader contribution registration failed.");
			return;
		}
		if (!engine::RegisterPostDeferredPrePass(*this, [this]() { RenderPostPrePass(); }, engine::HookPriority::Default)) {
			FailLoad("VolumetricClouds PostDeferredPrePass hook registration failed.");
			return;
		}
		L->info("VolumetricClouds registered (SRV slots t{}-t{}).",
			render::kVolumetricCloudsSlot.first,
			render::kVolumetricCloudsSlot.first + render::kVolumetricCloudsSlot.count - 1);
	}

	void VolumetricClouds::OnD3D11Ready(IDXGIAdapter*, ID3D11Device* a_device)
	{
		if (!a_device)
			return;

		winrt::com_ptr<ID3D11DeviceContext> context;
		a_device->GetImmediateContext(context.put());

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
			L->error("Failed to create VolumetricClouds wrap sampler.");
			return;
		}

		_cloudCB.Create("VolumetricClouds/CloudCB");

		const D3D11_TEXTURE3D_DESC baseNoiseDesc{
			.Width = kBaseNoiseSize,
			.Height = kBaseNoiseSize,
			.Depth = kBaseNoiseSize,
			.MipLevels = 1,
			.Format = DXGI_FORMAT_R8G8B8A8_UNORM,
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		_baseNoiseTex = std::make_unique<buffer::Texture3D>(a_device, baseNoiseDesc, true);
		_baseNoiseTex->SetName("VolumetricClouds/BaseNoise128");

		const D3D11_TEXTURE3D_DESC detailNoiseDesc{
			.Width = kDetailNoiseSize,
			.Height = kDetailNoiseSize,
			.Depth = kDetailNoiseSize,
			.MipLevels = 1,
			.Format = DXGI_FORMAT_R8G8B8A8_UNORM,
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		_detailNoiseTex = std::make_unique<buffer::Texture3D>(a_device, detailNoiseDesc, true);
		_detailNoiseTex->SetName("VolumetricClouds/DetailNoise64");

		const auto create2D = [&](std::unique_ptr<buffer::Texture2D>& a_tex, std::uint32_t a_w, std::uint32_t a_h, DXGI_FORMAT a_fmt, std::string_view a_name) {
			const D3D11_TEXTURE2D_DESC desc{
				.Width = a_w,
				.Height = a_h,
				.MipLevels = 1,
				.ArraySize = 1,
				.Format = a_fmt,
				.SampleDesc = { 1, 0 },
				.Usage = D3D11_USAGE_DEFAULT,
				.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
			};
			a_tex = std::make_unique<buffer::Texture2D>(desc);
			a_tex->CreateSRV();
			a_tex->CreateUAV();
			a_tex->SetName(std::string(a_name), std::string(a_name) + ".SRV", std::string(a_name) + ".UAV");
		};

		create2D(_ndfMapTex, kNdfSize, kNdfSize, DXGI_FORMAT_R16G16B16A16_FLOAT, "VolumetricClouds/NDF512");
		create2D(_upperMapTex, kNdfSize, kNdfSize, DXGI_FORMAT_R8G8B8A8_UNORM, "VolumetricClouds/Upper512");

		const D3D11_TEXTURE3D_DESC shadowDesc{
			.Width = kShadowW,
			.Height = kShadowH,
			.Depth = kShadowD,
			.MipLevels = 1,
			.Format = DXGI_FORMAT_R8_UNORM,
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS
		};
		_shadowVolumeTex = std::make_unique<buffer::Texture3D>(a_device, shadowDesc, true);
		_shadowVolumeTex->SetName("VolumetricClouds/ShadowVolume");
		if (context) {
			const float unshadowed[4]{ 1.0f, 1.0f, 1.0f, 1.0f };
			context->ClearUnorderedAccessViewFloat(_shadowVolumeTex->uav.get(), unshadowed);
		}

		// 64x64x6 cubemap supporting both TextureCube SRV reads and Texture2DArray UAV writes.
		const D3D11_TEXTURE2D_DESC cubeDesc{
			.Width = kCubeSize,
			.Height = kCubeSize,
			.MipLevels = 1,
			.ArraySize = 6,
			.Format = DXGI_FORMAT_R16G16B16A16_FLOAT,
			.SampleDesc = { 1, 0 },
			.Usage = D3D11_USAGE_DEFAULT,
			.BindFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS,
			.MiscFlags = D3D11_RESOURCE_MISC_TEXTURECUBE
		};
		if (FAILED(a_device->CreateTexture2D(&cubeDesc, nullptr, _cloudCubeTex.put()))) {
			L->error("Failed to create VolumetricClouds cubemap texture.");
			return;
		}
		const D3D11_SHADER_RESOURCE_VIEW_DESC cubeSrvDesc{
			.Format = cubeDesc.Format,
			.ViewDimension = D3D11_SRV_DIMENSION_TEXTURECUBE,
			.TextureCube = { .MostDetailedMip = 0, .MipLevels = 1 }
		};
		const D3D11_UNORDERED_ACCESS_VIEW_DESC cubeUavDesc{
			.Format = cubeDesc.Format,
			.ViewDimension = D3D11_UAV_DIMENSION_TEXTURE2DARRAY,
			.Texture2DArray = { .MipSlice = 0, .FirstArraySlice = 0, .ArraySize = 6 }
		};
		if (FAILED(a_device->CreateShaderResourceView(_cloudCubeTex.get(), &cubeSrvDesc, _cloudCubeSRV.put())) ||
			FAILED(a_device->CreateUnorderedAccessView(_cloudCubeTex.get(), &cubeUavDesc, _cloudCubeUAV.put()))) {
			L->error("Failed to create VolumetricClouds cubemap views.");
			return;
		}
		render::annotation::SetName(_cloudCubeTex.get(), "VolumetricClouds/Cube64");
		if (context) {
			const float clearSky[4]{ 0.0f, 0.0f, 0.0f, 1.0f };
			context->ClearUnorderedAccessViewFloat(_cloudCubeUAV.get(), clearSky);
		}

		constexpr const wchar_t* kNoisePath = L"Data\\Shaders\\FO4\\VolumetricClouds\\VolumetricCloudsNoise.cs.hlsl";
		_noiseBaseCS = util::RequireComputeShader("VolumetricClouds/NoiseBase.CS", kNoisePath, { { "PASS_ID", "0" }, { "FO4CS_SUBSTRATE", "1" } });
		_noiseDetailCS = util::RequireComputeShader("VolumetricClouds/NoiseDetail.CS", kNoisePath, { { "PASS_ID", "1" }, { "FO4CS_SUBSTRATE", "1" } });
		_ndfCS = util::RequireComputeShader("VolumetricClouds/NDF.CS", kNoisePath, { { "PASS_ID", "2" }, { "FO4CS_SUBSTRATE", "1" } });
		_upperMapCS = util::RequireComputeShader("VolumetricClouds/UpperMap.CS", kNoisePath, { { "PASS_ID", "3" }, { "FO4CS_SUBSTRATE", "1" } });

		constexpr const wchar_t* kCloudPath = L"Data\\Shaders\\FO4\\VolumetricClouds\\VolumetricClouds.cs.hlsl";
		_shadowVolCS = util::RequireComputeShader("VolumetricClouds/ShadowVolume.CS", kCloudPath, { { "PASS_ID", "0" }, { "FO4CS_SUBSTRATE", "1" } });
		_traceCS = util::RequireComputeShader("VolumetricClouds/Trace.CS", kCloudPath, { { "PASS_ID", "1" }, { "FO4CS_SUBSTRATE", "1" } });
		_reconCS = util::RequireComputeShader("VolumetricClouds/Recon.CS", kCloudPath, { { "PASS_ID", "2" }, { "FO4CS_SUBSTRATE", "1" } });
		_cubeCS = util::RequireComputeShader("VolumetricClouds/Cube.CS", kCloudPath, { { "PASS_ID", "3" }, { "FO4CS_SUBSTRATE", "1" } });

		_noiseBaked = false;
		_ndfDirty = true;
		_historyValid = false;
		_cubeValid = false;
		_resourcesReady.store(true, std::memory_order_release);
		L->info("VolumetricClouds GPU resources and 8 compute shaders ready (zero external DDS assets).");
	}

	bool VolumetricClouds::ValidateInjectionPrerequisites(std::string& a_error)
	{
		if (!_resourcesReady.load(std::memory_order_acquire)) {
			a_error = "VolumetricClouds resources or compute shaders are unavailable";
			return false;
		}
		return RequireSharedData(a_error, "b6 carries no VolumetricClouds settings");
	}

	bool VolumetricClouds::EnsureScreenBuffers(std::uint32_t a_width, std::uint32_t a_height, std::uint32_t a_stride)
	{
		if (a_width == 0 || a_height == 0 || a_stride == 0)
			return false;
		if (_renderW == a_width && _renderH == a_height && _traceStride == a_stride && _traceColor && _historyColor[0])
			return false;

		const std::uint32_t traceW = (a_width + a_stride - 1u) / a_stride;
		const std::uint32_t traceH = (a_height + a_stride - 1u) / a_stride;
		constexpr UINT kFlags = D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_UNORDERED_ACCESS;

		const bool sizeChanged = (_renderW != a_width || _renderH != a_height || !_historyColor[0]);
		_traceColor = buffer::CreateRenderSizeTexture(traceW, traceH, DXGI_FORMAT_R16G16B16A16_FLOAT, kFlags, "VolumetricClouds/TraceColor");
		_traceDepth = buffer::CreateRenderSizeTexture(traceW, traceH, DXGI_FORMAT_R16_FLOAT, kFlags, "VolumetricClouds/TraceDepth");
		if (sizeChanged) {
			_historyColor[0] = buffer::CreateRenderSizeTexture(a_width, a_height, DXGI_FORMAT_R16G16B16A16_FLOAT, kFlags, "VolumetricClouds/HistoryColor0");
			_historyColor[1] = buffer::CreateRenderSizeTexture(a_width, a_height, DXGI_FORMAT_R16G16B16A16_FLOAT, kFlags, "VolumetricClouds/HistoryColor1");
			_historyDepth[0] = buffer::CreateRenderSizeTexture(a_width, a_height, DXGI_FORMAT_R16_FLOAT, kFlags, "VolumetricClouds/HistoryDepth0");
			_historyDepth[1] = buffer::CreateRenderSizeTexture(a_width, a_height, DXGI_FORMAT_R16_FLOAT, kFlags, "VolumetricClouds/HistoryDepth1");

			auto* rendererData = RE::BSGraphics::GetRendererData();
			auto* context = rendererData ? reinterpret_cast<ID3D11DeviceContext*>(rendererData->context) : nullptr;
			if (context) {
				const float clearSky[4]{ 0.0f, 0.0f, 0.0f, 1.0f };
				const float zero[4]{};
				context->ClearUnorderedAccessViewFloat(_historyColor[0]->uav.get(), clearSky);
				context->ClearUnorderedAccessViewFloat(_historyColor[1]->uav.get(), clearSky);
				context->ClearUnorderedAccessViewFloat(_historyDepth[0]->uav.get(), zero);
				context->ClearUnorderedAccessViewFloat(_historyDepth[1]->uav.get(), zero);
			}
		}

		_renderW = a_width;
		_renderH = a_height;
		_traceStride = a_stride;
		_historyValid = false;
		return true;
	}

	const VolumetricClouds::FrameState& VolumetricClouds::EvaluateFrame()
	{
		const auto* graphics = engine::GetGraphicsState();
		const auto frame = graphics ? graphics->frameCount : UINT32_MAX;
		if (frame != UINT32_MAX && frame == _frame.frame)
			return _frame;

		const Settings evaluated = _weather.EvaluateCurrentWeather(_settings);
		const bool sceneDisabled = evaluated.DisableInLoadingScreen && render::GetFrameState().mainOrLoading;
		const bool active = IsEnabled() && evaluated.EnableVolumetricClouds && !sceneDisabled && !engine::IsInterior() && !engine::IsSkyHidden();

		DirectX::XMFLOAT3 camPos{};
		auto camera = engine::GetCapturedWorldCameraRecord(frame);
		if (!camera)
			camera = engine::GetCapturedWorldCameraRecord(std::nullopt);
		if (camera)
			camPos = engine::CameraWorldOrigin(*camera);
		const float camKmX = camPos.x * kGameUnitToKm;
		const float camKmY = camPos.y * kGameUnitToKm;
		const float snapX = std::floor(camKmX / kShadowCellKm) * kShadowCellKm;
		const float snapY = std::floor(camKmY / kShadowCellKm) * kShadowCellKm;

		_frame.frame = frame;
		_frame.settings = evaluated;
		_frame.sceneDisabled = sceneDisabled;
		_frame.active = active;
		_frame.camPosAdjust = camPos;
		_frame.shadowCenterKmX = snapX;
		_frame.shadowCenterKmY = snapY;
		return _frame;
	}

	void VolumetricClouds::WriteSharedData(render::SharedFeatureDataCB& a_feature, render::FO4SharedDataCB&)
	{
		const auto& f = EvaluateFrame();
		const auto& s = f.settings;

		// Preserve PhysicalSky fields in b6::physSkyData; only update volumetric cloud fields.
		auto& out = a_feature.physSkyData;
		out.enableVolumetricClouds = f.active ? 1u : 0u;
		out.enableVanillaClouds = (f.active && s.HideVanillaClouds) ? 0u : 1u;
		out.shadowVolumeRange = kShadowHalfExtentKm * 2.0f;
		out.lowestCloudAltitude = s.LowBaseAltitudeKm;
		out.highestCloudAltitude = s.LowBaseAltitudeKm + s.LowThicknessKm;
		out.volCloudLowBottom = s.LowBaseAltitudeKm;
		out.volCloudLowThickness = s.LowThicknessKm;
		out.cloudShadowRemapRange = { s.ShadowStrength, kShadowHalfExtentKm };
		out.volCloudScatter = { f.shadowCenterKmX, f.shadowCenterKmY, s.ShadowStrength };
	}

	void VolumetricClouds::RenderPostPrePass()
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

		ID3D11SamplerState* linearClamp = render::GetLinearClampSampler();
		if (!linearClamp || !_linearWrapSampler)
			return;

		const auto res = render::GetRenderResolution();
		const auto* graphics = engine::GetGraphicsState();
		const std::uint32_t fullW = res.render.width > 0 ? res.render.width : (graphics ? graphics->screenWidth : 0u);
		const std::uint32_t fullH = res.render.height > 0 ? res.render.height : (graphics ? graphics->screenHeight : 0u);
		if (fullW == 0 || fullH == 0)
			return;

		const auto& s = f.settings;
		const std::uint32_t stride = (s.Quality >= 1) ? 2u : 4u;
		const std::uint32_t lowSteps = (stride == 2u) ? 96u : 64u;

		const bool resized = EnsureScreenBuffers(fullW, fullH, stride);
		const std::uint32_t traceW = (fullW + stride - 1u) / stride;
		const std::uint32_t traceH = (fullH + stride - 1u) / stride;

		const NdfParams ndf{ s.Coverage, s.CloudType, s.MidCoverage, s.CirrusCoverage };
		if (std::abs(ndf.coverage - _lastNdf.coverage) > 1e-4f ||
			std::abs(ndf.cloudType - _lastNdf.cloudType) > 1e-4f ||
			std::abs(ndf.midCoverage - _lastNdf.midCoverage) > 1e-4f ||
			std::abs(ndf.cirrusCoverage - _lastNdf.cirrusCoverage) > 1e-4f) {
			_lastNdf = ndf;
			_ndfDirty = true;
		}

		// Refresh camera world origin in post-prepass so shadow center & history delta always match this frame's camera.
		DirectX::XMFLOAT3 camPos = f.camPosAdjust;
		auto camera = engine::GetCapturedWorldCameraRecord(f.frame);
		if (!camera)
			camera = engine::GetCapturedWorldCameraRecord(std::nullopt);
		if (camera)
			camPos = engine::CameraWorldOrigin(*camera);
		const float shadowCenterKmX = std::floor((camPos.x * kGameUnitToKm) / kShadowCellKm) * kShadowCellKm;
		const float shadowCenterKmY = std::floor((camPos.y * kGameUnitToKm) / kShadowCellKm) * kShadowCellKm;
		_frame.camPosAdjust = camPos;
		_frame.shadowCenterKmX = shadowCenterKmX;
		_frame.shadowCenterKmY = shadowCenterKmY;

		// Advance double-precision wind advection only while world time is running.
		const auto frameState = render::GetFrameState();
		const bool frozen = frameState.paused || frameState.worldFrozen;
		const auto* timer = RE::BSTimer::GetSingleton();
		const double dt = (!frozen && timer) ? std::clamp(static_cast<double>(timer->realTimeDelta), 0.0, 0.25) : 0.0;
		const double windRad = static_cast<double>(s.WindDirectionDeg) * (std::numbers::pi_v<double> / 180.0);
		const double windKmPerSec = static_cast<double>(s.WindSpeed) * 0.001;
		_windOffsetKmX += std::cos(windRad) * windKmPerSec * dt;
		_windOffsetKmY += std::sin(windRad) * windKmPerSec * dt;

		const float windDeltaKmX = static_cast<float>(_windOffsetKmX - _prevWindOffsetKmX);
		const float windDeltaKmY = static_cast<float>(_windOffsetKmY - _prevWindOffsetKmY);

		const auto* tes = RE::TES::GetSingleton();
		const void* worldSpace = tes ? tes->worldSpace : nullptr;
		const float dx = camPos.x - _prevCamPosAdjust.x;
		const float dy = camPos.y - _prevCamPosAdjust.y;
		const float dz = camPos.z - _prevCamPosAdjust.z;
		const float camJumpSq = dx * dx + dy * dy + dz * dz;
		const bool frameContinuous = (_lastValidFrame != UINT32_MAX) && (f.frame >= _lastValidFrame) && (f.frame - _lastValidFrame <= 2u);
		const bool resetHistory = !_historyValid || resized || !frameContinuous || worldSpace != _prevWorldSpace || camJumpSq > 4.0e6f;

		const auto* physSky = PhysicalSky::GetSingleton();
		const bool physSkyActive = physSky && physSky->IsActiveThisFrame() && physSky->GetTransmittanceSRV() && physSky->GetSkyViewSRV();
		const auto phase = (stride == 2u) ? kPhaseOrder2x2[_phaseIndex & 3u] : kPhaseOrder[_phaseIndex & 15u];
		const float windDirX = static_cast<float>(std::cos(windRad));
		const float windDirY = static_cast<float>(std::sin(windRad));

		const CloudCBParams cbParams{
			.coverage = s.Coverage,
			.cloudType = s.CloudType,
			.midCoverage = s.MidCoverage,
			.cirrusCoverage = s.CirrusCoverage,
			.densityScale = s.DensityScale,
			.detailErosion = s.DetailErosion,
			.cloudBrightness = s.CloudBrightness,
			.silverLining = s.SilverLining,
			.powderStrength = s.PowderStrength,
			.ambientStrength = s.AmbientStrength,
			.shadowStrength = s.ShadowStrength,
			.temporalBlend = s.TemporalBlend,
			.lowBaseKm = s.LowBaseAltitudeKm,
			.lowThicknessKm = s.LowThicknessKm,
			.windOffsetKmX = static_cast<float>(_windOffsetKmX),
			.windOffsetKmY = static_cast<float>(_windOffsetKmY),
			.windDeltaKmX = resetHistory ? 0.0f : windDeltaKmX,
			.windDeltaKmY = resetHistory ? 0.0f : windDeltaKmY,
			.shadowCenterKmX = shadowCenterKmX,
			.shadowCenterKmY = shadowCenterKmY,
			.fullW = fullW,
			.fullH = fullH,
			.traceW = traceW,
			.traceH = traceH,
			.phaseX = phase[0],
			.phaseY = phase[1],
			.resetHistory = resetHistory ? 1u : 0u,
			.physSkyActive = physSkyActive ? 1u : 0u,
			.prevCamDeltaX = resetHistory ? 0.0f : dx,
			.prevCamDeltaY = resetHistory ? 0.0f : dy,
			.prevCamDeltaZ = resetHistory ? 0.0f : dz,
			.shadowHalfExtentKm = kShadowHalfExtentKm,
			.frameCount = f.frame,
			.cubePhase = _cubeValid ? (_phaseIndex & 15u) : 16u,  // 16 = full initial fill
			.traceStride = stride,
			.lowSteps = lowSteps,
			.windDirX = windDirX,
			.windDirY = windDirY
		};

		ID3D11Buffer* cb = _cloudCB.Update(cbParams);
		if (!cb)
			return;

		render::ScopedComputeSharedDataBinding substrate(context);
		if (!substrate.IsActive())
			return;
		render::annotation::ScopedEvent event("VolumetricClouds::Dispatch");

		ID3D11SamplerState* const samplers[2]{ linearClamp, _linearWrapSampler.get() };
		ID3D11UnorderedAccessView* const nullUAVs[2]{ nullptr, nullptr };
		ID3D11ShaderResourceView* const nullSRVs[8]{};
		ID3D11Buffer* const nullCB[1]{ nullptr };
		ID3D11SamplerState* const nullSamps[2]{ nullptr, nullptr };

		context->CSSetConstantBuffers(1, 1, &cb);
		context->CSSetSamplers(0, 2, samplers);

		// One-time GPU 3D noise synthesis (zero disk DDS files).
		if (!_noiseBaked) {
			ID3D11UnorderedAccessView* baseUav = _baseNoiseTex->uav.get();
			context->CSSetShader(_noiseBaseCS.get(), nullptr, 0);
			context->CSSetUnorderedAccessViews(0, 1, &baseUav, nullptr);
			context->Dispatch(kBaseNoiseSize / 4u, kBaseNoiseSize / 4u, kBaseNoiseSize / 4u);
			context->CSSetUnorderedAccessViews(0, 1, nullUAVs, nullptr);

			ID3D11UnorderedAccessView* detailUav = _detailNoiseTex->uav.get();
			context->CSSetShader(_noiseDetailCS.get(), nullptr, 0);
			context->CSSetUnorderedAccessViews(0, 1, &detailUav, nullptr);
			context->Dispatch(kDetailNoiseSize / 4u, kDetailNoiseSize / 4u, kDetailNoiseSize / 4u);
			context->CSSetUnorderedAccessViews(0, 1, nullUAVs, nullptr);

			_noiseBaked = true;
			L->info("VolumetricClouds procedural 3D noise baked on GPU (128^3 + 64^3).");
		}

		// Rebuild procedural 2D NDF + Upper cloud maps only when coverage/type changes.
		if (_ndfDirty) {
			ID3D11UnorderedAccessView* ndfUav = _ndfMapTex->uav.get();
			context->CSSetShader(_ndfCS.get(), nullptr, 0);
			context->CSSetUnorderedAccessViews(0, 1, &ndfUav, nullptr);
			context->Dispatch(kNdfSize / 8u, kNdfSize / 8u, 1);
			context->CSSetUnorderedAccessViews(0, 1, nullUAVs, nullptr);

			ID3D11UnorderedAccessView* upperUav = _upperMapTex->uav.get();
			context->CSSetShader(_upperMapCS.get(), nullptr, 0);
			context->CSSetUnorderedAccessViews(0, 1, &upperUav, nullptr);
			context->Dispatch(kNdfSize / 8u, kNdfSize / 8u, 1);
			context->CSSetUnorderedAccessViews(0, 1, nullUAVs, nullptr);

			_ndfDirty = false;
			_ndfRebuilds.fetch_add(1, std::memory_order_relaxed);
		}

		// Bind shared cloud + PhysicalSky SRVs for passes 0..3:
		// t0=BaseNoise, t1=DetailNoise, t2=NDF, t3=UpperMap, t4=PhysSkyTr, t5=PhysSkySkyView
		const std::array<ID3D11ShaderResourceView*, 6> cloudSrvs{
			_baseNoiseTex->srv.get(),
			_detailNoiseTex->srv.get(),
			_ndfMapTex->srv.get(),
			_upperMapTex->srv.get(),
			physSkyActive ? physSky->GetTransmittanceSRV() : nullptr,
			physSkyActive ? physSky->GetSkyViewSRV() : nullptr
		};
		context->CSSetShaderResources(0, 6, cloudSrvs.data());

		// Pass 0: 3D Cloud Shadow Volume (128x128x32 R8_UNORM).
		ID3D11UnorderedAccessView* shadowUav = _shadowVolumeTex->uav.get();
		context->CSSetShader(_shadowVolCS.get(), nullptr, 0);
		context->CSSetUnorderedAccessViews(0, 1, &shadowUav, nullptr);
		context->Dispatch((kShadowW + 7u) / 8u, (kShadowH + 7u) / 8u, 1);
		context->CSSetUnorderedAccessViews(0, 1, nullUAVs, nullptr);

		// Pass 1: Sparse 16-phase 4x4 raymarch trace.
		std::array<ID3D11UnorderedAccessView*, 2> traceUavs{ _traceColor->uav.get(), _traceDepth->uav.get() };
		context->CSSetShader(_traceCS.get(), nullptr, 0);
		context->CSSetUnorderedAccessViews(0, 2, traceUavs.data(), nullptr);
		context->Dispatch((traceW + 7u) / 8u, (traceH + 7u) / 8u, 1);
		context->CSSetUnorderedAccessViews(0, 2, nullUAVs, nullptr);

		// Pass 2: Full-res temporal reconstruction (writes into next history slot).
		const std::uint32_t prevIdx = _currHistory;
		const std::uint32_t nextIdx = _currHistory ^ 1u;
		const std::array<ID3D11ShaderResourceView*, 4> reconSrvs{
			_traceColor->srv.get(),
			_traceDepth->srv.get(),
			_historyColor[prevIdx]->srv.get(),
			_historyDepth[prevIdx]->srv.get()
		};
		std::array<ID3D11UnorderedAccessView*, 2> reconUavs{ _historyColor[nextIdx]->uav.get(), _historyDepth[nextIdx]->uav.get() };
		context->CSSetShader(_reconCS.get(), nullptr, 0);
		context->CSSetShaderResources(6, 4, reconSrvs.data());
		context->CSSetUnorderedAccessViews(0, 2, reconUavs.data(), nullptr);
		context->Dispatch((fullW + 7u) / 8u, (fullH + 7u) / 8u, 1);
		context->CSSetUnorderedAccessViews(0, 2, nullUAVs, nullptr);
		context->CSSetShaderResources(6, 4, nullSRVs);

		// Pass 3: Amortized 64x64x6 temporal cloud cubemap (full fill on first frame, 16x16x6 steady-state).
		ID3D11UnorderedAccessView* cubeUav = _cloudCubeUAV.get();
		context->CSSetShader(_cubeCS.get(), nullptr, 0);
		context->CSSetUnorderedAccessViews(0, 1, &cubeUav, nullptr);
		const std::uint32_t cubeGroups = _cubeValid ? 2u : 8u;
		context->Dispatch(cubeGroups, cubeGroups, 6u);
		context->CSSetUnorderedAccessViews(0, 1, nullUAVs, nullptr);

		context->CSSetShaderResources(0, 6, nullSRVs);
		context->CSSetSamplers(0, 2, nullSamps);
		context->CSSetConstantBuffers(1, 1, nullCB);
		context->CSSetShader(nullptr, nullptr, 0);

		_currHistory = nextIdx;
		_prevCamPosAdjust = camPos;
		_prevWindOffsetKmX = _windOffsetKmX;
		_prevWindOffsetKmY = _windOffsetKmY;
		_prevWorldSpace = worldSpace;
		_lastValidFrame = f.frame;
		_historyValid = true;
		_cubeValid = true;
		++_phaseIndex;
		_frameDispatches.fetch_add(1, std::memory_order_relaxed);
	}

	void VolumetricClouds::BindConsumer(ID3D11DeviceContext* a_context)
	{
		if (!a_context || !_resourcesReady.load(std::memory_order_acquire))
			return;
		const std::array<ID3D11ShaderResourceView*, render::kVolumetricCloudsSlot.count> views{
			_historyColor[_currHistory] ? _historyColor[_currHistory]->srv.get() : nullptr,
			_historyDepth[_currHistory] ? _historyDepth[_currHistory]->srv.get() : nullptr,
			_cloudCubeSRV.get(),
			_shadowVolumeTex ? _shadowVolumeTex->srv.get() : nullptr
		};
		engine::BindInjectionShaderResources(
			a_context,
			render::kVolumetricCloudsSlot.first,
			render::kVolumetricCloudsSlot.count,
			views.data());
	}

	void VolumetricClouds::DrawSettings()
	{
		settings::SettingsEdit edit{ *this };
		const auto field = edit.Bind(_live);
		field(&Settings::HideVanillaClouds);
		field(&Settings::Quality);
		field(&Settings::Coverage, { .format = "%.2f" });
		field(&Settings::CloudType, { .format = "%.2f" });
		field(&Settings::MidCoverage, { .format = "%.2f" });
		field(&Settings::CirrusCoverage, { .format = "%.2f" });
		field(&Settings::DensityScale, { .format = "%.2f" });
		field(&Settings::DetailErosion, { .format = "%.2f" });
		field(&Settings::CloudBrightness, { .format = "%.2f" });
		field(&Settings::SilverLining, { .format = "%.2f" });
		field(&Settings::PowderStrength, { .format = "%.2f" });
		field(&Settings::AmbientStrength, { .format = "%.2f" });
		field(&Settings::ShadowStrength, { .format = "%.2f" });
		field(&Settings::WindSpeed, { .format = "%.1f m/s" });
		field(&Settings::WindDirectionDeg, { .format = "%.0f deg" });
		field(&Settings::LowBaseAltitudeKm, { .format = "%.2f km" });
		field(&Settings::LowThicknessKm, { .format = "%.2f km" });
		field(&Settings::TemporalBlend, { .format = "%.2f" });
		field(&Settings::DisableInLoadingScreen);
	}

	void VolumetricClouds::DrawDebug()
	{
		const std::uint32_t dispStride = _traceStride > 0u ? _traceStride : 2u;
		const std::uint32_t phaseMod = (dispStride == 2u) ? 3u : 15u;
		dmui::ui::Text("Active: %s | Render: %ux%u | Stride: %ux%u | Phase: %u/%u",
			_frame.active ? "true" : "false", _renderW, _renderH, dispStride, dispStride, _phaseIndex & phaseMod, phaseMod);
		dmui::ui::Text("Noise baked: %s | Cube valid: %s | History valid: %s",
			_noiseBaked ? "yes" : "no", _cubeValid ? "yes" : "no", _historyValid ? "yes" : "no");
		dmui::ui::Text("Wind offset: (%.2f, %.2f) km | Shadow snap: (%.2f, %.2f) km",
			_windOffsetKmX, _windOffsetKmY,
			static_cast<double>(_frame.shadowCenterKmX), static_cast<double>(_frame.shadowCenterKmY));
		dmui::ui::Text("NDF rebuilds: %llu | Frame dispatches: %llu",
			static_cast<unsigned long long>(_ndfRebuilds.load(std::memory_order_relaxed)),
			static_cast<unsigned long long>(_frameDispatches.load(std::memory_order_relaxed)));
	}
}
