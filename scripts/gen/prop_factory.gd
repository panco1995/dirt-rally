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


static func build_dead_tree_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0.08, 2.9, -0.05), 0.24, lib.wood_mat, 8, true, 0.11)
	b.add_cylinder(Vector3(0.08, 2.0, -0.04), Vector3(0.85, 2.7, 0.3), 0.09, lib.wood_mat, 6, true, 0.05)
	b.add_cylinder(Vector3(0.08, 2.4, -0.04), Vector3(-0.7, 3.0, -0.35), 0.08, lib.wood_mat, 6, true, 0.04)
	b.add_cylinder(Vector3(0.4, 2.8, 0.2), Vector3(0.2, 3.4, 0.9), 0.05, lib.wood_mat, 6, true, 0.02)
	return b.build()


static func build_flag_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	b.add_cylinder(Vector3(0, 0, 0), Vector3(0, 2.2, 0), 0.05, lib.metal_mat, 6)
	# 旗面加厚一点，侧面看不会退化成一条发丝般的亮线
	b.add_box(Vector3(0.45, 1.85, 0), Vector3(0.9, 0.55, 0.12), lib.banner_mat)
	return b.build()


## 油桶：竖立的圆柱 + 两道加强箍
static func build_oil_drum_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	# 高度和鼓包位置各带一点随机 —— 网格是按类共享的（MultiMesh 一份网格挂 N 个实例），
	# 所以这里随机出来的是「这一批油桶」的统一高度；同一簇内部的差异靠实例缩放 + 顶点色。
	var h := rng.randf_range(0.82, 0.96)
	b.add_cylinder(Vector3.ZERO, Vector3(0, h, 0), 0.29, lib.drum_mat, 12, true)
	for i in 2:
		var y := h * (0.34 + float(i) * 0.36)
		b.add_cylinder(Vector3(0, y - 0.03, 0), Vector3(0, y + 0.03, 0), 0.305, lib.rust_mat, 12, true)
	# 顶部倒角，避免看起来像一根纯圆柱
	b.add_cylinder(Vector3(0, h - 0.02, 0), Vector3(0, h + 0.04, 0), 0.24, lib.drum_mat, 12, true)
	return b.build()


## 废车壳：斜插在地里的车厢残骸（低多边形，远看是一团锈色剪影）
static func build_wreck_mesh(lib: MaterialLib, seed_v: int) -> ArrayMesh:
	var b := MeshBuilder.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_v
	var tilt := Basis(Vector3.RIGHT, rng.randf_range(0.12, 0.35)) * Basis(Vector3.UP, rng.randf_range(0.0, TAU))
	# 主车厢：一侧埋进地里，所以整体下沉。
	# 倒角 6 cm：这是场景里最大的盒子，90° 的硬棱会让它看着像折纸。
	b.add_box(Vector3(0, 0.52, 0), Vector3(1.72, 0.78, 3.30), lib.rust_mat, tilt, 0.5, 0.06)
	# 只剩一半的车顶
	b.add_box(Vector3(0, 0.95, 0.45), Vector3(1.52, 0.30, 1.40), lib.rust_mat, tilt, 0.5, 0.05)
	# 一个还立着的轮子
	b.add_cylinder(Vector3(-0.92, 0.34, -1.10), Vector3(-0.62, 0.34, -1.10), 0.34, lib.tire_mat, 12, true)
	# 折断的防滚架残段
	b.add_cylinder(Vector3(0.55, 0.86, 1.10), Vector3(0.55, 1.34, 1.36), 0.045, lib.metal_mat, 6)
	return b.build()


## 弯道提示牌：两根木桩 + 白底橙边的牌面。
## 跳板：楔形坡道。尺寸取 TrackPath 的 JUMP_* 常量，
## 摆放变换（朝向、路面坡度、往下埋 3 cm）由 TrackPath.jump_xform() 给。
static func build_jump_ramp_mesh(lib: MaterialLib) -> ArrayMesh:
	var mb := MeshBuilder.new()
	mb.add_wedge(TrackPath.JUMP_WIDTH, TrackPath.JUMP_HEIGHT, TrackPath.JUMP_LENGTH, lib.ramp_mat)
	return mb.build()


