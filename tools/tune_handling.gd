extends SceneTree
## 临时调参脚本（不是门禁）：扫描 GEVP 的调校参数空间，把每个组合的
## 稳态横摆率、转弯半径、**欠转向比**（实测半径 ÷ 转向几何半径）、
## 车身侧滑角、手刹后的速度保持与是否自旋打印出来，用数据定参数。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/tune_handling.gd
##
## 可扫的旋钮（都是 GEVP 的参数）：
##   grip       轮胎摩擦倍率（1.0 = 泥土基准）
##   steer_max  最大转向角 (rad)
##   assist     转向辅助强度（GEVP 的 countersteer_assist）
##   slip_assist 侧滑 assist（GEVP 的 steering_slip_assist）
##   torque     电机最大扭矩 (N·m)
##   stability  稳定辅助强度（GEVP 的 stability_yaw_strength）

const G := 9.8
const SETTLE_FRAMES := 40      ## 直线稳定帧
const MEASURE_FRAMES := 90     ## 转向/漂移测量帧
const RECOVER_FRAMES := 150    ## 松手刹后的恢复帧

var _car: RallyCar
var _frame := 0
var _case := 0
var _phase := 0        ## 0=起步 1=直线稳定 2=测量 3=恢复
var _phase_frames := 0
var _cfg: Dictionary = {}
var _yaw0 := 0.0
var _samples: Array = []
var _recover_samples: Array = []
var _wheelbase := 2.32
var _lines: Array[String] = []


func _initialize() -> void:
	var lib := MaterialLib.new(20260901)
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1200.0, 4.0, 1200.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	ground.add_child(cs)
	root.add_child(ground)

	_car = CarFactory.build_default(lib, "T")
	_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(_car)

	# 轴距（前后轴 z 差）用来算「转向几何半径」：R_geo = L / tan(δ)
	# GEVP 的轮子是射线节点，位置就是悬挂上支点。
	var front_z := 0.0
	var rear_z := 0.0
	for w in _car.get_children():
		if w is Wheel:
			if (w as Wheel).position.z < 0.0:
				front_z = (w as Wheel).position.z
			else:
				rear_z = (w as Wheel).position.z
	_wheelbase = absf(front_z - rear_z)
	print("轴距 L = %.3f m" % _wheelbase)


func _cases() -> Array:
	var out: Array = []
	# 预热用例：第一个用例会带上初始化瞬态（物理还没稳定），结果不可信，直接丢弃
	out.append({"kind": "WARM", "grip": 1.0, "steer_max": 1.2, "assist": 0.75,
		"speed": 10.0, "steer": 0.5})
	# A) 转向：扫抓地倍率与转向辅助强度
	for grip in [0.9, 1.0, 1.1, 1.2]:
		for assist in [0.0, 0.75]:
			out.append({"kind": "TURN", "grip": grip, "steer_max": 1.2, "assist": assist,
				"speed": 22.0, "steer": 1.0})
	# B) 转向：在候选参数下扫速度
	for spd in [10.0, 16.0, 22.0, 28.0]:
		out.append({"kind": "TURN", "grip": 1.0, "steer_max": 1.2, "assist": 0.75,
			"speed": spd, "steer": 1.0})
	# C) 手刹：不同抓地与转向量下手刹的表现
	for grip in [0.9, 1.0, 1.2]:
		for steer in [1.0, 0.6]:
			out.append({"kind": "HB", "grip": grip, "steer_max": 1.2, "assist": 0.75,
				"speed": 22.0, "steer": steer})
	# D) 手刹：不同速度下的表现
	for spd in [14.0, 18.0, 22.0, 26.0, 30.0]:
		out.append({"kind": "HB", "grip": 1.0, "steer_max": 1.2, "assist": 0.75,
			"speed": spd, "steer": 1.0})
	return out


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 5:
		return false
	if _frame > 200000:
		print("[警告] 帧数超限")
		_report()
		return true

	if _phase == 0:
		_begin()
		return false

	_phase_frames += 1

	if _phase == 1:
		# 直线稳定：保持速度，不打方向
		_car.throttle_input = 0.0
		_car.brake_input = 0.0
		_car.steering_input = 0.0
		_car.handbrake_input = 0.0
		_car.linear_velocity = Vector3(0, 0, -float(_cfg["speed"]))
		if _phase_frames >= SETTLE_FRAMES:
			_phase = 2
			_phase_frames = 0
			_yaw0 = _yaw()
			_samples.clear()
		return false

	if _phase == 2:
		_car.steering_input = float(_cfg["steer"])
		if String(_cfg["kind"]) == "HB":
			_car.throttle_input = 0.5
			_car.handbrake_input = 1.0
		else:
			_car.throttle_input = clampf((float(_cfg["speed"]) - _car.speed) * 0.4, 0.0, 1.0)
			_car.handbrake_input = 0.0
		_car.brake_input = 0.0
		_samples.append({
			"yaw": _yaw(),
			"speed": _car.speed,
			"slip": _car.slip_angle,
			"steer_cur": _car.steering_amount * _car.max_steering_angle,
		})
		if _phase_frames >= MEASURE_FRAMES:
			_phase = 3
			_phase_frames = 0
			_recover_samples.clear()
		return false

	if _phase == 3:
		# 松手刹 / 松方向，看车能不能自己回正（漂移可控性）
		_car.handbrake_input = 0.0
		# 反打救车：跟漂移方向相反的转向
		_car.steering_input = -signf(_car.slip_angle) * 0.5 if _car.slip_angle > 1.0 else 0.0
		_car.throttle_input = 0.35
		_recover_samples.append({"slip": _car.slip_angle, "speed": _car.speed})
		if _phase_frames >= RECOVER_FRAMES:
			_measure()
			_finish()
		return false
	return false


