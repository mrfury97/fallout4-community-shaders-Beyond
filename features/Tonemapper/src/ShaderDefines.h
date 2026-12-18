#pragma once

#include "Render/ShaderDefineProvider.h"

namespace cs::features::tonemapper_shader
{
	inline const engine::ShaderDefineDeclaration kShaderDefines{
		"CUSTOM_TONEMAPPER",
		{ engine::ShaderInjectionTarget::kImageSpace }
	};

	inline const engine::RegisterShaderContribution kRegisterShaderContribution{ "Tonemapper", kShaderDefines };
}
