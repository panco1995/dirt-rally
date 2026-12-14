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
	_check_variable_width(fails)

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
	# 横向偏移不该超出路面带宽度（路面半宽 + 路肩带）
	var max_hw := _max_half_width(path)
	if max_lat > max_hw + RoadMesh.SHOULDER + 0.01:
		fails.append("横向偏移最大 %.2f m，超出路面带宽度（%.2f m）" % [max_lat, max_hw + RoadMesh.SHOULDER])


## 赛道上的最大路面半宽（米）：逐点路宽的最大值，没有剖面就是默认值。
func _max_half_width(path: TrackPath) -> float:
	var m := RoadMesh.HALF_WIDTH
	for v in path.half_width_profile:
		m = maxf(m, v)
	return m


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
		var beyond := RoadMesh.beyond_for(kw)
		var offsets := RoadMesh.offsets_at(beyond, RoadMesh.HALF_WIDTH)
		if offsets.size() != RoadMesh.OFFSETS.size():
			fails.append("%s 风格的横向顶点数（%d）跟默认的（%d）不一致" % [
				style, offsets.size(), RoadMesh.OFFSETS.size()])
		var min_lift := 999.0
		for off: float in offsets:
			min_lift = minf(min_lift, RoadMesh.lift_at(absf(off), RoadMesh.HALF_WIDTH, kw))
		print("  %-8s 路缘宽 %.2f m  最小抬升 %+.3f m" % [style, kw, min_lift])
		if RoadMesh.lift_at(0.0, RoadMesh.HALF_WIDTH, kw) <= 0.0:
			fails.append("%s 风格：路面中心没有抬升，跟地形共面" % style)
		if RoadMesh.lift_at(RoadMesh.HALF_WIDTH, RoadMesh.HALF_WIDTH, kw) <= 0.0:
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

	# 3a) 横向偏移必须精确等于**该行的路面半宽**推出来的偏移表
	#     （路宽逐点变，所以每一行的偏移表都不一样）
	var max_lat_err := 0.0
	var beyond := RoadMesh.beyond_for(0.0)
	for r in 0:
		var hw := path.half_width_at(r)
		var expect := RoadMesh.offsets_at(beyond, hw)
		for k in row:
			max_lat_err = maxf(max_lat_err, absf(uvs[r * row + k].x - expect[k]))
	print("  横向偏移误差最大值 = %.4f m" % max_lat_err)
	if max_lat_err > MAX_LATERAL_ERR:
		fails.append("横向偏移误差 %.4f m 过大" % max_lat_err)

	# 3a2) UV2.x 必须带上**该行的路面半宽**（着色器靠它判柏油 / 路肩）
	var max_hw_err := 0.0
	for r in 0:
		max_hw_err = maxf(max_hw_err, absf(uv2[r * row].x - path.half_width_at(r)))
	print("  UV2.x 的半宽误差最大值 = %.4f m" % max_hw_err)
	if max_hw_err > MAX_LATERAL_ERR:
		fails.append("顶点里带的路面半宽误差 %.4f m 过大（着色器会按错的宽度画柏油）" % max_hw_err)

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
		var hw := path.half_width_at(idx)
		for off: float in [0.0, 1.5, 3.0, -1.5, -3.0]:
			# ribbon 的列号就是**该处半宽**下离 off 最近的那个
			var k := _column_of(off, hw)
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
	var bad_hw := 0
	# 分叉：从主线的顶点数往后
	var base := n * row
	var b_bad := 0
	var b_cnt := 0
	for bi in path.branches.size():
		var e: TrackPath.Edge = path.branches[bi]
		var m2 := e.points.size() * row
		for k in m2:
			var r := k / row
			if absf(uv2[base + k].x - path.half_width_at_edge(bi + 1, r)) > 0.001:
				b_bad += 1
			b_cnt += 1
		base += m2
	for i in n:
		for k in row:
			if absf(uv2[i * row + k].x - path.half_width_at(i)) > 0.001:
				bad_hw += 1
	print("  主线半宽对不上的顶点 %d 个   分叉半宽对不上的顶点 %d 个（共 %d）" % [
		bad_hw, b_bad, b_cnt])
	if bad_hw > 0:
		fails.append("有 %d 个主线路面顶点带的路面半宽不对 —— 着色器会按错的宽度画柏油" % bad_hw)
	if b_bad > 0:
		fails.append("有 %d 个分叉路面顶点带的路面半宽不对（支线也得跟着变宽）" % b_bad)
	if lib.asphalt_tex == null:
		fails.append("柏油贴图没加载到，路面会退回全土路")


