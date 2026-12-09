extends SceneTree
## AI 难度档位调参工具：在沙漠图（菜单第一张，走全部分叉）上扫
## (安全系数 × 轮胎 grip)，量出每一组的圈速 / 峰值侧滑角 / 救援次数。
##
## 为什么要单独一个工具：难度档位是「安全系数 + 轮胎」两个轴一起动的，
## 而 AI 的弯道限速公式直接吃 car.max_lateral_accel
## （v = safety × √(a_lat × 半径)），所以「给对手更好的胎」等于同时
## 抬高了它敢开的速度 —— 抬过头轮胎就咬不住，峰值侧滑角直接冲到 30°。
## 手改一档跑一次门禁来回太慢，这里一次扫完整张表。
##
## 用法: godot --headless --fixed-fps 60 --path . -s res://tools/tune_ai_tier.gd
##
## 输出是「实测表」，不是建议值：改 scripts/game_difficulty.gd 的档位表之前
## 先在这里扫一遍，挑出「圈速比上一档快、峰值侧滑角 < 15°」的组合。

const Cases := preload("res://tools/gate_cases.gd")
const G := 9.8

## 基准能力（grip = 1.0 时实测）：横向 16.0 m/s²、制动 10.0 m/s²。
## grip 提高 → 轮胎摩擦系数等比提高 → 能力也等比提高，所以这两项都按 grip 缩放。
##
## 这两个数**跟着当前默认调教走**（见 VehicleTuning.capability）：
## 调教换了，车的横向 / 制动能力差很远，写死绝对值就扫出来一张没用的表。
static func base_lat_accel() -> float:
	return float(VehicleTuning.capability(VehicleTuning.default_id())["lat_accel"])


static func base_brake_decel() -> float:
	return float(VehicleTuning.capability(VehicleTuning.default_id())["brake_decel"])

## 扫描网格
##
## 三个轴一起扫，因为它们互相咬着：
##   · 直道极速上限 ms：决定进弯速度 → **侧滑角主要就是它决定的**
##     （实测 26 m/s → 峰值侧滑 11.6°，32 m/s → 23.9°，同样安全系数）
##   · 安全系数 sf：弯道限速的折算
##   · 轮胎 grip：横向能力，同时决定 AI 敢开多快
const MAX_SPEEDS := [24.0, 26.0, 28.0, 30.0]
const SAFETIES := [0.85, 0.90, 0.95]
const GRIPS := [1.00, 1.06]

## 侧滑角红线：超过就判打滑（跟 test_ai_safety.gd 同一个阈值）
const SLIP_LIMIT := 15.0

var _lib: MaterialLib
var _path: TrackPath
var _route: TrackRoute
var _world: Dictionary
var _body: StaticBody3D

var _frame := 0
var _budget := 0
var _case := 0
var _started := false
var _car: RallyCar
var _driver: AIDriver
var _slip_max := 0.0
var _min_speed := 999.0
var _wrap_frames: Array[int] = []
var _laps_seen := 0

## 当前这一组参数
var _cur_sf := 0.0
var _cur_grip := 0.0
var _cur_ms := 0.0


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	var built := Cases.build_world(Cases.menu_case("desert"), _lib)
	_path = built["path"]
	_world = built["world"]
	_route = _path.build_route(Cases.take_of({"take_all": true}, _path))

	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = _world["shape"]
	_body.add_child(cs)
	root.add_child(_body)

	print("=== AI 难度档位调参扫描（沙漠图，走全部分叉）===")
	print("  极速上限 × 安全系数 × grip；a_lat = %.1f×grip，a_brake = %.1f×grip" % [
		base_lat_accel(), base_brake_decel()])
	print("")
	print("  极速    安全系数    grip    整圈用时   峰值侧滑角   最低速   救援   判定")
	print("  " + "─".repeat(76))


