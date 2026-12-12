extends Control
## 菜单 GUI 设计稿 —— 用**真实引擎**渲染，所见即所得。
##
## 这不是最终实现，是给确认用的样张：每一屏都用 gohud 的真组件搭出来，
## 确认之后把布局搬进 scripts/ui/game_menu.gd 就行（组件本身可以直接用）。
##
## 跑法：
## ```bash
## godot --path . res://design/mockup/mockup.tscn
## ```
## 出图在 design/mockup/shots/ 下。

const OUT_DIR := "res://design/mockup/shots"

## 车型表（跟 scripts/ui/game_menu.gd 的 CARS 保持一致）
const CARS := [
	{
		"id": "bmw_e30", "name": "宝马 E30", "tag": "四驱 · 方盒子三厢",
		"model": "res://bk_assets/models/cars/bmw-e30-car/bmw-e30-car_gltf_godot.glb",
		"yaw": 180.0,
		"stats": [0.52, 0.44, 0.90], "stat_names": ["极速", "加速", "操控"],
		"paint": {"base": Color(0.377, 0.163, 0.171),
			"materials": ["Body.001_Baked", "Body.004_Baked", "Body.005_Baked",
				"Body.007_Baked", "Body.011_Baked", "Body.012_Baked",
				"Door_Baked", "Front Wheel Arc_Baked", "Hood_Baked",
				"Plane.004_Baked", "Plane.048_Baked", "Rear Wheel Arc_Baked"]},
	},
	{
		"id": "porsche_911", "name": "保时捷 911", "tag": "四驱 · 中置引擎跑车",
		"model": "res://bk_assets/models/cars/car-004-pourche-911-3d-model/car-004-pourche-911-3d-model_gltf_godot.glb",
		"yaw": 0.0,
		"stats": [0.93, 0.88, 0.70], "stat_names": ["极速", "加速", "操控"],
		"paint": {"base": Color(0.939, 0.935, 0.939),
			"materials": ["bODY_Baked", "Spoiler_Baked", "Mirror_Baked"]},
	},
	{
		"id": "audi_rs6", "name": "奥迪 RS6 Avant", "tag": "四驱 · 长车身旅行车",
		"model": "res://bk_assets/models/cars/car-006-audi-rs6-avant-2020/car-006-audi-rs6-avant-2020_gltf_godot.glb",
		"yaw": -90.0,
		"stats": [0.86, 0.56, 0.60], "stat_names": ["极速", "加速", "操控"],
		"paint": {"base": Color(1, 1, 1), "materials": ["Carpaint", "Carpaint_unique_WholeBody"]},
	},
]

## 车漆色板
const PAINTS := [
	{"id": "original", "name": "原厂红", "color": Color(0.42, 0.18, 0.19)},
	{"id": "white", "name": "珍珠白", "color": Color(0.92, 0.92, 0.90)},
	{"id": "black", "name": "曜石黑", "color": Color(0.06, 0.06, 0.07)},
	{"id": "blue", "name": "竞速蓝", "color": Color(0.09, 0.29, 0.62)},
	{"id": "yellow", "name": "沙漠黄", "color": Color(0.85, 0.66, 0.16)},
	{"id": "green", "name": "军绿", "color": Color(0.19, 0.32, 0.21)},
]

var _font_bold: SystemFont
var _font_num: SystemFont


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_font_bold = MenuTheme.make_font(800)
	_font_num = MenuTheme.make_num_font(700, true)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	await _run()


## 一张张渲染：每张切一次风格，重建一屏，等布局稳了再截图。
func _run() -> void:
	var jobs := [
		{"id": "01_主菜单_赛事琥珀", "style": "race", "screen": "main"},
		{"id": "02_主菜单_科幻", "style": "scifi", "screen": "main"},
		{"id": "03_主菜单_街机", "style": "arcade", "screen": "main"},
		{"id": "04_选车", "style": "race", "screen": "garage"},
		{"id": "05_设置", "style": "race", "screen": "settings"},
		{"id": "06_暂停", "style": "race", "screen": "pause"},
		{"id": "07_结算", "style": "race", "screen": "result"},
	]
	for job in jobs:
		_apply_style(job["style"])
		var screen := _build(job["screen"])
		await _shoot("%s.png" % job["id"])
		screen.queue_free()
		await get_tree().process_frame
	print("[mockup] done")
	get_tree().quit()


