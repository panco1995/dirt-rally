class_name TrackPath
extends RefCounted
## 赛道：主线（闭合环 / 单圈开放）+ 分叉 + 跳板，全部代码生成。
##
## 平面走向是**蛇形折返**：几条平行腿横穿盆地，腿与腿之间用发卡弯掉头，
## 腿上再叠加随机波长 / 振幅 / 相位的 S 弯；闭合环另外有一条沿盆地边缘绕回来的
## 「归航道」（几段中速弯）。腿数、腿间距、发卡半径、S 弯、归航道拐角半径都带随机，
## 所以每张图的弯道组合都不一样。
##
## 弯道半径是**构造出来的**：发卡弯 = 两段 90° 圆弧，归航道拐角 = 圆角，
## S 弯 = 正弦叠加后按最小半径自动收窄 —— 不像「控制点 + 样条」那样要靠事后平滑
## 去凑最小半径，也就不会再出现「最紧弯只有十几米」的图。
##
## 纵断面跟随地形，再用竖曲线把坡度压到上限内（见 _shape_profile）。
##
## 数据模型：
##   * 主线   = 一条边（闭合环时首尾相接；单圈时是一条开放折线，起点到终点）
##   * 分叉   = 从主线 from_idx 岔出、到 to_idx 并回的另一条边（Edge）
##   * 跳板   = 立在某条边上的楔形坡道（独立道具，不烘进高度场；路面在它下面被整平）
## 「最近点 / 投影 / 路面高度」这些查询同时覆盖主线和所有分叉。
## AI 不直接用这张图：它拿的是 `build_route()` 摊平后的**一条具体路线**（TrackRoute），
## 所以寻线代码完全不用知道分叉的存在。

enum Layout { LOOP, SPRINT }

## 目标采样间距（米）。沿用旧版「420 点 / 564 m」的间距：赛道变长后采样点总数跟着涨，
## 而所有以「采样点数」为单位的既有参数（AI 前视、护栏间距、剖面窗口）含义不变。
const SAMPLE_SPACING := 1.34

## 不相邻路段中心线的最小间距（米）：两条路各带 4 m 路面 + 6 m 护栏，中间还要留自然地形
const MIN_SEP := 32.0
## 间距检查的采样步长（米）：8 m 弦在 R=20 m 圆弧上的矢高只有 0.4 m
const SEP_STEP := 8.0
## 按 SEP_STEP 采样量出来的距离要守的阈值：采样点之间最多漏 4 m，所以比 MIN_SEP 多留 3 m
const SEP_CHECK := 35.0
## 弧长相距小于这个值的两个点不算「不相邻」（发卡弯自己的两条腿弧长很近）
const SEP_ARC := 100.0
## 剖面法量出来的半径下限：比构造值略低，Hermite 圆角段的曲率是连续变化的
const MIN_PROFILE_RADIUS := 17.5
## 起终点附近的「保护区」（采样点）：不分叉、不放跳板
const START_ZONE := 70
const MAX_ATTEMPTS := 60

## ── 蛇形折返 ──
## 发卡弯的构造半径下限（米）：两段 90° 圆弧里较小的那段
const HAIRPIN_MIN_R := 20.5
## 腿上 S 弯的半径下限（米）：振幅随机抽，抽到太急的组合就整体收窄
const LEG_MIN_R := 22.0
## 相邻两条腿的间距范围（米）：发卡弯半径 = 间距的一半
const GAP_MIN := 46.0
const GAP_MAX := 72.0
## 相邻两条腿的长度最多差多少（米）：差得越多，发卡弯两段圆弧的半径越不对称
const LEG_SKEW_MAX := 9.0
## 腿的半长低于这个值就不采用（太短的腿摆不下 S 弯，也放不了跳板）
const LEG_MIN_HALF := 34.0
## 腿上 S 弯振幅上限 = (最小相邻间距 - 这个值) / 2：
## 相邻两条腿的波形可能反相，最坏情况会互相靠近 2A
const LEG_AMP_SEP := 36.0
## 归航道（闭合环绕回起点的那一段）与蛇形主体的最小间距（米）
const RETURN_SEP := 57.0
## 归航道每段折线对应的圆心角（度）：越小拐角越多、越像一条蜿蜒的环山道
const RETURN_SEG_DEG := 36.0
## 归航道离盆地边缘至少多少米
const BASIN_MARGIN := 6.0

## 跳板：楔形坡道。长度 / 高度 / 宽度是道具网格的尺寸
##
## 坡度 = 高度 / 长度 = 14%（8.0°）。
##
## 为什么从 22% 降到 14%：纵断面改成「路线自己造」之后，路面是**平滑**的，
## 没有旧模型（纵断面 = 地形采样）那种「坡顶后面突然翘一下」的折角。
## 折角会把落点往前拉近几十米 —— 旧模型里最理想的一处是 61.3 m。
## 平滑剖面上坡道越陡飞得越远：22% 的坡道在平路上要飞 77 m，
## 落点那 60 多米还得「不偏出路面 3 m」——
## 沙漠图能放跳板的那段是 R≈620 m 的大半径缓弯，偏出去 4.4 m，不合格。
## 实测（直道候选点，四张菜单图）：22% 的坡道分别有 0 / 24 / 4 / 2 个合格点，
## 沙漠图**一个都没有**；坡道压到 14% 之后飞行距离回到 50~68 m，
## 沙漠图重新有 3 个合格点。
##
## 代价：跳板矮了 0.8 m、起飞角小了 4.4°、滞空从约 2.0 s 变成约 1.5 s。
const JUMP_LENGTH := 10.0
const JUMP_HEIGHT := 1.4
const JUMP_WIDTH := 7.0
## 跳板前面要留的直道（米）：车要摆正了再上坡
const JUMP_APPROACH := 20.0
## 引道 + 坡道本身的半径下限（米）：车要摆正了冲上去，几乎不能有弯
const JUMP_STRAIGHT_R := 250.0
## 起飞速度（m/s）：按玩家极速估（car.gd 的 top_speed = 38.5），留一点余量
const JUMP_FLIGHT_SPEED := 40.0
## 落点距离下限 / 上限（米）：太短等于没跳，太长会飞出赛道
const JUMP_FLIGHT_MIN := 20.0
## 落点距离上限（米）。
##
## 60 → 70 的原因：纵断面改成「路线自己造」之后，路面是**平滑**的，
## 没有旧模型（纵断面 = 地形采样）那种「坡顶后面突然翘一下」的折角，
## 而折角会把落点往前拉近几十米 —— 旧模型里最理想的一处是 61.3 m。
## 平滑剖面上按 40 m/s、14% 坡道算，飞行距离落在 47~68 m（中位约 57 m），
## 60 m 的上限会把沙漠图那一段（唯一还能放的地方）判废。
const JUMP_FLIGHT_MAX := 70.0
## 落地区允许偏离起跳方向的最大距离（米）：路面平直区半宽 4 m，留 1 m 余量
const JUMP_LANDING_DEV := 3.0
## 重力加速度（m/s²）：项目没有改 Godot 默认的 default_gravity
const GRAVITY := 9.8
## 两个跳板之间至少隔多远（米）
const JUMP_MIN_GAP := 150.0
## 两个跳板之间的硬性最小间距（米，按坡顶到坡顶算）：
## 玩家 40 m/s 从 14% 的坡道上飞出去，落点在 20~70 m 之间（落地段是上坡就短、
## 是下坡就长 —— 弹道仿真按真实纵断面算，不是常数），
## 落地必须在下一个坡道**之前**，所以要 ≥ 飞行距离 + 坡道长度 + 一段重新摆正的距离
const JUMP_HARD_GAP := 105.0

## 分叉
const FORK_MIN_DEV := 16.0      ## 分叉中段离主线至少多远（米），否则只是「路变宽了」
## 分叉最多替掉主线多长一段（米）。再长就不是「岔路」而是「另一条路」了：
## 实测替掉 160 m 主线的分叉能省 4 秒以上，稳赚不赔，主线那一段就没人走了；
## 压在 120 m（发卡弯 + 两头各十几米直道）时只省 1~2 秒，但弯更急，才算是有取舍。
const FORK_MAX_SPAN := 120.0
## 分叉最紧弯的半径下限（米）。比主线的发卡弯（HAIRPIN_MIN_R）松一点：
## 分叉本来就是「更短但更急」的近道，腿间距 46~50 m 的发卡弯也要能切。
const FORK_MIN_RADIUS := 18.5
const FORK_MAX_DEV := 46.0      ## 分叉中段离主线最多多远（米）：超过就不是「岔路」而是另一条路了
const FORK_SHRINK := 4.0        ## 分叉的发卡弯比主线收紧多少米：更短但更急
## 判定「离主线多近」时，主线上哪一段不算（岔口 / 并口处两条路本来就贴在一起）
const FORK_EXEMPT := 40

const DEFAULT_MAX_GRADE := 0.14  ## 赛道最大纵坡（14%）

## 纵断面的默认波形（沿里程的正弦叠加）
##
## count = 一圈里走几个波（**闭合环必须是整数**，否则首尾接不上，y(0) != y(n)）
## amp   = 振幅（米）
##
## 为什么自己造而不是从地形采样：路线是**第一位**的，地形是跟着路线长的。
## 从地形采样等于「地形决定路怎么爬」—— 路线就离不开噪声地形，
## 手绘路线、换地图都得迁就那片噪声。
const DEFAULT_ELEVATION_WAVES := [
	{"count": 2, "amp": 8.0},
	{"count": 3, "amp": 4.5},
	{"count": 5, "amp": 2.0},
]

## 分叉口两条路的路面高度混合范围（米）：第二条路的中心线在这个距离内才参与混合。
## 比路面过渡带（WorldGen.ROAD_FEATHER = 11 m，从路面边缘往外算）宽一点：
## 两条路之间那个岛要摊开高差。
## 不能超过 32 m —— 另一条边的搜索只看 5×5 个哈希格（每格 16 m）。
const ROAD_BLEND_RANGE := 20.0
## 分叉两端「贴着主线走」的半径（米）：离主线这么近的分叉点，高度跟着主线走。
## 12 m 之外两条路的路面已经不重叠（路面半宽 4 m），再往外就是过渡带。
const JUNCTION_R := 12.0
## 岔口混合的过渡带半宽（米）：两条路中心线的距离差达到这个值就完全是其中一条路的高度。
## 换算成横坡：过渡带总宽就是 ROAD_BLEND_HALF（距离差每走 1 m 变 2 m），
## 两条路相差 1.85 m 时过渡带中段最陡约 1.85 / 18 × 1.5 = 15%。
## 再宽就会把路面的平直区也带歪（实测 18 m 时路面横坡 2.6%，可以接受）。
const ROAD_BLEND_HALF := 18.0
const PROFILE_LOOK_M := 18.0     ## 半径估计的基线弧长（米）
const PROFILE_SMOOTH := 5        ## 半径剖面平滑窗口半径（采样点）

## ── 路面：全线一条普通公路 ──
##
## 以前是「高速段柏油、弯道与越野支线留土路」，判据是弯道半径。
## 现在路面**全线统一成柏油**，那套权重表删掉了 ——
## 一条路一会儿柏油一会儿土，看起来像两截路拼的。
##
## 现在只分两种：路面上（柏油）和路面外（野地 / 路肩）。
## 视觉（路面着色器）和物理（轮胎摩擦）读的是同一条边界，见 surface_weight_at。
##
## 路面平直区半宽（米）：路面之外（4~7 m 的路肩）算野地，抓地按土路算。
## ⚠️ 必须跟 RoadMesh.HALF_WIDTH / WorldGen.ROAD_HALF_WIDTH 一致（都是 4.0），
##    门禁 test_surface_grip 会核对这三者相等。
const ROAD_HALF_WIDTH := 4.0

## ── 靠右行驶 ──
##
## 路面中线是**分道线**（黄色实线），车全走它右边那条车道。
## 路面半宽 4 m → 一条车道 4 m → 车道中心在中线右侧 2 m。
const RIGHT_LANE_OFFSET := 2.0


## 一条边（分叉用；主线的数据直接放在 TrackPath 的成员上）
class Edge:
	var points := PackedVector3Array()
	var radius := PackedFloat32Array()
	var grade := PackedFloat32Array()
	var from_idx := -1     ## 岔出点（主线采样点）
	var to_idx := -1       ## 并回点（主线采样点）
	var length := 0.0


var layout: int = Layout.LOOP
var closed := true
var points := PackedVector3Array()          ## 主线等距采样点
var sample_count := 0
var total_length := 0.0
var radius_profile := PackedFloat32Array()  ## 主线每个采样点的局部弯道半径（米）
var grade_profile := PackedFloat32Array()   ## 主线每个采样点的纵向坡度（dy/ds）
## 主线每个采样点的**路面半宽**（米）。
##
## 空 = 全线恒定 ROAD_HALF_WIDTH（程序化合成的赛道就是这样）。
## 非空 = 逐点变化 —— 外置赛道（NFS5）给的真实路宽就是这种：
##   高速 4 车道 24 m 宽，市区 2 车道 12 m 宽，一路变过来。
##
## 路面网格的横向顶点表按它缩放，着色器拿它判柏油 / 路肩的分界，
## 护栏也按它往外摆 —— 三者必须看同一个数，否则护栏会戳进路面里。
var half_width_profile := PackedFloat32Array()
## 测试钩子：把路面权重整体强制成某个值（1 = 全柏油，0 = 全野地）。
## -1 = 按实际位置算（正常运行永远是 -1）。
##
## 为什么需要它：门禁要测的是「同样的转向，柏油摩擦的极限比野地高」。
## 而这条 8 m 宽的赛道上做不了持续饱和的转弯 ——
## 满舵时车 0.5 秒就开出路肩（实测第 24 帧权重就掉到 0.5），
## 之后测到的其实是野地。旧门禁靠直接改写权重表实现这件事，
## 权重表没了就留一个明确的开关（只给 tools/test_surface_grip.gd 用）。
var surface_force := -1.0
var branches: Array[Edge] = []
## 跳板：{edge, start, lip, length}。edge 0 = 主线，k+1 = 第 k 条分叉
var jumps: Array[Dictionary] = []
var start_index := 0       ## 发车格（玩家车）在主线上的采样点
var line_index := 0        ## 起跑线（0 号检查点）在主线上的采样点
var attempts := 0          ## 平面走向试了几次才成功（诊断用）

## 最近点查询结果（避免每次返回 Dictionary 造成大量分配）
var last_dist := 1e9
var last_point := Vector3.ZERO
## 最近点换算成的主线索引：分叉上的点按「岔出点→并回点」线性映射，
## 这样名次 / 进度 / 复位这些只认主线索引的代码在分叉上也是对的。
var last_index := -1
var last_edge := 0         ## 0 = 主线，k+1 = 第 k 条分叉
var last_local := -1       ## 在那条边上的下标

## 折线精确投影的结果（project() 填写）
var last_lateral := 0.0    ## 到路中心线的横向偏移（米，带符号）
var last_arc := 0.0        ## 沿主线的里程（米，分叉按映射折算）
var last_seg := 0          ## 投影落在哪一段折线上
var last_seg_f := 0.0      ## 投影在段内的比例 [0,1]
var last_flat_y := 0.0     ## 投影点的路面高度
var last_proj_dist := 0.0  ## 投影点到路中心线的距离（米）

var _cell := 16.0
var _seed_cell := 8.0   ## 兜底搜索的起点缓存粒度
var _grid := {}
var _cell_seed := {}    ## Vector2i -> int（每个格子的最近采样点，作精修起点）
var _search_best := 1e9
var _search_best_i := -1
var _qx := 0.0          ## 最近点查询的 x（供 project() 做精确投影）
var _qz := 0.0          ## 最近点查询的 z
## 所有边的采样点拼成一条（主线在前，分叉依次在后），空间哈希按下标存
var _all := PackedVector3Array()
var _all_edge := PackedInt32Array()
var _all_local := PackedInt32Array()
var _all_main := PackedFloat32Array()
var _near_cache := {}
var _near_cache_wide := {}   ## 5×5 邻域缓存（岔口混合要查 20 m 以内的另一条边）
## 平面走向缓存：菜单预览和正式生成走同一份，结果必然一致
static var _plan_cache := {}


# ================================================================ 公共入口

## 地图配置里跟赛道有关的字段（缺省值 = 一条普通的闭合环）
static func spec_of(m: Dictionary) -> Dictionary:
	return {
		"seed": int(m.get("seed", 20260901)),
		"layout": str(m.get("layout", "loop")),
		"style": str(m.get("style", "serpentine")),
		"basin": float(m.get("basin", 100.0)),
		"length": float(m.get("length", 900.0)),
		"jumps": int(m.get("jumps", 2)),
		"forks": int(m.get("forks", 2)),
		"max_grade": float(m.get("max_grade", DEFAULT_MAX_GRADE)),
		"elevation_waves": m.get("elevation_waves", []),
		"external_route": str(m.get("external_route", "")),
	}


## 只生成**平面走向**（x,z 折线 + 长度 + 分叉），不含高度。
##
## 菜单里的地图预览只要路线形状；高度那一段（取地形 + 削坡迭代）要上百毫秒，
## 而路线形状只跟 seed 和几何参数有关 —— 所以预览和正式生成共用这一份结果，
## 不会出现「预览画的和实际跑的不是一个赛道」。
##
## 返回 {"points", "length", "closed", "branches": Array[PackedVector3Array],
##       "branch_from": PackedInt32Array, "branch_to": PackedInt32Array, "attempts"}
static func outline_for(spec: Dictionary) -> Dictionary:
	# 外置路线：走向就是文件里那条，预览跟正式生成必须逐点一致
	# （test_previews 会逐点比这两条，见 _external_outline）
	if not str(spec.get("external_route", "")).is_empty():
		return _external_outline(spec)
	var plan := _plan(spec)
	var out := PackedVector3Array()
	var m2: PackedVector2Array = plan["main"]
	out.resize(m2.size())
	for i in m2.size():
		out[i] = Vector3(m2[i].x, 0.0, m2[i].y)
	var bl: Array = []
	var froms := PackedInt32Array()
	var tos := PackedInt32Array()
	for f: Dictionary in plan["forks"]:
		var b2: PackedVector2Array = f["pts"]
		var b3 := PackedVector3Array()
		b3.resize(b2.size())
		for i in b2.size():
			b3[i] = Vector3(b2[i].x, 0.0, b2[i].y)
		bl.append(b3)
		froms.append(int(f["from"]))
		tos.append(int(f["to"]))
	return {
		"points": out, "length": float(plan["length"]), "closed": bool(plan["closed"]),
		"branches": bl, "branch_from": froms, "branch_to": tos, "attempts": int(plan["attempts"]),
	}


