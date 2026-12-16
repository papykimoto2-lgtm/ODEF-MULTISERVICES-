import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';

const KIND = [['poclain', 'Poclain'], ['bulldozer', 'Bulldozer'], ['camion_benne', 'Camion-benne'], ['chargeuse', 'Chargeuse'], ['compacteur', 'Compacteur'], ['autre', 'Autre']];
const MST = { disponible: 'Disponible', loue: 'Loué', maintenance: 'En maintenance', hors_service: 'Hors service' };
const CST = { brouillon: 'Réservé', actif: 'En cours', termine: 'Terminé', annule: 'Annulé' };
const RATE = [['jour', 'Par jour'], ['heure', 'Par heure'], ['forfait', 'Forfait']];
const h1 = (n) => new Intl.NumberFormat('fr-FR', { maximumFractionDigits: 1 }).format(num(n));

export async function mount(root, { sb, level, tab = 'parc', hideTabs = false }) {
  const canWrite = level === 'write' || level === 'admin';
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' }); root.replaceChildren(tabs, body); tabs.hidden = hideTabs;
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), after()); };
  const go = (k) => !hideTabs && tabs.replaceChildren(...[['parc', 'Parc', parc], ['ctr', 'Contrats', contracts], ['plan', 'Planning', planning]].map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const machines = async () => (await sb.from('eng_machine_view').select('*').eq('active', true).order('code').limit(300)).data || [];
  const clients = async () => (await sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500)).data || [];
  const projects = async () => (await sb.from('btp_projects').select('id,code,name').order('created_at', { ascending: false }).limit(200)).data || [];

  async function parc() {
    go('parc'); const list = await machines();
    const due = list.filter((m) => m.service_due).length, free = list.filter((m) => m.status === 'disponible').length;
    body.replaceChildren(
      el('div', { className: 'kpis' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Engins' }), el('b', { textContent: String(list.length) })), el('div', { className: 'kpi' }, el('small', { textContent: 'Disponibles' }), el('b', { textContent: String(free) })),
        el('div', { className: 'kpi' + (due ? ' bad' : '') }, el('small', { textContent: 'À réviser' }), el('b', { textContent: String(due) }))),
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Engin', onclick: () => machineForm(null) })),
      el('div', { className: 'list' }, list.map((m) => el('button', { className: 'row' + (m.service_due ? ' lowrow' : ''), onclick: () => machineView(m) },
        el('strong', { textContent: `${m.code} · ${m.name}` }), el('small', { textContent: `${MST[m.status]} · ${h1(m.hour_meter)} h · ${fmt(m.hourly_rate)}/h · ${fmt(m.daily_rate)}/j${m.service_due ? ' · ⚠ révision' : ''}${m.next_booking ? ' · prochaine résa ' + m.next_booking : ''}` })))));
  }

  function machineForm(m) {
    const f = { code: el('input', { value: m?.code || '', required: true, maxLength: 30 }), name: el('input', { value: m?.name || '', required: true, minLength: 2, maxLength: 120 }), kind: select(KIND, m?.kind || 'autre'),
      plate: el('input', { value: m?.plate || '', maxLength: 20 }), hr: el('input', { type: 'number', min: 0, step: 500, value: m?.hourly_rate || 0 }), dr: el('input', { type: 'number', min: 0, step: 1000, value: m?.daily_rate || 0 }),
      meter: el('input', { type: 'number', min: 0, step: 0.1, value: m?.hour_meter || 0, disabled: !!m }), next: el('input', { type: 'number', min: 0, step: 1, value: m?.next_service_hours ?? '' }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      const row = { code: f.code.value.trim(), name: f.name.value.trim(), kind: f.kind.value, plate: f.plate.value.trim() || null, hourly_rate: num(f.hr.value), daily_rate: num(f.dr.value), next_service_hours: f.next.value === '' ? null : num(f.next.value) };
      act(m ? sb.from('eng_machines').update(row).eq('id', m.id) : sb.from('eng_machines').insert({ ...row, hour_meter: num(f.meter.value) }), 'Enregistré', parc); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Parc', onclick: parc }), el('h2', { textContent: m ? 'Modifier ' + m.code : 'Nouvel engin' }),
      el('div', { className: 'grid3' }, field('Code', f.code), field('Désignation', f.name), field('Type', f.kind)), el('div', { className: 'grid3' }, field('Immatriculation', f.plate), field('Tarif horaire', f.hr), field('Tarif journalier', f.dr)),
      el('div', { className: 'grid3' }, field('Compteur (h)', f.meter), field('Prochaine révision (h)', f.next)), el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  async function machineView(m) {
    const { data: hist } = await sb.from('eng_maintenance').select('*').eq('machine_id', m.id).order('done_on', { ascending: false }).limit(50);
    const f = { kind: select([['preventive', 'Préventive'], ['corrective', 'Corrective']], 'preventive'), desc: el('input', { required: true, minLength: 2, maxLength: 500, placeholder: 'Travaux réalisés' }), cost: el('input', { type: 'number', min: 0, step: 1, value: 0 }),
      meter: el('input', { type: 'number', min: 0, step: 0.1, value: m.hour_meter }), next: el('input', { type: 'number', min: 0, step: 1, placeholder: 'h' }), sup: el('input', { maxLength: 160 }) };
    const stBtn = (s, l) => el('button', { className: 'ghost sm', textContent: l, onclick: () => act(sb.rpc('eng_set_machine_status', { p_id: m.id, p_status: s }), 'Statut mis à jour', parc) });
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Parc', onclick: parc }), el('h2', { textContent: `${m.code} · ${m.name}` }),
      el('p', { textContent: `${MST[m.status]} · compteur ${h1(m.hour_meter)} h${m.next_service_hours != null ? ' · révision à ' + h1(m.next_service_hours) + ' h' : ''}` }),
      canWrite && el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => machineForm(m) }), m.status !== 'disponible' && stBtn('disponible', 'Remettre disponible'), m.status !== 'maintenance' && stBtn('maintenance', 'En maintenance'), m.status !== 'hors_service' && stBtn('hors_service', 'Hors service')),
      canWrite && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('eng_add_maintenance', { p_machine: m.id, p_kind: f.kind.value, p_desc: f.desc.value.trim(), p_cost: num(f.cost.value), p_meter: num(f.meter.value), p_next: f.next.value === '' ? null : num(f.next.value), p_supplier: f.sup.value.trim() }), 'Maintenance enregistrée', parc); } },
        el('h3', { textContent: 'Enregistrer une maintenance' }), el('div', { className: 'grid3' }, field('Type', f.kind), field('Coût', f.cost), field('Compteur (h)', f.meter)), field('Description', f.desc), el('div', { className: 'grid3' }, field('Prochaine révision (h)', f.next), field('Prestataire', f.sup)),
        el('button', { type: 'submit', textContent: 'Enregistrer' })),
      el('h3', { textContent: 'Historique' }), el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Type', 'Travaux', 'Coût', 'Compteur'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, (hist || []).map((x) => el('tr', {}, el('td', { textContent: x.done_on }), el('td', { textContent: x.kind }), el('td', { textContent: x.description }), el('td', { className: 'r', textContent: fmt(x.cost) }), el('td', { className: 'r', textContent: x.hour_meter != null ? h1(x.hour_meter) : '' })))))));
  }

  // ---------- Contrats ----------
  async function contracts() {
    go('ctr'); const { data, error } = await sb.from('eng_contract_summary').select('*').order('created_at', { ascending: false }).limit(200); if (error) return fail(error);
    const cl = new Map((await clients()).map((c) => [c.id, c.name]));
    body.replaceChildren(el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Contrat', onclick: () => contractForm(null) })),
      el('div', { className: 'list' }, data.map((c) => el('button', { className: 'row' + (c.overdue ? ' lowrow' : ''), onclick: () => contractView(c) },
        el('strong', { textContent: `${c.number} · ${c.machine_name} · ${c.customer_id ? cl.get(c.customer_id) || 'Client' : 'Chantier interne'}` }),
        el('small', { textContent: `${CST[c.status]} · ${c.start_date} → ${c.end_date} · ${fmt(c.rate)} (${c.rate_type})${c.total != null ? ' · total ' + fmt(c.total) : ''}${c.overdue ? ' · ⚠ dépassé' : ''}` })))),
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['N°', 'Engin', 'Début', 'Fin', 'Tarif', 'Type', 'Statut', 'Total'], ...data.map((c) => [c.number, c.machine_name, c.start_date, c.end_date, c.rate, c.rate_type, c.status, c.total ?? ''])], 'locations.csv') }));
  }

  async function contractForm(c) {
    const [ms, cs, ps] = await Promise.all([machines(), clients(), projects()]);
    const f = { m: select(ms.map((m) => [m.id, `${m.code} · ${m.name}`]), c?.machine_id || ''), cust: select([['', '— Chantier interne (BTP) —'], ...cs.map((x) => [x.id, x.name])], c?.customer_id || ''),
      proj: select([['', '— Chantier —'], ...ps.map((p) => [p.id, `${p.code || ''} ${p.name}`])], c?.project_id || ''), s: el('input', { type: 'date', value: c?.start_date || today(), required: true }), e: el('input', { type: 'date', value: c?.end_date || today(), required: true }),
      rt: select(RATE, c?.rate_type || 'jour'), rate: el('input', { type: 'number', min: 0, step: 500, value: c?.rate || '', required: true }), op: el('input', { value: c?.operator || '', maxLength: 120 }), notes: el('textarea', { rows: 2, maxLength: 1000, value: c?.notes || '' }) };
    f.m.onchange = f.rt.onchange = () => { const m = ms.find((x) => x.id === f.m.value); if (m && !c) f.rate.value = f.rt.value === 'heure' ? m.hourly_rate : m.daily_rate; };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      if (!f.cust.value && !f.proj.value) return fail({ message: 'Client ou chantier interne obligatoire' });
      const row = { machine_id: f.m.value, customer_id: f.cust.value || null, project_id: f.proj.value || null, start_date: f.s.value, end_date: f.e.value, rate_type: f.rt.value, rate: num(f.rate.value), operator: f.op.value.trim() || null, notes: f.notes.value.trim() || null };
      act(c ? sb.from('eng_contracts').update(row).eq('id', c.id) : sb.from('eng_contracts').insert(row), 'Contrat enregistré', contracts); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Contrats', onclick: contracts }), el('h2', { textContent: c ? 'Modifier ' + c.number : 'Nouveau contrat de location' }),
      el('div', { className: 'grid3' }, field('Engin', f.m), field('Client', f.cust), field('Chantier (BTP)', f.proj)), el('div', { className: 'grid3' }, field('Début', f.s), field('Fin prévue', f.e), field('Chauffeur / opérateur', f.op)),
      el('div', { className: 'grid3' }, field('Mode de tarification', f.rt), field('Tarif', f.rate)), field('Notes', f.notes), el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  async function contractView(c) {
    const { data: hrs } = await sb.from('eng_hours').select('*').eq('contract_id', c.id).order('work_date');
    const f = { d: el('input', { type: 'date', value: today(), max: today() }), h: el('input', { type: 'number', min: 0.5, max: 24, step: 0.5, value: 8, required: true }), fuel: el('input', { type: 'number', min: 0, step: 1, value: 0 }), n: el('input', { maxLength: 300 }), end: el('input', { type: 'date', value: today(), max: today() }) };
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Contrats', onclick: contracts }), el('h2', { textContent: `${c.number} · ${c.machine_name}` }),
      el('p', { textContent: `${CST[c.status]} · ${c.start_date} → ${c.end_date} · ${fmt(c.rate)} (${c.rate_type}) · ${h1(c.hours_total)} h saisies${c.total != null ? ' · total ' + fmt(c.total) : ''}` }),
      canWrite && c.status === 'brouillon' && el('div', { className: 'actions' }, el('button', { textContent: 'Démarrer la location', onclick: () => act(sb.rpc('eng_start_contract', { p_id: c.id }), 'Location démarrée', contracts) }), el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => contractForm(c) }),
        el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ce contrat ?') && act(sb.rpc('eng_cancel_contract', { p_id: c.id }), 'Contrat annulé', contracts) })),
      canWrite && c.status === 'actif' && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('eng_log_hours', { p_contract: c.id, p_date: f.d.value, p_hours: num(f.h.value), p_fuel: num(f.fuel.value), p_note: f.n.value.trim() }), 'Heures enregistrées', contracts); } },
        el('h3', { textContent: 'Saisir des heures machine' }), el('div', { className: 'grid3' }, field('Date', f.d), field('Heures', f.h), field('Carburant (L)', f.fuel)), field('Note', f.n), el('button', { type: 'submit', textContent: 'Enregistrer les heures' })),
      canWrite && c.status === 'actif' && el('div', { className: 'actions' }, field('Date de fin réelle', f.end), el('button', { textContent: 'Clôturer et calculer', onclick: () => confirm('Clôturer la location ? Le montant sera figé.') && act(sb.rpc('eng_close_contract', { p_id: c.id, p_end: f.end.value }), (t) => 'Clôturé : ' + fmt(t), contracts) }),
        !(hrs || []).length && el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ?') && act(sb.rpc('eng_cancel_contract', { p_id: c.id }), 'Annulé', contracts) })),
      c.status === 'termine' && c.customer_id && !c.invoice_id && el('button', { textContent: 'Créer la facture (brouillon, compta)', onclick: () => act(sb.rpc('eng_invoice_contract', { p_id: c.id }), 'Facture créée dans Facturation', contracts) }),
      c.status === 'termine' && !c.customer_id && el('p', { className: 'muted', textContent: 'Location interne : charge imputée au chantier BTP, transfert analytique enregistré (hors grand livre).' }),
      c.invoice_id && el('p', { className: 'muted', textContent: 'Facturé (voir Facturation).' }),
      el('h3', { textContent: 'Heures machine' }), el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Heures', 'Carburant (L)', 'Opérateur'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, (hrs || []).map((x) => el('tr', {}, el('td', { textContent: x.work_date }), el('td', { className: 'r', textContent: h1(x.hours) }), el('td', { className: 'r', textContent: h1(x.fuel_liters) }), el('td', { textContent: x.operator || '' })))))));
  }

  // ---------- Planning ----------
  async function planning() {
    go('plan'); const [ms, { data }] = await Promise.all([machines(), sb.from('eng_contract_summary').select('*').in('status', ['brouillon', 'actif']).order('start_date')]);
    const by = new Map(); (data || []).forEach((c) => { (by.get(c.machine_id) || by.set(c.machine_id, []).get(c.machine_id)).push(c); });
    body.replaceChildren(el('p', { className: 'muted', textContent: 'Réservations et locations en cours. Un engin ne peut pas être réservé deux fois sur une même période.' }),
      el('div', { className: 'list' }, ms.map((m) => el('div', { className: 'row' }, el('strong', { textContent: `${m.code} · ${m.name} — ${MST[m.status]}` }),
        ...(by.get(m.id) || [el('small', { textContent: 'Libre.' })]).map((c) => c.number ? el('small', { textContent: `${c.start_date} → ${c.end_date} · ${c.number} · ${CST[c.status]}${c.overdue ? ' ⚠' : ''}` }) : c)))));
  }
  ({ parc, ctr: contracts, plan: planning }[tab] || parc)();
}
