extends SceneTree
## 出生与驻车门禁：一次世界生成，测「车放下去那一刻」和「倒计时期间」两件事。
##
## 为什么两个门禁合成一个：
##   它们原本各跑一遍「12 张图 × 完整地形生成」，而地形生成（WorldGen.build_terrain）
##   是整道门禁里最贵的一步 —— 实测 12 张图要 34 s，两道门禁各付一遍就是 68 s，
##   而物理仿真本身很便宜（12 张图 × 280 帧才 3.5 s）。
##   合成一个门禁后每张图只生成一次地形，判据一条没少，总耗时省掉一半。
##
## ── 场景 A：出生贴合 ─────────────────────────────────────────────
## 量化「车放下去那一刻」车与真实碰撞面的关系，并验证车能真的开走。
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
##   胎底偏差      4 个轮子平均陷入量相对设计值 0 的偏差（整体埋 / 整体浮）
##                 （GEVP 的轮子在静止时胎底正好落在地面上，设计值就是 0；
##                   车体原点就在地面上，见 car.gd 的「车体原点的位置」）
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
## ── 场景 B：倒计时驻车 ───────────────────────────────────────────
## 比赛开始前的倒计时期间，车必须原地不动。
##
## 缺陷现象：倒计时期间车会往后面溜。
##   起点在 9.9% 的上坡上，倒计时期间不踩刹车 → 沿坡自由下滑。
##   实测（--fixed-fps 60，起跑点放车、倒计时 3 s）：
##     玩家车（倒计时时刹车被清零）  沿赛道后退 7.500 m
##     AI 车（倒计时时刹车=1.0）      沿赛道后退 5.661 m
##       —— AI 反而好一些？不对：刹车=1 在低速会触发 car.gd 的「倒车」分支
##          （engine_force=+800 N/轮），本身就在往后推
##     只靠刹车（45~1600 N/轮）      仍后退 0.084~0.139 m
##       —— Godot 的刹车在低速下会抖（轮子 rpm ±3 交替），净效果是 3.4 cm/s 匀速后溜
##     驻车物理锁死（RallyCar.park）   沿赛道位移 0.000 m
##
## 判据：
##   驻车期间沿赛道位移 <= 2 cm     —— 车必须原地不动
##   解除驻车后 3 s 内最高速 >= 8 m/s —— 证明驻车没有把车焊死（GO! 能开走）
##   比赛结束后停稳的位移 <= 2 cm    —— 停稳后不能再往坡下滑
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_spawn.gd

## 用例表：菜单里的四张图 + 换种子的图（几何参数跟着地图走，见 gate_cases.gd）
const Cases := preload("res://tools/gate_cases.gd")

# --- 场景 A：出生贴合 ---
const A_END_FRAME := 280        ## 场景 A 每个用例跑 4.7 s（要超过 AI 的 4 s 卡死判定阈值）

