extends SceneTree
## 护栏坡度门禁：护栏必须跟着路面坡度走，不能是一级级的台阶。
##
## 缺陷背景：
##   沿赛道摆道具的 along_path 原来只用 Basis(UP, yaw) —— 只有偏航角，
##   横杆永远是水平的。斜坡上每段护栏各自水平、相邻两段差一截高度，
##   横杆之间露出缝，看着像断成一截一截（用户说的「斜面路上护栏很奇怪」）。
##
## 怎么量（不靠眼睛）：
##   量每段护栏**两端**的「横杆底端离地面多高」，两次相减。
##   两次一样 → 横杆跟地面平行（连贯）；
##   差得多 → 横杆是横的，斜坡上就是台阶。
##   这样量跟「埋进地里的深度」无关，只看坡度对不对齐。
##
## 判据：
##   1. 每种围栏风格（铁栅栏 / 实体围墙）两端的高低差必须够小（≤ 3 cm）
##   2. 围栏的朝向必须跟路面坡度一致（夹角 ≤ 1°）
##   3. 竖着的道具（旗帜 / 轮胎墙）必须保持竖直 —— 别把坡度带到它们身上
##   4. 赛道剖面必须已经建好（有 grade_profile），否则围栏会静默退回水平
##
## 风格逐个测：只测默认那一种的话，「换了风格就歪了」没人发现。
##
## 跑法: godot --headless --fixed-fps 60 --path . -s res://tools/test_prop_slope.gd

const RAIL_SPACING := 2      ## 每隔几个采样点放一段

const MAX_END_STEP := 0.03    ## 两端高低差上限（米）
const MAX_ANGLE_DEG := 1.0    ## 朝向跟路面坡度的夹角上限（度）

var _main: Node3D
var _started := false
var _bad := 0


func _initialize() -> void:
	print("=== 护栏坡度门禁 ===")
	print("  判据: 护栏两端跟地面一样高（横杆跟坡度走）；竖着的道具保持竖直")
	_main = load("res://scenes/main.tscn").instantiate()
	root.add_child(_main)


func _process(_delta: float) -> bool:
	if not _started:
		if _main.get("player") == null:
			return false
		if _main.get("_loading_layer") != null:
			return false
		_started = true
		_check_all()
		return true
	return false


func _check_all() -> void:
	var path: TrackPath = _main.get("path")
	var world: Dictionary = _main.get("world")
	var heights: PackedFloat32Array = world["heights"]
	var res: int = world["res"]
	var world_size: float = _main.get("_world_size")

	# 判据 4：坡度剖面必须已经建好。
	# build_profiles_for() 在 TrackPath.generate() 里调用，正常流程下一定建好了；
	# 万一没有，护栏会静默退回水平 —— 这里显式判红，别让它悄悄溜过去。
	if path.grade_profile.is_empty():
		_bad += 1
		print("✗ 赛道没有 grade_profile（坡度剖面没建）—— 护栏会退回水平")
		return
	print("✓ 坡度剖面已就绪（%d 个采样点）" % path.grade_profile.size())

	# 判据 1~2：每种围栏风格的两端高低差 + 朝向。
	# 走 PropFactory.fence_spec —— 跟生产代码同一份摆放逻辑、同一份段长，
	# 自己重调 along_path 的话改了围栏的段长/埋深，这里测的还是老参数。
	var lib: MaterialLib = _main.get("lib")
	for style: String in PropFactory.FENCE_STYLE_IDS:
		_check_fence(style, lib, path, heights, res, world_size)

	# 判据 3：竖着的道具不能跟着坡度歪
	_check_vertical("旗帜", path, heights, res, world_size, 8.2, 10)

	print("")
	if _bad == 0:
		print(">>> 护栏坡度门禁通过")
	else:
		print(">>> %d 项未通过" % _bad)
	quit(0 if _bad == 0 else 1)


## 护栏：两端高低差 + 朝向跟坡度的夹角
func _check_fence(style: String, lib: MaterialLib, path: TrackPath,
		heights: PackedFloat32Array, res: int, world_size: float) -> void:
	var spec := PropFactory.fence_spec(style, lib, heights, res, world_size, path)
	var label := "%s（%s）" % [str(spec.get("label", style)), style]
	var seg_len := float(spec.get("seg_len", PropFactory.FENCE_SEG_LEN))
	var spots: Dictionary = (spec["place"] as Callable).call()
	var xforms: Array = spots["xforms"]
	if xforms.is_empty():
		_bad += 1
		print("✗ %s 一段都没摆出来" % label)
		return
	var half := seg_len * 0.5
	var worst_step := 0.0
	var worst_angle := 0.0
	var worst_where := ""
	for k in xforms.size():
		var xf: Transform3D = xforms[k]
		# xforms 的顺序：每 2 个采样点一段，每段左右各一个
		var idx := (k / 2) * RAIL_SPACING
		var p0 := xf.origin - xf.basis.z * half
		var p1 := xf.origin + xf.basis.z * half
		var g0 := WorldGen.sample_height(heights, res, world_size, p0.x, p0.z)
		var g1 := WorldGen.sample_height(heights, res, world_size, p1.x, p1.z)
		# 段底的相对高度（两端相减 → 跟埋地深度无关，只看坡度对不对齐）
		var e0 := (p0.y - g0) - (xf.origin.y - WorldGen.sample_height(heights, res, world_size, xf.origin.x, xf.origin.z))
		var e1 := (p1.y - g1) - (xf.origin.y - WorldGen.sample_height(heights, res, world_size, xf.origin.x, xf.origin.z))
		var step := absf(e1 - e0)
		# 朝向：护栏长轴（局部 Z）该跟当地地面的坡向一致
		var slope := (g1 - g0) / seg_len
		var local_fwd := Vector3(xf.basis.z.x, slope, xf.basis.z.z).normalized()
		var ang := rad_to_deg(xf.basis.z.angle_to(local_fwd))
		if step > worst_step:
			worst_step = step
			worst_where = "采样点 %d" % idx
		if ang > worst_angle:
			worst_angle = ang
	_ok(worst_step <= MAX_END_STEP, "%s：两端高低差最大 %.3f m（期望 ≤ %.2f，%s）" % [
		label, worst_step, MAX_END_STEP, worst_where])
	_ok(worst_angle <= MAX_ANGLE_DEG, "%s：朝向跟当地地面坡度最大差 %.2f°（期望 ≤ %.1f°）" % [
		label, worst_angle, MAX_ANGLE_DEG])


## 竖着的道具：局部 Z 必须是水平的（不能被坡度带歪）
func _check_vertical(label: String, path: TrackPath, heights: PackedFloat32Array, res: int, world_size: float, offset: float, spacing: int) -> void:
	var spots := PropFactory.along_path(path, heights, res, world_size, offset, spacing, true, true, 1.0, 0.0, false)
	var xforms: Array = spots["xforms"]
	if xforms.is_empty():
		return   ## 这张图上没摆出来，不判红
	var worst := 0.0
	for x in xforms:
		var xf: Transform3D = x
		worst = maxf(worst, absf(xf.basis.z.y))
	_ok(worst < 0.001, "%s：保持竖直（局部 Z 的 y 分量最大 %.5f，期望 < 0.001）" % [label, worst])


func _ok(cond: bool, msg: String) -> void:
	if cond:
		print("  ✓ " + msg)
	else:
		_bad += 1
		print("  ✗ " + msg)
