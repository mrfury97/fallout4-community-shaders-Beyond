// SPDX-License-Identifier: MIT
// Ported from RenoDX (https://github.com/clshortfuse/renodx) via Bottled-Shaders.
// Copyright (C) 2024-2026 Carlos Lopez (Neutwo, ACES, Frostbite) & Musa (Hermite Spline).
#ifndef FO4_RENODX_OPERATORS_HLSLI
#define FO4_RENODX_OPERATORS_HLSLI

namespace RenoDXTM
{
	static const float PI_VAL = 3.14159265359f;
	static const float FLT_MIN_SAFE = 1.175494351e-38f;

	static const float3x3 BT709_TO_XYZ_MAT = float3x3(
		0.4123907993f, 0.3575843394f, 0.1804807884f,
		0.2126390059f, 0.7151686788f, 0.0721923154f,
		0.0193308187f, 0.1191947798f, 0.9505321522f);

	static const float3x3 XYZ_TO_BT709_MAT = float3x3(
		3.2409699419f, -1.5373831776f, -0.4986107603f,
		-0.9692436363f, 1.8759675015f, 0.0415550574f,
		0.0556300797f, -0.2039769589f, 1.0569715142f);

	static const float3x3 BT2020_TO_XYZ_MAT = float3x3(
		0.6369580483f, 0.1446169036f, 0.1688809752f,
		0.2627002120f, 0.6779980715f, 0.0593017165f,
		0.0000000000f, 0.0280726930f, 1.0609850577f);

	static const float3x3 XYZ_TO_BT2020_MAT = float3x3(
		1.7166511880f, -0.3556707838f, -0.2533662814f,
		-0.6666843518f, 1.6164812366f, 0.0157685458f,
		0.0176398574f, -0.0427706133f, 0.9421031212f);

	static const float3x3 BT709_TO_BT2020_MAT = float3x3(
		0.6274039149f, 0.3292830288f, 0.0433130674f,
		0.0690972879f, 0.9195404053f, 0.0113623161f,
		0.0163914389f, 0.0880133063f, 0.8955952525f);

	static const float3x3 BT2020_TO_BT709_MAT = float3x3(
		1.6604909897f, -0.5876411199f, -0.0728498623f,
		-0.1245504767f, 1.1328998804f, -0.0083494224f,
		-0.0181507636f, -0.1005788967f, 1.1187297106f);

	static const float3x3 AP0_TO_XYZ_MAT = float3x3(
		0.9525523959f, 0.0000000000f, 0.0000936786f,
		0.3439664498f, 0.7281660966f, -0.0721325464f,
		0.0000000000f, 0.0000000000f, 1.0088251844f);

	static const float3x3 XYZ_TO_AP0_MAT = float3x3(
		1.0498110175f, 0.0000000000f, -0.0000974845f,
		-0.4959030231f, 1.3733130458f, 0.0982400361f,
		0.0000000000f, 0.0000000000f, 0.9912520182f);

	static const float3x3 AP1_TO_XYZ_MAT = float3x3(
		0.6624541811f, 0.1340042065f, 0.1561876870f,
		0.2722287168f, 0.6740817658f, 0.0536895174f,
		-0.0055746495f, 0.0040607335f, 1.0103391003f);

	static const float3x3 XYZ_TO_AP1_MAT = float3x3(
		1.6410233797f, -0.3248032942f, -0.2364246952f,
		-0.6636628587f, 1.6153315917f, 0.0167563477f,
		0.0117218943f, -0.0082844420f, 0.9883948585f);

	static const float3x3 AP0_TO_AP1_MAT = mul(XYZ_TO_AP1_MAT, AP0_TO_XYZ_MAT);
	static const float3x3 AP1_TO_AP0_MAT = mul(XYZ_TO_AP0_MAT, AP1_TO_XYZ_MAT);

