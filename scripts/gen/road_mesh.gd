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
## 抬升：路面区整体抬 LIFT，避免跟地形网格 z-fighting。
##
## ⚠️ 抬升**不能衰减到 0**：路面 ribbon 有一段跟地形网格**共面**，
##   共面就是深度打架 —— 地形网格赢的那一帧，柏油边缘会闪出地面的材质
##   （就是「两边的景色材质渗到赛道上」那个现象）。
##   所以抬升分成两种：
##     · 有路缘（护墙风格）：柏油到路缘**整段抬着**，永远压在地形之上；
##     · 没路缘（铁栅栏风格）：路肩从路面边缘一路**落回**地面高度，
##       外沿再往地形里沉 3 cm —— 交界是相交线，不是共面带。
##
## 路面平直区半宽 —— 唯一出处是 TrackPath.ROAD_HALF_WIDTH，
##   护栏位置（PropFactory.RAIL_OFFSET）也是从它推出来的，见那儿的注释。
const HALF_WIDTH := TrackPath.ROAD_HALF_WIDTH
## 路肩带宽度（米）：从路面边缘往外（只在没有路缘时用）
const SHOULDER := 3.0
## 路面抬升（米）
##
## 作用：让路面 ribbon 压在地形 clipmap **之上**。
## 路面和地形用的是同一张高度场，不抬就是共面 —— 共面就是深度打架，
## 地形赢的那一帧柏油边缘会闪出地面的材质。
##
## 为什么是 2 cm 而不是更大的数：轮胎贴的是**碰撞面**（地形高度），
## 而眼睛看的是**可见路面**（碰撞面 + LIFT）——
## 所以 LIFT 有多大，轮胎就陷进去多少。稳态陷 5 cm 是看得出来的（所以是 2 cm）。
##
## 2 cm 够不够：实测路面顶点高度与真实碰撞面的插值误差只有
## **−0.5 ~ +0.3 mm**（同一条赛道 81 个采样点，见 tools/test_landing.gd），
## 2 cm 是它的 40 倍余量 —— 路面恒压在地形之上，不会共面。
const LIFT := 0.02
## 混凝土路缘比路面再高多少（米）：路缘要是一块**凸起来的台**，
##   贴着路面走一段斜坡再走平，参考图里那种马路牙子。
const KERB_RISE := 0.06
## 路肩外沿往地形里沉多少（米）：不沉的话外沿跟地形共面，
##   那一条窄带上两边抢深度 —— 看着像「地面材质渗到路肩上」。
const EDGE_SINK := 0.03

## 横向顶点位置（米，带符号）：路面边缘、路肩中点、路肩外沿。
## 铁栅栏风格用这个（砂石路肩一直铺到 7 m，比护栏还远 1 m）。
## ⚠️ 这是**默认半宽下**的布局；实际用的偏移按每处的路面半宽缩放
##    （见 offsets_at），定义在下面那一处。
const OFFSETS := [-7.0, -5.5, -4.0, 0.0, 4.0, 5.5, 7.0]

## ── 路面材质：全线统一柏油 ──
##
## 以前是「高速段柏油、弯道与越野支线留土路」，权重按弯道半径算。
## 现在一条路就是一条普通柏油路 —— 视觉统一，抓地力也跟着统一
## （见 TrackPath.surface_weight_at：路面内柏油、路面外野地）。
##
## 路面标线（中线黄线 + 两侧白边线）由着色器按横向偏移画，
## 不需要额外贴图，也不需要在这里多铺几排顶点。


