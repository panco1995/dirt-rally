class_name CarModel
extends RefCounted
## 载入车模，拆成「车身 + 4 个轮子」，并换算到游戏坐标系。
##
## 游戏坐标系：**Y 向上、车头 -Z、地面 y=0**（车头 -Z 是 RallyCar 的约定）。
##
## 车模全部来自 BlendKit 下载的开源车模（bk_assets/models/cars/），
## 各家的坐标系不一样：宝马 E30 车头朝 +Z，保时捷 911 车头朝 -Z，
## 奥迪 RS6 整辆车沿 X 轴排。所以要：
##   · 靠 yaw 绕 Y 轴转正（把车头转到 -Z）；
##   · 轮子从几何里认出来（见 _load_model）。
##
## 车身不是「一块网格」而是**一组零件**（body_parts）：
##   外部车模的零件本身就是几十个网格节点，全烘成一块要把上百万个顶点复制两遍
##   （慢、占内存）。零件保持原样，只在必要的时候（拆轮子）才重建。
##
## 所有车归一后的车长（米）。
##
## 为什么按**车长**归一而不是按轴距或轮半径：
##   整个世界（路肩标柱的位置、围栏的间距、AI 的走线、道具的间距）都是按
##   原来那台 3.90 m 的方块车调的。车模原生长 4.2~5.1 m，直接放进去的话：
##     · AI 的走线更飘（实测横向偏移从 3.6 m 涨到 4.4 m）
##     · 车尾会扫到离中线 4.6 m 的路肩标柱，撞上就急减速，
##       三台 AI 挤成一团被「前车限速」压到 4~7 m/s 爬行（圈数从 5.5 掉到 3.9）
##   按车长归一到 3.90 m，尺寸跟旧车一致，上面这些全部回到原来的状态。
const TARGET_LENGTH := 3.90

## 驾驶座视线的机位（**车身局部坐标**：x = 右，y = 上，z = 后；车头 -Z）。
##
## 数值不是拍脑袋填的，是从车模的**方向盘位置**推出来的。
## 先用脚本量出三个车模归一到游戏坐标之后的方向盘中心（y 是离地高度）：
##   E30  (-0.298, 0.687, -0.495)
##   911  (-0.320, 0.658, -0.309)
##   RS6  (-0.334, 0.681, -0.448)
## 眼睛 = 方向盘中心 +（往上 0.25，往后 0.32）：
##   往后 0.32 m —— 躯干从方向盘到眼睛的距离。
##   往上 0.25 m —— **眼睛要够高才看得见路**。
##     实测三台车的仪表台上沿都在 y ≈ 0.80~0.81，眼睛比它只高 0.20 m 时，
##     仪表台占了画面下半 43%，前方路面只剩一条窄带；
##     抬到 0.25 m 之后路带宽了快一倍，方向盘仍然完整在画面里。
##     定这个值是**看截图定的**，不是算出来的 —— 仪表台占多少画面
##     取决于透视，公式给不出「看着对」。
##
## 三台车归一后车长一样（3.90 m），方向盘横向位置也几乎一致
## （x ≈ -0.32，都是左舵），差的主要是 z（座舱在车上的前后位置）：
## 911 是中置引擎，驾驶座最靠后；E30 是前置，方向盘离车头最近。
const DRIVER_EYE := {
	"res://bk_assets/models/cars/bmw-e30-car/bmw-e30-car_gltf_godot.glb":
		Vector3(-0.30, 0.94, -0.18),
	"res://bk_assets/models/cars/car-004-pourche-911-3d-model/car-004-pourche-911-3d-model_gltf_godot.glb":
		Vector3(-0.32, 0.91, 0.01),
	"res://bk_assets/models/cars/car-006-audi-rs6-avant-2020/car-006-audi-rs6-avant-2020_gltf_godot.glb":
		Vector3(-0.33, 0.93, -0.13),
}
## 车型表里没有的车用这个兜底（左舵、方向盘后 0.32 m、离地 0.93 m）。
## 跟 E30 的值几乎一样 —— 归一后车长一样，驾驶座位置也就差不多。
const DRIVER_EYE_DEFAULT := Vector3(-0.32, 0.93, -0.13)

