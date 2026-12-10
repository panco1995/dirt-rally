extends SceneTree
## 道具碰撞门禁：车撞到地图里的障碍物不能穿过去。
##
## 缺陷背景：道具（岩石 / 仙人掌 / 枯木 / 油桶 / 旗帜）
## 全部是 MultiMeshInstance3D —— 纯视觉，一个碰撞体都没有。
## 车撞上去直接穿过去，岩石这种路边障碍更是形同虚设。
##
## 怎么量：直接问物理引擎「撞到谁了」。
##   撞击盒以 25 m/s 水平冲向目标道具，开启 contact_monitor，
##   每帧查 get_colliding_bodies() —— 撞到非地形的 StaticBody3D 就是被挡住了。
##
## 为什么不用射线：射线是固定高度的，对矮障碍（油桶、旗杆底段）会漏判；
##   为什么不用「比较撞击盒与障碍物的坐标」：撞击盒会不会被地形顶偏、
##   最终停在哪里都有随机性。接触报告是物理引擎给出的事实，没有猜测成分。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_prop_collision.gd

## 覆盖哪些道具：**从 main.prop_spots 自动取**，不再硬编码。
##
## 以前这里是一份手写清单（岩石 / 仙人掌 / 枯木 / 油桶）。问题是
## 新增一类道具时没人记得回来加一行，于是"新道具没有碰撞体"这个缺陷
## 永远不会被判红 —— 门禁的覆盖面取决于有人记得改它，那就不是门禁。
## 现在 main 建了哪些道具，这里就测哪些。
const LABELS := {
	"IronRailings": "铁栅栏",
	"Walls": "实体围墙",
	# 群系道具（按群系换，见 Biome.THEMES）
	"Rocks": "岩石", "Cacti": "仙人掌", "Pines": "松树",
	"RedRocks": "红岩", "Boulders": "巨石", "SnowRocks": "雪堆",
}

const SPEED := 25.0        ## 撞击盒初速 m/s（约 90 km/h，够快才能暴露穿透）
const START_BACK := 8.0    ## 出发点离目标多少米
const FRAMES := 200        ## 每个用例跑多少帧（3.3 s）
const DIR := Vector3(1.0, 0.0, 0.0)  ## 撞击方向（固定水平方向）

var _cases: Array = []
var _main: Node3D
var _ready_done := false
var _case := 0
var _frame := 0
var _case_started := false
var _mask_checked := false
var _box: RigidBody3D
var _target := Vector3.ZERO
var _hit := false
var _hit_dist := 0.0
var _seen: Array[String] = []
var _bad := 0
## 围栏风格用例临时建的碰撞体（当前这一例的），用完就释放 ——
## 一次建三种风格的碰撞体会有几千个碰撞形状，Jolt 扛不住。
var _fence_body: StaticBody3D = null


func _initialize() -> void:
	print("=== 道具碰撞门禁 ===")
	print("  判据: 撞到障碍时必须被挡住；且车的 collision_mask 必须包含道具层")
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _process(_delta: float) -> bool:
	if not _ready_done:
		# main.gd 的 _ready 里有多个 await（逐阶段加载），
		# 等加载页撤了再测 —— 那之前物理还没跑起来，撞击盒不会动。
		if _main.get("player") == null:
			return false
		if _main.get("_loading_layer") != null:
			return false
		_ready_done = true
		return false

	if not _case_started:
		# 用独立标志而不是「_frame == 0」判断用例是否启动 ——
		# _frame 每个用例都会重置，用它当触发条件会每帧重建一次撞击盒。
		_case_started = true
		if not _mask_checked:
			_mask_checked = true
			_check_car_mask()
			_cases = _collect_cases()
		_start_case()
		return false

	_frame += 1
	if _box != null and is_instance_valid(_box):
		_check_contacts()

	if _hit:
		return _finish_case(true)
	if _frame >= FRAMES:
		return _finish_case(false)
	return false


