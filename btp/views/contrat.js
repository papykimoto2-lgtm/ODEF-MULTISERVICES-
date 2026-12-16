import { el, num, fmt, select, toast, downloadCsv } from '../../js/ui.js';
import { section, empty, table, kpi, today } from './common.js';

const inp = (o) => el('input', o);
const numIn = (ph, o = {}) => inp({ type: 'number', step: 1, placeholder: ph, ariaLabel: ph, ...o });
const act = (ctx, p, ok) => p.then(({ error, data }) => (error ? ctx.fail(error) : (toast(typeof data === 'string' && data === 'en_attente' ? 'Validation requise : demande envoyée à la direction' : ok), ctx.reload())));
const tag = (cls, t) => el('span', { className: 'badge b-' + cls, textContent: t });
const AST = { brouillon: ['provisoire', 'Brouillon'], soumis: ['envoye', 'Soumis'], approuve: ['approuve', 'Approuvé'], refuse: ['annule', 'Refusé'] };
const OSK = [['demarrage', 'Démarrage'], ['arret', 'Arrêt'], ['reprise', 'Reprise'], ['modification', 'Modification (avenant)'], ['autre', 'Autre']];
const sgn = (n) => (num(n) > 0 ? '+' : '') + fmt(n);

// ---------- Avenants & ordres de service ----------
export async function avenantsPanel(ctx, id) {
  const { sb, canWrite, admin, pr } = ctx;
  const [am, os] = await Promise.all([
    sb.from('btp_amendments').select('*').eq('project_id', id).order('number'),
    sb.from('btp_service_orders').select('*').eq('project_id', id).order('number')
  ]);
  if (am.error || os.error) throw am.error || os.error;
  const ok = am.data.filter((x) => x.status === 'approuve');
  const plus = ok.reduce((a, x) => a + num(x.amount_delta), 0), days = ok.reduce((a, x) => a + num(x.days_delta), 0);
  const f = { title: inp({ required: true, minLength: 3, maxLength: 200, placeholder: 'Objet de l\'avenant', ariaLabel: 'Objet' }), reason: inp({ maxLength: 1000, placeholder: 'Motif', ariaLabel: 'Motif' }),
    amount: numIn('Montant HT ± F'), days: numIn('Délai ± jours', { min: -3650, max: 3650 }) };
  const form = canWrite && el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault();
    act(ctx, sb.from('btp_amendments').insert({ project_id: id, title: f.title.value.trim(), reason: f.reason.value.trim() || null, amount_delta: Math.round(num(f.amount.value)), days_delta: Math.round(num(f.days.value)) }), 'Avenant créé (brouillon)'); } },
    f.title, f.reason, f.amount, f.days, el('button', { type: 'submit', textContent: 'Créer' }));
  const decide = (x, approve) => {
    const note = approve ? null : prompt('Motif du refus (obligatoire)');
    if (!approve && note === null) return;
    act(ctx, sb.rpc('btp_amend_decide', { p_id: x.id, p_approve: approve, p_note: note }), approve ? 'Avenant approuvé : marché et délai révisés' : 'Avenant refusé');
  };
  const amendTable = am.data.length ? table(['N°', 'Objet', 'Motif', 'Montant HT', 'Délai', 'Statut', ''], am.data.map((x) => el('tr', {}, el('td', { textContent: 'AV' + x.number }), el('td', { textContent: x.title }), el('td', { textContent: x.reason || x.decision_note || '' }),
    el('td', { className: 'r', textContent: sgn(x.amount_delta) }), el('td', { className: 'r', textContent: (x.days_delta > 0 ? '+' : '') + x.days_delta + ' j' }), el('td', {}, tag(...AST[x.status])),
    el('td', {}, canWrite && x.status === 'brouillon' && [el('button', { className: 'ghost sm', textContent: 'Soumettre', onclick: () => act(ctx, sb.rpc('btp_amend_submit', { p_id: x.id }), 'Avenant soumis') }),
      el('button', { className: 'ghost sm', textContent: 'Supprimer', onclick: () => confirm('Supprimer ce brouillon ?') && act(ctx, sb.from('btp_amendments').delete().eq('id', x.id), 'Brouillon supprimé') })],
      admin && x.status === 'soumis' && [el('button', { className: 'ghost sm', textContent: 'Approuver', onclick: () => decide(x, true) }), el('button', { className: 'ghost sm', textContent: 'Refuser', onclick: () => decide(x, false) })])))) : empty('Aucun avenant.', '📑');

  const g = { kind: select(OSK, 'autre'), on: inp({ type: 'date', value: today(), required: true, ariaLabel: 'Date d\'effet' }), desc: inp({ required: true, minLength: 3, maxLength: 1000, placeholder: 'Objet de l\'ordre de service', ariaLabel: 'Objet de l\'OS' }),
    am: select([['', '— avenant lié —'], ...ok.map((x) => [x.id, `AV${x.number} · ${x.title}`])], '') };
  const osForm = canWrite && el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault();
    act(ctx, sb.rpc('btp_os_issue', { p_project: id, p_kind: g.kind.value, p_effective: g.on.value, p_description: g.desc.value.trim(), p_amendment: g.am.value || null }), 'Ordre de service émis'); } },
    g.kind, g.on, g.desc, g.am, el('button', { type: 'submit', textContent: 'Émettre' }));
  const osTable = os.data.length ? table(['N°', 'Type', 'Émis le', 'Effet', 'Objet', 'Avenant', 'Accusé de réception', ''], os.data.map((x) => el('tr', {}, el('td', { textContent: 'OS' + String(x.number).padStart(2, '0') }),
    el('td', { textContent: OSK.find((k) => k[0] === x.kind)?.[1] || x.kind }), el('td', { textContent: x.issued_on }), el('td', { textContent: x.effective_on }), el('td', { textContent: x.description }),
    el('td', { textContent: x.amendment_id ? 'AV' + (am.data.find((a) => a.id === x.amendment_id)?.number ?? '') : '' }), el('td', { textContent: x.notified_on || 'En attente' }),
    el('td', {}, canWrite && !x.notified_on && el('button', { className: 'ghost sm', textContent: 'Accuser réception', onclick: () => act(ctx, sb.rpc('btp_os_notify', { p_id: x.id }), 'Accusé enregistré') }))))) : empty('Aucun ordre de service.', '📜');

  return el('div', {},
    el('div', { className: 'kpis compact' }, kpi('Marché révisé HT', fmt(pr?.contract_amount)), kpi('Avenants approuvés', sgn(plus)), kpi('Délai ajouté', (days > 0 ? '+' : '') + days + ' j'), kpi('En attente', String(am.data.filter((x) => x.status === 'soumis').length))),
    section('Avenants', form, amendTable), section('Ordres de service', osForm, osTable));
}

