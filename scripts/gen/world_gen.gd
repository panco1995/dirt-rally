class_name WorldGen
extends RefCounted
## 世界生成：地形网格 / 高度场碰撞 / 赛道带 / 小地图贴图，全部代码生成。

const ROAD_HALF_WIDTH := TrackPath.ROAD_HALF_WIDTH   ## 路面平直区半宽（唯一出处）
## 路面边缘往外多宽，过渡带才过渡到自然地形（米）。
##
## ⚠️ 原来写死成「离中线 15 m」—— 那是按 4 m 半宽的路算的。
## 路宽逐点变之后（NFS5 的高速 36 m 宽），过渡带必须跟着路宽往外挪，
## 否则路面边缘直接怼在自然地形上，路肩边缘会跳一下。
const ROAD_FEATHER := 11.0        ## 路面边缘 → 自然地形的过渡带宽度
static func height_at(field: TerrainField, path: TrackPath, x: float, z: float) -> float:
	return _height_at(field, path, x, z)

## 用射线取「真实碰撞面」的高度。
##
## 为什么不能直接用 sample_height()：那张高度网格只是角点采样，
## Jolt 的高度场碰撞面是逐格三角化的，网格双线性插值在斜坡和台阶处
## 会比真实面低几厘米到二十几厘米。车按那个高度放下去就是「出生即陷进地里」，
## 悬架压死、车身侧倾、底盘角插进路面 —— 满油门甚至 6000 N 直接推力都推不动。
static func ground_y_ray(space: PhysicsDirectSpaceState3D, x: float, z: float,
		exclude: Array[RID] = []) -> float:
	if space == null:
		return NAN
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(x, 80.0, z), Vector3(x, -80.0, z))
	# 必须排除车辆自己：射线会先打到车顶，量到的就不是地面了
	q.exclude = exclude
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return NAN
	return float(hit["position"].y)

## 放置车辆用的地面高度：优先用射线取真实碰撞面，射线不可用时退回网格插值
static func place_height(space: PhysicsDirectSpaceState3D, heights: PackedFloat32Array,
		res: int, world_size: float, x: float, z: float, exclude: Array[RID] = []) -> float:
	var y := ground_y_ray(space, x, z, exclude)
	if is_nan(y):
		y = sample_height(heights, res, world_size, x, z)
	return y

## 单点高度：自然地形 + 赛道压平
static func _height_at(field: TerrainField, path: TrackPath, x: float, z: float) -> float:
	var base := field.base_height(x, z)
	path.nearest(x, z)
	# 路面半宽**逐点变**（外置赛道的真实路宽）：压平的范围要跟着当地半宽走，
	# 否则 24 m 宽的路段只有中间 8 m 是平的，两侧的路肩会塌进路面里。
	# 过渡带是「路面边缘往外 ROAD_FEATHER 米」，同样跟着半宽走。
	var hw := path.half_width_at_edge(path.last_edge, path.last_local)
	if path.last_dist > hw + ROAD_FEATHER:
		return base
	# 路面高度用「折线精确投影 + 沿线插值」，不是最近采样点的离散高度。
	# 否则有纵坡的路段上，横向偏移会让最近采样点跳索引，路面出现台阶，
	# 底盘前下角会插进路面把车钉死（详见 TrackPath.project 的注释）。
	# 分叉口那一段还要把两条路的路面高度混起来（详见 flat_height_blended）。
	path.project()
	var flat := path.flat_height_blended()
	# 距离用**投影到折线**的精确值，不是「到最近采样点的距离」——
	# 采样点间距 1.34 m，两者最多差 0.67 m：
	# 用采样点的距离，路面边缘（离中线 hw）会算成 hw + 0.6，
	# 于是路肩从路面边缘就开始往下掉 —— 宽路段的中间会塌出一道坎。
	var d := path.last_proj_dist
	if d <= hw:
		return flat
	var t := (d - hw) / maxf(ROAD_FEATHER, 0.01)
	t = t * t * (3.0 - 2.0 * t)
	# 注意方向：t=0 是赛道边缘（= flat），t=1 是过渡带末端（= base）。
	# 写成 lerpf(base, flat, t) 会在路边留下 1 米多高的垂直悬崖，车会卡死在坎上。
	return lerpf(flat, base, t)
