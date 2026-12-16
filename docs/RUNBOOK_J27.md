# Runbook J27 — déploiement production (PRÉPARÉ, NON AUTORISÉ, NON EXÉCUTÉ)

Projet Neon `dawn-poetry-08576747` · branche `production` = `br-jolly-mouse-bdfo7gvu` · base `neondb`.
Delta : `supabase/deploy/j27_delta_prod.sql` · SHA-256 `ad55e9c5e15a8e93c8eebcdd6293b01c398de7a63040e7f8b60f413d7acd8eaa` (à recalculer avant exécution : `sha256sum`).

## Constats de préparation (2026-12-16)
- Snapshot `avant-j27-production` : restauration vérifiée. Création d'un 2e snapshot impossible (« snapshots limit exceeded ») ; 0 écriture dans `audit_log` depuis le snapshot (`production` identique, hors LSN système).
- Sauvegarde fraîche alternative : branche `backup-pre-j27` créée depuis `production` juste avant l'exécution (à valider par l'utilisateur).
- Chauffeur incomplet : `5e91b7b5-ff88-4429-aea7-0c7fa196bf13` « Chauffeur E2E » (licence 2099-01-01, visite médicale NULL, actif). Données de test : régulariser (date de visite) ou laisser inaffectable.
- Voyage actif : 1, avec 1 document `OM-26-0001` → non supprimable après le delta (annuler à la place).
- Rejouabilité : sous-ensemble structurel du delta (FK, triggers, REVOKE/GRANT) rejoué sur `test-j27` sans erreur ; fonctions en `create or replace`.
- Secret : mot de passe `neondb_owner` de `test-j27` régénéré. **Celui de `production` n'a pas été changé** et provient de la même origine que l'ancien mot de passe de test : à régénérer par le propriétaire (console Neon), puis mettre à jour les consommateurs.
- Scan : aucun secret dans le dépôt (`git grep npg_` → seulement le motif du test statique).

## Ordre d'exécution (après autorisation explicite)
1. Annoncer le gel : pas de modification de date/véhicule/chauffeur sur voyages planifiés.
2. Vérifier `sha256sum` du delta = valeur ci-dessus ; CI de la PR #34 verte sur le SHA final.
3. Sauvegarde : `create_branch` `backup-pre-j27` (parent `production`) ; vérifier l'état `ready`.
4. Contrôles avant (lecture seule) : requête de `docs/DEPLOY_J27.md` ; attendre docs=1, conflits=0/0.
5. Appliquer `j27_delta_prod.sql` en **une transaction** (`begin … commit` ; `run_sql_transaction`). Arrêt immédiat à la première erreur (rollback automatique).
6. `update_data_api` (`br-jolly-mouse-bdfo7gvu`, `neondb`) ; attendre ~8 s.
7. Smoke SQL : présence des triggers `trp_trips_assign_guard`, `trp_trips_nodelete_docs` ; FK `RESTRICT` ; `has_function_privilege('anon', …)` = false ; transaction annulée : insertion avec chauffeur sans visite refusée.
8. Contrôles après : mêmes comptes qu'à l'étape 4 ; ouvrir `transport/` en production (Missions, Flotte).
9. Anomalie à n'importe quelle étape : arrêt, aucune correction à chaud ; retour arrière (voir `docs/RAPPORT_J27.md`).
