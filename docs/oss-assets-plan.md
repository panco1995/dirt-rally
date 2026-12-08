# 开源资源接入计划：Sky3D + Terrain3D

> 目标：用开源包替换「程序化代码生成」里性价比最低的部分，让画面更精致，同时不破坏现有的物理 / 赛道 / 门禁体系。
>
> 结论先行：**Sky3D 换天空（低风险、高收益，先做）；Terrain3D 换地形渲染与碰撞（收益大但冲突多，尤其是路面材质，必须分阶段做）**。
>
> 现状：两个包都已放进 `addons/`，但都还没在 `project.godot` 里启用，也没在编辑器里导入过。

---

## 0. 两个包是什么

| | Sky3D | Terrain3D |
|---|---|---|
| 版本 / 许可 | 2.1 / MIT（星空贴图需署名） | 1.1.0 / MIT |
| 形态 | 纯 GDScript + 着色器 | C++ GDExtension（`terrain.gdextension`，`compatibility_minimum = 4.5`） |
| 二进制 | 无 | macOS universal（x86_64 + arm64）、Windows、Linux、Android、iOS、Web 齐全 |
| 核心能力 | 物理大气散射天空、积云 / 卷云、星空、月亮与月相、日夜循环、屏幕空间大气雾、太阳 / 月亮灯光驱动 | 高度场地形（64 m ~ 65.5 km）、最多 32 层贴图混合、10 级 LOD、植被实例化、挖洞 / 贴图笔刷 / 颜色 / 湿度、运行时导入高度图 |
| 是否自带素材 | 云噪声、星空、月面贴图 | 不带地形贴图，需要自己提供（可用我们自己的程序化贴图） |

项目当前环境：Godot 4.7 + Forward Plus + Jolt Physics（`project.godot:15,31`）。

---

## 1. Sky3D

### 1.1 能替换什么

| 现有代码 | 替换成 |
|---|---|
| `scripts/main.gd:1084-1093` `ProceduralSkyMaterial`（`sky_top` / `sky_horizon` / `sky_curve` / `ground_*` + 假日盘） | `addons/sky_3d/shaders/SkyMaterial.gdshader`：大气散射 + 云 + 星空 + 月亮 + 真实日盘 |
| `scripts/gen/biome.gd` 四套 `env` 里的 `sky_top` / `sky_horizon` / `sky_curve` / `ground_horizon` / `ground_bottom` | 大气参数：`atm_day_tint` / `atm_horizon_light_tint` / `atm_thickness` / `atm_turbidity` / `atm_mie`（`SkyDome.gd:518-608`） |
| `scripts/main.gd:1175-1188` 太阳 `DirectionalLight3D` | 仅完整节点方案：改由 `TimeOfDay` 驱动旋转 / 颜色 / 能量 |
| `scripts/main.gd:1162-1167` 深度雾 `env.fog_*`（可选） | `AtmFog.gdshader` 屏幕空间大气雾（带高度衰减 + 日光散射） |

现在完全没有、它白送的三样：**云**、**星空 / 月相**、**日夜循环**。

### 1.2 不能替换什么

后处理整块保留：SSAO、glow、ACES tonemap、SSR、SDFGI、体积雾（`main.gd:1105-1159`）。地形、赛道、道具、车身、`texture_gen.gd` 的程序化贴图它都不碰。

### 1.3 两种接法

**方案 A：只借天空着色器（推荐先做）**

保留自己的 `WorldEnvironment`、自己的太阳、图形设置全不动，只把 `sky.sky_material` 换成 `ShaderMaterial(SkyMaterial.gdshader)`。

- 可行依据：`SkyMaterial.gdshader:494` 用 `LIGHT0_DIRECTION` 取太阳方向，现有的 `DirectionalLight3D` 会自动驱动天空，不需要 `SkyDome` / `TimeOfDay` 节点。
- 要手动补的 uniform：`cirrus_texture` / `cumulus_texture`（不设就没有云）、`atm_beta_ray` / `atm_beta_mie`（`SkyDome` 用 `ScatterLib.compute_beta_mie(atm_mie, atm_turbidity)` 算）、`ground_color`、`color_correction`；云飘动自己每帧加 `cumulus_position` / `cirrus_position1` / `cirrus_position2`。
- 月亮 / 星空关掉即可；群系差异改用 `atm_*` 表达，`sun_angle` 维持现状。

**方案 B：上完整 `Sky3D` 节点**

拿到日夜循环、月相、自动曝光、大气雾，代价是四个实打实的冲突：

