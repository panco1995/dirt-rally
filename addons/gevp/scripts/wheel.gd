# Portions are Copyright (c) 2021 Dechode
# https://github.com/Dechode/Godot-Advanced-Vehicle

# Portions are Copyright (c) 2024 Baron Wittman
# https://lupine-vidya.itch.io/gdsim/devlog/677572/series-driving-simulator-workshop-mirror

class_name Wheel
extends RayCast3D

## 缓冲块（bump stop）的刚度：单位是「该轮静态载荷 / 米」。
##
## 缓冲块是悬挂压到底之后最后一道防线，它该干的事是「别让轮子穿过去」，
## 不是「把车弹上天」。所以出力必须跟**压进去多少**成正比（刚度型），
## 跟压得多快无关 —— 阻尼型出力会振荡：压得快 → 大力 → 弹回去 → 离地 → 再压。
##
## 300 的来历（实测标定的，见 README「落地陷进路面」一节）：
##   跳板高 1.4 m（TrackPath.JUMP_HEIGHT），飞出去落地的落差就有 1.4 m，
##   冲击速度约 5.4 m/s，动能 22 kJ。
##   要在 10 cm 内吃掉它需要约 4.4 MN/m 的总刚度（每轮 1.1 MN/m），
##   也就是每轮静态载荷（3.7 kN）的 300 倍 / 米。
##
## 注意：刚度再往上加没用 —— 车沉得浅了，但缓冲块储能也更多，
## 回弹时照样把车掀上天。真正的解法是「只在下沉方向给力」（见 process_suspension）。
const BUMP_STOP_STIFFNESS := 300.0

## 缓冲块支撑力的**过渡带**（m/s）。
##
## 支撑力按「车还在往下沉多少」连续撤除：竖直速度 ≤ −BUMP_STOP_FADE 时全额支撑，
## 到 0 的过程中线性撤干净。
## 不用「竖直速度 < 0」这种开关，是因为开关会造出力突变（见 process_suspension）。
const BUMP_STOP_FADE := 2.0

## The [Node3D] correlating to this Wheel, which will have its
## rotation manipulated to make it spin and rotate.
## [br][br]
## [b]Tip:[/b] Make sure that your wheel is facing in the [b]+Z[/b] axis
## as this is considered the forward direction by both Godot and this script.
## [br][br]
## [b]Tip:[/b] If you're having issues with positioning your wheel,
## try parenting it to a [Node3D] and using that as the wheel node instead.
@export var wheel_node : Node3D

var wheel_mass := 15.0
var tire_radius := 0.3
var tire_width := 205.0
var ackermann := 0.15
var contact_patch := 0.2
var braking_grip_multiplier := 1.4
var surface_type := ""
var tire_stiffnesses := { "Road" : 5.0, "Dirt" : 0.5, "Grass" : 0.5 }
var coefficient_of_friction := { "Road" : 2.0, "Dirt" : 1.4, "Grass" : 1.0 }
var rolling_resistance := { "Road" : 1.0, "Dirt" : 2.0, "Grass" : 4.0 }
var lateral_grip_assist := { "Road" : 0.05, "Dirt" : 0.0, "Grass" : 0.0}
var longitudinal_grip_ratio := { "Road" : 0.5, "Dirt": 0.5, "Grass" : 0.5}

var spring_length := 0.15
var spring_rate := 0.0
var slow_bump := 0.0
var fast_bump := 0.0
var slow_rebound := 0.0
var fast_rebound := 0.0
var fast_damp_threshold := 127.0
var antiroll := 0.0
var toe := 0.0
var bump_stop_multiplier := 1.0
var wheel_to_body_torque_multiplier := 0.0
var mass_over_wheel := 0.0

var wheel_moment := 0.0
var spin := 0.0
var spin_velocity_diff := 0.0
var spring_force := 0.0
var applied_torque := 0.0
var local_velocity := Vector3.ZERO
var previous_velocity := Vector3.ZERO
var previous_global_position := Vector3.ZERO
var force_vector := Vector2.ZERO
var slip_vector := Vector2.ZERO
var previous_compression := 0.0
var previous_raw_length := 0.0
var spring_current_length := 0.0
var max_spring_length := 0.0
var antiroll_force := 0.0
var damping_force := 0.0
var steering_ratio := 0.0
var last_collider
var last_collision_point := Vector3.ZERO
var last_collision_normal := Vector3.ZERO
var current_cof := 0.0
var current_rolling_resistance := 0.0
var current_lateral_grip_assist := 0.0
var current_longitudinal_grip_ratio := 0.0
var current_tire_stiffness := 0.0
var abs_enable_time := 0.0
var abs_pulse_time := 0.3
var abs_spin_difference_threshold := -12.0
var limit_spin := false
var is_driven := false
var opposite_wheel : Wheel
var beam_axle := 0.0

