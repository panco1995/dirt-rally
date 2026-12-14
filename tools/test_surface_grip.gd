extends SceneTree
## 路面抓地力门禁：**路面内是柏油（更抓地），路面外是野地（更滑）**。
##
## 为什么要有这道门禁：
##   路面是**视觉**上的（着色器按横向偏移画柏油 + 标线），
##   抓地力是**物理**上的（轮胎按赛道几何查摩擦系数）——
##   两条路各写各的，早晚跑偏。这个门禁守的是四个会**静默**出错的点：
##     1) 边界算错：路面内外判反了 / 路面上算成了野地
##     2) 查询函数失效：查出来恒为 0（全场野地）或恒为 1（连野地都是柏油）
##     3) 没接上：车没把 track_path 挂上，轮胎永远拿野地摩擦
##     4) 物理没生效：摩擦系数改了但车开起来没区别（改了但没被轮胎模型用上）
##
## ⚠️ 「路面内 = 柏油」这条边界必须跟**靠右行驶**兼容：
##   车走的是右侧车道（离中线 2 m），那条线上必须仍然是柏油，
##   否则 AI 会开在自己挖的土路上。
##
## 场景用的是**平整试验场**（跟 bench_handling 一样），不建地形：
##   权重是二维查询（只看 x/z），跟地形高度无关；
##   平地还能让同一个弯道在两次跑里完全一样，测出来的差别就是路面本身。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_surface_grip.gd

const Cases := preload("res://tools/gate_cases.gd")

## --- 判据 ---
const ON_ROAD_WEIGHT := 0.99        ## 路面内（路面中心、右车道）的权重下限
const OFF_ROAD_WEIGHT := 0.01        ## 路面外（路肩、野地）的权重上限
const COF_TOL := 0.02               ## 轮胎摩擦系数的判等容差
## 柏油车的极限侧向加速度必须比野地车高（比例）。
## 实测（平地 8 m/s 全打方向）：柏油 14.4 m/s² vs 土路 13.3 m/s²（约 +8%）。
## 判据放到 1.02 是留噪声余量 —— 它的作用不是量差距，
## 而是抓住「摩擦系数改了但轮胎模型没吃进去」这种退化。
const MIN_LATERAL_RATIO := 1.02
const TURN_SPEED := 8.0             ## 侧向力测试的目标车速（m/s）
const TURN_FRAMES := 180            ## 测量帧数（3 s）
## 路面外那一侧的距离（米）：离赛道越远越保险 ——
## 弯道处「垂直于切线往外 6 m」那个点可能还压在路面里（弯内侧的另一段赛道），
## 所以下面用 _find_offroad 扫一个**保证**权重为 0 的点。
const OFF_ROAD_OFFSET := 6.0

var _fails: Array[String] = []
var _lib: MaterialLib
var _path: TrackPath
var _car: RallyCar
var _idx := 0                ## 测量的采样点
var _offroad := Vector3.ZERO ## 保证在路面外的一个点
var _phase := 0
var _frame := 0
var _use_asphalt := true
var _peak := 0.0
var _avg := 0.0
var _cnt := 0
var _peak_dirt := 0.0
var _avg_dirt := 0.0
var _peak_asphalt := 0.0
var _avg_asphalt := 0.0


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== 路面抓地力门禁 ===")
	_check_constants()
	for c: Dictionary in Cases.menu_cases():
		_check_weight(TrackPath.generate(c["spec"]), str(c["tag"]))
	if not _fails.is_empty():
		_finish()
		return
	_build()