## 方向盘登记表：车模路径 → {axis: 转轴, nodes: 要跟着转的网格节点, driver: 驾驶员参数}
##
## 为什么要逐车登记（量出来的，不是猜的）：
##   三个车模的方向盘既没有规律的名字，也没有一样的倾角：
##     E30  节点叫 "Torus"，转向柱往后仰 34°，而且**倾角烘进了网格顶点**
##           （节点的变换本身一点旋转都没有 —— 用节点的局部轴去量才对）
##     911  节点叫 "Steer"，转向柱竖直（盘面垂直于 Z 轴，轮心在节点原点后方 7 cm）
##     RS6  节点叫 "Wheels"（是方向盘，不是轮子），仰 14°
##   所以：既不能靠节点名猜，也不能用**世界轴** ——
##   世界轴跟车身姿态无关，转车的时候方向盘会「摆」而不是「转」。
##
## axis 是**第一个节点自己的局部轴**（节点局部，不是车体局部）：
##   车模整体怎么摆（yaw）、怎么归一缩放，都不影响它。
##   约定：轴**指向驾驶员**，于是绕轴正角度 = 从驾驶员看逆时针 = 左转，
##   跟 GEVP 的「steering_input > 0 = 左转」对得上（见 RallyCar）。
##
## nodes 可以有多个：它们一起绕同一条轴转。
##   E30 的方向盘是「轮圈 + 轮毂上的 BMW 标」两个节点 ——
##   只转轮圈的话那个标会留在原地，看着像标自己在转。
##
## driver 是驾驶员的参数（见 DriverRig）：
##   scale 人物缩放。**必须缩**：车的座舱只有实车的 ~2/3
##         （方向盘离视线 0.32 m，真车 0.55~0.65 m），
##         1:1 放一个 1.59 m 的人进去，手够不到轮圈。
##   lean  上身前倾角（弧度）。绕**髋关节**转，腿才不会跟着倒。
##         前倾是**节点旋转**做的（素材的骨骼链分叉，
##         只有 DEF-spine 在躯干那条链上，改它头和手臂不会跟着动）。
const STEERING_WHEEL := {
	"res://bk_assets/models/cars/bmw-e30-car/bmw-e30-car_gltf_godot.glb":
		{"axis": Vector3(0.0, 0.559, -0.829), "nodes": ["Torus", "Logo_004"],
			"driver": {"scale": 0.85, "lean": 0.12}},
	"res://bk_assets/models/cars/car-004-pourche-911-3d-model/car-004-pourche-911-3d-model_gltf_godot.glb":
		{"axis": Vector3(0.0, 0.0, 1.0), "nodes": ["Steer"],
			"driver": {"scale": 0.85, "lean": 0.12}},
	"res://bk_assets/models/cars/car-006-audi-rs6-avant-2020/car-006-audi-rs6-avant-2020_gltf_godot.glb":
		{"axis": Vector3(0.0, 1.0, 0.0), "nodes": ["Wheels"],
			"driver": {"scale": 0.85, "lean": 0.12}},
}


## 缓存：同一份模型只拆一次（拆网格不便宜，主菜单预览 + 4 台车会重复用到）
static var _cache: Dictionary = {}


## 单个轮子的规格
class WheelSpec:
	var center: Vector3 = Vector3.ZERO   ## 轮心（游戏坐标，地面 y=0）
	var radius: float = 0.0               ## 轮胎半径（米）
	var width: float = 0.0                ## 轮胎宽度（米）
	var mesh: ArrayMesh = null            ## 已居中的单轮网格（轴向 X，轮心在原点）
	var front: bool = false               ## 前轮？
	var left: bool = false                ## 左轮？（车头朝 -Z 时左侧是 -X）


## 方向盘的规格（从车模里量出来的）
class SteeringSpec:
	var parts: Array = []                ## [{mesh: Mesh, xform: Transform3D}] —— 要跟着转的零件
	var pivot := Vector3.ZERO             ## 盘心（车身局部，旋转的枢轴）
	var axis := Vector3.UP                ## 转轴（车身局部，单位向量，指向驾驶员）
	var rim_radius := 0.15                ## 轮圈半径（米）—— 驾驶员的手要握在这个圆上
	var driver_scale := 0.0               ## 驾驶员缩放（0 = 这台车不配驾驶员）
	var driver_lean := 0.0                ## 驾驶员上身前倾角（弧度）


var body_parts: Array = []               ## [{mesh: Mesh, xform: Transform3D}] —— 车身零件
var body_aabb: AABB = AABB()             ## 车身包围盒（游戏坐标）
var wheels: Array = []                   ## Array[WheelSpec]，4 个
var source := ""                         ## 来源文件（写进 README 的致谢用）
## 驾驶座视线的机位（车身局部坐标，见 DRIVER_EYE）。
## 零向量 = 这台车没登记过驾驶座机位，相机那边会退回默认值。
var driver_eye := Vector3.ZERO
## 方向盘（见 STEERING_WHEEL）。为 null = 这台车没登记方向盘。
var steering_wheel: SteeringSpec = null


