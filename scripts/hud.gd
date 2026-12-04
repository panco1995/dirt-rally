extends Control
class_name RaceHUD
## 全部用 _draw 绘制：速度表 / 小地图 / 圈速面板 / 名次 / 提示。

const ACCENT := Color(1.0, 0.78, 0.22)
const TEXT_COL := Color(0.96, 0.96, 0.93)
const PANEL_BG := Color(0.04, 0.05, 0.07, 0.48)
const MAX_KMH := 160.0
## 圈数面板里「标签」那一列的宽度（值从这列右边开始画）
const STAT_LABEL_W := 62.0

## ── 小地图（跟随窗口，车头朝上）────────────────────────────
## 圆形面板的直径 (px)
const MAP_PANEL := 208.0
const MAP_RADIUS := MAP_PANEL * 0.5
## 显示范围 (m)：圆的直径对应多少米
const MAP_RANGE := 150.0
## 视点中心前移多少米 (m)：车标因此落在圆心偏下，前方看得更远
const MAP_LOOK_AHEAD := 25.0
## 配色：近黑底 + 浅灰路面 + 蓝色车头箭头 + 白色 AI 点
## 底和地形底纹都是**半透明**的：小地图是叠在 3D 画面上的 HUD，
## 全不透明会像贴了一块黑板，压住左下角的视野。
const MAP_BG := Color(0.05, 0.055, 0.065, 0.58)
## 地形底纹的不透明度（跟底板叠加后整体约 87% 不透明）
const MAP_TERRAIN_ALPHA := 0.68
const MAP_RING := Color(0.55, 0.56, 0.60)
const MAP_ROAD_EDGE := Color(0.20, 0.21, 0.24)
const MAP_ROAD := Color(0.82, 0.84, 0.87)
const MAP_AI := Color(1.0, 1.0, 1.0)
const MAP_PLAYER := Color(0.25, 0.72, 1.0)
const MAP_GATE := Color(1.0, 0.80, 0.25)

var race: RaceManager
var player: RallyCar
var minimap: Texture2D
var world_size := 320.0
var ai_cars: Array = []
var next_gate_pos := Vector3.ZERO
var show_next_gate := false
## 赛道几何（小地图画路要用）
var path: TrackPath = null

var _font: SystemFont
var _font_bold: SystemFont
var _messages: Array = []      ## [{text, time, color}]
## 每条边的世界 XZ 点（0 = 主线，其余 = 分叉），由 set_track() 填
var _map_edges: Array = []
## 小地图当前的视点状态（_process 更新，_draw 用）
var _mc := Vector2.ZERO         ## 视点中心（世界 xz）
var _myaw := 0.0                ## 地图旋转角 = 车头 yaw
var _mk := 1.0                  ## 像素 / 米
var _mpx := Vector2.ZERO        ## 面板中心（屏幕像素）


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# 字体和菜单共用一份（MenuTheme 里列了中 / 日 / 英的系统字体）
	_font = MenuTheme.make_font(500)
	_font_bold = MenuTheme.make_font(800)


func push_message(text: String, duration: float = 2.0, color: Color = ACCENT) -> void:
	_messages.append({"text": text, "time": duration, "color": color})
	if _messages.size() > 4:
		_messages.pop_front()


## 清掉所有临时提示。
##
## 暂停菜单要用：提示文字画在屏幕正中偏下，而暂停菜单也居中 ——
## 不清掉的话「W 油门 · S 刹车 …」会从半透明的按钮后面透出来，两层字叠在一起。
func clear_messages() -> void:
	_messages.clear()


func _process(delta: float) -> void:
	for i in range(_messages.size() - 1, -1, -1):
		_messages[i]["time"] = float(_messages[i]["time"]) - delta
		if float(_messages[i]["time"]) <= 0.0:
			_messages.remove_at(i)
	update_map_view()
	queue_redraw()


## 装上赛道几何：小地图要把路画出来。
## 投影在每一帧都会重算，所以这里把世界坐标的 xz 提前取出来存好。
func set_track(p: TrackPath) -> void:
	path = p
	_map_edges.clear()
	if p == null:
		return
	for e in p.edge_count():
		var pts := p.edge_points(e)
		var xz := PackedVector2Array()
		xz.resize(pts.size())
		for i in pts.size():
			xz[i] = Vector2(pts[i].x, pts[i].z)
		_map_edges.append(xz)


