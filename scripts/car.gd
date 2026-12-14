extends Vehicle
class_name RallyCar
## 车辆：**物理全部交给 GEVP**（addons/gevp/，Godot Easy Vehicle Physics）。
##
## 这里只放**玩法层**的东西，物理一行都不自己写：
##   · 驻车（倒计时锁车 / 比赛结束锁车）
##   · 复位与放置（出生、复位到检查点、AI 救援）
##   · 扬尘、胎痕、撞击检测、第一人称视角藏车身
##   · AI 限速要用的车辆能力常量（实测值，见 tools/bench_handling.gd）
##
## 驾驶输入**直接写 GEVP 的原生输入量**，中间没有适配层：
##   throttle_input / brake_input / steering_input / handbrake_input
##
## 方向约定：**steering_input > 0 = 左转**（与 GEVP 自带控制器一致）。
## 玩家输入统一走 read_player_input()，它额外处理了倒挡时的按键互换。

signal impact(strength: float)   ## 碰撞强度 0~1（撞障碍物 / 硬着陆），用于音效与镜头震动

## 参赛车的分组名：AI 的前车避让靠它找到场上的所有车。
const GROUP_RACE_CARS := "race_cars"

## ── 车体原点的位置 ──
##
## 车体原点**就在地面上**（= 轮胎接地点所在的高度，= 车模坐标系的 y=0）。
##
## 旧车（手工建模 + VehicleBody3D）时代这里有个 9 cm 的下沉量（REST_SAG），
## 换 FBX 车模 + GEVP 之后没跟着改 —— 车模的地面在 y=0
## （CarModel._normalize 把轮子接地点对齐到 y=0），车体原点却还压在地皮下 9 cm：
##   · 车身比设计低 9 cm → 车身下半截埋进地里
##   · 轮子按「原 + 半径 + 悬挂压缩量」摆 → 轮心比车模的轮眉高 9 cm
##     → 轮胎顶部戳进轮眉（就是「轮子穿模到车身」那个现象）
##
## 改回原点贴地**不动操控**：悬挂支点的世界位置 = 原点世界位置 + 支点局部位置，
## 两边各偏 9 cm 正好抵消，质心高度前后一样（实测 0.1775 m）。

## 路面类型。整张图只有一种路面（泥土），字典里第一个键就是默认路面。
const SURFACE_DIRT := "Dirt"
## 泥土路面的基准摩擦系数。grip 是它的**倍率**。
const DIRT_FRICTION := 2.4

## 柏油相对泥土的抓地倍率。
##
## 1.25 的来历：泥土 2.4 → 柏油 3.0，正好是 GEVP 自带字典里 "Road" 的值；
## 拟真调教（base_friction 1.4）→ 柏油 1.75，仍然比街机调教滑，
## 不会因为铺了柏油就把拟真车的调性抹平。
const ASPHALT_FRICTION_RATIO := 1.25

## 实际生效的泥土基准摩擦。
##
## 默认就是 DIRT_FRICTION；引擎调教可以改它（simcade 预设用的是上游的 1.4，
## 比本项目的 2.4 滑得多）。grip 仍然是在这个基准上的**倍率**，
## 所以难度档换胎（grip）与换调教（base_friction）是两件独立的事。
var base_friction := DIRT_FRICTION

## 赛道：用来查「这里是柏油还是土路」。
## 为空（门禁里单独造的车）→ 永远是土路，也就是改之前的行为。
var track_path: TrackPath = null

const DUST_SPEED_THRESHOLD := 5.0
const IMPACT_COOLDOWN := 0.22  ## 两次撞击音效的最小间隔（秒）
const IMPACT_H_SPEED := 6.0    ## 单帧水平速度突变量超过此值(m/s)才判定为撞上障碍
const IMPACT_H_FULL := 12.0    ## 单帧水平速度突变量达到此值即为满强度
const IMPACT_V_SPEED := 6.0    ## 落地前垂直速度超过此值(m/s)才判定为硬着陆

## 轮胎摩擦倍率：1.0 = 泥土基准（coefficient_of_friction 2.4）。
## 难度档靠它给对手换更好的轮胎（见 GameDifficulty.ai_grip）。
const DEFAULT_GRIP := 1.0

