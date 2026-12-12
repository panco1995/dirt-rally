class_name GameMenu
extends Control
## 菜单系统：主菜单 / 游戏模式 / 选车 / 选地图 / 设置 / 控制 / 难度 / 暂停。
##
## 全部用代码生成（项目里没有 .tscn UI），控件用标准 Control 节点而不是 _draw 自绘 ——
## 菜单要处理鼠标命中、焦点导航和按键捕获，自绘这些反而更容易出错。
##
## 页面用栈管理：_stack 最后一个是当前页，Esc 弹出一层。
##
## 目前每页只有少量可选项（9 辆车、4 张图），但结构按「可扩展到多辆多图」写：
## 选项都是数据驱动的（模式 / 车在代码的表里，地图在 maps/*.tres 文件里），
## 加内容只要改数据，不用改这套页面代码。
##
## **一个类，两种模式**（见 Mode）：
##   * Mode.MAIN —— 独立的主菜单，启动时显示的那套
##   * Mode.PAUSE —— 游戏中的暂停菜单，盖在游戏画面上
## 两种模式共用同一套页面、同一套样式（scripts/ui/menu_theme.gd），
## 所以暂停菜单和设置页摆在一起看不出是两套东西。

signal start_game(config: Dictionary)
signal quit_game()
## 暂停 / 结算页上玩家选了什么
signal pause_action(action: PauseAction)
## 暂停模式打开时发（main.gd 借此清掉 HUD 上的临时提示）
signal opened()
## 玩家换了语言（main.gd 靠它改窗口标题）
signal language_changed(code: String)
## 玩家改了图形设置（main.gd 靠它把新值套到渲染管线上）
signal graphics_changed()
signal look_changed()      ## 鼠标视角设置改了


## 这个实例扮演什么角色。
##
## Mode.MAIN：独立的主菜单。背景是那张不透明的渐变图，停在主菜单页，
##   Esc 只弹栈、不退出。
##
## Mode.PAUSE：游戏中的暂停菜单。盖在游戏画面上（背景换成一层压暗，
##   游戏还隐约在后面），停在「暂停」页；「设置 / 控制 / 难度」是它内部的页面，
##   跟主菜单共用同一套页面和改键逻辑。
##   打开时把整棵树暂停（物理、_process、比赛计时一起冻住），
##   所以这个模式必须 PROCESS_MODE_ALWAYS —— 暂停后默认节点不再处理输入，
##   不设 ALWAYS 就再也收不到 Esc（开了就关不掉）。
enum Mode { MAIN, PAUSE }

## 暂停页 / 结算页的动作。菜单只发信号，不自己改游戏状态。
enum PauseAction { RESUME, RESTART, MAIN_MENU }

## 用法：mode 必须在进树之前设好（_ready 才知道该怎么搭）。
var mode: Mode = Mode.MAIN
## Esc 能不能打开暂停菜单。主菜单还开着 / 世界还在加载的时候不行。
var can_open := false

enum Page { MAIN, MODE, CAR, MAP, SETTINGS, CONTROLS, DIFFICULTY, GRAPHICS, CAMERA, AUDIO, LANGUAGE, PAUSE, RESULT }

## 一个动作有几个绑定槽位（= 控制页表格里的「绑定1 / 绑定2」两列）
const BIND_SLOTS := 2
## 菜单内容的统一宽度：选项按钮和控制页表格都用它，整块居中。
## 之前按钮是占满整行的（1000 px），文字又靠左，看着空旷又别扭。
const CONTENT_WIDTH := 440.0
## 动作名列的宽度，让绑定列对齐成一张表
const NAME_COL_WIDTH := 180.0

## 配色与字体样式都在 MenuTheme 里 —— 暂停菜单用的是同一套，
## 两个菜单长得不一样会很别扭。
const ACCENT := MenuTheme.ACCENT
const TEXT := MenuTheme.TEXT
const TEXT_DIM := MenuTheme.TEXT_DIM
const PANEL_BG := Color(0.05, 0.06, 0.08, 0.72)

## 游戏模式。
## race = 竞速赛：3 圈计时，跟 3 台 AI 同场竞技。
## time = 时间赛：只有玩家一辆车，没有对手，只记录用时（环形赛道刷最快圈）。
## desc 只是元数据（以后做副标题 / tooltip 用），菜单里只显示名字。
const MODES := [
	{"id": "race", "name": "mode.race", "desc": "mode.race.desc", "enabled": true},
	{"id": "time", "name": "mode.time", "desc": "mode.time.desc", "enabled": true},
]

## 可选车辆。
##
## model 指向车模文件：BlendKit 下载的开源车模（bk_assets/models/cars/）。
## 各家坐标系不同（车头有朝 +Z 的、有朝 -Z 的、还有整辆车沿 X 轴排的），
## 所以要靠 yaw 绕 Y 轴转正，轮子从几何里认出来（见 CarModel）。
##
## yaw：绕 Y 轴转多少度能把车头摆到 -Z。
##   BMW E30   车头朝 +Z → 180
##   保时捷 911 车头朝 -Z → 0
##   奥迪 RS6  整辆车沿 X 轴、车头朝 -X → -90
##
## 车模的轮子位置、轮半径、车身尺寸由 CarModel 从模型里算出来，
## 所以这里只需要给 id 和显示名，不用手写任何物理参数。
##
## paint：漆面规格（见 CarPaint）。三台车的漆面结构完全不一样，各写各的：
##   materials —— 要上漆的材质名（全等匹配）
##   base      —— 这台车漆面贴图自己的底色（上色时当除数用）
##   default   —— 玩家没选过时的默认漆色（"original" = 保留素材原色）
const CARS := [
	{"id": "bmw_e30", "name": "car.bmw_e30", "desc": "car.bmw_e30.desc", "enabled": true,
		"model": "res://bk_assets/models/cars/bmw-e30-car/bmw-e30-car_gltf_godot.glb",
		"yaw": 180.0,
		# 漆面：E30 的红是**烘焙在 12 块面板贴图里**的，每块底色的明暗不一样
		# （0.24 ~ 0.45），但**色相完全一致**（G/R ≈ 0.43、B/R ≈ 0.45）——
		# 所以除掉一个平均底色就能得到整台车颜色一致的漆面，
		# 而各块之间原有的明暗差（引擎盖比侧板暗）会保留下来。
		# Body.013 是黑色塑料件、Plane.054 是橙色贴纸，都不在名单里。
		"paint": {
			"default": "original",
			"base": Color(0.377, 0.163, 0.171),
			"materials": ["Body.001_Baked", "Body.004_Baked", "Body.005_Baked",
				"Body.007_Baked", "Body.011_Baked", "Body.012_Baked",
				"Door_Baked", "Front Wheel Arc_Baked", "Hood_Baked",
				"Plane.004_Baked", "Plane.048_Baked", "Rear Wheel Arc_Baked"],
		}},
	{"id": "porsche_911", "name": "car.porsche_911", "desc": "car.porsche_911.desc", "enabled": true,
		"model": "res://bk_assets/models/cars/car-004-pourche-911-3d-model/car-004-pourche-911-3d-model_gltf_godot.glb",
		"yaw": 0.0,
		# 漆面：这张车的漆面贴图自带的是白漆（BODY 贴图 96.6% 是纯白），
		# 不染就是一台白模。三个材质：车身、尾翼、镜壳（镜壳贴图也是整块空白白，
		# 真车的镜壳跟车身同色）。车牌、刹车盘、玻璃不碰 —— 它们不是车漆。
		"paint": {
			# 默认 = 调色板第一个（original），玩家在选车页挑的颜色**不落盘**，
			# 下次进游戏回到这里 —— 三台车统一规则，不搞「这台特殊」。
			# 想让某台车有个专属默认色，把这一行改掉就行。
			"default": "original",
			"base": Color(0.939, 0.935, 0.939),
			"materials": ["bODY_Baked", "Spoiler_Baked", "Mirror_Baked"],
		}},
	{"id": "audi_rs6", "name": "car.audi_rs6", "desc": "car.audi_rs6.desc", "enabled": true,
		"model": "res://bk_assets/models/cars/car-006-audi-rs6-avant-2020/car-006-audi-rs6-avant-2020_gltf_godot.glb",
		"yaw": -90.0,
		# 漆面：RS6 的漆面材质**没有贴图**，颜色直接存在 albedo_color 里，
		# 所以上色就是直接写颜色，不用除基色（base 留白）。
		"paint": {
			"default": "original",
			"base": Color(1, 1, 1),
			"materials": ["Carpaint", "Carpaint_unique_WholeBody"],
		}},
]

## 可选地图。
##
## 地图定义**不在代码里**，一张图一个文件：maps/<id>.tres（见 MapDef / MapLibrary）。
## 文件里写齐了这张图的路线参数、景色参数和外观（群系）；
## 字段的含义见 MapDef 的注释，每个字段的默认值也在那儿。
##
## 加一张图 = 在 maps/ 里新建一个 .tres —— 菜单、生成、门禁、诊断脚本全都自己认出来，
## 这几处代码一行都不用改。

var _stack: Array[int] = [Page.MAIN]
var _pages: Dictionary = {}          ## Page -> Control
var _page_content: Dictionary = {}    ## Page -> Control（页面里放内容的那一层）
var _buttons: Dictionary = {}         ## Page -> Array[Button]
var _scroll_items: Dictionary = {}    ## Page -> VBoxContainer（可滚动页里的列表容器）
var _rows_items: Dictionary = {}      ## Page -> VBoxContainer（整块重建的动态行容器）
var _back_buttons: Dictionary = {}     ## Page -> Button（「返回」按钮，重建时不能重复建）
var _info_items: Dictionary = {}       ## Page -> VBoxContainer（说明文字，结算页用）
var _page_titles: Dictionary = {}      ## Page -> Label（页面标题，语言切换时要重刷）
var _title: Label
var _subtitle: Label
var _loading: Label
var _root_box: VBoxContainer
var _font: SystemFont

## GameInput 单例。
## 这里刻意**不用编译期标识符 GameInput** 取它：autoload 的标识符只有引擎跑起来之后
## 才是已注册状态，而这份脚本有可能在启动期就被急切编译（比如被无头门禁静态引用
## GameMenu 类型），那时 GameInput 解析不到，整个编译直接失败。
## 改成：用 class_name 拿类型（全局类，任何时候都能解析）+ 运行时按节点名取实例。
var _gi: InputBindings

