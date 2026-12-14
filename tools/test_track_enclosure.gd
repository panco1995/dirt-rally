extends SceneTree
## 赛道封闭门禁：赛道两边必须**全程封闭**，车开不出去。
##
## 缺陷背景（都是静默的，肉眼看不出来）：
##   护栏在分叉口要「让位」给另一条边 —— 不让的话护栏会横在岔路上。
##   让位判据错了两次：
##   1) 让位距离 7.5 m（护栏走廊半宽才 6 m）→ 多让出来的 1.5 m 让**两条边同时让位**，
##      走廊并集的外轮廓上出现一条没人管的空档 ——
##      沙漠图实测主线右侧缺口长达 40 m，车直接从那儿开出去了。
##   2) 让位改成 6.0 m 之后大洞没了，但判据是「只看护栏段的中心点」→
##      中心点进了别人走廊 → 整段跳过 → 交界处少一段没人补 →
##      剩下 4 处 0.98 m 的缝（采样间距 2.68 − 段半长 1.7 = 0.98，实测吻合）。
##   3) 判据量的是到**采样点**的距离，不是到折线的距离：
##      采样间距 1.34 m，岔口夹角能到 45°，两种量法能差 1 m
##      （实测 desert#22222：采样点算 6.00 m，折线其实 4.97 m）→ 判据判反。
##
## 现在（PropFactory._split_runs）：让位切点用**插值**求，
##   两条边的护栏在同一个点接上；判据用的距离精确到**折线段**
##   （TrackPath.dist_to_other → _point_seg_dist2）。
##
## 怎么量（不靠眼睛）：
##   对每条边的每个采样点，从**路面中线**往外打一条垂直射线，
##   看有没有护栏段挡住它。挡不住 = 那里有洞，车能开到赛道外面去。
##   射线只跟护栏的直段做二维求交，不依赖物理世界，跑得快也稳。
##
## 附带判据：护栏不能横在**任何一条路**上 ——
##   每个护栏端点离最近的那条边的中线都要 ≥ 路面平直区半宽（4 m）。
##   自己的边不用排除：护栏本来就离自己的中线 6 m，天然过线。
##
## 跑法: godot --headless --path . -s res://tools/test_track_enclosure.gd

const Cases := preload("res://tools/gate_cases.gd")

## 射线最远看多远（米）。超过这个数还没挡住 = 洞。
const MAX_REACH := 30.0
## 护栏线的容差（米）：护栏可以比「路面边缘 + FENCE_MARGIN」略远一点
## （弦比弧长，段与段的位置有零头）。
const WALL_MAX_SLACK := 0.8
## 墙不在护栏线上时（岔口），拿算出来的「并集边界距离」比：
## 墙可以比边界更近（那是另一段赛道挡在前面，正常），
## 但不能比边界更远 —— 边界上没墙 = 有洞。
const BOUND_TOL := 1.2
## 空间哈希的格边长（米）：只测射线附近的护栏段，不然 12 张图要跑好几分钟。
const CELL := 12.0

var _bad := 0
var _rays := 0


func _initialize() -> void:
	print("=== 赛道封闭门禁 ===")
	print("  判据: 每个采样点往路外打的射线都必须在护栏线上被挡住；护栏不能横在任何一条路上")
	for c: Dictionary in Cases.all():
		_check(c)
	print("")
	if _bad == 0:
		print(">>> 赛道封闭门禁通过（%d 条射线）" % _rays)
	else:
		print(">>> %d 项未通过" % _bad)
	quit(0 if _bad == 0 else 1)


func _check(c: Dictionary) -> void:
	# 模型地图不铺程序化护栏（路面、地形、景物都来自模型）——
	# 这个门禁量的是「程序化护栏有没有洞」，对模型地图没有意义。
	# （模型地图那边的护栏问题见 README「模型地图的已知限制：没有护栏」：
	#   模型自带的地形壳子浮在路面上方 9 m，不能参与碰撞。）
	if not str(c.get("external_model", "")).is_empty():
		print("── %s：模型地图（不铺程序化护栏），跳过封闭检查 ──" % str(c["tag"]))
		return
	var lib := MaterialLib.new(int(c["seed"]), str(c.get("theme", Biome.DESERT)))
	var w: Dictionary = Cases.build_world(c, lib)
	var path: TrackPath = w["path"]
	var world: Dictionary = w["world"]
	# 每种围栏风格都要单独过关 —— 不能只测地图文件配的那一种：
	# 换风格是玩家随时能做的事，风格本身漏了洞就等于留了个后门。
	# 世界只建一次（地形最贵），风格只多摆一次护栏 + 打一遍射线。
	for style: String in PropFactory.FENCE_STYLE_IDS:
		_check_style(c, lib, path, world, style)


