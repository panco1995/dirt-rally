# 地图重构计划：开源包现状与后续

> 方向：**抛弃"代码化生成地图资源"，改用开源包 + 开源素材。**
>
> 这份文档只写两件事：① 目前引入的开源包到底能干什么、已经在项目里用上了什么、实测确认了什么；② 接下来怎么把地图重构掉。
>
> 关联：`scripts/main.gd`（世界装配）、`scripts/gen/track_path.gd`（赛道几何）、`scripts/gen/world_gen.gd`（现有地形生成）、`scripts/gen/terrain.gdshader`（现有地形 / 路面材质）、`tools/verify_terrain3d.gd`（Terrain3D 验证脚本）。

---

## 1. 目前引入的开源包

### 1.1 Sky3D —— 已接入

版本 2.1，MIT（星空贴图需署名）。纯 GDScript + 着色器，不需要二进制。

**能力**：物理大气散射天空、积云 / 卷云、星空、月亮与月相、日夜循环、屏幕空间大气雾、太阳 / 月亮灯光驱动。

**项目里怎么用的（方案 A：只借天空着色器）**

| 位置 | 内容 |
|---|---|
| `project.godot` | `[editor_plugins]` 启用 `sky_3d` |
| `scripts/main.gd:31-44` | Sky3D 常量：着色器、`ScatterLib`、云 / 星空 / 月面贴图 |
| `scripts/main.gd` `_build_environment()` | 用 `_build_sky3d_material(env_cfg)` 换掉 `ProceduralSkyMaterial`；**WorldEnvironment、太阳光、后处理、图形设置一律不动** |
| `scripts/main.gd` `_build_sky3d_material()` | 按 SkyDome 的算法补齐派生量（`atm_beta_ray` / `atm_beta_mie` / mie 相位），其余按群系 env 键填 |
| `scripts/main.gd` `_process()` | 每 0.1 s 推进一次云位置（不每帧改天空材质） |
| `scripts/main.gd` `--procsky` | 回退开关：退回程序化天空 |
| `scripts/gen/biome.gd` | 四套群系各加 `atm_day_tint` / `atm_horizon_light_tint` / `atm_thickness` / `atm_turbidity` / `atm_darkness` / `sky_ground` / `cumulus_coverage` / `cirrus_coverage` |

**为什么不上完整的 `Sky3D` 节点**：`Sky3D` 本身就是 `WorldEnvironment`，接管后 `SkyDome` 会每帧覆写太阳光的颜色与能量、并在能量 > 0 时强行打开阴影，直接顶掉 `--noshadow` 与图形设置的阴影档位。方案 A 用着色器读 `LIGHT0_DIRECTION`，我们自己的太阳光直接驱动天空，没有这些冲突。

**已验证**：四张图截图（`shots/sky3d_{desert,canyon,snow,forest}.png`）云与大气散射正常；`make gate` 20 项全绿。

**已知坑**：月亮不能靠 `moon_size = 0` 关掉——`normalize(0)` 出 NaN，NaN 乘 0 还是 NaN，会把整片天空染坏。做法是颜色设黑 + `moon_matrix` 给单位阵。

### 1.2 Terrain3D —— 已验证，尚未接入游戏

版本 1.1.0，MIT，C++ GDExtension（`compatibility_minimum = 4.5`，本项目 4.7.2 实测可用）。

**能力**：高度场地形（64 m ~ 65.5 km，非连续、可变尺寸区域）、最多 32 层贴图混合、10 级 LOD、植被实例化（带 LOD 与阴影 impostor）、挖洞 / 贴图笔刷 / 颜色 / 湿度绘制、运行时导入高度图。

**项目里现在的状态**：`project.godot` 已启用编辑器插件；`tools/verify_terrain3d.gd` 是验证脚本。**地形还没切过去**——现在跑的还是 `scripts/gen/world_gen.gd` 手搓的 `ArrayMesh` + `HeightMapShape3D`。

**验证脚本怎么跑**

```bash
godot --headless --path . -s res://tools/verify_terrain3d.gd   # 数据 / 碰撞 / API
godot --path . -s res://tools/verify_terrain3d.gd              # 上面全部 + GPU 渲染路径 + 截图
```

两种模式都**全部通过、零错误零警告**。截图 `shots/terrain3d_verify.png`。

