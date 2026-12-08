extends SceneTree
## 赛道校验门禁：菜单里每张图 + 一批随机（种子 × 布局 × 盆地 × 长度）组合，
## 一次扫描出「几何剖面 + 速度剖面 + 路基形态 + 分叉 + 跳板」全部指标。
##
## 硬约束（超了判红）：
##   最紧弯 R >= 17.5 m   生成器的构造下限（发卡弯两段 90° 圆弧 + S 弯振幅收窄）
##   纵坡 <= 14.5%        生成器目标 14%，留 0.5% 浮点余量
##   剖面最低速 >= 10 m/s 再低 AI 会像在爬行
##   挖深 / 填高 <= 6 m   再深就是在切峡谷 / 堆路堤
##   平均挖填偏离 <= 3 m
##   路面实测坡度 <= 20%
##   不相邻路段间距 >= 32 m
##   分叉：两端和主线同高、比主线那一段短至少 12 m、最紧弯 >= 18.5 m、整个留在盆地里
##   跳板：坡道底下那段路面必须是**平面**（和楔形道具的底面共面），引道 / 落地段够直
##   菜单里的每张图至少要有 1 条分叉、1 个跳板
##   生成器不许退回「简单环形」兜底
##
## 跑法: godot --headless --path . -s res://tools/test_track.gd
##
## 物理依据
##   弯道半径    R = 基准弧长 / Δθ（切线转角法，对圆弧精确）
##   弯道限速    v = √(横向极限 × cos(坡度) × R)
##   坡度修正    上坡可用减速度变大、可用加速度变小（重力在帮忙/拖后腿）
##   圈速估算    经典两遍法（反向刹车 + 正向加速）

const G := 9.8
const A_LAT_MAX := 10.0         ## 车辆最大横向加速度 m/s²（实测 1.02 g）
const A_BRAKE := 11.9            ## 实测制动减速度 m/s²
const A_ACCEL := 5.5             ## 实测起步加速度 m/s²

# --- 硬约束 ---
const MAX_GRADE := 0.145         ## 纵向坡度上限（生成器 14% + 浮点余量）
const MIN_PROFILE_SPEED := 10.0  ## 速度剖面最低点
const MAX_CUT := 6.0             ## 最大挖方深度（m）
const MAX_FILL := 6.0            ## 最大填方高度（m）
const MAX_AVG_DEV := 3.0         ## 平均挖填偏离（m）
## 路肩第一米（d = 4→5 m）实测坡度上限。
## 原来定的是 15%，那是在没有分叉的时候：当时它兼作「挖填别太深」的代理指标
## （挖填 6 m 时这一格是 0.0233 × 6 = 14%），而挖填已经有 MAX_CUT / MAX_FILL 把关了。
## 分叉的岔口里两条路有夹角 θ，岛上的高差 ≈ 主线纵坡 × tan(θ/2) × 距离，
## 摊开后的横坡约 1.4 × 14% × tan(θ/2) = 11~19%，和过渡带宽度无关 —— 放宽到 20% 才装得下。
## 台阶改由 MAX_ROAD_KINK 抓（坡度突变），它对平缓的岛坡不敏感。
const MAX_ROAD_GRADE := 0.20
## 路面上相邻两米的坡度突变上限（米/米）：s(d) 减去前后两格的平均。
## 台阶 0.25 m → 突变 0.20；1 m 悬崖 → 0.93；6 m 挖方的过渡带 → 0.05；岛坡 17% → 0.02。
const MAX_ROAD_KINK := 0.10
const MIN_CORNER_RADIUS := 17.5  ## 最紧弯道半径下限（= TrackPath.MIN_PROFILE_RADIUS）
const MIN_SEP := 32.0            ## 不相邻路段中心线的最小间距（= TrackPath.MIN_SEP）
const MIN_FORK_RADIUS := 18.5    ## 分叉最紧弯下限（= TrackPath.FORK_MIN_RADIUS）
const MIN_FORK_SAVING := 12.0    ## 分叉至少比主线那一段短这么多
const JUMP_PLANAR_TOL := 0.002   ## 坡道底下路面偏离平面的容差（m）