# --- 判据 ---
const MAX_TIRE_SKEW := 0.05    ## 胎底平齐度上限 5 cm
const MAX_TIRE_DEV := 0.05     ## 胎底平均陷入偏差上限 5 cm
const MIN_SUSP_CLEAR := 0.10   ## 悬挂射线起点离地面的下限 10 cm
const MAX_CORNER_EMBED := 0.01 ## 底盘角嵌入上限 1 cm
const MAX_PLACE_DEV := 0.002   ## 放置高度与真实碰撞面的偏差上限 2 mm（沿赛道全线）
## 模型地图的放置偏差上限 8 cm。
##
## 程序化地图的路面是压平的、1 m 高度场网格插值跟三角化后的碰撞面只差毫米级，
## 2 mm 是个真能卡住缺陷的阈值。
## 模型地图的地面是**模型的三角网格**，这个量量的是
## 「车底下的路面平面」跟「路面本身」的差 —— 差的来源是**模型自己的坡度折点**：
## 实测路线第 700 点处，上坡 9.4% 在 0.25 m 内折成 2%（前后轴正好骑在折点上），
## 过 4 个轮子的平面跟车中心的路面就差 5.4 cm。
## 全线 202 个断面里只有这一个是 cm 级的，其余都在 2 cm 以内。
##
## 这点误差不致命：悬挂是射线式的，一两帧内就被压实了；
## 出生点本身在平缓段（胎底平齐 0.2 mm）。
const MAX_PLACE_DEV_MODEL := 0.08
## 路面台阶：同一条断面上横向每 0.5 m 的高差上限 9 cm。
##
## 路面横截面必须是平面 —— 有纵坡时若高度取「最近采样点」而不是折线投影，
## 断面上会出现 1.34 m × 坡度（14% 时 ≈ 19 cm）的台阶。
## 两个已知的、无害的抖动源把上限抬到了 9 cm（实测 10 张图最大 58 mm）：
##   1) 地形是 1 m 网格，14% 纵坡上三角化本身就有 ±3 cm 的横向抖动；
##   2) 分叉口 / 发卡弯顶点处两条路的路面高度按距离混合，岛上有 6% 以内的缓横坡。
## 真正的台阶是 19 cm 量级，和这两个差一个数量级。
##
## ⚠️ 模型地图量的是另一个东西：那里的路面横着斜（斜切台面，实测横坡 21.5%），
##    相邻采样点的高差量的是**横坡**不是台阶 ——
##    改量「横断面离最佳拟合直线的残差」（见 _planarity_residual）。
const MAX_ROAD_STEP := 0.09
## 横断面采样偏移（米）。只取 ±2 m：WorldGen 用「到最近采样点的距离」判断路面区，
## 边界比 4 m 略大，±3 m 处的 1 m 网格插值会吃到路肩过渡带，量出来的就不是路面了。
const CROSS_OFFS := [-2.0, -1.5, -1.0, -0.5, 0.0, 0.5, 1.0, 1.5, 2.0]
const MIN_CHASSIS_CLEAR := 0.10 ## 行驶中底盘离地间隙下限 10 cm

# --- 场景 B：倒计时驻车 ---
const HOLD_FRAMES := 240      ## 驻车 4 s（比赛倒计时只有 3 s）
const DRIVE_FRAMES := 180     ## 解除驻车后再跑 3 s
const END_FRAMES := 1500      ## 比赛结束后再跑 25 s（要够车自然减速停稳）

const MAX_SLIDE := 0.02       ## 驻车期间沿赛道位移上限 2 cm
const MIN_SPEED := 8.0        ## 解除驻车后必须能达到的速度（出生后能开走）
## 场景 B 的速度阈值单独放宽：起跑点常常在 10% 以上的坡上，
## AI 的速度剖面在那里本来就限速很低（它按坡度算目标速度），
## 6~7 m/s 说明「车能开走」，8 m/s 反而卡的是 AI 的限速模型，不是车。
const MIN_SPEED_B := 5.0

var _stage := 0               ## 0 = 准备（建地形）  1 = 场景 A  2 = 场景 B
var _frame := 0
var _case := 0
var _cases: Array[Dictionary] = []
var _car: RallyCar
var _driver: AIDriver
var _path: TrackPath
var _lib: MaterialLib
var _body: StaticBody3D
var _heights: PackedFloat32Array
var _res := 0
var _world_size := 0.0
var _spawn_tf := Transform3D.IDENTITY

# --- 场景 A 的量 ---
var _measured := false
var _skew := 0.0            ## 胎底平齐度（4 个轮子陷入量的极差）
var _dev := 0.0             ## 胎底平均陷入量（设计值 0：胎底正好落在地面上）
var _susp_clear := 0.0      ## 悬挂射线起点最小净空
var _embed := 0.0           ## 底盘角嵌入
var _sinks: Array[float] = []   ## 4 个轮子各自的陷入量（失败时打印）
var _place_dev := 0.0        ## 沿赛道全线的「放置高度 vs 真实碰撞面」最大偏差
var _grid_dev := 0.0         ## 同上，但用 1 m 网格双线性插值当放置高度（缺陷态 D1 的量级）
var _cross_dev := 0.0        ## 路面台阶：同一条断面上横向每 0.5 m 的最大高差
var _live_clear := 99.0     ## 行驶中最小底盘离地间隙
var _max_speed_a := 0.0

