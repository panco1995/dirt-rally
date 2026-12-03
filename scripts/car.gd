extends VehicleBody3D
class_name RallyCar
## 街机化越野车控制器：油门/刹车/转向/手刹，带速度相关的转向衰减与下压力。
## 车轮外观按引擎的真实接触点摆放，避免轮胎陷入地形。

signal speed_changed(speed: float)
signal impact(strength: float)   ## 碰撞强度 0~1（撞障碍物 / 硬着陆），用于音效与镜头震动
signal broke_obstacle(strength: float)   ## 撞断了可破坏道具（木栅栏），强度 0~1

const DUST_SPEED_THRESHOLD := 5.0
const WHEEL_REST := 0.20     ## 悬挂静长：轮心比悬挂挂点低多少
const REST_SAG := 0.09        ## 静态悬架下沉量：车身原点比轮胎接地点低多少
const STEER_REF_SPEED := 8.0  ## 低于此速度不衰减转向角（低速大角度便于越野掉头）
const IMPACT_COOLDOWN := 0.22  ## 两次撞击音效的最小间隔（秒）
const IMPACT_H_SPEED := 6.0    ## 单帧水平速度突变量超过此值(m/s)才判定为撞上障碍
const IMPACT_H_FULL := 12.0    ## 单帧水平速度突变量达到此值即为满强度
const IMPACT_V_SPEED := 6.0    ## 落地前垂直速度超过此值(m/s)才判定为硬着陆
## 倒车：前进速度低于 REVERSE_ENGAGE_SPEED 时，按「刹车」键才挂倒挡
## （还在往前滑就先当刹车用）。驱动力随倒车速度线性收到 0，
## 稳态极速由 REVERSE_MAX_SPEED 和空气阻力一起决定，会略低于上限。
const REVERSE_ENGAGE_SPEED := 1.5
const REVERSE_MAX_SPEED := 10.0
const REVERSE_FORCE_RATIO := 0.5   ## 倒挡驱动力 = 油门的一半
## 参赛车的分组名：AI 的前车避让靠它找到场上的所有车。
const GROUP_RACE_CARS := "race_cars"
@export var handbrake_brake := 1.4  ## handbrake rear brake force (x max_brake_force)
@export var handbrake_grip := 1.0   ## handbrake rear friction param (smaller = more slide)
@export var handbrake_yaw := 1800.0 ## handbrake yaw assist torque

@export var max_engine_force := 1600.0   ## 每轮驱动力（4 轮驱动 → 整车 6400 N）
@export var max_brake_force := 45.0      ## 每轮制动力，Jolt 下 10~50 N 就接近饱和
@export var max_steer_angle := 0.42
@export var grip := 1.0                 ## 轮胎摩擦系数（1.0 ≈ 泥地）
@export var is_player := false
@export var drag := 3.0                 ## 空气阻力系数，给出自然极速
@export var rolling_damp := 0.004       ## 线性阻尼，模拟泥地滚动阻力

# --- 车辆物理能力（全部由 tools/bench_handling.gd 实测得到，AI 限速要用）---
@export var max_lateral_accel := 10.0   ## 最大横向加速度 m/s²（实测 1.02 g，含下压力）
@export var max_brake_decel := 11.7     ## 最大制动减速度 m/s²
@export var max_accel := 7.1            ## 最大加速度 m/s²（0.25 s 窗口的峰值）
@export var top_speed := 38.5           ## 极速 m/s（实测 139 km/h）

var throttle := 0.0
var brake_input := 0.0
var steer := 0.0
var handbrake := false
var hold_brake := false        ## 驻车：不给驱动力、不触发倒车、四个轮子抱死
var auto_park := false         ## 停稳后自动锁住位姿（比赛结束用：自然滑行，停下后不再往坡下滑）

