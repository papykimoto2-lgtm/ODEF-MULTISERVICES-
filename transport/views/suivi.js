import { el, num, field, select, toast } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const EV = [['depart', 'Départ'], ['arrivee_etape', 'Arrivée à une étape'], ['depart_etape', 'Départ d\'une étape'], ['arrivee', 'Arrivée à destination'], ['pause', 'Pause'], ['reprise', 'Reprise'],
  ['retard', 'Retard'], ['incident', 'Incident'], ['incident_resolu', 'Incident résolu'], ['livraison', 'Livraison (preuve)'], ['note', 'Note'], ['geofence_entree', 'Entrée en zone'], ['geofence_sortie', 'Sortie de zone']];
const DECL = EV.filter((e) => !e[0].startsWith('geofence') && e[0] !== 'livraison');
const ZK = [['client', 'Client'], ['entrepot', 'Entrepôt'], ['depot', 'Dépôt'], ['chantier', 'Chantier'], ['zone', 'Zone']];
const ST = { planifie: 'Planifié', en_cours: 'En route', livre: 'Livré' };
const label = (l, v) => (l.find((x) => x[0] === v) || [, v])[1];
const dt = (v) => (v ? new Date(v).toLocaleString('fr-FR', { dateStyle: 'short', timeStyle: 'short' }) : '—');
const NS = 'http://www.w3.org/2000/svg';
const sv = (t, a = {}, ...k) => { const n = document.createElementNS(NS, t); for (const [x, y] of Object.entries(a)) n.setAttribute(x, y); n.append(...k.filter(Boolean)); return n; };
const inp = (o) => el('input', o);
const flags = (x) => [x.alert_no_signal && ['Sans signal', 'bad'], x.alert_late_start && ['Départ en retard', 'warn'], x.alert_overdue && ['Mission trop longue', 'warn'], x.open_incidents > 0 && ['Incident ouvert', 'bad']].filter(Boolean)
  .map(([t, c]) => el('span', { className: 'badge b-' + c, textContent: t }));

// Tracé SVG sans fond de carte (CSP stricte, aucun appel externe) : positions normalisées + zones
function track(pos, zones) {
  const W = 560, H = 260, P = 24;
  const pts = pos.map((p) => [num(p.lng), num(p.lat), p]);
  const all = [...pts, ...zones.map((z) => [num(z.lng), num(z.lat)])];
  if (!all.length) return empty('Aucune position reçue.', '📍');
  const xs = all.map((a) => a[0]), ys = all.map((a) => a[1]);
  const x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys), sx = (W - 2 * P) / Math.max(1e-5, x1 - x0), sy = (H - 2 * P) / Math.max(1e-5, y1 - y0), s = Math.min(sx, sy);
  const X = (lng) => P + (lng - x0) * s, Y = (lat) => H - P - (lat - y0) * s;
  const m = 111320; // mètres par degré de latitude
  const svg = sv('svg', { viewBox: `0 0 ${W} ${H}`, class: 'track', role: 'img', 'aria-label': 'Tracé de la mission' });
  zones.forEach((z) => svg.append(sv('circle', { cx: X(num(z.lng)), cy: Y(num(z.lat)), r: Math.max(6, (z.radius_m / m) * s), class: 'zone' }), sv('text', { x: X(num(z.lng)) + 8, y: Y(num(z.lat)) - 8, class: 'lbl' }, document.createTextNode(z.name))));
  if (pts.length > 1) svg.append(sv('polyline', { points: pts.map((a) => `${X(a[0])},${Y(a[1])}`).join(' '), class: 'path' }));
  pts.forEach((a, i) => svg.append(sv('circle', { cx: X(a[0]), cy: Y(a[1]), r: i === pts.length - 1 ? 6 : 3, class: a[2].verified ? 'pt ok' : 'pt manual', ...(i === pts.length - 1 ? { id: 'last-pos' } : {}) })));
  return el('div', {}, svg, el('p', { className: 'muted', textContent: 'Plein : boîtier de confiance · creux : position de l’appareil ou déclaration (non vérifiée). Tracé schématique (sans fond de carte).' }));
}

