import { el } from '../../js/ui.js';
import { section, empty } from './common.js';

const DOMAINS = [
  { id: 'batiments', icon: '🏢', name: 'Bâtiments & génie civil', state: 'partiel', summary: 'Bâtiments résidentiels, tertiaires, industriels, réhabilitation, gros œuvre et second œuvre.', items: ['Construction neuve et réhabilitation', 'Fondations, structures et enveloppe', 'Lots architecturaux et techniques', 'Suivi d’exécution et réception'], href: '#/chantiers', action: 'Ouvrir les projets' },
  { id: 'routes', icon: '🛣️', name: 'Routes & voiries', state: 'a_developper', summary: 'Routes interurbaines, voiries urbaines, pistes rurales, chaussées et équipements routiers.', items: ['Tracé et géométrie routière', 'Profils en long et en travers', 'Structure de chaussée et couches', 'Cubatures, bordures et signalisation'] },
  { id: 'vrd', icon: '🚧', name: 'VRD & réseaux', state: 'a_developper', summary: 'Viabilisation et réseaux humides et secs pour lotissements, zones industrielles et projets urbains.', items: ['Voirie et plateformes', 'Eau potable et branchements', 'Eaux usées et eaux pluviales', 'Électricité, télécoms et éclairage public'] },
  { id: 'terrassements', icon: '🚜', name: 'Terrassements & aménagements', state: 'partiel', summary: 'Préparation des terrains, plateformes, déblais, remblais et aménagements de sites.', items: ['Modèle numérique de terrain', 'Déblais, remblais et foisonnement', 'Réglage et compactage', 'Aménagements de lotissements et zones d’activités'], href: '#/chantiers', action: 'Ouvrir les projets' },
  { id: 'ouvrages-art', icon: '🌉', name: 'Ouvrages d’art', state: 'a_developper', summary: 'Ponts, dalots, buses, passerelles, murs de soutènement et ouvrages de franchissement.', items: ['Fiches d’ouvrages et composants', 'Études et notes de calcul', 'Quantitatifs et nomenclatures', 'Contrôles et réception'] },
  { id: 'hydraulique', icon: '💧', name: 'Hydraulique & assainissement', state: 'a_developper', summary: 'Adduction d’eau, drainage, assainissement, pompage, stockage et traitement.', items: ['Réseaux et profils hydrauliques', 'Dimensionnement des conduites', 'Bassins, réservoirs et stations', 'Ouvrages de drainage et de protection'] },
  { id: 'energie', icon: '⚡', name: 'Énergie & infrastructures techniques', state: 'a_developper', summary: 'Réseaux électriques, postes, éclairage public, solaire et équipements techniques.', items: ['Réseaux BT / HTA', 'Postes et équipements', 'Éclairage public', 'Installations solaires et équipements'] },
  { id: 'amenagement', icon: '🏙️', name: 'Aménagement & urbanisme opérationnel', state: 'a_developper', summary: 'Lotissements, viabilisation, zones industrielles, espaces publics et équipements collectifs.', items: ['Découpage et phasage opérationnel', 'Voiries et réseaux du projet', 'Équipements et espaces publics', 'Bilan des surfaces et travaux'] }
];

const TRANSVERSE = [
  { id: 'topographie', icon: '🧭', name: 'Topographie & SIG', state: 'a_developper', summary: 'Coordonnées, levés, MNT, courbes de niveau, profils et données géographiques.', items: ['Import de levés et points topographiques', 'Systèmes de coordonnées et géoréférencement', 'MNT, courbes de niveau et profils', 'Exports DXF, GeoJSON et PDF'] },
  { id: 'etudes-prix', icon: '📐', name: 'Études de prix & économie', state: 'partiel', summary: 'DQE, BPU, DPGF, sous-détails de prix, déboursés et bibliothèque de coûts.', items: ['DQE / BPU / DPGF existants', 'Décomposition des prix unitaires', 'Rendements et coûts des ressources', 'Comparaison de variantes et actualisation'], href: '#/bibliotheque', action: 'Ouvrir la bibliothèque' },
  { id: 'execution', icon: '🦺', name: 'Exécution & contrôle technique', state: 'partiel', summary: 'Métrés, attachements, journal, contrôles, essais et conformité des travaux.', items: ['Métrés prévus et réalisés existants', 'Attachements et preuves', 'Essais matériaux, sols, béton et enrobés', 'Plans d’inspection et non-conformités'] },
  { id: 'qualite-hse', icon: '🛡️', name: 'Qualité, HSE & environnement', state: 'a_developper', summary: 'Prévention, sécurité, qualité, environnement et traçabilité des contrôles.', items: ['Plan qualité et plan HSE', 'Registre des risques et incidents', 'Permis de travail et EPI', 'Déchets, nuisances et actions correctives'] },
  { id: 'contrats', icon: '📑', name: 'Marchés, contrats & réclamations', state: 'partiel', summary: 'Marchés, situations, avenants, ordres de service, sous-traitance et réceptions.', items: ['Avenants et ordres de service existants', 'Situations et sous-traitants existants', 'Décomptes, pénalités et réclamations', 'Réception, réserves et DOE'] },
  { id: 'pilotage', icon: '📊', name: 'Planning & pilotage', state: 'partiel', summary: 'Phasage, échéances, avancement, alertes et suivi multi-projets.', items: ['Phases et planning existants', 'Dépendances et chemin critique à développer', 'Ressources et charge prévisionnelle', 'Tableaux de bord multi-projets'] },
  { id: 'ressources', icon: '🚚', name: 'Ressources, matériaux & engins', state: 'partiel', summary: 'Approvisionnements, stocks, transport, flotte, engins, équipes et sous-traitants.', items: ['Pôles Matériaux, Transport et Engins connectables', 'Besoins et approvisionnements chantier', 'Affectations et consommations', 'Coûts d’utilisation et disponibilité'] },
  { id: 'finance', icon: '💰', name: 'Contrôle de gestion & rentabilité', state: 'partiel', summary: 'Budget, engagements, dépenses, coûts à terminaison, marge et trésorerie chantier.', items: ['Budget et dépenses existants', 'Coût à terminaison', 'Écarts prévu / engagé / réalisé', 'Marge prévisionnelle et marge réelle'], href: '#/finance', action: 'Ouvrir la finance' },
  { id: 'doe-maintenance', icon: '🗃️', name: 'DOE, réception & maintenance', state: 'partiel', summary: 'Dossier des ouvrages exécutés, récolement, garanties et maintenance des infrastructures.', items: ['Documents et révisions existants', 'Plans de récolement et DOE', 'Garanties et réserves', 'Maintenance et interventions après livraison'] }
];

