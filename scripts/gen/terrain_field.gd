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

## 景色的默认参数（地图配置可以逐张覆盖）
const DEFAULT_SCENERY := {
	"cliff_start": 20.0,      ## 离路中心多远开始起坡（路面半宽 4 + 过渡带 15 = 19）
	"cliff_end": 62.0,        ## 到多远爬到崖顶
	"cliff_height": 13.0,     ## 崖顶比路面高多少（米）
	"ridge_start": 150.0,     ## 远处山脊从离路多远开始抬（米）
	"ridge_end": 330.0,       ## 到多远抬满
	"ridge_height": 26.0,     ## 远处山脊比路面高多少（米）
	"infield_start": 18.0,    ## 内场从离路多远开始下沉
	"infield_end": 90.0,      ## 到多远沉满
	"infield_drop": 4.0,      ## 内场比路面低多少（米）
	"noise_fade_start": 15.0, ## 离路多远开始叠自然噪声（过渡带末端）
	"noise_fade_end": 60.0,   ## 到多远叠满
}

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

# 场景参数（来自 DEFAULT_SCENERY + 地图配置覆盖）
var cliff_start := 20.0
var cliff_end := 62.0
var cliff_height := 13.0
var ridge_start := 150.0
var ridge_end := 330.0
var ridge_height := 26.0
var infield_start := 18.0
var infield_end := 90.0
var infield_drop := 4.0
var noise_fade_start := 15.0
var noise_fade_end := 60.0

var _n_large: FastNoiseLite
var _n_medium: FastNoiseLite
var _n_detail: FastNoiseLite


## 建一片跟着路线长的地形。
##
## p_path    = 路线（先有路线，才有地形）
## p_extent  = 覆盖的世界边长（米，以原点为中心）
## p_scenery = 景色参数（见 DEFAULT_SCENERY）
## p_amps    = 起伏幅度（群系给，见 Biome.terrain_of）
func _init(p_seed: int = 20260901, p_path: TrackPath = null, p_extent: float = 1024.0,
		p_scenery: Dictionary = {}, p_amps: Dictionary = {}) -> void:
	seed_value = p_seed
	path = p_path
	amp_large = float(p_amps.get("large", amp_large))
	amp_medium = float(p_amps.get("medium", amp_medium))
	amp_detail = float(p_amps.get("detail", amp_detail))
	amp_ridge = float(p_amps.get("ridge", amp_ridge))

	var sc := DEFAULT_SCENERY.duplicate()
	for k: String in p_scenery:
		sc[k] = p_scenery[k]
	cliff_start = float(sc["cliff_start"])
	cliff_end = float(sc["cliff_end"])
	cliff_height = float(sc["cliff_height"])
	ridge_start = float(sc["ridge_start"])
	ridge_end = float(sc["ridge_end"])
	ridge_height = float(sc["ridge_height"])
	infield_start = float(sc["infield_start"])
	infield_end = float(sc["infield_end"])
	infield_drop = float(sc["infield_drop"])
	noise_fade_start = float(sc["noise_fade_start"])
	noise_fade_end = float(sc["noise_fade_end"])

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
	var s := route.sample(x, z)
	var d := s.x
	var h := s.y
	var fade := smoothstep(noise_fade_start, noise_fade_end, d)
	h += _n_large.get_noise_2d(x, z) * amp_large * fade
	h += _n_medium.get_noise_2d(x, z) * amp_medium * fade
	h += _n_detail.get_noise_2d(x, z) * amp_detail
	if s.z > 0.5:
		# 外侧：崖壁 + 远处山脊
		h += cliff_height * smoothstep(cliff_start, cliff_end, d)
		h += ridge_height * (amp_ridge / 26.0) * smoothstep(ridge_start, ridge_end, d)
	else:
		# 内侧：内场缓缓下沉
		h -= infield_drop * smoothstep(infield_start, infield_end, d)
	return h


## 「没有这条路的话，这儿的地面该有多高」—— 只有噪声，没有路线骨架。
##
## 门禁用它当**自然地形**的基准（见 tools/test_track.gd 的路基形态那一段）。
func natural_height(x: float, z: float) -> float:
	var h := _n_large.get_noise_2d(x, z) * amp_large
	h += _n_medium.get_noise_2d(x, z) * amp_medium
	h += _n_detail.get_noise_2d(x, z) * amp_detail
	return h
