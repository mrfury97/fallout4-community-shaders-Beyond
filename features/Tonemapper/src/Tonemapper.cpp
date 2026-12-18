#include "Tonemapper.h"

#include "HDRDisplay.h"
#include "Log.h"
#include "Menu/SettingsEdit.h"
#include "Render/FeatureShaderBindings.h"
#include "Render/ShaderInjection.h"
#include "Render/SharedDataLayout.h"

#include <d3d11.h>

#include <cmath>
#include <cstring>

namespace cs::features
{
	namespace
	{
		auto* L = cs::log::Get("cs.feature.tonemapper");
		constexpr UINT kTonemapperConstantSlot = 3;
		cs::AutoRegister<Tonemapper> g_autoRegisterTonemapper;
	}

	Tonemapper* Tonemapper::GetSingleton()
	{
		static Tonemapper instance;
		return &instance;
	}

	void Tonemapper::Load()
	{
		if (!cs::engine::RegisterFeatureShaderBindings(*this, [this](cs::engine::ShaderReplacementRegistration& registration) {
				if (registration.targetId == cs::engine::ShaderInjectionTarget::kImageSpace) {
					registration.bind = [this](ID3D11DeviceContext* a_context) { BindConstants(a_context); };
					registration.bindWhileDisabled = true;
				}
			})) {
			FailLoad("Tonemapper shader contribution registration failed.");
			return;
		}
		L->info("Tonemapper registered on ISHDR (mode={}, b{}).", static_cast<std::uint32_t>(_settings.mode), kTonemapperConstantSlot);
	}

	void Tonemapper::OnD3D11Ready(IDXGIAdapter*, ID3D11Device* a_device)
	{
		if (!a_device)
			return;
		D3D11_BUFFER_DESC desc{};
		desc.ByteWidth = sizeof(Constants);
		desc.Usage = D3D11_USAGE_DYNAMIC;
		desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
		desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
		if (SUCCEEDED(a_device->CreateBuffer(&desc, nullptr, _constants.put()))) {
			_ready.store(true, std::memory_order_release);
		} else {
			L->error("Failed to create Tonemapper constant buffer.");
		}
	}

	bool Tonemapper::ValidateInjectionPrerequisites(std::string& a_error)
	{
		if (!_ready.load(std::memory_order_acquire) || !_constants) {
			a_error = "Tonemapper constant buffer is unavailable";
			return false;
		}
		return true;
	}

	void Tonemapper::BindConstants(ID3D11DeviceContext* a_context)
	{
		if (!a_context || !_ready.load(std::memory_order_acquire) || !_constants)
			return;

		const auto* hdr = HDRDisplay::GetSingleton();
		const bool hdrActive = hdr && hdr->IsHdrActive();
		const auto hdrOut = hdr ? hdr->GetOutputSettings() : render::hdr::OutputSettings{};

		Constants cb{};
		cb.mode = static_cast<std::uint32_t>(_settings.mode);
		cb.exposureScale = std::exp2(_settings.exposureEV);
		cb.contrast = _settings.contrast;
		cb.saturation = _settings.saturation;
		cb.agxPower = _settings.agxPower;
		cb.agxSat = _settings.agxSat;
		cb.openDrtContrast = _settings.openDrtContrast;
		cb.openDrtFlare = _settings.openDrtFlare;
		cb.hdrActive = hdrActive ? 1u : 0u;
		cb.paperWhiteNits = static_cast<float>(hdrOut.paperWhite > 0 ? hdrOut.paperWhite : 203u);
		cb.peakNits = static_cast<float>(hdrOut.peakNits > 0 ? hdrOut.peakNits : 1000u);
		cb.enabled = IsEnabled() ? 1u : 0u;
		cb.frostbiteRolloffStart = _settings.frostbiteRolloffStart;
		cb.frostbiteSatBoost = _settings.frostbiteSatBoost;
		cb.frostbiteHueCorrect = _settings.frostbiteHueCorrect;
		cb.reinhardWhitePoint = _settings.reinhardWhitePoint;

		if (!_hasUploaded || std::memcmp(&cb, &_lastUploaded, sizeof(Constants)) != 0) {
			D3D11_MAPPED_SUBRESOURCE mapped{};
			if (SUCCEEDED(a_context->Map(_constants.get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped))) {
				std::memcpy(mapped.pData, &cb, sizeof(Constants));
				a_context->Unmap(_constants.get(), 0);
				_lastUploaded = cb;
				_hasUploaded = true;
			}
		}

		ID3D11Buffer* buf = _constants.get();
		cs::engine::BindInjectionConstantBuffers(a_context, kTonemapperConstantSlot, 1, &buf);
	}

