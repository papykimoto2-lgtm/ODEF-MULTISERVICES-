# Neon (PostgreSQL 18) — préparation

Projet « ODEF MULTISERVICE » : schéma chargé (97 tables, 178 politiques RLS, 167 fonctions ; aucune table sans RLS, aucun RPC sensible exécutable par `anon`).

1. `neon/01_platform_neon.sql` : rôles `anon`/`authenticated`/`service_role`, `auth.uid()` lu dans `request.jwt.claims`, stubs `storage`.
2. `supabase/dist/all_0001_0013.sql` : migrations.
3. Chargement : `neon/load.mjs` (WebSocket ; fonctionne derrière un proxy HTTPS).

## Reste à faire pour utiliser Neon comme backend
- Activer la **Data API** (PostgREST) et **Neon Auth** ; vérifier que le JWT expose `sub` (→ `auth.uid()`) et `role = authenticated`.
- Remplacer `supabase-js` dans `js/app.js` par un client PostgREST + Better Auth (appels `from()`/`rpc()` identiques).
- Créer le tenant : `supabase/seed_tenant.sql` (remplacer `:uid` par l'id de l'utilisateur Neon Auth, table `auth.users` à alimenter ou à remplacer).
- Documents (Storage) : non portés ; prévoir stockage objet Neon ou S3.
- Jamais d'URL de connexion ni de mot de passe dans le dépôt ou le frontend.
