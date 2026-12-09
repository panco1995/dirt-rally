class_name PropFactory
extends RefCounted
## 程序化场景道具：网格 + MultiMesh 批量散布。

static func build_rock_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	return build_rock_mesh_mat(lib.rock_mat, seed_v)


## 石头网格（材质可换）：普通岩石是灰褐的，红岩群系的石头是赤色的。
static func build_rock_mesh_mat(mat: Material, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	b.add_sphere(Vector3.ZERO, 1.0, mat, 6, 9, rng, 0.42)
	# 球心放在原点，埋进地里靠 scatter 的 sink 参数
	return b.build()


## 松树：树干 + 三层锥形树冠。
##
## 锥体用 add_cylinder(radius_top = 0) 现做 —— 不用另写圆锥：
## 圆柱的侧面法线已经按上下半径算好了，锥体就是「上半径 = 0」的那一档。
static func build_pine_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	# 树干：稍微歪一点，别一根根笔直地插在地上
	var lean := Vector3(rng.randf_range(-0.06, 0.06), 1.25, rng.randf_range(-0.06, 0.06))
	b.add_cylinder(Vector3.ZERO, lean, 0.17, lib.wood_mat, 7, true, 0.12)
	# 树冠：下宽上尖，三层叠起来
	b.add_cylinder(Vector3(0, 0.85, 0), Vector3(0, 2.25, 0), 1.05, lib.foliage_mat, 8, true, 0.0)
	b.add_cylinder(Vector3(0, 1.85, 0), Vector3(0, 3.15, 0), 0.80, lib.foliage_mat, 8, true, 0.0)
	b.add_cylinder(Vector3(0, 2.75, 0), Vector3(0, 3.95, 0), 0.55, lib.foliage_mat, 8, true, 0.0)
	return b.build()


## 灌木：三团挤在一起的球。纯视觉 —— 没有碰撞体（太矮，撞了也不该停车）。
static func build_bush_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	b.add_sphere(Vector3(0, 0.40, 0), 0.44, lib.foliage_mat, 5, 8, rng, 0.30)
	b.add_sphere(Vector3(0.30, 0.28, 0.14), 0.30, lib.foliage_mat, 4, 7, rng, 0.32)
	b.add_sphere(Vector3(-0.26, 0.26, -0.12), 0.26, lib.foliage_mat, 4, 7, rng, 0.32)
	return b.build()


static func build_cactus_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0, 2.5, 0), 0.26, lib.cactus_mat, 10, true, 0.22)
	b.add_cylinder(Vector3(0, 1.1, 0), Vector3(0.62, 1.35, 0), 0.16, lib.cactus_mat, 8, true)
	b.add_cylinder(Vector3(0.62, 1.35, 0), Vector3(0.62, 2.0, 0), 0.15, lib.cactus_mat, 8, true)
	b.add_cylinder(Vector3(0, 0.8, 0), Vector3(-0.5, 1.0, 0), 0.14, lib.cactus_mat, 8, true)
	b.add_cylinder(Vector3(-0.5, 1.0, 0), Vector3(-0.5, 1.5, 0), 0.13, lib.cactus_mat, 8, true)
	return b.build()


## 跳板：楔形坡道。尺寸取 TrackPath 的 JUMP_* 常量，
## 摆放变换（朝向、路面坡度、往下埋 3 cm）由 TrackPath.jump_xform() 给。
static func build_jump_ramp_mesh(lib: MaterialLib) -> ArrayMesh:
	var mb := MeshBuilder.new()
	mb.add_wedge(TrackPath.JUMP_WIDTH, TrackPath.JUMP_HEIGHT, TrackPath.JUMP_LENGTH, lib.ramp_mat)
	return mb.build()


