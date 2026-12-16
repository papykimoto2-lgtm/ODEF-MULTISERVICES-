import { el, num, field, select, toast } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const DOCS = [['ordre_mission', 'Ordre de mission'], ['bon_chargement', 'Bon de chargement'], ['bon_livraison', 'Bon de livraison'], ['lettre_voiture', 'Lettre de voiture'], ['bordereau', 'Bordereau de transport'],
  ['controle_vehicule', 'Fiche de contrôle véhicule'], ['rapport_mission', 'Rapport de mission'], ['justificatif_peage', 'Justificatif de péage'], ['justificatif_carburant', 'Justificatif de carburant']];
const ROLES = [['conducteur', 'Conducteur'], ['convoyeur', 'Convoyeur'], ['manutentionnaire', 'Manutentionnaire'], ['accompagnateur', 'Accompagnateur']];
const CHECK = ['Pneus et pression', 'Freins', 'Éclairage et signalisation', 'Niveaux (huile, eau, carburant)', 'Arrimage et bâches', 'Extincteur et triangle', 'Documents de bord'];
const TST = { planifie: 'Planifié', en_cours: 'En cours', livre: 'Livré', annule: 'Annulé' };
const label = (l, v) => (l.find((x) => x[0] === v) || [, v])[1];
const inp = (o) => el('input', o);

