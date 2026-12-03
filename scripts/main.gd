class_name MainGame
extends Node3D
## 越野狂飙 —— 主流程：程序化生成世界 -> 组装车辆 -> 比赛流程。

const TOTAL_LAPS := 3
const GATE_COUNT := 10
const AI_COUNT := 3
## 加载阶段总数（进度条按这个算百分比）
const STAGE_TOTAL := 8

## 当前地图的几何参数。
##
## 以前这几个是 const，被 10 处直接引用，等于「一张地图焊死在代码里」。
## 现在从 GameMenu.MAPS 里按菜单选择的 id 查表，赋值给这几个成员变量。
## 默认值 = 沙漠图，保证 --nomenu 直连（无头门禁）走的是同一条参数路径。
var map_id := "desert"
var _seed := 20260901
var _world_size := 320.0
var _track_radius := 95.0
var _rim_start := 126.0
var _rim_width := 70.0

var lib: MaterialLib
var field: TerrainField
var path: TrackPath
var world: Dictionary = {}
var race: RaceManager
var hud: RaceHUD
var camera: CameraRig
var player: RallyCar
var ai_cars: Array[RallyCar] = []
var ai_drivers: Array[AIDriver] = []
var gates: Array[Area3D] = []
var audio: EngineAudio
var sfx: AudioFx
var _last_checkpoint := Vector3.ZERO
var _last_yaw := 0.0
var _player_progress := 0.0
var _player_idx := 0
var _progress_timer := 0.0
var _loading_screen: LoadingScreen = null
var _loading_layer: CanvasLayer
var _stage_index := 0      ## 已经走了几个加载阶段（算进度条用）
var _shot_path := ""
var _shot_delay := 6.0
var _demo_autopilot := false
var _dbg_timer := 0.0
var _no_shadow := false
var _no_props := false
var _no_gates := false
var _pick := Vector2i(-1, -1)
## 每类道具的实例变换（门禁 / 调试用）。
## 为什么要单独存：headless 下 MultiMesh 的实例变换**写进去读不回来**
##   （Dummy 渲染服务器不存变换数据，get_instance_transform 恒返回单位变换），
##   所以道具碰撞门禁不能靠读 MultiMesh 来定位道具。
var prop_spots: Dictionary = {}
## 类型表里登记了的所有道具名（含一个实例都没撒出来的）。
## 门禁用它交叉检查：登记了就**必须**在地图上存在，一条都没有就是配置写错了。
var prop_types_seen: Array[String] = []
var _demo_driver: AIDriver = null
var _flip_hint_shown := false
var _menu: GameMenu = null
var _menu_layer: CanvasLayer = null   ## 主菜单那一层：拆世界时要留着它
var _pause_menu: GameMenu = null     ## 暂停菜单（主菜单那套，Mode.PAUSE）
var _skip_menu := false        ## 测试 / 调试直连：跳过主菜单直接进游戏
var _no_menu := false          ## --nomenu：显式跳过主菜单（无头全量门禁用）
var _force_menu := false       ## --menu：即使有 --shot 也显示菜单（用来截菜单图）
var _menu_page := ""           ## --menupage <页名>：菜单直接打开某一页（截图 / 调试用）
var _menu_capture := ""       ## --menucapture <动作>：进控制页并直接开始捕获该动作的按键
var _menu_capture_slot := 0   ## --menucapture 的槽位（0 = 绑定1，1 = 绑定2）
var _open_pause := false      ## --pause：世界建好就把暂停菜单弹出来（调试 / 截图用）
var _selection: Dictionary = {} ## 菜单里选好的模式 / 车 / 地图 / 难度
var car_id := "suv"         ## 玩家开的车（GameMenu.CARS 的 id）
var _map_barrier := "fence" ## 赛道两侧拦车的东西：fence = 木栅栏（可撞断）/ railing = 铁栅栏（撞不烂）
var _car_model: CarModel = null  ## 玩家车模（AI 的车模在 _build_cars 里现取）
var _car_path := ""              ## 玩家车模路径（_apply_car 填）
var _car_convention := CarModel.Convention.FBX  ## 车模坐标系约定（FBX 要翻转，GAME 不用）


func _ready() -> void:
	_parse_cmdline()
	_apply_window_title()
	if _skip_menu:
		await _build_world()
		_enable_pause()
		if _open_pause and _pause_menu:
			_pause_menu.open_pause()
	else:
		_setup_menu()
	if _pick.x >= 0:
		_pick_at(_pick)
	if _shot_path != "":
		_capture_shot()


## 主菜单：先出菜单，玩家选完再构建世界
func _setup_menu() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 20
	add_child(layer)
	_menu_layer = layer
	_menu = GameMenu.new()
	_menu.name = "GameMenu"
	layer.add_child(_menu)
	_menu.start_game.connect(_on_menu_start)
	_menu.quit_game.connect(func() -> void: get_tree().quit())
	_menu.language_changed.connect(_on_language_changed)
	if not _menu_page.is_empty():
		_menu.goto_page(_menu_page)
	if not _menu_capture.is_empty():
		_menu.goto_page("controls")
		_menu._begin_capture(_menu_capture, _menu_capture_slot)


