class_name MainGame
extends Node3D
## 越野狂飙 —— 主流程：程序化生成世界 -> 组装车辆 -> 比赛流程。

const GATE_COUNT := 10
## 分叉区间前后多远不设检查点 (m)
##
## 分叉口附近挤着检查点，玩家一眼看到两个门，视线全被挡了 ——
## 而分叉口恰恰是最需要看清路的地方。
const GATE_BRANCH_MARGIN := 20.0
const AI_COUNT := 3
## 光幕离摄像机多近开始淡出 / 多远淡完 (m)。
##
## 摄像机跟在车后约 5.8 m，所以车正好在门上的那一刻，摄像机离幕还有 6 m 左右 ——
## 一片 10 m 宽的面在那么近的地方会盖掉大半个视野，不淡掉就会糊住画面
## （沙漠里本来一片米黄，看着就是「唰地白一下」）。
## 所以幕到眼前就该变薄：远处（13 m 外）是实打实的金色，
## 快到跟前时只剩一层薄光，好让过门时那一下「变亮」有个干净的底子。
const CURTAIN_FADE_NEAR := 5.0
const CURTAIN_FADE_FAR := 13.0
## 过门时幕「一路淡到没有」的时长 (s)：颜色不动，只把不透明度压到 0。
const GATE_FADE_OUT_DURATION := 0.40
## 加载阶段总数（进度条按这个算百分比）
const STAGE_TOTAL := 8

## ---- Sky3D（方案 A：只借天空着色器）----
##
## 只换天空材质，不接管 WorldEnvironment / 太阳光 / 图形设置：
## SkyMaterial.gdshader 用 LIGHT0_DIRECTION 取太阳方向，我们自己的 DirectionalLight3D 直接驱动它，
## 所以 SkyDome / TimeOfDay 节点都不需要，也不会跟阴影档位、--noshadow 打架。
const SKY3D_SHADER: Shader = preload("res://addons/sky_3d/shaders/SkyMaterial.gdshader")
const SKY3D_SCATTER: GDScript = preload("res://addons/sky_3d/src/ScatterLib.gd")
const SKY3D_CIRRUS_TEX: Texture2D = preload("res://addons/sky_3d/assets/resources/SNoise.tres")
const SKY3D_CUMULUS_TEX: Texture2D = preload("res://addons/sky_3d/assets/textures/noiseClouds.png")
const SKY3D_NOISE_TEX: Texture2D = preload("res://addons/sky_3d/assets/textures/noise.jpg")
const SKY3D_MOON_TEX: Texture2D = preload("res://addons/sky_3d/assets/thirdparty/textures/moon/MoonMap.png")
const SKY3D_STARMAP_TEX: Texture2D = preload("res://addons/sky_3d/assets/thirdparty/textures/milkyway/Milkyway.jpg")
const SKY3D_STARFIELD_TEX: Texture2D = preload("res://addons/sky_3d/assets/thirdparty/textures/milkyway/StarField.jpg")
## 云的飘动按这个间隔（秒）批量推一次。
## 每帧改天空材质会让天空 radiance（环境光 / 反射的来源）每帧重算，云走得很慢，
## 0.1 s 一次肉眼看不出卡顿。
const SKY3D_CLOUD_TICK := 0.1
## SkyDome 的风速换算：m/s → 着色器单位
const SKY3D_WIND_FACTOR := 0.01

## 当前地图的几何参数。
##
## 以前这几个是 const，被 10 处直接引用，等于「一张地图焊死在代码里」。
## 现在按菜单选择的 id 去地图文件（maps/*.tres）里查，赋值给这几个成员变量。
## 默认值 = 沙漠图，保证 --nomenu 直连（无头门禁）走的是同一条参数路径。
var map_id := "desert"
## 当前地图的群系（外观）：地面/路面贴图、天空、道具、扬尘颜色全由它决定。
## 见 scripts/gen/biome.gd。
var _map_theme := Biome.DESERT
var _seed := 20260901
var _world_size := 460.0
## 盆地半径（米）：赛道必须整个留在里面（见 TrackPath._serpentine_radius）。
## 赛道变长只能靠把盆地做大 —— 蛇形折返要在里面来回掉头。
var _basin := 175.0
var _map_laps := 3             ## 这张图跑几圈（单圈图 = 1）
## 这张图的「景色参数」：崖壁 / 内场 / 远处山脊（见 MapScenery）。
## 来自地图文件里的 scenery 子资源。
var _scenery: MapScenery = null
## 这张图赛道两侧的围栏风格（见 MapDef.fence_style / PropFactory.FENCE_STYLE_IDS）。
var _fence_style := "railing"
## 传给 TrackPath.generate() 的赛道参数（MapDef.spec() 的结果）
var _track_spec: Dictionary = {}
## 外置几何体目录（模型地图）。空 = 普通地图：程序化地形 + 路面 ribbon + 程序化景物。
## 非空 = 这张图有真实模型，地形 / 路面 / 景物都用模型里的那份。
var _model_map := ""

var lib: MaterialLib
var field: TerrainField
var path: TrackPath
var world: Dictionary = {}
var race: RaceManager
var hud: RaceHUD
var camera: CameraRig
var player: RallyCar
var ai_cars: Array[RallyCar] = []
var tire_marks: TireMarks = null   ## 胎痕收集器（整个场景一个 draw call）
var ai_drivers: Array[AIDriver] = []
var gates: Array[Area3D] = []
## 检查点数量。门禁按这个数核对。
var gate_count := GATE_COUNT
## 每个检查点在主线上的采样点下标（R 键复位要按它取路面朝向）
var _gate_idx := PackedInt32Array()
## 每个门号对应的门：index -> Array[Area3D]。
## 分叉区间不设门，一个门号现在只有一个物理门（数组结构保留）。
var _gates_by_index: Array = []
## 每个门号对应的光幕网格 / 地面光条（都按门号分组，结构同 _gates_by_index）
var _gate_curtains: Array = []
## 每块光幕自己的材质实例：淡出系数按「这块幕离摄像机多远」单独算，
## 共用一份材质就没法分别淡出。
var _gate_curtain_mats: Array = []
var _gate_strips: Array = []
## 过门时正在淡出的门号（-1 = 没有）
var _fade_index := -1
## 淡出的进度（0→1，走满 GATE_FADE_OUT_DURATION 幕就没了）
var _fade_t := 0.0
## 当前高亮的是第几号门（-1 = 都没亮）
var _gate_highlight := -1
var audio: EngineAudio
var sfx: AudioFx
## 背景音乐（菜单 / 比赛）。拆世界时它要活下来 —— 回到菜单还要接着放
var bgm: BgmPlayer
## 车灯的手动开关：-1 = 跟时间档走（夜里自动开），0 = 关，1 = 开
var _lights_manual := -1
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
var _difficulty := GameDifficulty.Level.NORMAL ## 当前难度（只影响 AI 强度，玩家车不碰）
## 当前时间档位（Daylight 的下标：清晨 / 正午 / 黄昏 / 夜间）。只影响光照，不影响物理。
var _time_of_day := 1
## 环境与太阳光。图形设置要改的就是这两样，得留着引用才能在玩家改设置时套上去。
var _env: Environment = null
var _sun: DirectionalLight3D = null
## Sky3D 天空材质（--procsky 退回程序化天空时为 null）。云飘动要往它上面写 uniform。
var _sky3d_mat: ShaderMaterial = null
var _use_sky3d := true          ## --procsky：退回 ProceduralSkyMaterial（阶段 1 的回退开关）
var _cloud_tick := 0.0
var _cumulus_pos := Vector2.ZERO
var _cirrus_pos1 := Vector2.ZERO
var _cirrus_pos2 := Vector2.ZERO
var _cloud_velocity := Vector2.ZERO
var car_id := "bmw_e30"    ## 玩家开的车（GameMenu.CARS 的 id）
var _tuning_id := "drift"  ## 引擎调教（VehicleTuning 的 id）。玩家车和 AI 车用同一套。
var _car_model: CarModel = null  ## 玩家车模（AI 的车模在 _build_cars 里现取）
var _car_path := ""              ## 玩家车模路径（_apply_car 填）
var _car_yaw := 0.0              ## 车模的朝向修正（度：绕 Y 轴转多少度把车头摆到 -Z）
var _car_paint: Dictionary = {}  ## 玩家车的车漆染色规格（见 CarPaint）
var _paint_rng := RandomNumberGenerator.new()  ## AI 车随机漆色用的随机源


func _ready() -> void:
	_parse_cmdline()
	_apply_window_title()
	# 背景音乐先起来：菜单一开就要有音乐
	bgm = BgmPlayer.new()
	bgm.name = "BgmPlayer"
	add_child(bgm)
	# 窗口尺寸 / 显示模式先套上：主菜单是在世界建好之前就弹出来的，
	# 等 _build_environment() 才套的话，窗口会先以默认尺寸闪一下。
	GraphicsSettings.apply_window()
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
	if bgm:
		bgm.play_menu()
	_menu = GameMenu.new()
	_menu.name = "GameMenu"
	layer.add_child(_menu)
	_menu.start_game.connect(_on_menu_start)
	_menu.quit_game.connect(func() -> void: get_tree().quit())
	_menu.language_changed.connect(_on_language_changed)
	_menu.graphics_changed.connect(_apply_graphics)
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


## 当前是不是时间赛模式。
##
## 时间赛 = 只有玩家一辆车，没有 AI 对手，不排名次，只记用时。
## 菜单里选「时间赛」会写进 _selection["mode"]；
## 命令行 --mode time 也能直接指定（配合 --nomenu 做无头验证）。
func _is_time_trial() -> bool:
	return str(_selection.get("mode", "race")) == "time"


