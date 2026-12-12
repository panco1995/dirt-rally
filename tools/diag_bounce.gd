extends SceneTree
## 诊断脚本（不是门禁）：量化「从高处落地 → 弹起来一抖一抖 → 容易翻车」。
##
## 回答三个问题：
##   1. 是不是车太轻导致的？   → 同一落差下换三档车重，看响应差多少
##   2. 弹起来的能量从哪来？   → 逐帧记悬挂压缩量 / 弹簧力 / 压穿深度
##   3. 为什么会翻？           → 换落地姿态（点头 / 抬尾 / 侧倾），看俯仰侧倾和底盘蹭地
##
## 跟 tools/test_landing.gd（门禁）的区别：门禁只判「陷深 / 回弹 / 卡死」，
## 这里出**过程数据**，用来定位是哪个环节在抖。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/diag_bounce.gd

## 落差（米）：跳板高度 TrackPath.JUMP_HEIGHT
const DROP := 1.4
## 落地后观察帧数（60 fps → 4 秒）
const SETTLE := 240

## 用例表。
##
## 车重档位：GEVP 的弹簧刚度是**从车重推出来的**
## （calculate_spring_rate：weight / 目标压缩量），所以车重变了悬挂也跟着变，
## 这几档对比就是看「车重这个变量到底有没有杠杆」。
##
## 姿态档位：现实里从跳板飞出来就是这个姿态。
## Godot 里绕 X 轴**正**转 = 车头抬起，所以「车头朝下」用负值。
const CASES := [
	{"tag": "750 kg  (半重) · 四轮平落", "mass": 750.0, "pitch": 0.0, "roll": 0.0},
	{"tag": "1500 kg (默认) · 四轮平落", "mass": 1500.0, "pitch": 0.0, "roll": 0.0, "trace": true},
	{"tag": "3000 kg (双倍) · 四轮平落", "mass": 3000.0, "pitch": 0.0, "roll": 0.0},
	{"tag": "1500 kg · 车头朝下 12°", "mass": 1500.0, "pitch": -0.21, "roll": 0.0},
	{"tag": "1500 kg · 车头翘起 12°", "mass": 1500.0, "pitch": 0.21, "roll": 0.0},
	{"tag": "1500 kg · 侧倾 10°", "mass": 1500.0, "pitch": 0.0, "roll": 0.18},
]

var _car: RallyCar = null
var _wheels: Array = []
var _case := 0
var _phase := 0        ## 0=下落 1=记录
var _frame := 0
var _rec: Array = []
var _trace: Array = []
var _touch_v := 0.0    ## 触地瞬间的垂直速度
var _chassis_size := Vector3.ONE
var _chassis_pos := Vector3.ZERO


func _initialize() -> void:
	print("=== 落地抖动诊断 ===")
	print("  落差 %.1f m（跳板高度量级）" % DROP)
	print("")

	# 地面碰撞体：顶面 y = 0（跟 test_landing.gd 一致）
	var ground := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(400.0, 4.0, 400.0)
	cs.shape = box
	cs.position = Vector3(0.0, -2.0, 0.0)
	ground.add_child(cs)
	root.add_child(ground)

	_start_case(0)


## 起一档用例。
##
## 一次只放一台车：几台车同时在场会互相撞，测出来的全是碰撞数据。
func _start_case(idx: int) -> void:
	if _car != null:
		root.remove_child(_car)
		_car.queue_free()
	_car = null
	_wheels = []

	var c: Dictionary = CASES[idx]
	_car = CarFactory.build_default(MaterialLib.new(20260901), "P")
	# 车重必须在入树**之前**改：GEVP 的 initialize()（_ready 里）按
	# vehicle_mass 算弹簧刚度、阻尼和刚体质量，入树后就来不及了。
	_car.vehicle_mass = float(c["mass"])
	root.add_child(_car)
	_wheels = [_car.front_left_wheel, _car.front_right_wheel,
		_car.rear_left_wheel, _car.rear_right_wheel]

	# 底盘碰撞盒（CarFactory 里那个 BoxShape3D）：落地翻车多半是它蹭地
	var shape_node := _car.get_node_or_null("BodyShape") as CollisionShape3D
	if shape_node != null:
		_chassis_size = (shape_node.shape as BoxShape3D).size
		_chassis_pos = shape_node.position

	_rec.clear()
	_trace.clear()
	_frame = 0
	_phase = 0
	_car.reset_to_basis(Vector3(0.0, DROP, 0.0),
		Basis.from_euler(Vector3(float(c["pitch"]), 0.0, float(c["roll"]))))
	_car.linear_velocity = Vector3.ZERO
	_car.angular_velocity = Vector3.ZERO


func _process(_delta: float) -> bool:
	if _car == null:
		return true
	_frame += 1

	var touching := 0
	for w: Wheel in _wheels:
		if w.last_collider != null:
			touching += 1

	if _phase == 0:
		if touching > 0:
			_phase = 1
			_frame = 0
			_touch_v = _car.linear_velocity.y
			_record(true)
		elif _frame > 600:
			print("  ✗ 落差 %.1f m：车根本没落地" % DROP)
			_next()
		return false

	_record(false)
	if _frame >= SETTLE:
		_report()
		_next()
	return false


