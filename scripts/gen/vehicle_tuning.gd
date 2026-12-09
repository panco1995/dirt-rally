class_name VehicleTuning
extends RefCounted
## 引擎调教表：GEVP 上游的四套车辆预设，玩家在选车页挑一套。
##
## 四套预设的数值**照搬上游**（上游仓库 addons/gevp/scenes/ 下的 demo 车场景）：
##   drift         upstream drift_car.tscn      —— 本项目按车重 / 轮径折算过，见下
##   arcade        upstream arcade_car.tscn
##   simcade       upstream simcade_car.tscn
##   monster_truck upstream monster_truck.tscn
##
## 唯一一处**必须**动的是齿轮比：上游的齿比是按它自己那台车的轮径调的
## （arcade 0.30 / simcade 0.355 / drift 0.38 / monster 0.85 m），
## 本项目的车模轮径只有 0.23 m。齿比按轮径等比缩放之后，
## 转速曲线（rpm ∝ v·k/r）和驱动力曲线（F ∝ T·k/r）里的 k/r 都不变，
## 于是**加速能力和极速跟上游一模一样**（推导见 apply()）。
##
## 轮胎半径本身不能照抄：轮子网格就是车模里那几只，物理半径必须跟网格一致，
## 否则车轮转速和实际车速对不上（看起来在原地空转）。
##
## 上游四套预设共用同一条扭矩曲线（Curve_bt7kc）。

## 路面类型。整张图只有泥土一种路面（见 RallyCar.SURFACE_DIRT）。
const SURFACE_DIRT := "Dirt"

## 上游四套预设共用的扭矩曲线（上游的 Curve_bt7kc）：
## 低转 0.49 → 0.618 转处到 1.0 → 断油转速回落到 0.69。
const TORQUE_CURVE_POINTS := [Vector2(0.0, 0.4945), Vector2(0.618, 1.0), Vector2(1.0, 0.6923)]

