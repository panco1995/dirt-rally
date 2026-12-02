extends SceneTree
## 音效层量化验收：音量映射曲线 + 实车侧滑角 / 砂砾滚动音 / 撞击检测。
## 用 --fixed-fps 60 运行，保证每次结果完全一致。
##
## 验收口径：
##   1. 静态映射：侧滑角 → 胎噪音量 必须命中 0°/-60dB、8°/-20dB、30°/-6dB
##   2. 实车：直行时侧滑角 < 3°（胎噪静音），手刹甩尾时侧滑角 > 20°（胎噪 ≥ -20dB）
##   3. 砂砾音：随速度单调上升
##   4. 撞击：撞墙必须触发 impact 信号、强度 > 0.3、且撞击音真的播了
##
## 退出码：失败时 quit(1)，CI 靠它判红（Godot 的 quit() 默认返回 0）。
## 音效层的故障是「静默」的 —— 映射曲线错了、撞击音不播，游戏不会报错，
## 只有玩家听出来。这类东西必须靠门禁拦，不能靠人耳。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/diag_audio.gd

const PASS := "  ✓"
const FAIL := "  ✗"

const F_DRIFT_START := 230    ## 开始手刹甩尾的帧
const F_DRIFT_END := 350      ## 结束甩尾的帧
const F_WALL_START := 360     ## 开始撞墙的帧
const F_WALL_END := 700       ## 撞墙测试结束帧

var _frame := 0
var _car: RallyCar
var _fx: AudioFx
var _hits: Array = []
var _straight_slip := 0.0
var _straight_slip_n := 0
var _straight_skid_db := -60.0
var _drift_slip := 0.0
var _drift_skid_db := -60.0
var _gravel_samples: Array = []
var _failures := 0


func _initialize() -> void:
	# ---- 静态映射断言 ----
	print("=== 1. 音量映射曲线 ===")
	_check(AudioFx.slip_db_for(0.0) == -60.0, "侧滑 0°  → %6.1f dB (期望 -60)" % AudioFx.slip_db_for(0.0))
	_check(AudioFx.slip_db_for(2.0) == -60.0, "侧滑 2°  → %6.1f dB (期望 -60)" % AudioFx.slip_db_for(2.0))
	_check(AudioFx.slip_db_for(8.0) == -20.0, "侧滑 8°  → %6.1f dB (期望 -20)" % AudioFx.slip_db_for(8.0))
	_check(AudioFx.slip_db_for(30.0) == -6.0, "侧滑 30° → %6.1f dB (期望  -6)" % AudioFx.slip_db_for(30.0))
	_check(AudioFx.slip_db_for(60.0) == -6.0, "侧滑 60° → %6.1f dB (期望  -6，饱和)" % AudioFx.slip_db_for(60.0))
	_check(AudioFx.gravel_db_for(0.0) == -30.0, "车速 0 m/s → %6.1f dB (期望 -30)" % AudioFx.gravel_db_for(0.0))
	_check(AudioFx.gravel_db_for(30.0) == -8.0, "车速 30 m/s→ %6.1f dB (期望  -8)" % AudioFx.gravel_db_for(30.0))
	_check(AudioFx.gravel_db_for(60.0) == -8.0, "车速 60 m/s→ %6.1f dB (期望  -8，饱和)" % AudioFx.gravel_db_for(60.0))

	# ---- 场地 ----
	var ground := StaticBody3D.new()
	var gcs := CollisionShape3D.new()
	var gbox := BoxShape3D.new()
	gbox.size = Vector3(1200.0, 4.0, 1200.0)
	gcs.shape = gbox
	gcs.position = Vector3(0, -2.0, 0)
	ground.add_child(gcs)
	root.add_child(ground)

	# 撞墙用的障碍物
	var wall := StaticBody3D.new()
	var wcs := CollisionShape3D.new()
	var wbox := BoxShape3D.new()
	wbox.size = Vector3(40.0, 4.0, 1.0)
	wcs.shape = wbox
	wcs.position = Vector3(0, 1.0, -40.0)
	wall.add_child(wcs)
	root.add_child(wall)

	var lib := MaterialLib.new(20260901)
	_car = CarFactory.build_car(lib, Color(0.9, 0.22, 0.10), "A")
	_car.place_on_ground(Vector3.ZERO, 0.0, PI)   # 朝 +Z，甩尾段不会撞到后方的墙
	root.add_child(_car)

	_fx = AudioFx.new()
	_fx.name = "AudioFx"
	root.add_child(_fx)
	_fx.setup(_car)

	# 主场景里的接法：撞击信号 → 撞击音
	_car.impact.connect(_on_impact)
	_car.impact.connect(_fx.play_impact)

	print("")
	print("=== 2~4. 实车行为 ===")


