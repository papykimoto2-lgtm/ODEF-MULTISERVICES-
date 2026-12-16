import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';
import { MODULES } from '../modules.js';

const KIND = { caisse: 'Caisse', banque: 'Banque', mobile_money: 'Mobile money' };
const GL = { caisse: '571', banque: '521', mobile_money: '54' };

export async function mount(root, { sb, acctWrite: admin }) {
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(data === null && /^(Opération|Transfert)/.test(ok) ? 'Validation requise : demande envoyée. Refaites la saisie identique après approbation.' : ok), after()); };
  const body = tidy(el('div')); root.replaceChildren(body);

  async function main() {
    const [c, fc, acc] = await Promise.all([sb.from('acct_cash_balance').select('*').order('name'), sb.rpc('acct_forecast', { p_weeks: 8 }),
      sb.from('acct_accounts').select('number,label').eq('active', true).eq('postable', true).order('number')]);
    if (c.error) return fail(c.error);
    const total = c.data.reduce((s, x) => s + num(x.balance), 0);
    const cashSel = (v) => select(c.data.filter((x) => x.active).map((x) => [x.id, x.name]), v || '');
    const o = { kind: select([['encaissement', 'Encaissement'], ['decaissement', 'Décaissement']], 'decaissement'), cash: cashSel(), amount: el('input', { type: 'number', min: 1, step: 1, required: true }),
      date: el('input', { type: 'date', value: today(), required: true }), label: el('input', { required: true, minLength: 2, maxLength: 200, placeholder: 'Libellé' }),
      account: select((acc.data || []).map((a) => [a.number, `${a.number} ${a.label}`]), '605'), pole: select([['', '— Pôle —'], ...MODULES.map((m) => [m.code, m.label])], '') };
    const t = { why: el('input', { required: true, minLength: 3, maxLength: 200, placeholder: 'Motif du virement' }), from: cashSel(), to: cashSel(), amount: el('input', { type: 'number', min: 1, step: 1, required: true }), date: el('input', { type: 'date', value: today(), required: true }) };
    const n = { name: el('input', { required: true, minLength: 2, maxLength: 80 }), kind: select(Object.entries(KIND), 'banque') };
    body.replaceChildren(
      el('div', { className: 'kpis' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Trésorerie totale' }), el('b', { textContent: fmt(total) })),
        ...c.data.map((x) => el('button', { className: 'kpi', onclick: () => movements(x) }, el('small', { textContent: `${x.name} (${KIND[x.kind]} · ${x.gl_account})` }), el('b', { textContent: fmt(x.balance) })))),
      admin && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('acct_cash_operation', { p_kind: o.kind.value, p_cash: o.cash.value, p_amount: num(o.amount.value), p_date: o.date.value, p_label: o.label.value.trim(), p_account: o.account.value, p_pole: o.pole.value || null, p_project: null, p_party: null }), 'Opération enregistrée', main); } },
        el('h3', { textContent: 'Opération de caisse / banque' }), el('div', { className: 'grid3' }, field('Type', o.kind), field('Compte', o.cash), field('Montant', o.amount)),
        el('div', { className: 'grid3' }, field('Date', o.date), field('Compte de contrepartie', o.account), field('Pôle (si charge/produit)', o.pole)), field('Libellé / motif', o.label), el('button', { type: 'submit', textContent: 'Enregistrer' })),
      admin && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('acct_cash_transfer', { p_from: t.from.value, p_to: t.to.value, p_amount: num(t.amount.value), p_date: t.date.value, p_label: t.why.value.trim() }), 'Transfert enregistré', main); } },
        el('h3', { textContent: 'Virement interne' }), el('div', { className: 'grid3' }, field('De', t.from), field('Vers', t.to), field('Montant', t.amount)), field('Date', t.date), field('Motif', t.why), el('button', { type: 'submit', textContent: 'Transférer' })),
      admin && el('form', { className: 'inline', onsubmit: (e) => { e.preventDefault(); act(sb.from('acct_cash_accounts').insert({ name: n.name.value.trim(), kind: n.kind.value, gl_account: GL[n.kind.value] }), 'Compte créé', main); } },
        n.name, n.kind, el('button', { type: 'submit', textContent: '+ Compte de trésorerie' })),
      el('h3', { textContent: 'Prévisions (8 semaines, créances et dettes ouvertes par échéance)' }),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Semaine du', 'Encaissements prévus', 'Décaissements prévus', 'Solde net'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, (fc.data || []).map((w) => el('tr', {}, el('td', { textContent: w.week_start }), el('td', { className: 'r', textContent: fmt(w.inflow) }), el('td', { className: 'r', textContent: fmt(w.outflow) }), el('td', { className: 'r', textContent: fmt(num(w.inflow) - num(w.outflow)) })))))));
  }

  async function movements(c) {
    const { data, error } = await sb.from('acct_lines').select('id,debit,credit,reconciled_at,label,acct_entries(entry_date,number,label)').eq('cash_account_id', c.id).limit(500);
    if (error) return fail(error);
    const rows = data.sort((a, b) => a.acct_entries.entry_date.localeCompare(b.acct_entries.entry_date) || a.acct_entries.number.localeCompare(b.acct_entries.number));
    let run = 0; const sel = new Set(); const bank = c.kind !== 'caisse';
    const dt = el('input', { type: 'date', value: today() });
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Trésorerie', onclick: main }), el('h2', { textContent: `${c.name} · ${fmt(c.balance)}` }),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Pièce', 'Libellé', 'Entrée', 'Sortie', 'Solde', bank ? 'Pointé' : ''].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, rows.map((l) => { run += num(l.debit) - num(l.credit);
          return el('tr', {}, el('td', { textContent: l.acct_entries.entry_date }), el('td', { textContent: l.acct_entries.number }), el('td', { textContent: l.label || l.acct_entries.label }),
            el('td', { className: 'r', textContent: l.debit > 0 ? fmt(l.debit) : '' }), el('td', { className: 'r', textContent: l.credit > 0 ? fmt(l.credit) : '' }), el('td', { className: 'r', textContent: fmt(run) }),
            el('td', {}, bank && (l.reconciled_at ? el('span', { textContent: l.reconciled_at }) : admin && el('input', { type: 'checkbox', 'aria-label': 'Pointer', onchange: (e) => { e.target.checked ? sel.add(l.id) : sel.delete(l.id); } }))));
        })))),
      bank && admin && el('div', { className: 'actions' }, field('Date du relevé', dt), el('button', { textContent: 'Pointer la sélection', onclick: () => sel.size ? act(sb.rpc('acct_reconcile', { p_lines: [...sel], p_date: dt.value }), 'Lignes pointées', () => movements(c)) : fail({ message: 'Rien de sélectionné' }) })),
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Date', 'Pièce', 'Libellé', 'Entrée', 'Sortie'], ...rows.map((l) => [l.acct_entries.entry_date, l.acct_entries.number, l.label || l.acct_entries.label, l.debit, l.credit])], `${c.name}.csv`) }));
  }
  main();
}