## 生成一个「只用来显示」的整车节点：车身 + 四个轮子，没有物理。
##
## 选车页的预览要用它 —— 预览不需要 VehicleBody3D、悬挂、扬尘粒子那些，
## 建一套完整的物理车去预览纯属浪费（而且物理车一进场景就开始掉重力）。
##
## paint：车漆染色规格（见 CarPaint）。菜单预览和实车用的是同一套，
## 所以预览里看到的颜色就是赛道上看到的颜色。
func build_display_node(paint: Dictionary = {}) -> Node3D:
	var root := Node3D.new()
	root.name = "CarDisplay"
	for i in body_parts.size():
		var part: Dictionary = body_parts[i]
		var mi := MeshInstance3D.new()
		mi.name = "Body%d" % i
		mi.mesh = part["mesh"]
		mi.transform = part["xform"]
		CarPaint.apply(mi, paint)
		CarGlass.apply(mi)
		root.add_child(mi)
	for w in wheels:
		var spec := w as WheelSpec
		if spec.mesh == null:
			continue
		var mi := MeshInstance3D.new()
		mi.name = "Wheel"
		mi.mesh = spec.mesh
		mi.position = spec.center
		root.add_child(mi)
	# 方向盘：预览里是静止的（没有转向输入），但必须**在** ——
	# 少了它，选车页看到的车跟赛道上那台就不是同一台了。
	if steering_wheel != null:
		var sw := SteeringWheelVisual.new()
		sw.name = "SteeringWheel"
		sw.setup(steering_wheel.parts, steering_wheel.pivot, steering_wheel.axis)
		root.add_child(sw)
	return root


## 取一份车模（带缓存）。path 指向 glb。
## yaw：绕 Y 轴转多少度能把车头摆到 -Z（各家车模的朝向不一样，见文件头）。
static func get_model(path: String, yaw_deg: float = 0.0) -> CarModel:
	var key := "%s|%.2f" % [path, yaw_deg]
	if _cache.has(key):
		return _cache[key]
	var m := CarModel.new()
	m._load(path, yaw_deg)
	_cache[key] = m
	return m


func _load(path: String, yaw_deg: float) -> void:
	var packed := load(path) as PackedScene
	if packed == null:
		push_error("车模载入失败：%s" % path)
		return
	var inst := packed.instantiate()
	source = path

	# 驾驶座机位：按车模路径查表。查不到就用兜底值并提醒一句 ——
	# 驾驶座视角会坐到一个不在座椅上的位置，很显眼但不容易联想到是配置缺了。
	driver_eye = DRIVER_EYE.get(path, DRIVER_EYE_DEFAULT)
	if not DRIVER_EYE.has(path):
		push_warning("车模 %s 没登记驾驶座机位，驾驶座视角用兜底值 %s" % [
			path.get_file(), str(driver_eye)])

	# 收齐所有网格节点及其相对模型根的变换
	var entries: Array = []
	_collect(inst, Transform3D.IDENTITY, entries)
	inst.free()

	_load_model(entries, yaw_deg)

	if wheels.size() != 4:
		push_warning("车模 %s 只认出 %d 个轮子（应该是 4 个）：%s" % [
			path.get_file(), wheels.size(), source])

	_normalize()


# ---------------------------------------------------------------- 载入车模

