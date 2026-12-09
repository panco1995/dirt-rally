class_name Daylight
extends RefCounted
## 时间预设：一天里的四个时刻，各自配一套完整的光照。
##
## 为什么是「预设」而不是一个连续的时间轴：
##   连续滑块意味着每一帧都要重算色温、环境光、雾浓度、光照强度 ——
##   这些量之间不是线性关系，调出来的曲线很难看，而且没法用「一组配好的数值」验收。
##   四个固定档位则可以一档一档手调、逐张截图对比，定下来就永远是对的。
##
## 预设里存的是**要覆盖的键**，不是整张表：
##   每个群系（Biome.THEMES 的 "env"）有自己的配色，
##   时间预设只改「跟时刻有关」的那些量（太阳角度、光色、光强、大气、雾、云量），
##   群系特有的东西（路面颜色、扬尘色、地形）不动。
##
## 覆盖点是 main.gd 的 _build_environment()：拿 Biome.env_of(theme) 之后
## 叠一层本表，下游的天空材质 / 雾 / 太阳光全部自动跟着变。

## 档位数量
const COUNT := 4

## 每个时刻一组参数。
##
## 太阳角度（sun_pitch）的约定跟 Godot 的 DirectionalLight3D 一样：
##   rotation.x 为负 = 太阳在地平线以上（角度绝对值 = 太阳高度角）
##   rotation.x 为正 = 太阳落到地平线以下（夜间用的就是这个）
## 方位角沿用群系自己的 sun_angle.y（每张图的光位本来就不同，别抹平），
##   只有黄昏/夜间要翻 180°（太阳从对面落下）。
const PRESETS := [
	{
		"id": "dawn",
		"label": "time.dawn",
		"sun_pitch": -13.0,
		"azimuth_flip": false,
		"sun_color": Color(1.0, 0.82, 0.66),
		"sun_energy": 1.05,
		"ambient": 0.72,
		"atm_sun_intensity": 13.0,
		"atm_turbidity": 0.0015,
		"atm_darkness": 0.48,
		"atm_thickness": 0.92,
		# 天顶还是蓝的 —— 清晨只有地平线发暖。
		# 之前这里给的是浅粉，整片天空连着地面一起变成一个橙色，
		# 看起来像「末日滤镜」而不是早晨。
		"atm_day_tint": Color(0.70, 0.82, 1.00),
		"atm_horizon_light_tint": Color(1.00, 0.66, 0.44),
		"atm_night_tint": Color(0.10, 0.09, 0.14, 1.0),
		"sun_disk_color": Color(1.0, 0.82, 0.60),
		"sun_disk_intensity": 38.0,
		"cumulus_coverage": 0.50,
		"cumulus_intensity": 0.58,
		"cirrus_coverage": 0.45,
		"fog_color": Color(0.80, 0.68, 0.60),
		"fog_density": 0.0018,
		"fog_scatter": 0.50,
		"vol_albedo": Color(0.84, 0.74, 0.66),
		"vol_density": 0.006,
		"moon": false,
		"headlights": false,
		"preview": Color(0.86, 0.62, 0.44),
	},
	{
		"id": "noon",
		"label": "time.noon",
		"sun_pitch": -66.0,
		"azimuth_flip": false,
		"sun_color": Color(1.0, 0.96, 0.90),
		"sun_energy": 1.45,
		"ambient": 0.98,
		"atm_sun_intensity": 20.0,
		"atm_turbidity": 0.0010,
		"atm_darkness": 0.42,
		"atm_thickness": 0.80,
		"atm_day_tint": Color(0.84, 0.91, 1.00),
		"atm_horizon_light_tint": Color(1.00, 0.78, 0.55),
		"atm_night_tint": Color(0.0, 0.0, 0.0, 0.0),
		"sun_disk_color": Color(1.0, 0.95, 0.88),
		"sun_disk_intensity": 26.0,
		"cumulus_coverage": 0.50,
		"cumulus_intensity": 0.68,
		"cirrus_coverage": 0.40,
		"fog_color": Color(0.87, 0.79, 0.64),
		"fog_density": 0.0013,
		"fog_scatter": 0.40,
		"vol_albedo": Color(0.90, 0.82, 0.68),
		"vol_density": 0.004,
		"moon": false,
		"headlights": false,
		"preview": Color(0.55, 0.78, 0.95),
	},
	{
		"id": "dusk",
		"label": "time.dusk",
		"sun_pitch": -7.0,
		"azimuth_flip": true,
		"sun_color": Color(1.0, 0.68, 0.45),
		"sun_energy": 0.95,
		"ambient": 0.55,
		"atm_sun_intensity": 10.0,
		"atm_turbidity": 0.0019,
		"atm_darkness": 0.55,
		"atm_thickness": 1.00,
		# 同清晨：天顶留蓝，黄昏靠地平线那圈橙撑起来
		"atm_day_tint": Color(0.56, 0.68, 1.00),
		"atm_horizon_light_tint": Color(1.00, 0.52, 0.30),
		"atm_night_tint": Color(0.14, 0.10, 0.16, 1.0),
		"sun_disk_color": Color(1.0, 0.58, 0.32),
		"sun_disk_intensity": 44.0,
		"cumulus_coverage": 0.58,
		"cumulus_intensity": 0.52,
		"cirrus_coverage": 0.55,
		"fog_color": Color(0.68, 0.52, 0.48),
		"fog_density": 0.0021,
		"fog_scatter": 0.55,
		"vol_albedo": Color(0.76, 0.58, 0.52),
		"vol_density": 0.008,
		"moon": false,
		"headlights": false,
		"preview": Color(0.92, 0.42, 0.26),
	},
	{
		"id": "night",
		"label": "time.night",
		# 太阳压到地平线下 20°：着色器按「太阳有多低」决定星星的亮度
		# （angle_mult.z = -sun.y + 0.30），只压到 7° 的话星星只有四成亮，
		# 加上地平线的余晖，根本看不出来。
		"sun_pitch": 20.0,
		"azimuth_flip": true,
		"sun_color": Color(0.30, 0.38, 0.62),
		"sun_energy": 0.08,
		"ambient": 0.26,
		"atm_sun_intensity": 1.6,
		"atm_turbidity": 0.0008,
		"atm_darkness": 0.92,
		"atm_thickness": 0.85,
		"atm_day_tint": Color(0.10, 0.14, 0.28),
		"atm_horizon_light_tint": Color(0.20, 0.26, 0.46),
		"atm_night_tint": Color(0.07, 0.10, 0.19, 1.0),
		"sun_disk_color": Color(0, 0, 0),
		"sun_disk_intensity": 0.0,
		"moon_color": Color(0.88, 0.91, 1.00),
		"moon_size": 0.12,
		"atm_moon_mie_tint": Color(0.60, 0.68, 0.92),
		"atm_moon_mie_intensity": 0.22,
		# 银河 / 星点要提亮才看得见：着色器里 deep_space 会被 angle_mult.z（0.64）
		# 和 horizonBlend（越靠近地平线越接近 0）连乘两次，
		# 原始星图的亮度扛不住这两道衰减。
		"starmap_color": Color(1.40, 1.44, 1.60, 1.0),
		"star_field_color": Color(2.40, 2.45, 2.70),
		"cumulus_coverage": 0.30,
		"cumulus_intensity": 0.16,
		"cirrus_coverage": 0.25,
		"fog_color": Color(0.07, 0.10, 0.18),
		"fog_density": 0.0024,
		"fog_scatter": 0.30,
		"vol_albedo": Color(0.10, 0.13, 0.22),
		"vol_density": 0.008,
		"moon": true,
		"headlights": true,
		"preview": Color(0.16, 0.20, 0.34),
	},
]