## ── 方向盘的视觉表现 ──
##
## ## 为什么不跟前轮 1:1 走
##
## 原来方向盘的视觉转角 = 前轮转角归一化 × 150°，
## 也就是「打死方向时方向盘转 150°」。
## 实测这个太快了：前轮只是轻轻一打，方向盘就唰地甩过去，
## 看着不像人在打方向，像方向盘自己抽了一下。
##
## 真车的方向盘转过的角度**远大于**前轮（打死要转两圈以上），
## 但那是真车的方向盘；这里的车厢窄、方向盘在画面里偏下，
## 转太多会有一圈扫出画面。所以给个**减速比**：
## 打死方向时方向盘转 150° × 0.45 ≈ 67° —— 明显比前轮慢，
## 看着才像「在打方向」。
const STEER_VISUAL_GAIN := 0.45
##
## ## 再加一点阻尼
##
## 光有减速比还是「一打就到位」。真人转方向盘是**渐进**的，
## 所以方向盘每帧朝目标角靠近一点点（时间常数 1/8 s ≈ 0.12 s，
## 大约 0.4 s 走完 95%）。回正的时候也一样慢慢回。
const STEER_VISUAL_DAMP := 8.0

# --- 车辆物理能力（全部由 tools/bench_handling.gd 实测得到，AI 限速要用）---
# 注意：grip 变了横向能力就得跟着变 —— AI 的弯道限速公式直接用它算目标速度
# （v = safety × √(a_lat × r)）。不改的话 AI 会按旧能力限速，
# 在新能力下显得过于保守（弯速偏低），等于白改抓地。
@export var max_lateral_accel := 16.0   ## 最大横向加速度 m/s²（实测 1.63 g）
@export var max_brake_decel := 10.0     ## 最大制动减速度 m/s²（AI 的刹车封顶 0.7，取七成）
@export var max_accel := 7.4            ## 最大加速度 m/s²（实测峰值）
@export var top_speed := 47.0           ## 极速 m/s（实测 170 km/h）

var is_player := false
var auto_park := false        ## 停稳后自动锁住位姿（比赛结束用：自然滑行，停下后不再往坡下滑）
var tire_marks: TireMarks = null   ## 胎痕收集器（可空 = 不留痕）

var slip_angle := 0.0     ## 车身侧滑角（度）：速度方向与车头方向的夹角，胎噪强度靠它
var grounded := false     ## 是否有轮胎着地（决定砂砾滚动音是否响）

var _grip := DEFAULT_GRIP
var _parked := false
var _dust: Array[GPUParticles3D] = []
var _prev_vel := Vector3.ZERO
var _impact_timer := 0.0
var _dirt_cof := DIRT_FRICTION        ## 生效的土路摩擦系数
var _asphalt_cof := DIRT_FRICTION * ASPHALT_FRICTION_RATIO   ## 生效的柏油摩擦系数

## 驾驶座视线的机位（**车身局部坐标**：x = 右，y = 上，z = 后；车头 -Z）。
##
## 由 CarFactory 从车模带进来（见 CarModel.DRIVER_EYE）。
## 每台车的座舱位置不一样（911 中置、座舱最靠后），所以这个值是**逐车**的，
## 相机不能自己猜 —— 猜错了就是坐在方向盘前面或者车顶上面。
## 零向量 = 没登记过，相机那边退回默认值。
var driver_eye := Vector3.ZERO

## 方向盘（视觉）：跟着前轮的实际转角转。
##
## 由 CarFactory 从车模带进来（见 CarModel.STEERING_WHEEL）：
## 三个车模的方向盘节点名、倾角都不一样，转轴只能逐车登记，
## 装的时候就把轴和枢轴一起带过来。
## 每帧在 _physics_process 里按 GEVP 的 true_steering_amount 更新。
## 为 null = 这台车没登记方向盘（车模里没认出来）。
var steering_wheel: SteeringWheelVisual = null

## 驾驶员（视觉）：坐在驾驶位上，手握着方向盘（见 DriverRig）。
## 每帧跟着方向盘的转角走 —— 手会跟着轮圈转。
## 为 null = 这台车没配驾驶员。
var driver: DriverRig = null

