// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Hillaire (2020) / Bruneton (2017) atmospheric LUT generator.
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

SamplerState LinearClampSamp : register(s0);

#if PASS_ID == 0
// Transmittance LUT (256x64)
RWTexture2D<float4> OutTex2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= 256u || tid.y >= 64u)
		return;
	const SharedData::PhysSkyData d = SharedData::physSkyData;
	float2 uv = (float2(tid.xy) + 0.5f) / float2(PhysSkyMath::kTrW, PhysSkyMath::kTrH);

	float r, mu;
	PhysSkyMath::TrLutParamsFromUv(uv, d.rPlanet, d.rAtmosphere, r, mu);
	float3 pos = float3(0.0f, 0.0f, r);
	float3 dir = float3(0.0f, sqrt(max(0.0f, 1.0f - mu * mu)), mu);
	float tMax = PhysSkyMath::DistToAtmosphere(pos, dir, d.rAtmosphere);
	float tClosest = clamp(-dot(pos, dir), 0.0f, tMax);

	const uint kSteps = 40u;
	float3 opticalDepth = 0.0f;
	[loop] for (uint i = 0u; i < kSteps; ++i)
	{
		float u0 = float(i) / float(kSteps);
		float u1 = float(i + 1u) / float(kSteps);
		float t0, t1;
		if (tClosest <= 0.0f) {
			t0 = tMax * u0 * u0;
			t1 = tMax * u1 * u1;
		} else {
			t0 = u0 < 0.5f ? tClosest * (1.0f - (1.0f - 2.0f * u0) * (1.0f - 2.0f * u0)) : tClosest + (tMax - tClosest) * (2.0f * u0 - 1.0f) * (2.0f * u0 - 1.0f);
			t1 = u1 < 0.5f ? tClosest * (1.0f - (1.0f - 2.0f * u1) * (1.0f - 2.0f * u1)) : tClosest + (tMax - tClosest) * (2.0f * u1 - 1.0f) * (2.0f * u1 - 1.0f);
		}
		float dt = t1 - t0;
		float3 p = pos + dir * (0.5f * (t0 + t1));
		float3 sSR, sSM, sT;
		PhysSkyMath::SampleMedium(length(p) - d.rPlanet, d, sSR, sSM, sT);
		opticalDepth += sT * dt;
	}

	OutTex2D[tid.xy] = float4(exp(-opticalDepth), 1.0f);
}

#elif PASS_ID == 1
// Hillaire (2020) Isotropic Multi-Scattering LUT (32x32)
Texture2D<float4> TrLut : register(t0);
RWTexture2D<float4> OutTex2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= 32u || tid.y >= 32u)
		return;
	const SharedData::PhysSkyData d = SharedData::physSkyData;
	float2 uv = (float2(tid.xy) + 0.5f) / PhysSkyMath::kMsSize;
	float alt = lerp(d.rPlanet, d.rAtmosphere, uv.y);
	float cosSun = lerp(-0.414f, 1.0f, uv.x);
	float3 pos = float3(0.0f, 0.0f, alt);
	float3 sunDir = float3(0.0f, sqrt(max(0.0f, 1.0f - cosSun * cosSun)), cosSun);

	const uint kDirs = 64u;
	const uint kSteps = 20u;
	const float kIsoPhase = 0.25f * PhysSkyMath::kRcpPi;
	const float kGoldenAngle = 2.39996322973f;

	float3 lumTotal = 0.0f;
	float3 fMsTotal = 0.0f;

	[loop] for (uint s = 0u; s < kDirs; ++s)
	{
		float z = 1.0f - (2.0f * (float(s) + 0.5f)) / float(kDirs);
		float rXY = sqrt(max(0.0f, 1.0f - z * z));
		float phi = kGoldenAngle * float(s);
		float3 dir = float3(rXY * cos(phi), rXY * sin(phi), z);

		float tGround = PhysSkyMath::DistToGround(pos, dir, d.rPlanet);
		float tAtmos = PhysSkyMath::DistToAtmosphere(pos, dir, d.rAtmosphere);
		float tMax = tGround > 0.0f ? tGround : tAtmos;
		float dt = tMax / float(kSteps);

		float3 tr = 1.0f;
		float3 lum = 0.0f;
		float3 fMs = 0.0f;

		[loop] for (uint i = 0u; i < kSteps; ++i)
		{
			float3 p = pos + dir * ((float(i) + 0.5f) * dt);
			float3 sSR, sSM, sT;
			PhysSkyMath::SampleMedium(length(p) - d.rPlanet, d, sSR, sSM, sT);
			float3 trStep = exp(-sT * dt);
			float3 intFactor = (1.0f - trStep) / max(sT, 1e-12f);
			float3 sAll = sSR + sSM;

			float3 trSun = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, p, sunDir, d.diskAngularRadius.x, d);
			lum += tr * (sAll * kIsoPhase * trSun) * intFactor;
			fMs += tr * (sAll * intFactor);
			tr *= trStep;
		}

		if (tGround > 0.0f) {
			float3 hitP = normalize(pos + dir * tGround) * d.rPlanet;
			float nDotL = max(dot(normalize(hitP), sunDir), 0.0f);
			if (nDotL > 0.0f) {
				float3 trGround = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, hitP, sunDir, d.diskAngularRadius.x, d);
				lum += tr * (d.groundAlbedo * PhysSkyMath::kRcpPi) * trGround * nDotL;
			}
		}

		lumTotal += lum;
		fMsTotal += fMs;
	}

	float invDirs = 1.0f / float(kDirs);
	float3 psiMs = (lumTotal * invDirs) / max(1.0f - fMsTotal * invDirs, 0.05f);
	OutTex2D[tid.xy] = float4(psiMs, 1.0f);
}

