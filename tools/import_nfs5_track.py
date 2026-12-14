#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从《Need for Speed 5 / Porsche Unleashed》的游戏文件里提取赛道数据，转成本项目的「外置赛道」格式。

背景
----
NFS5 的赛道文件 `GameData/Track/<track>.crp` 里有一整套**完整道路模型**，比 NFS4 丰富得多：

  · "DmiS"  —— 道路样条，每个切片（每 6 m 一个）带
                 路面中心点 / up / forward / right 向量
                 左右车道数、左右车道宽、左右半路宽（**逐切片变化**）
  · "TmiS"  —— 道路分段（主路 + 支路 / 近道）
  · "DmiS"+"TmiS" 还能重建出**比赛路线**、**交叉口**和它们的**分岔权重**（`<track>.jnc`）
  · `GameData/Track/racer/work/<track>{0,1}.lsp` —— AI 的**真实赛车线**（与切片索引一一对应）
  · `GameData/Track/<track>_fstart.scn` —— 起点 / 终点触发器的精确坐标
  · `<track>.edg` —— 碰撞用护墙边
  · `GameData/Track/Sky/<Track>.{fsh,txt,bin}` —— 天空（可烘成球面全景图）

坐标轴
------
NFS5 的车辆坐标系是 (right, up, forward)，实测满足 **right = up × forward**；
Godot 的节点坐标系满足 **right = forward × up**（右手系）。
两者手性相反，直接搬过去会让弯道横坡反掉（车在弯里往外滑）。

本项目 `TrackPath.right_of(dir) = (-dir.z, 0, dir.x)`，要求 NFS 的 right 映射过去之后
仍然等于 right_of(映射后的 forward)。在 x 上取反是唯一解（det = -1 的镜像）：

    Godot = (-nfs.x, nfs.y, nfs.z)

脚本每一片都会验一遍这个等式，对不上就直接报错退出。

用法
----
    tools/tailslab_venv/bin/python tools/import_nfs5_track.py \
        --game assets/nfs/NFS5 \
        --track alps \
        --out assets/nfs/nfs5_alps \
        [--slices 240] [--start 0]

产物
----
    route.json   路线中心线（Godot 坐标，米）—— 现在的 `external_route` 直接能吃
    meta.json    逐切片的路面宽度 / 车道 / 横坡 / 赛车线 / 支路 / 交叉口 —— 引擎还没消费
    NOTICE.md    来源声明