## 读外置路线文件并做等距重采样。
##
## 单独拆出来是因为**菜单预览（outline_for）和正式生成（generate）必须用同一份**：
## 预览画的是路线形状，正式跑的是同一条路 —— 两者不一致的话，
## 玩家在菜单里看到的弯道就不是他等下要开的那条。
##
## 返回 {"points": PackedVector3Array（重采样后，带真实高程）, "closed": bool}；
## 读不了返回空字典。
static func _external_loaded(spec: Dictionary) -> Dictionary:
	var file_path := str(spec.get("external_route", ""))
	if file_path.is_empty():
		push_error("外置赛道：spec 里没有 external_route")
		return {}
	if not FileAccess.file_exists(file_path):
		push_error("外置赛道文件不存在：%s" % file_path)
		return {}
	var text := FileAccess.get_file_as_string(file_path)
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("外置赛道文件不是 JSON 对象：%s" % file_path)
		return {}
	var data: Dictionary = parsed
	var raw_data: Variant = data.get("points", [])
	if typeof(raw_data) != TYPE_ARRAY or (raw_data as Array).size() < 16:
		push_error("外置赛道文件的 points 不够（至少 16 个点）：%s" % file_path)
		return {}

	var closed := bool(data.get("closed", false))
	var arr: Array = raw_data
	var dense := PackedVector3Array()
	var dense_main := PackedFloat32Array()
	dense.resize(arr.size())
	dense_main.resize(arr.size())
	for i in arr.size():
		var p: Array = arr[i]
		dense[i] = Vector3(float(p[0]), float(p[1]), float(p[2]))
		dense_main[i] = float(i)

	# 逐点路面半宽（可选）：文件里给的是**路宽**，跟点列一一对应。
	# 没有这一项就是全线恒定 ROAD_HALF_WIDTH（老格式照旧能用）。
	var raw_hw: Variant = data.get("half_width", [])
	var dense_hw := PackedFloat32Array()
	if typeof(raw_hw) == TYPE_ARRAY and (raw_hw as Array).size() == arr.size():
		dense_hw.resize(arr.size())
		for i in arr.size():
			dense_hw[i] = float((raw_hw as Array)[i])

	# 等距重采样：跟主线用同一套（按**平面**弧长算，y 沿线插值）。
	# 这样 sample_count / spacing() 这些以「采样点数」为单位的参数含义不变。
	var res := _resample3(dense, dense_main, SAMPLE_SPACING, closed, float(dense.size()), dense_hw)
	return {"points": res[0], "closed": closed, "half_width": res[2]}


## 从**外置路线文件**建赛道。
##
## 外置路线 = 一条已经定好的折线，文件是 JSON：
##     {"closed": false, "points": [[x, y, z], ...]}    ## Godot 坐标，米
##
## 跟 generate() 的根本区别：**不合成走向，也不造纵断面**。
## 平面走向和高程都是文件里给的 —— 外置路线本来就是「某条真实赛道的中心线」，
## 自己再削一遍坡、换个走向，改出来的就不是那条赛道了。
##
## 仍然照做的：等距重采样（SAMPLE_SPACING）、半径 / 纵坡剖面、
## 发车格 / 起跑线、最近点网格（_rebuild_grid）。
##
## 不做分叉和跳板：外置路线是外部数据，在上面加一刀就变成「半真半假」了。
## 真要加就在文件里加。
##
## 坐标系：文件里的点必须是 **Godot 坐标**（x 右、y 上、-z 前进），
## 而且顺序要跟行驶方向一致 —— 靠右行驶（right_of）、AI 寻线都依赖这个方向。
static func from_external(spec: Dictionary) -> TrackPath:
	var tp := TrackPath.new()
	var loaded := _external_loaded(spec)
	if loaded.is_empty():
		return tp
	var pts: PackedVector3Array = loaded["points"]
	var closed: bool = loaded["closed"]

	tp.points = pts
	tp.closed = closed
	tp.layout = Layout.LOOP if closed else Layout.SPRINT
	tp.sample_count = tp.points.size()
	tp.total_length = _polyline_length3(tp.points, closed)
	tp.attempts = 0
	# 逐点路面半宽（文件里给了才有；没给就恒定 ROAD_HALF_WIDTH）
	var hw: PackedFloat32Array = loaded["half_width"]
	if hw.size() == tp.sample_count:
		tp.half_width_profile = hw
	var prof := build_profiles_for(tp.points, closed, tp.total_length)
	tp.radius_profile = prof[0]
	tp.grade_profile = prof[1]

	# 发车格 / 起跑线：跟 generate() 同一套约定
	# （闭合环：起跑线在 0 号点、发车格在末尾；单圈：留出终点前的缓冲）
	tp.line_index = 0 if closed else mini(34, tp.sample_count - 1)
	tp.start_index = (tp.sample_count - 8) % tp.sample_count if closed else mini(12, tp.sample_count - 1)

	tp._rebuild_grid()
	return tp


## 外置路线的**平面走向**（给菜单预览用）。
##
## 跟 from_external 用的是同一份重采样结果，只把高程压成 0 ——
## 预览是俯视图，看的是走向不是高程。
static func _external_outline(spec: Dictionary) -> Dictionary:
	var loaded := _external_loaded(spec)
	if loaded.is_empty():
		return {"points": PackedVector3Array(), "length": 0.0, "closed": false,
			"branches": [], "branch_from": PackedInt32Array(), "branch_to": PackedInt32Array(),
			"attempts": 0}
	var pts: PackedVector3Array = loaded["points"]
	var closed: bool = loaded["closed"]
	var flat := PackedVector3Array()
	flat.resize(pts.size())
	for i in pts.size():
		flat[i] = Vector3(pts[i].x, 0.0, pts[i].z)
	return {
		"points": flat, "length": _polyline_length3(pts, closed), "closed": closed,
		"branches": [], "branch_from": PackedInt32Array(), "branch_to": PackedInt32Array(),
		"attempts": 0,
	}


## 生成赛道。spec 见 spec_of()。
##
## ⚠️ 不再吃地形：纵断面是自己生成的（见 _elevation_profile）。
## 地形跟着路线长（见 RouteField / TerrainField），不是反过来。
##
## spec 里有 external_route 时走外置路线那条路（见 from_external）：
## 走向和高程都是文件里给的，不合成、不削坡。
static func generate(spec: Dictionary) -> TrackPath:
	if not str(spec.get("external_route", "")).is_empty():
		return from_external(spec)
	var tp := TrackPath.new()
	var plan := _plan(spec)
	var is_closed: bool = plan["closed"]
	var m2: PackedVector2Array = plan["main"]
	var n := m2.size()
	tp.closed = is_closed
	tp.layout = Layout.LOOP if is_closed else Layout.SPRINT
	tp.sample_count = n
	tp.total_length = float(plan["length"])
	tp.attempts = int(plan["attempts"])
	var ds := tp.total_length / float(n if is_closed else n - 1)
	var max_grade := float(spec.get("max_grade", DEFAULT_MAX_GRADE))
	var want_jumps := int(spec.get("jumps", 2))
	var rng := RandomNumberGenerator.new()
	rng.seed = int(spec.get("seed", 20260901)) + 7919

	tp.points.resize(n)
	for i in n:
		tp.points[i] = Vector3(m2[i].x, 0.0, m2[i].y)
	tp.radius_profile = build_profiles_for(tp.points, is_closed, tp.total_length)[0]
	# 发车格 / 起跑线：闭合环在 0 号点前后；单圈留出终点前的缓冲
	tp.line_index = 0 if is_closed else mini(34, n - 1)
	tp.start_index = (n - 8) % n if is_closed else mini(12, n - 1)

	# 主线纵断面（要先算：跳板选址要看它 —— 坡道底下那段路面不能太陡）
	#
	# 纵断面**不来自地形**：自己按里程造一组起伏波，再交给 _shape_profile 削坡。
	# 这样路线是自洽的，地形之后跟着路线长（RouteField / TerrainField）。
	var ys := _elevation_profile(n, ds, tp.total_length, is_closed,
		int(spec.get("seed", 20260901)), spec)
	ys = _shape_profile(ys, ds, max_grade, is_closed)

	# 跳板选址：直道（几何）+ 按玩家极速飞出去能落在路面上（弹道），且避开起终点与分叉区
	var li := tp.line_index
	var blocked: Array[Vector2i] = [Vector2i(li - START_ZONE, li + START_ZONE), Vector2i(n - START_ZONE, n + START_ZONE)]
	for f: Dictionary in plan["forks"]:
		blocked.append(Vector2i(int(f["from"]) - 20, int(f["to"]) + 20))
	var ys0 := ys.duplicate()     # 整平前的纵断面（复核弹道时要拿它重算）
	var no_frozen: Array[Vector2i] = []
	tp.jumps = _pick_and_pad(m2, tp.radius_profile, ys, ys0, ds, want_jumps, is_closed, blocked, no_frozen, max_grade, rng, 0)
	for i in n:
		tp.points[i].y = ys[i]
	tp.grade_profile = build_profiles_for(tp.points, is_closed, tp.total_length)[1]

	# 分叉：平面走向已经在 plan 里（和主线一起做过间距检查），这里只补高度
	var forks: Array = plan["forks"]
	for fi in forks.size():
		var f: Dictionary = forks[fi]
		var b2: PackedVector2Array = f["pts"]
		var m := b2.size()
		var e := Edge.new()
		e.from_idx = int(f["from"])
		e.to_idx = int(f["to"])
		e.length = _polyline_length2(b2, false)
		var ds_b := e.length / float(maxi(m - 1, 1))
		e.points.resize(m)
		for k in m:
			e.points[k] = Vector3(b2[k].x, 0.0, b2[k].y)
		e.radius = build_profiles_for(e.points, false, e.length)[0]
		var by := PackedFloat32Array()
		var to_main := PackedFloat32Array()   ## 每个分叉点到主线中心线的距离
		var main_y := PackedFloat32Array()    ## 分叉点投影到主线上的路面高度
		by.resize(m)
		to_main.resize(m)
		main_y.resize(m)
		for k in m:
			var q := _project_on(tp.points, is_closed, b2[k].x, b2[k].y)
			to_main[k] = q.y
			main_y[k] = q.x
		# 岔路的原始纵断面 = **两端（岔口 / 并口）高度之间的一条直线**。
		#
		# 为什么不是「主线在岔路这一段投影处的高度」：岔路是主线弯道内侧的一段弦，
		# 沿岔路走 1 m 对应主线 1.3~1.6 m —— 主线 14% 的坡到了岔路上就是 18~23%
		# （实测 20.7%，直接超上限）。地形跟着路线长，岔路没有自己的地形可采，
		# 就用两端高度连线：平滑、坡度可控，中间那段大致也就是主线的走势，
		# 两条路之间那个岛不会被拉成陡坡。
		var ja := tp.points[e.from_idx].y
		var jb := tp.points[e.to_idx].y
		# 这条岔路**建得出来吗**：两端高差必须能在坡度上限内爬完。
		#
		# 岔路是主线弯道内侧的一段弦 —— 长度只有主线那一段的 60~80%，
		# 两端高差却一样：主线爬 12% 的坡，岔路上最低也得 18.7%（实测）。
		# 两端的高度是钉死的（岔口必须和主线接上），中间爬不上去就是建不出来，
		# 这种岔路直接不要 —— 与其给一条 20% 的坡，不如不给这条岔路。
		if absf(jb - ja) / maxf(e.length, 0.001) > max_grade:
			continue
		# 岔路的原始纵断面 = **主线在岔路这一段所在位置的高度**。
		#
		# 为什么不是「两端高度连线」：连线切的是主线的弦，
		# 主线在弦上方鼓起来的地方（剖面上的一个包），岔路就比主线低了那一截 ——
		# 两条路挨得最近的地方正好是弯道中段（那儿主线最高），
		# 于是两条路之间那个岛变成一道几米高的土坎（实测 3.4 m）。
		#
		# 跟主线同一位置的高度，岔路和主线就齐平了，岛是平的。
		# 代价：投影点沿岔路走得比岔路本身快（1.3~1.6 倍），
		# 主线的坡度到了岔路上会被放大 —— 削坡（_shape_profile）会把它压回上限内。
		for k in m:
			by[k] = main_y[k]
		by = _shape_profile(by, ds_b, max_grade, false)
		# 岔口 / 并口附近贴主线：两条路在岔口是**叠在一起**的，
		# 分叉的高度必须贴近同一位置主线的路面高度，
		# 否则「离哪条路近就用哪条路的高度」会在两条路的交界处留下一道台阶。
		#
		# 只在两路**重叠**的范围里贴（30 m 之外用自己的剖面）：
		# 贴太远会把主线那 1.3~1.6 倍的坡度放大带进岔路中段，又超上限了
		# （实测 20.7%）。地形是跟着路线长的，岔路没有自己的地形可采，
		# 所以两端高度连线就是它的「地形」。
		for k in m:
			by[k] = lerpf(by[k], main_y[k], 1.0 - smoothstep(0.0, JUNCTION_R, to_main[k]))
		by[0] = tp.points[e.from_idx].y
		by[m - 1] = tp.points[e.to_idx].y
		# 贴着主线的那两段（岔口 / 并口）：从端点往里**跟着主线走**，每一步的坡度封顶。
		#
		# 为什么不能直接照抄主线高度：分叉在主线弯道的内侧时，沿分叉走 1 m 对应主线 1.3~1.6 m
		# （实测相距 1.36 m 的两个分叉点投影到主线上隔了 2.2 m），
		# 照抄出来的坡度就是 18~23%。
		# 跟着走会越走越「落后」于主线，但落后只出现在离岔口 8 m 以外的地方 ——
		# 那里两条路的路面已经不重叠了，中间是过渡带，不会有台阶。
		#
		# 中间那段再钳位接到两端。冻多长：先试 JUNCTION_R，中间爬不上两端的高差就缩短一点。
		var max_dy := max_grade * ds_b
		var a := 0
		var b := m - 1
		for r_j: float in [JUNCTION_R, 9.0, 6.0, 4.0, 2.0, 0.0]:
			a = 0
			while a + 1 < m - 1 and to_main[a + 1] <= r_j:
				a += 1
			b = m - 1
			while b - 1 > a and to_main[b - 1] <= r_j:
				b -= 1
			var cand := by.duplicate()
			_follow_from_ends(cand, max_dy, a, b)
			_clamp_anchored(cand, max_dy, false, [Vector2i(0, a), Vector2i(b, m - 1)])
			by = cand
			if _max_grade_of(cand, ds_b) <= max_grade + 0.0005:
				break
		var junction: Array[Vector2i] = [Vector2i(0, a), Vector2i(b, m - 1)]
		# 竖曲线：整条分叉一起抹，只钉两个端点。
		# 不能把贴着主线的那两段也冻住 —— 中段是 _clamp_anchored 顶出来的（坡度顶到上限），
		# 交界点一冻，中段就只能以满坡顶到交界点，和交界点后面主线的坡度撞出一个折角
		# （实测每米坡度变化 0.16，竖曲线半径 6 m）。
		# 抹过之后那两段会和主线差出几厘米 —— 岔口本来就是两条路的路面按距离混合的
		# （flat_height_blended），几厘米的偏差落在过渡带里，不会留下台阶。
		var ends: Array[Vector2i] = [Vector2i(0, 0), Vector2i(m - 1, m - 1)]
		by = _vertical_curves(by, 4, 2, false, ends)
		by = _limit_grade(by, ds_b, max_grade, 400, false, ends)
		# 分叉上的跳板（「抄近道 + 飞坡」）：不能放在贴着主线的那两段上
		var blocked_b: Array[Vector2i] = [Vector2i(0, a + 2), Vector2i(b - 2, m - 1)]
		var by0 := by.duplicate()
		var bj := _pick_and_pad(b2, e.radius, by, by0, ds_b, 1 if want_jumps > 0 and rng.randf() < 0.5 else 0,
			false, blocked_b, junction, max_grade, rng, fi + 1)
		# 端点已经钉死，这里只是最后再核对一遍（正常情况下是空操作）
		by[0] = tp.points[e.from_idx].y
		by[m - 1] = tp.points[e.to_idx].y
		tp.jumps.append_array(bj)
		for k in m:
			e.points[k].y = by[k]
		e.grade = build_profiles_for(e.points, false, e.length)[1]
		tp.branches.append(e)

	tp._rebuild_grid()
	return tp


## 给 AI 摊出一条**具体路线**：主线 + 指定要走的分叉，重采样成一条等距折线。
## take: {分叉下标: bool}，缺省全部走主线。
func build_route(take: Dictionary = {}) -> TrackRoute:
	var dense := PackedVector3Array()
	var dense_main := PackedFloat32Array()
	var n := points.size()
	var skip_until := -1
	for i in n:
		if skip_until >= 0 and i <= skip_until:
			continue
		dense.append(points[i])
		dense_main.append(float(i))
		for b in branches.size():
			var e := branches[b]
			if e.from_idx != i or not bool(take.get(b, false)):
				continue
			var m := e.points.size()
			for k in range(1, m - 1):
				dense.append(e.points[k])
				dense_main.append(float(e.from_idx) + float(e.to_idx - e.from_idx) * float(k) / float(m - 1))
			skip_until = e.to_idx
	var res := _resample3(dense, dense_main, SAMPLE_SPACING, closed, float(n))
	var r := TrackRoute.new()
	r.closed = closed
	# 靠右行驶：路线整体往右挪一个车道。
	# 挪完再算长度和剖面 —— 右车道的弯道半径跟中线差 ±2 m，
	# 速度剖面必须按**真正要走的那条线**算，否则弯里会算快。
	r.points = shift_right(res[0], closed)
	r.main_index = res[1]
	r.sample_count = r.points.size()
	r.total_length = _polyline_length3(r.points, closed)
	var prof := build_profiles_for(r.points, closed, r.total_length)
	r.radius_profile = prof[0]
	r.grade_profile = prof[1]
	r.main_count = n
	return r


