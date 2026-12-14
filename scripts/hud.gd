extends Control
class_name RaceHUD
## 全部用 _draw 绘制：速度表 / 小地图 / 圈速面板 / 名次 / 提示。

const ACCENT := Color(1.0, 0.78, 0.22)
const TEXT_COL := Color(0.96, 0.96, 0.93)
const PANEL_BG := Color(0.04, 0.05, 0.07, 0.72)
const MAX_KMH := 160.0
## 圈数面板里「标签」那一列的宽度（值从这列右边开始画）
const STAT_LABEL_W := 54.0

## ── 速度表（参考图那种圆形仪表盘）────────────────────────────
## 表盘底盘半径
const DIAL_BG_RADIUS := 122.0
## 表盘弧线半径（弧带宽 13 px）
const DIAL_RADIUS := 86.0
## 红区起点（占满程的比例）：极速 139 km/h，红区从 112 km/h 起
const DIAL_RED_FROM := 0.70
## 低速琥珀段（起步那一小段）
const DIAL_AMBER := 0.055
## 刻度：41 根（40 格），每 5 格一根主刻度
const DIAL_TICKS := 40
## GO 字显示多久 (s)
const GO_DURATION := 1.1
## ── 倒计时 / GO 的视觉 ─────────────────────────────────────
##
## 用美术素材画（`assets/ui/countdown.png`）：一张图里横排四块 —— 3 / 2 / 1 / GO!，
## 每块自带底板（数字是蓝色科技圆盘，GO! 是金色爆发），所以**不再画**以前那个
## 深色圆底 + 橙圈 + 白字。
##
## 1) **位置**：画在屏幕上方 28% 处。以前是画在正中偏上（vp.y*0.42），
##    而车正好在那个高度 —— 大数字被车压掉一半。
## 2) **源矩形是量出来的，不是四等分**：四块宽度不一样（GO! 那块宽得多），
##    相邻两块的光晕还几乎连着。左右边界取的是图里不透明像素之间的间隔；
##    上下统一用 y 310~636 这一条带 —— 四块缩放比例一致、数字的基线也齐，
##    换数字的时候不会跳。
## 3) **素材带在屏幕上的高度固定**（COUNTDOWN_SPRITE_H）：跟 HUD 其它元素一样
##    用固定像素，不跟着窗口大小变。
const COUNTDOWN_TEX := "res://assets/ui/countdown.png"
const COUNTDOWN_FRAMES := [
	Rect2(0, 310, 394, 326),      ## 3
	Rect2(394, 310, 361, 326),    ## 2
	Rect2(755, 310, 345, 326),    ## 1
	Rect2(1100, 310, 572, 326),   ## GO!
]
const COUNTDOWN_CY := 0.28          ## 中心在屏幕高度的百分之多少处
const COUNTDOWN_SPRITE_H := 230.0   ## 素材带在屏幕上的高度（px）

## ── 倒计时动画 ─────────────────────────────────────────────
##
## 3 / 2 / 1：**弹出** —— 每次换数字从 0.5 倍冲过 1.0（过冲约 12%）再落回来。
## 早先那个「一秒内从 1.0 慢慢涨到 1.12」的脉冲换掉了：那是匀速放大，
## 没有「砸下来」的感觉，跟 GO 的冲刺也对不上。
const POP_TIME := 0.26        ## 弹出动画时长（秒）
const POP_FROM := 0.5         ## 从几倍开始
const POP_OVERSHOOT := 3.0    ## 过冲力度（ease-out-back 的 c1；3.0 → 峰值约 1.25）
const POP_FADE := 0.07        ## 淡入时长（秒）
## 环形脉冲：数字出现时从底盘边缘往外扩一圈、边扩边淡的环。
## 「轻微」= 最多 0.45 不透明、线宽 4 px；两圈错开 0.3 s，第二圈更淡。
const RING_TIME := 0.75       ## 一圈扩多久（秒）
const RING_STAGGER := 0.30    ## 第二圈比第一圈晚多久（秒）
const RING_R0 := 100.0        ## 起始半径（px）≈ 素材里数字底盘在屏幕上的半径
const RING_R1 := 168.0        ## 结束半径（px）
const RING_ALPHA := 0.45
const RING_WIDTH := 4.0
const RING_COLOR := Color(0.30, 0.72, 1.0)   ## 跟素材的蓝色霓虹一致
## GO!：**白色闪光** + **冲刺**（冲进来之后继续朝镜头放大，边冲边淡出）。
const GO_FLASH_TIME := 0.18   ## 闪光时长（秒）
const GO_FLASH_ALPHA := 0.32  ## 整屏那层白的不透明度（只是「闪一下」，不能盖住画面）
const GO_PUNCH_TIME := 0.16   ## 冲进来的时长（秒）
const GO_PUNCH_FROM := 0.4    ## 从几倍开始冲
const GO_ZOOM := 0.22         ## 冲进来之后到淡出结束一共再放大多少

## ── 小地图（跟随窗口，车头朝上）────────────────────────────
## 圆形面板的直径 (px)
const MAP_PANEL := 208.0
const MAP_RADIUS := MAP_PANEL * 0.5
## 显示范围 (m)：圆的直径对应多少米
const MAP_RANGE := 150.0
## 视点中心前移多少米 (m)：车标因此落在圆心偏下，前方看得更远
const MAP_LOOK_AHEAD := 25.0
## 配色：近黑底 + 浅灰路面 + 蓝色车头箭头 + 白色 AI 点
## 底和地形底纹都是**半透明**的：小地图是叠在 3D 画面上的 HUD，
## 全不透明会像贴了一块黑板，压住左下角的视野。
const MAP_BG := Color(0.05, 0.055, 0.065, 0.55)
## 地形底纹的不透明度（跟底板叠加后整体约 65% 不透明 ≈ 35% 透明：
## (1-0.55) × (1-0.23) = 0.347）
const MAP_TERRAIN_ALPHA := 0.23
const MAP_RING := Color(0.55, 0.56, 0.60)
const MAP_ROAD_EDGE := Color(0.20, 0.21, 0.24)
const MAP_ROAD := Color(0.82, 0.84, 0.87)
## AI 车在地图上是**红点**，玩家是**绿箭头**。
##
## 小地图上一共只有三种「点」：红点 = 对手车，绿箭头 = 自己，黄线 = 下一个检查点。
## 别的都不要画 —— 装饰性的点会让玩家分不清哪个是车、哪个是门
## （以前路上那串等间距的白点就是被当成了车）。
const MAP_AI := Color(1.0, 0.27, 0.24)
const MAP_PLAYER := Color(0.30, 0.92, 0.45)
## 检查点标记：一条横跨路面的黄线
##
## 半透明：门是「指引」不是「障碍」—— 实心黄线太抢眼，
## 会盖住底下的路面和旁边的 AI 红点。
const MAP_GATE := Color(1.0, 0.85, 0.18, 0.82)
## 黄线的线宽 (px)：深色底 + 黄线叠两层才看得清
const MAP_GATE_W := 3.5