## 方向盘当前的（平滑后的）视觉转角（弧度，正 = 左转）。
## 这是**阻尼累加**出来的值，不是前轮转角直接换算的 —— 见 _steer_visual_smooth。
var _steer_visual := 0.0


## 轮胎摩擦倍率（1.0 = 泥土基准）。难度档靠它换轮胎。
var grip: float:
	get:
		return _grip
	set(v):
		_grip = maxf(0.05, v)
		_apply_grip()


func _ready() -> void:
	# GEVP 先跑：算弹簧刚度、质心、初始化四个轮子。
	super._ready()
	for c in get_children():
		if c is GPUParticles3D:
			_dust.append(c as GPUParticles3D)
	_apply_grip()
	_sync_wheel_state()


## 把轮子的「上一帧状态」同步到当前位置。
##
## GEVP 的轮子用**位置差分**算自己的局部速度：
##   local_velocity = (global_position - previous_global_position) / delta
## 传送（复位 / 重新放置）之后这个差值是几十米，
## 除以一帧的 1/120 秒 → 几千 m/s 的**假速度** →
## 刷子轮胎模型按这个假速度算出上百万牛的力 → **车被直接弹飞**
## （实测复位后第一帧就被弹到 37 m/s，轮子转速 -9753 rad/s）。
##
## 所以每次传送之后都要把轮子的差分基准、转速、悬挂压缩量一起同步。
func _sync_wheel_state() -> void:
	var in_tree := is_inside_tree()
	for w in wheel_array:
		w.spin = 0.0
		w.local_velocity = Vector3.ZERO
		w.previous_velocity = Vector3.ZERO
		var wp := (global_transform * w.position) if in_tree else (global_position + w.position)
		w.previous_global_position = wp
		# 悬挂压缩量（毫米）：同步成当前值，避免复位后出现假的阻尼尖峰
		w.previous_compression = (w.spring_length - w.spring_current_length) * 1000.0
		# 未夹紧的悬挂长度：悬挂速度要用它差分，同样要同步，
		# 否则复位后第一帧的「速度」是几十米 → 假阻尼力把车弹飞。
		w.previous_raw_length = w.spring_current_length


func _physics_process(delta: float) -> void:
	# 路面摩擦先更新：**必须在 super 之前**。
	# GEVP 算轮胎力的时候直接读 wheel.current_cof，
	# 放到 super 之后就是晚一帧才生效（而且会跟 GEVP 自己的路面判定打架）。
	_update_surface_grip()

	# GEVP 的物理先算完，玩法层再读它的状态。
	super._physics_process(delta)

	# 方向盘：跟着前轮的实际转角转，但**比前轮慢**（减速比 + 阻尼）。
	#
	# 放在 super **之后** —— true_steering_amount 是 GEVP 在 super 里更新的，
	# 放在前面读到的是上一帧的值，方向盘会慢半拍。
	if steering_wheel != null:
		_steer_visual = _steer_visual_smooth(_steer_visual,
			_steering_visual_angle(), delta)
		steering_wheel.set_angle(_steer_visual)
		# 驾驶员的手跟着方向盘走（手在轮圈上，方向盘转手就转）
		if driver != null:
			driver.set_steer(_steer_visual)

	# 车身侧滑角：车体坐标系里速度方向与车头方向的夹角。
	#
	# GEVP 的 local_velocity 是**车体坐标**下的速度（前进方向是 -Z），
	# 所以横向分量取 x、前向分量取 -z。
	if speed > 1.0:
		slip_angle = absf(rad_to_deg(atan2(local_velocity.x, -local_velocity.z)))
	else:
		slip_angle = 0.0

	# 是否着地
	grounded = false
	for w in wheel_array:
		if w.is_colliding():
			grounded = true
			break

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

	# 胎痕
	_update_tire_marks()

	# 停稳后自动锁住位姿：比赛结束时用这个 —— 车先自然滑行减速，停下就不再动。
	#
	# 判据用**物理速度**（linear_velocity）而不是 GEVP 的 speed：
	# GEVP 的 speed 是位置差分平滑出来的，车被外部清零速度之后还要好几帧才降下来，
	# 这几帧里车已经顺着坡开始滚了 → 永远等不到「停稳」→ 比赛结束时车溜坡。
	if auto_park and not _parked and linear_velocity.length() < 0.6:
		park()