export async function render(ctx, id) {
  const { sb, canWrite, level, fail } = ctx;
  const run = async (p, ok) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), ctx.reload()); };
  if (!id) {
    const [f, z, veh] = await Promise.all([sb.from('trp_trip_follow').select('*').order('trip_date', { ascending: false }).limit(300), sb.from('trp_geofences').select('*').order('name'), sb.from('trp_vehicles').select('id,status').eq('active', true)]);
    if (f.error || z.error || veh.error) throw f.error || z.error || veh.error;
    const by = (s) => f.data.filter((x) => x.status === s), alerts = f.data.filter((x) => flags(x).length);
    const zn = { name: inp({ maxLength: 80, placeholder: 'Nom de la zone', ariaLabel: 'Nom' }), kind: select(ZK, 'client'), lat: inp({ type: 'number', step: '0.000001', min: -90, max: 90, placeholder: 'Latitude', ariaLabel: 'Latitude' }),
      lng: inp({ type: 'number', step: '0.000001', min: -180, max: 180, placeholder: 'Longitude', ariaLabel: 'Longitude' }), r: inp({ type: 'number', min: 20, max: 50000, value: 200, ariaLabel: 'Rayon en mètres' }) };
    const zoneForm = canWrite && level >= 2 && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_geofence_save', { p_id: null, p_name: zn.name.value, p_kind: zn.kind.value, p_lat: num(zn.lat.value), p_lng: num(zn.lng.value), p_radius: num(zn.r.value) }), 'Zone enregistrée'); } },
      zn.name, zn.kind, zn.lat, zn.lng, zn.r, el('button', { type: 'submit', textContent: 'Ajouter la zone' }));
    const board = (title, rows) => section(`${title} (${rows.length})`, rows.length ? table(['N°', 'Trajet', 'Véhicule', 'Chauffeur', 'Dernier signal', 'Alertes'], rows.map((x) => el('tr', {}, el('td', {}, el('a', { href: '#/suivi/' + x.id, textContent: x.number || '—' })),
      el('td', { textContent: `${x.origin} → ${x.destination}` }), el('td', { textContent: x.plate }), el('td', { textContent: x.driver_name || '—' }),
      el('td', { textContent: x.last_pos_at ? `${dt(x.last_pos_at)}${x.last_pos_verified ? '' : ' (non vérifié)'}` : 'Aucun' }), el('td', {}, flags(x))))) : empty('Aucun voyage.', '🚚'));
    return el('div', { className: 'page' }, el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Suivi des missions' }), el('p', { className: 'muted', textContent: 'Positions, étapes, retards et incidents. Les positions déclarées à la main sont distinguées du GPS vérifié.' }))),
      el('div', { className: 'kpis' }, kpi('En route', String(by('en_cours').length)), kpi('Planifiés', String(by('planifie').length)), kpi('Livrés (48 h)', String(by('livre').length)),
        kpi('Alertes', String(alerts.length), { tone: alerts.length ? 'bad' : '' }), kpi('Véhicules disponibles', String(veh.data.filter((v) => v.status === 'disponible').length)), kpi('En mission', String(veh.data.filter((v) => v.status === 'en_mission').length)),
        kpi('Immobilisés', String(veh.data.filter((v) => ['maintenance', 'immobilise'].includes(v.status)).length))),
      board('En route', by('en_cours')), board('Planifiés', by('planifie')), board('Livrés récemment', by('livre')),
      section('Zones (géofencing)', zoneForm, z.data.length ? table(['Zone', 'Type', 'Centre', 'Rayon', 'Actif'], z.data.map((g) => el('tr', {}, el('td', { textContent: g.name }), el('td', { textContent: label(ZK, g.kind) }), el('td', { textContent: `${g.lat}, ${g.lng}` }), el('td', { textContent: g.radius_m + ' m' }), el('td', { textContent: g.active ? 'Oui' : 'Non' })))) : empty('Aucune zone définie.', '📍')));
  }
  const [t, ev, ps, zs] = await Promise.all([sb.from('trp_trip_follow').select('*').eq('id', id).maybeSingle(), sb.from('trp_trip_events').select('*').eq('trip_id', id).order('at').order('recorded_at'),
    sb.from('trp_positions').select('at,lat,lng,verified,source,speed_kmh').eq('trip_id', id).order('at').limit(2000), sb.from('trp_geofences').select('name,lat,lng,radius_m').eq('active', true)]);
  if (t.error || ev.error || ps.error || zs.error) throw t.error || ev.error || ps.error || zs.error;
  if (!t.data) return empty('Voyage introuvable ou clos depuis plus de 48 h.', '🔎');
  const x = t.data, live = x.status === 'en_cours', act = canWrite && (live || x.status === 'livre');
  const kind = select(DECL, 'note'), note = inp({ maxLength: 500, placeholder: 'Précision (obligatoire pour retard et incident)', ariaLabel: 'Précision' });
  const decl = act && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_trip_event_add', { p_trip: id, p_kind: kind.value, p_note: note.value }), 'Événement enregistré (déclaration manuelle)'); } }, kind, note, el('button', { type: 'submit', textContent: 'Déclarer' }));
  const rec = inp({ maxLength: 120, placeholder: 'Nom du réceptionnaire', ariaLabel: 'Réceptionnaire' }), rnote = inp({ maxLength: 500, placeholder: 'Observations (état, réserves)', ariaLabel: 'Observations' });
  const pod = act && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_trip_event_add', { p_trip: id, p_kind: 'livraison', p_receiver: rec.value, p_note: rnote.value }), 'Preuve de livraison enregistrée'); } }, rec, rnote, el('button', { type: 'submit', textContent: 'Enregistrer la livraison' }));
  const sendPos = canWrite && live && el('button', { textContent: '📍 Envoyer ma position', onclick: () => {
    if (!navigator.geolocation) return fail({ message: 'Géolocalisation indisponible : utiliser la déclaration manuelle.' });
    navigator.geolocation.getCurrentPosition((p) => run(sb.rpc('trp_position_report', { p_trip: id, p_lat: p.coords.latitude, p_lng: p.coords.longitude, p_at: new Date(p.timestamp).toISOString(), p_source: 'navigateur', p_accuracy: p.coords.accuracy,
      p_speed: p.coords.speed == null ? null : Math.round(p.coords.speed * 3.6 * 10) / 10, p_heading: p.coords.heading == null || Number.isNaN(p.coords.heading) ? null : Math.round(p.coords.heading) % 360 }), (ok) => (ok ? 'Position enregistrée' : 'Position déjà reçue')),
      (er) => fail({ message: 'Position refusée par l\'appareil : ' + er.message }), { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 }); } });
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('a', { className: 'back', href: '#/suivi', textContent: '← Suivi' }), el('h1', { textContent: `${x.number || 'Voyage'} · ${x.origin} → ${x.destination}` }),
      el('p', { className: 'muted', textContent: `${ST[x.status] || x.status} · ${x.plate} · ${x.driver_name || 'sans chauffeur'}` }), el('p', {}, flags(x)))),
    el('div', { className: 'kpis compact' }, kpi('Dernier signal', x.last_pos_at ? dt(x.last_pos_at) : 'Aucun', { sub: x.last_pos_at ? (x.last_pos_verified ? 'boîtier vérifié' : 'non vérifié (appareil ou déclaré)') : '' }),
      kpi('Minutes depuis signal', x.minutes_since_signal == null ? '—' : String(x.minutes_since_signal)), kpi('Positions', String(ps.data.length)), kpi('Incidents ouverts', String(x.open_incidents), { tone: x.open_incidents > 0 ? 'bad' : '' })),
    section('Tracé', track(ps.data, zs.data), sendPos),
    section('Déclarer', decl || el('p', { className: 'muted', textContent: 'Voyage non en cours ou droits insuffisants.' }), pod),
    section('Journal de mission', ev.data.length ? table(['Heure', 'Événement', 'Source', 'Détail'], ev.data.map((e) => el('tr', {}, el('td', { textContent: dt(e.at) }), el('td', { textContent: label(EV, e.kind) }),
      el('td', { textContent: e.source === 'systeme' ? 'Système' : e.verified ? 'Boîtier (vérifié)' : e.source === 'navigateur' ? 'Appareil (non vérifié)' : 'Déclaré' }), el('td', { textContent: [e.note, e.receiver && 'Réceptionnaire : ' + e.receiver].filter(Boolean).join(' · ') })))) : empty('Aucun événement.', '🕑')));
}
