class_name CarModel
extends RefCounted
## 载入 Quaternius 车模 FBX，拆成「车身 + 4 个轮子」，并换算到游戏坐标系。
##
## 模型格式（7 台车结构完全一致）：
##   <Name>                  车身网格，6~8 个 surface（车漆 / 车窗 / 轮胎 / 轮毂 / 大灯 / 尾灯）
##   <Name>_FrontLeftWheel   前左轮，单个轮子
##   <Name>_FrontRightWheel  前右轮，单个轮子
##   <Name>_BackWheels       **两个后轮合在一个网格里**，必须拆开才能单独转 / 单独转向
##
## 坐标系换算（模型原生 vs 游戏）：
##   模型   Z-up、车头朝 +Z、地面在 y≈0
##   游戏   Y-up、车头朝 -Z、地面在 y=0（车头朝 -Z 是 RallyCar 的约定）
## FBX 节点自带 -90°X / -180°Y 的旋转，已经把 Z-up 转成 Y-up 了，
## 所以这里只需要在**根空间**再补一个 180° 的 Y 翻转把车头掰到 -Z。
##
## ⚠️ 变换的合成顺序必须是 flip * node_transform，不能写成 node_transform * flip：
##   后者会把翻转作用在节点的局部空间里，等于多翻一次，车身会整个躺到地底下。
##
## 为什么轮心/半径要从几何算而不是从节点变换算：
##   NormalCar2 的 FrontRightWheel 节点本地位置是错的（跟 BackWheels 一样），
##   但网格几何本身是对的。信几何不信变换。
##
## 拆轮子用「连通块 + 轮子本体」两段式：
##   轮子网格里轮胎是一个连通块（396 面），轮毂是十几个互不相连的辐条碎片。
##   所以：先按连通性分块 → 挑出「扁盘状且半径最大」的块当轮子本体
##   → 其余碎片按 y-z 投影包含关系 + x 距离归给最近的那个轮子。
##   直接按包围盒相交归并不行：轮毂碎片是零厚度的，正好贴在轮胎外侧面上，
##   包围盒只共面不重叠，会被漏掉，拆出 40 多个碎片。

## 车头翻转：+Z → -Z（作用在根空间）
const FLIP := PI

## 车模坐标系约定。
##
## 两种来源的模型坐标系不一样，不能一视同仁：
##
##   FBX  —— 旧的 Quaternius 车包（assets/cars/）。模型原生 Z-up、车头 +Z；
##           FBX 节点自带 -90°X / -180°Y 的旋转，Godot 导入后是 Y-up、车头 +Z，
##           所以还要在根空间补一个 180° 的 Y 翻转（见 FLIP）。
##
##   GAME —— 本项目自己用 Blender 导出的 glb（assets/vehicles/：越野皮卡 /
##           补给厢式车）。导出时就把车头摆在 -Z、地面摆在 y=0，
##           Godot 导入后已经是游戏约定，一个字都不用改。
##           **翻了就反了**（车头朝 +Z，AI 会倒着开）。
##
##           导出时按游戏约定摆好，轮心也能直接取节点变换
##           （FBX 的节点位置带着 Z-up 旋转，不可靠）。
enum Convention {
	FBX,
	GAME,
}

## 约定 → 枚举。给配置文件（GameMenu.CARS）用的字符串形式。
static func convention_from_name(name: String) -> int:
	return Convention.GAME if name.to_lower() == "game" else Convention.FBX

## 所有车归一后的车长（米）。
##
## 为什么按**车长**归一而不是按轴距或轮半径：
##   整个世界（路肩标柱的位置、围栏的间距、AI 的走线、道具的间距）都是按
##   原来那台 3.90 m 的方块车调的。车模原生长 4.2~4.7 m，直接放进去的话：
##     · AI 的走线更飘（实测横向偏移从 3.6 m 涨到 4.4 m）
##     · 车尾会扫到离中线 4.6 m 的路肩标柱，撞上就急减速，
##       三台 AI 挤成一团被「前车限速」压到 4~7 m/s 爬行（圈数从 5.5 掉到 3.9）
##   按车长归一到 3.90 m，尺寸跟旧车一致，上面这些全部回到原来的状态。
const TARGET_LENGTH := 3.90
## 缓存：同一份模型只拆一次（拆网格不便宜，主菜单预览 + 4 台车会重复用到）
static var _cache: Dictionary = {}
## 静态网格缓存（路障道具用）：同一份车模只烘一次
static var _static_cache: Dictionary = {}