## 方向盘的**目标**视觉转角（弧度，正 = 左转）。
##
## 用**前轮实际转角**（true_steering_amount），不用原始输入：
##   GEVP 会按车速放慢转向速度，打滑时还会把方向收一点，
##   前轮真的转了多少方向盘就该转多少 —— 两边对不上最假。
##
## 按 max_steering_angle 归一化再乘视觉最大角：
##   三套调教的 max_steering_angle 差很多（街机 0.698 rad / 漂移 1.2 / 拟真 0.698），
##   不归一化的话同一个「打死」在不同调教下方向盘转的量差快一倍。
##
## 最后乘 STEER_VISUAL_GAIN：**方向盘比前轮转得慢**（见常量区的说明）。
func _steering_visual_angle() -> float:
	var max_a := maxf(max_steering_angle, 0.05)
	return clampf(true_steering_amount / max_a, -1.0, 1.0) \
		* SteeringWheelVisual.MAX_ANGLE * STEER_VISUAL_GAIN


## 方向盘当前转角朝目标角靠近（阻尼）。
##
## 用指数收敛（1 - e^(-k·dt)）而不是固定步长 lerp：
## 帧率变了收敛速度不变，60 fps 和 144 fps 看起来一样。
func _steer_visual_smooth(cur: float, target: float, delta: float) -> float:
	var k := 1.0 - exp(-STEER_VISUAL_DAMP * delta)
	return cur + (target - cur) * k


## 读玩家输入 → 写 GEVP 原生输入量。
##
## 倒挡时的按键互换：GEVP 的自动变速箱在「几乎停住 + 刹车踩到底」时挂上倒挡，
## 挂上之后油门和刹车的含义要反过来 —— 踩「刹车键」是倒车，踩「油门键」是刹车。
## （GEVP 自带的控制器 vehicle_controllergd.gd 就是这么干的。）
func read_player_input() -> void:
	var thr := Input.get_action_strength("throttle")
	var brk := Input.get_action_strength("brake")
	if current_gear == -1:
		var t := thr
		thr = brk
		brk = t
	throttle_input = thr
	brake_input = brk
	# steering_input > 0 = 左转
	steering_input = Input.get_action_strength("steer_left") - Input.get_action_strength("steer_right")
	handbrake_input = 1.0 if Input.is_action_pressed("handbrake") else 0.0


## 把摩擦倍率落到 GEVP 的路面字典上。
##
## GEVP 在初始化时把字典**复制**给四个轮子，所以改了车的字典还不够，
## 轮子那份也要一起改 —— 否则换胎之后实际抓地没变。
func _apply_grip() -> void:
	var scaled := base_friction * _grip
	_dirt_cof = scaled
	_asphalt_cof = scaled * ASPHALT_FRICTION_RATIO
	coefficient_of_friction = {SURFACE_DIRT: scaled}
	for w in wheel_array:
		w.coefficient_of_friction = coefficient_of_friction
		w.current_cof = scaled


