extends SceneTree
## 操控手感基准：平整场地上量出极速 / 加速 / 稳态转弯 / 极限抓地 / 手刹甩尾 / 刹车 / 倒车。
## 必须用 --fixed-fps 60 运行，保证每次结果完全一致，可直接对比调参前后。
##
## 这不是门禁，是**基准表**：只打印数字，没有判据、没有退出码（永远返回 0）。
## 它的用途是调参时对比「改之前 / 改之后」的两组数据。
## 真正会判红的门禁是 tools/test_*.gd（退出码非 0 时 CI 报红）。
##
## 用例字段：
##   mode      极速 | 转向 | 手刹 | 刹车 | 倒车
##   speed     目标速度 (m/s)
##   steer     转向输入 0~1
##   throttle  油门（省略则按速度自动维持）
##   steer_max 覆盖最大转向角（rad）
##   grip      覆盖轮胎抓地参数
##   hb_yaw / hb_grip / hb_brake   手刹偏航力矩 / 后轮抓地 / 后轮制动力倍率
##   brake_force 覆盖每轮最大制动力 (N)

const G := 9.8
const DEFAULT_STEER_MAX := 0.42
const TOP_SPEED_FRAMES := 900      ## 极速用例的加速时长（900 帧 = 15 s）
const REVERSE_FRAMES := 600        ## 倒车用例的时长（600 帧 = 10 s，足够退到稳态）
const KMH_100 := 27.7778           ## 100 km/h 的 m/s
const KMH_20 := 5.5556             ## 20 km/h 的 m/s（倒车加速用时按它量）

const TESTS := [
	{"mode": "极速"},
	{"mode": "转向", "speed": 10.0, "steer": 0.6, "grip": 1.0},
	{"mode": "转向", "speed": 16.0, "steer": 0.6, "grip": 1.0},
	{"mode": "转向", "speed": 22.0, "steer": 0.6, "grip": 1.0},
	{"mode": "转向", "speed": 28.0, "steer": 0.6, "grip": 1.0},
	{"mode": "转向", "speed": 22.0, "steer": 1.0, "grip": 1.0},
	{"mode": "转向", "speed": 22.0, "steer": 1.0, "grip": 2.0},
	{"mode": "手刹", "speed": 22.0, "steer": 1.0, "throttle": 0.45,
		"hb_yaw": 1800.0, "hb_grip": 1.0},
	{"mode": "手刹", "speed": 16.0, "steer": 1.0, "throttle": 0.45,
		"hb_yaw": 1800.0, "hb_grip": 1.0},
	{"mode": "刹车", "speed": 20.0, "steer": 0.0, "brake_force": 45.0},
	{"mode": "倒车"},
]

var _frame := 0
var _car: RallyCar
var _case := 0
var _phase := 0        ## 1=加速 2=稳态转向/手刹/刹车
var _phase_frames := 0
var _hold := 0
var _yaw0 := 0.0
var _results: Array = []
var _path := 0.0
var _last_pos := Vector3.ZERO
var _max_y := 0.0
var _y0 := 0.0
var _speed0 := 0.0
var _top_speed := 0.0
var _t_100 := -1.0
var _t_rev20 := -1.0
var _accel_hist: Array[float] = []
var _max_accel := 0.0