	void Tonemapper::DrawSettings()
	{
		settings::SettingsEdit edit{ *this };
		const auto field = edit.Bind(_live);
		auto mode = static_cast<std::uint32_t>(field.Values().mode);
		constexpr auto kDefaultMode = static_cast<std::uint32_t>(Mode::kGT7);
		static const std::array<dmui::ChoiceOption<std::uint32_t>, 18> kOptions{ {
			{ static_cast<std::uint32_t>(Mode::kVanillaHable), "Vanilla (Hable)" },
			{ static_cast<std::uint32_t>(Mode::kAgXMinimal), "AgX Minimal" },
			{ static_cast<std::uint32_t>(Mode::kGT7), "GT7" },
			{ static_cast<std::uint32_t>(Mode::kOpenDRT), "OpenDRT" },
			{ static_cast<std::uint32_t>(Mode::kPBRNeutral), "Khronos PBR Neutral" },
			{ static_cast<std::uint32_t>(Mode::kNeutwo), "RenoDX Neutwo" },
			{ static_cast<std::uint32_t>(Mode::kACESFitted), "ACES Filmic (Fitted)" },
			{ static_cast<std::uint32_t>(Mode::kACESRenoDX), "ACES (RenoDX RRT+ODT)" },
			{ static_cast<std::uint32_t>(Mode::kFrostbite), "Frostbite" },
			{ static_cast<std::uint32_t>(Mode::kUchimura), "Uchimura (GT Sport)" },
			{ static_cast<std::uint32_t>(Mode::kLottes), "Lottes (AMD)" },
			{ static_cast<std::uint32_t>(Mode::kUncharted2), "Uncharted 2 (Hable)" },
			{ static_cast<std::uint32_t>(Mode::kHejlBurgessDawson), "Hejl-Burgess-Dawson" },
			{ static_cast<std::uint32_t>(Mode::kDayInsomniac), "Day (Insomniac)" },
			{ static_cast<std::uint32_t>(Mode::kMelon), "Melon" },
			{ static_cast<std::uint32_t>(Mode::kKajiya), "Kajiya" },
			{ static_cast<std::uint32_t>(Mode::kHermiteSpline), "Hermite Spline" },
			{ static_cast<std::uint32_t>(Mode::kReinhardExtended), "Reinhard Extended" },
		} };
		if (edit.Apply(ui::EditChoice(
				{ "mode", { .label = "Tonemapper", .help = "Tone mapping operator applied in ISHDR. Vanilla keeps Fallout 4's Hable curve." } },
				mode, kDefaultMode, std::span<const dmui::ChoiceOption<std::uint32_t>>{ kOptions }))) {
			field.Values().mode = static_cast<Mode>(mode);
		}
		field(&Settings::exposureEV, { .format = "%.2f EV" });
		field(&Settings::contrast, { .format = "%.2f" });
		field(&Settings::saturation, { .format = "%.2f" });
		if (field.Values().mode == Mode::kAgXMinimal) {
			field(&Settings::agxPower, { .format = "%.2f" });
			field(&Settings::agxSat, { .format = "%.2f" });
		} else if (field.Values().mode == Mode::kOpenDRT) {
			field(&Settings::openDrtContrast, { .format = "%.2f" });
			field(&Settings::openDrtFlare, { .format = "%.4f" });
		} else if (field.Values().mode == Mode::kFrostbite) {
			field(&Settings::frostbiteRolloffStart, { .format = "%.2f" });
			field(&Settings::frostbiteSatBoost, { .format = "%.2f" });
			field(&Settings::frostbiteHueCorrect, { .format = "%.2f" });
		} else if (field.Values().mode == Mode::kReinhardExtended) {
			field(&Settings::reinhardWhitePoint, { .format = "%.2f" });
		}
	}
}
