extends Node
class_name AudioFx
## 车辆音效层：胎噪（打滑）、撞击音、过检查点音。
## 全部用音频素材（SynthForge 的两个音效包，可商用、免署名），不再程序合成。
##
## 用法：
##   var fx := AudioFx.new(); add_child(fx); fx.setup(player_car)
##   每帧：fx.update_vehicle(player_car)
##   撞击：player_car.impact.connect(fx.play_impact)
##
## 素材：
##   胎噪   tire_skid_01（1.0 s，循环点写在 .import 里）
##   撞击   car_crash_01（1.69 s，一次性）
##   过门   coin_01（0.41 s，两音 833→1233 Hz，跟原来合成的 880→1320 两声结构一致）

const SKID_TEX := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Tires_Crashes/tire_skid/tire_skid_01.wav"
const IMPACT_TEX := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Tires_Crashes/car_crash/car_crash_01.wav"
const GATE_TEX := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/coin/coin_01.wav"

const MIN_SKID_SPEED := 3.0   ## 低于此速度不打滑（低速轮胎是滚的不是滑的）
## 撞击音播放器数量。素材的尾音有 1.2 s（原来合成的只有 0.4 s），
## 连撞时两个播放器会互相抢，所以给到 3 个
const IMPACT_POOL := 3

## 让路给引擎用的三档（胎噪用）：
##   引擎低于 ENGINE_QUIET_DB 时不压（收油时轮胎声反而更突出）
##   引擎到 ENGINE_LOUD_DB 时压满
##   胎噪最多退 MAX_SKID_DUCK
const ENGINE_QUIET_DB := -18.0
const ENGINE_LOUD_DB := -8.0
const MAX_SKID_DUCK := 6.0
const SKID_UNDER_ENGINE_GAP := 2.0   ## 引擎响起来时，胎噪至少要比它低这么多

## 素材响度补偿：让新素材的听感跟原来合成的声音对齐
##   胎噪  按 1.6~3.2 kHz 那段能量对齐（-19.2 dB vs -22.7 dB）——
##         原来那套混音（-13 dB 天花板、给引擎让路）就是围绕这段高频调的
##   撞击  按前 0.40 s（跟旧音等长）的 RMS 对齐（-4.7 dB vs -15.5 dB）——
##         素材尾音长 3 倍，总能量高得多，不压的话连撞会叠成一片
##   过门  按前 0.26 s 的 RMS 对齐（-9.6 dB vs -10.4 dB）
const SKID_TRIM_DB := -3.5
const IMPACT_TRIM_DB := -10.8
const GATE_TRIM_DB := -0.8
const GATE_DB := -9.0             ## 过门音的基础音量（原来合成音就是这个值）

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
##   -6 dB 的话胎噪比引擎还响 3.8 dB，而且它的高频把 800 Hz 以上的频段糊死 ——
##   引擎的谐波全被盖住。压到 -13 再加上让路，引擎才听得清。
static func slip_db_for(slip_deg: float) -> float:
	if slip_deg <= 2.0:
		return -60.0
	if slip_deg <= 8.0:
		return -60.0 + (slip_deg - 2.0) * (40.0 / 6.0)
	if slip_deg <= 26.0:
		return -20.0 + (slip_deg - 8.0) * (7.0 / 18.0)
	return -13.0


## 胎噪的实际音量：要让路给引擎。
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


## 撞击强度 → 撞击音音量（分贝）
static func impact_db_for(strength: float) -> float:
	return -18.0 + 18.0 * clampf(strength, 0.0, 1.0)


var _skid: AudioStreamPlayer
var _impacts: Array[AudioStreamPlayer] = []
var _gate: AudioStreamPlayer
var _players: Array[AudioStreamPlayer] = []
var _impact_index := 0
## 一次性的车辆音（换挡 / 收油泄压）：单独一个池子，跟胎噪循环互不干扰
var _sfx: SfxPool = null
## 上一帧的挡位与踏板开度，用来判断「换挡了」「松油门了」
var _last_gear := 0
var _last_throttle := 0.0
var _shift_count := 0
var _blowoff_count := 0

# 目标音量/音高，由 update_vehicle 每帧设定；_process 平滑逼近，避免突变爆音
var _skid_db := -60.0
var _skid_pitch := 1.0
var _cur_skid_db := -60.0
var _impact_count := 0
## 车辆这一档的音量增益（分贝）：跟着设置走，平滑逼近。
## 平滑是必须的 —— 一次降 20 dB 会有「咔」的一声。
var _gain_db := 0.0


func _ready() -> void:
	# 暂停菜单里也能调「车辆音量」——菜单开着的时候整棵树是冻着的，
	# 不设 ALWAYS 的话滑条拖了也没反应（_process 不跑，音量刷不到）。
	process_mode = Node.PROCESS_MODE_ALWAYS
	_skid = _make_player("Skid", SKID_TEX, -60.0, true)
	# 撞击音共用同一个流对象（只是多开几个播放器）
	for i in IMPACT_POOL:
		var p := _make_player("Impact%d" % i, IMPACT_TEX, -60.0, false)
		if p != null:
			_impacts.append(p)
	_gate = _make_player("Gate", GATE_TEX, GATE_DB + GATE_TRIM_DB, false)
	# 换挡 / 收油泄压的播放器池
	_sfx = SfxPool.new()
	_sfx.name = "SfxPool"
	# 这个池子放的是车辆的声音（换挡 / 泄压 / 喇叭 / 车灯），
	# 所以它算「车辆」那一档，不跟菜单的点击音混在一起。
	_sfx.category = AudioSettings.Cat.VEHICLE
	add_child(_sfx)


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
	_gate = null
	_impacts.clear()


