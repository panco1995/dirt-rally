extends VehicleBody3D
class_name RallyCar
## 街机化越野车控制器：油门/刹车/转向/手刹，带速度相关的转向衰减与下压力。
## 车轮外观按引擎的真实接触点摆放，避免轮胎陷入地形。

signal impact(strength: float)   ## 碰撞强度 0~1（撞障碍物 / 硬着陆），用于音效与镜头震动

const DUST_SPEED_THRESHOLD := 5.0
const WHEEL_REST := 0.20     ## 悬挂静长：轮心比悬挂挂点低多少
const REST_SAG := 0.09        ## 静态悬架下沉量：车身原点比轮胎接地点低多少
const IMPACT_COOLDOWN := 0.22  ## 两次撞击音效的最小间隔（秒）
const IMPACT_H_SPEED := 6.0    ## 单帧水平速度突变量超过此值(m/s)才判定为撞上障碍
const IMPACT_H_FULL := 12.0    ## 单帧水平速度突变量达到此值即为满强度
const IMPACT_V_SPEED := 6.0    ## 落地前垂直速度超过此值(m/s)才判定为硬着陆
## 倒车：前进速度低于 REVERSE_ENGAGE_SPEED 时，按「刹车」键才挂倒挡
## （还在往前滑就先当刹车用）。驱动力随倒车速度线性收到 0，
## 稳态极速由 REVERSE_MAX_SPEED 和空气阻力一起决定，会略低于上限。
const REVERSE_ENGAGE_SPEED := 1.5
## 挂倒挡前的驻留时间（秒）：车必须**真的停住**这么久才开始倒车。
## 刹车转弯减速到 0 的那一瞬间直接挂倒挡，车会被 3200 N 的倒车推力顶回去、
## 在弯里原地打转（见 _physics_process 里那段注释）。停稳 0.25 s 之后才倒车，
## 「按住 S 倒车」的手感不变，但刹车转弯不会自己翻过去。
const REVERSE_ENGAGE_DELAY := 0.25
const REVERSE_MAX_SPEED := 10.0
const REVERSE_FORCE_RATIO := 0.5   ## 倒挡驱动力 = 油门的一半
## 参赛车的分组名：AI 的前车避让靠它找到场上的所有车。
const GROUP_RACE_CARS := "race_cars"

## 轮胎摩擦系数（1.0 ≈ 泥地）。所有参赛车统一用这个值。
const DEFAULT_GRIP := 1.35
## 转向齿轮比：满舵时用掉轮胎横向能力的比例。
## 必须 < 1：等于 1 时前轮刚好饱和，任何一点扰动就推头；留出的余量
## 让「打到底 = 转出想要的半径」成立，这才是「转向跟手」的来源。
const STEER_GEAR_FRACTION := 0.86
## 手刹漂移的目标侧滑角（度）。偏航辅助把车身侧滑角拉到这个值就收力，
## 而不是一路加力把车甩成自旋。
const HB_SLIP_TARGET := 26.0
## 手刹漂移偏航辅助的力矩上限 (N·m)。
const HB_YAW_TORQUE_MAX := 2600.0
## 手刹漂移**往回收**时的力矩上限 (N·m)。
##
## 为什么要有两个上限：满舵时前轮持续产生的偏航力矩有 7~10 kN·m
## （横向力 × 前轴到质心的力臂），2600 N·m 根本按不住它 ——
## 实测滑角会一路冲到 37~47°，车直接打转（设计目标是稳在 26°）。
## 往目标方向甩还是用小上限（甩过头是玩家自己打方向打早了），
## 往回收才给足权限（不然玩家救不回来）。
const HB_YAW_TORQUE_MAX_RECOVER := 9000.0
## 手刹往回收时的比例增益 (N·m/度)：超出的角度越大，按回来的力矩越大。
## 比 kp 大一个量级 —— 前轮那 7~10 kN·m 是持续存在的干扰力矩，
## 用 140 N·m/度 的增益要 50° 的超量才顶得住（早就打转了）。
const HB_KP_RECOVER := 900.0