## 从 main 实际生成的道具里取用例清单。
##
## 判据：只要 main 往 prop_spots 里登记了，就说明这类道具真实存在于地图上，
## 它就必须可被撞到。反过来，如果某类道具在 prop_spots 里但 xforms 为空
## （撒点条件太苛刻，一个都没撒出来），也判红 —— 那说明配置写错了。
func _collect_cases() -> Array:
	var out: Array = []
	var spots: Dictionary = _main.get("prop_spots")
	var names: Array = spots.keys()
	names.sort()
	for nm: String in names:
		out.append({"node": nm, "label": LABELS.get(nm, nm)})
	if out.is_empty():
		print("  ✗ prop_spots 是空的 —— 一条道具都没生成")
		_bad += 1

	# 反向检查：类型表里登记、但一条实例都没撒出来的，也要判红。
	# 这类问题不会让碰撞门禁本身报错（没有实例就没东西可撞），
	# 但地图上确实少了一整类道具 —— 通常是撒点条件写得太苛刻（数量/间距/高度）。
	var declared: Array = _main.get("prop_types_seen")
	for nm: String in declared:
		if not spots.has(nm):
			_bad += 1
			print("  ✗ %s 登记在类型表里，但一个实例都没撒出来 —— 撒点条件太苛刻" % LABELS.get(nm, nm))
	if not declared.is_empty():
		print("  类型表 %d 类 / 实际生成 %d 类" % [declared.size(), out.size()])
	out.append_array(_fence_cases())
	return out


## 每种围栏风格都要能被撞住 ——
##
## 当前这张图只配了**一种**风格（地图文件里的 fence_style），
## 其余风格没人测过就等于没测：「加了新风格忘了给碰撞体」
## 是那种悄无声息、玩家开出去才发现的缺陷。
## 这里把三种风格各摆一遍，各撞一次。
func _fence_cases() -> Array:
	var out: Array = []
	var lib: MaterialLib = _main.get("lib")
	var path: TrackPath = _main.get("path")
	var world: Dictionary = _main.get("world")
	var spots: Dictionary = _main.get("prop_spots")
	for style: String in PropFactory.FENCE_STYLE_IDS:
		var spec := PropFactory.fence_spec(style, lib, world["heights"], int(world["res"]),
			float(world["world_size"]), path)
		# 这张图正好配了这种风格 → prop_spots 里那一条已经测过，不重复
		if spots.has(str(spec.get("name", ""))):
			continue
		out.append({"style": style, "label": str(spec.get("label", style))})
	return out


## 车必须能撞到道具层。
## 只验「道具层里有碰撞体」是不够的 —— 碰撞体建好了但车的 collision_mask 没扩，
## 车照样会直接穿过去，那才是最初那个缺陷的完整形态。
func _check_car_mask() -> void:
	var car := _main.get("player") as RallyCar
	if car == null:
		print("  ✗ 拿不到玩家车")
		_bad += 1
		return
	if (car.collision_mask & PropFactory.LAYER_PROP) == 0:
		_bad += 1
		print("  ✗ 车的 collision_mask=%d 不含道具层 %d —— 车会直接穿过所有障碍" % [
			car.collision_mask, PropFactory.LAYER_PROP])
	else:
		print("  车的 collision_mask=%d，含道具层 %d ✓" % [car.collision_mask, PropFactory.LAYER_PROP])


## 搭一个撞击盒，冲向目标道具
func _start_case() -> void:
	var spec: Dictionary = _cases[_case]
	var dir := DIR
	if spec.has("style"):
		# 围栏风格用例：自己摆一遍这种风格，在场里建碰撞体，瞄其中一段
		var fs := _make_fence_case(str(spec["style"]))
		if fs.is_empty():
			print("  %s: 这种风格一段都没摆出来" % spec["label"])
			_finish_case(false)
			return
		_target = fs["target"]
		dir = fs["dir"]
	else:
		# 道具位置从 main.prop_spots 拿，不能读 MultiMesh：
		# headless 下 Dummy 渲染服务器不存实例变换，get_instance_transform 恒返回单位变换。
		var spots: Array = _main.get("prop_spots").get(spec["node"], [])
		if spots.is_empty():
			print("  %s: 找不到道具 %s" % [spec["label"], spec["node"]])
			# _bad 由 _finish_case 统一累加，这里不要再加（否则会重复计数）
			_finish_case(false)
			return
		_target = (spots[0] as Transform3D).origin

	var start := _target - dir * START_BACK
	# 高度对齐目标道具的碰撞体中心（道具实例原点）——
	# 探针只与道具层碰撞，所以不会被地形顶偏，从任何高度都能撞到目标。
	start.y = _target.y

	var shape := BoxShape3D.new()
	shape.size = Vector3(1.80, 0.80, 3.90)   # 与车身同尺寸
	_box = RigidBody3D.new()
	_box.name = "Probe"
	_box.mass = 900.0
	_box.gravity_scale = 0.0    # 水平直线飞行，不受重力干扰
	_box.linear_damp = 0.0
	_box.angular_damp = 0.0
	_box.continuous_cd = true    # 与真车一样开 CCD
	_box.collision_layer = 0
	_box.collision_mask = PropFactory.LAYER_PROP   ## 只探道具，不受地形干扰
	_box.contact_monitor = true
	_box.max_contacts_reported = 8
	var cs := CollisionShape3D.new()
	cs.shape = shape
	_box.add_child(cs)
	root.add_child(_box)
	# 必须在入树之后设置 global_position —— 没入树时读它是报错
	_box.global_position = start
	_box.linear_velocity = dir * SPEED

	_hit = false
	_hit_dist = 0.0
	_seen.clear()
	_frame = 0