func _make_player(p_name: String, path: String, p_db: float, loop: bool) -> AudioStreamPlayer:
	var stream := load(path) as AudioStreamWAV
	if stream == null:
		push_error("音效素材 %s 载不进来（先跑一次 make import）" % path)
		return null
	if loop and stream.loop_mode != AudioStreamWAV.LOOP_FORWARD:
		push_error("循环素材 %s 没设循环：.import 里的 edit/loop_mode 要是 Forward" % path)
	var p := AudioStreamPlayer.new()
	p.name = p_name
	p.stream = stream
	p.volume_db = p_db
	add_child(p)
	_players.append(p)
	if loop:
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
	# 胎噪也要让路给引擎
	_skid_db = skid_db_with_duck(car.slip_angle, spd, car.throttle_amount) if slipping else -60.0
	# 胎噪的亮度随车速上升（声音变尖），滑得越狠越"毛"
	_skid_pitch = clampf(0.85 + spd * 0.018 + car.slip_angle * 0.004, 0.8, 1.6)
	_update_vehicle_events(car)


## 换挡音 + 收油泄压
##
## **换挡**：只在两个前进挡之间换挡时响。挂挡 / 挂倒挡（挡位 0 / -1）不响 ——
## GEVP 刹车停住会自动挂倒挡（1 → 0 → -1 两下），那一声一声响太吵。
##
## **收油泄压**：脚从油门上松开的那一瞬间。
## 用 `throttle_input`（踏板）而不是 `throttle_amount`（平滑过的）——
## 换挡时 GEVP 会把 throttle_amount 直接砍到 0，用它会把每次换挡都当成收油。
func _update_vehicle_events(car: RallyCar) -> void:
	var gear := car.current_gear
	var gear_changed := gear != _last_gear
	if gear_changed:
		var old := _last_gear
		_last_gear = gear
		if old >= 1 and gear >= 1 and _sfx != null:
			_sfx.play(SfxPool.GEAR_SHIFT, -13.0)
			_shift_count += 1
	var thr := car.throttle_input
	if _last_throttle > 0.55 and thr < 0.12 and not gear_changed and _sfx != null:
		_sfx.play(SfxPool.BLOWOFF, -14.0)
		_blowoff_count += 1
	_last_throttle = thr


## 播放一次撞击音
func play_impact(strength: float) -> void:
	if _impacts.is_empty():
		return
	var db := impact_db_for(strength)
	if db <= -17.0:
		return
	var p := _impacts[_impact_index]
	_impact_index = (_impact_index + 1) % _impacts.size()
	p.volume_db = db + IMPACT_TRIM_DB + _gain_db
	p.pitch_scale = clampf(0.82 + strength * 0.35, 0.8, 1.2)
	p.play()
	_impact_count += 1


## 播放一次过门音
##
## 过门是「做对了什么」的反馈，不能跟撞击音（做错了什么）混在一起，
## 也不能指望玩家从引擎声里分辨出来。
func play_gate() -> void:
	if _gate:
		_gate.play()


## 喇叭（G 键）：按一下响一声。
##
## 不做「按住持续鸣」：窗口失焦时松开键的事件收不到，
## 一个卡住的喇叭是停不下来的那种烦。
func play_horn() -> void:
	if _sfx == null:
		return
	_sfx.play(SfxPool.HORN, -10.0)


## 车灯开关（H 键）那声「咔」
func play_light_switch() -> void:
	if _sfx == null:
		return
	_sfx.play(SfxPool.LIGHT_SWITCH, -14.0)


func _process(delta: float) -> void:
	# 车辆这一档的音量：跟着设置走，改完下一帧就生效（不用重开比赛）。
	_gain_db = lerpf(_gain_db, AudioSettings.total_db(AudioSettings.Cat.VEHICLE),
		1.0 - exp(-10.0 * delta))
	if _skid:
		_cur_skid_db = lerpf(_cur_skid_db, _skid_db, 1.0 - exp(-9.0 * delta))
		_skid.volume_db = _cur_skid_db + SKID_TRIM_DB + _gain_db
		_skid.pitch_scale = _skid_pitch
	if _gate:
		# 过门音是常驻播放器（不是放一次重设一次音量），
		# 所以它的音量得每帧跟着设置刷。
		_gate.volume_db = GATE_DB + GATE_TRIM_DB + _gain_db


# ---------------------------------------------------------------- 量化验收用

## 当前胎噪实际音量（分贝，不含素材响度补偿）
func skid_db() -> float:
	return _cur_skid_db


## 撞击音播放次数
func impact_count() -> int:
	return _impact_count


## 换挡音播放次数
func shift_count() -> int:
	return _shift_count


## 收油泄压音播放次数
func blowoff_count() -> int:
	return _blowoff_count
