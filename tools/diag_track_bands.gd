extends SceneTree
## 赛道可读性横截面测量：沿垂直赛道方向走一遍，量出每条色带的实际宽度。
## 只用项目内脚本，不依赖任何外部素材。
##
## 这不是门禁，是**诊断脚本**：只打印数字，没有判据、没有退出码（永远返回 0）。
## 赛道几何的硬约束由 tools/test_track.gd 把关。
##
## 跑法: godot --headless --path . -s res://tools/diag_track_bands.gd

var field: TerrainField
var path: TrackPath
var heights: PackedFloat32Array
var res: int
var ws: float


func _initialize() -> void:
	field = TerrainField.new(20260901)
	path = TrackPath.generate(field, 20260901, 420, 95.0)
	var world: Dictionary = WorldGen.build_terrain(field, path, MaterialLib.new(20260901), 320.0)
	heights = world["heights"]
	res = world["res"]
	ws = world["world_size"]

	var half := WorldGen.ROAD_HALF_WIDTH
	var fade := 3.4
	var edge_c := half + 0.625
	var sh_c := half + 2.3

	print("=== 赛道横截面（垂直于中心线方向采样）===")
	print("泥土路面半宽 = %.2f m   边线中心 = %.2f m   路肩中心 = %.2f m" % [half, edge_c, sh_c])
	print("")

	# 取 6 个采样点做横截面
	var idxs: Array[int] = [10, 80, 150, 220, 290, 360]
	var first_edge := 0.0
	var first_shoulder := 0.0
	var first_sand := 0.0
	var mono_fail := 0
	var samples := 0

	for idx in idxs:
		var p := path.points[idx]
		var tan := path.tangent_at(idx)
		var right := tan.cross(Vector3.UP).normalized()
		# 垂直步进，记录 d 的变化
		var prev_d := -1.0
		var row := "  截面@%3d: " % idx
		var prev_band := ""
		var got := {}
		for step in 24:
			var off := float(step) * 0.5
			var q := p + right * off
			path.nearest(q.x, q.z)
			var d := path.last_dist
			if prev_d >= 0.0 and d < prev_d - 0.001:
				mono_fail += 1
			prev_d = d
			var band := _band(d, half, fade, edge_c, sh_c)
			if band != prev_band:
				row += "[%s@%.2f] " % [band, off]
				prev_band = band
			if not got.has(band):
				got[band] = off
			samples += 1
		first_edge += float(got["橙"])
		first_shoulder += float(got["肩"])
		first_sand += float(got["沙"])
		print(row)

	var k := float(idxs.size())
	print("")
	print("--- 实测色带边界（6 个截面平均，单位 m）---")
	print("  泥土路面 : 0.00 ~ %.2f" % (first_edge / k))
	print("  橙色边线 : %.2f ~ %.2f  (宽 %.2f)" % [first_edge / k, first_shoulder / k, (first_shoulder - first_edge) / k])
	print("  碎石路肩 : %.2f ~ %.2f  (宽 %.2f)" % [first_shoulder / k, first_sand / k, (first_sand - first_shoulder) / k])
	print("  沙地     : %.2f ~ 12.00" % (first_sand / k))
	print("")
	print("--- 距离场健康度 ---")
	print("  采样点          : %d" % samples)
	print("  d 非单调次数    : %d  (0 = 距离场平滑, 色带不会锯齿)" % mono_fail)

	# 标柱数量与间距
	var spacing := 3
	var count := int(path.sample_count / spacing) * 2
	print("")
	print("--- 路肩标柱 ---")
	print("  数量           : %d 根（每侧 %d 根）" % [count, count / 2])
	print("  横向间距       : %.2f m" % (path.total_length / float(path.sample_count) * float(spacing)))
	print("  距中线         : 4.60 m")
	quit()


func _band(d: float, half: float, fade: float, edge_c: float, sh_c: float) -> String:
	# 与 terrain.gdshader 的分层逻辑保持一致
	if absf(d - edge_c) <= 0.425:
		return "橙"
	if absf(d - sh_c) <= 1.25 and d > half:
		return "肩"
	if d < half:
		return "泥"
	if d >= half + fade:
		return "沙"
	return "泥"