## 菜单里的四张图（必须每张都合格，而且都要有分叉和跳板）
const MENU_CASES := ["desert", "canyon", "snow", "forest"]
## 额外的随机组合：生成器换种子 / 换盆地 / 换长度都不能退化
const EXTRA_CASES := [
	{"seed": 11111, "layout": "loop", "basin": 175.0, "length": 1050.0, "jumps": 2, "forks": 2},
	{"seed": 22222, "layout": "loop", "basin": 200.0, "length": 1400.0, "jumps": 2, "forks": 2},
	{"seed": 33333, "layout": "loop", "basin": 150.0, "length": 800.0, "jumps": 1, "forks": 1},
	{"seed": 44444, "layout": "sprint", "basin": 176.0, "length": 1700.0, "jumps": 2, "forks": 2},
	{"seed": 55555, "layout": "sprint", "basin": 150.0, "length": 1000.0, "jumps": 1, "forks": 1},
	{"seed": 66666, "layout": "sprint", "basin": 200.0, "length": 2000.0, "jumps": 3, "forks": 2},
]

## 路面横断面采样距离（m）：0~4 是路面平直区，4~6 是路肩头两米


func _initialize() -> void:
	print("=== 赛道校验（几何剖面 + 速度剖面 + 路基形态 + 分叉 + 跳板）===")
	print("  硬约束: 最紧弯 R >= %.1f m   纵坡 <= %.1f%%   剖面最低速 >= %.0f m/s   挖深 / 填高 <= %.0f m   平均偏离 <= %.0f m" % [
		MIN_CORNER_RADIUS, MAX_GRADE * 100.0, MIN_PROFILE_SPEED, MAX_CUT, MAX_AVG_DEV])
	print("  分叉: 半径 >= %.1f m   至少省 %.0f m   两端和主线同高     跳板: 坡道底下路面是平面（容差 %.0f mm）" % [
		MIN_FORK_RADIUS, MIN_FORK_SAVING, JUMP_PLANAR_TOL * 1000.0])
	print("  跳板弹道: 按 %.0f m/s 飞出去落点在 %.0f~%.0f m 内，且落地区偏离起跳方向 <= %.1f m" % [
		TrackPath.JUMP_FLIGHT_SPEED, TrackPath.JUMP_FLIGHT_MIN, TrackPath.JUMP_FLIGHT_MAX, TrackPath.JUMP_LANDING_DEV])
	print("  路面: 路肩第一米坡度 <= %.0f%%   相邻两米坡度突变 <= %.2f（抓台阶）" % [MAX_ROAD_GRADE * 100.0, MAX_ROAD_KINK])
	print("")
	print("  %-22s %8s %7s %8s %9s %7s %7s %7s %7s %7s %6s %5s %5s  %s" % [
		"用例", "长度", "最紧弯R", "剖面最低速", "全程用时", "最大坡度", "最大挖深", "最大填高", "平均偏离", "路肩坡度", "坡度突变", "分叉", "跳板", "判定"])

	var bad := 0
	var total := 0
	for id: String in MENU_CASES:
		var m := _menu_map(id)
		var spec := TrackPath.spec_of(m)
		var r := _analyze(str(m["id"]), spec, float(m["basin"]), true)
		total += 1
		var fails := _check(r)
		if not fails.is_empty():
			bad += 1
		_print_row(r, fails)
	for c: Dictionary in EXTRA_CASES:
		var spec := TrackPath.spec_of(c)
		var tag := "%d %s %.0f/%.0f" % [int(c["seed"]), str(c["layout"]), float(c["basin"]), float(c["length"])]
		var r := _analyze(tag, spec, float(c["basin"]), false)
		total += 1
		var fails := _check(r)
		if not fails.is_empty():
			bad += 1
		_print_row(r, fails)

	print("")
	print("=== 汇总 ===")
	print("  不合格赛道: %d / %d" % [bad, total])
	quit(0 if bad == 0 else 1)


func _print_row(r: Dictionary, fails: Array[String]) -> void:
	print("  %-22s %7.1f m %6.1f m %7.2f m/s %8.1f s %6.1f%% %6.2f m %6.2f m %6.2f m %6.1f%% %6.3f %5d %5d  %s" % [
		str(r["tag"]), float(r["length"]), float(r["min_radius"]), float(r["min_profile_speed"]),
		float(r["lap_phys"]), float(r["max_grade"]) * 100.0,
		float(r["max_cut"]), float(r["max_fill"]), float(r["avg_dev"]),
		float(r["road_grade"]) * 100.0, float(r["road_kink"]),
		int(r["forks"]), int(r["jumps"]),
		"通过" if fails.is_empty() else "未达标: " + ", ".join(fails)])


