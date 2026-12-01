extends SceneTree
## 倒计时驻车门禁：比赛开始前的倒计时期间，车必须原地不动。
##
## 缺陷现象：倒计时期间车会往后面溜。
##   起点在 9.9% 的上坡上，倒计时期间不踩刹车 → 沿坡自由下滑。
##   实测（--fixed-fps 60，起跑点放车、倒计时 4 s）：
##     玩家车（倒计时时刹车被清零）  沿赛道后退 7.500 m
##     AI 车（倒计时时刹车=1.0）      沿赛道后退 5.661 m
##       —— AI 反而好一些？不对：刹车=1 在低速会触发 car.gd 的「倒车」分支
##          （engine_force=+700 N/轮），本身就在往后推
##     只靠刹车（45~1600 N/轮）      仍后退 0.084~0.139 m
##       —— Godot 的刹车在低速下会抖（轮子 rpm ±3 交替），净效果是 3.4 cm/s 匀速后溜
##     驻车物理锁死（RallyCar.park）   沿赛道位移 0.000 m
##
## 判据：
##   驻车期间沿赛道位移 <= 2 cm     —— 车必须原地不动
##   解除驻车后 3 s 内最高速 >= 8 m/s —— 证明驻车没有把车焊死（GO! 能开走）
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_countdown_hold.gd

const SEEDS := [20260901, 11111, 22222, 33333, 44444, 55555, 66666, 77777, 88888, 99999]
const RADIUS := 95.0
const MAX_GRADE := 0.10
const HOLD_FRAMES := 240      ## 驻车 4 s（比赛倒计时就是 4 s）
const DRIVE_FRAMES := 180     ## 解除驻车后再跑 3 s
const END_FRAMES := 1500      ## 比赛结束后再跑 25 s（要够车自然减速停稳）

const MAX_SLIDE := 0.02       ## 驻车期间沿赛道位移上限 2 cm
const MIN_SPEED := 8.0        ## 解除驻车后必须能达到的速度


var _frame := 0
var _case := 0
var _started := false
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _lib: MaterialLib
var _body: StaticBody3D
var _start := Vector3.ZERO
var _tan := Vector3.ZERO

var _slide := 0.0            ## 驻车期间沿赛道的最大位移（绝对值）
var _max_speed := 0.0
var _end_start := Vector3.ZERO  ## 阶段 C 基准点（车被锁住那一刻）
var _end_slide := 0.0        ## 阶段 C（车停下之后）的沿赛道最大位移
var _end_locked := false     ## 车是否已被自动锁住
var _bad := 0


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== 倒计时驻车门禁（%d 个随机种子）===" % SEEDS.size())
	print("  判据: 驻车位移 <= %.0f mm   解除驻车后最高速 >= %.0f m/s   停稳后位移 <= %.0f mm" % [
		MAX_SLIDE * 1000.0, MIN_SPEED, MAX_SLIDE * 1000.0])
	print("  种子        起点坡度   驻车位移   解除后最高速   停稳后位移   判定")


func _start_case() -> void:
	# 切换用例时必须把上一张地形从物理空间里摘掉，
	# 否则多个种子的高度场会叠在一起，车开在最高的那张上（这个坑踩过一次）。
	if _body != null and is_instance_valid(_body):
		root.remove_child(_body)
		_body.queue_free()

	var seed := int(SEEDS[_case])
	var field := TerrainField.new(seed)
	_path = TrackPath.generate(field, seed, 420, RADIUS, MAX_GRADE)
	var world := WorldGen.build_terrain(field, _path, _lib, 320.0)

	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	# 自检：物理空间里必须只有当前这一张地形
	var n_bodies := 0
	for c in root.get_children():
		if c is StaticBody3D:
			n_bodies += 1
	if n_bodies != 1:
		push_error("物理空间里有 %d 个地形体（应为 1）—— 测试结果不可信！" % n_bodies)

	# 与 main.gd 完全一致的出生点与放置方式
	_car = CarFactory.build_car(_lib, Color(0.9, 0.22, 0.10), "T")
	_car.grip = 1.0
	var idx := _path.sample_count - 8
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	_tan = Vector3(tan.x, 0.0, tan.z).normalized()
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state,
		world["heights"], world["res"], world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)
	_start = _car.global_position

	# AI 驱动：active=false 相当于「倒计时中」，它会自己调 car.park()
	_driver = AIDriver.new()
	_driver.setup(_car, _path)
	_driver.active = false
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	root.add_child(_driver)

	_slide = 0.0
	_max_speed = 0.0
	_end_start = Vector3.ZERO
	_end_slide = 0.0
	_end_locked = false


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false

	# 阶段 A：驻车（倒计时中）
	if _frame <= HOLD_FRAMES:
		var d := _car.global_position - _start
		_slide = maxf(_slide, absf(d.x * _tan.x + d.z * _tan.z))
	# 阶段 B：GO! —— 解除驻车，AI 接管
	elif _frame <= HOLD_FRAMES + DRIVE_FRAMES:
		_driver.active = true
		_max_speed = maxf(_max_speed, _car.speed)
	# 阶段 C：车停下之后 —— 不能再往坡下滑
	else:
		if _frame == HOLD_FRAMES + DRIVE_FRAMES + 1:
			# 复刻 main.gd 的比赛结束处理：车停稳后由 auto_park 锁住位姿。
			# 驱动要移除，否则 AI 会继续给油，车根本停不下来。
			if _driver != null:
				_driver.queue_free()
				_driver = null
			_car.unpark()
			_car.linear_velocity = Vector3.ZERO   # 模拟「车已停稳」
			_car.angular_velocity = Vector3.ZERO
			_car.auto_park = true
		# 基准点取「车被锁住的那一刻」：停稳前那一帧物理步还会把车推出去一点，
		# 从更早的时点算起会把这次位移误算成「停下后还在滑」。
		if not _end_locked and _car._lock_pose:
			_end_locked = true
			_end_start = _car.global_position
		elif _end_locked:
			# 用「当前位置的赛道切线」投影位移：车在阶段 B 已经跑了几十米、
			# 赛道在弯，用起点切线投影会把正常的位置变化算成后退。
			_path.nearest(_car.global_position.x, _car.global_position.z)
			var tn := _path.tangent_at(_path.last_index)
			var fwd := Vector3(tn.x, 0.0, tn.z).normalized()
			var d := _car.global_position - _end_start
			_end_slide = maxf(_end_slide, absf(d.x * fwd.x + d.z * fwd.z))

	if _frame >= HOLD_FRAMES + DRIVE_FRAMES + END_FRAMES:
		var ok := _slide <= MAX_SLIDE and _max_speed >= MIN_SPEED \
			and _end_locked and _end_slide <= MAX_SLIDE
		print("  %-9d %8.1f%% %8.1f mm %10.1f m/s %8.1f mm   %s" % [
			int(SEEDS[_case]), _path.grade_profile[_path.sample_count - 8] * 100.0,
			_slide * 1000.0, _max_speed, _end_slide * 1000.0,
			"✓ 通过" if ok else "✗ 不合格"])
		if not ok:
			_bad += 1
		_case += 1
		if _case >= SEEDS.size():
			print("")
			if _bad == 0:
				print(">>> %d 个随机种子：倒计时期间车都原地不动，GO! 后能正常开走" % SEEDS.size())
			else:
				print(">>> %d / %d 个随机种子不合格" % [_bad, SEEDS.size()])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0 if _bad == 0 else 1)
			return true
		_frame = 1
		_started = false
		_car.queue_free()
		_car = null
		if _driver != null:
			_driver.queue_free()
			_driver = null
		return false
	return false
