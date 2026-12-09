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
const GATE_SECONDS := 0.26      ## 过检查点音的长度
const MIN_SKID_SPEED := 3.0   ## 低于此速度不打滑（低速轮胎是滚的不是滑的）
const IMPACT_POOL := 2        ## 撞击音播放器数量（连续撞击可叠加）

## 让路给引擎用的三档（路面音和胎噪共用）：
##   引擎低于 ENGINE_QUIET_DB 时不压（收油时轮胎声反而更突出）
##   引擎到 ENGINE_LOUD_DB 时压满
##   路面音最多退 MAX_ROAD_DUCK，胎噪最多退 MAX_SKID_DUCK
const ENGINE_QUIET_DB := -18.0
const ENGINE_LOUD_DB := -8.0
const MAX_ROAD_DUCK := 4.0
const MAX_SKID_DUCK := 6.0
const SKID_UNDER_ENGINE_GAP := 2.0   ## 引擎响起来时，胎噪至少要比它低这么多

## 侧滑角 → 胎噪音量（分贝）：0~2° 静音，8° → -20 dB，26° 起饱和在 -13 dB。
## 做成纯函数是为了能脱离音频设备做量化验收。
##
## 饱和点定在 **26°**（= 手刹漂移的设计目标 HB_SLIP_TARGET）：
## 手刹甩尾的漂移角被 PD 控制器稳在 28~29°，原来饱和点写 30° 时差一度够不着，
## 甩尾的胎噪永远差 0.4 dB 到不了天花板（实测 28.9° → -13.4 dB，门禁判红）。
## 26° 正好是「车已经在甩」的判定线，甩起来就能听到完整的胎噪。
##
## 饱和值是 **-13 dB**，不是早先的 -6 dB：
##   甩尾时胎噪那层是最响的（满油门 20 m/s 时引擎才 -9.8 dB），
##   -6 dB 的话胎噪比引擎还响 3.8 dB，而且它那 1.6 kHz 的高频
##   把整个 800 Hz 以上的频段糊死 —— 引擎的谐波全被盖住。
##   压到 -13 再加上让路，引擎才听得清。
static func slip_db_for(slip_deg: float) -> float:
	if slip_deg <= 2.0:
		return -60.0
	if slip_deg <= 8.0:
		return -60.0 + (slip_deg - 2.0) * (40.0 / 6.0)
	if slip_deg <= 26.0:
		return -20.0 + (slip_deg - 8.0) * (7.0 / 18.0)
	return -13.0

## 胎噪的实际音量：跟路面音一样要让路给引擎。
##
## 引擎越大声（油门越深），胎噪退得越多 —— 引擎优先。
## 不给油甩尾时引擎在怠速，胎噪几乎不让，轮胎打滑声最突出。
##
## 还要再压一道上限：引擎响到「值得被听见」（高于 ENGINE_QUIET_DB）时，
## 胎噪不能高过它 —— 半油门低速甩尾时引擎只有 -16 dB，
## 只按比例让路会让胎噪反过来高 2 dB，引擎的谐波就被埋了。
## 但最多让 MAX_SKID_DUCK，保住不给油甩尾时那种轮胎声最响的戏剧感。
static func skid_db_with_duck(slip_deg: float, speed: float, throttle: float) -> float:
	var base := slip_db_for(slip_deg)
	var eng := EngineAudio.db_for(speed, throttle)
	var t := clampf((eng - ENGINE_QUIET_DB) / (ENGINE_LOUD_DB - ENGINE_QUIET_DB), 0.0, 1.0)
	var skid := base - t * MAX_SKID_DUCK
	if eng > ENGINE_QUIET_DB:
		skid = minf(skid, eng - SKID_UNDER_ENGINE_GAP)
	return maxf(skid, base - MAX_SKID_DUCK)

## 车速 → 砂砾滚动音音量（分贝）
##
## 上限是 **-16 dB**，不是早先的 -8 dB：
##   满油门时引擎是 -8 dB（EngineAudio.db_for）。路面音要是也爬到 -8，
##   两层就贴在一起 —— 路面音那 500 Hz 的「丝丝」正好压在引擎的谐波上，
##   听起来像一团糊（这就是「摩擦音跟引擎音重叠」）。
##   压到 -16 之后两者差 8 dB，引擎的谐波才听得清。
static func gravel_db_for(speed: float) -> float:
	return -30.0 + 14.0 * clampf(speed / 30.0, 0.0, 1.0)

