shader_type spatial;
// Dims the real-world camera behind the eye buffer in MR passthrough.
// Drawn in the transparent pass with a positive sorting_offset so it lies beneath
// transparent video surfaces and UI; opaque video/scene pixels reject it by depth.
render_mode unshaded, cull_front, depth_draw_never, blend_mix, shadows_disabled, fog_disabled;

uniform float blackness : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	ALBEDO = vec3(0.0);
	ALPHA = blackness;
}
