class_name GameDifficulty
extends RefCounted
## 难度档位表：每一档 = AI 的驾驶参数（直线极速上限 + 弯道安全系数 + 轮胎）。
##
## 为什么难度只动 AI、不动玩家车：
##   默认调教下玩家车极速 36.5 m/s，AI 中等档上限 20.2 m/s —— 玩家车本来就占优，
##   「自己开得爽」是这个游戏的核心。难度天然就是「对手强度」这条轴。
##   要动玩家车的话，出生贴合 / 车辆稳定性 / AI 限速模型三套物理门禁
##   全得跟着重新校准，代价和收益不成比例。
##
## 三档的圈速（沙漠图实测，走全部分叉，见 tools/test_ai_safety.gd 的「难度档位验收」）：
##   简单 ≈ 67 s   中等 ≈ 52 s   困难 ≈ 48 s
##   （这是**默认调教（街机）**下的数；换调教会整体平移 —— AI 的能力跟着车的能力走）
##
## 调参是量出来的，不是拍的。扫描表在 tools/tune_ai_tier.gd
## （make tune_ai_tier 跑：极速上限 × 安全系数 × grip 的全表）。
##
## **换 GEVP 之后结论全变了**，旧版（自研街机物理）那三条已经不成立：
##
##   1) 旧结论「直线极速上限到 28 m/s 就饱和，再给到 36 m/s 圈速也不变」——
##      现在**不成立**。GEVP 的横向极限比旧物理高，直道多给 4 m/s 圈速就掉 2 s。
##      而且直道极速是**峰值侧滑角的主要来源**：进弯速度高，轮胎就咬不住。
##      实测同样安全系数 0.85：极速 26 m/s → 峰值侧滑 11.6°，32 m/s → 23.9°。
##      所以「给 AI 更高的极速上限」现在是最容易把 AI 开进打滑区的路。
##
##   2) 安全系数和极速上限是**互相抵消**的一对：极速 +2 m/s 和安全系数 -0.05
##      大致等价。真正决定难度的是「进弯速度」，不是某一个参数。
##
##   3) 轮胎 grip 仍然是有效的难度轴：横向能力 ∝ grip，弯速 ∝ √(grip)，
##      而且好胎还能**降低**峰值侧滑角（grip 1.06 / 极速 28 / 安全系数 0.95
##      → 41.2 s / 13.1°，比同参数 grip 1.00 的 14.6° 更稳）。
##
## grip 和 max_lateral_accel 必须**同步**改（car.gd 的注释写明了）：
## AI 的弯道限速公式直接用 max_lateral_accel，不同步的话 AI 会按旧能力限速，
## 在新能力下显得过于保守 —— 等于白改抓地。
## 基准值（grip = 1.0 实测）：a_lat = 16.0 m/s²，a_brake = 10.0 m/s²。

enum Level { EASY, NORMAL, HARD }

## 难度档的数值是**相对量**：这里写的是「漂移调教那台车」的绝对值，
## 实际生效时按**玩家选的那套引擎调教**的实测能力等比缩放
## （见 ai_max_speed_ratio / ai_lat_accel_ratio / ai_brake_decel_ratio）。
##
## 为什么不能继续写死绝对值：玩家可以选任何一套调教，车的能力差很远
## （漂移调教极速 47 m/s，拟真调教只有 43.8 m/s、横向极限也低一截）。
## AI 拿漂移调教的旧数字去限速，就会「按错的车能力开」——
## 要么在拟真调教里狂打滑，要么在街机调教里慢得像在爬。
##
## 基准（漂移调教实测值）：
##   极速 47.0 m/s、横向 16.0 m/s²、制动 10.0 m/s²
const REFERENCE_TOP_SPEED := 47.0
const REFERENCE_LAT_ACCEL := 16.0
const REFERENCE_BRAKE_DECEL := 10.0