## ── 防侧翻辅助 ──
##
## 现象（沙漠图实测，弯前满舵 + 手刹）：
## 车被甩出路面 → 冲上 10° 的坡 → 后轮被手刹锁死抓不住坡 → 一侧车轮离地
## → 侧滚角速度没人拦 → 一路转到 78.8°，游戏判定翻车，玩家只能按 R 复位。
##
## 注意平地上物理上是翻不了的：轮胎横向极限 1.19 g < 侧翻阈值 1.76 g
## （半轮距 0.741 m / 质心高 0.42 m），实测平地最大侧倾只有 5~13°。
## 真正的原因是**姿态失控** —— 车一旦被顶到侧面，角度越转越大，没有任何东西拦它。
##
## 做法：侧倾角（相对地面，已经减掉路面横坡）超过阈值、或者侧滚角速度过快时，
## 绕车身纵轴给一个反向力矩把车扶回来。上限 12 kN·m，够顶住前轮那 7~10 kN·m。
const ROLL_LIMIT_DEG := 20.0        ## 侧倾超过这个角度（度）开始扶
const ROLL_RATE_LIMIT := 30.0       ## 侧滚角速度超过这个值（度/秒）也开始扶
const ROLL_TORQUE_PER_DEG := 1200.0 ## 每超 1° 的扶正力矩 (N·m)
const ROLL_TORQUE_PER_RATE := 45.0  ## 每超 1°/s 的扶正力矩 (N·m)
const ROLL_TORQUE_MAX := 12000.0    ## 扶正力矩上限 (N·m)

@export var handbrake_brake := 1.6  ## handbrake rear brake force (x max_brake_force)
@export var handbrake_grip := 0.85  ## handbrake rear friction param (smaller = more slide)
@export var handbrake_kp := 140.0   ## 手刹滑角 PD 控制器比例项 (N·m per degree)
@export var handbrake_kd := 140.0   ## 手刹滑角 PD 控制器阻尼项 (N·m per deg/s)
## 防侧翻辅助的强度（0 = 关闭，1 = 标准）。留这个开关是为了能做 A/B 对照：
## 关掉它就能复现缺陷态（弯前满舵手刹的侧倾会从 50° 涨回 73°+）。
@export var roll_assist := 1.0

@export var max_engine_force := 1600.0   ## 每轮驱动力（4 轮驱动 → 整车 6400 N）
@export var max_brake_force := 45.0      ## 每轮制动力，Jolt 下 10~50 N 就接近饱和
@export var max_steer_angle := 0.42      ## 低速时的绝对转角上限 (rad)
@export var grip := DEFAULT_GRIP         ## 轮胎摩擦系数
@export var is_player := false
@export var drag := 3.0                 ## 空气阻力系数，给出自然极速
@export var rolling_damp := 0.004       ## 线性阻尼，模拟泥地滚动阻力

# --- 车辆物理能力（全部由 tools/bench_handling.gd 实测得到，AI 限速要用）---
# 注意：grip 从 1.0 提到 1.35 之后，横向能力从 1.02 g 涨到 1.19 g，
# 这个常量必须跟着涨 —— AI 的弯道限速公式直接用它算目标速度
# （v = safety × √(a_lat × r)）。不改的话 AI 会按旧能力限速，
# 在新能力下显得过于保守（弯速偏低），等于白改抓地。
@export var max_lateral_accel := 11.7   ## 最大横向加速度 m/s²（实测 1.19 g，含下压力）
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
var _prev_slip_signed := 0.0   ## 上一帧的车身侧滑角（度），用来算滑角变化率
var _wheelbase := 2.38    ## 轴距（米）：从轮子实际位置量出来的
var _wheels: Array[VehicleWheel3D] = []
var _wheel_visual: Array[MeshInstance3D] = []
var _wheel_attach: Array[Vector3] = []
var _dust: Array[GPUParticles3D] = []
var _prev_vel := Vector3.ZERO
var _impact_timer := 0.0
var tire_marks: TireMarks = null   ## 胎痕收集器（可空 = 不留痕）
var _lock_pose := false        ## 是否锁死位姿（倒计时期间；比赛结束时只抱死轮子，让车自然减速）
var _hold_pos := Vector3.ZERO
var _hold_basis := Basis()
var _stop_timer := 0.0         ## 车连续停住的时长（秒）：挂倒挡前要等它真的停稳


