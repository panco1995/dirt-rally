extends Camera3D
class_name CameraRig
## 跟随相机：多视角可切换（跟别的赛车游戏一样，按键循环）。
##
## 视角表在 VIEWS 里，每个视角有自己的机位参数和 **固定** FOV。
##
## ⚠️ FOV 不再随速度变。早先版本是 66°→82° 跟着速度线性涨，
## 高速时整个画面被拉宽，看着像镜头在抖 —— 实际是 FOV 在动，
## 而且和「速度越高视野越宽」的直觉相反（真实赛车 FOV 通常是固定的，
## 速度感靠的是贴地机位和震动，不是拉宽画面）。
## 相机方向也不再混入速度方向：漂移时镜头跟着甩，看着晕。
##
## ⚠️ 机位到车的**距离也必须恒定**，理由同上，而且更明显：
##   早先的 follow 机位是在**世界坐标**里平滑机位
##   （_base_pos.lerp(want_pos, 1 - exp(-6.5·dt))）。
##   直线加速时 want_pos 以车速往前跑，_base_pos 追不上，
##   稳态滞后 = 车速 × 时间常数 = v / 6.5 米：
##     15.6 m/s 时水平距离 5.80 → 8.24 m
##     47 m/s（GEVP 极速）时是 14.5 m，车在画面里小了一半 ——
##     看着像「镜头自己往后跑」，其实是滞后。
##   现在改成：**平滑方向、用车当前的位置重建机位**。
##   方向有滞后 → 转向时镜头还是会甩到车后面；距离恒定 → 跟速度无关。
##   判据钉在 tools/test_camera.gd 里（距离必须等于视角表写的值）。
##
## 四种机位类型（kind）：
##   follow   跟在车后：平滑方向、用车的当前位置重建机位，镜头不跟车的侧倾
##   attached 刚性挂在车上：车头 / 车内，连侧倾俯仰一起跟着
##   cockpit  坐在驾驶座上：机位逐车不同（见 CarModel.DRIVER_EYE），随车身侧倾
##   offset   相对车的固定偏移：侧视 / 俯视，用于观察

## 视角定义。改这里就等于加一个视角，不用改别的代码。
##
## 现在四个：
##   close  近身追尾：贴着车尾，追弯道用
##   far    远景追尾：拉远 + 抬高，看得见前面更远的路（参考 GTA5 的第二档追尾）
##   hood   引擎盖：看不见自己的车
##   cockpit 驾驶座：能看见方向盘和内饰（车模都带内饰，车窗又是半透明的，
##                   所以驾驶座视角现在有东西可看）
## offset 是**车身局部坐标**（x = 右，y = 上，z = 后；车头朝 -Z）。
## hide_body：第一人称视角要把自己车的车身藏起来 ——
##   引擎盖视角不看内饰，藏掉车身 = 干净的视野。
##   驾驶座视角反过来：车身**要留着**，不然连方向盘都没有。
const VIEWS := [
	{
		"id": "close", "name": "view.close", "kind": "follow",
		"distance": 4.6, "height": 2.1, "look_ahead": 6.0, "fov": 70.0, "shake": true,
		"hide_body": false,
		# 鼠标左右 = 绕着车身转（轨道式），不是原地扭头
		"look": "orbit",
	},
	{
		# 远景追尾（GTA5 的第二档追尾）。
		# 远档不只是「拉远」：机位同时**抬高**，俯角从近身档的 5.1° 变成 8.9°，
		# 于是画面下缘能看到车头附近的路面，上半屏留给远处的弯 —— 高速时
		# 能提前看见下一个弯才是远档的意义。
		# FOV 跟近身档一样（70°）：远档的视野变化应该来自机位，不是来自镜头。
		"id": "far", "name": "view.far", "kind": "follow",
		"distance": 7.2, "height": 3.3, "look_ahead": 6.5, "fov": 70.0, "shake": true,
		"hide_body": false,
		# 跟近身档一样：绕着车身转
		"look": "orbit",
	},
	{
		"id": "hood", "name": "view.hood", "kind": "attached",
		"offset": Vector3(0.0, 0.88, -1.45), "fov": 72.0, "shake": true, "hide_body": true,
		# 引擎盖：鼠标**完全不管用** —— 视角钉死在车头正前方。
		# 引擎盖的意义就是「透过车头看路」，一个不动的取景框；
		# 给它自由视角反而让人找不到车头朝哪。
		"look": "fixed",
	},
	{
		# 驾驶座：机位逐车不同，在 RallyCar.driver_eye 上（由车模带进来）。
		# pitch_down 6.5°：视线往下压 —— 驾驶员看的是路面，不是地平线。
		# 压 6.5 而不是 4，是为了让前方路面占更多画面（地平线抬到画面上方 1/4 处）。
		#
		# FOV 64（不是别的视角用的 70/72）：**驾驶座视角的视野必须比别的窄**。
		# 这三个车模的驾驶员侧窗**没有上窗框**（车顶侧围、顶棚内饰都没建模），
		# 视野一宽，画面左上角就越过车顶边看出去，直接看到外面的山和路 ——
		# 看着像车身缺了一块。收到 64°（水平约 98°）之后 A 柱把那个角填住了，
		# 方向盘也还在画面里。实测 74° 时那个角有一大片敞口，64° 只剩一条窄缝。
		"id": "cockpit", "name": "view.cockpit", "kind": "cockpit",
		"fov": 64.0, "shake": true, "hide_body": false, "pitch_down": 6.5,
		# 驾驶座：原地左右转头（±90°），不能上下
		"look": "yaw_only",
	},
]