## 按菜单选的地图 id 套用几何参数。
##
## 为什么要有这个函数而不是直接在 _build_world 里查表：
##   1) 地图 id 可能来自旧存档 / 测试脚本 / 命令行，需要兜底到一张默认图；
##   2) 无头门禁走 --nomenu，_selection 是空字典，必须有一条确定的回落路径，
##      否则门禁跑的是「未初始化的参数」，测出来的东西没有意义；
##   3) 参数之间的耦合集中在这里校验一次。
##
## 地图定义在 maps/*.tres 里（见 MapDef / MapLibrary）。
func _apply_map(id: String) -> void:
	var chosen := MapLibrary.by_id(id)
	if chosen == null:
		chosen = MapLibrary.default()
		if chosen == null:
			push_error("没有可用地图：%s 目录里读不到任何 .tres" % MapLibrary.DIR)
			return
	map_id = str(chosen.id)
	# 群系：未知 id 会被 Biome 自己回落到沙漠
	_map_theme = str(chosen.theme)
	_seed = chosen.random_seed
	_world_size = chosen.world_size
	_basin = chosen.basin
	_map_laps = chosen.laps
	_scenery = chosen.scenery_res()
	# 围栏风格：写错了 PropFactory 会退回铁栅栏并报警告（这里不拦）
	_fence_style = str(chosen.fence_style)
	_track_spec = chosen.spec()
	# 外置几何体目录（模型地图）：空 = 普通地图（程序化地形 + 路面 + 景物）
	_model_map = str(chosen.external_model)
	# 参数耦合自检：违反的话会生出一张「赛道插进山体」或「盆地被裁掉」的图，
	# 而且不报错 —— 只能靠这里拦。
	#   盆地（赛道 + 护栏 + 路面过渡带）必须整个落在世界方形里。
	#
	# ⚠️ 这里**不再**检查「山脊起点在盆地之外」：
	# 外圈的山改成从路线的外包络长出来（见 RouteField / TerrainField），
	# 山脊不再按世界原点的半径长，那条约束已经没有对应的参数了。
	if _basin >= _world_size * 0.5:
		push_error("地图 %s 参数不合理：盆地半径 %.1f m 超出世界半宽 %.1f m" % [
			map_id, _basin, _world_size * 0.5])
	# 地形 region 必须盖住整个世界。盖不住的话，世界边上那些格子没有高度数据 ——
	# 渲染出来是一片 y=0 的假平地，碰撞也在 y=0；而路面是按地图自己的高度场算的，
	# 于是路会浮在地面上十几米，画面上就是「路不见了」。
	if Terrain3DWorld.region_size_for(_world_size) < _world_size:
		push_error("地图 %s 参数不合理：世界边长 %.0f m 超过地形 region 能覆盖的上限（%d m）" % [
			map_id, _world_size, Terrain3DWorld.MAX_REGION_SIZE])


## 地形 region 的边长（米）：按世界边长选，必须盖住整个世界。
##
## 1000 m 以内的世界用 1024（跟以前一样，地图外还铺一圈自然地形）；
## 超过就翻倍（Terrain3D 只接受 2 的幂）。
func _region_extent() -> float:
	return float(Terrain3DWorld.region_size_for(_world_size)) * Terrain3DWorld.SPACING


## 套用菜单里选的时间档位。
##
## 收两种写法：
##   id（"noon" / "dusk"…）—— 菜单和命令行给的是这个
##   下标（int）—— 从设置里读出来的是这个
## 认不出来的 id 回落到正午 —— 白天是默认状态，认不出来就当没选过。
func _apply_time(value: Variant) -> void:
	if value is int:
		_time_of_day = clampi(int(value), 0, Daylight.count() - 1)
	else:
		_time_of_day = Daylight.index_of(str(value))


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
	_car_yaw = float(chosen.get("yaw", 0.0))
	# 车漆：车型表的漆面 + 玩家在选车页挑的漆色。
	# 颜色是选车页随 start_game 一起传过来的（_selection["paint"]），
	# **不落盘** —— 没挑过就是空串，落到车型表的默认漆色（调色板第一个）。
	_car_paint = CarPaint.build_spec(chosen,
		str(_selection.get("paint", "")))


## 选定引擎调教。
##
## 玩家车和 AI 车用**同一套**调教 —— 两边的车能力天然同量级，
## 比赛才有可比性（AI 另有橡皮筋机制按与玩家的进度差微调，见 AIDriver）。
## 未知 id 回落到默认调教。
func _apply_tuning(id: String) -> void:
	var v := id
	if not VehicleTuning.ids().has(v):
		v = VehicleTuning.default_id()
	_tuning_id = v


## 把「这套调教实测出来的车辆能力」写到车上。
##
## AI 的限速模型直接吃这些数字（v = safety × √(a_lat × r)），
## 写错了 AI 就会按错的车能力限速 —— 拟真调教里狂打滑、
## 街机调教里慢得像在爬。
func _apply_capability(car: RallyCar, cap: Dictionary) -> void:
	car.top_speed = float(cap["top_speed"])
	car.max_lateral_accel = float(cap["lat_accel"])
	car.max_brake_decel = float(cap["brake_decel"])
	car.max_accel = float(cap["max_accel"])


## 玩家的赛道进度（圈数 + 圈内比例），跟名次口径完全一致。
## AI 的橡皮筋靠它算「离玩家还有多远」。
##
## 拆世界的窗口里 AI 驱动可能还会回调到这里（节点没释放、引用已置空），
## 所以 race 为空时兜住，别让它们撞上 null。
func _player_race_progress() -> float:
	# race 为空时兜住，别让 AI 驱动撞上 null。
	if race == null:
		return _player_progress
	return _player_progress + float(race.completed_laps)


## AI 拿第几台车（避开玩家那台，从下一台开始轮着取）
func _ai_car_spec(i: int) -> Dictionary:
	var n := GameMenu.CARS.size()
	var start := 0
	for j in n:
		if str(GameMenu.CARS[j]["id"]) == car_id:
			start = j + 1
			break
	return GameMenu.CARS[(start + i) % n]


## 第 i 台 AI 的发车格：排在玩家前面（+4 / +9 / +14 个采样点）。
## 单圈赛道是一条开放折线，不能绕回，所以夹到终点前。
func _grid_index(i: int) -> int:
	var idx := path.start_index + 4 + i * 5
	return idx % path.sample_count if path.closed else mini(idx, path.sample_count - 1)


## 第 i 台 AI 走哪些分叉：{分叉下标: true}。
## 交错着选，保证每条分叉都有车走、每台车的路线都不一样。
func _ai_take(i: int) -> Dictionary:
	var take := {}
	for b in path.branches.size():
		take[b] = (i + b) % 2 == 0
	return take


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
	_apply_time(_selection.get("time", GameSettings.get_time_of_day()))
	_apply_tuning(str(_selection.get("tuning", GameSettings.get_tuning())))
	# 加载页两种路径都要有：从主菜单进来时它盖在主菜单上面，
	# 直接起（--nomenu）时它就是唯一的界面。
	_setup_loading()
	await _stage(I18n.t("load.textures"))
	lib = MaterialLib.new(_seed, _map_theme)
	await _stage(I18n.t("load.path"))
	# 顺序：**先路线，后地形**。
	# 路线自带纵断面（不采样地形），地形再跟着路线长出来 ——
	# 崖壁、内场、远处山脊都是从这条路线派生的（见 RouteField / TerrainField）。
	path = TrackPath.generate(_track_spec)
	_make_race()
	if _model_map.is_empty():
		# 路线场要盖住整个地形 region（不是只有地图那块）：
		# region 外面那圈自然地形也要「离路多远」才画得出崖壁和山脊。
		field = TerrainField.new(_seed, path, _region_extent(), _scenery,
			Biome.terrain_of(_map_theme))
		await _stage(I18n.t("load.terrain"))
		world = Terrain3DWorld.create(field, path, lib, _world_size)
		await _stage(I18n.t("load.road"))
		await _build_terrain()
		await _stage(I18n.t("load.props"))
		_build_props()
	else:
		# 模型地图：地形、路面、景物都在模型里 —— 不建 Terrain3D，也不铺路面 ribbon，
		# 更不撒程序化景物（撒了会跟模型里的树重叠）。
		await _stage(I18n.t("load.model"))
		await _build_model_map(_model_map)
	await _stage(I18n.t("load.gates"))
	_build_gates()
	await _stage(I18n.t("load.cars"))
	_build_cars()
	await _stage(I18n.t("load.ready"))
	_build_environment()
	_build_hud()
	_setup_pause_menu()
	# 加载完直接开赛：没有「按任意键开始」的等待，倒计时接着往下走
	if _loading_layer:
		_loading_layer.queue_free()
		_loading_layer = null
		_loading_screen = null
	_start_race()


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
	_pause_menu.graphics_changed.connect(_apply_graphics)
	_pause_menu.look_changed.connect(_on_look_changed)


## 鼠标视角设置改了：刷新缓存。
##
## 鼠标的捕获状态**不在这里改** —— 菜单开着的时候鼠标必须是可见的
## （菜单按钮要点）。等菜单收起时 `_capture_mouse()` 会按新状态决定锁不锁。
func _on_look_changed() -> void:
	LookSettings.refresh()
	# 设置页里换了「镜头视角」：游戏里的镜头立刻跟上。
	# 菜单开着的时候看不出来，收起菜单就是新视角 —— 不接的话要在下一次开赛才生效。
	if camera:
		camera.set_view(LookSettings.view_index())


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
	# 菜单里的按钮要用鼠标点，鼠标得放出来
	_release_mouse()


## 捕获鼠标：鼠标视角要用相对位移，鼠标得锁在屏幕中间。
##
## 关掉鼠标视角的时候不捕获 —— 那样鼠标还能在窗口里正常用（虽然游戏里也没别的用处，
## 但没必要把玩家的鼠标关掉）。
func _capture_mouse() -> void:
	Input.mouse_mode = (Input.MOUSE_MODE_CAPTURED if LookSettings.enabled()
		else Input.MOUSE_MODE_VISIBLE)


## 放开鼠标（暂停菜单 / 结算页 / 回主菜单）
func _release_mouse() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## 暂停页 / 结算页的动作。菜单只发信号，具体怎么做是游戏流程的事。
func _on_pause_action(action: int) -> void:
	match action:
		GameMenu.PauseAction.RESUME:
			_pause_menu.close_menu()
			_capture_mouse()
		GameMenu.PauseAction.RESTART:
			# 先解除暂停再重开：倒计时靠 _process 推进，暂停着它是不会走的。
			_pause_menu.close_menu()
			_restart()
			_capture_mouse()
		GameMenu.PauseAction.MAIN_MENU:
			_pause_menu.close_menu()
			_return_to_main_menu()


## 返回主菜单：把整个世界拆掉，主菜单重新露出来
func _return_to_main_menu() -> void:
	_teardown_world()
	if bgm:
		bgm.play_menu()
	# 回主菜单了，鼠标还给玩家（主菜单里有按钮要点）
	_release_mouse()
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
	# 拆之前先把还在跑的东西按停。
	#
	# queue_free 是延迟的：这些节点要等到本帧末才真正释放，
	# 而下面这些引用是**立刻**置空的。中间这一帧里，还活着的节点
	# （比如 AI 驱动的物理帧回调 main 算橡皮筋）就会撞上 null。
	# 先按停它们，这一帧就不会再有回调打过来。
	for d in ai_drivers:
		_stop_driver(d as AIDriver)
	_stop_driver(_demo_driver as AIDriver)
	# 地形同理：见 _shutdown_terrain 的说明。
	_shutdown_terrain()
	for c in get_children():
		if _menu_layer != null and c == _menu_layer:
			continue
		# 背景音乐要活过拆世界：回主菜单时它还得接着放
		if bgm != null and c == bgm:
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
	# 环境与太阳光也一起作废：它们是上面被 queue_free 的那些节点里的两个。
	# 引用留着的话，回主菜单再改图形设置就会往已释放的对象上写 ——
	# 报「previously freed instance」。
	_env = null
	_sun = null
	_sky3d_mat = null


## 按停一个 AI 驱动：关掉它的物理处理，它就不会再回调 main。
##
## 拆世界时用 —— 引用置空和节点真正释放之间隔着半帧，
## 那半帧里驱动要是还在跑物理帧，算橡皮筋就会读到已置空的引用。
func _stop_driver(drv: AIDriver) -> void:
	if drv == null or not is_instance_valid(drv):
		return
	drv.active = false
	drv.set_physics_process(false)