## 铁栅栏的一段（3.4 m 长）：两根横梁 + 一根立柱。
##
## 铁栅栏是赛道的围墙：连续、撞不烂，车只能在墙里跑。
## 摆放时每隔 2 个采样点（2.68 m）放一段，段长 3.4 m，重叠 0.72 m 接得上 ——
## 段之间不能有缝，不然车能钻过去。
##
## ⚠️ 长轴必须在**局部 Z**：`along_path` 的 yaw_follow 让局部 Z 对齐赛道切线
## （局部 X 是横跨赛道的方向），反了的话每段栅栏都是垂直插在路边的「栅栏牙」。
##
## 段长是**唯一的一份**：网格、摆放时的坡度测量、门禁的基线都用它，
## 三处各写一份的话，改了网格忘了改基线，门禁就会拿错基线误判。
const RAILING_SEG_LEN := 3.40


static func build_iron_railing_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	# 不倒角：铁栅栏在峡谷图里有 1300 多段，倒角会让它的三角面翻三倍
	# （12 → 44 面/盒），而它离镜头远、横截面只有 10 cm，看不出那点高光差别。
	# 倒角只给**实例少、又看得清**的道具用。
	b.add_box(Vector3(0, 0.90, 0), Vector3(0.10, 0.22, RAILING_SEG_LEN), lib.metal_mat)
	b.add_box(Vector3(0, 0.46, 0), Vector3(0.10, 0.18, RAILING_SEG_LEN), lib.metal_mat)
	b.add_box(Vector3(0, 0.54, 0), Vector3(0.16, 1.08, 0.16), lib.metal_mat)
	return b.build()


## ─────────────────────────── 道具碰撞 ───────────────────────────
##
## 之前所有道具都是纯视觉的 MultiMeshInstance3D，车撞上去直接穿过去，
## 岩石、油桶这种路边障碍形同虚设。这里给硬物补上碰撞体。
##
## 形状用简化的球 / 圆柱 / 盒，不抄网格 —— 网格是低面数变形体，
## 照抄既不准确又贵。碰撞体略小于视觉（看起来还没碰到就撞上会很别扭）。

const SHAPE_SPHERE := "sphere"
const SHAPE_CYLINDER := "cylinder"
const SHAPE_BOX := "box"
const SHAPE_CONVEX := "convex"

