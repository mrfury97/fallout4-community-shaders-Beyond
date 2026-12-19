// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Hillaire (2020) / Bruneton (2017) atmospheric scattering helpers.
// All distances are in kilometers and scattering/extinction coefficients are in km^-1.
#ifndef FO4_PHYSICAL_SKY_COMMON_HLSLI
#define FO4_PHYSICAL_SKY_COMMON_HLSLI

namespace PhysSkyMath
{
	static const float kPi = 3.14159265359f;
	static const float kRcpPi = 0.31830988618f;
	static const float kTwoPi = 6.28318530718f;
	static const float kGameUnitToKm = 1.0f / 70000.0f;

	static const float kTrW = 256.0f;
	static const float kTrH = 64.0f;
	static const float kMsSize = 32.0f;
	static const float kSkyViewW = 192.0f;
	static const float kSkyViewH = 108.0f;
	static const float kApSize = 32.0f;
	static const float kApMaxDistKm = 12.0f;
	static const float kHorizonRingW = 256.0f;

	// Returns (tNear, tFar) for a ray against a sphere centered at origin, or (-1, -1) on miss.
	float2 RaySphereIntersect(float3 ro, float3 rd, float radius)
	{
		float b = dot(ro, rd);
		float c = dot(ro, ro) - radius * radius;
		float disc = b * b - c;
		if (disc < 0.0f)
			return float2(-1.0f, -1.0f);
		float s = sqrt(max(disc, 0.0f));
		return float2(-b - s, -b + s);
	}

	float DistToAtmosphere(float3 ro, float3 rd, float rAtmos)
	{
		float2 hit = RaySphereIntersect(ro, rd, rAtmos);
		return max(hit.y, 0.0f);
	}

	float DistToGround(float3 ro, float3 rd, float rPlanet)
	{
		float2 hit = RaySphereIntersect(ro, rd, rPlanet);
		return hit.x > 0.0f ? hit.x : -1.0f;
	}

	void SampleMedium(
		float altitudeKm,
		SharedData::PhysSkyData d,
		out float3 sigmaSR,
		out float3 sigmaSM,
		out float3 sigmaT)
	{
		float h = max(altitudeKm, 0.0f);
		float dR = exp(-h / max(d.rayleighFalloff, 1e-4f));
		float dM = exp(-h / max(d.aerosolFalloff, 1e-4f));
		float dO = max(0.0f, 1.0f - abs(h - d.ozoneAltitude) / max(d.ozoneThickness, 1e-4f));

		sigmaSR = dR * d.rayleighScatter;
		sigmaSM = dM * d.aerosolScatter;
		float3 sigmaAM = dM * d.aerosolAbsorption;
		float3 sigmaAO = dO * d.ozoneAbsorption;
		sigmaT = sigmaSR + sigmaSM + sigmaAM + sigmaAO;
	}

	float RayleighPhase(float cosTheta)
	{
		return (3.0f / (16.0f * kPi)) * (1.0f + cosTheta * cosTheta);
	}

	float CornetteShanksMiePhase(float cosTheta, float g)
	{
		float gc = clamp(g, -0.95f, 0.95f);
		float g2 = gc * gc;
		float num = 3.0f * (1.0f - g2) * (1.0f + cosTheta * cosTheta);
		float denom = 8.0f * kPi * (2.0f + g2) * pow(max(1.0f + g2 - 2.0f * gc * cosTheta, 1e-4f), 1.5f);
		return num / max(denom, 1e-6f);
	}

	// Bruneton (2017) transmittance LUT parameterization.
	float2 TrLutUv(float r, float mu, float rPlanet, float rAtmos)
	{
		float rClamped = clamp(r, rPlanet, rAtmos);
		float hAtmos = sqrt(max((rAtmos - rPlanet) * (rAtmos + rPlanet), 0.0f));
		float rho = sqrt(max((rClamped - rPlanet) * (rClamped + rPlanet), 0.0f));
		float muClamped = max(mu, -rho / max(rClamped, 1e-4f));
		float rMu = rClamped * muClamped;
		float dist = max(0.0f, sqrt(max(rMu * rMu + (rAtmos - rClamped) * (rAtmos + rClamped), 0.0f)) - rMu);
		float dMin = rAtmos - rClamped;
		float dMax = rho + hAtmos;
		float2 u = saturate(float2((dist - dMin) / max(dMax - dMin, 1e-4f), rho / max(hAtmos, 1e-4f)));
		float2 texel = 1.0f / float2(kTrW, kTrH);
		return 0.5f * texel + u * (1.0f - texel);
	}

