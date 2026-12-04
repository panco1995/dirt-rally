class_name WorldGen
extends RefCounted
## 世界生成：地形网格 / 高度场碰撞 / 赛道带 / 小地图贴图，全部代码生成。

const ROAD_HALF_WIDTH := 4.0      ## 路面平直区半宽
const ROAD_FEATHER := 15.0        ## 平直区向外过渡到自然地形的距离
const DIRT_TILE_SCALE := 0.12     ## 路面泥土贴图每米重复的块数（越大纹理越碎）
const SAND_TILE_SCALE := 0.08     ## 沙地贴图每米重复的块数

## 高度场盒式模糊：只用于计算法线，让着色平滑（碰撞面仍用原始高度）
static func _blur_heights(heights: PackedFloat32Array, res: int, radius: int) -> PackedFloat32Array:
	var out := heights.duplicate()
	for _pass in 2:
		var tmp := out.duplicate()
		for j in res:
			for i in res:
				var sum := 0.0
				var cnt := 0
				for dj in range(-radius, radius + 1):
					for di in range(-radius, radius + 1):
						var jj := clampi(j + dj, 0, res - 1)
						var ii := clampi(i + di, 0, res - 1)
						sum += out[jj * res + ii]
						cnt += 1
				tmp[j * res + i] = sum / float(cnt)
		out = tmp
	return out

## 某点的最终地形高度（含赛道压平），供外部查询
static func height_at(field: TerrainField, path: TrackPath, x: float, z: float) -> float:
	return _height_at(field, path, x, z)

## 用射线取「真实碰撞面」的高度。
##
## 为什么不能直接用 sample_height()：那张高度网格只是角点采样，
## Jolt 的高度场碰撞面是逐格三角化的，网格双线性插值在斜坡和台阶处
## 会比真实面低几厘米到二十几厘米。车按那个高度放下去就是「出生即陷进地里」，
## 悬架压死、车身侧倾、底盘角插进路面 —— 满油门甚至 6000 N 直接推力都推不动。
static func ground_y_ray(space: PhysicsDirectSpaceState3D, x: float, z: float,
		exclude: Array[RID] = []) -> float:
	if space == null:
		return NAN
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(x, 80.0, z), Vector3(x, -80.0, z))
	# 必须排除车辆自己：射线会先打到车顶，量到的就不是地面了
	q.exclude = exclude
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return NAN
	return float(hit["position"].y)

## 放置车辆用的地面高度：优先用射线取真实碰撞面，射线不可用时退回网格插值
static func place_height(space: PhysicsDirectSpaceState3D, heights: PackedFloat32Array,
		res: int, world_size: float, x: float, z: float, exclude: Array[RID] = []) -> float:
	var y := ground_y_ray(space, x, z, exclude)
	if is_nan(y):
		y = sample_height(heights, res, world_size, x, z)
	return y

## 单点高度：自然地形 + 赛道压平
static func _height_at(field: TerrainField, path: TrackPath, x: float, z: float) -> float:
	var base := field.base_height(x, z)
	path.nearest(x, z)
	var d := path.last_dist
	if d > ROAD_FEATHER:
		return base
	# 路面高度用「折线精确投影 + 沿线插值」，不是最近采样点的离散高度。
	# 否则有纵坡的路段上，横向偏移会让最近采样点跳索引，路面出现台阶，
	# 底盘前下角会插进路面把车钉死（详见 TrackPath.flat_height 的注释）。
	# 分叉口那一段还要把两条路的路面高度混起来（详见 flat_height_blended）。
	path.project()
	var flat := path.flat_height_blended()
	if d <= ROAD_HALF_WIDTH:
		return flat
	var t := (d - ROAD_HALF_WIDTH) / (ROAD_FEATHER - ROAD_HALF_WIDTH)
	t = t * t * (3.0 - 2.0 * t)
	# 注意方向：t=0 是赛道边缘（= flat），t=1 是过渡带末端（= base）。
	# 写成 lerpf(base, flat, t) 会在路边留下 1 米多高的垂直悬崖，车会卡死在坎上。
	return lerpf(flat, base, t)

## 顶点色：只做明暗/色偏微调，主色交给沙地贴图
static func _vertex_color(h: float, road_dist: float) -> Color:
	var t := clampf((h + 12.0) / 46.0, 0.0, 1.0)
	var low := Color(0.98, 0.92, 0.84)
	var high := Color(0.80, 0.82, 0.90)
	return low.lerp(high, t * t)

## 打包一个面的顶点数组
static func _surface_arrays(verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, cols: PackedColorArray, uv2: PackedVector2Array, idx: PackedInt32Array) -> Array:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_INDEX] = idx
	return arrays

