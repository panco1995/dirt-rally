class_name TrackPath
extends RefCounted
## 闭合赛道：噪声扰动的环形控制点 -> Catmull-Rom 平滑 -> 等距重采样。
## 附带空间哈希，支持 O(1) 的"最近赛道点"查询（地形压平与 AI 寻线都依赖它）。

var points: PackedVector3Array = PackedVector3Array()   ## 等距采样点（闭合）
var sample_count: int = 0
var total_length: float = 0.0
var radius_profile := PackedFloat32Array()   ## 每个采样点的局部弯道半径 (m)
var grade_profile := PackedFloat32Array()    ## 每个采样点的纵向坡度 (dy/ds)

## 最近点查询结果（避免每次返回 Dictionary 造成大量分配）
var last_dist: float = 1e9
var last_point: Vector3 = Vector3.ZERO
var last_index: int = -1

## 折线精确投影的结果（project() 填写）
var last_lateral: float = 0.0   ## 到赛道中心线的横向偏移（米，带符号）
var last_arc: float = 0.0       ## 沿赛道的里程（米，0~total_length）
var last_seg: int = 0           ## 投影落在哪一段折线上
var last_seg_f: float = 0.0     ## 投影在段内的比例 [0,1]
var last_flat_y: float = 0.0    ## 投影点的路面高度

var _cell: float = 16.0
var _seed_cell: float = 8.0   ## 兜底搜索的起点缓存粒度
var _grid: Dictionary = {}
var _cell_seed: Dictionary = {}   ## Vector2i -> int（每个格子的最近采样点，作精修起点）
var _search_best := 1e9
var _search_best_i := -1
var _qx := 0.0      ## 最近点查询的 x（供 flat_height() 做精确投影）
var _qz := 0.0      ## 最近点查询的 z
var _rng := RandomNumberGenerator.new()


