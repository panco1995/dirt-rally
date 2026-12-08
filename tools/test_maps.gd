extends SceneTree
## 多地图门禁：每张在菜单里可选的地图，都必须真的能生成出可跑的世界。
##
## 缺陷背景：把几何参数（seed / 世界尺寸 / 盆地 / 山脊起点）做成配置之后，
## 最典型的坏法不是崩溃，而是「某个组合生出一张不能跑的图」：
##   - 赛道顶到世界边界 → 车开到边缘掉出去
##   - 山脊起点比盆地还近 → 赛道插进山体里
##   - 某个 seed 的赛道纵坡超过 14% → 出生就卡死（门禁上限）
##   - 最急弯半径过小 → AI 过不去
##   - 分叉跑出盆地 / 分叉比主线还急 → 分叉那条路根本没法开
## 这些都不会报错，只会在玩到那张图时出问题。所以这里是纯静态体检：
## 遍历 GameMenu.MAPS，逐张建高度场 / 生成赛道 / 校验几何。
##
## 为什么不做成「真的跑一圈」：那需要每张图都启动完整物理世界，
## 时间成本高一个数量级，而上面这些几何缺陷在这一层就能全部拦住。
## （真正跑起来的部分由 test_spawn_fit / test_ai_seeds 覆盖。）
##
## 跑法: godot --headless --path . -s res://tools/test_maps.gd