var speed := 0.0          ## m/s
var slip_angle := 0.0     ## 车身侧滑角（度）：速度方向与车头方向的夹角，胎噪强度靠它
var grounded := false     ## 是否有轮胎着地（决定砂砾滚动音是否响）
var _steer_cur := 0.0
var _wheels: Array[VehicleWheel3D] = []
var _wheel_visual: Array[MeshInstance3D] = []
var _wheel_attach: Array[Vector3] = []
var _dust: Array[GPUParticles3D] = []
var _last_speed_report := 0.0
var _prev_vel := Vector3.ZERO
var _impact_timer := 0.0
var _lock_pose := false        ## 是否锁死位姿（倒计时期间；比赛结束时只抱死轮子，让车自然减速）
var _hold_pos := Vector3.ZERO
var _hold_basis := Basis()


func _ready() -> void:
	# Jolt 的 linear_damp 节点值是「叠加」在项目默认 physics/3d/default_linear_damp 之上，
	# 不是覆盖 —— 节点写 0.0 时实际生效的仍是项目默认的 0.1，
	# 赛车会一直背着一份没预期的线性阻力（实测 F/(v·m) 恒为 0.100，极速被压在 25 m/s）。
	# project.godot 已把两个默认阻尼清零，这里给一个非零值就能精确控制。
	# 0.004 对应泥地滚动阻力：35 m/s 时约 0.004×35×900 ≈ 126 N ≈ 0.014·mg。
	linear_damp = rolling_damp
	for c in get_children():
		if c is VehicleWheel3D:
			var w := c as VehicleWheel3D
			w.wheel_friction_slip = grip
			_wheels.append(w)
			# 记录原始悬挂挂点（引擎之后会改写节点自身的 transform）
			_wheel_attach.append(w.position)
			for gc in w.get_children():
				if gc is MeshInstance3D:
					_wheel_visual.append(gc as MeshInstance3D)
					break
		elif c is GPUParticles3D:
			_dust.append(c as GPUParticles3D)


