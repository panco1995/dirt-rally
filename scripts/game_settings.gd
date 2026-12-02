class_name GameSettings
extends RefCounted
## 用户设置持久化：难度 + 按键绑定。存在 user://settings.cfg。
##
## 难度目前只有「中等」真正实现 —— AI 的限速与安全系数都是按中等调校的，
## 简单 / 困难在菜单里会显示，但标为未实现、不可选。
## 以后真要做简单 / 困难，改的是 AI 参数（见 AIDriver.max_speed / safety_factor），
## 不是这里的存储逻辑。

const PATH := "user://settings.cfg"

enum Difficulty { EASY, NORMAL, HARD }

const DIFFICULTY_NAMES := ["简单", "中等", "困难"]
## 只有「中等」可用。菜单里其余两档显示为灰字不可点。
const DIFFICULTY_SUPPORTED := [false, true, false]


static func load_config() -> ConfigFile:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return ConfigFile.new()
	return cfg


static func save_config(cfg: ConfigFile) -> bool:
	return cfg.save(PATH) == OK


static func get_difficulty() -> int:
	var cfg := load_config()
	var v := int(cfg.get_value("difficulty", "level", Difficulty.NORMAL))
	if v < 0 or v >= DIFFICULTY_SUPPORTED.size():
		return Difficulty.NORMAL
	if not DIFFICULTY_SUPPORTED[v]:
		return Difficulty.NORMAL
	return v


static func set_difficulty(d: int) -> void:
	var cfg := load_config()
	cfg.set_value("difficulty", "level", d)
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