static func build_heightfield(field: TerrainField, path: TrackPath, world_size: float) -> Dictionary:
	var half := world_size * 0.5
	var res := int(world_size) + 1
	var heights := PackedFloat32Array()
	heights.resize(res * res)
	for j in res:
		var z := -half + float(j)
		for i in res:
			var k := j * res + i
			var x := -half + float(i)
			var base := field.base_height(x, z)
			# 离赛道很远的点 nearest() 的 3×3 哈希邻域查不到，
			# 必须扩圈兜底（nearest_full），否则这些点的高度算错。
			path.nearest_full(x, z)
			var flat := base
			# 路面半宽逐点变：压平范围跟当地半宽走
			var hw := path.half_width_at_edge(path.last_edge, path.last_local)
			var d := path.last_dist
			if path.last_local >= 0:
				# 精确折线投影：路面高度 + 横向偏移 + 沿赛道里程
				path.project()
				# 分叉口那一段要把两条路的路面高度混起来，否则岔口处会有台阶
				flat = path.flat_height_blended()
				# 距离用投影的精确值（见 _height_at 的注释）
				d = path.last_proj_dist
			if d <= hw:
				heights[k] = flat
			elif d < hw + ROAD_FEATHER:
				var t := (d - hw) / maxf(ROAD_FEATHER, 0.01)
				t = t * t * (3.0 - 2.0 * t)
				# 注意方向：t=0 是赛道边缘（= flat），t=1 是过渡带末端（= base）。
				# 写成 lerpf(base, flat, t) 会在路边留下 1 米多高的垂直悬崖，车会卡死在坎上。
				heights[k] = lerpf(flat, base, t)
			else:
				heights[k] = base
	return {
		"heights": heights,
		"res": res,
		"world_size": world_size,
		"half": half,
	}
static func sample_height(heights: PackedFloat32Array, res: int, world_size: float, x: float, z: float) -> float:
	var half := world_size * 0.5
	var fi := clampf(x + half, 0.0, float(res - 1))
	var fj := clampf(z + half, 0.0, float(res - 1))
	var i := int(fi)
	var j := int(fj)
	var i2 := mini(i + 1, res - 1)
	var j2 := mini(j + 1, res - 1)
	var tx := fi - float(i)
	var tz := fj - float(j)
	var h00 := heights[j * res + i]
	var h10 := heights[j * res + i2]
	var h01 := heights[j2 * res + i]
	var h11 := heights[j2 * res + i2]
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), tz)

## 小地图底图：由高度场着色。
##
## 只有地形，**不画赛道** —— 赛道由 HUD 每帧用折线画（矢量），
## 任何缩放下都是清晰的；而这张贴图只当「地形底色」用，放大后糊一点无所谓。
##
## 配色是**暗色系**（近黑 → 深灰）：小地图是圆形的、底色近黑，
## 浅灰的路面才能跳出来。地形只留一点点明暗起伏当底纹，
## 不然 3D 场景里的大沙丘轮廓会跟小地图连成一片。
##
## 分辨率 512²：世界 460 m → 1.11 px/m，小地图窗口 150 m（208 px）时是 1.25 倍放大，
## 地形是平滑渐变，放大后看不出块状。再往上是白花钱（768² 要 239 ms）。
## 这组数是按 460 m 的世界算的：世界越大每米像素越少（540 m 时 0.95 px/m，约 1.46 倍放大）。
static func build_minimap(heights: PackedFloat32Array, res: int, world_size: float,
		v_low: Color = Color(0.98, 0.92, 0.84), v_high: Color = Color(0.80, 0.82, 0.90)) -> ImageTexture:
	return _build_minimap(heights, res, world_size, v_low, v_high)


static func _build_minimap(heights: PackedFloat32Array, res: int, world_size: float,
		v_low: Color = Color(0.98, 0.92, 0.84), v_high: Color = Color(0.80, 0.82, 0.90)) -> ImageTexture:
	var size := 512
	var img := Image.create_empty(size, size, false, Image.FORMAT_RGB8)
	var half := world_size * 0.5
	# 小地图是暗色系（近黑 → 深灰），但保留一点点群系色偏：
	# 雪原的底色偏冷蓝、草原偏绿，玩家一眼能分出自己在哪张图上。
	var c_low := v_low.lerp(Color(0.085, 0.09, 0.10), 0.82)
	var c_high := v_high.lerp(Color(0.27, 0.26, 0.24), 0.82)
	for py in size:
		for px in size:
			var wx := (float(px) / float(size) * world_size) - half
			var wz := (float(py) / float(size) * world_size) - half
			var h := sample_height(heights, res, world_size, wx, wz)
			var t := clampf((h + 12.0) / 46.0, 0.0, 1.0)
			var col := c_low.lerp(c_high, t)
			img.set_pixel(px, py, col)
	return ImageTexture.create_from_image(img)
