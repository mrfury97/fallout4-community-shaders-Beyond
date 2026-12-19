// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "Render/ShaderDefineProvider.h"

namespace cs::features::volumetric_fog_shader
{
	inline const engine::ShaderDefineDeclaration kShaderDefines{
		"VOLUMETRIC_FOG",
		{
			engine::ShaderInjectionTarget::kBsdfComposite,
			engine::ShaderInjectionTarget::kBsWater,
			engine::ShaderInjectionTarget::kEffect,
			engine::ShaderInjectionTarget::kDistantTree
		}
	};

	inline const engine::RegisterShaderContribution kRegisterShaderContribution{ "VolumetricFog", kShaderDefines };
}
