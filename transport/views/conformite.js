import { el, num, field, select, toast } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const inp = (o) => el('input', o);
const kg = (v) => (v == null ? '—' : Number(v).toLocaleString('fr-FR') + ' kg');
const SEV = ['', 'Mineur', 'Modéré', 'Grave', 'Critique'];
const tag = (t, tone) => el('span', { className: 'badge b-' + tone, textContent: t });

export async function render(ctx) {
  const { sb, canWrite, level, admin, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const [cv, inc, wg, trips] = await Promise.all([
    sb.from('trp_compliance_view').select('*').order('plate'),
    sb.from('trp_incidents').select('*').order('occurred_at', { ascending: false }).limit(100),
    sb.from('trp_weighings').select('*').order('weighed_at', { ascending: false }).limit(50),
    sb.from('trp_trips').select('id,number,origin,destination,status').in('status', ['planifie', 'en_cours']).order('trip_date').limit(100)]);
  for (const r of [cv, inc, wg, trips]) if (r.error) throw r.error;
  const open = inc.data.filter((i) => i.status !== 'clos');
  const missing = cv.data.filter((v) => v.limit_missing).length;

  const w = { trip: select(trips.data.map((t) => [t.id, `${t.number || ''} ${t.origin} → ${t.destination}`.trim()]), trips.data[0]?.id), kind: select([['chargement', 'Chargement'], ['pont_bascule', 'Pont-bascule']], 'chargement'),
    gross: inp({ type: 'number', min: 1, step: 1, required: true, placeholder: 'Poids brut (kg)', ariaLabel: 'Poids brut' }), tare: inp({ type: 'number', min: 1, step: 1, placeholder: 'Tare (kg, sinon véhicule)', ariaLabel: 'Tare' }),
    ticket: inp({ maxLength: 40, placeholder: 'N° ticket de pesée', ariaLabel: 'Ticket' }), site: inp({ maxLength: 120, placeholder: 'Site / pont-bascule', ariaLabel: 'Site' }) };
  const weighForm = canWrite && level !== 'read' && trips.data.length > 0 && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_weigh', { p_trip: w.trip.value, p_kind: w.kind.value, p_gross: num(w.gross.value), p_tare: w.tare.value === '' ? null : num(w.tare.value), p_ticket: w.ticket.value || null, p_site: w.site.value || null }), 'Pesée enregistrée'); } },
    el('div', { className: 'grid3' }, field('Voyage', w.trip), field('Type', w.kind), field('Poids brut', w.gross)), el('div', { className: 'grid3' }, field('Tare', w.tare), field('Ticket', w.ticket), field('Site', w.site)),
    el('button', { type: 'submit', textContent: 'Enregistrer la pesée' }));

  const waive = (x) => { const reason = prompt('Motif de la dérogation (10 caractères minimum)'); if (reason) run(sb.rpc('trp_overload_waive', { p_weighing: x.id, p_reason: reason }), 'Dérogation accordée'); };
  const closeInc = (i) => { const note = prompt('Motif de clôture'); if (note) run(sb.rpc('trp_incident_status', { p_id: i.id, p_status: 'clos', p_note: note }), 'Incident clos'); };
  const i = { kind: select([['panne', 'Panne'], ['accident', 'Accident'], ['vol', 'Vol'], ['infraction', 'Infraction'], ['litige', 'Litige'], ['autre', 'Autre']], 'panne'), sev: select([[1, 'Mineur'], [2, 'Modéré'], [3, 'Grave'], [4, 'Critique']], 1),
    trip: select([['', '— Sans voyage —'], ...trips.data.map((t) => [t.id, `${t.number || ''} ${t.destination}`.trim()])], ''), desc: inp({ maxLength: 1000, required: true, minLength: 5, placeholder: 'Description', ariaLabel: 'Description' }) };
  const incForm = canWrite && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_incident_open', { p_kind: i.kind.value, p_severity: num(i.sev.value), p_description: i.desc.value, p_trip: i.trip.value || null }), 'Incident déclaré'); } },
    i.kind, i.sev, i.trip, i.desc, el('button', { type: 'submit', textContent: 'Déclarer' }));

  return el('div', {},
    el('div', { className: 'kpis' }, kpi('Incidents ouverts', String(open.length), { tone: open.length ? 'warn' : 'ok' }), kpi('Véhicules sans limite de charge', String(missing), { tone: missing ? 'bad' : 'ok', sub: 'PTAC ou essieux à renseigner' }),
      kpi('Surcharges (90 j)', String(cv.data.reduce((s, v) => s + Number(v.overloads_90d), 0)))),
    section('Conformité des véhicules', cv.data.length ? table(['Véhicule', 'Essieux', 'Tare', 'Limite effective', 'Dernière surcharge', 'Surcharges 90 j', 'Incidents ouverts'], cv.data.map((v) => el('tr', {},
      el('td', { textContent: v.plate }), el('td', { textContent: v.axles ?? '—' }), el('td', { textContent: kg(v.tare_kg) }), el('td', {}, v.limit_missing ? tag('À renseigner', 'bad') : el('span', { textContent: kg(v.limit_kg) })),
      el('td', {}, v.last_overload_kg > 0 ? tag('+' + kg(v.last_overload_kg), 'bad') : el('span', { textContent: v.last_overload_kg == null ? '—' : 'Conforme' })),
      el('td', { textContent: v.overloads_90d }), el('td', { textContent: v.open_incidents })))) : empty('Aucun véhicule.')),
    section('Pesées', weighForm, wg.data.length ? table(['Date', 'Type', 'Brut', 'Net', 'Limite', 'Surcharge', 'Ticket', ''], wg.data.map((x) => el('tr', {},
      el('td', { textContent: new Date(x.weighed_at).toLocaleString('fr-FR') }), el('td', { textContent: x.kind }), el('td', { textContent: kg(x.gross_kg) }), el('td', { textContent: kg(x.net_kg) }), el('td', { textContent: kg(x.limit_kg) }),
      el('td', {}, x.overload_kg > 0 ? tag('+' + kg(x.overload_kg), 'bad') : el('span', { textContent: '—' })), el('td', { textContent: x.ticket_no || '—' }),
      el('td', {}, admin && x.overload_kg > 0 && el('button', { type: 'button', textContent: 'Dérogation', onclick: () => waive(x) }))))) : empty('Aucune pesée.', '⚖️')),
    section('Incidents', incForm, inc.data.length ? table(['N°', 'Date', 'Type', 'Gravité', 'Description', 'Statut', ''], inc.data.map((x) => el('tr', {},
      el('td', { textContent: x.number || '—' }), el('td', { textContent: new Date(x.occurred_at).toLocaleString('fr-FR') }), el('td', { textContent: x.kind }), el('td', { textContent: SEV[x.severity] }),
      el('td', { textContent: x.description }), el('td', {}, tag(x.status, x.status === 'clos' ? 'ok' : 'warn')),
      el('td', {}, canWrite && level !== 'read' && x.status !== 'clos' && el('button', { type: 'button', textContent: 'Clore', onclick: () => closeInc(x) }))))) : empty('Aucun incident.', '✅')));
}
