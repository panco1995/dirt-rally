extends Node
class_name AIDriver
## 沿赛道路径点行驶的对手车：前视点寻线 + 按「赛道几何 + 车辆物理能力」算出的速度剖面行驶。
##
## 限速不再是拍脑袋的魔法常数：弯道限速 = √(横向极限 × 弯道半径)，
## 再做刹车距离前瞻与坡度修正。**换任何赛道、任何种子都自动成立，不需要逐图调参。**

const G := 9.8

var car: RallyCar
## AI 拿的是一条**摊平的**具体路线（TrackPath.build_route() 的结果）：
## 主线 + 这台 AI 选走的分叉，重采样成一条普通折线。寻线代码因此完全不用知道分叉的存在。
var route: TrackRoute
var target_index := 0
var look_ahead := 15
var max_speed := 26.0        ## AI 的直线极速上限 (m/s)
var safety_factor := 0.85    ## 物理限速的安全系数（越小越保守，给车辆留余量）

var _timer := 0.0
var laps_done := 0
var active := false        ## 倒计时结束后才允许起步
var _stuck_timer := 0.0    ## 低速持续时间，用于触发自动救援
var _parked := false       ## 车是否已被本驱动驻车（倒计时期间）
var finished := false      ## 开放赛段：已开到终点并刹停（闭合环永远用不到）
var recoveries := 0        ## 自动救援次数（诊断用）
var _speed_profile := PackedFloat32Array()   ## 每个赛道采样点的目标速度 (m/s)
## 物理上限剖面：同一套公式，但安全系数放宽、直线不限速。
## 橡皮筋最多把目标速度拉到这条线上（不许超过轮胎抓得住的极限）。
var _limit_profile := PackedFloat32Array()

## ── 橡皮筋（Rubber Banding）──
##
## 为什么要有：玩家可以选任何一套引擎调教（街机 / 漂移 / 拟真），
## 车的极限差得远。AI 要是按一套写死的参数跑，就会出现「玩家开拟真调教、
## AI 开漂移调教」这种对不上的比赛 —— 圈速差一大截，比赛就没了意义。
## 橡皮筋就是用来把这个差收窄的。
##
## 做法：目标速度 = 难度基准剖面 × 橡皮筋系数，再用物理上限剖面封顶
## （不许超过抓地极限，否则 AI 直接滑出去）。
## 系数由**玩家与 AI 的赛道进度差**决定：
##   玩家领先 → AI 落后 → 提速（最多 +BAND_UP）
##   AI 领先   → 玩家落后 → 收油（最多 -BAND_DOWN）
##   差距在死区内 → 不动（贴身缠斗时来回抖动最难看）
##
## 进度口径跟名次完全一致（圈数 + 圈内比例），所以橡皮筋不会把名次算乱。
var rubber_band_enabled := true
## 玩家的赛道进度提供者。main.gd 注入（返回圈数 + 圈内比例）。
var player_progress_provider: Callable = Callable()
## 一圈多长（米）：把进度差换算成米用。注入的是**主线**长度。
var progress_length := 1000.0
var _band := 1.0

## 差距在这个范围内不调整（米）。
const BAND_DEAD_ZONE := 25.0
## 差距到这个值时，橡皮筋拉到满。
const BAND_RANGE := 150.0
## 落后时最多提速多少（比例）。
const BAND_UP := 0.22
## 超前时最多收油多少（比例）。
const BAND_DOWN := 0.15
## 橡皮筋拉满时的安全系数倍率（物理上限剖面用）。
## 不给到 1.0：安全系数 1.0 就是「刚好贴住抓地极限」，再高就滑。
const BAND_CEILING := 1.2

