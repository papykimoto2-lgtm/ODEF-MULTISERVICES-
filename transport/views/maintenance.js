import { el, num, field, select, toast, today } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const ST = { planifie: 'Planifié', en_cours: 'En cours', termine: 'Terminé', annule: 'Annulé' };
const VST = { disponible: 'Disponible', reserve: 'Réservé', en_mission: 'En mission', maintenance: 'En maintenance', immobilise: 'Immobilisé', hors_service: 'Hors service', bloque_documents: 'Bloqué (documents)' };
const DUE = { depasse: ['Dépassée', 'bad'], proche: ['Proche', 'warn'], ok: ['OK', 'ok'] };
const money = (v) => (v == null ? '—' : Number(v).toLocaleString('fr-FR') + ' F');
const inp = (o) => el('input', o);
const tag = (t, tone) => el('span', { className: 'badge b-' + tone, textContent: t });
const dayTone = (n) => (n < 0 ? 'bad' : n <= 15 ? 'warn' : 'ok');

export async function render(ctx) {
  const { sb, canWrite, level, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const [av, due, ord, veh, plans] = await Promise.all([
    sb.from('trp_fleet_availability').select('*').order('plate'),
    sb.from('trp_maintenance_due').select('*').order('remaining_days', { nullsFirst: false }).limit(200),
    sb.from('trp_maintenance_orders').select('*, trp_vehicles(plate)').order('created_at', { ascending: false }).limit(200),
    sb.from('trp_vehicles').select('id,plate,name').eq('active', true).order('plate'),
    sb.from('trp_maintenance_plans').select('id,vehicle_id,name').eq('active', true).order('name')]);
  for (const r of [av, due, ord, veh, plans]) if (r.error) throw r.error;

  const open = ord.data.filter((o) => ['planifie', 'en_cours'].includes(o.status));
  const alerts = due.data.filter((d) => d.due_status !== 'ok' && !d.has_open_order);
  const count = (s) => av.data.filter((v) => v.effective_status === s).length;
  const avail30 = av.data.length ? Math.round(av.data.reduce((s, v) => s + (30 - Math.min(30, v.downtime_days_30)) / 30, 0) * 1000 / av.data.length) / 10 : null;

  const f = { veh: select(veh.data.map((v) => [v.id, `${v.plate} ${v.name || ''}`.trim()]), veh.data[0]?.id), kind: select([['correctif', 'Corrective (panne)'], ['preventif', 'Préventive']], 'correctif'),
    title: inp({ maxLength: 120, required: true, placeholder: 'Intitulé (ex. Vidange 15 000 km)', ariaLabel: 'Intitulé' }), start: inp({ type: 'date', value: today(), required: true }), end: inp({ type: 'date', value: today(), required: true }),
    plan: select([['', '— Sans plan —'], ...plans.data.map((p) => [p.id, p.name])], ''), garage: inp({ maxLength: 120, placeholder: 'Garage / atelier', ariaLabel: 'Garage' }), desc: inp({ maxLength: 500, placeholder: 'Description', ariaLabel: 'Description' }) };
  const openForm = canWrite && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_maint_order_open', { p_vehicle: f.veh.value, p_kind: f.kind.value, p_title: f.title.value, p_description: f.desc.value || null, p_plan: f.plan.value || null, p_start: f.start.value, p_end: f.end.value, p_garage: f.garage.value || null }), 'Ordre créé'); } },
    el('div', { className: 'grid3' }, field('Véhicule', f.veh), field('Nature', f.kind), field('Plan (préventif)', f.plan)), el('div', { className: 'grid3' }, field('Intitulé', f.title), field('Début prévu', f.start), field('Fin prévue', f.end)),
    el('div', { className: 'grid3' }, field('Garage', f.garage), field('Description', f.desc)), el('button', { type: 'submit', textContent: 'Créer l\'ordre' }));

  const p = { veh: select(veh.data.map((v) => [v.id, v.plate]), veh.data[0]?.id), name: inp({ maxLength: 80, required: true, placeholder: 'Plan (ex. Vidange)', ariaLabel: 'Plan' }),
    km: inp({ type: 'number', min: 1, step: 1, placeholder: 'Tous les … km' }), days: inp({ type: 'number', min: 1, step: 1, placeholder: 'Tous les … jours' }),
    lkm: inp({ type: 'number', min: 0, step: 1, placeholder: 'Km au dernier entretien' }), ld: inp({ type: 'date', max: today() }) };
  const planForm = canWrite && level >= 2 && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_maint_plan_save', { p_id: null, p_vehicle: p.veh.value, p_name: p.name.value, p_interval_km: p.km.value === '' ? null : num(p.km.value), p_interval_days: p.days.value === '' ? null : num(p.days.value),
      p_warn_km: 500, p_warn_days: 15, p_last_date: p.ld.value || null, p_last_km: p.lkm.value === '' ? null : num(p.lkm.value), p_active: true }), 'Plan enregistré'); } },
    p.veh, p.name, p.km, p.days, p.lkm, p.ld, el('button', { type: 'submit', textContent: 'Ajouter le plan' }));

  const close = (o) => {
    const odo = window.prompt('Kilométrage compteur à la clôture (vide si inconnu)'); if (odo === null) return;
    const labor = window.prompt('Main-d\'œuvre (F CFA, entier)', '0'); if (labor === null) return;
    const parts = window.prompt('Pièces (F CFA, entier)', '0'); if (parts === null) return;
    const total = Number(labor || 0) + Number(parts || 0); let ref = null, why = null;
    if (total > 0) { ref = window.prompt('N° de facture (vide si absente)'); if (!ref) { why = window.prompt('Motif d\'absence de facture (5 caractères min.)'); if (!why) return; } }
    run(sb.rpc('trp_maint_order_close', { p_id: o.id, p_odometer: odo === '' ? null : num(odo), p_labor: num(labor || 0), p_parts: num(parts || 0), p_invoice_ref: ref || null, p_no_invoice_reason: why || null }), 'Ordre clôturé');
  };
  const cancel = (o) => { const r = window.prompt('Motif de l\'annulation (5 caractères min.)'); if (r) run(sb.rpc('trp_maint_order_cancel', { p_id: o.id, p_reason: r }), 'Ordre annulé'); };
  const orderRow = (o) => el('tr', {}, el('td', { textContent: o.number }), el('td', { textContent: o.trp_vehicles?.plate || '' }), el('td', { textContent: o.kind === 'preventif' ? 'Préventif' : 'Correctif' }), el('td', { textContent: o.title }),
    el('td', { textContent: `${o.planned_start} → ${o.planned_end}` }), el('td', { textContent: o.garage || '—' }), el('td', {}, tag(ST[o.status], o.status === 'termine' ? 'ok' : o.status === 'annule' ? 'bad' : 'warn')),
    el('td', { className: 'r', textContent: o.status === 'termine' ? money(Number(o.labor_cost) + Number(o.parts_cost)) : '' }),
    el('td', {}, canWrite && level >= 2 && o.status === 'planifie' && el('button', { className: 'ghost sm', textContent: 'Démarrer', onclick: () => run(sb.rpc('trp_maint_order_start', { p_id: o.id }), 'Ordre démarré') }),
      canWrite && level >= 2 && o.status === 'en_cours' && el('button', { className: 'ghost sm', textContent: 'Clôturer', onclick: () => close(o) }),
      canWrite && level >= 2 && ['planifie', 'en_cours'].includes(o.status) && el('button', { className: 'ghost sm', textContent: 'Annuler', onclick: () => cancel(o) })));
  const oh = ['N°', 'Véhicule', 'Nature', 'Intitulé', 'Période', 'Garage', 'Statut', 'Coût', ''];

  return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Maintenance & disponibilité' }),
    el('p', { className: 'muted', textContent: 'Un ordre démarré immobilise le véhicule ; la clôture le libère et enregistre un seul coût.' }))),
    el('div', { className: 'kpis' }, kpi('Disponibles', String(count('disponible'))), kpi('En maintenance', String(count('maintenance'))), kpi('En mission', String(count('en_mission'))),
      kpi('Bloqués (documents)', String(count('bloque_documents')), { tone: count('bloque_documents') ? 'bad' : '' }), kpi('Échéances à traiter', String(alerts.length), { tone: alerts.length ? 'warn' : '' }),
      kpi('Disponibilité 30 j', avail30 == null ? '—' : avail30 + ' %')),
    openForm && section('Nouvel ordre de travail', openForm),
    section(`Ordres ouverts (${open.length})`, open.length ? table(oh, open.map(orderRow)) : empty('Aucun ordre ouvert.', '🔧')),
    section('Échéances d\'entretien', planForm, due.data.length ? table(['Véhicule', 'Plan', 'Compteur', 'Prochaine échéance', 'Restant', 'Statut', ''], due.data.map((d) => el('tr', {}, el('td', { textContent: d.plate }), el('td', { textContent: d.name }),
      el('td', { className: 'r', textContent: d.current_km == null ? '—' : String(d.current_km) }), el('td', { textContent: [d.next_km != null && d.next_km + ' km', d.next_date].filter(Boolean).join(' · ') }),
      el('td', {}, d.remaining_km != null && tag(d.remaining_km + ' km', d.remaining_km < 0 ? 'bad' : 'ok'), d.remaining_days != null && tag(d.remaining_days + ' j', dayTone(d.remaining_days))),
      el('td', {}, tag(DUE[d.due_status][0], DUE[d.due_status][1])), el('td', { textContent: d.has_open_order ? 'Ordre ouvert' : '' })))) : empty('Aucun plan d\'entretien.', '🛠️')),
    section('Disponibilité de la flotte', av.data.length ? table(['Véhicule', 'Statut', 'Ordres ouverts', 'Prochain ordre', 'Plans dépassés', 'Immobilisé 30 j', 'Coût maintenance 12 mois'], av.data.map((v) => el('tr', {}, el('td', { textContent: v.plate }),
      el('td', {}, tag(VST[v.effective_status] || v.effective_status, v.effective_status === 'disponible' ? 'ok' : v.effective_status === 'en_mission' ? 'warn' : 'bad')), el('td', { className: 'r', textContent: String(v.open_orders) }),
      el('td', { textContent: v.next_planned || '—' }), el('td', { className: 'r', textContent: String(v.overdue_plans) }), el('td', { className: 'r', textContent: v.downtime_days_30 + ' j' }), el('td', { className: 'r', textContent: money(v.maint_cost_12m) })))) : empty('Aucun véhicule.', '🚛')),
    section('Historique des ordres', ord.data.length ? table(oh, ord.data.map(orderRow)) : empty('Aucun ordre.', '🔧')));
}