	// With Bradford chromatic adaptation
	static const float3x3 BT709_TO_AP1_MAT = float3x3(
		0.6130974024f, 0.3395231462f, 0.0473794514f,
		0.0701937225f, 0.9163538791f, 0.0134523985f,
		0.0206155929f, 0.1095697729f, 0.8698146342f);

	static const float3x3 BT2020_TO_AP1_MAT = float3x3(
		0.9748949779f, 0.0195991086f, 0.0055059134f,
		0.0021795628f, 0.9955354689f, 0.0022849683f,
		0.0047972397f, 0.0245320166f, 0.9706707437f);

	static const float3x3 AP1_TO_BT709_MAT = float3x3(
		1.7050509927f, -0.6217921207f, -0.0832588720f,
		-0.1302564175f, 1.1408047366f, -0.0105483191f,
		-0.0240033568f, -0.1289689761f, 1.1529723329f);

	static const float3x3 AP1_TO_BT2020_MAT = float3x3(
		1.0258247477f, -0.0200531908f, -0.0057715568f,
		-0.0022343695f, 1.0045865019f, -0.0023521324f,
		-0.0050133515f, -0.0252900718f, 1.0303034233f);

	static const float3x3 XYZ_D65_TO_HUNT_POINTER_ESTEVEZ_LMS_MAT = float3x3(
		+0.4002f, 0.7076f, -0.0808f,
		-0.2263f, 1.1653f, +0.0457f,
		+0.0000f, 0.0000f, +0.9182f);

	static const float3x3 PLMS_TO_IPT_MAT = float3x3(
		0.4f, 0.4f, 0.2f,
		4.4550f, -4.8510f, 0.3960f,
		0.8056f, 0.3572f, -1.1628f);

	static const float3x3 CROSSTALK_MAT = float3x3(
		0.92f, 0.04f, 0.04f,
		0.04f, 0.92f, 0.04f,
		0.04f, 0.04f, 0.92f);

	static const float3x3 XYZ_TO_DOLBY_LMS_MAT = mul(XYZ_D65_TO_HUNT_POINTER_ESTEVEZ_LMS_MAT, CROSSTALK_MAT);

	static const float3x3 PLMS_TO_IPT_OPTIMIZED_MAT = float3x3(
		0.5f, 0.5f, 0.0f,
		PLMS_TO_IPT_MAT[1],
		PLMS_TO_IPT_MAT[2]);

	static const float ICTCP_ROT_RAD = 65.0f * PI_VAL / 180.0f;
	static const float3x3 IPT_ROTATION_MAT = float3x3(
		1.0f, 0.0f, 0.0f,
		0.0f, cos(ICTCP_ROT_RAD), -sin(ICTCP_ROT_RAD),
		0.0f, sin(ICTCP_ROT_RAD), cos(ICTCP_ROT_RAD));

	static const float3x3 IPT_SCALE_MAT = float3x3(
		1.0f, 1.0f, 1.0f,
		1.4f, 1.4f, 1.4f,
		1.0f, 1.0f, 1.0f);

	static const float3x3 PLMS_TO_ICTCP_MAT = mul(IPT_ROTATION_MAT, PLMS_TO_IPT_OPTIMIZED_MAT) * IPT_SCALE_MAT;

	float3x3 Invert3x3(float3x3 m)
	{
		float a = m[0][0], b = m[0][1], c = m[0][2];
		float d = m[1][0], e = m[1][1], f = m[1][2];
		float g = m[2][0], h = m[2][1], i = m[2][2];

		float A = (e * i - f * h);
		float B = -(d * i - f * g);
		float C = (d * h - e * g);
		float D = -(b * i - c * h);
		float E = (a * i - c * g);
		float F = -(a * h - b * g);
		float G = (b * f - c * e);
		float H = -(a * f - c * d);
		float I = (a * e - b * d);

		float det = a * A + b * B + c * C;
		float invDet = abs(det) > 1e-12f ? (1.0f / det) : 0.0f;
		return float3x3(
			A, D, G,
			B, E, H,
			C, F, I) * invDet;
	}

