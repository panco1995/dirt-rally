extends SceneTree
## AI 安全系数扫描：把「物理限速 × 安全系数」从保守扫到激进，
## 找出轮胎开始打滑（侧滑角暴涨）、AI 开始打转救不回来的临界点。
##
## 这个门禁同时承担了原 test_ai_speed.gd 的职责（AI 物理限速模型验收）：
## 安全系数扫描里本来就有一档是游戏实际用的 0.85，所以限速模型的验收
## 不用再单独跑一个脚本 —— 跟踪误差 / 达成率在每一档都一并量出来。
##
## 后半段是**难度档位验收**：游戏里的三档难度各自跑一整圈，
## 判据是「每档都能跑完、不打滑、不救援」+「难度越高圈速越快」。
## 难度只动 AI 的参数（见 GameDifficulty），所以这几档必须单独验 ——
## 调参时手一抖把困难档的安全系数推到打滑线以上，整场比赛就变成 AI 反复翻车，
## 而看截图完全看不出来。
##
## 判据：
##   零救援 + 峰值侧滑角 < 15°（轮胎没破）+ 跑出整圈时间
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_ai_safety.gd

## 用例：沙漠图（菜单第一张）的赛道 + 地形。所有安全系数档共用同一张地形。
const Cases := preload("res://tools/gate_cases.gd")
const G := 9.8
const FACTORS := [0.60, 0.70, 0.80, 0.85, 0.90, 0.95, 1.00]

## 游戏实际使用的安全系数（main.gd 给 AI 车设的值）
const GAME_FACTOR := 0.85

var _phase := 0          ## 0 = 安全系数扫描  1 = 难度档位验收
var _tier := 0           ## 难度档位下标（阶段 1 用）
var _tier_laps: Array[float] = []   ## 各档实测圈速（阶段 1 用）

var _path: TrackPath
var _route: TrackRoute
var _world: Dictionary
var _body: StaticBody3D
var _lib: MaterialLib

var _frame := 0
var _case := 0
var _budget := 0           ## 这一档跑多少帧（按该档的速度剖面算，见 _budget_frames）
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

# --- 限速模型验收（原 test_ai_speed.gd 的职责）---
var _speed_sum := 0.0       ## 实际速度累加
var _speed_n := 0
var _target_sum := 0.0      ## 剖面目标速度累加
var _err_sum := 0.0         ## |实际 - 目标| 累加
var _err_n := 0
var _err_max := 0.0
var _slow_speed := 999.0    ## 全程最慢点
var _slow_tgt := 0.0
var _slow_offset := 0.0     ## 最慢点偏离中线多少米
var _slow_grounded := false
var _over := 0              ## 超目标 1.5 m/s 的帧数


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	var built := Cases.build_world(Cases.menu_case("desert"), _lib)
	_path = built["path"]
	_world = built["world"]
	# 走全部分叉：分叉是「更短但更急」的近道，安全系数要按最难的路来扫
	_route = _path.build_route(Cases.take_of({"take_all": true}, _path))

	# 这个工具所有用例共用同一张地形（只改安全系数），不存在多案例叠加地形的问题。
	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = _world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	print("=== AI 安全系数扫描（沙漠图，走全部分叉）===")
	print("  系数   过线次数   整圈用时   峰值侧滑角   峰值横向g   最低速   救援   跑测窗口   判定")
	print("  （游戏实际用 %.2f 那一档会额外打印「限速模型验收」：跟踪误差 / 达成率 / 最慢点）" % GAME_FACTOR)


