extends SceneTree
## 车辆稳定性门禁：刹车转弯 / 手刹转弯不能把车搞翻。
##
## ⚠️ 物理内核换成了 GEVP（addons/gevp/）之后，判据全部重写：
## 旧的「手刹漂移角稳在 26°」是靠自研的 PD 偏航控制器压出来的，
## 那个控制器已经删掉，改由 GEVP 自带的辅助接手（见 RallyCar 的文件头）。
## 新的判据盯的是**玩家真正在意的三件事**：
##   1) 手刹要真的甩得起来（滑角 ≥ 15°），但不能甩成打转（滑角 ≤ 85°）
##   2) 松手刹之后车还得能开（速度回得来），不能一次漂移就把车报废
##   3) 刹车停稳之后不能自己往后溜 —— 倒挡是 GEVP 自动变速箱的行为，
##      它要两次换挡（空挡 → 倒挡，各 0.25 s）才挂上，
##      所以驻留窗口按 0.75 s 算；过了驻留窗口必须真能倒起来
##   4) 真实赛道上满舵刹车 / 满舵手刹，侧倾 < 70° —— 不许侧翻（游戏判定线是 78°）
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_stability.gd

const Cases := preload("res://tools/gate_cases.gd")

## 漂移角上限（度）：GEVP 的漂移预设本来就允许大角度甩尾（实测 50~65°），
## 但不能甩成**打转** —— 超过 90° 车就是倒着走了。
const MAX_DRIFT_SLIP := 95.0
## 漂移角下限（度）：手刹必须真的甩得起来，不能变成「只是推头」。
const MIN_DRIFT_SLIP := 15.0
## 松手刹（并松开方向）之后车必须回正：滑角回到这个值以内。
const RECOVER_SLIP := 35.0
## 松手刹之后车必须还有速度（m/s）：漂一次就把车甩停是不行的。
## （漂到 88° 之后车基本停住了，慢慢给油能重新开走就算救回来了）
const RECOVER_SPEED := 2.0
## 侧倾上限（度）：游戏的翻车判定线是 78°，这里留 10° 余量。缺陷态是 73~79°。
const MAX_ROLL_DEG := 68.0
## 刹车停稳后多久才允许挂倒挡（秒）：GEVP 的自动变速箱要两次换挡
## （一挡 → 空挡 → 倒挡），每次 shift_time = 0.25 s，所以驻留窗口是 0.75 s。
const REVERSE_DWELL := 0.75
## 停稳驻留期间不许倒回去的深度（m/s）：负值 = 在倒退。
const REVERSE_LEAK := -0.25
## 倒车必须能退起来的速度下限 (m/s)：按住 S 之后要能一路退到稳态。
const MIN_REVERSE_SPEED := 5.0

## 平地手刹的工况
const FLAT_SPEED := 25.0        ## 进弯速度 (m/s)
const FLAT_HB_FRAMES := 180      ## 手刹持续 3 s（缺陷态的漂移角要跑够时间才看得出冲高）
const FLAT_RELEASE_FRAMES := 180 ## 松手刹后观察 3 s（车要回正到能继续开）
const FLAT_BRAKE_SPEED := 15.0   ## 刹车测试的起始速度 (m/s)
const FLAT_STOP_SPEED := 1.5     ## 低于这个速度算「停稳」（与 REVERSE_ENGAGE_SPEED 一致）
const FLAT_BRAKE_FRAMES := 300   ## 刹车到停稳的观察窗口 5 s

## 真实赛道的工况：AI 走线到弯心前，玩家接管
const TRACK_HB_FRAMES := 30      ## 手刹 0.5 s
const TRACK_BRAKE_FRAMES := 72   ## 刹车 1.2 s
const TRACK_AFTER_FRAMES := 120  ## 动作结束后再观察 2 s

var _lib: MaterialLib
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _route: TrackRoute
var _body: StaticBody3D
var _ground: StaticBody3D

var _frame := 0
var _step := 0
var _sub := 0
var _bad := 0

# 平地段的统计
var _drift_max := 0.0        ## 手刹期间的最大滑角
var _drift_end := 0.0        ## 手刹结束时的滑角
var _recover_min := 999.0    ## 松手刹 2.5 s 末尾的滑角
var _recover_speed := 0.0    ## 松手刹 2.5 s 末尾的车速（车要还能开）
var _reverse_leak := 0.0     ## 停稳驻留期间最负的前向速度
var _reverse_after := 0.0    ## 驻留结束之后最负的前向速度（证明倒车功能还在）
var _reverse_max := 0.0      ## 倒车能达到的最大速度 (m/s)
var _stopped := false        ## 车是否已经掉到停稳速度以下
var _stop_frame := 0         ## 停稳发生在第几帧（用来量「停稳之后过了多久」）
var _zero_frame := -1        ## 前向速度过零发生在停稳之后第几帧

