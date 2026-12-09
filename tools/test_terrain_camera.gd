extends SceneTree
## 门禁：Terrain3D 不能出现「活着却没有相机」的状态。
##
## Terrain3D 1.1.0 那个 "Cannot find clipmap target or active camera"
## 只有一个成因（见它的 terrain_3d.cpp）：
##   __physics_process() 里发现 _camera 失效 → _grab_camera() →
##   去找「视口里的当前相机」→ 没有就报错。
## 也就是说，触发条件是这三个同时成立：
##   1) 地形还活着
##   2) 相机已经死了（或者从来没给过）
##   3) 地形还在跑物理处理
##
## 所以盯两件事：
##   A) 地形活着 ⇒ 必须有有效相机或有效 clipmap 目标
##   B) 相机没了 ⇒ 地形必须已经停掉物理处理（Terrain3D 自己找不到
##      相机时也是这么干的：不找了就 set_physics_process(false)）
##
## 覆盖两轮：主菜单 → 比赛 → 返回主菜单 → 再开一局。
## 拆世界那个窗口最容易出问题，所以每个物理帧都查。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_terrain_camera.gd

const SETTLE_FRAMES := 5     ## 等主菜单建好
const BUILD_FRAMES := 130   ## 等世界生成完（_build_world 每个阶段 await 一帧）
const TEARDOWN_FRAMES := 30 ## 拆完之后再盯 30 帧

var _main: MainGame
var _frame := 0
var _phase := 0
var _bad := 0
var _first_bad := ""
var _terrain_seen := false
var _exit_code := 0


func _initialize() -> void:
	print("=== Terrain3D 相机门禁 ===")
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
			# 世界在生成中
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES:
				_check_world("第一轮")
				# 走玩家真实的路径：Esc 弹暂停菜单 → 点「返回主菜单」
				_main._pause_menu.open_pause()
				_click_pause("Main Menu")
				_phase = 3
		3:
			# 拆世界的窗口：地形应该很快就消失
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + TEARDOWN_FRAMES:
				if _find_terrain() != null:
					_fail("返回主菜单之后地形还留在树上")
				else:
					_ok("返回主菜单：地形干净地拆掉了")
				# 从主菜单再开一局
				_drive_menu()
				_phase = 4
		4:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + TEARDOWN_FRAMES + BUILD_FRAMES:
				_check_world("第二轮")
				_phase = 5
		5:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + TEARDOWN_FRAMES + BUILD_FRAMES + 30:
				_report()
				# 退出前把世界拆干净：直接 quit() 会留下一堆没释放的节点，
				# Godot 退出时会报「ObjectDB instances were leaked」。
				_main._return_to_main_menu()
				_phase = 6
		6:
			if _frame >= SETTLE_FRAMES + BUILD_FRAMES + TEARDOWN_FRAMES + BUILD_FRAMES + 30 + 5:
				quit(_exit_code)
				return true
	return false


func _physics_process(_delta: float) -> bool:
	if _phase >= 2:
		_watch()
	return false


## 每个物理帧都查一遍不变量
func _watch() -> void:
	var t3d := _find_terrain()
	if t3d == null:
		return
	_terrain_seen = true
	var cam := t3d.get_camera()
	var cam_ok := cam != null and is_instance_valid(cam)
	var tgt := t3d.get_clipmap_target()
	var tgt_ok := tgt != null and is_instance_valid(tgt)
	if not cam_ok and not tgt_ok:
		_bad_frame("地形活着，但既没有有效相机也没有有效 clipmap 目标")
		return
	# 相机没了、也没别的目标，却还在跑物理处理 —— 这正是那个报错
	if not cam_ok and not tgt_ok and t3d.is_physics_processing():
		_bad_frame("相机没了，地形还在跑物理处理（下一帧就会报 clipmap 错）")


## 世界建好之后：地形得有相机
func _check_world(tag: String) -> void:
	var t3d := _find_terrain()
	if t3d == null:
		_fail("%s：树上找不到地形节点" % tag)
		return
	var cam := t3d.get_camera()
	if cam == null or not is_instance_valid(cam):
		_fail("%s：地形没有有效相机" % tag)
		return
	_ok("%s：地形握着相机 %s" % [tag, str(cam)])


func _find_terrain() -> Terrain3D:
	if _main == null or not is_instance_valid(_main):
		return null
	for c in _main.get_children():
		if c is Terrain3D:
			return c as Terrain3D
	return null


func _bad_frame(why: String) -> void:
	_bad += 1
	if _first_bad == "":
		_first_bad = "f=%d %s" % [_frame, why]
		print("  ✗ f=%d %s" % [_frame, why])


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
	if not _terrain_seen:
		_fail("全程都没见到地形节点，门禁没意义")
	if _bad == 0:
		print(">>> ✓ 地形全程都有相机；相机没了的时候它也已经不再跑物理处理")
		_exit_code = 0
	else:
		print(">>> ✗ 抓到 %d 次问题，首个：%s" % [_bad, _first_bad])
		_exit_code = 1
