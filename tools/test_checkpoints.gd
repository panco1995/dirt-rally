extends SceneTree
## 检查点门禁：门位布局 + 分叉配对门。
##
## 为什么要有这个门禁：**漏检查点是静默失败** —— 程序不报任何错，
## 只是圈数不涨、圈速变慢，玩家只觉得「这游戏有 bug」，看不出是哪个门漏了。
##
## 最容易出错的场景是**分叉**：门落在分叉区间里时，主线和分叉上**各要有一个同号门**，
## 走哪条路都算数。少配一个，走那条路的玩家就永远漏检 —— 而分叉是玩家爱走的路，
## 抄近道反而漏检查点，最容易被当成「游戏坏了」。
##
## 判据（对三张菜单图都跑）：
##   1) 门号 0..N-1 齐全，主线门在主线折线上（距离 ≈ 0）
##   2) 门号沿主线**递增**（R 里 next_gate 是按 0→1→… 走的，顺序不能乱）
##   3) 分叉区间内跨过的门号，在该分叉上有一个配对门，且配对门在分叉折线上
##   4) 分叉区间外的门**不**在分叉上配门（不多配，避免同号门到处都是）
##
## 跑法: godot --headless --path . -s res://tools/test_checkpoints.gd

const Cases := preload("res://tools/gate_cases.gd")
const GATE_COUNT := 10
const ON_ROAD_TOL := 0.5      ## 门到路中心的允许偏差 (m)

var _bad := 0


func _initialize() -> void:
	print("=== 检查点门禁（门位布局 + 分叉配对门）===")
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
	print("[%s] 采样点 %d  分叉 %d" % [str(c["tag"]), path.sample_count, path.branches.size()])

	_ok(layout.size() == GATE_COUNT, "%d 个门号齐全" % GATE_COUNT, "实际 %d" % layout.size())

	# 1) 主线门在主线折线上 + 2) 门号沿主线递增
	var main_line := _xz(path.points)
	var prev_idx := -1
	var order_ok := true
	var on_main_ok := true
	for item in layout:
		var gi := int(item["main_idx"])
		if gi <= prev_idx:
			order_ok = false
		prev_idx = gi
		var spots: Array = item["spots"]
		if spots.is_empty():
			on_main_ok = false
			continue
		var d := _dist_to_polyline(Vector2(spots[0]["pos"].x, spots[0]["pos"].z), main_line)
		if d > ON_ROAD_TOL:
			on_main_ok = false
	_ok(order_ok, "门号沿主线递增", "顺序乱了 —— R 里 next_gate 是按下标走的")
	_ok(on_main_ok, "每个门号的主线门都在路面上（偏差 ≤ %.1f m）" % ON_ROAD_TOL)

	# 3) + 4) 分叉配对门：逐条分叉核对「哪些门在它上面配了门」
	for b in path.branches.size():
		var e: TrackPath.Edge = path.branches[b]
		var branch_line := _xz(e.points)
		# 这条分叉上应该配门的门号（分叉区间严格跨过的门）
		var expect: Array = []
		for item in layout:
			var gi := int(item["main_idx"])
			if gi > e.from_idx and gi < e.to_idx:
				expect.append(int(item["index"]))
		# 实际在这条分叉上配了门的门号
		var got: Array = []
		var on_road_ok := true
		for item in layout:
			for spot in item["spots"]:
				if int(spot["branch"]) != b + 1:
					continue
				got.append(int(item["index"]))
				var d := _dist_to_polyline(Vector2(spot["pos"].x, spot["pos"].z), branch_line)
				if d > ON_ROAD_TOL:
					on_road_ok = false
		_ok(got == expect,
			"分叉 %d（主线区间 %d~%d）上配的门号 = 区间内跨过的门号"
			% [b, e.from_idx, e.to_idx],
			"期望 %s，实际 %s" % [str(expect), str(got)])
		_ok(on_road_ok, "分叉 %d 上的配对门都在分叉路面上（偏差 ≤ %.1f m）" % [b, ON_ROAD_TOL])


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