var race: RaceManager
var player: RallyCar
var minimap: Texture2D
var world_size := 320.0
var ai_cars: Array = []
## 下一个检查点的门位置。**可能不止一个**：
## 同一个门号下的物理门都标出来（分叉配对门已取消，现在每个门号只有一个门）。
var next_gate_positions: Array[Vector3] = []
## 下一个门是第几个（1 起算），小地图上标在黄圈旁边
var next_gate_number := 0
var show_next_gate := false
## 赛道几何（小地图画路要用）
var path: TrackPath = null

var _font: SystemFont
var _font_bold: SystemFont
var _font_italic: SystemFont          ## 斜体（中文标签用）
var _font_italic_bold: SystemFont     ## 斜体加粗
var _font_num: SystemFont             ## 仪表盘数字（拉丁窄斜体）
var _countdown_tex: Texture2D = null  ## 倒计时素材（3 / 2 / 1 / GO! 四连图）
var _gear_box := StyleBoxFlat.new()   ## 挡位框（圆角，预先建好别每帧 new）
var _messages: Array = []      ## [{text, time, color}]
## GO 字的剩余显示时间（0 = 不显示）。
## 它画在**倒计时数字同一个位置**，所以单独一个计时器，不进消息队列。
var _go_left := 0.0
## GO! 已经显示了多久（冲刺 / 闪光的动画时钟，show_go() 时清零）
var _go_t := 0.0
## 当前显示的倒计时数字（3 / 2 / 1；0 = 没在倒计时）。
## 换数字的那一刻把 _cd_t 清零 —— 弹出动画和环形脉冲都从那一刻起算。
var _cd_v := 0
var _cd_t := 0.0
## 每条边的世界 XZ 点（0 = 主线，其余 = 分叉），由 set_track() 填
var _map_edges: Array = []
## 小地图当前的视点状态（_process 更新，_draw 用）
var _mc := Vector2.ZERO         ## 视点中心（世界 xz）
var _myaw := 0.0                ## 地图旋转角 = 车头 yaw
var _mk := 1.0                  ## 像素 / 米
var _mpx := Vector2.ZERO        ## 面板中心（屏幕像素）
## 比赛事件音效（倒计时三声 / GO / 单圈完成 / 破纪录 / 完赛）
var _audio: SfxPool = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# 字体和菜单共用一份（MenuTheme 里列了中 / 日 / 英的系统字体）
	_font = MenuTheme.make_font(500)
	_font_bold = MenuTheme.make_font(800)
	# 斜体是参考图那种「仪表盘」排版的关键：数字和标签都往后倒一点
	_font_italic = MenuTheme.make_hud_italic(500)
	_font_italic_bold = MenuTheme.make_hud_italic(800)
	# 大数字单独一套拉丁窄斜体（界面字体的中文数字太圆润）
	_font_num = MenuTheme.make_num_font(800, true)
	_countdown_tex = load(COUNTDOWN_TEX) as Texture2D
	if _countdown_tex == null:
		# 素材没导入（.godot/imported 里没有）时会走到这儿 —— 倒计时会整个不显示，
		# 属于「静默坏掉」，所以直接报错到日志里，别让游戏悄悄少一块 UI。
		push_error("倒计时素材 %s 载不进来（先跑一次 make import）" % COUNTDOWN_TEX)
	_gear_box.bg_color = Color(0.10, 0.11, 0.13, 0.88)
	_gear_box.set_corner_radius_all(6)
	_gear_box.set_border_width_all(1)
	_gear_box.border_color = Color(1, 1, 1, 0.22)
	# 比赛事件的音效播放器池（倒计时三声 / GO / 单圈完成…）
	_audio = SfxPool.new()
	_audio.name = "SfxPool"
	add_child(_audio)


func push_message(text: String, duration: float = 2.0, color: Color = ACCENT) -> void:
	_messages.append({"text": text, "time": duration, "color": color})
	if _messages.size() > 4:
		_messages.pop_front()


## 显示「GO」：发车那一刻的字。
##
## 位置和倒计时数字**完全一致**（同一个 _draw_center 里画），
## 不走消息队列 —— 消息队列在屏幕正中偏下，跟倒计时的大数字对不齐。
func show_go() -> void:
	_go_left = GO_DURATION
	_go_t = 0.0
	if _audio != null:
		# 「充能 + 呼啸」两层叠着放：充能声配上滑，配 GO 字的冲刺动画
		_audio.play_pair(SfxPool.GO, -8.0, SfxPool.GO_WHOOSH, -13.0)


## 倒计时提示音：3、2、1 各一声，音高一路往上。
## 1 那声换成上滑音（pickup），接在 GO 的上滑声前面不突兀。
func _play_countdown(v: int) -> void:
	if _audio == null:
		return
	match v:
		3:
			_audio.play(SfxPool.COUNT_3, -14.0)
			# 开赛点火：起动机突突 0.6 s 然后稳住 —— 正好垫在倒计时底下。
			# 压得比三声「滴」低，不然会盖掉它们
			_audio.play(SfxPool.START_UP, -20.0)
		2:
			_audio.play(SfxPool.COUNT_2, -14.0)
		1:
			_audio.play(SfxPool.COUNT_1, -13.0)


