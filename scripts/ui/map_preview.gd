extends Control
class_name MapPreview
## 选地图页的路线预览：把赛道的平面走向画成一条线。
##
## 画的是**平面走向**（x,z），不带高度 —— 俯视看路线，高度没有意义。
## 走向用 `TrackPath.outline_for()` 生成，跟正式建赛道的走同一套代码
## （同一个平面走向缓存），所以预览画的和实际跑的必然是同一条路线
## （正式那条还会叠上高度）。分叉画得比主线细、颜色偏蓝。
##
## 为什么不用 HUD 那张小地图贴图：那张贴图是 `WorldGen.build_terrain`
## 连地形一起生成的，菜单里为了看个路线去生成整张地形太重
## （地形网格 + 高度场 + 碰撞体）。这里只要赛道的采样点。
##
## 「确定」按钮的摆放理由跟车模预览一样：放在预览面板里，选完视线不用挪窝。
## 「返回」跟它并排（见 CarPreview 里的说明）：左边的地图列表没有放「返回」的位置，
## 两个按钮也都不进菜单的 _buttons 表，免得把「第几个按钮 = 第几张图」弄错位。
##
## 面板结构跟车模预览一致：顶部「返回 / 确定」→ 中间路线 → 底部路线长度。
## 两个面板保持同样的宽度（480），选车页和选地图页来回切的时候右边不会跳。

## 路线颜色：底下垫一条深色的「路肩」，上面再画路面
const ROAD_EDGE := Color(0.16, 0.12, 0.08, 0.9)
const ROAD := Color(0.84, 0.70, 0.46)
## 分叉（近道）：比主线细、偏蓝，一眼能看出哪段是岔路
const BRANCH_EDGE := Color(0.08, 0.12, 0.18, 0.9)
const BRANCH := Color(0.45, 0.75, 1.0)
const START_MARK := Color(1.0, 0.42, 0.30)
const FINISH_MARK := Color(0.35, 0.92, 0.48)
## 路线线的粗细
const EDGE_WIDTH := 11.0
const ROAD_WIDTH := 6.0
## 面板宽度：跟车模预览一致（480），两个页面来回切右边不跳
const PANEL_WIDTH := 480.0
## 面板高度：跟车模预览一致
const PANEL_HEIGHT := 470.0
## 顶部操作行的宽度：150 + 10（间距）+ 320 = 面板宽度 480
const BACK_WIDTH := 150.0
const CONFIRM_WIDTH := 320.0

## 点了「确定」——菜单接上这个信号去开赛
signal confirm_pressed
## 点了「返回」——菜单接上这个信号退回上一层
signal back_pressed

## 「确定」按钮（门禁要点它）
var confirm_button: Button = null
## 「返回」按钮
var back_button: Button = null

var _points := PackedVector3Array()
## 每条分叉的采样点（PackedVector3Array）
var _branches: Array = []
var _closed := true
var _length := 0.0
var _shown_map: MapDef = null   ## 当前显示的是哪张图（门禁要读）
var _label: Label = null
var _canvas: Control = null
## 底部插槽：菜单把「时间」那一排按钮塞进来（GameMenu._build_time_row）
var _footer: VBoxContainer = null
var _pending_footer: Control = null
## 展台底板：按当前时间染色，让玩家一眼看出选的是哪个时刻
var _backdrop: Panel = null
## 当前时间档位（Daylight 的下标）。菜单可能在面板进树之前就设一次，先存着。
var _time_index := 1


func _ready() -> void:
	custom_minimum_size = Vector2(PANEL_WIDTH, PANEL_HEIGHT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	var back := Panel.new()
	back.add_theme_stylebox_override(&"panel", GoStyle.box(GoTheme.BOX_CARD))
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(back)
	_backdrop = back
	# 菜单可能在面板进树之前就设过一次时间（那时还没有底板），这里补上
	_tint_backdrop()

	# 三段式：顶部「返回 / 确定」→ 中间路线 → 底部路线长度
	var stack := VBoxContainer.new()
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 底部留 8 px：按钮的样式本身带一点外扩，贴死底边会溢出展台底板
	stack.offset_bottom = -8.0
	stack.add_theme_constant_override("separation", 10)
	stack.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(stack)

	# 顶部操作行：「返回」+「确定」并排
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 10)
	stack.add_child(actions)

	var back_btn := MenuTheme.make_option_button(I18n.t("menu.back"), BACK_WIDTH, 24, 46)
	back_btn.set_meta("i18n_key", "menu.back")
	back_btn.pressed.connect(func() -> void: back_pressed.emit())
	actions.add_child(back_btn)
	back_button = back_btn

	var confirm := MenuTheme.make_option_button(I18n.t("menu.confirm"), CONFIRM_WIDTH, 24, 46, 12)
	GoStyle.style_button(confirm, GoStyle.Tone.PRIMARY)
	confirm.set_meta("i18n_key", "menu.confirm")
	confirm.pressed.connect(func() -> void: confirm_pressed.emit())
	actions.add_child(confirm)
	confirm_button = confirm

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

	# 底部插槽：菜单把「时间」那一排按钮塞进来
	_footer = VBoxContainer.new()
	_footer.add_theme_constant_override("separation", 4)
	_footer.alignment = BoxContainer.ALIGNMENT_CENTER
	stack.add_child(_footer)
	# 面板还没进树的时候菜单就把内容塞过来了（set_footer 先存着）
	if _pending_footer != null:
		_footer.add_child(_pending_footer)
		_pending_footer = null