## 生成路面网格。
##
## kerb_width：柏油外多宽的一段是**混凝土路缘**（米），0 = 柏油直接接地面贴图。
## 护墙风格要它：柏油外先铺一段混凝土，地面的景色材质（沙 / 雪）从墙那边才开始，
## 不然地面材质会一直贴到柏油边上，看着像「渗到路面上」。
##
## 返回 {"mesh": ArrayMesh, "material": ShaderMaterial}
static func build(path: TrackPath, heights: PackedFloat32Array, res: int,
		world_size: float, lib: MaterialLib, kerb_width: float = 0.0) -> Dictionary:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var idx := PackedInt32Array()

	# 横向顶点表按有没有路缘选两套（列数一样，行内索引不用改）
	var beyond := beyond_for(kerb_width)

	# --- 主线 ---
	var n := path.sample_count
	if n >= 2:
		_append_edge(path, 0, path.total_length, 0.0, path.points, path.grade_profile,
			true, heights, res, world_size, verts, norms, uvs, uv2, idx, beyond, kerb_width)

	# --- 分叉 ---
	#
	# 分叉的里程要**接上主线**：岔出点的主线里程 + 分叉内累计弧长。
	# 不接上的话，岔口两侧的路面贴图会错开一大截（看着像两条路拼的）。
	#
	# ⚠️ 但「里程推进的速率」必须用**分叉自己的长度**，不能用主线全长：
	#   分叉长 200 m、里程却按主线 1000 m 推进 → 贴图被拉长 5 倍。
	#   分母（把里程换算成单位圆角度的那个总长）则全局统一用主线全长，
	#   这样分叉和主线的贴图密度一致，岔口处才对得上。
	for bi in path.branches.size():
		var e: TrackPath.Edge = path.branches[bi]
		if e.points.size() < 2:
			continue
		var base_arc := path.total_length * float(e.from_idx) / float(maxi(n, 1))
		var blen := e.length if e.length > 0.0 else _poly_length(e.points)
		_append_edge(path, bi + 1, blen, base_arc, e.points, e.grade,
			false, heights, res, world_size, verts, norms, uvs, uv2, idx, beyond, kerb_width)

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
	# 路宽由代码写进 shader：uniform 里的默认值只是兜底，
	# 忘了赋值的话着色器还在按 4.0 画，改了路宽也不会跟着变（静默出错）。
	mat.set_shader_parameter("road_half_width", HALF_WIDTH)
	# 混凝土路缘：宽度 > 0 才画（护墙风格）。颜色跟实体围墙同一份混凝土。
	mat.set_shader_parameter("kerb_width", kerb_width)
	mat.set_shader_parameter("kerb_color", lib.concrete_mat.albedo_color)
	mesh.surface_set_material(0, mat)
	return {"mesh": mesh, "material": mat}


## 横向顶点表（米，带符号）—— **默认半宽 HALF_WIDTH** 下的布局。
##
## 实际用的偏移按**每个采样点的路面半宽**缩放（见 offsets_at）：
## 外置赛道（NFS5）的路宽逐点变，4 车道 24 m 宽的路和 2 车道 12 m 宽的路
## 挨在一起，横截面必须跟着变。
##
## 布局本身（列数和列序）以文件头那份 OFFSETS 为准。

## 从**路面边缘**往外多远（米）：外沿 / 中点 / 边缘本身。
##
## 两套布局列数一样（3 个），行内索引不用改：
##   kerb_width = 0   铁栅栏风格：砂石路肩铺到边缘外 3 m
##   kerb_width > 0   护墙风格：混凝土路缘铺到边缘外 kerb_width
static func beyond_for(kerb_width: float) -> PackedFloat32Array:
	if kerb_width <= 0.0:
		return PackedFloat32Array([SHOULDER, SHOULDER * 0.5, 0.0])
	return PackedFloat32Array([kerb_width, minf(1.0, kerb_width * 0.5), 0.0])


## 某个路面半宽下的横向偏移表（米，带符号）：7 列。
##
## 路面边缘落在 ±half_width（柏油的边界），
## 外沿 = 边缘 + beyond[0]（路肩外沿 / 路缘外沿）。
static func offsets_at(beyond: PackedFloat32Array, half_width: float) -> PackedFloat32Array:
	return PackedFloat32Array([
		-(half_width + beyond[0]), -(half_width + beyond[1]), -half_width, 0.0,
		half_width, half_width + beyond[1], half_width + beyond[0]])