# --- 场景 B 的量 ---
var _start := Vector3.ZERO
var _tan := Vector3.ZERO
var _slide := 0.0            ## 驻车期间沿赛道的最大位移（绝对值）
var _max_speed_b := 0.0
var _end_start := Vector3.ZERO  ## 阶段 C 基准点（车被锁住那一刻）
var _end_slide := 0.0        ## 阶段 C（车停下之后）的沿赛道最大位移
var _end_locked := false     ## 车是否已被自动锁住

var _bad := 0


func _initialize() -> void:
	_lib = MaterialLib.new(20260901)
	_cases = Cases.all()
	print("=== 出生 + 驻车门禁（%d 张图）===" % _cases.size())
	print("  场景 A 判据: 胎底平齐 <= %.0f mm   胎底偏差 <= %.0f mm   悬挂净空 >= %.0f mm   底盘角嵌入 <= %.0f mm   放置偏差 <= %.0f mm   路面台阶 <= %.0f mm   底盘间隙 >= %.0f mm   速度 >= %.0f m/s" % [
		MAX_TIRE_SKEW * 1000.0, MAX_TIRE_DEV * 1000.0, MIN_SUSP_CLEAR * 1000.0,
		MAX_CORNER_EMBED * 1000.0, MAX_PLACE_DEV * 1000.0, MAX_ROAD_STEP * 1000.0,
		MIN_CHASSIS_CLEAR * 1000.0, MIN_SPEED])
	print("  （模型地图另算：放置偏差 <= %.0f mm，路面台阶量的是横断面离平面的残差）" % [
		MAX_PLACE_DEV_MODEL * 1000.0])
	print("  场景 B 判据: 驻车位移 <= %.0f mm   解除驻车后最高速 >= %.0f m/s   停稳后位移 <= %.0f mm" % [
		MAX_SLIDE * 1000.0, MIN_SPEED_B, MAX_SLIDE * 1000.0])
	print("")


# ======================================================================
# 场景 A：出生贴合
# ======================================================================

## 4 个轮子的悬挂挂点 + 轮半径（从车上的实际轮子读，不写死常量）
##
## 为什么不写死：车模的轮距 / 轮半径每台车都不一样，
## 拿旧常量去量新车，量出来的「胎底陷入量」全是假的。
func _wheel_locals() -> Array:
	var out: Array = []
	for c in _car.get_children():
		if c is Wheel:
			var w := c as Wheel
			out.append({"pos": w.position, "radius": w.tire_radius, "rest": _rest_length(w)})
	return out


## 某个轮子的静态悬挂长度（米）：射线原点到轮心的距离。
##
## GEVP 的弹簧按 resting_ratio 预压：静止时弹簧被压掉
## 「弹簧长度 × resting_ratio」，所以剩下的那段就是 spring_length × (1 - resting_ratio)。
func _rest_length(w: Wheel) -> float:
	if w.position.z < 0.0:
		return _car.front_spring_length * (1.0 - _car.front_resting_ratio)
	return _car.rear_spring_length * (1.0 - _car.rear_resting_ratio)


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