## 牌面法线垂直于赛道切线（由 corner_boards 的 yaw 决定），司机正面看得到；
## 立在急弯外侧，告诉玩家「前面要拐了」。
static func build_arrow_board_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	# 两根木桩
	for sx: float in [-0.42, 0.42]:
		b.add_cylinder(Vector3(sx, 0, 0), Vector3(sx, 1.55, 0), 0.055, lib.wood_mat, 6)
	# 牌面：白底 + 顶部一条橙色横条（代替箭头，几何简单且远看够醒目）
	# 倒角很小（板只有 6 cm 厚），但棱上的高光断裂一眼就能看出来。
	b.add_box(Vector3(0, 1.30, 0), Vector3(1.20, 0.62, 0.06), lib.board_mat, Basis.IDENTITY, 0.5, 0.018)
	b.add_box(Vector3(0, 1.52, 0), Vector3(1.20, 0.18, 0.07), lib.marker_mat, Basis.IDENTITY, 0.5, 0.015)
	b.add_box(Vector3(0, 1.08, 0), Vector3(1.20, 0.10, 0.07), lib.marker_mat, Basis.IDENTITY, 0.5, 0.015)
	return b.build()


## 木栅栏：一段两桩一横杆
## 木栅栏的一段（2.3 m 长，两根横梁 + 两根立柱）。
##
## ⚠️ 长轴必须在**局部 Z**，不能是 X。
## `along_path` 的 yaw_follow 让局部 Z 对齐赛道切线（局部 X 是横跨赛道的方向），
## 早先栅栏的长轴在 X，于是每段栅栏都是**垂直插在路边**的 —— 一排栅栏像栅栏牙。
## 改成 Z 之后才是沿着赛道铺过去的一排。
##
## 段长是**唯一的一份**：网格、摆放时的坡度测量、门禁的基线都用它，
## 三处各写一份的话，改了网格忘了改基线，门禁就会拿错基线误判。
const FENCE_SEG_LEN := 2.30
const RAILING_SEG_LEN := 3.40


static func build_fence_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	for sz: float in [-1.1, 1.1]:
		b.add_cylinder(Vector3(0, 0, sz), Vector3(0, 1.05, sz), 0.06, lib.wood_mat, 6, true, 0.05)
	b.add_box(Vector3(0, 0.86, 0), Vector3(0.05, 0.10, FENCE_SEG_LEN), lib.wood_mat)
	b.add_box(Vector3(0, 0.48, 0), Vector3(0.05, 0.09, FENCE_SEG_LEN), lib.wood_mat)
	return b.build()


## 铁栅栏的一段（3.4 m 长）：两根横梁 + 一根立柱。
##
## 铁栅栏是**封闭赛道**的围墙：连续、撞不烂，车只能在墙里跑。
## 摆放时每隔 2 个采样点（2.68 m）放一段，段长 3.4 m，重叠 0.72 m 接得上 ——
## 段之间不能有缝，不然车能钻过去。
##
## 局部 Z 是长轴（跟赛道切线同向），理由同 build_fence_mesh。
static func build_iron_railing_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	# 不倒角：铁栅栏在峡谷图里有 1300 多段，倒角会让它的三角面翻三倍
	# （12 → 44 面/盒），而它离镜头远、横截面只有 10 cm，看不出那点高光差别。
	# 倒角只给**实例少、又看得清**的道具用。
	b.add_box(Vector3(0, 0.90, 0), Vector3(0.10, 0.22, RAILING_SEG_LEN), lib.metal_mat)
	b.add_box(Vector3(0, 0.46, 0), Vector3(0.10, 0.18, RAILING_SEG_LEN), lib.metal_mat)
	b.add_box(Vector3(0, 0.54, 0), Vector3(0.16, 1.08, 0.16), lib.metal_mat)
	return b.build()