## 切换视角时的过渡时长（秒）。硬切太生硬，从追尾甩到车头有个滑的过程。
const BLEND_TIME := 0.32

## 车没登记驾驶座机位时的兜底值（见 CarModel.DRIVER_EYE_DEFAULT）。
const DRIVER_EYE_DEFAULT := Vector3(-0.32, 0.93, -0.13)

# ---------------------------------------------------------------- 鼠标视角
#
## 玩法跟 GTA / 其他赛车游戏一样：鼠标往哪边动，镜头就往哪边看。
##
## ⚠️ 但**视角分三种鼠标行为**（视角表里每个视角有一个 `look` 字段决定）：
##
##   orbit   车外（close / far）：横向 = 镜头**绕着车身转**（轨道式），不是原地扭头。
##     原地扭头看着像「只有头在动，身子没动」；赛车时想看侧面弯道，
##     想要的其实是镜头真的绕到车身侧面去 —— 绕过去之后，
##     画面里能同时看到车侧面和侧面的路，这才是绕车看车的意义。
##
##   yaw_only 驾驶座：横向 = 原地左右转头，最多 ±90°（正左 / 正右）。
##     驾驶座是坐在座位上的：左右扭头看侧后方是驾驶员的常态。
##
##   fixed   引擎盖：鼠标**完全不管用**，视角钉死在车头正前方。
##     引擎盖视角就是「透过车头看路」，一动不动的取景框；
##     给它自由视角反而会让人找不到车头在哪。
##
## ⚠️ **所有视角都不能上下转**（纵向鼠标位移一律丢弃）。
##   车外：抬头低头会把画面掀到天上或埋进地里，赛道上没法判断车头朝向。
##   车内：抬头低头会穿出车顶 / 挡风玻璃。
##   驾驶员本来也是左右扭头看侧后方，不是上下点头。
##
## 符号跟 Godot 官方 3D 教程的 mouse look 一致：
##   鼠标右移 = 看右（_look_yaw 变负）。
##   车外轨道的旋转角就直接用 _look_yaw（负 = 镜头绕到车身左侧、视线朝右），
##   这样「鼠标右移 = 看右」在所有视角里都成立。

## 车外视角：绕车身最大角度（度）。
## 180° = 正好绕到车头正前方：镜头站到车前面回头看，能看到整个车头。
## 再大就转回车尾那侧了（同一根轴的两端），没意义。
const LOOK_ORBIT_LIMIT := 180.0
## 驾驶座视角：左右最大偏转（度）。90° = 刚好看到正左 / 正右。
const LOOK_YAW_LIMIT := 90.0
## 鼠标停手多久开始回中（秒）
const LOOK_RECENTER_DELAY := 0.45
## 回中速度（越大回得越快）
const LOOK_RECENTER_SPEED := 4.5

var target: RallyCar
var view: int = 0              ## 当前视角在 VIEWS 里的下标

