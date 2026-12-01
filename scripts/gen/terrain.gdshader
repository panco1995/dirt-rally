shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// 地形材质：从赛道中心向外分四层色带，让"哪条才是赛道"一眼可辨。
//   [0, road_half_width]          深棕泥土路面
//   [road_half_width, +edge_w]    高可视橙色连续边线
//   路肩带                        浅色碎石过渡带
//   更远处                        黄沙地
// 距离通过 UV2.x 传入（0=赛道中心，越大越远），避免多面片接缝。

uniform sampler2D sand_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D dirt_tex : source_color, filter_linear_mipmap, repeat_enable;

uniform float sand_scale = 0.08;
uniform float dirt_scale = 0.12;
uniform float road_half_width = 4.0;   // 赛道平直区半宽
uniform float road_fade = 3.4;         // 泥土 -> 沙地 过渡宽度
uniform float specular_amount = 0.08;

uniform vec3 shoulder_color : source_color = vec3(0.80, 0.75, 0.60);  // 路肩碎石带
uniform vec3 edge_color : source_color = vec3(0.96, 0.42, 0.07);       // 赛道边线
uniform float edge_width = 1.0;        // 边线宽度（米）
uniform float edge_strength = 0.88;    // 边线不透明度

vec3 triplanar(sampler2D tex, vec3 p, vec3 n, float scale) {
	vec3 bw = pow(abs(n), vec3(4.0));
	bw /= (bw.x + bw.y + bw.z);
	vec3 cx = texture(tex, p.zy * scale).rgb;
	vec3 cy = texture(tex, p.xz * scale).rgb;
	vec3 cz = texture(tex, p.xy * scale).rgb;
	return cx * bw.x + cy * bw.y + cz * bw.z;
}

void fragment() {
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 wnrm = normalize(mat3(MODEL_MATRIX) * NORMAL);

	vec3 sand = triplanar(sand_tex, wpos, wnrm, sand_scale);
	vec3 dirt = triplanar(dirt_tex, wpos, wnrm, dirt_scale);

	float d = UV2.x;

	// --- 1) 泥土 -> 沙地 的基础过渡 ---
	float m = smoothstep(road_half_width, road_half_width + road_fade, d);
	vec3 base = mix(dirt, sand, m);

	// --- 2) 路肩碎石带：泥土与沙地之间压出一圈浅色带 ---
	float sh_center = road_half_width + 2.3;
	float sh = 1.0 - smoothstep(0.0, 1.25, abs(d - sh_center));
	base = mix(base, shoulder_color, sh * 0.62);

	// --- 3) 橙色连续边线：赛道内外两侧各一条，画出明确边界 ---
	float e_center = road_half_width + edge_width * 0.5;
	float e = 1.0 - smoothstep(edge_width * 0.34, edge_width * 0.60, abs(d - e_center));
	// 远处边线过窄会闪烁，随距离淡出（远处靠标柱提供方位）
	float fade = 1.0 - smoothstep(70.0, 150.0, length((VIEW_MATRIX * vec4(wpos, 1.0)).xyz));
	base = mix(base, edge_color, e * edge_strength * fade);

	ALBEDO = base * COLOR.rgb;
	ROUGHNESS = 1.0;
	METALLIC = 0.0;
	SPECULAR = specular_amount;
}