## 拆世界之前先把地形跟相机断开。
##
## Terrain3D 靠相机决定 clipmap 的 LOD 和网格中心：
## 它每个物理帧检查一次「相机还在不在」，相机没了就去找
## 「视口里的当前相机」；主视口里已经没有相机时，它会报
## "Cannot find clipmap target or active camera"。
##
## 关键在**顺序**：Godot 的删除队列是先进先出的，
## 而地形和相机都是 main 的子节点，谁先被释放取决于入队顺序。
## 相机一旦先死，只要地形还活着再跑一个物理帧就会撞上这个错。
##
## 所以这里主动把它的物理处理停掉 —— Terrain3D 自己找不到相机时
## 也是这么干的（set_physics_process(false)）。停了它就不会再去
## 满世界找相机，报错也就没有机会发生。
func _shutdown_terrain() -> void:
	var t3d := world.get("node") as Terrain3D
	if t3d == null or not is_instance_valid(t3d):
		return
	t3d.set_physics_process(false)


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
		elif args[i] == "--procsky":
			# 阶段 1 的回退开关：不用 Sky3D 天空着色器，退回 ProceduralSkyMaterial
			_use_sky3d = false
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
			# 直接指定视角 id（close / hood）
			# 配合 --shot 用来逐个视角截图核对
			_selection["view"] = args[i + 1]
			i += 1
		elif args[i] == "--car" and i + 1 < args.size():
			# 直接指定车型 id（跳过菜单）。配合 --nomenu 用来单独验证某台车。
			# 未知 id 会在 _apply_car 里回落到第一台。
			_selection["car"] = args[i + 1]
			i += 1
		elif args[i] == "--tuning" and i + 1 < args.size():
			# 直接指定引擎调教 id（跳过菜单）：drift / arcade / simcade。
			# 配合 --nomenu 用来逐套调教跑门禁。未知 id 会回落到默认调教。
			_selection["tuning"] = args[i + 1]
			i += 1
		elif args[i] == "--time" and i + 1 < args.size():
			# 直接指定时间档位（跳过菜单）：dawn / noon / dusk / night。
			# 配合 --shot 用来逐个时刻截图核对光照。
			_selection["time"] = args[i + 1]
			i += 1
		elif args[i] == "--mode" and i + 1 < args.size():
			# 直接指定游戏模式（跳过菜单）：race = 竞速赛，time = 时间赛。
			# 配合 --nomenu 用来无头验证时间赛（只有玩家一辆车、无 AI、无名次）。
			_selection["mode"] = args[i + 1]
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
	# --- 地形：Terrain3D 渲染 + Jolt 高度场碰撞 ---
	#
	# 高度数据是我们自己算的（赛道压平要精确到厘米），只是写成高度图喂给 Terrain3D。
	# 碰撞也交给它 —— 跟原来手搓的 HeightMapShape3D 是同一套 Jolt 高度场，
	# 射线查询（放车、取地面高度）行为一致。
	var t3d := world["node"] as Terrain3D
	# 相机必须**在 Terrain3D 进树前**就建好：
	#   Terrain3D 的 clipmap 靠相机决定 LOD 和网格中心，
	#   进树时找不到相机会报 "Cannot find clipmap target or active camera"。
	# 相机真正的目标（玩家车）要等 _build_cars 才有，
	# 但 CameraRig 对 target == null 有保护，先建好架子不影响。
	# ⚠️ 顺序不能反：Terrain3D 一进树就开始按物理帧找相机，
	#   相机晚建哪怕一帧都会被它撞见「视口里没有相机」。
	_ensure_camera()
	add_child(t3d)
	t3d.set_camera(camera)
	# Terrain3D 的 data 是 _ready 里建的：进树后至少等一帧才能 import
	await get_tree().process_frame
	# region_size 必须在**进树之后**设，进树前设会被静默丢弃。
	# 大小按世界边长选：region 必须盖住整个世界，否则世界边上没地形。
	t3d.region_size = Terrain3DWorld.region_enum(int(world["region_size"]))
	t3d.vertex_spacing = Terrain3DWorld.SPACING
	await get_tree().process_frame
	Terrain3DWorld.install(t3d, world)
	Terrain3DWorld.apply_material(t3d, lib)
	# 碰撞体是异步建的：放车前要等它就位，否则射线打不到地面
	for i in 4:
		await get_tree().physics_frame

	# --- 路面：独立 ribbon 网格 ---
	#
	# Terrain3D 的 clipmap 网格拿不到自定义顶点 UV，而路面贴图必须用
	# 「赛道空间 UV」——所以路面单独一张网格（见 RoadMesh）。
	# 混凝土路缘：护墙风格才要（柏油外铺一段混凝土，
	# 地面的景色材质从墙那边才开始，不贴到柏油边上）。
	var road := RoadMesh.build(path, world["heights"], world["res"], _world_size, lib,
		PropFactory.fence_kerb_width(_fence_style))
	var mi := MeshInstance3D.new()
	mi.name = "Road"
	mi.mesh = road["mesh"]
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(mi)

	_build_world_walls()


## 模型地图：把烘焙好的真实几何体摆进场景。
##
## 模型地图跟普通地图的差别（全在这一个函数里）：
##   · 地形：模型自带 —— 不建 Terrain3D，也就不需要高度场；
##   · 路面：模型自带 —— 不铺程序化 ribbon；
##   · 景物：模型自带 —— 不撒程序化道具；
##   · 中心线：还是地图配置给的那条 —— 检查点 / AI / 小地图 / 抓地力都靠它。
##
## 碰撞用模型自己的三角网格（**只有路面**）：地形（CNK*）恒在路面上方约 9 m，
## 参与碰撞会把路面整个盖住；景物不参与碰撞 —— 小石头参与碰撞只会硌车，
## 原版也是穿过去的。
func _build_model_map(dir: String) -> void:
	var res: Dictionary = ModelMap.load(dir)
	if not bool(res.get("ok", false)):
		push_error("模型地图加载失败：%s" % str(res.get("error", "")))
		return
	var node: Node3D = res["node"]
	add_child(node)
	# 世界字典：普通地图里它装的是高度场 / 小地图贴图 / region 尺寸，
	# 模型地图只有小地图贴图（底色；路线是 HUD 每帧用折线画的矢量）。
	world = {
		"minimap": _model_minimap(),
		"heights": PackedFloat32Array(),
		"res": 0,
		"region_size": Terrain3DWorld.region_size_for(_world_size),
		"half": _world_size * 0.5,
	}
	print("模型地图 %s：%d 三角 / %d 材质" % [dir, int(res["triangles"]), int(res["materials"])])
	# 碰撞体是同步建的，但物理服务器要等一帧才认 —— 放车前必须等它就位，
	# 否则射线打不到地面，车会出生在虚空里。
	for i in 4:
		await get_tree().physics_frame
	_build_world_walls()


## 模型地图的小地图底图：纯深色。
##
## 普通地图的小地图底图是高度场着色的地形（见 WorldGen.build_minimap），
## 路线由 HUD 叠在上面画。模型地图没有高度场 —— 底图只是个底，
## 深色反而让浅灰的路线更清楚。
func _model_minimap() -> ImageTexture:
	var size := 256
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	img.fill(Color(0.07, 0.075, 0.085))
	return ImageTexture.create_from_image(img)


## 世界边界墙：地形网格到 world_size 为止，再往外是空的。
##
## 盆地放大之后山脊会被地图边界裁掉一截，盆地外面可能只剩几米缓坡；
## 车要是从赛道上冲出去，会一直开进世界边缘掉进虚空。
## 四面各堵一堵看不见的墙（比地形高得多，飞坡也翻不过去）。
func _build_world_walls() -> void:
	var half := _world_size * 0.5
	var thick := 20.0
	var tall := 200.0
	var body := StaticBody3D.new()
	body.name = "WorldWalls"
	body.collision_layer = 1
	body.collision_mask = 1
	for side in 4:
		var along_x := side < 2
		var sign_f := -1.0 if side % 2 == 0 else 1.0
		var shape := BoxShape3D.new()
		if along_x:
			shape.size = Vector3(_world_size + thick * 2.0, tall, thick)
		else:
			shape.size = Vector3(thick, tall, _world_size + thick * 2.0)
		var cs := CollisionShape3D.new()
		cs.shape = shape
		if along_x:
			cs.position = Vector3(0.0, tall * 0.5 - 60.0, sign_f * (half + thick * 0.5))
		else:
			cs.position = Vector3(sign_f * (half + thick * 0.5), tall * 0.5 - 60.0, 0.0)
		body.add_child(cs)
	add_child(body)


func _build_props() -> void:
	if _no_props:
		return
	var heights: PackedFloat32Array = world["heights"]
	var res: int = world["res"]

	# 道具的视觉（MultiMesh）与碰撞体来自同一批实例变换 ——
	# 之前道具只有视觉没有碰撞，车撞上去直接穿过去，岩石这种路边障碍形同虚设。
	#
	# 这里只遍历类型表：加一类道具只改 PropFactory.prop_types()，不碰这个函数。
	# 视觉 / 碰撞 / prop_spots 三者由同一份变换生成，不可能再漏掉某一条
	# （以前漏掉 prop_spots 的话，碰撞门禁就找不到这类道具）。
	for spec: Dictionary in PropFactory.prop_types(lib, _seed, _world_size, heights, res, path, _fence_style):
		var nm: String = spec["name"]
		# 软道具（灌木）不建碰撞体，也不登记进 prop_spots / prop_types_seen：
		# 撞上去不该把车弹停，而碰撞门禁只测登记过的道具。
		var soft := not bool(spec.get("collide", true))
		var spots: Dictionary = (spec["place"] as Callable).call()
		var xforms: Array = spots["xforms"]
		if not soft:
			# 先登记再判断有没有撒出来：门禁靠这个发现「一整类道具没撒出来」
			prop_types_seen.append(nm)
		if xforms.is_empty():
			continue
		var mesh: ArrayMesh = (spec["mesh"] as Callable).call()
		var mi := PropFactory.make_multimesh(mesh, xforms, spots["cols"])
		mi.name = nm
		add_child(mi)
		if soft:
			continue
		var body := PropFactory.make_collision_body(nm + "Colliders", xforms, spec["shape"])
		add_child(body)
		prop_spots[nm] = xforms


## 取某点处的「真实碰撞面」高度（放车用）。
## 网格插值比三角化后的碰撞面低两三百毫米，车按那个高度放会出生即陷地。
func _place_y(x: float, z: float) -> float:
	var space := get_world_3d().direct_space_state
	var res: int = int(world.get("res", 0))
	if res <= 0:
		# 模型地图：没有高度场，地面就是模型的三角网格 —— 只剩射线这一条路。
		return _model_ground_y(space, x, z)
	var heights: PackedFloat32Array = world["heights"]
	return WorldGen.place_height(space, heights, res, _world_size, x, z)