## 菜单里选完「模式 / 车 / 地图」后进游戏
func _on_menu_start(config: Dictionary) -> void:
	_selection = config
	if _menu:
		_menu.set_loading(true)
	await _build_world()
	if _menu:
		_menu.visible = false
	_enable_pause()


## 按菜单选的地图 id 套用几何参数。
##
## 为什么要有这个函数而不是直接在 _build_world 里查表：
##   1) 地图 id 可能来自旧存档 / 测试脚本 / 命令行，需要兜底到第一张图；
##   2) 无头门禁走 --nomenu，_selection 是空字典，必须有一条确定的回落路径，
##      否则门禁跑的是「未初始化的参数」，测出来的东西没有意义；
##   3) 参数之间的耦合（见 GameMenu.MAPS 的注释）集中在这里校验一次。
func _apply_map(id: String) -> void:
	var chosen: Dictionary = GameMenu.MAPS[0]
	for m: Dictionary in GameMenu.MAPS:
		if str(m["id"]) == id:
			chosen = m
			break
	map_id = str(chosen["id"])
	_seed = int(chosen["seed"])
	_world_size = float(chosen["world_size"])
	_track_radius = float(chosen["track_radius"])
	_rim_start = float(chosen["rim_start"])
	_rim_width = float(chosen["rim_width"])
	_map_barrier = str(chosen.get("barrier", "fence"))
	# 参数耦合自检：赛道的最外圈（基准半径 × 1.24 的随机上限）必须留在
	# 山脊起点以内，山脊起点又必须留在世界边界以内。违反的话会生出一张
	# 「赛道插进山体」或「山脊被裁掉」的图，而且不报错 —— 只能靠这里拦。
	var track_outer := _track_radius * 1.24
	if track_outer >= _rim_start:
		push_error("地图 %s 参数不合理：赛道最外圈 %.1f m 顶到了山脊起点 %.1f m" % [
			map_id, track_outer, _rim_start])
	if _rim_start + _rim_width > _world_size * 0.5 + _rim_width * 0.5:
		push_warning("地图 %s：山脊（%.1f + %.1f）超出世界半宽 %.1f，外圈会被裁掉" % [
			map_id, _rim_start, _rim_width, _world_size * 0.5])


## 选定玩家开哪台车。
##
## 这里只记 id 和车模路径，**不载入车模** —— 拆网格要几百毫秒，
## 放在加载阶段里做，玩家看到的是进度条而不是卡顿。
## 未知 id 回落到第一台（跟 _apply_map 一样）。
func _apply_car(id: String) -> void:
	var chosen: Dictionary = GameMenu.CARS[0]
	for c: Dictionary in GameMenu.CARS:
		if str(c["id"]) == id:
			chosen = c
			break
	car_id = str(chosen["id"])
	_car_path = str(chosen["model"])
	_car_convention = CarModel.convention_from_name(str(chosen.get("convention", "fbx")))


## AI 拿第几台车（避开玩家那台，从下一台开始轮着取）
func _ai_car_spec(i: int) -> Dictionary:
	var n := GameMenu.CARS.size()
	var start := 0
	for j in n:
		if str(GameMenu.CARS[j]["id"]) == car_id:
			start = j + 1
			break
	return GameMenu.CARS[(start + i) % n]


## 构建世界并开赛（菜单路径与测试直连共用）
func _build_world() -> void:
	# 从主菜单再开一局时，上一局的世界已经被拆掉了，但几个数组里可能还留着
	# 已释放的节点引用 —— 不清的话检查点会变成 20 个、AI 会变成 6 台。
	gates.clear()
	ai_cars.clear()
	ai_drivers.clear()
	prop_spots.clear()
	prop_types_seen.clear()
	_apply_map(_selection.get("map", "") as String)
	_apply_car(_selection.get("car", "") as String)
	# 加载页两种路径都要有：从主菜单进来时它盖在主菜单上面，
	# 直接起（--nomenu）时它就是唯一的界面。
	_setup_loading()
	await _stage(I18n.t("load.textures"))
	lib = MaterialLib.new(_seed)
	await _stage(I18n.t("load.path"))
	field = TerrainField.new(_seed, _rim_start, _rim_width)
	path = TrackPath.generate(field, _seed, 420, _track_radius)
	_make_race()
	await _stage(I18n.t("load.terrain"))
	world = WorldGen.build_terrain(field, path, lib, _world_size)
	await _stage(I18n.t("load.road"))
	_build_terrain()
	await _stage(I18n.t("load.props"))
	_build_props()
	await _stage(I18n.t("load.gates"))
	_build_gates()
	await _stage(I18n.t("load.cars"))
	_build_cars()
	await _stage(I18n.t("load.ready"))
	_build_environment()
	_build_hud()
	_setup_pause_menu()
	# 加载完了不直接开赛：让玩家看一眼、按任意键开始
	await _wait_for_start()
	if _loading_layer:
		_loading_layer.queue_free()
		_loading_layer = null
		_loading_screen = null
	_start_race()