## 单个轮子的规格
class WheelSpec:
	var center: Vector3 = Vector3.ZERO   ## 轮心（游戏坐标，地面 y=0）
	var radius: float = 0.0               ## 轮胎半径（米）
	var width: float = 0.0                ## 轮胎宽度（米）
	var mesh: ArrayMesh = null            ## 已居中的单轮网格（轴向 X，轮心在原点）
	var front: bool = false               ## 前轮？
	var left: bool = false                ## 左轮？（车头朝 -Z 时左侧是 -X）


var body_mesh: ArrayMesh = null         ## 车身网格（已烘焙到游戏坐标，节点在原点）
var body_aabb: AABB = AABB()            ## 车身包围盒（游戏坐标）
var wheels: Array = []                  ## Array[WheelSpec]，4 个
var source := ""                        ## 来源文件（写进 README 的致谢用）


## 生成一个「只用来显示」的整车节点：车身 + 四个轮子，没有物理。
##
## 选车页的预览要用它 —— 预览不需要 VehicleBody3D、悬挂、扬尘粒子那些，
## 建一套完整的物理车去预览纯属浪费（而且物理车一进场景就开始掉重力）。
func build_display_node() -> Node3D:
	var root := Node3D.new()
	root.name = "CarDisplay"
	if body_mesh != null:
		var body := MeshInstance3D.new()
		body.name = "Body"
		body.mesh = body_mesh
		root.add_child(body)
	for w in wheels:
		var spec := w as WheelSpec
		if spec.mesh == null:
			continue
		var mi := MeshInstance3D.new()
		mi.name = "Wheel"
		mi.mesh = spec.mesh
		mi.position = spec.center
		root.add_child(mi)
	return root


## 取一份车模（带缓存）。path 指向 FBX 或 glb。
## convention 决定要不要做 180° 翻转（见 Convention）。
static func get_model(path: String, convention: int = Convention.FBX) -> CarModel:
	var key := "%s|%d" % [path, convention]
	if _cache.has(key):
		return _cache[key]
	var m := CarModel.new()
	m._load(path, convention)
	_cache[key] = m
	return m


func _load(path: String, convention: int) -> void:
	var packed := load(path) as PackedScene
	if packed == null:
		push_error("车模载入失败：%s" % path)
		return
	var inst := packed.instantiate()
	source = path

	# 收齐所有网格节点及其相对模型根的变换
	var bodies: Array = []
	var wheel_src: Array = []
	_collect(inst, Transform3D.IDENTITY, bodies, wheel_src)
	inst.free()

	# GAME 约定的模型已经是 Y-up / 车头 -Z，不翻
	var flip := Transform3D.IDENTITY
	if convention == Convention.FBX:
		flip = Transform3D(Basis(Vector3.UP, FLIP), Vector3.ZERO)

	# 车身：所有非轮子部件合成一块
	var body_entries: Array = []
	for b in bodies:
		body_entries.append({"mesh": b["mesh"], "xform": flip * b["xform"]})
	var combined := _combine(body_entries)
	if combined.get_surface_count() > 0:
		body_mesh = combined
		body_aabb = _mesh_aabb(combined)

	# 轮子：拆成单个轮子
	#
	# 两条路子，取哪条取决于模型来源：
	#   GAME 约定的新车模 —— 轮心直接取节点变换（Blender 里轮子网格建在原点、
	#     位置摆在节点上，导出的 glb 原样保留）。
	#   FBX 旧车模 —— 节点变换不可信（NormalCar2 的前右轮节点位置就是错的），
	#     只能从几何里算。这条路要按连通性拆碎片，见 _wheels_from_geometry。
	#
	# ⚠️ 只对 GAME 约定的车模用节点变换：FBX 的节点位置带着 Z-up 的旋转，
	# 还没做根空间的 180° 翻转，拿来当轮心是错的。
	var wheel_specs: Array = []
	if convention == Convention.GAME:
		wheel_specs = _wheels_from_nodes(wheel_src)
	if wheel_specs.is_empty():
		wheel_specs = _wheels_from_geometry(wheel_src, flip)
	wheels.append_array(wheel_specs)

	# 归一尺寸：把所有车缩放到统一车长（见 TARGET_LENGTH 的说明）
	if body_aabb.size.z > 0.01:
		_apply_scale(TARGET_LENGTH / body_aabb.size.z)

	# 归一地面：让最低的轮子接地点落在 y=0（模型自身的地面高度有零几厘米误差）
	if not wheels.is_empty():
		var lowest := INF
		for s in wheels:
			lowest = minf(lowest, s.center.y - s.radius)
		var dy := -lowest
		if absf(dy) > 0.0001:
			_shift(Vector3(0, dy, 0))

	# 车身材质：车漆 / 玻璃 / 橡胶 / 轮毂 / 灯罩各一套物理参数
	var paint_meshes: Array = []
	if body_mesh != null:
		paint_meshes.append(body_mesh)
	for w: WheelSpec in wheels:
		if w.mesh != null:
			paint_meshes.append(w.mesh)
	_apply_car_paint(paint_meshes)

	# 大灯 / 尾灯发光（车模的灯材质只有反照率，没有自发光）
	if body_mesh != null:
		_make_lights_glow(body_mesh)


