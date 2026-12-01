extends VehicleBody3D
class_name RallyCar
## 街机化越野车控制器：油门/刹车/转向/手刹，带速度相关的转向衰减与下压力。
## 车轮外观按引擎的真实接触点摆放，避免轮胎陷入地形。

signal speed_changed(speed: float)

const DUST_SPEED_THRESHOLD := 5.0
const WHEEL_RADIUS := 0.42
const WHEEL_WIDTH := 0.34
const WHEEL_REST := 0.20
const WHEEL_X := 0.92
const FRONT_Z := -1.35
const REAR_Z := 1.35
const WHEEL_ATTACH_Y := WHEEL_RADIUS + WHEEL_REST
const REST_SAG := 0.09        ## 静态悬架下沉量：车身原点比轮胎接地点低多少

@export var max_engine_force := 4200.0
@export var max_brake_force := 1800.0
@export var max_steer_angle := 0.60
@export var grip := 4.2
@export var is_player := false

var throttle := 0.0
var brake_input := 0.0
var steer := 0.0
var handbrake := false

var speed := 0.0          ## m/s
var _steer_cur := 0.0
var _wheels: Array[VehicleWheel3D] = []
var _wheel_visual: Array[MeshInstance3D] = []
var _wheel_attach: Array[Vector3] = []
var _dust: Array[GPUParticles3D] = []
var _last_speed_report := 0.0


func _ready() -> void:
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

	# 高速时收窄转向角，避免一撞就翻
	var steer_max := max_steer_angle * (1.0 - 0.55 * sf)
	_steer_cur = lerpf(_steer_cur, clampf(steer, -1.0, 1.0) * steer_max, 1.0 - exp(-9.0 * delta))
	# 引擎转向角正方向为左；本脚本统一约定 steer > 0 = 右转
	steering = -_steer_cur

	# 油门 / 倒车（Godot 的 engine_force 正方向指向车尾，故前进取负）
	var force := 0.0
	if throttle > 0.02:
		force = -throttle * max_engine_force * (1.0 - 0.30 * sf)
	elif brake_input > 0.02 and speed < 1.6:
		force = brake_input * max_engine_force * 0.5

	var brake_force := brake_input * max_brake_force

	steering = _steer_cur
	engine_force = force
	brake = brake_force

	for w in _wheels:
		w.engine_force = force if w.use_as_traction else 0.0
		w.steering = -_steer_cur if w.use_as_steering else 0.0
		var wb := brake_force
		if handbrake and not w.use_as_steering:
			wb = maxf(brake_force, max_brake_force * 1.8)
		w.brake = wb

	# 速度越高下压力越大，抓地更稳
	if speed > 8.0:
		apply_central_force(Vector3.DOWN * speed * speed * 0.9)

	# 空中姿态微调（明显下落时），便于翻车自救
	if linear_velocity.y < -1.5 and speed > 1.0:
		apply_torque(Vector3.UP * (-steer) * 3.0)

	# 扬尘
	var dusty := speed > DUST_SPEED_THRESHOLD
	for d in _dust:
		d.emitting = dusty

	# 轮胎外观与物理步同帧更新：接触信息与车身 transform 属于同一 tick，不会错位
	_update_wheel_visuals()

	if absf(speed - _last_speed_report) > 0.4:
		_last_speed_report = speed
		speed_changed.emit(speed)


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
			mi.global_position = w.get_contact_point() + n * WHEEL_RADIUS
		else:
			var attach := global_transform * _wheel_attach[i]
			mi.global_position = attach - up * WHEEL_REST


## 放到指定地面高度上（出生/复位时用，避免悬着落下把行程压死）
func place_on_ground(xz: Vector3, ground_y: float, yaw: float) -> void:
	reset_to(Vector3(xz.x, ground_y - REST_SAG, xz.z), yaw)


## 复位到指定位置与朝向
func reset_to(pos: Vector3, yaw: float) -> void:
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	global_transform = Transform3D(Basis(Vector3.UP, yaw), pos)
	_steer_cur = 0.0


## 是否翻车（用于自动救援提示）
func is_flipped() -> bool:
	var up := global_transform.basis.y
	return up.dot(Vector3.UP) < 0.2
