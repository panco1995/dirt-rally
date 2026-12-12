class_name RaceTheme
extends RefCounted
## 菜单的外观：gohud 主题（赛事琥珀）+ 常用控件工厂。
##
## 为什么不用 gohud 自带的预设：
##   默认深色主题是**蓝灰**配色，跟这个游戏一直用的琥珀橙（MenuTheme.ACCENT）
##   不是一套东西。这里把默认深色主题里写死的颜色按表整体换成赛车配色：
##   炭黑底 + 琥珀金强调色，顺带把圆角压小（仪表盘是硬的，不是圆的）。
##
## 踩过的三个坑（都写在这儿，改主题前先看一眼）：
##   1. gohud 把调色板**烘进了 .tres** —— StyleBoxFlat 里的 bg_color 是写死的值。
##      只改 GoUi.color() 的 token 没用，主题里那些写死的颜色得按表整体重映射。
##   2. 改主题要**深拷贝**（duplicate(true)）再改，别去改 addons 里那份共享资源 ——
##      否则同一进程里换别的预设时，颜色已经被改脏了。
##   3. gohud 自带的字体（Roboto / Cinzel）只有拉丁字形，中文会变成方块，
##      所以主题的 default_font 必须换成系统的中文字体。
##
## 用法：
## ```gdscript
## theme = RaceTheme.apply()      # 建菜单之前调一次
## var b := RaceTheme.option_button("开始比赛")
## ```

## 强调色：跟 HUD 一直用的琥珀橙同源
const ACCENT := Color("#FFC845")
## 正文色
const TEXT := Color("#EEF2F8")
## 次要文字色（副标题、表头、说明）
const TEXT_DIM := Color("#7A8598")
## 卡片底色
const SURFACE := Color("#141922")
## 页面底色
const BG := Color("#0A0D12")
## 强调色上的字（深色）
const ON_ACCENT := Color("#14100A")

## 旧配色 → 新配色。键是 gohud 默认深色主题里的原色，值是赛车配色。
## 匹配用 RGB 距离（忽略 alpha），所以 0.35 / 0.6 / 0.9 这些半透明版本
## 会跟着一起换掉，不用一个个列。
const MAP := {
	# 文字
	Color("#F2F5F9"): Color("#EEF2F8"),   # text
	Color("#A0A8B7"): Color("#AEB8C8"),   # secondary
	Color("#A8B3C2"): Color("#7A8598"),   # muted
	# 强调色：原来的天蓝换成琥珀金
	Color("#56CCF2"): Color("#FFC845"),   # accent
	Color("#78D5F3"): Color("#46B6E8"),   # info
	Color("#72D3F3"): Color("#46B6E8"),
	# 底色：深蓝黑换成更中性的炭黑
	Color("#0B1016"): Color("#0A0D12"),   # background
	Color("#070B11"): Color("#06080C"),
	Color("#1C222D"): Color("#1B212C"),   # surface_soft
	Color("#313741"): Color("#141922"),   # surface
	Color("#313B4C"): Color("#1B212C"),
	Color("#282F3D"): Color("#232B38"),   # surface_high
	Color("#52627B"): Color("#2E3746"),   # border
	# 状态色
	Color("#F27272"): Color("#FF5B5B"),   # danger
	Color("#F59797"): Color("#FF7A7A"),
	Color("#F28F90"): Color("#FF7A7A"),
}

## 距离平方上限：sqrt(0.0025) ≈ 0.05（0~1 的 RGB 空间），超过就不算命中。
const MATCH_TOLERANCE := 0.0025

## 装好了没有。主菜单和暂停菜单各建一次，只装一次。
static var _installed := false


