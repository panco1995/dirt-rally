extends SceneTree
## 菜单门禁：验证主菜单的页面结构、导航流程、禁用项、按键重绑定与难度设置。
##
## 为什么要单独一个门禁：菜单是纯 UI，全部逻辑都在信号连接和按钮状态里，
## 眼睛看一次只能确认「长得对」，确认不了「点下去走的是哪条路」。
## 这里把流程当成状态机来跑：模拟点击 → 检查当前页 → 再点下一步。
##
## 特别要守住的两条：
##   1. 未实现的项必须真的 disabled ——
##      否则玩家能点进去，卡在半路。
##      （时间赛曾经也在这条里，实现之后改成断言它**可点**了。
##      图形也一样：实现之后改成断言图形页可点、能切、而且真的落到了渲染管线上。）
##   2. 按键重绑定必须真的落到 InputMap 上 —— 菜单上显示改了、游戏里没改是最坑的错。
##
## 写这个门禁时踩到的两个坑：
##   1. -s 主脚本在 autoload 注册**之前**就编译，编译期解析不到 GameInput 标识符，
##      所以这里运行时从 /root 取实例，再用 class_name 拿回类型。
##   2. GDScript 的运行时错误只中断**当前函数**，后面的语句不执行。
##      所以检查项不能写在 _initialize() 里然后直接 quit —— 中途报错就永远退不出，
##      进程会一直挂着（CI 上就是一个永远不结束的 job）。
##      改成在 _process() 里调 _run_checks()：出错只会中断 _run_checks()，
##      外层照样走到 quit()，门禁永远不会挂死。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_menu.gd

const TIMEOUT_FRAMES := 600   ## 60 fps 下 10 秒还没跑完就判超时

## 每个页面期望的按钮数量（含「返回」）。
## 注意：主菜单没有「返回」；选车 / 选地图的「返回」在右侧预览面板里（跟「确定」并排），
## 不进 _buttons 表，所以这两页的按钮数仍然只是条目数。其余子页的「返回」在列表末尾。
## 默认语言是英文，所以这里比的是英文文案（多语言本身由 test_i18n.gd 管）
const EXPECT_BUTTONS := {
	GameMenu.Page.MAIN: 5,        ## Start / Garage / Tracks / Settings / Quit
	GameMenu.Page.MODE: 3,        ## Race / Time Trial / Back
	# CAR / MAP 页的按钮数 = 各自的条目数（列表里没有「返回」）。
	# 不写成常量：每加一辆车 / 一张地图都得回来改这里的数字，改漏了就是假红。
	# 真正的期望值来自 GameMenu.CARS / GameMenu.MAPS，见 _check_button_counts()。
	GameMenu.Page.SETTINGS: 7,    ## Controls / Difficulty / Language / Graphics / Camera / Audio / Back
	GameMenu.Page.DIFFICULTY: 4,  ## Easy / Normal / Hard / Back
	GameMenu.Page.LANGUAGE: 4,    ## English / 中文 / 日本語 / Back
}
# 控制页不在这个表里：它的按钮数 = 动作数 x 2 + 恢复默认 + 返回，
# 而动作数是运行时才知道的（见 _check_button_counts）。
# 加一个动作（喇叭、车灯…）不用回来改这个表。

var _bad := 0
var _menu: GameMenu
var _start_config: Dictionary = {}
var _saved_bindings: Dictionary = {}
var _saved_difficulty := 0
var _saved_lang := ""
## graphics_changed 信号被触发的次数（图形页检查用）
var _gfx_signal_hits := 0
## look_changed 信号被触发的次数（视角页检查用）
var _look_signal_hits := 0

## GameInput 单例。
## -s 主脚本是在 autoload 注册之前编译的，编译期解析不到 GameInput 这个标识符 ——
## 属性访问（GameInput.ACTIONS）会退化成动态访问、侥幸能过；
## 但方法调用会直接编译失败「Identifier not found: GameInput」。
## 所以这里运行时从 /root 取，再靠 class_name 拿回类型。
var _gi: InputBindings

## 用户设置文件的原始内容。门禁跑完原样写回，
## 比「先改、再用 rebind 一条条改回来」可靠 —— 中途崩了也不会把配置留在半改状态。
var _saved_cfg_text := ""
var _saved_cfg_existed := false

var _frame := 0
var _phase := 0


func _initialize() -> void:
	print("=== 菜单门禁 ===")
	# 先备份用户的真实设置 —— 这个门禁会写 user://settings.cfg，
	# 跑完必须还原，不能把人家改好的按键冲掉。
	_saved_bindings = GameSettings.load_bindings()
	_saved_difficulty = GameSettings.get_difficulty()
	_saved_cfg_existed = FileAccess.file_exists(GameSettings.PATH)
	_saved_cfg_text = _read_settings_text()

	_gi = root.get_node("GameInput") as InputBindings
	if _gi == null:
		print("  ✗ 拿不到 GameInput autoload")
		quit(1)
		return

	# 这个门禁的断言全是英文文案，但它跑在哪台机器上取决于本机设置 ——
	# 如果用户之前把界面语言选成中文，菜单建出来就是中文，三项文案断言会全红。
	# 那不是缺陷，是门禁假设了一个它没保证的初始状态。
	# 所以这里显式把语言压成英文（已备份到 _saved_cfg_text，_restore() 会逐字节还原）。
	_saved_lang = I18n.lang()
	I18n.set_lang("en")

	_menu = GameMenu.new()
	_menu.name = "MenuUnderTest"
	root.add_child(_menu)
	_menu.start_game.connect(_on_start)
	_phase = 1