func _check(ok: bool, msg: String) -> void:
	if ok:
		print(PASS + " " + msg)
	else:
		_failures += 1
		print(FAIL + " " + msg)


func _on_impact(strength: float) -> void:
	_hits.append(strength)


## yaw=0 朝 -Z（撞墙方向），yaw=PI 朝 +Z（甩尾方向，与墙错开）
func _reset_car(yaw: float = 0.0) -> void:
	_car.reset_to(Vector3(0, -RallyCar.REST_SAG, 0), yaw)
	_car.throttle = 0.0
	_car.brake_input = 0.0
	_car.steer = 0.0
	_car.handbrake = false


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame < 5:
		return false
	if _frame > 4000:
		print("[警告] 帧数超限")
		_report()
		return true

	_fx.update_vehicle(_car)

	if _frame < F_DRIFT_START:
		# 阶段一：直线全油门，测侧滑角应为 0、砂砾音应随速度上升
		_car.throttle = 1.0
		if _frame > 120:
			_straight_slip += _car.slip_angle
			_straight_slip_n += 1
			_straight_skid_db = maxf(_straight_skid_db, _fx.skid_db())
			_gravel_samples.append(_fx.gravel_db())
	elif _frame < F_DRIFT_END:
		# 阶段二：手刹甩尾（此时车速已到 ~20 m/s）
		_car.throttle = 0.45
		_car.steer = 1.0
		_car.handbrake = true
		if _frame > F_DRIFT_START + 20:
			_drift_slip = maxf(_drift_slip, _car.slip_angle)
			_drift_skid_db = maxf(_drift_skid_db, _fx.skid_db())
	elif _frame < F_WALL_START:
		# 阶段三：复位到朝 -Z，准备撞墙
		_reset_car(0.0)
	else:
		# 阶段四：全油门撞墙
		_car.throttle = 1.0
		if _frame > F_WALL_END - 60:
			_report()
			return true
	return false


func _report() -> void:
	print("")
	# --- 直行 ---
	var avg_slip := _straight_slip / maxf(float(_straight_slip_n), 1.0)
	_check(avg_slip < 3.0, "直行侧滑角 平均 %.2f° (期望 < 3°)" % avg_slip)
	_check(_straight_skid_db <= -55.0, "直行时胎噪保持静音 %.1f dB (期望 ≤ -55)" % _straight_skid_db)
	# --- 砂砾音 ---
	var mono := true
	var rising := false
	for i in range(1, _gravel_samples.size()):
		if float(_gravel_samples[i]) < float(_gravel_samples[i - 1]) - 0.01:
			mono = false
		if float(_gravel_samples[i]) > float(_gravel_samples[i - 1]) + 0.01:
			rising = true
	var g_first := float(_gravel_samples[0]) if _gravel_samples.size() > 0 else 0.0
	var g_last := float(_gravel_samples[_gravel_samples.size() - 1]) if _gravel_samples.size() > 0 else 0.0
	_check(mono and rising, "砂砾音随速度单调上升（首 %.1f → 末 %.1f dB）" % [g_first, g_last])
	# --- 甩尾 ---
	_check(_drift_slip > 20.0, "手刹甩尾侧滑角 %.1f° (期望 > 20°)" % _drift_slip)
	_check(_drift_skid_db >= -20.0, "甩尾时胎噪实际音量 %.1f dB (期望 ≥ -20)" % _drift_skid_db)
	_check(AudioFx.slip_db_for(_drift_slip) >= -8.0, "按映射 %.1f° → %.1f dB (期望 ≥ -8)" % [
		_drift_slip, AudioFx.slip_db_for(_drift_slip)])
	# --- 撞击 ---
	var max_hit := 0.0
	for h in _hits:
		max_hit = maxf(max_hit, float(h))
	_check(_hits.size() > 0, "撞墙触发了 %d 次 impact 信号" % _hits.size())
	_check(max_hit > 0.3, "撞击强度 %.2f (期望 > 0.3)" % max_hit)
	_check(_fx.impact_count() > 0, "撞击音播放了 %d 次" % _fx.impact_count())

	print("")
	if _failures == 0:
		print(">>> 全部通过")
	else:
		print(">>> %d 项未通过" % _failures)
	# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
	quit(0 if _failures == 0 else 1)
