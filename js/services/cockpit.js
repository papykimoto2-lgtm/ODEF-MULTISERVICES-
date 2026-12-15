import { el, num, fmt, field, toast, select, downloadCsv, tidy } from '../ui.js';
import { byCode } from '../modules.js';

const NS = 'http://www.w3.org/2000/svg';
const sv = (t, a = {}, ...k) => { const n = document.createElementNS(NS, t); Object.entries(a).forEach(([x, y]) => n.setAttribute(x, y)); k.forEach((c) => n.append(c)); return n; };
const iso = (d) => d.toISOString().slice(0, 10);
const periods = () => {
  const n = new Date(), y = n.getFullYear(), m = n.getMonth(), q = Math.floor(m / 3) * 3;
  const d = (a, b, c) => iso(new Date(Date.UTC(a, b, c)));
  return { mois: [d(y, m, 1), d(y, m + 1, 0), 'Ce mois'], trim: [d(y, q, 1), d(y, q + 3, 0), 'Ce trimestre'], annee: [d(y, 0, 1), d(y, 11, 31), 'Cette année'], prec: [d(y, m - 1, 1), d(y, m, 0), 'Mois précédent'] };
};
const icon = { alert: '🔴', warn: '🟠', info: '🔵' };

function trendChart(data) {
  const W = 520, H = 170, pad = 28, max = Math.max(1, ...data.flatMap((x) => [num(x.produits), num(x.charges)]));
  const bw = (W - pad) / data.length, svg = sv('svg', { viewBox: `0 0 ${W} ${H}`, role: 'img', 'aria-label': 'Produits et charges sur 6 mois', class: 'chart' });
  data.forEach((x, i) => {
    const h1 = (num(x.produits) / max) * (H - pad - 14), h2 = (num(x.charges) / max) * (H - pad - 14), x0 = pad + i * bw;
    const r1 = sv('rect', { x: x0 + 4, y: H - pad - h1, width: bw / 2 - 6, height: Math.max(h1, 1), fill: '#1f7a4d', rx: 2 }); r1.append(sv('title', {}, `Produits ${fmt(x.produits)}`));
    const r2 = sv('rect', { x: x0 + bw / 2, y: H - pad - h2, width: bw / 2 - 6, height: Math.max(h2, 1), fill: '#c0392b', rx: 2 }); r2.append(sv('title', {}, `Charges ${fmt(x.charges)}`));
    const t = sv('text', { x: x0 + bw / 2, y: H - 10, 'text-anchor': 'middle', 'font-size': 11, fill: '#555' }); t.textContent = x.month.slice(5) + '/' + x.month.slice(2, 4);
    svg.append(r1, r2, t);
  });
  svg.append(sv('line', { x1: pad, x2: W, y1: H - pad, y2: H - pad, stroke: '#ccd' }));
  return svg;
}

