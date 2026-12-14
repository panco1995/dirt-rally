class_name TireMarks
extends MultiMeshInstance3D
## 胎痕：车在土路上滑过留下的痕迹。
##
## 做法是**一片一片贴地的小方块叠成一条连续的痕**，用一个 MultiMesh 装下：
##   - 每次车轮打滑，在接触点放一块方块
##   - 实例的变换决定位置和朝向，实例的自定义数据存「出生时间」和「深浅」
##   - 褪色在 GPU 上算（shader 里 `now - 出生时间`），CPU 一帧只写新加的那几块
##
## 为什么不用「一条连续的带子」：
##   带子要每帧重建网格，四个轮子 × 四台车很快就成了瓶颈；
##   MultiMesh 只需要写新增的实例，而且整个胎痕只有**一个 draw call**。
##
## 为什么用「方块」而不是「带子」：
##   方块之间自然重叠，边缘柔化后连成一条连续的痕；
##   车轮突然改变方向时也不会拉出难看的尖角。

## 实例总数。环形缓冲区，写满了从头覆盖最旧的。
const CAPACITY := 5000
## 一道胎痕存在多久（秒）。跟 shader 的 lifetime 一致。
const LIFETIME := 12.0
## 每块沿行进方向的长度（米）。比相邻两次发射的间距大，才能连成一条。
const BLOB_LEN := 0.55
## 每块横向宽度（米）。比轮胎宽一点，两条胎痕才不会粘成一条。
const BLOB_WIDTH := 0.34
## 离地高度（米）：避免和路面 z-fighting。3 cm 肉眼看不出来。
const LIFT := 0.03
## 超出这个离中线距离就不留痕（路面半宽 + 过渡带）
const MAX_OFF_ROAD := 2.0

var _mm: MultiMesh
var _mat: ShaderMaterial
var _next := 0
var _now := 0.0
var path: TrackPath = null      ## 用来判断是不是在赛道上（可空 = 不判断）


func _init() -> void:
	_mat = ShaderMaterial.new()
	_mat.shader = preload("res://scripts/gen/tire_marks.gdshader")
	_mat.set_shader_parameter("now", 0.0)
	_mat.set_shader_parameter("lifetime", LIFETIME)

	var pm := PlaneMesh.new()
	pm.size = Vector2(1, 1)
	pm.subdivide_width = 0
	pm.subdivide_depth = 0
	pm.material = _mat

	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_custom_data = true
	_mm.mesh = pm
	_mm.instance_count = CAPACITY
	multimesh = _mm

	# 所有实例先缩成 0：MultiMesh 新建的实例都在原点，
	# 5000 个方块叠在原点会是一片看不见但照样吃填充率的透明面。
	var zero := Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO)
	for i in CAPACITY:
		_mm.set_instance_transform(i, zero)


func _process(delta: float) -> void:
	_now += delta
	_mat.set_shader_parameter("now", _now)


## 留一段胎痕。
##
## pos      接触点（轮子压在地面的位置）
## normal   地面法线
## dir      行进方向（只用它的水平分量）
## strength 深浅 0..1
func emit(pos: Vector3, normal: Vector3, dir: Vector3, strength: float) -> void:
	if strength <= 0.02:
		return
	var up := normal
	if up.length_squared() < 0.5:
		up = Vector3.UP
	up = up.normalized()
	var fwd := dir - up * dir.dot(up)
	if fwd.length_squared() < 1e-6:
		return
	fwd = fwd.normalized()

	# 只在赛道上留痕：跑到沙地上留一道黑印子不像话。
	# 到了路面边缘逐渐淡出，不要一刀切。
	if path != null:
		path.nearest(pos.x, pos.z)
		var d := path.last_dist
		# 路面半宽逐点变（外置赛道的真实路宽）：淡出的起点跟着当地半宽走，
		# 宽路段的边缘才不会提前淡出。
		var hw := path.half_width_at_edge(path.last_edge, path.last_local)
		if d > hw + MAX_OFF_ROAD:
			return
		strength *= clampf(1.0 - (d - hw) / MAX_OFF_ROAD, 0.0, 1.0)
		if strength <= 0.02:
			return

	var right := up.cross(fwd).normalized()
	var basis_m := Basis(right * BLOB_WIDTH, up, fwd * BLOB_LEN)
	var xform := Transform3D(basis_m, pos + up * LIFT)

	var i := _next
	_next = (_next + 1) % CAPACITY
	_mm.set_instance_transform(i, xform)
	# 实例自定义数据是 Color 当容器用（Godot 4 的 set_instance_custom_data 收 Color）：
	# R = 出生时间，G = 深浅。自定义数据不走 sRGB 转换，值原样进 shader。
	_mm.set_instance_custom_data(i, Color(_now, strength, 0.0, 0.0))


## 胎痕颜色。跟群系走：沙漠是黑泥，雪原是暗灰蓝（雪上的痕是压出来的水痕）。
func set_tint(c: Color) -> void:
	_mat.set_shader_parameter("tint", c)


## 清掉所有胎痕（重新开始比赛时调用）。
func clear_marks() -> void:
	var zero := Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO)
	for i in CAPACITY:
		_mm.set_instance_transform(i, zero)
	_next = 0
