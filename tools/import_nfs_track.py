#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 TailsLab 导出的 NFS 赛道转成本项目的「外置赛道」数据。

背景
----
本项目的赛道一直是程序化生成的（TrackPath._plan 合成蛇形 / 环线）。
想拿一条**真实赛道**（弯道半径、纵坡、路宽都来自原游戏）来验证整条链路，
数据源是 TailsLab（Apache-2.0，NFS 1–9 文件格式逆向）导出的 NFS4 赛道。

导出的 `vroad.json` 是 NFS 的「虚拟道路」数据：每个切片一行，带
- ref_point    路面参考点（就是道路中心线）
- normal       路面法线（可推出横坡）
- forward/right 前进 / 右向量
- left_wall / right_wall  中心线到两侧护墙的距离
- left_lane_width / right_lane_width  车道宽度

坐标轴
------
NFS 用**左手系**（x 右、y 上、z 前），Godot 是右手系（x 右、y 上、z 朝观察者），
两边「右向量」的算法相反。直接搬过来会让弯道横坡反掉（车在弯里往外滑）。

本项目 TrackPath.right_of(dir) = (-dir.z, 0, dir.x)（车头朝 -Z 时右手边是 +X）。
要让 NFS 的 right 映射过去之后仍然等于 right_of(映射后的 forward)，唯一解是
**对 x 取反**：

    Godot = (-nfs.x, nfs.y, nfs.z)

这是个镜像（det = -1），NFS 左手系 → Godot 右手系必须镜像一次。
镜像不会毁掉赛道：横坡跟着一起翻，弯道还是同一个弯，只是左右换了边。

用法
----
    python3 tools/import_nfs_track.py \
        --export /path/to/NFS4_GT1.FRD \
        --out assets/nfs/nfs4_alpine \
        --name nfs4_alpine \
        --start 300 --slices 240

产物
----
    route.json   路线中心线（Godot 坐标，米），已居中到世界原点
    NOTICE.md    来源与许可声明（EA 的资产，**不进版本库、不进发行包**）

⚠️ 版权
-------
赛道几何来自 EA 的《Need for Speed 4》。TailsLab 的 Apache-2.0 只覆盖它自己的代码。

本脚本只提取**道路中心线**（一串三维坐标），不带 EA 的贴图、模型、网格。
数据进了版本库和发行包，来源在这里写清楚：

    assets/nfs/<名字>/NOTICE.md
