extends SceneTree
## 道具布点诊断（只出数据，不判红）：每类道具实际生成多少、离赛道多远、彼此有没有打架。
##
## 为什么需要它：`test_prop_collision` 只验证「撞得到」，验证不了「摆得对不对」。
## 道具之间互相穿插、整类道具压到赛道上、或者某类一个都没生成，
## 碰撞门禁全都看不出来。这个脚本把这些量打出来。
##
## 跑法: godot --headless --path . -s res://tools/diag_props.gd

const MIN_SEP := 1.2   ## 两个道具中心比这个还近，就当成「打架」报出来

var _main: Node3D
var _ready_done := false
var _frame := 0


func _initialize() -> void:
	print("=== 道具布点诊断 ===")
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _press_start_key() -> void:
	var down := InputEventKey.new()
	down.keycode = KEY_SPACE
	down.physical_keycode = KEY_SPACE
	down.pressed = true
	Input.parse_input_event(down)
	var up := InputEventKey.new()
	up.keycode = KEY_SPACE
	up.physical_keycode = KEY_SPACE
	up.pressed = false
	Input.parse_input_event(up)


func _process(_delta: float) -> bool:
	if not _ready_done:
		if _main.get("player") == null:
			return false
		_press_start_key()
		if _main.get("_loading_layer") != null:
			return false
		_ready_done = true
		return false

	_frame += 1
	if _frame < 3:
		return false

	_report()
	quit(0)
	return true


func _report() -> void:
	var spots: Dictionary = _main.get("prop_spots")
	var path: TrackPath = _main.get("path")
	var world: Dictionary = _main.get("world")
	var ws := float(_main.get("WORLD_SIZE")) if _main.get("WORLD_SIZE") != null else 320.0
	var heights: PackedFloat32Array = world["heights"]
	var res: int = world["res"]

	var names: Array = spots.keys()
	names.sort()
	print("  %-12s %6s  %-22s %-22s %s" % ["类型", "数量", "离赛道 min/mean", "离地高度 min/max", "过近的成对实例"])
	var total := 0
	var conflicts := 0
	for nm: String in names:
		var xforms: Array = spots[nm]
		total += xforms.size()
		var dmin := 1e9
		var dsum := 0.0
		var ymin := 1e9
		var ymax := -1e9
		for xf: Transform3D in xforms:
			var p := xf.origin
			# 必须用 nearest_full：nearest() 只查 3×3 哈希邻域，
			# 离赛道 >40 m 的实例查不到最近点，last_dist 会停在 1e9（README 问题 28）。
			path.nearest_full(p.x, p.z)
			dmin = minf(dmin, path.last_dist)
			dsum += path.last_dist
			# 实例原点相对地形的高度：负数代表埋进去了，正数代表悬空
			var g := WorldGen.sample_height(heights, res, ws, p.x, p.z)
			ymin = minf(ymin, p.y - g)
			ymax = maxf(ymax, p.y - g)
		# 同类实例之间的最小间距（用 xz 平面距离，O(n²)；每类最多几百个，够快）
		var near := 0
		for i in xforms.size():
			for j in range(i + 1, xforms.size()):
				var a: Vector3 = (xforms[i] as Transform3D).origin
				var b: Vector3 = (xforms[j] as Transform3D).origin
				if Vector2(a.x - b.x, a.z - b.z).length() < MIN_SEP:
					near += 1
		conflicts += near
		var mean := dsum / maxf(float(xforms.size()), 1.0)
		print("  %-12s %6d  %6.1f / %6.1f m       %+6.2f / %+6.2f m      %d" % [
			nm, xforms.size(), dmin, mean, ymin, ymax, near])

	print("")
	print("  合计 %d 个实例，%d 对中心间距 < %.1f m" % [total, conflicts, MIN_SEP])

	# 悬空/陷地判定：道具原点应该略低于地面（撒点时会 sink 一点），
	# 明显为正说明浮在空中，明显低于 -2 m 说明埋太深了或落在地形陡坡下方。
	var bad_y := 0
	for nm: String in names:
		for xf: Transform3D in spots[nm]:
			var p := xf.origin
			var g := WorldGen.sample_height(heights, res, ws, p.x, p.z)
			var dy := p.y - g
			if dy > 0.6 or dy < -2.0:
				bad_y += 1
	if bad_y == 0:
		print("  没有悬空 / 过度埋入的实例 ✓")
	else:
		print("  ⚠ %d 个实例高度异常（悬空 >0.6 m 或埋入 >2 m）" % bad_y)