// ---------- DPGF ----------
export async function dpgfPanel(ctx, id) {
  const { sb, pr } = ctx;
  const r = await sb.from('btp_dpgf').select('*').eq('project_id', id).order('lot_sort').order('lot_code').order('sort').order('code').limit(5000);
  if (r.error) throw r.error;
  if (!r.data.length) return section('DPGF', empty('Aucun ouvrage : saisir le DQE d\'abord.', '🧱'));
  const lots = [...new Set(r.data.map((x) => x.lot_code))].map((c) => ({ code: c, name: r.data.find((x) => x.lot_code === c).lot_name, rows: r.data.filter((x) => x.lot_code === c) }));
  const total = r.data.reduce((a, x) => a + num(x.amount), 0);
  const csv = () => downloadCsv([['Lot', 'Code', 'Désignation', 'Unité', 'Quantité', 'Prix unitaire HT', 'Montant HT'], ...r.data.map((x) => [x.lot_code + ' ' + x.lot_name, x.code, x.designation, x.unit, x.qty, x.unit_price, x.amount]), ['', '', 'TOTAL HT', '', '', '', total]], `DPGF-${pr?.code || id}.csv`);
  const rows = lots.flatMap((l) => [el('tr', { className: 'sub' }, el('td', { colSpan: 6, textContent: `${l.code} · ${l.name}` }), el('td', { className: 'r', textContent: fmt(l.rows.reduce((a, x) => a + num(x.amount), 0)) })),
    ...l.rows.map((x) => el('tr', {}, el('td', { textContent: x.code }), el('td', { colSpan: 2, textContent: x.designation }), el('td', { textContent: x.unit }), el('td', { className: 'r', textContent: String(x.qty) }), el('td', { className: 'r', textContent: fmt(x.unit_price) }), el('td', { className: 'r', textContent: fmt(x.amount) })))]);
  return section('Décomposition du prix global et forfaitaire (DPGF)', el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: csv }), el('button', { className: 'ghost', textContent: 'Imprimer / PDF', onclick: () => window.print() })),
    table(['Code', 'Désignation', '', 'Unité', 'Qté', 'PU HT', 'Montant HT'], [...rows, el('tr', {}, el('th', { colSpan: 6, textContent: 'TOTAL HT' }), el('th', { className: 'r', textContent: fmt(total) }))]),
    el('p', { className: 'muted', textContent: `Marché révisé (avenants inclus) : ${fmt(pr?.contract_amount)} · Écart avec le DPGF : ${fmt(num(pr?.contract_amount) - total)}` }));
}
