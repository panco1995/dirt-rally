shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// 地形材质：从赛道中心向外分四层色带，让"哪条才是赛道"一眼可辨。
//   [0, road_half_width]          深棕泥土路面
//   [road_half_width, +edge_w]    高可视橙色连续边线
//   路肩带                        浅色碎石过渡带
//   更远处                        地面（沙地 / 红岩 / 雪 / 草地，由群系决定）
// 距离通过 UV2.x 传入（0=赛道中心，越大越远），避免多面片接缝。
//
// 路面泥土与地面都用「赛道空间 UV」，不是世界坐标投影：
//   原来用三平面投影（世界 XZ 平面），纹理方向跟着世界轴走。
//   赛道一圈里切线相对世界 X 轴转了 176°，
//   于是纹理相对车身会旋转 176°——视觉上就是「材质随位置变化」。
//   现在改成沿赛道里程 + 横向偏移来采样，纹理始终顺着赛道走；
//   路面和地面共用同一个参照系，转弯时整片场景不再相对车身拧动。
//
// ⚠️ 槽位是**通用**的（ground / road），不叫 sand / dirt：
//   地图有四种群系（沙漠 / 红岩 / 雪原 / 草原），贴图按群系换，
//   但采样方式（赛道空间 UV + 手动 mipmap 梯度）四张图完全一样 ——
//   换群系只换贴图，不换着色逻辑。

uniform sampler2D ground_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D road_tex : source_color, filter_linear_mipmap, repeat_enable;

// 细节法线：世界空间 XZ 采样，给地面加亚米级的高频起伏。
//
// 为什么单独一层、而且是世界空间：
//   1) 赛道空间 UV 是「跟着赛道弯」的，用它采细节法线，
//      弯道上颗粒的方向会跟着拧动 —— 又是「材质随位置变化」的老毛病。
//   2) 地面本来就是一片连续的沙，颗粒方向本来就该跟着世界坐标走，
//      不该跟着赛道走。
//   3) 地形网格是 1 m 一格，几何上做不出亚米起伏，只能靠法线贴图补。
//
// 注意：法线贴图**不能**声明 source_color —— 那是 sRGB→线性转换，
// 转换会把法线向量搅乱（绿通道尤其明显）。这里要的是原始字节值。
uniform sampler2D ground_nrm : filter_linear_mipmap, repeat_enable;
uniform sampler2D road_nrm : filter_linear_mipmap, repeat_enable;


uniform float ground_scale = 0.08;
uniform float road_scale = 0.12;
// 赛道总长（米），用于把单位圆角度还原成里程。
// 默认值只是占位（沙漠图 1050 m），运行时由 WorldGen.build_terrain 覆盖成实际赛道长度。
uniform float track_length = 1050.0;
uniform float road_half_width = 4.0;   // 赛道平直区半宽
uniform float road_fade = 3.4;         // 泥土 -> 地面 过渡宽度
uniform float specular_amount = 0.08;
// 路面 / 地面的粗糙度。跟着群系走：雪路被压实了，更光；雪原更糙。
uniform float road_rough = 0.86;
uniform float ground_rough = 0.97;

uniform vec3 shoulder_color : source_color = vec3(0.80, 0.75, 0.60);  // 路肩碎石带
uniform vec3 edge_color : source_color = vec3(0.96, 0.42, 0.07);       // 赛道边线
uniform float edge_width = 1.0;        // 边线宽度（米）
uniform float edge_strength = 0.88;    // 边线不透明度

// 细节法线参数
// 细节块的**世界尺寸**不能太小。
// 贴图 256 px，最细的噪声周期是 4 px；块越小，这些特征在世界尺度上就越细 ——
// 块 3.6 m 时 4 px 只合 5.6 cm，20 m 外一个特征不到一个像素，
// 直接走样成一片「麻点」（法线走样比颜色走样刺眼得多，会闪）。
// 6.7 m 一块 → 最细特征 21 cm，跟得上像素。
uniform float detail_scale = 0.15;     // 世界坐标 -> 贴图 uv（1/0.15 ≈ 6.7 m 一块）
uniform float detail_strength = 0.50;  // 细节法线与几何法线的混合权重
uniform float detail_fade = 45.0;      // 超过这个距离细节淡出（远处会闪）

