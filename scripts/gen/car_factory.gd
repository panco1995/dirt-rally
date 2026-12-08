class_name CarFactory
extends RefCounted
## 按车模（CarModel）拼出一台车：车身网格 / 4 个轮子 / 物理参数 / 扬尘粒子。
##
## 车模由 CarModel 从 FBX 里拆好：车身一块网格、4 个轮子各一块（已以轮心为原点）。
## 轮子的位置、半径全部来自车模本身，所以「看起来的」和「撞得到的」永远是同一份数据 ——
## 早期版本里这两者分开写死，改了轮距忘了改碰撞盒就会穿模。
##
## 坐标系跟 RallyCar 一致：Y 向上、车头 -Z、地面 y=0。

## 悬挂静态下沉量之外，轮子节点到车身原点的距离 = 轮半径 + 悬挂静长
const WHEEL_REST := RallyCar.WHEEL_REST

## 默认车型。测试 / 基准脚本不想关心选了哪台车时用它。
const DEFAULT_MODEL := "res://bk_assets/models/cars/bmw-e30-car/bmw-e30-car_gltf_godot.glb"
## 默认车型的朝向修正：BMW 车头朝 +Z，转 180° 才到 -Z
const DEFAULT_YAW := 180.0

## 碰撞盒相对车身尺寸的比例。
## x/z 收一点：车模的裙边、轮眉比主体窄，收进去撞墙的判定更接近「撞到车身」。
## y 只取下半截：车顶撞不撞无所谓，占着物理体积反而会让车在矮墙上被顶飞。
const COLLIDER_X := 0.90
const COLLIDER_Y := 0.55
const COLLIDER_Z := 0.92

## 底盘碰撞盒底面离车身原点（≈地面）的高度。
##
## 为什么不用车模自身的车底高度：这些车模的裙边压得很低
## （车底离地只有 0.20~0.27 m），而赛道是搓板路，底盘一刮地就推不動，
## AI 会卡在原地（实测 AI 长跑门禁里有一台停了 56 s）。
## 旧车是 0.38 m，这里保持一致。
const CHASSIS_CLEARANCE := 0.38