	float YFromBT709(float3 c) { return dot(c, BT709_TO_XYZ_MAT[1].rgb); }
	float YFromBT2020(float3 c) { return dot(c, BT2020_TO_XYZ_MAT[1].rgb); }

	float3 LuminanceCorrect(float3 color, float yIn, float yOut)
	{
		return yIn > 1e-6f ? color * (yOut / yIn) : 0.0f;
	}

	// Safe ST-2084 PQ encode/decode
	float3 PQEncode(float3 color, float scaling = 100.0f)
	{
		static const float M1 = 2610.0f / 16384.0f;
		static const float M2 = 128.0f * (2523.0f / 4096.0f);
		static const float C1 = 3424.0f / 4096.0f;
		static const float C2 = 32.0f * (2413.0f / 4096.0f);
		static const float C3 = 32.0f * (2392.0f / 4096.0f);

		float3 c = max(color * (scaling / 10000.0f), 0.0f);
		float3 yM1 = pow(c, M1);
		return pow(max((C1 + C2 * yM1) / (1.0f + C3 * yM1), 0.0f), M2);
	}

	float3 PQDecode(float3 color, float scaling = 100.0f)
	{
		static const float M1 = 2610.0f / 16384.0f;
		static const float M2 = 128.0f * (2523.0f / 4096.0f);
		static const float C1 = 3424.0f / 4096.0f;
		static const float C2 = 32.0f * (2413.0f / 4096.0f);
		static const float C3 = 32.0f * (2392.0f / 4096.0f);

		float3 eM12 = pow(max(color, 0.0f), 1.0f / M2);
		float3 outColor = pow(max(eM12 - C1, 0.0f) / max(C2 - C3 * eM12, 1e-6f), 1.0f / M1);
		return outColor * (10000.0f / scaling);
	}

	float3 BT709ToICtCp(float3 bt709Color, float scaling = 100.0f)
	{
		float3 lms = mul(mul(XYZ_TO_DOLBY_LMS_MAT, BT709_TO_XYZ_MAT), bt709Color);
		float3 plms = PQEncode(max(0.0f, lms), scaling);
		return mul(PLMS_TO_ICTCP_MAT, plms);
	}

	float3 ICtCpToBT709(float3 ictcpColor, float scaling = 100.0f)
	{
		float3 plms = mul(Invert3x3(PLMS_TO_ICTCP_MAT), ictcpColor);
		float3 lms = PQDecode(plms, scaling);
		return mul(
			mul(Invert3x3(BT709_TO_XYZ_MAT), Invert3x3(XYZ_TO_DOLBY_LMS_MAT)),
			lms);
	}

	float3 BT2020ToICtCp(float3 bt2020Color, float scaling = 100.0f)
	{
		float3 lms = mul(mul(XYZ_TO_DOLBY_LMS_MAT, BT2020_TO_XYZ_MAT), bt2020Color);
		float3 plms = PQEncode(max(0.0f, lms), scaling);
		return mul(PLMS_TO_ICTCP_MAT, plms);
	}

	float3 ICtCpToBT2020(float3 ictcpColor, float scaling = 100.0f)
	{
		float3 plms = mul(Invert3x3(PLMS_TO_ICTCP_MAT), ictcpColor);
		float3 lms = PQDecode(plms, scaling);
		return mul(
			mul(Invert3x3(BT2020_TO_XYZ_MAT), Invert3x3(XYZ_TO_DOLBY_LMS_MAT)),
			lms);
	}

	// =========================================================================
	// A. RenoDX Neutwo (MIT, Copyright (C) 2026 Carlos Lopez)
	// =========================================================================
	float NeutwoScalar(float x, float peak, float clip)
	{
		float p = peak;
		float c = clip;
		float cc = c * c;
		float pp = p * p;
		float xx = x * x;
		float numerator = c * p * x;
		float denomSq = max(mad(xx, (cc - pp), cc * pp), 1e-12f);
		return numerator * rsqrt(denomSq);
	}