var vehicle : Vehicle

func _process(delta : float) -> void:
	if wheel_node:
		wheel_node.position.y = minf(0.0, -spring_current_length)
		if not is_zero_approx(beam_axle):
			var wheel_lookat_vector := (opposite_wheel.transform * opposite_wheel.wheel_node.position) - (transform * wheel_node.position)
			wheel_node.rotation.z = wheel_lookat_vector.angle_to(Vector3.RIGHT * beam_axle) * signf(wheel_lookat_vector.y * beam_axle)
		wheel_node.rotation.x -= (wrapf(spin * delta, 0, TAU))
		
func initialize() -> void:
	wheel_node.rotation_order = EULER_ORDER_ZXY
	wheel_moment = 0.5 * wheel_mass * pow(tire_radius, 2)
	set_target_position(Vector3.DOWN * (spring_length + tire_radius))
	vehicle = get_parent()
	max_spring_length = spring_length
	current_cof = coefficient_of_friction[surface_type]
	current_rolling_resistance = rolling_resistance[surface_type]
	current_lateral_grip_assist = lateral_grip_assist[surface_type]
	current_longitudinal_grip_ratio = longitudinal_grip_ratio[surface_type]
	current_tire_stiffness = 1000000.0 + 8000000.0 * tire_stiffnesses[surface_type]

func steer(input : float, max_steering_angle : float):
	input *= steering_ratio
	rotation.y = (max_steering_angle * (input + (1 - cos(input * 0.5 * PI)) * ackermann)) + toe

func process_torque(drive : float, drive_inertia : float, brake_torque : float, allow_abs : bool, delta : float) -> float:
	## Add the torque the wheel produced last frame from surface friction
	var net_torque := force_vector.y * tire_radius
	var previous_spin := spin
	net_torque += drive
	
	## If antilock brakes are still active, don't apply brake torque
	if abs_enable_time > vehicle.delta_time:
		brake_torque = 0.0
		allow_abs = false
	
	## If the wheel slip from braking is too great, enable the antilock brakes
	if absf(spin) > 5.0 and spin_velocity_diff < abs_spin_difference_threshold:
		if allow_abs and brake_torque > 0.0:
			brake_torque = 0.0
			abs_enable_time = vehicle.delta_time + abs_pulse_time
	
	## Applied torque is used to ensure the wheels don't apply more force
	## than the motor or brakes applied to the wheel
	if is_zero_approx(spin):
		applied_torque = absf(drive - brake_torque)
	else:
		applied_torque = absf(drive - (brake_torque * signf(spin)))
	
	## If braking and nearly stopped, just stop the wheel completely.
	if absf(spin) < 5.0 and brake_torque > absf(net_torque):
		if allow_abs and absf(local_velocity.z) > 2.0:
			abs_enable_time = vehicle.delta_time + abs_pulse_time
		else:
			spin = 0.0
	else:
		## Spin the wheel based on the provided torque. The tire forces will handle
		## applying that force to the vehicle.
		net_torque -= brake_torque * signf(spin)
		var new_spin : float = spin + ((net_torque / (wheel_moment + drive_inertia)) * delta)
		if signf(spin) != signf(new_spin) and brake_torque > absf(drive):
			new_spin = 0.0
		spin = new_spin
	
	## The returned value is used to track wheel speed difference
	if is_zero_approx(drive * delta):
		return 0.5
	else:
		return (spin - previous_spin) * (wheel_moment + drive_inertia) / (drive * delta)

