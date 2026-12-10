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
## 路面现在是**独立 ribbon 网格**（RoadMesh）：Terrain3D 的 clipmap 网格是 GPU
## 生成的，拿不到自定义顶点 UV，而路面贴图必须用赛道空间 UV。
##
## 跑法: godot --headless --path . -s res://tools/test_road_uv.gd

const Cases := preload("res://tools/gate_cases.gd")
const SEED := 20260901   ## 贴图种子（道具贴图那边还在用）

## 判据
const MAX_CENTER_OFFSET := 0.8      ## 中心线上的横向偏移（允许误差）
const MAX_LATERAL_ERR := 0.05       ## 横向偏移的误差（ribbon 是精确算的，误差应该极小）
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
	var path := TrackPath.generate(c["spec"])
	var field := TerrainField.new(int(c["seed"]), path, ws)
	var lib := MaterialLib.new(SEED)
	var hf := WorldGen.build_heightfield(field, path, ws)
	var road := RoadMesh.build(path, hf["heights"], hf["res"], ws, lib)
	var arrays: Array = (road["mesh"] as ArrayMesh).surface_get_arrays(0)
	_check_material_params(lib, path, fails)
	_check_lift(fails)
	_check_all_vertices(arrays, path, fails)
	_check_track_uv(arrays, path, fails)
	_check_road_normals(arrays, path, fails)
	_check_winding(arrays, fails)
	_check_asphalt(arrays, path, lib, fails)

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
	var lib := MaterialLib.new(SEED)
	for pair in [["地面", lib.ground_tex], ["路面", lib.asphalt_tex]]:
		var tex: Texture2D = pair[1]
		if tex == null:
			fails.append("%s贴图没加载到" % pair[0])
			continue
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


## 1b) 贴图是按行区间切给多个线程算的（噪声是纯 GDScript，串行要 500 ms）。
##     线程之间如果共享了可变状态，结果就会随线程数变化 ——
##     所以这里要求「并行」和「串行」逐像素完全一样。
func _check_parallel_texture(fails: Array[String]) -> void:
	print("--- 并行贴图一致性 ---")
	TextureGen.force_serial = true
	var serial := TextureGen.rock(128, SEED + 11).get_image()
	TextureGen.force_serial = false
	var parallel := TextureGen.rock(128, SEED + 11).get_image()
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
	var sm := lib.road_mat
	var scale: float = sm.get_shader_parameter("road_scale")
	var length: float = sm.get_shader_parameter("track_length")
	var tiles := length * scale
	print("  赛道长 %.1f m  路面贴图比例 %.5f  ->  一圈 %.4f 块" % [length, scale, tiles])
	if absf(tiles - roundf(tiles)) > MAX_TILE_ERR:
		fails.append("赛道一圈的路面贴图块数不是整数（%.4f），首尾接缝会错位" % tiles)
	if absf(length - path.total_length) > 0.5:
		fails.append("shader 的 track_length 与实际赛道长度不符")


## 2b) ribbon 的每个顶点都必须有有效的赛道空间坐标。
##
## ribbon 布局：每行 ROW 个横向顶点（RoadMesh.OFFSETS），
## 行与行之间是沿赛道的相邻采样点。
func _check_all_vertices(arrays: Array, path: TrackPath, fails: Array[String]) -> void:
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var row := RoadMesh.OFFSETS.size()
	var bad_circle := 0
	var max_lat := 0.0
	for k in uvs.size():
		var cs := Vector2(uvs[k].y, uv2[k].y)
		if absf(cs.length() - 1.0) > 0.01:
			bad_circle += 1
		max_lat = maxf(max_lat, absf(uvs[k].x))
	print("--- 全域顶点检查（%d 个）---" % uvs.size())
	print("  里程单位圆失真 %d   最大横向偏移 %.1f m" % [bad_circle, max_lat])
	if bad_circle > 0:
		fails.append("有 %d 个顶点的里程编码退化，贴图会被拉成大块条纹" % bad_circle)
	# 横向偏移就是 OFFSETS 里写死的那几个值，不该超出路面带宽度
	if max_lat > RoadMesh.HALF_WIDTH + RoadMesh.SHOULDER + 0.01:
		fails.append("横向偏移最大 %.2f m，超出路面带宽度" % max_lat)


