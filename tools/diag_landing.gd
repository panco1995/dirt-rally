extends SceneTree
## 诊断脚本（不是门禁）：真实赛道上复现「飞车落地」。
##
## 场景跟真赛道一致：
##   碰撞面 = 真实地形高度场（搓板路，有起伏有坡度）
##   可见路面 = 碰撞面 + RoadMesh.LIFT
##   陷深 = 可见路面 − 轮底
##
## 跟 tools/test_landing.gd（门禁）的区别：这里用**真实地形**，
## 门禁用平地。真实地形有搓板路和斜坡，落地姿态千差万别，
## 是玩家真正会遇到的情况。

const Cases := preload("res://tools/gate_cases.gd")
const DROP_H := 1.4      ## 跳板高度（TrackPath.JUMP_HEIGHT）
const SETTLE := 180

var _car: RallyCar
var _wheels: Array = []
var _heights: PackedFloat32Array
var _res: int
var _ws: float
var _points: Array = []
var _idx := 0
var _phase := 0
var _frame := 0
var _rec: Array = []
var _ground_y := 0.0
var _stuck := 0
var _max_sink := 0.0


func _initialize() -> void:
	var lib := MaterialLib.new(20260901)
	var c := Cases.menu_case("desert")
	var built := Cases.build_world(c, lib)
	var path: TrackPath = built["path"]
	var world: Dictionary = built["world"]
	_heights = world["heights"]
	_res = world["res"]
	_ws = world["world_size"]

	var body := StaticBody3D.new()
	var col := CollisionShape3D.new()
	col.shape = world["shape"]
	body.add_child(col)
	root.add_child(body)

	_car = CarFactory.build_default(lib, "P")
	root.add_child(_car)
	for w: Variant in [_car.front_left_wheel, _car.front_right_wheel,
			_car.rear_left_wheel, _car.rear_right_wheel]:
		_wheels.append(w)

	var n := path.sample_count
	for i in range(0, n, maxi(1, n / 13)):
		_points.append(path.points[i])
	_start_case()


func _start_case() -> void:
	var p: Vector3 = _points[_idx]
	_ground_y = WorldGen.sample_height(_heights, _res, _ws, p.x, p.z)
	_rec.clear()
	_frame = 0
	_phase = 0
	_max_sink = 0.0
	_car.reset_to(Vector3(p.x, _ground_y + DROP_H, p.z), 0.0)
	_car.linear_velocity = Vector3.ZERO
	_car.angular_velocity = Vector3.ZERO


func _process(_delta: float) -> bool:
	if _car == null:
		return true
	_frame += 1
	var touching := 0
	var deepest := -INF
	for w: Wheel in _wheels:
		if w.last_collider != null:
			touching += 1
		var bottom := w.wheel_node.global_position.y - w.tire_radius
		deepest = maxf(deepest, _ground_y + RoadMesh.LIFT - bottom)

	if _phase == 0:
		if touching > 0:
			_phase = 1
			_frame = 0
		elif _frame > 600:
			_report()
			_next()
		return false

	_max_sink = maxf(_max_sink, deepest)
	_rec.append({"y": _car.global_position.y, "deep": deepest, "touch": touching})
	if _frame >= SETTLE:
		_report()
		_next()
	return false


func _report() -> void:
	var min_y := INF
	var max_y := -INF
	var air := 0
	for r: Dictionary in _rec:
		min_y = minf(min_y, r["y"])
		max_y = maxf(max_y, r["y"])
		if int(r["touch"]) == 0:
			air += 1
	var end_y: float = _rec[_rec.size() - 1]["y"]
	var end_v := _car.linear_velocity.length()
	# 卡死判据：末态车身比当地地面低 0.30 m 以上（底盘顶地），且速度为 0
	var stuck := end_y < _ground_y - 0.30 and end_v < 0.5
	if stuck:
		_stuck += 1
	print("  #%2d  地面 %+.2f  最大陷深 %+.3f  最低车身 %+.3f  回弹 %.3f  末态车身 %+.3f  末态速度 %.2f  离地帧 %d%s" % [
		_idx, _ground_y, _max_sink, min_y, max_y - min_y, end_y, end_v, air,
		"   ← 底盘顶地卡死" if stuck else ""])


func _next() -> void:
	_idx += 1
	if _idx >= _points.size():
		print("")
		print("=== 真实赛道（desert）落差 %.1f m：卡死 %d / %d 个采样点 ===" % [
			DROP_H, _stuck, _points.size()])
		quit(0 if _stuck == 0 else 1)
		return
	_start_case()
