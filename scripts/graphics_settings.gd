class_name GraphicsSettings
extends RefCounted
## 图形设置：选项定义 + 存储 + 应用。
##
## 为什么单独一个文件：渲染参数要同时被两个地方用 ——
## main.gd 拿它去配 Environment / DirectionalLight3D / 视口，
## 菜单拿它去显示「当前是什么值」并提供切换。
## 两边各写一份的话，改一处就必然漏另一处。
## 这里是唯一定义处。
##
## 存储：user://settings.cfg 的 graphics 段，每项一个下标（int）。
##
## 全部选项的默认值都等于「现在的样子」——
## 第一次进游戏看到的效果必须和开这个设置之前一模一样。

## 选项下标（和 OPTIONS 的顺序一一对应）
enum Opt { SHADOWS, ANTI_ALIASING, SSAO, SSR, VOLUMETRIC_FOG, GLOW, RESOLUTION, MAX_FPS, DISPLAY_MODE, WINDOW_SIZE }

## 窗口分辨率档位，单位是「窗口像素」。
##
## macOS 上带缩放时，窗口尺寸是**逻辑**像素（物理像素 ÷ 缩放比）——
## 和 project.godot 的 viewport_width 是同一个单位。
##
## 顺序必须和 OPTIONS 里 window_size 那项的 values 一一对应。
const WINDOW_SIZES := [
	Vector2i(1280, 720),
	Vector2i(1600, 900),
	Vector2i(1920, 1080),
	Vector2i(2560, 1440),
]

## 每一项：
##   id       存进设置文件的键名
##   label    这一项名字的 i18n key
##   values   可选值的 i18n key（按这个顺序循环切换）
##   default  默认下标
##
## 默认值的来历（跟现在项目的实际设置一致）：
##   阴影   4 段 CSM / 220 m
##   抗锯齿 SMAA（project.godot 的 screen_space_aa = 2）
##   SSAO / SSR / 体积雾 / 辉光 全开
##   渲染分辨率 100%
##   帧率上限 不限（项目没设 max_fps，实际由垂直同步兜底）
const OPTIONS := [
	{
		"id": "shadows", "label": "graphics.shadows",
		"values": ["graphics.off", "graphics.low", "graphics.medium", "graphics.high"],
		"default": 3,
	},
	{
		"id": "aa", "label": "graphics.aa",
		"values": ["graphics.off", "graphics.fxaa", "graphics.smaa", "graphics.taa"],
		"default": 2,
	},
	{
		"id": "ssao", "label": "graphics.ssao",
		"values": ["graphics.on", "graphics.off"], "default": 0,
	},
	{
		"id": "ssr", "label": "graphics.ssr",
		"values": ["graphics.on", "graphics.off"], "default": 0,
	},
	{
		"id": "volumetric_fog", "label": "graphics.volumetric_fog",
		"values": ["graphics.on", "graphics.off"], "default": 0,
	},
	{
		"id": "glow", "label": "graphics.glow",
		"values": ["graphics.on", "graphics.off"], "default": 0,
	},
	{
		"id": "resolution", "label": "graphics.resolution",
		"values": ["graphics.res_50", "graphics.res_67", "graphics.res_83", "graphics.res_100"],
		"default": 3,
	},
	{
		"id": "max_fps", "label": "graphics.max_fps",
		"values": ["graphics.fps_30", "graphics.fps_60", "graphics.fps_120", "graphics.fps_unlimited"],
		"default": 3,
	},
	{
		"id": "display_mode", "label": "graphics.display_mode",
		"values": ["graphics.windowed", "graphics.fullscreen"], "default": 0,
	},
	{
		"id": "window_size", "label": "graphics.window_size",
		"values": ["graphics.size_1280x720", "graphics.size_1600x900",
			"graphics.size_1920x1080", "graphics.size_2560x1440"], "default": 0,
	},
]


## 选项总数
static func count() -> int:
	return OPTIONS.size()


## 取一项的定义
static func option(idx: int) -> Dictionary:
	return OPTIONS[idx]


## 这一项的名字（i18n key）
static func label_key(idx: int) -> String:
	return str(option(idx)["label"])


