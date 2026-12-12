class_name DriverRig
extends Node3D
## 驾驶员：坐在驾驶位上，双手握着方向盘，随方向盘一起转。
##
## 素材是 BlendKit 的 Rigify 绑定人物（1090 根骨、Rigify 的 ORG/DEF/MCH 三套链）。
## 坑有五个，都是量出来 / 试出来的：
##
## ## 1. 车的座舱只有实车的 ~2/3
##
## 三台车归一后车长 3.90 m，方向盘中心离驾驶视线只有 0.32 m
## （真车是 0.55~0.65 m）。照实比例放一个 1.59 m 的人进去，
## **手够不到轮圈**：肩到轮圈 3 点位置要 0.39 m，整条手臂才 0.44 m。
## 所以驾驶员必须**缩小**（0.85 倍，人变成 1.35 m），
## 手才够得着、手肘也自然弯着
## （实测：掌心落点到轮圈半径的偏差 6~10 mm，三台车都准）。
##
## ## 2. 前倾是**节点旋转**，不能改骨骼
##
## 素材的骨骼链是**分叉**的，三条链没有共同祖先（只有 root）：
##   手臂  DEF-upper_arm.L ← ORG-shoulder.L ← ORG-spine.004 ← …
##   头    DEF-eye.L      ← MCH-eye.L     ← ORG-face      ← …
##   躯干  DEF-spine.001  ← DEF-spine     ← root
## 改 DEF-spine 只会让躯干动、头和手臂不动 —— 看着像脖子被拧断。
## 所以前倾直接转**人物节点**：所有网格一起转，腿是收起来的看不出来。
##
## ## 3. 骨骼只能改 DEF 链，而且要父→子同帧写
##
## Rigify 的骨架里 ORG-* 是控制器、MCH-* 是中间件、**DEF-* 才是绑定到网格的**。
## DEF-upper_arm → DEF-upper_arm.001 → DEF-forearm → … 这条链自成一体，
## 静置姿态跟 ORG 链完全一致（实测全局静置位置逐个相同），
## 所以直接在 DEF 链上写全局姿势就行。
##
## 写全局姿势用 `Skeleton3D.set_bone_global_pose()`，但**必须按父→子的顺序、
## 在同一帧里连着写**：Godot 是拿父骨当前算出的最终变换去换算子骨的局部姿势，
## 顺序反了子骨会被父骨覆盖（实测先子后父的话肘的位置直接跑飞）。
##
## ## 4. 左右手只镜像 x
##
## 写成 `SHOULDER * -1` 会把 y、z 一起取反，
## 右臂的肩膀会跑到 y = -1.26（髋关节以下），整条胳膊就废了
## （实测：右臂的肘腕落在腰胯附近，手够不到方向盘）。
## 只有 x 是左右轴。
##
## ## 5. 手掌是从腕往前长的 —— 腕落在轮圈上就等于手心穿过轮圈
##
## 要的是**掌心**贴在轮圈管子上，腕得往回退「半个手掌 + 一个管半径」。
## 而手掌往哪边 = 前臂方向，前臂方向又取决于腕在哪 —— 是个环。
## 所以 IK 解两遍：第一遍拿粗位置解出前臂方向，第二遍用真方向重解。
##
## ## 两骨 IK
##
## 手要跟着方向盘转，就得每次转角变了重新解一次手臂：
##   肩（S）固定，肘（E）、腕（W）两个骨节长度固定（L1、L2），
##   腕的目标位置 T 在轮圈上（随方向盘转）——
##   标准的两骨解析 IK：
##     肩角 α = acos((L1² + d² − L2²) / (2·L1·d))
##     肘落在「肩→目标」这条直线上偏离 α 的位置
##   肘的弯向要指定，这里让肘往下沉 + 往外撇 —— 驾驶员就是这么开车。
##   ⚠️ 旋转符号必须是 **+**：axis_n = dir × perp，
##   绕 axis_n 转 +90° 会把 dir 转成 perp（右手定则）。
##   转 -alpha 的话肘会**朝上**弯，看着像耸肩
##   （实测：肩 y=1.263、肘 y=1.317，跑到肩→手连线上面 7 cm）。
##
## ## 手指
##
## 不卷手指的话五指张着，像在够方向盘而不是握着。
## 弯曲轴 = 骨长方向 × 手掌法线（手指只能往掌心方向弯），
## 每节先复位到静置形状再叠弯曲角
## （直接拿当前姿势接着卷的话会逐帧累积，卷成螺旋）。
##
## 转轴 / 枢轴 / 轮圈半径都由 CarModel 量好带进来（见 CarModel.STEERING_WHEEL）。