## 加载完之后的「按任意键开始」。
##
## 等待期间把树冻住：不然车会在加载界面底下溜走，倒计时也会自己走完。
## 加载页是 PROCESS_MODE_ALWAYS，暂停的树照样收得到按键。
func _wait_for_start() -> void:
	if _loading_screen == null:
		return
	get_tree().paused = true
	_loading_screen.set_progress(1.0)
	_loading_screen.wait_for_start()
	await _loading_screen.start_requested
	get_tree().paused = false


# ---------------------------------------------------------------- 暂停菜单

## 建暂停菜单（游戏中按 Esc 弹出）。
##
## 用的是主菜单那套 GameMenu（Mode.PAUSE）：页面、按钮、样式都是同一份代码，
## 暂停菜单和设置页不会长得不一样 —— 之前暂停菜单自己画了一套按钮，
## 和设置页摆在一起一眼就看出是两套东西。
##
## 放在世界生成完之后：玩家在加载的间隙按 Esc 不该弹出一个「暂停」——
## 那时候比赛还没开始，暂停没有意义。
func _setup_pause_menu() -> void:
	if _pause_menu != null:
		return
	var layer := CanvasLayer.new()
	# 比主菜单（20）高，也比 HUD（5）高：暂停菜单是当下最上层的东西。
	layer.layer = 30
	add_child(layer)
	_pause_menu = GameMenu.new()
	# mode 必须在进树之前设好：_ready 才知道该搭哪一套页面。
	_pause_menu.mode = GameMenu.Mode.PAUSE
	_pause_menu.name = "PauseMenu"
	layer.add_child(_pause_menu)
	_pause_menu.pause_action.connect(_on_pause_action)
	_pause_menu.opened.connect(_on_pause_opened)
	_pause_menu.language_changed.connect(_on_language_changed)


## 允许 Esc 打开暂停菜单。主菜单还开着的时候不能开 ——
## 那时候主菜单自己就要处理 Esc（返回上一层）。
func _enable_pause() -> void:
	if _pause_menu:
		_pause_menu.can_open = true


## 暂停菜单弹出来时清掉 HUD 的临时提示：
## 提示文字画在屏幕正中偏下，和暂停菜单的按钮叠在一起很难看。
func _on_pause_opened() -> void:
	if hud:
		hud.clear_messages()


## 暂停页 / 结算页的动作。菜单只发信号，具体怎么做是游戏流程的事。
func _on_pause_action(action: int) -> void:
	match action:
		GameMenu.PauseAction.RESUME:
			_pause_menu.close_menu()
		GameMenu.PauseAction.RESTART:
			# 先解除暂停再重开：倒计时靠 _process 推进，暂停着它是不会走的。
			_pause_menu.close_menu()
			_restart()
		GameMenu.PauseAction.MAIN_MENU:
			_pause_menu.close_menu()
			_return_to_main_menu()


## 返回主菜单：把整个世界拆掉，主菜单重新露出来
func _return_to_main_menu() -> void:
	_teardown_world()
	if _menu:
		# 上一局开赛时 set_loading(true) 把按钮全禁用了，这里放开
		_menu.set_loading(false)
		_menu.visible = true
		_menu.goto_page("main")
		# 暂停菜单那边可能刚换过语言，主菜单的文字要跟着重刷
		_menu._refresh_texts()


## 窗口标题跟着界面语言走
func _apply_window_title() -> void:
	if DisplayServer.get_name() == "headless":
		return
	DisplayServer.window_set_title(I18n.t("game.title"))


## 换了语言：窗口标题跟着改
func _on_language_changed(_code: String) -> void:
	_apply_window_title()


## 把整个玩法世界拆掉：地形、道具、检查点、车辆、AI、HUD、相机、音效、环境光 ——
## 这些都是 main 的直接子节点，只有主菜单那一层要留下。
##
## 用的是 queue_free 而不是 free：这里是在输入回调里触发的，
## 立刻释放节点可能撞上正在处理的物理回调。
func _teardown_world() -> void:
	get_tree().paused = false
	for c in get_children():
		if _menu_layer != null and c == _menu_layer:
			continue
		c.queue_free()
	# 引用全部作废：这些节点这一帧之后才真正释放，
	# 但数组里的引用再留着，下一局 _build_world 就会往里追加。
	gates.clear()
	ai_cars.clear()
	ai_drivers.clear()
	prop_spots.clear()
	prop_types_seen.clear()
	_demo_driver = null
	_flip_hint_shown = false
	_player_idx = 0
	hud = null
	camera = null
	audio = null
	sfx = null
	race = null
	player = null
	world = {}
	_pause_menu = null


