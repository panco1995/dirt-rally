#!/usr/bin/env node
/**
 * bake_nfs5_model.mjs —— 把 NFS5 赛道的几何体**烘焙**成引擎能直接吃的二进制。
 *
 * 为什么不用 Godot 的 OBJ 导入器
 * ------------------------------
 *   1) 源目录 assets/nfs/NFS5/ 有 .gdignore —— Godot 整目录跳过，编辑器根本不会导入它；
 *   2) 那 4282 个物件 × 168 个材质，交给编辑器导入会让 .godot 缓存涨一大截，
 *      而且导入结果（.import 文件）要跟着入库；
 *   3) 烘焙出来的二进制更小、运行时加载更快（GDScript 里一次 to_float32_array()
 *      就能拿到全部顶点，不用逐顶点 decode）。
 *
 * 烘焙做了三件事
 * --------------
 *   · **裁剪**：只保留世界方框内的三角（世界外的地方由引擎的自然地形接着铺）
 *   · **变换**：OBJ 是 Z 轴朝上的，转成 Godot 的 Y 朝上，并套用跟路线文件
 *     完全一样的居中偏移（偏移量从 source_transform.json 读）
 *   · **归组**：按材质分成若干 surface，每个 surface 一个面片集
 *
 * 顶点格式（每 8 个 float32）：位置 3 + 法线 3 + UV 2
 * 索引格式：每 1 个 uint32
 *
 * 用法
 * ----
 *   node tools/bake_nfs5_model.mjs \
 *     --obj assets/nfs/NFS5/alps/geometry.obj \
 *     --mtl assets/nfs/NFS5/alps/material.mtl \
 *     --transform assets/nfs/nfs5_alps/source_transform.json \
 *     --out assets/nfs/nfs5_alps/model \
 *     --half 850 --name nfs5_alps
 */
import { readFileSync, writeFileSync, mkdirSync, copyFileSync, existsSync, readdirSync } from 'node:fs';
import { resolve, join, basename } from 'node:path';

// ── 参数 ────────────────────────────────────────────────────────────────────
const argv = process.argv.slice(2);
const arg = (name, def = null) => {
  const i = argv.indexOf('--' + name);
  return i >= 0 && i + 1 < argv.length ? argv[i + 1] : def;
};
const has = (name) => argv.includes('--' + name);

const OBJ = arg('obj');
const MTL = arg('mtl');
const TRANSFORM = arg('transform');
const OUT = arg('out');
const NAME = arg('name', 'model');
const HALF = parseFloat(arg('half', '850'));      // 世界半边长（米）：只保留这个方框内的几何
if (!OBJ || !MTL || !TRANSFORM || !OUT) {
  console.error('用法: node tools/bake_nfs5_model.mjs --obj <geometry.obj> --mtl <material.mtl> --transform <source_transform.json> --out <dir> [--half 850]');
  process.exit(1);
}
const tf = JSON.parse(readFileSync(TRANSFORM, 'utf8'));

// ── 读材质表 ────────────────────────────────────────────────────────────────
// MTL 很简单：newmtl / Ka / Kd / Ks / illum / Ns / alpha_mode / map_Kd。
const mtlText = readFileSync(MTL, 'utf8');
const materials = new Map();
{
  let cur = null;
  for (const raw of mtlText.split('\n')) {
    const line = raw.trim();
    if (!line) continue;
    const sp = line.indexOf(' ');
    const key = sp < 0 ? line : line.slice(0, sp);
    const val = sp < 0 ? '' : line.slice(sp + 1).trim();
    if (key === 'newmtl') {
      cur = { name: val, tex: '', mode: 'opaque' };
      materials.set(val, cur);
    } else if (!cur) {
      continue;
    } else if (key === 'map_Kd') {
      cur.tex = val;
    } else if (key === 'alpha_mode') {
      cur.mode = val;               // cutout / blend
    }
  }
}
console.log(`材质 ${materials.size} 个`);