## 装上主题。建任何 gohud 控件之前都要先调它。
static func apply() -> Theme:
	if _installed:
		return GoUi.theme()
	# 图标库（1000 个）+ 默认那套，一起装上：菜单要用的图标在里面
	GoUi.add_icons(GoIconLibrary.icon_set())
	GoUi.use_preset(GoThemePresets.DEFAULT_DARK)
	# 深拷贝一份再改（见文件头的坑 ②）
	var look := GoUi.theme().duplicate(true) as Theme
	remap_theme(look)
	apply_font(look)
	apply_font_sizes(look)
	# 运行时画的那部分（皮肤画的按钮、列表、芯片）走 token，token 也得一起换
	GoUi.config.color_overrides = {
		GoTheme.BACKGROUND: BG,
		GoTheme.SURFACE: SURFACE,
		GoTheme.SURFACE_SOFT: Color("#1B212C"),
		GoTheme.SURFACE_HIGH: Color("#232B38"),
		GoTheme.BORDER: Color("#2E3746"),
		GoTheme.TEXT: TEXT,
		GoTheme.SECONDARY: Color("#AEB8C8"),
		GoTheme.MUTED: TEXT_DIM,
		GoTheme.ACCENT: ACCENT,
		GoTheme.ON_ACCENT: ON_ACCENT,
		GoTheme.SUCCESS: Color("#46D07A"),
		GoTheme.WARNING: ACCENT,
		GoTheme.DANGER: Color("#FF5B5B"),
		GoTheme.INFO: Color("#46B6E8"),
	}
	# 主题换掉：config.theme 优先于 preset 的主题
	GoUi.config.theme = look
	GoUi.refresh()
	_installed = true
	return look


## 主题里所有写死的颜色按颜色表换一遍，顺带把圆角压小。
static func remap_theme(theme: Theme, radius_scale := 0.45) -> void:
	for type_name in theme.get_stylebox_type_list():
		for sb_name in theme.get_stylebox_list(type_name):
			var sb := theme.get_stylebox(sb_name, type_name)
			if sb == null:
				continue
			if sb is StyleBoxFlat:
				var flat := sb as StyleBoxFlat
				flat.bg_color = map_color(flat.bg_color)
				flat.border_color = map_color(flat.border_color)
				flat.shadow_color = map_color(flat.shadow_color)
				# 圆角压小：仪表盘是硬的。至少留 2px，不然小按钮会变成胶囊。
				flat.corner_radius_top_left = _scaled(flat.corner_radius_top_left, radius_scale)
				flat.corner_radius_top_right = _scaled(flat.corner_radius_top_right, radius_scale)
				flat.corner_radius_bottom_left = _scaled(flat.corner_radius_bottom_left, radius_scale)
				flat.corner_radius_bottom_right = _scaled(flat.corner_radius_bottom_right, radius_scale)
		for color_name in theme.get_color_list(type_name):
			theme.set_color(color_name, type_name, map_color(theme.get_color(color_name, type_name)))


## 一个颜色在不在旧配色表里；在就换成新配色，不在就原样返回。
static func map_color(c: Color) -> Color:
	if c.a <= 0.001:
		return c
	var best := Color(0, 0, 0, 1)
	var best_d := 999.0
	for src in MAP:
		var s := src as Color
		var tgt := MAP[src] as Color
		var d := (c.r - s.r) * (c.r - s.r) \
				+ (c.g - s.g) * (c.g - s.g) \
				+ (c.b - s.b) * (c.b - s.b)
		if d < best_d:
			best_d = d
			best = tgt
	if best_d > MATCH_TOLERANCE:
		return c
	return Color(best.r, best.g, best.b, c.a)


## 主题字体换成系统中文字体（见文件头的坑 ③）。
static func apply_font(theme: Theme) -> void:
	theme.default_font = MenuTheme.make_font()


## 把 gohud 的默认字号（16 起步，偏小）调到适合中文和 1280×720 的尺寸。
static func apply_font_sizes(theme: Theme) -> void:
	for type_name in [&"Label", &"Button", &"CheckBox", &"CheckButton", &"LineEdit", &"OptionButton"]:
		if theme.get_font_size(&"font_size", type_name) > 0:
			theme.set_font_size(&"font_size", type_name, 18)
	theme.set_font_size(&"font_size", &"GoTitleLabel", 34)
	theme.set_font_size(&"font_size", &"GoSubtitleLabel", 22)
	theme.set_font_size(&"font_size", &"GoCaptionLabel", 15)
	theme.set_font_size(&"font_size", &"GoCompactLabel", 13)
	theme.set_font_size(&"font_size", &"GoMicroLabel", 12)
	theme.set_font_size(&"font_size", &"GoCompactButton", 15)
	theme.default_font_size = 18


static func _scaled(radius: int, scale: float) -> int:
	return maxi(2, roundi(float(radius) * scale))


# ---------------------------------------------------------------- 控件工厂

