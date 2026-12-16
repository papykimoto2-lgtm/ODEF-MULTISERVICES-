import { el, num, fmt } from '../../js/ui.js';
import { kpi, section, empty, bars } from '../../btp/views/common.js';

export async function render({ sb }) {
  const since = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10);
  const soon = new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10);
  const [tr, vh, dr, cs] = await Promise.all([
    sb.from('trp_trip_summary').select('status,trip_date,price,margin,customer_id,invoice_id,plate').gte('trip_date', since).limit(2000),
    sb.from('trp_vehicle_view').select('plate,name,status,insurance_expiry,inspection_expiry').eq('active', true).limit(300),
    sb.from('trp_drivers').select('name,licence_expiry').eq('active', true).limit(300),
    sb.rpc('pole_caisses', { p_pole: 'transport' })
  ]);
  const bad = [tr, vh, dr, cs].find((r) => r.error);
  if (bad) throw bad.error;
  const sum = (a, f) => a.reduce((s, x) => s + num(f(x)), 0);
  const done = tr.data.filter((t) => t.status === 'livre'), unbilled = done.filter((t) => t.customer_id && !t.invoice_id);
  const alerts = [
    ...vh.data.filter((v) => v.insurance_expiry && v.insurance_expiry <= soon).map((v) => `${v.plate} — assurance ${v.insurance_expiry}`),
    ...vh.data.filter((v) => v.inspection_expiry && v.inspection_expiry <= soon).map((v) => `${v.plate} — visite technique ${v.inspection_expiry}`),
    ...dr.data.filter((d) => d.licence_expiry && d.licence_expiry <= soon).map((d) => `${d.name} — permis ${d.licence_expiry}`)];
  const byVeh = new Map();
  done.forEach((t) => byVeh.set(t.plate, (byVeh.get(t.plate) || 0) + num(t.margin)));
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Transport — tableau de bord' }), el('p', { className: 'muted', textContent: '30 derniers jours' }))),
    el('div', { className: 'kpis' },
      kpi('Voyages livrés', String(done.length), { href: '#/voyages' }), kpi('Chiffre d\'affaires', fmt(sum(done, (t) => t.price))),
      kpi('Marge', fmt(sum(done, (t) => t.margin))), kpi('À facturer', String(unbilled.length), { tone: unbilled.length ? 'bad' : '', href: '#/voyages' }),
      kpi('Véhicules en mission', String(vh.data.filter((v) => v.status === 'en_mission').length), { sub: `${vh.data.length} au parc`, href: '#/vehicules' }),
      kpi('Trésorerie du pôle', fmt(sum(cs.data, (c) => c.balance)), { href: '#/finance' })),
    el('div', { className: 'cols' },
      section('Marge par véhicule', byVeh.size ? bars([...byVeh].sort((a, b) => b[1] - a[1]).slice(0, 8)) : empty('Aucun voyage livré.', '🚚')),
      section('Échéances à 30 jours', alerts.length ? el('ul', { className: 'plain' }, ...alerts.slice(0, 12).map((a) => el('li', { textContent: a }))) : empty('Aucune échéance.', '✅'))));
}