## ── 前车避让 ──
## AI 之间是会互相碰撞的（都在 layer 1），但寻线逻辑原本完全不知道有车。
## 后果实测：三台 AI 挤在 4 m 内、朝同一方向、油门全开、速度全为 0 ——
## 互相顶着谁都动不了，而且它们的目标速度还是 23.6 m/s，所以没有任何人
## 会主动松油门或倒车。整场比赛就卡在那里。
##
## 三层处理，从轻到重：
##   1) 前车限速：同向前方有车就压低目标速度，不再全油门去顶
##   2) 摆脱倒车：自己几乎静止而油门开着却动不了 → 挂倒挡退一段
##   3) 救援：以上都不行（翻车 / 卡在坎上）→ 交给 _check_stuck 放回赛道
var _reverse_timer := 0.0  ## >0 时正在执行「倒车摆脱」
var _reverse_exit := false ## 倒车结束后还在把挡位挂回前进挡
var _bump_timer := 0.0     ## 油门开着但速度极低的持续时间（比 _stuck_timer 更敏感）
## 前车检测：车身前方这个扇区里有车，就认为被挡
const AVOID_PROBE_LEN := 9.0    ## 向前探多远（米）
const AVOID_PROBE_HALF := 2.6   ## 探测扇形的半宽（米）
const AVOID_MIN_SPEED := 0.55   ## 贴近时目标速度 = 前车速度 × 0.55（远处放宽到 ×0.95）
## 避让时的最低爬行速度。再低就会死锁（详见 _probe_blocker 里的说明）。
## 取 4.0 m/s：足够让 AI 绕过停着的车，又不至于撞上去。
const CRAWL_SPEED := 4.0

## 正常行驶时的刹车上限。
##
## 为什么卡在 0.7：GEVP 的自动变速箱在「刹车踩到底（>0.75）+ 几乎停住」时
## 会自动挂倒挡（换挡 → 空挡 → 倒挡）。AI 平时刹车是为了过弯减速，
## 一旦被当成「我要倒车」，弯里就会自己往后溜 —— 跟旧版那个
## 「刹车转弯时车自己翻过去」是同一类事故。
## 所以日常刹车封顶 0.7；真要倒车时走 _drive_reverse，那条路是**故意**踩到底。
const BRAKE_CAP := 0.7
## 倒车摆脱：挂倒挡 + 退一段的总时长（秒）
const REVERSE_TIME := 1.8
## 倒车结束前留给「刹停 + 挂回前进挡」的时间（秒）
const REVERSE_EXIT_TIME := 0.8

## 车头与目标方向的夹角（弧度）。超过这些阈值就进入「先转向、别急着加速」模式。
##
## 为什么需要：AI 冲出赛道后车头可能横过来（实测与赛道切线夹角 78°），
## 此时对着正侧方的目标点满舵 + 全油门只会推头，车永远转不回来。
##   TURN_SLOW_ANGLE   超过它开始限速（约 30°）
##   HEAVY_TURN_ANGLE  超过它直接倒车调头（约 72°）
const TURN_SLOW_ANGLE := 0.52
const HEAVY_TURN_ANGLE := 1.26
## 摆脱倒车：持续这个时长动不了就倒车
const BUMP_TRIGGER := 1.8


func setup(p_car: RallyCar, p_route: TrackRoute) -> void:
	car = p_car
	route = p_route
	target_index = 0


func _ready() -> void:
	# 速度剖面必须在 max_speed 等参数设定之后再建（调用方是 add_child 之前设好）
	_build_speed_profile()
	# 目标索引要从车的实际位置起算，不能固定 0：
	# 车可能不在 0 号点发车（演示车 / 测试里从索引 412 发车），
	# 固定 0 会让寻线一开始朝错的方向，也让过线计数漏掉首次过线。
	# 必须在 _ready 里做：setup() 调用时车还没入树，global_position 不可用。
	if car != null and route != null and route.sample_count > 0:
		target_index = route.nearest(car.global_position.x, car.global_position.z)


