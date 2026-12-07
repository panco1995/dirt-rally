extends SceneTree
## 出生贴合门禁：量化「车放下去那一刻」车与真实碰撞面的关系，并验证车能真的开走。
##
## 为什么必须在「放置瞬间」量，不能等悬架稳了再量：
##   悬架几十帧内就把车压平/抬起，坡度误差与放置高度误差全被吸收 ——
##   实测把三处放置修复（射线取高 / 车身对齐坡度 / 折线插值路面）全部回退，
##   稳态后的数字几乎没差别（车身离地 182~238 mm vs 213~257 mm），
##   门禁全绿、一个缺陷都抓不到。放在放置瞬间量，误差原形毕露：
##   10% 纵坡上车身若水平放置，前后轮的陷入量会差 0.27 m，一眼就能看出来。
##
## 量八个量（地面高度一律用**射线测真实碰撞面**）：
##   胎底平齐度    4 个轮子「陷入量」的最大差值（胎底是不是在同一个平面上）
##   胎底偏差      4 个轮子平均陷入量相对设计值 REST_SAG 的偏差（整体埋 / 整体浮）
##   悬挂净空      4 个悬挂射线起点离地形多远（<= 0 = 射线从地面内部发射，接触退化）
##   底盘角嵌入    底盘盒 4 个底角低于地形多少（>0 就是插进去了）
##   放置偏差      沿赛道全线，「放置高度」与「真实碰撞面」的差（沿全线才看得出取错面）
##   横截面平整度  同一条断面上横向 5 个采样点的高度极差（路面横截面必须是平面）
##   底盘间隙      行驶中底盘盒离真实地面的最小间隙
##   最高速度      出生后 AI 能不能真的开走（被楔住时满油门速度恒为 0）
##
## 不能用 height_at()/sample_height() 当地面基准：
##   后者的实现本身就是被测对象的一部分（压平方式变了它就变），
##   拿它当基准等于自己给自己判卷。射线是唯一的客观参照。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_spawn_fit.gd

## 用例表：菜单里的三张图 + 7 张换种子的图（几何参数跟着地图走，见 gate_cases.gd）
const Cases := preload("res://tools/gate_cases.gd")
const END_FRAME := 280        ## 每个用例跑 4.7 s（要超过 AI 的 4 s 卡死判定阈值）

# --- 判据 ---
const MAX_TIRE_SKEW := 0.05    ## 胎底平齐度上限 5 cm
const MAX_TIRE_DEV := 0.05     ## 胎底平均陷入偏差上限 5 cm
const MIN_SUSP_CLEAR := 0.10   ## 悬挂射线起点离地面的下限 10 cm
const MAX_CORNER_EMBED := 0.01 ## 底盘角嵌入上限 1 cm
const MAX_PLACE_DEV := 0.002   ## 放置高度与真实碰撞面的偏差上限 2 mm（沿赛道全线）
## 路面台阶：同一条断面上横向每 0.5 m 的高差上限 9 cm。
##
## 路面横截面必须是平面 —— 有纵坡时若高度取「最近采样点」而不是折线投影，
## 断面上会出现 1.34 m × 坡度（14% 时 ≈ 19 cm）的台阶。
## 两个已知的、无害的抖动源把上限抬到了 9 cm（实测 10 张图最大 58 mm）：
##   1) 地形是 1 m 网格，14% 纵坡上三角化本身就有 ±3 cm 的横向抖动；
##   2) 分叉口 / 发卡弯顶点处两条路的路面高度按距离混合，岛上有 6% 以内的缓横坡。
## 真正的台阶是 19 cm 量级，和这两个差一个数量级。
const MAX_ROAD_STEP := 0.09
## 横断面采样偏移（米）。只取 ±2 m：WorldGen 用「到最近采样点的距离」判断路面区，
## 边界比 4 m 略大，±3 m 处的 1 m 网格插值会吃到路肩过渡带，量出来的就不是路面了。
const CROSS_OFFS := [-2.0, -1.5, -1.0, -0.5, 0.0, 0.5, 1.0, 1.5, 2.0]
const MIN_CHASSIS_CLEAR := 0.10 ## 行驶中底盘离地间隙下限 10 cm
const MIN_SPEED := 8.0         ## 出生后必须能达到的速度（证明没被楔住）