## 单圈完成
func play_lap() -> void:
	if _audio != null:
		_audio.play(SfxPool.LAP, -8.0)


## 破个人纪录（跟单圈完成叠着放，所以压得低一点）
func play_best() -> void:
	if _audio != null:
		_audio.play(SfxPool.BEST, -12.0)


## 完赛
func play_finish() -> void:
	if _audio != null:
		_audio.play(SfxPool.FINISH, -6.0)
		# 发动机同时熄火（1.5 s 一路衰减下去）。压得比完赛的音低，
		# 不然那声「轰」会把完赛的提示音盖掉
		_audio.play(SfxPool.SHUT_OFF, -14.0)


## 翻车提示
func play_flip() -> void:
	if _audio != null:
		_audio.play(SfxPool.FLIP, -12.0)


## 复位提示
func play_reset() -> void:
	if _audio != null:
		_audio.play(SfxPool.RESET, -12.0)


## 清掉所有临时提示。
##
## 暂停菜单要用：提示文字画在屏幕正中偏下，而暂停菜单也居中 ——
## 不清掉的话「W 油门 · S 刹车 …」会从半透明的按钮后面透出来，两层字叠在一起。
func clear_messages() -> void:
	_messages.clear()


func _process(delta: float) -> void:
	if _go_left > 0.0:
		_go_left -= delta
		_go_t += delta
	# 倒计时数字换了就把动画时钟清零（暂停时树停住，这个时钟也跟着停）
	if race != null and race.state == RaceManager.State.COUNTDOWN:
		var v := _countdown_number()
		if v != _cd_v:
			_cd_v = v
			_cd_t = 0.0
			_play_countdown(v)
		else:
			_cd_t += delta
	else:
		_cd_v = 0
	for i in range(_messages.size() - 1, -1, -1):
		_messages[i]["time"] = float(_messages[i]["time"]) - delta
		if float(_messages[i]["time"]) <= 0.0:
			_messages.remove_at(i)
	update_map_view()
	queue_redraw()


## 装上赛道几何：小地图要把路画出来。
## 投影在每一帧都会重算，所以这里把世界坐标的 xz 提前取出来存好。
func set_track(p: TrackPath) -> void:
	path = p
	_map_edges.clear()
	if p == null:
		return
	for e in p.edge_count():
		var pts := p.edge_points(e)
		var xz := PackedVector2Array()
		xz.resize(pts.size())
		for i in pts.size():
			xz[i] = Vector2(pts[i].x, pts[i].z)
		_map_edges.append(xz)


func _draw() -> void:
	if race == null:
		return
	var vp := get_viewport_rect().size
	# GO 的白色闪光画在**所有面板之前**：它闪的是 3D 画面，不该把圈数 / 名次面板也洗白
	_draw_go_flash(vp)
	_draw_lap_panel()
	_draw_rank_panel(vp)
	_draw_checkpoint_panel(vp)
	_draw_speedometer(vp)
	_draw_minimap(vp)
	_draw_center(vp)
	_draw_messages(vp)


func _panel(rect: Rect2) -> void:
	draw_rect(rect, PANEL_BG, true)
	draw_rect(rect, Color(1, 1, 1, 0.10), false, 1.0)


## 圈数面板：左上角。参考图那种「大数字 + 分隔线 + 三行用时」的排版。
##
## 圈数写成「标签 + 大号分数」：中文是「第 1 / 2 圈」，英文是「LAP 1 / 2」。
## 标签放前面还是后面由 hud.lap_prefix / hud.lap_suffix 两个词条决定（中文要后缀，
## 英文要前缀，日文只要后缀）。
func _draw_lap_panel() -> void:
	var r := Rect2(Vector2(16, 14), Vector2(286, 146))
	_panel(r)
	var base_y := r.position.y + 48.0
	var x := r.position.x + 18.0

	# 第一行：标签 + 大号圈数
	if race.sprint:
		# 单圈（点到点）没有「第几圈」：只写标题
		draw_string(_font_italic_bold, Vector2(x, base_y), I18n.t("hud.sprint"),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 30, TEXT_COL)
	elif race.time_trial:
		# 时间赛写标题，圈数写在下面那行「最快圈」旁边 ——
		# 环形赛道时间赛仍然跑满 total_laps 圈（要刷最快圈），
		# 但「第 1 / 3 圈」这种竞速赛的说法在单人计时里是干扰。
		draw_string(_font_italic_bold, Vector2(x, base_y), I18n.t("hud.time_trial"),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 30, TEXT_COL)
	else:
		var pre := I18n.t("hud.lap_prefix")
		if pre != "":
			draw_string(_font_italic, Vector2(x, base_y), pre, HORIZONTAL_ALIGNMENT_LEFT, -1, 22,
				Color(0.84, 0.88, 0.92))
			x += _font_italic.get_string_size(pre, HORIZONTAL_ALIGNMENT_LEFT, -1, 22).x + 8.0
		var cur_s := str(mini(race.completed_laps + 1, race.total_laps))
		draw_string(_font_num, Vector2(x, base_y), cur_s, HORIZONTAL_ALIGNMENT_LEFT, -1, 54, TEXT_COL)
		x += _font_num.get_string_size(cur_s, HORIZONTAL_ALIGNMENT_LEFT, -1, 54).x + 7.0
		var rest := "/ %d" % race.total_laps
		draw_string(_font_num, Vector2(x, base_y), rest, HORIZONTAL_ALIGNMENT_LEFT, -1, 30,
			Color(0.76, 0.81, 0.88))
		x += _font_num.get_string_size(rest, HORIZONTAL_ALIGNMENT_LEFT, -1, 30).x + 8.0
		var suf := I18n.t("hud.lap_suffix")
		if suf != "":
			draw_string(_font_italic, Vector2(x, base_y), suf, HORIZONTAL_ALIGNMENT_LEFT, -1, 22,
				Color(0.84, 0.88, 0.92))

	# 分隔线
	draw_line(Vector2(r.position.x + 18.0, base_y + 12.0), Vector2(r.end.x - 18.0, base_y + 12.0),
		Color(1, 1, 1, 0.16), 1.0)

	# 用时三行
	var y := base_y + 40.0
	_draw_stat(r.position.x + 18.0, y, I18n.t("hud.lap_time"),
		RaceManager.format_time(race.lap_time if race.state == RaceManager.State.RACING else 0.0),
		17, TEXT_COL)
	y += 26.0
	_draw_stat(r.position.x + 18.0, y, I18n.t("hud.best"),
		RaceManager.format_time(race.best_lap), 17, TEXT_COL)
	y += 26.0
	_draw_stat(r.position.x + 18.0, y, I18n.t("hud.total"),
		RaceManager.format_time(race.race_time), 17, Color(0.72, 0.78, 0.86))

	# 时间赛：环形赛道仍然跑满 total_laps 圈（要刷最快圈），
	# 标题那行不写「第几圈」了，圈数补在「最快圈」这行右边。
	if race.time_trial and not race.sprint:
		var lap_txt := "%d / %d" % [mini(race.completed_laps + 1, race.total_laps), race.total_laps]
		# 右对齐要靠「起点 + 宽度」定位：文字右边缘落在 r.end.x - 18。
		# 不能先把 x 挪到右对齐后的位置再配宽度 100 —— 那样文字会画到面板外面去。
		draw_string(_font_num, Vector2(r.end.x - 118.0, y - 26.0), lap_txt,
			HORIZONTAL_ALIGNMENT_RIGHT, 100.0, 22, Color(0.72, 0.78, 0.86))


