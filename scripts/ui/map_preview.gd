extends Control
class_name MapPreview
## 选地图页的路线预览：把赛道的平面走向画成一条线。
##
## 画的是**平面走向**（x,z），不带高度 —— 俯视看路线，高度没有意义。
## 走向用 `TrackPath.generate_outline()` 生成，跟正式建赛道的走同一套代码，
## 所以预览画的和实际跑的必然是同一条路线（正式那条还会叠上高度）。
##
## 为什么不用 HUD 那张小地图贴图：那张贴图是 `WorldGen.build_terrain`
## 连地形一起生成的，菜单里为了看个路线去生成整张地形太重
## （地形网格 + 高度场 + 碰撞体）。这里只要赛道的 420 个点。
##
## 「确定」按钮的摆放理由跟车模预览一样：放在预览面板里，选完视线不用挪窝。

## 展台底板跟菜单其它面板一个风格
const BACKDROP := Color(0.05, 0.06, 0.08, 0.72)
## 路线颜色：底下垫一条深色的「路肩」，上面再画路面
const ROAD_EDGE := Color(0.16, 0.12, 0.08, 0.9)
const ROAD := Color(0.84, 0.70, 0.46)
const START_MARK := Color(1.0, 0.42, 0.30)
## 路线线的粗细
const EDGE_WIDTH := 11.0
const ROAD_WIDTH := 6.0
## 「确定」按钮的宽度
const CONFIRM_WIDTH := 300.0

## 点了「确定」——菜单接上这个信号去开赛
signal confirm_pressed

## 「确定」按钮（门禁要点它）
var confirm_button: Button = null

var _points := PackedVector3Array()
var _length := 0.0
var _shown_spec: Dictionary = {}   ## 当前显示的是哪张图（门禁要读）
var _label: Label = null
var _canvas: Control = null


func _ready() -> void:
	custom_minimum_size = Vector2(420, 300)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	var back := ColorRect.new()
	back.color = BACKDROP
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(back)

	# 上图下按钮：路线 + 「确定」
	var stack := VBoxContainer.new()
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 底部留 8 px：按钮的样式本身带一点外扩，贴死底边会溢出展台底板
	stack.offset_bottom = -8.0
	stack.add_theme_constant_override("separation", 10)
	stack.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(stack)

	# 路线画在这层上（自己 draw），不占布局
	var canvas := Control.new()
	canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# 画线的目标必须是 canvas 自己：draw 信号回调里的 this 是 MapPreview，
	# 直接调 draw_polyline 会画到 MapPreview 上（而且报 "Drawing is only allowed..."）。
	# 所以把 canvas 绑进回调，在回调里显式调 canvas.draw_polyline。
	canvas.draw.connect(_draw_route.bind(canvas))
	stack.add_child(canvas)
	_canvas = canvas

	_label = Label.new()
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", 18)
	_label.add_theme_color_override("font_color", Color(0.78, 0.84, 0.9))
	stack.add_child(_label)

	var confirm := MenuTheme.make_option_button(I18n.t("menu.confirm"), CONFIRM_WIDTH, 24, 46)
	confirm.pressed.connect(func() -> void: confirm_pressed.emit())
	stack.add_child(confirm)
	confirm_button = confirm


## 显示某张图的路线。spec 要有 seed / track_radius。
func show_route(spec: Dictionary) -> void:
	_shown_spec = spec
	var seed_v := int(spec.get("seed", 20260901))
	var radius := float(spec.get("track_radius", 95.0))
	var outline := TrackPath.generate_outline(seed_v, 420, radius)
	_points = outline["points"]
	_length = outline["length"]
	if _label != null:
		_label.text = I18n.t("map.preview_len") % int(round(_length))
	if _canvas != null:
		_canvas.queue_redraw()


## 画路线：把 420 个采样点投影到面板里。
##
## 缩放按**路线自己的包围盒**算，不是按世界边长 ——
## 预览要看的是路线形状，两张图各填满面板才看得出弯道的差别。
## 代价是两张图在预览里看着一样大（实际赛道长度差 21%，下面有文字标着）。
func _draw_route(canvas: Control) -> void:
	if _points.size() < 3:
		return
	var rect := Rect2(Vector2.ZERO, canvas.size)
	var mn := Vector2(INF, INF)
	var mx := Vector2(-INF, -INF)
	for p in _points:
		mn = mn.min(Vector2(p.x, p.z))
		mx = mx.max(Vector2(p.x, p.z))
	var span := mx - mn
	if span.x <= 0.001 or span.y <= 0.001:
		return
	var margin := 34.0
	var scale := minf((rect.size.x - margin * 2.0) / span.x, (rect.size.y - margin * 2.0) / span.y)
	# 居中
	var off := canvas.size * 0.5 - (mn + mx) * 0.5 * scale

	var poly := PackedVector2Array()
	poly.resize(_points.size())
	for i in _points.size():
		poly[i] = Vector2(_points[i].x, _points[i].z) * scale + off
	# 闭合（环形赛道）
	poly.append(poly[0])

	canvas.draw_polyline(poly, ROAD_EDGE, EDGE_WIDTH, true)
	canvas.draw_polyline(poly, ROAD, ROAD_WIDTH, true)
	# 起点标记
	canvas.draw_circle(poly[0], 6.0, START_MARK)
