extends SceneTree
## 机位距离门禁：镜头到车的距离必须恒定，不能随车速越拉越远。
##
## 为什么要有这个门禁：
##   早先的 follow 机位是在**世界坐标**里平滑机位
##   （_base_pos.lerp(want_pos, 1 - exp(-6.5·dt))）。
##   直线加速时 want_pos 以车速往前跑，_base_pos 追不上，
##   稳态滞后 = 车速 × 时间常数 = v / 6.5 米：
##     15.6 m/s 时水平距离 5.80 → 8.24 m
##     极速 33 m/s 时是 10.9 m —— 车在画面里小了一半。
##   这种问题看着像「速度感」，很容易被当成手感慢慢改回去，
##   所以在这里钉死：**任何车速下，距离都必须等于视角表里写死的值**。
##
## 判据：
##   1. 平整场地直线全油门（0 → 极速），距离恒等于视角表的值
##   2. 最高速时的距离不比起步时大（直白的「越跑越远」检查）
##   3. 车速真的拉起来了（不然判据 1 是空转）
##   4. 每个视角都要验：follow（追尾）和 attached（引擎盖）都得恒定
##
## 测量用的是 CameraRig 实测的机位变换（focus_distance_h / focus_distance），
## 不是按公式反推的 —— 这样验的是真实行为，不是自己跟自己对答案。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_camera_distance.gd

const DRIVE_FRAMES := 900      ## 每个视角直线全油门 15 s
const SAMPLE_EVERY := 15       ## 每 15 帧采一次
const PRINT_EVERY := 4         ## 每 4 个采样打一行（1 s 一行，别刷屏）
const TOL := 0.05              ## 允许偏差（米）
const MIN_TOP_SPEED := 20.0    ## 车速至少要到这个值，否则判据是空转

var _frame := 0
var _car: RallyCar
var _cam: CameraRig
var _samples: Array = []
var _bad := 0


