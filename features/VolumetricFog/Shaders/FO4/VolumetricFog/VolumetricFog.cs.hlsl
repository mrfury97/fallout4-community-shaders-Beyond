// SPDX-License-Identifier: GPL-3.0-or-later
// Modern AAA hybrid froxel volumetric fog pipeline:
//   PASS_ID 0: Participating media density + 3-cascade sun shadows + 512^2 cloud shadows
//   PASS_ID 1: Lighting injection (Sun/Moon/PhysicalSky + LLF clustered lights w/ local shadows + temporal reprojection)
//   PASS_ID 2: Front-to-back energy-conserving analytical integration
//   PASS_ID 3: 7-mode fullscreen debug texture generator
#ifndef COMPUTESHADER
#	define COMPUTESHADER
#endif
#ifndef PASS_ID
#	define PASS_ID 0
#endif

#ifndef FRAMEBUFFER_REGISTER
#	define FRAMEBUFFER_REGISTER b4
#endif
#include "Common/FrameBuffer.hlsli"
#include "Common/SharedData.hlsli"
#include "FO4/PhysicalSky/PhysicalSkyCommon.hlsli"
#include "FO4/VolumetricFog/VolumetricFogCommon.hlsli"

SamplerState LinearClampSamp : register(s0);
SamplerState LinearWrapSamp : register(s1);

float3 FroxelToRelWorldPos(uint3 tid, float zJitter)
{
	float2 uv = (float2(tid.xy) + 0.5f) / float2(VF_GridW, VF_GridH);
	float w01 = (float(tid.z) + zJitter) / float(VF_GridD);
	float distU = VolFogMath::SliceToDistUnits(w01, VF_NearUnits, VF_FarUnits, VF_DepthExp);
	float2 ndc = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
	float4 viewFar = mul(FrameBuffer::CameraProjUnjitteredInverse, float4(ndc, 0.5f, 1.0f));
	float3 rayView = normalize(viewFar.xyz / (abs(viewFar.w) > 1e-6f ? viewFar.w : 1e-6f));
	// Place froxel slices at exact Euclidean ray distance distU so Pass 2 integration matches consumer sampling 1:1.
	float3 viewPos = rayView * distU;
	return FrameBuffer::ViewToWorld(viewPos, true);
}

#if PASS_ID == 0
// Pass 0: Participating media + 3-cascade sun shadows + VolumetricClouds 512^2 deep shadow map.
struct DirectionalShadowLightData3
{
	column_major float4x4 ShadowProj[3];
	column_major float4x4 InvShadowProj[3];
	float4 EndSplitDistances;
	float4 StartSplitDistances;
};

Texture3D<float4> FogNoiseTex : register(t0);
Texture2DArray<float> SunCascadeArray : register(t1);
StructuredBuffer<DirectionalShadowLightData3> SunShadowData : register(t2);
Texture2D<float4> CloudShadowMap : register(t3);

RWTexture3D<float4> OutMedia : register(u0);

