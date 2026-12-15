import { el, field, fmt, num, toast, select, tidy } from '../ui.js';

const KINDS = [['demande_achat', 'Demande d\'achat'], ['depense_exceptionnelle', 'Dépense exceptionnelle'], ['paiement_fournisseur', 'Paiement fournisseur'],
  ['remise_commerciale', 'Remise commerciale'], ['annulation_facture', 'Annulation de facture'], ['ajustement_stock', 'Ajustement de stock'], ['transfert_financier', 'Transfert financier']];
const ST = { pending: 'En attente', approved: 'Approuvée', rejected: 'Refusée', cancelled: 'Annulée' };
const RR = [['manager', 'Responsable'], ['admin', 'Admin'], ['owner', 'Direction']];
const lab = (l, v) => (l.find((x) => x[0] === v) || [, v])[1];
const RANK = { owner: 4, admin: 3, manager: 2, user: 1 };

export async function mount(root, ctx) {
  const { sb, uid, role, admin, modules } = ctx;
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const body = tidy(el('div'));
  const tabs = el('nav', { className: 'tabs' });
  root.replaceChildren(tabs, body);
  const tab = (k) => tabs.replaceChildren(...[['todo', 'À valider'], ['mine', 'Mes demandes'], ['new', 'Nouvelle'], admin && ['rules', 'Règles']].filter(Boolean).map(([id, l]) =>
    el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: () => ({ todo, mine, nouvelle, rules })[id === 'new' ? 'nouvelle' : id]() })));

  const card = (a, actions) => el('div', { className: 'row' },
    el('strong', { textContent: `${lab(KINDS, a.kind)} · ${a.title}` }),
    el('small', { textContent: `${fmt(a.amount)} · ${ST[a.status]}${a.required_role ? ' · requis : ' + lab(RR, a.required_role) : ''} · ${a.created_at.slice(0, 10)}${a.decision_note ? ' · « ' + a.decision_note + ' »' : ''}` }),
    actions && el('div', { className: 'actions' }, actions));

  async function todo() {
    tab('todo');
    const { data, error } = await sb.from('approvals').select('*').eq('status', 'pending').order('created_at').limit(100);
    if (error) return fail(error);
    const rows = data.filter((a) => RANK[role] >= RANK[a.required_role]);
    body.replaceChildren(...(rows.length ? rows.map((a) => card(a, [
      el('button', { className: 'sm', textContent: 'Approuver', onclick: () => decide(a, true) }),
      el('button', { className: 'danger sm', textContent: 'Refuser', onclick: () => decide(a, false) })])) : [el('p', { textContent: 'Rien à valider.' })]));
  }
  async function decide(a, ok) {
    let note = null;
    if (!ok) { note = prompt('Motif du refus (obligatoire) :'); if (!note?.trim()) return; }
    const { error } = await sb.rpc('decide_approval', { p_id: a.id, p_approve: ok, p_note: note });
    error ? fail(error) : (toast(ok ? 'Approuvée' : 'Refusée'), todo());
  }
  async function mine() {
    tab('mine');
    const { data, error } = await sb.from('approvals').select('*').eq('requested_by', uid).order('created_at', { ascending: false }).limit(100);
    if (error) return fail(error);
    body.replaceChildren(...(data.length ? data.map((a) => card(a, a.status === 'pending' && el('button', { className: 'ghost sm', textContent: 'Annuler', onclick: async () => {
      const { error: e } = await sb.rpc('cancel_approval', { p_id: a.id }); e ? fail(e) : mine(); } }))) : [el('p', { textContent: 'Aucune demande.' })]));
  }
  function nouvelle() {
    tab('new');
    const f = { kind: select(KINDS, 'demande_achat'), module: select([['', 'Général'], ...modules.map((m) => [m.code, m.label])], ''),
      title: el('input', { required: true, minLength: 2, maxLength: 200 }), amount: el('input', { type: 'number', min: 0, step: 1, value: 0, required: true }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      const { data, error } = await sb.rpc('request_approval', { p_kind: f.kind.value, p_module: f.module.value || null, p_entity: null, p_entity_id: null, p_title: f.title.value.trim(), p_amount: num(f.amount.value) });
      if (error) return fail(error);
      toast('Demande envoyée'); mine();
    } }, field('Type', f.kind), field('Module', f.module), field('Objet', f.title), field('Montant (F CFA)', f.amount), el('button', { type: 'submit', textContent: 'Soumettre' })));
  }
  async function rules() {
    tab('rules');
    const { data, error } = await sb.from('approval_rules').select('*').order('kind').order('threshold');
    if (error) return fail(error);
    const f = { kind: select(KINDS, 'demande_achat'), module: select([['', 'Tous'], ...modules.map((m) => [m.code, m.label])], ''),
      th: el('input', { type: 'number', min: 0, step: 1, value: 100000, required: true }), r: select(RR, 'manager') };
    body.replaceChildren(
      el('p', { className: 'muted', textContent: 'Le seuil le plus élevé atteint par le montant s\'applique. Sous le plus petit seuil : validation automatique. Sans aucune règle : validation par un admin.' }),
      el('form', { className: 'inline', onsubmit: async (e) => {
        e.preventDefault();
        const { error: er } = await sb.from('approval_rules').insert({ kind: f.kind.value, module_code: f.module.value || null, threshold: num(f.th.value), approver_role: f.r.value });
        er ? fail(er) : rules();
      } }, f.kind, f.module, f.th, f.r, el('button', { type: 'submit', textContent: 'Ajouter' })),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Type', 'Module', 'Seuil', 'Valideur', ''].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, data.map((r) => el('tr', {}, el('td', { textContent: lab(KINDS, r.kind) }), el('td', { textContent: r.module_code || 'Tous' }),
          el('td', { className: 'r', textContent: '≥ ' + fmt(r.threshold) }), el('td', { textContent: lab(RR, r.approver_role) }),
          el('td', {}, el('button', { className: 'ghost sm', textContent: '✕', 'aria-label': 'Supprimer', onclick: async () => {
            const { error: er } = await sb.from('approval_rules').delete().eq('id', r.id); er ? fail(er) : rules(); } }))))))));
  }
  RANK[role] >= 2 ? todo() : mine();
}