## 切风格。race = 自定义的「赛事琥珀」（默认深色主题重映射 + 中文字体）。
func _apply_style(style: String) -> void:
	GoUi.add_icons(GoIconLibrary.icon_set())
	match style:
		"scifi":
			GoUi.use_preset(GoThemePresets.SCIFI_DARK)
			GoUi.config.color_overrides = {}
			GoUi.refresh()
		"arcade":
			GoUi.use_preset(GoThemePresets.ARCADE_DARK)
			GoUi.config.color_overrides = {}
			GoUi.refresh()
		_:
			GoUi.use_preset(GoThemePresets.DEFAULT_DARK)
			# 配色跟游戏里用的是同一套（scripts/ui/race_theme.gd）——
			# 设计稿和实装不会各走各的。
			RaceTheme.apply()
	theme = GoUi.theme()


func _build(which: String) -> Control:
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.theme = GoUi.theme()
	add_child(root)
	match which:
		"main": _screen_main(root)
		"garage": _screen_garage(root)
		"settings": _screen_settings(root)
		"pause": _screen_pause(root)
		"result": _screen_result(root)
	return root


## 截图。等两帧让容器排完版，再抓视口。
func _shoot(file_name: String) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := ProjectSettings.globalize_path("%s/%s" % [OUT_DIR, file_name])
	var err := img.save_png(path)
	print("[mockup] %s err=%d" % [path, err])


# ── 各屏 ───────────────────────────────────────────────────────────────

## 主菜单：左边竖排导航，右边是展台上的车（3D）。
func _screen_main(root: Control) -> void:
	_hero_stage(root, CARS[0])
	_gradient(root, Color(0.016, 0.024, 0.035, 0.98), Color(0.016, 0.024, 0.035, 0.0))

	var x := 72.0
	_label(root, x, 76, 520, "越野狂飙", 48, _accent(), true)
	_label(root, x, 138, 520, "D I R T    R A L L Y", 15, _muted())
	_rule(root, x, 180, 330)

	var items := [
		{"icon": &"play", "text": "开始比赛"},
		{"icon": &"car_garage", "text": "选车车库"},
		{"icon": &"route", "text": "赛道选择"},
		{"icon": &"settings_automation", "text": "设置"},
		{"icon": &"logout", "text": "退出游戏"},
	]
	var y := 212.0
	for i in items.size():
		_nav_row(root, x, y, 330, items[i]["icon"], items[i]["text"], i == 0)
		y += 54.0

	_label(root, x, 640, 560, "↑ ↓  选择        Enter  确认        Esc  返回", 13, _muted())

	# 展台旁边：当前座驾
	_label(root, 780, 596, 440, "宝马 E30", 24, Color.WHITE, true)
	_label(root, 780, 630, 440, "四驱 · 方盒子三厢 · 极速 208 km/h", 14, _muted())


