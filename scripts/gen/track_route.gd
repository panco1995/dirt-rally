class_name TrackRoute
extends RefCounted
## 一条**摊平的**具体路线：主线 + 选定的分叉，重采样成一条等距折线。
##
## AI 只认这个：寻线、速度剖面、救援都跟「赛道有没有分叉」无关 ——
## 每台 AI 在开赛时挑好走哪几条分叉，拿到的就是一条普通折线。
## `main_index` 把路线上的每个点换算回主线索引，名次和进度仍然在主线口径上比较。

var points := PackedVector3Array()
var sample_count := 0
var total_length := 0.0
var closed := true
var radius_profile := PackedFloat32Array()
var grade_profile := PackedFloat32Array()
var main_index := PackedFloat32Array()   ## 每个采样点对应的主线索引（浮点）
var main_count := 0                       ## 主线采样点数


func spacing() -> float:
	return total_length / float(sample_count if closed else maxi(sample_count - 1, 1))


## 沿线方向的前进向量（XZ 平面）
func tangent_at(index: int) -> Vector3:
	return TrackPath._tangent3(points, closed, index)


## 路面法线（出生 / 救援时让车身对齐坡度）
func surface_normal(index: int) -> Vector3:
	return TrackPath._normal_of(points, grade_profile, closed, index)


## 全路线扫描找最近采样点（开赛时定位车在哪，救援 / 测试也用它）
func nearest(x: float, z: float) -> int:
	var n := points.size()
	var best := 1e18
	var best_i := 0
	for i in n:
		var p := points[i]
		var dx := p.x - x
		var dz := p.z - z
		var d2 := dx * dx + dz * dz
		if d2 < best:
			best = d2
			best_i = i
	return best_i


## 从 index 出发向前找最近采样点（允许前进方向上的小幅回退）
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


## 当前采样点对应的主线进度（0~1）
func progress_of(index: int) -> float:
	if sample_count == 0:
		return 0.0
	return main_index[clampi(index, 0, sample_count - 1)] / float(maxi(main_count, 1))