const status = (s) => s === 'a_developper' ? ['À construire', 'planned'] : ['Socle existant — extension nécessaire', 'partial'];

function card(m) {
  const [label, cls] = status(m.state);
  const content = el('div', { className: 'card-p domain-card' },
    el('div', { className: 'row-h' }, el('strong', { textContent: `${m.icon} ${m.name}` }), el('span', { className: 'badge b-' + cls, textContent: label })),
    el('p', { className: 'muted', textContent: m.summary }),
    el('ul', { className: 'domain-features' }, ...m.items.map((x) => el('li', { textContent: x }))),
    m.href ? el('a', { className: 'btnlink', href: m.href, textContent: m.action }) : el('a', { className: 'btnlink ghost', href: `#/domaines/${m.id}`, textContent: 'Voir le périmètre préparé' }));
  return content;
}

export async function render(ctx, selected = null) {
  if (selected) {
    const m = [...DOMAINS, ...TRANSVERSE].find((x) => x.id === selected);
    if (!m) return el('div', { className: 'page' }, empty('Ce domaine n’est pas référencé.', '🔎'), el('a', { className: 'back', href: '#/domaines', textContent: '← Tous les domaines BTP' }));
    return el('div', { className: 'page' },
      el('a', { className: 'back', href: '#/domaines', textContent: '← Tous les domaines BTP' }),
      el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: `${m.icon} ${m.name}` }), el('p', { className: 'muted', textContent: m.summary }))),
      el('div', { className: 'panel' },
        el('span', { className: 'badge b-planned', textContent: 'Module prépositionné — développement non démarré' }),
        el('h3', { textContent: 'Périmètre fonctionnel prévu' }),
        el('ul', {}, ...m.items.map((x) => el('li', { textContent: x }))),
        el('p', { className: 'muted', textContent: 'Cette fiche prépare la navigation et le périmètre. Elle ne simule aucun calcul et ne prétend pas que les fonctions sont déjà opérationnelles.' })),
      el('p', { className: 'muted', textContent: 'Les données, règles de calcul, contrôles métiers, habilitations et tests seront définis dans le lot de développement correspondant.' }));
  }

  const ready = [...DOMAINS, ...TRANSVERSE].filter((x) => x.state === 'partiel').length;
  const planned = [...DOMAINS, ...TRANSVERSE].length - ready;
  return el('div', { className: 'page' },
    el('header', { className: 'page-h' },
      el('div', {}, el('h1', { textContent: 'ODEF BTP ENGINEERING' }),
        el('p', { className: 'muted', textContent: 'Construction · Travaux publics · Infrastructures · Aménagement du territoire' })),
      el('a', { className: 'btnlink', href: '#/chantiers', textContent: 'Ouvrir les projets' })),
    el('div', { className: 'kpis' },
      el('div', { className: 'kpi' }, el('small', { textContent: 'Branches métier' }), el('b', { textContent: String(DOMAINS.length) })),
      el('div', { className: 'kpi' }, el('small', { textContent: 'Services transversaux' }), el('b', { textContent: String(TRANSVERSE.length) })),
      el('div', { className: 'kpi' }, el('small', { textContent: 'Socles existants à étendre' }), el('b', { textContent: String(ready) })),
      el('div', { className: 'kpi' }, el('small', { textContent: 'Modules à construire' }), el('b', { textContent: String(planned) }))),
    section('Les grands domaines du BTP', el('div', { className: 'cards domain-grid' }, ...DOMAINS.map(card))),
    section('Les moteurs transversaux', el('div', { className: 'cards domain-grid' }, ...TRANSVERSE.map(card))),
    section('Règles de construction', el('ul', {},
      el('li', { textContent: 'Un même projet peut réunir plusieurs domaines et disciplines : bâtiment + VRD + voirie + réseaux.' }),
      el('li', { textContent: 'Les modules existants sont conservés et étendus ; aucune reconstruction des chantiers, devis, DQE, marchés ou finances.' }),
      el('li', { textContent: 'Les modules à construire restent identifiés comme tels : aucun bouton ne déclenche une fonction fictive.' }),
      el('li', { textContent: 'Les calculs techniques afficheront hypothèses, unités, formules, sources et validation professionnelle.' }),
      el('li', { textContent: 'Les intégrations Matériaux, Transport, Engins, Comptabilité et ImmoSuite réutiliseront les services ODEF existants.' }))));
}
