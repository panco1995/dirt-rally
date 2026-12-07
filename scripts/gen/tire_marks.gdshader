shader_type spatial;
render_mode blend_mix, cull_disabled, depth_draw_never, shadows_disabled;

// 胎痕：一片一片贴地的小方块，叠在一起连成一条连续的痕。
//
// 褪色在 **GPU** 上算：每块的「出生时间」存在 MultiMesh 的实例自定义数据里，
// shader 拿 now - 出生时间 得到还剩多少不透明度。
// 这样 CPU 一帧只写新加的那几块，不用遍历全部实例去改透明度 ——
// 后者在这个数量级上会直接把帧率拖垮。
//
// 不用 unshaded：胎痕要跟路面吃到一样的光照，
// 不然在阳光下会显得像贴上去的一张黑纸。

varying float v_fade;
varying float v_strength;

uniform float now = 0.0;         // 场景当前时间（秒）
uniform float lifetime = 12.0;   // 一道胎痕存在多久
uniform vec3 tint : source_color = vec3(0.115, 0.075, 0.048);
uniform float edge_soft = 0.55;  // 边缘柔化（0..1，越大越软）

void vertex() {
	float age = now - INSTANCE_CUSTOM.x;
	v_fade = clamp(1.0 - age / lifetime, 0.0, 1.0);
	v_strength = INSTANCE_CUSTOM.y;
}

void fragment() {
	// 每块是个软边椭圆：方块之间自然重叠，柔化之后连成一条连续的痕，
	// 而且车轮突然改变方向时不会拉出难看的尖角。
	vec2 p = (UV - vec2(0.5)) * 2.0;
	float a = smoothstep(1.0, edge_soft, length(p));
	ALBEDO = tint;
	ALPHA = v_strength * v_fade * a;
}