**已验证的事实**（这些是后面重构的依据）

| 项 | 实测结论 |
|---|---|
| GDExtension 加载 | 8 个类全部可用（`Terrain3D` / `Data` / `Collision` / `Material` / `TextureAsset` / `MeshAsset` / `Instancer` / `Region`） |
| 高度导入 | 512×512 `FORMAT_RF` 导入 4~12 ms，生成 1 个 region |
| `get_height()` | 精确等于导入数据（误差 0）——**原始数据** |
| `get_surface_height()` | 三角化后的**真实表面**，与原始数据差约 3.2 mm |
| 碰撞 | `FULL_GAME` + Jolt：射线 100/100 命中，碰撞面与 `get_surface_height()` 差 0.02 mm |
| 颜色图 / 控制图 | 都是 **8 bit** 存储（0.9 读回 0.898，blend 0.5 读回 0.501961） |
| 图外区域 | `has_regionp() = false`，`get_height()` 返回 **nan** |
| `world_background` | 默认 `FLAT`，会画一层平面铺到地平线；不要就设 `Terrain3DMaterial.NONE` |
| 自定义着色器 | `material.shader_override` 可用 |
| 贴图资产 | `albedo` 的 alpha 存高度、`normal` 的 alpha 存粗糙度；没 mipmap 会警告 |

**踩过的坑**

1. `region_size` 必须在 `add_child()` **之后**设置——进树前设会被**静默丢弃**（读回来还是默认 256）。
2. Terrain3D 需要相机（clipmap target），没有就报 `Cannot find clipmap target or active camera`。
3. 运行时建资产要把 `free_editor_textures` 设 false。
4. **无头模式是 dummy 渲染器，验不到 GPU 路径**——地形类验证必须带渲染跑一遍并看图。光数 draw call 会得到假阳性（贴图是全零图 + 场景没环境光时，截出全黑画面却「56 个 draw call 全过」）。
5. 摆放物体用 `get_surface_height()` 或射线，**不要用 `get_height()`**（差 mm 级）。

### 1.3 road-generator —— 已评估，已删除

0.9.5，MIT。编辑器驱动的 3D 公路 / 街道生成器（路点、路口、车道、交通 AI），自带 `RoadTerrain3DConnector` 去压平 Terrain3D 地形。

**结论：与 Terrain3D 互补不重复，但它是"公路 / 街道"专用，与越野拉力项目不匹配**——trimsheet 车道线材质 vs 我们的赛道空间 UV + 边线；车道 / 交通 vs 竞速 AI；街道路口 vs 赛道分叉；自带道路碰撞体 vs 我们把路面并进地形高度场；编辑器摆路 vs 运行时按种子生成。已从仓库删除。

需要时按 MIT 重新下载即可——**它的连接器压平算法（`flatten_terrain_via_roadsegment_approx` / `_raycast` + `bake_holes`）是阶段 C 的现成范式**。

### 1.4 BlendKit 车模 —— 已接入

仓库里带了 BlendKit 插件（`addons/blendkit/`），可以从 BlenderKit 素材库直接下载模型并转成 Godot 能用的 glb + webp 贴图。

**已接入三台车**（CC0，见 `bk_assets/models/cars/LICENSE.txt`）：宝马 E30、保时捷 911、奥迪 RS6 Avant。原来那套 Quaternius 低模车包（FBX + obj + blend）和自制车模（越野皮卡 / 补给厢式车，含 Blender 源文件）都已从仓库删除 —— 现在游戏里只有这三台。

**接入时踩的坑**