func process_forces(opposite_compression : float, braking : bool, delta : float) -> float:
	force_raycast_update()
	previous_velocity = local_velocity
	local_velocity = (global_position - previous_global_position) / delta * global_transform.basis
	previous_global_position = global_position
	
	## Determine the surface the tire is on. Uses node groups
	if is_colliding():
		last_collider = get_collider()
		last_collision_point = get_collision_point()
		last_collision_normal = get_collision_normal()
		# ── 本地补丁（越野狂飙）────────────────────────────────────────
		# 原版把碰撞体的**第一个 group** 直接当成路面类型，查不到就崩。
		# 这个项目的地形 StaticBody3D 一个 group 都没有，参赛车在
		# "race_cars" 组，道具在别的碰撞层 —— 原版写法要么永远取不到路面，
		# 要么拿 "race_cars" 去查字典直接报错。
		# 改成：只认**认识**的路面名（tire_stiffnesses 里有的），
		# 一个都不认识就保持当前路面不变（等于「默认路面」）。
		var surface_groups : Array[StringName] = last_collider.get_groups()
		for g in surface_groups:
			var gname := String(g)
			if not tire_stiffnesses.has(gname):
				continue
			if surface_type != gname:
				surface_type = gname
				current_cof = coefficient_of_friction[surface_type]
				current_rolling_resistance = rolling_resistance[surface_type]
				current_lateral_grip_assist = lateral_grip_assist[surface_type]
				current_longitudinal_grip_ratio = longitudinal_grip_ratio[surface_type]
				current_tire_stiffness = 1000000.0 + 8000000.0 * tire_stiffnesses[surface_type]
			break
	else:
		last_collider = null
	
	var compression := process_suspension(opposite_compression, delta)
	
	if is_colliding() and last_collider:
		process_tires(braking, delta)
		var contact := last_collision_point - vehicle.global_position
		if spring_force > 0.0:
			vehicle.apply_force(last_collision_normal * spring_force, contact)
		else:
			## Apply a small amount of downward force if there is no spring force
			vehicle.apply_force(-global_transform.basis.y * vehicle.mass, global_position - vehicle.global_position)
		
		vehicle.apply_force(global_transform.basis.x * force_vector.x, contact)
		vehicle.apply_force(global_transform.basis.z * force_vector.y, contact)
		
		## Applies a torque on the vehicle body centered on the wheel. Gives the vehicle 
		## more weight transfer when the center of gravity is really low.
		if braking:
			wheel_to_body_torque_multiplier = 1.0 / (braking_grip_multiplier + 1.0)
		vehicle.apply_force(-global_transform.basis.y * force_vector.y * 0.5 * wheel_to_body_torque_multiplier, to_global(Vector3.FORWARD * tire_radius))
		vehicle.apply_force(global_transform.basis.y * force_vector.y * 0.5 * wheel_to_body_torque_multiplier, to_global(Vector3.BACK * tire_radius))
		
		return compression
	
	else:
		force_vector = Vector2.ZERO
		slip_vector = Vector2.ZERO
		spin -= signf(spin) * delta * 2.0 / wheel_moment
		return 0.0

