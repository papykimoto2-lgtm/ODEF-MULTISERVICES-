import { el, field, toast, downloadCsv, select } from '../ui.js';

const ROLES = [['client', 'Client'], ['fournisseur', 'Fournisseur'], ['prospect', 'Prospect'], ['employe', 'Employé'], ['autre', 'Autre']];
const lab = (v) => (ROLES.find((r) => r[0] === v) || [, v])[1];
const digits = (s) => String(s || '').replace(/\D/g, '');
// wa.me exige le format international : numéro ivoirien à 10 chiffres => préfixe 225
const waNum = (s) => { const d = digits(s).replace(/^00/, ''); return d.length === 10 ? '225' + d : d; };

export async function mount(root, { sb, canWrite }) {
  const q = el('input', { type: 'search', placeholder: 'Nom, téléphone, e-mail…', maxLength: 60 });
  const role = select([['', 'Tous les rôles'], ...ROLES], '');
  const arch = el('input', { type: 'checkbox' });
  const list = el('div', { className: 'list' });
  const fail = (e) => toast(e?.message || 'Erreur', true);

  async function load() {
    let r = sb.from('parties').select('*').eq('active', !arch.checked).order('name').limit(100);
    if (role.value) r = r.contains('roles', [role.value]);
    const t = q.value.trim().replace(/[%,()*\\]/g, ' ');
    if (t) r = r.or(`name.ilike.%${t}%,phone.ilike.%${t}%,email.ilike.%${t}%`);
    const { data, error } = await r;
    if (error) return fail(error);
    list.replaceChildren(...(data.length ? data.map((p) => el('button', { className: 'row', onclick: () => form(p) },
      el('strong', { textContent: p.name }),
      el('small', { textContent: `${p.roles.map(lab).join(', ')} · ${p.phone || '—'} · ${p.city || ''}` }))) : [el('p', { textContent: 'Aucun tiers.' })]));
    list.data = data;
  }

  async function form(p) {
    const f = {
      name: el('input', { value: p?.name || '', required: true, minLength: 2, maxLength: 160 }),
      phone: el('input', { type: 'tel', value: p?.phone || '', maxLength: 30 }),
      whatsapp: el('input', { type: 'tel', value: p?.whatsapp || '', maxLength: 30 }),
      email: el('input', { type: 'email', value: p?.email || '', maxLength: 160 }),
      address: el('input', { value: p?.address || '', maxLength: 300 }),
      city: el('input', { value: p?.city || '', maxLength: 80 }),
      tax_id: el('input', { value: p?.tax_id || '', maxLength: 40 }),
      notes: el('textarea', { rows: 3, maxLength: 1000, value: p?.notes || '' })
    };
    const company = el('input', { type: 'checkbox', checked: !!p?.is_company });
    const chks = ROLES.map(([v, l]) => ({ v, c: el('input', { type: 'checkbox', checked: p ? p.roles.includes(v) : v === 'client' }), l }));
    [...Object.values(f), company, ...chks.map((x) => x.c)].forEach((n) => { n.disabled = !canWrite; });
    const wa = waNum(p?.whatsapp || p?.phone);
    root.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      const roles = chks.filter((x) => x.c.checked).map((x) => x.v);
      if (!roles.length) return fail({ message: 'Choisir au moins un rôle' });
      const row = Object.fromEntries(Object.entries(f).map(([k, n]) => [k, n.value.trim() || null]));
      Object.assign(row, { name: f.name.value.trim(), roles, is_company: company.checked });
      if (!p) {
        const key = digits(row.phone);
        const { data: dup } = await sb.from('parties').select('id,name').or(`name.ilike.${row.name.replace(/[%,()*\\]/g, ' ')}${key.length >= 8 ? `,phone.eq.${row.phone}` : ''}`).limit(1);
        if (dup?.length && !confirm(`« ${dup[0].name} » existe déjà. Créer quand même ?`)) return;
      }
      const { error } = p ? await sb.from('parties').update(row).eq('id', p.id) : await sb.from('parties').insert(row);
      error ? fail(error) : (toast('Enregistré'), mount(root, { sb, canWrite }));
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Tiers', onclick: () => mount(root, { sb, canWrite }) }),
      el('h2', { textContent: p ? p.name : 'Nouveau tiers' }),
      field('Nom / raison sociale', f.name),
      el('div', { className: 'checks' }, ...chks.map((x) => el('label', { className: 'chk' }, x.c, x.l)), el('label', { className: 'chk' }, company, 'Entreprise')),
      el('div', { className: 'grid3' }, field('Téléphone', f.phone), field('WhatsApp', f.whatsapp), field('E-mail', f.email)),
      field('Adresse', f.address), el('div', { className: 'grid3' }, field('Ville', f.city), field('N° contribuable (NCC)', f.tax_id)),
      field('Notes', f.notes),
      el('div', { className: 'actions' },
        canWrite && el('button', { type: 'submit', textContent: 'Enregistrer' }),
        wa.length >= 8 && el('a', { className: 'btnlink', href: `https://wa.me/${wa}`, target: '_blank', rel: 'noopener noreferrer', textContent: 'WhatsApp' }),
        canWrite && p && el('button', { type: 'button', className: 'ghost', textContent: p.active ? 'Archiver' : 'Réactiver', onclick: async () => {
          const { error } = await sb.from('parties').update({ active: !p.active }).eq('id', p.id);
          error ? fail(error) : mount(root, { sb, canWrite });
        } }))));
  }

  [q, role, arch].forEach((n) => { n.oninput = n.onchange = load; });
  root.replaceChildren(
    el('div', { className: 'bar-top' }, q, role, canWrite && el('button', { textContent: '+ Tiers', onclick: () => form(null) })),
    el('label', { className: 'chk' }, arch, 'Archivés'), list,
    el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv(
      [['Nom', 'Rôles', 'Téléphone', 'E-mail', 'Ville', 'NCC'], ...(list.data || []).map((p) => [p.name, p.roles.join('+'), p.phone || '', p.email || '', p.city || '', p.tax_id || ''])], 'tiers.csv') }));
  load();
}
