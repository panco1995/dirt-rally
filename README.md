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

**代码量**：16 个脚本 + 1 个 shader，共 **2643 行**（不含 tools/）。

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

## 开发进度

### 阶段总览

| 阶段 | 内容 | 状态 |
|---|---|---|
| **一** | 游戏本体：程序化地形/赛道/贴图/车辆/道具/音效、3 圈计时赛、3 台 AI、HUD、跟随相机、尘土粒子、程序化天空与雾 | ✅ 完成 |
| **二** | 起跑陷地（悬架压死）、`engine_force` 与转向轴方向、Godot 4.7 音频 API 变更、粒子贴图 alpha | ✅ 完成 |
| **三** | 渲染瑕疵：岩石尖刺、山脊刀锋、地形硬边高光、旗面发丝线、HUD 倒计时居中 | ✅ 完成 |
| **四** | **赛道可读性**（本轮）：挖出「地形从未渲染」+「压平插值反向」两个根因，四层色带、路肩标柱、AI 自动救援 | ✅ 完成 |
| **五** | 驾驶手感精调、圈速平衡、音效层次、更多车辆/赛道变体 | ⬜ 待做 |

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

### 待办

- [ ] **驾驶手感**：转向响应曲线、后轮抓地漂移、手刹甩尾的调校
- [ ] **圈速平衡**：当前单圈约 50 s，3 圈偏短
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

```bash
GODOT=/Applications/Godot.app/Contents/MacOS/Godot

# 车辆物理：速度 / 转向方向 / 刹车距离
$GODOT --headless --path . -s res://tools/test_vehicle.gd

# 起跑贴合：胎底陷入量、车身离地间隙
$GODOT --headless --path . -s res://tools/test_spawn.gd

# 全程贴合：在真实地形上跑一段，测量轮胎陷入与车身间隙
$GODOT --headless --path . -s res://tools/test_terrain_fit.gd

# 比赛流程：3 圈后能否正常完赛
$GODOT --headless --path . -s res://tools/test_race.gd

# 轮胎视觉：四个轮子的胎底是否贴合地面
$GODOT --headless --path . -s res://tools/test_wheel.gd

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
车辆物理    52 km/h   steer=+1 向右转   刹车滑行 7.04 m
起跑贴合    胎底陷入 -0.0000   车身底离地 +0.2811   静止速度 0.1（不下落）
全程贴合    轮胎最大陷入 +0.0486 m   车身最小间隙 +0.0000 m
比赛流程    3 圈后 state=FINISHED
AI 驾驶     45 s 跑完 1 圈   最低速 9.98 m/s   自动救援 0 次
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

# scripts/main.gd
WORLD_SIZE := 320.0    TOTAL_LAPS := 3    GATE_COUNT := 10    AI_COUNT := 3
SEED := 20260901
TrackPath.generate(field, SEED, 420, 95.0)   # 420 采样 / 564.2 m
```

> ⚠️ `terrain.gdshader` 里的 `road_half_width` 默认值必须与 `WorldGen.ROAD_HALF_WIDTH` 保持一致，改一处要同时改另一处。
