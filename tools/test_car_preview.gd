extends SceneTree
## 选车预览门禁：预览面板要跟着焦点换车。
##
## 为什么要有这个门禁：
##   预览面板是自己写的 3D 视口，跟按钮的焦点是两条独立的链路
##   （按钮 focus_entered → 回调 → show_car → 换网格）。
##   中间接错了（回调没接上、换的是上一台、换完没进视口），
##   界面上就变成「预览跟选中的车对不上」—— 截图能看出来，但没门禁盯着就没人看。
##
## 判据：
##   1. 选车页右边确实挂着预览面板
##   2. 进页时预览的是当前选中的车
##   3. 焦点移到别的车时，预览跟着换
##   4. 点车 = 选中它（打勾）并切预览，**不翻页**；翻页靠预览下面的「确定」
##   5. 预览里挂的是「只用来显示」的节点（没有物理）
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_car_preview.gd

const TIMEOUT_FRAMES := 600

var _menu: GameMenu
var _frame := 0
var _bad := 0
var _phase := 0
## 当前预览里挂着几台车（网格节点）
var _shown_models: Array = []


func _initialize() -> void:
	print("=== 选车预览门禁 ===")
	_menu = GameMenu.new()
	_menu.name = "MenuUnderTest"
	root.add_child(_menu)
	_phase = 1


func _process(_delta: float) -> bool:
	_frame += 1
	if _frame > TIMEOUT_FRAMES:
		print("  ✗ 门禁超时")
		quit(1)
		return true
	if _phase == 1:
		_phase = 2
		_run_checks()
		print("")
		if _bad == 0:
			print(">>> 选车预览门禁通过")
		else:
			print(">>> %d 项不合格" % _bad)
		quit(0 if _bad == 0 else 1)
		return true
	return false


func _run_checks() -> void:
	_menu.goto_page("car")

	# 1. 预览面板在不在
	var preview := _menu._car_preview
	if preview == null:
		_fail("选车页没有预览面板")
		return
	_ok("选车页右边挂着预览面板")

	# 2. 进页时预览的是当前选中的车
	var want_id := _menu._car_id
	var got := _preview_model_id(preview)
	if got != want_id:
		_fail("进选车页时预览的是 %s，当前选中的却是 %s" % [got, want_id])
		return
	_ok("进页时预览的就是当前选中的车（%s）" % want_id)

	# 3. 焦点移到别的车，预览要跟着换
	var buttons: Array = _menu._buttons[GameMenu.Page.CAR]
	var target_idx := -1
	for i in buttons.size():
		var spec_id := str(GameMenu.CARS[i]["id"])
		if spec_id != want_id:
			target_idx = i
			break
	if target_idx < 0:
		return
	var target_id := str(GameMenu.CARS[target_idx]["id"])
	(buttons[target_idx] as Button).grab_focus()
	# 焦点事件是同步的，show_car 也是同步的 —— 不需要等帧
	var got2 := _preview_model_id(preview)
	if got2 != target_id:
		_fail("焦点移到 %s 之后，预览还是 %s" % [target_id, got2])
		return
	_ok("焦点移到 %s，预览跟着换了" % target_id)

	# 4. 点车 = 选中它（打勾），不翻页
	var buttons2: Array = _menu._buttons[GameMenu.Page.CAR]
	var other_idx := -1
	for i in buttons2.size():
		if str(GameMenu.CARS[i]["id"]) != _menu._car_id:
			other_idx = i
			break
	if other_idx >= 0:
		var other_id := str(GameMenu.CARS[other_idx]["id"])
		(buttons2[other_idx] as Button).pressed.emit()
		if _menu._car_id != other_id:
			_fail("点了 %s，但选中的还是 %s" % [other_id, _menu._car_id])
			return
		if _menu.current_page() != GameMenu.Page.CAR:
			_fail("点车就翻页了（应该在 %d 页）" % GameMenu.Page.CAR)
			return
		var txt := (buttons2[other_idx] as Button).text
		if not txt.contains("✓"):
			_fail("选中的车 %s 后面没有打勾（文字是「%s」）" % [other_id, txt])
			return
		_ok("点 %s = 选中它（打勾），不翻页" % other_id)

	# 5. 预览里挂的是没有物理的显示节点
	var car := preview._car
	if car == null:
		_fail("预览里没有车")
		return
	for c in car.get_children():
		if c is VehicleBody3D:
			_fail("预览里挂了带物理的车（%s）—— 预览不该建物理车" % c.get_class())
			return
	_ok("预览里挂的是纯显示节点（没有 VehicleBody3D）")


## 从预览面板里读出当前是哪台车
##
## 面板只存了 CarModel，没存 id —— 靠网格反查太脆。
## CarModel.get_model 带缓存，同一个路径永远返回同一个实例，
## 直接比对象就行。
func _preview_model_id(preview) -> String:
	var model = preview._model
	if model == null:
		return "(空)"
	for c: Dictionary in GameMenu.CARS:
		if model == CarModel.get_model(str(c["model"])):
			return str(c["id"])
	return "(未知)"


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _fail(msg: String) -> void:
	print("  ✗ %s" % msg)
	_bad += 1
