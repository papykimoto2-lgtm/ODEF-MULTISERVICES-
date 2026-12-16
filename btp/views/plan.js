import { el, num, fmt, select, toast } from '../../js/ui.js';
import { decodeText, parseDxf } from '../plans/dxf.js';
import { flatten, measure, bbox, guessFactor, UNITS } from '../plans/geo.js';
import { POSTES, layerPoste, blockPoste, pdfLayerPoste, quantity } from '../plans/postes.js';

const NS = 'http://www.w3.org/2000/svg';
const PALETTE = ['#0f3d5e', '#2a9d8f', '#e76f51', '#8a5cf6', '#b08900', '#d6336c', '#1c7ed6', '#5c940d', '#868e96'];
const MAX_MB = { dxf: 40, dwg: 40, pdf: 60 };
const KEY = 'odef.plan.prix';
const mem = () => { try { return JSON.parse(localStorage.getItem(KEY) || '{}'); } catch { return {}; } };
const remember = (poste, pu) => { try { const m = mem(); m[poste] = pu; localStorage.setItem(KEY, JSON.stringify(m)); } catch { /* stockage indisponible */ } };
const svg = (tag, a = {}) => { const n = document.createElementNS(NS, tag); for (const [k, v] of Object.entries(a)) n.setAttribute(k, v); return n; };
const f3 = (n) => (Math.round(num(n) * 1000) / 1000).toLocaleString('fr-FR');