	void TrLutParamsFromUv(float2 uv, float rPlanet, float rAtmos, out float r, out float mu)
	{
		float2 texel = 1.0f / float2(kTrW, kTrH);
		float2 u = saturate((uv - 0.5f * texel) / (1.0f - texel));
		float h2 = max((rAtmos - rPlanet) * (rAtmos + rPlanet), 0.0f);
		float h = sqrt(h2);
		float rho = h * u.y;
		r = clamp(sqrt(rPlanet * rPlanet + rho * rho), rPlanet, rAtmos);
		float dMin = rAtmos - r;
		float dMax = rho + h;
		float dist = lerp(dMin, dMax, u.x);
		mu = dist > 1e-4f ? (h2 - rho * rho - dist * dist) / (2.0f * r * dist) : 1.0f;
		mu = clamp(mu, -rho / max(r, 1e-4f), 1.0f);
	}

	float3 SampleTransmittanceToLight(
		Texture2D<float4> trLut,
		SamplerState samp,
		float3 posPlanet,
		float3 lightDir,
		float angularRadius,
		SharedData::PhysSkyData d)
	{
		float r = max(length(posPlanet), d.rPlanet);
		float sinH = saturate(d.rPlanet / r);
		float cosH = -sqrt(max(0.0f, 1.0f - sinH * sinH));
		float mu = dot(posPlanet, lightDir) / r;
		float discW = max(sin(angularRadius) * sinH, 1e-5f);
		float vis = smoothstep(-discW, discW, mu - cosH);
		float3 result = float3(0.0f, 0.0f, 0.0f);
		if (vis > 0.0f) {
			result = trLut.SampleLevel(samp, TrLutUv(r, mu, d.rPlanet, d.rAtmosphere), 0).rgb * vis;
		}
		return result;
	}

	float2 MsLutUv(float r, float cosSunZenith, float rPlanet, float rAtmos)
	{
		const float cosHorMin = -0.414f;
		float2 uv = float2(
			saturate((cosSunZenith - cosHorMin) / (1.0f - cosHorMin)),
			saturate((r - rPlanet) / max(rAtmos - rPlanet, 1e-4f)));
		float halfTex = 0.5f / kMsSize;
		return clamp(uv, halfTex, 1.0f - halfTex);
	}

	float HorizonZenithAngle(float rPlanet, float zCam)
	{
		float r = max(zCam, rPlanet);
		float d = sqrt(max(0.0f, (r - rPlanet) * (r + rPlanet)));
		return acos(clamp(-d / max(r, 1e-4f), -1.0f, 0.0f));
	}

	float2 SkyViewDirToUv(float3 rayDir, float rPlanet, float zCam)
	{
		float az = (abs(rayDir.x) + abs(rayDir.y)) > 1e-6f ? atan2(rayDir.y, rayDir.x) : 0.0f;
		float u = frac(az / kTwoPi);
		float zenith = acos(clamp(rayDir.z, -1.0f, 1.0f));
		float horizon = HorizonZenithAngle(rPlanet, zCam);
		float v = zenith <= horizon
			? 0.5f * (1.0f - sqrt(saturate(1.0f - zenith / max(horizon, 1e-4f))))
			: 0.5f + 0.5f * sqrt(saturate((zenith - horizon) / max(kPi - horizon, 1e-4f)));
		float vTex = (0.5f + v * (kSkyViewH - 1.0f)) / kSkyViewH;
		return float2(u, saturate(vTex));
	}

