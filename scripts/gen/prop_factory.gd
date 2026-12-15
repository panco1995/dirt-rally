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


## ─────────────────────────── 围栏风格 ───────────────────────────
##
## 赛道两边那圈挡车的东西。地图文件里用 `fence_style` 选一种（见 MapDef）。
##
##   railing  铁栅栏（默认）：两道横梁 + 立柱，透光，撞不烂
##   wall     实体围墙：低矮的混凝土护墙，平顶窄顶，把赛道和两边景色隔开
##
## 两种风格**摆的位置完全一样**（离中线 RAIL_OFFSET = 路面半宽 + FENCE_MARGIN）。
## 让位判据依赖这个前提：FORK_CLEAR 必须等于走廊半宽，
## 而「两条走廊并集的外轮廓就是真正挡车的那条线」这个前提，
## 依赖两条走廊**半宽相同**。位置一旦按风格变，让位逻辑就得按风格重算。
## 风格只改「长什么样、什么形状的碰撞体、多高、柏油外铺什么」。
##
## 段长是**唯一的一份**：网格、摆放时的坡度测量、门禁的基线都用它，
## 三处各写一份的话，改了网格忘了改基线，门禁就会拿错基线误判。
const FENCE_SEG_LEN := 3.40

## 护栏离赛道**路面边缘**的距离（米）。
##
## 护栏位置不是拍脑袋定的魔法数字，是**从路面宽度推出来的**：
##   路面先生成 → 知道自己的半宽（TrackPath.ROAD_HALF_WIDTH = 4 m）
##   → 护栏摆在「路面边缘往外 FENCE_MARGIN 米」的地方
##   → 柏油外那一段（混凝土路缘 / 砂石路肩）也正好铺到这里，两边不留缝。
##
## 余量按实测定的：AI 路线离中线 2.0 m（四张图都一样），加车半宽 0.9 m
## → 车体外沿离中线 2.9 m。护栏在 6 m，余量 3.1 m。
const FENCE_MARGIN := 2.0

## 护栏离赛道中线的距离（米）= 路面半宽 + 护栏离路面边缘的距离。
##
## ⚠️ FORK_CLEAR 必须等于这个数（= 走廊半宽），见 FORK_CLEAR 的注释。
const RAIL_OFFSET := TrackPath.ROAD_HALF_WIDTH + FENCE_MARGIN

## 实体围墙的尺寸（米）
##
## 形制照抄参考图（街头赛道那种矮护墙）：**低、平顶、侧面近乎竖直**，
## 顶上比墙面窄一点，露出一道小檐口。
## 之前做的是 2.2 m 高的素面灰墙 —— 形制不对（像建筑围墙不像赛道设施）、
## 高度也不对（把两侧的景全遮了），看着另类不是模型精度问题。
const WALL_HEIGHT := 0.95       ## 墙高
const WALL_BOTTOM := 0.42       ## 墙面宽（底部）
const WALL_TOP := 0.32          ## 顶面宽（比墙面窄，露出檐口）
const WALL_CAP := 0.07          ## 顶盖高
## 露在外面的混凝土路缘有多宽（米）：墙内侧面在 RAIL_OFFSET - WALL_BOTTOM/2，
## 所以从路面边缘（HALF_WIDTH）到墙内侧面这一段是能看见的混凝土
## （= FENCE_MARGIN - WALL_BOTTOM/2 = 1.79 m）。
## 路缘本身铺到墙脚下（宽度 FENCE_MARGIN），多出来那截埋在墙底下。