## 模型地图的地面高度：**贴着路面高度打**射线，不是从天上盲打。
##
## 为什么不能从天上打（这是模型地图特有的坑）：
##   模型里有回头弯 —— 上一段赛道的路面就在下一段的**正上方**约 9 m。
##   从 +80 m 往下打的那条射线会先撞到上面那一层，量到的不是本层的地面，
##   车会被放在高 9 m 的空中（实测：命中高度系统性比路线高 8.85 m）。
##
## 怎么办：路线是从**同一个模型**反推出来的，路面高度本来就是已知的 ——
##   先用 TrackPath.project() 精确投影算出该 XZ 处的路面高度，
##   再围绕它打一小段射线，取最接近那个高度的那个命中点。
##   这样量到的必然是**本层**的路面。
##
## （实现在 ModelMap.ground_y —— 门禁也用它，两边必须量同一个世界。）
func _model_ground_y(space: PhysicsDirectSpaceState3D, x: float, z: float) -> float:
	var y := ModelMap.ground_y(space, path, x, z)
	if is_nan(y):
		# 这一段没有路面（模型边界外？）—— 退回盲打，拿到什么算什么
		var y2 := WorldGen.ground_y_ray(space, x, z)
		return 0.0 if is_nan(y2) else y2
	return y


## 把车放到地面上（出生 / 复位 / AI 排队都走这一个入口）。
##
## 模型地图要用**模型自己的路面几何**来定车身姿态，不能用路线的坡度剖面：
##   路线的坡度是平滑过的，模型真实路面不是 ——
##   实测出生点处路线说 12.5% 坡、模型真实路面 9.4%，
##   2.28 m 的轴距上差 7 cm：前轮悬空 4 cm、后轮埋进路面 3 cm。
##   而且模型路面在山体上是斜切台面（实测有一段横坡 21.5%），
##   只看纵坡会把车横着架在斜坡上。
##   所以这里从模型路面拟合一个平面：俯仰 + 横坡都有。
##
## 程序化地图的路面横向是平的、纵坡跟路线一致，用路线的法线就够
## （那 14 张图的出生贴合本来就是合格的，别动它们）。
func _place_car_on_ground(car: RallyCar, xz: Vector3, yaw: float, normal: Vector3) -> void:
	var pos := Vector3(xz.x, 0, xz.z)
	if int(world.get("res", 0)) <= 0:
		# ⚠️ 复位的时候车已经在树里了 —— 射线会先打到自己的车顶，
		# 量到的就不是路面（车会被放到车顶的高度上）。
		var skip: Array[RID] = []
		if car.is_inside_tree():
			skip.append(car.get_rid())
		var space := get_world_3d().direct_space_state
		var plane := ModelMap.road_plane(space, path, xz.x, xz.z, yaw, car.wheel_footprint(), skip)
		if bool(plane.get("ok", false)):
			car.place_on_ground(pos, float(plane["height"]), yaw, plane["normal"])
			return
		var y := ModelMap.ground_y(space, path, xz.x, xz.z, skip)
		if not is_nan(y):
			car.place_on_ground(pos, y, yaw, normal)
			return
	car.place_on_ground(pos, _place_y(xz.x, xz.z), yaw, normal)


func _build_gates() -> void:
	if _no_gates:
		return
	var curtain_mesh := _build_gate_curtain_mesh()
	var strip_mesh := _build_gate_strip_mesh()
	_gate_idx.clear()
	_gates_by_index.clear()
	_gate_curtains.clear()
	_gate_curtain_mats.clear()
	_gate_strips.clear()
	for i in GATE_COUNT:
		_gates_by_index.append([])
		_gate_curtains.append([])
		_gate_curtain_mats.append([])
		_gate_strips.append([])
	for item in gate_layout(path, GATE_COUNT):
		var i := int(item["index"])
		var idx := int(item["main_idx"])
		_gate_idx.append(idx)
		_make_gate(curtain_mesh, strip_mesh, path.points[idx], path.tangent_at(idx), i)
	gate_count = GATE_COUNT


## 检查点的**门位布局**（静态函数，门禁直接调）。
##
## 返回 [{index, main_idx}]：
##   index    = 门号（0 起；HUD 上显示 index + 1）
##   main_idx = 这个门在**主线**上的采样点下标
##
## **分叉区间里不设门，分叉区间前后 20 m 内也不设门**。
##
## 为什么：分叉口附近挤着检查点，玩家一眼就看到两个门（主线的 + 分叉上的），
## 视线全被挡了，「看路」这件事直接受影响 —— 而分叉口恰恰是最需要看清路的地方。
##
## 附带的好处：分叉区间里一个门都没有，走分叉抄近道就**不可能漏检**，
## 不再需要在分叉上配「同号门」—— 配对门那套逻辑整个没了，
## 玩家也不会在两条路上看到两个一模一样的检查点而怀疑自己漏了。
static func gate_layout(path_pts: TrackPath, gate_total: int) -> Array:
	var out: Array = []
	var free := _free_gate_indices(path_pts)
	var m := free.size()
	if m == 0:
		return out
	for i in gate_total:
		var j := 0
		if path_pts.closed:
			# 闭环：0 号门 = 起跑线（free[0] 就是采样点 0），其余均分
			j = int(round(float(i) * float(m) / float(gate_total)))
		else:
			# 单圈：0 号门 = 起跑线，最后一个门 = 终点线
			j = int(round(float(i) * float(m - 1) / float(gate_total - 1)))
		j = clampi(j, 0, m - 1)
		out.append({"index": i, "main_idx": int(free[j])})
	return out


## 分叉附近的**禁区**（主线采样点下标区间，闭区间）。
##
## 每条分叉的 [from_idx, to_idx] 区间，加上前后 GATE_BRANCH_MARGIN 米。
## 返回已合并的区间列表 [[lo, hi], ...]（主线下标，闭区间）。
## 门禁直接调它 —— 禁区怎么算只有这一份。
static func banned_ranges(path_pts: TrackPath) -> Array:
	var n := path_pts.sample_count
	var pts := path_pts.points
	if n < 2 or path_pts.branches.is_empty():
		return []
	# 主线累积弧长（采样点等距，但按弧长算最稳）
	var cum := PackedFloat32Array()
	cum.resize(n)
	cum[0] = 0.0
	for i in range(1, n):
		cum[i] = cum[i - 1] + pts[i - 1].distance_to(pts[i])
	var ranges: Array = []
	for b in path_pts.branches.size():
		var e: TrackPath.Edge = path_pts.branches[b]
		# 往前 margin 米
		var lo := e.from_idx
		while lo > 0 and cum[e.from_idx] - cum[lo] < GATE_BRANCH_MARGIN:
			lo -= 1
		# 往后 margin 米
		var hi := e.to_idx
		while hi < n - 1 and cum[hi] - cum[e.to_idx] < GATE_BRANCH_MARGIN:
			hi += 1
		ranges.append([lo, hi])
	# 合并重叠的禁区（两条分叉挨得近时会重叠）
	ranges.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	var merged: Array = []
	for r in ranges:
		if merged.is_empty():
			merged.append([int(r[0]), int(r[1])])
			continue
		var last: Array = merged[merged.size() - 1]
		if int(r[0]) <= int(last[1]) + 1:
			last[1] = maxi(int(last[1]), int(r[1]))
		else:
			merged.append([int(r[0]), int(r[1])])
	return merged


## 可以放门的采样点下标（按主线顺序排好）。
##
## = 主线采样点 - 禁区。起跑线（闭环是 0 号采样点，单圈是 line_index）
## 和终点线（单圈的最后一个采样点）**豁免**：它们是赛制的起止，不是普通检查点。
static func _free_gate_indices(path_pts: TrackPath) -> PackedInt32Array:
	var n := path_pts.sample_count
	var out := PackedInt32Array()
	var banned := banned_ranges(path_pts)
	var keep: Array = []
	if path_pts.closed:
		keep.append(0)
	else:
		keep.append(path_pts.line_index)
		keep.append(n - 1)
	var i := 0
	if not path_pts.closed:
		i = path_pts.line_index
	while i < n:
		if keep.has(i) or not _in_ranges(i, banned):
			out.append(i)
		i += 1
	return out


## 下标落在任一禁区里吗
static func _in_ranges(idx: int, ranges: Array) -> bool:
	for r in ranges:
		if idx >= int(r[0]) and idx <= int(r[1]):
			return true
	return false


## 立一个检查点门（门框 + 感应区 + 门号牌），返回这个 Area3D
##
## 检查点**没有实体道具**：原来那种「两根铁柱 + 一条横幅」的门架拆掉了，
## 改成一片竖着的半透明**光幕**（横跨路面）+ 下一个门脚下的发光地面条。
##
## 门上有两样跟「可读性」有关的东西：
##   * **光幕**：普通门是很淡的一层，下一个门换成金色 —— 不用小地图也知道往哪开；
##   * **地面光条**：下一个门脚下那道亮线，老远就能看见。
##
## 门**不挂号码牌**：第几个检查点由 HUD 的「检查点 n / m」面板说，
## 3D 场景里挂数字反而把画面搞得像游戏里贴了个 UI 元素。
func _make_gate(curtain_mesh: ArrayMesh, strip_mesh: ArrayMesh,
		p: Vector3, tan_value: Vector3, index: int) -> Area3D:
	var right := tan_value.cross(Vector3.UP).normalized()
	var basis_m := Basis(right, Vector3.UP, -tan_value)
	var gate := Area3D.new()
	gate.name = "Gate%d" % index
	gate.collision_layer = 0
	gate.collision_mask = 1
	gate.monitoring = true
	gate.global_transform = Transform3D(basis_m, p)
	var shape := BoxShape3D.new()
	shape.size = Vector3(10.0, 7.0, 3.0)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	cs.position = Vector3(0, 2.6, 0)
	gate.add_child(cs)
	# 光幕：一整片竖着的半透明光墙，横跨路面（替代原来的门框 + 横幅道具）
	#
	# 每块幕**各自一份材质**：淡出系数按这块幕离摄像机多远单独算。
	var curtain := MeshInstance3D.new()
	curtain.mesh = curtain_mesh
	var cmat := lib.make_gate_light_mat(
		MaterialLib.GATE_LIGHT_IDLE_COLOR, MaterialLib.GATE_LIGHT_IDLE_EMIT, 0.7)
	curtain.material_override = cmat
	gate.add_child(curtain)
	# 地面光条（只有下一个门亮起来时才显示）
	var strip := MeshInstance3D.new()
	strip.mesh = strip_mesh
	strip.visible = false
	gate.add_child(strip)
	gate.body_entered.connect(_on_gate_entered.bind(index))
	add_child(gate)
	gates.append(gate)
	_gates_by_index[index].append(gate)
	_gate_curtains[index].append(curtain)
	_gate_curtain_mats[index].append(cmat)
	_gate_strips[index].append(strip)
	return gate


