import { el, num, fmt, field, select, toast, downloadCsv, tidy } from '../../js/ui.js';
import * as v2 from '../../js/modules/btp_v2.js';
import { dqePanel, docsPanel, incidentsPanel } from './ingenierie.js';
import { avenantsPanel, dpgfPanel } from './contrat.js';
import { KINDS, STATUS, CATS, badge, label, kpi, meter, pct, bars, section, empty, table, today } from './common.js';

const TABS = [['synth', 'Synthèse'], ['plan', 'Planning'], ['dqe', 'DQE & Métrés'], ['dpgf', 'DPGF'], ['ave', 'Avenants & OS'], ['doc', 'Documents'], ['imp', 'Imprévus'], ['dep', 'Dépenses'], ['sit', 'Situations'], ['sub', 'Sous-traitants'], ['log', 'Journal'], ['rec', 'Réception']];

export async function render(ctx, id, tab) {
  const { sb, canWrite, level, admin, fail, reload } = ctx;
  if (!TABS.some((x) => x[0] === tab)) tab = 'synth';
  const [p, ph, ex] = await Promise.all([
    sb.from('btp_project_summary').select('*').eq('id', id).single(),
    sb.from('btp_phases').select('*').eq('project_id', id).order('sort'),
    sb.from('btp_expenses').select('*').eq('project_id', id).order('spent_on', { ascending: false }).limit(1000)
  ]);
  if (p.error || ph.error || ex.error) throw p.error || ph.error || ex.error;
  const v = await v2.loadProject(sb, id);
  const pr = { ...v.pr, ...p.data }, fin = v.fin, phases = ph.data, exp = ex.data;
  const spent = exp.reduce((s, x) => s + num(x.amount), 0);
  const pctx = { sb, canWrite, level, fail, reload, pr: v.pr, phases, fin };

  const statusSel = select(STATUS, pr.status);
  statusSel.disabled = !canWrite;
  statusSel.onchange = async () => { const { error } = await sb.from('btp_projects').update({ status: statusSel.value }).eq('id', id); error ? fail(error) : (toast('Statut mis à jour'), reload()); };

  const head = el('header', { className: 'page-h' },
    el('div', {}, el('a', { className: 'back', href: '#/chantiers', textContent: '← Chantiers' }),
      el('h1', {}, `${pr.code} · ${pr.name} `, badge(STATUS, pr.status)),
      el('p', { className: 'muted', textContent: [pr.client_name, pr.client_phone, pr.site_address].filter(Boolean).join(' · ') || '—' })),
    el('div', { className: 'hactions' }, canWrite && statusSel));
  const nav = el('nav', { className: 'tabs', ariaLabel: 'Sections du chantier' }, TABS.map(([k, l]) => el('a', { className: 'tab' + (k === tab ? ' on' : ''), href: `#/chantier/${id}/${k}`, textContent: l })));

  const views = { synth, plan, dep, dqe: () => dqePanel(pctx, id), dpgf: () => dpgfPanel(pctx, id), ave: () => avenantsPanel({ ...pctx, admin, pr }, id), doc: () => docsPanel(pctx, id), imp: () => incidentsPanel({ ...pctx, admin }, id), sit: () => v2.situationsPanel(pctx), sub: () => v2.subcontractPanel(pctx), log: () => v2.logPanel(pctx), rec: () => v2.receptionPanel(pctx) };
  const body = await views[tab]();
  return el('div', { className: 'page' }, head, nav, tab === 'synth' ? null : finKpis(), body);

  function finKpis() {
    return el('div', { className: 'kpis compact' }, kpi('Marché HT', fmt(pr.contract_amount)), kpi('Facturé HT', fmt(fin.billed_ht)), kpi('Dépensé', fmt(spent)),
      kpi('Marge réelle', fmt(fin.margin_actual), { tone: num(fin.margin_actual) < 0 ? 'bad' : '' }), kpi('Retenue tenue', fmt(fin.retention_held)));
  }

  // Consolidation inter-pôles : origine des dépenses et activité des pôles liés au chantier (blocs limités aux modules accessibles)
  function polesPanel() {
    const box = el('div', {});
    sb.rpc('ops_project_poles', { p_project: id }).then(({ data, error }) => {
      if (error || !data) return;
      const rows = [];
      for (const o of data.origins || []) rows.push([o.origin, fmt(o.amount), o.unpaid ? fmt(o.unpaid) : '—']);
      const act = [];
      if (data.transport) act.push(`🚚 Transport : ${data.transport.delivered}/${data.transport.trips} voyage(s) livré(s), ${fmt(data.transport.km)} km${data.transport_orders_open ? `, ${data.transport_orders_open} commande(s) ouverte(s)` : ''}`);
      if (data.materiaux) act.push(`🧱 Matériaux : ${data.materiaux.delivered}/${data.materiaux.sales} vente(s) livrée(s)${data.materiaux.to_deliver ? `, ${data.materiaux.to_deliver} à livrer` : ''}`);
      if (data.engins) act.push(`🚜 Engins : ${data.engins.active} contrat(s) actif(s) sur ${data.engins.contracts}`);
      if (!rows.length && !act.length) return;
      box.replaceChildren(section('Interconnexion des pôles', ...act.map((t) => el('p', { textContent: t })), rows.length ? table(['Origine des dépenses', 'Montant', 'Non réglé'], rows.map((r) => el('tr', {}, ...r.map((c, i) => el('td', { className: i ? 'r' : '', textContent: c }))))) : null));
    });
    return box;
  }

  function synth() {
    const budgetPct = pct(spent, pr.budget);
    const byCat = CATS.map(([c, l]) => [l, exp.filter((x) => x.category === c).reduce((s, x) => s + num(x.amount), 0)]).filter((r) => r[1] > 0);
    const phaseEls = phases.map((x) => {
      const out = el('output', { textContent: x.progress + ' %' });
      const r = el('input', { type: 'range', min: 0, max: 100, step: 5, value: x.progress, disabled: !canWrite, ariaLabel: `Avancement ${x.name}`,
        oninput: () => { out.textContent = r.value + ' %'; },
        onchange: async () => { const { error } = await sb.from('btp_phases').update({ progress: Number(r.value) }).eq('id', x.id); error ? fail(error) : toast('Avancement enregistré'); } });
      return el('div', { className: 'phase' }, el('span', { textContent: x.name }), r, out);
    });
    return el('div', {},
      el('div', { className: 'kpis' },
        kpi('Marché HT', fmt(pr.contract_amount)), kpi('Facturé HT', fmt(fin.billed_ht), { sub: `${pct(fin.billed_ht, pr.contract_amount)} % du marché` }),
        kpi('Budget', fmt(pr.budget)), kpi('Dépensé', fmt(spent), { sub: budgetPct + ' % du budget', tone: spent > num(pr.budget) && num(pr.budget) > 0 ? 'bad' : '' }),
        kpi('Reste budget', fmt(num(pr.budget) - spent), { tone: num(pr.budget) - spent < 0 ? 'bad' : '' }), kpi('Marge réelle', fmt(fin.margin_actual), { tone: num(fin.margin_actual) < 0 ? 'bad' : 'good' }),
        kpi('Marge prévue', fmt(fin.margin_forecast), { tone: num(fin.margin_forecast) < 0 ? 'bad' : '' }), kpi('Retenue tenue', fmt(fin.retention_held)),
        kpi('Sous-traitance', fmt(fin.sub_paid), { sub: `engagé ${fmt(fin.sub_committed)}` }), kpi('Réserves ouvertes', String(fin.reserves_open || 0))),
      polesPanel(),
      el('div', { className: 'cols' },
        section('Consommation du budget', meter(spent, pr.budget), el('small', { className: 'muted', textContent: `${fmt(spent)} sur ${fmt(pr.budget)}` }), byCat.length ? bars(byCat) : null),
        section('Avancement par phase', ...phaseEls)),
      admin && el('div', { className: 'actions end' }, el('button', { className: 'danger', textContent: 'Supprimer le chantier', onclick: async () => {
        if (!confirm('Supprimer définitivement ce chantier et ses données ?')) return;
        const { error } = await sb.from('btp_projects').delete().eq('id', id);
        error ? fail(error) : (toast('Chantier supprimé'), (location.hash = '#/chantiers'));
      } })));
  }

  async function plan() {
    const dated = phases.filter((x) => x.start_date && x.end_date);
    const starts = [pr.start_date, ...dated.map((x) => x.start_date)].filter(Boolean).sort();
    const ends = [pr.end_date, ...dated.map((x) => x.end_date)].filter(Boolean).sort();
    let gantt;
    if (!dated.length) gantt = empty('Renseignez les dates de début et de fin des phases pour afficher le planning.', '📅');
    else {
      const d0 = new Date(starts[0]).getTime(), d1 = Math.max(new Date(ends.at(-1)).getTime(), d0 + 864e5), span = d1 - d0, t0 = Date.now();
      const pos = (d) => Math.max(0, Math.min(100, ((new Date(d).getTime() - d0) / span) * 100));
      gantt = el('div', { className: 'gantt', role: 'img', ariaLabel: 'Diagramme de Gantt' },
        el('div', { className: 'g-head' }, el('small', { textContent: starts[0] }), el('small', { textContent: ends.at(-1) })),
        ...phases.map((x) => {
          const late = pr.status === 'en_cours' && x.end_date && x.end_date < today() && num(x.progress) < 100;
          return el('div', { className: 'g-row' }, el('span', { className: 'g-l', textContent: x.name }),
            el('div', { className: 'g-t' },
              x.start_date && x.end_date ? el('div', { className: 'g-bar' + (late ? ' late' : ''), style: `left:${pos(x.start_date)}%;width:${Math.max(1.5, pos(x.end_date) - pos(x.start_date))}%` }, el('i', { style: `width:${num(x.progress)}%` })) : null,
              t0 >= d0 && t0 <= d1 ? el('u', { className: 'g-now', style: `left:${((t0 - d0) / span) * 100}%` }) : null),
            el('small', { className: late ? 'bad' : 'muted', textContent: late ? '⚠ retard' : x.progress + ' %' }));
        }));
    }
    return el('div', {}, section('Diagramme de Gantt', gantt), v2.planningPanel(pctx));
  }

  function dep() {
    const phaseName = new Map(phases.map((x) => [x.id, x.name]));
    let cat = 'tous';
    const chips = el('div', { className: 'chips' });
    const tb = el('tbody');
    const total = el('strong');
    const drawRows = () => {
      const rows = exp.filter((x) => cat === 'tous' || x.category === cat);
      total.textContent = `Total affiché : ${fmt(rows.reduce((s, x) => s + num(x.amount), 0))}`;
      chips.replaceChildren(...[['tous', 'Toutes'], ...CATS].map(([k, l]) => el('button', { type: 'button', className: 'chip' + (cat === k ? ' on' : ''), textContent: l, onclick: () => { cat = k; drawRows(); } })));
      tb.replaceChildren(...rows.map((x) => el('tr', {}, el('td', { textContent: x.spent_on }), el('td', { textContent: label(CATS, x.category) }), el('td', { textContent: phaseName.get(x.phase_id) || '' }),
        el('td', { textContent: x.label }), el('td', { textContent: x.supplier || '' }), el('td', { className: 'r', textContent: fmt(x.amount) }),
        el('td', {}, canWrite && el('button', { className: 'ghost sm', textContent: '✕', ariaLabel: 'Supprimer la dépense', onclick: async () => {
          if (!confirm('Supprimer cette dépense ?')) return;
          const { error } = await sb.from('btp_expenses').delete().eq('id', x.id);
          error ? fail(error) : reload();
        } })))));
      if (!rows.length) tb.append(el('tr', {}, el('td', { colSpan: 7, className: 'muted', textContent: 'Aucune dépense.' })));
    };
    const e = {
      spent_on: el('input', { type: 'date', value: today(), required: true }), category: select(CATS, 'materiaux'),
      phase_id: select([['', '— Phase —'], ...phases.map((x) => [x.id, x.name])], ''), label: el('input', { required: true, minLength: 2, maxLength: 200, placeholder: 'Désignation' }),
      supplier: el('input', { maxLength: 160, placeholder: 'Fournisseur' }), amount: el('input', { type: 'number', min: 1, step: 1, required: true, placeholder: 'Montant F' })
    };
    const addForm = canWrite && el('form', { className: 'inline', onsubmit: async (ev) => {
      ev.preventDefault();
      const { error } = await sb.from('btp_expenses').insert({ project_id: id, spent_on: e.spent_on.value, category: e.category.value, phase_id: e.phase_id.value || null, label: e.label.value.trim(), supplier: e.supplier.value.trim() || null, amount: num(e.amount.value) });
      error ? fail(error) : (toast('Dépense ajoutée'), reload());
    } }, e.spent_on, e.category, e.phase_id, e.label, e.supplier, e.amount, el('button', { type: 'submit', textContent: 'Ajouter' }));
    drawRows();
    return el('div', {}, section('Dépenses du chantier', addForm, chips,
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Catégorie', 'Phase', 'Désignation', 'Fournisseur', 'Montant', ''].map((h) => el('th', { textContent: h })))), tb)), total,
      el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Date', 'Catégorie', 'Phase', 'Désignation', 'Fournisseur', 'Montant'], ...exp.map((x) => [x.spent_on, label(CATS, x.category), phaseName.get(x.phase_id) || '', x.label, x.supplier || '', x.amount])], `${pr.code}-depenses.csv`) }))));
  }
}
