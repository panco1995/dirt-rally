extends SceneTree
## AI 驾驶稳定性自检：用真实 AIDriver 跑赛道，统计卡死/救援次数与最慢速度。
## 用 --fixed-fps 60 保证每次运行完全一致，可用于回归对比。

var _frame := 0
var car: RallyCar
var driver: AIDriver
var field: TerrainField
var path: TrackPath
var world: Dictionary
var lib: MaterialLib

var _min_speed := 999.0
var _last_recoveries := 0
var _recover_log: Array = []
var _max_index := 0
var _prev_idx := 0
var _lap_count := 0


func _initialize() -> void:
	lib = MaterialLib.new(20260901)
	field = TerrainField.new(20260901)
	path = TrackPath.generate(field, 20260901, 420, 95.0)
	world = WorldGen.build_terrain(field, path, lib, 320.0)

	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	body.add_child(cs)
	root.add_child(body)

	car = CarFactory.build_car(lib, Color(0.9, 0.22, 0.10), "T")
	car.grip = 4.2
	var idx := path.sample_count - 8
	var p := path.points[idx]
	var tan := path.tangent_at(idx)
	var gy := WorldGen.sample_height(world["heights"], world["res"], world["world_size"], p.x, p.z)
	car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z))
	root.add_child(car)

	driver = AIDriver.new()
	driver.setup(car, path)
	driver.active = true
	driver.max_speed = 19.0
	driver.min_speed = 9.0
	root.add_child(driver)


func _process(delta: float) -> bool:
	_frame += 1
	if _frame < 30:
		return false

	var n := path.sample_count
	var idx := path.nearest_ahead(car.global_position.x, car.global_position.z, driver.target_index, 90)
	if idx < _prev_idx and (_prev_idx - idx) > n / 2:
		_lap_count += 1
	_prev_idx = idx
	_max_index = maxi(_max_index, idx)

	if _frame > 60:
		_min_speed = minf(_min_speed, car.speed)

	# 记录救援事件
	if driver.recoveries > _last_recoveries:
		_recover_log.append({"frame": _frame, "idx": idx, "speed": car.speed})
		_last_recoveries = driver.recoveries

	if _frame % 300 == 0:
		print("  帧%4d  速度=%5.1f  idx=%3d  救援=%d  圈=%d" % [
			_frame, car.speed, idx, driver.recoveries, _lap_count])

	# 卡死前后逐帧体检：偏航角误差 / 离中线距离 / 侧倾
	if _frame >= 840 and _frame <= 1000 and _frame % 10 == 0:
		path.nearest(car.global_position.x, car.global_position.z)
		var tan := path.tangent_at(path.last_index)
		var fwd := -car.global_transform.basis.z
		fwd.y = 0.0
		if fwd.length_squared() > 0.0001:
			fwd = fwd.normalized()
		var head_err := rad_to_deg(acos(clampf(fwd.dot(tan), -1.0, 1.0)))
		var tilt := car.global_transform.basis.y.dot(Vector3.UP)
		print("    帧%4d 速度=%5.2f 偏中线=%5.2f 航向误差=%6.1f° 侧倾cos=%5.2f idx=%3d" % [
			_frame, car.speed, path.last_dist, head_err, tilt, idx])

	if _frame > 2700:
		print("=== AI 驾驶稳定性汇总 ===")
		print("  模拟时长        : %.1f s (2700 帧)" % (2700.0 / 60.0))
		print("  跑完圈数        : %d" % _lap_count)
		print("  最高到达 idx    : %d / %d" % [_max_index, n])
		print("  最低速度        : %.2f m/s" % _min_speed)
		print("  自动救援次数    : %d" % driver.recoveries)
		for r in _recover_log:
			print("     救援 @帧%-5d idx=%-4d 当时速度=%.2f" % [
				int(r["frame"]), int(r["idx"]), float(r["speed"])])
		if driver.recoveries == 0 and _lap_count >= 1:
			print("  >>> 通过：全程无卡死")
		else:
			print("  >>> 有卡死/救援记录")
		quit()
		return true
	return false