## 选车：左边车单，右边 3D 展台 + 涂装 + 调教 + 开始。
func _screen_garage(root: Control) -> void:
	_bg_solid(root, _bg())
	_top_bar(root, "选车车库", "三台车 · 涂装不落盘")

	var y := 116.0
	for i in CARS.size():
		_car_row(root, 40, y, 340, CARS[i], i == 0)
		y += 176.0

	# 3D 展台
	var stage := _card(root, 408, 116, 832, 356)
	var holder := SubViewportContainer.new()
	holder.stretch = true
	holder.stretch_shrink = 1
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stage.add_child(holder)
	var vp := SubViewport.new()
	vp.size = Vector2i(832, 356)
	vp.transparent_bg = true
	vp.own_world_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.msaa_3d = Viewport.MSAA_4X
	holder.add_child(vp)
	_build_car_stage(vp, CARS[0], false)

	# 展台左下角：车名 + 定位
	_label(root, 432, 140, 400, "宝马 E30", 26, Color.WHITE, true)
	_label(root, 432, 176, 400, "四驱 · 方盒子三厢", 14, _muted())

	# 涂装色板
	_label(root, 432, 496, 200, "车漆", 14, _muted())
	var sx := 432.0
	for i in PAINTS.size():
		_swatch(root, sx, 526, PAINTS[i]["color"], i == 0)
		sx += 46.0

	# 引擎调教
	_label(root, 760, 496, 200, "引擎调教", 14, _muted())
	var seg := GoStyle.segmented(["原厂", "运动", "拉力", "沙漠"], 1)
	seg.position = Vector2(760, 522)
	root.add_child(seg)

	# 开始比赛
	var go := GoStyle.button("开始比赛", Callable(), GoStyle.Tone.PRIMARY)
	go.position = Vector2(432, 596)
	go.size = Vector2(808, 58)
	root.add_child(go)


## 设置：左边分类，右边分组表单。
func _screen_settings(root: Control) -> void:
	_bg_solid(root, _bg())
	_top_bar(root, "设置", "")

	var cats := ["画面", "音频", "操作", "难度", "语言"]
	var y := 128.0
	for i in cats.size():
		_nav_row(root, 40, y, 210, _cat_icon(cats[i]), cats[i], i == 0)
		y += 50.0

	var card := _card(root, 288, 96, 952, 598)
	var box := _card_body(card, 26)

	box.add_child(_label_node("画    面", 13, _muted()))
	box.add_child(_gap(10))
	box.add_child(_setting_row("分辨率", GoStyle.segmented(["1280×720", "1920×1080", "2560×1440"], 0)))
	box.add_child(_gap(6))
	box.add_child(_setting_row("阴影质量", GoStyle.segmented(["关", "低", "高"], 2)))
	box.add_child(_gap(6))
	box.add_child(_setting_row("抗锯齿", GoStyle.segmented(["关", "2×", "4×"], 1)))
	box.add_child(_gap(6))
	var tog := GoStyle.toggle("", false)
	tog.button_pressed = true
	box.add_child(_setting_row("垂直同步", tog))
	box.add_child(_gap(14))
	box.add_child(_rule_node(900))
	box.add_child(_gap(14))
	box.add_child(_label_node("音    频", 13, _muted()))
	box.add_child(_gap(10))
	box.add_child(_slider_row("主音量", 80.0))
	box.add_child(_gap(4))
	box.add_child(_slider_row("音乐", 55.0))
	box.add_child(_gap(4))
	box.add_child(_slider_row("引擎", 75.0))
	box.add_child(_gap(4))
	box.add_child(_slider_row("音效", 85.0))

	_label(root, 40, 656, 600, "Esc  返回", 13, _muted())


## 暂停：暗背景 + 居中面板。
func _screen_pause(root: Control) -> void:
	_hero_stage(root, CARS[0])
	_bg_solid(root, Color(0.016, 0.024, 0.035, 0.72))
	_label(root, 0, 58, 1280, "暂    停", 32, Color.WHITE, true, HORIZONTAL_ALIGNMENT_CENTER)

	var card := _card(root, 420, 104, 440, 540)
	var box := _card_body(card, 26)
	for item in [["继续游戏", true], ["重新开始", false], ["设置", false], ["返回主菜单", false]]:
		var b := GoStyle.button(item[0], Callable(), GoStyle.Tone.PRIMARY if item[1] else GoStyle.Tone.NORMAL)
		b.custom_minimum_size = Vector2(388, 54)
		box.add_child(b)
		box.add_child(_gap(8))
	box.add_child(_gap(6))
	box.add_child(_rule_node(388))
	box.add_child(_gap(14))
	box.add_child(_slider_row("音量", 80.0, 220))
	box.add_child(_gap(10))
	box.add_child(_setting_row("视角", GoStyle.segmented(["跟车", "车后", "车內"], 0)))

	_label(root, 0, 668, 1280, "Esc  继续游戏", 13, _muted(), false, HORIZONTAL_ALIGNMENT_CENTER)