	float3 NeutwoBT709(float3 color, float peak, float clip)
	{
		float y = YFromBT709(color);
		float newY = NeutwoScalar(y, peak, clip);
		float scale = y > 1e-6f ? (newY / y) : 1.0f;
		return color * scale;
	}

	float3 NeutwoBT2020(float3 color, float peak, float clip)
	{
		float y = YFromBT2020(color);
		float newY = NeutwoScalar(y, peak, clip);
		float scale = y > 1e-6f ? (newY / y) : 1.0f;
		return color * scale;
	}

	// =========================================================================
	// B. EA Frostbite Display Mapping (ICtCp hue-preserving rolloff)
	// =========================================================================
	float FrostbiteRangeCompress(float val, float threshold, float maxValue)
	{
		if (val < threshold) {
			return val;
		} else if (maxValue <= threshold) {
			return threshold;
		} else {
			float range = maxValue - threshold;
			return threshold + range * (1.0f - exp(-(val - threshold) / range));
		}
	}

	float3 FrostbiteRangeCompress3(float3 val, float threshold, float maxValue)
	{
		return float3(
			FrostbiteRangeCompress(val.x, threshold, maxValue),
			FrostbiteRangeCompress(val.y, threshold, maxValue),
			FrostbiteRangeCompress(val.z, threshold, maxValue));
	}

	float3 FrostbiteBT709(float3 col, float maxValue, float rolloffStart, float satBoost, float hueCorrect)
	{
		if (max(col.r, max(col.g, col.b)) <= 0.0f)
			return 0.0f;

		float3 ictcp = BT709ToICtCp(col);
		float saturationAmount = pow(max(smoothstep(1.0f, 0.3f, ictcp.x), 0.0f), 1.3f);
		col = ICtCpToBT709(ictcp * float3(1.0f, saturationAmount, saturationAmount));

		float maxCol = max(col.x, max(col.y, col.z));
		float mappedMax = FrostbiteRangeCompress(maxCol, rolloffStart, maxValue);
		float3 compressedHuePreserving = maxCol > 1e-6f ? (col * (mappedMax / maxCol)) : 0.0f;
		float3 perChannelCompressed = FrostbiteRangeCompress3(col, rolloffStart, maxValue);
		col = lerp(perChannelCompressed, compressedHuePreserving, hueCorrect);

		float3 ictcpMapped = BT709ToICtCp(col);
		float postCompressionSatBoost = satBoost * smoothstep(1.0f, 0.5f, ictcp.x);
		ictcpMapped.yz = lerp(ictcpMapped.yz, ictcp.yz * ictcpMapped.x / max(1e-3f, ictcp.x), postCompressionSatBoost);
		return ICtCpToBT709(ictcpMapped);
	}

	float3 FrostbiteBT2020(float3 col, float maxValue, float rolloffStart, float satBoost, float hueCorrect)
	{
		if (max(col.r, max(col.g, col.b)) <= 0.0f)
			return 0.0f;

		float3 ictcp = BT2020ToICtCp(col);
		float saturationAmount = pow(max(smoothstep(1.0f, 0.3f, ictcp.x), 0.0f), 1.3f);
		col = ICtCpToBT2020(ictcp * float3(1.0f, saturationAmount, saturationAmount));

		float maxCol = max(col.x, max(col.y, col.z));
		float mappedMax = FrostbiteRangeCompress(maxCol, rolloffStart, maxValue);
		float3 compressedHuePreserving = maxCol > 1e-6f ? (col * (mappedMax / maxCol)) : 0.0f;
		float3 perChannelCompressed = FrostbiteRangeCompress3(col, rolloffStart, maxValue);
		col = lerp(perChannelCompressed, compressedHuePreserving, hueCorrect);

		float3 ictcpMapped = BT2020ToICtCp(col);
		float postCompressionSatBoost = satBoost * smoothstep(1.0f, 0.5f, ictcp.x);
		ictcpMapped.yz = lerp(ictcpMapped.yz, ictcp.yz * ictcpMapped.x / max(1e-3f, ictcp.x), postCompressionSatBoost);
		return ICtCpToBT2020(ictcpMapped);
	}

