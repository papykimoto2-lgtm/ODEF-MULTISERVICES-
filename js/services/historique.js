import { el, field, toast, select, tidy, downloadCsv, today } from '../ui.js';

const PAGE = 50;
const short = (v) => (v == null ? '∅' : typeof v === 'object' ? JSON.stringify(v) : String(v));

export async function mount(root, { sb }) {
  const f = { from: el('input', { type: 'date' }), to: el('input', { type: 'date', value: today() }), entity: el('input', { maxLength: 60, placeholder: 'ex. acct_invoices' }),
    action: select([['', 'Toutes'], ['INSERT', 'Création'], ['UPDATE', 'Modification'], ['DELETE', 'Suppression'], ['CREDIT_NOTE', 'Avoir'], ['REVERSE_ENTRY', 'Contre-passation'], ['ASSIGN_PROFILE', 'Profil'], ['SET_USER_ACTIVE', 'Activation']], '') };
  const out = tidy(el('div'));
  let page = 0, last = [];
  const diff = (r) => {
    const keys = [...new Set([...Object.keys(r.old_values || {}), ...Object.keys(r.new_values || {})])];
    const m = r.meta && !r.old_values && !r.new_values ? [el('li', { textContent: short(r.meta) })] : [];
    return el('ul', { className: 'diff' }, ...keys.map((k) => el('li', {}, el('b', { textContent: k + ' : ' }),
      r.old_values && k in r.old_values && el('del', { textContent: short(r.old_values[k]) }), r.old_values && k in r.old_values && r.new_values && k in r.new_values && ' → ',
      r.new_values && k in r.new_values && el('ins', { textContent: short(r.new_values[k]) }))), ...m);
  };
  async function load() {
    const { data, error } = await sb.rpc('audit_search', { p_from: f.from.value || null, p_to: f.to.value || null, p_entity: f.entity.value.trim() || null, p_user: null, p_action: f.action.value || null, p_limit: PAGE, p_offset: page * PAGE });
    if (error) return toast(error.message, true);
    last = data;
    out.replaceChildren(...(data.length ? data.map((r) => el('div', { className: 'row static' },
      el('strong', { textContent: `${r.created_at.slice(0, 16).replace('T', ' ')} · ${r.user_name || 'système'} · ${r.action} · ${r.entity || ''}` }),
      r.reason && el('small', { textContent: 'Motif : ' + r.reason }), diff(r))) : [el('p', { textContent: 'Aucun événement.' })]),
      el('div', { className: 'actions' }, el('button', { className: 'ghost sm', textContent: '← Précédent', disabled: page === 0, onclick: () => { page--; load(); } }),
        el('button', { className: 'ghost sm', textContent: 'Suivant →', disabled: data.length < PAGE, onclick: () => { page++; load(); } })));
  }
  root.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); page = 0; load(); } },
    el('div', { className: 'grid3' }, field('Du', f.from), field('Au', f.to), field('Action', f.action)), field('Entité', f.entity),
    el('div', { className: 'actions' }, el('button', { type: 'submit', textContent: 'Filtrer' }),
      el('button', { type: 'button', className: 'ghost', textContent: 'Export CSV', onclick: () => downloadCsv([['Date', 'Utilisateur', 'Action', 'Entité', 'Id', 'Motif', 'Avant', 'Après'], ...last.map((r) => [r.created_at, r.user_name, r.action, r.entity, r.entity_id, r.reason, short(r.old_values), short(r.new_values)])], 'audit.csv') }))), out);
  load();
}