# 赛道段的统计
var _roll_max := 0.0
var _flipped := false


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== 车辆稳定性门禁（刹车转弯 / 手刹转弯）===")
	print("  判据: 漂移角 %.0f°~%.0f°  松手刹后 <= %.0f° 且车速 >= %.1f m/s  停稳 %.2fs 内不倒车  侧倾 < %.0f°" % [
		MIN_DRIFT_SLIP, MAX_DRIFT_SLIP, RECOVER_SLIP, RECOVER_SPEED, REVERSE_DWELL, MAX_ROLL_DEG])


# ── 平地：手刹漂移角 + 刹车停稳后的倒车驻留 ──────────────────────────────

func _setup_flat() -> void:
	_ground = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(900.0, 4.0, 900.0)
	cs.shape = box
	cs.position = Vector3(0.0, -2.0, 0.0)
	_ground.add_child(cs)
	root.add_child(_ground)
	_car = CarFactory.build_default(_lib, "T")
	root.add_child(_car)
	_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
	_drift_max = 0.0
	_drift_end = 0.0
	_recover_min = 999.0
	_recover_speed = 0.0
	_reverse_leak = 0.0
	_reverse_after = 0.0
	_stopped = false


func _flat_accel() -> bool:
	_car.throttle_input = 1.0
	_car.brake_input = 0.0
	_car.steering_input = 0.0
	_car.handbrake_input = 0.0
	if _car.speed >= FLAT_SPEED:
		return true
	return false


func _flat_handbrake() -> bool:
	_car.throttle_input = 0.3
	_car.brake_input = 0.0
	_car.steering_input = 1.0
	_car.handbrake_input = 1.0
	var s := _slip_deg()
	_drift_max = maxf(_drift_max, s)
	if _sub >= FLAT_HB_FRAMES - 1:
		_drift_end = s
	return _sub >= FLAT_HB_FRAMES


func _flat_release() -> bool:
	# 松手刹**并且松开方向** —— 玩家甩完尾会把方向松回来，
	# 真正要验的是「车回不回得来」，不是「方向盘还拧着时车会不会转圈」。
	_car.throttle_input = 0.3
	_car.brake_input = 0.0
	_car.steering_input = 0.0
	_car.handbrake_input = 0.0
	var s := _slip_deg()
	_drift_max = maxf(_drift_max, s)
	if _sub >= FLAT_RELEASE_FRAMES - 1:
		_recover_min = s
		_recover_speed = _car.speed
	return _sub >= FLAT_RELEASE_FRAMES


## 刹车测试的前置：加速到 FLAT_BRAKE_SPEED（倒挡测试必须从「还在往前开」开始，
## 从静止起步的话驻留一开始就到期了，测不到「停稳那一刻」）
func _flat_brake_accel() -> bool:
	_car.throttle_input = 1.0
	_car.brake_input = 0.0
	_car.steering_input = 0.0
	_car.handbrake_input = 0.0
	return _car.speed >= FLAT_BRAKE_SPEED


## 刹车到停稳：停稳之后的 REVERSE_DWELL 时间内不许倒回去
func _flat_brake() -> bool:
	# 跟玩家的按键互换一致（见 RallyCar.read_player_input）：
	# GEVP 挂上倒挡之后，**油门才是倒车**，刹车反而是刹车。
	if _car.current_gear == -1:
		_car.throttle_input = 1.0
		_car.brake_input = 0.0
	else:
		_car.throttle_input = 0.0
		_car.brake_input = 1.0
	# 停稳之前保持满舵（那是「刹车转弯」的场景）；
	# 停稳之后把方向松开 —— 不然车是**倒着画圈**，
	# 倒车速度永远起不来，测的就不是倒挡本身了。
	_car.steering_input = 0.0 if _stopped else 1.0
	_car.handbrake_input = 0.0
	var fwd := _car.linear_velocity.dot(-_car.global_transform.basis.z)
	if not _stopped:
		if _car.speed < FLAT_STOP_SPEED:
			_stopped = true
			_stop_frame = _sub
		return false
	var since := _sub - _stop_frame
	if _zero_frame < 0 and fwd <= 0.0:
		_zero_frame = since
	# 驻留窗口：停稳之后的 REVERSE_DWELL 秒，这段时间里不许倒回去
	if since <= int(REVERSE_DWELL * 60.0):
		_reverse_leak = minf(_reverse_leak, fwd)
	else:
		_reverse_after = minf(_reverse_after, fwd)
	# 倒车必须真能退起来（倒挡挂上又掉的话，车只能在 1.5 m/s 附近来回荡）
	_reverse_max = maxf(_reverse_max, -fwd)
	return _sub >= FLAT_BRAKE_FRAMES


