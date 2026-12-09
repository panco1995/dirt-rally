extends SceneTree
## 音效层量化验收：音量映射曲线 + 实车侧滑角 / 砂砾滚动音 / 撞击检测。
## 用 --fixed-fps 60 运行，保证每次结果完全一致。
##
## 验收口径：
##   1. 静态映射：侧滑角 → 胎噪音量 必须命中 0°/-60dB、8°/-20dB、30°/-13dB
##   2. 实车：直行时侧滑角 < 3°（胎噪静音），手刹甩尾时侧滑角 > 20°（胎噪 ≥ -20dB）
##   3. 砂砾音：随速度单调上升
##   4. 撞击：撞墙必须触发 impact 信号、强度 > 0.3、且撞击音真的播了
##   5. **路面音不能盖住引擎**（这次修的重点）：
##      满油门时路面音必须比引擎低 ≥ 8 dB，否则两层叠在一起听着像一团糊
##   6. **路面音不能是「丝丝」的 hiss**：1.6~3.2 kHz 那段要比中频低 ≥ 10 dB
##      （那段高频就是听起来沙沙响的来源，还正好压在引擎的谐波上）
##
## 退出码：失败时 quit(1)，CI 靠它判红（Godot 的 quit() 默认返回 0）。
## 音效层的故障是「静默」的 —— 映射曲线错了、撞击音不播，游戏不会报错，
## 只有玩家听出来。这类东西必须靠门禁拦，不能靠人耳。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_audio.gd

const PASS := "  ✓"
const FAIL := "  ✗"

const F_DRIFT_START := 230    ## 开始手刹甩尾的帧
const F_DRIFT_END := 350      ## 结束甩尾的帧
const F_WALL_START := 360     ## 开始撞墙的帧
const F_WALL_END := 700       ## 撞墙测试结束帧

## 满油门时，路面音必须比引擎低这么多分贝。
## 低于这个值路面音就会盖住引擎的谐波，两层听着像一团糊。
const ROAD_UNDER_ENGINE_GAP := 8.0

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
var _drift_over := -99.0        ## 甩尾时「胎噪 - 引擎」的最大值（>0 = 胎噪盖住引擎）
var _drift_over_skid := 0.0
var _drift_over_eng := 0.0
var _drift_over_speed := 0.0
var _failures := 0


