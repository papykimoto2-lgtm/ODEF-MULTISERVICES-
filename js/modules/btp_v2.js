// BTP v2 : situations de travaux, sous-traitance, journal, planning, réception. Panneaux chargés à la demande depuis btp.js.
import { el, num, fmt, field, today, toast, select, tidy } from '../ui.js';

const SIT = { brouillon: 'Brouillon', validee: 'Validée', facturee: 'Facturée', annulee: 'Annulée' };
const SUB = { brouillon: 'Brouillon', actif: 'Actif', solde: 'Soldé', resilie: 'Résilié' };
const WEATHER = [['soleil', 'Soleil'], ['nuageux', 'Nuageux'], ['pluie', 'Pluie'], ['orage', 'Orage'], ['autre', 'Autre']];
const RECEPTION = { aucune: 'Pas de réception', pv_signe: 'PV signé sans réserve', reserves: 'Réception avec réserves', levee: 'Réserves levées' };

export async function loadProject(sb, id) {
  const [p, f, ph] = await Promise.all([
    sb.from('btp_projects').select('*').eq('id', id).single(),
    sb.from('btp_finance_view').select('*').eq('project_id', id).single(),
    sb.from('btp_phases').select('*').eq('project_id', id).order('sort')
  ]);
  const err = p.error || f.error || ph.error;
  if (err) throw err;
  return { pr: p.data, fin: f.data, phases: ph.data };
}

export function financeKpis(pr, fin) {
  const k = (l, v, bad) => el('div', { className: 'kpi' + (bad ? ' bad' : '') }, el('small', { textContent: l }), el('b', { textContent: v }));
  return el('div', { className: 'kpis' },
    k('Marché HT', fmt(pr.contract_amount)), k('Facturé HT', fmt(fin.billed_ht)), k('Retenue tenue', fmt(fin.retention_held)),
    k('Marge réelle', fmt(fin.margin_actual), num(fin.margin_actual) < 0), k('Marge prévue', fmt(fin.margin_forecast), num(fin.margin_forecast) < 0));
}

