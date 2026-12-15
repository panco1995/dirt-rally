class_name RouteField
extends RefCounted
## 路线派生的地形骨架：在**粗网格**上回答三个问题。
##
##   1) 这个点离路线多远（dist）—— 路肩、过渡带、崖壁都靠它分带
##   2) 最近那条路线在那儿有多高（elev）—— 地形跟着路线爬坡
##   3) 这个点在环线的外面还是里面（outside）—— 外面是崖，里面是内场
##
## 为什么用粗网格（4 m 一格）而不是逐格精确算：
##   1024 m 见方的地形有一百万格，逐格去查「最近路线点」要一百万次空间哈希查询，
##   加载会卡住。粗网格 256×256 = 6.5 万格，查完再双线性插值取用。
##   距离场在 4 m 网格上的误差约 ±1 m，而崖壁的坡度只有 0.3 m/m，
##   1 m 的误差换来 0.3 m 的高度差 —— 看不出来。
##
## 距离场用 8SSEDT（两遍倒角扫描）算，比 BFS 的菱形畸变小得多。

## 粗网格边长（米）
const CELL := 4.0

var dim := 0                 ## 网格边长（格数）
var origin := Vector2.ZERO   ## 网格左下角（世界坐标）
var cell := CELL             ## 格边长（米）
var dist := PackedFloat32Array()    ## 到路线的距离（米）
var elev := PackedFloat32Array()    ## 最近路线点的高程（米）
var halfw := PackedFloat32Array()   ## 最近路线点的**路面半宽**（米）
var outside := PackedByteArray()    ## 1 = 在环线外面，0 = 在里面
var _seed_best := PackedFloat32Array()  ## 每个格子里最近的那个种子有多近（塞种子时用）


## 建一张路线场。
##
## extent = 覆盖的世界边长（米，以原点为中心），cell = 粗网格边长。
static func build(path: TrackPath, extent: float, cell: float = CELL) -> RouteField:
	var rf := RouteField.new()
	rf.cell = cell
	rf.dim = maxi(int(extent / cell), 4)
	rf.origin = Vector2(-extent * 0.5, -extent * 0.5)
	var n := rf.dim * rf.dim
	rf.dist.resize(n)
	rf.elev.resize(n)
	rf.halfw.resize(n)
	rf.outside.resize(n)
	rf._seed_best.resize(n)
	for i in n:
		rf.dist[i] = 1e9
		rf.elev[i] = 0.0
		rf.halfw[i] = TrackPath.ROAD_HALF_WIDTH
		rf.outside[i] = 1
		rf._seed_best[i] = 1e9
	# 种子：路线上的采样点（主线 + 分叉）落进格子，距离 0，高程 = 路线高度
	#
	# 半宽一起种进去：地形要知道「路面边缘在哪」，
	# 崖壁 / 内场 / 噪声淡出都得从**路面边缘**往外算，
	# 不能拿固定值 —— 外置赛道的路宽是逐点变的（alps 是总宽 7.2~13.4 m）。
	for i in path.points.size():
		var p := path.points[i]
		rf._seed(p.x, p.z, p.y, path.half_width_at(i))
	for e: TrackPath.Edge in path.branches:
		for i in e.points.size():
			var p := e.points[i]
			rf._seed(p.x, p.z, p.y, path.half_width_at(i))
	rf._distance_transform()
	rf._fill_interior(path)
	return rf


## 往格子里塞一个种子。同一个格子可能有多个采样点（采样间距 1.34 m < 格边长 4 m），
## 留离格子中心最近的那个。
func _seed(x: float, z: float, y: float, hw: float) -> void:
	var i := int(floor((x - origin.x) / cell))
	var j := int(floor((z - origin.y) / cell))
	if i < 0 or j < 0 or i >= dim or j >= dim:
		return
	var k := j * dim + i
	var cx := origin.x + (float(i) + 0.5) * cell
	var cz := origin.y + (float(j) + 0.5) * cell
	var d := (cx - x) * (cx - x) + (cz - z) * (cz - z)
	# 同格多个采样点时留离格子中心最近的那个
	# （采样间距 1.34 m < 格边长 4 m，一格里能落两三个点）
	if d < _seed_best[k]:
		_seed_best[k] = d
		dist[k] = 0.0
		elev[k] = y
		halfw[k] = hw


