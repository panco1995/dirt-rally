class_name GameSettings
extends RefCounted
## 用户设置持久化：难度 + 按键绑定 + 语言 + 时间。存在 user://settings.cfg。
##
## 难度档位本身在 GameDifficulty（那边是唯一的定义处：名字 + AI 参数 + 轮胎），
## 这里只管存一个 int —— 换难度不用改存储逻辑。
## 时间档位同理：定义在 Daylight，这里只存一个下标。

const PATH := "user://settings.cfg"


static func load_config() -> ConfigFile:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return ConfigFile.new()
	return cfg


static func save_config(cfg: ConfigFile) -> bool:
	return cfg.save(PATH) == OK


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


## 某台车的漆色（CarPaint 调色板里的 id）。
##
## **按车型分别存**：三台车各记各的颜色（键 = "paint_" + 车型 id）。
## 存 id 不存颜色值：调色板改了颜色，老存档指的还是同一个「迈阿密黄」。
##
## 没存过返回空串 —— 默认漆色由车型表自己定（见 CarPaint.paint_id_for），
## 这里不猜，也就不需要认识车型表（GameSettings 不能反过来引用 GameMenu，
## 否则两个脚本会互相引用、编译期成环）。
static func get_paint(car_id: String) -> String:
	if car_id.is_empty():
		return ""
	var cfg := load_config()
	return str(cfg.get_value("cars", "paint_" + car_id, ""))


static func set_paint(car_id: String, paint_id: String) -> void:
	if car_id.is_empty():
		return
	var cfg := load_config()
	if paint_id.is_empty():
		# 空 = 没选过：把键删掉，别在文件里留一行空值
		cfg.erase_section_key("cars", "paint_" + car_id)
	else:
		cfg.set_value("cars", "paint_" + car_id, paint_id)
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
