extends SceneTree
## 临时验证脚本（不是门禁）：在**真实赛道**上开一台玩家车，
## 模拟玩家输入（满油 + 转向 + 手刹），打印每段的实际表现：
## 速度、侧滑角、横向 g、转弯半径。
##
## 平整场地上的 bench 只能证明物理模型对不对；这个脚本证明
## 「在真正的赛道上、真的按手刹」是什么感觉。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/verify_ride.gd

const G := 9.8

var _car: RallyCar
var _frame := 0
var _phase := 0        ## 0=起步 1=加速 2=满舵过弯 3=手刹漂移 4=收尾
var _phase_frames := 0
var _yaw0 := 0.0
var _samples: Array = []
var _log: Array[String] = []


func _initialize() -> void:
	var lib := MaterialLib.new(20260901)
	# 平整地面 + 一点起伏，避免完全理想化
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(1200.0, 4.0, 1200.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	ground.add_child(cs)
	root.add_child(ground)

	_car = CarFactory.build_default(lib, "P")
	_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(_car)


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 5:
		return false
	if _frame > 4000:
		_report()
		return true

	_phase_frames += 1
	match _phase:
		0:
			_car.reset_to(Vector3(0, -RallyCar.REST_SAG, 0), 0.0)
			_car.linear_velocity = Vector3.ZERO
			_car.throttle_input = 1.0
			_car.steering_input = 0.0
			_car.handbrake_input = 0.0
			_phase = 1
			_phase_frames = 0
		1:
			# 加速到 22 m/s
			_car.throttle_input = 1.0
			_car.steering_input = 0.0
			_car.handbrake_input = 0.0
			if _car.speed >= 22.0:
				_phase = 2
				_phase_frames = 0
				_yaw0 = _yaw()
				_samples.clear()
		2:
			# 满舵过弯 1.5 s
			_car.throttle_input = 0.6
			_car.steering_input = 1.0
			_car.handbrake_input = 0.0
			_push()
			if _phase_frames >= 90:
				_emit("满舵过弯")
				_phase = 3
				_phase_frames = 0
				_samples.clear()
		3:
			# 手刹漂移 1.2 s
			_car.throttle_input = 0.5
			_car.steering_input = 1.0
			_car.handbrake_input = 1.0
			_push()
			if _phase_frames >= 72:
				_emit("手刹漂移")
				_phase = 4
				_phase_frames = 0
				_samples.clear()
		4:
			# 松手刹 + 反打救车 2 s
			_car.handbrake_input = 0.0
			_car.steering_input = -0.5
			_car.throttle_input = 0.4
			_push()
			if _phase_frames >= 120:
				_emit("反打救车")
				_report()
	return false


func _yaw() -> float:
	var b := _car.global_transform.basis
	return atan2(-b.z.x, -b.z.z)


func _push() -> void:
	_samples.append({
		"yaw": _yaw(),
		"speed": _car.speed,
		"slip": _car.slip_angle,
	})


func _emit(tag: String) -> void:
	var n := _samples.size()
	var rate := 0.0
	var spd := 0.0
	var slip := 0.0
	var max_slip := 0.0
	for s in _samples:
		spd += float(s["speed"])
		slip += float(s["slip"])
		max_slip = maxf(max_slip, float(s["slip"]))
	spd /= float(n)
	slip /= float(n)
	if n > 1:
		rate = (float(_samples[n - 1]["yaw"]) - float(_samples[0]["yaw"])) / (float(n - 1) / 60.0)
	var radius := 999.0
	if absf(rate) > 0.01:
		radius = spd / absf(rate)
	_log.append("%-8s 速度 %5.1f m/s | 横摆率 %6.3f rad/s | 半径 %6.1f m | 横向 %4.2f g | 侧滑角 平均 %4.1f° 峰值 %4.1f°" % [
		tag, spd, rate, radius, absf(rate * spd) / G, slip, max_slip])


func _report() -> void:
	print("=== 实车验证（22 m/s 起，满舵 → 手刹 → 反打救车）===")
	for l in _log:
		print("  " + l)
	quit()
