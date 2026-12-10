extends RefCounted
## 门禁用例表：所有要「真的建一张图」的脚本共用这一份。
##
## 为什么要有它：赛道生成器的参数从「种子 + 半径」变成了「地图配置字典」
## （盆地 / 长度 / 布局 / 跳板 / 分叉），十几个门禁和诊断脚本都要跟着改。
## 散着写的话，改一次地图参数要改十几处，漏一处就是「门禁跑的不是玩家玩的图」。
##
## 用法：
##   const Cases := preload("res://tools/gate_cases.gd")
##   var c: Dictionary = Cases.all()[i]
##   var path := TrackPath.generate(c["spec"])
##   var world := Cases.build_world(c, lib)["world"]
##
## 为什么不用 class_name：preload 不依赖全局类缓存，CI 上不用为它多跑一次 --import。
##
## test_track.gd 有自己更宽的一份用例表：它只量几何、不建世界，
## 所以扫得起「盆地 × 长度」的组合，比这里便宜一个数量级。

## 额外的随机组合：复用四张图的几何参数，只换种子。
## 旧门禁的做法是「10 个种子 × 固定半径」；现在几何参数跟着地图走，
## 换种子就是换一条完全不同的赛道（腿的摆法 / 发卡弯位置 / 跳板位置全变）。
const EXTRA_SEEDS := {
	"desert": [11111, 22222, 33333],
	"canyon": [44444, 55555],
	"snow": [66666, 77777],
	"forest": [88888],
}


## 把一张地图配置展开成门禁要用的全部参数
##
## m 是地图文件里的一张图（见 MapDef），不是字典 ——
## 门禁读的就是玩家玩的那份配置，不另抄一份。
static func _expand(m: MapDef, tag: String, is_menu: bool) -> Dictionary:
	return {
		"tag": tag,
		"menu": is_menu,
		"seed": m.random_seed,
		"spec": m.spec(),
		"basin": m.basin,
		"world_size": m.world_size,
		"closed": m.layout == "loop",
		"laps": m.laps,
		"theme": str(m.theme),
		"scenery": m.scenery_res(),
		# 围栏风格：门禁要按地图文件实际配的那一种摆护栏，
		# 不能自己挑一种默认的 —— 那测的就不是玩家玩的图了。
		"fence_style": str(m.fence_style),
	}


## 菜单里的四张图
static func menu_cases() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for m: MapDef in MapLibrary.all():
		out.append(_expand(m, str(m.id), true))
	return out


## 菜单里某张图展开后的用例（找不到返回空字典）
static func menu_case(id: String) -> Dictionary:
	for c: Dictionary in menu_cases():
		if str(c["tag"]) == id:
			return c
	return {}


## 全部用例：4 张菜单图 + 8 张换种子的图 = 12 张
static func all() -> Array[Dictionary]:
	var out: Array[Dictionary] = menu_cases()
	for m: MapDef in MapLibrary.all():
		var id := str(m.id)
		for s: int in EXTRA_SEEDS.get(id, []):
			var mm := _map_with_seed(m, s)
			out.append(_expand(mm, "%s#%d" % [id, s], false))
	return out


## 同一张地图换个种子（几何参数不动，只有赛道长得不一样）
static func _map_with_seed(m: MapDef, seed_value: int) -> MapDef:
	var out := MapDef.new()
	out.order = m.order
	out.id = m.id
	out.name_key = m.name_key
	out.desc_key = m.desc_key
	out.enabled = m.enabled
	out.theme = m.theme
	out.random_seed = seed_value
	out.world_size = m.world_size
	out.basin = m.basin
	out.length = m.length
	out.layout = m.layout
	out.style = m.style
	out.laps = m.laps
	out.jumps = m.jumps
	out.forks = m.forks
	out.max_grade = m.max_grade
	out.elevation_waves = m.elevation_waves.duplicate()
	out.scenery = m.scenery_res()
	return out