#elif PASS_ID == 2
// Per-frame Sky-View LUT (192x108)
Texture2D<float4> TrLut : register(t0);
Texture2D<float4> MsLut : register(t1);
RWTexture2D<float4> OutTex2D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= 192u || tid.y >= 108u)
		return;
	const SharedData::PhysSkyData d = SharedData::physSkyData;
	float2 uv = (float2(tid.xy) + 0.5f) / float2(PhysSkyMath::kSkyViewW, PhysSkyMath::kSkyViewH);
	float3 rayDir = PhysSkyMath::SkyViewUvToDir(uv, d.rPlanet, d.zCameraPlanet);
	float3 pos = float3(0.0f, 0.0f, max(d.zCameraPlanet, d.rPlanet + 0.001f));

	float tGround = PhysSkyMath::DistToGround(pos, rayDir, d.rPlanet);
	float tAtmos = PhysSkyMath::DistToAtmosphere(pos, rayDir, d.rAtmosphere);
	bool hitGround = tGround > 0.0f;
	float tMax = hitGround ? tGround : tAtmos;

	float cosSun = dot(rayDir, d.sunDir);
	float phaseRSun = PhysSkyMath::RayleighPhase(cosSun);
	float phaseMSun = PhysSkyMath::CornetteShanksMiePhase(cosSun, d.aerosolPhaseG);

	float cosMoon = dot(rayDir, d.masserDir);
	float phaseRMoon = PhysSkyMath::RayleighPhase(cosMoon);
	float phaseMMoon = PhysSkyMath::CornetteShanksMiePhase(cosMoon, d.aerosolPhaseG);
	bool moonActive = any(d.masserColor > 1e-5f);

	const uint kSteps = 32u;
	float3 tr = 1.0f;
	float3 lum = 0.0f;

	[loop] for (uint i = 0u; i < kSteps; ++i)
	{
		float u0 = float(i) / float(kSteps);
		float u1 = float(i + 1u) / float(kSteps);
		float t0 = tMax * u0 * u0;
		float t1 = tMax * u1 * u1;
		float dt = t1 - t0;
		float3 p = pos + rayDir * (0.5f * (t0 + t1));
		float rP = max(length(p), d.rPlanet);
		float3 upP = p / rP;

		float3 sSR, sSM, sT;
		PhysSkyMath::SampleMedium(rP - d.rPlanet, d, sSR, sSM, sT);
		float3 trStep = exp(-sT * dt);
		float3 intFactor = (1.0f - trStep) / max(sT, 1e-12f);
		float3 sAll = sSR + sSM;

		float3 trSun = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, p, d.sunDir, d.diskAngularRadius.x, d);
		float3 psiSun = MsLut.SampleLevel(LinearClampSamp, PhysSkyMath::MsLutUv(rP, dot(upP, d.sunDir), d.rPlanet, d.rAtmosphere), 0).rgb;
		float3 inscatter = ((sSR * phaseRSun + sSM * phaseMSun) * trSun + sAll * psiSun) * d.sunlightColor;

		if (moonActive) {
			float3 trMoon = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, p, d.masserDir, d.diskAngularRadius.y, d);
			float3 psiMoon = MsLut.SampleLevel(LinearClampSamp, PhysSkyMath::MsLutUv(rP, dot(upP, d.masserDir), d.rPlanet, d.rAtmosphere), 0).rgb;
			inscatter += ((sSR * phaseRMoon + sSM * phaseMMoon) * trMoon + sAll * psiMoon) * d.masserColor;
		}

		lum += tr * inscatter * intFactor;
		tr *= trStep;
	}

	// Diffuse planet ground bounce keeps the lower hemisphere natural inside SkyReflectionCube.
	if (hitGround) {
		float3 hitP = normalize(pos + rayDir * tGround) * d.rPlanet;
		float3 nHit = normalize(hitP);
		float nDotL = max(dot(nHit, d.sunDir), 0.0f);
		float3 trGround = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, hitP, d.sunDir, d.diskAngularRadius.x, d);
		float3 psiGround = MsLut.SampleLevel(LinearClampSamp, PhysSkyMath::MsLutUv(d.rPlanet, dot(nHit, d.sunDir), d.rPlanet, d.rAtmosphere), 0).rgb;
		float3 groundIrr = (trGround * nDotL + psiGround) * d.sunlightColor;
		if (moonActive) {
			float nDotM = max(dot(nHit, d.masserDir), 0.0f);
			float3 trGM = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, hitP, d.masserDir, d.diskAngularRadius.y, d);
			groundIrr += trGM * nDotM * d.masserColor;
		}
		lum += tr * (d.groundAlbedo * PhysSkyMath::kRcpPi) * groundIrr;
	}

	// Subtle physical night airglow floor when sun dips below horizon.
	float nightFade = smoothstep(0.08f, -0.10f, d.sunDir.z);
	float nightScale = d.dirLightDisc.z;
	if (nightFade > 0.0f && nightScale > 0.0f) {
		float elevWeight = 0.45f + 0.55f * saturate(rayDir.z);
		float horizonWarm = exp(-abs(rayDir.z) * 10.0f);
		float3 airglow = float3(0.0045f, 0.0075f, 0.0160f) * elevWeight + float3(0.0020f, 0.0028f, 0.0045f) * horizonWarm;
		if (hitGround)
			airglow *= d.groundAlbedo * 1.5f;
		lum += airglow * nightFade * nightScale;
	}

	OutTex2D[tid.xy] = float4(max(lum, 0.0f), 1.0f);
}