func _draw() -> void:
	if race == null:
		return
	var vp := get_viewport_rect().size
	_draw_lap_panel(vp)
	_draw_rank_panel(vp)
	_draw_speedometer(vp)
	_draw_minimap(vp)
	_draw_center(vp)
	_draw_messages(vp)


func _panel(rect: Rect2) -> void:
	draw_rect(rect, PANEL_BG, true)
	draw_rect(rect, Color(1, 1, 1, 0.10), false, 1.0)


func _draw_lap_panel(vp: Vector2) -> void:
	var r := Rect2(Vector2(16, 14), Vector2(268, 118))
	_panel(r)
	var x := r.position.x + 16.0
	var y := r.position.y + 30.0
	# 单圈（点到点）没有「第几圈」：标题换成「冲刺赛」，用时照常显示
	var title := I18n.t("hud.lap") % [mini(race.completed_laps + 1, race.total_laps), race.total_laps]
	if race.sprint:
		title = I18n.t("hud.sprint")
	draw_string(_font_bold, Vector2(x, y), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, ACCENT)
	y += 30.0
	_draw_stat(x, y, I18n.t("hud.lap_time"), RaceManager.format_time(race.lap_time if race.state == RaceManager.State.RACING else 0.0), 18, TEXT_COL)
	y += 26.0
	_draw_stat(x, y, I18n.t("hud.best"), RaceManager.format_time(race.best_lap), 18, TEXT_COL)
	y += 26.0
	_draw_stat(x, y, I18n.t("hud.total"), RaceManager.format_time(race.race_time), 18, Color(0.78, 0.84, 0.9))