## 横向偏移表（默认半宽下）—— 保留给只关心「列数 / 列序」的地方。
static func offsets_for(kerb_width: float) -> PackedFloat32Array:
	return offsets_at(beyond_for(kerb_width), HALF_WIDTH)


## 某个横向偏移处的抬升量（米）。
##
## 三种情形：
##   路面内（|ao| ≤ 半宽）   恒定 LIFT：柏油整体抬 2 cm，压在地形之上
##   路缘（kerb_width > 0）   恒定 LIFT + KERB_RISE：整段路缘都压在地形之上
##   路肩（无路缘）           从 LIFT 一路落回地形高度，再往里沉 EDGE_SINK
##
## ⚠️ 中间那种「恒定抬升」是防 z-fighting 的关键：
##   路面跟地形共面时地形网格会赢，那一帧柏油边缘就闪出地面的材质。
##
## half_width = 这一处的路面半宽（逐点变）。
static func lift_at(ao: float, half_width: float, kerb_width: float) -> float:
	if ao <= half_width:
		return LIFT
	if kerb_width > 0.0:
		return LIFT + KERB_RISE
	# 路肩：从路面边缘落回地面，外沿再沉进地形一点，
	# 交界是一条**相交线**而不是共面带 —— 抢深度的事就不会发生。
	var fall := LIFT * (1.0 - smoothstep(half_width, half_width + SHOULDER, ao))
	var sink := EDGE_SINK * smoothstep(half_width + SHOULDER * 0.6,
		half_width + SHOULDER, ao)
	return fall - sink


## 某条边上第 i 个点的**路面半宽**（米）。
##
## 主线读自己的剖面（外置赛道的真实路宽逐点变）。
## 分叉没有自己的剖面 —— 按「岔出点 → 并回点」在主线的两个半宽之间插值。
static func _half_width_at(path: TrackPath, edge: int, i: int, cnt: int) -> float:
	return path.edge_profile_at(path.half_width_profile, edge, i, cnt, TrackPath.ROAD_HALF_WIDTH)


## 追加一条边的 ribbon。closed = 主线首尾相接。
##
## arc_len = 这条边**自己的**长度（里程推进的速率；分叉要用分叉自己的长度）
## arc0   = 这条边起点的全局里程（分叉 = 岔出点的主线里程）
static func _append_edge(path: TrackPath, edge: int, arc_len: float, arc0: float,
		pts: PackedVector3Array,
		grade: PackedFloat32Array, closed: bool,
		heights: PackedFloat32Array, res: int, world_size: float,
		verts: PackedVector3Array, norms: PackedVector3Array,
		uvs: PackedVector2Array, uv2: PackedVector2Array,
		idx: PackedInt32Array, beyond: PackedFloat32Array,
		kerb_width: float) -> void:
	var cnt := pts.size()
	if cnt < 2:
		return
	var row := beyond.size() * 2 + 1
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
		# 这一处的路面半宽（米）：主线读自己的剖面，分叉按岔出→并回插值。
		var hw := _half_width_at(path, edge, i, cnt)
		var offsets := offsets_at(beyond, hw)
		for k in row:
			var off: float = offsets[k]
			var wp := p + right * off
			# 高度 = 地形高度（碰撞面的高度）+ 路面抬升
			var h := WorldGen.sample_height(heights, res, world_size, wp.x, wp.z)
			var ao := absf(off)
			h += lift_at(ao, hw, kerb_width)
			verts.append(Vector3(wp.x, h, wp.z))
			norms.append(nrm)
			# 赛道空间 UV：
			#   UV.x         = 横向偏移（米，带符号）
			#   (UV.y,UV2.y) = 沿赛道里程的单位圆编码
			#   UV2.x        = 这一处的**路面半宽**（米）—— 着色器拿它判柏油 / 路肩
			uvs.append(Vector2(off, cs))
			uv2.append(Vector2(hw, sn))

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
