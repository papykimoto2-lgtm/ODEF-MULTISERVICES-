import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';

const EQ = [['split', 'Split'], ['cassette', 'Cassette'], ['gainable', 'Gainable'], ['armoire', 'Armoire'], ['chambre_froide', 'Chambre froide'], ['autre', 'Autre']];
const IK = [['depannage', 'Dépannage'], ['entretien', 'Entretien'], ['installation', 'Installation'], ['visite', 'Visite / devis']];
const IST = { planifie: 'Planifiée', en_cours: 'En cours', termine: 'Terminée', annule: 'Annulée' };
const CST = { brouillon: 'Brouillon', actif: 'Actif', termine: 'Terminé', annule: 'Annulé' };
const COV = { garantie: 'sous garantie', contrat: 'couvert par contrat' };

export async function mount(root, { sb, level, tab = 'int', hideTabs = false }) {
  const canWrite = level === 'write' || level === 'admin';
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' }); root.replaceChildren(tabs, body); tabs.hidden = hideTabs;
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), after()); };
  const go = (k) => !hideTabs && tabs.replaceChildren(...[['int', 'Interventions', interventions], ['eq', 'Équipements', equipment], ['ctr', 'Contrats', contracts]].map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const clients = async () => (await sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500)).data || [];
  const kpi = (l, v, bad) => el('div', { className: 'kpi' + (bad ? ' bad' : '') }, el('small', { textContent: l }), el('b', { textContent: v }));
  const table = (h, rows) => el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...h.map((x) => el('th', { textContent: x })))), el('tbody', {}, rows.map((r) => el('tr', {}, ...r.map((v) => el('td', { textContent: String(v) })))))));

  // ---------- Interventions ----------
  async function interventions() {
    go('int'); const { data, error } = await sb.from('fro_intervention_view').select('*').order('planned_date', { ascending: false }).limit(200); if (error) return fail(error);
    body.replaceChildren(
      el('div', { className: 'kpis' }, kpi('À faire', String(data.filter((i) => ['planifie', 'en_cours'].includes(i.status)).length)), kpi('En retard', String(data.filter((i) => i.late).length), data.some((i) => i.late))),
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Intervention', onclick: () => intForm() })),
      el('div', { className: 'list' }, data.map((i) => el('button', { className: 'row' + (i.late ? ' lowrow' : ''), onclick: () => intView(i) },
        el('strong', { textContent: `${i.number} · ${i.customer_name} · ${i.kind}` }), el('small', { textContent: `${IST[i.status]} · ${i.planned_date}${i.technician ? ' · ' + i.technician : ''}${i.coverage ? ' · ' + COV[i.coverage] : ''}${i.late ? ' · ⚠ retard' : ''}` })))),
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['N°', 'Client', 'Type', 'Statut', 'Date', 'Technicien', 'Main d\'œuvre', 'Pièces'], ...data.map((i) => [i.number, i.customer_name, i.kind, i.status, i.planned_date, i.technician ?? '', i.labor_amount, i.parts_total])], 'froid-interventions.csv') }));
  }

  async function intForm(pre = {}) {
    const [cs, eqs] = await Promise.all([clients(), sb.from('fro_equipment_view').select('id,customer_id,site,brand,model').eq('active', true).limit(500).then((r) => r.data || [])]);
    const f = { cust: select(cs.map((x) => [x.id, x.name]), pre.customer_id || ''), eq: select([], ''), kind: select(IK, pre.kind || 'depannage'), d: el('input', { type: 'date', value: today(), required: true }), tech: el('input', { maxLength: 120 }), desc: el('textarea', { rows: 3, required: true, minLength: 2, maxLength: 1000 }) };
    const fill = () => { f.eq.replaceChildren(el('option', { value: '', textContent: '— Aucun équipement —' }), ...eqs.filter((e) => e.customer_id === f.cust.value).map((e) => el('option', { value: e.id, textContent: `${e.site || 'Site'} · ${e.brand || ''} ${e.model || ''}`, selected: e.id === pre.equipment_id }))); };
    f.cust.onchange = fill; fill();
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.from('fro_interventions').insert({ customer_id: f.cust.value, equipment_id: f.eq.value || null, kind: f.kind.value, planned_date: f.d.value, technician: f.tech.value.trim() || null, description: f.desc.value.trim() }), 'Intervention planifiée', interventions); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Interventions', onclick: interventions }), el('h2', { textContent: 'Nouvelle intervention' }),
      el('div', { className: 'grid3' }, field('Client', f.cust), field('Équipement', f.eq), field('Type', f.kind)), el('div', { className: 'grid3' }, field('Date prévue', f.d), field('Technicien', f.tech)), field('Description', f.desc), el('button', { type: 'submit', textContent: 'Planifier' })));
  }

  async function intView(i) {
    const { data: parts } = await sb.from('fro_parts').select('*').eq('intervention_id', i.id).order('created_at');
    const p = { d: el('input', { required: true, minLength: 2, maxLength: 160, placeholder: 'Pièce / fourniture' }), q: el('input', { type: 'number', min: 0.01, step: 0.01, value: 1, required: true }), pr: el('input', { type: 'number', min: 0, step: 500, value: 0, required: true }), c: el('input', { type: 'number', min: 0, step: 500, value: 0 }) };
    const done = { l: el('input', { type: 'number', min: 0, step: 1000, value: i.labor_amount || 0 }), r: el('textarea', { rows: 2, maxLength: 2000, placeholder: 'Compte rendu' }) };
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Interventions', onclick: interventions }), el('h2', { textContent: `${i.number} · ${i.customer_name}` }),
      el('p', { textContent: `${IST[i.status]} · ${i.kind} · prévue le ${i.planned_date}${i.technician ? ' · ' + i.technician : ''}${i.coverage ? ' · ' + COV[i.coverage] : ''}` }), el('p', { className: 'muted', textContent: i.description }), i.report && el('p', { textContent: 'Compte rendu : ' + i.report }),
      canWrite && i.status === 'planifie' && el('div', { className: 'actions' }, el('button', { textContent: 'Démarrer', onclick: () => act(sb.rpc('fro_start_intervention', { p_id: i.id }), 'Intervention démarrée', interventions) }),
        el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ?') && act(sb.rpc('fro_cancel_intervention', { p_id: i.id }), 'Annulée', interventions) })),
      canWrite && i.status === 'en_cours' && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('fro_add_part', { p_intervention: i.id, p_designation: p.d.value.trim(), p_qty: num(p.q.value), p_price: num(p.pr.value), p_cost: num(p.c.value) }), 'Pièce ajoutée', () => intView(i)); } },
        el('h3', { textContent: 'Ajouter une pièce' }), field('Désignation', p.d), el('div', { className: 'grid3' }, field('Quantité', p.q), field('Prix de vente unit.', p.pr), field('Coût d\'achat unit.', p.c)), el('button', { type: 'submit', textContent: 'Ajouter' })),
      canWrite && i.status === 'en_cours' && el('div', { className: 'form' }, el('h3', { textContent: 'Terminer' }), field('Main d\'œuvre facturable', done.l), field('Compte rendu', done.r),
        el('div', { className: 'actions' }, el('button', { textContent: 'Terminer l\'intervention', onclick: () => act(sb.rpc('fro_complete_intervention', { p_id: i.id, p_labor: num(done.l.value), p_report: done.r.value.trim() }), (c) => 'Terminée : ' + c, interventions) }),
          !(parts || []).length && el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ?') && act(sb.rpc('fro_cancel_intervention', { p_id: i.id }), 'Annulée', interventions) }))),
      i.status === 'termine' && !i.invoice_id && i.coverage !== 'garantie' && el('button', { textContent: 'Créer la facture (brouillon, compta)', onclick: () => act(sb.rpc('fro_invoice_intervention', { p_id: i.id }), 'Facture créée dans Facturation', interventions) }),
      i.coverage === 'garantie' && el('p', { className: 'muted', textContent: 'Sous garantie : rien à facturer.' }), i.invoice_id && el('p', { className: 'muted', textContent: 'Facturé (voir Facturation).' }),
      el('h3', { textContent: 'Pièces' }), table(['Désignation', 'Qté', 'Prix unit.', 'Total'], (parts || []).map((x) => [x.designation, x.qty, fmt(x.unit_price), fmt(Math.round(x.qty * x.unit_price))])));
  }

  // ---------- Équipements ----------
  async function equipment() {
    go('eq'); const { data, error } = await sb.from('fro_equipment_view').select('*').eq('active', true).order('customer_name').limit(300); if (error) return fail(error);
    body.replaceChildren(el('div', { className: 'kpis' }, kpi('Équipements', String(data.length)), kpi('Entretien à prévoir', String(data.filter((e) => e.service_due).length), data.some((e) => e.service_due)), kpi('Sous garantie', String(data.filter((e) => e.under_warranty).length))),
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Équipement', onclick: () => eqForm(null) })),
      el('div', { className: 'list' }, data.map((e) => el('button', { className: 'row' + (e.service_due ? ' lowrow' : ''), onclick: () => canWrite ? eqForm(e) : null },
        el('strong', { textContent: `${e.customer_name} · ${e.site || 'Site'} · ${e.brand || ''} ${e.model || ''}` }),
        el('small', { textContent: `${e.kind}${e.btu ? ' · ' + e.btu + ' BTU' : ''}${e.under_warranty ? ' · garantie → ' + e.warranty_end : ''}${e.next_service_due ? ' · entretien ' + e.next_service_due : ''}${e.service_due ? ' · ⚠' : ''}` })))));
  }

  async function eqForm(e) {
    const [cs, ks] = await Promise.all([clients(), sb.from('fro_contracts').select('id,number,customer_id').in('status', ['brouillon', 'actif']).limit(300).then((r) => r.data || [])]);
    const f = { cust: select(cs.map((x) => [x.id, x.name]), e?.customer_id || ''), ctr: select([], ''), site: el('input', { value: e?.site || '', maxLength: 200 }), kind: select(EQ, e?.kind || 'split'), brand: el('input', { value: e?.brand || '', maxLength: 60 }), model: el('input', { value: e?.model || '', maxLength: 80 }),
      serial: el('input', { value: e?.serial || '', maxLength: 60 }), btu: el('input', { type: 'number', min: 1, step: 1000, value: e?.btu || '' }), inst: el('input', { type: 'date', value: e?.install_date || '' }), war: el('input', { type: 'date', value: e?.warranty_end || '' }) };
    const fill = () => { f.ctr.replaceChildren(el('option', { value: '', textContent: '— Hors contrat —' }), ...ks.filter((k) => k.customer_id === f.cust.value).map((k) => el('option', { value: k.id, textContent: k.number, selected: k.id === e?.contract_id }))); };
    f.cust.onchange = fill; fill();
    body.replaceChildren(el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault();
      const row = { customer_id: f.cust.value, contract_id: f.ctr.value || null, site: f.site.value.trim() || null, kind: f.kind.value, brand: f.brand.value.trim() || null, model: f.model.value.trim() || null, serial: f.serial.value.trim() || null, btu: f.btu.value ? num(f.btu.value) : null, install_date: f.inst.value || null, warranty_end: f.war.value || null };
      act(e ? sb.from('fro_equipment').update(row).eq('id', e.id) : sb.from('fro_equipment').insert(row), 'Enregistré', equipment); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Équipements', onclick: equipment }), el('h2', { textContent: e ? 'Modifier l\'équipement' : 'Nouvel équipement' }),
      el('div', { className: 'grid3' }, field('Client', f.cust), field('Site / pièce', f.site), field('Contrat', f.ctr)), el('div', { className: 'grid3' }, field('Type', f.kind), field('Marque', f.brand), field('Modèle', f.model)),
      el('div', { className: 'grid3' }, field('N° de série', f.serial), field('Puissance (BTU)', f.btu)), el('div', { className: 'grid3' }, field('Date d\'installation', f.inst), field('Fin de garantie', f.war)),
      el('button', { type: 'submit', textContent: 'Enregistrer' }), e && canWrite && el('button', { type: 'button', className: 'danger', textContent: 'Retirer du parc', onclick: () => confirm('Retirer cet équipement ?') && act(sb.from('fro_equipment').update({ active: false }).eq('id', e.id), 'Retiré', equipment) }),
      e && canWrite && el('button', { type: 'button', className: 'ghost', textContent: '+ Intervention', onclick: () => intForm({ customer_id: e.customer_id, equipment_id: e.id }) })));
  }

  // ---------- Contrats ----------
  async function contracts() {
    go('ctr'); const { data, error } = await sb.from('fro_contracts').select('*, customer:parties(name)').order('created_at', { ascending: false }).limit(200); if (error) return fail(error);
    body.replaceChildren(el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Contrat', onclick: () => ctrForm() })),
      el('div', { className: 'list' }, data.map((k) => el('button', { className: 'row', onclick: () => ctrView(k) }, el('strong', { textContent: `${k.number} · ${k.customer?.name || ''}` }),
        el('small', { textContent: `${CST[k.status]} · ${k.start_date} → ${k.end_date} · ${k.visits_per_year} visite(s)/an · ${fmt(k.annual_amount)}/an${k.last_invoiced_on ? ' · facturé le ' + k.last_invoiced_on : ''}` })))));
  }

  async function ctrForm() {
    const cs = await clients();
    const f = { cust: select(cs.map((x) => [x.id, x.name]), ''), s: el('input', { type: 'date', value: today(), required: true }), e: el('input', { type: 'date', value: new Date(Date.now() + 365 * 864e5).toISOString().slice(0, 10), required: true }), v: el('input', { type: 'number', min: 1, max: 12, value: 2, required: true }), a: el('input', { type: 'number', min: 0, step: 1000, value: 0, required: true }), n: el('textarea', { rows: 2, maxLength: 1000 }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.from('fro_contracts').insert({ customer_id: f.cust.value, start_date: f.s.value, end_date: f.e.value, visits_per_year: num(f.v.value), annual_amount: num(f.a.value), notes: f.n.value.trim() || null }), 'Contrat créé', contracts); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Contrats', onclick: contracts }), el('h2', { textContent: 'Nouveau contrat d\'entretien' }),
      el('div', { className: 'grid3' }, field('Client', f.cust), field('Début', f.s), field('Fin', f.e)), el('div', { className: 'grid3' }, field('Visites par an', f.v), field('Montant annuel HT', f.a)), field('Notes', f.n), el('button', { type: 'submit', textContent: 'Créer' })));
  }

  async function ctrView(k) {
    const { data: eqs } = await sb.from('fro_equipment_view').select('*').eq('contract_id', k.id);
    const st = (to, l, cls = 'ghost') => el('button', { className: cls, textContent: l, onclick: () => act(sb.rpc('fro_set_contract_status', { p_id: k.id, p_to: to }), 'Statut mis à jour', contracts) });
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Contrats', onclick: contracts }), el('h2', { textContent: `${k.number} · ${k.customer?.name || ''}` }),
      el('p', { textContent: `${CST[k.status]} · ${k.start_date} → ${k.end_date} · ${k.visits_per_year} visite(s)/an · ${fmt(k.annual_amount)}/an` }),
      canWrite && el('div', { className: 'actions' }, k.status === 'brouillon' && st('actif', 'Activer', ''), k.status === 'actif' && st('termine', 'Terminer'), ['brouillon', 'actif'].includes(k.status) && el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler ce contrat ?') && act(sb.rpc('fro_set_contract_status', { p_id: k.id, p_to: 'annule' }), 'Annulé', contracts) }),
        k.status === 'actif' && el('button', { textContent: 'Facturer l\'année (brouillon, compta)', onclick: () => act(sb.rpc('fro_invoice_contract', { p_id: k.id }), 'Facture créée dans Facturation', contracts) })),
      el('h3', { textContent: 'Équipements couverts' }), table(['Site', 'Matériel', 'Prochain entretien'], (eqs || []).map((e) => [e.site || '', `${e.brand || ''} ${e.model || ''}`, e.next_service_due || ''])));
  }
  ({ int: interventions, eq: equipment, ctr: contracts }[tab] || interventions)();
}
