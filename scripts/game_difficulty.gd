class_name GameDifficulty
extends RefCounted
## 难度档位表：每一档 = AI 的驾驶参数（直线极速上限 + 弯道安全系数 + 轮胎）。
##
## 为什么难度只动 AI、不动玩家车：
##   玩家车极速 47 m/s，AI 默认上限 26 m/s —— 玩家车本来就占优，
##   「自己开得爽」是这个游戏的核心。难度天然就是「对手强度」这条轴。
##   要动玩家车的话，出生贴合 / 车辆稳定性 / AI 限速模型三套物理门禁
##   全得跟着重新校准，代价和收益不成比例。
##
## 三档的圈速（沙漠图实测，走全部分叉，见 tools/test_ai_safety.gd 的「难度档位验收」）：
##   简单 ≈ 55 s   中等 ≈ 44 s   困难 ≈ 42 s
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
