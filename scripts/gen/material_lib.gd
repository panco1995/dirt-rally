class_name MaterialLib
extends RefCounted
## 集中构建并缓存所有材质，避免重复生成贴图。

## 检查点光幕的配色（**每块光幕各自一份材质实例**，见 make_gate_light_mat）
##
## 普通门是青蓝的：沙漠里本来就一片米黄，淡白色的幕叠上去会变成一块白板，
## 分不清那是光还是布；冷色才读得出「发亮」。
const GATE_LIGHT_IDLE_COLOR := Color(0.30, 0.58, 0.88, 0.20)
const GATE_LIGHT_IDLE_EMIT := Color(0.22, 0.50, 0.85)
## 下一个门是金色的，明显更亮更实 —— 不用看小地图也知道往哪开
const GATE_LIGHT_NEXT_COLOR := Color(1.0, 0.78, 0.22, 0.85)
const GATE_LIGHT_NEXT_EMIT := Color(1.0, 0.58, 0.10)

## 打包好的地形贴图目录（ambientCG 的 CC0 素材，见同目录的 SOURCES.md）。
const T3D_TEX_DIR := "res://assets/terrain3d/"

## 一套 PBR 贴图：颜色 + 切线空间法线 + ORM。
##
## ORM 把三张逻辑图打包成一张（R=AO / G=粗糙度 / B=金属度），
## Godot 的 StandardMaterial3D 正好分别取这三个通道，
## 一次采样绑定顶三张。
##
## **只给道具用**（岩石 / 仙人掌 / 松木 / 树叶）。
## 地形和路面已经换成真实素材（ambientCG CC0），不走这里了。
class PbrSet extends RefCounted:
	var albedo: ImageTexture
	var normal: ImageTexture
	var orm: ImageTexture

	func _init(a: ImageTexture, n: ImageTexture, o: ImageTexture) -> void:
		albedo = a
		normal = n
		orm = o


## 地面贴图（**真实素材**，按群系换：沙地 / 红岩 / 雪 / 草）
##
## 这些是 ambientCG 的 CC0 素材，打包成 Terrain3D 的通道格式
## （见 tools/pack_terrain3d_textures.py）。
var ground_tex: Texture2D
var ground_nrm: Texture2D
## 路面贴图（**真实素材**：泥土 / 红土 / 沥青）
var road_tex: Texture2D
var road_nrm: Texture2D
## 柏油（高速段用，全场统一，不按群系分）
var asphalt_tex: Texture2D
var asphalt_nrm: Texture2D
var rock: PbrSet
var cactus: PbrSet
var wood: PbrSet
## 针叶 / 树叶（松树、灌木）
var foliage: PbrSet
## 红岩块（红岩群系的石头）
var redstone: PbrSet
## 雪堆（雪原里被雪盖住的石头）
var snowcap: PbrSet
var dust_tex: ImageTexture

## 当前地图的群系（决定上面这些贴图、配色、扬尘颜色）
var theme_id := Biome.DESERT
var theme: Dictionary = {}
## 扬尘颜色（跟群系走：沙漠是土黄，雪原是白）
var dust_color := Color(0.86, 0.74, 0.54, 0.26)
## 胎痕颜色（跟群系走：雪地上的胎痕是暗灰蓝，不是黑泥）
var tire_tint := Color(0.115, 0.075, 0.048)

