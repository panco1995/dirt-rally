extends Control
class_name CarPreview
## 选车页的车模预览：一个独立的 3D 视口，车慢慢转。
##
## 为什么要独立视口：菜单是 Control 叠在游戏画面上的。
## 把车直接塞进游戏世界，它会被地形高度、比赛相机的雾、天空盒一起影响，
## 看着不像「展厅里的展车」，还可能被赛道上的道具挡住。
## SubViewport + own_world_3d 给它一个干净的世界：自己的背景、自己的灯光。
##
## 换车不卡：单台车模的加载和拆分只要 8~11 ms（当时实测七台共 62 ms），
## 所以切焦点时直接换，不用预加载也不用转圈。
##
## 「确定 / 返回」放在预览面板里，不在左边的列表末尾：
##   鼠标：点列表里的车 = 选中它（打勾），点面板上的「确定」= 下一步。
##   列表末尾放确定按钮的话，鼠标要点完列表再移到右边才找得到；
##   放预览这边，选完车视线不用挪窝就能点。
##   键盘：列表里按 Tab 一下就到「返回 / 确定」，不用按 9 次下方向键。
##   列表顶到屏幕底的时候（车多的时候），再往列表里塞按钮会把最后一项挤出去。
##   这两个按钮都不在菜单的 _buttons 表里 —— 那张表是「下标 = CARS / MAPS 的下标」，
##   往里追加按钮会把「点第几个按钮 = 第几台车」的对应关系弄错位。
##
## 面板从上到下三段：
##   顶部   「返回 / 确定」并排
##   中间   3D 视口（车模展台）
##   底部   插槽：菜单把「引擎调教」那一排四个按钮塞进来
## 「返回 / 确定」挪到顶部，是因为底部那一行让给调教了
## （调教跟着车模看，选完车顺手就换一套）。

## 展台转速（弧度 / 秒）。慢一点，看得清细节。
const SPIN_SPEED := 0.5
## 展台模式（主菜单背景）的相机：比面板模式远一点、角度低一点，
## 整车能整个入画，车头朝着画面左边（菜单栏在左边，不能挡着）。
const SHOWCASE_FOV := 31.0
const SHOWCASE_POS := Vector3(4.7, 2.15, 8.9)
const SHOWCASE_TARGET := Vector3(0.0, 0.62, 0.0)
## 面板宽度。左边是车列表（440），右边是这个面板，中间 30 的间距 —— 440+30+480=950，
## 1280 的窗口放得下（左右各留 140）。
## 480 是量出来的：四套调教排一行，日文最长（「モンスタートラック」16 号字 144 px，
## 加上内边距整行 440 px），480 放得下还有富余。
const PANEL_WIDTH := 480.0
## 面板高度：中间的 3D 视口留 ~280 px（顶部操作行 46 + 底部两行选项 ~110 + 间距）
## 底部现在有两行：车漆色板 + 引擎调教。
const PANEL_HEIGHT := 525.0
## 顶部操作行的宽度：150 + 10（间距）+ 320 = 面板宽度 480
const BACK_WIDTH := 150.0
const CONFIRM_WIDTH := 320.0
## 视口分辨率：SubViewportContainer 的 stretch = true 会自动把视口尺寸
## 对齐成容器的尺寸（1:1 显示，车不会被拉扁拉长），这里给的是初始值。
const VIEW_SIZE := Vector2i(480, 330)
## 点了「确定」——菜单接上这个信号去翻下一页
signal confirm_pressed
## 点了「返回」——菜单接上这个信号退回上一层
signal back_pressed

## 「确定」按钮（门禁要点它）
var confirm_button: Button = null
## 「返回」按钮
var back_button: Button = null
## 展台模式：只显示车，不带「返回 / 确定」那排按钮。
## 主菜单拿它当背景（右边摆一台慢慢转的车）——
## 面板模式是「选车页的右侧预览」，展台模式是「主菜单的背景展台」，
## 两种用途的相机距离差很远，所以分开做。
var showcase := false

