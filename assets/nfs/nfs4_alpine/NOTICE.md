# nfs4_alpine — 来源

赛道几何来自 EA 的《Need for Speed 4 (High Stakes)》。

| 项 | 内容 |
|---|---|
| 源游戏 | NFS4 — 赛道文件 `GT1.FRD`（第一张图 = Alpine 山道） |
| 转换工具 | [TailsLab](https://github.com/AndyGura/tailslab)（原 NFS Resources Converter），Apache-2.0 |
| 原始素材 | EA Canada / EA Games |
| 提取方式 | `vroad.json`（NFS 的「虚拟道路」数据）里的路面参考点 = 道路中心线 |
| 提取脚本 | `tools/import_nfs_track.py` |
| 本目录内容 | **只有道路中心线**（一串三维坐标）。没有贴图、模型、网格、音频 |

## 重新生成

    # 1. 用 TailsLab 把赛道导出来（TailsLab 的测试语料里就有 NFS4 的赛道文件）
    python run.py convert test/golden_corpus/NFS4_GT1.FRD --out /tmp/nfs_out/nfs4

    # 2. 转成路线路线文件
    python3 tools/import_nfs_track.py \
        --export /tmp/nfs_out/nfs4/NFS4_GT1.FRD \
        --out assets/nfs/nfs4_alpine --name nfs4_alpine \
        --start 300 --slices 240