## 各类道具的碰撞形状。
## radius / height / size 是**未缩放**的基础尺寸（会乘上实例缩放）；
## offset 是形状中心相对实例原点的局部偏移（未缩放空间）。
## 数值取自对应 build_*_mesh() 里网格的真实尺寸。
const SHAPE_ROCK := {"kind": SHAPE_SPHERE, "radius": 0.85, "height": 0.0, "offset": Vector3.ZERO}
## 仙人掌主干（侧枝不参与碰撞）
const SHAPE_CACTUS := {"kind": SHAPE_CYLINDER, "radius": 0.26, "height": 2.50, "offset": Vector3(0.0, 1.25, 0.0)}
## 松树：树干 + 下层树冠，整棵当一根柱子
const SHAPE_PINE := {"kind": SHAPE_CYLINDER, "radius": 0.34, "height": 3.90, "offset": Vector3(0.0, 1.95, 0.0)}
## 灌木：一小团球
const SHAPE_BUSH := {"kind": SHAPE_SPHERE, "radius": 0.48, "height": 0.0, "offset": Vector3(0.0, 0.32, 0.0)}
## 铁栅栏（赛道两侧的围墙）。碰撞盒跟网格同尺寸，
## 宁可撞得「准」也不要让车头从缝里钻过去。
## bounce = 0.16：撞上去会弹一下，弹开的力度随撞上去的速度变。
const SHAPE_IRON_RAILING := {"kind": SHAPE_BOX, "size": Vector3(0.18, 1.10, 3.40), "offset": Vector3(0.0, 0.55, 0.0), "bounce": 0.16}
## 跳板：楔形凸包。size = (宽, 高, 长)，入口边在 z=0 / y=0，沿 +Z 升到 height。
## 不能用盒子：盒子会把坡道上方的空间也占掉，车从坡顶飞出去时会被空气墙挡住。
const SHAPE_RAMP := {"kind": SHAPE_CONVEX, "size": Vector3(TrackPath.JUMP_WIDTH, TrackPath.JUMP_HEIGHT, TrackPath.JUMP_LENGTH), "offset": Vector3.ZERO}
## 分叉口留空距离（米）：一条边上的道具离**另一条边**的中心线比这更近就不放。
## 路面半宽 4 m、护栏在 6 m —— 7.5 m 保证护栏不会横在岔路上，也不会压在岔路的路面上。
const FORK_CLEAR := 7.5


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
	var size: Vector3 = spec.get("size", Vector3.ONE)
	var offset: Vector3 = spec.get("offset", Vector3.ZERO)
	# bounce：撞上去的弹性。铁栅栏给一点，撞上去会弹开，
	# 弹开的力度随撞上去的速度变（物理引擎按速度算冲量）。
	var bounce := float(spec.get("bounce", 0.0))
	var pm := PhysicsMaterial.new()
	pm.bounce = bounce
	pm.friction = 0.9
	# 物理材质挂在**刚体**上（Godot 4.7：CollisionShape3D / Shape3D 上都没有这个属性）
	body.physics_material_override = pm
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
		elif kind == SHAPE_BOX:
			var bx := BoxShape3D.new()
			bx.size = Vector3(size.x * sx, size.y * sy, size.z * sz)
			cs.shape = bx
		elif kind == SHAPE_CONVEX:
			# 楔形：入口边在 z=0 / y=0，沿 +Z 升到 height（size = 宽 / 高 / 长）
			var hw := size.x * 0.5 * sx
			var hh := size.y * sy
			var ll := size.z * sz
			var cv := ConvexPolygonShape3D.new()
			cv.points = PackedVector3Array([
				Vector3(-hw, 0.0, 0.0), Vector3(hw, 0.0, 0.0),
				Vector3(hw, 0.0, ll), Vector3(-hw, 0.0, ll),
				Vector3(hw, hh, ll), Vector3(-hw, hh, ll),
			])
			cs.shape = cv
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
##
## zone: 可选分区谓词 zone(x, z, h, track_dist) -> bool。
##   只靠 min_track_dist / max_height 两个杠杆没法表达「只撒在河床里」这种分区，
##   加一个谓词之后，同一套撒点逻辑就能按生物群系/地貌筛点。
##
## sink: 每个实例往下埋多少（乘缩放）。岩石埋 0.38 才像长在地里，
##   但油桶这种直立的圆柱埋那么深就只剩一个盖了，所以做成参数。
static func scatter(world_size: float, heights: PackedFloat32Array, res: int, path: TrackPath, count: int, seed_v: int, scale_range: Vector2, min_track_dist: float, max_height: float, color_vary: float, zone: Callable = Callable(), sink: float = 0.38) -> Dictionary:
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
		if zone.is_valid() and not bool(zone.call(x, z, h, path.last_dist)):
			continue
		var s := rng.randf_range(scale_range.x, scale_range.y)
		var yaw := rng.randf_range(0.0, TAU)
		var basis := Basis(Vector3.UP, yaw).scaled(Vector3(s, s * rng.randf_range(0.85, 1.2), s))
		xforms.append(Transform3D(basis, Vector3(x, h - sink * s, z)))
		var c := Color(1, 1, 1)
		if color_vary > 0.0:
			var t := rng.randf_range(1.0 - color_vary, 1.0 + color_vary)
			c = Color(t, t * 0.99, t * 0.96)
		cols.append(c)
	return {"xforms": xforms, "cols": cols}


