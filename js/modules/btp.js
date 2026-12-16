import { el, num, fmt, field, today, toast, downloadCsv, select, tidy } from '../ui.js';
import * as v2 from './btp_v2.js';

const KINDS = [['villa', 'Villa'], ['magasin', 'Magasin'], ['immeuble', 'Immeuble'], ['renovation', 'Rénovation'], ['autre', 'Autre']];
const STATUS = [['devis', 'Devis'], ['en_cours', 'En cours'], ['suspendu', 'Suspendu'], ['termine', 'Terminé'], ['annule', 'Annulé']];
const CATS = [['materiaux', 'Matériaux'], ['main_oeuvre', 'Main-d\'œuvre'], ['sous_traitance', 'Sous-traitance'], ['transport', 'Transport'], ['engins', 'Engins'], ['divers', 'Divers']];
const QSTATUS = [['brouillon', 'Brouillon'], ['envoye', 'Envoyé'], ['accepte', 'Accepté'], ['refuse', 'Refusé']];
const label = (list, v) => (list.find((x) => x[0] === v) || [, v])[1];

export async function mount(root, { sb, level }) {
  const canWrite = level === 'write' || level === 'admin';
  const canDelProject = level === 'admin';
  const body = tidy(el('div'));
  const tabs = el('nav', { className: 'tabs' });
  root.replaceChildren(tabs, body);

  const go = (name, fn) => {
    tabs.replaceChildren(...[['projects', 'Chantiers'], ['quotes', 'Devis']].map(([k, l]) =>
      el('button', { className: 'tab' + (k === name ? ' on' : ''), textContent: l, onclick: () => (k === 'projects' ? projectsView() : quotesView()) })));
    return fn;
  };
  const fail = (e) => toast(e?.message || 'Erreur', true);

  // ---------- Chantiers ----------
  async function projectsView() {
    go('projects');
    body.replaceChildren(el('p', { textContent: 'Chargement…' }));
    const { data, error } = await sb.from('btp_project_summary').select('*').order('created_at', { ascending: false }).limit(200);
    if (error) return fail(error);
    const q = el('input', { type: 'search', placeholder: 'Rechercher chantier, client…' });
    const list = el('div', { className: 'list' });
    const draw = () => {
      const v = q.value.trim().toLowerCase();
      list.replaceChildren(...data.filter((p) => !v || `${p.code} ${p.name} ${p.client_name || ''}`.toLowerCase().includes(v)).map((p) => {
        const pct = p.budget > 0 ? Math.min(100, Math.round((p.spent / p.budget) * 100)) : 0;
        return el('button', { className: 'row', onclick: () => projectView(p.id) },
          el('strong', { textContent: `${p.code} · ${p.name}` }),
          el('small', { textContent: `${p.client_name || '—'} · ${label(KINDS, p.kind)} · ${label(STATUS, p.status)}` }),
          el('div', { className: 'bar' + (pct > 100 || p.spent > p.budget ? ' over' : '') }, el('i', { style: `width:${pct}%` })),
          el('small', { textContent: `Dépensé ${fmt(p.spent)} / budget ${fmt(p.budget)} · avancement ${p.progress}%` }));
      }));
      if (!list.children.length) list.append(el('p', { textContent: 'Aucun chantier.' }));
    };
    q.oninput = draw;
    const ts = canDelProject ? (await sb.from('tenant_settings').select('btp_retention_rate').maybeSingle()).data : null;
    const rateIn = el('input', { type: 'number', min: 0, max: 20, step: 0.5, value: ts?.btp_retention_rate ?? 5, style: 'width:5rem' });
    const rateBar = ts && el('div', { className: 'inline' }, el('label', {}, 'Retenue de garantie par défaut % ', rateIn),
      el('button', { className: 'ghost sm', textContent: 'Enregistrer', onclick: async () => { const { error: e } = await sb.rpc('btp_set_default_retention', { p_rate: num(rateIn.value) }); e ? fail(e) : toast('Taux par défaut enregistré'); } }));
    body.replaceChildren(el('div', { className: 'bar-top' }, q, canWrite && el('button', { textContent: '+ Chantier', onclick: newProject })), rateBar, list);
    draw();
  }

  function newProject() {
    const f = {
      name: el('input', { required: true, minLength: 2, maxLength: 160 }),
      client_name: el('input', { maxLength: 160 }),
      client_phone: el('input', { type: 'tel', maxLength: 30 }),
      site_address: el('input', { maxLength: 300 }),
      kind: select(KINDS, 'villa'),
      budget: el('input', { type: 'number', min: 0, step: 1, value: 0 }),
      start_date: el('input', { type: 'date' })
    };
    const form = el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      const row = Object.fromEntries(Object.entries(f).map(([k, n]) => [k, n.value.trim() || null]));
      row.budget = num(f.budget.value);
      const { data, error } = await sb.from('btp_projects').insert(row).select('id').single();
      if (error) return fail(error);
      toast('Chantier créé');
      projectView(data.id);
    } },
      el('h2', { textContent: 'Nouveau chantier' }),
      field('Nom du chantier', f.name), field('Client', f.client_name), field('Téléphone', f.client_phone),
      field('Adresse du site', f.site_address), field('Type', f.kind), field('Budget (F CFA)', f.budget), field('Début', f.start_date),
      el('button', { type: 'submit', textContent: 'Créer' }), el('button', { type: 'button', className: 'ghost', textContent: 'Annuler', onclick: projectsView }));
    body.replaceChildren(form);
  }

  async function projectView(id, tab = 'synth') {
    const [p, ph, ex] = await Promise.all([
      sb.from('btp_project_summary').select('*').eq('id', id).single(),
      sb.from('btp_phases').select('*').eq('project_id', id).order('sort'),
      sb.from('btp_expenses').select('*').eq('project_id', id).order('spent_on', { ascending: false }).limit(500)
    ]);
    if (p.error || ph.error || ex.error) return fail(p.error || ph.error || ex.error);
    const pr = p.data, phases = ph.data, exp = ex.data;
    const spent = exp.reduce((s, x) => s + num(x.amount), 0);
    const byCat = CATS.map(([c, l]) => [l, exp.filter((x) => x.category === c).reduce((s, x) => s + num(x.amount), 0)]).filter((x) => x[1] > 0);

    const statusSel = select(STATUS, pr.status);
    statusSel.disabled = !canWrite;
    statusSel.onchange = async () => { const { error } = await sb.from('btp_projects').update({ status: statusSel.value }).eq('id', id); error ? fail(error) : toast('Statut mis à jour'); };

    const phaseEls = phases.map((x) => {
      const out = el('output', { textContent: x.progress + '%' });
      const r = el('input', { type: 'range', min: 0, max: 100, step: 5, value: x.progress, disabled: !canWrite,
        oninput: () => { out.textContent = r.value + '%'; },
        onchange: async () => { const { error } = await sb.from('btp_phases').update({ progress: Number(r.value) }).eq('id', x.id); error && fail(error); } });
      return el('div', { className: 'phase' }, el('span', { textContent: x.name }), r, out);
    });

    const phaseName = new Map(phases.map((x) => [x.id, x.name]));
    const e = {
      spent_on: el('input', { type: 'date', value: today(), required: true }),
      category: select(CATS, 'materiaux'),
      phase_id: select([['', '— Phase —'], ...phases.map((x) => [x.id, x.name])], ''),
      label: el('input', { required: true, minLength: 2, maxLength: 200, placeholder: 'Désignation' }),
      supplier: el('input', { maxLength: 160, placeholder: 'Fournisseur' }),
      amount: el('input', { type: 'number', min: 1, step: 1, required: true, placeholder: 'Montant F' })
    };
    const addForm = canWrite && el('form', { className: 'inline', onsubmit: async (ev) => {
      ev.preventDefault();
      const row = { project_id: id, spent_on: e.spent_on.value, category: e.category.value, phase_id: e.phase_id.value || null,
        label: e.label.value.trim(), supplier: e.supplier.value.trim() || null, amount: num(e.amount.value) };
      const { error } = await sb.from('btp_expenses').insert(row);
      error ? fail(error) : (toast('Dépense ajoutée'), projectView(id));
    } }, e.spent_on, e.category, e.phase_id, e.label, e.supplier, e.amount, el('button', { type: 'submit', textContent: 'Ajouter' }));

    const tbl = el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Catégorie', 'Phase', 'Désignation', 'Fournisseur', 'Montant', ''].map((h) => el('th', { textContent: h })))),
      el('tbody', {}, exp.map((x) => el('tr', {},
        el('td', { textContent: x.spent_on }), el('td', { textContent: label(CATS, x.category) }), el('td', { textContent: phaseName.get(x.phase_id) || '' }),
        el('td', { textContent: x.label }), el('td', { textContent: x.supplier || '' }), el('td', { className: 'r', textContent: fmt(x.amount) }),
        el('td', {}, canWrite && el('button', { className: 'ghost sm', textContent: '✕', 'aria-label': 'Supprimer', onclick: async () => {
          if (!confirm('Supprimer cette dépense ?')) return;
          const { error } = await sb.from('btp_expenses').delete().eq('id', x.id);
          error ? fail(error) : projectView(id);
        } }))))));

    const pct = pr.budget > 0 ? Math.round((spent / pr.budget) * 100) : 0;
    let v2data = null;
    try { v2data = await v2.loadProject(sb, id); } catch (er) { return fail(er); }
    const reload = () => projectView(id, tab);
    const ctx = { sb, canWrite, level, fail, reload, pr: v2data.pr, fin: v2data.fin, phases: v2data.phases };
    const TABS = [['synth', 'Synthèse'], ['sit', 'Situations'], ['sub', 'Sous-traitants'], ['log', 'Journal'], ['plan', 'Planning'], ['rec', 'Réception']];
    const tabBar = el('nav', { className: 'tabs' }, TABS.map(([k, l]) => el('button', { className: 'tab' + (k === tab ? ' on' : ''), textContent: l, onclick: () => projectView(id, k) })));
    if (tab !== 'synth') {
      const panel = { sit: v2.situationsPanel, sub: v2.subcontractPanel, log: v2.logPanel, plan: async (c) => v2.planningPanel(c), rec: v2.receptionPanel }[tab];
      let content;
      try { content = await panel(ctx); } catch (er) { return fail(er); }
      body.replaceChildren(el('button', { className: 'ghost', textContent: '← Chantiers', onclick: projectsView }), el('h2', { textContent: `${pr.code} · ${pr.name}` }), tabBar, v2.financeKpis(v2data.pr, v2data.fin), content);
      return;
    }
    body.replaceChildren(
      el('button', { className: 'ghost', textContent: '← Chantiers', onclick: projectsView }),
      el('h2', { textContent: `${pr.code} · ${pr.name}` }), tabBar, v2.financeKpis(v2data.pr, v2data.fin),
      el('p', { textContent: `${pr.client_name || '—'} ${pr.client_phone ? '· ' + pr.client_phone : ''} ${pr.site_address ? '· ' + pr.site_address : ''}` }),
      field('Statut', statusSel),
      el('div', { className: 'kpis' },
        el('div', { className: 'kpi' }, el('small', { textContent: 'Budget' }), el('b', { textContent: fmt(pr.budget) })),
        el('div', { className: 'kpi' }, el('small', { textContent: 'Dépensé' }), el('b', { textContent: fmt(spent) })),
        el('div', { className: 'kpi' + (spent > pr.budget ? ' bad' : '') }, el('small', { textContent: 'Reste' }), el('b', { textContent: fmt(pr.budget - spent) })),
        el('div', { className: 'kpi' }, el('small', { textContent: 'Consommation' }), el('b', { textContent: pct + '%' }))),
      el('div', { className: 'bar' + (spent > pr.budget ? ' over' : '') }, el('i', { style: `width:${Math.min(100, pct)}%` })),
      byCat.length && el('p', { className: 'muted', textContent: byCat.map(([l, v]) => `${l} ${fmt(v)}`).join(' · ') }),
      el('h3', { textContent: 'Avancement par phase' }), ...phaseEls,
      el('h3', { textContent: 'Dépenses' }), addForm,
      el('div', { className: 'table-wrap' }, tbl),
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv(
        [['Date', 'Catégorie', 'Phase', 'Désignation', 'Fournisseur', 'Montant'], ...exp.map((x) => [x.spent_on, label(CATS, x.category), phaseName.get(x.phase_id) || '', x.label, x.supplier || '', x.amount])],
        `${pr.code}-depenses.csv`) }),
      canDelProject && el('button', { className: 'danger', textContent: 'Supprimer le chantier', onclick: async () => {
        if (!confirm('Supprimer définitivement ce chantier et ses données ?')) return;
        const { error } = await sb.from('btp_projects').delete().eq('id', id);
        error ? fail(error) : projectsView();
      } }));
  }

  // ---------- Devis ----------
  async function quotesView() {
    go('quotes');
    const { data, error } = await sb.from('btp_quote_summary').select('*').order('created_at', { ascending: false }).limit(200);
    if (error) return fail(error);
    body.replaceChildren(
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Devis', onclick: () => quoteEditor(null) })),
      el('div', { className: 'list' }, data.length ? data.map((q) => {
        const ht = num(q.debourse) * num(q.coef);
        return el('button', { className: 'row', onclick: () => quoteEditor(q.id) },
          el('strong', { textContent: `${q.number} · ${q.client_name}` }),
          el('small', { textContent: `${label(QSTATUS, q.status)} · HT ${fmt(ht)} · TTC ${fmt(ht * (1 + num(q.tva_rate) / 100))}` }));
      }) : el('p', { textContent: 'Aucun devis.' })));
  }

  async function quoteEditor(id) {
    let q = { client_name: '', title: '', coef: 1.25, tva_rate: 18, status: 'brouillon', valid_until: null, notes: '', project_id: null, number: 'Nouveau' };
    let lines = [{ designation: '', unit: 'u', qty: 1, unit_cost: 0 }];
    const pj = await sb.from('btp_projects').select('id, code, name').order('created_at', { ascending: false }).limit(200);
    if (id) {
      const [a, b] = await Promise.all([sb.from('btp_quotes').select('*').eq('id', id).single(), sb.from('btp_quote_lines').select('*').eq('quote_id', id).order('position')]);
      if (a.error || b.error) return fail(a.error || b.error);
      q = a.data; lines = b.data.length ? b.data : lines;
    }
    const f = {
      client_name: el('input', { value: q.client_name, required: true, minLength: 2, maxLength: 160 }),
      title: el('input', { value: q.title || '', maxLength: 200 }),
      project_id: select([['', '— Aucun chantier —'], ...(pj.data || []).map((p) => [p.id, `${p.code} ${p.name}`])], q.project_id || ''),
      coef: el('input', { type: 'number', min: 1, max: 5, step: 0.01, value: q.coef }),
      tva_rate: el('input', { type: 'number', min: 0, max: 30, step: 0.5, value: q.tva_rate }),
      status: select(QSTATUS, q.status),
      valid_until: el('input', { type: 'date', value: q.valid_until || '' }),
      notes: el('textarea', { rows: 3, maxLength: 2000, value: q.notes || '' })
    };
    Object.values(f).forEach((n) => { n.disabled = !canWrite; });
    const tbody = el('tbody');
    const totals = el('div', { className: 'totals' });
    const rowEls = [];
    const calc = () => {
      const deb = rowEls.reduce((s, r) => s + num(r.qty.value) * num(r.pu.value), 0);
      const ht = deb * num(f.coef.value), tva = ht * num(f.tva_rate.value) / 100;
      totals.replaceChildren(...[['Débours sec', deb], ['Prix HT (× coef)', ht], [`TVA ${f.tva_rate.value}%`, tva], ['Total TTC', ht + tva]]
        .map(([l, v]) => el('div', {}, el('span', { textContent: l }), el('b', { textContent: fmt(v) }))));
      rowEls.forEach((r) => { r.tot.textContent = fmt(num(r.qty.value) * num(r.pu.value) * num(f.coef.value)); });
    };
    const addLine = (l) => {
      const r = {
        d: el('input', { value: l.designation, maxLength: 300, required: true, placeholder: 'Désignation' }),
        unit: el('input', { value: l.unit, maxLength: 12, size: 4 }),
        qty: el('input', { type: 'number', min: 0, step: 'any', value: l.qty }),
        pu: el('input', { type: 'number', min: 0, step: 'any', value: l.unit_cost }),
        tot: el('td', { className: 'r' })
      };
      [r.d, r.unit, r.qty, r.pu].forEach((n) => { n.disabled = !canWrite; n.oninput = calc; });
      const del = el('button', { type: 'button', className: 'ghost sm', textContent: '✕', 'aria-label': 'Retirer', disabled: !canWrite, onclick: () => { rowEls.splice(rowEls.indexOf(r), 1); tr.remove(); calc(); } });
      const tr = el('tr', {}, el('td', {}, r.d), el('td', {}, r.unit), el('td', {}, r.qty), el('td', {}, r.pu), r.tot, el('td', {}, del));
      rowEls.push(r); tbody.append(tr);
    };
    lines.forEach(addLine);
    f.coef.oninput = f.tva_rate.oninput = calc;
    calc();

    const form = el('form', { className: 'form', onsubmit: async (ev) => {
      ev.preventDefault();
      if (!rowEls.length) return fail({ message: 'Ajouter au moins une ligne' });
      const payload = { id: id || '', client_name: f.client_name.value.trim(), title: f.title.value.trim(), coef: num(f.coef.value), tva_rate: num(f.tva_rate.value),
        status: f.status.value, valid_until: f.valid_until.value, notes: f.notes.value.trim(), project_id: f.project_id.value };
      const ls = rowEls.map((r) => ({ designation: r.d.value.trim(), unit: r.unit.value.trim() || 'u', qty: num(r.qty.value), unit_cost: num(r.pu.value) }));
      const { data, error } = await sb.rpc('btp_save_quote', { p_quote: payload, p_lines: ls });
      error ? fail(error) : (toast('Devis enregistré'), quoteEditor(data));
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Devis', onclick: quotesView }),
      el('h2', { textContent: `Devis ${q.number}` }),
      field('Client', f.client_name), field('Objet', f.title), field('Chantier lié', f.project_id),
      el('div', { className: 'grid3' }, field('Coefficient de marge', f.coef), field('TVA %', f.tva_rate), field('Statut', f.status)),
      field('Valable jusqu\'au', f.valid_until),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Désignation', 'U', 'Qté', 'Débours unit.', 'Total HT', ''].map((h) => el('th', { textContent: h })))), tbody)),
      canWrite && el('button', { type: 'button', className: 'ghost', textContent: '+ Ligne', onclick: () => { addLine({ designation: '', unit: 'u', qty: 1, unit_cost: 0 }); calc(); } }),
      totals, field('Notes', f.notes),
      el('div', { className: 'actions' }, canWrite && el('button', { type: 'submit', textContent: 'Enregistrer' }),
        el('button', { type: 'button', className: 'ghost', textContent: 'Imprimer / PDF', onclick: () => print() }),
        canWrite && id && !q.project_id && ['envoye', 'accepte'].includes(q.status) && el('button', { type: 'button', textContent: 'Créer le chantier', onclick: async () => {
          if (!confirm('Créer le chantier depuis ce devis (budget = débours, marché = prix HT) ?')) return;
          const { data: pid, error } = await sb.rpc('btp_accept_quote', { p_quote: id });
          error ? fail(error) : (toast('Chantier créé'), projectView(pid, 'sit'));
        } }),
        canWrite && id && el('button', { type: 'button', className: 'danger', textContent: 'Supprimer', onclick: async () => {
          if (!confirm('Supprimer ce devis ?')) return;
          const { error } = await sb.from('btp_quotes').delete().eq('id', id);
          error ? fail(error) : quotesView();
        } })));
    go('quotes');
    body.replaceChildren(form);
  }

  projectsView();
}