## 按键捕获状态：非空时正在等玩家按下一个键
var _capturing := ""
## 正在改的是第几个绑定槽位（0 = 绑定1，1 = 绑定2）
var _capture_slot := 0
## 控制页的 action -> Array[Button]，每个动作两个绑定格子
var _control_buttons: Dictionary = {}
## 图形页：右边那列「当前值」按钮（按下标对应 GraphicsSettings.OPTIONS）
var _graphics_value_buttons: Array[Button] = []
## 图形页：左边那列设置项名字
var _graphics_name_labels: Array[Label] = []
var _look_value_buttons: Array[Button] = []
var _look_name_labels: Array[Label] = []
## 音频页：五个音量滑条（按下标对应 AudioSettings.OPTIONS）+ 右边的百分比 + 左边的名字
var _audio_sliders: Array[HSlider] = []
var _audio_value_labels: Array[Label] = []
var _audio_name_labels: Array[Label] = []
## 每一页可聚焦的控件（顺序 = 视觉顺序）：Page -> Array[Control]。
##
## 为什么要单独一份：音量页的滑条**不是 Button**，
## 只按 Button 走的话键盘玩家按 ↓ 会直接跳过所有滑条 —— 永远调不了音量。
var _focusables: Dictionary = {}
## 分组小标题（选车页预览面板底部的「引擎调教」那行）：语言切换时要跟着刷文字
var _group_labels: Array[Label] = []
## 引擎调教的按钮（排在选车页右侧预览面板的底部一行，不在 _buttons 表里）
var _tuning_buttons: Array[Button] = []
## 时间档位的按钮（排在选地图页右侧预览面板的底部一行，不在 _buttons 表里）
var _time_buttons: Array[Button] = []
## 车漆色板（排在选车页右侧预览面板的底部一行，不在 _buttons 表里）。
## 每一项是 {"button": Button, "boxes": {样式名: StyleBoxFlat}, "id": String} ——
## boxes 留着是为了能改「原色」那个方块的颜色（它要显示这台车自己的原色）。
var _paint_swatches: Array = []

## 菜单音效（点击 / 页面进出 / 确认…）。一次性的音，播放器池在 SfxPool 里。
var _audio: SfxPool = null
## 这一次按下的按钮要用哪种角色音（空 = 用默认逻辑）。
## 回调里如果会跳页面，_push / _pop 会看到它 —— 那样就只放角色音，不叠页面音。
var _role_override := ""

## 玩家挑过的漆色：{车型 id: 调色板 id}。
##
## **只活在这次运行里，不落盘** —— 玩家挑的颜色下次进游戏就没了，
## 回到调色板第一个（原色）。所以这里用内存字典，不走 GameSettings。
## 退出游戏再进来 = 新进程 = 这个字典是空的 = 一切回到默认。
var _paint_choice: Dictionary = {}

## 当前选择结果
var _mode_id := "race"
var _car_id := str(CARS[0]["id"])
## 当前**预览**里是哪台车（预览跟焦点走，可能跟选中的不是同一台）
var _preview_car_id := ""
## 当前选中的地图 id。
## 空 = 还没选；_ready 里会落成地图清单里的第一张（见 MapLibrary.default），
## 所以默认选中哪张图也跟着地图文件走，不写死在代码里。
var _map_id := ""
var _tuning_id := VehicleTuning.default_id()   ## 引擎调教（VehicleTuning 的 id）
var _time_index := 1                          ## 时间档位（Daylight 的下标）
var _car_preview: CarPreview = null   ## 选车页右侧的车模预览
var _map_preview: MapPreview = null   ## 选地图页右侧的路线预览


func _ready() -> void:
	# 必须用 set_anchors_and_offsets_preset：set_anchors_preset 只改 anchor、
	# 会「保持当前矩形」（把 offset 自动修正），于是控件尺寸还是初始的 0，
	# 容器不会按 anchor 拉伸 —— 表现为整块内容缩成内容宽度、挤在左上角。
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	if mode == Mode.PAUSE:
		# 暂停模式：树被 pause 住之后默认节点不再处理输入，
		# 不设 ALWAYS 就再也收不到 Esc —— 开了就关不掉，只能靠鼠标点「继续」。
		process_mode = Node.PROCESS_MODE_ALWAYS
	_gi = _find_input()
	# 菜单音效的播放器池。放在菜单节点底下 —— 菜单在哪个场景里建，
	# 声音就跟到哪儿去，不会漏到比赛画面里。
	_audio = SfxPool.new()
	_audio.name = "SfxPool"
	add_child(_audio)
	# 上次选的引擎调教（写盘了）：开菜单就带着上次那套
	_tuning_id = GameSettings.get_tuning()
	# 上次选的时间也一样：换游戏不该把时刻重置回正午
	_time_index = GameSettings.get_time_of_day()
	# 默认选中的地图 = 地图清单里的第一张（按 MapDef.order 排）。
	# 写死 "desert" 的话，把 desert.tres 改名 / 换掉就会静默选错图。
	var first_map := MapLibrary.default()
	if first_map != null:
		_map_id = str(first_map.id)
	_build_theme()
	_build_ui()
	if mode == Mode.PAUSE:
		# 暂停菜单的栈底是「暂停」页：设置 / 控制 / 难度都是它内部的页面，
		# 退回一层就回到暂停页，再退（Esc）才把整个菜单收起来。
		var stack: Array[int] = [Page.PAUSE]
		_stack = stack
		_show_page(Page.PAUSE)
		visible = false
	else:
		_show_page(Page.MAIN)


# ---------------------------------------------------------------- 构建

## 取 GameInput autoload 实例；拿不到返回 null（调用方自己判空）。
func _find_input() -> InputBindings:
	var tree := get_tree()
	if tree == null:
		return null
	var n := tree.root.get_node_or_null("GameInput")
	if n is InputBindings:
		return n
	return null


func _build_theme() -> void:
	# 样式在 RaceTheme 里（gohud 主题「赛事琥珀」+ 控件工厂）。
	# 主菜单和暂停菜单共用同一套主题。
	theme = RaceTheme.apply()
	# 这里只留一份字体引用，_font 留着是为了别处要用同一份字体。
	_font = MenuTheme.make_font()


func _build_ui() -> void:
	if mode == Mode.PAUSE:
		# 暂停模式：一层压暗，游戏画面透在后面。
		# 不画主菜单那张渐变图 —— 它是不透明的，会把整个游戏挡死。
		# 压得比较狠：按钮底色是半透明白，背后要是太亮，
		# 字和画面就糊在一起了。
		var dim := ColorRect.new()
		dim.color = Color(0.02, 0.03, 0.05, 0.82)
		dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		dim.mouse_filter = Control.MOUSE_FILTER_STOP
		add_child(dim)
	else:
		# 背景：竖向渐变（炭黑 → 一点点暖色），跟新配色一套
		var grad := Gradient.new()
		grad.set_color(0, RaceTheme.BG)
		grad.set_color(1, Color(0.075, 0.062, 0.055))
		var tex := GradientTexture2D.new()
		tex.gradient = grad
		tex.width = 8
		tex.height = 256
		tex.fill_from = Vector2(0, 0)
		tex.fill_to = Vector2(0, 1)
		var bg := TextureRect.new()
		bg.texture = tex
		bg.stretch_mode = TextureRect.STRETCH_SCALE
		bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(bg)

	# 所有页面都挂在这个根容器下面。一页一个 Control，切换时只改 visible。
	_root_box = VBoxContainer.new()
	_root_box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root_box.add_theme_constant_override("separation", 0)
	add_child(_root_box)

	_build_main_page()
	_build_page(Page.MODE, "menu.mode", [
		{"key": MODES[0]["name"], "enabled": MODES[0]["enabled"],
			"cb": func(): _select_mode(MODES[0]["id"])},
		{"key": MODES[1]["name"], "enabled": MODES[1]["enabled"],
			"cb": func(): _select_mode(MODES[1]["id"])},
	])
	_car_preview = CarPreview.new()
	_car_preview.name = "CarPreview"
	_car_preview.confirm_pressed.connect(_on_option_pressed.bind(func() -> void: _push(Page.MAP), "confirm"))
	_car_preview.back_pressed.connect(func() -> void: _pop())
	# 引擎调教排在预览面板的底部一行（原来「返回 / 确定」的位置）
	# 车漆色板排在调教**上面**：先挑颜色再挑调教，顺序跟玩家的操作顺序一致
	_car_preview.set_footer(_build_paint_row())
	_car_preview.set_footer(_build_tuning_row())
	_build_page(Page.CAR, "menu.car", _car_items(), false, false, false, _car_preview)
	_map_preview = MapPreview.new()
	_map_preview.name = "MapPreview"
	_map_preview.confirm_pressed.connect(_on_option_pressed.bind(func() -> void: _launch(), "confirm"))
	_map_preview.back_pressed.connect(func() -> void: _pop())
	_map_preview.set_footer(_build_time_row())
	_build_page(Page.MAP, "menu.map", _map_items(), false, false, false, _map_preview)
	_build_page(Page.SETTINGS, "menu.settings", [
		{"key": "menu.controls", "enabled": true, "cb": func(): _push(Page.CONTROLS)},
		{"key": "menu.difficulty", "enabled": true, "cb": func(): _push(Page.DIFFICULTY)},
		{"key": "menu.language", "enabled": true, "cb": func(): _push(Page.LANGUAGE)},
		{"key": "menu.graphics", "enabled": true, "cb": func(): _push(Page.GRAPHICS)},
		{"key": "menu.camera", "enabled": true, "cb": func(): _push(Page.CAMERA)},
		{"key": "menu.audio", "enabled": true, "cb": func(): _push(Page.AUDIO)},
	])
	_build_page(Page.CONTROLS, "menu.controls", [], false, true)
	_build_page(Page.DIFFICULTY, "menu.difficulty", [])
	_build_page(Page.GRAPHICS, "menu.graphics", [])
	_build_page(Page.CAMERA, "menu.camera", [])
	_build_page(Page.AUDIO, "menu.audio", [])
	_build_page(Page.LANGUAGE, "menu.language", [])

	# 暂停页只有暂停菜单用得上，主菜单里不建（省一份没人会看的控件）
	if mode == Mode.PAUSE:
		_build_page(Page.PAUSE, "menu.pause", [
			{"key": "menu.resume", "enabled": true, "tone": GoStyle.Tone.PRIMARY,
				"cb": func(): pause_action.emit(PauseAction.RESUME)},
			{"key": "menu.restart", "enabled": true,
				"cb": func(): pause_action.emit(PauseAction.RESTART)},
			# 「设置」是暂停菜单内部的页面：进设置 → 控制 / 难度，
			# 「返回」一层层退回来，最后回到暂停页。
			{"key": "menu.settings", "enabled": true, "cb": func(): _open_settings()},
			{"key": "menu.main_menu", "enabled": true,
				"cb": func(): pause_action.emit(PauseAction.MAIN_MENU)},
		])

		# 结算页：比赛结束后盖上来，只有「重新开始 / 返回主菜单」两个选择。
		# 没有「返回」——这是终点，玩家要么重开要么走人。
		_build_page(Page.RESULT, "menu.result", [
			{"key": "menu.restart", "enabled": true,
				"cb": func(): pause_action.emit(PauseAction.RESTART)},
			{"key": "menu.main_menu", "enabled": true,
				"cb": func(): pause_action.emit(PauseAction.MAIN_MENU)},
		], false, false, true)

	_loading = Label.new()
	_loading.set_meta("i18n_key", "menu.loading")
	_loading.text = I18n.t("menu.loading")
	_loading.add_theme_font_size_override("font_size", 22)
	_loading.add_theme_color_override("font_color", ACCENT)
	_loading.visible = false
	_root_box.add_child(_centered_label(_loading))


