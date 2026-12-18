// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef FO4_TONEMAPPER_HLSLI
#define FO4_TONEMAPPER_HLSLI

#include "FO4/Tonemapper/GT7ToneMapping.hlsli"
#include "FO4/Tonemapper/OpenDRT.hlsli"
#include "FO4/Tonemapper/RenoDXOperators.hlsli"

cbuffer TonemapperCB : register(b3)
{
	uint TM_Mode;
	float TM_ExposureScale;
	float TM_Contrast;
	float TM_Saturation;

	float TM_AgxPower;
	float TM_AgxSat;
	float TM_OpenDrtContrast;
	float TM_OpenDrtFlare;

	uint TM_HdrActive;
	float TM_PaperWhiteNits;
	float TM_PeakNits;
	uint TM_Enabled;

	float TM_FrostbiteRolloffStart;
	float TM_FrostbiteSatBoost;
	float TM_FrostbiteHueCorrect;
	float TM_ReinhardWhitePoint;
};

namespace Tonemapper
{
	static const uint kVanillaHable = 0;
	static const uint kAgXMinimal = 1;
	static const uint kGT7 = 2;
	static const uint kOpenDRT = 3;
	static const uint kPBRNeutral = 4;
	static const uint kNeutwo = 5;
	static const uint kACESFitted = 6;
	static const uint kACESRenoDX = 7;
	static const uint kFrostbite = 8;
	static const uint kUchimura = 9;
	static const uint kLottes = 10;
	static const uint kUncharted2 = 11;
	static const uint kHejlBurgessDawson = 12;
	static const uint kDayInsomniac = 13;
	static const uint kMelon = 14;
	static const uint kKajiya = 15;
	static const uint kHermiteSpline = 16;
	static const uint kReinhardExtended = 17;

	float3 BT709ToBT2020_Local(float3 c)
	{
		return mul(RenoDXTM::BT709_TO_BT2020_MAT, c);
	}

	float3 BT2020ToBT709_Local(float3 c)
	{
		return mul(RenoDXTM::BT2020_TO_BT709_MAT, c);
	}

	// AgX Minimal by Troy Sobotka & bwrensch (6th-order polynomial + CDL + 2.2 EOTF back to linear).
	float3 AgxContrastApprox6(float3 x)
	{
		float3 x2 = x * x;
		float3 x4 = x2 * x2;
		return -17.86 * x4 * x2 * x + 78.01 * x4 * x2 - 126.7 * x4 * x + 92.06 * x4 -
		       28.72 * x2 * x + 4.361 * x2 - 0.1718 * x + 0.002857;
	}

	float3 ApplyAgXMinimal(float3 val, float power, float sat)
	{
		static const float3x3 agxMat = transpose(float3x3(
			0.842479062253094, 0.0423282422610123, 0.0423756549057051,
			0.0784335999999992, 0.878468636469772, 0.0784336,
			0.0792237451477643, 0.0791661274605434, 0.879142973793104));
		static const float3x3 agxMatInv = transpose(float3x3(
			1.19687900512017, -0.0528968517574562, -0.0529716355144438,
			-0.0980208811401368, 1.15190312990417, -0.0980434501171241,
			-0.0990297440797205, -0.0989611768448433, 1.15107367264116));

		static const float minEv = -12.47393;
		static const float maxEv = 4.026069;

		val = mul(agxMat, max(val, 1e-6));
		val = clamp(log2(max(val, 1e-6)), minEv, maxEv);
		val = (val - minEv) / (maxEv - minEv);
		val = AgxContrastApprox6(val);

		val = pow(max(val, 0.0), power);
		float luma = dot(val, float3(0.2126, 0.7152, 0.0722));
		val = luma + sat * (val - luma);

		val = mul(agxMatInv, val);
		return pow(saturate(val), 2.2);
	}

	// Khronos PBR Neutral Tone Mapper (Apache-2.0, https://github.com/KhronosGroup/ToneMapping).
	float3 ApplyPBRNeutral(float3 color)
	{
		const float startCompression = 0.8 - 0.04;
		const float desaturation = 0.15;

		float x = min(color.r, min(color.g, color.b));
		float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
		color -= offset;

		float peak = max(color.r, max(color.g, color.b));
		if (peak < startCompression)
			return max(color, 0.0);

		const float d = 1.0 - startCompression;
		float newPeak = 1.0 - d * d / (peak + d - startCompression);
		color *= newPeak / peak;

		float g = 1.0 - 1.0 / (desaturation * (peak - newPeak) + 1.0);
		return max(lerp(color, newPeak.xxx, g), 0.0);
	}

