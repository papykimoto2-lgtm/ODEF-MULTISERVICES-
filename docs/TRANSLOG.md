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

## J28 — Suivi opérationnel des missions

Migration `0024_translog_suivi.sql`. Interface `#/suivi` et `#/suivi/<voyage>`.

- Tables : `trp_geofences`, `trp_positions` (immuable), `trp_trip_events` (journal immuable, audité). Vue `trp_trip_follow` (dernier signal, alertes).
- Écriture uniquement par RPC : `trp_position_report`, `trp_trip_event_add`, `trp_geofence_save`, `trp_set_signal_minutes`. Verrou du voyage : pas de doublon d'entrée/sortie de zone en concurrence.
- Distinction : position **GPS vérifié** = source gps, précision ≤ 100 m, horodatage ≤ 10 min d'écart (calculé serveur). Sinon « GPS non vérifié » ou « Déclaré » (manuel). Le géofencing ne s'appuie que sur le GPS vérifié.
- Sans boîtier : déclaration manuelle des étapes, preuve de livraison (réceptionnaire obligatoire).
- Alertes : absence de signal (`signal_minutes`), départ en retard, voyage dépassé, incidents ouverts.
- Limites : boîtiers GPS externes (Edge Function d'ingestion) non développés ; rétention des positions non traitée ; hors-ligne/synchro = J32 ; aucun fond de carte (tracé SVG relatif) ; aucun E2E navigateur sur backend réel.
- Aucune migration appliquée sur Neon `production`.

### J28.1 — Durcissement du suivi (0025)

- Un client authentifié ne produit jamais de preuve : sources `navigateur` (appareil, non vérifiée) et `manuel`. `verified` n'existe que pour `boitier`, imposé par contrainte CHECK.
- Source de confiance : `trp_position_ingest` (service_role uniquement ; aucun droit `authenticated`/`anon`). À appeler depuis une Edge Function d'ingestion authentifiant le boîtier — non développée, authentification des boîtiers à définir.
- Géofencing : événements indicatifs (navigateur, non vérifiés) si précision ≤ 100 m et horodatage récent ; vérifiés seulement via boîtier.
- Livraison : réceptionnaire (≥ 3 car.) obligatoire en RPC et en CHECK base.
- Données existantes `gps` → `navigateur`, `verified` remis à faux. Aucune migration sur Neon `production`.

## J29 — Carburant, péages et dépenses de route

Migration `0026_translog_depenses.sql`. Interface `#/depenses`.

- **Source unique** des coûts de route : `trp_expenses` (carburant, péage, stationnement, frais de route, réparation de route, autre). Chaque dépense : véhicule, voyage (optionnel), date, montant entier en F CFA, justificatif (n° ou document) **ou** motif d'absence ≥ 5 car., auteur, horodatage.
- **Circuit** : saisie (`saisi`) → validation par un rang ≥ 2 (différent du saisisseur, sauf rang ≥ 3) → `valide` ; rejet motivé (resaisie possible) ; annulation motivée (`annule`, immuable). Aucune suppression ; une dépense validée n'est plus modifiable (trigger).
- **Anti double imputation** : un justificatif (n°, insensible à la casse) = une dépense active par nature ; doublon probable refusé ; `trp_trip_costs_sync` recalcule `fuel_cost`/`other_cost` du voyage depuis les dépenses validées (recalcul, jamais cumul) ; `trp_costs` refuse désormais carburant et péage (historique conservé) ; `costs_total` d'un véhicule = historique + dépenses validées.
- **Contrôles** : prix au litre 50–10 000 F ; plein complet = kilométrage obligatoire ; kilométrage cohérent avec les relevés voisins ; date ≤ aujourd'hui et ≤ 120 jours.
- **Consommation** `trp_fuel_consumption` : méthode plein à plein (pleins partiels inclus), L/100 km, coût/km, alerte si > moyenne des 5 intervalles précédents + seuil (`fuel_alert_pct`, 25 % par défaut, rang 3).
- **Rentabilité** `trp_trip_profit` : prix, coûts réels par nature, budget prévisionnel (`trp_trip_budget_set`, rang 2), marge, % de marge, coût/km, base de calcul (dépenses validées ou coût déclaré hérité).
- **Comptabilité** : aucune écriture au grand livre en J29 (comptes SYSCOHADA de carburant/péages à valider avec l'expert-comptable). Les coûts validés portent véhicule, voyage, projet et pôle (`trp_expense_view`) pour la comptabilité analytique ; le rattachement comptable futur devra marquer les dépenses déjà imputées.
- **Limites** : pas de téléversement du justificatif dans l'interface (n° ou motif ; le champ `receipt_doc` accepte un document existant) ; coûts déclarés d'un voyage écrasés par le recalcul dès qu'une dépense est validée (ancienne valeur dans l'audit) ; alerte de prix au litre indicative ; aucun E2E navigateur ; aucune migration sur Neon `production`.

## J30 — Maintenance et disponibilité

Migration `0027_translog_maintenance.sql`. Interface `#/maintenance`.

- **Plans** `trp_maintenance_plans` (périodicité en km et/ou jours, seuils d'alerte, dernier entretien) — rang ≥ 2. **Ordres** `trp_maintenance_orders` (préventif/correctif, numéro `MNT-AA-NNNN`, période prévue, garage) : `planifie → en_cours → termine | annule`. Tout passe par RPC ; ordres clos immuables, jamais supprimés.
- **Qui** : déclaration d'une panne (correctif) par tout utilisateur écriture dans son périmètre ; préventif, démarrage, clôture, annulation, plans : rang ≥ 2.
- **Disponibilité** : démarrer un ordre passe le véhicule en `maintenance` sous le même verrou véhicule que les voyages (un démarrage de voyage et un démarrage d'ordre simultanés : un seul gagne, prouvé par test de concurrence avec mutation) ; refus si voyage en cours. Clôture/annulation : retour `disponible` seulement s'il ne reste aucun autre ordre en cours. `trp_set_vehicle_status` refuse de remettre disponible un véhicule dont un ordre est en cours. Un voyage ne peut être affecté à un véhicule dont une maintenance est planifiée ce jour-là ; un préventif ne se planifie pas sur des jours déjà occupés par un voyage.
- **Coût** : la clôture crée au plus une ligne `trp_costs` (entretien/réparation) liée à l'ordre (index unique) ; facture ou motif d'absence obligatoire si coût > 0 ; entiers en F CFA. Une clôture de préventif remet le plan à zéro (date, kilométrage) et met à jour le compteur du véhicule (jamais en baisse).
- **Échéances** `trp_maintenance_due` : kilométrage courant = max(compteur véhicule, dernier relevé de dépense validée) ; statuts ok / proche / dépassée. **Flotte** `trp_fleet_availability` : statut effectif (dont « bloqué documents » si assurance ou visite expirée), ordres ouverts, jours d'immobilisation sur 30 j, coût de maintenance sur 12 mois.
- **Limites** : kilométrage non alimenté automatiquement par le GPS ; pas de pièces/stock détaillé ni de pièces jointes (facture = n° ou motif) ; pas de rappels par notification ; disponibilité 30 j calculée sur les ordres (pas sur l'historique des statuts manuels) ; pas d'écriture comptable ; aucun E2E navigateur ; aucune migration sur Neon `production`.

## J31 — Entrepôts, distribution, dernier kilomètre

- **Modèle** (`0028`) : `trp_warehouses`, `trp_wh_items`, `trp_wh_stock` (qty ≥ 0), `trp_wh_moves` (registre immuable signé, solde après mouvement), `trp_tours` (une par voyage), `trp_stops`, `trp_stop_lines`. Écritures par RPC uniquement ; lecture en table seule.
- **Stock** : réception (document obligatoire), inventaire (motif ≥ 5 car., écart non nul), transfert (2 mouvements atomiques). Mise à jour du stock par `UPDATE … WHERE qty + delta >= 0` : jamais négatif, même en concurrence. Vue `trp_wh_balance_check` : stock ≠ somme du registre (doit rester vide).
- **Tournée** : préparée → chargée (sortie de stock) → en cours (départ par le conducteur du voyage) → terminée | annulée. Arrêts figés après chargement. Livraison : réceptionnaire ≥ 3 car., quantités ≤ prévues, preuve inscrite au journal de mission (`livraison`). Échec : motif codé (`autre` exige une précision), incident au journal. Clôture : aucun arrêt restant ; le reliquat retourne en stock (chargé = livré + retourné). Annulation : motif, refusée si des arrêts sont traités, stock restitué si chargé.
- **Droits** : entrepôt/chargement/clôture rang ≥ 2 ; départ, livraison, échec par le conducteur du voyage (périmètre `assigned`) ; stock et registre visibles hors périmètre restreint seulement.
- **Limites** : indépendant du stock Matériaux (`mat_*`) ; pas d’optimisation d’itinéraire ; pas de signature ni photo ; fenêtres horaires comparées en UTC ; un arrêt en échec n’est pas replanifiable (nouvelle tournée) ; aucune écriture comptable ; UI non testée en navigateur sur backend réel ; aucune migration appliquée sur Neon production.
- **Tests** : `t31` (73 assertions), concurrence (chargements, transferts, double livraison). Mutations : le retrait de la garde `qty + delta >= 0` est rattrapé par la contrainte CHECK de la table (défense en profondeur) ; le verrou de tournée au chargement est redondant avec le verrou de ligne de stock.

## J32 — Application chauffeur (hors ligne, synchronisation, preuves)

- **Page** `#/chauffeur` (« Ma tournée ») : tournées chargées/en cours du chauffeur (périmètre RLS), départ, livraison (réceptionnaire, quantités, signature ou photo), échec motivé, position (manuelle ou automatique 60 s), itinéraire externe. Fonctionne sans réseau : dernier état connu (IndexedDB) + opérations en file ; affichage optimiste « en attente de réseau ».
- **File locale** (`js/offline.js`) : opérations ordonnées, `op_id` uuid, heure réelle `client_at` corrigée du décalage d'horloge serveur, envoi par lots (≤ 50 ops / 1,5 Mo), reprise sur erreur réseau sans perte, rejets conservés et signalés (jamais renvoyés).
- **Serveur** (`0029`) : `trp_sync_apply(ops, device)` applique le lot dans l'ordre ; chaque opération est isolée (sous-transaction) et inscrite une fois dans `trp_sync_ops` (immuable, unique par `(tenant, op_id)`). Rejeu = résultat d'origine, aucune ré-exécution. Verrous consultatifs triés par `op_id` : deux envois simultanés du même lot ne s'interbloquent pas. Erreurs transitoires (verrou, sérialisation) : relancées, non inscrites comme rejets.
- **Heure réelle** : `trp_tour_depart`, `trp_stop_deliver`, `trp_stop_fail` acceptent `p_at` (≤ 5 min dans le futur, ≤ 48 h dans le passé, jamais avant le chargement/départ de la tournée). Les anciens appels sans heure restent valides.
- **Preuves** `trp_proofs` : JPEG/PNG/WebP ≤ 400 Ko, contrôle de l'empreinte SHA-256 et des octets d'en-tête, 6 par arrêt, doublon refusé, immuables, auditées. Colonne `data` non lisible directement ; lecture par `trp_proof_get` (périmètre). Photos réduites à 1280 px côté appareil.
- **Droits** : synchronisation = écriture transport ; chaque opération repasse par les contrôles de périmètre existants (chauffeur du voyage ou manager). Le registre n'est visible que pour ses propres opérations, ou par un manager sans restriction de périmètre.
- **Démarrage hors ligne** : le shell mémorise localement (sans secret) rôle, niveau et organisation pour afficher l'application sans réseau ; les droits réels restent portés par RLS.
- **Limites** : preuves stockées en base (400 Ko) — prévoir un stockage objet pour de gros volumes ; l'appareil doit avoir ouvert la page une fois avec du réseau ; pas de Background Sync (envoi à l'ouverture, au retour du réseau, ou au bouton) ; suivi automatique uniquement page ouverte ; le service worker ne met en cache que les pages déjà visitées ; position « navigateur » jamais vérifiée ; pas de preuve obligatoire configurable côté serveur (exigée par l'interface seulement) ; non testé sur appareils réels ni sur backend réel (tests navigateur sur données simulées).
- **Tests** : `t32` (44 assertions SQL), concurrence (lot rejoué en simultané), `offline.test.mjs` (10), parcours navigateur hors ligne → synchronisation sur données simulées. Mutation : sans verrou consultatif, la contrainte d'unicité rattrape le doublon (correction préservée, mais l'appel perdant échoue au lieu de répondre « doublon »).

## J33 — Interconnexion des pôles

- **Corrections de cohérence Transport** (`0030`) : `trp_complete_trip` refuse tant que la tournée du voyage n'est pas clôturée/annulée ; `trp_cancel_trip` refuse si la tournée est chargée/en cours (stock sorti) et annule la tournée préparée avec le voyage. **Défaut corrigé** : `trp_complete_trip(p_fuel, p_other)` écrasait `fuel_cost`/`other_cost` (vérifié : 1/2 au lieu des dépenses validées) et contournait le circuit de validation J29 ; les paramètres restent acceptés mais ignorés, les coûts viennent uniquement des dépenses validées.
- **Matériaux → Transport** : `ops_sale_request_transport(vente)` (écriture Matériaux) crée une commande de transport (`channel = pole`, `source_type/source_id`) pour une vente `livraison` ou `chantier_interne` confirmée, adresse = livraison, sinon chantier, sinon client. Idempotente (index unique hors refusées/annulées) ; nouvelle demande possible après refus. `ops_sales_delivery(ids)` renvoie l'état (aucune → demandée → confirmée → planifiée → en cours → livrée | refusée) sans ouvrir les tables Transport aux utilisateurs Matériaux.
- **Chantier consolidé** : `ops_project_poles(chantier)` — origine des dépenses (pôles internes vs externes), voyages/km, ventes de matériaux, contrats d'engins ; chaque bloc n'apparaît que si l'appelant a accès au module (moindre privilège). Affiché dans la synthèse du chantier.
- **Interface** : bouton « Demander un transport » et état de livraison dans la fiche vente Matériaux ; encart « Interconnexion des pôles » dans la synthèse chantier.
- **Limites** : annuler une vente après demande de transport ne ferme pas la commande de transport (à refuser côté Transport) ; stock Matériaux et stock des entrepôts Transport restent indépendants ; pas de facturation automatique du transport vers la vente ; Froid et Soudure apparaissent seulement via les charges internes déjà existantes ; aucune écriture comptable ajoutée ; non testé en navigateur sur backend réel ; migration non appliquée sur Neon production.
- **Tests** : `t33` (32 assertions), concurrence (2 demandes simultanées → 1 ordre). Mutation : sans le contrôle de tournée et avec l'écrasement des coûts, `t33` échoue.

## J34 — Facturation transport (migration 0031)

- `trp_invoice_trips` : verrou des voyages (triés), périmètre + module transport + droit comptable, prix > 0, un seul client, 1–200 voyages ; facture brouillon pôle `transport`, lignes compte 706, TVA du tenant. Réfère la vente Matériaux d'origine dans les notes.
- `trp_invoice_order(commande)` : facture tous les voyages livrés d'une commande (refus si un voyage actif non livré).
- `trp_billing_queue` : voyages livrés non facturés (client, commande, vente, ancienneté). Interface `#/facturation`.
- `trp_billing_events` : journal immuable (facture / libération).
- Libération automatique : suppression du brouillon ou avoir total émis (via validation d'avoir existante) → voyages refacturables.
- Écritures : émission via `acct_issue_invoice` (journal VE existant : 411 / 706 / TVA). Aucun compte nouveau. **À valider par l'expert-comptable** : compte 706 pour toutes prestations, TVA, refacturation carburant/péages.
- Limites : une facture transport distincte de la facture Matériaux (pas de fusion) ; pas de facturation partielle d'un voyage ; vente annulée après facturation du transport = avoir manuel.

## J35 — Conformité routière et incidents (migration 0032)

- Limites : `gvw_max_kg` (PTAC véhicule) et `trp_axle_limits` (limite par nombre d'essieux, **source obligatoire**, réservée admin/owner). Limite effective = la plus basse. Aucune valeur légale préchargée : à saisir et valider.
- `trp_weigh` : fige limite + surcharge, ticket unique, immuable ; surcharge → incident automatique (gravité 3).
- Garde au départ (trigger `trp_trips_compliance`) : refus en surcharge sans dérogation ; pesée obligatoire si `require_weighing`.
- `trp_overload_waive` : dérogation unique, motif ≥ 10 car., admin/owner, immuable.
- Incidents : `trp_incident_open` / `trp_incident_status` (clôture motivée), numérotation INC-AAAA-n.
- Vue `trp_compliance_view`, interface `#/conformite`.
- Limites : pas de contrôle par essieu individuel (PTAC global uniquement) ; pesées saisies manuellement (pas d'interface pont-bascule) ; incident chauffeur depuis l'app terrain non encore branché ; temps de conduite/repos non traité (lot ultérieur).

## J36 — Tarification contractuelle (migration 0033)

- `trp_contracts` (brouillon → actif → clos, numéro CTT-AA-n, validation admin/owner, pas de chevauchement par client, verrou consultatif) ; `trp_rate_lines` (origine/destination jokers, base voyage | tonne | km | tonne-km, minimum de perception, type de véhicule) verrouillées hors brouillon.
- Indexation carburant : `trp_fuel_prices` (indice daté, source obligatoire, immuable) ; surcharge = part indexée × (indice du jour − base) / base, appliquée à la date de transport.
- `trp_contract_quote` (lecture, décomposition base / minimum / carburant / total), `trp_order_price_from_contract` (commande → devis avec contrat, ligne et décomposition tracés ; la confirmation reste humaine).
- Interface `#/tarifs` (contrats, grille, indice, simulateur) et bouton « Chiffrer selon le contrat » dans la commande.
- Aucun tarif ni indice préchargé. Limites : pas de remises de volume, pas de tarif par période de l'année, devis contractuel sans coûts prévisionnels (marge non calculée), pas d'avenant (clore et recréer), TVA gérée à la facturation.

## J37 — Transit et international (migration 0034)

- Dossier de transit `TRN-AA-n` (import / export / transit), lié à une commande et/ou un voyage (un dossier actif par voyage).
- Pièces : types paramétrables (`trp_transit_doc_types`, admin/owner ; jeu de départ **indicatif** sur demande, à valider) ; pièces exigées créées à l'ouverture ; validation refusée si référence absente ou pièce périmée.
- Machine à états verrouillée : ouvert → en douane (déclaration + toutes pièces exigées valides) → dédouané (droits/taxes payés) → livré (sortie de frontière enregistrée) → clos (aucun frais impayé) ; blocage/déblocage (motif) ; annulation motivée. Événements horodatés immuables.
- Frais (droits, taxes, transit, frontière, amende, surestaries) : montant et nature figés, seul le paiement s'enregistre ; indicateur refacturable.
- Un voyage lié ne peut être livré tant que son dossier n'est pas livré.
- Vue `trp_transit_summary` (pièces valides/exigées, frais, heures de frontière). Interface `#/transit`.
- Limites : aucune règle douanière codée (régimes, taux, codes : saisie libre) ; pas d'écriture comptable ni de refacturation automatique des débours (à valider avec l'expert-comptable) ; pas de téléversement de fichiers (référence seulement) ; pas d'interface avec les systèmes douaniers.