## 主菜单：左边竖排导航，右边是展台上的车（3D）。
##
## 跟别的页不一样，所以单独建 —— 别的页是「顶栏 + 居中内容」，
## 主菜单是「左导航 + 右侧展台」，硬塞进同一套结构里会别扭。
##
## 主菜单有五项：开始比赛 / 选车车库 / 赛道选择 / 设置 / 退出游戏。
## 「选车车库」和「赛道选择」是**不进比赛**的浏览入口：
##   选车车库 → 选车页 →（预览面板的「确定」）→ 选地图页 → 开赛
##   赛道选择 → 选地图页 →（预览面板的「确定」）→ 开赛（车用当前选中的那台）
func _build_main_page() -> void:
	var host := Control.new()
	host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	host.visible = false
	# 先挂到树上再加子节点：CarPreview 的 _ready（建 3D 视口）要等进树才跑，
	# 挂在树外的话 show_car() 里 _pivot 还是 null。
	_root_box.add_child(host)

	# 右边展台上的车
	var stage := CarPreview.new()
	stage.showcase = true
	stage.name = "HeroStage"
	stage.anchor_left = 0.40
	stage.anchor_right = 1.0
	stage.anchor_top = 0.0
	stage.anchor_bottom = 1.0
	host.add_child(stage)
	var hero := _car_dict(_car_id)
	if not hero.is_empty():
		stage.show_car(CarModel.get_model(str(hero["model"]),
			float(hero.get("yaw", 0.0))), _paint_spec(hero))

	# 左边的暗渐变：压住展台，左边的字才看得清
	var grad := Gradient.new()
	grad.set_color(0, Color(0.016, 0.024, 0.035, 0.98))
	grad.set_color(1, Color(0.016, 0.024, 0.035, 0.0))
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.width = 256
	tex.height = 8
	tex.fill_from = Vector2(0, 0)
	tex.fill_to = Vector2(1, 0)
	var shade := TextureRect.new()
	shade.texture = tex
	shade.stretch_mode = TextureRect.STRETCH_SCALE
	shade.anchor_right = 0.64
	shade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	host.add_child(shade)

	# 左边的标题 + 导航
	var col := VBoxContainer.new()
	col.position = Vector2(72, 68)
	col.custom_minimum_size = Vector2(360, 0)
	col.size = Vector2(360, 0)
	col.alignment = BoxContainer.ALIGNMENT_BEGIN
	col.add_theme_constant_override("separation", 2)
	host.add_child(col)

	_title = RaceTheme.title_label(I18n.t("game.title"), 46)
	_title.set_meta("i18n_key", "game.title")
	_title.add_theme_color_override(&"font_color", RaceTheme.ACCENT)
	col.add_child(_title)
	_subtitle = RaceTheme.text_label("", 15, RaceTheme.TEXT_DIM)
	_subtitle.set_meta("i18n_key", "game.subtitle")
	col.add_child(_subtitle)
	_apply_subtitle()
	col.add_child(RaceTheme.rule(330))
	col.add_child(RaceTheme.gap(16))

	var items := [
		{"key": "menu.start", "icon": &"play", "enabled": true,
			"width": 0.0, "row_height": 52.0, "cb": func(): _push(Page.MODE)},
		{"key": "menu.garage", "icon": &"car_garage", "enabled": true,
			"width": 0.0, "row_height": 52.0, "cb": func(): _push(Page.CAR)},
		{"key": "menu.tracks", "icon": &"route", "enabled": true,
			"width": 0.0, "row_height": 52.0, "cb": func(): _push(Page.MAP)},
		{"key": "menu.settings", "icon": &"settings_automation", "enabled": true,
			"width": 0.0, "row_height": 52.0, "cb": func(): _push(Page.SETTINGS)},
		{"key": "menu.quit", "icon": &"logout", "enabled": true,
			"width": 0.0, "row_height": 52.0, "cb": func(): quit_game.emit()},
	]
	var list: Array[Button] = []
	for o in items:
		var b := _make_option_button(o)
		col.add_child(b)
		list.append(b)

	# 底部提示：页面打开时不自动聚焦（用户要求第一项不要有特殊样式），
	# 键盘玩家得知道怎么走 —— 这里写死一行键位提示。
	var hint := RaceTheme.text_label(I18n.t("menu.hint"), 13, RaceTheme.TEXT_DIM)
	hint.position = Vector2(72, 648)
	hint.size = Vector2(600, 24)
	host.add_child(hint)

	_buttons[Page.MAIN] = list
	_focusables[Page.MAIN] = list
	_pages[Page.MAIN] = host


## 居中的文字。BoxContainer 里 Label 的 horizontal_alignment 不生效
## （容器按交叉轴拉伸子控件宽度，文字仍靠左），所以用 CenterContainer 包一层。
func _centered_label(label: Label) -> CenterContainer:
	var cc := CenterContainer.new()
	cc.add_child(label)
	return cc


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


## 建一个页面。
##
## 结构（子页面）：顶栏（← 返回 + 页面标题）+ 内容区。
## 主菜单不走这里（它自己一套：左导航 + 右侧展台），暂停页和结算页也没有顶栏。
##
## side_panel 不为空时是「侧栏页」（选车 / 选地图）：选项列在左，预览面板在右 ——
## 预览是「看着选车」，不该被挤到按钮下面去。
func _build_page(page: int, page_title: String, options: Array, big: bool = false, scroll: bool = false, info: bool = false, side_panel: Control = null) -> void:
	var host := VBoxContainer.new()
	host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	host.add_theme_constant_override("separation", 0)
	host.visible = false

	var list: Array[Button] = []

	# 顶栏：← 返回 + 页面标题。
	# 选车 / 选地图页没有「返回」按钮 —— 它们的返回在右侧预览面板里，
	# 跟「确定」并排（那边才是玩家视线落点）。
	var with_back := page != Page.CAR and page != Page.MAP
	if page != Page.MAIN and page != Page.PAUSE and page != Page.RESULT:
		host.add_child(_build_top_bar(page, page_title, with_back))

	# 内容区：顶栏下面那块，空出来的空间归它。
	var content := VBoxContainer.new()
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content.alignment = BoxContainer.ALIGNMENT_CENTER
	content.add_theme_constant_override("separation", 10)
	# 内容也别贴着屏幕边：标题和列表离边太近会显得被切掉
	var content_margin := MarginContainer.new()
	content_margin.add_theme_constant_override(&"margin_left", 40)
	content_margin.add_theme_constant_override(&"margin_right", 40)
	content_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	content_margin.add_child(content)
	host.add_child(content_margin)
	_page_content[page] = content

	# 侧栏页（选车页 / 选地图页）：选项列在左，预览面板在右。
	# 预览是「看着选车」，不该被挤到按钮下面去。
	var items_host: Control = content

	# 暂停页 / 结算页：内容装进一张卡片，浮在画面上。
	# 这两页是「盖在游戏画面上的模态」，跟别的页（占满整屏）不是一回事。
	if page == Page.PAUSE or page == Page.RESULT:
		var card := RaceTheme.card()
		card.custom_minimum_size = Vector2(500, 0)
		# 不跟着内容区横向拉满：卡片是浮在画面上的一块，不是整页背景
		card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		var card_box := RaceTheme.card_body(card, 28)
		content.add_child(card)
		items_host = card_box
		if page == Page.PAUSE:
			var pt := RaceTheme.title_label(I18n.t(page_title), 28)
			pt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			pt.set_meta("i18n_key", page_title)
			card_box.add_child(pt)
			card_box.add_child(RaceTheme.gap(14))
			_page_titles[page] = pt

	# 说明文字容器（结算页用：总用时 / 最快圈 / 名次）。
	# 放在按钮上方，内容由 set_page_info() 填。
	if info:
		var ibox := VBoxContainer.new()
		ibox.add_theme_constant_override("separation", 6)
		items_host.add_child(ibox)
		_info_items[page] = ibox
	if side_panel != null:
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.size_flags_vertical = Control.SIZE_EXPAND_FILL
		row.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_theme_constant_override("separation", 30)
		content.add_child(row)
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 8)
		# 列表竖着居中：右边的预览面板比列表高很多（470），
		# 列表顶对齐的话底下会空一大块，看着像没做完。
		col.alignment = BoxContainer.ALIGNMENT_CENTER
		row.add_child(col)
		row.add_child(side_panel)
		items_host = col
	elif scroll:
		# 可滚动页：按钮列表放进 ScrollContainer，条目再多也不会顶出屏幕。
		# 「恢复默认」「返回」这类固定操作留在容器外，始终可见。
		var sc := ScrollContainer.new()
		sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
		sc.follow_focus = true
		sc.custom_minimum_size = Vector2(CONTENT_WIDTH, 360)
		# 控制页是三列表格：动作名 / 按键1 / 按键2
		# 和选项按钮用同一个宽度，整块居中
		sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		sc.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		var items := GridContainer.new()
		items.columns = 3
		items.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		items.add_theme_constant_override("h_separation", 10)
		items.add_theme_constant_override("v_separation", 4)
		sc.add_child(items)
		content.add_child(sc)
		_scroll_items[page] = items
		items_host = items
	elif page == Page.DIFFICULTY or page == Page.LANGUAGE:
		# 难度页的行会整块重建：放进独立容器，重建时整块清空。
		# 之前是把按钮逐个 free、再每次新建一个 spacer 当分隔，
		# 而 spacer 不是 Button、不会被那次清理带走 —— 点一次就多攒一个，
		# 标题和菜单的间距越点越大。
		var rows := VBoxContainer.new()
		rows.add_theme_constant_override("separation", 8)
		content.add_child(rows)
		_rows_items[page] = rows
		items_host = rows
	elif page == Page.GRAPHICS or page == Page.CAMERA or page == Page.AUDIO:
		# 图形页 / 视角页 / 音频页：内容摆成网格，不整块重建
		# （难度页那种：重建会把按钮全换掉，焦点跟着丢，
		#  玩家连点两下就发现方向键失灵了）。
		var rows := VBoxContainer.new()
		rows.add_theme_constant_override("separation", 6)
		content.add_child(rows)
		_rows_items[page] = rows
		items_host = rows
		if page == Page.GRAPHICS:
			_build_graphics_rows(rows, list)
		elif page == Page.CAMERA:
			_build_look_rows(rows, list)
		else:
			_build_audio_rows(rows, list)

	for o in options:
		var b := _make_option_button(o)
		items_host.add_child(b)
		list.append(b)

	# 「返回」按钮本体在顶栏上（子页面才有），
	# 但在列表里**登记在末尾** —— 门禁和键盘导航都按「列表末尾 = 返回」这条约定来。
	var back: Button = _back_buttons.get(page, null) as Button
	if back != null and is_instance_valid(back):
		list.append(back)

	# 键盘导航用的顺序：滑条在前，按钮在后。
	# 音量页的滑条不是 Button —— 只按 Button 走的话，
	# 键盘玩家按 ↓ 会直接跳过所有滑条，永远调不了音量。
	var focus_list: Array = []
	if page == Page.AUDIO:
		for s in _audio_sliders:
			focus_list.append(s)
	for b in list:
		focus_list.append(b)
	_focusables[page] = focus_list

	_pages[page] = host
	_buttons[page] = list
	# 直接挂到根容器：中间夹一层普通 Control 的话，
	# Control 不是容器、不会把子节点的最小尺寸算进去，那一层高度会是 0，
	# 页面内容溢出并压住下面的提示文字。
	_root_box.add_child(host)