## 下载的车模：坐标系要转，轮子要自己认。
##
## 认轮子的思路（**不靠节点名**）：
##   节点名靠不住 —— BMW 的后轮节点叫「Front Wheel.001」，保时捷的轮胎叫「Tire」
##   （名字里根本没有 wheel），奥迪的方向盘还叫「Wheels」。
##   所以改成看**几何**：
##     1. 先按包围盒筛出「贴着地面 + 在车身两侧」的节点（轮子只可能在这儿）；
##     2. 把这些节点按连通性拆成碎块；
##     3. 扁盘状（轴向薄、侧视接近圆）、半径在合理范围的碎块就是**轮子本体**；
##     4. 位置挨得近的本体归并成一只轮子（左右轮 + 前后轮）；
##     5. 挨着轮心的碎块（轮辐 / 轮辋 / 刹车盘）算进这只轮子，跟着一起转。
func _load_model(entries: Array, yaw_deg: float) -> void:
	# 车摆正：绕 Y 轴转 yaw，车头到 -Z
	var root := Transform3D(Basis(Vector3.UP, deg_to_rad(yaw_deg)), Vector3.ZERO)
	var half_width := 0.0
	var ground := INF
	for e in entries:
		var xf: Transform3D = root * e["xform"]
		e["xform"] = xf
		e["aabb"] = _world_aabb(e["mesh"], xf)
		var a: AABB = e["aabb"]
		half_width = maxf(half_width, absf(a.position.x) + a.size.x)
		ground = minf(ground, a.position.y)

	# 候选节点：贴着地面 + 够到车身两侧
	var candidates: Array = []
	for e in entries:
		var a: AABB = e["aabb"]
		if a.position.y > ground + GEOM_MAX_LOW:
			continue
		if absf(a.position.x) + a.size.x < half_width * GEOM_SIDE_RATIO:
			continue
		e["candidate"] = true
		candidates.append(e)

	# 方向盘：从车身零件里摘出来
	#
	# 必须摘出来 —— 留在 body_parts 里就是一份**不会转的副本**，
	# 跟真正在转的那份重叠在一起（Z-fighting），转起来还能看见两个方向盘。
	var sw_cfg: Dictionary = STEERING_WHEEL.get(source, {})
	var sw_nodes: Array = sw_cfg.get("nodes", [])
	var sw_parts: Array = []
	var sw_pivot := Vector3.ZERO
	var sw_axis := Vector3.UP
	# 枢轴和转轴都以**登记表里的第一个节点**（盘身）为基准。
	# 不能用「遍历时第一个碰到的节点」—— 树里的顺序跟登记表无关：
	# E30 的 "Logo_004"（轮毂上的 BMW 标）就排在 "Torus"（轮圈）前面，
	# 拿它当基准的话枢轴会偏到轮毂标上，转轴也会用错节点的那套基向量。
	var sw_ref := str(sw_nodes[0]) if not sw_nodes.is_empty() else ""
	for e in entries:
		var nm := str(e["name"])
		if not sw_nodes.has(nm):
			continue
		var xf: Transform3D = e["xform"]
		if nm == sw_ref:
			# 枢轴 = 盘身节点的**局部包围盒中心**，不是节点原点。
			# 911 的方向盘网格偏在原点后方 7 cm，用原点当枢轴的话
			# 方向盘转起来会一边转一边往外飘。
			var lb: AABB = (e["mesh"] as Mesh).get_aabb()
			sw_pivot = xf * lb.get_center()
			# 轴是**节点自己的局部轴**，换算到车身坐标：
			# 这样车模整体怎么摆（yaw）、怎么缩放都不影响它。
			var axis_local: Vector3 = sw_cfg.get("axis", Vector3.UP)
			sw_axis = (xf.basis * axis_local).normalized()
		sw_parts.append({"mesh": e["mesh"], "xform": xf})
	if not sw_parts.is_empty():
		var sw := SteeringSpec.new()
		sw.parts = sw_parts
		sw.pivot = sw_pivot
		sw.axis = sw_axis
		# 轮圈半径：离转轴最远的顶点到轴的距离。
		# 驾驶员的手要握在这个圆上（见 DriverRig），所以得量出来。
		var rim := 0.0
		for p in sw_parts:
			var pm: Mesh = p["mesh"]
			var px: Transform3D = p["xform"]
			for si in pm.get_surface_count():
				var arr := pm.surface_get_arrays(si)
				for v in arr[Mesh.ARRAY_VERTEX]:
					var w: Vector3 = px * v
					rim = maxf(rim, (w - sw_pivot).cross(sw_axis).length())
		sw.rim_radius = rim
		var drv: Dictionary = sw_cfg.get("driver", {})
		sw.driver_scale = float(drv.get("scale", 0.0))
		sw.driver_lean = float(drv.get("lean", 0.0))
		steering_wheel = sw

	# 候选节点拆成碎块
	var blobs: Array = []
	for e in candidates:
		var baked := _bake(e["mesh"], e["xform"])
		for b in _connected_blobs(baked):
			b["node"] = str(e["name"])
			b["id"] = blobs.size()
			blobs.append(b)

	# 轮子本体 → 归并成 4 只轮子
	var hubs: Array = []
	for b in blobs:
		if _is_hub(b["aabb"]):
			hubs.append(b)
	var groups := _cluster_hubs(hubs)

	# 轮子吃掉的碎块要从车身上拿掉（不然轮子会在身上留一份不会转的副本）
	var used: Dictionary = {}
	for g in groups:
		var spec := _build_wheel(g, blobs)
		if spec == null:
			continue
		wheels.append(spec)
		for id in g["taken"]:
			used[id] = true

	# 车身：候选节点里没被轮子吃掉的碎块重新拼一块，其余节点原样保留
	for e in entries:
		var eid := str(e["name"])
		if sw_nodes.has(eid):
			continue   # 方向盘单独走，不留在车身上
		if not bool(e.get("candidate", false)):
			body_parts.append({"mesh": e["mesh"], "xform": e["xform"]})
			continue
		var rest: Array = []
		var eaten := false
		for b in blobs:
			if str(b["node"]) != eid:
				continue
			if used.has(int(b["id"])):
				eaten = true
				continue
			rest.append(b)
		if not eaten:
			# 这个节点一点轮子零件都没有 → 原样留着，不用重拼
			body_parts.append({"mesh": e["mesh"], "xform": e["xform"]})
			continue
		var mesh := _build_mesh(rest)
		if mesh != null and mesh.get_surface_count() > 0:
			body_parts.append({"mesh": mesh, "xform": Transform3D.IDENTITY})

	# 车身包围盒
	var box := AABB()
	var started := false
	for part in body_parts:
		var a := _world_aabb(part["mesh"], part["xform"])
		if not started:
			box = a
			started = true
		else:
			box = box.merge(a)
	body_aabb = box


