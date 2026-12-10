extends SceneTree
## 赛道可读性横截面测量：沿垂直赛道方向走一遍，量出每条色带的实际宽度。
## 只用项目内脚本，不依赖任何外部素材。
##
## 这不是门禁，是**诊断脚本**：只打印数字，没有判据、没有退出码（永远返回 0）。
## 赛道几何的硬约束由 tools/test_track.gd 把关。
##
## 跑法: godot --headless --path . -s res://tools/diag_track_bands.gd

var path: TrackPath
var heights: PackedFloat32Array
var res: int
var ws: float

const Cases := preload("res://tools/gate_cases.gd")

## 分层数值以 road.gdshader 为准：
##   路面（柏油）  |d| < road_half_width
##   中间黄线      |d| <= line_width/2（0.075 m）—— 分道线
##   白边线        |d - (road_half_width - line_width/2)| <= line_width/2
##   碎石路肩      road_half_width + 1.4 ± 1.1
##   野地          d >= road_half_width + 0.7（地面贴图淡入结束）
const LINE_HALF := 0.075
const STEP := 0.1


func _initialize() -> void:
	var built := Cases.build_world(Cases.menu_case("desert"), MaterialLib.new(20260901))
	path = built["path"]
	var world: Dictionary = built["world"]
	heights = world["heights"]
	res = world["res"]
	ws = world["world_size"]

	var half := WorldGen.ROAD_HALF_WIDTH
	var fade := 0.7
	var edge_c := half - LINE_HALF      ## 白边线中心
	var sh_c := half + 1.4              ## 碎石路肩带中心

	print("=== 赛道横截面（垂直于中心线方向采样）===")
	print("柏油路面半宽 = %.2f m   白边线中心 = %.2f m   路肩中心 = %.2f m   中间黄线 = 0.00 m" % [
		half, edge_c, sh_c])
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
		var right := TrackPath.right_of(tan)
		# 垂直步进，记录 d 的变化
		var prev_d := -1.0
		var row := "  截面@%3d: " % idx
		var prev_band := ""
		var got := {}
		for step in 120:
			var off := float(step) * STEP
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
		first_edge += float(got.get("白", 0.0))
		first_shoulder += float(got.get("肩", 0.0))
		first_sand += float(got.get("沙", 0.0))
		print(row)

	var k := float(idxs.size())
	print("")
	print("--- 实测色带边界（6 个截面平均，单位 m）---")
	print("  白边线   : %.2f" % (first_edge / k))
	print("  碎石路肩 : %.2f" % (first_shoulder / k))
	print("  野地起点 : %.2f" % (first_sand / k))
	print("")
	print("--- 距离场健康度 ---")
	print("  采样点          : %d" % samples)
	print("  d 非单调次数    : %d  (0 = 距离场平滑, 色带不会锯齿)" % mono_fail)

	quit()


## 某个横向距离 d 落在哪条色带（数值与 road.gdshader 对齐）
func _band(d: float, half: float, fade: float, edge_c: float, sh_c: float) -> String:
	if absf(d) <= LINE_HALF:
		return "黄"          # 中间分道线
	if absf(d - edge_c) <= LINE_HALF:
		return "白"          # 白边线
	if absf(d - sh_c) <= 1.1 and d > half:
		return "肩"          # 碎石路肩
	if d < half:
		return "柏"          # 柏油路面
	if d >= half + fade:
		return "沙"          # 野地
	return "柏"