## AI 门禁的用例：每种几何各取 2 张（菜单图 + 1 张换种子的），共 8 张，
## 一半走主线、一半走全部分叉 —— 两条路都要有车跑过。
## （AI 跑一整圈要一两分钟，12 张图跑不完；test_spawn
##   这类只跑几秒的脚本用 all() 的 12 张。）
static func ai_cases() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var i := 0
	for m: MapDef in MapLibrary.all():
		var id := str(m.id)
		var a := _expand(m, id, true)
		a["take_all"] = i % 2 == 0
		out.append(a)
		i += 1
		var seeds: Array = EXTRA_SEEDS.get(id, [])
		if seeds.is_empty():
			continue
		var mm := _map_with_seed(m, int(seeds[0]))
		var b := _expand(mm, "%s#%d" % [id, int(seeds[0])], false)
		b["take_all"] = i % 2 == 0
		out.append(b)
		i += 1
	return out


## 由赛道参数（不含地图字段）推出一张完整的用例：
## 世界边长 = 2 ×（盆地 + 55.5 m）—— 和菜单里那套图的比例一致（盆地 175 → 世界 460）。
## 用来扫「盆地 × 长度」这种菜单里没有的组合。
static func from_spec(spec: Dictionary, tag: String) -> Dictionary:
	var basin := float(spec["basin"])
	var m := MapDef.new()
	m.random_seed = int(spec.get("seed", 20260901))
	m.layout = str(spec.get("layout", "loop"))
	m.style = str(spec.get("style", "serpentine"))
	m.basin = basin
	m.length = float(spec["length"])
	m.jumps = int(spec.get("jumps", 2))
	m.forks = int(spec.get("forks", 2))
	m.world_size = 2.0 * ceilf(basin + 18.0 + 45.0 * 0.5 + 15.0)
	m.laps = 1 if m.layout == "sprint" else 3
	m.scenery = MapScenery.new()
	return _expand(m, tag, false)


## 按用例建赛道（不含世界）：返回 TrackPath
static func build_path(c: Dictionary) -> TrackPath:
	return TrackPath.generate(c["spec"])


## 按用例建赛道 + 地形（要真跑物理的门禁用）：返回 {field, path, world}
##
## 碰撞体是**手搓的 HeightMapShape3D**，不是 Terrain3D 的：
##   门禁测的是物理（车怎么跑、会不会陷进地里、AI 会不会撞），
##   跟用哪个渲染引擎没关系。手搓高度场是 float32，Terrain3D 内部是 16 bit 定点
##   （量化步长不到 1 mm），两者行为一致但门禁不引入渲染依赖 —— 无头跑得更快。
static func build_world(c: Dictionary, lib: MaterialLib) -> Dictionary:
	var path := TrackPath.generate(c["spec"])
	# 地形参数要跟玩家实际玩的那张一样：景色参数来自地图文件，
	# 起伏幅度来自群系。之前这里把群系的「terrain」字典当成景色参数传进去了 ——
	# 地形比地图文件里的那份矮一截，AI 门禁跑的根本不是玩家看到的地形。
	var field := TerrainField.new(int(c["seed"]), path, float(c["world_size"]),
		c["scenery"], Biome.terrain_of(str(c.get("theme", Biome.DESERT))))
	var hf := WorldGen.build_heightfield(field, path, float(c["world_size"]))
	var shape := HeightMapShape3D.new()
	shape.map_width = hf["res"]
	shape.map_depth = hf["res"]
	shape.map_data = hf["heights"]
	var world := {
		"shape": shape,
		"heights": hf["heights"],
		"res": hf["res"],
		"world_size": hf["world_size"],
		"half": hf["half"],
	}
	return {"field": field, "path": path, "world": world}


## 用例要走哪些分叉：take_all = true 时全走
static func take_of(c: Dictionary, path: TrackPath) -> Dictionary:
	var take := {}
	if bool(c.get("take_all", false)):
		for b in path.branches.size():
			take[b] = true
	return take
