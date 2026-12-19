// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include "Render/ShaderDefineProvider.h"

namespace cs::features::physical_sky_shader
{
	inline const engine::ShaderDefineDeclaration kShaderDefines{
		"PHYSICAL_SKY",
		{
			engine::ShaderInjectionTarget::kBsSky,
			engine::ShaderInjectionTarget::kBsdfComposite,
			engine::ShaderInjectionTarget::kBsWater,
			engine::ShaderInjectionTarget::kDistantTree
		}
	};

	inline const engine::RegisterShaderContribution kRegisterShaderContribution{ "PhysicalSky", kShaderDefines };
}