## 铁栅栏的一段（3.4 m 长）：两根横梁 + 一根立柱。
##
## 铁栅栏是赛道的围墙：连续、撞不烂，车只能在墙里跑。
##
## ⚠️ 长轴必须在**局部 Z**：`along_path` 的 yaw_follow 让局部 Z 对齐赛道切线
## （局部 X 是横跨赛道的方向），反了的话每段栅栏都是垂直插在路边的「栅栏牙」。
static func build_iron_railing_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	# 不倒角：铁栅栏在峡谷图里有 1300 多段，倒角会让它的三角面翻三倍
	# （12 → 44 面/盒），而它离镜头远、横截面只有 10 cm，看不出那点高光差别。
	# 倒角只给**实例少、又看得清**的道具用。
	b.add_box(Vector3(0, 0.90, 0), Vector3(0.10, 0.22, FENCE_SEG_LEN), lib.metal_mat)
	b.add_box(Vector3(0, 0.46, 0), Vector3(0.10, 0.18, FENCE_SEG_LEN), lib.metal_mat)
	b.add_box(Vector3(0, 0.54, 0), Vector3(0.16, 1.08, 0.16), lib.metal_mat)
	return b.build()


## 实体围墙的一段：墙身 + 顶上一道窄顶盖。
##
## 参考图里那种街边护墙：墙面近乎竖直、光滑，顶面平且比墙面窄，
## 露出一道小檐口（远看是一道有厚度的墙，不是薄板片）。
## 段与段之间天然有一道缝（弦链一段一个盒，只共端点），
## 正好读成「预制块一块一块接起来」。
static func build_wall_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	var body_h := WALL_HEIGHT - WALL_CAP
	b.add_box(Vector3(0, body_h * 0.5, 0),
		Vector3(WALL_BOTTOM, body_h, FENCE_SEG_LEN), lib.concrete_mat)
	b.add_box(Vector3(0, body_h + WALL_CAP * 0.5, 0),
		Vector3(WALL_TOP, WALL_CAP, FENCE_SEG_LEN), lib.concrete_mat)
	return b.build()


## 一份围栏风格的完整描述（网格 / 碰撞形状 / 摆放参数）。
##
## style 认不出来时回落成铁栅栏（并报一次警告）——
## 地图文件是人手写的，写错一个 id 不该让整张图变成没有围墙的裸赛道。
##
## 返回的字典里：
##   kind = "fence"  门禁靠这个认出「这是围栏」——名字会随风格变，不能靠名字认
##   seg_len         模型标称段长：门禁用它把实例缩放还原成实际段长
static func fence_spec(style: String, lib: MaterialLib, hs: PackedFloat32Array,
		rs: int, ws: float, pt: TrackPath) -> Dictionary:
	# 先给默认值（铁栅栏），再按风格改。
	# 埋深 sink 只写一次：规格表里的 sink 和摆放时用的 sink 必须是同一个数，
	# 分两处写的话改了一处，墙就会浮在地上或者埋得太深。
	var sink := 0.10
	var nm := "IronRailings"
	var label := "铁栅栏"
	var shape := SHAPE_IRON_RAILING
	var mesh_fn: Callable = func() -> ArrayMesh: return build_iron_railing_mesh(lib)
	match style:
		"wall":
			# 混凝土墙埋 6 cm：墙是**立在混凝土路缘上**的，
			# 路缘顶面比当地地面高 11 cm，墙底埋进路缘里 → 接缝没有缝。
			# 墙露在路缘上面的高度 = 0.95 - 0.06 - 0.11 = 0.78 m。
			sink = 0.06
			nm = "Walls"
			label = "实体围墙"
			shape = SHAPE_WALL
			mesh_fn = func() -> ArrayMesh: return build_wall_mesh(lib)
		_:
			if style != "railing":
				push_warning("未知的围栏风格 '%s'，退回铁栅栏（可用：%s）" % [
					style, str(FENCE_STYLE_IDS)])
	return {
		"name": nm, "label": label, "kind": "fence",
		"mesh": mesh_fn,
		"shape": shape,
		"seg_len": FENCE_SEG_LEN,
		"sink": sink,
		"place": func() -> Dictionary:
			return along_path(pt, hs, rs, ws, rail_offset_profile(pt), 2, true, true, 1.0, sink, true, FENCE_SEG_LEN),
	}


