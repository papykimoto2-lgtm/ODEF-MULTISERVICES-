# Rapport J27 — preuves (2026-12-16)

Statut : `production` Neon **inchangée**. PR #34 **non fusionnée**. `j27_delta_prod.sql` **non exécuté** en production.

| Contrôle | Résultat | Preuve |
|---|---|---|
| CI du SHA `5e4f8a9` | ✅ `sql`, `static`, Vercel verts ; `neon-smoke` ignoré | check-runs GitHub |
| Restauration du snapshot | ✅ `avant-j27-production` restauré en branche isolée `verif-restauration-j27` (sans finalize) ; contenu identique à `production` : 2 tenants, 1 voyage, 1 document, 1 chauffeur, 95 tables, 255 fonctions, FK CASCADE, pas de 0023 | requêtes comparées |
| Droits `anon` (test-j27) | ✅ EXECUTE refusé sur `trp_set_vehicle_status`, `trp_crew_set`, `trp_trip_assign_guard` ; SELECT refusé sur `trp_trip_docs` | `has_*_privilege` |
| Droits `authenticated` | ✅ EXECUTE refusé sur le trigger `trp_trip_assign_guard` | idem |
| Profil manager (transport écriture) | ✅ changement de statut véhicule accepté ; suppression du voyage documenté refusée (« annuler au lieu de supprimer ») | transaction annulée |
| Profil lecteur (transport lecture) | ✅ statut véhicule refusé, affectation d'équipage refusée (« droit insuffisant ») | transaction annulée |
| Documents du voyage actif (test-j27) | ✅ 1 voyage planifié, 1 document `OM-26-0001`, FK RESTRICT, 2 triggers présents | requête |
| Concurrence sur Neon | ⚠ **Non prouvée.** Deux transactions lancées en parallèle depuis cette session : 1 voyage créé, 1 refusé (« véhicule déjà affecté »). Mais les horodatages indiquent une exécution probablement sérialisée par l'outil : le chevauchement n'est pas démontré. La preuve de concurrence reste locale/CI (`tests/concurrency.sh`, échoue sans verrou). | à refaire depuis un hôte autorisé |
| Production : voyage actif et document | Relevé : 1 voyage actif, 1 document, 0 équipage, 0 conflit, 1 chauffeur sans habilitation | requête lecture seule |

## Retour arrière
1. Avant déploiement : snapshot `avant-j27-production` (restauration vérifiée ci-dessus).
2. Après déploiement, si anomalie : `restore_snapshot` du snapshot vers une nouvelle branche, contrôle, puis bascule (`finalize`) **sur ordre explicite uniquement**. Les écritures postérieures au snapshot seraient perdues : exporter d'abord les données saisies après le déploiement.
3. Retour partiel sans restauration : rejouer les versions d'avant audit des fonctions (`trp_crew_guard`, `trp_set_vehicle_status`, `trp_order_dispatch`), supprimer les triggers `trp_trips_assign_guard` et `trp_trips_nodelete_docs`, remettre la FK documents en CASCADE.

## Résidus à nettoyer (sur accord)
Branches Neon `test-j27` (données de test persistantes : véhicule `9996 ZZ 99`, voyage `Conc-A`, client « Client Conc » ; les autres essais ont été annulés) et `verif-restauration-j27`. Snapshot à conserver.
