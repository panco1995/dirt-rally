extends Node
class_name BgmPlayer
## 背景音乐：菜单一首循环播，比赛三首随机轮播。
##
## 规则：
##   菜单 —— `bgm_menu_synthwave`，素材在 .import 里设了 loop=true，所以是无缝循环，
##           不会触发 finished 信号
##   比赛 —— 三首轮流放，**播完切到一首没在放过的**（不会紧接着重复同一首）；
##           三首都放完再回到第一首
##
## 音量比音效低一档（BGM_DB），背景音乐不能盖住引擎和提示音。

const MENU_TRACK := "res://assets/music/bgm_menu_synthwave.mp3"
const RACE_TRACKS := [
	"res://assets/music/bgm_race_dnb.mp3",
	"res://assets/music/bgm_race_electro.mp3",
	"res://assets/music/bgm_race_techno.mp3",
]

## BGM 的音量（分贝）。素材本身是正常响度的成品音乐，
## 压得比音效低一档，背景音乐才盖不住引擎声和提示音
const BGM_DB := -15.0

var _player: AudioStreamPlayer
var _mode := ""          ## "menu" / "race" / ""（空 = 没在放）
var _current := -1       ## 当前放的是 RACE_TRACKS 的第几首（-1 = 菜单或没在放）
## 音乐这一档的音量增益（分贝）：跟着设置走，平滑逼近。
## 平滑是必须的 —— 一次降 20 dB 会有「咔」的一声。
var _gain_db := 0.0


func _ready() -> void:
	# 暂停菜单里也能调 BGM 音量 —— 菜单开着的时候整棵树是冻着的，
	# 不设 ALWAYS 的话滑条拖了也没反应（_process 不跑，音量刷不到）。
	process_mode = Node.PROCESS_MODE_ALWAYS
	_gain_db = AudioSettings.total_db(AudioSettings.Cat.MUSIC)
	_player = AudioStreamPlayer.new()
	_player.name = "BgmStream"
	_player.volume_db = BGM_DB + _gain_db
	add_child(_player)
	_player.finished.connect(_on_finished)


## 放菜单那一首（循环）。
func play_menu() -> void:
	if _mode == "menu" and _player.playing:
		return
	_mode = "menu"
	_current = -1
	_play(MENU_TRACK)


## 切到比赛的随机轮播。已经在放比赛音乐就接着放，不打断当前这首。
func play_race() -> void:
	if _mode == "race" and _player.playing:
		return
	_mode = "race"
	_pick_next()


## 停掉背景音乐
func stop() -> void:
	_mode = ""
	_current = -1
	if _player != null:
		_player.stop()


## 当前在放什么（给界面显示 / 调试用）
func current_track() -> String:
	if _current >= 0 and _current < RACE_TRACKS.size():
		return str(RACE_TRACKS[_current]).get_file()
	return MENU_TRACK.get_file() if _mode == "menu" else ""


## 挑下一首的下标：不会挑中当前这首（至少两首的时候）。
## 抽成纯函数，门禁不用音频设备也能验「不会接着重复同一首」。
static func pick_next_index(current: int, count: int) -> int:
	if count <= 0:
		return -1
	if count == 1:
		return 0
	var idx := randi() % (count - 1)
	if idx >= current:
		idx += 1
	return idx


func _pick_next() -> void:
	var n := RACE_TRACKS.size()
	var idx := pick_next_index(_current, n)
	if idx < 0:
		return
	_current = idx
	_play(str(RACE_TRACKS[idx]))


func _play(path: String) -> void:
	if _player == null:
		return
	var stream := load(path) as AudioStream
	if stream == null:
		push_error("BGM 素材 %s 载不进来（先跑一次 make import）" % path)
		return
	_player.stream = stream
	_player.volume_db = BGM_DB + _gain_db
	_player.play()


## 音乐这一档的音量：跟着设置走，改完下一帧就生效。
func _process(delta: float) -> void:
	_gain_db = lerpf(_gain_db, AudioSettings.total_db(AudioSettings.Cat.MUSIC),
		1.0 - exp(-10.0 * delta))
	if _player != null:
		_player.volume_db = BGM_DB + _gain_db


func _on_finished() -> void:
	match _mode:
		"menu":
			# 菜单那首在 .import 里设了 loop=true，正常不会走到这里；
			# 万一有人把 loop 改了，这里兜底重播
			_play(MENU_TRACK)
		"race":
			_pick_next()