var _look_pos := Vector3.ZERO   ## 当前视点（切视角的过渡要用）
var _back_dir := Vector3.BACK   ## 平滑后的「车后方向」（水平单位向量）
var _fwd_dir := Vector3.FORWARD ## 平滑后的「车头方向」（水平单位向量）
var _initialized := false
var _shake := 0.0              ## 当前震动强度 0~1
var _shake_t := 0.0
var _blend := 0.0              ## 切换视角的过渡剩余时间
var _blend_from_pos := Vector3.ZERO
var _blend_from_look := Vector3.ZERO
var _focus_dist := 0.0         ## 镜头到车的空间距离（实测，含撞击抖动）
var _focus_dist_h := 0.0       ## 镜头到车的水平距离（实测）
var _focus_clean := false      ## 采样那一帧机位干净吗（无抖动、无切视角过渡）
var _focus_view := 0           ## 采样那一帧用的是哪个视角

# 鼠标视角的当前状态（弧度 / 秒）
var _look_yaw := 0.0           ## 左右偏转（正 = 看左）
var _look_idle := 99.0         ## 鼠标已经静止了多久（秒）


## 接管一台车。
##
## view_index：开赛用哪个视角（VIEWS 的下标）。主场景传的是**上次用的那个**
## （存在设置里，见 LookSettings.view_index），默认第一个（近身追尾）。
## 这里是**硬切**（_apply_view(true)），没有过渡 —— 开赛第一帧就该是那个视角。
func setup(p_target: RallyCar, view_index: int = 0) -> void:
	target = p_target
	near = 0.15
	far = 900.0
	view = clampi(view_index, 0, VIEWS.size() - 1)
	_apply_view(true)


## 鼠标移动 → 视角偏转
##
## 符号跟 Godot 官方 3D 教程的 mouse look 一致：
##   rotate_y(-relative.x) → **鼠标右移看右**。
##
## 三种视角的鼠标行为不一样（见上面的说明）：
##   orbit   车外：横向 = 绕着车身转
##   yaw_only 驾驶座：横向 = 原地左右转头（±90°）
##   fixed   引擎盖：鼠标完全不管用
##
## ⚠️ **纵向位移一律丢弃**（所有视角都不能上下转）：
##   车外抬头低头会把画面掀到天上或者埋进地里，赛道上没法判断车头朝向；
##   车内抬头低头会穿出车顶 / 挡风玻璃。
##   代码里**根本没有 pitch 这个量** —— 纵向位移从输入层就不参与计算，
##   所以不存在「攒着的 pitch 在切视角时突然冒出来」这种问题。
##
## 用 `_unhandled_input` 而不是 `_input`：UI（暂停菜单、结算页）先吃事件，
## 菜单打开时鼠标是用来点按钮的，不该同时转镜头。
func _unhandled_input(event: InputEvent) -> void:
	var mm := event as InputEventMouseMotion
	if mm == null:
		return
	if not LookSettings.enabled():
		return
	if _look_mode() == "fixed":
		# 引擎盖：视角钉死，鼠标一点作用都没有
		return
	var rad := deg_to_rad(LookSettings.sensitivity_deg())
	var lim := deg_to_rad(_yaw_limit_deg())
	_look_yaw = clampf(_look_yaw - mm.relative.x * rad, -lim, lim)
	_look_idle = 0.0


## 当前视角的鼠标行为模式：
##   "orbit"   车外，绕着车身转
##   "yaw_only" 驾驶座，原地左右转头
##   "fixed"   引擎盖，鼠标不管用
func _look_mode() -> String:
	return str(VIEWS[view].get("look", "orbit"))


## 当前视角允许的最大左右偏转（度）
##
## 车外 180°（正好绕到车头正前方），驾驶座 90°（正左 / 正右），引擎盖 0°（不动）。
func _yaw_limit_deg() -> float:
	match _look_mode():
		"orbit":
			return LOOK_ORBIT_LIMIT
		"yaw_only":
			return LOOK_YAW_LIMIT
		_:
			# fixed：鼠标不管用，限幅 0 —— 万一有残留偏转也立刻夹回 0
			return 0.0


