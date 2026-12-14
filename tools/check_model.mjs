#!/usr/bin/env node
// 校验烘焙出来的模型二进制：格式、材质、面片组、顶点/索引块是否自洽。
// 不依赖 Godot —— 引擎那边的解析（scripts/gen/model_map.gd）读的是同一套格式。
import { readFileSync } from 'node:fs';

const files = process.argv.slice(2);
if (!files.length) {
  console.error('用法: node tools/check_model.mjs <model.bin> [...]');
  process.exit(1);
}
let failed = 0;
const fail = (f, msg) => { failed++; console.error(`  ✗ ${f}: ${msg}`); };

for (const file of files) {
  console.log(`\n== ${file} ==`);
  const b = readFileSync(file);
  let o = 0;
  if (b.slice(0, 7).toString('ascii') !== 'NFS5MDL') { fail(file, '魔数不对'); continue; }
  o = 7;
  const version = b.readUInt32LE(o); o += 4;
  if (version !== 1) { fail(file, `版本 ${version} 不认识`); continue; }
  const mc = b.readUInt32LE(o); o += 4;
  const mats = [];
  for (let i = 0; i < mc; i++) {
    const nl = b.readUInt32LE(o); o += 4;
    const name = b.slice(o, o + nl).toString('utf8'); o += nl;
    const tl = b.readUInt32LE(o); o += 4;
    const tex = b.slice(o, o + tl).toString('utf8'); o += tl;
    const flags = b.readUInt32LE(o); o += 4;
    mats.push({ name, tex, flags });
  }
  const sc = b.readUInt32LE(o); o += 4;
  const surfaces = [];
  let vAcc = 0, iAcc = 0;
  for (let i = 0; i < sc; i++) {
    const mat = b.readUInt32LE(o);
    const flags = b.readUInt32LE(o + 4);
    const vc = b.readUInt32LE(o + 8);
    const ic = b.readUInt32LE(o + 12);
    o += 16;
    surfaces.push({ mat, flags, vc, ic, vStart: vAcc, iStart: iAcc });
    vAcc += vc; iAcc += ic;
  }
  o += (4 - (o % 4)) % 4;
  const vOff = o, iOff = o + vAcc * 32;
  console.log(`  版本 ${version}  材质 ${mc}  面片组 ${sc}  顶点 ${vAcc}  索引 ${iAcc}`);
  console.log(`  头 ${o} B  顶点块 [${vOff}, ${vOff + vAcc * 32})  索引块 [${iOff}, ${iOff + iAcc * 4})  文件 ${b.length} B`);
  if (iOff + iAcc * 4 !== b.length) fail(file, `索引块末尾 ${iOff + iAcc * 4} ≠ 文件长度 ${b.length}`);

  // 材质索引越界 / 贴图路径
  const texSet = new Set();
  for (const s of surfaces) {
    if (s.mat >= mc) fail(file, `面片组引用了不存在的材质 ${s.mat}`);
    if (s.ic % 3 !== 0) fail(file, `面片组索引数 ${s.ic} 不是 3 的倍数`);
    const m = mats[s.mat];
    if (m && m.tex) texSet.add(m.tex);
  }
  const withTex = mats.filter((m) => m.tex).length;
  console.log(`  材质：带贴图 ${withTex} / ${mc}，不同贴图 ${texSet.size}，cutout ${mats.filter((m) => m.flags === 1).length}，blend ${mats.filter((m) => m.flags === 2).length}`);
  const cutout = mats.filter((m) => m.flags === 1).length;
  const blend = mats.filter((m) => m.flags === 2).length;
  console.log(`  透明模式：cutout ${cutout} / blend ${blend}`);

  // 几何：法线长度、索引范围、包围盒
  const floats = new Float32Array(b.buffer.slice(b.byteOffset + vOff, b.byteOffset + vOff + vAcc * 32));
  const idx = new Uint32Array(b.buffer.slice(b.byteOffset + iOff, b.byteOffset + iOff + iAcc * 4));
  let badN = 0, badIdx = 0, nan = 0;
  let mnx = Infinity, mxx = -Infinity, mny = Infinity, mxy = -Infinity, mnz = Infinity, mxz = -Infinity;
  for (let i = 0; i < vAcc; i++) {
    const x = floats[i * 8], y = floats[i * 8 + 1], z = floats[i * 8 + 2];
    const nx = floats[i * 8 + 3], ny = floats[i * 8 + 4], nz = floats[i * 8 + 5];
    if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(z)) nan++;
    const l = Math.hypot(nx, ny, nz);
    if (Math.abs(l - 1) > 0.02) badN++;
    mnx = Math.min(mnx, x); mxx = Math.max(mxx, x);
    mny = Math.min(mny, y); mxy = Math.max(mxy, y);
    mnz = Math.min(mnz, z); mxz = Math.max(mxz, z);
  }
  for (const v of idx) if (v >= vAcc) badIdx++;
  if (nan) fail(file, `${nan} 个顶点坐标不是有限数`);
  if (badN) fail(file, `${badN} 个顶点法线没归一化`);
  if (badIdx) fail(file, `${badIdx} 个索引越界`);

  // ⚠️ 组内局部索引判据（这条才是真正抓得住「索引基准错配」的那条）：
  //    加载器按「面片组起点 + 组内局部索引」取顶点，
  //    所以每个面的索引必须落在**它自己那一组**的顶点范围内。
  //    只查全局上界（v < vAcc）是抓不住的：
  //    索引写成全局的时候，全局范围内合法，但加载器会取到别的组去 ——
  //    实测就是这样让模型整个加载不出来的（越界读崩）。
  let badLocal = 0;
  let worstLocal = 0;
  for (const s of surfaces) {
    for (let k = 0; k < s.ic; k++) {
      const v = idx[s.iStart + k];
      if (v >= s.vc) {
        badLocal++;
        worstLocal = Math.max(worstLocal, v);
      }
    }
  }
  if (badLocal) {
    fail(file, `${badLocal} 个索引越出所属面片组的顶点范围（最大 ${worstLocal}）—— 索引基准错配`);
  }
  console.log(`  组内索引：${badLocal === 0 ? '全部落在本组顶点范围内 ✓' : '有越界'}`);
  console.log(`  包围盒  x ${mnx.toFixed(1)}..${mxx.toFixed(1)}  y ${mny.toFixed(1)}..${mxy.toFixed(1)}  z ${mnz.toFixed(1)}..${mxz.toFixed(1)}`);

  // 参与碰撞的面片
  let solidTris = 0, visualTris = 0;
  for (const s of surfaces) {
    if (s.flags & 1) solidTris += s.ic / 3; else visualTris += s.ic / 3;
  }
  console.log(`  三角：碰撞 ${solidTris} / 仅视觉 ${visualTris}`);
}
console.log(failed ? `\n✗ ${failed} 项不通过` : '\n✓ 全部通过');
process.exit(failed ? 1 : 0);