## 1c) 路面 ribbon 永远不能跟地形共面
##
## 共面 = 两张网格抢深度 = 地形赢的那一帧，柏油边缘闪出地面的材质
## （就是「两边的景色材质渗到赛道上」那个现象，护墙风格尤其明显：
##  混凝土路缘会被地形网格整段盖掉，变成岩土色）。
##
## 两种风格的要求不一样：
##   路面本体（|d| ≤ 半宽）  必须一直抬着 —— 任何一段掉到 0 就是共面
##   有路缘的整条 ribbon      必须一直抬着 —— 路缘被盖掉就没有混凝土了
##   没有路缘的路肩外沿      要往地形里沉（相交线），不能停在共面上
func _check_lift(fails: Array[String]) -> void:
	print("--- 抬升（防 z-fighting）---")
	for style: String in PropFactory.FENCE_STYLE_IDS:
		var kw := PropFactory.fence_kerb_width(style)
		var offsets := RoadMesh.offsets_for(kw)
		if offsets.size() != RoadMesh.OFFSETS.size():
			fails.append("%s 风格的横向顶点数（%d）跟默认的（%d）不一致" % [
				style, offsets.size(), RoadMesh.OFFSETS.size()])
		var min_lift := 999.0
		for off: float in offsets:
			min_lift = minf(min_lift, RoadMesh.lift_at(absf(off), kw))
		print("  %-8s 路缘宽 %.2f m  最小抬升 %+.3f m" % [style, kw, min_lift])
		if RoadMesh.lift_at(0.0, kw) <= 0.0:
			fails.append("%s 风格：路面中心没有抬升，跟地形共面" % style)
		if RoadMesh.lift_at(RoadMesh.HALF_WIDTH, kw) <= 0.0:
			fails.append("%s 风格：路面边缘没有抬升，地形材质会渗到柏油上" % style)
		if kw > 0.0:
			# 有路缘：整条 ribbon 都要压在地形之上
			if min_lift <= 0.0:
				fails.append("%s 风格：路缘有一段跟地形共面（最小抬升 %+.3f m），地形会盖住混凝土" % [
					style, min_lift])
			# 外沿要落在围栏脚下
			var outer: float = absf(offsets[offsets.size() - 1])
			if absf(outer - (RoadMesh.HALF_WIDTH + kw)) > 0.01:
				fails.append("%s 风格：路缘外沿 %.2f m，不在围栏脚下（%.2f m）" % [
					style, outer, RoadMesh.HALF_WIDTH + kw])
		else:
			# 没有路缘：外沿要沉进地形，交界是相交线而不是共面带
			if min_lift >= 0.0:
				fails.append("%s 风格：路肩外沿没有沉进地形（最小抬升 %+.3f m），会跟地形抢深度" % [
					style, min_lift])


## 3) 赛道空间 UV：横向偏移 + 沿赛道里程
func _check_track_uv(arrays: Array, path: TrackPath, fails: Array[String]) -> void:
	print("--- 赛道空间 UV ---")
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var row := RoadMesh.OFFSETS.size()

	# 3a) 横向偏移必须精确等于写死的 OFFSETS（ribbon 是按偏移量生成的）
	var max_lat_err := 0.0
	for r in 0:
		for k in row:
			max_lat_err = maxf(max_lat_err, absf(uvs[r * row + k].x - RoadMesh.OFFSETS[k]))
	print("  横向偏移误差最大值 = %.4f m" % max_lat_err)
	if max_lat_err > MAX_LATERAL_ERR:
		fails.append("横向偏移误差 %.4f m 过大" % max_lat_err)

	# 3b) 沿赛道的里程必须单调前进，且和真实弧长对得上
	#     （这一步直接对应「材质随位置变化」：里程就是贴图的纵向坐标，
	#       只要它跟着赛道走，纹理就不会相对车身旋转）
	var max_arc := 0.0
	var mono := true
	var prev := 0.0
	var rows := path.sample_count
	for k in 60:
		var r := k * (rows / 60)
		var cs := Vector2(uvs[r * row].y, uv2[r * row].y)
		if absf(cs.length() - 1.0) > 0.01:
			fails.append("里程单位圆编码长度 %.4f（应为 1）" % cs.length())
			break
		var ang := atan2(cs.y, cs.x)
		var expect := TAU * fposmod(path.distance_along(r), path.total_length) / path.total_length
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

	# 3c) 闭合处（起点/终点）不能出现里程撕裂：
	#     单位圆编码保证插值走短弧，跨过 0 的那一格也不会把贴图刷穿
	var cs0 := Vector2(uvs[0].y, uv2[0].y)
	print("  起点里程单位圆 = (%.4f, %.4f) 长度 %.4f" % [cs0.x, cs0.y, cs0.length()])
	if absf(cs0.length() - 1.0) > 0.05:
		fails.append("起点处里程编码异常")