## 路面材质（独立 ribbon 网格用，见 RoadMesh / road.gdshader）
var road_mat: ShaderMaterial## 给 Terrain3D 用的地面贴图资产
var t3d_ground: Terrain3DTextureAsset
## 地面贴图的世界坐标 UV 尺度：Terrain3D 的贴图资产和路面 shader
## 的路肩采样**必须用同一个值**，否则路肩外沿会出现纹理错位的接缝。
##
## ⚠️ Terrain3D 内部把 uv_scale **乘 0.5** 之后再用
## （见 addons/terrain_3d/extras/shaders/lightweight.gdshader：
##   `id_scale = _texture_uv_scale_array[id] * 0.5`），
## 所以这里要 ×2 才能得到跟原来一样的贴图密度（12.5 m 一块）。
var ground_uv_scale := 0.16
var rock_mat: StandardMaterial3D
var redrock_mat: StandardMaterial3D   ## 红岩群系的大石头
var snow_mat: StandardMaterial3D     ## 雪原里盖着雪的石头
var foliage_mat: StandardMaterial3D  ## 松针 / 树叶
var cactus_mat: StandardMaterial3D
var wood_mat: StandardMaterial3D
var rim_mat: StandardMaterial3D
var metal_mat: StandardMaterial3D
var concrete_mat: StandardMaterial3D ## 实体围墙（围栏风格之一）
var glass_mat: StandardMaterial3D
var light_mat: StandardMaterial3D
var tail_mat: StandardMaterial3D
var dust_mat: StandardMaterial3D
var gate_strip_mat: StandardMaterial3D      ## 下一个门脚下的发光地面条
var ramp_mat: StandardMaterial3D    ## 跳板：醒目的橙黄色，老远就能看到


