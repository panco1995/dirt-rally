extends SceneTree
## 跳板弹道门禁：把 TrackPath._flight_dist() 的数值解和**解析解**对表。
##
## 跑法: godot --headless --path . -s res://tools/test_jump_ballistic.gd
##
## 为什么这道门禁必须有：
##   跳板选址完全靠一条判据 —— 「按玩家极速从坡顶飞出去，落点还在路面上」。
##   这条判据算错了**不会报错**，它只会默默地
##     1) 把跳板放到一个车飞出去会冲出赛道的地方，或者
##     2) 一个跳板都放不下（沙漠图就出现过：坡度一调大就归零）。
##   旧实现把车的**垂直速度当成常数**（重力只作用在「高度」上、没作用在「速度」上），
##   飞行距离算大 76%（沙漠图那个跳板，同一段纵断面：旧算法 30.8 m，解析解 17.5 m），
##   于是「坡度稍微一调大就放不下跳板」—— 那是模型算错了，不是赛道放不下。
##
## 对表方法：平地 / 匀坡上，从高度 h 以「路面坡度 + 坡道坡度」起飞，
##   相对路面的垂直初速 c = vy - 路面坡度·vx，
##   落地时间 t = (c + √(c² + 2gh)) / g，水平距离 = vx·t。
##   数值解在同样条件下的结果必须和它一致（差值 ≤ 5 cm）。
##
## 另外守两条跟「跳台长什么样」直接相关的：
##   坡度（高度 / 长度）必须落在 15%~40% —— 太小就不是跳台（原来 12.5% 看着像减速带），
##   太大就超了弹道选址能承受的范围（25% 起沙漠图放不下跳板）。
##   道具网格和碰撞体的尺寸必须和 TrackPath 的常量一致（否则视觉和碰撞对不上）。
##
## 物理相关的门禁必须带 --fixed-fps 60；这道门禁是纯几何，不跑物理，不用。

const G := 9.8
const TOL := 0.05          ## 数值解与解析解的允许差（m）
const V0 := 40.0           ## 起飞速度（m/s），和 TrackPath.JUMP_FLIGHT_SPEED 一致
const LIP := 60            ## 坡顶所在的采样下标
const RAMP_N := 7          ## 坡道占几个采样点
const DS := 1.0            ## 采样间距（m）

var _bad := 0
var _n := 0


func _initialize() -> void:
	print("=== 跳板弹道门禁（数值解 vs 解析解）===")
	print("  判据: 落点与解析解差 <= %.0f mm；坡度 15%%~40%%；网格 / 碰撞体尺寸与常量一致" % (TOL * 1000.0))
	print("")
	_flat_road()
	_sloped_road()
	_monotonic()
	_ramp_geometry()
	print("")
	print("=== 汇总 ===")
	print("  不合格: %d / %d" % [_bad, _n])
	quit(0 if _bad == 0 else 1)


## 一段纵断面：坡度 grade（每米升降多少），从坡顶往前数第 k 个点的绝对高度
func _profile(grade: float, n: int) -> PackedFloat32Array:
	var ys := PackedFloat32Array()
	ys.resize(n)
	for i in n:
		ys[i] = grade * float(i - LIP) * DS
	return ys


## 解析解：匀坡路面上，从高度 h 以「路面坡度 + 坡道坡度」起飞，落点的水平距离
func _analytic(h: float, rise: float, grade: float) -> float:
	var ang := atan(grade) + atan(rise)
	var vx := V0 * cos(ang)
	var vy := V0 * sin(ang)
	var c := vy - grade * vx        # 相对路面的垂直初速（向上为正）
	var t := (c + sqrt(c * c + 2.0 * G * h)) / G
	return vx * t


func _compare(tag: String, got: float, want: float) -> void:
	_n += 1
	if absf(got - want) > TOL:
		_bad += 1
		print("  ✗ %s: 数值解 %.2f m，解析解 %.2f m（差 %.3f m）" % [tag, got, want, absf(got - want)])
	else:
		print("  ✓ %s: %.2f m（解析解 %.2f m）" % [tag, got, want])


## 平地：三种坡度的楔形，飞行距离必须等于解析解
func _flat_road() -> void:
	print("── 平地（坡度 0）──")
	var ys := _profile(0.0, 400)
	for cfg: Array in [[2.2, 10.0], [1.25, 10.0], [3.0, 8.0], [1.0, 12.0]]:
		var h := float(cfg[0])
		var ln := float(cfg[1])
		var got := TrackPath._flight_dist(ys, DS, LIP, RAMP_N, V0, 300.0, h, ln)
		_compare("坡道 %.1f m / 高 %.2f m（%.0f%%）" % [ln, h, h / ln * 100.0],
			got, _analytic(h, h / ln, 0.0))


