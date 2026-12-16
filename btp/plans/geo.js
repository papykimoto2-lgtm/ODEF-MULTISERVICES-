// Géométrie de plan : aplatissement des blocs, mesures par calque. Aucune dépendance, aucun DOM (testable sous Node).
// Entité normalisée : { t: 'line'|'poly'|'circle'|'arc'|'hatch'|'insert', layer, pts?, bulges?, closed?, c?, r?, a0?, a1? (radians), loops?, name?, x?, y?, sx?, sy?, rot? }

export const UNITS = [['0.001', 'millimètre (mm)'], ['0.01', 'centimètre (cm)'], ['1', 'mètre (m)'], ['0.0254', 'pouce (in)'], ['0.3048', 'pied (ft)']];
// Codes $INSUNITS d'AutoCAD → facteur vers le mètre
export const INSUNITS = { 1: 0.0254, 2: 0.3048, 4: 0.001, 5: 0.01, 6: 1, 7: 1000, 10: 0.9144, 14: 0.1, 15: 10, 16: 100 };
const EPS = 1e-9;

export function polyLength(pts, closed, bulges) {
  let L = 0; const n = pts.length;
  const end = closed ? n : n - 1;
  for (let i = 0; i < end; i++) {
    const a = pts[i], b = pts[(i + 1) % n], chord = Math.hypot(b.x - a.x, b.y - a.y), bu = bulges?.[i] || 0;
    if (bu) { const th = 4 * Math.atan(Math.abs(bu)), r = chord / (2 * Math.sin(th / 2)); L += r * th; } else L += chord;
  }
  return L;
}
export function polyArea(pts, bulges) {
  const n = pts.length; if (n < 2 || (n === 2 && !bulges?.some(Boolean))) return 0;
  let s = 0;
  for (let i = 0; i < n; i++) {
    const a = pts[i], b = pts[(i + 1) % n]; s += a.x * b.y - b.x * a.y;
    const bu = bulges?.[i] || 0;
    if (bu) { const chord = Math.hypot(b.x - a.x, b.y - a.y), th = 4 * Math.atan(Math.abs(bu)), r = chord / (2 * Math.sin(th / 2)), seg = (r * r / 2) * (th - Math.sin(th)); s += 2 * Math.sign(bu) * seg; }
  }
  return Math.abs(s) / 2;
}
const isClosed = (e) => e.closed || (e.pts.length > 3 && Math.hypot(e.pts[0].x - e.pts.at(-1).x, e.pts[0].y - e.pts.at(-1).y) < EPS * 1e3);

// Aplatit les blocs (INSERT imbriqués, profondeur 8, anti-cycle). Les entités du calque « 0 » d'un bloc prennent le calque de l'INSERT.
export function flatten(parsed, { max = 1_000_000 } = {}) {
  const ents = [], inserts = []; let skipped = 0;
  const blocks = parsed.blocks || {};
  const emit = (e, tr) => {
    if (ents.length >= max) { skipped++; return; }
    if (!tr) { ents.push(e); return; }
    const c = Math.cos(tr.rot), s = Math.sin(tr.rot), T = (p) => ({ x: tr.x + p.x * tr.sx * c - p.y * tr.sy * s, y: tr.y + p.x * tr.sx * s + p.y * tr.sy * c });
    const k = Math.abs(tr.sx);
    const o = { ...e, layer: e.layer === '0' ? tr.layer : e.layer };
    if (e.pts) o.pts = e.pts.map(T);
    if (e.c) o.c = T(e.c);
    if (e.r) o.r = e.r * k;
    if (e.a0 != null) { o.a0 = e.a0 + tr.rot; o.a1 = e.a1 + tr.rot; }
    if (e.loops) o.loops = e.loops.map((l) => l.map(T));
    ents.push(o);
  };
  const walk = (list, tr, depth, chain) => {
    for (const e of list) {
      if (e.t !== 'insert') { emit(e, tr); continue; }
      const layer = e.layer === '0' && tr ? tr.layer : e.layer;
      let pos = { x: e.x || 0, y: e.y || 0 };
      if (tr) { const c = Math.cos(tr.rot), s = Math.sin(tr.rot); pos = { x: tr.x + pos.x * tr.sx * c - pos.y * tr.sy * s, y: tr.y + pos.x * tr.sx * s + pos.y * tr.sy * c }; }
      inserts.push({ name: e.name, layer, x: pos.x, y: pos.y });
      const content = blocks[e.name];
      if (!content || depth >= 8 || chain.includes(e.name)) { if (content) skipped++; continue; }
      const t2 = { x: pos.x, y: pos.y, sx: (e.sx ?? 1) * (tr?.sx ?? 1), sy: (e.sy ?? 1) * (tr?.sy ?? 1), rot: (e.rot || 0) + (tr?.rot || 0), layer };
      walk(content, t2, depth + 1, [...chain, e.name]);
    }
  };
  walk(parsed.entities, null, 0, []);
  return { ents, inserts, skipped };
}

// Mesures par calque, en unités du dessin (conversion en mètres : voir toMetres).
export function measure(ents, inserts) {
  const L = new Map();
  const get = (n) => L.get(n) || L.set(n, { layer: n, nLine: 0, nPoly: 0, nCircle: 0, nArc: 0, nHatch: 0, nInsert: 0, length: 0, area: 0, circles: 0, byBlock: {} }).get(n);
  for (const e of ents) {
    const s = get(e.layer);
    if (e.t === 'line') { s.nLine++; s.length += Math.hypot(e.pts[1].x - e.pts[0].x, e.pts[1].y - e.pts[0].y); }
    else if (e.t === 'poly') { s.nPoly++; const cl = isClosed(e); s.length += polyLength(e.pts, cl, e.bulges); if (cl) s.area += polyArea(e.pts, e.bulges); }
    else if (e.t === 'circle') { s.nCircle++; s.circles++; s.length += 2 * Math.PI * e.r; s.area += Math.PI * e.r * e.r; }
    else if (e.t === 'arc') { s.nArc++; let d = e.a1 - e.a0; if (d <= 0) d += 2 * Math.PI; s.length += e.r * d; }
    else if (e.t === 'hatch') { s.nHatch++; const a = (e.loops || []).map((l) => polyArea(l)).sort((x, y) => y - x); if (a.length) s.area += a[0] - a.slice(1).reduce((t, v) => t + v, 0); }
  }
  for (const i of inserts) { const s = get(i.layer); s.nInsert++; s.byBlock[i.name] = (s.byBlock[i.name] || 0) + 1; }
  return [...L.values()].sort((a, b) => b.length - a.length || a.layer.localeCompare(b.layer));
}

export function bbox(ents) {
  let x1 = Infinity, y1 = Infinity, x2 = -Infinity, y2 = -Infinity;
  const acc = (p) => { if (p.x < x1) x1 = p.x; if (p.x > x2) x2 = p.x; if (p.y < y1) y1 = p.y; if (p.y > y2) y2 = p.y; };
  for (const e of ents) {
    e.pts?.forEach(acc);
    if (e.c) { acc({ x: e.c.x - e.r, y: e.c.y - e.r }); acc({ x: e.c.x + e.r, y: e.c.y + e.r }); }
    e.loops?.forEach((l) => l.forEach(acc));
  }
  return isFinite(x1) ? { x1, y1, x2, y2 } : null;
}

// Unité probable quand le fichier n'en déclare pas (ordre de grandeur de l'emprise)
export const guessFactor = (bb) => { if (!bb) return 1; const span = Math.max(bb.x2 - bb.x1, bb.y2 - bb.y1); return span > 2000 ? 0.001 : span > 200 ? 0.01 : 1; };