## 让大灯 / 尾灯材质带自发光。
## 车模的灯是普通的不发光表面（Headlights / TailLights / WhiteLights / BlueLights），
## 复制一份材质开自发光，别直接改导入的资源 —— 那是所有车共用的。
static func _make_lights_glow(mesh: ArrayMesh) -> void:
	for s in mesh.get_surface_count():
		var mat := mesh.surface_get_material(s)
		if mat == null or not mat is StandardMaterial3D:
			continue
		if not mat.resource_name.to_lower().contains("light"):
			continue
		var sm := (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
		sm.emission_enabled = true
		sm.emission = sm.albedo_color
		sm.emission_energy_multiplier = 1.6
		mesh.surface_set_material(s, sm)


## 等比缩放整车（车身网格 + 轮心 + 轮半径）
func _apply_scale(s: float) -> void:
	for w in wheels:
		w.center *= s
		w.radius *= s
		w.width *= s
		w.mesh = _bake(w.mesh, Transform3D(Basis.from_scale(Vector3(s, s, s)), Vector3.ZERO))
	body_mesh = _bake(body_mesh, Transform3D(Basis.from_scale(Vector3(s, s, s)), Vector3.ZERO))
	body_aabb = _mesh_aabb(body_mesh)


## 整体上移/平移，让轮子接地点贴地
func _shift(delta: Vector3) -> void:
	for s in wheels:
		s.center += delta
	body_mesh = _bake(body_mesh, Transform3D(Basis.IDENTITY, delta))
	body_aabb = _mesh_aabb(body_mesh)


# ---------------------------------------------------------------- 收集 / 烘焙

static func _collect(node: Node, xform: Transform3D, bodies: Array, wheels: Array) -> void:
	var world: Transform3D = xform * node.transform
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			return
		var entry := {"mesh": mi.mesh, "xform": world, "name": str(node.name)}
		if str(node.name).to_lower().contains("wheel"):
			wheels.append(entry)
		else:
			bodies.append(entry)
		return
	for c in node.get_children():
		_collect(c, world, bodies, wheels)


## 把变换烘进网格顶点，输出一个可以直接当静态模型用的 ArrayMesh
static func _bake(mesh: Mesh, xform: Transform3D) -> ArrayMesh:
	var out := ArrayMesh.new()
	if mesh == null:
		return out
	var nm := xform.basis.orthonormalized().inverse().transposed()
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var verts := _arr3(arrays, Mesh.ARRAY_VERTEX)
		if verts.is_empty():
			continue
		var norms := _arr3(arrays, Mesh.ARRAY_NORMAL)
		var uvs := _arr2(arrays, Mesh.ARRAY_TEX_UV)
		var idx := _arri(arrays, Mesh.ARRAY_INDEX)
		if idx.is_empty():
			idx = PackedInt32Array()
			idx.resize(verts.size())
			for i in verts.size():
				idx[i] = i
		var nv := PackedVector3Array()
		nv.resize(verts.size())
		for i in verts.size():
			nv[i] = xform * verts[i]
		var nn := PackedVector3Array()
		if not norms.is_empty():
			nn.resize(norms.size())
			for i in norms.size():
				nn[i] = (nm * norms[i]).normalized()
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = nv
		if not nn.is_empty():
			arr[Mesh.ARRAY_NORMAL] = nn
		if not uvs.is_empty():
			arr[Mesh.ARRAY_TEX_UV] = uvs
		arr[Mesh.ARRAY_INDEX] = idx
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		out.surface_set_material(out.get_surface_count() - 1, mesh.surface_get_material(s))
	return out


## 把若干零件合成一个 ArrayMesh（每个材质一个 surface）。
##
## 为什么要合而不是「只取第一个」：
##   旧车模是 FBX，一个车模只有一个车身节点（轮子是另外的节点），取第一个就够；
##   新的 glb 车模（assets/vehicles/，自己用 Blender 导出的）是由十几个零件组成的
##   —— 车身 / 驾驶舱 / 保险杠 / 防滚架 / 车灯 / 玻璃 …… 只取第一个会丢掉大半辆车，
##   剩下的车灯会变成悬空的小方块。
##
## entries: [{"mesh": Mesh, "xform": Transform3D}, ...]
static func _combine(entries: Array) -> ArrayMesh:
	# 先按材质分桶：同材质的零件合到一个 surface 里，
	# 这样 MultiMesh / 碰撞盒看到的网格跟原来一样是「一块车」。
	var by_mat := {}
	var order: Array = []
	for e: Dictionary in entries:
		var baked := _bake(e["mesh"], e["xform"])
		for s in baked.get_surface_count():
			var arrays := baked.surface_get_arrays(s)
			if _arr3(arrays, Mesh.ARRAY_VERTEX).is_empty():
				continue
			var mat := baked.surface_get_material(s)
			var key: int = mat.get_instance_id() if mat != null else -1
			if not by_mat.has(key):
				by_mat[key] = {"mat": mat, "arrays": []}
				order.append(key)
			by_mat[key]["arrays"].append({"arrays": arrays})
	var out := ArrayMesh.new()
	for key: int in order:
		var merged := _merge_arrays(by_mat[key]["arrays"])
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, merged)
		out.surface_set_material(out.get_surface_count() - 1, by_mat[key]["mat"])
	return out