	// Stephen Hill ACES Fitted (RRT+ODT rational approximation, MIT, https://github.com/TheRealMJP/BakingLab).
	float3 ApplyACESFitted(float3 color)
	{
		static const float3x3 acesInputMat = float3x3(
			0.59719, 0.35458, 0.04823,
			0.07600, 0.90834, 0.01566,
			0.02840, 0.13383, 0.83777);
		static const float3x3 acesOutputMat = float3x3(
			1.60475, -0.53108, -0.07367,
			-0.10208, 1.10813, -0.00605,
			-0.00327, -0.07276, 1.07602);

		float3 v = mul(acesInputMat, color);
		float3 a = v * (v + 0.0245786) - 0.000090537;
		float3 b = v * (0.983729 * v + 0.4329510) + 0.238081;
		return saturate(mul(acesOutputMat, a / b));
	}

	// Uchimura / Gran Turismo Sport curve (CEDEC 2017, Hajime Uchimura).
	float3 ApplyUchimura(float3 val, float peak, bool hdr)
	{
		const float P = peak;
		const float a = 1.0;
		const float m = 0.22;
		const float l = 0.4;
		const float c = 1.33;
		const float b = 0.0;

		float l0 = ((P - m) * l) / a;
		float S0 = m + l0;
		float S1 = m + a * l0;
		float C2 = (a * P) / max(P - S1, 1e-6);
		float CP = -C2 / max(P, 1e-6);

		float3 x = max(val, 0.0);
		float3 w0 = 1.0 - smoothstep(0.0, m, x);
		float3 w2 = step(m + l0, x);
		float3 w1 = 1.0 - w0 - w2;

		float3 T = m * pow(max(x / m, 0.0), c) + b;
		float3 L = m + a * (x - m);
		float3 S = P - (P - S1) * exp(CP * (x - S0));

		float3 outColor = T * w0 + L * w1 + S * w2;
		return hdr ? clamp(outColor, 0.0, P) : saturate(outColor);
	}

	// Timothy Lottes Filmic / AMD curve (GDC 2016).
	float3 ApplyLottes(float3 val, float peak, bool hdr)
	{
		const float a = 1.6;
		const float d = 0.977;
		const float maxHDR = 8.0;
		const float midIn = 0.18;
		const float midOut = 0.267;
		const float peakOutput = peak;

		float maxPowA = pow(maxHDR, a);
		float midPowA = pow(midIn, a);
		float maxPowAD = pow(maxHDR, a * d);
		float midPowAD = pow(midIn, a * d);
		float denom = max((maxPowAD - midPowAD) * midOut * peakOutput, 1e-6);

		float b = (maxPowA * midOut - midPowA * peakOutput) / denom;
		float c = (maxPowAD * midPowA * peakOutput - maxPowA * midPowAD * midOut) / denom;

		float3 x = max(val, 0.0);
		float3 outColor = pow(x, a) / max(pow(x, a * d) * b + c, 1e-6);
		return hdr ? clamp(outColor, 0.0, peakOutput) : saturate(outColor);
	}

	// Standard Uncharted 2 / John Hable filmic curve (W=11.2, E=0.02).
	float3 HableStandardPartial(float3 x)
	{
		const float A = 0.15;
		const float B = 0.50;
		const float C = 0.10;
		const float D = 0.20;
		const float E = 0.02;
		const float F = 0.30;
		return ((x * (A * x + C * B) + D * E) / (x * (A * x + B) + D * F)) - E / F;
	}

	float3 ApplyUncharted2(float3 val)
	{
		const float exposureBias = 2.0;
		const float W = 11.2;
		float3 curr = HableStandardPartial(max(val, 0.0) * exposureBias);
		float whiteScale = 1.0 / HableStandardPartial(float3(W, W, W)).x;
		return saturate(curr * whiteScale);
	}

