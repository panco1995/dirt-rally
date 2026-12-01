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
var _lap_count := 0
var _laps_seen := 0          ## 已经记过的过线次数（避免重复计数）
var _lap_frames: Array[int] = []   ## 每圈完成的帧号，用来算圈速
var _speed_sum := 0.0
var _speed_n := 0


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
	car.grip = 1.0
	var idx := path.sample_count - 8
	var p := path.points[idx]
	var tan := path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, world["heights"], world["res"], world["world_size"], p.x, p.z)
	car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), path.surface_normal(idx))
	root.add_child(car)

	driver = AIDriver.new()
	driver.setup(car, path)
	driver.active = true
	driver.max_speed = 26.0
	driver.safety_factor = 0.85
	root.add_child(driver)


func _process(delta: float) -> bool:
	_frame += 1
	if _frame < 30:
		return false

	var n := path.sample_count
	var idx := path.nearest_ahead(car.global_position.x, car.global_position.z, driver.target_index, 90)
	# 过线判定直接用驱动自己的 laps_done：
	# 测试自己按「索引窗口」判定会漏掉首次过线 —— 车从索引 412 发车，
	# 起步阶段目标索引一直停在 0~89 的窗口里，419→0 的回绕根本没被看见。
	if driver.laps_done > _laps_seen:
		_laps_seen = driver.laps_done
		_lap_count += 1
		_lap_frames.append(_frame)
	_max_index = maxi(_max_index, idx)

	if _frame > 60:
		_min_speed = minf(_min_speed, car.speed)
		_speed_sum += car.speed
		_speed_n += 1

	# 记录救援事件
	if driver.recoveries > _last_recoveries:
		_recover_log.append({"frame": _frame, "idx": idx, "speed": car.speed})
		_last_recoveries = driver.recoveries

	if _frame % 300 == 0:
		print("  帧%4d  速度=%5.1f  idx=%3d  救援=%d  圈=%d" % [
			_frame, car.speed, idx, driver.recoveries, _lap_count])


	if _frame > 2700:
		print("=== AI 驾驶稳定性汇总 ===")
		print("  模拟时长        : %.1f s (2700 帧)" % (2700.0 / 60.0))
		print("  过线次数        : %d" % _lap_count)
		print("  单圈用时        : %s" % _lap_times())
		print("  平均速度        : %.2f m/s（圈长 %.1f m）" % [
			_speed_sum / float(maxi(_speed_n, 1)), path.total_length])
		print("  最高到达 idx    : %d / %d" % [_max_index, n])
		print("  最低速度        : %.2f m/s" % _min_speed)
		print("  自动救援次数    : %d" % driver.recoveries)
		for r in _recover_log:
			print("     救援 @帧%-5d idx=%-4d 当时速度=%.2f" % [
				int(r["frame"]), int(r["idx"]), float(r["speed"])])
		var ok := driver.recoveries == 0 and _lap_count >= 1
		if ok:
			print("  >>> 通过：全程无卡死")
		else:
			print("  >>> 有卡死/救援记录")
		# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
		quit(0 if ok else 1)
		return true
	return false


## 每圈用时（秒）。第一次过线是从发车位置（索引 412）起算的「不足整圈」，
## 之后两次过线之间的间隔才是真正的整圈时间。
func _lap_times() -> String:
	if _lap_frames.is_empty():
		return "（无）"
	var parts: Array[String] = []
	for i in _lap_frames.size():
		if i == 0:
			parts.append("首次过线 %.1f s" % (_lap_frames[0] / 60.0))
		else:
			parts.append("整圈 %.1f s" % ((_lap_frames[i] - _lap_frames[i - 1]) / 60.0))
	return " / ".join(parts)
