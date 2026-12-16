// Finance d'un pôle (caisse · validations · comptabilité) — noyau partagé par toutes les applications métier.
// Moteur : fonctions pole_* (0016) au-dessus d'acct_* et approvals. Aucun calcul comptable côté client.
import { el, num, fmt, select, toast, downloadCsv } from '../ui.js';

const TABS = [['caisse', '💰 Caisse'], ['valid', '✅ Validations'], ['compta', '📒 Comptabilité']];
const KIND = { caisse: 'Caisse', banque: 'Banque', mobile_money: 'Mobile money' };
const APR = { pending: 'En attente', approved: 'Approuvée', rejected: 'Refusée', cancelled: 'Annulée' };
const today = () => new Date().toISOString().slice(0, 10);
const monthStart = () => today().slice(0, 8) + '01';
const inp = (o) => el('input', o);
const sel = (o, v, name) => { const s = select(o, v); s.name = name; s.ariaLabel = name; return s; };
const panel = (t, ...k) => el('section', { className: 'panel' }, t && el('h3', { textContent: t }), ...k);
const tbl = (h, rows) => el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...h.map((x) => el('th', { textContent: x })))), el('tbody', {}, rows)));
const td = (t, c = '') => el('td', { className: c, textContent: t ?? '' });
const tag = (c, t) => el('span', { className: 'badge b-' + c, textContent: t });
const rows0 = (n, msg) => (n ? [] : [el('tr', {}, el('td', { colSpan: 9, className: 'muted', textContent: msg }))]);