1. `Sky3D` 本身就是 `WorldEnvironment`（`Sky3D.gd:14`），得删掉 `main.gd` 的 `WorldEnvironment`，把 SSAO / glow / SSR / 体积雾 / tonemap 重新套到 `sky3d.environment` 上。坑：`_initialize()` 只在 `environment == null` 时建默认环境；塞我们的 env 进去它会保留，但只要 `env.sky` 不是 `PhysicalSkyMaterial` 就不换 sky，`SkyDome` 会把 shader 参数设到 `ProceduralSkyMaterial` 上——必须先 `env.sky = null`。
2. `SkyDome.gd:310-331` 每 tick 覆写太阳的 `light_color` / `light_energy`，并在能量 > 0 时把 `shadow_enabled = true`——直接顶掉 `--noshadow` 和图形设置的低档阴影；CSM 4 段 / 220 m 也要重新套到 `sky3d.sun`。
3. `biome.gd` 的 `sun_angle` / `sun_color` / `sun_energy` / `ambient` 全部失效，改成 `current_time` + `sun_light_color` / `sun_horizon_light_color` + `sky_contribution` / `ambient_energy`。
4. 美术方向会变：现在是「高饱和低多边形、手挑颜色」，物理散射偏写实，四套群系的辨识度要靠 `atm_*` 重调。性能上云位置每个物理帧 `set_shader_parameter`（`SkyDome.gd:113-126`），天空材质每帧变脏，而环境光和 SSR 反射都取自天空 radiance，帧率必须实测。

### 1.4 前置条件

- `project.godot` 里没有 `[editor_plugins]` 段，插件未启用；`class_name Sky3D` 需要编辑器导入一次才有全局类。
- 只用云和大气不涉及署名；若开星空，需按 `addons/sky_3d/README.md:73` 署名。

---

## 2. Terrain3D

### 2.1 能替换什么

| 现有代码 | 替换成 |
|---|---|
| `scripts/gen/world_gen.gd:156-231` 地形网格（顶点 / 法线 / 赛道空间 UV / 顶点色 / 索引） | Terrain3D 生成的 LOD 地形网格 |
| `scripts/gen/world_gen.gd:233-238` `HeightMapShape3D` 碰撞体 | `terrain.collision`（Terrain3D 自带碰撞） |
| `scripts/main.gd:571-586` `_build_terrain()`（StaticBody3D + MeshInstance3D） | 一个 `Terrain3D` 节点 |
| `scripts/gen/material_lib.gd:104-116` + `scripts/gen/terrain.gdshader` 地形材质 | `Terrain3DMaterial`（贴图混合 / 自动坡度着色）或自定义地形着色器 |
| `world_gen.gd:179` 顶点色高低色偏 | 颜色图（`import_images` 第三张图） |
| `scripts/gen/prop_factory.gd` 的 MultiMesh 视觉（可选） | `terrain.instancer.add_transforms()`（仅软道具，碰撞仍需自己做） |

运行时 API 参考 `addons/terrain_3d/demo/src/CodeGenerated.gd`：

```
terrain = Terrain3D.new()
terrain.material.world_background = Terrain3DMaterial.NONE
terrain.assets.set_texture_asset(0, ta)
terrain.region_size = Terrain3D.SIZE_1024
terrain.data.import_images([height_img, control_img, color_img], pos, height_offset, height_scale)
terrain.data.get_height(pos) / get_surface_height(pos)
terrain.instancer.add_transforms(0, xforms)
```

贴图资产格式（`CodeGenerated.gd:82-127`）：albedo 贴图的 alpha 存高度，normal 贴图的 alpha 存粗糙度——我们 `texture_gen.gd` 的 PBR set（albedo / normal / ORM）需要重新打包，但**不需要外部素材**。

### 2.2 不能替换、也不该替换什么

- `scripts/gen/terrain_field.gd` 噪声高度场、`scripts/gen/track_path.gd` 赛道压平与投影：**继续由我们算**，Terrain3D 只吃最终高度图。这样 `PropFactory`（`sample_height`）、小地图（`world_gen.gd:266-295`）、诊断脚本几乎不用改。
- `scripts/main.gd:594-617` 世界边界墙：Terrain3D 不会帮你围边界。
- `scripts/gen/prop_factory.gd` 的碰撞体与 `prop_spots`（门禁依赖）：instancer 只出视觉。

### 2.3 五个必须解决的冲突

