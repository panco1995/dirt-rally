extends Node
class_name EngineAudio
## 引擎音效：两层音频素材按转速交叉淡化（怠速层 + 高转层）。
##
## 素材来自 SynthForge「Vehicles & Engines SFX」包（可商用、免署名）：
##   怠速层 `idle_loop_01` —— 基频 29.4 Hz，谐波干净（1 次谐波最强，4/6 次次之）
##   高转层 `idle_loop_02` —— 基频 13.5 Hz，4/6/8 次谐波更强（V8 那种「突突」的半阶谐波）
## 两个都是**稳态**循环，循环点写在各自的 `.import` 里（`edit/loop_begin` / `edit/loop_end`）。
## 包里的 `rev` / `accelerate` **不能用**：它们是扫频的一次性音效（音高 20→100 Hz 再扫回来），
## 当循环播会变成「呜—呜」的周期性扫频。
##
## 转速怎么来：还是老逻辑 —— `update_engine()` 按真实挡位分段抬升，算出一个抽象的
## 「转速值」pitch（0.75~2.15），再换算成基频 F（F_MIN~F_MAX）。
## **两层都调到同一个基频 F**（高转层按它的 2 次谐波对齐），所以交叉淡化时只有音色在变，
## 不会有两个不同音高叠在一起的拍频。
##
## 响度：`db_for()` 是**混音基准**（胎噪靠它让路，门禁也验它），保持不变；
## 素材本身的响度（RMS -4.7 dB）比原来合成的引擎循环（-15.0 dB）高 10.4 dB，
## 所以真正给播放器的音量要再压 `ENGINE_TRIM_DB`，两层合起来的听感才跟原来一样。

const IDLE_TEX := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Engines/idle_loop/idle_loop_01.wav"
const REV_TEX := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Engines/idle_loop/idle_loop_02.wav"

## 实测基频（Hz）：用自相关量的周期，再核对谐波间距
const IDLE_F0 := 29.38
## 高转层的基频是 13.47 Hz，但它的能量主要在 4/6/8 次谐波上；
## 跟怠速层对齐时按它的 **2 次谐波**（26.94 Hz）算，两层的「主音高」才一致
const REV_F0 := 26.94

## 引擎基频范围（Hz）：怠速 32 → 最高 92。
## 素材是怠速录音，基频只有 29 Hz，要拉到原来的 129 Hz 得把 pitch 拉到 4.4 倍（失真），
## 所以整体比原来合成的引擎低约半个八度 —— 相当于 4 缸机 960~2760 rpm 的点火频率。
const F_MIN := 32.0
const F_MAX := 92.0

## `update_engine()` 算出来的抽象转速值范围（6 个挡位 × 每挡 0.20 的爬升 + 油门 0.10）
const PITCH_MIN := 0.75
const PITCH_MAX := 2.15

## 交叉淡化区间（按转速比例 0~1）：低于 CROSS_LO 是纯怠速层，高于 CROSS_HI 是纯高转层
const CROSS_LO := 0.15
const CROSS_HI := 0.65

## 素材响度补偿：新旧循环 RMS 对齐（-4.7 dB vs -15.0 dB）
const ENGINE_TRIM_DB := -10.4

## 权重小到这个值以下就当静音（linear_to_db(0.001) = -60 dB）
const MIN_GAIN := 0.001

var _idle: AudioStreamPlayer
var _rev: AudioStreamPlayer
var _pitch := 0.85
var _target_pitch := 0.85
var _target_db := -20.0
var _cur_db := -20.0
## 引擎这一档的音量增益（分贝）：跟着设置走，平滑逼近。
## 跟胎噪分开 —— 有人就想听引擎不想听轮胎。
var _gain_db := 0.0


## 引擎音量（分贝）：油门越大声，车速越高也越响。
##
## 做成纯函数是有原因的：**胎噪要靠它让路**。
## 胎噪那层的高频会盖住引擎的谐波，所以 AudioFx.skid_db_with_duck 拿这个函数
## 算出引擎当前有多响，再决定把胎噪压下去多少（引擎优先）。
## 纯函数才能脱离音频设备做量化验收。
static func db_for(speed: float, throttle: float) -> float:
	return clampf(-22.0 + throttle * 9.0 + speed * 0.16, -24.0, -8.0)


## 抽象转速值 → 引擎基频（Hz）
static func fundamental_for(pitch: float) -> float:
	var u := clampf((pitch - PITCH_MIN) / (PITCH_MAX - PITCH_MIN), 0.0, 1.0)
	return lerpf(F_MIN, F_MAX, u)


## 高转层的权重：0 = 纯怠速层，1 = 纯高转层
static func rev_ratio(pitch: float) -> float:
	var u := clampf((pitch - PITCH_MIN) / (PITCH_MAX - PITCH_MIN), 0.0, 1.0)
	return smoothstep(CROSS_LO, CROSS_HI, u)


## 怠速层的权重：跟高转层做**等功率**交叉淡化（两层功率和恒定），
## 过渡区的总音量才不会塌下去
static func idle_ratio(pitch: float) -> float:
	var r := rev_ratio(pitch)
	return sqrt(maxf(1.0 - r * r, 0.0))


func _ready() -> void:
	# 暂停菜单里也能调「引擎音量」——菜单开着的时候整棵树是冻着的，
	# 不设 ALWAYS 的话滑条拖了也没反应（_process 不跑，音量刷不到）。
	process_mode = Node.PROCESS_MODE_ALWAYS
	_idle = _make_player("EngineIdle", IDLE_TEX)
	_rev = _make_player("EngineRev", REV_TEX)


func _make_player(p_name: String, path: String) -> AudioStreamPlayer:
	var stream := load(path) as AudioStreamWAV
	if stream == null:
		push_error("引擎素材 %s 载不进来（先跑一次 make import）" % path)
		return null
	if stream.loop_mode != AudioStreamWAV.LOOP_FORWARD:
		push_error("引擎素材 %s 没设循环：.import 里的 edit/loop_mode 要是 Forward" % path)
	var p := AudioStreamPlayer.new()
	p.name = p_name
	p.stream = stream
	p.volume_db = -60.0
	add_child(p)
	p.play()
	return p


## 退出时释放音频流，否则强制结束会报 ObjectDB 泄漏
func _exit_tree() -> void:
	_release()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_release()


func _release() -> void:
	for p in [_idle, _rev]:
		if is_instance_valid(p):
			p.stop()
			p.stream = null
	_idle = null
	_rev = null


## 由车辆状态驱动转速与音量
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
	if _idle == null or _rev == null:
		return
	# 引擎这一档的音量：跟着设置走（一次降 20 dB 会咔一声，所以平滑）
	_gain_db = lerpf(_gain_db, AudioSettings.total_db(AudioSettings.Cat.ENGINE),
		1.0 - exp(-10.0 * delta))
	_pitch = lerpf(_pitch, _target_pitch, 1.0 - exp(-8.0 * delta))
	_cur_db = lerpf(_cur_db, _target_db, 1.0 - exp(-6.0 * delta))
	var f := fundamental_for(_pitch)
	_idle.pitch_scale = f / IDLE_F0
	_rev.pitch_scale = f / REV_F0
	_idle.volume_db = _cur_db + ENGINE_TRIM_DB + linear_to_db(maxf(idle_ratio(_pitch), MIN_GAIN)) + _gain_db
	_rev.volume_db = _cur_db + ENGINE_TRIM_DB + linear_to_db(maxf(rev_ratio(_pitch), MIN_GAIN)) + _gain_db