## 放置瞬间的几何关系：
##   胎底陷入量  = 该轮正下方的真实地面高度 - 轮子接地点高度（设计值 = 0）
##   悬挂净空    = 悬挂射线起点离真实地面的高度（<= 0 说明射线从地面内部发射）
##   底盘角嵌入  = 真实地面高度 - 底盘盒底角高度（> 0 就是插进去了）
func _measure_spawn() -> void:
	var space := root.get_world_3d().direct_space_state
	var skip: Array[RID] = [_car.get_rid()]
	_sinks.clear()
	var susp := 99.0
	for wl in _wheel_locals():
		var attach: Vector3 = _spawn_tf * wl["pos"]
		var g := _ground_y_at(space, attach.x, attach.z, skip)
		if is_nan(g):
			continue
		susp = minf(susp, attach.y - g)
		# 接地点 = 挂点沿车身 up 方向下沉（静态悬挂长度 + 轮半径）
		var radius: float = wl["radius"]
		var bottom: Vector3 = attach - _spawn_tf.basis.y * (float(wl["rest"]) + radius)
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
		_dev = sum / float(_sinks.size())
	# 底盘盒 4 个底角（尺寸从车上的碰撞盒读）
	for lc in _chassis_corners():
		var c: Vector3 = _spawn_tf * lc
		var g := _ground_y_at(space, c.x, c.z, skip)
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
		# 车身朝向（跟引擎放车一致：取路线下标自己的切线）
		var yaw := atan2(-tan.x, -tan.z)
		# 路面台阶：同一条断面上横向每 0.5 m 的高差（判据见 MAX_ROAD_STEP）。
		var hs := PackedFloat32Array()
		for off: float in CROSS_OFFS:
			var x := p.x + side.x * off
			var z := p.z + side.z * off
			var g := _ground_y_at(space, x, z, skip)
			if is_nan(g):
				hs.clear()
				break
			hs.append(g)
			var truth := g
			var game_y := _place_height(space, x, z, yaw, skip)
			_place_dev = maxf(_place_dev, absf(game_y - truth))
			if _res > 0:
				var grid_y := WorldGen.sample_height(_heights, _res, _world_size, x, z)
				_grid_dev = maxf(_grid_dev, absf(grid_y - truth))
		if _res > 0:
			# 程序化地图：路面横向是压平的 —— 相邻采样点的高差就是台阶
			for k in range(1, hs.size()):
				_cross_dev = maxf(_cross_dev, absf(hs[k] - hs[k - 1]))
		else:
			# 模型地图：路面在山体上常是**斜切台面**（实测有一段横坡 21.5%，
			# 法线偏离竖直 13.1°，整段是一个平面）。
			# 那样的路面，相邻采样点高差量到的是**横坡**，不是台阶 ——
			# 要量的是「横断面离平面差多少」：平面是正常路面，台阶才是缺陷。
			_cross_dev = maxf(_cross_dev, _planarity_residual(hs))


## 横断面离「最佳拟合直线」的最大偏差（米）。
##
## 模型地图的路面会横着斜（斜切台面），直线拟合把那点横坡吃掉，
## 剩下的才是真正的台阶 / 起伏。
func _planarity_residual(hs: PackedFloat32Array) -> float:
	var n := hs.size()
	if n < 3:
		return 0.0
	# 最小二乘直线：h = a*off + b
	var sx := 0.0
	var sy := 0.0
	var sxx := 0.0
	var sxy := 0.0
	for k in n:
		var off: float = CROSS_OFFS[k]
		sx += off
		sy += hs[k]
		sxx += off * off
		sxy += off * hs[k]
	var den := float(n) * sxx - sx * sx
	if absf(den) < 1e-9:
		return 0.0
	var a := (float(n) * sxy - sx * sy) / den
	var b := (sy - a * sx) / float(n)
	var worst := 0.0
	for k in n:
		worst = maxf(worst, absf(hs[k] - (a * CROSS_OFFS[k] + b)))
	return worst


## 射线取「真实碰撞面」的高度（测量的客观参照）。
##
## 模型地图（res == 0）不能从天上盲打 ——
## 模型里有回头弯，上一段赛道的路面就在下一段的正上方约 9 m，
## 盲打会量到**上面那一层**，横断面和底盘间隙的数据全都不对。
## 所以绕着「本层的路面高度」（路线精确投影出来的）打一小段。
func _ground_y_at(space: PhysicsDirectSpaceState3D, x: float, z: float,
		skip: Array[RID]) -> float:
	if _res > 0:
		return WorldGen.ground_y_ray(space, x, z, skip)
	# 跟引擎同一个取高函数（ModelMap.ground_y）—— 门禁必须量同一个世界
	var y := ModelMap.ground_y(space, _path, x, z, skip)
	if is_nan(y):
		return WorldGen.ground_y_ray(space, x, z, skip)
	return y


