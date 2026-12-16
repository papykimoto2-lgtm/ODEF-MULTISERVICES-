import { boot } from '../js/shell/shell.js';

const view = async (m, ...a) => (await import(m)).render(...a);

boot({
  module: 'materiaux', icon: '🧱', name: 'Matériaux', title: 'ODEF Matériaux — Stock, achats, ventes',
  nav: [['#/', '📊', 'Tableau de bord'], ['#/stock', '📦', 'Stock'], ['#/achats', '🛒', 'Achats'], ['#/ventes', '🧾', 'Ventes'], ['#/finance', '💰', 'Finance']],
  route: (ctx, p) => {
    if (p[0] === 'stock' || p[0] === 'achats' || p[0] === 'ventes') return view('./views/gestion.js', ctx, { stock: 'stock', achats: 'orders', ventes: 'sales' }[p[0]]);
    if (p[0] === 'finance') return view('../js/finance/pole.js', ctx, 'materiaux', p[1] || 'caisse', '#/finance', p[2]);
    return view('./views/dashboard.js', ctx);
  }
});