## 调试：屏幕坐标拾取，看射线打到了什么
func _pick_at(px: Vector2i) -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		print("[pick] 没有相机")
		return
	var from := cam.project_ray_origin(Vector2(float(px.x), float(px.y)))
	var dir := cam.project_ray_normal(Vector2(float(px.x), float(px.y)))
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(from, from + dir * 2000.0)
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		print("[pick] (%d,%d) 未命中任何东西" % [px.x, px.y])
		return
	var col: Object = hit["collider"]
	var pos: Vector3 = hit["position"]
	print("[pick] (%d,%d) 命中 %s (%s)  位置=%s  法线=%s  距离=%.1f" % [
		px.x, px.y, col.get_class(), col.name, str(pos), str(hit["normal"]), from.distance_to(pos)])
	if col is MeshInstance3D:
		var mi := col as MeshInstance3D
		print("       mesh=%s 材质=%s" % [str(mi.mesh), str(mi.get_surface_override_material(0))])
	elif col is MultiMeshInstance3D:
		print("       MultiMeshInstance3D")
	get_tree().quit()


## 命令行里带了 -s / --script 就说明是无头脚本在跑
func _has_script_arg() -> bool:
	for a in OS.get_cmdline_args():
		if a == "-s" or a == "--script":
			return true
	return false


## 调试用：延时截图后退出
func _capture_shot() -> void:
	# 计时器要 process_always：加载页等玩家按键时树是暂停的，
	# 暂停时 process_frame 不一定会发，等不到就卡住，截图永远出不来。
	await get_tree().create_timer(_shot_delay, true).timeout
	await get_tree().create_timer(0.1, true).timeout
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(_shot_path)
	print("[shot] saved=%s err=%d" % [_shot_path, err])
	get_tree().quit()


# ---------------------------------------------------------------- 构建流程

## 命令行参数：--shot <输出路径> [延迟秒] [--autodrive]
func _parse_cmdline() -> void:
	var args := OS.get_cmdline_args()
	for i in args.size():
		if args[i] == "--shot":
			if i + 1 < args.size():
				_shot_path = args[i + 1]
			if i + 2 < args.size() and args[i + 2].is_valid_float():
				_shot_delay = float(args[i + 2])
			_demo_autopilot = true
		elif args[i] == "--autodrive":
			_demo_autopilot = true
		elif args[i] == "--pick" and i + 1 < args.size():
			var parts := args[i + 1].split(",")
			if parts.size() == 2:
				_pick = Vector2i(int(parts[0]), int(parts[1]))
		elif args[i] == "--nogates":
			_no_gates = true
		elif args[i] == "--noprops":
			_no_props = true
		elif args[i] == "--noshadow":
			_no_shadow = true
		elif args[i] == "--menu":
			_force_menu = true
		elif args[i] == "--nomenu":
			_no_menu = true
		elif args[i] == "--map" and i + 1 < args.size():
			# 直接指定地图 id（跳过菜单）。配合 --nomenu 用来单独验证某张图，
			# 也方便 CI 逐张跑。未知 id 会在 _apply_map 里回落到第一张图。
			_selection["map"] = args[i + 1]
			i += 1
		elif args[i] == "--view" and i + 1 < args.size():
			# 直接指定视角 id（chase / close / hood / cockpit / far / side / top）
			# 配合 --shot 用来逐个视角截图核对
			_selection["view"] = args[i + 1]
			i += 1
		elif args[i] == "--car" and i + 1 < args.size():
			# 直接指定车型 id（跳过菜单）。配合 --nomenu 用来单独验证某台车。
			# 未知 id 会在 _apply_car 里回落到第一台。
			_selection["car"] = args[i + 1]
			i += 1
		elif args[i] == "--menupage" and i + 1 < args.size():
			_menu_page = args[i + 1]
			i += 1
			_force_menu = true
		elif args[i] == "--menucapture" and i + 1 < args.size():
			_menu_capture = args[i + 1]
			i += 1
			# 可选的槽位号：--menucapture throttle 1
			if i + 1 < args.size() and args[i + 1].is_valid_int():
				_menu_capture_slot = int(args[i + 1])
				i += 1
			_force_menu = true
		elif args[i] == "--pause":
			# 调试 / 截图用：世界建好就把暂停菜单弹出来
			_open_pause = true
	# 无头脚本模式（-s / --script）、显式 --nomenu 与调试模式（--shot / --autodrive / --pick）
	# 都直接进游戏，不弹菜单 —— 否则无头测试会卡在菜单上。
	_skip_menu = (_no_menu or _has_script_arg() or _demo_autopilot or _pick.x >= 0) and not _force_menu
	if _shot_path != "":
		print("[shot] 截图模式: %s (延迟 %.1fs)" % [_shot_path, _shot_delay])