export async function render(ctx, pole, tab = 'caisse', base = '#/finance', subTab = 'journal') {
  const { sb, canWrite, admin, fail, reload } = ctx;
  if (!TABS.some((t) => t[0] === tab)) tab = 'caisse';
  const rpc = (f, a, ok, after = reload) => sb.rpc(f, a).then(({ data, error }) => (error ? fail(error) : (toast(ok(data)), after())));
  const nav = el('nav', { className: 'tabs', ariaLabel: 'Finance' }, TABS.map(([k, l]) => el('a', { className: 'tab' + (k === tab ? ' on' : ''), href: `${base}/${k}`, textContent: l })));
  const head = el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Finance du pôle' }), el('p', { className: 'muted', textContent: 'Caisse, validations hiérarchiques et comptabilité SYSCOHADA du pôle.' })));
  const body = await ({ caisse, valid, compta }[tab])();
  return el('div', { className: 'page' }, head, nav, body);

  // ---------- Caisse ----------
  async function caisse() {
    const [cs, mv] = await Promise.all([sb.rpc('pole_caisses', { p_pole: pole }), sb.rpc('pole_cash_moves', { p_pole: pole, p_from: monthStart(), p_to: today(), p_limit: 200 })]);
    if (cs.error || mv.error) throw cs.error || mv.error;
    const total = cs.data.reduce((s, c) => s + num(c.balance), 0);
    const kpis = el('div', { className: 'kpis' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Trésorerie du pôle' }), el('b', { textContent: fmt(total) })),
      ...cs.data.map((c) => el('div', { className: 'kpi' }, el('small', { textContent: `${c.name} · ${KIND[c.kind]}` }), el('b', { textContent: fmt(c.balance) }))));
    let accounts = [];
    if (canWrite && cs.data.length) {
      const a = await sb.from('acct_accounts').select('number,label').eq('active', true).eq('postable', true).order('number');
      accounts = (a.data || []).filter((x) => !/^(57|52|54|58)/.test(x.number)).map((x) => [x.number, `${x.number} ${x.label}`]);
    }
    const f = { cash: select(cs.data.map((c) => [c.id, c.name]), cs.data[0]?.id), kind: select([['decaissement', 'Sortie'], ['encaissement', 'Entrée']], 'decaissement'), amount: inp({ type: 'number', min: 1, step: 1, required: true, placeholder: 'Montant F', ariaLabel: 'Montant' }),
      date: inp({ type: 'date', value: today(), required: true }), label: inp({ required: true, minLength: 3, maxLength: 200, placeholder: 'Libellé / motif', ariaLabel: 'Motif' }), account: select(accounts, '605') };
    const form = canWrite && cs.data.length ? el('form', { className: 'inline', onsubmit: async (ev) => { ev.preventDefault();
      const { data, error } = await sb.rpc('pole_cash_operation', { p_cash: f.cash.value, p_kind: f.kind.value, p_amount: Math.round(num(f.amount.value)), p_date: f.date.value, p_label: f.label.value.trim(), p_account: f.account.value, p_project: null });
      if (error) return fail(error);
      toast(data ? 'Opération enregistrée' : 'Validation requise : demande envoyée. Refaites l\'opération après approbation.'); reload(); } },
      f.cash, f.kind, f.amount, f.date, f.account, f.label, el('button', { type: 'submit', textContent: 'Enregistrer' })) : null;
    const setup = admin && el('form', { className: 'inline', onsubmit: (ev) => { ev.preventDefault(); const x = ev.target;
      rpc('pole_cash_create', { p_pole: pole, p_name: x.nm.value.trim(), p_kind: x.kd.value }, () => 'Caisse créée'); } },
      inp({ name: 'nm', required: true, minLength: 2, maxLength: 80, placeholder: 'Nouvelle caisse / banque', ariaLabel: 'Nom' }), sel(Object.entries(KIND), 'caisse', 'kd'), el('button', { type: 'submit', textContent: 'Créer' }));
    const thr = admin && el('form', { className: 'inline', onsubmit: (ev) => { ev.preventDefault(); const x = ev.target;
      rpc('pole_set_threshold', { p_pole: pole, p_threshold: Math.round(num(x.th.value)), p_role: x.rl.value }, () => 'Seuil enregistré'); } },
      inp({ name: 'th', type: 'number', min: 0, step: 1, required: true, placeholder: 'Seuil de validation F', ariaLabel: 'Seuil' }), sel([['manager', 'Responsable'], ['admin', 'Administrateur'], ['owner', 'Propriétaire']], 'manager', 'rl'), el('button', { type: 'submit', textContent: 'Définir le seuil' }));
    const csv = () => downloadCsv([['Date', 'Pièce', 'Caisse', 'Libellé', 'Entrée', 'Sortie'], ...mv.data.map((m) => [m.entry_date, m.number, m.cash, m.label, m.debit, m.credit])], 'caisse.csv');
    return el('div', {}, kpis,
      cs.data.length ? null : panel(null, el('p', { className: 'muted', textContent: admin ? 'Créez la première caisse du pôle.' : 'Aucune caisse : demandez à un administrateur d\'en créer une.' })),
      form && panel('Opération de caisse', form), setup && panel('Caisses et seuils', setup, thr),
      panel('Mouvements du mois', tbl(['Date', 'Pièce', 'Caisse', 'Libellé', 'Entrée', 'Sortie'], [...mv.data.map((m) => el('tr', {}, td(m.entry_date), td(m.number), td(m.cash), td(m.label), td(num(m.debit) ? fmt(m.debit) : '', 'r'), td(num(m.credit) ? fmt(m.credit) : '', 'r'))), ...rows0(mv.data.length, 'Aucun mouvement.')]),
        mv.data.length ? el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: csv })) : null));
  }

  // ---------- Validations ----------
  async function valid() {
    const r = await sb.rpc('pole_approvals', { p_pole: pole, p_status: 'tous' });
    if (r.error) throw r.error;
    const pend = r.data.filter((a) => a.status === 'pending');
    const decide = (a, ok) => { const note = ok ? null : prompt('Motif du refus (obligatoire)'); if (!ok && !note) return;
      rpc('decide_approval', { p_id: a.id, p_approve: ok, p_note: note }, () => (ok ? 'Demande approuvée' : 'Demande refusée')); };
    const row = (a) => el('tr', {}, td(a.created_at.slice(0, 10)), td(a.title), td(fmt(a.amount), 'r'), td(a.required_role || ''), el('td', {}, tag(a.status === 'approved' ? 'approuve' : a.status === 'pending' ? 'provisoire' : 'annule', APR[a.status])), td(a.decision_note || ''),
      el('td', {}, a.status === 'pending' && ctx.role !== 'user' && [el('button', { className: 'ghost sm', textContent: 'Approuver', onclick: () => decide(a, true) }), el('button', { className: 'ghost sm', textContent: 'Refuser', onclick: () => decide(a, false) })]));
    return el('div', {}, el('div', { className: 'kpis compact' }, el('div', { className: 'kpi' }, el('small', { textContent: 'À valider' }), el('b', { textContent: String(pend.length) }))),
      panel('Demandes de validation du pôle', el('p', { className: 'muted', textContent: 'Les sorties au-delà du seuil exigent l\'approbation d\'un niveau supérieur. Le demandeur ne valide jamais sa propre demande.' }),
        tbl(['Date', 'Objet', 'Montant', 'Niveau requis', 'Statut', 'Note', ''], [...r.data.map(row), ...rows0(r.data.length, 'Aucune demande.')])));
  }

  // ---------- Comptabilité (sous-onglets : une vue à la fois, sans longue page) ----------
  async function compta() {
    if (ctx.role === 'user') return panel('Comptabilité', el('p', { className: 'muted', textContent: 'Réservée aux responsables.' }));
    const isMgr = ['manager', 'admin', 'owner'].includes(ctx.role), isDir = ['admin', 'owner'].includes(ctx.role);
    const SUB = [['journal', '📓 Journal'], ['gl', '📚 Grand livre'], ['balance', '⚖️ Balance'], ['resultat', '📊 Résultat'], ['treso', '💵 Trésorerie'],
      ...(isMgr && canWrite ? [['od', '✍️ OD']] : []), ...(isDir ? [['fec', '📤 Export FEC']] : [])];
    const sub = SUB.some((x) => x[0] === subTab) ? subTab : 'journal';
    const q = new URLSearchParams(location.hash.split('?')[1] || ''), from = q.get('from') || monthStart(), to = q.get('to') || today(), acc = q.get('acc') || '';
    const href = (k, extra = {}) => `${base}/compta/${k}?` + new URLSearchParams({ from, to, ...(acc ? { acc } : {}), ...extra });
    const subNav = el('nav', { className: 'tabs sub', ariaLabel: 'États comptables' }, SUB.map(([k, l]) => el('a', { className: 'tab' + (k === sub ? ' on' : ''), href: href(k), textContent: l })));
    const d1 = inp({ type: 'date', value: from, ariaLabel: 'Du' }), d2 = inp({ type: 'date', value: to, ariaLabel: 'Au' });
    const go = (a, b) => { location.hash = href(sub, { from: a, to: b }); };
    const yr = today().slice(0, 4), qm = Math.floor(new Date().getMonth() / 3) * 3;
    const preset = (l, a, b) => el('button', { type: 'button', className: 'chip', textContent: l, onclick: () => go(a, b) });
    const bar = el('form', { className: 'inline period', onsubmit: (ev) => { ev.preventDefault(); go(d1.value, d2.value); } }, d1, d2, el('button', { type: 'submit', textContent: 'Appliquer' }),
      preset('Ce mois', monthStart(), today()), preset('Trimestre', `${yr}-${String(qm + 1).padStart(2, '0')}-01`, today()), preset('Exercice', `${yr}-01-01`, today()));
    const view = await ({ journal, gl, balance, resultat, treso, od, fec }[sub])();
    return el('div', {}, subNav, bar, view);

    async function journal() {
      const led = await sb.rpc('pole_ledger', { p_pole: pole, p_from: from, p_to: to, p_limit: 1000 });
      if (led.error) throw led.error;
      const search = inp({ type: 'search', placeholder: 'Filtrer : pièce, libellé, compte…', ariaLabel: 'Filtrer' });
      const out = el('tbody'), foot = el('tfoot');
      const draw = () => { const v = search.value.trim().toLowerCase(); const rows = led.data.filter((l) => !v || `${l.number} ${l.label} ${l.account}`.toLowerCase().includes(v));
        out.replaceChildren(...rows.map((l) => el('tr', {}, td(l.entry_date), td(l.number), td(l.journal_code), td(l.label), td(l.account), td(num(l.debit) ? fmt(l.debit) : '', 'r'), td(num(l.credit) ? fmt(l.credit) : '', 'r'))), ...rows0(rows.length, 'Aucune écriture sur la période.'));
        foot.replaceChildren(el('tr', { className: 'tot' }, td('Totaux', ''), td(''), td(''), td(''), td(''), td(fmt(rows.reduce((a, l) => a + num(l.debit), 0)), 'r'), td(fmt(rows.reduce((a, l) => a + num(l.credit), 0)), 'r'))); };
      search.oninput = draw; draw();
      const csv = () => downloadCsv([['Date', 'Pièce', 'Journal', 'Libellé', 'Compte', 'Débit', 'Crédit'], ...led.data.map((l) => [l.entry_date, l.number, l.journal_code, l.label, l.account, l.debit, l.credit])], 'journal-pole.csv');
      return panel('Journal des écritures', el('div', { className: 'bar-top' }, search, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: csv })),
        el('div', { className: 'table-wrap tall' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Pièce', 'Jnl', 'Libellé', 'Compte', 'Débit', 'Crédit'].map((h) => el('th', { textContent: h })))), out, foot)),
        led.data.length >= 1000 ? el('p', { className: 'muted', textContent: 'Affichage limité à 1 000 lignes : réduisez la période.' }) : null);
    }

    async function gl() {
      const tb = await sb.rpc('pole_trial_balance', { p_pole: pole, p_from: from, p_to: to });
      if (tb.error) throw tb.error;
      const pick = select(tb.data.map((x) => [x.account, `${x.account} · ${x.label}`]), acc || tb.data[0]?.account);
      pick.ariaLabel = 'Compte'; pick.onchange = () => { location.hash = href('gl', { acc: pick.value }); };
      if (!tb.data.length) return panel('Grand livre', empty0('Aucun compte mouvementé sur la période.'));
      const cur = pick.value;
      const r = await sb.rpc('pole_account_ledger', { p_pole: pole, p_account: cur, p_from: from, p_to: to });
      if (r.error) throw r.error;
      const rows = r.data.map((l) => el('tr', { className: l.seq === 0 ? 'open' : '' }, td(l.seq === 0 ? '' : l.entry_date), td(l.number), td(l.label), td(num(l.debit) ? fmt(l.debit) : '', 'r'), td(num(l.credit) ? fmt(l.credit) : '', 'r'), td(fmt(l.balance) + (num(l.balance) < 0 ? ' (C)' : num(l.balance) > 0 ? ' (D)' : ''), 'r')));
      return panel('Grand livre par compte', el('div', { className: 'bar-top' }, pick), el('div', { className: 'table-wrap tall' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Pièce', 'Libellé', 'Débit', 'Crédit', 'Solde'].map((h) => el('th', { textContent: h })))), el('tbody', {}, rows))));
    }

    async function balance() {
      const tb = await sb.rpc('pole_trial_balance', { p_pole: pole, p_from: from, p_to: to });
      if (tb.error) throw tb.error;
      const D = (n) => (num(n) > 0 ? fmt(n) : ''), C = (n) => (num(n) < 0 ? fmt(-num(n)) : '');
      const sum = (f) => tb.data.reduce((a, x) => a + num(f(x)), 0);
      const ok = sum((x) => x.debit) === sum((x) => x.credit) && sum((x) => x.close_net) === 0;
      const rows = tb.data.map((x) => el('tr', {}, td(x.account), td(x.label), td(D(x.open_net), 'r'), td(C(x.open_net), 'r'), td(num(x.debit) ? fmt(x.debit) : '', 'r'), td(num(x.credit) ? fmt(x.credit) : '', 'r'), td(D(x.close_net), 'r'), td(C(x.close_net), 'r')));
      const posD = (f) => tb.data.reduce((a, x) => a + Math.max(num(f(x)), 0), 0), posC = (f) => tb.data.reduce((a, x) => a + Math.max(-num(f(x)), 0), 0);
      const csv = () => downloadCsv([['Compte', 'Libellé', 'Report débit', 'Report crédit', 'Débit', 'Crédit', 'Solde débiteur', 'Solde créditeur'], ...tb.data.map((x) => [x.account, x.label, Math.max(num(x.open_net), 0), Math.max(-num(x.open_net), 0), x.debit, x.credit, Math.max(num(x.close_net), 0), Math.max(-num(x.close_net), 0)])], 'balance-pole.csv');
      return panel('Balance générale du pôle', el('p', { className: ok ? 'good' : 'bad', textContent: ok ? '✔ Balance équilibrée (débit = crédit)' : '⚠ Déséquilibre détecté : contrôle requis' }),
        el('div', { className: 'table-wrap tall' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Compte', 'Libellé', 'Report D', 'Report C', 'Mvts D', 'Mvts C', 'Solde D', 'Solde C'].map((h) => el('th', { textContent: h })))), el('tbody', {}, [...rows, ...rows0(rows.length, 'Aucun mouvement.')]),
          el('tfoot', {}, el('tr', { className: 'tot' }, td('Totaux'), td(''), td(fmt(posD((x) => x.open_net)), 'r'), td(fmt(posC((x) => x.open_net)), 'r'), td(fmt(sum((x) => x.debit)), 'r'), td(fmt(sum((x) => x.credit)), 'r'), td(fmt(posD((x) => x.close_net)), 'r'), td(fmt(posC((x) => x.close_net)), 'r'))))),
        el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: csv })));
    }

    async function resultat() {
      const tb = await sb.rpc('pole_trial_balance', { p_pole: pole, p_from: from, p_to: to });
      if (tb.error) throw tb.error;
      const GRP = { 60: 'Achats et variations de stocks', 61: 'Transports', 62: 'Services extérieurs A', 63: 'Services extérieurs B', 64: 'Impôts et taxes', 65: 'Autres charges', 66: 'Charges de personnel', 67: 'Frais financiers', 68: 'Dotations aux amortissements', 69: 'Impôts sur le résultat',
        70: 'Ventes', 71: 'Subventions d\'exploitation', 72: 'Production immobilisée', 73: 'Variations de stocks de produits', 75: 'Autres produits', 77: 'Revenus financiers', 78: 'Transferts de charges', 79: 'Reprises de provisions' };
      const net = (x, cls) => (cls === '7' ? num(x.credit) - num(x.debit) : num(x.debit) - num(x.credit));
      const block = (cls) => { const lines = tb.data.filter((x) => x.account[0] === cls && net(x, cls) !== 0), g = {};
        lines.forEach((x) => { (g[x.account.slice(0, 2)] ||= []).push(x); });
        const rows = Object.keys(g).sort().flatMap((k) => [el('tr', { className: 'grp' }, td(`${k} · ${GRP[k] || 'Autres'}`), td(fmt(g[k].reduce((a, x) => a + net(x, cls), 0)), 'r')), ...g[k].map((x) => el('tr', {}, td(`${x.account} ${x.label}`, 'indent'), td(fmt(net(x, cls)), 'r')))]);
        return { rows, total: lines.reduce((a, x) => a + net(x, cls), 0) }; };
      const P = block('7'), Ch = block('6'), res = P.total - Ch.total;
      const t = (label, v, cls = '') => el('tr', { className: 'tot ' + cls }, td(label), td(fmt(v), 'r'));
      return panel('Compte de résultat analytique du pôle', el('div', { className: 'kpis compact' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Produits' }), el('b', { textContent: fmt(P.total) })), el('div', { className: 'kpi' }, el('small', { textContent: 'Charges' }), el('b', { textContent: fmt(Ch.total) })),
          el('div', { className: 'kpi ' + (res < 0 ? 'bad' : 'good') }, el('small', { textContent: res < 0 ? 'Perte' : 'Bénéfice' }), el('b', { textContent: fmt(res) }))),
        el('div', { className: 'table-wrap tall' }, el('table', {}, el('thead', {}, el('tr', {}, el('th', { textContent: 'Poste (SYSCOHADA)' }), el('th', { textContent: 'Montant' }))), el('tbody', {}, [t('PRODUITS (classe 7)', P.total), ...P.rows, ...rows0(P.rows.length, 'Aucun produit.'), t('CHARGES (classe 6)', Ch.total), ...Ch.rows, ...rows0(Ch.rows.length, 'Aucune charge.'), t('RÉSULTAT NET DU PÔLE', res, res < 0 ? 'bad' : 'good')]))),
        el('p', { className: 'muted', textContent: 'Résultat analytique du pôle. Le bilan et la liasse relèvent de la comptabilité générale de l\'entreprise (hub).' }));
    }

    // Opérations diverses : écriture équilibrée au journal OD, imputée au pôle ; validation selon le montant (côté serveur).
    async function od() {
      const accs = await sb.from('acct_accounts').select('number,label').eq('postable', true).eq('active', true).order('number').limit(1000);
      const dl = el('datalist', { id: 'od-accounts' }, ...(accs.data || []).filter((a) => !/^(52|53|54|57|58)/.test(a.number)).map((a) => el('option', { value: a.number, textContent: a.label })));
      const date = inp({ type: 'date', value: today(), required: true, ariaLabel: 'Date' }), label = inp({ placeholder: 'Libellé de l\'opération', required: true, minLength: 3, maxLength: 200, ariaLabel: 'Libellé' }), ref = inp({ placeholder: 'Pièce / référence', maxLength: 60, ariaLabel: 'Référence' });
      const body = el('tbody'), status = el('p', { className: 'muted' }), rows = [];
      const num0 = (o) => inp({ type: 'number', min: 0, step: 1, inputMode: 'numeric', ...o });
      const check = () => { const d = rows.reduce((a, r) => a + num(r.d.value), 0), c = rows.reduce((a, r) => a + num(r.c.value), 0);
        status.className = d && d === c ? 'good' : 'bad'; status.textContent = d && d === c ? `✔ Équilibrée : ${fmt(d)}` : `Débit ${fmt(d)} · Crédit ${fmt(c)} · écart ${fmt(Math.abs(d - c))}`; return d && d === c; };
      const add = () => { const r = { a: inp({ placeholder: 'Compte', required: true, pattern: '[0-9]{2,8}', ariaLabel: 'Compte' }), l: inp({ placeholder: 'Libellé de ligne', maxLength: 200, ariaLabel: 'Libellé de ligne' }), d: num0({ placeholder: 'Débit', ariaLabel: 'Débit' }), c: num0({ placeholder: 'Crédit', ariaLabel: 'Crédit' }) };
        r.a.setAttribute('list', 'od-accounts');
        r.d.oninput = () => { if (num(r.d.value)) r.c.value = ''; check(); }; r.c.oninput = () => { if (num(r.c.value)) r.d.value = ''; check(); };
        const tr = el('tr', {}, el('td', {}, r.a), el('td', {}, r.l), el('td', {}, r.d), el('td', {}, r.c), el('td', {}, el('button', { type: 'button', className: 'ghost sm', textContent: '✕', ariaLabel: 'Retirer', onclick: () => { if (rows.length > 2) { rows.splice(rows.indexOf(r), 1); tr.remove(); check(); } } })));
        rows.push(r); body.append(tr); };
      add(); add(); check();
      const form = el('form', { className: 'stack', onsubmit: async (ev) => { ev.preventDefault();
        if (!check()) return fail({ message: 'Écriture déséquilibrée' });
        const lines = rows.map((r) => ({ account: r.a.value.trim(), label: r.l.value.trim() || null, debit: num(r.d.value), credit: num(r.c.value) }));
        const r = await sb.rpc('pole_od_post', { p_pole: pole, p_date: date.value, p_label: label.value.trim(), p_ref: ref.value.trim() || null, p_lines: lines });
        if (r.error) return fail(r.error);
        toast(r.data ? 'Écriture passée au journal OD' : 'Montant au-delà du seuil : demande de validation créée. Après approbation, saisir à nouveau la même écriture.');
        if (r.data) location.hash = href('journal'); } },
        el('div', { className: 'inline' }, date, label, ref),
        el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Compte', 'Libellé', 'Débit', 'Crédit', ''].map((h) => el('th', { textContent: h })))), body)),
        status, dl, el('div', { className: 'actions' }, el('button', { type: 'button', className: 'ghost', textContent: '+ Ligne', onclick: () => { add(); check(); } }), el('button', { type: 'submit', textContent: 'Passer l\'écriture' })));
      return panel('Opération diverse (journal OD)', el('p', { className: 'muted', textContent: 'Régularisations et reclassements entre comptes. Les comptes de trésorerie sont exclus : utiliser la caisse. Une écriture passée est définitive ; seule une contre-passation peut la corriger.' }), form);
    }

    // Export des écritures du pôle au format FEC (fichier texte, tabulations) — direction uniquement.
    async function fec() {
      const r = await sb.rpc('pole_fec', { p_pole: pole, p_from: from, p_to: to, p_limit: 50000 });
      if (r.error) throw r.error;
      const cols = ['JournalCode', 'JournalLib', 'EcritureNum', 'EcritureDate', 'CompteNum', 'CompteLib', 'CompAuxNum', 'CompAuxLib', 'PieceRef', 'PieceDate', 'EcritureLib', 'Debit', 'Credit', 'EcritureLet', 'DateLet', 'ValidDate', 'Montantdevise', 'Idevise'];
      const cell = (k, v) => (v == null ? '' : ['Debit', 'Credit'].includes(k) ? String(num(v)).replace('.', ',') : String(v).replace(/[\t\r\n]+/g, ' '));
      const dl = () => { const txt = [cols.join('\t'), ...r.data.map((x) => cols.map((k) => cell(k, x[k])).join('\t'))].join('\r\n');
        const a = el('a', { href: URL.createObjectURL(new Blob(['﻿' + txt], { type: 'text/plain;charset=utf-8' })), download: `FEC-${pole}-${from}-${to}.txt` }); a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 2000); };
      const d = r.data.reduce((a, x) => a + num(x.Debit), 0), c = r.data.reduce((a, x) => a + num(x.Credit), 0);
      return panel('Export des écritures (format FEC)', el('p', { className: 'muted', textContent: 'Extrait du pôle sur la période choisie, 18 colonnes du FEC. Ce n\'est pas le FEC légal de la société, établi au niveau de la comptabilité générale.' }),
        el('div', { className: 'kpis compact' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Lignes' }), el('b', { textContent: String(r.data.length) })), el('div', { className: 'kpi' }, el('small', { textContent: 'Débit' }), el('b', { textContent: fmt(d) })),
          el('div', { className: 'kpi ' + (d === c ? 'good' : 'bad') }, el('small', { textContent: 'Crédit' }), el('b', { textContent: fmt(c) }))),
        el('div', { className: 'actions' }, el('button', { type: 'button', textContent: 'Télécharger le fichier', disabled: !r.data.length, onclick: dl })),
        r.data.length >= 50000 ? el('p', { className: 'muted', textContent: 'Limité à 50 000 lignes : réduisez la période.' }) : null);
    }

    async function treso() {
      const [cs, mv] = await Promise.all([sb.rpc('pole_caisses', { p_pole: pole }), sb.rpc('pole_cash_moves', { p_pole: pole, p_from: from, p_to: to, p_limit: 1000 })]);
      if (cs.error || mv.error) throw cs.error || mv.error;
      const rows = cs.data.map((c) => { const m = mv.data.filter((x) => x.cash === c.name), inn = m.reduce((a, x) => a + num(x.debit), 0), out = m.reduce((a, x) => a + num(x.credit), 0);
        return el('tr', {}, td(c.name), td(KIND[c.kind]), td(c.gl_account), td(fmt(inn), 'r'), td(fmt(out), 'r'), td(fmt(c.balance), 'r')); });
      return panel('Situation de trésorerie du pôle', tbl(['Caisse / banque', 'Type', 'Compte', 'Entrées', 'Sorties', 'Solde actuel'], [...rows, ...rows0(rows.length, 'Aucune caisse.')]));
    }
  }
}
const empty0 = (m) => el('p', { className: 'muted', textContent: m });