## 子页面顶栏：← 返回 + 页面标题。
##
## 返回按钮**登记在 _buttons 表的末尾**（跟以前「返回在列表最后」一致），
## 但本体摆在顶栏上 —— 位置跟玩家的视线一致（左手边），不用翻到列表末尾找。
func _build_top_bar(page: int, page_title: String, with_back: bool) -> Control:
	var margin := MarginContainer.new()
	margin.add_theme_constant_override(&"margin_left", 40)
	margin.add_theme_constant_override(&"margin_right", 40)
	margin.add_theme_constant_override(&"margin_top", 18)
	margin.add_theme_constant_override(&"margin_bottom", 10)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 16)
	margin.add_child(bar)

	if with_back:
		var back := _make_option_button({
			"key": "menu.back", "enabled": true, "icon": &"back",
			"width": 132.0, "font_size": 18, "row_height": 44,
			"cb": func(): _pop()})
		back.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		bar.add_child(back)
		_back_buttons[page] = back

	var t := RaceTheme.title_label(I18n.t(page_title), 28)
	t.set_meta("i18n_key", page_title)
	t.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.add_child(t)
	_page_titles[page] = t
	return margin


func _make_option_button(o: Dictionary) -> Button:
	# 样式（固定宽度 + 整行居中 + 文字居中）统一在 RaceTheme 里，
	# 暂停菜单用的是同一套，两个菜单才不会长得不一样。
	# 选项给的是 i18n key（动态文字才直接给 text），key 记在 meta 里，
	# 语言切换时照着 key 重刷一遍文字。
	var key := str(o.get("key", ""))
	var label := str(o.get("text", ""))
	if not key.is_empty():
		label = I18n.t(key)
	var icon: StringName = o.get("icon", &"")
	var b := RaceTheme.option_button(
		label,
		float(o.get("width", CONTENT_WIDTH)),
		int(o.get("font_size", 20)),
		float(o.get("row_height", 48)),
		o.get("tone", GoStyle.Tone.NORMAL),
		icon)
	var pad := int(o.get("pad", 12))
	if pad != 12:
		RaceTheme.apply_padding(b, pad)
	b.disabled = not o.get("enabled", true)
	b.set_meta("orig_disabled", b.disabled)
	# 「选中」用按钮自己的按下样式来表示（强调色底 + 橙边），
	# 不在文字后面加「✓」——打勾是列表里的字，跟菜单的按钮风格是两套东西。
	# toggle_mode 的按钮按下后保持按下态，正好当单选指示器用。
	if o.get("toggle", false):
		b.toggle_mode = true
	b.set_meta("i18n_key", key)
	var cb: Callable = o.get("cb", Callable())
	if cb.is_valid():
		# 音效统一走 _on_option_pressed：先执行回调，再决定放什么音
		b.pressed.connect(_on_option_pressed.bind(cb, str(o.get("sfx", ""))))
	# 焦点回调：选车页用它把「当前聚焦的车」同步给右侧的预览面板
	var on_focus: Callable = o.get("on_focus", Callable())
	if on_focus.is_valid():
		b.focus_entered.connect(on_focus)
	return b


## 按钮按下：先执行回调，再决定放什么音。
##
## 顺序很重要：回调里可能直接跳到别的页面去了（_push / _pop），
## 那种情况该放「页面进出」音，而不是再叠一个「点击」音 —— 两个一起响会糊成一团。
##
## role 非空时用它指定的角色音（"confirm" / "toggle" / …），
## 这时页面音也不放（_role_override 就是给 _push / _pop 看的）。
func _on_option_pressed(cb: Callable, role: String) -> void:
	if _audio == null:
		cb.call()
		return
	var before := _audio.sfx_count()
	_role_override = role
	cb.call()
	_role_override = ""
	if not role.is_empty():
		_audio.play_role(role)
	elif _audio.sfx_count() == before:
		# 回调里什么都没响（不是导航按钮）→ 给个普通的点击音
		_audio.play_role("click")


# ---------------------------------------------------------------- 页面切换

func _push(page: int) -> void:
	_stack.append(page)
	_show_page(page)
	# 角色音优先：按钮自己指定了「确认」之类的，就不要再叠一个页面音
	if _role_override.is_empty() and _audio != null:
		_audio.play_role("page_in")


## 进设置页。已经在那儿了就别再 push ——
## 连点两下会叠出两层设置页，「返回」得按两次才出得来。
func _open_settings() -> void:
	if _stack[_stack.size() - 1] == Page.SETTINGS:
		return
	_push(Page.SETTINGS)


func _pop() -> void:
	if _stack.size() > 1:
		_stack.pop_back()
		_show_page(_stack[_stack.size() - 1])
		if _role_override.is_empty() and _audio != null:
			_audio.play_role("page_out")
		return
	# 到底了：暂停模式直接把整个菜单收起来（Esc 退到底 = 继续游戏）。
	# 主模式没有「返回」按钮，不会走到这里。
	if mode == Mode.PAUSE:
		close_menu()


## 退回上一层。暂停模式：设置 / 控制 / 难度一层层退回暂停页，
## 到底了（Esc）就关掉整个菜单。
func go_back() -> void:
	_pop()


# ---------------------------------------------------------------- 暂停模式

## 打开暂停菜单：显示 + 暂停整棵树。
##
## 暂停之后物理、_process、比赛计时一起冻住：车停在原地、AI 不再跑、圈速不再走。
func open_pause() -> void:
	if visible:
		return
	# 文字可能是在别的菜单实例里换了语言之后就没更新过，先重刷一遍
	_refresh_texts()
	# 每次打开都从暂停页开始：上一局可能停在结算页上
	var stack: Array[int] = [Page.PAUSE]
	_stack = stack
	_show_page(Page.PAUSE)
	visible = true
	get_tree().paused = true
	if _audio != null:
		_audio.play_role("page_in")
	opened.emit()


## 收起菜单（暂停页 / 结算页都走它）：隐藏 + 解除暂停。
func close_menu() -> void:
	if not visible:
		return
	visible = false
	get_tree().paused = false
	if _role_override.is_empty() and _audio != null:
		_audio.play_role("page_out")


## 显示结算页：比赛结束后由 main.gd 调用。
##
## 和暂停页一样是模态的 —— 冻住树，免得玩家一边看结算一边还在踩油门。
## Esc 不关它：这是终点，只有「重新开始 / 返回主菜单」两个选择。
func show_result(lines: Array) -> void:
	set_page_info(Page.RESULT, lines)
	var stack: Array[int] = [Page.RESULT]
	_stack = stack
	_show_page(Page.RESULT)
	visible = true
	get_tree().paused = true
	opened.emit()


## 设置某页的说明文字（结算页用：总用时 / 最快圈 / 名次）。
##
## 每行是 [标签, 值] 两个字符串，排成两列：标签右对齐、值左对齐。
## 各语言标签长度差很多（中文两三个字、英文好几个字母），
## 挤成一行的话几行的值会参差不齐 —— 分列才排得齐。
func set_page_info(page: int, rows: Array) -> void:
	var box := _info_items.get(page, null) as VBoxContainer
	if box == null:
		return
	for c in box.get_children():
		box.remove_child(c)
		c.queue_free()

	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 20)
	grid.add_theme_constant_override("v_separation", 6)
	grid.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	box.add_child(grid)

	for row in rows:
		var pair: Array = row
		var label := RaceTheme.text_label(str(pair[0]), 18, RaceTheme.TEXT_DIM)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		grid.add_child(label)
		var value := Label.new()
		value.text = str(pair[1])
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		value.add_theme_font_override(&"font", MenuTheme.make_num_font(700, true))
		value.add_theme_font_size_override("font_size", 24)
		value.add_theme_color_override("font_color", RaceTheme.ACCENT)
		grid.add_child(value)


## 当前页
func current_page() -> int:
	return _stack[_stack.size() - 1]


func _show_page(page: int) -> void:
	for p in _pages.keys():
		(_pages[p] as Control).visible = (p == page)
	_refresh_dynamic(page)
	if page == Page.CAR:
		# 先摆上当前选中的车
		_preview_car(_car_id)
		_refresh_car_page()
		return
	elif page == Page.MAP:
		_preview_map(_map_id)
		_refresh_map_page()
		return
	# **不自动聚焦任何一项**（见 _focus_edge 的注释）。


## 某些页面的内容依赖运行时状态（当前绑定、当前难度），切页时刷新
func _refresh_dynamic(page: int) -> void:
	if page == Page.CONTROLS:
		_rebuild_controls()
	elif page == Page.DIFFICULTY:
		_rebuild_difficulty()
	elif page == Page.GRAPHICS:
		_refresh_graphics_values()
	elif page == Page.CAMERA:
		_refresh_look_values()
	elif page == Page.AUDIO:
		_refresh_audio_values()
	elif page == Page.LANGUAGE:
		_rebuild_language()


## 语言页：列出支持的语言，当前语言打个勾。
##
## 语言名用各语言自己的写法（English / 中文 / 日本語），
## 不跟着当前语言变 —— 「日本語」在英文界面里也还是「日本語」。
func _rebuild_language() -> void:
	var rows := _rows_items[Page.LANGUAGE] as VBoxContainer
	for c in rows.get_children():
		rows.remove_child(c)
		c.queue_free()

	var cur := I18n.lang()
	var list: Array[Button] = []
	for code in I18n.SUPPORTED:
		var text := I18n.t("language." + str(code))
		var picked := str(code)
		var b := _make_option_button({
			"text": text, "toggle": true,
			"cb": func():
				_apply_language(picked),
		})
		# 当前语言：按下去（走菜单的「选中」样式）
		b.button_pressed = code == cur
		rows.add_child(b)
		list.append(b)

	# 「返回」是 _build_page 建好的那一个（在 rows 容器外面），直接复用，
	# 不要重建 —— 重建就会多出一个。
	var back: Button = _back_buttons.get(Page.LANGUAGE, null)
	if back != null and is_instance_valid(back):
		list.append(back)

	_buttons[Page.LANGUAGE] = list


## 换语言：写盘 + 把整个菜单的文字按新语言重刷一遍。
##
## 页面是启动时建好的，光换语言不会自动改字 ——
## 所以这里照着 meta 里记的 i18n key 重刷所有按钮和标题。
func _apply_language(code: String) -> void:
	I18n.set_lang(code)
	_refresh_texts()
	_rebuild_language()
	language_changed.emit(code)