## 调教表。加一套新调教 = 在这里加一行（再补一条 i18n）。
##
## 每项：
##   id          内部标识（存进 user://settings.cfg）
##   name/desc   菜单里显示的名字与说明（i18n key）
##   upstream    上游来源文件（写在这儿是为了将来对账）
##   ref_radius  上游那台 demo 车的轮径（米），齿比按它折算
##   friction    泥土路面的基准摩擦系数（RallyCar.base_friction，grip 是它的倍率）
##   capability  这套调教下**实测**出来的车辆能力，AI 的限速模型要用
##   params      GEVP 的参数（照抄上游 tscn 里 VehicleRigidBody 的覆盖项 +
##               它没覆盖但我们要钉住的那几项，避免 GEVP 改默认值时行为漂移）
const PRESETS := [
	{
		"id": "arcade",
		"name": "tuning.arcade",
		"desc": "tuning.arcade.desc",
		"upstream": "addons/gevp/scenes/arcade_car.tscn",
		"ref_radius": 0.30,
		"friction": 2.4,
		"capability": {"top_speed": 36.5, "lat_accel": 14.9, "brake_decel": 15.4, "max_accel": 8.3},
		"params": {
			"steering_slip_assist": 0.15,
			"countersteer_assist": 0.9,
			"max_steering_angle": 0.6981317,
			"enable_stability": true,
			"stability_yaw_engage_angle": 0.0,
			"stability_yaw_strength": 6.0,
			"stability_yaw_ground_multiplier": 6.0,
			"max_torque": 300.0,
			"max_rpm": 7000.0,
			"idle_rpm": 1000.0,
			"motor_moment": 0.5,
			"gear_ratios": [3.8, 2.3, 1.7, 1.3, 1.0, 0.8],
			"final_drive": 3.2,
			"reverse_ratio": 3.3,
			"shift_time": 0.3,
			"automatic_transmission": true,
			"front_torque_split": 0.0,
			"variable_torque_split": true,
			"front_variable_split": 0.5,
			"front_torque_vectoring": 0.0,
			"rear_torque_vectoring": 0.0,
			"vehicle_mass": 1500.0,
			"front_weight_distribution": 0.5,
			"center_of_gravity_height_offset": -0.25,
			"front_spring_length": 0.15,
			"rear_spring_length": 0.2,
			"front_resting_ratio": 0.5,
			"rear_resting_ratio": 0.5,
			"front_damping_ratio": 0.6,
			"rear_damping_ratio": 0.6,
			"front_bump_damp_multiplier": 0.6667,
			"front_rebound_damp_multiplier": 1.5,
			"rear_bump_damp_multiplier": 0.6667,
			"rear_rebound_damp_multiplier": 1.5,
			"front_arb_ratio": 0.25,
			"rear_arb_ratio": 0.25,
			"front_camber": 0.01745329,
			"rear_camber": 0.01745329,
			"front_toe": 0.01,
			"rear_toe": 0.01,
			"front_beam_axle": false,
			"rear_beam_axle": false,
			"front_tire_width": 245.0,
			"rear_tire_width": 245.0,
			"front_wheel_mass": 15.0,
			"rear_wheel_mass": 15.0,
			"braking_grip_multiplier": 2.0,
			"coefficient_of_drag": 0.3,
			"frontal_area": 2.0,
			"tire_stiffness": 0.5,
			"longitudinal_grip": 0.5,
		},
	},
	{
		"id": "drift",
		"name": "tuning.drift",
		"desc": "tuning.drift.desc",
		"upstream": "addons/gevp/scenes/drift_car.tscn",
		"ref_radius": 0.38,
		"friction": 2.4,
		"capability": {"top_speed": 47.0, "lat_accel": 16.0, "brake_decel": 10.0, "max_accel": 7.4},
		"params": {
			# 转向
			"steering_slip_assist": 0.5,
			"countersteer_assist": 0.75,
			"max_steering_angle": 1.2,
			# 稳定辅助
			"enable_stability": true,
			"stability_yaw_engage_angle": 0.1,
			"stability_yaw_strength": 2.0,
			"stability_yaw_ground_multiplier": 4.0,
			# 电机与变速箱（扭矩 400 / 极速按本项目折算，见 CarFactory 的历史注释）
			"max_torque": 400.0,
			"max_rpm": 8000.0,
			"idle_rpm": 700.0,
			"motor_moment": 0.3,
			"gear_ratios": [3.01, 2.07, 1.43, 1.0, 0.84, 0.5],
			"final_drive": 3.0,
			"reverse_ratio": 2.4,
			"shift_time": 0.25,
			"automatic_transmission": true,
			# 传动
			"front_torque_split": 0.0,
			"variable_torque_split": true,
			"front_variable_split": 0.5,
			"front_torque_vectoring": 0.0,
			"rear_torque_vectoring": 0.0,
			# 质量与重心
			"vehicle_mass": 1400.0,
			"front_weight_distribution": 0.526,
			"center_of_gravity_height_offset": -0.14,
			# 悬挂
			"front_spring_length": 0.15,
			"rear_spring_length": 0.20,
			"front_resting_ratio": 0.6,
			"rear_resting_ratio": 0.6,
			"front_damping_ratio": 0.8,
			"rear_damping_ratio": 0.8,
			"front_bump_damp_multiplier": 0.6667,
			"front_rebound_damp_multiplier": 1.5,
			"rear_bump_damp_multiplier": 0.6667,
			"rear_rebound_damp_multiplier": 1.5,
			"front_arb_ratio": 0.5,
			"rear_arb_ratio": 0.5,
			"front_camber": 0.034,
			"rear_camber": 0.034,
			"front_toe": 0.005,
			"rear_toe": 0.005,
			"front_beam_axle": false,
			"rear_beam_axle": false,
			# 轮胎（半径跟车模走，不在这里）
			"front_tire_width": 275.0,
			"rear_tire_width": 275.0,
			"front_wheel_mass": 15.0,
			"rear_wheel_mass": 15.0,
			# 制动与空气阻力
			"braking_grip_multiplier": 1.5,
			"coefficient_of_drag": 0.35,
			"frontal_area": 2.19,
			# 路面（只有泥土）
			"tire_stiffness": 0.5,
			"longitudinal_grip": 0.5,
		},
	},
	{
		"id": "simcade",
		"name": "tuning.simcade",
		"desc": "tuning.simcade.desc",
		"upstream": "addons/gevp/scenes/simcade_car.tscn",
		"ref_radius": 0.355,
		"friction": 1.4,
		"capability": {"top_speed": 43.8, "lat_accel": 12.7, "brake_decel": 6.5, "max_accel": 3.8},
		"params": {
			"steering_slip_assist": 0.3,
			"countersteer_assist": 0.75,
			"max_steering_angle": 0.6981317,
			"enable_stability": true,
			"stability_yaw_engage_angle": 0.0,
			"stability_yaw_strength": 2.0,
			"stability_yaw_ground_multiplier": 4.0,
			"max_torque": 569.0,
			"max_rpm": 6500.0,
			"idle_rpm": 700.0,
			"motor_moment": 0.3,
			"gear_ratios": [3.01, 2.07, 1.43, 1.0, 0.84, 0.5],
			"final_drive": 3.45,
			"reverse_ratio": 3.28,
			"shift_time": 0.25,
			"automatic_transmission": true,
			"front_torque_split": 0.0,
			"variable_torque_split": false,
			"front_variable_split": 0.5,
			"front_torque_vectoring": 0.0,
			"rear_torque_vectoring": 0.0,
			"vehicle_mass": 1746.0,
			"front_weight_distribution": 0.514,
			"center_of_gravity_height_offset": -0.14,
			"front_spring_length": 0.15,
			"rear_spring_length": 0.2,
			"front_resting_ratio": 0.6,
			"rear_resting_ratio": 0.6,
			"front_damping_ratio": 0.5,
			"rear_damping_ratio": 0.5,
			"front_bump_damp_multiplier": 0.6667,
			"front_rebound_damp_multiplier": 1.5,
			"rear_bump_damp_multiplier": 0.6667,
			"rear_rebound_damp_multiplier": 1.5,
			"front_arb_ratio": 0.3,
			"rear_arb_ratio": 0.25,
			"front_camber": 0.01745329,
			"rear_camber": 0.01745329,
			"front_toe": 0.005,
			"rear_toe": 0.005,
			"front_beam_axle": false,
			"rear_beam_axle": false,
			"front_tire_width": 245.0,
			"rear_tire_width": 275.0,
			"front_wheel_mass": 15.0,
			"rear_wheel_mass": 15.0,
			"braking_grip_multiplier": 1.5,
			"coefficient_of_drag": 0.35,
			"frontal_area": 2.19,
			"tire_stiffness": 0.5,
			"longitudinal_grip": 0.56,
		},
	},
	{
		"id": "monster_truck",
		"name": "tuning.monster_truck",
		"desc": "tuning.monster_truck.desc",
		"upstream": "addons/gevp/scenes/monster_truck.tscn",
		"ref_radius": 0.85,
		"friction": 2.4,
		"capability": {"top_speed": 76.2, "lat_accel": 7.0, "brake_decel": 15.3, "max_accel": 9.2},
		"params": {
			"steering_slip_assist": 0.6,
			"countersteer_assist": 0.0,
			"max_steering_angle": 0.5,
			"enable_stability": true,
			"stability_yaw_engage_angle": 0.0,
			"stability_yaw_strength": 0.0,
			"stability_yaw_ground_multiplier": 0.0,
			"max_torque": 3390.0,
			"max_rpm": 7000.0,
			"idle_rpm": 1000.0,
			"motor_moment": 0.5,
			"gear_ratios": [1.0, 0.8],
			"final_drive": 16.192,
			"reverse_ratio": 1.0,
			"shift_time": 0.3,
			"automatic_transmission": true,
			"front_torque_split": 0.5,
			"variable_torque_split": false,
			"front_variable_split": 0.5,
			"front_torque_vectoring": 0.1,
			"rear_torque_vectoring": 0.1,
			"vehicle_mass": 4536.0,
			"front_weight_distribution": 0.5,
			"center_of_gravity_height_offset": -0.8,
			"front_spring_length": 0.711,
			"rear_spring_length": 0.711,
			"front_resting_ratio": 0.3,
			"rear_resting_ratio": 0.3,
			"front_damping_ratio": 0.2,
			"rear_damping_ratio": 0.2,
			"front_bump_damp_multiplier": 1.0,
			"front_rebound_damp_multiplier": 1.0,
			"rear_bump_damp_multiplier": 1.0,
			"rear_rebound_damp_multiplier": 1.0,
			"front_arb_ratio": 0.0,
			"rear_arb_ratio": 0.0,
			"front_camber": 0.01745329,
			"rear_camber": 0.01745329,
			"front_toe": 0.01,
			"rear_toe": 0.01,
			"front_beam_axle": true,
			"rear_beam_axle": true,
			"front_tire_width": 1000.0,
			"rear_tire_width": 1000.0,
			"front_wheel_mass": 363.0,
			"rear_wheel_mass": 363.0,
			"braking_grip_multiplier": 1.5,
			"coefficient_of_drag": 0.3,
			"frontal_area": 2.0,
			"tire_stiffness": 0.5,
			"longitudinal_grip": 0.5,
		},
	},
]


