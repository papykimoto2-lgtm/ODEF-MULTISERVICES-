import { el, num, fmt, field, select, toast, today, downloadCsv } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const ST = { demande: 'Demande', devis: 'Devis', confirme: 'Confirmée', planifie: 'Planifiée', execute: 'Exécutée', refuse: 'Refusée', annule: 'Annulée' };
const CH = [['commercial', 'Service commercial'], ['portail', 'Portail client'], ['telephone', 'Téléphone'], ['whatsapp', 'WhatsApp'], ['pole', 'Autre pôle ODEF'], ['import', 'Import / API']];
const URG = [['normale', 'Normale'], ['urgente', 'Urgente'], ['critique', 'Critique']];
const PACK = [['', '— Conditionnement —'], ['palette', 'Palette'], ['sac', 'Sac'], ['vrac', 'Vrac'], ['colis', 'Colis'], ['autre', 'Autre']];
const tag = (s) => el('span', { className: 'badge b-' + (s === 'execute' ? 'approuve' : s === 'refuse' || s === 'annule' ? 'annule' : s === 'confirme' || s === 'planifie' ? 'envoye' : 'provisoire'), textContent: ST[s] });
const inp = (o) => el('input', o);

export async function render(ctx, id) {
  const { sb, canWrite, admin, fail } = ctx;
  const run = async (p, ok, after) => { const { data, error } = await p; if (error) return fail(error); toast(typeof ok === 'function' ? ok(data) : ok); after ? after(data) : ctx.reload(); };
  const root = el('div', { className: 'page' });
  if (id && id !== 'new') return detail(id);
  return id === 'new' ? form() : list();

  async function list() {
    const r = await sb.from('trp_order_summary').select('*').order('created_at', { ascending: false }).limit(300);
    if (r.error) throw r.error;
    const open = r.data.filter((x) => ['demande', 'devis', 'confirme', 'planifie'].includes(x.status));
    const filter = select([['', 'Tous les statuts'], ...Object.entries(ST)], ''); filter.ariaLabel = 'Statut';
    const body = el('div');
    const draw = () => body.replaceChildren(r.data.filter((x) => !filter.value || x.status === filter.value).length ? table(['N°', 'Date', 'Départ → Arrivée', 'Marchandise', 'Urgence', 'Prix', 'Voyages', 'Statut'], r.data.filter((x) => !filter.value || x.status === filter.value).map((x) =>
      el('tr', { className: 'clickable', onclick: () => { location.hash = '#/commandes/' + x.id; } }, el('td', {}, el('a', { href: '#/commandes/' + x.id, textContent: x.number })), el('td', { textContent: x.created_at.slice(0, 10) }), el('td', { textContent: `${x.shipper} → ${x.consignee}` }),
        el('td', { textContent: `${x.cargo}${x.qty ? ' · ' + x.qty + ' ' + (x.unit || '') : ''}` }), el('td', { textContent: x.urgency === 'normale' ? '' : x.urgency }), el('td', { className: 'r', textContent: x.price ? fmt(x.price) : '—' }),
        el('td', { textContent: x.trips ? `${x.trips_done}/${x.trips}` : '' }), el('td', {}, tag(x.status))))) : empty('Aucune commande.', '📦'));
    filter.onchange = draw; draw();
    root.append(el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Commandes de transport' }), el('p', { className: 'muted', textContent: 'Demande → devis → confirmation → planification → livraison' })),
        el('div', { className: 'hactions' }, canWrite && el('a', { className: 'btn', href: '#/commandes/new', textContent: '+ Nouvelle demande' }))),
      el('div', { className: 'kpis compact' }, kpi('À chiffrer', String(r.data.filter((x) => x.status === 'demande').length)), kpi('Devis en attente', String(r.data.filter((x) => x.status === 'devis').length)),
        kpi('À planifier', String(r.data.filter((x) => x.status === 'confirme').length), { tone: r.data.some((x) => x.status === 'confirme') ? 'bad' : '' }), kpi('Carnet ouvert', fmt(open.reduce((a, x) => a + num(x.price), 0)))),
      section('', el('div', { className: 'inline wrap' }, filter, el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['N°', 'Statut', 'Départ', 'Arrivée', 'Marchandise', 'Prix', 'Coût prévu', 'Marge prévue'], ...r.data.map((x) => [x.number, ST[x.status], x.shipper, x.consignee, x.cargo, x.price, x.cost_est, x.margin_est])], 'commandes-transport.csv') })), body));
    return root;
  }

  async function form() {
    const [cs, ps] = await Promise.all([sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500), sb.from('btp_projects').select('id,code,name').order('created_at', { ascending: false }).limit(200)]);
    const f = { ch: select(CH, 'commercial'), c: select([['', '— Client externe —'], ...(cs.data || []).map((c) => [c.id, c.name])], ''), p: select([['', '— Chantier ODEF (interne) —'], ...(ps.data || []).map((p) => [p.id, `${p.code || ''} ${p.name}`])], ''),
      ship: inp({ required: true, minLength: 2, maxLength: 200 }), shipc: inp({ maxLength: 120 }), cons: inp({ required: true, minLength: 2, maxLength: 200 }), consc: inp({ maxLength: 120 }), cargo: inp({ required: true, minLength: 2, maxLength: 200 }),
      qty: inp({ type: 'number', min: 0, step: 'any' }), unit: inp({ value: 't', maxLength: 12 }), w: inp({ type: 'number', min: 0, step: 'any' }), vol: inp({ type: 'number', min: 0, step: 'any' }), pack: select(PACK, ''), vk: inp({ maxLength: 40, placeholder: 'Ex. camion-benne' }),
      date: inp({ type: 'date', value: today() }), urg: select(URG, 'normale'), ins: inp({ maxLength: 1000 }) };
    const stops = el('div'); const addStop = (kind) => stops.append(el('div', { className: 'inline wrap', dataset: { kind } }, el('b', { textContent: kind === 'chargement' ? 'Chargement' : 'Livraison' }), inp({ placeholder: 'Lieu', required: true, minLength: 2, maxLength: 200, ariaLabel: 'Lieu' }), inp({ placeholder: 'Contact', maxLength: 120, ariaLabel: 'Contact' }), inp({ type: 'date', ariaLabel: 'Date prévue' }), el('button', { type: 'button', className: 'ghost sm', textContent: '✕', ariaLabel: 'Retirer', onclick: (e) => e.target.closest('div').remove() })));
    root.append(el('form', { className: 'form', onsubmit: async (e) => { e.preventDefault();
      if (!f.c.value && !f.p.value) return fail({ message: 'Client ou chantier interne obligatoire' });
      const row = { channel: f.ch.value, customer_id: f.c.value || null, project_id: f.p.value || null, shipper: f.ship.value.trim(), shipper_contact: f.shipc.value.trim() || null, consignee: f.cons.value.trim(), consignee_contact: f.consc.value.trim() || null, cargo: f.cargo.value.trim(),
        qty: f.qty.value === '' ? null : num(f.qty.value), unit: f.unit.value.trim() || null, weight_kg: f.w.value === '' ? null : num(f.w.value), volume_m3: f.vol.value === '' ? null : num(f.vol.value), packaging: f.pack.value || null, vehicle_kind: f.vk.value.trim() || null,
        requested_date: f.date.value || null, urgency: f.urg.value, instructions: f.ins.value.trim() || null };
      const { data, error } = await sb.from('trp_orders').insert(row).select('id').single(); if (error) return fail(error);
      const rows = [...stops.children].map((d, i) => ({ order_id: data.id, seq: i + 1, kind: d.dataset.kind, place: d.querySelectorAll('input')[0].value.trim(), contact: d.querySelectorAll('input')[1].value.trim() || null, planned_on: d.querySelectorAll('input')[2].value || null }));
      if (rows.length) { const s = await sb.from('trp_order_stops').insert(rows); if (s.error) return fail(s.error); }
      toast('Demande enregistrée'); location.hash = '#/commandes/' + data.id; } },
      el('a', { className: 'back', href: '#/commandes', textContent: '← Commandes' }), el('h2', { textContent: 'Nouvelle demande de transport' }),
      el('div', { className: 'grid3' }, field('Canal', f.ch), field('Client', f.c), field('Chantier (interne)', f.p)),
      el('div', { className: 'grid3' }, field('Expéditeur (lieu)', f.ship), field('Contact expéditeur', f.shipc), field('Date souhaitée', f.date)),
      el('div', { className: 'grid3' }, field('Destinataire (lieu)', f.cons), field('Contact destinataire', f.consc), field('Urgence', f.urg)),
      el('div', { className: 'grid3' }, field('Marchandise', f.cargo), field('Quantité', f.qty), field('Unité', f.unit)),
      el('div', { className: 'grid3' }, field('Poids (kg)', f.w), field('Volume (m³)', f.vol), field('Conditionnement', f.pack)), el('div', { className: 'grid3' }, field('Véhicule requis', f.vk), field('Instructions', f.ins)),
      el('h3', { textContent: 'Points multiples (optionnel)' }), stops, el('div', { className: 'actions' }, el('button', { type: 'button', className: 'ghost', textContent: '+ Point de chargement', onclick: () => addStop('chargement') }), el('button', { type: 'button', className: 'ghost', textContent: '+ Point de livraison', onclick: () => addStop('livraison') })),
      el('button', { type: 'submit', textContent: 'Enregistrer la demande' })));
    return root;
  }

  async function detail(oid) {
    const [o, st, tr, vs, ds] = await Promise.all([sb.from('trp_order_summary').select('*').eq('id', oid).single(), sb.from('trp_order_stops').select('*').eq('order_id', oid).order('seq'),
      sb.from('trp_trips').select('*, trp_vehicles(plate), trp_drivers(name)').eq('order_id', oid).order('trip_date'), sb.from('trp_vehicle_view').select('*').eq('active', true).order('plate').limit(200), sb.from('trp_drivers').select('id,name').eq('active', true).order('name').limit(200)]);
    if (o.error) throw o.error; if (st.error || tr.error) throw st.error || tr.error;
    const x = o.data, back = el('a', { className: 'back', href: '#/commandes', textContent: '← Commandes' });
    const trips = tr.data || [];
    const q = { dist: inp({ type: 'number', min: 0, step: 'any', value: x.distance_km ?? '', ariaLabel: 'Distance (km)' }), fuel: inp({ type: 'number', min: 0, value: x.cost_fuel || '', ariaLabel: 'Carburant' }), toll: inp({ type: 'number', min: 0, value: x.cost_toll || '', ariaLabel: 'Péages' }),
      hand: inp({ type: 'number', min: 0, value: x.cost_handling || '', ariaLabel: 'Manutention' }), oth: inp({ type: 'number', min: 0, value: x.cost_other || '', ariaLabel: 'Autres frais' }), ret: inp({ type: 'number', min: 0, value: x.cost_return || '', ariaLabel: 'Retour à vide' }), mar: inp({ type: 'number', min: 0, max: 200, step: 'any', value: x.margin_pct || 20, ariaLabel: 'Marge %' }) };
    const quoteForm = canWrite && ['demande', 'devis'].includes(x.status) && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      run(sb.rpc('trp_order_quote', { p_id: oid, p_distance: q.dist.value === '' ? null : num(q.dist.value), p_fuel: num(q.fuel.value), p_toll: num(q.toll.value), p_handling: num(q.hand.value), p_other: num(q.oth.value), p_return: num(q.ret.value), p_margin: num(q.mar.value) }), (p) => 'Devis calculé : ' + fmt(p)); } },
      el('h3', { textContent: 'Devis de transport' }), el('div', { className: 'grid3' }, field('Distance (km)', q.dist), field('Carburant', q.fuel), field('Péages', q.toll), field('Manutention', q.hand), field('Autres frais', q.oth), field('Retour à vide', q.ret), field('Marge %', q.mar)),
      el('button', { type: 'submit', textContent: 'Calculer le devis' }));
    const note = (label, fn) => () => { const n = prompt(label); if (n === null) return; fn(n); };
    const acts = canWrite && el('div', { className: 'actions' },
      ['demande', 'devis'].includes(x.status) && x.customer_id && el('button', { className: 'ghost', textContent: 'Chiffrer selon le contrat', onclick: () => run(sb.rpc('trp_order_price_from_contract', { p_id: oid, p_km: q.dist.value === '' ? null : num(q.dist.value) }), 'Devis calculé depuis le contrat') }),
      x.status === 'devis' && el('button', { textContent: 'Confirmer (accord client)', onclick: () => run(sb.rpc('trp_order_decide', { p_id: oid, p_to: 'confirme', p_note: null }), 'Commande confirmée') }),
      ['demande', 'devis'].includes(x.status) && el('button', { className: 'ghost', textContent: 'Refuser', onclick: note('Motif du refus', (n) => run(sb.rpc('trp_order_decide', { p_id: oid, p_to: 'refuse', p_note: n }), 'Demande refusée')) }),
      ['demande', 'devis', 'confirme', 'planifie'].includes(x.status) && el('button', { className: 'danger', textContent: 'Annuler', onclick: note('Motif de l\'annulation', (n) => run(sb.rpc('trp_order_decide', { p_id: oid, p_to: 'annule', p_note: n }), 'Commande annulée')) }),
      x.status === 'planifie' && el('button', { textContent: 'Clôturer la commande', onclick: () => run(sb.rpc('trp_order_close', { p_id: oid }), 'Commande clôturée') }));
    const dv = select((vs.data || []).map((v) => [v.id, `${v.plate} · ${v.name || ''} · ${v.capacity_t ?? '?'} t · ${v.status}`]), ''), dd = select([['', '— Chauffeur —'], ...(ds.data || []).map((d) => [d.id, d.name])], ''), dt = inp({ type: 'date', value: x.requested_date || today(), required: true, ariaLabel: 'Date du voyage' });
    const dispatch = canWrite && ['confirme', 'planifie'].includes(x.status) && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      run(sb.rpc('trp_order_dispatch', { p_id: oid, p_vehicle: dv.value, p_driver: dd.value || null, p_date: dt.value, p_override: false }), 'Voyage planifié'); } },
      el('h3', { textContent: x.status === 'confirme' ? 'Planifier' : 'Ajouter un voyage' }), el('div', { className: 'grid3' }, field('Véhicule', dv), field('Chauffeur', dd), field('Date', dt)),
      el('p', { className: 'muted', textContent: 'Contrôles : charge utile, assurance, visite technique, permis, double affectation. Indicatif : la vérification physique et réglementaire reste de la responsabilité du transporteur.' }), el('button', { type: 'submit', textContent: 'Affecter' }));
    root.append(el('header', { className: 'page-h' }, el('div', {}, back, el('h1', {}, `${x.number} `, tag(x.status)), el('p', { className: 'muted', textContent: `${x.shipper} → ${x.consignee} · ${x.cargo}${x.qty ? ' · ' + x.qty + ' ' + (x.unit || '') : ''}${x.weight_kg ? ' · ' + x.weight_kg + ' kg' : ''}${x.volume_m3 ? ' · ' + x.volume_m3 + ' m³' : ''} · urgence ${x.urgency}` }))),
      el('div', { className: 'kpis compact' }, kpi('Prix', x.price ? fmt(x.price) : '—'), kpi('Coût prévu', x.cost_est ? fmt(x.cost_est) : '—'), kpi('Marge prévue', x.price ? fmt(x.margin_est) : '—'), kpi('Voyages', `${x.trips_done}/${x.trips}`)),
      x.decision_note && el('p', { className: 'muted', textContent: 'Décision : ' + x.decision_note }), acts, quoteForm, dispatch,
      st.data.length ? section('Points de chargement et de livraison', table(['#', 'Type', 'Lieu', 'Contact', 'Date'], st.data.map((s) => el('tr', {}, el('td', { textContent: String(s.seq) }), el('td', { textContent: s.kind }), el('td', { textContent: s.place }), el('td', { textContent: s.contact || '' }), el('td', { textContent: s.planned_on || '' }))))) : null,
      section('Voyages', trips.length ? table(['N°', 'Date', 'Véhicule', 'Chauffeur', 'Statut', 'Prix', 'Marge'], trips.map((t) => el('tr', {}, el('td', {}, el('a', { href: '#/missions/' + t.id, textContent: t.number })), el('td', { textContent: t.trip_date }), el('td', { textContent: t.trp_vehicles?.plate || '' }), el('td', { textContent: t.trp_drivers?.name || '' }), el('td', { textContent: t.status }), el('td', { className: 'r', textContent: fmt(t.price) }), el('td', { className: 'r', textContent: t.status === 'livre' ? fmt(num(t.price) - num(t.fuel_cost) - num(t.other_cost)) : '' })))) : empty('Aucun voyage planifié.', '🚚')));
    return root;
  }
}
