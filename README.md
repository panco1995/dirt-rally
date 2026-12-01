# 越野狂飙 Dirt Rally

一款 **3D 越野竞速游戏**，用 Godot 4.7.2 + Jolt Physics 开发。
**全部美术资源由代码程序化生成**——没有任何外部图片 / 模型 / 音频文件，地形、赛道、贴图、车辆、道具、天空、音效全部在运行时算出来。

---

## 快速开始

```bash
# 用编辑器打开
/Applications/Godot.app/Contents/MacOS/Godot --path /Users/tm00013/race

# 直接运行
/Applications/Godot.app/Contents/MacOS/Godot --path /Users/tm00013/race
```

主场景：`res://scenes/main.tscn`（一个挂 `scripts/main.gd` 的 Node3D，其余全部运行时构建）。
启动后约 **30 秒**完成世界生成（分阶段显示加载文案），随后进入发车倒计时。

> 环境：Godot **4.7.2.stable**，渲染器 `mobile`，物理引擎 `Jolt Physics`，3D 抗锯齿 4x MSAA。

---

## 操作

| 按键 | 功能 |
|---|---|
| `W` / `↑` | 油门 |
| `S` / `↓` | 刹车（静止时倒车） |
| `A` `D` / `←` `→` | 转向 |
| `空格` | 手刹 |
| `R` | 复位到最近检查点 |
| `Enter` | 完赛后重新开始 |
| `H` | 隐藏 / 显示 HUD |

输入动作由 autoload `scripts/game_input.gd` 在运行时注册，不需要手写 `project.godot` 的 input 段。

## 玩法

- **3 圈计时赛**，赛道上一共 **10 个检查点**，必须**按顺序**通过（漏过一个就得绕回去重过）
- **3 台 AI 对手**：沿赛道路径点前视寻线 + 按曲率限速，倒计时结束统一起步
- HUD：圈数 / 本圈 / 最佳圈 / 总时间、实时名次（`P1/4`）、速度表 + 小地图（带北向标尺与车辆位置）
- 翻车后按 `R` 复位；AI 车翻车或卡死 4 秒会自动回正

---

## 技术架构

### 全程序化生成管线

```
TerrainField    多倍频噪声高度场 + 外圈山地
     ↓
TrackPath       环形控制点 → Catmull-Rom → 等距重采样（420 点 / 564.2 m）
     ↓
WorldGen        高度场 + 赛道压平 → 地形网格 + HeightMapShape3D 碰撞 + 小地图贴图
     ↓
TextureGen      沙地 / 泥土 / 岩石 / 轮胎 / 仙人掌 / 枯木 / 车漆 / 尘土（全部 FORMAT_RGBA8）
     ↓
MaterialLib     统一构建并缓存所有材质
     ↓
MeshBuilder     盒体 / 圆柱 / 形变球体 → 多材质 ArrayMesh
     ↓
PropFactory     岩石 / 仙人掌 / 枯木 / 灌木 / 旗阵 / 轮胎墙 / 路肩标柱（MultiMesh 批量）
     ↓
CarFactory      越野卡车网格 + VehicleWheel3D 物理 + 扬尘粒子
     ↓
EngineAudio     合成 PCM 循环 + pitch_scale 变调
```

**关键设计决策**

- **路面并入地形网格**，不再单独画 ribbon —— 保证可见路面与碰撞面完全同面，消除 6 cm 视觉错位和共边 1 px 漏缝。代价是必须靠 shader 按「到赛道距离」分色来区分路面与沙地。
- **距离场走 UV2 通道**：顶点色存高度明暗，`Mesh.ARRAY_TEX_UV2.x` 存「到最近赛道采样点的距离」，shader 据此平滑混合，避免多面片接缝。
- **地形碰撞用 `HeightMapShape3D`**（1 m 格）：Jolt 对高度场的查询远快于三角网格；可视网格与碰撞共用同一份高度数组。
- **轮胎外观跟随引擎真实接触点**：每物理帧按 `get_contact_point() + get_contact_normal() * WHEEL_RADIUS` 摆放，不用固定偏移（固定偏移会导致轮胎陷入地面）。
- **岩石形变用连续位移场**，不是逐顶点随机半径——后者会把相邻三角形撕开成 33:1 的细长尖刺。