func _initialize() -> void:
	print("=== 机位距离门禁 ===")
	print("  判据: 任何车速下 镜头离车的距离都等于视角表写死的值")
	var lib := MaterialLib.new(20260901)
	# 平整试验场：车要直线跑 800 多米，场地给大一点，免得开出边缘掉下去
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(3000.0, 4.0, 3000.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	ground.add_child(cs)
	root.add_child(ground)

	_car = CarFactory.build_default(lib, "H")
	_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	root.add_child(_car)

	_cam = CameraRig.new()
	root.add_child(_cam)
	_cam.setup(_car)


## 这个视角写死的机位到车的距离（水平 / 空间），单位米
func _expected(spec: Dictionary) -> Vector2:
	if str(spec["kind"]) == "follow":
		var d := float(spec["distance"])
		var h := float(spec["height"])
		return Vector2(d, sqrt(d * d + h * h))
	var off: Vector3 = spec["offset"]
	return Vector2(Vector2(off.x, off.z).length(), off.length())


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 10:
		return false

	# 直线全油门：不打方向，车一路往前跑
	_car.throttle = 1.0
	_car.brake_input = 0.0
	_car.steer = 0.0
	_car.handbrake = false

	# 一个视角跑 DRIVE_FRAMES 帧，然后切下一个
	var total := CameraRig.VIEWS.size() * DRIVE_FRAMES
	if _frame > 1 and (_frame - 1) % DRIVE_FRAMES == 0:
		_cam.set_view((_frame - 1) / DRIVE_FRAMES)

	if _frame % SAMPLE_EVERY == 0 and _frame <= total:
		var idx := _cam.focus_view()
		var spec: Dictionary = CameraRig.VIEWS[idx]
		var want := _expected(spec)
		_samples.append({
			"speed": _car.speed,
			"dist_h": _cam.focus_distance_h(),
			"dist_3d": _cam.focus_distance(),
			"want_h": want.x,
			"want_3d": want.y,
			"clean": _cam.focus_clean(),
			"view": str(spec["id"]),
		})

	if _frame > total:
		_report()
		return true
	return false


func _report() -> void:
	print("")
	print("%-8s %-10s %-10s %-10s %-10s %s" % [
		"车速m/s", "水平距离", "空间距离", "期望水平", "期望空间", "视角"])
	var i := 0
	for s in _samples:
		if not bool(s["clean"]):
			continue
		if i % PRINT_EVERY == 0:
			print("%-8.1f %-10.2f %-10.2f %-10.2f %-10.2f %s" % [
				s["speed"], s["dist_h"], s["dist_3d"], s["want_h"], s["want_3d"], s["view"]])
		i += 1
	print("")

	# 每个视角的统计：首个 / 末个采样、样本数、偏差最大值
	var stats := {}      ## {视角 id: {"first":…, "last":…, "n":…, "worst":…, "speed0":…, "speed1":…}}
	var max_speed := 0.0
	var min_speed := 1e9
	var worst_msg := ""
	var worst_dev := 0.0
	for s in _samples:
		if not bool(s["clean"]):
			continue
		var id := str(s["view"])
		var speed := float(s["speed"])
		var dh := absf(float(s["dist_h"]) - float(s["want_h"]))
		var d3 := absf(float(s["dist_3d"]) - float(s["want_3d"]))
		var dev := maxf(dh, d3)
		max_speed = maxf(max_speed, speed)
		min_speed = minf(min_speed, speed)
		if not stats.has(id):
			stats[id] = {
				"first": float(s["dist_h"]), "last": float(s["dist_h"]),
				"n": 0, "speed0": speed, "speed1": speed,
			}
		var st: Dictionary = stats[id]
		st["last"] = float(s["dist_h"])
		st["speed1"] = speed
		st["n"] = int(st["n"]) + 1
		# 只有超出容差才算不合格；偏差本身再记下来，用来报告最大偏差
		if dev > TOL and worst_msg == "":
			worst_msg = "视角 %s 在车速 %.1f m/s 时水平距离 %.2f m（应 %.2f m）、空间距离 %.2f m（应 %.2f m）" % [
				id, speed, s["dist_h"], s["want_h"], s["dist_3d"], s["want_3d"]]
		if dev > worst_dev:
			worst_dev = dev

	# 判据 4：每个视角都验到了
	if stats.size() != CameraRig.VIEWS.size():
		_bad += 1
		print("✗ 只验到 %d 个视角（应 %d 个）" % [stats.size(), CameraRig.VIEWS.size()])
	else:
		print("✓ %d 个视角都测到了" % stats.size())

	# 判据 3：车速真的拉起来了
	if max_speed < MIN_TOP_SPEED:
		_bad += 1
		print("✗ 最高速只有 %.1f m/s（应 ≥ %.1f），距离判据是空转" % [max_speed, MIN_TOP_SPEED])
	else:
		print("✓ 车速 %.1f → %.1f m/s（%.0f km/h），判据不是空转" % [
			min_speed, max_speed, max_speed * 3.6])

	# 判据 1：距离恒等于视角表写死的值
	if worst_msg != "":
		_bad += 1
		print("✗ 距离不恒定：%s（最大偏差 %.3f m，容差 %.2f m）" % [worst_msg, worst_dev, TOL])
	else:
		print("✓ 全程距离都等于视角表写死的值（最大偏差 %.3f m，容差 %.2f m）" % [worst_dev, TOL])

	# 判据 2：最高速时的距离不比起步时大
	var grew := ""
	for id in stats.keys():
		var st2: Dictionary = stats[id]
		var d := float(st2["last"]) - float(st2["first"])
		if d > TOL:
			grew += "视角 %s 从 %.2f m 涨到 %.2f m（车速 %.1f → %.1f m/s）；" % [
				id, st2["first"], st2["last"], st2["speed0"], st2["speed1"]]
	if grew != "":
		_bad += 1
		print("✗ 镜头越跑越远：%s" % grew)
	else:
		var detail := ""
		for id2 in stats.keys():
			var st3: Dictionary = stats[id2]
			detail += "%s %.2f→%.2f m；" % [id2, st3["first"], st3["last"]]
		print("✓ 镜头没有越跑越远：%s" % detail)

	print("")
	if _bad == 0:
		print(">>> 机位距离门禁通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