## 两遍倒角扫描：距离 + 高程一起传播。
##
## 高程跟着「最近的那个种子」走（谁的改进最小就抄谁），
## 所以地形的高程基准就是**最近那条路的高度** —— 路在爬坡，地形跟着爬。
func _distance_transform() -> void:
	var w1 := cell
	var w2 := cell * 1.41421356
	# 正向：左 / 上 / 左上 / 右上
	for j in dim:
		for i in dim:
			var k := j * dim + i
			if i > 0:
				_try(k, k - 1, w1)
			if j > 0:
				_try(k, k - dim, w1)
				if i > 0:
					_try(k, k - dim - 1, w2)
				if i < dim - 1:
					_try(k, k - dim + 1, w2)
	# 反向：右 / 下 / 左下 / 右下
	for j in range(dim - 1, -1, -1):
		for i in range(dim - 1, -1, -1):
			var k := j * dim + i
			if i < dim - 1:
				_try(k, k + 1, w1)
			if j < dim - 1:
				_try(k, k + dim, w1)
				if i > 0:
					_try(k, k + dim - 1, w2)
				if i < dim - 1:
					_try(k, k + dim + 1, w2)


func _try(k: int, nk: int, w: float) -> void:
	var nd := dist[nk] + w
	if nd < dist[k]:
		dist[k] = nd
		elev[k] = elev[nk]
		halfw[k] = halfw[nk]


## 环线里面 / 外面：扫描线填充（奇偶规则）。
##
## 闭合环才有「里面」。开放路线（点到点）没有内外之分，
## 两边都当外面 —— 对点到点的越野赛道来说也说得通：路两边都是山坡。
func _fill_interior(path: TrackPath) -> void:
	var pts := path.points
	var n := pts.size()
	if n < 3 or not path.closed:
		return
	var xs := PackedFloat32Array()
	for j in dim:
		var z := origin.y + (float(j) + 0.5) * cell
		xs.clear()
		for i in n:
			var a := pts[i]
			var b := pts[(i + 1) % n]
			var az := a.z
			var bz := b.z
			if (az <= z and bz > z) or (bz <= z and az > z):
				var t := (z - az) / (bz - az)
				xs.append(a.x + t * (b.x - a.x))
		if xs.size() < 2:
			continue
		xs.sort()
		var k := 0
		while k + 1 < xs.size():
			var i0 := int(floor((xs[k] - origin.x) / cell))
			var i1 := int(ceil((xs[k + 1] - origin.x) / cell))
			i0 = clampi(i0, 0, dim - 1)
			i1 = clampi(i1, 0, dim - 1)
			for i in range(i0, i1 + 1):
				outside[j * dim + i] = 0
			k += 2


## 取一个点的路线信息：(到路线的距离, 路线高程, 是否外侧 1/0)。
##
## 距离和高程双线性插值；内外侧取最近的那一格（它是二值的，插值没意义）。
func sample(x: float, z: float) -> Vector3:
	var fx := (x - origin.x) / cell - 0.5
	var fz := (z - origin.y) / cell - 0.5
	var i := int(floor(fx))
	var j := int(floor(fz))
	var tx := fx - float(i)
	var tz := fz - float(j)
	i = clampi(i, 0, dim - 1)
	j = clampi(j, 0, dim - 1)
	var i1 := mini(i + 1, dim - 1)
	var j1 := mini(j + 1, dim - 1)
	var k00 := j * dim + i
	var k10 := j * dim + i1
	var k01 := j1 * dim + i
	var k11 := j1 * dim + i1
	var d := lerpf(lerpf(dist[k00], dist[k10], tx), lerpf(dist[k01], dist[k11], tx), tz)
	var e := lerpf(lerpf(elev[k00], elev[k10], tx), lerpf(elev[k01], elev[k11], tx), tz)
	return Vector3(d, e, float(outside[k00]))


## 取一个点的**当地路面半宽**（米）。
##
## 地形要靠它知道「路面边缘在哪」：崖壁、内场下沉、噪声淡出
## 都得从路面边缘往外算，不能拿固定距离 —— 外置赛道的路有 12~36 m 宽。
func sample_hw(x: float, z: float) -> float:
	var fx := (x - origin.x) / cell - 0.5
	var fz := (z - origin.y) / cell - 0.5
	var i := int(floor(fx))
	var j := int(floor(fz))
	var tx := fx - float(i)
	var tz := fz - float(j)
	i = clampi(i, 0, dim - 1)
	j = clampi(j, 0, dim - 1)
	var i1 := mini(i + 1, dim - 1)
	var j1 := mini(j + 1, dim - 1)
	var k00 := j * dim + i
	var k10 := j * dim + i1
	var k01 := j1 * dim + i
	var k11 := j1 * dim + i1
	return lerpf(lerpf(halfw[k00], halfw[k10], tx), lerpf(halfw[k01], halfw[k11], tx), tz)
