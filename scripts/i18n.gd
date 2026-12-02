class_name I18n
extends RefCounted
## 多语言：默认英文，另外支持中文 / 日语。
##
## 翻译表放在 res://locales/<语言>.json，运行时用 FileAccess 读。
## 缺 key 时回退到英文；英文也缺就把 key 本身显示出来 ——
## 一眼看得出是漏翻，而不是显示成空白。
##
## 用**静态**方法而不是 autoload：菜单脚本要能在无头门禁（-s）下编译，
## 而 -s 主脚本是在 autoload 注册之前编译的，编译期解析不到 autoload 标识符
## （见 README「踩过的两个坑」①）。静态方法没这个问题：
## class_name 任何时候都能解析。

## 默认语言。用户没选过语言时用它。
const DEFAULT_LANG := "en"
## 支持的语言，顺序 = 语言页里的显示顺序
const SUPPORTED := ["en", "zh_CN", "ja"]
## 翻译表目录
const DIR := "res://locales/"

## 当前语言代码。空 = 还没从设置里读过。
static var _lang := ""
## 已加载的翻译表：lang -> Dictionary
static var _tables: Dictionary = {}


## 当前语言代码（没设置过就是英文）
static func lang() -> String:
	if _lang.is_empty():
		_lang = _normalize(GameSettings.get_language())
	return _lang


## 切换语言：写盘 + 立刻生效（下次 t() 就用新语言）
static func set_lang(code: String) -> void:
	var c := _normalize(code)
	_lang = c
	GameSettings.set_language(c)


## 翻译。找不到 key 就回退英文，再找不到就返回 key 本身。
static func t(key: String) -> String:
	var tab := _table(lang())
	if tab.has(key):
		return str(tab[key])
	var fb := _table(DEFAULT_LANG)
	if fb.has(key):
		return str(fb[key])
	return key


## 某个 key 在当前语言下有没有翻译（漏翻检查用）
static func has(key: String) -> bool:
	return _table(lang()).has(key) or _table(DEFAULT_LANG).has(key)


## 取某个语言的整张表（门禁 / 调试用）
static func table(code: String) -> Dictionary:
	return _table(_normalize(code))


## 取某张表；没加载过就现场读
static func _table(code: String) -> Dictionary:
	if _tables.has(code):
		return _tables[code]
	var tab: Dictionary = {}
	var f := FileAccess.open(DIR + code + ".json", FileAccess.READ)
	if f != null:
		var parsed = JSON.parse_string(f.get_as_text())
		f.close()
		if parsed is Dictionary:
			tab = parsed
	_tables[code] = tab
	return tab


## 不支持的语言代码一律当英文
static func _normalize(code: String) -> String:
	if SUPPORTED.has(code):
		return code
	return DEFAULT_LANG