## 归并轮子本体：位置挨得近的算同一只轮子。
##
## 为什么要归并：一只轮子常常由好几块组成（轮胎本体 + 内外侧胎壁 + 轮辋），
## 每一块的中心都略有偏差，直接一块当一只轮子会算出 8 只轮子。
static func _cluster_hubs(hubs: Array) -> Array:
	var groups: Array = []
	for h in hubs:
		var c: Vector3 = h["aabb"].get_center()
		var placed := false
		for g in groups:
			var gc: Vector3 = g["center"]
			if Vector2(gc.x - c.x, gc.z - c.z).length() < GEOM_CLUSTER:
				g["members"].append(h)
				g["center"] = _members_center(g["members"])
				placed = true
				break
		if not placed:
			groups.append({"center": c, "members": [h]})
	# 多于 4 组（认出了刹车盘之类）→ 只留轮子本体最大的 4 组
	if groups.size() > 4:
		groups.sort_custom(func(a, b): return _group_radius(a) > _group_radius(b))
		groups = groups.slice(0, 4)
	return groups


## 一只轮子：算轮心 / 半径，把挨着的碎块拼成轮子网格。
static func _build_wheel(group: Dictionary, blobs: Array) -> WheelSpec:
	var members: Array = group["members"]
	if members.is_empty():
		return null
	# 本体 = 半径最大的那块（轮胎）
	var hub: Dictionary = members[0]
	for m in members:
		if _blob_radius(m["aabb"]) > _blob_radius(hub["aabb"]):
			hub = m
	var radius := _blob_radius(hub["aabb"])
	var hub_center: Vector3 = hub["aabb"].get_center()

	# 轮心的 x 用整组的并包围盒（轮胎是扁的，外胎壁和轮辋分居两侧，
	# 取并包围盒的中点才是轮子的中面）；y/z 用本体（轮胎盘）的中心
	#
	# ⚠️ 并包围盒不能从空 AABB() 起头 merge —— 空 AABB 的原点在 (0,0,0)，
	# merge 会把原点也并进去，包围盒凭空长出一截（轮心会被拉到车中间）。
	var box: AABB = members[0]["aabb"]
	for m in members:
		box = box.merge(m["aabb"])
	var center := Vector3(box.get_center().x, hub_center.y, hub_center.z)

	# 归进来的碎块：轮辐 / 轮辋 / 刹车盘 —— 挨着轮心、尺寸不超过轮胎的
	var taken: Array = []
	var picked: Array = []
	for m in members:
		taken.append(int(m["id"]))
		picked.append(m)
	var nodes := {}
	for m in members:
		nodes[str(m["node"])] = true
	for b in blobs:
		if taken.has(int(b["id"])):
			continue
		if not _is_hub(b["aabb"]) and not nodes.has(str(b["node"])):
			continue   # 别家节点的碎片不乱认（车身上的零件会跟着轮子转起来）
		if _blob_radius(b["aabb"]) > radius * GEOM_FRAG_R:
			continue
		var bc: Vector3 = b["aabb"].get_center()
		if Vector2(bc.y - center.y, bc.z - center.z).length() > radius * GEOM_FRAG_D:
			continue
		if absf(bc.x - center.x) > maxf(0.10, box.size.x * 0.5 + 0.08):
			continue
		taken.append(int(b["id"]))
		picked.append(b)

	group["taken"] = taken
	var mesh := _build_mesh(picked)
	if mesh == null:
		return null
	var spec := WheelSpec.new()
	spec.center = center
	spec.radius = radius
	spec.width = box.size.x
	spec.front = center.z < 0.0    ## 车头 -Z → 前轮 z 为负
	spec.left = center.x < 0.0      ## 车头 -Z → 左侧 -X
	spec.mesh = _bake(mesh, Transform3D(Basis.IDENTITY, -center))
	return spec


