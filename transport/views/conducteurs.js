import { el, num, field, select, toast, today } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const ROLES = [['conducteur', 'Conducteur'], ['convoyeur', 'Convoyeur'], ['manutentionnaire', 'Manutentionnaire'], ['accompagnateur', 'Accompagnateur']];
const NK = [['evaluation', 'Évaluation'], ['incident', 'Incident'], ['formation', 'Formation']];
const inp = (o) => el('input', o);
const label = (l, v) => (l.find((x) => x[0] === v) || [, v])[1];

export async function render(ctx, id) {
  const { sb, canWrite, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const r = await sb.from('trp_drivers').select('*').eq('active', true).order('name').limit(500);
  if (r.error) throw r.error;
  const limit = new Date(Date.now() + 30 * 864e5).toISOString().slice(0, 10);
  if (id) return dossier(id === 'new' ? null : r.data.find((d) => d.id === id));
  const soon = (d) => d && d <= limit;
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Conducteurs & équipages' }), el('p', { className: 'muted', textContent: 'Dossiers, habilitations, évaluations' })), el('div', { className: 'hactions' }, canWrite && el('a', { className: 'btn', href: '#/conducteurs/new', textContent: '+ Personne' }))),
    el('div', { className: 'kpis compact' }, kpi('Personnel', String(r.data.length)), kpi('Conducteurs', String(r.data.filter((d) => d.crew_role === 'conducteur').length)), kpi('Permis / visite médicale à 30 j', String(r.data.filter((d) => soon(d.licence_expiry) || soon(d.medical_expiry)).length), { tone: r.data.some((d) => soon(d.licence_expiry) || soon(d.medical_expiry)) ? 'bad' : '' })),
    section('', r.data.length ? table(['Nom', 'Fonction', 'Téléphone', 'Permis', 'Fin permis', 'Visite médicale', ''], r.data.map((d) => el('tr', {}, el('td', {}, el('a', { href: '#/conducteurs/' + d.id, textContent: d.name })), el('td', { textContent: label(ROLES, d.crew_role) }), el('td', { textContent: d.phone || '' }),
      el('td', { textContent: d.licence_categories || '' }), el('td', { textContent: d.licence_expiry || '' }), el('td', { textContent: d.medical_expiry || '' }), el('td', { textContent: soon(d.licence_expiry) || soon(d.medical_expiry) ? '⚠' : '' })))) : empty('Aucune personne enregistrée.', '🧑‍✈️')));

  async function dossier(d) {
    const notes = d ? await sb.from('trp_driver_notes').select('*').eq('driver_id', d.id).order('noted_on', { ascending: false }).limit(200) : { data: [] };
    const trips = d ? await sb.from('trp_trips').select('id,number,trip_date,origin,destination,status').eq('driver_id', d.id).order('trip_date', { ascending: false }).limit(20) : { data: [] };
    const f = { name: inp({ value: d?.name || '', required: true, minLength: 2, maxLength: 120 }), role: select(ROLES, d?.crew_role || 'conducteur'), phone: inp({ value: d?.phone || '', maxLength: 30 }), addr: inp({ value: d?.address || '', maxLength: 200 }),
      lic: inp({ value: d?.licence_no || '', maxLength: 40 }), cat: inp({ value: d?.licence_categories || '', maxLength: 40, placeholder: 'Ex. C, EC' }), exp: inp({ type: 'date', value: d?.licence_expiry || '' }), med: inp({ type: 'date', value: d?.medical_expiry || '' }),
      con: inp({ value: d?.contract_ref || '', maxLength: 60 }), qual: inp({ value: d?.qualifications || '', maxLength: 500 }) };
    const t = (x) => x.value.trim() || null;
    const nf = { k: select(NK, 'evaluation'), on: inp({ type: 'date', value: today(), ariaLabel: 'Date' }), s: inp({ type: 'number', min: 1, max: 5, placeholder: 'Note 1-5', ariaLabel: 'Note' }), n: inp({ required: true, minLength: 3, maxLength: 500, placeholder: 'Observation', ariaLabel: 'Observation' }) };
    return el('div', { className: 'page' }, el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      const row = { name: f.name.value.trim(), crew_role: f.role.value, phone: t(f.phone), address: t(f.addr), licence_no: t(f.lic), licence_categories: t(f.cat), licence_expiry: f.exp.value || null, medical_expiry: f.med.value || null, contract_ref: t(f.con), qualifications: t(f.qual) };
      run(d ? sb.from('trp_drivers').update(row).eq('id', d.id) : sb.from('trp_drivers').insert(row), 'Dossier enregistré').then(() => { location.hash = '#/conducteurs'; }); } },
      el('a', { className: 'back', href: '#/conducteurs', textContent: '← Personnel' }), el('h2', { textContent: d ? d.name : 'Nouvelle personne' }),
      el('div', { className: 'grid3' }, field('Nom', f.name), field('Fonction', f.role), field('Téléphone', f.phone)), el('div', { className: 'grid3' }, field('Adresse', f.addr), field('Contrat (réf.)', f.con)),
      el('h3', { textContent: 'Habilitations' }), el('div', { className: 'grid3' }, field('N° de permis', f.lic), field('Catégories', f.cat), field('Fin de validité', f.exp)), el('div', { className: 'grid3' }, field('Visite médicale (échéance)', f.med), field('Qualifications / formations', f.qual)),
      canWrite && el('button', { type: 'submit', textContent: 'Enregistrer' })),
      d && section('Évaluations, incidents, formations', canWrite && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_driver_note_add', { p_driver: d.id, p_kind: nf.k.value, p_note: nf.n.value.trim(), p_score: nf.s.value === '' ? null : Math.round(num(nf.s.value)), p_on: nf.on.value }), 'Note ajoutée'); } },
        nf.k, nf.on, nf.s, nf.n, el('button', { type: 'submit', textContent: 'Ajouter' })),
        notes.data.length ? table(['Date', 'Type', 'Note', 'Observation'], notes.data.map((x) => el('tr', {}, el('td', { textContent: x.noted_on }), el('td', { textContent: label(NK, x.kind) }), el('td', { textContent: x.score ? x.score + '/5' : '' }), el('td', { textContent: x.note })))) : empty('Aucune note.', '📝')),
      d && section('Dernières missions', trips.data.length ? table(['N°', 'Date', 'Trajet', 'Statut'], trips.data.map((x) => el('tr', {}, el('td', {}, el('a', { href: '#/missions/' + x.id, textContent: x.number })), el('td', { textContent: x.trip_date }), el('td', { textContent: `${x.origin} → ${x.destination}` }), el('td', { textContent: x.status })))) : empty('Aucune mission.', '🚚')));
  }
}