func _menu_map(id: String) -> Dictionary:
	for m: Dictionary in GameMenu.MAPS:
		if str(m["id"]) == id:
			return m
	return {}


## 硬约束检查，返回未达标项列表（空 = 通过）
func _check(r: Dictionary) -> Array[String]:
	var fails: Array[String] = []
	if bool(r["fallback"]):
		fails.append("生成器退回简单环形")
	if float(r["min_radius"]) < MIN_CORNER_RADIUS:
		fails.append("最紧弯 R %.1f<%.1f" % [float(r["min_radius"]), MIN_CORNER_RADIUS])
	if float(r["max_grade"]) > MAX_GRADE:
		fails.append("纵坡 %.1f%%>%.1f%%" % [float(r["max_grade"]) * 100.0, MAX_GRADE * 100.0])
	if float(r["min_profile_speed"]) < MIN_PROFILE_SPEED:
		fails.append("剖面最低速 %.1f<%.0f" % [float(r["min_profile_speed"]), MIN_PROFILE_SPEED])
	if float(r["max_cut"]) > MAX_CUT:
		fails.append("挖深 %.1f>%.0f" % [float(r["max_cut"]), MAX_CUT])
	if float(r["max_fill"]) > MAX_FILL:
		fails.append("填高 %.1f>%.0f" % [float(r["max_fill"]), MAX_FILL])
	if float(r["avg_dev"]) > MAX_AVG_DEV:
		fails.append("平均偏离 %.1f>%.0f" % [float(r["avg_dev"]), MAX_AVG_DEV])
	if float(r["road_grade"]) > MAX_ROAD_GRADE:
		fails.append("路肩坡度 %.1f%%>%.0f%%" % [float(r["road_grade"]) * 100.0, MAX_ROAD_GRADE * 100.0])
	if float(r["road_kink"]) > MAX_ROAD_KINK:
		fails.append("路面台阶（坡度突变 %.3f>%.2f）" % [float(r["road_kink"]), MAX_ROAD_KINK])
	if float(r["min_sep"]) < MIN_SEP:
		fails.append("路段间距 %.1f<%.0f" % [float(r["min_sep"]), MIN_SEP])
	if float(r["length"]) < float(r["target"]) * 0.75 or float(r["length"]) > float(r["target"]) * 1.3:
		fails.append("长度 %.0f 偏离目标 %.0f 太多" % [float(r["length"]), float(r["target"])])
	if bool(r["menu"]):
		if int(r["forks"]) < 1:
			fails.append("没有分叉")
		if int(r["jumps"]) < 1:
			fails.append("没有跳板")
	for msg: String in r["fork_fails"]:
		fails.append(msg)
	for msg: String in r["jump_fails"]:
		fails.append(msg)
	return fails