# ---------------------------------------------------------------- 归一

## 归一尺寸 + 贴地：所有车统一车长，轮子接地点落在 y=0。
func _normalize() -> void:
	# 先把车身包围盒算出来（缩放比例是按车长算的）
	_refresh_body_aabb()
	if body_aabb.size.z > 0.01:
		_apply_scale(TARGET_LENGTH / body_aabb.size.z)
	if not wheels.is_empty():
		var lowest := INF
		for s in wheels:
			lowest = minf(lowest, s.center.y - s.radius)
		var dy := -lowest
		if absf(dy) > 0.0001:
			_shift(Vector3(0, dy, 0))


## 等比缩放整车（车身零件的变换 + 轮心 + 轮半径）
func _apply_scale(s: float) -> void:
	for part in body_parts:
		part["xform"] = Transform3D(Basis.from_scale(Vector3(s, s, s)), Vector3.ZERO) * part["xform"]
	for w in wheels:
		w.center *= s
		w.radius *= s
		w.width *= s
		w.mesh = _bake(w.mesh, Transform3D(Basis.from_scale(Vector3(s, s, s)), Vector3.ZERO))
	# 方向盘跟着一起缩放 —— 缩放是均匀的，所以转轴方向不受影响
	if steering_wheel != null:
		for p in steering_wheel.parts:
			p["xform"] = Transform3D(Basis.from_scale(Vector3(s, s, s)), Vector3.ZERO) * p["xform"]
		steering_wheel.pivot *= s
	_refresh_body_aabb()


## 整体上移/平移，让轮子接地点贴地
func _shift(delta: Vector3) -> void:
	for part in body_parts:
		part["xform"] = Transform3D(Basis.IDENTITY, delta) * part["xform"]
	for w in wheels:
		w.center += delta
	if steering_wheel != null:
		for p in steering_wheel.parts:
			p["xform"] = Transform3D(Basis.IDENTITY, delta) * p["xform"]
		steering_wheel.pivot += delta
	_refresh_body_aabb()


func _refresh_body_aabb() -> void:
	var box := AABB()
	var started := false
	for part in body_parts:
		var a := _world_aabb(part["mesh"], part["xform"])
		if not started:
			box = a
			started = true
		else:
			box = box.merge(a)
	body_aabb = box


# ---------------------------------------------------------------- 几何工具

## 外部车模的轮子识别阈值
const GEOM_SIDE_RATIO := 0.7   ## 候选节点要够到车身半宽的这个比例
const GEOM_MAX_LOW := 0.25     ## 候选节点底面离地的高度上限（米）
const GEOM_HUB_R_MIN := 0.15   ## 轮子本体半径下限
const GEOM_HUB_R_MAX := 0.50   ## 轮子本体半径上限
const GEOM_CLUSTER := 0.40     ## 同一只轮子的碎块归并距离（米）
const GEOM_FRAG_R := 1.15      ## 碎块半径上限（相对轮胎半径）
const GEOM_FRAG_D := 1.20      ## 碎块离轮心的距离上限（相对轮胎半径）


## 扁盘状 + 半径合理 → 轮子本体
static func _is_hub(a: AABB) -> bool:
	var r := maxf(a.size.y, a.size.z) * 0.5
	if r < GEOM_HUB_R_MIN or r > GEOM_HUB_R_MAX:
		return false
	if a.size.x > r * 1.1:
		return false                          ## 轮轴方向要薄
	return absf(a.size.y - a.size.z) <= r * 0.5   ## 侧视要接近圆


static func _blob_radius(a: AABB) -> float:
	return maxf(a.size.y, a.size.z) * 0.5


static func _members_center(members: Array) -> Vector3:
	var s := Vector3.ZERO
	for m in members:
		s += m["aabb"].get_center()
	return s / members.size()


static func _group_radius(group: Dictionary) -> float:
	var r := 0.0
	for m in group["members"]:
		r = maxf(r, _blob_radius(m["aabb"]))
	return r


## 碎块的身份：同一个节点的同一个 surface 算同一块料
static func _blob_key(b: Dictionary) -> String:
	return "%s#%d" % [str(b.get("node", "")), int(b["surface"])]


