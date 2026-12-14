# nfs5_alps —— 烘焙后的 NFS5 几何体

由 `tools/bake_nfs5_model.mjs` 从 TailsLab 导出的 `geometry.obj` 烘焙而来。
**不是手工编辑的文件**，改赛道要改源几何体再重新烘焙。

| 项 | 值 |
|---|---|
| 三角数 | 13686 |
| 顶点数 | 41058 |
| 面片组 | 88 |
| 材质 | 76 |
| 世界半边长 | 850 m |

顶点格式：位置 3 + 法线 3 + UV 2（float32）；索引 uint32。

## 来源与授权

几何与贴图来自 EA 的《Need for Speed 5 (Porsche Unleashed)》的 `alps` 赛道，
版权归 EA Canada / EA Games。转换工具是 [TailsLab](https://github.com/AndyGura/tailslab)（Apache-2.0，
许可只覆盖它自己的代码）。
