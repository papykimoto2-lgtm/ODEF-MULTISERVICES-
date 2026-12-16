// Postes de devis déduits d'un plan : correspondance calque / bloc → poste, base de quantité, désignation.
// Aucun prix ici : les prix viennent de la bibliothèque d'ouvrages validée ou de la saisie (mémorisée par poste).

// basis : length (ml) · length_h (m² = longueur × hauteur) · length_h_half (idem, mur dessiné en double trait) · area (m²) · count (u)
export const POSTES = {
  mur: { label: 'Murs (maçonnerie)', unit: 'm²', basis: 'length_h', designation: 'Maçonnerie de murs' },
  mur_double: { label: 'Murs en double trait', unit: 'm²', basis: 'length_h_half', designation: 'Maçonnerie de murs' },
  cloison: { label: 'Cloisons', unit: 'm²', basis: 'length_h', designation: 'Cloisons' },
  fondation: { label: 'Fondations / semelles (ml)', unit: 'ml', basis: 'length', designation: 'Fondations filantes' },
  dalle: { label: 'Dalle / plancher (surface)', unit: 'm²', basis: 'area', designation: 'Dalle béton armé' },
  carrelage: { label: 'Carrelage / sol fini (surface)', unit: 'm²', basis: 'area', designation: 'Revêtement de sol' },
  toiture: { label: 'Toiture / couverture (surface)', unit: 'm²', basis: 'area', designation: 'Couverture' },
  terrassement: { label: 'Terrassement (surface)', unit: 'm²', basis: 'area', designation: 'Terrassement' },
  voirie: { label: 'Voirie / parking (surface)', unit: 'm²', basis: 'area', designation: 'Voirie' },
  reseau: { label: 'Réseaux enterrés (ml)', unit: 'ml', basis: 'length', designation: 'Réseau enterré' },
  linear: { label: 'Linéaire quelconque (ml)', unit: 'ml', basis: 'length', designation: 'Linéaire' },
  porte: { label: 'Portes (u)', unit: 'u', basis: 'count', designation: 'Porte posée' },
  fenetre: { label: 'Fenêtres (u)', unit: 'u', basis: 'count', designation: 'Fenêtre posée' },
  poteau: { label: 'Poteaux / points (u)', unit: 'u', basis: 'count', designation: 'Poteau' },
  equip_lavabo: { label: 'Lavabo (u)', unit: 'u', basis: 'count', designation: 'Lavabo posé' },
  equip_wc: { label: 'WC (u)', unit: 'u', basis: 'count', designation: 'WC complet posé' },
  equip_douche: { label: 'Douche (u)', unit: 'u', basis: 'count', designation: 'Douche complète' },
  equip_baignoire: { label: 'Baignoire (u)', unit: 'u', basis: 'count', designation: 'Baignoire posée' },
  equip_evier: { label: 'Évier (u)', unit: 'u', basis: 'count', designation: 'Évier posé' },
  equip_prise: { label: 'Prises de courant (u)', unit: 'u', basis: 'count', designation: 'Prise de courant 2P+T' },
  equip_luminaire: { label: 'Points lumineux (u)', unit: 'u', basis: 'count', designation: 'Point lumineux' },
  equip_tableau: { label: 'Tableaux électriques (u)', unit: 'u', basis: 'count', designation: 'Tableau électrique équipé' },
  equip_regard: { label: 'Regards / avaloirs (u)', unit: 'u', basis: 'count', designation: 'Regard de visite' },
  ignorer: { label: '— Ignorer —', unit: '', basis: 'none', designation: '' }
};