## 按轮胎接触点的路面权重，插值每个轮子的摩擦系数。
##
## 为什么不能靠 GEVP 自带的路面切换：
##   GEVP 认路面只有一种方式 —— 轮子射线命中的碰撞体节点上挂了哪个 group
##   （见 addons/gevp/scripts/wheel.gd）。Terrain3D 的碰撞体没有 group，
##   所以路面类型永远是默认值，全场一个摩擦系数。
##   给路面 ribbon 加碰撞体倒是能触发原生切换，但车就得骑在 ribbon 上
##   （比地形高 2 cm，过边界有台阶），还得防 trimesh 碰撞面压在高度场上抖。
##
## 所以自己按赛道几何查：TrackPath.surface_weight_at() 返回接触点处的「在路面上」权重
## （路面内 = 柏油，路面外 = 野地），按权重在野地摩擦和柏油摩擦之间插值。
## 查出来的边界跟路面着色器用的是**同一条**（路面半宽 4 m），
## 所以「看着是柏油的地方」和「踩着是柏油的地方」严格一致。
##
## 只改 current_cof（摩擦上限），**不动轮胎刚度**：
##   GEVP 的 tire_stiffnesses 里 "Road" 是 10.0、"Dirt" 是 0.5，差 16 倍；
##   一起换的话，过边界那一下车会突然变得神经质（转向变贼、一点就飘）。
##   而且现在的现状本来就是 "Road" 刚度 + "Dirt" 摩擦（默认值取的是第一个键），
##   所以刚度不动 = 手感不变，只有摩擦上限变。
func _update_surface_grip() -> void:
	if track_path == null:
		# 没有赛道可查 → 全场土路。
		# ⚠️ 这里必须**显式写回**土路摩擦，不能直接 return：
		#   轮子的 current_cof 是上一帧留下的值，early return 会把它留住，
		#   于是「上一帧在柏油上」的车切到土路后还带着柏油摩擦。
		for w in wheel_array:
			w.current_cof = _dirt_cof
		return
	for w in wheel_array:
		var wp := w.global_position
		var weight := track_path.surface_weight_at(wp.x, wp.z)
		w.current_cof = lerpf(_dirt_cof, _asphalt_cof, weight)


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
## 留痕的位置用**轮子的真实接触点**（GEVP 的 last_collision_point），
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
	for w in wheel_array:
		if not w.is_colliding():
			continue
		var n := w.last_collision_normal
		if n.length_squared() < 0.0001:
			n = Vector3.UP
		tire_marks.emit(w.last_collision_point, n, travel, strength)


## 开 / 关车灯（夜间档用）。
##
## 车灯是 CarFactory 建的一对聚光灯，默认关着 —— 白天开着纯属浪费。
## 挂在车根节点下而**不是** "Body" 里面：第一人称视角会把 Body 整个藏掉，
## 灯跟着藏了就等于车里没灯。
func set_headlights(on: bool) -> void:
	var hl := get_node_or_null("Headlights")
	if hl == null:
		return
	for c in hl.get_children():
		if c is Light3D:
			(c as Light3D).visible = on


## 车灯现在是开着的吗（手动切灯要用：亮着就关、灭着就开）
func headlights_on() -> bool:
	var hl := get_node_or_null("Headlights")
	if hl == null:
		return false
	for c in hl.get_children():
		if c is Light3D and (c as Light3D).visible:
			return true
	return false


## 显示 / 隐藏车身网格（第一人称视角用）。
##
## 相机坐进车厢后，车身会挡住大半个视野 —— 第一人称视角要把车身整个藏起来，
## 才是干净的驾驶视野。轮子也一起藏：车内视角贴着前轮，能看到一大坨黑色轮拱。
##
## 车身挂在 "Body" 容器节点下（外部车模有几十个网格零件），
## 轮子网格在 GEVP 的 wheel_node 下面 —— 两处都要藏。
func set_body_visible(v: bool) -> void:
	var body := get_node_or_null("Body")
	if body is VisualInstance3D:
		(body as VisualInstance3D).visible = v
	elif body != null:
		for c in body.get_children():
			if c is VisualInstance3D:
				(c as VisualInstance3D).visible = v
	# 方向盘在 Body 容器里，但它自己是个容器节点（不是 VisualInstance3D），
	# 所以上面那圈遍历藏不到它，得单独说一声。
	if steering_wheel != null:
		steering_wheel.set_parts_visible(v)
	# 驾驶员同理：他在 Body 容器里，但人是个容器节点。
	if driver != null:
		driver.set_parts_visible(v)
	for w in wheel_array:
		if w.wheel_node == null:
			continue
		for gc in w.wheel_node.get_children():
			if gc is MeshInstance3D:
				(gc as MeshInstance3D).visible = v


## 显示 / 隐藏驾驶员（跟「藏车身」是两回事）。
##
## 驾驶座视角要单独藏人：镜头就在驾驶员的眼睛位置，
## 看到的「自己的手」是贴在镜头前的一小块网格 ——
## 手握轮圈的姿态很难调到既不穿模又不挡视线，
## 而且第一人称视角本来也看不见自己的身体。
## 车外视角（追车 / 车外环绕）里人照常显示。
func set_driver_visible(v: bool) -> void:
	if driver != null:
		driver.set_view_visible(v)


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