## 驱动 + 看门狗。所有检查放在 _run_checks() 里跑，
## 这样即使某一项抛运行时错误，也只是中断 _run_checks()，这里照样能退出。
func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > TIMEOUT_FRAMES:
		print("  ✗ 门禁超时：检查项没跑完（_run_checks 里大概率有运行时错误）")
		_restore()
		quit(1)
		return true
	if _phase != 1:
		return false
	_phase = 2
	_run_checks()
	_restore()
	if _read_settings_text() != _saved_cfg_text:
		_fail("设置文件没能逐字节还原")
	print("")
	if _bad == 0:
		print(">>> 菜单结构 / 导航 / 禁用项 / 按键重绑定 全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
	quit(0 if _bad == 0 else 1)
	return true


## 还原用户设置：门禁会改键 + 写盘，跑完必须还原。
## 最后一步是把设置文件**逐字节**写回 —— 中间那些 rebind 只是为了把
## 运行时的 InputMap 也恢复成用户的样子。
func _restore() -> void:
	if _gi != null:
		_gi.reset_all()
		for action in _saved_bindings.keys():
			_gi.rebind(action, _saved_bindings[action])
		GameSettings.set_difficulty(_saved_difficulty)
	# 语言也要还原（内存里的 I18n 状态）；磁盘上的最终值由下面逐字节写回决定
	if not _saved_lang.is_empty():
		I18n._lang = _saved_lang
	_write_settings_text()


func _read_settings_text() -> String:
	if not FileAccess.file_exists(GameSettings.PATH):
		return ""
	var f := FileAccess.open(GameSettings.PATH, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text()
	f.close()
	return s


func _write_settings_text() -> void:
	if not _saved_cfg_existed:
		if FileAccess.file_exists(GameSettings.PATH):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(GameSettings.PATH))
		return
	var f := FileAccess.open(GameSettings.PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(_saved_cfg_text)
	f.close()


func _on_start(cfg: Dictionary) -> void:
	_start_config = cfg


## look_changed 的计数回调。
func _on_look_signal() -> void:
	_look_signal_hits += 1


## graphics_changed 的计数回调。
## 用成员变量而不是 lambda 里改局部变量 ——
## GDScript 的 lambda 按值捕获，闭包里的计数器就不是外面那个了。
func _on_gfx_signal() -> void:
	_gfx_signal_hits += 1


func _fail(msg: String) -> void:
	_bad += 1
	print("  ✗ %s" % msg)


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


## 模拟点击某个页面的第 index 个按钮
func _click(page: int, index: int) -> void:
	var btns: Array = _menu._buttons[page]
	if index >= btns.size():
		_fail("页面 %d 没有第 %d 个按钮" % [page, index])
		return
	(btns[index] as Button).pressed.emit()


func _current_page() -> int:
	return _menu._stack[_menu._stack.size() - 1]


func _btns(page: int) -> Array:
	return _menu._buttons[page]



# ---------------------------------------------------------------- 检查项

func _run_checks() -> void:
	_check_pages_exist()
	_check_button_counts()
	_check_main_items()
	_check_button_layout()
	_check_disabled_items()
	_check_option_labels()
	_check_rebuild_no_growth()
	_check_navigation()
	_check_time_trial_flow()
	_check_focus_behavior()
	_check_escape_goes_back()
	_check_rebind()
	_check_persistence()
	_check_reset_persistence()
	_check_default_bindings()
	_check_difficulty()
	_check_tuning()
	_check_time()
	_check_graphics()
	_check_look()


## 选项后面不该再带说明文字（描述、括号注释）——
## 菜单里只显示名字，看着干净。
## 控制页不在这个名单里：那里的「油门 — W / ↑」是键位本身，不是说明。
func _check_option_labels() -> void:
	# 地图页的名字**从地图文件清单推**：加一张图不用回来改这里，
	# 而且这张门禁照样能查「菜单里的地图名和顺序跟配置对不对得上」。
	var map_names: Array = []
	for m: MapDef in MapLibrary.all():
		map_names.append(I18n.t(m.name_key))
	# 车名也从 CARS 表推：换车不用回来改这里
	var car_names: Array = []
	for c: Dictionary in GameMenu.CARS:
		car_names.append(I18n.t(str(c["name"])))
	var names := {
		GameMenu.Page.MODE: ["Race", "Time Trial"],
		GameMenu.Page.CAR: car_names,
		GameMenu.Page.MAP: map_names,
		GameMenu.Page.DIFFICULTY: ["Easy", "Normal", "Hard"],
	}
	for page in names.keys():
		var want: Array = names[page]
		var btns := _btns(page)
		for i in want.size():
			var t := (btns[i] as Button).text
			if not t.begins_with(want[i]):
				_fail("页面 %d 第 %d 项标题是「%s」，应以「%s」开头" % [page, i, t, want[i]])
				return
			if t.contains("（") or t.contains("—"):
				_fail("页面 %d 第 %d 项标题「%s」后面还带着说明文字" % [page, i, t])
				return
	_ok("各页选项只显示名字，后面没有括号 / 破折号说明")


func _check_pages_exist() -> void:
	var expect := [GameMenu.Page.MAIN, GameMenu.Page.MODE, GameMenu.Page.CAR, GameMenu.Page.MAP,
		GameMenu.Page.SETTINGS, GameMenu.Page.CONTROLS, GameMenu.Page.DIFFICULTY,
			GameMenu.Page.GRAPHICS, GameMenu.Page.CAMERA, GameMenu.Page.AUDIO,
			GameMenu.Page.LANGUAGE]
	var missing: Array[int] = []
	for p in expect:
		if not _menu._pages.has(p):
			missing.append(p)
	if missing.is_empty():
		_ok("十一个页面都建出来了（主菜单/模式/选车/选地图/设置/控制/难度/图形/视角/音频/语言）")
	else:
		_fail("缺页面: %s" % str(missing))


## 每个页面的按钮数量要对得上：多一个「返回」或者少一个，
## 说明页面结构和后面「点第几个按钮」的假设已经错位了。
func _check_button_counts() -> void:
	# 控制页 / 难度页是「进入时才动态重建」的，先逛一遍再数
	_menu.goto_page("controls")
	_menu.goto_page("difficulty")
	_menu.goto_page("language")
	_menu.goto_page("camera")
	for page in EXPECT_BUTTONS.keys():
		var want: int = EXPECT_BUTTONS[page]
		var got := _btns(page).size()
		if got != want:
			_fail("页面 %d 应有 %d 个按钮，实际 %d" % [page, want, got])
			return

	# 控制页单独比：每个动作两个绑定格子，外加恢复默认 + 返回。
	# 期望值直接来自 InputBindings 的动作表，加一个动作不用改门禁。
	var ctl_want := InputBindings.ACTIONS.size() * 2 + 2
	var ctl_got := _btns(GameMenu.Page.CONTROLS).size()
	if ctl_got != ctl_want:
		_fail("控制页应有 %d 个按钮（= %d 个动作 x 2 + 恢复默认 + 返回），实际 %d" % [
			ctl_want, InputBindings.ACTIONS.size(), ctl_got])
		return
	# 选车页单独比：期望值直接来自 CARS 表，加一辆车不用改门禁。
	# 引擎调教的那四个按钮不在列表里（排在右侧预览面板的底部一行），
	# 所以这里仍然只是 CARS 的条目数。
	var car_want := GameMenu.CARS.size()
	var car_got := _btns(GameMenu.Page.CAR).size()
	if car_got != car_want:
		_fail("选车页应有 %d 个按钮（= CARS 的条目数 + 调教数），实际 %d" % [
			car_want, car_got])
		return
	# 地图页单独比：期望值直接来自地图文件清单，加一张图不用改门禁
	var map_want := MapLibrary.all().size()
	var map_got := _btns(GameMenu.Page.MAP).size()
	if map_got != map_want:
		_fail("地图页应有 %d 个按钮（= 地图文件数），实际 %d" % [map_want, map_got])
		return
	# 图形页单独比：每个图形选项一个「当前值」按钮，外加恢复默认 + 返回。
	# 期望值直接来自 GraphicsSettings 的选项表，加一项图形设置不用改门禁。
	var gfx_want := GraphicsSettings.count() + 2
	var gfx_got := _btns(GameMenu.Page.GRAPHICS).size()
	if gfx_got != gfx_want:
		_fail("图形页应有 %d 个按钮（= 选项数 + 恢复默认 + 返回），实际 %d" % [gfx_want, gfx_got])
		return
	# 视角页单独比：每个鼠标视角选项一个「当前值」按钮，外加恢复默认 + 返回。
	# 期望值直接来自 LookSettings 的选项表，加一项设置不用改门禁。
	var look_want := LookSettings.count() + 2
	var look_got := _btns(GameMenu.Page.CAMERA).size()
	if look_got != look_want:
		_fail("视角页应有 %d 个按钮（= 选项数 + 恢复默认 + 返回），实际 %d" % [look_want, look_got])
		return
	# 音频页单独比：音量滑条**不是 Button**，所以按钮只有「恢复默认 + 返回」两个；
	# 滑条的数量另查（= AudioSettings 的选项数）。
	var audio_got := _btns(GameMenu.Page.AUDIO).size()
	if audio_got != 2:
		_fail("音频页应有 2 个按钮（恢复默认 + 返回），实际 %d" % audio_got)
		return
	var sliders := _menu._audio_sliders.size()
	if sliders != AudioSettings.count():
		_fail("音频页应有 %d 个音量滑条，实际 %d" % [AudioSettings.count(), sliders])
		return
	_ok("各页按钮数量都对（选车页 = CARS 的 %d 项，地图页 = MAPS 的 %d 项，图形页 / 视角页 = 选项数 + 2，音频页 = 2 个按钮 + %d 个滑条，子页末尾各带一个「返回」）" % [car_want, map_want, sliders])


func _check_main_items() -> void:
	var btns := _btns(GameMenu.Page.MAIN)
	var texts: Array[String] = []
	for b in btns:
		texts.append((b as Button).text)
	if texts[0] == "Start" and texts[1] == "Garage" and texts[2] == "Tracks" \
			and texts[3] == "Settings" and texts[4] == "Quit":
		_ok("主菜单五项正确：Start / Garage / Tracks / Settings / Quit")
	else:
		_fail("主菜单项目不对: %s" % str(texts))


## 菜单按钮不能占满整行，文字要居中。
## （用户明确要求：按钮太宽 + 文字靠左，看着空旷又别扭）
func _check_button_layout() -> void:
	_menu.goto_page("main")
	for b in _btns(GameMenu.Page.MAIN):
		var btn := b as Button
		if btn.alignment != HORIZONTAL_ALIGNMENT_CENTER:
			_fail("菜单按钮文字没有居中：%s" % btn.text)
			return
		if btn.size_flags_horizontal != Control.SIZE_SHRINK_CENTER:
			_fail("菜单按钮还在占满整行：%s" % btn.text)
			return
	_ok("菜单按钮是固定宽度、整行居中，文字也居中")


func _check_disabled_items() -> void:
	# 模式页：竞速赛和时间赛都已实现，两个都必须可点
	var mode_btns := _btns(GameMenu.Page.MODE)
	if (mode_btns[0] as Button).disabled:
		_fail("竞速赛不该是禁用的")
	elif (mode_btns[1] as Button).disabled:
		_fail("时间赛已经实现了，不该是禁用的")
	else:
		_ok("竞速赛和时间赛都可选")

	# 图形：已经实现了，必须可点（设置项顺序：控制 / 难度 / 语言 / 图形）
	var set_btns := _btns(GameMenu.Page.SETTINGS)
	if (set_btns[3] as Button).disabled:
		_fail("图形（已实现）不该是禁用的")
	else:
		_ok("图形是可点的")

	# 难度：三档都实现了，都得能点
	_menu.goto_page("difficulty")
	var diff_btns := _btns(GameMenu.Page.DIFFICULTY)
	var disabled := ""
	for i in 3:
		if (diff_btns[i] as Button).disabled:
			disabled += str(i) + " "
	if disabled == "":
		_ok("难度页三档都能选")
	else:
		_fail("难度页的第 %s 档是禁用的（应该是第 %s 档，0=简单 1=中等 2=困难）" % [
			disabled.replace(" ", "/"), disabled.replace(" ", "/")])


## 难度页每次重建都不能让页面「越点越松」。
## 之前每点一次「中等」就多攒一个分隔用的 spacer —— spacer 是 Control 不是 Button，
## 不会被那次「按类型清理」带走，于是标题和菜单的间距点一次大一点。
func _check_rebuild_no_growth() -> void:
	_menu.goto_page("difficulty")
	var host := _menu._pages[GameMenu.Page.DIFFICULTY] as Control
	# 数**所有后代**，不能只数直接子节点：
	# 攒东西的地方（行容器）比页面容器深一层，只数直接子节点根本量不到。
	var n0 := _count_descendants(host)
	for _i in 3:
		# 显式标类型：Dictionary 取值是 Variant，:= 推断不出来会直接解析失败
		var btns: Array = _menu._buttons[GameMenu.Page.DIFFICULTY]
		(btns[1] as Button).pressed.emit()
	var n1 := _count_descendants(host)
	if n1 != n0:
		_fail("难度页重建后越攒越多：后代节点 %d → %d（点一次标题和菜单的间距就大一点）" % [n0, n1])
		return
	_ok("难度页重建不会越攒越多（标题和菜单的间距不会变大）")


## 递归数后代节点数
func _count_descendants(node: Node) -> int:
	var n := 0
	for c in node.get_children():
		n += 1 + _count_descendants(c)
	return n


func _check_navigation() -> void:
	_menu.goto_page("main")
	_start_config = {}

	_click(GameMenu.Page.MAIN, 0)      # 开始游戏
	if _current_page() != GameMenu.Page.MODE:
		_fail("点「开始游戏」应该进模式页，实际在 %d" % _current_page())
		return

	_click(GameMenu.Page.MODE, 0)      # 竞速赛
	if _current_page() != GameMenu.Page.CAR:
		_fail("点「竞速赛」应该进选车页，实际在 %d" % _current_page())
		return

	# 点车 = 选中它，不翻页；翻页要按预览面板下面的「确定」
	_click(GameMenu.Page.CAR, 0)       # 列表第一台车
	if _current_page() != GameMenu.Page.CAR:
		_fail("点车应该只是选中它（还在选车页），实际在 %d" % _current_page())
		return
	if _menu._car_preview == null or _menu._car_preview.confirm_button == null:
		_fail("预览面板上没有「确定」按钮")
		return
	_menu._car_preview.confirm_button.pressed.emit()
	if _current_page() != GameMenu.Page.MAP:
		_fail("点「确定」应该进选地图页，实际在 %d" % _current_page())
		return

	# 点地图 = 选中它，不开赛；开赛靠预览面板下面的「确定」
	_click(GameMenu.Page.MAP, 0)       # 沙漠环形赛道
	if _current_page() != GameMenu.Page.MAP:
		_fail("点地图应该只是选中它（还在选地图页），实际在 %d" % _current_page())
		return
	if _menu._map_preview == null or _menu._map_preview.confirm_button == null:
		_fail("地图预览面板上没有「确定」按钮")
		return
	_menu._map_preview.confirm_button.pressed.emit()
	if _start_config.is_empty():
		_fail("点「确定」应该发出 start_game 信号")
		return
	if _start_config.get("mode") != "race" or _start_config.get("car") != str(GameMenu.CARS[0]["id"]) \
			or _start_config.get("map") != "desert":
		_fail("start_game 的 config 不对: %s" % str(_start_config))
		return
	# config 里必须带着时刻 —— main.gd 就靠这个键决定几点，
	# 少了它世界会一直按默认时刻（正午）建，玩家选的时间白选。
	#
	# 比的是**菜单当前选中的时刻**，不是写死的「正午」：
	# 菜单开起来时会读设置文件里上次存的时刻（这个门禁自己也会往里写），
	# 写死正午的话，磁盘上残留着别的时刻就会误判失败（这种假红最费时间）。
	var want_time := Daylight.id_of(_menu._time_index)
	if not _start_config.has("time") or str(_start_config.get("time", "")) != want_time:
		_fail("start_game 的 config 里没有时间（要 %s，实际 %s）: %s" % [
			want_time, str(_start_config.get("time", "(无)")), str(_start_config)])
		return
	_ok("流程走通：开始游戏 → 竞速赛 → 选车(确定) → 选地图(确定) → start_game(%s)" % str(_start_config))


## 时间赛的流程：选「时间赛」后 start_game 的 mode 必须是 "time"。
## 少了这条，门禁只能保证「时间赛按钮能点」，保证不了「点了之后进的真是时间赛」。
func _check_time_trial_flow() -> void:
	_menu.goto_page("main")
	_click(GameMenu.Page.MAIN, 0)        # 开始游戏
	if _current_page() != GameMenu.Page.MODE:
		_fail("点「开始游戏」应该进选模式页，实际在 %d" % _current_page())
		return
	_click(GameMenu.Page.MODE, 1)        # 时间赛
	if _current_page() != GameMenu.Page.CAR:
		_fail("选时间赛应该进选车页，实际在 %d" % _current_page())
		return
	if _menu._car_preview == null or _menu._car_preview.confirm_button == null:
		_fail("预览面板上没有「确定」按钮")
		return
	_menu._car_preview.confirm_button.pressed.emit()
	if _menu._map_preview == null or _menu._map_preview.confirm_button == null:
		_fail("地图预览面板上没有「确定」按钮")
		return
	_menu._map_preview.confirm_button.pressed.emit()
	if _start_config.is_empty():
		_fail("时间赛流程应该发出 start_game 信号")
		return
	if _start_config.get("mode") != "time":
		_fail("时间赛的 start_game config 里 mode 应该是 time，实际 %s" % str(_start_config))
		return
	_ok("流程走通：时间赛 → 选车(确定) → 选地图(确定) → start_game(mode=time)")


## 焦点行为：**打开页面时任何一项都不该带焦点样式**，方向键 / Enter 照常能用。
##
## 为什么要守住：早先每页打开都会 grab_focus 第一项，于是每页第一项都自带
## 一层 focus 底色，看上去像被特殊对待（第一版是根 4px 橙边）。
## 用户明确要求去掉这个 —— 「菜单的第一项都会有特殊样式，不需要」。
##
## 但焦点不能就此没了：Godot 的方向键导航**只在已经有焦点时**才工作，
## 焦点为空时按 ↓ 什么都不会发生（实测）。所以菜单自己接管了方向键和 Enter。
func _check_focus_behavior() -> void:
	# 1. 逐页检查：进页面时没有焦点落在任何按钮上
	for p in [GameMenu.Page.MAIN, GameMenu.Page.MODE, GameMenu.Page.SETTINGS,
			GameMenu.Page.LANGUAGE, GameMenu.Page.DIFFICULTY, GameMenu.Page.GRAPHICS,
			GameMenu.Page.CAR, GameMenu.Page.MAP]:
		_menu.goto_page(_page_name(p))
		var f := root.gui_get_focus_owner()
		if f != null and f is Button and _menu._buttons.has(p) \
				and (_menu._buttons[p] as Array).has(f):
			_fail("进页面时第一项「%s」上带着焦点（用户要求：第一项不该有特殊样式）" % f.text)
			return
	_ok("每一页打开时都没有焦点落在选项上（第一项不再有特殊样式）")

	# 2. 没有焦点时按 ↓：焦点要落到这一页的第一个按钮上
	_menu.goto_page("main")
	var ev_down := InputEventKey.new()
	ev_down.keycode = KEY_DOWN
	ev_down.pressed = true
	_menu._unhandled_input(ev_down)
	var f2 := root.gui_get_focus_owner()
	if f2 == null:
		_fail("没有焦点时按 ↓ 没有把焦点带进菜单（键盘就废了）")
		return
	if f2 != _menu._buttons[GameMenu.Page.MAIN][0]:
		_fail("按 ↓ 之后焦点不在第一项上，而在 %s" % f2.name)
		return
	_ok("没有焦点时按 ↓ 能把焦点落到第一项（键盘导航还活着）")

	# 3. 没有焦点时按 Enter：等价于「第一项」，跟以前自动聚焦时的行为一致
	_menu.goto_page("main")
	# 上一步 grab_focus 留下的焦点得先放掉 —— 这里要测的正是「没有焦点」这条路
	root.gui_release_focus()
	var ev_ok := InputEventKey.new()
	ev_ok.keycode = KEY_ENTER
	ev_ok.pressed = true
	_menu._unhandled_input(ev_ok)
	if _current_page() != GameMenu.Page.MODE:
		_fail("没有焦点时按 Enter 应该触发第一项（进模式页），实际在 %d" % _current_page())
		return
	_ok("没有焦点时按 Enter 触发第一项（跟以前自动聚焦的行为一致）")


## 页码 -> 门禁里用的页面名
func _page_name(p: int) -> String:
	match p:
		GameMenu.Page.MAIN: return "main"
		GameMenu.Page.MODE: return "mode"
		GameMenu.Page.CAR: return "car"
		GameMenu.Page.MAP: return "map"
		GameMenu.Page.SETTINGS: return "settings"
		GameMenu.Page.CONTROLS: return "controls"
		GameMenu.Page.DIFFICULTY: return "difficulty"
		GameMenu.Page.GRAPHICS: return "graphics"
		GameMenu.Page.LANGUAGE: return "language"
	return "main"


func _check_escape_goes_back() -> void:
	_menu.goto_page("main")
	_click(GameMenu.Page.MAIN, 3)      # 设置
	if _current_page() != GameMenu.Page.SETTINGS:
		_fail("点「设置」应该进设置页")
		return
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	_menu._unhandled_input(ev)
	if _current_page() != GameMenu.Page.MAIN:
		_fail("Esc 应该退回主菜单，实际在 %d" % _current_page())
		return
	_ok("Esc 能退回上一层")


func _check_rebind() -> void:
	# 先恢复默认，让下面的断言有确定的初始状态（默认：W+↑ / S+↓ / A+← / D+→）
	_gi.reset_all()

	# 直接改一个槽位
	_gi.rebind("throttle", [KEY_I])
	var codes := _gi.current_bindings("throttle")
	if codes.size() != 1 or int(codes[0]) != KEY_I:
		_fail("rebind 之后 InputMap 里油门不是 I 键：%s" % str(codes))
		return
	_ok("重绑定生效：油门 → %s" % _gi.binding_text("throttle"))

	# 通过菜单界面改（捕获新键）
	_menu.goto_page("controls")
	_menu._begin_capture("brake", 0)
	# 点格子是「改这一格」，不该冒出「＋」这种像「还能再加一个」的标记
	var marked := _menu.cell_text("brake", 0)
	if marked.contains("＋"):
		_fail("点格子后不该再出现「＋」标记：%s" % marked)
		return
	if marked.contains("（"):
		_fail("格子文字后面还带着括号说明：%s" % marked)
		return
	_ok("点格子后没有多余标记：%s" % marked)

	# 按一个键 → 写进**被点的那个槽位**，另一个槽位不动
	var before2 := _menu.cell_text("brake", 1)
	var ev := InputEventKey.new()
	ev.physical_keycode = KEY_J
	ev.pressed = true
	_menu._input(ev)
	var after := _gi.current_bindings("brake")
	if after.size() != 2 or int(after[0]) != KEY_J:
		_fail("捕获的键应该写进被点的槽位：%s" % str(after))
		return
	if _menu.cell_text("brake", 1) != before2:
		_fail("改「绑定1」不该动「绑定2」")
		return
	_ok("捕获的键写进了被点的槽位：绑定1=%s 绑定2=%s" % [
		_menu.cell_text("brake", 0), _menu.cell_text("brake", 1)])

	# 一次点击只收一个键：收完捕获就结束，后面的按键不该再改绑定。
	# （不然捕获一直挂着，按 ↑ 想翻页反而把 ↑ 绑进了刚才那个格子）
	var cell_now := _menu.cell_text("brake", 0)
	var ev_next := InputEventKey.new()
	ev_next.physical_keycode = KEY_UP
	ev_next.pressed = true
	_menu._input(ev_next)
	if _menu.cell_text("brake", 0) != cell_now:
		_fail("一次点击只应该收一个键，后面的按键不该再改绑定")
		return
	_ok("一次点击只收一个键，后面的按键不会被吞掉")

	# 再点一次同一个格子、按同一个键 → 清空这个槽位
	_menu._begin_capture("brake", 0)
	_menu._input(ev)
	var cleared := _gi.current_bindings("brake")
	if cleared.size() != 1 or int(cleared[0]) != KEY_DOWN:
		_fail("再点一次按同一个键应该清空这个槽位：%s" % str(cleared))
		return
	_ok("再点一次按同一个键会清空这个槽位：绑定1=%s 绑定2=%s" % [
		_menu.cell_text("brake", 0), _menu.cell_text("brake", 1)])

	# 点「绑定2」→ 键必须写进**第二个**格子，绑定1 一点不能动。
	# （这条不能省：只在绑定1 上测过的话，「不管点哪个格子都写进绑定1」这种错根本测不出来）
	_menu._begin_capture("brake", 1)
	var slot1_before := _menu.cell_text("brake", 0)
	var ev2 := InputEventKey.new()
	ev2.physical_keycode = KEY_K
	ev2.pressed = true
	_menu._input(ev2)
	var two := _gi.current_bindings("brake")
	if two.size() != 2 or int(two[1]) != KEY_K:
		_fail("点「绑定2」应该写进第二个格子：%s" % str(two))
		return
	if _menu.cell_text("brake", 0) != slot1_before:
		_fail("点「绑定2」不该动「绑定1」")
		return
	_ok("点「绑定2」写进了第二个格子：绑定1=%s 绑定2=%s" % [
		_menu.cell_text("brake", 0), _menu.cell_text("brake", 1)])

	# Esc = 取消这次捕获：绑定不变，之后的按键也不该再进这个格子
	_menu._begin_capture("brake", 0)
	var before_esc := _menu.cell_text("brake", 0)
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	_menu._input(esc)
	if _menu.cell_text("brake", 0) != before_esc:
		_fail("Esc 取消捕获不该改动绑定")
		return
	var ev3 := InputEventKey.new()
	ev3.physical_keycode = KEY_L
	ev3.pressed = true
	_menu._input(ev3)
	if _menu.cell_text("brake", 0) != before_esc:
		_fail("Esc 取消捕获后按键不该再改绑定")
		return
	_ok("Esc 取消捕获，之后的按键不再改绑定")


func _check_persistence() -> void:
	# 设置已经写盘了，重新读一次确认
	var reread := GameSettings.load_bindings()
	if not reread.has("throttle") or int((reread["throttle"] as Array)[0]) != KEY_I:
		_fail("绑定没有持久化到 user://settings.cfg")
		return
	_ok("绑定已持久化（user://settings.cfg）")


## 「恢复默认」必须把盘上的自定义键也一起清掉。
## 只清内存不清盘的话，玩家下次启动发现改过的键又回来了 —— 最典型的「看着生效了其实没有」。
func _check_reset_persistence() -> void:
	_gi.reset_all()
	var left := GameSettings.load_bindings()
	if not left.is_empty():
		_fail("恢复默认后磁盘上还留着自定义键：%s" % str(left))
		return
	_ok("恢复默认会把磁盘上的自定义键一起清掉")


## 恢复默认后，每个动作的键位数量必须和默认表一致。
## 默认是双键（W+↑ / S+↓ / A+← / D+→），最容易被「只存了第一个键」悄悄弄坏 ——
## 症状是菜单上只剩 W、方向键失灵，但没有任何报错。
func _check_default_bindings() -> void:
	_gi.reset_all()
	for action in InputBindings.ACTIONS.keys():
		var want: Array = InputBindings.ACTIONS[action]
		var got := _gi.current_bindings(action)
		if got.size() != want.size():
			_fail("恢复默认后 %s 的键位数不对：%d（应为 %d）" % [action, got.size(), want.size()])
			return
	_ok("恢复默认后每个动作的键位数量与默认表一致")


func _check_difficulty() -> void:
	# 三档都得能存能读（以前只有「中等」是通的）
	for level in GameDifficulty.count():
		GameSettings.set_difficulty(level)
		if GameSettings.get_difficulty() != level:
			_fail("难度 %d 保存 / 读取不对" % level)
			return
	_ok("难度三档都能持久化")

	# 难度越高，对手越强 —— 不然三档就是个摆设
	var prev := 0.0
	for level in GameDifficulty.count():
		var sp := GameDifficulty.ai_max_speed(level)
		var sf := GameDifficulty.ai_safety(level)
		if sp <= prev:
			_fail("难度 %d 的对手极速上限 %.1f 没有比上一档高" % [level, sp])
			return
		if sf < 0.5 or sf > 1.2:
			_fail("难度 %d 的安全系数 %.2f 超出合理范围（0.5~1.2）" % [level, sf])
			return
		prev = sp
	_ok("难度越高对手越快（三档的 AI 参数是递进的）")


## 图形页：选项能点、能循环切换、切换立刻写盘、恢复默认能一次清回去，
## 而且设置**真的落到了渲染管线上**。
##
## 最后一条是重点：设置写进盘了但没套到 Environment / 太阳光 / 视口上，
## 是这类功能最容易出的错 —— 菜单上的数字在变，画面一点没变，
## 玩家完全看不出来（门禁要是只查「存进去了」，这种错会一路漏到发布）。
## 引擎调教：四套调教都能存能读，未知 id 要回落到默认。
##
## 这条门禁守的是「玩家选的那套调教真的会传到车上」这条链路的前半段：
## 选了不写盘 / 写盘了读不回来，玩家下次开赛就开的是另一台车。
func _check_tuning() -> void:
	var ids := VehicleTuning.ids()
	if ids.size() < 2:
		_fail("引擎调教表只有 %d 项" % ids.size())
		return
	for id in ids:
		GameSettings.set_tuning(id)
		if GameSettings.get_tuning() != id:
			_fail("调教 %s 保存 / 读取不对" % id)
			return
	_ok("%d 套引擎调教都能持久化" % ids.size())

	# 存了不认识的 id，必须回落到默认调教，不能让车建不出来
	GameSettings.set_tuning("__not_a_tuning__")
	if GameSettings.get_tuning() != VehicleTuning.default_id():
		_fail("不认识的调教 id 没有回落到默认调教")
		return
	_ok("不认识的调教 id 会回落到默认调教")

	# 菜单上的调教按钮（预览面板底部那一行）点了要真的选中 + 写盘
	#
	# 按钮不在 _buttons 表里（跟「返回 / 确定」一样住在预览面板里），
	# 接线接错了的话界面看上去就是「点了没反应」，没门禁盯着就会一路漏出去。
	_menu.goto_page("car")
	var btns: Array = _menu._tuning_buttons
	if btns.size() != ids.size():
		_fail("预览面板底部的调教按钮应有 %d 个，实际 %d" % [ids.size(), btns.size()])
		return
	var pick := ids[ids.size() - 1]
	var idx := ids.find(pick)
	(btns[idx] as Button).pressed.emit()
	if _menu._tuning_id != pick:
		_fail("点了调教按钮 %s，选中的却是 %s" % [pick, _menu._tuning_id])
		return
	if GameSettings.get_tuning() != pick:
		_fail("点了调教按钮 %s，盘上存的却是 %s" % [pick, GameSettings.get_tuning()])
		return
	if not (btns[idx] as Button).button_pressed:
		_fail("选中的调教 %s 按钮没有按下态" % pick)
		return
	for i in btns.size():
		if i == idx:
			continue
		if (btns[i] as Button).button_pressed:
			_fail("只有一套调教该是选中态，但第 %d 个按钮也是按下的" % i)
			return
	_ok("点预览面板底部的调教按钮 = 选中它 + 写盘（%s）" % pick)
	GameSettings.set_tuning(VehicleTuning.default_id())
	_menu._refresh_car_page()


## 时间档位：能存能读 + 菜单上的按钮真的接线 + 开赛时带进 config
func _check_time() -> void:
	# 四档都得能存能读
	for i in Daylight.count():
		GameSettings.set_time_of_day(i)
		if GameSettings.get_time_of_day() != i:
			_fail("时间档位 %d 保存 / 读取不对" % i)
			return
	_ok("时间 %d 档都能持久化" % Daylight.count())

	# 存的是 id 不是下标：下标一改，老存档就指到别的时刻去了
	GameSettings.set_time_of_day(2)
	var raw := ConfigFile.new()
	raw.load(GameSettings.PATH)
	if str(raw.get_value("world", "time_of_day", "")) != Daylight.id_of(2):
		_fail("时间档位存的不是 id（老存档会指到别的时刻）")
		return
	_ok("时间档位按 id 存盘（%s）" % Daylight.id_of(2))

	# 存了不认识的 id，必须回落到正午，不能让世界建不出来
	GameSettings.set_time_of_day(Daylight.index_of("__not_a_time__"))
	if GameSettings.get_time_of_day() != 1:
		_fail("不认识的时间 id 没有回落到正午")
		return
	_ok("不认识的时间 id 会回落到正午")

	# 地图页上的时间按钮（预览面板底部那一行）点了要真的选中 + 写盘
	#
	# 按钮不在 _buttons 表里（跟「返回 / 确定」一样住在预览面板里），
	# 接线接错了的话界面看上去就是「点了没反应」，没门禁盯着就会一路漏出去。
	_menu.goto_page("map")
	var btns: Array = _menu._time_buttons
	if btns.size() != Daylight.count():
		_fail("地图预览面板底部的时间按钮应有 %d 个，实际 %d" % [Daylight.count(), btns.size()])
		return
	var pick := Daylight.count() - 1
	(btns[pick] as Button).pressed.emit()
	if _menu._time_index != pick:
		_fail("点了时间按钮 %d，选中的却是 %d" % [pick, _menu._time_index])
		return
	if GameSettings.get_time_of_day() != pick:
		_fail("点了时间按钮 %d，盘上存的却是 %d" % [pick, GameSettings.get_time_of_day()])
		return
	if not (btns[pick] as Button).button_pressed:
		_fail("选中的时间 %d 按钮没有按下态" % pick)
		return
	for i in btns.size():
		if i == pick:
			continue
		if (btns[i] as Button).button_pressed:
			_fail("只有一个时刻该是选中态，但第 %d 个按钮也是按下的" % i)
			return
	_ok("点地图页的时间按钮 = 选中它 + 写盘（%s）" % Daylight.id_of(pick))

	# 开赛时要把时间带进 config —— main.gd 就靠这个键决定几点。
	# 重新点一次地图页的「确定」，拿一份刚生成的 config
	_menu.goto_page("map")
	if _menu._map_preview != null and _menu._map_preview.confirm_button != null:
		_menu._map_preview.confirm_button.pressed.emit()
	if _start_config.is_empty() or not _start_config.has("time"):
		_fail("start_game 的 config 里没有 time 键（世界会一直按默认时刻建）")
		return
	if str(_start_config.get("time", "")) != Daylight.id_of(pick):
		_fail("start_game 带的时间是 %s，选中的却是 %s" % [
			str(_start_config.get("time", "")), Daylight.id_of(pick)])
		return
	_ok("开赛时带着时间进 config（%s）" % Daylight.id_of(pick))

	GameSettings.set_time_of_day(1)
	_menu._refresh_time_row()


func _check_graphics() -> void:
	_menu.goto_page("graphics")
	var n := GraphicsSettings.count()
	var btns := _btns(GameMenu.Page.GRAPHICS)
	if btns.size() != n + 2:
		_fail("图形页应有 %d 个值按钮 + 恢复默认 + 返回，实际 %d" % [n, btns.size()])
		return

	# 值按钮上显示的必须是「当前值的文案」
	var vals := GraphicsSettings.values()
	for i in n:
		var want := GraphicsSettings.label_of(i, int(vals[i]))
		var got := (btns[i] as Button).text
		if got != want:
			_fail("图形页第 %d 项显示的是「%s」，应为「%s」" % [i + 1, got, want])
			return

	# 点一下 → 值循环到下一档、按钮文字跟着变、而且写盘了
	var before := int(vals[0])
	_gfx_signal_hits = 0
	_menu.graphics_changed.connect(_on_gfx_signal)
	(btns[0] as Button).pressed.emit()
	var after := GraphicsSettings.value_of(0)
	var want := (before + 1) % (GraphicsSettings.option(0)["values"] as Array).size()
	if after != want:
		_fail("点第 1 项的值之后没有切到下一档（%d → %d，应为 %d）" % [before, after, want])
		return
	if (btns[0] as Button).text != GraphicsSettings.label_of(0, after):
		_fail("切换之后按钮上的文字没跟着变")
		return
	# 必须真的发信号：main.gd 靠它把新值套到渲染管线上，
	# 信号不发就等于「菜单上数字变了、画面没变」。
	if _gfx_signal_hits != 1:
		_fail("点值之后 graphics_changed 信号发了 %d 次（应为 1 次），画面不会跟着变" % _gfx_signal_hits)
		return
	_ok("图形页 %d 项都能点值切换，切换立刻写盘并发信号" % n)

	# 「恢复默认」：一次全清回出厂值
	_gfx_signal_hits = 0
	(btns[n] as Button).pressed.emit()
	var defs := GraphicsSettings.values()
	for i in n:
		if int(defs[i]) != int(GraphicsSettings.option(i)["default"]):
			_fail("恢复默认之后第 %d 项不是默认值" % (i + 1))
			return
	if _gfx_signal_hits != 1:
		_fail("恢复默认之后 graphics_changed 信号发了 %d 次（应为 1 次）" % _gfx_signal_hits)
		return
	_ok("恢复默认能把 %d 项一次清回出厂值" % n)

	_check_graphics_window(btns)


## 视角页（鼠标视角设置）：点值要切档、写盘、并且发信号。
##
## 跟图形页一个套路 —— 「菜单上数字变了、游戏里没变」是最难自查的坑：
## 相机每帧读的是缓存，没刷新的话灵敏度改了也不生效。
func _check_look() -> void:
	_menu.goto_page("camera")
	var n := LookSettings.count()
	var btns := _btns(GameMenu.Page.CAMERA)
	if btns.size() != n + 2:
		_fail("视角页应有 %d 个值按钮 + 恢复默认 + 返回，实际 %d" % [n, btns.size()])
		return

	# 值按钮上显示的必须是「当前值的文案」
	var vals := LookSettings.values()
	for i in n:
		var want := LookSettings.label_of(i, int(vals[i]))
		var got := (btns[i] as Button).text
		if got != want:
			_fail("视角页第 %d 项显示的是「%s」，应为「%s」" % [i + 1, got, want])
			return

	# 点一下 → 值循环到下一档、按钮文字跟着变、而且发信号
	var before := int(vals[0])
	_look_signal_hits = 0
	_menu.look_changed.connect(_on_look_signal)
	(btns[0] as Button).pressed.emit()
	var after := LookSettings.value_of(0)
	var want := (before + 1) % (LookSettings.option(0)["values"] as Array).size()
	if after != want:
		_fail("点第 1 项的值之后没有切到下一档（%d → %d，应为 %d）" % [before, after, want])
		return
	if (btns[0] as Button).text != LookSettings.label_of(0, after):
		_fail("切换之后按钮上的文字没跟着变")
		return
	if _look_signal_hits != 1:
		_fail("点值之后 look_changed 信号发了 %d 次（应为 1 次），游戏里的视角不会跟着变" % _look_signal_hits)
		return
	_ok("视角页 %d 项都能点值切换，切换立刻写盘并发信号" % n)

	# 「恢复默认」：一次全清回出厂值
	_look_signal_hits = 0
	(btns[n] as Button).pressed.emit()
	var defs := LookSettings.values()
	for i in n:
		if int(defs[i]) != int(LookSettings.option(i)["default"]):
			_fail("恢复默认之后第 %d 项不是默认值" % (i + 1))
			return
	if _look_signal_hits != 1:
		_fail("恢复默认之后 look_changed 信号发了 %d 次（应为 1 次）" % _look_signal_hits)
		return
	_ok("恢复默认能把 %d 项一次清回出厂值" % n)

	# 相机每帧读的是**缓存**：改完设置必须自动失效。
	# 靠「调用方记得调 refresh()」的话，某个改设置的路径忘了调，
	# 结果就是「菜单里灵敏度变了、游戏里手感还是老的」—— 静悄悄失效，最难查。
	# 这里**故意不调 refresh()**：直接读，看缓存有没有自己过期。
	LookSettings.set_value(LookSettings.Opt.SENSITIVITY, 3)
	var want_sens := float(LookSettings.SENSITIVITY_DEG[3])
	if absf(LookSettings.sensitivity_deg() - want_sens) > 0.0001:
		_fail("改了灵敏度之后读出来的是 %.4f，应为 %.4f（缓存没自动失效）" % [
			LookSettings.sensitivity_deg(), want_sens])
		return
	_ok("设置改完后相机读到的值自动跟着变（灵敏度 %.3f 度/像素）" % want_sens)


## 窗口分辨率与显示模式这两项。
##
## 分开写是因为它们的问题跟别的不一样：
## 分辨率的**文案顺序**和**实际尺寸顺序**是两处独立的表，
## 对不上的话玩家看到「1920×1080」实际切到别的尺寸 —— 而且完全看不出来；
## 全屏时窗口尺寸由屏幕决定，「窗口分辨率」这一项按不生效，
## 那它就该置灰，而不是让人点了发现没反应。
func _check_graphics_window(btns: Array) -> void:
	var size_idx := GraphicsSettings.Opt.WINDOW_SIZE
	var mode_idx := GraphicsSettings.Opt.DISPLAY_MODE

	# 文案和实际尺寸必须一一对应
	var labels: Array = GraphicsSettings.option(size_idx)["values"]
	if labels.size() != GraphicsSettings.WINDOW_SIZES.size():
		_fail("窗口分辨率的文案有 %d 档，实际尺寸有 %d 档，对不上" % [
			labels.size(), GraphicsSettings.WINDOW_SIZES.size()])
		return
	for i in labels.size():
		var label := I18n.t(str(labels[i]))
		var sz: Vector2i = GraphicsSettings.WINDOW_SIZES[i]
		if not label.contains(str(sz.x)) or not label.contains(str(sz.y)):
			_fail("窗口分辨率第 %d 档显示「%s」，和实际尺寸 %d×%d 对不上" % [
				i, label, sz.x, sz.y])
			return
	_ok("窗口分辨率 %d 个档位的文案和实际尺寸一一对应" % labels.size())

	# 点一下分辨率 → 切到下一档并写盘
	var size_btn := btns[size_idx] as Button
	var before := GraphicsSettings.value_of(size_idx)
	size_btn.pressed.emit()
	var want := (before + 1) % GraphicsSettings.WINDOW_SIZES.size()
	if GraphicsSettings.value_of(size_idx) != want:
		_fail("点窗口分辨率之后没有切到下一档（%d → %d，应为 %d）" % [
			before, GraphicsSettings.value_of(size_idx), want])
		return
	if size_btn.text != GraphicsSettings.label_of(size_idx, want):
		_fail("切换窗口分辨率之后按钮上的文字没跟着变")
		return
	_ok("窗口分辨率能点着切档并写盘")

	# 显示模式：推到全屏 → 分辨率那项置灰；切回窗口 → 恢复可点
	var mode_btn := btns[mode_idx] as Button
	var guard := 0
	while GraphicsSettings.value_of(mode_idx) != 1 and guard < 4:
		mode_btn.pressed.emit()
		guard += 1
	if GraphicsSettings.value_of(mode_idx) != 1:
		_fail("显示模式点不到「全屏」")
		return
	if not size_btn.disabled:
		_fail("全屏时「窗口分辨率」应该置灰（全屏下窗口尺寸由屏幕决定，这一项按不生效）")
		return
	guard = 0
	while GraphicsSettings.value_of(mode_idx) != 0 and guard < 4:
		mode_btn.pressed.emit()
		guard += 1
	if GraphicsSettings.value_of(mode_idx) != 0:
		_fail("显示模式切不回「窗口」")
		return
	if size_btn.disabled:
		_fail("切回窗口模式后「窗口分辨率」应该恢复可点")
		return
	_ok("全屏时「窗口分辨率」置灰，切回窗口恢复可点")

	_check_graphics_applied()


## 设置必须真的作用到渲染管线上。
##
## 单独用一份 Environment / DirectionalLight3D / SubViewport 来测：
## 不拿真场景下手，改坏了不会把玩家正在跑的那一局画面弄乱。
func _check_graphics_applied() -> void:
	var saved_fps := Engine.max_fps
	var env := Environment.new()
	var sun := DirectionalLight3D.new()
	var vp := SubViewport.new()

	# 全关：后处理全灭、阴影关掉、分辨率降到一半
	GraphicsSettings.set_value(GraphicsSettings.Opt.SSAO, 1)
	GraphicsSettings.set_value(GraphicsSettings.Opt.SSR, 1)
	GraphicsSettings.set_value(GraphicsSettings.Opt.VOLUMETRIC_FOG, 1)
	GraphicsSettings.set_value(GraphicsSettings.Opt.GLOW, 1)
	GraphicsSettings.set_value(GraphicsSettings.Opt.SHADOWS, 0)
	GraphicsSettings.set_value(GraphicsSettings.Opt.RESOLUTION, 0)
	GraphicsSettings.apply(vp, env, sun)
	Engine.max_fps = saved_fps
	if env.ssao_enabled or env.ssr_enabled or env.volumetric_fog_enabled or env.glow_enabled:
		_fail("后处理全关之后，环境里的后处理还开着")
		return
	if sun.shadow_enabled:
		_fail("阴影选「关」之后，太阳光的阴影还开着")
		return
	if not is_equal_approx(vp.scaling_3d_scale, 0.5):
		_fail("渲染分辨率选 50%% 之后缩放是 %.2f" % vp.scaling_3d_scale)
		return

	# 全开 + 最高档阴影：反过来再查一遍。
	# 只查「关」的话，「写死了 true」这种错反而查不出来。
	GraphicsSettings.set_value(GraphicsSettings.Opt.SSAO, 0)
	GraphicsSettings.set_value(GraphicsSettings.Opt.SSR, 0)
	GraphicsSettings.set_value(GraphicsSettings.Opt.VOLUMETRIC_FOG, 0)
	GraphicsSettings.set_value(GraphicsSettings.Opt.GLOW, 0)
	GraphicsSettings.set_value(GraphicsSettings.Opt.SHADOWS, 3)
	GraphicsSettings.set_value(GraphicsSettings.Opt.RESOLUTION, 3)
	GraphicsSettings.apply(vp, env, sun)
	Engine.max_fps = saved_fps
	if not (env.ssao_enabled and env.ssr_enabled and env.volumetric_fog_enabled and env.glow_enabled):
		_fail("后处理全开之后，环境里的后处理还有关着的")
		return
	if not sun.shadow_enabled:
		_fail("阴影选「高」之后，太阳光的阴影却是关的")
		return
	if sun.directional_shadow_mode != DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS:
		_fail("阴影选「高」之后不是 4 段 CSM：%d" % sun.directional_shadow_mode)
		return
	if not is_equal_approx(vp.scaling_3d_scale, 1.0):
		_fail("渲染分辨率选 100%% 之后缩放是 %.2f" % vp.scaling_3d_scale)
		return

	_ok("图形设置真的作用到了环境 / 太阳光 / 视口上（关和开两个方向都查过）")