1. **路面材质是最大冲突。** 现在的路面靠「赛道空间 UV」（横向偏移 + 沿里程的单位圆编码）保证纹理顺着赛道走、闭合处无缝，外加 shader 里的橙色边线 + 路肩色带（距离来自 `UV2.x`，见 `terrain.gdshader:4-21,68-70`）和「理想路面法线」（`world_gen.gd:189-202`）。Terrain3D 的贴图按世界坐标平铺（`uv_scale` + detile），网格顶点由它生成，拿不到我们自定义的 UV/UV2。两条出路：
   - **自定义地形着色器**：`extras/shaders/minimum.gdshader` 证明可行（暴露了 `_height_maps` / `_control_maps` 等私有 uniform）。把「到赛道距离 + 横向偏移 + 里程」烘成一张浮点贴图，在 fragment 里按世界 XZ 采样，重建赛道空间 UV。保真度最高，工作量也最大。
   - **独立路面带**：地形只负责地面，路面另做一条沿赛道走的 ribbon 网格盖在上面（现有 shader 几乎原样保留）。最省事，代价是路面与地形接缝处要压平对齐。
2. **世界尺寸 vs region。** 世界边长 460 / 480 / 500 / 540 m（`scripts/ui/game_menu.gd:139-168`），地形是 1 m 一格。`region_size` 是 2 的幂：`SIZE_512` + 1 m 间距覆盖 512 m（540 那张图不够），`SIZE_1024` 会多出大片无数据区域（要么打洞、要么接受平地延伸，和「边界墙 + 盆地」的设计冲突）。
   → **阶段 0 已实测**：512×512 导入 7 ms、生成 1 个 region。region 之外**数据层没有高度**（`get_height()` 返回 `nan`、`has_region() == false`），但**材质默认会画一层 world background 平面一直铺到地平线**（默认 `FLAT`，要「世界外什么都没有」必须显式设 `material.world_background = Terrain3DMaterial.NONE`）。**既然地图设计可以推倒重来（见 §8），尺寸这条约束可以直接消掉**：把世界边长定成 512 / 1024 / 2048 m，region 天然对齐。
3. **碰撞与 Jolt。** 项目用 Jolt + 手工 `HeightMapShape3D`；`world_gen.gd:31-56` 的 `ground_y_ray` / `place_height` 依赖「射线打到的是真实碰撞面」，`test_spawn` / `diag_terrain_fit` 也在量这个。
   → **阶段 0 已实测通过**：`collision_mode = FULL_GAME` 下 Jolt 射线 100/100 命中；高度是 float32 往返（误差 ~1e-8 m），运行时没有 16 位量化问题（`save_16_bit` 只影响存盘）。
   → **复验补充（重要）**：`get_height()` 返回的是**导入的原始数据**（与期望值误差 0）；`get_surface_height()` 返回的是**三角化之后的真实表面**，与原始数据有 mm 级差（测试地形上最大 3.2 mm）。碰撞面与 `get_surface_height()` 一致（差 0.02 mm），与 `get_height()` 差 3.2 mm。所以**放车、摆道具一律用射线或 `get_surface_height()`，不要用 `get_height()`**——现有 `place_height` 的射线方案继续成立。
4. **高度查询 API 分叉。** `PropFactory.scatter` / `along_path`（`prop_factory.gd:240,290,323`）、`main.gd:657-659` `_place_y`、小地图都吃 `heights` 数组。建议**保留我们自己的 `heights` 数组**（仍由 `TerrainField` + `TrackPath` 算），只把渲染和碰撞交给 Terrain3D；道具摆放继续用 `sample_height`，放车继续用射线。风险是渲染面与数组有 mm 级差，道具可能略浮 / 略陷——需要用 `test_prop_slope` / `diag_props` 量一下。
5. **风格与性能。** 现在是「高饱和低多边形 + 手挑配色」，Terrain3D 的多层贴图混合偏写实；`uv_scale` / detile / 混合锐度都要重调。性能上它是 C++ + LOD，理论上比 GDScript 生成 461² 网格更省，但运行时 `import_images` + 碰撞生成的耗时必须实测（加载阶段已有进度条，`main.gd:290`）。

### 2.4 前置条件

- GDExtension `compatibility_minimum = 4.5`，项目是 4.7——**先验证能否加载**（这是阶段 0 的第一件事）。
- 需要启用编辑器插件（`addons/terrain_3d/src/editor_plugin.gd` + 资产面板），导出时确认 `export_plugin.gd` 生效、`export_presets.cfg` 覆盖三个平台。

---

## 3. 共同前置（阶段 0）