## 主入口：返回 {mesh, shape, heights, res, world_size, minimap}
static func build_terrain(field: TerrainField, path: TrackPath, lib: MaterialLib, world_size: float) -> Dictionary:
	var half := world_size * 0.5
	var res := int(world_size) + 1

	# --- 1) 高度场（1 米精度）+ 赛道空间 UV，一次查完 ---
	#
	# 每个顶点都要问一次「离赛道多远、在赛道的哪个位置」。高度场和 UV 用的是同一份答案，
	# 所以合成一遍：先 nearest_full() 定位，再 project() 精确投影，路面高度直接取
	# last_flat_y。分开两遍算等于每个顶点多查一次哈希、多做一次折线投影 ——
	# 地图放大到 480 m 后这一段是地形生成的大头。
	var heights := PackedFloat32Array()
	var road_d := PackedFloat32Array()
	var road_lat := PackedFloat32Array()
	var road_arc := PackedFloat32Array()
	var road_n := PackedVector3Array()
	heights.resize(res * res)
	road_d.resize(res * res)
	road_lat.resize(res * res)
	road_arc.resize(res * res)
	road_n.resize(res * res)
	for j in res:
		var z := -half + float(j)
		for i in res:
			var k := j * res + i
			var x := -half + float(i)
			var base := field.base_height(x, z)
			# 赛道空间 UV 要给每个顶点都算出来，而离赛道很远的点
			# nearest() 的 3×3 哈希邻域查不到，必须扩圈兜底，
			# 否则这些顶点的 UV 退化成一个点，贴图被拉成大块条纹。
			path.nearest_full(x, z)
			var d := path.last_dist
			var flat := base
			if path.last_local >= 0:
				# 精确折线投影：路面高度 + 横向偏移 + 沿赛道里程
				path.project()
				# 分叉口那一段要把两条路的路面高度混起来，否则岔口处会有台阶
				flat = path.flat_height_blended()
				road_lat[k] = path.last_lateral
				road_arc[k] = path.last_arc
				road_n[k] = path.last_normal()
			road_d[k] = d
			if d <= ROAD_HALF_WIDTH:
				heights[k] = flat
			elif d < ROAD_FEATHER:
				var t := (d - ROAD_HALF_WIDTH) / (ROAD_FEATHER - ROAD_HALF_WIDTH)
				t = t * t * (3.0 - 2.0 * t)
				# 注意方向：t=0 是赛道边缘（= flat），t=1 是过渡带末端（= base）。
				# 写成 lerpf(base, flat, t) 会在路边留下 1 米多高的垂直悬崖，车会卡死在坎上。
				heights[k] = lerpf(flat, base, t)
			else:
				heights[k] = base

	# --- 2) 顶点数据（法线用平滑后的高度场，避免 1 米尺度的陡面产生硬边高光条纹）---
	var smooth := _blur_heights(heights, res, 2)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var uv2 := PackedVector2Array()
	var idx := PackedInt32Array()
	verts.resize(res * res)
	norms.resize(res * res)
	uvs.resize(res * res)
	cols.resize(res * res)
	uv2.resize(res * res)
	var inv_len := 1.0 / maxf(path.total_length, 0.001)
	for j in res:
		for i in res:
			var k := j * res + i
			var x := -half + float(i)
			var z := -half + float(j)
			var h := heights[k]
			var d := road_d[k]
			verts[k] = Vector3(x, h, z)
			# UV2.x = 到赛道的距离，交给 shader 在沙地/泥土之间平滑过渡
			cols[k] = _vertex_color(h, d)
			# 路面泥土贴图用「赛道空间 UV」：
			#   UV.x         = 横向偏移（米，带符号）
			#   (UV.y,UV2.y) = 沿赛道里程的单位圆编码 (cos, sin)
			# 里程存成 (cos, sin) 而不是直接存米数，是因为闭合赛道在起点/终点处
			# 里程会从 L 跳回 0：直接存米数的话，那一格插值会把贴图来回刷一遍；
			# 存成单位圆之后插值走的是「短弧」，接缝自然消失。
			var ang := TAU * road_arc[k] * inv_len
			uvs[k] = Vector2(road_lat[k], cos(ang))
			uv2[k] = Vector2(d, sin(ang))
			# 法线：路面区用「理想路面法线」，其余用模糊高度场的法线。
			# 赛道横截面被压平成一个平面（d <= ROAD_HALF_WIDTH 直接取 flat），
			# 但模糊高度场的法线会把路肩起伏带进路面，
			# 让路面明暗随位置乱跳（实测离中线 2.5 m 处横向倾角极差 3.8°）。
			var n_terrain := Vector3(
				smooth[j * res + maxi(i - 1, 0)] - smooth[j * res + mini(i + 1, res - 1)],
				2.0,
				smooth[maxi(j - 1, 0) * res + i] - smooth[mini(j + 1, res - 1) * res + i]).normalized()
			var n_ideal := road_n[k]
			if n_ideal.length_squared() < 0.5:
				n_ideal = Vector3.UP
			# 在路面边缘把理想法线平滑过渡回地形法线，避免硬接缝
			var w_road := 1.0 - smoothstep(ROAD_HALF_WIDTH, ROAD_HALF_WIDTH + 2.5, d)
			norms[k] = n_terrain.slerp(n_ideal, w_road).normalized()

	for j in res - 1:
		for i in res - 1:
			var a := j * res + i
			var b := a + 1
			var c := a + res + 1
			var e := a + res
			# 绕序必须是：法线 (v1-v0)x(v2-v0) 背对相机（朝下），
			# 否则 Godot 的顺时针正面剔除会把整片地形剔掉，从上方只能看到天空。
			idx.append(a)
			idx.append(b)
			idx.append(c)
			idx.append(a)
			idx.append(c)
			idx.append(e)

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _surface_arrays(verts, norms, uvs, cols, uv2, idx))
	mesh.surface_set_material(0, lib.terrain_mat)

	# 泥土与沙地贴图沿赛道平铺：让赛道一圈正好是整数块贴图，
	# 这样首尾两端的贴图能严丝合缝对上（否则闭合处会有一道错位的接缝）。
	var len_m := maxf(path.total_length, 0.001)
	var dirt_tiles := maxi(1, roundi(len_m * DIRT_TILE_SCALE))
	var sand_tiles := maxi(1, roundi(len_m * SAND_TILE_SCALE))
	lib.terrain_mat.set_shader_parameter("dirt_scale", float(dirt_tiles) / len_m)
	lib.terrain_mat.set_shader_parameter("sand_scale", float(sand_tiles) / len_m)
	lib.terrain_mat.set_shader_parameter("track_length", path.total_length)

	# --- 3) 物理碰撞：高度场（Jolt 对高度场的查询远快于三角网格）---
	var shape := HeightMapShape3D.new()
	shape.map_width = res
	shape.map_depth = res
	shape.map_data = heights

	return {
		"mesh": mesh,
		"shape": shape,
		"heights": heights,
		"res": res,
		"world_size": world_size,
		"half": half,
		"minimap": _build_minimap(heights, res, path, world_size),
	}

