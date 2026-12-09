extends SceneTree
## 菜单预览门禁：选车页的车模预览、选地图页的路线预览。
##
## 为什么要有这个门禁：
##   预览面板是自己写的 3D 视口，跟按钮的焦点是两条独立的链路
##   （按钮 focus_entered → 回调 → show_car → 换网格）。
##   中间接错了（回调没接上、换的是上一台、换完没进视口），
##   界面上就变成「预览跟选中的车对不上」—— 截图能看出来，但没门禁盯着就没人看。
##
## 判据：
##   选车页
##   1. 选车页右边确实挂着预览面板
##   2. 进页时预览的是当前选中的车
##   3. 焦点移到别的车时，预览跟着换
##   4. 点车 = 选中它（打勾）并切预览，**不翻页**；翻页靠预览下面的「确定」
##   5. 预览里挂的是「只用来显示」的节点（没有物理）
##
##   选地图页
##   6. 地图页右边挂着路线预览
##   7. 进页时预览的是当前选中的地图的路线
##   8. 点图 = 选中它（打勾）并切预览，**不开赛**；开赛靠「确定」
##   9. 预览画出来的路线跟正式赛道**逐点一致**（主线 + 分叉都算）
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_previews.gd

const TIMEOUT_FRAMES := 600

var _menu: GameMenu
var _frame := 0
var _bad := 0
var _phase := 0


func _initialize() -> void:
	print("=== 菜单预览门禁 ===")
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
			print(">>> 菜单预览门禁通过")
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
		# 「选中」用按钮的按下态表示（不是文字后面的「✓」）
		var sel := buttons2[other_idx] as Button
		if not sel.button_pressed:
			_fail("选中的车 %s 没有按下态" % other_id)
			return
		for i in buttons2.size():
			if i == other_idx:
				continue
			if (buttons2[i] as Button).button_pressed:
				_fail("只有一台车该是选中态，但第 %d 项也是按下的" % i)
				return
		_ok("点 %s = 选中它（按下态），不翻页" % other_id)

	# 5. 预览里挂的是没有物理的显示节点
	var car := preview._car
	if car == null:
		_fail("预览里没有车")
		return
	for c in car.get_children():
		if c is RigidBody3D:
			_fail("预览里挂了带物理的车（%s）—— 预览不该建物理车" % c.get_class())
			return
	_ok("预览里挂的是纯显示节点（没有 RigidBody3D）")

	# 6. 车漆染色
	_check_paint()

	_check_map_preview()


## 车漆染色：车型表里点了漆的材质，预览里必须真的换掉了材质。
##
## 为什么要有这条：染色是按**材质名**匹配的（见 CarPaint）。
## 素材一旦改名，这个匹配就悄悄失配 —— 车又变回白模，界面上完全看不出来，
## 截图也不会天天截。顺便盯住「原材质不许被改」：导入的材质是共享资源，
## 改一处会把场上所有同款车一起染掉。
func _check_paint() -> void:
	var checked := 0
	for c: Dictionary in GameMenu.CARS:
		var spec: Dictionary = c.get("paint", {})
		if spec.is_empty():
			continue
		var id := str(c["id"])
		var want_color: Color = spec.get("color", Color(1, 1, 1))
		var model := CarModel.get_model(str(c["model"]), float(c.get("yaw", 0.0)))
		if model == null:
			_fail("%s 的车模载不进来" % id)
			return
		var before := _albedo_snapshot(model)
		var node := model.build_display_node(spec)
		var hit := 0
		for child in node.get_children():
			var mi := child as MeshInstance3D
			if mi == null or mi.mesh == null:
				continue
			for s in mi.mesh.get_surface_count():
				var ov := mi.get_surface_override_material(s)
				if ov == null:
					continue
				hit += 1
				var ovb := ov as BaseMaterial3D
				if ovb == null or not ovb.albedo_color.is_equal_approx(want_color):
					_fail("%s 的染色颜色不对（要 %s，实际 %s）" % [
						id, str(want_color), str(ovb.albedo_color if ovb != null else Color.BLACK)])
					return
		if hit == 0:
			_fail("%s 配了车漆染色，但一个 surface 都没染上（材质名对不上？）" % id)
			return
		if _albedo_snapshot(model) != before:
			_fail("%s 的原始材质被改了（导入资源是共享的，改了会污染全场同款车）" % id)
			return
		checked += 1
	if checked == 0:
		_fail("没有任何车型配了车漆染色")
		return
	_ok("%d 台带染色的车：漆面材质换对了，原材质没被动过" % checked)


## 把车身上每个 surface 的原始反照率颜色按顺序拍一张快照（用来比「有没有被改」）
func _albedo_snapshot(model: CarModel) -> Array:
	var out: Array = []
	for part: Dictionary in model.body_parts:
		var mesh: Mesh = part["mesh"]
		for s in mesh.get_surface_count():
			var mat := mesh.surface_get_material(s)
			var bm := mat as BaseMaterial3D
			out.append(bm.albedo_color if bm != null else Color.BLACK)
	return out