func _initialize() -> void:
	# ---- 静态映射断言 ----
	print("=== 1. 音量映射曲线 ===")
	_check(AudioFx.slip_db_for(0.0) == -60.0, "侧滑 0°  → %6.1f dB (期望 -60)" % AudioFx.slip_db_for(0.0))
	_check(AudioFx.slip_db_for(2.0) == -60.0, "侧滑 2°  → %6.1f dB (期望 -60)" % AudioFx.slip_db_for(2.0))
	_check(AudioFx.slip_db_for(8.0) == -20.0, "侧滑 8°  → %6.1f dB (期望 -20)" % AudioFx.slip_db_for(8.0))
	_check(AudioFx.slip_db_for(30.0) == -13.0, "侧滑 30° → %6.1f dB (期望 -13)" % AudioFx.slip_db_for(30.0))
	_check(AudioFx.slip_db_for(60.0) == -13.0, "侧滑 60° → %6.1f dB (期望 -13，饱和，不能比引擎还响)" % AudioFx.slip_db_for(60.0))
	_check(AudioFx.gravel_db_for(0.0) == -30.0, "车速 0 m/s → %6.1f dB (期望 -30)" % AudioFx.gravel_db_for(0.0))
	_check(AudioFx.gravel_db_for(30.0) == -16.0, "车速 30 m/s→ %6.1f dB (期望 -16，不能跟引擎一样响)" % AudioFx.gravel_db_for(30.0))
	_check(AudioFx.gravel_db_for(60.0) == -16.0, "车速 60 m/s→ %6.1f dB (期望 -16，饱和)" % AudioFx.gravel_db_for(60.0))

	# ---- 路面音不能盖住引擎 ----
	# 这是本次修的重点：路面音（砂砾滚动）那层「丝丝」会盖住引擎的谐波，
	# 听着像摩擦音和引擎音重叠成一团糊。判据：满油门时路面音必须低引擎 8 dB 以上。
	var worst_gap := 99.0
	var gap_ok := true
	for s in [0.0, 5.0, 15.0, 25.0, 33.0]:
		var eng := EngineAudio.db_for(s, 1.0)
		var road := AudioFx.gravel_db_with_duck(s, 1.0)
		var gap := eng - road
		if gap < worst_gap:
			worst_gap = gap
		if gap < ROAD_UNDER_ENGINE_GAP:
			gap_ok = false
	_check(gap_ok, "满油门时路面音始终比引擎低 ≥ %.1f dB（实测最小 %.1f dB）" % [
		ROAD_UNDER_ENGINE_GAP, worst_gap])

	# 让路的方向要对：油门越深引擎越大声，路面音要让得更多（引擎优先）。
	# 松油门时几乎不让，收油能听见轮胎滚动声。
	var duck_idle := AudioFx.gravel_db_for(30.0) - AudioFx.gravel_db_with_duck(30.0, 0.0)
	var duck_full := AudioFx.gravel_db_for(30.0) - AudioFx.gravel_db_with_duck(30.0, 1.0)
	_check(duck_full > duck_idle + 2.0, "油门越深路面音让得越多（收油让 %.1f dB / 满油让 %.1f dB）" % [
		duck_idle, duck_full])

	# ---- 甩尾胎噪也不能盖住引擎 ----
	# 胎噪是最响的一层：满油门甩尾时引擎 -8~-10 dB，早先胎噪是 -6 dB ——
	# 比引擎还响 3.8 dB，而且那 1.6 kHz 的高频把 800 Hz 以上全糊死。
	# 判据：满油门甩尾时胎噪必须比引擎低 3 dB 以上。
	var skid_worst := 99.0
	var skid_ok := true
	for s in [10.0, 20.0, 30.0]:
		var eng2 := EngineAudio.db_for(s, 1.0)
		var skid := AudioFx.skid_db_with_duck(60.0, s, 1.0)
		var gap2 := eng2 - skid
		if gap2 < skid_worst:
			skid_worst = gap2
		if gap2 < 3.0:
			skid_ok = false
	_check(skid_ok, "满油门甩尾时胎噪比引擎低 ≥ 3 dB（实测最小 %.1f dB）" % skid_worst)

	# ---- 路面音的频谱：不能是「丝丝」的 hiss ----
	# （放到下面做：要拿 _fx 合成的循环来算）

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
	_car = CarFactory.build_default(lib, "A")
	_car.place_on_ground(Vector3.ZERO, 0.0, PI)   # 朝 +Z，甩尾段不会撞到后方的墙
	root.add_child(_car)

	_fx = AudioFx.new()
	_fx.name = "AudioFx"
	root.add_child(_fx)
	_fx.setup(_car)

	# 主场景里的接法：撞击信号 → 撞击音
	_car.impact.connect(_on_impact)
	_car.impact.connect(_fx.play_impact)

	# ---- 路面音的频谱：不能是「丝丝」的 hiss ----
	# 1.6~3.2 kHz 是「沙沙响」的来源，必须比中频低 10 dB 以上，
	# 否则它既刺耳、又正好压在引擎的谐波上（引擎基频 97 Hz，谐波到 486 Hz）。
	print("")
	print("=== 6. 路面音的频谱 ===")
	var gravel_stream := _fx._build_gravel_loop()
	var mid_db := _band_db(gravel_stream, 200.0, 400.0, 8)
	var hiss_db := _band_db(gravel_stream, 1600.0, 3200.0, 8)
	_check(mid_db - hiss_db >= 10.0, "路面音 1.6~3.2kHz 比 200~400Hz 低 %.1f dB (期望 ≥ 10)" % (
		mid_db - hiss_db))

	print("")
	print("=== 2~4. 实车行为 ===")


