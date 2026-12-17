# ODEF BTP — audit d'ingénierie et plan de mise à niveau

Version 1.0 — audit du code existant, non constitutif d'une validation technique ou réglementaire.

## 1. Conclusion

Le dépôt possède un socle ERP utile : chantiers, phases, devis, DQE/BPU, bibliothèque d'ouvrages, métrés simples, avancement, documents révisés, incidents, marchés, situations, sous-traitance, réception et rentabilité élémentaire.

Il ne constitue pas encore un logiciel de calcul et de justification d'ingénierie. Les fonctions existantes ne doivent pas être présentées comme capables de produire des notes de calcul réglementaires ou des dossiers ministériels complets.

Décision : conserver l'ERP existant et lui adjoindre des moteurs spécialisés, versionnés, vérifiables et soumis à validation indépendante.

## 2. Constat vérifiable dans le dépôt

| Élément | Réalité observée | Limite |
|---|---|---|
| Projets | Type historique limité à villa, magasin, immeuble, rénovation, autre | Classification multi-domaines nécessaire ; J31 non validée |
| Métrés | n, longueur, largeur, hauteur ; quantité calculée par produit des dimensions | La formule est une étiquette libre, pas un moteur d'expressions dimensionnelles ; hypothèses non structurées |
| Plans DXF/DWG/PDF | Extraction de géométries et correspondance calque/poste | Estimation indicative ; PDF raster non traité ; unités/échelle à contrôler |
| DQE/BPU | Quantités × prix unitaires, lots et ouvrages | Pas de moteur complet de prix et rendements justifiés |
| Bibliothèque | Composants matériaux/MO/matériel/sous-traitance et validation | Dosages et rendements libres ; pas de recette universelle |
| Documents | Révisions et statuts | Workflow de visa comité, signatures et bordereau à compléter |
| Planning | Phases et dates | Dépendances, chemin critique et ressources à développer |
| Qualité/HSE | Couverture partielle ou absente | Plans d'inspection, essais, non-conformités et risques à construire |
| Rentabilité | Marché, facturation et dépenses | Coût à terminaison et prévisions à compléter |

Sources inspectées : migrations 0002, 0011, 0015, vues BTP ingénierie, postes de plans, docs BTP Engineering, BTP V2 et Devis depuis plans.

## 3. Architecture cible

### A. Référentiel réglementaire et technique
- Organisme émetteur, référence, édition, date d'effet, territoire et domaine d'application.
- Clauses, paramètres, unités, limites et critères d'acceptation.
- Source officielle et preuve d'acquisition.
- Applicabilité confirmée par un responsable compétent ; une norme présente au catalogue n'est pas automatiquement applicable.
- Respect des licences : pas de reproduction de textes normatifs protégés sans autorisation.

### B. Moteur de calcul déterministe
- Modules isolés : topographie, terrassement, chaussée, hydraulique, structure, économie.
- Entrées typées avec unités, provenance, date, tolérances et statut de validation.
- Hypothèses explicites, paramètres normatifs et version du moteur.
- Résultats intermédiaires, contrôles, alertes, domaine de validité et limites.
- Reproductibilité : mêmes entrées et même version donnent les mêmes résultats.
- Tests unitaires, cas de référence indépendants, tests limites et non-régression.
- Pas de calcul opaque par IA. L'IA peut préparer les données et expliquer les sorties, jamais remplacer le solveur ou le visa.

### C. Dossier d'étude et gestion documentaire
- Projet → opération → lot technique → étude → calcul → document → révision.
- Plans et pièces sources avec empreinte SHA-256, auteur, date, indice et statut.
- Notes générées depuis les résultats validés du moteur, sans ressaisie des valeurs.
- Matrice des pièces attendues par type d'opération et autorité destinataire.
- Bordereau, pagination, index, versions, visas, observations et réponses.
- Gel d'une version soumise ; toute correction crée une nouvelle révision.

### D. Gouvernance et audit
- Rôles distincts : auteur, projeteur, calculateur, vérificateur indépendant, responsable technique, signataire, soumissionnaire.
- Séparation auteur/vérificateur/approbateur selon les exigences de la mission.
- Décisions signées, horodatées, motivées et non effaçables.
- Workflow configurable par contrat et autorité ; l'application n'invente jamais un pouvoir d'approbation ministériel.
- RLS multi-tenant et journal d'audit serveur.

## 4. Moteurs d'ingénierie à construire

