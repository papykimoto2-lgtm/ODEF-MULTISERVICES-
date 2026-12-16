# Déploiement J27 sur Neon `production` — NON EXÉCUTÉ

État (2026-12-16) : `production` porte 0020–0022 d'avant audit. Branche `test-j27` porte le delta. Snapshot `avant-j27-production`.
Décision : `production` inchangée jusqu'à validation complète.

## Contrôles lecture seule (production, avant déploiement)
```sql
select (select count(*) from trp_trip_docs) docs, (select count(*) from trp_trip_crew) crew,
 (select count(*) from (select vehicle_id, trip_date from trp_trips where status in ('planifie','en_cours') group by 1,2 having count(*)>1) x) conflits_vehicule,
 (select count(*) from (select driver_id, trip_date from trp_trips where driver_id is not null and status in ('planifie','en_cours') group by 1,2 having count(*)>1) x) conflits_chauffeur,
 (select count(*) from trp_drivers where licence_expiry is null or medical_expiry is null) chauffeurs_sans_habilitation;
```
Relevé du 2026-12-16 : docs 1, crew 0, voyages 1 (actif), conflits 0/0, chauffeurs sans habilitation 1 (données de test E2E).
Effet du delta : FK docs CASCADE → RESTRICT (le voyage portant 1 document ne sera plus supprimable) ; chauffeurs sans permis/visite non affectables tant que leur fiche n'est pas complétée.

## Conditions
1. CI verte sur le SHA final de la PR #34 (vert sur `1aa8c86`).
2. `supabase/deploy/j27_delta_prod.sql` : transactionnel et rejouable ; à rejouer sur `test-j27`.
3. Snapshot vérifié + restauration testée sur une branche.
4. Tests droits anon / authenticated / manager.
5. Concurrence 2 sessions sur un hôte autorisé (hors réseau de cette session).
6. Pas de modification de date/véhicule/chauffeur sur voyages planifiés pendant la fenêtre.
7. Accord explicite pour appliquer.

## Après migration
`update_data_api` sur `production`, smoke SQL, relecture des contrôles ci-dessus.