## 一行「标签 + 值」：标签在左边一列，值从列右边接着画。
##
## 各语言的标签长度差很多（中文两三个字、英文好几个字母、日文更短），
## 直接拼成一行的话三行的值会参差不齐 —— 分成两列才对得齐。
func _draw_stat(x: float, y: float, label: String, value: String, size_px: int, color: Color) -> void:
	draw_string(_font_italic, Vector2(x, y), label, HORIZONTAL_ALIGNMENT_LEFT, -1, size_px,
		Color(0.76, 0.82, 0.90))
	draw_string(_font_num, Vector2(x + STAT_LABEL_W + 12.0, y), value, HORIZONTAL_ALIGNMENT_LEFT, -1,
		size_px + 3, color)


## 检查点面板：右上角，名次面板的**下面**。
##
## 「第几个检查点 / 一共几个」放这儿，不放 3D 场景里 ——
## 3D 里挂号码牌会把画面搞得像贴了个 UI 元素，而且远处号码牌跟近处一样大，
## 几个叠在一起就是一团乱码。3D 里只留「下一个门金色发光 + 脚下光条」。
##
## 显示的是**下一个**要过的门号：跟 3D 里那个金色门、小地图上的黄圈完全对得上。
func _draw_checkpoint_panel(vp: Vector2) -> void:
	if race == null:
		return
	var w := 200.0
	var r := Rect2(Vector2(vp.x - w - 16.0, 98.0), Vector2(w, 48.0))
	_panel(r)
	var total := maxi(race.gate_count, 1)
	var nxt := clampi(race.next_gate + 1, 1, total)
	var base_y := r.position.y + 32.0
	draw_string(_font_italic, Vector2(r.position.x + 16.0, base_y), I18n.t("hud.checkpoint_label"),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color(0.80, 0.85, 0.92))
	draw_string(_font_num, Vector2(r.end.x - 116.0, base_y), "%d / %d" % [nxt, total],
		HORIZONTAL_ALIGNMENT_RIGHT, 100.0, 26, Color(1.0, 0.82, 0.30))


## 名次面板：右上角。参考图那种「大数字 + /总数 + 名次」。
##
## 时间赛没有对手（只有玩家一辆车），名次没有意义 —— 不画这个面板，
## 右上角改显示「时间赛」标题，避免留一块空白。
func _draw_rank_panel(vp: Vector2) -> void:
	if race.time_trial:
		_draw_time_trial_panel(vp)
		return
	var w := 200.0
	var r := Rect2(Vector2(vp.x - w - 16.0, 14.0), Vector2(w, 78.0))
	_panel(r)
	var base_y := r.position.y + 56.0
	var x := r.position.x + 18.0
	var rs := str(race.player_rank)
	draw_string(_font_num, Vector2(x, base_y), rs, HORIZONTAL_ALIGNMENT_LEFT, -1, 54, TEXT_COL)
	x += _font_num.get_string_size(rs, HORIZONTAL_ALIGNMENT_LEFT, -1, 54).x + 7.0
	var tot := "/%d" % race.racer_total
	draw_string(_font_num, Vector2(x, base_y), tot, HORIZONTAL_ALIGNMENT_LEFT, -1, 30,
		Color(0.76, 0.81, 0.88))
	x += _font_num.get_string_size(tot, HORIZONTAL_ALIGNMENT_LEFT, -1, 30).x + 12.0
	draw_string(_font_italic, Vector2(x, base_y), I18n.t("hud.rank"),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 20, Color(0.82, 0.87, 0.93))


## 时间赛的面板：右上角写「时间赛」+ 累计用时。
## 用时跟左侧圈数面板里的「总用时」重复是有意的 ——
## 右侧这一块在竞速赛里是名次，时间赛里用它摆当前用时，视线不用来回扫。
func _draw_time_trial_panel(vp: Vector2) -> void:
	var w := 200.0
	var r := Rect2(Vector2(vp.x - w - 16.0, 14.0), Vector2(w, 78.0))
	_panel(r)
	var x := r.position.x + 18.0
	draw_string(_font_italic_bold, Vector2(x, r.position.y + 34.0), I18n.t("hud.time_trial"),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 22, Color(0.84, 0.88, 0.92))
	var t := RaceManager.format_time(race.race_time if race.state == RaceManager.State.RACING else 0.0)
	draw_string(_font_num, Vector2(x, r.position.y + 64.0), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 30, ACCENT)