#elif PASS_ID == 3
// Per-frame Frustum Aerial Perspective LUT (32x32x32)
Texture2D<float4> TrLut : register(t0);
Texture2D<float4> MsLut : register(t1);
RWTexture3D<float4> OutTex3D : register(u0);

[numthreads(8, 8, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= 32u || tid.y >= 32u)
		return;
	const SharedData::PhysSkyData d = SharedData::physSkyData;
	float2 uv = (float2(tid.xy) + 0.5f) / PhysSkyMath::kApSize;
	float2 ndc = float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f);
	float4 viewFar = mul(FrameBuffer::CameraProjInverse, float4(ndc, 0.5f, 1.0f));
	float3 rayView = normalize(viewFar.xyz / max(abs(viewFar.w), 1e-6f));
	float3 rayDir = normalize(FrameBuffer::ViewToWorld(rayView, false));
	float3 pos = float3(0.0f, 0.0f, max(d.zCameraPlanet, d.rPlanet + 0.001f));

	float cosSun = dot(rayDir, d.sunDir);
	float phaseRSun = PhysSkyMath::RayleighPhase(cosSun);
	float phaseMSun = PhysSkyMath::CornetteShanksMiePhase(cosSun, d.aerosolPhaseG);
	float cosMoon = dot(rayDir, d.masserDir);
	float phaseRMoon = PhysSkyMath::RayleighPhase(cosMoon);
	float phaseMMoon = PhysSkyMath::CornetteShanksMiePhase(cosMoon, d.aerosolPhaseG);
	bool moonActive = any(d.masserColor > 1e-5f);

	OutTex3D[uint3(tid.xy, 0u)] = float4(0.0f, 0.0f, 0.0f, 1.0f);
	float3 tr = 1.0f;
	float3 lum = 0.0f;

	[loop] for (uint k = 1u; k < 32u; ++k)
	{
		float d0 = PhysSkyMath::ApSliceToDistKm(float(k - 1u));
		float d1 = PhysSkyMath::ApSliceToDistKm(float(k));
		float subDt = (d1 - d0) * 0.5f;

		[unroll] for (uint s = 0u; s < 2u; ++s)
		{
			float dist = d0 + (float(s) + 0.5f) * subDt;
			float3 p = pos + rayDir * dist;
			float rP = max(length(p), d.rPlanet);
			float3 upP = p / rP;

			float3 sSR, sSM, sT;
			PhysSkyMath::SampleMedium(rP - d.rPlanet, d, sSR, sSM, sT);
			float3 trStep = exp(-sT * subDt);
			float3 intFactor = (1.0f - trStep) / max(sT, 1e-12f);
			float3 sAll = sSR + sSM;

			float3 trSun = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, p, d.sunDir, d.diskAngularRadius.x, d);
			float3 psiSun = MsLut.SampleLevel(LinearClampSamp, PhysSkyMath::MsLutUv(rP, dot(upP, d.sunDir), d.rPlanet, d.rAtmosphere), 0).rgb;
			float3 inscatter = ((sSR * phaseRSun + sSM * phaseMSun) * trSun + sAll * psiSun) * d.sunlightColor;

			if (moonActive) {
				float3 trMoon = PhysSkyMath::SampleTransmittanceToLight(TrLut, LinearClampSamp, p, d.masserDir, d.diskAngularRadius.y, d);
				float3 psiMoon = MsLut.SampleLevel(LinearClampSamp, PhysSkyMath::MsLutUv(rP, dot(upP, d.masserDir), d.rPlanet, d.rAtmosphere), 0).rgb;
				inscatter += ((sSR * phaseRMoon + sSM * phaseMMoon) * trMoon + sAll * psiMoon) * d.masserColor;
			}

			lum += tr * inscatter * intFactor;
			tr *= trStep;
		}

		float avgTr = saturate(dot(tr, float3(0.2126f, 0.7152f, 0.0722f)));
		OutTex3D[uint3(tid.xy, k)] = float4(max(lum, 0.0f), avgTr);
	}
}