var _viewport: SubViewport
var _footer: VBoxContainer           ## 底部插槽：车漆色板 + 引擎调教塞在这
var _pending_footers: Array = []    ## 还没进树就先塞进来的内容（_ready 之后再挂）
var _pivot: Node3D            ## 旋转支点：车挂在它下面，它绕 Y 转
var _car: Node3D = null
var _model: CarModel = null
var _paint: Dictionary = {}    ## 当前车的染色规格（见 CarPaint）


func _ready() -> void:
	if showcase:
		# 展台模式：整个控件铺满父容器（主菜单把它摆在右半边）
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		custom_minimum_size = Vector2.ZERO
	else:
		custom_minimum_size = Vector2(PANEL_WIDTH, PANEL_HEIGHT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	# 展台底板：半透明深色 + 细边框，跟菜单其它面板一个风格。
	# 不加的话车直接浮在菜单渐变背景上，看不出这是个「展台」。
	var back := Panel.new()
	if showcase:
		back.add_theme_stylebox_override(&"panel", StyleBoxEmpty.new())
	else:
		back.add_theme_stylebox_override(&"panel", GoStyle.box(GoTheme.BOX_CARD))
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(back)

	# 三段式：顶部「返回 / 确定」→ 中间 3D 视口 → 底部插槽（引擎调教那一行）
	var stack := VBoxContainer.new()
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 底部留 8 px：按钮的样式本身带一点外扩，贴死底边会溢出展台底板
	stack.offset_bottom = 0.0 if showcase else -8.0
	stack.add_theme_constant_override("separation", 10)
	stack.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(stack)

	# 顶部操作行：「返回」+「确定」并排（展台模式不要这一排）
	if not showcase:
		var actions := HBoxContainer.new()
		actions.add_theme_constant_override("separation", 10)
		stack.add_child(actions)

		var back_btn := MenuTheme.make_option_button(I18n.t("menu.back"), BACK_WIDTH, 24, 46)
		back_btn.set_meta("i18n_key", "menu.back")
		back_btn.pressed.connect(func() -> void: back_pressed.emit())
		actions.add_child(back_btn)
		back_button = back_btn

		# 「确定」按钮：选完车按它才进下一页
		var confirm := MenuTheme.make_option_button(I18n.t("menu.confirm"), CONFIRM_WIDTH, 24, 46,
			12)
		GoStyle.style_button(confirm, GoStyle.Tone.PRIMARY)
		confirm.set_meta("i18n_key", "menu.confirm")
		confirm.pressed.connect(func() -> void: confirm_pressed.emit())
		actions.add_child(confirm)
		confirm_button = confirm

	# 视口容器：把视口纹理铺满本控件
	var holder := SubViewportContainer.new()
	holder.stretch = true
	holder.stretch_shrink = 1
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	stack.add_child(holder)

	_viewport = SubViewport.new()
	_viewport.size = VIEW_SIZE
	_viewport.transparent_bg = true
	_viewport.own_world_3d = true      # 独立世界：不吃游戏场景的光和雾
	_viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	_viewport.msaa_3d = Viewport.MSAA_4X
	holder.add_child(_viewport)

	# 环境：透明背景 + 环境光（没有环境光的话背光面会黑成一片）
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.04, 0.05, 0.07, 0.0)   ## alpha 0 = 透出菜单背景
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.58, 0.64, 0.76)
	e.ambient_light_energy = 0.9
	# 色调映射要跟游戏内一致（ACES），否则菜单里和赛道上看到的同一台车是两个颜色
	e.tonemap_mode = Environment.TONE_MAPPER_ACES
	e.tonemap_exposure = 1.0
	# 车灯 / 金属高光的溢出，和游戏内同一套参数
	e.glow_enabled = true
	e.glow_intensity = 0.55
	e.glow_strength = 1.0
	e.glow_bloom = 0.08
	e.glow_hdr_threshold = 1.1
	e.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	env.environment = e
	_viewport.add_child(env)

	# 主光：从左前上方打下来
	var key := DirectionalLight3D.new()
	key.rotation_degrees = Vector3(-42.0, 152.0, 0.0)
	key.light_energy = 1.5
	key.light_color = Color(1.0, 0.97, 0.92)
	key.shadow_enabled = false
	_viewport.add_child(key)

	# 补光：从右后方勾个边，不然车尾太暗
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-18.0, -40.0, 0.0)
	fill.light_energy = 0.5
	fill.light_color = Color(0.72, 0.80, 1.0)
	fill.shadow_enabled = false
	_viewport.add_child(fill)

	# 相机：四分之三前侧方，俯视一点点
	var cam := Camera3D.new()
	if showcase:
		# 展台模式：远一点、低一点，整车入画（主菜单背景，不是选车预览）
		cam.fov = SHOWCASE_FOV
		cam.position = SHOWCASE_POS
		cam.look_at_from_position(cam.position, SHOWCASE_TARGET, Vector3.UP)
	else:
		cam.fov = 34.0
		cam.position = Vector3(4.3, 2.05, 4.9)
		# _ready() 里节点还没进树，look_at() 会报错（"Node not inside tree"），
		# 必须用 look_at_from_position()
		cam.look_at_from_position(cam.position, Vector3(0.0, 0.66, 0.0), Vector3.UP)
	_viewport.add_child(cam)
	cam.current = true

	_pivot = Node3D.new()
	# 初始转角：车头朝 -Z，相机在 +X+Z 方向。
	# 不预转的话开场看到的是车尾，开场就该是前侧四分之三视角。
	_pivot.rotation.y = deg_to_rad(140.0)
	_viewport.add_child(_pivot)

	# 底部插槽：菜单把「引擎调教」那一排按钮塞进来
	# （GameMenu._build_tuning_row）。空着也不影响 —— 面板只是矮一截。
	# 展台模式不要这个插槽：主菜单背景不摆控件。
	if not showcase:
		_footer = VBoxContainer.new()
		_footer.add_theme_constant_override("separation", 4)
		_footer.alignment = BoxContainer.ALIGNMENT_CENTER
		stack.add_child(_footer)
		# 面板还没进树的时候菜单就把内容塞过来了（set_footer 先存着）
		for c in _pending_footers:
			_footer.add_child(c)
	_pending_footers.clear()