## 把一份车模（车身 + 轮子）烘成**一整块静态网格**，给路障道具用。
##
## 道具不需要 VehicleBody3D / 悬挂 / 扬尘：摆在那儿让人撞就行。
## 用 CarFactory 造一台完整的车来当路障太重（挂 4 个 VehicleWheel3D + 粒子），
## 而且道具是 MultiMesh 批量撒的，一辆车一棵树代价太大。
##
## yaw: 绕 Y 轴的额外旋转（弧度），烘进网格里。
##   道具的摆放基向量把局部 +Z 对齐赛道切线，而车头是局部 -Z，
##   所以想让车头顺着赛道方向走，要转 180°（PI）。
##
## ⚠️ 默认按 GAME 约定处理（glb 车模，Y-up、车头 -Z、地面 y=0）。
## 传 FBX 车模的话要显式传 Convention.FBX，否则车头会朝着反方向。
static func load_static_mesh(path: String, convention: int = Convention.GAME, yaw: float = 0.0) -> ArrayMesh:
	# 缓存键要带上朝向：同一份车模转了 180° 就是另一个网格
	var key := "%s|%d|%.3f" % [path, convention, yaw]
	if _static_cache.has(key):
		return _static_cache[key]
	var packed := load(path) as PackedScene
	if packed == null:
		push_error("车模载入失败：%s" % path)
		return null
	var inst := packed.instantiate()
	var bodies: Array = []
	var wheel_src: Array = []
	_collect(inst, Transform3D.IDENTITY, bodies, wheel_src)
	inst.free()
	var flip := Transform3D.IDENTITY
	if convention == Convention.FBX:
		flip = Transform3D(Basis(Vector3.UP, FLIP), Vector3.ZERO)
	var spin := Transform3D(Basis(Vector3.UP, yaw), Vector3.ZERO)
	var entries: Array = []
	for b in bodies:
		entries.append({"mesh": b["mesh"], "xform": flip * spin * b["xform"]})
	for w in wheel_src:
		entries.append({"mesh": w["mesh"], "xform": flip * spin * w["xform"]})
	var mesh := _combine(entries)
	_static_cache[key] = mesh
	return mesh


# ---------------------------------------------------------------- 拆轮子

