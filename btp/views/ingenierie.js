import { el, num, fmt, select, toast, downloadCsv } from '../../js/ui.js';
import { section, empty, table, kpi, meter, pct, today } from './common.js';

const UNITS = ['m', 'm²', 'm³', 'ml', 'kg', 't', 'u', 'fft', 'h', 'j'];
const DISC = [['architecture', 'Architecture'], ['structure', 'Structure'], ['electricite', 'Électricité'], ['plomberie', 'Plomberie'], ['cvc', 'CVC'], ['vrd', 'VRD'], ['securite', 'Sécurité'], ['autre', 'Autre']];
const REV = { provisoire: 'Provisoire', soumis: 'Soumis', approuve: 'Approuvé', rejete: 'Rejeté', remplace: 'Remplacé' };
const INC = { ouvert: 'Ouvert', valide: 'Validé', rejete: 'Rejeté', clos: 'Clos' };
const ICAT = [['meteo', 'Météo'], ['approvisionnement', 'Approvisionnement'], ['main_oeuvre', 'Main-d\'œuvre'], ['materiel', 'Matériel'], ['conception', 'Conception'], ['client', 'Client'], ['securite', 'Sécurité'], ['autre', 'Autre']];
const inp = (o) => el('input', o);
const numIn = (ph, o = {}) => inp({ type: 'number', step: 'any', min: 0, placeholder: ph, ariaLabel: ph, ...o });
const act = (ctx, p, ok) => p.then(({ error }) => (error ? ctx.fail(error) : (ok && toast(ok), ctx.reload())));
const tag = (cls, t) => el('span', { className: 'badge b-' + cls, textContent: t });