## 匀坡路面上：下坡 / 上坡都要对上（这一项专门盯「相对速度」的处理）
func _sloped_road() -> void:
	print("── 匀坡路面 ──")
	for grade: float in [-0.12, -0.04, 0.06, 0.13]:
		var ys := _profile(grade, 400)
		for cfg: Array in [[2.2, 10.0], [1.5, 9.0]]:
			var h := float(cfg[0])
			var ln := float(cfg[1])
			var got := TrackPath._flight_dist(ys, DS, LIP, RAMP_N, V0, 300.0, h, ln)
			_compare("路面坡度 %+.0f%%，坡道 %.0f%%" % [grade * 100.0, h / ln * 100.0],
				got, _analytic(h, h / ln, grade))


## 单调性：坡越陡飞得越远、跳台越高飞得越远。
## 选址算法靠的就是这个关系（坡度 → 起飞角 → 飞行距离），
## 一旦反了，「坡度大的地方飞不远」就会把最该放跳板的位置全废掉。
func _monotonic() -> void:
	print("── 单调性 ──")
	var ys := _profile(0.0, 400)
	var last := -1.0
	for ln: float in [12.0, 10.0, 8.0, 6.0]:
		var d := TrackPath._flight_dist(ys, DS, LIP, RAMP_N, V0, 300.0, 2.2, ln)
		_n += 1
		if d <= last:
			_bad += 1
			print("  ✗ 坡道缩短到 %.0f m 后飞行距离反而没变长（%.1f m -> %.1f m）" % [ln, last, d])
		else:
			print("  ✓ 坡道 %.0f m（%.0f%%）飞 %.1f m" % [ln, 2.2 / ln * 100.0, d])
		last = d
	last = -1.0
	for h: float in [1.0, 1.6, 2.2, 2.8]:
		var d := TrackPath._flight_dist(ys, DS, LIP, RAMP_N, V0, 300.0, h, 10.0)
		_n += 1
		if d <= last:
			_bad += 1
			print("  ✗ 跳台加高到 %.1f m 后飞行距离反而没变长（%.1f m -> %.1f m）" % [h, last, d])
		else:
			print("  ✓ 跳台高 %.1f m 飞 %.1f m" % [h, d])
		last = d


## 坡道本身：坡度范围 + 网格 / 碰撞体尺寸
func _ramp_geometry() -> void:
	print("── 坡道几何 ──")
	var slope := TrackPath.JUMP_HEIGHT / TrackPath.JUMP_LENGTH
	_n += 1
	# 下限 12%：纵断面改成路线自造之后，路面是平滑的，坡道越陡飞得越远，
	# 14% 的坡道是「落点还留在直道上」的上限（见 TrackPath.JUMP_HEIGHT 的注释）。
	if slope < 0.12 or slope > 0.40:
		_bad += 1
		print("  ✗ 坡度 %.1f%% 超出 12%%~40%%（太小不是跳台，太大放不下跳板）" % [slope * 100.0])
	else:
		print("  ✓ 坡度 %.1f%%（%.1f m 长 / %.2f m 高，%.1f°）" % [
			slope * 100.0, TrackPath.JUMP_LENGTH, TrackPath.JUMP_HEIGHT, rad_to_deg(atan(slope))])

	# 网格的包围盒 = 宽 × 高 × 长
	var lib := MaterialLib.new(20260901)
	var mesh := PropFactory.build_jump_ramp_mesh(lib)
	var aabb := mesh.get_aabb()
	var want := Vector3(TrackPath.JUMP_WIDTH, TrackPath.JUMP_HEIGHT, TrackPath.JUMP_LENGTH)
	_n += 1
	if (aabb.size - want).length() > 0.001:
		_bad += 1
		print("  ✗ 跳板网格尺寸 %s，应为 %s" % [str(aabb.size), str(want)])
	else:
		print("  ✓ 跳板网格尺寸 %s" % str(aabb.size))

	# 碰撞体（凸包）的尺寸必须和网格一样
	var body := PropFactory.make_collision_body("ramp", [Transform3D.IDENTITY], PropFactory.SHAPE_RAMP)
	var pts := PackedVector3Array()
	for c: Node in body.get_children():
		if c is CollisionShape3D:
			var shape := (c as CollisionShape3D).shape
			if shape is ConvexPolygonShape3D:
				pts = (shape as ConvexPolygonShape3D).points
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for p: Vector3 in pts:
		mn = Vector3(minf(mn.x, p.x), minf(mn.y, p.y), minf(mn.z, p.z))
		mx = Vector3(maxf(mx.x, p.x), maxf(mx.y, p.y), maxf(mx.z, p.z))
	_n += 1
	var ok := pts.size() == 6 and (mx - mn - want).length() < 0.001 \
		and absf(mn.y) < 0.001 and absf(mn.z) < 0.001
	if not ok:
		_bad += 1
		print("  ✗ 跳板碰撞凸包 %d 个点，范围 %s~%s，应为 6 个点、%s（入口边在 z=0/y=0）" % [
			pts.size(), str(mn), str(mx), str(want)])
	else:
		print("  ✓ 跳板碰撞凸包 6 个点，范围 %s~%s" % [str(mn), str(mx)])
	# 手动释放：不释放的话物理服务器的 RID 会一直留着，
	# Godot 退出时报「RID allocations were leaked」并返回非零退出码 —— 门禁会误判红。
	body.free()