## 人物素材（BlendKit 下载的 Rigify 绑定人物）
const CHARACTER := "res://bk_assets/models/characters/rigged-caucasian-female-character/rigged-caucasian-female-character_gltf_godot.glb"

## 模型里几根关键骨的**全局静置位置**（米，量出来的）
const EYE := Vector3(0.028475, 1.487139, 0.110063)    ## 眼睛
const HIPS := Vector3(0.0, 0.73694, 0.007534)         ## 髋关节（骨盆根）
const SHOULDER := Vector3(0.153866, 1.263314, 0.020666)  ## 左肩（模型里 +X 是人物的左）
const ELBOW := Vector3(0.310543, 1.091892, 0.024389)
const WRIST := Vector3(0.42001, 0.972421, 0.159317)
## 手腕离轮圈面多远（米）。握轮圈时手掌包住轮圈，手腕在轮圈朝驾驶员那一侧。
const WRIST_OFFSET := 0.05
## 手腕到**掌心**的距离（米，车身空间）。手掌是从手腕往前长的。
const PALM_OFFSET := 0.05
## 轮圈管的半径（米）。掌心贴在管子上，所以腕还要再往驾驶员那边退这么多。
const RIM_TUBE := 0.02
## 握持点相对轮圈水平方向的角度（度）。0 = 正 9 点 / 3 点，往上为正。
const GRIP_DEG := 0.0

## 手指骨链（每根 3 节：掌指骨 / 中节 / 末节）。
## 素材是 Rigify 绑定，**网格只绑在 DEF-* 上**，
## 所以要卷手指得写 DEF-f_index.01/02/03 这种骨，ORG-* 控制器不用动。
const FINGER_CHAINS := {
	"index": ["DEF-f_index.01.%s", "DEF-f_index.02.%s", "DEF-f_index.03.%s"],
	"middle": ["DEF-f_middle.01.%s", "DEF-f_middle.02.%s", "DEF-f_middle.03.%s"],
	"ring": ["DEF-f_ring.01.%s", "DEF-f_ring.02.%s", "DEF-f_ring.03.%s"],
	"pinky": ["DEF-f_pinky.01.%s", "DEF-f_pinky.02.%s", "DEF-f_pinky.03.%s"],
	"thumb": ["DEF-thumb.01.%s", "DEF-thumb.02.%s", "DEF-thumb.03.%s"],
}
## 每节手指的弯曲角（度）。四指按「掌指骨→中节→末节」给。
const FINGER_CURL := [28.0, 32.0, 24.0]
## 拇指弯得少一点（拇指是绕着轮圈另一侧搭上去的）。
const THUMB_CURL := [18.0, 16.0, 12.0]
## 人物离摄像机多远就藏起来（米）。
##
## 人物是 19.8 万面 + 1090 根骨，一台车一份，
## 4 台车一起开就是 80 万面 —— 而远处的人只有几个像素，
## 白白拖着 GPU 不放。35 m 是个折中：赛车时看得见邻车的人，
## 再远的就看不见了。
const HIDE_DISTANCE := 35.0