## 速度表：右下角的圆形仪表盘（参考图那种）。
##
## 盘面：近黑半透明底盘 + 一圈表盘弧（低速琥珀 / 中高速红区）+ 41 根刻度（40 格）
## + 刻度数字 + 正中的大号速度 + 细红指针 + 盘底的挡位框。
##
## 指针画在数字**之前**：数字是不透明的，把指针尾端挡住 ——
## 看着就像指针从数字后面伸出来（参考图就是这样）。
func _draw_speedometer(vp: Vector2) -> void:
	var center := Vector2(vp.x - 140.0, vp.y - 150.0)
	var r := DIAL_RADIUS
	var start_a := deg_to_rad(140.0)
	var sweep := deg_to_rad(260.0)

	var spd := 0.0
	if player != null:
		spd = player.speed
	var kmh := spd * 3.6
	var ratio := clampf(kmh / MAX_KMH, 0.0, 1.0)

	# 底盘 + 外圈细描边（底色要够暗，不然 3D 场景的栏杆和沙地透上来，刻度看不清）
	draw_circle(center, DIAL_BG_RADIUS, Color(0.04, 0.05, 0.07, 0.65))
	draw_arc(center, DIAL_BG_RADIUS - 1.0, 0.0, TAU, 72, Color(1, 1, 1, 0.12), 2.0, true)

	# 表盘弧：底色 → 低速琥珀段 → 高速红区
	draw_arc(center, r, start_a, start_a + sweep, 96, Color(1, 1, 1, 0.14), 13.0, true)
	draw_arc(center, r, start_a, start_a + sweep * DIAL_AMBER, 8,
		Color(0.88, 0.66, 0.20, 0.95), 13.0, true)
	draw_arc(center, r, start_a + sweep * DIAL_RED_FROM, start_a + sweep, 32,
		Color(0.93, 0.10, 0.12, 0.95), 13.0, true)

	# 刻度：40 格，每 5 格一根主刻度；红区上的刻度画深色（跟参考图一致）
	for i in DIAL_TICKS + 1:
		var t := float(i) / float(DIAL_TICKS)
		var a := start_a + sweep * t
		var dir := Vector2(cos(a), sin(a))
		var major := i % 5 == 0
		var col := Color(0.18, 0.03, 0.04, 0.9) if t >= DIAL_RED_FROM else Color(1, 1, 1, 0.85)
		var r1 := r + (6.0 if major else 3.0)
		draw_line(center + dir * (r - 6.0), center + dir * r1, col, 2.2 if major else 1.4, true)

	# 刻度数字（弧内侧，9 个主刻度位置）。
	# 带一圈深色描边：红区那几档正好压在红弧上，白字直接画在红底上看不清
	for i in 9:
		var t := float(i) / 8.0
		var a := start_a + sweep * t
		var dir := Vector2(cos(a), sin(a))
		var p := center + dir * (r - 15.0) - Vector2(20, -4)
		var txt := str(int(MAX_KMH * t / 10.0) * 10)
		draw_string_outline(_font_num, p, txt, HORIZONTAL_ALIGNMENT_CENTER, 40, 11, 3,
			Color(0, 0, 0, 0.75))
		draw_string(_font_num, p, txt, HORIZONTAL_ALIGNMENT_CENTER, 40, 11, Color(1, 1, 1, 0.72))

	# 指针：细红线，从盘心往外指。停在刻度数字内侧 —— 指过去正好是当前档位的数字
	var na := start_a + sweep * ratio
	var ndir := Vector2(cos(na), sin(na))
	draw_line(center, center + ndir * (r - 22.0), Color(0.95, 0.16, 0.13), 3.0, true)
	# 轴心（小圆盘）：没有它指针像一根悬空的线
	draw_circle(center, 6.0, Color(0.10, 0.11, 0.13, 0.95))
	draw_arc(center, 6.0, 0.0, TAU, 16, Color(1, 1, 1, 0.30), 1.2, true)

	# 大号速度（画在指针之后 → 指针尾端被数字挡住）
	draw_string(_font_num, center + Vector2(-60, 44), "%d" % int(round(kmh)),
		HORIZONTAL_ALIGNMENT_CENTER, 120, 46, TEXT_COL)
	draw_string(_font_italic, center + Vector2(-40, 68), "KM/H",
		HORIZONTAL_ALIGNMENT_CENTER, 80, 16, Color(0.80, 0.85, 0.92))

	# 挡位：GEVP 的真实挡位（-1 倒挡 / 0 空挡 / 1~6），
	# 跟引擎音的换挡音用的是同一个挡位，玩家听到的和看到的是同一个
	var gear_txt := "N"
	if player != null:
		var g := player.current_gear
		gear_txt = "R" if g < 0 else ("N" if g == 0 else str(g))
	var gsz := Vector2(38.0, 30.0)
	var gp := center + Vector2(0.0, 96.0)
	draw_style_box(_gear_box, Rect2(gp - gsz * 0.5, gsz))
	draw_string(_font_num, gp - Vector2(19, -11), gear_txt, HORIZONTAL_ALIGNMENT_CENTER, 38, 24, TEXT_COL)


## 世界 (x,z) → 小地图的**相对像素**（车头朝上）。
##
## 「车头朝上」= 地图跟着车头转：把世界坐标绕视点中心转 yaw，
## 让车头方向落到屏幕正上方。
##   车头方向 f = (-sin yaw, -cos yaw)（世界 xz 里，yaw=0 时车头朝 -Z）
##   绕 Y 转 yaw 之后 f → (0, -1)，正好是屏幕上方 ✓
##
## 返回值是相对**面板中心**的偏移（px），y 向下为正（跟 Godot 屏幕坐标一致）。
## 静态函数：门禁直接调它验方向对不对（tools/test_minimap.gd）。
static func map_project(p: Vector2, center: Vector2, yaw: float, k: float) -> Vector2:
	var d := p - center
	var c := cos(yaw)
	var s := sin(yaw)
	return Vector2((d.x * c - d.y * s) * k, (d.x * s + d.y * c) * k)


## 车头朝向（弧度）。车头是车模的 -Z，所以 yaw = atan2(z 轴的 x, z 轴的 z)。
func _player_yaw() -> float:
	if player == null:
		return 0.0
	var b := player.global_transform.basis
	return atan2(b.z.x, b.z.z)


