# ODEF TRANSLOG — feuille de route (pôle Transport & Logistique)

| N° | Module du cahier des charges | État |
|---|---|---|
| 01 | Commandes de transport (demande → devis → confirmation) | **fait (J25)** — migration 0021 |
| 02/05 | Planification & dispatching (affectation + contrôles) | **fait en base (J25)** : charge, assurance, visite technique, permis, double affectation ; moteur de proposition à venir |
| 03/04 | Flotte, conducteurs, équipages | **fait (J26)** — fiches complètes, catégories extensibles, alertes paramétrables, dossiers, évaluations, équipages |
| 07 | Missions : documents horodatés | **fait (J26)** — 9 types numérotés, instantané serveur, immuables, impression |
| 14/15 | Facturation, rentabilité par voyage | existant (facturation au voyage, marge) |
| 06 | Géolocalisation, géofencing (adaptateurs multi-fournisseurs) | à venir |
| 08/09/10 | Entrepôts, dernier kilomètre, carburant | à venir (entrepôts liés au pôle Matériaux) |
| 11–13 | Maintenance, péages/frais, transporteurs partenaires | à venir |
| 16–18 | Incidents/litiges, documents, IA | à venir |

## Commandes (J25)
- Canaux : commercial, portail, téléphone, WhatsApp, autre pôle, import/API (saisie ; intégrations externes à brancher via adaptateurs).
- Statuts : demande → devis → confirmée → planifiée → exécutée ; refusée / annulée (motif obligatoire).
- Devis : carburant + péages + manutention + autres + retour à vide, marge %, prix arrondi à 500 F supérieurs. Confirmation = rang manager.
- Points multiples de chargement/livraison (figés après confirmation). Numéro `CDT-AA-0001`.
- Planification : un voyage par affectation, prix porté par le premier voyage. Charge supérieure à la capacité : refus, dérogation réservée à l'administration. Contrôle informatique indicatif : la vérification physique et réglementaire reste de la responsabilité du transporteur.

## Flotte, équipages, documents (J26 — migration 0022)
- Véhicule : n° de parc, marque/modèle/année, propriété, charge, volume, essieux, carburant, km, heures, état ; type libre (liste suggérée) ; statuts disponible/réservé/en mission/maintenance/immobilisé/hors service. Les phases de mission (chargement, transit, déchargement) viendront avec le suivi GPS.
- Échéances : assurance, visite technique, carte grise, autorisation ; délai d'alerte réglable (admin, 1 à 365 j).
- Personnel : conducteur, convoyeur, manutentionnaire, accompagnateur ; permis, visite médicale, qualifications ; évaluations, incidents, formations (notes ajoutées, jamais modifiées).
- Équipage : une personne = un voyage actif par date ; permis (conducteur) et visite médicale contrôlés à la date du voyage.
- Documents : ordre de mission, bons de chargement/livraison, lettre de voiture, bordereau, contrôle véhicule, rapport, justificatifs péage/carburant. Numéro `OM-AA-0001`, horodatés, contenu figé côté serveur. La lettre de voiture légale applicable reste à valider avec le transporteur.

### J26 — durcissement (audit)
- `trp_set_vehicle_status` : `trp_chk(2)` (auth, module, rang manager, périmètre), verrou de ligne, REVOKE public/anon.
- Documents de mission : FK `RESTRICT` + garde `trp_trip_nodelete_docs` → un voyage documenté s'annule, ne se supprime pas.
- Habilitations : permis obligatoire pour le conducteur, visite médicale obligatoire pour tout équipage (NULL = refus), y compris `trp_order_dispatch`.
- Concurrence : verrou `FOR UPDATE` sur véhicule/personne dans `trp_order_dispatch` et `trp_crew_guard` ; `tests/concurrency.sh` (2 sessions).
- Tests : `tests/selfcheck_runner.sh` prouve que `run_sql.sh` échoue sur assertion fausse, erreur SQL ou suite vide.
- CI : job `sql` sur PostgreSQL du runner (plus de pull Docker).

### J27 — sécurisation post-J26 (0023)
- Visite médicale NULL refusée aussi au dispatch.
- Trigger `trp_trip_assign_guard` : création/changement de date, véhicule ou chauffeur d'un voyage planifié/en cours → verrous, conflits véhicule/chauffeur/équipage, habilitations.
- `tests/concurrency.sh` : 2 scénarios (équipage, création de voyage) ; prouvés échouant sans verrou.
