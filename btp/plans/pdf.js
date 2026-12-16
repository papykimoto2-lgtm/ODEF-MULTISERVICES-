// PDF vectoriel : pdf.js (chargé à la demande depuis vendor/pdfjs/) → tracés groupés par style de trait.
// Unités : points PDF (1 pt = 25,4/72 mm sur le papier) ; l'échelle du plan est saisie par l'utilisateur.

export const PT_M = 25.4 / 72 / 1000; // mètre papier par point

let lib = null;
async function load() {
  if (lib) return lib;
  if (!globalThis.pdfjsLib) await new Promise((ok, ko) => { const s = document.createElement('script'); s.src = new URL('../../vendor/pdfjs/pdf.min.js', import.meta.url).href; s.onload = ok; s.onerror = () => ko(new Error('pdf.js introuvable')); document.head.append(s); });
  lib = globalThis.pdfjsLib;
  lib.GlobalWorkerOptions.workerSrc = new URL('../../vendor/pdfjs/pdf.worker.min.js', import.meta.url).href;
  return lib;
}

export async function parsePdf(buf, pageNo = 1) {
  const L = await load();
  const doc = await L.getDocument({ data: new Uint8Array(buf), isEvalSupported: false, disableFontFace: true }).promise;
  const n = doc.numPages, page = await doc.getPage(Math.min(Math.max(1, pageNo), n));
  const ops = await page.getOperatorList(), vp = page.getViewport({ scale: 1 });
  const res = vectorParse(ops, L.OPS);
  return { ...res, pages: n, page: page.pageNumber, widthPt: vp.width, heightPt: vp.height };
}

// Reprend la lecture des opérateurs de tracé (pdf.js 3.x : constructPath = [ops, coords]).
export function vectorParse(opList, OPS) {
  const geo = [], layers = {}, IDENT = [1, 0, 0, 1, 0, 0];
  const mul = (a, b) => [a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3], a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5]];
  const ap = (m, x, y) => ({ x: m[0] * x + m[2] * y + m[4], y: m[1] * x + m[3] * y + m[5] });
  const cubic = (p0, p1, p2, p3, n) => { const o = []; for (let i = 1; i <= n; i++) { const t = i / n, u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t; o.push({ x: a * p0.x + b * p1.x + c * p2.x + d * p3.x, y: a * p0.y + b * p1.y + c * p2.y + d * p3.y }); } return o; };
  let gs = { ctm: IDENT, lw: 1, key: '0,0,0' }; const stack = [];
  const sub = (m, ops, co) => {
    const out = []; let cur = null, k = 0, cx = 0, cy = 0, sx = 0, sy = 0; const P = (x, y) => ap(m, x, y);
    for (const op of ops) {
      if (op === OPS.moveTo) { if (cur && cur.pts.length > 1) out.push(cur); cx = co[k++]; cy = co[k++]; sx = cx; sy = cy; cur = { pts: [P(cx, cy)], closed: false }; }
      else if (op === OPS.lineTo) { cx = co[k++]; cy = co[k++]; (cur ||= { pts: [P(cx, cy)], closed: false }).pts.push(P(cx, cy)); }
      else if (op === OPS.curveTo) { const x1 = co[k++], y1 = co[k++], x2 = co[k++], y2 = co[k++], x3 = co[k++], y3 = co[k++]; cur ||= { pts: [P(cx, cy)], closed: false }; cur.pts.push(...cubic(P(cx, cy), P(x1, y1), P(x2, y2), P(x3, y3), 8)); cx = x3; cy = y3; }
      else if (op === OPS.rectangle) { if (cur && cur.pts.length > 1) out.push(cur); const x = co[k++], y = co[k++], w = co[k++], h = co[k++]; out.push({ pts: [P(x, y), P(x + w, y), P(x + w, y + h), P(x, y + h)], closed: true }); cur = null; cx = x; cy = y; sx = x; sy = y; }
      else if (op === OPS.closePath) { if (cur) { cur.pts.push(P(sx, sy)); cur.closed = true; out.push(cur); cur = null; } cx = sx; cy = sy; }
    }
    if (cur && cur.pts.length > 1) out.push(cur);
    return out;
  };
  const STROKE = [OPS.stroke, OPS.closeStroke, OPS.fillStroke, OPS.eoFillStroke, OPS.closeFillStroke, OPS.closeEOFillStroke];
  const { fnArray: F, argsArray: A } = opList;
  for (let i = 0; i < F.length; i++) {
    const fn = F[i], a = A[i];
    if (fn === OPS.save) { stack.push(gs); gs = { ...gs }; } else if (fn === OPS.restore) gs = stack.pop() || gs;
    else if (fn === OPS.transform) gs.ctm = mul(a, gs.ctm); else if (fn === OPS.setLineWidth) gs.lw = a[0];
    else if (fn === OPS.setStrokeRGBColor) gs.key = `${Math.round(a[0])},${Math.round(a[1])},${Math.round(a[2])}`;
    else if (fn === OPS.setStrokeGray) { const v = Math.round((a[0] || 0) * 255); gs.key = `${v},${v},${v}`; }
    else if (fn === OPS.constructPath) {
      const subs = sub(gs.ctm, a[0], a[1]); let paint = null;
      for (let j = i + 1; j < F.length; j++) { const f2 = F[j]; if (f2 === OPS.constructPath || f2 === OPS.save || f2 === OPS.restore || f2 === OPS.endPath) break; if (STROKE.includes(f2)) { paint = 'Trait'; break; } if (f2 === OPS.fill || f2 === OPS.eoFill) { paint = 'Remplissage'; break; } }
      if (!paint) continue;
      const layer = `${paint} ${Math.round((gs.lw || 1) * 4) / 4}pt · ${gs.key}`;
      for (const s of subs) { if (s.pts.length < 2) continue; layers[layer] = (layers[layer] || 0) + 1; geo.push(s.pts.length === 2 && !s.closed ? { t: 'line', layer, pts: s.pts } : { t: 'poly', layer, pts: s.pts, closed: s.closed }); }
    }
  }
  return { entities: geo, blocks: {}, layers };
}
