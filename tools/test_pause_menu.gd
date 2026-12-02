extends SceneTree
## 暂停菜单门禁：验证暂停页的五个选项、开合逻辑（开 = 暂停游戏 / 关 = 恢复）、
## Esc 键、各个按钮发出的动作，以及设置页的进出。
##
## 暂停菜单用的就是主菜单那套 GameMenu（Mode.PAUSE），所以这里测的是
## 「同一个菜单模块在暂停模式下的表现」。
##
## 为什么要单独一个门禁：暂停菜单最要命的坑是「一开暂停就把游戏冻死了」——
## 菜单看上去完全正常（按钮都在、也能点），但树被 pause 住之后
## _process 不再跑，倒计时永远停在 0，车再也开不动。这种错眼睛看是看不出来的。
##
## 另一个要守住的：菜单刚建好时**不能**是暂停状态。
## 否则玩家一进游戏就发现车不动了，而且看不出是菜单干的。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_pause_menu.gd

const TIMEOUT_FRAMES := 600   ## 60 fps 下 10 秒还没跑完就判超时

## 期望的四个选项，顺序就是菜单里的上下顺序。
## 默认语言是英文，所以这里比的是英文文案（多语言本身由 test_i18n.gd 管）。
const EXPECT_TEXT := ["Resume", "Restart", "Settings", "Main Menu"]

## 结算页的两个选项
const EXPECT_RESULT_TEXT := ["Restart", "Main Menu"]

var _bad := 0
var _menu: GameMenu
var _saved_lang := ""
var _frame := 0
var _phase := 0

## 收到的动作：用来断言「点哪个按钮发哪个动作」
var _got_action := -1


func _initialize() -> void:
	print("=== 暂停菜单门禁 ===")
	# 断言全是英文文案，但菜单会按本机设置的语言建 —— 用户选过中文的话会全红。
	# 显式压成英文，跑完在 _finish() 里还原（内存状态；磁盘上的值由逐字节写回决定）。
	_saved_lang = I18n.lang()
	I18n.set_lang("en")
	_menu = GameMenu.new()
	_menu.mode = GameMenu.Mode.PAUSE
	_menu.name = "PauseMenuUnderTest"
	root.add_child(_menu)
	_menu.pause_action.connect(_on_pause_action)
	_phase = 1


func _on_pause_action(action: int) -> void:
	_got_action = action


## 所有检查都放在 _run_checks() 里：GDScript 的运行时错误只中断当前函数，
## 放在这里就不会因为中途报错而永远退不出（CI 上就是一个挂死的 job）。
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
	# 别把树留在暂停状态：门禁自己也要干净地退出去
	paused = false
	# 还原语言：上面 set_lang("en") 会写盘，不还原就把用户的界面语言改成英文了
	if not _saved_lang.is_empty():
		I18n.set_lang(_saved_lang)
	print("")
	if _bad == 0:
		print(">>> 暂停菜单 四个选项 / 开关 / Esc / 设置页 / 结算页 / 动作 全部通过")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)


# ---------------------------------------------------------------- 检查项

func _run_checks() -> void:
	_check_options()
	_check_starts_unpaused()
	_check_open_pauses()
	_check_close_resumes()
	_check_escape()
	_check_actions()
	_check_settings()
	_check_result()
	_check_style()


## 五个选项都在，文字和顺序都对
func _check_options() -> void:
	var btns := _btns()
	if btns.size() != EXPECT_TEXT.size():
		_fail("暂停页应有 %d 个选项，实际 %d" % [EXPECT_TEXT.size(), btns.size()])
		return
	for i in EXPECT_TEXT.size():
		var t := (btns[i] as Button).text
		if t != EXPECT_TEXT[i]:
			_fail("第 %d 个选项是「%s」，应为「%s」" % [i, t, EXPECT_TEXT[i]])
			return
	_ok("四个选项齐全且顺序正确：Resume / Restart / Settings / Main Menu")