## 跳板的摆放变换：局部 +Z 顺着前进方向，底面贴着被整平的路面。
func jump_xform(j: Dictionary) -> Transform3D:
	var e: int = j["edge"]
	var pts := edge_points(e)
	var pa := pts[int(j["start"])]
	var pb := pts[int(j["lip"])]
	var fwd := pb - pa
	var length := fwd.length()
	if length < 0.01:
		return Transform3D(Basis.IDENTITY, pa)
	var z_axis := fwd / length
	var x_axis := Vector3(z_axis.z, 0.0, -z_axis.x).normalized()
	var y_axis := z_axis.cross(x_axis).normalized()
	# 往下埋 3 cm：入口边落在路面以下，坡面从路面里「长」出来，
	# 车轮不会在入口处磕到一条 1~2 cm 的棱
	var basis := Basis(x_axis, y_axis, z_axis * (length / JUMP_LENGTH))
	return Transform3D(basis, pa - y_axis * 0.03)


## 某条边的采样点（0 = 主线）
func edge_points(edge: int) -> PackedVector3Array:
	return points if edge == 0 else branches[edge - 1].points


func edge_count() -> int:
	return 1 + branches.size()


## 主线采样间距（米）
func spacing() -> float:
	return total_length / float(sample_count if closed else maxi(sample_count - 1, 1))


# ================================================================ 平面走向

static func _plan(spec: Dictionary) -> Dictionary:
	var key := "%d|%s|%s|%.1f|%.1f|%d|%d" % [
		int(spec.get("seed", 20260901)), str(spec.get("layout", "loop")),
		str(spec.get("style", "serpentine")),
		float(spec.get("basin", 100.0)), float(spec.get("length", 900.0)),
		int(spec.get("jumps", 2)), int(spec.get("forks", 2))]
	if _plan_cache.has(key):
		return _plan_cache[key]
	var plan := _build_plan(spec)
	_plan_cache[key] = plan
	return plan


static func _build_plan(spec: Dictionary) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = int(spec.get("seed", 20260901))
	var is_closed := str(spec.get("layout", "loop")) != "sprint"
	var style := str(spec.get("style", "serpentine"))
	var basin := float(spec.get("basin", 100.0))
	var target := float(spec.get("length", 900.0))
	var n_forks := int(spec.get("forks", 2))
	var main := PackedVector2Array()
	var tries := 0
	for attempt in MAX_ATTEMPTS:
		tries = attempt + 1
		var cand := PackedVector2Array()
		if style == "circuit" and is_closed:
			cand = _circuit(rng, basin, target)
		else:
			cand = _serpentine(rng, basin, target, is_closed)
		if cand.size() >= 16 and _layout_ok(cand, is_closed, target, basin):
			main = cand
			break
	if main.size() < 16:
		push_warning("TrackPath：试了 %d 次都没生成出合格赛道，退回简单环形" % MAX_ATTEMPTS)
		main = _fallback_loop(rng, basin)
		n_forks = 0
	var pts := _resample2(main, SAMPLE_SPACING, is_closed)
	var total := _polyline_length2(pts, is_closed)
	var fork_cfg := _fork_config(style)
	var forks := _pick_forks(pts, is_closed, basin, n_forks,
		0 if is_closed else mini(34, pts.size() - 1), fork_cfg)
	return {"main": pts, "closed": is_closed, "length": total, "forks": forks, "attempts": tries}


## 岔路的挑选参数：不同布局的弯不一样，岔路也得用不同的跨度去切。
##
## 蛇形折返：弯是发卡（180° 掉头），切 90~110 m 就能省下十几米。
## NFS6 式环线：弯是大半径慢弯，切不动 —— 要切 160~250 m 才够偏移量。
static func _fork_config(style: String) -> Dictionary:
	if style == "circuit":
		# 切线倍率从小到大：先试接近直线的（切大弯的近道就该是直的），
		# 再试鼓一点的（万一那个弯很急，需要绕一下才划算）
		#
		# 跨度不能太长：岔口到并口那一整段是跳板的禁区，
		# 跨度开到 250 m 时三条岔路就把环线封死了（forest 一个跳板都放不下）。
		return {
			"spans": [120.0, 145.0, 170.0, 195.0],
			"max_span": 200.0,
			"kmuls": [0.25, 0.35, 0.5, 0.7, 1.0],
		}
	return {
		"spans": [90.0, 110.0, 140.0, 170.0, 200.0, 230.0],
		"max_span": FORK_MAX_SPAN,
		"kmuls": [1.0],
	}


## 选腿数和腿间距：把几种组合都估一遍总长，取最接近目标的那一组。
##
## 闭合环只用奇数腿：这样最后一条腿的末端和第一条腿的起点分居盆地两侧，
## 归航道正好绕半圈回来；偶数腿时两者在同一侧，归航道得绕大半圈，浪费长度。
static func _pick_leg_combo(basin: float, target: float, is_closed: bool) -> Dictionary:
	var best := {}
	var best_err := 1e9
	# 估算值偏乐观：闭合环的归航道是内接多边形（比半圆短一截）、首尾两条腿要让出圆角的切线长、
	# 腿长本身还带随机缩短 —— 实测实际长度是估算值的 0.88~0.97 倍；单圈没有归航道，实测 0.94~0.99 倍。
	# 选组合前先按这个比例折算，否则「最接近目标」的组合实际总是偏短 8% 左右。
	var calib := 0.93 if is_closed else 0.975
	for n in range(3, 10):
		if is_closed and n % 2 == 0:
			continue
		for gap: float in [46.0, 50.0, 54.0, 58.0, 62.0, 66.0, 70.0]:
			var est := _estimate_len(basin, gap, n, is_closed) * calib
			if est <= 0.0:
				continue
			var err := absf(est - target)
			if err < best_err:
				best_err = err
				best = {"n": n, "gap": gap}
	return best


## 蛇形主体（腿 + 发卡弯）必须留在多大的圆里
static func _serpentine_radius(basin: float, is_closed: bool) -> float:
	if not is_closed:
		return basin - 4.0
	var k := _return_segments()
	return (basin - BASIN_MARGIN) * cos(PI / (2.0 * float(k))) - RETURN_SEP


## 归航道用几段折线：每段对应的圆心角约 RETURN_SEG_DEG
static func _return_segments() -> int:
	return clampi(int(round(180.0 / RETURN_SEG_DEG)), 3, 8)


## 估算某种（腿数、腿间距）组合下的总长（选组合用）
static func _estimate_len(basin: float, gap: float, n: int, is_closed: bool) -> float:
	var r_s := _serpentine_radius(basin, is_closed)
	var vs := PackedFloat32Array()
	var gaps := PackedFloat32Array()
	for i in n:
		vs.append((float(i) - float(n - 1) * 0.5) * gap)
	for _i in range(1, n):
		gaps.append(gap)
	var d_extra := clampf(gap - 2.0 * HAIRPIN_MIN_R - 1.0, 0.0, LEG_SKEW_MAX) * 0.5
	var h := _leg_half_for(r_s, vs, gaps, d_extra) - 2.0
	if h < LEG_MIN_HALF:
		return 0.0
	var total := float(n) * 2.0 * h + float(n - 1) * PI * gap * 0.5
	if is_closed:
		total += PI * (r_s + RETURN_SEP)
	return total


## 腿的半长上限：发卡弯顶和腿端点都要留在半径 r_s 的圆里。
## vs[i]：第 i 条腿的横向偏移；gaps[i]：腿 i 与腿 i+1 的间距；
## d_extra：两腿长度不同导致发卡弯顶额外往外鼓多少（米）。
static func _leg_half_for(r_s: float, vs: PackedFloat32Array, gaps: PackedFloat32Array, d_extra: float) -> float:
	var n := vs.size()
	var h := 1e9
	for i in n:
		h = minf(h, sqrt(maxf(r_s * r_s - vs[i] * vs[i], 0.0)))
		if i < n - 1:
			var va := vs[i] + gaps[i] * 0.5
			h = minf(h, sqrt(maxf(r_s * r_s - va * va, 0.0)) - gaps[i] * 0.5 - d_extra)
		if i > 0:
			var vb := vs[i] - gaps[i - 1] * 0.5
			h = minf(h, sqrt(maxf(r_s * r_s - vb * vb, 0.0)) - gaps[i - 1] * 0.5 - d_extra)
	return h


## 蛇形折返布局：几条平行腿横穿盆地，腿与腿之间用发卡弯接起来。
##
##   单圈（开放）：起点 → 腿 0 → 发卡 → 腿 1 → … → 终点
##   闭合环：      … 腿 N-1 → 沿盆地边缘绕回来的「归航道」（几个中速弯）→ 腿 0
##
## 为什么不用「随机游走」：随机游走在小盆地里走几百米就会把自己堵死
## （实测 32 次尝试里 31 次在 400 m 左右无路可走）。能填满盆地的只有蛇形折返 ——
## 一条 1000 m 的赛道要靠发卡弯在 100 m 半径的盆地里来回折返才摆得下。
##
## 返回 1 m 间距的密折线（闭合环已旋转到「起跑线在 0 号点」）；失败返回空数组。
## force：诊断用，指定 {"n": 腿数, "gap": 腿间距} 跳过选优。
static func _serpentine(rng: RandomNumberGenerator, basin: float, target: float, is_closed: bool,
		force: Dictionary = {}) -> PackedVector2Array:
	var combo := force if not force.is_empty() else _pick_leg_combo(basin, target, is_closed)
	if combo.is_empty():
		return PackedVector2Array()
	var n: int = combo["n"]
	var base_gap: float = combo["gap"]
	var frame := rng.randf() * TAU
	var u := Vector2(cos(frame), sin(frame))
	var v := Vector2(-sin(frame), cos(frame))
	var r_s := _serpentine_radius(basin, is_closed)

	# ── 每对腿的间距：发卡弯半径 = 间距的一半，所以间距抖动 = 发卡弯半径各不相同 ──
	var gaps := PackedFloat32Array()
	var vs := PackedFloat32Array()
	vs.append(0.0)
	for i in range(1, n):
		var g := clampf(base_gap + rng.randf_range(-4.0, 4.0), GAP_MIN, GAP_MAX)
		gaps.append(g)
		vs.append(vs[i - 1] + g)
	var v_mid := vs[n - 1] * 0.5
	for i in n:
		vs[i] -= v_mid

	# ── 腿的半长：发卡弯顶和腿端点都要留在 r_s 圆里 ──
	var d_max := 1e9
	for g in gaps:
		d_max = minf(d_max, g - 2.0 * HAIRPIN_MIN_R - 1.0)
	d_max = clampf(d_max, 0.0, LEG_SKEW_MAX)
	var h := _leg_half_for(r_s, vs, gaps, d_max * 0.5) - 2.0
	if h < LEG_MIN_HALF:
		return PackedVector2Array()

	# ── 腿：方向严格沿 ±u（发卡弯才能用两段 90° 圆弧精确构造），长度各自略不同 ──
	var legs: Array = []
	for i in n:
		var dir := u * (1.0 if i % 2 == 0 else -1.0)
		var half := h - rng.randf_range(0.0, d_max)
		var mid := v * vs[i]
		legs.append({"a": mid - dir * half, "b": mid + dir * half, "dir": dir, "len": half * 2.0})
	# 腿上的 S 弯振幅上限，两个约束取小的：
	#   * 相邻两条腿的波形可能反相，最坏情况会互相靠近 2A → A ≤ (最小相邻间距 - 门槛 - 余量) / 2
	#   * 腿中段（u≈0）离盆地中心只有 |v|，S 弯往外鼓不能把腿推出 r_s 圆（那里是归航道）
	var amp_max := PackedFloat32Array()
	for i in n:
		var g := 1e9
		if i > 0:
			g = minf(g, gaps[i - 1])
		if i < n - 1:
			g = minf(g, gaps[i])
		var room := maxf(r_s - absf(vs[i]) - 2.0, 0.0)
		amp_max.append(minf(maxf((g - LEG_AMP_SEP) * 0.5, 0.0), room))
	# 哪些腿是纯直道（跳板只能放在直道上）：腿 0 永远是（起终点直道），
	# 单圈的最后一条腿也是（终点直道），其余的随机，但至少保证有一条
	var straight: Array[bool] = []
	var any_straight := false
	for i in n:
		var s := i == 0 or (i == n - 1 and not is_closed) or rng.randf() < 0.45
		straight.append(s)
		if s and i > 0:
			any_straight = true
	if not any_straight and n >= 3:
		straight[1] = true

	# ── 归航道（闭合环才有）：从最后一条腿的末端沿盆地边缘绕回第一条腿的起点 ──
	var e_pos: Vector2 = legs[n - 1]["b"]
	var e_dir: Vector2 = legs[n - 1]["dir"]
	var s_pos: Vector2 = legs[0]["a"]
	var s_dir: Vector2 = legs[0]["dir"]
	var chain: Array[Vector2] = []
	var d_at: Array[float] = []
	var d_first := 0.0
	var d_last := 0.0
	if is_closed:
		var k_ret := _return_segments()
		var ang_e := atan2(e_pos.dot(v), e_pos.dot(u))
		var ang_s := atan2(s_pos.dot(v), s_pos.dot(u))
		var real_span := fposmod(ang_s - ang_e, TAU)
		if real_span < 0.6 or real_span > PI + 0.6:
			return PackedVector2Array()
		var r_ret := (r_s + RETURN_SEP) / cos(real_span / (2.0 * float(k_ret)))
		if r_ret > basin - 2.0:
			return PackedVector2Array()
		chain.append(e_pos)
		for j in range(1, k_ret):
			# 拐点角度带点抖动：归航道不会是一个规整的多边形
			var jitter := rng.randf_range(-0.05, 0.05)
			var ang := ang_e + real_span * (float(j) + jitter) / float(k_ret)
			chain.append((u * cos(ang) + v * sin(ang)) * r_ret)
		chain.append(s_pos)
		var dirs: Array[Vector2] = []
		for j in chain.size() - 1:
			dirs.append((chain[j + 1] - chain[j]).normalized())
		for j in chain.size():
			var din: Vector2 = e_dir if j == 0 else dirs[j - 1]
			var dout: Vector2 = s_dir if j == chain.size() - 1 else dirs[j]
			var turn := absf(din.angle_to(dout))
			var radius := rng.randf_range(45.0, 95.0)
			if j == 0:
				radius = rng.randf_range(27.0, 34.0)
			elif j == chain.size() - 1:
				radius = rng.randf_range(46.0, 68.0)
			d_at.append(radius * tan(turn * 0.5))
		# 切线长之和超过段长就等比缩：圆角挤不下
		for j in chain.size() - 1:
			var seg_len := chain[j].distance_to(chain[j + 1])
			var need := d_at[j] + d_at[j + 1]
			if need > seg_len * 0.92:
				var kk := seg_len * 0.92 / need
				d_at[j] *= kk
				d_at[j + 1] *= kk
		d_first = d_at[0]
		d_last = d_at[d_at.size() - 1]

	# ── 拼折线 ──
	var pts := PackedVector2Array()
	# 腿 0：从「归航道最后一个弯的出口」开始（单圈没有归航道，就是腿的起点）
	var cursor: Vector2 = s_pos + s_dir * d_last
	pts.append(cursor)
	var len0: float = legs[0]["len"]
	_emit_leg(pts, cursor, legs[0]["b"], rng, 0.0, 0.0, true, 0.0)
	for i in range(1, n):
		var prev: Dictionary = legs[i - 1]
		var cur: Dictionary = legs[i]
		var hp := _hairpin(prev["b"], prev["dir"], cur["a"])
		if hp.is_empty():
			return PackedVector2Array()
		pts.append_array(hp)
		var end: Vector2 = cur["b"]
		var tail := 12.0
		if is_closed and i == n - 1:
			# 留出归航道第一个圆角的切线长
			end = e_pos - e_dir * d_first
			tail = 6.0
		elif not is_closed and i == n - 1:
			tail = minf(95.0, float(cur["len"]) * 0.5)
		_emit_leg(pts, cur["a"], end, rng, 12.0, tail, straight[i], amp_max[i])
	if is_closed:
		var dirs2: Array[Vector2] = []
		for j in chain.size() - 1:
			dirs2.append((chain[j + 1] - chain[j]).normalized())
		for j in chain.size():
			var din2: Vector2 = e_dir if j == 0 else dirs2[j - 1]
			var dout2: Vector2 = s_dir if j == chain.size() - 1 else dirs2[j]
			var turn2 := absf(din2.angle_to(dout2))
			var p0: Vector2 = chain[j] - din2 * d_at[j]
			var p1: Vector2 = chain[j] + dout2 * d_at[j]
			# 圆弧的 Hermite 近似：切线长 m = 2d(1 - tan²(θ/4))
			var m := 2.0 * d_at[j] * (1.0 - pow(tan(turn2 * 0.25), 2.0))
			var corner := _hermite(p0, din2 * m, p1, dout2 * m)
			if j == 0:
				# 腿的末端已经落在 p0 上了（腿尾留了切线长），别重复
				pts.append_array(corner)
			else:
				_emit_leg(pts, pts[pts.size() - 1], p0, rng, 6.0, 6.0, true, 0.0)
				pts.append_array(corner)
		# 最后一个弯的出口就是 0 号点：闭合折线里不能重复
		if pts[pts.size() - 1].distance_to(pts[0]) < 0.5:
			pts.remove_at(pts.size() - 1)
		# 旋转到「起跑线在 0 号点」：起跑线 = 腿 0 起点往后 45 m
		var line := s_pos + s_dir * minf(45.0, len0 * 0.3)
		var best_i := 0
		var best_d := 1e9
		for i in pts.size():
			var d := pts[i].distance_squared_to(line)
			if d < best_d:
				best_d = d
				best_i = i
		var rotated := PackedVector2Array()
		rotated.resize(pts.size())
		for i in pts.size():
			rotated[i] = pts[(i + best_i) % pts.size()]
		return rotated
	return pts


