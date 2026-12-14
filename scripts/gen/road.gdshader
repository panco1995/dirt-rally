shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// 路面材质：一张独立的 ribbon 网格（见 RoadMesh）。
//
// 为什么单独一张网格：Terrain3D 的 clipmap 网格是 GPU 生成的，
// 拿不到自定义顶点 UV，而路面贴图**必须**用「赛道空间 UV」——
// 沿世界坐标投影的话，赛道一拐弯纹理就相对车身拧动。
//
// 横向分带（UV.x = 到赛道中心线的横向偏移，单位米）：
//   |x| <= hw            路面：赛道空间 UV 采样路面贴图（柏油）
//   hw < |x|             路肩：世界坐标 UV 采样地面贴图
//
// hw = 这一处的路面半宽，**逐点变**（UV2.x 带过来）：
//   外置赛道（NFS5）的路宽是真实数据 —— 高速 4 车道 24 m 宽，
//   进城 2 车道 12 m 宽，一路变过来。分界线跟着变，
//   白边线也跟着路面边缘走。
//   road_half_width 只是**兜底**（老网格没有逐点数据时用）。
//
// ⚠️ 路肩的世界坐标 UV 必须跟 Terrain3D 的公式**一字不差**：
//   Terrain3D: uv = world_xz * (uv_scale * 0.5) + 0.5
//   （见 addons/terrain_3d/extras/shaders/lightweight.gdshader）
// 否则路肩外沿会出现一条纹理错位的接缝。
//
// 路面本身是**一整条柏油路**（不再是「直道柏油 + 弯道土路」的混合）。
// 路面标线按横向偏移直接画在着色器里：
//   中间黄线（实线）—— 路面中线就是分道线，车全走它右边那条车道
//   两侧白边线     —— 路面边缘，标出路的边界

uniform sampler2D road_tex : source_color, filter_linear_mipmap, repeat_enable;      // 柏油缺失时的备用土路
uniform sampler2D asphalt_tex : source_color, filter_linear_mipmap, repeat_enable;   // 路面本体：柏油
uniform sampler2D ground_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D road_nrm : filter_linear_mipmap, repeat_enable;      // 备用土路细节法线
uniform sampler2D asphalt_nrm : filter_linear_mipmap, repeat_enable;   // 柏油细节法线

uniform float road_scale = 0.12;     // 路面贴图：每米重复几块
uniform float ground_scale = 0.08;   // 地面贴图：必须跟 Terrain3D 的 uv_scale 一致
uniform float track_length = 1050.0; // 赛道总长（米）
uniform float road_half_width = 4.0;
uniform float road_rough = 0.86;
uniform float asphalt_rough = 0.58;
uniform float ground_rough = 0.97;
uniform float specular_amount = 0.08;
// 柏油总开关：素材缺失时置 0 → 全走土路（否则空采样器会画出白路）
uniform float asphalt_mix = 1.0;

// 路肩碎石带
uniform vec3 shoulder_color : source_color = vec3(0.80, 0.75, 0.60);

// 混凝土路缘（护墙风格用）：柏油外先铺一段混凝土，
// 地面的**景色材质**（沙漠的沙 / 雪原的雪）从墙那边才开始。
// 不铺这一段的话，地面材质会一直贴到柏油边上 —— 看着就像「渗到路面上」。
// 宽度 0 = 不用（柏油直接接地面贴图）。
uniform float kerb_width = 0.0;
uniform vec3 kerb_color : source_color = vec3(0.58, 0.57, 0.54);
uniform float kerb_rough = 0.92;

// 路面标线（颜色按真实公路取：黄中线 + 白边线）
uniform vec3 center_line_color : source_color = vec3(0.93, 0.72, 0.10);
uniform vec3 edge_line_color : source_color = vec3(0.92, 0.92, 0.90);
uniform float line_width = 0.15;         // 标线宽度（米）：真实公路 10~15 cm
uniform float line_strength = 0.95;      // 标线的不透明度
// 标线离远处要淡出：15 cm 宽的线在远处会闪（一个像素宽，采样点跳来跳去）
uniform float line_fade_start = 90.0;
uniform float line_fade_end = 220.0;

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
	// 这一处的**路面半宽**（米）：顶点里带来的（UV2.x）。
	// 外置赛道（NFS5）的路宽逐点变 —— 高速 4 车道 24 m 宽，
	// 进城 2 车道 12 m 宽，一路变过来。柏油 / 路肩的分界必须跟着变。
	// UV2.x 以前是恒为 1 的占位（全线柏油，不再逐点混材质），现在改放半宽。
	float hw = UV2.x;
	if (hw < 0.01) {
		hw = road_half_width;        // 兜底：没有逐点数据的老网格
	}
	// 路面材质：全线统一柏油（asphalt_mix 是素材缺失时的总开关）
	float tarmac = clamp(asphalt_mix, 0.0, 1.0);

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

	float m = smoothstep(hw, hw + 0.7, ao);
	vec3 base = mix(road_col, ground_c.rgb, m);
	float rough = mix(mix(road_rough, asphalt_rough, tarmac), ground_rough, m);

	// --- 1b) 混凝土路缘 ---
	//
	// 护墙风格用。柏油外先铺一段混凝土，地面的景色材质从墙那边才开始 ——
	// 参考图里柏油和草地之间隔着一道混凝土，就是这个。
	// 宽度 0 时整段跳过（铁栅栏风格：柏油直接接地面）。
	//
	// 外沿的淡出放在**带宽之外**：路缘这一段的 ribbon 顶点就在带宽边上，
	// 淡出要是压在边上，最后 3 cm 会露出地面色 —— 混凝土带就断了一小截。
	float km = 0.0;
	if (kerb_width > 0.001) {
		km = smoothstep(hw - 0.03, hw + 0.03, ao)
			* (1.0 - smoothstep(hw + kerb_width,
								 hw + kerb_width + 0.25, ao));
		base = mix(base, kerb_color, km);
		rough = mix(rough, kerb_rough, km);
	}

	// --- 2) 路肩碎石带：路面与地面之间压出一圈浅色带 ---
	//
	// 路缘盖住的地方不再画碎石带（否则混凝土上又压一道浅色，像脏了）。
	float sh_center = hw + 1.4;
	float sh = 1.0 - smoothstep(0.0, 1.1, abs(ao - sh_center));
	base = mix(base, shoulder_color, sh * 0.55 * (1.0 - km));

	// --- 3) 路面标线：中间黄线（分道线）+ 两侧白边线 ---
	//
	// 靠右行驶：中间线把路分成两条车道，车走右边那条。
	// 黄线画在路面正中间（横向偏移 0），白边线画在路面边缘内侧一点。
	// 远处淡出：15 cm 宽的线在远处只有一个像素宽，不淡出会闪成虚线。
	float lf = 1.0 - smoothstep(line_fade_start, line_fade_end, view_dist);
	float half_w = line_width * 0.5;
	// 中间黄线
	float cy = 1.0 - smoothstep(half_w, half_w * 1.6, abs(lateral));
	// 白边线：在路面边缘（hw）内侧 half_w 处
	float ex = 1.0 - smoothstep(half_w, half_w * 1.6, abs(ao - (hw - half_w)));
	base = mix(base, center_line_color, cy * line_strength * lf);
	base = mix(base, edge_line_color, ex * line_strength * lf);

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