## 加载界面：标题 + 动态进度条 + 阶段文案。
##
## 层号 40：比主菜单（20）和暂停菜单（30）都高 ——
## 从主菜单点「开始游戏」之后，加载页要盖住整个主菜单。
func _setup_loading() -> void:
	if _loading_layer:
		return
	_loading_layer = CanvasLayer.new()
	_loading_layer.layer = 40
	add_child(_loading_layer)
	_loading_screen = LoadingScreen.new()
	_loading_screen.name = "LoadingScreen"
	_loading_layer.add_child(_loading_screen)



## 推进一个加载阶段。进度条只改目标值，显示值平滑追过去。
func _stage(text: String) -> void:
	_stage_index += 1
	if _loading_screen:
		_loading_screen.set_stage(text)
		_loading_screen.set_progress(float(_stage_index) / float(STAGE_TOTAL))
	await get_tree().process_frame


func _build_terrain() -> void:
	var body := StaticBody3D.new()
	body.name = "Terrain"
	body.collision_layer = 1
	body.collision_mask = 1
	var col := CollisionShape3D.new()
	col.shape = world["shape"]
	body.add_child(col)
	var mi := MeshInstance3D.new()
	mi.name = "TerrainMesh"
	mi.mesh = world["mesh"]
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	body.add_child(mi)
	add_child(body)
	# 路面已并入地形网格（泥土面），与碰撞高度场完全同面，无需额外的路面带


func _build_props() -> void:
	if _no_props:
		return
	var heights: PackedFloat32Array = world["heights"]
	var res: int = world["res"]

	# 道具的视觉（MultiMesh）与碰撞体来自同一批实例变换 ——
	# 之前道具只有视觉没有碰撞，车撞上去直接穿过去，轮胎墙这种护栏形同虚设。
	#
	# 这里只遍历类型表：加一类道具只改 PropFactory.prop_types()，不碰这个函数。
	# 视觉 / 碰撞 / prop_spots 三者由同一份变换生成，不可能再漏掉某一条
	# （以前漏掉 prop_spots 的话，碰撞门禁就找不到这类道具）。
	for spec: Dictionary in PropFactory.prop_types(lib, _seed, _world_size, heights, res, path, _map_barrier):
		var nm: String = spec["name"]
		prop_types_seen.append(nm)
		var spots: Dictionary = (spec["place"] as Callable).call()
		var xforms: Array = spots["xforms"]
		if xforms.is_empty():
			continue
		var mesh: ArrayMesh = (spec["mesh"] as Callable).call()
		var mi := PropFactory.make_multimesh(mesh, xforms, spots["cols"])
		mi.name = nm
		add_child(mi)
		var body := PropFactory.make_collision_body(nm + "Colliders", xforms, spec["shape"])
		add_child(body)
		# 可撞断的道具（开放赛道的木栅栏）：撞得够狠能撞断，断掉的那段消失，车冲出去
		if spec.get("breakable", false):
			var outward: PackedVector3Array = spots.get("outward", PackedVector3Array())
			add_child(PropFactory.make_breakable(mi, body, xforms, outward))
		prop_spots[nm] = xforms


## 取某点处的地形高度（网格插值，仅供一般查询）
func _ground_y(x: float, z: float) -> float:
	return WorldGen.sample_height(world["heights"], world["res"], _world_size, x, z)


## 取某点处的「真实碰撞面」高度（放车用）。
## 网格插值比三角化后的碰撞面低两三百毫米，车按那个高度放会出生即陷地。
func _place_y(x: float, z: float) -> float:
	var space := get_world_3d().direct_space_state
	return WorldGen.place_height(space, world["heights"], world["res"], _world_size, x, z)


func _build_gates() -> void:
	if _no_gates:
		return
	var gate_mesh := _build_gate_mesh()
	var n := path.sample_count
	var step := n / GATE_COUNT
	for i in GATE_COUNT:
		var idx := (i * step) % n
		var p := path.points[idx]
		var tan := path.tangent_at(idx)
		var right := tan.cross(Vector3.UP).normalized()
		var basis := Basis(right, Vector3.UP, -tan)

		var gate := Area3D.new()
		gate.name = "Gate%d" % i
		gate.collision_layer = 0
		gate.collision_mask = 1
		gate.monitoring = true
		gate.global_transform = Transform3D(basis, p)
		var shape := BoxShape3D.new()
		shape.size = Vector3(14.0, 7.0, 3.0)
		var cs := CollisionShape3D.new()
		cs.shape = shape
		cs.position = Vector3(0, 2.6, 0)
		gate.add_child(cs)
		var mi := MeshInstance3D.new()
		mi.mesh = gate_mesh
		gate.add_child(mi)
		gate.body_entered.connect(_on_gate_entered.bind(i))
		add_child(gate)
		gates.append(gate)


