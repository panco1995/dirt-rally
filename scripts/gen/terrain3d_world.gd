class_name Terrain3DWorld
extends RefCounted
## 地形：Terrain3D 渲染 + Jolt 高度场碰撞。
##
## 为什么不再自己拼 ArrayMesh：
##   Terrain3D 的 clipmap 网格跟着相机走 —— 近处高精度、远处低精度，
##   1024 m 见方的地形只用几十个 draw call；手搓的 ArrayMesh 是
##   四十多万顶点的**单张**网格，越大越卡。
##   碰撞也一并交给它（Jolt 高度场 FULL_GAME），跟原来手搓的
##   HeightMapShape3D 是同一套物理后端，射线查询行为一致。
##
## 高度数据仍然是我们自己算的（赛道压平要精确到厘米，不能交给 GPU），
## 只是把算好的高度场**写成高度图**喂给它，而不是自己拼网格。
##
## 区域大小：region × SPACING 见方、1 m 一个顶点 ——
## 跟原来手搓高度场的精度完全一样，赛道压平不掉精度。
## 地图（460~540 m）居中放在里面，地图外用自然地形接着铺：
## 地形不再被边界一刀切掉，远处是连着的山。
##
## region 的边长**按世界边长选**（见 region_size_for）：
## 1000 m 以内的世界用 1024，超过就翻倍 —— 必须是 2 的幂，
## 而且必须盖住整个世界，否则世界边上就没有地形了。
##
## ⚠️ Terrain3D 的两个已知坑（都在 install() 里处理）：
##   1) region_size 必须在**进树之后**设，进树前设会被静默丢弃。
##   2) data 要等 _ready 才创建 —— 进树后至少等一帧才能 import_images。

## region 的像素数（Terrain3D 只接受 2 的幂）
##
## ⚠️ **不是固定值**：region 必须**整个盖住世界**，否则世界边上的那些格子
##   没有高度数据 —— 那里渲染出来是一片 y=0 的平地，碰撞也在 y=0，
##   而路面是按地图自己的高度场（世界中央那块）算的，
##   于是路会浮在地面上十几米，车开在「路的下方」。
##   这个症状极难自查（画面里就是「路不见了」），所以这里按世界边长选尺寸。
const MIN_REGION_SIZE := 1024
## Terrain3D 的 RegionSize 枚举最大就是 2048 —— 世界再大就盖不住了。
const MAX_REGION_SIZE := 2048
## 米 / 顶点。1.0 = 跟原来手搓高度场一样 1 m 一格。
const SPACING := 1.0
## 地形覆盖的世界边长（米）：路线场（RouteField）也是按这个范围建的，
## 超出这个范围就没有「离路多远」可查了。
const REGION_EXTENT := float(MIN_REGION_SIZE) * SPACING


## 地形 region 的边长（像素，2 的幂）：能盖住整个世界的最小那个。
##
## 1000 m 以内的世界用 1024（跟以前一样，地图外还铺一圈自然地形）；
## 超过就翻倍 —— NFS5 那张图的世界是 1650 m，必须用 2048，
## 否则赛道有 40% 落在地形数据之外。
static func region_size_for(world_size: float) -> int:
	var s := MIN_REGION_SIZE
	while s < world_size and s < MAX_REGION_SIZE:
		s *= 2
	return s


## region 边长 → Terrain3D 的枚举值（它只认自己那几档）。
static func region_enum(size: int) -> int:
	match size:
		256:
			return Terrain3D.SIZE_256
		512:
			return Terrain3D.SIZE_512
		2048:
			return Terrain3D.SIZE_2048
	return Terrain3D.SIZE_1024