## 沿赛道按里程摆一串道具（旗帜 / 铁栅栏 / 弯道提示牌共用）。
##   offset      离中心线的横向距离（米）
##   spacing     每隔几个采样点放一个
##   both_sides  两侧都放；只放单侧时用 side（-1 左 / +1 右）
##   yaw_follow  朝向是否跟着赛道切线
##   sink        往下埋多少（斜坡上防止悬空）
##   follow_slope 朝向是否**连坡度**一起跟（护栏要，旗帜不要）
##   slope_len   follow_slope 时量坡度用的段长（米）：
##                护栏自己两端的地面对齐了，横杆才跟地面平行。
##                传 0 就退回用赛道中线的坡度（不推荐，见 _slope_basis）。
static func along_path(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, offset: float, spacing: int, yaw_follow: bool = true, both_sides: bool = true, side: float = 1.0, sink: float = 0.0, follow_slope: bool = false, slope_len: float = 0.0) -> Dictionary:
	var xforms: Array[Transform3D] = []
	var sides: Array[float] = []
	if both_sides:
		sides.append(-1.0)
		sides.append(1.0)
	else:
		sides.append(side)
	var has_forks := path.branches.size() > 0
	# 主线和每条分叉都要摆：分叉是真正的路，两侧同样要有护栏 / 旗帜
	for e in path.edge_count():
		var pts := path.edge_points(e)
		var n := pts.size()
		for i in range(0, n, spacing):
			var p := pts[i]
			var tan_v := path.tangent_at_edge(e, i)
			var right := tan_v.cross(Vector3.UP).normalized()
			var yaw := atan2(tan_v.x, tan_v.z)
			for side_f in sides:
				var q := p + right * (offset * side_f)
				# 分叉口留空：这一段离另一条边太近，护栏会横在岔路上
				if has_forks and path.dist_to_other(q.x, q.z, e) < FORK_CLEAR:
					continue
				var h := WorldGen.sample_height(heights, res, world_size, q.x, q.z)
				var basis := Basis(Vector3.UP, yaw) if yaw_follow else Basis.IDENTITY
				if yaw_follow and follow_slope:
					basis = _slope_basis(heights, res, world_size, q, tan_v, slope_len)
				xforms.append(Transform3D(basis, Vector3(q.x, h - sink, q.z)))
	return {"xforms": xforms, "cols": []}


## 跳板：每块一个变换。朝向、路面坡度、往下埋 3 cm 都由 TrackPath.jump_xform() 算好了。
static func jump_ramps(path: TrackPath) -> Dictionary:
	var xforms: Array[Transform3D] = []
	for j in path.jumps:
		xforms.append(path.jump_xform(j))
	return {"xforms": xforms, "cols": []}


## 顺着**当地地面**坡度的基向量：局部 Z 跟地面平行，局部 X 仍是水平的横跨方向。
##
## 坡度不能取赛道中线的 grade_profile：
##   护栏在离中线 6.0 m 处，已经出了路面（半宽 4.0 m），
##   落在「路面 → 自然地形」的过渡带上，那里的地面坡度跟中线不一样
##   （实测差到 2.8°，用中线坡度的话护栏两端还差 11 cm 高低）。
##   所以改成量**这段护栏自己两端**的地面高度：差值除以段长就是这段的地面坡度，
##   两端正好落在地面上（横杆跟地面平行 → 斜坡上也是连贯的）。
##
## 立柱会跟着一起倾斜 —— 立柱垂直于**斜面**，跟真实坡道上的护栏一个道理。
static func _slope_basis(heights: PackedFloat32Array, res: int, world_size: float, center: Vector3, tan_v: Vector3, seg_len: float) -> Basis:
	var yaw := atan2(tan_v.x, tan_v.z)
	var grade := 0.0
	if seg_len > 0.01:
		var half := seg_len * 0.5
		var a := center - tan_v * half
		var b := center + tan_v * half
		var ha := WorldGen.sample_height(heights, res, world_size, a.x, a.z)
		var hb := WorldGen.sample_height(heights, res, world_size, b.x, b.z)
		grade = (hb - ha) / seg_len
	else:
		# 没给段长就量不出这段的坡度。退成水平 = 斜坡上的台阶，
		# 所以这里必须喊一声，不能静默退化。
		push_warning("PropFactory._slope_basis: 没给段长，护栏退回水平（斜坡上会变成台阶）")
	var fwd := Vector3(tan_v.x, grade, tan_v.z)
	if fwd.length_squared() < 1e-6:
		return Basis(Vector3.UP, yaw)
	fwd = fwd.normalized()
	# 局部 X：跟原来 Basis(UP, yaw) 的 X 完全一致（水平、垂直于赛道）
	var x_axis := Vector3(tan_v.z, 0.0, -tan_v.x).normalized()
	# 局部 Y = 当地地面法线：fwd × x_axis，平地时正好是 UP
	var y_axis := fwd.cross(x_axis).normalized()
	return Basis(x_axis, y_axis, fwd)


