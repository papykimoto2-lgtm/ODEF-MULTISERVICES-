# Neon (PostgreSQL 18) — backend opérationnel

Projet « ODEF MULTISERVICE » (`dawn-poetry-08576747`, branche `production`) : schéma 0001→0013, **Data API** (PostgREST) et **Neon Auth** (Better Auth) actifs. Vérifié de bout en bout (connexion navigateur, RLS, RPC, audit).

## Architecture
- Auth : Neon Auth → JWT (`sub` = id utilisateur, `role = authenticated`) → Data API → `auth.uid()` (pg_session_jwt) → RLS identique à Supabase.
- Front : `js/backend.js` (Neon si `NEON_AUTH_URL` + `NEON_DATA_API_URL` renseignés dans `js/config.js`, sinon Supabase). Client PostgREST embarqué (`vendor/postgrest.js`). Aucune clé secrète côté client.
- Compat : `neon/01_platform_neon.sql` (rôles `anon`/`service_role` factices, stubs `storage`). Le chargeur `neon/load.mjs` retire la clé étrangère `profiles.id → auth.users` (non lisible sur Neon).
- Rôles Data API : `authenticated` (créé par Neon), `anonymous` (aucun accès). Pas de « default grants » Neon : les `revoke`/`grant` des migrations font foi.

## Chargement / rechargement
`NEON_URL=… node neon/load.mjs neon/01_platform_neon.sql supabase/dist/all_0001_0029.sql` (Data API activée **avant** : elle crée le rôle `authenticated`).

## Premier administrateur
1. Créer le compte (Neon Auth : `POST …/auth/sign-up/email`, ou console Neon → Auth).
2. `supabase/seed_tenant.sql` avec `:uid` = id de l'utilisateur (`select id from neon_auth."user"`).
3. Les autres comptes : créés dans Neon Auth, puis profil via les RPC d'accès (J11).

## Limites connues
- Documents (Storage) et SSO ImmoSuite (Edge Function) : non portés (message « non disponible »).
- Cookie de session Neon Auth `SameSite=None; Partitioned` : Safari (cookies tiers) peut refuser la connexion depuis un domaine distinct.
- Origines autorisées : `allow_localhost` + `https://odef-multiservices-.vercel.app`. Ajouter le domaine de production réel.
- Pas de clé étrangère `profiles → utilisateurs` : suppression d'un compte = `set_user_active(false)`.
- Jamais d'URL de connexion ni de mot de passe dans le dépôt.