## 算出高度场 + 贴图，**不碰引擎节点**。
##
## 返回 {"node": Terrain3D, "images": Array[Image], "origin": Vector3,
##        "heights": PackedFloat32Array, "res": int, "world_size": float, "half": float}
##
## 调用方负责：add_child(node) → 等一帧 → 调 install()。
static func create(field: TerrainField, path: TrackPath, lib: MaterialLib,
		world_size: float) -> Dictionary:
	var hf := WorldGen.build_heightfield(field, path, world_size)
	var heights: PackedFloat32Array = hf["heights"]
	var res: int = hf["res"]
	var half: float = hf["half"]

	# region 必须盖住整个世界（见 region_size_for 的注释）
	var region := region_size_for(world_size)
	if region < world_size:
		push_error("Terrain3DWorld：世界 %.0f m 太大，region 只有 %d m —— 世界边上会没有地形" % [
			world_size, region])
	var extent := float(region) * SPACING
	var origin := Vector3(-extent * 0.5, 0.0, -extent * 0.5)

	# --- 1) 高度图 ---
	#
	# 先铺自然地形（地图外那圈），再把地图内的精确高度场盖上去。
	# 反过来做会多算一遍噪声 —— base_height 要跑三层 FastNoiseLite，
	# 一百万次调用不便宜。
	#
	# 地图内那圈**直接跳过**：算出来的值马上会被盖掉，白算。
	# （地图 520 m 见方 = 27 万格，省下的是 base_height 里三层噪声 +
	#  一次路线场采样。）
	var raw := PackedFloat32Array()
	raw.resize(region * region)
	# 地图内的偏移：地图左下角在图片里的像素位置
	var off := int(round((-origin.x - half) / SPACING))
	var off2 := off + res
	for j in region:
		var z := origin.z + float(j) * SPACING
		var inside_row := j >= off and j < off2
		for i in region:
			if inside_row and i >= off and i < off2:
				continue
			raw[j * region + i] = field.base_height(origin.x + float(i) * SPACING, z)
	for j in res:
		var pj := off + j
		if pj < 0 or pj >= region:
			continue
		for i in res:
			var pi := off + i
			if pi < 0 or pi >= region:
				continue
			raw[pj * region + pi] = heights[j * res + i]
	var himg := Image.create_from_data(region, region, false,
		Image.FORMAT_RF, raw.to_byte_array())

	# --- 2) 颜色图 ---
	#
	# 顶点色那套明暗 / 色偏（低处暖、高处冷）搬到 Terrain3D 的 color map。
	# Terrain3D 的颜色图是 8 bit，直接乘在 albedo 上，语义跟原来的
	# ARRAY_COLOR 顶点色完全一样。
	var theme: Dictionary = lib.theme
	var v_low: Color = theme.get("vertex_low", Color(0.98, 0.92, 0.84))
	var v_high: Color = theme.get("vertex_high", Color(0.80, 0.82, 0.90))
	var cbuf := PackedByteArray()
	cbuf.resize(region * region * 4)
	for j in region:
		var _z := origin.z + float(j) * SPACING
		for i in region:
			var _x := origin.x + float(i) * SPACING
			var h := raw[j * region + i]
			var col := _vertex_color(h, v_low, v_high)
			var k := (j * region + i) * 4
			cbuf[k] = clampi(int(col.r * 255.0), 0, 255)
			cbuf[k + 1] = clampi(int(col.g * 255.0), 0, 255)
			cbuf[k + 2] = clampi(int(col.b * 255.0), 0, 255)
			cbuf[k + 3] = 255
	var cimg := Image.create_from_data(region, region, false,
		Image.FORMAT_RGBA8, cbuf)

	# --- 3) 控制图 ---
	#
	# 这里**只放默认层**：base_id = 0，overlay = 0，blend = 0。
	# Terrain3D 的分层混合靠控制图逐像素指定贴图层，而那个字节格式
	# 牵着 Godot Image 的色彩空间语义 + Terrain3D 的定点解包两层，
	# 试出来的映射对不上（见 README「Terrain3D 已实测确认的事实」）。
	# 反正现在的地形本来就是「一层地面贴图 + 顶点色明暗色偏」，
	# 顶点色已经搬进 color map 了，一层贴图完全够用。
	var ctrl := Image.create_empty(region, region, false, Image.FORMAT_RGBA8)
	ctrl.fill(Color(0.0, 0.0, 0.0, 1.0))

	var t := Terrain3D.new()
	t.name = "Terrain3D"
	# 不关会警告「Assets 没存盘」—— 我们的资产是运行时生成的
	t.free_editor_textures = false
	t.collision_layer = 1
	t.collision_mask = 1

	return {
		"node": t,
		"images": [himg, ctrl, cimg],
		"origin": origin,
		"heights": heights,
		"res": res,
		"world_size": world_size,
		"half": half,
		"region_size": region,
		"minimap": WorldGen.build_minimap(heights, res, world_size, v_low, v_high),
	}


## 进树之后调用：导入数据 + 配材质 + 开碰撞。
##
## 调用方必须保证：节点已经 add_child 过，并且至少等了一帧
## （Terrain3D 的 data 是 _ready 里建的）。
static func install(t: Terrain3D, info: Dictionary) -> void:
	if t == null or t.data == null:
		push_error("Terrain3DWorld.install：地形节点还没进树或 data 还没建好")
		return
	var images: Array = info["images"]
	var origin: Vector3 = info["origin"]
	t.data.import_images(images, origin, 0.0, 1.0)
	# 高度范围让 Terrain3D 自己扫一遍：范围决定 16 bit 定点的量化步长，
	# 范围越窄越精确（我们地形高低差约 60 m → 步长不到 1 mm）
	t.data.calc_height_range(true)

	# 地图外面不要画那层铺到地平线的平面，否则世界边缘是一层假地板。
	# ⚠️ material 属性进树前是 null，必须到这里才能设。
	t.material.world_background = Terrain3DMaterial.NONE

	# 碰撞：Jolt 高度场。跟原来手搓的 HeightMapShape3D 是同一个后端，
	# 射线查询（放车、取地面高度）行为一致。
	t.collision_mode = Terrain3DCollision.FULL_GAME


## 给 Terrain3D 配地面贴图资产。
##
## Terrain3D 的贴图资产只有一个 albedo 贴图 + 一个法线贴图，
## 粗糙度 / AO 强度是资产上的标量 —— 所以我们的 ORM 里
## 只有 AO 那一路用得上（塞进 albedo 的 alpha 通道，
## Terrain3D 的着色器读的是 `alb.a * alb.a`）。
static func apply_material(t: Terrain3D, lib: MaterialLib) -> void:
	if t == null or lib == null:
		return
	var ta := lib.t3d_ground
	if ta == null:
		return
	t.assets.set_texture_asset(0, ta)
	t.assets.update_texture_list()
	t.material.update(Terrain3DMaterial.UPDATE_ARRAYS)


## 顶点色：只做明暗 / 色偏微调，低处 / 高处的颜色由群系给
## （沙漠偏米黄，雪原偏冷蓝，草原偏绿）。
static func _vertex_color(h: float, low: Color, high: Color) -> Color:
	var t := clampf((h + 12.0) / 46.0, 0.0, 1.0)
	return low.lerp(high, t * t)
