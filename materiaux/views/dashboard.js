import { el, num, fmt } from '../../js/ui.js';
import { kpi, section, empty, bars } from '../../btp/views/common.js';

export async function render({ sb, role }) {
  const since = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
  const [pr, sa, od, cs] = await Promise.all([
    sb.from('mat_product_view').select('ref,name,unit,stock_qty,available,stock_value,low').eq('active', true).limit(1000),
    sb.from('mat_sale_summary').select('status,total,cost,created_at').gte('created_at', since).limit(2000),
    sb.from('mat_order_summary').select('status,total').in('status', ['commande', 'recu_partiel']).limit(500),
    sb.rpc('pole_caisses', { p_pole: 'materiaux' })
  ]);
  const bad = [pr, sa, od, cs].find((r) => r.error);
  if (bad) throw bad.error;
  const sum = (a, f) => a.reduce((s, x) => s + num(f(x)), 0);
  const sold = sa.data.filter((s) => ['confirme', 'livre'].includes(s.status));
  const ca = sum(sold, (s) => s.total), margin = ca - sum(sold, (s) => s.cost);
  const low = pr.data.filter((p) => p.low);
  const top = [...pr.data].sort((a, b) => num(b.stock_value) - num(a.stock_value)).slice(0, 8).map((p) => [`${p.ref} · ${p.name}`, num(p.stock_value)]);
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Matériaux — tableau de bord' }), el('p', { className: 'muted', textContent: '30 derniers jours' }))),
    el('div', { className: 'kpis' },
      kpi('Valeur du stock (CMUP)', fmt(sum(pr.data, (p) => p.stock_value)), { href: '#/stock' }), kpi('Références', String(pr.data.length)),
      kpi('Sous le seuil', String(low.length), { tone: low.length ? 'bad' : '', href: '#/stock' }), kpi('Ventes (30 j)', fmt(ca), { sub: `marge ${fmt(margin)}`, href: '#/ventes' }),
      kpi('Achats en cours', fmt(sum(od.data, (o) => o.total)), { sub: `${od.data.length} commande(s)`, href: '#/achats' }), kpi('Trésorerie du pôle', fmt(sum(cs.data, (c) => c.balance)), { href: '#/finance' })),
    el('div', { className: 'cols' },
      section('Stock le plus valorisé', top.length ? bars(top) : empty('Aucun produit.', '📦')),
      section('Alertes de rupture', low.length ? el('ul', { className: 'plain' }, ...low.slice(0, 12).map((p) => el('li', { textContent: `${p.ref} · ${p.name} — ${num(p.stock_qty)} ${p.unit}` }))) : empty('Aucune alerte.', '✅'))));
}
