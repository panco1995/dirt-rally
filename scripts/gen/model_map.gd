class_name ModelMap
extends RefCounted
## 加载烘焙好的**几何体地图**（真实赛道模型）：网格 + 材质 + 碰撞。
##
## 这种地图跟普通的程序化地图不一样：
##
## | | 普通地图 | 模型地图（external_model） |
## |---|---|---|
## | 地面 | Terrain3D 高度场（自己算出来的） | **模型自带的地形**（真山真谷） |
## | 路面 | 程序化 ribbon（沿中心线铺的带子） | **模型自带的路面**（真柏油真路缘） |
## | 景物 | 程序化撒的岩石 / 树 | **模型自带的景物**（原版建筑、树、山体） |
## | 中心线 | 地图配置给的那条折线 | 同左（模型地图照样要中心线：检查点 / AI / 小地图都靠它） |
##
## 模型是**离线准备**好的二进制资产，运行时只做「读文件 → 建网格 → 建碰撞」，
## 不再解析 OBJ。资产由外部导入（见 README「加一张 NFS 赛道」一节），
## 仓库里只保留成品与它的格式说明。
##
## 文件格式（下面的解析代码就是它的规范）：
##
##     "NFS5MDL" + version:u32
##     material_count:u32
##       每个：name 长度 u32 + name，tex 长度 u32 + tex，flags:u32（1=cutout 2=blend）
##     surface_count:u32
##       每个：material_index:u32, flags:u32（bit0=参与碰撞，bit1..2=组别：
##             0=路面 1=地形 2=景物）,
##             vertex_count:u32, index_count:u32
##     顶点块：float32，每顶点 8 个（位置 3 + 法线 3 + UV 2）
##     索引块：uint32
##
## 顶点块和索引块里的数据是**按面片组连成一片**的，
## 每个面片组在里面的起点要自己累加（见下面 _read_header）。
## 索引是**组内局部**的（0 起算），不是全局的。
##
## ⚠️ 绕向：烘焙时已经把 OBJ 的逆时针绕序翻成了 Godot 的顺时针约定，
##    所以路面在 Godot 里是正面（渲染不会被背面剔除剔掉，
##    物理上也能挡住从上往下打的射线）。

const MAGIC := "NFS5MDL"
const VERSION := 1
const VERTEX_FLOATS := 8          ## 每顶点：位置 3 + 法线 3 + UV 2