var _frame := 0
var _case := 0
var _cases: Array[Dictionary] = []
var _started := false
var _measured := false
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _lib: MaterialLib
var _body: StaticBody3D
var _heights: PackedFloat32Array
var _res := 0
var _world_size := 0.0
var _spawn_tf := Transform3D.IDENTITY

var _skew := 0.0            ## 胎底平齐度（4 个轮子陷入量的极差）
var _dev := 0.0             ## 胎底平均陷入量 - REST_SAG
var _susp_clear := 0.0      ## 悬挂射线起点最小净空
var _embed := 0.0           ## 底盘角嵌入
var _sinks: Array[float] = []   ## 4 个轮子各自的陷入量（失败时打印）
var _place_dev := 0.0        ## 沿赛道全线的「放置高度 vs 真实碰撞面」最大偏差
var _grid_dev := 0.0         ## 同上，但用 1 m 网格双线性插值当放置高度（缺陷态 D1 的量级）
var _cross_dev := 0.0        ## 路面台阶：同一条断面上横向每 0.5 m 的最大高差
var _live_clear := 99.0     ## 行驶中最小底盘离地间隙
var _max_speed := 0.0
var _bad := 0


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	_cases = Cases.all()
	print("=== 出生贴合门禁（%d 张图）===" % _cases.size())
	print("  判据: 胎底平齐 <= %.0f mm   胎底偏差 <= %.0f mm   悬挂净空 >= %.0f mm   底盘角嵌入 <= %.0f mm   放置偏差 <= %.0f mm   路面台阶 <= %.0f mm   底盘间隙 >= %.0f mm   速度 >= %.0f m/s" % [
		MAX_TIRE_SKEW * 1000.0, MAX_TIRE_DEV * 1000.0, MIN_SUSP_CLEAR * 1000.0,
		MAX_CORNER_EMBED * 1000.0, MAX_PLACE_DEV * 1000.0, MAX_ROAD_STEP * 1000.0,
		MIN_CHASSIS_CLEAR * 1000.0, MIN_SPEED])
	print("  用例          胎底平齐   胎底偏差   悬挂净空   底盘角嵌入   放置偏差   路面台阶   最高速   判定")


## 4 个轮子的悬挂挂点 + 轮半径（从车上的实际轮子读，不写死常量）
##
## 为什么不写死：车模的轮距 / 轮半径每台车都不一样，
## 拿旧常量去量新车，量出来的「胎底陷入量」全是假的。
func _wheel_locals() -> Array:
	var out: Array = []
	for c in _car.get_children():
		if c is VehicleWheel3D:
			var w := c as VehicleWheel3D
			out.append({"pos": w.position, "radius": w.wheel_radius})
	return out


## 底盘碰撞盒的 4 个底角（局部坐标）。盒体尺寸从车上的 CollisionShape3D 读。
func _chassis_corners() -> Array:
	var out: Array = []
	for c in _car.get_children():
		if c is CollisionShape3D:
			var cs := c as CollisionShape3D
			var box := cs.shape as BoxShape3D
			if box == null:
				continue
			var hx := box.size.x * 0.5
			var hz := box.size.z * 0.5
			var y := cs.position.y - box.size.y * 0.5
			for sx: float in [-hx, hx]:
				for sz: float in [-hz, hz]:
					out.append(Vector3(cs.position.x + sx, y, cs.position.z + sz))
			break
	return out