## 采样点下标：闭合折线绕回，开放折线夹到两端
static func _wrap_idx(i: int, n: int, closed: bool) -> int:
	return posmod(i, n) if closed else clampi(i, 0, n - 1)


## ───────────────────── 道具类型表（表驱动） ─────────────────────
##
## 以前 main.gd 里每类道具都各写一遍五步样板：
##   scatter → build_*_mesh → make_multimesh → add_child → make_collision_body
## 外加一句 prop_spots[...] = ...。加第 6 类就得整段复制，而且**漏掉 prop_spots
## 那一条，碰撞门禁就再也找不到这类道具**（headless 下读不回 MultiMesh 的变换）。
##
## 现在每类道具只描述「怎么建网格 / 怎么撒点 / 用什么碰撞形状」，
## main.gd 统一走一个循环：视觉、碰撞、prop_spots 三者自动保持一致。
##
## 新增一类道具 = 写一个 build_*_mesh() + 在 _scatter_prop 里加一个分支。
## 撒哪一类、撒多少由**群系**决定（见 Biome.THEMES 的 "props"）。
##
## 全部道具类型。
##
## 地表景物**按群系清单撒**（见 Biome.THEMES 的 "props"）：
## 沙漠是仙人掌和枯木，雪原是松树和雪堆，草原是松树灌木，红岩是赤色巨石。
## 拦车道具和路牌跟群系无关，所有图都有。
##
## 赛道两侧统一是**铁栅栏**：连续、撞不烂，车只能在墙里跑。
## 以前还有第二种「木栅栏」（间隔排布、撞得够狠能撞断、撞断后车能冲出去），
## 现在整套撞断机制删掉了 —— 铁栅栏撞不烂，两种拦车物不再并存。
static func prop_types(lib: MaterialLib, seed_v: int, world_size: float, heights: PackedFloat32Array, res: int, path: TrackPath) -> Array:
	var ws := world_size
	var hs := heights
	var rs := res
	var pt := path
	# 散布类道具的数量按世界面积缩放：这些数是按 320 m 的世界调的，
	# 世界放大到 460~540 m 之后不跟着涨的话，景物密度会明显变稀。
	var k_area := (ws / 320.0) * (ws / 320.0)
	var out: Array = []

	# --- 地表景物：按群系清单逐类撒 ---
	for kind: String in Biome.props_of(lib.theme_id):
		var spec := _scatter_prop(kind, lib, seed_v, ws, hs, rs, pt, k_area)
		if not spec.is_empty():
			out.append(spec)

	out.append_array([
		# 跳板：楔形坡道。TrackPath 挑好位置并把路面整平（见 _apply_pad），
		# 这里只负责把网格和凸包碰撞体摆上去。
		{
			"name": "JumpRamps",
			"label": "跳板",
			"mesh": func() -> ArrayMesh: return build_jump_ramp_mesh(lib),
			"shape": SHAPE_RAMP,
			"place": func() -> Dictionary:
				return jump_ramps(pt),
		},
	])

	# 铁栅栏：赛道两侧的围墙。
	#
	# 离中线 6.0 m：路面平直区是 4.0 m（半宽），橙色边线到 5.0 m，
	# 栅栏落在路肩碎石带上（6.3 m 为中心）。AI 跑弯时车边最远到 4.8 m，
	# 留 1.2 m 余量 —— 太近 AI 会一路蹭墙，太远就失去「关住车」的意义。
	# 可跑走廊 12 m，比原来 8 m 的路面宽出一半，顺带解决「赛道太窄」。
	#
	# 铁的撞不烂：撞上去车被弹开，弹开的力度随撞上去的速度变
	# （碰撞体给了 bounce，靠物理引擎按速度算冲量）。
	out.append({
		"name": "IronRailings",
		"label": "铁栅栏",
		"mesh": func() -> ArrayMesh: return build_iron_railing_mesh(lib),
		"shape": SHAPE_IRON_RAILING,
		"place": func() -> Dictionary:
			return along_path(pt, hs, rs, ws, 6.0, 2, true, true, 1.0, 0.10, true, RAILING_SEG_LEN),
	})
	return out