func _start_case() -> void:
	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state, _world["heights"], _world["res"], _world["world_size"], p.x, p.z)

	# 参数：阶段 0 只扫安全系数；阶段 1 直接用难度档位表里的全套参数
	# （极速上限 + 安全系数 + 轮胎），跟游戏里真正用的值一致。
	var ms := 26.0
	var sf := float(FACTORS[_case])
	var grip := RallyCar.DEFAULT_GRIP
	var a_lat := 11.7
	var a_brake := 11.7
	if _phase == 1:
		# 难度档给的是**倍率**，绝对值来自这套调教自己的实测能力
		# （见 VehicleTuning.capability 与 GameDifficulty 的倍率换算）
		var cap := VehicleTuning.capability(VehicleTuning.default_id())
		sf = GameDifficulty.ai_safety(_tier)
		ms = float(cap["top_speed"]) * GameDifficulty.ai_max_speed_ratio(_tier)
		grip = GameDifficulty.ai_grip(_tier)
		a_lat = float(cap["lat_accel"]) * GameDifficulty.ai_lat_accel_ratio(_tier)
		a_brake = float(cap["brake_decel"]) * GameDifficulty.ai_brake_decel_ratio(_tier)

	_car = CarFactory.build_default(_lib, "T")
	_car.grip = grip
	_car.max_lateral_accel = a_lat
	_car.max_brake_decel = a_brake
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
	_driver.setup(_car, _route)
	_driver.active = true
	_driver.max_speed = ms
	_driver.safety_factor = sf
	root.add_child(_driver)
	_budget = _budget_frames()

	_yaw_hist.clear()
	_prev_yaw = _yaw()
	_slip_max = 0.0
	_lat_g_max = 0.0
	_min_speed = 999.0
	_wrap_frames.clear()
	_laps_seen = 0
	_speed_sum = 0.0
	_speed_n = 0
	_target_sum = 0.0
	_err_sum = 0.0
	_err_n = 0
	_err_max = 0.0
	_slow_speed = 999.0
	_slow_tgt = 0.0
	_slow_offset = 0.0
	_slow_grounded = false
	_over = 0


## 这一档要跑多少帧：按该档的速度剖面累加「每段距离 / 目标速度」得到跑完 1 圈的理论用时，
## 再留 35% 余量 + 5 s（跟 test_ai_seeds 同一套算法）。
##
## 为什么不能写死帧数：安全系数越低圈速越慢 —— 0.85 档跑完一圈约 50 s，
## 0.60 档要 80 s 以上。写死 60 s 的话，0.60 档在窗口内只过线 1 次，
## 量不出整圈用时（lap_time = 0），于是被判成「打滑/救援」——
## 那其实是「没跑完」，不是打滑。这种假红比漏报更坏。
func _budget_frames() -> int:
	var t := 0.0
	var ds := _route.spacing()
	for i in _route.sample_count:
		t += ds / maxf(_driver.target_speed_at(i), 1.0)
	return int((t * 1.35 + 5.0) * 60.0)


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

	# --- 限速模型验收：AI 实际速度 vs 剖面目标速度 ---
	# 跳过起步阶段（车从静止加速到剖面速度），前 150 帧的误差全是起步，
	# 不是限速模型的锅。
	if _frame > 150:
		var tgt := _driver.target_speed_at(_driver.target_index)
		if _car.speed < _slow_speed:
			_slow_speed = _car.speed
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
		if err > 1.5:
			_over += 1

	# 跑完一圈的时刻：直接用驱动自己的 laps_done（它对每次过线都计数）。
	# 不要用「索引 < 30」当过线判据 —— 车从索引 412 发车，几秒内就跑到 30 号点，
	# 那个判据会在发车后几秒恒定命中，量出来的根本不是圈速。
	if _driver.laps_done > _laps_seen:
		_laps_seen = _driver.laps_done
		_wrap_frames.append(_frame)

	if _frame >= _budget:
		# 整圈时间 = 连续两次过线之间的间隔（第一次过线是发车后的「不足整圈」）
		var lap_time := 0.0
		if _wrap_frames.size() >= 2:
			lap_time = float(_wrap_frames[-1] - _wrap_frames[-2]) / 60.0
		var rescues := _driver.recoveries
		var ok := rescues == 0 and _slip_max < 15.0 and lap_time > 0.0
		if _phase == 0:
			var sf := float(FACTORS[_case])
			print("  %.2f  %6d   %6.1f s   %8.1f°   %7.2f g   %5.2f   %3d   %5.0f s   %s" % [
				sf, _wrap_frames.size(), lap_time, _slip_max, _lat_g_max, _min_speed, rescues,
				float(_budget) / 60.0,
				"✓ 安全" if ok else "✗ 打滑/救援"])
			if not ok:
				_bad += 1
			# 游戏实际用的那一档，额外打印限速模型的验收数据
			if is_equal_approx(sf, GAME_FACTOR):
				_report_limit_model(lap_time)
			_case += 1
			if _case >= FACTORS.size():
				print("")
				if _bad == 0:
					print("  >> 选安全系数：侧滑角 < 15° 且救援 0 次 的最大系数")
				else:
					print("  >>> %d / %d 档不合格" % [_bad, FACTORS.size()])
				# 因子扫描跑完 → 接着验难度三档
				_phase = 1
				_case = 0
				_tier = 0
				_tier_laps.clear()
				print("")
				print("=== 难度档位验收（三档各跑一整圈，用的就是游戏里那套参数）===")
				print("  档位      极速上限  安全系数   grip   横向g   整圈用时   峰值侧滑角   救援   判定")
				_frame = 1
				_started = false
				_car.queue_free()
				_car = null
				_driver.queue_free()
				_driver = null
				return false
		else:
			# 难度档位：每档都要能跑完、不打滑、不救援
			_tier_laps.append(lap_time)
			var names := ["简单", "中等", "困难"]
			# 横向 g 那一列要印**这台车实际拿到的**横向能力
			# （调教实测值 × 难度倍率），不是难度档里那个基准绝对值。
			var cap := VehicleTuning.capability(VehicleTuning.default_id())
			print("  %-4s   %6.1f   %5.2f   %5.2f   %5.2f   %7.1f s   %8.1f°   %3d   %s" % [
				names[_tier], float(cap["top_speed"]) \
					* GameDifficulty.ai_max_speed_ratio(_tier), GameDifficulty.ai_safety(_tier),
				GameDifficulty.ai_grip(_tier), float(cap["lat_accel"]) \
					* GameDifficulty.ai_lat_accel_ratio(_tier) / G,
				lap_time, _slip_max, rescues, "✓ 安全" if ok else "✗ 打滑/救援"])
			if not ok:
				_bad += 1
			_tier += 1
			if _tier >= GameDifficulty.count():
				# 难度必须真的分出快慢：简单最慢、困难最快，而且不能是「一样的」
				for i in range(1, _tier_laps.size()):
					if not _tier_laps[i] < _tier_laps[i - 1]:
						_bad += 1
						print("  ✗ 难度 %d 的圈速 %.1f s 没有比上一档（%.1f s）快 —— 三档没分出快慢" % [
							i, _tier_laps[i], _tier_laps[i - 1]])
				print("")
				if _bad == 0:
					print("  >> 三档难度都能跑完圈，且圈速依次递减：%.1f / %.1f / %.1f s" % [
						_tier_laps[0], _tier_laps[1], _tier_laps[2]])
				else:
					print("  >>> %d 项不合格" % _bad)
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


