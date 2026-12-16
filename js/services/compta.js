import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';
import { MODULES } from '../modules.js';

const POLES = MODULES.map((m) => [m.code, m.label]);

export async function mount(root, { sb, acctWrite: admin }) {
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(ok), after(data)); };
  const tabs = el('nav', { className: 'tabs' }); const body = tidy(el('div')); root.replaceChildren(tabs, body);
  const go = (k) => tabs.replaceChildren(...[['bal', 'Balance', balance], ['gl', 'Grand livre', ledger], ['jr', 'Journaux', journal], ['od', 'Saisie OD', manual], ['pole', 'Résultat par pôle', poles],
    ['yr', 'Exercices', years], ['plan', 'Plan comptable', plan], ['cfg', 'Paramètres', settings]].map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const y0 = () => `${new Date().getFullYear()}-01-01`; const y1 = () => `${new Date().getFullYear()}-12-31`;
  const range = (cb) => { const a = el('input', { type: 'date', value: y0() }), b = el('input', { type: 'date', value: y1() }); a.onchange = b.onchange = cb; return { a, b, node: el('div', { className: 'grid3' }, field('Du', a), field('Au', b)) }; };
  const table = (heads, rows, foot) => el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...heads.map((h) => el('th', { textContent: h })))), el('tbody', {}, rows.map((r) => el('tr', {}, ...r.map((c, i) => el('td', { className: typeof c === 'number' ? 'r' : '', textContent: typeof c === 'number' ? fmt(c) : c }))))), foot && el('tfoot', {}, el('tr', {}, ...foot.map((c) => el('th', { className: typeof c === 'number' ? 'r' : '', textContent: typeof c === 'number' ? fmt(c) : c })))))); 

  async function balance() {
    go('bal'); const out = el('div'); const r = range(load);
    async function load() {
      const { data, error } = await sb.rpc('acct_balance', { p_from: r.a.value, p_to: r.b.value }); if (error) return fail(error);
      const d = data.reduce((s, x) => s + num(x.debit), 0), c = data.reduce((s, x) => s + num(x.credit), 0);
      out.replaceChildren(table(['Compte', 'Libellé', 'Débit', 'Crédit', 'Solde D', 'Solde C'], data.map((x) => [x.account, x.label, num(x.debit), num(x.credit), Math.max(0, num(x.debit) - num(x.credit)), Math.max(0, num(x.credit) - num(x.debit))]), ['', 'Totaux', d, c, '', '']),
        el('p', { className: d === c ? 'muted' : 'err', textContent: d === c ? 'Balance équilibrée.' : '⚠ Balance déséquilibrée !' }),
        el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Compte', 'Libellé', 'Débit', 'Crédit'], ...data.map((x) => [x.account, x.label, x.debit, x.credit])], 'balance.csv') }));
    }
    body.replaceChildren(r.node, out); load();
  }

  async function ledger() {
    go('gl'); const acc = (await sb.from('acct_accounts').select('number,label').order('number')).data || [];
    const s = select(acc.map((a) => [a.number, `${a.number} ${a.label}`]), '411'); const out = el('div'); const r = range(load); s.onchange = load;
    async function load() {
      const { data, error } = await sb.from('acct_lines').select('debit,credit,label,pole,acct_entries!inner(entry_date,number,label,journal_code)').eq('account', s.value)
        .gte('acct_entries.entry_date', r.a.value).lte('acct_entries.entry_date', r.b.value).limit(1000); if (error) return fail(error);
      const rows = data.sort((a, b) => a.acct_entries.entry_date.localeCompare(b.acct_entries.entry_date) || a.acct_entries.number.localeCompare(b.acct_entries.number)); let run = 0;
      out.replaceChildren(table(['Date', 'Pièce', 'Libellé', 'Pôle', 'Débit', 'Crédit', 'Solde'], rows.map((l) => { run += num(l.debit) - num(l.credit); return [l.acct_entries.entry_date, l.acct_entries.number, l.label || l.acct_entries.label, l.pole || '', num(l.debit), num(l.credit), run]; })),
        el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Date', 'Pièce', 'Libellé', 'Débit', 'Crédit'], ...rows.map((l) => [l.acct_entries.entry_date, l.acct_entries.number, l.label || l.acct_entries.label, l.debit, l.credit])], `grand-livre-${s.value}.csv`) }));
    }
    body.replaceChildren(field('Compte', s), r.node, out); load();
  }

  async function journal() {
    go('jr'); const j = select([['', 'Tous les journaux'], ['VE', 'Ventes'], ['AC', 'Achats'], ['CA', 'Caisse'], ['BQ', 'Banque'], ['OD', 'Opérations diverses'], ['AN', 'À-nouveaux']], ''); const out = el('div', { className: 'list' }); j.onchange = load;
    async function load() {
      let q = sb.from('acct_entries').select('id,number,entry_date,label,journal_code,source_type,reversal_of,acct_lines(account,debit,credit,pole)').order('entry_date', { ascending: false }).order('number', { ascending: false }).limit(100);
      if (j.value) q = q.eq('journal_code', j.value); const { data, error } = await q; if (error) return fail(error);
      out.replaceChildren(...data.map((e) => el('div', { className: 'row' }, el('strong', { textContent: `${e.number} · ${e.entry_date} · ${e.label}` }),
        el('small', { textContent: e.acct_lines.map((l) => `${l.account} ${l.debit > 0 ? 'D ' + fmt(l.debit) : 'C ' + fmt(l.credit)}${l.pole ? ' [' + l.pole + ']' : ''}`).join('  |  ') }),
        admin && !e.source_type && !e.reversal_of && el('div', { className: 'actions' }, el('button', { className: 'ghost sm', textContent: 'Contre-passer', onclick: () => { const why = prompt('Motif de la contre-passation (obligatoire) :'); if (!why?.trim()) return;
          act(sb.rpc('acct_reverse', { p_entry: e.id, p_date: today(), p_reason: why }), 'Contre-passation passée', load); } })))));
    }
    body.replaceChildren(field('Journal', j), out); load();
  }

  async function manual() {
    go('od'); if (!admin) { body.replaceChildren(el('p', { textContent: 'Saisie réservée aux administrateurs.' })); return; }
    const acc = (await sb.from('acct_accounts').select('number,label').eq('active', true).eq('postable', true).order('number')).data || [];
    const ps = (await sb.from('parties').select('id,name').eq('active', true).order('name').limit(500)).data || [];
    const f = { j: select([['OD', 'Opérations diverses'], ['AN', 'À-nouveaux']], 'OD'), date: el('input', { type: 'date', value: today(), required: true }), label: el('input', { required: true, minLength: 2, maxLength: 200 }), ref: el('input', { maxLength: 60 }) };
    const rows = []; const tbody = el('tbody'); const st = el('p', { className: 'muted' });
    const chk = () => { const d = rows.reduce((s, r) => s + num(r.d.value), 0), c = rows.reduce((s, r) => s + num(r.c.value), 0); st.textContent = `Débit ${fmt(d)} · Crédit ${fmt(c)} · ${d === c && d > 0 ? '✔ équilibrée' : 'écart ' + fmt(d - c)}`; st.className = d === c && d > 0 ? 'muted' : 'err'; };
    const add = () => { const r = { a: select(acc.map((x) => [x.number, `${x.number} ${x.label}`]), ''), p: select([['', '— Tiers —'], ...ps.map((p) => [p.id, p.name])], ''), pole: select([['', '— Pôle —'], ...POLES], ''),
      d: el('input', { type: 'number', min: 0, step: 1, value: 0 }), c: el('input', { type: 'number', min: 0, step: 1, value: 0 }) }; r.d.oninput = r.c.oninput = chk;
      const tr = el('tr', {}, el('td', {}, r.a), el('td', {}, r.p), el('td', {}, r.pole), el('td', {}, r.d), el('td', {}, r.c), el('td', {}, el('button', { type: 'button', className: 'ghost sm', textContent: '✕', onclick: () => { rows.splice(rows.indexOf(r), 1); tr.remove(); chk(); } }))); rows.push(r); tbody.append(tr); };
    add(); add(); chk();
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('acct_manual_entry', { p_journal: f.j.value, p_date: f.date.value, p_label: f.label.value.trim(), p_ref: f.ref.value.trim(), p_lines:
      rows.map((r) => ({ account: r.a.value, party_id: r.p.value, pole: r.pole.value, debit: num(r.d.value), credit: num(r.c.value) })).filter((l) => l.debit > 0 || l.credit > 0) }), 'Écriture passée', manual); } },
      el('h3', { textContent: 'Écriture manuelle (immuable une fois passée)' }), el('div', { className: 'grid3' }, field('Journal', f.j), field('Date', f.date), field('Référence', f.ref)), field('Libellé', f.label),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Compte', 'Tiers (40x/41x)', 'Pôle (6x/7x)', 'Débit', 'Crédit', ''].map((h) => el('th', { textContent: h })))), tbody)),
      el('button', { type: 'button', className: 'ghost', textContent: '+ Ligne', onclick: add }), st, el('button', { type: 'submit', textContent: 'Passer l\'écriture' })));
  }

  async function poles() {
    go('pole'); const out = el('div'); const r = range(load);
    async function load() {
      const { data, error } = await sb.rpc('acct_pole_result', { p_from: r.a.value, p_to: r.b.value }); if (error) return fail(error);
      const lab = new Map(MODULES.map((m) => [m.code, m.label])); const sum = (k) => data.reduce((s, x) => s + num(x[k]), 0);
      out.replaceChildren(table(['Pôle', 'Produits', 'Charges', 'Résultat', 'Transferts internes reçus (produits)', 'Transferts internes versés (charges)'], data.map((x) => [lab.get(x.pole) || x.pole, num(x.produits), num(x.charges), num(x.resultat), num(x.interne_produits), num(x.interne_charges)]),
        ['CONSOLIDÉ (hors internes)', sum('produits'), sum('charges'), sum('resultat'), '', '']),
        el('p', { className: 'muted', textContent: 'Les transferts internes (ex. vente matériaux → chantier) sont affichés par pôle mais exclus du consolidé : aucun double comptage.' }));
    }
    body.replaceChildren(r.node, out); load();
  }

  async function years() {
    go('yr'); const { data, error } = await sb.from('acct_years').select('*').order('start_date', { ascending: false }); if (error) return fail(error);
    const y = el('input', { type: 'number', min: 2000, max: 2100, value: new Date().getFullYear() + 1 });
    body.replaceChildren(table(['Exercice', 'Début', 'Fin', 'Statut', ''], data.map((x) => [x.label, x.start_date, x.end_date, x.closed ? 'Clôturé' : 'Ouvert', ''])),
      el('div', { className: 'list' }, ...data.map((x) => admin && el('div', { className: 'actions' }, el('span', { textContent: x.label }),
        el('button', { className: 'ghost sm', textContent: x.closed ? 'Rouvrir (direction)' : 'Clôturer', onclick: () => confirm(x.closed ? 'Rouvrir ?' : 'Clôturer ' + x.label + ' ? Plus aucune écriture possible.') && act(sb.rpc('acct_set_year_closed', { p_id: x.id, p_closed: !x.closed }), 'OK', years) })))),
      admin && el('form', { className: 'inline', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('acct_open_year', { p_label: String(y.value), p_start: `${y.value}-01-01`, p_end: `${y.value}-12-31` }), 'Exercice ouvert', years); } }, y, el('button', { type: 'submit', textContent: 'Ouvrir l\'exercice' })),
      el('p', { className: 'muted', textContent: 'La clôture verrouille les écritures. L\'affectation du résultat et les états financiers SYSCOHADA complets restent à produire avec l\'expert-comptable.' }));
  }

  async function plan() {
    go('plan'); const { data, error } = await sb.from('acct_accounts').select('*').order('number').limit(1000); if (error) return fail(error);
    const f = { n: el('input', { pattern: '[1-9][0-9]{1,7}', required: true, placeholder: 'N° (ex. 6051)' }), l: el('input', { required: true, minLength: 2, maxLength: 160, placeholder: 'Libellé' }) };
    body.replaceChildren(el('p', { className: 'muted', textContent: 'Socle SYSCOHADA révisé à valider et compléter par l\'expert-comptable (sous-comptes de TVA, amortissements, etc.).' }),
      admin && el('form', { className: 'inline', onsubmit: (e) => { e.preventDefault(); act(sb.from('acct_accounts').insert({ number: f.n.value.trim(), label: f.l.value.trim() }), 'Compte ajouté', plan); } }, f.n, f.l, el('button', { type: 'submit', textContent: 'Ajouter' })),
      table(['N°', 'Libellé', 'Actif'], data.map((a) => [a.number, a.label, a.active ? 'oui' : 'non'])));
  }

  async function settings() {
    go('cfg'); const { data, error } = await sb.from('tenant_settings').select('*').single(); if (error) return fail(error); const s = data;
    const f = Object.fromEntries(['legal_name', 'tax_id', 'rccm', 'tax_regime', 'address', 'phone', 'email', 'invoice_footer', 'einvoice_provider', 'immosuite_url'].map((k) => [k, el('input', { value: s[k] || '', maxLength: 300 })]));
    f.vat_rate = el('input', { type: 'number', min: 0, max: 30, step: 0.5, value: s.vat_rate }); const ei = el('input', { type: 'checkbox', checked: s.einvoice_enabled });
    Object.values(f).forEach((n) => { n.disabled = !admin; }); ei.disabled = !admin;
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); const row = Object.fromEntries(Object.entries(f).map(([k, n]) => [k, n.value.trim() || null])); row.vat_rate = num(f.vat_rate.value) || 18; row.einvoice_enabled = ei.checked;
      act(sb.from('tenant_settings').update(row).eq('tenant_id', s.tenant_id), 'Paramètres enregistrés', settings); } },
      el('h3', { textContent: 'Identité fiscale (mentions des factures)' }), field('Raison sociale', f.legal_name), el('div', { className: 'grid3' }, field('NCC', f.tax_id), field('RCCM', f.rccm), field('Régime d\'imposition', f.tax_regime)),
      field('Adresse', f.address), el('div', { className: 'grid3' }, field('Téléphone', f.phone), field('E-mail', f.email), field('TVA par défaut %', f.vat_rate)), field('Pied de facture', f.invoice_footer),
      el('h3', { textContent: 'Facture électronique (point d\'extension)' }), el('label', { className: 'chk' }, ei, 'Mettre en file d\'envoi chaque facture émise'), field('Fournisseur / plateforme', f.einvoice_provider),
      el('p', { className: 'muted', textContent: 'Les factures émises sont placées dans la file `acct_einvoice_outbox` (charge utile neutre). Le connecteur vers la plateforme fiscale reste à brancher (Edge Function) : voir docs/EINVOICE_EXTENSION.md.' }),
      el('h3', { textContent: 'ImmoSuite' }), field('URL ImmoSuite (https://…)', f.immosuite_url),
      admin && el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }
  balance();
}