## 每处护栏离中线多远（米）：**路面边缘** + FENCE_MARGIN。
##
## 路宽逐点变（外置赛道的真实路宽：alps 那段山路总宽 7.2 ~ 13.4 m），
## 所以这个偏移也是逐点的 ——
## 用固定的 RAIL_OFFSET 的话，宽路段的护栏会**戳进柏油里**，
## 窄路段的护栏又会离路面老远。
static func rail_offset_profile(path: TrackPath) -> PackedFloat32Array:
	var n := path.sample_count
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		out[i] = path.half_width_at(i) + FENCE_MARGIN
	return out


## 所有围栏风格 id（地图文件里能填的值）。
## 门禁要遍历这些 id —— 每种风格都得单独守住，不能只测默认那一种。
const FENCE_STYLE_IDS := ["railing", "wall"]


## 某种围栏风格在**柏油外**还要铺多宽的一段（米）：0 = 不用。
##
## 护墙风格要它：柏油外先铺一段混凝土，地面的景色材质（沙漠的沙 / 雪原的雪）
## 从墙那边才开始 —— 不铺的话地面材质会一直贴到柏油边上，
## 看着就像「景色的材质渗到赛道上」（参考图里柏油和草地之间隔着一道混凝土）。
##
## 宽度取 FENCE_MARGIN（护栏离路面边缘的距离）：
## 路面边缘 4.0 m + 2.0 m = 6.0 m，正好是围栏脚下 ——
## 中间不留一条地面材质的缝，路面边缘到墙是一整条混凝土。
##
## 路面着色器那边靠这个 uniform 画（见 road.gdshader 的 kerb_width）。
static func fence_kerb_width(style: String) -> float:
	match style:
		"wall":
			return FENCE_MARGIN
		_:
			return 0.0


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
const SHAPE_IRON_RAILING := {"kind": SHAPE_BOX, "size": Vector3(0.18, 1.10, FENCE_SEG_LEN), "offset": Vector3(0.0, 0.55, 0.0), "bounce": 0.16}
## 实体围墙：碰撞盒按**墙面**给（0.42 宽 × 0.95 高）。
## 高度 0.95 m 够挡住车（车底盘在 0.3 m 上下），又不高到把两侧的景全遮了。
## bounce 接近 0：实心墙不该把车弹回来，弹一下反而像撞在橡皮上。
const SHAPE_WALL := {"kind": SHAPE_BOX, "size": Vector3(WALL_BOTTOM, WALL_HEIGHT, FENCE_SEG_LEN), "offset": Vector3(0.0, WALL_HEIGHT * 0.5, 0.0), "bounce": 0.04}
## 跳板：楔形凸包。size = (宽, 高, 长)，入口边在 z=0 / y=0，沿 +Z 升到 height。
## 不能用盒子：盒子会把坡道上方的空间也占掉，车从坡顶飞出去时会被空气墙挡住。
const SHAPE_RAMP := {"kind": SHAPE_CONVEX, "size": Vector3(TrackPath.JUMP_WIDTH, TrackPath.JUMP_HEIGHT, TrackPath.JUMP_LENGTH), "offset": Vector3.ZERO}
## 分叉口让位距离（米）：一条边上的道具离**另一条边**的中心线比这更近就不放。
##
## 这个数必须**等于护栏自己的走廊半宽**（RAIL_OFFSET = 6 m），
## 不是「差不多就行」的留白 —— 护栏线要正好落在**走廊并集的边界**上，
## 差一点都不行：
##
##   · 护栏在离本边中线 6 m 处，绕本边一圈 = 一条 6 m 半宽的走廊。
##     两条走廊在分叉口重叠，**并集的外轮廓**才是真正挡车的那条线。
##   · 某个护栏位置离另一条边的中线 < 6 m → 它落在并集**内部** → 必须让位，
##     这一段由**另一条边的护栏**接手（那条护栏正好在并集的外轮廓上）。
##   · 离另一条边中线 ≥ 6 m → 它就在并集的**边界**上 → 照放不误。
##
## 曾经用 7.5 m（比走廊半宽大 1.5 m）：多让出来的那 1.5 m 让**两条边同时让位**，
## 结果并集的外轮廓上出现一条没人管的空档 —— 沙漠图实测主线右侧缺口长达 40 m，
## 车直接从那儿开出去了。现在让位距离 = 走廊半宽，两边交接严丝合缝。
##
## 切点是**插值**出来的（见 _split_runs），所以两条边的护栏接在同一个点上：
## 既没有缝，也没有哪一段会戳进别人的路面。
const FORK_CLEAR := RAIL_OFFSET