// ── 读几何体 ────────────────────────────────────────────────────────────────
const lines = readFileSync(OBJ, 'utf8').split('\n');
const verts = [];        // [x, y, z]（OBJ 坐标：y 前进、z 高）
const uvs = [];
const objects = [];
let cur = null, curMat = '';
for (const line of lines) {
  if (line.length === 0) continue;
  const c = line.charCodeAt(0);
  if (c === 118 && line.charCodeAt(1) === 32) {          // "v "
    const p = line.split(/\s+/);
    verts.push([+p[1], +p[2], +p[3]]);
  } else if (line.startsWith('vt ')) {                    // "vt "
    const p = line.trim().split(/\s+/);
    uvs.push([+p[1], +p[2]]);
  } else if (line.startsWith('usemtl')) {
    curMat = line.slice(6).trim();
  } else if (line.startsWith('o ') || line.startsWith('g ')) {
    cur = { name: line.slice(2).trim(), mat: curMat, faces: [] };
    objects.push(cur);
  } else if (c === 102) {                                 // "f "
    const p = line.trim().split(/\s+/);
    const idx = [], uv = [];
    for (let k = 1; k < p.length; k++) {
      const parts = p[k].split('/');
      idx.push(parseInt(parts[0], 10) - 1);
      uv.push(parts[1] !== undefined ? parseInt(parts[1], 10) - 1 : -1);
    }
    cur.faces.push({ idx, uv });
  }
}
console.log(`顶点 ${verts.length} / UV ${uvs.length} / 物件 ${objects.length}`);

// ── 变换到 Godot 坐标 ───────────────────────────────────────────────────────
// Godot = (-obj.x - cx, obj.z - y0, obj.y - cz)
const CX = tf.cx, CZ = tf.cz, Y0 = tf.y0;
const toGodot = (v) => [-v[0] - CX, v[2] - Y0, v[1] - CZ];

// ── 裁剪 + 归组 ─────────────────────────────────────────────────────────────
// 物件名前缀决定分组：
//   RD*  路面     → 参与碰撞（可行驶）
//   CNK* 地形     → **只渲染，不参与碰撞**（原因见下）
//   其它  景物     → 只渲染，不参与碰撞（小物件参与碰撞反而硌车）
//
// ⚠️ 地形为什么不参与碰撞（实测，不是猜的）：
//   NFS5 的地形（CNK*）是**低精度网格**，道路处没有挖洞 ——
//   实测地形面恒在路面上方约 9 m（全线抽样：路面高 - 路线高中位 -0.04 m，
//   而地形高 - 路面高中位 +9.00 m）。
//   也就是说地形是一张「盖在路面上方 9 m 的壳子」。
//   如果让它参与碰撞：
//     · 从上往下打射线，先撞到地形（比路面高 9 m）→ 车开在盖子上而不是路面；
//     · 地形块盖住的那些路段，路面被完全埋住 → 射线打空 → 车掉出世界。
//   只留路面做碰撞后：全线 190/190 抽样点命中，路面高与路线高偏差 ≤ 0.52 m，
//   路面横向覆盖 3.5~6 m（与 route.json 的逐点半宽 3.61~6.71 m 吻合）。
const GROUPS = [
  { key: 'road', match: /^RD/i, solid: true },
  { key: 'terrain', match: /^CNK/i, solid: false },
  { key: 'props', match: /.*/, solid: false },
];
const groupOf = (name) => {
  for (const g of GROUPS) if (g.match.test(name)) return g;
  return GROUPS[GROUPS.length - 1];
};

const surfaces = new Map();     // key = group|mat → {mat, solid, verts:[], norms:[], uvs:[], idx:[]}
const inBox = (gx, gy, gz) =>
  gx >= -HALF && gx <= HALF && gz >= -HALF && gz <= HALF;