	// Hejl & Burgess-Dawson filmic curve (linear output via 2.2 power).
	float3 ApplyHejlBurgessDawson(float3 val)
	{
		float3 x = max(0.0, val - 0.004);
		float3 v = (x * (6.2 * x + 0.5)) / (x * (6.2 * x + 1.7) + 0.06);
		return pow(saturate(v), 2.2);
	}

	// Mike Day / Insomniac piecewise hyperbolic filmic curve.
	float DayCurveChannel(float x, float k)
	{
		const float b = 0.0;
		const float w = 2.0;
		const float c = 0.3;
		const float s = 0.8;
		const float t = 0.7;

		if (x < c) {
			return k * (1.0 - t) * (x - b) / max(c - (1.0 - t) * b - t * x, 1e-6);
		} else {
			return (1.0 - k) * (x - c) / max(s * x + (1.0 - s) * w - c, 1e-6) + k;
		}
	}

	float3 ApplyDayInsomniac(float3 val)
	{
		const float b = 0.0;
		const float w = 2.0;
		const float c = 0.3;
		const float s = 0.8;
		const float t = 0.7;

		float k = (1.0 - t) * (c - b) / ((1.0 - s) * (w - c) + (1.0 - t) * (c - b));
		float3 x = max(val, 0.0);
		return saturate(float3(
			DayCurveChannel(x.r, k),
			DayCurveChannel(x.g, k),
			DayCurveChannel(x.b, k)));
	}

	// Melon Tonemapper (GPL-3.0, https://github.com/ltmx/Melon-Tonemapper).
	float3 MelonHueShift(float3 c)
	{
		float a = max(c.x, c.y);
		return float3(a, max(a, c.z), c.z);
	}

	float3 ApplyMelon(float3 color)
	{
		color = pow(max(color, 0.0), float3(1.56, 1.56, 1.56));
		color = color / (color + 0.84);

		float factor = max(color.r, max(color.g, color.b)) * 0.15;
		factor = factor / (factor + 1.0);
		factor *= factor;

		color = lerp(color, MelonHueShift(color), factor);
		color = lerp(color, float3(1.0, 1.0, 1.0), factor);
		return saturate(color);
	}

	// Kajiya Tonemapper (MIT, Copyright (c) 2019 Embark Studios, https://github.com/EmbarkStudios/kajiya).
	float3 KajiyaCurve3(float3 v)
	{
		return 1.0 - exp(-max(v, 0.0));
	}

	float3 RgbToYCbCr_BT709(float3 c)
	{
		float y = dot(c, float3(0.2126, 0.7152, 0.0722));
		float cb = (c.b - y) / 1.8556;
		float cr = (c.r - y) / 1.5748;
		return float3(y, cb, cr);
	}

	float3 ApplyKajiya(float3 col)
	{
		col = max(col, 0.0);
		float3 ycbcr = RgbToYCbCr_BT709(col);

		float bt = 1.0 - exp(-length(ycbcr.yz) * 2.4);
		float desat = max((bt - 0.7) * 0.8, 0.0);
		desat = desat * desat;

		float3 desatCol = lerp(col, ycbcr.xxx, desat);
		float tmLuma = 1.0 - exp(-max(ycbcr.x, 0.0));
		float3 tm0 = col * max(tmLuma / max(dot(col, float3(0.2126, 0.7152, 0.0722)), 1e-5), 0.0);
		float3 tm1 = KajiyaCurve3(desatCol);
		return max(lerp(tm0, tm1, bt * bt) * 0.97, 0.0);
	}

	// Reinhard Extended (luminance-preserving, Reinhard et al. 2002).
	float3 ApplyReinhardExtended(float3 val, float whitePoint)
	{
		float3 c = max(val, 0.0);
		float wp = max(whitePoint, 0.5);
		float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
		float lumaOut = luma * (1.0 + luma / (wp * wp)) / (1.0 + luma);
		return saturate(c * (lumaOut / max(luma, 1e-6)));
	}