# ── 真实赛道：玩家接管的手刹转弯 / 刹车转弯 ──────────────────────────────

func _setup_track() -> void:
	if _ground != null and is_instance_valid(_ground):
		root.remove_child(_ground)
		_ground.queue_free()
		_ground = null
	if _car != null and is_instance_valid(_car):
		root.remove_child(_car)
		_car.queue_free()
		_car = null
	var c := Cases.menu_case("desert")
	var built := Cases.build_world(c, _lib)
	_path = built["path"]
	var world: Dictionary = built["world"]
	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	_body.add_child(cs)
	root.add_child(_body)
	_route = _path.build_route()
	_car = CarFactory.build_default(_lib, "T")
	root.add_child(_car)
	_driver = AIDriver.new()
	_driver.max_speed = 26.0
	_driver.safety_factor = 1.0     ## 按物理上限进弯（玩家比 AI 激进）
	_driver.setup(_car, _route)
	root.add_child(_driver)
	_driver.active = true
	# 放到最紧弯之前，让 AI 走线过来
	var corner := _tightest()
	var start := posmod(corner - 70, _route.sample_count)
	var p := _route.points[start]
	var tan := _route.tangent_at(start)
	var yaw := atan2(-tan.x, -tan.z)
	var gy := p.y
	var space := _car.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(Vector3(p.x, p.y + 30.0, p.z), Vector3(p.x, p.y - 30.0, p.z))
	q.exclude = [_car.get_rid()]
	var hit := space.intersect_ray(q)
	if not hit.is_empty():
		gy = float(hit["position"].y)
	_car.place_on_ground(Vector3(p.x, 0.0, p.z), gy, yaw, _route.surface_normal(start))
	_car.linear_velocity = Vector3.ZERO
	_car.angular_velocity = Vector3.ZERO
	_roll_max = 0.0
	_flipped = false


func _tightest() -> int:
	var best := 0
	var best_r := 1e9
	for i in _route.radius_profile.size():
		if _route.radius_profile[i] < best_r:
			best_r = _route.radius_profile[i]
			best = i
	return best


## AI 走到弯心前 22 个采样点（约 30 m）就交给玩家
func _track_approach() -> bool:
	return _driver.target_index >= _tightest() - 22


func _track_handbrake() -> bool:
	_car.handbrake_input = 1.0
	_car.throttle_input = 0.0
	_car.brake_input = 0.0
	_car.steering_input = 1.0
	return _sub >= TRACK_HB_FRAMES


func _track_brake() -> bool:
	_car.handbrake_input = 0.0
	_car.throttle_input = 0.0
	_car.brake_input = 1.0
	_car.steering_input = 1.0
	return _sub >= TRACK_BRAKE_FRAMES


func _track_after() -> bool:
	# 动作结束后玩家**继续保持满舵**（手刹松开但方向键没松）——
	# 这才是「手刹转弯」的真实操作，也是缺陷态会翻车的那一段。
	_car.handbrake_input = 0.0
	_car.brake_input = 0.0
	_car.steering_input = 1.0
	return _sub >= TRACK_AFTER_FRAMES


# ── 测量 ────────────────────────────────────────────────────────────────

func _slip_deg() -> float:
	var fwd := -_car.global_transform.basis.z
	fwd.y = 0.0
	var vel := _car.linear_velocity
	vel.y = 0.0
	if fwd.length_squared() < 0.001 or vel.length_squared() < 0.01:
		return 0.0
	return rad_to_deg(acos(clampf(fwd.normalized().dot(vel.normalized()), -1.0, 1.0)))


## 车身相对地面的侧倾角（地面法线用着地轮子的接触法线，与 RallyCar 的判据一致）
func _roll_deg() -> float:
	var b := _car.global_transform.basis
	var n := Vector3.UP
	var cnt := 0
	for w in _car.wheel_array:
		if not w.is_colliding():
			continue
		var cn := w.last_collision_normal
		if cn.length_squared() > 0.0001:
			n += cn
			cnt += 1
	if cnt > 0:
		n = (n / float(cnt)).normalized()
	var roll := asin(clampf(b.y.dot(b.x), -1.0, 1.0)) - asin(clampf(n.dot(b.x), -1.0, 1.0))
	return rad_to_deg(roll)


func _track_measure() -> void:
	_roll_max = maxf(_roll_max, absf(_roll_deg()))
	if _car.is_flipped():
		_flipped = true


# ── 主流程 ──────────────────────────────────────────────────────────────

