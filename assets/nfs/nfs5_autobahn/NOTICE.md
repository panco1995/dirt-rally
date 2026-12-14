# 来源声明：autobahn

赛道数据来自 EA 的《Need for Speed 5 (Porsche Unleashed)》，
文件 `GameData/Track/autobahn.crp`（道路样条 / 分段）、`GameData/Track/racer/work/autobahn{0,1}.lsp`
（AI 赛车线）、`GameData/Track/autobahn.jnc`（交叉口权重）、`GameData/Track/autobahn_fstart.scn`
（起终点）。

解析工具：[TailsLab](https://github.com/AndyGura/tailslab)（Apache-2.0）——
它的许可只覆盖它自己的代码，不覆盖 EA 的数据。

本目录里只有**数据**：坐标、路面宽度、车道、横坡、赛车线。
没有 EA 的贴图、模型、网格、音频。

## 统计

| 项 | 值 |
|---|---|
| 赛道 | autobahn |
| 长度 | 2353.1 m |
| 闭合 | False |
| 最小半径 | 140.3 m |
| 最大纵坡 | 13.35% |
| 包围盒 | x -752..752 / z -381..381 |

数据由 `tools/import_nfs5_track.py` 生成。