## ─────────────────────────── 可撞断的道具 ───────────────────────────
##
## 开放赛道的木栅栏是「撞得够狠能撞断」的：低速撞上去栅栏不倒、车被弹开；
## 高速撞上去，这一段栅栏直接断掉，车冲出去 —— 但速度要打折。
##
## 实现要点：
##   1) 道具是一个 StaticBody3D + N 个 CollisionShape3D（每段栅栏一个形状），
##      MultiMesh 的实例顺序跟碰撞形状的顺序**一一对应**，
##      所以「撞到第几个形状」= 「撞到第几段栅栏」。
##   2) body_shape_entered 能拿到对方身体的形状下标 → 直接知道撞的是哪一段。
##   3) 撞断 = 把那个 CollisionShape3D 禁用 + 把对应的 MultiMesh 实例缩成 0（藏起来）。
##
## 为什么要「掉速度」：撞断栅栏不该是白给的 —— 车冲出去了，
## 但栅栏的木头卸掉的那部分动能得由车来承担，所以按 BREAK_SPEED_KEEP 打折。

## 撞断门槛（m/s）：低于这个速度栅栏不倒，车被弹开
const BREAK_SPEED := 10.0
## 感应区往**路这一侧**挪多远（米）：让「撞断」发生在真正撞上之前，
## 否则物理先把车弹停了（速度全丢），车根本冲不出去。
##
## 为什么是往里挪不是往外挪：栅栏的碰撞体就在栅栏线上，
## 感应区在碰撞体**外侧**的话，车从赛道上撞过来会**先撞上碰撞体**（速度全丢），
## 感应区永远轮不到 —— 栅栏就永远撞不断（实测高速 22 m/s 撞上去纹丝不动）。
## 往里挪 1.3 m：车头进入感应区时离碰撞体还有 1.3 m
## （38.5 m/s 下约 2 个物理帧），断栅栏时车还是满速。
const BREAK_LEAD := 1.3
## 一次撞断几段（以撞到的那段为中心，前后各这么多段）
const BREAK_SPREAD := 1
## 撞断后保留的速度比例：撞断栅栏要吃掉一部分动能
const BREAK_SPEED_KEEP := 0.6
## 朝外速度至少要占多少（占撞断门槛的比例）：必须是**朝外撞**，
## 沿着赛道蹭过去（或者骑在路肩上蹭到感应区）不算撞断
const BREAK_OUTWARD_RATIO := 0.5