### 目录结构

```
scenes/main.tscn              主场景
scripts/
  main.gd          世界构建流程 + 比赛流程 + 调试开关（599 行）
  car.gd           RallyCar：油门/刹车/转向/手刹、轮胎视觉、尘土
  ai_driver.gd     AI 寻线与限速 + 卡死自动救援
  hud.gd           速度表 / 小地图 / 圈数 / 名次 / 消息队列
  race_manager.gd  倒计时 → 逐圈计时 → 名次 → 完赛
  camera_rig.gd    跟随 / 侧视 / 俯视 三种机位
  engine_audio.gd  程序合成引擎音
  game_input.gd    运行时注册输入动作
  gen/
    terrain_field.gd  噪声高度场
    track_path.gd     赛道采样与最近点查询（空间哈希）
    world_gen.gd      地形网格 + 碰撞 + 小地图
    texture_gen.gd    全部程序化贴图
    material_lib.gd   材质集中管理
    mesh_builder.gd   网格拼装器
    car_factory.gd    车辆组装
    prop_factory.gd   道具与路侧设施
    terrain.gdshader  地形分色 shader
tools/                 回归测试与诊断脚本
```

**代码量**：16 个脚本 + 1 个 shader，共 **2678 行**（不含 tools/，tools 另有 896 行）。

---

## 赛道可读性设计

这是最近一轮的重点：玩家反馈「赛道和两边看起来没区别了」。

### 最终方案：从中心向外的四层色带 + 垂直参照

| 距中线 | 内容 | 作用 |
|---|---|---|
| 0 ~ 4.0 m | 深棕泥土路面 | 路面本体 |
| 4.5 ~ 5.5 m | **橙色连续边线**（1.0 m 宽） | 明确画出赛道内外边界 |
| 5.5 ~ 8.0 m | 浅色碎石路肩 | 缓冲区，柔和过渡 |
| > 8.0 m | 黄沙地 | 环境 |
| ±4.6 m | **白杆橙顶标柱**，每 4.03 m 一根（共 280 根） | 纵深参照，弯道走向一眼可辨 |

色带边界全部由 shader 按 UV2 距离计算，**距离场非单调次数 = 0**，所以色带连续平滑、不会锯齿。

### 为什么之前的版本看不出赛道

追查后发现了两个叠在一起的根本原因，都不是配色问题：

**① 地形三角形绕序反了 → 整片地形从来没被渲染过**

`world_gen.gd` 生成的索引让法线 `(v1-v0)×(v2-v0)` 朝上，而 Godot 的正面是**顺时针**（法线需背对相机），于是从上方看整片地形被背面剔除——玩家看到的褐色其实是**天空的地平线颜色**。此前几轮针对「山脊尖刺」「硬边高光」的修复，都改在一块看不见的网格上。

**② 赛道压平的插值方向写反 → 赛道边缘是 1.4 m 垂直悬崖**

```gdscript
return lerpf(base, flat, t)   // t=0 在路边却取 base，t=1 在远处却取 flat
```

本意是「赛道边缘 = flat，远处 = base」，结果 11 m 过渡带几乎完全没起作用，路缘一步跨下去直掉 1.37 m（55° 悬崖）。车就是横跨在这条坎上卡死的。

### 附带修好的两个真实缺陷

- **AI 卡死无自救**：`RallyCar.is_flipped()` 写了却从没被调用。AI 车一旦侧翻就永久卡住，整场比赛永远结束不了。现在卡死 / 翻车 4 秒后自动回正（射线取真实地面高度，避免悬空落车压死悬架）。
- **玩家翻车无提示**：HUD 现在会提示「车辆翻车了，按 R 复位」。

---

## 驾驶手感调校（阶段五 · 第一项）

这一项不是"调参数调出手感"，而是**先测量、再改**：过程中挖出三个引擎层面的隐性陷阱，
每一个都足以让手感看起来"怎么调都不对"。

