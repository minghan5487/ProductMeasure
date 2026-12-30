// 一般鏡頭即時量測：
//   側面：卡片墊在商品底下，用卡片那條線的長度當尺規 → 長、高
//   俯視：不用卡片，只取長寬比例 → 寬 = 長 × 比例
(function (root) {
'use strict';

const DEPTH_MM = 15;   // 依實測（AirPods Pro 盒）校正
const dist = (d, i, j) => { const a = d[i] - d[j], b = d[i + 1] - d[j + 1], c = d[i + 2] - d[j + 2]; return Math.sqrt(a * a + b * b + c * c); };
const lum = (d, i) => (d[i] * 77 + d[i + 1] * 150 + d[i + 2] * 29) >> 8;

// 從畫面中央長出商品區域
function grow(img, sp) {
  const { width: W, height: H, data: d } = img, N = W * H;
  const cx = Math.max(3, Math.min(W - 4, Math.round(sp ? sp[0] : W / 2))), cy = Math.max(3, Math.min(H - 4, Math.round(sp ? sp[1] : H / 2)));
  // 種子顏色：中央 7×7 的平均
  const seed = [0, 0, 0]; let n = 0;
  for (let y = cy - 3; y <= cy + 3; y++) for (let x = cx - 3; x <= cx + 3; x++) { const i = (y * W + x) * 4; seed[0] += d[i]; seed[1] += d[i + 1]; seed[2] += d[i + 2]; n++; }
  seed[0] /= n; seed[1] /= n; seed[2] /= n;
  const sd = i => Math.hypot(d[i] - seed[0], d[i + 1] - seed[1], d[i + 2] - seed[2]);
  const mask = new Uint8Array(N), st = [cy * W + cx];
  mask[cy * W + cx] = 1; let area = 0;
  while (st.length) {
    const p = st.pop(), x = p % W, y = (p - x) / W; area++;
    for (const q of [x > 0 ? p - 1 : -1, x < W - 1 ? p + 1 : -1, y > 0 ? p - W : -1, y < H - 1 ? p + W : -1]) {
      if (q < 0 || mask[q]) continue;
      if (dist(d, p * 4, q * 4) < 20 && sd(q * 4) < 75) { mask[q] = 1; st.push(q); }
    }
  }
  return { mask, area, W, H, seed };
}

// 開運算：去掉比 k 像素還細的部分（例如卡片那條線、雜點）
function open(mask, W, H, k) {
  const er = new Uint8Array(mask.length), out = new Uint8Array(mask.length), r = k >> 1;
  for (let y = r; y < H - r; y++) for (let x = r; x < W - r; x++) {
    let ok = 1;
    for (let dy = -r; dy <= r && ok; dy++) for (let dx = -r; dx <= r; dx++) if (!mask[(y + dy) * W + x + dx]) { ok = 0; break; }
    er[y * W + x] = ok;
  }
  for (let y = r; y < H - r; y++) for (let x = r; x < W - r; x++) {
    if (!er[y * W + x]) continue;
    for (let dy = -r; dy <= r; dy++) for (let dx = -r; dx <= r; dx++) out[(y + dy) * W + x + dx] = 1;
  }
  return out;
}
function bbox(mask, W, H) {
  let x0 = W, x1 = -1, y0 = H, y1 = -1, a = 0;
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) if (mask[y * W + x]) { a++; if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y; }
  return { x0, x1, y0, y1, a };
}
// 追蹤：從上一幀商品的位置附近，找顏色像商品的點當種子
function findSeed(img, tr) {
  const { width: W, height: H, data: d } = img;
  if (!tr) return [W / 2, H / 2];
  const ok = (x, y) => { if (x < 3 || y < 3 || x >= W - 3 || y >= H - 3) return false; const i = ((y | 0) * W + (x | 0)) * 4; return Math.hypot(d[i] - tr.c[0], d[i + 1] - tr.c[1], d[i + 2] - tr.c[2]) < 40; };
  if (ok(tr.x, tr.y)) return [tr.x, tr.y];
  for (let r = 4; r <= 60; r += 4) for (let a = 0; a < 6.283; a += 0.5) { const x = tr.x + r * Math.cos(a), y = tr.y + r * Math.sin(a); if (ok(x, y)) return [x, y]; }
  return null;
}
// 清晰度：商品範圍內相鄰像素的亮度差平均（晃動模糊時會掉很多）
function sharpness(img, b) {
  const { width: W, data: d } = img; let s = 0, n = 0;
  for (let y = b.y0 + 1; y < b.y1; y += 2) for (let x = b.x0 + 1; x < b.x1; x += 2) { const i = (y * W + x) * 4; s += Math.abs(lum(d, i) - lum(d, i + 4)) + Math.abs(lum(d, i) - lum(d, i + W * 4)); n++; }
  return n ? s / n : 0;
}
function check(g) {
  const frac = g.area / (g.W * g.H);
  if (frac < 0.01) return '把圓圈對準商品（商品太小或沒對到）';
  if (frac > 0.6) return '圓圈對到背景了：請對準商品中央，或換一個和商品顏色差比較多的背景';
  return null;
}

// ---- 側面：長、高（任何角度：手機直拿、橫拿、歪拿都可以）----
function side(img, refMM, tr) {
  const sp = findSeed(img, tr); if (!sp) return { error: '跟丟了：點一下畫面上的商品', lost: true };
  const g = grow(img, sp), e = check(g); if (e) return { error: e, lost: !!tr };
  const { W, H } = g, d = img.data, m = open(g.mask, W, H, 5), b = bbox(m, W, H);
  if (b.a < 50) return { error: '把商品放進畫面' };
  if (b.x0 <= 1 || b.x1 >= W - 2 || b.y0 <= 1 || b.y1 >= H - 2) return { error: '商品要整個在畫面裡，鏡頭拿遠一點' };
  // 商品的方向：最小外接矩形
  const pts = [];
  for (let y = b.y0; y <= b.y1; y++) for (let x = b.x0; x <= b.x1; x++) { const i = y * W + x; if (m[i] && (!m[i - 1] || !m[i + 1] || !m[i - W] || !m[i + W])) pts.push([x + .5, y + .5]); }
  const r = minRect(hull(pts)), C = r.corners;
  const tk = { x: C.reduce((a, p) => a + p[0], 0) / 4, y: C.reduce((a, p) => a + p[1], 0) / 4, c: g.seed };

  // 卡片從側面看是一條「比兩側都亮、偏灰白」的細線
  const L_ = (x, y) => { x = Math.round(x); y = Math.round(y); return (x < 0 || y < 0 || x >= W || y >= H) ? -1 : lum(d, (y * W + x) * 4); };
  const isLine = (x, y, nx, ny) => {
    for (let o = -1; o <= 1; o++) {
      const px = x + nx * o, py = y + ny * o, xi = Math.round(px), yi = Math.round(py);
      if (xi < 4 || yi < 4 || xi >= W - 4 || yi >= H - 4) continue;
      const i = (yi * W + xi) * 4, mx = Math.max(d[i], d[i + 1], d[i + 2]), mn = Math.min(d[i], d[i + 1], d[i + 2]), c = lum(d, i);
      const a = Math.max(L_(px + nx * 3, py + ny * 3), L_(px + nx * 4, py + ny * 4)), bb = Math.max(L_(px - nx * 3, py - ny * 3), L_(px - nx * 4, py - ny * 4));
      if (mx - mn < 45 && c > a + 10 && c > bb + 10) return true;
    }
    return false;
  };
  // 沿商品四個邊各找一次：從邊的兩端往外延伸
  let best = null;
  for (let s2 = 0; s2 < 4; s2++) {
    const A = C[s2], B = C[(s2 + 1) % 4], len0 = Math.hypot(B[0] - A[0], B[1] - A[1]);
    if (len0 < 8) continue;
    const ux = (B[0] - A[0]) / len0, uy = (B[1] - A[1]) / len0;
    // 往商品外面的法向量
    let nx = -uy, ny = ux; if ((A[0] + nx - tk.x) * nx + (A[1] + ny - tk.y) * ny < 0) { nx = -nx; ny = -ny; }
    for (let off = -6; off <= 14; off++) {
      const ax = A[0] + nx * off, ay = A[1] + ny * off;
      const run = (t0, dir) => { let t = t0, gap = 0, last = null; for (let k = 0; k < 400; k++) { t += dir; const x = ax + ux * t, y = ay + uy * t; if (x < 1 || y < 1 || x > W - 2 || y > H - 2) return { last, edge: true }; if (isLine(x, y, nx, ny)) { last = t; gap = 0; } else if (last !== null && ++gap > 3) break; else if (last === null && Math.abs(t - t0) > 6) break; } return { last, edge: false }; };
      const lo = run(1, -1), hi = run(len0 - 1, 1);
      if (lo.last === null || hi.last === null) continue;
      const len = hi.last - lo.last;
      if (len > len0 * 1.05 && (!best || len > best.len))
        best = { len, side: len0, other: s2 % 2 ? r.w : r.h, edge: lo.edge || hi.edge,
                 x0: ax + ux * lo.last, y0: ay + uy * lo.last, x1: ax + ux * hi.last, y1: ay + uy * hi.last };
    }
  }
  if (!best) return { error: '找不到卡片：卡片要墊在商品底下，兩端露出商品外面', poly: C, track: tk };
  if (best.edge) return { error: '卡片兩端要完整入鏡，鏡頭拿遠一點', poly: C, card: best, track: tk };
  // 深度修正（見上方 DEPTH_MM）
  const f = 26 / 43.267 * Math.hypot(W, H), Z = f * refMM / best.len, k = refMM / best.len * (1 + DEPTH_MM / Z);
  // 平行卡片的那一邊 = 長，垂直的 = 高
  const par = best.side, perp = Math.abs(par - r.w) < Math.abs(par - r.h) ? r.h : r.w;
  return { L: par * k, H: perp * k, poly: C, card: best, Z, track: tk, sharp: sharpness(img, b) };
}
const rect = b => [[b.x0, b.y0], [b.x1, b.y0], [b.x1, b.y1], [b.x0, b.y1]];

// ---- 俯視：長寬比例 ----
function top(img, tr) {
  const sp = findSeed(img, tr); if (!sp) return { error: '跟丟了：點一下畫面上的商品', lost: true };
  const g = grow(img, sp), e = check(g); if (e) return { error: e, lost: !!tr };
  const { W, H } = g, m = open(g.mask, W, H, 3), b = bbox(m, W, H);
  if (b.x0 <= 1 || b.x1 >= W - 2 || b.y0 <= 1 || b.y1 >= H - 2) return { error: '商品要整個在畫面裡，鏡頭拿遠一點' };
  const pts = [];
  for (let y = b.y0; y <= b.y1; y++) for (let x = b.x0; x <= b.x1; x++) {
    const i = y * W + x; if (!m[i]) continue;
    if (!m[i - 1] || !m[i + 1] || !m[i - W] || !m[i + W]) pts.push([x + .5, y + .5]);
  }
  if (pts.length < 20) return { error: '把圓圈對準商品' };
  const r = minRect(hull(pts));
  const cx = r.corners.reduce((a, p) => a + p[0], 0) / 4, cy = r.corners.reduce((a, p) => a + p[1], 0) / 4;
  return { ratio: Math.min(r.w, r.h) / Math.max(r.w, r.h), poly: r.corners, track: { x: cx, y: cy, c: g.seed }, sharp: sharpness(img, b) };
}

function hull(pts) {
  pts = pts.slice().sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  const cr = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]), lo = [], up = [];
  for (const p of pts) { while (lo.length >= 2 && cr(lo[lo.length - 2], lo[lo.length - 1], p) <= 0) lo.pop(); lo.push(p); }
  for (let i = pts.length - 1; i >= 0; i--) { const p = pts[i]; while (up.length >= 2 && cr(up[up.length - 2], up[up.length - 1], p) <= 0) up.pop(); up.push(p); }
  return lo.slice(0, -1).concat(up.slice(0, -1));
}
function minRect(h) {
  let best = null;
  for (let i = 0; i < h.length; i++) {
    const p = h[i], q = h[(i + 1) % h.length], a = Math.atan2(q[1] - p[1], q[0] - p[0]), c = Math.cos(a), s = Math.sin(a);
    let u0 = 1e9, u1 = -1e9, w0 = 1e9, w1 = -1e9;
    for (const v of h) { const u = v[0] * c + v[1] * s, w = -v[0] * s + v[1] * c; u0 = Math.min(u0, u); u1 = Math.max(u1, u); w0 = Math.min(w0, w); w1 = Math.max(w1, w); }
    const area = (u1 - u0) * (w1 - w0);
    if (!best || area < best.area) best = { area, w: u1 - u0, h: w1 - w0, a, u0, u1, w0, w1 };
  }
  const { a, u0, u1, w0, w1 } = best, c = Math.cos(a), s = Math.sin(a);
  best.corners = [[u0, w0], [u1, w0], [u1, w1], [u0, w1]].map(([u, w]) => [u * c - w * s, u * s + w * c]);
  return best;
}

