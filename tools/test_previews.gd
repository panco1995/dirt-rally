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
	_check_paint_row()
	_check_random_paint()

	_check_map_preview()


## 车漆染色：车型表里点了漆的材质，预览里必须真的换掉了材质。
##
## 为什么要有这条：染色是按**材质名**匹配的（见 CarPaint）。
## 素材一旦改名，这个匹配就悄悄失配 —— 车又变回白模，界面上完全看不出来，
## 截图也不会天天截。顺便盯住「原材质不许被改」：导入的材质是共享资源，
## 改一处会把场上所有同款车一起染掉。
##
## 三台车的漆面结构不一样，判定也得分两种：
##   纯色漆面（RS6 没有贴图）→ 替换材质的颜色应该**就是目标色**
##   带贴图的漆面（911 / E30）→ 颜色是「目标色 ÷ 漆面基色」的因子，
##     而且因子可能大于 1（红底车染蓝）—— 白色就说明没归一化
##
## **车窗玻璃走另一套判定**：玻璃也被换过材质（半透明 + 镜面，见 CarGlass），
## 但玻璃不是漆面 —— 拿漆色去卡它会误报。分开判定之后，这条门禁顺手
## 盯住了玻璃：玻璃必须真的是半透明 + 镜面，而且一块都不能少
## （规则失配的话玻璃会静悄悄退回死灰板，界面上完全看不出来）。
func _check_paint() -> void:
	var checked := 0
	for c: Dictionary in GameMenu.CARS:
		if c.get("paint", {}).is_empty():
			continue
		var id := str(c["id"])
		# 用一个非原色的漆色来试（"original" 是故意不动材质的）
		var spec := CarPaint.build_spec(c, "miami")
		var model := CarModel.get_model(str(c["model"]), float(c.get("yaw", 0.0)))
		if model == null:
			_fail("%s 的车模载不进来" % id)
			return
		var before := _albedo_snapshot(model)
		var node := model.build_display_node(spec)
		var hit := 0
		var glass_hit := 0
		for child in node.get_children():
			var mi := child as MeshInstance3D
			if mi == null or mi.mesh == null:
				continue
			for s in mi.mesh.get_surface_count():
				var ov := mi.get_surface_override_material(s)
				if ov == null:
					continue
				var ovb := ov as BaseMaterial3D
				if ovb == null:
					_fail("%s 的替换材质不是 BaseMaterial3D" % id)
					return
				var base_mat := mi.mesh.surface_get_material(s)
				var base_name := base_mat.resource_name if base_mat != null else ""
				# 车窗玻璃：不是漆面，换的是半透明 + 镜面（见 CarGlass）
				if CarGlass.looks_like_glass(base_name):
					glass_hit += 1
					if ovb.transparency != BaseMaterial3D.TRANSPARENCY_ALPHA:
						_fail("%s 的玻璃不是半透明（素材里的玻璃是死灰板，必须换掉）" % id)
						return
					# 这里**不能拿 CarGlass.ALPHA 当期望值**：那是实现自己的常量，
					# 拿它比自己等于什么都没查（把 ALPHA 改成 1.0 照样通过）。
					# 玻璃要能透出内饰（太透像没装玻璃）、也不能不透明（死灰板），
					# 所以卡一个区间。
					var a := ovb.albedo_color.a
					if a <= 0.15 or a >= 0.85:
						_fail("%s 的玻璃透明度不对（要半透明 0.2~0.8，实际 %.2f）" % [id, a])
						return
					if ovb.roughness > 0.2:
						_fail("%s 的玻璃不够镜面（粗糙度 %.2f，应该 ≤ 0.2）" % [
							id, ovb.roughness])
						return
					continue
				hit += 1
				var baseb := base_mat as BaseMaterial3D
				var textured := baseb != null and baseb.albedo_texture != null
				if textured:
					if ovb.albedo_color.is_equal_approx(Color(1, 1, 1)):
						_fail("%s 的漆面因子还是白色（基色归一化没生效？）" % id)
						return
				else:
					if not ovb.albedo_color.is_equal_approx(spec["color"]):
						_fail("%s 的染色颜色不对（要 %s，实际 %s）" % [
							id, str(spec["color"]), str(ovb.albedo_color)])
						return
		if hit == 0:
			_fail("%s 配了车漆染色，但一个 surface 都没染上（材质名对不上？）" % id)
			return
		if glass_hit == 0:
			_fail("%s 一块玻璃都没换（材质名规则失配？玻璃会退回不透明的死灰板）" % id)
			return
		# 玻璃的**内层**（从车里往外看的那一面）也必须在：
		# 外层只画外侧（背面剔除），从驾驶座看过去整块玻璃不渲染 ——
		# 挡风玻璃和侧窗变成「直接通向外面」的洞，看着像车身缺了一块。
		# 内层静悄悄没了的话没人会报警，但驾驶座视角一眼就露馅。
		var inner_hit := 0
		for child in node.get_children():
			var mi := child as MeshInstance3D
			if mi == null:
				continue
			for sub in mi.get_children():
				var inner := sub as MeshInstance3D
				if inner == null or inner.mesh == null:
					continue
				for s2 in inner.mesh.get_surface_count():
					var m2 := inner.mesh.surface_get_material(s2) as BaseMaterial3D
					if m2 == null:
						continue
					if m2.cull_mode != BaseMaterial3D.CULL_FRONT:
						_fail("%s 的玻璃内层剔除模式不对（应为 CULL_FRONT，只画内侧）" % id)
						return
					# 内层要淡：0.5 的透明度会把前方路面压暗一半左右，开车看不清
					if m2.albedo_color.a > 0.35:
						_fail("%s 的玻璃内层太不透明（%.2f），会把前方路面压暗" % [
							id, m2.albedo_color.a])
						return
					inner_hit += 1
		if inner_hit == 0:
			_fail("%s 没有玻璃内层 —— 从驾驶座看，车窗是直接通向外面的洞" % id)
			return
		if _albedo_snapshot(model) != before:
			_fail("%s 的原始材质被改了（导入资源是共享的，改了会污染全场同款车）" % id)
			return
		checked += 1
	if checked == 0:
		_fail("没有任何车型配了车漆染色")
		return
	_ok("%d 台车的漆面材质都换对了，玻璃是半透明镜面（内层也在），原材质没被动过" % checked)


