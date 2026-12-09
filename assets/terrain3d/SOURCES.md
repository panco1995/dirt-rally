# 地形 / 路面素材来源

本目录的所有贴图都不是程序化生成的，是从 [ambientCG](https://ambientcg.com/) 下载的
**CC0 1.0 Universal（公有领域）** 写实 PBR 素材，用 `tools/pack_terrain3d_textures.py`
重新打包成 Terrain3D 要的通道格式。

CC0 = 公有领域：可商用、可修改、不用署名。本项目仍然在下面写明出处，是为了让
"这张图是哪来的"随时能查到，不是为了满足署名要求。

## 素材清单

| 打包后的文件名 | ambientCG assetId | 官方名称 | ambientCG 标签 | 用途 |
|---|---|---|---|---|
| `sand_albedo.png` / `sand_normal.png` | `Ground097` | Ground 097 | beach, desert, dry, eroded, grainy | 沙漠地面 |
| `redrock_albedo.png` / `redrock_normal.png` | `Ground110` | Ground 110 | brown, dirt, gravel, rocky, rough | 峡谷地面（红土 / 碎石） |
| `snow_albedo.png` / `snow_normal.png` | `Snow010A` | Snow 010 A | clean, snow, white | 雪原地面 |
| `grass_albedo.png` / `grass_normal.png` | `Grass008` | Grass 008 | grass, lawn | 草原地面 |
| `rock_albedo.png` / `rock_normal.png` | `Rock063` | Rock 063 | cliff, cracked, mossy, rock, rough | 山脊岩石 |
| `dirt_albedo.png` / `dirt_normal.png` | `Ground108` | Ground 108 | debris, dirt, gravel, rubble, riverbed | 土路面（沙漠 / 雪原 / 草原） |
| `asphalt_albedo.png` / `asphalt_normal.png` | `Asphalt033` | Asphalt 033 | asphalt, granular, matte, pavement, road | 沥青路面（高速段用） |

`raw_dirt_*` / `raw_redrock_*` / `raw_asphalt_*` 是路面 shader 直接采样用的**分离**贴图
（颜色 / 法线 / 粗糙度各一张，不打包成 Terrain3D 通道格式）。

路面是**混合**的：高速直道用沥青，弯道和岔出去的越野支线用土路
（权重按弯道半径算，见 `scripts/gen/road_mesh.gd` 的 `_surface_mask`）。

## 打包脚本

```bash
python3 tools/pack_terrain3d_textures.py
```

脚本做两件事：

1. 把 ambientCG 的分离 PBR 图（`*_Color.jpg` / `*_NormalGL.jpg` /
   `*_Displacement.jpg` / `*_Roughness.jpg`）压成 Terrain3D 要的两张：
   - `*_albedo.png`：`RGB = 颜色`，`A = 高度`（Displacement）
   - `*_normal.png`：`RGB = (nx, nz, ny)`，`A = 粗糙度`
2. 路面用的两张单独存成 `raw_*`，原样保留，不走 Terrain3D 通道格式。

### 法线通道为什么要对调绿蓝

Terrain3D 的着色器按 `nrm.xyz = fma(nrm.xzy, vec3(2.0), vec3(-1.0))` 解包，
也就是把文件里的 `(x, z, y)` 还原成 `(x, y, z)`。而 Godot 的 `NormalGL` 存的是
`(nx, ny, nz)`，所以打包时要把 **ny 和 nz 对调**。搞反了法线会整体歪 90°，
地表看起来像被削掉一块。

### AO 通道去哪了

Terrain3D 1.x 没有独立的 AO 槽（1.1 里 `albedo.a` 已经被高度占了），
所以贴图级 AO 没有打包进来。代价是地形少了贴图自带的遮蔽感，
在坡面和悬崖根部会略微发平 —— 用光影和法线补回来了大半。

## 下载地址

每套素材的 1K-JPG 压缩包（约 5~10 MB）：

```bash
curl -sL -o Ground097.zip "https://ambientcg.com/get?file=Ground097_1K-JPG.zip"
```

脚本从 `/tmp/acg/<assetId>.zip` 读取，解压到 `/tmp/acg/_x_<assetId>/`。
zip 不在就跳过该套（不会清空已有产物）。