let triTotal = 0, triKept = 0, triClipped = 0;
for (const o of objects) {
  const grp = groupOf(o.name);
  for (const f of o.faces) {
    triTotal++;
    // 面片是三角形；四边形（万一有）按扇形拆
    const n = f.idx.length;
    for (let k = 2; k < n; k++) {
      // ⚠️ 顶点顺序在这里就要**翻转**（第 2、3 个点对调）。
      //    OBJ 的正面约定是逆时针（CCW），Godot 是顺时针（CW）——
      //    直接照搬 OBJ 的绕序，Godot 会把每个面都当成**背面**：
      //      · 渲染：背面剔除把路面剔掉 → 路面看不见
      //      · 物理：单面碰撞把路面当背面 → 从上往下打的射线全部打空
      //        （实测：修正前贴着路面打射线 15/15 全空，车会直接穿过路面掉出世界；
      //          翻转后 15/15 全中，高度偏差 ≤ 0.31 m）
      //    法线在下面按翻转后的顺序重算，方向也跟着翻 —— 保持朝上。
      const tri = [f.idx[0], f.idx[k], f.idx[k - 1]];
      const tuv = [f.uv[0], f.uv[k], f.uv[k - 1]];
      const g = tri.map((i) => toGodot(verts[i]));
      // 裁剪：三个顶点都在方框外就丢掉；跨界的保留（宁可多留，不可少留）
      let inside = 0;
      for (const p of g) if (inBox(p[0], p[1], p[2])) inside++;
      if (inside === 0) { triClipped++; continue; }
      triKept++;
      const key = grp.key + '|' + o.mat;
      let s = surfaces.get(key);
      if (!s) {
        s = { mat: o.mat, solid: grp.solid, group: grp.key, verts: [], norms: [], uvs: [], idx: [] };
        surfaces.set(key, s);
      }
      const base = s.verts.length / 3;
      for (let t = 0; t < 3; t++) {
        s.verts.push(g[t][0], g[t][1], g[t][2]);
        s.norms.push(0, 0, 0);
        const uvi = tuv[t];
        if (uvi >= 0 && uvi < uvs.length) s.uvs.push(uvs[uvi][0], uvs[uvi][1]);
        else s.uvs.push(0, 0);
        s.idx.push(base + t);
      }
    }
  }
}
console.log(`三角 ${triTotal}，保留 ${triKept}，裁掉 ${triClipped}`);

// ── 算法线（面法线累加到顶点，再归一化）──────────────────────────────────
//
// 绕向在读面片时已经翻转过（见上面的注释），这里的叉积用的是**翻转后**的顺序。
// 右手定则 (b-a)×(c-a) 在这个顺序下指向**背面**，所以取反 ——
// 得到的法线是 Godot 约定下「正面那一侧」的方向（路面朝上）。
for (const s of surfaces.values()) {
  const n = s.idx.length;
  for (let t = 0; t < n; t += 3) {
    const i0 = s.idx[t], i1 = s.idx[t + 1], i2 = s.idx[t + 2];
    const ax = s.verts[i0 * 3], ay = s.verts[i0 * 3 + 1], az = s.verts[i0 * 3 + 2];
    const bx = s.verts[i1 * 3], by = s.verts[i1 * 3 + 1], bz = s.verts[i1 * 3 + 2];
    const cx = s.verts[i2 * 3], cy = s.verts[i2 * 3 + 1], cz = s.verts[i2 * 3 + 2];
    const ux = bx - ax, uy = by - ay, uz = bz - az;
    const vx = cx - ax, vy = cy - ay, vz = cz - az;
    const nx = -(uy * vz - uz * vy);
    const ny = -(uz * vx - ux * vz);
    const nz = -(ux * vy - uy * vx);
    for (const i of [i0, i1, i2]) {
      s.norms[i * 3] += nx; s.norms[i * 3 + 1] += ny; s.norms[i * 3 + 2] += nz;
    }
  }
  for (let i = 0; i < s.norms.length; i += 3) {
    const l = Math.hypot(s.norms[i], s.norms[i + 1], s.norms[i + 2]);
    if (l > 1e-9) { s.norms[i] /= l; s.norms[i + 1] /= l; s.norms[i + 2] /= l; }
    else { s.norms[i] = 0; s.norms[i + 1] = 1; s.norms[i + 2] = 0; }
  }
}

// ── 材质表 ──────────────────────────────────────────────────────────────────
const matList = [];
const matIndex = new Map();
const usedMats = [...surfaces.values()].map((s) => s.mat);
for (const name of usedMats) {
  if (matIndex.has(name)) continue;
  const m = materials.get(name) ?? { name, tex: '', mode: 'opaque' };
  matIndex.set(name, matList.length);
  matList.push(m);
}
console.log(`用到的材质 ${matList.length} / ${materials.size}`);

