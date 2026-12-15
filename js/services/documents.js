import { el, field, toast, select } from '../ui.js';

const KINDS = ['contrat', 'devis', 'facture', 'bon', 'photo', 'rapport', 'plan', 'technique', 'administratif', 'justificatif', 'autre'];
const MIMES = { pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' };
const MAX = 10 * 1024 * 1024;
const cap = (s) => s[0].toUpperCase() + s.slice(1);

export async function mount(root, { sb, tenantId, uid, admin, canWrite, modules }) {
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const mod = select([['', 'Tous les modules'], ...modules.map((m) => [m.code, m.label])], '');
  const kind = select([['', 'Tous les types'], ...KINDS.map((k) => [k, cap(k)])], '');
  const q = el('input', { type: 'search', placeholder: 'Titre…', maxLength: 60 });
  const list = el('div', { className: 'list' });

  async function load() {
    let r = sb.from('documents').select('*').order('created_at', { ascending: false }).limit(100);
    if (mod.value) r = r.eq('module_code', mod.value);
    if (kind.value) r = r.eq('kind', kind.value);
    const t = q.value.trim().replace(/[%,()*\\]/g, ' ');
    if (t) r = r.ilike('title', `%${t}%`);
    const { data, error } = await r;
    if (error) return fail(error);
    const latest = new Map(); // dernière version par groupe
    data.forEach((d) => { const c = latest.get(d.doc_group); if (!c || d.version > c.version) latest.set(d.doc_group, d); });
    list.replaceChildren(...(latest.size ? [...latest.values()].map((d) => el('div', { className: 'row doc' },
      el('strong', { textContent: `${d.title} · v${d.version}` }),
      el('small', { textContent: `${cap(d.kind)} · ${d.module_code || 'Général'} · ${Math.round(d.size_bytes / 1024)} Ko · ${d.created_at.slice(0, 10)}` }),
      el('div', { className: 'actions' },
        el('button', { className: 'sm', textContent: 'Ouvrir', onclick: () => open(d) }),
        canWrite && el('button', { className: 'ghost sm', textContent: 'Nouvelle version', onclick: () => uploadForm(d) }),
        admin && el('button', { className: 'danger sm', textContent: 'Supprimer', onclick: () => del(d) })))) : [el('p', { textContent: 'Aucun document.' })]));
  }

  async function open(d) {
    const { data, error } = await sb.storage.from('docs').createSignedUrl(d.storage_path, 60);
    if (error) return fail(error);
    window.open(data.signedUrl, '_blank', 'noopener,noreferrer');
  }
  async function del(d) {
    if (!confirm(`Supprimer « ${d.title} » v${d.version} ?`)) return;
    const { error } = await sb.from('documents').delete().eq('id', d.id);
    if (error) return fail(error);
    await sb.storage.from('docs').remove([d.storage_path]);
    load();
  }

  function uploadForm(prev) {
    const file = el('input', { type: 'file', required: true, accept: Object.values(MIMES).join(',') });
    const title = el('input', { required: true, minLength: 2, maxLength: 200, value: prev?.title || '' });
    const k = select(KINDS.map((x) => [x, cap(x)]), prev?.kind || 'autre');
    const m = select([['', 'Général'], ...modules.map((x) => [x.code, x.label])], prev?.module_code || '');
    if (prev) { title.readOnly = true; k.disabled = true; m.disabled = true; }
    root.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      const f = file.files[0];
      const ext = (f.name.split('.').pop() || '').toLowerCase();
      if (!MIMES[ext] || MIMES[ext] !== f.type) return fail({ message: 'Type de fichier non autorisé (PDF, JPG, PNG, WEBP, DOCX, XLSX)' });
      if (f.size > MAX || f.size < 1) return fail({ message: 'Taille max 10 Mo' });
      const path = `${tenantId}/${crypto.randomUUID()}/${crypto.randomUUID()}.${ext}`;
      const up = await sb.storage.from('docs').upload(path, f, { contentType: f.type, upsert: false });
      if (up.error) return fail(up.error);
      const row = { title: title.value.trim(), kind: k.value, module_code: m.value || null, storage_path: path, mime: f.type, size_bytes: f.size, uploaded_by: uid };
      if (prev) Object.assign(row, { doc_group: prev.doc_group, version: prev.version + 1, party_id: prev.party_id, entity: prev.entity, entity_id: prev.entity_id });
      const { error } = await sb.from('documents').insert(row);
      if (error) { await sb.storage.from('docs').remove([path]); return fail(error); }
      toast('Document ajouté');
      mount(root, { sb, tenantId, uid, admin, canWrite, modules });
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Documents', onclick: () => mount(root, { sb, tenantId, uid, admin, canWrite, modules }) }),
      el('h2', { textContent: prev ? `Nouvelle version de « ${prev.title} »` : 'Nouveau document' }),
      field('Fichier (max 10 Mo)', file), field('Titre', title), el('div', { className: 'grid3' }, field('Type', k), field('Module', m)),
      el('button', { type: 'submit', textContent: 'Téléverser' })));
  }

  [mod, kind, q].forEach((n) => { n.oninput = n.onchange = load; });
  root.replaceChildren(el('div', { className: 'bar-top' }, q, mod, kind, canWrite && el('button', { textContent: '+ Document', onclick: () => uploadForm(null) })), list);
  load();
}