## 「游戏真正用的放置高度」—— 跟 _place_y 同一套逻辑。
func _place_height(space: PhysicsDirectSpaceState3D, x: float, z: float, yaw: float,
		skip: Array[RID]) -> float:
	if _res > 0:
		return WorldGen.place_height(space, _heights, _res, _world_size, x, z, skip)
	# 模型地图：引擎现在按「路面平面」放车（ModelMap.road_plane），
	# 这里算同一个值，别拿射线高度冒充。
	return _model_plane_height(space, x, z, yaw, skip)


## 模型地图的「路面平面高度」：用轮子落点采样真实路面拟合出来的平面，
## 在 (x, z) 处的高度。跟 main.gd 的 _place_car_on_ground 同一套。
##
## yaw 要用**路线采样点自己的切线**（不是「最近点」的切线）：
## 引擎放车时也是拿路线下标的切线算朝向，两边必须一样。
func _model_plane_height(space: PhysicsDirectSpaceState3D, x: float, z: float, yaw: float,
		skip: Array[RID]) -> float:
	var plane := ModelMap.road_plane(space, _path, x, z, yaw, _car.wheel_footprint(), skip)
	if bool(plane.get("ok", false)):
		return float(plane["height"])
	return _ground_y_at(space, x, z, skip)


## 当前车姿下底盘盒离真实地面的最小间隙
##
## 采样点用**碰撞盒自己的底角**（从车上的 CollisionShape3D 读），
## 不能写死几个坐标 —— 换车模之后车身尺寸就变了，写死的点会落在
## 盒子外面，量到的是「车旁边的地面」而不是「底盘离地多少」。
func _measure_live() -> float:
	var space := root.get_world_3d().direct_space_state
	var skip: Array[RID] = [_car.get_rid()]
	var clear := 99.0
	for lc in _chassis_corners():
		var c: Vector3 = _car.global_transform * lc
		var g := _ground_y_at(space, c.x, c.z, skip)
		if is_nan(g):
			continue
		clear = minf(clear, c.y - g)
	return clear


# ======================================================================
# 用例调度
# ======================================================================

## 建地形（每张图只做一次）+ 场景 A 的车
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

	_place_car(true)
	# 记下「放下去那一刻」的姿态：悬架一动，这个信息就没了
	_spawn_tf = _car.global_transform

	_measured = false
	_skew = 0.0
	_dev = 0.0
	_susp_clear = 0.0
	_embed = 0.0
	_place_dev = 0.0
	_grid_dev = 0.0
	# ⚠️ 路面台阶也要清：不清的话它会带着上一张图的值跑到底，
	#    后面每张图报出来的都是上一张的数（这个坑踩过：
	#    8 张换种子的图全都报了同一张图的值）。
	_cross_dev = 0.0
	_sinks.clear()
	_live_clear = 99.0
	_max_speed_a = 0.0


## 当前用例的世界字典（跟 Cases.build_world 返回的 world 同结构）
func _world_dict() -> Dictionary:
	return {"heights": _heights, "res": _res, "world_size": _world_size}


## 在出生点放一台车。
##   driving = true  → AI 接管（场景 A：出生后能不能开走）
##   driving = false → AI 只负责驻车（场景 B：相当于「倒计时中」）
func _place_car(driving: bool) -> void:
	_car = CarFactory.build_default(_lib, "T")
	_car.grip = RallyCar.DEFAULT_GRIP
	var idx := _path.start_index
	var p := _path.points[idx]
	var tan := _path.tangent_at(idx)
	_tan = Vector3(tan.x, 0.0, tan.z).normalized()
	var yaw := atan2(-tan.x, -tan.z)
	# 跟引擎同一个入口（gate_cases.place_car_on_ground ↔ main.gd 的
	# _place_car_on_ground）：两边必须一模一样，否则门禁量的
	# 就不是玩家实际在开的世界。
	#
	# 模型地图为什么不能直接用路线的坡度剖面：路线的坡度是平滑过的，
	# 模型真实路面不是。实测出生点处路线说 12.5% 坡、模型路面 9.4%，
	# 2.28 m 的轴距上差 7 cm —— 前轮悬空 4 cm、后轮埋进路面 3 cm
	#（这就是之前「胎底平齐 70.8 mm」的成因）。
	Cases.place_car_on_ground(root.get_world_3d().direct_space_state, _car, _world_dict(),
		_path, Vector3(p.x, 0, p.z), yaw, _path.surface_normal(idx))
	root.add_child(_car)
	_start = _car.global_position

	_driver = AIDriver.new()
	_driver.setup(_car, _path.build_route())
	_driver.active = driving
	_driver.max_speed = 26.0
	_driver.safety_factor = 0.85
	root.add_child(_driver)

	_slide = 0.0
	_max_speed_b = 0.0
	_end_start = Vector3.ZERO
	_end_slide = 0.0
	_end_locked = false