export async function situationsPanel({ sb, canWrite, level, fail, reload, pr, phases, fin }) {
  const { data: sits, error } = await sb.from('btp_situations').select('*').eq('project_id', pr.id).order('seq', { ascending: false });
  if (error) throw error;
  const lines = sits.length ? (await sb.from('btp_situation_lines').select('*').in('situation_id', sits.map((s) => s.id))).data || [] : [];
  const { data: ts } = await sb.from('tenant_settings').select('btp_retention_rate').maybeSingle();
  const rate = pr.retention_rate ?? ts?.btp_retention_rate ?? 0;
  const locked = sits.some((s) => s.status !== 'annulee');
  const hasDraft = sits.some((s) => s.status === 'brouillon');
  const act = (label, fn, cls = 'ghost sm') => el('button', { className: cls, textContent: label, onclick: async () => { const { error: e } = await fn(); e ? fail(e) : (toast('OK'), reload()); } });

  // Marché et répartition par phase
  const contract = el('input', { type: 'number', min: 0, step: 1, value: pr.contract_amount, disabled: !canWrite || locked || level !== 'admin' });
  const amounts = phases.map((x) => ({ x, i: el('input', { type: 'number', min: 0, step: 1, value: x.amount, disabled: !canWrite || locked }) }));
  const sum = () => amounts.reduce((s, a) => s + num(a.i.value), 0);
  const sumOut = el('output', { textContent: `Réparti : ${fmt(sum())} / ${fmt(pr.contract_amount)}` });
  amounts.forEach((a) => { a.i.oninput = () => { sumOut.textContent = `Réparti : ${fmt(sum())} / ${fmt(pr.contract_amount)}`; }; });
  const setup = el('div', { className: 'form' },
    el('h3', { textContent: 'Marché et répartition par phase' }),
    level === 'admin' && !pr.quote_id && field('Montant du marché HT (F)', contract),
    level === 'admin' && !pr.quote_id && canWrite && !locked && el('button', { className: 'ghost sm', textContent: 'Enregistrer le marché', onclick: async () => {
      const { error: e } = await sb.rpc('btp_set_contract', { p_project: pr.id, p_amount: num(contract.value) }); e ? fail(e) : (toast('Marché enregistré'), reload()); } }),
    ...amounts.map((a) => field(a.x.name, a.i)), sumOut,
    canWrite && !locked && el('button', { textContent: 'Enregistrer la répartition', onclick: async () => {
      const { error: e } = await sb.rpc('btp_set_phase_amounts', { p_project: pr.id, p_amounts: amounts.map((a) => ({ phase_id: a.x.id, amount: num(a.i.value) })) });
      e ? fail(e) : (toast('Répartition enregistrée'), reload()); } }),
    locked && el('small', { className: 'muted', textContent: 'Verrouillé : des situations existent.' }));

  // Taux de retenue (surcharge chantier, administrateur)
  const rateIn = el('input', { type: 'number', min: 0, max: 20, step: 0.5, value: pr.retention_rate ?? '', placeholder: String(rate), disabled: level !== 'admin' });
  const rateBox = el('div', { className: 'inline' }, el('span', { textContent: `Retenue de garantie appliquée : ${rate} %${pr.retention_rate == null ? ' (taux par défaut)' : ' (chantier)'}` }),
    level === 'admin' && el('label', {}, 'Taux chantier % ', rateIn),
    level === 'admin' && el('button', { className: 'ghost sm', textContent: 'Appliquer', onclick: async () => {
      const { error: e } = await sb.from('btp_projects').update({ retention_rate: rateIn.value === '' ? null : num(rateIn.value) }).eq('id', pr.id); e ? fail(e) : (toast('Taux mis à jour'), reload()); } }));

  // Nouvelle situation
  const pcts = phases.filter((x) => num(x.amount) > 0).map((x) => {
    const prev = Math.max(0, ...lines.filter((l) => l.phase_id === x.id && sits.find((s) => s.id === l.situation_id && ['validee', 'facturee'].includes(s.status))).map((l) => num(l.cum_pct)));
    return { x, prev, i: el('input', { type: 'number', min: prev, max: 100, step: 1, value: prev }) };
  });
  const dateIn = el('input', { type: 'date', value: today() });
  const newForm = canWrite && pr.status === 'en_cours' && num(pr.contract_amount) > 0 && pcts.length && !hasDraft && el('form', { className: 'form', onsubmit: async (e) => {
    e.preventDefault();
    const { error: er } = await sb.rpc('btp_create_situation', { p_project: pr.id, p_date: dateIn.value || null, p_pcts: pcts.map((p) => ({ phase_id: p.x.id, cum_pct: num(p.i.value) })) });
    er ? fail(er) : (toast('Situation créée'), reload());
  } }, el('h3', { textContent: 'Nouvelle situation (avancement cumulé par phase)' }), field('Date', dateIn),
    ...pcts.map((p) => field(`${p.x.name} — marché ${fmt(p.x.amount)} (déjà ${p.prev} %)`, p.i)), el('button', { type: 'submit', textContent: 'Créer la situation' }));

  const rows = sits.map((s) => {
    const ttcNote = `HT ${fmt(s.total_ht)} · retenue ${s.retention_rate} % = ${fmt(s.retention)} · net HT à régler ${fmt(num(s.total_ht) - num(s.retention))}`;
    return el('div', { className: 'row static' },
      el('strong', { textContent: `Situation n° ${s.seq} — ${s.situation_date} — ${SIT[s.status]}` }), el('small', { textContent: ttcNote }),
      el('div', { className: 'actions' },
        canWrite && s.status === 'brouillon' && act('Valider', () => sb.rpc('btp_validate_situation', { p_id: s.id })),
        canWrite && s.status === 'validee' && act('Facturer', () => sb.rpc('btp_invoice_situation', { p_id: s.id })),
        canWrite && ['brouillon', 'validee'].includes(s.status) && act('Annuler', () => sb.rpc('btp_cancel_situation', { p_id: s.id }))));
  });
  const wrap = tidy(el('div'));
  wrap.replaceChildren(rateBox, el('h3', { textContent: 'Situations de travaux' }), rows.length ? el('div', { className: 'list' }, rows) : el('p', { textContent: 'Aucune situation.' }), newForm, setup,
    el('p', { className: 'muted', textContent: 'La retenue de garantie reste à encaisser (créance client) jusqu\'à sa levée ; la facture porte le montant HT complet de la situation (compte 705).' }));
  return wrap;
}