## 副标题（品牌名）按语言来。
##
## 英文界面里标题本身就是 "Dirt Rally"，再挂一遍 "D I R T  R A L L Y" 是重复 ——
## 所以英文的副标题是空串，空了就把它藏起来（间距由后面的 spacer 顶着）。
func _apply_subtitle() -> void:
	if _subtitle == null:
		return
	var text := I18n.t(str(_subtitle.get_meta("i18n_key", "game.subtitle")))
	_subtitle.text = text
	_subtitle.visible = not text.is_empty()


## 语言变了：把所有静态文字（按钮、标题、加载中）按新语言重刷。
func _refresh_texts() -> void:
	for p in _buttons.keys():
		for b in (_buttons[p] as Array):
			var key := str((b as Button).get_meta("i18n_key", ""))
			if not key.is_empty():
				(b as Button).text = I18n.t(key)
	for p in _page_titles.keys():
		var lbl := _page_titles[p] as Label
		lbl.text = I18n.t(str(lbl.get_meta("i18n_key", "")))
	for lbl in _group_labels:
		var key := str(lbl.get_meta("i18n_key", ""))
		if not key.is_empty():
			lbl.text = I18n.t(key)
	if _title:
		_title.text = I18n.t(str(_title.get_meta("i18n_key", "game.title")))
	if _subtitle:
		_apply_subtitle()
	if _loading:
		_loading.text = I18n.t(str(_loading.get_meta("i18n_key", "menu.loading")))
	# 预览面板里的「返回 / 确定」不在 _buttons 表里，单独刷一遍
	if _car_preview != null:
		_car_preview.refresh_texts()
	if _map_preview != null:
		_map_preview.refresh_texts()
	# 引擎调教的按钮也在预览面板里，同样不在 _buttons 表里
	for b in _tuning_buttons:
		b.text = I18n.t(str(b.get_meta("i18n_key", "")))
	# 时间那一排同理
	for b in _time_buttons:
		b.text = I18n.t(str(b.get_meta("i18n_key", "")))
	# 动态页（控制 / 难度 / 语言）自己重建一遍
	_refresh_dynamic(_stack[_stack.size() - 1])
	# 选车 / 选地图页的勾是拼在文字里的，刷完文字要重新拼一次
	_refresh_car_page()
	_refresh_map_page()


## 把焦点落到这一页的第一个（from_end = false）或最后一个可用按钮上。
##
## **只在玩家主动按方向键 / Enter 时才调**（见 _unhandled_input）。
##
## 为什么页面打开时不自动聚焦：早先每页打开都会 grab_focus 第一项，
## 于是**每页的第一项**都自带一层 focus 底色，看上去像被特殊对待
## （第一版是根 4px 橙边，后来改成淡底色，还是嫌第一项跟别人不一样）。
## 现在打开页面时所有选项长得一模一样，焦点由玩家自己用方向键带进来。
##
## 注意 Godot 的方向键导航**只在已经有焦点时**才工作：
## 焦点为空时按 ↓ 什么都不会发生（实测），所以得手动把焦点放上去。
func _focus_edge(page: int, from_end: bool) -> void:
	var items: Array = _focusables.get(page, [])
	if items.is_empty():
		items = _buttons.get(page, [])
	var n := items.size()
	for k in n:
		var i := (n - 1 - k) if from_end else k
		var c := items[i] as Control
		if c == null or not is_instance_valid(c):
			continue
		if c.focus_mode == Control.FOCUS_NONE:
			continue
		if c is Button and (c as Button).disabled:
			continue
		c.grab_focus()
		return


## 触发这一页第一个可用按钮（相当于「焦点在第一项 + 按下 Enter」）。
##
## 页面不再自动聚焦，所以「打开菜单直接按 Enter」这条路得自己接上，
## 否则键盘玩家连主菜单都出不去。
##
## 音量页第一个能聚焦的不是按钮而是滑条：那就给滑条焦点 ——
## 按 Enter 至少能把焦点带进来（再按 ← → 就能调音量）。
func _activate_first(page: int) -> void:
	var items: Array = _focusables.get(page, [])
	if items.is_empty():
		items = _buttons.get(page, [])
	for c in items:
		if c is Button:
			if not (c as Button).disabled:
				(c as Button).pressed.emit()
				return
			continue
		if c is Control and (c as Control).focus_mode != Control.FOCUS_NONE:
			(c as Control).grab_focus()
			return


# ---------------------------------------------------------------- 选择

func _select_mode(id: String) -> void:
	_mode_id = id
	_push(Page.CAR)


## 地图页的条目：遍历地图文件（maps/*.tres），而不是只写第一项。
## 这样加一张地图 = 在 maps/ 里新建一个 .tres，不用再改建页面的代码。
## 注意 lambda 要捕获 id 的值而不是 m 本身 —— 用 _select_map(str(m.id)) 这种
## 写法在 GDScript 里是安全的，每次循环都会捕获当次的 m。
func _map_items() -> Array:
	var out: Array = []
	for m: MapDef in MapLibrary.all():
		out.append({
			"key": m.name_key,
			"enabled": m.enabled,
			# 点一下 = 选中这张图（打勾），**不**开赛。
			# 开赛交给预览面板下面的「确定」—— 先看清楚路线再开。
			"cb": func(): _select_map(str(m.id)),
			"on_focus": func(): _preview_map(str(m.id)),
			# 「选中」用按钮自己的按下样式表示
			"toggle": true,
		})
	return out


## 选中一张图：打勾 + 预览切到它的路线。**不开赛**。
func _select_map(id: String) -> void:
	_map_id = id
	_refresh_map_page()
	_preview_map(id)


## 把路线预览换成指定地图的赛道走向
func _preview_map(id: String) -> void:
	if _map_preview == null:
		return
	var m := MapLibrary.by_id(id)
	if m != null:
		_map_preview.show_route(m)


## 刷新选地图页的「选中」标记：选中的那张按下去（同选车页）
func _refresh_map_page() -> void:
	var btns: Array = _buttons.get(Page.MAP, [])
	var maps := MapLibrary.all()
	for i in mini(btns.size(), maps.size()):
		var b := btns[i] as Button
		b.button_pressed = str(maps[i].id) == _map_id


## 车辆页的条目：遍历 CARS 表，跟地图页一个套路。
## 加一辆车 = 在 CARS 里加一行，不用改建页面的代码。
##
## 行高 / 字号比别页小一档：车多了以后（自制车模又加了两台），
## 9 个按钮按默认的 26 号字排下来，最后一项会被屏幕底边裁掉
## —— 车辆页是**没有滚动容器**的（列表跟右侧预览并排，滚动会破坏布局）。
func _car_items() -> Array:
	var out: Array = []
	for c: Dictionary in CARS:
		out.append({
			"key": c["name"],
			"enabled": c["enabled"],
			# 点一下 = 选中这台车（打勾），**不**翻页。
			# 翻页交给预览面板下面的「确定」按钮 —— 点完车直接跳页的话，
			# 手滑点错一台车就直接开跑了，连改的机会都没有。
			"cb": func(): _select_car(str(c["id"])),
			# 焦点在这台车上时，右边预览换成它。
			# 鼠标点一下也会拿到焦点，所以「点一下换预览」是自动成立的；
			# 鼠标**划过**不换（划过不给焦点），符合「悬停不切，点击才切」。
			"on_focus": func(): _preview_car(str(c["id"])),
			# 「选中」用按钮自己的按下样式表示（强调色底 + 橙边），
			# 不在文字后面加「✓」
			"toggle": true,
			"font_size": 22,
			"row_height": 48,
		})
	return out


## 引擎调教那一行：预览面板底部的一排 toggle 按钮（表里有几套调教就几个）。
##
## 摆在那儿（而不是车列表底下竖着排）的理由：
##   跟着车模看 —— 选完车顺手就换一套调教，不用在两列之间来回找；
##   排成一行 —— 竖着排会把车列表往下挤，右边的预览面板也跟着长高。
##
## 按钮宽度**跟着文字走**（宽度传 0，让它按文字算最小宽度）：
##   三种语言的调教名字长短差很多（日文最长），
##   等宽的按钮放不下就会截字（Godot 的 Button 默认 clip_text = true）。
##   宽度跟着文字走之后整行在 480 px 的面板里放得下。
func _build_tuning_row() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	box.alignment = BoxContainer.ALIGNMENT_CENTER

	# 小标题：不然「街机 / 漂移 / 拟真」三个名字不知道是干什么的
	var cap := Label.new()
	cap.set_meta("i18n_key", "menu.tuning")
	cap.text = I18n.t("menu.tuning")
	cap.add_theme_font_size_override("font_size", 15)
	cap.add_theme_color_override("font_color", TEXT_DIM)
	cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(cap)
	_group_labels.append(cap)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(row)

	_tuning_buttons.clear()
	for id: String in VehicleTuning.ids():
		var tid := id
		var key := VehicleTuning.label_key(tid)
		var b := MenuTheme.make_option_button(I18n.t(key), 0.0, 16, 34, 6)
		b.set_meta("i18n_key", key)
		# 「选中」用按钮自己的按下样式表示（跟车一样）
		b.toggle_mode = true
		b.pressed.connect(_on_option_pressed.bind(func() -> void: _select_tuning(tid), "toggle"))
		row.add_child(b)
		_tuning_buttons.append(b)
	return box


## 时间那一行：预览面板底部的一排四个 toggle 按钮（清晨 / 正午 / 黄昏 / 夜间）。
##
## 摆在这儿（而不是地图列表底下竖着四行）的理由跟引擎调教一样：
##   跟着地图看 —— 选完图顺手就换时刻，不用在两列之间来回找；
##   排成一行 —— 竖着四行会把地图列表往下挤，右边的预览面板也跟着长高。
##
## 按钮宽度**跟着文字走**（宽度传 0），跟引擎调教那一行同理：
##   日文那套最长，四个等宽的按钮放不下就会截字。
func _build_time_row() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	box.alignment = BoxContainer.ALIGNMENT_CENTER

	# 小标题：不然「清晨 / 正午 / 黄昏 / 夜间」四个名字不知道是干什么的
	var cap := Label.new()
	cap.set_meta("i18n_key", "menu.time")
	cap.text = I18n.t("menu.time")
	cap.add_theme_font_size_override("font_size", 15)
	cap.add_theme_color_override("font_color", TEXT_DIM)
	cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(cap)
	_group_labels.append(cap)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(row)

	_time_buttons.clear()
	for i in Daylight.count():
		var idx := i
		var key := Daylight.label_key(i)
		var b := MenuTheme.make_option_button(I18n.t(key), 0.0, 16, 34, 6)
		b.set_meta("i18n_key", key)
		# 「选中」用按钮自己的按下样式表示（跟车 / 调教一样）
		b.toggle_mode = true
		b.pressed.connect(_on_option_pressed.bind(func() -> void: _select_time(idx), "toggle"))
		row.add_child(b)
		_time_buttons.append(b)
	_refresh_time_row()
	if _map_preview != null:
		_map_preview.set_time_of_day(_time_index)
	return box