## 更新小地图视点：中心 = 车往前挪 MAP_LOOK_AHEAD，旋转 = 车的 yaw，比例 = 圆的直径 / 范围。
## 公开方法（门禁要调）：投影方向错了不会报错，只会「看着别扭」。
func update_map_view() -> void:
	_myaw = _player_yaw()
	var car_xz := Vector2.ZERO
	if player != null:
		car_xz = Vector2(player.global_position.x, player.global_position.z)
	var fwd := Vector2(-sin(_myaw), -cos(_myaw))
	_mc = car_xz + fwd * MAP_LOOK_AHEAD
	_mk = MAP_PANEL / MAP_RANGE


## 小地图视点（门禁要读）
func view_center() -> Vector2:
	return _mc


func view_yaw() -> float:
	return _myaw


func view_scale() -> float:
	return _mk


func _draw_minimap(vp: Vector2) -> void:
	if minimap == null:
		return
	# 圆形面板：圆心在左下角，半径 MAP_RADIUS
	_mpx = Vector2(18.0 + MAP_RADIUS, vp.y - 18.0 - MAP_RADIUS)
	# 底：近黑（参考图就是这个调子 —— 浅灰的路 + 近黑底，路才跳得出来）
	draw_circle(_mpx, MAP_RADIUS, MAP_BG)

	# 地形底图：只画在圆里（用多边形近似圆，UV 对上贴图）
	_draw_map_terrain()

	_draw_map_roads()

	# 路上的检查点**不画**。
	#
	# 以前这里撒过一串等间距的小圆点（装饰用，让路线看着一节一节的），
	# 玩家一直把它们当成「检查点」或「对手车」——
	# 那些点的数量和位置是固定的，不会跟着比赛变，一看就不是车也不是门。
	# 现在小地图上只有：路、**下一个**检查点的黄线、红点 AI、绿箭头玩家。

	# 下一个检查点：一条横跨路面的细黄线。
	# 同一个门号下的位置都画出来（分叉配对门已取消，现在每个门号只有一个门）。
	if show_next_gate:
		for gp3 in next_gate_positions:
			var gp := _mpx + map_project(Vector2(gp3.x, gp3.z), _mc, _myaw, _mk)
			if gp.distance_to(_mpx) > MAP_RADIUS - 8.0:
				continue
			_draw_gate_marker(gp, gp3)

	# AI 车：红点（比路线节点点大一圈，凑近看也不会认错）
	for c in ai_cars:
		if c == null or not is_instance_valid(c):
			continue
		var ap := _mpx + map_project(Vector2(c.global_position.x, c.global_position.z), _mc, _myaw, _mk)
		if ap.distance_to(_mpx) <= MAP_RADIUS - 2.0:
			draw_circle(ap, 7.0, Color(0.05, 0.05, 0.06, 0.9))
			draw_circle(ap, 5.0, MAP_AI)

	# 玩家车：绿色箭头，指屏幕上方（地图是车头朝上的）
	if player != null:
		var pp := _mpx + map_project(Vector2(player.global_position.x, player.global_position.z), _mc, _myaw, _mk)
		_draw_player_arrow(pp)

	# 圆环描边
	draw_arc(_mpx, MAP_RADIUS - 1.5, 0.0, TAU, 64, MAP_RING, 3.0, true)
	_draw_north()


## 地形底图：一个多边形近似圆，贴图按 UV 铺进去。
##
## 为什么不用 draw_set_transform：它跟当前 transform **相乘**，不是赋值 ——
## 「先设变换、再设回单位变换」根本重置不掉，transform 会一帧帧累加，
## 结果地形底图被画到错位的地方（一个会跟着地图旋转的黑圆），
## 而且残留的 transform 还会污染同一帧后面的绘制。
## 所以这里一律自己算屏幕坐标，不碰 canvas transform。
##
## 为什么不用 draw_texture_rect：那是方的，会糊到 3D 画面上。
## 为什么不用圆形遮罩材质：多边形顶点带 UV，Godot 自己三角化，
## 圆外的部分直接不画 —— 最省事，也不会漏。
func _draw_map_terrain() -> void:
	var half := world_size * 0.5
	var r_m := MAP_RANGE * 0.5          ## 圆半径换算成米
	var pts := PackedVector2Array()
	var uvs := PackedVector2Array()
	var cols := PackedColorArray()
	var seg := 48
	for i in seg:
		var a := TAU * float(i) / float(seg)
		var w := _mc + Vector2(cos(a), sin(a)) * r_m     ## 世界坐标
		pts.append(_mpx + map_project(w, _mc, _myaw, _mk))   ## 屏幕坐标
		uvs.append(Vector2((w.x + half) / world_size, (w.y + half) / world_size))
		cols.append(Color(1, 1, 1, MAP_TERRAIN_ALPHA))
	draw_polygon(pts, cols, uvs, minimap)


## 小地图的绘制顺序：**先所有边的深色路肩，再所有边的浅色路面**。
##
## 为什么不能一条边一层地画（分叉的路肩 + 路面，再主线的路肩 + 路面）：
## 两条路在岔口是**重叠**的，而路肩（11 px）比路面（8 px）宽一圈。
## 按边画的话，后画的那层路肩会**盖在前一条的浅色路面上**，
## 在分叉路口切出一条深色细线横穿道路 —— 玩家看着就像「前面被什么东西拦住了」。
## 拆成两遍之后：深色路肩全部先画，浅色路面全部后画，
## 谁的路面接头都会被对方的路面盖住，路口自然融成 Y 形，路上没有多余的线。
##
## 返回 [{edge, wide}, ...]：edge = 0 是主线，其余是分叉；wide = 路肩 / 路面。
## 静态函数：门禁直接查这个顺序（tools/test_minimap.gd），
## 免得以后有人「顺手改回一条边一层」而没人发现。
static func map_draw_order(edge_count: int) -> Array:
	var out: Array = []
	for e in range(edge_count - 1, 0, -1):
		out.append({"edge": e, "wide": true})
	out.append({"edge": 0, "wide": true})
	for e in range(edge_count - 1, 0, -1):
		out.append({"edge": e, "wide": false})
	out.append({"edge": 0, "wide": false})
	return out


