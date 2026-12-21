readonly
#include "/buf/ll.glsl"

void get_light_basic(uint16_t i, vec3 pos_offset, out uint light_data, out f16vec3 light_pos, out float16_t offset_intensity) {
	light_data = ll.data[i];

	light_pos = f16vec3(vec3(
		light_data & 511u,
		bitfieldExtract(light_data, 9, 9),
		bitfieldExtract(light_data, 18, 9)
	) + pos_offset);

	offset_intensity = float16_t(bitfieldExtract(light_data, 27, 4)) + float16_t(0.5);
}

void get_light_misc(uint16_t i, uint light_data, out f16vec3 light_color, out bool is_wide) {
	is_wide = light_data >= 0x80000000u;

	#ifdef INT16
		immut uint16_t packed_light_color = ll.color[i];
		light_color = f16vec3(
			(packed_light_color >> uint16_t(6u)) & uint16_t(31u),
			packed_light_color & uint16_t(63u),
			(packed_light_color >> uint16_t(11u))
		);
	#else
		immut uint packed_light_color = bitfieldExtract(ll.color[i/2u], int(16u * (i & 1u)), 16);
		light_color = f16vec3(
			bitfieldExtract(uint(packed_light_color), 6, 5),
			packed_light_color & uint16_t(63u),
			(packed_light_color >> uint16_t(11u))
		);
	#endif
}

void sample_ll_block_light(
	inout f16vec3 specular,
	inout f16vec3 diffuse,
	float16_t offset_intensity, // `offset_intensity == intensity + 0.5` to account for the distance from the light source to the edge of the block it belongs to, where the falloff actually starts in vanilla lighting.
	f16vec3 w_face_normal,
	float16_t ind_bl,
	f16vec3 w_rel_light,
	float16_t mhtn_dist,
	f16vec3 light_color,
	bool is_wide,
	BrdfReceiver rec
) {
	immut float16_t sq_dist_light = dot(w_rel_light, w_rel_light);
	immut f16vec3 n_w_rel_light = w_rel_light * inversesqrt(sq_dist_light);

	// Make minimum falloff that of a block away of the light source when the "wide" flag (most significant bit) is set,
	// otherwise, make it half a block away (sqrt(0.25), the edge of the light source block).
	immut float16_t falloff = float16_t(1.0) / (
		max(sq_dist_light, is_wide ? float16_t(1.0) : float16_t(0.25))
	);

	immut float16_t light_level = offset_intensity - mhtn_dist;
	immut float16_t intensity = offset_intensity - float16_t(0.5);
	float16_t brightness = intensity * falloff;
	brightness *= smoothstep(float16_t(0.0), float16_t(LL_FALLOFF_MARGIN), light_level);
	brightness /= min(light_level, float16_t(15.0)) * float16_t(1.0/15.0); // Compensate for multiplication with 'light.x' later on, in order to make the falloff follow the inverse square law as much as possible.

	light_color *= brightness;

	immut float16_t tex_n_dot_l = dot(rec.normal, n_w_rel_light);

	f16vec3 this_specular = f16vec3(0.0);
	f16vec3 this_diffuse = ind_bl.xxx; // Very fake GI.

	if (min(tex_n_dot_l, dot(w_face_normal, n_w_rel_light)) > min_n_dot_l) {
		brdf(rec, tex_n_dot_l, n_w_rel_light, this_specular, this_diffuse);
	}

	specular = fma(this_specular, light_color, specular);
	diffuse = fma(this_diffuse, light_color, diffuse);
}

f16vec3 mix_ll_block_light(f16vec3 fallback_block_light, float16_t chebyshev_dist, float16_t block_light_level, f16vec3 reflected) {
	// Undo the multiplication from packing light color and brightness.
	const vec3 packing_scale = vec3(15u * uvec3(31u, 63u, 31u));
	immut f16vec3 ll_block_light = f16vec3(1.0 / packing_scale) * block_light_level * reflected;

	// Mix based on distance.
	return mix(ll_block_light, fallback_block_light, smoothstep(ll_dist - float16_t(15.0), ll_dist, chebyshev_dist));
}