	// =========================================================================
	// C. Hermite Spline Luminance Rolloff (ITU-R BT.2408 / Musa, RenoDX MIT)
	// =========================================================================
	float HermiteSplineRolloffScalar(float input, float targetWhite, float maxWhite)
	{
		float lW = maxWhite;
		float lMax = targetWhite;
		float e1 = input / max(lW, 1e-6f);
		float maxLum = lMax / max(lW, 1e-6f);
		float kneeStart = 1.5f * maxLum - 0.5f;
		float denom = max(1.0f - kneeStart, 1e-6f);
		float tB = (e1 - kneeStart) / denom;

		float tB2 = tB * tB;
		float tB3 = tB2 * tB;
		float twoTB3 = 2.0f * tB3;
		float threeTB2 = 3.0f * tB2;
		float pE1 = (twoTB3 - threeTB2 + 1.0f) * kneeStart +
		            (tB3 - 2.0f * tB2 + tB) * (1.0f - kneeStart) +
		            (-twoTB3 + threeTB2) * maxLum;

		float e2 = (e1 < kneeStart) ? e1 : pE1;
		return min(lW * e2, targetWhite);
	}

	float HermiteSplineLogScalar(float luminance, float targetWhite, float maxWhite)
	{
		if (luminance <= 0.0f)
			return 0.0f;
		float safeMax = max(maxWhite, targetWhite * 1.001f);
		float logLw = log2(max(safeMax, 1e-6f));
		float logLmax = log2(max(targetWhite, 1e-6f));
		float logIn = log2(max(luminance, 1e-6f));
		return exp2(HermiteSplineRolloffScalar(logIn, logLmax, logLw));
	}

	float3 HermiteSplineBT709(float3 color, float peak, float whiteClip)
	{
		float y = YFromBT709(color);
		float newY = HermiteSplineLogScalar(y, peak, clamp(whiteClip, peak, 500.0f));
		return LuminanceCorrect(color, y, newY);
	}

	float3 HermiteSplineBT2020(float3 color, float peak, float whiteClip)
	{
		float y = YFromBT2020(color);
		float newY = HermiteSplineLogScalar(y, peak, clamp(whiteClip, peak, 500.0f));
		return LuminanceCorrect(color, y, newY);
	}

	// =========================================================================
	// D. ACES RGC + RRT + ODT (RenoDX MIT)
	// =========================================================================
	static const float ACES_REF_WHITE_NITS = 48.0f;
	static const float ACES_SDR_MIN_NITS = 0.02f;
	static const float ACES_SDR_MAX_NITS = 48.0f;
	static const float ACES_MID_GRAY = 0.10f;
	static const float ACES_DEFAULT_MID_GRAY_VALUE = 0.18f;
	static const float ACES_MIN_NITS = 0.0001f;

	static const float3x3 ACES_M = float3x3(
		0.5f, -1.0f, 0.5f,
		-1.0f, 1.0f, 0.0f,
		0.5f, 0.5f, 0.0f);

	float AcesRgb2Yc(float3 rgb)
	{
		const float ycRadiusWeight = 1.75f;
		float r = rgb.r, g = rgb.g, b = rgb.b;
		float chroma = sqrt(max(b * (b - g) + g * (g - r) + r * (r - b), 0.0f));
		return (b + g + r + ycRadiusWeight * chroma) / 3.0f;
	}