## 从节点变换取轮子（GAME 约定的新车模走这条）。
##
## 为什么这条路更准：Blender 里轮子网格是**建在原点**的，位置摆在节点上，
## 导出的 glb 原样保留 —— 节点原点就是轮心，一个数都不用猜。
##
## 旧 FBX 车模不能走这条路：NormalCar2 的 FrontRightWheel 节点位置是错的
## （跟 BackWheels 一样），几何本身才是对的。
##
## 前置检查：轮子网格必须以节点为圆心（几何被烘进车身网格的车模不满足），
## 不满足就返回空数组，让调用方退回几何推断。
static func _wheels_from_nodes(wheel_src: Array) -> Array:
	var out: Array = []
	for w in wheel_src:
		var mesh: Mesh = w["mesh"]
		if mesh == null:
			continue
		var aabb := _mesh_aabb(mesh)
		if aabb.size.y <= 0.0 or aabb.size.z <= 0.0:
			return []
		var radius := maxf(aabb.size.y, aabb.size.z) * 0.5
		var off := aabb.get_center()
		# 网格中心离原点太远 → 说明几何不是绕节点摆的，这条路不适用
		if off.length() > radius * 0.25:
			return []
		var spec := WheelSpec.new()
		var xf: Transform3D = w["xform"]
		spec.center = xf.origin
		spec.radius = radius
		spec.width = aabb.size.x
		# 轮子网格要**以轮心为原点**：挂到 VehicleWheel3D 上才不会偏出去半个轮距
		spec.mesh = _bake(mesh, Transform3D(Basis.IDENTITY, -off))
		spec.front = spec.center.z < 0.0    ## 车头 -Z → 前轮 z 为负
		spec.left = spec.center.x < 0.0      ## 车头 -Z → 左侧 -X
		out.append(spec)
	return out


## 从几何里推轮心（旧 FBX 车模走这条）。
##
## 轮子网格里轮胎是一个连通块，轮毂是十几个互不相连的辐条碎片。
## 所以：先按连通性分块 → 挑出「扁盘状且半径最大」的块当轮子本体
## → 其余碎片按 y-z 投影包含关系 + x 距离归给最近的那个轮子。
## 直接按包围盒相交归并不行：轮毂碎片是零厚度的，正好贴在轮胎外侧面上，
## 包围盒只共面不重叠，会被漏掉，拆出 40 多个碎片。
static func _wheels_from_geometry(wheel_src: Array, flip: Transform3D) -> Array:
	var blobs: Array = []
	for w in wheel_src:
		var xf: Transform3D = flip * w["xform"]
		var baked := _bake(w["mesh"], xf)
		for blob in _connected_blobs(baked):
			blobs.append(blob)
	var out: Array = []
	for wheel in _group_wheels(blobs):
		var spec := WheelSpec.new()
		var center: Vector3 = wheel["aabb"].get_center()
		spec.center = center
		spec.radius = maxf(wheel["aabb"].size.y, wheel["aabb"].size.z) * 0.5
		spec.width = wheel["aabb"].size.x
		# 轮子网格要**以轮心为原点**：后轮那两个轮子的几何在 FBX 里是绕
		# BackWheels 节点原点摆的（节点在两轮中点），不重新居中的话
		# 挂到 VehicleWheel3D 上会整体偏出去半个轮距。
		spec.mesh = _bake(wheel["mesh"], Transform3D(Basis.IDENTITY, -center))
		spec.front = center.z < 0.0     ## 车头 -Z → 前轮 z 为负
		spec.left = center.x < 0.0       ## 车头 -Z → 左侧 -X
		out.append(spec)
	return out

