# nfs5_alps — 来源

赛道几何来自 EA 的《Need for Speed 5 (Porsche Unleashed)》的 **alps** 赛道。

| 项 | 内容 |
|---|---|
| 源游戏 | NFS5 — Porsche Unleashed，赛道 `alps` |
| 原始素材 | EA Canada / EA Games |
| 几何来源 | `assets/nfs/NFS5/alps/geometry.obj`（TailsLab `convert` 导出的赛道网格）+ `material.mtl` + `textures/` |
| 提取脚本 | `tools/import_nfs5_geometry.mjs` |
| 本目录内容 | **只有赛道中心线和逐点半宽**。没有贴图、模型、网格、音频 |

## 为什么用几何体而不是道路样条

`tools/import_nfs5_track.py` 从 NFS5 的道路样条（`.crp`）里提取路线，
前提是手上有游戏本体。这里手上只有 TailsLab 导出的**几何体**，
所以路线是从网格本身反推出来的：

1. 把路面三角（物件名以 `RD` 开头）栅格化成平面占用图（1 m/格），顺手记下每格路面高程；
2. 算每格到最近非路面格子的欧氏距离（精确 EDT）；
3. 沿路走中轴 —— 每步挑距离最大的邻格，那里就是路最宽处（中线），
   该格的距离值就是半路宽；
4. 高程查栅格取，纵断面做滑动平均 + 限坡（22%），最后居中到世界原点。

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

## 重新生成

```bash
node tools/import_nfs5_geometry.mjs \
    --obj assets/nfs/NFS5/alps/geometry.obj \
    --out assets/nfs/nfs5_alps --name nfs5_alps \
    --auto --length 1900 --min-sep 0
```

`--auto` 会扫描所有候选窗口，挑「腿距够大、弯不算太急、纵坡有起伏」的一段；
`--scan` 只打印体检报告、不写文件。