## 网格的包围盒（换过坐标）
static func _world_aabb(mesh: Mesh, xform: Transform3D) -> AABB:
	var a := mesh.get_aabb()
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for i in 8:
		var c := Vector3(
			a.position.x if i & 1 else a.position.x + a.size.x,
			a.position.y if i & 2 else a.position.y + a.size.y,
			a.position.z if i & 4 else a.position.z + a.size.z)
		var w := xform * c
		mn = mn.min(w)
		mx = mx.max(w)
	if mn.x == INF:
		return AABB()
	return AABB(mn, mx - mn)


# ---------------------------------------------------------------- 收集 / 烘焙

static func _collect(node: Node, xform: Transform3D, entries: Array) -> void:
	var world: Transform3D = xform * node.transform
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			return
		entries.append({"name": str(node.name), "mesh": mi.mesh, "xform": world})
		return
	for c in node.get_children():
		_collect(c, world, entries)


## 把变换烘进网格顶点，输出一个可以直接当静态模型用的 ArrayMesh
static func _bake(mesh: Mesh, xform: Transform3D) -> ArrayMesh:
	var out := ArrayMesh.new()
	if mesh == null:
		return out
	var nm := xform.basis.orthonormalized().inverse().transposed()
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var verts := _arr3(arrays, Mesh.ARRAY_VERTEX)
		if verts.is_empty():
			continue
		var norms := _arr3(arrays, Mesh.ARRAY_NORMAL)
		var uvs := _arr2(arrays, Mesh.ARRAY_TEX_UV)
		var idx := _arri(arrays, Mesh.ARRAY_INDEX)
		if idx.is_empty():
			idx = PackedInt32Array()
			idx.resize(verts.size())
			for i in verts.size():
				idx[i] = i
		var nv := PackedVector3Array()
		nv.resize(verts.size())
		for i in verts.size():
			nv[i] = xform * verts[i]
		var nn := PackedVector3Array()
		if not norms.is_empty():
			nn.resize(norms.size())
			for i in norms.size():
				nn[i] = (nm * norms[i]).normalized()
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = nv
		if not nn.is_empty():
			arr[Mesh.ARRAY_NORMAL] = nn
		if not uvs.is_empty():
			arr[Mesh.ARRAY_TEX_UV] = uvs
		arr[Mesh.ARRAY_INDEX] = idx
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		out.surface_set_material(out.get_surface_count() - 1, mesh.surface_get_material(s))
	return out


## 按三角形连通性把一个 mesh 拆成碎片（跨 surface 不合并）。
## 返回 [{surface: int, arrays: Array, aabb: AABB, material: Material}]
static func _connected_blobs(mesh: Mesh) -> Array:
	var blobs: Array = []
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var verts := _arr3(arrays, Mesh.ARRAY_VERTEX)
		if verts.is_empty():
			continue
		var norms := _arr3(arrays, Mesh.ARRAY_NORMAL)
		var uvs := _arr2(arrays, Mesh.ARRAY_TEX_UV)
		var idx := _arri(arrays, Mesh.ARRAY_INDEX)
		if idx.is_empty():
			idx = PackedInt32Array()
			idx.resize(verts.size())
			for i in verts.size():
				idx[i] = i
		var parent := PackedInt32Array()
		parent.resize(verts.size())
		for i in verts.size():
			parent[i] = i
		for t in range(0, idx.size(), 3):
			_union(parent, idx[t], idx[t + 1])
			_union(parent, idx[t], idx[t + 2])
		# 按根分桶
		var groups := {}
		for t in range(0, idx.size(), 3):
			var r := _find(parent, idx[t])
			if not groups.has(r):
				groups[r] = []
			groups[r].append_array([idx[t], idx[t + 1], idx[t + 2]])
		for r: int in groups:
			var tris: PackedInt32Array = PackedInt32Array(groups[r])
			var used := {}
			for v in tris:
				used[v] = true
			var vlist: Array = used.keys()
			vlist.sort()
			var remap_v := {}
			var nv := PackedVector3Array()
			var nn := PackedVector3Array()
			var nuv := PackedVector2Array()
			for v: int in vlist:
				remap_v[v] = nv.size()
				nv.append(verts[v])
				if not norms.is_empty():
					nn.append(norms[v])
				if not uvs.is_empty():
					nuv.append(uvs[v])
			var ni := PackedInt32Array()
			ni.resize(tris.size())
			for i in tris.size():
				ni[i] = remap_v[tris[i]]
			var arr := []
			arr.resize(Mesh.ARRAY_MAX)
			arr[Mesh.ARRAY_VERTEX] = nv
			if not nn.is_empty():
				arr[Mesh.ARRAY_NORMAL] = nn
			if not nuv.is_empty():
				arr[Mesh.ARRAY_TEX_UV] = nuv
			arr[Mesh.ARRAY_INDEX] = ni
			blobs.append({
				"surface": s, "arrays": arr,
				"aabb": _arrays_aabb(arr),
				"material": mesh.surface_get_material(s),
			})
	return blobs