func _ready() -> void:
	# Jolt 的 linear_damp 节点值是「叠加」在项目默认 physics/3d/default_linear_damp 之上，
	# 不是覆盖 —— 节点写 0.0 时实际生效的仍是项目默认的 0.1，
	# 赛车会一直背着一份没预期的线性阻力（实测 F/(v·m) 恒为 0.100，极速被压在 25 m/s）。
	# project.godot 已把两个默认阻尼清零，这里给一个非零值就能精确控制。
	# 0.004 对应泥地滚动阻力：35 m/s 时约 0.004×35×900 ≈ 126 N ≈ 0.014·mg。
	linear_damp = rolling_damp
	var front_z := 0.0
	var rear_z := 0.0
	for c in get_children():
		if c is VehicleWheel3D:
			var w := c as VehicleWheel3D
			w.wheel_friction_slip = grip
			_wheels.append(w)
			# 记录原始悬挂挂点（引擎之后会改写节点自身的 transform）
			_wheel_attach.append(w.position)
			if w.use_as_steering:
				front_z = w.position.z
			else:
				rear_z = w.position.z
			for gc in w.get_children():
				if gc is MeshInstance3D:
					_wheel_visual.append(gc as MeshInstance3D)
					break
		elif c is GPUParticles3D:
			_dust.append(c as GPUParticles3D)
	# 轴距：前后轮挂点的 z 距离。用车模自己的轮位，不用写死的常数 ——
	# 各台车轴距不同，转向角按 1/v² 反推时轴距是除数，写死会让长车转向不足。
	_wheelbase = maxf(absf(front_z - rear_z), 1.0)


