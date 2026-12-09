extends SceneTree
## 门禁：拆世界的那半帧里，不许有节点回调到已置空的引用。
##
## Godot 每帧的顺序是 **输入 → 物理步 → 空闲步**，而节点是「先排队、后释放」：
##   · 「返回主菜单」触发拆除时，引用（race = null、player = null……）**当场置空**
##   · 节点却要等到物理步末尾才真正释放（queue_free 是延迟的）
##   · 同一个物理步里，AI 驱动还会收到自己的物理回调：
##     update_band() → 算橡皮筋 → 回调 main 的 _player_race_progress()
##     → 撞上 race == null：
##       "Invalid access to property or key 'completed_laps' on a base object of type 'Nil'"
##
## 这里用**脚本自己的 _physics_process** 触发拆除：它排在所有节点的物理回调之前，
## 所以「拆除 → AI 驱动的物理回调」必然落在同一个物理步里 —— 正是玩家那边的那半帧。
## （真实玩家是在输入阶段点的按钮，输入阶段同样排在物理步之前，窗口一模一样。）
##
## 之前 test_pause_flow 覆盖不到这条路：它是在**结算页**返回的，
## 那时树是暂停的，节点不跑物理帧，回调也就没机会发生。
## 这里专门补上「**比赛中途**返回主菜单」这条路。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_teardown_window.gd
##
## 判红看日志里有没有 SCRIPT ERROR（Makefile 的 RUN_GATE 会扫）。

const SETTLE_FRAMES := 5     ## 等主菜单建好
const BUILD_FRAMES := 130   ## 等世界生成完（_build_world 每个阶段 await 一帧）
const AFTER_FRAMES := 40    ## 返回主菜单之后再跑 40 帧（够盖住那半帧窗口）

var _main: MainGame
var _frame := 0
var _phase := 0
var _bad := 0
## 拆除请求已发出、等待在物理步里落地
var _armed := false
## 拆除前抓一份 AI 驱动的引用：拆完之后它们会被释放，
## 但在同一个物理步里还活着 —— 正好用来查「有没有被按停」。
var _drivers: Array[AIDriver] = []


func _initialize() -> void:
	print("=== 拆卸窗口门禁 ===")
	I18n.set_lang("en")
	var scene := load("res://scenes/main.tscn")
	_main = scene.instantiate()
	_main._force_menu = true
	root.add_child(_main)
	_phase = 1


func _process(_delta: float) -> bool:
	_frame += 1
	match _phase:
		1:
			if _frame >= SETTLE_FRAMES:
				_drive_menu()
				_phase = 2
		2:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES:
				_start_racing()
				_phase = 3
		3:
			# 比赛已经在跑（AI 驱动是活的），这才是会出问题的状态。
			# 走玩家真实的路径：Esc 弹暂停菜单 → 点「返回主菜单」。
			# 这里先把暂停菜单弹开（树被暂停），拆除动作交给物理步去做。
			_main._pause_menu.open_pause()
			for d in _main.ai_drivers:
				_drivers.append(d as AIDriver)
			_armed = true
			print("[门禁] 比赛中弹了暂停菜单，下一个物理步点「返回主菜单」")
			_phase = 4
		4:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + AFTER_FRAMES:
				_verify()
				_phase = 5
		5:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + AFTER_FRAMES + 5:
				_report()
				# 退出前把菜单层以外的东西收干净，别在退出时报一堆泄漏。
				_main._teardown_world()
				_phase = 6
		6:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + AFTER_FRAMES + 10:
				quit(1 if _bad > 0 else 0)
				return true
	return false


## 物理步里触发拆除。
##
## SceneTree::physics_process 先跑脚本的 _physics_process，再跑节点的物理回调，
## 所以这里按下按钮之后，同一个物理步里 AI 驱动还会收到自己的物理回调 ——
## 跟玩家在输入阶段点「返回主菜单」的时序完全一样。
func _physics_process(_delta: float) -> bool:
	if not _armed:
		return false
	_armed = false
	# 哨兵：把玩家进度摆成 0.5。race 为空时进度提供者应该原样把它吐回来，
	# 一旦它在 null 上炸了，Godot 会返回 0.0，这里就对不上了。
	_main._player_progress = 0.5
	_click_pause("Main Menu")
	# 就在这个物理步里查：AI 驱动已经被按停、进度提供者也扛得住空引用。
	_verify_window()
	return false


