extends SceneTree
## 橡皮筋的实际效果诊断：AI 在「玩家领先」和「玩家同步」两种设定下，
## 到底跑多快、差多少。
##
## 门禁（test_ai_rubber_band）验的是**映射关系**（系数算得对不对），
## 这里验的是**端到端**：把系数真正喂进行驶循环，看 AI 的速度是不是真的变了。
##
## 用法: godot --headless --fixed-fps 60 --path . -s res://tools/diag_rubber_band_effect.gd

const Cases := preload("res://tools/gate_cases.gd")

## 每种设定跑多少帧（60 fps）：1800 帧 = 30 s。
const RUN_FRAMES := 1800
## 赛道：菜单第一张（沙漠），走全部分叉。
const MAP_CASE := "desert"

var _lib: MaterialLib
var _path: TrackPath
var _route: TrackRoute
var _world: Dictionary
var _body: StaticBody3D

var _frame := 0
var _phase := 0
var _run := 0
var _car: RallyCar
var _driver: AIDriver
## 本轮设定：玩家领先多少（圈的比例）
var _lead := 0.0
var _dist := 0.0
var _last_pos := Vector3.ZERO
var _speed_sum := 0.0
var _samples := 0
var _results: Array = []


func _initialize() -> void:
	print("=== 橡皮筋端到端效果诊断 ===")
	_lib = MaterialLib.new(20260901)
	var built := Cases.build_world(Cases.menu_case(MAP_CASE), _lib)
	_path = built["path"]
	_world = built["world"]
	_route = _path.build_route(Cases.take_of({"take_all": true}, _path))

	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = _world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	# 两轮：先「玩家领先 30% 圈」，再「玩家跟 AI 同步」
	_lead = 0.3
	_start_run()


func _start_run() -> void:
	if _car != null:
		_car.queue_free()
		_car = null
	_driver = null
	_frame = 0
	_dist = 0.0
	_speed_sum = 0.0
	_samples = 0

	_car = CarFactory.build_default(_lib, "B") as RallyCar
	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state,
		_world["heights"], _world["res"], _world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z),
		_path.surface_normal(idx))
	root.add_child(_car)
	# 入树之后再取世界坐标：节点没进树时 global_position 读不到
	_last_pos = _car.global_position
	_driver = AIDriver.new()
	_driver.setup(_car, _route)
	_driver.active = true
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	# 玩家进度：AI 的进度 + 领先量（用 AI 自己的进度当基准，玩家一直在前面）
	_driver.player_progress_provider = func() -> float:
		return _driver.progress() + _lead
	_driver.progress_length = _path.total_length
	root.add_child(_driver)


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > RUN_FRAMES + 10:
		_finish_run()
		return _run >= 2
	if _car == null:
		return false
	_dist += _car.global_position.distance_to(_last_pos)
	_last_pos = _car.global_position
	_speed_sum += _car.speed
	_samples += 1
	return false


func _finish_run() -> void:
	var avg := _speed_sum / maxf(float(_samples), 1.0)
	var band := _driver.band_factor()
	_results.append({
		"lead": _lead, "avg_speed": avg, "dist": _dist,
		"band": band, "speed": _car.speed,
	})
	print("  玩家领先 %5.1f%% 圈 → 橡皮筋系数 %.3f   平均速度 %5.1f m/s   行驶 %6.0f m   末速 %5.1f m/s" % [
		_lead * 100.0, band, avg, _dist, _car.speed])

	_run += 1
	if _run >= 2:
		print("")
		var fast: Dictionary = _results[0]
		var slow: Dictionary = _results[1]
		var d_avg := float(fast["avg_speed"]) - float(slow["avg_speed"])
		var d_dist := float(fast["dist"]) - float(slow["dist"])
		print(">>> 橡皮筋让 AI 平均快 %.1f m/s（%.1f%%），30 s 内多跑 %.0f m" % [
			d_avg, d_avg / maxf(float(slow["avg_speed"]), 0.01) * 100.0, d_dist])
		if d_avg <= 0.5:
			print(">>> ✗ 橡皮筋几乎没有效果（差 %.2f m/s）—— 系数可能没真正进到行驶循环里" % d_avg)
			quit(1)
			return
		print(">>> ✓ 橡皮筋确实让落后的 AI 跑得更快")
		quit(0)
		return
	# 第二轮：玩家与 AI 同步（系数 = 1）
	_lead = 0.0
	_start_run()
