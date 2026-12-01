extends Node
class_name AudioFx
## 车辆音效层：胎噪（打滑）、砂砾滚动音、撞击音。
## 全部程序化合成（白噪声 + 简单滤波 + 包络），没有任何外部音频素材。
##
## 用法：
##   var fx := AudioFx.new(); add_child(fx); fx.setup(player_car)
##   每帧：fx.update_vehicle(player_car)
##   撞击：player_car.impact.connect(fx.play_impact)

const MIX_RATE := 22050
const LOOP_SECONDS := 0.5
const IMPACT_SECONDS := 0.40
const MIN_SKID_SPEED := 3.0   ## 低于此速度不打滑（低速轮胎是滚的不是滑的）
const IMPACT_POOL := 2        ## 撞击音播放器数量（连续撞击可叠加）

## 侧滑角 → 胎噪音量（分贝）：0~2° 静音，8° → -20 dB，30° → -6 dB。
## 做成纯函数是为了能脱离音频设备做量化验收。
static func slip_db_for(slip_deg: float) -> float:
	if slip_deg <= 2.0:
		return -60.0
	if slip_deg <= 8.0:
		return -60.0 + (slip_deg - 2.0) * (40.0 / 6.0)
	if slip_deg <= 30.0:
		return -20.0 + (slip_deg - 8.0) * (14.0 / 22.0)
	return -6.0

## 车速 → 砂砾滚动音音量（分贝）
static func gravel_db_for(speed: float) -> float:
	return -30.0 + 22.0 * clampf(speed / 30.0, 0.0, 1.0)

## 撞击强度 → 撞击音音量（分贝）
static func impact_db_for(strength: float) -> float:
	return -18.0 + 18.0 * clampf(strength, 0.0, 1.0)

var _skid: AudioStreamPlayer
var _gravel: AudioStreamPlayer
var _impacts: Array[AudioStreamPlayer] = []
var _players: Array[AudioStreamPlayer] = []
var _impact_index := 0

# 目标音量/音高，由 update_vehicle 每帧设定；_process 平滑逼近，避免突变爆音
var _skid_db := -60.0
var _gravel_db := -60.0
var _skid_pitch := 1.0
var _gravel_pitch := 1.0
var _cur_skid_db := -60.0
var _cur_gravel_db := -60.0
var _impact_count := 0


func _ready() -> void:
	_skid = _make_player("Skid", _build_skid_loop(), -60.0)
	_gravel = _make_player("Gravel", _build_gravel_loop(), -60.0)
	# 撞击音共用同一个流对象（只是多开几个播放器）
	var impact_stream := _build_impact_sound()
	for i in IMPACT_POOL:
		_impacts.append(_make_player("Impact%d" % i, impact_stream, -60.0))


## 退出时释放音频流，否则会多出 ObjectDB 泄漏警告
func _exit_tree() -> void:
	_release()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_release()


func _release() -> void:
	for p in _players:
		if is_instance_valid(p):
			p.stop()
			p.stream = null
	_players.clear()
	_skid = null
	_gravel = null
	_impacts.clear()


func _make_player(p_name: String, p_stream: AudioStreamWAV, p_db: float) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.name = p_name
	p.stream = p_stream
	p.volume_db = p_db
	add_child(p)
	_players.append(p)
	p.play()
	return p


## 绑定车辆
func setup(_car: RallyCar) -> void:
	pass


## 每帧由主场景调用，把车辆状态映射成音效参数
func update_vehicle(car: RallyCar) -> void:
	if car == null:
		return
	var spd := car.speed
	var slipping := car.slip_angle > 2.0 and spd > MIN_SKID_SPEED
	_skid_db = slip_db_for(car.slip_angle) if slipping else -60.0
	# 胎噪的亮度随车速上升（噪声变尖），滑得越狠越"毛"
	_skid_pitch = clampf(0.85 + spd * 0.022 + car.slip_angle * 0.006, 0.8, 2.0)
	# 砂砾滚动音：只在着地且在动时响
	if car.grounded and spd > 0.8:
		_gravel_db = gravel_db_for(spd)
	else:
		_gravel_db = -60.0
	_gravel_pitch = clampf(0.80 + spd * 0.016, 0.8, 1.5)


## 播放一次撞击音
func play_impact(strength: float) -> void:
	if _impacts.is_empty():
		return
	var db := impact_db_for(strength)
	if db <= -17.0:
		return
	var p := _impacts[_impact_index]
	_impact_index = (_impact_index + 1) % _impacts.size()
	p.volume_db = db
	p.pitch_scale = clampf(0.82 + strength * 0.35, 0.8, 1.2)
	p.play()
	_impact_count += 1


func _process(delta: float) -> void:
	if _skid:
		_cur_skid_db = lerpf(_cur_skid_db, _skid_db, 1.0 - exp(-9.0 * delta))
		_skid.volume_db = _cur_skid_db
		_skid.pitch_scale = _skid_pitch
	if _gravel:
		_cur_gravel_db = lerpf(_cur_gravel_db, _gravel_db, 1.0 - exp(-6.0 * delta))
		_gravel.volume_db = _cur_gravel_db
		_gravel.pitch_scale = _gravel_pitch