## ── NFS6 式环线（切线圆角多边形）──
##
## 为什么不用蛇形折返：
##   蛇形折返是**越野拉力**的形状 —— 一堆发卡弯（R 20~36 m）来回折，
##   平均速度上不去，「极速狂飙」四个字兑现不了。
##   极品飞车6 的赛道是另一个形状：**长直道 + 高速大弯**，车大部分时间在三四挡，
##   中间穿插一两个技术弯当节奏点。
##
## 怎么造：
##   1) 顶点：一个**内接于盆地**的多边形。各顶点的**圆心角间隔不均匀**
##      （间隔大的地方弦就长 = 长直道；间隔小的地方转角就大 = 急弯）
##   2) 每个顶点用一段**相切圆弧**圆角化：直线 ↔ 圆弧 ↔ 直线处处相切
##   3) 圆弧半径按「想要的值」给，但不许超过物理上限 ——
##      切线长 t = r·tan(θ/2) 吃光直道的话，多边形就自交了
##   4) 整体缩放到目标长度，缩放后重算圆角（弦变了，半径上限也变了）
##
## 为什么用「圆角半径」而不是「控制点 + 样条」：
##   半径是**构造出来的**，不是事后平滑凑出来的 ——
##   所以不会出现「最紧弯只有十几米」或者「看着很弯实际半径 300 m」的意外。
const CIRCUIT_MIN_CORNERS := 5
const CIRCUIT_MAX_CORNERS := 7
## 外圈顶点半径占盆地半径的比例（凸角 → 高速大弯）
const CIRCUIT_OUTER_MIN := 0.82
const CIRCUIT_OUTER_MAX := 0.97
## 高速大弯的圆角半径范围（米）
##
## 为什么上限只有 115 m：圆角的切线长 t = r·tan(θ/2) 是从弦上「借」走的，
## 借多了直道就没了 —— 弦长固定时，r 越大直道越短。
## 实测（desert，弦长约 170 m）：r = 120 m 时直道只剩 50 m，r = 80 m 时有 90 m。
## NFS6 的直道动辄两三百米，靠的就是「弯别太肥」+ 弦长拉得开。
const CIRCUIT_FAST_R_MIN := 55.0
const CIRCUIT_FAST_R_MAX := 115.0
## 技术弯的圆角半径范围（米）：留给转角最急的那一两个顶点
const CIRCUIT_TIGHT_R_MIN := 34.0
const CIRCUIT_TIGHT_R_MAX := 52.0
## 圆角半径上限 = 物理上限 × 这个系数（留余量，别把直道吃光）
const CIRCUIT_FILLET_RATIO := 0.88
## 一条边上两端切线长加起来最多能占边长的比例
const CIRCUIT_TANGENT_RATIO := 0.90
## 顶点圆心角间隔的抖动幅度（相对均分值）：大 = 有长直道也有急弯
const CIRCUIT_ARC_JITTER := 0.55


## NFS6 式环线：长直道 + 高速大弯 + 一两个技术弯，横穿盆地。
##
## 返回 1 m 间距的密折线；失败返回空数组（调用方会重试别的随机组合）。
static func _circuit(rng: RandomNumberGenerator, basin: float, target: float) -> PackedVector2Array:
	var r_world := basin - BASIN_MARGIN
	var n := rng.randi_range(CIRCUIT_MIN_CORNERS, CIRCUIT_MAX_CORNERS)

	# --- 1) 顶点的圆心角间隔：不均匀，和为 2π ---
	#
	# 间隔大的地方弦长 = 长直道；间隔小的地方转角大 = 急弯。
	# 所以「长直道 + 急弯」不是额外规定的，是间隔不均匀的自然结果。
	var step := TAU / float(n)
	var arcs := PackedFloat32Array()
	var acc := 0.0
	for i in n:
		var a := step * (1.0 + rng.randf_range(-CIRCUIT_ARC_JITTER, CIRCUIT_ARC_JITTER))
		arcs.append(a)
		acc += a
	for i in n:
		arcs[i] = arcs[i] * TAU / acc

	# --- 2) 顶点位置：半径带随机抖动，转角最急的那个顶点单独挑出来 ---
	#
	# 「技术弯」= 半径给小的那个顶点：它把两条直道切出一个明显的折角。
	# 但转角最急 ≠ 顶点半径最小 —— 转角由相邻的圆心角间隔决定，
	# 所以这里只挑「要小半径」的顶点，最后再按实际转角排序取最急的。
	var phi0 := rng.randf() * TAU
	var poly := PackedVector2Array()
	var ang_acc := 0.0
	for i in n:
		var a := phi0 + ang_acc
		ang_acc += arcs[i]
		var rr := rng.randf_range(CIRCUIT_OUTER_MIN, CIRCUIT_OUTER_MAX)
		poly.append(Vector2(cos(a), sin(a)) * (rr * r_world))

	# --- 3) 每个顶点想要的圆角半径 ---
	#
	# 转角最急的那个顶点给小半径（技术弯），其余给大半径（高速大弯）。
	var turns := _circuit_turns(poly)
	var tight := 0
	for i in range(1, n):
		if absf(turns[i]) > absf(turns[tight]):
			tight = i
	var want := PackedFloat32Array()
	for i in n:
		if i == tight:
			want.append(rng.randf_range(CIRCUIT_TIGHT_R_MIN, CIRCUIT_TIGHT_R_MAX))
		else:
			want.append(rng.randf_range(CIRCUIT_FAST_R_MIN, CIRCUIT_FAST_R_MAX))

	# --- 4) 缩放到目标长度（缩放后弦变了，圆角半径上限也跟着变，所以要迭代）---
	for _it in range(4):
		var radii_local := _circuit_radii(poly, want)
		var dense_local := _fillet_loop(poly, radii_local)
		if dense_local.size() < 8:
			return PackedVector2Array()
		var l := _polyline_length2(dense_local, true)
		if l < 1.0:
			return PackedVector2Array()
		var s := target / l
		var max_r := 0.0
		for p in poly:
			max_r = maxf(max_r, p.length())
		if max_r > 0.001:
			# 缩放后必须还在盆地里
			s = minf(s, r_world / max_r)
		s = clampf(s, 0.2, 3.0)
		if absf(s - 1.0) < 0.04:
			break
		for i in n:
			poly[i] *= s

	var radii := _circuit_radii(poly, want)
	var dense := _fillet_loop(poly, radii)
	if dense.size() < 8:
		return PackedVector2Array()
	# 起跑线放在**最长的那段直道**中间（NFS6 的起终点就在高速直道上）
	return _rotate_to_longest_straight(dense)


## 多边形每个顶点的转角（有符号：正 = 左转，负 = 右转）
static func _circuit_turns(poly: PackedVector2Array) -> PackedFloat32Array:
	var n := poly.size()
	var out := PackedFloat32Array()
	for i in n:
		var a := (poly[i] - poly[(i - 1 + n) % n]).normalized()
		var b := (poly[(i + 1) % n] - poly[i]).normalized()
		out.append(atan2(a.x * b.y - a.y * b.x, a.dot(b)))
	return out


## 圆角半径：想要的值收到「物理上限」以内。
##
## 物理上限来自切线长：顶点 i 的切线长 t_i = r_i·tan(|θ_i|/2)，
## 一条边的两端切线长加起来不能超过边长，否则直道被吃光、边会翻个方向。
static func _circuit_radii(poly: PackedVector2Array, want: PackedFloat32Array) -> PackedFloat32Array:
	var n := poly.size()
	var turns := _circuit_turns(poly)
	var r := PackedFloat32Array()
	r.resize(n)
	for i in n:
		r[i] = want[i]
	# 松弛：哪条边超了就把它两端的半径一起收一点，迭代几次收敛
	for _pass in range(5):
		var changed := false
		for i in n:
			var j := (i + 1) % n
			var edge := poly[i].distance_to(poly[j])
			if edge < 0.001:
				continue
			var ki := tan(absf(turns[i]) * 0.5)
			var kj := tan(absf(turns[j]) * 0.5)
			var need := r[i] * ki + r[j] * kj
			var limit := edge * CIRCUIT_TANGENT_RATIO * 0.5
			if need > limit and need > 0.00001:
				var k := limit / need
				r[i] *= k
				r[j] *= k
				changed = true
		if not changed:
			break
	return r


## 把闭合多边形圆角化：顶点换成相切圆弧，边保持直线。
##
## 圆弧与两条边都相切 —— 切点距离顶点 t = r·tan(|θ|/2)，
## 圆心在入方向左侧（θ>0）或右侧（θ<0）r 米处。
## 凹角（θ 与整体转向相反）也用同一套公式，只是圆心在另一侧。
static func _fillet_loop(poly: PackedVector2Array, radii: PackedFloat32Array) -> PackedVector2Array:
	var n := poly.size()
	if n < 3:
		return PackedVector2Array()
	var d_in := PackedVector2Array()
	var d_out := PackedVector2Array()
	var turns := PackedFloat32Array()
	var tang := PackedFloat32Array()
	for i in n:
		var a := (poly[i] - poly[(i - 1 + n) % n]).normalized()
		var b := (poly[(i + 1) % n] - poly[i]).normalized()
		d_in.append(a)
		d_out.append(b)
		turns.append(atan2(a.x * b.y - a.y * b.x, a.dot(b)))
	for i in n:
		tang.append(radii[i] * tan(absf(turns[i]) * 0.5))
	var out := PackedVector2Array()
	for i in n:
		# --- 顶点 i 的圆弧 ---
		var r := radii[i]
		if r > 0.01 and absf(turns[i]) > 0.002:
			var nl := Vector2(-d_in[i].y, d_in[i].x)
			var t_in := poly[i] - d_in[i] * tang[i]
			var c := t_in + nl * (r * signf(turns[i]))
			var a0 := (t_in - c).angle()
			var steps := maxi(2, int(ceil(r * absf(turns[i]) * 1.3)))
			for k in range(1, steps + 1):
				var a := a0 + turns[i] * float(k) / float(steps)
				out.append(c + Vector2(cos(a), sin(a)) * r)
		else:
			out.append(poly[i])
		# --- 边 i：切点 → 下一个顶点的切点 ---
		var t_out := poly[i] + d_out[i] * tang[i]
		var nx := (i + 1) % n
		var t_in_next := poly[nx] - d_in[nx] * tang[nx]
		var steps2 := maxi(1, int(ceil(t_out.distance_to(t_in_next))))
		for k in range(1, steps2 + 1):
			out.append(t_out.lerp(t_in_next, float(k) / float(steps2)))
	return out


## 把密折线旋转到「最长直道的中点」当起点：NFS6 的起终点就在高速直道上。
static func _rotate_to_longest_straight(dense: PackedVector2Array) -> PackedVector2Array:
	var m := dense.size()
	if m < 8:
		return dense
	# 找相邻三点共线的最长一段（直线段的中点就是切点之间的那一段）
	var best_i := 0
	var best_len := 0.0
	for i in m:
		var p := dense[i]
		var q := dense[(i + 1) % m]
		var s := dense[(i + 2) % m]
		var straight := absf((q - p).cross(s - q)) < 1e-3
		if not straight:
			continue
		var l := p.distance_to(q)
		if l > best_len:
			best_len = l
			best_i = i
	if best_len < 1.0:
		return dense
	# 起点 = 这段直道的中点
	var half := int(best_len * 0.5 / 1.0)
	var start := (best_i + maxi(1, half)) % m
	var out := PackedVector2Array()
	out.resize(m)
	for i in m:
		out[i] = dense[(i + start) % m]
	return out


## 发卡弯：两段 90° 圆弧拼成的掉头弯（两段半径可以不同）。
##
## p0 朝 d0、p1 朝 d1（正好反向）。两段圆弧的半径显式给出：
##   r1 = (横向距离 + 沿 d0 的错位) / 2，r2 = (横向距离 - 错位) / 2
## 错位为 0 时就是标准半圆。
##
## shrink：把两段圆弧各收紧这么多米，中间补一段 2×shrink 的直道 ——
## 分叉用它做出「比主线更短但更急」的弯道（半径小 → 过弯速度低）。
## min_r：两段圆弧里较小的那段至少要多大（主线用 HAIRPIN_MIN_R，分叉用 FORK_MIN_RADIUS）。
## 半径不够大时返回空数组。返回 1 m 间距的折线（不含 p0）。
static func _hairpin(p0: Vector2, d0: Vector2, p1: Vector2, shrink: float = 0.0,
		min_r: float = HAIRPIN_MIN_R) -> PackedVector2Array:
	var nl := Vector2(-d0.y, d0.x)
	var w := p1 - p0
	var off := w.dot(d0)
	var side := w.dot(nl)
	var across := absf(side)
	if across < 4.0:
		return PackedVector2Array()
	var s := signf(side)
	var r1 := (across + off) * 0.5 - shrink
	var r2 := (across - off) * 0.5 - shrink
	if minf(r1, r2) < min_r:
		return PackedVector2Array()
	var n_eff := nl * s
	var c1 := p0 + n_eff * r1
	var j := p0 + d0 * r1 + n_eff * r1       # 第一段圆弧终点
	var j2 := j + n_eff * (2.0 * shrink)     # 中间直道的终点（shrink = 0 时就是 j）
	var c2 := j2 - d0 * r2
	var a1 := (-n_eff).angle()
	var a2 := d0.angle()
	var out := PackedVector2Array()
	var n1 := maxi(2, int(ceil(r1 * PI * 0.5)))
	for k in range(1, n1 + 1):
		var a := a1 + s * PI * 0.5 * float(k) / float(n1)
		out.append(c1 + Vector2(cos(a), sin(a)) * r1)
	if shrink > 0.0:
		var cnt := maxi(1, int(ceil(2.0 * shrink)))
		for k in range(1, cnt + 1):
			out.append(j.lerp(j2, float(k) / float(cnt)))
	var n2 := maxi(2, int(ceil(r2 * PI * 0.5)))
	for k in range(1, n2 + 1):
		var a := a2 + s * PI * 0.5 * float(k) / float(n2)
		out.append(c2 + Vector2(cos(a), sin(a)) * r2)
	return out


## 铺一条腿：直线，或带 S 弯的直线。head / tail 两端各留一段纯直道。
##
## S 弯 = 两个不同波长的正弦叠加（波长、振幅、相位都随机），振幅按
## 「最紧弯半径不小于 LEG_MIN_R」自动收窄 —— 振幅和波长是随机抽的，
## 抽到太急的组合就整体缩小振幅，而不是整条腿都不用。
static func _emit_leg(pts: PackedVector2Array, p0: Vector2, p1: Vector2, rng: RandomNumberGenerator,
		head: float, tail: float, force_straight: bool, amp_max: float) -> void:
	var d := p1 - p0
	var length := d.length()
	if length < 1.0:
		return
	var t := d / length
	var nrm := Vector2(-t.y, t.x)
	var amp := 0.0
	var lam := 0.0
	var amp2 := 0.0
	var lam2 := 0.0
	var ph := 0.0
	var ph2 := 0.0
	if not force_straight and amp_max > 0.6 and length > head + tail + 55.0:
		lam = minf(rng.randf_range(80.0, 135.0), (length - head - tail) * 1.6)
		amp = minf(minf(rng.randf_range(4.0, 9.0), amp_max), lam * lam / 900.0)
		lam2 = lam * rng.randf_range(0.45, 0.62)
		amp2 = amp * rng.randf_range(0.18, 0.42)
		ph = rng.randf() * TAU
		ph2 = rng.randf() * TAU
	var seg := PackedVector2Array()
	var scale := 1.0
	for _try in 5:
		seg = _leg_points(p0, t, nrm, length, head, tail, amp * scale, lam, amp2 * scale, lam2, ph, ph2)
		if amp <= 0.0 or _min_radius2(seg) >= LEG_MIN_R:
			break
		scale *= 0.72
	pts.append_array(seg)