func process_suspension(opposite_compression : float, delta : float) -> float:
	## 未夹紧的悬挂长度（米）：**回程**的速度要用它算。
	##
	## 夹紧发生在两头：压穿（< 0）和伸到顶（> max_spring_length）。
	## 夹紧之后压缩量就是个常数，**速度恒为 0** —— 而「从压穿状态弹回来」
	## 整段都在压穿区里，于是回程阻尼等于没接：
	## 悬挂里存的 2.6 kJ 弹簧储能一点都漏不出去，车被弹起来 23 cm。
	## 所以这里留一份没夹紧的原始长度专供回程算速度。
	var raw_length := spring_length
	if is_colliding() and last_collider:
		raw_length = last_collision_point.distance_to(global_position) - tire_radius

	if is_colliding() and last_collider:
		spring_current_length = raw_length
	else:
		spring_current_length = spring_length
	
	var no_contact := false
	if spring_current_length > max_spring_length:
		spring_current_length = max_spring_length
		no_contact = true
	
	var bottom_out := false
	## 压穿深度（米）：缓冲块被压进去多少。
	## **必须在归零之前量** —— 归零之后这个值永远是 0，
	## 刚度型的缓冲块就失去了出力依据。
	var bottom_out_depth := 0.0
	if spring_current_length < 0.0:
		bottom_out_depth = -spring_current_length
		spring_current_length = 0.0
		bottom_out = true
	
	var compression := (spring_length - spring_current_length) * 1000.0
	
	## 压缩速度（mm/s，正 = 正在压缩）。
	##
	## **回程用未夹紧的长度差分，压缩方向仍用夹紧后的**：
	##   · 回程：压穿段的压缩量是常数，夹紧后速度恒为 0 → 回弹时没有阻尼，
	##     弹簧储能原样还给车（这就是「落地弹起来一抖一抖」的来源）。
	##     改用未夹紧的速度之后，回弹有阻尼，储能被耗散掉。
	##   · 压缩：保持跟上游一致（夹紧后的速度），
	##     刹车时前悬压穿的那一段阻尼不变 —— 换了会把法向载荷抬高、
	##     摩擦上限跟着抬高，刹车力凭空涨 59%（实测漂移调教 13.7 → 21.8 m/s²）。
	##
	## 夹紧值 ±20 m/s 是安全阀：轮子离地 / 重新着地那一下长度会跳，
	## 差分出来的速度能到几万 mm/s（真实冲击只有 3 m/s 左右）。
	var clamped_speed := (compression - previous_compression) / delta
	var raw_speed := ((previous_raw_length - raw_length) * 1000.0) / delta
	previous_raw_length = raw_length
	previous_compression = compression
	raw_speed = clampf(raw_speed, -20000.0, 20000.0)
	var spring_speed_mm_per_seconds := raw_speed if raw_speed < 0.0 else clamped_speed
	
	spring_force = compression * spring_rate
	antiroll_force = antiroll * (compression - opposite_compression)
	spring_force += antiroll_force
	
	## If the suspension is bottomed out, apply some additional forces to help keep the vehicle body
	## from colliding with the surface.
	var bottom_out_damping := 0.0
	var bottom_out_damping_fast := 0.0
	var bottom_out_force := 0.0
	if bottom_out:
		var gravity_on_spring := clampf(global_transform.basis.y.dot(-vehicle.current_gravity.normalized()), 0.0, 1.0)
		## 缓冲块 = 橡胶限位块：压进去能托住车，**但不把能量还回来**。
		##
		## 原来是「压缩速度 / delta」：mass_over_wheel × 5 / delta，
		## 在 60 fps 的 _process 里 = 375 × 5 × 60 = 112 kN（每轮），
		## 是车重的 7.6 倍 —— 落地压穿那一瞬车被弹飞，
		## 而且同样落差结果还不一样（实测落差 1.0 m 直接卡死、1.5 m 反而正常）。
		##
		## 换成**刚度型**（力 ∝ 压深）之后，力虽然稳了，但它就是一块弹簧：
		## 落地时把冲击动能全存进形变，回弹时原样还给车 ——
		## 实测车被弹到 1 m 高（轮子支点最高 1.28 m），比修之前还惨。
		##
		## 所以支撑力只在**车还在往下沉**时给：那时候它做的是负功，吸收冲击。
		## 车开始回升后撤掉，回弹交给主悬挂的弹簧 + rebound 阻尼 ——
		## 主悬挂那点弹性储能只够弹起 10 cm，不会把车掀上天。
		##
		## 刚度见 BUMP_STOP_STIFFNESS。
		var stiffness := mass_over_wheel * vehicle.current_gravity.length() * BUMP_STOP_STIFFNESS
		## 支撑力**连续**撤除，不用「车体竖直速度 < 0」那种开关。
		##
		## 开关的坏处：车一抬头（开始回弹）四个轮子的支撑**同时**被抽掉，
		## 实测落差 1.4 m 落地时单轮支撑力从 90 kN 一帧掉到 11 kN，
		## 四轮合计 344 kN 凭空消失 → 车被弹起、单边的力差把车头踢上去。
		##
		## 改成按竖直速度连续过渡：压得越狠支撑越足，
		## 回到 0 的过程中线性撤干净，力没有突变。
		var engage := clampf(-vehicle.linear_velocity.y / BUMP_STOP_FADE, 0.0, 1.0)
		var support := stiffness * bottom_out_depth * engage
		bottom_out_force = (support
			+ (mass_over_wheel * vehicle.current_gravity.length() * gravity_on_spring)) * bump_stop_multiplier
		bottom_out_damping = -slow_bump
		bottom_out_damping_fast = -fast_bump
	
	if spring_speed_mm_per_seconds >= 0:
		if spring_speed_mm_per_seconds > fast_damp_threshold:
			damping_force = ((spring_speed_mm_per_seconds - fast_damp_threshold) * (fast_bump + bottom_out_damping_fast)) + (fast_damp_threshold * (slow_bump + bottom_out_damping))
		else:
			damping_force = spring_speed_mm_per_seconds * (slow_bump + bottom_out_damping)
	else :
		if spring_speed_mm_per_seconds < -fast_damp_threshold:
			damping_force = ((spring_speed_mm_per_seconds + fast_damp_threshold) * fast_rebound) + (-fast_damp_threshold * slow_rebound)
		else:
			damping_force = spring_speed_mm_per_seconds * slow_rebound
	
	spring_force += damping_force
	
	spring_force = maxf(0, spring_force + bottom_out_force)
	
	max_spring_length = clampf((((spring_force / wheel_mass) - spring_speed_mm_per_seconds) * delta * 0.001) + spring_current_length, 0.0, spring_length)

	if no_contact:
		spring_force = 0.0
	
	return compression