## 菜单刚建好必须是「收起 + 游戏没被暂停」
func _check_starts_unpaused() -> void:
	if _menu.visible:
		_fail("菜单刚建好就应该是收起来的")
		return
	if paused:
		_fail("菜单刚建好就把游戏暂停了 —— 玩家一进游戏车就是不动")
		return
	_ok("菜单初始是收起来的，游戏也没有被暂停")


## 打开 = 暂停整棵树（物理 / _process / 比赛计时一起冻住）
func _check_open_pauses() -> void:
	_menu.open_pause()
	if not _menu.visible:
		_fail("open_pause() 之后菜单应该显示")
		return
	if not paused:
		_fail("open_pause() 之后游戏没有被暂停 —— 车还会继续跑")
		return
	_ok("打开菜单会暂停整棵树")


## 关闭 = 恢复
func _check_close_resumes() -> void:
	_menu.close_menu()
	if _menu.visible:
		_fail("close_menu() 之后菜单应该收起")
		return
	if paused:
		_fail("close_menu() 之后游戏还是暂停的 —— 玩家会永远卡在暂停")
		return
	_ok("关闭菜单会解除暂停")


## Esc：游戏中打开 / 暂停中继续
func _check_escape() -> void:
	# can_open = false 时不该弹菜单（主菜单还开着的时候就是这个状态）
	_menu.can_open = false
	_press_escape()
	if _menu.visible:
		_fail("can_open = false 时 Esc 不该弹出暂停菜单")
		return

	_menu.can_open = true
	_press_escape()
	if not _menu.visible:
		_fail("游戏中按 Esc 应该弹出暂停菜单")
		return
	if not paused:
		_fail("Esc 弹出暂停菜单后游戏应该被暂停")
		return

	_press_escape()
	if _menu.visible:
		_fail("暂停中按 Esc 应该继续游戏（菜单收起）")
		return
	if paused:
		_fail("暂停中按 Esc 之后游戏应该恢复")
		return
	_ok("Esc 能打开 / 关闭暂停菜单，can_open 开关也起作用")


## 每个按钮发自己的动作
func _check_actions() -> void:
	var cases := {
		"Resume": GameMenu.PauseAction.RESUME,
		"Restart": GameMenu.PauseAction.RESTART,
		"Main Menu": GameMenu.PauseAction.MAIN_MENU,
	}
	for text in cases.keys():
		_got_action = -1
		_click(text)
		if _got_action != int(cases[text]):
			_fail("点「%s」发出的动作是 %d，应为 %d" % [text, _got_action, int(cases[text])])
			return
	_ok("三个动作按钮各自发出对应的动作")
	# 「设置」是页面跳转，不发动作
	_got_action = -1
	_click("Settings")
	if _got_action != -1:
		_fail("点「设置」不该发动作信号")
		return


## 设置页：跟主菜单共用同一套页面，进出都对，游戏一直保持暂停
func _check_settings() -> void:
	# 栈复位：前面的检查点过「设置」，栈里还留着一层设置页
	_menu.goto_page("pause")
	_menu.open_pause()
	_click("Settings")
	if _menu._stack[_menu._stack.size() - 1] != GameMenu.Page.SETTINGS:
		_fail("点「设置」应该进设置页")
		return
	if not paused:
		_fail("打开设置页时游戏应该保持暂停")
		return
	_ok("点「设置」：进入主菜单那套设置页，游戏保持暂停")

	# 进「控制」页 → Esc 退回「设置」页 → Esc 退回「暂停」页 → Esc 关掉菜单
	_menu._push(GameMenu.Page.CONTROLS)
	if _menu._stack[_menu._stack.size() - 1] != GameMenu.Page.CONTROLS:
		_fail("设置页里应该能进「控制」页")
		return
	_press_escape()
	if _menu._stack[_menu._stack.size() - 1] != GameMenu.Page.SETTINGS:
		_fail("在「控制」页按 Esc 应该退回「设置」页")
		return
	if not _menu.visible:
		_fail("在「控制」页按 Esc 不该关掉整个菜单")
		return

	_press_escape()
	if _menu._stack[_menu._stack.size() - 1] != GameMenu.Page.PAUSE:
		_fail("在「设置」页按 Esc 应该退回「暂停」页")
		return
	if not _menu.visible:
		_fail("在「设置」页按 Esc 不该关掉整个菜单")
		return
	if not paused:
		_fail("在设置页里游戏应该一直保持暂停")
		return

	# 到底了：Esc 关掉整个菜单，游戏恢复
	_press_escape()
	if _menu.visible:
		_fail("在「暂停」页按 Esc 应该关掉整个菜单")
		return
	if paused:
		_fail("关掉暂停菜单后游戏应该恢复")
		return
	_ok("设置页进出正常，Esc 逐层退回，最后关掉菜单")


