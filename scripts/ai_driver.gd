extends Node
class_name AIDriver
## 沿赛道路径点行驶的对手车：前视点寻线 + 按曲率限速。

var car: RallyCar
var path: TrackPath
var target_index := 0
var look_ahead := 15
var max_speed := 27.0
var min_speed := 11.0

var _timer := 0.0
var _curvature := 0.0
var laps_done := 0
var active := false        ## 倒计时结束后才允许起步
var _stuck_timer := 0.0    ## 低速持续时间，用于触发自动救援
var recoveries := 0        ## 自动救援次数（诊断用）


func setup(p_car: RallyCar, p_path: TrackPath) -> void:
	car = p_car
	path = p_path
	target_index = 0


func _physics_process(delta: float) -> void:
	if car == null or path == null:
		return
	if not active:
		car.throttle = 0.0
		car.brake_input = 1.0
		car.steer = 0.0
		return

	_timer -= delta
	if _timer <= 0.0:
		_timer = 0.2
		var n := path.sample_count
		var idx := path.nearest_ahead(car.global_position.x, car.global_position.z, target_index, 90)
		# 只接受前进方向附近的更新，避免瞬移回退
		var delta_idx := (idx - target_index + n) % n
		if delta_idx < 45 or delta_idx > n - 45:
			# 索引从高位回绕到低位 = 跑完一圈
			if idx < target_index and (target_index - idx) > n / 2:
				laps_done += 1
			target_index = idx
		var t1 := path.tangent_at(target_index)
		var t2 := path.tangent_at((target_index + 22) % n)
		_curvature = t1.angle_to(t2)

	var n2 := path.sample_count
	var aim_index := (target_index + look_ahead) % n2
	var aim := path.points[aim_index]
	var to_aim := aim - car.global_position
	to_aim.y = 0.0
	if to_aim.length_squared() < 0.01:
		return
	to_aim = to_aim.normalized()

	var fwd := -car.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.001:
		fwd = Vector3.FORWARD
	fwd = fwd.normalized()

	# 带符号的夹角（右手系下为负表示目标在右侧）
	var ang := atan2(fwd.cross(to_aim).y, fwd.dot(to_aim))
	car.steer = clampf(-ang * 2.0, -1.0, 1.0)

	# 按前方曲率决定目标速度
	var c := clampf(_curvature / 0.85, 0.0, 1.0)
	var target_speed := lerpf(max_speed, min_speed, c)
	target_speed = maxf(target_speed, 8.0)

	var spd := car.speed
	car.throttle = clampf((target_speed - spd) * 0.45, 0.0, 1.0)
	car.brake_input = clampf((spd - target_speed - 1.5) * 0.30, 0.0, 1.0)
	car.handbrake = false

	_check_stuck(delta)


## 卡死/翻车自动救援：否则车辆侧翻后永远停在那里，整场比赛都结束不了
func _check_stuck(delta: float) -> void:
	if car.speed < 1.2:
		_stuck_timer += delta
	else:
		_stuck_timer = 0.0
	if _stuck_timer < 4.0 and not car.is_flipped():
		return
	_stuck_timer = 0.0
	recoveries += 1
	_recover()


## 把车放回赛道当前节点上，正对前进方向
func _recover() -> void:
	var n := path.sample_count
	var idx := target_index % n
	var p := path.points[idx]
	var tan := path.tangent_at(idx)
	var yaw := atan2(-tan.x, -tan.z)
	# 向下打射线取真实地面高度，避免悬空落车把悬架压死
	var gy := p.y
	var space := car.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(p.x, p.y + 30.0, p.z), Vector3(p.x, p.y - 30.0, p.z))
	q.exclude = [car.get_rid()]
	var hit := space.intersect_ray(q)
	if not hit.is_empty():
		gy = float(hit["position"].y)
	car.place_on_ground(Vector3(p.x, 0, p.z), gy, yaw)


## 当前已行驶的赛道比例（0~1），用于排名
func progress() -> float:
	if car == null or path == null:
		return 0.0
	return float(laps_done) + float(target_index) / float(path.sample_count)
