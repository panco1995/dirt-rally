extends Control
class_name RaceHUD
## 全部用 _draw 绘制：速度表 / 小地图 / 圈速面板 / 名次 / 提示。

const ACCENT := Color(1.0, 0.78, 0.22)
const TEXT_COL := Color(0.96, 0.96, 0.93)
const PANEL_BG := Color(0.04, 0.05, 0.07, 0.48)
const MAX_KMH := 160.0
## 圈数面板里「标签」那一列的宽度（值从这列右边开始画）
const STAT_LABEL_W := 62.0

var race: RaceManager
var player: RallyCar
var minimap: Texture2D
var world_size := 320.0
var ai_cars: Array = []
var next_gate_pos := Vector3.ZERO
var show_next_gate := false

var _font: SystemFont
var _font_bold: SystemFont
var _messages: Array = []      ## [{text, time, color}]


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
	queue_redraw()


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


func _to_map(p: Vector3, origin: Vector2, size_px: float, half: float) -> Vector2:
	return origin + Vector2(
		(p.x + half) / world_size * size_px,
		(p.z + half) / world_size * size_px)


func _draw_minimap(vp: Vector2) -> void:
	if minimap == null:
		return
	var s := 208.0
	var rect := Rect2(Vector2(18, vp.y - s - 18.0), Vector2(s, s))
	draw_rect(rect, PANEL_BG, true)
	draw_texture_rect(minimap, Rect2(rect.position + Vector2(3, 3), Vector2(s - 6, s - 6)), false)
	draw_rect(rect, Color(1, 1, 1, 0.18), false, 1.0)

	var half := world_size * 0.5
	var origin := rect.position
	var size_px := s

	if show_next_gate:
		var gp := _to_map(next_gate_pos, origin, size_px, half)
		draw_arc(gp, 9.0, 0.0, TAU, 20, ACCENT, 2.5, true)

	for c in ai_cars:
		if c == null or not is_instance_valid(c):
			continue
		var ap := _to_map(c.global_position, origin, size_px, half)
		draw_circle(ap, 4.0, Color(0.35, 0.68, 1.0, 0.9))

	if player != null:
		var pp := _to_map(player.global_position, origin, size_px, half)
		draw_circle(pp, 5.5, Color(1.0, 0.32, 0.22))
		draw_arc(pp, 8.0, 0.0, TAU, 20, Color(1, 1, 1, 0.7), 1.5, true)

	draw_string(_font, rect.position + Vector2(s - 26.0, 18.0), "N", HORIZONTAL_ALIGNMENT_CENTER, 24, 14, Color(1, 1, 1, 0.7))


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