var _skel: Skeleton3D = null
var _bones := {}          ## 名字 → 骨序号
var _model: Node3D = null ## 人物实例
var _model_xf := Transform3D.IDENTITY
var _model_xf_inv := Transform3D.IDENTITY
## 上身前倾的旋转（模型空间，绕 X 轴）
var _lean_rot := Basis.IDENTITY
## 方向盘（车身局部坐标）
var _wheel_pivot := Vector3.ZERO
var _wheel_axis := Vector3.UP
var _rim_radius := 0.15
var _steer := 0.0
## 静置姿态下各骨的全局变换（IK 的基准）
var _rest_xf := {}
## 骨的局部轴方向（静置时指向子骨，在模型空间里）
var _tail := {}
## 手掌法线在骨骼局部坐标里的方向
var _palm_local := {}
## 诊断用：左右手各自的握持点 / 腕 / 掌心（车身局部坐标）
var dbg_grip := {}
## 诊断用：最近一次解算的腕与掌心（车身局部坐标）
var _dbg_wrist := Vector3.ZERO
var _dbg_palm := Vector3.ZERO
## 腿骨（要缩起来的那些）—— 一次性算好。
## 每帧扫 1090 根骨做字符串匹配太贵了（实测姿势求解里这是大头）。
var _leg_bones: Array[int] = []
## 姿势是否已经写过一次（骨架进树之前写的会被丢掉）
var _posed := false
## 藏身理由：被「藏车身」藏掉（引擎盖视角）
var _hidden_body := false
## 藏身理由：离摄像机太远
var _hidden_far := false
## 藏身理由：当前视角不显示驾驶员（驾驶座视角）
var _hidden_view := false

func _ready() -> void:
	if _model == null:
		_spawn()
	# 骨骼姿势**必须等骨架进树之后才生效**：
	# 车是离屏造的（CarFactory 里造完再 add_child），
	# 所以调用 setup() 的时候骨架还没进树，这时写姿势会被静悄悄丢掉
	# （实测：手还在原地、腿也没缩掉）。
	# 所以进树后补写一次 —— 之后就不用每帧重写了，
	# 姿势只跟方向盘转角有关，转角变了才需要重解（见 set_steer）。
	set_process(true)


func _process(_delta: float) -> void:
	if _skel == null or not _skel.is_inside_tree():
		return
	# 距离剔除：太远就整个藏起来（省 GPU，见 HIDE_DISTANCE）
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		var far := cam.global_position.distance_to(global_position) > HIDE_DISTANCE
		if far != _hidden_far:
			_hidden_far = far
			_apply_visibility()
			if not far:
				# 重新露出来的时候姿势是旧的（藏起来这段时间方向盘转过），
				# 得补解一次，不然手会跟方向盘脱开
				_update_pose()
	if _posed:
		return
	_posed = true
	_pose_now()


## 生成驾驶员实例（人物场景 + 骨架索引）
func _spawn() -> void:
	if _model != null:
		return
	var packed := load(CHARACTER) as PackedScene
	if packed == null:
		push_error("驾驶员素材载入失败：%s" % CHARACTER)
		return
	_model = packed.instantiate() as Node3D
	_model.name = "Character"
	add_child(_model)
	_skel = _find_skeleton(_model)
	if _skel == null:
		push_error("驾驶员素材里没有骨架")
		return
	for i in _skel.get_bone_count():
		_bones[_skel.get_bone_name(i)] = i
	# 腿骨列表：一次性算好（每帧扫 1090 根骨做字符串匹配太贵）
	for i in _skel.get_bone_count():
		var bn := _skel.get_bone_name(i)
		if bn.contains("thigh") or bn.contains("shin") or bn.contains("foot"):
			_leg_bones.append(i)
	for key in ["DEF-upper_arm.L", "DEF-forearm.L", "DEF-hand.L",
			"DEF-upper_arm.R", "DEF-forearm.R", "DEF-hand.R"]:
		if not _bones.has(key):
			push_error("驾驶员骨架缺骨：%s" % key)
			return
	for key in ["DEF-upper_arm.L", "DEF-forearm.L", "DEF-hand.L",
			"DEF-upper_arm.R", "DEF-forearm.R", "DEF-hand.R"]:
		var idx: int = _bones[key]
		_rest_xf[key] = _skel.get_bone_global_rest(idx)
	# 骨骼轴（静置时从骨原点指向子骨的方向，在模型空间里）
	_tail["DEF-upper_arm.L"] = _tail_dir("DEF-upper_arm.L", "DEF-forearm.L")
	_tail["DEF-forearm.L"] = _tail_dir("DEF-forearm.L", "DEF-hand.L")
	_tail["DEF-upper_arm.R"] = _tail_dir("DEF-upper_arm.R", "DEF-forearm.R")
	_tail["DEF-forearm.R"] = _tail_dir("DEF-forearm.R", "DEF-hand.R")
	_tail["DEF-hand.L"] = _farthest_child_dir("DEF-hand.L")
	_tail["DEF-hand.R"] = _farthest_child_dir("DEF-hand.R")
	# 手掌法线：静置姿势里手掌朝身体内侧，
	# 左手的法线在模型空间里指向 -X、右手指向 +X。
	_palm_local["DEF-hand.L"] = _palm_local_axis("DEF-hand.L", Vector3(-1.0, 0.0, 0.0))
	_palm_local["DEF-hand.R"] = _palm_local_axis("DEF-hand.R", Vector3(1.0, 0.0, 0.0))