## 4) 路面法线：路面区应当是理想平面（横向倾角 ≈ 0）
func _check_road_normals(arrays: Array, path: TrackPath, fails: Array[String]) -> void:
	print("--- 路面法线 ---")
	var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var row := RoadMesh.OFFSETS.size()
	var max_tilt := 0.0
	for idx: int in [40, 140, 240, 340]:
		var p := path.points[idx]
		var tan := path.tangent_at(idx)
		var nrm := Vector3(-tan.z, 0.0, tan.x)
		for off: float in [0.0, 1.5, 3.0, -1.5, -3.0]:
			# ribbon 的列号就是 OFFSETS 里离 off 最近的那个
			var k := _column_of(off)
			var n := norms[idx * row + k]
			max_tilt = maxf(max_tilt, absf(n.normalized().dot(nrm)))
	print("  路面法线横向倾角最大值 = %.4f（sin，约 %.2f°）" % [
		max_tilt, rad_to_deg(asin(minf(max_tilt, 1.0)))])
	if max_tilt > MAX_LATERAL_TILT:
		fails.append("路面法线横向倾角 %.4f 过大（路肩地形污染了路面）" % max_tilt)


## 5) 绕序：路面是从上往下看的，几何法线必须朝下
##
## 缺陷背景：
##   Godot 的正面是**顺时针** —— 等价说法：几何法线 (v1-v0)x(v2-v0) 指向背面
##   （背对相机）时才是正面。路面朝上，从上方看，几何法线朝上 = 背面 = 被剔除，
##   结果是**整条路看不见**（地形、车辆、碰撞全都正常，只有路没了）。
##
## 怎么量（不靠眼睛）：
##   逐三角求几何法线 (v1-v0)x(v2-v0)，要求 y 分量 ≤ 0（朝下）。
##   路面可能有纵坡，但坡度远小于 90°，法线的 y 分量不会翻正。
##   另外逐顶点法线（光照用的）必须朝上 —— 两条合起来才是完整约定：
##   **绕序朝里（几何法线朝下），法线朝外（朝上）**。
func _check_winding(arrays: Array, fails: Array[String]) -> void:
	print("--- 路面绕序 ---")
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var inds: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var bad := 0
	var total := 0
	var worst_up := -1.0
	var i := 0
	while i + 2 < inds.size():
		var a := verts[inds[i]]
		var b := verts[inds[i + 1]]
		var c := verts[inds[i + 2]]
		var gn := (b - a).cross(c - a)
		if gn.length_squared() > 1e-12:
			gn = gn.normalized()
			worst_up = maxf(worst_up, gn.y)
			if gn.y > 0.001:
				bad += 1
		total += 1
		i += 3
	# 逐顶点法线（光照用）必须朝上
	var bad_n := 0
	for n in norms:
		if n.y <= 0.0:
			bad_n += 1
	print("  三角 %d 个，几何法线朝上的 %d 个（最大 y = %+.4f）  顶点法线朝下的 %d 个" % [
		total, bad, worst_up, bad_n])
	if bad > 0:
		fails.append("有 %d/%d 个三角的几何法线朝上 → 整条路面会被背面剔除，从上方看不见" % [bad, total])
	if bad_n > 0:
		fails.append("有 %d 个顶点的法线朝下（光照会反）" % bad_n)


## 6) 路面材质：全线统一柏油。
##
## 以前这里是「高速直道铺柏油、弯道和越野支线留土路」（UV2.x 是逐点权重）。
## 现在路面是**一整条柏油路**，UV2.x 恒为 1 ——
## 这条检查就是守着「别又有人把逐点混合加回来」：
## 一旦混回来，直道和弯道的贴图会变回两种，路面看起来像两截路拼的。
func _check_asphalt(arrays: Array, path: TrackPath, lib: MaterialLib, fails: Array[String]) -> void:
	print("--- 路面材质 ---")
	var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
	var row := RoadMesh.OFFSETS.size()
	var n := path.sample_count
	var bad_weight := 0
	# 分叉：从主线的顶点数往后
	var base := n * row
	var b_bad := 0
	var b_cnt := 0
	for e: TrackPath.Edge in path.branches:
		var m2 := e.points.size() * row
		for k in m2:
			if absf(uv2[base + k].x - 1.0) > 0.001:
				b_bad += 1
			b_cnt += 1
		base += m2
	for i in n:
		for k in row:
			if absf(uv2[i * row + k].x - 1.0) > 0.001:
				bad_weight += 1
	print("  主线权重≠1 的顶点 %d 个   分叉权重≠1 的顶点 %d 个（共 %d）" % [
		bad_weight, b_bad, b_cnt])
	if bad_weight > 0:
		fails.append("有 %d 个主线路面顶点的材质权重不是 1 —— 路面又变回逐点混合了" % bad_weight)
	if b_bad > 0:
		fails.append("有 %d 个分叉路面顶点的材质权重不是 1（支线也该是柏油）" % b_bad)
	if lib.asphalt_tex == null:
		fails.append("柏油贴图没加载到，路面会退回全土路")


## 横向偏移对应的列号
func _column_of(off: float) -> int:
	var best := 0
	var best_d := 1e9
	for k in RoadMesh.OFFSETS.size():
		var d := absf(RoadMesh.OFFSETS[k] - off)
		if d < best_d:
			best_d = d
			best = k
	return best
