extends SceneTree
## 主菜单端到端门禁：从菜单一路点到开赛，世界必须真的生成出来。
##
## 为什么要单独一个门禁：tools/test_menu.gd 验的是菜单**内部**（页面、禁用项、改键、持久化），
## 但菜单和游戏之间还有一段链路 —— start_game 信号 → main.gd 的 _on_menu_start →
## _build_world() → 车辆 / 检查点 / HUD 建好 → 菜单收起。
## 这段链路断掉的话，菜单看着完全正常，点「开始游戏」却什么都不发生，
## 而且 menu 门禁一条都不会红 —— 因为它根本没碰 main.gd。
##
## 怎么验：真的把 main.tscn 装进来，真的点那四个按钮，然后看世界在不在。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_menu_flow.gd

const SETTLE_FRAMES := 5     ## 等主菜单建好
const BUILD_FRAMES := 120   ## 等世界生成完（_build_world 每个阶段 await 一帧）
const TIMEOUT_FRAMES := 900 ## 兜底：15 秒还没跑完就判超时

var _main: MainGame
var _frame := 0
var _phase := 0
var _bad := 0


func _initialize() -> void:
	print("=== 菜单端到端门禁 ===")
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
		_fail("门禁超时：世界没在预期帧数内生成")
		_finish()
		return true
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
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + 30:
				_phase = 4
				_verify()
				_finish()
				return true
	return false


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
	# 选车页的「确定」在预览面板里
	menu._car_preview.confirm_button.pressed.emit()
	_click(menu, GameMenu.Page.MAP, 0)    # 沙漠环形赛道（点一下 = 选中，不开赛）
	# 选地图页的「确定」也在预览面板里，它才真的开赛
	menu._map_preview.confirm_button.pressed.emit()


func _click(menu: GameMenu, page: int, index: int) -> void:
	var btns: Array = menu._buttons[page]
	if index >= btns.size():
		_fail("页面 %d 没有第 %d 个按钮" % [page, index])
		return
	(btns[index] as Button).pressed.emit()


## 世界该有的东西都在不在
func _verify() -> void:
	if _main.player == null:
		_fail("世界没生成：player 是 null")
	else:
		_ok("玩家车已生成")
	if _main.race == null:
		_fail("世界没生成：race 是 null")
	elif _main.race.state != RaceManager.State.COUNTDOWN:
		_fail("开赛后状态不是倒计时，而是 %d" % _main.race.state)
	else:
		_ok("比赛已开赛（倒计时中）")
	if _main.gate_count != MainGame.GATE_COUNT:
		_fail("检查点数量不对：%d（应为 %d）" % [_main.gate_count, MainGame.GATE_COUNT])
	else:
		_ok("%d 个检查点都在" % MainGame.GATE_COUNT)
	if _main.ai_cars.size() != 3:
		_fail("AI 车数量不对：%d（应为 3）" % _main.ai_cars.size())
	else:
		_ok("3 台 AI 车都在")
	if _main.hud == null:
		_fail("HUD 没建起来")
	else:
		_ok("HUD 已挂上")
	if _main._menu != null and _main._menu.visible:
		_fail("菜单还开着，开赛后应该收起")
	else:
		_ok("菜单已收起")


func _fail(msg: String) -> void:
	_bad += 1
	print("  ✗ %s" % msg)


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _finish() -> void:
	print("")
	if _bad == 0:
		print(">>> 菜单 → 开赛 → 世界生成 全链路正常")
	else:
		print(">>> %d 项不合格" % _bad)
	quit(0 if _bad == 0 else 1)