func _physics_process(delta: float) -> void:
	speed = linear_velocity.length()
	var sf := clampf(speed / 42.0, 0.0, 1.0)

	# 车身侧滑角：速度方向与车头方向的夹角（**带符号**：正 = 车头偏向速度方向的左侧）。
	# 胎噪强度、甩尾判定、手刹辅助都靠它 —— 普通过弯只有 0.3~3.8°，手刹甩尾能到 30° 以上。
	# 提前算：手刹的偏航辅助要用它来决定「还甩不甩得动」。
	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	var vflat := linear_velocity
	vflat.y = 0.0
	var slip_signed := 0.0
	if fwd.length_squared() > 0.01 and vflat.length() > 1.5:
		var f := fwd.normalized()
		var v := vflat.normalized()
		slip_signed = rad_to_deg(atan2(f.cross(v).y, f.dot(v)))
		slip_angle = absf(slip_signed)
	else:
		slip_angle = 0.0
	# 滑角变化率（度/秒）：手刹 PD 控制器的 D 项要用。
	#
	# 不能拿「总横摆角速度」当阻尼信号：普通过弯时车本来就在转（22 m/s 稳态约 28°/s），
	# 拿它做 D 项会把 P 项直接抵消掉 —— 手刹根本甩不起来（实测 14 m/s 滑角只有 2.6°）。
	# D 项要盯的是「滑角本身在不在快速变大」，那才是漂移发散的速度。
	var slip_rate := 0.0
	if delta > 0.0001:
		slip_rate = (slip_signed - _prev_slip_signed) / delta
	_prev_slip_signed = slip_signed

	# 转向角上限：**按轮胎横向能力反推**，而不是「固定角度 + 1/v² 衰减」。
	#
	# 稳态转弯里 δ = L·a_lat/v² —— 想让车能拐多急，只取决于这条弯要多少横向加速度。
	# 老做法是给一个固定的最大转角再按 1/v² 衰减，于是「满舵对应的横向加速度」
	# 成了跟速度无关的常数（0.42×8²/2.38 ≈ 11.3 m/s²），而轮胎只给 10.3 m/s² ——
	# 满舵时前轮**永远是饱和的**，实测欠转向比 1.11（想转 43 m 的弯实际跑出 48 m）。
	# 玩家感受到的就是「推头 / 转向不足」，跟打方向的力度无关。
	#
	# 现在反过来做：先算这条车的轮胎能给多少横向加速度（grip × g），再反推满舵需要
	# 多少转角，留 STEER_GEAR_FRACTION 的余量。满舵时车正好走在几何半径上，不推头。
	# 轮胎能力提高了，弯心速度自然上去（弯速 ∝ √(a_lat)）。
	var a_cap := grip * 9.8 * STEER_GEAR_FRACTION
	var v2 := maxf(speed * speed, 4.0)
	var angle_needed := atan(_wheelbase * a_cap / v2)
	var steer_max := minf(max_steer_angle, angle_needed)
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
	# 停稳计时：车连续「没有在往前开」的时长。挂倒挡前要等它真的停稳
	# （见 REVERSE_ENGAGE_DELAY）。
	#
	# 判据**只看前向速度**，不能掺进总速率 `speed`：
	# 车倒起来之后总速率会超过 1.5 m/s，一旦用它清零计时，
	# 倒挡就会反复挂上又掉（实测倒车极速被压到 1.6 m/s，只能在 1.5 附近来回荡）。
	if fwd_speed < REVERSE_ENGAGE_SPEED:
		_stop_timer += delta
	else:
		_stop_timer = 0.0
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
		elif _stop_timer >= REVERSE_ENGAGE_DELAY and not handbrake:
			# 倒挡：给驱动力，并且**不能同时踩刹车**（否则 45 N/轮 跟自己较劲）
			var rev := clampf(-fwd_speed / REVERSE_MAX_SPEED, 0.0, 1.0)
			force = brake_input * max_engine_force * REVERSE_FORCE_RATIO * (1.0 - rev)
			brake_force = 0.0
		else:
			# 车刚停下来（还没停稳 REVERSE_ENGAGE_DELAY 秒）或者正踩着手刹：
			# 继续当刹车用，**不要**突然变成倒车推力。
			#
			# 为什么：原来只要前向速度掉到 1.5 m/s 以下就立刻挂倒挡，
			# 于是「刹车转弯」减速到接近 0 的那一瞬间，刹车键会变成 3200 N 的倒车推力 ——
			# 车在弯里被顶回去、原地打转（实测停下后 20 帧内前向速度从 +0.14 变成 -1.80 m/s）。
			# 玩家看到的就是「刹车转弯时车自己翻过去了」。
			brake_force = brake_input * max_brake_force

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
			# 手刹：后轮抱死 + **失去侧向支撑**。
			# 老写法 handbrake_grip 默认 1.0 —— 跟正常抓地一模一样，后轮根本没松，
			# 所谓的「甩尾」全是靠一个恒定的假偏航力矩硬掰出来的：
			# 侧滑角冲到 47°、假横向 2.5 g（轮胎根本给不了），车直接横过来转圈。
			# 真正的手刹漂移 = 后轮抓地掉到远低于前轮 + 制动抱死 + 一点偏航辅助。
			w.wheel_friction_slip = handbrake_grip
			wb = maxf(brake_force, max_brake_force * handbrake_brake)
		else:
			w.wheel_friction_slip = grip
		w.brake = wb

	# 手刹甩尾。
	#
	# 目标：按手刹 + 打方向 → 车尾滑出去，车停在**可控的漂移角**上，
	# 而不是一路转到 180° 打转。三件事配合：
	#   1) 后轮失去侧向支撑（handbrake_grip < 1）：车尾才会真的滑出去。
	#      老写法 handbrake_grip 默认 1.0 = 跟正常抓地一样，后轮根本没松，
	#      所谓的甩尾全是恒定假力矩硬掰出来的（实测侧滑 47°、假横向 2.5 g）。
	#   2) 偏航辅助用 **PD 控制器**盯住目标滑角：不是「一直加力」，
	#      而是主动把滑角拉到目标值并稳住它（带阻尼项，不会来回摆）。
	#      只用 P 项的话车会冲过目标再荡回来；只用力矩的话就是老实现的老毛病。
	#   3) 超过目标角度要反向刹住：不然车已经横过来了还在继续转，玩家救不回来。
	#
	# 为什么必须 PD：满舵时前轮产生的偏航力矩约 1 万 N·m，
	# 单纯「甩过头给反向力矩」是按不住的（实测直接转到 180°）。
	# 要按住就得持续输出反向力矩，也就是 PD 里的 P 项在稳态时一直在干活。
	#
	# 侧滑角符号：车头比速度方向偏右（= 右漂）时 slip_signed 为正，
	# 所以「沿转向方向的漂移量」= slip_signed × 方向。
	if handbrake and grounded and speed > 5.0:
		var k := clampf((speed - 5.0) / 9.0, 0.0, 1.0)
		# 漂移方向：优先跟转向走；没有转向输入时沿当前漂移方向收敛。
		var dir := signf(steer)
		if absf(dir) < 0.01:
			dir = signf(slip_signed)
		if absf(dir) > 0.01:
			# 目标滑角随转向量变化：轻打方向小幅漂移，满舵才甩得开。
			# 下限 0.35：手刹 + 一点点方向也应该有反应。
			var tgt := HB_SLIP_TARGET * clampf(absf(steer), 0.35, 1.0)
			var eff := slip_signed * dir          ## 当前沿 dir 方向的漂移量（度）
			# 超过 90° 已经是打转而不是漂移了，角度折叠会让符号跳变，
			# 这里钳住，并让它全力往回刹。
			if absf(eff) > 90.0:
				eff = signf(eff) * 90.0
			var err := tgt - eff
			# PD：P 项拉向目标，D 项抑制过冲与摆动
			# D 项用滑角变化率（沿 dir 方向），不是总横摆角速度 —— 见 slip_rate 的说明
			var slip_rate_dir := slip_rate * dir
			# 力矩上限**分方向**：
			#   往目标甩（err ≥ 0）用小上限 —— 甩过头是玩家自己打方向打早了；
			#   往回收（err < 0）用大上限 + 更大的增益 —— 前轮持续产生 7~10 kN·m 的
			#   偏航力矩，2600 N·m 按不住它，实测滑角会一路冲到 37~47°（车直接打转）。
			#   设计目标是稳在 26°，回收权限不够就等于没有目标。
			var tq_dir: float
			var cap := HB_YAW_TORQUE_MAX
			if err >= 0.0:
				tq_dir = handbrake_kp * err - handbrake_kd * slip_rate_dir
			else:
				tq_dir = HB_KP_RECOVER * err - handbrake_kd * slip_rate_dir
				cap = HB_YAW_TORQUE_MAX_RECOVER
			# tq_dir > 0 = 想往 dir 方向多转；绕 +Y 的符号要乘 -dir（右转是负向）
			var tq := -dir * tq_dir * k
			apply_torque(Vector3.UP * clampf(tq, -cap, cap))

	# 速度越高下压力越大，抓地更稳
	if speed > 8.0:
		apply_central_force(Vector3.DOWN * speed * speed * 0.9)

	# 空气阻力：没有阻力的话车会无限加速，给一个自然极速
	if speed > 0.5:
		apply_central_force(-linear_velocity.normalized() * speed * speed * drag)

	# 空中姿态微调（明显下落时），便于翻车自救
	if linear_velocity.y < -1.5 and speed > 1.0:
		apply_torque(Vector3.UP * (-steer) * 3.0)

	# 车身侧滑角 slip_signed 在函数开头已经算好（手刹辅助要用）

	# 是否着地
	grounded = false
	for w in _wheels:
		if w.is_in_contact():
			grounded = true
			break

	# 防侧翻辅助：车被顶到侧面之后，角度越转越大，没有任何东西拦它。
	# 必须在着地信息之后算 —— 地面法线要用轮子的接触法线。
	_apply_roll_assist()

	# 撞击检测。
	# 水平方向的突然减速 = 真的撞上了东西（岩石 / 油桶 / 别的车）；
	# 垂直方向的大幅突变 = 硬着陆：同样按撞击算（放撞击音 + 抖镜头）。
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
	_update_tire_marks()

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


