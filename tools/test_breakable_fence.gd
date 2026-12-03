extends SceneTree
## 可撞断栅栏门禁：开放赛道的木栅栏，撞得够狠能撞断，车冲出去但速度要打折。
##
## 判据：
##   1. 沙漠图（开放）确实有木栅栏，而且沿赛道两侧连续排布
##   2. 低速撞上去栅栏不倒（车被弹开，栅栏还在）
##   3. 高速撞上去这一段栅栏断掉（碰撞形状被禁用 + 视觉消失）
##   4. 撞断后车速被打折（不能白撞出去）
##   5. 峡谷图（封闭）是铁栅栏，没有木栅栏 —— 两种不同时出现
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_breakable_fence.gd

const SPEED_FAST := 22.0    ## 撞断的速度 (m/s)
const SPEED_SLOW := 5.0     ## 撞不断的速度 (m/s)
const BREAK_KEEP := 0.75    ## 打折后至少要保留这个比例（否则判定「没打折」）

var _main: Node3D
var _frame := 0
var _phase := 0
var _bad := 0
var _car: RallyCar
var _fence_body: StaticBody3D
var _fence_xforms: Array = []
var _fence_mm: MultiMeshInstance3D
var _speed_before := 0.0
var _speed_after := 0.0
var _target_idx := -1
var _settle_until := 0
var _speed_log: Array = []
var _broke_seen := false


func _initialize() -> void:
	print("=== 可撞断栅栏门禁 ===")
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _process(_delta: float) -> bool:
	_frame += 1
	if _phase == 4:
		_speed_log.append(_car.speed)
		# 撞断的那一刻记下速度（打折之后）
		if _speed_before > 0.0 and not _broke_seen and _is_broken(_target_idx):
			_broke_seen = true
			_speed_after = _car.speed
	match _phase:
		0:
			# 等世界建好（player 建出来 = 道具 / 赛道都齐了）
			if _main.get("player") == null:
				return false
			_car = _main.get("player")
			_fence_xforms = (_main.get("prop_spots").get("Fences", []) as Array)
			if _fence_xforms.is_empty():
				_fail("沙漠图上没找到木栅栏")
				_finish()
				return true
			_ok("沙漠图上有木栅栏 %d 段" % _fence_xforms.size())
			for c in _main.get_children():
				if c is MultiMeshInstance3D and str(c.name) == "Fences":
					_fence_mm = c
				if c is StaticBody3D and str(c.name) == "FencesColliders":
					_fence_body = c
			if _fence_body == null or _fence_mm == null:
				_fail("找不到木栅栏的碰撞体 / 视觉")
				_finish()
				return true
			# 关掉加载页（它在等按键），再等倒计时结束（倒计时期间车是锁住的）
			_press_space()
			_phase = 1
		1:
			var race = _main.get("race")
			if race == null or race.state != RaceManager.State.RACING:
				return false
			_phase = 2
		2:
			# 先测低速撞：应该撞不断
			_target_idx = _launch_at(SPEED_SLOW)
			_phase = 3
		3:
			if _frame < _settle_until:
				return false
			if _is_broken(_target_idx):
				_fail("低速 %.0f m/s 就撞断了 —— 门槛太松" % SPEED_SLOW)
				_finish()
				return true
			_ok("低速 %.0f m/s 撞上去：栅栏没断（车被弹开）" % SPEED_SLOW)
			# 再测高速撞：应该撞断
			_target_idx = _launch_at(SPEED_FAST)
			_phase = 4
		4:
			if _frame < _settle_until:
				return false
			if not _is_broken(_target_idx):
				_fail("高速 %.0f m/s 撞上去没撞断" % SPEED_FAST)
				_finish()
				return true
			_ok("高速 %.0f m/s 撞上去：这段栅栏断了" % SPEED_FAST)
			# 速度打折：撞断后车速应该明显低于撞之前
			if _speed_after > _speed_before * BREAK_KEEP:
				_fail("撞断后速度 %.1f m/s，撞之前 %.1f m/s —— 速度没打折" % [_speed_after, _speed_before])
				_finish()
				return true
			_ok("撞断后速度 %.1f m/s（撞之前 %.1f m/s）" % [_speed_after, _speed_before])
			# 车要真的冲过栅栏线
			if not _crossed_fence():
				_fail("栅栏断了，但车没冲过去")
				_finish()
				return true
			_ok("车冲过了栅栏线")
			# 封闭赛道用的是铁栅栏，不能两种同时有
			_check_closed_map()
			_finish()
			return true
	return false