// ── 写二进制 ────────────────────────────────────────────────────────────────
// 布局：
//   magic "NFS5MDL" + version u32
//   material_count u32
//     每个：name 长度 u32 + name 字节，tex 长度 u32 + tex 字节，flags u32
//   surface_count u32
//     每个：material_index u32, flags u32(1=参与碰撞),
//           vertex_count u32, index_count u32
//   顶点块（float32）：所有 surface 的顶点连成一块
//   索引块（uint32）：所有 surface 的索引连成一块
const enc = new TextEncoder();
const chunks = [];
let headerSize = 0;
const surfaceMeta = [];
{
  // 先算头部大小（变长字符串）
  const matBytes = matList.map((m) => {
    const n = enc.encode(m.name), t = enc.encode(m.tex);
    return { n, t, flags: m.mode === 'cutout' ? 1 : (m.mode === 'blend' ? 2 : 0) };
  });
  headerSize = 7 + 4 + 4;
  for (const m of matBytes) headerSize += 4 + m.n.length + 4 + m.t.length + 4;
  headerSize += 4;
  for (const s of surfaces.values()) headerSize += 4 * 5;
}
const head = [];
head.push(enc.encode('NFS5MDL'));
{
  const b = new ArrayBuffer(4);
  new DataView(b).setUint32(0, 1, true);
  head.push(new Uint8Array(b));
}
{
  const b = new ArrayBuffer(4);
  new DataView(b).setUint32(0, matList.length, true);
  head.push(new Uint8Array(b));
}
for (const m of matList) {
  const n = enc.encode(m.name), t = enc.encode(m.tex);
  const nb = new ArrayBuffer(4); new DataView(nb).setUint32(0, n.length, true);
  const tb = new ArrayBuffer(4); new DataView(tb).setUint32(0, t.length, true);
  const fb = new ArrayBuffer(4);
  new DataView(fb).setUint32(0, m.mode === 'cutout' ? 1 : (m.mode === 'blend' ? 2 : 0), true);
  head.push(new Uint8Array(nb), n, new Uint8Array(tb), t, new Uint8Array(fb));
}
{
  const b = new ArrayBuffer(4);
  new DataView(b).setUint32(0, surfaces.size, true);
  head.push(new Uint8Array(b));
}
const vertFloats = [];
const indexUints = [];
// 面片表 flags 的位定义（加载器 scripts/gen/model_map.gd 按同样的约定读）：
//   bit0      = 参与碰撞
//   bit1..2   = 组别：0 = 路面，1 = 地形，2 = 景物
// 引擎要靠组别区分「路面」和「地形」——
// 比如判断车开在哪、抓地力怎么算、要不要铺程序化路面。
const GROUP_ID = { road: 0, terrain: 1, props: 2 };
for (const s of surfaces.values()) {
  const vb = new ArrayBuffer(16);
  const dv = new DataView(vb);
  dv.setUint32(0, matIndex.get(s.mat), true);
  dv.setUint32(4, (s.solid ? 1 : 0) | ((GROUP_ID[s.group] ?? 2) << 1), true);
  dv.setUint32(8, s.verts.length / 3, true);
  dv.setUint32(12, s.idx.length, true);
  head.push(new Uint8Array(vb));
  surfaceMeta.push(s);
  for (let i = 0; i < s.verts.length / 3; i++) {
    vertFloats.push(
      s.verts[i * 3], s.verts[i * 3 + 1], s.verts[i * 3 + 2],
      s.norms[i * 3], s.norms[i * 3 + 1], s.norms[i * 3 + 2],
      s.uvs[i * 2], s.uvs[i * 2 + 1],
    );
  }
  // ⚠️ 索引必须是**组内局部**的（0 起算），不能加全局偏移 base。
  //    加载器（scripts/gen/model_map.gd）按「面片组起点 + 组内局部索引」取顶点，
  //    这里再加一次 base 就会取到别的组里去（读出来是别的组的顶点，
  //    而且会越界 —— 这个错配会让模型根本加载不出来）。
  for (const idx of s.idx) indexUints.push(idx);
}
const vertBuf = new Float32Array(vertFloats);
const idxBuf = new Uint32Array(indexUints);

mkdirSync(OUT, { recursive: true });
const outPath = resolve(OUT, 'model.bin');
const fd = [];
let total = 0;
for (const c of head) { fd.push(Buffer.from(c)); total += c.length; }
const headBuf = Buffer.concat(fd);
// 顶点块与索引块要 4 字节对齐
const pad = (4 - (headBuf.length % 4)) % 4;
const vertBufB = Buffer.from(vertBuf.buffer, vertBuf.byteOffset, vertBuf.byteLength);
const idxBufB = Buffer.from(idxBuf.buffer, idxBuf.byteOffset, idxBuf.byteLength);
const out = Buffer.concat([headBuf, Buffer.alloc(pad), vertBufB, idxBufB]);
writeFileSync(outPath, out);
console.log(`已写出 ${outPath}（${(out.length / 1048576).toFixed(2)} MB，头 ${headBuf.length} B，顶点 ${vertBuf.length / 8}，索引 ${idxBuf.length}）`);