## 一次读完所有项的当前值（只读一次盘）。
##
## 菜单刷新时会用到 —— 逐项调 value_of() 等于读八次盘。
static func values() -> Array:
	var cfg := GameSettings.load_config()
	var out: Array = []
	for o: Dictionary in OPTIONS:
		var v := int(cfg.get_value("graphics", str(o["id"]), int(o["default"])))
		out.append(_clamp_value(o, v))
	return out


## 这一项当前选中的值下标
static func value_of(idx: int) -> int:
	return int(values()[idx])


## 值下标 -> 显示文案（已翻译）
static func label_of(idx: int, v: int) -> String:
	var values_arr: Array = option(idx)["values"]
	return I18n.t(str(values_arr[clampi(v, 0, values_arr.size() - 1)]))


## 当前值的显示文案（已翻译）
static func value_label(idx: int) -> String:
	return label_of(idx, value_of(idx))


## 值越界（配置文件被手改过 / 选项表改过）一律回落到默认值。
static func _clamp_value(o: Dictionary, v: int) -> int:
	if v < 0 or v >= (o["values"] as Array).size():
		return int(o["default"])
	return v


## 设一项的值。越界的值会被夹回合法范围，不写坏数据进设置文件。
static func set_value(idx: int, v: int) -> void:
	var values_arr: Array = option(idx)["values"]
	v = clampi(v, 0, values_arr.size() - 1)
	var cfg := GameSettings.load_config()
	cfg.set_value("graphics", str(option(idx)["id"]), v)
	GameSettings.save_config(cfg)


## 切到下一个值（到头就绕回第一个）
static func cycle(idx: int) -> void:
	var values_arr: Array = option(idx)["values"]
	set_value(idx, (value_of(idx) + 1) % values_arr.size())


## 全部恢复默认
static func reset_all() -> void:
	var cfg := GameSettings.load_config()
	for o: Dictionary in OPTIONS:
		cfg.set_value("graphics", str(o["id"]), int(o["default"]))
	GameSettings.save_config(cfg)


## 把当前设置套到渲染管线上。
##
## viewport: 根视口（抗锯齿 / 渲染缩放）
## env:     环境（后处理开关）
## sun:     太阳光（阴影质量）
##
## 三个都可以是 null —— 主菜单阶段环境还没建，只有视口和帧率上限能生效。
static func apply(viewport: Viewport, env: Environment, sun: DirectionalLight3D) -> void:
	# 一次读盘：逐项调 value_of() 等于读八次盘。
	var vals := values()
	if viewport != null:
		_apply_aa(viewport, int(vals[Opt.ANTI_ALIASING]))
		_apply_scale(viewport, int(vals[Opt.RESOLUTION]))
	Engine.max_fps = _fps_limit(int(vals[Opt.MAX_FPS]))
	if env != null:
		env.ssao_enabled = int(vals[Opt.SSAO]) == 0
		env.ssr_enabled = int(vals[Opt.SSR]) == 0
		env.volumetric_fog_enabled = int(vals[Opt.VOLUMETRIC_FOG]) == 0
		env.glow_enabled = int(vals[Opt.GLOW]) == 0
	if sun != null:
		_apply_shadows(sun, int(vals[Opt.SHADOWS]))
	apply_window()


## 显示模式与窗口尺寸。
##
## 全屏时窗口尺寸由屏幕决定，「窗口分辨率」那一项只在窗口模式下有意义；
## 从全屏切回窗口时按回玩家选的那一档。
##
## 窗口不能比屏幕还大（超了的话标题栏会跑到屏幕外，鼠标够不着），
## 所以按屏幕的**逻辑**尺寸卡一刀：
## screen_get_size() 给的是物理像素，要除以 screen_get_scale() 才是逻辑像素。
static func apply_window() -> void:
	# 无头模式没有窗口可言（headless 下 screen_get_size() 是 0×0）。
	if DisplayServer.get_name() == "headless":
		return
	var fullscreen := value_of(Opt.DISPLAY_MODE) == 1
	var want_mode := DisplayServer.WINDOW_MODE_FULLSCREEN if fullscreen \
		else DisplayServer.WINDOW_MODE_WINDOWED
	# 只在真的不一样时才切模式：每次改图形设置都重设一次模式，
	# 玩家在窗口模式下调阴影会被拽着切一次窗口。
	var mode_changed := DisplayServer.window_get_mode() != want_mode
	if mode_changed:
		DisplayServer.window_set_mode(want_mode)
	if fullscreen:
		# 全屏时窗口尺寸由屏幕决定，这里不管。
		return
	var size := window_size(value_of(Opt.WINDOW_SIZE))
	var rect := _logical_screen_rect()
	if rect.size.x > 0 and size.x > rect.size.x:
		size.x = rect.size.x
	if rect.size.y > 0 and size.y > rect.size.y:
		size.y = rect.size.y
	# 尺寸没变就不动窗口：改了阴影就发现窗口被挪到屏幕正中，很莫名其妙。
	# 但刚切过模式就要重新落位 —— 从全屏退出来时窗口位置是全屏时留下的。
	if not mode_changed and DisplayServer.window_get_size() == size:
		return
	DisplayServer.window_set_size(size)
	# 居中：窗口尺寸变了却停在原来的位置，右半边会跑出屏幕。
	# 位置得用**逻辑**像素算（窗口位置是逻辑的，屏幕位置是物理的）。
	# 居中偏移按整数逻辑像素算，刻意整除（截断）。
	@warning_ignore("integer_division")
	DisplayServer.window_set_position(rect.position + (rect.size - size) / 2)