## 防侧翻辅助：把正在倒下去的车扶回来。
##
## 平地上翻不了（轮胎横向极限 1.19 g < 侧翻阈值 1.76 g），
## 但车一旦被顶到侧面（冲出路面冲上坡、一侧轮子陷进坑里），
## 侧滚角速度会一路涨到 70~235°/s 没人拦，最后侧翻 —— 玩家只能按 R 复位。
## 这里给一个绕车身纵轴的反向力矩，把「越转越狠」按住。
func _apply_roll_assist() -> void:
	if roll_assist <= 0.0:
		return
	var b := global_transform.basis
	var up := b.y
	var right := b.x
	# 地面法线：用着地轮子的接触法线求平均。
	# 不能拿世界方向当地面 —— 路面本身有横坡，赛道边的野地横坡能到 20%。
	var n := Vector3.UP
	var cnt := 0
	for w in _wheels:
		if not w.is_in_contact():
			continue
		var cn := w.get_contact_normal()
		if cn.length_squared() > 0.0001:
			n += cn
			cnt += 1
	if cnt > 0:
		n = (n / float(cnt)).normalized()
	# 侧倾角 = 车身相对**地面**的侧倾：车身倾角减去路面横坡。
	# 用车身右轴上的投影来量，纯俯仰不影响这个值（上下坡的车不会被误判）。
	var roll := asin(clampf(up.dot(right), -1.0, 1.0)) - asin(clampf(n.dot(right), -1.0, 1.0))
	# 侧滚角速度：绕车身纵轴的分量。正 = 往右倒（右边先离地）。
	var roll_rate := rad_to_deg(angular_velocity.dot(-b.z))
	# 两个阈值都过了才介入：正常行驶的侧倾只有 5~14°，
	# 辅助在正常驾驶里必须是完全不存在的（它只在「要翻了」的时候出手）。
	var over := absf(roll) - ROLL_LIMIT_DEG
	var over_rate := absf(roll_rate) - ROLL_RATE_LIMIT
	if over <= 0.0 and over_rate <= 0.0:
		return
	# 扶正力矩 = 角度项（把车扶平）+ 阻尼项（别让它冲过头）。
	#
	# 两项必须**分别按自己的符号**给：角度项是弹簧，速率项是阻尼。
	# 只按角度给一个力矩会来回荡（实测侧滚角速度从 +99°/s 荡到 -189°/s）。
	#
	# 符号约定（绕 +basis.z = 指向车尾 = 把右侧抬起 = 往左倒）：
	#   roll > 0（往右倒）→ 往左扶 → 绕 +basis.z 的正向力矩 → 取 +signf(roll)
	#   roll_rate > 0（正在往右倒）→ 阻尼它 → 同样往左扶 → 取 +signf(roll_rate)
	var tq := 0.0
	if over > 0.0:
		tq += signf(roll) * over * ROLL_TORQUE_PER_DEG
	if over_rate > 0.0:
		tq += signf(roll_rate) * over_rate * ROLL_TORQUE_PER_RATE
	tq = clampf(tq, -ROLL_TORQUE_MAX, ROLL_TORQUE_MAX) * roll_assist
	# 绕 +basis.z 的正向旋转把右侧抬起，正是把车扶回来需要的方向。
	apply_torque(b.z * tq)