func _initialize() -> void:
	var lib := MaterialLib.new(20260901)
	# 平整试验场：一个大方块，顶面在 y=0
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(600.0, 4.0, 600.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	ground.add_child(cs)
	root.add_child(ground)

	# BENCH_CAR 环境变量可以指定要测哪台车（车模 FBX 路径）。
	# 不设就用默认车型。七台车的轮距 / 轮半径不一样，抓地力也会不一样，
	# AI 的限速常数得按最差的那台来。
	var car_path := OS.get_environment("BENCH_CAR")
	var car_model: CarModel = null
	if not car_path.is_empty():
		# 自制的 glb 走 GAME 约定（导出时车头已经对到 -Z），FBX 车包要补 180° 翻转
		var conv := CarModel.Convention.GAME if car_path.ends_with(".glb") else CarModel.Convention.FBX
		car_model = CarModel.get_model(car_path, conv)
	if car_model == null:
		_car = CarFactory.build_default(lib, "H")
	else:
		_car = CarFactory.build_car(lib, car_model, "H")
	_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(_car)


func _cur() -> Dictionary:
	return TESTS[_case]


func _opt(key: String, fallback: float) -> float:
	var t := _cur()
	if t.has(key):
		return float(t[key])
	return fallback


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 5:
		return false
	if _frame > 12000:
		print("[警告] 帧数超限，强制结束")
		_report()
		return true

	if _phase == 0:
		_begin_case()
		return false

	_phase_frames += 1

	if _phase == 1:
		# 直线全油门：既用于加速到目标速度，也是极速用例本体
		_car.throttle = 1.0
		_car.brake_input = 0.0
		_car.steer = 0.0
		_car.handbrake = false
		_top_speed = maxf(_top_speed, _car.speed)
		# 峰值加速度：按 15 帧（0.25 s）窗口平滑，避免悬挂抖动造成的假峰值
		_accel_hist.append(_car.speed)
		if _accel_hist.size() > 15:
			_accel_hist.pop_front()
		if _accel_hist.size() == 15:
			_max_accel = maxf(_max_accel, (_accel_hist[14] - _accel_hist[0]) / (14.0 / 60.0))
		if _t_100 < 0.0 and _car.speed >= KMH_100:
			_t_100 = float(_phase_frames) / 60.0
		if String(_cur()["mode"]) == "极速":
			if _phase_frames >= TOP_SPEED_FRAMES:
				_record()
			return false
		if _car.speed >= float(_cur()["speed"]):
			_phase = 2
			_hold = 0
			_yaw0 = _yaw()
		return false

	if _phase == 3:
		# 倒车：只按「刹车」键（低速时 = 倒挡），从静止一路退到稳态
		_car.throttle = 0.0
		_car.brake_input = 1.0
		_car.steer = 0.0
		_car.handbrake = false
		var rev := _rev_speed()
		_top_speed = maxf(_top_speed, rev)
		if _t_rev20 < 0.0 and rev >= KMH_20:
			_t_rev20 = float(_phase_frames) / 60.0
		if _phase_frames >= REVERSE_FRAMES:
			_record()
		return false

	if _phase == 2:
		# 保持转向（手刹用例同时拉手刹），先稳定再测
		var t := _cur()
		var mode := String(t["mode"])
		if mode == "刹车":
			_car.throttle = 0.0
			_car.brake_input = 1.0
			_car.steer = 0.0
			_car.handbrake = false
			_hold += 1
			_path += _car.global_position.distance_to(_last_pos)
			_last_pos = _car.global_position
			_max_y = maxf(_max_y, _car.global_position.y)
			if _hold >= 30:
				_record()
			return false
		if mode == "手刹":
			# 甩尾需要给油维持动力，否则后轮制动力会把车直接拖停
			_car.throttle = _opt("throttle", 0.45)
		else:
			_car.throttle = clampf((float(t["speed"]) - _car.speed) * 0.4, 0.0, 1.0)
		_car.brake_input = 0.0
		_car.steer = float(t["steer"])
		_car.handbrake = mode == "手刹"
		_hold += 1
		# 前 60 帧用于稳定，之后 30 帧用于测量
		if _hold == 60:
			_yaw0 = _yaw()
		if _hold == 90:
			_record()   # _record() 内部会把 _phase 置 0，进入下一个用例
	return false


func _yaw() -> float:
	var b := _car.global_transform.basis
	return atan2(-b.z.x, -b.z.z)


## 倒车速度（m/s）：车头方向的速度取负，只算「往后退」的那部分。
## 不能用 _car.speed（总速率）—— 侧滑时它把横向分量也算进去。
func _rev_speed() -> float:
	var fwd := -_car.global_transform.basis.z
	return maxf(0.0, -_car.linear_velocity.dot(fwd))


func _record() -> void:
	var dyaw := absf(_yaw() - _yaw0)
	var dt := 30.0 / 60.0
	var rate := dyaw / dt
	var v := maxf(_car.speed, 0.1)
	var radius := 999.0
	if rate > 0.01:
		radius = v / rate
	var lat_g := (rate * v) / G
	# 车身侧滑角：速度方向与车头方向的夹角
	var fwd := -_car.global_transform.basis.z
	fwd.y = 0.0
	var vel := _car.linear_velocity
	vel.y = 0.0
	var slip := 0.0
	if fwd.length_squared() > 0.001 and vel.length_squared() > 0.01:
		var f := fwd.normalized()
		var vl := vel.normalized()
		slip = rad_to_deg(acos(clampf(f.dot(vl), -1.0, 1.0)))
	_results.append({
		"mode": String(_cur()["mode"]),
		"target": float(_cur()["speed"]) if _cur().has("speed") else 0.0,
		"steer": float(_cur()["steer"]) if _cur().has("steer") else 0.0,
		"grip": _car.grip,
		"steer_max": _car.max_steer_angle,
		"hb_yaw": _car.handbrake_yaw,
		"hb_grip": _car.handbrake_grip,
		"speed": v,
		"rate": rate,
		"radius": radius,
		"lat_g": lat_g,
		"slip": slip,
		"path": _path,
		"launch": _max_y - _y0,
		"decel": (_speed0 - v) / 0.5,
		"brake_force": _car.max_brake_force,
		"top_speed": _top_speed,
		"t_100": _t_100,
		"t_rev20": _t_rev20,
		"max_accel": _max_accel,
	})
	_case += 1
	_phase = 0
	if _case >= TESTS.size():
		_report()


func _begin_case() -> void:
	_car.reset_to(Vector3(0, -RallyCar.REST_SAG, 0), 0.0)
	_car.linear_velocity = Vector3.ZERO
	_car.grip = _opt("grip", 1.0)
	_car.max_steer_angle = _opt("steer_max", DEFAULT_STEER_MAX)
	_car.handbrake_yaw = _opt("hb_yaw", 1800.0)
	_car.handbrake_grip = _opt("hb_grip", 1.0)
	_car.handbrake_brake = _opt("hb_brake", 1.4)
	_car.max_brake_force = _opt("brake_force", 45.0)
	_path = 0.0
	_last_pos = _car.global_position
	_y0 = _car.global_position.y
	_max_y = _y0
	_top_speed = 0.0
	_t_100 = -1.0
	_t_rev20 = -1.0
	_accel_hist.clear()
	_max_accel = 0.0
	_phase_frames = 0
	var mode := String(_cur()["mode"])
	if mode == "刹车":
		# 刹车用例：直接给定初速直线刹停，不走加速阶段
		_car.linear_velocity = Vector3(0.0, 0.0, -float(_cur()["speed"]))
		_speed0 = float(_cur()["speed"])
		_phase = 2
		_hold = 0
		return
	if mode == "倒车":
		# 倒车用例：从静止开始，全程只按刹车键
		_speed0 = 0.0
		_phase = 3
		_hold = 0
		return
	_speed0 = 0.0
	_phase = 1
	_hold = 0


func _report() -> void:
	print("=== 加速 / 极速（平整场地，--fixed-fps 60）===")
	for r in _results:
		if String(r["mode"]) != "极速":
			continue
		var t100 := float(r["t_100"])
		var t100_txt := "未达到"
		if t100 >= 0.0:
			t100_txt = "%.2f s" % t100
		print("  极速 %.1f m/s (%.0f km/h)   0→100km/h 用时 %s   峰值加速度 %.1f m/s²" % [
			float(r["top_speed"]), float(r["top_speed"]) * 3.6, t100_txt, float(r["max_accel"])])

	print("")
	print("=== 倒车（平整场地，只按刹车键，从静止开始）===")
	for r in _results:
		if String(r["mode"]) != "倒车":
			continue
		var t20 := float(r["t_rev20"])
		var t20_txt := "未达到"
		if t20 >= 0.0:
			t20_txt = "%.2f s" % t20
		print("  倒车极速 %.1f m/s (%.0f km/h)   0→20km/h 用时 %s" % [
			float(r["top_speed"]), float(r["top_speed"]) * 3.6, t20_txt])

	print("")
	print("=== 操控手感基准 ===")
	print("  用例   目标速度 转向  转向上限 实测速度   稳态横摆率    转弯半径   横向g   车身侧滑角")
	for r in _results:
		var mode := String(r["mode"])
		if mode == "极速" or mode == "刹车" or mode == "倒车":
			continue
		var tag := ""
		if mode == "手刹":
			tag = " (yaw%.0f grip%.1f)" % [float(r["hb_yaw"]), float(r["hb_grip"])]
		print("  %-4s  %6.1f %5.2f   %5.2f  %7.1f   %9.3f rad/s  %8.1f m  %5.2f   %6.1f°%s" % [
			mode, float(r["target"]), float(r["steer"]), float(r["steer_max"]),
			float(r["speed"]), float(r["rate"]), float(r["radius"]),
			float(r["lat_g"]), float(r["slip"]), tag])

	print("")
	print("=== 刹车力（20 m/s 初速直线刹停）===")
	print("  每轮制动力    减速度    0.5s 路程   车身抬升")
	for r in _results:
		if String(r["mode"]) != "刹车":
			continue
		print("  %7.0f N   %6.1f m/s²   %7.2f m   %+6.3f m" % [
			float(r["brake_force"]), float(r["decel"]), float(r["path"]), float(r["launch"])])
	quit()