## 离赛道中线的横向距离
func _centerline_dist() -> float:
	_path.nearest(_car.global_position.x, _car.global_position.z)
	return _path.last_dist


## 游戏实际用的安全系数那一档的限速模型验收报告
## （原先由单独的 test_ai_speed.gd 负责，现在随扫描一并输出）
func _report_limit_model(lap_time: float) -> void:
	var n := maxi(_speed_n, 1)
	var avg_speed := _speed_sum / float(n)
	var avg_target := _target_sum / float(n)
	print("")
	print("  === AI 物理限速模型验收（安全系数 %.2f，游戏实际使用）===" % GAME_FACTOR)
	print("  车辆能力上限: 横向 %.1f m/s² (%.2f g)   极速 %.1f m/s" % [
		_car.max_lateral_accel, _car.max_lateral_accel / G, _car.top_speed])
	print("  实际峰值横向加速度 : %.2f g  (稳态上限 %.2f g)" % [
		_lat_g_max, _car.max_lateral_accel / G])
	print("  峰值车身侧滑角     : %.1f°  %s" % [
		_slip_max, "✓ 轮胎始终咬住（<15°），没在打滑" if _slip_max < 15.0 else "✗ 开始打滑"])
	print("  注: 峰值横向 g 可以高于稳态上限——颠簸路面让悬架产生瞬时载荷尖峰，")
	print("      轮胎没破（侧滑角 %.1f°）说明抓地是够的，g 值高只是载荷尖峰。" % _slip_max)
	print("  平均速度 / 剖面目标   : %.2f / %.2f m/s  (达成率 %.0f%%)" % [
		avg_speed, avg_target, avg_speed / maxf(avg_target, 0.001) * 100.0])
	print("  速度跟踪误差          : 平均 %.2f m/s   最大 %.2f m/s   超目标 1.5m/s 的帧数 %d (%.1f%%)" % [
		_err_sum / float(maxi(_err_n, 1)), _err_max, _over, float(_over) / float(maxi(_err_n, 1)) * 100.0])
	print("  最慢点                : 速度 %.2f m/s (剖面目标 %.2f)  偏离中线 %.2f m  着地=%s" % [
		_slow_speed, _slow_tgt, _slow_offset, str(_slow_grounded)])
	print("  整圈时间              : %.1f s" % lap_time)
	print("  >> 打滑余量 = 15° / 峰值侧滑角 = %.1f 倍（越大越安全，对更复杂的地图越有余量）" % (
		15.0 / maxf(_slip_max, 0.1)))
	print("")