func _physics_process(delta: float) -> void:
	speed = linear_velocity.length()
	var sf := clampf(speed / 42.0, 0.0, 1.0)

	# 转向角随速度按 1/v² 衰减。
	# 物理依据：稳态转弯里 δ = L·a_lat/v²，速度翻倍时角度要缩到 1/4 才能维持同样的横向加速度。
	# 早期用线性衰减（1-0.55·sf），16 m/s 轻打方向仍要求 2.8g，远超轮胎抓地极限，
	# 实测必然甩尾（侧滑角 35°、速度从 16 掉到 9.9）。
	var vr := STEER_REF_SPEED / maxf(speed, 1.5)
	var steer_max := max_steer_angle * clampf(vr * vr, 0.0, 1.0)
	_steer_cur = lerpf(_steer_cur, clampf(steer, -1.0, 1.0) * steer_max, 1.0 - exp(-9.0 * delta))
	# 引擎转向角正方向为左；本脚本统一约定 steer > 0 = 右转
	# 车身级 steering 只是给没有单独设置 steering 的轮子兜底，
	# 真正生效的是下面轮子上的 -_steer_cur，所以这里保持同号，避免两处打架。
	steering = -_steer_cur

	# 油门 / 倒车（Godot 的 engine_force 正方向指向车尾，故前进取负）
	#
	# 倒车必须按**带符号的前进速度**判断，不能用总速率 speed：
	# 早先写的是 `brake_input > 0.02 and speed < 1.6` —— 车一旦倒过 1.6 m/s，总速率就
	# 超过 1.6，倒挡驱动力被切掉，车只能维持在 6 km/h 上下（实测倒车极速 1.7 m/s），
	# 表现就是「倒车不能加速」。而且倒车时刹车（45 N/轮）还在同时施加，跟自己较劲。
	var fwd_axis := -global_transform.basis.z
	var fwd_speed := linear_velocity.dot(fwd_axis)   ## 前进为正、倒车为负
	var force := 0.0
	var brake_force := brake_input * max_brake_force
	if hold_brake:
		# 驻车：不给驱动力、也不倒车，四个轮子抱死。
		# 倒计时期间必须用驻车而不是「踩刹车」——
		# 低速踩刹车会走下面的倒车分支（engine_force = +800 N/轮），
		# 车会反而往后挪（实测倒计时 4 s 后退 5.7 m）。
		force = 0.0
		# 但光靠轮胎摩擦锁不住坡道 —— 10% 坡上重力沿坡分量约 878 N，
		# Godot 的刹车在低速下还会抖（轮子 ±3 rpm 空转、车身 ±0.19 m/s 前后晃），
		# 实测仍有 3.4 cm/s 的匀速后溜。所以真正锁车靠的是 park() 的物理锁死。
		brake_force = max_brake_force
	elif throttle > 0.02:
		force = -throttle * max_engine_force * (1.0 - 0.30 * sf)
	elif brake_input > 0.02:
		if fwd_speed > REVERSE_ENGAGE_SPEED:
			# 还在往前滑：刹车键先当刹车用，刹到快停再挂倒挡
			brake_force = brake_input * max_brake_force
		else:
			# 倒挡：给驱动力，并且**不能同时踩刹车**（否则 45 N/轮 跟自己较劲）
			var rev := clampf(-fwd_speed / REVERSE_MAX_SPEED, 0.0, 1.0)
			force = brake_input * max_engine_force * REVERSE_FORCE_RATIO * (1.0 - rev)
			brake_force = 0.0

	# 注意：engine_force / brake 只能设一处。
	# Godot 4 里 VehicleBody3D 的这两个属性会作用到每个轮子，
	# 如果同时再给 VehicleWheel3D 逐个赋值，力会被算两遍（实测 5 倍），
	# 刹车时车会被直接顶飞。这里只设轮子级，手刹才能单独改后轮。
	engine_force = 0.0
	brake = 0.0

	for w in _wheels:
		w.engine_force = force if w.use_as_traction else 0.0
		w.steering = -_steer_cur if w.use_as_steering else 0.0
		var wb := brake_force
		if handbrake and not w.use_as_steering:
			# 手刹：后轮抱死 + 后轮抓地骤降 → 车尾失去侧向支撑而甩出去
			w.wheel_friction_slip = handbrake_grip
			wb = maxf(brake_force, max_brake_force * handbrake_brake)
		else:
			w.wheel_friction_slip = grip
		w.brake = wb

	# 手刹甩尾：后轮抱死后侧向支撑消失，给一个与转向同向的偏航力矩，
	# 让车尾可控地甩出去（实测 wheel_friction_slip 数值越小越滑，后轮调低即可失去侧向支撑）。
	if handbrake and speed > 5.0:
		var k := clampf((speed - 5.0) / 9.0, 0.0, 1.0)
		# steer > 0 = 右转，右转对应绕 +Y 的负向旋转
		apply_torque(Vector3.UP * (-steer) * handbrake_yaw * k)

	# 速度越高下压力越大，抓地更稳
	if speed > 8.0:
		apply_central_force(Vector3.DOWN * speed * speed * 0.9)

	# 空气阻力：没有阻力的话车会无限加速，给一个自然极速
	if speed > 0.5:
		apply_central_force(-linear_velocity.normalized() * speed * speed * drag)

	# 空中姿态微调（明显下落时），便于翻车自救
	if linear_velocity.y < -1.5 and speed > 1.0:
		apply_torque(Vector3.UP * (-steer) * 3.0)

	# 车身侧滑角：速度方向与车头方向的夹角。
	# 胎噪强度、甩尾判定都靠它——普通过弯只有 0.3~3.8°，手刹甩尾能到 30° 以上。
	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	var vflat := linear_velocity
	vflat.y = 0.0
	if fwd.length_squared() > 0.01 and vflat.length() > 1.5:
		var f := fwd.normalized()
		var v := vflat.normalized()
		slip_angle = rad_to_deg(absf(atan2(f.cross(v).y, f.dot(v))))
	else:
		slip_angle = 0.0

	# 是否着地
	grounded = false
	for w in _wheels:
		if w.is_in_contact():
			grounded = true
			break

	# 撞击检测。
	# 水平方向的突然减速 = 真的撞上了东西（岩石 / 轮胎墙 / 别的车）；
	# 垂直方向的突变 = 压过起伏路面，不算撞击。
	var dv := linear_velocity - _prev_vel
	var dh := Vector3(dv.x, 0.0, dv.z).length()
	if dh > IMPACT_H_SPEED:
		_emit_impact(clampf((dh - IMPACT_H_SPEED) / (IMPACT_H_FULL - IMPACT_H_SPEED), 0.0, 1.0))
	# 硬着陆
	if _prev_vel.y < -IMPACT_V_SPEED and dv.y > IMPACT_V_SPEED * 0.6:
		_emit_impact(clampf((-_prev_vel.y - IMPACT_V_SPEED) / 8.0, 0.0, 1.0) * 0.8)
	_prev_vel = linear_velocity
	if _impact_timer > 0.0:
		_impact_timer -= delta

	# 扬尘
	var dusty := speed > DUST_SPEED_THRESHOLD
	for d in _dust:
		d.emitting = dusty

	# 轮胎外观与物理步同帧更新：接触信息与车身 transform 属于同一 tick，不会错位
	_update_wheel_visuals()

	# 停稳后自动锁住位姿：抱死轮子锁不住坡道，车停下后仍会以 3.4 cm/s 慢慢往后溜
	# （见 park 的注释）。比赛结束时用这个：车先自然滑行减速，停下就不再动。
	if auto_park and not _lock_pose and speed < 0.6:
		park()

	# 驻车：锁死位姿。倒计时期间车必须原地不动，
	# 光靠轮胎摩擦锁不住坡道（见 park() 的注释），所以直接钉住 transform。
	if _lock_pose:
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO
		global_transform = Transform3D(_hold_basis, _hold_pos)
		# 速度读数也归零：驻车时物理服务器每步仍会算出约 0.16 m/s 的残余速度，
		# 不清零的话速度表会在倒计时期间显示 1 km/h。
		speed = 0.0

	if absf(speed - _last_speed_report) > 0.4:
		_last_speed_report = speed
		speed_changed.emit(speed)


