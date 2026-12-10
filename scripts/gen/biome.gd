class_name Biome
extends RefCounted
## 地图「皮肤」：一张图长什么样。
##
## 以前所有地图都是同一片沙漠 —— 同一套沙地贴图、同一片天空、同一批仙人掌，
## 只有赛道形状在变。现在把「外观」抽成一张表（THEMES），
## 地图配置里写一行 "theme": "snow" 就能换一身皮：
##   地面 / 路面贴图、顶点色调、天空与雾、太阳、扬尘颜色、胎痕颜色、
##   道具种类、地形起伏幅度 —— 全部由群系决定。
##
## 刻意**不动赛道几何**：路怎么走是 TrackPath 的事，群系只管「这片地长什么样」。
## 两件事分开，改群系不会把赛道搞坏，改赛道也不会把皮肤弄花。
##
## 加一个新群系 = 在 THEMES 里加一行 + 在 TextureGen 里加对应的贴图，
## 剩下的（材质、道具、环境光）都是查表，不用改别的地方。

const DESERT := "desert"   ## 沙漠：原有那张图的样子
const MESA := "mesa"       ## 红岩：赤色岩层 + 高耸的红崖
const SNOW := "snow"       ## 雪原：白雪 + 冷杉 + 灰白天空
const MEADOW := "meadow"   ## 草原：草地 + 松林 + 湿润的绿调


