import { boot } from '../js/shell/shell.js';

const view = async (m, ...a) => (await import(m)).render(...a);

boot({
  module: 'froid', icon: '❄️', name: 'Froid', title: 'ODEF Froid — Interventions, équipements, contrats',
  nav: [['#/', '📊', 'Tableau de bord'], ['#/interventions', '🛠️', 'Interventions'], ['#/equipements', '❄️', 'Équipements'], ['#/contrats', '📄', 'Contrats'], ['#/finance', '💰', 'Finance']],
  route: (ctx, p) => {
    if (p[0] === 'interventions' || p[0] === 'equipements' || p[0] === 'contrats') return view('./views/gestion.js', ctx, { interventions: 'int', equipements: 'eq', contrats: 'ctr' }[p[0]]);
    if (p[0] === 'finance') return view('../js/finance/pole.js', ctx, 'froid', p[1] || 'caisse', '#/finance', p[2]);
    return view('./views/dashboard.js', ctx);
  }
});
