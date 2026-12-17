# ODEF TRANSLOG — Feuille de route métier (J35+)

Principe : aucune valeur réglementaire codée en dur. Limites, durées, taux = paramètres du tenant avec **source obligatoire**, à valider par l'exploitant / expert.

| Lot | Thème | Contenu |
|---|---|---|
| J35 | Conformité routière & incidents | PTAC / charge par essieux, pesées (ticket, pont-bascule), blocage départ en surcharge, dérogation tracée, incidents (accident, panne, vol, infraction, litige) |
| J36 | Tarification contractuelle | Contrats clients, grilles (axe × tonnage / km / tonne-km), indexation gasoil, devis automatique, minimum de perception |
| J37 | Transit & international | Dossiers de transit, documents douane (manifeste, déclaration, TRIE/ISRT à paramétrer), frais frontière, délais, rapprochement |
| J38 | Marchandises sensibles | Matières dangereuses, produits froids (lien pôle Froid), températures, agréments chauffeur/véhicule |
| J39 | Sous-traitance & affrètement | Transporteurs tiers, bourse de fret interne, ordres d'affrètement, factures fournisseurs, évaluation |
| J40 | Sinistres & assurances | Déclarations, expertises, franchises, recours, litiges clients, provisions |
| J41 | Carburant & pneumatiques | Cartes carburant, consommation théorique vs réelle, alertes de fraude, cycle de vie des pneus |
| J42 | Pilotage direction | OTIF, taux de remplissage, retour à vide, coût/km/t, marge par client/axe, tableau de bord |
| J43 | Portail client & suivi public | Lien de suivi sécurisé, preuves de livraison, commande en ligne, Edge Function d'ingestion GPS |

Règles transverses : RLS, journal immuable, droits par rôle, idempotence, hors ligne pour le terrain, tests SQL + concurrence + mutation, rapport honnête des limites.