## 选车页的改漆栏：色板数量、默认选中第一个、点一下会不会记下来并让预览跟着换。
##
## **车漆不落盘**：玩家挑的颜色只在这次运行里有效，下次进游戏回到调色板第一个。
## 这条门禁守的就是这件事 —— 挑了颜色不能写进 settings.cfg。
func _check_paint_row() -> void:
	var swatches: Array = _menu._paint_swatches
	if swatches.size() != CarPaint.PALETTE.size():
		_fail("改漆栏应有 %d 个色板，实际 %d" % [CarPaint.PALETTE.size(), swatches.size()])
		return
	_ok("改漆栏有 %d 个色板" % swatches.size())

	# 默认：没挑过颜色时，选中的应该是调色板第一个（原色）。
	# 用户的要求是「下次进游戏默认第一个车漆」—— 所以三台车都得是第一个。
	var first_id := str((CarPaint.PALETTE[0] as Dictionary)["id"])
	for c: Dictionary in GameMenu.CARS:
		var def := str(CarPaint.paint_id_for(c, ""))
		if def != first_id:
			_fail("%s 的默认漆色是 %s，不是调色板第一个（%s）" % [
				str(c["id"]), def, first_id])
			return
	_ok("三台车的默认漆色都是调色板第一个（%s）" % first_id)

	# 色板跟的是**预览里那台车**（预览跟焦点走，可能跟选中的不是同一台）
	var car_id := _menu._preview_car_id
	if car_id.is_empty():
		_fail("没记下预览的是哪台车（色板不知道该显示谁的颜色）")
		return

	# 还没挑过颜色时，色板上按下的应该是第一个
	var first_btn: Button = null
	for sw in swatches:
		if str(sw["id"]) == first_id:
			first_btn = sw["button"] as Button
			break
	if first_btn == null:
		_fail("色板里找不到第一个颜色（%s）" % first_id)
		return
	if not first_btn.button_pressed:
		_fail("还没挑颜色，色板上按下的却不是第一个（%s）" % first_id)
		return
	_ok("没挑颜色时，色板选中的是第一个（%s）" % first_id)

	# 点一个跟当前不同、而且不是「原色」的颜色（原色是故意不动材质的，
	# 拿它试就查不出「预览有没有跟着换」）
	var old := _menu._chosen_paint(car_id)
	var target := ""
	for sw in swatches:
		var sid := str(sw["id"])
		if sid != old and sid != "original":
			target = sid
			break
	if target.is_empty():
		_fail("色板里找不到跟当前不同的颜色")
		return
	var btn: Button = null
	for sw in swatches:
		if str(sw["id"]) == target:
			btn = sw["button"] as Button
			break
	if btn == null:
		_fail("色板按钮没找到（%s）" % target)
		return

	# 点之前先记下磁盘上是什么：点完必须一模一样
	var disk_before := _disk_paint(car_id)
	btn.pressed.emit()
	if _menu._chosen_paint(car_id) != target:
		_fail("点了 %s，记下的却是 %s" % [target, _menu._chosen_paint(car_id)])
		_menu._paint_choice.erase(car_id)
		return
	_ok("点色板 = 记下来（%s → %s）" % [car_id, target])

	# **不能落盘**：挑了颜色也不能写进 settings.cfg
	if _disk_paint(car_id) != disk_before:
		_fail("挑完颜色写进了 settings.cfg（车漆不该落盘）")
		_menu._paint_choice.erase(car_id)
		return
	_ok("挑完颜色没有落盘（磁盘上还是 %s）" % ["空" if disk_before.is_empty() else disk_before])

	# 颜色是给预览里这台车挑的：它必须已经是选中的车，不然开跑的是另一台
	if _menu._car_id != car_id:
		_fail("给 %s 挑了颜色，选中的却是 %s" % [car_id, _menu._car_id])
		_menu._paint_choice.erase(car_id)
		return
	_ok("挑完颜色，预览里的车就是选中的车（%s）" % car_id)

	# 预览里的车漆必须真的换了（不是还画着老颜色）
	#
	# 只数**漆面**的 override：玻璃也换了材质（半透明 + 镜面），
	# 混进来数的话这条日志报的数字会虚高，看着像车漆换了一堆面。
	var preview_car := _menu._car_preview._car
	var hit := 0
	var car := _car_dict(car_id)
	var spec := CarPaint.build_spec(car, target) if not car.is_empty() else {}
	if preview_car != null:
		for child in preview_car.get_children():
			var mi := child as MeshInstance3D
			if mi == null or mi.mesh == null:
				continue
			for s in mi.mesh.get_surface_count():
				if mi.get_surface_override_material(s) == null:
					continue
				var mat := mi.mesh.surface_get_material(s)
				var mat_name := mat.resource_name if mat != null else ""
				if CarPaint.is_paint_material(mat_name, spec):
					hit += 1
	if not car.is_empty() and not car.get("paint", {}).is_empty() and target != "original" and hit == 0:
		_fail("色板点了 %s，但预览里一个漆面材质都没换" % target)
		_menu._paint_choice.erase(car_id)
		return
	_ok("预览里的车漆跟着换了（%d 个 surface）" % hit)

	# 还原：门禁不该把玩家的选择留在菜单状态里
	_menu._paint_choice.erase(car_id)
	_ok("门禁跑完把漆色还原了")


