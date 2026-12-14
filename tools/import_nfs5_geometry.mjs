#!/usr/bin/env node
/**
 * import_nfs5_geometry.mjs —— 从 NFS5 赛道的**几何体**里提取中心线，生成路线文件。
 *
 * 为什么要有这个工具
 * ------------------
 * 现有的 tools/import_nfs5_track.py 从 NFS5 的**道路样条**（.crp）里提取路线，
 * 前提是手上有游戏本体。现在手上只有 TailsLab 导出的**几何体**
 * （geometry.obj + material.mtl + textures/），没有 .crp。
 *
 * 怎么从网格反推中心线
 * --------------------
 * 路面在平面图上是一条**带状区域**（宽 4~25 m 不等），沿路铺成三角网。
 * 做法是「距离变换 + 中轴行走」：
 *   1. 把路面三角栅格化成一张平面占用图（1 m/格），顺手记下每格路面高程；
 *   2. 算每个格子到最近非路面格子的欧氏距离（Felzenszwalb 精确 EDT）；
 *   3. 沿路走中轴：每一步在前方扇区里挑距离最大的邻格 —— 那里就是路最宽处，
 *      也就是路的中线；该格的距离值就是**半路宽**；
 *   4. 查高程栅格取高程，平滑 + 等距重采样，得到中心线折线和逐点半宽。
 *
 * 这套做法跟拓扑无关：回头弯、发卡、支路、宽窄变化都不用特殊处理。
 * （早期试过「把边界闭环拆成左右两条边链」，回头弯处两条边链会互相吞，
 *   拆出来的长度一边 7.5 km 一边 14 km —— 不可用。）
 *
 * 坐标系
 * ------
 * OBJ 是 **Z 轴朝上**的（路面三角的法线 100% 沿 ±z）：obj.y = 前进轴，obj.z = 高。
 * NFS5 的坐标是 (x 右, y 上, z 前)，所以  nfs = (obj.x, obj.z, obj.y)。
 * 再按项目既有约定镜像 x：  Godot = (-nfs.x, nfs.y, nfs.z) = (-obj.x, obj.z, obj.y)。
 *
 * 用法
 * ----
 *   node tools/import_nfs5_geometry.mjs \
 *     --obj assets/nfs/NFS5/alps/geometry.obj \
 *     --out assets/nfs/nfs5_alps --name nfs5_alps \
 *     --auto --length 1900
 *
 * 参数
 * ----
 *   --obj      几何体路径（必填）
 *   --out      输出目录（必填），route.json / NOTICE.md 写这里
 *   --name     地图 id（必填）
 *   --source   路线文件里的 source 字段
 *   --start    沿中心线的起始里程（米），默认 0
 *   --length   截取长度（米），默认 1900
 *   --auto     自动挑一段（腿距够大、弯不急、纵坡有起伏）
 *   --min-sep  自动挑段时的腿距门槛（米），默认 10
 *   --scan     只体检、不写文件
 */
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';

// ── 参数 ────────────────────────────────────────────────────────────────────
const argv = process.argv.slice(2);
const arg = (name, def = null) => {
  const i = argv.indexOf('--' + name);
  return i >= 0 && i + 1 < argv.length ? argv[i + 1] : def;
};
const has = (name) => argv.includes('--' + name);

const OBJ = arg('obj');
const OUT = arg('out');
const NAME = arg('name');
if (!OBJ || !OUT || !NAME) {
  console.error('用法: node tools/import_nfs5_geometry.mjs --obj <geometry.obj> --out <dir> --name <id> [--auto] [--start m] [--length m] [--scan]');
  process.exit(1);
}
const START = parseFloat(arg('start', '0'));
const LENGTH = parseFloat(arg('length', '1900'));
const MIN_SEP = parseFloat(arg('min-sep', '10'));
const SCAN = has('scan');
const SOURCE = arg('source', 'NFS5 geometry via TailsLab');
const CELL = parseFloat(arg('cell', '1.0'));      // 栅格分辨率（米）
const SPACING = parseFloat(arg('spacing', '2.0')); // 中心线重采样间距（米）