float SampleSunCascadeVis(float3 relWorldPos)
{
	if ((VF_Flags & VolFogMath::kFlagSunShadow) == 0u)
		return 1.0f;
	float viewDist = SharedData::GetScreenDepth(FrameBuffer::GetShadowDepth(relWorldPos));
	if (!isfinite(viewDist) || viewDist <= 0.0f)
		viewDist = length(relWorldPos);
	DirectionalShadowLightData3 sd = SunShadowData[0];
	uint cascade = 3u;
	if (viewDist <= sd.EndSplitDistances.x) cascade = 0u;
	else if (viewDist <= sd.EndSplitDistances.y) cascade = 1u;
	else if (viewDist <= sd.EndSplitDistances.z) cascade = 2u;
	if (cascade >= 3u)
		return 1.0f;

	// Cascade projections are in absolute world space (matches VolumetricShadows.hlsli:68-70).
	float3 worldPos = relWorldPos + FrameBuffer::CameraPosAdjust.xyz;
	float4 clip = mul(sd.ShadowProj[cascade], float4(worldPos, 1.0f));
	if (clip.w <= 1e-5f)
		return 1.0f;
	float3 proj = clip.xyz / clip.w;
	float2 uv = proj.xy;
	if (any(uv <= 0.0f) || any(uv >= 1.0f) || proj.z <= 0.0f || proj.z >= 1.0f)
		return 1.0f;

	float bias = (cascade == 0u) ? 0.0018f : ((cascade == 1u) ? 0.0032f : 0.0055f);
	float recvZ = proj.z - bias;
	const float o = 1.0f / 2048.0f;
	float vis = 0.0f;
	vis += (SunCascadeArray.SampleLevel(LinearClampSamp, float3(uv + float2(-o, -o), float(cascade)), 0).r >= recvZ) ? 0.25f : 0.0f;
	vis += (SunCascadeArray.SampleLevel(LinearClampSamp, float3(uv + float2( o, -o), float(cascade)), 0).r >= recvZ) ? 0.25f : 0.0f;
	vis += (SunCascadeArray.SampleLevel(LinearClampSamp, float3(uv + float2(-o,  o), float(cascade)), 0).r >= recvZ) ? 0.25f : 0.0f;
	vis += (SunCascadeArray.SampleLevel(LinearClampSamp, float3(uv + float2( o,  o), float(cascade)), 0).r >= recvZ) ? 0.25f : 0.0f;
	return vis;
}

float SampleCloudShadowAt(float3 relWorldPos)
{
	if ((VF_Flags & VolFogMath::kFlagCloudShadow) == 0u || VF_CloudShadowStrength <= 1e-4f || VF_SunDirZ <= 0.06f)
		return 1.0f;
	float lowSunFade = smoothstep(0.06f, 0.24f, VF_SunDirZ);
	float3 worldKm = (relWorldPos + FrameBuffer::CameraPosAdjust.xyz) * VolFogMath::kGameUnitToKm;
	float dz = max(1.5f - worldKm.z, 0.0f);
	float2 hitXyKm = worldKm.xy + float2(VF_SunDirX, VF_SunDirY) * (dz / max(VF_SunDirZ, 0.35f));
	float2 uv = (hitXyKm - float2(VF_CloudShadowCenterX, VF_CloudShadowCenterY)) / (VF_CloudShadowHalfExtentKm * 2.0f) + 0.5f;
	if (any(uv <= 0.0f) || any(uv >= 1.0f))
		return 1.0f;
	float edge = min(min(uv.x, 1.0f - uv.x), min(uv.y, 1.0f - uv.y));
	float fade = smoothstep(0.0f, 0.08f, edge);
	float tr = CloudShadowMap.SampleLevel(LinearClampSamp, uv, 0).b;
	return lerp(1.0f, saturate(tr), VF_CloudShadowStrength * fade * lowSunFade);
}

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= VF_GridW || tid.y >= VF_GridH || tid.z >= VF_GridD)
		return;

	float jitter = VolFogMath::FogJitter(tid.xy + uint2(tid.z * 13u, tid.z * 7u), VF_FrameCount);
	float3 relWorldPos = FroxelToRelWorldPos(tid, jitter);
	float3 worldPos = relWorldPos + FrameBuffer::CameraPosAdjust.xyz;
	bool isInterior = (VF_Flags & VolFogMath::kFlagInterior) != 0u;

	float sigmaT = 0.0f;
	if (isInterior) {
		// Subtle room-scale interior haze modulated softly by 3D noise.
		float3 nCoord = (worldPos + float3(VF_WindOffsetX, VF_WindOffsetY, 0.0f)) / max(VF_NoiseScaleUnits * 0.65f, 64.0f);
		float n = FogNoiseTex.SampleLevel(LinearWrapSamp, nCoord, 0).r;
		float mod = lerp(1.0f, lerp(0.55f, 1.35f, n), VF_NoiseStrength * 0.65f);
		sigmaT = VF_FogDensity * 0.00022f * mod;
	} else {
		float hRel = max(worldPos.z - VF_BaseHeightUnits, 0.0f);
		float baseLayer = VF_FogDensity * 0.000125f * exp(-clamp(hRel * VF_HeightFalloffUnits * 0.35f, 0.0f, 20.0f));
		float mistLayer = VF_GroundMistDensity * 0.00022f * exp(-clamp(hRel * VF_HeightFalloffUnits, 0.0f, 20.0f));

		float3 nCoord = (worldPos - float3(VF_WindOffsetX, VF_WindOffsetY, VF_WindOffsetZ)) / max(VF_NoiseScaleUnits, 128.0f);
		float4 nf = FogNoiseTex.SampleLevel(LinearWrapSamp, nCoord, 0);
		float3 curl = (float3(nf.b, nf.a, nf.g) * 2.0f - 1.0f) * 0.14f;
		float nVal = FogNoiseTex.SampleLevel(LinearWrapSamp, nCoord + curl, 0).r;
		float noiseMod = lerp(1.0f, lerp(0.45f, 1.45f, nVal), VF_NoiseStrength);

		sigmaT = baseLayer * lerp(0.85f, 1.15f, nVal * VF_NoiseStrength) + mistLayer * noiseMod;
	}

	float distU = length(relWorldPos);
	float nearFade = smoothstep(VF_NearUnits * 0.5f, VF_NearUnits * 2.5f, distU);
	sigmaT *= nearFade;

	float sigmaS = sigmaT * clamp(VF_FogAlbedoScale, 0.0f, 1.0f);
	float sunVis = isInterior ? 0.0f : (SampleSunCascadeVis(relWorldPos) * SampleCloudShadowAt(relWorldPos));
	OutMedia[tid] = float4(sigmaS, sigmaT, sunVis, VF_Anisotropy);
}

