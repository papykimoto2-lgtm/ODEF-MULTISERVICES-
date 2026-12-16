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

export async function render(ctx, pole, tab = 'caisse', base = '#/finance') {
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

  // ---------- Comptabilité ----------
  async function compta() {
    if (ctx.role === 'user') return panel('Comptabilité', el('p', { className: 'muted', textContent: 'Réservée aux responsables.' }));
    const q = new URLSearchParams(location.hash.split('?')[1] || ''), from = q.get('from') || monthStart(), to = q.get('to') || today();
    const [res, bal, led] = await Promise.all([sb.rpc('pole_result', { p_pole: pole, p_from: from, p_to: to }), sb.rpc('pole_balance', { p_pole: pole, p_from: from, p_to: to }), sb.rpc('pole_ledger', { p_pole: pole, p_from: from, p_to: to, p_limit: 500 })]);
    if (res.error || bal.error || led.error) throw res.error || bal.error || led.error;
    const r = res.data[0] || { produits: 0, charges: 0, resultat: 0 };
    const d1 = inp({ type: 'date', value: from, ariaLabel: 'Du' }), d2 = inp({ type: 'date', value: to, ariaLabel: 'Au' });
    const filt = el('form', { className: 'inline', onsubmit: (ev) => { ev.preventDefault(); location.hash = `${base}/compta?from=${d1.value}&to=${d2.value}`; } }, d1, d2, el('button', { type: 'submit', textContent: 'Filtrer' }));
    const csv = () => downloadCsv([['Date', 'Pièce', 'Journal', 'Libellé', 'Compte', 'Débit', 'Crédit'], ...led.data.map((l) => [l.entry_date, l.number, l.journal_code, l.label, l.account, l.debit, l.credit])], 'journal-pole.csv');
    return el('div', {}, el('div', { className: 'kpis' }, el('div', { className: 'kpi' }, el('small', { textContent: 'Produits' }), el('b', { textContent: fmt(r.produits) })), el('div', { className: 'kpi' }, el('small', { textContent: 'Charges' }), el('b', { textContent: fmt(r.charges) })),
        el('div', { className: 'kpi ' + (num(r.resultat) < 0 ? 'bad' : 'good') }, el('small', { textContent: 'Résultat du pôle' }), el('b', { textContent: fmt(r.resultat) }))),
      panel('Période', filt),
      panel('Balance du pôle', tbl(['Compte', 'Libellé', 'Débit', 'Crédit'], [...bal.data.map((b) => el('tr', {}, td(b.account), td(b.label), td(fmt(b.debit), 'r'), td(fmt(b.credit), 'r'))), ...rows0(bal.data.length, 'Aucune écriture.')])),
      panel('Journal du pôle', tbl(['Date', 'Pièce', 'Libellé', 'Compte', 'Débit', 'Crédit'], [...led.data.map((l) => el('tr', {}, td(l.entry_date), td(l.number), td(l.label), td(l.account), td(num(l.debit) ? fmt(l.debit) : '', 'r'), td(num(l.credit) ? fmt(l.credit) : '', 'r'))), ...rows0(led.data.length, 'Aucune écriture.')]),
        led.data.length ? el('div', { className: 'actions' }, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: csv })) : null));
  }
}
