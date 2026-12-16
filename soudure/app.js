import { boot } from '../js/shell/shell.js';

const view = async (m, ...a) => (await import(m)).render(...a);

boot({
  module: 'soudure', icon: '🔧', name: 'Soudure', title: 'ODEF Soudure — Commandes, atelier',
  nav: [['#/', '📊', 'Tableau de bord'], ['#/commandes', '📐', 'Commandes'], ['#/atelier', '🔧', 'Atelier'], ['#/finance', '💰', 'Finance']],
  route: (ctx, p) => {
    if (p[0] === 'commandes' || p[0] === 'atelier') return view('./views/gestion.js', ctx, { commandes: 'cmd', atelier: 'atl' }[p[0]]);
    if (p[0] === 'finance') return view('../js/finance/pole.js', ctx, 'soudure', p[1] || 'caisse', '#/finance', p[2]);
    return view('./views/dashboard.js', ctx);
  }
});