## 选中一个时刻：存盘 + 刷新按钮 + 给预览面板换个底色。
##
## 存的是 id（GameSettings 那边），不是下标 —— 下标一改，老存档就指到别的时刻去了。
func _select_time(idx: int) -> void:
	_time_index = clampi(idx, 0, Daylight.count() - 1)
	GameSettings.set_time_of_day(_time_index)
	_refresh_time_row()
	if _map_preview != null:
		_map_preview.set_time_of_day(_time_index)


## 刷新时间按钮的「选中」标记
func _refresh_time_row() -> void:
	for i in mini(_time_buttons.size(), Daylight.count()):
		(_time_buttons[i] as Button).button_pressed = i == _time_index


## 选中一台车：打勾 + 预览切过去。**不翻页**。
func _select_car(id: String) -> void:
	_car_id = id
	# 先换预览（色板跟的是**预览里那台车**），再刷列表
	_preview_car(id)
	_refresh_car_page()


## 把预览面板换成指定车型的车模
##
## 预览跟的是**焦点**（键盘方向键也能逛），所以这里记下当前预览的是哪台车：
## 色板要跟预览里的车走，否则「预览是 911、色板却是 E30 的颜色」会让人点错。
func _preview_car(id: String) -> void:
	if _car_preview == null:
		return
	_preview_car_id = id
	_refresh_paint_row()
	for c: Dictionary in CARS:
		if str(c["id"]) == id:
			_car_preview.show_car(CarModel.get_model(str(c["model"]),
				float(c.get("yaw", 0.0))), _paint_spec(c))
			return


## 这台车的上漆规格：车型表里的漆面 + 玩家挑的漆色（没挑过用这台车的默认漆色）。
func _paint_spec(car: Dictionary) -> Dictionary:
	return CarPaint.build_spec(car, _chosen_paint(str(car["id"])))


## 玩家给这台车挑的漆色 id。没挑过返回空串（= 用车型表默认）。
func _chosen_paint(car_id: String) -> String:
	return str(_paint_choice.get(car_id, ""))


## 车型表里按 id 找那一行。找不到返回空字典。
func _car_dict(id: String) -> Dictionary:
	for c: Dictionary in CARS:
		if str(c["id"]) == id:
			return c
	return {}


## 车漆那一行：预览面板底部的一排色板按钮。
##
## 摆在那儿（而不是车列表底下竖着八行）的理由跟引擎调教一样：
##   跟着车模看 —— 选完车顺手换个颜色，预览里立刻能看见；
##   排成一行 —— 竖着摆会把车列表往下挤，右边的预览面板也跟着长高。
##
## 按钮宽度**跟着文字走**的规矩在这儿不适用：色板是纯色方块，没有文字，
## 固定 28×28，八个摆开 280 px，面板 480 px 放得下。
func _build_paint_row() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	box.alignment = BoxContainer.ALIGNMENT_CENTER

	# 小标题：不然一排小方块不知道是干什么的
	var cap := Label.new()
	cap.set_meta("i18n_key", "menu.paint")
	cap.text = I18n.t("menu.paint")
	cap.add_theme_font_size_override("font_size", 15)
	cap.add_theme_color_override("font_color", TEXT_DIM)
	cap.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(cap)
	_group_labels.append(cap)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_child(row)

	_paint_swatches.clear()
	var group := ButtonGroup.new()
	for p: Dictionary in CarPaint.PALETTE:
		var sw := _make_swatch(p, group)
		var pid := str(p["id"])
		(sw["button"] as Button).pressed.connect(_on_option_pressed.bind(func() -> void: _select_paint(pid), "toggle"))
		row.add_child(sw["button"])
		_paint_swatches.append(sw)
	return box


## 做一个色板小方块。
##
## 方块里就是那个颜色本身（不用文字，文字反而看不清），
## 选中的那个描一圈强调色边。hover / focus 也描边，
## 免得「鼠标在上面」和「已选中」分不清。
func _make_swatch(p: Dictionary, group: ButtonGroup) -> Dictionary:
	var col: Color = p["color"]
	var pid := str(p["id"])
	var b := Button.new()
	b.custom_minimum_size = Vector2(28, 28)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.focus_mode = Control.FOCUS_ALL
	b.toggle_mode = true
	b.button_group = group
	b.tooltip_text = I18n.t(CarPaint.label_key(pid))
	b.set_meta("i18n_key", CarPaint.label_key(pid))

	var boxes := {}
	var normal := StyleBoxFlat.new()
	normal.bg_color = col
	normal.set_corner_radius_all(4)
	normal.set_content_margin_all(2)
	normal.border_width_bottom = 2
	normal.border_color = Color(0, 0, 0, 0.35)
	boxes["normal"] = normal

	var hover := normal.duplicate() as StyleBoxFlat
	hover.set_border_width_all(2)
	hover.border_color = MenuTheme.ACCENT
	boxes["hover"] = hover

	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.set_border_width_all(3)
	pressed.border_color = MenuTheme.ACCENT
	boxes["pressed"] = pressed

	var focus := normal.duplicate() as StyleBoxFlat
	focus.set_border_width_all(2)
	focus.border_color = MenuTheme.ACCENT
	boxes["focus"] = focus

	for key in boxes.keys():
		b.add_theme_stylebox_override(str(key), boxes[key])
	return {"button": b, "boxes": boxes, "id": pid}


## 换一个漆色：记在内存里 + 预览立刻重画。
##
## **不写盘** —— 玩家挑的颜色只在这次运行里有效，下次进游戏回到原色。
## 颜色是给**预览里那台车**挑的（色板跟预览走）。它如果还不是选中的车，
## 顺手把它选上 —— 不然「我明明给 911 换了颜色，开跑的却是 E30」。
func _select_paint(paint_id: String) -> void:
	if not CarPaint.ids().has(paint_id):
		return
	var target := _preview_car_id if not _preview_car_id.is_empty() else _car_id
	_paint_choice[target] = paint_id
	if target != _car_id:
		_car_id = target
		_refresh_car_page()
	_preview_car(target)


## 刷新色板：标出**预览里这台车**选中的漆色，
## 并把「原色」那个方块改成这台车自己的原色（E30 红 / RS6 灰蓝 / 911 白）。
## 顺便刷 tooltip —— 语言切换时整份文字都要重刷。
func _refresh_paint_row() -> void:
	var car := _car_dict(_preview_car_id if not _preview_car_id.is_empty() else _car_id)
	var cur := ""
	if not car.is_empty():
		cur = CarPaint.paint_id_for(car, _chosen_paint(str(car["id"])))
	for sw in _paint_swatches:
		var b := sw["button"] as Button
		b.button_pressed = str(sw["id"]) == cur
		b.tooltip_text = I18n.t(CarPaint.label_key(str(sw["id"])))
	if _paint_swatches.is_empty() or car.is_empty():
		return
	var spec: Dictionary = car.get("paint", {})
	var model := CarModel.get_model(str(car["model"]), float(car.get("yaw", 0.0)))
	var native := CarPaint.native_color(model, spec)
	var boxes: Dictionary = _paint_swatches[0]["boxes"]
	for key in boxes.keys():
		(boxes[key] as StyleBoxFlat).bg_color = native


## 选中一套引擎调教：立刻写盘，下次开赛直接用。
func _select_tuning(id: String) -> void:
	GameSettings.set_tuning(id)
	_tuning_id = id
	_refresh_car_page()


## 刷新选车页的「选中」标记：选中的那台按下去
##
## 用按钮自己的按下样式（强调色底 + 橙边）表示选中，
## 不用文字后面的「✓」——打勾是列表里的字，跟菜单的按钮风格是两套东西。
func _refresh_car_page() -> void:
	var btns: Array = _buttons.get(Page.CAR, [])
	for i in mini(btns.size(), CARS.size()):
		var b := btns[i] as Button
		b.button_pressed = str(CARS[i]["id"]) == _car_id
	# 引擎调教的按钮在预览面板底部（不进 _buttons 表），单独刷按下态
	var ids := VehicleTuning.ids()
	for j in mini(ids.size(), _tuning_buttons.size()):
		(_tuning_buttons[j] as Button).button_pressed = ids[j] == _tuning_id


func _launch() -> void:
	start_game.emit({
		"mode": _mode_id,
		"car": _car_id,
		# 玩家挑的漆色跟着选车页的选择一起走 —— 不落盘，
		# 所以每次开赛从菜单拿到的就是玩家当下挑的那个颜色。
		"paint": _chosen_paint(_car_id),
		"map": _map_id,
		"difficulty": GameSettings.get_difficulty(),
		"tuning": _tuning_id,
		"time": Daylight.id_of(_time_index),
	})


# ---------------------------------------------------------------- 控制 / 难度页

## 控制页按当前绑定重建（改键后要立刻看到新键名）
func _rebuild_controls() -> void:
	if _gi == null:
		return
	# 内容层（不是页面容器）：顶栏上的「返回」在页面容器里，
	# 往页面容器里加按钮会把「返回」顶到顶栏下面去。
	var host := _page_content.get(Page.CONTROLS, null) as Control
	if host == null:
		return
	var grid := _scroll_items[Page.CONTROLS] as GridContainer
	# 清掉旧的行（保留标题、滚动容器、返回按钮）
	for c in grid.get_children():
		grid.remove_child(c)
		c.queue_free()
	for c in host.get_children():
		if c is Button:
			host.remove_child(c)
			c.queue_free()

	var list: Array[Button] = []
	_control_buttons.clear()

	# 表头
	for h in ["menu.tab.action", "menu.tab.key1", "menu.tab.key2"]:
		var hl := Label.new()
		hl.text = I18n.t(h)
		hl.add_theme_font_size_override("font_size", 18)
		hl.add_theme_color_override("font_color", TEXT_DIM)
		hl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		if h == "menu.tab.action":
			hl.custom_minimum_size = Vector2(NAME_COL_WIDTH, 0)
		grid.add_child(hl)

	for action in InputBindings.ACTIONS.keys():
		# 第一列：动作名
		var name_label := Label.new()
		name_label.text = I18n.t(str(InputBindings.ACTION_LABEL_KEYS.get(action, action)))
		name_label.add_theme_font_size_override("font_size", 20)
		name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		name_label.custom_minimum_size = Vector2(NAME_COL_WIDTH, 0)
		grid.add_child(name_label)

		# 第二、三列：两个绑定格子，各管各的槽位
		var row: Array[Button] = []
		for slot in BIND_SLOTS:
			var b := _make_cell_button(action, slot)
			grid.add_child(b)
			row.append(b)
			list.append(b)
		_control_buttons[action] = row

	_refresh_all_cells()

	var reset := _make_option_button({
		"key": "menu.reset_keys", "enabled": true,
		"cb": func():
			if _gi != null:
				_gi.reset_all()
			_rebuild_controls()
	})
	host.add_child(reset)
	list.append(reset)

	# 「返回」在顶栏上（_build_page 建好的那个），登记进列表就行，别重建 ——
	# 重建就会多出一个返回按钮。
	var back: Button = _back_buttons.get(Page.CONTROLS, null) as Button
	if back != null and is_instance_valid(back):
		list.append(back)

	_buttons[Page.CONTROLS] = list