	float AcesRgb2Saturation(float3 rgb)
	{
		float minRgb = min(min(rgb.r, rgb.g), rgb.b);
		float maxRgb = max(max(rgb.r, rgb.g), rgb.b);
		return (max(maxRgb, 1e-10f) - max(minRgb, 1e-10f)) / max(maxRgb, 1e-2f);
	}

	float AcesSigmoidShaper(float x)
	{
		float t = max(1.0f - abs(0.5f * x), 0.0f);
		return 0.5f * (1.0f + sign(x) * (1.0f - t * t));
	}

	float AcesGlowFwd(float ycIn, float glowGainIn, float glowMid)
	{
		if (ycIn <= (2.0f / 3.0f) * glowMid)
			return glowGainIn;
		if (ycIn >= 2.0f * glowMid)
			return 0.0f;
		return glowGainIn * (glowMid / max(ycIn, 1e-6f) - 0.5f);
	}

	float AcesRgb2Hue(float3 rgb)
	{
		float hue = 0.0f;
		if (!(rgb.r == rgb.g && rgb.g == rgb.b)) {
			hue = (180.0f / PI_VAL) * atan2(sqrt(3.0f) * (rgb.g - rgb.b), 2.0f * rgb.r - rgb.g - rgb.b);
		}
		if (hue < 0.0f)
			hue += 360.0f;
		return clamp(hue, 0.0f, 360.0f);
	}

	float AcesCenterHue(float hue, float centerH)
	{
		float h = hue - centerH;
		if (h < -180.0f)
			h += 360.0f;
		else if (h > 180.0f)
			h -= 360.0f;
		return h;
	}

	float AcesInterp1D(float2x2 table, float p)
	{
		if (p < table[0].x)
			return table[0].y;
		if (p >= table[1].x)
			return table[1].y;
		float s = (p - table[0].x) / (table[1].x - table[0].x);
		return table[0].y * (1.0f - s) + table[1].y * s;
	}

	struct AcesODTConfig
	{
		float3 yMin;
		float3 yMid;
		float3 yMax;
		float coefsLow[6];
		float coefsHigh[6];
	};

