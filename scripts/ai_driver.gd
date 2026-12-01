extends Node
class_name AIDriver
## 沿赛道路径点行驶的对手车：前视点寻线 + 按「赛道几何 + 车辆物理能力」算出的速度剖面行驶。
##
## 限速不再是拍脑袋的魔法常数：弯道限速 = √(横向极限 × 弯道半径)，
## 再做刹车距离前瞻与坡度修正。**换任何赛道、任何种子都自动成立，不需要逐图调参。**

const G := 9.8

var car: RallyCar
var path: TrackPath
var target_index := 0
var look_ahead := 15
var max_speed := 26.0        ## AI 的直线极速上限 (m/s)
var safety_factor := 0.85    ## 物理限速的安全系数（越小越保守，给车辆留余量）

var _timer := 0.0
var laps_done := 0
var active := false        ## 倒计时结束后才允许起步
var _stuck_timer := 0.0    ## 低速持续时间，用于触发自动救援
var _parked := false       ## 车是否已被本驱动驻车（倒计时期间）
var recoveries := 0        ## 自动救援次数（诊断用）
var _speed_profile := PackedFloat32Array()   ## 每个赛道采样点的目标速度 (m/s)


func setup(p_car: RallyCar, p_path: TrackPath) -> void:
	car = p_car
	path = p_path
	target_index = 0


func _ready() -> void:
	# 速度剖面必须在 max_speed 等参数设定之后再建（调用方是 add_child 之前设好）
	_build_speed_profile()
	# 目标索引要从车的实际位置起算，不能固定 0：
	# 车可能不在 0 号点发车（演示车 / 测试里从索引 412 发车），
	# 固定 0 会让寻线一开始朝错的方向，也让过线计数漏掉首次过线。
	# 必须在 _ready 里做：setup() 调用时车还没入树，global_position 不可用。
	if car != null and path != null and path.sample_count > 0:
		path.nearest(car.global_position.x, car.global_position.z)
		if path.last_index >= 0:
			target_index = path.last_index


## 用「车辆物理能力 + 赛道几何」算整条赛道的目标速度剖面。
##
## 三遍：
##   1) 逐点弯道限速  v = safety × √(横向极限 × cos(坡度) × 半径)
##   2) 反向遍（刹车）保证来得及刹进下一个弯：v[i] ≤ √(v[i+1]² + 2·可用减速度·ds)
##   3) 正向遍（加速）保证加速得上去：v[i] ≤ √(v[i-1]² + 2·可用加速度·ds)
func _build_speed_profile() -> void:
	var n := path.sample_count if path != null else 0
	_speed_profile.clear()
	if n == 0 or car == null:
		return
	var ds := path.total_length / float(n)
	var a_lat := car.max_lateral_accel
	var a_brake := car.max_brake_decel
	var a_accel := car.max_accel
	var top := minf(car.top_speed, max_speed)

	# 1) 逐点弯道限速
	for i in n:
		var r := maxf(path.radius_profile[i], 1.0)
		var grade := path.grade_profile[i]
		var cos_slope := 1.0 / sqrt(1.0 + grade * grade)
		var v := safety_factor * sqrt(a_lat * cos_slope * r)
		_speed_profile.append(minf(v, top))

	# 2) 反向遍：刹车距离前瞻（上坡时可用减速度更大，下坡更小）
	for k in range(1, n + 1):
		var i := (n - k) % n
		var j := (i + 1) % n
		var a_dec := clampf(a_brake + G * path.grade_profile[i], 1.0, 60.0)
		var cap := sqrt(_speed_profile[j] * _speed_profile[j] + 2.0 * a_dec * ds)
		if _speed_profile[i] > cap:
			_speed_profile[i] = cap

	# 3) 正向遍：加速能力（上坡时更弱）
	for k in range(1, n):
		var i := k
		var j := (i - 1 + n) % n
		var a_acc := clampf(a_accel - G * path.grade_profile[i], 0.5, 60.0)
		var cap := sqrt(_speed_profile[j] * _speed_profile[j] + 2.0 * a_acc * ds)
		if _speed_profile[i] > cap:
			_speed_profile[i] = cap


## 当前目标速度（取速度剖面）
func target_speed_at(index: int) -> float:
	if _speed_profile.is_empty():
		return 12.0
	return _speed_profile[index % _speed_profile.size()]


func _physics_process(delta: float) -> void:
	if car == null or path == null:
		return
	if not active:
		# 倒计时 / 未起步：驻车锁住车。
		# 不能用 brake_input=1.0 —— 低速踩刹车会触发 car.gd 里的「倒车」分支
		# （engine_force = +700 N/轮），车反而往后挪（实测倒计时 4 s 后退 5.7 m）。
		# 光靠刹车也锁不住坡道（详见 RallyCar.park 的注释），所以直接物理锁死。
		car.throttle = 0.0
		car.brake_input = 0.0
		car.steer = 0.0
		if not _parked:
			car.park()
			_parked = true
		return
	if _parked:
		car.unpark()
		_parked = false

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

	# 目标速度直接取速度剖面：剖面里已经包含弯道限速、刹车前瞻与坡度修正
	var target_speed := target_speed_at(target_index)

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
	car.place_on_ground(Vector3(p.x, 0, p.z), gy, yaw, path.surface_normal(idx))


## 当前已行驶的赛道比例（0~1），用于排名
func progress() -> float:
	if car == null or path == null:
		return 0.0
	return float(laps_done) + float(target_index) / float(path.sample_count)
