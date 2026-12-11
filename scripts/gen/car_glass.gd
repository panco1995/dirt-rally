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
## 玻璃**内层**的半透明度（从车里往外看的那一面，见 _add_inner）
const INNER_ALPHA := 0.14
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
##
## 换完之后还会给玻璃加一层**内层**（从车里往外看的那一面，见 _add_inner）。
static func apply(mi: MeshInstance3D) -> int:
	if mi == null or mi.mesh == null:
		return 0
	var hit := 0
	var glass_surfaces: Array[int] = []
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
		glass_surfaces.append(s)
		hit += 1
	if hit > 0:
		_add_inner(mi, glass_surfaces)
	return hit


## 给玻璃加一层「从内侧看」的副本。
##
## ## 为什么必须有内层
##
## 外层是「只画外侧」（CULL_BACK）—— 一块玻璃只混一次，不叠成两层雾。
## 但从**驾驶座**往里看，看到的是玻璃的**内侧面**，正好是被背面剔除的那一面 →
## 整块玻璃**完全不渲染**：挡风玻璃和侧窗变成「直接通向外面」的洞，
## 从驾驶座看过去就像车身缺了一块（实测 E30 的左上角整块是地形和天空，
## 只有 A 柱和门框还立在那儿）。
##
## 这个坑之前没暴露，是因为早先只有车外视角 —— 第一人称视角是把整个车身
## 藏掉的，从来没从车里往外看过。加了驾驶座视角才撞上。
##
## ## 为什么内层要单独一个网格
##
## 内层只该画玻璃那几块面。要是整个网格复制一份，车身的实体部分会画两遍
## （z-fighting + 多一倍开销）。
##
## ## 为什么内层用 CULL_FRONT 而不是 CULL_DISABLED
##
## CULL_DISABLED 会把**外层也**变成两面都画。外层是单层曲面
## （实测三台车的玻璃面都是单层开放面：开边 26~280 条，不是闭合壳体），
## 所以两面都画也只会画一次 —— 外侧不会双层混合。
## 但那会让**车内**看到的挡风玻璃也是 0.5 透明度（外层的值），
## 整个前方路面被压暗约 37%，开车看不清路。
##
## 分成两层之后：外侧看到的还是现在这层 0.5 茶色玻璃（一模一样），
## 车内看到的是 0.14 的淡玻璃 + 一点镜面反光 —— 车厢是封闭的，路还是亮的。
static func _add_inner(mi: MeshInstance3D, surfaces: Array[int]) -> void:
	var src := mi.mesh
	var inner_mesh := ArrayMesh.new()
	for s in surfaces:
		var arrays := src.surface_get_arrays(s)
		if arrays.is_empty():
			continue
		var mat := src.surface_get_material(s)
		var dup := mat.duplicate() as BaseMaterial3D
		if dup == null:
			continue
		dup.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		var c := dup.albedo_color
		dup.albedo_color = Color(c.r * TINT, c.g * TINT, c.b * TINT, INNER_ALPHA)
		dup.roughness = ROUGHNESS
		dup.metallic = 0.0
		dup.metallic_specular = SPECULAR
		dup.cull_mode = BaseMaterial3D.CULL_FRONT
		var idx := inner_mesh.get_surface_count()
		inner_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		inner_mesh.surface_set_material(idx, dup)
	if inner_mesh.get_surface_count() == 0:
		return
	var inner := MeshInstance3D.new()
	inner.name = "GlassInner"
	inner.mesh = inner_mesh
	# 不投影：外层已经在投影了，两层都投影会让车的影子多一层黑边
	inner.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.add_child(inner)
