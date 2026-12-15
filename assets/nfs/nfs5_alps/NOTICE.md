# nfs5_alps — 来源

赛道几何来自 EA 的《Need for Speed 5 (Porsche Unleashed)》的 **alps** 赛道。

| 项 | 内容 |
|---|---|
| 源游戏 | NFS5 — Porsche Unleashed，赛道 `alps` |
| 原始素材 | EA Canada / EA Games |
| 几何来源 | TailsLab `convert` 从游戏本体的 `GameData/Track/alps.*` 导出的赛道网格（`geometry.obj` + `material.mtl` + `textures/`）；中间产物不入库 |
| 本目录内容 | 赛道中心线（`route.json`）+ 逐点半宽 + 转换好的模型（`model/`） |

## 中心线是怎么来的

手上只有 TailsLab 导出的**几何体**，没有 NFS5 的道路样条（`.crp`），
所以路线是从网格本身反推出来的：

1. 把路面三角（物件名以 `RD` 开头）栅格化成平面占用图（1 m/格），顺手记下每格路面高程；
2. 算每格到最近非路面格子的欧氏距离（精确 EDT）；
3. 沿路走中轴 —— 每步挑距离最大的邻格，那里就是路最宽处（中线），
   该格的距离值就是半路宽；
4. 高程查栅格取，纵断面做滑动平均 + 限坡（22%），最后居中到世界原点。

模型（`model/model.bin` + `model/textures/`）是同一份几何体按引擎格式转换出来的，
转换时用的坐标变换记在 `source_transform.json` 里 —— 模型和中心线必须用**同一套**变换，
否则模型会跟路线错开。

## 统计

| 项 | 值 |
|---|---|
| 赛道 | alps（全程约 10.7 km 的闭合山路，本目录取其中一段） |
| 长度 | 1911.6 m |
| 闭合 | False（开放赛段） |
| 最小半径 | 24.9 m |
| 最大纵坡 | 22.0 % |
| 包围盒 | x -154..154 / z -724..724 |
| 最近腿距 | 15.9 m |
| 路面半宽 | 3.6 ~ 6.7 m（中位 4.1 m） |

## 重新导入

导入工具（几何体 → 中心线 / 模型）已经移出仓库，资产在外部准备好后放进本目录即可。
仓库里只保留成品，格式说明见 `scripts/gen/model_map.gd`，
离线校验用 `node tools/check_route.mjs route.json` 和 `node tools/check_model.mjs model/model.bin`。