## 判据（与 README「关键参数速查」和 test_track 保持一致）
const MAX_GRADE := 0.145       ## 纵坡上限（生成器目标 14% + 浮点余量）
const MIN_CURVE_R := 17.5      ## 主线最急弯半径下限（= TrackPath.MIN_PROFILE_RADIUS）
const MIN_FORK_R := 18.5       ## 分叉最急弯半径下限（= TrackPath.FORK_MIN_RADIUS）
const EDGE_MARGIN := 8.0       ## 赛道离世界边界至少留多少米
## 盆地最多能比世界半宽小多少：赛道 + 护栏 + 路面过渡带都得落在世界方形里。
const BASIN_MARGIN := 2.0
## 山脊至少要有一半落在世界里面，否则盆地外面是一圈平地 ——
## 开放赛道的车撞断栅栏能直接开出世界。
const MIN_RIM_INSIDE := 0.5
## 地图配置里必须有的字段：缺一个就会在运行时变成 0 / 空串，生成一张退化的图。
const REQUIRED_KEYS := [
	"seed", "world_size", "basin", "rim_start", "rim_width",
	"length", "layout", "laps", "jumps", "forks", "theme",
]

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
	for key: String in REQUIRED_KEYS:
		if not m.has(key):
			print("  ✗ 缺少参数 %s" % key)
			_bad += 1
			return
	if str(m["name"]).is_empty():
		print("  ✗ 缺少 i18n key（name）")
		_bad += 1
		return
	var layout := str(m["layout"])
	if layout != "loop" and layout != "sprint":
		print("  ✗ layout 只能是 loop / sprint，现在是 %s" % layout)
		_bad += 1
		return
	if layout == "sprint" and int(m["laps"]) != 1:
		print("  ✗ 单圈图的 laps 必须是 1，现在是 %d" % int(m["laps"]))
		_bad += 1

	var seed_v := int(m["seed"])
	var ws := float(m["world_size"])
	var basin := float(m["basin"])
	var rim_start := float(m["rim_start"])
	var rim_width := float(m["rim_width"])
	var half := ws * 0.5

	# --- 群系：写错 id 会静默回落到沙漠，这张图就长成了另一张图 ---
	var theme := str(m.get("theme", Biome.DESERT))
	if not Biome.THEMES.has(theme):
		print("  ✗ 未知群系 %s（Biome 里没有这一项，会静默回落到沙漠）" % theme)
		_bad += 1
	else:
		print("  群系 %s" % theme)

	# --- 参数耦合：盆地 < 山脊起点 < 世界半宽 ---
	if basin >= rim_start:
		print("  ✗ 盆地 %.1f m ≥ 山脊起点 %.1f m —— 赛道会插进山体" % [basin, rim_start])
		_bad += 1
	if rim_start >= half:
		print("  ✗ 山脊起点 %.1f m ≥ 世界半宽 %.1f m —— 山脊完全在地图外" % [rim_start, half])
		_bad += 1
	if rim_start + rim_width * MIN_RIM_INSIDE >= half:
		print("  ✗ 山脊只有 %.0f%% 落在世界里（起点 %.1f + 半宽 %.1f ≥ 半宽 %.1f）—— 盆地外面是一圈平地" % [
			(half - rim_start) / rim_width * 100.0, rim_start, rim_width * MIN_RIM_INSIDE, half])
		_bad += 1
	print("  几何关系：盆地 %.1f < 山脊起点 %.1f < 半宽 %.1f  (山脊宽 %.1f)" % [
		basin, rim_start, half, rim_width])

	# --- 真的生成一次赛道，量出实际尺寸 ---
	# 地形起伏幅度按群系给：门禁必须用**玩家实际会用的那份地形**，
	# 否则「雪原图在门禁里是平地、在游戏里是坡地」，测的就不是那张图了。
	var field := TerrainField.new(seed_v, rim_start, rim_width, Biome.terrain_of(theme))
	var path := TrackPath.generate(field, TrackPath.spec_of(m))
	if path.attempts >= TrackPath.MAX_ATTEMPTS:
		print("  ✗ 生成器退回「简单环形」兜底（试了 %d 次）" % path.attempts)
		_bad += 1

	var minx := 1e9
	var maxx := -1e9
	var minz := 1e9
	var maxz := -1e9
	var miny := 1e9
	var maxy := -1e9
	for e in path.edge_count():
		for p in path.edge_points(e):
			minx = minf(minx, p.x)
			maxx = maxf(maxx, p.x)
			minz = minf(minz, p.z)
			maxz = maxf(maxz, p.z)
			miny = minf(miny, p.y)
			maxy = maxf(maxy, p.y)

	var reach := maxf(maxf(absf(minx), absf(maxx)), maxf(absf(minz), absf(maxz)))
	print("  赛道长 %.1f m（目标 %.0f）  分叉 %d 条  跳板 %d 个   高度 [%.1f, %.1f]   最远点 %.1f m" % [
		path.total_length, float(m["length"]), path.branches.size(), path.jumps.size(),
		miny, maxy, reach])
	if reach > basin + BASIN_MARGIN:
		print("  ✗ 赛道最远点 %.1f m 出了盆地（%.1f m）—— 赛道会插进山体" % [reach, basin])
		_bad += 1
	if reach > half - EDGE_MARGIN:
		print("  ✗ 赛道最远点 %.1f m 离边界太近（半宽 %.1f，需留 %.0f）" % [
			reach, half, EDGE_MARGIN])
		_bad += 1
	if reach > rim_start:
		print("  ✗ 赛道最远点 %.1f m ≥ 山脊起点 %.1f m —— 路面会被山脊顶歪" % [reach, rim_start])
		_bad += 1

	# --- 纵坡（按相邻采样点的真实高差算，不是剖面里的目标值）---
	# 主线和每条分叉都要量：分叉的高度是单独一套逻辑（两端钉死 + 中间削坡），
	# 出问题只会出在分叉上。
	var worst_g := 0.0
	var worst_at := ""
	for e in path.edge_count():
		var pts := path.edge_points(e)
		var n := pts.size()
		var closed_edge := e == 0 and path.closed
		var ds := path.spacing() if e == 0 else path.branches[e - 1].length / float(maxi(n - 1, 1))
		for i in n if closed_edge else n - 1:
			var a := pts[i]
			var b := pts[(i + 1) % n]
			var g := absf(b.y - a.y) / maxf(ds, 0.001)
			if g > worst_g:
				worst_g = g
				worst_at = "%s 采样点 %d" % ["主线" if e == 0 else "分叉%d" % (e - 1), i]
	print("  最大纵坡 %.2f%%（%s）" % [worst_g * 100.0, worst_at])
	if worst_g > MAX_GRADE:
		print("  ✗ 纵坡超过门禁上限 %.1f%%" % (MAX_GRADE * 100.0))
		_bad += 1

	# --- 最急弯（主线 + 分叉分开判：分叉是「更短但更急」的近道）---
	var min_r := 1e9
	for r in path.radius_profile:
		min_r = minf(min_r, r)
	print("  最急弯半径 %.1f m" % min_r)
	if min_r < MIN_CURVE_R:
		print("  ✗ 最急弯半径 %.1f m 小于 %.1f m —— AI 过不去" % [min_r, MIN_CURVE_R])
		_bad += 1
	for b in path.branches.size():
		var e := path.branches[b]
		var br := 1e9
		for r in e.radius:
			br = minf(br, r)
		if br < MIN_FORK_R:
			print("  ✗ 分叉%d 最急弯半径 %.1f m 小于 %.1f m" % [b, br, MIN_FORK_R])
			_bad += 1

	# --- 世界尺寸与网格分辨率的一致性 ---
	# 地形网格是 world_size + 1 个顶点（1 m 一格）。非整数尺寸会让
	# HeightMapShape3D 的 map_width 取整，导致物理面和渲染面错位。
	if absf(ws - roundf(ws)) > 0.001:
		print("  ✗ world_size %.2f 不是整数 —— 高度场分辨率会取整，物理面与渲染面错位" % ws)
		_bad += 1
