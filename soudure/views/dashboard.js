import { el, num, fmt } from '../../js/ui.js';
import { kpi, section, empty, bars } from '../../btp/views/common.js';

const ST = { devis: 'Devis', accepte: 'Acceptées', en_fabrication: 'En fabrication', termine: 'Terminées', livre: 'Livrées' };

export async function render({ sb }) {
  const [od, cs] = await Promise.all([
    sb.from('sou_order_view').select('number,title,status,price,margin,late,due_date,invoice_id,customer_id').neq('status', 'annule').order('created_at', { ascending: false }).limit(1000),
    sb.rpc('pole_caisses', { p_pole: 'soudure' })
  ]);
  const bad = [od, cs].find((r) => r.error);
  if (bad) throw bad.error;
  const sum = (a, f) => a.reduce((s, x) => s + num(f(x)), 0);
  const live = od.data.filter((o) => ['accepte', 'en_fabrication'].includes(o.status)), late = od.data.filter((o) => o.late);
  const done = od.data.filter((o) => ['termine', 'livre'].includes(o.status)), unbilled = done.filter((o) => o.customer_id && !o.invoice_id);
  const byStatus = Object.entries(ST).map(([k, l]) => [l, od.data.filter((o) => o.status === k).length]).filter((r) => r[1]);
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Soudure — tableau de bord' }), el('p', { className: 'muted', textContent: 'Commandes sur mesure' }))),
    el('div', { className: 'kpis' },
      kpi('En fabrication', String(live.length), { sub: fmt(sum(live, (o) => o.price)), href: '#/commandes' }), kpi('En retard', String(late.length), { tone: late.length ? 'bad' : '', href: '#/commandes' }),
      kpi('Devis en attente', String(od.data.filter((o) => o.status === 'devis').length), { href: '#/commandes' }), kpi('Marge réalisée', fmt(sum(done, (o) => o.margin))),
      kpi('À facturer', String(unbilled.length), { tone: unbilled.length ? 'bad' : '', href: '#/commandes' }), kpi('Trésorerie du pôle', fmt(sum(cs.data, (c) => c.balance)), { href: '#/finance' })),
    el('div', { className: 'cols' },
      section('Commandes par statut', byStatus.length ? bars(byStatus) : empty('Aucune commande.', '📐')),
      section('Retards de livraison', late.length ? el('ul', { className: 'plain' }, ...late.slice(0, 12).map((o) => el('li', { textContent: `${o.number} · ${o.title} — prévu ${o.due_date}` }))) : empty('Aucun retard.', '✅'))));
}
