extends SceneTree
## 路面材质回归门禁：赛道空间 UV + 贴图 mipmap/无缝 + 理想路面法线。
##
## 这个门禁守的是「路面材质随位置变化」这个症状的四个根因：
##   1) 贴图没有 mipmap 链 —— 远处路面线性过滤退化成单像素采样，高频噪点乱闪
##   2) 贴图不无缝 —— 路面沿赛道每 8.3 m 重复一次，不无缝就是一圈硬接缝
##   3) 路面泥土用世界坐标投影 —— 纹理相对车身会随赛道走向旋转（实测一圈 176°）
##      修法是改成「赛道空间 UV」：横向偏移 + 沿赛道里程
##   4) 路面法线取自模糊高度场 —— 路肩起伏会污染路面，路面明暗随位置乱跳
##
## 跑法: godot --headless --path . -s res://tools/test_road_uv.gd

const Cases := preload("res://tools/gate_cases.gd")
const SEED := 20260901   ## 贴图种子：沿用沙漠图的种子，贴图相关的检查结果和以前一样
## 赛道 / 世界取沙漠图（菜单第一张）：世界边长跟着地图走，网格分辨率 = 边长 + 1（1 m 一格）
var _res := 461
var _half := 230.0

## 判据
const MAX_CENTER_OFFSET := 0.8      ## 中心线上的横向偏移（顶点吸附到 1 m 网格，允许误差）
const MAX_LATERAL_ERR := 0.8        ## 横向偏移的误差
const MAX_ARC_ERR_RAD := 0.04       ## 沿赛道里程的误差（弧度）
const MAX_LATERAL_TILT := 0.02      ## 路面法线的横向倾角（sin 值，约 1.1°）
const MAX_SEAM_RATIO := 2.0         ## 接缝跳变 / 贴图内部跳变的比值上限
const MAX_TILE_ERR := 0.001         ## 赛道一圈的贴图块数与整数的偏差


func _initialize() -> void:
	print("=== 路面材质回归门禁 ===")
	var fails: Array[String] = []

	_check_textures(fails)
	_check_parallel_texture(fails)
	var c := Cases.menu_case("desert")
	var ws := float(c["world_size"])
	_res = int(ws) + 1
	_half = ws * 0.5
	var field := TerrainField.new(int(c["seed"]), float(c["rim_start"]), float(c["rim_width"]))
	var path := TrackPath.generate(field, c["spec"])
	var lib := MaterialLib.new(SEED)
	var world: Dictionary = WorldGen.build_terrain(field, path, lib, ws)
	var arrays: Array = (world["mesh"] as ArrayMesh).surface_get_arrays(0)
	_check_material_params(lib, path, fails)
	_check_all_vertices(arrays, fails)
	_check_track_uv(arrays, path, fails)
	_check_road_normals(arrays, path, fails)

	print("")
	if fails.is_empty():
		print("=== 全部通过 ===")
		quit(0)
	else:
		print("=== 未通过（%d 项）===" % fails.size())
		for f in fails:
			print("  - %s" % f)
		quit(1)


## 1) 贴图必须有 mipmap 链，且必须无缝
func _check_textures(fails: Array[String]) -> void:
	print("--- 贴图 ---")
	for pair in [["沙地", lib_sand()], ["泥土", lib_dirt()]]:
		var tex: ImageTexture = pair[1]
		var img := tex.get_image()
		var w := img.get_width()
		var h := img.get_height()
		if not img.has_mipmaps():
			fails.append("%s贴图没有 mipmap 链" % pair[0])
		# 无缝判据：接缝处的像素跳变应当和贴图内部的相邻像素跳变同量级
		var seam_x := 0.0
		var inner_x := 0.0
		for y in h:
			seam_x += absf(img.get_pixel(w - 1, y).get_luminance() - img.get_pixel(0, y).get_luminance())
			inner_x += absf(img.get_pixel(w / 2, y).get_luminance() - img.get_pixel(w / 2 + 1, y).get_luminance())
		seam_x /= float(h)
		inner_x /= float(h)
		var ratio := seam_x / maxf(inner_x, 0.00001)
		if ratio > MAX_SEAM_RATIO:
			fails.append("%s贴图左右不无缝（接缝跳变是内部的 %.1f 倍）" % [pair[0], ratio])
		print("  %-4s mipmap=%s  左右接缝/内部 = %.2f" % [pair[0], str(img.has_mipmaps()), ratio])


func lib_sand() -> ImageTexture:
	return TextureGen.sand(256, SEED)


func lib_dirt() -> ImageTexture:
	return TextureGen.dirt_road(256, SEED + 5)


