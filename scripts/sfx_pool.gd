extends Node
class_name SfxPool
## 一次性音效的播放器池：菜单点击、页面进出、倒计时提示、换挡、完赛提示……
##
## 为什么自己做一个池：
##   * 一个 AudioStreamPlayer 同时只能放一个流，连着点几个按钮会互相打断。
##   * 池子里的播放器轮着用，短时间连点也能各响各的。
##   * **音量分档写在这里**：素材的峰值全是 -1.0 dB（统一归一化过的），
##     直接播会顶得耳朵疼；点击、页面音、提示音各给一档。
##
## 素材来自 SynthForge 的 Arcade & UI / Vehicles & Engines 免费包（可商用、免署名）。
##
## 用法：
##   var a := SfxPool.new(); add_child(a)
##   a.play_role("click")               # 菜单角色的音（档位已经定好）
##   a.play(SfxPool.GO, -8.0)           # 原始路径 + 音量

## 池子大小：菜单连点、倒计时 + GO 叠两层，8 个够用
const POOL_SIZE := 8

# ---------------------------------------------------------------- 素材路径
## 菜单类（Arcade & UI 包）
const CLICK := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/click/click_01.wav"
const PAGE_IN := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/menu_open/menu_open_01.wav"
const PAGE_OUT := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/menu_close/menu_close_01.wav"
const CONFIRM := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/confirm/confirm_01.wav"
const CANCEL := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/cancel/cancel_01.wav"
const TOGGLE := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/toggle/toggle_01.wav"
const ERROR := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/error/error_01.wav"
## 倒计时三声：越来越高的「滴」，1 那声改成上滑音，接到 GO 更顺
const COUNT_3 := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/blip/blip_02.wav"
const COUNT_2 := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/blip/blip_01.wav"
const COUNT_1 := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/pickup/pickup_01.wav"
## GO：上滑的「充能」+ 一层呼啸，配 HUD 里 GO 字的冲刺动画
const GO := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/powerup/powerup_01.wav"
const GO_WHOOSH := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/whoosh/whoosh_01.wav"
## 比赛事件
const LAP := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/levelup/levelup_02.wav"
const BEST := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/sparkle/sparkle_01.wav"
const FINISH := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/Arcade/levelup/levelup_01.wav"
## 车辆事件（Vehicles & Engines 包）
## 换挡：0.35 s，实际只有前 0.1 s 有能量（一记「咔」）
const GEAR_SHIFT := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Engines/gear_shift/gear_shift_01.wav"
## 收油泄压：0.65 s，从 -13 dB 一路泄到 -43 dB
const BLOWOFF := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Engines/turbo_blowoff/turbo_blowoff_01.wav"
## 点火：2.37 s —— 前 0.6 s 是起动机突突，之后稳住
const START_UP := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Engines/start_up/start_up_01.wav"
## 熄火：1.5 s，从 -4 dB 一路衰减到 -20 dB
const SHUT_OFF := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Engines/shut_off/shut_off_01.wav"
## 提示音（Arcade & UI 包）
const FLIP := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/error/error_01.wav"
const RESET := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/pop/pop_01.wav"
## 车外的东西：喇叭（G 键）、车灯开关（H 键）
const HORN := "res://assets/sounds/Vehicles_Engines_SFX_FREE_Lite_34/WAV/Horns_Doors/horn/horn_01.wav"
const LIGHT_SWITCH := "res://assets/sounds/ArcadeUI_SFX_FREE_Lite_56/WAV/UI/toggle/toggle_01.wav"

## 菜单角色的音 + 音量档。
## 名字跟调用点一一对应：`play_role("page_in")`。
const ROLES := {
	"click": [CLICK, -10.0],
	"page_in": [PAGE_IN, -10.0],
	"page_out": [PAGE_OUT, -10.0],
	"confirm": [CONFIRM, -7.0],
	"cancel": [CANCEL, -10.0],
	"toggle": [TOGGLE, -12.0],
	"error": [ERROR, -9.0],
}

## 这一池子里的声音算哪一类音量（AudioSettings.Cat）。
##
## 菜单 / HUD 的池子用默认的「音效」（点击、翻页、倒计时、圈数、完赛…）；
## AudioFx 自己那个池子（换挡 / 泄压 / 喇叭 / 车灯）设成「车辆」。
var category: int = AudioSettings.Cat.SFX

var _players: Array[AudioStreamPlayer] = []
var _next := 0
var _count := 0


func _ready() -> void:
	for i in POOL_SIZE:
		var p := AudioStreamPlayer.new()
		p.name = "Sfx%d" % i
		add_child(p)
		_players.append(p)


## 放一个音。db 是音量（分贝），pitch 是音高倍率。
func play(path: String, db: float = -10.0, pitch: float = 1.0) -> void:
	if path.is_empty() or _players.is_empty():
		return
	var stream := load(path) as AudioStreamWAV
	if stream == null:
		push_error("音效素材 %s 载不进来（先跑一次 make import）" % path)
		return
	var p := _players[_next]
	_next = (_next + 1) % _players.size()
	p.stream = stream
	# 音量 = 素材档位 + 这一类的音量设置（总音量已经含在 total_db 里）
	p.volume_db = db + AudioSettings.total_db(category)
	p.pitch_scale = pitch
	p.play()
	_count += 1


## 放一个「角色」的音（菜单里用），音量档在 ROLES 里定好了。
## 角色名不认识就什么都不放 —— 不认识的名字说明调用点写错了，宁可没声音也不要报错刷屏。
func play_role(role: String) -> void:
	if not ROLES.has(role):
		return
	var r: Array = ROLES[role]
	play(str(r[0]), float(r[1]))


## 放两个音（叠在一起）。GO 就是「充能 + 呼啸」两层。
func play_pair(path_a: String, db_a: float, path_b: String, db_b: float) -> void:
	play(path_a, db_a)
	play(path_b, db_b)


## 已经放了多少个音。
## 菜单用它判断「这次操作有没有已经带响音了」——
## 比如点了会跳页面的按钮，页面音已经响过了，就不要再叠一个点击音。
func sfx_count() -> int:
	return _count
