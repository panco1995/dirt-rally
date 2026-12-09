class_name RoadMesh
extends RefCounted
## 路面：沿 TrackPath 生成的独立 ribbon 网格。
##
## 为什么不跟地形合成一张网格：
##   Terrain3D 的 clipmap 网格是 GPU 生成的，拿不到自定义顶点 UV。
##   而路面的贴图必须用「**赛道空间 UV**」（沿赛道里程 + 横向偏移）——
##   沿世界坐标投影的话，赛道一拐弯纹理就相对车身拧动，
##   视觉上就是「材质随位置变化」（这是本项目明确要避免的）。
##   所以路面单独一张 ribbon，UV 自己算。
##
## 高度怎么定：
##   顶点高度直接取**地形高度场**的采样值 —— 也就是碰撞面的高度。
##   这样路面跟地形严格平行，不会出现「视觉在地面下、碰撞在上面」的错位，
##   也不会在弯道处穿插。代价是路面精度跟地形一样是 1 m ——
##   这跟改造前（路面就是地形网格的一部分）完全一致，不是退步。
##
## 抬升：路面区整体抬 LIFT，避免跟地形网格 z-fighting；
##   抬升量往路肩方向衰减到 0，所以路缘是一道 5 cm 的微凸，不是台阶。

## 路面平直区半宽（跟 WorldGen.ROAD_HALF_WIDTH 一致）
const HALF_WIDTH := 4.0
## 路肩带宽度（米）：从路面边缘往外
const SHOULDER := 3.0
## 路面抬升（米）
const LIFT := 0.05

## 横向顶点位置（米，带符号）：路面边缘、路肩中点、路肩外沿
const OFFSETS := [-7.0, -5.5, -4.0, 0.0, 4.0, 5.5, 7.0]

## ── 路面材质混合：高速段柏油，弯道与越野支线留土路 ──
##
## 权重在 **TrackPath** 里算（见 TrackPath._surface_mask / ASPHALT_R_*）：
## 判据是**平面曲率半径**（弯道半径）——
##   半径大 = 几乎不拐 = 高速直道 → 铺柏油
##   半径小 = 急弯 → 留土路（柏油弯道抓地反而不如土路）
## NFS6 那种「高速环线 + 越野支线」的结构就是这么来的：
##   主线的长直道是柏油高速路，弯道和岔出去的近道是土路。
##
## ⚠️ 权重存在 TrackPath.surface_mask 里，**不是这里算的** ——
##   轮胎插值摩擦系数也要用它（TrackPath.surface_weight_at），
##   两边共用一份才不会出现「看着是柏油、踩着是土路」。


## 生成路面网格。
##
## 返回 {"mesh": ArrayMesh, "material": ShaderMaterial}
static func build(path: TrackPath, heights: PackedFloat32Array, res: int,
		world_size: float, lib: MaterialLib) -> Dictionary:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var idx := PackedInt32Array()

	# --- 主线 ---
	var n := path.sample_count
	if n >= 2:
		# 柏油权重直接用 TrackPath 算好的那份（轮胎插值摩擦也用它）
		var main_mask := path.surface_mask
		_append_edge(path, path.total_length, 0.0, path.points, path.grade_profile,
			true, main_mask, heights, res, world_size, verts, norms, uvs, uv2, idx)

	# --- 分叉 ---
	#
	# 分叉的里程要**接上主线**：岔出点的主线里程 + 分叉内累计弧长。
	# 不接上的话，岔口两侧的路面贴图会错开一大截（看着像两条路拼的）。
	#
	# ⚠️ 但「里程推进的速率」必须用**分叉自己的长度**，不能用主线全长：
	#   分叉长 200 m、里程却按主线 1000 m 推进 → 贴图被拉长 5 倍。
	#   分母（把里程换算成单位圆角度的那个总长）则全局统一用主线全长，
	#   这样分叉和主线的贴图密度一致，岔口处才对得上。
	for e: TrackPath.Edge in path.branches:
		if e.points.size() < 2:
			continue
		var base_arc := path.total_length * float(e.from_idx) / float(maxi(n, 1))
		var blen := e.length if e.length > 0.0 else _poly_length(e.points)
		# 分叉是抄近道的**越野支线**，全程土路。
		#
		# ⚠️ 不能按分叉自己的半径算：岔路是一段弦，两端的曲率算出来是 0
		# （半径无穷大）→ 按半径算会得到满权重的柏油，
		# 于是「切弯近道」反而变成一条柏油路，跟越野支线的设定相反。
		# 轮胎那边也一样（TrackPath.surface_weight_at 对分叉直接返回 0）。
		var bm := PackedFloat32Array()
		bm.resize(e.points.size())
		bm.fill(0.0)
		_append_edge(path, blen, base_arc, e.points, e.grade,
			false, bm, heights, res, world_size, verts, norms, uvs, uv2, idx)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_INDEX] = idx
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var mat := lib.road_mat
	# 路面贴图沿赛道平铺：让赛道一圈正好是整数块贴图，
	# 这样首尾两端的贴图能严丝合缝对上（否则闭合处会有一道错位的接缝）。
	# 每米重复多少块由群系决定（沙地 / 红岩 / 雪 / 草的颗粒大小不一样）。
	var len_m := maxf(path.total_length, 0.001)
	var road_scale := float(lib.theme.get("road_scale", 0.12))
	var road_tiles := maxi(1, roundi(len_m * road_scale))
	mat.set_shader_parameter("road_scale", float(road_tiles) / len_m)
	mat.set_shader_parameter("track_length", path.total_length)
	mesh.surface_set_material(0, mat)
	return {"mesh": mesh, "material": mat}


