class_name CarFactory
extends RefCounted
## 用代码拼出一台越野卡车：车身网格 / 防滚架 / 轮胎 / 物理参数 / 扬尘粒子。

# 车辆尺寸常量统一放在 RallyCar 里，避免循环依赖
const WHEEL_RADIUS := RallyCar.WHEEL_RADIUS
const WHEEL_WIDTH := RallyCar.WHEEL_WIDTH
const WHEEL_REST := RallyCar.WHEEL_REST
const WHEEL_X := RallyCar.WHEEL_X
const FRONT_Z := RallyCar.FRONT_Z
const REAR_Z := RallyCar.REAR_Z


## 车身网格（前向为 -Z，原点在地面高度）
static func build_body_mesh(lib: MaterialLib, paint_color: Color) -> ArrayMesh:
	var b := MeshBuilder.new()
	var paint_mat := lib.paint(paint_color)
	var metal := lib.metal_mat
	var glass := lib.glass_mat

	# 底盘与主体
	b.add_box(Vector3(0, 0.44, 0.0), Vector3(1.85, 0.12, 3.9), paint_mat)
	b.add_box(Vector3(0, 0.66, 0.15), Vector3(1.78, 0.44, 3.3), paint_mat)
	b.add_box(Vector3(0, 0.86, -1.22), Vector3(1.68, 0.18, 1.1), paint_mat)
	b.add_box(Vector3(0, 1.14, 0.45), Vector3(1.52, 0.54, 1.25), paint_mat)
	b.add_box(Vector3(0, 0.86, 1.45), Vector3(1.72, 0.16, 0.95), paint_mat)
	# 挡风玻璃
	b.add_box(Vector3(0, 1.20, -0.17), Vector3(1.38, 0.40, 0.06), glass)
	b.add_box(Vector3(0, 1.20, 1.07), Vector3(1.34, 0.34, 0.06), glass)

	# 保险杠与侧裙
	b.add_box(Vector3(0, 0.56, -2.02), Vector3(1.95, 0.20, 0.22), metal)
	b.add_box(Vector3(0, 0.56, 2.02), Vector3(1.95, 0.20, 0.22), metal)
	b.add_box(Vector3(0.93, 0.48, 0.2), Vector3(0.10, 0.18, 2.8), metal)
	b.add_box(Vector3(-0.93, 0.48, 0.2), Vector3(0.10, 0.18, 2.8), metal)

	# 防滚架
	var r := 0.045
	for sx: float in [-0.72, 0.72]:
		for z: float in [-0.35, 1.25]:
			b.add_cylinder(Vector3(sx, 1.28, z), Vector3(sx, 1.98, z), r, metal, 8)
	b.add_cylinder(Vector3(-0.72, 1.98, -0.35), Vector3(0.72, 1.98, -0.35), r, metal, 8)
	b.add_cylinder(Vector3(-0.72, 1.98, 1.25), Vector3(0.72, 1.98, 1.25), r, metal, 8)
	b.add_cylinder(Vector3(-0.72, 1.98, -0.35), Vector3(-0.72, 1.98, 1.25), r, metal, 8)
	b.add_cylinder(Vector3(0.72, 1.98, -0.35), Vector3(0.72, 1.98, 1.25), r, metal, 8)
	b.add_cylinder(Vector3(-0.72, 1.98, 1.25), Vector3(0.72, 1.42, 1.92), r, metal, 8)
	b.add_cylinder(Vector3(0.72, 1.98, 1.25), Vector3(-0.72, 1.42, 1.92), r, metal, 8)

	# 尾翼
	b.add_box(Vector3(0, 1.46, 1.92), Vector3(1.70, 0.06, 0.44), metal)
	b.add_box(Vector3(0.60, 1.26, 1.92), Vector3(0.06, 0.36, 0.20), metal)
	b.add_box(Vector3(-0.60, 1.26, 1.92), Vector3(0.06, 0.36, 0.20), metal)

	# 车顶灯条 + 射灯
	b.add_box(Vector3(0, 2.06, -0.35), Vector3(1.30, 0.10, 0.14), metal)
	for sx: float in [-0.45, -0.15, 0.15, 0.45]:
		b.add_box(Vector3(sx, 2.06, -0.44), Vector3(0.18, 0.16, 0.06), lib.light_mat)

	# 前后灯
	for sx: float in [-0.56, 0.56]:
		b.add_box(Vector3(sx, 0.86, -1.80), Vector3(0.36, 0.20, 0.08), lib.light_mat)
		b.add_box(Vector3(sx, 0.82, 1.93), Vector3(0.30, 0.16, 0.07), lib.tail_mat)

	# 排气
	b.add_cylinder(Vector3(0.46, 0.44, 2.00), Vector3(0.46, 0.44, 2.42), 0.065, metal, 8)
	b.add_cylinder(Vector3(-0.46, 0.44, 2.00), Vector3(-0.46, 0.44, 2.42), 0.065, metal, 8)

	# 侧踏板
	b.add_box(Vector3(1.02, 0.38, 0.3), Vector3(0.22, 0.06, 1.0), metal)
	b.add_box(Vector3(-1.02, 0.38, 0.3), Vector3(0.22, 0.06, 1.0), metal)

	return b.build()