// ---------- DQE / ouvrages / métrés / avancement ----------
export async function dqePanel(ctx, id) {
  const { sb, canWrite, fail, reload } = ctx;
  const [lots, works, prog, meas, sum, lib, libc] = await Promise.all([
    sb.from('btp_lots').select('*').eq('project_id', id).order('code'),
    sb.from('btp_works').select('*').eq('project_id', id).order('code'),
    sb.from('btp_work_progress').select('work_id,qty_done,pct_done,amount_done').eq('project_id', id),
    sb.from('btp_measures').select('*').eq('project_id', id).order('created_at', { ascending: false }).limit(500),
    sb.from('btp_dqe_summary').select('*').eq('project_id', id).maybeSingle(),
    sb.from('btp_lib_items').select('id,code,designation,unit').eq('validated', true).order('code').limit(1000),
    sb.from('btp_lib_components').select('item_id,coef,unit_cost').limit(10000)
  ]);
  const err = lots.error || works.error || prog.error || meas.error || sum.error || lib.error || libc.error;
  if (err) throw err;
  const P = new Map(prog.data.map((x) => [x.work_id, x]));
  const s = sum.data || {}, done = prog.data.reduce((a, x) => a + num(x.amount_done), 0);

  const kpis = el('div', { className: 'kpis' }, kpi('DQE HT', fmt(s.dqe_total)), kpi('Coût estimé', fmt(s.cost_total)),
    kpi('Marge DQE', fmt(s.margin), { tone: num(s.margin) < 0 ? 'bad' : 'good', sub: pct(s.margin, s.dqe_total) + ' %' }),
    kpi('Réalisé validé', fmt(done), { sub: pct(done, s.dqe_total) + ' % du DQE' }), kpi('Ouvrages', String(s.works || 0)));

  // Lots
  const lotForm = canWrite && el('form', { className: 'inline', onsubmit: (ev) => { ev.preventDefault(); const f = ev.target;
    act(ctx, sb.from('btp_lots').insert({ project_id: id, code: f.code.value.trim().toUpperCase(), name: f.nm.value.trim() }), 'Lot ajouté'); } },
    inp({ name: 'code', required: true, maxLength: 20, placeholder: 'Code lot', ariaLabel: 'Code lot' }), inp({ name: 'nm', required: true, minLength: 2, maxLength: 160, placeholder: 'Intitulé du lot', ariaLabel: 'Intitulé du lot' }),
    el('button', { type: 'submit', textContent: 'Ajouter le lot' }));

  // Ouvrages
  const w = { lot: select(lots.data.map((l) => [l.id, `${l.code} · ${l.name}`]), lots.data[0]?.id), code: inp({ required: true, maxLength: 30, placeholder: 'Code' }), des: inp({ required: true, minLength: 2, maxLength: 300, placeholder: 'Désignation' }),
    unit: select(UNITS.map((u) => [u, u]), 'm²'), qty: numIn('Quantité', { required: true }), pu: numIn('PU vente', { required: true }),
    cm: numIn('Matériaux/u'), cl: numIn('MO/u'), ce: numIn('Matériel/u'), cs: numIn('Sous-trait./u'), fc: numIn('Frais chantier %', { max: 100 }), fg: numIn('Frais généraux %', { max: 100 }) };
  const workForm = canWrite && (lots.data.length ? el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault();
    act(ctx, sb.from('btp_works').insert({ project_id: id, lot_id: w.lot.value, code: w.code.value.trim().toUpperCase(), designation: w.des.value.trim(), unit: w.unit.value, qty: num(w.qty.value), unit_price: num(w.pu.value),
      cost_materials: num(w.cm.value), cost_labor: num(w.cl.value), cost_equipment: num(w.ce.value), cost_subcontract: num(w.cs.value), site_overhead_rate: num(w.fc.value), general_overhead_rate: num(w.fg.value) }), 'Ouvrage ajouté'); } },
    w.lot, w.code, w.des, w.unit, w.qty, w.pu, w.cm, w.cl, w.ce, w.cs, w.fc, w.fg, el('button', { type: 'submit', textContent: 'Ajouter l\'ouvrage' })) : null);

  // Ouvrage depuis la bibliothèque validée : déboursés recalculés côté serveur depuis les composants
  const unitCost = (itemId) => libc.data.filter((c) => c.item_id === itemId).reduce((a, c) => a + num(c.coef) * num(c.unit_cost), 0);
  const L = { lot: select(lots.data.map((l) => [l.id, `${l.code} · ${l.name}`]), lots.data[0]?.id), it: select(lib.data.map((x) => [x.id, `${x.code} · ${x.designation} (${x.unit}) — ${fmt(unitCost(x.id))}`]), lib.data[0]?.id),
    qty: numIn('Quantité', { required: true }), pu: numIn('PU vente', { required: true }), fc: numIn('Frais chantier %', { max: 100 }), fg: numIn('Frais généraux %', { max: 100 }) };
  const libForm = canWrite && lots.data.length && lib.data.length ? el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault();
    act(ctx, sb.rpc('btp_work_from_library', { p_lot: L.lot.value, p_item: L.it.value, p_qty: num(L.qty.value), p_unit_price: num(L.pu.value), p_site_rate: num(L.fc.value), p_general_rate: num(L.fg.value) }), 'Ouvrage ajouté depuis la bibliothèque'); } },
    el('b', { textContent: 'Depuis la bibliothèque :' }), L.lot, L.it, L.qty, L.pu, L.fc, L.fg, el('button', { type: 'submit', textContent: 'Ajouter' })) : null;

  const rows = lots.data.flatMap((l) => {
    const ws = works.data.filter((x) => x.lot_id === l.id), tot = ws.reduce((a, x) => a + num(x.amount), 0);
    return [el('tr', { className: 'grp' }, el('td', { colSpan: 5, textContent: `${l.code} · ${l.name}` }), el('td', { className: 'r', textContent: fmt(tot) }), el('td', {}), el('td', {})),
      ...ws.map((x) => { const p = P.get(x.id) || {};
        return el('tr', {}, el('td', { textContent: x.code }), el('td', { textContent: x.designation }), el('td', { textContent: x.unit }), el('td', { className: 'r', textContent: num(x.qty).toLocaleString('fr-FR') }),
          el('td', { className: 'r', textContent: fmt(x.unit_price) }), el('td', { className: 'r', textContent: fmt(x.amount) }),
          el('td', {}, meter(p.qty_done, x.qty), el('small', { textContent: ` ${num(p.pct_done)} %` })),
          el('td', {}, canWrite && el('button', { className: 'ghost sm', textContent: '✕', ariaLabel: 'Supprimer l\'ouvrage', onclick: async () => { if (confirm('Supprimer cet ouvrage et ses métrés ?')) act(ctx, sb.from('btp_works').delete().eq('id', x.id)); } }))); })];
  });
  const dqe = works.data.length || lots.data.length ? table(['Code', 'Désignation', 'U', 'Qté', 'PU', 'Montant', 'Avancement', ''], rows) : empty('Créez un lot puis ajoutez les ouvrages du DQE.', '🧱');

  // Métrés
  const wsel = select(works.data.map((x) => [x.id, `${x.code} · ${x.designation}`]), works.data[0]?.id);
  const m = { kind: select([['prevu', 'Prévu'], ['realise', 'Réalisé']], 'prevu'), label: inp({ required: true, minLength: 2, maxLength: 200, placeholder: 'Libellé du métré' }), formula: inp({ maxLength: 200, placeholder: 'Formule (ex. n × L × l × h)' }),
    n: numIn('Nombre'), l: numIn('Longueur'), w: numIn('Largeur'), h: numIn('Hauteur'), just: inp({ maxLength: 500, placeholder: 'Justification / attachement (obligatoire si réalisé)' }), proof: inp({ maxLength: 300, placeholder: 'Pièce (chemin)' }) };
  const measForm = canWrite && works.data.length && el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault();
    const o = { project_id: id, work_id: wsel.value, kind: m.kind.value, label: m.label.value.trim(), formula: m.formula.value.trim() || null, justification: m.just.value.trim() || null, proof_path: m.proof.value.trim() || null };
    for (const k of ['n', 'l', 'w', 'h']) o[k] = m[k].value === '' ? null : num(m[k].value);
    act(ctx, sb.from('btp_measures').insert(o), 'Métré enregistré'); } },
    wsel, m.kind, m.label, m.formula, m.n, m.l, m.w, m.h, m.just, m.proof, el('button', { type: 'submit', textContent: 'Ajouter le métré' }));
  const WN = new Map(works.data.map((x) => [x.id, x.code]));
  const mrows = meas.data.map((x) => el('tr', {}, el('td', { textContent: WN.get(x.work_id) || '' }), el('td', { textContent: x.kind === 'realise' ? 'Réalisé' : 'Prévu' }), el('td', { textContent: `${x.label} (rév. ${x.revision})` }),
    el('td', { textContent: x.formula || '' }), el('td', { className: 'r', textContent: num(x.qty).toLocaleString('fr-FR') }), el('td', {}, tag(x.validated ? 'approuve' : 'provisoire', x.validated ? 'Validé' : 'À valider')),
    el('td', {}, canWrite && !x.validated && el('button', { className: 'ghost sm', textContent: 'Valider', onclick: () => act(ctx, sb.rpc('btp_measure_validate', { p_measure: x.id }), 'Métré validé') }),
      canWrite && x.validated && el('button', { className: 'ghost sm', textContent: 'Réviser', onclick: () => act(ctx, sb.rpc('btp_measure_revise', { p_measure: x.id }), 'Nouvelle révision créée') }))));
  const csv = () => downloadCsv([['Lot', 'Code', 'Désignation', 'U', 'Qté', 'PU', 'Montant', 'Réalisé %'], ...works.data.map((x) => [lots.data.find((l) => l.id === x.lot_id)?.code, x.code, x.designation, x.unit, x.qty, x.unit_price, x.amount, (P.get(x.id) || {}).pct_done || 0])], 'dqe.csv');

  return el('div', {}, kpis, section('Lots', lotForm, lots.data.length ? null : empty('Aucun lot.', '📦')), section('DQE — ouvrages', libForm, workForm, dqe,
      works.data.length ? el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: csv })) : null),
    section('Métrés & quantités réalisées', measForm || empty('Ajoutez des ouvrages pour saisir des métrés.', '📏'), mrows.length ? table(['Ouvrage', 'Type', 'Libellé', 'Formule', 'Qté', 'Statut', ''], mrows) : null));
}