func _start_case() -> void:
	# 切换用例时必须把上一张地形从物理空间里摘掉 ——
	# 否则多个种子的高度场会叠在同一个空间里，车开在最高的那张上，
	# 测出来的现象全是假的（这个坑踩过一次）。
	if _body != null and is_instance_valid(_body):
		root.remove_child(_body)
		_body.queue_free()

	var case_d: Dictionary = _cases[_case]
	var built := Cases.build_world(case_d, _lib)
	_path = built["path"]
	var world: Dictionary = built["world"]

	_body = StaticBody3D.new()
	var cs := CollisionShape3D.new()
	cs.shape = world["shape"]
	_body.add_child(cs)
	root.add_child(_body)
	_heights = world["heights"]
	_res = world["res"]
	_world_size = world["world_size"]

	# 自检：物理空间里必须只有当前这一张地形
	var n_bodies := 0
	for c in root.get_children():
		if c is StaticBody3D:
			n_bodies += 1
	if n_bodies != 1:
		push_error("物理空间里有 %d 个地形体（应为 1）—— 测试结果不可信！" % n_bodies)

	_car = CarFactory.build_default(_lib, "T")
	_car.grip = RallyCar.DEFAULT_GRIP
	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	var gy := WorldGen.place_height(root.get_world_3d().direct_space_state,
		world["heights"], world["res"], world["world_size"], p.x, p.z)
	_car.place_on_ground(Vector3(p.x, 0, p.z), gy, atan2(-tan.x, -tan.z), _path.surface_normal(idx))
	root.add_child(_car)
	# 记下「放下去那一刻」的姿态：悬架一动，这个信息就没了
	_spawn_tf = _car.global_transform

	_driver = AIDriver.new()
	_driver.setup(_car, _path.build_route())
	_driver.active = true
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	root.add_child(_driver)

	_measured = false
	_skew = 0.0
	_dev = 0.0
	_susp_clear = 0.0
	_embed = 0.0
	_place_dev = 0.0
	_grid_dev = 0.0
	_sinks.clear()
	_live_clear = 99.0
	_max_speed = 0.0


func _process(_delta: float) -> bool:
	_frame += 1
	if not _started:
		_started = true
		_start_case()
		return false

	# 放置后的第一个物理步之后立刻量「放置瞬间」的几何关系。
	# （_frame 在用例切换时会被重置，不能拿帧号当触发条件 —— 那样只有第一个用例测得到。）
	if not _measured:
		_measured = true
		_measure_spawn()

	_live_clear = minf(_live_clear, _measure_live())
	_max_speed = maxf(_max_speed, _car.speed)

	if _frame >= END_FRAME:
		var ok := _skew <= MAX_TIRE_SKEW \
			and absf(_dev) <= MAX_TIRE_DEV \
			and _susp_clear >= MIN_SUSP_CLEAR \
			and _embed <= MAX_CORNER_EMBED \
			and _place_dev <= MAX_PLACE_DEV \
			and _cross_dev <= MAX_ROAD_STEP \
			and _live_clear >= MIN_CHASSIS_CLEAR \
			and _max_speed >= MIN_SPEED \
			and _driver.recoveries == 0
		print("  %-12s %8.1f mm %8.1f mm %8.1f mm %8.1f mm %8.1f mm %8.1f mm %7.1f m/s   %s" % [
			str(_cases[_case]["tag"]), _skew * 1000.0, _dev * 1000.0, _susp_clear * 1000.0,
			_embed * 1000.0, _place_dev * 1000.0, _cross_dev * 1000.0,
			_max_speed, "✓ 通过" if ok else "✗ 不合格"])
		if not ok:
			_bad += 1
			print("      4 轮陷入量: %s mm" % str(_sinks.map(func(v: float) -> String:
				return "%.0f" % (v * 1000.0))))
			print("      行驶最小离地 %.0f mm   AI 救援 %d 次   网格取高的最大偏差 %.0f mm" % [
				_live_clear * 1000.0, _driver.recoveries, _grid_dev * 1000.0])
		_case += 1
		if _case >= _cases.size():
			print("")
			if _bad == 0:
				print(">>> %d 张图的出生状态全部正常（胎底平齐、无陷地、车能开走）" % _cases.size())
			else:
				print(">>> %d / %d 张图不合格" % [_bad, _cases.size()])
			# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
			quit(0 if _bad == 0 else 1)
			return true
		_frame = 1
		_started = false
		_car.queue_free()
		_car = null
		_driver.queue_free()
		_driver = null
		return false
	return false