## 一行「标签 + 值」：标签右对齐在固定宽度的列里，值从列右边接着画。
##
## 各语言的标签长度差很多（中文两三个字、英文好几个字母、日文更短），
## 直接拼成一行的话三行的值会参差不齐 —— 分成两列才对得齐。
func _draw_stat(x: float, y: float, label: String, value: String, size: int, color: Color) -> void:
	draw_string(_font, Vector2(x, y), label, HORIZONTAL_ALIGNMENT_RIGHT, STAT_LABEL_W, size, Color(0.78, 0.84, 0.9))
	draw_string(_font, Vector2(x + STAT_LABEL_W + 12.0, y), value, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


func _draw_rank_panel(vp: Vector2) -> void:
	var w := 132.0
	var r := Rect2(Vector2(vp.x - w - 16.0, 14.0), Vector2(w, 74.0))
	_panel(r)
	draw_string(_font, Vector2(r.position.x + 16.0, r.position.y + 26.0), I18n.t("hud.rank"), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color(0.78, 0.84, 0.9))
	draw_string(_font_bold, Vector2(r.position.x + 16.0, r.position.y + 58.0), "P%d / %d" % [race.player_rank, race.racer_total], HORIZONTAL_ALIGNMENT_LEFT, -1, 26, ACCENT)


func _draw_speedometer(vp: Vector2) -> void:
	var center := Vector2(vp.x - 132.0, vp.y - 132.0)
	var radius := 96.0
	var start_a := deg_to_rad(140.0)
	var sweep := deg_to_rad(260.0)

	draw_circle(center, radius + 16.0, Color(0.04, 0.05, 0.07, 0.5))
	draw_arc(center, radius, start_a, start_a + sweep, 64, Color(1, 1, 1, 0.14), 10.0, true)

	var kmh := 0.0
	if player != null:
		kmh = player.speed * 3.6
	var ratio := clampf(kmh / MAX_KMH, 0.0, 1.0)
	draw_arc(center, radius, start_a, start_a + sweep * ratio, 64, ACCENT, 10.0, true)

	# 刻度
	for i in 9:
		var t := float(i) / 8.0
		var a := start_a + sweep * t
		var dir := Vector2(cos(a), sin(a))
		var inner := center + dir * (radius - 18.0)
		var outer := center + dir * (radius - 8.0)
		draw_line(inner, outer, Color(1, 1, 1, 0.5), 2.0)
		draw_string(_font, center + dir * (radius + 12.0) - Vector2(16, -4), str(int(MAX_KMH * t / 10.0) * 10), HORIZONTAL_ALIGNMENT_CENTER, 32, 13, Color(1, 1, 1, 0.55))

	# 指针
	var na := start_a + sweep * ratio
	var ndir := Vector2(cos(na), sin(na))
	draw_line(center - ndir * 12.0, center + ndir * (radius - 22.0), Color(1.0, 0.35, 0.25), 4.0)
	draw_circle(center, 9.0, Color(0.9, 0.9, 0.9))

	# 数字
	#
	# 放在表盘的下半部分，不放正中间：正中间是指针的轴，
	# 数字压在上面会把指针挡掉一半，指针一动还穿字。
	# 表盘下半圈没有刻度（刻度只分布在 140°~40° 的两侧），正好放得下。
	draw_string(_font_bold, center + Vector2(-70, 64), "%d" % int(round(kmh)), HORIZONTAL_ALIGNMENT_CENTER, 140, 40, TEXT_COL)
	draw_string(_font, center + Vector2(-70, 90), "km/h", HORIZONTAL_ALIGNMENT_CENTER, 140, 20, Color(0.8, 0.85, 0.9))


## 世界 (x,z) → 小地图的**相对像素**（车头朝上）。
##
## 「车头朝上」= 地图跟着车头转：把世界坐标绕视点中心转 yaw，
## 让车头方向落到屏幕正上方。
##   车头方向 f = (-sin yaw, -cos yaw)（世界 xz 里，yaw=0 时车头朝 -Z）
##   绕 Y 转 yaw 之后 f → (0, -1)，正好是屏幕上方 ✓
##
## 返回值是相对**面板中心**的偏移（px），y 向下为正（跟 Godot 屏幕坐标一致）。
## 静态函数：门禁直接调它验方向对不对（tools/test_minimap.gd）。
static func map_project(p: Vector2, center: Vector2, yaw: float, k: float) -> Vector2:
	var d := p - center
	var c := cos(yaw)
	var s := sin(yaw)
	return Vector2((d.x * c - d.y * s) * k, (d.x * s + d.y * c) * k)


## 车头朝向（弧度）。车头是车模的 -Z，所以 yaw = atan2(z 轴的 x, z 轴的 z)。
func _player_yaw() -> float:
	if player == null:
		return 0.0
	var b := player.global_transform.basis
	return atan2(b.z.x, b.z.z)


## 更新小地图视点：中心 = 车往前挪 MAP_LOOK_AHEAD，旋转 = 车的 yaw，比例 = 圆的直径 / 范围。
## 公开方法（门禁要调）：投影方向错了不会报错，只会「看着别扭」。
func update_map_view() -> void:
	_myaw = _player_yaw()
	var car_xz := Vector2.ZERO
	if player != null:
		car_xz = Vector2(player.global_position.x, player.global_position.z)
	var fwd := Vector2(-sin(_myaw), -cos(_myaw))
	_mc = car_xz + fwd * MAP_LOOK_AHEAD
	_mk = MAP_PANEL / MAP_RANGE


## 小地图视点（门禁要读）
func view_center() -> Vector2:
	return _mc


func view_yaw() -> float:
	return _myaw


func view_scale() -> float:
	return _mk


func _draw_minimap(vp: Vector2) -> void:
	if minimap == null:
		return
	# 圆形面板：圆心在左下角，半径 MAP_RADIUS
	_mpx = Vector2(18.0 + MAP_RADIUS, vp.y - 18.0 - MAP_RADIUS)
	# 底：近黑（参考图就是这个调子 —— 浅灰的路 + 近黑底，路才跳得出来）
	draw_circle(_mpx, MAP_RADIUS, MAP_BG)

	# 地形底图：只画在圆里（用多边形近似圆，UV 对上贴图）
	_draw_map_terrain()

	_draw_map_roads()

	# 下一个检查点门
	if show_next_gate:
		var gp := _mpx + map_project(Vector2(next_gate_pos.x, next_gate_pos.z), _mc, _myaw, _mk)
		if gp.distance_to(_mpx) <= MAP_RADIUS - 4.0:
			draw_arc(gp, 8.0, 0.0, TAU, 20, MAP_GATE, 2.5, true)

	# AI 车：白点
	for c in ai_cars:
		if c == null or not is_instance_valid(c):
			continue
		var ap := _mpx + map_project(Vector2(c.global_position.x, c.global_position.z), _mc, _myaw, _mk)
		if ap.distance_to(_mpx) <= MAP_RADIUS - 2.0:
			draw_circle(ap, 4.0, Color(0.05, 0.05, 0.06, 0.8))
			draw_circle(ap, 3.0, MAP_AI)

	# 玩家车：蓝色箭头，指屏幕上方（地图是车头朝上的）
	if player != null:
		var pp := _mpx + map_project(Vector2(player.global_position.x, player.global_position.z), _mc, _myaw, _mk)
		_draw_player_arrow(pp)

	# 圆环描边
	draw_arc(_mpx, MAP_RADIUS - 1.5, 0.0, TAU, 64, MAP_RING, 3.0, true)
	_draw_north()


## 地形底图：一个多边形近似圆，贴图按 UV 铺进去。
##
## 为什么不用 draw_set_transform：它跟当前 transform **相乘**，不是赋值 ——
## 「先设变换、再设回单位变换」根本重置不掉，transform 会一帧帧累加，
## 结果地形底图被画到错位的地方（一个会跟着地图旋转的黑圆），
## 而且残留的 transform 还会污染同一帧后面的绘制。
## 所以这里一律自己算屏幕坐标，不碰 canvas transform。
##
## 为什么不用 draw_texture_rect：那是方的，会糊到 3D 画面上。
## 为什么不用圆形遮罩材质：多边形顶点带 UV，Godot 自己三角化，
## 圆外的部分直接不画 —— 最省事，也不会漏。
func _draw_map_terrain() -> void:
	var half := world_size * 0.5
	var r_m := MAP_RANGE * 0.5          ## 圆半径换算成米
	var pts := PackedVector2Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var seg := 48
	for i in seg:
		var a := TAU * float(i) / float(seg)
		var w := _mc + Vector2(cos(a), sin(a)) * r_m     ## 世界坐标
		pts.append(_mpx + map_project(w, _mc, _myaw, _mk))   ## 屏幕坐标
		uvs.append(Vector2((w.x + half) / world_size, (w.y + half) / world_size))
		cols.append(Color(1, 1, 1, MAP_TERRAIN_ALPHA))
	draw_polygon(pts, cols, uvs, minimap)


## 小地图的绘制顺序：**先所有边的深色路肩，再所有边的浅色路面**。
##
## 为什么不能一条边一层地画（分叉的路肩 + 路面，再主线的路肩 + 路面）：
## 两条路在岔口是**重叠**的，而路肩（11 px）比路面（8 px）宽一圈。
## 按边画的话，后画的那层路肩会**盖在前一条的浅色路面上**，
## 在分叉路口切出一条深色细线横穿道路 —— 玩家看着就像「前面被什么东西拦住了」。
## 拆成两遍之后：深色路肩全部先画，浅色路面全部后画，
## 谁的路面接头都会被对方的路面盖住，路口自然融成 Y 形，路上没有多余的线。
##
## 返回 [{edge, wide}, ...]：edge = 0 是主线，其余是分叉；wide = 路肩 / 路面。
## 静态函数：门禁直接查这个顺序（tools/test_minimap.gd），
## 免得以后有人「顺手改回一条边一层」而没人发现。
static func map_draw_order(edge_count: int) -> Array:
	var out: Array = []
	for e in range(edge_count - 1, 0, -1):
		out.append({"edge": e, "wide": true})
	out.append({"edge": 0, "wide": true})
	for e in range(edge_count - 1, 0, -1):
		out.append({"edge": e, "wide": false})
	out.append({"edge": 0, "wide": false})
	return out


## 把赛道画出来：主线 + 分叉，矢量折线 —— 缩放多少都是清晰的，
## 贴图再高分辨率也就是一堆像素块。绘制顺序见 map_draw_order()。
##
## 圆内的部分**连成折线一次画完**：逐段 draw_line 的话，每段抗锯齿的边缘
## 互相叠加，路面上会出现一层「条纹」。只有跨出圆边界的那几段才单独裁剪画。
func _draw_map_roads() -> void:
	if _map_edges.is_empty():
		return
	for item in map_draw_order(_map_edges.size()):
		_draw_road_edge(int(item["edge"]), bool(item["wide"]))


## 画一条边（0 = 主线，其余 = 分叉）。
## wide = true 画深色路肩（宽 11 px），false 画浅色路面（宽 8 px）。
func _draw_road_edge(e: int, wide: bool) -> void:
	var pts: PackedVector2Array = _map_edges[e]
	var margin := MAP_RADIUS - 7.0      ## 留出路宽，别让路面挂到圆外
	var col := MAP_ROAD_EDGE if wide else MAP_ROAD
	var w := 11.0 if wide else 8.0
	var run := PackedVector2Array()
	for i in range(1, pts.size()):
		var p0 := _mpx + map_project(pts[i - 1], _mc, _myaw, _mk)
		var p1 := _mpx + map_project(pts[i], _mc, _myaw, _mk)
		if p0.distance_to(_mpx) <= margin and p1.distance_to(_mpx) <= margin:
			if run.is_empty():
				run.append(p0)
			run.append(p1)
			continue
		_draw_road_run(run, col, w)
		run.clear()
		# 跨出圆边界的那一段：裁到圆里单独画
		var seg := clip_to_circle(p0, p1, _mpx, MAP_RADIUS - 2.0)
		if seg.size() == 2:
			draw_line(seg[0], seg[1], col, w, true)
	_draw_road_run(run, col, w)


## 画一段路：一根折线（颜色 / 宽度由调用方给 —— 路肩是深色 11 px，路面是浅色 8 px）
func _draw_road_run(run: PackedVector2Array, col: Color, w: float) -> void:
	if run.size() < 2:
		return
	draw_polyline(run, col, w, true)


## 线段裁到圆里：返回裁后的两个端点，整段在圆外返回空数组。
## 解直线与圆的交点，再跟线段的参数区间 [0,1] 求交。
static func clip_to_circle(a: Vector2, b: Vector2, c: Vector2, r: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var d := b - a
	var f := a - c
	var A := d.dot(d)
	if A < 0.000001:
		return out
	var B := 2.0 * f.dot(d)
	var C := f.dot(f) - r * r
	var disc := B * B - 4.0 * A * C
	if disc <= 0.0:
		return out
	var sq := sqrt(disc)
	var t1 := (-B - sq) / (2.0 * A)
	var t2 := (-B + sq) / (2.0 * A)
	if t2 < 0.0 or t1 > 1.0:
		return out
	t1 = maxf(t1, 0.0)
	t2 = minf(t2, 1.0)
	out.append(a + d * t1)
	out.append(a + d * t2)
	return out


## 玩家车的箭头：蓝色箭簇 + 白描边（指屏幕上方 = 车头方向）
func _draw_player_arrow(p: Vector2) -> void:
	var tri := PackedVector2Array([
		p + Vector2(0.0, -12.0),     ## 箭头尖
		p + Vector2(8.5, 6.0),
		p + Vector2(0.0, 2.0),       ## 中间的凹口
		p + Vector2(-8.5, 6.0),
	])
	draw_colored_polygon(tri, MAP_PLAYER)
	var outline := PackedVector2Array([tri[0], tri[1], tri[2], tri[3], tri[0]])
	draw_polyline(outline, Color(1, 1, 1, 0.92), 1.8, true)


## 北向徽章：地图跟着车头转，所以「北」在圆边上滑动，
## 转向时能看出地图转了多少度。
func _draw_north() -> void:
	var d := Vector2(sin(_myaw), -cos(_myaw))
	var p := _mpx + d * (MAP_RADIUS - 12.0)
	draw_circle(p, 11.0, Color(0.09, 0.09, 0.11))
	draw_arc(p, 11.0, 0.0, TAU, 20, MAP_RING, 1.5, true)
	draw_string(_font, p - Vector2(8, 6), "N", HORIZONTAL_ALIGNMENT_CENTER, 16, 13,
		Color(1, 1, 1, 0.92))


func _draw_center(vp: Vector2) -> void:
	if race.state == RaceManager.State.COUNTDOWN:
		var v := int(ceil(max(race.countdown_value, 0.0)))
		var scale_pop := 1.0 + 0.12 * fmod(race.countdown_value, 1.0)
		var txt := str(maxi(v, 1))
		draw_string(_font_bold, Vector2(vp.x * 0.5 - 120.0, vp.y * 0.42 + 60.0 * scale_pop), txt, HORIZONTAL_ALIGNMENT_CENTER, 240, int(110 * scale_pop), ACCENT)


func _draw_messages(vp: Vector2) -> void:
	var y := vp.y * 0.66
	for i in _messages.size():
		var m: Dictionary = _messages[i]
		var alpha := clampf(float(m["time"]) / 0.6, 0.0, 1.0)
		var col: Color = m["color"]
		col.a = alpha
		draw_string(_font_bold, Vector2(vp.x * 0.5 - 300.0, y), String(m["text"]), HORIZONTAL_ALIGNMENT_CENTER, 600, 26, col)
		y += 40.0