### 陷阱一：Jolt 的 linear_damp 会和项目默认值叠加

`RigidBody3D.linear_damp` 的节点值是**加在项目默认 `physics/3d/default_linear_damp`（0.1）之上**的，不是覆盖。
实测（900 步后量终速反推有效阻尼 c，v∞ = 1/c）：

| 节点 linear_damp | 实测终速 | 反推有效阻尼 |
|---|---|---|
| 0.000 | 7.760 m/s | **0.100**（= 项目默认，节点值被无视） |
| 0.050 | 5.961 m/s | **0.150** |
| 0.200 | 3.296 m/s | **0.300** |
| 0.500 | 1.667 m/s | **0.600** |
| 2.000 | 0.476 m/s | **2.100** |

赛车原本在 `CarFactory` 里写了 `car.linear_damp = 0.0`，看上去"阻尼已经关了"，实际生效的是 **0.1/s**。
后果：赛车一直背着一份没预期的线性阻力——实测滑行阻力 `F/(v·m)` 恒等于 **0.100**，
极速被压在 **91 km/h**，而游戏里 AI 的目标速度是 97 km/h，**永远够不到**。

修复：`project.godot` 把 `physics/3d/default_linear_damp` / `default_angular_damp` 清零，让节点值直接生效；
赛车显式设 `rolling_damp = 0.004`（约等于泥地滚动阻力 0.014·mg）。
修复后复测同一组刚体，节点值与有效阻尼**一一对应**（0.05→0.05、0.2→0.2、0.5→0.5、2.0→2.0，
节点 0.0 → 15 s 后 v=14.95 m/s 即完全无阻尼），规则确认。

### 陷阱二：车身级和轮子级的 engine_force / brake 会叠加

`VehicleBody3D.engine_force` 会作用到所有 `use_as_traction` 的轮子；如果再给每个 `VehicleWheel3D` 单独赋值，
力被算两遍（实测约 5 倍），刹车时车会被直接顶飞。现在只设轮子级，车身级显式置 0。

### 陷阱三：转向角必须按 1/v² 衰减

稳态转弯里 δ = L·a_lat/v²：速度翻倍时转角要缩到 1/4 才能维持同样的横向加速度。
早期用线性衰减（1-0.55·sf），16 m/s 轻打方向仍要求 2.8 g，远超轮胎抓地极限，实测必然甩尾
（侧滑角 35°、速度从 16 掉到 9.9）。改成 1/v² 衰减 + `max_steer_angle` 0.60→0.42 后，
侧滑角降到 0.3~3.8°，横向 g 稳定在 0.60，不再掉速。

### 最终手感基线（平整场地，`--fixed-fps 60` 实测）

| 指标 | 数值 |
|---|---|
| 极速 | **33.2 m/s（120 km/h）** |
| 0→100 km/h | **6.82 s** |
| 最大横向加速度 | **1.02 g**（满舵） |
| 制动减速度 | **11.9 m/s²（1.21 g）**，20 m/s 刹停 16.7 m |
| 手刹甩尾侧滑角 | **32.2°**（22 m/s）/ 29.2°（16 m/s） |
| 常规过弯侧滑角 | 0.3° ~ 3.8°（越快越干净） |

**手刹** = 后轮抱死（`handbrake_brake`）+ 偏航力矩辅助（`handbrake_yaw`）。
偏航力矩扫描（22 m/s 满舵）：

| handbrake_yaw | 侧滑角 | 车速 | 横摆率 | 横向 g |
|---|---|---|---|---|
| 1200 | 16.8° | 19.3 | 0.887 rad/s | 1.75 |
| **1800（采用）** | **32.2°** | **18.1** | **1.206 rad/s** | **2.22** |
| 2400 | 49.4° | 16.8 | 1.540 rad/s | 2.64 |
| 3000 | 68.4° | 15.7 | 1.882 rad/s | 3.01 |