// ---------- Documents techniques ----------
export async function docsPanel(ctx, id) {
  const { sb, canWrite, fail } = ctx;
  const [docs, revs] = await Promise.all([sb.from('btp_documents').select('*').eq('project_id', id).order('ref'),
    sb.from('btp_doc_revisions').select('*').order('created_at', { ascending: false }).limit(1000)]);
  if (docs.error || revs.error) throw docs.error || revs.error;
  const d = { ref: inp({ required: true, minLength: 2, maxLength: 60, placeholder: 'Référence (PLN-ARC-001)' }), title: inp({ required: true, minLength: 2, maxLength: 200, placeholder: 'Titre' }), disc: select(DISC, 'architecture') };
  const form = canWrite && el('form', { className: 'inline wrap', onsubmit: async (ev) => { ev.preventDefault();
    const { data, error } = await sb.from('btp_documents').insert({ project_id: id, ref: d.ref.value.trim(), title: d.title.value.trim(), discipline: d.disc.value }).select('id').single();
    if (error) return fail(error);
    act(ctx, sb.rpc('btp_doc_new_revision', { p_doc: data.id, p_indice: 'A', p_file: null, p_note: 'Première émission' }), 'Document créé'); } },
    d.ref, d.title, d.disc, el('button', { type: 'submit', textContent: 'Créer le document' }));
  const cards = docs.data.map((x) => {
    const rs = revs.data.filter((r) => r.document_id === x.id);
    const cur = rs.find((r) => r.status !== 'remplace') || rs[0];
    const nxt = () => { const i = prompt('Nouvel indice de révision (ex. B)'); if (i) { const note = prompt('Objet de la révision') || null; act(ctx, sb.rpc('btp_doc_new_revision', { p_doc: x.id, p_indice: i.trim(), p_file: null, p_note: note }), 'Révision créée'); } };
    return el('div', { className: 'panel sub' }, el('h4', {}, `${x.ref} · ${x.title} `, tag('autre', DISC.find((k) => k[0] === x.discipline)?.[1] || x.discipline)),
      table(['Indice', 'Date', 'Auteur', 'Statut', 'Objet', ''], rs.map((r) => el('tr', {}, el('td', { textContent: r.indice }), el('td', { textContent: r.rev_date }), el('td', { textContent: r.author || '' }),
        el('td', {}, tag(r.status === 'remplace' ? 'annule' : r.status, REV[r.status])), el('td', { textContent: r.note || '' }),
        el('td', {}, canWrite && r.status === 'provisoire' && el('button', { className: 'ghost sm', textContent: 'Soumettre', onclick: () => act(ctx, sb.rpc('btp_doc_set_status', { p_rev: r.id, p_status: 'soumis' })) }),
          canWrite && r.status === 'soumis' && [el('button', { className: 'ghost sm', textContent: 'Approuver', onclick: () => act(ctx, sb.rpc('btp_doc_set_status', { p_rev: r.id, p_status: 'approuve' }), 'Révision approuvée') }),
            el('button', { className: 'ghost sm', textContent: 'Rejeter', onclick: () => act(ctx, sb.rpc('btp_doc_set_status', { p_rev: r.id, p_status: 'rejete' })) })])))),
      canWrite && cur && el('div', { className: 'actions' }, el('button', { className: 'ghost sm', textContent: 'Nouvelle révision', onclick: nxt })));
  });
  return el('div', {}, section('Documents techniques', form, 'Les anciennes révisions restent consultables et ne sont jamais écrasées.'), ...(cards.length ? cards : [empty('Aucun document technique.', '📐')]));
}

