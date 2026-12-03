extends SceneTree
## AI 逐秒诊断：每台 AI 车的速度 / 赛道进度 / 救援次数 / 倒挡状态。
##
## 用途：AI 长跑门禁只看「有没有停滞」，看不出「为什么慢」。
## 改车模之后 AI 圈数掉了一大截，这个脚本用来定位是哪一段在磨时间。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/diag_ai_cars.gd

const SECONDS := 90.0

var _main: Node3D
var _started := false
var _frame := 0
var _hits := {}


func _on_impact(strength: float, who: int) -> void:
	_hits[who] = int(_hits.get(who, 0)) + 1


func _initialize() -> void:
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _press_start_key() -> void:
	var down := InputEventKey.new()
	down.keycode = KEY_SPACE
	down.physical_keycode = KEY_SPACE
	down.pressed = true
	Input.parse_input_event(down)
	var up := InputEventKey.new()
	up.keycode = KEY_SPACE
	up.physical_keycode = KEY_SPACE
	up.pressed = false
	Input.parse_input_event(up)


func _process(_delta: float) -> bool:
	if not _started:
		if _main.get("player") == null:
			return false
		_press_start_key()
		if _main.get("_loading_layer") != null:
			return false
		_started = true
		var cars: Array = _main.get("ai_cars")
		for i in cars.size():
			cars[i].connect("impact", _on_impact.bind(i))
		return false

	_frame += 1
	if _frame % 60 == 0:
		_report(float(_frame) / 60.0)
	if _frame > int(SECONDS * 60.0):
		_report(float(_frame) / 60.0)
		return true
	return false


func _report(t: float) -> void:
	var cars: Array = _main.get("ai_cars")
	var drivers: Array = _main.get("ai_drivers")
	print("── t=%.0fs ──" % t)
	for i in cars.size():
		var c = cars[i]
		var d = drivers[i]
		print("  ai%d  速度=%5.1f m/s  进度=%6.1f  救援=%d  倒挡=%s  转向=%+.2f  油门=%.2f  刹车=%.2f  目标速=%5.1f  前车限速=%5.1f  偏离=%4.1f  车头朝上=%+.2f  接地=%s  撞击=%d" % [
			i, c.speed, d.target_index, d.recoveries,
			"是" if d._reverse_timer > 0.0 else "否",
			c.steer, c.throttle, c.brake_input,
			d.target_speed_at(d.target_index),
			d._probe_blocker(),
			_offset(c),
			c.global_transform.basis.y.y,
			"是" if c.grounded else "否",
			int(_hits.get(i, 0)),
		])


## 车到赛道中心线的横向距离（米）
func _offset(car) -> float:
	var path = _main.get("path")
	if path == null:
		return 0.0
	var idx: int = path.nearest_ahead(car.global_position.x, car.global_position.z, 0, 9999)
	var p: Vector3 = path.points[idx]
	return Vector2(car.global_position.x - p.x, car.global_position.z - p.z).length()
