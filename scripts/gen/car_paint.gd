class_name CarPaint
extends RefCounted
## 车漆：调色板 + 给车模的漆面材质上色。
##
## 为什么三台车要各写一套：
##   三台车的漆面**底色和材质结构完全不一样**：
##     · 911  漆面贴图是白的（96.6% 纯白）—— 不上色就是一台白模
##     · E30  漆面是**红色烘焙在十几块面板贴图里**（每块底色还略有差异）
##     · RS6  漆面材质**根本没有贴图**，颜色直接存在 albedo_color 里
##   所以「乘一个颜色就行」在 E30 上会发浑（红底 × 蓝 = 暗紫）。
##   正确做法是**按漆面基色归一化**：先除掉底色，再乘目标色 ——
##   底色在漆面规格里写着（"base"），纯色材质则直接写目标色。
##
## 归一化在线性空间里做：贴图和 albedo_color 在着色器里都是 sRGB→线性之后
## 再相乘的，所以除法也得在线性空间里做，否则蓝通道会被红底吃掉。
## 有些组合（红底车染蓝）算出来的因子会 **大于 1** —— 这是对的：
## 贴图里本来就没有多少蓝，得靠因子补上。
##
## 为什么不改贴图：导入资源在运行时是只读的，导出成游戏包后也改不了；
## 一张 1024² 的贴图在 GDScript 里逐像素改要好几秒。
## 为什么不直接改原材质：导入的材质是共享资源（场上所有同款车共用一份），
## 改一处会把所有同款车一起染掉。所以先 duplicate() 一份再改。
##
## 为什么不整块覆盖（material_override）：车身是几十个网格节点，
## 每个节点上好几个 surface、材质各不相同（玻璃 / 尾灯 / 铭牌 / 漆面），
## 整块覆盖会把这些一起换掉。这里用 set_surface_override_material
## 只替换**指定 surface** 的材质，网格数据一点不复制。

## 调色板：所有车共用一套。
##
## "original" = 不动材质，保留素材自己的颜色（E30 的红、RS6 的灰蓝）。
const PALETTE := [
	{"id": "original", "color": Color(1, 1, 1)},
	{"id": "miami", "color": Color(1.00, 0.78, 0.05)},
	{"id": "gt3", "color": Color(0.80, 0.06, 0.05)},
	{"id": "blue", "color": Color(0.05, 0.16, 0.55)},
	{"id": "green", "color": Color(0.07, 0.36, 0.13)},
	{"id": "silver", "color": Color(0.72, 0.75, 0.78)},
	{"id": "black", "color": Color(0.05, 0.05, 0.06)},
	{"id": "orange", "color": Color(0.95, 0.33, 0.02)},
]


## 调色板里的全部 id
static func ids() -> Array:
	var out: Array = []
	for p in PALETTE:
		out.append(str(p["id"]))
	return out


## 某个 id 的颜色。认不出来回落到白色（= 原色，不动材质）。
static func color_of(paint_id: String) -> Color:
	for p in PALETTE:
		if str(p["id"]) == paint_id:
			return p["color"]
	return Color(1, 1, 1)


## 某个 id 的翻译键（色板按钮的 tooltip 用）
static func label_key(paint_id: String) -> String:
	return "paint.%s" % paint_id


