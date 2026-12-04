extends SceneTree
## 暂停菜单端到端门禁：真的进游戏 → 弹暂停菜单 → 四个选项各点一遍。
##
## 为什么要单独一个门禁：tools/test_pause_menu.gd 验的是菜单**内部**
## （四个选项、开关、Esc、发什么信号），但真正要命的是菜单和 main.gd 之间那段：
##   * 暂停时游戏到底冻没冻（车不动、倒计时不走）
##   * 「重新开始」有没有真的把这一局重置
##   * 「返回主菜单」有没有真的把世界拆干净、主菜单有没有重新露出来
##   * 从主菜单再开一局，检查点还是不是 10 个、AI 还是不是 3 台
## 断掉的话，菜单看着完全正常，一点「返回主菜单」世界就叠成两份，
## 而且 menu 门禁一条都不会红 —— 因为它根本没碰 main.gd。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_pause_flow.gd

const SETTLE_FRAMES := 5     ## 等主菜单建好
const BUILD_FRAMES := 130   ## 等世界生成完（_build_world 每个阶段 await 一帧）
const FREEZE_FRAMES := 40   ## 暂停期间要过的帧数
const START_FRAMES := 30    ## 按键开始之后，等比赛真正开起来的帧数
const TIMEOUT_FRAMES := 1200 ## 兜底：20 秒还没跑完就判超时

var _main: MainGame
var _frame := 0
var _phase := 0
var _bad := 0
var _saved_lang := ""

## 暂停前记下的状态：用来证明「暂停期间世界真的没动」
var _frozen_countdown := 0.0
var _frozen_pos := Vector3.ZERO


func _initialize() -> void:
	print("=== 暂停菜单端到端门禁 ===")
	# 断言按英文文案写，但菜单文字跟随本机设置的语言 ——
	# 用户选过中文时这一整串断言会假红（本机装的是 zh_CN，实测 7 项）。
	# 显式压成英文，退出时还原（I18n.set_lang 会写盘，必须还原）。
	_saved_lang = I18n.lang()
	I18n.set_lang("en")
	var scene := load("res://scenes/main.tscn")
	_main = scene.instantiate()
	# 必须在进树之前设：_ready 一进树就跑，_parse_cmdline 里只会在命令行带 --menu 时
	# 才置 true、不会置 false，所以这里预设的值能活下来 —— 门禁不用依赖命令行参数。
	_main._force_menu = true
	root.add_child(_main)
	_phase = 1


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > TIMEOUT_FRAMES:
		_fail("门禁超时：流程没在预期帧数内跑完")
		_finish()
		return true
	# 暂停时门禁自己的 _process 照样跑（SceneTree 脚本是 MainLoop，不受 paused 影响），
	# 所以下面这些阶段切换在暂停期间也是有效的。
	match _phase:
		1:
			if _frame >= SETTLE_FRAMES:
				_phase = 2
				_drive_menu()
		2:
			# 加载页停在「按任意键开始」，按一下才开赛
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES:
				_phase = 3
				_press_start_key()
		3:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES:
				_phase = 4
				_verify_world()
		4:
			# 暂停中：等若干帧，看世界是不是真的冻住了
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES:
				_phase = 5
				_verify_frozen()
		5:
			# 继续之后倒计时要重新走起来；顺便把设置页也走一遍
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 10:
				_phase = 6
				_verify_resumed()
		6:
			# 设置页开着：Esc 关掉设置，回到暂停菜单
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 15:
				_phase = 7
				_close_settings()
		7:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 20:
				_phase = 8
				_verify_restarted()
		8:
			# 把这一局跑完：结算页该弹出来
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 25:
				_phase = 9
				_finish_race()
		9:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 30:
				_phase = 10
				_verify_result()
		10:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 35:
				_phase = 11
				_verify_back_to_menu()
		11:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 40:
				_phase = 12
				_drive_menu()
		12:
			# 从主菜单再开一局：世界要重新长出来，而且不能是两份
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + START_FRAMES + FREEZE_FRAMES + 40 + BUILD_FRAMES:
				_phase = 13
				_verify_rebuild()
				_finish()
				return true
	return false


