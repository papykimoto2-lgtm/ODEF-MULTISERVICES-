import { CFG } from '../../js/config.js';
import { el, num, fmt, field, select, toast } from '../../js/ui.js';
import { QSTATUS, badge, label, empty, today } from './common.js';
import { planPanel } from './plan.js';

export async function render(ctx, id) {
  return id ? editor(ctx, id === 'new' ? null : id) : list(ctx);
}

async function list({ sb, canWrite }) {
  const { data, error } = await sb.from('btp_quote_summary').select('*').order('created_at', { ascending: false }).limit(500);
  if (error) throw error;
  let st = 'tous'; const t = today();
  const q = el('input', { type: 'search', placeholder: 'Rechercher n°, client, objet…', ariaLabel: 'Rechercher' });
  const chips = el('div', { className: 'chips' }), box = el('div', { className: 'cards' });
  const ht = (x) => num(x.debourse) * num(x.coef);
  const draw = () => {
    const v = q.value.trim().toLowerCase();
    const rows = data.filter((x) => (st === 'tous' || x.status === st) && (!v || `${x.number} ${x.client_name} ${x.title || ''}`.toLowerCase().includes(v)));
    chips.replaceChildren(...[['tous', 'Tous'], ...QSTATUS].map(([k, l]) => el('button', { type: 'button', className: 'chip' + (st === k ? ' on' : ''), textContent: `${l} (${data.filter((x) => k === 'tous' || x.status === k).length})`, onclick: () => { st = k; draw(); } })));
    box.replaceChildren(...(rows.length ? rows.map((x) => el('a', { className: 'card-p', href: `#/devis/${x.id}` },
      el('div', { className: 'row-h' }, el('strong', { textContent: `${x.number} · ${x.client_name}` }), badge(QSTATUS, x.status)),
      el('small', { className: 'muted', textContent: x.title || '—' }),
      el('div', { className: 'row-h' }, el('b', { textContent: fmt(ht(x)) + ' HT' }), el('small', { className: x.status === 'envoye' && x.valid_until && x.valid_until < t ? 'bad' : 'muted', textContent: x.valid_until ? 'valable jusqu\'au ' + x.valid_until : '' })))) : [empty('Aucun devis.', '📝')]));
  };
  q.oninput = draw; draw();
  const totalOpen = data.filter((x) => x.status === 'envoye').reduce((s, x) => s + ht(x), 0);
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Devis' }), el('p', { className: 'muted', textContent: `En attente de réponse : ${fmt(totalOpen)} HT` })),
      canWrite && el('a', { className: 'btnlink', href: '#/devis/new', textContent: '+ Nouveau devis' })), q, chips, box);
}