## 图形页的行：两列网格（左边名字 / 右边当前值）+ 一个「恢复默认」。
##
## 做成两列而不是一项一行堆下来，是为了「名字 ↔ 值」一眼对得上：
## 单列的话八行下来要靠眼睛横着扫，才找得到哪个值属于哪一项。
##
## 值那一列是普通按钮，点一下切到下一个值 —— 不用 radio，
## 因为八项之间本来就互相独立（阴影的档位不影响抗锯齿）。
func _build_graphics_rows(rows: VBoxContainer, list: Array[Button]) -> void:
	var card := RaceTheme.card()
	card.custom_minimum_size = Vector2(760, 0)
	var body := RaceTheme.card_body(card, 26)
	rows.add_child(card)

	for i in GraphicsSettings.count():
		var key := GraphicsSettings.label_key(i)
		var name_label := RaceTheme.text_label(I18n.t(key), 18, RaceTheme.TEXT_DIM)
		name_label.set_meta("i18n_key", key)
		name_label.custom_minimum_size = Vector2(300, 0)
		_graphics_name_labels.append(name_label)

		# 值按钮**不带 i18n_key**：它的文字是「当前值」（跟着设置走），
		# 不是固定文案 —— 挂上 key 的话 _refresh_texts() 会按 key 把它刷错。
		var value_btn := RaceTheme.value_button("", 170)
		RaceTheme.apply_padding(value_btn, 4)
		value_btn.pressed.connect(_on_option_pressed.bind(_on_graphics_value.bind(i), "toggle"))
		_graphics_value_buttons.append(value_btn)
		list.append(value_btn)
		body.add_child(_setting_row(name_label, value_btn))
		body.add_child(RaceTheme.gap(8))

	# 「恢复默认」：八项一次清回出厂值，不用一项项点回去。
	var reset := _make_option_button({
		"key": "graphics.reset", "enabled": true,
		"width": CONTENT_WIDTH, "font_size": 20, "row_height": 36, "pad": 4,
		"cb": _reset_graphics,
	})
	rows.add_child(reset)
	list.append(reset)


## 点「当前值」按钮：切到下一个值，立刻生效并写盘。
##
## 这里用**成员方法 + bind**而不是 lambda：GDScript 的 lambda 是按值捕获局部变量的，
## 在 lambda 里想改它自己那个按钮是做不到的（拿不到引用）。
## 换成方法之后，按钮引用从 _graphics_value_buttons 里按下标取。
func _on_graphics_value(idx: int) -> void:
	GraphicsSettings.cycle(idx)
	_refresh_graphics_values()
	graphics_changed.emit()


## 「恢复默认」：八项全回出厂值，立刻生效并写盘。
func _reset_graphics() -> void:
	GraphicsSettings.reset_all()
	_refresh_graphics_values()
	graphics_changed.emit()


## 把每一项的当前值刷到对应的按钮上，左边的名字也按当前语言刷一遍。
##
## 不整块重建 —— 重建会把按钮全换掉，焦点跟着丢，
## 玩家连点两下就发现键盘方向键失灵了。
func _refresh_graphics_values() -> void:
	var vals := GraphicsSettings.values()
	# 全屏时窗口尺寸由屏幕决定，「窗口分辨率」这一项按不生效 ——
	# 置灰比让它看着能点却没反应诚实。
	var fullscreen := int(vals[GraphicsSettings.Opt.DISPLAY_MODE]) == 1
	for i in _graphics_value_buttons.size():
		var b := _graphics_value_buttons[i]
		if b != null and is_instance_valid(b):
			b.text = GraphicsSettings.label_of(i, int(vals[i]))
			b.disabled = fullscreen and i == GraphicsSettings.Opt.WINDOW_SIZE
	for lbl in _graphics_name_labels:
		if lbl != null and is_instance_valid(lbl):
			lbl.text = I18n.t(str(lbl.get_meta("i18n_key", "")))


## 视角页的行：左边设置项名字，右边「当前值」按钮。
## 跟图形页一模一样的排法 —— 两列网格，不整块重建（重建会丢焦点）。
func _build_look_rows(rows: VBoxContainer, list: Array[Button]) -> void:
	var card := RaceTheme.card()
	card.custom_minimum_size = Vector2(760, 0)
	var body := RaceTheme.card_body(card, 26)
	rows.add_child(card)

	for i in LookSettings.count():
		var key := LookSettings.label_key(i)
		var name_label := RaceTheme.text_label(I18n.t(key), 18, RaceTheme.TEXT_DIM)
		name_label.set_meta("i18n_key", key)
		name_label.custom_minimum_size = Vector2(300, 0)
		_look_name_labels.append(name_label)

		# 值按钮**不带 i18n_key**：它的文字是「当前值」（跟着设置走）。
		var value_btn := RaceTheme.value_button("", 170)
		RaceTheme.apply_padding(value_btn, 4)
		value_btn.pressed.connect(_on_option_pressed.bind(_on_look_value.bind(i), "toggle"))
		_look_value_buttons.append(value_btn)
		list.append(value_btn)
		body.add_child(_setting_row(name_label, value_btn))
		body.add_child(RaceTheme.gap(8))

	var reset := _make_option_button({
		"key": "look.reset", "enabled": true,
		"width": CONTENT_WIDTH, "font_size": 20, "row_height": 36, "pad": 4,
		"cb": _reset_look,
	})
	rows.add_child(reset)
	list.append(reset)


## 点「当前值」按钮：切到下一个值，立刻生效并写盘。
func _on_look_value(idx: int) -> void:
	LookSettings.cycle(idx)
	LookSettings.refresh()
	_refresh_look_values()
	look_changed.emit()


## 「恢复默认」：三项全回出厂值。
func _reset_look() -> void:
	LookSettings.reset_all()
	LookSettings.refresh()
	_refresh_look_values()
	look_changed.emit()


## 把每一项的当前值刷到对应的按钮上，左边的名字也按当前语言刷一遍。
func _refresh_look_values() -> void:
	var vals := LookSettings.values()
	for i in _look_value_buttons.size():
		var b := _look_value_buttons[i]
		if b != null and is_instance_valid(b):
			b.text = LookSettings.label_of(i, int(vals[i]))
	for lbl in _look_name_labels:
		if lbl != null and is_instance_valid(lbl):
			lbl.text = I18n.t(str(lbl.get_meta("i18n_key", "")))


# ---------------------------------------------------------------- 音频页

## 音频页的行：左边设置项名字，右边音量滑条 + 百分比。
##
## 音量用滑条而不是「点一下切一档」：音量本来就是连续量，
## 分档切（0 / 25 / 50 / 75 / 100）调不出「稍微小声一点」这种需求。
##
## 滑条**不整块重建**（重建会丢焦点，玩家连点两下就发现方向键失灵了）。
func _build_audio_rows(rows: VBoxContainer, list: Array[Button]) -> void:
	var card := RaceTheme.card()
	card.custom_minimum_size = Vector2(760, 0)
	var body := RaceTheme.card_body(card, 26)
	rows.add_child(card)

	for i in AudioSettings.count():
		var key := AudioSettings.label_key(i)
		var name_label := RaceTheme.text_label(I18n.t(key), 18, RaceTheme.TEXT_DIM)
		name_label.set_meta("i18n_key", key)
		name_label.custom_minimum_size = Vector2(300, 0)
		_audio_name_labels.append(name_label)

		var slider := RaceTheme.slider(260.0)
		slider.value = AudioSettings.value_of(i) * 100.0
		slider.value_changed.connect(_on_audio_value.bind(i))
		slider.drag_ended.connect(_on_audio_drag_ended)
		_audio_sliders.append(slider)

		var val := RaceTheme.text_label("%d%%" % int(round(slider.value)), 18, RaceTheme.TEXT)
		val.custom_minimum_size = Vector2(56, 0)
		val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		_audio_value_labels.append(val)

		body.add_child(_audio_row(name_label, slider, val))
		body.add_child(RaceTheme.gap(8))

	var reset := _make_option_button({
		"key": "audio.reset", "enabled": true,
		"width": CONTENT_WIDTH, "font_size": 20, "row_height": 36, "pad": 4,
		"cb": _reset_audio,
	})
	rows.add_child(reset)
	list.append(reset)


## 设置页的一行：左边名字、右边控件。
func _setting_row(label_node: Label, control: Control) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	label_node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label_node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(label_node)
	control.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(control)
	return row


## 音频页的一行：名字 / 滑条 / 百分比。
func _audio_row(label_node: Label, slider: HSlider, value_node: Label) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	label_node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label_node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(label_node)
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(slider)
	value_node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(value_node)
	return row


## 滑条动了：写盘 + 立刻生效。
##
## 不用发信号通知谁 —— 四个音量节点（BGM / 引擎 / 胎噪 / 音效池）每帧都读一次
## AudioSettings，这里写进去，下一帧声音就变了。
func _on_audio_value(value: float, idx: int) -> void:
	AudioSettings.set_value(idx, value / 100.0)
	_refresh_audio_values()


## 松手时放一声试听，让玩家立刻听到「音效」这一档现在的响度。
##
## 音乐那一档在菜单里本来就放着（听得出来）；
## 引擎 / 车辆那两档菜单里没有声音，放不了试听。
func _on_audio_drag_ended(_changed: bool) -> void:
	if _audio != null:
		_audio.play_role("click")


## 「恢复默认」：五项全回 100%。
func _reset_audio() -> void:
	AudioSettings.reset_all()
	_refresh_audio_values()


## 把每一项的当前音量刷到滑条和百分比上，左边的名字也按当前语言刷一遍。
##
## 用 set_value_no_signal：直接设 value 会又触发 value_changed →
## 又去写盘 → 又刷一遍，来回打转。
func _refresh_audio_values() -> void:
	for i in _audio_sliders.size():
		var s := _audio_sliders[i]
		if s == null or not is_instance_valid(s):
			continue
		s.set_value_no_signal(AudioSettings.value_of(i) * 100.0)
		if i < _audio_value_labels.size():
			var lbl := _audio_value_labels[i]
			if lbl != null and is_instance_valid(lbl):
				lbl.text = "%d%%" % int(round(s.value))
	for name_lbl in _audio_name_labels:
		if name_lbl != null and is_instance_valid(name_lbl):
			name_lbl.text = I18n.t(str(name_lbl.get_meta("i18n_key", "")))


func _rebuild_difficulty() -> void:
	var rows := _rows_items[Page.DIFFICULTY] as VBoxContainer
	# 整块清空重建。先 remove_child 把它从树上摘掉（这样这一帧就不会
	# 同时存在新旧两套、布局高度跳一下），再 queue_free 释放。
	for c in rows.get_children():
		rows.remove_child(c)
		c.queue_free()

	var cur := GameSettings.get_difficulty()
	var list: Array[Button] = []
	for i in GameDifficulty.count():
		var name_s: String = I18n.t(GameDifficulty.label_key(i))
		var idx := i
		var b := _make_option_button({
			"text": name_s, "enabled": true, "toggle": true,
			"cb": func():
				GameSettings.set_difficulty(idx)
				_rebuild_difficulty(),
		})
		# 当前难度：按下去（走菜单的「选中」样式）
		b.button_pressed = i == cur
		rows.add_child(b)
		list.append(b)

	# 「返回」是 _build_page 建好的那一个（在 rows 容器外面），直接复用，
	# 不要重建 —— 重建就会多出一个。
	var back: Button = _back_buttons.get(Page.DIFFICULTY, null)
	if back != null and is_instance_valid(back):
		list.append(back)

	_buttons[Page.DIFFICULTY] = list