func process_tires(braking : bool, delta : float):
	## This is a modified version of the brush tire model that removes the friction falloff beyond
	## the peak grip level.
	var local_planar := Vector2(local_velocity.x, local_velocity.z).normalized() * clampf(local_velocity.length(), 0.0, 1.0)
	slip_vector.x = asin(clampf(-local_planar.x, -1.0, 1.0))
	slip_vector.y = 0.0
	
	var wheel_velocity := spin * tire_radius
	spin_velocity_diff = wheel_velocity + local_velocity.z
	var needed_rolling_force := ((spin_velocity_diff * wheel_moment) / tire_radius) / delta
	var max_y_force := 0.0
	
	## Because the amount of force the tire applies is based on the amount of slip,
	## a maximum force is calculated based on the applied engine torque to prevent
	## the tire from creating too much force.
	if absf(applied_torque) > absf(needed_rolling_force):
		max_y_force = absf(applied_torque / tire_radius)
	else:
		max_y_force = absf(needed_rolling_force / tire_radius)
	
	var max_x_force := 0.0
	max_x_force = absf(mass_over_wheel * local_velocity.x) / delta
	
	var z_sign := signf(-local_velocity.z)
	if local_velocity.z == 0.0:
		z_sign = 1.0
	
	slip_vector.y = ((absf(local_velocity.z) - (wheel_velocity * z_sign)) / (1.0 + absf(local_velocity.z)))
	
	if slip_vector.is_zero_approx():
		slip_vector = Vector2(0.0001, 0.0001)
	
	var cornering_stiffness := 0.5 * current_tire_stiffness * pow(contact_patch, 2.0)
	var friction := current_cof * spring_force - (spring_force / (tire_width * contact_patch * 0.2))
	var deflect := 1.0 / (sqrt(pow(cornering_stiffness * slip_vector.y, 2.0) + pow(cornering_stiffness * slip_vector.x, 2.0)))
	
	## Adds in additional longitudinal grip when braking
	var braking_help := 1.0
	if slip_vector.y > 0.3 and braking:
		braking_help = (1 + (braking_grip_multiplier * clampf(absf(slip_vector.y), 0.0, 1.0)))
	
	var crit_length := friction * (1.0 - slip_vector.y) * contact_patch * (0.5 * deflect)
	if crit_length >= contact_patch:
		force_vector.y = cornering_stiffness * slip_vector.y / (1.0 - slip_vector.y)
		force_vector.x = cornering_stiffness * slip_vector.x / (1.0 - slip_vector.y)
	else:
		var brushx := (1.0 - friction * (1.0 - slip_vector.y) * (0.25 * deflect)) * deflect
		force_vector.y = friction * current_longitudinal_grip_ratio * cornering_stiffness * slip_vector.y * brushx * braking_help * z_sign
		force_vector.x = friction * cornering_stiffness * slip_vector.x * brushx * (absf(slip_vector.x * current_lateral_grip_assist) + 1.0)
	
	if absf(force_vector.y) > absf(max_y_force):
		force_vector.y = max_y_force * signf(force_vector.y)
		limit_spin = true
	else:
		limit_spin = false
	
	if absf(force_vector.x) > max_x_force:
		force_vector.x = max_x_force * signf(force_vector.x)
	
	force_vector.y -= process_rolling_resistance() * signf(local_velocity.z)

func process_rolling_resistance() -> float:
	var rolling_resistance_coefficient := 0.005 + (0.5 * (0.01 + (0.0095 * pow(local_velocity.z * 0.036, 2))))
	return rolling_resistance_coefficient * spring_force * current_rolling_resistance

func get_reaction_torque() -> float:
	return force_vector.y * tire_radius

func get_friction(normal_force : float, surface : String) -> float:
	var surface_cof := 1.0
	if coefficient_of_friction.has(surface):
		surface_cof = coefficient_of_friction[surface]
	return surface_cof * normal_force - (normal_force / (tire_width * contact_patch * 0.2))