	AcesODTConfig CreateAcesODTConfig(float minY, float maxY)
	{
		static const float MIN_STOP_SDR = -6.5f;
		static const float MAX_STOP_SDR = 6.5f;
		static const float MIN_STOP_RRT = -15.0f;
		static const float MAX_STOP_RRT = 18.0f;
		static const float MIN_LUM_SDR = 0.02f;
		static const float MAX_LUM_SDR = 48.0f;
		static const float MIN_LUM_RRT = 0.0001f;
		static const float MAX_LUM_RRT = 10000.0f;

		static const float2x2 MIN_LUM_TABLE = float2x2(
			log10(MIN_LUM_RRT), MIN_STOP_RRT,
			log10(MIN_LUM_SDR), MIN_STOP_SDR);
		static const float2x2 MAX_LUM_TABLE = float2x2(
			log10(MAX_LUM_SDR), MAX_STOP_SDR,
			log10(MAX_LUM_RRT), MAX_STOP_RRT);
		static const float2x2 BENDS_LOW_TABLE = float2x2(
			MIN_STOP_RRT, 0.18f, MIN_STOP_SDR, 0.35f);
		static const float2x2 BENDS_HIGH_TABLE = float2x2(
			MAX_STOP_SDR, 0.89f, MAX_STOP_RRT, 0.90f);

		AcesODTConfig cfg;
		float minLumLog10 = log10(max(minY, 1e-6f));
		float maxLumLog10 = log10(max(maxY, 1e-5f));
		float acesMin = 0.18f * exp2(AcesInterp1D(MIN_LUM_TABLE, minLumLog10));
		float acesMax = 0.18f * exp2(AcesInterp1D(MAX_LUM_TABLE, maxLumLog10));

		static const float3 MID_PT = float3(0.18f, 4.8f, 1.55f);
		float2 logMin = float2(log10(acesMin), minLumLog10);
		static const float2 LOG_MID = float2(log10(MID_PT.x), log10(MID_PT.y));
		float2 logMax = float2(log10(acesMax), maxLumLog10);

		float knotIncLow = (LOG_MID.x - logMin.x) / 3.0f;
		cfg.coefsLow[0] = logMin.y;
		cfg.coefsLow[1] = logMin.y;
		float minCoef = LOG_MID.y - MID_PT.z * LOG_MID.x;
		cfg.coefsLow[3] = MID_PT.z * (LOG_MID.x - 0.5f * knotIncLow) + minCoef;
		cfg.coefsLow[4] = MID_PT.z * (LOG_MID.x + 0.5f * knotIncLow) + minCoef;
		cfg.coefsLow[5] = cfg.coefsLow[4];
		float pctLow = AcesInterp1D(BENDS_LOW_TABLE, log2(acesMin / 0.18f));
		cfg.coefsLow[2] = logMin.y + pctLow * (LOG_MID.y - logMin.y);

		float knotIncHigh = (logMax.x - LOG_MID.x) / 3.0f;
		cfg.coefsHigh[0] = MID_PT.z * (LOG_MID.x - 0.5f * knotIncHigh) + minCoef;
		cfg.coefsHigh[1] = MID_PT.z * (LOG_MID.x + 0.5f * knotIncHigh) + minCoef;
		cfg.coefsHigh[3] = logMax.y;
		cfg.coefsHigh[4] = logMax.y;
		cfg.coefsHigh[5] = logMax.y;
		float pctHigh = AcesInterp1D(BENDS_HIGH_TABLE, log2(acesMax / 0.18f));
		cfg.coefsHigh[2] = LOG_MID.y + pctHigh * (logMax.y - LOG_MID.y);

		cfg.yMin = float3(logMin.x, logMin.y, 0.0f);
		cfg.yMid = float3(LOG_MID.x, LOG_MID.y, MID_PT.z);
		cfg.yMax = float3(logMax.x, logMax.y, 0.0f);
		return cfg;
	}

	float AcesSSTS(float x, AcesODTConfig cfg)
	{
		float logX = log10(max(x, FLT_MIN_SAFE));
		float logY;
		if (logX > cfg.yMax.x) {
			logY = cfg.yMax.y;
		} else if (logX >= cfg.yMid.x) {
			float knotCoord = 3.0f * (logX - cfg.yMid.x) / max(cfg.yMax.x - cfg.yMid.x, 1e-6f);
			int j = clamp((int)knotCoord, 0, 3);
			float t = knotCoord - j;
			float3 cf = float3(cfg.coefsHigh[j], cfg.coefsHigh[j + 1], cfg.coefsHigh[j + 2]);
			logY = dot(float3(t * t, t, 1.0f), mul(ACES_M, cf));
		} else if (logX > cfg.yMin.x) {
			float knotCoord = 3.0f * (logX - cfg.yMin.x) / max(cfg.yMid.x - cfg.yMin.x, 1e-6f);
			int j = clamp((int)knotCoord, 0, 3);
			float t = knotCoord - j;
			float3 cf = float3(cfg.coefsLow[j], cfg.coefsLow[j + 1], cfg.coefsLow[j + 2]);
			logY = dot(float3(t * t, t, 1.0f), mul(ACES_M, cf));
		} else {
			logY = cfg.yMin.y;
		}
		return pow(10.0f, logY);
	}

	float AcesGamutCompressChannel(float dist, float lim, float thr, float pwr)
	{
		if (dist < thr)
			return dist;
		float scl = (lim - thr) / pow(max(pow(max((1.0f - thr) / (lim - thr), 1e-6f), -pwr) - 1.0f, 1e-6f), 1.0f / pwr);
		float nd = max((dist - thr) / max(scl, 1e-6f), 0.0f);
		float p = pow(nd, pwr);
		return thr + scl * nd / pow(1.0f + p, 1.0f / pwr);
	}