export async function subcontractPanel({ sb, canWrite, fail, reload, pr }) {
  const [c, pay, pa] = await Promise.all([
    sb.from('btp_subcontracts').select('*').eq('project_id', pr.id).order('created_at', { ascending: false }),
    sb.from('btp_sub_payments').select('*').order('pay_date', { ascending: false }).limit(500),
    sb.from('parties').select('id, name, roles').eq('active', true).order('name').limit(500)
  ]);
  if (c.error) throw c.error;
  const names = new Map((pa.data || []).map((p) => [p.id, p.name]));
  const suppliers = (pa.data || []).filter((p) => (p.roles || []).includes('fournisseur'));
  const paidOf = (id) => (pay.data || []).filter((x) => x.subcontract_id === id).reduce((s, x) => s + num(x.amount), 0);
  const act = (label, fn, cls = 'ghost sm') => el('button', { className: cls, textContent: label, onclick: async () => { const { error: e } = await fn(); e ? fail(e) : (toast('OK'), reload()); } });
  const rows = c.data.map((s) => {
    const paid = paidOf(s.id), amt = el('input', { type: 'number', min: 1, step: 1, placeholder: 'Montant F', style: 'width:9rem' });
    return el('div', { className: 'row static' },
      el('strong', { textContent: `${names.get(s.party_id) || 'Sous-traitant'} — ${s.scope} — ${SUB[s.status]}` }),
      el('small', { textContent: `Contrat ${fmt(s.amount)} · payé ${fmt(paid)} · reste ${fmt(num(s.amount) - paid)}` }),
      el('div', { className: 'bar' }, el('i', { style: `width:${Math.min(100, Math.round(100 * paid / Math.max(1, num(s.amount))))}%` })),
      canWrite && el('div', { className: 'actions' },
        s.status === 'brouillon' && act('Activer', () => sb.rpc('btp_set_subcontract_status', { p_id: s.id, p_status: 'actif' })),
        ['brouillon', 'actif'].includes(s.status) && act('Résilier', () => sb.rpc('btp_set_subcontract_status', { p_id: s.id, p_status: 'resilie' })),
        s.status === 'brouillon' && act('Supprimer', () => sb.from('btp_subcontracts').delete().eq('id', s.id)),
        s.status === 'actif' && amt, s.status === 'actif' && act('Payer', () => sb.rpc('btp_pay_subcontract', { p_id: s.id, p_amount: num(amt.value), p_date: today(), p_label: '' }), 'sm')));
  });
  const f = { party: select([['', '— Sous-traitant —'], ...suppliers.map((p) => [p.id, p.name])], ''), scope: el('input', { required: true, minLength: 2, maxLength: 300, placeholder: 'Lot / périmètre' }), amount: el('input', { type: 'number', min: 1, step: 1, required: true, placeholder: 'Montant contrat F' }) };
  const form = canWrite && el('form', { className: 'inline', onsubmit: async (e) => {
    e.preventDefault();
    if (!f.party.value) return fail({ message: 'Choisir un sous-traitant (tiers « fournisseur »)' });
    const { error } = await sb.from('btp_subcontracts').insert({ project_id: pr.id, party_id: f.party.value, scope: f.scope.value.trim(), amount: num(f.amount.value) });
    error ? fail(error) : (toast('Contrat créé'), reload());
  } }, f.party, f.scope, f.amount, el('button', { type: 'submit', textContent: 'Ajouter' }));
  const wrap = tidy(el('div'));
  wrap.replaceChildren(el('h3', { textContent: 'Sous-traitants' }), form, rows.length ? el('div', { className: 'list' }, rows) : el('p', { textContent: 'Aucun contrat de sous-traitance.' }),
    el('p', { className: 'muted', textContent: 'L\'activation vérifie le plafond du budget chantier ; chaque paiement crée une dépense « sous-traitance ».' }));
  return wrap;
}