## 每档：
##   label           菜单里显示的名字（i18n key）
##   ai_max_speed    AI 的直线极速上限 (m/s)
##   ai_safety       AI 弯道限速的安全系数（越小越保守，给车辆留余量）
##   ai_spread       同一档里第 i 台 AI 比第 0 台快多少 (m/s)，
##                   避免三台 AI 速度完全一样、挤在同一条线上
##   ai_grip         AI 车的轮胎摩擦**倍率**（1.0 = 泥土基准，见 RallyCar.DIRT_FRICTION）
##   ai_lat_accel    AI 车的横向能力上限 (m/s²)，必须跟 ai_grip 对得上
##   ai_brake_decel  AI 车的制动减速度上限 (m/s²)，也跟轮胎有关
const TIERS := {
	Level.EASY: {
		"label": "difficulty.easy",
		"ai_max_speed": 20.0, "ai_safety": 0.60, "ai_spread": 0.8,
		"ai_grip": 0.95, "ai_lat_accel": 15.2, "ai_brake_decel": 9.5,
	},
	Level.NORMAL: {
		"label": "difficulty.normal",
		"ai_max_speed": 26.0, "ai_safety": 0.85, "ai_spread": 1.0,
		"ai_grip": RallyCar.DEFAULT_GRIP, "ai_lat_accel": 16.0, "ai_brake_decel": 10.0,
	},
	Level.HARD: {
		"label": "difficulty.hard",
		"ai_max_speed": 28.0, "ai_safety": 0.90, "ai_spread": 1.0,
		"ai_grip": 1.06, "ai_lat_accel": 17.0, "ai_brake_decel": 10.6,
	},
}


## 档位数量
static func count() -> int:
	return TIERS.size()


## 取一档的配置；越界 / 未知档位一律回落到中等
static func tier(level: int) -> Dictionary:
	return TIERS.get(level, TIERS[Level.NORMAL])


## 菜单里显示的名字（i18n key）
static func label_key(level: int) -> String:
	return str(tier(level)["label"])


## AI 的直线极速上限 (m/s)
static func ai_max_speed(level: int) -> float:
	return float(tier(level)["ai_max_speed"])


## AI 的弯道安全系数
static func ai_safety(level: int) -> float:
	return float(tier(level)["ai_safety"])


## 同一档里 AI 之间的速度差 (m/s)
static func ai_spread(level: int) -> float:
	return float(tier(level)["ai_spread"])


## AI 车的轮胎摩擦系数
static func ai_grip(level: int) -> float:
	return float(tier(level)["ai_grip"])


## AI 车的横向能力上限 (m/s²)。跟 ai_grip 配套，别单独改。
static func ai_lat_accel(level: int) -> float:
	return float(tier(level)["ai_lat_accel"])


## AI 车的制动减速度上限 (m/s²)。跟 ai_grip 配套，别单独改。
static func ai_brake_decel(level: int) -> float:
	return float(tier(level)["ai_brake_decel"])


## AI 直线极速上限相对**这套调教**自身极速的倍率。
##
## 调教换了（街机 / 拟真…）车的能力差很远，绝对值不能照抄，
## 所以难度只给倍率，绝对值由调教自己的实测能力决定。
static func ai_max_speed_ratio(level: int) -> float:
	return float(tier(level)["ai_max_speed"]) / REFERENCE_TOP_SPEED


## AI 横向能力相对这套调教实测横向极限的倍率
static func ai_lat_accel_ratio(level: int) -> float:
	return float(tier(level)["ai_lat_accel"]) / REFERENCE_LAT_ACCEL


## AI 制动能力相对这套调教实测制动极限的倍率
static func ai_brake_decel_ratio(level: int) -> float:
	return float(tier(level)["ai_brake_decel"]) / REFERENCE_BRAKE_DECEL


## 同一档里 AI 之间的速度差（相对这套调教的极速）
static func ai_spread_ratio(level: int) -> float:
	return float(tier(level)["ai_spread"]) / REFERENCE_TOP_SPEED