## 一条腿上的采样点（1 m 间距，不含起点）
static func _leg_points(p0: Vector2, t: Vector2, nrm: Vector2, length: float, head: float, tail: float,
		amp: float, lam: float, amp2: float, lam2: float, ph: float, ph2: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var count := maxi(1, int(ceil(length)))
	var ramp := maxf(lam * 0.5, 8.0)
	for i in range(1, count + 1):
		var s := length * float(i) / float(count)
		var off := 0.0
		if amp > 0.0 and s > head and s < length - tail:
			var w := smoothstep(head, head + ramp, s) * (1.0 - smoothstep(length - tail - ramp, length - tail, s))
			off = w * (amp * sin(TAU * (s - head) / lam + ph) + amp2 * sin(TAU * (s - head) / lam2 + ph2))
		out.append(p0 + t * s + nrm * off)
	return out


## 密折线的最紧弯半径（剖面法）
static func _min_radius2(dense: PackedVector2Array) -> float:
	if dense.size() < 16:
		return 0.0
	var total := _polyline_length2(dense, false)
	var p3 := PackedVector3Array()
	p3.resize(dense.size())
	for i in dense.size():
		p3[i] = Vector3(dense[i].x, 0.0, dense[i].y)
	var radius: PackedFloat32Array = build_profiles_for(p3, false, total)[0]
	var r := 1e9
	for x in radius:
		r = minf(r, x)
	return r


## 整条赛道体检：长度、最紧弯、盆地范围、路段间距。全部合格才采用。
static func _layout_ok(dense: PackedVector2Array, is_closed: bool, target: float, basin: float) -> bool:
	var pts := _resample2(dense, SAMPLE_SPACING, is_closed)
	var m := pts.size()
	if m < 16:
		return false
	var total := _polyline_length2(pts, is_closed)
	if total < target * 0.75 or total > target * 1.3:
		return false
	var p3 := PackedVector3Array()
	p3.resize(m)
	for i in m:
		p3[i] = Vector3(pts[i].x, 0.0, pts[i].y)
	var radius: PackedFloat32Array = build_profiles_for(p3, is_closed, total)[0]
	for r in radius:
		if r < MIN_PROFILE_RADIUS:
			return false
	# 盆地范围 + 路段间距（弧长相距超过 SEP_ARC 的两点至少隔 SEP_CHECK）
	var occ: Dictionary = {}
	var occ_pts := PackedVector2Array()
	var occ_arc := PackedFloat32Array()
	var step := int(SEP_STEP)
	var i := 0
	while i < m:
		var p := pts[i]
		if p.length() > basin:
			return false
		occ_pts.append(p)
		occ_arc.append(float(i) * SAMPLE_SPACING)
		var key := Vector2i(int(floor(p.x / SEP_CHECK)), int(floor(p.y / SEP_CHECK)))
		if occ.has(key):
			var arr: PackedInt32Array = occ[key]
			arr.append(occ_pts.size() - 1)
			occ[key] = arr
		else:
			var arr2 := PackedInt32Array()
			arr2.append(occ_pts.size() - 1)
			occ[key] = arr2
		i += step
	for k in occ_pts.size():
		if _occ_dist(occ, occ_pts, occ_arc, occ_pts[k], occ_arc[k], total, is_closed) < SEP_CHECK:
			return false
	return true


## 离 p 最近的「不相邻」占用点有多远（米）
static func _occ_dist(occ: Dictionary, occ_pts: PackedVector2Array, occ_arc: PackedFloat32Array,
		p: Vector2, arc: float, total: float, wrap_around: bool) -> float:
	var ci := int(floor(p.x / SEP_CHECK))
	var cj := int(floor(p.y / SEP_CHECK))
	var best := 1e18
	for dj in range(-1, 2):
		for di in range(-1, 2):
			var key := Vector2i(ci + di, cj + dj)
			if not occ.has(key):
				continue
			var arr: PackedInt32Array = occ[key]
			for k in arr:
				# 弧长差要按「直接距离」和「绕回来」两条路取短的：
				# 只判绕回来的那条会把同一段路上的相邻点当成远距离对
				var da := absf(arc - occ_arc[k])
				if wrap_around:
					da = minf(da, total - da)
				if da < SEP_ARC:
					continue
				var q := occ_pts[k]
				var d := (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
				if d < best:
					best = d
	return sqrt(best)


## 三次 Hermite 曲线（约 0.77 m 间距，不含起点）
static func _hermite(p0: Vector2, m0: Vector2, p1: Vector2, m1: Vector2) -> PackedVector2Array:
	var n := maxi(8, int(ceil(p0.distance_to(p1) * 1.3)))
	var out := PackedVector2Array()
	for k in range(1, n + 1):
		var t := float(k) / float(n)
		var t2 := t * t
		var t3 := t2 * t
		out.append((2.0 * t3 - 3.0 * t2 + 1.0) * p0 + (t3 - 2.0 * t2 + t) * m0
			+ (-2.0 * t3 + 3.0 * t2) * p1 + (t3 - t2) * m1)
	return out


## 兜底：一条带噪声的圆环（只在所有尝试都失败时用）
static func _fallback_loop(rng: RandomNumberGenerator, basin: float) -> PackedVector2Array:
	var out := PackedVector2Array()
	var ph := rng.randf() * TAU
	for i in 360:
		var a := TAU * float(i) / 360.0
		var r := basin * (0.55 + 0.06 * sin(a * 3.0 + ph))
		out.append(Vector2(cos(a), sin(a)) * r)
	return out

# ================================================================ 分叉选址

## 在主线上挑几段「弯道」，给每段配一条抄近道的分叉。
## 分叉 = 从 from 处的位姿到 to 处位姿的 Hermite 弦：主线绕弯，弦切过去。
static func _pick_forks(main: PackedVector2Array, is_closed: bool, basin: float, count: int,
		line_idx: int, cfg: Dictionary = {}) -> Array:
	var out: Array = []
	if count <= 0:
		return out
	var spans: Array = cfg.get("spans", [90.0, 110.0, 140.0, 170.0, 200.0, 230.0])
	var max_span := float(cfg.get("max_span", FORK_MAX_SPAN))
	var kmuls: Array = cfg.get("kmuls", [1.0])
	var n := main.size()
	var total := _polyline_length2(main, is_closed)
	var ds := total / float(n if is_closed else maxi(n - 1, 1))
	# 主线占用格（按 SEP_STEP 采样），用来量「分叉离主线别处有多远」
	var occ: Dictionary = {}
	var occ_pts := PackedVector2Array()
	var occ_idx := PackedInt32Array()
	var i := 0
	while i < n:
		var p := main[i]
		occ_pts.append(p)
		occ_idx.append(i)
		var key := Vector2i(int(floor(p.x / SEP_CHECK)), int(floor(p.y / SEP_CHECK)))
		if occ.has(key):
			var arr: PackedInt32Array = occ[key]
			arr.append(occ_pts.size() - 1)
			occ[key] = arr
		else:
			var arr2 := PackedInt32Array()
			arr2.append(occ_pts.size() - 1)
			occ[key] = arr2
		i += int(SEP_STEP)
	var cands: Array = []
	var step := 6
	for a in range(line_idx + START_ZONE, n - START_ZONE, step):
		var t0 := _tangent2(main, is_closed, a)
		for span: float in spans:
			var b0 := a + int(round(span / ds))
			if b0 > n - 1 - START_ZONE:
				continue
			# 分叉的两端要「正对着」（沿岔口方向没有错位）才构造得出半径够大的发卡弯，
			# 而 b0 是按跨度算出来的、还量化到了采样点，错位可能差出好几米。
			# 所以在 b0 附近扫一小段，挑错位最小的那个并口。
			var b := b0
			var best_off := 1e9
			for bb in range(maxi(b0 - 14, a + 8), mini(b0 + 14, n - 1 - START_ZONE) + 1):
				var off := absf((main[bb] - main[a]).dot(t0))
				if off < best_off:
					best_off = off
					b = bb
			# 粗筛：弦中点离主线中点太近的（基本是直道）直接跳过
			var mid := (main[a] + main[b]) * 0.5
			# (a + b) / 2 是中点采样点的下标，刻意取整：下标必须是整数
			@warning_ignore("integer_division")
			if mid.distance_to(main[(a + b) / 2]) < FORK_MIN_DEV * 0.6:
				continue
			var c := _eval_fork(main, is_closed, a, b, occ, occ_pts, occ_idx, basin, max_span, kmuls)
			if not c.is_empty():
				cands.append(c)
	cands.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return float(x["score"]) > float(y["score"]))
	var used: Array[Vector2i] = []
	for c: Dictionary in cands:
		if out.size() >= count:
			break
		var ok := true
		# 两条分叉的跨度区间不能挨在一起（岔口 / 并口要留出完整的路面）
		for u in used:
			if int(c["to"]) + 12 >= u.x and int(c["from"]) - 12 <= u.y:
				ok = false
				break
		if not ok:
			continue
		# 和已经选中的分叉也要保持间距
		var cp: PackedVector2Array = c["pts"]
		for o: Dictionary in out:
			var op: PackedVector2Array = o["pts"]
			for q in range(0, cp.size(), 6):
				for w in range(0, op.size(), 6):
					if cp[q].distance_squared_to(op[w]) < MIN_SEP * MIN_SEP:
						ok = false
						break
				if not ok:
					break
			if not ok:
				break
		if not ok:
			continue
		out.append(c)
		used.append(Vector2i(int(c["from"]), int(c["to"])))
	return out


## 评估一条候选分叉。不合格返回空字典。
##
## 两种构造：
##   * 岔口 / 并口处主线正好反向（切发卡弯）：用两段 90° 圆弧精确构造，
##     半径 = 两腿间距的一半 —— Hermite 弦在 180° 掉头上半径只有十几米，不够用
##   * 其余情况（切中速弯的角）：Hermite 弦
##
## Hermite 的切线长度是「弦长 × 倍率」：
##   倍率 = 1 时 Hermite 会鼓成一大坨（那是发卡弯要的形状）；
##   倍率小的时候接近一条直线 —— 切大弯的近道要的就是这个：
##   切 200 m 的大弯，直弦比主线短十几米，正好是「抄近道」。
##   所以这里按倍率从小到大挨个试，取第一个合格的。
static func _eval_fork(main: PackedVector2Array, is_closed: bool, a: int, b: int,
		occ: Dictionary, occ_pts: PackedVector2Array, occ_idx: PackedInt32Array, basin: float,
		max_span: float = FORK_MAX_SPAN, kmuls: Array = [1.0]) -> Dictionary:
	var p0 := main[a]
	var p1 := main[b]
	var chord := p0.distance_to(p1)
	if chord < 40.0:
		return {}
	var t0 := _tangent2(main, is_closed, a)
	var t1 := _tangent2(main, is_closed, b)
	for km: float in kmuls:
		var dense: PackedVector2Array
		if t0.dot(t1) < -0.98:
			dense = _hairpin(p0, t0, p1, FORK_SHRINK, FORK_MIN_RADIUS)
		else:
			dense = _hermite(p0, t0 * chord * km, p1, t1 * chord * km)
		if dense.is_empty():
			continue
		var r := _fork_check(main, dense, p0, p1, a, b, occ, occ_pts, occ_idx, basin, max_span)
		if not r.is_empty():
			return r
	return {}


## 分叉几何的全部判据。合格返回 {"from","to","pts","score","dev"}，不合格返回空字典。
static func _fork_check(main: PackedVector2Array, dense: PackedVector2Array, p0: Vector2, _p1: Vector2,
		a: int, b: int, occ: Dictionary, occ_pts: PackedVector2Array, occ_idx: PackedInt32Array,
		basin: float, max_span: float) -> Dictionary:
	var max_dev := 0.0
	var q := 0
	var last := dense.size() - 1
	while q <= last:
		var p := dense[q]
		if p.length() > basin:
			return {}
		var from_end := float(mini(q, last - q))
		var d_own := _occ_dist_idx(occ, occ_pts, occ_idx, p, a, b, true)
		var d_oth := _occ_dist_idx(occ, occ_pts, occ_idx, p, a - FORK_EXEMPT, b + FORK_EXEMPT, false)
		if d_oth < SEP_CHECK:
			return {}
		# 只查中段：岔口 / 并口附近两条路本来就是从同一个点分开的
		if from_end > 55.0 and d_own < 10.0:
			return {}
		max_dev = maxf(max_dev, d_own)
		q += int(SEP_STEP)
	if max_dev < FORK_MIN_DEV or max_dev > FORK_MAX_DEV:
		return {}
	# 密折线不含起点 p0（_hairpin / _hermite 都是从第二个点开始给的）。
	# 必须先把 p0 补上再重采样：否则重采样出来的首点离 p0 最多差一米，
	# 之后把首点钉回 main[a] 就会让第一段的长度不是标称间距（实测 0.3~2.6 m 都有），
	# 而坡度是按标称间距算的 —— 一段 0.25 m 的高差会被算成 18% 的假超限。
	dense.insert(0, p0)
	var pts := _resample2(dense, SAMPLE_SPACING, false)
	if pts.size() < 16:
		return {}
	# 两端钉在主线采样点上：岔口 / 并口必须正好落在主线上（补上 p0 之后这里已经是空操作）
	pts[0] = main[a]
	pts[pts.size() - 1] = main[b]
	var blen := _polyline_length2(pts, false)
	var p3 := PackedVector3Array()
	p3.resize(pts.size())
	for k in pts.size():
		p3[k] = Vector3(pts[k].x, 0.0, pts[k].y)
	var radius: PackedFloat32Array = build_profiles_for(p3, false, blen)[0]
	for rr in radius:
		if rr < FORK_MIN_RADIUS:
			return {}
	var span_len := 0.0
	var k2 := a
	while k2 < b:
		span_len += main[k2].distance_to(main[k2 + 1])
		k2 += 1
	# 分叉是「抄近道」：至少要比主线那一段短 12 m，否则只是把路拓宽了；
	# 也不能短太多 —— 替掉超过 max_span 就成了另一条路，而不是岔路
	if span_len - blen < 12.0 or span_len > max_span:
		return {}
	return {"from": a, "to": b, "pts": pts, "score": max_dev + 0.5 * (span_len - blen), "dev": max_dev}


## 离 p 最近的「主线上下标在 [a,b] 之内（inside=true）或之外（false）」的占用点有多远
static func _occ_dist_idx(occ: Dictionary, occ_pts: PackedVector2Array, occ_idx: PackedInt32Array,
		p: Vector2, a: int, b: int, inside: bool) -> float:
	var ci := int(floor(p.x / SEP_CHECK))
	var cj := int(floor(p.y / SEP_CHECK))
	var best := 1e18
	for dj in range(-1, 2):
		for di in range(-1, 2):
			var key := Vector2i(ci + di, cj + dj)
			if not occ.has(key):
				continue
			var arr: PackedInt32Array = occ[key]
			for k in arr:
				var idx := occ_idx[k]
				if inside != (idx >= a and idx <= b):
					continue
				var q := occ_pts[k]
				var d := (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y)
				if d < best:
					best = d
	return sqrt(best)


# ================================================================ 跳板

## 在一条边上挑跳板位置：坡顶（lip）前面要有 30 m 直道，
## 并且按玩家极速飞出去能落在路面上（判据见 _jump_slots）。
## pts / radius / ys：这条边的平面走向、半径剖面、纵断面（选址三者都要看）。
## blocked：不能放的主线区间（起终点、分叉区）。返回 [{edge, start, lip}]。
static func _pick_jumps(pts: PackedVector2Array, radius: PackedFloat32Array, ys: PackedFloat32Array,
		is_closed: bool, ds: float, count: int, blocked: Array, rng: RandomNumberGenerator, edge: int) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if count <= 0:
		return out
	var n := radius.size()
	var ramp_n := maxi(2, int(round(JUMP_LENGTH / ds)))
	var pre_n := int(JUMP_APPROACH / ds) + ramp_n
	# 间距换算成采样点数要**向上取整**：向下取整会让实际间距比标称值短几厘米，
	# 门禁按米核对时会判不合格。
	var gap_n := int(ceil(JUMP_MIN_GAP / ds))
	var hard_n := int(ceil(JUMP_HARD_GAP / ds))
	var offset := rng.randi_range(0, maxi(n - 1, 0))
	var ok := _jump_slots(pts, radius, ys, ds, n, ramp_n, pre_n, blocked)
	# 第一轮：沿赛道均匀分开找位置（不然两个跳板会挤在同一段直道上）
	var slots := maxi(count, 1)
	for k in slots:
		if out.size() >= count:
			break
		# n / slots 是「每个名额分到多少个采样点」，刻意取整：起点必须是整数下标，截断只影响余量
		@warning_ignore("integer_division")
		var start := (offset + k * n / slots) % n
		for s in n:
			var i := (start + s) % n
			if ok[i] == 0 or not _jump_far(out, i, gap_n, n, is_closed):
				continue
			ok[i] = 0
			out.append({"edge": edge, "start": i - ramp_n, "lip": i})
			break
	# 第二轮：间距放宽到硬性下限再扫一遍
	for s in n:
		if out.size() >= count:
			break
		var i := (offset + s) % n
		if ok[i] == 0 or not _jump_far(out, i, hard_n, n, is_closed):
			continue
		ok[i] = 0
		out.append({"edge": edge, "start": i - ramp_n, "lip": i})
	out.sort_custom(func(x: Dictionary, y: Dictionary) -> bool: return int(x["lip"]) < int(y["lip"]))
	return out


## 哪些采样点能当坡顶（lip）：1 = 能，0 = 不能。判据两条：
##   1) 引道 + 坡道几乎笔直（车要摆正了冲上去）
##   2) 弹道体检通过（见 _jump_ok）
##
## 为什么不再看路面坡度：坡道和路面共面，起飞坡度 = 路面坡度 + 坡道坡度（22%），
## 落地坡度 = 路面坡度，两者只差一个固定的坡道坡度。
## 真正会让车飞出去的是**竖向折角**：坡道段在坡顶、落地段在坡底时，
## 起飞角 26.5% 而落地 -14%，实测飞 117 m 直接飞出赛道。
## 弹道仿真直接抓这种情形，比「路面够平」这种间接判据准，也不会把沙漠图那种
## 「直道全在坡上、平路全在弯里」的赛道判成 0 个跳板。
static func _jump_slots(pts: PackedVector2Array, radius: PackedFloat32Array, ys: PackedFloat32Array,
		ds: float, n: int, ramp_n: int, pre_n: int, blocked: Array) -> PackedByteArray:
	var ok := PackedByteArray()
	ok.resize(n)
	for i in n:
		ok[i] = 0
		if i - pre_n < 0 or i + 2 >= n:
			continue
		var good := true
		for k in range(i - pre_n, i + 1):
			if radius[k] < JUMP_STRAIGHT_R:
				good = false
				break
		if good and _jump_ok(pts, ys, ds, i, ramp_n, blocked):
			ok[i] = 1
	return ok


## 弹道体检：按玩家极速从坡顶 lip 飞出去，落点必须在路面上。三条判据：
##   1) 落点距离在 [JUMP_FLIGHT_MIN, JUMP_FLIGHT_MAX] 内（太短等于没跳，太长会飞出赛道）
##   2) 落地区偏离起跳方向不超过 JUMP_LANDING_DEV（车是沿坡道方向直着飞的）
##   3) 坡顶和落地区都不压在 blocked 区间里（起终点、分叉岔口）
## pts 是这条边的平面走向（x, z），ys 是它的纵断面。
static func _jump_ok(pts: PackedVector2Array, ys: PackedFloat32Array, ds: float, lip: int, ramp_n: int, blocked: Array) -> bool:
	var n := ys.size()
	if lip - ramp_n < 0 or lip + 2 >= n:
		return false
	var fly := _flight_dist(ys, ds, lip, ramp_n, JUMP_FLIGHT_SPEED, JUMP_FLIGHT_MAX)
	if fly < JUMP_FLIGHT_MIN:
		return false
	var land_n := int(ceil(fly / ds)) + 1
	if lip + land_n >= n:
		return false
	var dir := (pts[lip + 1] - pts[lip - 1]).normalized()
	for k in range(lip, lip + land_n + 1):
		var d := pts[k] - pts[lip]
		if absf(d.x * dir.y - d.y * dir.x) > JUMP_LANDING_DEV:
			return false
	for z: Vector2i in blocked:
		if lip + land_n >= z.x and lip <= z.y:
			return false
	return true


## 选址 + 整平 + 复核，一条龙：返回最终保留的跳板（ys 就地改成整平后的纵断面）。
##
## 为什么要复核：选址看的是整平**前**的纵断面，而整平会把坡道段换成一条直线、
## 再把两端的高差摊给邻居 —— 坡道两端的路面一变，弹道跟着变
## （实测峡谷图有一块跳板，落点从整平前的 59.7 m 变成整平后的 60.2 m，
## 正好跨过 60 m 的上限）。
## 不合格的跳板摘掉、位置拉黑，重新选址再整平，直到全部合格。
static func _pick_and_pad(pts: PackedVector2Array, radius: PackedFloat32Array, ys: PackedFloat32Array,
		ys0: PackedFloat32Array, ds: float, count: int, is_closed: bool, blocked: Array,
		extra_frozen: Array[Vector2i], max_grade: float, rng: RandomNumberGenerator, edge: int) -> Array[Dictionary]:
	var ramp_n := maxi(2, int(round(JUMP_LENGTH / ds)))
	var banned: Array = blocked.duplicate()
	var picks: Array[Dictionary] = []
	var cur := ys0.duplicate()
	for _round in 8:
		picks = _pick_jumps(pts, radius, ys0, is_closed, ds, count, banned, rng, edge)
		cur = ys0.duplicate()
		_apply_pads(cur, ds, picks, max_grade, is_closed, extra_frozen)
		var keep: Array[Dictionary] = []
		for j: Dictionary in picks:
			if _jump_ok(pts, cur, ds, int(j["lip"]), ramp_n, blocked):
				keep.append(j)
			else:
				banned.append(Vector2i(int(j["lip"]), int(j["lip"])))
		if keep.size() == picks.size():
			break
		picks = keep
		cur = ys0.duplicate()
		_apply_pads(cur, ds, picks, max_grade, is_closed, extra_frozen)
	for i in ys.size():
		ys[i] = cur[i]
	return picks


## 从坡顶起飞的落点距离（米）：按 v0 沿坡道表面飞出去，逐段解「车的高度 = 路面高度」。
## 返回 -1：飞出去 max_dist 还没落地（一路下坡，车会一直飞）。
##
## 起飞坡度 = 路面坡度 + 坡道自己的 rise：坡道和路面共面，是两块叠在一起的斜面。
##
## ⚠️ 这里算的是**绝对弹道**，不是「车相对路面」的弹道：
##   车的高度 = y_坡顶 + 坡道高 + vy·t - ½g·t²（vy 随重力衰减）
##   路面高度 = 纵断面在这一段的折线（分段线性）
## 逐段比较两者，差值从正变负的那一段就是落点。
##
## 为什么不能把「车相对路面的高度」当成一条独立的抛物线来积分（**旧算法就是这么写的，
## 是错的**）：那样等于假设车的**垂直速度是常数** —— 重力只作用在「相对高度」上，
## 却没作用在速度上。实测后果（沙漠图那个跳板，坡道 12.5%，同一段纵断面）：
##   旧算法说飞 30.8 m   改对之后是 17.5 m —— 旧算法高估了 76%。
## 差得这么离谱是因为坡道落在一段 14% 的上坡里：路面爬得比车快，
## 「相对高度」掉得飞快，而旧算法完全看不见这一段。
## 这个误差直接决定跳板能不能放得下：沙漠图只有 3 个候选坡顶，
## 旧算法把它们判成「飞 200 m 都没落地」，于是
## 「坡度一调大就一个跳板都放不下」（实测坡度改成 22% 时旧算法一个都放不下）——
## 那是模型算错了，不是赛道放不下。
static func _flight_dist(ys: PackedFloat32Array, ds: float, lip: int, ramp_n: int, v0: float, max_dist: float,
		height: float = -1.0, length: float = -1.0) -> float:
	# height / length 给了就用给的（门禁要拿不同坡度对表），不给就用项目里的坡道尺寸
	var h := JUMP_HEIGHT if height < 0.0 else height
	var ln := JUMP_LENGTH if length < 0.0 else length
	var n := ys.size()
	var g0 := (ys[lip] - ys[lip - ramp_n]) / (float(ramp_n) * ds)
	var rise := h / ln
	var s := (g0 + rise) / (1.0 - g0 * rise)     # tan(atan(g0) + atan(rise))
	var inv := 1.0 / sqrt(1.0 + s * s)
	var vx := v0 * inv
	var vy := v0 * s * inv
	var y0 := ys[lip] + h                # 起飞点高度：坡顶 + 楔形道具自己的高度
	var x := 0.0                        # 已经飞过的水平距离
	var t := 0.0                        # 已经飞的时间
	for k in int(ceil(max_dist / ds)) + 1:
		var i := lip + k
		if i + 1 >= n:
			return -1.0
		var t1 := t + ds / vx
		# 这一段两端「车的高度 - 路面高度」：正 = 还在空中，负 = 已经扎进路面
		var ca := y0 + vy * t - 0.5 * GRAVITY * t * t - ys[i]
		var cb := y0 + vy * t1 - 0.5 * GRAVITY * t1 * t1 - ys[i + 1]
		if ca <= 0.0:
			return x
		if cb <= 0.0:
			# 段内落地：两端线性插值（这一段车的高度是抛物线，
			# 抛物线比弦低最多 1.4 mm，误差可以忽略）
			return x + ds * (ca / (ca - cb))
		x += ds
		t = t1
	return -1.0


## 已有跳板离位置 i 是否都够远（闭合赛道按环绕距离算）
static func _jump_far(out: Array[Dictionary], i: int, gap: int, n: int, is_closed: bool) -> bool:
	for j in out:
		var d := absi(int(j["lip"]) - i)
		if is_closed:
			d = mini(d, n - d)
		if d < gap:
			return false
	return true


## 把跳板底下那段路面整平：坡道是个独立的楔形道具，底面必须和路面**共面**，
## 否则车轮上坡时会磕到一条棱。
##
## 做法：把每个跳板的 [start, lip] 那一段路面高度换成两端点的连线（严格线性 = 一个平面），
## 然后把这些段**冻住**，用 _limit_grade 把两端的高度差摊到邻居上。
##
## 为什么不在两端做平滑过渡（最初的写法）：过渡权重乘上「原剖面与连线的偏差」
## 相当于额外加了一段坡，实测把纵坡顶到 15.2%，超过 14% 的上限。
##
## extra_frozen：除了坡道本身之外还不许动的下标区间（分叉用它钉住岔口 / 并口两个端点）。
static func _apply_pads(y: PackedFloat32Array, ds: float, jumps_list: Array, max_grade: float, is_closed: bool,
		extra_frozen: Array[Vector2i] = []) -> void:
	var n := y.size()
	var frozen: Array[Vector2i] = []
	for j: Dictionary in jumps_list:
		var start := int(j["start"])
		var lip := int(j["lip"])
		if lip <= start or start < 0 or lip >= n:
			continue
		# 用**最小二乘**拟合一条直线，而不是直接连两端：
		# 坡道段里如果有个小土包 / 小洼地，连两端会把土包削平、
		# 坡道入口和出口各留下一个折角（实测坡度突变 0.15/m，竖曲线半径 6.7 m）。
		var cnt := float(lip - start + 1)
		var sx := 0.0
		var sy := 0.0
		var sxx := 0.0
		var sxy := 0.0
		for i in range(start, lip + 1):
			var x := float(i - start)
			sx += x
			sy += y[i]
			sxx += x * x
			sxy += x * y[i]
		var den := cnt * sxx - sx * sx
		var m := 0.0 if absf(den) < 1e-9 else (cnt * sxy - sx * sy) / den
		var b := (sy - m * sx) / cnt
		for i in range(start, lip + 1):
			y[i] = m * float(i - start) + b
		frozen.append(Vector2i(start, lip))
	if frozen.is_empty():
		return
	frozen.append_array(extra_frozen)
	var out := _limit_grade(y, ds, max_grade, 600, is_closed, frozen)
	# 坡道两端的衔接段也要竖曲线（坡道本身是冻住的平面，不参与）：
	# 削坡把两端的高差摊给邻居时同样会留下 V 形折角。
	out = _vertical_curves(out, 3, 2, is_closed, frozen)
	out = _limit_grade(out, ds, max_grade, 600, is_closed, frozen)
	for i in n:
		y[i] = out[i]


# ================================================================ 纵断面

## 纵断面自己造：一组沿里程的正弦波叠加。
##
## 闭合环用**整数波数**：s 走到一圈时相位必须回到起点，
## 否则 y(0) != y(n)，赛道首尾接不上会留一个台阶。
##
## 振幅先按「最大坡度不超过上限的 85%」归一化：后面的 _shape_profile
## 还要做平滑 + 削坡 + 竖曲线，原始剖面太陡会被削得很平，起伏性格就没了。
##
## 波数 / 振幅可以由地图配置给（spec["elevation_waves"]），
## 不同群系可以有各自的爬坡性格；不给就用 DEFAULT_ELEVATION_WAVES。
static func _elevation_profile(n: int, ds: float, length: float, is_closed: bool,
		seed_value: int, spec: Dictionary) -> PackedFloat32Array:
	var waves: Array = spec.get("elevation_waves", [])
	if waves.is_empty():
		waves = DEFAULT_ELEVATION_WAVES
	# 单独的随机源：跳板选址用的是 generate() 里那个 rng，
	# 这里动一下会让跳板位置整张图漂移，没必要。
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value + 1013
	var phases := PackedFloat32Array()
	phases.resize(waves.size())
	for k in waves.size():
		phases[k] = rng.randf() * TAU
	var len_m := maxf(length, 1.0)
	var ys := PackedFloat32Array()
	ys.resize(n)
	for i in n:
		var s := float(i) * ds
		var y := 0.0
		for k in waves.size():
			var w: Dictionary = waves[k]
			var cnt := float(w.get("count", 2))
			var amp := float(w.get("amp", 5.0))
			y += amp * sin(TAU * cnt * s / len_m + phases[k])
		ys[i] = y
	# 归一化：最大坡度压到上限的 85%
	var segs := n if is_closed else maxi(n - 1, 1)
	var max_s := 0.0
	for i in segs:
		var j := (i + 1) % n
		max_s = maxf(max_s, absf(ys[j] - ys[i]) / maxf(ds, 0.0001))
	var target := float(spec.get("max_grade", DEFAULT_MAX_GRADE)) * 0.85
	if max_s > target and max_s > 0.0001:
		var k2 := target / max_s
		for i in n:
			ys[i] *= k2
	return ys


## 纵向剖面整形：把坡度限制在 max_grade 以内，同时保住起伏性格。
##
## 思路照搬道路设计的竖曲线：
##   1) 去均值 + 盒式模糊：高频起伏是坡度超标的主因，先压掉
##   2) 迭代削坡（POCS）：只对超出坡度上限的相邻两点做对冲修正，其余起伏原样保留
##   3) 末尾整体缩放：削坡是「就地削」，闭合赛道要求「上坡总高 = 下坡总高」，
##      几何上做不到时只能整体压低起伏幅度 —— 缩放会同比缩小坡度
##   4) 竖曲线：削坡会把坡度**顶到上限**，留下「一段 -14% 直接翻到一段 +14%」的
##      V 形折角（相邻两段坡度差 28%，竖曲线半径不到 5 m），
##      实测车以 19 m/s 压过去会颠到底盘触地 59 mm。最后抹一遍把它摊成圆弧。
static func _shape_profile(src: PackedFloat32Array, ds: float, max_grade: float, is_closed: bool) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	var mean := 0.0
	for v in y:
		mean += v
	mean /= float(maxi(n, 1))
	for i in n:
		y[i] -= mean
	y = _smooth(y, 4, 2, is_closed)
	y = _limit_grade(y, ds, max_grade, 1500, is_closed)
	y = _scale_to_grade(y, ds, max_grade, is_closed)
	y = _vertical_curves(y, 4, 2, is_closed)
	for i in n:
		y[i] += mean
	return y


## 竖曲线：把削坡留下的 V 形折角抹成圆弧。
##
## 盒式模糊是邻居的**凸组合**，所以不会把最大坡度顶上去 —— 削坡之后再抹一遍，
## 坡度上限依然成立（实测不需要再削一次）。一个孤立的折角会被摊到 2×radius+1 个采样上，
## 竖曲线半径从 5 m 拉到 40~80 m。
##
## frozen 里的点保持原值：跳板底下那段路面必须是平面，分叉两端必须钉在主线上。
## 窗口里**照样把冻住的点算进去**（只保护冻住的点自己不被改）：
## 冻住的那段是一条直线，把邻居往它的延长线上拉，衔接处才是圆的；
## 把它们排除掉的话，紧挨着的点只能向另一侧取平均，衔接处反而会拧出一个折角。
static func _vertical_curves(src: PackedFloat32Array, radius: int, passes: int, is_closed: bool,
		frozen: Array[Vector2i] = []) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	var fixed := PackedByteArray()
	fixed.resize(n)
	for z in frozen:
		for i in range(maxi(z.x, 0), mini(z.y, n - 1) + 1):
			fixed[i] = 1
	var width := radius * 2 + 1
	for _p in passes:
		var tmp := PackedFloat32Array()
		tmp.resize(n)
		for i in n:
			if fixed[i] == 1:
				tmp[i] = y[i]
				continue
			var s := 0.0
			for k in range(-radius, radius + 1):
				var idx := i + k
				if is_closed:
					idx = (idx + n * 2) % n
				else:
					idx = clampi(idx, 0, n - 1)
				s += y[idx]
			tmp[i] = s / float(width)
		y = tmp
	return y


## 整体缩放剖面，使最大坡度不超过上限
static func _scale_to_grade(src: PackedFloat32Array, ds: float, max_grade: float, is_closed: bool) -> PackedFloat32Array:
	var n := src.size()
	var segs := n if is_closed else n - 1
	var max_g := 0.0
	for i in segs:
		var j := (i + 1) % n
		max_g = maxf(max_g, absf(src[j] - src[i]) / maxf(ds, 0.0001))
	if max_g <= max_grade or max_g < 0.0001:
		return src
	var k := max_grade / max_g
	var out := src.duplicate()
	for i in n:
		out[i] *= k
	return out


## 盒式模糊（radius = 窗口半径，passes = 迭代次数）
static func _smooth(src: PackedFloat32Array, radius: int, passes: int, is_closed: bool) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	var width := radius * 2 + 1
	for _p in passes:
		var tmp := PackedFloat32Array()
		tmp.resize(n)
		for i in n:
			var s := 0.0
			for k in range(-radius, radius + 1):
				var idx := i + k
				if is_closed:
					idx = (idx + n * 2) % n
				else:
					idx = clampi(idx, 0, n - 1)
				s += y[idx]
			tmp[i] = s / float(width)
		y = tmp
	return y


## 削坡：把超出坡度上限的相邻两点各让一半，把超出的高度摊给邻居。
##
## frozen：不允许改动的下标区间（跳板底下那几段路面必须是平面、分叉的两个端点）。
## 区间内的点不动；跨区界的段由区间外的那个点承担全部超出量。
##
## 有冻住的点时先用 _clamp_anchored 一步求出可行解，再跑迭代兜底：
## 迭代削坡要把超出量一点点扩散进内部，端点钉死时收敛很慢
## （实测岔口第一段跑完 800 次还停在 14.1%）。
static func _limit_grade(src: PackedFloat32Array, ds: float, max_grade: float, iterations: int, is_closed: bool,
		frozen: Array[Vector2i] = []) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	var max_dy := max_grade * ds
	var segs := n if is_closed else n - 1
	if not frozen.is_empty():
		_clamp_anchored(y, max_dy, is_closed, frozen)
	for _it in iterations:
		var worst := 0.0
		for i in segs:
			var j := (i + 1) % n
			var dy := y[j] - y[i]
			var over := absf(dy) - max_dy
			if over <= 0.0:
				continue
			var fi := false
			var fj := false
			for z in frozen:
				if i >= z.x and i <= z.y:
					fi = true
				if j >= z.x and j <= z.y:
					fj = true
			if fi and fj:
				continue
			# 两端都自由就各让一半；一端冻住就由另一端全担
			var fix := over * (1.0 if fi != fj else 0.5)
			if dy > 0.0:
				if not fi:
					y[i] += fix
				if not fj:
					y[j] -= fix
			else:
				if not fi:
					y[i] -= fix
				if not fj:
					y[j] += fix
			worst = maxf(worst, over)
		if worst < 0.0002:
			break
	return y


## 分叉两端「跟着主线走」：从两个端点往里，每一步的高度变化不超过 max_dy。
## a / b 之外的点不动（中间那段留给 _clamp_anchored 接上）。
static func _follow_from_ends(y: PackedFloat32Array, max_dy: float, a: int, b: int) -> void:
	var n := y.size()
	var prev := y[0]
	for k in range(1, a + 1):
		y[k] = clampf(y[k], prev - max_dy, prev + max_dy)
		prev = y[k]
	prev = y[n - 1]
	for k in range(n - 2, b - 1, -1):
		y[k] = clampf(y[k], prev - max_dy, prev + max_dy)
		prev = y[k]


## 开放折线上的最大坡度（按标称间距算，和 build_profiles_for 的算法一致）
static func _max_grade_of(y: PackedFloat32Array, ds: float) -> float:
	var worst := 0.0
	for i in y.size() - 1:
		worst = maxf(worst, absf(y[i + 1] - y[i]) / maxf(ds, 0.0001))
	return worst


## 冻住的点把剖面切成若干段，每一段两端的高度是定死的。
## 段内每个点必须同时「从左端够得着」和「往右端赶得到」：
##     lo = max(前一格 - max_dy, 右端 - max_dy × 剩余格数)
##     hi = min(前一格 + max_dy, 右端 + max_dy × 剩余格数)
## 两端高差不超过这一段能爬的坡时区间一定非空，一遍扫过去就是可行解，不用迭代。
##
## 直接改 y（调用方已经复制过一份）。
static func _clamp_anchored(y: PackedFloat32Array, max_dy: float, is_closed: bool, frozen: Array[Vector2i]) -> void:
	var n := y.size()
	var fixed := PackedByteArray()
	fixed.resize(n)
	for z in frozen:
		for i in range(maxi(z.x, 0), mini(z.y, n - 1) + 1):
			fixed[i] = 1
	# 锚点 = 冻住区间的两端；开放曲线再加两个端点
	var anchors := PackedInt32Array()
	for i in n:
		if fixed[i] == 1 and (i == 0 or fixed[i - 1] == 0 or i == n - 1 or fixed[i + 1] == 0):
			anchors.append(i)
	if not is_closed:
		if anchors.is_empty() or anchors[0] != 0:
			anchors.insert(0, 0)
		if anchors[anchors.size() - 1] != n - 1:
			anchors.append(n - 1)
	var count := anchors.size()
	if count < 2:
		return
	for ai in count:
		if ai == count - 1 and not is_closed:
			break
		var a := anchors[ai]
		var b := anchors[(ai + 1) % count]
		var span := b - a
		if is_closed and span <= 0:
			span += n
		if span <= 1:
			continue
		var yb := y[b]
		var prev := y[a]
		for s in range(1, span):
			var k := (a + s) % n
			if fixed[k] == 1:
				prev = y[k]
				continue
			var rem := float(span - s)
			var lo := maxf(prev - max_dy, yb - max_dy * rem)
			var hi := minf(prev + max_dy, yb + max_dy * rem)
			# lo > hi 说明两端高差超过这一段能爬的坡（几何上无解）：取中点，交给后面的迭代削坡
			y[k] = (lo + hi) * 0.5 if lo > hi else clampf(y[k], lo, hi)
			prev = y[k]


# ================================================================ 剖面（半径 / 坡度）

static func _idx(n: int, is_closed: bool, i: int) -> int:
	return posmod(i, n) if is_closed else clampi(i, 0, n - 1)


static func _tangent2(pts: PackedVector2Array, is_closed: bool, i: int) -> Vector2:
	var n := pts.size()
	var t := pts[_idx(n, is_closed, i + 1)] - pts[_idx(n, is_closed, i - 1)]
	if t.length_squared() < 0.0001:
		return Vector2(1.0, 0.0)
	return t.normalized()


static func _tangent3(pts: PackedVector3Array, is_closed: bool, i: int) -> Vector3:
	var n := pts.size()
	var t := pts[_idx(n, is_closed, i + 1)] - pts[_idx(n, is_closed, i - 1)]
	t.y = 0.0
	if t.length_squared() < 0.0001:
		return Vector3.FORWARD
	return t.normalized()


## 计算局部弯道半径与纵向坡度剖面（AI 物理限速用），返回 [radius, grade]。
##
## 半径用「切线转角法」：圆弧上切线转过的角 = 弧长 / 半径，对圆弧是精确的，
## 所以 R = 基准弧长 / Δθ。对直道 Δθ→0，R→∞，正好表示「没有弯」。
static func build_profiles_for(pts: PackedVector3Array, is_closed: bool, total: float) -> Array:
	var n := pts.size()
	var radius := PackedFloat32Array()
	var grade := PackedFloat32Array()
	radius.resize(n)
	grade.resize(n)
	if n < 8:
		return [radius, grade]
	var ds := total / float(n if is_closed else n - 1)
	# n / 3 是「切线窗口最多占采样点数的 1/3」，刻意取整：窗口点数必须是整数，截断只会把上限收紧
	@warning_ignore("integer_division")
	var k := clampi(int(round(PROFILE_LOOK_M / ds)), 2, n / 3)
	for i in n:
		# 开放折线靠近末端时切线窗口会被截断到只剩一个点，方向无意义、量出来的半径是假的
		# （实测会量出 R≈7 m 的假弯，把所有分叉和单圈赛道都判不合格）。
		# 所以把窗口整体往里挪：i1 + k 永远不超过最后一个采样点。
		var i1 := i if is_closed else mini(i, n - 1 - k)
		var t1 := _tangent3(pts, is_closed, i1)
		var t2 := _tangent3(pts, is_closed, i1 + k)
		# Δθ 夹到 π：弧长超过半圈时切线转角会绕回，估算失效
		var dth := minf(t1.angle_to(t2), PI)
		radius[i] = PROFILE_LOOK_M / maxf(dth, 0.0005)
		# 坡度同理：开放折线最后一个点没有「下一个点」，改用前一个点
		var ia := i if is_closed else mini(i, n - 2)
		grade[i] = (pts[_idx(n, is_closed, ia + 1)].y - pts[ia].y) / ds
	# 窗口内取最小半径：偏保守，保证 AI 不会进弯才发现弯更急
	var smooth := PackedFloat32Array()
	smooth.resize(n)
	for i in n:
		var r := 1e9
		for j in range(-PROFILE_SMOOTH, PROFILE_SMOOTH + 1):
			r = minf(r, radius[_idx(n, is_closed, i + j)])
		smooth[i] = r
	return [smooth, grade]


## 赛道路面在采样点 index 处的法线（出生/复位时让车身对齐路面坡度用）
## 路面横向是平的（赛道压平只改高度不改横向），纵向坡度直接取剖面值。
func surface_normal(index: int) -> Vector3:
	return _normal_of(points, grade_profile, closed, index)


## 某条边某个采样点处的路面法线
func surface_normal_at(edge: int, local: int) -> Vector3:
	if edge == 0:
		return surface_normal(local)
	var e := branches[edge - 1]
	return _normal_of(e.points, e.grade, false, local)


## 最近一次查询命中的那个点的路面法线（地形网格按顶点取法线用）
func last_normal() -> Vector3:
	if last_local < 0:
		return Vector3.UP
	return surface_normal_at(last_edge, last_local)


static func _normal_of(pts: PackedVector3Array, grade: PackedFloat32Array, is_closed: bool, index: int) -> Vector3:
	var n := pts.size()
	if n == 0:
		return Vector3.UP
	var i := _idx(n, is_closed, index)
	var t := _tangent3(pts, is_closed, i)
	var g := 0.0
	if grade.size() == n:
		g = grade[i]
	return Vector3(-g * t.x, 1.0, -g * t.z).normalized()


# ================================================================ 折线工具

static func _polyline_length2(pts: PackedVector2Array, is_closed: bool) -> float:
	var n := pts.size()
	var segs := n if is_closed else maxi(n - 1, 0)
	var total := 0.0
	for i in segs:
		total += pts[i].distance_to(pts[(i + 1) % n])
	return total


static func _polyline_length3(pts: PackedVector3Array, is_closed: bool) -> float:
	var n := pts.size()
	var segs := n if is_closed else maxi(n - 1, 0)
	var total := 0.0
	for i in segs:
		var a := pts[i]
		var b := pts[(i + 1) % n]
		total += Vector2(a.x, a.z).distance_to(Vector2(b.x, b.z))
	return total


## 等距重采样（平面）。闭合：n 段；开放：n 点。
static func _resample2(dense: PackedVector2Array, spacing_step: float, is_closed: bool) -> PackedVector2Array:
	var m := dense.size()
	var segs := m if is_closed else maxi(m - 1, 1)
	var cum := PackedFloat32Array()
	cum.resize(segs + 1)
	cum[0] = 0.0
	for i in segs:
		cum[i + 1] = cum[i] + dense[i].distance_to(dense[(i + 1) % m])
	var total := cum[segs]
	var n := maxi(8, int(round(total / spacing_step)))
	var out := PackedVector2Array()
	out.resize(n)
	var j := 0
	var denom := float(n if is_closed else maxi(n - 1, 1))
	for i in n:
		var target := total * float(i) / denom
		while j < segs - 1 and cum[j + 1] < target:
			j += 1
		var seg := cum[j + 1] - cum[j]
		var f := 0.0 if seg <= 0.0001 else (target - cum[j]) / seg
		out[i] = dense[j].lerp(dense[(j + 1) % m], f)
	return out


## 等距重采样（3D），同时把「主线等效索引」一起插值过去。
## wrap_main：闭合路线首尾相接处「回到起点」时主线索引该取的值（= 主线点数）。
static func _resample3(dense: PackedVector3Array, dense_main: PackedFloat32Array, spacing_step: float,
		is_closed: bool, wrap_main: float, dense_extra := PackedFloat32Array()) -> Array:
	var m := dense.size()
	var segs := m if is_closed else maxi(m - 1, 1)
	var cum := PackedFloat32Array()
	cum.resize(segs + 1)
	cum[0] = 0.0
	for i in segs:
		var a := dense[i]
		var b := dense[(i + 1) % m]
		cum[i + 1] = cum[i] + Vector2(a.x, a.z).distance_to(Vector2(b.x, b.z))
	var total := cum[segs]
	var n := maxi(8, int(round(total / spacing_step)))
	var out := PackedVector3Array()
	var out_main := PackedFloat32Array()
	out.resize(n)
	out_main.resize(n)
	# 第三个通道（路面半宽）：跟着点列一起重采样。
	# 不给就返回空数组 —— 调用方看空数组就知道「没有逐点路宽」。
	var has_extra := dense_extra.size() == m
	var out_extra := PackedFloat32Array()
	if has_extra:
		out_extra.resize(n)
	var j := 0
	var denom := float(n if is_closed else maxi(n - 1, 1))
	for i in n:
		var target := total * float(i) / denom
		while j < segs - 1 and cum[j + 1] < target:
			j += 1
		var seg := cum[j + 1] - cum[j]
		var f := 0.0 if seg <= 0.0001 else (target - cum[j]) / seg
		out[i] = dense[j].lerp(dense[(j + 1) % m], f)
		var m0 := dense_main[j]
		var m1 := dense_main[(j + 1) % m]
		if is_closed and j == segs - 1:
			m1 = wrap_main
		out_main[i] = lerpf(m0, m1, f)
		if has_extra:
			out_extra[i] = lerpf(dense_extra[j], dense_extra[(j + 1) % m], f)
	return [out, out_main, out_extra]


## 暴力投影到一条折线上：返回 (路面高度, 距离)
static func _project_on(pts: PackedVector3Array, is_closed: bool, x: float, z: float) -> Vector2:
	var n := pts.size()
	var segs := n if is_closed else maxi(n - 1, 0)
	var best := 1e18
	var best_y := 0.0
	for i in segs:
		var a := pts[i]
		var b := pts[(i + 1) % n]
		var abx := b.x - a.x
		var abz := b.z - a.z
		var l2 := abx * abx + abz * abz
		var f := 0.0
		if l2 > 0.0001:
			f = clampf(((x - a.x) * abx + (z - a.z) * abz) / l2, 0.0, 1.0)
		var cx := a.x + abx * f
		var cz := a.z + abz * f
		var d := (cx - x) * (cx - x) + (cz - z) * (cz - z)
		if d < best:
			best = d
			best_y = lerpf(a.y, b.y, f)
	return Vector2(best_y, sqrt(best))


# ================================================================ 查询

func _rebuild_grid() -> void:
	_grid.clear()
	_near_cache.clear()
	_near_cache_wide.clear()
	_cell_seed.clear()
	_all.clear()
	_all_edge.clear()
	_all_local.clear()
	_all_main.clear()
	var ds := spacing()
	for i in points.size():
		_all.append(points[i])
		_all_edge.append(0)
		_all_local.append(i)
		_all_main.append(float(i))
	for b in branches.size():
		var e := branches[b]
		var m := e.points.size()
		for k in m:
			_all.append(e.points[k])
			_all_edge.append(b + 1)
			_all_local.append(k)
			_all_main.append(float(e.from_idx) + float(e.to_idx - e.from_idx) * float(k) / float(maxi(m - 1, 1)))
	for i in _all.size():
		var p := _all[i]
		var key := Vector2i(int(floor(p.x / _cell)), int(floor(p.z / _cell)))
		if _grid.has(key):
			var arr: PackedInt32Array = _grid[key]
			arr.append(i)
			_grid[key] = arr
		else:
			var arr2 := PackedInt32Array()
			arr2.append(i)
			_grid[key] = arr2
	# 里程基准：主线上 1 个采样点 = ds 米
	if ds <= 0.0:
		push_warning("TrackPath：赛道长度为 0")


func _set_last(g: int, d2: float) -> void:
	last_dist = sqrt(d2)
	last_point = _all[g]
	last_edge = _all_edge[g]
	last_local = _all_local[g]
	last_index = int(round(_all_main[g]))


## 查询离 (x,z) 最近的赛道采样点（主线 + 分叉），结果写入 last_*
func nearest(x: float, z: float) -> void:
	last_dist = 1e9
	last_index = -1
	last_edge = 0
	last_local = -1
	_qx = x
	_qz = z
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	var best := 1e9
	var best_i := -1
	for idx in _neighborhood(bi, bj):
		var p := _all[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
	if best_i >= 0:
		_set_last(best_i, best)


## 某个世界坐标处的「在路面上」权重（0 = 野地，1 = 路面）。
##
## 视觉和物理走的是**同一条边界**：
##   路面着色器按「横向偏移 |lateral| ≤ road_half_width」画柏油，
##   轮胎按这个权重插值摩擦系数（见 car.gd 的 _update_surface_grip）。
## 所以「看着是柏油」和「踩着是柏油」永远是同一件事。
##
## 边界在路面宽度之外 0.7 m 内淡出，跟着色器里
## `smoothstep(road_half_width, road_half_width + 0.7, |lateral|)` 是同一条，
## 路面边缘不会出现「柏油到一半突然变土路」。
##
## 主线和分叉一视同仁：路面全线统一成柏油，支线不再是土路。
func surface_weight_at(x: float, z: float) -> float:
	# 测试钩子：整体强制（见 surface_force 的注释）。正常运行时是 -1，走下面的查询。
	if surface_force >= 0.0:
		return surface_force
	# 最近点查询的结果是**共享状态**（last_* 是成员变量）。
	# 这里用完就还原，免得把别处的查询结果冲掉
	# （tire_marks / hud / main 的进度查询都靠它）。
	var s_index := last_index
	var s_edge := last_edge
	var s_local := last_local
	var s_dist := last_dist
	var s_qx := _qx
	var s_qz := _qz
	var s_lat := last_lateral
	var s_arc := last_arc
	var s_seg := last_seg
	var s_seg_f := last_seg_f
	var s_flat_y := last_flat_y
	var s_proj_dist := last_proj_dist
	nearest(x, z)
	# 离任何一条边（主线或分叉）都够远 → 不在路面上
	var out := 0.0
	if last_index >= 0:
		# 用**精确**的横向偏移（投影到折线），不是「到最近采样点的距离」——
		# 采样点间距 1.34 m，两者最多差 0.67 m。
		# 着色器那边用的是 ribbon 的横向 UV（精确值），
		# 这里要是用采样点的距离，柏油 / 野路的分界会跟画出来的那条线错开半米以上 ——
		# 变成「看着是柏油、踩着是土路」。
		#
		# 路面半宽**逐点变**（外置赛道的真实路宽）：
		# 判据必须用**当地**的半宽，否则 24 m 宽的路段只有中间 8 m 算柏油，
		# 剩下 16 m 明明看着是柏油，轮胎却按土路算 —— 视觉和物理对不上。
		project()
		var hw := half_width_at_edge(last_edge, last_local)
		out = 1.0 - smoothstep(hw, hw + 0.7, absf(last_lateral))
	last_index = s_index
	last_edge = s_edge
	last_local = s_local
	last_dist = s_dist
	_qx = s_qx
	_qz = s_qz
	last_lateral = s_lat
	last_arc = s_arc
	last_seg = s_seg
	last_seg_f = s_seg_f
	last_flat_y = s_flat_y
	last_proj_dist = s_proj_dist
	return clampf(out, 0.0, 1.0)


## 离 (x,z) 最近的**其它边**（不含 exclude_edge）有多远；3×3 邻域里没有就返回 1e9。
## 道具靠它避让分叉口：主线的护栏不能横在分叉的路上。
##
## 必须精确到**折线段**，不能只量到采样点：
##   采样点间距 1.34 m，而岔口两条路的夹角能到 45°（实测）——
##   这时候「到最近采样点」比「到折线」能差 1 m
##   （实测 desert#22222：采样点算 6.00 m，折线其实是 4.97 m）。
##   判据是「离另一条边 < 6 m 就让位」，差 1 m 就足以判反：
##   护栏被留在别的路的路面里（实测戳进路面 0.15 m），或者反过来留一道 0.98 m 的缝。
func dist_to_other(x: float, z: float, exclude_edge: int) -> float:
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	var neigh := _neighborhood(bi, bj)
	# 先用采样点粗筛：最近的那个采样点周围的折线段才可能是答案。
	# （点到折线的距离 ≥ 到采样点的距离 − 半段长，所以粗筛的下界是可靠的。）
	var rough := 1e9
	for idx in neigh:
		if _all_edge[idx] == exclude_edge:
			continue
		var p := _all[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < rough:
			rough = d2
	if rough > 1e8:
		return 1e9
	# 只查比粗筛结果近 2 m 以内的采样点：最近的那一段的两端
	# 离查询点最多再远 1.34 m（采样间距），所以 2 m 一定够。
	# （粗筛量的是**平方**距离，这里的阈值也得先还原成距离再平方。）
	var limit := (sqrt(rough) + 2.0) * (sqrt(rough) + 2.0)
	var best := 1e9
	var cur_edge := -1
	var cur_pts: PackedVector3Array = PackedVector3Array()
	for idx in neigh:
		var e := _all_edge[idx]
		if e == exclude_edge:
			continue
		var p := _all[idx]
		var dx := p.x - x
		var dz := p.z - z
		if dx * dx + dz * dz > limit:
			continue
		if e != cur_edge:
			cur_edge = e
			cur_pts = edge_points(e)
		var local := _all_local[idx]
		var n := cur_pts.size()
		for k: int in [local - 1, local]:
			if k < 0 or k >= n:
				continue
			var j := k + 1
			if j >= n:
				# 闭合主线要算上「最后一点接回第一点」那一段
				if e != 0 or not closed:
					continue
				j = 0
			var d2 := _point_seg_dist2(x, z, cur_pts[k], cur_pts[j])
			if d2 < best:
				best = d2
	return sqrt(best) if best < 1e8 else 1e9


## 点到线段的平方距离（XZ 平面）
static func _point_seg_dist2(px: float, pz: float, a: Vector3, b: Vector3) -> float:
	var abx := b.x - a.x
	var abz := b.z - a.z
	var l2 := abx * abx + abz * abz
	var t := 0.0
	if l2 > 1e-9:
		t = clampf(((px - a.x) * abx + (pz - a.z) * abz) / l2, 0.0, 1.0)
	var dx := px - (a.x + abx * t)
	var dz := pz - (a.z + abz * t)
	return dx * dx + dz * dz


## 取哈希格 (bi,bj) 的 3×3 邻域里所有采样点，顺序和原来逐格扫描完全一致。
##
## 同一个格子里的顶点邻域是固定的，缓存下来就不用每次都查 9 次字典：
## 离赛道远的点邻域里一个采样点都没有，原来那 9 次字典查找纯属白花时间，
## 而地形生成要为十万个顶点各查一次。
func _neighborhood(bi: int, bj: int, r: int = 1) -> PackedInt32Array:
	var cache := _near_cache if r == 1 else _near_cache_wide
	var key := Vector2i(bi, bj)
	if cache.has(key):
		return cache[key]
	var arr := PackedInt32Array()
	for dj in range(-r, r + 1):
		for di in range(-r, r + 1):
			var k2 := Vector2i(bi + di, bj + dj)
			if _grid.has(k2):
				arr.append_array(_grid[k2])
	cache[key] = arr
	return arr


## 最近点查询（带兜底展开）。
##
## nearest() 只查 3×3 哈希邻域（_cell = 16 m），
## 离赛道超过约 40 m 的点就查不到（last_index 保持 -1）。
## 地形生成要给**每个**顶点都算出赛道空间 UV，
## 查不到时这里向外逐圈扩搜，保证结果既精确又连续。
func nearest_full(x: float, z: float) -> void:
	nearest(x, z)
	if last_local >= 0:
		return
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	# 起点缓存按 8 m 细分：格子越小，「格子起点」与「顶点真正最近点」的偏差越小
	var ci := int(floor(x / _seed_cell))
	var cj := int(floor(z / _seed_cell))
	var cell := Vector2i(ci, cj)
	var seed_i := -1
	if _cell_seed.has(cell):
		seed_i = int(_cell_seed[cell])
	else:
		seed_i = _search_nearest(x, z, bi, bj)
		_cell_seed[cell] = seed_i
	if seed_i < 0:
		return
	_refine(x, z, seed_i)


## 在起点附近的采样点里精修出真正的最近点。
func _refine(x: float, z: float, seed_i: int) -> void:
	var n := _all.size()
	if seed_i < 0 or n < 3:
		last_dist = 1e9
		last_index = -1
		last_local = -1
		return
	var best := 1e9
	var best_i := seed_i
	var idx := seed_i - 16
	if idx < 0:
		idx += n
	for _k in 33:
		var p := _all[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
		idx += 1
		if idx >= n:
			idx = 0
	_set_last(best_i, best)


## 向外逐圈扩搜，直到「再往外一圈不可能有更近的点」为止
func _search_nearest(x: float, z: float, bi: int, bj: int) -> int:
	_search_best = 1e9
	_search_best_i = -1
	var r := 2
	while r < 64:
		for d in range(-r, r + 1):
			_try_cell(bi - r, bj + d, x, z)
			_try_cell(bi + r, bj + d, x, z)
		for d in range(-r + 1, r):
			_try_cell(bi + d, bj - r, x, z)
			_try_cell(bi + d, bj + r, x, z)
		if _search_best_i >= 0:
			# 分支定界：下一圈离查询点至少 (r-1)*_cell，
			# 只要它比当前最优还远，就可以收工了
			var ring_min := float(r - 1) * _cell
			if ring_min >= sqrt(_search_best):
				break
		r += 1
	return _search_best_i


## 看一个哈希格子里有没有比当前最优更近的采样点
func _try_cell(gx: int, gz: int, x: float, z: float) -> void:
	var key := Vector2i(gx, gz)
	if not _grid.has(key):
		return
	var arr: PackedInt32Array = _grid[key]
	for idx in arr:
		var p := _all[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < _search_best:
			_search_best = d2
			_search_best_i = idx


## 在最近采样点附近的两段折线上做精确投影。
##
## 除了路面高度，还会给出：
##   last_lateral —— 到路中心线的横向偏移（带符号，米）
##   last_arc     —— 沿主线的里程（米；分叉上的点按岔出点→并回点线性折算）
## 这两个量是「赛道空间 UV」的两个坐标：路面泥土贴图靠它们顺着赛道铺，
## 而不是顺着世界坐标铺（贴世界坐标时纹理相对车身会随赛道走向旋转）。
##
## 为什么不能直接用 nearest() 给的 last_point.y：
##   压平路面取的是「最近**采样点**的高度」，而采样点是离散的 —— 有纵坡的路段上，
##   横向偏移会让最近采样点的索引跳变（±1 就是 1.34 m），高度随之跳 1.34 × 坡度。
##   改成在折线上精确投影并沿线插值，路面横截面就是一个平面，没有台阶。
##
## 必须在 nearest() 之后调用（以 last_local 作为搜索起点）。
func project() -> void:
	var i := last_local
	if i < 0:
		last_lateral = 0.0
		last_arc = 0.0
		last_seg = 0
		last_seg_f = 0.0
		last_flat_y = 0.0
		return
	var pts := edge_points(last_edge)
	var n := pts.size()
	var edge_closed := last_edge == 0 and closed
	var best_d := 1e9
	var best_y := pts[i].y
	var best_lat := 0.0
	var best_seg := i
	var best_f := 0.0
	for k in 2:
		var seg := _idx(n, edge_closed, i - 1 + k)
		var a := pts[seg]
		var b := pts[_idx(n, edge_closed, seg + 1)]
		var ab := b - a
		ab.y = 0.0
		var l2 := ab.length_squared()
		var f := 0.0
		if l2 > 0.0001:
			var ap := Vector3(_qx - a.x, 0.0, _qz - a.z)
			f = clampf(ap.dot(ab) / l2, 0.0, 1.0)
		var cx := a.x + ab.x * f
		var cz := a.z + ab.z * f
		var d := (cx - _qx) * (cx - _qx) + (cz - _qz) * (cz - _qz)
		if d < best_d:
			best_d = d
			best_y = lerpf(a.y, b.y, f)
			best_seg = seg
			best_f = f
			var dir := Vector3(ab.x, 0.0, ab.z)
			if dir.length_squared() > 0.0001:
				dir = dir.normalized()
				var nrm := Vector3(-dir.z, 0.0, dir.x)
				best_lat = (Vector3(_qx - cx, 0.0, _qz - cz)).dot(nrm)
	last_flat_y = best_y
	last_lateral = best_lat
	last_seg = best_seg
	last_seg_f = best_f
	last_proj_dist = sqrt(best_d)
	last_arc = _arc_of(last_edge, float(best_seg) + best_f)


## 分叉口附近的路面高度：两条路在岔口处是**叠在一起**的，
## 各自按自己的中心线投影算高度的话，岔口那一段会留下台阶
## （实测 0.35 m：两条路有夹角，沿各自中心线投影到的位置差出两三米，
## 乘上 14% 的纵坡就是三十多厘米）。
##
## 做法：按「到两条中心线的距离差」在两条路之间过渡 —— 离哪条近就取哪条的高度，
## 中间按 smoothstep 摊开 ROAD_BLEND_HALF 的过渡带。
##
## 过渡带不能太窄：两条路在岔口附近相差 1~2 m（分叉在弯内侧时它跟不上主线的坡度），
## 摊在 8 m 宽的带子里路肩横坡就是 17~21%，摊到 18 m 才降到 15% 以内。
## 也不能太宽：再宽就会把路面平直区（半宽 4 m）也带歪。
##
## 另一条路快到 ROAD_BLEND_RANGE 时权重必须收到 0：最初这里是硬截断
## （> 15 m 直接不混合），结果路肩 4 m 处不混合、5 m 处突然混入 11% 的另一条路高度，
## 留下一道 0.25 m 的台阶（实测路面坡度 27%）。
##
## 必须在 project() 之后调用（用 last_flat_y / last_proj_dist 当最近那条路的结果）。
func flat_height_blended() -> float:
	if branches.is_empty() or last_local < 0:
		return last_flat_y
	# 最近那条路都已经在混合范围之外了，另一条路只会更远 —— 地形生成每个顶点都要问一次，
	# 这一句挡掉了八成的顶点
	if last_proj_dist >= ROAD_BLEND_RANGE:
		return last_flat_y
	var g := _nearest_other_g(_qx, _qz, last_edge)
	if g < 0:
		return last_flat_y
	var p1 := _project_at(_all_edge[g], _all_local[g])
	if p1.y >= ROAD_BLEND_RANGE:
		return last_flat_y
	# u = 0（两条路一样远）在正中，u = ±1 就完全是其中一条路
	var u := clampf((p1.y - last_proj_dist) / ROAD_BLEND_HALF, -1.0, 1.0)
	var t := 1.0 - smoothstep(-1.0, 1.0, u)
	# 另一条路在 ROAD_BLEND_HALF 之外时 u 已经饱和到 ±1（权重本来就是 0），
	# 这个收尾只是把「查不到另一条边」和「查到了但权重为 0」两种情况接成同一个值
	t *= 1.0 - smoothstep(ROAD_BLEND_HALF, ROAD_BLEND_RANGE, p1.y)
	return lerpf(last_flat_y, p1.x, t)


## 离 (x,z) 最近的**另一条边**上的采样点（全局下标）；5×5 邻域里没有就返回 -1
func _nearest_other_g(x: float, z: float, exclude_edge: int) -> int:
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	var best := 1e9
	var best_i := -1
	for idx in _neighborhood(bi, bj, 2):
		if _all_edge[idx] == exclude_edge:
			continue
		var p := _all[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
	return best_i


## 在 edge 这条边上、采样点 local 附近的两段折线上做精确投影，返回 (路面高度, 到中心线的距离)
func _project_at(edge: int, local: int) -> Vector2:
	var pts := edge_points(edge)
	var n := pts.size()
	var edge_closed := edge == 0 and closed
	var best_d := 1e18
	var best_y := pts[local].y
	for k in 2:
		var seg := _idx(n, edge_closed, local - 1 + k)
		var a := pts[seg]
		var b := pts[_idx(n, edge_closed, seg + 1)]
		var abx := b.x - a.x
		var abz := b.z - a.z
		var l2 := abx * abx + abz * abz
		var f := 0.0
		if l2 > 0.0001:
			f = clampf(((_qx - a.x) * abx + (_qz - a.z) * abz) / l2, 0.0, 1.0)
		var cx := a.x + abx * f
		var cz := a.z + abz * f
		var d := (cx - _qx) * (cx - _qx) + (cz - _qz) * (cz - _qz)
		if d < best_d:
			best_d = d
			best_y = lerpf(a.y, b.y, f)
	return Vector2(best_y, sqrt(best_d))


## 边上的「位置」（段号 + 段内比例）换算成主线里程
func _arc_of(edge: int, pos: float) -> float:
	var ds := spacing()
	if edge == 0:
		return pos * ds
	var e := branches[edge - 1]
	var m := e.points.size()
	return (float(e.from_idx) + float(e.to_idx - e.from_idx) * pos / float(maxi(m - 1, 1))) * ds


## 沿线方向的前进向量（XZ 平面，主线）
func tangent_at(index: int) -> Vector3:
	return _tangent3(points, closed, index)


## 行驶方向的**水平右向量**。
##
## 「右」按 Godot 的车体约定算：车头朝 -Z 时右手边是 +X。
## 推导：右 = 前方向 × 上（(fx,0,fz) × (0,1,0) = (-fz, 0, fx)）。
## 跟 AIDriver._probe_blocker 里的 right 是同一个算法 —— 两处必须一致，
## 否则「靠右」在 AI 那边和在发车那边会差个方向。
static func right_of(dir: Vector3) -> Vector3:
	var r := Vector3(-dir.z, 0.0, dir.x)
	if r.length_squared() < 1e-6:
		return Vector3.RIGHT
	return r.normalized()


## 某条边上第 i 个点的**逐点剖面值**（米）。
##
## 主线读自己的剖面；分叉没有自己的剖面 ——
## 按「岔出点 → 并回点」在主线的两个值之间插值。
##
## 用来让路面网格和护栏看同一份逐点数据（路宽变了，护栏也得跟着往外挪）。
func edge_profile_at(profile: PackedFloat32Array, edge: int, i: int, cnt: int,
		fallback: float) -> float:
	if profile.is_empty():
		return fallback
	if edge == 0:
		return profile[clampi(i, 0, profile.size() - 1)]
	var e: Edge = branches[edge - 1]
	var a := profile[clampi(e.from_idx, 0, profile.size() - 1)]
	var b := profile[clampi(e.to_idx, 0, profile.size() - 1)]
	var f := 0.0 if cnt <= 1 else float(i) / float(cnt - 1)
	return lerpf(a, b, f)


## 某条边上第 i 个点的**路面半宽**（米）。
##
## 主线读自己的剖面；分叉按「岔出点 → 并回点」在主线的两个值之间插值。
func half_width_at_edge(edge: int, local: int) -> float:
	if half_width_profile.is_empty():
		return ROAD_HALF_WIDTH
	var cnt := sample_count if edge == 0 else branches[edge - 1].points.size()
	return edge_profile_at(half_width_profile, edge, local, cnt, ROAD_HALF_WIDTH)


## 主线上某个采样点的**路面半宽**（米）。
##
## 逐点变化（NFS5 的真实路宽）时读剖面，否则恒定 ROAD_HALF_WIDTH。
## 剖面比点列短（重采样后可能对不齐）时按比例取最近的那一段。
func half_width_at(index: int) -> float:
	if half_width_profile.is_empty():
		return ROAD_HALF_WIDTH
	if index < 0:
		index = 0
	if index >= half_width_profile.size():
		index = half_width_profile.size() - 1
	return half_width_profile[index]


## 某个世界坐标处的**路面半宽**（米）：找最近的采样点，取它的半宽。
##
## 给「只知道自己在世界哪儿」的系统用（胎痕、小地图的门）。
func half_width_at_pos(x: float, z: float) -> float:
	if half_width_profile.is_empty():
		return ROAD_HALF_WIDTH
	nearest(x, z)
	if last_index < 0:
		return ROAD_HALF_WIDTH
	return half_width_at(last_index)


## 主线上某个采样点**靠右车道中心**的位置（中线往右挪 RIGHT_LANE_OFFSET）。
##
## 发车、复位、跳板这些「车该待的地方」都用它 —— 靠右行驶不是只在 AI 那里
## 挪一下，整条链路（车怎么发、往哪复位）都得在同一条车道上。
func lane_point(index: int) -> Vector3:
	if points.is_empty():
		return Vector3.ZERO
	var i := clampi(index, 0, points.size() - 1)
	return points[i] + right_of(tangent_at(i)) * RIGHT_LANE_OFFSET


## 把一条折线整体往「右」挪 RIGHT_LANE_OFFSET 米。
##
## 用来把 AI 走的那条路线推到右车道：
## 路线（TrackRoute）是 AI 真正追的那条线，挪过去「靠右行驶」就是自带的，
## AI 代码里不用再写一套横向偏移 —— 寻线、速度剖面、救援复位全都跟着挪。
static func shift_right(pts: PackedVector3Array, closed_loop: bool) -> PackedVector3Array:
	var out := PackedVector3Array()
	out.resize(pts.size())
	for i in pts.size():
		out[i] = pts[i] + right_of(_tangent3(pts, closed_loop, i)) * RIGHT_LANE_OFFSET
	return out


## 某条边上的前进向量（XZ 平面）
func tangent_at_edge(edge: int, local: int) -> Vector3:
	if edge == 0:
		return tangent_at(local)
	return _tangent3(branches[edge - 1].points, false, local)


## 沿赛道累计里程（用于名次与 AI 进度）
func distance_along(index: int) -> float:
	return spacing() * float(index)


## 从 index 出发向前查找最近采样点（主线；允许前进方向上的小幅回退）
func nearest_ahead(x: float, z: float, from_index: int, window: int = 60) -> int:
	var n := points.size()
	var best := 1e9
	var best_i := from_index
	for k in range(0, window):
		var idx := from_index + k
		if closed:
			idx = idx % n
		elif idx >= n:
			break
		var p := points[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
	return best_i