#elif PASS_ID == 1
// Pass 1: Lighting injection (Sun/Moon/PhysicalSky + LLF clustered point/spot lights w/ local shadows + temporal accumulation).
struct LLFLight
{
	float3 color;
	float fade;
	float radius;
	float invRadius;
	float fadeZone;
	float sizeBias;
	float3 positionWS;
	uint posPad;
	uint4 roomFlags;
	uint lightFlags;
	uint shadowMaskIndex;
	uint localShadowIndex;
	uint pad1;
};

struct LLFCone
{
	float3 direction;
	float cosHalfAngle;
	float exponent;
	uint3 pad;
};

struct LLFLightGrid
{
	uint offset;
	uint lightCount;
	uint2 pad;
};

struct LLFLocalShadowData
{
	column_major float4x4 ShadowProj;
	float4 Params;   // x: type (0=spot,1=hemi,2=omni), y: radius, z: bias, w: fade-in
	float4 Params2;  // x: spot falloff exp, y: skinned offset, z: fade dist sq
	float4 Origin;
};

Texture3D<float4> MediaTex : register(t0);
Texture3D<float4> PrevHistoryTex : register(t1);
Texture2D<float4> PhysSkyTrLut : register(t4);
Texture2D<float4> PhysSkySkyViewLut : register(t5);
StructuredBuffer<LLFLight> LLFLights : register(t6);
StructuredBuffer<LLFCone> LLFCones : register(t7);
StructuredBuffer<uint> LLFLightList : register(t8);
StructuredBuffer<LLFLightGrid> LLFLightGridBuf : register(t9);
StructuredBuffer<LLFLocalShadowData> LLFLocalShadows : register(t10);
Texture2DArray<float> LLFLocalShadowMaps : register(t11);

RWTexture3D<float4> OutHistory : register(u0);

float3 SignedGamma22ToLinear(float3 c)
{
	return sign(c) * pow(abs(c), 2.2f);
}