func _check_style(c: Dictionary, lib: MaterialLib, path: TrackPath,
		world: Dictionary, style: String) -> void:
	# 用**生产代码**摆护栏（PropFactory.prop_types 里那一项），不抄一份逻辑 ——
	# 抄的话改了 RAIL_OFFSET / 让位判据，门禁测的还是老逻辑，等于没测。
	var rails: Array = []
	var seg_len := PropFactory.FENCE_SEG_LEN
	for spec: Dictionary in PropFactory.prop_types(lib, int(c["seed"]), float(c["world_size"]),
			world["heights"], int(world["res"]), path, style):
		# 靠 kind 认「这是围栏」：名字会随风格变
		# （IronRailings / Barriers），靠名字认就会漏测新风格。
		if str(spec.get("kind", "")) == "fence":
			rails = (spec["place"].call() as Dictionary)["xforms"]
			seg_len = float(spec.get("seg_len", PropFactory.FENCE_SEG_LEN))
	if rails.is_empty():
		_bad += 1
		print("  ✗ %s（%s）：一段护栏都没摆出来" % [c["tag"], style])
		return
	var segs := _as_segments(rails, seg_len)
	var grid := _build_grid(segs)
	print("\n── %s（%s）──  护栏 %d 段（%d 条边）" % [c["tag"], style, segs.size(), path.edge_count()])

	# 判据 1：从路面往外打射线，每条都要在护栏线上被挡住
	for e in path.edge_count():
		var pts := path.edge_points(e)
		var n := pts.size()
		var bad_at := -1
		var near := 99.0
		var far := 0.0
		# ⚠️ 每个采样点都要打一条，不能隔点打：
		#   护栏段是「贴着偏移折线的弦」，段与段之间没有采样点。
		#   隔点打的话，射线全打在段的中心上，段与段之间的缝永远测不到
		#   （老摆法在弯道外侧有 1.2 m 的缝，就是这么漏过去的）。
		for i in range(0, n):
			var p := pts[i]
			var tan_v := path.tangent_at_edge(e, i)
			var right := tan_v.cross(Vector3.UP).normalized()
			# 护栏应该在**当地路面边缘**往外 FENCE_MARGIN 米。
			# 路宽逐点变（外置赛道的真实路宽），所以护栏线也是逐点的 ——
			# 拿固定值去比，宽路段的墙会被判成「太靠里」。
			var hw := path.half_width_at_edge(e, i)
			var rail_d := hw + PropFactory.FENCE_MARGIN
			for side_f: float in [-1.0, 1.0]:
				var dir2 := Vector2(right.x, right.z) * side_f
				var origin := Vector2(p.x, p.z)
				var hit := _first_hit(grid, segs, origin, dir2)
				_rays += 1
				if hit < 0.0:
					_bad += 1
					bad_at = i
					print("  ✗ 边%d 采样点 %d 侧%+d：**射线没人挡**（%.0f m 内没有护栏）" % [
						e, i, int(side_f), MAX_REACH])
					break
				near = minf(near, hit)
				far = maxf(far, hit)
				if hit < hw:
					_bad += 1
					bad_at = i
					print("  ✗ 边%d 采样点 %d 侧%+d：墙太靠里（第一道护栏在 %.2f m，路面边缘在 %.1f m）" % [
						e, i, int(side_f), hit, hw])
					break
				if hit > rail_d + WALL_MAX_SLACK:
					# 不在护栏线上：多半是岔口（并集的边界被另一条路推远了）。
					# 那就拿算出来的并集边界距离对一下：墙比边界还远 = 中间有洞。
					var exp := _boundary_dist(path, e, origin, dir2)
					if hit > exp + BOUND_TOL:
						_bad += 1
						bad_at = i
						print("  ✗ 边%d 采样点 %d 侧%+d：墙的位置不对（第一道护栏在 %.2f m，并集边界在 %.2f m —— 边界上没墙）" % [
							e, i, int(side_f), hit, exp])
						break
			if bad_at >= 0:
				break
		if bad_at < 0:
			print("  边%d：两侧全程封闭 ✓（墙距中线 %.2f ~ %.2f m）" % [e, near, far])

	# 判据 2：护栏不能横进任何一条路的可跑区（路面平直区半宽 4 m）
	_check_no_poke(path, segs)

	# 判据 3：护栏必须**连续**铺满偏移折线 ——
	#   偏移折线上的每个采样点都要被某一段护栏盖住。
	#   （老摆法：段是固定长度的直板，弯道外侧段与段之间裂开 1.2 m，
	#     中间那个采样点没人管 —— 墙上真有个洞。）
	# 判据 4：护栏总长不能明显超过偏移折线的长度（超过 = 段与段互相插进对方）
	_check_coverage(path, segs)


