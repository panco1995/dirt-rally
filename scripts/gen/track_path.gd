class_name TrackPath
extends RefCounted
## 闭合赛道：噪声扰动的环形控制点 -> Catmull-Rom 平滑 -> 等距重采样。
## 附带空间哈希，支持 O(1) 的"最近赛道点"查询（地形压平与 AI 寻线都依赖它）。

var points: PackedVector3Array = PackedVector3Array()   ## 等距采样点（闭合）
var sample_count: int = 0
var total_length: float = 0.0

## 最近点查询结果（避免每次返回 Dictionary 造成大量分配）
var last_dist: float = 1e9
var last_point: Vector3 = Vector3.ZERO
var last_index: int = -1

var _cell: float = 16.0
var _grid: Dictionary = {}
var _rng := RandomNumberGenerator.new()


static func _catmull(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var t2 := t * t
	var t3 := t2 * t
	return 0.5 * ((2.0 * p1)
		+ (-p0 + p2) * t
		+ (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
		+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3)


## 生成赛道。radius 为环形基准半径。
static func generate(field: TerrainField, p_seed: int, samples: int = 420, radius: float = 95.0) -> TrackPath:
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

	# 5) 取地形高度并沿赛道做环形平滑，保证路面平顺
	for i in out.size():
		out[i].y = field.base_height(out[i].x, out[i].z)
	for _pass in 3:
		var ys: Array[float] = []
		for i in out.size():
			var s := 0.0
			for k in range(-5, 6):
				s += out[(i + k + out.size()) % out.size()].y
			ys.append(s / 11.0)
		for i in out.size():
			out[i].y = ys[i]

	tp.points = PackedVector3Array(out)
	tp.sample_count = out.size()
	tp._rebuild_grid()
	return tp


func _rebuild_grid() -> void:
	_grid.clear()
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
	var bi := int(floor(x / _cell))
	var bj := int(floor(z / _cell))
	var best := 1e9
	var best_i := -1
	for dj in range(-1, 2):
		for di in range(-1, 2):
			var key := Vector2i(bi + di, bj + dj)
			if not _grid.has(key):
				continue
			var arr: PackedInt32Array = _grid[key]
			for idx in arr:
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