"""

import argparse
import json
import math
import os
import sys

# NFS 的坐标轴 → Godot。只对 x 取反（左手系 → 右手系必须镜像一次，见文件头说明）。
def nfs_to_godot(p):
    return (-p[0], p[1], p[2])


def polyline_length(pts):
    return sum(math.dist(a, b) for a, b in zip(pts, pts[1:]))


def bbox(pts):
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    zs = [p[2] for p in pts]
    return (min(xs), min(ys), min(zs), max(xs), max(ys), max(zs))


SAMPLE_SPACING = 1.34     ## TrackPath.SAMPLE_SPACING（米）
PROFILE_LOOK_M = 18.0    ## TrackPath.PROFILE_LOOK_M（米）
PROFILE_SMOOTH = 5       ## TrackPath.PROFILE_SMOOTH（采样点）


def resample(pts, closed, spacing):
    """等距重采样（按**平面**弧长算，y 沿线插值）——跟 TrackPath._resample3 一样。

    必须先重采样再算半径：Godot 的半径剖面是**按点数**取窗口的
    （k = 18 m / 采样间距），直接在 6 m 一片的原始切片上算，窗口就不是 18 m 了，
    量出来的半径会偏小（实测 10.8 m vs Godot 的 31.6 m）。
    """
    n = len(pts)
    segs = n if closed else max(n - 1, 1)
    cum = [0.0]
    for i in range(segs):
        a, b = pts[i], pts[(i + 1) % n]
        cum.append(cum[-1] + math.hypot(b[0] - a[0], b[2] - a[2]))
    total = cum[segs]
    count = max(8, int(round(total / spacing)))
    out = []
    j = 0
    denom = float(count if closed else max(count - 1, 1))
    for i in range(count):
        target = total * float(i) / denom
        while j < segs - 1 and cum[j + 1] < target:
            j += 1
        seg = cum[j + 1] - cum[j]
        f = 0.0 if seg <= 0.0001 else (target - cum[j]) / seg
        a, b = pts[j], pts[(j + 1) % n]
        out.append(tuple(a[k] + (b[k] - a[k]) * f for k in range(3)))
    return out


def radius_profile(pts, closed, look_m=PROFILE_LOOK_M, smooth=PROFILE_SMOOTH):
    """跟 TrackPath.build_profiles_for 同一套算法。

    切线窗口 = look_m 米（换算成点数 k = look_m / ds），
    半径 = look_m / 切线夹角，窗口内取最小（保守）。

    在这里算一遍，是为了在导入阶段就能知道这条赛道有多急 ——
    免得进游戏了才发现 AI 在发卡弯里跑飞。
    """
    n = len(pts)
    if n < 8:
        return []
    segs = n if closed else max(n - 1, 1)
    cum = [0.0]
    for i in range(segs):
        a, b = pts[i], pts[(i + 1) % n]
        cum.append(cum[-1] + math.hypot(b[0] - a[0], b[2] - a[2]))
    ds = cum[segs] / max(segs, 1)
    k = max(2, min(int(round(look_m / ds)), n // 3))

    def tangent(idx):
        # 中心差分（跟 TrackPath._tangent3 一样）：前后各一个采样点之差。
        # 用前向差分的话，弯道上的转角会大出一截，量出来的半径偏小。
        if closed:
            a, b = pts[(idx - 1) % n], pts[(idx + 1) % n]
        else:
            a = pts[max(idx - 1, 0)]
            b = pts[min(idx + 1, n - 1)]
        d = (b[0] - a[0], b[1] - a[1], b[2] - a[2])
        ln = math.sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2])
        if ln < 1e-9:
            return (0.0, 0.0, 0.0)
        return (d[0] / ln, d[1] / ln, d[2] / ln)

    radius = []
    for i in range(n):
        i1 = i if closed else min(i, n - 1 - k)
        t1 = tangent(i1)
        t2 = tangent(i1 + k)
        dot = max(-1.0, min(1.0, t1[0] * t2[0] + t1[1] * t2[1] + t1[2] * t2[2]))
        dth = min(math.acos(dot), math.pi)
        radius.append(look_m / max(dth, 0.0005))
    # 窗口内取最小（保守）
    out = []
    for i in range(n):
        r = 1e9
        for j in range(-smooth, smooth + 1):
            r = min(r, radius[(i + j) % n])
        out.append(r)
    return out


def min_separation(pts, closed, min_arc=100.0):
    """两条**不相邻**的路段之间最近的平面距离（米）。

    为什么必须查：路面是沿中心线铺的 ribbon，半宽 ROAD_HALF_WIDTH = 4 m。
    两条腿靠得太近的时候，ribbon 会互相压过去 —— 看着像一条更宽的路，
    但路面高度取的是「最近的那条路」，两半路面的高度不一样就会打架。

    本项目自己生成的赛道有 MIN_SEP = 32 m 的硬约束（4 m 路面 + 6 m 护栏 + 余地）。
    外置赛道没有这个约束（真实赛道的发卡弯就是这么窄），
    所以这里算一遍，至少要知道窄到什么程度。

    相邻的采样点（弧长相距小于 min_arc）不算 —— 那是同一条腿自己。
    """
    n = len(pts)
    cum = [0.0]
    for i in range(n - 1):
        a, b = pts[i], pts[i + 1]
        cum.append(cum[-1] + math.hypot(b[0] - a[0], b[2] - a[2]))
    total = cum[-1]
    best = 1e9
    best_pair = (0, 0)
    for i in range(n):
        for j in range(i + 2, n):
            if closed and (i == 0 and j == n - 1):
                continue
            if cum[j] - cum[i] < min_arc:
                continue
            d = math.hypot(pts[i][0] - pts[j][0], pts[i][2] - pts[j][2])
            if d < best:
                best = d
                best_pair = (i, j)
    return best, best_pair, total


def grade_profile(pts, closed):
    n = len(pts)
    segs = n if closed else n - 1
    cum = [0.0]
    for i in range(segs):
        a, b = pts[i], pts[(i + 1) % n]
        cum.append(cum[-1] + math.hypot(b[0] - a[0], b[2] - a[2]))
    ds = cum[segs] / max(segs, 1)
    out = []
    for i in range(n):
        ia = i if closed else min(i, n - 2)
        ib = (ia + 1) % n
        out.append((pts[ib][1] - pts[ia][1]) / ds)
    return out, ds


NOTICE_TEMPLATE = """# {name} — 来源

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
    python3 tools/import_nfs_track.py \\
        --export /tmp/nfs_out/nfs4/NFS4_GT1.FRD \\
        --out assets/nfs/{name} --name {name} \\
        --start 300 --slices 240