## 全部群系。
##
## 字段说明：
##   ground / road    地面、路面用哪套贴图（对应 TextureGen 的 *_set）
##   ground_scale     地面贴图每米重复的块数（越大纹理越碎）
##   road_scale       路面贴图每米重复的块数
##   vertex_low/high  地形顶点色：低处 / 高处的色偏（主色还是贴图给）
##   shoulder / edge  路肩碎石带、赛道边线的颜色
##   road_rough       路面粗糙度（被碾实的路面更光）
##   ground_rough     地面粗糙度
##   specular         高光强度
##   detail           细节法线强度
##   dust             车轮扬尘的颜色
##   tire             胎痕的颜色
##   props            这片地上撒什么（见 PropFactory.prop_types）
##   terrain          地形起伏幅度（见 TerrainField）
##                    ⚠️ 里面的 "ridge" 现在只是**山脊高度的缩放系数**：
##                    外圈山改成从路线的外包络长出来（见 RouteField），
##                    不再是「按世界原点半径长的山」
##   env              天空、雾、太阳（见 MainGame._build_environment）
##                    sky_top / sky_horizon / sky_curve / ground_* 只给 --procsky 的程序化天空用；
##                    atm_* / sky_ground / cumulus_coverage / cirrus_coverage 给 Sky3D 天空着色器用。
const THEMES := {
	DESERT: {
		"id": DESERT,
		"ground": "sand", "road": "dirt",
		"ground_scale": 0.08, "road_scale": 0.12,
		"vertex_low": Color(0.98, 0.92, 0.84), "vertex_high": Color(0.80, 0.82, 0.90),
		"shoulder": Color(0.80, 0.75, 0.60), "edge": Color(0.96, 0.42, 0.07),
		"road_rough": 0.86, "ground_rough": 0.97, "specular": 0.08, "detail": 0.50,
		"dust": Color(0.86, 0.74, 0.54, 0.26), "tire": Color(0.115, 0.075, 0.048),
		"props": ["rocks", "cacti"],
		"terrain": {"large": 15.0, "medium": 3.4, "detail": 0.55, "ridge": 26.0},
		"env": {
			"sky_top": Color(0.22, 0.40, 0.72), "sky_horizon": Color(0.88, 0.78, 0.60),
			"ground_horizon": Color(0.84, 0.72, 0.54), "ground_bottom": Color(0.38, 0.31, 0.24),
			"sun_color": Color(1.0, 0.95, 0.86), "sun_energy": 1.35,
			"sun_angle": Vector3(-46.0, -128.0, 0.0), "ambient": 0.95,
			"fog_color": Color(0.87, 0.79, 0.64), "fog_density": 0.0013, "fog_scatter": 0.4,
			"vol_albedo": Color(0.90, 0.82, 0.68), "vol_density": 0.004,
			"atm_day_tint": Color(0.88, 0.93, 1.0), "atm_horizon_light_tint": Color(1.0, 0.80, 0.58),
			"atm_thickness": 0.9, "atm_turbidity": 0.0012, "atm_darkness": 0.45,
			"sky_ground": Color(0.84, 0.72, 0.54),
			"cumulus_coverage": 0.35, "cirrus_coverage": 0.35,
		},
	},
	MESA: {
		"id": MESA,
		"ground": "redrock", "road": "red_dirt",
		"ground_scale": 0.07, "road_scale": 0.12,
		"vertex_low": Color(1.00, 0.86, 0.74), "vertex_high": Color(0.84, 0.62, 0.52),
		"shoulder": Color(0.72, 0.46, 0.34), "edge": Color(0.96, 0.42, 0.07),
		"road_rough": 0.88, "ground_rough": 0.95, "specular": 0.07, "detail": 0.55,
		"dust": Color(0.80, 0.52, 0.36, 0.26), "tire": Color(0.14, 0.07, 0.05),
		"props": ["redrocks", "boulders"],
		"terrain": {"large": 10.0, "medium": 2.6, "detail": 0.50, "ridge": 32.0},
		"env": {
			"sky_top": Color(0.20, 0.36, 0.68), "sky_horizon": Color(0.92, 0.72, 0.52),
			"sky_curve": 0.32,
			"ground_horizon": Color(0.78, 0.48, 0.34), "ground_bottom": Color(0.34, 0.20, 0.16),
			"sun_color": Color(1.0, 0.88, 0.74), "sun_energy": 1.40,
			"sun_angle": Vector3(-52.0, -104.0, 0.0), "ambient": 0.90,
			"fog_color": Color(0.86, 0.66, 0.52), "fog_density": 0.0016, "fog_scatter": 0.45,
			"vol_albedo": Color(0.90, 0.70, 0.55), "vol_density": 0.005,
			"atm_day_tint": Color(0.92, 0.93, 0.98), "atm_horizon_light_tint": Color(1.0, 0.72, 0.50),
			"atm_thickness": 0.8, "atm_turbidity": 0.002, "atm_darkness": 0.45,
			"sky_ground": Color(0.78, 0.48, 0.34),
			"cumulus_coverage": 0.30, "cirrus_coverage": 0.40,
		},
	},
	SNOW: {
		"id": SNOW,
		"ground": "snow", "road": "snow_road",
		"ground_scale": 0.06, "road_scale": 0.10,
		"vertex_low": Color(0.97, 0.99, 1.00), "vertex_high": Color(0.80, 0.87, 1.00),
		"shoulder": Color(0.88, 0.92, 0.98), "edge": Color(0.98, 0.48, 0.08),
		"road_rough": 0.72, "ground_rough": 0.90, "specular": 0.12, "detail": 0.40,
		"dust": Color(0.95, 0.97, 1.00, 0.30), "tire": Color(0.30, 0.36, 0.46),
		"props": ["pines", "snowrocks"],
		"terrain": {"large": 16.0, "medium": 4.2, "detail": 0.70, "ridge": 28.0},
		"env": {
			"sky_top": Color(0.28, 0.45, 0.75), "sky_horizon": Color(0.88, 0.92, 0.98),
			"ground_horizon": Color(0.86, 0.90, 0.96), "ground_bottom": Color(0.70, 0.76, 0.86),
			"sun_color": Color(0.92, 0.95, 1.00), "sun_energy": 1.25,
			"sun_angle": Vector3(-40.0, -142.0, 0.0), "ambient": 1.05,
			"fog_color": Color(0.86, 0.91, 0.98), "fog_density": 0.0022, "fog_scatter": 0.50,
			"vol_albedo": Color(0.92, 0.95, 1.00), "vol_density": 0.008,
			"atm_day_tint": Color(0.82, 0.90, 1.0), "atm_horizon_light_tint": Color(0.90, 0.94, 1.0),
			"atm_thickness": 0.7, "atm_turbidity": 0.0008, "atm_darkness": 0.5,
			"sky_ground": Color(0.86, 0.90, 0.96),
			"cumulus_coverage": 0.55, "cirrus_coverage": 0.30,
		},
	},
	MEADOW: {
		"id": MEADOW,
		"ground": "grass", "road": "dirt",
		"ground_scale": 0.10, "road_scale": 0.12,
		"vertex_low": Color(0.94, 1.00, 0.88), "vertex_high": Color(0.72, 0.86, 0.70),
		"shoulder": Color(0.66, 0.62, 0.42), "edge": Color(0.96, 0.42, 0.07),
		"road_rough": 0.84, "ground_rough": 0.96, "specular": 0.09, "detail": 0.50,
		"dust": Color(0.66, 0.56, 0.38, 0.24), "tire": Color(0.10, 0.08, 0.05),
		"props": ["pines", "bushes", "rocks"],
		"terrain": {"large": 12.0, "medium": 3.2, "detail": 0.60, "ridge": 26.0},
		"env": {
			"sky_top": Color(0.24, 0.46, 0.78), "sky_horizon": Color(0.84, 0.88, 0.80),
			"ground_horizon": Color(0.62, 0.70, 0.48), "ground_bottom": Color(0.24, 0.30, 0.20),
			"sun_color": Color(1.0, 0.97, 0.88), "sun_energy": 1.30,
			"sun_angle": Vector3(-48.0, -118.0, 0.0), "ambient": 0.95,
			"fog_color": Color(0.80, 0.86, 0.74), "fog_density": 0.0015, "fog_scatter": 0.35,
			"vol_albedo": Color(0.86, 0.90, 0.78), "vol_density": 0.005,
			"atm_day_tint": Color(0.84, 0.93, 0.98), "atm_horizon_light_tint": Color(0.88, 0.95, 0.86),
			"atm_thickness": 0.7, "atm_turbidity": 0.0012, "atm_darkness": 0.5,
			"sky_ground": Color(0.62, 0.70, 0.48),
			"cumulus_coverage": 0.50, "cirrus_coverage": 0.50,
		},
	},
}


## 取一个群系。未知 id 回落到沙漠（跟地图 id 的处理一致）。
static func get_theme(id: String) -> Dictionary:
	if THEMES.has(id):
		return THEMES[id]
	push_warning("Biome：未知群系 %s，回落到 %s" % [id, DESERT])
	return THEMES[DESERT]


## 群系里的道具清单（PropFactory 用）
static func props_of(id: String) -> Array:
	return get_theme(id).get("props", [])


## 群系的地形起伏幅度（TerrainField 用）
static func terrain_of(id: String) -> Dictionary:
	return get_theme(id).get("terrain", {})


## 群系的环境光参数（MainGame._build_environment 用）
static func env_of(id: String) -> Dictionary:
	return get_theme(id).get("env", {})
