extends SceneTree
## 暂停菜单门禁：验证五个选项、开合逻辑（开 = 暂停游戏 / 关 = 恢复）、
## Esc 键、各个按钮发出的信号，以及「设置」页（复用主菜单那套）的进出。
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

## 期望的五个选项，顺序就是菜单里的上下顺序
const EXPECT_TEXT := ["继续", "重新开始", "设置", "返回主菜单", "退出游戏"]

var _bad := 0
var _menu: PauseMenu
var _frame := 0
var _phase := 0

## 收到的信号：用来断言「点哪个按钮发哪个信号」
var _got_resume := false
var _got_restart := false
var _got_main_menu := false
var _got_quit := false


func _initialize() -> void:
	print("=== 暂停菜单门禁 ===")
	_menu = PauseMenu.new()
	_menu.name = "PauseMenuUnderTest"
	root.add_child(_menu)
	_menu.resume_requested.connect(func() -> void: _got_resume = true)
	_menu.restart_requested.connect(func() -> void: _got_restart = true)
	_menu.main_menu_requested.connect(func() -> void: _got_main_menu = true)
	_menu.quit_requested.connect(func() -> void: _got_quit = true)
	_phase = 1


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
	print("")
	if _bad == 0:
		print(">>> 暂停菜单 五个选项 / 开关 / Esc / 设置页 / 信号 全部通过")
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
	_check_signals()
	_check_settings()
	_check_style()


## 五个选项都在，文字和顺序都对
func _check_options() -> void:
	if _menu._buttons.size() != EXPECT_TEXT.size():
		_fail("暂停菜单应有 %d 个选项，实际 %d" % [EXPECT_TEXT.size(), _menu._buttons.size()])
		return
	for i in EXPECT_TEXT.size():
		var t := (_menu._buttons[i] as Button).text
		if t != EXPECT_TEXT[i]:
			_fail("第 %d 个选项是「%s」，应为「%s」" % [i, t, EXPECT_TEXT[i]])
			return
	_ok("五个选项齐全且顺序正确：继续 / 重新开始 / 设置 / 返回主菜单 / 退出游戏")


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
	_menu.open()
	if not _menu.visible:
		_fail("open() 之后菜单应该显示")
		return
	if not paused:
		_fail("open() 之后游戏没有被暂停 —— 车还会继续跑")
		return
	_ok("打开菜单会暂停整棵树")


## 关闭 = 恢复
func _check_close_resumes() -> void:
	_menu.close()
	if _menu.visible:
		_fail("close() 之后菜单应该收起")
		return
	if paused:
		_fail("close() 之后游戏还是暂停的 —— 玩家会永远卡在暂停")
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


## 每个按钮发自己的信号
func _check_signals() -> void:
	_reset_signals()
	_click("继续")
	if not _got_resume or _got_restart or _got_main_menu or _got_quit:
		_fail("点「继续」只该发 resume_requested")
		return

	_reset_signals()
	_click("重新开始")
	if not _got_restart or _got_resume or _got_main_menu or _got_quit:
		_fail("点「重新开始」只该发 restart_requested")
		return

	_reset_signals()
	_click("返回主菜单")
	if not _got_main_menu or _got_resume or _got_restart or _got_quit:
		_fail("点「返回主菜单」只该发 main_menu_requested")
		return

	_reset_signals()
	_click("退出游戏")
	if not _got_quit or _got_resume or _got_restart or _got_main_menu:
		_fail("点「退出游戏」只该发 quit_requested")
		return
	_ok("四个按钮各自发自己的信号，互不串台")


## 「设置」：复用主菜单那套设置页，进出都对，而且游戏一直保持暂停
func _check_settings() -> void:
	_menu.open()
	_click("设置")
	if not _menu._settings_open:
		_fail("点「设置」应该打开设置页")
		return
	if _menu._panel.visible:
		_fail("打开设置页之后暂停菜单的面板应该收起")
		return
	if not _menu._settings.visible:
		_fail("打开设置页之后设置页没显示")
		return
	if not paused:
		_fail("打开设置页时游戏应该保持暂停")
		return
	# 设置页停在「设置」那一页（复用主菜单的页面，不是另写一套）
	if _menu._settings._stack[_menu._settings._stack.size() - 1] != GameMenu.Page.SETTINGS:
		_fail("设置页应该停在「设置」页")
		return
	_ok("点「设置」：盖上主菜单那套设置页，游戏保持暂停")

	# 进「控制」页 → Esc 退回「设置」页 → Esc 关掉设置回到暂停菜单
	_menu._settings._push(GameMenu.Page.CONTROLS)
	if _menu._settings._stack[_menu._settings._stack.size() - 1] != GameMenu.Page.CONTROLS:
		_fail("设置页里应该能进「控制」页")
		return
	_press_escape()
	if not _menu._settings_open:
		_fail("在「控制」页按 Esc 应该退回上一层，而不是关掉整个设置")
		return
	if _menu._settings._stack[_menu._settings._stack.size() - 1] != GameMenu.Page.SETTINGS:
		_fail("在「控制」页按 Esc 应该退回「设置」页")
		return

	# 两种事件顺序都要试：设置页和暂停菜单都会收到 Esc，
	# 谁先收到不能影响结果（顺序反了的话 Esc 会把整个暂停菜单一起关掉）
	for settings_first in [true, false]:
		_press_escape(settings_first)
		if _menu._settings_open:
			_fail("在「设置」页按 Esc 应该关掉设置页（顺序 %s）" % str(settings_first))
			return
		if not _menu.visible:
			_fail("关掉设置页之后应该回到暂停菜单（顺序 %s）" % str(settings_first))
			return
		if not _menu._panel.visible:
			_fail("关掉设置页之后暂停菜单的面板应该回来（顺序 %s）" % str(settings_first))
			return
		if not paused:
			_fail("关掉设置页之后游戏应该还是暂停的（顺序 %s）" % str(settings_first))
			return
		# 复位，再来一遍
		_menu._settings_open = true
		_menu._panel.visible = false
		_menu._settings.visible = true
	_ok("设置页进出正常，Esc 的两种事件顺序结果一致")


## 外观跟主菜单一致：固定宽度、整行居中、文字居中
func _check_style() -> void:
	for b in _menu._buttons:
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
	_ok("五个选项都是固定宽度、整行居中、文字居中，且都可点")


# ---------------------------------------------------------------- 小工具

func _reset_signals() -> void:
	_got_resume = false
	_got_restart = false
	_got_main_menu = false
	_got_quit = false


## 按名字点某个选项（比按序号稳：加一项就不用重排所有序号）
func _click(text: String) -> void:
	for b in _menu._buttons:
		if (b as Button).text == text:
			(b as Button).pressed.emit()
			return
	_fail("暂停菜单里没有「%s」这个选项" % text)


## 模拟一次 Esc。
##
## 暂停菜单和设置页都会收到同一个事件，谁先收到不能影响结果，
## 所以两种顺序都试。
func _press_escape(settings_first: bool = true) -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	if settings_first:
		_menu._settings._unhandled_input(ev)
		_menu._unhandled_input(ev)
	else:
		_menu._unhandled_input(ev)
		_menu._settings._unhandled_input(ev)