## AI 车的漆色是洗牌分配的：前 N 个必须互不相同（AI_COUNT 台 AI 车不重色），
## 而且每次洗出来的顺序不一样（不然每局都一样，就不叫随机了）。
func _check_random_paint() -> void:
	var legal := CarPaint.ids()
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var deck := CarPaint.shuffled_ids(rng)
	if deck.size() != legal.size():
		_fail("洗出来的漆色牌有 %d 张，调色板有 %d 个颜色" % [deck.size(), legal.size()])
		return
	for pid in deck:
		if not legal.has(str(pid)):
			_fail("漆色牌里有非法颜色 %s" % str(pid))
			return
	# AI 有 3 台（见 main.gd 的 AI_COUNT），8 色够每台都不同
	var n := mini(3, deck.size())
	var seen := {}
	for i in n:
		var pid := str(deck[i])
		if seen.has(pid):
			_fail("AI 车 %d 抽到的颜色 %s 跟前面那台重了" % [i, pid])
			return
		seen[pid] = true
	_ok("AI 车 %d 台颜色互不相同（%s）" % [n, ", ".join(PackedStringArray(seen.keys()))])

	# 洗两次不应该得到同一个顺序
	var again := CarPaint.shuffled_ids(rng)
	if again == deck:
		_fail("洗两次牌结果一样（等于没随机）")
		return
	_ok("每次洗牌结果不同")


