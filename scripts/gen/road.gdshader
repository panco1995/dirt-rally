shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// 路面材质：一张独立的 ribbon 网格（见 RoadMesh）。
//
// 为什么单独一张网格：Terrain3D 的 clipmap 网格是 GPU 生成的，
// 拿不到自定义顶点 UV，而路面贴图**必须**用「赛道空间 UV」——
// 沿世界坐标投影的话，赛道一拐弯纹理就相对车身拧动。
//
// 横向分带（UV.x = 到赛道中心线的横向偏移，单位米）：
//   |x| <= road_half_width      路面：赛道空间 UV 采样路面贴图
//   road_half_width < |x|       路肩：世界坐标 UV 采样地面贴图
//
// ⚠️ 路肩的世界坐标 UV 必须跟 Terrain3D 的公式**一字不差**：
//   Terrain3D: uv = world_xz * (uv_scale * 0.5) + 0.5
//   （见 addons/terrain_3d/extras/shaders/lightweight.gdshader）
// 否则路肩外沿会出现一条纹理错位的接缝。
//
// 路面本身是**两种材质混出来的**（NFS6 式「高速环线 + 越野支线」）：
//   UV2.x = 柏油权重（0 = 土路，1 = 柏油）
//   权重由 RoadMesh 按**弯道半径**算出来：直道是柏油，弯道和岔路是土路。

uniform sampler2D road_tex : source_color, filter_linear_mipmap, repeat_enable;      // 土路
uniform sampler2D asphalt_tex : source_color, filter_linear_mipmap, repeat_enable;   // 柏油
uniform sampler2D ground_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D road_nrm : filter_linear_mipmap, repeat_enable;      // 土路细节法线
uniform sampler2D asphalt_nrm : filter_linear_mipmap, repeat_enable;   // 柏油细节法线

uniform float road_scale = 0.12;     // 路面贴图：每米重复几块
uniform float ground_scale = 0.08;   // 地面贴图：必须跟 Terrain3D 的 uv_scale 一致
uniform float track_length = 1050.0; // 赛道总长（米）
uniform float road_half_width = 4.0;
uniform float road_rough = 0.86;
uniform float asphalt_rough = 0.58;
uniform float ground_rough = 0.97;
uniform float specular_amount = 0.08;
// 柏油总开关：素材缺失时置 0，权重归零 → 全走土路（否则空采样器会画出白路）
uniform float asphalt_mix = 1.0;

// 路肩碎石带 / 赛道边线
uniform vec3 shoulder_color : source_color = vec3(0.80, 0.75, 0.60);
uniform vec3 edge_color : source_color = vec3(0.96, 0.42, 0.07);
uniform float edge_width = 1.0;
uniform float edge_strength = 0.88;

// 细节法线的世界坐标尺度（路面 / 地面各一张法线，混着用）
uniform float detail_scale = 0.15;
uniform float detail_strength = 0.50;
uniform float detail_fade = 45.0;

// 赛道空间采样：沿赛道里程（纵向）+ 横向偏移（横向）。
//
// 顶点里存的是里程的单位圆编码 (cos, sin)：
//   UV.y  = cos(TAU * 里程 / 赛道长)
//   UV2.y = sin(TAU * 里程 / 赛道长)
// 闭合赛道在起点/终点处的里程跳变不会在网格插值里变成「贴图来回刷」。
//
// 注意：Godot 的 shader 用户函数里读不到 varying（UV/UV2），
// 所以 UV / UV2 必须由 fragment() 传进来。
//
// 这里只算「在哪采样 + 梯度是多少」，两张路面贴图（土路 / 柏油）
// 用同一组 UV 和同一组梯度采样 —— 混起来才不会有接缝。
void track_uv(vec2 uv, vec2 uv2, float scale, out vec2 tuv, out vec2 tdx, out vec2 tdy) {
	// 一圈正好整数块贴图：这样赛道首尾的贴图能严丝合缝对上
	float tiles = track_length * scale;
	float ang = atan(uv2.y, uv.y);                  // (-PI, PI]
	float v = ang * (tiles / TAU);                  // 纵向：贴图块坐标
	float u = uv.x * scale;                         // 横向：到中心线的米数

	// 手动给 mipmap 梯度：ang 在 ±PI 处会跳变，GPU 自动求导会在那一格算出
	// 巨大的屏幕空间导数，直接把那一格掉到最小 mip（出现一条模糊亮线）。
	vec2 cs = vec2(uv.y, uv2.y);
	vec2 dcs_x = dFdx(cs);
	vec2 dcs_y = dFdy(cs);
	float inv = 1.0 / max(dot(cs, cs), 1e-6);
	float dang_x = (cs.x * dcs_x.y - cs.y * dcs_x.x) * inv;
	float dang_y = (cs.x * dcs_y.y - cs.y * dcs_x.x) * inv;
	float dv_x = dang_x * (tiles / TAU);
	float dv_y = dang_y * (tiles / TAU);
	float du_x = dFdx(u);
	float du_y = dFdy(u);
	tuv = vec2(u, v);
	tdx = vec2(du_x, dv_x);
	tdy = vec2(du_y, dv_y);
}