# ---------------------------------------------------------------- 流程

## 模拟玩家在加载页按任意键开始。
##
## 用 Input.parse_input_event 真的塞一个按键进去 ——
## 走的是玩家实际会走的那条路（_unhandled_input），不是直接调方法绕过去。
## 按下之后紧跟着补一个抬起，不然这个键会一直处于「按住」状态。
func _press_start_key() -> void:
	var down := InputEventKey.new()
	down.keycode = KEY_SPACE
	down.physical_keycode = KEY_SPACE
	down.pressed = true
	Input.parse_input_event(down)
	var up := InputEventKey.new()
	up.keycode = KEY_SPACE
	up.physical_keycode = KEY_SPACE
	up.pressed = false
	Input.parse_input_event(up)


## 真的按玩家会按的那几个按钮走一遍
func _drive_menu() -> void:
	var menu := _main._menu
	if menu == null:
		_fail("主菜单没建起来（main.gd 的 _setup_menu 没跑）")
		return
	menu.goto_page("main")
	_click(menu, GameMenu.Page.MAIN, 0)   # 开始游戏
	_click(menu, GameMenu.Page.MODE, 0)   # 竞速赛
	_click(menu, GameMenu.Page.CAR, 0)    # 越野 SUV（点一下 = 选中，不翻页）
	menu._car_preview.confirm_button.pressed.emit()   # 选车页的「确定」
	_click(menu, GameMenu.Page.MAP, 0)    # 沙漠环形赛道（点一下 = 选中，不开赛）
	menu._map_preview.confirm_button.pressed.emit()   # 选地图页的「确定」才开赛


func _click(menu: GameMenu, page: int, index: int) -> void:
	var btns: Array = menu._buttons[page]
	if index >= btns.size():
		_fail("页面 %d 没有第 %d 个按钮" % [page, index])
		return
	(btns[index] as Button).pressed.emit()


## 按名字点暂停菜单里的选项（比按序号稳：加一项就不用重排所有序号）
func _click_pause(text: String) -> void:
	var pm := _main._pause_menu
	if pm == null:
		_fail("暂停菜单没建起来")
		return
	for b in pm._buttons[GameMenu.Page.PAUSE]:
		if (b as Button).text == text:
			(b as Button).pressed.emit()
			return
	_fail("暂停菜单里没有「%s」这个选项" % text)


# ---------------------------------------------------------------- 检查项

func _verify_world() -> void:
	if _main.player == null:
		_fail("世界没生成：player 是 null")
		return
	if _main.race == null:
		_fail("世界没生成：race 是 null")
		return
	if _main.gate_count != MainGame.GATE_COUNT:
		_fail("检查点数量不对：%d（应为 %d）" % [_main.gate_count, MainGame.GATE_COUNT])
		return
	if _main.ai_cars.size() != 3:
		_fail("AI 车数量不对：%d（应为 3）" % _main.ai_cars.size())
		return
	if _main._pause_menu == null:
		_fail("暂停菜单没建起来")
		return
	_ok("世界已生成（玩家车 / %d 个检查点 / 3 台 AI），暂停菜单也挂上了" % MainGame.GATE_COUNT)

	# 弹暂停菜单
	_main._pause_menu.open_pause()
	if not paused:
		_fail("暂停菜单打开后游戏没有被暂停")
		return
	if not _main._pause_menu.visible:
		_fail("暂停菜单打开后没显示")
		return
	_ok("Esc 弹出的暂停菜单已打开，游戏被暂停")

	# 记下「世界现在是什么样」，等一会儿看它有没有变
	_frozen_countdown = _main.race.countdown_value
	_frozen_pos = _main.player.global_position