func _init(seed_v: int = 20260901, p_theme_id: String = Biome.DESERT) -> void:
	theme_id = p_theme_id
	theme = Biome.get_theme(theme_id)
	dust_color = theme.get("dust", dust_color)
	tire_tint = theme.get("tire", tire_tint)

	# 地面 / 路面：**真实素材**（ambientCG，CC0）。
	# 以前这里是程序化贴图（texture_gen.gd 的 sand_set / dirt_road_set…），
	# 看着像塑料，而且每张图都要 GDScript 算一遍，纯属浪费加载时间。
	# 现在直接读打包好的贴图（打包脚本见 tools/pack_terrain3d_textures.py）。
	var gname := _ground_tex_name(theme_id)
	var rname := _road_tex_name(theme_id)
	ground_tex = _load_tex(gname + "_albedo.png")
	ground_nrm = _load_tex(gname + "_normal.png")
	road_tex = _load_tex("raw_" + rname + "_albedo.png")
	road_nrm = _load_tex("raw_" + rname + "_normal.png")
	# 群系专属的路面贴图缺了（素材没重新打包）就退回土路，
	# 不能让整条路没贴图 —— 少了张贴图比贴错张贴图难看得多。
	if road_tex == null and rname != "dirt":
		rname = "dirt"
		road_tex = _load_tex("raw_dirt_albedo.png")
		road_nrm = _load_tex("raw_dirt_normal.png")
	# 柏油：路面本体全线用它（不再按弯道半径混材质，见 road.gdshader）。
	# 柏油是全场统一的 —— 不按群系分。
	asphalt_tex = _load_tex("raw_asphalt_albedo.png")
	asphalt_nrm = _load_tex("raw_asphalt_normal.png")
	if asphalt_tex == null:
		# 没有柏油素材就全走土路（材质层把权重降下来，见 road.gdshader）
		push_warning("柏油贴图缺失，路面退回全土路（跑 tools/pack_terrain3d_textures.py 生成）")

	rock = _pbr(TextureGen.rock_set(128, seed_v + 11))
	cactus = _pbr(TextureGen.cactus_skin_set(128, seed_v + 23))
	wood = _pbr(TextureGen.wood_set(128, seed_v + 29))
	dust_tex = TextureGen.dust_puff(64, seed_v + 31)

	# 道具贴图**按需生成**：沙漠不需要针叶，也不需要雪堆。
	# 这些图全是纯 GDScript 算的，每张图都白算一遍就是白等几十毫秒。
	var props: Array = Biome.props_of(theme_id)
	if props.has("pines") or props.has("bushes"):
		foliage = _pbr(TextureGen.foliage_set(128, seed_v + 37))
		foliage_mat = StandardMaterial3D.new()
		foliage_mat.albedo_texture = foliage.albedo
		_apply_pbr(foliage_mat, foliage, 1.1)
	if props.has("redrocks") or props.has("boulders"):
		redstone = _pbr(TextureGen.redrock_set(128, seed_v + 41))
		redrock_mat = StandardMaterial3D.new()
		redrock_mat.albedo_texture = redstone.albedo
		_apply_pbr(redrock_mat, redstone, 1.2)
	if props.has("snowrocks"):
		snowcap = _pbr(TextureGen.snow_set(128, seed_v + 43))
		snow_mat = StandardMaterial3D.new()
		snow_mat.albedo_texture = snowcap.albedo
		_apply_pbr(snow_mat, snowcap, 0.8)

	# 路面材质：独立 ribbon 网格（Terrain3D 的 clipmap 网格拿不到自定义顶点 UV，
	# 路面必须自己一张）。路肩用世界坐标 UV 采地面贴图，
	# 公式跟 Terrain3D 完全一致 → 路肩外沿无缝。
	road_mat = ShaderMaterial.new()
	road_mat.shader = preload("res://scripts/gen/road.gdshader")
	road_mat.set_shader_parameter("road_tex", road_tex)
	road_mat.set_shader_parameter("asphalt_tex", asphalt_tex)
	road_mat.set_shader_parameter("ground_tex", ground_tex)
	road_mat.set_shader_parameter("road_nrm", road_nrm)
	road_mat.set_shader_parameter("asphalt_nrm", asphalt_nrm)
	road_mat.set_shader_parameter("asphalt_mix", 1.0 if asphalt_tex != null else 0.0)
	road_mat.set_shader_parameter("ground_scale", ground_uv_scale)
	road_mat.set_shader_parameter("shoulder_color", theme.get("shoulder", Color(0.80, 0.75, 0.60)))
	road_mat.set_shader_parameter("road_rough", float(theme.get("road_rough", 0.86)))
	road_mat.set_shader_parameter("asphalt_rough", float(theme.get("asphalt_rough", 0.58)))
	road_mat.set_shader_parameter("ground_rough", float(theme.get("ground_rough", 0.97)))
	road_mat.set_shader_parameter("specular_amount", float(theme.get("specular", 0.08)))
	road_mat.set_shader_parameter("detail_strength", float(theme.get("detail", 0.50)))

	# Terrain3D 的地面贴图资产。
	# 贴图已经是打包好的 Terrain3D 通道格式：
	#   albedo  RGB = 颜色, A = 高度
	#   normal  RGB = 法线(通道按 Terrain3D 的解包顺序重排过), A = 粗糙度
	# uv_scale 必须跟 road_mat 的 ground_scale 一致，否则路肩接缝会错位
	t3d_ground = Terrain3DTextureAsset.new()
	t3d_ground.name = gname
	t3d_ground.albedo_texture = _load_tex(gname + "_albedo.png")
	t3d_ground.normal_texture = _load_tex(gname + "_normal.png")
	t3d_ground.uv_scale = ground_uv_scale
	t3d_ground.normal_depth = 1.0

	rock_mat = StandardMaterial3D.new()
	rock_mat.albedo_texture = rock.albedo
	_apply_pbr(rock_mat, rock, 1.0)

	cactus_mat = StandardMaterial3D.new()
	cactus_mat.albedo_texture = cactus.albedo
	_apply_pbr(cactus_mat, cactus, 1.0)

	wood_mat = StandardMaterial3D.new()
	wood_mat.albedo_texture = wood.albedo
	_apply_pbr(wood_mat, wood, 1.0)

	rim_mat = StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.72, 0.74, 0.78)
	rim_mat.metallic = 0.55
	rim_mat.roughness = 0.4

	metal_mat = StandardMaterial3D.new()
	metal_mat.albedo_color = Color(0.22, 0.23, 0.25)
	metal_mat.metallic = 0.3
	metal_mat.metallic_specular = 0.5
	metal_mat.roughness = 0.58

	# 混凝土：实体围墙。偏灰、糙、不反光 ——
	# 反光的话一整面墙在夕阳下会亮成一片白，把路面压没了。
	concrete_mat = StandardMaterial3D.new()
	concrete_mat.albedo_color = Color(0.58, 0.57, 0.54)
	concrete_mat.metallic = 0.0
	concrete_mat.metallic_specular = 0.2
	concrete_mat.roughness = 0.93

	glass_mat = StandardMaterial3D.new()
	glass_mat.albedo_color = Color(0.32, 0.45, 0.55, 0.62)
	glass_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glass_mat.metallic = 0.0
	glass_mat.metallic_specular = 0.7
	glass_mat.roughness = 0.12

	light_mat = StandardMaterial3D.new()
	light_mat.albedo_color = Color(1.0, 0.95, 0.78)
	light_mat.emission_enabled = true
	light_mat.emission = Color(1.0, 0.92, 0.72)
	light_mat.emission_energy_multiplier = 2.2

	tail_mat = StandardMaterial3D.new()
	tail_mat.albedo_color = Color(0.7, 0.08, 0.05)
	tail_mat.emission_enabled = true
	tail_mat.emission = Color(1.0, 0.12, 0.06)
	tail_mat.emission_energy_multiplier = 1.6

	dust_mat = StandardMaterial3D.new()
	dust_mat.albedo_texture = dust_tex
	dust_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dust_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	dust_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dust_mat.vertex_color_use_as_albedo = true
	dust_mat.disable_receive_shadows = true
	dust_mat.no_depth_test = false

	# 地面发光条：不透明的自发光橙条，贴在下一个门脚下
	gate_strip_mat = StandardMaterial3D.new()
	gate_strip_mat.albedo_color = Color(1.0, 0.72, 0.20)
	gate_strip_mat.emission_enabled = true
	gate_strip_mat.emission = Color(1.0, 0.58, 0.10)
	gate_strip_mat.emission_energy_multiplier = 1.6
	gate_strip_mat.roughness = 0.6

	# 跳板：深色。原来的亮橙（0.93 / 0.58 / 0.12）在沙漠的强日照下整个板面反光，
	# 看着像地上摆了一块发光的塑料板，而不是一个能开上去的跳台 —— 亮得发慌，
	# 还把坡面本该有的明暗层次冲掉了。现在压到深棕铁皮的亮度：
	# 远看是一块沉稳的深色楔形，近看才看得出坡面。
	ramp_mat = StandardMaterial3D.new()
	ramp_mat.albedo_color = Color(0.20, 0.145, 0.095)
	ramp_mat.roughness = 0.82
	ramp_mat.metallic = 0.05