1. 启用两个插件，编辑器导入一次，确认无报错；headless 跑一次 `make gate` 记录基线。
2. 记录基线数据：1280×720 下四张地图的 FPS、加载耗时、截图（对比用）。
3. 确认 GDExtension 在 4.7 下的加载情况（macOS arm64 已确认是 universal 二进制）。
4. 确认导出链路（Windows / macOS / Linux）能带上 `addons/*/bin`。

---

## 4. 分阶段计划

每个阶段都做成**可切换开关**（命令行 flag 或配置项），随时能切回现有实现；不要一次性删掉 `WorldGen` / `MaterialLib`。

| 阶段 | 内容 | 验收 | 回退 |
|---|---|---|---|
| 0 | 插件启用 + 基线（**已完成，见 §7**） | headless `make gate` 全绿；GDExtension 可加载 | — |
| 1 | **Sky3D 方案 A**：只换天空着色器；四群系补 `atm_*`；云可开关（**已完成，见 §9**） | 四张图截图对比；FPS 对比；`make gate` 全绿 | 开关切回 `ProceduralSkyMaterial`（`--procsky`） |
| 2 | **Terrain3D 最小版**：只接管渲染 + 碰撞，保留 `heights` 数组、道具、小地图 | `test_spawn` / `diag_terrain_fit` / `test_prop_slope` 数字不劣化；region 尺寸方案定案 | 开关切回 `WorldGen.build_terrain` |
| 3 | **路面材质**：自定义着色器（烘赛道距离 / 里程贴图）或独立路面带 | `test_road_uv` 更新后通过；闭合处无接缝、纹理顺赛道 | 保留旧 shader 的路面带 |
| 4 | 收尾：群系参数迁移、道具 / 小地图确认、性能对比、门禁与文档更新 | `make check` 全绿；四张图截图归档 | — |
| 5（可选） | Sky3D 方案 B：日夜循环 / 夜赛 / 月相 | 阴影档位与 `--noshadow` 仍生效 | 回到方案 A |

### 会被影响、需要更新的门禁 / 诊断

- `test_road_uv`：守的是赛道空间 UV + 贴图 mipmap / 无缝 + 理想路面法线，阶段 3 必改。
- `test_spawn`、`diag_terrain_fit`：量「车与真实碰撞面」的关系，阶段 2 必改。
- `test_prop_slope`、`diag_props`：道具贴合，阶段 2 需复核。
- `test_minimap`：小地图底图来源不变（仍用 `heights`），预期不用改，但要跑。
- `test_track` / `diag_track_*`：赛道几何与剖面来自 `TrackPath`，预期不用改。
- `test_mesh_winding`：守的是 `MeshBuilder` 的网格，与地形无关。

---

## 5. 需要拍板的决策点

1. **Sky3D 走 A 还是 B**：只要云和大气散射 → A；要日夜循环 / 夜赛 → B。
2. **Terrain3D 替换范围**：整体接管渲染 + 碰撞（收益最大），还是只借渲染、碰撞仍用自己的 `HeightMapShape3D`（风险最低）。阶段 0 已验证 `FULL_GAME` 碰撞与 Jolt 完全对齐（0.02 mm），**建议整体接管**。
3. **路面方案**：自定义地形着色器（`material.shader_override` 已验证可用，保真、工作量大）还是独立路面带（省事、接缝要处理）。
4. **美术方向**：接受 Terrain3D 的写实贴图混合，还是必须保住「高饱和低多边形」的手挑配色（决定贴图混合怎么调）。
5. **地图重设计的范围**（见 §8）：世界边长定 512 / 1024 / 2048 m 哪一档；单 region 还是多 region 连续地形；边界用自然地形还是保留隐形墙兜底。

---

## 6. 风险清单

| 风险 | 影响 | 应对 |
|---|---|---|
| ~~GDExtension 在 Godot 4.7 加载失败~~ | — | **已排除**：4.7.2 下 Terrain3D 全部类可用 |
| ~~高度量化 / 碰撞面与渲染面不同面~~ | — | **已排除**：float32 + `FULL_GAME` 碰撞误差 0.02 mm |
| `region_size` 进树前设置被静默丢弃 | 地形尺寸不对、难排查 | 必须在 `add_child()` 之后设（阶段 0 实测） |
| 图外 `get_height()` 返回 `nan` | 越界查询把 `nan` 传给物理 / 道具摆放 | 世界边界处一律先 `has_regionp()`，边界墙仍要保留 |
| 材质默认画 world background 平面 | 世界边界外凭空多出一片延伸到地平线的平地 | 显式设 `material.world_background = Terrain3DMaterial.NONE` |
| 用 `get_height()` 摆放物体 | 物体与真实表面差 mm 级（测试地形 3.2 mm） | 用射线或 `get_surface_height()` |
| 路面纹理方向 / 闭合接缝回归 | 画面明显退化（老坑） | `test_road_uv` 门禁钉住 |
| 天空 radiance 每帧重算 | 帧率下降 | 阶段 1 实测 FPS；必要时关云或降低更新频率 |
| 写实地形与低多边形美术冲突 | 风格不统一 | 决策点 4 先定；必要时只借 LOD 与碰撞 |
| 导出漏掉 GDExtension | 打包后地形消失 | 阶段 0 已验证导入链路；导出仍需实测 |
| 地图推倒重来后小地图 / 边界 / 加载预算失配 | 回归面积大 | 见 §8，先定世界尺寸再动代码 |