## 判据 3 + 4：护栏是否连续铺满偏移折线、有没有互相插进对方。
func _check_coverage(path: TrackPath, segs: Array) -> void:
	var tol := 0.25   ## 允许的偏差（弦比弧短一点，采样点落在弦上而不是弧上）
	var holes := 0
	var total_len := 0.0
	var poly_len := 0.0
	for e in path.edge_count():
		var pts := path.edge_points(e)
		var n := pts.size()
		var offs: Array = []
		for i in n:
			var tan_v := path.tangent_at_edge(e, i)
			var right := tan_v.cross(Vector3.UP).normalized()
			# 偏移折线跟着**当地**的路面半宽走（护栏线 = 边缘 + FENCE_MARGIN）
			offs.append(Vector2(pts[i].x, pts[i].z) + Vector2(right.x, right.z)
				* (path.half_width_at_edge(e, i) + PropFactory.FENCE_MARGIN))
		for i in range(0, n - 1):
			poly_len += offs[i].distance_to(offs[i + 1])
		for side_f: float in [-1.0, 1.0]:
			for i in n:
				var q: Vector2 = offs[i] * 1.0
				if side_f < 0.0:
					# 左侧 = 右边偏移折线关于中线的镜像：直接重算一遍
					var tan_v := path.tangent_at_edge(e, i)
					var right := tan_v.cross(Vector3.UP).normalized()
					q = Vector2(pts[i].x, pts[i].z) - Vector2(right.x, right.z) \
						* (path.half_width_at_edge(e, i) + PropFactory.FENCE_MARGIN)
				# 落在别的走廊里的点由另一条边的护栏接手，不算缺口
				if path.dist_to_other(q.x, q.y, e) < PropFactory.FORK_CLEAR:
					continue
				if _nearest_seg(segs, q) > tol:
					holes += 1
					if holes <= 5:
						print("  ✗ 边%d 采样点 %d 侧%+d：护栏在这里断了（偏移线上 %.1f, %.1f 这个点没被任何一段护栏盖住）" % [
							e, i, int(side_f), q.x, q.y])
	for s: Dictionary in segs:
		var a: Vector2 = s["a"]
		var b: Vector2 = s["b"]
		total_len += a.distance_to(b)
	# 偏移折线是**每侧一条**，上面只累加了一侧 → 乘 2
	poly_len *= 2.0
	if holes > 0:
		_bad += holes
		print("  ✗ 护栏不连续：偏移折线上有 %d 个点没人管（墙上有洞）" % holes)
	else:
		print("  护栏连续铺满偏移折线 ✓")
	if total_len > poly_len * 1.05:
		_bad += 1
		print("  ✗ 护栏总长 %.0f m > 偏移折线长 %.0f m（段与段互相插进对方，弯道内侧会溢出）" % [
			total_len, poly_len])
	else:
		print("  护栏总长 %.0f m ≤ 偏移折线长 %.0f m（没有溢出）" % [total_len, poly_len])


## 点到最近的护栏段的距离（米）
func _nearest_seg(segs: Array, q: Vector2) -> float:
	var best := 1e9
	for s: Dictionary in segs:
		var a: Vector2 = s["a"]
		var b: Vector2 = s["b"]
		var ab := b - a
		var l2 := ab.length_squared()
		var t := 0.0
		if l2 > 1e-9:
			t = clampf((q - a).dot(ab) / l2, 0.0, 1.0)
		best = minf(best, q.distance_to(a + ab * t))
	return best


