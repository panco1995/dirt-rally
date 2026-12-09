# GEVP —— Godot Easy Vehicle Physics（vendored）

来源：<https://github.com/DAShoe1/Godot-Easy-Vehicle-Physics>（MIT，见 `LICENSE`）
作者 David Shoemaker，代码部分来自 Dechode 的 Godot Advanced Vehicle 与
SERIES: Driving Simulator Workshop。

本目录只放了**用得上的两个脚本**：

| 文件 | 作用 |
|---|---|
| `scripts/vehicle.gd` | 车辆主体（`class_name Vehicle`，继承 `RigidBody3D`）：射线悬挂、刷子轮胎模型、变速箱 / 离合 / 扭矩曲线、ABS / TCS / 稳定辅助、空气阻力 |
| `scripts/wheel.gd` | 单个轮子（`class_name Wheel`，继承 `RayCast3D`）：悬挂弹簧 + 阻尼 + 防倾杆 + 轮胎力 |

上游的示例场景（Kenney 车模、demo_arcade / simcade / monster_truck / drift）
**没有** vendored 进来 —— 本项目的车模、赛道、AI 全是自己那套，
只借用物理内核。示例场景里的参数被搬进了 `scripts/gen/car_factory.gd`
的 `_apply_drift_preset()`，作为本项目的调校起点。

## 本地补丁

上游代码原样能用，但有两处会直接踩到本项目的坑，已就地改掉并标注
「本地补丁」：

1. **`scripts/wheel.gd` —— 路面识别的回退**
   原版把碰撞体的**第一个 group** 直接当成路面类型，查不到字典就崩。
   本项目的地形 `StaticBody3D` 一个 group 都没有，参赛车在 `race_cars` 组，
   道具在别的碰撞层 —— 原版写法要么永远取不到路面，要么拿 `race_cars`
   去查字典直接报错。改成：只认 `tire_stiffnesses` 里有的路面名，
   一个都不认识就保持当前路面不变。

2. **`scripts/vehicle.gd` —— 制动力的基准路面**
   原版把基准路面写死成 `"Road"`。本项目整张图只有一种路面（泥土），
   字典里没有 `"Road"` 会退化成摩擦系数 1.0，制动力算出来偏小。
   改成用 `surface_default`（字典里的第一个键）。

## 约定

- **物理步频 ≥ 120 Hz**：射线悬挂的轮子要跟上，60 Hz 下轮子会「跳」。
  项目设置里 `physics/common/physics_ticks_per_second = 120`。
- **驾驶输入直接写 GEVP 的原生输入量**：`throttle_input` / `brake_input` /
  `steering_input` / `handbrake_input`。`steering_input > 0` = **左转**
  （与 GEVP 自带控制器 `vehicle_controllergd.gd` 一致）。
- **每台车一台**：GEVP 的车是 `RigidBody3D`，项目里由 `RallyCar`
  （`scripts/car.gd`）继承并叠加玩法层（驻车 / 复位 / 放置 / 扬尘 / 胎痕 / 撞击）。