"""


def main():
    ap = argparse.ArgumentParser(description="NFS 赛道 → 本项目外置赛道数据")
    ap.add_argument("--export", required=True,
                    help="TailsLab 导出的赛道目录（里面要有 vroad.json）")
    ap.add_argument("--out", required=True, help="输出目录，例如 assets/nfs/nfs4_alpine")
    ap.add_argument("--name", required=True, help="这张图的名字（写进 route.json 和 NOTICE）")
    ap.add_argument("--start", type=int, default=0, help="从第几个切片开始")
    ap.add_argument("--slices", type=int, default=0, help="取多少个切片（0 = 到结尾）")
    ap.add_argument("--closed", action="store_true", help="这段路线是闭合环（默认按开放路段处理）")
    ap.add_argument("--source", default="", help="来源说明（写进 route.json）")
    args = ap.parse_args()

    vroad_path = os.path.join(args.export, "vroad.json")
    if not os.path.isfile(vroad_path):
        print("找不到 %s —— 先用 TailsLab 把赛道导出来" % vroad_path, file=sys.stderr)
        return 1

    with open(vroad_path, "r", encoding="utf-8") as f:
        vroad = json.load(f)
    if not isinstance(vroad, list) or not vroad:
        print("vroad.json 格式不对（要的是切片数组）", file=sys.stderr)
        return 1

    total = len(vroad)
    start = max(0, min(args.start, total - 2))
    count = args.slices if args.slices > 0 else total - start
    count = min(count, total - start)
    if count < 16:
        print("切片太少（%d），做不出一条路" % count, file=sys.stderr)
        return 1

    # NFS 游戏坐标 → Godot 坐标
    godot_pts = []
    for rec in vroad[start:start + count]:
        p = rec["ref_point"]
        godot_pts.append(nfs_to_godot((float(p["x"]), float(p["y"]), float(p["z"]))))

    closed = args.closed
    # 闭合环：末点连回首点（vroad 的第一片和最后一片是相邻的）
    if closed:
        godot_pts.append(godot_pts[0])

    # 居中：包围盒中心挪到世界原点
    minx, miny, minz, maxx, maxy, maxz = bbox(godot_pts)
    cx = (minx + maxx) * 0.5
    cz = (minz + maxz) * 0.5
    godot_pts = [(p[0] - cx, p[1], p[2] - cz) for p in godot_pts]
    minx, miny, minz, maxx, maxy, maxz = bbox(godot_pts)

    length = polyline_length(godot_pts)
    # 半径 / 纵坡剖面必须在**重采样之后**算（Godot 的窗口是按点数取的）
    sampled = resample(godot_pts, closed, SAMPLE_SPACING)
    radii = radius_profile(sampled, closed)
    grades, ds = grade_profile(sampled, closed)
    min_r = min(radii)
    max_g = max(abs(g) for g in grades)
    sep, sep_pair, arc_total = min_separation(godot_pts, closed)
    # 路面半宽 4 m → 两条腿中心线至少要隔 8 m，否则 ribbon 互相压。
    # 实际还要留护栏和过渡带，10 m 是「不至于立刻穿帮」的底线。
    sep_ok = sep >= 10.0

    out_dir = args.out
    os.makedirs(out_dir, exist_ok=True)
    route = {
        "name": args.name,
        "source": args.source or "NFS4 GT1 (Alpine) via TailsLab",
        "closed": closed,
        "length": round(length, 2),
        "bbox": [round(minx, 2), round(minz, 2), round(maxx, 2), round(maxz, 2)],
        "min_radius": round(min_r, 2),
        "max_grade": round(max_g, 4),
        "min_separation": round(sep, 2),
        "points": [[round(p[0], 3), round(p[1], 3), round(p[2], 3)] for p in godot_pts],
    }
    with open(os.path.join(out_dir, "route.json"), "w", encoding="utf-8") as f:
        json.dump(route, f, ensure_ascii=False, separators=(",", ":"))

    with open(os.path.join(out_dir, "NOTICE.md"), "w", encoding="utf-8") as f:
        f.write(NOTICE_TEMPLATE.format(name=args.name))

    print("赛道 %s 导入完成" % args.name)
    print("  切片      : %d（从第 %d 片起）" % (count, start))
    print("  长度      : %.1f m" % length)
    print("  包围盒    : %.1f x %.1f m（已居中到原点）" % (maxx - minx, maxz - minz))
    print("  高程范围  : %.1f ~ %.1f m" % (miny, maxy))
    print("  最小半径  : %.1f m" % min_r)
    print("  最大纵坡  : %.1f%%" % (max_g * 100))
    print("  最近腿距  : %.1f m%s" % (sep, "" if sep_ok else "  ← 太窄，路面 ribbon 会互相压"))
    print("  输出      : %s/route.json" % out_dir)
    return 0 if sep_ok else 2


if __name__ == "__main__":
    sys.exit(main())