## 4 个轮子在**车体局部坐标**下的落点（x=右，z=后）。
##
## 用来拟合地面：把车身放到模型真实路面上时，
## 要按轮子实际落在哪儿去采样路面的高度，
## 不能写死 ±0.8 / ±1.2 m —— 换车模轮距轴距都变了。
##
## ⚠️ 不能用 wheel_array：那是 GEVP 在 _ready() 里填的，
##    车还没进树的时候是空的（出生放置正好发生在进树之前）。
func wheel_footprint() -> Array[Vector2]:
	var out: Array[Vector2] = []
	for c in get_children():
		if c is Wheel:
			var w := c as Wheel
			out.append(Vector2(w.position.x, w.position.z))
	return out


## 放到指定地面高度上（出生/复位时用，避免悬着落下把行程压死）
##
## ground_normal 是该点的地面法线，用来把车身的俯仰/侧倾对齐路面坡度。
## 这一步不能省：车若被**水平**放在斜坡上，下坡侧的后轮会埋进地面，
## 悬挂射线从地面内部发射 → 轮子接触退化 → 传不出驱动力，
## 表现是「满油门、车也着地、速度恒为 0」，AI 判定卡死后反复复位。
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
	# 沿地面法线方向摆：车体原点就在地面上（车模坐标系 y=0 = 轮胎接地点）
	var pos := Vector3(xz.x, ground_y, xz.z)
	reset_to_basis(pos, Basis(x_axis, up, z_axis))


## 复位到指定位置与朝向
func reset_to(pos: Vector3, yaw: float) -> void:
	reset_to_basis(pos, Basis(Vector3.UP, yaw))


## 复位到指定位置与完整姿态
func reset_to_basis(pos: Vector3, basis_m: Basis) -> void:
	_parked = false
	freeze = false
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	global_transform = Transform3D(basis_m, pos)
	# GEVP 的状态也要一起清 —— 否则复位后第一帧就是一团脏数据：
	#   · 速度是从「上一帧位置」差分出来的，瞬移一下会算出几百 m/s 的假速度
	#   · 挡位还挂在倒挡上、车轮转速还是复位前的
	#   · 转向量带着复位前的角度
	previous_global_position = pos
	current_gear = 0
	requested_gear = 0
	motor_rpm = idle_rpm
	steering_amount = 0.0
	true_steering_amount = 0.0
	throttle_amount = 0.0
	brake_amount = 0.0
	throttle_input = 0.0
	brake_input = 0.0
	steering_input = 0.0
	handbrake_input = 0.0
	# 方向盘也要归零 —— 不然复位之后方向盘还歪着，
	# 直到下一帧物理跑起来才自己转回去（那一帧的画面是错的）。
	#
	# 平滑后的那个角度也要一起清 —— 它是阻尼累加出来的，
	# 不清的话复位后会从旧角度慢慢滑回中间，看着像方向盘自己转了一下。
	_steer_visual = 0.0
	if steering_wheel != null:
		steering_wheel.set_angle(0.0)
	_sync_wheel_state()


## 驻车：把车锁在当前姿态，倒计时 / 比赛结束时原地不动。
##
## 为什么不能只靠刹车：
##   起跑点在 9.9% 的上坡上，重力沿坡分量约 878 N，
##   轮胎摩擦在低速下根本锁不住，车会顺着坡往回溜。
##   所以倒计时期间直接用刚体的运动学冻结（FREEZE_MODE_KINEMATIC）：
##   车原地不动，但别的车还能撞上它（动态体撞动态体）。
func park() -> void:
	_parked = true
	freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	freeze = true
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO


## 解除驻车（倒计时结束 → GO!）
func unpark() -> void:
	_parked = false
	freeze = false
	# 停稳计时也要清：倒计时期间车一直是被锁住的（停着），
	# 不清的话 GO! 之后一脚刹车就立刻挂上倒挡。
	motor_rpm = idle_rpm


## 车现在是不是驻车状态
func is_parked() -> bool:
	return _parked


## 是否翻车（用于自动救援提示）
func is_flipped() -> bool:
	var up := global_transform.basis.y
	return up.dot(Vector3.UP) < 0.2