## 把赛道画出来：主线 + 分叉，矢量折线 —— 缩放多少都是清晰的，
## 贴图再高分辨率也就是一堆像素块。绘制顺序见 map_draw_order()。
##
## 圆内的部分**连成折线一次画完**：逐段 draw_line 的话，每段抗锯齿的边缘
## 互相叠加，路面上会出现一层「条纹」。只有跨出圆边界的那几段才单独裁剪画。
func _draw_map_roads() -> void:
	if _map_edges.is_empty():
		return
	for item in map_draw_order(_map_edges.size()):
		_draw_road_edge(int(item["edge"]), bool(item["wide"]))


## 检查点标记：一条横跨路面的细黄线（深色底 + 黄线叠两层）。
##
## 为什么从菱形改成横线：菱形钉在门**点的位置**上，但玩家在地图上
## 对不出「这个点在哪一段路上」—— 尤其弯道里，菱形看着就是路边一个标记。
## 一条横跨路面的线直接说「从这儿过去」，跟真实赛道上检查点门的样子也对得上。
##
## 横跨方向要靠赛道切线算：门的位置转 90° 就是横跨方向。
func _draw_gate_marker(p: Vector2, world_pos: Vector3) -> void:
	var dir := _gate_cross_dir(world_pos)
	if dir == Vector2.ZERO:
		# 找不到赛道切线（门还没摆好）：退回画一个小点，别整段门消失
		draw_circle(p, 3.0, MAP_GATE)
		return
	var c := Vector2(world_pos.x, world_pos.z)
	# 门横跨整个路面：宽度跟着**当地**的路面半宽走
	# （外置赛道的路宽逐点变，恒定 4 m 会让门在宽路段上短一截）。
	var half := 4.0 + 1.4
	if path != null:
		half = path.half_width_at_pos(world_pos.x, world_pos.z) + 1.4
	# 两个端点分别投影 —— 投影是旋转 + 等比缩放，垂直关系保持不变
	var a := _mpx + map_project(c + dir * half, _mc, _myaw, _mk)
	var b := _mpx + map_project(c - dir * half, _mc, _myaw, _mk)
	draw_line(a, b, Color(0.08, 0.07, 0.04, 0.55), MAP_GATE_W + 2.5, true)
	draw_line(a, b, MAP_GATE, MAP_GATE_W, true)


## 门在路面上的横跨方向（世界 XZ 平面，已归一化）。
##
## 找门在赛道上最近的那个采样点，取那里的切线，转 90° 就是横跨方向。
## 找不到就返回零向量（调用方退回画点）。
func _gate_cross_dir(gp: Vector3) -> Vector2:
	if path == null:
		return Vector2.ZERO
	path.nearest(gp.x, gp.z)
	if path.last_index < 0:
		return Vector2.ZERO
	var tan_v := path.tangent_at_edge(path.last_edge, path.last_local)
	var d := Vector2(-tan_v.z, tan_v.x)
	if d.length_squared() < 0.0001:
		return Vector2.ZERO
	return d.normalized()


## 画一条边（0 = 主线，其余 = 分叉）。
## wide = true 画深色路肩（宽 11 px），false 画浅色路面（宽 8 px）。
func _draw_road_edge(e: int, wide: bool) -> void:
	var pts: PackedVector2Array = _map_edges[e]
	var margin := MAP_RADIUS - 7.0      ## 留出路宽，别让路面挂到圆外
	var col := MAP_ROAD_EDGE if wide else MAP_ROAD
	var w := 11.0 if wide else 8.0
	var run := PackedVector2Array()
	for i in range(1, pts.size()):
		var p0 := _mpx + map_project(pts[i - 1], _mc, _myaw, _mk)
		var p1 := _mpx + map_project(pts[i], _mc, _myaw, _mk)
		if p0.distance_to(_mpx) <= margin and p1.distance_to(_mpx) <= margin:
			if run.is_empty():
				run.append(p0)
			run.append(p1)
			continue
		_draw_road_run(run, col, w)
		run.clear()
		# 跨出圆边界的那一段：裁到圆里单独画
		var seg := clip_to_circle(p0, p1, _mpx, MAP_RADIUS - 2.0)
		if seg.size() == 2:
			draw_line(seg[0], seg[1], col, w, true)
	_draw_road_run(run, col, w)


## 画一段路：一根折线（颜色 / 宽度由调用方给 —— 路肩是深色 11 px，路面是浅色 8 px）
func _draw_road_run(run: PackedVector2Array, col: Color, w: float) -> void:
	if run.size() < 2:
		return
	draw_polyline(run, col, w, true)