## 放置瞬间的几何关系：
##   胎底陷入量  = 该轮正下方的真实地面高度 - 轮子接地点高度（设计值 = REST_SAG）
##   悬挂净空    = 悬挂射线起点离真实地面的高度（<= 0 说明射线从地面内部发射）
##   底盘角嵌入  = 真实地面高度 - 底盘盒底角高度（> 0 就是插进去了）
func _measure_spawn() -> void:
	var space := root.get_world_3d().direct_space_state
	var skip: Array[RID] = [_car.get_rid()]
	_sinks.clear()
	var susp := 99.0
	for wl in _wheel_locals():
		var attach: Vector3 = _spawn_tf * wl["pos"]
		var g := WorldGen.ground_y_ray(space, attach.x, attach.z, skip)
		if is_nan(g):
			continue
		susp = minf(susp, attach.y - g)
		# 接地点 = 挂点沿车身 up 方向下沉（静长 + 轮半径）
		var radius: float = wl["radius"]
		var bottom: Vector3 = attach - _spawn_tf.basis.y * (RallyCar.WHEEL_REST + radius)
		_sinks.append(g - bottom.y)
	_susp_clear = susp
	if _sinks.size() >= 2:
		var lo := _sinks[0]
		var hi := _sinks[0]
		var sum := 0.0
		for s in _sinks:
			lo = minf(lo, s)
			hi = maxf(hi, s)
			sum += s
		_skew = hi - lo
		_dev = sum / float(_sinks.size()) - RallyCar.REST_SAG
	# 底盘盒 4 个底角（尺寸从车上的碰撞盒读）
	for lc in _chassis_corners():
		var c: Vector3 = _spawn_tf * lc
		var g := WorldGen.ground_y_ray(space, c.x, c.z, skip)
		if is_nan(g):
			continue
		_embed = maxf(_embed, g - c.y)
	_measure_place_dev(space, skip)


## 沿赛道全线量「放置高度 vs 真实碰撞面」的偏差。
##
## 放置高度取错了（用 1 m 网格双线性插值而不是射线）就是「出生即陷地」的根因，
## 但偏差在出生点可能只有几毫米 —— 沿全线采样才看得出来。
## _grid_dev 是「假如改用网格插值取高」会出现的偏差，判定用的是 _place_dev
## （游戏真正走的那条路径）。
func _measure_place_dev(space: PhysicsDirectSpaceState3D, skip: Array[RID]) -> void:
	var n := _path.sample_count
	var step := 7
	for i in range(0, n, step):
		var p := _path.points[i]
		var tan := _path.tangent_at(i)
		var side := Vector3(-tan.z, 0.0, tan.x).normalized()
		# 路面台阶：同一条断面上横向每 0.5 m 的高差（判据见 MAX_ROAD_STEP）。
		var hs := PackedFloat32Array()
		for off: float in CROSS_OFFS:
			var x := p.x + side.x * off
			var z := p.z + side.z * off
			var g := WorldGen.ground_y_ray(space, x, z, skip)
			if is_nan(g):
				hs.clear()
				break
			hs.append(g)
			var truth := g
			var game_y := WorldGen.place_height(space, _heights, _res, _world_size, x, z, skip)
			_place_dev = maxf(_place_dev, absf(game_y - truth))
			var grid_y := WorldGen.sample_height(_heights, _res, _world_size, x, z)
			_grid_dev = maxf(_grid_dev, absf(grid_y - truth))
		for k in range(1, hs.size()):
			_cross_dev = maxf(_cross_dev, absf(hs[k] - hs[k - 1]))


## 当前车姿下底盘盒离真实地面的最小间隙
func _measure_live() -> float:
	var space := root.get_world_3d().direct_space_state
	var skip: Array[RID] = [_car.get_rid()]
	var clear := 99.0
	for sx: float in [-0.90, 0.90]:
		for sz: float in [-1.95, 1.95]:
			var c: Vector3 = _car.global_transform * Vector3(sx, 0.38, sz)
			var g := WorldGen.ground_y_ray(space, c.x, c.z, skip)
			if is_nan(g):
				continue
			clear = minf(clear, c.y - g)
	return clear