## 分析一条赛道：几何剖面 + 速度剖面 + 用时估算 + 路基形态 + 分叉 / 跳板
##
## 路基形态的测量方法：
##   坡度一律用 WorldGen.height_at() 取「真实地形高度」再差分，间距 1 m
##   —— 和世界生成的网格分辨率（world_size + 1，即 1 m 一格）对齐，
##   量到的就是车真正压着的那个面，而不是解析公式的纸面值。
func _analyze(tag: String, spec: Dictionary, basin: float, is_menu: bool) -> Dictionary:
	var seed_v := int(spec["seed"])
	var field := TerrainField.new(seed_v, basin + 18.0, 45.0)
	var path := TrackPath.generate(field, spec)
	var n := path.sample_count
	var ds := path.spacing()
	var closed := path.closed

	# ---------- 1) 逐点弯道限速 + 几何剖面 ----------
	var v := PackedFloat32Array()
	v.resize(n)
	var min_radius := 1e9
	var max_grade := 0.0
	for i in n:
		var r := maxf(path.radius_profile[i], 1.0)
		var grade := path.grade_profile[i]
		var cos_slope := 1.0 / sqrt(1.0 + grade * grade)
		v[i] = sqrt(A_LAT_MAX * cos_slope * r)
		min_radius = minf(min_radius, path.radius_profile[i])
		max_grade = maxf(max_grade, absf(grade))

	# ---------- 2) 反向遍（刹车）----------
	var back_n := n if closed else n - 1
	for k in range(1, back_n + 1):
		var i := (n - k) % n
		var j := (i + 1) % n
		var a_dec := clampf(A_BRAKE + G * path.grade_profile[i], 1.0, 60.0)
		var cap := sqrt(v[j] * v[j] + 2.0 * a_dec * ds)
		if v[i] > cap:
			v[i] = cap
	# ---------- 3) 正向遍（加速）----------
	for k in range(1, n):
		var i := k
		var j := (i - 1 + n) % n
		var a_acc := clampf(A_ACCEL - G * path.grade_profile[i], 0.5, 60.0)
		var cap := sqrt(v[j] * v[j] + 2.0 * a_acc * ds)
		if v[i] > cap:
			v[i] = cap

	var min_profile := 1e9
	var t_total := 0.0
	for i in n:
		min_profile = minf(min_profile, v[i])
		t_total += ds / maxf(v[i], 1.0)

	# ---------- 4) 路基形态（挖填深度）----------
	# 基准路径：同样的 x/z，但路面高度 = 原始地形高度（零偏离版本）
	var base_path := TrackPath.generate(field, spec)
	for i in n:
		var bp := base_path.points[i]
		base_path.points[i] = Vector3(bp.x, field.base_height(bp.x, bp.z), bp.z)

	var max_cut := 0.0        ## 挖方深度（正数）：路面低于自然地形
	var max_fill := 0.0       ## 填方高度（正数）：路面高于自然地形
	var dev_sum := 0.0
	for i in n:
		var p := path.points[i]
		var base := field.base_height(p.x, p.z)
		var dev := p.y - base
		dev_sum += absf(dev)
		if dev < 0.0:
			max_cut = maxf(max_cut, -dev)
		else:
			max_fill = maxf(max_fill, dev)

	# ---------- 5) 路面横断面（主线 + 每条分叉）----------
	# 横着量 d = 0..6 m（1 m 一格，和高度场网格对齐）：0~4 是路面平直区，4~6 是路肩头两米。
	#   路肩坡度 = d 4→5 这一格的高差（原来的「路面坡度」）
	#   坡度突变 = 某一格的坡度减去前后两格坡度的平均 —— 台阶会在这里冒头，
	#             平缓的岔口岛坡（11~19%）不会
	var road_grade := 0.0
	var road_kink := 0.0
	for e in path.edge_count():
		var pts := path.edge_points(e)
		for k in pts.size():
			var p := pts[k]
			var tan := path.tangent_at_edge(e, k)
			var nrm := Vector3(-tan.z, 0.0, tan.x)
			for side: float in [-1.0, 1.0]:
				var hs := PackedFloat32Array()
				hs.resize(7)
				for d in 7:
					# 真实地形高度（与车压着的网格同源）
					hs[d] = WorldGen.height_at(field, path, p.x + nrm.x * float(d) * side, p.z + nrm.z * float(d) * side)
				var s := PackedFloat32Array()
				s.resize(6)
				for d in 6:
					s[d] = hs[d + 1] - hs[d]
				road_grade = maxf(road_grade, absf(s[4]))
				for d in range(1, 5):
					road_kink = maxf(road_kink, absf(s[d] - (s[d - 1] + s[d + 1]) * 0.5))

	return {
		"tag": tag,
		"menu": is_menu,
		"target": float(spec["length"]),
		"fallback": path.attempts >= TrackPath.MAX_ATTEMPTS,
		"length": path.total_length,
		"min_radius": min_radius,
		"min_profile_speed": min_profile,
		"max_grade": max_grade,
		"lap_phys": t_total,
		"max_cut": max_cut,
		"max_fill": max_fill,
		"avg_dev": dev_sum / float(maxi(n, 1)),
		"road_grade": road_grade,
		"road_kink": road_kink,
		"min_sep": _min_separation(path),
		"forks": path.branches.size(),
		"jumps": path.jumps.size(),
		"fork_fails": _check_forks(path, basin),
		"jump_fails": _check_jumps(path),
	}


