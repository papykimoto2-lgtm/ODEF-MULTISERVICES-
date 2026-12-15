// Registre des modules. Ajouter un module = ajouter une entrée ici + une ligne SQL dans `modules`.
export const MODULES = [
  { code: 'btp', label: 'BTP & Construction', icon: '🏗️', desc: 'Villas, magasins, immeubles, gros œuvre, finition, rénovation.',
    features: ['Chantiers & phases', 'Devis & débours secs', 'Situations de travaux', 'Sous-traitants', 'Suivi matériaux & main-d\'œuvre'] },
  { code: 'immo', label: 'Immobilier', icon: '🏠', desc: 'Vente de villas et terrains, achat, location.',
    features: ['Biens & terrains', 'Clients & prospects', 'Ventes & échéanciers', 'Baux & loyers', 'Apporteurs'] },
  { code: 'transport', label: 'Transport & Logistique', icon: '🚛', desc: 'Livraison de matériaux sur chantier, Abidjan et environs, camion-benne.',
    features: ['Bons de livraison', 'Tournées & chauffeurs', 'Carburant & maintenance', 'Facturation au voyage'] },
  { code: 'engins', label: 'Location d\'engins', icon: '🚜', desc: 'Poclain, bulldozer, camion-benne.',
    features: ['Parc d\'engins', 'Contrats de location', 'Planning & disponibilité', 'Heures machine', 'Entretien'] },
  { code: 'materiaux', label: 'Matériaux de construction', icon: '🧱', desc: 'Tôles bac alu & bleu, fer 6–16 mm, ciment, sable, gravier, carreaux, bois.',
    features: ['Catalogue & prix', 'Stocks & dépôts', 'Ventes comptoir', 'Achats fournisseurs', 'Inventaire'] },
  { code: 'soudure', label: 'Soudure & Fabrication métallique', icon: '🔧', desc: 'Portails, grilles, charpentes métalliques, fabrication sur mesure.',
    features: ['Commandes sur mesure', 'Devis & plans', 'Ordres de fabrication', 'Consommation acier'] },
  { code: 'froid', label: 'Froid & Climatisation', icon: '❄️', desc: 'Installation, réparation et entretien de climatiseurs.',
    features: ['Interventions', 'Contrats d\'entretien', 'Équipements installés', 'Pièces & garanties'] }
];
export const byCode = (c) => MODULES.find((m) => m.code === c);