export async function logPanel({ sb, canWrite, fail, reload, pr }) {
  const { data, error } = await sb.from('btp_site_log').select('*').eq('project_id', pr.id).order('log_date', { ascending: false }).limit(60);
  if (error) throw error;
  const f = { d: el('input', { type: 'date', value: today(), required: true }), w: select(WEATHER, 'soleil'), n: el('input', { type: 'number', min: 0, max: 5000, value: 0, style: 'width:6rem' }),
    t: el('textarea', { rows: 2, maxLength: 2000, placeholder: 'Travaux réalisés' }), i: el('textarea', { rows: 2, maxLength: 2000, placeholder: 'Incidents / observations' }) };
  const form = canWrite && el('form', { className: 'form', onsubmit: async (e) => {
    e.preventDefault();
    const { error: er } = await sb.from('btp_site_log').insert({ project_id: pr.id, log_date: f.d.value, weather: f.w.value, workers: num(f.n.value), work_done: f.t.value.trim() || null, incidents: f.i.value.trim() || null });
    er ? fail(er.code === '23505' ? { message: 'Un journal existe déjà pour cette date' } : er) : (toast('Journal enregistré'), reload());
  } }, el('h3', { textContent: 'Journal du jour' }), field('Date', f.d), field('Météo', f.w), field('Effectif présent', f.n), field('Travaux', f.t), field('Incidents', f.i), el('button', { type: 'submit', textContent: 'Enregistrer' }));
  const wrap = tidy(el('div'));
  wrap.replaceChildren(form, el('h3', { textContent: 'Historique' }), data.length ? el('div', { className: 'list' }, data.map((x) => el('div', { className: 'row static' },
    el('strong', { textContent: `${x.log_date} · ${(WEATHER.find((w) => w[0] === x.weather) || [, x.weather])[1]} · ${x.workers} pers.` }),
    x.work_done && el('small', { textContent: x.work_done }), x.incidents && el('small', { className: 'bad', textContent: '⚠ ' + x.incidents })))) : el('p', { textContent: 'Aucune entrée.' }));
  return wrap;
}

export function planningPanel({ sb, canWrite, fail, reload, phases, pr }) {
  const late = (x) => pr.status === 'en_cours' && x.end_date && x.end_date < today() && x.progress < 100;
  const rows = phases.map((x) => {
    const s = el('input', { type: 'date', value: x.start_date || '', disabled: !canWrite }), e = el('input', { type: 'date', value: x.end_date || '', disabled: !canWrite });
    const save = async () => { const { error } = await sb.from('btp_phases').update({ start_date: s.value || null, end_date: e.value || null }).eq('id', x.id); error ? fail(error) : (toast('Planning mis à jour'), reload()); };
    s.onchange = e.onchange = save;
    return el('tr', { className: late(x) ? 'late' : '' }, el('td', { textContent: x.name }), el('td', {}, s), el('td', {}, e), el('td', { className: 'r', textContent: x.progress + ' %' }),
      el('td', { textContent: late(x) ? '⚠ En retard' : x.progress >= 100 ? 'Terminé' : '' }));
  });
  const wrap = tidy(el('div'));
  wrap.replaceChildren(el('h3', { textContent: 'Planning par phase' }), el('div', { className: 'table-wrap' }, el('table', {},
    el('thead', {}, el('tr', {}, ...['Phase', 'Début', 'Fin prévue', 'Avancement', 'Alerte'].map((h) => el('th', { textContent: h })))), el('tbody', {}, rows))),
    el('p', { className: 'muted', textContent: 'Les phases en retard remontent au cockpit DG.' }));
  return wrap;
}

