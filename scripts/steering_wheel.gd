class_name SteeringWheelVisual
extends Node3D
## 方向盘：跟着**前轮的实际转角**转。
##
## 挂在 "Body" 容器下面 —— 引擎盖视角要把车身整个藏掉，
## 方向盘是车身的一部分，跟着藏才对（驾驶座视角相反：车身留着，方向盘才看得见）。
##
## ## 为什么转轴必须逐车登记
##
## 三个车模的方向盘既没有规律的名字，也没有一样的倾角：
##   E30  节点叫 "Torus"，转向柱往后仰 34°，而且**倾角烘进了网格顶点**
##         （节点的变换本身一点旋转都没有）
##   911  节点叫 "Steer"，转向柱竖直（盘面垂直于 Z 轴）
##   RS6  节点叫 "Wheels"（是方向盘，不是轮子），仰 14°
##
## 所以：
##   · 不能靠节点名猜（名字里根本没有 wheel/wheel 之外的意思）
##   · 不能用**世界轴** —— 世界轴跟车身的姿态无关，转车的时候
##     方向盘会「摆」而不是「转」（看着像方向盘被掰歪了）
##   · 必须用**节点自己的局部轴**，车模整体怎么摆、怎么缩放都不影响
##
## ## 轴的约定：指向驾驶员
##
## 轴指向驾驶员，于是「绕轴正角度」= 从驾驶员看逆时针 = **左转**，
## 正好跟 GEVP 的「steering_input > 0 = 左转」对上（见 RallyCar）。
## 轴指反了的话，方向盘会跟车往相反的方向转 —— 一眼就看得出来。
##
## ## 绕自己的轴、绕自己的中心转
##
## 枢轴取的是**节点局部包围盒的中心**（不是节点原点）：
##   911 的方向盘网格偏在原点后面 7 cm，用原点当枢轴的话
##   方向盘转起来会一边转一边往外飘。
##
## 绕轴转一个点 p：p' = 枢轴 + R·(p - 枢轴)，其中 R = Basis(axis, angle)。
## 所以节点的变换是：
##   新 basis  = R · 原 basis
##   新 origin = 枢轴 + R · (原 origin - 枢轴)

## 打死方向时方向盘的视觉转角（弧度，从中间算起）。
##
## 150° 的来历：真车从中间打到一头大约 180~270°，但那是**真车的方向盘**；
## 这里的车厢窄、方向盘在画面里偏下，转太多会有一圈扫出画面。
## 150° 转过去的话轮辐正好斜着，看起来是在「打方向」而不是「甩」。
const MAX_ANGLE := deg_to_rad(150.0)

## 方向盘的网格零件（每个都是 MeshInstance3D，挂在本节点下）
var parts: Array[MeshInstance3D] = []
## 静止时的部件变换（父节点空间 = 车身局部坐标）
var base_xforms: Array[Transform3D] = []
## 旋转枢轴（父节点空间）
var pivot := Vector3.ZERO
## 转轴（父节点空间，单位向量，指向驾驶员）
var axis := Vector3.UP
## 当前转角（弧度，正 = 左转）
var angle := 0.0


## 装配方向盘。
##
## specs：[{mesh: Mesh, xform: Transform3D}] —— 要跟着转的零件，
##        xform 是它们在车身局部坐标里的静止变换。
## p：枢轴（盘心）
## a：转轴（指向驾驶员）
func setup(specs: Array, p: Vector3, a: Vector3) -> void:
	pivot = p
	axis = a.normalized()
	base_xforms.clear()
	parts.clear()
	for s: Dictionary in specs:
		var mi := MeshInstance3D.new()
		mi.name = "Part%d" % parts.size()
		mi.mesh = s["mesh"]
		mi.transform = s["xform"]
		add_child(mi)
		parts.append(mi)
		base_xforms.append(s["xform"])
	set_angle(0.0)


## 转到指定角度（弧度，正 = 左转）
func set_angle(rad: float) -> void:
	angle = rad
	var rot := Basis(axis, rad)
	for i in parts.size():
		var base := base_xforms[i]
		parts[i].transform = Transform3D(rot * base.basis, pivot + rot * (base.origin - pivot))


## 显示 / 隐藏方向盘（引擎盖视角要把车身藏掉，方向盘跟着藏）
func set_parts_visible(v: bool) -> void:
	for mi in parts:
		mi.visible = v