## 不相邻路段中心线的最小间距（主线自己 + 每条分叉对主线别处）
##
## 独立于生成器再量一遍：生成器里的检查和这里是两套代码，
## 它要是漏判了（比如弧长窗口算错），这里能抓到。
func _min_separation(path: TrackPath) -> float:
	var best := 1e9
	var n := path.sample_count
	var total := path.total_length
	var step := 6
	# 主线：弧长相距超过 100 m 的两点
	var i := 0
	while i < n:
		var j := i + step
		while j < n:
			var arc := float(j - i) * path.spacing()
			if path.closed:
				arc = minf(arc, total - arc)
			if arc > 100.0:
				var d := Vector2(path.points[i].x - path.points[j].x, path.points[i].z - path.points[j].z).length()
				best = minf(best, d)
			j += step
		i += step
	# 分叉：离主线「岔口 / 并口区间之外」的部分至少 MIN_SEP
	for b in path.branches.size():
		var e := path.branches[b]
		for k in range(0, e.points.size(), step):
			var q := e.points[k]
			var kk := 0
			while kk < n:
				var arc_idx := kk
				if arc_idx < e.from_idx - 40 or arc_idx > e.to_idx + 40:
					var d := Vector2(q.x - path.points[kk].x, q.z - path.points[kk].z).length()
					best = minf(best, d)
				kk += step
	return best


## 分叉体检：返回不合格项（空 = 全合格）
func _check_forks(path: TrackPath, basin: float) -> Array[String]:
	var fails: Array[String] = []
	for b in path.branches.size():
		var e := path.branches[b]
		var tag := "分叉%d" % b
		if e.from_idx >= e.to_idx:
			fails.append("%s 区间反了（%d → %d）" % [tag, e.from_idx, e.to_idx])
			continue
		# 两端必须和主线同高同位置，否则岔口处会有一道台阶
		var a := path.points[e.from_idx]
		var z := path.points[e.to_idx]
		if e.points[0].distance_to(a) > 0.01:
			fails.append("%s 岔口没接在主线上（偏 %.3f m）" % [tag, e.points[0].distance_to(a)])
		if e.points[e.points.size() - 1].distance_to(z) > 0.01:
			fails.append("%s 并口没接在主线上（偏 %.3f m）" % [tag, e.points[e.points.size() - 1].distance_to(z)])
		# 至少比主线那一段短 12 m
		var span := 0.0
		for i in range(e.from_idx, e.to_idx):
			span += path.points[i].distance_to(path.points[i + 1])
		if span - e.length < MIN_FORK_SAVING:
			fails.append("%s 只省 %.1f m（< %.0f）" % [tag, span - e.length, MIN_FORK_SAVING])
		# 最紧弯
		var br := 1e9
		for r in e.radius:
			br = minf(br, r)
		if br < MIN_FORK_RADIUS:
			fails.append("%s 最紧弯 R=%.1f<%.1f" % [tag, br, MIN_FORK_RADIUS])
		# 整个留在盆地里
		for p in e.points:
			if Vector2(p.x, p.z).length() > basin:
				fails.append("%s 出了盆地（%.1f m）" % [tag, Vector2(p.x, p.z).length()])
				break
		# 纵坡
		var bg := 0.0
		for g in e.grade:
			bg = maxf(bg, absf(g))
		if bg > MAX_GRADE:
			fails.append("%s 纵坡 %.1f%%" % [tag, bg * 100.0])
	return fails