## 停手回中：鼠标不动一会儿之后，视角慢慢转回正前方。
func _recenter_look(delta: float) -> void:
	_look_idle += delta
	if not LookSettings.recenter():
		return
	if _look_idle < LOOK_RECENTER_DELAY:
		return
	if absf(_look_yaw) < 0.0005:
		_look_yaw = 0.0
		return
	var k := 1.0 - exp(-LOOK_RECENTER_SPEED * delta)
	_look_yaw = lerp_angle(_look_yaw, 0.0, k)


## 当前视角的 id（写进设置 / 调试输出用）
func view_id() -> String:
	return str(VIEWS[view]["id"])


## 镜头到车的水平距离（米）—— 实测值，机位实际变换算出来的。
##
## 门禁靠它钉死「距离不随速度变」（见 tools/test_camera.gd）。
## 取的是**机位实际的变换**，不是按公式反推的，所以能验出真实的行为。
func focus_distance_h() -> float:
	return _focus_dist_h


## 镜头到车的空间距离（米）—— 实测值。
func focus_distance() -> float:
	return _focus_dist


## 采样那一帧机位干不干净：没有撞击抖动，也没有切视角的过渡。
##
## 抖动和过渡期间机位本来就会偏离，测距离时要排除这些帧。
func focus_clean() -> bool:
	return _focus_clean


## 采样那一帧用的是哪个视角（下标）。防止把切换前后的数据算到一起。
func focus_view() -> int:
	return _focus_view


## 切到下一个视角（循环）
func cycle_view() -> void:
	set_view((view + 1) % VIEWS.size())


func set_view(i: int) -> void:
	var n := VIEWS.size()
	view = clampi(i, 0, n - 1)
	_apply_view(false)


## 撞击时要不要抖这个视角
func wants_shake() -> bool:
	return bool(VIEWS[view]["shake"])


## 切视角：记下当前机位和视点，用来做过渡
##
## 车身显隐也在这里管 —— 谁改视角谁负责同步，
## 不然「命令行指定视角」和「按键切换」两条路会走出两种结果。
func _apply_view(instant: bool) -> void:
	fov = float(VIEWS[view]["fov"])
	# 切视角时把鼠标偏转清零。
	#
	# 为什么：三种模式的偏转**含义不一样** ——
	#   车外（orbit）是「机位绕着车身转了多少」，
	#   驾驶座（yaw_only）是「头转了多少」。
	# 带着车外的 180° 切进驾驶座，驾驶座会歪在 180°（最多 ±90°），
	# 看着像 bug。清零之后每个视角都从正前方开始，行为可预期。
	_look_yaw = 0.0
	if target != null and target.has_method("set_body_visible"):
		target.set_body_visible(not bool(VIEWS[view].get("hide_body", false)))
	# 驾驶座视角不显示驾驶员：镜头就在驾驶员眼睛的位置，
	# 看到的「自己的手」是贴在镜头前的一小块网格，很难调。
	# 车外视角里人照常显示（追车视角能看到驾驶员的脑袋）。
	if target != null and target.has_method("set_driver_visible"):
		target.set_driver_visible(str(VIEWS[view]["kind"]) != "cockpit")
	if instant:
		_blend = 0.0
		_initialized = false
		return
	_blend_from_pos = global_position
	_blend_from_look = _look_pos if _initialized else global_position
	_blend = BLEND_TIME