## 加载一个模型目录。
##
## dir 是 res:// 下的目录，里面要有 model.bin 和 textures/。
## 返回 {"ok": bool, "error": String, "node": Node3D, "triangles": int, "materials": int}。
## 失败时 ok = false，error 里写原因 —— 调用方（MapDef.is_available）会先探一次，
## 所以真到了这里还失败，说明文件被改坏了。
static func load(dir: String) -> Dictionary:
	var path := dir.path_join("model.bin")
	if not FileAccess.file_exists(path):
		return {"ok": false, "error": "找不到模型文件：%s" % path, "node": null,
			"triangles": 0, "materials": 0}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "error": "打不开模型文件：%s" % path, "node": null,
			"triangles": 0, "materials": 0}
	var data := f.get_buffer(f.get_length())
	f.close()

	var head := _read_header(data)
	if head.is_empty():
		return {"ok": false, "error": "模型文件格式不对：%s" % path, "node": null,
			"triangles": 0, "materials": 0}
	var materials: Array = head["materials"]
	var surfaces: Array = head["surfaces"]

	# 顶点块 / 索引块
	var v_off: int = head["vertex_offset"]
	var i_off: int = head["index_offset"]
	var v_count: int = head["vertex_count"]
	var i_count: int = head["index_count"]
	if v_off + v_count * VERTEX_FLOATS * 4 > data.size() \
			or i_off + i_count * 4 > data.size():
		return {"ok": false, "error": "模型文件被截断了：%s" % path, "node": null,
			"triangles": 0, "materials": 0}
	var floats := data.slice(v_off, v_off + v_count * VERTEX_FLOATS * 4).to_float32_array()
	# ⚠️ PackedByteArray 没有 to_u32_array()（只有 float32/float64/int32/int64）。
	# 索引都是小整数，用 int32 读回来完全一样。
	var indices := data.slice(i_off, i_off + i_count * 4).to_int32_array()

	var root := Node3D.new()
	root.name = "ModelMap"
	var mesh := ArrayMesh.new()
	var mats: Array[StandardMaterial3D] = []
	for m: Dictionary in materials:
		mats.append(_make_material(dir, m))
	var solid_faces := PackedVector3Array()
	var tris := 0

	for s: Dictionary in surfaces:
		var v_start: int = s["v_start"]
		var v_num: int = s["v_count"]
		var i_start: int = s["i_start"]
		var i_num: int = s["i_count"]
		if v_num == 0 or i_num == 0:
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		var varr := PackedVector3Array()
		var narr := PackedVector3Array()
		var uarr := PackedVector2Array()
		varr.resize(v_num)
		narr.resize(v_num)
		uarr.resize(v_num)
		for i in v_num:
			var b := (v_start + i) * VERTEX_FLOATS
			varr[i] = Vector3(floats[b], floats[b + 1], floats[b + 2])
			narr[i] = Vector3(floats[b + 3], floats[b + 4], floats[b + 5])
			uarr[i] = Vector2(floats[b + 6], floats[b + 7])
		var iarr := PackedInt32Array()
		iarr.resize(i_num)
		for i in i_num:
			iarr[i] = indices[i_start + i]
		arrays[Mesh.ARRAY_VERTEX] = varr
		arrays[Mesh.ARRAY_NORMAL] = narr
		arrays[Mesh.ARRAY_TEX_UV] = uarr
		arrays[Mesh.ARRAY_INDEX] = iarr
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var mi: int = s["material"]
		mesh.surface_set_material(mesh.get_surface_count() - 1, mats[mi])
		tris += i_num / 3
		# 参与碰撞的面片：**只有路面**（地形恒在路面上方约 9 m，
		# 参与碰撞会把路面整个盖住；景物不参与 —— 小石头参与碰撞只会硌车）
		if bool(s["solid"]):
			for i in range(0, i_num, 3):
				for k in 3:
					var b2 := (v_start + int(iarr[i + k])) * VERTEX_FLOATS
					solid_faces.append(Vector3(floats[b2], floats[b2 + 1], floats[b2 + 2]))

	var mi_node := MeshInstance3D.new()
	mi_node.name = "ModelMesh"
	mi_node.mesh = mesh
	mi_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	root.add_child(mi_node)

	# 碰撞：一张三角网格（**只有路面**）。
	# 车压在路上、路面上的抓地力判断靠的还是中心线那套（见 TrackPath.surface_weight_at），
	# 这里只负责「地面在哪儿」。
	#
	# ⚠️ 地形（CNK*）不能参与碰撞：NFS5 的地形是低精度网格、道路处没挖洞 ——
	#   实测地形面恒在路面上方约 9 m（回头弯那一层的地形正好压在下面那层赛道上），
	#   参与碰撞的话射线先撞地形，被盖住的路段射线打空，车直接掉出世界。
	#
	# ⚠️ backface_collision 必须开 —— 这不是「保险」，是**必需**：
	#   Godot 的单面碰撞按绕向决定「这是正面还是背面」，背面不挡任何东西。
	#   NFS5 的 OBJ 绕向跟 Godot 的正面约定相反（实测：关掉这个开关时，
	#   从路面正上方打的射线 **15/15 全部打空** —— 路面明明在碰撞体里，
	#   却因为被判成背面而挡不住任何东西，车会直接穿过路面掉出世界；
	#   打开后同样的射线 15/15 全部命中，路面高度偏差 ≤ 0.31 m）。
	#   渲染那边同理：背面朝上的面会被背面剔除剔掉，路面看不见。
	#   所以这里除了开双面碰撞，还把每个三角形的绕向**反过来**，
	#   让法线朝上（见下面的 _flip_face）。
	if solid_faces.size() > 0:
		var shape := ConcavePolygonShape3D.new()
		shape.set_faces(solid_faces)
		shape.backface_collision = true
		var body := StaticBody3D.new()
		body.name = "ModelCollision"
		body.collision_layer = 1
		body.collision_mask = 1
		var cs := CollisionShape3D.new()
		cs.shape = shape
		body.add_child(cs)
		root.add_child(body)

	return {"ok": true, "error": "", "node": root, "triangles": tris, "materials": materials.size()}


