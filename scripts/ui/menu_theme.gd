class_name MenuTheme
extends RefCounted
## 菜单外观的公共部分：字体、配色、按钮样式。
##
## 主菜单（GameMenu）和暂停菜单（PauseMenu）共用这一套 —— 两个菜单长得不一样
## 会很别扭，暂停菜单看上去应该是从主菜单里「长出来」的，而不是另一个游戏。
##
## 全部是静态的：这里只管样式，不持有任何状态。

## 强调色：标题、focus、正在捕获按键的格子
const ACCENT := Color(1.0, 0.78, 0.22)
## 正文色
const TEXT := Color(0.94, 0.94, 0.91)
## 次要文字色（副标题、表头）
const TEXT_DIM := Color(0.62, 0.63, 0.66)


## 界面字体：中 / 日 / 英都要能显示，所以字体列表把三种文字的系统字体都列上，
## 找不到就一路退回系统默认。字重可调（普通 500 / 强调 800），可要斜体。
static func make_font(weight: int = 500, italic: bool = false) -> SystemFont:
	var f := SystemFont.new()
	f.font_names = PackedStringArray([
		"PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC",
		"Hiragino Kaku Gothic Pro", "Yu Gothic", "Meiryo",
		"Helvetica Neue", "Arial", "sans-serif"])
	f.font_weight = weight
	f.font_italic = italic
	return f


## HUD 用的斜体：**Arial 排第一**。
##
## 踩过的坑：macOS 的 **Helvetica Neue 没有斜体字形**，给 SystemFont 设
## font_italic 它也不合成倾斜 —— 字照样是直的（实测 400~900 全字重都不斜）。
## Arial 有真斜体（Italic / Bold Italic），所以斜体一律用 Arial 打头。
##
## 顺带一个好处：中文回落到 PingFang 时**会继承这个倾斜角**（合成 oblique），
## 于是中文标签也能斜过来 —— 拉丁在前、中文在后的顺序是关键，
## 把 Helvetica Neue 放前面就会把「不斜」的属性一起带过去。
static func make_hud_italic(weight: int = 500) -> SystemFont:
	var f := SystemFont.new()
	f.font_names = PackedStringArray([
		"Arial",
		"PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC",
		"Hiragino Kaku Gothic Pro", "Yu Gothic", "Meiryo", "sans-serif"])
	f.font_weight = weight
	f.font_italic = true
	return f


## 仪表盘数字用的字体：**窄体 + 斜体**（参考图那种又窄又斜的大数字）。
##
## macOS 自带 Avenir Next Condensed 和 Arial Narrow，两者都有真斜体字形；
## Windows / Linux 上没有就一路退到 Arial / sans-serif（会变宽一点，但仍是斜体）。
static func make_num_font(weight: int = 700, italic: bool = true) -> SystemFont:
	var f := SystemFont.new()
	f.font_names = PackedStringArray([
		"Avenir Next Condensed", "Arial Narrow", "Helvetica Neue Condensed",
		"Arial", "sans-serif"])
	f.font_weight = weight
	f.font_italic = italic
	return f


## 按钮 / 标签的通用主题。
static func build_theme() -> Theme:
	var t := Theme.new()
	var font := make_font()
	t.set_font("font", "Button", font)
	t.set_font("font", "Label", font)
	t.set_font_size("font_size", "Button", 26)
	t.set_font_size("font_size", "Label", 20)

	_ensure_boxes()
	t.set_stylebox("normal", "Button", _boxes["normal"])
	t.set_stylebox("hover", "Button", _boxes["hover"])
	t.set_stylebox("pressed", "Button", _boxes["pressed"])
	t.set_stylebox("disabled", "Button", _boxes["disabled"])
	t.set_stylebox("focus", "Button", _boxes["focus"])
	t.set_color("font_color", "Button", TEXT)
	t.set_color("font_hover_color", "Button", Color(1, 1, 1))
	t.set_color("font_focus_color", "Button", Color(1, 1, 1))
	t.set_color("font_disabled_color", "Button", TEXT_DIM)
	return t