func _process(delta: float) -> void:
	if target == null:
		return

	# 鼠标视角：先更新停手计时，停够久了就把偏转慢慢收回来
	_recenter_look(delta)

	var tp := target.global_position
	var tb := target.global_transform.basis
	var spec: Dictionary = VIEWS[view]
	var kind := str(spec["kind"])

	# 车头方向（水平面）。车头朝 -Z。
	var fwd := -tb.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.001:
		fwd = Vector3.FORWARD
	fwd = fwd.normalized()

	var want_pos := Vector3.ZERO
	var want_look := Vector3.ZERO

	match kind:
		"follow":
			# 机位在**车头朝向系**里算：平滑方向，用车当前的位置重建机位。
			#
			# 为什么不平滑世界坐标（早先版本是 _base_pos.lerp(want_pos, …)）：
			#   世界坐标平滑 = 追一个以车速前进的目标，稳态滞后 = 车速 × 时间常数。
			#   时间常数 1/6.5 s，于是镜头越跑越远（15.6 m/s 时 5.8 → 8.24 m，
			#   极速时 11.7 m），车在画面里越缩越小。
			#   现在机位每帧用车**当前**位置重建 → 距离恒定，与速度无关。
			#
			# 平滑的是方向，不是位置：
			#   转向时方向有滞后 → 镜头还是会甩到车后面（追尾机位的手感在这）。
			#   方向是单位向量，长度不会因为 lerp 缩短，所以水平距离恒等于 distance。
			var want_back := -fwd
			var want_fwd := fwd
			if not _initialized:
				_back_dir = want_back
				_fwd_dir = want_fwd
				_initialized = true
			else:
				_back_dir = _smooth_dir(_back_dir, want_back, 6.5, delta)
				_fwd_dir = _smooth_dir(_fwd_dir, want_fwd, 9.0, delta)
			var dist := float(spec["distance"])
			var height := float(spec["height"])
			var ahead := float(spec["look_ahead"])
			# **绕着车身转**：机位和视点一起绕车身的竖直轴转 _look_yaw（鼠标横向）。
			#
			# 为什么机位也要转（而不是只转视线方向）：
			#   只转视线 = 原地扭头 —— 相机钉在原地，只有头在动，
			#   画面里的车会滑出画面，看着像「车在开、镜头没跟上」。
			#   绕着车身转 = 相机真的绕车走一圈，车始终在画面里，
			#   变的是**周围的世界**在转 —— 这才是「围着车身看」的意思。
			#
			# 机位和视点用**同一个**旋转 → 两者相对关系不变，
			# 所以车在画面里的位置跟以前一模一样，变的只是整圈世界在转。
			# 旋转不改变长度 → 水平距离仍然恒等于 distance，
			# 门禁「距离不随速度变」照样成立。
			#
			# 方向：鼠标右移 → _look_yaw 变负 → 视线朝 +X（车头朝 -Z 时的正右方）转，
			# 同时机位绕到车的另一侧（-X）。跟「鼠标右移 = 看右」一致。
			var ob := Basis(Vector3.UP, _look_yaw)
			want_pos = tp + (ob * _back_dir) * dist + Vector3.UP * height
			want_look = tp + (ob * _fwd_dir) * ahead + Vector3.UP * 1.15
		"attached":
			# 刚性挂车上：位置和朝向都取车身的变换，侧倾俯仰一起跟
			want_pos = target.global_transform * (spec["offset"] as Vector3)
			want_look = want_pos + (-tb.z) * 40.0
		"cockpit":
			# 坐在驾驶座上。机位是**逐车**的：每台车的座舱位置不一样
			# （911 中置引擎，座舱最靠后；E30 前置，方向盘离车头最近），
			# 所以机位由车模带进来（RallyCar.driver_eye），这里不猜。
			var eye: Vector3 = target.driver_eye
			if eye == Vector3.ZERO:
				eye = DRIVER_EYE_DEFAULT
			want_pos = target.global_transform * eye
			# 视线往下压 pitch_down 度：驾驶员看的是路面，不是地平线。
			# 绕**车身的** X 轴压 —— 头随车一起侧倾俯仰，不会出现
			# 「车在侧倾、视线还死死指着世界水平线」的假感。
			var pitch := deg_to_rad(-float(spec.get("pitch_down", 0.0)))
			want_look = want_pos + (tb * Vector3(0.0, 0.0, -1.0).rotated(Vector3.RIGHT, pitch)) * 40.0
		_:
			# 相对车的固定偏移（侧视 / 俯视）
			want_pos = tp + tb * (spec["offset"] as Vector3)
			want_look = tp

	# 记下当前视点：切视角的过渡要用它做起点
	_look_pos = want_look

	# 切换视角的过渡
	if _blend > 0.0:
		_blend = maxf(0.0, _blend - delta)
		var k := 1.0 - _blend / BLEND_TIME
		want_pos = _blend_from_pos.lerp(want_pos, k)
		want_look = _blend_from_look.lerp(want_look, k)

	if kind == "attached" or kind == "cockpit":
		# 车内 / 车头：相机基向量直接用车身的，视线才会随车身侧倾
		var basis := tb
		if kind == "cockpit":
			# 驾驶座再往下压 pitch_down 度（跟 want_look 用的是同一个角）
			basis = tb * Basis(Vector3.RIGHT, deg_to_rad(-float(spec.get("pitch_down", 0.0))))
		# 鼠标视角：绕**车身的竖直轴**左右转头。
		# 顺序放在 pitch_down 之后 → 转头时地平线仍然跟车身齐平。
		var look_basis := Basis(Vector3.UP, _look_yaw)
		if _look_mode() == "fixed":
			# 引擎盖：视角钉死，一点都不转
			look_basis = Basis.IDENTITY
		global_transform = Transform3D(basis * look_basis, want_pos)
	else:
		global_position = want_pos
		if _look_mode() == "orbit":
			# 车外：横向的偏转已经用在「绕车身转」上了（机位绕车走），
			# 视点也跟着转，所以这里不需要再转视线方向。
			_aim(want_pos, want_look)
		else:
			_aim(want_pos, want_look, _look_yaw)

	_apply_shake(delta)

	# 记下这一帧「镜头离车多远」—— 门禁靠它钉死距离不随速度变。
	# 取的是机位**实际**的变换（撞击抖动也算进去），不是按公式反推的。
	var off := global_position - tp
	_focus_dist = global_position.distance_to(tp)
	_focus_dist_h = Vector2(off.x, off.z).length()
	_focus_clean = _shake <= 0.001 and _blend <= 0.0
	_focus_view = view