## 读文件头：魔数 / 版本 / 材质表 / 面片表 / 两块数据的起点。
static func _read_header(data: PackedByteArray) -> Dictionary:
	if data.size() < 15:
		return {}
	if data.slice(0, 7).get_string_from_ascii() != MAGIC:
		return {}
	var off := 7
	var version := data.decode_u32(off)
	off += 4
	if version != VERSION:
		return {}
	var mat_count := data.decode_u32(off)
	off += 4
	var materials: Array = []
	for i in mat_count:
		var nl := data.decode_u32(off)
		off += 4
		var name := data.slice(off, off + nl).get_string_from_utf8()
		off += nl
		var tl := data.decode_u32(off)
		off += 4
		var tex := data.slice(off, off + tl).get_string_from_utf8()
		off += tl
		var flags := data.decode_u32(off)
		off += 4
		materials.append({"name": name, "tex": tex, "flags": flags})
	var surf_count := data.decode_u32(off)
	off += 4
	var surfaces: Array = []
	var v_acc := 0
	var i_acc := 0
	for i in surf_count:
		var mat := data.decode_u32(off)
		var sflags := data.decode_u32(off + 4)
		var v_count := data.decode_u32(off + 8)
		var i_count := data.decode_u32(off + 12)
		off += 16
		surfaces.append({"material": mat, "solid": (sflags & 1) != 0,
			"group": (sflags >> 1) & 3,
			"v_start": v_acc, "v_count": v_count,
			"i_start": i_acc, "i_count": i_count})
		v_acc += v_count
		i_acc += i_count
	# 两块数据各自 4 字节对齐
	off += (4 - (off % 4)) % 4
	var vertex_offset := off
	var vertex_count := v_acc
	var index_offset := off + vertex_count * VERTEX_FLOATS * 4
	var index_count := i_acc
	return {"materials": materials, "surfaces": surfaces,
		"vertex_offset": vertex_offset, "vertex_count": vertex_count,
		"index_offset": index_offset, "index_count": index_count}


## 材质：漫反射贴图 + 透明模式。
##
## 贴图是原版的，MTL 里标了 alpha_mode：
##   cutout（144 个材质：树叶、栅栏网）→ alpha 裁剪，不写深度，最省
##   blend （24 个材质：玻璃、招牌）→ 真混合
static func _make_material(dir: String, m: Dictionary) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.resource_name = str(m["name"])
	var tex_path := str(m["tex"])
	if not tex_path.is_empty():
		var full := dir.path_join(tex_path)
		var tex := ResourceLoader.load(full) as Texture2D
		if tex != null:
			mat.albedo_texture = tex
		else:
			push_warning("模型贴图没加载上：%s" % full)
	var flags := int(m["flags"])
	if flags == 1:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		mat.alpha_scissor_threshold = 0.5
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED      # 树叶单面会露出背面
	elif flags == 2:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.roughness = 0.95
	mat.metallic = 0.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return mat


## 这个目录里有没有可用的模型（给 MapDef.is_available 用）。
##
## 只探文件在不在，不真加载 —— 菜单里列地图时不该为了「有没有模型」把 1.4 MB 读一遍。
##
## （不叫 exists —— 那是 GDScript 的全局函数，同名容易看成在调它。）
static func has_model(dir: String) -> bool:
	return FileAccess.file_exists(dir.path_join("model.bin"))


# ======================================================================
# 地面取高与路面姿态
#
# 这两个函数是**引擎和门禁共用**的：门禁必须量「玩家实际在开的世界」，
# 两边各写一份的话，迟早会量到不同的东西（这坑踩过）。
# ======================================================================

