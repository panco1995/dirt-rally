extends SceneTree
## AI 安全系数扫描：把「物理限速 × 安全系数」从保守扫到激进，
## 找出轮胎开始打滑（侧滑角暴涨）、AI 开始打转救不回来的临界点。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_safety.gd

const G := 9.8
const FRAMES := 2700
const FACTORS := [0.60, 0.70, 0.80, 0.85, 0.90, 0.95, 1.00]

var _field: TerrainField
var _path: TrackPath
var _world: Dictionary
var _body: StaticBody3D
var _lib: MaterialLib

var _frame := 0
var _case := 0
var _car: RallyCar
var _driver: AIDriver
var _yaw_hist: Array[float] = []
var _prev_yaw := 0.0
var _slip_max := 0.0
var _lat_g_max := 0.0
var _min_speed := 999.0
var _wrap_frames: Array[int] = []   ## 每次越过终点线的帧号
var _laps_seen := 0          ## 已经记过的过线次数（避免重复计数）
var _started := false
var _bad := 0              ## 不合格的安全系数档数


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	_field = TerrainField.new(20260901)
	_path = TrackPath.generate(_field, 20260901, 420, 95.0)
	_world = WorldGen.build_terrain(_field, _path, _lib, 320.0)

	# 这个工具所有用例共用同一张地形（只改安全系数），不存在多案例叠加地形的问题。
	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = _world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	print("=== AI 安全系数扫描（当前赛道）===")
	print("  系数   过线次数   整圈用时   峰值侧滑角   峰值横向g   最低速   救援   判定")


func _start_case() -> void:
	var idx := _path.sample_count - 8
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, _world["heights"], _world["res"], _world["world_size"], p.x, p.z)

	_car = CarFactory.build_car(_lib, Color(0.9, 0.22, 0.10), "T")
	_car.grip = 1.0
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)

	# 自检：物理空间里必须只有当前这一张地形。
	# 历史遗留的坑：切换用例时忘记移除上一张地形，多个种子的高度场会叠在同一个
	# 空间里，车实际开在最高的那张上 —— 测出来的「卡死」全是假的。
	var n_bodies := 0
	for c in root.get_children():
		if c is StaticBody3D:
			n_bodies += 1
	if n_bodies != 1:
		push_error("物理空间里有 %d 个地形体（应为 1）—— 测试结果不可信！" % n_bodies)
	_driver = AIDriver.new()
	_driver.setup(_car, _path)
	_driver.active = true
	_driver.max_speed = 26.0
	_driver.safety_factor = float(FACTORS[_case])
	root.add_child(_driver)

	_yaw_hist.clear()
	_prev_yaw = _yaw()
	_slip_max = 0.0
	_lat_g_max = 0.0
	_min_speed = 999.0
	_wrap_frames.clear()
	_laps_seen = 0


func _yaw() -> float:
	var b := _car.global_transform.basis
	return atan2(-b.z.x, -b.z.z)


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false
	if _frame < 5:
		return false

	# 横向 g：15 帧窗口，对带符号增量求和再取绝对值
	var yaw := _yaw()
	var d := yaw - _prev_yaw
	if d > PI:
		d -= TAU
	elif d < -PI:
		d += TAU
	_yaw_hist.append(d)
	if _yaw_hist.size() > 15:
		_yaw_hist.remove_at(0)
	_prev_yaw = yaw
	var sum_d := 0.0
	for dd in _yaw_hist:
		sum_d += dd
	var rate := absf(sum_d) * 60.0 / float(maxi(_yaw_hist.size(), 1))
	var lat_g := rate * _car.speed / G
	if lat_g > _lat_g_max:
		_lat_g_max = lat_g
	if _car.slip_angle > _slip_max:
		_slip_max = _car.slip_angle
	if _frame > 60:
		_min_speed = minf(_min_speed, _car.speed)

	# 跑完一圈的时刻：直接用驱动自己的 laps_done（它对每次过线都计数）。
	# 不要用「索引 < 30」当过线判据 —— 车从索引 412 发车，几秒内就跑到 30 号点，
	# 那个判据会在发车后几秒恒定命中，量出来的根本不是圈速。
	if _driver.laps_done > _laps_seen:
		_laps_seen = _driver.laps_done
		_wrap_frames.append(_frame)

	if _frame >= FRAMES:
		var sf := float(FACTORS[_case])
		# 整圈时间 = 连续两次过线之间的间隔（第一次过线是发车后的「不足整圈」）
		var lap_time := 0.0
		if _wrap_frames.size() >= 2:
			lap_time = float(_wrap_frames[-1] - _wrap_frames[-2]) / 60.0
		var rescues := _driver.recoveries
		var ok := rescues == 0 and _slip_max < 15.0 and lap_time > 0.0
		print("  %.2f  %6d   %6.1f s   %8.1f°   %7.2f g   %5.2f   %3d   %s" % [
			sf, _wrap_frames.size(), lap_time, _slip_max, _lat_g_max, _min_speed, rescues,
			"✓ 安全" if ok else "✗ 打滑/救援"])
		if not ok:
			_bad += 1
		_case += 1
		if _case >= FACTORS.size():
			print("")
			if _bad == 0:
				print("  >> 选安全系数：侧滑角 < 15° 且救援 0 次 的最大系数")
			else:
				print("  >>> %d / %d 档不合格" % [_bad, FACTORS.size()])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0 if _bad == 0 else 1)
			return true
		_frame = 1
		_started = false
		_car.queue_free()
		_car = null
		_driver.queue_free()
		_driver = null
		return false
	return false
