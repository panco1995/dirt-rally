extends SceneTree
## 门禁：时间赛模式。
##
## 判据（时间赛的三条核心承诺，缺一条都算坏）：
##   1) 场上只有玩家一辆车（参赛名单里没有 AI）
##   2) 不排名次（player_rank 恒为 1，racer_total 恒为 1）
##   3) 计时正常：过完最后一个检查点能完赛，总用时 > 0，最快圈有值
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_time_trial.gd

const Cases := preload("res://tools/gate_cases.gd")

var _lib: MaterialLib
var _cases: Array = []
var _case_index := 0
var _failures: Array[String] = []
var _checks := 0

var _world: Dictionary = {}
var _body: StaticBody3D
var _path: TrackPath
var _car: RallyCar
var _race: RaceManager
var _frames := 0


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	# 菜单里的三张图都要能跑时间赛（环形跑多圈、点到点跑单圈）
	_cases = Cases.menu_cases()


func _check(ok: bool, msg: String) -> void:
	_checks += 1
	if not ok:
		_failures.append(msg)
		print("  ✗ %s" % msg)


func _process(_delta: float) -> bool:
	if _case_index >= _cases.size():
		_report()
		return true
	var c: Dictionary = _cases[_case_index]
	if _race == null:
		_begin_case(c)
		return false
	_frames += 1
	_drive_along(_race, _car, _path)
	# 检查点直接调 notify_gate —— 场景里没有 Area3D 门（建门是 main.gd 的活，
	# 这里只验时间赛的计时流程，跟 test_race.gd 一个路子）。
	# 每 20 帧过一个门，跟真实车速下的节奏差不多。
	if _frames % 20 == 0:
		_race.notify_gate(_race.next_gate, _car)
	if _race.state == RaceManager.State.FINISHED:
		_finish_case()
		return false
	if _frames > 60 * 400:   # 最多模拟 400 秒
		_check(false, "%s：时间赛跑 %d 帧还没完赛（检查点 %d / %d）" % [
			str(c["tag"]), _frames, _race.checkpoints_hit, _race.gate_count])
		_finish_case()
	return false


func _begin_case(c: Dictionary) -> void:
	var tag := str(c["tag"])
	print("=== 时间赛：%s ===" % tag)

	var built := Cases.build_world(c, _lib)
	_path = built["path"]
	_world = built["world"]
	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = _world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	# --- 建一台玩家车（时间赛只有这一台）---
	_car = CarFactory.build_default(_lib, "P") as RallyCar
	_car.grip = RallyCar.DEFAULT_GRIP
	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state,
		_world["heights"], _world["res"], _world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z),
		_path.surface_normal(idx))
	root.add_child(_car)

	# --- RaceManager 配成时间赛 ---
	_race = RaceManager.new()
	_race.total_laps = int(c["laps"])
	_race.gate_count = 10
	_race.sprint = not _path.closed
	_race.time_trial = true
	_race.player = _car
	_race.racers.append({"node": _car, "progress": 0.0})
	root.add_child(_race)

	# 判据 1：场上只有玩家一辆车 —— 参赛名单里只有玩家，没有 AI
	_check(_race.racers.size() == 1,
		"%s：时间赛的参赛名单应该只有玩家一辆，实际 %d 辆" % [tag, _race.racers.size()])

	# 判据 2：不排名次
	_race.update_rankings()
	_check(_race.player_rank == 1 and _race.racer_total == 1,
		"%s：时间赛不应该排名次，实际 P%d / %d" % [tag, _race.player_rank, _race.racer_total])

	# 跳过倒计时，直接进 RACING 开始跑
	_race.state = RaceManager.State.RACING
	_car.park()
	_car.unpark()
	_car.throttle_input = 1.0
	_frames = 0


## 简易寻线：朝下一个检查点方向打方向，让车能自己跑完赛道。
## 真实玩家会自己开车，这里只要能让车过完一圈验证计时流程。
func _drive_along(race: RaceManager, car: RallyCar, path: TrackPath) -> void:
	car.throttle_input = 1.0
	car.brake_input = 0.0
	car.handbrake_input = 0.0
	var nxt := race.next_gate
	var target := path.points[mini(nxt * path.sample_count / maxi(race.gate_count, 1), path.sample_count - 1)]
	var to := target - car.global_position
	to.y = 0.0
	if to.length_squared() < 1.0:
		return
	to = to.normalized()
	var fwd := -car.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.001:
		return
	fwd = fwd.normalized()
	var ang := atan2(fwd.cross(to).y, fwd.dot(to))
	car.steering_input = clampf(-ang * 2.0, -1.0, 1.0)


func _finish_case() -> void:
	var c: Dictionary = _cases[_case_index]
	var tag := str(c["tag"])
	if _race.state == RaceManager.State.FINISHED:
		_check(_race.race_time > 0.0, "%s：总用时应该是正的，实际 %.2f" % [tag, _race.race_time])
		_check(_race.completed_laps >= 1, "%s：完成圈数应该 >= 1，实际 %d" % [tag, _race.completed_laps])
		if not _race.sprint:
			_check(_race.best_lap > 0.0, "%s：最快圈应该是正的，实际 %.2f" % [tag, _race.best_lap])
		print("  ✓ %s：%d 帧完赛，总用时 %.2f s，完成 %d 圈，最快圈 %.2f s" % [
			tag, _frames, _race.race_time, _race.completed_laps, _race.best_lap])
	# 清理
	_race.queue_free()
	_race = null
	_car.queue_free()
	_car = null
	root.remove_child(_body)
	_body.queue_free()
	_body = null
	_world = {}
	_case_index += 1


func _report() -> void:
	print("")
	if _failures.is_empty():
		print("✓ 时间赛门禁通过（%d 项检查）" % _checks)
		quit(0)
	else:
		print("✗ 时间赛门禁失败：%d / %d 项不通过" % [_failures.size(), _checks])
		for f in _failures:
			print("  - %s" % f)
		quit(1)
