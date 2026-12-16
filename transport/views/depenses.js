import { el, num, field, select, toast, today } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const KINDS = [['carburant', 'Carburant'], ['peage', 'Péage'], ['stationnement', 'Stationnement'], ['frais_route', 'Frais de route'], ['reparation_route', 'Réparation de route'], ['autre', 'Autre']];
const ST = { saisi: 'À valider', valide: 'Validée', rejete: 'Rejetée', annule: 'Annulée' };
const label = (v) => (KINDS.find((k) => k[0] === v) || [, v])[1];
const money = (v) => (v == null ? '—' : Number(v).toLocaleString('fr-FR') + ' F');
const inp = (o) => el('input', o);
const tag = (t, tone) => el('span', { className: 'badge b-' + tone, textContent: t });

export async function render(ctx) {
  const { sb, canWrite, level, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const [ex, veh, trips, cons, profit] = await Promise.all([
    sb.from('trp_expense_view').select('*').order('expense_date', { ascending: false }).order('created_at', { ascending: false }).limit(300),
    sb.from('trp_vehicles').select('id,plate,name').order('plate'),
    sb.from('trp_trips').select('id,number,vehicle_id,origin,destination,status').in('status', ['planifie', 'en_cours', 'livre']).order('trip_date', { ascending: false }).limit(100),
    sb.from('trp_fuel_consumption').select('*').order('end_date', { ascending: false }).limit(100),
    sb.from('trp_trip_profit').select('*').order('trip_date', { ascending: false }).limit(100)]);
  for (const r of [ex, veh, trips, cons, profit]) if (r.error) throw r.error;

  const f = {
    veh: select(veh.data.map((v) => [v.id, `${v.plate} ${v.name || ''}`.trim()]), veh.data[0]?.id),
    trip: select([['', '— Sans voyage (véhicule seul) —'], ...trips.data.map((t) => [t.id, `${t.number || 'Voyage'} · ${t.origin} → ${t.destination}`])], ''),
    date: inp({ type: 'date', value: today(), max: today(), required: true }), kind: select(KINDS, 'carburant'),
    amount: inp({ type: 'number', min: 1, step: 1, required: true, placeholder: 'Montant (F CFA)' }), liters: inp({ type: 'number', min: 0.1, step: 0.1, placeholder: 'Litres (carburant)' }),
    odo: inp({ type: 'number', min: 0, step: 1, placeholder: 'Kilométrage compteur' }), full: inp({ type: 'checkbox' }),
    supplier: inp({ maxLength: 120, placeholder: 'Station / fournisseur' }), ref: inp({ maxLength: 60, placeholder: 'N° ticket / reçu' }),
    why: inp({ maxLength: 200, placeholder: 'Motif si pas de justificatif (5 car. min.)' }), note: inp({ maxLength: 300, placeholder: 'Note' })};
  const submit = (e) => {
    e.preventDefault();
    run(sb.rpc('trp_expense_save', { p_id: null, p_vehicle: f.veh.value, p_trip: f.trip.value || null, p_date: f.date.value, p_kind: f.kind.value, p_amount: num(f.amount.value),
      p_liters: f.kind.value === 'carburant' && f.liters.value !== '' ? num(f.liters.value) : null, p_odometer: f.odo.value === '' ? null : num(f.odo.value), p_full: f.kind.value === 'carburant' && f.full.checked,
      p_supplier: f.supplier.value || null, p_receipt_ref: f.ref.value || null, p_receipt_doc: null, p_no_receipt_reason: f.why.value || null, p_note: f.note.value || null }), 'Dépense enregistrée');
  };
  const form = canWrite && el('form', { className: 'form', onsubmit: submit },
    el('div', { className: 'grid3' }, field('Véhicule', f.veh), field('Voyage', f.trip), field('Date', f.date)),
    el('div', { className: 'grid3' }, field('Nature', f.kind), field('Montant', f.amount), field('Litres', f.liters)),
    el('div', { className: 'grid3' }, field('Kilométrage', f.odo), field('Plein complet', f.full), field('Fournisseur', f.supplier)),
    el('div', { className: 'grid3' }, field('N° justificatif', f.ref), field('Motif d\'absence', f.why), field('Note', f.note)),
    el('p', { className: 'muted', textContent: 'Justificatif (n°) ou motif d\'absence obligatoire. Le plein complet avec kilométrage sert au calcul de consommation.' }),
    el('button', { type: 'submit', textContent: 'Enregistrer la dépense' }));

  const review = (id, d) => {
    let note = null;
    if (d === 'rejete') { note = window.prompt('Motif du rejet (obligatoire)'); if (!note) return; }
    run(sb.rpc('trp_expense_review', { p_id: id, p_decision: d, p_note: note }), d === 'valide' ? 'Dépense validée' : 'Dépense rejetée');
  };
  const void_ = (id) => { const r = window.prompt('Motif de l\'annulation (5 caractères min.)'); if (r) run(sb.rpc('trp_expense_void', { p_id: id, p_reason: r }), 'Dépense annulée'); };
  const flags = (x) => [x.price_alert && tag('Prix/L élevé', 'warn'), x.without_receipt && tag('Sans justificatif', 'warn')].filter(Boolean);
  const pending = ex.data.filter((x) => x.status === 'saisi');
  const row = (x) => el('tr', {}, el('td', { textContent: x.expense_date }), el('td', { textContent: x.plate }), el('td', { textContent: x.trip_number || '—' }), el('td', { textContent: label(x.kind) }),
    el('td', { className: 'r', textContent: money(x.amount) }), el('td', { className: 'r', textContent: x.liters == null ? '' : `${x.liters} L · ${money(x.unit_price)}/L` }),
    el('td', { textContent: x.receipt_ref || x.no_receipt_reason || '(document)' }), el('td', {}, tag(ST[x.status], x.status === 'valide' ? 'ok' : x.status === 'saisi' ? 'warn' : 'bad'), ...flags(x)),
    el('td', {}, canWrite && level >= 2 && x.status === 'saisi' && [el('button', { className: 'ghost sm', textContent: 'Valider', onclick: () => review(x.id, 'valide') }), el('button', { className: 'ghost sm', textContent: 'Rejeter', onclick: () => review(x.id, 'rejete') })],
      canWrite && x.status !== 'annule' && (x.status !== 'valide' || level >= 2) && el('button', { className: 'ghost sm', textContent: 'Annuler', onclick: () => void_(x.id) })));
  const head = ['Date', 'Véhicule', 'Voyage', 'Nature', 'Montant', 'Détail', 'Justificatif', 'Statut', ''];
  const month = today().slice(0, 7), valid = ex.data.filter((x) => x.status === 'valide' && x.expense_date.startsWith(month));
  const anomalies = cons.data.filter((c) => c.anomaly);
  const bud = { trip: select(trips.data.map((t) => [t.id, `${t.number || 'Voyage'} · ${t.origin} → ${t.destination}`]), trips.data[0]?.id), fuel: inp({ type: 'number', min: 0, step: 1000, placeholder: 'Carburant' }),
    toll: inp({ type: 'number', min: 0, step: 500, placeholder: 'Péages' }), other: inp({ type: 'number', min: 0, step: 500, placeholder: 'Autres' }) };
  const budget = canWrite && level >= 2 && trips.data.length > 0 && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_trip_budget_set', { p_trip: bud.trip.value, p_fuel: num(bud.fuel.value || 0), p_toll: num(bud.toll.value || 0), p_other: num(bud.other.value || 0) }), 'Budget enregistré'); } },
    bud.trip, bud.fuel, bud.toll, bud.other, el('button', { type: 'submit', textContent: 'Budget prévisionnel' }));

  return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Carburant & dépenses de route' }),
    el('p', { className: 'muted', textContent: 'Chaque dépense : véhicule, voyage, justificatif, validation. Coûts validés = source unique de la marge.' }))),
    el('div', { className: 'kpis' }, kpi('À valider', String(pending.length), { tone: pending.length ? 'warn' : '' }), kpi('Validé ce mois', money(valid.reduce((s, x) => s + Number(x.amount), 0))),
      kpi('Carburant ce mois', money(valid.filter((x) => x.kind === 'carburant').reduce((s, x) => s + Number(x.amount), 0))), kpi('Consommations anormales', String(anomalies.length), { tone: anomalies.length ? 'bad' : '' })),
    form && section('Nouvelle dépense', form),
    section(`À valider (${pending.length})`, pending.length ? table(head, pending.map(row)) : empty('Rien à valider.', '✅')),
    section('Consommation (plein à plein)', cons.data.length ? table(['Véhicule', 'Date', 'Km', 'Litres', 'L/100 km', 'Référence', 'Coût/km', 'Alerte'], cons.data.map((c) => el('tr', {}, el('td', { textContent: c.plate }), el('td', { textContent: c.end_date }),
      el('td', { className: 'r', textContent: String(c.km) }), el('td', { className: 'r', textContent: String(c.liters) }), el('td', { className: 'r', textContent: String(c.l100 ?? '—') }), el('td', { className: 'r', textContent: String(c.l100_ref ?? '—') }),
      el('td', { className: 'r', textContent: money(c.cost_per_km) }), el('td', {}, c.anomaly ? tag('Anormale', 'bad') : ''))))
      : empty('Pas assez de pleins complets validés (2 minimum par véhicule).', '⛽')),
    section('Rentabilité par voyage', budget, profit.data.length ? table(['Voyage', 'Trajet', 'Prix', 'Carburant', 'Péages', 'Autres', 'Coût réel', 'Budget', 'Marge', '%', 'Base'], profit.data.map((p) => el('tr', {},
      el('td', { textContent: p.number || '—' }), el('td', { textContent: `${p.origin} → ${p.destination}` }), el('td', { className: 'r', textContent: money(p.price) }), el('td', { className: 'r', textContent: money(p.fuel_real) }),
      el('td', { className: 'r', textContent: money(p.toll_real) }), el('td', { className: 'r', textContent: money(p.other_real) }), el('td', { className: 'r', textContent: money(p.cost_real) }),
      el('td', { className: 'r', textContent: money(p.budget_total) }), el('td', { className: 'r', textContent: money(p.margin) }), el('td', { className: 'r', textContent: p.margin_pct == null ? '—' : p.margin_pct + ' %' }),
      el('td', {}, tag(p.cost_basis === 'depenses' ? 'Dépenses validées' : 'Déclaré', p.cost_basis === 'depenses' ? 'ok' : 'warn'), p.expenses_pending > 0 && tag(`${p.expenses_pending} en attente`, 'warn'))))) : empty('Aucun voyage.', '🚚')),
    section('Toutes les dépenses', ex.data.length ? table(head, ex.data.map(row)) : empty('Aucune dépense.', '🧾')));
}