> **Jolt 的轮子刹车是非线性且会饱和的**：每轮制动力 0 → 10 → 25 → 50 → 100 N 对应减速度
> 0.9 → 3.4 → 7.1 → 12.7 → 15.9 m/s²，100 N 以上基本饱和。
> 所以 `max_brake_force` 定在 **45 N/轮**（约 1.2 g），而不是直觉上的几百上千牛。

> **所有物理测试必须加 `--fixed-fps 60`**：无头模式下 `_process` 频率远高于物理步进频率，
> 不锁帧就没有"160 帧 = 2.67 秒"这回事，此前所有基线数字都是这么失真的。

---

## 开发进度

### 阶段总览

| 阶段 | 内容 | 状态 |
|---|---|---|
| **一** | 游戏本体：程序化地形/赛道/贴图/车辆/道具/音效、3 圈计时赛、3 台 AI、HUD、跟随相机、尘土粒子、程序化天空与雾 | ✅ 完成 |
| **二** | 起跑陷地（悬架压死）、`engine_force` 与转向轴方向、Godot 4.7 音频 API 变更、粒子贴图 alpha | ✅ 完成 |
| **三** | 渲染瑕疵：岩石尖刺、山脊刀锋、地形硬边高光、旗面发丝线、HUD 倒计时居中 | ✅ 完成 |
| **四** | **赛道可读性**（本轮）：挖出「地形从未渲染」+「压平插值反向」两个根因，四层色带、路肩标柱、AI 自动救援 | ✅ 完成 |
| **五** | 驾驶手感精调、圈速平衡、音效层次、更多车辆/赛道变体 | 🔄 进行中（第一项「驾驶手感」已完成） |

### 已修复问题清单

| # | 现象 | 根因 | 修复 | 验证 |
|---|---|---|---|---|
| 1 | 轮胎陷入地面 23.7 cm | `VehicleWheel3D` 节点原点≠轮心，多加了固定偏移 | 每物理帧按真实接触点摆放 | 胎底 `-0.2374` → `0.0000` |
| 2 | 车倒着开 | Godot `engine_force` 正方向指向车尾 | 前进取负 | 速度 52 km/h 前进正常 |
| 3 | 按右转却左转 | Godot 转向角正方向为左 | 脚本统一 `steer>0=右转` | `steer=+1` 偏航角实测右转 |
| 4 | 引擎音不响 | Godot 4.7 移除 `get_frames_available()` | 改用 `AudioStreamWAV` + `pitch_scale` | 音频随车速变调 |
| 5 | 粒子糊住镜头 | 贴图缺 alpha 通道 | 全部改 `FORMAT_RGBA8` | 画面正常 |
| 6 | 起跑车陷进地面 | 出生点高于地面 25 cm，落地压死悬架 | `place_on_ground()` 贴地放置 | 胎底 `-0.0000`，车身 `+0.2811` |
| 7 | 岩石 33:1 尖刺 | 逐顶点随机半径撕开网格 | 改连续位移场 | 长宽比降到 2.57:1 |
| 8 | 山脊刀锋尖刺 | 脊状噪声 `1-|n|²` | 改平滑起伏 | 远景无尖刺 |
| 9 | 地形 1 m 硬边高光条 | 法线用原始高度场 | 改用 `_blur_heights()` 平滑高度场 | 无条纹 |
| 10 | 旗子侧看变发丝 | 旗面 0.04 m 太薄 | 加厚到 0.12 m | 侧面可见 |
| 11 | HUD 倒计时被裁到屏幕右缘 | 居中基准点用了 `vp.x` | 改为 `vp.x*0.5` | 居中 |
| 12 | **赛道和两边没区别** | **地形三角形绕序反了，整片地形被背面剔除** | **修正索引绕序** | **地形正常渲染** |
| 13 | **车卡在赛道边缘摔死** | **压平插值方向反了，赛道边缘是 1.4 m 悬崖** | **改为 `lerpf(flat, base, t)`** | **AI 45 s 零救援** |
| 14 | AI 翻车后比赛永远结束不了 | `is_flipped()` 从未被调用 | 加自动救援 | 45 s 跑完 1 圈，救援 0 次 |
| 15 | **极速只有 91 km/h，AI 的 97 km/h 目标永远够不到** | **Jolt 的 `linear_damp` 节点值叠加在项目默认 0.1 之上，`= 0.0` 无效** | **`project.godot` 默认阻尼清零 + 赛车显式 `rolling_damp=0.004`** | **极速 120 km/h，0→100 用时 6.82 s** |
| 16 | **高速轻打方向必甩尾、掉速** | **转向角按线性衰减，16 m/s 就要求 2.8 g** | **改 1/v² 衰减，转向上限 0.60→0.42** | **侧滑角 35°→0.3~3.8°，横向 g 稳定 0.60** |
| 17 | 刹车时车被顶飞 | `engine_force`/`brake` 车身级与轮子级同时赋值，力算两遍 | 只设轮子级，车身级显式置 0 | 制动力线性可控，刹车不再弹起 |
| 18 | 转向轴两处符号打架 | `steering = _steer_cur` 覆盖了 `-_steer_cur` | 统一为 `steer > 0 = 右转` | `steer=+1` 实测右转 |
| 19 | 手刹没有甩尾效果 | 只有抱死，没有横向支撑丧失 | 后轮抱死 + 偏航力矩辅助（yaw=1800） | 侧滑角 32.2°，可控漂移 |