## 结算页：两个选项 + 说明文字；Esc 不关它（终点，只能重开或走人）
func _check_result() -> void:
	var btns: Array = _menu._buttons[GameMenu.Page.RESULT]
	if btns.size() != EXPECT_RESULT_TEXT.size():
		_fail("结算页应有 %d 个选项，实际 %d" % [EXPECT_RESULT_TEXT.size(), btns.size()])
		return
	for i in EXPECT_RESULT_TEXT.size():
		var t := (btns[i] as Button).text
		if t != EXPECT_RESULT_TEXT[i]:
			_fail("结算页第 %d 个选项是「%s」，应为「%s」" % [i, t, EXPECT_RESULT_TEXT[i]])
			return

	_menu.show_result([["Total", "1:23.45"], ["Best", "0:27.10"], ["Pos", "P2 / 4"]])
	if not _menu.visible:
		_fail("show_result() 之后结算页应该显示")
		return
	if not paused:
		_fail("结算页是模态的：游戏应该被暂停")
		return
	if _menu.current_page() != GameMenu.Page.RESULT:
		_fail("结算页应该停在结算页")
		return
	_ok("结算页有两个选项：重新开始 / 返回主菜单")

	# 成绩要真的填进去：三行、每行两格（标签 + 值）
	var box := _menu._info_items[GameMenu.Page.RESULT] as VBoxContainer
	var labels := 0
	for c in box.get_children():
		if c is GridContainer:
			labels += c.get_child_count()
	if labels != 6:
		_fail("结算页应该是三行成绩（每行两格），实际 %d 格" % labels)
		return

	# Esc 不关结算页：这是终点，只有「重新开始 / 返回主菜单」
	_press_escape()
	if not _menu.visible:
		_fail("Esc 不该关掉结算页")
		return
	if _menu.current_page() != GameMenu.Page.RESULT:
		_fail("Esc 不该把结算页换掉")
		return
	_ok("Esc 关不掉结算页（终点只有两个选择）")

	# 点「重新开始」发的是 RESTART
	_got_action = -1
	(btns[0] as Button).pressed.emit()
	if _got_action != int(GameMenu.PauseAction.RESTART):
		_fail("结算页点「重新开始」应该发 RESTART")
		return
	_menu.close_menu()


## 外观跟主菜单一致：固定宽度、整行居中、文字居中（暂停页和结算页都查）
func _check_style() -> void:
	var all: Array = []
	all.append_array(_btns())
	all.append_array(_menu._buttons[GameMenu.Page.RESULT])
	for b in all:
		var btn := b as Button
		if btn.alignment != HORIZONTAL_ALIGNMENT_CENTER:
			_fail("「%s」文字没居中" % btn.text)
			return
		if btn.size_flags_horizontal != Control.SIZE_SHRINK_CENTER:
			_fail("「%s」还在占满整行" % btn.text)
			return
		if btn.disabled:
			_fail("「%s」不该是禁用的" % btn.text)
			return
	_ok("暂停页和结算页的选项都是固定宽度、整行居中、文字居中，且都可点")


# ---------------------------------------------------------------- 小工具

## 暂停页的按钮
func _btns() -> Array:
	return _menu._buttons[GameMenu.Page.PAUSE]


## 按名字点某个选项（比按序号稳：加一项就不用重排所有序号）
func _click(text: String) -> void:
	for b in _btns():
		if (b as Button).text == text:
			(b as Button).pressed.emit()
			return
	_fail("暂停页里没有「%s」这个选项" % text)


## 模拟一次 Esc
func _press_escape() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	_menu._unhandled_input(ev)