## 装配：坐进驾驶位
##
## eye_target：驾驶视线的机位（车身局部坐标）—— 人物的眼睛就落在这儿，
##             这样第一人称视角里「你就是驾驶员」。
## pivot / axis / radius：方向盘的枢轴、转轴、轮圈半径（车身局部坐标）。
## s：缩放。lean：上身前倾角（弧度）。
func setup(eye_target: Vector3, pivot: Vector3, axis: Vector3, radius: float,
		s: float, lean: float) -> void:
	_spawn()
	if _skel == null:
		return
	_wheel_pivot = pivot
	_wheel_axis = axis.normalized()
	_rim_radius = radius

	_lean_rot = Basis(Vector3.RIGHT, lean)

	# 人物变换：转 180° 让脸朝车头（模型里人物朝 +Z、人物的左是 +X，
	# 车头是 -Z），再前倾，最后等比缩放。
	# 位置由「眼睛要落在 eye_target」反推。
	#
	# ## 前倾为什么是**节点旋转**而不是骨骼姿势
	#
	# 素材的骨骼链是**分叉**的，三条链没有共同的祖先（只有 root）：
	#   手臂  DEF-upper_arm.L ← ORG-shoulder.L ← ORG-spine.004 ← …
	#   头    DEF-eye.L      ← MCH-eye.L     ← ORG-face      ← …
	#   躯干  DEF-spine.001  ← DEF-spine     ← root
	# 改 DEF-spine 只会让躯干动，头和手臂不动 —— 看着像脖子被拧断。
	#
	# 节点整体前倾就没这个问题：所有网格一起转。
	# 腿是收起来藏进座椅里的（见 _pose_now），整体前倾看不出来。
	var rot := Basis(Vector3.UP, PI) * _lean_rot
	var origin := eye_target - rot * (EYE * s)
	_model_xf = Transform3D(rot.scaled(Vector3(s, s, s)), origin)
	_model_xf_inv = _model_xf.affine_inverse()
	_model.transform = _model_xf
	_pose_now()


## 写全部骨骼姿势：腿收起 → 手臂 IK（顺序就是父子顺序）
func _pose_now() -> void:
	if _skel == null:
		return
	_pose_legs()
	_update_pose()


## 腿：整个收起来。
##
## 为什么不要腿：车的座舱只有实车的 ~2/3（见文件头），
## 人的腿在这么小的座舱里放不下 —— 实测脚会从车门下面露出来。
## 而腿在车里本来就**看不见**（被座椅和仪表台挡得严严实实），
## 所以直接把腿骨缩成 0：绑定在腿上的顶点全部塌到髋关节，等于「没有腿」。
## 人变成上半身，坐在驾驶位上握着方向盘 —— 看着完全正常。
##
## ⚠️ ORG-* 和 DEF-* **都要缩**：这个素材的网格有一半顶点绑在
## Rigify 的控制器（ORG-thigh / ORG-shin / ORG-foot）上，
## 只缩 DEF 的话脚还在原地（实测：脚仍然从车门下面露出来）。
##
## 只需要做一次：缩放改的是骨的局部姿势，
## 手臂的姿势是写在别的骨上的，不会把它冲掉。
func _pose_legs() -> void:
	if _skel == null or _leg_bones.is_empty():
		return
	var tiny := Vector3(0.001, 0.001, 0.001)
	for i in _leg_bones:
		_skel.set_bone_pose_scale(i, tiny)