## 线段裁到圆里：返回裁后的两个端点，整段在圆外返回空数组。
## 解直线与圆的交点，再跟线段的参数区间 [0,1] 求交。
static func clip_to_circle(a: Vector2, b: Vector2, c: Vector2, r: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var d := b - a
	var f := a - c
	var A := d.dot(d)
	if A < 0.000001:
		return out
	var B := 2.0 * f.dot(d)
	var C := f.dot(f) - r * r
	var disc := B * B - 4.0 * A * C
	if disc <= 0.0:
		return out
	var sq := sqrt(disc)
	var t1 := (-B - sq) / (2.0 * A)
	var t2 := (-B + sq) / (2.0 * A)
	if t2 < 0.0 or t1 > 1.0:
		return out
	t1 = maxf(t1, 0.0)
	t2 = minf(t2, 1.0)
	out.append(a + d * t1)
	out.append(a + d * t2)
	return out


## 玩家车的箭头：绿色箭簇 + 白描边（指屏幕上方 = 车头方向）
func _draw_player_arrow(p: Vector2) -> void:
	var tri := PackedVector2Array([
		p + Vector2(0.0, -12.0),     ## 箭头尖
		p + Vector2(8.5, 6.0),
		p + Vector2(0.0, 2.0),       ## 中间的凹口
		p + Vector2(-8.5, 6.0),
	])
	draw_colored_polygon(tri, MAP_PLAYER)
	var outline := PackedVector2Array([tri[0], tri[1], tri[2], tri[3], tri[0]])
	draw_polyline(outline, Color(1, 1, 1, 0.92), 1.8, true)


## 北向徽章：地图跟着车头转，所以「北」在圆边上滑动，
## 转向时能看出地图转了多少度。
func _draw_north() -> void:
	var d := Vector2(sin(_myaw), -cos(_myaw))
	var p := _mpx + d * (MAP_RADIUS - 12.0)
	draw_circle(p, 11.0, Color(0.09, 0.09, 0.11))
	draw_arc(p, 11.0, 0.0, TAU, 20, MAP_RING, 1.5, true)
	draw_string(_font, p - Vector2(8, 6), "N", HORIZONTAL_ALIGNMENT_CENTER, 16, 13,
		Color(1, 1, 1, 0.92))


## 当前该显示的倒计时数字（3 / 2 / 1）
func _countdown_number() -> int:
	return clampi(int(ceil(max(race.countdown_value, 0.0))), 1, 3)


## 倒计时（和 GO）的中心位置 —— 屏幕上方，避开车。
func _countdown_center(vp: Vector2) -> Vector2:
	return Vector2(vp.x * 0.5, vp.y * COUNTDOWN_CY + 60.0)


## ease-out-back：0 → 1，中途冲过 1 再落回来（弹出 / 冲进来的「弹」就靠它）。
##
## c1 越大冲得越过头：1.70158 是 CSS 那套的默认值（过冲约 10%），
## 这里用 3.0（过冲 25%），因为是从 0.5 倍起跳 —— 折算到实际缩放上峰值约 1.12。
static func _ease_out_back(u: float, c1: float) -> float:
	var c3 := c1 + 1.0
	return 1.0 + c3 * pow(u - 1.0, 3.0) + c1 * pow(u - 1.0, 2.0)


## 画素材里的一块（frame：0 = 3、1 = 2、2 = 1、3 = GO!）。
##
## scale：整块绕中心缩放；alpha：整块透明度。
func _draw_countdown_sprite(vp: Vector2, frame: int, scale: float, alpha: float) -> void:
	if _countdown_tex == null:
		return
	var src: Rect2 = COUNTDOWN_FRAMES[clampi(frame, 0, COUNTDOWN_FRAMES.size() - 1)]
	var k := COUNTDOWN_SPRITE_H / src.size.y * scale
	var dst_size := src.size * k
	draw_texture_rect_region(_countdown_tex,
		Rect2(_countdown_center(vp) - dst_size * 0.5, dst_size), src, Color(1, 1, 1, alpha))


## 环形脉冲：两圈错开的环，从数字底盘的边缘往外扩，边扩边淡。
##
## 画在数字**下面**（先画环再画数字），环从底盘外沿起跳，所以不会盖住数字。
## t 是这个数字已经显示了多久 —— 换数字时清零，环跟着重新扩。
func _draw_ring_pulse(vp: Vector2, t: float) -> void:
	var c := _countdown_center(vp)
	for k in 2:
		var tt := t - float(k) * RING_STAGGER
		if tt < 0.0 or tt > RING_TIME:
			continue
		var u := tt / RING_TIME
		var e := 1.0 - pow(1.0 - u, 3.0)      ## 先快后慢
		var col := RING_COLOR
		col.a = RING_ALPHA * (1.0 - u) * (1.0 if k == 0 else 0.55)
		draw_arc(c, lerpf(RING_R0, RING_R1, e), 0.0, TAU, 72, col,
			RING_WIDTH * (1.0 - 0.5 * u), true)


## GO 的白色闪光：整屏一层很淡的白 + 数字背后一团柔光，0.18 秒内衰减掉。
##
## 柔光是几个同心圆叠出来的（越靠里越亮）—— 一次 draw_circle 画出来的是硬边圆，
## 看着像贴了个白盘子，不像光。
func _draw_go_flash(vp: Vector2) -> void:
	if _go_left <= 0.0 or _go_t >= GO_FLASH_TIME:
		return
	var f := 1.0 - _go_t / GO_FLASH_TIME
	draw_rect(Rect2(Vector2.ZERO, vp), Color(1, 1, 1, GO_FLASH_ALPHA * f * f))
	var c := _countdown_center(vp)
	for i in 5:
		var r := lerpf(RING_R1 * 1.15, RING_R0 * 0.45, float(i) / 4.0)
		draw_circle(c, r, Color(1, 1, 1, 0.14 * f))


func _draw_center(vp: Vector2) -> void:
	if race.state == RaceManager.State.COUNTDOWN:
		# 倒计时 3 → 2 → 1，素材里是第 0 / 1 / 2 块
		var v := _countdown_number()
		_draw_ring_pulse(vp, _cd_t)
		var scale := lerpf(POP_FROM, 1.0, _ease_out_back(clampf(_cd_t / POP_TIME, 0.0, 1.0), POP_OVERSHOOT))
		var alpha := clampf(_cd_t / POP_FADE, 0.0, 1.0)
		_draw_countdown_sprite(vp, 3 - v, scale, alpha)
		return
	# GO!：跟倒计时数字同一个位置
	if _go_left <= 0.0:
		return
	# 冲刺：先冲进来（带过冲），再继续朝镜头放大，同时淡出
	var scale := 1.0
	if _go_t < GO_PUNCH_TIME:
		scale = lerpf(GO_PUNCH_FROM, 1.0, _ease_out_back(_go_t / GO_PUNCH_TIME, POP_OVERSHOOT))
	else:
		scale = 1.0 + GO_ZOOM * clampf((_go_t - GO_PUNCH_TIME) / (GO_DURATION - GO_PUNCH_TIME), 0.0, 1.0)
	var u := 1.0 - _go_left / GO_DURATION
	var alpha := clampf(1.0 - u * u, 0.0, 1.0)
	_draw_countdown_sprite(vp, 3, scale, alpha)


func _draw_messages(vp: Vector2) -> void:
	var y := vp.y * 0.66
	for i in _messages.size():
		var m: Dictionary = _messages[i]
		var alpha := clampf(float(m["time"]) / 0.6, 0.0, 1.0)
		var col: Color = m["color"]
		col.a = alpha
		draw_string(_font_bold, Vector2(vp.x * 0.5 - 300.0, y), String(m["text"]), HORIZONTAL_ALIGNMENT_CENTER, 600, 26, col)
		y += 40.0
