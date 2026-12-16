import { el, num, fmt, select, toast } from '../../js/ui.js';
import { section, empty, table } from './common.js';

const UNITS = ['m', 'm²', 'm³', 'ml', 'kg', 't', 'u', 'fft', 'h', 'j'];
const KIND = [['materiaux', 'Matériaux'], ['main_oeuvre', 'Main-d\'œuvre'], ['materiel', 'Matériel'], ['sous_traitance', 'Sous-traitance']];
const kindLabel = (k) => (KIND.find((x) => x[0] === k) || [, k])[1];
const inp = (o) => el('input', o);
const tag = (cls, t) => el('span', { className: 'badge b-' + cls, textContent: t });
const cost = (comps) => comps.reduce((a, c) => a + num(c.coef) * num(c.unit_cost), 0);

// Bibliothèque d'ouvrages : composants (matériaux, main-d'œuvre, matériel, sous-traitance) → déboursé sec unitaire.
// Un élément validé est figé côté serveur : pour le faire évoluer, on le duplique.
export async function render(ctx, id) {
  const { sb, canWrite, role, fail, reload } = ctx;
  const mgr = canWrite && ['manager', 'admin', 'owner'].includes(role);
  const act = (p, ok, after) => p.then(({ data, error }) => { if (error) return fail(error); if (ok) toast(ok); after ? after(data) : reload(); });
  const [it, cp] = await Promise.all([
    sb.from('btp_lib_items').select('*').order('code').limit(1000),
    sb.from('btp_lib_components').select('*').limit(10000)
  ]);
  if (it.error || cp.error) throw it.error || cp.error;
  const by = new Map();
  cp.data.forEach((c) => { (by.get(c.item_id) || by.set(c.item_id, []).get(c.item_id)).push(c); });
  return id ? detail(it.data.find((x) => x.id === id), by.get(id) || []) : list();

  function list() {
    const f = canWrite && el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault(); const t = ev.target;
      act(sb.from('btp_lib_items').insert({ code: t.code.value.trim().toUpperCase(), designation: t.des.value.trim(), unit: t.unit.value }).select('id').single(), 'Élément créé', (d) => { location.hash = '#/bibliotheque/' + d.id; }); } },
      inp({ name: 'code', required: true, maxLength: 30, placeholder: 'Code', ariaLabel: 'Code' }), inp({ name: 'des', required: true, minLength: 2, maxLength: 300, placeholder: 'Désignation de l\'ouvrage', ariaLabel: 'Désignation' }),
      Object.assign(select(UNITS.map((u) => [u, u]), 'm²'), { name: 'unit' }), el('button', { type: 'submit', textContent: 'Créer' }));
    const q = inp({ type: 'search', placeholder: 'Rechercher : code, désignation…', ariaLabel: 'Rechercher' });
    const body = el('div');
    const draw = () => { const v = q.value.trim().toLowerCase(), rows = it.data.filter((x) => !v || `${x.code} ${x.designation}`.toLowerCase().includes(v)).map((x) => { const cs = by.get(x.id) || [];
      return el('tr', {}, el('td', {}, el('a', { href: '#/bibliotheque/' + x.id, textContent: x.code })), el('td', { textContent: x.designation }), el('td', { textContent: x.unit }), el('td', { className: 'r', textContent: String(cs.length) }),
        el('td', { className: 'r', textContent: fmt(cost(cs)) }), el('td', {}, x.validated ? tag('approuve', 'Validé') : tag('provisoire', 'À valider'))); });
      body.replaceChildren(rows.length ? table(['Code', 'Désignation', 'U', 'Composants', 'Déboursé sec / u', 'Statut'], rows) : empty(it.data.length ? 'Aucun résultat.' : 'Bibliothèque vide : créez le premier ouvrage type.', '📚')); };
    q.oninput = draw; draw();
    return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Bibliothèque d\'ouvrages' }), el('p', { className: 'muted', textContent: 'Prix de revient unitaires, validés techniquement avant tout usage en chiffrage.' }))),
      section('Nouvel ouvrage type', f || empty('Droit d\'écriture requis.', '🔒')), section(`Ouvrages (${it.data.length})`, el('div', { className: 'bar-top' }, q), body));
  }

  function detail(x, comps) {
    if (!x) return el('div', { className: 'page' }, empty('Ouvrage introuvable.', '❓'), el('a', { href: '#/bibliotheque', textContent: '← Bibliothèque' }));
    const lock = x.validated;
    const f = canWrite && !lock && el('form', { className: 'inline wrap', onsubmit: (ev) => { ev.preventDefault(); const t = ev.target;
      act(sb.from('btp_lib_components').insert({ item_id: x.id, kind: t.kind.value, label: t.lb.value.trim(), unit: t.unit.value, coef: num(t.coef.value), unit_cost: num(t.uc.value) }), 'Composant ajouté'); } },
      Object.assign(select(KIND, 'materiaux'), { name: 'kind' }), inp({ name: 'lb', required: true, minLength: 2, maxLength: 160, placeholder: 'Composant (ex. Ciment CPJ 42,5)', ariaLabel: 'Composant' }),
      Object.assign(select(['kg', 't', 'm', 'm²', 'm³', 'u', 'h', 'j', 'fft', 'l'].map((u) => [u, u]), 'kg'), { name: 'unit' }),
      inp({ name: 'coef', type: 'number', step: 'any', min: 0, required: true, placeholder: 'Quantité par unité d\'ouvrage', ariaLabel: 'Coefficient' }),
      inp({ name: 'uc', type: 'number', step: 'any', min: 0, required: true, placeholder: 'Coût unitaire (F)', ariaLabel: 'Coût unitaire' }), el('button', { type: 'submit', textContent: 'Ajouter' }));
    const rows = comps.map((c) => el('tr', {}, el('td', { textContent: kindLabel(c.kind) }), el('td', { textContent: c.label }), el('td', { className: 'r', textContent: `${num(c.coef)} ${c.unit}` }), el('td', { className: 'r', textContent: fmt(c.unit_cost) }),
      el('td', { className: 'r', textContent: fmt(num(c.coef) * num(c.unit_cost)) }), el('td', {}, canWrite && !lock && el('button', { className: 'ghost sm', textContent: '✕', ariaLabel: 'Retirer', onclick: () => act(sb.from('btp_lib_components').delete().eq('id', c.id), null) }))));
    const tot = KIND.map(([k, l]) => [l, cost(comps.filter((c) => c.kind === k))]).filter((r) => r[1]);
    const dup = () => { const code = prompt('Code de la copie (ex. ' + x.code + '-V2)', x.code + '-V2'); if (code) act(sb.rpc('btp_lib_duplicate', { p_item: x.id, p_code: code }), 'Copie créée', (d) => { location.hash = '#/bibliotheque/' + d; }); };
    return el('div', { className: 'page' },
      el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: `${x.code} · ${x.designation}` }), el('p', { className: 'muted', textContent: `Unité : ${x.unit} · ` + (x.note || '') }))),
      el('p', {}, el('a', { href: '#/bibliotheque', textContent: '← Bibliothèque' }), ' ', x.validated ? tag('approuve', 'Validé — figé') : tag('provisoire', 'À valider')),
      section('Composants', f || (lock ? el('p', { className: 'muted', textContent: 'Élément validé : non modifiable. Dupliquez-le pour faire évoluer les prix.' }) : null),
        comps.length ? table(['Type', 'Composant', 'Quantité', 'Coût unitaire', 'Coût / ' + x.unit, ''], rows) : empty('Aucun composant.', '🧱'),
        comps.length ? el('p', {}, el('b', { textContent: `Déboursé sec : ${fmt(cost(comps))} / ${x.unit}` }), ' ', ...tot.map(([l, v]) => el('small', { className: 'muted', textContent: ` · ${l} ${fmt(v)}` }))) : null),
      el('div', { className: 'actions' },
        mgr && !x.validated && comps.length ? el('button', { textContent: 'Valider techniquement', onclick: () => { if (confirm('Après validation, l\'ouvrage est figé. Continuer ?')) act(sb.rpc('btp_lib_validate', { p_item: x.id }), 'Ouvrage validé'); } }) : null,
        mgr ? el('button', { className: 'ghost', textContent: 'Dupliquer', onclick: dup }) : null));
  }
}