float SampleLocalShadowFast(uint slice, float3 relWorldPos)
{
	if ((VF_Flags & VolFogMath::kFlagLLFShadows) == 0u)
		return 1.0f;
	LLFLocalShadowData data = LLFLocalShadows[slice];
	if (data.Params.y <= 0.0f)
		return 1.0f;
	float3 shadowPos = relWorldPos + (FrameBuffer::CameraPosAdjust.xyz - data.Origin.xyz);
	float4 ls = mul(data.ShadowProj, float4(shadowPos, 1.0f));
	uint shadowType = uint(data.Params.x);
	float raw = 1.0f;

	if (shadowType == 0u) {
		raw = 0.0f;
		if (ls.w > 1e-4f) {
			ls.xyz /= ls.w;
			if (all(abs(ls.xy) < 1.0f) && ls.z >= 0.0f) {
				float2 uv = ls.xy * 0.5f + 0.5f;
				float mapZ = LLFLocalShadowMaps.SampleLevel(LinearClampSamp, float3(uv, float(slice)), 0).r;
				float spotFalloff = saturate(1.0f - pow(max(length(ls.xy), 0.0f), max(data.Params2.x, 0.01f)));
				raw = (mapZ >= (ls.z - data.Params.z)) ? spotFalloff : 0.0f;
			}
		}
	} else {
		bool omni = (shadowType == 2u);
		bool lowerHalf = ls.z < -1.0f;
		if (omni || !lowerHalf) {
			float3 ld = normalize(normalize(ls.xyz) + float3(0.0f, 0.0f, lowerHalf ? -1.0f : 1.0f));
			float axial = abs(ld.z) < 1e-4f ? (ld.z < 0.0f ? -1e-4f : 1e-4f) : ld.z;
			float2 uv = ld.xy / axial * 0.5f + 0.5f;
			if (omni)
				uv.y = lowerHalf ? (1.0f - 0.5f * uv.y) : (0.5f * uv.y);
			float mapZ = LLFLocalShadowMaps.SampleLevel(LinearClampSamp, float3(saturate(uv), float(slice)), 0).r;
			float recvZ = saturate(length(ls.xyz) / data.Params.y) - data.Params.z;
			raw = (mapZ >= recvZ) ? 1.0f : 0.0f;
		}
	}
	return lerp(1.0f, raw, saturate(data.Params.w));
}

