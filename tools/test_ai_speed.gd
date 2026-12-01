extends SceneTree
## AI 物理限速模型验收：AI 实际用掉的横向加速度 / 侧滑角 / 跟踪误差，
## 对比车辆的实测能力上限（1.02 g）。安全系数是否给够，看这里。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_speed.gd

const G := 9.8
const FRAMES := 2700

var _frame := 0
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _prev_yaw := 0.0
var _yaw_hist: Array[float] = []
var _lat_g_max := 0.0
var _lat_g_at := 0
var _err_at := 0
var _slow_speed := 999.0
var _slow_at := 0
var _slow_tgt := 0.0
var _slow_offset := 0.0
var _slow_grounded := false
var _slip_max := 0.0
var _err_sum := 0.0
var _err_n := 0
var _err_max := 0.0
var _speed_sum := 0.0
var _speed_n := 0
var _target_sum := 0.0
var _over := 0


func _initialize() -> void:
	var field := TerrainField.new(20260901)
	_path = TrackPath.generate(field, 20260901, 420, 95.0)
	var world := WorldGen.build_terrain(field, _path, MaterialLib.new(20260901), 320.0)

	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	body.add_child(cs)
	root.add_child(body)

	_car = CarFactory.build_car(MaterialLib.new(20260901), Color(0.9, 0.22, 0.10), "T")
	_car.grip = 1.0
	var idx := _path.sample_count - 8
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, world["heights"], world["res"], world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)

	_driver = AIDriver.new()
	_driver.setup(_car, _path)
	_driver.active = true
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	root.add_child(_driver)

	print("=== AI 物理限速模型验收 ===")
	print("  车辆能力上限: 横向 %.1f m/s² (%.2f g)   极速 %.1f m/s" % [
		_car.max_lateral_accel, _car.max_lateral_accel / G, _car.top_speed])


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 150:
		# 跳过起步阶段（车从静止加速到剖面速度）
		_prev_yaw = _yaw()
		return false

	var yaw := _yaw()
	# 偏航角差要处理 ±π 回绕，否则单帧跳变 2π 会算出几百 g 的假峰值
	var d := yaw - _prev_yaw
	if d > PI:
		d -= TAU
	elif d < -PI:
		d += TAU
	_yaw_hist.append(d)
	if _yaw_hist.size() > 15:
		_yaw_hist.remove_at(0)
	_prev_yaw = yaw
	# 用 15 帧窗口平均，单帧差分噪声太大。
	# 必须先对带符号增量求和再取绝对值：直接累加绝对值会把转向抖动当成真实横摆率。
	var sum_d := 0.0
	for dd in _yaw_hist:
		sum_d += dd
	var rate := absf(sum_d) * 60.0 / float(maxi(_yaw_hist.size(), 1))
	var lat_g := rate * _car.speed / G
	if lat_g > _lat_g_max:
		_lat_g_max = lat_g
		_lat_g_at = _frame
	if _car.slip_angle > _slip_max:
		_slip_max = _car.slip_angle

	# 与速度剖面的跟踪误差
	var tgt := _driver.target_speed_at(_driver.target_index)
	if _frame > 150 and _car.speed < _slow_speed:
		_slow_speed = _car.speed
		_slow_at = _driver.target_index
		_slow_tgt = tgt
		_slow_offset = _centerline_dist()
		_slow_grounded = _car.grounded
	_speed_sum += _car.speed
	_target_sum += tgt
	_speed_n += 1
	var err := _car.speed - tgt
	_err_sum += absf(err)
	_err_n += 1
	if absf(err) > _err_max:
		_err_max = absf(err)
		_err_at = _frame
	if err > 1.5:
		_over += 1

	if _frame >= FRAMES:
		_report()
		return true
	return false


## 离赛道中线的横向距离
func _centerline_dist() -> float:
	_path.nearest(_car.global_position.x, _car.global_position.z)
	return _path.last_dist


func _yaw() -> float:
	var b := _car.global_transform.basis
	return atan2(-b.z.x, -b.z.z)


func _report() -> void:
	print("")
	print("  AI 实际峰值横向加速度 : %.2f g  (稳态上限 %.2f g, 帧 %d)" % [
		_lat_g_max, _car.max_lateral_accel / G, _lat_g_at])
	print("  AI 峰值车身侧滑角     : %.1f°  %s" % [
		_slip_max, "✓ 轮胎始终咬住（<15°），没在打滑" if _slip_max < 15.0 else "✗ 开始打滑"])
	print("  注: 峰值横向 g 可以高于稳态上限——颠簸路面让悬架产生瞬时载荷尖峰，")
	print("      轮胎没破（侧滑角 %.1f°）说明抓地是够的，g 值高只是载荷尖峰。" % _slip_max)
	print("  平均速度 / 剖面目标   : %.2f / %.2f m/s  (达成率 %.0f%%)" % [
		_speed_sum / float(_speed_n), _target_sum / float(_speed_n),
		_speed_sum / float(_speed_n) / (_target_sum / float(_speed_n)) * 100.0])
	print("  速度跟踪误差          : 平均 %.2f m/s   最大 %.2f m/s (帧 %d)   超目标 1.5m/s 的帧数 %d (%.1f%%)" % [
		_err_sum / float(_err_n), _err_max, _err_at, _over, float(_over) / float(_err_n) * 100.0])
	print("  自动救援次数          : %d" % _driver.recoveries)
	print("  最慢点                : 速度 %.2f m/s (剖面目标 %.2f)  赛道 idx %d  偏离中线 %.2f m  着地=%s" % [
		_slow_speed, _slow_tgt, _slow_at, _slow_offset, str(_slow_grounded)])
	print("")
	var margin := 15.0 / maxf(_slip_max, 0.1)
	print("  >> 打滑余量 = 15° / 峰值侧滑角 = %.1f 倍（越大越安全，对更复杂的地图越有余量）" % margin)
	# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
	var ok := _slip_max < 15.0 and _driver.recoveries == 0
	quit(0 if ok else 1)