// ── 读几何体 ────────────────────────────────────────────────────────────────
const lines = readFileSync(OBJ, 'utf8').split('\n');
const verts = [];
const objects = [];
let cur = null, curMat = '';
for (const line of lines) {
  if (line.length === 0) continue;
  const c = line.charCodeAt(0);
  if (c === 118 && line.charCodeAt(1) === 32) {           // "v "（排除 "vt "）
    const p = line.split(/\s+/);
    verts.push([+p[1], +p[2], +p[3]]);
  } else if (line.startsWith('usemtl')) {
    curMat = line.slice(6).trim();
  } else if (line.startsWith('o ') || line.startsWith('g ')) {
    cur = { name: line.slice(2).trim(), mat: curMat, faces: [] };
    objects.push(cur);
  } else if (c === 102) {                                  // "f "
    const p = line.trim().split(/\s+/);
    const idx = [];
    for (let k = 1; k < p.length; k++) idx.push(parseInt(p[k].split('/')[0], 10) - 1);
    cur.faces.push(idx);
  }
}

// 路面 = 名字以 RD 开头的物件（道路块）
const roadTris = [];
for (const o of objects) {
  if (!/^RD/i.test(o.name)) continue;
  for (const f of o.faces) {
    const t = f.map((i) => verts[i]);
    const e1 = [t[1][0] - t[0][0], t[1][1] - t[0][1], t[1][2] - t[0][2]];
    const e2 = [t[2][0] - t[0][0], t[2][1] - t[0][1], t[2][2] - t[0][2]];
    const cx = e1[1] * e2[2] - e1[2] * e2[1];
    const cy = e1[2] * e2[0] - e1[0] * e2[2];
    const cz = e1[0] * e2[1] - e1[1] * e2[0];
    if (Math.hypot(cx, cy, cz) < 1e-9) continue;            // 退化面片
    roadTris.push(t);
  }
}
console.log(`路面三角 ${roadTris.length}`);

// ── 栅格化（平面占用图 + 路面高程）────────────────────────────────────────
let xmn = Infinity, xmx = -Infinity, ymn = Infinity, ymx = -Infinity;
for (const t of roadTris) for (const v of t) {
  if (v[0] < xmn) xmn = v[0]; if (v[0] > xmx) xmx = v[0];
  if (v[1] < ymn) ymn = v[1]; if (v[1] > ymx) ymx = v[1];
}
const pad = 4;
const gx0 = xmn - pad, gy0 = ymn - pad;
const W = Math.ceil((xmx - xmn + 2 * pad) / CELL) + 1;
const H = Math.ceil((ymx - ymn + 2 * pad) / CELL) + 1;
console.log(`占用图 ${W} x ${H} (${CELL} m/格)`);

const grid = new Uint8Array(W * H);
const zLo = new Float32Array(W * H);   // 该格路面高度下界
const zHi = new Float32Array(W * H);   // 上界（叠层处同一格有上下两层路）
for (const t of roadTris) {
  const xs = t.map((v) => v[0]), ys = t.map((v) => v[1]);
  const cx0 = Math.max(0, Math.floor((Math.min(...xs) - gx0) / CELL));
  const cx1 = Math.min(W - 1, Math.ceil((Math.max(...xs) - gx0) / CELL));
  const cy0 = Math.max(0, Math.floor((Math.min(...ys) - gy0) / CELL));
  const cy1 = Math.min(H - 1, Math.ceil((Math.max(...ys) - gy0) / CELL));
  const [a, b, c] = t;
  const d = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
  if (Math.abs(d) < 1e-12) continue;
  for (let j = cy0; j <= cy1; j++) {
    const py = gy0 + j * CELL;
    for (let i = cx0; i <= cx1; i++) {
      const px = gx0 + i * CELL;
      const w0 = ((b[0] - a[0]) * (py - a[1]) - (b[1] - a[1]) * (px - a[0])) / d;
      const w1 = ((c[0] - b[0]) * (py - b[1]) - (c[1] - b[1]) * (px - b[0])) / d;
      const w2 = ((a[0] - c[0]) * (py - c[1]) - (a[1] - c[1]) * (px - c[0])) / d;
      if (w0 < -1e-9 || w1 < -1e-9 || w2 < -1e-9) continue;
      const z = w0 * a[2] + w1 * b[2] + w2 * c[2];           // 格心的路面高度
      const k = j * W + i;
      if (!grid[k]) { zLo[k] = z; zHi[k] = z; grid[k] = 1; }
      else { if (z < zLo[k]) zLo[k] = z; if (z > zHi[k]) zHi[k] = z; }
    }
  }
}
let roadCells = 0;
for (let i = 0; i < grid.length; i++) roadCells += grid[i];
console.log(`路面格子 ${roadCells}（占 ${(100 * roadCells / grid.length).toFixed(1)}%）`);

