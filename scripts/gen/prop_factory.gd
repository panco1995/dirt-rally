class_name PropFactory
extends RefCounted
## 程序化场景道具：网格 + MultiMesh 批量散布。

static func build_rock_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	b.add_sphere(Vector3.ZERO, 1.0, lib.rock_mat, 6, 9, rng, 0.42)
	# 底部压平一点，看起来像嵌在地里
	return b.build()


static func build_cactus_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0, 2.5, 0), 0.26, lib.cactus_mat, 10, true, 0.22)
	b.add_cylinder(Vector3(0, 1.1, 0), Vector3(0.62, 1.35, 0), 0.16, lib.cactus_mat, 8, true)
	b.add_cylinder(Vector3(0.62, 1.35, 0), Vector3(0.62, 2.0, 0), 0.15, lib.cactus_mat, 8, true)
	b.add_cylinder(Vector3(0, 0.8, 0), Vector3(-0.5, 1.0, 0), 0.14, lib.cactus_mat, 8, true)
	b.add_cylinder(Vector3(-0.5, 1.0, 0), Vector3(-0.5, 1.5, 0), 0.13, lib.cactus_mat, 8, true)
	return b.build()


static func build_dead_tree_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0.08, 2.9, -0.05), 0.24, lib.wood_mat, 8, true, 0.11)
	b.add_cylinder(Vector3(0.08, 2.0, -0.04), Vector3(0.85, 2.7, 0.3), 0.09, lib.wood_mat, 6, true, 0.05)
	b.add_cylinder(Vector3(0.08, 2.4, -0.04), Vector3(-0.7, 3.0, -0.35), 0.08, lib.wood_mat, 6, true, 0.04)
	b.add_cylinder(Vector3(0.4, 2.8, 0.2), Vector3(0.2, 3.4, 0.9), 0.05, lib.wood_mat, 6, true, 0.02)
	return b.build()


static func build_bush_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	b.add_sphere(Vector3(0, 0.35, 0), 0.55, lib.foliage_mat, 5, 8, rng, 0.38)
	b.add_sphere(Vector3(0.35, 0.25, 0.2), 0.36, lib.foliage_mat, 4, 7, rng, 0.4)
	return b.build()


static func build_tire_stack_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	for i in 3:
		var y := 0.17 + float(i) * 0.3
		b.add_cylinder(Vector3(0, y, 0), Vector3(0, y + 0.26, 0), 0.46, lib.tire_mat, 14, true, 0.46)
	return b.build()


static func build_flag_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0, 2.2, 0), 0.05, lib.metal_mat, 6)
	# 旗面加厚一点，侧面看不会退化成一条发丝般的亮线
	b.add_box(Vector3(0.45, 1.85, 0), Vector3(0.9, 0.55, 0.12), lib.banner_mat)
	return b.build()


## 路肩标柱：白色杆身 + 橙色顶帽 + 橙色顶牌。
## 沿赛道两侧连续排列，给出赛道的垂直边界参照（平面色带给不出纵深信息）。
static func build_edge_post_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	# 杆身
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0, 1.55, 0), 0.07, lib.post_body_mat, 8)
	# 上端橙色束环（各方向都能看到）
	b.add_cylinder(Vector3(0, 1.02, 0), Vector3(0, 1.30, 0), 0.115, lib.marker_mat, 10)
	# 顶牌：薄板朝向赛道方向，司机正前方看是一块醒目的橙色
	b.add_box(Vector3(0, 1.62, 0), Vector3(0.07, 0.30, 0.44), lib.marker_mat)
	return b.build()


## 批量实例化
static func make_multimesh(mesh: ArrayMesh, xforms: Array[Transform3D], cols: Array[Color]) -> MultiMeshInstance3D:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.use_colors = not cols.is_empty()
	mm.instance_count = xforms.size()
	for i in xforms.size():
		mm.set_instance_transform(i, xforms[i])
		if not cols.is_empty():
			mm.set_instance_color(i, cols[i])
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	return mi