## 从高度场采样高度（世界坐标）
static func sample_height(heights: PackedFloat32Array, res: int, world_size: float, x: float, z: float) -> float:
	var half := world_size * 0.5
	var fi := clampf(x + half, 0.0, float(res - 1))
	var fj := clampf(z + half, 0.0, float(res - 1))
	var i := int(fi)
	var j := int(fj)
	var i2 := mini(i + 1, res - 1)
	var j2 := mini(j + 1, res - 1)
	var tx := fi - float(i)
	var tz := fj - float(j)
	var h00 := heights[j * res + i]
	var h10 := heights[j * res + i2]
	var h01 := heights[j2 * res + i]
	var h11 := heights[j2 * res + i2]
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), tz)

## 小地图贴图：由高度场着色，叠加赛道
static func _build_minimap(heights: PackedFloat32Array, res: int, path: TrackPath, world_size: float) -> ImageTexture:
	var size := 192
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	var half := world_size * 0.5
	for py in size:
		for px in size:
			var wx := (float(px) / float(size) * world_size) - half
			var wz := (float(py) / float(size) * world_size) - half
			var h := sample_height(heights, res, world_size, wx, wz)
			var t := clampf((h + 12.0) / 46.0, 0.0, 1.0)
			var col := Color(0.42, 0.36, 0.26).lerp(Color(0.86, 0.78, 0.60), t)
			img.set_pixel(px, py, col)
	# 赛道：主线 + 每条分叉（分叉画得细一点，方便和主线区分）
	var scale := float(size) / world_size
	for b in path.edge_count():
		var pts := path.edge_points(b)
		var w := 2 if b == 0 else 1
		for i in pts.size():
			var p := pts[i]
			var cx := int((p.x + half) * scale)
			var cy := int((p.z + half) * scale)
			for dy in range(-w, w + 1):
				for dx in range(-w, w + 1):
					var qx := cx + dx
					var qy := cy + dy
					if qx < 0 or qy < 0 or qx >= size or qy >= size:
						continue
					if absi(dx) + absi(dy) > 3:
						continue
					img.set_pixel(qx, qy, Color(0.30, 0.21, 0.13))
	return ImageTexture.create_from_image(img)