## 光幕：一片竖着的半透明光墙，横跨路面。
##
## 比门框 + 横幅好在哪：老远就能看见（不用数门柱），车开过去是「穿过一片光」，
## 而且不挡视线 —— 看门框挡的是路面，看光幕挡的是空气。
##
## **宽度 10 m**：路面平直区只有 8 m（WorldGen.ROAD_HALF_WIDTH = 4），
## 两侧围栏在 ±6 m —— 光幕比围栏还宽的话，看起来就像门框戳到栏杆外面去了。
## 10 m 正好是「比路面宽一点、比围栏窄一点」。
func _build_gate_curtain_mesh() -> ArrayMesh:
	# 一片竖着的光幕（单面 quad，正反两面都看得到 —— 材质 CULL_DISABLED）。
	#
	# 浓淡靠**顶点色**：贴地那两个顶点 alpha=1、顶端那两个 alpha=0，
	# 越往上越透明 —— 光墙 / 光帘的质感。不用渐变贴图是因为 Godot 纹理
	# 坐标的 V 轴朝下，贴图渐变方向是反的。
	#
	# 自己建网格而不走 MeshBuilder.add_box：add_box 不带顶点色，
	# 而且盒子的侧面还得靠 UV 渐变，容易出「悬在半空的板子」。
	var w := 10.0
	var h := 3.9
	var verts := PackedVector3Array([
		Vector3(-w * 0.5, 0.0, 0.0), Vector3(w * 0.5, 0.0, 0.0),
		Vector3(w * 0.5, h, 0.0), Vector3(-w * 0.5, h, 0.0)])
	var norms := PackedVector3Array([
		Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1)])
	var cols := PackedColorArray([
		Color(1, 1, 1, 1.0), Color(1, 1, 1, 1.0),
		Color(1, 1, 1, 0.0), Color(1, 1, 1, 0.0)])
	var inds := PackedInt32Array([0, 1, 2, 0, 2, 3])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_COLOR] = cols
	arr[Mesh.ARRAY_INDEX] = inds
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return mesh


## 下一个门脚下的发光地面条
func _build_gate_strip_mesh() -> ArrayMesh:
	var b := MeshBuilder.new()
	b.add_box(Vector3(0, 0.06, 0), Vector3(9.4, 0.12, 1.4), lib.gate_strip_mat)
	return b.build()


## 过门时的反馈：**不另起特效，也不改颜色**，就让这片光幕自己
## 从当前的不透明度一路淡到没有，然后消失。
##
## 为什么不动颜色：门本来就是「一片光」，颜色一变就成了别的东西，
## 玩家得分辨「这是门变白了」还是「这是过门的特效」。
## 淡出和门的语义一致 —— 这道门被穿过去了、消耗掉了，所以它散了。
##
## 淡出的是**这个门号的所有光幕**（一个门号现在只有一块幕，但代码按整组淡出）。
func _trigger_gate_fade_out(index: int) -> void:
	if index < 0 or index >= _gate_curtains.size():
		return
	_fade_index = index
	_fade_t = 0.0


## 高亮「下一个检查点」的门。
##
## 高亮的是这个门号下的所有光条（一个门号现在只有一个物理门）。
func _set_gate_highlight(index: int) -> void:
	if _gate_highlight == index:
		return
	if _gate_highlight >= 0 and _gate_highlight < _gate_strips.size():
		for st in _gate_strips[_gate_highlight]:
			st.visible = false
	_gate_highlight = index
	if index < 0 or index >= _gate_strips.size():
		return
	for st in _gate_strips[index]:
		st.visible = true


## 光幕的可见性与浓淡：每帧统一算。
##
## 可见性：已经过去的门不显示（触发时淡掉），下一个门显示；
## 正在淡出的那一片额外保持可见，直到淡完。
## 浓淡：靠近摄像机时变薄（别贴脸糊屏）；过门的那一下一路淡到 0。
func _update_curtain_fade(delta: float) -> void:
	if _gate_curtain_mats.is_empty():
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var cp := cam.global_position
	var next_idx := 0
	if race != null:
		next_idx = race.next_gate
	# 淡出的进度
	var fade_out := 0.0
	if _fade_index >= 0:
		_fade_t += delta / GATE_FADE_OUT_DURATION
		fade_out = clampf(_fade_t, 0.0, 1.0)
		if _fade_t >= 1.0:
			_fade_index = -1
			_fade_t = 0.0
			fade_out = 1.0
	for index in _gate_curtain_mats.size():
		var mats: Array = _gate_curtain_mats[index]
		var curtains: Array = _gate_curtains[index]
		var is_next := index == _gate_highlight
		# 淡出的那一片在触发之前是「下一个门」（金色），高亮此刻已经挪走了，
		# 所以它要继续按金色算 —— 不然颜色会先跳一下再淡。
		var is_fading := index == _fade_index
		for i in mats.size():
			var m: StandardMaterial3D = mats[i]
			var c: MeshInstance3D = curtains[i]
			c.visible = index >= next_idx or is_fading
			if not c.visible:
				continue
			var base := MaterialLib.GATE_LIGHT_NEXT_COLOR if (is_next or is_fading) \
				else MaterialLib.GATE_LIGHT_IDLE_COLOR
			var col := base
			m.emission = MaterialLib.GATE_LIGHT_NEXT_EMIT if (is_next or is_fading) \
				else MaterialLib.GATE_LIGHT_IDLE_EMIT
			m.emission_energy_multiplier = 1.5 if (is_next or is_fading) else 0.7
			var d := cp.distance_to(c.global_position)
			var f := clampf((d - CURTAIN_FADE_NEAR) / (CURTAIN_FADE_FAR - CURTAIN_FADE_NEAR),
				0.0, 1.0)
			col.a *= f
			if is_fading:
				# 颜色不动，只是不透明度一路压到 0
				col.a *= 1.0 - fade_out
			m.albedo_color = col


## 把「下一个检查点」的门位置喂给 HUD（小地图上画黄圈）。
## 同一个门号下的所有物理位置都喂过去（现在每个门号只有一个门）。
func _update_hud_gate() -> void:
	if hud == null:
		return
	hud.next_gate_positions.clear()
	var idx := race.next_gate
	if idx < 0 or idx >= _gates_by_index.size():
		hud.show_next_gate = false
		return
	for g in _gates_by_index[idx]:
		hud.next_gate_positions.append(g.global_position)
	hud.next_gate_number = idx + 1
	hud.show_next_gate = not hud.next_gate_positions.is_empty()