## 结算：名次 + 总时间 + 圈速表 + 按钮。
func _screen_result(root: Control) -> void:
	_bg_solid(root, _bg())
	_gradient(root, Color(0.10, 0.075, 0.025, 0.55), Color(0.039, 0.051, 0.071, 0.0))

	_label(root, 0, 52, 1280, "第 1 名", 54, _accent(), true, HORIZONTAL_ALIGNMENT_CENTER)
	_label(root, 0, 122, 1280, "沙漠公路 · 宝马 E30", 15, _muted(), false, HORIZONTAL_ALIGNMENT_CENTER)

	var total := Label.new()
	total.text = "03:12.45"
	total.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	total.add_theme_font_override(&"font", _font_num)
	total.add_theme_font_size_override(&"font_size", 76)
	total.add_theme_color_override(&"font_color", Color.WHITE)
	total.position = Vector2(0, 154)
	total.size = Vector2(1280, 92)
	root.add_child(total)

	_label(root, 0, 244, 1280, "总用时", 14, _muted(), false, HORIZONTAL_ALIGNMENT_CENTER)

	var card := _card(root, 380, 296, 520, 236)
	var box := _card_body(card, 24)
	box.add_child(_label_node("圈    速", 13, _muted()))
	box.add_child(_gap(8))
	for lap in [["第 1 圈", "01:04.12", false], ["第 2 圈", "01:03.55", true], ["第 3 圈", "01:04.78", false]]:
		box.add_child(_lap_row(lap[0], lap[1], lap[2]))
		box.add_child(_gap(4))

	var again := GoStyle.button("再来一局", Callable(), GoStyle.Tone.PRIMARY)
	again.position = Vector2(440, 560)
	again.size = Vector2(180, 56)
	root.add_child(again)
	var back := GoStyle.button("返回主菜单", Callable())
	back.position = Vector2(660, 560)
	back.size = Vector2(180, 56)
	root.add_child(back)


# ── 3D 展台 ───────────────────────────────────────────────────────────

## 铺满整屏的车模展台（菜单背景 / 暂停背景）。
func _hero_stage(parent: Control, car: Dictionary) -> void:
	var holder := SubViewportContainer.new()
	holder.stretch = true
	holder.stretch_shrink = 1
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	parent.add_child(holder)
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	vp.transparent_bg = true
	vp.own_world_3d = true
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.msaa_3d = Viewport.MSAA_4X
	holder.add_child(vp)
	_build_car_stage(vp, car, true)