## 1b) 贴图是按行区间切给多个线程算的（噪声是纯 GDScript，串行要 500 ms）。
##     线程之间如果共享了可变状态，结果就会随线程数变化 ——
##     所以这里要求「并行」和「串行」逐像素完全一样。
func _check_parallel_texture(fails: Array[String]) -> void:
	print("--- 并行贴图一致性 ---")
	TextureGen.force_serial = true
	var serial := TextureGen.sand(128, SEED).get_image()
	TextureGen.force_serial = false
	var parallel := TextureGen.sand(128, SEED).get_image()
	var diff := 0
	for y in serial.get_height():
		for x in serial.get_width():
			if serial.get_pixel(x, y) != parallel.get_pixel(x, y):
				diff += 1
	print("  并行 vs 串行 不同的像素 %d / %d" % [diff, serial.get_width() * serial.get_height()])
	if diff > 0:
		fails.append("并行生成的贴图与串行结果不一致（%d 个像素不同），线程之间有共享状态" % diff)


## 2) 材质参数：赛道一圈必须是整数块贴图，首尾才能严丝合缝
func _check_material_params(lib: MaterialLib, path: TrackPath, fails: Array[String]) -> void:
	print("--- 材质参数 ---")
	var sm := lib.terrain_mat
	var scale: float = sm.get_shader_parameter("road_scale")
	var ground_scale: float = sm.get_shader_parameter("ground_scale")
	var length: float = sm.get_shader_parameter("track_length")
	var tiles := length * scale
	var ground_tiles := length * ground_scale
	print("  赛道长 %.1f m  路面贴图比例 %.5f  ->  一圈 %.4f 块" % [length, scale, tiles])
	print("                 地面贴图比例 %.5f  ->  一圈 %.4f 块" % [ground_scale, ground_tiles])
	if absf(tiles - roundf(tiles)) > MAX_TILE_ERR:
		fails.append("赛道一圈的路面贴图块数不是整数（%.4f），首尾接缝会错位" % tiles)
	if absf(ground_tiles - roundf(ground_tiles)) > MAX_TILE_ERR:
		fails.append("赛道一圈的地面贴图块数不是整数（%.4f），首尾接缝会错位" % ground_tiles)
	if absf(length - path.total_length) > 0.5:
		fails.append("shader 的 track_length 与实际赛道长度不符")


## 2b) 每个顶点的赛道空间坐标都必须有效。
## 离赛道很远的顶点如果查不到最近采样点，横向偏移与里程会退化成 0，
## 贴图会被拉成一大块条纹（实测会出现硬边矩形）——这里守住它。
func _check_all_vertices(arrays: Array, fails: Array[String]) -> void:
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var bad_circle := 0
	var bad_dist := 0
	var max_lat := 0.0
	for k in uvs.size():
		var cs := Vector2(uvs[k].y, uv2[k].y)
		if absf(cs.length() - 1.0) > 0.01:
			bad_circle += 1
		if absf(uv2[k].x) >= 1e8:
			bad_dist += 1
		max_lat = maxf(max_lat, absf(uvs[k].x))
	print("--- 全域顶点检查（%d 个）---" % uvs.size())
	print("  里程单位圆失真 %d   到赛道距离退化 %d   最大横向偏移 %.1f m" % [
		bad_circle, bad_dist, max_lat])
	if bad_circle > 0:
		fails.append("有 %d 个顶点的里程编码退化，贴图会被拉成大块条纹" % bad_circle)
	if bad_dist > 0:
		fails.append("有 %d 个顶点算不出到赛道的距离" % bad_dist)