## 方向盘转角（弧度，正 = 左转）。手会跟着轮圈走。
func set_steer(angle: float) -> void:
	if is_equal_approx(angle, _steer):
		return
	_steer = angle
	_update_pose()


## 重解手臂姿势
func _update_pose() -> void:
	if _skel == null:
		return
	# 藏起来了就别算了（重新露出来时会补解一次）
	if _hidden_far:
		return
	var rot := Basis(_wheel_axis, _steer)
	var grip := deg_to_rad(GRIP_DEG)
	# 轮圈平面内的两个正交方向。
	# left_dir = 转轴 × 上（指向驾驶员时这个方向是车的**左**）；
	# up_in_plane = 上方向在轮平面内的投影（不能直接用叉乘 ——
	#   不同车的转轴朝向不一样，叉乘出来的方向会一会儿上一会儿下）。
	var left_dir := _wheel_axis.cross(Vector3.UP)
	if left_dir.length_squared() < 0.0001:
		left_dir = _wheel_axis.cross(Vector3.FORWARD)
	left_dir = left_dir.normalized()
	var up_in_plane := Vector3.UP - _wheel_axis * Vector3.UP.dot(_wheel_axis)
	if up_in_plane.length_squared() < 0.0001:
		up_in_plane = Vector3.BACK - _wheel_axis * Vector3.BACK.dot(_wheel_axis)
	up_in_plane = up_in_plane.normalized()
	for side in ["L", "R"]:
		var sgn := 1.0 if side == "L" else -1.0
		# 握持点跟着方向盘一起转：把「轮圈平面内的径向方向」绕转轴转 _steer。
		#
		# ⚠️ 转轴和角度必须跟 SteeringWheelVisual 用的是同一个 ——
		# 方向盘的网格就是绕这个轴转这个角度的，
		# 握持点不跟着转的话，手就跟方向盘脱开了（之前就是这个 bug）。
		var radial := (rot * (left_dir * sgn * cos(grip) + up_in_plane * sin(grip))).normalized()
		var rim_point := _wheel_pivot + radial * _rim_radius
		_solve_arm(side, rim_point)
		dbg_grip[side] = {"rim": rim_point, "wrist": _dbg_wrist, "palm": _dbg_palm}


## 解一条手臂（两骨 IK + 手指卷曲）
##
## 腕该放哪不是直接对着握持点 —— **手掌是从手腕往前长的**，
## 腕落在轮圈上就等于手心穿过轮圈。要的是**掌心**贴在轮圈管子上，
## 所以腕得从掌心往回退「半个手掌 + 一个管半径」。
##
## 掌心往哪边 = 前臂方向，而前臂方向又取决于腕在哪 —— 是个环。
## 所以解两遍：第一遍拿个粗位置解出前臂方向，第二遍用真方向重解
## （第二遍解出来的前臂方向跟第一遍只差一两度，收敛得很快）。
func _solve_arm(side: String, rim_point_car: Vector3) -> void:
	# 第一遍的粗位置：腕在轮圈朝驾驶员的那一侧
	var wrist_target := rim_point_car + _wheel_axis * WRIST_OFFSET
	for pass_i in 2:
		# 第一遍不卷手指：第二遍会把手指复位到静置形状再卷，
		# 第一遍卷的那一下是白算的（手指卷曲是最贵的一步）。
		var fore_dir := _solve_arm_once(side, wrist_target, rim_point_car, pass_i == 1)
		wrist_target = rim_point_car - fore_dir * (RIM_TUBE + PALM_OFFSET)