## 按三角形连通性把一个 mesh 拆成碎片（跨 surface 不合并）。
## 返回 [{surface: int, arrays: Array, aabb: AABB, material: Material}]
static func _connected_blobs(mesh: Mesh) -> Array:
	var blobs: Array = []
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		var verts := _arr3(arrays, Mesh.ARRAY_VERTEX)
		if verts.is_empty():
			continue
		var norms := _arr3(arrays, Mesh.ARRAY_NORMAL)
		var uvs := _arr2(arrays, Mesh.ARRAY_TEX_UV)
		var idx := _arri(arrays, Mesh.ARRAY_INDEX)
		if idx.is_empty():
			idx = PackedInt32Array()
			idx.resize(verts.size())
			for i in verts.size():
				idx[i] = i
		var parent := PackedInt32Array()
		parent.resize(verts.size())
		for i in verts.size():
			parent[i] = i
		for t in range(0, idx.size(), 3):
			_union(parent, idx[t], idx[t + 1])
			_union(parent, idx[t], idx[t + 2])
		# 按根分桶
		var groups := {}
		for t in range(0, idx.size(), 3):
			var r := _find(parent, idx[t])
			if not groups.has(r):
				groups[r] = []
			groups[r].append_array([idx[t], idx[t + 1], idx[t + 2]])
		for r: int in groups:
			var tris: PackedInt32Array = PackedInt32Array(groups[r])
			var used := {}
			for v in tris:
				used[v] = true
			var vlist: Array = used.keys()
			vlist.sort()
			var remap := {}
			var nv := PackedVector3Array()
			var nn := PackedVector3Array()
			var nuv := PackedVector2Array()
			for v: int in vlist:
				remap[v] = nv.size()
				nv.append(verts[v])
				if not norms.is_empty():
					nn.append(norms[v])
				if not uvs.is_empty():
					nuv.append(uvs[v])
			var ni := PackedInt32Array()
			ni.resize(tris.size())
			for i in tris.size():
				ni[i] = remap[tris[i]]
			var arr := []
			arr.resize(Mesh.ARRAY_MAX)
			arr[Mesh.ARRAY_VERTEX] = nv
			if not nn.is_empty():
				arr[Mesh.ARRAY_NORMAL] = nn
			if not nuv.is_empty():
				arr[Mesh.ARRAY_TEX_UV] = nuv
			arr[Mesh.ARRAY_INDEX] = ni
			blobs.append({
				"surface": s, "arrays": arr,
				"aabb": _arrays_aabb(arr),
				"material": mesh.surface_get_material(s),
			})
	return blobs


## 把碎片归成「轮子」。
##
## 第一步：挑轮子本体 —— 扁盘状（x 方向薄、y-z 近似圆）且半径最大。
## 第二步：其余碎片（轮毂辐条等）按 y-z 投影落在某个本体的圆盘内、且 x 距离很近来归属。
## 返回 [{mesh: ArrayMesh, aabb: AABB}]
static func _group_wheels(blobs: Array) -> Array:
	if blobs.is_empty():
		return []
	# --- 第一步：轮子本体 ---
	var max_r := 0.0
	for b in blobs:
		var a: AABB = b["aabb"]
		if _is_disc(a):
			max_r = maxf(max_r, maxf(a.size.y, a.size.z) * 0.5)
	var hubs: Array = []
	for b in blobs:
		var a: AABB = b["aabb"]
		if _is_disc(a) and maxf(a.size.y, a.size.z) * 0.5 >= max_r * 0.9:
			hubs.append(b)
	if hubs.is_empty():
		# 没有明显的盘（比如网格被压成了别的形状）：整块当一个轮子，别瞎拆
		hubs = [blobs[0]]

	# --- 第二步：碎片归属 ---
	var members: Array = []
	for h in hubs:
		members.append([h])
	for b in blobs:
		if hubs.has(b):
			continue
		var best := -1
		var best_d := INF
		for i in hubs.size():
			var ha: AABB = hubs[i]["aabb"]
			var ba: AABB = b["aabb"]
			if _overlap_yz(ha, ba) and _x_within(ba, ha, 0.04):
				best = i
				break
			var d := ha.get_center().distance_squared_to(ba.get_center())
			if d < best_d:
				best_d = d
				best = i
		if best >= 0:
			members[best].append(b)

	# --- 拼装 ---
	var out: Array = []
	for m in members:
		out.append(_build_mesh(m))
	return out


## 把一组碎片拼成一个 ArrayMesh（保留各自的 surface 与材质）
static func _build_mesh(members: Array) -> Dictionary:
	var by_surface := {}
	for b in members:
		var s: int = b["surface"]
		if not by_surface.has(s):
			by_surface[s] = []
		by_surface[s].append(b)
	var mesh := ArrayMesh.new()
	# 注意：不能用空 AABB() 起头做 merge —— 空 AABB 的原点在 (0,0,0)，
	# merge 会把原点也并进去，包围盒凭空长出一截（轮子半径会算成 0.8 而不是 0.33）。
	var aabb := AABB()
	var started := false
	for s: int in by_surface:
		var first: Dictionary = by_surface[s][0]
		var arr := _merge_arrays(by_surface[s])
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		mesh.surface_set_material(mesh.get_surface_count() - 1, first["material"])
		var sa := _arrays_aabb(arr)
		if not started:
			aabb = sa
			started = true
		else:
			aabb = aabb.merge(sa)
	return {"mesh": mesh, "aabb": aabb}