# ---------------------------------------------------------------- 量化验收用

## 当前胎噪实际音量（分贝）
func skid_db() -> float:
	return _cur_skid_db

## 当前砂砾音实际音量（分贝）
func gravel_db() -> float:
	return _cur_gravel_db

## 撞击音播放次数
func impact_count() -> int:
	return _impact_count

# ---------------------------------------------------------------- 合成

## 胎噪：宽带噪声 + 粗颗粒包络（像砂砾被甩起来），偏暗，模拟泥地而不是柏油
func _build_skid_loop() -> AudioStreamWAV:
	var count := int(MIX_RATE * LOOP_SECONDS)
	var rng := RandomNumberGenerator.new()
	rng.seed = 41077
	var raw := PackedFloat32Array()
	raw.resize(count)
	var lp := 0.0
	var env := 0.0
	for i in count:
		var t := float(i) / float(MIX_RATE)
		# 每 7 个采样点跳一次包络 → 砂砾颗粒感
		if i % 7 == 0:
			env = rng.randf_range(0.30, 1.0)
		var n := rng.randf_range(-1.0, 1.0)
		# 一阶低通，约 2.2 kHz：压掉刺耳的高频，留下泥土的"沙"
		lp += (n - lp) * 0.46
		# 叠一层很慢的起伏，模拟车身在颠簸
		var s := lp * env * (0.78 + 0.22 * sin(t * TAU * 9.0)) * 0.85
		raw[i] = _apply_fade(s, t, LOOP_SECONDS)
	return _render(raw, 0.72, AudioStreamWAV.LOOP_FORWARD)


## 砂砾滚动音：低通噪声 + 轻微低频隆隆，随速度由 pitch_scale 提亮
func _build_gravel_loop() -> AudioStreamWAV:
	var count := int(MIX_RATE * LOOP_SECONDS)
	var rng := RandomNumberGenerator.new()
	rng.seed = 90211
	var raw := PackedFloat32Array()
	raw.resize(count)
	var lp := 0.0
	for i in count:
		var t := float(i) / float(MIX_RATE)
		var n := rng.randf_range(-1.0, 1.0)
		lp += (n - lp) * 0.14   # 约 500 Hz 低通：碎石滚动的闷响
		var s := lp * (0.72 + 0.28 * sin(t * TAU * 14.0)) * 0.9
		raw[i] = _apply_fade(s, t, LOOP_SECONDS)
	return _render(raw, 0.55, AudioStreamWAV.LOOP_FORWARD)


## 撞击音：低频闷响（撞到东西）+ 快速衰减的碎裂噪声（撞击瞬间）
func _build_impact_sound() -> AudioStreamWAV:
	var count := int(MIX_RATE * IMPACT_SECONDS)
	var rng := RandomNumberGenerator.new()
	rng.seed = 13337
	var raw := PackedFloat32Array()
	raw.resize(count)
	var lp := 0.0
	for i in count:
		var t := float(i) / float(MIX_RATE)
		# 闷响：频率从 95 Hz 下滑到 55 Hz，快速衰减
		var thump := sin(t * TAU * (95.0 - 40.0 * t)) * exp(-t * 11.0) * 0.85
		# 碎裂：白噪声经低通后极快衰减
		var n := rng.randf_range(-1.0, 1.0)
		lp += (n - lp) * 0.55
		var crunch := lp * exp(-t * 26.0) * 0.75
		var s := thump + crunch
		# 尾部淡出，避免截断爆音
		if t > IMPACT_SECONDS - 0.02:
			s *= (IMPACT_SECONDS - t) / 0.02
		raw[i] = s
	return _render(raw, 0.95, AudioStreamWAV.LOOP_DISABLED)


## 归一化后转 16bit PCM：直接 clamp 会让撞击音削波成方波，必须先按峰值缩放
func _render(raw: PackedFloat32Array, target_peak: float, loop_mode: int) -> AudioStreamWAV:
	var count := raw.size()
	var peak := 0.0
	for v in raw:
		peak = maxf(peak, absf(v))
	var scale := 1.0
	if peak > 0.0001:
		scale = target_peak / peak
	var buf := PackedByteArray()
	buf.resize(count * 2)
	for i in count:
		buf.encode_s16(i * 2, int(clampf(raw[i] * scale, -1.0, 1.0) * 32767.0))
	return _make_wav(buf, count, loop_mode)


func _make_wav(buf: PackedByteArray, count: int, loop_mode: int) -> AudioStreamWAV:
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = MIX_RATE
	stream.stereo = false
	stream.data = buf
	stream.loop_mode = loop_mode
	stream.loop_begin = 0
	stream.loop_end = count
	return stream


## 首尾淡入淡出，保证循环点无爆音
func _apply_fade(s: float, t: float, total: float) -> float:
	var edge := 0.01
	if t < edge:
		return s * (t / edge)
	if t > total - edge:
		return s * ((total - t) / edge)
	return s