[numthreads(4, 4, 4)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= VF_GridW || tid.y >= VF_GridH || tid.z >= VF_GridD)
		return;

	float4 media = MediaTex.Load(int4(tid, 0));
	float sigmaS = media.x;
	float sigmaT = media.y;
	float sunVis = media.z;
	float phaseG = media.w;

	float3 inscatter = 0.0f;
	if (sigmaS > 1e-7f) {
		bool isInterior = (VF_Flags & VolFogMath::kFlagInterior) != 0u;
		bool physSkyOn = (VF_Flags & VolFogMath::kFlagPhysSky) != 0u;
		float jitter = VolFogMath::FogJitter(tid.xy + uint2(tid.z * 13u, tid.z * 7u), VF_FrameCount);
		float3 relWorldPos = FroxelToRelWorldPos(tid, jitter);
		float viewDist = max(length(relWorldPos), 1e-3f);
		float3 viewDir = relWorldPos / viewDist;
		float3 wTint = float3(VF_WeatherTintR, VF_WeatherTintG, VF_WeatherTintB);
		float3 fogTint = float3(VF_FogTintR, VF_FogTintG, VF_FogTintB);

		// 1. Directional Sun / Moon scattering.
		if (!isInterior) {
			float3 sunDir = normalize(float3(VF_SunDirX, VF_SunDirY, VF_SunDirZ));
			float cosSun = dot(viewDir, sunDir);
			float phase = VolFogMath::DualPhaseHG(cosSun, phaseG);
			float msPhase = lerp(phase, VolFogMath::kRcpFourPi, VF_MultiScatter * 0.65f);
			float3 sunRad = float3(VF_SunColorR, VF_SunColorG, VF_SunColorB);
			if (physSkyOn) {
				const SharedData::PhysSkyData d = SharedData::physSkyData;
				float3 posPlanet = float3(0.0f, 0.0f, max(d.zCameraPlanet, d.rPlanet + 0.002f));
				float3 trSun = PhysSkyMath::SampleTransmittanceToLight(PhysSkyTrLut, LinearClampSamp, posPlanet, d.sunDir, d.diskAngularRadius.x, d);
				sunRad = d.sunlightColor * trSun;
				if (any(d.masserColor > 1e-5f)) {
					float cosMoon = dot(viewDir, normalize(d.masserDir));
					float mPhase = lerp(VolFogMath::DualPhaseHG(cosMoon, 0.45f), VolFogMath::kRcpFourPi, 0.4f);
					inscatter += d.masserColor * mPhase * VF_SunlightStrength * 0.35f * wTint;
				}
			}
			// Keep a subtle multi-scatter floor inside sun-shadowed areas so shafts pop cleanly without black holes.
			float shadowTerm = lerp(VF_MultiScatter * 0.14f, 1.0f, sunVis);
			inscatter += sunRad * msPhase * shadowTerm * VF_SunlightStrength * 0.28f * wTint;

			if (VF_LightningFlash > 0.01f) {
				inscatter += float3(0.75f, 0.88f, 1.05f) * wTint * VF_LightningFlash * 0.35f;
			}
		}

		// 2. Ambient sky / SH fill (azimuth-symmetric when looking down to prevent solar/anti-solar screen splits).
		float3 ambient = max(SharedData::AmbientSHR.rgb, 0.0f) * 0.22f;
		if (!isInterior && physSkyOn) {
			const SharedData::PhysSkyData d = SharedData::physSkyData;
			float3 skySym =
				PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, 0.0f, 0.04f) * 0.28f +
				PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, 0.00f, PhysSkyMath::SkyViewDirToUv(normalize(float3( 1.0f,  0.0f, 0.25f)), d.rPlanet, d.zCameraPlanet).y) * 0.18f +
				PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, 0.25f, PhysSkyMath::SkyViewDirToUv(normalize(float3( 0.0f,  1.0f, 0.25f)), d.rPlanet, d.zCameraPlanet).y) * 0.18f +
				PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, 0.50f, PhysSkyMath::SkyViewDirToUv(normalize(float3(-1.0f,  0.0f, 0.25f)), d.rPlanet, d.zCameraPlanet).y) * 0.18f +
				PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, 0.75f, PhysSkyMath::SkyViewDirToUv(normalize(float3( 0.0f, -1.0f, 0.25f)), d.rPlanet, d.zCameraPlanet).y) * 0.18f;
			float dirWeight = smoothstep(-0.20f, 0.30f, viewDir.z);
			float2 hUv = PhysSkyMath::SkyViewDirToUv(normalize(float3(viewDir.x, viewDir.y, max(viewDir.z, 0.08f))), d.rPlanet, d.zCameraPlanet);
			float3 skyDir = PhysSkyMath::SampleSkyViewWrap(PhysSkySkyViewLut, LinearClampSamp, hUv.x, hUv.y);
			ambient = lerp(skySym, skyDir, dirWeight) * 0.26f;
		}
		ambient = lerp(ambient, fogTint * max(dot(ambient, float3(0.2126f, 0.7152f, 0.0722f)), 0.08f), isInterior ? 0.65f : 0.40f);
		inscatter += ambient * VF_AmbientStrength * max(VF_WeatherDarken, 0.85f) * wTint * (isInterior ? 0.30f : 0.85f);

		// 3. Clustered local point / spot lights from LightLimitFix (with local shadow maps).
		if ((VF_Flags & VolFogMath::kFlagLLF) != 0u && VF_ClusterSizeX > 0u && VF_LocalLightStrength > 1e-3f) {
			float2 uv = (float2(tid.xy) + 0.5f) / float2(VF_GridW, VF_GridH);
			float viewZ = abs(mul(FrameBuffer::CameraView, float4(relWorldPos, 1.0f)).z);
			float zClamped = max(viewZ, VF_CamNear);
			uint cz = min(uint(log(zClamped / max(VF_CamNear, 1.0f)) * float(VF_ClusterSizeZ) / max(log(max(VF_CamFar, VF_CamNear + 1.0f) / max(VF_CamNear, 1.0f)), 1e-4f)), VF_ClusterSizeZ - 1u);
			uint cx = min(uint(uv.x * float(VF_ClusterSizeX)), VF_ClusterSizeX - 1u);
			uint cy = min(uint(uv.y * float(VF_ClusterSizeY)), VF_ClusterSizeY - 1u);
			uint cIdx = cx + VF_ClusterSizeX * (cy + VF_ClusterSizeY * cz);
			LLFLightGrid cell = LLFLightGridBuf[cIdx];
			uint count = min(cell.lightCount, 24u);
			float localMult = VF_LocalLightStrength * (isInterior ? VF_InteriorLocalBoost : 1.0f) * 0.45f;

			[loop] for (uint i = 0u; i < count; ++i)
			{
				uint lIdx = LLFLightList[cell.offset + i];
				LLFLight l = LLFLights[lIdx];
				if ((l.lightFlags & (1u << 9)) != 0u)  // Disabled
					continue;
				float3 toLight = l.positionWS - relWorldPos;
				float distSq = dot(toLight, toLight);
				float dist = sqrt(max(distSq, 1e-4f));
				if (dist >= l.radius)
					continue;
				float x = saturate(dist * l.invRadius);
				float atten = pow(saturate(1.0f - x * x), 2.2f);
				if ((l.lightFlags & (1u << 10)) != 0u) {  // InverseSquare
					float r2 = max(distSq * (1.0f / (70.0f * 70.0f)), 0.04f);
					atten = saturate(1.0f - x * x * x * x) / r2;
				}
				if (atten <= 1e-4f)
					continue;

				float3 lDir = toLight / dist;
				float vis = 1.0f;
				if ((l.lightFlags & (1u << 4)) != 0u) {  // LocalShadow
					vis = SampleLocalShadowFast(l.localShadowIndex, relWorldPos);
				} else {
					LLFCone cone = LLFCones[lIdx];
					if (cone.exponent > 0.0f) {
						float c = saturate(dot(-lDir, cone.direction));
						float t = saturate(1.0f - (1.0f - c) / max(1.0f - cone.cosHalfAngle, 1e-4f));
						vis = min(pow(t, cone.exponent), 1.0f);
					}
				}
				if (vis <= 1e-4f)
					continue;

				float3 lCol = ((l.lightFlags & (1u << 11)) != 0u) ? l.color : SignedGamma22ToLinear(l.color);
				float phase = lerp(VolFogMath::DualPhaseHG(dot(viewDir, lDir), min(phaseG, 0.72f)), VolFogMath::kRcpFourPi, 0.35f);
				inscatter += max(lCol, 0.0f) * l.fade * atten * vis * phase * localMult;
			}
		}

		inscatter *= sigmaS;
	}

	float4 curr = float4(clamp(inscatter, 0.0f, 32.0f), max(sigmaT, 0.0f));

	// Temporal reprojection into previous unjittered froxel history.
	if ((VF_Flags & VolFogMath::kFlagResetHistory) == 0u && VF_TemporalBlend > 1e-3f) {
		float3 relPrevOrigin = FroxelToRelWorldPos(tid, 0.5f);
		float3 camDelta = FrameBuffer::CameraPosAdjust.xyz - FrameBuffer::CameraPreviousPosAdjust.xyz;
		float3 prevRelWorld = relPrevOrigin + camDelta;
		float4 prevClip = mul(FrameBuffer::CameraPreviousViewProjUnjittered, float4(prevRelWorld, 1.0f));
		if (prevClip.w > VF_NearUnits) {
			float2 prevUv = prevClip.xy / prevClip.w * float2(0.5f, -0.5f) + 0.5f;
			float prevDist = length(prevRelWorld);
			float prevW = VolFogMath::DistUnitsToSlice(prevDist, VF_NearUnits, VF_FarUnits, VF_DepthExp);
			float3 prevUvw = float3(prevUv, prevW);
			if (all(prevUvw >= 0.0f) && all(prevUvw <= 1.0f)) {
				float4 hist = PrevHistoryTex.SampleLevel(LinearClampSamp, prevUvw, 0);
				// Soft anti-ghosting clamp against sudden light flashes / shadows.
				float maxLum = max(max(curr.r, max(curr.g, curr.b)) * 3.0f, 0.02f);
				hist.rgb = min(hist.rgb, maxLum.xxx);
				curr = lerp(curr, hist, saturate(VF_TemporalBlend));
			}
		}
	}

	OutHistory[tid] = curr;
}