## 把道具接成「可撞断」的：返回要连到 body_shape_entered 的回调。
##
## mm     道具的 MultiMesh（实例顺序跟 xforms 一致）
## body   道具的碰撞体（形状顺序跟 xforms 一致）
## xforms 摆放变换（用来知道每段在哪儿）
static func make_breakable(mm: MultiMeshInstance3D, body: StaticBody3D, xforms: Array, outward: PackedVector3Array = PackedVector3Array()) -> Area3D:
	# ⚠️ Godot 4.7 把碰撞体的 body_entered / body_shape_entered 整个删了
	# （只有 Area3D 还留着）。所以撞断的检测靠一个**感应区**：
	# 它跟碰撞体用同一批形状（形状下标一一对应），
	# body_shape_entered 的 local_shape_index 就是撞到的是第几段。
	var area := Area3D.new()
	area.name = "BreakableSensor"
	area.collision_layer = 0     ## 自己不需要被撞
	area.collision_mask = 1      ## 只监测车（layer 1）
	area.monitoring = true
	for i in xforms.size():
		var cs := body.get_child(i) as CollisionShape3D
		if cs == null or cs.shape == null:
			continue
		var scs := CollisionShape3D.new()
		scs.shape = cs.shape.duplicate()
		# 感应区往**路这一侧**挪 BREAK_LEAD：让「撞断」发生在真正撞上之前，
		# 否则物理先把车弹停了（速度全丢），车根本冲不出去。
		# 往里挪是必须的 —— 感应区在碰撞体外侧的话，车先撞碰撞体，
		# 感应区永远轮不到，栅栏就永远撞不断（见 BREAK_LEAD 的注释）。
		var xf := cs.transform
		if i < outward.size():
			xf.origin -= outward[i] * BREAK_LEAD
		scs.transform = xf
		area.add_child(scs)

	var broken := {}
	area.body_shape_entered.connect(func(_rid: RID, who: Node, _body_shape: int, local_shape: int) -> void:
		var idx := local_shape
		if idx < 0 or idx >= xforms.size() or broken.has(idx):
			return
		if who == null or not (who is RallyCar):
			return
		var car := who as RallyCar
		# 撞的速度不够 → 栅栏不倒（物理引擎已经把车弹开了）
		if car.speed < BREAK_SPEED:
			return
		# 必须是**朝外撞**：感应区挪到了路这一侧，骑在路肩上蹭过去也会碰到它，
		# 那种不算撞断（速度的方向得真的朝着栅栏外面）。
		if idx < outward.size():
			if car.linear_velocity.dot(outward[idx]) < BREAK_SPEED * BREAK_OUTWARD_RATIO:
				return
		# 一次撞断**连续几段**：只断一段的话，左右邻段还挡着，
		# 车冲进去就卡在缝里 —— 那不叫「撞断通过」。
		# 段与段之间有缝（2.3 m 的段、2.68 m 的间距），断三段能留出 ~7 m 的口子。
		for k in range(idx - BREAK_SPREAD, idx + BREAK_SPREAD + 1):
			if k < 0 or k >= xforms.size() or broken.has(k):
				continue
			broken[k] = true
			# 藏掉这一段的视觉：把实例缩成 0
			var hide := Transform3D(Basis().scaled(Vector3.ZERO), (xforms[k] as Transform3D).origin)
			mm.multimesh.set_instance_transform(k, hide)
			# 拆掉这一段的碰撞：车才能真的冲过去
			var cs2 := body.get_child(k) as CollisionShape3D
			if cs2 != null:
				cs2.disabled = true
		# 速度打折：撞断栅栏要吃掉动能
		car.linear_velocity = car.linear_velocity * BREAK_SPEED_KEEP
		car.emit_break(0.7))
	return area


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
## 枯木主干
const SHAPE_TREE := {"kind": SHAPE_CYLINDER, "radius": 0.24, "height": 2.90, "offset": Vector3(0.0, 1.45, 0.0)}
## 松树：树干 + 下层树冠，整棵当一根柱子
const SHAPE_PINE := {"kind": SHAPE_CYLINDER, "radius": 0.34, "height": 3.90, "offset": Vector3(0.0, 1.95, 0.0)}
## 灌木：一小团球
const SHAPE_BUSH := {"kind": SHAPE_SPHERE, "radius": 0.48, "height": 0.0, "offset": Vector3(0.0, 0.32, 0.0)}
## 旗帜的旗杆
const SHAPE_FLAG := {"kind": SHAPE_CYLINDER, "radius": 0.06, "height": 2.20, "offset": Vector3(0.0, 1.10, 0.0)}
## 油桶：视觉半径 0.29，碰撞略微收窄到 0.27
const SHAPE_DRUM := {"kind": SHAPE_CYLINDER, "radius": 0.27, "height": 0.92, "offset": Vector3(0.0, 0.46, 0.0)}
## 废车壳：细长的盒子。用圆柱近似会在车身两侧凭空多出两块看不见的墙，
## 玩家贴着残骸擦过去会被"空气"挡住 —— 这种细长物体必须用盒。
const SHAPE_WRECK := {"kind": SHAPE_BOX, "size": Vector3(1.62, 1.30, 3.10), "offset": Vector3(0.0, 0.62, 0.0)}
## 弯道提示牌：牌面 + 木桩整体一个扁盒，厚度方向比视觉略厚
const SHAPE_BOARD := {"kind": SHAPE_BOX, "size": Vector3(1.16, 1.62, 0.14), "offset": Vector3(0.0, 0.81, 0.0)}
## 木栅栏：横杆跨度 2.3 m 的扁盒，挡住车但不会在两端多出一圈
const SHAPE_FENCE := {"kind": SHAPE_BOX, "size": Vector3(0.14, 1.02, 2.30), "offset": Vector3(0.0, 0.51, 0.0)}
## 铁栅栏（封闭赛道的两侧围墙）。碰撞盒跟网格同尺寸，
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