func _build_gate_mesh() -> ArrayMesh:
	var b := MeshBuilder.new()
	for sx: float in [-6.2, 6.2]:
		b.add_cylinder(Vector3(sx, 0, 0), Vector3(sx, 5.2, 0), 0.16, lib.metal_mat, 8)
	b.add_box(Vector3(0, 5.4, 0), Vector3(12.6, 1.3, 0.18), lib.banner_mat)
	b.add_box(Vector3(0, 4.62, 0), Vector3(12.6, 0.16, 0.24), lib.metal_mat)
	return b.build()


func _build_cars() -> void:
	_car_model = CarModel.get_model(_car_path, _car_convention)
	if _car_model == null:
		push_error("车模载入失败：%s" % _car_path)
		return

	player = CarFactory.build_car(lib, _car_model, "PlayerCar") as RallyCar
	player.is_player = true
	player.grip = 1.0
	var start_idx := path.sample_count - 8
	var sp := path.points[start_idx]
	var stan := path.tangent_at(start_idx)
	player.place_on_ground(Vector3(sp.x, 0, sp.z), _place_y(sp.x, sp.z), atan2(-stan.x, -stan.z),
		path.surface_normal(start_idx))
	_last_checkpoint = sp
	_last_yaw = atan2(-stan.x, -stan.z)
	add_child(player)

	if _demo_autopilot:
		var demo := AIDriver.new()
		demo.setup(player, path)
		# 演示用车比 AI 保守一些，避免高速过弯翻车（真实玩家可用 R 键复位）
		demo.max_speed = 24.0
		demo.safety_factor = 0.80
		add_child(demo)
		_demo_driver = demo

	for i in AI_COUNT:
		var idx := (start_idx + 4 + i * 5) % path.sample_count
		var ap := path.points[idx]
		var atan := path.tangent_at(idx)
		# AI 开玩家没选的那几台车，一台一个车型，场上好认
		var spec := _ai_car_spec(i)
		var model := CarModel.get_model(str(spec["model"]),
			CarModel.convention_from_name(str(spec.get("convention", "fbx"))))
		var car := CarFactory.build_car(lib, model, "AICar%d" % i) as RallyCar
		car.is_player = false
		car.grip = 1.0
		car.place_on_ground(Vector3(ap.x, 0, ap.z), _place_y(ap.x, ap.z), atan2(-atan.x, -atan.z),
			path.surface_normal(idx))
		add_child(car)
		var drv := AIDriver.new()
		drv.setup(car, path)
		drv.max_speed = 26.0 + float(i) * 1.0
		drv.safety_factor = 0.85
		add_child(drv)
		ai_cars.append(car)
		ai_drivers.append(drv)

	# 参赛名单
	race.player = player
	race.racers.clear()
	race.racers.append({"node": player, "progress": 0.0})
	for c in ai_cars:
		race.racers.append({"node": c, "progress": 0.0})


func _build_environment() -> void:
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.22, 0.40, 0.72)
	sky_mat.sky_horizon_color = Color(0.88, 0.78, 0.60)
	sky_mat.sky_curve = 0.15
	sky_mat.ground_horizon_color = Color(0.84, 0.72, 0.54)
	sky_mat.ground_bottom_color = Color(0.38, 0.31, 0.24)
	sky_mat.sun_angle_max = 9.0
	sky_mat.sun_curve = 0.12
	var sky := Sky.new()
	sky.sky_material = sky_mat

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 1.1
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.fog_enabled = true
	env.fog_light_color = Color(0.87, 0.79, 0.64)
	env.fog_density = 0.0022
	env.fog_sun_scatter = 0.4
	env.fog_sky_affect = 0.0

	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-46, -128, 0)
	sun.light_color = Color(1.0, 0.95, 0.86)
	sun.light_energy = 1.15
	sun.shadow_enabled = not _no_shadow
	sun.directional_shadow_max_distance = 150.0
	add_child(sun)


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 5
	add_child(layer)

	hud = RaceHUD.new()
	hud.name = "HUD"
	hud.race = race
	hud.player = player
	hud.minimap = world["minimap"]
	hud.world_size = _world_size
	hud.ai_cars = ai_cars
	layer.add_child(hud)

	camera = CameraRig.new()
	camera.name = "Camera"
	add_child(camera)
	camera.setup(player)
	# 命令行指定的视角（--view <id>）
	var want_view := _selection.get("view", "") as String
	if not want_view.is_empty():
		for i in CameraRig.VIEWS.size():
			if str(CameraRig.VIEWS[i]["id"]) == want_view:
				camera.set_view(i)
				break

	audio = EngineAudio.new()
	audio.name = "EngineAudio"
	add_child(audio)

	# 车辆音效层：胎噪 / 砂砾滚动 / 撞击
	sfx = AudioFx.new()
	sfx.name = "AudioFx"
	add_child(sfx)
	sfx.setup(player)
	player.impact.connect(_on_player_impact)
	player.broke_obstacle.connect(_on_player_break)