## 合并同 surface 的多份 arrays（顶点接在后面，索引要偏移）
##
## ⚠️ 法线 / UV 必须**每一份都有**，而且条数跟顶点一样多，否则整个属性丢掉。
##
## 为什么这么严：只要有一份缺，合出来的数组长度就跟顶点数对不上，
## Godot 会把这块 surface 判为无效 —— 车的零件就凭空消失了，而且只在日志里
## 留一行不显眼的报错。
##
## 这个坑真的踩得到：自己用 Blender 导出的 glb 里混着两类零件 ——
## prism / quad（bmesh 建的，没 UV 也没法线）和 box / cylinder
## （primitive 建的，有 UV）。车漆那一组正好把两者混在一起。
static func _merge_arrays(list: Array) -> Array:
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	var has_n := true
	var has_uv := true
	var kept_n := PackedVector3Array()
	var kept_uv := PackedVector2Array()
	for e in list:
		var a: Array = e["arrays"]
		var off := verts.size()
		var vs := _arr3(a, Mesh.ARRAY_VERTEX)
		verts.append_array(vs)
		var ns := _arr3(a, Mesh.ARRAY_NORMAL)
		if ns.size() == vs.size():
			kept_n.append_array(ns)
		else:
			has_n = false
		var us := _arr2(a, Mesh.ARRAY_TEX_UV)
		if us.size() == vs.size():
			kept_uv.append_array(us)
		else:
			has_uv = false
		for v in _arri(a, Mesh.ARRAY_INDEX):
			idx.append(v + off)
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = verts
	if has_n and kept_n.size() == verts.size():
		out[Mesh.ARRAY_NORMAL] = kept_n
	if has_uv and kept_uv.size() == verts.size():
		out[Mesh.ARRAY_TEX_UV] = kept_uv
	out[Mesh.ARRAY_INDEX] = idx
	return out


## 扁盘状：x 方向薄、y-z 近似圆（轮子 / 轮胎）
static func _is_disc(a: AABB) -> bool:
	var r := maxf(a.size.y, a.size.z)
	if r <= 0.0:
		return false
	if a.size.x > r * 0.6:
		return false
	return absf(a.size.y - a.size.z) <= r * 0.2


## y-z 投影是否相交（忽略 x）
static func _overlap_yz(a: AABB, b: AABB) -> bool:
	return a.position.y < b.position.y + b.size.y and b.position.y < a.position.y + a.size.y \
			and a.position.z < b.position.z + b.size.z and b.position.z < a.position.z + a.size.z


## a 的 x 范围是否落在 b 的 x 范围附近
static func _x_within(a: AABB, b: AABB, eps: float) -> bool:
	return a.position.x >= b.position.x - eps \
			and a.position.x + a.size.x <= b.position.x + b.size.x + eps


# ---------------------------------------------------------------- 基础工具

static func _union(parent: PackedInt32Array, a: int, b: int) -> void:
	var ra := _find(parent, a)
	var rb := _find(parent, b)
	if ra != rb:
		parent[rb] = ra


static func _find(parent: PackedInt32Array, i: int) -> int:
	var r := i
	while parent[r] != r:
		r = parent[r]
	var c := i
	while parent[c] != c:
		var nxt := parent[c]
		parent[c] = r
		c = nxt
	return r


static func _mesh_aabb(mesh: Mesh) -> AABB:
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for s in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s)
		for v in _arr3(arrays, Mesh.ARRAY_VERTEX):
			mn = mn.min(v)
			mx = mx.max(v)
	if mn.x == INF:
		return AABB()
	return AABB(mn, mx - mn)


static func _arrays_aabb(arr: Array) -> AABB:
	var mn := Vector3(INF, INF, INF)
	var mx := Vector3(-INF, -INF, -INF)
	for v in _arr3(arr, Mesh.ARRAY_VERTEX):
		mn = mn.min(v)
		mx = mx.max(v)
	if mn.x == INF:
		return AABB()
	return AABB(mn, mx - mn)


