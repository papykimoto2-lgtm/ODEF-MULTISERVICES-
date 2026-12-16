# Devis BTP depuis un plan (J23)

Devis → « 📐 Depuis un plan ». Formats : DXF (texte), DWG, PDF vectoriel. Lecture 100 % navigateur, aucun envoi serveur.

| Étape | Détail |
|---|---|
| Unité | DXF/DWG : `$INSUNITS` ou déduite de l'emprise (à vérifier). PDF : échelle 1/N saisie. |
| Métré | Par calque : longueur, surface, nombre. Blocs (portes, équipements) comptés puis exclus du calque. |
| Postes | Mur (L×H), mur double trait (L÷2×H), cloison, dalle, carrelage, toiture, fondation, réseaux, équipements… |
| Prix | Aucun prix par défaut : ouvrage validé de la bibliothèque (déboursé sec) ou saisie, mémorisée par poste. |
| Sortie | Lignes ajoutées au devis + note de traçabilité (fichier, unité/échelle, hauteur). |

## Limites
- DXF binaire refusé. HATCH DWG non converti. PDF scanné (raster) non lisible.
- Métré indicatif : contrôle humain obligatoire.

## Licence
`vendor/libredwg-web.js` = **GPL-3.0** (chargé à la demande, import DWG seul). Retrait : supprimer ce fichier et `btp/plans/dwg.js`.
`vendor/pdfjs/` = Apache-2.0. CSP `btp/index.html` : `'wasm-unsafe-eval'` + `worker-src 'self'`.