## 追加一条边的 ribbon。closed = 主线首尾相接。
##
## arc_len = 这条边**自己的**长度（里程推进的速率；分叉要用分叉自己的长度）
## arc0   = 这条边起点的全局里程（分叉 = 岔出点的主线里程）
## mask   = 每个采样点的柏油权重（0 = 土路，1 = 柏油），见 TrackPath.surface_mask
static func _append_edge(path: TrackPath, arc_len: float, arc0: float,
		pts: PackedVector3Array,
		grade: PackedFloat32Array, closed: bool, mask: PackedFloat32Array,
		heights: PackedFloat32Array, res: int, world_size: float,
		verts: PackedVector3Array, norms: PackedVector3Array,
		uvs: PackedVector2Array, uv2: PackedVector2Array,
		idx: PackedInt32Array) -> void:
	var cnt := pts.size()
	if cnt < 2:
		return
	var row := OFFSETS.size()
	# ⚠️ 必须是**顶点偏移**，不是行号：
	#   verts.size() 是顶点数，除以 row 得到的是「第几条边」，
	#   当成顶点偏移用会让分叉的三角形指到主线中间的顶点上
	#   （症状是分叉一带出现一堆乱三角、主线中段路面消失）。
	var base_idx := verts.size()
	# 里程换算成单位圆角度的分母：全局统一用主线全长，
	# 保证主线和分叉的贴图密度一致、岔口处对得上。
	var denom := maxf(path.total_length, 0.001)

	for i in cnt:
		var p := pts[i]
		# 前进方向（XZ 平面）→ 水平右向量
		var tan_v := _tangent(pts, closed, i)
		var right := Vector3(tan_v.z, 0.0, -tan_v.x)
		if right.length_squared() < 1e-6:
			right = Vector3.RIGHT
		else:
			right = right.normalized()
		# 路面法线（带纵坡）
		var nrm := _normal_of(pts, grade, closed, i)
		# 沿赛道的里程 → 单位圆编码（闭合处不跳变）
		var arc := arc0 + arc_len * float(i) / float(cnt)
		var ang := TAU * arc / denom
		var cs := cos(ang)
		var sn := sin(ang)
		var tarmac := mask[i] if i < mask.size() else 0.0
		for k in row:
			var off: float = OFFSETS[k]
			var wp := p + right * off
			# 高度 = 地形高度（碰撞面的高度）+ 路面抬升
			var h := WorldGen.sample_height(heights, res, world_size, wp.x, wp.z)
			var ao := absf(off)
			# 抬升往路肩方向衰减到 0
			var w := 1.0 - smoothstep(HALF_WIDTH - 0.6, HALF_WIDTH, ao)
			h += LIFT * w
			verts.append(Vector3(wp.x, h, wp.z))
			norms.append(nrm)
			# 赛道空间 UV：
			#   UV.x         = 横向偏移（米，带符号）
			#   (UV.y,UV2.y) = 沿赛道里程的单位圆编码
			#   UV2.x        = 柏油权重（0 = 土路，1 = 柏油）
			uvs.append(Vector2(off, cs))
			uv2.append(Vector2(tarmac, sn))

	# 索引：相邻两行连三角带
	#
	# ⚠️ 绕序必须是「几何法线朝下」：
	#   Godot 的正面是**顺时针** —— 从正面看绕序为顺时针的三角形才算正面，
	#   等价说法：几何法线 (v1-v0)x(v2-v0) 指向**背面**（背对相机）时才是正面。
	#   路面是从上往下看的，几何法线必须朝下才对；从下往上看会整个消失。
	#   （与 WorldGen 手搓地形的绕序约定一致，见 world_gen.gd 的 idx.append 处注释。）
	var rows := cnt if closed else cnt - 1
	for i in rows:
		var r0 := base_idx + i * row
		var r1 := base_idx + ((i + 1) % cnt) * row
		for k in row - 1:
			idx.append(r0 + k)
			idx.append(r1 + k + 1)
			idx.append(r1 + k)
			idx.append(r0 + k)
			idx.append(r0 + k + 1)
			idx.append(r1 + k + 1)


static func _poly_length(pts: PackedVector3Array) -> float:
	var total := 0.0
	for i in pts.size() - 1:
		total += pts[i].distance_to(pts[i + 1])
	return total


static func _tangent(pts: PackedVector3Array, closed: bool, i: int) -> Vector3:
	var a := 0
	var b := 0
	if closed:
		a = (i - 1 + pts.size()) % pts.size()
		b = (i + 1) % pts.size()
	else:
		a = maxi(i - 1, 0)
		b = mini(i + 1, pts.size() - 1)
	var t := pts[b] - pts[a]
	t.y = 0.0
	if t.length_squared() < 1e-8:
		return Vector3.FORWARD
	return t.normalized()


static func _normal_of(pts: PackedVector3Array, _grade: PackedFloat32Array,
		closed: bool, i: int) -> Vector3:
	# 路面法线 = 前进方向带上纵坡，再跟水平右向量叉乘
	var a := 0
	var b := 0
	if closed:
		a = (i - 1 + pts.size()) % pts.size()
		b = (i + 1) % pts.size()
	else:
		a = maxi(i - 1, 0)
		b = mini(i + 1, pts.size() - 1)
	var t := pts[b] - pts[a]
	if t.length_squared() < 1e-8:
		return Vector3.UP
	t = t.normalized()
	var right := Vector3(t.z, 0.0, -t.x).normalized()
	var n := right.cross(t).normalized()
	if n.y < 0.0:
		n = -n
	return n