void fragment() {
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float view_dist = length((VIEW_MATRIX * vec4(wpos, 1.0)).xyz);
	float lateral = UV.x;            // 横向偏移（米，带符号）
	float ao = abs(lateral);
	float tarmac = clamp(UV2.x, 0.0, 1.0) * clamp(asphalt_mix, 0.0, 1.0);   // 柏油权重

	// --- 1) 路面 / 路肩 ---
	vec2 tuv;
	vec2 tdx;
	vec2 tdy;
	track_uv(UV, UV2, road_scale, tuv, tdx, tdy);
	vec4 dirt_c = textureGrad(road_tex, tuv, tdx, tdy);
	vec4 tar_c = textureGrad(asphalt_tex, tuv, tdx, tdy);
	vec3 road_col = mix(dirt_c.rgb, tar_c.rgb, tarmac);
	// 路肩用世界坐标 UV，公式跟 Terrain3D 一致 → 接缝处无缝
	vec2 guv = wpos.xz * (ground_scale * 0.5) + vec2(0.5);
	vec4 ground_c = texture(ground_tex, guv);

	float m = smoothstep(road_half_width, road_half_width + 0.7, ao);
	vec3 base = mix(road_col, ground_c.rgb, m);
	float rough = mix(mix(road_rough, asphalt_rough, tarmac), ground_rough, m);

	// --- 2) 路肩碎石带：路面与地面之间压出一圈浅色带 ---
	float sh_center = road_half_width + 1.4;
	float sh = 1.0 - smoothstep(0.0, 1.1, abs(ao - sh_center));
	base = mix(base, shoulder_color, sh * 0.55);

	// --- 3) 橙色连续边线：赛道内外两侧各一条，画出明确边界 ---
	float e_center = road_half_width + edge_width * 0.5;
	float e = 1.0 - smoothstep(edge_width * 0.34, edge_width * 0.60, abs(ao - e_center));
	// 远处边线过窄会闪烁，随距离淡出（远处靠旗帜 / 围栏提供方位）
	float fade = 1.0 - smoothstep(70.0, 150.0, view_dist);
	base = mix(base, edge_color, e * edge_strength * fade);

	ALBEDO = base;

	// --- 4) 细节法线 ---
	//
	// 只有路面有细节法线（赛道空间采样，颗粒顺着车道走，跟真实车辙一致）。
	// 路肩的法线用几何法线 —— 它只有 3 m 宽，看不出差别，
	// 换来的是不用再为每个群系准备一份地面法线贴图。
	vec3 n = normalize(NORMAL);
	vec3 t = vec3(1.0, 0.0, 0.0) - n * n.x;   // +X 投影到切平面
	t = normalize(t + vec3(0.0, 1e-4, 0.0)); // 退化保护
	vec3 b = cross(n, t);

	vec2 duv = wpos.xz * detail_scale;
	vec3 dn_dirt = texture(road_nrm, duv).xyz * 2.0 - 1.0;
	vec3 dn_tar = texture(asphalt_nrm, duv).xyz * 2.0 - 1.0;
	vec3 dn = mix(dn_dirt, dn_tar, tarmac);
	vec3 detail_world = normalize(t * dn.x + b * dn.y + n * dn.z);

	float dfade = 1.0 - smoothstep(detail_fade * 0.35, detail_fade, view_dist);
	NORMAL = normalize(mix(n, detail_world, detail_strength * dfade * m));

	ROUGHNESS = clamp(rough, 0.05, 1.0);
	METALLIC = 0.0;
	SPECULAR = specular_amount;
}