## 底盘碰撞盒最低角离地高度（米）。负数 = 底盘蹭地了。
func _chassis_clearance() -> float:
	var xf := _car.global_transform
	var h := _chassis_size * 0.5
	var low := INF
	for sx in [-1.0, 1.0]:
		for sy in [-1.0, 1.0]:
			for sz in [-1.0, 1.0]:
				var corner := _chassis_pos + Vector3(h.x * sx, h.y * sy, h.z * sz)
				low = minf(low, (xf * corner).y)
	return low


func _record(touchdown: bool) -> void:
	var e := _car.global_transform.basis.get_euler()
	var comp := PackedFloat32Array()
	var force := PackedFloat32Array()
	for w: Wheel in _wheels:
		comp.append((w.spring_length - w.spring_current_length) * 1000.0)
		force.append(w.spring_force)
	_rec.append({
		"y": _car.global_position.y,
		"vy": _car.linear_velocity.y,
		"pitch": rad_to_deg(e.x),
		"roll": rad_to_deg(e.z),
		"w": _car.angular_velocity.length(),
		"comp": comp,
		"force": force,
		"clear": _chassis_clearance(),
	})
	if _frame <= 24:
		_trace.append({
			"y": _car.global_position.y,
			"vy": _car.linear_velocity.y,
			"pitch": rad_to_deg(e.x),
			"roll": rad_to_deg(e.z),
			"comp": comp,
			"force": force,
			"td": touchdown,
		})


func _report() -> void:
	var min_y := INF
	var max_y := -INF
	var min_pitch := 0.0
	var max_pitch := 0.0
	var min_roll := 0.0
	var max_roll := 0.0
	var max_w := 0.0
	var hops := 0
	var prev_vy := 0.0
	var settle := -1
	var quiet := 0
	var max_comp := 0.0
	var bottom_frames := 0
	var bottom_wheels := 0
	var min_clear := INF
	var chassis_frames := 0
	var peak_force := 0.0
	var peak_frame := -1

	for i in _rec.size():
		var r: Dictionary = _rec[i]
		min_y = minf(min_y, r["y"])
		max_y = maxf(max_y, r["y"])
		min_pitch = minf(min_pitch, r["pitch"])
		max_pitch = maxf(max_pitch, r["pitch"])
		min_roll = minf(min_roll, r["roll"])
		max_roll = maxf(max_roll, r["roll"])
		max_w = maxf(max_w, r["w"])
		min_clear = minf(min_clear, r["clear"])
		if r["clear"] < 0.0:
			chassis_frames += 1
		# 垂直速度变号 = 弹了一下
		var vy: float = r["vy"]
		if i > 0 and prev_vy < -0.05 and vy > 0.05:
			hops += 1
		prev_vy = vy
		if settle < 0:
			if absf(vy) < 0.05:
				quiet += 1
				if quiet >= 30:
					settle = i
			else:
				quiet = 0
		# 压穿（悬挂行程用完）
		var comp: PackedFloat32Array = r["comp"]
		var bo := 0
		for c in comp:
			max_comp = maxf(max_comp, c)
			if c >= 149.5:
				bo += 1
		for f: float in r["force"]:
			if f > peak_force:
				peak_force = f
				peak_frame = i
		if bo > 0:
			bottom_frames += 1
			bottom_wheels = maxi(bottom_wheels, bo)

	var c: Dictionary = CASES[_case]
	print("── %s ──" % str(c["tag"]))
	print("  触地 %.2f m/s   回弹 %.3f m   弹跳 %d 次   稳定 %s" % [
		-_touch_v, max_y - min_y, hops,
		("%.2f s" % (settle / 60.0)) if settle >= 0 else "未稳定"])
	print("  俯仰 %.1f°~%.1f°   侧倾 %.1f°~%.1f°   角速度峰 %.2f rad/s   最低车身 %.3f m" % [
		min_pitch, max_pitch, min_roll, max_roll, max_w, min_y])
	print("  悬挂压缩峰 %.0f mm   压穿 %d 帧（同 %d 轮）   单轮弹簧力峰 %.0f kN（第 %d 帧）   底盘最低离地 %.3f m（蹭地 %d 帧）" % [
		max_comp, bottom_frames, bottom_wheels, peak_force / 1000.0, peak_frame,
		min_clear, chassis_frames])
	print("")

	# 默认档位打一份逐帧明细：看弹起来的时候弹簧力怎么跳的
	if c.get("trace", false):
		print("  逐帧明细（落地后前 24 帧，压缩量 mm / 弹簧力 kN）")
		print("    帧   车身 y    vy      俯仰    侧倾    压缩量(4 轮)                弹簧力(4 轮, kN)")
		var n := 0
		for t: Dictionary in _trace:
			var comp: PackedFloat32Array = t["comp"]
			var force: PackedFloat32Array = t["force"]
			var cs := ""
			for cc in comp:
				cs += "%6.1f" % cc
			var fs := ""
			for f in force:
				fs += "%6.1f" % (f / 1000.0)
			print("    %3d %+7.3f %+6.2f %+7.2f %+7.2f  %s  %s%s" % [
				n, t["y"], t["vy"], t["pitch"], t["roll"], cs, fs,
				"   ← 触地" if t["td"] else ""])
			n += 1
		print("")


func _next() -> void:
	_case += 1
	if _case >= CASES.size():
		print("=== 完 ===")
		quit(0)
		return
	_start_case(_case)