## 平滑方向：把当前方向朝目标方向转过去，并保持单位长度。
##
## 为什么平滑的是方向而不是位置：
##   平滑位置 = 追一个在动的目标，稳态滞后 = 速度 × 时间常数，
##   车速越高镜头离车越远（见文件头注释）。
##   方向是单位向量，lerp 完再归一化，长度恒为 1 ——
##   机位到车的距离就不会被平滑过程改掉。
##   转向时方向仍然有滞后，追尾机位「镜头甩到车后面」的手感保留。
func _smooth_dir(cur: Vector3, want: Vector3, rate: float, delta: float) -> Vector3:
	var v := cur.lerp(want, 1.0 - exp(-rate * delta))
	if v.length_squared() < 1e-6:
		# 正好差 180° 且插值系数为 0.5 时会算出零向量，直接用目标方向兜底
		return want
	return v.normalized()


## 对准目标点。视线正好竖直时 look_at 会报错（up 向量和视线平行），单独处理。
##
## yaw：左右偏转（弧度）。绕世界竖直轴转**视线方向**本身。
##   车外视角的左右偏转不用这里 —— 那是「绕车身转」，在算机位时就用掉了
##   （机位和视点用同一个旋转，视点自然就跟着转了）。
##   这里留给相对车的固定偏移机位（侧视 / 俯视）这类。
##
## ⚠️ 没有 pitch 参数：**所有视角都不能上下转**（纵向鼠标位移一律丢弃）。
func _aim(pos: Vector3, look: Vector3, yaw: float = 0.0) -> void:
	var d := look - pos
	if d.length_squared() < 0.0001:
		return
	var dir := d.normalized()
	if absf(yaw) > 0.00001:
		dir = dir.rotated(Vector3.UP, yaw)
	var target := pos + dir * d.length()
	if absf(dir.dot(Vector3.UP)) > 0.999:
		look_at_from_position(pos, target, Vector3.FORWARD)
	else:
		look_at(target, Vector3.UP)


## 撞击震动：位置抖动 + 轻微滚转
func shake(amount: float) -> void:
	if not wants_shake():
		return
	_shake = clampf(_shake + amount, 0.0, 1.0)


func _apply_shake(delta: float) -> void:
	if _shake <= 0.001:
		return
	_shake = maxf(0.0, _shake - delta * 2.4)
	var amp := _shake * _shake * 0.55
	_shake_t += delta
	var off := Vector3(
		sin(_shake_t * 47.0) + 0.6 * sin(_shake_t * 31.0),
		sin(_shake_t * 39.0) + 0.5 * sin(_shake_t * 26.0),
		0.6 * sin(_shake_t * 53.0)) * (amp * 0.22)
	global_position += off
	rotation.z = sin(_shake_t * 41.0) * amp * 0.035
