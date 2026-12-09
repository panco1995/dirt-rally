class_name CarFactory
extends RefCounted
## 按车模（CarModel）拼出一台车：车身网格 / 4 个 GEVP 轮子 / 物理参数 / 扬尘粒子。
##
## 车模由 CarModel 从 FBX 里拆好：车身一块网格、4 个轮子各一块（已以轮心为原点）。
## 轮子的位置、半径全部来自车模本身，所以「看起来的」和「撞得到的」永远是同一份数据 ——
## 早期版本里这两者分开写死，改了轮距忘了改碰撞盒就会穿模。
##
## 坐标系跟 RallyCar 一致：Y 向上、车头 -Z、地面 y=0。
##
## 物理内核是 GEVP（addons/gevp/）：车本体是 RigidBody3D，
## 四个轮子是射线（RayCast3D），悬挂、轮胎、变速箱全由 GEVP 算。
## 这里负责把**车模的尺寸**翻译成 GEVP 的参数。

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

## 路面类型。整张图只有泥土一种路面。
const SURFACE_DIRT := "Dirt"

## 漂移预设的基准值（见 addons/gevp/README.md 与上游的 drift_car.tscn）。
## 齿比要按轮径折算时，用它们当基准。
const PRESET_TIRE_RADIUS := 0.38
## 最终传动比。上游漂移预设是 4.1 —— 那个数字配 0.38 m 的轮子能跑 345 km/h，
## 本项目的车是泥土路面拉力赛，取 3.0（折算到本车轮径后极速 ~45 m/s）。
const FINAL_DRIVE := 3.0
## 倒挡比。与最终传动比同比例缩放（上游是 3.28 : 4.1）。
const REVERSE_RATIO := 2.4


## 组装一台完整的车
static func build_car(lib: MaterialLib, model: CarModel, car_name: String = "Car") -> RallyCar:
	if model == null:
		push_error("CarFactory.build_car：车模为空")
		return null
	var car := RallyCar.new()
	car.name = car_name
	car.collision_layer = 1
	car.collision_mask = 1 | PropFactory.LAYER_PROP   ## 地形层 + 道具层（不扩的话车会直接穿过岩石和油桶）
	# 所有参赛车都进这个组：AI 的前车避让靠它找到「场上有哪些车」。
	# 用组而不是让 main 传数组，是为了让 AIDriver 不必知道场上有几台车、谁是谁。
	car.add_to_group(RallyCar.GROUP_RACE_CARS)
	car.continuous_cd = true
	car.max_contacts_reported = 4
	# 阻尼归零：GEVP 自己有空气阻力与轮胎滚动阻力模型，
	# 再叠一层 Godot 的线性阻尼就是「两次阻力」，极速会被压到看不出来。
	car.linear_damp = 0.0
	car.angular_damp = 0.0

	_apply_drift_preset(car, model)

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

	# 轮子：GEVP 的 Wheel（射线）。射线原点 = 悬挂上支点，
	# 高度 = 轮心高 + 静态压缩量（GEVP 自己算压缩量，位置得我们给对）。
	var comp_front := car.front_spring_length * (1.0 - car.front_resting_ratio)
	var comp_rear := car.rear_spring_length * (1.0 - car.rear_resting_ratio)
	var rear_x := 0.0
	var rear_z := 0.0
	for i in model.wheels.size():
		var spec := model.wheels[i] as CarModel.WheelSpec
		var w := Wheel.new()
		w.name = _wheel_name(spec)
		var comp := comp_front if spec.front else comp_rear
		w.position = Vector3(spec.center.x, RallyCar.REST_SAG + spec.radius + comp, spec.center.z)
		# 轮子网格挂在 wheel_node 下面：GEVP 每帧把它沿悬挂上下挪，
		# 并绕 X 轴转（车轮的轴向就是 X，跟车模一致）。
		var visual := Node3D.new()
		visual.name = "Visual"
		w.wheel_node = visual
		w.add_child(visual)
		var mi := MeshInstance3D.new()
		mi.name = "Mesh"
		mi.mesh = spec.mesh
		mi.position = Vector3.ZERO
		visual.add_child(mi)
		car.add_child(w)
		# GEVP 要认这四个轮子：前后左右各一个，少一个 initialize() 直接报错。
		if spec.front:
			if spec.left:
				car.front_left_wheel = w
			else:
				car.front_right_wheel = w
		else:
			if spec.left:
				car.rear_left_wheel = w
			else:
				car.rear_right_wheel = w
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


## 轮子节点名：GEVP 自己不关心名字，但调试时能一眼看出是哪个轮子。
static func _wheel_name(spec: CarModel.WheelSpec) -> String:
	var axle := "F" if spec.front else "R"
	var side := "L" if spec.left else "R"
	return "Wheel%s%s" % [axle, side]


