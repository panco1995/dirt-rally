extends SceneTree
## 压力测试：赛道越来越紧凑 / 弯越来越急时，AI 还能不能跑完？
## 直接回答「未来更复杂更多的地图能不能用」。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_hard_track.gd

var _frame := 0
var _case := 0
var _started := false
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _lib: MaterialLib

var _body: StaticBody3D        ## 当前用例的地形碰撞体（切换用例时必须移除）
var _min_speed := 999.0
var _max_index := 0
var _prev_idx := 0
var _laps := 0
var _rescues := 0
var _last_rescues := 0
var _radius := 95.0
var _seed := 20260901
var _bad := 0              ## 不合格的半径档数

# 赛道基准半径：越小弯越急、赛道越短
const RADII := [95.0, 60.0, 45.0, 35.0, 28.0, 22.0]
const FRAMES := 2700        ## 每张图跑 45 s


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== AI 在不同难度赛道上的表现（每张图 45 s）===")


func _start_case() -> void:
	var field := TerrainField.new(_seed)
	_path = TrackPath.generate(field, _seed, 420, _radius)
	var world := WorldGen.build_terrain(field, _path, _lib, 320.0)

	# 切换用例时必须把上一张地形从物理空间里摘掉（见 test_ai_seeds.gd 的注释）
	if _body != null and is_instance_valid(_body):
		root.remove_child(_body)
		_body.queue_free()
	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	_car = CarFactory.build_car(_lib, Color(0.9, 0.22, 0.10), "T")
	_car.grip = 1.0
	var idx := _path.sample_count - 8
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, world["heights"], world["res"], world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)

	# 自检：物理空间里必须只有当前这一张地形。
	# 历史遗留的坑：切换用例时忘记移除上一张地形，多个种子的高度场会叠在同一个
	# 空间里，车实际开在最高的那张上 —— 测出来的「卡死」全是假的。
	var n_bodies := 0
	for c in root.get_children():
		if c is StaticBody3D:
			n_bodies += 1
	if n_bodies != 1:
		push_error("物理空间里有 %d 个地形体（应为 1）—— 测试结果不可信！" % n_bodies)
	_driver = AIDriver.new()
	_driver.setup(_car, _path)
	_driver.active = true
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	root.add_child(_driver)

	_min_speed = 999.0
	_max_index = 0
	_prev_idx = 0
	_laps = 0
	_rescues = 0
	_last_rescues = 0


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false

	var n := _path.sample_count
	var idx := _path.nearest_ahead(_car.global_position.x, _car.global_position.z, _driver.target_index, 90)
	if idx < _prev_idx and (_prev_idx - idx) > n / 2:
		_laps += 1
	_prev_idx = idx
	_max_index = maxi(_max_index, idx)
	if _frame > 60:
		_min_speed = minf(_min_speed, _car.speed)
	_rescues = _driver.recoveries

	if _frame >= FRAMES:
		var reach := float(_max_index) / float(n)
		var ok := reach > 0.95 and _rescues == 0
		print("  半径 %4.0f m  圈长 %5.1f m  |  过线 %d 次  到达度 %5.1f%%  最低速 %5.2f m/s  救援 %d 次  %s" % [
			_radius, _path.total_length, _laps, reach * 100.0, _min_speed, _rescues,
			"✓ 通过" if ok else "✗ 跑不完/频繁卡死"])
		if not ok:
			_bad += 1
		_case += 1
		if _case >= RADII.size():
			print("")
			if _bad == 0:
				print(">>> 以上全部通过的半径，说明该半径以上的地图 AI 都能跑完")
			else:
				print(">>> %d / %d 档半径不合格" % [_bad, RADII.size()])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0 if _bad == 0 else 1)
			return true
		_radius = float(RADII[_case])
		_frame = 1
		_started = false
		return false
	return false