## 一段护栏的弦偏离折线的上限（米）。
##
## 护栏是直板：一段 = 折线上两个点之间的弦。弦比折线短，
## 急弯处弦会切进弯里 —— 弯上的采样点就落在弦外，没人管，墙上留一个洞
## （test_track_enclosure 的判据 3 抓的就是这个）。
##
## 上限取 0.08 m：门禁的容差是 0.25 m，留 3 倍余量；
## 也不必更严 —— 更严只是多切几段，护栏看起来没区别。
const CHORD_TOL := 0.08

## 岔口转角处两条边的护栏**故意多留一点重叠**（米）。
##
## 两条边的切点各自是插值出来的，理论上落在同一个交点上，
## 但插值有误差（实测差几个厘米）→ 墙上会留下一道几厘米的缝，
## 射线正好从缝里钻出去（门禁 test_track_enclosure 抓的就是这个）。
##
## 留 0.35 m 的重叠，两条边的护栏在转角处互相压一小段（像真护栏的接头），
## 缝就没了。代价：护栏端点会往别人的走廊里探 0.35 m
## （垂直方向 ≈ 0.35·sin(夹角) ≈ 0.17 m，实测），
## 离对方中线还有 5.6 m 以上，够不到路面（平直区半宽 4 m）。
const FORK_OVERLAP := 0.35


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


## 沿赛道摆一串护栏。
##
## 摆法是**弦链**，不是「每 2.68 m 放一根固定长度的直板」：
##   先算出离中线 offset 米的**偏移折线**，再把护栏一段一段铺在上面，
##   每段正好是折线上两个顶点之间的**弦** → 相邻段**共用端点**。
##
## 为什么必须这样（实测四张图，1.34 m 一个采样点）：
##   固定长度的直板摆在弯道上会同时出两个毛病：
##     · 弯道**外侧**：两个采样点沿偏移线的间距被拉大（最紧的弯 4.62 m），
##       而板子只有 3.40 m → 墙上真的裂开一道 **1.20 m 的洞**（desert 实测最大）；
##     · 弯道**内侧**：板子互相插进对方，**溢出 0.83 m**（desert 实测最大）。
##   弦链把板长缩成弦长，内外两侧都严丝合缝，也没有「插进对方」这回事。
##
##   offset      离中心线的横向距离（米）。
##               可以是**常数**（float），也可以是**逐点的剖面**
##               （PackedFloat32Array，跟赛道采样点一一对应）——
##               护栏用后者：路宽逐点变，护栏得跟着路面边缘走。
##   spacing     一段护栏跨过几个采样点（2 = 约 2.7 m 一段）
##   both_sides  两侧都摆；只摆单侧时用 side（-1 左 / +1 右）
##   yaw_follow  朝向是否跟着赛道切线
##   sink        往下埋多少（斜坡上防止悬空）
##   follow_slope 朝向是否**连坡度**一起跟（护栏要，旗帜不要）
##   seg_len     护栏**模型**的长度（米）：用来把模型缩放到弦长，
##                也用来量坡度（follow_slope 时护栏自己两端的地面对齐了，
##                横杆才跟地面平行）。传 0 = 不缩放、不跟坡度。
static func along_path(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, offset, spacing: int, yaw_follow: bool = true, both_sides: bool = true, side: float = 1.0, sink: float = 0.0, follow_slope: bool = false, seg_len: float = 0.0) -> Dictionary:
	var xforms: Array[Transform3D] = []
	var sides: Array[float] = []
	if both_sides:
		sides.append(-1.0)
		sides.append(1.0)
	else:
		sides.append(side)
	var has_forks := path.branches.size() > 0
	# 主线和每条分叉都要摆：分叉是真正的路，两侧同样要有护栏
	for e in path.edge_count():
		for side_f in sides:
			# 1) 偏移折线（跟赛道采样点一一对应）
			var offs := _offset_line(path, e, side_f, offset)
			# 2) 切成若干段：落在别的走廊里的部分让位给另一条边
			for run: Array in _split_runs(path, e, offs, has_forks):
				# 3) 每段用弦铺满
				_place_run(run, spacing, yaw_follow, sink, follow_slope, seg_len,
					heights, res, world_size, xforms)
	return {"xforms": xforms, "cols": []}