1. **坐标系三家全不一样**：E30 车头朝 +Z、911 车头朝 -Z、RS6 整辆车沿 X 轴排（车头朝 -X）。游戏约定是「Y 向上、车头 -Z、地面 y=0」，所以每台车都要配一个 `yaw`（180 / 0 / -90），由 `CarModel` 在载入时绕 Y 轴转正。
2. **轮子不能靠节点名认**：E30 的后轮节点叫「Front Wheel.001」，911 的轮胎叫「Tire」（名字里没有 wheel），RS6 的方向盘反而叫「Wheels」。最后改成按几何认：先用包围盒筛出「贴着地面 + 在车身两侧」的节点 → 按连通性拆碎块 → 扁盘状（轴向薄、侧视接近圆）且半径在合理范围的碎块是轮子本体 → 按位置归并成 4 只 → 挨着轮心的碎块（轮辐 / 轮辋 / 刹车盘）算进同一只轮子跟着转。
3. **并包围盒不能从空 AABB() 起头 merge**：空 AABB 的原点在 (0,0,0)，merge 会把原点也并进去，轮心会被拉到车中间（轮距从 1.5 m 变成 0.83 m）。
4. **轮距变窄了，质心要跟着降**：真实车模的轮距只有 1.24~1.62 m，比原来那台 1.85 m 的方块车窄。质心还停在 0.42 的话，手刹甩尾能侧到 68°（判据 68°、游戏判定线 78°），等于在翻车边缘。现在质心高度按「质心离地 / 半个轮距」的比例算（跟老车一个比值），抗侧倾就一样了。
5. **模型本身的问题照原样保留**：奥迪那个模型**没有车顶板**（只有车窗框）——原始 glb 就是这样，不是处理时弄丢的。

---

## 2. 目标：地图重构后是什么样

### 2.1 职责划分

| 环节 | 现在（代码生成） | 重构后 |
|---|---|---|
| 地形网格 | `world_gen.build_terrain()` 手搓 `ArrayMesh`（461² 顶点） | **Terrain3D** 生成（LOD 地形） |
| 地形碰撞 | 手搓 `HeightMapShape3D` | **Terrain3D** `FULL_GAME`（Jolt 高度场） |
| 高度场 | `terrain_field.gd` 噪声 + 外圈山脊 | 仍然由我们算（赛道压平必须精确），**结果写进 Terrain3D 高度图** |
| 地面贴图 | `texture_gen.gd` 程序化生成沙 / 土 / 岩 / 红岩 / 雪 / 草 | **开源 CC0 素材** → `Terrain3DTextureAsset`，按坡度 / 高度自动混合 |
| 路面 | 并在地形网格里（赛道空间 UV + 四层色带） | **独立路面带**（ribbon 网格）+ 沿用现有 `terrain.gdshader` |
| 路肩 / 边线 | 地形 shader 按距离分色带 | 同上（在路面带自己的 shader 里） |
| 植被 | `prop_factory.gd` 程序化 mesh（松树 / 灌木）+ MultiMesh | **Terrain3D Instancer** + 开源模型 |
| 障碍道具 | 程序化岩石 / 仙人掌 | 可选换成开源模型（碰撞逻辑不动） |
| 天空 | `ProceduralSkyMaterial` | **Sky3D**（已接入） |
| 小地图底图 | `world_gen._build_minimap()` 按高度场着色 | 读 Terrain3D 的高度图 / 颜色图 |
| 世界边界 | 隐形墙 `main.gd:594-617` | 自然地形（山 / 海 / 悬崖）+ 兜底墙 |
| 地图尺寸 | 460 / 480 / 500 / 540 m，`basin` + `rim_start` + `rim_width` 三件套 | 512 / 1024 / 2048 m（region 天然对齐），三件套退休 |

### 2.2 抛弃 vs 保留

**抛弃（纯"资源生成"，不再自己造）**

- `scripts/gen/world_gen.gd` —— 地形网格 / 碰撞 / 顶点色 / 赛道空间 UV 的全部构造
- `scripts/gen/terrain_field.gd` —— 噪声高度场与外圈山脊（高度数据本身保留在别处，见下）
- `scripts/gen/texture_gen.gd` —— 程序化贴图（沙 / 土 / 岩 / 红岩 / 雪 / 草 + 各自的 normal / ORM）
- `scripts/gen/material_lib.gd` 里地形材质那一部分
- `scripts/gen/prop_factory.gd` 里程序化 mesh 的部分（树 / 灌木 / 岩石）

**保留（是玩法核心，不是"资源"）**

- `scripts/gen/track_path.gd` —— 赛道几何、里程投影、压平曲线：Terrain3D 完全不管赛道
- `scripts/main.gd` 的世界装配流程、车辆、比赛流程
- `scripts/gen/mesh_builder.gd` —— 门禁 / 跳台 / 道具碰撞体等还在用
- 门禁框架本身