## 三个地方各存了一份「路面半宽」，必须相等。
## 不等的话「视觉上是柏油」和「物理上是柏油」的范围就会错开。
func _check_constants() -> void:
	print("--- 常量一致性 ---")
	var a := RoadMesh.HALF_WIDTH
	var b := TrackPath.ROAD_HALF_WIDTH
	var c := WorldGen.ROAD_HALF_WIDTH
	print("  路面半宽  RoadMesh %.2f  TrackPath %.2f  WorldGen %.2f   柏油倍率 %.2f   右车道偏移 %.2f" % [
		a, b, c, RallyCar.ASPHALT_FRICTION_RATIO, TrackPath.RIGHT_LANE_OFFSET])
	if absf(a - b) > 0.001 or absf(a - c) > 0.001:
		_fails.append("路面半宽三处不一致（RoadMesh %.2f / TrackPath %.2f / WorldGen %.2f）" % [a, b, c])
	if absf(RallyCar.ASPHALT_FRICTION_RATIO - 1.25) > 0.001:
		_fails.append("柏油抓地倍率被改成了 %.3f（基准是 1.25）" % RallyCar.ASPHALT_FRICTION_RATIO)
	# 车道偏移必须在路面里：车走右车道，右车道中心离中线 2 m，
	# 路面半宽 4 m —— 偏移超过半宽的话车就在路肩上了。
	if TrackPath.RIGHT_LANE_OFFSET <= 0.0 or TrackPath.RIGHT_LANE_OFFSET >= b:
		_fails.append("右车道偏移 %.2f m 不在路面内（半宽 %.2f）" % [TrackPath.RIGHT_LANE_OFFSET, b])


## 数据层：权重算得对不对、查询函数给不给得对。
func _check_weight(path: TrackPath, tag: String) -> Dictionary:
	var n := path.points.size()
	var out := {}
	# 路面中心：路面内
	var center := path.surface_weight_at(path.points[0].x, path.points[0].z)
	# 右车道（靠右行驶，车真正走的那条线）：必须还是路面内
	var right := _lane_probe(path, 0, TrackPath.RIGHT_LANE_OFFSET)
	# 左半幅：也是路面内（整条路都是柏油）
	var left := _lane_probe(path, 0, -TrackPath.RIGHT_LANE_OFFSET)
	# 路肩（当地路面边缘外 2 m）与野地（边缘外 20 m）：路面外
	#
	# 路面半宽**逐点变**（外置赛道的真实路宽：12 ~ 24 m 宽），
	# 所以「路肩」要按**当地**的半宽算 ——
	# 拿固定的 6 m 去探，24 m 宽的路段上那点还在柏油里。
	var hw0 := path.half_width_at(0)
	var shoulder := _lane_probe(path, 0, hw0 + 2.0)
	var wild := _lane_probe(path, 0, hw0 + 20.0)
	# 分叉（岔出去的那条路）也是柏油：路面全线统一。
	# 没有分叉的图**不查这条** —— forks = 0 是合法的地图配置
	#（外置赛道路线一律没有分叉，见 TrackPath.from_external）。
	# 没有分叉却按「分叉权重是 0」判失败，等于把「这张图没有分叉」
	# 误报成「分叉的路面不是柏油」。
	var branch := 0.0
	var has_branch := false
	for e: TrackPath.Edge in path.branches:
		if e.points.size() < 2:
			continue
		has_branch = true
		var mid := e.points[e.points.size() / 2]
		branch = maxf(branch, path.surface_weight_at(mid.x, mid.z))

	# 查询函数不能破坏共享的最近点结果（tire_marks / hud / 进度都靠它）
	var p0 := path.points[0]
	path.nearest(p0.x, p0.z)
	var idx0 := path.last_index
	var dist0 := path.last_dist
	path.surface_weight_at(p0.x + 5.0, p0.z)
	var clobbered := path.last_index != idx0 or absf(path.last_dist - dist0) > 1e-6

	print("--- 权重（%s）---" % tag)
	print("  路面中心 %.3f   右车道 %.3f   左半幅 %.3f   路肩(6m) %.3f   野地(20m) %.3f   分叉最高 %s" % [
		center, right, left, shoulder, wild,
		("%.3f" % branch) if has_branch else "（这张图没有分叉）"])
	if center < ON_ROAD_WEIGHT:
		_fails.append("[%s] 路面中心的权重只有 %.3f" % [tag, center])
	if right < ON_ROAD_WEIGHT:
		_fails.append("[%s] 右车道（车走的那条线）权重只有 %.3f —— 车会开在野地上" % [tag, right])
	if left < ON_ROAD_WEIGHT:
		_fails.append("[%s] 左半幅的权重只有 %.3f" % [tag, left])
	if shoulder > OFF_ROAD_WEIGHT:
		_fails.append("[%s] 路肩上查出来 %.3f 的路面权重" % [tag, shoulder])
	if wild > OFF_ROAD_WEIGHT:
		_fails.append("[%s] 野地里查出来 %.3f 的路面权重" % [tag, wild])
	if has_branch and branch < ON_ROAD_WEIGHT:
		_fails.append("[%s] 分叉上查出来 %.3f 的路面权重（支线也是柏油）" % [tag, branch])
	if clobbered:
		_fails.append("[%s] surface_weight_at 把共享的最近点查询结果冲掉了" % tag)
	out["center"] = center
	return out


