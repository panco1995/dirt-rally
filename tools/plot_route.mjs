#!/usr/bin/env node
// 把路线文件叠加到路面几何上做 ASCII 体检：'.'=路面  'o'=中心线  'x'=中心线点
import { readFileSync } from 'node:fs';

const objPath = process.argv[2];
const routePath = process.argv[3];
const cell = parseFloat(process.argv[4] ?? '4');
const lines = readFileSync(objPath, 'utf8').split('\n');
const verts = [];
const objects = [];
let cur = null;
for (const line of lines) {
  if (line.length === 0) continue;
  const c = line.charCodeAt(0);
  if (c === 118 && line.charCodeAt(1) === 32) {
    const p = line.split(/\s+/);
    verts.push([+p[1], +p[2]]);
  } else if (line.startsWith('o ') || line.startsWith('g ')) {
    cur = { name: line.slice(2).trim(), faces: [] };
    objects.push(cur);
  } else if (c === 102) {
    const p = line.trim().split(/\s+/);
    const idx = [];
    for (let k = 1; k < p.length; k++) idx.push(parseInt(p[k].split('/')[0], 10) - 1);
    cur.faces.push(idx);
  }
}
const route = JSON.parse(readFileSync(routePath, 'utf8'));
// route 是 Godot 坐标 (-obj_x, height, obj_y) → 平面用 (obj_x, obj_y)
const pts = route.points.map((p) => [-p[0], p[2]]);

let xmn = Infinity, xmx = -Infinity, ymn = Infinity, ymx = -Infinity;
for (const p of pts) {
  if (p[0] < xmn) xmn = p[0]; if (p[0] > xmx) xmx = p[0];
  if (p[1] < ymn) ymn = p[1]; if (p[1] > ymx) ymx = p[1];
}
const m = cell * 2;
xmn -= m; xmx += m; ymn -= m; ymx += m;
const W = Math.ceil((xmx - xmn) / cell) + 1;
const H = Math.ceil((ymx - ymn) / cell) + 1;
const grid = Array.from({ length: H }, () => new Array(W).fill(' '));
const put = (x, y, ch, over) => {
  const cx = Math.floor((x - xmn) / cell), cy = Math.floor((y - ymn) / cell);
  if (cx < 0 || cy < 0 || cx >= W || cy >= H) return;
  if (over || grid[cy][cx] === ' ') grid[cy][cx] = ch;
};
for (const o of objects) {
  if (!/^RD/i.test(o.name)) continue;
  for (const f of o.faces) {
    const t = f.map((i) => verts[i]);
    for (let k = 0; k < 3; k++) {
      const a = t[k], b = t[(k + 1) % 3];
      const steps = Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / (cell * 0.4)) + 1;
      for (let s = 0; s <= steps; s++) {
        const tt = s / steps;
        put(a[0] + (b[0] - a[0]) * tt, a[1] + (b[1] - a[1]) * tt, '.', false);
      }
    }
  }
}
for (let i = 1; i < pts.length; i++) {
  const a = pts[i - 1], b = pts[i];
  const steps = Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / (cell * 0.3)) + 1;
  for (let s = 0; s <= steps; s++) {
    const t = s / steps;
    put(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, 'o', true);
  }
}
console.log(`路线叠加图: ${W}x${H} @ ${cell} m/格  ('.'=路面 'o'=中心线)`);
for (let r = H - 1; r >= 0; r--) console.log(grid[r].join(''));