#elif PASS_ID == 2
// Pass 2: Exact Hillaire/Frostbite front-to-back analytical step integration.
Texture3D<float4> LightVolumeTex : register(t0);
RWTexture3D<float4> OutIntegrated : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= VF_GridW || tid.y >= VF_GridH)
		return;

	float3 accumScat = 0.0f;
	float accumTr = 1.0f;
	float prevDist = VF_NearUnits;

	[loop] for (uint k = 0u; k < VF_GridD; ++k)
	{
		float nextDist = VolFogMath::SliceToDistUnits(float(k + 1u) / float(VF_GridD), VF_NearUnits, VF_FarUnits, VF_DepthExp);
		float ds = max(nextDist - prevDist, 1e-3f);
		prevDist = nextDist;

		float4 slice = LightVolumeTex.Load(int4(tid.xy, k, 0));
		float3 S = max(slice.rgb, 0.0f);
		float sigmaT = max(slice.a, 0.0f);

		float stepTr = exp(-sigmaT * ds);
		float3 stepScat = (sigmaT > 1e-6f) ? ((S - S * stepTr) / sigmaT) : (S * ds);

		accumScat += accumTr * stepScat;
		accumTr *= stepTr;
		OutIntegrated[uint3(tid.xy, k)] = float4(clamp(accumScat, 0.0f, 32.0f), saturate(accumTr));
	}
}