	OpenDRTConfig DefaultOpenDRTConfig(float contrast, float flare)
	{
		OpenDRTConfig c;
		c.input_color_space = 0;
		c.output_encoding = 0;
		c.clamp = 1;
		c.tn_su = 1;
		c.tn_Lp = 100.0;
		c.tn_gb = 0.13;
		c.pt_hdr = 0.5;
		c.tn_Lg = 10.0;
		c.tn_con = contrast;
		c.tn_sh = 0.5;
		c.tn_toe = 0.003;
		c.tn_off = flare;
		c.tn_hcon_enable = 0;
		c.tn_hcon = 0.0;
		c.tn_hcon_pv = 1.0;
		c.tn_hcon_st = 4.0;
		c.tn_lcon_enable = 0;
		c.tn_lcon = 0.0;
		c.tn_lcon_w = 0.5;
		c.cwp = 2;
		c.cwp_lm = 0.25;
		c.rs_sa = 0.35;
		c.rs_rw = 0.25;
		c.rs_bw = 0.55;
		c.pt_enable = 1;
		c.pt_lml = 0.25;
		c.pt_lml_r = 0.5;
		c.pt_lml_g = 0.0;
		c.pt_lml_b = 0.1;
		c.pt_lmh = 0.25;
		c.pt_lmh_r = 0.5;
		c.pt_lmh_b = 0.0;
		c.ptl_enable = 1;
		c.ptl_c = 0.06;
		c.ptl_m = 0.08;
		c.ptl_y = 0.06;
		c.ptm_enable = 1;
		c.ptm_low = 0.4;
		c.ptm_low_rng = 0.25;
		c.ptm_low_st = 0.5;
		c.ptm_high = -0.8;
		c.ptm_high_rng = 0.35;
		c.ptm_high_st = 0.4;
		c.brl_enable = 1;
		c.brl = 0.0;
		c.brl_r = -2.5;
		c.brl_g = -1.5;
		c.brl_b = -1.5;
		c.brl_rng = 0.5;
		c.brl_st = 0.35;
		c.brlp_enable = 1;
		c.brlp = -0.5;
		c.brlp_r = -1.25;
		c.brlp_g = -1.25;
		c.brlp_b = -0.25;
		c.hc_enable = 1;
		c.hc_r = 1.0;
		c.hc_r_rng = 0.3;
		c.hs_rgb_enable = 1;
		c.hs_r = 0.6;
		c.hs_r_rng = 0.6;
		c.hs_g = 0.35;
		c.hs_g_rng = 1.0;
		c.hs_b = 0.66;
		c.hs_b_rng = 1.0;
		c.hs_cmy_enable = 1;
		c.hs_c = 0.25;
		c.hs_c_rng = 1.0;
		c.hs_m = 0.0;
		c.hs_m_rng = 1.0;
		c.hs_y = 0.0;
		c.hs_y_rng = 1.0;
		return c;
	}

	float3 ApplyExposure(float3 exposed)
	{
		return TM_Enabled != 0 ? (exposed * TM_ExposureScale) : exposed;
	}

	float3 ApplyPostControls(float3 color)
	{
		color = max(color, 0.0);
		if (abs(TM_Contrast - 1.0) > 1e-4) {
			static const float kMidGray = 0.18;
			float3 safeC = max(color, 1e-6);
			color = (color > 0.0) ? (pow(safeC / kMidGray, TM_Contrast) * kMidGray) : 0.0;
		}
		if (abs(TM_Saturation - 1.0) > 1e-4) {
			float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
			color = max(lerp(luma.xxx, color, TM_Saturation), 0.0);
		}
		return color;
	}