# ---------------------------------------------------------------- 按键捕获

## 开始捕获按键：只改被点的那个格子（槽位）。
##
## 捕获期间的规则：
##   按一个键 → 写进这个槽位（原来那个键就没了）
##   再按同一个键 → 清空这个槽位
##   Esc → 结束捕获（每次改动立刻生效并写盘，所以 Esc 只是「结束」，不是「撤销」）
func _begin_capture(action: String, slot: int) -> void:
	_capturing = action
	_capture_slot = slot
	_refresh_all_cells()
	# 焦点落到被点的格子上：橙色描边就是「正在收键」的提示。
	# 不用文字标记 —— 上一版「＋」是给「一行一个动作、点了就追加」设计的，
	# 现在两格各自独立，「＋」读起来像「这里还能再加一个」，反而误导。
	var row: Array = _control_buttons.get(action, null) as Array
	if row != null and slot < row.size():
		var b := row[slot] as Button
		if b != null and is_instance_valid(b):
			b.grab_focus()


## 结束捕获
func _end_capture() -> void:
	_capturing = ""
	_capture_slot = 0
	_refresh_all_cells()


## 捕获期间按下一个键：写进被点的那个槽位
func _toggle_key(action: String, slot: int, code: int) -> void:
	if _gi == null:
		return
	var codes := _gi.current_bindings(action)
	# 同一个键在一个动作里只能出现一次：先把它从别的槽位挪走
	for i in codes.size():
		if int(codes[i]) == code and i != slot:
			codes.remove_at(i)
			if i < slot:
				slot -= 1
			break
	if slot < codes.size():
		# 点的是已有槽位：按同一个键 = 清空，否则替换
		if int(codes[slot]) == code:
			codes.remove_at(slot)
		else:
			codes[slot] = code
	else:
		# 点的是空槽位：追加进去（落进最后一个空列）
		codes.append(code)
	_gi.rebind(action, codes)


## 刷新所有绑定格子的文字
func _refresh_all_cells() -> void:
	for action in _control_buttons.keys():
		_refresh_cells(action)


## 刷新某个动作的两个格子
func _refresh_cells(action: String) -> void:
	var row: Array = _control_buttons.get(action, null) as Array
	if row == null:
		return
	var codes: Array = []
	if _gi != null:
		codes = _gi.current_bindings(action)
	for i in row.size():
		var b := row[i] as Button
		if b == null or not is_instance_valid(b):
			continue
		var t := "—"
		if i < codes.size():
			t = InputBindings.key_name(int(codes[i]))
		b.text = t
		# 橙色描边**只**给正在收键的那一格。
		# 普通焦点不带强调色 —— 否则「这格在收键」和「这格只是有焦点」长得一样，
		# 分不清当前到底是不是在收键。
		var active := action == _capturing and i == _capture_slot
		b.add_theme_stylebox_override("normal", _cell_style(0.16 if active else 0.05, 1.0 if active else 0.0))
		b.add_theme_stylebox_override("hover", _cell_style(0.16 if active else 0.12, 1.0 if active else 0.0))
		# focus 跟主题一样：只有一层极淡的底色，不画竖条。
		# 正在收键的那一格例外 —— 它靠「亮底 + 四周黄框」表达，
		# 不能和普通焦点长得一样，否则分不清当前到底是不是在收键。
		b.add_theme_stylebox_override("focus", _cell_style(0.16 if active else 0.08, 1.0 if active else 0.0))


## 绑定格子按钮：点一下就进入该槽位的捕获。
## 用一套更紧凑的样式（主题默认的内容边距有 12px，8 行就得滚动才看不全）。
func _make_cell_button(action: String, slot: int) -> Button:
	var b := Button.new()
	b.text = "—"
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.add_theme_font_size_override("font_size", 20)
	b.custom_minimum_size = Vector2(80, 34)
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.focus_mode = Control.FOCUS_ALL
	b.add_theme_stylebox_override("normal", _cell_style(0.05, 0.10))
	b.add_theme_stylebox_override("hover", _cell_style(0.12, 0.0))
	b.add_theme_stylebox_override("pressed", _cell_style(0.30, 1.0))
	b.add_theme_stylebox_override("focus", _cell_style(0.08, 0.0))
	b.pressed.connect(_on_option_pressed.bind(func() -> void: _begin_capture(action, slot), "toggle"))
	return b


## 绑定格子的样式：alpha = 底色浓度，accent = 边框是否用强调色
func _cell_style(alpha: float, accent: float) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, alpha)
	sb.set_content_margin_all(4)
	sb.set_corner_radius_all(4)
	sb.border_width_bottom = 2
	# 强调色用「四周一圈细黄框」，不再用左侧竖条 ——
	# 竖条是上一版 focus 的做法，现在整套菜单里没有任何竖条了。
	if accent > 0.5:
		sb.border_width_top = 1
		sb.border_width_left = 1
		sb.border_width_right = 1
		sb.border_color = ACCENT
	else:
		sb.border_color = Color(1, 1, 1, 0.10)
	return sb


## 某个动作第 slot 个绑定格子的文字（门禁 / 调试用）
func cell_text(action: String, slot: int) -> String:
	var row: Array = _control_buttons.get(action, null) as Array
	if row == null or slot >= row.size():
		return ""
	var b := row[slot] as Button
	if b == null or not is_instance_valid(b):
		return ""
	return b.text


func _input(event: InputEvent) -> void:
	if _capturing.is_empty():
		return
	if not (event is InputEventKey):
		return
	var k := event as InputEventKey
	if not k.pressed or k.echo:
		return
	if k.keycode == KEY_ESCAPE:
		# Esc = 取消这次捕获（还没按键，绑定没动过）
		_end_capture()
	else:
		var code := k.physical_keycode
		if code == 0:
			code = k.keycode
		_toggle_key(_capturing, _capture_slot, code)
		# 一次点击只收一个键：收完立刻结束捕获。
		# 否则捕获会一直挂着，之后按的 ↑↓ 会被当成「再绑一个键」吞掉 ——
		# 想用方向键翻页，结果把方向键绑进了刚才那个格子，配置被静默改掉。
		_end_capture()
	get_viewport().set_input_as_handled()


## Esc：关掉捕获 / 弹出上一层
##
## 另外还接管了「没有焦点时」的键盘操作 —— 页面不再自动聚焦
## （打开菜单时第一项不该比别人特殊），但键盘还得能用：
## Godot 的方向键导航**只在已经有焦点时**才工作，
## 焦点为空时按 ↓ 什么都不会发生（实测）。所以这里手动把焦点带进来。
##
## Enter 同理：以前焦点默认在第一项，按 Enter 直接就是「第一项」；
## 现在没焦点了，这里直接触发第一项，动作跟以前一模一样。
func _unhandled_input(event: InputEvent) -> void:
	if visible and _capturing.is_empty() and get_viewport().gui_get_focus_owner() == null:
		if event.is_action_pressed("ui_down"):
			_focus_edge(current_page(), false)
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed("ui_up"):
			_focus_edge(current_page(), true)
			get_viewport().set_input_as_handled()
			return
		if event.is_action_pressed("ui_accept"):
			_activate_first(current_page())
			get_viewport().set_input_as_handled()
			return

	# 暂停模式：Esc 在「设置 / 控制 / 难度」里是退回上一层，
	# 到了「暂停」页（根页面）就是继续游戏。
	if mode == Mode.PAUSE:
		if not event.is_action_pressed("ui_cancel"):
			return
		if _capturing.is_empty():
			if visible:
				# 结算页是终点，Esc 不关它：只有「重新开始 / 返回主菜单」
				if current_page() != Page.RESULT:
					go_back()
			elif can_open:
				open_pause()
			get_viewport().set_input_as_handled()
		return
	# 菜单收起时不响应 Esc。
	# 游戏进行中主菜单是藏着的，这时候 Esc 归暂停菜单管（弹暂停菜单）；
	# 主菜单还在栈里（选车 / 选地图那几页）时若还照常弹栈，
	# 玩家按 Esc 会把一个看不见的菜单栈悄悄改掉，暂停菜单也收不到这个 Esc。
	if not visible:
		return
	if not _capturing.is_empty():
		return
	if event.is_action_pressed("ui_cancel"):
		if _stack.size() > 1:
			_pop()
			get_viewport().set_input_as_handled()
		elif visible:
			# 主菜单按 Esc 不退出（免得误触），但仍然吃掉事件
			get_viewport().set_input_as_handled()


# ---------------------------------------------------------------- 对外接口

## 加载世界期间显示「加载中」并屏蔽输入
func set_loading(on: bool) -> void:
	_loading.visible = on
	for p in _buttons.keys():
		for b in (_buttons[p] as Array):
			if b is Button:
				(b as Button).disabled = true if on else bool((b as Button).get_meta("orig_disabled", false))
	# 预览面板里的「返回 / 确定」不在 _buttons 表里，也得跟着禁 ——
	# 不然载入过程中点「返回」会退回上一页、点「确定」会再发一次 start_game。
	if _car_preview != null:
		_car_preview.set_actions_disabled(on)
	if _map_preview != null:
		_map_preview.set_actions_disabled(on)


## 调试：直接跳到某个页面（配合 --menupage 截图用）
func goto_page(page_name: String) -> void:
	var target := -1
	match page_name:
		"main": target = Page.MAIN
		"mode": target = Page.MODE
		"car": target = Page.CAR
		"map": target = Page.MAP
		"settings": target = Page.SETTINGS
		"controls": target = Page.CONTROLS
		"difficulty": target = Page.DIFFICULTY
		"graphics": target = Page.GRAPHICS
		"camera": target = Page.CAMERA
		"audio": target = Page.AUDIO
		"language": target = Page.LANGUAGE
		"pause": target = Page.PAUSE
		"result": target = Page.RESULT
	if target < 0:
		return
	# 结算页只有暂停菜单里才有（主菜单不建它）
	if not _pages.has(target):
		return
	# 栈底随模式走：主菜单的根是主菜单页，暂停菜单的根是暂停页。
	var root := Page.PAUSE if mode == Mode.PAUSE else Page.MAIN
	# 分开写而不是用三元表达式：三元里数组字面量会被推断成无类型 Array，
	# 赋给 Array[int] 会报 "Trying to assign an array of type Array"。
	# 这里再显式声明成 Array[int]，免得字面量被当成无类型数组。
	var new_stack: Array[int] = [root]
	if target != root:
		new_stack.append(target)
	_stack = new_stack
	_show_page(target)