export async function receptionPanel({ sb, canWrite, fail, reload, pr, fin }) {
  const { data: res, error } = await sb.from('btp_reserves').select('*').eq('project_id', pr.id).order('created_at', { ascending: false });
  if (error) throw error;
  const d = el('input', { type: 'date', value: today(), max: today() }), r = el('input', { type: 'date', value: '' });
  const recv = canWrite && !pr.reception_date && ['en_cours', 'termine'].includes(pr.status) && el('form', { className: 'form', onsubmit: async (e) => {
    e.preventDefault();
    const { error: er } = await sb.rpc('btp_receive_project', { p_project: pr.id, p_date: d.value, p_release: r.value || null });
    er ? fail(er) : (toast('Réception prononcée'), reload());
  } }, el('h3', { textContent: 'Prononcer la réception' }), field('Date de réception', d), field('Date de levée de la retenue de garantie', r),
    el('button', { type: 'submit', textContent: 'Prononcer la réception' }), el('small', { className: 'muted', textContent: 'Exige 100 % d\'avancement sur les phases du marché.' }));
  const lbl = el('input', { required: true, minLength: 2, maxLength: 300, placeholder: 'Réserve' }), loc = el('input', { maxLength: 160, placeholder: 'Localisation' }), due = el('input', { type: 'date' });
  const add = canWrite && el('form', { className: 'inline', onsubmit: async (e) => {
    e.preventDefault();
    const { error: er } = await sb.rpc('btp_add_reserve', { p_project: pr.id, p_label: lbl.value.trim(), p_location: loc.value.trim(), p_due: due.value || null });
    er ? fail(er) : (toast('Réserve ajoutée'), reload());
  } }, lbl, loc, due, el('button', { type: 'submit', textContent: 'Ajouter' }));
  const rows = res.map((x) => el('div', { className: 'row static' }, el('strong', { textContent: `${x.status === 'ouverte' ? '● ' : '✓ '}${x.label}` }),
    el('small', { textContent: `${x.location || '—'}${x.due_date ? ' · échéance ' + x.due_date : ''}${x.lifted_on ? ' · levée le ' + x.lifted_on : ''}` }),
    canWrite && x.status === 'ouverte' && el('button', { className: 'ghost sm', textContent: 'Lever', onclick: async () => { const { error: er } = await sb.rpc('btp_lift_reserve', { p_id: x.id }); er ? fail(er) : reload(); } })));
  const releasable = ['pv_signe', 'levee'].includes(pr.reception_status) && (!pr.retention_release_date || pr.retention_release_date <= today());
  const wrap = tidy(el('div'));
  wrap.replaceChildren(el('h3', { textContent: 'Réception' }), el('p', { textContent: `${RECEPTION[pr.reception_status]}${pr.reception_date ? ' — ' + pr.reception_date : ''}` }),
    num(fin.retention_held) > 0 && el('p', { textContent: `Retenue de garantie tenue : ${fmt(fin.retention_held)}${pr.retention_release_date ? ' · levée prévue le ' + pr.retention_release_date : ''} — ${releasable ? 'exigible : encaisser via Facturation > règlements' : 'non exigible'}` }),
    recv, el('h3', { textContent: 'Réserves' }), add, rows.length ? el('div', { className: 'list' }, rows) : el('p', { textContent: 'Aucune réserve.' }));
  return wrap;
}