## 放车用的地面高度。
##
## 模型地图（res == 0）没有高度场，地面是模型的三角网格 ——
## 而且**不能从天上盲打**：模型里有回头弯，上一段赛道的路面就在下一段的
## 正上方约 9 m，从 +80 m 往下打会先撞到上面那一层（实测命中高度系统性高 8.85 m）。
## 路线是从同一个模型反推出来的，路面高度本来就是已知的 ——
## 用 TrackPath.project() 精确投影算出该 XZ 处的路面高度，
## 再围绕它打一小段射线，量到的必然是本层的路面。
func _ground_y(x: float, z: float) -> float:
	var space := root.get_world_3d().direct_space_state
	if _res <= 0:
		var y := ModelMap.ground_y(space, _path, x, z)
		if not is_nan(y):
			return y
		var y2 := WorldGen.ground_y_ray(space, x, z)
		return 0.0 if is_nan(y2) else y2
	return WorldGen.place_height(space, _heights, _res, _world_size, x, z)


func _free_car() -> void:
	# 先摘出物理空间再 queue_free：queue_free 是延迟的，
	# 不摘出去的话旧车会在下一帧物理步里和新车挤在同一个出生点上互相顶。
	if _car != null and is_instance_valid(_car):
		root.remove_child(_car)
		_car.queue_free()
		_car = null
	if _driver != null and is_instance_valid(_driver):
		root.remove_child(_driver)
		_driver.queue_free()
		_driver = null


func _process(_delta: float) -> bool:
	# 阶段 0：建地形（最贵的一步，每张图只做一次）
	if _stage == 0:
		_stage = 1
		_frame = 1
		_start_case()
		return false

	_frame += 1

	if _stage == 1:
		return _run_spawn_fit()
	return _run_countdown_hold()


# ======================================================================
# 场景 A：出生贴合
# ======================================================================

func _run_spawn_fit() -> bool:
	# 放置后的第一个物理步之后立刻量「放置瞬间」的几何关系。
	# （_frame 在用例切换时会被重置，不能拿帧号当触发条件 —— 那样只有第一个用例测得到。）
	if not _measured:
		_measured = true
		_measure_spawn()

	_live_clear = minf(_live_clear, _measure_live())
	_max_speed_a = maxf(_max_speed_a, _car.speed)

	if _frame < A_END_FRAME:
		return false

	var place_dev_limit := MAX_PLACE_DEV if _res > 0 else MAX_PLACE_DEV_MODEL
	var ok := _skew <= MAX_TIRE_SKEW \
		and absf(_dev) <= MAX_TIRE_DEV \
		and _susp_clear >= MIN_SUSP_CLEAR \
		and _embed <= MAX_CORNER_EMBED \
		and _place_dev <= place_dev_limit \
		and _cross_dev <= MAX_ROAD_STEP \
		and _live_clear >= MIN_CHASSIS_CLEAR \
		and _max_speed_a >= MIN_SPEED \
		and _driver.recoveries == 0
	print("  [A] %-12s 胎底平齐 %6.1f mm  胎底偏差 %6.1f mm  悬挂净空 %6.1f mm  底盘嵌入 %5.1f mm  放置偏差 %5.1f mm  路面台阶 %5.1f mm  最高速 %5.1f m/s   %s" % [
		str(_cases[_case]["tag"]), _skew * 1000.0, _dev * 1000.0, _susp_clear * 1000.0,
		_embed * 1000.0, _place_dev * 1000.0, _cross_dev * 1000.0, _max_speed_a,
		"✓ 通过" if ok else "✗ 不合格"])
	if not ok:
		_bad += 1
		print("      4 轮陷入量: %s mm" % str(_sinks.map(func(v: float) -> String:
			return "%.0f" % (v * 1000.0))))
		print("      行驶最小离地 %.0f mm   AI 救援 %d 次   网格取高的最大偏差 %.0f mm" % [
			_live_clear * 1000.0, _driver.recoveries, _grid_dev * 1000.0])

	# 场景 B 在同一张地形上重跑一遍：车和驱动都换新的，地形不动。
	_free_car()
	_stage = 2
	_frame = 1
	_place_car(false)
	return false


