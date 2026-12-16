import { el, num, fmt, field, select, toast } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const KINDS = ['camion_porteur', 'tracteur_routier', 'semi_remorque', 'camion_benne', 'camion_plateau', 'camion_grue', 'camion_citerne', 'camion_frigorifique', 'fourgonnette', 'pickup', 'vehicule_livraison', 'remorque_specialisee', 'autre'];
const VST = { disponible: 'Disponible', reserve: 'Réservé', en_mission: 'En mission', maintenance: 'En maintenance', immobilise: 'Immobilisé', hors_service: 'Hors service' };
const OWN = [['propre', 'Propre'], ['loue', 'Loué'], ['partenaire', 'Partenaire']];
const FUEL = [['', '— Carburant —'], ['diesel', 'Diesel'], ['essence', 'Essence'], ['gaz', 'Gaz'], ['electrique', 'Électrique'], ['autre', 'Autre']];
const inp = (o) => el('input', o);
const lbl = (k) => k.replaceAll('_', ' ').replace(/^./, (c) => c.toUpperCase());

export async function render(ctx, id) {
  const { sb, canWrite, admin, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const [vs, st] = await Promise.all([sb.from('trp_vehicle_view').select('*').eq('active', true).order('plate').limit(300), sb.from('trp_settings').select('alert_days').maybeSingle()]);
  if (vs.error) throw vs.error;
  const days = st.data?.alert_days || 30, list = vs.data, limit = new Date(Date.now() + days * 864e5).toISOString().slice(0, 10);
  if (id) return formView(id === 'new' ? null : list.find((v) => v.id === id));

  const DOCS = [['insurance_expiry', 'Assurance'], ['inspection_expiry', 'Visite technique'], ['registration_expiry', 'Carte grise'], ['permit_expiry', 'Autorisation de transport']];
  const due = list.flatMap((v) => DOCS.filter(([k]) => v[k] && v[k] <= limit).map(([k, l]) => ({ plate: v.plate, l, d: v[k], late: v[k] < new Date().toISOString().slice(0, 10) }))).sort((a, b) => a.d.localeCompare(b.d));
  const dIn = inp({ type: 'number', min: 1, max: 365, value: days, ariaLabel: 'Délai d\'alerte (jours)' });
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Flotte' }), el('p', { className: 'muted', textContent: 'Fiches techniques, documents administratifs, alertes' })), el('div', { className: 'hactions' }, canWrite && el('a', { className: 'btn', href: '#/flotte/new', textContent: '+ Véhicule' }))),
    el('div', { className: 'kpis compact' }, kpi('Véhicules', String(list.length)), kpi('Disponibles', String(list.filter((v) => v.status === 'disponible').length)), kpi('En mission', String(list.filter((v) => v.status === 'en_mission').length)),
      kpi('Immobilisés / maintenance', String(list.filter((v) => ['immobilise', 'maintenance'].includes(v.status)).length)), kpi('Échéances', String(due.length), { tone: due.length ? 'bad' : '' })),
    section(`Échéances à ${days} jours`, due.length ? table(['Véhicule', 'Document', 'Échéance', ''], due.map((x) => el('tr', {}, el('td', { textContent: x.plate }), el('td', { textContent: x.l }), el('td', { textContent: x.d }), el('td', { textContent: x.late ? '⛔ expiré' : '⚠ bientôt' })))) : empty('Aucune échéance.', '✅'),
      admin && el('form', { className: 'inline', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_set_alert_days', { p_days: Math.round(num(dIn.value)) }), 'Délai d\'alerte enregistré'); } }, el('label', {}, 'Délai d\'alerte (jours) ', dIn), el('button', { type: 'submit', className: 'ghost sm', textContent: 'Enregistrer' }))),
    section('Parc', list.length ? table(['Immat.', 'N° parc', 'Véhicule', 'Type', 'Propriété', 'Charge', 'Km', 'Statut', ''], list.map((v) => el('tr', {}, el('td', {}, el('a', { href: '#/flotte/' + v.id, textContent: v.plate })), el('td', { textContent: v.fleet_no || '' }),
      el('td', { textContent: [v.brand, v.model, v.year].filter(Boolean).join(' ') || v.name || '' }), el('td', { textContent: lbl(v.kind) }), el('td', { textContent: v.ownership }), el('td', { className: 'r', textContent: v.capacity_t ? v.capacity_t + ' t' : '' }),
      el('td', { className: 'r', textContent: v.odometer_km != null ? String(v.odometer_km) : '' }), el('td', { textContent: VST[v.status] || v.status }), el('td', { textContent: v.docs_alert ? '⚠' : '' })))) : empty('Aucun véhicule.', '🚛')));

  function formView(v) {
    const f = { plate: inp({ value: v?.plate || '', required: true, minLength: 3, maxLength: 20 }), fleet: inp({ value: v?.fleet_no || '', maxLength: 30 }), brand: inp({ value: v?.brand || '', maxLength: 60 }), model: inp({ value: v?.model || '', maxLength: 60 }),
      year: inp({ type: 'number', min: 1970, max: 2100, value: v?.year ?? '' }), kind: inp({ value: v?.kind || 'camion_benne', required: true, minLength: 2, maxLength: 40 }), own: select(OWN, v?.ownership || 'propre'),
      cap: inp({ type: 'number', min: 0.1, step: 'any', value: v?.capacity_t ?? '' }), vol: inp({ type: 'number', min: 0, step: 'any', value: v?.volume_m3 ?? '' }), ax: inp({ type: 'number', min: 1, max: 12, value: v?.axles ?? '' }), fuel: select(FUEL, v?.fuel_type || ''),
      km: inp({ type: 'number', min: 0, value: v?.odometer_km ?? '' }), hrs: inp({ type: 'number', min: 0, step: 'any', value: v?.engine_hours ?? '' }), cond: inp({ value: v?.condition || '', maxLength: 200 }),
      ins: inp({ type: 'date', value: v?.insurance_expiry || '' }), vis: inp({ type: 'date', value: v?.inspection_expiry || '' }), reg: inp({ type: 'date', value: v?.registration_expiry || '' }), per: inp({ type: 'date', value: v?.permit_expiry || '' }) };
    f.kind.setAttribute('list', 'kinds'); const dl = el('datalist', { id: 'kinds' }, KINDS.map((k) => el('option', { value: k })));
    const n = (x) => (x.value === '' ? null : num(x.value)), t = (x) => x.value.trim() || null;
    const status = v && canWrite && ['disponible', 'reserve', 'maintenance', 'immobilise', 'hors_service'].includes(v.status) && el('div', { className: 'actions' }, el('span', { className: 'muted', textContent: 'Statut : ' + VST[v.status] }),
      ...['disponible', 'reserve', 'maintenance', 'immobilise', 'hors_service'].filter((s) => s !== v.status).map((s) => el('button', { type: 'button', className: 'ghost sm', textContent: VST[s], onclick: () => run(sb.rpc('trp_set_vehicle_status', { p_id: v.id, p_status: s }), 'Statut mis à jour') })));
    return el('div', { className: 'page' }, el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      const row = { plate: f.plate.value.trim(), fleet_no: t(f.fleet), brand: t(f.brand), model: t(f.model), year: n(f.year), kind: f.kind.value.trim(), ownership: f.own.value, capacity_t: n(f.cap), volume_m3: n(f.vol), axles: n(f.ax), fuel_type: f.fuel.value || null,
        odometer_km: n(f.km), engine_hours: n(f.hrs), condition: t(f.cond), insurance_expiry: f.ins.value || null, inspection_expiry: f.vis.value || null, registration_expiry: f.reg.value || null, permit_expiry: f.per.value || null };
      run(v ? sb.from('trp_vehicles').update(row).eq('id', v.id) : sb.from('trp_vehicles').insert(row), 'Fiche enregistrée').then(() => { location.hash = '#/flotte'; }); } },
      el('a', { className: 'back', href: '#/flotte', textContent: '← Flotte' }), el('h2', { textContent: v ? `${v.plate} · fiche technique` : 'Nouveau véhicule' }), dl, status,
      el('h3', { textContent: 'Identification' }), el('div', { className: 'grid3' }, field('Immatriculation', f.plate), field('N° de parc', f.fleet), field('Propriété', f.own)), el('div', { className: 'grid3' }, field('Marque', f.brand), field('Modèle', f.model), field('Année', f.year)),
      el('h3', { textContent: 'Caractéristiques' }), el('div', { className: 'grid3' }, field('Type (extensible)', f.kind), field('Charge utile (t)', f.cap), field('Volume utile (m³)', f.vol)), el('div', { className: 'grid3' }, field('Essieux', f.ax), field('Carburant', f.fuel), field('Kilométrage', f.km)),
      el('div', { className: 'grid3' }, field('Compteur horaire (h)', f.hrs), field('État général', f.cond)),
      el('h3', { textContent: 'Documents administratifs (échéances)' }), el('div', { className: 'grid3' }, field('Assurance', f.ins), field('Visite technique', f.vis), field('Carte grise', f.reg)), el('div', { className: 'grid3' }, field('Autorisation de transport', f.per)),
      canWrite && el('button', { type: 'submit', textContent: 'Enregistrer' }), v && el('p', {}, el('a', { href: '#/vehicules', textContent: 'Coûts et historique du véhicule →' }))));
  }
}
