class_name CarPaint
extends RefCounted
## 车漆染色：给外部车模的漆面材质叠一个颜色因子。
##
## 为什么需要这个：
##   外部车模的漆面贴图**不一定带颜色**。保时捷 911 的车身贴图
##   `car-004-..._BODY_bake_clr.webp` 有 96.6% 的像素是纯白（只烘了黑缝），
##   于是车开出来是一台白模。这不是材质管线坏了，是素材本身就是白漆。
##   （E30 的漆面贴图平均 RGB (107,46,48) 是红的，RS6 的也有颜色。）
##
## 做法：给漆面材质设一个 albedo_color 因子 —— Godot 里最终反照率
##   = albedo_color × albedo_texture，白贴图乘上颜色就是染色。
##
## 为什么不改贴图：导入资源在运行时是只读的，导出成游戏包后更改不了。
## 为什么不直接改原材质：导入的材质是共享资源，改了会把菜单预览、
##   场上所有同款车一起染掉；而且导出后写只读资源会报错。
##   所以先 duplicate() 一份再改。
##
## 为什么不整块覆盖（material_override）：车身是几十个网格节点，
##   每个节点上好几个 surface、材质各不相同（玻璃 / 尾灯 / 铭牌 / 漆面），
##   整块覆盖会把这些一起换掉。这里用 set_surface_override_material
##   只替换**指定 surface** 的材质，网格数据一点不复制。
##
## 只染「明确点名」的材质：镜子、车牌、刹车盘这几个的贴图也接近白色，
##   但它们不是车漆 —— 一起染就会变成「彩色镜子 + 彩色车牌」。

## spec 的形状：
##   {"materials": ["bODY_Baked", "Spoiler_Baked"], "color": Color(1.0, 0.78, 0.05)}
##   materials —— 材质名关键字（大小写不敏感的包含匹配）
##   color    —— 漆色因子（乘在贴图上）
##
## 空 spec / 没有 materials / 颜色是纯白 → 什么都不做（素材自带颜色就别动）。


## 给一个网格实例的车漆上色。返回实际替换了几个 surface。
static func apply(mi: MeshInstance3D, spec: Dictionary) -> int:
	if mi == null or mi.mesh == null or spec.is_empty():
		return 0
	var patterns: Array = spec.get("materials", [])
	if patterns.is_empty():
		return 0
	var color: Color = spec.get("color", Color(1, 1, 1))
	if color.r >= 0.999 and color.g >= 0.999 and color.b >= 0.999:
		return 0
	var hit := 0
	for s in mi.mesh.get_surface_count():
		var mat := mi.mesh.surface_get_material(s)
		if mat == null:
			continue
		if not _matches(mat.resource_name, patterns):
			continue
		var dup := mat.duplicate() as BaseMaterial3D
		if dup == null:
			continue
		dup.albedo_color = color
		mi.set_surface_override_material(s, dup)
		hit += 1
	return hit


## 材质名匹配：大小写不敏感的「包含」。
## 用包含而不是全等，是为了允许写 "body" 这种短关键字；
## 风险由调用方控制（每个车型的 spec 只写自己那几个材质名）。
static func _matches(mat_name: String, patterns: Array) -> bool:
	if mat_name.is_empty():
		return false
	var n := mat_name.to_lower()
	for p in patterns:
		var pat := str(p).to_lower()
		if pat.is_empty():
			continue
		if n.contains(pat):
			return true
	return false