## 相对赛道中线横向偏移 offset 米处的权重（offset > 0 = 行驶方向的右侧）
func _lane_probe(path: TrackPath, idx: int, offset: float) -> float:
	var p := path.points[idx]
	var tan := path.tangent_at(idx)
	var right := TrackPath.right_of(tan)
	var q := p + right * offset
	return path.surface_weight_at(q.x, q.z)


## 物理层：一张平整试验场 + 一台真的车。
func _build() -> void:
	var c := Cases.menu_case("desert")
	_path = TrackPath.generate(c["spec"])

	# 平整试验场：顶面在 y=0
	var body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(900.0, 4.0, 900.0)
	cs.shape = box
	cs.position = Vector3(0, -2.0, 0)
	body.add_child(cs)
	root.add_child(body)

	_car = CarFactory.build_default(_lib, "T")
	_car.track_path = _path
	root.add_child(_car)

	_idx = _path.sample_count / 4
	_offroad = _find_offroad(_idx)
	_path.nearest(_offroad.x, _offroad.z)
	print("--- 物理（desert）---")
	print("  测量点 #%d   野地点离赛道 %.1f m" % [_idx, _path.last_dist])
	_phase = 0


## 找一个**保证在路面外**的点：往赛道两侧逐级往外扫，
## 第一个权重为 0 的点就是它。
##
## 为什么不能直接用「垂直于切线往外 6 m」：
##   弯道上往外 6 m 可能正好压在**另一段赛道**上（弯内侧），
##   那样测的就不是野地了 —— 权重会是 1，滤帧逻辑会把整轮采样全丢掉。
func _find_offroad(idx: int) -> Vector3:
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var right := TrackPath.right_of(tan)
	for off: float in [10.0, 20.0, 35.0, 55.0, 80.0, 120.0]:
		for s: float in [1.0, -1.0]:
			var q := p + right * off * s
			if _path.surface_weight_at(q.x, q.z) <= 0.001:
				return q
	return p


## 把车放到某个采样点上（试验场是平的，高度就是 0）
## lateral > 0 = 相对中线往右偏（米）
func _place_at(idx: int, lateral: float = 0.0) -> void:
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	if absf(lateral) > 0.001:
		p += TrackPath.right_of(tan) * lateral
	_place_at_pos(p, tan)


## 把车放到一个世界坐标上，朝向跟着切线
func _place_at_pos(p: Vector3, tan: Vector3) -> void:
	_car.place_on_ground(Vector3(p.x, 0.0, p.z), 0.0, atan2(-tan.x, -tan.z), Vector3.UP)
	_car.linear_velocity = Vector3.ZERO
	_car.angular_velocity = Vector3.ZERO
	_car.throttle_input = 0.0
	_car.brake_input = 0.0
	_car.steering_input = 0.0


