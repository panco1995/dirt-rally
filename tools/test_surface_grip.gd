extends SceneTree
## 柏油抓地力门禁：高速段的柏油**真的**比土路更抓地。
##
## 为什么要有这道门禁：
##   柏油是**视觉**上的混合（路面着色器按 UV2.x 混柏油 / 土路贴图），
##   抓地力是**物理**上的混合（轮胎按赛道几何插值摩擦系数）——
##   两条路各写各的，早晚跑偏。这个门禁守的是四个会**静默**出错的点：
##     1) 权重算错：直道没铺柏油 / 弯道铺成柏油 / 越野支线铺成柏油
##     2) 查询函数失效：查出来恒为 0（全土路）或恒为 1（全柏油）
##     3) 没接上：车没把 track_path 挂上，轮胎永远拿土路摩擦
##     4) 物理没生效：摩擦系数改了但车开起来没区别（改了但没被轮胎模型用上）
##
## 场景用的是**平整试验场**（跟 bench_handling 一样），不建地形：
##   路面权重是二维查询（只看 x/z），跟地形高度无关；
##   平地还能让同一个弯道在两次跑里完全一样，测出来的差别就是路面本身。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_surface_grip.gd

const Cases := preload("res://tools/gate_cases.gd")

## --- 判据 ---
const MIN_STRAIGHT_WEIGHT := 0.60   ## 真直道上的柏油权重下限
const MAX_CORNER_WEIGHT := 0.40     ## 急弯上的柏油权重上限
const MAX_OFFROAD_WEIGHT := 0.001   ## 路外 / 路肩的柏油权重上限（必须是 0）
const COF_TOL := 0.02               ## 轮胎摩擦系数的判等容差
## 柏油车的极限侧向加速度必须比土路车高（比例）。
## 实测（平地 8 m/s 全打方向）：柏油 14.4 m/s² vs 土路 13.3 m/s²（约 +8%）。
## 判据放到 1.02 是留噪声余量 —— 它的作用不是量差距，
## 而是抓住「摩擦系数改了但轮胎模型没吃进去」这种退化。
const MIN_LATERAL_RATIO := 1.02
const TURN_SPEED := 8.0             ## 侧向力测试的目标车速（m/s）
const TURN_FRAMES := 180            ## 测量帧数（3 s）

var _fails: Array[String] = []
var _lib: MaterialLib
var _path: TrackPath
var _car: RallyCar
var _idx_asphalt := -1     ## 柏油最重的一段的中点
var _idx_dirt := -1        ## 土路急弯上的点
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
var _saved_mask := PackedFloat32Array()


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	print("=== 路面抓地力门禁 ===")
	_check_constants()
	for c: Dictionary in Cases.menu_cases():
		_check_mask(TrackPath.generate(
			TerrainField.new(int(c["seed"]), float(c["rim_start"]), float(c["rim_width"]),
				Biome.terrain_of(str(c.get("theme", Biome.DESERT)))), c["spec"]), str(c["tag"]))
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
	print("  路面半宽  RoadMesh %.2f  TrackPath %.2f  WorldGen %.2f   柏油倍率 %.2f" % [
		a, b, c, RallyCar.ASPHALT_FRICTION_RATIO])
	if absf(a - b) > 0.001 or absf(a - c) > 0.001:
		_fails.append("路面半宽三处不一致（RoadMesh %.2f / TrackPath %.2f / WorldGen %.2f）" % [a, b, c])
	if absf(RallyCar.ASPHALT_FRICTION_RATIO - 1.25) > 0.001:
		_fails.append("柏油抓地倍率被改成了 %.3f（基准是 1.25）" % RallyCar.ASPHALT_FRICTION_RATIO)