## 选地图页的路线预览
func _check_map_preview() -> void:
	_menu.goto_page("map")
	var preview := _menu._map_preview
	if preview == null:
		_fail("选地图页没有路线预览面板")
		return
	_ok("选地图页右边挂着路线预览面板")

	# 进页时预览的是当前选中的地图
	var want_id := _menu._map_id
	var got := _preview_map_id(preview)
	if got != want_id:
		_fail("进选地图页时预览的是 %s，当前选中的却是 %s" % [got, want_id])
		return
	_ok("进页时预览的就是当前选中的图（%s）" % want_id)

	# 预览画出来的路线必须跟正式建出来的赛道**逐点一致**
	#
	# 光看点数不够 —— 点数一样但位置不同的话，预览画的就不是那条赛道。
	# 这里把正式赛道也生成一遍，逐点比 xz。
	for m: Dictionary in GameMenu.MAPS:
		var seed_v := int(m["seed"])
		var spec := TrackPath.spec_of(m)
		var outline := TrackPath.outline_for(spec)
		var field := TerrainField.new(seed_v, float(m["rim_start"]), float(m["rim_width"]))
		var path := TrackPath.generate(field, spec)
		var op: PackedVector3Array = outline["points"]
		if path.points.size() != op.size():
			_fail("%s 的采样点数不一致：正式 %d，预览 %d" % [m["id"], path.points.size(), op.size()])
			return
		var max_d := 0.0
		for i in path.points.size():
			var d := Vector2(path.points[i].x - op[i].x, path.points[i].z - op[i].z).length()
			max_d = maxf(max_d, d)
		if max_d > 0.001:
			_fail("%s 的预览路线跟正式赛道对不上：最大偏差 %.4f m" % [m["id"], max_d])
			return
		# 分叉也要逐点一致（预览面板会把分叉画成另一条颜色的线）
		var ob: Array = outline["branches"]
		if ob.size() != path.branches.size():
			_fail("%s 的分叉条数不一致：正式 %d，预览 %d" % [m["id"], path.branches.size(), ob.size()])
			return
		for bi in path.branches.size():
			var bp: PackedVector3Array = path.branches[bi].points
			var bop: PackedVector3Array = ob[bi]
			if bp.size() != bop.size():
				_fail("%s 的分叉 %d 点数不一致：正式 %d，预览 %d" % [m["id"], bi, bp.size(), bop.size()])
				return
			for i in bp.size():
				var d2 := Vector2(bp[i].x - bop[i].x, bp[i].z - bop[i].z).length()
				max_d = maxf(max_d, d2)
		if max_d > 0.001:
			_fail("%s 的分叉预览跟正式赛道对不上：最大偏差 %.4f m" % [m["id"], max_d])
			return
	_ok("三张图的预览路线（主线 + 分叉）跟正式赛道逐点一致（偏差 0 m）")

	# 点图 = 选中它（打勾），不开赛
	var buttons: Array = _menu._buttons[GameMenu.Page.MAP]
	var target_idx := -1
	for i in buttons.size():
		if str(GameMenu.MAPS[i]["id"]) != _menu._map_id:
			target_idx = i
			break
	if target_idx < 0:
		return
	var target_id := str(GameMenu.MAPS[target_idx]["id"])
	(buttons[target_idx] as Button).pressed.emit()
	if _menu._map_id != target_id:
		_fail("点了 %s，但选中的还是 %s" % [target_id, _menu._map_id])
		return
	if _menu.current_page() != GameMenu.Page.MAP:
		_fail("点地图就开赛了（应该在选地图页）")
		return
	var sel := buttons[target_idx] as Button
	if not sel.button_pressed:
		_fail("选中的图 %s 没有按下态" % target_id)
		return
	for i in buttons.size():
		if i == target_idx:
			continue
		if (buttons[i] as Button).button_pressed:
			_fail("只有一张图该是选中态，但第 %d 项也是按下的" % i)
			return
	_ok("点 %s = 选中它（按下态），不开赛" % target_id)


## 从预览面板里读出当前是哪张图
func _preview_map_id(preview) -> String:
	var spec = preview._shown_spec
	if spec == null:
		return "(空)"
	for m: Dictionary in GameMenu.MAPS:
		if int(spec["seed"]) == int(m["seed"]):
			return str(m["id"])
	return "(未知)"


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
		if model == CarModel.get_model(str(c["model"]), float(c.get("yaw", 0.0))):
			return str(c["id"])
	return "(未知)"


func _ok(msg: String) -> void:
	print("  ✓ %s" % msg)


func _fail(msg: String) -> void:
	print("  ✗ %s" % msg)
	_bad += 1