## 所有调教 id（菜单顺序 = 表顺序）
static func ids() -> Array[String]:
	var out: Array[String] = []
	for p: Dictionary in PRESETS:
		out.append(str(p["id"]))
	return out


## 默认调教（第一个）。玩家没选过、或者存的 id 认不出来时用它。
static func default_id() -> String:
	return str(PRESETS[0]["id"])


## 取一套调教；未知 id 一律回落到默认。
static func get_preset(preset_id: String) -> Dictionary:
	for p: Dictionary in PRESETS:
		if str(p["id"]) == preset_id:
			return p
	return PRESETS[0]


## 菜单里显示的名字（i18n key）
static func label_key(preset_id: String) -> String:
	return str(get_preset(preset_id)["name"])


## 这套调教下实测出来的车辆能力（AI 限速模型要用）
static func capability(preset_id: String) -> Dictionary:
	return get_preset(preset_id)["capability"]


## 把一套调教铺到车上。
##
## 必须在车**入树之前**调用：GEVP 的 initialize() 在 _ready 里读这些导出参数，
## 入树之后再改就不生效了（CarFactory 已经处理好顺序）。
static func apply(car: RallyCar, model: CarModel, preset_id: String) -> void:
	var p := get_preset(preset_id)
	var params: Dictionary = p["params"]

	# 1. 逐项铺参数（表里写的是上游的原始值）
	for k: String in params.keys():
		if k == "gear_ratios":
			var ratios: Array[float] = []
			for v in params[k]:
				ratios.append(float(v))
			car.gear_ratios = ratios
		elif k == "tire_stiffness" or k == "longitudinal_grip":
			continue   # 路面字典单独铺
		else:
			car.set(k, params[k])

	# 2. 扭矩曲线：上游四套预设共用同一条
	car.torque_curve = _torque_curve()

	# 3. 轮胎半径跟着车模走
	#
	# 轮子网格就是车模里那几只（0.23 m），物理半径必须跟它一致：
	# GEVP 用 tire_radius 把轮子转速换算成地面速度，半径对不上
	# 就会「车轮转得飞快、车却没多快」。
	var front_r := axle_radius(model, true)
	var rear_r := axle_radius(model, false)
	car.front_tire_radius = front_r
	car.rear_tire_radius = rear_r

	# 4. 齿比按轮径折算
	#
	# 上游的齿比是按它自己那台车的轮径调的（见 ref_radius），
	# 换到本项目的车轮上必须等比缩放，否则等效传动比被拉长好几倍
	# （实测：漂移预设那套齿比配 0.23 m 的轮子，极速能跑到 267 km/h）。
	#
	# 折算依据：转速 ∝ v·k/r，驱动力 ∝ T·k/r。
	# 把 k 按 r 的比例缩掉，这两条式子里的 k/r 都不变 ——
	# 也就是说**转速曲线和驱动力曲线都跟上游一模一样**，
	# 加速能力和极速回到预设本来的水平。
	var scale := ((front_r + rear_r) * 0.5) / float(p["ref_radius"])
	car.final_drive = float(params["final_drive"]) * scale
	car.reverse_ratio = float(params["reverse_ratio"]) * scale

	# 5. 路面：整张图只有泥土
	car.tire_stiffnesses = {SURFACE_DIRT: float(params["tire_stiffness"])}
	car.rolling_resistance = {SURFACE_DIRT: 2.0}
	car.lateral_grip_assist = {SURFACE_DIRT: 0.0}
	car.longitudinal_grip_ratio = {SURFACE_DIRT: float(params["longitudinal_grip"])}
	car.base_friction = float(p["friction"])


## 扭矩曲线（上游 Curve_bt7kc：低转有劲，中段最猛，红区回落）
static func _torque_curve() -> Curve:
	var c := Curve.new()
	c.min_value = 0.0
	c.max_value = 1.0
	for p: Vector2 in TORQUE_CURVE_POINTS:
		c.add_point(p)
	# GEVP 用 sample_baked 取值，曲线必须先烘过
	if c.has_method("bake"):
		c.bake()
	return c


## 某个轴的平均轮胎半径（米）
static func axle_radius(model: CarModel, front: bool) -> float:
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
