# Tests & CI (J13)

| Commande | Portée |
|---|---|
| `npm test` | Statique + unitaire Node (zéro dépendance) : secrets, CSP, en-têtes, `sw.js`, dist==migrations, RLS par table, façade `backend.js` (jeton, refus), anti-injection CSV |
| `PGHOST=… PGUSER=… npm run test:sql` | 4 suites SQL sur BD fraîche (superuser requis) : t14 BTP v2 (≥35), t15 profils/périmètre (≥29), t16 traçabilité (≥33), t17 sécurité schéma (≥18). Échec si `FAIL`, `ERROR` ou seuil non atteint |
| `npm run test:neon` | Smoke Neon (24 assertions) ; ignoré sans variables `AUTH REST A_EMAIL A_PW A_TENANT B_EMAIL B_PW B_TENANT` |

CI (`.github/workflows/ci.yml`) : `static`, `sql` (Postgres 16), `neon-smoke` (manuel, environnement `neon-test`, secrets GitHub). Permissions `contents: read`.
Aucun secret dans le dépôt : comptes de test Neon fournis via secrets uniquement.

## Migration 0014
Audit `audit_row` (avant/après) sur BTP, phases, grand livre (écritures, journaux exclus : pas de colonne `id`), exercices, mouvements de stock. Remplace `btp_audit`. **Non appliquée sur Neon** tant que non validée.