## 按钮的五套样式盒（正常 / 悬停 / 按下 / 禁用 / 焦点）。
##
## 抽成静态的：紧凑档按钮（图形页的值列）直接从这里复制一份改边距，
## 颜色不用抄两遍 —— 抄两遍的话以后改颜色就只改得到一半。
static var _boxes: Dictionary = {}


static func _ensure_boxes() -> void:
	if not _boxes.is_empty():
		return
	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(1, 1, 1, 0.05)
	normal.set_content_margin_all(12)
	normal.set_corner_radius_all(4)
	normal.border_width_bottom = 2
	normal.border_color = Color(1, 1, 1, 0.10)

	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.16)
	hover.border_color = ACCENT

	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.30)
	pressed.border_color = ACCENT

	var disabled := normal.duplicate() as StyleBoxFlat
	disabled.bg_color = Color(1, 1, 1, 0.02)
	disabled.border_color = Color(1, 1, 1, 0.05)

	# focus 不画左侧竖条。
	# 早先 focus 是「左侧 4px 橙边」，而每页打开时都会自动聚焦第一项，
	# 于是每页第一项左边都杵着一根黄条，看着像列表被划了一道，非常干扰。
	# 现在 focus 只剩一层极淡的底色 + 纯白字体，所有按钮统一走这一套样式。
	var focus := StyleBoxFlat.new()
	focus.bg_color = Color(1, 1, 1, 0.08)
	focus.set_content_margin_all(12)
	focus.set_corner_radius_all(4)

	_boxes = {"normal": normal, "hover": hover, "pressed": pressed,
		"disabled": disabled, "focus": focus}


## 选项按钮的统一样式：固定宽度、整行居中、文字居中。
##
## 「按钮占满整行 + 文字靠左」看着空旷又别扭，所以这里固定宽度并居中。
## 两个菜单都走这一套，外观才不会走样。
##
## pad 是内容边距：主菜单的按钮用 12（宽松，像菜单）；
## 图形页的值列用 4（紧凑）——
## Button 的最小高度 = 内容边距 × 2 + 字体行高，
## 12px 的边距让一个 20px 字号的按钮至少 50 多 px 高，
## 八项摆下来图形页就顶出屏幕、「返回」被挤出可视区了。
static func make_option_button(text: String, width: float, font_size: int = 26,
		height: float = 52.0, pad: int = 12) -> Button:
	var b := Button.new()
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.add_theme_font_size_override("font_size", font_size)
	b.custom_minimum_size = Vector2(width, height)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	b.focus_mode = Control.FOCUS_ALL
	if pad != 12:
		_ensure_boxes()
		for sname in _boxes.keys():
			var sb := (_boxes[sname] as StyleBoxFlat).duplicate() as StyleBoxFlat
			sb.set_content_margin_all(pad)
			b.add_theme_stylebox_override(str(sname), sb)
	return b


## 音量滑条：暗色轨道 + 橙色已填充段 + 橙色圆点滑块。
##
## 默认主题的滑条是灰蓝色的，跟菜单的橙 / 黑配色不搭，
## 所以轨道和滑块都画成菜单自己的样子。
##
## 轨道厚度由 "slider" 这个 StyleBoxFlat 的内容边距决定（上下各 3 px = 6 px 粗）。
static func make_volume_slider(width: float) -> HSlider:
	var s := HSlider.new()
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
	s.add_theme_stylebox_override("slider", track)

	# 已填充的那一段（滑块左边）用强调色
	var area := track.duplicate() as StyleBoxFlat
	area.bg_color = Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.55)
	s.add_theme_stylebox_override("grabber_area", area)
	s.add_theme_stylebox_override("grabber_area_highlight", area)

	var dot := _make_dot_texture()
	s.add_theme_icon_override("grabber", dot)
	s.add_theme_icon_override("grabber_highlight", dot)
	return s


## 滑块上的橙色圆点（16×16）。
##
## 用代码画而不是找素材：就一个圆点，程序画一张贴图比塞一个 png 进来省事。
static func _make_dot_texture() -> ImageTexture:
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