## 沿赛道按里程摆一串道具（旗帜 / 木栅栏 / 铁栅栏 / 油罐车共用）。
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
	# 每段的「朝外方向」（从赛道中心指向该段的那一侧）。
	# 可撞断的道具要用它把感应区挪到外侧 —— 提前触发，车才撞得穿而不是被弹停。
	var outward := PackedVector3Array()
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
			var tan := path.tangent_at_edge(e, i)
			var right := tan.cross(Vector3.UP).normalized()
			var yaw := atan2(tan.x, tan.z)
			for side_f in sides:
				var q := p + right * (offset * side_f)
				# 分叉口留空：这一段离另一条边太近，护栏会横在岔路上
				if has_forks and path.dist_to_other(q.x, q.z, e) < FORK_CLEAR:
					continue
				var h := WorldGen.sample_height(heights, res, world_size, q.x, q.z)
				var basis := Basis(Vector3.UP, yaw) if yaw_follow else Basis.IDENTITY
				if yaw_follow and follow_slope:
					basis = _slope_basis(heights, res, world_size, q, tan, slope_len)
				xforms.append(Transform3D(basis, Vector3(q.x, h - sink, q.z)))
				# right = -basis.x（推导见 README「道具的朝向」），所以朝外方向是 -basis.x * side
				outward.append((-basis.x * signf(side_f)).normalized() if yaw_follow else right * signf(side_f))
	return {"xforms": xforms, "cols": [], "outward": outward}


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
static func _slope_basis(heights: PackedFloat32Array, res: int, world_size: float, center: Vector3, tan: Vector3, seg_len: float) -> Basis:
	var yaw := atan2(tan.x, tan.z)
	var grade := 0.0
	if seg_len > 0.01:
		var half := seg_len * 0.5
		var a := center - tan * half
		var b := center + tan * half
		var ha := WorldGen.sample_height(heights, res, world_size, a.x, a.z)
		var hb := WorldGen.sample_height(heights, res, world_size, b.x, b.z)
		grade = (hb - ha) / seg_len
	else:
		# 没给段长就量不出这段的坡度。退成水平 = 斜坡上的台阶，
		# 所以这里必须喊一声，不能静默退化。
		push_warning("PropFactory._slope_basis: 没给段长，护栏退回水平（斜坡上会变成台阶）")
	var fwd := Vector3(tan.x, grade, tan.z)
	if fwd.length_squared() < 1e-6:
		return Basis(Vector3.UP, yaw)
	fwd = fwd.normalized()
	# 局部 X：跟原来 Basis(UP, yaw) 的 X 完全一致（水平、垂直于赛道）
	var x_axis := Vector3(tan.z, 0.0, -tan.x).normalized()
	# 局部 Y = 当地地面法线：fwd × x_axis，平地时正好是 UP
	var y_axis := fwd.cross(x_axis).normalized()
	return Basis(x_axis, y_axis, fwd)