// ---------- Imprévus / retards ----------
export async function incidentsPanel(ctx, id) {
  const { sb, canWrite, admin } = ctx;
  const r = await sb.from('btp_incidents').select('*').eq('project_id', id).order('occurred_on', { ascending: false }).limit(500);
  if (r.error) throw r.error;
  const f = { date: inp({ type: 'date', value: today(), required: true }), cat: select(ICAT, 'autre'), cause: inp({ required: true, minLength: 3, maxLength: 500, placeholder: 'Cause' }), resp: inp({ maxLength: 160, placeholder: 'Responsable' }),
    cost: numIn('Incidence financière F', { step: 1 }), delay: numIn('Retard (jours)', { step: 1, max: 3650 }), fix: inp({ maxLength: 500, placeholder: 'Mesure corrective' }) };
  const form = canWrite && el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault();
    act(ctx, sb.from('btp_incidents').insert({ project_id: id, occurred_on: f.date.value, category: f.cat.value, cause: f.cause.value.trim(), responsible: f.resp.value.trim() || null, cost_impact: Math.round(num(f.cost.value)), delay_days: Math.round(num(f.delay.value)), corrective: f.fix.value.trim() || null }), 'Imprévu enregistré'); } },
    f.date, f.cat, f.cause, f.resp, f.cost, f.delay, f.fix, el('button', { type: 'submit', textContent: 'Déclarer' }));
  const open = r.data.filter((x) => x.status === 'valide');
  return el('div', {}, el('div', { className: 'kpis compact' }, kpi('Imprévus validés', String(open.length)), kpi('Incidence financière', fmt(open.reduce((a, x) => a + num(x.cost_impact), 0))), kpi('Retard cumulé', open.reduce((a, x) => a + num(x.delay_days), 0) + ' j')),
    section('Imprévus & retards', form, r.data.length ? table(['Date', 'Catégorie', 'Cause', 'Responsable', 'Coût', 'Jours', 'Mesure', 'Statut', ''], r.data.map((x) => el('tr', {}, el('td', { textContent: x.occurred_on }),
      el('td', { textContent: ICAT.find((k) => k[0] === x.category)?.[1] || x.category }), el('td', { textContent: x.cause }), el('td', { textContent: x.responsible || '' }), el('td', { className: 'r', textContent: fmt(x.cost_impact) }),
      el('td', { className: 'r', textContent: String(x.delay_days) }), el('td', { textContent: x.corrective || '' }), el('td', {}, tag(x.status === 'valide' ? 'approuve' : x.status === 'rejete' ? 'annule' : 'provisoire', INC[x.status])),
      el('td', {}, admin && x.status === 'ouvert' && [el('button', { className: 'ghost sm', textContent: 'Valider', onclick: () => act(ctx, sb.rpc('btp_incident_decide', { p_incident: x.id, p_status: 'valide' }), 'Imprévu validé') }),
        el('button', { className: 'ghost sm', textContent: 'Rejeter', onclick: () => act(ctx, sb.rpc('btp_incident_decide', { p_incident: x.id, p_status: 'rejete' })) })],
        admin && x.status === 'valide' && el('button', { className: 'ghost sm', textContent: 'Clore', onclick: () => act(ctx, sb.rpc('btp_incident_decide', { p_incident: x.id, p_status: 'clos' })) }))))) : empty('Aucun imprévu déclaré.', '✅')));
}