func _build_cars() -> void:
	# 新一局：车灯回到「跟时间档走」（夜里自动开），手动切灯的状态不留到下一局
	_lights_manual = -1
	_car_model = CarModel.get_model(_car_path, _car_yaw)
	if _car_model == null:
		push_error("车模载入失败：%s" % _car_path)
		return

	# AI 车的漆色每次开赛重新抽：同一个随机源，不碰全局 RNG
	# （全局 RNG 还被别处用着，碰了会搅乱那些地方的可复现性）。
	_paint_rng.randomize()

	# 难度只影响 AI 的强度（驾驶参数 + 轮胎），玩家车的物理一点不碰。
	# 菜单传来的选择优先（玩家在菜单里点的就是他要的）；
	# 无头门禁走 --nomenu 时 _selection 是空的，回落到设置文件里的值。
	# 难度是枚举档位：菜单 / 设置文件存的是 int，这里用 as 转成枚举类型，
	# 数值不变（越界的档位下面统一回落到中等）。
	_difficulty = int(_selection.get("difficulty", GameSettings.get_difficulty())) as GameDifficulty.Level
	if _difficulty < 0 or _difficulty >= GameDifficulty.count():
		_difficulty = GameDifficulty.Level.NORMAL

	# 这套调教实测出来的车辆能力（极速 / 横向极限 / 制动极限）。
	# 玩家车和 AI 车用同一套调教，所以两边能力同量级；
	# 难度档只在这之上再叠一层倍率（见 _apply_capability 的调用处）。
	var cap := VehicleTuning.capability(_tuning_id)

	# 胎痕收集器：所有车共用一个 MultiMesh（整个场景一个 draw call）。
	# 先清空 —— 换图 / 重开比赛时上一场的痕不能留着。
	if tire_marks == null:
		tire_marks = TireMarks.new()
		tire_marks.name = "TireMarks"
		add_child(tire_marks)
	tire_marks.path = path
	# 胎痕颜色跟群系走：雪地上的痕是暗灰蓝，不是黑泥
	tire_marks.set_tint(lib.tire_tint)
	tire_marks.clear_marks()

	# 夜间档才开灯（玩家车和 AI 车一样 —— 只有玩家有灯的路才不公平）
	var lights_on := Daylight.wants_headlights(_time_of_day)

	player = CarFactory.build_car(lib, _car_model, "PlayerCar", _tuning_id, _car_paint) as RallyCar
	player.is_player = true
	player.tire_marks = tire_marks
	player.grip = RallyCar.DEFAULT_GRIP
	# 赛道：轮胎靠它查「这里是柏油还是土路」（柏油段摩擦更高，见 car.gd）
	player.track_path = path
	player.set_headlights(lights_on if _lights_manual < 0 else _lights_manual == 1)
	_apply_capability(player, cap)
	var start_idx := path.start_index
	# 靠右行驶：车发在**右车道**（路面中线往右一个车道），不是中线上
	var sp := path.lane_point(start_idx)
	var stan := path.tangent_at(start_idx)
	_place_car_on_ground(player, sp, atan2(-stan.x, -stan.z), path.surface_normal(start_idx))
	_last_checkpoint = sp
	_last_yaw = atan2(-stan.x, -stan.z)
	add_child(player)

	if _demo_autopilot:
		var demo := AIDriver.new()
		# 演示车只走主线（不分叉）：门禁 / 截图要的是一条确定的路线
		demo.setup(player, path.build_route())
		# 演示车的参数**不跟难度走**：它开的是玩家车，而玩家车的物理是固定的，
		# 按困难档（对手轮胎更好）去开玩家车反而容易翻车。
		# 演示 / 截图用的是一套保守参数，真实玩家可以用 R 键复位。
		demo.max_speed = 24.0
		demo.safety_factor = 0.80
		# 演示车开的就是玩家车 —— 橡皮筋会拿「玩家进度」跟「自己进度」比，
		# 等于自己追自己，必须关掉。
		demo.rubber_band_enabled = false
		add_child(demo)
		_demo_driver = demo

	# AI 车的漆色：洗一副牌，一人一张，同一局里**不重色**。
	# 原来是「同款车同色」，场上两台 911 一模一样；现在三台三个颜色，
	# 一眼能分清谁是谁。玩家的漆色跟 AI 无关 —— 玩家那台是选车页挑的。
	var paint_deck := CarPaint.shuffled_ids(_paint_rng)

	for i in AI_COUNT:
		# 时间赛只有玩家一辆车：不生成 AI 车，也不建 AI 驱动
		if _is_time_trial():
			break
		var idx := _grid_index(i)
		# 靠右行驶：AI 也排在右车道（跟玩家同一条线）
		var ap := path.lane_point(idx)
		var atan_val := path.tangent_at(idx)
		# AI 开玩家没选的那几台车，一台一个车型，场上好认
		var spec := _ai_car_spec(i)
		var model := CarModel.get_model(str(spec["model"]),
			float(spec.get("yaw", 0.0)))
		var paint := CarPaint.build_spec(spec,
			str(paint_deck[i % paint_deck.size()]))
		var car := CarFactory.build_car(lib, model, "AICar%d" % i, _tuning_id,
			paint) as RallyCar
		car.is_player = false
		car.tire_marks = tire_marks
		car.set_headlights(lights_on)
		# 赛道：轮胎靠它查「这里是柏油还是土路」（柏油段摩擦更高，见 car.gd）
		car.track_path = path
		# 轮胎按难度给：grip 和横向能力 / 制动能力必须同步改，
		# 否则 AI 会按旧能力限速，在新能力下显得过于保守（见 GameDifficulty）。
		car.grip = GameDifficulty.ai_grip(_difficulty)
		# 能力先取这套调教的实测值，再乘难度档的**倍率**：
		# 难度档存的是绝对值（按漂移调教标的），直接用会在别的调教里限错速。
		_apply_capability(car, cap)
		car.max_lateral_accel *= GameDifficulty.ai_lat_accel_ratio(_difficulty)
		car.max_brake_decel *= GameDifficulty.ai_brake_decel_ratio(_difficulty)
		_place_car_on_ground(car, ap, atan2(-atan_val.x, -atan_val.z), path.surface_normal(idx))
		add_child(car)
		var drv := AIDriver.new()
		drv.setup(car, path.build_route(_ai_take(i)))
		# 直线极速上限按**这套调教自己的极速**给（难度档只给倍率）：
		# 漂移调教的车极速跟街机调教差很远，写死绝对值就会一头快一头慢。
		drv.max_speed = float(cap["top_speed"]) * GameDifficulty.ai_max_speed_ratio(_difficulty) \
			+ float(i) * float(cap["top_speed"]) * GameDifficulty.ai_spread_ratio(_difficulty)
		drv.safety_factor = GameDifficulty.ai_safety(_difficulty)
		# 橡皮筋：AI 按与玩家的赛道进度差微调速度，把圈速差收窄。
		# 进度口径跟名次一致（圈数 + 圈内比例）。
		drv.player_progress_provider = Callable(self, "_player_race_progress")
		drv.progress_length = path.total_length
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
	# 天空、雾、太阳全部按群系取（见 Biome.THEMES 的 "env"）。
	# 以前这里是写死的一套沙漠配色，三张图看起来像同一张图换了赛道。
	#
	# 上面再叠一层时间预设（Daylight）：群系决定「这是哪片地」，
	# 时间决定「现在几点」。Daylight.apply 返回的是深拷贝 —— Biome.env_of()
	# 给的是共享表的引用，直接改会污染群系表（换张图还带着上一张的时间）。
	var env_cfg: Dictionary = Daylight.apply(Biome.env_of(_map_theme), _time_of_day)

	var sky := Sky.new()
	if _use_sky3d:
		sky.sky_material = _build_sky3d_material(env_cfg)
	else:
		var sky_mat := ProceduralSkyMaterial.new()
		sky_mat.sky_top_color = env_cfg.get("sky_top", Color(0.22, 0.40, 0.72))
		sky_mat.sky_horizon_color = env_cfg.get("sky_horizon", Color(0.88, 0.78, 0.60))
		sky_mat.sky_curve = float(env_cfg.get("sky_curve", 0.15))
		sky_mat.ground_horizon_color = env_cfg.get("ground_horizon", Color(0.84, 0.72, 0.54))
		sky_mat.ground_bottom_color = env_cfg.get("ground_bottom", Color(0.38, 0.31, 0.24))
		sky_mat.sun_angle_max = 9.0
		sky_mat.sun_curve = 0.12
		sky.sky_material = sky_mat
		_sky3d_mat = null

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = float(env_cfg.get("ambient", 0.95))
	# ACES 而不是 AgX：AgX 会把沙漠的暖橙和蓝天一起压成灰，
	# 这个项目的美术是「高饱和低多边形」，色调映射不能替美术做决定。
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = 1.0

	# --- 屏幕空间环境光遮蔽 ---
	# 沙漠正午本来就没有强烈的明暗对比，全靠 AO 把东西「钉」在地上：
	# 车底、栏杆底、石头底会有一圈接触暗部。没有它，所有道具都像贴片浮在沙上。
	env.ssao_enabled = true
	env.ssao_radius = 2.2
	env.ssao_intensity = 3.0
	env.ssao_power = 1.5
	env.ssao_detail = 0.5
	env.ssao_light_affect = 0.15

	# --- 辉光 ---
	# 只让高光溢出（车灯、反光边线、被太阳直射的沙脊），不是给整个画面加滤镜。
	env.glow_enabled = true
	env.glow_intensity = 0.55
	env.glow_strength = 1.0
	env.glow_bloom = 0.08
	env.glow_hdr_threshold = 1.1
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE

	# --- 体积雾 ---
	# 阳光穿过沙尘形成光柱 / 空气感，这是「次世代」观感里最显眼的一项。
	# 密度要克制：雾是「穿过体积」累积的，密度一高连头顶的蓝天都会被糊成灰。
	# 0.004 × 64 m ≈ 0.25 光学厚度 —— 远处有一点空气感，天还蓝着。
	env.volumetric_fog_enabled = true
	env.volumetric_fog_density = float(env_cfg.get("vol_density", 0.004))
	env.volumetric_fog_albedo = env_cfg.get("vol_albedo", Color(0.90, 0.82, 0.68))
	env.volumetric_fog_anisotropy = 0.3
	env.volumetric_fog_length = 64.0
	env.volumetric_fog_detail_spread = 2.0
	env.volumetric_fog_emission = Color(0.0, 0.0, 0.0)
	env.volumetric_fog_emission_energy = 0.0
	env.volumetric_fog_gi_inject = 0.0

	# --- SDFGI：真·间接光（默认关）---
	# 沙地会把阳光反弹回物体底部，暗部不再是死黑。
	# 实测（1280×720）：开着 FPS 120 → 94（-22%），画面上看不出差别 ——
	# 原因有两个：一是这个场景是「正午开阔沙漠」，直射阳光压过一切间接光；
	# 二是 SDFGI 的探针网格跟着摄像机走，追尾视角下高速行驶还会看到间接光跳变。
	# 留着配置：以后场景有峡谷 / 室内 / 多层结构时，这一段直接打开就有用。
	env.sdfgi_enabled = false
	env.sdfgi_cascades = 4
	env.sdfgi_min_cell_size = 0.4
	env.sdfgi_read_sky_light = true
	env.sdfgi_bounce_feedback = 0.0
	env.sdfgi_energy = 1.0
	env.sdfgi_normal_bias = 1.6
	env.sdfgi_probe_bias = 1.6

	# --- 屏幕空间反射 ---
	# 车漆 / 车窗反射地面和天空，车身不再是纯色块。
	env.ssr_enabled = true
	env.ssr_max_steps = 48
	env.ssr_fade_in = 0.2
	env.ssr_fade_out = 2.0
	env.ssr_depth_tolerance = 0.3

	# 远景雾：只管远处褪色，密度比原来低一半（有体积雾了，别再糊一层）
	env.fog_enabled = true
	env.fog_light_color = env_cfg.get("fog_color", Color(0.87, 0.79, 0.64))
	env.fog_density = float(env_cfg.get("fog_density", 0.0013))
	env.fog_sun_scatter = float(env_cfg.get("fog_scatter", 0.4))
	env.fog_sky_affect = 0.0
	env.fog_aerial_perspective = 0.3

	var we := WorldEnvironment.new()
	we.name = "WorldEnvironment"
	we.environment = env
	add_child(we)
	_env = env

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = env_cfg.get("sun_angle", Vector3(-46.0, -128.0, 0.0))
	sun.light_color = env_cfg.get("sun_color", Color(1.0, 0.95, 0.86))
	sun.light_energy = float(env_cfg.get("sun_energy", 1.35))
	sun.shadow_enabled = not _no_shadow
	# 4 段 CSM：近处细、远处粗，一路铺到 220 m，
	# 远处山脊和弯道边的道具才不会「影子一刀切断」
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 220.0
	sun.directional_shadow_fade_start = 0.92
	sun.shadow_blur = 1.1
	# ⚠️ 太阳必须先 add_child：天空着色器把场景里**第一个**平行光当太阳
	# （LIGHT0_DIRECTION）、第二个当月亮（LIGHT1_DIRECTION）。
	# Godot 4 的 Light3D 没有 light_priority 属性（试过，报「Invalid assignment」），
	# 顺序只能靠「谁先加进场景树」来定 —— 场景遍历是按子节点顺序的，
	# 所以下面月亮晚加，就一定排在第二个。
	add_child(sun)
	_sun = sun

	# --- 月亮（只有夜间档才有）---
	#
	# 位置取太阳的对面（方位角 +180°、高度角抬到 52°）：
	# 太阳从哪边落下，月亮就从哪边升起来。
	# 月亮不发光（light_energy 很低），它是「照亮地面的第二盏光」，
	# 天空里的月盘是着色器按 LIGHT1_DIRECTION 画出来的 ——
	# 所以它必须是场景里的**第二个**平行光（太阳先 add_child，见上面）。
	if Daylight.has_moon(_time_of_day):
		var moon := DirectionalLight3D.new()
		moon.name = "Moon"
		var sun_angle: Vector3 = env_cfg.get("sun_angle", Vector3(-46.0, -128.0, 0.0))
		moon.rotation_degrees = Vector3(-52.0, sun_angle.y + 180.0, 0.0)
		moon.light_color = Daylight.MOON_COLOR
		moon.light_energy = Daylight.MOON_ENERGY
		moon.shadow_enabled = not _no_shadow
		moon.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
		moon.directional_shadow_max_distance = 220.0
		moon.directional_shadow_fade_start = 0.92
		moon.shadow_blur = 1.1
		add_child(moon)
		# 夜里月光才是主光，影子归它；太阳只留一点点方向光当余晖，
		# 让它继续投影会出现两道影子。
		sun.shadow_enabled = false

	# 图形设置在这里套第一次：环境、太阳光都齐了，
	# 是第一次能把整套图形设置落到渲染管线上的时机。
	_apply_graphics()


