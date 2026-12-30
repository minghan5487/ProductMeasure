// 一般鏡頭即時量測：
//   側面：卡片墊在商品底下，用卡片那條線的長度當尺規 → 長、高
//   俯視：不用卡片，只取長寬比例 → 寬 = 長 × 比例
(function (root) {
'use strict';

const DEPTH_MM = 15;   // 依實測（AirPods Pro 盒）校正
const dist = (d, i, j) => { const a = d[i] - d[j], b = d[i + 1] - d[j + 1], c = d[i + 2] - d[j + 2]; return Math.sqrt(a * a + b * b + c * c); };
const lum = (d, i) => (d[i] * 77 + d[i + 1] * 150 + d[i + 2] * 29) >> 8;

// 從種子點長出商品區域：只看「和商品顏色像不像」，不會被蓋子縫、logo、反光切斷；之後補洞
function grow(img, sp) {
  const { width: W, height: H, data: d } = img, N = W * H;
  const cx = Math.max(3, Math.min(W - 4, Math.round(sp ? sp[0] : W / 2))), cy = Math.max(3, Math.min(H - 4, Math.round(sp ? sp[1] : H / 2)));
  // 種子顏色：種子附近 9×9 的中位數（避開剛好點在字或縫上）
  const rs = [], gs = [], bs = [];
  for (let y = cy - 4; y <= cy + 4; y++) for (let x = cx - 4; x <= cx + 4; x++) { const i = (y * W + x) * 4; rs.push(d[i]); gs.push(d[i + 1]); bs.push(d[i + 2]); }
  const med = a => a.sort((p, q) => p - q)[a.length >> 1], seed = [med(rs), med(gs), med(bs)];
  const sd = i => Math.hypot(d[i] - seed[0], d[i + 1] - seed[1], d[i + 2] - seed[2]);
  const raw = new Uint8Array(N);
  for (let i = 0; i < N; i++) if (sd(i * 4) < 62) raw[i] = 1;
  // 閉運算補縫（半徑 3），再取和種子相連的那一塊，最後補洞
  const closed = erode(dilate(raw, W, H, 3), W, H, 3);
  const mask = new Uint8Array(N), st = [cy * W + cx];
  if (!closed[cy * W + cx]) return { mask, area: 0, W, H, seed };
  mask[cy * W + cx] = 1; let area = 0;
  while (st.length) { const p = st.pop(), x = p % W; area++; for (const q of [x > 0 ? p - 1 : -1, x < W - 1 ? p + 1 : -1, p - W, p + W]) if (q >= 0 && q < N && closed[q] && !mask[q]) { mask[q] = 1; st.push(q); } }
  area += fillHoles(mask, W, H);
  return { mask, area, W, H, seed };
}
function dilate(m, W, H, r) { const o = new Uint8Array(m.length); for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) if (m[y * W + x]) for (let dy = -r; dy <= r; dy++) { const yy = y + dy; if (yy < 0 || yy >= H) continue; for (let dx = -r; dx <= r; dx++) { const xx = x + dx; if (xx >= 0 && xx < W) o[yy * W + xx] = 1; } } return o; }
function erode(m, W, H, r) { const o = new Uint8Array(m.length); for (let y = r; y < H - r; y++) for (let x = r; x < W - r; x++) { let ok = 1; for (let dy = -r; dy <= r && ok; dy++) for (let dx = -r; dx <= r; dx++) if (!m[(y + dy) * W + x + dx]) { ok = 0; break; } o[y * W + x] = ok; } return o; }
function fillHoles(m, W, H) {
  const out = new Uint8Array(m.length), st = [];
  for (let x = 0; x < W; x++) for (const y of [0, H - 1]) { const i = y * W + x; if (!m[i] && !out[i]) { out[i] = 1; st.push(i); } }
  for (let y = 0; y < H; y++) for (const x of [0, W - 1]) { const i = y * W + x; if (!m[i] && !out[i]) { out[i] = 1; st.push(i); } }
  while (st.length) { const p = st.pop(), x = p % W; for (const q of [x > 0 ? p - 1 : -1, x < W - 1 ? p + 1 : -1, p - W, p + W]) if (q >= 0 && q < m.length && !m[q] && !out[q]) { out[q] = 1; st.push(q); } }
  let added = 0; for (let i = 0; i < m.length; i++) if (!m[i] && !out[i]) { m[i] = 1; added++; }
  return added;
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

function side(img, refMM, tr) { const a = analyze(img, refMM, tr); return a; }
function sideCard(img, m, b, r, tk, refMM, W, H) {
  const d = img.data, C = r.corners;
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
      const run = (t0, dir) => { let t = t0, gap = 0, last = null, hits = 0; for (let k = 0; k < 400; k++) { t += dir; const x = ax + ux * t, y = ay + uy * t; if (x < 1 || y < 1 || x > W - 2 || y > H - 2) return { last, edge: true, hits }; if (isLine(x, y, nx, ny)) { last = t; gap = 0; hits++; } else if (last !== null && ++gap > 3) break; else if (last === null && Math.abs(t - t0) > 6) break; } return { last, edge: false, hits }; };
      const lo = run(1, -1), hi = run(len0 - 1, 1);
      if (lo.last === null || hi.last === null) continue;
      const len = hi.last - lo.last;
      // 真的卡片：兩端都要明顯伸出商品外（各至少 6%），而且露出來的那段幾乎連續
      const outL = 1 - lo.last, outR = hi.last - (len0 - 1), cont = (lo.hits + hi.hits) / Math.max(1, outL + outR);
      if (outL < len0 * 0.06 || outR < len0 * 0.06 || cont < 0.8) continue;
      if (len > len0 * 1.12 && (!best || len > best.len))
        best = { len, side: len0, off, other: s2 % 2 ? r.w : r.h, edge: lo.edge || hi.edge,
                 x0: ax + ux * lo.last, y0: ay + uy * lo.last, x1: ax + ux * hi.last, y1: ay + uy * hi.last };
    }
  }
  if (!best) return { error: '畫面裡沒有卡片，沒辦法知道實際大小。從上面拍：卡片平放在商品旁邊；從側面拍：卡片墊在商品底下、兩端露出來' };
  if (best.edge) return { error: '卡片兩端要完整入鏡，鏡頭拿遠一點', card: best };
  const f = 26 / 43.267 * Math.hypot(W, H), Z = f * refMM / best.len, k = refMM / best.len * (1 + DEPTH_MM / Z);
  // 商品就坐在卡片上：高 = 卡片那條線到商品另一側的距離（白色商品和卡片黏在一起時也不會算多）
  const par = best.side, perp = Math.abs(par - r.w) < Math.abs(par - r.h) ? r.h : r.w;
  return { L: par * k, H: Math.max(1, perp + best.off) * k, card: best, Z };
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

// ---- 俯視：卡片平放（在商品旁邊或底下都可以，四個角要露出來）----
function flatCard(img, productMask) {
  const { width: W, height: H, data: d } = img, N = W * H;
  // 背景色：畫面邊緣一圈的中位數
  const rs = [], gs = [], bs = [];
  for (let x = 0; x < W; x += 2) for (const y of [2, H - 3]) { const i = (y * W + x) * 4; rs.push(d[i]); gs.push(d[i + 1]); bs.push(d[i + 2]); }
  for (let y = 0; y < H; y += 2) for (const x of [2, W - 3]) { const i = (y * W + x) * 4; rs.push(d[i]); gs.push(d[i + 1]); bs.push(d[i + 2]); }
  const med = a => a.sort((p, q) => p - q)[a.length >> 1], bg = [med(rs), med(gs), med(bs)];
  const pd = dilate(productMask, W, H, 3), fg = new Uint8Array(N);
  for (let i = 0; i < N; i++) if (!pd[i] && Math.hypot(d[i * 4] - bg[0], d[i * 4 + 1] - bg[1], d[i * 4 + 2] - bg[2]) > 45) fg[i] = 1;
  const clean = dilate(erode(fg, W, H, 1), W, H, 1);
  // 連通區塊
  const lab = new Int32Array(N); let best = null, id = 0;
  for (let i = 0; i < N; i++) {
    if (!clean[i] || lab[i]) continue;
    id++; const st = [i], pts = []; lab[i] = id; let area = 0;
    while (st.length) { const p = st.pop(), x = p % W, y = (p - x) / W; area++; let edge = false;
      for (const q of [x > 0 ? p - 1 : -1, x < W - 1 ? p + 1 : -1, p - W, p + W]) { if (q < 0 || q >= N || !clean[q]) { edge = true; continue; } if (!lab[q]) { lab[q] = id; st.push(q); } }
      if (edge) pts.push([x + .5, y + .5]); }
    if (area < N * 0.004 || pts.length < 12) continue;
    const h = hull(pts), r = minRect(h), rectA = r.w * r.h, hullA = polyArea(h);
    const asp = Math.max(r.w, r.h) / Math.max(1, Math.min(r.w, r.h));
    if (hullA / rectA < 0.88 || asp < 1.4 || asp > 1.8 || area < rectA * 0.3) continue;
    // 卡片的四個角要在畫面裡
    if (r.corners.some(([x, y]) => x < 2 || y < 2 || x > W - 3 || y > H - 3)) continue;
    const score = Math.abs(asp - 1.585);
    if (!best || score < best.score) best = { score, r, long: Math.max(r.w, r.h) };
  }
  return best;
}
// 沿著商品邊緣的輪廓（從中心往 72 個方向找最外圈的邊），畫出來會貼著商品形狀
function contour(m, W, H, b) {
  let sx = 0, sy = 0, n = 0;
  for (let y = b.y0; y <= b.y1; y += 2) for (let x = b.x0; x <= b.x1; x += 2) if (m[y * W + x]) { sx += x; sy += y; n++; }
  if (!n) return null;
  const cx = sx / n, cy = sy / n, R = Math.hypot(b.x1 - b.x0, b.y1 - b.y0), out = [];
  for (let k = 0; k < 72; k++) {
    const a = k / 72 * Math.PI * 2, dx = Math.cos(a), dy = Math.sin(a); let last = 0;
    for (let r = 0; r < R; r += 0.7) { const x = Math.round(cx + dx * r), y = Math.round(cy + dy * r); if (x < 0 || y < 0 || x >= W || y >= H) break; if (m[y * W + x]) last = r; }
    out.push([cx + dx * (last + .5), cy + dy * (last + .5)]);
  }
  // 平滑一下
  return out.map((p, i) => { const a = out[(i + 71) % 72], c = out[(i + 1) % 72]; return [(a[0] + 2 * p[0] + c[0]) / 4, (a[1] + 2 * p[1] + c[1]) / 4]; });
}
function polyArea(p) { let a = 0; for (let i = 0; i < p.length; i++) { const q = p[(i + 1) % p.length]; a += p[i][0] * q[1] - q[0] * p[i][1]; } return Math.abs(a) / 2; }

// 自動判斷：看得到平放的卡片 → 俯視量長寬；看得到卡片側邊那條線 → 側面量長高
function analyze(img, refMM, tr) {
  const sp = findSeed(img, tr); if (!sp) return { error: '跟丟了：點一下畫面上的商品', lost: true };
  const g = grow(img, sp), e = check(g); if (e) return { error: e, lost: !!tr };
  const { W, H } = g, m = open(g.mask, W, H, 5), b = bbox(m, W, H);
  if (b.a < 50) return { error: '把商品放進畫面' };
  if (b.x0 <= 1 || b.x1 >= W - 2 || b.y0 <= 1 || b.y1 >= H - 2) return { error: '商品要整個在畫面裡，鏡頭拿遠一點' };
  const pts = [];
  for (let y = b.y0; y <= b.y1; y++) for (let x = b.x0; x <= b.x1; x++) { const i = y * W + x; if (m[i] && (!m[i - 1] || !m[i + 1] || !m[i - W] || !m[i + W])) pts.push([x + .5, y + .5]); }
  const hl = hull(pts), pr = minRect(hl), C = pr.corners;
  const tk = { x: C.reduce((a, p) => a + p[0], 0) / 4, y: C.reduce((a, p) => a + p[1], 0) / 4, c: g.seed };
  const sharp = sharpness(img, b), f = 26 / 43.267 * Math.hypot(W, H);
  const outline = contour(m, W, H, b);
  const card = flatCard(img, m);
  if (card) {
    const k = refMM / card.long, Z = f * refMM / card.long;
    return { mode: 'top', L: Math.max(pr.w, pr.h) * k, W: Math.min(pr.w, pr.h) * k, Z, poly: C, outline, cardPoly: card.r.corners, track: tk, sharp };
  }
  const sd = sideCard(img, m, b, pr, tk, refMM, W, H);
  if (sd.error) return Object.assign(sd, { poly: C, outline, track: tk });
  return Object.assign(sd, { mode: 'side', poly: C, outline, track: tk, sharp });
}

const api = { analyze, side, top, sheet, grow };
if (typeof module !== 'undefined' && module.exports) module.exports = api; else root.LiveMeasure = api;
})(typeof self !== 'undefined' ? self : this);