## 解一次手臂的 IK（把腕放到 wrist_target_car），返回前臂方向。
## curl_fingers：要不要卷手指（第一遍不用，省一次开销）。
func _solve_arm_once(side: String, wrist_target_car: Vector3, rim_point_car: Vector3,
		curl_fingers: bool) -> Vector3:
	var upper := "DEF-upper_arm.%s" % side
	var fore := "DEF-forearm.%s" % side
	var hand := "DEF-hand.%s" % side
	# 目标换算到模型空间（骨骼姿势就写在这个空间里）
	var target: Vector3 = _model_xf_inv * wrist_target_car
	var sx := 1.0 if side == "L" else -1.0
	# 肩膀位置（模型空间）。
	# 前倾是节点旋转做的，所以这里用**没前倾**的静置位置 ——
	# 节点变换会把整个上半身一起转过去。
	var shoulder := _mirror_x(SHOULDER, sx)
	var elbow_rest := _mirror_x(ELBOW, sx)
	var wrist_rest := _mirror_x(WRIST, sx)
	var l1 := (elbow_rest - shoulder).length()
	var l2 := (wrist_rest - elbow_rest).length()

	var to_target := target - shoulder
	if to_target.length_squared() < 0.000001:
		return Vector3.FORWARD
	var dir := to_target.normalized()
	# 够不到就伸直，够太近就折到底（避免 acos 出 NaN）
	var d := clampf(to_target.length(), absf(l1 - l2) + 0.005, l1 + l2 - 0.005)
	var effective := shoulder + dir * d

	# 肘的弯向：往下沉 + 往外撇（驾驶员的手肘就是这么放的）。
	#
	# bend_ref 是「肘应该偏到哪一侧」的方向（模型空间，y 向上）：
	#   y 分量往下、x 分量往外（+X 是人物的左，所以左臂往外是 +X、右臂是 -X）。
	# 把它投影到垂直于「肩→手」的方向上，就是肘的偏移方向。
	var bend_ref := Vector3(sx * 0.4, -1.0, 0.0)
	var perp := bend_ref - dir * bend_ref.dot(dir)
	if perp.length_squared() < 0.0001:
		perp = Vector3.FORWARD - dir * Vector3.FORWARD.dot(dir)
	perp = perp.normalized()
	var axis_n := dir.cross(perp).normalized()
	# 肩角
	var cos_a := clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var alpha := acos(cos_a)
	# 上臂的新方向：绕 axis_n 转 +alpha。
	#
	# 符号必须是 +：axis_n = dir × perp，所以绕 axis_n 转 +90° 会把 dir 转成 perp
	# （右手定则：(dir×perp)×dir = perp）。转 -alpha 的话肘会**朝上**弯 ——
	# 实测肘会跑到肩→手连线上面 7 cm，看着像耸肩（实测：肩 y=1.263、肘 y=1.317）。
	var upper_dir := (Basis(axis_n, alpha) * dir).normalized()
	var elbow_new := shoulder + upper_dir * l1
	var fore_dir := (effective - elbow_new).normalized()

	# 写全局姿势（必须父 → 子）
	_write_bone(upper, shoulder, _aim(upper, upper_dir))
	_write_bone(fore, elbow_new, _aim(fore, fore_dir))
	# 手：掌骨的**局部 Y 轴**顺着前臂方向（手腕不打弯），
	# 再绕手臂轴滚一下，让掌心朝向握持点。
	#
	# 为什么用局部 Y 而不是「指向子骨的方向」：
	# DEF-hand.L 的直接子骨是掌骨控制器（ORG-palm.*），那个方向
	# 跟手指真正的朝向差 14°，手会歪着。
	var hand_basis := _aim_axis(hand, Vector3(0.0, 1.0, 0.0), fore_dir)
	var palm_world: Vector3 = hand_basis * Vector3(_palm_local[hand])
	# 掌心朝向轮圈上的握持点（不是盘心 —— 手是抓在那一点上的）
	var to_grip := (rim_point_car - effective).normalized()
	var roll := _roll_to(palm_world, to_grip, fore_dir)
	hand_basis = Basis(fore_dir, roll) * hand_basis
	_write_bone(hand, effective, hand_basis)
	# 手指：卷起来包住轮圈（不卷的话五指张着，像在够方向盘而不是握着）
	if curl_fingers:
		_curl_fingers(side, hand_basis)

	_dbg_wrist = _model_xf * effective
	_dbg_palm = _model_xf * (effective + fore_dir * PALM_OFFSET)
	return fore_dir