## 离中线 offset 米的偏移折线（跟这条边的采样点一一对应）
##
## offset 可以是常数，也可以是逐点的剖面（PackedFloat32Array）：
## 分叉上按「岔出点 → 并回点」在主线的两个值之间插值。
static func _offset_line(path: TrackPath, edge: int, side: float, offset) -> Array:
	var pts := path.edge_points(edge)
	var out: Array = []
	for i in pts.size():
		var tan_v := path.tangent_at_edge(edge, i)
		var right := tan_v.cross(Vector3.UP).normalized()
		var d: float = offset if offset is float else path.edge_profile_at(
			offset as PackedFloat32Array, edge, i, pts.size(), RAIL_OFFSET)
		out.append(Vector2(pts[i].x, pts[i].z) + Vector2(right.x, right.z) * (d * side))
	return out


## 把偏移折线切成若干「该有护栏」的段（run）。
##
## 判据：护栏要贴着**两条走廊的并集的边界**。
##   落在别的边的走廊里 = 并集内部 = 那边不需要护栏 → 切掉。
##   切点用**插值**求（不是取整点）：两条边的护栏才能在同一个点上接上，
##   既是连续的，也没有哪一段会戳进别人的路面。
##
## 返回：每段是偏移折线上的一段点列（首尾可能是插值出来的切点）。
static func _split_runs(path: TrackPath, edge: int, offs: Array, has_forks: bool) -> Array:
	if not has_forks or offs.size() < 2:
		return [offs]
	var runs: Array = []
	var cur: Array = []
	var prev_q := Vector2.ZERO
	var prev_d := 0.0
	var prev_inside := false
	for i in offs.size():
		var q: Vector2 = offs[i]
		var d := path.dist_to_other(q.x, q.y, edge)
		# 让位线比走廊边界往里挪 FORK_OVERLAP：两条边的护栏在转角处压一小段，
		# 免得两个插值切点差几厘米、墙上留一道缝
		var inside := d < FORK_CLEAR - FORK_OVERLAP
		if i == 0:
			prev_q = q
			prev_d = d
			prev_inside = inside
			if not inside:
				cur.append(q)
			continue
		if inside != prev_inside:
			# 过渡点：d 从 prev_d 线性变到 d，在 FORK_CLEAR 处切开
			var t := 0.0
			if absf(prev_d - d) > 1e-6:
				t = clampf((prev_d - FORK_CLEAR) / (prev_d - d), 0.0, 1.0)
			var cut := prev_q.lerp(q, t)
			if inside:
				# 进了别人的走廊 → 这一段到此为止
				if cur.size() >= 2:
					cur.append(cut)
					runs.append(cur)
				cur = []
			else:
				# 出了别人的走廊 → 从切点开始新的一段
				cur = [cut]
		if not inside:
			cur.append(q)
		prev_q = q
		prev_d = d
		prev_inside = inside
	if cur.size() >= 2:
		runs.append(cur)
	return runs


