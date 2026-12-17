import { el, num, field, select, toast } from '../../js/ui.js';
import { kpi, section, empty } from '../../btp/views/common.js';
import { createQueue, idbStore, snapshots, overlay } from '../../js/offline.js';
import { photoProof, signaturePad } from '../../js/capture.js';

const FAIL = [['absent', 'Destinataire absent'], ['adresse_introuvable', 'Adresse introuvable'], ['refus', 'Livraison refusée'], ['acces_impossible', 'Accès impossible'], ['autre', 'Autre (préciser)']];
const SST = { a_livrer: ['À livrer', 'warn'], livre: ['Livré', 'ok'], echec: ['Échec', 'bad'] };
const qty = (v) => Number(v).toLocaleString('fr-FR', { maximumFractionDigits: 3 });
const tag = (t, tone) => el('span', { className: 'badge b-' + tone, textContent: t });
const inp = (o) => el('input', o);

let tracker = null;   // suivi automatique de position (un seul par page ouverte)

export async function render(ctx) {
  const { sb, fail } = ctx;
  const q = createQueue(idbStore('odef-offline', 'ops'));
  const snap = snapshots(idbStore('odef-offline', 'kv'));
  const key = 'chauffeur:' + ctx.uid;
  const send = async (ops) => { const { data, error } = await sb.rpc('trp_sync_apply', { p_ops: ops, p_device: (navigator.userAgent || '').slice(0, 80) }); if (error) throw error; return data; };
  const reload = () => ctx.reload();
  const sync = async (quiet) => {
    if (!navigator.onLine) return quiet || toast('Hors ligne : les opérations restent en attente.');
    const r = await q.flush(send);
    if (!quiet || r.applied || r.rejected) toast(r.failed ? 'Synchronisation interrompue : ' + r.error : `Synchronisé : ${r.applied} appliquée(s)${r.duplicates ? ', ' + r.duplicates + ' déjà reçue(s)' : ''}${r.rejected ? ', ' + r.rejected + ' rejetée(s)' : ''}`, !!r.failed);
    reload();
  };
  const add = async (op, ok) => { await q.enqueue(op); toast(ok + (navigator.onLine ? '' : ' (en attente de réseau)')); if (navigator.onLine) await sync(true); else reload(); };

  // Données : réseau si possible, sinon dernier état connu
  let model, stale = null, items = {};
  try {
    if (!navigator.onLine) throw new Error('hors ligne');
    const [tours, stops, lines, its, trips] = await Promise.all([
      sb.from('trp_tour_summary').select('id,trip_id,trip_number,warehouse_code,status,pending_stops,delivered_stops,failed_stops,stops').in('status', ['chargee', 'en_cours']),
      sb.from('trp_stops').select('id,tour_id,trip_id,seq,consignee,address,window_from,window_to,status,receiver,fail_reason').order('seq').limit(1000),
      sb.from('trp_stop_lines').select('stop_id,item_id,qty_planned,qty_delivered').limit(3000),
      sb.from('trp_wh_items').select('id,ref,name,unit').limit(1000),
      sb.from('trp_trips').select('id,destination,status').in('status', ['en_cours']).limit(200)]);
    for (const r of [tours, stops, lines, its, trips]) if (r.error) throw r.error;
    const ids = new Set(tours.data.map((t) => t.id));
    model = { tours: tours.data, stops: stops.data.filter((s) => ids.has(s.tour_id)), lines: lines.data, items: its.data, trips: trips.data };
    await snap.save(key, model);
  } catch (e) {
    const s = await snap.load(key);
    if (!s) throw new Error(navigator.onLine ? e.message : 'Hors ligne et aucune donnée enregistrée : ouvrez cette page une fois avec du réseau.');
    model = s.data; stale = s.at;
  }
  for (const i of model.items) items[i.id] = i;
  const pendingOps = await q.pending(); const rejected = await q.rejected();
  const view = overlay(model, pendingOps);
  const linesOf = (sid) => model.lines.filter((l) => l.stop_id === sid);
  const lineTxt = (sid) => linesOf(sid).map((l) => `${qty(l.qty_planned)} × ${items[l.item_id]?.ref || '?'}`).join(', ');
  const openTrip = (tourId) => model.tours.find((t) => t.id === tourId)?.trip_id;

  // Géolocalisation : une position, ou suivi toutes les 60 s tant que la page est ouverte
  const getPos = () => new Promise((res, rej) => navigator.geolocation ? navigator.geolocation.getCurrentPosition(res, rej, { enableHighAccuracy: true, timeout: 15000, maximumAge: 30000 }) : rej(new Error('Géolocalisation indisponible')));
  const sendPos = async (trip) => { try { const p = await getPos(); await q.enqueue({ kind: 'position', trip, lat: p.coords.latitude, lng: p.coords.longitude, accuracy: p.coords.accuracy, speed: p.coords.speed != null ? p.coords.speed * 3.6 : null, heading: p.coords.heading != null && !Number.isNaN(p.coords.heading) ? Math.round(p.coords.heading) : null }); if (navigator.onLine) await q.flush(send); } catch { /* position facultative */ } };
  const activeTrips = [...new Set(view.tours.filter((t) => t.status === 'en_cours' && !t.local).map((t) => t.trip_id))];
  if (tracker) { clearInterval(tracker.id); tracker = null; }
  const track = el('label', { className: 'muted' }, el('input', { type: 'checkbox', onchange: (e) => { if (tracker) { clearInterval(tracker.id); tracker = null; } if (e.target.checked) { activeTrips.forEach(sendPos); tracker = { id: setInterval(() => { if (!location.hash.startsWith('#/chauffeur')) { clearInterval(tracker.id); tracker = null; return; } activeTrips.forEach(sendPos); }, 60000) }; } } }), ' Suivi automatique (60 s)');

  // Formulaire de livraison
  const deliverForm = (s) => {
    const receiver = inp({ maxLength: 120, required: true, placeholder: 'Nom du réceptionnaire', ariaLabel: 'Réceptionnaire' });
    const note = inp({ maxLength: 300, placeholder: 'Remarque (facultatif)', ariaLabel: 'Remarque' });
    const qtys = linesOf(s.id).map((l) => [l, inp({ type: 'number', min: 0, max: l.qty_planned, step: 'any', value: l.qty_planned, ariaLabel: 'Quantité livrée ' + (items[l.item_id]?.ref || '') })]);
    const pad = signaturePad(); const photo = inp({ type: 'file', accept: 'image/*', capture: 'environment', ariaLabel: 'Photo' });
    const form = el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      try {
        if (pad.isEmpty() && !photo.files[0]) return toast('Ajoutez une signature ou une photo comme preuve.', true);
        const proofs = [];
        if (!pad.isEmpty()) proofs.push(await pad.proof());
        if (photo.files[0]) proofs.push(await photoProof(photo.files[0]));
        for (const p of proofs) await q.enqueue({ kind: 'proof', stop: s.id, ...p });
        await q.enqueue({ kind: 'deliver', stop: s.id, receiver: receiver.value, note: note.value || null, lines: qtys.map(([l, i]) => ({ item: l.item_id, qty: num(i.value) })) });
        toast('Livraison enregistrée' + (navigator.onLine ? '' : ' (en attente de réseau)'));
        if (navigator.onLine) await sync(true); else reload();
      } catch (err) { fail(err); }
    } },
      el('div', { className: 'grid3' }, field('Réceptionnaire', receiver), field('Remarque', note)),
      el('div', { className: 'grid3' }, ...qtys.map(([l, i]) => field(`${items[l.item_id]?.ref || ''} (prévu ${qty(l.qty_planned)})`, i))),
      field('Signature du réceptionnaire', pad.canvas), el('button', { type: 'button', className: 'ghost sm', textContent: 'Effacer la signature', onclick: () => pad.clear() }),
      field('Photo du bordereau ou de la marchandise', photo),
      el('button', { type: 'submit', textContent: 'Confirmer la livraison' }));
    return form;
  };
  const failForm = (s) => {
    const reason = select(FAIL, 'absent'); const note = inp({ maxLength: 300, placeholder: 'Précision (obligatoire si « Autre »)', ariaLabel: 'Précision' });
    return el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); add({ kind: 'fail', stop: s.id, reason: reason.value, note: note.value || null }, 'Échec enregistré'); } }, reason, note, el('button', { type: 'submit', className: 'danger sm', textContent: 'Déclarer l’échec' }));
  };

  const stopCard = (tour) => (s) => {
    const open = view.tours.find((t) => t.id === s.tour_id)?.status === 'en_cours' && s.status === 'a_livrer';
    const panel = el('div', { hidden: true });
    return el('div', { className: 'card stopcard' },
      el('div', { className: 'inline wrap' }, el('b', { textContent: `${s.seq}. ${s.consignee}` }), tag(...SST[s.status]), s.local && tag('en attente de réseau', 'warn'), s.window_from && el('span', { className: 'muted', textContent: `${String(s.window_from).slice(0, 5)}–${String(s.window_to || '').slice(0, 5)}` })),
      el('p', { className: 'muted', textContent: `${s.address} · ${lineTxt(s.id)}` }),
      s.address && el('a', { className: 'ghost sm btnlink', href: 'https://www.google.com/maps/search/?api=1&query=' + encodeURIComponent(s.address), target: '_blank', rel: 'noopener noreferrer', textContent: 'Itinéraire' }),
      s.receiver && el('p', { textContent: 'Reçu par ' + s.receiver }), s.fail_reason && el('p', { textContent: 'Motif : ' + s.fail_reason }),
      open && el('div', { className: 'inline wrap' }, el('button', { className: 'sm', textContent: 'Livré', onclick: () => { panel.replaceChildren(deliverForm(s)); panel.hidden = false; } }), el('button', { className: 'ghost sm', textContent: 'Échec', onclick: () => { panel.replaceChildren(failForm(s)); panel.hidden = false; } })), panel);
  };

  const tourCards = view.tours.map((t) => section(`${t.trip_number || 'Voyage'} · ${t.warehouse_code}`,
    el('div', { className: 'inline wrap' }, tag(t.status === 'chargee' ? 'Chargée' : 'En cours', 'warn'), t.local && tag('départ en attente de réseau', 'warn'),
      t.status === 'chargee' && el('button', { textContent: 'Démarrer la tournée', onclick: () => add({ kind: 'depart', tour: t.id }, 'Départ enregistré') }),
      t.status === 'en_cours' && !t.local && el('button', { className: 'ghost sm', textContent: 'Envoyer ma position', onclick: async () => { await sendPos(t.trip_id); toast('Position enregistrée'); reload(); } })),
    ...view.stops.filter((s) => s.tour_id === t.id).map(stopCard(t))));

  const rejList = rejected.length && section(`Opérations rejetées (${rejected.length})`, el('p', { className: 'muted', textContent: 'Rejetées par le serveur (déjà traitée, droit, état de la tournée). À vérifier avec le dispatch, puis écarter.' }),
    ...rejected.map((o) => el('div', { className: 'inline wrap' }, el('span', { textContent: `${o.kind} · ${new Date(o.client_at).toLocaleString('fr-FR')} · ${o.error}` }), el('button', { className: 'ghost sm', textContent: 'Écarter', onclick: async () => { await q.dismiss(o.op_id); reload(); } }))));

  if (!window.__odefSync) { window.__odefSync = true; window.addEventListener('online', () => { if (location.hash.startsWith('#/chauffeur')) sync(true); }); }
  const done = view.stops.filter((s) => s.status !== 'a_livrer').length;
  return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Ma tournée' }),
    el('p', { className: 'muted', textContent: stale ? `Hors ligne — données du ${new Date(stale).toLocaleString('fr-FR')}. Vos actions sont mises en attente et envoyées au retour du réseau.` : 'Vos actions fonctionnent sans réseau et se synchronisent automatiquement.' }))),
    el('div', { className: 'kpis' }, kpi('Réseau', navigator.onLine ? 'En ligne' : 'Hors ligne', { tone: navigator.onLine ? '' : 'warn' }), kpi('En attente', String(pendingOps.length), { tone: pendingOps.length ? 'warn' : '' }),
      kpi('Rejetées', String(rejected.length), { tone: rejected.length ? 'bad' : '' }), kpi('Arrêts traités', `${done}/${view.stops.length}`)),
    el('div', { className: 'inline wrap' }, el('button', { textContent: 'Synchroniser maintenant', onclick: () => sync(false) }), activeTrips.length ? track : null),
    rejList, tourCards.length ? tourCards : section('Tournées', empty('Aucune tournée chargée ou en cours.', '🚚')));
}
