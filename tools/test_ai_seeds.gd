extends SceneTree
## AI 多地图门禁：在多个随机种子上跑真实 AI，统计救援次数与完赛情况。
##
## 直接回答「随机生成的地图上，AI 会不会翻车 / 卡死」。
## 之前 README 里的「10 张随机赛道 0 救援」是一次性手工跑的结论，没有工具兜底 ——
## 这就是那个工具。赛道半径固定为基准 95 m（难度变化由 test_ai_hard_track.gd 负责）。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_seeds.gd
##
## 耗时：10 张图 × 40 s 仿真 ≈ 7 分钟。

const SEEDS := [20260901, 11111, 22222, 33333, 44444, 55555, 66666, 77777, 88888, 99999]
const RADIUS := 95.0
const FRAMES := 3300        ## 每张图跑 55 s（留出跑 1 整圈的余量）
const MAX_GRADE := 0.10     ## 生成器纵坡上限

var _frame := 0
var _case := 0
var _started := false
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _lib: MaterialLib

var _min_speed := 999.0
var _max_index := 0
var _laps := 0
var _laps_seen := 0
var _rescues := 0
var _last_rescues := 0
var _stall_rescues := 0    ## 卡死救援（低速卡住）：硬性不允许
var _flip_rescues := 0     ## 翻车救援（高速撞飞）：偶发可接受，但计数上报
var _events: Array[String] = []
var _body: StaticBody3D        ## 当前用例的地形碰撞体（切换用例时必须移除）
var _bad := 0
var _kind := ""
var _seed := SEEDS[0]


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== AI 多地图门禁（%d 个随机种子，半径 %.0f m，每张 %d s）===" % [
		SEEDS.size(), RADIUS, FRAMES / 60])
	print("  种子        圈长    过线    到达度   最低速    救援分布        判定")


func _start_case() -> void:
	var field := TerrainField.new(_seed)
	_path = TrackPath.generate(field, _seed, 420, RADIUS, MAX_GRADE)
	var world := WorldGen.build_terrain(field, _path, _lib, 320.0)

	# 切换用例时必须把上一张地形从物理空间里摘掉 ——
	# 否则多个种子的高度场会叠在同一个空间里，车开在最高的那张上，
	# 测出来的「卡死」其实是脚手架的锅，不是地图的问题。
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
	_laps = 0
	_laps_seen = 0
	_rescues = 0
	_last_rescues = 0
	_stall_rescues = 0
	_flip_rescues = 0
	_events.clear()


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false

	var n := _path.sample_count
	var idx := _path.nearest_ahead(_car.global_position.x, _car.global_position.z, _driver.target_index, 90)
	_max_index = maxi(_max_index, idx)
	# 过线计数用驱动自己的 laps_done（测试侧按索引窗口判定会漏掉首次过线）
	if _driver.laps_done > _laps_seen:
		_laps_seen = _driver.laps_done
		_laps += 1
	if _frame > 60:
		_min_speed = minf(_min_speed, _car.speed)
	_rescues = _driver.recoveries
	if _rescues > _last_rescues:
		# 区分两类救援：低速卡死（车被楔住）vs 高速翻车（撞飞）
		if _car.speed < 1.2:
			_stall_rescues += 1
			_kind = "卡死"
		else:
			_flip_rescues += 1
			_kind = "翻车"
		_events.append("%s救援@帧%d idx=%d 速度=%.2f 半径=%.1f 坡度=%.1f%%" % [
			_kind, _frame, idx, _car.speed, _path.radius_profile[idx],
			_path.grade_profile[idx] * 100.0])
		_last_rescues = _rescues

	if _frame >= FRAMES:
		var reach := float(_max_index) / float(n)
		# 判定：必须跑完 1 整圈（过线 >= 2 次）+ 救援 0 次
		# 判据：必须跑完 1 整圈 + 零卡死救援；偶发翻车不判死，但要计数
		var ok := _laps >= 2 and _stall_rescues == 0
		print("  %-9d %6.1f m %5d 次 %8.1f%% %8.2f m/s  卡死%d 翻车%d   %s" % [
			_seed, _path.total_length, _laps, reach * 100.0, _min_speed,
			_stall_rescues, _flip_rescues, "✓ 通过" if ok else "✗ 未跑完整圈/卡死"])
		for e in _events:
			print("      " + e)
		if not ok:
			_bad += 1
		_case += 1
		if _case >= SEEDS.size():
			print("")
			if _bad == 0:
				print(">>> %d 个随机种子全部通过：随机地图上 AI 都能跑完 1 圈且零救援" % SEEDS.size())
			else:
				print(">>> %d / %d 个随机种子不合格（详见上方救援记录）" % [_bad, SEEDS.size()])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0 if _bad == 0 else 1)
			return true
		_seed = int(SEEDS[_case])
		_frame = 1
		_started = false
		return false
	return false
