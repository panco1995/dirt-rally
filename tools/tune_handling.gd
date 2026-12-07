extends SceneTree
## 临时调参脚本（不是门禁）：扫描转向 / 手刹的参数空间，把每个组合的
## 稳态横摆率、转弯半径、**欠转向比**（实测半径 ÷ 转向几何半径）、
## 车身侧滑角、手刹后的速度保持与是否自旋打印出来，用数据定参数。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/tune_handling.gd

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

	# 轮距（前后轴 z 差）用来算「转向几何半径」：R_geo = L / tan(δ)
	var front_z := 0.0
	var rear_z := 0.0
	for w in _car.get_children():
		if w is VehicleWheel3D:
			if (w as VehicleWheel3D).use_as_steering:
				front_z = (w as VehicleWheel3D).position.z
			else:
				rear_z = (w as VehicleWheel3D).position.z
	_wheelbase = absf(front_z - rear_z)
	print("轴距 L = %.3f m" % _wheelbase)


func _cases() -> Array:
	var out: Array = []
	# 预热用例：第一个用例会带上初始化瞬态（物理还没稳定），结果不可信，直接丢弃
	out.append({"kind": "WARM", "grip": 1.0, "steer_max": 0.42, "adamp": 0.6,
		"speed": 10.0, "steer": 0.5})
	# A) 转向：扫抓地与角阻尼（转向角上限已改成按轮胎能力反推，不再单独扫）
	for grip in [1.0, 1.2, 1.35, 1.5]:
		for adamp in [0.6, 0.3]:
			out.append({"kind": "TURN", "grip": grip, "steer_max": 0.42,
				"adamp": adamp, "speed": 22.0, "steer": 1.0})
	# B) 转向：在候选参数下扫速度
	for spd in [10.0, 16.0, 22.0, 28.0]:
		out.append({"kind": "TURN", "grip": 1.35, "steer_max": 0.42,
			"adamp": 0.3, "speed": spd, "steer": 1.0})
	# C) 手刹：细扫 PD 参数与后轮抓地
	for hbgrip in [0.85, 0.75, 0.65, 0.55]:
		for kp in [260.0, 200.0, 140.0]:
			for kd in [140.0, 60.0]:
				out.append({"kind": "HB", "grip": 1.35, "steer_max": 0.42, "adamp": 0.3,
					"speed": 22.0, "steer": 1.0, "hb_grip": hbgrip, "hb_kp": kp,
					"hb_kd": kd, "hb_brake": 1.6})
	# D) 手刹：不同速度下的表现（含转向量与恢复帧数的影响）
	for spd in [14.0, 18.0, 22.0, 26.0, 30.0]:
		for steer in [1.0, 0.6]:
			out.append({"kind": "HB", "grip": 1.35, "steer_max": 0.42, "adamp": 0.3,
				"speed": spd, "steer": steer, "hb_grip": 0.85, "hb_kp": 140.0,
				"hb_kd": 140.0, "hb_brake": 1.6})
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
		_car.throttle = 0.0
		_car.brake_input = 0.0
		_car.steer = 0.0
		_car.handbrake = false
		_car.linear_velocity = Vector3(0, 0, -float(_cfg["speed"]))
		if _phase_frames >= SETTLE_FRAMES:
			_phase = 2
			_phase_frames = 0
			_yaw0 = _yaw()
			_samples.clear()
		return false

	if _phase == 2:
		_car.steer = float(_cfg["steer"])
		if String(_cfg["kind"]) == "HB":
			_car.throttle = 0.5
			_car.handbrake = true
		else:
			_car.throttle = clampf((float(_cfg["speed"]) - _car.speed) * 0.4, 0.0, 1.0)
			_car.handbrake = false
		_car.brake_input = 0.0
		_samples.append({
			"yaw": _yaw(),
			"speed": _car.speed,
			"slip": _car.slip_angle,
			"steer_cur": _car._steer_cur,
		})
		if _phase_frames >= MEASURE_FRAMES:
			_phase = 3
			_phase_frames = 0
			_recover_samples.clear()
		return false

	if _phase == 3:
		# 松手刹 / 松方向，看车能不能自己回正（漂移可控性）
		_car.handbrake = false
		# 反打救车：跟漂移方向相反的转向
		_car.steer = -signf(_car.slip_angle) * 0.5 if _car.slip_angle > 1.0 else 0.0
		_car.throttle = 0.35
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
	_car.max_steer_angle = float(_cfg["steer_max"])
	_car.angular_damp = float(_cfg["adamp"])
	_car.handbrake_grip = float(_cfg.get("hb_grip", 1.0))
	_car.handbrake_brake = float(_cfg.get("hb_brake", 1.6))
	_car.handbrake_kp = float(_cfg.get("hb_kp", 260.0))
	_car.handbrake_kd = float(_cfg.get("hb_kd", 140.0))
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
		_lines.append("TURN grip=%.2f smax=%.2f adamp=%.2f v=%.0f | rate=%.3f R=%.1f Rgeo=%.1f under=%.2f latg=%.2f slip=%.1f dcur=%.3f" % [
			float(_cfg["grip"]), float(_cfg["steer_max"]), float(_cfg["adamp"]), float(_cfg["speed"]),
			rate, radius, r_geo, under, lat_g, slip, dcur])
	else:
		_lines.append("HB   g=%.2f hbgrip=%.2f kp=%.0f kd=%.0f | rate=%.3f R=%.1f latg=%.2f slipavg=%.1f slipmax=%.1f v %.1f->%.1f recslip=%.1f" % [
			float(_cfg["grip"]), float(_cfg.get("hb_grip", 1.0)), float(_cfg.get("hb_kp", 260.0)),
			float(_cfg.get("hb_kd", 140.0)),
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