## 菜单把额外内容塞进面板底部那一行。
func set_footer(control: Control) -> void:
	if control == null:
		return
	if _footer == null:
		# 面板还没进树（_ready 没跑），先存着，等 _ready 建好插槽再挂
		_pending_footers.append(control)
		return
	_footer.add_child(control)


## 语言换了：把两个按钮的文字按新语言重刷一遍。
## 面板里的按钮不在菜单的 _buttons 表里，菜单那边刷文字时照顾不到它们。
func refresh_texts() -> void:
	for b: Button in [back_button, confirm_button]:
		if b != null:
			b.text = I18n.t(str(b.get_meta("i18n_key", "")))


## 加载世界期间把两个按钮都禁掉（跟菜单里其它按钮一样）。
## 不禁的话，载入过程中点「返回」会退回上一页、点「确定」会再发一次 start_game。
func set_actions_disabled(on: bool) -> void:
	for b: Button in [back_button, confirm_button]:
		if b != null:
			b.disabled = on


## 换一台车预览。传 null 清空。
##
## paint：车漆染色规格（见 CarPaint）。跟车型表里给的是同一份，
## 所以菜单里看到的颜色就是赛道上看到的颜色。
func show_car(model: CarModel, paint: Dictionary = {}) -> void:
	# 同一台车 + 同一份染色 → 不用重建（切换焦点时每台车都会调一次）
	if model == _model and paint.hash() == _paint.hash():
		return
	_model = model
	_paint = paint
	if _car != null:
		_pivot.remove_child(_car)
		_car.queue_free()
		_car = null
	if model == null:
		return
	_car = model.build_display_node(paint)
	_pivot.add_child(_car)


func _process(delta: float) -> void:
	if _pivot != null:
		_pivot.rotate_y(delta * SPIN_SPEED)