func _make_race() -> void:
	race = RaceManager.new()
	race.name = "RaceManager"
	race.total_laps = TOTAL_LAPS
	race.gate_count = GATE_COUNT
	add_child(race)

	race.lap_completed.connect(_on_lap_completed)
	race.checkpoint_passed.connect(_on_checkpoint)
	race.race_finished.connect(_on_race_finished)
	race.countdown_finished.connect(_on_countdown_finished)

	race.racers.append({"node": player, "progress": 0.0})
	for c in ai_cars:
		race.racers.append({"node": c, "progress": 0.0})


func _start_race() -> void:
	player.throttle = 0.0
	player.brake_input = 0.0
	player.steer = 0.0
	player.park()
	race.start_countdown()


# ---------------------------------------------------------------- 运行时

func _physics_process(delta: float) -> void:
	if race == null or player == null:
		return
	_handle_input()
	_progress_timer -= delta
	if _progress_timer <= 0.0:
		_progress_timer = 0.2
		_update_progress()
	race.update_rankings()
	if audio:
		audio.update_engine(player.speed, player.throttle)
	if sfx:
		sfx.update_vehicle(player)
	_update_flip_hint()
	if _demo_autopilot:
		_dbg_timer -= delta
		if _dbg_timer <= 0.0:
			_dbg_timer = 2.0
			_print_race_state()


## 撞击：放撞击音 + 抖镜头
func _on_player_impact(strength: float) -> void:
	if sfx:
		sfx.play_impact(strength)
	if camera:
		camera.shake(strength)


## 撞断了可破坏道具（木栅栏）：木头碎裂的声响 + 镜头抖一下
func _on_player_break(strength: float) -> void:
	if sfx:
		sfx.play_impact(strength * 0.85)
	if camera:
		camera.shake(strength)


## 玩家翻车时给出复位提示（只提示一次，避免刷屏）
func _update_flip_hint() -> void:
	var flipped := player.is_flipped()
	if flipped and not _flip_hint_shown:
		_flip_hint_shown = true
		if hud:
			hud.push_message(I18n.t("hud.flipped"), 2.5, Color(1.0, 0.45, 0.30))
	elif not flipped:
		_flip_hint_shown = false


func _print_race_state() -> void:
	var ai0 := 0.0
	var ai_spd := 0.0
	var ai_dist := 0.0
	var ai_idx := 0
	if ai_drivers.size() > 0:
		ai0 = ai_drivers[0].progress()
		var c0: RallyCar = ai_cars[0]
		ai_spd = c0.speed
		path.nearest(c0.global_position.x, c0.global_position.z)
		ai_dist = path.last_dist
		ai_idx = ai_drivers[0].target_index
	path.nearest(player.global_position.x, player.global_position.z)
	print("[race] lap=%d/%d gate=%d hits=%d spd=%.1f | pidx=%d pprog=%.3f (raw idx=%d dist=%.1f) | ai0=%.2f aiidx=%d off=%.1f | rank=%d" % [
		race.completed_laps, race.total_laps, race.next_gate, race.checkpoints_hit,
		player.speed, _player_idx, _player_progress, path.last_index, path.last_dist,
		ai0, ai_idx, ai_dist, race.player_rank])


func _handle_input() -> void:
	if _demo_autopilot:
		return
	if race.state == RaceManager.State.COUNTDOWN or race.state == RaceManager.State.FINISHED:
		player.throttle = 0.0
		player.brake_input = 0.0
		player.steer = 0.0
		player.handbrake = false
		if race.state == RaceManager.State.COUNTDOWN:
			# 倒计时必须原地不动：起点在 9.9% 的上坡上，
			# 不锁住车会沿坡往回溜（实测倒计时 4 s 后退 7.5 m）。
			if not player.hold_brake:
				player.park()
		else:
			# 比赛结束：车自然滑行减速，停下后自动锁住（避免在坡上慢慢往后溜）。
			# 重开不用键盘了 —— 结束时弹出来的结算页上有「重新开始」按钮，
			# 焦点就落在它上面，按 Enter 直接触发。
			player.unpark()
			player.auto_park = true
		return
	if player.hold_brake:
		player.unpark()
	player.auto_park = false

	player.throttle = Input.get_action_strength("throttle")
	player.brake_input = Input.get_action_strength("brake")
	player.steer = Input.get_axis("steer_left", "steer_right")
	player.handbrake = Input.is_action_pressed("handbrake")

	if Input.is_action_just_pressed("reset_car"):
		_reset_to_checkpoint()
	if Input.is_action_just_pressed("toggle_hud") and hud:
		hud.visible = not hud.visible
	if Input.is_action_just_pressed("camera") and camera:
		_cycle_camera()


