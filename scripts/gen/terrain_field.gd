class_name TerrainField
extends RefCounted
## 地形高度场：**由路线派生**。
##
## 以前是「多倍频噪声 + 按世界原点半径长的外圈山脊」，赛道再压平进去 ——
## 地形先定，路线后长，地形是主角。现在反过来：
##   * 路线先定（TrackPath 自己造纵断面，见 TrackPath._elevation_profile）
##   * 地形跟着路线长（RouteField：离路多远、在里外、那儿多高）
##   * 地形只负责当**景色的支撑**：外侧崖壁、内场缓坡、远处山脊
##
## 高度 = 路线骨架 + 自然噪声：
##   骨架：路面高程（跟着路线爬坡）+ 外侧崖壁 + 内场下沉 + 远处山脊
##   噪声：large / medium / detail，**近路处按距离淡出**
##
## 为什么要淡出：过渡带（路面外 4~15 m）是「路面高度 → 自然地形」的斜坡。
## 如果自然地形在路肩边上就带着 ±3 m 的起伏，这段斜坡会变成 30% 的土坎，
## 路肩第一米就超了坡度上限。淡出之后，路边是干净的切坡，
## 越往外越毛躁 —— 也正好是「路是切出来的，野地是天然的」这个观感。
##
## ⚠️ 群系里的 "ridge"（外圈山脊高度）现在不再单独用：
## 外圈山脊改成**从路线的外包络长出来**（见 RouteField 的 outside + 崖壁 / 山脊），
## 只拿它当山脊高度的缩放系数（不同群系的山不一样高）。

## 景色的默认参数在 MapScenery 里（地图文件 maps/*.tres 的 scenery 子资源）。
## 这里只拿着用，不再另抄一份 —— 抄一份迟早对不上，两处数字不一样的时候
## 谁也不知道该信哪个。

var seed_value: int = 0
var route: RouteField = null      ## 路线场（离路多远 / 路线高程 / 里外）
var path: TrackPath = null        ## 路线本体（调试 / 工具用）

## 起伏幅度。沙漠 / 红岩 / 雪原 / 草原的地形不一样毛躁：
##   large   大尺度起伏（远处的大坡）
##   medium  中尺度（碎石坡、树丛起伏）
##   detail  小尺度（表面颗粒）
##   ridge   外圈山脊的高度（现在只当山脊高度的缩放系数用）
var amp_large := 15.0
var amp_medium := 3.4
var amp_detail := 0.55
var amp_ridge := 26.0

## 这张图的景色参数：崖壁 / 内场 / 远处山脊 / 噪声淡出区间。
## 来自地图文件（MapDef.scenery），没给就用 MapScenery 的默认值。
var scenery: MapScenery = null

var _n_large: FastNoiseLite
var _n_medium: FastNoiseLite
var _n_detail: FastNoiseLite


## 建一片跟着路线长的地形。
##
## p_path    = 路线（先有路线，才有地形）
## p_extent  = 覆盖的世界边长（米，以原点为中心）
## p_scenery = 景色参数（见 MapScenery）
## p_amps    = 起伏幅度（群系给，见 Biome.terrain_of）
func _init(p_seed: int = 20260901, p_path: TrackPath = null, p_extent: float = 1024.0,
		p_scenery: MapScenery = null, p_amps: Dictionary = {}) -> void:
	seed_value = p_seed
	path = p_path
	amp_large = float(p_amps.get("large", amp_large))
	amp_medium = float(p_amps.get("medium", amp_medium))
	amp_detail = float(p_amps.get("detail", amp_detail))
	amp_ridge = float(p_amps.get("ridge", amp_ridge))

	scenery = p_scenery if p_scenery != null else MapScenery.new()

	_n_large = FastNoiseLite.new()
	_n_large.seed = p_seed
	_n_large.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_n_large.frequency = 0.0031
	_n_large.fractal_octaves = 4
	_n_large.fractal_lacunarity = 2.1
	_n_large.fractal_gain = 0.5

	_n_medium = FastNoiseLite.new()
	_n_medium.seed = p_seed + 1337
	_n_medium.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_n_medium.frequency = 0.0135
	_n_medium.fractal_octaves = 3

	_n_detail = FastNoiseLite.new()
	_n_detail.seed = p_seed + 4242
	_n_detail.noise_type = FastNoiseLite.TYPE_VALUE
	_n_detail.frequency = 0.085

	if p_path != null:
		route = RouteField.build(p_path, p_extent)


## 地面高度（米）：路线骨架 + 自然噪声。
##
## 这是世界生成真正用的那个函数：路面、碰撞、小地图、道具都看它。
func base_height(x: float, z: float) -> float:
	if route == null:
		return natural_height(x, z)
	var sc := scenery
	var s := route.sample(x, z)
	var d := s.x
	var h := s.y
	# 路面边缘在哪儿：崖壁 / 内场 / 噪声淡出都得从**边缘**往外算。
	# 这些距离原来全是按 4 m 半宽写的常数，外置赛道的路有 12~36 m 宽 ——
	# 不跟着挪的话，崖壁会直接开在路面底下，路肩一踩就是十几米高的坎。
	var hw := maxf(route.sample_hw(x, z), TrackPath.ROAD_HALF_WIDTH)
	var margin := hw + 2.0
	var fade := smoothstep(maxf(sc.noise_fade_start, margin), sc.noise_fade_end, d)
	h += _n_large.get_noise_2d(x, z) * amp_large * fade
	h += _n_medium.get_noise_2d(x, z) * amp_medium * fade
	h += _n_detail.get_noise_2d(x, z) * amp_detail
	if s.z > 0.5:
		# 外侧：崖壁 + 远处山脊
		var c0 := maxf(sc.cliff_start, margin)
		h += sc.cliff_height * smoothstep(c0, c0 + (sc.cliff_end - sc.cliff_start), d)
		h += sc.ridge_height * (amp_ridge / 26.0) * smoothstep(sc.ridge_start, sc.ridge_end, d)
	else:
		# 内侧：内场缓缓下沉
		var f0 := maxf(sc.infield_start, margin)
		h -= sc.infield_drop * smoothstep(f0, f0 + (sc.infield_end - sc.infield_start), d)
	return h


## 「没有这条路的话，这儿的地面该有多高」—— 只有噪声，没有路线骨架。
##
## 门禁用它当**自然地形**的基准（见 tools/test_track.gd 的路基形态那一段）。
func natural_height(x: float, z: float) -> float:
	var h := _n_large.get_noise_2d(x, z) * amp_large
	h += _n_medium.get_noise_2d(x, z) * amp_medium
	h += _n_detail.get_noise_2d(x, z) * amp_detail
	return h