## 触发一次撞击（供音效与镜头震动使用），带冷却，避免连续帧重复触发
## 撞断了可破坏道具（由 PropFactory 的撞断处理调用）
func emit_break(strength: float) -> void:
	broke_obstacle.emit(strength)


func _emit_impact(strength: float) -> void:
	if strength <= 0.02 or _impact_timer > 0.0:
		return
	_impact_timer = IMPACT_COOLDOWN
	impact.emit(strength)


## 轮胎外观跟随真实接触点：接地时按接触法线摆放，离地时按悬挂自然下垂。
## 引擎的轮子节点原点并不等于轮心，用固定偏移会导致轮胎陷入地面。
func _update_wheel_visuals() -> void:
	var up := global_transform.basis.y
	if up.length_squared() < 0.0001:
		up = Vector3.UP
	up = up.normalized()
	for i in _wheels.size():
		if i >= _wheel_visual.size():
			break
		var w := _wheels[i]
		var mi := _wheel_visual[i]
		if w.is_in_contact():
			var n := w.get_contact_normal()
			if n.length_squared() < 0.0001:
				n = Vector3.UP
			# 用轮子自己的半径，不是常量：车模的轮子大小不一样（0.29~0.34 m），
			# 用错半径轮胎就会陷进地面或者悬空。
			mi.global_position = w.get_contact_point() + n * w.wheel_radius
		else:
			var attach := global_transform * _wheel_attach[i]
			mi.global_position = attach - up * WHEEL_REST


