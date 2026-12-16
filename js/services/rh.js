import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';

const RANK = { owner: 4, admin: 3, manager: 2, user: 1 };
const CT = [['cdi', 'CDI'], ['cdd', 'CDD'], ['journalier', 'Journalier'], ['stage', 'Stage'], ['prestataire', 'Prestataire']];
const LK = [['annuel', 'Congé annuel'], ['maladie', 'Maladie'], ['maternite', 'Maternité'], ['sans_solde', 'Sans solde'], ['autre', 'Autre']];
const AS = [['present', 'Présent'], ['absent', 'Absent'], ['retard', 'Retard'], ['mission', 'Mission']];
const LS = { demande: 'En attente', approuve: 'Approuvé', refuse: 'Refusé', annule: 'Annulé' };
const PK = [['prime', 'Prime'], ['indemnite', 'Indemnité'], ['retenue', 'Retenue'], ['avance', 'Avance (remboursement)'], ['retenue_legale', 'Retenue légale (saisie validée)']];
const mon = (d) => d.slice(0, 7) + '-01';

export async function mount(root, { sb, role }) {
  const rank = RANK[role] || 1;
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' }); root.replaceChildren(tabs, body);
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { error } = await p; error ? fail(error) : (toast(ok), after()); };
  const tbl = (h, rows) => el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...h.map((x) => el('th', { textContent: x })))), el('tbody', {}, rows.map((r) => el('tr', {}, ...r.map((v) => el('td', { textContent: String(v ?? '') })))))));
  const kpi = (l, v, bad) => el('div', { className: 'kpi' + (bad ? ' bad' : '') }, el('small', { textContent: l }), el('b', { textContent: v }));
  const go = (k) => tabs.replaceChildren(...(rank >= 2 ? [['pers', 'Personnel', people], ['pres', 'Présences', attendance], ['cg', 'Congés', leaves], rank >= 3 && ['paie', 'Paie', payroll], rank >= 4 && ['par', 'Paramètres', settings]] : [['cg', 'Mes congés', leaves]])
    .filter(Boolean).map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const emps = async () => (await sb.from('hr_employee_view').select('*').neq('status', 'sorti').order('full_name').limit(500)).data || [];

  // ---------- Personnel ----------
  async function people() {
    go('pers'); const { data, error } = await sb.from('hr_employee_view').select('*').order('full_name').limit(500); if (error) return fail(error);
    body.replaceChildren(el('div', { className: 'kpis' }, kpi('Effectif actif', String(data.filter((e) => e.status === 'actif').length)), kpi('Contrats à échéance (30 j)', String(data.filter((e) => e.contract_expiring).length), data.some((e) => e.contract_expiring))),
      el('div', { className: 'bar-top' }, el('span'), rank >= 3 && el('button', { textContent: '+ Employé', onclick: () => empForm(null) })),
      el('div', { className: 'list' }, data.map((e) => el('button', { className: 'row' + (e.contract_expiring ? ' lowrow' : ''), onclick: () => emp(e) }, el('strong', { textContent: `${e.matricule} · ${e.full_name}` }),
        el('small', { textContent: `${e.position || '—'} · ${e.pole || 'transverse'} · ${e.contract_type}${e.end_date ? ' → ' + e.end_date : ''} · ${e.status}${e.contract_expiring ? ' ⚠' : ''}` })))),
      rank >= 3 && el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Matricule', 'Nom', 'Fonction', 'Activité', 'Contrat', 'Embauche', 'Fin', 'Statut'], ...data.map((e) => [e.matricule, e.full_name, e.position ?? '', e.pole ?? '', e.contract_type, e.hire_date, e.end_date ?? '', e.status])], 'personnel.csv') }));
  }

  async function empForm(e) {
    const { data: mods } = await sb.from('tenant_modules').select('module_code'); const { data: users } = await sb.from('profiles').select('id,full_name,role').eq('active', true);
    const f = { n: el('input', { value: e?.full_name || '', required: true, minLength: 2, maxLength: 160 }), b: el('input', { type: 'date', value: e?.birth_date || '' }), ph: el('input', { value: e?.phone || '', maxLength: 30 }), em: el('input', { type: 'email', value: e?.email || '', maxLength: 160 }),
      ad: el('input', { value: e?.address || '', maxLength: 300 }), ec: el('input', { value: e?.emergency_contact || '', maxLength: 200 }), po: el('input', { value: e?.position || '', maxLength: 120 }),
      pole: select([['', '— Transverse —'], ...(mods || []).map((m) => [m.module_code, m.module_code])], e?.pole || ''), ct: select(CT, e?.contract_type || 'cdi'), h: el('input', { type: 'date', value: e?.hire_date || today(), required: true }), en: el('input', { type: 'date', value: e?.end_date || '' }),
      st: select([['actif', 'Actif'], ['suspendu', 'Suspendu'], ['sorti', 'Sorti']], e?.status || 'actif'), pr: select([['', '— Aucun compte —'], ...(users || []).map((u) => [u.id, u.full_name || u.role])], e?.profile_id || '') };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault();
      const row = { full_name: f.n.value.trim(), birth_date: f.b.value || null, phone: f.ph.value.trim() || null, email: f.em.value.trim() || null, address: f.ad.value.trim() || null, emergency_contact: f.ec.value.trim() || null, position: f.po.value.trim() || null,
        pole: f.pole.value || null, contract_type: f.ct.value, hire_date: f.h.value, end_date: f.en.value || null, status: f.st.value, profile_id: f.pr.value || null };
      act(e ? sb.from('hr_employees').update(row).eq('id', e.id) : sb.from('hr_employees').insert(row), 'Enregistré', people); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Personnel', onclick: people }), el('h2', { textContent: e ? 'Modifier ' + e.matricule : 'Nouvel employé' }),
      el('div', { className: 'grid3' }, field('Nom complet', f.n), field('Naissance', f.b), field('Téléphone', f.ph)), el('div', { className: 'grid3' }, field('Email', f.em), field('Adresse', f.ad), field('Contact d\'urgence', f.ec)),
      el('div', { className: 'grid3' }, field('Fonction', f.po), field('Activité d\'affectation', f.pole), field('Compte utilisateur', f.pr)), el('div', { className: 'grid3' }, field('Contrat', f.ct), field('Embauche', f.h), field('Fin de contrat', f.en)), field('Statut', f.st),
      el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  async function emp(e) {
    const [{ data: asg }, ev, pp, lv] = await Promise.all([sb.from('hr_assignments').select('*').eq('employee_id', e.id).order('start_date', { ascending: false }),
      rank >= 3 ? sb.from('hr_evaluations').select('*').eq('employee_id', e.id).order('created_at', { ascending: false }) : { data: [] }, rank >= 3 ? sb.from('hr_pay_profiles').select('*').eq('employee_id', e.id).maybeSingle() : { data: null },
      sb.from('hr_leaves').select('*').eq('employee_id', e.id).eq('status', 'approuve').gte('start_date', new Date().getFullYear() + '-01-01')]);
    const a = { t: el('input', { required: true, minLength: 2, maxLength: 160, placeholder: 'Mission / affectation' }), s: el('input', { type: 'date', value: today(), required: true }), e: el('input', { type: 'date' }) };
    const v = { p: el('input', { required: true, pattern: '[0-9]{4}(-S[12]|-T[1-4]|-[0-9]{2})?', placeholder: '2026-S1', maxLength: 10 }), s: el('input', { type: 'number', min: 1, max: 5, value: 3, required: true }), g: el('input', { maxLength: 1000, placeholder: 'Points forts' }), i: el('input', { maxLength: 1000, placeholder: 'À améliorer' }) };
    const pay = { b: el('input', { type: 'number', min: 0, step: 1000, value: pp.data?.base_salary || 0 }), m: select([['especes', 'Espèces'], ['virement', 'Virement'], ['mobile_money', 'Mobile money']], pp.data?.pay_method || 'especes'), r: el('input', { value: pp.data?.pay_ref || '', maxLength: 60 }), n: el('input', { value: pp.data?.social_no || '', maxLength: 40 }) };
    const taken = (lv.data || []).reduce((s, x) => s + x.days, 0);
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Personnel', onclick: people }), el('h2', { textContent: `${e.matricule} · ${e.full_name}` }),
      el('p', { textContent: `${e.position || '—'} · ${e.pole || 'transverse'} · ${e.contract_type} · embauché le ${e.hire_date}${e.end_date ? ' · fin ' + e.end_date : ''} · ${e.status}` }), el('p', { className: 'muted', textContent: [e.phone, e.email, e.address].filter(Boolean).join(' · ') }),
      el('p', { textContent: `Congés approuvés cette année : ${taken} jour(s).` }), rank >= 3 && el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => empForm(e) }),
      el('h3', { textContent: 'Affectations & missions' }),
      el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.from('hr_assignments').insert({ employee_id: e.id, title: a.t.value.trim(), pole: e.pole, start_date: a.s.value, end_date: a.e.value || null }), 'Affectation ajoutée', () => emp(e)); } },
        el('div', { className: 'grid3' }, field('Intitulé', a.t), field('Début', a.s), field('Fin', a.e)), el('button', { type: 'submit', textContent: 'Ajouter' })),
      tbl(['Mission', 'Début', 'Fin'], (asg || []).map((x) => [x.title, x.start_date, x.end_date || 'en cours'])),
      rank >= 3 && el('h3', { textContent: 'Rémunération (confidentiel)' }),
      rank >= 3 && el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.rpc('hr_set_pay_profile', { p_employee: e.id, p_base: num(pay.b.value), p_method: pay.m.value, p_ref: pay.r.value.trim(), p_social_no: pay.n.value.trim() }), 'Profil de paie enregistré', () => emp(e)); } },
        el('div', { className: 'grid3' }, field('Salaire de base mensuel', pay.b), field('Mode de paiement', pay.m), field('Référence (n° mobile / RIB)', pay.r)), field('N° sécurité sociale', pay.n), el('button', { type: 'submit', textContent: 'Enregistrer' })),
      rank >= 3 && el('h3', { textContent: 'Évaluations' }),
      rank >= 3 && el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.from('hr_evaluations').insert({ employee_id: e.id, period: v.p.value.trim(), score: num(v.s.value), strengths: v.g.value.trim() || null, improvements: v.i.value.trim() || null }), 'Évaluation ajoutée', () => emp(e)); } },
        el('div', { className: 'grid3' }, field('Période', v.p), field('Note (1-5)', v.s)), field('Points forts', v.g), field('Axes d\'amélioration', v.i), el('button', { type: 'submit', textContent: 'Ajouter' })),
      rank >= 3 && tbl(['Période', 'Note', 'Points forts', 'À améliorer'], (ev.data || []).map((x) => [x.period, x.score, x.strengths, x.improvements])));
  }

  // ---------- Présences ----------
  async function attendance() {
    go('pres'); const day = el('input', { type: 'date', value: today(), max: today() }); const out = el('div');
    const draw = async () => { const [list, { data: rec }, { data: lv }] = await Promise.all([emps(), sb.from('hr_attendance').select('*').eq('day', day.value), sb.from('hr_leaves').select('employee_id').eq('status', 'approuve').lte('start_date', day.value).gte('end_date', day.value)]);
      const by = new Map((rec || []).map((r) => [r.employee_id, r])); const onLeave = new Set((lv || []).map((x) => x.employee_id));
      out.replaceChildren(...list.filter((x) => x.status === 'actif').map((x) => { const r = by.get(x.id) || {}; const st = select([['', '—'], ...AS], r.status || ''); const h = el('input', { type: 'number', min: 0, max: 24, step: 0.5, value: r.hours ?? 8, title: 'Heures' }); const o = el('input', { type: 'number', min: 0, max: 16, step: 0.5, value: r.overtime ?? 0, title: 'Heures sup.' });
        return el('div', { className: 'row' }, el('strong', { textContent: `${x.full_name}${onLeave.has(x.id) ? ' · en congé' : ''}` }), el('div', { className: 'actions' }, st, h, o,
          el('button', { className: 'ghost sm', textContent: 'OK', onclick: () => st.value ? act(sb.rpc('hr_mark', { p_employee: x.id, p_day: day.value, p_status: st.value, p_hours: num(h.value), p_overtime: num(o.value) }), 'Enregistré', () => {}) : fail({ message: 'Choisir un statut' }) }))); })); };
    day.onchange = draw; body.replaceChildren(el('div', { className: 'actions' }, field('Jour', day)), el('small', { className: 'muted', textContent: 'Statut · heures travaillées · heures supplémentaires. Fenêtre de saisie : 62 jours.' }), out); draw();
  }

  // ---------- Congés ----------
  async function leaves() {
    go('cg'); const { data } = await sb.from('hr_leaves').select('*, emp:hr_employees(full_name)').order('created_at', { ascending: false }).limit(200); const list = rank >= 2 ? await emps() : [];
    const f = { e: rank >= 2 ? select(list.map((x) => [x.id, x.full_name]), '') : null, k: select(LK, 'annuel'), s: el('input', { type: 'date', value: today(), required: true }), en: el('input', { type: 'date', value: today(), required: true }), r: el('input', { maxLength: 500, placeholder: 'Motif' }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.rpc('hr_request_leave', { p_employee: f.e ? f.e.value : null, p_kind: f.k.value, p_start: f.s.value, p_end: f.en.value, p_reason: f.r.value.trim() }), 'Demande envoyée', leaves); } },
      el('h3', { textContent: 'Nouvelle demande' }), el('div', { className: 'grid3' }, f.e && field('Employé', f.e), field('Type', f.k), field('Du', f.s)), el('div', { className: 'grid3' }, field('Au', f.en), field('Motif', f.r)), el('button', { type: 'submit', textContent: 'Demander' })),
      el('div', { className: 'list' }, (data || []).map((x) => el('div', { className: 'row' }, el('strong', { textContent: `${x.emp?.full_name || ''} · ${x.kind} · ${x.start_date} → ${x.end_date} (${x.days} j)` }), el('small', { textContent: `${LS[x.status]}${x.reason ? ' · ' + x.reason : ''}${x.decision_note ? ' · ' + x.decision_note : ''}` }),
        el('div', { className: 'actions' }, rank >= 2 && x.status === 'demande' && el('button', { textContent: 'Approuver', onclick: () => act(sb.rpc('hr_decide_leave', { p_id: x.id, p_approve: true, p_note: null }), 'Approuvé', leaves) }),
          rank >= 2 && x.status === 'demande' && el('button', { className: 'danger', textContent: 'Refuser', onclick: () => act(sb.rpc('hr_decide_leave', { p_id: x.id, p_approve: false, p_note: prompt('Motif du refus ?') || null }), 'Refusé', leaves) }),
          ['demande', 'approuve'].includes(x.status) && x.start_date >= today() && el('button', { className: 'ghost sm', textContent: 'Annuler', onclick: () => act(sb.rpc('hr_cancel_leave', { p_id: x.id }), 'Annulé', leaves) }))))));
  }

  // ---------- Paie ----------
  async function payroll() {
    go('paie'); const { data: runs, error } = await sb.from('hr_payruns').select('*').order('period', { ascending: false }).limit(24); if (error) return fail(error);
    const per = el('input', { type: 'month', value: today().slice(0, 7) });
    body.replaceChildren(el('p', { className: 'muted', textContent: 'États de paiement : les cotisations et l\'impôt ne sont pas calculés automatiquement au-delà des paramètres validés. Saisir les retenues légales validées par votre expert paie. Pas d\'écriture comptable automatique.' }),
      el('div', { className: 'actions' }, field('Période', per), el('button', { textContent: 'Générer / recalculer', onclick: async () => { const { data, error: er } = await sb.rpc('hr_generate_payrun', { p_period: per.value + '-01' }); er ? fail(er) : (toast('Paie générée'), run(data)); } })),
      el('div', { className: 'list' }, (runs || []).map((r) => el('button', { className: 'row', onclick: () => run(r.id) }, el('strong', { textContent: `${r.period.slice(0, 7)} · ${r.status}` }), el('small', { textContent: `Brut ${fmt(r.total_gross)} · Net ${fmt(r.total_net)} · Charges patronales ${fmt(r.total_employer)}${r.paid_on ? ' · payé le ' + r.paid_on : ''}` })))));
  }

  async function run(id) {
    const [{ data: r }, { data: slips }, { data: items }, list] = await Promise.all([sb.from('hr_payruns').select('*').eq('id', id).single(), sb.from('hr_payslips').select('*').eq('payrun_id', id), sb.from('hr_pay_items').select('*'), emps()]);
    const nm = new Map(list.map((x) => [x.id, x.full_name])); const its = (items || []).filter((i) => i.period === r.period);
    const f = { e: select(list.map((x) => [x.id, x.full_name]), ''), k: select(PK, 'prime'), l: el('input', { required: true, minLength: 2, maxLength: 120, placeholder: 'Libellé' }), a: el('input', { type: 'number', min: 1, step: 100, required: true }) };
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Paie', onclick: payroll }), el('h2', { textContent: `Paie ${r.period.slice(0, 7)} · ${r.status}` }),
      el('div', { className: 'kpis' }, kpi('Brut', fmt(r.total_gross)), kpi('Net à payer', fmt(r.total_net)), kpi('Charges patronales', fmt(r.total_employer))),
      el('div', { className: 'actions' }, r.status === 'brouillon' && el('button', { textContent: 'Valider la paie', onclick: () => confirm('Valider ? Les éléments seront verrouillés.') && act(sb.rpc('hr_validate_payrun', { p_id: id }), 'Paie validée', () => run(id)) }),
        r.status === 'valide' && el('button', { textContent: 'Marquer comme payée', onclick: () => act(sb.rpc('hr_mark_paid', { p_id: id, p_date: today() }), 'Paie réglée', () => run(id)) }),
        el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Employé', 'Base', 'H. sup.', 'Montant HS', 'Primes/indemnités', 'Brut', 'Cot. salariales', 'Retenues légales', 'Retenues/avances', 'Net'], ...slips.map((s) => [nm.get(s.employee_id) || '', s.base, s.overtime_hours, s.overtime_amount, s.gains, s.gross, s.social_employee, s.legal_deductions, s.deductions, s.net])], `paie-${r.period.slice(0, 7)}.csv`) })),
      tbl(['Employé', 'Base', 'HS', 'Gains', 'Brut', 'Cotis.', 'Légal', 'Retenues', 'Net'], slips.map((s) => [nm.get(s.employee_id) || '', fmt(s.base), s.overtime_hours, fmt(s.gains), fmt(s.gross), fmt(s.social_employee), fmt(s.legal_deductions), fmt(s.deductions), fmt(s.net)])),
      r.status === 'brouillon' && el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.rpc('hr_add_pay_item', { p_employee: f.e.value, p_period: r.period, p_kind: f.k.value, p_label: f.l.value.trim(), p_amount: num(f.a.value) }), 'Ajouté (régénérer la paie)', () => run(id)); } },
        el('h3', { textContent: 'Éléments variables du mois' }), el('div', { className: 'grid3' }, field('Employé', f.e), field('Nature', f.k), field('Montant', f.a)), field('Libellé', f.l), el('button', { type: 'submit', textContent: 'Ajouter' })),
      tbl(['Employé', 'Nature', 'Libellé', 'Montant'], its.map((i) => [nm.get(i.employee_id) || '', i.kind, i.label, fmt(i.amount)])),
      r.status === 'brouillon' && its.length > 0 && el('div', { className: 'actions' }, ...its.map((i) => el('button', { className: 'ghost sm', textContent: `✕ ${i.label}`, onclick: () => act(sb.rpc('hr_delete_pay_item', { p_id: i.id }), 'Supprimé', () => run(id)) }))));
  }

  // ---------- Paramètres (propriétaire) ----------
  async function settings() {
    go('par'); const { data: s } = await sb.from('hr_settings').select('*').maybeSingle();
    const f = { h: el('input', { type: 'number', min: 1, step: 0.01, value: s?.monthly_hours ?? 173.33 }), o: el('input', { type: 'number', min: 1, max: 3, step: 0.01, value: s?.overtime_multiplier ?? 1 }), e: el('input', { type: 'number', min: 0, max: 50, step: 0.01, value: s?.social_rate_employee ?? 0 }),
      r: el('input', { type: 'number', min: 0, max: 100, step: 0.01, value: s?.social_rate_employer ?? 0 }), v: el('input', { type: 'checkbox', checked: !!s?.params_validated }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (ev) => { ev.preventDefault(); act(sb.rpc('hr_save_settings', { p_hours: num(f.h.value), p_ot: num(f.o.value), p_soc_emp: num(f.e.value), p_soc_er: num(f.r.value), p_validated: f.v.checked }), 'Paramètres enregistrés', settings); } },
      el('h3', { textContent: 'Paramètres de paie' }), el('p', { className: 'muted', textContent: 'Aucun taux légal n\'est préchargé. Renseignez les taux confirmés par votre expert paie / la réglementation en vigueur, puis cochez la validation : la génération de la paie est bloquée tant que ce n\'est pas fait.' }),
      el('div', { className: 'grid3' }, field('Heures mensuelles', f.h), field('Majoration heures sup. (coef.)', f.o), field('Cotisations salariales (%)', f.e)), field('Cotisations patronales (%)', f.r), el('label', {}, f.v, ' Paramètres validés par l\'expert paie'),
      el('button', { type: 'submit', textContent: 'Enregistrer' }), s?.params_validated && el('small', { className: 'muted', textContent: 'Validés le ' + (s.validated_at || '').slice(0, 10) })));
  }
  rank >= 2 ? people() : leaves();
}