	// Returns toned linear Rec.709 color. Sets skipDisplayMap=true when an HDR-native operator already mapped to peak.
	// Note: TM_ExposureScale is already applied to `exposed` by ApplyExposure() before vanilla curve evaluation.
	float3 Apply(float3 exposed, float3 vanillaToned, bool hdr, out bool skipDisplayMap)
	{
		skipDisplayMap = false;
		if (TM_Enabled == 0) {
			return vanillaToned;
		}

		float3 x = max(exposed, 0.0);
		float peakRatio = max(TM_PeakNits / max(TM_PaperWhiteNits, 1.0), 1.0);
		float peak = hdr ? peakRatio : 1.0;
		float3 outColor = vanillaToned;

		// Per-operator baseline multipliers calibrated to match Fallout 4 Vanilla (Hable) mid-tones at 0.0 EV.
		[branch] switch (TM_Mode)
		{
		case kVanillaHable:
			outColor = vanillaToned;
			break;
		case kAgXMinimal:
			outColor = ApplyAgXMinimal(x * 0.72, TM_AgxPower, TM_AgxSat);
			break;
		case kGT7:
			{
				float3 gtIn = x * 1.52;
				if (hdr) {
					float3 mapped = GT7ToneMappingHDR(gtIn * (TM_PaperWhiteNits / REFERENCE_LUMINANCE), TM_PeakNits);
					outColor = mapped / max(TM_PaperWhiteNits / REFERENCE_LUMINANCE, 1e-4);
					skipDisplayMap = true;
				} else {
					outColor = GT7ToneMappingSDR(gtIn);
				}
			}
			break;
		case kOpenDRT:
			{
				OpenDRTConfig cfg = DefaultOpenDRTConfig(TM_OpenDrtContrast, TM_OpenDrtFlare);
				float3 mapped = OpenDRTTransform(x, cfg, hdr, TM_PaperWhiteNits, TM_PeakNits);
				if (hdr) {
					outColor = BT2020ToBT709_Local(mapped);
					skipDisplayMap = true;
				} else {
					outColor = mapped;
				}
			}
			break;
		case kPBRNeutral:
			outColor = ApplyPBRNeutral(x * 0.68);
			break;
		case kNeutwo:
			{
				float3 nwIn = x * 0.62;
				float clipPoint = max(100.0, peak);
				if (hdr) {
					outColor = BT2020ToBT709_Local(RenoDXTM::NeutwoBT2020(BT709ToBT2020_Local(nwIn), peak, clipPoint));
					skipDisplayMap = true;
				} else {
					outColor = RenoDXTM::NeutwoBT709(nwIn, 1.0, clipPoint);
				}
			}
			break;
		case kACESFitted:
			outColor = ApplyACESFitted(x * 0.85);
			break;
		case kACESRenoDX:
			{
				float3 acIn = x * 0.89;
				if (hdr) {
					outColor = BT2020ToBT709_Local(RenoDXTM::ACESBT2020(BT709ToBT2020_Local(acIn), 0.0001, TM_PeakNits, TM_PaperWhiteNits));
					skipDisplayMap = true;
				} else {
					outColor = RenoDXTM::ACESSDRBT709(acIn, 0.02);
				}
			}
			break;
		case kFrostbite:
			{
				float3 fbIn = x * 0.64;
				float rolloff = min(TM_FrostbiteRolloffStart, peak);
				if (hdr) {
					outColor = BT2020ToBT709_Local(RenoDXTM::FrostbiteBT2020(BT709ToBT2020_Local(fbIn), peak, rolloff, TM_FrostbiteSatBoost, TM_FrostbiteHueCorrect));
					skipDisplayMap = true;
				} else {
					outColor = RenoDXTM::FrostbiteBT709(fbIn, 1.0, rolloff, TM_FrostbiteSatBoost, TM_FrostbiteHueCorrect);
				}
			}
			break;
		case kUchimura:
			outColor = ApplyUchimura(x * 0.59, peak, hdr);
			if (hdr)
				skipDisplayMap = true;
			break;
		case kLottes:
			outColor = ApplyLottes(x * 0.40, peak, hdr);
			if (hdr)
				skipDisplayMap = true;
			break;
		case kUncharted2:
			outColor = ApplyUncharted2(x * 1.00);
			break;
		case kHejlBurgessDawson:
			outColor = ApplyHejlBurgessDawson(x * 0.52);
			break;
		case kDayInsomniac:
			outColor = ApplyDayInsomniac(x * 0.74);
			break;
		case kMelon:
			outColor = ApplyMelon(x * 1.09);
			break;
		case kKajiya:
			outColor = ApplyKajiya(x * 0.77);
			break;
		case kHermiteSpline:
			{
				float3 hsIn = x * 0.77;
				float whiteClip = max(100.0, peak);
				if (hdr) {
					outColor = BT2020ToBT709_Local(RenoDXTM::HermiteSplineBT2020(BT709ToBT2020_Local(hsIn), peak, whiteClip));
					skipDisplayMap = true;
				} else {
					outColor = RenoDXTM::HermiteSplineBT709(hsIn, 1.0, whiteClip);
				}
			}
			break;
		case kReinhardExtended:
			outColor = ApplyReinhardExtended(x * 0.80, TM_ReinhardWhitePoint);
			break;
		default:
			outColor = vanillaToned;
			break;
		}

		return ApplyPostControls(outColor);
	}
}

#endif  // FO4_TONEMAPPER_HLSLI