static func _catmull(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var t2 := t * t
	var t3 := t2 * t
	return 0.5 * ((2.0 * p1)
		+ (-p0 + p2) * t
		+ (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
		+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3)


## 生成赛道的**平面走向**（x,z 折线 + 总长），不含高度。
##
## 为什么单独拆出来：菜单里的地图预览只要路线形状。
## 高度那一段（取地形 + 削坡 POCS 迭代）要 60~90 ms，而路线形状
## 只跟 seed 和 radius 有关 —— field 在生成里只被用来取高度，
## 路线本身是纯几何。
##
## 所以预览和正式生成走的是**同一套**代码，形状必然一致，
## 不会出现「预览画的和实际跑的不是一个赛道」。
##
## 返回 {"points": PackedVector3Array, "length": float}
static func generate_outline(p_seed: int, samples: int = 420, radius: float = 95.0) -> Dictionary:
	var tp := TrackPath.new()
	tp._rng.seed = p_seed
	var rng := tp._rng

	# 1) 环形控制点
	var ctrl_count := 14
	var ctrl: Array[Vector3] = []
	for i in ctrl_count:
		var ang := TAU * float(i) / float(ctrl_count)
		var radial := radius * (1.0 + rng.randf_range(-0.24, 0.24) + 0.12 * sin(ang * 3.0 + float(p_seed % 7)))
		ctrl.append(Vector3(cos(ang) * radial, 0.0, sin(ang) * radial))

	# 2) 控制点平滑（环形）
	for _pass in 2:
		var smoothed: Array[Vector3] = []
		for i in ctrl_count:
			var prev := ctrl[(i - 1 + ctrl_count) % ctrl_count]
			var cur := ctrl[i]
			var nxt := ctrl[(i + 1) % ctrl_count]
			smoothed.append((prev + cur * 2.0 + nxt) * 0.25)
		ctrl = smoothed

	# 3) Catmull-Rom 加密
	var dense: Array[Vector3] = []
	var sub := 12
	for i in ctrl_count:
		var p0 := ctrl[(i - 1 + ctrl_count) % ctrl_count]
		var p1 := ctrl[i]
		var p2 := ctrl[(i + 1) % ctrl_count]
		var p3 := ctrl[(i + 2) % ctrl_count]
		for s in sub:
			dense.append(_catmull(p0, p1, p2, p3, float(s) / float(sub)))

	# 4) 等距重采样
	var cum := PackedFloat32Array()
	cum.append(0.0)
	for i in dense.size():
		var a := dense[i]
		var b := dense[(i + 1) % dense.size()]
		cum.append(cum[i] + a.distance_to(b))
	var length := cum[dense.size()]
	tp.total_length = length
	var out: Array[Vector3] = []
	for i in samples:
		var target := length * float(i) / float(samples)
		var j := 0
		while j < dense.size() - 1 and cum[j + 1] < target:
			j += 1
		var seg := cum[j + 1] - cum[j]
		var f := 0.0 if seg <= 0.0001 else (target - cum[j]) / seg
		out.append(dense[j].lerp(dense[(j + 1) % dense.size()], f))

	return {"points": PackedVector3Array(out), "length": length}


## 生成赛道。radius 为环形基准半径。
static func generate(field: TerrainField, p_seed: int, samples: int = 420, radius: float = 95.0, max_grade: float = DEFAULT_MAX_GRADE) -> TrackPath:
	var tp := TrackPath.new()
	var outline := generate_outline(p_seed, samples, radius)
	var out: Array[Vector3] = []
	var pts: PackedVector3Array = outline["points"]
	for p in pts:
		out.append(p)
	var length: float = outline["length"]
	tp.total_length = length

	# 5) 取地形高度并整形纵向剖面
	#    直接继承地形起伏的话，实测最大坡度会到 16.9%~29.7%（基准半径 95 m 的 10 张图），
	#    28% 的坡相当于 15.6 度仰角，是悬崖不是赛道，玩家会直接飞出赛道。
	#    这里把坡度硬限制在上限内。
	var ys := PackedFloat32Array()
	ys.resize(out.size())
	for i in out.size():
		ys[i] = field.base_height(out[i].x, out[i].z)
	var ds := length / float(samples)
	ys = _shape_profile(ys, ds, max_grade)
	for i in out.size():
		out[i].y = ys[i]

	tp.points = PackedVector3Array(out)
	tp.sample_count = out.size()
	tp._rebuild_grid()
	tp.build_profiles()
	return tp


## 纵向剖面整形：把坡度限制在 max_grade 以内，同时保住起伏性格。
##
## 思路照搬道路设计的竖曲线：
##   1) 去均值 + 环形盒式模糊：高频起伏是坡度超标的主因，先压掉
##   2) 迭代削坡（POCS）：只对超出坡度上限的相邻两点做对冲修正，其余起伏原样保留
##   3) 末尾整体缩放：削坡是「就地削」，环形赛道要求「上坡总高 = 下坡总高」，
##      小半径赛道（环短、跨越的地形起伏大）几何上就做不到 12%，
##      只能整体压低起伏幅度 —— 缩放会同比缩小坡度。
##
## 为什么第 3 步只做一次、且放在最后：
##   实测（10 个随机种子）先削坡再缩放，比「削坡→缩放→再平滑→再削坡→再缩放」
##   的平均挖填量小 15%~30%（0.39~1.06 m vs 0.41~1.44 m），
##   最大偏离也小（3.89 m vs 4.51 m）—— 路面更贴合自然地形，路基更自然。
static func _shape_profile(src: PackedFloat32Array, ds: float, max_grade: float) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	# 去均值，避免整形时整体漂移
	var mean := 0.0
	for v in y:
		mean += v
	mean /= float(maxi(n, 1))
	for i in n:
		y[i] -= mean
	y = _smooth_circular(y, 7, 3)
	# 削坡只改变局部坡度、不改变起伏总幅度：这是让路面尽量贴合地形的关键
	y = _limit_grade(y, ds, max_grade, 3000)
	# 削坡收敛后仍有零点几个百分点的残差，用一次整体缩放精确压到上限
	y = _scale_to_grade(y, ds, max_grade)
	for i in n:
		y[i] += mean
	return y


## 整体缩放剖面，使最大坡度不超过上限
static func _scale_to_grade(src: PackedFloat32Array, ds: float, max_grade: float) -> PackedFloat32Array:
	var n := src.size()
	var max_g := 0.0
	for i in n:
		var j := (i + 1) % n
		max_g = maxf(max_g, absf(src[j] - src[i]) / maxf(ds, 0.0001))
	if max_g <= max_grade or max_g < 0.0001:
		return src
	var k := max_grade / max_g
	var out := src.duplicate()
	for i in n:
		out[i] *= k
	return out


## 环形盒式模糊（radius = 窗口半径，passes = 迭代次数）
static func _smooth_circular(src: PackedFloat32Array, radius: int, passes: int) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	var width := radius * 2 + 1
	for _p in passes:
		var tmp := PackedFloat32Array()
		tmp.resize(n)
		for i in n:
			var s := 0.0
			for k in range(-radius, radius + 1):
				s += y[(i + k + n * 2) % n]
			tmp[i] = s / float(width)
		y = tmp
	return y


## 迭代削坡：超出坡度上限的相邻两点各让一半，把超出的高度摊给邻居。
## 逐点对冲 + 反复迭代会收敛到「处处不超坡度」的剖面，且整体高度基本不变。
static func _limit_grade(src: PackedFloat32Array, ds: float, max_grade: float, iterations: int) -> PackedFloat32Array:
	var n := src.size()
	var y := src.duplicate()
	var max_dy := max_grade * ds
	for _it in iterations:
		var worst := 0.0
		for i in n:
			var j := (i + 1) % n
			var dy := y[j] - y[i]
			var over := absf(dy) - max_dy
			if over > 0.0:
				var fix := over * 0.5
				if dy > 0.0:
					y[i] += fix
					y[j] -= fix
				else:
					y[i] -= fix
					y[j] += fix
				worst = maxf(worst, over)
		if worst < 0.0002:
			break
	return y


## 计算局部弯道半径与纵向坡度剖面（AI 物理限速用）。
##
## 半径用「切线转角法」：圆弧上切线转过的角 = 弧长 / 半径，对圆弧是精确的，
## 所以 R = 基准弧长 / Δθ。对直道 Δθ→0，R→∞，正好表示"没有弯"。
const DEFAULT_MAX_GRADE := 0.10  ## 赛道最大纵坡（10%）。门禁上限是 12%，留一点余量。
const PROFILE_LOOK_M := 18.0    ## 半径估计的基线弧长（m）
const PROFILE_SMOOTH := 5       ## 半径剖面平滑窗口半径（采样点）


## 建立半径与坡度剖面
func build_profiles() -> void:
	var n := points.size()
	if n < 8:
		return
	var ds := total_length / float(n)
	var k := clampi(int(round(PROFILE_LOOK_M / ds)), 2, n / 3)
	radius_profile.resize(n)
	grade_profile.resize(n)
	for i in n:
		var t1 := tangent_at(i)
		var t2 := tangent_at((i + k) % n)
		# Δθ 夹到 π：弧长超过半圆时切线转角会绕回，估算失效
		var dth := minf(t1.angle_to(t2), PI)
		radius_profile[i] = PROFILE_LOOK_M / maxf(dth, 0.0005)
		var a := points[i]
		var b := points[(i + 1) % n]
		grade_profile[i] = (b.y - a.y) / ds
	# 窗口内取最小半径：偏保守，保证 AI 不会进弯才发现弯更急
	var smooth := PackedFloat32Array()
	smooth.resize(n)
	for i in n:
		var r := 1e9
		for j in range(-PROFILE_SMOOTH, PROFILE_SMOOTH + 1):
			r = minf(r, radius_profile[(i + j + n) % n])
		smooth[i] = r
	radius_profile = smooth


## 赛道路面在采样点 index 处的法线（出生/复位时让车身对齐路面坡度用）
## 路面横向是平的（赛道压平只改高度不改横向），纵向坡度直接取剖面值。
func surface_normal(index: int) -> Vector3:
	var n := points.size()
	if n == 0:
		return Vector3.UP
	var i := index % n
	var t := tangent_at(i)
	var g := 0.0
	if not grade_profile.is_empty():
		g = grade_profile[i]
	return Vector3(-g * t.x, 1.0, -g * t.z).normalized()


## 在最近采样点附近的两段折线上做精确投影。
##
## 除了路面高度，还会给出：
##   last_lateral —— 到赛道中心线的横向偏移（带符号，米）
##   last_arc     —— 沿赛道的里程（米）
## 这两个量是「赛道空间 UV」的两个坐标：路面泥土贴图靠它们顺着赛道铺，
## 而不是顺着世界坐标铺（贴世界坐标时纹理相对车身会随赛道走向旋转）。
##
## 为什么不能直接用 nearest() 给的 last_point.y：
##   压平路面取的是「最近**采样点**的高度」，而采样点是离散的 —— 有纵坡的路段上，
##   横向偏移会让最近采样点的索引跳变（±1 就是 1.34 m），高度随之跳 1.34 × 坡度。
##   10% 坡度下横跨车宽 1.84 m 能出现 0.26 m 的台阶，
##   底盘前下角会插进路面 → 车被钉死（实测连 6000 N 的直接推力都推不动）。
##   改成在折线上精确投影并沿线插值，路面横截面就是一个平面，没有台阶。
##
## 必须在 nearest() 之后调用（以 last_index 作为搜索起点）。
func project() -> void:
	var i := last_index
	var n := points.size()
	if i < 0 or n < 3:
		last_lateral = 0.0
		last_arc = 0.0
		last_seg = 0
		last_seg_f = 0.0
		last_flat_y = 0.0
		return
	var best_d := 1e9
	var best_y := points[i].y
	var best_lat := 0.0
	var best_seg := i
	var best_f := 0.0
	for k in 2:
		var seg := ((i - 1 + k) % n + n) % n
		var a := points[seg]
		var b := points[(seg + 1) % n]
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
			# 横向偏移：投影点沿赛道法线的有符号距离
			var dir := Vector3(ab.x, 0.0, ab.z)
			if dir.length_squared() > 0.0001:
				dir = dir.normalized()
				var nrm := Vector3(-dir.z, 0.0, dir.x)
				best_lat = (Vector3(_qx - cx, 0.0, _qz - cz)).dot(nrm)
	last_flat_y = best_y
	last_lateral = best_lat
	last_seg = best_seg
	last_seg_f = best_f
	# 里程：采样点等距，所以段号 + 段内比例 就是沿赛道的弧长
	var ds := total_length / float(maxi(sample_count, 1))
	last_arc = (float(best_seg) + best_f) * ds


## 精确投影后的路面高度。
## 只算高度，不算横向偏移与里程 —— 地形高度场每帧要算十万次，能省一半就省一半。
func flat_height() -> float:
	var i := last_index
	var n := points.size()
	if i < 0 or n < 3:
		return 0.0
	var best_d := 1e9
	var best_y := points[i].y
	for k in 2:
		var seg := ((i - 1 + k) % n + n) % n
		var a := points[seg]
		var b := points[(seg + 1) % n]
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
	return best_y


func _rebuild_grid() -> void:
	_grid.clear()
	_near_cache.clear()
	for i in points.size():
		var p := points[i]
		var key := Vector2i(int(floor(p.x / _cell)), int(floor(p.z / _cell)))
		if _grid.has(key):
			var arr: PackedInt32Array = _grid[key]
			arr.append(i)
			_grid[key] = arr
		else:
			var arr2 := PackedInt32Array()
			arr2.append(i)
			_grid[key] = arr2


## 查询离 (x,z) 最近的赛道采样点，结果写入 last_dist / last_point / last_index
func nearest(x: float, z: float) -> void:
	last_dist = 1e9
	last_index = -1
	_qx = x
	_qz = z
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	var best := 1e9
	var best_i := -1
	for idx in _neighborhood(bi, bj):
		var p := points[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
	if best_i >= 0:
		last_dist = sqrt(best)
		last_index = best_i
		last_point = points[best_i]


## 取哈希格 (bi,bj) 的 3×3 邻域里所有采样点，顺序和原来逐格扫描完全一致。
##
## 同一个格子里的顶点邻域是固定的，缓存下来就不用每次都查 9 次字典：
## 离赛道远的点邻域里一个采样点都没有，原来那 9 次字典查找纯属白花时间，
## 而地形生成要为十万个顶点各查一次。
var _near_cache := {}


func _neighborhood(bi: int, bj: int) -> PackedInt32Array:
	var key := Vector2i(bi, bj)
	if _near_cache.has(key):
		return _near_cache[key]
	var arr := PackedInt32Array()
	for dj in range(-1, 2):
		for di in range(-1, 2):
			var k2 := Vector2i(bi + di, bj + dj)
			if _grid.has(k2):
				arr.append_array(_grid[k2])
	_near_cache[key] = arr
	return arr


## 最近点查询（带兜底展开）。
##
## nearest() 只查 3×3 哈希邻域（_cell = 16 m），
## 离赛道超过约 40 m 的点就查不到（last_index 保持 -1）。
## 地形生成要给**每个**顶点都算出赛道空间 UV，
## 查不到时这里向外逐圈扩搜，保证结果既精确又连续。
##
## 扩搜按「哈希格子」缓存一次起点，再在起点附近精修：
## 同一个 16 m 格子里的顶点，最近的采样点最多差十几个，
## 所以每个顶点只要在 33 个采样点里扫一遍就行。
## 逐顶点做完整扩搜会让地形生成多花 1 秒以上。
##
## 只在世界生成时用；AI / 物理那条路径仍然走 nearest()，
## 因为那里的点本来就贴着赛道，兜底搜索纯属浪费。
func nearest_full(x: float, z: float) -> void:
	nearest(x, z)
	if last_index >= 0:
		return
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	# 起点缓存按 8 m 细分：格子越小，「格子起点」与「顶点真正最近点」的偏差越小，
	# 精修时需要扫的采样点也越少（远近处的总耗时差一倍）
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
##
## 窗口固定 16 个采样点（≈21 m）：同一个 8 m 格子里，
## 两个顶点各自的最近采样点最多差十几个（赛道最紧弯 R≈18 m，
## 偏移 d 造成的弧长差约 sqrt(2*d*R)≈20 m）。
## 这里不能用「弧长半宽 > 最优距离」来提前收工——
## 闭合赛道会绕回来，弧长远不代表空间上更远，那样窗口会一路翻倍。
func _refine(x: float, z: float, seed_i: int) -> void:
	var n := points.size()
	if seed_i < 0 or n < 3:
		last_dist = 1e9
		last_index = -1
		return
	var best := 1e9
	var best_i := seed_i
	# 索引自己往前走，不要每轮调 posmod()：
	# 十万顶点 × 33 次的函数调用就是上百毫秒。
	var idx := seed_i - 16
	if idx < 0:
		idx += n
	for _k in 33:
		var p := points[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
		idx += 1
		if idx >= n:
			idx = 0
	last_dist = sqrt(best)
	last_index = best_i
	last_point = points[best_i]


## 向外逐圈扩搜，直到「再往外一圈不可能有更近的点」为止
func _search_nearest(x: float, z: float, bi: int, bj: int) -> int:
	_search_best = 1e9
	_search_best_i = -1
	var r := 2
	while r < 64:
		# 只扫这一圈的方环（4 条边），不要扫整块方阵：
		# 方阵写法会白扫 3 倍格子。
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
		var p := points[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < _search_best:
			_search_best = d2
			_search_best_i = idx


## 沿线方向的前进向量（XZ 平面）
func tangent_at(index: int) -> Vector3:
	var n := points.size()
	var a := points[(index - 1 + n) % n]
	var b := points[(index + 1) % n]
	var t := b - a
	t.y = 0.0
	if t.length_squared() < 0.0001:
		return Vector3.FORWARD
	return t.normalized()


## 沿赛道累计里程（用于名次与 AI 进度）
func distance_along(index: int) -> float:
	return total_length * float(index) / float(sample_count)


## 从 index 出发向前查找最近采样点（AI 用，允许前进方向上的小幅回退）
func nearest_ahead(x: float, z: float, from_index: int, window: int = 60) -> int:
	var n := points.size()
	var best := 1e9
	var best_i := from_index
	for k in range(0, window):
		var idx := (from_index + k) % n
		var p := points[idx]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = idx
	return best_i