export async function render(ctx, id) {
  const { sb, canWrite, fail } = ctx;
  const run = async (p, ok) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), ctx.reload()); };
  if (!id) {
    const r = await sb.from('trp_trip_summary').select('id,number,trip_date,plate,driver_name,origin,destination,status').order('trip_date', { ascending: false }).order('number', { ascending: false }).limit(200);
    if (r.error) throw r.error;
    return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Missions & documents' }), el('p', { className: 'muted', textContent: 'Ordres de mission, bons, lettres de voiture, contrôles' }))),
      section('', r.data.length ? table(['N°', 'Date', 'Véhicule', 'Conducteur', 'Trajet', 'Statut'], r.data.map((x) => el('tr', {}, el('td', {}, el('a', { href: '#/missions/' + x.id, textContent: x.number })), el('td', { textContent: x.trip_date }), el('td', { textContent: x.plate }), el('td', { textContent: x.driver_name || '' }),
        el('td', { textContent: `${x.origin} → ${x.destination}` }), el('td', { textContent: TST[x.status] })))) : empty('Aucune mission.', '🚚')));
  }
  const [t, docs, crew, staff] = await Promise.all([sb.from('trp_trip_summary').select('*').eq('id', id).single(), sb.from('trp_trip_docs').select('*').eq('trip_id', id).order('issued_at'),
    sb.from('trp_trip_crew').select('id,role,trp_drivers(name)').eq('trip_id', id), sb.from('trp_drivers').select('id,name,crew_role').eq('active', true).order('name').limit(500)]);
  if (t.error || docs.error || crew.error) throw t.error || docs.error || crew.error;
  const x = t.data, open = ['planifie', 'en_cours'].includes(x.status);
  const viewer = el('div', { className: 'docview' });
  const show = (d) => { const p = d.payload, e = p.extra || {};
    viewer.replaceChildren(el('h2', { textContent: `${label(DOCS, d.kind)} · ${d.number}` }), el('p', { className: 'muted', textContent: 'Émis le ' + new Date(d.issued_at).toLocaleString('fr-FR') }),
      table(['', ''], [['Mission', p.trip], ['Commande', p.order], ['Date', p.trip_date], ['Client', p.customer], ['Départ', p.origin], ['Arrivée', p.destination], ['Marchandise', [p.cargo, p.qty && p.qty + ' ' + (p.unit || '')].filter(Boolean).join(' · ')],
        ['Véhicule', [p.plate, p.vehicle, p.capacity_t && p.capacity_t + ' t'].filter(Boolean).join(' · ')], ['Conducteur', [p.driver, p.driver_phone].filter(Boolean).join(' · ')], ['Équipage', (p.crew || []).map((c) => `${c.name} (${c.role})`).join(', ')],
        ...Object.entries(e).map(([k, v]) => [k.replaceAll('_', ' '), String(v)])].filter((r) => r[1]).map((r) => el('tr', {}, el('th', { textContent: r[0] }), el('td', { textContent: r[1] })))),
      el('div', { className: 'actions noprint' }, el('button', { onclick: () => window.print(), textContent: 'Imprimer / PDF' })), el('p', { className: 'muted', textContent: 'Signatures : conducteur ________   expéditeur ________   destinataire ________' }));
    viewer.scrollIntoView?.({ block: 'nearest' }); };
  const kind = select(DOCS, 'ordre_mission'), obs = inp({ maxLength: 300, placeholder: 'Observation (optionnel)', ariaLabel: 'Observation' }), checks = CHECK.map((c) => ({ c, i: inp({ type: 'checkbox', ariaLabel: c }) }));
  const checkBox = el('div', { className: 'inline wrap', hidden: true }, checks.map(({ c, i }) => el('label', { className: 'chk' }, i, c)));
  kind.onchange = () => { checkBox.hidden = kind.value !== 'controle_vehicule'; };
  const issue = canWrite && el('form', { className: 'inline wrap noprint', onsubmit: (e) => { e.preventDefault();
    const extra = {}; if (obs.value.trim()) extra.observation = obs.value.trim(); if (kind.value === 'controle_vehicule') checks.forEach(({ c, i }) => { extra[c] = i.checked ? 'conforme' : 'à vérifier'; });
    run(sb.rpc('trp_trip_doc_issue', { p_trip: id, p_kind: kind.value, p_extra: extra }), (n) => 'Document émis : ' + n); } }, kind, obs, el('button', { type: 'submit', textContent: 'Émettre' }), checkBox);
  const cr = { p: select([['', '— Personne —'], ...staff.data.map((s) => [s.id, `${s.name} (${s.crew_role})`])], ''), r: select(ROLES, 'convoyeur') };
  const crewForm = canWrite && open && el('form', { className: 'inline noprint', onsubmit: (e) => { e.preventDefault(); if (!cr.p.value) return fail({ message: 'Choisir une personne' }); run(sb.rpc('trp_crew_set', { p_trip: id, p_driver: cr.p.value, p_role: cr.r.value }), 'Équipage mis à jour'); } }, cr.p, cr.r, el('button', { type: 'submit', textContent: 'Affecter' }));
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('a', { className: 'back', href: '#/missions', textContent: '← Missions' }), el('h1', { textContent: `${x.number} · ${x.origin} → ${x.destination}` }), el('p', { className: 'muted', textContent: `${TST[x.status]} · ${x.trip_date} · ${x.plate}${x.driver_name ? ' · ' + x.driver_name : ''}` }))),
    el('div', { className: 'kpis compact noprint' }, kpi('Documents émis', String(docs.data.length)), kpi('Équipage', String(crew.data.length + (x.driver_name ? 1 : 0)))),
    section('Équipage', crewForm, el('ul', { className: 'plain' }, x.driver_name && el('li', { textContent: `${x.driver_name} (conducteur affecté)` }),
      ...crew.data.map((c) => el('li', {}, `${c.trp_drivers?.name} — ${label(ROLES, c.role)} `, canWrite && open && el('button', { className: 'ghost sm', textContent: '✕', ariaLabel: 'Retirer', onclick: () => run(sb.rpc('trp_crew_remove', { p_id: c.id }), 'Retiré') }))))),
    section('Documents de mission', issue, docs.data.length ? table(['N°', 'Type', 'Émis le', ''], docs.data.map((d) => el('tr', {}, el('td', { textContent: d.number }), el('td', { textContent: label(DOCS, d.kind) }), el('td', { textContent: new Date(d.issued_at).toLocaleString('fr-FR') }),
      el('td', {}, el('button', { className: 'ghost sm', textContent: 'Ouvrir', onclick: () => show(d) }))))) : empty('Aucun document émis.', '📄')), viewer);
}