## 组装一台完整的车
static func build_car(lib: MaterialLib, model: CarModel, car_name: String = "Car") -> RallyCar:
	if model == null:
		push_error("CarFactory.build_car：车模为空")
		return null
	var car := RallyCar.new()
	car.name = car_name
	car.mass = 900.0
	car.center_of_mass_mode = VehicleBody3D.CENTER_OF_MASS_MODE_CUSTOM
	# 质心高度**跟着轮距走**。
	#
	# 为什么：抗侧倾看的是「质心离地多高」跟「轮距多宽」的比值，
	# 跟车本身的宽窄没关系。新换的三台真实车模轮距只有 1.24~1.62 m，
	# 比原来那台 1.85 m 的方块车窄一截 —— 质心还停在 0.42 的话，
	# 手刹甩尾能侧到 68°（判据是 68°，游戏判定线 78°），等于在翻车边缘。
	# 按老车的比值折算（质心离地 0.33 m ÷ 半个轮距 0.92 m ≈ 0.36），
	# 各台车的抗侧倾就一样了。
	car.center_of_mass = Vector3(0, clampf(
		RallyCar.REST_SAG + _half_track(model) * 0.36, 0.30, 0.42), 0)
	car.linear_damp = 0.0    # RallyCar._ready() 会改写成 rolling_damp
	car.angular_damp = 0.6   # 角阻尼：抑制无限甩尾，同时不掩盖手刹的甩尾角度
	car.continuous_cd = true
	car.max_contacts_reported = 4
	car.collision_layer = 1
	car.collision_mask = 1 | PropFactory.LAYER_PROP   ## 地形层 + 道具层（不扩的话车会直接穿过岩石和油桶）
	# 所有参赛车都进这个组：AI 的前车避让靠它找到「场上有哪些车」。
	# 用组而不是让 main 传数组，是为了让 AIDriver 不必知道场上有几台车、谁是谁。
	car.add_to_group(RallyCar.GROUP_RACE_CARS)

	# 碰撞盒：按车身的实际尺寸生成，但底面抬到固定的离地间隙（见 CHASSIS_CLEARANCE）
	var bb := model.body_aabb
	var shape := BoxShape3D.new()
	shape.size = Vector3(bb.size.x * COLLIDER_X, bb.size.y * COLLIDER_Y, bb.size.z * COLLIDER_Z)
	var col := CollisionShape3D.new()
	col.name = "BodyShape"
	col.shape = shape
	col.position = Vector3(0, CHASSIS_CLEARANCE + shape.size.y * 0.5, 0)
	car.add_child(col)

	# 车身网格
	#
	# 车身是一组零件（外部车模有几十个网格节点，全烘成一块要把上百万个顶点
	# 复制两遍）。零件挂在一个叫 "Body" 的容器节点下 —— 名字不能改：
	# 第一人称视角要靠它把车身整个藏起来（见 RallyCar.set_body_visible）。
	if not model.body_parts.is_empty():
		var body_root := Node3D.new()
		body_root.name = "Body"
		car.add_child(body_root)
		for i in model.body_parts.size():
			var part: Dictionary = model.body_parts[i]
			var mi := MeshInstance3D.new()
			mi.name = "Part%d" % i
			mi.mesh = part["mesh"]
			mi.transform = part["xform"]
			body_root.add_child(mi)

	# 轮子
	var rear_x := 0.0
	var rear_z := 0.0
	for i in model.wheels.size():
		var spec := model.wheels[i] as CarModel.WheelSpec
		var w := VehicleWheel3D.new()
		w.name = "Wheel%d" % i
		# 轮子节点是悬挂的挂点，比轮心高一个悬挂静长
		w.position = Vector3(spec.center.x, spec.radius + WHEEL_REST, spec.center.z)
		w.wheel_radius = spec.radius
		w.wheel_rest_length = WHEEL_REST
		w.wheel_friction_slip = car.grip
		w.suspension_travel = 0.35
		w.suspension_stiffness = 45.0
		w.suspension_max_force = 6000.0
		w.damping_compression = 2.4
		w.damping_relaxation = 2.4
		w.use_as_traction = true
		w.use_as_steering = spec.front
		w.wheel_roll_influence = 0.12
		var mi := MeshInstance3D.new()
		mi.name = "Visual"
		mi.mesh = spec.mesh
		mi.position = Vector3.ZERO   # 运行时按真实接触点校正
		w.add_child(mi)
		car.add_child(w)
		if not spec.front:
			rear_x = spec.center.x
			rear_z = spec.center.z

	# 后轮扬尘
	for sx: float in [-absf(rear_x), absf(rear_x)]:
		var dust := GPUParticles3D.new()
		dust.name = "Dust"
		dust.amount = 16
		dust.lifetime = 0.75
		dust.local_coords = false
		dust.randomness = 0.7
		dust.position = Vector3(sx, 0.12, rear_z)
		var pm := ParticleProcessMaterial.new()
		pm.direction = Vector3(0, 1, 0)
		pm.spread = 22.0
		pm.initial_velocity_min = 0.8
		pm.initial_velocity_max = 1.8
		pm.gravity = Vector3(0, 1.0, 0)
		pm.damping_min = 1.0
		pm.damping_max = 2.2
		pm.scale_min = 0.2
		pm.scale_max = 0.5
		pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		pm.emission_sphere_radius = 0.3
		# 扬尘颜色跟群系走（沙漠是土黄、雪原是白）
		pm.color = lib.dust_color
		dust.process_material = pm
		var qm := QuadMesh.new()
		qm.size = Vector2(0.5, 0.5)
		qm.material = lib.dust_mat
		dust.draw_pass_1 = qm
		dust.emitting = false
		car.add_child(dust)

	return car


## 用默认车型建一台车（测试 / 基准脚本用）
static func build_default(lib: MaterialLib, car_name: String = "Car") -> RallyCar:
	return build_car(lib, CarModel.get_model(DEFAULT_MODEL, DEFAULT_YAW), car_name)


## 车模的半个轮距（米）：左右轮心之间的距离的一半
static func _half_track(model: CarModel) -> float:
	var lo := INF
	var hi := -INF
	for w in model.wheels:
		var x: float = (w as CarModel.WheelSpec).center.x
		lo = minf(lo, x)
		hi = maxf(hi, x)
	if lo == INF:
		return 0.85
	return (hi - lo) * 0.5
