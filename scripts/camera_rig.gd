extends Camera3D
class_name CameraRig
## 跟随相机：位置平滑 + 速度方向混合 + 随速度变化的 FOV。

var target: RallyCar
var distance := 9.6
var height := 4.3
var look_ahead := 7.0
var debug_view := 0        ## 0=跟随  1=侧视检视  2=俯视检视

var _look_pos := Vector3.ZERO
var _base_pos := Vector3.ZERO   ## 平滑后的机位（震动偏移不参与平滑，避免残留漂移）
var _initialized := false
var _shake := 0.0              ## 当前震动强度 0~1
var _shake_t := 0.0


func setup(p_target: RallyCar) -> void:
	target = p_target
	fov = 66.0
	near = 0.15
	far = 900.0


func _process(delta: float) -> void:
	if target == null:
		return

	var tp := target.global_position

	if debug_view == 1:
		global_position = tp + Vector3(4.6, 1.9, 3.4)
		look_at(tp + Vector3(0, 0.85, 0), Vector3.UP)
		fov = 55.0
		return

	if debug_view == 2:
		# 俯视：直接看清赛道走廊的分层与边界
		global_position = tp + Vector3(0, 60.0, 0)
		look_at_from_position(tp + Vector3(0, 60.0, 0), tp, Vector3.FORWARD)
		fov = 60.0
		return

	var fwd := -target.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.001:
		fwd = Vector3.FORWARD
	fwd = fwd.normalized()

	# 速度方向混入一点，漂移时镜头会略微"甩"出去
	var vel := target.linear_velocity
	vel.y = 0.0
	if vel.length() > 5.0:
		fwd = (fwd * 0.78 + vel.normalized() * 0.22).normalized()

	var desired := tp - fwd * distance + Vector3.UP * height
	if not _initialized:
		_base_pos = desired
		_look_pos = tp + fwd * look_ahead
		_initialized = true

	_base_pos = _base_pos.lerp(desired, 1.0 - exp(-6.5 * delta))
	global_position = _base_pos
	var look_target := tp + fwd * look_ahead + Vector3.UP * 1.15
	_look_pos = _look_pos.lerp(look_target, 1.0 - exp(-9.0 * delta))
	if global_position.distance_to(_look_pos) > 0.6:
		look_at(_look_pos, Vector3.UP)

	fov = lerpf(66.0, 82.0, clampf(target.speed / 46.0, 0.0, 1.0))
	_apply_shake(delta)


## 撞击震动：位置抖动 + 轻微滚转
func shake(amount: float) -> void:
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
