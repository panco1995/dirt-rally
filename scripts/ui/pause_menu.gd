class_name PauseMenu
extends Control
## 暂停菜单：游戏中按 Esc 弹出。
##
## 五个选项：继续 / 重新开始 / 设置 / 返回主菜单 / 退出游戏。
##
## 打开时把整棵树暂停（get_tree().paused = true）：物理、_process、比赛计时一起冻住，
## 车停在原地、AI 不再跑、圈速不再走。菜单自己必须是 PROCESS_MODE_ALWAYS ——
## 否则一暂停就再也收不到 Esc，玩家只能靠鼠标点「继续」才能退出暂停。
##
## 「设置」不是另写一套：直接把主菜单那套 GameMenu 以**覆盖模式**实例化，
## 压在游戏画面上。改键、难度这些逻辑只有一份，改了立刻生效。
##
## 菜单只发信号，不碰游戏逻辑：重开 / 回主菜单 / 退出都由 main.gd 接手。
## 理由和主菜单一样：菜单只管「玩家点了哪个」，至于怎么重开、怎么拆世界，
## 是游戏流程的事，不该塞进 UI 里。

signal resume_requested()
signal restart_requested()
signal main_menu_requested()
signal quit_requested()
signal opened()

## 菜单宽度。比主菜单窄 —— 暂停的时候玩家在看的是游戏，不是菜单。
const MENU_WIDTH := 320.0

var _buttons: Array[Button] = []
var _title: Label
## 面板：压暗层 + 四个按钮。打开设置时整块收起，只留设置页。
var _panel: Control
## 设置页：主菜单那套 GameMenu 的覆盖模式实例
var _settings: GameMenu = null
## 设置页是不是正开着（开着的时候 Esc 归它管）
var _settings_open := false


## Esc 能不能打开菜单。
##
## 菜单是在世界生成完之后才建的，所以「主菜单还开着」的时候压根没有这个节点；
## 但从主菜单回到游戏、或者世界还在加载的间隙，这个开关能保证
## 玩家按 Esc 不会在不该弹的地方弹出暂停菜单。
var can_open := false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# 挡住鼠标：暂停时点游戏画面不该有任何反应
	mouse_filter = Control.MOUSE_FILTER_STOP
	# 暂停时也要收得到 Esc —— 否则开了就关不掉（这是必须 PROCESS_MODE_ALWAYS 的原因）
	process_mode = Node.PROCESS_MODE_ALWAYS
	theme = MenuTheme.build_theme()
	_build_ui()
	_build_settings()
	visible = false


# ---------------------------------------------------------------- 构建

func _build_ui() -> void:
	# 面板装在一层 Control 里：打开设置时整块收起（压暗层 + 按钮一起），
	# 只留设置页。子节点都用 anchor 摆位（不是靠容器算尺寸），
	# 所以中间夹一层普通 Control 不会像夹在 VBox 里那样把高度算成 0。
	_panel = Control.new()
	_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_panel)

	# 半透明压暗：游戏画面还在后面，但菜单是清晰的视觉焦点。
	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.03, 0.05, 0.55)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(center)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	center.add_child(box)

	_title = Label.new()
	_title.text = "暂停"
	_title.add_theme_font_size_override("font_size", 44)
	_title.add_theme_color_override("font_color", MenuTheme.ACCENT)
	box.add_child(_centered(_title))
	box.add_child(_spacer(10))

	_add_option(box, "继续", func(): _on_resume())
	_add_option(box, "重新开始", func(): _on_restart())
	_add_option(box, "设置", func(): _on_settings())
	_add_option(box, "返回主菜单", func(): _on_main_menu())
	_add_option(box, "退出游戏", func(): _on_quit())


func _add_option(box: VBoxContainer, text: String, cb: Callable) -> void:
	var b := MenuTheme.make_option_button(text, MENU_WIDTH, 28)
	# 底色比主菜单更实一点：主菜单背后是一张不透明的渐变图，0.05 的白就够了；
	# 暂停菜单背后是明亮的 3D 画面，太透的话文字会和画面糊在一起。
	b.add_theme_stylebox_override("normal", _option_style(0.86, 0.10, false))
	b.add_theme_stylebox_override("hover", _option_style(0.86, 0.10, true))
	b.add_theme_stylebox_override("pressed", _option_style(0.94, 0.10, true))
	b.add_theme_stylebox_override("focus", _option_style(0.90, 0.10, false))
	b.pressed.connect(cb)
	box.add_child(b)
	_buttons.append(b)