## 窗口尺寸档位 -> 实际尺寸
static func window_size(idx: int) -> Vector2i:
	assert(idx >= 0 and idx < WINDOW_SIZES.size(),
		"窗口尺寸下标越界：%d（档位共 %d 个）" % [idx, WINDOW_SIZES.size()])
	return WINDOW_SIZES[clampi(idx, 0, WINDOW_SIZES.size() - 1)]


## 当前屏幕（窗口所在的那块）的逻辑矩形。
##
## Godot 在 macOS 上报屏幕尺寸 / 位置用的是**物理**像素，
## 而窗口位置 / 尺寸用的是**逻辑**像素 —— 两者差一个缩放比。
## 不换算的话窗口会被放到屏幕外面去。
static func _logical_screen_rect() -> Rect2i:
	var s := DisplayServer.window_get_current_screen()
	if s < 0:
		s = 0
	var scale := DisplayServer.screen_get_scale(s)
	if scale <= 0.0:
		scale = 1.0
	# 物理像素 -> 逻辑像素：屏幕尺寸与位置都按整数逻辑像素算，刻意整除（截断）。
	@warning_ignore("integer_division")
	var size := DisplayServer.screen_get_size(s) / int(scale)
	@warning_ignore("integer_division")
	var pos := DisplayServer.screen_get_position(s) / int(scale)
	return Rect2i(pos, size)


## 抗锯齿：视口级的 screen_space_aa + use_taa，两者是分开的开关。
##
## TAA 单独占一档（不跟 SMAA 叠）：叠了的话历史帧和边沿模糊一起上，
## 高速行驶时画面会糊成一团，比单独 TAA 还难看清路。
static func _apply_aa(vp: Viewport, mode: int) -> void:
	vp.use_taa = false
	match mode:
		0:
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
		1:
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		2:
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_SMAA
		_:
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
			vp.use_taa = true


## 渲染分辨率缩放：3D 分辨率降下去，UI 还是原生分辨率（文字不会跟着糊）。
static func _apply_scale(vp: Viewport, idx: int) -> void:
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	match idx:
		0:
			vp.scaling_3d_scale = 0.5
		1:
			vp.scaling_3d_scale = 0.67
		2:
			vp.scaling_3d_scale = 0.83
		_:
			vp.scaling_3d_scale = 1.0


## 阴影质量：分段数 + 覆盖距离一起改。
## 分段少了远处山脊的影子会被一刀切断，所以距离也跟着分段数走。
static func _apply_shadows(sun: DirectionalLight3D, q: int) -> void:
	match q:
		0:
			sun.shadow_enabled = false
		1:
			sun.shadow_enabled = true
			# 低档用正交单级：Godot 4 的 DirectionalLight3D 只有
			# 正交 / 2 段 / 4 段三种，没有「1 段」这一档。
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			sun.directional_shadow_max_distance = 80.0
		2:
			sun.shadow_enabled = true
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			sun.directional_shadow_max_distance = 140.0
		_:
			sun.shadow_enabled = true
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			sun.directional_shadow_max_distance = 220.0


## 帧率上限。0 = 不限（垂直同步仍然兜底）。
static func _fps_limit(idx: int) -> int:
	match idx:
		0:
			return 30
		1:
			return 60
		2:
			return 120
		_:
			return 0