## 洗一副漆色牌，给 AI 车一人一张 —— 同一局里 AI 车**不重色**。
##
## 为什么不用「每台各抽一次」：AI 有 3 台、8 种颜色，纯随机会有一对撞色
## （概率约 1/3），看着还是两台一样的车。洗牌后前 N 个必然互不相同。
##
## rng 用自己的随机源（不碰全局 RNG —— 全局 RNG 还被别处用着，
## 搅乱它会毁掉那些地方的可复现性）。
static func shuffled_ids(rng: RandomNumberGenerator) -> Array:
	var out := ids()
	# Fisher-Yates 洗牌
	for i in range(out.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = out[i]
		out[i] = out[j]
		out[j] = t
	return out


## 玩家选的漆色 id：选了就用选的，没选用这台车的默认漆色。
##
## stored 是本次游戏里选中的值（可能是空串 = 没选过），
## car 是车型表里那一行（默认漆色写在 "paint"."default" 里）。
static func paint_id_for(car: Dictionary, stored: String) -> String:
	if ids().has(stored):
		return stored
	var def := str(car.get("paint", {}).get("default", "original"))
	if ids().has(def):
		return def
	return "original"


## 车型表的一行 + 玩家选的漆色 → 能直接用的上漆规格。
##
## 返回 {"paint_id", "color", "materials", "base"}：
##   paint_id  调色板 id（"original" 时 apply() 什么都不做）
##   color     目标色
##   materials 要上漆的材质名（大小写不敏感的全等匹配）
##   base      这台车漆面贴图自己的底色（归一化时当除数）
static func build_spec(car: Dictionary, paint_id: String) -> Dictionary:
	var base_spec: Dictionary = car.get("paint", {})
	if base_spec.is_empty():
		return {}
	var pid := paint_id_for(car, paint_id)
	var out := base_spec.duplicate(true)
	out["paint_id"] = pid
	out["color"] = color_of(pid)
	return out


## 给一个网格实例上漆。返回实际替换了几个 surface。
static func apply(mi: MeshInstance3D, spec: Dictionary) -> int:
	if mi == null or mi.mesh == null or spec.is_empty():
		return 0
	# 原色：不动材质（素材什么颜色就是什么颜色）
	if str(spec.get("paint_id", "original")) == "original":
		return 0
	var patterns: Array = spec.get("materials", [])
	if patterns.is_empty():
		return 0
	var color: Color = spec.get("color", Color(1, 1, 1))
	var factor := _factor(color, spec.get("base", Color(1, 1, 1)))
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
		if dup.albedo_texture == null:
			# 纯色漆面（RS6 的 Carpaint）：颜色就在 albedo_color 里，直接写
			dup.albedo_color = color
		else:
			# 带贴图的漆面：按基色归一化后再乘目标色
			dup.albedo_color = factor
		mi.set_surface_override_material(s, dup)
		hit += 1
	return hit


## 这台车「原色」到底是什么颜色：色板上那个「原色」小方块要显示它。
##
## 有贴图的漆面 → 漆面基色；纯色漆面 → 材质自己的 albedo_color。
static func native_color(model: CarModel, spec: Dictionary) -> Color:
	var patterns: Array = spec.get("materials", [])
	if model == null or patterns.is_empty():
		return Color(1, 1, 1)
	for part: Dictionary in model.body_parts:
		var mesh: Mesh = part["mesh"]
		for s in mesh.get_surface_count():
			var mat := mesh.surface_get_material(s)
			if mat == null or not _matches(mat.resource_name, patterns):
				continue
			var bm := mat as BaseMaterial3D
			if bm == null:
				continue
			if bm.albedo_texture == null:
				return bm.albedo_color
			return spec.get("base", Color(1, 1, 1))
	return Color(1, 1, 1)


## 这个材质名是不是这台车的漆面。
##
## 公开出来给门禁用：判定「哪些 surface 应该是漆色」得跟 CarPaint 自己
## 用同一套匹配，不然规则一改门禁就跟不上了（门禁会拿旧规则去套新实现）。
static func is_paint_material(mat_name: String, spec: Dictionary) -> bool:
	if spec.is_empty():
		return false
	return _matches(mat_name, spec.get("materials", []))


## 目标色 ÷ 漆面基色 = 要挂在 albedo_color 上的因子。
##
## 全程在线性空间：着色器里贴图和 albedo_color 都是 sRGB→线性之后才相乘的。
## 因子可以大于 1（红底车染蓝就是这样），linear_to_srgb() 对大于 1 的值
## 也是照常外推的。
static func _factor(target: Color, base: Color) -> Color:
	var t := target.srgb_to_linear()
	var b := base.srgb_to_linear()
	var f := Vector3(
		t.r / maxf(b.r, 0.01),
		t.g / maxf(b.g, 0.01),
		t.b / maxf(b.b, 0.01))
	return Color(f.x, f.y, f.z).linear_to_srgb()


## 材质名匹配：**全等**（大小写不敏感）。
##
## 不用「包含」是故意的：E30 的漆面摊在一堆 Body.XXX / Plane.XXX 上，
## 用「包含」会把 Body.013（黑色塑料件）也染上。
static func _matches(mat_name: String, patterns: Array) -> bool:
	if mat_name.is_empty():
		return false
	var n := mat_name.to_lower()
	for p in patterns:
		if n == str(p).to_lower():
			return true
	return false