## 在视口里搭一个干净的车模展台（独立世界，不吃游戏场景的光和雾）。
## hero = true 时是整屏背景（车偏右、地面上带一圈光），false 时是卡片里的展台。
func _build_car_stage(vp: SubViewport, car: Dictionary, hero: bool) -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.04, 0.05, 0.07, 0.0)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.55, 0.62, 0.75)
	e.ambient_light_energy = 1.05
	e.tonemap_mode = Environment.TONE_MAPPER_ACES
	e.glow_enabled = true
	e.glow_intensity = 0.55
	e.glow_strength = 1.0
	e.glow_bloom = 0.08
	e.glow_hdr_threshold = 1.1
	env.environment = e
	vp.add_child(env)

	var key := DirectionalLight3D.new()
	key.rotation_degrees = Vector3(-42.0, 152.0, 0.0)
	key.light_energy = 2.4
	key.light_color = Color(1.0, 0.97, 0.92)
	key.shadow_enabled = false
	vp.add_child(key)

	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-18.0, -40.0, 0.0)
	fill.light_energy = 0.5
	fill.light_color = Color(0.72, 0.80, 1.0)
	fill.shadow_enabled = false
	vp.add_child(fill)

	# 轮廓光：从车后打一盏暖光，把车的边缘勾出来（不然深色车在深色底上就没了）
	var rim := DirectionalLight3D.new()
	rim.rotation_degrees = Vector3(-8.0, 28.0, 0.0)
	rim.light_energy = 1.4
	rim.light_color = Color(1.0, 0.82, 0.55)
	rim.shadow_enabled = false
	vp.add_child(rim)

	# 展台：一个圆台。无限大平面会把整个下半屏照亮，看着像一堵灰墙。
	var ground := MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = 2.4 if hero else 3.6
	disc.bottom_radius = disc.top_radius
	disc.height = 0.12
	disc.radial_segments = 64
	ground.mesh = disc
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.055, 0.060, 0.075)
	mat.roughness = 0.95
	mat.metallic = 0.0
	ground.material_override = mat
	ground.position = Vector3(0, -0.06, 0)
	vp.add_child(ground)

	var cam := Camera3D.new()
	if hero:
		cam.fov = 36.0
		cam.position = Vector3(3.0, 1.95, 8.0)
		cam.look_at_from_position(cam.position, Vector3(0.35, 0.62, 0.0), Vector3.UP)
		# 把车推到画面右边：向左平移视锥
		cam.h_offset = -2.1
	else:
		cam.fov = 32.0
		cam.position = Vector3(4.4, 2.05, 5.0)
		cam.look_at_from_position(cam.position, Vector3(0.0, 0.66, 0.0), Vector3.UP)
	vp.add_child(cam)
	cam.current = true

	var pivot := Node3D.new()
	pivot.rotation.y = deg_to_rad(140.0)
	vp.add_child(pivot)

	var model := CarModel.get_model(car["model"], car["yaw"])
	pivot.add_child(model.build_display_node(car["paint"]))


# ── 布局小组件 ─────────────────────────────────────────────────────────

## 左侧导航行。选中态：强调色左边条 + 淡底 + 箭头。
func _nav_row(parent: Control, x: float, y: float, w: float, icon: StringName,
		text: String, selected: bool) -> void:
	var h := 48.0
	if selected:
		var hl := Panel.new()
		hl.add_theme_stylebox_override(&"panel", GoStyle.box(GoTheme.BOX_CARD, _accent()))
		hl.position = Vector2(x, y)
		hl.size = Vector2(w, h)
		hl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parent.add_child(hl)
		var bar := ColorRect.new()
		bar.color = _accent()
		bar.position = Vector2(x, y)
		bar.size = Vector2(3, h)
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parent.add_child(bar)
	var glyph := GoUi.icons().node(icon, 20, _accent() if selected else _muted())
	glyph.position = Vector2(x + 20, y + (h - 20) * 0.5)
	glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(glyph)
	_label(parent, x + 54, y + 12, w - 90, text, 19, Color.WHITE if selected else _secondary())
	if selected:
		var chev := GoUi.icons().node(&"chevron_right", 18, _accent())
		chev.position = Vector2(x + w - 32, y + (h - 18) * 0.5)
		chev.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parent.add_child(chev)


## 顶栏：返回 + 标题 + 右边说明。
func _top_bar(parent: Control, title: String, right_hint: String) -> void:
	var back := GoStyle.icon_button(&"back", Callable(), 20, "")
	back.position = Vector2(36, 28)
	back.size = Vector2(40, 40)
	parent.add_child(back)
	_label(parent, 92, 32, 500, title, 26, Color.WHITE, true)
	if not right_hint.is_empty():
		_label(parent, 780, 38, 460, right_hint, 14, _muted(), false, HORIZONTAL_ALIGNMENT_RIGHT)


