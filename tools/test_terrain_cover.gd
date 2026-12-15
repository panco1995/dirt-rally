extends SceneTree
## 地形覆盖门禁：Terrain3D 的 region 必须盖住整个世界（和整条赛道）。
##
## 为什么要有这个门禁：
##   Terrain3D 的高度图只有 region 那么大（1024 m 见方，Terrain3D 最大 2048）。
##   世界比 region 大时，世界边上那些格子**没有高度数据** ——
##   那里渲染出来是一片 y=0 的假平地，碰撞也在 y=0；
##   而路面是按地图自己的高度场（世界中央那块）算的，
##   于是路会浮在地面上十几米，车开在「路的下方」。
##
##   这个症状极难自查：没有报错、没有崩溃、门禁全绿，
##   画面上就是「路不见了」——
##   NFS5 的外置图（当时是 autobahn，世界 1650 m）就是这么炸的，排查了很久。
##
## 判据（每张图都要过）：
##   1) region 边长 ≥ 世界边长 —— 世界必须整个有高度数据
##   2) 赛道包围盒 + 路面余量必须落在 region 里面
##      （路面是按地图高度场算的，地形要盖得住它）
##   3) 高度图的像素映射必须完整：地图的世界范围要整个落在图片里
##
## 跑法: godot --headless --path . -s res://tools/test_terrain_cover.gd

## 赛道两侧要留的余量（米）：路面半宽 + 过渡带 + 一点护栏的地形。
## 路面飘在没地形的地方比赛道本身跑出边界更难看，所以赛道也要查。
const EXTRA_MARGIN := 16.0


func _initialize() -> void:
	print("=== 地形覆盖门禁 ===")
	var fails: Array[String] = []
	for m: MapDef in MapLibrary.all():
		_check_map(m, fails)
	print("")
	if fails.is_empty():
		print("=== 全部通过 ===")
		quit(0)
	else:
		print("=== 未通过（%d 项）===" % fails.size())
		for f in fails:
			print("  - %s" % f)
		quit(1)


func _check_map(m: MapDef, fails: Array[String]) -> void:
	var ws := float(m.world_size)
	var region := Terrain3DWorld.region_size_for(ws)
	var extent := float(region) * Terrain3DWorld.SPACING
	var half := ws * 0.5
	print("--- %s：世界 %.0f m，region %d（%.0f m 见方）" % [str(m.id), ws, region, extent])

	# 1) region 必须盖住整个世界
	if extent < ws:
		fails.append("%s：世界 %.0f m 超过地形 region 的 %.0f m —— 世界边上没有地形（路会浮起来）" % [
			str(m.id), ws, extent])
		return

	# 2) 赛道（连路面余量）必须落在 region 里
	var path := TrackPath.generate(m.spec())
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	var max_hw := 0.0
	for i in path.points.size():
		var p := path.points[i]
		mn = Vector3(minf(mn.x, p.x), minf(mn.y, p.y), minf(mn.z, p.z))
		mx = Vector3(maxf(mx.x, p.x), maxf(mx.y, p.y), maxf(mx.z, p.z))
		max_hw = maxf(max_hw, path.half_width_at(i))
	for e: TrackPath.Edge in path.branches:
		for i in e.points.size():
			var p := e.points[i]
			mn = Vector3(minf(mn.x, p.x), minf(mn.y, p.y), minf(mn.z, p.z))
			mx = Vector3(maxf(mx.x, p.x), maxf(mx.y, p.y), maxf(mx.z, p.z))
			max_hw = maxf(max_hw, path.half_width_at(i))
	var margin := max_hw + WorldGen.ROAD_FEATHER + EXTRA_MARGIN
	var reach := maxf(maxf(absf(mn.x), absf(mx.x)), maxf(absf(mn.z), absf(mx.z))) + margin
	print("    赛道 x∈[%.0f, %.0f] z∈[%.0f, %.0f]  最大路面半宽 %.1f m  余量后 %.0f m" % [
		mn.x, mx.x, mn.z, mx.z, max_hw, reach])
	if reach > extent * 0.5:
		fails.append("%s：赛道连路面余量 %.0f m 超出地形 region 的半宽 %.0f m —— 那段路没有地形" % [
			str(m.id), reach, extent * 0.5])

	# 3) 高度图的像素映射必须完整（见 Terrain3DWorld.create 的 off / off2）
	var off := int(round((extent * 0.5 - half) / Terrain3DWorld.SPACING))
	var off2 := off + int(ws) + 1
	print("    高度图映射：地图像素 [%d, %d) 落在 region [0, %d) 内" % [off, off2, region])
	if off < 0 or off2 > region:
		fails.append("%s：地图的世界范围没整个落在高度图里（像素 [%d, %d)，region %d）—— 世界边上没有地形" % [
			str(m.id), off, off2, region])
