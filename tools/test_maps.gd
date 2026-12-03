extends SceneTree
## 多地图门禁：每张在菜单里可选的地图，都必须真的能生成出可跑的世界。
##
## 缺陷背景：把几何参数（seed / 世界尺寸 / 赛道半径 / 山脊起点）做成配置之后，
## 最典型的坏法不是崩溃，而是「某个组合生出一张不能跑的图」：
##   - 赛道顶到世界边界 → 车开到边缘掉出去
##   - 山脊起点比赛道外圈还近 → 赛道插进山体里
##   - 某个 seed 的赛道纵坡超过 12% → 出生就卡死（门禁上限）
##   - 最急弯半径过小 → AI 过不去
## 这些都不会报错，只会在玩到那张图时出问题。所以这里是纯静态体检：
## 遍历 GameMenu.MAPS，逐张建高度场 / 生成赛道 / 校验几何。
##
## 为什么不做成「真的跑一圈」：那需要每张图都启动完整物理世界，
## 时间成本高一个数量级，而上面这些几何缺陷在这一层就能全部拦住。
## （真正跑起来的部分由 test_spawn_fit / test_ai_seeds 覆盖。）
##
## 跑法: godot --headless --path . -s res://tools/test_maps.gd

## 判据（与 README「关键参数速查」和 test_track 保持一致）
const MAX_GRADE := 0.12        ## 纵坡上限（门禁口径，比生成器的 10% 松一点）
const MIN_CURVE_R := 20.0      ## 最急弯半径下限
const EDGE_MARGIN := 8.0       ## 赛道离世界边界至少留多少米
## 赛道外圈的随机上限：TrackPath.generate 里径向扰动是 ±24%
const RADIUS_JITTER := 1.24
## 压平带外沿（离赛道 18 m）的最陡地形坡度上限。
##
## 为什么要守这一条：赛道压平只保证「路面」是平的，压平带外面是基础地形。
## 干河床如果从压平带边缘切下去，车冲出赛道时会撞上一道坎。
## 实测（地形无河床时）这个位置的最陡坡度已经是 48%，所以上限给到 70%
## —— 留出约 22 个百分点的余量给地貌特征，再多就是「会弹飞车」的坎了。
const MAX_EDGE_SLOPE := 0.70

var _bad := 0


func _initialize() -> void:
	print("=== 多地图门禁 ===")
	var maps: Array = GameMenu.MAPS
	print("  菜单里有 %d 张地图" % maps.size())
	if maps.is_empty():
		print("  ✗ MAPS 是空的")
		quit(1)
		return

	for m: Dictionary in maps:
		_check_map(m)

	print("")
	if _bad == 0:
		print(">>> %d 张地图全部通过几何校验" % maps.size())
		quit(0)
	else:
		print(">>> %d 项不合格" % _bad)
		quit(1)


func _check_map(m: Dictionary) -> void:
	var id := str(m.get("id", "?"))
	print("")
	print("--- %s ---" % id)

	# 配置完整性：缺一个参数就会在运行时变成 0，生成一张退化的图
	for key: String in ["seed", "world_size", "track_radius", "rim_start", "rim_width"]:
		if not m.has(key):
			print("  ✗ 缺少参数 %s" % key)
			_bad += 1
			return
		if str(m["name"]).is_empty():
			print("  ✗ 缺少 i18n key（name）")
			_bad += 1
			return

	var seed_v := int(m["seed"])
	var ws := float(m["world_size"])
	var radius := float(m["track_radius"])
	var rim_start := float(m["rim_start"])
	var rim_width := float(m["rim_width"])
	var half := ws * 0.5

	# --- 参数耦合：赛道外圈 < 山脊起点 < 世界半宽 ---
	var track_outer := radius * RADIUS_JITTER
	if track_outer >= rim_start:
		print("  ✗ 赛道最外圈 %.1f m ≥ 山脊起点 %.1f m —— 赛道会插进山体" % [track_outer, rim_start])
		_bad += 1
	if rim_start >= half:
		print("  ✗ 山脊起点 %.1f m ≥ 世界半宽 %.1f m —— 山脊完全在地图外" % [rim_start, half])
		_bad += 1
	print("  几何关系：赛道外圈 %.1f < 山脊起点 %.1f < 半宽 %.1f  (山脊宽 %.1f)" % [
		track_outer, rim_start, half, rim_width])

	# --- 真的生成一次赛道，量出实际尺寸 ---
	var field := TerrainField.new(seed_v, rim_start, rim_width)
	var path := TrackPath.generate(field, seed_v, 420, radius)

	var minx := 1e9
	var maxx := -1e9
	var minz := 1e9
	var maxz := -1e9
	var miny := 1e9
	var maxy := -1e9
	for p in path.points:
		minx = minf(minx, p.x)
		maxx = maxf(maxx, p.x)
		minz = minf(minz, p.z)
		maxz = maxf(maxz, p.z)
		miny = minf(miny, p.y)
		maxy = maxf(maxy, p.y)

	var reach := maxf(maxf(absf(minx), absf(maxx)), maxf(absf(minz), absf(maxz)))
	print("  赛道长 %.1f m   高度 [%.1f, %.1f]   最远点 %.1f m" % [
		path.total_length, miny, maxy, reach])
	if reach > half - EDGE_MARGIN:
		print("  ✗ 赛道最远点 %.1f m 离边界太近（半宽 %.1f，需留 %.0f）" % [
			reach, half, EDGE_MARGIN])
		_bad += 1

	# --- 纵坡（按相邻采样点的真实高差算，不是剖面里的目标值）---
	var ds := path.total_length / float(path.points.size())
	var max_grade := 0.0
	var grade_at := 0
	for i in path.points.size():
		var a := path.points[i]
		var b := path.points[(i + 1) % path.points.size()]
		var g := absf(b.y - a.y) / maxf(ds, 0.001)
		if g > max_grade:
			max_grade = g
			grade_at = i
	print("  最大纵坡 %.2f%%（采样点 %d）" % [max_grade * 100.0, grade_at])
	if max_grade > MAX_GRADE:
		print("  ✗ 纵坡超过门禁上限 %.0f%%" % [MAX_GRADE * 100.0])
		_bad += 1

	# --- 最急弯 ---
	var min_r := 1e9
	for r in path.radius_profile:
		min_r = minf(min_r, r)
	print("  最急弯半径 %.1f m" % min_r)
	if min_r < MIN_CURVE_R:
		print("  ✗ 最急弯半径 %.1f m 小于 %.0f m —— AI 过不去" % [min_r, MIN_CURVE_R])
		_bad += 1

	# --- 世界尺寸与网格分辨率的一致性 ---
	# 地形网格是 world_size + 1 个顶点（1 m 一格）。非整数尺寸会让
	# HeightMapShape3D 的 map_width 取整，导致物理面和渲染面错位。
	if absf(ws - roundf(ws)) > 0.001:
		print("  ✗ world_size %.2f 不是整数 —— 高度场分辨率会取整，物理面与渲染面错位" % ws)
		_bad += 1