## 跳板体检：返回不合格项（空 = 全合格）
func _check_jumps(path: TrackPath) -> Array[String]:
	var fails: Array[String] = []
	for ji in path.jumps.size():
		var j: Dictionary = path.jumps[ji]
		var tag := "跳板%d" % ji
		var edge := int(j["edge"])
		var pts := path.edge_points(edge)
		var start := int(j["start"])
		var lip := int(j["lip"])
		if lip <= start or start < 0 or lip >= pts.size():
			fails.append("%s 区间不对（%d → %d）" % [tag, start, lip])
			continue
		# 坡道底下那段路面必须是平面：楔形道具的底面是平的，路面不平和它就有一条棱
		var ya := pts[start].y
		var yb := pts[lip].y
		var worst := 0.0
		for i in range(start, lip + 1):
			var want := lerpf(ya, yb, float(i - start) / float(lip - start))
			worst = maxf(worst, absf(pts[i].y - want))
		if worst > JUMP_PLANAR_TOL:
			fails.append("%s 底下路面不是平面（偏 %.1f mm）" % [tag, worst * 1000.0])
		# 坡道的长度要接近 JUMP_LENGTH：摆放变换按「起点到坡顶的实际距离」缩放 Z 轴，
		# 而起点 / 坡顶都是采样点（间距 1.34 m），所以允许差一个采样间距
		var xf := path.jump_xform(j)
		var ramp_len := xf.basis.z.length() * TrackPath.JUMP_LENGTH
		var edge_ds := path.spacing() if edge == 0 else path.branches[edge - 1].length / float(maxi(pts.size() - 1, 1))
		if absf(ramp_len - TrackPath.JUMP_LENGTH) > edge_ds + 0.05:
			fails.append("%s 长度 %.2f m（应为 %.0f ± %.2f）" % [tag, ramp_len, TrackPath.JUMP_LENGTH, edge_ds])
		# 坡道两端要正好落在路面上（埋 3 cm 是故意的）
		if absf(xf.origin.y - ya) > 0.05:
			fails.append("%s 入口没贴在路面上（差 %.3f m）" % [tag, xf.origin.y - ya])
		# 弹道体检：按玩家极速从坡顶飞出去，落点必须在路面上（和选址用同一个仿真）
		var ramp_n := lip - start
		var fly := TrackPath._flight_dist(_edge_ys(pts), edge_ds, lip, ramp_n,
			TrackPath.JUMP_FLIGHT_SPEED, TrackPath.JUMP_FLIGHT_MAX)
		if fly < 0.0:
			fails.append("%s 按 %.0f m/s 飞出去 %.0f m 还没落地" % [tag, TrackPath.JUMP_FLIGHT_SPEED, TrackPath.JUMP_FLIGHT_MAX])
		elif fly < TrackPath.JUMP_FLIGHT_MIN:
			fails.append("%s 只飞 %.1f m（至少 %.0f m，等于没跳）" % [tag, fly, TrackPath.JUMP_FLIGHT_MIN])
		else:
			var land_n := int(ceil(fly / edge_ds)) + 1
			var dir := Vector2(pts[mini(lip + 1, pts.size() - 1)].x - pts[lip - 1].x,
				pts[mini(lip + 1, pts.size() - 1)].z - pts[lip - 1].z).normalized()
			var dev := 0.0
			for k in range(lip, mini(lip + land_n, pts.size() - 1) + 1):
				var d := Vector2(pts[k].x - pts[lip].x, pts[k].z - pts[lip].z)
				dev = maxf(dev, absf(d.x * dir.y - d.y * dir.x))
			if dev > TrackPath.JUMP_LANDING_DEV:
				fails.append("%s 落地区偏离起跳方向 %.1f m（超过 %.1f m，车会落到路外）" % [
					tag, dev, TrackPath.JUMP_LANDING_DEV])
		# 两个跳板之间不能太近：飞出去得落在下一个坡道之前
		for jj in range(ji + 1, path.jumps.size()):
			var o: Dictionary = path.jumps[jj]
			if int(o["edge"]) != edge:
				continue
			var gap := absi(int(o["lip"]) - lip)
			if closed_gap(path, edge, gap) < TrackPath.JUMP_HARD_GAP:
				fails.append("%s 和跳板%d 只隔 %.0f m" % [tag, jj, closed_gap(path, edge, gap)])
	return fails


## 一条边的纵断面（跳板弹道体检用）
func _edge_ys(pts: PackedVector3Array) -> PackedFloat32Array:
	var ys := PackedFloat32Array()
	ys.resize(pts.size())
	for i in pts.size():
		ys[i] = pts[i].y
	return ys


## 两个采样点之间沿赛道的距离（闭合环按环绕距离算）
func closed_gap(path: TrackPath, edge: int, gap: int) -> float:
	if edge == 0 and path.closed:
		return float(mini(gap, path.sample_count - gap)) * path.spacing()
	return float(gap) * path.spacing()