---

## 7. 阶段 0 实测结果（2026-12-08，已完成）

环境：Godot 4.7.2.stable，macOS arm64。

**插件启用**：`project.godot` 新增 `[editor_plugins]`，启用 `sky_3d` 与 `terrain_3d`；`godot --headless --import` 退出码 0，二次导入零错误零警告。
（首次导入时 `addons/sky_3d/demo/assets/meshes/*.obj` 报 `Couldn't open MTL file`——sky3d 自带 demo 资产缺材质文件，与游戏无关；用不到可以删掉 `addons/sky_3d/demo`。）

| 检查项 | 结果 |
|---|---|
| Terrain3D / Data / Collision / Material / TextureAsset / MeshAsset / Instancer / Region 在 ClassDB 中存在 | 全部 `true` |
| Sky3D / SkyDome / TimeOfDay / ScatterLib 脚本加载 | 全部 OK |
| SkyMaterial / AtmFog / Common.gdshaderinc / Terrain3D `minimum.gdshader` 加载 | 全部 OK |
| `Sky3D.new()` 进树后自动建 SkyDome / TimeOfDay / SunLight / MoonLight，天空着色器已挂上 | PASS |
| 512×512 `FORMAT_RF` 高度图导入（1 m 间距） | 7 ms，1 个 region |
| `get_height()` / `get_surface_height()` vs 期望高度 | 最大误差 0.0000 m |
| 高度 float32 往返 | 最大 1e-8 m |
| `FULL_GAME` 碰撞 + Jolt 射线 | 100/100 命中，最大误差 0.00002 m |
| 射线 vs `get_height()` | 最大差 0.00002 m |
| `material.shader_override`（自定义地形着色器接口） | 可设 |
| 控制图 `base_id` / `blend` / `hole` 读写 | 正常 |
| 颜色图读回 | 8 bit 量化（0.9 → 0.898），符合预期 |
| 图外区域 | `get_height()` = `nan`，`has_region()` = `false` |

**集成陷阱（实测踩到）**

1. `region_size` 必须在 `add_child()` **之后**设置；进树前设会被静默丢弃（读到仍是默认 256）。
2. Terrain3D 需要相机：没有 clipmap target / active camera 会报 `Cannot find clipmap target or active camera. LODs won't be updated.`，要 `set_camera()` 或 `set_clipmap_target()`。
3. `free_editor_textures` 默认为 true，运行时创建资产会警告「requires Assets be saved to a file」——设成 false。
4. 贴图资产没有 mipmap 会警告（albedo / normal 都要带 mipmap 链）。
5. 图外 `get_height()` 是 `nan`，越界查询必须先 `has_regionp()`。

**关键枚举（实测值）**

- 碰撞：`DISABLED=0`、`DYNAMIC_GAME=1`、`DYNAMIC_EDITOR=2`、`FULL_GAME=3`、`FULL_EDITOR=4`
- region：`SIZE_64` / `128` / `256` / `512` / `1024` / `2048`
- 默认 `mesh_lods=7`、`mesh_size=48`、`vertex_spacing=1.0`

---

## 8. 地图设计可以推倒重来

已确认：**现有地图设计可以抛弃**。这条把 §2.3 里的多条约束直接消掉。

**现在被地图设计绑住的东西**

- 世界是 460 / 480 / 500 / 540 m 的方形、1 m 一格（`scripts/ui/game_menu.gd:139-168`）；`basin` / `rim_start` / `rim_width` 三个几何参数必须联动（`game_menu.gd:114-130`）。
- 盆地 + 外圈山脊是为了「把赛道围住」，外面再堵四堵隐形墙（`main.gd:594-617`）。
- 地形是手工 `ArrayMesh`、`res = world_size + 1`，世界越大生成越慢（`world_gen.gd:100`），所以世界被压在 500 m 量级。
- 路面材质靠自定义 UV / UV2 的赛道空间坐标（§2.3 冲突 1）。