## 数据层：权重算得对不对、查询函数给不给得对。
func _check_mask(path: TrackPath, tag: String) -> void:
	var n := path.points.size()
	if path.surface_mask.size() != n:
		_fails.append("surface_mask 长度 %d ≠ 采样点数 %d" % [path.surface_mask.size(), n])
		return
	# 直道 / 急弯 的平均权重（判据跟 test_road_uv 一样）
	var s_sum := 0.0
	var s_cnt := 0
	var c_sum := 0.0
	var c_cnt := 0
	var qs_sum := 0.0
	var qs_cnt := 0
	var qc_sum := 0.0
	var qc_cnt := 0
	for i in n:
		var r := path.radius_profile[i]
		var w := path.surface_weight_at(path.points[i].x, path.points[i].z)
		if r >= TrackPath.ASPHALT_R_HI:
			s_sum += path.surface_mask[i]
			qs_sum += w
			s_cnt += 1
			qs_cnt += 1
		elif r <= TrackPath.ASPHALT_R_LO:
			c_sum += path.surface_mask[i]
			qc_sum += w
			c_cnt += 1
			qc_cnt += 1
	var straight := s_sum / float(maxi(s_cnt, 1))
	var corner := c_sum / float(maxi(c_cnt, 1))
	var q_straight := qs_sum / float(maxi(qs_cnt, 1))
	var q_corner := qc_sum / float(maxi(qc_cnt, 1))

	# 分叉（越野支线）全程土路
	var branch_max := 0.0
	for e: TrackPath.Edge in path.branches:
		if e.points.size() < 2:
			continue
		var mid := e.points[e.points.size() / 2]
		branch_max = maxf(branch_max, path.surface_weight_at(mid.x, mid.z))

	# 路肩（横向 6 m，路面 4 m 之外）与路外（横向 20 m）都不是柏油
	var off_max := 0.0
	for i in range(0, n, 13):
		var p := path.points[i]
		var tan := path.tangent_at(i)
		var side := Vector3(-tan.z, 0.0, tan.x).normalized()
		for off: float in [6.0, 20.0]:
			var q := p + side * off
			off_max = maxf(off_max, path.surface_weight_at(q.x, q.z))

	# 查询函数不能破坏共享的最近点结果（tire_marks / hud / 进度都靠它）
	var p0 := path.points[0]
	path.nearest(p0.x, p0.z)
	var idx0 := path.last_index
	var dist0 := path.last_dist
	path.surface_weight_at(p0.x + 5.0, p0.z)
	var clobbered := path.last_index != idx0 or absf(path.last_dist - dist0) > 1e-6

	print("--- 权重（%s）---" % tag)
	print("  权重表 直道 %.3f  急弯 %.3f   查询值 直道 %.3f  急弯 %.3f   分叉最高 %.3f   路外最高 %.3f" % [
		straight, corner, q_straight, q_corner, branch_max, off_max])
	if straight < MIN_STRAIGHT_WEIGHT:
		_fails.append("[%s] 直道的柏油权重只有 %.3f" % [tag, straight])
	if corner > MAX_CORNER_WEIGHT:
		_fails.append("[%s] 急弯的柏油权重有 %.3f" % [tag, corner])
	if q_straight < MIN_STRAIGHT_WEIGHT:
		_fails.append("[%s] 直道上查出来的柏油权重只有 %.3f（查询函数跟权重表对不上）" % [tag, q_straight])
	if q_corner > MAX_CORNER_WEIGHT:
		_fails.append("[%s] 急弯上查出来的柏油权重有 %.3f" % [tag, q_corner])
	if branch_max > MAX_OFFROAD_WEIGHT:
		_fails.append("[%s] 分叉（越野支线）上查出来 %.3f 的柏油权重" % [tag, branch_max])
	if off_max > MAX_OFFROAD_WEIGHT:
		_fails.append("[%s] 路肩 / 路外查出来 %.3f 的柏油权重" % [tag, off_max])
	if clobbered:
		_fails.append("[%s] surface_weight_at 把共享的最近点查询结果冲掉了" % tag)


## 物理层：一张平整试验场 + 一台真的车。
func _build() -> void:
	var c := Cases.menu_case("desert")
	var field := TerrainField.new(int(c["seed"]), float(c["rim_start"]), float(c["rim_width"]),
		Biome.terrain_of(str(c.get("theme", Biome.DESERT))))
	_path = TrackPath.generate(field, c["spec"])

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

	# 柏油点：最长的连续高权重段的中点（车要能一直待在柏油上）
	var n := _path.sample_count
	var best_a := -1
	var best_b := -1
	var a := 0
	while a < n:
		if _path.surface_mask[a] >= 0.60:
			var b := a
			while b + 1 < n and _path.surface_mask[b + 1] >= 0.60:
				b += 1
			if b - a > best_b - best_a:
				best_a = a
				best_b = b
			a = b + 1
		else:
			a += 1
	_idx_asphalt = (best_a + best_b) / 2
	for i in n:
		if _path.surface_mask[i] <= 0.05:
			_idx_dirt = i
			break
	print("--- 物理（desert）---")
	print("  柏油点 #%d（权重 %.3f）   土路点 #%d（权重 %.3f）" % [
		_idx_asphalt, _path.surface_mask[_idx_asphalt],
		_idx_dirt, _path.surface_mask[_idx_dirt]])
	if _idx_asphalt < 0 or _idx_dirt < 0:
		_fails.append("desert 图上找不到柏油段或土路段")
		_finish()
		return
	_saved_mask = _path.surface_mask
	_phase = 0


## 把车放到某个采样点上（试验场是平的，高度就是 0）
func _place_at(idx: int) -> void:
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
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
			# 柏油点：看轮胎拿到的摩擦系数
			_place_at(_idx_asphalt)
			if _frame >= 20:
				_check_cof("柏油点", _car, _path.surface_mask[_idx_asphalt])
				_phase = 1
				_frame = 0
		1:
			# 土路点：同样看摩擦系数
			_place_at(_idx_dirt)
			if _frame >= 20:
				_check_cof("土路点", _car, _path.surface_mask[_idx_dirt])
				_phase = 2
				_frame = 0
		2:
			# 侧向力 A/B 的准备：整块地统一成柏油 / 统一成土路
			_place_at(_idx_asphalt)
			var m := _saved_mask
			m.fill(1.0 if _use_asphalt else 0.0)
			_path.surface_mask = m
			_car.track_path = _path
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


## 4 个轮子拿到的摩擦系数：柏油段应该接近土路 × 1.25，弯道应该就是土路。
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
	print("  侧向力  柏油 峰值 %.2f m/s² / 均值 %.2f   土路 峰值 %.2f m/s² / 均值 %.2f   峰值比 %.3f（下限 %.2f）" % [
		_peak_asphalt, _avg_asphalt, _peak_dirt, _avg_dirt,
		_peak_asphalt / maxf(_peak_dirt, 0.001), MIN_LATERAL_RATIO])
	if _peak_asphalt <= 0.0 or _peak_dirt <= 0.0:
		_fails.append("侧向力没测到（柏油 %.2f / 土路 %.2f）" % [_peak_asphalt, _peak_dirt])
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
