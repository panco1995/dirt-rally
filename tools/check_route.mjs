#!/usr/bin/env node
/**
 * check_route.mjs —— 路线文件体检（不依赖 Godot）。
 *
 * 对着引擎的读取口径（scripts/gen/track_path.gd 的 _external_loaded）逐条校验：
 *   · JSON 是不是对象、points 够不够（引擎要求 ≥ 16 个点）
 *   · 坐标是不是有限数、是不是 Godot 坐标（x 右 / y 上 / -z 前进）
 *   · half_width 跟 points 一一对应、是不是正数
 *   · 文件里记的统计量跟重新算出来的是不是一致（防止手改数据改出自相矛盾）
 *   · 路线是不是以世界原点为中心（不居中的话路面会跑到地形外面去）
 *
 * 用法: node tools/check_route.mjs <route.json> [更多 route.json ...]
 */
import { readFileSync } from 'node:fs';

const files = process.argv.slice(2);
if (!files.length) {
  console.error('用法: node tools/check_route.mjs <route.json> [...]');
  process.exit(1);
}

let failed = 0;
const fail = (f, msg) => { failed++; console.error(`  ✗ ${f}: ${msg}`); };

const SAMPLE_SPACING = 1.34;   // TrackPath.SAMPLE_SPACING
const PROFILE_LOOK_M = 18.0;   // TrackPath.PROFILE_LOOK_M
const PROFILE_SMOOTH = 5;      // TrackPath.PROFILE_SMOOTH
const MIN_ARC = 100.0;         // 腿距：只看弧长相距 ≥ 100 m 的两点

function polylineLength(pts) {
  let s = 0;
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1], b = pts[i];
    s += Math.hypot(b[0] - a[0], b[2] - a[2]);   // 平面弧长（引擎按平面重采样）
  }
  return s;
}
function resample(pts, spacing) {
  const n = pts.length, segs = n - 1;
  const cum = [0];
  for (let i = 0; i < segs; i++) cum.push(cum[i] + Math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]));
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
function radiusWindow(pts) {
  // 18 m 切线窗口的半径（与 TrackPath.build_profiles_for 同一套）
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
    for (let j = -PROFILE_SMOOTH; j <= PROFILE_SMOOTH; j++) r = Math.min(r, radius[Math.min(n - 1, Math.max(0, i + j))]);
    worst = Math.min(worst, r);
  }
  return worst;
}
function radiusCircum(pts) {
  // 三点外接圆（旧 import_nfs5_track.py 的口径）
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
function bbox(pts) {
  const xs = pts.map((p) => p[0]), ys = pts.map((p) => p[1]), zs = pts.map((p) => p[2]);
  return [Math.min(...xs), Math.min(...ys), Math.min(...zs), Math.max(...xs), Math.max(...ys), Math.max(...zs)];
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
function minSeparation(pts, minArc = MIN_ARC) {
  let worst = Infinity;
  const n = pts.length;
  const cum = [0];
  for (let i = 0; i < n - 1; i++) cum.push(cum[i] + Math.hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]));
  for (let i = 0; i < n; i++) {
    for (let j = i + 2; j < n; j++) {
      if (cum[j] - cum[i] < minArc) continue;
      const d = Math.hypot(pts[i][0] - pts[j][0], pts[i][2] - pts[j][2]);
      if (d < worst) worst = d;
    }
  }
  return worst === Infinity ? 0 : worst;
}
function minSeparationIndex(pts) {
  // 另一种口径（旧的 import_nfs5_track.py）：任意两个不相邻点之间的最近平面距离，
  // 不管它们沿赛道隔多远 —— 发卡弯的两条腿就靠这个量出来。
  let worst = Infinity;
  const n = pts.length;
  const step = Math.max(1, Math.floor(n / 400));
  for (let i = 0; i < n; i++) {
    for (let j = i + 2; j < n; j += step) {
      if (j - i < 8 && n > 64) continue;
      const d = Math.hypot(pts[i][0] - pts[j][0], pts[i][2] - pts[j][2]);
      if (d < worst) worst = d;
    }
  }
  return worst === Infinity ? 0 : worst;
}
const close = (a, b, tol) => Math.abs(a - b) <= tol;
function polylineLength3D(pts) {
  let s = 0;
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1], b = pts[i];
    s += Math.hypot(b[0] - a[0], b[1] - a[1], b[2] - a[2]);
  }
  return s;
}

