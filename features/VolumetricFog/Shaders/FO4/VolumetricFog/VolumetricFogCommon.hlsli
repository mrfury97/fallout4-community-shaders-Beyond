// SPDX-License-Identifier: GPL-3.0-or-later
// Modern AAA hybrid froxel volumetric & analytical height fog shared definitions.
// Distances in Fallout 4 game units (70 units = 1 meter).
#ifndef FO4_VOLUMETRIC_FOG_COMMON_HLSLI
#define FO4_VOLUMETRIC_FOG_COMMON_HLSLI

#ifdef COMPUTESHADER
cbuffer VolFogCB : register(b1)
{
	uint VF_GridW;
	uint VF_GridH;
	uint VF_GridD;
	uint VF_Quality;

	float VF_NearUnits;
	float VF_FarUnits;
	float VF_DepthExp;
	float VF_FogDensity;

	float VF_GroundMistDensity;
	float VF_HeightFalloffUnits;
	float VF_BaseHeightUnits;
	float VF_Anisotropy;

	float VF_MultiScatter;
	float VF_SunlightStrength;
	float VF_LocalLightStrength;
	float VF_AmbientStrength;

	float VF_NoiseStrength;
	float VF_NoiseScaleUnits;
	float VF_TemporalBlend;
	float VF_WeatherDarken;

	float VF_WeatherTintR;
	float VF_WeatherTintG;
	float VF_WeatherTintB;
	float VF_LightningFlash;

	float VF_WindOffsetX;
	float VF_WindOffsetY;
	float VF_WindOffsetZ;
	float VF_FarFogDensity;

	uint VF_ClusterSizeX;
	uint VF_ClusterSizeY;
	uint VF_ClusterSizeZ;
	uint VF_Flags;

	float VF_CloudShadowCenterX;
	float VF_CloudShadowCenterY;
	float VF_CloudShadowHalfExtentKm;
	float VF_CloudShadowStrength;

	uint VF_FrameCount;
	uint VF_DebugMode;
	float VF_DebugSliceDepthUnits;
	float VF_VanillaFogReduction;

	float VF_SunDirX;
	float VF_SunDirY;
	float VF_SunDirZ;
	float VF_SunColorR;

	float VF_SunColorG;
	float VF_SunColorB;
	float VF_InteriorLocalBoost;
	float VF_FogAlbedoScale;

	uint VF_ScreenW;
	uint VF_ScreenH;
	float VF_CamNear;
	float VF_CamFar;

	float VF_FogTintR;
	float VF_FogTintG;
	float VF_FogTintB;
	float VF_Pad0;
};
#endif  // COMPUTESHADER

namespace VolFogMath
{
	static const float kPi = 3.14159265359f;
	static const float kRcpFourPi = 0.07957747154f;
	static const float kUnitsPerMeter = 70.0f;
	static const float kGameUnitToKm = 1.0f / 70000.0f;

	static const uint kFlagInterior = 1u << 0;
	static const uint kFlagResetHistory = 1u << 1;
	static const uint kFlagPhysSky = 1u << 2;
	static const uint kFlagSunShadow = 1u << 3;
	static const uint kFlagCloudShadow = 1u << 4;
	static const uint kFlagLLF = 1u << 5;
	static const uint kFlagLLFShadows = 1u << 6;

	// Hybrid linear/exponential depth distribution matching UE5/Frostbite froxels.
	float SliceToDistUnits(float w01, float nearU, float farU, float depthExp)
	{
		float t = saturate(w01);
		float expTerm = pow(t, max(depthExp, 1.0f));
		return lerp(nearU, farU, expTerm);
	}

	float DistUnitsToSlice(float distU, float nearU, float farU, float depthExp)
	{
		float t = saturate((distU - nearU) / max(farU - nearU, 1.0f));
		return pow(t, 1.0f / max(depthExp, 1.0f));
	}

	// 8x8 ordered Bayer threshold + golden-ratio temporal offset.
	float FogJitter(uint2 px, uint frame)
	{
		static const uint kBayer8[64] = {
			 0, 32,  8, 40,  2, 34, 10, 42,
			48, 16, 56, 24, 50, 18, 58, 26,
			12, 44,  4, 36, 14, 46,  6, 38,
			60, 28, 52, 20, 62, 30, 54, 22,
			 3, 35, 11, 43,  1, 33,  9, 41,
			51, 19, 59, 27, 49, 17, 57, 25,
			15, 47,  7, 39, 13, 45,  5, 37,
			63, 31, 55, 23, 61, 29, 53, 21
		};
		uint idx = ((px.y & 7u) << 3u) | (px.x & 7u);
		float b = (float(kBayer8[idx]) + 0.5f) * (1.0f / 64.0f);
		return frac(b + float(frame & 63u) * 0.61803398875f);
	}

	float HenyeyGreenstein(float cosTheta, float g)
	{
		float gc = clamp(g, -0.92f, 0.92f);
		float g2 = gc * gc;
		float denom = pow(max(1.0f + g2 - 2.0f * gc * cosTheta, 1e-4f), 1.5f);
		return (1.0f - g2) * kRcpFourPi / max(denom, 1e-5f);
	}

	float DualPhaseHG(float cosTheta, float g)
	{
		return lerp(HenyeyGreenstein(cosTheta, -0.20f), HenyeyGreenstein(cosTheta, g), 0.78f);
	}

	// Exact piecewise analytical integral of densityAtBase * exp(-falloff * max(z - baseZ, 0)) along [startZ, endZ].
	// Constant density below baseZ (zero amplification), exponential decay above baseZ; strictly <= densityAtBase * distLen.
	float OpticalDepthHeightLayer(float startZ, float dirZ, float baseZ, float falloff, float densityAtBase, float distLen)
	{
		if (densityAtBase <= 1e-7f || distLen <= 0.0f)
			return 0.0f;
		float f = max(falloff, 1e-6f);
		float endZ = startZ + dirZ * distLen;
		float zLo = min(startZ, endZ);
		float zHi = max(startZ, endZ);
		if (zHi <= baseZ)
			return densityAtBase * distLen;

		float absDirZ = abs(dirZ);
		if (absDirZ < 1e-4f)
			return densityAtBase * exp(-clamp((startZ - baseZ) * f, 0.0f, 24.0f)) * distLen;

		float od = 0.0f;
		float expStart = max(zLo, baseZ);
		if (zLo < baseZ) {
			od += densityAtBase * ((baseZ - zLo) / absDirZ);
		}
		float odLo = exp(-clamp((expStart - baseZ) * f, 0.0f, 24.0f));
		float odHi = exp(-clamp((zHi - baseZ) * f, 0.0f, 24.0f));
		od += densityAtBase * (odLo - odHi) / (f * absDirZ);
		return clamp(od, 0.0f, densityAtBase * distLen);
	}
}

#endif  // FO4_VOLUMETRIC_FOG_COMMON_HLSLI