## 显示 / 隐藏车身网格（第一人称视角用）。
##
## 车模没有内饰，相机坐进车厢只会看到窗框和后视镜 ——
## 第一人称视角要把车身整个藏起来，才是干净的驾驶视野。
## 轮子的外观网格也一起藏：车内视角贴着前轮，能看到一大坨黑色轮拱。
func set_body_visible(v: bool) -> void:
	var body := get_node_or_null("Body")
	if body is VisualInstance3D:
		(body as VisualInstance3D).visible = v
	for c in get_children():
		if c is VehicleWheel3D:
			for gc in c.get_children():
				if gc is MeshInstance3D:
					(gc as MeshInstance3D).visible = v


## 放到指定地面高度上（出生/复位时用，避免悬着落下把行程压死）
##
## ground_normal 是该点的地面法线，用来把车身的俯仰/侧倾对齐路面坡度。
## 这一步不能省：车若被**水平**放在斜坡上，下坡侧的后轮会埋进地面，
## 悬挂射线从地面内部发射 → 轮子接触退化 → 传不出驱动力，
## 表现是「满油门、车也着地、速度恒为 0」，AI 判定卡死后反复复位（实测 10 个随机种子有 6 个中招）。
func place_on_ground(xz: Vector3, ground_y: float, yaw: float, ground_normal: Vector3 = Vector3.UP) -> void:
	var up := Vector3.UP
	if ground_normal.length_squared() > 0.25:
		up = ground_normal.normalized()
	# yaw 对应的车头方向（Godot 车头是 -Z）
	var fwd := Vector3(-sin(yaw), 0.0, -cos(yaw))
	fwd = fwd - up * fwd.dot(up)
	if fwd.length_squared() < 0.0001:
		fwd = Vector3.FORWARD
	fwd = fwd.normalized()
	var z_axis := -fwd
	var x_axis := up.cross(z_axis)
	# 沿地面法线方向下沉 REST_SAG，让轮胎刚好落在地面上
	var pos := Vector3(xz.x, ground_y, xz.z) - up * REST_SAG
	reset_to_basis(pos, Basis(x_axis, up, z_axis))


## 复位到指定位置与朝向
func reset_to(pos: Vector3, yaw: float) -> void:
	reset_to_basis(pos, Basis(Vector3.UP, yaw))


## 驻车：把车锁在当前姿态，倒计时 / 比赛结束时原地不动。
##
## 为什么不能只靠刹车：
##   起跑点在 9.9% 的上坡上，重力沿坡分量约 878 N。
##   实测（--fixed-fps 60，起跑点放车、倒计时 4 s）：
##     刹车 0 N/轮      → 沿赛道后退 7.438 m（沿坡自由下滑）
##     刹车 45 N/轮     → 后退 0.084 m
##     刹车 1600 N/轮   → 后退 0.139 m（制动力越大反而没变好）
##   45 N 之后没有改善，说明剩下的爬行不是制动力不足，而是 Godot 的刹车
##   在低速下会抖：轮子 rpm 在 ±3 之间交替、车身 ±0.19 m/s 前后晃，
##   净效果是 3.4 cm/s 的匀速后溜（倒计时 4 s 后退 14 cm）。
##   所以倒计时期间直接物理锁死位姿最干净 —— 车本来就该停在起跑线上。
func park() -> void:
	hold_brake = true
	auto_park = false
	_lock_pose = true
	_hold_pos = global_position
	_hold_basis = global_transform.basis


## 解除驻车（倒计时结束 → GO!）
func unpark() -> void:
	hold_brake = false
	_lock_pose = false


## 复位到指定位置与完整姿态
func reset_to_basis(pos: Vector3, basis: Basis) -> void:
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	global_transform = Transform3D(basis, pos)
	_steer_cur = 0.0


## 是否翻车（用于自动救援提示）
func is_flipped() -> bool:
	var up := global_transform.basis.y
	return up.dot(Vector3.UP) < 0.2