**高度场去哪**：赛道压平必须精确到厘米，仍然由 `TrackPath` + 高度函数算出来，但结果不再是"自己拼网格"，而是**写成一张 `FORMAT_RF` 高度图喂给 Terrain3D**（`data.import_images([height, control, color], pos, offset, scale)`，512² 只要几毫秒）。地形与碰撞都归 Terrain3D，高度数据的来源仍然是我们。

---

## 3. 关键技术决策

### 3.1 路面：独立路面带（已定）

现在路面长在地形网格的顶点属性里（`terrain.gdshader`）：`UV.x` = 横向偏移、`(UV.y, UV2.y)` = 沿赛道里程的单位圆编码、`UV2.x` = 到赛道距离。Terrain3D 自己生成网格，这些顶点属性拿不到。

**采用方案 B：独立路面带。** 沿 `TrackPath` 生成一条 ribbon 网格，顶点属性与现在的地形网格完全一样，所以现有 shader 和 `test_road_uv` 门禁守的四个根因（mipmap、无缝、纹理方向不随位置变、理想路面法线）基本不用改，只把检查对象换成路面网格。

**物理不受影响**：路面区域照样压平进 Terrain3D 高度图，碰撞走 `FULL_GAME`（已验证与 Jolt 误差 0.02 mm），路面网格只是视觉层。

两个要处理的细节：

1. **z-fighting**：路面网格与压平后的地形面几乎共面 → 整体抬高 2~5 cm，或按 `bake_holes` 把路面下的地形挖洞。
2. **表面差**：`get_surface_height()` 与 `get_height()` 差约 3 mm → 道具与车继续用射线 / `get_surface_height()` 摆放。

（方案 A —— 用 `material.shader_override` 写自定义地形着色器，把距离场烘成浮点贴图 —— 能做但等于重写一份 Terrain3D 内置着色器，暂不采用。）

### 3.2 贴图来源：从"代码生成"换到"开源素材"

- 地形贴图需要 `Terrain3DTextureAsset`：`albedo`（alpha 存高度）+ `normal`（alpha 存粗糙度）+ `uv_scale` + detiling。
- 素材方向：CC0 的自然地表素材（如 Kenney 的 nature kit 一类），美术风格偏写实；**风险是和我们现在"高饱和低多边形"的调性打架**——这是要定的决策点。
- 过渡期：先把 `texture_gen.gd` 生成的贴图打包成 `Terrain3DTextureAsset`（不用重写生成器），把地形切过去之后再换素材。

### 3.3 植被与道具

- 植被走 Terrain3D Instancer（`Terrain3DMeshAsset` + `add_transforms`），密度与剔除交给 Terrain3D。
- **但 Instancer 不产生碰撞体**：需要撞的障碍（岩石、栅栏）仍要保留自己的 `StaticBody3D`，`prop_spots`（门禁依赖）也要继续登记。

### 3.4 地图尺寸与边界

- 世界边长定成 **512 / 1024 / 2048 m**（region 天然对齐），`basin` / `rim_start` / `rim_width` 三件套退休。
- 边界：自然地形（山脊 / 海 / 悬崖）表达"到头了"，隐形墙退化成兜底。
- 图外 `get_height()` 是 **nan**：出生点 / 回正 / AI 路径的边界判断都要先 `has_regionp()`。

### 3.5 小地图

底图改读 Terrain3D 的高度图 / 颜色图，不再自己算。HUD 里的赛道矢量层、跟随窗口投影（`test_minimap` 守的那套）不变。

---

## 4. 分阶段计划

每个阶段都做成**可切换开关**，随时能退回现有实现；不要一次性删掉 `world_gen.gd`。

| 阶段 | 做什么 | 产出 / 验收 | 回退 |
|---|---|---|---|
| **A. 高度数据管道** | 高度场（`TrackPath` 压平后的结果）写成 `FORMAT_RF` 高度图喂给 Terrain3D；Terrain3D 开 `FULL_GAME` 碰撞；**渲染暂时仍用旧网格** | 物理跑在 Terrain3D 上，车感不变：`test_spawn` / `diag_terrain_fit` 数字不劣化 | 关掉 Terrain3D 碰撞即可 |
| **B. 渲染切换** | 地形网格换成 Terrain3D（先配单张地面贴图 + 控制图）；地面材质用打包好的程序化贴图过渡 | 四张图截图对比；`make gate` 全绿；帧率不劣化 | 渲染开关切回 `world_gen.build_terrain()` |
| **C. 路面带** | 生成独立 ribbon 网格，沿用现有 shader；过渡期用控制图把路面区域刷成泥土贴图 | `test_road_uv` 改成查路面网格后通过；闭合处无接缝、纹理顺赛道 | 路面带开关关掉，回到"地形 shader 里带路面"的过渡态 |
| **D. 素材换源** | 地形 / 植被贴图换成开源 CC0 素材；植被走 Instancer；障碍道具可选换开源模型 | 风格统一（按决策点定）；道具碰撞门禁 `test_prop_collision` / `test_prop_slope` 全绿 | 素材与模型按开关切回程序化版本 |
| **E. 收尾** | 小地图换源；边界策略改造；地图配置表 `MAPS` 精简；删掉废弃的代码生成路径 | `make check` 全绿；加载耗时与内存达标 | — |