// ---- 尺寸圖 ----
function sheet(L, W, H) {
  const f1 = v => v.toFixed(1), cw = 1500, ch = 1220, c = document.createElement('canvas'); c.width = cw; c.height = ch; const x = c.getContext('2d');
  x.fillStyle = '#fff'; x.fillRect(0, 0, cw, ch);
  x.fillStyle = '#000'; x.font = 'bold 64px -apple-system,sans-serif'; x.fillText('商品尺寸', 80, 130);
  x.fillStyle = '#555'; x.font = '500 46px -apple-system,sans-serif'; x.fillText(`長 ${f1(L)} × 寬 ${f1(W)} × 高 ${f1(H)} mm`, 80, 210);
  const k = 520 / Math.max(L, W, H), l = L * k, w = W * k, h = H * k, c30 = Math.cos(Math.PI / 6), s30 = .5;
  const ox = 750 - (l - w) * c30 / 2, oy = 380 + h + (l + w) * s30 + 40, P = (a, b, d) => [ox + a * c30 - d * c30, oy - b - a * s30 - d * s30];
  const F = [[[0,h,0],[l,h,0],[l,h,w],[0,h,w]], [[0,0,0],[l,0,0],[l,h,0],[0,h,0]], [[0,0,0],[0,0,w],[0,h,w],[0,h,0]]];
  [.10, .18, .26].forEach((a, i) => { x.beginPath(); F[i].forEach((p, j) => { const q = P(...p); j ? x.lineTo(...q) : x.moveTo(...q); }); x.closePath(); x.fillStyle = `rgba(255,122,26,${a})`; x.fill(); x.lineWidth = 4; x.strokeStyle = '#000'; x.stroke(); });
  x.fillStyle = '#ff7a1a'; x.font = 'bold 44px -apple-system,sans-serif'; x.textAlign = 'center';
  let p = P(l / 2, 0, 0); x.fillText(`長 ${f1(L)}`, p[0] + 50, p[1] + 64);
  p = P(0, 0, w / 2); x.fillText(`寬 ${f1(W)}`, p[0] - 50, p[1] + 64);
  p = P(0, h / 2, w); x.fillText(`高 ${f1(H)}`, p[0] - 100, p[1] + 14);
  x.textAlign = 'start'; x.fillStyle = '#888'; x.font = '30px sans-serif'; x.fillText('單位：mm　鏡頭即時量測，以卡片為尺規', 80, ch - 50);
  return c.toDataURL('image/png');
}

const api = { side, top, sheet, grow };
if (typeof module !== 'undefined' && module.exports) module.exports = api; else root.LiveMeasure = api;
})(typeof self !== 'undefined' ? self : this);
