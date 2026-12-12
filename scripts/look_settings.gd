class_name LookSettings
extends RefCounted
## 视角设置：镜头用哪个视角 + 鼠标视角的开关 / 灵敏度 / 回中。
##
## 为什么单独一个文件：这套参数同时被 CameraRig（读）和菜单（改）用。
## 跟 GraphicsSettings 一个套路 —— 唯一定义处，两边各取所需，
## 不然改一处必然漏另一处。
##
## 存储：user://settings.cfg 的 look 段，每项一个下标（int）。
##
## 默认值 = 第一次进游戏就能用的状态：视角开着、灵敏度居中、停手回中。
## 别的赛车游戏和 GTA 都是鼠标视角默认开着的，开着才符合直觉。

## 选项下标（和 OPTIONS 的顺序一一对应）
enum Opt { ENABLED, SENSITIVITY, RECENTER, VIEW }

## 灵敏度档位 → 实际值（**度 / 像素**）。
##
## 数值怎么定的：Godot 官方 3D 教程的 mouse look 用 0.0025 弧度/像素
## （= 0.143 度/像素），鼠标横移 100 px 转 14°。
## 居中档取 0.12 度/像素，比教程那档略慢 —— 教程那档偏灵敏，
## 在 1920 宽的屏上横移一整屏要转 230°，容易转晕。
const SENSITIVITY_DEG := [0.05, 0.08, 0.12, 0.18, 0.28]

## 每一项：
##   id       存进设置文件的键名
##   label    这一项名字的 i18n key
##   values   可选值的 i18n key（按这个顺序循环切换）
##   default  默认下标
const OPTIONS := [
	{
		"id": "enabled", "label": "look.enabled",
		"values": ["look.on", "look.off"], "default": 0,
	},
	{
		"id": "sensitivity", "label": "look.sensitivity",
		"values": ["look.sens_very_slow", "look.sens_slow", "look.sens_normal",
			"look.sens_fast", "look.sens_very_fast"], "default": 2,
	},
	{
		"id": "recenter", "label": "look.recenter",
		"values": ["look.on", "look.off"], "default": 0,
	},
	{
		# 镜头用哪个视角。存的是 **CameraRig.VIEWS 的下标**（跟 CameraRig.view 同一个数），
		# 值列表不写死 —— option() 里按视角表现算，视角表加一项这里就多一项。
		"id": "view", "label": "look.view",
		"values": [], "default": 0,
	},
]


## 选项总数
static func count() -> int:
	return OPTIONS.size()


## 取一项的定义
##
## 「视角」这一项的 values 是**现算**的：按 CameraRig.VIEWS 的顺序取每个视角的名字 key。
## 写死一份副本的话，视角表加一项这里就少一项 —— 菜单上看着能选，
## 选下去镜头却不是那个，而且完全不报错。
static func option(idx: int) -> Dictionary:
	var o: Dictionary = OPTIONS[idx]
	if str(o["id"]) != "view":
		return o
	var out := o.duplicate()
	var keys: Array = []
	for v: Dictionary in CameraRig.VIEWS:
		keys.append(str(v["name"]))
	out["values"] = keys
	return out


## 这一项的名字（i18n key）
static func label_key(idx: int) -> String:
	return str(option(idx)["label"])


## 一次读完所有项的当前值（只读一次盘）。
static func values() -> Array:
	var cfg := GameSettings.load_config()
	var out: Array = []
	for i in OPTIONS.size():
		var o := option(i)
		var v := int(cfg.get_value("look", str(o["id"]), int(o["default"])))
		out.append(_clamp_value(o, v))
	return out


## 这一项当前选中的值下标
static func value_of(idx: int) -> int:
	return int(values()[idx])


## 值下标 -> 显示文案（已翻译）
static func label_of(idx: int, v: int) -> String:
	var values_arr: Array = option(idx)["values"]
	return I18n.t(str(values_arr[clampi(v, 0, values_arr.size() - 1)]))


## 当前值的显示文案（已翻译）
static func value_label(idx: int) -> String:
	return label_of(idx, value_of(idx))


## 值越界（配置文件被手改过 / 选项表改过）一律回落到默认值。
static func _clamp_value(o: Dictionary, v: int) -> int:
	if v < 0 or v >= (o["values"] as Array).size():
		return int(o["default"])
	return v


## 设一项的值。越界的值会被夹回合法范围，不写坏数据进设置文件。
static func set_value(idx: int, v: int) -> void:
	var values_arr: Array = option(idx)["values"]
	v = clampi(v, 0, values_arr.size() - 1)
	var cfg := GameSettings.load_config()
	cfg.set_value("look", str(option(idx)["id"]), v)
	GameSettings.save_config(cfg)


## 切到下一个值（到头就绕回第一个）
static func cycle(idx: int) -> void:
	set_value(idx, (value_of(idx) + 1) % (option(idx)["values"] as Array).size())


## 全部恢复默认
static func reset_all() -> void:
	var cfg := GameSettings.load_config()
	for o: Dictionary in OPTIONS:
		cfg.set_value("look", str(o["id"]), int(o["default"]))
	GameSettings.save_config(cfg)


# ---------------------------------------------------------------- 便捷读取
#
# CameraRig 每帧都要用这几个值，不能每帧去读盘 —— 所以这里做一层缓存。
#
# ⚠️ 缓存的失效**不靠调用方记得调 refresh()**：盘上配置一改
# （GameSettings.config_version 变了）就自动重读。
# 靠手动失效的话，某个改设置的路径忘了调 refresh，
# 结果就是「菜单里灵敏度变了、游戏里手感还是老的」——
# 静悄悄失效，玩家根本看不出来，只能当成「这设置没用」。

static var _cache: Array = []
static var _cache_version := -1


## 主动刷新缓存（写完盘调一次也没坏处，但已经不需要靠它了）
static func refresh() -> void:
	_cache = values()
	_cache_version = GameSettings.config_version


## 盘上配置变过就重读缓存
static func _ensure() -> void:
	if _cache_version != GameSettings.config_version:
		refresh()


## 鼠标视角开着吗
static func enabled() -> bool:
	_ensure()
	return int(_cache[Opt.ENABLED]) == 0


## 灵敏度（度 / 像素）
static func sensitivity_deg() -> float:
	_ensure()
	return float(SENSITIVITY_DEG[clampi(int(_cache[Opt.SENSITIVITY]), 0,
		SENSITIVITY_DEG.size() - 1)])


## 停手之后视角自动回中吗
static func recenter() -> bool:
	_ensure()
	return int(_cache[Opt.RECENTER]) == 0


## 镜头用哪个视角（CameraRig.VIEWS 的下标）
##
## 开赛时读它（主场景），游戏里按 V 切完也写回它 —— 两边走的是同一个数，
## 所以「游戏里切到驾驶座 → 下次开赛还是驾驶座」是白来的。
static func view_index() -> int:
	_ensure()
	return int(_cache[Opt.VIEW])