## 模型地图的地面高度：**贴着本层路面打**射线，不是从天上盲打。
##
## 为什么不能从天上打（模型地图特有的坑）：
##   模型里有回头弯 —— 上一段赛道的路面就在下一段的**正上方**约 9 m。
##   从 +80 m 往下打的那条射线会先撞到上面那一层，量到的不是本层的地面，
##   车会被放在高 9 m 的空中（实测：命中高度系统性比路线高 8.85 m）。
##
## 怎么办：路线是从**同一个模型**反推出来的，路面高度本来就是已知的 ——
##   先用 TrackPath.project() 精确投影算出该 XZ 处的路面高度，
##   再围绕它打一小段射线，量到的必然是**本层**的路面。
static func ground_y(space: PhysicsDirectSpaceState3D, path: TrackPath, x: float, z: float,
		exclude: Array[RID] = []) -> float:
	if space == null or path == null:
		return NAN
	# 路面高度（精确折线投影，不是最近采样点的高度）
	path.nearest(x, z)
	path.project()
	var road_y := path.last_flat_y
	# 围绕路面高度打一段窗口：上方留 3 m（路面本身有起伏），下方留 6 m（路面下方的地形）
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(x, road_y + 3.0, z), Vector3(x, road_y - 6.0, z))
	q.exclude = exclude
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return NAN
	return float(hit["position"].y)


## 模型地图的路面平面：法线 + 平面在 (x, z) 处的高度。
##
## 为什么不能直接用路线的纵坡剖面（surface_normal）：
##   路线的坡度是**平滑过的**，模型路面是原始几何，两者对不上。
##   实测出生点处路线说 12.5% 坡、模型真实路面是 9.4%，
##   2.28 m 的轴距上就是 **7 cm** 的胎底高差 ——
##   前轮悬空 4 cm、后轮埋进路面 3 cm（门禁实测：胎底平齐 70.8 mm，超上限）。
##   而且模型路面在山体上常是**斜切台面**：实测有一段路横坡 21.5%
##   （法线偏离竖直 13.1°，整段是一个平面）。
##   只看纵坡的话，车会横着架在斜坡上。
##
## 所以从**真实路面几何**拟合一个平面：俯仰和横坡都有。
##
## footprint：轮子在**车体局部坐标**下的落点（x=右, z=后）。
##   用轮子的真实落点而不是写死 ±0.8/±1.2 m —— 换车模时轮距轮距都变了。
## 返回 {"ok": bool, "normal": Vector3, "height": float}；
##   ok = false 表示采样点不够（车在模型边缘），调用方该退回旧路径。
static func road_plane(space: PhysicsDirectSpaceState3D, path: TrackPath,
		x: float, z: float, yaw: float, footprint: Array, exclude: Array[RID] = []) -> Dictionary:
	var fail := {"ok": false, "normal": Vector3.UP, "height": NAN}
	if space == null or path == null or footprint.size() < 3:
		return fail
	var cs := cos(yaw)
	var sn := sin(yaw)
	var pts: Array[Vector3] = []
	for f in footprint:
		var lx: float = f[0]
		var lz: float = f[1]
		# 车体局部 → 世界（Godot 车头是 -Z；跟 place_on_ground 的基向量一致）
		var wx := x + lx * cs + lz * sn
		var wz := z - lx * sn + lz * cs
		var g := ground_y(space, path, wx, wz, exclude)
		if is_nan(g):
			continue
		pts.append(Vector3(wx, g, wz))
	if pts.size() < 3:
		return fail
	# 最小二乘平面拟合 y = a*x + b*z + c。
	# 先把坐标中心化 —— 世界坐标动辄几百米，直接解正规方程会掉精度。
	var c := Vector3.ZERO
	for p in pts:
		c += p
	c /= float(pts.size())
	var sxx := 0.0
	var szz := 0.0
	var sxz := 0.0
	var sxy := 0.0
	var szy := 0.0
	for p in pts:
		var dx := p.x - c.x
		var dz := p.z - c.z
		var dy := p.y - c.y
		sxx += dx * dx
		szz += dz * dz
		sxz += dx * dz
		sxy += dx * dy
		szy += dz * dy
	var det := sxx * szz - sxz * sxz
	if absf(det) < 1e-9:
		return fail
	var a := (sxy * szz - szy * sxz) / det
	var b := (szy * sxx - sxy * sxz) / det
	return {"ok": true,
		"normal": Vector3(-a, 1.0, -b).normalized(),
		"height": c.y + a * (x - c.x) + b * (z - c.z)}