# 光幕：不打光（unshaded）+ 半透明 —— 它是「光」不是实体，
# 不受日照影响才能一直读成发光的一片。
#
# 上下浓淡靠**顶点色**（vertex_color_use_as_albedo）实现：光幕网格的
# 四个顶点里，贴地那两个 alpha=1、顶端那两个 alpha=0，
# 于是越往上越透明 —— 这才是「光墙 / 光帘」的质感。
# 不用渐变贴图：Godot 纹理坐标的 V 轴朝下，贴图渐变的方向是反的，
# 做出来会变成「上浓下淡」，一块悬在半空的板子。
#
# 普通门的颜色是**青蓝**而不是白：沙漠里本来就一片米黄，
# 淡白色的幕叠上去会「变成白板」，读不出那是光。

## 造一块检查点光幕的材质。
##
## **每块光幕要各自一份实例**，不能共享：亮度是按「这块幕离摄像机
## 有多远」单独算的 —— 分叉区间里同一个门号有两块幕，一块远一块近，
## 共享材质的话近的那块会跟着远的那块一起变化。
##
## 颜色 / 亮度每帧由 `MainGame._update_curtain_fade()` 改写，
## 这里只负责把「怎么算」以外的底子搭好（unshaded + 顶点色渐变 + 自发光）。
func make_gate_light_mat(base: Color, emit: Color, energy: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = base
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.emission_enabled = true
	m.emission = emit
	m.emission_energy_multiplier = energy
	return m


## 把 TextureGen 产出的一套贴图打包成 PbrSet。
static func _pbr(set_dict: Dictionary) -> PbrSet:
	return PbrSet.new(set_dict["albedo"], set_dict["normal"], set_dict["orm"])


## 每种群系用哪套地形贴图（ambientCG 素材，打包后的文件名）。
##
## 沙漠 = 沙地，峡谷 = 红土，雪原 = 雪，草原 = 草。
static func _ground_tex_name(p_theme_id: String) -> String:
	match p_theme_id:
		Biome.MESA:
			return "redrock"
		Biome.SNOW:
			return "snow"
		Biome.MEADOW:
			return "grass"
		_:
			return "sand"


## 路面用哪套。
static func _road_tex_name(p_theme_id: String) -> String:
	match p_theme_id:
		Biome.MESA:
			return "redrock"    # 峡谷：红土路
		_:
			return "dirt"       # 沙漠 / 雪原 / 草原：压实的土路


## 读一张打包好的地形贴图。
##
## 走 load() 而不是 Image.load_from_file()：前者读的是 Godot 导入器的产物，
## 导出成游戏包之后也读得到（后者会失败 —— PNG 已经被转成 .ctex 了）。
##
## 加载后**自己生成 mipmap 链**：Godot 导入 2D 纹理默认不开 mipmap，
## 而远处路面没有 mipmap 会退化成单像素采样，高频噪点乱闪。
## 顺带在这里重新构一道 ImageTexture，这样纹理格式完全在我们手里
## （2D 纹理在 Godot 里不做 sRGB→线性转换，那是采样端 source_color 标志的事）。
static func _load_tex(file_name: String) -> Texture2D:
	var path := T3D_TEX_DIR + file_name
	if not ResourceLoader.exists(path):
		push_error("地形贴图缺失：%s（跑 tools/pack_terrain3d_textures.py 生成）" % path)
		return null
	var tex := load(path) as Texture2D
	if tex == null:
		return null
	var img := tex.get_image()
	if img == null:
		return null
	if not img.has_mipmaps():
		img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


## 把一套 PBR 贴图接到 StandardMaterial3D 上。
##
## Godot 里 albedo / roughness / metallic / ao 各自是独立的贴图槽，
## 但 roughness 取贴图的**绿**通道、metallic 取**蓝**通道、ao 取**红**通道，
## 所以一张 ORM 就能顶三张（省两次采样绑定）。
##
## roughness / metallic 的标量是**乘数**：贴图里的数值会被标量再乘一遍。
## 这里标量一律给 1.0，实际数值全在贴图里 ——
## 粗糙度有变化是「塑料感」最大的杀手，一整片同一个粗糙度不管贴什么纹理都像塑料。
##
## normal_scale 控制凹凸的夸张程度。1.0 是「如实」，程序化贴图的
## 高度场数值往往偏保守，1.2~1.4 才看得出颗粒。
static func _apply_pbr(mat: StandardMaterial3D, set_mat: PbrSet, normal_scale: float) -> void:
	mat.normal_enabled = true
	mat.normal_texture = set_mat.normal
	mat.normal_scale = normal_scale
	mat.ao_enabled = true
	mat.ao_texture = set_mat.orm
	mat.ao_light_affect = 0.6
	mat.roughness_texture = set_mat.orm
	mat.roughness_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_GREEN
	mat.metallic_texture = set_mat.orm
	mat.metallic_texture_channel = BaseMaterial3D.TEXTURE_CHANNEL_BLUE
	mat.roughness = 1.0
	mat.metallic = 1.0
