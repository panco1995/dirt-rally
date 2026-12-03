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
##     33 m/s（极速）时是 10.9 m，车在画面里小了一半 ——
##     看着像「镜头自己往后跑」，其实是滞后。
##   现在改成：**平滑方向、用车当前的位置重建机位**。
##   方向有滞后 → 转向时镜头还是会甩到车后面；距离恒定 → 跟速度无关。
##   判据钉在 tools/test_camera_distance.gd 里（距离必须等于视角表写的值）。
##
## 三种机位类型（kind）：
##   follow   跟在车后：平滑方向、用车的当前位置重建机位，镜头不跟车的侧倾
##   attached 刚性挂在车上：车头 / 车内，连侧倾俯仰一起跟着
##   offset   相对车的固定偏移：侧视 / 俯视，用于观察

## 视角定义。改这里就等于加一个视角，不用改别的代码。
##
## 只留了「近身追尾」和「引擎盖」两个：
##   追尾 / 远景 / 侧视 / 俯视试过，手感都不如近身追尾 —— 追尾离车太远
##   看不见自己的车，引擎盖视角又没有车身细节可看（车模没有内饰）。
##   侧视和俯视是纯观察机位，驾驶时没什么用。
## offset 是**车身局部坐标**（x = 右，y = 上，z = 后；车头朝 -Z）。
## hide_body：第一人称视角要把自己车的车身藏起来 ——
##   车模没有内饰，相机坐在车厢里只会看到窗框、后视镜和车顶内衬，
##   跟挡风玻璃外面看完全是两回事。藏掉车身 = 干净的驾驶视角。
const VIEWS := [
	{
		"id": "close", "name": "view.close", "kind": "follow",
		"distance": 5.8, "height": 2.55, "look_ahead": 6.0, "fov": 70.0, "shake": true,
		"hide_body": false,
	},
	{
		"id": "hood", "name": "view.hood", "kind": "attached",
		"offset": Vector3(0.0, 0.88, -1.45), "fov": 72.0, "shake": true, "hide_body": true,
	},
]

## 切换视角时的过渡时长（秒）。硬切太生硬，从追尾甩到车头有个滑的过程。
const BLEND_TIME := 0.32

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


func setup(p_target: RallyCar) -> void:
	target = p_target
	near = 0.15
	far = 900.0
	_apply_view(true)


## 当前视角的 id（写进设置 / 调试输出用）
func view_id() -> String:
	return str(VIEWS[view]["id"])


## 当前视角的 i18n key
func view_name_key() -> String:
	return str(VIEWS[view]["name"])


## 镜头到车的水平距离（米）—— 实测值，机位实际变换算出来的。
##
## 门禁靠它钉死「距离不随速度变」（见 tools/test_camera_distance.gd）。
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


## 第一人称视角要不要把自己车的车身藏起来
func hides_target_body() -> bool:
	return bool(VIEWS[view].get("hide_body", false))


## 撞击时要不要抖这个视角（侧视 / 俯视是观察用的，不抖）
func wants_shake() -> bool:
	return bool(VIEWS[view]["shake"])


## 切视角：记下当前机位和视点，用来做过渡
##
## 车身显隐也在这里管 —— 谁改视角谁负责同步，
## 不然「命令行指定视角」和「按键切换」两条路会走出两种结果。
func _apply_view(instant: bool) -> void:
	fov = float(VIEWS[view]["fov"])
	if target != null and target.has_method("set_body_visible"):
		target.set_body_visible(not bool(VIEWS[view].get("hide_body", false)))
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
			#   极速时 10.9 m），车在画面里越缩越小。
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
			want_pos = tp + _back_dir * dist + Vector3.UP * height
			want_look = tp + _fwd_dir * float(spec["look_ahead"]) + Vector3.UP * 1.15
		"attached":
			# 刚性挂车上：位置和朝向都取车身的变换，侧倾俯仰一起跟
			want_pos = target.global_transform * (spec["offset"] as Vector3)
			want_look = want_pos + (-tb.z) * 40.0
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

	if kind == "attached":
		# 车内 / 车头：相机基向量直接用车身的，视线才会随车身侧倾
		global_transform = Transform3D(tb, want_pos)
	else:
		global_position = want_pos
		_aim(want_pos, want_look)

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
func _aim(pos: Vector3, look: Vector3) -> void:
	var d := look - pos
	if d.length_squared() < 0.0001:
		return
	if absf(d.normalized().dot(Vector3.UP)) > 0.999:
		look_at_from_position(pos, look, Vector3.FORWARD)
	else:
		look_at(look, Vector3.UP)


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
