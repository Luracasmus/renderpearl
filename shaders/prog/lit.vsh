#include "/prelude/core.glsl"

#ifdef EMISSIVE_REDSTONE_BLOCK
#endif
#ifdef EMISSIVE_EMERALD_BLOCK
#endif
#ifdef EMISSIVE_LAPIS_BLOCK
#endif
#ifdef SM
#endif

#include "/lib/mmul.glsl"
#include "/lib/luminance.glsl"
#include "/lib/norm_light_level.glsl"
#include "/lib/mv_inv.glsl"

in vec2 mc_midTexCoord;
uniform sampler2D gtexture;

#ifdef SM_ACTIVE
	uniform mat4 shadowModelView;

	#include "/lib/sm/distort.glsl"
#endif

#ifdef HAND
	uniform int handLightPackedLR;

	#if HAND_LIGHT
		#include "/buf/hlq.glsl"
		#include "/lib/srgb.glsl"
	#endif
#endif

#ifdef TERRAIN
	in vec2 mc_Entity;
	in vec4 at_midBlock;
#endif

#ifdef ENTITY_COLOR
	uniform vec4 entityColor;
#endif

#ifndef NO_NORMAL
	in vec4 at_tangent;

	#include "/lib/octa_enc.glsl"
#endif

out
#include "/lib/v_data_lit.glsl"