## 把这一局直接推成「正在比赛」：倒计时走完太慢，
## 这里直接把状态置成 RACING 并唤醒 AI 驱动 ——
## 要验的是「驱动活着的时候拆世界」，不是倒计时本身。
func _start_racing() -> void:
	var race := _main.race
	if race == null:
		_fail("race 是 null")
		return
	race.state = RaceManager.State.RACING
	for d in _main.ai_drivers:
		var drv := d as AIDriver
		if drv != null:
			drv.active = true
	_ok("比赛已在跑，%d 个 AI 驱动是活的" % _main.ai_drivers.size())


## 拆除窗口里的检查：此刻节点还没释放（要等物理步末尾才刷删除队列），
## 但引用已经置空了 —— 此时的 AI 驱动绝不能再往回回调。
func _verify_window() -> void:
	# 进度提供者本身也得扛住 race 为空：AI 驱动就是通过它算橡皮筋的。
	# 期望值是哨兵 0.5 —— 没兜住的话这里会拿到 0.0（Godot 对出错函数的返回值）。
	var v = _main._player_race_progress()
	if not (v is float) or not is_finite(v) or absf(v - 0.5) > 0.0001:
		_fail("拆之后再算玩家进度不对（拿到 %s，期望 0.5）：race 为空时它没兜住" % str(v))
	else:
		_ok("拆之后再算玩家进度是安全的（%.3f，race 为空时兜住了）" % v)

	for d in _drivers:
		if d == null or not is_instance_valid(d):
			continue
		if d.active:
			_fail("AI 驱动还活着就拆世界：它会在这一帧回调到已置空的引用")
			return
		if d.is_physics_processing():
			_fail("AI 驱动的物理处理没关掉：它还会在这半帧里回调 main")
			return
	_ok("拆除窗口里没有节点回调到已置空的引用")


func _verify() -> void:
	if _main.player != null:
		_fail("返回主菜单之后玩家车还留着")
		return
	if _main.race != null:
		_fail("返回主菜单之后 race 引用还挂着")
		return
	if not _main.ai_drivers.is_empty():
		_fail("返回主菜单之后 AI 驱动还留着 %d 个" % _main.ai_drivers.size())
		return
	_ok("世界拆干净：玩家车 / race / AI 驱动都没了")


## 走一遍真实路径：主菜单 → 选车 → 选图 → 开赛
func _drive_menu() -> void:
	var menu := _main._menu
	if menu == null:
		_fail("主菜单没建起来")
		return
	menu.goto_page("main")
	_click(menu, GameMenu.Page.MAIN, 0)
	_click(menu, GameMenu.Page.MODE, 0)
	_click(menu, GameMenu.Page.CAR, 0)
	menu._car_preview.confirm_button.pressed.emit()
	_click(menu, GameMenu.Page.MAP, 0)
	menu._map_preview.confirm_button.pressed.emit()


func _click(menu: GameMenu, page: int, index: int) -> void:
	var btns: Array = menu._buttons[page]
	if index >= btns.size():
		_fail("页面 %d 没有第 %d 个按钮" % [page, index])
		return
	(btns[index] as Button).pressed.emit()


## 按名字点暂停菜单里的选项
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


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _fail(msg: String) -> void:
	_bad += 1
	print("  ✗ %s" % msg)


func _report() -> void:
	print("--- 结果 ---")
	if _bad == 0:
		print(">>> ✓ 比赛中途返回主菜单：那半帧里没有节点回调到已置空的引用")
	else:
		print(">>> ✗ 抓到 %d 个问题（另外看日志里有没有 SCRIPT ERROR）" % _bad)
