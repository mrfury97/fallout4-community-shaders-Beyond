// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "Render/ShaderDefineProvider.h"

namespace cs::features::volumetric_clouds_shader
{
	inline const engine::ShaderDefineDeclaration kShaderDefines{
		"VOLUMETRIC_CLOUDS",
		{
			engine::ShaderInjectionTarget::kBsSky,
			engine::ShaderInjectionTarget::kBsdfLight,
			engine::ShaderInjectionTarget::kBsWater,
			engine::ShaderInjectionTarget::kEffect
		}
	};

	inline const engine::RegisterShaderContribution kRegisterShaderContribution{ "VolumetricClouds", kShaderDefines };
}