### 待办

- [x] **驾驶手感**：转向响应曲线（1/v² 衰减）、轮胎摩擦系数、手刹甩尾 —— 已完成，见上节
- [ ] **圈速平衡**：车提速后 AI 单圈约 40 s（3 圈 ≈ 2 分钟），仍偏短
- [ ] **音效层次**：轮胎摩擦声、碎石撞击、撞车反馈（目前只有引擎音）
- [ ] **关卡多样性**：多套地形种子 / 赛道布局，随机选取
- [ ] **车辆选择**：不同底盘参数（轻量越野 / 重型卡车）
- [ ] **性能**：320 m 见方地形目前是 321×321 顶点网格，近景精度可以更高

### 已知问题

- **退出时 2 个 `ObjectDB instances were leaked` 警告**：来源是引擎的 `AudioStreamWAV` 播放对象，属引擎层退出问题，对游戏运行无影响。尝试过在 `_exit_tree` / `PREDELETE` 释放音频流未能消除。
- **编辑器缓存**：改动 `project.godot` / `scenes/main.tscn` 后需重新打开场景；纯脚本改动即时生效。

---

## 调试开关

主场景启动时解析命令行参数（`scripts/main.gd`）：

| 参数 | 作用 |
|---|---|
| `--shot <路径> [延迟秒]` | 延时截图后退出（延迟是**世界构建完成后**的秒数） |
| `--autodrive` | 演示模式，由 AI 驾驶玩家车 |
| `--close` | 拉近机位 |
| `--side` | 侧视检视机位 |
| `--top` | **俯视机位**（检查赛道分层布局用） |
| `--pick x,y` | 屏幕坐标射线拾取，打印命中物体 / 位置 / 法线 |
| `--noshadow` | 关闭阴影 |
| `--noprops` | 不生成道具 |
| `--nogates` | 不生成检查点门 |

```bash
# 出一张行驶中的截图
/Applications/Godot.app/Contents/MacOS/Godot --path /Users/tm00013/race \
  --shot /tmp/play.png 26 --autodrive
```

---

## 回归测试

全部为无头脚本，`tools/` 目录下：

> ⚠️ **所有物理相关测试都必须加 `--fixed-fps 60`**，否则无头模式下 `_process` 频率与物理步进频率不一致，
> 帧数换算出来的秒数全是错的。