## 触发一次撞击（供音效与镜头震动使用），带冷却，避免连续帧重复触发
func _emit_impact(strength: float) -> void:
	if strength <= 0.02 or _impact_timer > 0.0:
		return
	_impact_timer = IMPACT_COOLDOWN
	impact.emit(strength)


## 留胎痕：车轮在**横向**滑出去的时候才留。
##
## 判据用「速度在车体右向上的分量」：
##   车头指向与行进方向一致 → 分量接近 0 → 正常跑，不留痕
##   车头指向和行进方向差得多 → 分量大 → 正在甩尾，留痕
##
## 留痕的位置用**轮子的真实接触点**（不是轮心），
## 这样上下坡时痕会贴在坡面上而不是浮空。
func _update_tire_marks() -> void:
	if tire_marks == null:
		return
	var vel := linear_velocity
	var vh := Vector3(vel.x, 0.0, vel.z)
	var speed_h := vh.length()
	if speed_h < 1.2:
		return
	var travel := vh / speed_h
	# 横向滑移速度（车体右向量上的速度分量）
	var lateral := absf(vel.dot(global_transform.basis.x))
	var strength := clampf((lateral - 1.2) / 6.0, 0.0, 1.0)
	if strength <= 0.02:
		return
	for i in _wheels.size():
		var w := _wheels[i]
		if not w.is_in_contact():
			continue
		var n := w.get_contact_normal()
		if n.length_squared() < 0.0001:
			n = Vector3.UP
		tire_marks.emit(w.get_contact_point(), n, travel, strength)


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
## 相机坐进车厢后，车身会挡住大半个视野 —— 第一人称视角要把车身整个藏起来，
## 才是干净的驾驶视野（真实车模有内饰，但相机在车头，藏掉更清爽）。
## 轮子的外观网格也一起藏：车内视角贴着前轮，能看到一大坨黑色轮拱。
##
## 车身挂在 "Body" 容器节点下（外部车模有几十个网格零件），
## 所以是遍历容器里的可见实例，而不是直接改一个 MeshInstance3D。
func set_body_visible(v: bool) -> void:
	var body := get_node_or_null("Body")
	if body is VisualInstance3D:
		(body as VisualInstance3D).visible = v
	elif body != null:
		for c in body.get_children():
			if c is VisualInstance3D:
				(c as VisualInstance3D).visible = v
	for c in get_children():
		if c is VehicleWheel3D:
			for gc in c.get_children():
				if gc is MeshInstance3D:
					(gc as MeshInstance3D).visible = v