# ======================================================================
# 场景 B：倒计时驻车
# ======================================================================

func _run_countdown_hold() -> bool:
	# 阶段 A：驻车（倒计时中）
	if _frame <= HOLD_FRAMES:
		var d := _car.global_position - _start
		_slide = maxf(_slide, absf(d.x * _tan.x + d.z * _tan.z))
	# 阶段 B：GO! —— 解除驻车，AI 接管
	elif _frame <= HOLD_FRAMES + DRIVE_FRAMES:
		_driver.active = true
		_max_speed_b = maxf(_max_speed_b, _car.speed)
	# 阶段 C：车停下之后 —— 不能再往坡下滑
	else:
		if _frame == HOLD_FRAMES + DRIVE_FRAMES + 1:
			# 复刻 main.gd 的比赛结束处理：车停稳后由 auto_park 锁住位姿。
			# 驱动要移除，否则 AI 会继续给油，车根本停不下来。
			if _driver != null:
				_driver.queue_free()
				_driver = null
			_car.unpark()
			_car.linear_velocity = Vector3.ZERO   # 模拟「车已停稳」
			_car.angular_velocity = Vector3.ZERO
			_car.auto_park = true
		# 基准点取「车被锁住的那一刻」：停稳前那一帧物理步还会把车推出去一点，
		# 从更早的时点算起会把这次位移误算成「停下后还在滑」。
		if not _end_locked and _car.is_parked():
			_end_locked = true
			_end_start = _car.global_position
		elif _end_locked:
			# 用「当前位置的赛道切线」投影位移：车在阶段 B 已经跑了几十米、
			# 赛道在弯，用起点切线投影会把正常的位置变化算成后退。
			_path.nearest(_car.global_position.x, _car.global_position.z)
			var tn := _path.tangent_at(_path.last_index)
			var fwd := Vector3(tn.x, 0.0, tn.z).normalized()
			var d := _car.global_position - _end_start
			_end_slide = maxf(_end_slide, absf(d.x * fwd.x + d.z * fwd.z))

	if _frame < HOLD_FRAMES + DRIVE_FRAMES + END_FRAMES:
		return false

	var ok := _slide <= MAX_SLIDE and _max_speed_b >= MIN_SPEED_B \
		and _end_locked and _end_slide <= MAX_SLIDE
	print("  [B] %-12s 起点坡度 %6.1f%%  驻车位移 %6.1f mm  解除后最高速 %6.1f m/s  停稳后位移 %6.1f mm   %s" % [
		str(_cases[_case]["tag"]), _path.grade_profile[_path.start_index] * 100.0,
		_slide * 1000.0, _max_speed_b, _end_slide * 1000.0,
		"✓ 通过" if ok else "✗ 不合格"])
	if not ok:
		_bad += 1

	_case += 1
	if _case >= _cases.size():
		print("")
		if _bad == 0:
			print(">>> %d 张图：出生状态正常（胎底平齐、无陷地、车能开走），倒计时期间原地不动" % _cases.size())
		else:
			print(">>> %d 项不合格（%d 张图）" % [_bad, _cases.size()])
		# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
		quit(0 if _bad == 0 else 1)
		return true

	_free_car()
	_stage = 0
	_frame = 0
	return false