## 用「车辆物理能力 + 赛道几何」算整条赛道的目标速度剖面。
##
## 算两条：
##   _speed_profile 难度基准：安全系数 = 难度档的值，直线上限 = 难度档的极速
##   _limit_profile 物理上限：安全系数放宽一点，直线不限速（车自己的极速）
## 橡皮筋只能在「难度基准 × 系数」和「物理上限」之间取值，
## 所以 AI 最多比平时快 BAND_UP，但不会快到抓不住地。
func _build_speed_profile() -> void:
	_speed_profile = _make_profile(safety_factor, minf(car.top_speed, max_speed))
	_limit_profile = _make_profile(minf(1.0, safety_factor * BAND_CEILING), car.top_speed)


## 三遍扫出一条剖面：
##   1) 逐点弯道限速  v = safety × √(横向极限 × cos(坡度) × 半径)
##   2) 反向遍（刹车）保证来得及刹进下一个弯：v[i] ≤ √(v[i+1]² + 2·可用减速度·ds)
##   3) 正向遍（加速）保证加速得上去：v[i] ≤ √(v[i-1]² + 2·可用加速度·ds)
func _make_profile(safety: float, top: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var n := route.sample_count if route != null else 0
	if n == 0 or car == null:
		return out
	var ds := route.spacing()
	var a_lat := car.max_lateral_accel
	var a_brake := car.max_brake_decel
	var a_accel := car.max_accel

	# 1) 逐点弯道限速
	for i in n:
		var r := maxf(route.radius_profile[i], 1.0)
		var grade := route.grade_profile[i]
		var cos_slope := 1.0 / sqrt(1.0 + grade * grade)
		var v := safety * sqrt(a_lat * cos_slope * r)
		out.append(minf(v, top))

	# 2) 反向遍：刹车距离前瞻（上坡时可用减速度更大，下坡更小）
	#    闭合路线绕回起点扫满 n 段；开放路线只扫 n-1 段（末端没有「下一个点」）
	var back_n := n if route.closed else n - 1
	for k in range(1, back_n + 1):
		var i := (n - k) % n
		var j := (i + 1) % n
		var a_dec := clampf(a_brake + G * route.grade_profile[i], 1.0, 60.0)
		var cap := sqrt(out[j] * out[j] + 2.0 * a_dec * ds)
		if out[i] > cap:
			out[i] = cap

	# 3) 正向遍：加速能力（上坡时更弱）
	for k in range(1, n):
		var i := k
		var j := (i - 1 + n) % n
		var a_acc := clampf(a_accel - G * route.grade_profile[i], 0.5, 60.0)
		var cap := sqrt(out[j] * out[j] + 2.0 * a_acc * ds)
		if out[i] > cap:
			out[i] = cap
	return out


## 当前目标速度（取难度基准剖面）
func target_speed_at(index: int) -> float:
	if _speed_profile.is_empty():
		return 12.0
	return _speed_profile[index % _speed_profile.size()]


## 物理上限（橡皮筋的上限）
func limit_speed_at(index: int) -> float:
	if _limit_profile.is_empty():
		return target_speed_at(index)
	return _limit_profile[index % _limit_profile.size()]


## 当前橡皮筋系数（1.0 = 不调整）。公开是为了能直接测它。
func band_factor() -> float:
	return _band


## 当前这一帧的目标速度：难度基准剖面 × 橡皮筋系数，再用物理上限封顶。
##
## 橡皮筋**只能在这两条线之间取值**：
## 慢了是「故意收油等玩家」，快了是「敢贴着抓地极限开」，
## 不会快到抓不住地。
func current_target_speed(index: int) -> float:
	return minf(limit_speed_at(index), target_speed_at(index) * _band)


## 橡皮筋系数：按玩家与 AI 的赛道进度差算。
##
## 进度口径跟名次一致（圈数 + 圈内比例，见 progress()），
## 所以 AI 追的是「离玩家还有多远」，不是「离赛道起点还有多远」。
##
## 公开是为了能直接测它 —— 系数要是永远算成 1，比赛就变成一边倒，
## 而这种错肉眼看不出来。
func update_band() -> void:
	if not rubber_band_enabled or not player_progress_provider.is_valid():
		_band = 1.0
		return
	var player_p := float(player_progress_provider.call())
	var gap_m := (player_p - progress()) * progress_length
	if gap_m > BAND_DEAD_ZONE:
		# 玩家领先：AI 落后 → 提速
		_band = 1.0 + BAND_UP * clampf((gap_m - BAND_DEAD_ZONE) / BAND_RANGE, 0.0, 1.0)
	elif gap_m < -BAND_DEAD_ZONE:
		# AI 领先：收油，等玩家追上来
		_band = 1.0 - BAND_DOWN * clampf((-gap_m - BAND_DEAD_ZONE) / BAND_RANGE, 0.0, 1.0)
	else:
		_band = 1.0


func _physics_process(delta: float) -> void:
	if car == null or route == null or route.sample_count == 0:
		return
	if not active:
		# 倒计时 / 未起步：驻车锁住车。
		# 不能靠刹车 —— 刹车踩到底会被 GEVP 的自动变速箱当成「要倒车」，
		# 而轮胎摩擦锁不住坡道（起跑点在 9.9% 的上坡上），车会顺着坡溜。
		# 所以直接物理锁死（见 RallyCar.park）。
		car.throttle_input = 0.0
		car.brake_input = 0.0
		car.steering_input = 0.0
		car.handbrake_input = 0.0
		if not _parked:
			car.park()
			_parked = true
		return
	if _parked:
		car.unpark()
		_parked = false

	update_band()

	_timer -= delta
	if _timer <= 0.0:
		_timer = 0.2
		var n := route.sample_count
		var idx := route.nearest_ahead(car.global_position.x, car.global_position.z, target_index, 90)
		if route.closed:
			# 只接受前进方向附近的更新，避免瞬移回退
			var delta_idx := (idx - target_index + n) % n
			if delta_idx < 45 or delta_idx > n - 45:
				# 索引从高位回绕到低位 = 跑完一圈
				# n / 2 是「半圈的采样点数」，刻意用整除（向下取整）：
				# 两边都是整数下标，改成浮点会让「过半圈」的判定差半个采样点。
				@warning_ignore("integer_division")
				if idx < target_index and (target_index - idx) > n / 2:
					laps_done += 1
				target_index = idx
		elif idx >= target_index - 45:
			# 开放路线（单圈）：开到终点就停在最后一个采样点，不绕回
			target_index = idx

	# 开放赛段（单圈）开到了终点：**刹停驻车**，别把「到了终点」当成「卡死」。
	#
	# 现象（实测 nfs5_autobahn 这张真实赛段图）：AI 开到赛段最后一个采样点，
	# 前视目标点跟自己的位置重合 → to_aim 退化 → 直接 return（不再给油），
	# 车滑行到停下 → _check_stuck 判「速度 < 1.2 m/s 持续 4 s」→ 触发救援，
	# 救援又把它放回上一个采样点 → 再滑行停住 → 反复。
	# 门禁那边看到的就是「过线 0 次 / 卡死 1 次」。
	#
	# 闭合环没有这个问题（到终点后继续绕圈，目标点永远在前面）。
	if not route.closed and target_index >= route.sample_count - 2:
		finished = true
		_stuck_timer = 0.0
		car.throttle_input = 0.0
		car.brake_input = 1.0
		car.steering_input = 0.0
		car.handbrake_input = 0.0
		return

	var n2 := route.sample_count
	var aim_index := (target_index + look_ahead) % n2 if route.closed else mini(target_index + look_ahead, n2 - 1)
	var aim := route.points[aim_index]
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
	# GEVP 约定：steering_input > 0 = 左转，所以这里跟旧版（>0 = 右转）反号。
	car.steering_input = clampf(ang * 2.0, -1.0, 1.0)

	# 倒车结束后还在把挡位挂回前进挡：踩住刹车等 GEVP 自动换挡
	# （倒挡 → 空挡 → 一挡，两次换挡，各 0.25 s）。
	if _reverse_exit:
		car.throttle_input = 0.0
		car.brake_input = 1.0
		car.steering_input = 0.0
		car.handbrake_input = 0.0
		if car.current_gear >= 1:
			_reverse_exit = false
		_check_stuck(delta)
		return

	# ── 车头横死保护 ──
	#
	# 现象：AI 冲出去后车头横在赛道上（与赛道切线夹角 >70°），
	#       对着正侧方的目标点油门全开 + 满舵，但前轮转角不够把车拉回来，
	#       于是原地僵住 —— 速度 0.03 m/s、油门 1.0、转向 1.0。
	#       实测三台 AI 会同时这样卡死在同一段弯道前，整场比赛停摆。
	#
	# 处理：夹角过大时**先减速**，让车有速度余量转向；夹角更极端时倒车调头。
	#       满舵 + 高速 = 推头（前轮打滑），反而转不过来。
	var aim_ang := absf(ang)
	if aim_ang > HEAVY_TURN_ANGLE:
		# 太歪了：倒车 + 反打方向，把车头拉回来
		var rev_speed := maxf(car.speed, 0.0)
		if rev_speed < 6.0:
			_drive_reverse(ang)
			_check_stuck(delta)
			return
		# 速度还高：先大力减速，别急着转
		car.throttle_input = 0.0
		car.brake_input = BRAKE_CAP
		car.handbrake_input = 0.0
		_check_stuck(delta)
		return

	# 目标速度直接取速度剖面：剖面里已经包含弯道限速、刹车前瞻与坡度修正
	var target_speed := target_speed_at(target_index)

	# 橡皮筋：落后就提速、超前就收油，但不许超过物理上限（超了就滑出去）
	target_speed = current_target_speed(target_index)

	# 车头歪了就限速：转向需要速度余量，但满舵 + 高速只会推头。
	# 这一段必须放在 target_speed 定义之后。
	if aim_ang > TURN_SLOW_ANGLE:
		var span := maxf(HEAVY_TURN_ANGLE - TURN_SLOW_ANGLE, 0.01)
		var cap_turn := maxf(CRAWL_SPEED, 9.0 * (1.0 - (aim_ang - TURN_SLOW_ANGLE) / span))
		target_speed = minf(target_speed, cap_turn)

	# 前车避让：同向前方有慢车就压低目标速度。
	# 必须在算油门之前生效，否则还是全油门去顶。
	var blocker_speed := _probe_blocker()
	if blocker_speed >= 0.0:
		target_speed = minf(target_speed, blocker_speed)

	var spd := car.speed

	# 摆脱倒车：油门开着却几乎不动，说明被顶住了 / 顶在坎上。
	# 挂倒挡退一小段，让出空间再重新加速。
	# 只靠「松油门」解决不了 —— 后车推着前车，前车也被地形卡住时谁也不动。
	if _reverse_timer > 0.0:
		_reverse_timer -= delta
		if _reverse_timer <= REVERSE_EXIT_TIME:
			# 最后一段：收油刹停，等 GEVP 把挡位挂回前进挡
			car.throttle_input = 0.0
			car.brake_input = 1.0
			car.steering_input = 0.0
			car.handbrake_input = 0.0
			if _reverse_timer <= 0.0:
				_reverse_exit = true
		else:
			_drive_reverse(ang)
		_check_stuck(delta)
		return

	if spd < 1.0 and car.throttle_amount > 0.5:
		_bump_timer += delta
		if _bump_timer > BUMP_TRIGGER:
			_bump_timer = 0.0
			_reverse_timer = REVERSE_TIME
			return
	else:
		_bump_timer = maxf(0.0, _bump_timer - delta * 0.5)

	car.throttle_input = clampf((target_speed - spd) * 0.45, 0.0, 1.0)
	car.brake_input = clampf((spd - target_speed - 1.5) * 0.30, 0.0, BRAKE_CAP)
	car.handbrake_input = 0.0

	_check_stuck(delta)


## 倒车摆脱：把车倒一段，让出空间。
##
## GEVP 的倒挡是**自动变速箱**行为，不是「按 S 就倒」：
##   · 刹车踩到底（>0.75）+ 几乎停住 → 挂空挡 → 再挂倒挡（两次换挡，各 0.25 s）
##   · 挂在倒挡上时，**油门才是前进**（也就是让车往后退），刹车反而是刹车
## 所以这里是两段：先踩死刹车等倒挡挂上，再给油门往后退。
func _drive_reverse(ang: float) -> void:
	car.handbrake_input = 0.0
	if car.current_gear == -1:
		# 倒挡挂上了：给油门 → 车往后退
		car.throttle_input = 0.6
		car.brake_input = 0.0
	else:
		# 还在挂倒挡的路上：踩死刹车
		car.throttle_input = 0.0
		car.brake_input = 1.0
	# 倒车时转向要反过来：车尾往目标方向甩，车头才会转回来
	car.steering_input = clampf(-signf(ang), -1.0, 1.0)


## 探车身前方有没有车（含玩家车），返回建议的目标速度上限；没有车返回 -1。
##
## 不用射线：AI 之间同层，射线会打到自己。直接遍历所有对手的车距 × 是否在前方，
## 数量只有 4 台，比物理查询更简单也更可控。
##
## 判据是「在车身前方向的锥形区里」：纵向 0~AVOID_PROBE_LEN，
## 横向 ±AVOID_PROBE_HALF。横向用宽一点（2.6 m ≈ 一个半车宽），
## 这样并排但不完全对齐的车也会被算进来 —— 那种情况下强行加速只会侧面刮上去。
func _probe_blocker() -> float:
	if car == null:
		return -1.0
	var me := car.global_position
	var gt := car.global_transform
	var fwd := -gt.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.001:
		return -1.0
	fwd = fwd.normalized()
	var right := fwd.cross(Vector3.UP).normalized()

	var best := -1.0           ## 最近那台车允许的速度上限
	var best_long := 1e9
	var others: Array = _opponents()
	for other in others:
		if other == null or not is_instance_valid(other) or other == car:
			continue
		var opos: Vector3 = other.global_position
		var rel: Vector3 = opos - me
		rel.y = 0.0
		var lon: float = rel.dot(fwd)
		if lon <= 0.0 or lon > AVOID_PROBE_LEN:
			continue
		var lat: float = absf(rel.dot(right))
		if lat > AVOID_PROBE_HALF:
			continue
		# 只避让比我慢的：前车比我快，跟着它跑就行
		var ospeed: float = other.speed
		if ospeed > car.speed + 1.0:
			continue
		# 越近越保守：贴着的时候限到前车速度的 55%，远处给 95%
		var t := clampf(lon / AVOID_PROBE_LEN, 0.0, 1.0)
		#
		# ⚠️ 这里必须给下限。写成 cap = ospeed * 系数 的话，
		#    前车速度为 0（玩家停车 / 前车卡住）会把 cap 压到 0，
		#    后车就永远限速到 0 —— 死锁，两台车互相等一辈子。
		#    实测这个 bug 让 ai0 在索引 167 原地振荡 200 秒、1 圈都跑不完。
		#    下限的意义是「允许我以低速贴着前车绕过去」，而不是「等前车走」。
		var cap := maxf(CRAWL_SPEED, ospeed * lerpf(AVOID_MIN_SPEED, 0.95, t))
		if lon < best_long:
			best_long = lon
			best = cap
	return best


## 场上所有可能与我对撞的车（AI + 玩家）。
## 用 group 而不是让 main 传引用：AIDriver 不该知道场上有几台车、谁是谁。
func _opponents() -> Array:
	return car.get_tree().get_nodes_in_group("race_cars") if car != null and car.is_inside_tree() else []


## 卡死/翻车自动救援：否则车辆侧翻后永远停在那里，整场比赛都结束不了
func _check_stuck(delta: float) -> void:
	# 掉出世界（模型地图：开出路面就没有地面了，地形壳子不参与碰撞）：
	# 这种车是「速度很快但一直在往下掉」—— 下面的卡死判定（低速 4 秒）抓不到它，
	# 车会永远掉下去。掉到路线高度以下 25 m 就直接捞回来。
	if _fell_out_of_world():
		_stuck_timer = 0.0
		recoveries += 1
		_recover()
		return
	if car.speed < 1.2:
		_stuck_timer += delta
	else:
		_stuck_timer = 0.0
	if _stuck_timer < 4.0 and not car.is_flipped():
		return
	_stuck_timer = 0.0
	recoveries += 1
	_recover()


## 车是不是掉到路面以下去了（掉出世界）。
##
## 两段判据：先用当前目标点的高程做粗筛（便宜），
## 命中了再用「最近路线点」精确复核。
## 为什么不能直接拿目标点当判据：目标点可能在车前方 100 m 外，
## 陡坡上（模型地图最大纵坡 22%）那点高差能到 25 m —— 会误报。
func _fell_out_of_world() -> bool:
	if car == null or route == null or route.sample_count == 0:
		return false
	var p := car.global_position
	var idx := target_index % route.sample_count
	if p.y >= route.points[idx].y - 30.0:
		return false
	var near := route.nearest(p.x, p.z)
	return p.y < route.points[near].y - 25.0


## 把车放回赛道当前节点上，正对前进方向
func _recover() -> void:
	var n := route.sample_count
	var idx := target_index % n
	var p := route.points[idx]
	var tan_v := route.tangent_at(idx)
	var yaw := atan2(-tan_v.x, -tan_v.z)
	# 向下打射线取真实地面高度，避免悬空落车把悬架压死
	var gy := p.y
	var space := car.get_world_3d().direct_space_state
	var skip: Array[RID] = [car.get_rid()]
	# ⚠️ 模型地图不能从天上盲打：回头弯上面那层路面就在正上方约 9 m，
	#    盲打会先撞到上面那层 → 车被放到 9 m 的空中再掉下来。
	#    路线就是从这个模型反推出来的，路面高度是已知的：
	#    先按路线高程算出该处的路面高度，再围绕它打一小段。
	#    （程序化地图也走这条路：路线高程 = 路面高程，窗口 ±3 m 一样打得中。）
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(p.x, p.y + 3.0, p.z), Vector3(p.x, p.y - 6.0, p.z))
	q.exclude = skip
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		# 这一段没有路面 —— 退回大窗口盲打，拿到什么算什么
		var q2 := PhysicsRayQueryParameters3D.create(
			Vector3(p.x, p.y + 30.0, p.z), Vector3(p.x, p.y - 30.0, p.z))
		q2.exclude = skip
		var hit2 := space.intersect_ray(q2)
		if not hit2.is_empty():
			gy = float(hit2["position"].y)
	else:
		gy = float(hit["position"].y)
	car.place_on_ground(Vector3(p.x, 0, p.z), gy, yaw, route.surface_normal(idx))


## 当前已行驶的赛道比例，用于排名。
## 走分叉时按「主线等效索引」折算（route.progress_of），所以名次口径和玩家一致。
func progress() -> float:
	if car == null or route == null or route.sample_count == 0:
		return 0.0
	if route.closed:
		return float(laps_done) + route.progress_of(target_index)
	return route.progress_of(target_index)