## 弯道提示牌：只立在急弯外侧，一个弯一块。
##
## 为什么按「弯道半径」而不是等间距：等间距的牌子和赛道走向无关，玩家读不出信息；
## 立在急弯外侧、只在真正需要减速的地方出现，才算是一个「提示」。
##
## 为什么用「局部极小值」而不是「间隔够远就放」：
##   radius_profile 是窗口取最小（±5 采样点），所以一个弯会连续几十个点都低于阈值。
##   按间隔取点，一个弯里只能取到零星几块，而且位置和弯心无关。
##   取局部极小值 = 每个弯恰好一块，正好立在弯心外侧。
##   min_radius  半径大于这个值就不算急弯
##   look        局部极小的比较窗口（采样点）
##   lead        提前多少个采样点立牌（司机要提前看到，不能立在弯心）
static func corner_boards(path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, offset: float = 12.0, min_radius: float = 62.0, look: int = 18, lead: int = 8) -> Dictionary:
	var xforms: Array[Transform3D] = []
	var has_forks := path.branches.size() > 0
	# 主线和每条分叉上的急弯都要立牌
	for e in path.edge_count():
		var pts := path.edge_points(e)
		var rad := path.radius_profile if e == 0 else path.branches[e - 1].radius
		var n := pts.size()
		if rad.size() != n or n == 0:
			continue
		var closed := e == 0 and path.closed
		for i in n:
			var r := rad[i]
			if r > min_radius:
				continue
			# 局部极小：左右窗口内没有更小的半径，才算这个弯的弯心
			var is_apex := true
			for j in range(1, look + 1):
				if rad[_wrap_idx(i - j, n, closed)] < r or rad[_wrap_idx(i + j, n, closed)] < r:
					is_apex = false
					break
			if not is_apex:
				continue
			# 立牌点往前挪一段：司机在弯心之前就该看到提示
			var k := _wrap_idx(i - lead, n, closed)
			var tan := path.tangent_at_edge(e, k)
			var ahead := path.tangent_at_edge(e, _wrap_idx(k + 8, n, closed))
			var right := tan.cross(Vector3.UP).normalized()
			# 赛道往 right 那边拐 → 牌子立在反方向的外侧
			var turn := (ahead - tan).dot(right)
			var side := -1.0 if turn > 0.0 else 1.0
			var q := pts[k] + right * (offset * side)
			if has_forks and path.dist_to_other(q.x, q.z, e) < FORK_CLEAR:
				continue
			var h := WorldGen.sample_height(heights, res, world_size, q.x, q.z)
			# +90°：牌面法线从「顺着赛道」转成「横着赛道」，司机正面看得到
			var yaw := atan2(tan.x, tan.z) + PI * 0.5
			xforms.append(Transform3D(Basis(Vector3.UP, yaw), Vector3(q.x, h, q.z)))
	return {"xforms": xforms, "cols": []}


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
## barrier 决定赛道两侧拦车的是什么：
##   "fence"   木栅栏（开放赛道）：间隔排布，**撞得够狠能撞断**，撞断会掉速度
##   "railing" 铁栅栏（封闭赛道）：连续、撞不烂，车只能在墙里跑
## 两种**不同时出现** —— 一张图要么木栅栏要么铁栅栏。
static func prop_types(lib: MaterialLib, seed_v: int, world_size: float, heights: PackedFloat32Array, res: int, path: TrackPath, barrier: String = "fence") -> Array:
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
		# 木栅栏：开放赛道的拦车线。
		#
		# 间隔排布（每 2 个采样点（2.68 m）一段，段长 2.3 m，缝 0.38 m）——
		# 缝比车窄，车钻不过去，只能撞。撞得够狠（见 BREAK_SPEED）能撞断，
		# 撞断后这段栅栏消失，车冲出去，但速度要打折（见 PropFactory 的撞断处理）。
		{
			"name": "Fences",
			"label": "木栅栏",
			"mesh": func() -> ArrayMesh: return build_fence_mesh(lib),
			"shape": SHAPE_FENCE,
			"place": func() -> Dictionary:
				return along_path(pt, hs, rs, ws, 6.0, 2, true, true, 1.0, 0.10, true, FENCE_SEG_LEN),
			"breakable": true,
			# 封闭赛道用铁栅栏，木栅栏就不放了（两种不同时出现）
			"only_barrier": "fence",
		},
		# 弯道提示牌：只立在急弯外侧。横向 12 m 在木栅栏（6.0 m）外侧，
		# 不会挡住冲出赛道的车。
		{
			"name": "ArrowBoards",
			"label": "弯道提示牌",
			"mesh": func() -> ArrayMesh: return build_arrow_board_mesh(lib),
			"shape": SHAPE_BOARD,
			"place": func() -> Dictionary:
				return corner_boards(pt, hs, rs, ws, 12.0, 62.0, 18, 8),
		},
		# 路肩标柱：原来贴着橙色边线排，给出赛道的垂直边界参照。
		# 现在赛道两侧都有围栏（木栅栏 / 铁栅栏，在 6.0 m），
		# 标柱夹在围栏里面就成了多余的道具 —— 看着像围栏旁边又立了一排栅栏。
		# 边界由围栏给出，标柱撤掉。
		{
			"name": "Flags",
			"label": "旗帜",
			"mesh": func() -> ArrayMesh: return build_flag_mesh(lib),
			"shape": SHAPE_FLAG,
			"place": func() -> Dictionary:
				# 开放赛道的旗杆要摆到 19 m（远）。
				# 木栅栏在 6.0 m，撞断之后车要能真的开到沙漠里去 ——
				# 旗杆要是只留在 8.2 m，正好挡在这条逃生路线中间：
				# 实测高速撞断栅栏后 2.2 m 就撞上一根旗杆，车当场停住。
				# 封闭赛道（铁栅栏）车本来出不去，旗杆留在 8.2 m 当赛道边界参照。
				return along_path(pt, hs, rs, ws, 19.0 if barrier == "fence" else 8.2, 10),
		},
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

	# 铁栅栏：封闭赛道的围墙（跟木栅栏二选一，不同时出现）。
	#
	# 离中线 6.0 m：路面平直区是 4.0 m（半宽），橙色边线到 5.0 m，
	# 栅栏落在路肩碎石带上（6.3 m 为中心）。AI 跑弯时车边最远到 4.8 m，
	# 留 1.2 m 余量 —— 太近 AI 会一路蹭墙，太远就失去「关住车」的意义。
	# 可跑走廊 12 m，比原来 8 m 的路面宽出一半，顺带解决「赛道太窄」。
	#
	# 铁的撞不烂：撞上去车被弹开，弹开的力度随撞上去的速度变
	# （碰撞体给了 bounce，靠物理引擎按速度算冲量）。
	if barrier == "railing":
		out.append({
			"name": "IronRailings",
			"label": "铁栅栏",
			"mesh": func() -> ArrayMesh: return build_iron_railing_mesh(lib),
			"shape": SHAPE_IRON_RAILING,
			"place": func() -> Dictionary:
				return along_path(pt, hs, rs, ws, 6.0, 2, true, true, 1.0, 0.10, true, RAILING_SEG_LEN),
		})

	# 拦车道具二选一：木栅栏（开放赛道）或者铁栅栏（封闭赛道），**不同时出现**。
	var filtered: Array = []
	for t: Dictionary in out:
		var only := str(t.get("only_barrier", ""))
		if not only.is_empty() and only != barrier:
			continue
		filtered.append(t)
	return filtered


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
		"deadtree":
			return {
				"name": "Trees", "label": "枯木",
				"mesh": func() -> ArrayMesh: return build_dead_tree_mesh(lib, seed_v + 3),
				"shape": SHAPE_TREE,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(70 * k_area), seed_v + 3, Vector2(0.7, 1.4), 14.0, 24.0, 0.2),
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
		"drums":
			# 油桶堆：成组的工业垃圾，给空地一点「被使用过」的痕迹
			return {
				"name": "OilDrums", "label": "油桶",
				"mesh": func() -> ArrayMesh: return build_oil_drum_mesh(lib, seed_v + 5),
				"shape": SHAPE_DRUM,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(90 * k_area), seed_v + 5, Vector2(0.9, 1.15), 12.5, 26.0, 0.16, Callable(), 0.06),
			}
		"wrecks":
			# 废车壳：最显眼的地标物，数量少但体型大
			return {
				"name": "Wrecks", "label": "废车壳",
				"mesh": func() -> ArrayMesh: return build_wreck_mesh(lib, seed_v + 6),
				"shape": SHAPE_WRECK,
				"place": func() -> Dictionary:
					return scatter(ws, hs, rs, pt, int(26 * k_area), seed_v + 6, Vector2(0.9, 1.2), 16.0, 28.0, 0.18, Callable(), 0.16),
			}
	return {}