export async function mount(root, { sb }) {
  const P = periods(); let key = 'mois';
  const body = tidy(el('div')); const sel = select(Object.entries(P).map(([k, v]) => [k, v[2]]), key);
  root.replaceChildren(el('div', { className: 'bar-top' }, field('Période', sel), el('button', { className: 'ghost', textContent: 'Actualiser', onclick: load })), body);
  sel.onchange = () => { key = sel.value; load(); };

  async function load() {
    body.replaceChildren(el('p', { className: 'muted', textContent: 'Chargement…' }));
    const [from, to] = P[key];
    const { data: d, error } = await sb.rpc('dg_cockpit', { p_from: from, p_to: to });
    if (error) { body.replaceChildren(el('p', { className: 'err', textContent: error.message })); return; }
    const c = d.consolidated, tile = (l, v, cls = '', sub) => el('div', { className: 'kpi ' + cls }, el('small', { textContent: l }), el('b', { textContent: fmt(v) }), sub && el('small', { textContent: sub }));
    const margin = c.produits > 0 ? Math.round((c.resultat / c.produits) * 100) : null;
    body.replaceChildren(
      el('div', { className: 'kpis' },
        tile('Produits (hors interne)', c.produits), tile('Charges (hors interne)', c.charges),
        tile('Résultat', c.resultat, c.resultat < 0 ? 'neg' : '', margin === null ? '' : `marge ${margin} %`),
        tile('Trésorerie', d.cash, d.cash < 0 ? 'neg' : ''),
        tile('Créances clients', d.receivables.open, '', `dont échues ${fmt(d.receivables.overdue)}`),
        tile('Dettes fournisseurs', d.payables.open, '', `dont échues ${fmt(d.payables.overdue)}`),
        tile('Valeur du stock', d.stock.value), el('a', { className: 'kpi', href: '#/s/approvals' }, el('small', { textContent: 'Validations en attente' }), el('b', { textContent: String(d.approvals.pending) }), el('small', { textContent: `${d.approvals.older_48h} > 48 h` }))),
      d.immo?.available ? el('div', {}, el('h3', { textContent: '🏠 Immobilier (ImmoSuite)' }), el('div', { className: 'kpis' },
        tile('CA vendu (période)', num(d.immo.ca_vendu), `${num(d.immo.ventes_periode)} vente(s)`), tile('Encaissements', num(d.immo.encaissements)), tile('Stock de lots disponible', num(d.immo.stock_valeur), `${num(d.immo.lots_disponibles)} lot(s)`), tile('Loyer mensuel actif', num(d.immo.loyer_mensuel), `${num(d.immo.baux_actifs)} bail(aux)`)),
        el('p', { className: 'muted', textContent: 'Indicateurs ImmoSuite, hors consolidation comptable (voir docs).' })) : null,
      el('h3', { textContent: `Alertes (${d.alerts.length})` }),
      d.alerts.length ? el('div', { className: 'list' }, d.alerts.map((a) => el('a', { className: 'row', href: a.link },
        el('strong', { textContent: `${icon[a.level] || ''} ${a.text}` }), a.amount != null && el('small', { textContent: fmt(a.amount) })))) : el('p', { className: 'muted', textContent: '✔ Aucune alerte.' }),
      el('h3', { textContent: 'Résultat par pôle' }),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Pôle', 'Produits', 'Charges', 'Résultat', 'Interne vendu', 'Interne acheté'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, d.poles.map((p) => el('tr', {}, el('td', { textContent: byCode(p.pole)?.label || p.pole }), ...['produits', 'charges', 'resultat', 'interne_vendu', 'interne_achete'].map((k) => el('td', { className: 'r' + (k === 'resultat' && p[k] < 0 ? ' err' : ''), textContent: fmt(p[k]) }))))),
        el('tfoot', {}, el('tr', {}, el('th', { textContent: 'CONSOLIDÉ' }), el('th', { className: 'r', textContent: fmt(c.produits) }), el('th', { className: 'r', textContent: fmt(c.charges) }), el('th', { className: 'r', textContent: fmt(c.resultat) }),
          el('th', { className: 'r', colSpan: 2, textContent: `${fmt(c.interne_exclu)} exclus (aucun double comptage)` }))))),
      el('h3', { textContent: 'Tendance 6 mois' }), trendChart(d.trend), el('p', { className: 'muted' }, '🟩 Produits  🟥 Charges'),
      d.receivables.top.length ? el('div', {}, el('h3', { textContent: 'Plus grosses créances échues' }), el('div', { className: 'list' }, d.receivables.top.map((x) => el('div', { className: 'row lowrow' },
        el('strong', { textContent: `${x.number} · ${x.party}` }), el('small', { textContent: `${fmt(x.amount)} · ${x.days} j de retard (éch. ${x.due})` }))))) : null,
      d.btp.over_budget.length ? el('div', {}, el('h3', { textContent: 'Chantiers hors budget' }), el('div', { className: 'list' }, d.btp.over_budget.map((x) => el('div', { className: 'row lowrow' },
        el('strong', { textContent: `${x.code || ''} ${x.name}` }), el('small', { textContent: `Dépensé ${fmt(x.spent)} / budget ${fmt(x.budget)} (+${fmt(x.spent - x.budget)})` }))))) : null,
      d.stock.low.length ? el('div', {}, el('h3', { textContent: 'Stock sous seuil' }), el('div', { className: 'list' }, d.stock.low.map((x) => el('div', { className: 'row lowrow' },
        el('strong', { textContent: `${x.ref} · ${x.name}` }), el('small', { textContent: `${x.qty} en stock (seuil ${x.threshold})` }))))) : null,
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Pôle', 'Produits', 'Charges', 'Résultat'], ...d.poles.map((p) => [byCode(p.pole)?.label || p.pole, p.produits, p.charges, p.resultat]), ['CONSOLIDÉ', c.produits, c.charges, c.resultat]], `cockpit-${from}_${to}.csv`) }),
      el('p', { className: 'muted', textContent: `Période ${from} → ${to} · généré ${new Date(d.generated_at).toLocaleString('fr-FR')}` }));
  }
  load();
}
