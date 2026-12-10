class_name CarGlass
extends RefCounted
## 车窗玻璃：半透明 + 镜面。
##
## 素材里的玻璃是**不透明的灰板**（glTF 里 alphaMode=OPAQUE、roughness=0），
## 从外面看就是一块死灰：既看不见车里的座椅，也没有玻璃该有的环境反射。
##
## 三个车模都带内饰（E30 有 Front Chair、911 有 Seating、RS6 有 Dashboard），
## 所以把玻璃改成半透明就能看见里面的座椅 —— 这是「像真车」的最大来源。
##
## 参数为什么这么定：
##   alpha 0.5    能透出内饰轮廓，又保留玻璃的暗色
##                （真车玻璃从外面看也是暗的，全透明反而像没装玻璃）
##   底色 ×0.45   压暗成「茶色玻璃」：E30 素材的玻璃底色是 0.58 的浅灰，
##                直接半透明会是一层白雾
##   粗糙 0.06    镜面：映出天空和地面，斜看有一道高光
##   高光 0.9     掠射角的高光要够强，否则镜面感出不来
##   只画外侧     背面剔除 → 一块玻璃只混一次，不叠成两层雾
##
## 为什么不用「材质名完全匹配」的名单：三家素材的玻璃材质名完全不同
## （Glass Windows / windows.004 / Window glass），而且灯罩、玻璃支撑条
## 的名字里也带 glass —— 名单得每个车型维护一份，规则不用。
## 规则在三家素材的**全部 191 个材质名**上验过：
##   E30 命中 4 个（Headlight_Glass 正确排除）
##   911 命中 2 个（Mirror_Baked 正确排除）
##   RS6 命中 3 个（Backlight glass、*Glass-Supports 正确排除）

## 玻璃的半透明度
const ALPHA := 0.5
## 底色压暗倍率（茶色玻璃）
const TINT := 0.45
## 粗糙度：越低越像镜子
const ROUGHNESS := 0.06
## 高光强度
const SPECULAR := 0.9

## 名字里这些词的一律**不算**车窗（灯罩、后视镜、玻璃支撑条）
const EXCLUDE_WORDS := ["light", "mirror", "support", "wiper", "rubber", "head"]


## 材质名看起来像车窗玻璃吗？
static func looks_like_glass(mat_name: String) -> bool:
	var n := mat_name.to_lower()
	if n.is_empty():
		return false
	if not (n.contains("glass") or n.contains("window")):
		return false
	for bad in EXCLUDE_WORDS:
		if n.contains(bad):
			return false
	return true


## 给一个网格实例的玻璃面换上玻璃材质。返回换了几块。
##
## 原材质是**复制**一份再改：导入资源的材质是共享的（场上所有同款车共用一份），
## 直接改会把所有车一起改了。跟 CarPaint 同一个道理。
static func apply(mi: MeshInstance3D) -> int:
	if mi == null or mi.mesh == null:
		return 0
	var hit := 0
	for s in mi.mesh.get_surface_count():
		var mat := mi.mesh.surface_get_material(s)
		if mat == null:
			continue
		if not looks_like_glass(mat.resource_name):
			continue
		var dup := mat.duplicate() as BaseMaterial3D
		if dup == null:
			continue
		dup.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		var c := dup.albedo_color
		dup.albedo_color = Color(c.r * TINT, c.g * TINT, c.b * TINT, ALPHA)
		dup.roughness = ROUGHNESS
		dup.metallic = 0.0
		dup.metallic_specular = SPECULAR
		dup.cull_mode = BaseMaterial3D.CULL_BACK
		mi.set_surface_override_material(s, dup)
		hit += 1
	return hit