## 一类地表景物：怎么建网格 / 怎么撒点 / 用什么碰撞形状。
##
## kind 是群系清单里的键（Biome.THEMES 的 "props"）。
## 数量按世界面积缩放（k_area），别的地方的几何参数跟沙漠那张图保持一致。
##
## "collide": false 的道具（灌木）**不建碰撞体、也不登记进 prop_spots** ——
## 灌木是软的，撞上去不该把车弹停；不登记就意味着碰撞门禁不会去测它。
static func _scatter_prop(kind: String, lib: MaterialLib, seed_v: int, ws: float,
		hs: PackedFloat32Array, rs: int, pt: TrackPath, k_area: float) -> Dictionary:
	match kind:
		"rocks":
			return {
				"name": "Rocks", "label": "岩石",
				"mesh": func() -> ArrayMesh: return build_rock_mesh_mat(lib.rock_mat, seed_v + 1),
				"shape": SHAPE_ROCK,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(240 * k_area), seed_v + 1, Vector2(0.45, 1.5), 12.0, 30.0, 0.22),
			}
		"redrocks":
			return {
				"name": "RedRocks", "label": "红岩",
				"mesh": func() -> ArrayMesh: return build_rock_mesh_mat(lib.redrock_mat, seed_v + 1),
				"shape": SHAPE_ROCK,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(200 * k_area), seed_v + 1, Vector2(0.6, 1.8), 13.0, 30.0, 0.24),
			}
		"boulders":
			# 大块红岩：数量少、体型大，给红岩图当地标
			return {
				"name": "Boulders", "label": "巨石",
				"mesh": func() -> ArrayMesh: return build_rock_mesh_mat(lib.redrock_mat, seed_v + 2),
				"shape": SHAPE_ROCK,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(45 * k_area), seed_v + 2, Vector2(1.4, 2.8), 16.0, 28.0, 0.20, Callable(), 0.30),
			}
		"snowrocks":
			return {
				"name": "SnowRocks", "label": "雪堆",
				"mesh": func() -> ArrayMesh: return build_rock_mesh_mat(lib.snow_mat, seed_v + 1),
				"shape": SHAPE_ROCK,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(190 * k_area), seed_v + 1, Vector2(0.5, 1.5), 12.0, 30.0, 0.12),
			}
		"cacti":
			return {
				"name": "Cacti", "label": "仙人掌",
				"mesh": func() -> ArrayMesh: return build_cactus_mesh(lib),
				"shape": SHAPE_CACTUS,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(110 * k_area), seed_v + 2, Vector2(0.7, 1.5), 13.0, 22.0, 0.18),
			}
		"pines":
			return {
				"name": "Pines", "label": "松树",
				"mesh": func() -> ArrayMesh: return build_pine_mesh(lib, seed_v + 3),
				"shape": SHAPE_PINE,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(95 * k_area), seed_v + 3, Vector2(0.7, 1.6), 14.0, 26.0, 0.18, Callable(), 0.06),
			}
		"bushes":
			# 灌木是软的：不建碰撞体（撞上去不该停车），也不登记进 prop_spots
			return {
				"name": "Bushes", "label": "灌木",
				"mesh": func() -> ArrayMesh: return build_bush_mesh(lib, seed_v + 4),
				"shape": SHAPE_BUSH,
				"collide": false,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(160 * k_area), seed_v + 4, Vector2(0.6, 1.3), 11.0, 24.0, 0.25, Callable(), 0.30),
			}
	return {}