// ── 精确欧氏距离变换（Felzenszwalb & Huttenlocher）─────────────────────────
function edt1d(f, n, out) {
  const v = new Int32Array(n);
  const z = new Float64Array(n + 1);
  let k = 0;
  v[0] = 0; z[0] = -Infinity; z[1] = Infinity;
  for (let q = 1; q < n; q++) {
    let s = ((f[q] + q * q) - (f[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
    while (s <= z[k]) {
      k--;
      s = ((f[q] + q * q) - (f[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
    }
    k++; v[k] = q; z[k] = s; z[k + 1] = Infinity;
  }
  k = 0;
  for (let q = 0; q < n; q++) {
    while (z[k + 1] < q) k++;
    const d = q - v[k];
    out[q] = d * d + f[v[k]];
  }
}
const INF = 1e12;
const f = new Float64Array(Math.max(W, H));
const buf = new Float64Array(Math.max(W, H));
const dist = new Float32Array(W * H);
// 列方向。特征是**非路面**格子：我们要的是「路面格子到路边的距离」，
// 所以把背景当零点、路当无穷远（反过来算只会得到 0）。
for (let i = 0; i < W; i++) {
  for (let j = 0; j < H; j++) f[j] = grid[j * W + i] ? INF : 0;
  edt1d(f, H, buf);
  for (let j = 0; j < H; j++) dist[j * W + i] = buf[j];
}
// 行方向
for (let j = 0; j < H; j++) {
  const row = j * W;
  for (let i = 0; i < W; i++) f[i] = dist[row + i];
  edt1d(f, W, buf);
  for (let i = 0; i < W; i++) dist[row + i] = buf[i];
}
console.log('距离变换完成');

// ── 中轴行走 ────────────────────────────────────────────────────────────────
let seed = -1, seedD = -1;
for (let i = 0; i < dist.length; i++) if (dist[i] > seedD) { seedD = dist[i]; seed = i; }
const seedX = seed % W, seedY = (seed / W) | 0;
console.log(`最宽处：格 (${seedX},${seedY}) 半宽 ${Math.sqrt(seedD).toFixed(1)} m`);

const NB = [[1, 0], [1, 1], [0, 1], [-1, 1], [-1, 0], [-1, -1], [0, -1], [1, -1]];
function walkMedial(sx, sy, dirx, diry) {
  const path = [[sx, sy]];
  let cx = sx, cy = sy;
  let dx = dirx, dy = diry;
  const used = new Set([sy * W + sx]);
  for (let step = 0; step < 500000; step++) {
    let bestI = -1, bestScore = -Infinity;
    for (const [ox, oy] of NB) {
      const nx = cx + ox, ny = cy + oy;
      if (nx < 0 || ny < 0 || nx >= W || ny >= H) continue;
      const k = ny * W + nx;
      if (used.has(k)) continue;
      const d = dist[k];
      if (d <= 0) continue;
      const len = Math.hypot(ox, oy);
      const cos = (ox * dx + oy * dy) / len;
      if (cos < 0.2588) continue;                 // 只走前方 ±75° 扇区
      const score = d + (cos - 0.2588) * 0.9;     // 距离为主，直行加权（等距平台需要惯性）
      if (score > bestScore) { bestScore = score; bestI = k; }
    }
    if (bestI < 0) break;
    const nx = bestI % W, ny = (bestI / W) | 0;
    const ndx = nx - cx, ndy = ny - cy;
    const l = Math.hypot(ndx, ndy) || 1;
    dx = dx * 0.45 + (ndx / l) * 0.55;            // 方向平滑
    dy = dy * 0.45 + (ndy / l) * 0.55;
    const dl = Math.hypot(dx, dy) || 1;
    dx /= dl; dy /= dl;
    cx = nx; cy = ny;
    used.add(bestI);
    path.push([cx, cy]);
  }
  return path;
}
function localDir(sx, sy) {
  let sx2 = 0, sy2 = 0;
  for (let dy = -3; dy <= 3; dy++) for (let dx = -3; dx <= 3; dx++) {
    const x = sx + dx, y = sy + dy;
    if (x < 0 || y < 0 || x >= W || y >= H) continue;
    if (!grid[y * W + x]) continue;
    sx2 += dx; sy2 += dy;
  }
  const l = Math.hypot(sx2, sy2);
  return l < 1e-6 ? [1, 0] : [sx2 / l, sy2 / l];
}
const d0 = localDir(seedX, seedY);
const pathF = walkMedial(seedX, seedY, d0[0], d0[1]);
const pathB = walkMedial(seedX, seedY, -d0[0], -d0[1]);
const path = pathB.slice(1).reverse().concat(pathF);
console.log(`中轴行走：${path.length} 点`);

// ── 平滑 + 等距重采样 ───────────────────────────────────────────────────────
function smooth(pts, radius) {
  if (pts.length < 3) return pts;
  const out = [];
  for (let i = 0; i < pts.length; i++) {
    let sx = 0, sy = 0, n = 0;
    for (let k = -radius; k <= radius; k++) {
      const j = Math.min(pts.length - 1, Math.max(0, i + k));
      sx += pts[j][0]; sy += pts[j][1]; n++;
    }
    out.push([sx / n, sy / n]);
  }
  return out;
}
const sm = smooth(path, 3);
const samples = [];
{
  const cum = [0];
  for (let i = 1; i < sm.length; i++) cum.push(cum[i - 1] + Math.hypot(sm[i][0] - sm[i - 1][0], sm[i][1] - sm[i - 1][1]));
  const total = cum[cum.length - 1];
  const n = Math.max(2, Math.floor(total / SPACING));
  let j = 0;
  for (let i = 0; i <= n; i++) {
    const s = (i / n) * total;
    while (j < cum.length - 2 && cum[j + 1] < s) j++;
    const seg = cum[j + 1] - cum[j];
    const t = seg > 1e-9 ? (s - cum[j]) / seg : 0;
    const px = sm[j][0] + (sm[j + 1][0] - sm[j][0]) * t;
    const py = sm[j][1] + (sm[j + 1][1] - sm[j][1]) * t;
    const ii = Math.min(W - 1, Math.max(0, Math.round(px)));
    const jj = Math.min(H - 1, Math.max(0, Math.round(py)));
    samples.push({ x: gx0 + px * CELL, y: gy0 + py * CELL, hw: Math.sqrt(dist[jj * W + ii]) });
  }
}
console.log(`采样后 ${samples.length} 点，跨度 ${((samples.length - 1) * SPACING).toFixed(0)} m`);

// ── 高程：查路面高程栅格 ────────────────────────────────────────────────────
// 同一格可能叠着两层路（回头弯处上下重叠），所以每格存了高度区间 [zLo, zHi]；
// 取值时用「上一站的高程」当参考选同一层，避免在叠层处跳到另一层去。
let prevZ = null;
for (const s of samples) {
  let found = false;
  for (let dj = -1; dj <= 1 && !found; dj++) {
    for (let di = -1; di <= 1 && !found; di++) {
      const i = Math.round((s.x - gx0) / CELL) + di;
      const j = Math.round((s.y - gy0) / CELL) + dj;
      if (i < 0 || j < 0 || i >= W || j >= H) continue;
      const k = j * W + i;
      if (!grid[k]) continue;
      let z;
      if (prevZ === null) z = (zLo[k] + zHi[k]) / 2;
      else if (zHi[k] - zLo[k] < 3) z = (zLo[k] + zHi[k]) / 2;   // 只有一层路
      else z = Math.min(Math.max(prevZ, zLo[k]), zHi[k]);        // 有叠层：跟上一层走
      s.z = z;
      prevZ = z;
      found = true;
    }
  }
  if (!found) s.z = prevZ ?? 0;
}

// ── 选段 ────────────────────────────────────────────────────────────────────
// 整条赛道是 10 km 级的山路（回头弯多），直接整条用不了：
//   1) 世界边长上限约 2048 m，赛道得切段；
//   2) 回头弯的两条腿在平面上可能只隔几米 —— 引擎的路面 ribbon 和地形压平
//      都是按中心线算的，两条腿叠在一起会互相压（README「怎么加一张 NFS 赛道」）。
// 所以先扫一遍所有候选窗口，挑「腿距够大、弯不算太急、纵坡有起伏」的一段。
const nSamples = samples.length;
const segCount = Math.min(nSamples, Math.floor(LENGTH / SPACING));

function windowStats(startIdx, count) {
  const pts = [];
  for (let i = 0; i < count; i++) {
    const k = (startIdx + i) % nSamples;
    pts.push([-samples[k].x, samples[k].z, samples[k].y]);   // Godot 坐标（先镜像 x）
  }
  let sep = Infinity;
  for (let i = 0; i < pts.length; i++) {
    for (let j = i + 8; j < pts.length; j++) {               // 跳过相邻点（口径同 import_nfs5_track.py）
      const d = Math.hypot(pts[i][0] - pts[j][0], pts[i][2] - pts[j][2]);
      if (d < sep) sep = d;
    }
  }
  const ys = pts.map((p) => p[1]);
  return { pts, sep, elevRange: Math.max(...ys) - Math.min(...ys) };
}

let chosenStart = Math.floor(START / SPACING);
if (has('auto') || START < 0) {
  const cands = [];
  const step = Math.max(1, Math.floor(25 / SPACING));
  for (let s = 0; s + segCount < nSamples; s += step) {
    const w = windowStats(s, segCount);
    if (w.sep < MIN_SEP) continue;
    cands.push({ s, sep: w.sep, elev: w.elevRange, score: Math.min(w.sep, 40) * 2 + w.elevRange * 1.5 });
  }
  cands.sort((a, b) => b.score - a.score);
  console.log(`\n== 候选赛段 (长度 ${LENGTH} m，腿距门槛 ${MIN_SEP} m，合格 ${cands.length} 个) ==`);
  console.log('  起点里程    腿距    高差     评分');
  for (const c of cands.slice(0, 10)) {
    console.log(`  ${String(c.s * SPACING).padStart(6)} m  ${c.sep.toFixed(1).padStart(6)} m  ${c.elev.toFixed(0).padStart(5)} m  ${c.score.toFixed(1)}`);
  }
  if (!cands.length) {
    console.log('\n-- 放宽门槛重扫（看这条路线的真实形态）--');
    const relaxed = [];
    for (let s = 0; s + segCount < nSamples; s += step) relaxed.push({ s, ...windowStats(s, segCount) });
    relaxed.sort((a, b) => b.sep - a.sep);
    for (const r of relaxed.slice(0, 10)) {
      console.log(`  起点 ${String(r.s * SPACING).padStart(6)} m  腿距 ${r.sep.toFixed(1).padStart(6)} m  高差 ${r.elev.toFixed(0)} m`);
    }
    console.error(`\n没有满足腿距 ≥ ${MIN_SEP} m 的窗口（最好的一段只有 ${relaxed[0].sep.toFixed(1)} m）`);
    process.exit(2);
  }
  chosenStart = cands[0].s;
  console.log(`\n选中：起点里程 ${chosenStart * SPACING} m`);
}
const segPts = [], segHw = [];
for (let i = 0; i < segCount; i++) {
  const k = (chosenStart + i) % nSamples;
  // OBJ 顺序：x = 横向，y = 前进轴，z = 高
  segPts.push([samples[k].x, samples[k].y, samples[k].z]);
  segHw.push(samples[k].hw);
}
console.log(`切段: 起点里程 ${chosenStart * SPACING} m，长度 ${segCount * SPACING} m → ${segPts.length} 点`);

// ── 纵断面平滑 ──────────────────────────────────────────────────────────────
// 网格高程是 1 m 一格的采样，陡坡处会出单点尖峰（局部能到 45°）。
// 引擎对**外置**路线不再削坡（README：文件里的高程就是最终高程），
// 所以这里自己把剖面收拾干净：先滑动平均去掉尖峰，再做限坡（端点保持不动）。
const MAX_GRADE = parseFloat(arg('max-grade', '0.22'));
{
  const zs = segPts.map((p) => p[2]);
  const runs = [];
  for (let i = 1; i < zs.length; i++) {
    runs.push(Math.hypot(segPts[i][0] - segPts[i - 1][0], segPts[i][1] - segPts[i - 1][1]));
  }
  // 滑动平均（窗口 5 站 = 10 m）
  const win = 2;
  const sm = zs.slice();
  for (let i = 0; i < zs.length; i++) {
    let s = 0, n = 0;
    for (let k = -win; k <= win; k++) {
      const j = i + k;
      if (j < 0 || j >= zs.length) continue;
      s += zs[j]; n++;
    }
    sm[i] = s / n;
  }
  // 限坡：超过上限就把两端往中间拉（保持首尾不动）
  for (let iter = 0; iter < 400; iter++) {
    let moved = 0;
    for (let i = 0; i + 1 < sm.length; i++) {
      const run = runs[i];
      if (run < 1e-6) continue;
      const dz = sm[i + 1] - sm[i];
      const lim = MAX_GRADE * run;
      if (Math.abs(dz) <= lim) continue;
      const fix = (Math.abs(dz) - lim) / 2 * Math.sign(dz);
      if (i !== 0) sm[i] += fix;
      if (i + 1 !== sm.length - 1) sm[i + 1] -= fix;
      moved++;
    }
    if (!moved) break;
  }
  for (let i = 0; i < zs.length; i++) segPts[i][2] = sm[i];
  const g = [];
  for (let i = 1; i < sm.length; i++) {
    if (runs[i - 1] < 1e-6) continue;
    g.push(Math.abs(sm[i] - sm[i - 1]) / runs[i - 1]);
  }
  console.log(`纵断面平滑后：最大坡度 ${(Math.max(...g) * 100).toFixed(1)}%`);
}

// ── 坐标转换：OBJ(Z 上, y 前进) → Godot(Y 上)，并镜像 x ─────────────────────
const godot = (p) => [-p[0], p[2], p[1]];
const gPts = segPts.map(godot);
const gHw = segHw.map((w) => Math.round(w * 100) / 100);

// ── 居中：包围盒中心挪到世界原点（只挪 x/z，y 是高程，动了就错）────────────
// 世界是以原点为中心的世界边长（world_size）的正方形，地形只盖这一块；
// 路线不在原点附近的话，路会跑到地形外面去（README「地形 region 覆盖」那节）。
{
  const xs = gPts.map((p) => p[0]), zs = gPts.map((p) => p[2]), ys = gPts.map((p) => p[1]);
  const cx = (Math.min(...xs) + Math.max(...xs)) * 0.5;
  const cz = (Math.min(...zs) + Math.max(...zs)) * 0.5;
  const y0 = Math.min(...ys);
  for (const p of gPts) { p[0] -= cx; p[2] -= cz; p[1] -= y0; }
  console.log(`居中：x ${cx.toFixed(1)} / z ${cz.toFixed(1)}，高程基准下移 ${y0.toFixed(1)} m`);
  // 变换边车文件：烘焙模型时要用同一套变换，模型才能和路线严格对齐。
  // （烘焙器只拿得到 route.json —— 那已经是居中后的坐标，反推不出这里的三个偏移量。）
  mkdirSync(OUT, { recursive: true });
  writeFileSync(resolve(OUT, 'source_transform.json'), JSON.stringify({
    source: 'obj_z_up',
    note: 'Godot = (-obj.x - cx, obj.z - y0, obj.y - cz)；obj.y 是前进轴，obj.z 是高',
    cx: Math.round(cx * 1000) / 1000,
    cz: Math.round(cz * 1000) / 1000,
    y0: Math.round(y0 * 1000) / 1000,
  }));
}

// ── 统计（口径跟引擎一致，跟 make diag_track_plan 的输出可直接对照）────────
// 引擎读外置路线时会把折线**等距重采样**到 SAMPLE_SPACING = 1.34 m，
// 半径剖面用 PROFILE_LOOK_M = 18 m 的切线窗口、PROFILE_SMOOTH = 5 点窗口取最小。
// 这里算同一套，文件里记的数字才有可比性（README「怎么加一张 NFS 赛道」）。
const SAMPLE_SPACING = 1.34;
const PROFILE_LOOK_M = 18.0;
const PROFILE_SMOOTH = 5;
function polylineLength(pts) {
  let s = 0;
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1], b = pts[i];
    s += Math.hypot(b[0] - a[0], b[2] - a[2]);   // 平面弧长（引擎按平面重采样）
  }
  return s;
}
function resample(pts, spacing) {
  const n = pts.length;
  const segs = n - 1;
  const cum = [0];
  for (let i = 0; i < segs; i++) {
    cum.push(cum[i] + Math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]));
  }
  const total = cum[segs];
  const count = Math.max(2, Math.round(total / spacing));
  const out = [];
  let j = 0;
  for (let i = 0; i <= count; i++) {
    const target = total * i / count;
    while (j < segs - 1 && cum[j + 1] < target) j++;
    const seg = cum[j + 1] - cum[j];
    const f = seg <= 1e-4 ? 0 : (target - cum[j]) / seg;
    const a = pts[j], b = pts[j + 1];
    out.push([a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f]);
  }
  return out;
}
function minRadiusWindow(pts) {
  // 18 m 切线窗口的半径，窗口内取最小（保守）—— 与 TrackPath.build_profiles_for 同一套。
  const n = pts.length;
  if (n < 8) return 0;
  const segs = n - 1;
  const cum = [0];
  for (let i = 0; i < segs; i++) cum.push(cum[i] + Math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]));
  const ds = cum[segs] / segs;
  const k = Math.max(2, Math.min(Math.round(PROFILE_LOOK_M / ds), Math.floor(n / 3)));
  const tangent = (idx) => {
    const a = pts[Math.max(idx - 1, 0)], b = pts[Math.min(idx + 1, n - 1)];
    const d = [b[0] - a[0], b[1] - a[1], b[2] - a[2]];
    const ln = Math.hypot(d[0], d[1], d[2]);
    return ln < 1e-9 ? [0, 0, 0] : [d[0] / ln, d[1] / ln, d[2] / ln];
  };
  const radius = [];
  for (let i = 0; i < n; i++) {
    const i1 = Math.min(i, n - 1 - k);
    const t1 = tangent(i1), t2 = tangent(i1 + k);
    const dot = Math.max(-1, Math.min(1, t1[0] * t2[0] + t1[1] * t2[1] + t1[2] * t2[2]));
    radius.push(PROFILE_LOOK_M / Math.max(Math.acos(dot), 0.0005));
  }
  let worst = Infinity;
  for (let i = 0; i < n; i++) {
    let r = Infinity;
    for (let j = -PROFILE_SMOOTH; j <= PROFILE_SMOOTH; j++) {
      r = Math.min(r, radius[Math.min(n - 1, Math.max(0, i + j))]);
    }
    worst = Math.min(worst, r);
  }
  return worst;
}
function minRadiusCircum(pts) {
  // 三点外接圆（旧的 import_nfs5_track.py 口径），留着做对照
  let worst = Infinity;
  for (let i = 1; i + 1 < pts.length; i++) {
    const a = pts[i - 1], b = pts[i], c = pts[i + 1];
    const la = Math.hypot(b[0] - c[0], b[2] - c[2]);
    const lb = Math.hypot(a[0] - c[0], a[2] - c[2]);
    const lc = Math.hypot(a[0] - b[0], a[2] - b[2]);
    const area2 = Math.abs((b[0] - a[0]) * (c[2] - a[2]) - (c[0] - a[0]) * (b[2] - a[2]));
    if (area2 < 1e-9) continue;
    worst = Math.min(worst, (la * lb * lc) / area2);
  }
  return worst === Infinity ? 0 : worst;
}
function maxGrade(pts) {
  let worst = 0;
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1], b = pts[i];
    const run = Math.hypot(b[0] - a[0], b[2] - a[2]);
    if (run < 1e-6) continue;
    worst = Math.max(worst, Math.abs(b[1] - a[1]) / run);
  }
  return worst;
}
function minSeparation(pts, minArc = 100.0) {
  // 只看弧长相距 ≥ minArc 的两点（那是「另一条腿」，不是同一条腿自己）
  const n = pts.length;
  const cum = [0];
  for (let i = 0; i < n - 1; i++) {
    cum.push(cum[i] + Math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]));
  }
  let worst = Infinity;
  for (let i = 0; i < n; i++) {
    for (let j = i + 2; j < n; j++) {
      if (cum[j] - cum[i] < minArc) continue;
      const d = Math.hypot(pts[i][0] - pts[j][0], pts[i][2] - pts[j][2]);
      if (d < worst) worst = d;
    }
  }
  return worst === Infinity ? 0 : worst;
}
function bbox(pts) {
  const xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]), zs = pts.map((p) => p[2]);
  return [Math.min(...xs), Math.min(...ys), Math.min(...zs), Math.max(...xs), Math.max(...ys), Math.max(...zs)];
}
const sampled = resample(gPts, SAMPLE_SPACING);
const stats = {
  length: Math.round(polylineLength(gPts) * 100) / 100,
  bbox: bbox(gPts).map((v) => Math.round(v * 1000) / 1000),
  min_radius: Math.round(minRadiusWindow(sampled) * 100) / 100,
  max_grade: Math.round(maxGrade(sampled) * 10000) / 10000,
  min_separation: Math.round(minSeparation(gPts) * 100) / 100,
};
const hws = [...gHw].sort((a, b) => a - b);
console.log('\n== 体检报告 ==');
console.log(`  长度        ${stats.length} m（重采样后 ${sampled.length} 点 @ ${SAMPLE_SPACING} m）`);
console.log(`  包围盒      x ${stats.bbox[0]}..${stats.bbox[3]}  y ${stats.bbox[1]}..${stats.bbox[4]}  z ${stats.bbox[2]}..${stats.bbox[5]}`);
console.log(`  最小半径    ${stats.min_radius} m（18 m 切线窗口口径；三点外接圆口径 ${minRadiusCircum(gPts).toFixed(2)} m）`);
console.log(`  最大纵坡    ${(stats.max_grade * 100).toFixed(2)} %`);
console.log(`  最近腿距    ${stats.min_separation} m${stats.min_separation < 10 ? '  ⚠ 低于 10 m' : ''}`);
console.log(`  路面半宽    ${hws[0]}..${hws[hws.length - 1]} m（中位 ${hws[Math.floor(hws.length / 2)]}）`);

if (SCAN) {
  console.log('\n(--scan：只报告，不写文件)');
  process.exit(0);
}
const route = {
  name: NAME,
  source: SOURCE,
  closed: false,
  length: stats.length,
  bbox: stats.bbox,
  min_radius: stats.min_radius,
  max_grade: stats.max_grade,
  min_separation: stats.min_separation,
  half_width: gHw,
  points: gPts.map((p) => p.map((v) => Math.round(v * 1000) / 1000)),
};
mkdirSync(OUT, { recursive: true });
writeFileSync(resolve(OUT, 'route.json'), JSON.stringify(route));
console.log(`\n已写出 ${resolve(OUT, 'route.json')}（${route.points.length} 点）`);