```bash
GODOT=/Applications/Godot.app/Contents/MacOS/Godot

# 操控手感基准：极速 / 加速 / 稳态转弯 / 抓地上限 / 手刹甩尾 / 刹车
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_handling.gd

# 车辆物理：速度 / 转向方向 / 刹车距离
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_vehicle.gd

# 起跑贴合：胎底陷入量、车身离地间隙
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_spawn.gd

# 全程贴合：在真实地形上跑一段，测量轮胎陷入与车身间隙
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_terrain_fit.gd

# 比赛流程：3 圈后能否正常完赛
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_race.gd

# 轮胎视觉：四个轮子的胎底是否贴合地面
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_wheel.gd

# AI 驾驶稳定性：45 s 跑完一圈，统计卡死与自动救援次数
$GODOT --headless --fixed-fps 60 --path . -s res://tools/test_ai_drive.gd

# 赛道横截面：量出每条色带的实际宽度 + 距离场是否平滑
$GODOT --headless --path . -s res://tools/test_track_bands.gd

# 赛道剖面：纵向坡度、弯角、横向落差
$GODOT --headless --path . -s res://tools/test_track_profile.gd

# UV2 距离通道诊断
$GODOT --headless --path . -s res://tools/test_uv2.gd
```

### 当前基线

```
车辆物理    135 帧 44 km/h   steer=+1 向右转 ✓   直线刹车 20→1.48 m/s，刹车路程 16.70 m
起跑贴合    胎底陷入 -0.0000   车身底离地 +0.2750   静止速度 0.1（不下落）
全程贴合    轮胎最大陷入 +0.0449 m   车身最小间隙 +0.0000 m
比赛流程    3 圈后 state=FINISHED
AI 驾驶     40 s 跑完 1 圈   最低速 5.44 m/s   自动救援 0 次
操控手感    极速 120 km/h   0→100 6.82 s   最大横向 1.02 g   刹车 1.21 g   手刹甩尾 32.2°
赛道横截面  泥土 0~4.5 | 橙线 4.5~5.5 | 路肩 5.5~8.0 | 沙地 8.0~   非单调 0 次
无头全量    0 error / 0 脚本警告
```

---

## 关键参数速查

```gdscript
# scripts/gen/world_gen.gd
ROAD_HALF_WIDTH := 4.0     # 路面平直区半宽（shader 的 road_half_width 必须与此一致）
ROAD_FEATHER   := 15.0     # 压平区向外过渡到自然地形的距离

# scripts/car.gd
WHEEL_RADIUS := 0.42   WHEEL_REST := 0.20   WHEEL_X := 0.92
FRONT_Z := -1.35       REAR_Z := 1.35       REST_SAG := 0.09
STEER_REF_SPEED := 8.0    # 转向角按 1/v² 衰减的参考速度

max_engine_force := 1400.0   # 每轮驱动力（4 轮驱动 → 整车 5600 N）
max_brake_force  := 45.0     # 每轮制动力（Jolt 下 45 N ≈ 1.2 g，更大会饱和）
max_steer_angle  := 0.42     # 低速最大转角，行驶中按 (8/v)² 缩放
grip             := 1.0      # 轮胎摩擦系数（= wheel_friction_slip）
drag             := 3.5      # 空气阻力系数
rolling_damp     := 0.004    # 线性阻尼（泥地滚动阻力）
handbrake_yaw    := 1800.0   # 手刹偏航力矩
handbrake_brake  := 1.4      # 手刹后轮制动力倍率
handbrake_grip   := 1.0      # 手刹后轮摩擦参数

# project.godot（必须清零，否则节点上的阻尼值会被叠加）
physics/3d/default_linear_damp  = 0.0
physics/3d/default_angular_damp = 0.0

# scripts/main.gd
WORLD_SIZE := 320.0    TOTAL_LAPS := 3    GATE_COUNT := 10    AI_COUNT := 3
SEED := 20260901
TrackPath.generate(field, SEED, 420, 95.0)   # 420 采样 / 564.2 m
```

> ⚠️ `terrain.gdshader` 里的 `road_half_width` 默认值必须与 `WorldGen.ROAD_HALF_WIDTH` 保持一致，改一处要同时改另一处。

> ⚠️ `project.godot` 里 `physics/3d/default_linear_damp` / `default_angular_damp` 必须保持 `0.0`。
> Jolt 的阻尼是「项目默认 + 节点值」叠加而非覆盖，默认值不为 0 时节点上写 `0.0` 是无效的。
