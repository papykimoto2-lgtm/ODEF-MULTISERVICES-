import { el, num, fmt } from '../../js/ui.js';
import { kpi, section, empty, bars } from '../../btp/views/common.js';

const KIND = { installation: 'Installation', depannage: 'Dépannage', entretien: 'Entretien', visite: 'Visite' };

export async function render({ sb }) {
  const since = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
  const [iv, eq, ct, cs] = await Promise.all([
    sb.from('fro_intervention_view').select('number,kind,status,late,planned_date,customer_name,labor_amount,parts_total,invoice_id,coverage').neq('status', 'annule').gte('planned_date', since).limit(2000),
    sb.from('fro_equipment_view').select('kind,brand,site,customer_name,service_due,next_service_due').eq('active', true).limit(2000),
    sb.from('fro_contracts').select('status,annual_amount,end_date').eq('status', 'actif').limit(500),
    sb.rpc('pole_caisses', { p_pole: 'froid' })
  ]);
  const bad = [iv, eq, ct, cs].find((r) => r.error);
  if (bad) throw bad.error;
  const sum = (a, f) => a.reduce((s, x) => s + num(f(x)), 0);
  const open = iv.data.filter((i) => ['planifie', 'en_cours'].includes(i.status)), late = iv.data.filter((i) => i.late), due = eq.data.filter((e) => e.service_due);
  const done = iv.data.filter((i) => i.status === 'termine');
  const byKind = Object.entries(KIND).map(([k, l]) => [l, iv.data.filter((i) => i.kind === k).length]).filter((r) => r[1]);
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Froid — tableau de bord' }), el('p', { className: 'muted', textContent: '30 derniers jours' }))),
    el('div', { className: 'kpis' },
      kpi('Interventions ouvertes', String(open.length), { href: '#/interventions' }), kpi('En retard', String(late.length), { tone: late.length ? 'bad' : '', href: '#/interventions' }),
      kpi('Entretiens à prévoir', String(due.length), { tone: due.length ? 'bad' : '', sub: '30 jours', href: '#/equipements' }), kpi('Équipements suivis', String(eq.data.length), { href: '#/equipements' }),
      kpi('Contrats actifs', String(ct.data.length), { sub: fmt(sum(ct.data, (c) => c.annual_amount)) + ' / an', href: '#/contrats' }), kpi('Main-d\'œuvre + pièces (30 j)', fmt(sum(done, (i) => num(i.labor_amount) + num(i.parts_total)))),
      kpi('Trésorerie du pôle', fmt(sum(cs.data, (c) => c.balance)), { href: '#/finance' })),
    el('div', { className: 'cols' },
      section('Interventions par type', byKind.length ? bars(byKind) : empty('Aucune intervention.', '🛠️')),
      section('Entretiens à prévoir', due.length ? el('ul', { className: 'plain' }, ...due.slice(0, 12).map((e) => el('li', { textContent: `${e.customer_name} · ${e.brand || e.kind}${e.site ? ' · ' + e.site : ''} — ${e.next_service_due}` }))) : empty('Aucun entretien dû.', '✅'))));
}