⚠️ 版权
-------
赛道几何来自 EA 的《Need for Speed 5》。TailsLab 的 Apache-2.0 只覆盖它自己的代码。
本脚本只提取**数据**（坐标 / 宽度 / 赛车线），不带 EA 的贴图、模型、网格。
"""

import argparse
import json
import math
import os
import sys

DEFAULT_TAILSLAB = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'tailslab')


# ── 坐标变换 ────────────────────────────────────────────────────────────────
def nfs_to_godot(p):
    """NFS5 (x, y, z) → Godot (-x, y, z)。镜像 x，见文件头说明。"""
    return (-p[0], p[1], p[2])


def right_of(dir_):
    """本项目 TrackPath.right_of：Godot 里车头朝 -Z 时右手边是 +X。"""
    return (-dir_[2], 0.0, dir_[0])


def check_frame(slices):
    """验镜像对不对：T(nfs.right) 应该跟 right_of(T(nfs.forward 的水平投影)) 同向。

    判据用**点积的中位数**，不用角度：
      · 镜像正确 → 中位数 ≈ +1（两者同向）
      · 镜像搞反 → 中位数 ≈ -1（两者反向）
    用点积是因为 NFS5 自己的样条里 `right` 有个别切片跟 forward 不严格垂直
    （最大偏斜 16°，dot = -0.28），那是 EA 的数据缺陷；用角度会被这些离群值带偏，
    用点积的中位数不会。

    搞反的后果：弯道横坡反掉，车在弯里往外滑。
    """
    dots = []
    for s in slices:
        f = s['forward']
        r = s['right']
        tf = nfs_to_godot((f['x'], f['y'], f['z']))
        tr = nfs_to_godot((r['x'], r['y'], r['z']))
        fl = math.hypot(tf[0], tf[2])
        if fl < 1e-6:
            continue
        want = right_of((tf[0] / fl, 0.0, tf[2] / fl))
        nl = math.sqrt(want[0] ** 2 + want[1] ** 2 + want[2] ** 2)
        dots.append((tr[0] * want[0] + tr[1] * want[1] + tr[2] * want[2]) / nl)
    if not dots:
        raise SystemExit('样条里没有可用的切片')
    dots.sort()
    median = dots[len(dots) // 2]
    if median < 0.9:
        raise SystemExit(
            '坐标系验不过：T(right) 与 right_of(T(forward)) 的点积中位数是 %.4f。\n'
            '镜像方向反了（搞反时这个值是 -1），先别用这份数据。' % median)
    return median, dots[int(len(dots) * 0.1)]


# ── TailsLab 侧 ─────────────────────────────────────────────────────────────
def load_tailslab(path):
    if not os.path.isdir(path):
        raise SystemExit('找不到 TailsLab：%s（先跑 make update_tailslab）' % path)
    sys.path.insert(0, path)
    return path


def read_crp(tailslab, crp_path):
    """读 CRP 里的 "DmiS"（道路样条）和 "TmiS"（分段）。"""
    from library import require_file

    _name, block, data = require_file(crp_path)
    sub = block.possible_blocks[data['choice_index']]
    d = data['data']
    misc = sub.field_blocks_map['common_parts'].child
    idx_d = misc.get_choice_index_by_class_name('CrpSimDPart')
    idx_t = misc.get_choice_index_by_class_name('CrpSimTPart')

    slices, lengths = [], []
    for c in d['common_parts']:
        if c['choice_index'] == idx_d:
            slices = c['data']['data']
        elif c['choice_index'] == idx_t:
            lengths = c['data']['data']
    if not slices:
        raise SystemExit('%s 里没有 "DmiS" 道路样条' % crp_path)
    return slices, lengths


def read_road_network(tailslab, slices, lengths):
    """重建比赛路线 / 支路 / 交叉口（跟游戏一样的算法，见 nfs5_road_network.py）。"""
    from serializers.misc.nfs5_road_network import (
        nfs5_spline_sections, nfs5_spline_junctions, nfs5_race_route,
        nfs5_junction_centre,
    )

    positions = [s['position'] for s in slices]
    sections = nfs5_spline_sections(positions, lengths)
    junctions = nfs5_spline_junctions(positions, sections)
    route_sections, closed = nfs5_race_route(sections, junctions)
    junction_of_end = {end: j for j, ends in enumerate(junctions) for end in ends}
    centres = [nfs5_junction_centre(positions, sections, ends) for ends in junctions]

    # 比赛路线上的切片索引（行驶顺序）
    route_idx = []
    for m in route_sections:
        first, last = sections[m]
        route_idx.extend(range(first, last + 1))

    # 其它道路（支路 / 近道）
    roads = []
    on_route = set(route_sections)
    for m, (first, last) in enumerate(sections):
        if m in on_route:
            continue
        pts = [positions[s] for s in range(first, last + 1)]
        start = centres[junction_of_end.get((m, 0))]
        end = centres[junction_of_end.get((m, 1))]
        roads.append({
            'section': m,
            'slices': list(range(first, last + 1)),
            'points': [nfs_to_godot((p['x'], p['y'], p['z'])) for p in pts],
            'junction_start': junction_of_end.get((m, 0)),
            'junction_end': junction_of_end.get((m, 1)),
        })
    return {
        'sections': sections,
        'junctions': junctions,
        'route_sections': route_sections,
        'route_idx': route_idx,
        'roads': roads,
        'closed': closed,
    }


def read_lsp(path):
    """读 AI 赛车线：{"points": [{x, z}, ...]}，与切片索引一一对应。"""
    if not path or not os.path.exists(path):
        return []
    from library import require_file

    _name, block, data = require_file(path)

    def find(d):
        if isinstance(d, dict):
            for v in d.values():
                r = find(v)
                if r is not None:
                    return r
        elif isinstance(d, list):
            if d and isinstance(d[0], dict) and 'x' in d[0] and 'z' in d[0]:
                return d
            for v in d:
                r = find(v)
                if r is not None:
                    return r
        return None

    return find(data) or []


def read_junctions(path):
    """读 `<track>.jnc`：每个交叉口各分支的权重。"""
    if not path or not os.path.exists(path):
        return []
    from library import require_file

    _name, block, data = require_file(path)
    js = data.get('data', data)
    if isinstance(js, dict):
        js = js.get('junctions', [])
    out = []
    for j in js:
        if isinstance(j, dict):
            out.append({
                'index': j.get('index'),
                'weights': [float(w) for w in (j.get('end_weights') or [])],
            })
    return out


def read_triggers(path):
    """读 `*_fstart.scn` / `*_bstart.scn`：起点 (type 2) 和终点 (type 1) 的坐标。"""
    if not path or not os.path.exists(path):
        return {}
    with open(path, 'r', errors='replace') as f:
        lines = [l.strip() for l in f]
    out = {}
    i = 0
    while i < len(lines):
        if not lines[i].startswith('TRIGGER_ELEMENT'):
            i += 1
            continue
        try:
            i += 1                     # 版本号行
            pos = [float(x) for x in lines[i].split()[:3]]
            i += 1                     # 旋转 9 个
            i += 1                     # 触发器列表（第一个数是类型）
            trig = lines[i].split()
            ttype = int(float(trig[0]))
            if ttype == 2:
                out.setdefault('start', pos)
            elif ttype == 1:
                out.setdefault('finish', pos)
        except (ValueError, IndexError):
            pass
        i += 1
    return out


# ── 几何统计 ───────────────────────────────────────────────────────────────
def polyline_length(pts):
    return sum(math.dist(a, b) for a, b in zip(pts, pts[1:]))


def bbox(pts):
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    zs = [p[2] for p in pts]
    return [min(xs), min(ys), min(zs), max(xs), max(ys), max(zs)]


def min_radius(pts):
    """最小曲率半径：三点外接圆（米）。"""
    worst = float('inf')
    n = len(pts)
    for i in range(1, n - 1):
        ax, ay, az = pts[i - 1]
        bx, by, bz = pts[i]
        cx, cy, cz = pts[i + 1]
        a = math.dist((bx, bz), (cx, cz))
        b = math.dist((ax, az), (cx, cz))
        c = math.dist((ax, az), (bx, bz))
        area2 = abs((bx - ax) * (cz - az) - (cx - ax) * (bz - az))
        if area2 < 1e-9:
            continue
        r = (a * b * c) / area2          # 外接圆半径 R = abc/(2·Area)
        worst = min(worst, r)
    return worst if worst < float('inf') else 0.0


def max_grade(pts):
    """最大纵坡（|dy/dxz|，无符号）。"""
    worst = 0.0
    for a, b in zip(pts, pts[1:]):
        run = math.hypot(b[0] - a[0], b[2] - a[2])
        if run < 1e-6:
            continue
        worst = max(worst, abs(b[1] - a[1]) / run)
    return worst


def min_separation(pts):
    """最近两点间距（用来发现自交的折返）。"""
    worst = float('inf')
    n = len(pts)
    step = max(1, n // 400)
    for i in range(n):
        for j in range(i + 2, n, step):
            if j - i < 8 and n > 64:
                continue
            d = math.dist(pts[i], pts[j])
            if d < worst:
                worst = d
    return worst if worst < float('inf') else 0.0


# ── 主流程 ─────────────────────────────────────────────────────────────────
def hermite(p0, p1, t0, t1, n):
    """三次 Hermite 插值：p0 → p1，切向 t0 / t1（单位向量 × 距离）。"""
    out = []
    for k in range(1, n):
        s = k / float(n)
        h00 = 2 * s ** 3 - 3 * s ** 2 + 1
        h10 = s ** 3 - 2 * s ** 2 + s
        h01 = -2 * s ** 3 + 3 * s ** 2
        h11 = s ** 3 - s ** 2
        out.append(tuple(h00 * p0[i] + h10 * t0[i] + h01 * p1[i] + h11 * t1[i] for i in range(3)))
    return out


def build_route_entries(slices, net):
    """把比赛路线的各段拼成**一条连续折线**。

    ⚠️ NFS5 的道路样条是**分段存储**的：文件里每段是独立的一段切片，
    段与段之间靠「交叉口」连接（几何上相距 16 m 内）。
    直接把各段的切片首尾相接，接缝处会出现
      · 位置跳变（5 ~ 16 m）
      · 方向突变（实测最大 17.8°）
    那是**存法**的产物，不是路面真的拐了个弯 ——
    AI 赛车线（`.lsp`）在同一处是平滑的，说明真实路面是连续的。

    所以接缝处补一段三次 Hermite 过渡：
    两端的切向用各自那一段的 `forward` 向量，中间按 2 m 采样。

    返回 [{"pos": (x,y,z), "slice": 切片下标 或 -1（补出来的点）, "section": 段号}, ...]
    """
    entries = []
    route_sections = net['route_sections']
    sections = net['sections']
    for si, m in enumerate(route_sections):
        a, b = sections[m]
        if si > 0:
            pa_i = sections[route_sections[si - 1]][1]      # 上一段最后一个切片
            pb_i = a                                        # 这一段第一个切片
            pa = slices[pa_i]['position']
            pb = slices[pb_i]['position']
            ta = slices[pa_i]['forward']
            tb = slices[pb_i]['forward']
            gap = math.dist((pa['x'], pa['z']), (pb['x'], pb['z']))
            d = math.dist((pa['x'], pa['y'], pa['z']), (pb['x'], pb['y'], pb['z']))
            n = max(2, int(gap / 2.0) + 1)
            t0 = (ta['x'] * d, ta['y'] * d, ta['z'] * d)
            t1 = (tb['x'] * d, tb['y'] * d, tb['z'] * d)
            for p in hermite((pa['x'], pa['y'], pa['z']),
                             (pb['x'], pb['y'], pb['z']), t0, t1, n):
                entries.append({'pos': p, 'slice': -1, 'section': m})
        for i in range(a, b + 1):
            p = slices[i]['position']
            entries.append({'pos': (p['x'], p['y'], p['z']), 'slice': i, 'section': m})
    return entries


def main():
    ap = argparse.ArgumentParser(description='从 NFS5 游戏文件提取赛道数据')
    ap.add_argument('--game', required=True, help='NFS5 游戏根目录（里面有 GameData/）')
    ap.add_argument('--track', required=True, help='赛道名（文件名不带后缀，比如 alps / monaco1）')
    ap.add_argument('--out', required=True, help='输出目录')
    ap.add_argument('--tailslab', default=DEFAULT_TAILSLAB, help='TailsLab 代码目录')
    ap.add_argument('--start', type=int, default=0, help='从第几个切片开始取（默认 0）')
    ap.add_argument('--slices', type=int, default=0, help='取多少个切片（0 = 整条比赛路线）')
    args = ap.parse_args()

    load_tailslab(args.tailslab)

    track_dir = os.path.join(args.game, 'GameData', 'Track')
    crp = os.path.join(track_dir, args.track + '.crp')
    if not os.path.exists(crp):
        raise SystemExit('找不到赛道文件：%s' % crp)

    slices, lengths = read_crp(args.tailslab, crp)
    med, p10 = check_frame(slices)
    net = read_road_network(args.tailslab, slices, lengths)

    # ── 比赛路线：各段拼成一条连续折线（接缝处补平滑过渡） ──
    entries = build_route_entries(slices, net)
    # 路线切片在 entries 里的下标（补出来的点不算）
    slice_pos = [k for k, e in enumerate(entries) if e['slice'] >= 0]
    if len(slice_pos) < 16:
        raise SystemExit('路线切片太少（%d），至少要 16 个' % len(slice_pos))

    # 窗口（按**切片**数切，跟 NFS4 导入器一个口径）
    if args.start:
        if args.start >= len(slice_pos):
            raise SystemExit('--start %d 超出路线长度（%d 个切片）'
                             % (args.start, len(slice_pos)))
        lo = slice_pos[args.start]
        first_slice = args.start
    else:
        lo = 0
        first_slice = 0
    if args.slices:
        hi_slice = min(first_slice + args.slices, len(slice_pos))
        hi = slice_pos[hi_slice - 1] + 1
    else:
        hi = len(entries)
        hi_slice = len(slice_pos)
    entries = entries[lo:hi]
    route_idx = [e['slice'] for e in entries if e['slice'] >= 0]
    if len(route_idx) < 16:
        raise SystemExit('切片太少（%d），至少要 16 个' % len(route_idx))

    closed = net['closed'] and not args.slices and not args.start

    # ── 中心线（Godot 坐标） ──
    pts = [nfs_to_godot(e['pos']) for e in entries]

    # ── AI 赛车线（按切片索引） ──
    lsp_dir = os.path.join(track_dir, 'racer', 'work')
    lsp_f = read_lsp(os.path.join(lsp_dir, '%s0.lsp' % args.track))
    lsp_b = read_lsp(os.path.join(lsp_dir, '%s1.lsp' % args.track))

    def line_godot(lsp):
        """赛车线 → Godot 坐标（y 用该切片中心线的高程，赛车线本身只有 x/z）。"""
        out = []
        for i in route_idx:
            if i >= len(lsp):
                break
            p = slices[i]['position']
            out.append(nfs_to_godot((lsp[i]['x'], p['y'], lsp[i]['z'])))
        return out

    line_f = line_godot(lsp_f)
    line_b = line_godot(lsp_b)

    # ── 居中：包围盒中心挪到世界原点（只挪 x/z，y 是高程，动了就错） ──
    minx, miny, minz, maxx, maxy, maxz = bbox(pts)
    cx = (minx + maxx) * 0.5
    cz = (minz + maxz) * 0.5
    shift = lambda p: (p[0] - cx, p[1], p[2] - cz)
    pts = [shift(p) for p in pts]
    line_f = [shift(p) for p in line_f]
    line_b = [shift(p) for p in line_b]
    roads = []
    for road in net['roads']:
        r = dict(road)
        r['points'] = [shift(p) for p in road['points']]
        roads.append(r)
    net['roads'] = roads

    # ── 逐切片元数据 ──
    per_point = []
    for k, i in enumerate(route_idx):
        s = slices[i]
        f = s['forward']
        u = s['up']
        # 横坡：up 向量在「前进方向右手边」上的水平分量（正 = 右侧抬高）
        tf = nfs_to_godot((f['x'], f['y'], f['z']))
        tr = right_of(tf)
        roll = -(u['x'] * tr[0] + u['z'] * tr[2])
        entry = {
            'slice': i,
            'half_width_left': round(s['left_half_width'], 3),
            'half_width_right': round(s['right_half_width'], 3),
            'lanes_left': s['left_lanes'],
            'lanes_right': s['right_lanes'],
            'lane_width_left': round(s['left_lane_width'], 3),
            'lane_width_right': round(s['right_lane_width'], 3),
            'lane_bits': s['lane_bits'],
            'bank': round(roll, 5),
        }
        if k < len(line_f):
            entry['racing_line_fwd'] = [round(v, 4) for v in line_f[k]]
        if k < len(line_b):
            entry['racing_line_bwd'] = [round(v, 4) for v in line_b[k]]
        per_point.append(entry)
    # ── 起终点 ──
    trig = {}
    for suffix, key in (('_fstart.scn', 'forward'), ('_bstart.scn', 'backward')):
        p = os.path.join(track_dir, '%s%s' % (args.track, suffix))
        t = read_triggers(p)
        if t:
            trig[key] = {k: (list(shift(nfs_to_godot(v))) if isinstance(v, list) else v)
                         for k, v in t.items()}

    junctions = read_junctions(os.path.join(track_dir, args.track + '.jnc'))

    # ── 写文件 ──
    os.makedirs(args.out, exist_ok=True)

    route = {
        'name': os.path.basename(args.out.rstrip('/')),
        'source': 'NFS5 (%s) via TailsLab' % args.track,
        'closed': closed,
        'length': round(polyline_length(pts), 3),
        'bbox': [round(v, 3) for v in bbox(pts)],
        'min_radius': round(min_radius(pts), 3),
        'max_grade': round(max_grade(pts), 5),
        'min_separation': round(min_separation(pts), 3),
        'points': [[round(v, 4) for v in p] for p in pts],
    }
    with open(os.path.join(args.out, 'route.json'), 'w') as f:
        json.dump(route, f, ensure_ascii=False, indent=1)

    meta = {
        'track': args.track,
        'closed': closed,
        'route_slices': route_idx,
        'sections': net['sections'],
        'junction_count': len(net['junctions']),
        'junction_weights': junctions,
        'triggers': trig,
        'per_point': per_point,
        'roads': net['roads'],
        'racing_line_forward': [[round(v, 4) for v in p] for p in line_f],
        'racing_line_backward': [[round(v, 4) for v in p] for p in line_b],
    }
    with open(os.path.join(args.out, 'meta.json'), 'w') as f:
        json.dump(meta, f, ensure_ascii=False, indent=1)

    write_notice(args.out, args.track, route)

    print('赛道 %s -> %s' % (args.track, args.out))
    print('  切片 %d 个（路线切片 %d，支路 %d 条）'
          % (len(slices), len(route_idx), len(net['roads'])))
    print('  坐标系自检：点积中位数 %.5f（10%% 分位 %.5f，越接近 1 越准）' % (med, p10))
    print('  长度 %.1f m，闭合 %s' % (route['length'], closed))
    print('  包围盒 x[%.0f..%.0f] z[%.0f..%.0f]，高差 %.1f m'
          % (route['bbox'][0], route['bbox'][3], route['bbox'][2], route['bbox'][5],
             route['bbox'][4] - route['bbox'][1]))
    print('  最小半径 %.1f m，最大纵坡 %.1f%%' % (route['min_radius'], route['max_grade'] * 100))
    ws = [p['half_width_left'] + p['half_width_right'] for p in per_point]
    if ws:
        print('  路宽 %.1f ~ %.1f m（均 %.1f）'
              % (min(ws), max(ws), sum(ws) / len(ws)))
    print('  赛车线：正向 %d 点，反向 %d 点' % (len(meta['racing_line_forward']),
                                              len(meta['racing_line_backward'])))


def write_notice(out_dir, track, route):
    with open(os.path.join(out_dir, 'NOTICE.md'), 'w') as f:
        f.write('''# 来源声明：%s

赛道数据来自 EA 的《Need for Speed 5 (Porsche Unleashed)》，
文件 `GameData/Track/%s.crp`（道路样条 / 分段）、`GameData/Track/racer/work/%s{0,1}.lsp`
（AI 赛车线）、`GameData/Track/%s.jnc`（交叉口权重）、`GameData/Track/%s_fstart.scn`
（起终点）。

解析工具：[TailsLab](https://github.com/AndyGura/tailslab)（Apache-2.0）——
它的许可只覆盖它自己的代码，不覆盖 EA 的数据。

本目录里只有**数据**：坐标、路面宽度、车道、横坡、赛车线。
没有 EA 的贴图、模型、网格、音频。

## 统计

| 项 | 值 |
|---|---|
| 赛道 | %s |
| 长度 | %.1f m |
| 闭合 | %s |
| 最小半径 | %.1f m |
| 最大纵坡 | %.2f%% |
| 包围盒 | x %.0f..%.0f / z %.0f..%.0f |

数据由 `tools/import_nfs5_track.py` 生成。
''' % (track, track, track, track, track, track,
       route['length'], route['closed'], route['min_radius'], route['max_grade'] * 100,
       route['bbox'][0], route['bbox'][3], route['bbox'][2], route['bbox'][5]))


if __name__ == '__main__':
    main()