## 音频流在某个频段里的能量（dB，相对满量程）
##
## 用 Goertzel 算几个频点的功率再取平均 —— 比整套 FFT 简单，够门禁用。
## band_db 越低说明那段频域越干净。
func _band_db(stream: AudioStreamWAV, lo_hz: float, hi_hz: float, bins: int) -> float:
	var data := stream.data
	var n := data.size() / 2
	var samples := PackedFloat32Array()
	samples.resize(n)
	for i in n:
		# PackedByteArray 没有 decode_s16，用移位手动取有符号 16 位
		var raw := (data[i * 2 + 1] << 8) | data[i * 2]
		if raw >= 32768:
			raw -= 65536
		samples[i] = float(raw) / 32768.0
	var total := 0.0
	for b in bins:
		var hz := lo_hz + (hi_hz - lo_hz) * (float(b) + 0.5) / float(bins)
		total += _goertzel(samples, hz, stream.mix_rate)
	return 10.0 * log(maxf(total / float(bins), 1e-12)) / log(10.0)


## 单频点的功率（Goertzel 算法，比直接算 DFT 便宜）
func _goertzel(samples: PackedFloat32Array, hz: float, rate: int) -> float:
	var count := samples.size()
	if count == 0:
		return 0.0
	var k := 0.5 + float(count - 1) * hz / float(rate)
	var w := TAU * k / float(count)
	var coeff := 2.0 * cos(w)
	var s1 := 0.0
	var s2 := 0.0
	for i in count:
		var s0 := samples[i] + coeff * s1 - s2
		s2 = s1
		s1 = s0
	var power := s1 * s1 + s2 * s2 - coeff * s1 * s2
	return sqrt(maxf(power, 0.0)) / float(count)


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
	_car.throttle_input = 0.0
	_car.brake_input = 0.0
	_car.steering_input = 0.0
	_car.handbrake_input = 0.0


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
		_car.throttle_input = 1.0
		if _frame > 120:
			_straight_slip += _car.slip_angle
			_straight_slip_n += 1
			_straight_skid_db = maxf(_straight_skid_db, _fx.skid_db())
			_gravel_samples.append(_fx.gravel_db())
	elif _frame < F_DRIFT_END:
		# 阶段二：手刹甩尾（此时车速已到 ~20 m/s）
		_car.throttle_input = 0.45
		_car.steering_input = 1.0
		_car.handbrake_input = 1.0
		if _frame > F_DRIFT_START + 20:
			_drift_slip = maxf(_drift_slip, _car.slip_angle)
			_drift_skid_db = maxf(_drift_skid_db, _fx.skid_db())
			# 同一帧的引擎音量：胎噪到底有没有盖住引擎，就看这两个数
			var eng_db := EngineAudio.db_for(_car.speed, _car.throttle_input)
			var over := _fx.skid_db() - eng_db
			if over > _drift_over:
				_drift_over = over
				_drift_over_skid = _fx.skid_db()
				_drift_over_eng = eng_db
				_drift_over_speed = _car.speed
	elif _frame < F_WALL_START:
		# 阶段三：复位到朝 -Z，准备撞墙
		_reset_car(0.0)
	else:
		# 阶段四：全油门撞墙
		_car.throttle_input = 1.0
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
	_check(AudioFx.slip_db_for(_drift_slip) >= -13.0, "按映射 %.1f° → %.1f dB (期望 ≥ -13，天花板不能高过引擎)" % [
		_drift_slip, AudioFx.slip_db_for(_drift_slip)])
	# 甩尾全程胎噪都不能盖住引擎（半油门甩尾时引擎最弱，是最危险的一档）
	_check(_drift_over <= 0.0, "甩尾全程胎噪没盖住引擎（最差一帧：胎噪 %.1f dB vs 引擎 %.1f dB，车速 %.1f m/s，差 %+.1f dB）" % [
		_drift_over_skid, _drift_over_eng, _drift_over_speed, _drift_over])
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