## 让骨骼的局部轴指向目标方向，返回新的全局基
func _aim(key: String, new_dir: Vector3) -> Basis:
	var rest: Transform3D = _rest_xf[key]
	var delta := _rotation_between(Vector3(_tail[key]), new_dir)
	return Basis(delta) * rest.basis


## 让骨骼的某根**局部轴**指向目标方向，返回新的全局基
##
## 比 _aim 准：_aim 转的是「指向子骨的方向」，
## 而有些骨（手骨 DEF-hand.*）的子骨方向跟它自己的长轴差十几度。
func _aim_axis(key: String, local_axis: Vector3, new_dir: Vector3) -> Basis:
	var rest: Transform3D = _rest_xf[key]
	var cur := (rest.basis * local_axis).normalized()
	var delta := _rotation_between(cur, new_dir)
	return Basis(delta) * rest.basis


## 手指卷曲：把每根手指的三节往掌心方向卷起来，包住轮圈。
##
## ## 弯曲轴 = 骨长方向 × 手掌法线
##
## 手指只能往掌心的方向弯（人体关节就是这样），
## 所以这条轴就是手指的弯曲轴。
##
## ## 每帧必须先复位再卷
##
## 卷曲是**相对静置姿势**的：如果直接拿当前姿势接着卷，
## 每帧多卷一点，手指会卷成螺旋。所以每节都先按
## 「父骨的当前全局姿势 × 这根骨的局部静置」复位，再叠上弯曲角。
##
## ## 弯向哪边不手算
##
## 左右手的手掌法线朝向不同，弯向也就不同。
## 拿一个极小的角度试一下，看是更靠近手掌法线还是更远离，取靠近的。
func _curl_fingers(side: String, hand_basis: Basis) -> void:
	var hand := "DEF-hand.%s" % side
	if not _bones.has(hand):
		return
	var palm_normal := (hand_basis * Vector3(_palm_local[hand])).normalized()
	for key in FINGER_CHAINS.keys():
		var chain: Array = FINGER_CHAINS[key]
		var angles: Array = THUMB_CURL if key == "thumb" else FINGER_CURL
		var parent_idx: int = -1
		for j in chain.size():
			var bone_name: String = str(chain[j]) % side
			if not _bones.has(bone_name):
				continue
			var idx: int = _bones[bone_name]
			if parent_idx < 0:
				parent_idx = _skel.get_bone_parent(idx)
			if parent_idx < 0:
				continue
			# 父骨的当前全局姿势（已经卷好的）
			var parent_global: Transform3D = _skel.get_bone_global_pose(parent_idx)
			# 先复位到「相对父骨的静置形状」，否则弯曲会逐帧累积
			var uncurled := parent_global * _skel.get_bone_rest(idx)
			_skel.set_bone_global_pose(idx, uncurled)
			var cur: Transform3D = _skel.get_bone_global_pose(idx)
			# 骨长方向（局部 +Y 指到子骨）和弯曲轴
			var dir := (cur.basis * Vector3(0.0, 1.0, 0.0)).normalized()
			var axis := dir.cross(palm_normal)
			if axis.length_squared() < 0.000001:
				continue
			axis = axis.normalized()
			# 试一下两个方向，取「更靠近手掌法线」的那个
			var sgn := 1.0
			if (Basis(axis, 0.05) * dir).dot(palm_normal) < dir.dot(palm_normal):
				sgn = -1.0
			var ang := deg_to_rad(float(angles[j])) * sgn
			_skel.set_bone_global_pose(idx, Transform3D(
				Basis(axis, ang) * cur.basis, cur.origin))
			parent_idx = idx


## 写一根骨的全局姿势
func _write_bone(key: String, origin: Vector3, basis: Basis) -> void:
	var idx: int = _bones[key]
	_skel.set_bone_global_pose(idx, Transform3D(basis, origin))


## 只镜像左右轴（x）。
##
## 不能写成 `p * sx` —— 那样 y、z 也一起取反，
## 右臂的肩膀会跑到 y = -1.26（髋关节以下），整条胳膊就废了
## （实测：右臂的肘腕落在腰胯附近，手够不到方向盘）。
static func _mirror_x(p: Vector3, sx: float) -> Vector3:
	return Vector3(p.x * sx, p.y, p.z)


