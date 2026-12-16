import { boot } from '../js/shell/shell.js';

const view = async (m, ...a) => (await import(m)).render(...a);

boot({
  module: 'engins', icon: '🚜', name: 'Engins', title: 'ODEF Engins — Parc, contrats, planning',
  nav: [['#/', '📊', 'Tableau de bord'], ['#/parc', '🚜', 'Parc'], ['#/contrats', '📄', 'Contrats'], ['#/planning', '📅', 'Planning'], ['#/finance', '💰', 'Finance']],
  route: (ctx, p) => {
    if (p[0] === 'parc' || p[0] === 'contrats' || p[0] === 'planning') return view('./views/gestion.js', ctx, { parc: 'parc', contrats: 'ctr', planning: 'plan' }[p[0]]);
    if (p[0] === 'finance') return view('../js/finance/pole.js', ctx, 'engins', p[1] || 'caisse', '#/finance', p[2]);
    return view('./views/dashboard.js', ctx);
  }
});