## 轮胎网格：轴向沿 X（与车轮旋转轴一致），中心在原点
static func build_wheel_mesh(lib: MaterialLib) -> ArrayMesh:
	var b := MeshBuilder.new()
	var hw := WHEEL_WIDTH * 0.5
	b.add_cylinder(Vector3(-hw, 0, 0), Vector3(hw, 0, 0), WHEEL_RADIUS, lib.tire_mat, 18, true)
	# 轮毂
	b.add_cylinder(Vector3(-hw - 0.01, 0, 0), Vector3(hw + 0.01, 0, 0), WHEEL_RADIUS * 0.55, lib.rim_mat, 12, true)
	return b.build()


## 组装一台完整的车
static func build_car(lib: MaterialLib, paint_color: Color, car_name: String = "Car") -> RallyCar:
	var car := RallyCar.new()
	car.name = car_name
	car.mass = 900.0
	car.center_of_mass_mode = VehicleBody3D.CENTER_OF_MASS_MODE_CUSTOM
	car.center_of_mass = Vector3(0, 0.45, 0)
	car.linear_damp = 0.0    # RallyCar._ready() 会改写成 rolling_damp
	car.angular_damp = 0.6   # 角阻尼：抑制无限甩尾，同时不掩盖手刹的甩尾角度
	car.continuous_cd = true
	car.max_contacts_reported = 4
	car.collision_layer = 1
	car.collision_mask = 1 | PropFactory.LAYER_PROP   ## 地形层 + 道具层（不扩的话车会直接穿过岩石和轮胎墙）
	# 所有参赛车都进这个组：AI 的前车避让靠它找到「场上有哪些车」。
	# 用组而不是让 main 传数组，是为了让 AIDriver 不必知道场上有几台车、谁是谁。
	car.add_to_group(RallyCar.GROUP_RACE_CARS)

	var shape := BoxShape3D.new()
	shape.size = Vector3(1.80, 0.80, 3.90)
	var col := CollisionShape3D.new()
	col.name = "BodyShape"
	col.shape = shape
	col.position = Vector3(0, 0.78, 0)
	car.add_child(col)

	var body_mi := MeshInstance3D.new()
	body_mi.name = "Body"
	body_mi.mesh = build_body_mesh(lib, paint_color)
	car.add_child(body_mi)

	var wheel_mesh := build_wheel_mesh(lib)
	var positions := [
		Vector3(-WHEEL_X, WHEEL_RADIUS + WHEEL_REST, FRONT_Z),
		Vector3(WHEEL_X, WHEEL_RADIUS + WHEEL_REST, FRONT_Z),
		Vector3(-WHEEL_X, WHEEL_RADIUS + WHEEL_REST, REAR_Z),
		Vector3(WHEEL_X, WHEEL_RADIUS + WHEEL_REST, REAR_Z),
	]
	for i in positions.size():
		var w := VehicleWheel3D.new()
		w.name = "Wheel%d" % i
		w.position = positions[i]
		w.wheel_radius = WHEEL_RADIUS
		w.wheel_rest_length = WHEEL_REST
		w.wheel_friction_slip = car.grip
		w.suspension_travel = 0.35
		w.suspension_stiffness = 45.0
		w.suspension_max_force = 6000.0
		w.damping_compression = 2.4
		w.damping_relaxation = 2.4
		w.use_as_traction = true
		w.use_as_steering = i < 2
		w.wheel_roll_influence = 0.12
		var mi := MeshInstance3D.new()
		mi.name = "Visual"
		mi.mesh = wheel_mesh
		mi.position = Vector3.ZERO   # 运行时按真实接触点校正
		w.add_child(mi)
		car.add_child(w)

	# 后轮扬尘
	for sx: float in [-WHEEL_X, WHEEL_X]:
		var dust := GPUParticles3D.new()
		dust.name = "Dust"
		dust.amount = 16
		dust.lifetime = 0.75
		dust.local_coords = false
		dust.randomness = 0.7
		dust.position = Vector3(sx, 0.12, REAR_Z)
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
		pm.color = Color(0.86, 0.74, 0.54, 0.26)
		dust.process_material = pm
		var qm := QuadMesh.new()
		qm.size = Vector2(0.5, 0.5)
		qm.material = lib.dust_mat
		dust.draw_pass_1 = qm
		dust.emitting = false
		car.add_child(dust)

	return car