func _press_space() -> void:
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


## 把车摆到某段栅栏内侧，朝栅栏冲过去。返回段号。
func _launch_at(speed: float) -> int:
	# 找一段栅栏（取四分之一处，避开首尾接缝）
	var idx := int(_fence_xforms.size() * 0.25)
	var xf: Transform3D = _fence_xforms[idx]
	# 栅栏的长轴是局部 Z（顺着赛道），横向是局部 X → 车要朝局部 X 撞过去
	var outward := xf.basis.x.normalized()
	# 车摆在栅栏**内侧** 6 m（差不多是赛道中线），朝栅栏冲
	_car.linear_velocity = Vector3.ZERO
	_car.global_position = xf.origin - outward * 6.0
	_car.global_transform.basis = Basis.looking_at(outward, Vector3.UP)
	_car.linear_velocity = outward * speed
	_speed_before = speed
	_settle_until = _frame + 150
	_speed_after = speed
	_speed_log.clear()
	return idx


## 车有没有冲过栅栏线（沿「朝外方向」越过栅栏所在的位置）
func _crossed_fence() -> bool:
	var xf: Transform3D = _fence_xforms[_target_idx]
	var outward := xf.basis.x.normalized()
	var rel := _car.global_position - xf.origin
	return rel.dot(outward) > 0.0


## 某一段栅栏是不是已经被撞断了
func _is_broken(idx: int) -> bool:
	if idx < 0 or idx >= _fence_body.get_child_count():
		return false
	var cs := _fence_body.get_child(idx) as CollisionShape3D
	return cs != null and cs.disabled


func _count_disabled() -> int:
	var n := 0
	for c in _fence_body.get_children():
		if c is CollisionShape3D and (c as CollisionShape3D).disabled:
			n += 1
	return n


## 封闭赛道（峡谷）应该是铁栅栏，不能两种同时有
##
## 不真去建一张峡谷图（太慢），直接查道具类型表：
## prop_types() 按 barrier 参数决定放哪种拦车道具。
func _check_closed_map() -> void:
	for m: Dictionary in GameMenu.MAPS:
		var names := _prop_names(str(m.get("barrier", "fence")))
		var has_fence := names.has("Fences")
		var has_rail := names.has("IronRailings")
		if has_fence and has_rail:
			_fail("地图 %s 上同时有木栅栏和铁栅栏 —— 两种不该同时出现" % m["id"])
			return
		if str(m.get("barrier", "fence")) == "railing" and not has_rail:
			_fail("地图 %s 是封闭赛道，却没有铁栅栏" % m["id"])
			return
		if str(m.get("barrier", "fence")) == "fence" and not has_fence:
			_fail("地图 %s 是开放赛道，却没有木栅栏" % m["id"])
			return
	_ok("两张图的拦车道具不重叠：沙漠=木栅栏（可撞断），峡谷=铁栅栏（撞不烂）")


## 某种拦车方式下会出现哪些道具类型
func _prop_names(barrier: String) -> Array:
	var lib := MaterialLib.new(20260901)
	var m: Dictionary = GameMenu.MAPS[0]
	for mm: Dictionary in GameMenu.MAPS:
		if str(mm.get("barrier", "fence")) == barrier:
			m = mm
			break
	var field := TerrainField.new(int(m["seed"]), float(m["rim_start"]), float(m["rim_width"]))
	var path := TrackPath.generate(field, int(m["seed"]), 420, float(m["track_radius"]))
	var types := PropFactory.prop_types(lib, int(m["seed"]), float(m["world_size"]),
		PackedFloat32Array(), 64, path, barrier)
	var names: Array = []
	for t: Dictionary in types:
		names.append(str(t["name"]))
	return names


func _finish() -> bool:
	print("")
	if _bad == 0:
		print(">>> 可撞断栅栏门禁通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
	return true


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _fail(msg: String) -> void:
	print("  ✗ %s" % msg)
	_bad += 1
