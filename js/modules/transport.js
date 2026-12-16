import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';

const TST = { planifie: 'Planifié', en_cours: 'En cours', livre: 'Livré', annule: 'Annulé' };
const VST = { disponible: 'Disponible', en_mission: 'En mission', maintenance: 'En maintenance', hors_service: 'Hors service' };
const VKIND = [['camion_benne', 'Camion-benne'], ['camion_plateau', 'Camion plateau'], ['pickup', 'Pick-up'], ['autre', 'Autre']];
const CKIND = [['entretien', 'Entretien'], ['reparation', 'Réparation'], ['assurance', 'Assurance'], ['autre', 'Autre']]; // carburant et péages : Transport > Dépenses (J29)

export async function mount(root, { sb, level, tab = 'trips', hideTabs = false }) {
  const canWrite = level === 'write' || level === 'admin';
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' }); root.replaceChildren(tabs, body); tabs.hidden = hideTabs;
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), after()); };
  const go = (k) => !hideTabs && tabs.replaceChildren(...[['trips', 'Voyages', trips], ['veh', 'Véhicules', vehicles], ['drv', 'Chauffeurs', drivers]].map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const vehs = async () => (await sb.from('trp_vehicle_view').select('*').eq('active', true).order('plate').limit(200)).data || [];
  const drvs = async () => (await sb.from('trp_drivers').select('*').eq('active', true).order('name').limit(200)).data || [];
  const clients = async () => (await sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500)).data || [];
  const projects = async () => (await sb.from('btp_projects').select('id,code,name').order('created_at', { ascending: false }).limit(200)).data || [];
  const exp = (d) => d && d <= new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10);

  // ---------- Voyages ----------
  async function trips() {
    go('trips'); const { data, error } = await sb.from('trp_trip_summary').select('*').order('trip_date', { ascending: false }).order('number', { ascending: false }).limit(200); if (error) return fail(error);
    const sel = new Set(); const done = data.filter((x) => x.status === 'livre'), margin = done.reduce((s, x) => s + num(x.margin), 0), unbilled = done.filter((x) => x.customer_id && !x.invoice_id);
    body.replaceChildren(
      el('div', { className: 'kpis' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Voyages livrés' }), el('b', { textContent: String(done.length) })), el('div', { className: 'kpi' }, el('small', { textContent: 'Marge cumulée' }), el('b', { textContent: fmt(margin) })),
        el('div', { className: 'kpi' + (unbilled.length ? ' bad' : '') }, el('small', { textContent: 'À facturer' }), el('b', { textContent: String(unbilled.length) }))),
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Voyage', onclick: () => tripForm(null) })),
      el('div', { className: 'list' }, data.map((t) => el('div', { className: 'row' }, el('button', { className: 'ghost', style: 'text-align:left;width:100%', onclick: () => tripView(t) },
        el('strong', { textContent: `${t.number} · ${t.trip_date} · ${t.plate} · ${t.origin} → ${t.destination}` }), el('div', { className: 'muted', textContent: `${TST[t.status]} · ${fmt(t.price)}${t.status === 'livre' ? ' · marge ' + fmt(t.margin) + ' · ' + t.delivery_number : ''}${t.customer_id ? '' : ' · interne'}${t.invoice_id ? ' · facturé' : ''}` })),
        t.status === 'livre' && t.customer_id && !t.invoice_id && el('label', { className: 'chk' }, el('input', { type: 'checkbox', onchange: (e) => { e.target.checked ? sel.add(t.id) : sel.delete(t.id); } }), 'Facturer')))),
      unbilled.length ? el('button', { textContent: 'Facturer la sélection (même client)', onclick: () => sel.size ? act(sb.rpc('trp_invoice_trips', { p_ids: [...sel] }), 'Facture créée dans Facturation', trips) : fail({ message: 'Sélectionne des voyages livrés' }) }) : null,
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['N°', 'Date', 'Véhicule', 'Départ', 'Arrivée', 'Prix', 'Carburant', 'Autres', 'Marge', 'Statut'], ...data.map((t) => [t.number, t.trip_date, t.plate, t.origin, t.destination, t.price, t.fuel_cost, t.other_cost, t.margin, t.status])], 'voyages.csv') }));
  }

  async function tripForm(t) {
    const [vs, ds, cs, ps] = await Promise.all([vehs(), drvs(), clients(), projects()]);
    const f = { v: select(vs.map((v) => [v.id, `${v.plate} · ${v.name || ''}`]), t?.vehicle_id || ''), d: select([['', '— Chauffeur —'], ...ds.map((d) => [d.id, d.name])], t?.driver_id || ''),
      c: select([['', '— Interne (chantier BTP) —'], ...cs.map((c) => [c.id, c.name])], t?.customer_id || ''), p: select([['', '— Chantier —'], ...ps.map((p) => [p.id, `${p.code || ''} ${p.name}`])], t?.project_id || ''),
      date: el('input', { type: 'date', value: t?.trip_date || today(), required: true }), o: el('input', { value: t?.origin || '', required: true, minLength: 2, maxLength: 200 }), de: el('input', { value: t?.destination || '', required: true, minLength: 2, maxLength: 200 }),
      cargo: el('input', { value: t?.cargo || '', maxLength: 200 }), qty: el('input', { type: 'number', min: 0, step: 0.1, value: t?.qty ?? '' }), unit: el('input', { value: t?.unit || 't', maxLength: 12 }), price: el('input', { type: 'number', min: 0, step: 500, value: t?.price || 0 }), notes: el('textarea', { rows: 2, maxLength: 1000, value: t?.notes || '' }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      if (!f.c.value && !f.p.value) return fail({ message: 'Client ou chantier interne obligatoire' });
      const row = { vehicle_id: f.v.value, driver_id: f.d.value || null, customer_id: f.c.value || null, project_id: f.p.value || null, trip_date: f.date.value, origin: f.o.value.trim(), destination: f.de.value.trim(), cargo: f.cargo.value.trim() || null, qty: f.qty.value === '' ? null : num(f.qty.value), unit: f.unit.value.trim() || null, price: num(f.price.value), notes: f.notes.value.trim() || null };
      act(t ? sb.from('trp_trips').update(row).eq('id', t.id) : sb.from('trp_trips').insert(row), 'Voyage enregistré', trips); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Voyages', onclick: trips }), el('h2', { textContent: t ? 'Modifier ' + t.number : 'Nouveau voyage' }),
      el('div', { className: 'grid3' }, field('Véhicule', f.v), field('Chauffeur', f.d), field('Date', f.date)), el('div', { className: 'grid3' }, field('Client', f.c), field('Chantier (si interne)', f.p), field('Prix (forfait)', f.price)),
      el('div', { className: 'grid3' }, field('Départ', f.o), field('Arrivée', f.de), field('Chargement', f.cargo)), el('div', { className: 'grid3' }, field('Quantité', f.qty), field('Unité', f.unit)), field('Notes', f.notes), el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  function tripView(t) {
    const f = { km: el('input', { type: 'number', min: 0, step: 0.1, value: t.km ?? '' }), fuel: el('input', { type: 'number', min: 0, step: 500, value: t.fuel_cost || 0 }), oth: el('input', { type: 'number', min: 0, step: 500, value: t.other_cost || 0 }) };
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Voyages', onclick: trips }), el('h2', { textContent: `${t.number} · ${t.origin} → ${t.destination}` }),
      el('p', { textContent: `${TST[t.status]} · ${t.trip_date} · ${t.plate}${t.driver_name ? ' · ' + t.driver_name : ''} · ${t.cargo || ''} ${t.qty ?? ''} ${t.unit || ''} · prix ${fmt(t.price)}` }),
      t.status === 'livre' && el('p', { textContent: `${t.delivery_number} · carburant ${fmt(t.fuel_cost)} · autres ${fmt(t.other_cost)} · marge ${fmt(t.margin)}` }),
      canWrite && t.status === 'planifie' && el('div', { className: 'actions' }, el('button', { textContent: 'Démarrer le voyage', onclick: () => act(sb.rpc('trp_start_trip', { p_id: t.id }), 'Voyage démarré', trips) }), el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => tripForm(t) }),
        el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ?') && act(sb.rpc('trp_cancel_trip', { p_id: t.id }), 'Annulé', trips) })),
      canWrite && t.status === 'en_cours' && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('trp_complete_trip', { p_id: t.id, p_km: f.km.value === '' ? null : num(f.km.value), p_fuel: num(f.fuel.value), p_other: num(f.oth.value) }), (bl) => 'Livré : ' + bl, trips); } },
        el('h3', { textContent: 'Clôturer la livraison' }), el('div', { className: 'grid3' }, field('Kilomètres', f.km), field('Carburant', f.fuel), field('Autres frais (péage…)', f.oth)), el('button', { type: 'submit', textContent: 'Livré — générer le BL' }),
        el('button', { type: 'button', className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ?') && act(sb.rpc('trp_cancel_trip', { p_id: t.id }), 'Annulé', trips) })),
      t.status === 'livre' && !t.customer_id && el('p', { className: 'muted', textContent: 'Voyage interne : charge imputée au chantier BTP, transfert analytique enregistré.' }));
  }

  // ---------- Véhicules ----------
  async function vehicles() {
    go('veh'); const list = await vehs(); const alert = list.filter((v) => v.docs_alert).length;
    body.replaceChildren(el('div', { className: 'kpis' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Véhicules' }), el('b', { textContent: String(list.length) })), el('div', { className: 'kpi' + (alert ? ' bad' : '') }, el('small', { textContent: 'Documents à renouveler (30 j)' }), el('b', { textContent: String(alert) }))),
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Véhicule', onclick: () => vehicleForm(null) })),
      el('div', { className: 'list' }, list.map((v) => el('button', { className: 'row' + (v.docs_alert ? ' lowrow' : ''), onclick: () => vehicleView(v) }, el('strong', { textContent: `${v.plate} · ${v.name || ''}` }),
        el('small', { textContent: `${VST[v.status]} · assurance ${v.insurance_expiry || '—'} · visite ${v.inspection_expiry || '—'} · coûts ${fmt(v.costs_total)}${v.docs_alert ? ' · ⚠ échéance' : ''}` })))));
  }

  function vehicleForm(v) {
    const f = { plate: el('input', { value: v?.plate || '', required: true, minLength: 3, maxLength: 20 }), name: el('input', { value: v?.name || '', maxLength: 120 }), kind: select(VKIND, v?.kind || 'camion_benne'), cap: el('input', { type: 'number', min: 0.5, step: 0.5, value: v?.capacity_t ?? '' }),
      ins: el('input', { type: 'date', value: v?.insurance_expiry || '' }), vis: el('input', { type: 'date', value: v?.inspection_expiry || '' }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); const row = { plate: f.plate.value.trim(), name: f.name.value.trim() || null, kind: f.kind.value, capacity_t: f.cap.value === '' ? null : num(f.cap.value), insurance_expiry: f.ins.value || null, inspection_expiry: f.vis.value || null };
      act(v ? sb.from('trp_vehicles').update(row).eq('id', v.id) : sb.from('trp_vehicles').insert(row), 'Enregistré', vehicles); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Véhicules', onclick: vehicles }), el('h2', { textContent: v ? 'Modifier ' + v.plate : 'Nouveau véhicule' }),
      el('div', { className: 'grid3' }, field('Immatriculation', f.plate), field('Désignation', f.name), field('Type', f.kind)), el('div', { className: 'grid3' }, field('Capacité (t)', f.cap), field('Fin assurance', f.ins), field('Fin visite technique', f.vis)), el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  async function vehicleView(v) {
    const { data: costs } = await sb.from('trp_costs').select('*').eq('vehicle_id', v.id).order('cost_date', { ascending: false }).limit(100);
    const f = { d: el('input', { type: 'date', value: today(), max: today() }), k: select(CKIND, 'entretien'), a: el('input', { type: 'number', min: 1, step: 100, required: true }), l: el('input', { type: 'number', min: 0.1, step: 0.1, placeholder: 'L' }), n: el('input', { maxLength: 300 }) };
    const st = (s, l) => el('button', { className: 'ghost sm', textContent: l, onclick: () => act(sb.rpc('trp_set_vehicle_status', { p_id: v.id, p_status: s }), 'Statut mis à jour', vehicles) });
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Véhicules', onclick: vehicles }), el('h2', { textContent: `${v.plate} · ${v.name || ''}` }),
      el('p', { textContent: `${VST[v.status]} · assurance ${v.insurance_expiry || '—'}${exp(v.insurance_expiry) ? ' ⚠' : ''} · visite ${v.inspection_expiry || '—'}${exp(v.inspection_expiry) ? ' ⚠' : ''} · coûts cumulés ${fmt(v.costs_total)}` }),
      canWrite && el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => vehicleForm(v) }), v.status !== 'disponible' && st('disponible', 'Remettre disponible'), v.status !== 'maintenance' && st('maintenance', 'En maintenance'), v.status !== 'hors_service' && st('hors_service', 'Hors service')),
      canWrite && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.from('trp_costs').insert({ vehicle_id: v.id, cost_date: f.d.value, kind: f.k.value, amount: num(f.a.value), liters: f.l.value === '' ? null : num(f.l.value), note: f.n.value.trim() || null }), 'Coût enregistré', vehicles); } },
        el('h3', { textContent: 'Ajouter un coût' }), el('div', { className: 'grid3' }, field('Date', f.d), field('Nature', f.k), field('Montant', f.a)), el('div', { className: 'grid3' }, field('Litres', f.l), field('Note', f.n)), el('button', { type: 'submit', textContent: 'Enregistrer' })),
      el('h3', { textContent: 'Coûts' }), el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Nature', 'Montant', 'Litres', 'Note'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, (costs || []).map((c) => el('tr', {}, el('td', { textContent: c.cost_date }), el('td', { textContent: c.kind }), el('td', { className: 'r', textContent: fmt(c.amount) }), el('td', { className: 'r', textContent: c.liters ?? '' }), el('td', { textContent: c.note || '' })))))));
  }

  // ---------- Chauffeurs ----------
  async function drivers() {
    go('drv'); const list = await drvs(); const f = { n: el('input', { required: true, minLength: 2, maxLength: 120, placeholder: 'Nom' }), p: el('input', { maxLength: 30, placeholder: 'Téléphone' }), l: el('input', { maxLength: 40, placeholder: 'N° permis' }), e: el('input', { type: 'date', title: 'Fin de validité du permis' }) };
    body.replaceChildren(canWrite && el('form', { className: 'inline', onsubmit: (e) => { e.preventDefault(); act(sb.from('trp_drivers').insert({ name: f.n.value.trim(), phone: f.p.value.trim() || null, licence_no: f.l.value.trim() || null, licence_expiry: f.e.value || null }), 'Chauffeur ajouté', drivers); } }, f.n, f.p, f.l, f.e, el('button', { type: 'submit', textContent: '+ Chauffeur' })),
      el('div', { className: 'list' }, list.map((d) => el('div', { className: 'row' + (exp(d.licence_expiry) ? ' lowrow' : '') }, el('strong', { textContent: d.name }), el('small', { textContent: `${d.phone || '—'} · permis ${d.licence_no || '—'} · valide jusqu'au ${d.licence_expiry || '—'}${exp(d.licence_expiry) ? ' ⚠' : ''}` }),
        canWrite && el('button', { className: 'ghost sm', textContent: 'Désactiver', onclick: () => act(sb.from('trp_drivers').update({ active: false }).eq('id', d.id), 'Désactivé', drivers) })))));
  }
  ({ trips, veh: vehicles, drv: drivers }[tab] || trips)();
}