## 判据 2：每个护栏端点，离**所有边**中线的最短距离都要 ≥ 路面平直区半宽。
## 岔口转角处两条边的护栏故意重叠 FORK_OVERLAP（0.35 m），
## 重叠的那一头会往对方走廊里探一点，得确认它还站在路肩外头。
func _check_no_poke(path: TrackPath, segs: Array) -> void:
	var poly := _build_poly_grid(path)
	var worst := 99.0
	var worst_at := Vector2.ZERO
	var bad := 0
	for s: Dictionary in segs:
		var mid: Vector2 = (s["a"] + s["b"]) * 0.5
		for p: Vector2 in [s["a"], mid, s["b"]]:
			var dd := _dist_to_poly_grid(poly, p)
			# 护栏不能横进**可跑区**：路面半宽逐点变，
			# 所以判据要用**当地**的半宽（外置赛道 24 m 宽的路段，
			# 拿 4 m 的定值去判，那条护栏早就该被拦下来了）。
			var hw := path.half_width_at_pos(p.x, p.y)
			if dd < worst:
				worst = dd
				worst_at = p
			if dd < hw:
				bad += 1
				_bad += 1
				print("  ✗ 护栏端点 (%.1f, %.1f) 离赛道中线只有 %.2f m，横进路面了（当地半宽 %.1f m）" % [
					p.x, p.y, dd, hw])
	if bad == 0:
		print("  护栏没横进路面：最近 %.2f m（当地半宽按点查）@ (%.1f, %.1f)" % [
			worst, worst_at.x, worst_at.y])


## 护栏段 → {a, b 两端, d 方向, half 半长}
## seg_len 是**该风格的**模型标称段长：实例沿长度轴缩放过，
## 靠 basis.z.length() 把它还原回实际长度。
func _as_segments(rails: Array, seg_len: float) -> Array:
	var segs: Array = []
	for xf: Transform3D in rails:
		var o := Vector2(xf.origin.x, xf.origin.z)
		var d := Vector2(xf.basis.z.x, xf.basis.z.z)
		if d.length_squared() < 1e-9:
			continue
		d = d.normalized()
		# 半长 = 模型标称长度 × 实际缩放（basis 只描述朝向，模型长度是另外乘上去的）
		var half := xf.basis.z.length() * seg_len * 0.5
		segs.append({"a": o - d * half, "b": o + d * half, "d": d, "half": half})
	return segs


## 空间哈希：把护栏段按格子存起来，射线只查路上的格子
func _build_grid(segs: Array) -> Dictionary:
	var g := {}
	for i in segs.size():
		var s: Dictionary = segs[i]
		var a: Vector2 = s["a"]
		var b: Vector2 = s["b"]
		var c0 := _cell_of(Vector2(minf(a.x, b.x), minf(a.y, b.y)))
		var c1 := _cell_of(Vector2(maxf(a.x, b.x), maxf(a.y, b.y)))
		for cx in range(c0.x, c1.x + 1):
			for cz in range(c0.y, c1.y + 1):
				var key := Vector2i(cx, cz)
				if not g.has(key):
					g[key] = []
				g[key].append(i)
	return g


func _cell_of(p: Vector2) -> Vector2i:
	return Vector2i(int(floor(p.x / CELL)), int(floor(p.y / CELL)))


## 射线第一道护栏在多远（米）；-1 = MAX_REACH 内没人挡
##
## 逐格走（DDA），不能按固定步长采样：
##   按 4.8 m 一步跳，斜着走的射线会**跨过整格**——
##   实测漏掉过护栏段（射线从格角斜穿过去，中间那格根本没被测到），
##   于是把「有墙」报成「没墙」。
func _first_hit(grid: Dictionary, segs: Array, origin: Vector2, dir2: Vector2) -> float:
	var best := -1.0
	var cell := _cell_of(origin)
	var step_x := 1 if dir2.x > 0.0 else -1
	var step_z := 1 if dir2.y > 0.0 else -1
	var next_x := _next_cross(origin.x, dir2.x, cell.x, step_x)
	var next_z := _next_cross(origin.y, dir2.y, cell.y, step_z)
	var t := 0.0
	while t <= MAX_REACH:
		for idx: int in grid.get(cell, []):
			var s: Dictionary = segs[idx]
			var hit := _ray_seg(origin, dir2, s)
			if hit >= 0.0 and (best < 0.0 or hit < best):
				best = hit
		if next_x < next_z:
			t = next_x
			cell.x += step_x
			next_x = _next_cross(origin.x, dir2.x, cell.x, step_x)
		else:
			t = next_z
			cell.y += step_z
			next_z = _next_cross(origin.y, dir2.y, cell.y, step_z)
	return best


