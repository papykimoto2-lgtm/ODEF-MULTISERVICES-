import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';
import { MODULES } from '../modules.js';

const IST = { brouillon: 'Brouillon', emise: 'Émise', payee_partielle: 'Payée partiellement', payee: 'Payée', annulee: 'Annulée' };
const BST = { brouillon: 'Brouillon', comptabilisee: 'Comptabilisée', payee_partielle: 'Payée partiellement', payee: 'Payée', annulee: 'Annulée' };
const METH = [['virement', 'Virement'], ['especes', 'Espèces'], ['cheque', 'Chèque'], ['mobile_money', 'Mobile money']];
const POLES = MODULES.map((m) => [m.code, m.label]);
const digits = (s) => String(s || '').replace(/\D/g, '');
const waNum = (s) => { const d = digits(s).replace(/^00/, ''); return d.length === 10 ? '225' + d : d; };

export async function mount(root, ctx) {
  const { sb, acctWrite: admin } = ctx;
  const canWrite = admin;
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' });
  root.replaceChildren(tabs, body);
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), after()); };
  const go = (k) => tabs.replaceChildren(...[['inv', 'Clients', invoicesView], ['bill', 'Fournisseurs', billsView], ['pay', 'Règlements', paymentsView]].map(([id, l, fn]) =>
    el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const parties = async (role) => (await sb.from('parties').select('id,name,phone,whatsapp').contains('roles', [role]).eq('active', true).order('name').limit(500)).data || [];
  const accounts = async (cls) => (await sb.from('acct_accounts').select('number,label').eq('active', true).eq('postable', true).like('number', cls + '%').order('number')).data || [];
  const projects = async () => (await sb.from('btp_projects').select('id,code,name').order('created_at', { ascending: false }).limit(200)).data || [];
  const cashAccounts = async () => (await sb.from('acct_cash_accounts').select('id,name').eq('active', true).order('name')).data || [];

  // ---------- Clients ----------
  async function invoicesView() {
    go('inv');
    const [r, ps, sales] = await Promise.all([sb.from('acct_invoice_summary').select('*').order('created_at', { ascending: false }).limit(200), parties('client'),
      sb.from('mat_sale_summary').select('id,number,delivery_number,total,customer_id').eq('status', 'livre').neq('channel', 'chantier_interne').not('customer_id', 'is', null).limit(100)]);
    if (r.error) return fail(r.error);
    const invoiced = new Set((await sb.from('acct_invoices').select('source_sale_id').not('source_sale_id', 'is', null)).data?.map((x) => x.source_sale_id));
    const toInvoice = (sales.data || []).filter((s) => !invoiced.has(s.id));
    const nm = new Map(ps.map((p) => [p.id, p])); const t = today();
    body.replaceChildren(
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Facture', onclick: () => invoiceEditor(null) })),
      toInvoice.length && el('div', { className: 'row' }, el('strong', { textContent: `Ventes livrées à facturer (${toInvoice.length})` }),
        ...toInvoice.map((s) => el('div', { className: 'actions' }, el('span', { textContent: `${s.number} · ${nm.get(s.customer_id)?.name || ''} · ${fmt(s.total)}` }),
          canWrite && el('button', { className: 'sm', textContent: 'Créer la facture', onclick: () => act(sb.rpc('acct_invoice_from_sale', { p_sale: s.id }), 'Brouillon créé', () => invoicesView()) })))),
      el('div', { className: 'list' }, ...(r.data.length ? r.data.map((i) => {
        const late = ['emise', 'payee_partielle'].includes(i.status) && i.due_date && i.due_date < t;
        return el('button', { className: 'row' + (late ? ' lowrow' : ''), onclick: () => invoiceEditor(i.id) },
          el('strong', { textContent: `${i.number || 'Brouillon'} · ${nm.get(i.party_id)?.name || ''}${i.doc_type === 'avoir' ? ' (avoir)' : ''}` }),
          el('small', { textContent: `${IST[i.status]} · TTC ${fmt(i.ttc_preview)} · reste ${fmt(i.total_ttc ? i.total_ttc - i.paid : 0)}${late ? ' · ⚠ échue ' + i.due_date : ''}` }));
      }) : [el('p', { textContent: 'Aucune facture.' })])));
  }

  async function invoiceEditor(id) {
    const [ps, pj, acc, cash, setg] = await Promise.all([parties('client'), projects(), accounts('7'), cashAccounts(), sb.from('tenant_settings').select('*').single()]);
    const vat = num(setg.data?.vat_rate ?? 18);
    let inv = { status: 'brouillon', doc_type: 'facture', party_id: '', pole: 'btp', project_id: '', invoice_date: today(), due_date: '', notes: '', number: null }; let lines = [{ designation: '', qty: 1, unit_price: 0, vat_rate: vat, account_number: '706' }];
    if (id) {
      const [a, b] = await Promise.all([sb.from('acct_invoices').select('*').eq('id', id).single(), sb.from('acct_invoice_lines').select('*').eq('invoice_id', id)]);
      if (a.error || b.error) return fail(a.error || b.error);
      inv = a.data; lines = b.data;
    }
    const editable = canWrite && inv.status === 'brouillon';
    const f = { party: select([['', '— Client —'], ...ps.map((p) => [p.id, p.name])], inv.party_id || ''), pole: select(POLES, inv.pole || 'btp'),
      project: select([['', '— Chantier —'], ...pj.map((p) => [p.id, `${p.code} ${p.name}`])], inv.project_id || ''),
      date: el('input', { type: 'date', value: inv.invoice_date }), due: el('input', { type: 'date', value: inv.due_date || '' }), notes: el('textarea', { rows: 2, maxLength: 1000, value: inv.notes || '' }) };
    Object.values(f).forEach((n) => { n.disabled = !editable; });
    const rows = []; const tbody = el('tbody'); const totals = el('div', { className: 'totals' });
    const calc = () => {
      let ht = 0; const by = {};
      rows.forEach((r) => { const b = Math.round(num(r.qty.value) * num(r.pu.value)); ht += b; by[r.vat.value] = (by[r.vat.value] || 0) + b; r.tot.textContent = fmt(b); });
      const v = Object.entries(by).reduce((s, [k, b]) => s + Math.round(b * num(k) / 100), 0);
      totals.replaceChildren(...[['Total HT', ht], ['TVA', v], ['Total TTC', ht + v]].map(([l, x]) => el('div', {}, el('span', { textContent: l }), el('b', { textContent: fmt(x) }))));
    };
    const add = (l) => {
      const r = { d: el('input', { value: l.designation, required: true, maxLength: 300 }), qty: el('input', { type: 'number', min: 0.001, step: 'any', value: l.qty }),
        pu: el('input', { type: 'number', step: 'any', value: l.unit_price }), vat: el('input', { type: 'number', min: 0, max: 30, step: 0.5, value: l.vat_rate }),
        acc: select(acc.map((a) => [a.number, `${a.number} ${a.label}`]), l.account_number), tot: el('td', { className: 'r' }) };
      Object.values(r).forEach((n) => { if (n.tagName) { n.disabled = !editable && n.tagName !== 'TD'; n.oninput = n.onchange = calc; } });
      const tr = el('tr', {}, el('td', {}, r.d), el('td', {}, r.qty), el('td', {}, r.pu), el('td', {}, r.vat), el('td', {}, r.acc), r.tot,
        el('td', {}, el('button', { type: 'button', className: 'ghost sm', textContent: '✕', disabled: !editable, onclick: () => { rows.splice(rows.indexOf(r), 1); tr.remove(); calc(); } })));
      rows.push(r); tbody.append(tr);
    };
    lines.forEach(add); calc();
    const settled = inv.total_ttc != null ? inv.total_ttc - inv.paid : 0;
    const payBox = canWrite && id && ['emise', 'payee_partielle'].includes(inv.status) && inv.doc_type === 'facture' ? payForm(cash, settled, async (v) => {
      act(sb.rpc('acct_record_payment', { p_kind: 'client', p_party: null, p_invoice: id, p_bill: null, p_cash: v.cash, p_amount: v.amount, p_date: v.date, p_method: v.method, p_ref: v.ref }), 'Règlement enregistré', invoicesView);
    }) : null;
    const s = setg.data || {}; const buyer = ps.find((p) => p.id === inv.party_id);
    body.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      if (!f.party.value || !rows.length) return fail({ message: 'Client et au moins une ligne' });
      act(sb.rpc('acct_save_invoice', { p_inv: { id: id || '', party_id: f.party.value, pole: f.pole.value, project_id: f.project.value, invoice_date: f.date.value, due_date: f.due.value, notes: f.notes.value.trim() },
        p_lines: rows.map((r) => ({ designation: r.d.value.trim(), qty: num(r.qty.value), unit_price: num(r.pu.value), vat_rate: num(r.vat.value), account_number: r.acc.value })) }), 'Brouillon enregistré', invoicesView);
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Factures', onclick: invoicesView }),
      el('h2', { textContent: `${inv.doc_type === 'avoir' ? 'Avoir' : 'Facture'} ${inv.number || '(brouillon)'} · ${IST[inv.status]}` }),
      el('div', { className: 'print-head' }, el('b', { textContent: s.legal_name || '' }), el('div', { textContent: [s.address, s.phone].filter(Boolean).join(' · ') }),
        el('div', { textContent: [s.tax_id && 'NCC ' + s.tax_id, s.rccm && 'RCCM ' + s.rccm, s.tax_regime].filter(Boolean).join(' · ') }), el('div', { textContent: 'Client : ' + (buyer?.name || '') })),
      el('div', { className: 'grid3' }, field('Client', f.party), field('Pôle', f.pole), field('Chantier', f.project)), el('div', { className: 'grid3' }, field('Date', f.date), field('Échéance', f.due)),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Désignation', 'Qté', 'PU HT', 'TVA %', 'Compte', 'Total HT', ''].map((h) => el('th', { textContent: h })))), tbody)),
      editable && el('button', { type: 'button', className: 'ghost', textContent: '+ Ligne', onclick: () => { add({ designation: '', qty: 1, unit_price: 0, vat_rate: vat, account_number: '706' }); calc(); } }),
      totals, field('Notes', f.notes), s.invoice_footer && el('p', { className: 'muted', textContent: s.invoice_footer }),
      el('div', { className: 'actions' }, editable && el('button', { type: 'submit', textContent: 'Enregistrer' }),
        editable && id && el('button', { type: 'button', textContent: 'Émettre (comptabiliser)', onclick: () => confirm('Émettre : numéro définitif et écriture comptable. Continuer ?') && act(sb.rpc('acct_issue_invoice', { p_id: id }), (n) => 'Émise : ' + n, invoicesView) }),
        canWrite && id && inv.doc_type === 'facture' && ['emise', 'payee_partielle'].includes(inv.status) && el('button', { type: 'button', className: 'ghost', textContent: 'Créer un avoir', onclick: () => { const why = prompt('Motif de l\'avoir (obligatoire) :'); if (!why?.trim()) return; act(sb.rpc('acct_credit_note', { p_invoice: id, p_reason: why.trim() }), (d) => (d ? 'Avoir en brouillon' : 'Demande de validation envoyée : refaites l\'action après approbation'), invoicesView); } }),
        editable && id && el('button', { type: 'button', className: 'danger', textContent: 'Supprimer le brouillon', onclick: () => confirm('Supprimer ?') && act(sb.from('acct_invoices').delete().eq('id', id), 'Supprimé', invoicesView) }),
        id && el('button', { type: 'button', className: 'ghost', textContent: 'Imprimer / PDF', onclick: () => print() }))), payBox);
  }

  function payForm(cash, outstanding, onSubmit) {
    const f = { cash: select(cash.map((c) => [c.id, c.name]), ''), amount: el('input', { type: 'number', min: 1, step: 1, value: outstanding, required: true }),
      date: el('input', { type: 'date', value: today(), required: true }), method: select(METH, 'virement'), ref: el('input', { maxLength: 60, placeholder: 'Référence' }) };
    return el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); onSubmit({ cash: f.cash.value, amount: num(f.amount.value), date: f.date.value, method: f.method.value, ref: f.ref.value.trim() }); } },
      el('h3', { textContent: `Règlement (reste ${fmt(outstanding)})` }), el('div', { className: 'grid3' }, field('Compte', f.cash), field('Montant', f.amount), field('Date', f.date)),
      el('div', { className: 'grid3' }, field('Mode', f.method), field('Référence', f.ref)), el('button', { type: 'submit', textContent: 'Enregistrer le règlement' }));
  }

  // ---------- Fournisseurs ----------
  async function billsView() {
    go('bill');
    const [r, ps] = await Promise.all([sb.from('acct_bills').select('*').order('created_at', { ascending: false }).limit(200), parties('fournisseur')]);
    if (r.error) return fail(r.error);
    const nm = new Map(ps.map((p) => [p.id, p.name])); const t = today();
    body.replaceChildren(el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Facture fournisseur', onclick: () => billEditor(null) })),
      el('div', { className: 'list' }, ...(r.data.length ? r.data.map((b) => {
        const late = ['comptabilisee', 'payee_partielle'].includes(b.status) && b.due_date && b.due_date < t;
        return el('button', { className: 'row' + (late ? ' lowrow' : ''), onclick: () => billEditor(b.id) }, el('strong', { textContent: `${b.number || 'Brouillon'} · ${nm.get(b.supplier_id) || ''} ${b.supplier_ref ? '(' + b.supplier_ref + ')' : ''}` }),
          el('small', { textContent: `${BST[b.status]} · TTC ${fmt(b.total_ttc)} · reste ${fmt(b.total_ttc ? b.total_ttc - b.paid : 0)}${late ? ' · ⚠ échue' : ''}` }));
      }) : [el('p', { textContent: 'Aucune facture fournisseur.' })])));
  }

  async function billEditor(id) {
    const [ps, pj, acc, cash, setg] = await Promise.all([parties('fournisseur'), projects(), sb.from('acct_accounts').select('number,label').eq('active', true).eq('postable', true).or('number.like.6%,number.like.2%').order('number'),
      cashAccounts(), sb.from('tenant_settings').select('vat_rate').single()]);
    const vat = num(setg.data?.vat_rate ?? 18); const accs = acc.data || [];
    let b = { status: 'brouillon', supplier_id: '', supplier_ref: '', pole: 'btp', project_id: '', bill_date: today(), due_date: '', notes: '', number: null }; let lines = [{ designation: '', amount_ht: 0, vat_rate: vat, account_number: '601' }];
    if (id) {
      const [a, l] = await Promise.all([sb.from('acct_bills').select('*').eq('id', id).single(), sb.from('acct_bill_lines').select('*').eq('bill_id', id)]);
      if (a.error || l.error) return fail(a.error || l.error);
      b = a.data; lines = l.data;
    }
    const editable = canWrite && b.status === 'brouillon';
    const f = { sup: select([['', '— Fournisseur —'], ...ps.map((p) => [p.id, p.name])], b.supplier_id || ''), ref: el('input', { value: b.supplier_ref || '', maxLength: 60, placeholder: 'N° facture fournisseur' }),
      pole: select(POLES, b.pole || 'btp'), project: select([['', '— Chantier —'], ...pj.map((p) => [p.id, `${p.code} ${p.name}`])], b.project_id || ''),
      date: el('input', { type: 'date', value: b.bill_date }), due: el('input', { type: 'date', value: b.due_date || '' }), notes: el('textarea', { rows: 2, maxLength: 1000, value: b.notes || '' }) };
    Object.values(f).forEach((n) => { n.disabled = !editable; });
    const rows = []; const tbody = el('tbody'); const totals = el('div', { className: 'totals' });
    const calc = () => { const ht = rows.reduce((s, r) => s + num(r.amt.value), 0); const v = rows.reduce((s, r) => s + Math.round(num(r.amt.value) * num(r.vat.value) / 100), 0);
      totals.replaceChildren(...[['HT', ht], ['TVA', v], ['TTC', ht + v]].map(([l, x]) => el('div', {}, el('span', { textContent: l }), el('b', { textContent: fmt(x) })))); };
    const add = (l) => {
      const r = { d: el('input', { value: l.designation, maxLength: 300, required: true }), amt: el('input', { type: 'number', min: 1, step: 1, value: l.amount_ht }), vat: el('input', { type: 'number', min: 0, max: 30, step: 0.5, value: l.vat_rate }),
        acc: select(accs.map((a) => [a.number, `${a.number} ${a.label}`]), l.account_number) };
      Object.values(r).forEach((n) => { n.disabled = !editable; n.oninput = n.onchange = calc; });
      const tr = el('tr', {}, el('td', {}, r.d), el('td', {}, r.amt), el('td', {}, r.vat), el('td', {}, r.acc), el('td', {}, el('button', { type: 'button', className: 'ghost sm', textContent: '✕', disabled: !editable, onclick: () => { rows.splice(rows.indexOf(r), 1); tr.remove(); calc(); } })));
      rows.push(r); tbody.append(tr);
    };
    lines.forEach(add); calc();
    const payBox = canWrite && id && ['comptabilisee', 'payee_partielle'].includes(b.status) ? payForm(cash, b.total_ttc - b.paid, (v) =>
      act(sb.rpc('acct_record_payment', { p_kind: 'fournisseur', p_party: null, p_invoice: null, p_bill: id, p_cash: v.cash, p_amount: v.amount, p_date: v.date, p_method: v.method, p_ref: v.ref }),
        (r) => r === 'en_validation' ? 'Paiement soumis à validation' : 'Paiement enregistré', billsView)) : null;
    body.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      if (!f.sup.value || !rows.length) return fail({ message: 'Fournisseur et au moins une ligne' });
      act(sb.rpc('acct_save_bill', { p_bill: { id: id || '', supplier_id: f.sup.value, supplier_ref: f.ref.value.trim(), pole: f.pole.value, project_id: f.project.value, bill_date: f.date.value, due_date: f.due.value, notes: f.notes.value.trim() },
        p_lines: rows.map((r) => ({ designation: r.d.value.trim(), amount_ht: num(r.amt.value), vat_rate: num(r.vat.value), account_number: r.acc.value })) }), 'Brouillon enregistré', billsView);
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Fournisseurs', onclick: billsView }), el('h2', { textContent: `Facture fournisseur ${b.number || '(brouillon)'} · ${BST[b.status]}` }),
      el('div', { className: 'grid3' }, field('Fournisseur', f.sup), field('N° fournisseur', f.ref), field('Pôle (analytique)', f.pole)), el('div', { className: 'grid3' }, field('Chantier', f.project), field('Date', f.date), field('Échéance', f.due)),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Désignation', 'HT', 'TVA %', 'Compte', ''].map((h) => el('th', { textContent: h })))), tbody)),
      editable && el('button', { type: 'button', className: 'ghost', textContent: '+ Ligne', onclick: () => { add({ designation: '', amount_ht: 0, vat_rate: vat, account_number: '601' }); calc(); } }),
      totals, field('Notes', f.notes),
      el('div', { className: 'actions' }, editable && el('button', { type: 'submit', textContent: 'Enregistrer' }),
        editable && id && el('button', { type: 'button', textContent: 'Comptabiliser', onclick: () => confirm('Comptabiliser : écriture au journal des achats. Continuer ?') && act(sb.rpc('acct_post_bill', { p_id: id }), (n) => 'Comptabilisée : ' + n, billsView) }),
        editable && id && el('button', { type: 'button', className: 'danger', textContent: 'Supprimer le brouillon', onclick: () => confirm('Supprimer ?') && act(sb.from('acct_bills').delete().eq('id', id), 'Supprimé', billsView) }))), payBox);
  }

  // ---------- Règlements ----------
  async function paymentsView() {
    go('pay');
    const [r, ps] = await Promise.all([sb.from('acct_payments').select('*').order('created_at', { ascending: false }).limit(200), sb.from('parties').select('id,name').limit(1000)]);
    if (r.error) return fail(r.error);
    const nm = new Map((ps.data || []).map((p) => [p.id, p.name]));
    body.replaceChildren(el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Type', 'Tiers', 'Mode', 'Réf.', 'Montant', 'Statut'].map((h) => el('th', { textContent: h })))),
      el('tbody', {}, r.data.map((p) => el('tr', {}, el('td', { textContent: p.pay_date }), el('td', { textContent: p.kind }), el('td', { textContent: nm.get(p.party_id) || '' }), el('td', { textContent: p.method }),
        el('td', { textContent: p.ref || '' }), el('td', { className: 'r', textContent: fmt(p.amount) }), el('td', { textContent: p.status })))))),
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Date', 'Type', 'Tiers', 'Mode', 'Réf', 'Montant', 'Statut'], ...r.data.map((p) => [p.pay_date, p.kind, nm.get(p.party_id) || '', p.method, p.ref || '', p.amount, p.status])], 'reglements.csv') }));
  }
  invoicesView();
}