## 车单行：车名 + 定位 + 三条属性（横向一排，省高度）。
func _car_row(parent: Control, x: float, y: float, w: float, car: Dictionary, selected: bool) -> void:
	var card := _card(parent, x, y, w, 128, _accent() if selected else Color.TRANSPARENT)
	var box := _card_body(card, 18)
	box.add_child(_label_node(car["name"], 21, _accent() if selected else Color.WHITE, true))
	box.add_child(_gap(2))
	box.add_child(_label_node(car["tag"], 13, _muted()))
	box.add_child(_gap(8))
	var trio := HBoxContainer.new()
	trio.add_theme_constant_override(&"separation", 18)
	for i in car["stats"].size():
		trio.add_child(_stat_bar(car["stat_names"][i], car["stats"][i]))
	box.add_child(trio)


## 一条属性：上头名字，下头一条进度条。
## 用两个 ColorRect 自绘而不是 ProgressBar —— 主题给的 ProgressBar 最小高度
## 压不下去（每行 34 px，一屏放不下三台车）。
func _stat_bar(text: String, value: float) -> Control:
	var col := VBoxContainer.new()
	col.add_theme_constant_override(&"separation", 3)
	col.custom_minimum_size = Vector2(92, 0)
	var l := GoStyle.label(text, GoTheme.ROLE_BODY, _muted())
	GoStyle.pin_font_size(l, 11)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(l)
	var track := Control.new()
	track.custom_minimum_size = Vector2(92, 6)
	track.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var bg := ColorRect.new()
	bg.color = Color(1, 1, 1, 0.09)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	track.add_child(bg)
	var fill := ColorRect.new()
	fill.color = _accent()
	fill.position = Vector2.ZERO
	fill.size = Vector2(92.0 * value, 6)
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	track.add_child(fill)
	col.add_child(track)
	return col


## 一张卡片面板（带边框的深色底）。
func _card(parent: Control, x: float, y: float, w: float, h: float,
		accent := Color.TRANSPARENT) -> PanelContainer:
	var pc := PanelContainer.new()
	var face := GoStyle.box(GoTheme.BOX_CARD, accent)
	pc.add_theme_stylebox_override(&"panel", face)
	pc.position = Vector2(x, y)
	pc.size = Vector2(w, h)
	pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(pc)
	return pc


## 卡片里的内容层：内边距 + 竖排容器。
func _card_body(card: PanelContainer, pad: int) -> VBoxContainer:
	var margin := MarginContainer.new()
	margin.add_theme_constant_override(&"margin_left", pad)
	margin.add_theme_constant_override(&"margin_top", pad)
	margin.add_theme_constant_override(&"margin_right", pad)
	margin.add_theme_constant_override(&"margin_bottom", pad)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 6)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(box)
	return box


## 一行「标签 + 控件」，控件靠右。
func _setting_row(text: String, control: Control) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 16)
	var l := GoStyle.label(text, GoTheme.ROLE_BODY, _secondary())
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(l)
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(control)
	return row


## 一行「标签 + 滑条 + 数值」。
func _slider_row(text: String, value: float, bar_width := 300.0) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 16)
	var l := GoStyle.label(text, GoTheme.ROLE_BODY, _secondary())
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(l)
	var s := GoStyle.slider(0, 100, 1)
	s.value = value
	s.custom_minimum_size = Vector2(bar_width, 26)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(s)
	var v := GoStyle.label("%d%%" % roundi(value), GoTheme.ROLE_BODY, _muted())
	v.custom_minimum_size = Vector2(48, 0)
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(v)
	return row


## 圈速表的一行。
func _lap_row(text: String, value: String, best: bool) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 10)
	var l := GoStyle.label(text, GoTheme.ROLE_BODY, _muted())
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(l)
	if best:
		var tag := GoStyle.label("最快圈", GoTheme.ROLE_CAPTION, _accent())
		GoStyle.pin_font_size(tag, 12)
		tag.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(tag)
	var v := Label.new()
	v.text = value
	v.add_theme_font_override(&"font", _font_num)
	v.add_theme_font_size_override(&"font_size", 22)
	v.add_theme_color_override(&"font_color", _accent() if best else Color.WHITE)
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	v.custom_minimum_size = Vector2(110, 0)
	row.add_child(v)
	return row