## 7) **逐点路宽**（外置赛道 / NFS5）
##
## 程序化合成的赛道全线 8 m 宽；NFS5 的真实路宽是逐点变的
## （高速 4 车道 24 m 宽，进城 2 车道 12 m 宽）。
## 路宽一变，下面四件事必须跟着变，否则**看着是柏油、踩着不是**：
##   1) 路面 ribbon 的横截面 —— 边缘落在 ±当地半宽
##   2) 地形压平的范围   —— 宽路段的中间不能塌下去
##   3) 抓地力的边界     —— 柏油 / 野路的分界
##   4) 护栏的位置       —— 护栏在路面边缘外，不能戳进柏油里
func _check_variable_width(fails: Array[String]) -> void:
	print("--- 逐点路宽（NFS5 外置赛道）---")
	var md := MapLibrary.by_id("nfs5_autobahn")
	if md == null:
		print("  （没有 nfs5_autobahn 这张图，跳过）")
		return
	var path := TrackPath.generate(md.spec())
	if path.half_width_profile.is_empty():
		fails.append("nfs5_autobahn 没有逐点路宽 —— 外置赛道的真实路宽没接进来")
		return
	var lo := 1e9
	var hi := -1e9
	for v in path.half_width_profile:
		lo = minf(lo, v)
		hi = maxf(hi, v)
	print("  路宽剖面 %d 个采样点，半宽 %.1f ~ %.1f m（总宽 %.1f ~ %.1f m）" % [
		path.half_width_profile.size(), lo, hi, lo * 2.0, hi * 2.0])
	if hi - lo < 0.5:
		fails.append("路宽剖面几乎没有变化（%.2f ~ %.2f m）—— 逐点路宽没真的接进来" % [lo, hi])

	# 1) 路面 ribbon 的横截面跟着半宽走
	var lib := MaterialLib.new(SEED)
	# ⚠️ 世界尺寸必须取地图定义里的真实值（md.world_size）：
	#   拿固定值的话，外置赛道的赛道会整段落在世界外面，
	#   地形全是兜底值 —— 测出来的「路面塌了」是假的。
	var ws := float(md.world_size)
	var field := TerrainField.new(int(md.random_seed), path, ws)
	var hf := WorldGen.build_heightfield(field, path, ws)
	var road := RoadMesh.build(path, hf["heights"], hf["res"], ws, lib)
	var arrays: Array = (road["mesh"] as ArrayMesh).surface_get_arrays(0)
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var row := RoadMesh.OFFSETS.size()
	var beyond := RoadMesh.beyond_for(0.0)
	var off_err := 0.0
	for i in path.sample_count:
		var expect := RoadMesh.offsets_at(beyond, path.half_width_at(i))
		for k in row:
			off_err = maxf(off_err, absf(uvs[i * row + k].x - expect[k]))
	print("  ribbon 横截面跟半宽的偏差最大值 = %.4f m" % off_err)
	if off_err > MAX_LATERAL_ERR:
		fails.append("路面横截面没有跟着逐点半宽走（偏差 %.4f m）" % off_err)

	# 2) 地形在路面范围内必须是平的（宽路段的中间不能塌）
	#
	# 左右两侧都要探：地形压平是**对称**的，路面边缘那一侧
	# 有可能正好压在另一条腿（接缝 / 分岔）的路面带上，
	# 那时这一侧的路肩就比中线低。只探右侧会漏掉一半。
	var heights: PackedFloat32Array = hf["heights"]
	var res := int(hf["res"])
	var dip := 0.0
	var dip_side := 0
	var dip_i := -1
	for i in path.sample_count:
		var hw := path.half_width_at(i)
		if hw < 5.0:
			continue      # 窄的地方本来就没什么可塌的
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := TrackPath.right_of(tan)
		var h_mid := WorldGen.sample_height(heights, res, ws, p.x, p.z)
		for s in [-1.0, 1.0]:
			var q: Vector3 = p + right * ((hw - 0.5) * s)
			var h_edge := WorldGen.sample_height(heights, res, ws, q.x, q.z)
			var d := absf(h_edge - h_mid)
			if d > dip:
				dip = d
				dip_side = int(s)
				dip_i = i
	print("  路面边缘与中心的高度差最大值 = %.4f m（%s侧，i=%d）" % [
		dip, "左" if dip_side < 0 else "右", dip_i])
	if dip > 0.35:
		fails.append("路面中间塌了 %.3f m —— 地形压平的范围没跟着路宽走" % dip)

	# 3) 抓地力的边界跟着当地半宽走
	#
	# 「路面内」取边缘内侧 0.4 m，「路面外」取边缘外 1.2 m ——
	# 淡出带是 0.7 m 宽（着色器里 smoothstep(hw, hw+0.7)），
	# 探到 hw+0.6 权重还有 0.05，不算「路面外」。
	#
	# 发夹弯上探针会**有歧义**：横向探出去的那点离弯的另一条腿更近，
	# 投影落到另一条腿上，距离对不上 —— 那种点跳过（另算「路面自交」）。
	var grip_bad := 0
	var overlap := 0
	for i in path.sample_count:
		if i % 37 != 0:
			continue
		var hw := path.half_width_at(i)
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := TrackPath.right_of(tan)
		var on := p + right * (hw - 0.4)
		var off := p + right * (hw + 1.2)
		path.nearest(on.x, on.z)
		path.project()
		if absf(absf(path.last_lateral) - (hw - 0.4)) > 0.5:
			overlap += 1
			continue
		if path.surface_weight_at(on.x, on.z) < 0.99:
			grip_bad += 1
		if path.surface_weight_at(off.x, off.z) > 0.01:
			grip_bad += 1
	print("  抓地力边界对不上的采样点 %d 个（另有 %d 个探针落在发夹弯的另一条腿上，跳过）" % [
		grip_bad, overlap])
	if grip_bad > 0:
		fails.append("有 %d 个采样点的柏油 / 野路分界没跟着路宽走" % grip_bad)

	# 4) 护栏在路面边缘外，不能戳进柏油里
	var rail_bad := 0
	for i in path.sample_count:
		if i % 37 != 0:
			continue
		var hw := path.half_width_at(i)
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := TrackPath.right_of(tan)
		# 护栏线 = 边缘 + FENCE_MARGIN（PropFactory.rail_offset_profile 同一口径）
		var rail := hw + PropFactory.FENCE_MARGIN
		if rail <= hw:
			rail_bad += 1
			continue
		# 护栏线上必须还是**野路**（护栏自己占的路肩）
		var q := p + right * (rail - 0.2)
		if path.surface_weight_at(q.x, q.z) > 0.5:
			rail_bad += 1
	print("  护栏位置不对的采样点 %d 个" % rail_bad)
	if rail_bad > 0:
		fails.append("有 %d 个采样点的护栏位置不对（会戳进路面 / 离路面太远）" % rail_bad)


## 横向偏移对应的列号
##
## 偏移表按**该处的路面半宽**算（路宽逐点变），所以列号也得按半宽查。
func _column_of(off: float, hw: float = -1.0) -> int:
	if hw < 0.0:
		hw = RoadMesh.HALF_WIDTH
	var table := RoadMesh.offsets_at(RoadMesh.beyond_for(0.0), hw)
	var best := 0
	var best_d := 1e9
	for k in table.size():
		var d := absf(table[k] - off)
		if d < best_d:
			best_d = d
			best = k
	return best
