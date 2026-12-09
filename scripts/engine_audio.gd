extends Node
class_name EngineAudio
## 程序合成引擎音效：生成一段 PCM 循环（谐波 + 噪声 + 转速脉动），
## 运行时用 pitch_scale 随车速变调、volume_db 随油门变化。

const MIX_RATE := 22050
const LOOP_SECONDS := 0.5

var _player: AudioStreamPlayer
var _base_pitch := 0.85
var _target_pitch := 0.85
var _target_db := -20.0


## 引擎音量（分贝）：油门越大声，车速越高也越响。
##
## 做成纯函数是有原因的：**路面音要靠它让路**。
## 砂砾滚动音那层「丝丝」的低频会盖住引擎的谐波，
## 所以 AudioFx.gravel_db_with_duck 拿这个函数算出引擎当前有多响，
## 再决定把路面音压下去多少（引擎优先）。
## 纯函数才能脱离音频设备做量化验收。
static func db_for(speed: float, throttle: float) -> float:
	return clampf(-22.0 + throttle * 9.0 + speed * 0.16, -24.0, -8.0)


func _ready() -> void:
	_player = AudioStreamPlayer.new()
	_player.stream = _build_engine_loop()
	_player.volume_db = -20.0
	add_child(_player)
	_player.play()


## 退出时释放音频流，否则强制结束会报 ObjectDB 泄漏
func _exit_tree() -> void:
	_release()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_release()


func _release() -> void:
	if _player == null:
		return
	_player.stop()
	_player.stream = null


## 由车辆状态驱动音高与音量
##
## gear：GEVP 的真实挡位（1~6，倒挡传 -1）。给了就用真实挡位分段，
## 换挡音跟 HUD 上显示的挡位一致；不给就退回按车速估算
## （门禁里的纯函数测试走的是这条路）。
func update_engine(speed: float, throttle: float, gear: int = -1) -> void:
	# 模拟变速：分段抬升基频
	var g := 0
	var frac := 0.0
	if gear >= 1:
		g = clampi(gear - 1, 0, 5)
		# 挡位内的「进度」：这一挡能跑到的车速约 8.5 m/s 递增
		frac = clampf(speed / (8.5 * float(gear)), 0.0, 1.0)
	else:
		var est := clampf(speed / 8.5, 0.0, 6.0)
		g = int(est)
		frac = est - float(g)
	var base := 0.75 + float(g) * 0.22
	_target_pitch = clampf(base + frac * 0.20 + throttle * 0.10, 0.6, 3.0)
	_target_db = db_for(speed, throttle)


func _process(delta: float) -> void:
	if _player == null:
		return
	_base_pitch = lerpf(_base_pitch, _target_pitch, 1.0 - exp(-8.0 * delta))
	_player.pitch_scale = _base_pitch
	_player.volume_db = lerpf(_player.volume_db, _target_db, 1.0 - exp(-6.0 * delta))


## 生成一段可循环的引擎音频（16bit PCM 单声道）
func _build_engine_loop() -> AudioStreamWAV:
	var count := int(MIX_RATE * LOOP_SECONDS)
	var rng := RandomNumberGenerator.new()
	rng.seed = 90210

	var buf := PackedByteArray()
	buf.resize(count * 2)
	for i in count:
		var t := float(i) / float(MIX_RATE)
		# 基频 60Hz 的谐波堆叠
		var s := 0.0
		s += sin(t * TAU * 60.0) * 0.50
		s += sin(t * TAU * 120.0) * 0.24
		s += sin(t * TAU * 180.0) * 0.12
		s += sin(t * TAU * 300.0) * 0.06
		# 转速脉动
		s *= 0.78 + 0.22 * sin(t * TAU * 30.0)
		# 机械噪声
		s += rng.randf_range(-0.10, 0.10)
		# 首尾淡入淡出，保证循环点无爆音
		var fade := 1.0
		var edge := 0.01
		if t < edge:
			fade = t / edge
		elif t > LOOP_SECONDS - edge:
			fade = (LOOP_SECONDS - t) / edge
		s *= fade * 0.55

		var v := int(clampf(s, -1.0, 1.0) * 32767.0)
		buf.encode_s16(i * 2, v)

	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = MIX_RATE
	stream.stereo = false
	stream.data = buf
	stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	stream.loop_begin = 0
	stream.loop_end = count
	return stream
