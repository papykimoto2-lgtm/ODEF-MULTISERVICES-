import { boot } from '../js/shell/shell.js';

const view = async (m, ...a) => (await import(m)).render(...a);

boot({
  module: 'transport', icon: '🚛', name: 'Transport', title: 'ODEF Transport — Voyages, véhicules, chauffeurs',
  nav: [['#/', '📊', 'Tableau de bord'], ['#/commandes', '📦', 'Commandes'], ['#/voyages', '🚚', 'Voyages'], ['#/suivi', '📍', 'Suivi'], ['#/depenses', '⛽', 'Dépenses'], ['#/maintenance', '🔧', 'Maintenance'], ['#/transit', '🛂', 'Transit'], ['#/tarifs', '💲', 'Tarifs & contrats'], ['#/conformite', '🛡️', 'Conformité'], ['#/facturation', '🧾', 'Facturation'], ['#/chauffeur', '📲', 'Ma tournée'], ['#/entrepots', '🏭', 'Entrepôts & tournées'], ['#/missions', '📄', 'Missions & documents'], ['#/flotte', '🚛', 'Flotte'], ['#/conducteurs', '🧑‍✈️', 'Conducteurs'], ['#/finance', '💰', 'Finance']],
  route: (ctx, p) => {
    if (p[0] === 'voyages' || p[0] === 'vehicules' || p[0] === 'chauffeurs') return view('./views/gestion.js', ctx, { voyages: 'trips', vehicules: 'veh', chauffeurs: 'drv' }[p[0]]);
    if (p[0] === 'commandes') return view('./views/commandes.js', ctx, p[1] || null);
    if (p[0] === 'flotte') return view('./views/flotte.js', ctx, p[1] || null);
    if (p[0] === 'conducteurs') return view('./views/conducteurs.js', ctx, p[1] || null);
    if (p[0] === 'transit') return view('./views/transit.js', ctx, p[1] || null);
    if (p[0] === 'tarifs') return view('./views/tarifs.js', ctx, p[1] || null);
    if (p[0] === 'conformite') return view('./views/conformite.js', ctx);
    if (p[0] === 'facturation') return view('./views/facturation.js', ctx);
    if (p[0] === 'maintenance') return view('./views/maintenance.js', ctx);
    if (p[0] === 'chauffeur') return view('./views/chauffeur.js', ctx);
    if (p[0] === 'entrepots') return view('./views/entrepots.js', ctx);
    if (p[0] === 'depenses') return view('./views/depenses.js', ctx);
    if (p[0] === 'suivi') return view('./views/suivi.js', ctx, p[1] || null);
    if (p[0] === 'missions') return view('./views/missions.js', ctx, p[1] || null);
    if (p[0] === 'finance') return view('../js/finance/pole.js', ctx, 'transport', p[1] || 'caisse', '#/finance', p[2]);
    return view('./views/dashboard.js', ctx);
  }
});
