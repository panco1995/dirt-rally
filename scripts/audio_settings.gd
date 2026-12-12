class_name AudioSettings
extends RefCounted
## 音频设置：总音量 + 四个分项（音乐 / 引擎 / 车辆 / 音效）。
##
## 为什么单独一个文件：这套参数同时被四个地方用 ——
##   bgm_player.gd（音乐）、engine_audio.gd（引擎）、audio_fx.gd（车辆）、
##   sfx_pool.gd（界面 / 提示音），菜单再拿它画滑条。
## 跟 GraphicsSettings 一个套路：唯一定义处，两边各取所需，
## 不然改一处必然漏另一处。
##
## 存储：user://settings.cfg 的 audio 段，每项一个 0~1 的浮点（线性音量）。
##
## **默认值全是 1.0** —— 第一次进游戏的听感必须和开这个设置之前一模一样
## （跟图形设置「默认值就是现在的效果」同一个原则）。
##
## 音量怎么变成增益：**v² 曲线**。
## 线性映射的话滑条拉到一半只降 6 dB，听着比「一半」响得多；
## 平方曲线下 50% 约等于 -12 dB，手感跟大部分游戏的音量条一致。
##
## **缓存的失效不靠调用方记得调 refresh()**：盘上配置一改
## （GameSettings.config_version 变了）就自动重读。
## 引擎 / 胎噪 / BGM 每帧都要读这个值，忘了刷新就是「菜单里音量条动了、
## 游戏里还是老音量」—— 静悄悄失效，玩家只会当成「这设置没用」。

const SECTION := "audio"

## 音量分项。MASTER 是总音量 —— 它会**加到每一个分项上**，
## 所以「总音量 0」= 全静音，不用每个分项都归零。
enum Cat { MASTER, MUSIC, ENGINE, VEHICLE, SFX }

## 0 音量时的静默档（分贝）。不用 -inf：-inf 加到别的分贝上会变成 NaN。
const MUTE_DB := -60.0

## 每一项：
##   id       存进设置文件的键名
##   label    这一项名字的 i18n key
##   default  默认值（线性音量 0~1）
##
## **顺序必须和 Cat 枚举一致** —— total_db() 是按下标取值的，
## 两边错位就是「调了音乐音量结果引擎变了」。
const OPTIONS := [
	{"id": "master", "label": "audio.master", "default": 1.0},
	{"id": "music", "label": "audio.music", "default": 1.0},
	{"id": "engine", "label": "audio.engine", "default": 1.0},
	{"id": "vehicle", "label": "audio.vehicle", "default": 1.0},
	{"id": "sfx", "label": "audio.sfx", "default": 1.0},
]


## 选项总数
static func count() -> int:
	return OPTIONS.size()


## 这一项的名字（i18n key）
static func label_key(idx: int) -> String:
	return str(OPTIONS[idx]["label"])


## 设一项的值（0~1）。写盘前先更新内存里的缓存。
##
## 拖滑条时每改一下就写一次盘，缓存跟着失效的话，
## 四个音频节点每帧都得把盘重读一遍 —— 纯浪费。
static func set_value(idx: int, v: float) -> void:
	v = clampf(v, 0.0, 1.0)
	_ensure()
	if idx >= 0 and idx < _cache.size():
		_cache[idx] = v
	var cfg := GameSettings.load_config()
	cfg.set_value(SECTION, str(OPTIONS[idx]["id"]), v)
	GameSettings.save_config(cfg)
	# 写盘会让 config_version +1，缓存的版本号得跟上 ——
	# 不然下一次读会以为缓存过期，又去把盘读一遍。
	_cache_version = GameSettings.config_version


## 全部恢复默认
static func reset_all() -> void:
	var cfg := GameSettings.load_config()
	for o: Dictionary in OPTIONS:
		cfg.set_value(SECTION, str(o["id"]), float(o["default"]))
	GameSettings.save_config(cfg)
	_cache = []
	for o: Dictionary in OPTIONS:
		_cache.append(float(o["default"]))
	_cache_version = GameSettings.config_version


## 线性音量（0~1）→ 增益（分贝）。0 = 静默（不是 -inf）。
static func db_of(v: float) -> float:
	v = clampf(v, 0.0, 1.0)
	if v <= 0.0:
		return MUTE_DB
	return linear_to_db(v * v)


# ---------------------------------------------------------------- 便捷读取
#
# 引擎 / 胎噪 / BGM 每帧都要用这几个值，不能每帧去读盘 —— 所以这里做一层缓存。
#
# ⚠️ 缓存的失效**不靠调用方记得调 refresh()**：盘上配置一改
# （GameSettings.config_version 变了）就自动重读。
# 靠手动失效的话，某个改设置的路径忘了调 refresh，
# 结果就是「菜单里音量条动了、游戏里还是老音量」。

static var _cache: Array = []
static var _cache_version := -1


## 主动刷新缓存（写完盘调一次也没坏处，但已经不需要靠它了）
static func refresh() -> void:
	_cache = _read_from_disk()
	_cache_version = GameSettings.config_version


## 盘上配置变过就重读缓存
static func _ensure() -> void:
	if _cache_version != GameSettings.config_version or _cache.size() != OPTIONS.size():
		refresh()


## 从盘上读一遍所有项（只读一次盘）
static func _read_from_disk() -> Array:
	var cfg := GameSettings.load_config()
	var out: Array = []
	for o: Dictionary in OPTIONS:
		var v := float(cfg.get_value(SECTION, str(o["id"]), float(o["default"])))
		out.append(clampf(v, 0.0, 1.0))
	return out


## 一次读完所有项的当前值（走缓存：盘上没改就不重读）
static func values() -> Array:
	_ensure()
	return _cache.duplicate()


## 这一项当前的值（0~1）
static func value_of(idx: int) -> float:
	_ensure()
	return float(_cache[idx])


## 这一类声音最终要加多少分贝 = 总音量 + 分项音量。
##
## 总音量加在每个分项上，所以「总音量 0」= 全静音。
##
## 引擎 / 胎噪的**混音基准**（EngineAudio.db_for / AudioFx.skid_db_with_duck）
## 不走这里 —— 那两个算的是「引擎该有多响」，
## 把玩家的音量偏好混进去的话，胎噪让路给引擎的判断就歪了。
static func total_db(cat: int) -> float:
	_ensure()
	var m := db_of(float(_cache[Cat.MASTER]))
	if cat == Cat.MASTER:
		return m
	return m + db_of(float(_cache[cat]))
