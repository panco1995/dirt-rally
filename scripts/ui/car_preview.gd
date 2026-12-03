extends Control
class_name CarPreview
## 选车页的车模预览：一个独立的 3D 视口，车慢慢转。
##
## 为什么要独立视口：菜单是 Control 叠在游戏画面上的。
## 把车直接塞进游戏世界，它会被地形高度、比赛相机的雾、天空盒一起影响，
## 看着不像「展厅里的展车」，还可能被赛道上的道具挡住。
## SubViewport + own_world_3d 给它一个干净的世界：自己的背景、自己的灯光。
##
## 换车不卡：车模的加载和拆分只要 8~11 ms（实测七台共 62 ms），
## 所以切焦点时直接换，不用预加载也不用转圈。
##
## 「确定」按钮放在预览面板里（车下方），不在列表末尾：
##   鼠标：点列表里的车 = 选中它（打勾），点车下方的「确定」= 下一步。
##   列表末尾放确定按钮的话，鼠标要点完列表再移到右边才找得到；
##   放预览下面，选完车视线不用挪窝就能点。
##   键盘：列表里按 Tab 一下就到「确定」，不用按 7 次下方向键。

## 展台转速（弧度 / 秒）。慢一点，看得清细节。
const SPIN_SPEED := 0.5
## 「确定」按钮的宽度
const CONFIRM_WIDTH := 300.0
## 视口分辨率（会被 SubViewportContainer 缩放到实际大小）
const VIEW_SIZE := Vector2i(420, 300)

## 点了「确定」——菜单接上这个信号去翻下一页
signal confirm_pressed

## 「确定」按钮（门禁要点它）
var confirm_button: Button = null

var _viewport: SubViewport
var _pivot: Node3D            ## 旋转支点：车挂在它下面，它绕 Y 转
var _car: Node3D = null
var _model: CarModel = null


func _ready() -> void:
	custom_minimum_size = Vector2(420, 300)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	# 展台底板：半透明深色 + 细边框，跟菜单其它面板一个风格。
	# 不加的话车直接浮在菜单渐变背景上，看不出这是个「展台」。
	var back := ColorRect.new()
	back.color = Color(0.05, 0.06, 0.08, 0.72)
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(back)

	# 上车下按钮：视口 + 「确定」
	var stack := VBoxContainer.new()
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 底部留 8 px：按钮的样式本身带一点外扩，贴死底边会溢出展台底板
	stack.offset_bottom = -8.0
	stack.add_theme_constant_override("separation", 10)
	stack.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(stack)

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
	cam.fov = 36.0
	cam.position = Vector3(4.9, 2.35, 5.5)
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

	# 「确定」按钮：选完车按它才进下一页
	var confirm := MenuTheme.make_option_button(I18n.t("menu.confirm"), CONFIRM_WIDTH, 24, 46)
	confirm.pressed.connect(func() -> void: confirm_pressed.emit())
	stack.add_child(confirm)
	confirm_button = confirm


## 换一台车预览。传 null 清空。
func show_car(model: CarModel) -> void:
	if model == _model:
		return
	_model = model
	if _car != null:
		_pivot.remove_child(_car)
		_car.queue_free()
		_car = null
	if model == null:
		return
	_car = model.build_display_node()
	_pivot.add_child(_car)


func _process(delta: float) -> void:
	if _pivot != null:
		_pivot.rotate_y(delta * SPIN_SPEED)