## 切换视角。不弹提示 —— 视角就两个，切一下自己看得出来。
func _cycle_camera() -> void:
	camera.cycle_view()


func _reset_to_checkpoint() -> void:
	player.place_on_ground(Vector3(_last_checkpoint.x, 0, _last_checkpoint.z), _place_y(_last_checkpoint.x, _last_checkpoint.z), _last_yaw,
		path.surface_normal(_player_idx))
	if hud:
		hud.push_message(I18n.t("hud.reset_done"), 1.2, Color(0.9, 0.95, 1.0))


func _update_progress() -> void:
	# 玩家沿赛道的单调进度（用于名次比较）
	path.nearest(player.global_position.x, player.global_position.z)
	var idx := path.last_index
	if idx >= 0:
		var n := path.sample_count
		var d := (idx - _player_idx + n) % n
		if d < n / 2:
			_player_idx = idx
		_player_progress = float(_player_idx) / float(n)
	race.racers[0]["progress"] = _player_progress + float(race.completed_laps)
	for i in ai_drivers.size():
		race.racers[i + 1]["progress"] = ai_drivers[i].progress()
	if hud and race.next_gate < gates.size():
		var g := gates[race.next_gate]
		hud.next_gate_pos = g.global_position
		hud.show_next_gate = true


func _on_gate_entered(body: Node, index: int) -> void:
	if race == null:
		return
	race.notify_gate(index, body)


func _on_checkpoint(count: int, total: int) -> void:
	# 记录最近通过的检查点，用于 R 键复位
	var passed := (race.next_gate - 1 + GATE_COUNT) % GATE_COUNT
	var g := gates[passed]
	if g:
		_last_checkpoint = g.global_position
		var idx := (passed * (path.sample_count / GATE_COUNT)) % path.sample_count
		var tan := path.tangent_at(idx)
		_last_yaw = atan2(-tan.x, -tan.z)


func _on_lap_completed(lap: int, lap_time: float) -> void:
	if hud:
		hud.push_message(I18n.t("hud.lap_done") % [lap, RaceManager.format_time(lap_time)], 2.5)
	if race.best_lap == lap_time:
		if hud:
			hud.push_message(I18n.t("hud.new_best"), 2.0, Color(0.4, 1.0, 0.5))


func _on_countdown_finished() -> void:
	player.unpark()
	for d in ai_drivers:
		d.active = true
	if _demo_driver:
		_demo_driver.active = true
	if hud:
		hud.push_message("GO!", 1.0, Color(0.4, 1.0, 0.45))


## 完赛：弹结算页（总用时 / 最快圈 / 名次 + 重新开始 / 返回主菜单）
##
## 不再用 HUD 消息报成绩了：结算页盖在画面正中，HUD 的消息正好画在
## 那个位置，两层字叠在一起谁也看不清。
func _on_race_finished(summary: Dictionary) -> void:
	if _pause_menu == null:
		return
	# 两列：标签 + 值。标签右对齐、值左对齐，
	# 各语言标签长度不同，分列才排得齐。
	var rows: Array = [
		[I18n.t("result.total_time"), RaceManager.format_time(float(summary["total_time"]))],
		[I18n.t("result.best_lap"), RaceManager.format_time(float(summary["best_lap"]))],
		[I18n.t("result.rank"), "P%d / %d" % [int(summary["rank"]), race.racer_total]],
	]
	_pause_menu.show_result(rows)


func _restart() -> void:
	race.state = RaceManager.State.COUNTDOWN
	race.race_time = 0.0
	race.lap_time = 0.0
	race.best_lap = 0.0
	race.completed_laps = 0
	race.next_gate = 0
	race.checkpoints_hit = 0
	race._countdown = 3.999
	race._lap_running = false
	var start_idx := path.sample_count - 8
	for d in ai_drivers:
		d.active = false
		d.laps_done = 0
		d.target_index = start_idx
	if _demo_driver:
		_demo_driver.active = false
		_demo_driver.laps_done = 0
		_demo_driver.target_index = start_idx
	_player_idx = 0
	var sp := path.points[start_idx]
	var stan := path.tangent_at(start_idx)
	player.place_on_ground(Vector3(sp.x, 0, sp.z), _place_y(sp.x, sp.z), atan2(-stan.x, -stan.z),
		path.surface_normal(start_idx))
	_last_checkpoint = sp
	_last_yaw = atan2(-stan.x, -stan.z)
	player.park()
	for i in ai_cars.size():
		var idx := (start_idx + 4 + i * 5) % path.sample_count
		var ap := path.points[idx]
		var atan := path.tangent_at(idx)
		ai_cars[i].place_on_ground(Vector3(ap.x, 0, ap.z), _place_y(ap.x, ap.z), atan2(-atan.x, -atan.z),
			path.surface_normal(idx))
		ai_drivers[i].target_index = idx
	race.start_countdown()