// ── 贴图 ────────────────────────────────────────────────────────────────────
// 源贴图在 assets/nfs/NFS5/alps/textures/，那个目录有 .gdignore，Godot 不会导入它，
// 运行时就拿不到 —— 所以把用到的贴图复制到输出目录（会被 Godot 正常导入）。
const texDir = resolve(OUT, 'textures');
mkdirSync(texDir, { recursive: true });
let copied = 0;
for (const m of matList) {
  if (!m.tex) continue;
  const src = resolve(join(MTL, '..'), m.tex);
  if (!existsSync(src)) { console.warn(`  缺贴图：${src}`); continue; }
  const dst = resolve(texDir, basename(m.tex));
  copyFileSync(src, dst);
  m.tex = 'textures/' + basename(m.tex);     // 贴图路径要改成输出目录里的相对路径
  copied++;
}
console.log(`贴图复制 ${copied} 张 → ${texDir}`);

// 材质表里的贴图路径改了 → 重写头部
{
  const enc2 = new TextEncoder();
  const head2 = [enc2.encode('NFS5MDL')];
  const u32 = (v) => { const b = new ArrayBuffer(4); new DataView(b).setUint32(0, v, true); return new Uint8Array(b); };
  head2.push(u32(1));
  head2.push(u32(matList.length));
  for (const m of matList) {
    const n = enc2.encode(m.name), t = enc2.encode(m.tex);
    head2.push(u32(n.length), n, u32(t.length), t, u32(m.mode === 'cutout' ? 1 : (m.mode === 'blend' ? 2 : 0)));
  }
  head2.push(u32(surfaces.size));
  for (const s of surfaceMeta) {
    // flags 与上面写头部时一致：bit0 = 参与碰撞，bit1..2 = 组别
    head2.push(u32(matIndex.get(s.mat)), u32((s.solid ? 1 : 0) | ((GROUP_ID[s.group] ?? 2) << 1)),
      u32(s.verts.length / 3), u32(s.idx.length));
  }
  const hb = Buffer.concat(head2.map((c) => Buffer.from(c)));
  const p2 = (4 - (hb.length % 4)) % 4;
  const out2 = Buffer.concat([hb, Buffer.alloc(p2), vertBufB, idxBufB]);
  writeFileSync(outPath, out2);
  console.log(`头部重写（贴图路径指向输出目录），最终 ${(out2.length / 1048576).toFixed(2)} MB`);
}

// ── 说明文件 ────────────────────────────────────────────────────────────────
{
  const lines2 = [];
  lines2.push(`# ${NAME} —— 烘焙后的 NFS5 几何体`);
  lines2.push('');
  lines2.push('由 `tools/bake_nfs5_model.mjs` 从 TailsLab 导出的 `geometry.obj` 烘焙而来。');
  lines2.push('**不是手工编辑的文件**，改赛道要改源几何体再重新烘焙。');
  lines2.push('');
  lines2.push('| 项 | 值 |');
  lines2.push('|---|---|');
  lines2.push(`| 三角数 | ${triKept} |`);
  lines2.push(`| 顶点数 | ${vertFloats.length / 8} |`);
  lines2.push(`| 面片组 | ${surfaces.size} |`);
  lines2.push(`| 材质 | ${matList.length} |`);
  lines2.push(`| 世界半边长 | ${HALF} m |`);
  lines2.push('');
  lines2.push('顶点格式：位置 3 + 法线 3 + UV 2（float32）；索引 uint32。');
  lines2.push('');
  lines2.push('## 来源与授权');
  lines2.push('');
  lines2.push('几何与贴图来自 EA 的《Need for Speed 5 (Porsche Unleashed)》的 `alps` 赛道，');
  lines2.push('版权归 EA Canada / EA Games。转换工具是 [TailsLab](https://github.com/AndyGura/tailslab)（Apache-2.0，');
  lines2.push('许可只覆盖它自己的代码）。');
  writeFileSync(resolve(OUT, 'README.md'), lines2.join('\n') + '\n');
}