## 竖排间隙。
func _gap(height: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, height)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


## 一个只用来占位的标签节点（放进竖排容器里）。
func _label_node(text: String, size: int, ink: Color, bold := false) -> Label:
	var l := GoStyle.label(text, GoTheme.ROLE_BODY, ink)
	GoStyle.pin_font_size(l, size)
	if bold:
		l.add_theme_font_override(&"font", _font_bold)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## 一条分隔线（放进竖排容器里）。
func _rule_node(w: float) -> Control:
	var line := ColorRect.new()
	line.color = Color(1, 1, 1, 0.10)
	line.custom_minimum_size = Vector2(w, 1)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line


## 一行文字（绝对定位用）。
func _label(parent: Control, x: float, y: float, w: float, text: String, size := 18,
		ink := Color.TRANSPARENT, bold := false,
		align := HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var l := _label_node(text, size, ink, bold)
	l.position = Vector2(x, y)
	l.size = Vector2(w, float(size) * 1.6)
	l.horizontal_alignment = align
	parent.add_child(l)
	return l


## 一条分隔线（绝对定位用）。
func _rule(parent: Control, x: float, y: float, w: float) -> void:
	var line := _rule_node(w)
	line.position = Vector2(x, y)
	line.size = Vector2(w, 1)
	parent.add_child(line)


## 车漆色板里的一格。
func _swatch(parent: Control, x: float, y: float, color: Color, selected: bool) -> void:
	var box := Panel.new()
	var face := _flat(color, 16)
	if selected:
		face.border_color = _accent()
		face.set_border_width_all(2)
	box.add_theme_stylebox_override(&"panel", face)
	box.position = Vector2(x, y)
	box.size = Vector2(32, 32)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(box)


## 一个纯色圆角块（做底板用）。
func _flat(color: Color, radius: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_corner_radius_all(radius)
	return sb


func _bg_photo(parent: Control, path: String, dim: float) -> void:
	var tr := TextureRect.new()
	tr.texture = load(path) as Texture2D
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	tr.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(tr)
	if dim > 0.0:
		var scrim := ColorRect.new()
		scrim.color = Color(0.016, 0.024, 0.035, dim)
		scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		scrim.mouse_filter = Control.MOUSE_FILTER_IGNORE
		parent.add_child(scrim)


func _bg_solid(parent: Control, color: Color) -> void:
	var r := ColorRect.new()
	r.color = color
	r.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(r)


## 横向渐变（左浓右淡），压住照片上的文字。
func _gradient(parent: Control, from: Color, to: Color) -> void:
	var g := Gradient.new()
	g.set_color(0, from)
	g.set_color(1, to)
	var tex := GradientTexture2D.new()
	tex.gradient = g
	tex.width = 1280
	tex.height = 720
	tex.fill_from = Vector2(0, 0)
	tex.fill_to = Vector2(0.78, 0)
	var tr := TextureRect.new()
	tr.texture = tex
	tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tr.stretch_mode = TextureRect.STRETCH_SCALE
	tr.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	tr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(tr)


func _cat_icon(cat: String) -> StringName:
	match cat:
		"画面": return &"display"
		"音频": return &"volume_2"
		"操作": return &"steering_wheel"
		"难度": return &"gauge"
		_: return &"message_language"


# ── 取色 ───────────────────────────────────────────────────────────────

func _accent() -> Color:
	return GoUi.color(GoTheme.ACCENT)


func _muted() -> Color:
	return GoUi.color(GoTheme.MUTED)


func _secondary() -> Color:
	return GoUi.color(GoTheme.SECONDARY)


func _bg() -> Color:
	return GoUi.color(GoTheme.BACKGROUND)
