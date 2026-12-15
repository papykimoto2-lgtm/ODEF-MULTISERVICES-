# Audit ImmoSuite ERP (préalable §5.1)
Source : dépôt `immosuite-erp`, commit `de7cc99`. Audit statique, lecture seule.

## Constats
| # | Constat | Gravité | Conséquence pour le HUB |
|---|---|---|---|
| 1 | Monolithe `index.html` : 8 Mo, 122 427 lignes, ~60 pages (`page-*`) | Moyenne | Ne pas refactorer. Intégrer par lien/iframe, pas par fusion de code |
| 2 | Données : IndexedDB local d'abord + synchro REST générique `rest/v1/<table>` | Info | Tables cloud préfixées `pi_*`. Le HUB lit des vues d'agrégats, jamais les tables brutes |
| 3 | Auth propre `pi_users` (PBKDF2 / SHA-256 côté client), pas Supabase Auth | Haute | Pas de SSO natif. Pont SSO à construire (Edge Function) — §2.1 « sans nouvelle authentification » |
| 4 | URL + clé anon d'un projet Supabase **codées en dur** (projet SANIX) | Haute | **Interdit pour ODEF** : reconfigurer sur le projet ODEF avant tout déploiement. Isolation stricte entre clients |
| 5 | 1 647 `innerHTML`, aucune CSP | Haute | Risque XSS. Durcir : échapper les entrées, ajouter CSP progressive |
| 6 | Clé API IA stockée en `localStorage` (`ia_anthropic_key`) | Haute | Déplacer vers Edge Function (secret serveur) |
| 7 | Dépendances CDN non épinglées (`supabase-js@2`) | Moyenne | Épingler/vendoriser (fait dans le HUB : `vendor/`) |
| 8 | Fichiers parasites : `portail-unique.html200`, `…FG`, `…XX`, `www`, `index (1).ts` | Faible | Nettoyer dans le dépôt ImmoSuite |
| 9 | Chevauchement fonctionnel : stock, achats, fournisseurs, RH/paie, compta, trésorerie/caisse, CRM, validations déjà présents | Info | Ne pas dupliquer (§5.2). Services transverses du HUB = nouvelle source de vérité ODEF ; ImmoSuite ne garde que le métier immobilier |

## Stratégie d'intégration retenue
1. **Phase A — Lien** : tuile Immobilier du HUB ouvre ImmoSuite (URL configurable par tenant).
2. **Phase B — Indicateurs** : vues SQL `immo_kpi_*` (CA, encaissements, créances, biens dispos, contrats actifs) lues par le cockpit.
3. **Phase C — SSO** : Edge Function `sso-immosuite` : session HUB → jeton court signé → `pi_users` (voir `patch-edge-function-portal-login.js`).
4. **Phase D — Services partagés** : clients/fournisseurs/compta ODEF centralisés dans le HUB, ImmoSuite consomme via RPC.

## Prérequis avant Phase B
- Accès au schéma `pi_*` du projet ImmoSuite (export SQL) pour écrire les vues.
- Décision : ImmoSuite ODEF dans le **même** projet Supabase que le HUB (recommandé : vues directes) ou séparé (API).