// Ordre = priorité (le premier motif qui correspond l'emporte). Les calques de cotation, axes, textes… sont ignorés.
const LAYER_MAP = [
  [/cot|dim|axe|hatch|hach|quadr|grid|rep[eè]re|defpoints|^0$|text|txt|l[eé]gende|cartouche|titre|annot/i, 'ignorer'],
  [/cloison|partition|placo|clo_|_clo/i, 'cloison'],
  [/fondation|semelle|longrine|soubassement/i, 'fondation'],
  [/mur|wall|porteur|voile|b[eé]ton|ma[cç]on/i, 'mur'],
  [/porte|door|\bdr\b|ouvrant/i, 'porte'],
  [/fen[eê]tre|fen\b|window|\bwd\b|baie|vitr/i, 'fenetre'],
  [/toit|couverture|charpente|roof/i, 'toiture'],
  [/dalle|plancher|slab|radier/i, 'dalle'],
  [/carrel|rev[eê]tement|sol\b|floor|pi[eè]ce|room|local|espace|surface|zone|shon/i, 'carrelage'],
  [/regard|avaloir|tampon/i, 'equip_regard'],
  [/poteau|pylone|py[oô]ne|candelabre|lampadaire/i, 'poteau'],
  [/canalisation|r[eé]seau|assain|\baep\b|eau|[eé]gout|\bhta\b|fibre|gaine|drainage/i, 'reseau'],
  [/voirie|road|chauss|parking|stationn/i, 'voirie'],
  [/terrassement|d[eé]blai|remblai|terrain|parcelle/i, 'terrassement']
];
export const layerPoste = (name) => { for (const [re, k] of LAYER_MAP) if (re.test(name || '')) return k; return 'ignorer'; };

const BLOCK_MAP = [
  [/lavabo|vasque|wash.?basin|hand.?basin/i, 'equip_lavabo'], [/(^|[^a-z])wc([^a-z]|$)|toilette|cuvette|water.?closet/i, 'equip_wc'],
  [/douche|shower|receveur/i, 'equip_douche'], [/baignoire|bath.?tub/i, 'equip_baignoire'], [/[eé]vier|kitchen.?sink/i, 'equip_evier'],
  [/prise|socket|outlet|2p\+t/i, 'equip_prise'], [/lumin|spot|dcl|plafonnier|applique/i, 'equip_luminaire'], [/tableau|tgbt|disjonct|coffret/i, 'equip_tableau'],
  [/regard|avaloir|tampon/i, 'equip_regard'], [/porte|door/i, 'porte'], [/fen[eê]tre|window/i, 'fenetre'], [/poteau|pylone|py[oô]ne|candelabre|lampadaire/i, 'poteau']
];
export const blockPoste = (name) => { for (const [re, k] of BLOCK_MAP) if (re.test(name || '')) return k; return 'ignorer'; };

// Un PDF n'a pas de calques : les tracés sont groupés par style (« Trait 0.5pt · r,g,b »). Suggestion : le trait le plus épais = murs, le suivant = cloisons.
export function pdfLayerPoste(name, all) {
  const m = /^(Trait|Remplissage)\s+([\d.]+)pt/.exec(name || ''); if (!m || m[1] === 'Remplissage') return 'ignorer';
  if ((all[name] || 0) > 100) return 'ignorer'; // hachures / trames
  const uniq = [...new Set(Object.keys(all).filter((k) => all[k] <= 100).map((k) => /^Trait\s+([\d.]+)pt/.exec(k)).filter(Boolean).map((x) => parseFloat(x[1])))].sort((a, b) => b - a);
  const rank = uniq.indexOf(parseFloat(m[2]));
  return rank === 0 ? 'mur_double' : rank === 1 ? 'cloison' : 'ignorer';
}

// stat : mesures d'un calque en unités du dessin ; f : facteur → mètres ; H : hauteur sous plafond (m) ; skip : nombre d'INSERT déjà comptés par bloc
export function quantity(poste, stat, f, H, skip = 0) {
  const P = POSTES[poste]; if (!P || P.basis === 'none') return 0;
  const len = stat.length * f, area = stat.area * f * f;
  const q = P.basis === 'length' ? len : P.basis === 'length_h' ? len * H : P.basis === 'length_h_half' ? (len / 2) * H : P.basis === 'area' ? area : Math.max(0, stat.nInsert + stat.circles - skip);
  return Math.round(q * 1000) / 1000;
}