## 从 from 转到 to 的最小旋转
static func _rotation_between(from: Vector3, to: Vector3) -> Quaternion:
	var a := from.normalized()
	var b := to.normalized()
	var c := a.dot(b)
	if c > 0.999999:
		return Quaternion.IDENTITY
	if c < -0.999999:
		var ax := a.cross(Vector3.FORWARD)
		if ax.length_squared() < 0.0001:
			ax = a.cross(Vector3.RIGHT)
		return Quaternion(ax.normalized(), PI)
	var axis := a.cross(b).normalized()
	return Quaternion(axis, acos(clampf(c, -1.0, 1.0)))


## 骨在静置时指向子骨的方向（模型空间）
func _tail_dir(parent: String, child: String) -> Vector3:
	var a: Transform3D = _rest_xf[parent]
	var b: Transform3D = _rest_xf[child]
	return (b.origin - a.origin).normalized()


## 骨在静置时指向「最远的子骨」的方向（手指尖那一头）
func _farthest_child_dir(key: String) -> Vector3:
	var idx: int = _bones[key]
	var a: Transform3D = _rest_xf[key]
	var best := Vector3(0.0, -1.0, 0.0)
	var best_d := 0.0
	for i in _skel.get_bone_count():
		if _skel.get_bone_parent(i) != idx:
			continue
		var p: Vector3 = _skel.get_bone_global_rest(i).origin
		var d := (p - a.origin).length()
		if d > best_d:
			best_d = d
			best = p - a.origin
	if best_d < 0.0001:
		return Vector3(0.0, -1.0, 0.0)
	return best.normalized()


## 手掌法线在骨骼局部坐标里的方向
func _palm_local_axis(key: String, world_dir: Vector3) -> Vector3:
	var rest: Transform3D = _rest_xf[key]
	return rest.basis.inverse() * world_dir


## 绕 axis 把 from_dir 滚到 to_dir 需要的角度
static func _roll_to(from_dir: Vector3, to_dir: Vector3, axis: Vector3) -> float:
	var a := from_dir - axis * from_dir.dot(axis)
	var b := to_dir - axis * to_dir.dot(axis)
	if a.length_squared() < 0.0001 or b.length_squared() < 0.0001:
		return 0.0
	a = a.normalized()
	b = b.normalized()
	return atan2(axis.dot(a.cross(b)), clampf(a.dot(b), -1.0, 1.0))


## 显示 / 隐藏驾驶员（引擎盖视角要把车身藏掉，人也跟着藏）
func set_parts_visible(v: bool) -> void:
	_hidden_body = not v
	_apply_visibility()


## 实际生效的可见性 = 三个藏身理由的「与」
##
##   _hidden_body：引擎盖视角把车身藏了（人跟着藏）
##   _hidden_far  ：离摄像机太远（见 _process 里的距离剔除）
##   _hidden_view ：驾驶座视角不显示驾驶员（见 set_view_visible）
##
## 三个理由会同时存在，所以不能用一个布尔直接存 —— 得分开记，
## 否则「藏车身」和「离太远」互相覆盖会打架。
func _apply_visibility() -> void:
	if _model == null:
		return
	var v := not (_hidden_body or _hidden_far or _hidden_view)
	for c in _model.get_children():
		_set_visual_visible(c, v)


## 视角开关：驾驶座视角不显示驾驶员。
##
## 为什么驾驶座视角不显示：
##   驾驶座视角下镜头就在驾驶员的**眼睛位置**，
##   看到的「自己的手」其实是贴在镜头前面的一小块网格 ——
##   手握轮圈的姿态很难调到不穿模、不挡视线，
##   而且第一人称视角本来也看不见自己的身体。
##   车外视角（追车 / 车外环绕）里人照常显示。
func set_view_visible(v: bool) -> void:
	_hidden_view = not v
	_apply_visibility()


static func _set_visual_visible(node: Node, v: bool) -> void:
	if node is VisualInstance3D:
		(node as VisualInstance3D).visible = v
	for c in node.get_children():
		_set_visual_visible(c, v)


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var r := _find_skeleton(c)
		if r != null:
			return r
	return null
