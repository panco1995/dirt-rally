class_name LoadingScreen
extends Control
## 加载界面：标题 + 动态进度条 + 阶段文案。
##
## 加载完之后不直接开赛 —— 停 5 秒等玩家按任意键开始
## （这 5 秒里按了键就立刻开始）。玩家得看一眼赛道、想一下怎么开；
## 倒计时一上来就被 GO! 糊脸是很没参与感的。
##
## 进度条是「动态」的：阶段推进时只改目标值，显示值每帧往目标靠 ——
## 阶段耗时不均匀（雕刻地形最慢），直接跳会一卡一卡。
##
## 必须 PROCESS_MODE_ALWAYS：等待玩家按键的那 5 秒里树是暂停的
## （免得车在加载界面底下偷偷溜走），暂停的树不再处理输入。

signal start_requested()

## 等待玩家按键的秒数
const WAIT_SECONDS := 5.0
const BAR_WIDTH := 520.0
const BAR_HEIGHT := 14.0
## 进度条每秒追多少个百分点（追得比阶段快，看起来才顺）
const BAR_SPEED := 90.0

const ACCENT := Color(1.0, 0.78, 0.22)
const TEXT := Color(0.94, 0.94, 0.91)
const TEXT_DIM := Color(0.62, 0.63, 0.66)

var _bar: ProgressBar
var _stage_label: Label
var _hint_label: Label
var _count_label: Label
var _target := 0.0
var _waiting := false
var _done := false
var _left := 0.0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	# 等待按键期间树是暂停的，菜单要是不设 ALWAYS 就收不到按键
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()


# ---------------------------------------------------------------- 构建

func _build() -> void:
	# 背景：竖向渐变（夜色天空 → 沙地），和主菜单同一套配色
	var grad := Gradient.new()
	grad.set_color(0, Color(0.04, 0.05, 0.09))
	grad.set_color(1, Color(0.16, 0.11, 0.08))
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.width = 8
	tex.height = 256
	tex.fill_from = Vector2(0, 0)
	tex.fill_to = Vector2(0, 1)
	var bg := TextureRect.new()
	bg.texture = tex
	bg.stretch_mode = TextureRect.STRETCH_SCALE
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)

	var box := VBoxContainer.new()
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override("separation", 12)
	center.add_child(box)

	var title := Label.new()
	title.text = I18n.t("game.title")
	title.add_theme_font_size_override("font_size", 52)
	title.add_theme_color_override("font_color", ACCENT)
	box.add_child(_centered(title))

	var sub := Label.new()
	sub.text = "D I R T   R A L L Y"
	sub.add_theme_font_size_override("font_size", 18)
	sub.add_theme_color_override("font_color", TEXT_DIM)
	box.add_child(_centered(sub))
	box.add_child(_spacer(30))

	_bar = ProgressBar.new()
	_bar.show_percentage = false
	_bar.min_value = 0.0
	_bar.max_value = 100.0
	_bar.value = 0.0
	_bar.custom_minimum_size = Vector2(BAR_WIDTH, BAR_HEIGHT)
	_bar.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_bar.add_theme_stylebox_override("background", _bar_style(Color(1, 1, 1, 0.08)))
	_bar.add_theme_stylebox_override("fill", _bar_style(Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.92)))
	box.add_child(_bar)

	_stage_label = Label.new()
	_stage_label.text = ""
	_stage_label.add_theme_font_size_override("font_size", 20)
	_stage_label.add_theme_color_override("font_color", TEXT_DIM)
	box.add_child(_centered(_stage_label))
	box.add_child(_spacer(20))

	# 等待阶段才显示的东西
	_hint_label = Label.new()
	_hint_label.text = I18n.t("load.press_any_key")
	_hint_label.add_theme_font_size_override("font_size", 24)
	_hint_label.add_theme_color_override("font_color", TEXT)
	_hint_label.visible = false
	box.add_child(_centered(_hint_label))

	_count_label = Label.new()
	_count_label.add_theme_font_size_override("font_size", 72)
	_count_label.add_theme_color_override("font_color", ACCENT)
	_count_label.visible = false
	box.add_child(_centered(_count_label))


func _bar_style(color: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_corner_radius_all(3)
	return sb


func _centered(label: Label) -> CenterContainer:
	var cc := CenterContainer.new()
	cc.add_child(label)
	return cc


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


# ---------------------------------------------------------------- 对外接口

## 当前阶段的名字（"生成材质与贴图…"）
func set_stage(text: String) -> void:
	if _stage_label:
		_stage_label.text = text


## 设置进度目标（0~1）。显示值会平滑追过去。
func set_progress(v: float) -> void:
	_target = clampf(v, 0.0, 1.0) * 100.0


## 加载完了：进入「按任意键开始」的等待状态
func wait_for_start() -> void:
	_waiting = true
	_left = WAIT_SECONDS
	if _hint_label:
		_hint_label.visible = true
	if _count_label:
		_count_label.visible = true
	_update_count()


## 现在是不是在等玩家按键（门禁 / 调试用）
func is_waiting() -> bool:
	return _waiting and not _done


## 跳过等待，直接开始
func start_now() -> void:
	_start()


# ---------------------------------------------------------------- 运行

func _process(delta: float) -> void:
	if _bar != null and absf(_bar.value - _target) > 0.05:
		_bar.value = move_toward(_bar.value, _target, BAR_SPEED * delta)
	if _waiting and not _done:
		_left -= delta
		_update_count()
		if _left <= 0.0:
			# 没人按就自己开始 —— 不能把人卡在这儿
			_start()


func _update_count() -> void:
	if _count_label:
		_count_label.text = str(maxi(int(ceil(_left)), 1))


func _start() -> void:
	if _done:
		return
	_done = true
	_waiting = false
	if _count_label:
		_count_label.visible = false
	start_requested.emit()


## 任意键 / 鼠标 / 手柄按钮都能开始
func _unhandled_input(event: InputEvent) -> void:
	if not _waiting or _done:
		return
	var pressed := false
	if event is InputEventKey:
		pressed = event.pressed and not event.is_echo()
	elif event is InputEventMouseButton:
		pressed = event.pressed
	elif event is InputEventJoypadButton:
		pressed = event.pressed
	if not pressed:
		return
	_start()
	get_viewport().set_input_as_handled()