## 3) 赛道空间 UV：横向偏移 + 沿赛道里程
func _check_track_uv(arrays: Array, path: TrackPath, fails: Array[String]) -> void:
	print("--- 赛道空间 UV ---")
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]

	# 3a) 中心线上的横向偏移应该接近 0
	var max_center := 0.0
	for i in 40:
		var idx := i * 10
		var p := path.points[idx]
		var v := _vertex(uvs, p.x, p.z)
		max_center = maxf(max_center, absf(v.x))
	print("  中心线横向偏移最大值 = %.3f m" % max_center)
	if max_center > MAX_CENTER_OFFSET:
		fails.append("中心线上横向偏移最大 %.3f m（应接近 0）" % max_center)

	# 3b) 横向偏移应随离中心线的距离线性变化
	var max_err := 0.0
	for off: float in [2.0, 3.0, -2.0, -3.0]:
		for idx: int in [40, 140, 240, 340]:
			var p := path.points[idx]
			var tan := path.tangent_at(idx)
			var nrm := Vector3(-tan.z, 0.0, tan.x)
			var q := p + nrm * off
			var v := _vertex(uvs, q.x, q.z)
			max_err = maxf(max_err, absf(v.x - off))
	print("  横向偏移误差最大值 = %.3f m" % max_err)
	if max_err > MAX_LATERAL_ERR:
		fails.append("横向偏移误差 %.3f m 过大" % max_err)

	# 3c) 沿赛道的里程必须单调前进，且和真实弧长对得上
	#     （这一步直接对应「材质随位置变化」：里程就是贴图的纵向坐标，
	#       只要它跟着赛道走，纹理就不会相对车身旋转）
	var max_arc := 0.0
	var mono := true
	var prev := 0.0
	for k in 60:
		var idx := 30 + k * 6
		var p := path.points[idx]
		var u := _vertex(uvs, p.x, p.z)
		var v2 := _vertex2(uv2, p.x, p.z)
		var cs := Vector2(u.y, v2.y)
		if absf(cs.length() - 1.0) > 0.01:
			fails.append("里程单位圆编码长度 %.4f（应为 1）" % cs.length())
			break
		var ang := atan2(cs.y, cs.x)
		var expect := TAU * fposmod(path.distance_along(idx), path.total_length) / path.total_length
		var diff := fposmod(ang - expect + PI, TAU) - PI
		max_arc = maxf(max_arc, absf(diff))
		if k > 0:
			var step := fposmod(ang - prev + PI, TAU) - PI
			if step <= 0.0:
				mono = false
		prev = ang
	print("  沿赛道里程误差最大值 = %.4f rad（%.2f m）  单调递增=%s" % [
		max_arc, max_arc / TAU * path.total_length, str(mono)])
	if max_arc > MAX_ARC_ERR_RAD:
		fails.append("沿赛道里程误差 %.4f rad 过大" % max_arc)
	if not mono:
		fails.append("沿赛道的里程不是单调递增")

	# 3d) 闭合处（起点/终点）不能出现里程撕裂：
	#     单位圆编码保证插值走短弧，跨过 0 的那一格也不会把贴图刷穿
	var p0 := path.points[0]
	var u0 := _vertex(uvs, p0.x, p0.z)
	var v0 := _vertex2(uv2, p0.x, p0.z)
	var cs0 := Vector2(u0.y, v0.y)
	print("  起点里程单位圆 = (%.4f, %.4f) 长度 %.4f" % [cs0.x, cs0.y, cs0.length()])
	if absf(cs0.length() - 1.0) > 0.05:
		fails.append("起点处里程编码异常")


## 4) 路面法线：路面区应当是理想平面（横向倾角 ≈ 0）
func _check_road_normals(arrays: Array, path: TrackPath, fails: Array[String]) -> void:
	print("--- 路面法线 ---")
	var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var max_tilt := 0.0
	for idx: int in [40, 140, 240, 340]:
		var p := path.points[idx]
		var tan := path.tangent_at(idx)
		var nrm := Vector3(-tan.z, 0.0, tan.x)
		for off: float in [0.0, 1.5, 3.0, -1.5, -3.0]:
			var q := p + nrm * off
			var n := _vertex3(norms, q.x, q.z)
			max_tilt = maxf(max_tilt, absf(n.normalized().dot(nrm)))
	print("  路面法线横向倾角最大值 = %.4f（sin，约 %.2f°）" % [
		max_tilt, rad_to_deg(asin(minf(max_tilt, 1.0)))])
	if max_tilt > MAX_LATERAL_TILT:
		fails.append("路面法线横向倾角 %.4f 过大（路肩地形污染了路面）" % max_tilt)


## 取离世界坐标最近的网格顶点（1 m 网格）
func _vertex(uvs: PackedVector2Array, x: float, z: float) -> Vector2:
	var i := clampi(int(round(x + _half)), 0, _res - 1)
	var j := clampi(int(round(z + _half)), 0, _res - 1)
	return uvs[j * _res + i]


func _vertex2(uv2: PackedVector2Array, x: float, z: float) -> Vector2:
	var i := clampi(int(round(x + _half)), 0, _res - 1)
	var j := clampi(int(round(z + _half)), 0, _res - 1)
	return uv2[j * _res + i]


func _vertex3(norms: PackedVector3Array, x: float, z: float) -> Vector3:
	var i := clampi(int(round(x + _half)), 0, _res - 1)
	var j := clampi(int(round(z + _half)), 0, _res - 1)
	return norms[j * _res + i]