## 建 Sky3D 的天空材质（方案 A：只借着色器）。
##
## 着色器里有几个量是 SkyDome 节点算出来的派生量（beta_ray / beta_mie / mie 相位），
## 这里照它的算法用 ScatterLib 算一遍；其余直接按群系的 env 键填。
## 太阳方向不用设：着色器读 LIGHT0_DIRECTION，我们自己的太阳光就是 LIGHT0。
## 月亮 / 星空固定关掉：项目只有白天，而白天它们本来就会被 angle_mult.z 乘成 0；
## 颜色设成黑是为了低太阳角度时也不冒出来。
func _build_sky3d_material(env_cfg: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = SKY3D_SHADER

	# --- 大气散射 ---
	var wavelengths: Vector3 = env_cfg.get("atm_wavelengths", Vector3(680.0, 550.0, 440.0))
	m.set_shader_parameter("atm_beta_ray", SKY3D_SCATTER.compute_beta_ray(
		SKY3D_SCATTER.compute_wavelenghts(SKY3D_SCATTER.compute_wavelenghts_lambda(wavelengths))))
	m.set_shader_parameter("atm_beta_mie", SKY3D_SCATTER.compute_beta_mie(
		float(env_cfg.get("atm_mie", 0.07)), float(env_cfg.get("atm_turbidity", 0.001))))
	m.set_shader_parameter("atm_darkness", float(env_cfg.get("atm_darkness", 0.5)))
	m.set_shader_parameter("atm_sun_intensity", float(env_cfg.get("atm_sun_intensity", 18.0)))
	m.set_shader_parameter("atm_day_tint", env_cfg.get("atm_day_tint", Color(0.808, 0.91, 1.0)))
	m.set_shader_parameter("atm_horizon_light_tint",
		env_cfg.get("atm_horizon_light_tint", Color(0.98, 0.635, 0.463)))
	# 夜间色：白天是全透明（没有夜间），夜间档给一点深蓝
	# （着色器用它给大气加一层很淡的夜间散射）
	m.set_shader_parameter("atm_night_tint", env_cfg.get("atm_night_tint", Color(0.0, 0.0, 0.0, 0.0)))
	m.set_shader_parameter("atm_level_params", Vector3(1.0, 0.0, 0.0))
	m.set_shader_parameter("atm_thickness", float(env_cfg.get("atm_thickness", 0.7)))
	m.set_shader_parameter("horizon_offset", 0.0)
	m.set_shader_parameter("ground_color", env_cfg.get("sky_ground", Color(0.3, 0.3, 0.3)))
	m.set_shader_parameter("color_correction", Vector2(
		float(env_cfg.get("sky_tonemap_level", 0.0)), float(env_cfg.get("sky_exposure", 1.0))))

	# --- 太阳：日盘 + 云的着色都用我们自己的太阳光颜色 ---
	m.set_shader_parameter("sun_light_color", env_cfg.get("sun_color", Color(1.0, 0.95, 0.86)))
	m.set_shader_parameter("sun_disk_color", env_cfg.get("sun_disk_color", Color(1.0, 0.95, 0.86)))
	m.set_shader_parameter("sun_disk_size", float(env_cfg.get("sun_disk_size", 0.02)))
	m.set_shader_parameter("sun_disk_intensity", float(env_cfg.get("sun_disk_intensity", 30.0)))
	m.set_shader_parameter("atm_sun_mie_tint", Color.WHITE)
	m.set_shader_parameter("atm_sun_mie_intensity", 1.0)
	m.set_shader_parameter("atm_sun_partial_mie_phase", SKY3D_SCATTER.get_partial_mie_phase(0.8))

	# --- 月亮 / 星空 ---
	#     白天档这些颜色全是黑的（表里没有就取默认黑），
	#     夜间档才给真值 —— 星空是着色器按太阳落到地平线以下自动淡入的
	#     （angle_mult.z），这里只管颜色。
	#     moon_size 不能设 0：那时 moon_normal = normalize(0) 会出 NaN，
	#     NaN 乘 0 还是 NaN，会把整片天空染坏。moon_matrix 给单位阵同理（避免 atan(0,0)）。
	m.set_shader_parameter("moon_texture", SKY3D_MOON_TEX)
	m.set_shader_parameter("moon_matrix", Basis.IDENTITY)
	m.set_shader_parameter("moon_size", float(env_cfg.get("moon_size", 0.07)))
	m.set_shader_parameter("moon_color", env_cfg.get("moon_color", Color(0.0, 0.0, 0.0)))
	m.set_shader_parameter("atm_moon_mie_tint", env_cfg.get("atm_moon_mie_tint", Color(0.0, 0.0, 0.0)))
	m.set_shader_parameter("atm_moon_mie_intensity", float(env_cfg.get("atm_moon_mie_intensity", 0.0)))
	m.set_shader_parameter("atm_moon_partial_mie_phase", SKY3D_SCATTER.get_partial_mie_phase(0.8))
	m.set_shader_parameter("starmap_texture", SKY3D_STARMAP_TEX)
	m.set_shader_parameter("starmap_color", env_cfg.get("starmap_color", Color(0.0, 0.0, 0.0, 1.0)))
	m.set_shader_parameter("star_field_texture", SKY3D_STARFIELD_TEX)
	m.set_shader_parameter("star_field_color", env_cfg.get("star_field_color", Color(0.0, 0.0, 0.0)))
	m.set_shader_parameter("star_scintillation", 0.0)
	m.set_shader_parameter("noise_tex", SKY3D_NOISE_TEX)

	# --- 云 ---
	m.set_shader_parameter("cirrus_texture", SKY3D_CIRRUS_TEX)
	m.set_shader_parameter("cirrus_visible", bool(env_cfg.get("cirrus_visible", true)))
	m.set_shader_parameter("cirrus_coverage", float(env_cfg.get("cirrus_coverage", 0.5)))
	m.set_shader_parameter("cirrus_intensity", float(env_cfg.get("cirrus_intensity", 2.0)))
	m.set_shader_parameter("cirrus_thickness", 1.7)
	m.set_shader_parameter("cirrus_absorption", 2.0)
	m.set_shader_parameter("cirrus_sky_tint_fade", 0.5)
	m.set_shader_parameter("cirrus_size", 1.0)
	m.set_shader_parameter("cirrus_uv", Vector2(0.16, 0.11))
	m.set_shader_parameter("cumulus_texture", SKY3D_CUMULUS_TEX)
	m.set_shader_parameter("cumulus_visible", bool(env_cfg.get("cumulus_visible", true)))
	m.set_shader_parameter("cumulus_coverage", float(env_cfg.get("cumulus_coverage", 0.55)))
	m.set_shader_parameter("cumulus_intensity", float(env_cfg.get("cumulus_intensity", 0.6)))
	m.set_shader_parameter("cumulus_thickness", 0.0243)
	m.set_shader_parameter("cumulus_absorption", 2.0)
	m.set_shader_parameter("cumulus_noise_freq", 2.7)
	m.set_shader_parameter("cumulus_sky_tint_fade", 0.0)
	m.set_shader_parameter("cumulus_size", 0.5)
	m.set_shader_parameter("cumulus_partial_mie_phase", SKY3D_SCATTER.get_partial_mie_phase(0.206))
	m.set_shader_parameter("cumulus_mie_intensity", 1.0)
	m.set_shader_parameter("clouds_night_color", Color(0.09, 0.094, 0.129))
	m.set_shader_parameter("cumulus_position", _cumulus_pos)
	m.set_shader_parameter("cirrus_position1", _cirrus_pos1)
	m.set_shader_parameter("cirrus_position2", _cirrus_pos2)

	# --- 风：照 SkyDome 的换算（m/s → 着色器单位，方向零度 = 北，着色器 +X 为零）---
	var wind_speed := float(env_cfg.get("wind_speed", 1.0))
	_cloud_velocity = Vector2.from_angle(deg_to_rad(float(env_cfg.get("wind_direction", 0.0)) - 90.0)) \
		* wind_speed * SKY3D_WIND_FACTOR

	_sky3d_mat = m
	return m


## 把图形设置套到渲染管线上。
##
## 视口级的（抗锯齿 / 渲染分辨率 / 帧率上限）任何时候都能生效；
## 环境级的（后处理开关）和阴影要等世界建好、环境和太阳光都在了才套得上。
## 所以世界没建起来时 _env / _sun 是 null —— apply() 里有判空，主菜单阶段也能改。
##
## --noshadow 是命令行强制关阴影，优先级压过图形设置里的阴影档位。
func _apply_graphics() -> void:
	# 世界拆掉之后 _env / _sun 指向的是已释放的节点，
	# 直接用会报「previously freed instance」。这里先过一遍有效性。
	var env: Environment = null
	if is_instance_valid(_env):
		env = _env
	var sun: DirectionalLight3D = null
	if is_instance_valid(_sun):
		sun = _sun
	GraphicsSettings.apply(get_viewport(), env, sun)
	if sun != null and _no_shadow:
		sun.shadow_enabled = false


## 相机节点：Terrain3D 进树时就得有相机（clipmap 靠它决定 LOD），
## 而玩家车要等 _build_cars 才有，所以这里只建架子，target 留空。
func _ensure_camera() -> void:
	if camera != null and is_instance_valid(camera):
		return
	camera = CameraRig.new()
	camera.name = "Camera"
	add_child(camera)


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
	hud.set_track(path)
	layer.add_child(hud)

	# 相机节点在 _build_terrain 里就建好了（Terrain3D 进树时就要有相机），
	# 这里只把玩家车交给它。
	_ensure_camera()
	# 上次用的视角（写盘了）：开赛就带着它
	camera.setup(player, LookSettings.view_index())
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

	# 车辆音效层：胎噪 / 撞击 / 过检查点音
	sfx = AudioFx.new()
	sfx.name = "AudioFx"
	add_child(sfx)
	sfx.setup(player)
	player.impact.connect(_on_player_impact)


func _make_race() -> void:
	race = RaceManager.new()
	race.name = "RaceManager"
	race.total_laps = _map_laps
	race.gate_count = GATE_COUNT
	# 单圈（点到点）赛道：过完最后一个检查点就完赛
	race.sprint = not path.closed
	# 时间赛：只有玩家一辆车，不排名次
	race.time_trial = _is_time_trial()
	add_child(race)

	race.lap_completed.connect(_on_lap_completed)
	race.checkpoint_passed.connect(_on_checkpoint)
	race.race_finished.connect(_on_race_finished)
	race.countdown_finished.connect(_on_countdown_finished)

	race.racers.append({"node": player, "progress": 0.0})
	for c in ai_cars:
		race.racers.append({"node": c, "progress": 0.0})


func _start_race() -> void:
	if bgm:
		bgm.play_race()
	player.throttle_input = 0.0
	player.brake_input = 0.0
	player.steering_input = 0.0
	player.handbrake_input = 0.0
	player.park()
	_set_gate_highlight(0)
	race.start_countdown()
	# 开赛了：锁住鼠标，鼠标移动就能转视角
	_capture_mouse()


# ---------------------------------------------------------------- 运行时

func _process(delta: float) -> void:
	# Sky3D 的云飘动。按固定间隔批量推一次，别每帧改天空材质（radiance 会跟着重算）。
	if _sky3d_mat == null:
		return
	_cloud_tick += delta
	if _cloud_tick < SKY3D_CLOUD_TICK:
		return
	var step := _cloud_tick
	_cloud_tick = 0.0
	_cumulus_pos += _cloud_velocity * step
	# 卷云比积云慢（SkyDome 的 cirrus_speed_reduction = 0.2），并按 1.0 回绕
	var cirrus_step := _cloud_velocity * step * 0.2
	_cirrus_pos1 = (_cirrus_pos1 + cirrus_step).posmod(1.0)
	_cirrus_pos2 = (_cirrus_pos2 + cirrus_step).posmod(1.0)
	_sky3d_mat.set_shader_parameter("cumulus_position", _cumulus_pos)
	_sky3d_mat.set_shader_parameter("cirrus_position1", _cirrus_pos1)
	_sky3d_mat.set_shader_parameter("cirrus_position2", _cirrus_pos2)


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
		audio.update_engine(player.speed, player.throttle_amount, player.current_gear)
	if sfx:
		sfx.update_vehicle(player)
	_update_flip_hint()
	_update_curtain_fade(delta)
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


## 玩家翻车时给出复位提示（只提示一次，避免刷屏）
func _update_flip_hint() -> void:
	var flipped := player.is_flipped()
	if flipped and not _flip_hint_shown:
		_flip_hint_shown = true
		if hud:
			hud.push_message(I18n.t("hud.flipped"), 2.5, Color(1.0, 0.45, 0.30))
			hud.play_flip()
	elif not flipped:
		_flip_hint_shown = false


func _print_race_state() -> void:
	var ai0 := 0.0
	var ai_dist := 0.0
	var ai_idx := 0
	if ai_drivers.size() > 0:
		ai0 = ai_drivers[0].progress()
		var c0: RallyCar = ai_cars[0]
		path.nearest(c0.global_position.x, c0.global_position.z)
		ai_dist = path.last_dist
		ai_idx = ai_drivers[0].target_index
	path.nearest(player.global_position.x, player.global_position.z)
	print("[race] lap=%d/%d gate=%d hits=%d spd=%.1f | pidx=%d pprog=%.3f (raw idx=%d dist=%.1f) | ai0=%.2f aiidx=%d off=%.1f | rank=%d | fps=%d" % [
		race.completed_laps, race.total_laps, race.next_gate, race.checkpoints_hit,
		player.speed, _player_idx, _player_progress, path.last_index, path.last_dist,
		ai0, ai_idx, ai_dist, race.player_rank, Engine.get_frames_per_second()])


func _handle_input() -> void:
	if _demo_autopilot:
		return
	# 切视角跟「车能不能动」无关：倒计时期间也允许 —— 等发车的时候先把视角摆好。
	# 比赛结束后不许：那时弹的是结算页，按键归它。
	if Input.is_action_just_pressed("camera") and camera \
			and race.state != RaceManager.State.FINISHED:
		_cycle_camera()
	if race.state == RaceManager.State.COUNTDOWN or race.state == RaceManager.State.FINISHED:
		player.throttle_input = 0.0
		player.brake_input = 0.0
		player.steering_input = 0.0
		player.handbrake_input = 0.0
		if race.state == RaceManager.State.COUNTDOWN:
			# 倒计时必须原地不动：起点在 9.9% 的上坡上，
			# 不锁住车会沿坡往回溜（实测倒计时 4 s 后退 7.5 m）。
			if not player.is_parked():
				player.park()
		else:
			# 比赛结束：车自然滑行减速，停下后自动锁住（避免在坡上慢慢往后溜）。
			# 重开不用键盘了 —— 结束时弹出来的结算页上有「重新开始」按钮，
			# 焦点就落在它上面，按 Enter 直接触发。
			player.unpark()
			player.auto_park = true
		return
	if player.is_parked():
		player.unpark()
	player.auto_park = false

	# 玩家输入 → GEVP 原生输入量（倒挡时油门/刹车的含义会互换，
	# 那部分逻辑在 RallyCar.read_player_input 里）。
	player.read_player_input()

	if Input.is_action_just_pressed("reset_car"):
		_reset_to_checkpoint()
	if Input.is_action_just_pressed("toggle_hud") and hud:
		hud.visible = not hud.visible
	if Input.is_action_just_pressed("horn"):
		# AI 不会按喇叭 —— 只有玩家按（用户明确要求）
		if sfx:
			sfx.play_horn()
	if Input.is_action_just_pressed("headlights"):
		_toggle_headlights()


## 手动画灯：现在是亮着就关掉，是灭的就打开。
##
## 跟时间档自动开灯的关系：**手动切过一次之后，这一局就以手动为准**，
## 不再被时间档覆盖（夜里自动开的灯也能手动关掉）。
func _toggle_headlights() -> void:
	if player == null:
		return
	_lights_manual = 0 if player.headlights_on() else 1
	player.set_headlights(_lights_manual == 1)
	if sfx:
		sfx.play_light_switch()


## 切换视角（循环），并把新视角写盘 —— 下次开赛还是它。
func _cycle_camera() -> void:
	camera.cycle_view()
	LookSettings.set_value(LookSettings.Opt.VIEW, camera.view)


func _reset_to_checkpoint() -> void:
	_place_car_on_ground(player, _last_checkpoint, _last_yaw, path.surface_normal(_player_idx))
	if hud:
		hud.push_message(I18n.t("hud.reset_done"), 1.2, Color(0.9, 0.95, 1.0))
		hud.play_reset()


func _update_progress() -> void:
	# 玩家沿赛道的单调进度（用于名次比较）
	path.nearest(player.global_position.x, player.global_position.z)
	var idx := path.last_index
	if idx >= 0:
		var n := path.sample_count
		if path.closed:
			var d := (idx - _player_idx + n) % n
			# n / 2 是「半圈的采样点数」，刻意用整除（向下取整）；
			# 改成浮点会让「过半圈」的判定差半个采样点，所以保留整数除法。
			@warning_ignore("integer_division")
			if d < n / 2:
				_player_idx = idx
			_player_progress = float(_player_idx) / float(n)
		else:
			# 单圈：没有绕回，索引直接比。只挡住「一下子退回很远」，
			# 倒车 / 被撞回去几米仍然如实反映在进度里。
			# n / 4 是「四分之一赛道的采样点数」，刻意用整除（向下取整）；
			# 改成浮点会让回退阈值差半个采样点，所以保留整数除法。
			@warning_ignore("integer_division")
			if idx >= _player_idx - n / 4:
				_player_idx = idx
			_player_progress = float(_player_idx) / float(maxi(n - 1, 1))
	race.racers[0]["progress"] = _player_progress + float(race.completed_laps)
	for i in ai_drivers.size():
		race.racers[i + 1]["progress"] = ai_drivers[i].progress()
	_update_hud_gate()


func _on_gate_entered(body: Node, index: int) -> void:
	if race == null:
		return
	race.notify_gate(index, body)


func _on_checkpoint(_count: int, _total: int) -> void:
	# 记录最近通过的检查点，用于 R 键复位
	var passed := race.next_gate - 1
	if not race.sprint:
		passed = (passed + GATE_COUNT) % GATE_COUNT
	if passed >= 0 and passed < _gate_idx.size():
		var idx := _gate_idx[passed]
		_last_checkpoint = path.lane_point(idx)
		var tan_value := path.tangent_at(idx)
		_last_yaw = atan2(-tan_value.x, -tan_value.z)
	# 过了门要给反馈：玩家得知道「这个门算过了」。
	# **不弹文字**：画面正中那条「已过检查点 N」压在车前面，正好挡视线。
	# 反馈改成三样不挡路的：一声哔声 + 光幕淡掉 + 右上角「检查点 n / m」面板往前走一格。
	if sfx:
		sfx.play_gate()
	# 光幕自己淡到没有，然后消失
	_trigger_gate_fade_out(passed)
	_set_gate_highlight(race.next_gate)


func _on_lap_completed(lap: int, lap_time: float) -> void:
	if hud:
		hud.push_message(I18n.t("hud.lap_done") % [lap, RaceManager.format_time(lap_time)], 2.5)
		hud.play_lap()
	if race.best_lap == lap_time:
		if hud:
			hud.push_message(I18n.t("hud.new_best"), 2.0, Color(0.4, 1.0, 0.5))
			hud.play_best()


func _on_countdown_finished() -> void:
	player.unpark()
	for d in ai_drivers:
		d.active = true
	if _demo_driver:
		_demo_driver.active = true
	if hud:
		# GO 画在**倒计时数字同一个位置**（HUD._draw_center 里画），
		# 不走消息队列 —— 消息队列画在屏幕正中偏下，跟数字对不上。
		hud.show_go()


## 完赛：弹结算页（总用时 / 最快圈 / 名次 + 重新开始 / 返回主菜单）
##
## 不再用 HUD 消息报成绩了：结算页盖在画面正中，HUD 的消息正好画在
## 那个位置，两层字叠在一起谁也看不清。
func _on_race_finished(summary: Dictionary) -> void:
	if _pause_menu == null:
		return
	if hud:
		hud.play_finish()
	# 两列：标签 + 值。标签右对齐、值左对齐，
	# 各语言标签长度不同，分列才排得齐。
	var rows: Array = [
		[I18n.t("result.total_time"), RaceManager.format_time(float(summary["total_time"]))],
	]
	# 单圈没有「最快圈」这回事（一圈就是全程），不摆这一行
	if not race.sprint:
		rows.append([I18n.t("result.best_lap"), RaceManager.format_time(float(summary["best_lap"]))])
	# 时间赛没有对手，名次这行没有意义 —— 摆「P1 / 1」只会让人以为还有别人
	if not race.time_trial:
		rows.append([I18n.t("result.rank"), "P%d / %d" % [int(summary["rank"]), race.racer_total]])
	_pause_menu.show_result(rows)


func _restart() -> void:
	race.state = RaceManager.State.COUNTDOWN
	race.race_time = 0.0
	race.lap_time = 0.0
	race.best_lap = 0.0
	race.completed_laps = 0
	race.next_gate = 0
	race.checkpoints_hit = 0
	race._countdown = 2.999
	race._lap_running = false
	_set_gate_highlight(0)
	var start_idx := path.start_index
	_player_idx = 0
	# 靠右行驶：车发在**右车道**（路面中线往右一个车道），不是中线上
	var sp := path.lane_point(start_idx)
	var stan := path.tangent_at(start_idx)
	_place_car_on_ground(player, sp, atan2(-stan.x, -stan.z), path.surface_normal(start_idx))
	_last_checkpoint = sp
	_last_yaw = atan2(-stan.x, -stan.z)
	player.park()
	for i in ai_cars.size():
		var idx := _grid_index(i)
		# 靠右行驶：AI 也排在右车道（跟玩家同一条线）
		var ap := path.lane_point(idx)
		var atan_val := path.tangent_at(idx)
		_place_car_on_ground(ai_cars[i], ap, atan2(-atan_val.x, -atan_val.z), path.surface_normal(idx))
	# AI 的 target_index 是**路线**上的下标（走分叉的路线比主线短，下标对不上主线），
	# 所以放完车再按车的实际位置重新定位，不能直接抄主线索引。
	for i in ai_drivers.size():
		var d := ai_drivers[i]
		d.active = false
		d.laps_done = 0
		d.target_index = d.route.nearest(ai_cars[i].global_position.x, ai_cars[i].global_position.z)
	if _demo_driver:
		_demo_driver.active = false
		_demo_driver.laps_done = 0
		_demo_driver.target_index = _demo_driver.route.nearest(
			player.global_position.x, player.global_position.z)
	race.start_countdown()