func _start_case() -> void:
	var i := _case
	var n_sf := SAFETIES.size()
	var n_ms := MAX_SPEEDS.size()
	var sf: float = SAFETIES[i % n_sf]
	# 极速上限按这套调教自己的极速缩放（基准调教 = 漂移，极速 47 m/s）
	var speed_scale := float(VehicleTuning.capability(VehicleTuning.default_id())["top_speed"]) \
		/ GameDifficulty.REFERENCE_TOP_SPEED
	var ms: float = MAX_SPEEDS[(i / n_sf) % n_ms] * speed_scale
	var grip: float = GRIPS[i / (n_sf * n_ms)]
	_cur_sf = sf
	_cur_grip = grip
	_cur_ms = ms

	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state,
		_world["heights"], _world["res"], _world["world_size"], p.x, p.z)

	_car = CarFactory.build_default(_lib, "T")
	_car.grip = grip
	_car.max_lateral_accel = base_lat_accel() * grip
	_car.max_brake_decel = base_brake_decel() * grip
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)

	_driver = AIDriver.new()
	_driver.setup(_car, _route)
	_driver.active = true
	_driver.max_speed = ms
	_driver.safety_factor = sf
	root.add_child(_driver)

	_budget = _budget_frames()
	# 自检：速度剖面不能是空的（空了预算会算成天文数字，一组要跑半小时）
	var vmin := 1e9
	var vmax := 0.0
	var vsum := 0.0
	for k in _route.sample_count:
		var v := _driver.target_speed_at(k)
		vmin = minf(vmin, v)
		vmax = maxf(vmax, v)
		vsum += v
	print("    [组 %d] 极速 %.0f 安全系数 %.2f grip %.2f → 预算 %d 帧 (%.0f s)，剖面 %.1f~%.1f m/s（均值 %.1f）" % [
		_case + 1, _cur_ms, _cur_sf, _cur_grip, _budget, float(_budget) / 60.0,
		vmin, vmax, vsum / float(maxi(_route.sample_count, 1))])
	_slip_max = 0.0
	_min_speed = 999.0
	_wrap_frames.clear()
	_laps_seen = 0


## 跑测窗口：按速度剖面算理论用时，留 35% 余量 + 5 s（跟门禁同一套算法）
func _budget_frames() -> int:
	var t := 0.0
	var ds := _route.spacing()
	for i in _route.sample_count:
		t += ds / maxf(_driver.target_speed_at(i), 1.0)
	return int((t * 1.35 + 5.0) * 60.0)


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false
	if _frame < 5:
		return false

	if _car.slip_angle > _slip_max:
		_slip_max = _car.slip_angle
	if _frame > 60:
		_min_speed = minf(_min_speed, _car.speed)

	if _driver.laps_done > _laps_seen:
		_laps_seen = _driver.laps_done
		_wrap_frames.append(_frame)

	if _frame >= _budget:
		var lap_time := 0.0
		if _wrap_frames.size() >= 2:
			lap_time = float(_wrap_frames[-1] - _wrap_frames[-2]) / 60.0
		var rescues := _driver.recoveries
		var ok := rescues == 0 and _slip_max < SLIP_LIMIT and lap_time > 0.0
		print("  %5.0f     %.2f     %.2f    %6.1f s   %8.1f°   %5.2f   %3d   %s" % [
			_cur_ms, _cur_sf, _cur_grip, lap_time, _slip_max, _min_speed, rescues,
			"✓ 可用" if ok else "✗ 打滑/救援"])
		_case += 1
		if _case >= SAFETIES.size() * MAX_SPEEDS.size() * GRIPS.size():
			print("")
			print("  挑法：先滤掉 ✗（峰值侧滑角 ≥ %.0f° 或有救援），" % SLIP_LIMIT)
			print("  再在剩下的里面挑圈速最快的 —— 那是「对手最强但不打滑」的档位。")
			quit(0)
			return true
		_frame = 1
		_started = false
		_car.queue_free()
		_car = null
		_driver.queue_free()
		_driver = null
		return false
	return false
