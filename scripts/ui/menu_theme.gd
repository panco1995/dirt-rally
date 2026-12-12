class_name MenuTheme
extends RefCounted
## 菜单外观的公共部分：字体、配色、按钮样式。
##
## 主菜单（GameMenu）和暂停菜单（PauseMenu）共用这一套 —— 两个菜单长得不一样
## 会很别扭，暂停菜单看上去应该是从主菜单里「长出来」的，而不是另一个游戏。
##
## **样式本体在 RaceTheme 里**（gohud 主题「赛事琥珀」+ 控件工厂），
## 这里只留两件事：
##   1. 字体 —— HUD 也用这几份（hud.gd 引的是这里的 make_font / make_num_font）
##   2. 一层转接 —— 老的调用点（car_preview / map_preview / game_menu）
##      还在用 MenuTheme.make_option_button 这些名字，不用全改一遍。
##
## 全部是静态的：这里只管样式，不持有任何状态。

## 强调色：标题、focus、正在捕获按键的格子
const ACCENT := RaceTheme.ACCENT
## 正文色
const TEXT := RaceTheme.TEXT
## 次要文字色（副标题、表头）
const TEXT_DIM := RaceTheme.TEXT_DIM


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
##
## 现在是 gohud 的「赛事琥珀」主题（见 RaceTheme）：
## 一套主题管住所有按钮、面板、滑条，换风格只要改 RaceTheme 一处。
static func build_theme() -> Theme:
	return RaceTheme.apply()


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
	var b := RaceTheme.option_button(text, width, font_size, height)
	if pad != 12:
		RaceTheme.apply_padding(b, pad)
	return b


## 音量滑条：暗色轨道 + 橙色已填充段 + 橙色圆点滑块。
##
## 默认主题的滑条是灰蓝色的，跟菜单的橙 / 黑配色不搭，
## 所以轨道和滑块都画成菜单自己的样子。
static func make_volume_slider(width: float) -> HSlider:
	return RaceTheme.slider(width)
