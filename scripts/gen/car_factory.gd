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


## 组装一台完整的车
##
## tuning_id：引擎调教（见 VehicleTuning）。玩家车和 AI 车用同一套调教，
## 所以两边的车能力天然同量级（难度档只在这之上再叠一层）。
##
## paint：车漆染色规格（见 CarPaint）。玩家车和 AI 车都从同一个车型表里取，
## 所以同一台车在场上是一个颜色，不会出现「玩家黄、AI 白」。
static func build_car(lib: MaterialLib, model: CarModel, car_name: String = "Car",
		tuning_id: String = VehicleTuning.default_id(), paint: Dictionary = {}) -> RallyCar:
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
	# 驾驶座机位：跟着车模走（每台车座舱位置不同，见 CarModel.DRIVER_EYE）。
	# 相机做「驾驶座视角」时直接用它当机位。
	car.driver_eye = model.driver_eye
	# 阻尼归零：GEVP 自己有空气阻力与轮胎滚动阻力模型，
	# 再叠一层 Godot 的线性阻尼就是「两次阻力」，极速会被压到看不出来。
	car.linear_damp = 0.0
	car.angular_damp = 0.0

	VehicleTuning.apply(car, model, tuning_id)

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
	if not model.body_parts.is_empty() or model.steering_wheel != null:
		var body_root := Node3D.new()
		body_root.name = "Body"
		car.add_child(body_root)
		for i in model.body_parts.size():
			var part: Dictionary = model.body_parts[i]
			var mi := MeshInstance3D.new()
			mi.name = "Part%d" % i
			mi.mesh = part["mesh"]
			mi.transform = part["xform"]
			CarPaint.apply(mi, paint)
			# 车窗玻璃：素材里是不透明的灰板，换成半透明 + 镜面（见 CarGlass）
			CarGlass.apply(mi)
			body_root.add_child(mi)
		# 方向盘也挂在 Body 下面：它属于车身内部，
		# 引擎盖视角藏车身时必须跟着藏（驾驶座视角反过来：车身留着，方向盘才看得见）。
		if model.steering_wheel != null:
			var sw := SteeringWheelVisual.new()
			sw.name = "SteeringWheel"
			sw.setup(model.steering_wheel.parts, model.steering_wheel.pivot, model.steering_wheel.axis)
			body_root.add_child(sw)
			car.steering_wheel = sw
		# 驾驶员：坐在驾驶位上，双手握方向盘。
		# 放在 Body 容器里 —— 引擎盖视角要把车身整个藏掉，人也得跟着藏。
		if model.steering_wheel != null and model.steering_wheel.driver_scale > 0.0:
			var drv := DriverRig.new()
			drv.name = "Driver"
			body_root.add_child(drv)
			drv.setup(model.driver_eye, model.steering_wheel.pivot,
				model.steering_wheel.axis, model.steering_wheel.rim_radius,
				model.steering_wheel.driver_scale, model.steering_wheel.driver_lean)
			car.driver = drv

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
		# 车轮射线要能打到**道具层**（跳板就是道具）。
		#
		# 默认 mask 只有第 1 层（地形）：跳板表面离下面的地形有 1.4 m，
		# 射线根本够不着，轮胎在坡上等于没有抓地 —— 车是用底盘「蹭」上去的。
		# 实测坡上减速 9.6 m/s²（只有底盘摩擦、没有轮胎力），
		# 冲得不够快就停在坡顶下不来（车头悬空、四轮不着地、油门全开也不动）。
		w.collision_mask = 1 | PropFactory.LAYER_PROP
		var comp := comp_front if spec.front else comp_rear
		# 射线原点（悬挂上支点）= 车模的**轮心高度** + 静态悬挂长度。
		#
		# 用车模的轮心 y（spec.center.y），不用轮半径：
		# 车模的轮眉在哪儿，轮子就该在哪儿 —— 差一截就是「轮胎戳进轮眉」。
		# 车模归一时把轮胎接地点对齐到 y=0，所以轮心 y ≈ 该轮半径；
		# 前后轮半径不同的车（越野胎）也能各自对上。
		w.position = Vector3(spec.center.x, spec.center.y + comp, spec.center.z)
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

	# 车灯（夜间档才亮，默认关着 —— 见 RallyCar.set_headlights）
	#
	# 位置从车身包围盒算：车头朝 -Z，所以前脸在包围盒的 z 最小端。
	# 灯挂在车根节点下而不是 Body 里：第一人称视角会藏掉 Body，灯跟着藏就没意义了。
	var headlights := Node3D.new()
	headlights.name = "Headlights"
	var lamp_x := maxf(model.body_aabb.size.x * 0.30, 0.28)
	var lamp_y := model.body_aabb.position.y + model.body_aabb.size.y * 0.42
	var lamp_z := model.body_aabb.position.z + 0.15
	for sx: float in [-1.0, 1.0]:
		var lamp := SpotLight3D.new()
		lamp.name = "Lamp%s" % ("L" if sx < 0.0 else "R")
		lamp.position = Vector3(sx * lamp_x, lamp_y, lamp_z)
		# 聚光灯朝自己的 -Z 方向照（车头方向），再往下压 10° 打地面
		lamp.rotation_degrees = Vector3(-10.0, 0.0, 0.0)
		lamp.light_color = Color(1.0, 0.96, 0.88)
		lamp.light_energy = 11.0
		lamp.spot_range = 75.0
		lamp.spot_angle = 38.0
		# 衰减压平一点：默认的平方衰减让光只照到车头前几米，
		# 夜里等于什么灯都没开。
		lamp.spot_angle_attenuation = 0.6
		lamp.spot_attenuation = 0.7
		# 不投影：两盏聚光灯各跑一遍阴影管线太贵，
		# 而且夜里月光的影子已经在了，灯再投一遍只会糊成一团。
		lamp.shadow_enabled = false
		lamp.visible = false
		headlights.add_child(lamp)
	car.add_child(headlights)

	# 后轮扬尘
	for sx: float in [-absf(rear_x), absf(rear_x)]:
		var dust := GPUParticles3D.new()
		dust.name = "Dust"
		dust.amount = 16
		dust.lifetime = 0.75
		dust.local_coords = false
		dust.randomness = 0.7
		# 扬尘贴着地面（车体原点就在地面上，所以局部 y 就是离地高度）
		dust.position = Vector3(sx, 0.03, rear_z)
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
static func build_default(lib: MaterialLib, car_name: String = "Car",
		tuning_id: String = VehicleTuning.default_id()) -> RallyCar:
	return build_car(lib, CarModel.get_model(DEFAULT_MODEL, DEFAULT_YAW), car_name, tuning_id)


## 轮子节点名：GEVP 自己不关心名字，但调试时能一眼看出是哪个轮子。
static func _wheel_name(spec: CarModel.WheelSpec) -> String:
	var axle := "F" if spec.front else "R"
	var side := "L" if spec.left else "R"
	return "Wheel%s%s" % [axle, side]
