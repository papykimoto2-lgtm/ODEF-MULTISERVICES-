import { el, num, fmt } from '../../js/ui.js';
import { kpi, section, empty, bars } from '../../btp/views/common.js';

export async function render({ sb }) {
  const since = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
  const [ms, ct, mt, cs] = await Promise.all([
    sb.from('eng_machine_view').select('code,name,status,service_due,hour_meter').eq('active', true).limit(300),
    sb.from('eng_contract_summary').select('number,machine_code,status,total,overdue,end_date,closed_on').limit(1000),
    sb.from('eng_maintenance').select('cost,done_on').gte('done_on', since).limit(1000),
    sb.rpc('pole_caisses', { p_pole: 'engins' })
  ]);
  const bad = [ms, ct, mt, cs].find((r) => r.error);
  if (bad) throw bad.error;
  const sum = (a, f) => a.reduce((s, x) => s + num(f(x)), 0);
  const closed = ct.data.filter((c) => c.status === 'termine' && c.closed_on >= since), late = ct.data.filter((c) => c.overdue), due = ms.data.filter((m) => m.service_due);
  const byM = new Map();
  closed.forEach((c) => byM.set(c.machine_code, (byM.get(c.machine_code) || 0) + num(c.total)));
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Engins — tableau de bord' }), el('p', { className: 'muted', textContent: '30 derniers jours' }))),
    el('div', { className: 'kpis' },
      kpi('Engins loués', String(ms.data.filter((m) => m.status === 'loue').length), { sub: `${ms.data.length} au parc`, href: '#/parc' }),
      kpi('Disponibles', String(ms.data.filter((m) => m.status === 'disponible').length), { href: '#/planning' }),
      kpi('Contrats actifs', String(ct.data.filter((c) => c.status === 'actif').length), { href: '#/contrats' }),
      kpi('Facturé (30 j)', fmt(sum(closed, (c) => c.total))), kpi('Entretien (30 j)', fmt(sum(mt.data, (x) => x.cost))),
      kpi('Retards de retour', String(late.length), { tone: late.length ? 'bad' : '', href: '#/contrats' }),
      kpi('Trésorerie du pôle', fmt(sum(cs.data, (c) => c.balance)), { href: '#/finance' })),
    el('div', { className: 'cols' },
      section('Revenu par engin', byM.size ? bars([...byM].sort((a, b) => b[1] - a[1]).slice(0, 8)) : empty('Aucun contrat clôturé.', '🚜')),
      section('Alertes', late.length || due.length ? el('ul', { className: 'plain' }, ...late.map((c) => el('li', { textContent: `${c.number} · ${c.machine_code} — retour prévu ${c.end_date}` })), ...due.map((m) => el('li', { textContent: `${m.code} · ${m.name} — entretien dû (${num(m.hour_meter)} h)` }))) : empty('Aucune alerte.', '✅'))));
}
