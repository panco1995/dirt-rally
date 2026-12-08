class_name TerrainField
extends RefCounted
## 地形高度场：多倍频噪声叠加 + 外圈山脊。赛道压平由 TrackPath 叠加完成。

var seed_value: int = 0
var _n_large: FastNoiseLite
var _n_medium: FastNoiseLite
var _n_detail: FastNoiseLite
var _n_ridge: FastNoiseLite

## 外圈山脊的几何。由地图配置传入（见 GameMenu.MAPS），不是硬编码。
## 山脊的作用是「把赛道围在盆地边缘」：赛道外面先有一段缓坡，
## 再往外才隆起成山，这样玩家有视野、也不会开到世界边界。
var rim_start := 126.0   ## 从哪个半径开始隆起（米）
var rim_width := 70.0    ## 隆起完成需要多宽（米）

## 起伏幅度。沙漠 / 红岩 / 雪原 / 草原的地形不一样高：
##   large   大尺度起伏（沙丘 / 山脊），决定赛道有没有大坡
##   medium  中尺度（碎石坡、树丛起伏）
##   detail  小尺度（表面颗粒）
##   ridge   外圈山脊的高度
## 由群系给（见 Biome.terrain_of），不给就用沙漠那组默认值。
var amp_large := 15.0
var amp_medium := 3.4
var amp_detail := 0.55
var amp_ridge := 26.0


func _init(p_seed: int = 20260901, p_rim_start: float = 126.0, p_rim_width: float = 70.0,
		p_amps: Dictionary = {}) -> void:
	seed_value = p_seed
	rim_start = p_rim_start
	rim_width = p_rim_width
	amp_large = float(p_amps.get("large", amp_large))
	amp_medium = float(p_amps.get("medium", amp_medium))
	amp_detail = float(p_amps.get("detail", amp_detail))
	amp_ridge = float(p_amps.get("ridge", amp_ridge))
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

	_n_ridge = FastNoiseLite.new()
	_n_ridge.seed = p_seed + 999
	_n_ridge.noise_type = FastNoiseLite.TYPE_SIMPLEX
	_n_ridge.frequency = 0.0055
	_n_ridge.fractal_octaves = 3


## 基础高度（米）
func base_height(x: float, z: float) -> float:
	var h := _n_large.get_noise_2d(x, z) * amp_large
	h += _n_medium.get_noise_2d(x, z) * amp_medium
	h += _n_detail.get_noise_2d(x, z) * amp_detail
	# 外圈隆起的山地，把赛道围在盆地边缘。
	# 用平滑起伏而非脊状噪声，否则山脊会形成刀锋般的细长尖刺，远看像渲染瑕疵
	var ridge := _n_ridge.get_noise_2d(x, z) * 0.5 + 0.5
	var dist := sqrt(x * x + z * z)
	var rim := clampf((dist - rim_start) / maxf(rim_width, 1.0), 0.0, 1.0)
	h += ridge * ridge * amp_ridge * rim
	return h