## 在世界范围内随机撒道具，避开赛道
static func scatter(world_size: float, heights: PackedFloat32Array, res: int, path: TrackPath, mesh: ArrayMesh, count: int, seed_v: int, scale_range: Vector2, min_track_dist: float, max_height: float, color_vary: float) -> MultiMeshInstance3D:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var half := world_size * 0.5
	var xforms: Array[Transform3D] = []
	var cols: Array[Color] = []
	var guard := 0
	while xforms.size() < count and guard < count * 40:
		guard += 1
		var x := rng.randf_range(-half + 4.0, half - 4.0)
		var z := rng.randf_range(-half + 4.0, half - 4.0)
		path.nearest(x, z)
		if path.last_dist < min_track_dist:
			continue
		var h := WorldGen.sample_height(heights, res, world_size, x, z)
		if h > max_height:
			continue
		var s := rng.randf_range(scale_range.x, scale_range.y)
		var yaw := rng.randf_range(0.0, TAU)
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3(s, s * rng.randf_range(0.85, 1.2), s))
		xforms.append(Transform3D(basis, Vector3(x, h - 0.38 * s, z)))
		var c := Color(1, 1, 1)
		if color_vary > 0.0:
			var t := rng.randf_range(1.0 - color_vary, 1.0 + color_vary)
			c = Color(t, t * 0.99, t * 0.96)
		cols.append(c)
	return make_multimesh(mesh, xforms, cols)


## 赛道两侧的路肩标柱
## offset: 离赛道中线的距离（米）；spacing: 每隔几个采样点放一根
static func edge_posts(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, lib: MaterialLib, offset: float = 4.6, spacing: int = 3) -> MultiMeshInstance3D:
	var mesh := build_edge_post_mesh(lib)
	var xforms: Array[Transform3D] = []
	var n := path.points.size()
	for i in range(0, n, spacing):
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := tan.cross(Vector3.UP).normalized()
		var yaw := atan2(tan.x, tan.z)
		for side_f: float in [-1.0, 1.0]:
			var q := p + right * (offset * side_f)
			var h := WorldGen.sample_height(heights, res, world_size, q.x, q.z)
			# 埋进地里一点，避免斜坡上出现悬空
			xforms.append(Transform3D(Basis(Vector3.UP, yaw), Vector3(q.x, h - 0.12, q.z)))
	return make_multimesh(mesh, xforms, [])


## 赛道两侧的旗帜
static func line_flags(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, lib: MaterialLib, spacing: int = 10) -> MultiMeshInstance3D:
	var mesh := build_flag_mesh(lib)
	var xforms: Array[Transform3D] = []
	var n := path.points.size()
	for i in range(0, n, spacing):
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := tan.cross(Vector3.UP).normalized()
		for side_f: float in [-1.0, 1.0]:
			var q := p + right * (8.2 * side_f)
			var h := WorldGen.sample_height(heights, res, world_size, q.x, q.z)
			xforms.append(Transform3D(Basis(Vector3.UP, atan2(tan.x, tan.z)), Vector3(q.x, h, q.z)))
	return make_multimesh(mesh, xforms, [])


## 赛道外侧的轮胎墙（两侧对称，作为外围护栏）
static func tire_walls(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, lib: MaterialLib) -> MultiMeshInstance3D:
	var mesh := build_tire_stack_mesh(lib)
	var xforms: Array[Transform3D] = []
	var n := path.points.size()
	for i in range(0, n, 14):
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var right := tan.cross(Vector3.UP).normalized()
		for side_f: float in [-1.0, 1.0]:
			var q := p + right * (9.8 * side_f)
			var h := WorldGen.sample_height(heights, res, world_size, q.x, q.z)
			xforms.append(Transform3D(Basis.IDENTITY, Vector3(q.x, h, q.z)))
	return make_multimesh(mesh, xforms, [])