// Panneau « Devis depuis un plan » : DXF, DWG ou PDF vectoriel → métré par calque → lignes de devis. Tout est lu dans le navigateur.
export function planPanel({ sb }, { onApply }) {
  const status = el('p', { className: 'muted' }), out = el('div');
  let S = null, lib = [];
  const file = el('input', { type: 'file', accept: '.dxf,.dwg,.pdf,application/pdf', ariaLabel: 'Plan (DXF, DWG ou PDF)' });
  const loadLib = async () => {
    const [i, c] = await Promise.all([sb.from('btp_lib_items').select('id,code,designation,unit').eq('validated', true).order('code').limit(500), sb.from('btp_lib_components').select('item_id,coef,unit_cost').limit(10000)]);
    const cost = (id) => (c.data || []).filter((x) => x.item_id === id).reduce((a, x) => a + num(x.coef) * num(x.unit_cost), 0);
    lib = (i.data || []).map((x) => ({ ...x, cost: cost(x.id) }));
  };
  file.onchange = async () => {
    const f = file.files[0]; out.replaceChildren(); S = null; if (!f) return;
    const ext = (f.name.split('.').pop() || '').toLowerCase();
    if (!MAX_MB[ext]) return void (status.textContent = 'Format non pris en charge : DXF, DWG ou PDF.');
    if (f.size > MAX_MB[ext] * 1048576) return void (status.textContent = `Fichier trop volumineux (max ${MAX_MB[ext]} Mo).`);
    status.textContent = 'Lecture du plan…';
    try {
      const buf = await f.arrayBuffer(); let parsed;
      if (ext === 'dxf') parsed = parseDxf(decodeText(buf));
      else if (ext === 'dwg') parsed = await (await import('../plans/dwg.js')).parseDwg(buf);
      else parsed = await (await import('../plans/pdf.js')).parsePdf(buf, 1);
      await loadLib();
      S = { ext, name: f.name, buf, parsed, H: 2.8, scale: 100, rows: new Map(), blocks: new Map(), hi: null };
      analyse(); status.textContent = '';
    } catch (e) { status.textContent = 'Lecture impossible : ' + (e?.message || e) + (ext === 'dwg' ? ' — exporter le plan en DXF depuis la CAO est une alternative.' : ''); }
  };

  function analyse() {
    const { ents, inserts, skipped } = flatten(S.parsed); S.ents = ents; S.inserts = inserts; S.skipped = skipped; S.bb = bbox(ents);
    if (!ents.length && !inserts.length) return void (status.textContent = S.ext === 'pdf' ? 'Aucun tracé vectoriel : PDF issu d\'un scan ? Importer un PDF vectoriel, un DXF ou un DWG.' : 'Aucune entité exploitable dans ce plan.');
    S.stats = measure(ents, inserts);
    S.auto = S.ext === 'pdf' ? null : S.parsed.insunitsFactor || null; S.factorDeclared = !!S.auto;
    S.unit = S.ext === 'pdf' ? null : String(S.auto || guessFactor(S.bb));
    const m = mem();
    const pdfAll = S.parsed.layers || {};
    for (const s of S.stats) S.rows.set(s.layer, { poste: S.ext === 'pdf' ? pdfLayerPoste(s.layer, pdfAll) : layerPoste(s.layer), pu: 0, lib: '', manual: false, q: 0 });
    const names = [...new Set(S.inserts.map((i) => i.name))];
    for (const n of names) S.blocks.set(n, { poste: blockPoste(n), pu: 0, lib: '' });
    for (const r of [...S.rows.values(), ...S.blocks.values()]) r.pu = num(m[r.poste]) || 0;
    draw();
  }
  const factor = () => (S.ext === 'pdf' ? (25.4 / 72 / 1000) * num(S.scale || 1) : num(S.unit));
  const skipFor = (layer) => [...S.blocks.entries()].filter(([, b]) => b.poste !== 'ignorer').reduce((a, [n]) => a + (S.stats.find((s) => s.layer === layer)?.byBlock[n] || 0), 0);
  const qtyOf = (layer) => { const r = S.rows.get(layer), s = S.stats.find((x) => x.layer === layer); return quantity(r.poste, s, factor(), num(S.H) || 2.8, skipFor(layer)); };
  const unitCost = (id) => lib.find((x) => x.id === id)?.cost || 0;

  function preview() {
    const bb = S.bb; if (!bb) return el('span');
    const w = bb.x2 - bb.x1 || 1, h = bb.y2 - bb.y1 || 1, pad = Math.max(w, h) * 0.02;
    const root = svg('svg', { viewBox: `${bb.x1 - pad} ${-bb.y2 - pad} ${w + 2 * pad} ${h + 2 * pad}`, role: 'img', 'aria-label': 'Aperçu du plan', class: 'planview', preserveAspectRatio: 'xMidYMid meet' });
    const d = new Map(); let budget = 80000; const P = (p) => `${+p.x.toFixed(2)} ${+(-p.y).toFixed(2)}`;
    const add = (l, s) => d.set(l, (d.get(l) || '') + s);
    for (const e of S.ents) {
      if (budget <= 0) break;
      if (e.t === 'line') { add(e.layer, `M${P(e.pts[0])}L${P(e.pts[1])}`); budget -= 2; }
      else if (e.t === 'poly') { add(e.layer, 'M' + e.pts.map(P).join('L') + (e.closed ? 'Z' : '')); budget -= e.pts.length; }
      else if (e.t === 'circle') { let s = ''; for (let i = 0; i <= 16; i++) { const a = (i / 16) * 2 * Math.PI; s += (i ? 'L' : 'M') + P({ x: e.c.x + e.r * Math.cos(a), y: e.c.y + e.r * Math.sin(a) }); } add(e.layer, s); budget -= 17; }
      else if (e.t === 'arc') { let a1 = e.a1; if (a1 <= e.a0) a1 += 2 * Math.PI; let s = ''; for (let i = 0; i <= 12; i++) { const a = e.a0 + ((a1 - e.a0) * i) / 12; s += (i ? 'L' : 'M') + P({ x: e.c.x + e.r * Math.cos(a), y: e.c.y + e.r * Math.sin(a) }); } add(e.layer, s); budget -= 13; }
    }
    [...d.keys()].forEach((l, i) => root.append(svg('path', { d: d.get(l), fill: 'none', stroke: l === S.hi ? '#e03131' : PALETTE[i % PALETTE.length], 'stroke-width': l === S.hi ? 3 : 1, 'vector-effect': 'non-scaling-stroke', 'data-layer': l, opacity: S.hi && l !== S.hi ? 0.35 : 1 })));
    return root;
  }

  function lineOf(poste, q, pu, libId, label) {
    const P = POSTES[poste], it = lib.find((x) => x.id === libId);
    return { designation: (it ? `${it.code} · ${it.designation}` : `${P.designation} — ${label}`).slice(0, 300), unit: it?.unit || P.unit, qty: q, unit_cost: Math.round((it ? it.cost : pu) * 100) / 100 };
  }

  function draw() {
    const f = factor(), bb = S.bb, sizeTxt = bb ? `${f3((bb.x2 - bb.x1) * f)} m × ${f3((bb.y2 - bb.y1) * f)} m` : '—';
    const unitSel = S.ext === 'pdf' ? null : Object.assign(select(UNITS.some((u) => u[0] === S.unit) ? UNITS : [...UNITS, [S.unit, 'facteur ' + S.unit + ' m']], S.unit), { ariaLabel: 'Unité du dessin' });
    const scale = S.ext === 'pdf' ? el('input', { type: 'number', min: 1, step: 1, value: S.scale, ariaLabel: 'Échelle (dénominateur)' }) : null;
    const hIn = el('input', { type: 'number', min: 0.5, max: 20, step: 0.05, value: S.H, ariaLabel: 'Hauteur sous plafond (m)' });
    const rerender = () => { S.H = num(hIn.value) || 2.8; if (unitSel) S.unit = unitSel.value; if (scale) S.scale = num(scale.value) || 100; for (const r of S.rows.values()) if (!r.manual) r.q = null; refresh(); };
    [unitSel, scale, hIn].forEach((n) => n && (n.onchange = rerender));
    const tbody = el('tbody'), btbody = el('tbody'), tot = el('b'), count = el('span', { className: 'muted' });
    const pu = (r, key) => { const i = el('input', { type: 'number', min: 0, step: 'any', value: r.pu || '', placeholder: 'Débours unit.', ariaLabel: 'Débours unitaire', disabled: !!r.lib }); i.oninput = () => { r.pu = num(i.value); remember(r.poste, r.pu); sum(); }; return i; };
    const libSel = (r, rerow) => { if (!lib.length) return el('span'); const s = select([['', '— prix saisi —'], ...lib.map((x) => [x.id, `${x.code} · ${fmt(x.cost)}/${x.unit}`])], r.lib); s.ariaLabel = 'Ouvrage de la bibliothèque'; s.onchange = () => { r.lib = s.value; rerow(); sum(); }; return s; };
    const posteSel = (r, after) => { const s = select(Object.entries(POSTES).map(([k, v]) => [k, v.label]), r.poste); s.ariaLabel = 'Poste'; s.onchange = () => { r.poste = s.value; const m = mem(); r.pu = num(m[r.poste]) || 0; r.manual = false; after(); }; return s; };
    const sum = () => {
      let t = 0, n = 0;
      for (const [l, r] of S.rows) { if (r.poste === 'ignorer') continue; const q = r.manual ? r.q : qtyOf(l); if (q > 0) { t += q * (r.lib ? unitCost(r.lib) : r.pu); n++; } }
      for (const [name, b] of S.blocks) { if (b.poste === 'ignorer') continue; const q = S.inserts.filter((i) => i.name === name).length; t += q * (b.lib ? unitCost(b.lib) : b.pu); n++; }
      tot.textContent = fmt(t); count.textContent = `${n} ligne(s) · débours sec estimé`; return n;
    };
    const refresh = () => {
      tbody.replaceChildren(...S.stats.map((s) => {
        const r = S.rows.get(s.layer); const qty = el('input', { type: 'number', min: 0, step: 'any', ariaLabel: 'Quantité', value: f3(r.manual ? r.q : qtyOf(s.layer)).replace(/\s/g, '').replace(',', '.') });
        const puCell = el('td', {}, pu(r)), rerow = () => { puCell.replaceChildren(pu(r)); if (r.lib) puCell.firstChild.value = String(unitCost(r.lib)); };
        qty.oninput = () => { r.manual = true; r.q = num(qty.value); sum(); };
        const poste = posteSel(r, () => { r.q = null; refresh(); });
        const tr = el('tr', { className: s.layer === S.hi ? 'open' : '' }, el('td', {}, el('button', { type: 'button', className: 'ghost sm', textContent: '👁', ariaLabel: 'Surligner ' + s.layer, onclick: () => { S.hi = S.hi === s.layer ? null : s.layer; box.replaceChildren(preview()); refresh(); } })),
          el('td', { textContent: s.layer }), el('td', { className: 'r', textContent: f3(s.length * f) }), el('td', { className: 'r', textContent: f3(s.area * f * f) }), el('td', { className: 'r', textContent: String(s.nInsert + s.circles) }),
          el('td', {}, poste), el('td', {}, qty), el('td', {}, libSel(r, rerow)), puCell);
        return tr;
      }));
      btbody.replaceChildren(...[...S.blocks.entries()].map(([name, b]) => { const n = S.inserts.filter((i) => i.name === name).length; const puCell = el('td', {}, pu(b)); const rerow = () => { puCell.replaceChildren(pu(b)); if (b.lib) puCell.firstChild.value = String(unitCost(b.lib)); };
        return el('tr', {}, el('td', { textContent: name }), el('td', { className: 'r', textContent: String(n) }), el('td', {}, posteSel(b, () => { refresh(); })), el('td', {}, libSel(b, rerow)), puCell); }));
      sum();
    };
    const box = el('div', { className: 'planbox' }, preview());
    const gen = el('button', { type: 'button', textContent: 'Ajouter les lignes au devis', onclick: () => {
      const lines = [];
      for (const [l, r] of S.rows) { if (r.poste === 'ignorer') continue; const q = r.manual ? r.q : qtyOf(l); if (q > 0) lines.push(lineOf(r.poste, q, r.pu, r.lib, l)); }
      for (const [name, b] of S.blocks) { if (b.poste === 'ignorer') continue; const q = S.inserts.filter((i) => i.name === name).length; if (q > 0) lines.push(lineOf(b.poste, q, b.pu, b.lib, name)); }
      if (!lines.length) return toast('Aucune ligne : choisir un poste pour au moins un calque ou un bloc', true);
      if (lines.some((x) => !x.unit_cost) && !confirm(`${lines.filter((x) => !x.unit_cost).length} ligne(s) sans prix (débours à 0). Ajouter quand même ?`)) return;
      onApply(lines, `Métré généré depuis le plan « ${S.name} » (${S.ext.toUpperCase()}, ${S.ext === 'pdf' ? 'échelle 1/' + S.scale : 'unité ' + (UNITS.find((u) => u[0] === S.unit)?.[1] || S.unit)}, hauteur ${S.H} m). À contrôler avant envoi.`);
      toast(`${lines.length} ligne(s) ajoutée(s) au devis`);
    } });
    const warn = [];
    if (S.ext !== 'pdf' && !S.factorDeclared) warn.push('Unité non déclarée par le fichier : déduite de l\'emprise. Vérifier avec les dimensions ci-dessus.');
    if (S.ext === 'pdf') warn.push('PDF : les tracés sont groupés par épaisseur de trait. Saisir l\'échelle réelle du plan et vérifier l\'emprise.');
    if (S.skipped) warn.push(`${S.skipped} élément(s) ignoré(s) (limite de taille ou blocs circulaires).`);
    out.replaceChildren(
      el('div', { className: 'inline wrap' }, unitSel && el('label', {}, 'Unité du dessin ', unitSel), scale && el('label', {}, 'Échelle 1/ ', scale), el('label', {}, 'Hauteur sous plafond (m) ', hIn), el('b', { textContent: `Emprise : ${sizeTxt}` })),
      ...warn.map((w) => el('p', { className: 'bad', textContent: '⚠ ' + w })),
      box,
      el('div', { className: 'table-wrap tall' }, el('table', {}, el('thead', {}, el('tr', {}, ...['', 'Calque', 'Long. (m)', 'Surf. (m²)', 'Nb', 'Poste', 'Quantité', 'Bibliothèque', 'Débours unit.'].map((h) => el('th', { textContent: h })))), tbody)),
      S.blocks.size ? el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Bloc', 'Nb', 'Poste', 'Bibliothèque', 'Débours unit.'].map((h) => el('th', { textContent: h })))), btbody)) : null,
      el('div', { className: 'actions' }, gen, el('span', {}, 'Total ', tot, ' '), count),
      el('p', { className: 'muted', textContent: 'Prix : choisir un ouvrage validé de la bibliothèque, ou saisir le débours (mémorisé par poste). Mur en double trait : choisir « Murs en double trait » (longueur ÷ 2).' }));
    refresh();
  }

  return el('details', { className: 'panel noprint' }, el('summary', { textContent: '📐 Devis depuis un plan (DXF · DWG · PDF)' }),
    el('p', { className: 'muted', textContent: 'Le plan est lu dans votre navigateur et n\'est pas envoyé au serveur. Le métré est une aide : à contrôler.' }), file, status, out);
}
