extends SceneTree
## 多语言门禁：翻译表本身的对错 —— key 齐不齐、漏没漏翻、默认语言对不对。
##
## 为什么要单独一个门禁：漏翻的 key 在界面上就显示成 key 本身
## （"hud.flipped" 这种），玩家一眼看到的是天书；而「某个语言少翻了两个 key」
## 这种事肉眼看截图是发现不了的 —— 三份表得逐个 key 对。
##
## 检查项：
##   1. 三份语言表都能读出来
##   2. 三份表的 key 集合完全一样（谁多谁少都不行）
##   3. 代码里用到的每个 i18n key 都在英文表里（防拼错）
##   4. 默认语言是英文；切语言能改文案、也能存盘
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_i18n.gd

const TIMEOUT_FRAMES := 600   ## 60 fps 下 10 秒还没跑完就判超时

## 要扫描的源码目录（相对 res://）
const SRC_DIRS := ["res://scripts/", "res://scripts/ui/"]

var _bad := 0
var _frame := 0
var _phase := 0
## 门禁开始前的语言（跑完要还原，不能把玩家的语言改了）
var _saved_lang := ""


func _initialize() -> void:
	print("=== 多语言门禁 ===")
	_saved_lang = I18n.lang()
	_phase = 1


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > TIMEOUT_FRAMES:
		print("  ✗ 门禁超时：检查项没跑完")
		_finish()
		return true
	if _phase != 1:
		return false
	_phase = 2
	_run_checks()
	_finish()
	return true


func _fail(msg: String) -> void:
	_bad += 1
	print("  ✗ %s" % msg)


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _finish() -> void:
	# 把语言还原回去：门禁不能把玩家设的语言留在别处
	if not _saved_lang.is_empty():
		I18n.set_lang(_saved_lang)
	print("")
	if _bad == 0:
		print(">>> 翻译表 key 齐 / 无漏翻 / 默认英文 全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)


# ---------------------------------------------------------------- 检查项

func _run_checks() -> void:
	var tables: Dictionary = {}
	for code in I18n.SUPPORTED:
		var tab := I18n.table(code)
		if tab.is_empty():
			_fail("翻译表 %s.json 读不出来（或者整个是空的）" % code)
			return
		tables[code] = tab
	_ok("%d 份翻译表都能读出来：%s" % [tables.size(), str(I18n.SUPPORTED)])

	_check_same_keys(tables)
	_check_used_keys_exist(tables[I18n.DEFAULT_LANG])
	_check_default_language()


## 三份表的 key 必须完全一样：谁多一个谁少一个都不行
func _check_same_keys(tables: Dictionary) -> void:
	var base: Array = (tables[I18n.DEFAULT_LANG] as Dictionary).keys()
	base.sort()
	for code in I18n.SUPPORTED:
		if code == I18n.DEFAULT_LANG:
			continue
		var keys: Array = (tables[code] as Dictionary).keys()
		keys.sort()
		if keys == base:
			continue
		var missing: Array = []
		for k in base:
			if not keys.has(k):
				missing.append(k)
		var extra: Array = []
		for k in keys:
			if not base.has(k):
				extra.append(k)
		_fail("%s 的 key 和 %s 不一致：缺 %s，多 %s" % [
			code, I18n.DEFAULT_LANG, str(missing), str(extra)])
		return
	_ok("三份翻译表的 key 完全一致（各 %d 个）" % base.size())


## 代码里用到的每个 key 都得在英文表里（英文是兜底，缺了就显示 key 本身）
func _check_used_keys_exist(base: Dictionary) -> void:
	var used := _scan_source_keys()
	if used.is_empty():
		_fail("在源码里一个 i18n key 都没扫到 —— 扫描逻辑坏了")
		return
	var missing: Array = []
	for k in used:
		if not base.has(k):
			missing.append(k)
	if not missing.is_empty():
		_fail("代码里用到但英文表里没有的 key：%s" % str(missing))
		return
	_ok("源码里用到的 %d 个 key 全都在英文表里" % used.size())


## 默认语言是英文；切语言能改文案，也能存盘
func _check_default_language() -> void:
	# 默认语言是英文。
	#
	# 注意别去读玩家 settings.cfg 里的当前语言 —— 玩家自己选过语言的话
	# 那里当然不是英文，那不是「默认值」的事。
	if I18n.DEFAULT_LANG != "en":
		_fail("默认语言是 %s，应为英文" % I18n.DEFAULT_LANG)
		return
	# 不认识的语言代码要回退到英文，不能显示成一片空白
	if I18n.table("xx_YY") != I18n.table("en"):
		_fail("不认识的语言代码没有回退到英文")
		return

	I18n.set_lang("zh_CN")
	var zh := I18n.t("menu.start")
	I18n.set_lang("ja")
	var ja := I18n.t("menu.start")
	I18n.set_lang("en")
	var en := I18n.t("menu.start")
	if zh == en or ja == en:
		_fail("换了语言但文案没变：en=%s zh=%s ja=%s" % [en, zh, ja])
		return
	# 切换要写盘：下次启动还是这个语言
	if GameSettings.get_language() != "en":
		_fail("语言切换没有写盘（GameSettings.get_language()=%s）" % GameSettings.get_language())
		return
	_ok("默认语言是英文；切换语言会改文案并写盘")


# ---------------------------------------------------------------- 小工具

## 扫源码里所有「像 i18n key」的字符串字面量。
##
## 认的是「小写开头的点分词」这种形状：menu.start / hud.lap / action.brake。
## 这样既能找到 I18n.t("xxx")，也能找到选项表里的 "key": "xxx"。
## 动态拼出来的（"language." + code）扫不到 —— 那种只能靠人工核对。
func _scan_source_keys() -> Array:
	var re := RegEx.new()
	re.compile("\"([a-z][a-z0-9_]*(\\.[a-z0-9_]+)+)\"")
	var found: Array = []
	for dir in SRC_DIRS:
		for f in _list_gd(dir):
			var text := _read_text(f)
			if text.is_empty():
				continue
			for m in re.search_all(text):
				var k := m.get_string(1)
				# 拼前缀的动态 key（"language." 这种）跳过
				if k.ends_with("."):
					continue
				if not found.has(k):
					found.append(k)
	found.sort()
	return found


## 列目录下的 .gd 文件
func _list_gd(dir_path: String) -> Array:
	var out: Array = []
	var d := DirAccess.open(dir_path)
	if d == null:
		return out
	d.list_dir_begin()
	var name := d.get_next()
	while name != "":
		if name.ends_with(".gd"):
			out.append(dir_path + name)
		name = d.get_next()
	d.list_dir_end()
	return out


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text()
	f.close()
	return s