## 暂停期间世界必须一动不动：倒计时不走、车不走
func _verify_frozen() -> void:
	if not paused:
		_fail("暂停期间树被解除了暂停")
		return
	var cd := _main.race.countdown_value
	if absf(cd - _frozen_countdown) > 0.0001:
		_fail("暂停期间倒计时还在走：%.3f -> %.3f" % [_frozen_countdown, cd])
		return
	if _main.player.global_position.distance_to(_frozen_pos) > 0.001:
		_fail("暂停期间车还在动：%s -> %s" % [str(_frozen_pos), str(_main.player.global_position)])
		return
	_ok("暂停期间世界冻住了：倒计时停在 %.2f，车也没动" % _frozen_countdown)

	# 「继续」→ 恢复
	_click_pause("Resume")
	if paused:
		_fail("点「继续」之后游戏还是暂停的")
		return
	if _main._pause_menu.visible:
		_fail("点「继续」之后暂停菜单没收起")
		return
	_ok("点「继续」：菜单收起，游戏恢复")


## 恢复之后倒计时要重新走起来
func _verify_resumed() -> void:
	if _main.race.countdown_value >= _frozen_countdown:
		_fail("恢复之后倒计时没有继续走：还是 %.3f" % _main.race.countdown_value)
		return
	_ok("恢复之后倒计时重新走起来（%.2f -> %.2f）" % [
		_frozen_countdown, _main.race.countdown_value])

	# 「设置」：进主菜单那套设置页（暂停菜单内部的页面），游戏保持暂停
	_main._pause_menu.open_pause()
	_click_pause("Settings")
	var stack: Array = _main._pause_menu._stack
	if stack[stack.size() - 1] != GameMenu.Page.SETTINGS:
		_fail("点「设置」应该进设置页")
		return
	if not paused:
		_fail("打开设置页时游戏应该保持暂停")
		return
	_ok("「设置」进入主菜单那套设置页，游戏保持暂停")


## 设置页按 Esc：退回暂停页（游戏还是暂停的）
func _close_settings() -> void:
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	_main._pause_menu._unhandled_input(ev)
	var stack: Array = _main._pause_menu._stack
	if stack[stack.size() - 1] != GameMenu.Page.PAUSE:
		_fail("在设置页按 Esc 应该退回暂停页")
		return
	if not _main._pause_menu.visible:
		_fail("在设置页按 Esc 不该关掉整个菜单")
		return
	if not paused:
		_fail("在设置页游戏应该还是暂停的")
		return
	_ok("设置页按 Esc 退回暂停页，游戏仍然暂停")

	# 「重新开始」
	_click_pause("Restart")
	if paused:
		_fail("点「重新开始」之后游戏还是暂停的 —— 倒计时不会走")
		return


## 重新开始 = 这一局从头来
func _verify_restarted() -> void:
	var race := _main.race
	if race == null:
		_fail("重新开始之后 race 没了")
		return
	if race.state != RaceManager.State.COUNTDOWN:
		_fail("重新开始之后状态不是倒计时，而是 %d" % race.state)
		return
	if race.race_time != 0.0 or race.completed_laps != 0 or race.next_gate != 0:
		_fail("重新开始之后成绩没清零：time=%.2f laps=%d gate=%d" % [
			race.race_time, race.completed_laps, race.next_gate])
		return
	# 车要回到起点
	var start_idx := _main.path.start_index
	var sp := _main.path.points[start_idx]
	var p := _main.player.global_position
	if Vector2(p.x - sp.x, p.z - sp.z).length() > 1.0:
		_fail("重新开始之后车没回起点：%s（起点 %s）" % [str(p), str(sp)])
		return
	_ok("「重新开始」把这一局重置了（成绩清零、车回起点、重新倒计时）")


## 把这一局跑完：直接给检查点发通知（跟 test_race.gd 一个套路），
## 不用真的开三圈。
func _finish_race() -> void:
	var race := _main.race
	if race == null:
		_fail("race 是 null")
		return
	race.state = RaceManager.State.RACING
	for i in 60:
		race.notify_gate(race.next_gate, _main.player)
		if race.state == RaceManager.State.FINISHED:
			break
	if race.state != RaceManager.State.FINISHED:
		_fail("这一局没跑完（state=%d）" % race.state)
		return
	_ok("比赛跑完，进入完赛状态")