for (const file of files) {
  console.log(`\n== ${file} ==`);
  let data;
  try {
    data = JSON.parse(readFileSync(file, 'utf8'));
  } catch (e) {
    fail(file, `JSON 解析失败：${e.message}`);
    continue;
  }
  if (typeof data !== 'object' || data === null || Array.isArray(data)) {
    fail(file, '顶层不是 JSON 对象');
    continue;
  }
  const pts = data.points;
  if (!Array.isArray(pts) || pts.length < 16) {
    fail(file, `points 不够（引擎要求 ≥ 16，实际 ${Array.isArray(pts) ? pts.length : '无'}）`);
    continue;
  }
  let bad = 0;
  for (const p of pts) {
    if (!Array.isArray(p) || p.length < 3 || !p.every((v) => typeof v === 'number' && Number.isFinite(v))) bad++;
  }
  if (bad) fail(file, `${bad} 个点的坐标不是三个有限数`);
  if (bad) continue;

  console.log(`  名称        ${data.name}（source: ${data.source ?? '—'}）`);
  console.log(`  闭合        ${data.closed ? '是' : '否'}`);
  console.log(`  点数        ${pts.length}`);
  const sampled = resample(pts, SAMPLE_SPACING);
  const len = polylineLength(pts);
  console.log(`  长度        ${len.toFixed(2)} m（重采样后 ${sampled.length} 点 @ ${SAMPLE_SPACING} m）`);
  const bb = bbox(pts);
  console.log(`  包围盒      x ${bb[0].toFixed(1)}..${bb[3].toFixed(1)}  y ${bb[1].toFixed(1)}..${bb[4].toFixed(1)}  z ${bb[2].toFixed(1)}..${bb[5].toFixed(1)}`);
  const rWin = radiusWindow(sampled), rCir = radiusCircum(pts);
  console.log(`  最小半径    ${rWin.toFixed(2)} m（18 m 切线窗口口径）/ ${rCir.toFixed(2)} m（三点外接圆口径）`);
  const gRaw = maxGrade(pts), gRes = maxGrade(sampled);
  console.log(`  最大纵坡    ${(gRes * 100).toFixed(2)} %（重采样后）/ ${(gRaw * 100).toFixed(2)} %（原始点）`);
  const sep = minSeparation(pts);
  const sepIdx = minSeparationIndex(pts);
  console.log(`  最近腿距    ${sep.toFixed(2)} m（弧长 ≥ ${MIN_ARC} m）/ ${sepIdx.toFixed(2)} m（任意不相邻点，最严）`);

  // 文件里记的统计量 vs 重算（半径两种口径都认：历史文件用的是三点外接圆那套）
  if (typeof data.length === 'number' && !close(data.length, len, 0.5)) {
    if (!close(data.length, polylineLength3D(pts), 0.5)) fail(file, `length 记的是 ${data.length}，实算 ${len.toFixed(2)}`);
  }
  if (Array.isArray(data.bbox)) {
    if (data.bbox.length === 6) {
      for (let i = 0; i < 6; i++) {
        if (!close(data.bbox[i], bb[i], 0.5)) fail(file, `bbox[${i}] 记的是 ${data.bbox[i]}，实算 ${bb[i].toFixed(2)}`);
      }
    } else if (data.bbox.length === 4) {
      // 老格式：[minx, minz, maxx, maxz]
      const want = [bb[0], bb[2], bb[3], bb[5]];
      for (let i = 0; i < 4; i++) {
        if (!close(data.bbox[i], want[i], 0.5)) fail(file, `bbox[${i}] 记的是 ${data.bbox[i]}，实算 ${want[i].toFixed(2)}`);
      }
    } else {
      fail(file, `bbox 的元素个数是 ${data.bbox.length}（支持 4 或 6）`);
    }
  }
  if (typeof data.min_radius === 'number'
      && !close(data.min_radius, rWin, 0.5) && !close(data.min_radius, rCir, 0.5)) {
    fail(file, `min_radius 记的是 ${data.min_radius}，两种口径实算 ${rWin.toFixed(2)} / ${rCir.toFixed(2)}`);
  }
  if (typeof data.max_grade === 'number'
      && !close(data.max_grade, gRes, 0.002) && !close(data.max_grade, gRaw, 0.002)) {
    fail(file, `max_grade 记的是 ${data.max_grade}，实算 ${(gRes * 100).toFixed(2)}% / ${(gRaw * 100).toFixed(2)}%`);
  }
  if (typeof data.min_separation === 'number'
      && !close(data.min_separation, sep, 0.5) && !close(data.min_separation, sepIdx, 0.5)) {
    fail(file, `min_separation 记的是 ${data.min_separation}，实算 ${sep.toFixed(2)} / ${sepIdx.toFixed(2)}`);
  }

  // 逐点半宽
  if (data.half_width !== undefined) {
    if (!Array.isArray(data.half_width)) fail(file, 'half_width 不是数组');
    else if (data.half_width.length !== pts.length) fail(file, `half_width 有 ${data.half_width.length} 个，跟 points（${pts.length}）对不上`);
    else {
      const badw = data.half_width.filter((w) => !(typeof w === 'number' && Number.isFinite(w) && w > 0)).length;
      if (badw) fail(file, `${badw} 个半宽不是正数`);
      const ws = [...data.half_width].sort((a, b) => a - b);
      console.log(`  路面半宽    ${ws[0].toFixed(2)}..${ws[ws.length - 1].toFixed(2)} m（中位 ${ws[Math.floor(ws.length / 2)].toFixed(2)}）`);
    }
  }

  // 居中检查：世界是以原点为中心的
  const cx = (bb[0] + bb[3]) / 2, cz = (bb[2] + bb[5]) / 2;
  const half = Math.max(bb[3] - bb[0], bb[5] - bb[2]) / 2;
  if (Math.abs(cx) > 1 || Math.abs(cz) > 1) fail(file, `路线没居中（中心 x=${cx.toFixed(1)} z=${cz.toFixed(1)}）—— 世界以原点为中心，不居中的话路面会掉到地形外面`);
  else console.log(`  居中        ✓（半宽 ${half.toFixed(0)} m）`);

  // 腿距：低于 10 m 时路面 ribbon 会互相压（README「怎么加一张 NFS 赛道」）
  if (sepIdx < 10) console.warn(`  ⚠ 最近腿距 ${sepIdx.toFixed(2)} m < 10 m：路面 ribbon 会互相压，地形压平会打架`);
  // 坡度：外置路线不再削坡，引擎直接用文件里的高程
  if (gRes > 0.3) console.warn(`  ⚠ 最大纵坡 ${(gRes * 100).toFixed(1)}%：外置路线不削坡，这个坡度会很硬`);
}

console.log(failed ? `\n✗ ${failed} 项不通过` : '\n✓ 全部通过');
process.exit(failed ? 1 : 0);