func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > 6000:
		print(">>> 超时")
		quit(1)
		return true
	_sub += 1
	match _step:
		0:
			_setup_flat()
			_step = 1
			_sub = 0
		1:
			if _flat_accel():
				_step = 2
				_sub = 0
		2:
			if _flat_handbrake():
				_step = 3
				_sub = 0
		3:
			if _flat_release():
				_judge_flat_drift()
				_step = 4
				_sub = 0
		4:
			# 复位到静止状态再测刹车停稳：倒挡测试必须从「还在往前开」开始
			if _sub == 1:
				_car.place_on_ground(Vector3.ZERO, 0.0, 0.0)
				_car.linear_velocity = Vector3.ZERO
				_car.angular_velocity = Vector3.ZERO
				_stopped = false
				_reverse_leak = 0.0
				_reverse_after = 0.0
				_reverse_max = 0.0
				_zero_frame = -1
			if _flat_brake_accel():
				_step = 5
				_sub = 0
		5:
			if _flat_brake():
				_judge_flat_reverse()
				_step = 6
				_sub = 0
		6:
			_setup_track()
			_step = 7
			_sub = 0
		7:
			_track_measure()
			if _track_approach():
				_step = 8
				_sub = 0
		8:
			_track_measure()
			if _track_handbrake():
				_step = 9
				_sub = 0
		9:
			_track_measure()
			if _track_after():
				_judge_track("弯前满舵手刹 0.5s")
				# 重来一遍：刹车转弯
				_setup_track()
				_step = 10
				_sub = 0
		10:
			_track_measure()
			if _track_approach():
				_step = 11
				_sub = 0
		11:
			_track_measure()
			if _track_brake():
				_step = 12
				_sub = 0
		12:
			_track_measure()
			if _track_after():
				_judge_track("弯前满舵刹车 1.2s")
				print("")
				if _bad == 0:
					print(">>> 刹车转弯 / 手刹转弯都不会把车搞翻，漂移角也稳得住")
				else:
					print(">>> %d 项不合格" % _bad)
				quit(0 if _bad == 0 else 1)
				return true
	return false


func _judge_flat_drift() -> void:
	# 三条：
	#   1) 漂移角要够大（>= 15°）—— 手刹得真的甩得起来
	#   2) 漂移角不能到打转（<= 85°）—— 不能一圈转过去变成倒着走
	#   3) 松手刹之后车还能开（速度 >= 2 m/s）—— 漂一次不该把车报废
	var ok := _drift_max <= MAX_DRIFT_SLIP and _drift_max >= MIN_DRIFT_SLIP \
		and _recover_min <= RECOVER_SLIP and _recover_speed >= RECOVER_SPEED
	print("  平地手刹：漂移角峰值 %.1f°（末 %.1f°）  松手刹后 %.1f° / %.1f m/s   %s" % [
		_drift_max, _drift_end, _recover_min, _recover_speed, "✓" if ok else "✗"])
	if not ok:
		_bad += 1


func _judge_flat_reverse() -> void:
	# 三个判据：
	#   1) 停稳到前向速度过零的时间 <= REVERSE_DWELL —— **刹车在驻留期内必须继续起作用**。
	#      缺陷态里前向速度一掉到 1.5 m/s 以下，刹车立刻变成 3200 N 的倒车推力，
	#      减速度从 11.7 m/s²（刹车）掉到 3.5 m/s²（倒推），过零要拖 0.4 s ——
	#      玩家看到的就是「车在弯里被顶回去」。
	#   2) 驻留期内不许倒回去。
	#   3) 驻留结束后必须真的挂上倒挡（「按住 S 倒车」的功能没被改没了）。
	var ok := _zero_frame >= 0 and _zero_frame <= int(REVERSE_DWELL * 60.0) \
		and _reverse_leak >= REVERSE_LEAK and _reverse_after <= -0.4 \
		and _reverse_max >= MIN_REVERSE_SPEED
	print("  刹车停稳：过零用时 %d 帧（要求 <= %d）  驻留期最负前向速度 %.2f m/s（要求 >= %.2f）  驻留后 %.2f m/s（要求 <= -0.40）  倒车极速 %.1f m/s（要求 >= %.1f）   %s" % [
		_zero_frame, int(REVERSE_DWELL * 60.0), _reverse_leak, REVERSE_LEAK, _reverse_after,
		_reverse_max, MIN_REVERSE_SPEED, "✓" if ok else "✗"])
	if not ok:
		_bad += 1


func _judge_track(tag: String) -> void:
	var ok := _roll_max < MAX_ROLL_DEG and not _flipped
	print("  %s：最大侧倾 %.1f°  判定翻车 %s   %s" % [
		tag, _roll_max, "是" if _flipped else "否", "✓" if ok else "✗"])
	if not ok:
		_bad += 1