**抛掉之后可以直接改的**

- 世界边长定成 512 / 1024 / 2048 m，region 天然对齐，§2.3 冲突 2 消失；地形不再受 GDScript 生成耗时限制（512² 导入 7 ms）。
- 地貌做成大尺度连续地形：多 region、非方形、赛道穿山谷 / 沿河谷 / 翻山；山脊不再承担「围边」职责。
- 边界用自然地形（山 / 海 / 悬崖）表达，隐形墙退化成兜底。
- 贴图按坡度 / 高度自动混合（`auto_shader_enabled` + `auto_slope`），四套群系共用一套地形逻辑，只换贴图资产与颜色图。
- 地图配置表简化：不再需要 `basin` / `rim_start` / `rim_width` 三件套。
- 赛道长度、宽度、起伏幅度可以放大。

**仍然不该丢的**

- `TrackPath`（赛道几何 + 压平 + 投影）：Terrain3D 不管赛道，赛道逻辑仍是核心。
- `TerrainField` 的噪声：继续当高度来源之一（也可以换成外部工具导出的 heightmap）。
- `PropFactory` 的碰撞体与 `prop_spots`（门禁依赖）。
- 门禁：`test_spawn` / `test_road_uv` / `test_prop_slope` / `test_minimap` 等。

**需要跟着重新设计的**

- 世界边界策略（隐形墙 → 自然边界 + 兜底墙）。
- 小地图：范围、投影、底图来源（可以直接读 Terrain3D 的高度图）。
- 加载阶段耗时预算与进度条阶段划分（`main.gd:290`）。
- 出生点 / 回正 / AI 路径的边界判断（图外是 `nan`）。
- 地图配置表 `MAPS` 的字段。

---

## 9. 阶段 1 实施记录（Sky3D 方案 A，已完成）

**改动**

- `project.godot`：启用两个插件（阶段 0）。
- `scripts/main.gd`
  - 新增 Sky3D 常量（着色器、ScatterLib、云 / 星空 / 月面贴图）与状态变量。
  - `_build_environment()`：`_use_sky3d` 时用 `_build_sky3d_material(env_cfg)` 换掉 `ProceduralSkyMaterial`；WorldEnvironment、太阳光、后处理、图形设置全部不动。
  - `_build_sky3d_material()`：按 SkyDome 的算法补齐派生量（`atm_beta_ray` / `atm_beta_mie` / mie 相位），其余按群系 env 键填；月亮与星空颜色设黑，并给 `moon_matrix` 单位阵——`moon_size` 不能设 0（`normalize(0)` 出 NaN，NaN 乘 0 还是 NaN，会把整片天空染坏）。
  - `_process()`：按 0.1 s 间隔推进云位置（积云 + 卷云两套偏移），避免每帧改天空材质。
  - `--procsky` 命令行开关：退回程序化天空（回退开关）。
  - `_teardown_world()`：清掉材质引用。
- `scripts/gen/biome.gd`：四套群系各加 `atm_day_tint` / `atm_horizon_light_tint` / `atm_thickness` / `atm_turbidity` / `atm_darkness` / `sky_ground` / `cumulus_coverage` / `cirrus_coverage`；旧的天空键保留给 `--procsky`。

**验收**

- 截图：`shots/sky3d_{desert,canyon,snow,forest}.png`，基线 `shots/procsky_desert.png`。云 + 大气散射比原来的纯渐变天空明显好；峡谷首版偏紫（`atm_day_tint` 绿通道压太低），调成 (0.92, 0.93, 0.98) 后正常。
- `make gate` 20 项全绿、`make headless` 0 错误。
- 性能：**本机测不出差异**。1280×720 与 2560×1440、`--disable-vsync` 下两种天空的 FPS 完全一致；CPU 侧渲染耗时 Sky3D 0.17~0.25 ms vs 程序化 0.14~0.18 ms；macOS 的 GPU 计时器返回 0，量不到 GPU 耗时。

**遗留**

- 天空着色器用了 `TIME`（星光闪烁），Godot 会把天空按 REALTIME 处理、radiance 每帧重算——这是理论上的主要开销，本机没有可靠手段量。要保守可显式设 `sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL`，需要在 GPU 吃得住的机器上实测。
- 群系的 `atm_*` 是按截图调的一版，属于美术口味，后续只改 `biome.gd` 的键即可，不用动逻辑。
- 天空与雾的色调还没联动：`env.fog_*` 与体积雾颜色仍是按旧天空配的，换成物理天空后远景雾和天际线的衔接可以再调。

