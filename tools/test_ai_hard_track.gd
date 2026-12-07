extends SceneTree
## AI 尺寸扫描门禁：盆地 × 长度 换着来，AI 还能不能跑完？
## 直接回答「以后加更多尺寸的地图能不能用」。
##
## 旧版扫的是「赛道半径 95 → 22 m」（半径越小弯越急）。新生成器的难度不靠半径，
## 而是靠盆地大小 + 长度：盆地越小腿越短、赛道越紧凑。
## 实测生成器的可行区间很窄 —— 盆地 < 150 m 时 60 次尝试全失败，永远退回「简单环形」兜底
## （那正是玩家嫌的圆赛道），所以扫描只取可行组合，并且**显式判「没有退回兜底」**。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_hard_track.gd

const Cases := preload("res://tools/gate_cases.gd")

## 盆地 × 长度 组合（都落在可行区间内；盆地 150~215 / 长度 600~2000）
const SWEEP := [
	{"basin": 215.0, "length": 1800.0},
	{"basin": 200.0, "length": 2000.0},
	{"basin": 175.0, "length": 1050.0},
	{"basin": 175.0, "length": 750.0},
	{"basin": 150.0, "length": 900.0},
	{"basin": 150.0, "length": 600.0},
]

var _frame := 0
var _budget := 0
var _case := 0
var _started := false
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _route: TrackRoute
var _lib: MaterialLib

var _body: StaticBody3D        ## 当前用例的地形碰撞体（切换用例时必须移除）
var _min_speed := 999.0
var _rescues := 0
var _last_rescues := 0
var _bad := 0              ## 不合格的组合数


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== AI 在不同尺寸赛道上的表现（%d 组盆地 × 长度）===" % SWEEP.size())
	print("  判据: 生成器没有退回「简单环形」兜底 + AI 跑完 1 整圈 + 零救援")


func _start_case() -> void:
	var s: Dictionary = SWEEP[_case]
	var spec := TrackPath.spec_of({"seed": 20260901, "layout": "loop",
		"basin": float(s["basin"]), "length": float(s["length"]), "jumps": 2, "forks": 2})
	var c := Cases.from_spec(spec, "盆地%.0f/长%.0f" % [float(s["basin"]), float(s["length"])])
	var built := Cases.build_world(c, _lib)
	_path = built["path"]
	var world: Dictionary = built["world"]

	# 切换用例时必须把上一张地形从物理空间里摘掉（见 test_ai_seeds.gd 的注释）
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
	var n_bodies := 0
	for node in root.get_children():
		if node is StaticBody3D:
			n_bodies += 1
	if n_bodies != 1:
		push_error("物理空间里有 %d 个地形体（应为 1）—— 测试结果不可信！" % n_bodies)

	# 走全部分叉：分叉是「更短但更急」的近道，是最容易出事的地方
	_route = _path.build_route(Cases.take_of({"take_all": true}, _path))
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


## 这张图要跑多少帧：按 AI 的速度剖面算跑完 1 圈的理论用时，留 35% 余量 + 5 s
func _budget_frames() -> int:
	var t := 0.0
	var ds := _route.spacing()
	for i in _route.sample_count:
		t += ds / maxf(_driver.target_speed_at(i), 1.0)
	return int((t * 1.35 + 5.0) * 60.0)


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false

	if _frame > 60:
		_min_speed = minf(_min_speed, _car.speed)
	_rescues = _driver.recoveries

	if _frame >= _budget:
		var s: Dictionary = SWEEP[_case]
		var fallback := _path.attempts >= TrackPath.MAX_ATTEMPTS
		var ok := not fallback and _driver.laps_done >= 2 and _rescues == 0
		print("  盆地 %3.0f m  长 %4.0f m  |  实际 %6.1f m  尝试 %2d%s  分叉 %d  过线 %d 次  最低速 %5.2f m/s  救援 %d 次  %s" % [
			float(s["basin"]), float(s["length"]), _path.total_length, _path.attempts,
			"（兜底！）" if fallback else "", _path.branches.size(), _driver.laps_done, _min_speed, _rescues,
			"✓ 通过" if ok else "✗ 兜底/跑不完/有救援"])
		if not ok:
			_bad += 1
		_case += 1
		if _case >= SWEEP.size():
			print("")
			if _bad == 0:
				print(">>> %d 组尺寸全部通过：生成器没退回兜底，AI 都能跑完 1 圈且零救援" % SWEEP.size())
			else:
				print(">>> %d / %d 组尺寸不合格" % [_bad, SWEEP.size()])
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