#elif PASS_ID == 3
// Pass 3: 7-mode fullscreen debug preview texture (RGBA8_UNORM).
Texture3D<float4> MediaTex : register(t0);
Texture3D<float4> LightTex : register(t1);
Texture3D<float4> IntegratedTex : register(t2);
RWTexture2D<float4> OutDebug : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	uint outW, outH;
	OutDebug.GetDimensions(outW, outH);
	if (tid.x >= outW || tid.y >= outH)
		return;

	float2 uv = (float2(tid.xy) + 0.5f) / float2(outW, outH);
	uint2 dPx = uint2(uv * float2(VF_ScreenW, VF_ScreenH));
	float rawDepth = SharedData::DepthTexture.Load(int3(dPx, 0)).r;
	float2 ndc = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
	float4 vPos4 = mul(FrameBuffer::CameraProjUnjitteredInverse, float4(ndc, rawDepth, 1.0f));
	float viewDist = rawDepth >= 0.99999f ? VF_FarUnits : length(vPos4.xyz / max(abs(vPos4.w), 1e-6f));
	float w = VolFogMath::DistUnitsToSlice(min(viewDist, VF_FarUnits), VF_NearUnits, VF_FarUnits, VF_DepthExp);
	float3 uvw = float3(uv, w);

	float4 med = MediaTex.SampleLevel(LinearClampSamp, uvw, 0);
	float4 lgt = LightTex.SampleLevel(LinearClampSamp, uvw, 0);
	float4 itg = IntegratedTex.SampleLevel(LinearClampSamp, uvw, 0);

	float3 col = 0.0f;
	if (VF_DebugMode == 1u) {        // Froxel Density
		float d = saturate(med.y * 1200.0f);
		col = lerp(float3(0.05f, 0.08f, 0.20f), float3(1.0f, 0.85f, 0.35f), d);
	} else if (VF_DebugMode == 2u) { // Scattering Coefficients
		float s = saturate(med.x * 1400.0f);
		col = float3(s * 0.4f, s * 0.9f, s);
	} else if (VF_DebugMode == 3u) { // Extinction
		float e = saturate(med.y * 1400.0f);
		col = float3(e, e * 0.45f, e * 0.2f);
	} else if (VF_DebugMode == 4u) { // Transmittance
		col = itg.a.xxx;
	} else if (VF_DebugMode == 5u) { // Volumetric Lighting
		col = 1.0f - exp(-lgt.rgb * 1800.0f);
	} else if (VF_DebugMode == 6u) { // Shadow Contribution
		col = lerp(float3(0.10f, 0.12f, 0.22f), float3(1.0f, 0.95f, 0.72f), med.z);
	} else {                         // Final Volumetric Integration
		col = 1.0f - exp(-itg.rgb * 2.2f);
	}
	OutDebug[tid.xy] = float4(pow(saturate(col), 1.0f / 2.2f), 1.0f);
}
#endif