	float3 SkyViewUvToDir(float2 uv, float rPlanet, float zCam)
	{
		float az = uv.x * kTwoPi;
		float vNorm = saturate((uv.y * kSkyViewH - 0.5f) / (kSkyViewH - 1.0f));
		float horizon = HorizonZenithAngle(rPlanet, zCam);
		float zenith;
		if (vNorm < 0.5f) {
			float k = 1.0f - 2.0f * vNorm;
			zenith = horizon * (1.0f - k * k);
		} else {
			float k = 2.0f * vNorm - 1.0f;
			zenith = horizon + (kPi - horizon) * (k * k);
		}
		float sinZ, cosZ, sinA, cosA;
		sincos(zenith, sinZ, cosZ);
		sincos(az, sinA, cosA);
		return float3(sinZ * cosA, sinZ * sinA, cosZ);
	}

	// Seamless horizontal wrap using a CLAMP sampler across the azimuth 0/1 boundary.
	float3 SampleSkyViewWrap(Texture2D<float4> skyView, SamplerState samp, float u01, float v)
	{
		float u = frac(u01);
		float halfTex = 0.5f / kSkyViewW;
		float3 result;
		if (u < halfTex) {
			float t = 0.5f + u * kSkyViewW;
			float3 a = skyView.SampleLevel(samp, float2(1.0f - halfTex, v), 0).rgb;
			float3 b = skyView.SampleLevel(samp, float2(halfTex, v), 0).rgb;
			result = lerp(a, b, saturate(t));
		} else if (u > 1.0f - halfTex) {
			float t = (u - (1.0f - halfTex)) * kSkyViewW;
			float3 a = skyView.SampleLevel(samp, float2(1.0f - halfTex, v), 0).rgb;
			float3 b = skyView.SampleLevel(samp, float2(halfTex, v), 0).rgb;
			result = lerp(a, b, saturate(t));
		} else {
			result = skyView.SampleLevel(samp, float2(u, v), 0).rgb;
		}
		return result;
	}

	float3 SampleHorizonRingWrap(Texture2D<float4> ringTex, SamplerState samp, float u01)
	{
		float u = frac(u01);
		float halfTex = 0.5f / kHorizonRingW;
		float3 result;
		if (u < halfTex || u > 1.0f - halfTex) {
			float dist = u < halfTex ? (0.5f + u * kHorizonRingW) : ((u - (1.0f - halfTex)) * kHorizonRingW);
			float3 a = ringTex.SampleLevel(samp, float2(1.0f - halfTex, 0.5f), 0).rgb;
			float3 b = ringTex.SampleLevel(samp, float2(halfTex, 0.5f), 0).rgb;
			result = lerp(a, b, saturate(dist));
		} else {
			result = ringTex.SampleLevel(samp, float2(u, 0.5f), 0).rgb;
		}
		return result;
	}

	float ApSliceToDistKm(float slice)
	{
		float t = slice / (kApSize - 1.0f);
		return kApMaxDistKm * t * t;
	}

	float ApDistKmToUvW(float distKm)
	{
		float d = clamp(distKm, 0.0f, kApMaxDistKm);
		float slice = min(floor(sqrt(d / kApMaxDistKm) * (kApSize - 1.0f)), kApSize - 2.0f);
		float d0 = ApSliceToDistKm(slice);
		float d1 = ApSliceToDistKm(slice + 1.0f);
		float fracDist = saturate((d - d0) / max(d1 - d0, 1e-6f));
		return (slice + fracDist + 0.5f) / kApSize;
	}

	// Hestroffer (1998) RGB solar limb darkening (680, 550, 440 nm).
	float3 SolarLimbDarkening(float normRadius)
	{
		float mu = sqrt(saturate(1.0f - normRadius * normRadius));
		float mu2 = mu * mu;
		float mu3 = mu2 * mu;
		float mu4 = mu2 * mu2;
		float mu5 = mu4 * mu;
		float3 a0 = float3(0.34685f, 0.26073f, 0.15248f);
		float3 a1 = float3(1.37539f, 1.27428f, 1.38517f);
		float3 a2 = float3(-2.04425f, -1.30352f, -1.49615f);
		float3 a3 = float3(2.70493f, 1.47085f, 1.99886f);
		float3 a4 = float3(-1.94290f, -0.96618f, -1.48155f);
		float3 a5 = float3(0.55999f, 0.26384f, 0.44119f);
		return max(a0 + a1 * mu + a2 * mu2 + a3 * mu3 + a4 * mu4 + a5 * mu5, 0.0f);
	}
}

#endif  // FO4_PHYSICAL_SKY_COMMON_HLSLI