## 导航行：图标 + 文字，固定宽度、整行居中。
##
## 文字**居中**：按钮的 alignment 决定图标和文字怎么排（Button 的 icon 跟文字
## 一起居中），左对齐的话图标会顶在边上、字飘到中间，看着不像一条菜单项。
static func nav_button(text: String, icon: StringName = &"", width := 330.0,
		height := 48.0) -> Button:
	var b := Button.new()
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.focus_mode = Control.FOCUS_ALL
	b.theme = GoUi.theme()
	GoStyle.style_button(b, GoStyle.Tone.NORMAL)
	b.custom_minimum_size = Vector2(width, height)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	if not icon.is_empty():
		GoStyle.apply_icon(b, icon, 20, TEXT_DIM)
	return b


## 导航行的「选中」样式：琥珀左边条 + 淡底 + 右端箭头。
static func mark_nav_selected(b: Button) -> void:
	var accent := ACCENT
	var face := StyleBoxFlat.new()
	face.bg_color = Color(accent.r, accent.g, accent.b, 0.12)
	face.border_color = Color(accent.r, accent.g, accent.b, 0.45)
	face.set_border_width_all(1)
	face.set_corner_radius_all(3)
	face.set_content_margin_all(12)
	b.add_theme_stylebox_override(&"normal", face)
	var hover := face.duplicate() as StyleBoxFlat
	hover.bg_color = Color(accent.r, accent.g, accent.b, 0.22)
	b.add_theme_stylebox_override(&"hover", hover)
	b.add_theme_color_override(&"icon_normal_color", accent)
	b.add_theme_color_override(&"font_color", Color.WHITE)


## 普通选项按钮：gohud 的底子 + 菜单的宽度 / 字号。
##
## 尺寸和 size_flags 必须在 style_button **之后**设：
## gohud 的 style_button 会把最小高度改成 BUTTON_HEIGHT、把横向拉伸改成
## EXPAND_FILL —— 菜单要的是固定宽度 + 居中，所以得覆盖回去。
static func option_button(text: String, width := 440.0, font_size := 20, height := 48.0,
		tone := GoStyle.Tone.NORMAL, icon: StringName = &"") -> Button:
	var b := Button.new()
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.focus_mode = Control.FOCUS_ALL
	b.theme = GoUi.theme()
	GoStyle.style_button(b, tone)
	# width <= 0 = 宽度跟着内容走（图标 + 文字刚好挨着，不留一大截空白）。
	# 给了宽度就固定宽度：图形页的值列要的是对齐的一列。
	b.custom_minimum_size = Vector2(maxf(width, 0.0), height)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	GoStyle.pin_font_size(b, font_size)
	if not icon.is_empty():
		GoStyle.apply_icon(b, icon, 20, TEXT_DIM)
	return b


## 改一个按钮的内边距。
##
## gohud 的按钮底色来自主题（按 type variation 找），要单独改某个按钮的
## padding 就得把主题里那套样式盒复制一份、盖掉内容边距。
## 图形页的值列用紧凑档（pad = 4）就是这个原因 ——
## 默认 12 px 的边距让一个 20 px 字号的按钮至少 50 多 px 高，
## 八项摆下来图形页就顶出屏幕、「返回」被挤出可视区了。
static func apply_padding(b: Button, pad: int) -> void:
	for state in [&"normal", &"hover", &"pressed", &"hover_pressed", &"disabled", &"focus"]:
		var sb := b.get_theme_stylebox(state)
		if sb == null:
			continue
		var copy := sb.duplicate() as StyleBox
		copy.set_content_margin_all(pad)
		b.add_theme_stylebox_override(state, copy)


## 主按钮（实心强调色）：一屏里只该有一个。
static func primary_button(text: String, width := 440.0, height := 54.0) -> Button:
	return option_button(text, width, 20, height, GoStyle.Tone.PRIMARY)


## 设置页那种「当前值」按钮：点一下切到下一个值。
static func value_button(text: String, width := 170.0) -> Button:
	var b := option_button(text, width, 18, 34, GoStyle.Tone.NORMAL)
	b.size_flags_horizontal = Control.SIZE_SHRINK_END
	return b


## 一张卡片（深色底 + 细边框）。
static func card() -> PanelContainer:
	var pc := PanelContainer.new()
	pc.add_theme_stylebox_override(&"panel", GoStyle.box(GoTheme.BOX_CARD))
	pc.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return pc


## 卡片里的内容层：内边距 + 竖排。
static func card_body(card: PanelContainer, pad := 24) -> VBoxContainer:
	var margin := MarginContainer.new()
	margin.add_theme_constant_override(&"margin_left", pad)
	margin.add_theme_constant_override(&"margin_top", pad)
	margin.add_theme_constant_override(&"margin_right", pad)
	margin.add_theme_constant_override(&"margin_bottom", pad)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 6)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_child(box)
	return box