#elif PASS_ID == 4
// Per-frame Horizon Ring LUT (256x1)
Texture2D<float4> SkyViewLut : register(t0);
RWTexture2D<float4> OutTex2D : register(u0);

[numthreads(64, 1, 1)]
void main(uint3 tid : SV_DispatchThreadID)
{
	if (tid.x >= 256u)
		return;
	const SharedData::PhysSkyData d = SharedData::physSkyData;
	float u = (float(tid.x) + 0.5f) / PhysSkyMath::kHorizonRingW;
	float az = u * PhysSkyMath::kTwoPi;
	float sinA, cosA;
	sincos(az, sinA, cosA);

	float3 acc = 0.0f;
	static const float kElevs[5] = { 0.005f, 0.015f, 0.030f, 0.050f, 0.075f };
	static const float kWeights[5] = { 0.30f, 0.28f, 0.20f, 0.14f, 0.08f };
	[unroll] for (uint i = 0u; i < 5u; ++i)
	{
		float sinE, cosE;
		sincos(kElevs[i], sinE, cosE);
		float3 dir = float3(cosE * cosA, cosE * sinA, sinE);
		float2 svUv = PhysSkyMath::SkyViewDirToUv(dir, d.rPlanet, d.zCameraPlanet);
		acc += PhysSkyMath::SampleSkyViewWrap(SkyViewLut, LinearClampSamp, svUv.x, svUv.y) * kWeights[i];
	}
	OutTex2D[uint2(tid.x, 0u)] = float4(max(acc, 0.0f), 1.0f);
}
#endif