## 磁盘上（settings.cfg）记着的漆色。读不到 / 没记过返回空串。
func _disk_paint(car_id: String) -> String:
	var cfg := ConfigFile.new()
	if cfg.load("user://settings.cfg") != OK:
		return ""
	return str(cfg.get_value("cars", "paint_" + car_id, ""))


## 车型表里按 id 找那一行
func _car_dict(id: String) -> Dictionary:
	for c: Dictionary in GameMenu.CARS:
		if str(c["id"]) == id:
			return c
	return {}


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
	for m: MapDef in MapLibrary.all():
		var spec := m.spec()
		var outline := TrackPath.outline_for(spec)
		var path := TrackPath.generate(spec)
		var op: PackedVector3Array = outline["points"]
		if path.points.size() != op.size():
			_fail("%s 的采样点数不一致：正式 %d，预览 %d" % [m.id, path.points.size(), op.size()])
			return
		var max_d := 0.0
		for i in path.points.size():
			var d := Vector2(path.points[i].x - op[i].x, path.points[i].z - op[i].z).length()
			max_d = maxf(max_d, d)
		if max_d > 0.001:
			_fail("%s 的预览路线跟正式赛道对不上：最大偏差 %.4f m" % [m.id, max_d])
			return
		# 分叉也要逐点一致（预览面板会把分叉画成另一条颜色的线）
		var ob: Array = outline["branches"]
		if ob.size() != path.branches.size():
			_fail("%s 的分叉条数不一致：正式 %d，预览 %d" % [m.id, path.branches.size(), ob.size()])
			return
		for bi in path.branches.size():
			var bp: PackedVector3Array = path.branches[bi].points
			var bop: PackedVector3Array = ob[bi]
			if bp.size() != bop.size():
				_fail("%s 的分叉 %d 点数不一致：正式 %d，预览 %d" % [m.id, bi, bp.size(), bop.size()])
				return
			for i in bp.size():
				var d2 := Vector2(bp[i].x - bop[i].x, bp[i].z - bop[i].z).length()
				max_d = maxf(max_d, d2)
		if max_d > 0.001:
			_fail("%s 的分叉预览跟正式赛道对不上：最大偏差 %.4f m" % [m.id, max_d])
			return
	_ok("%d 张图的预览路线（主线 + 分叉）跟正式赛道逐点一致（偏差 0 m）" % MapLibrary.all().size())

	# 点图 = 选中它（打勾），不开赛
	var buttons: Array = _menu._buttons[GameMenu.Page.MAP]
	var maps := MapLibrary.all()
	var target_idx := -1
	for i in buttons.size():
		if str(maps[i].id) != _menu._map_id:
			target_idx = i
			break
	if target_idx < 0:
		return
	var target_id := str(maps[target_idx].id)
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
	var shown = preview._shown_map
	if shown == null:
		return "(空)"
	for m: MapDef in MapLibrary.all():
		if str(shown.id) == str(m.id):
			return str(m.id)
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
