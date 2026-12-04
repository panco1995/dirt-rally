extends SceneTree
## 赛道剖面诊断：打印指定区段的纵向坡度、横向地形剖面与曲率，
## 用于定位"车为什么会冲出赛道卡住"。
##
## 这不是门禁，是**诊断脚本**：只打印数字，没有判据、没有退出码（永远返回 0）。
## 赛道几何的硬约束由 tools/test_track.gd 把关。
##
## 跑法: godot --headless --path . -s res://tools/diag_track_profile.gd

var path: TrackPath
var heights: PackedFloat32Array
var res: int
var ws: float

const Cases := preload("res://tools/gate_cases.gd")


func _initialize() -> void:
	var built := Cases.build_world(Cases.menu_case("desert"), MaterialLib.new(20260901))
	path = built["path"]
	var world: Dictionary = built["world"]
	heights = world["heights"]
	res = world["res"]
	ws = world["world_size"]

	print("赛道总长 = %.1f m, 采样 %d 个 (每 %.2f m)" % [
		path.total_length, path.sample_count, path.total_length / float(path.sample_count)])
	print("ROAD_HALF_WIDTH = %.1f  ROAD_FEATHER = %.1f" % [WorldGen.ROAD_HALF_WIDTH, WorldGen.ROAD_FEATHER])
	print("")

	var from_idx := 95
	var to_idx := 135
	print("=== 剖面（idx %d..%d）===" % [from_idx, to_idx])
	print(" idx | 坡度%  | 弯角° | 左5m  中0m  右5m | 横向落差 | 距中线")
	for i in range(from_idx, to_idx + 1, 3):
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := tan.cross(Vector3.UP).normalized()
		# 纵向坡度：前后各 5 个采样点（≈6.7 m）的落差
		var pa := path.points[(i - 5 + path.sample_count) % path.sample_count]
		var pb := path.points[(i + 5) % path.sample_count]
		var slope := (pb.y - pa.y) / (10.0 * TrackPath.SAMPLE_SPACING)
		# 弯角：前后 22 个采样的切向夹角
		var t1 := path.tangent_at(i)
		var t2 := path.tangent_at((i + 22) % path.sample_count)
		var ang := rad_to_deg(t1.angle_to(t2))
		# 横向剖面高度
		var hl := _h(p + right * -5.0)
		var hc := _h(p)
		var hr := _h(p + right * 5.0)
		print("%4d | %6.1f%% | %6.1f | %6.2f %6.2f %6.2f | %8.2f | %5.2f" % [
			i, slope * 100.0, ang, hl, hc, hr, absf(hr - hl), path.last_dist])

	print("")
	print("=== 全赛道最陡的 10 个横向落差点（车侧翻风险）===")
	var worst: Array = []
	for i in path.sample_count:
		var p := path.points[i]
		var right := path.tangent_at(i).cross(Vector3.UP).normalized()
		var hl := _h(p + right * -5.0)
		var hr := _h(p + right * 5.0)
		worst.append({"i": i, "d": absf(hr - hl)})
	worst.sort_custom(func(a, b): return float(a["d"]) > float(b["d"]))
	for k in 10:
		var w: Dictionary = worst[k]
		print("  idx=%3d  横向落差=%.2f m" % [int(w["i"]), float(w["d"])])
	quit()


func _h(p: Vector3) -> float:
	return WorldGen.sample_height(heights, res, ws, p.x, p.z)
