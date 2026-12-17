import { boot } from '../js/shell/shell.js';

const view = async (m, ...a) => (await import(m)).render(...a);

boot({
  module: 'btp', icon: '🏗️', name: 'BTP', title: 'ODEF BTP — Chantiers & Devis',
  nav: [['#/', '📊', 'Tableau de bord'], ['#/domaines', '🧭', 'Domaines BTP'], ['#/chantiers', '🏗️', 'Projets'], ['#/devis', '📝', 'Devis'], ['#/bibliotheque', '📚', 'Bibliothèque'], ['#/finance', '💰', 'Finance']],
  route: (ctx, p) => {
    if (p[0] === 'domaines') return view('./views/domaines.js', ctx, p[1] || null);
    if (p[0] === 'chantier' && p[1]) return view('./views/chantier.js', ctx, p[1], p[2] || 'synth');
    if (p[0] === 'chantiers' || p[0] === 'chantier') return view('./views/chantiers.js', ctx);
    if (p[0] === 'bibliotheque') return view('./views/bibliotheque.js', ctx, p[1] || null);
    if (p[0] === 'devis') return view('./views/devis.js', ctx, p[1] || null);
    if (p[0] === 'finance') return view('../js/finance/pole.js', ctx, 'btp', p[1] || 'caisse', '#/finance', p[2]);
    return view('./views/dashboard.js', ctx);
  }
});