## 射线走到下一个格子边界要走多远（米）；这一轴不前进就永远走不到。
func _next_cross(o: float, d: float, cell_i: int, step_i: int) -> float:
	if absf(d) < 1e-9:
		return 1e9
	var bound := float(cell_i + (1 if step_i > 0 else 0)) * CELL
	return (bound - o) / d


## 射线与护栏段求交，返回交点距射线起点的距离（米）；不相交返回 -1
func _ray_seg(origin: Vector2, dir2: Vector2, s: Dictionary) -> float:
	var a: Vector2 = s["a"]
	var b: Vector2 = s["b"]
	var d := b - a
	var den := dir2.x * d.y - dir2.y * d.x
	if absf(den) < 1e-9:
		return -1.0
	var diff := a - origin
	var t := (diff.x * d.y - diff.y * d.x) / den
	var u := (diff.x * dir2.y - diff.y * dir2.x) / den
	# u 要放宽一点：弦链上，射线常常正好打在护栏段的**端点**上
	# （端点就是两个采样点），浮点上会差一点点就判成没打中。
	# 放宽 2% 段长（≈ 5 cm），比护栏自己的厚度 18 cm 小得多。
	if t > 0.0 and t <= MAX_REACH and u >= -0.02 and u <= 1.02:
		return t
	return -1.0


## 这条射线往外走多远才是「两条走廊的并集」的边界。
##
## 并集 = 本边走廊（±6 m）∪ 别的边的走廊。射线从本边中线往外走：
##   6.0 m 处出了本边走廊 —— 如果那之后不再进别的走廊，边界就在 6.0 m；
##   要是进了别的走廊（比如岔口），边界就是**走出**那条走廊的地方（实测到 11.4 m）。
## 这才是墙该在的位置：护栏必须贴着并集的边界，差一截就是洞。
func _boundary_dist(path: TrackPath, edge: int, origin: Vector2, dir2: Vector2) -> float:
	var r := 6.0
	var inside := false
	while r <= MAX_REACH:
		var p := origin + dir2 * r
		if path.dist_to_other(p.x, p.y, edge) < 6.0:
			inside = true
			r += 0.25
		else:
			break
	return (r - 0.25) if inside else 6.0


## 赛道折线（所有边）的空间哈希：每格存附近的折线段
func _build_poly_grid(path: TrackPath) -> Dictionary:
	var g := {}
	for e in path.edge_count():
		var pts := path.edge_points(e)
		var n := pts.size()
		var closed_e := e == 0 and path.closed
		var count := n if closed_e else n - 1
		for i in range(0, count):
			var a := Vector2(pts[i].x, pts[i].z)
			var j := (i + 1) % n
			var b := Vector2(pts[j].x, pts[j].z)
			var c0 := _cell_of(Vector2(minf(a.x, b.x), minf(a.y, b.y)))
			var c1 := _cell_of(Vector2(maxf(a.x, b.x), maxf(a.y, b.y)))
			for cx in range(c0.x, c1.x + 1):
				for cz in range(c0.y, c1.y + 1):
					var key := Vector2i(cx, cz)
					if not g.has(key):
						g[key] = []
					g[key].append([a, b])
	return g


## 点到赛道折线的最短距离（精确到折线段，不是采样点）
func _dist_to_poly_grid(poly: Dictionary, p: Vector2) -> float:
	var c0 := _cell_of(p)
	var best := 1e9
	for cx in range(c0.x - 1, c0.x + 2):
		for cz in range(c0.y - 1, c0.y + 2):
			for seg: Array in poly.get(Vector2i(cx, cz), []):
				var a: Vector2 = seg[0]
				var b: Vector2 = seg[1]
				var ab := b - a
				var l2 := ab.length_squared()
				var t := 0.0
				if l2 > 1e-9:
					t = clampf((p - a).dot(ab) / l2, 0.0, 1.0)
				best = minf(best, p.distance_to(a + ab * t))
	return best