## 弦的最大偏离（米）：折线上 run[j]..run[j2] 之间的点，到弦 run[j]—run[j2] 的最大距离。
##
## 用来判断「这一段能不能用一根直板铺掉」——
## 急弯处弦会切进弯里，弯上的采样点就没人管了（墙上留洞）。
static func _chord_deviation(run: Array, j: int, j2: int) -> float:
	var a: Vector2 = run[j]
	var b: Vector2 = run[j2]
	var dv := b - a
	var l := dv.length()
	if l < 1e-6:
		return 0.0
	var worst := 0.0
	for k in range(j + 1, j2):
		var p: Vector2 = run[k]
		var t := clampf((p - a).dot(dv) / (l * l), 0.0, 1.0)
		worst = maxf(worst, (a + dv * t).distance_to(p))
	return worst


## 把一段偏移折线用弦铺满：一段 = 折线上两个顶点之间的弦，
## 相邻段共用端点（最后一段按剩余长度收短）。
static func _place_run(run: Array, spacing: int, yaw_follow: bool, sink: float,
		follow_slope: bool, seg_len: float, heights: PackedFloat32Array, res: int,
		world_size: float, xforms: Array[Transform3D]) -> void:
	var m := run.size()
	if m < 2:
		return
	var j := 0
	while j < m - 1:
		var j2 := mini(j + maxi(spacing, 1), m - 1)
		# 弦比折线短：急弯处「两个采样点之间的那个点」会落在弦**外面**，
		# 墙上就留一个洞（test_track_enclosure 判的就是这个）。
		# 偏差超过 CHORD_TOL 就把这一段缩短成 1 个采样点，让折线自己贴着走。
		while j2 > j + 1 and _chord_deviation(run, j, j2) > CHORD_TOL:
			j2 -= 1
		var a: Vector2 = run[j]
		var b: Vector2 = run[j2]
		var dv := b - a
		var length := dv.length()
		if length < 0.05:
			j = j2
			continue
		dv /= length
		var mid := (a + b) * 0.5
		var yaw := atan2(dv.x, dv.y)
		var basis := Basis(Vector3.UP, yaw) if yaw_follow else Basis.IDENTITY
		if yaw_follow and follow_slope and seg_len > 0.0:
			basis = _slope_basis(heights, res, world_size,
				Vector3(mid.x, 0.0, mid.y), Vector3(dv.x, 0.0, dv.y), length)
		if seg_len > 0.0:
			# 模型长度缩到弦长：直板正好铺满这一段弦（缩放只作用在长度轴上）
			var s := length / seg_len
			basis = Basis(basis.x, basis.y, basis.z * s)
		var h := WorldGen.sample_height(heights, res, world_size, mid.x, mid.y)
		xforms.append(Transform3D(basis, Vector3(mid.x, h - sink, mid.y)))
		j = j2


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
## 赛道两侧统一是**围栏**：连续、撞不烂，车只能在墙里跑。
## 风格由地图文件选（MapDef.fence_style）：铁栅栏 / 实体围墙。
## 以前还有第二种「木栅栏」（间隔排布、撞得够狠能撞断、撞断后车能冲出去），
## 现在整套撞断机制删掉了 —— 围栏撞不烂，各种拦车物不再并存。
##
## fence_style 是围栏风格 id（见 FENCE_STYLE_IDS），认不出来会退回铁栅栏。
static func prop_types(lib: MaterialLib, seed_v: int, world_size: float, heights: PackedFloat32Array, res: int, path: TrackPath, fence_style: String = "railing") -> Array:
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

	# 围栏：赛道两侧的围墙。
	#
	# 离中线 6.0 m：路面平直区是 4.0 m（半宽），橙色边线到 5.0 m，
	# 围栏落在路肩碎石带上（6.3 m 为中心）。AI 跑弯时车边最远到 4.8 m，
	# 留 1.2 m 余量 —— 太近 AI 会一路蹭墙，太远就失去「关住车」的意义。
	# 可跑走廊 12 m，比原来 8 m 的路面宽出一半，顺带解决「赛道太窄」。
	#
	# 撞不烂：撞上去车被弹开，弹开的力度随撞上去的速度变
	# （碰撞体给了 bounce，靠物理引擎按速度算冲量）。
	out.append(fence_spec(fence_style, lib, hs, rs, ws, pt))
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