---

## 10. Terrain3D 复验记录（排查「实测失败」）

阶段 0 的实测脚本当时报了几项失败，复验后确认：**Godot 4.7.2 加载 Terrain3D 完全正常，失败项里三项是验证脚本自己的问题，一项是断言选错了 invariant，另外还揪出两处计划里写错的地方。**

**复验脚本**：`tools/verify_terrain3d.gd`（保留，可重复跑）

```
godot --headless --path . -s res://tools/verify_terrain3d.gd   # 数据 / 碰撞 / API
godot --path . -s res://tools/verify_terrain3d.gd              # 上面全部 + GPU 渲染路径 + 截图
```

两种模式现在都是**全部通过、零错误零警告**。

**失败项逐条归因**

| 现象 | 真实原因 | 修法 |
|---|---|---|
| 进程挂死到 300 s 超时 | 在 `_initialize()` 里建节点，那时 root 还没进树，Terrain3D 的 `data` 还没创建；协程抛错中断后没人调 `quit()` | 先 `await` 两帧再建节点 + 加 120 s 看门狗 |
| `region_size` 设 512 读到 256 | 进树前设置被**静默丢弃**（不是缺陷，是使用顺序） | `add_child()` 之后再设 |
| 颜色图读回 0.898 ≠ 0.9 | 颜色图是 8 bit 存储，断言用了 `is_equal_approx` | 容差 1.5/255 |
| 控制图 blend 读回 0.501961 ≠ 0.5 | 同上，控制图也是 8 bit | 容差 1.5/255 |
| 带渲染时 `get_surface_height()` / 碰撞面误差 3.2 mm | **真实差异，不是 bug**：`get_height()` 是原始数据，`get_surface_height()` 是三角化后的真实表面 | 断言改成「射线 vs `get_surface_height()` < 1 mm」（实测 0.02 mm） |
| 「56 个 draw call」却截出全黑图 | **假阳性**：贴图资产用了全零图（黑色 albedo）+ 场景没有环境光；draw call 数量证明不了地形可见 | 贴图填沙色 + 加 `WorldEnvironment`；断言改成「非黑像素占比 > 30%」+ 人工看图 |

**结论**

- 加载：GDExtension 8 个类全部可用，着色器 / 材质 / 碰撞 / 贴图资产 / 自定义着色器接口全部工作。
- GPU 路径：Metal + Forward+ 下地形网格生成、着色器编译、阴影、颜色图染色都正常（`shots/terrain3d_verify.png`），日志零 `SHADER ERROR`。
- **无头模式是 dummy 渲染器，验不到 GPU 路径**——地形类的验证必须带渲染跑一遍并看图，否则会像第一版那样拿到假阳性。

**顺带纠正计划里两处写错的地方**

1. §2.3 冲突 2 原写「图外不会自动延伸成平地」——数据层确实没有高度（`nan`），但材质默认会画 world background 平面（默认 `FLAT`）铺到地平线，要关掉得设 `material.world_background = Terrain3DMaterial.NONE`。
2. §2.3 冲突 3 原写「甚至可以直接用 `data.get_height()`」——不行，`get_height()` 是原始数据，与真实表面差 mm 级；要用射线或 `get_surface_height()`。

---

## 11. road-generator 评估

版本 0.9.5，MIT（© 2024 Moo-Ack! Productions），logo 来自 Kenney。

**定位**：编辑器驱动的 3D 公路 / 街道生成器，带车道跟随的交通 AI。
节点模型：`RoadManager` → `RoadContainer` → `RoadPoint` / `RoadSegment` / `RoadIntersection` / `RoadLane` / `RoadLaneAgent`。

**与 Terrain3D 的关系：互补，不重复。** 它自带 `connectors/terrain3d_road_connector.gd`（`RoadTerrain3DConnector`），专门去压平 Terrain3D 的地形（`APPROXIMATE` / `RAYCAST` / `BOTH` 三种方法 + `edge_margin` + `edge_falloff`，另有 `bake_holes` 在路面下打洞）。官方就是把两者当一套用的。

**唯一的功能重叠**：按道路压平地形。我们有 `world_gen.gd:145-154`（`ROAD_HALF_WIDTH = 4` + `ROAD_FEATHER = 15`）。路线不同，不冲突：它是「先有路网网格，再回头改地形」，我们是「先算好高度场，路面并进地形」。