async function editor(ctx, id) {
  const { sb, canWrite, fail } = ctx;
  let q = { client_name: '', title: '', coef: 1.25, tva_rate: 18, status: 'brouillon', valid_until: null, notes: '', project_id: null, number: 'Nouveau' };
  let lines = [{ designation: '', unit: 'u', qty: 1, unit_cost: 0 }];
  const pj = await sb.from('btp_projects').select('id, code, name').order('created_at', { ascending: false }).limit(200);
  if (id) {
    const [a, b] = await Promise.all([sb.from('btp_quotes').select('*').eq('id', id).single(), sb.from('btp_quote_lines').select('*').eq('quote_id', id).order('position')]);
    if (a.error || b.error) throw a.error || b.error;
    q = a.data; lines = b.data.length ? b.data : lines;
  }
  const f = {
    client_name: el('input', { value: q.client_name, required: true, minLength: 2, maxLength: 160 }), title: el('input', { value: q.title || '', maxLength: 200 }),
    project_id: select([['', '— Aucun chantier —'], ...(pj.data || []).map((p) => [p.id, `${p.code} ${p.name}`])], q.project_id || ''),
    coef: el('input', { type: 'number', min: 1, max: 5, step: 0.01, value: q.coef }), tva_rate: el('input', { type: 'number', min: 0, max: 30, step: 0.5, value: q.tva_rate }),
    status: select(QSTATUS, q.status), valid_until: el('input', { type: 'date', value: q.valid_until || '' }), notes: el('textarea', { rows: 3, maxLength: 2000, value: q.notes || '' })
  };
  Object.values(f).forEach((n) => { n.disabled = !canWrite; });
  const tbody = el('tbody'), totals = el('div', { className: 'totals' }), rowEls = [];
  const calc = () => {
    const deb = rowEls.reduce((s, r) => s + num(r.qty.value) * num(r.pu.value), 0);
    const ht = deb * num(f.coef.value), tva = (ht * num(f.tva_rate.value)) / 100;
    totals.replaceChildren(...[['Débours sec', deb, 'noprint'], ['Total HT', ht], [`TVA ${f.tva_rate.value} %`, tva], ['Total TTC', ht + tva, 'big']]
      .map(([l, v, c]) => el('div', { className: c || '' }, el('span', { textContent: l }), el('b', { textContent: fmt(v) }))));
    rowEls.forEach((r) => { r.tot.textContent = fmt(num(r.qty.value) * num(r.pu.value) * num(f.coef.value)); });
  };
  const addLine = (l) => {
    const r = { d: el('input', { value: l.designation, maxLength: 300, required: true, placeholder: 'Désignation' }), unit: el('input', { value: l.unit, maxLength: 12, size: 4 }),
      qty: el('input', { type: 'number', min: 0, step: 'any', value: l.qty }), pu: el('input', { type: 'number', min: 0, step: 'any', value: l.unit_cost }), tot: el('td', { className: 'r' }) };
    [r.d, r.unit, r.qty, r.pu].forEach((n) => { n.disabled = !canWrite; n.oninput = calc; });
    const tr = el('tr', {}, el('td', {}, r.d), el('td', {}, r.unit), el('td', {}, r.qty), el('td', { className: 'noprint' }, r.pu), r.tot,
      el('td', { className: 'noprint' }, el('button', { type: 'button', className: 'ghost sm', textContent: '✕', ariaLabel: 'Retirer la ligne', disabled: !canWrite, onclick: () => { rowEls.splice(rowEls.indexOf(r), 1); tr.remove(); calc(); } })));
    r.tr = tr; rowEls.push(r); tbody.append(tr);
  };
  lines.forEach(addLine);
  f.coef.oninput = f.tva_rate.oninput = calc;
  calc();

  const form = el('form', { className: 'form doc', onsubmit: async (ev) => {
    ev.preventDefault();
    if (!rowEls.length) return fail({ message: 'Ajouter au moins une ligne' });
    const payload = { id: id || '', client_name: f.client_name.value.trim(), title: f.title.value.trim(), coef: num(f.coef.value), tva_rate: num(f.tva_rate.value), status: f.status.value, valid_until: f.valid_until.value, notes: f.notes.value.trim(), project_id: f.project_id.value };
    const ls = rowEls.map((r) => ({ designation: r.d.value.trim(), unit: r.unit.value.trim() || 'u', qty: num(r.qty.value), unit_cost: num(r.pu.value) }));
    const { data, error } = await sb.rpc('btp_save_quote', { p_quote: payload, p_lines: ls });
    if (error) return fail(error);
    toast('Devis enregistré');
    location.hash = `#/devis/${data}`;
  } },
    el('div', { className: 'print-head' }, el('b', { textContent: CFG.COMPANY }), el('small', { textContent: `${CFG.ADDRESS} · ${CFG.PHONE}` }), el('h2', { textContent: `DEVIS ${q.number}` })),
    el('div', { className: 'noprint' }, el('a', { className: 'back', href: '#/devis', textContent: '← Devis' }), el('h1', {}, `Devis ${q.number} `, id ? badge(QSTATUS, q.status) : null)),
    field('Client', f.client_name), field('Objet', f.title),
    el('div', { className: 'grid3' }, field('Chantier lié', f.project_id), field('Statut', f.status), field('Valable jusqu\'au', f.valid_until), el('span', { className: 'noprint' }, field('Coefficient de marge', f.coef)), field('TVA %', f.tva_rate)),
    el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, el('th', { textContent: 'Désignation' }), el('th', { textContent: 'U' }), el('th', { textContent: 'Qté' }), el('th', { className: 'noprint', textContent: 'Débours unit.' }), el('th', { textContent: 'Total HT' }), el('th', { className: 'noprint' }))), tbody)),
    canWrite && el('button', { type: 'button', className: 'ghost noprint', textContent: '+ Ligne', onclick: () => { addLine({ designation: '', unit: 'u', qty: 1, unit_cost: 0 }); calc(); } }),
    totals, field('Notes', f.notes),
    el('div', { className: 'actions noprint' }, canWrite && el('button', { type: 'submit', textContent: 'Enregistrer' }),
      el('button', { type: 'button', className: 'ghost', textContent: 'Imprimer / PDF', onclick: () => print() }),
      canWrite && id && !q.project_id && ['envoye', 'accepte'].includes(q.status) && el('button', { type: 'button', textContent: 'Créer le chantier', onclick: async () => {
        if (!confirm('Créer le chantier depuis ce devis (budget = débours, marché = prix HT) ?')) return;
        const { data: pid, error } = await sb.rpc('btp_accept_quote', { p_quote: id });
        error ? fail(error) : (toast('Chantier créé'), (location.hash = `#/chantier/${pid}/sit`));
      } }),
      canWrite && id && el('button', { type: 'button', className: 'danger', textContent: 'Supprimer', onclick: async () => {
        if (!confirm('Supprimer ce devis ?')) return;
        const { error } = await sb.from('btp_quotes').delete().eq('id', id);
        error ? fail(error) : (location.hash = '#/devis');
      } })));
  const plan = canWrite && planPanel(ctx, { onApply: (ls, note) => {
    if (rowEls.length === 1 && !rowEls[0].d.value.trim() && !num(rowEls[0].pu.value)) { rowEls[0].tr.remove(); rowEls.length = 0; }
    ls.forEach((l) => addLine(l)); f.notes.value = [f.notes.value.trim(), note].filter(Boolean).join('\n'); calc();
  } });
  return el('div', { className: 'page' }, plan, form);
}