func _process(_delta: float) -> bool:
	_frame += 1
	match _phase:
		0:
			# 路面内：看轮胎拿到的摩擦系数
			_place_at(_idx)
			if _frame >= 20:
				_check_cof("路面内", _car, 1.0)
				_phase = 1
				_frame = 0
		1:
			# 路面外：同样看摩擦系数
			_place_at_pos(_offroad, _path.tangent_at(_idx))
			if _frame >= 20:
				_check_cof("路面外", _car, 0.0)
				_phase = 2
				_frame = 0
		2:
			# 侧向力 A/B 的准备：
			#   柏油场 = 整个场都是柏油；野地场 = 整个场都是野地。
			# 必须用 surface_force 整体强制 —— 这条 8 m 宽的赛道上做不了
			# 持续饱和的转弯（满舵 0.5 秒就开出路肩），不强制的话
			# 测到的两轮其实是同一种地面。
			_path.surface_force = 1.0 if _use_asphalt else 0.0
			_place_at(_idx)
			_car.throttle_input = 0.5
			_car.steering_input = 0.0
			_phase = 3
		3:
			if _car.speed >= TURN_SPEED:
				_car.throttle_input = 0.2
				_car.steering_input = 1.0
				_peak = 0.0
				_avg = 0.0
				_cnt = 0
				_frame = 0
				_phase = 4
		4:
			# 地面已经被整体强制了（surface_force），每一帧都算数。
			var lat := absf(_car.speed * _car.angular_velocity.y)
			_peak = maxf(_peak, lat)
			_avg += lat
			_cnt += 1
			if _frame >= TURN_FRAMES:
				if _use_asphalt:
					_peak_asphalt = _peak
					_avg_asphalt = _avg / float(maxi(_cnt, 1))
					_use_asphalt = false
					_phase = 2
					_frame = 0
				else:
					_peak_dirt = _peak
					_avg_dirt = _avg / float(maxi(_cnt, 1))
					_finish()
					return true
	return false


## 4 个轮子拿到的摩擦系数：路面内应该是柏油（野地 × 1.25），路面外应该是野地。
func _check_cof(what: String, car: RallyCar, mask: float) -> void:
	var dirt := car.base_friction * car.grip
	var asphalt := dirt * RallyCar.ASPHALT_FRICTION_RATIO
	var want := lerpf(dirt, asphalt, mask)
	var vals: Array[float] = []
	for w in car.wheel_array:
		vals.append(w.current_cof)
	var worst := 0.0
	for v in vals:
		worst = maxf(worst, absf(v - want))
	print("  %s：轮胎摩擦系数 %s   期望 %.3f" % [what, str(vals), want])
	if worst > COF_TOL:
		_fails.append("%s 的轮胎摩擦系数是 %s，期望 %.3f" % [what, str(vals), want])


func _finish() -> void:
	# 恢复正常（别把测试开关留在赛道对象上）
	if _path != null:
		_path.surface_force = -1.0
	print("  侧向力  柏油 峰值 %.2f m/s² / 均值 %.2f   野地 峰值 %.2f m/s² / 均值 %.2f   峰值比 %.3f（下限 %.2f）" % [
		_peak_asphalt, _avg_asphalt, _peak_dirt, _avg_dirt,
		_peak_asphalt / maxf(_peak_dirt, 0.001), MIN_LATERAL_RATIO])
	if _peak_asphalt <= 0.0 or _peak_dirt <= 0.0:
		_fails.append("侧向力没测到（柏油 %.2f / 野地 %.2f）" % [_peak_asphalt, _peak_dirt])
	elif _peak_asphalt / _peak_dirt < MIN_LATERAL_RATIO:
		_fails.append("柏油车的极限侧向加速度没有更高（%.2f vs %.2f）—— 摩擦系数改了但轮胎模型没吃进去" % [
			_peak_asphalt, _peak_dirt])

	print("")
	if _fails.is_empty():
		print("=== 全部通过 ===")
	else:
		print("=== 失败 %d 项 ===" % _fails.size())
		for f in _fails:
			print("  ✗ %s" % f)
	quit(1 if not _fails.is_empty() else 0)