func _yaw() -> float:
	var b := _car.global_transform.basis
	return atan2(-b.z.x, -b.z.z)


func _begin() -> void:
	_cfg = _cases()[_case]
	_car.reset_to(Vector3(0, -RallyCar.REST_SAG, 0), 0.0)
	_car.linear_velocity = Vector3.ZERO
	_car.angular_velocity = Vector3.ZERO
	_car.grip = float(_cfg["grip"])
	_car.max_steering_angle = float(_cfg["steer_max"])
	_car.countersteer_assist = float(_cfg.get("assist", 0.75))
	_phase = 1
	_phase_frames = 0


func _measure() -> void:
	var n := _samples.size()
	var yaw_a: float = _samples[0]["yaw"]
	var yaw_b: float = _samples[n - 1]["yaw"]
	var dt := float(n - 1) / 60.0
	var rate := (yaw_b - yaw_a) / dt
	var spd := 0.0
	var slip := 0.0
	var dcur := 0.0
	for s in _samples:
		spd += float(s["speed"])
		slip += float(s["slip"])
		dcur += absf(float(s["steer_cur"]))
	spd /= float(n)
	slip /= float(n)
	dcur /= float(n)

	var radius := 999.0
	if absf(rate) > 0.01:
		radius = spd / absf(rate)
	var lat_g := absf(rate * spd) / G
	# 转向几何半径：满舵时的理论转弯半径
	var r_geo := 999.0
	if absf(dcur) > 0.001:
		r_geo = _wheelbase / maxf(tan(dcur), 0.001)
	var under := 999.0
	if r_geo < 900.0:
		under = radius / r_geo

	var entry := float(_samples[0]["speed"])
	var min_spd := entry
	var max_slip := 0.0
	for s in _samples:
		min_spd = minf(min_spd, float(s["speed"]))
		max_slip = maxf(max_slip, float(s["slip"]))

	var rec_slip := 0.0
	if _recover_samples.size() > 0:
		rec_slip = float(_recover_samples[_recover_samples.size() - 1]["slip"])

	var kind := String(_cfg["kind"])
	if kind == "WARM":
		pass
	elif kind == "TURN":
		_lines.append("TURN grip=%.2f smax=%.2f assist=%.2f v=%.0f | rate=%.3f R=%.1f Rgeo=%.1f under=%.2f latg=%.2f slip=%.1f dcur=%.3f" % [
			float(_cfg["grip"]), float(_cfg["steer_max"]), float(_cfg.get("assist", 0.75)),
			float(_cfg["speed"]),
			rate, radius, r_geo, under, lat_g, slip, dcur])
	else:
		_lines.append("HB   g=%.2f steer=%.2f | rate=%.3f R=%.1f latg=%.2f slipavg=%.1f slipmax=%.1f v %.1f->%.1f recslip=%.1f" % [
			float(_cfg["grip"]), float(_cfg["steer"]),
			rate, radius, lat_g, slip, max_slip, entry, min_spd, rec_slip])


func _finish() -> void:
	_case += 1
	_phase = 0
	if _case >= _cases().size():
		_report()


func _report() -> void:
	for l in _lines:
		print(l)
	quit()