void main() {
	immut vec3 view = rot_trans_mmul(mat4(gl_ModelViewMatrix), vec3(gl_Vertex));
	immut vec4 clip = (
		#ifdef HAND
			mat4(gl_ProjectionMatrix) * vec4(view, 1.0) // Required for the swaying/bobbing animation.
		#else
			proj_mmul(mat4(gl_ProjectionMatrix), view)
		#endif
	);
	gl_Position = clip;

	v.coord = rot_trans_mmul(mat4(gl_TextureMatrix[0]), vec2(gl_MultiTexCoord0));

	immut vec2 mid_coord = mc_midTexCoord;
	immut u16vec2 texels = u16vec2(fma(abs(v.coord - mid_coord), vec2(2 * textureSize(gtexture, 0)), vec2(0.5)));
	v.uint2x16_face_tex_size = packUint2x16(texels);
	v.unorm2x16_mid_coord = packUnorm2x16(mid_coord);

	f16vec4 color_alpha_or_ao = f16vec4(gl_Color);
	#ifdef ENTITY_COLOR
		immut f16vec4 entity_color = f16vec4(entityColor);
		color_alpha_or_ao.rgb = mix(color_alpha_or_ao.rgb, entity_color.rgb, entity_color.a);
	#endif

	#ifdef NO_NORMAL
		immut f16vec3 w_normal = f16vec3(mvInv2); // == MV_INV * vec3(0.0, 0.0, 1.0)
		v.misc_packed = 0u; // TODO: Optimize more.
	#else
		immut mat3 normal_model_view_inverse = MV_INV * mat3(gl_NormalMatrix);
		immut f16vec3 w_normal = f16vec3(normal_model_view_inverse * normalize(vec3(gl_Normal)));
		immut f16vec3 w_tangent = f16vec3(normal_model_view_inverse * normalize(at_tangent.xyz));

		v.snorm4x8_octa_tangent_normal = packSnorm4x8(f16vec4(octa_encode(w_tangent), octa_encode(w_normal)));

		// Pack handedness.
		v.misc_packed = (floatBitsToUint(at_tangent.w) >> 31u) << 4u; // The sign bit.
	#endif

	#ifdef TERRAIN
		v.ao = saturate(fma(color_alpha_or_ao.a, float16_t(1.0 / (1.0 - min_vanilla_ao)), float16_t(-min_vanilla_ao))); // Scale AO range to full [0, 1].
		v.tint = vec3(color_alpha_or_ao.rgb);

		immut float16_t emission = max(float16_t(mc_Entity.x), float16_t(at_midBlock.w));
		v.misc_packed |= uint(emission + float16_t(0.5));
		// float16_t norm_emission = min(emission / float16_t(15.0), float16_t(1.0));
		// v.light.x = float(min(fma(float16_t(norm_emission), float16_t(0.3), max(float16_t(v.light.x), norm_emission)), float16_t(1.0)));

		float16_t alpha = float16_t(
			#ifdef IRIS_FEATURE_FADE_VARIABLE
				mc_chunkFade // `mc_chunkFade` is patched in by Iris.
			#else
				1.0
			#endif
		);

		#ifdef TRANSLUCENT
			immut bool is_fluid = mc_Entity.y == 1.0;
			if (is_fluid) {
				alpha *= float16_t(WATER_OPACITY * 0.01);
				v.misc_packed |= 0x80000000u; // Pack `is_water_or_metal` (set last bit to 1).
			}
		#else
			immut bool is_metal = abs(mc_Entity.x) < 0.1; // `mc_Entity.x == 0.0`.
			if (is_metal) {
				v.misc_packed |= 0x80000000u; // Pack `is_water_or_metal` (set last bit to 1).
			}
		#endif
	#else
		#ifdef TRANSLUCENT
			immut float16_t alpha = color_alpha_or_ao.a;
		#endif

		v.unorm4x8_tint_zero = packUnorm4x8(f16vec4(color_alpha_or_ao.rgb, 0.0));

		#ifdef HAND
			immut bool is_right = view.x > 0.0;
			immut u16vec2 hand_light_lr = unpackUint2x16(uint(handLightPackedLR));
			immut uint16_t this_hand_light = is_right ? hand_light_lr.y : hand_light_lr.x;
			v.misc_packed |= uint(this_hand_light);

			#if HAND_LIGHT
				if (this_hand_light != uint16_t(0u) && abs(view.x) > 0.3) { // Use a margin around the center to not register e.g. a swinging sword as being on the opposite side.
					// Scale and round to fit packing.
					immut u16vec3 scaled_color = u16vec3(fma(
						linear(color_alpha_or_ao.rgb * f16vec3(textureLod(gtexture, mix(v.coord, mid_coord, 0.5), 3.0).rgb)),
						f16vec3(hand_light_pack_scale),
						f16vec3(0.5)
					));

					uint rg = packUint2x16(scaled_color.rg);
					uint b_count = packUint2x16(u16vec2(scaled_color.g, uint16_t(1u))); // The second component is just 1, to count the number of times we're adding to the sum.

					if (is_right) {
						#ifdef SUBGROUP_ENABLED
							rg = subgroupAdd(rg);
							b_count = subgroupAdd(b_count);

							if (subgroupElect())
						#endif
						{
							atomicAdd(hlq.uint2x16_right.x, rg);
							atomicAdd(hlq.uint2x16_right.y, b_count);
						}
					} else {
						#ifdef SUBGROUP_ENABLED
							rg = subgroupAdd(rg);
							b_count = subgroupAdd(b_count);

							if (subgroupElect())
						#endif
						{
							atomicAdd(hlq.uint2x16_left.x, rg);
							atomicAdd(hlq.uint2x16_left.y, b_count);
						}
					}
				}
			#endif
		#endif
	#endif

	#ifndef CLRWL
		#if defined TERRAIN || defined TRANSLUCENT
			v.misc_packed = bitfieldInsert(
				v.misc_packed,
				uint(min(uint16_t(fma(alpha, float16_t(2047.0), float16_t(0.5))), uint16_t(2047u))), // Scale and round from (0.0, 1.0] to [0, 2047].
				5, 11
			); // Pack alpha.
		#endif

		#ifdef TERRAIN
			v.light = vec2(norm_light_level());
		#else
			v.float2x16_light = packFloat2x16(norm_light_level());
		#endif
	#endif

	#ifdef SM_ACTIVE
		immut vec3 pe = MV_INV * view;
		immut f16vec3 f16_pe = f16vec3(pe);
		immut f16vec3 abs_pe = abs(f16_pe);
		immut float16_t chebyshev_dist = max3(abs_pe.x, abs_pe.y, abs_pe.z);

		if (chebyshev_dist < float16_t(shadowDistance * shadowDistanceRenderMul)) {
			immut vec2 s_ndc = shadow_proj_scale.x * (mat3x2(shadowModelView) * (pe + mvInv3) + shadowModelView[3].xy);
			v.s_distortion = distortion(s_ndc);
		}
	#endif
}