## 档位数量
static func count() -> int:
	return PRESETS.size()


## 取一档的原始参数（不要直接改返回值 —— 它是共享表）
static func preset(idx: int) -> Dictionary:
	return PRESETS[clampi(idx, 0, PRESETS.size() - 1)]


## 这一档的 id（存盘用）
static func id_of(idx: int) -> String:
	return str(preset(idx)["id"])


## id → 下标。认不出来就回落到正午（白天是默认状态）
static func index_of(id: String) -> int:
	for i in PRESETS.size():
		if str(PRESETS[i]["id"]) == id:
			return i
	return 1


## 菜单里显示的名字（i18n key）
static func label_key(idx: int) -> String:
	return str(preset(idx)["label"])


## 菜单预览用的代表色（画在地图预览面板上，让人一眼看出选了哪个时刻）
static func preview_color(idx: int) -> Color:
	return preset(idx).get("preview", Color(0.5, 0.6, 0.7))


## 夜间档才需要月亮和车灯
static func has_moon(idx: int) -> bool:
	return bool(preset(idx).get("moon", false))


static func wants_headlights(idx: int) -> bool:
	return bool(preset(idx).get("headlights", false))


## 把时间预设叠到群系的 env 表上，返回**新的**字典。
##
## ⚠️ 必须深拷贝：Biome.env_of() 返回的是 THEMES 里那张共享表的引用，
## 直接改会污染群系表（换一张地图还带着上一张的时间设置）。
##
## 太阳角度：只改高度角（sun_pitch），方位角沿用群系的 ——
## 每张图的光位本来就不同（沙漠 -128°、雪原 -142°），那是美术的一部分，别抹平。
## 黄昏和夜间把方位角翻 180°，太阳从对面落下。
static func apply(env_cfg: Dictionary, idx: int) -> Dictionary:
	var p := preset(idx)
	var out := env_cfg.duplicate(true)

	var base_angle: Vector3 = env_cfg.get("sun_angle", Vector3(-46.0, -128.0, 0.0))
	var azimuth: float = base_angle.y + (180.0 if bool(p.get("azimuth_flip", false)) else 0.0)
	out["sun_angle"] = Vector3(float(p["sun_pitch"]), azimuth, base_angle.z)

	for key in ["sun_color", "sun_energy", "ambient", "atm_sun_intensity", "atm_turbidity",
			"atm_darkness", "atm_thickness", "atm_day_tint", "atm_horizon_light_tint",
			"atm_night_tint", "sun_disk_color", "sun_disk_intensity",
			"moon_color", "moon_size", "atm_moon_mie_tint", "atm_moon_mie_intensity",
			"starmap_color", "star_field_color",
			"cumulus_coverage", "cumulus_intensity", "cirrus_coverage",
			"fog_color", "fog_density", "fog_scatter",
			"vol_albedo", "vol_density"]:
		if p.has(key):
			out[key] = p[key]
	return out


## 夜间专用：月亮光的参数（位置由太阳反推，见 main.gd）
##
## 月亮必须排在太阳后面（priority 更低）—— 天空着色器把 **第一个**平行光
## 当太阳（LIGHT0_DIRECTION），第二个当月亮（LIGHT1_DIRECTION）。
## 顺序反了，月亮会变成天空里的太阳，日月就串位了。
const MOON_ENERGY := 0.42
const MOON_COLOR := Color(0.62, 0.70, 0.95)
const MOON_SHADOW := false