## 设置页：复用主菜单那套 GameMenu（覆盖模式）。
##
## 直接实例化一份，而不是复用场景里那个主菜单：
## 那个主菜单建的时候是普通模式（不透明渐变背景、停在主菜单页），
## 中途改成覆盖模式的话背景来不及换。而且两个实例各管各的栈，互不干扰。
func _build_settings() -> void:
	_settings = GameMenu.new()
	_settings.overlay = true
	_settings.name = "SettingsOverlay"
	add_child(_settings)
	_settings.dismissed.connect(_on_settings_closed)
	_settings.visible = false


## 暂停菜单的按钮底色：深色半透明 + 一条淡下边线。
## accent = true 时下边线用强调色（鼠标悬停 / 按下）。
func _option_style(alpha: float, border_alpha: float, accent: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.06, 0.07, 0.09, alpha)
	sb.set_content_margin_all(12)
	sb.set_corner_radius_all(4)
	sb.border_width_bottom = 2
	if accent:
		sb.border_color = MenuTheme.ACCENT
	else:
		sb.border_color = Color(1, 1, 1, border_alpha)
	return sb


## 居中的文字。BoxContainer 里 Label 的 horizontal_alignment 不生效
## （容器按交叉轴拉伸子控件宽度，文字仍靠左），所以用 CenterContainer 包一层。
func _centered(label: Label) -> CenterContainer:
	var cc := CenterContainer.new()
	cc.add_child(label)
	return cc


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


# ---------------------------------------------------------------- 开合

## 打开菜单：显示 + 暂停整棵树。
func open() -> void:
	if visible:
		return
	visible = true
	# 暂停：物理、_process、比赛计时一起冻住，车就停在原地
	get_tree().paused = true
	_focus_first()
	opened.emit()


## 关闭菜单：收起 + 解除暂停。
func close() -> void:
	if not visible:
		return
	visible = false
	# 设置页开着的话也要一起收掉，不能留在暂停菜单上面
	if _settings_open:
		_settings_open = false
		_settings.visible = false
	_panel.visible = true
	get_tree().paused = false


## 菜单是否开着（和 GameMenu.is_active() 一个用途）
func is_open() -> bool:
	return visible


func _focus_first() -> void:
	for b in _buttons:
		if not b.disabled:
			b.grab_focus()
			return


# ---------------------------------------------------------------- 选项回调

## 继续：关掉菜单（顺带解除暂停），游戏接着跑。
func _on_resume() -> void:
	close()
	resume_requested.emit()


## 重新开始：先关菜单（解除暂停），再让 main.gd 重开一局。
## 顺序不能反 —— 倒计时靠 _process 推进，暂停着它是不会走的。
func _on_restart() -> void:
	close()
	restart_requested.emit()


## 设置：把主菜单那套设置页盖上来。
##
## 游戏保持暂停（设置页要能改键，改完直接接着开），只是暂停菜单的面板先收起。
func _on_settings() -> void:
	_settings_open = true
	_panel.visible = false
	_settings.visible = true
	_settings.focus_current()


## 设置页退出了：收起设置，把暂停菜单的面板放回来。
func _on_settings_closed() -> void:
	_settings_open = false
	_settings.visible = false
	_panel.visible = true
	_focus_first()


## 返回主菜单：同样先关菜单，否则拆世界的时候树还冻着。
func _on_main_menu() -> void:
	close()
	main_menu_requested.emit()


## 退出游戏。
func _on_quit() -> void:
	quit_requested.emit()


# ---------------------------------------------------------------- 输入

## Esc：暂停时 = 继续；游戏中 = 打开暂停菜单。
func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_cancel"):
		return
	# 设置页开着的时候 Esc 归设置页：在控制 / 难度页是退回上一层，
	# 只剩设置页时是关掉设置、回到暂停菜单。
	#
	# Esc 的处理放在这里而不是让设置页自己处理，是为了不依赖
	# 「两个 _unhandled_input 谁先收到」的先后顺序 ——
	# 顺序反了的话，Esc 会把整个暂停菜单一起关掉。
	if _settings_open:
		_settings.go_back()
		get_viewport().set_input_as_handled()
		return
	if visible:
		_on_resume()
	else:
		if not can_open:
			return
		open()
	get_viewport().set_input_as_handled()
