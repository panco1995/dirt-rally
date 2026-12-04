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

var sand_tex: ImageTexture
var dirt_tex: ImageTexture
var rock_tex: ImageTexture
var tire_tex: ImageTexture
var cactus_tex: ImageTexture
var wood_tex: ImageTexture
var dot_tex: ImageTexture
var dust_tex: ImageTexture

var terrain_mat: ShaderMaterial
var rock_mat: StandardMaterial3D
var cactus_mat: StandardMaterial3D
var wood_mat: StandardMaterial3D
var foliage_mat: StandardMaterial3D
var tire_mat: StandardMaterial3D
var rim_mat: StandardMaterial3D
var metal_mat: StandardMaterial3D
var glass_mat: StandardMaterial3D
var light_mat: StandardMaterial3D
var tail_mat: StandardMaterial3D
var banner_mat: StandardMaterial3D
var marker_mat: StandardMaterial3D
var dust_mat: StandardMaterial3D
var drum_mat: StandardMaterial3D     ## 油桶：锈红铁皮
var rust_mat: StandardMaterial3D    ## 废车壳：发暗的锈蚀钢板
var board_mat: StandardMaterial3D   ## 弯道提示牌的白底
var gate_strip_mat: StandardMaterial3D      ## 下一个门脚下的发光地面条
var ramp_mat: StandardMaterial3D    ## 跳板：醒目的橙黄色，老远就能看到

var _paints: Dictionary = {}


func _init(seed_v: int = 20260901) -> void:
	sand_tex = TextureGen.sand(128, seed_v)
	dirt_tex = TextureGen.dirt_road(256, seed_v + 5)
	rock_tex = TextureGen.rock(64, seed_v + 11)
	tire_tex = TextureGen.tire(64, seed_v + 17)
	cactus_tex = TextureGen.cactus_skin(64, seed_v + 23)
	wood_tex = TextureGen.wood(64, seed_v + 29)
	dot_tex = TextureGen.soft_dot(64)
	dust_tex = TextureGen.dust_puff(64, seed_v + 31)

	terrain_mat = ShaderMaterial.new()
	terrain_mat.shader = preload("res://scripts/gen/terrain.gdshader")
	terrain_mat.set_shader_parameter("sand_tex", sand_tex)
	terrain_mat.set_shader_parameter("dirt_tex", dirt_tex)

	rock_mat = StandardMaterial3D.new()
	rock_mat.albedo_texture = rock_tex
	rock_mat.roughness = 0.95
	rock_mat.metallic = 0.0

	cactus_mat = StandardMaterial3D.new()
	cactus_mat.albedo_texture = cactus_tex
	cactus_mat.roughness = 0.85

	wood_mat = StandardMaterial3D.new()
	wood_mat.albedo_texture = wood_tex
	wood_mat.roughness = 0.95

	foliage_mat = StandardMaterial3D.new()
	foliage_mat.albedo_color = Color(0.36, 0.42, 0.24)
	foliage_mat.roughness = 0.95

	tire_mat = StandardMaterial3D.new()
	tire_mat.albedo_texture = tire_tex
	tire_mat.roughness = 0.92
	tire_mat.metallic = 0.0

	rim_mat = StandardMaterial3D.new()
	rim_mat.albedo_color = Color(0.72, 0.74, 0.78)
	rim_mat.metallic = 0.55
	rim_mat.roughness = 0.4

	metal_mat = StandardMaterial3D.new()
	metal_mat.albedo_color = Color(0.22, 0.23, 0.25)
	metal_mat.metallic = 0.3
	metal_mat.metallic_specular = 0.5
	metal_mat.roughness = 0.58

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

	banner_mat = StandardMaterial3D.new()
	banner_mat.albedo_color = Color(0.9, 0.85, 0.2)
	banner_mat.emission_enabled = true
	banner_mat.emission = Color(0.7, 0.6, 0.1)
	banner_mat.emission_energy_multiplier = 0.25
	banner_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	marker_mat = StandardMaterial3D.new()
	marker_mat.albedo_color = Color(0.99, 0.45, 0.05)
	marker_mat.emission_enabled = true
	marker_mat.emission = Color(1.0, 0.5, 0.06)
	marker_mat.emission_energy_multiplier = 0.85
	marker_mat.roughness = 0.55

	# 标柱杆身：浅灰白，和橙色顶帽形成两段式，远处更容易分辨

	dust_mat = StandardMaterial3D.new()
	dust_mat.albedo_texture = dust_tex
	dust_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dust_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	dust_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dust_mat.vertex_color_use_as_albedo = true
	dust_mat.disable_receive_shadows = true
	dust_mat.no_depth_test = false

	# 油桶：锈红铁皮 + 一点粗糙度差异，远看是一团深色圆柱
	drum_mat = StandardMaterial3D.new()
	drum_mat.albedo_color = Color(0.55, 0.24, 0.13)
	drum_mat.roughness = 0.78
	drum_mat.metallic = 0.35

	# 废车壳：暗铁灰，金属度压低 —— 锈蚀的钢板不该反光
	rust_mat = StandardMaterial3D.new()
	rust_mat.albedo_texture = rock_tex
	rust_mat.albedo_color = Color(0.62, 0.44, 0.34)
	rust_mat.roughness = 0.92
	rust_mat.metallic = 0.15

	# 弯道提示牌：白底，和橙色边线/标柱区分开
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

	gate_strip_mat = StandardMaterial3D.new()
	gate_strip_mat.albedo_color = Color(1.0, 0.72, 0.20)
	gate_strip_mat.emission_enabled = true
	gate_strip_mat.emission = Color(1.0, 0.58, 0.10)
	gate_strip_mat.emission_energy_multiplier = 1.6
	gate_strip_mat.roughness = 0.6

	ramp_mat = StandardMaterial3D.new()
	ramp_mat.albedo_color = Color(0.93, 0.58, 0.12)
	ramp_mat.roughness = 0.72
	ramp_mat.metallic = 0.05

	board_mat = StandardMaterial3D.new()
	board_mat.albedo_color = Color(0.93, 0.92, 0.88)
	board_mat.roughness = 0.6
	board_mat.metallic = 0.0
	board_mat.cull_mode = BaseMaterial3D.CULL_DISABLED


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


## 车漆（按颜色缓存）
func paint(color: Color) -> StandardMaterial3D:
	var key := color.to_html(false)
	if _paints.has(key):
		return _paints[key]
	var m := StandardMaterial3D.new()
	m.albedo_texture = TextureGen.paint(64, color, 88)
	m.metallic = 0.0
	m.metallic_specular = 0.45
	m.roughness = 0.52
	m.clearcoat_enabled = true
	m.clearcoat = 0.3
	m.clearcoat_roughness = 0.42
	_paints[key] = m
	return m