**与我们项目的冲突**

- 它给道路生成自己的 `StaticBody3D`；我们刻意把路面并进地形高度场（`main.gd:585`：路面与碰撞高度场完全同面）。
- 它的材质要求 trimsheet UV 布局（车道线 / 路缘 / 沟槽）；我们要的是泥土路面 + 橙色边线 + 路肩色带 + 赛道空间 UV。
- 车道 / 交通 AI 对竞速没用（我们的 AI 走赛车线）；路口是街道交叉口，不是赛道分叉。
- 工作流是编辑器摆路点、存场景；我们的地图是运行时按种子生成的。它自带的 `demo/procedural_generator` 演示了运行时用代码加 `RoadPoint`，但 demo 自己也说明这样生成的路很生硬、每帧加路点会卡顿。

**可借鉴的（当参考实现，不直接接入）**

1. 连接器的压平算法 `flatten_terrain_via_roadsegment_approx` / `_raycast`：阶段 2/3 要把 `TrackPath` 的压平写进 Terrain3D 高度图时的现成范式。核心函数在编辑器外也能跑（`_get_editor_history()` 在编辑器外返回 null，undo 分支自动跳过；只有自动刷新信号是编辑器专属）。
2. `bake_holes`：阶段 3 若走「独立路面带」方案，把路面下的地形挖洞避免穿插，正是这个。

**验证**：Godot 4.7.2 下导入 0 错误，12 个脚本（含 `plugin.gd` 与连接器）全部加载成功，`RoadManager` / `RoadContainer` / `RoadPoint` / `RoadIntersection` / `RoadLane` / `RoadLaneAgent` / `RoadTerrain3DConnector` 的 class_name 已注册（`RoadSegment` 无 class_name，靠 preload 引用）。插件未启用。

**结论**：不接入，只当参考。以后要加铺装公路图再整体启用。

---

## 12. 三个包的目录取舍

当前合计约 135 MB（sky_3d 12M、terrain_3d 98M、road-generator 25M）。

| 目录 | 体积 | 被谁引用 | 建议 |
|---|---|---|---|
| `addons/sky_3d/demo` | 684K | 无 | **删** |
| `addons/sky_3d/assets/textures/noise2.png` | — | 无（`SkyIcon.png` 被 `src/Plugin.gd` 引用，要留） | **删** |
| `addons/sky_3d/assets/thirdparty`（月亮 + 银河） | 10.6M | 我们的 `main.gd` preload 3 张；`src/SkyDome.gd` 的常量也 preload | 留（要删得连 `SkyDome.gd` / `Sky3D.gd` / `TimeOfDay.gd` / `Plugin.gd` 一起删——方案 A 不用这些节点，但等于把插件改成自己的分支） |
| `addons/terrain_3d/demo` | 28M | 无 | **删** |
| `addons/terrain_3d/csharp` | 252K | 无（只有 C# 项目用） | **删** |
| `addons/terrain_3d/bin` 的 android / ios / web | 约 24M | `terrain.gdextension` 列出；我们只导出 Windows / macOS / Linux | 可删（以后要导出移动端 / 网页得重新下回来） |
| `addons/terrain_3d/bin` 的 Windows / macOS / Linux（debug + release） | 约 32M | 必需（debug 是编辑器里跑游戏时用的） | 留 |
| `addons/terrain_3d/brushes` | 14M | 编辑器插件（`src/tool_settings.gd:28`、`menu/terrain_menu.gd:74`） | 留 |
| `addons/road-generator/demo` | 18M（gifs 9.9M） | 只有文档注释里的 URL | **删** |
| `addons/road-generator/custom_containers` | 5.1M | `ui/rc_submenu.gd:3` | 留 |

删完 demo + csharp + noise2 约剩 88 MB；再删移动端 / 网页二进制约剩 64 MB。

**实际执行（2026-12-08）：只删了三个包的 demo 目录**（sky_3d 684K、terrain_3d 28M、road-generator 18M），135 MB → 89 MB。`csharp`、移动端 / 网页二进制、`noise2.png` 暂时保留——以后真要精简再按上表处理。三个 demo 目录是移进回收站的，需要时可以从回收站恢复或重新下载。

**注意**：`addons/terrain_3d/bin` 里是六个平台的二进制，一旦提交进 git 就永久留在历史里（`git rm` 只是从工作区删掉，历史体积不会降）。如果介意仓库体积，替代方案是把 `addons/` 整个加进 `.gitignore`，在 README 里写获取方式——但那样克隆下来不能直接跑。