## 结算页：成绩 + 两个选择
func _verify_result() -> void:
	var pm := _main._pause_menu
	if pm == null:
		_fail("暂停菜单没建起来")
		return
	if not pm.visible:
		_fail("完赛之后结算页没有弹出来")
		return
	if pm.current_page() != GameMenu.Page.RESULT:
		_fail("完赛之后停在的页不是结算页，而是 %d" % pm.current_page())
		return
	if not paused:
		_fail("结算页是模态的，游戏应该被暂停")
		return
	# 成绩：3 行 x 2 格（标签 + 值）
	var box := pm._info_items[GameMenu.Page.RESULT] as VBoxContainer
	var cells := 0
	for c in box.get_children():
		if c is GridContainer:
			cells += c.get_child_count()
	if cells != 6:
		_fail("结算页应该有 3 行成绩（每行两格），实际 %d 格" % cells)
		return
	_ok("完赛弹出结算页：3 行成绩 + 重新开始 / 返回主菜单")

	# Esc 关不掉结算页
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	pm._unhandled_input(ev)
	if not pm.visible:
		_fail("Esc 不该关掉结算页")
		return

	# 点「返回主菜单」：世界拆干净，主菜单重新露出来
	_click_pause("Main Menu")
	if pm.visible:
		_fail("点「返回主菜单」之后菜单没收起")
		return
	if _main.player != null:
		_fail("点「返回主菜单」之后世界没拆干净")
		return
	_ok("结算页的「返回主菜单」：世界拆干净")


## 返回主菜单：世界拆干净，主菜单重新露出来
func _verify_back_to_menu() -> void:
	if _main._menu == null or not _main._menu.visible:
		_fail("点「返回主菜单」之后主菜单没出来")
		return
	if not _main.gates.is_empty():
		_fail("点「返回主菜单」之后检查点还留着 %d 个" % _main.gates.size())
		return
	if not _main.ai_cars.is_empty():
		_fail("点「返回主菜单」之后 AI 车还留着 %d 台" % _main.ai_cars.size())
		return
	if _main._pause_menu != null:
		_fail("点「返回主菜单」之后暂停菜单还挂着")
		return
	if paused:
		_fail("点「返回主菜单」之后游戏还是暂停的")
		return
	_ok("「返回主菜单」：世界拆干净，主菜单重新露出来")


## 从主菜单再开一局：世界要重新长出来，而且不能是两份
func _verify_rebuild() -> void:
	if _main.player == null:
		_fail("从主菜单再开一局：世界没生成")
		return
	if _main.gate_count != MainGame.GATE_COUNT:
		_fail("从主菜单再开一局：检查点变成 %d 个（应为 %d，上一局没拆干净？）" % [
			_main.gate_count, MainGame.GATE_COUNT])
		return
	if _main.ai_cars.size() != 3:
		_fail("从主菜单再开一局：AI 车变成 %d 台（应为 3，上一局没拆干净？）" % _main.ai_cars.size())
		return
	if _main.race == null:
		_fail("从主菜单再开一局：race 是 null")
		return
	if _main._pause_menu == null:
		_fail("从主菜单再开一局：暂停菜单没重新建起来")
		return
	_ok("从主菜单再开一局：世界重新长出来了，而且没有和上一局叠在一起")


func _fail(msg: String) -> void:
	_bad += 1
	print("  ✗ %s" % msg)


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _finish() -> void:
	paused = false
	# 还原语言（set_lang 会写盘，不还原就把用户设置改成英文了）
	if not _saved_lang.is_empty():
		I18n.set_lang(_saved_lang)
	print("")
	if _bad == 0:
		print(">>> 暂停 / 继续 / 重新开始 / 返回主菜单 全链路正常")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