// 赛道空间采样：沿赛道里程（纵向）+ 横向偏移（横向）。
//
// 顶点里存的是里程的单位圆编码 (cos, sin)：
//   UV.y = cos(TAU * 里程 / 赛道长)
//   UV2.y = sin(TAU * 里程 / 赛道长)
// 这样闭合赛道在起点/终点处的里程跳变不会在网格插值里变成"贴图来回刷"。
//
// 注意：Godot 的 shader 用户函数里读不到 varying（UV/UV2），
// 所以 UV / UV2 必须由 fragment() 传进来。
vec4 track_sample(sampler2D tex, vec2 uv, vec2 uv2, float scale) {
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
	float dang_y = (cs.x * dcs_y.y - cs.y * dcs_x.x) * inv;
	float dv_x = dang_x * (tiles / TAU);
	float dv_y = dang_y * (tiles / TAU);
	float du_x = dFdx(u);
	float du_y = dFdy(u);
	return textureGrad(tex, vec2(u, v), vec2(du_x, dv_x), vec2(du_y, dv_y));
}

void fragment() {
	vec3 wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float view_dist = length((VIEW_MATRIX * vec4(wpos, 1.0)).xyz);

	vec4 ground_c = track_sample(ground_tex, UV, UV2, ground_scale);
	vec4 road_c = track_sample(road_tex, UV, UV2, road_scale);

	float d = UV2.x;

	// --- 1) 泥土 -> 地面 的基础过渡 ---
	float m = smoothstep(road_half_width, road_half_width + road_fade, d);
	vec3 base = mix(road_c.rgb, ground_c.rgb, m);
	// 粗糙度也跟着过渡：路面被碾得实一点（更光），地面更糙。
	// 这里是常量而不是贴图 —— 地形上一次 track_sample 要算 atan + 手动 mipmap 梯度，
	// 为了「粗糙度有一点变化」付两次采样不值。ORM 留给道具用（那里才看得出差别）。
	float rough = mix(road_rough, ground_rough, m);

	// --- 2) 路肩碎石带：泥土与沙地之间压出一圈浅色带 ---
	float sh_center = road_half_width + 2.3;
	float sh = 1.0 - smoothstep(0.0, 1.25, abs(d - sh_center));
	base = mix(base, shoulder_color, sh * 0.62);

	// --- 3) 橙色连续边线：赛道内外两侧各一条，画出明确边界 ---
	float e_center = road_half_width + edge_width * 0.5;
	float e = 1.0 - smoothstep(edge_width * 0.34, edge_width * 0.60, abs(d - e_center));
	// 远处边线过窄会闪烁，随距离淡出（远处靠旗帜 / 围栏提供方位）
	float fade = 1.0 - smoothstep(70.0, 150.0, view_dist);
	base = mix(base, edge_color, e * edge_strength * fade);

	ALBEDO = base * COLOR.rgb;

	// --- 4) 细节法线 ---
	//
	// 世界空间采样，uv = 世界 XZ * detail_scale。
	// 切线方向 = 世界 +X（uv.x 的方向），副切线 = 世界 +Z（uv.y 的方向），
	// 再把它们投影到实际表面法线的切平面上，这样斜坡上也不会错位。
	vec3 n = normalize(NORMAL);
	vec3 t = vec3(1.0, 0.0, 0.0) - n * n.x;   // +X 投影到切平面
	t = normalize(t + vec3(0.0, 1e-4, 0.0)); // 退化保护（法线正好朝 +X 时）
	vec3 b = cross(n, t);                    // 副切线 = N × T（和 Godot 的 TBN 一致）

	vec2 duv = wpos.xz * detail_scale;
	vec3 dn = mix(
		texture(road_nrm, duv).xyz * 2.0 - 1.0,
		texture(ground_nrm, duv).xyz * 2.0 - 1.0,
		m);
	vec3 detail_world = normalize(t * dn.x + b * dn.y + n * dn.z);

	// 远处细节法线会闪（一个像素覆盖很多块贴图），随距离淡出。
	float dfade = 1.0 - smoothstep(detail_fade * 0.35, detail_fade, view_dist);
	NORMAL = normalize(mix(n, detail_world, detail_strength * dfade));

	ROUGHNESS = clamp(rough, 0.05, 1.0);
	METALLIC = 0.0;
	SPECULAR = specular_amount;
}