---

## 5. 门禁与测试的调整清单

地形来源一变，下面这些门禁 / 诊断的判据要跟着改：

| 门禁 | 现状守什么 | 重构后要改成 |
|---|---|---|
| `test_road_uv` | 地形网格的赛道空间 UV + mipmap + 无缝 + 理想路面法线 | 改查**路面带网格**（属性与 shader 都不变的话，判据可以照抄） |
| `test_spawn` | 车放下去那一刻与**真实碰撞面**的关系 | 碰撞面换成 Terrain3D 的高度场，判据照抄（射线取面，不变） |
| `diag_terrain_fit` | 各轮胎底 / 车身底相对地面高度 | 同上（诊断脚本，只改数据源） |
| `test_prop_slope` | 道具贴合坡度 | 道具高度来源换成 Terrain3D 查询 |
| `test_minimap` | 小地图跟随窗口投影 | 底图来源变，投影判据不变 |
| `test_track` / `diag_track_*` | 赛道几何与剖面 | 赛道几何不变，但**高度剖面**的数据源变（我们算的高度 vs Terrain3D 表面） |
| `test_prop_collision` | 道具碰撞体 | Instancer 不产生碰撞体 → 障碍道具的碰撞体仍要手工保留，这条门禁继续有效 |
| `test_mesh_winding` | `MeshBuilder` 网格绕序 | 与地形无关，不动 |
| `tools/verify_terrain3d.gd` | Terrain3D 本身可用性 | 保留，每个阶段跑一次 |

---

## 6. 风险

| 风险 | 影响 | 应对 |
|---|---|---|
| Terrain3D 高度场碰撞与现有手搓 `HeightMapShape3D` 的细微差别 | 车的贴地感变化 | 阶段 A 专门量化：同一高度场两套碰撞并排对比胎底误差 |
| 路面带与地形的接缝 / z-fighting | 画面出现闪面或裂缝 | 抬高 2~5 cm 或挖洞；`test_road_uv` 钉住 |
| 控制图 / 颜色图 8 bit 量化 | 贴图混合边界出现台阶 | 过渡带本来就宽（`ROAD_FEATHER = 15 m`），影响可控 |
| 开源素材风格与"高饱和低多边形"打架 | 画面不统一 | 先定调性再换素材（决策点 1）；程序化贴图留作兜底 |
| 仓库体积 | `terrain_3d/bin` 六平台二进制已进 git 历史（`.git` 53 MB） | 已成事实；接受或将来另开仓库放二进制 |
| 门禁重写量 | 阶段 A / C 会被门禁卡住 | 每阶段先把门禁改好再动实现，不在实现里临时放宽判据 |
| 素材授权 | 商用风险 | 只用 CC0 / MIT，并在仓库里留一份来源与许可清单 |

---

## 7. 待定决策

1. **美术调性**：接受开源素材的写实感，还是必须保住"高饱和低多边形"（决定素材来源，也决定要不要自绘一套）。
2. **障碍道具**：程序化岩石 / 仙人掌换不换开源模型（换的话要逐个核对碰撞体与 `prop_spots`）。
3. **植被实现**：Terrain3D Instancer，还是继续用现在的 MultiMesh（后者改动小，但拿不到 Terrain3D 的 LOD 与阴影 impostor）。
4. **地图尺寸**：512 / 1024 / 2048 m 选哪一档（决定赛道长度上限与加载预算）。
5. **程序化贴图的去留**：全部换开源，还是留作兜底 / 特殊群系专用。