## 砂砾滚动音的实际音量：路面音要让路给引擎。
##
## 引擎越大声（油门越深），路面音退得越多 —— 引擎优先。
## 松油门时引擎安静，路面音不被压，轮胎滚动声反而更突出（有收油的感觉）。
static func gravel_db_with_duck(speed: float, throttle: float) -> float:
	var road := gravel_db_for(speed)
	var eng := EngineAudio.db_for(speed, throttle)
	var t := clampf((eng - ENGINE_QUIET_DB) / (ENGINE_LOUD_DB - ENGINE_QUIET_DB), 0.0, 1.0)
	return road - t * MAX_ROAD_DUCK

## 撞击强度 → 撞击音音量（分贝）
static func impact_db_for(strength: float) -> float:
	return -18.0 + 18.0 * clampf(strength, 0.0, 1.0)

var _skid: AudioStreamPlayer
var _gravel: AudioStreamPlayer
var _impacts: Array[AudioStreamPlayer] = []
var _gate: AudioStreamPlayer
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
	_gate = _make_player("Gate", _build_gate_sound(), -9.0)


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
	_gate = null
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


## 预留接口，目前不做事
func setup(_car: RallyCar) -> void:
	pass


## 每帧由主场景调用，把车辆状态映射成音效参数
func update_vehicle(car: RallyCar) -> void:
	if car == null:
		return
	var spd := car.speed
	var slipping := car.slip_angle > 2.0 and spd > MIN_SKID_SPEED
	# 胎噪也要让路给引擎（跟路面音同一套逻辑）
	_skid_db = skid_db_with_duck(car.slip_angle, spd, car.throttle_amount) if slipping else -60.0
	# 胎噪的亮度随车速上升（噪声变尖），滑得越狠越"毛"
	# 涨幅收窄了一点：胎噪本来就比路面音亮，再往上推就糊到引擎谐波上去了
	_skid_pitch = clampf(0.85 + spd * 0.018 + car.slip_angle * 0.004, 0.8, 1.6)
	# 砂砾滚动音：只在着地且在动时响
	if car.grounded and spd > 0.8:
		_gravel_db = gravel_db_with_duck(spd, car.throttle_amount)
	else:
		_gravel_db = -60.0
	_gravel_pitch = clampf(0.80 + spd * 0.010, 0.8, 1.25)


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


## 过检查点音：两声短促的升调哔声。
##
## 为什么要单独一个音：过门是「做对了什么」的反馈，不能跟撞击音（做错了什么）
## 混在一起，也不能指望玩家从引擎声里分辨出来。
func _build_gate_sound() -> AudioStreamWAV:
	var count := int(MIX_RATE * GATE_SECONDS)
	var raw := PackedFloat32Array()
	raw.resize(count)
	for i in count:
		var t := float(i) / float(MIX_RATE)
		var s := 0.0
		if t < 0.09:
			s = sin(t * TAU * 880.0) * exp(-t * 9.0) * 0.8
		elif t > 0.13 and t < 0.22:
			var u := t - 0.13
			s = sin(u * TAU * 1320.0) * exp(-u * 9.0) * 0.8
		raw[i] = _apply_fade(s, t, GATE_SECONDS)
	return _render(raw, 0.75, AudioStreamWAV.LOOP_DISABLED)


## 播放一次过门音
func play_gate() -> void:
	if _gate:
		_gate.play()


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
##
## 低通是**两级**的（一阶 × 2 = -12 dB/oct），不是一级：
##   一级只有 -6 dB/oct，1~3 kHz 还剩不少，出来就是「丝丝」的 hiss。
##   那段高频又正好落在引擎的谐波上（30 m/s 时引擎基频 97 Hz，
##   谐波 194 / 291 / 486 Hz），两层一叠就是「摩擦音跟引擎音重叠」。
##   两级把 1 kHz 以上压下去，留住低频的"滚滚"，引擎的谐波就干净了。
func _build_gravel_loop() -> AudioStreamWAV:
	var count := int(MIX_RATE * LOOP_SECONDS)
	var rng := RandomNumberGenerator.new()
	rng.seed = 90211
	var raw := PackedFloat32Array()
	raw.resize(count)
	var lp := 0.0
	var lp2 := 0.0
	for i in count:
		var t := float(i) / float(MIX_RATE)
		var n := rng.randf_range(-1.0, 1.0)
		lp += (n - lp) * 0.14    # 一阶低通，约 490 Hz
		lp2 += (lp - lp2) * 0.14 # 再一阶：-12 dB/oct，压掉刺耳的高频
		var s := lp2 * (0.72 + 0.28 * sin(t * TAU * 14.0)) * 0.9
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
	# loop_mode 是 AudioStreamWAV 的循环模式枚举：调用方传的是 int，
	# 这里用 as 转成枚举类型，数值不变。
	stream.loop_mode = loop_mode as AudioStreamWAV.LoopMode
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