# surface_get_arrays 里没 UV / 法线时对应槽位是 null，直接 as 转换会报
# "Invalid cast"，所以统一走这三个包装。
static func _arr3(arrays: Array, idx: int) -> PackedVector3Array:
	var v = arrays[idx]
	return v if v != null else PackedVector3Array()


static func _arr2(arrays: Array, idx: int) -> PackedVector2Array:
	var v = arrays[idx]
	return v if v != null else PackedVector2Array()


static func _arri(arrays: Array, idx: int) -> PackedInt32Array:
	var v = arrays[idx]
	return v if v != null else PackedInt32Array()


## 给车模的材质上「车漆」处理。
##
## 导进来的车模材质**粗糙度全是 1.0** —— 车漆、玻璃、橡胶、灯罩全都一个样，
## 整台车像塑料玩具。这一步按材质名分类，各给一套物理参数。
##
## ⚠️ 车模**没有 UV**（颜色全靠顶点色，Quaternius 的模型就是纯顶点色的），
## 所以贴不了法线图 / 粗糙度图，能做的只有「整片同一个物理参数」这一层。
## 真正让车漆活过来的是 **clearcoat**（清漆层）：它在基础漫反射之上再叠一层
## 低粗糙度的镜面瓣，SSR 又能把天空和地面反上去 —— 整片车漆立刻从塑料变成漆面。
##
## 材质是**导入的资源，7 台车共用同一批**，所以必须复制一份再改。
## 车身和四个轮子共用同一批材质资源（轮子网格是从车身碎片里切出来的），
## 所以用一份 cache：同一个原材质在所有网格上换成同一份新实例，
## 不然车身改了轮子没改，轮毂和车身会一个亮一个哑。
static func _apply_car_paint(meshes: Array) -> void:
	var cache: Dictionary = {}
	for m: ArrayMesh in meshes:
		if m == null:
			continue
		for s in m.get_surface_count():
			var mat: Material = m.surface_get_material(s)
			if mat == null or not mat is StandardMaterial3D:
				continue
			var sm: StandardMaterial3D
			if cache.has(mat):
				sm = cache[mat]
			else:
				sm = (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
				_configure_car_material(sm)
				cache[mat] = sm
			m.surface_set_material(s, sm)


## 按材质名给一套物理参数。
##
## 名字分两套（两批车模来源不同）：
##   Quaternius FBX —— White / Blue / Yellow（车漆）、Windows、Black、Grey、
##                      Headlights / TailLights / WhiteLights / BlueLights
##   自制 glb        —— Pickup_Paint / Pickup_Glass / Pickup_Tire /
##                      Pickup_Rim / Pickup_Metal / Pickup_Trim / Pickup_Headlight …
static func _configure_car_material(sm: StandardMaterial3D) -> void:
	var n := sm.resource_name.to_lower()
	sm.metallic_specular = 0.5
	if n.contains("light"):
		# 灯罩：玻璃，很光（一会儿还会加自发光）
		sm.roughness = 0.12
		sm.metallic = 0.0
		sm.metallic_specular = 0.8
	elif n.contains("glass") or n.contains("window"):
		# 车窗：深色玻璃。粗糙度压到很低，让它靠环境反射读出「玻璃」，
		# 而不是靠透明度 —— 透明的车窗会露出车壳内部，反而穿帮。
		sm.roughness = 0.06
		sm.metallic = 0.0
		sm.metallic_specular = 0.85
	elif n.contains("tire") or n.contains("black"):
		# 轮胎 + 黑色塑料件：橡胶，全哑光，一点都不反光
		sm.roughness = 0.85
		sm.metallic = 0.0
	elif n.contains("rim"):
		# 轮毂：金属
		sm.roughness = 0.32
		sm.metallic = 0.75
	elif n.contains("metal"):
		# 保险杠 / 防滚架之类的金属件
		sm.roughness = 0.38
		sm.metallic = 0.65
	elif n.contains("trim") or n.contains("grey") or n.contains("gray"):
		# 哑光件：底盘、挡泥板
		sm.roughness = 0.62
		sm.metallic = 0.1
	else:
		# 车漆：基础层中等粗糙（沙漠里跑的车不会是镜面），
		# 上面叠一层清漆 —— clearcoat 是这里最关键的一项。
		sm.roughness = 0.42
		sm.metallic = 0.0
		sm.metallic_specular = 0.6
		sm.clearcoat_enabled = true
		sm.clearcoat = 0.7
		sm.clearcoat_roughness = 0.10
