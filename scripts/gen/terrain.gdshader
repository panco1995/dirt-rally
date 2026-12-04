shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// 地形材质：从赛道中心向外分四层色带，让"哪条才是赛道"一眼可辨。
//   [0, road_half_width]          深棕泥土路面
//   [road_half_width, +edge_w]    高可视橙色连续边线
//   路肩带                        浅色碎石过渡带
//   更远处                        黄沙地
// 距离通过 UV2.x 传入（0=赛道中心，越大越远），避免多面片接缝。
//
// 路面泥土与沙地都用「赛道空间 UV」，不是世界坐标投影：
//   原来用三平面投影（世界 XZ 平面），纹理方向跟着世界轴走。
//   赛道一圈里切线相对世界 X 轴转了 176°，
//   于是纹理相对车身会旋转 176°——视觉上就是「材质随位置变化」。
//   现在改成沿赛道里程 + 横向偏移来采样，纹理始终顺着赛道走；
//   路面和沙地共用同一个参照系，转弯时整片场景不再相对车身拧动。

uniform sampler2D sand_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D dirt_tex : source_color, filter_linear_mipmap, repeat_enable;

uniform float sand_scale = 0.08;
uniform float dirt_scale = 0.12;
// 赛道总长（米），用于把单位圆角度还原成里程。
// 默认值只是占位（沙漠图 1050 m），运行时由 WorldGen.build_terrain 覆盖成实际赛道长度。
uniform float track_length = 1050.0;
uniform float road_half_width = 4.0;   // 赛道平直区半宽
uniform float road_fade = 3.4;         // 泥土 -> 沙地 过渡宽度
uniform float specular_amount = 0.08;

uniform vec3 shoulder_color : source_color = vec3(0.80, 0.75, 0.60);  // 路肩碎石带
uniform vec3 edge_color : source_color = vec3(0.96, 0.42, 0.07);       // 赛道边线
uniform float edge_width = 1.0;        // 边线宽度（米）
uniform float edge_strength = 0.88;    // 边线不透明度

// 赛道空间采样：沿赛道里程（纵向）+ 横向偏移（横向）。
//
// 顶点里存的是里程的单位圆编码 (cos, sin)：
//   UV.y = cos(TAU * 里程 / 赛道长)
//   UV2.y = sin(TAU * 里程 / 赛道长)
// 这样闭合赛道在起点/终点处的里程跳变不会在网格插值里变成"贴图来回刷"。
//
// 注意：Godot 的 shader 用户函数里读不到 varying（UV/UV2），
// 所以 UV / UV2 必须由 fragment() 传进来。
vec3 track_sample(sampler2D tex, vec2 uv, vec2 uv2, float scale) {
	// 一圈正好整数块贴图：这样赛道首尾的贴图能严丝合缝对上
	float tiles = track_length * scale;
	float ang = atan(uv2.y, uv.y);                  // (-PI, PI]
	float v = ang * (tiles / TAU);                  // 纵向：贴图块坐标
	float u = uv.x * scale;                         // 横向：到中心线的米数

	// 手动给 mipmap 梯度：ang 在 ±PI 处会跳变，GPU 自动求导会在那一格算出
	// 巨大的屏幕空间导数，直接把那一格掉到最小 mip（出现一条模糊亮线）。
	// 用 (cos, sin) 的导数反解角度导数，跳变处也不会炸。
	vec2 cs = vec2(uv.y, uv2.y);
	vec2 dcs_x = dFdx(cs);
	vec2 dcs_y = dFdy(cs);
	float inv = 1.0 / max(dot(cs, cs), 1e-6);
	float dang_x = (cs.x * dcs_x.y - cs.y * dcs_x.x) * inv;
	float dang_y = (cs.x * dcs_y.y - cs.y * dcs_y.x) * inv;
	float dv_x = dang_x * (tiles / TAU);
	float dv_y = dang_y * (tiles / TAU);
	float du_x = dFdx(u);
	float du_y = dFdy(u);
	return textureGrad(tex, vec2(u, v), vec2(du_x, dv_x), vec2(du_y, dv_y)).rgb;
}

void fragment() {
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;

	vec3 sand = track_sample(sand_tex, UV, UV2, sand_scale);
	vec3 dirt = track_sample(dirt_tex, UV, UV2, dirt_scale);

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
	// 远处边线过窄会闪烁，随距离淡出（远处靠旗帜 / 围栏提供方位）
	float fade = 1.0 - smoothstep(70.0, 150.0, length((VIEW_MATRIX * vec4(wpos, 1.0)).xyz));
	base = mix(base, edge_color, e * edge_strength * fade);

	ALBEDO = base * COLOR.rgb;
	ROUGHNESS = 1.0;
	METALLIC = 0.0;
	SPECULAR = specular_amount;
}
