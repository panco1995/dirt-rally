class_name GameSettings
extends RefCounted
## 用户设置持久化：难度 + 按键绑定 + 语言 + 时间。存在 user://settings.cfg。
##
## 难度档位本身在 GameDifficulty（那边是唯一的定义处：名字 + AI 参数 + 轮胎），
## 这里只管存一个 int —— 换难度不用改存储逻辑。
## 时间档位同理：定义在 Daylight，这里只存一个下标。

const PATH := "user://settings.cfg"

## 盘上配置的版本号。每写一次盘 +1。
##
## 别的模块据此判断「自己的缓存过期了」—— 不靠调用方记得手动失效：
## 忘了的话就是「菜单里数字变了、游戏里没变」，最难自查的那种坑。
static var config_version := 0


static func load_config() -> ConfigFile:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return ConfigFile.new()
	return cfg


static func save_config(cfg: ConfigFile) -> bool:
	# 迁移：车漆不再落盘（玩家挑的颜色只在这次运行里有效，见 GameMenu._paint_choice）。
	# 老存档里还留着 [cars] paint_* 的键 —— 顺手清掉，别留死数据。
	if cfg.has_section("cars"):
		for k in cfg.get_section_keys("cars"):
			if str(k).begins_with("paint_"):
				cfg.erase_section_key("cars", k)
	var ok := cfg.save(PATH) == OK
	if ok:
		# 版本号 +1：靠它的模块（见 LookSettings）会知道缓存该扔了
		config_version += 1
	return ok


## 当前难度档位（GameDifficulty.Level 的值）。
## 读不到 / 越界一律回落到中等。
static func get_difficulty() -> int:
	var cfg := load_config()
	var v := int(cfg.get_value("difficulty", "level", GameDifficulty.Level.NORMAL))
	if v < 0 or v >= GameDifficulty.count():
		return GameDifficulty.Level.NORMAL
	return v


static func set_difficulty(d: int) -> void:
	if d < 0 or d >= GameDifficulty.count():
		d = GameDifficulty.Level.NORMAL
	var cfg := load_config()
	cfg.set_value("difficulty", "level", d)
	save_config(cfg)


## 引擎调教（VehicleTuning 的 id）。
## 读不到 / 认不出来的 id 一律回落到默认调教。
static func get_tuning() -> String:
	var cfg := load_config()
	var v := str(cfg.get_value("tuning", "id", VehicleTuning.default_id()))
	if not VehicleTuning.ids().has(v):
		return VehicleTuning.default_id()
	return v


static func set_tuning(id: String) -> void:
	if not VehicleTuning.ids().has(id):
		id = VehicleTuning.default_id()
	var cfg := load_config()
	cfg.set_value("tuning", "id", id)
	save_config(cfg)


## 当前时间档位（Daylight 的下标：清晨 / 正午 / 黄昏 / 夜间）。
##
## 存的是**下标**不是 id：下标改动会让老存档指向另一个时刻，
## 而存 id 的话老存档至少还认得出自己选的是啥。所以这里存 id，读取时再换算成下标。
##
## 读不到 / 认不出来一律回落到正午（默认就是白天）。
static func get_time_of_day() -> int:
	var cfg := load_config()
	var v := str(cfg.get_value("world", "time_of_day", Daylight.id_of(1)))
	return Daylight.index_of(v)


static func set_time_of_day(idx: int) -> void:
	var cfg := load_config()
	cfg.set_value("world", "time_of_day", Daylight.id_of(idx))
	save_config(cfg)


## 界面语言。默认英文（见 I18n.DEFAULT_LANG）。
## 这里只管存，不校验 —— 支持哪些语言由 I18n 说了算（那边不能反过来引用
## GameSettings，否则两个脚本会互相引用、编译期成环）。
static func get_language() -> String:
	var cfg := load_config()
	return str(cfg.get_value("language", "code", "en"))


static func set_language(code: String) -> void:
	var cfg := load_config()
	cfg.set_value("language", "code", code)
	save_config(cfg)


## 读用户自定义按键绑定：{action: [physical_keycode, ...]}
static func load_bindings() -> Dictionary:
	var cfg := load_config()
	var out: Dictionary = {}
	if not cfg.has_section("bindings"):
		return out
	for action in cfg.get_section_keys("bindings"):
		var v = cfg.get_value("bindings", action, [])
		if v is Array:
			out[action] = v.duplicate()
	return out


static func save_bindings(bindings: Dictionary) -> bool:
	var cfg := load_config()
	# 整个 section 替换掉，而不是只覆盖给到的键 ——
	# 否则「恢复默认」（传空表 / 少了某个 action）只删内存不删盘，
	# 下次启动用户改过的键又回来了。
	if cfg.has_section("bindings"):
		cfg.erase_section("bindings")
	for action in bindings.keys():
		cfg.set_value("bindings", action, bindings[action])
	return save_config(cfg)
