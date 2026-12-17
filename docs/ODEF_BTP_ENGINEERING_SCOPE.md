# ODEF BTP Engineering — périmètre cible

## Objectif

Le pôle BTP couvre la construction, les travaux publics, les infrastructures et l'aménagement. Il ne se limite pas aux bâtiments. Le catalogue applicatif est organisé en huit domaines métier et neuf moteurs transversaux.

## Domaines métier

1. Bâtiments et génie civil
2. Routes et voiries
3. VRD et réseaux
4. Terrassements et aménagements
5. Ouvrages d'art
6. Hydraulique et assainissement
7. Énergie et infrastructures techniques
8. Aménagement et urbanisme opérationnel

## Moteurs transversaux

1. Topographie et SIG
2. Études de prix et économie de la construction
3. Exécution et contrôle technique
4. Qualité, HSE et environnement
5. Marchés, contrats et réclamations
6. Planning et pilotage
7. Ressources, matériaux et engins
8. Contrôle de gestion et rentabilité
9. DOE, réception et maintenance

## État du socle existant

Le dépôt comporte déjà la gestion de projets/chantiers, devis, bibliothèque d'ouvrages, lots, DQE, métrés, documents révisés, imprévus, phases/planning, situations, sous-traitants, avenants, ordres de service, DPGF, dépenses et finance chantier. Des connecteurs existent vers les pôles Matériaux, Transport et Engins.

La bibliothèque des postes de plans reconnaît déjà quelques postes génériques de terrassement, voirie et réseaux. Cela ne constitue pas encore un moteur d'études VRD ou routières spécialisé.

## Écarts structurants à traiter

- Le type de projet stocké en base est actuellement limité à villa, magasin, immeuble, rénovation et autre. Il faut introduire une classification métier extensible, sans casser les données existantes.
- Un projet doit pouvoir réunir plusieurs domaines et disciplines, avec lots, ouvrages et phases spécialisés.
- Le moteur topographique doit gérer systèmes de coordonnées, levés, MNT, profils et cubatures.
- Les études routières doivent gérer géométrie, profils, couches de chaussée, quantités et contrôles.
- Les réseaux doivent disposer de fiches techniques, profils, calculs hydrauliques et nomenclatures.
- Les ouvrages d'art doivent disposer de leur propre registre d'études, composants, contrôles et réceptions.
- Les prix doivent pouvoir être régionalisés et historisés avec sources et dates.
- Les contrôles qualité, HSE, essais, DOE et maintenance doivent être traçables.

## Ordre de réalisation proposé

- J31 — Catalogue BTP, classification projet multi-domaines et disciplines.
- J32 — Topographie, SIG, import de données et profils.
- J33 — Routes, voiries, terrassements et chaussées.
- J34 — VRD, réseaux, hydraulique et assainissement.
- J35 — Ouvrages d'art et génie civil spécialisé.
- J36 — Études de prix, rendements et bibliothèque régionale.
- J37 — Qualité, essais, HSE et environnement.
- J38 — Contrôle de gestion, coûts à terminaison et rentabilité.
- J39 — DOE, récolement, réception et maintenance patrimoniale.

## Principes d'architecture et de sécurité

- Réutiliser le moteur de projet, les devis, DQE, contrats, documents, finances et les pôles transversaux existants.
- Ne pas reconstruire ImmoSuite : prévoir une interconnexion explicite.
- Toute nouvelle donnée respecte le tenant, les RLS, les profils et le journal d'audit.
- Les migrations restent incrémentales et testées sur branche isolée ; aucune migration Neon production n'est incluse dans cette livraison.
- Aucun calcul d'ingénierie ne doit être présenté comme une validation réglementaire. Hypothèses, unités, formules, version des données et validation du professionnel doivent être conservées.
- Les fiches « à construire » de l'interface sont des prépositionnements fonctionnels, pas des fonctions simulées.

## Livraison de cette étape

La navigation « Domaines BTP » expose les huit domaines et les neuf moteurs transversaux. Les modules existants renvoient vers leurs écrans actuels ; les autres disposent d'une fiche de périmètre explicite. Aucun schéma de production n'est modifié.


## J31 — Classification multi-domain des projets

Le socle de données introduit désormais :
- un catalogue partagé et administré des huit domaines BTP ;
- un catalogue de disciplines rattachées à leur domaine (ex. chaussées → routes, drainage → hydraulique) ;
- une table d'affectation projet/domaine/discipline, tenant-scoped, avec domaine principal et note ;
- des contraintes référentielles empêchant d'associer une discipline au mauvais domaine ;
- RLS, droits BTP et audit des affectations.

La colonne historique `btp_projects.kind` est conservée sans réécriture : les anciennes valeurs restent valides. La classification multi-domaines devient le référentiel métier extensible ; les écrans de création/édition doivent être raccordés dans le lot UI suivant. Le bundle SQL et la suite de non-régression J31 sont mis à jour. Aucune migration n'est appliquée à Neon production.
