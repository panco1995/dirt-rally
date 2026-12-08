class_name GameDifficulty
extends RefCounted
## 难度档位表：每一档 = AI 的驾驶参数（直线极速上限 + 弯道安全系数 + 轮胎）。
##
## 为什么难度只动 AI、不动玩家车：
##   玩家车极速 38.5 m/s，AI 默认上限 26 m/s —— 玩家车本来就占优，
##   「自己开得爽」是这个游戏的核心。难度天然就是「对手强度」这条轴。
##   要动玩家车的话，出生贴合 / 车辆稳定性 / AI 限速模型三套物理门禁
##   全得跟着重新校准，代价和收益不成比例。
##
## 三档的圈速（沙漠图实测，走全部分叉，见 tools/test_ai_safety.gd 的「难度档位验收」）：
##   简单 ≈ 60 s   中等 ≈ 48 s   困难 ≈ 45 s
##
## 调参是量出来的，不是拍的。三条实测结论决定了怎么调：
##
##   1) 直线极速上限到 28 m/s 就饱和了 —— 再给到 36 m/s 圈速也不变。
##      速度剖面的**弯道限速**说了算，直线极速只在很少的直道段起作用。
##      所以「给 AI 更高的极速上限」这条最直觉的路子基本没用。
##
##   2) 安全系数单独只能拉开 19% 的圈速差（0.60→60 s，0.85→48 s），
##      往上推过 1.0 反而更慢：AI 开始打滑（侧滑角 8.9°），丢的时间比省的多。
##      所以「把安全系数调大」也不是无脑可行的。
##
##   3) 真正能把 AI 压到 45 s 的是**换更好的轮胎**：弯速 ∝ √(横向能力)，
##      而横向能力由 grip 决定（a_lat = grip × 9.8 × 0.86）。
##      困难档给对手 grip 1.55（横向 1.34 g）配安全系数 0.95，实测 44.9 s。
##      再高（grip 1.75 / 安全系数 0.90）AI 反而打滑、掉出赛道要救援，圈速更慢。
##
## grip 和 max_lateral_accel 必须**同步**改（car.gd 的注释写明了）：
## AI 的弯道限速公式直接用 max_lateral_accel，不同步的话 AI 会按旧能力限速，
## 在新能力下显得过于保守 —— 等于白改抓地。

enum Level { EASY, NORMAL, HARD }

## 每档：
##   label           菜单里显示的名字（i18n key）
##   ai_max_speed    AI 的直线极速上限 (m/s)
##   ai_safety       AI 弯道限速的安全系数（越小越保守，给车辆留余量）
##   ai_spread       同一档里第 i 台 AI 比第 0 台快多少 (m/s)，
##                   避免三台 AI 速度完全一样、挤在同一条线上
##   ai_grip         AI 车的轮胎摩擦系数
##   ai_lat_accel    AI 车的横向能力上限 (m/s²)，必须跟 ai_grip 对得上
##   ai_brake_decel  AI 车的制动减速度上限 (m/s²)，也跟轮胎有关
const TIERS := {
	Level.EASY: {
		"label": "difficulty.easy",
		"ai_max_speed": 20.0, "ai_safety": 0.60, "ai_spread": 0.8,
		"ai_grip": RallyCar.DEFAULT_GRIP, "ai_lat_accel": 11.7, "ai_brake_decel": 11.7,
	},
	Level.NORMAL: {
		"label": "difficulty.normal",
		"ai_max_speed": 26.0, "ai_safety": 0.85, "ai_spread": 1.0,
		"ai_grip": RallyCar.DEFAULT_GRIP, "ai_lat_accel": 11.7, "ai_brake_decel": 11.7,
	},
	Level.HARD: {
		"label": "difficulty.hard",
		"ai_max_speed": 32.0, "ai_safety": 0.95, "ai_spread": 1.2,
		"ai_grip": 1.55, "ai_lat_accel": 13.1, "ai_brake_decel": 12.6,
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
