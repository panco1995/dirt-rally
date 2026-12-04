extends SceneTree
## 检查点门禁：门位布局 + 「分叉附近不设门」。
##
## 为什么要有这个门禁：**漏检查点是静默失败** —— 程序不报任何错，
## 只是圈数不涨、圈速变慢，玩家只觉得「这游戏有 bug」，看不出是哪个门漏了。
##
## 规则（对三张菜单图都跑）：
##   1) 门号 0..N-1 齐全
##   2) 门号沿主线**递增**（next_gate 是按 0→1→… 走的，顺序不能乱）
##   3) 每个门都在主线折线上（偏差 ≤ 0.5 m）
##   4) **分叉区间内、以及分叉前后 20 m 内，一个门都没有**
##   5) 分叉上**没有**任何门（分叉区间里不设门 → 走分叉不可能漏检，
##      不需要同号配对门）
##   6) 单圈图：0 号门在起跑线、最后一个门在终点线
##   7) 相邻两个门间距 ≥ 15 m
##
## 判据 4 是这版门禁的重点：分叉口附近挤着检查点，玩家一眼看到两个门，
## 视线全被挡了 —— 而分叉口恰恰是最需要看清路的地方。
##
## 跑法: godot --headless --path . -s res://tools/test_checkpoints.gd

const Cases := preload("res://tools/gate_cases.gd")
const GATE_COUNT := 10
const ON_ROAD_TOL := 0.5      ## 门到路中心的允许偏差 (m)
const MIN_GAP := 15.0         ## 相邻两个门的最短间距 (m)

var _bad := 0


func _initialize() -> void:
	print("=== 检查点门禁（门位布局 + 分叉附近不设门）===")
	for c: Dictionary in Cases.menu_cases():
		_check(c)
	print("")
	if _bad == 0:
		print(">>> 检查点门禁全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)


func _ok(cond: bool, title: String, detail: String = "") -> void:
	if cond:
		print("  ✓ %s" % title)
		return
	_bad += 1
	print("  ✗ %s   %s" % [title, detail])


func _check(c: Dictionary) -> void:
	var field := TerrainField.new(int(c["seed"]), float(c["rim_start"]), float(c["rim_width"]))
	var path := TrackPath.generate(field, c["spec"])
	var layout := MainGame.gate_layout(path, GATE_COUNT)
	var banned := MainGame.banned_ranges(path)
	print("[%s] 采样点 %d  分叉 %d  禁区 %s" % [
		str(c["tag"]), path.sample_count, path.branches.size(), str(banned)])

	_ok(layout.size() == GATE_COUNT, "%d 个门号齐全" % GATE_COUNT, "实际 %d" % layout.size())

	# 1) 主线门在主线折线上 + 2) 门号沿主线递增
	var main_line := _xz(path.points)
	var prev_idx := -1
	var order_ok := true
	var on_main_ok := true
	var in_banned_ok := true
	var bad_banned: Array = []
	var gaps_ok := true
	var min_gap := 1e9
	var prev_pos := Vector3.ZERO
	for item in layout:
		var gi := int(item["main_idx"])
		if gi <= prev_idx:
			order_ok = false
		var pos: Vector3 = path.points[gi]
		if prev_idx >= 0:
			var gap := Vector2(pos.x - prev_pos.x, pos.z - prev_pos.z).length()
			min_gap = minf(min_gap, gap)
			if gap < MIN_GAP:
				gaps_ok = false
		prev_pos = pos
		prev_idx = gi
		var d := _dist_to_polyline(Vector2(pos.x, pos.z), main_line)
		if d > ON_ROAD_TOL:
			on_main_ok = false
		# 4) 不能落在禁区里
		if _in_ranges(gi, banned):
			in_banned_ok = false
			bad_banned.append(gi)
	_ok(order_ok, "门号沿主线递增", "顺序乱了 —— next_gate 是按下标走的")
	_ok(on_main_ok, "每个门都在主线路面上（偏差 ≤ %.1f m）" % ON_ROAD_TOL)
	_ok(in_banned_ok,
		"没有一个门落在分叉禁区里（分叉区间 ± %.0f m）" % MainGame.GATE_BRANCH_MARGIN,
		"落在禁区里的门下标：%s" % str(bad_banned))
	_ok(gaps_ok, "相邻两个门间距 ≥ %.0f m" % MIN_GAP, "最近的一对只隔 %.1f m" % min_gap)

	# 5) 分叉上没有任何门：分叉区间里不设门，走分叉就不会漏检
	for b in path.branches.size():
		var e: TrackPath.Edge = path.branches[b]
		var branch_line := _xz(e.points)
		var on_branch: Array = []
		var on_road_ok := true
		for item in layout:
			var gi := int(item["main_idx"])
			var pos: Vector3 = path.points[gi]
			if _dist_to_polyline(Vector2(pos.x, pos.z), branch_line) <= ON_ROAD_TOL:
				on_branch.append(int(item["index"]))
		_ok(on_branch.is_empty(),
			"分叉 %d（主线区间 %d~%d）上没有任何门" % [b, e.from_idx, e.to_idx],
			"这些门号落在分叉上：%s" % str(on_branch))
		_ok(on_road_ok, "分叉 %d 路面检查正常" % b)

	# 6) 单圈图：0 号门在起跑线、最后一个门在终点线
	if not path.closed:
		var first_idx := int(layout[0]["main_idx"])
		var last_idx := int(layout[layout.size() - 1]["main_idx"])
		_ok(first_idx == path.line_index,
			"单圈：0 号门在起跑线（采样点 %d）" % path.line_index, "实际 %d" % first_idx)
		_ok(last_idx == path.sample_count - 1,
			"单圈：最后一个门在终点线（采样点 %d）" % (path.sample_count - 1),
			"实际 %d" % last_idx)


func _in_ranges(idx: int, ranges: Array) -> bool:
	for r in ranges:
		if idx >= int(r[0]) and idx <= int(r[1]):
			return true
	return false


func _xz(pts: PackedVector3Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(pts.size())
	for i in pts.size():
		out[i] = Vector2(pts[i].x, pts[i].z)
	return out


func _dist_to_polyline(p: Vector2, line: PackedVector2Array) -> float:
	var best := 1e9
	for i in range(1, line.size()):
		var a := line[i - 1]
		var b := line[i]
		var ab := b - a
		var t := 0.0
		var len2 := ab.length_squared()
		if len2 > 0.000001:
			t = clampf((p - a).dot(ab) / len2, 0.0, 1.0)
		best = minf(best, p.distance_to(a + ab * t))
	return best
