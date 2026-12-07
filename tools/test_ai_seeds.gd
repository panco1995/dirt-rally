extends SceneTree
## AI 多地图门禁：在多张图上跑真实 AI，统计救援次数与完赛情况。
##
## 直接回答「生成的地图上，AI 会不会翻车 / 卡死」。
## 用例来自 gate_cases.gd 的 ai_cases()：每种几何各 2 张（菜单图 + 换种子），共 6 张，
## 一半走主线、一半走全部分叉 —— 两条路都要有车跑过。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_seeds.gd

const Cases := preload("res://tools/gate_cases.gd")

var _frame := 0
var _budget := 0           ## 这张图要跑多少帧（按 AI 的速度剖面算，见 _budget_frames）
var _case := 0
var _cases: Array[Dictionary] = []
var _started := false
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _route: TrackRoute
var _lib: MaterialLib

var _min_speed := 999.0
var _rescues := 0
var _last_rescues := 0
var _stall_rescues := 0    ## 卡死救援（低速卡住）：硬性不允许
var _flip_rescues := 0     ## 翻车救援（高速撞飞）：偶发可接受，但计数上报
var _events: Array[String] = []
var _body: StaticBody3D        ## 当前用例的地形碰撞体（切换用例时必须移除）
var _bad := 0
var _kind := ""


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	_cases = Cases.ai_cases()
	print("=== AI 多地图门禁（%d 张图）===" % _cases.size())
	print("  判据: 跑完 1 整圈（闭合环过线 2 次 / 单圈开到终点）且零卡死救援；翻车救援只计数")
	print("  用例            路线长    过线    进度    最低速    救援分布        判定")


func _start_case() -> void:
	var c: Dictionary = _cases[_case]
	var built := Cases.build_world(c, _lib)
	_path = built["path"]
	var world: Dictionary = built["world"]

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

	_car = CarFactory.build_default(_lib, "T")
	_car.grip = RallyCar.DEFAULT_GRIP
	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, world["heights"], world["res"], world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)

	# 自检：物理空间里必须只有当前这一张地形。
	# 历史遗留的坑：切换用例时忘记移除上一张地形，多个种子的高度场会叠在同一个
	# 空间里，车实际开在最高的那张上 —— 测出来的「卡死」全是假的。
	var n_bodies := 0
	for node in root.get_children():
		if node is StaticBody3D:
			n_bodies += 1
	if n_bodies != 1:
		push_error("物理空间里有 %d 个地形体（应为 1）—— 测试结果不可信！" % n_bodies)

	# 这台 AI 走哪些分叉：take_all 的用例全走，否则全走主线
	_route = _path.build_route(Cases.take_of(c, _path))
	_driver = AIDriver.new()
	_driver.setup(_car, _route)
	_driver.active = true
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	root.add_child(_driver)
	_budget = _budget_frames()

	_min_speed = 999.0
	_rescues = 0
	_last_rescues = 0
	_stall_rescues = 0
	_flip_rescues = 0
	_events.clear()


## 这张图要跑多少帧：按 AI 的速度剖面累加「每段距离 / 目标速度」得到跑完 1 圈的理论用时，
## 再留 35% 余量 + 5 s。写死帧数的话，长赛道（2000 m 要 80 s）跑不完、短赛道白等。
func _budget_frames() -> int:
	var t := 0.0
	var ds := _route.spacing()
	for i in _route.sample_count:
		t += ds / maxf(_driver.target_speed_at(i), 1.0)
	return int((t * 1.35 + 5.0) * 60.0)


## 跑完 1 整圈了吗：闭合环从发车格起跑，过线 2 次 = 1 整圈；单圈赛道要开到终点
func _finished() -> bool:
	if _route.closed:
		return _driver.laps_done >= 2
	return _driver.target_index >= _route.sample_count - 4


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false

	if _frame > 60:
		_min_speed = minf(_min_speed, _car.speed)
	_rescues = _driver.recoveries
	if _rescues > _last_rescues:
		# 区分两类救援：低速卡死（车被楔住）vs 高速翻车（撞飞）
		var idx := _driver.target_index
		if _car.speed < 1.2:
			_stall_rescues += 1
			_kind = "卡死"
		else:
			_flip_rescues += 1
			_kind = "翻车"
		_events.append("%s救援@帧%d idx=%d 速度=%.2f 半径=%.1f 坡度=%.1f%%" % [
			_kind, _frame, idx, _car.speed, _route.radius_profile[idx],
			_route.grade_profile[idx] * 100.0])
		_last_rescues = _rescues

	if _frame >= _budget:
		# 判据：必须跑完 1 整圈 + 零卡死救援；偶发翻车不判死，但要计数
		var ok := _finished() and _stall_rescues == 0
		print("  %-14s %7.1f m %5d 次 %7.2f %8.2f m/s  卡死%d 翻车%d   %s" % [
			str(_cases[_case]["tag"]), _route.total_length, _driver.laps_done, _driver.progress(),
			_min_speed, _stall_rescues, _flip_rescues, "✓ 通过" if ok else "✗ 没跑完/卡死"])
		for e in _events:
			print("      " + e)
		if not ok:
			_bad += 1
		_case += 1
		if _case >= _cases.size():
			print("")
			if _bad == 0:
				print(">>> %d 张图全部通过：AI 都能跑完 1 圈且零卡死救援" % _cases.size())
			else:
				print(">>> %d / %d 张图不合格（详见上方救援记录）" % [_bad, _cases.size()])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0 if _bad == 0 else 1)
			return true
		_frame = 1
		_started = false
		# 驱动要先摘：车被 free 掉之后驱动再去读 car.global_position 就是访问已释放对象
		_driver.queue_free()
		_driver = null
		_car.queue_free()
		_car = null
		return false
	return false