	float3 AcesGamutCompress(float3 linAp1)
	{
		float ach = max(linAp1.r, max(linAp1.g, linAp1.b));
		float absAch = abs(ach);
		float3 dist = ach != 0.0f ? (ach - linAp1) / absAch : 0.0f;
		float3 comprDist = float3(
			AcesGamutCompressChannel(dist.r, 1.147f, 0.815f, 1.2f),
			AcesGamutCompressChannel(dist.g, 1.264f, 0.803f, 1.2f),
			AcesGamutCompressChannel(dist.b, 1.312f, 0.880f, 1.2f));
		return ach - comprDist * absAch;
	}

	float3 AcesRRT(float3 aces)
	{
		static const float3 AP1_RGB2Y = AP1_TO_XYZ_MAT[1].rgb;
		float saturation = AcesRgb2Saturation(aces);
		float ycIn = AcesRgb2Yc(aces);
		float s = AcesSigmoidShaper((saturation - 0.4f) / 0.2f);
		aces *= 1.0f + AcesGlowFwd(ycIn, 0.05f * s, 0.08f);

		float hue = AcesRgb2Hue(aces);
		float centeredHue = AcesCenterHue(hue, 0.0f);
		float hueWeight = smoothstep(0.0f, 1.0f, 1.0f - abs(2.0f * centeredHue / 135.0f));
		hueWeight *= hueWeight;
		aces.r += hueWeight * saturation * (0.03f - aces.r) * (1.0f - 0.82f);

		aces = clamp(aces, 0.0f, 65535.0f);
		float3 rgbPre = clamp(mul(AP0_TO_AP1_MAT, aces), 0.0f, 65504.0f);
		return lerp(dot(rgbPre, AP1_RGB2Y).xxx, rgbPre, 0.96f);
	}

	float3 AcesODT(float3 rgbPre, float minY, float maxY, float3x3 odtMatrix)
	{
		AcesODTConfig cfg = CreateAcesODTConfig(minY, maxY);
		float3 tonescaled = clamp(
			float3(AcesSSTS(rgbPre.r, cfg), AcesSSTS(rgbPre.g, cfg), AcesSSTS(rgbPre.b, cfg)),
			0.0f, 65535.0f);
		return mul(odtMatrix, tonescaled);
	}

	float3 ACESSDRBT709(float3 color, float minNits)
	{
		float minY = max(minNits, ACES_SDR_MIN_NITS);
		color = mul(BT709_TO_AP1_MAT, color);
		color = AcesGamutCompress(color);
		color = mul(AP1_TO_AP0_MAT, color);
		color = AcesRRT(color);
		color = AcesODT(color, minY, ACES_SDR_MAX_NITS, AP1_TO_BT709_MAT);
		return color / ACES_SDR_MAX_NITS;
	}

	float3 ACESBT2020(float3 color, float minNits, float peakNits, float diffuseWhiteNits)
	{
		float diffuseWhite = max(diffuseWhiteNits, 1.0f);
		float peakWhite = max(peakNits, diffuseWhite);
		float midGrayScale = ACES_DEFAULT_MID_GRAY_VALUE / ACES_MID_GRAY;
		float minY = (max(minNits, ACES_MIN_NITS) / diffuseWhite) / midGrayScale * ACES_REF_WHITE_NITS;
		float maxY = (peakWhite / diffuseWhite) / midGrayScale * ACES_REF_WHITE_NITS;

		color = mul(BT2020_TO_AP1_MAT, color);
		color = AcesGamutCompress(color);
		color = mul(AP1_TO_AP0_MAT, color);
		color = AcesRRT(color);
		color = AcesODT(color, minY, maxY, AP1_TO_BT2020_MAT);
		return color / ACES_REF_WHITE_NITS * midGrayScale;
	}
}

#endif  // FO4_RENODX_OPERATORS_HLSLI