## 车身当前是不是看得见的（门禁用来核对第一人称视角确实藏了车身）
func is_body_visible() -> bool:
	var body := get_node_or_null("Body")
	if body is VisualInstance3D:
		return (body as VisualInstance3D).visible
	if body != null:
		for c in body.get_children():
			if c is VisualInstance3D:
				return (c as VisualInstance3D).visible
	return true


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
	# 停稳计时也要清：倒计时期间车一直是被锁住的（停着），
	# 不清的话 GO! 之后一脚刹车就立刻挂上倒挡。
	_stop_timer = 0.0


## 复位到指定位置与完整姿态
func reset_to_basis(pos: Vector3, basis: Basis) -> void:
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	global_transform = Transform3D(basis, pos)
	_steer_cur = 0.0
	# 滑角变化率要重新起算：复位后上一帧的滑角是旧的，
	# 不清的话手刹 PD 的 D 项会在复位后第一帧吃到巨大的假变化率。
	_prev_slip_signed = 0.0
	# 停稳计时也要清：复位后车是停着的，不清的话复位后的第一帧就挂上倒挡。
	_stop_timer = 0.0


## 是否翻车（用于自动救援提示）
func is_flipped() -> bool:
	var up := global_transform.basis.y
	return up.dot(Vector3.UP) < 0.2
