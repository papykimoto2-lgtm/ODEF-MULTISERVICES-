import { el, field, toast, select, tidy } from '../ui.js';

const BASE = [['user', 'Utilisateur'], ['manager', 'Responsable'], ['admin', 'Administrateur']];
const LV = [['', '—'], ['read', 'Lecture'], ['write', 'Écriture'], ['admin', 'Admin']];
const SC = [['all', 'Toutes les données'], ['assigned', 'Données affectées seulement']];
const RESTRICTED = ['btp', 'transport', 'froid'];
const lab = (l, v) => (l.find((x) => x[0] === v) || [, v])[1];

export async function mount(root, { sb, uid, role, modules }) {
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const body = tidy(el('div'));
  const tabs = el('nav', { className: 'tabs' });
  root.replaceChildren(tabs, body);
  const go = (k) => tabs.replaceChildren(...[['users', 'Utilisateurs'], ['profiles', 'Profils'], ['assign', 'Affectations']].map(([id, l]) =>
    el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: () => ({ users, profiles, assign })[id]() })));
  const act = async (p, ok, again) => { const { error } = await p; error ? fail(error) : (toast(ok), again()); };
  const ask = (q) => { const r = prompt(q); return r && r.trim() ? r.trim() : null; };

  async function users() {
    go('users');
    const [u, p] = await Promise.all([
      sb.from('user_access_view').select('*').order('full_name').limit(500),
      sb.from('job_profiles').select('id, label, base_role, active').eq('active', true).order('label')]);
    if (u.error || p.error) return fail(u.error || p.error);
    body.replaceChildren(el('p', { className: 'hint', textContent: 'Toute modification exige un motif et est journalisée.' }),
      ...u.data.map((x) => {
        const self = x.id === uid;
        const prof = select([['', '— profil —'], ...p.data.map((j) => [j.id, j.label])], x.job_profile_id || '');
        prof.disabled = self;
        return el('div', { className: 'row' + (x.active ? '' : ' static') },
          el('strong', { textContent: `${x.full_name || 'Sans nom'} · ${x.role}${x.data_scope === 'assigned' ? ' · périmètre restreint' : ''}${x.active ? '' : ' · désactivé'}` }),
          el('small', { textContent: `${x.profile_label || 'Aucun profil'} · modules : ${Object.entries(x.modules || {}).map(([m, l]) => `${m}:${l}`).join(', ') || 'aucun'}` }),
          !self && x.role !== 'owner' && el('div', { className: 'actions' }, prof,
            el('button', { className: 'sm', textContent: 'Affecter', onclick: () => { if (!prof.value) return fail({ message: 'Choisir un profil' }); const r = ask('Motif de l\'affectation :'); if (r) act(sb.rpc('assign_job_profile', { p_user: x.id, p_profile: prof.value, p_reason: r }), 'Profil affecté', users); } }),
            el('button', { className: 'ghost sm', textContent: 'Modules', onclick: () => editModules(x) }),
            el('button', { className: (x.active ? 'danger ' : '') + 'sm', textContent: x.active ? 'Désactiver' : 'Réactiver', onclick: () => { const r = ask(x.active ? 'Motif de la désactivation (obligatoire) :' : 'Motif de la réactivation :'); if (r) act(sb.rpc('set_user_active', { p_user: x.id, p_active: !x.active, p_reason: r }), x.active ? 'Compte désactivé' : 'Compte réactivé', users); } })));
      }));
  }

  function levelsForm(cur, restricted) {
    const sel = {};
    const rows = modules.map((m) => {
      const ok = !restricted || RESTRICTED.includes(m.code);
      sel[m.code] = select(LV, ok ? (cur[m.code] || '') : '');
      sel[m.code].disabled = !ok;
      return field(m.label + (ok ? '' : ' (indisponible en périmètre restreint)'), sel[m.code]);
    });
    const read = () => Object.fromEntries(Object.entries(sel).filter(([, s]) => s.value).map(([k, s]) => [k, s.value]));
    return { rows, read };
  }

  function editModules(x) {
    const f = levelsForm(x.modules || {}, x.data_scope === 'assigned');
    const why = el('input', { required: true, minLength: 3, maxLength: 300 });
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('set_user_modules', { p_user: x.id, p_levels: f.read(), p_reason: why.value.trim() }), 'Modules mis à jour', users); } },
      el('h3', { textContent: `Modules de ${x.full_name || 'l\'utilisateur'}` }), ...f.rows, field('Motif', why),
      el('div', { className: 'actions' }, el('button', { type: 'submit', textContent: 'Enregistrer' }), el('button', { type: 'button', className: 'ghost', textContent: 'Retour', onclick: users }))));
  }

  async function profiles() {
    go('profiles');
    const [{ data, error }, pm] = await Promise.all([sb.from('job_profiles').select('*').order('label'), sb.from('job_profile_modules').select('profile_id, module_code, level')]);
    if (error || pm.error) return fail(error || pm.error);
    const byP = {};
    pm.data.forEach((r) => { (byP[r.profile_id] ||= {})[r.module_code] = r.level; });
    body.replaceChildren(el('div', { className: 'actions' }, el('button', { textContent: 'Nouveau profil', onclick: () => editProfile(null, {}) })),
      ...data.map((j) => el('div', { className: 'row' + (j.active ? '' : ' static') },
        el('strong', { textContent: `${j.label} · ${lab(BASE, j.base_role)}${j.data_scope === 'assigned' ? ' · restreint' : ''}${j.active ? '' : ' · inactif'}` }),
        el('small', { textContent: `${j.description || ''} ${Object.entries(byP[j.id] || {}).map(([m, l]) => `${m}:${l}`).join(', ')}${j.perms?.length ? ' · ' + j.perms.join(', ') : ''}` }),
        el('div', { className: 'actions' }, el('button', { className: 'ghost sm', textContent: 'Modifier', onclick: () => editProfile(j, byP[j.id] || {}) }),
          !j.is_system && el('button', { className: 'danger sm', textContent: 'Supprimer', onclick: () => confirm('Supprimer ce profil ?') && act(sb.rpc('delete_job_profile', { p_id: j.id }), 'Profil supprimé', profiles) })))));
  }

  function editProfile(j, cur) {
    const f = { code: el('input', { required: true, pattern: '[a-z][a-z0-9_]{1,40}', value: j?.code || '', disabled: !!j, maxLength: 41 }),
      label: el('input', { required: true, minLength: 2, maxLength: 80, value: j?.label || '' }),
      desc: el('input', { maxLength: 300, value: j?.description || '' }),
      base: select(role === 'owner' ? BASE : BASE.slice(0, 2), j?.base_role || 'user'),
      scope: select(SC, j?.data_scope || 'all'),
      acct: el('input', { type: 'checkbox', checked: !!j?.perms?.includes('compta.write') }),
      active: el('input', { type: 'checkbox', checked: j ? j.active : true }) };
    let lv = levelsForm(cur, f.scope.value === 'assigned');
    const mods = el('div', { className: 'form' });
    const draw = () => { lv = levelsForm(Object.fromEntries(Object.entries(lv.read())), f.scope.value === 'assigned'); mods.replaceChildren(...lv.rows); };
    mods.replaceChildren(...lv.rows);
    f.scope.onchange = draw;
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      act(sb.rpc('save_job_profile', { p: { id: j?.id || '', code: f.code.value.trim(), label: f.label.value.trim(), description: f.desc.value.trim(), base_role: f.base.value, data_scope: f.scope.value,
        perms: f.acct.checked ? ['compta.write'] : [], active: f.active.checked, modules: lv.read() } }), 'Profil enregistré', profiles); } },
      el('h3', { textContent: j ? 'Modifier le profil' : 'Nouveau profil' }),
      field('Code (a-z, 0-9, _)', f.code), field('Libellé', f.label), field('Description', f.desc), field('Niveau hiérarchique', f.base), field('Périmètre des données', f.scope),
      field('Écriture comptable (responsable)', f.acct), field('Actif', f.active), el('h4', { textContent: 'Modules' }), mods,
      el('div', { className: 'actions' }, el('button', { type: 'submit', textContent: 'Enregistrer' }), el('button', { type: 'button', className: 'ghost', textContent: 'Retour', onclick: profiles }))));
  }

  async function assign() {
    go('assign');
    const [u, pr, dr, iv] = await Promise.all([
      sb.from('user_access_view').select('id, full_name, data_scope').eq('active', true).order('full_name'),
      sb.from('btp_projects').select('id, code, name').order('created_at', { ascending: false }).limit(200),
      sb.from('trp_drivers').select('id, name, user_id').order('name').limit(200),
      sb.from('fro_interventions').select('id, number, status, technician_id').in('status', ['planifie', 'en_cours']).order('created_at', { ascending: false }).limit(200)]);
    const err = u.error || pr.error || dr.error || iv.error;
    if (err) return fail(err);
    const restricted = u.data.filter((x) => x.data_scope === 'assigned');
    const who = (v) => select([['', '— personne —'], ...restricted.map((x) => [x.id, x.full_name || x.id.slice(0, 8)])], v || '');
    const sec = (title, rows) => el('section', {}, el('h3', { textContent: title }), ...(rows.length ? rows : [el('p', { textContent: 'Aucun élément.' })]));
    // Chantiers : membres via btp_project_members
    body.replaceChildren(
      restricted.length ? null : el('p', { className: 'hint', textContent: 'Aucun utilisateur à périmètre restreint. Affectez d\'abord un profil restreint (chef de chantier, chauffeur, technicien).' }),
      sec('Chantiers → chef de chantier', pr.data.map((p) => { const s = who(''); return el('div', { className: 'row static' }, el('strong', { textContent: `${p.code || ''} ${p.name}` }),
        el('div', { className: 'actions' }, s, el('button', { className: 'sm', textContent: 'Ajouter', onclick: () => s.value && act(sb.rpc('btp_set_member', { p_project: p.id, p_user: s.value, p_on: true }), 'Membre ajouté', assign) }),
          el('button', { className: 'ghost sm', textContent: 'Retirer', onclick: () => s.value && act(sb.rpc('btp_set_member', { p_project: p.id, p_user: s.value, p_on: false }), 'Membre retiré', assign) }))); })),
      sec('Chauffeurs → compte', dr.data.map((d) => { const s = who(d.user_id); return el('div', { className: 'row static' }, el('strong', { textContent: d.name }),
        el('div', { className: 'actions' }, s, el('button', { className: 'sm', textContent: 'Lier', onclick: () => act(sb.rpc('trp_link_driver', { p_driver: d.id, p_user: s.value || null }), 'Chauffeur lié', assign) }))); })),
      sec('Interventions → technicien', iv.data.map((i) => { const s = who(i.technician_id); return el('div', { className: 'row static' }, el('strong', { textContent: `${i.number || i.id.slice(0, 8)} · ${i.status}` }),
        el('div', { className: 'actions' }, s, el('button', { className: 'sm', textContent: 'Affecter', onclick: () => act(sb.rpc('fro_assign_technician', { p_intervention: i.id, p_user: s.value || null }), 'Technicien affecté', assign) }))); })));
  }
  users();
}
