class_name LoadingScreen
extends Control
## 加载界面：标题 + 动态进度条 + 阶段文案。
##
## 加载完**直接开赛** —— 以前这里是「停 5 秒等玩家按任意键开始」，
## 现在去掉了：加载条走完就进比赛，接着是 3 秒倒计时。
##
## 进度条是「动态」的：阶段推进时只改目标值，显示值每帧往目标靠 ——
## 阶段耗时不均匀（雕刻地形最慢），直接跳会一卡一卡。

const BAR_WIDTH := 520.0
const BAR_HEIGHT := 14.0
## 进度条每秒追多少个百分点（追得比阶段快，看起来才顺）
const BAR_SPEED := 90.0

const ACCENT := Color(1.0, 0.78, 0.22)
const TEXT := Color(0.94, 0.94, 0.91)
const TEXT_DIM := Color(0.62, 0.63, 0.66)

var _bar: ProgressBar
var _stage_label: Label
var _target := 0.0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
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


# ---------------------------------------------------------------- 运行

func _process(delta: float) -> void:
	if _bar != null and absf(_bar.value - _target) > 0.05:
		_bar.value = move_toward(_bar.value, _target, BAR_SPEED * delta)
