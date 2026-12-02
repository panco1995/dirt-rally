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


## ─────────────────────────── 道具碰撞 ───────────────────────────
##
## 之前所有道具都是纯视觉的 MultiMeshInstance3D，车撞上去直接穿过去，
## 轮胎墙这种「外围护栏」更是形同虚设。这里给硬物补上碰撞体。
##
## 形状用简化的球 / 圆柱，不抄网格 —— 网格是低面数变形体，
## 照抄既不准确又贵。碰撞体略小于视觉（看起来还没碰到就撞上会很别扭）。

const SHAPE_SPHERE := "sphere"
const SHAPE_CYLINDER := "cylinder"

## 各类道具的碰撞形状。
## radius / height 是**未缩放**的基础尺寸（会乘上实例缩放）；
## offset 是形状中心相对实例原点的局部偏移（未缩放空间）。
## 数值取自对应 build_*_mesh() 里网格的真实尺寸。
const SHAPE_ROCK := {"kind": SHAPE_SPHERE, "radius": 0.85, "height": 0.0, "offset": Vector3.ZERO}
## 仙人掌主干（侧枝不参与碰撞）
const SHAPE_CACTUS := {"kind": SHAPE_CYLINDER, "radius": 0.26, "height": 2.50, "offset": Vector3(0.0, 1.25, 0.0)}
## 枯木主干
const SHAPE_TREE := {"kind": SHAPE_CYLINDER, "radius": 0.24, "height": 2.90, "offset": Vector3(0.0, 1.45, 0.0)}
## 灌木：压低到 0.65 m 高 —— 撞上去是「蹭过草丛」，不是被弹飞
const SHAPE_BUSH := {"kind": SHAPE_SPHERE, "radius": 0.50, "height": 0.0, "offset": Vector3(0.0, 0.15, 0.08)}
## 路肩标柱：视觉半径 0.07，加粗到 0.09 才挡得住车
const SHAPE_POST := {"kind": SHAPE_CYLINDER, "radius": 0.09, "height": 1.55, "offset": Vector3(0.0, 0.775, 0.0)}
## 旗帜的旗杆
const SHAPE_FLAG := {"kind": SHAPE_CYLINDER, "radius": 0.06, "height": 2.20, "offset": Vector3(0.0, 1.10, 0.0)}
## 轮胎墙：3 层轮胎，整体 0.17~1.03 m
const SHAPE_TIRE := {"kind": SHAPE_CYLINDER, "radius": 0.46, "height": 0.86, "offset": Vector3(0.0, 0.60, 0.0)}


## 为一批道具实例生成碰撞体。
##
## 关键设计：同类型的道具**合并成一个** StaticBody3D，而不是每个道具一个 body。
##   Jolt 的 broadphase 是按 body 分组的，一个 body 挂 N 个 shape 只占一个条目；
##   道具上千个，逐个建 body 会让 broadphase 条目数和节点数都爆掉。
##   代价是没法按 body 名区分单个道具 —— 需要区分时看形状变换。
##
## 缩放要手工烘焙进形状尺寸：CollisionShape3D 不接受非等比缩放的 transform，
## 而道具实例的 basis 恰好是非等比的（y 方向额外缩 0.85~1.2）。
## 道具碰撞层（地形是第 1 层）。
## 单独占一层的好处：车只要把 mask 扩到这一层就会撞道具，
## 而「只探道具不探地形」的测试探针也能精确构造出来。
const LAYER_PROP := 2


static func make_collision_body(body_name: String, xforms: Array, spec: Dictionary) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = body_name
	body.collision_layer = LAYER_PROP
	body.collision_mask = 0   ## 静态道具之间不需要互相碰撞
	var kind: String = spec.get("kind", SHAPE_SPHERE)
	var radius: float = spec.get("radius", 1.0)
	var height: float = spec.get("height", 0.0)
	var offset: Vector3 = spec.get("offset", Vector3.ZERO)
	for i in xforms.size():
		var xf: Transform3D = xforms[i]
		var sx: float = xf.basis.x.length()
		var sy: float = xf.basis.y.length()
		var sz: float = xf.basis.z.length()
		var cs := CollisionShape3D.new()
		if kind == SHAPE_CYLINDER:
			var cyl := CylinderShape3D.new()
			cyl.radius = radius * maxf(sx, sz)
			cyl.height = height * sy
			cs.shape = cyl
		else:
			var sph := SphereShape3D.new()
			sph.radius = radius * (sx + sz) * 0.5
			cs.shape = sph
		# transform 只保留旋转和位置：缩放已经烘焙进形状尺寸了
		cs.transform = Transform3D(xf.basis.orthonormalized(), xf.origin + xf.basis * offset)
		body.add_child(cs)
	return body


## 批量实例化
## xforms / cols 用无类型 Array：它们来自 Dictionary 取值，
## 经过 Dictionary 往返后 typed array 的元素类型信息会丢，
## 签名里写 Array[Transform3D] 会在运行时报类型不匹配。
static func make_multimesh(mesh: ArrayMesh, xforms: Array, cols: Array = []) -> MultiMeshInstance3D:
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


## 在世界范围内随机撒道具，避开赛道。
## 返回 {xforms, cols} 而不是直接返回 MultiMeshInstance3D ——
## 碰撞体要用同一批实例变换，视觉和物理必须来自同一份数据，不能各生成一遍。
static func scatter(world_size: float, heights: PackedFloat32Array, res: int, path: TrackPath, count: int, seed_v: int, scale_range: Vector2, min_track_dist: float, max_height: float, color_vary: float) -> Dictionary:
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
	return {"xforms": xforms, "cols": cols}


## 赛道两侧的路肩标柱
## offset: 离赛道中线的距离（米）；spacing: 每隔几个采样点放一根
static func edge_posts(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, lib: MaterialLib, offset: float = 4.6, spacing: int = 3) -> Dictionary:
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
	return {"xforms": xforms, "cols": []}


## 赛道两侧的旗帜
static func line_flags(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, lib: MaterialLib, spacing: int = 10) -> Dictionary:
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
	return {"xforms": xforms, "cols": []}


## 赛道外侧的轮胎墙（两侧对称，作为外围护栏）
static func tire_walls(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, lib: MaterialLib) -> Dictionary:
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
	return {"xforms": xforms, "cols": []}