## 把一组碎片拼成一个 ArrayMesh（按「节点 + surface」分组）。
##
## 为什么要连节点一起分组：外部车模的轮子常常横跨好几个节点
## （轮胎一个节点、轮辋一个节点、刹车盘又一个），同一个 surface 编号
## 在不同节点上是不同的料，接在一起就错了。
static func _build_mesh(members: Array) -> ArrayMesh:
	if members.is_empty():
		return null
	var by_surface := {}
	for b in members:
		var key: String = _blob_key(b)
		if not by_surface.has(key):
			by_surface[key] = []
		by_surface[key].append(b)
	var mesh := ArrayMesh.new()
	var keys: Array = by_surface.keys()
	keys.sort()
	for key: String in keys:
		var arr := _merge_arrays(by_surface[key])
		if _arr3(arr, Mesh.ARRAY_VERTEX).is_empty():
			continue
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		mesh.surface_set_material(mesh.get_surface_count() - 1, by_surface[key][0]["material"])
	return mesh


## 合并同 surface 的多份 arrays（顶点接在后面，索引要偏移）
##
## ⚠️ 法线 / UV 必须**每一份都有**，而且条数跟顶点一样多，否则整个属性丢掉。
##
## 为什么这么严：只要有一份缺，合出来的数组长度就跟顶点数对不上，
## Godot 会把这块 surface 判为无效 —— 车的零件就凭空消失了，而且只在日志里
## 留一行不显眼的报错。
static func _merge_arrays(list: Array) -> Array:
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	var has_n := true
	var has_uv := true
	var kept_n := PackedVector3Array()
	var kept_uv := PackedVector2Array()
	for e in list:
		var a: Array = e["arrays"]
		var off := verts.size()
		var vs := _arr3(a, Mesh.ARRAY_VERTEX)
		verts.append_array(vs)
		var ns := _arr3(a, Mesh.ARRAY_NORMAL)
		if ns.size() == vs.size():
			kept_n.append_array(ns)
		else:
			has_n = false
		var us := _arr2(a, Mesh.ARRAY_TEX_UV)
		if us.size() == vs.size():
			kept_uv.append_array(us)
		else:
			has_uv = false
		for v in _arri(a, Mesh.ARRAY_INDEX):
			idx.append(v + off)
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = verts
	if has_n and kept_n.size() == verts.size():
		out[Mesh.ARRAY_NORMAL] = kept_n
	if has_uv and kept_uv.size() == verts.size():
		out[Mesh.ARRAY_TEX_UV] = kept_uv
	out[Mesh.ARRAY_INDEX] = idx
	return out

# ---------------------------------------------------------------- 基础工具




static func _union(parent: PackedInt32Array, a: int, b: int) -> void:
	var ra := _find(parent, a)
	var rb := _find(parent, b)
	if ra != rb:
		parent[rb] = ra


static func _find(parent: PackedInt32Array, i: int) -> int:
	var r := i
	while parent[r] != r:
		r = parent[r]
	var c := i
	while parent[c] != c:
		var nxt := parent[c]
		parent[c] = r
		c = nxt
	return r



static func _arrays_aabb(arr: Array) -> AABB:
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for v in _arr3(arr, Mesh.ARRAY_VERTEX):
		mn = mn.min(v)
		mx = mx.max(v)
	if mn.x == INF:
		return AABB()
	return AABB(mn, mx - mn)


# surface_get_arrays 里没 UV / 法线时对应槽位是 null，直接 as 转换会报
# "Invalid cast"，所以统一走这三个包装。
static func _arr3(arrays: Array, idx: int) -> PackedVector3Array:
	var v = arrays[idx]
	return v if v != null else PackedVector3Array()


static func _arr2(arrays: Array, idx: int) -> PackedVector2Array:
	var v = arrays[idx]
	return v if v != null else PackedVector2Array()


static func _arri(arrays: Array, idx: int) -> PackedInt32Array:
	var v = arrays[idx]
	return v if v != null else PackedInt32Array()