## 围栏风格用例：按生产代码摆一遍这种风格，在场里建碰撞体，瞄其中一段。
##
## 瞄准方向取「从路心指向围栏」的反方向 —— 从赛道外侧垂直撞上去：
## 固定方向（+X）撞的话，围栏正好跟撞的方向平行时就会擦过去，
## 判不出「到底有没有碰撞体」。
func _make_fence_case(style: String) -> Dictionary:
	var lib: MaterialLib = _main.get("lib")
	var path: TrackPath = _main.get("path")
	var world: Dictionary = _main.get("world")
	var spec := PropFactory.fence_spec(style, lib, world["heights"], int(world["res"]),
		float(world["world_size"]), path)
	var xforms: Array = (spec["place"] as Callable).call()["xforms"]
	if xforms.is_empty():
		return {}
	# 碰撞体走**生产代码**那一套（PropFactory.make_collision_body），
	# 自己搭一个形状的话，测的就不是玩家撞到的那面墙了。
	var body := PropFactory.make_collision_body("FenceProbe_" + style, xforms, spec["shape"])
	root.add_child(body)
	_fence_body = body
	var target := (xforms[0] as Transform3D).origin
	path.nearest(target.x, target.z)
	var center := path.last_point
	var outward := Vector3(target.x - center.x, 0.0, target.z - center.z)
	if outward.length() < 0.01:
		outward = Vector3(0.0, 0.0, 1.0)
	return {"target": target, "dir": -outward.normalized()}


## 查撞击盒撞到了谁：撞到非地形的 StaticBody3D 才算「被障碍挡住」
func _check_contacts() -> void:
	for b in _box.get_colliding_bodies():
		if not (b is StaticBody3D):
			continue
		_hit = true
		_hit_dist = _box.global_position.distance_to(_target)
		return


func _finish_case(ok: bool) -> bool:
	var spec: Dictionary = _cases[_case]
	if ok:
		print("  %-8s ✓ 有碰撞体（撞上时离目标 %.1f m）" % [spec["label"], _hit_dist])
	else:
		_bad += 1
		print("  %-8s ✗ 撞过去没有任何东西挡住 —— 道具是纯视觉的，没有碰撞体" % spec["label"])
		print("        终态=%s 速度=%.2f  碰到过=%s" % [
			str(_box.global_position.round()) if _box != null and is_instance_valid(_box) else "(已释放)",
			_box.linear_velocity.length() if _box != null and is_instance_valid(_box) else -1.0,
			str(_seen)])

	if _box != null and is_instance_valid(_box):
		root.remove_child(_box)
		_box.queue_free()
		_box = null
	if _fence_body != null and is_instance_valid(_fence_body):
		root.remove_child(_fence_body)
		_fence_body.queue_free()
		_fence_body = null

	_case += 1
	_frame = 0
	_case_started = false
	if _case >= _cases.size():
		print("")
		if _bad == 0:
			print(">>> %d 类道具全部有碰撞体，车撞上去会被挡住；车的 mask 也含道具层" % _cases.size())
		else:
			print(">>> 门禁不合格项: %d（道具没有碰撞体 / 车的 mask 不含道具层）" % _bad)
		# 退出码：CI 靠它判红（Godot 的 quit() 默认返回 0）
		quit(0 if _bad == 0 else 1)
		return true
	return false
