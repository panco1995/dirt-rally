class_name MaterialLib
extends RefCounted
## 集中构建并缓存所有材质，避免重复生成贴图。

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
var post_body_mat: StandardMaterial3D
var dust_mat: StandardMaterial3D

var _paints: Dictionary = {}


func _init(seed_v: int = 20260901) -> void:
	sand_tex = TextureGen.sand(256, seed_v)
	dirt_tex = TextureGen.dirt_road(256, seed_v + 5)
	rock_tex = TextureGen.rock(128, seed_v + 11)
	tire_tex = TextureGen.tire(128, seed_v + 17)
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
	post_body_mat = StandardMaterial3D.new()
	post_body_mat.albedo_color = Color(0.94, 0.93, 0.88)
	post_body_mat.roughness = 0.75
	post_body_mat.metallic = 0.0

	dust_mat = StandardMaterial3D.new()
	dust_mat.albedo_texture = dust_tex
	dust_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	dust_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	dust_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	dust_mat.vertex_color_use_as_albedo = true
	dust_mat.disable_receive_shadows = true
	dust_mat.no_depth_test = false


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