| Priorité | Moteur | Périmètre minimum | Livrable |
|---|---|---|---|
| 1 | Socle de calcul | unités SI, conversions, précision, arrondis, validation des entrées | bibliothèque testée/versionnée |
| 2 | Topographie/SIG | coordonnées, références spatiales, transformations, surfaces, profils, nivellement | rapport de levé et données géoréférencées |
| 3 | Terrassements | profils en long/travers, sections, cubatures, foisonnement/compactage paramétrés, équilibre des terres | carnet de cubatures |
| 4 | Routes/chaussées | géométrie, pentes, dévers, couches, trafic et matériaux selon référentiel confirmé | note de conception routière |
| 5 | Hydrologie/hydraulique | bassin versant, pluie de projet, débit, écoulement, conduites et caniveaux | note hydraulique |
| 6 | Assainissement/VRD | EU/EP/AEP, pentes, vitesses, pertes de charge, profils et regards | plans et note de dimensionnement |
| 7 | Structures | charges, combinaisons, analyse, ELU/ELS selon référentiel confirmé, ferraillage et fondations | note de calcul structurale |
| 8 | Économie | sous-détails, rendements, déboursés, frais, révisions et quantités contradictoires | DQE/BPU/DPGF justifiés |
| 9 | Qualité/HSE | plan de contrôle, essais, points d'arrêt, risques et non-conformités | PAQ, plan HSE, rapports d'essais |
| 10 | DOE/maintenance | récolement, réserves, garanties et inspections | DOE indexé et clôture |

Les calculs structuraux et hydrauliques ne seront activés en production qu'après sélection des référentiels, spécification des méthodes, implémentation, jeux de référence indépendants et revue par ingénieurs compétents.

## 5. Dossier type pour comité technique

1. Page de garde, objet, maître d'ouvrage, maîtrise d'œuvre, localisation et intervenants.
2. Lettre de transmission et bordereau des pièces.
3. Note de présentation et données du site.
4. Études préliminaires, topographie et géotechnique selon mission.
5. Plans d'ensemble, détails, coupes et indices.
6. Notes de calcul par discipline et registre des hypothèses.
7. Métrés, DQE/BPU/DPGF et estimations.
8. Spécifications techniques et méthode d'exécution.
9. Planning, phasage, moyens et organisation.
10. Plan qualité, contrôles, essais, HSE et environnement.
11. Signatures, visas et attestations exigés pour le dossier concerné.
12. Observations du comité, réponses, révisions et décision finale.

Ceci est un modèle de structuration, pas une liste légale universelle. Les pièces obligatoires seront déterminées pour chaque procédure et autorité.

## 6. Conditions bloquantes de mise en service d'un calcul

Un moteur ne peut être déclaré validé pour usage professionnel que si :
- méthodes et référentiels sont identifiés et approuvés ;
- unités, signes, conventions et cas limites sont spécifiés ;
- résultats comparés à des cas de référence indépendants ;
- tolérances définies ;
- tests automatisés réussis ;
- revue technique signée par un ingénieur compétent pour la mission ;
- limites et contre-indications documentées ;
- note liée à l'empreinte des entrées et à la version exacte du moteur.

Statuts autorisés : brouillon, à vérifier, vérifié, approuvé pour dossier, obsolète. Un calcul non revu ne peut pas être marqué approuvé.

## 7. Plan de livraison

### Lot A — fiabilisation du socle
- Corriger et valider J31 ; ne pas fusionner la PR 44 avant CI statique et SQL vertes.
- Définir classification projet, disciplines, lots techniques et référentiel des pièces.
- Remplacer le métré générique comme source de vérité par des objets de calcul typés, sans effacer l'historique.
- Formaliser unités, précision et conversions.
- Ajouter registre des hypothèses, sources et révisions.

### Lot B — dossier technique
- Gestion documentaire avec empreinte, indice, révision et gel des soumissions.
- Modèles de dossiers par type d'opération et autorité.
- Circuit auteur → vérificateur → responsable → soumission.
- Registre des observations, réponses, décisions et visas.

### Lot C — infrastructures
- Topographie/SIG, terrassements, routes, VRD, hydraulique et assainissement.
- Tests numériques et cas de référence pour chaque méthode.
- Exports des notes et plans avec tableaux d'entrées/sorties.

### Lot D — structures et contrôle
- Structures et géotechnique selon référentiels explicitement choisis.
- Laboratoire, qualité, HSE, essais et points d'arrêt.
- DOE, récolement et maintenance.

## 8. Règles de livraison et sécurité

- Aucun solveur non vérifié en production.
- Aucun taux, dosage, dimension ou critère d'acceptation par défaut sans source et domaine d'application.
- Aucun avis réglementaire automatique.
- Aucune migration directe en base de production pendant le développement.
- Migrations testées sur base isolée, y compris RLS et isolation tenant.
- Toute fonction : tests unitaires, SQL, non-régression et revue métier.
- Les sorties portent leurs statuts réels ; aucune signature ou visa officiel simulé.

## 9. Décision préalable aux moteurs réglementaires

Le choix des normes et méthodes dépend du type d'ouvrage, du marché, du maître d'ouvrage et des prescriptions de l'autorité. Constituer un comité de référentiel avec ingénieurs praticiens et responsable conformité pour confirmer les référentiels applicables en Côte d'Ivoire et les cas d'usage prioritaires avant de coder les solveurs.