## 把 GEVP 的参数铺到车上。
##
## 手感基准取 GEVP 的 **drift 预设**（见 addons/gevp/README.md）：
## 转向辅助强、大转角、四驱可变扭矩分配 —— 甩尾容易、救得回来。
##
## 参数分三类：
##   · 直接照抄预设的（变速箱、电机、稳定辅助…）
##   · 按车模尺寸算的（轮胎半径、迎风面积）
##   · 本项目特有的（路面只有泥土、重量分布按车模的轴距）
static func _apply_drift_preset(car: RallyCar, model: CarModel) -> void:
	# 轮胎半径按车模来（前后轴各算一个平均）
	var front_r := _axle_radius(model, true)
	var rear_r := _axle_radius(model, false)

	# ── 转向 ──
	car.steering_slip_assist = 0.5
	car.countersteer_assist = 0.75
	car.max_steering_angle = 1.2      ## 68°：漂移预设的大转角

	# ── 稳定辅助（GEVP 自带的「车身姿态回正」）──
	car.enable_stability = true
	car.stability_yaw_engage_angle = 0.1
	car.stability_yaw_strength = 2.0
	car.stability_yaw_ground_multiplier = 4.0

	# ── 电机与变速箱 ──
	#
	# 扭矩不是照抄预设的 800 N·m：那个数字配 0.38 m 的轮子能跑 345 km/h，
	# 越野拉力赛里没有这个数。按本项目的车（1400 kg、0.23 m 轮径、泥土路面）
	# 折算到极速 ~45 m/s（162 km/h）、起步 7 m/s² 左右 ——
	# 和旧版街机车（38.5 m/s / 7.1 m/s²）同一量级，比赛平衡才不变。
	car.max_torque = 400.0
	car.max_rpm = 8000.0
	car.idle_rpm = 700.0
	car.motor_moment = 0.3
	car.torque_curve = _torque_curve()
	var ratios: Array[float] = [3.01, 2.07, 1.43, 1.0, 0.84, 0.5]
	car.gear_ratios = ratios
	# 齿比要按**轮径**折算。
	#
	# 漂移预设是按 0.38 m 的轮子调的（它的 demo 车就是那个尺寸），
	# 本项目的车模轮径只有 0.23 m —— 同样一套齿比，等效传动比被拉长 1.65 倍，
	# 实测极速跑到 267 km/h（越野车没这个数）。
	#
	# 折算依据：转速 ∝ v·k/r，驱动力 ∝ T·k/r。
	# 把 k 按 r 的比例缩掉，这两条式子里的 k/r 都不变 ——
	# 也就是说**转速曲线和驱动力曲线都跟预设一模一样**，
	# 加速能力和极速回到预设本来的水平（实测 74 → 45 m/s）。
	var scale := ((front_r + rear_r) * 0.5) / PRESET_TIRE_RADIUS
	car.final_drive = FINAL_DRIVE * scale
	car.reverse_ratio = REVERSE_RATIO * scale
	car.shift_time = 0.25
	car.automatic_transmission = true

	# ── 传动：可变扭矩分配（弯道内外轮分开给油）──
	car.front_torque_split = 0.0
	car.variable_torque_split = true
	car.front_variable_split = 0.5

	# ── 悬挂 ──
	car.vehicle_mass = 1400.0
	car.front_weight_distribution = 0.526
	car.center_of_gravity_height_offset = -0.14
	car.front_spring_length = 0.15
	car.rear_spring_length = 0.20
	car.front_resting_ratio = 0.6
	car.rear_resting_ratio = 0.6
	car.front_damping_ratio = 0.8
	car.rear_damping_ratio = 0.8
	car.front_arb_ratio = 0.5
	car.rear_arb_ratio = 0.5
	car.front_camber = 0.034
	car.rear_camber = 0.034
	car.front_toe = 0.005
	car.rear_toe = 0.005

	# ── 轮胎：半径按车模来，宽度/质量照抄预设 ──
	car.front_tire_radius = front_r
	car.rear_tire_radius = rear_r
	car.front_tire_width = 275.0
	car.rear_tire_width = 275.0
	car.front_wheel_mass = 15.0
	car.rear_wheel_mass = 15.0

	# ── 路面：整张图只有泥土 ──
	car.tire_stiffnesses = {SURFACE_DIRT: 0.5}
	car.coefficient_of_friction = {SURFACE_DIRT: RallyCar.DIRT_FRICTION}
	car.rolling_resistance = {SURFACE_DIRT: 2.0}
	car.lateral_grip_assist = {SURFACE_DIRT: 0.0}
	car.longitudinal_grip_ratio = {SURFACE_DIRT: 0.5}

	# ── 空气阻力：照抄预设（迎风面积 2.19 m²，跟本项目的车差不多大）──
	car.coefficient_of_drag = 0.35
	car.frontal_area = 2.19


## 扭矩曲线（漂移预设的三点曲线：低转有劲，中段最猛，红区回落）
static func _torque_curve() -> Curve:
	var c := Curve.new()
	c.min_value = 0.0
	c.max_value = 1.0
	c.add_point(Vector2(0.0, 0.4945))
	c.add_point(Vector2(0.618, 1.0))
	c.add_point(Vector2(1.0, 0.6923))
	# GEVP 用 sample_baked 取值，曲线必须先烘过
	if c.has_method("bake"):
		c.bake()
	return c


## 某个轴的平均轮胎半径（米）
static func _axle_radius(model: CarModel, front: bool) -> float:
	var sum := 0.0
	var cnt := 0
	for w in model.wheels:
		var spec := w as CarModel.WheelSpec
		if spec.front != front:
			continue
		sum += spec.radius
		cnt += 1
	if cnt == 0:
		return 0.32
	return sum / float(cnt)
