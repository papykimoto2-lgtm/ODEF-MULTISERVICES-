import { el, num, field, select, toast } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const TST = { preparee: ['Préparée', 'warn'], chargee: ['Chargée', 'warn'], en_cours: ['En cours', 'warn'], terminee: ['Terminée', 'ok'], annulee: ['Annulée', 'bad'] };
const SST = { a_livrer: ['À livrer', 'warn'], livre: ['Livré', 'ok'], echec: ['Échec', 'bad'] };
const FAIL = [['absent', 'Destinataire absent'], ['adresse_introuvable', 'Adresse introuvable'], ['refus', 'Livraison refusée'], ['acces_impossible', 'Accès impossible'], ['autre', 'Autre (préciser)']];
const WK = [['propre', 'Propre'], ['loue', 'Loué'], ['client', 'Chez le client'], ['partenaire', 'Partenaire']];
const qty = (v) => Number(v).toLocaleString('fr-FR', { maximumFractionDigits: 3 });
const inp = (o) => el('input', o);
const tag = (t, tone) => el('span', { className: 'badge b-' + tone, textContent: t });

export async function render(ctx) {
  const { sb, canWrite, level, fail } = ctx;
  const mgr = canWrite && level >= 2;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const [wh, items, stock, tours, stops, lines, trips, moves] = await Promise.all([
    sb.from('trp_warehouses').select('*').order('code'),
    sb.from('trp_wh_items').select('*').eq('active', true).order('ref'),
    sb.from('trp_wh_stock_view').select('*').order('warehouse_code').limit(500),
    sb.from('trp_tour_summary').select('*').order('loaded_at', { ascending: false, nullsFirst: true }).limit(100),
    sb.from('trp_stops').select('*').order('seq').limit(1000),
    sb.from('trp_stop_lines').select('stop_id,item_id,qty_planned,qty_delivered').limit(3000),
    sb.from('trp_trips').select('id,number,destination,trip_date,status').in('status', ['planifie', 'en_cours']).order('trip_date').limit(200),
    sb.from('trp_wh_moves').select('*').order('created_at', { ascending: false }).limit(50)]);
  for (const r of [wh, items, stock, tours, stops, lines, trips]) if (r.error) throw r.error;
  const stockVisible = !moves.error;
  const it = Object.fromEntries(items.data.map((i) => [i.id, i]));
  const whName = Object.fromEntries(wh.data.map((w) => [w.id, w.code]));
  const activeWh = wh.data.filter((w) => w.active);
  const used = new Set(tours.data.map((t) => t.trip_id));
  const free = trips.data.filter((t) => !used.has(t.id));
  const lineOf = (sid) => lines.data.filter((l) => l.stop_id === sid);
  const lineTxt = (sid) => lineOf(sid).map((l) => `${qty(l.qty_planned)} × ${it[l.item_id]?.ref || '?'}`).join(', ');

  const onHand = stock.data.reduce((s, r) => s + Number(r.qty), 0);
  const open = tours.data.filter((t) => ['preparee', 'chargee', 'en_cours'].includes(t.status));
  const late = tours.data.reduce((s, t) => s + Number(t.late_stops), 0);
  const fails = tours.data.reduce((s, t) => s + Number(t.failed_stops), 0);
  const done = tours.data.reduce((s, t) => s + Number(t.delivered_stops), 0);
  const rate = done + fails ? Math.round(done * 1000 / (done + fails)) / 10 : null;

  const w = { code: inp({ maxLength: 20, required: true, placeholder: 'Code (ABJ)', ariaLabel: 'Code' }), name: inp({ maxLength: 80, required: true, placeholder: 'Nom', ariaLabel: 'Nom' }), kind: select(WK, 'propre'), city: inp({ maxLength: 60, placeholder: 'Ville', ariaLabel: 'Ville' }) };
  const whForm = mgr && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_wh_save', { p_id: null, p_code: w.code.value, p_name: w.name.value, p_kind: w.kind.value, p_city: w.city.value || null, p_address: null, p_lat: null, p_lng: null, p_active: true }), 'Entrepôt créé'); } },
    w.code, w.name, w.kind, w.city, el('button', { type: 'submit', textContent: 'Ajouter l’entrepôt' }));
  const a = { ref: inp({ maxLength: 40, required: true, placeholder: 'Référence', ariaLabel: 'Référence' }), name: inp({ maxLength: 120, required: true, placeholder: 'Désignation', ariaLabel: 'Désignation' }), unit: inp({ maxLength: 12, value: 'u', ariaLabel: 'Unité' }) };
  const itemForm = mgr && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
    run(sb.rpc('trp_wh_item_save', { p_id: null, p_ref: a.ref.value, p_name: a.name.value, p_unit: a.unit.value, p_customer: null, p_active: true }), 'Article créé'); } }, a.ref, a.name, a.unit, el('button', { type: 'submit', textContent: 'Ajouter l’article' }));

  const m = { wh: select(activeWh.map((x) => [x.id, x.code]), activeWh[0]?.id), to: select(activeWh.map((x) => [x.id, x.code]), activeWh[1]?.id || activeWh[0]?.id), item: select(items.data.map((i) => [i.id, `${i.ref} — ${i.name}`]), items.data[0]?.id),
    qty: inp({ type: 'number', min: 0, step: 'any', required: true, placeholder: 'Quantité', ariaLabel: 'Quantité' }), doc: inp({ maxLength: 60, placeholder: 'N° bon / motif', ariaLabel: 'Document ou motif' }) };
  const act = (fn, ok) => (e) => { e.preventDefault(); fn(); };
  const moveForm = mgr && el('form', { className: 'inline wrap' }, m.wh, m.to, m.item, m.qty, m.doc,
    el('button', { type: 'button', textContent: 'Réceptionner', onclick: act(() => run(sb.rpc('trp_wh_receive', { p_wh: m.wh.value, p_item: m.item.value, p_qty: num(m.qty.value), p_doc_ref: m.doc.value }), 'Réception enregistrée')) }),
    el('button', { type: 'button', className: 'ghost', textContent: 'Inventaire (nouveau stock)', onclick: act(() => run(sb.rpc('trp_wh_adjust', { p_wh: m.wh.value, p_item: m.item.value, p_new_qty: num(m.qty.value), p_reason: m.doc.value }), 'Inventaire enregistré')) }),
    el('button', { type: 'button', className: 'ghost', textContent: 'Transférer vers →', onclick: act(() => run(sb.rpc('trp_wh_transfer', { p_from: m.wh.value, p_to: m.to.value, p_item: m.item.value, p_qty: num(m.qty.value), p_note: m.doc.value || null }), 'Transfert enregistré')) }));

  const t = { trip: select(free.map((x) => [x.id, `${x.number || ''} ${x.destination || ''} ${x.trip_date}`.trim()]), free[0]?.id), wh: select(activeWh.map((x) => [x.id, x.code]), activeWh[0]?.id) };
  const tourForm = mgr && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_tour_create', { p_trip: t.trip.value, p_wh: t.wh.value }), 'Tournée créée'); } }, t.trip, t.wh, el('button', { type: 'submit', textContent: 'Créer la tournée' }));

  const addStop = (tour) => {
    const who = window.prompt('Destinataire'); if (!who) return;
    const addr = window.prompt('Adresse'); if (!addr) return;
    const ref = window.prompt('Référence article (' + items.data.map((i) => i.ref).join(', ') + ')'); const item = items.data.find((i) => i.ref.toLowerCase() === (ref || '').toLowerCase()); if (!item) return toast('Article inconnu');
    const q = window.prompt('Quantité'); if (!q) return;
    run(sb.rpc('trp_stop_add', { p_tour: tour.id, p_consignee: who, p_address: addr, p_lat: null, p_lng: null, p_from: null, p_to: null, p_lines: [{ item: item.id, qty: num(q) }] }), 'Arrêt ajouté');
  };
  const deliver = (s) => { const r = window.prompt('Nom du réceptionnaire (3 caractères min.)'); if (!r) return; run(sb.rpc('trp_stop_deliver', { p_stop: s.id, p_lines: null, p_receiver: r, p_note: null }), 'Livraison enregistrée'); };
  const failStop = (s) => {
    const r = window.prompt('Motif : ' + FAIL.map((f) => f[0]).join(' / ')); if (!r) return;
    const n = r === 'autre' ? window.prompt('Précision (5 caractères min.)') : null; run(sb.rpc('trp_stop_fail', { p_stop: s.id, p_reason: r, p_note: n }), 'Échec enregistré');
  };
  const stopRow = (tour) => (s) => el('tr', {}, el('td', { textContent: String(s.seq) }), el('td', { textContent: s.consignee }), el('td', { textContent: s.address }), el('td', { textContent: lineTxt(s.id) }),
    el('td', {}, tag(...SST[s.status])), el('td', { textContent: s.receiver || s.fail_reason || '' }),
    el('td', {}, tour.status === 'en_cours' && s.status === 'a_livrer' && canWrite && [el('button', { className: 'ghost sm', textContent: 'Livré', onclick: () => deliver(s) }), el('button', { className: 'ghost sm', textContent: 'Échec', onclick: () => failStop(s) })]));
  const tourCard = (tour) => {
    const ss = stops.data.filter((s) => s.tour_id === tour.id);
    const btn = (label, fn) => el('button', { className: 'ghost sm', textContent: label, onclick: fn });
    return section(`${tour.trip_number || 'Voyage'} · ${tour.warehouse_code} · ${TST[tour.status][0]} — ${tour.delivered_stops}/${tour.stops} livrés, ${tour.failed_stops} échecs${tour.late_stops > 0 ? ', ' + tour.late_stops + ' en retard' : ''}`,
      el('div', { className: 'inline wrap' },
        mgr && tour.status === 'preparee' && btn('Ajouter un arrêt', () => addStop(tour)),
        mgr && tour.status === 'preparee' && ss.length > 0 && btn('Charger (sortie de stock)', () => run(sb.rpc('trp_tour_load', { p_tour: tour.id }), 'Tournée chargée')),
        canWrite && tour.status === 'chargee' && btn('Départ', () => run(sb.rpc('trp_tour_depart', { p_tour: tour.id }), 'Tournée partie')),
        mgr && tour.status === 'en_cours' && tour.pending_stops === 0 && btn('Clôturer (retour du reliquat)', () => run(sb.rpc('trp_tour_close', { p_tour: tour.id }), 'Tournée clôturée')),
        mgr && ['preparee', 'chargee', 'en_cours'].includes(tour.status) && btn('Annuler', () => { const r = window.prompt('Motif (5 caractères min.)'); if (r) run(sb.rpc('trp_tour_cancel', { p_tour: tour.id, p_reason: r }), 'Tournée annulée'); }),
        tour.status === 'terminee' && el('span', { className: 'muted', textContent: `Prévu ${qty(tour.planned_qty)} = livré ${qty(tour.delivered_qty)} + retourné ${qty(tour.returned_qty)}` })),
      ss.length ? table(['#', 'Destinataire', 'Adresse', 'Marchandise', 'Statut', 'Réception / motif', ''], ss.map(stopRow(tour))) : empty('Aucun arrêt.', '📍'));
  };

  return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Entrepôts & distribution' }),
    el('p', { className: 'muted', textContent: 'Stock par entrepôt, tournées multi-arrêts, preuve de livraison et retour du reliquat. Chaque mouvement est tracé.' }))),
    el('div', { className: 'kpis' }, kpi('Entrepôts actifs', String(activeWh.length)), kpi('Articles en stock', qty(onHand)), kpi('Tournées ouvertes', String(open.length)),
      kpi('Taux de livraison', rate == null ? '—' : rate + ' %'), kpi('Échecs', String(fails), { tone: fails ? 'warn' : '' }), kpi('Retards', String(late), { tone: late ? 'warn' : '' })),
    open.length ? open.map(tourCard) : section('Tournées ouvertes', empty('Aucune tournée ouverte.', '🚚')),
    mgr && section('Nouvelle tournée', free.length && activeWh.length ? tourForm : empty('Aucun voyage libre ou entrepôt actif.', '🚚')),
    stockVisible && section('Stock', mgr && moveForm, stock.data.length ? table(['Entrepôt', 'Article', 'Désignation', 'Quantité', 'Unité'], stock.data.map((r) => el('tr', {}, el('td', { textContent: r.warehouse_code }), el('td', { textContent: r.ref }), el('td', { textContent: r.item_name }), el('td', { className: 'r', textContent: qty(r.qty) }), el('td', { textContent: r.unit })))) : empty('Aucun stock.', '📦')),
    section('Entrepôts', whForm, wh.data.length ? table(['Code', 'Nom', 'Type', 'Ville', 'Actif'], wh.data.map((x) => el('tr', {}, el('td', { textContent: x.code }), el('td', { textContent: x.name }), el('td', { textContent: x.kind }), el('td', { textContent: x.city || '' }), el('td', { textContent: x.active ? 'Oui' : 'Non' })))) : empty('Aucun entrepôt.', '🏭')),
    section('Articles', itemForm, items.data.length ? table(['Référence', 'Désignation', 'Unité'], items.data.map((i) => el('tr', {}, el('td', { textContent: i.ref }), el('td', { textContent: i.name }), el('td', { textContent: i.unit })))) : empty('Aucun article.', '📦')),
    stockVisible && section('Derniers mouvements', moves.data.length ? table(['Date', 'Entrepôt', 'Article', 'Nature', 'Quantité', 'Solde', 'Document'], moves.data.map((x) => el('tr', {}, el('td', { textContent: String(x.created_at).slice(0, 16).replace('T', ' ') }), el('td', { textContent: whName[x.warehouse_id] || '' }), el('td', { textContent: it[x.item_id]?.ref || '' }), el('td', { textContent: x.kind }), el('td', { className: 'r', textContent: qty(x.qty) }), el('td', { className: 'r', textContent: qty(x.qty_after) }), el('td', { textContent: x.doc_ref || '' })))) : empty('Aucun mouvement.', '🧾')),
    section('Historique des tournées', tours.data.length ? table(['Voyage', 'Entrepôt', 'Statut', 'Arrêts', 'Livrés', 'Échecs', 'Retards'], tours.data.map((x) => el('tr', {}, el('td', { textContent: x.trip_number || '' }), el('td', { textContent: x.warehouse_code }), el('td', {}, tag(...TST[x.status])), el('td', { className: 'r', textContent: String(x.stops) }), el('td', { className: 'r', textContent: String(x.delivered_stops) }), el('td', { className: 'r', textContent: String(x.failed_stops) }), el('td', { className: 'r', textContent: String(x.late_stops) })))) : empty('Aucune tournée.', '🚚')));
}
