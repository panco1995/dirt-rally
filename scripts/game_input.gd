class_name InputBindings
extends Node
## 自动注册输入动作，免去手写 project.godot 的 input 段落。
## 同时负责用户自定义按键：启动时从 user://settings.cfg 读覆盖，菜单里可重新绑定。

const ACTIONS := {
	"throttle": [KEY_W, KEY_UP],
	"brake": [KEY_S, KEY_DOWN],
	"steer_left": [KEY_A, KEY_LEFT],
	"steer_right": [KEY_D, KEY_RIGHT],
	"handbrake": [KEY_SPACE],
	"reset_car": [KEY_R],
	"restart_race": [KEY_ENTER],
	"toggle_hud": [KEY_H],
}

## 动作的中文名（菜单里显示）
const ACTION_LABELS := {
	"throttle": "油门",
	"brake": "刹车",
	"steer_left": "左转",
	"steer_right": "右转",
	"handbrake": "手刹",
	"reset_car": "复位到检查点",
	"restart_race": "重开比赛",
	"toggle_hud": "HUD 开关",
}

## 常用键的显示名。键码是逻辑键码（转换过物理键码之后的那个）。
const KEY_LABELS := {
	KEY_UP: "↑",
	KEY_DOWN: "↓",
	KEY_LEFT: "←",
	KEY_RIGHT: "→",
	KEY_SPACE: "空格",
	KEY_ENTER: "回车",
	KEY_ESCAPE: "Esc",
	KEY_SHIFT: "Shift",
	KEY_CTRL: "Ctrl",
	KEY_ALT: "Alt",
	KEY_TAB: "Tab",
}

## 用户自定义绑定：{action: [physical_keycode, ...]}。为空表示用默认。
var _custom: Dictionary = {}


func _enter_tree() -> void:
	_register_defaults()
	_load_custom()


func _register_defaults() -> void:
	for action_name in ACTIONS.keys():
		if not InputMap.has_action(action_name):
			InputMap.add_action(action_name, 0.2)
		for code in ACTIONS[action_name]:
			var ev := InputEventKey.new()
			ev.physical_keycode = code
			InputMap.action_add_event(action_name, ev)


func _load_custom() -> void:
	var custom := GameSettings.load_bindings()
	for action in custom.keys():
		if not ACTIONS.has(action):
			continue
		_custom[action] = (custom[action] as Array).duplicate()
		_apply(action, _custom[action])


## 把某个 action 的键位事件整个换掉
func _apply(action: String, codes: Array) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action, 0.2)
	InputMap.action_erase_events(action)
	for code in codes:
		var ev := InputEventKey.new()
		ev.physical_keycode = code
		InputMap.action_add_event(action, ev)


## 重新绑定并写盘。physical_codes 是物理键码数组（可以多个键触发同一动作）。
func rebind(action: String, physical_codes: Array) -> bool:
	if not ACTIONS.has(action):
		return false
	_custom[action] = physical_codes.duplicate()
	_apply(action, physical_codes)
	GameSettings.save_bindings(_custom)
	return true


## 恢复某个动作的默认键位（写盘）
func reset_action(action: String) -> bool:
	if not ACTIONS.has(action):
		return false
	_custom.erase(action)
	_apply(action, ACTIONS[action])
	GameSettings.save_bindings(_custom)
	return true


## 恢复全部默认键位（写盘）
func reset_all() -> void:
	_custom.clear()
	for action in ACTIONS.keys():
		_apply(action, ACTIONS[action])
	GameSettings.save_bindings(_custom)


## 当前某个动作的物理键码列表
func current_bindings(action: String) -> Array:
	var out: Array = []
	if not InputMap.has_action(action):
		return out
	for ev in InputMap.action_get_events(action):
		if ev is InputEventKey and ev.physical_keycode != 0:
			out.append(ev.physical_keycode)
	return out


## 物理键码 -> 可读键名（"W" / "空格" / "↑"）
static func key_name(code: int) -> String:
	var logical := code
	# headless 没有显示服务，physical -> logical 的转换不被支持（会刷一屏 ERROR）。
	# 这时直接拿物理键码显示，键名一样对。
	if DisplayServer.get_name() != "headless":
		var conv := DisplayServer.keyboard_get_keycode_from_physical(code)
		if conv != 0:
			logical = conv
	# OS.get_keycode_string 给的是 "Up" / "Down" / "Space" 这种英文名，
	# 菜单里换成符号和中文，跟游戏内的提示一致。
	if KEY_LABELS.has(logical):
		return KEY_LABELS[logical]
	var s := OS.get_keycode_string(logical)
	return s if not s.is_empty() else "Key%d" % code


## 当前绑定的人类可读文本："W / ↑"
func binding_text(action: String) -> String:
	var codes := current_bindings(action)
	if codes.is_empty():
		return "未绑定"
	var parts: Array[String] = []
	for c in codes:
		parts.append(key_name(c))
	return " / ".join(parts)