## 菜单把额外内容塞进面板底部那一行。
func set_footer(control: Control) -> void:
	if control == null:
		return
	if _footer == null:
		# 面板还没进树（_ready 没跑），先存着，等 _ready 建好插槽再挂
		_pending_footer = control
		return
	_footer.add_child(control)


## 按当前时间给展台底板染色。
##
## 按当前时刻给底板染个色。
##
## 底板是 gohud 的卡片样式（Panel + StyleBoxFlat），染色只能改样式盒的底色 ——
## Panel 自己没有 color 属性（那是 ColorRect 的）。
func _tint_backdrop() -> void:
	if _backdrop == null:
		return
	var face := GoStyle.box(GoTheme.BOX_CARD)
	if face is StyleBoxFlat:
		var flat := face as StyleBoxFlat
		flat.bg_color = flat.bg_color.lerp(Daylight.preview_color(_time_index), 0.22)
		_backdrop.add_theme_stylebox_override(&"panel", flat)


## 面板里画的是赛道的平面走向，跟光照没关系 —— 染个底色是玩家唯一能立刻看出
## 「我选的是傍晚还是正午」的提示。染色很轻（只混 22%），
## 不然底板一变色，路线本身的配色就看不清了。
func set_time_of_day(idx: int) -> void:
	_time_index = clampi(idx, 0, Daylight.count() - 1)
	if _backdrop == null:
		# 面板还没进树（_ready 没跑）：底板建好之后会补一次
		return
	_tint_backdrop()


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
	# 插槽里的按钮（时间那一排）也要禁 ——
	# 载入过程中改时间，选中的时刻跟正在建的世界对不上。
	# 插槽里还套了一层 VBox（标题 + 按钮行），所以得递归找，
	# 只禁第一层的话按钮根本没被禁住。
	if _footer != null:
		_set_buttons_disabled(_footer, on)


## 递归把一棵子树里的按钮都禁掉 / 解禁
func _set_buttons_disabled(node: Node, on: bool) -> void:
	for c in node.get_children():
		if c is Button:
			(c as Button).disabled = on
		_set_buttons_disabled(c, on)


## 显示某张图的路线。map 是地图文件里的一张图（见 MapDef）。
## 路线形状只跟 seed 和几何参数有关，所以预览和正式生成走同一份结果，
## 不会出现「预览画的和实际跑的不是一个赛道」。
func show_route(map: MapDef) -> void:
	_shown_map = map
	var outline := TrackPath.outline_for(map.spec())
	_points = outline["points"]
	_branches = outline["branches"]
	_closed = bool(outline["closed"])
	_length = float(outline["length"])
	if _label != null:
		_label.text = I18n.t("map.preview_len") % int(round(_length))
	if _canvas != null:
		_canvas.queue_redraw()


## 画路线：把采样点投影到面板里。
##
## 缩放按**路线自己的包围盒**算，不是按世界边长 ——
## 预览要看的是路线形状，各张图填满面板才看得出弯道的差别。
## 代价是两张图在预览里看着一样大（实际长度差很多，下面有文字标着）。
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
	var scale_k := minf((rect.size.x - margin * 2.0) / span.x, (rect.size.y - margin * 2.0) / span.y)
	# 居中
	var off := canvas.size * 0.5 - (mn + mx) * 0.5 * scale_k

	# 分叉先画（压在主线下面）：比主线细、偏蓝
	for b: PackedVector3Array in _branches:
		var bp := PackedVector2Array()
		bp.resize(b.size())
		for i in b.size():
			bp[i] = Vector2(b[i].x, b[i].z) * scale_k + off
		canvas.draw_polyline(bp, BRANCH_EDGE, EDGE_WIDTH * 0.6, true)
		canvas.draw_polyline(bp, BRANCH, ROAD_WIDTH * 0.6, true)

	var poly := PackedVector2Array()
	poly.resize(_points.size())
	for i in _points.size():
		poly[i] = Vector2(_points[i].x, _points[i].z) * scale_k + off
	# 只有闭合环才把首尾接起来；单圈是一条开放折线
	if _closed:
		poly.append(poly[0])

	canvas.draw_polyline(poly, ROAD_EDGE, EDGE_WIDTH, true)
	canvas.draw_polyline(poly, ROAD, ROAD_WIDTH, true)
	# 起点标记；单圈（点到点）再标一个终点
	canvas.draw_circle(poly[0], 6.0, START_MARK)
	if not _closed:
		canvas.draw_circle(poly[poly.size() - 1], 6.0, FINISH_MARK)