## 分组小标题（字母拉开一点，像仪表盘上的分区标签）。
static func section_label(text: String) -> Label:
	var l := GoStyle.label(text, GoTheme.ROLE_CAPTION, TEXT_DIM)
	GoStyle.pin_font_size(l, 14)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## 页面标题。
static func title_label(text: String, size := 30) -> Label:
	var l := GoStyle.label(text, GoTheme.ROLE_TITLE, Color.WHITE)
	GoStyle.pin_font_size(l, size)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## 一行普通文字。
static func text_label(text: String, size := 18, ink := Color.TRANSPARENT) -> Label:
	var l := GoStyle.label(text, GoTheme.ROLE_BODY, ink)
	GoStyle.pin_font_size(l, size)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


## 分隔线。
static func rule(width := 0.0) -> Control:
	var line := ColorRect.new()
	line.color = Color(1, 1, 1, 0.10)
	line.custom_minimum_size = Vector2(width, 1)
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return line


## 竖排间隙。
static func gap(height: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, height)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


## 音量滑条：暗色轨道 + 琥珀已填充段 + 圆点滑块。
static func slider(width := 260.0) -> HSlider:
	var s := HSlider.new()
	s.theme = GoUi.theme()
	s.min_value = 0.0
	s.max_value = 100.0
	s.step = 1.0
	s.custom_minimum_size = Vector2(width, 26.0)
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	s.focus_mode = Control.FOCUS_ALL

	var track := StyleBoxFlat.new()
	track.bg_color = Color(1.0, 1.0, 1.0, 0.12)
	track.set_content_margin_all(3)
	track.set_corner_radius_all(3)
	s.add_theme_stylebox_override(&"slider", track)

	var area := track.duplicate() as StyleBoxFlat
	area.bg_color = Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.55)
	s.add_theme_stylebox_override(&"grabber_area", area)
	s.add_theme_stylebox_override(&"grabber_area_highlight", area)

	var dot := _dot_texture()
	s.add_theme_icon_override(&"grabber", dot)
	s.add_theme_icon_override(&"grabber_highlight", dot)
	return s


## 滑块上的琥珀圆点（16×16）。程序画一张贴图比塞 png 省事。
static func _dot_texture() -> ImageTexture:
	var n := 16
	var img := Image.create_empty(n, n, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.0, 0.0, 0.0, 0.0))
	var c := (n - 1) * 0.5
	for y in n:
		for x in n:
			var d := Vector2(x - c, y - c).length()
			if d <= 6.0:
				img.set_pixel(x, y, ACCENT)
			elif d <= 7.0:
				img.set_pixel(x, y, Color(1.0, 1.0, 1.0, 0.45))
	return ImageTexture.create_from_image(img)


## 一个图标（TextureRect / Label，取决于图标集是贴图还是字体）。
static func icon_node(icon: StringName, size := 20, ink := Color.TRANSPARENT) -> Control:
	var node := GoUi.icons().node(icon, size, ink)
	node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return node


## 车漆色板里的一格：纯色方块，选中的描一圈琥珀边。
static func swatch(color: Color, selected: bool, size := 28.0) -> Button:
	var b := Button.new()
	b.custom_minimum_size = Vector2(size, size)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.focus_mode = Control.FOCUS_ALL
	b.toggle_mode = true
	var face := StyleBoxFlat.new()
	face.bg_color = color
	face.set_corner_radius_all(4)
	face.set_content_margin_all(2)
	face.border_width_bottom = 2
	face.border_color = Color(0, 0, 0, 0.35)
	b.add_theme_stylebox_override(&"normal", face)
	var hover := face.duplicate() as StyleBoxFlat
	hover.set_border_width_all(2)
	hover.border_color = ACCENT
	b.add_theme_stylebox_override(&"hover", hover)
	var pressed := face.duplicate() as StyleBoxFlat
	pressed.set_border_width_all(3)
	pressed.border_color = ACCENT
	b.add_theme_stylebox_override(&"pressed", pressed)
	var focus := face.duplicate() as StyleBoxFlat
	focus.set_border_width_all(2)
	focus.border_color = ACCENT
	b.add_theme_stylebox_override(&"focus", focus)
	return b
