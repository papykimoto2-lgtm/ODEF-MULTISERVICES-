# ODEF Multiservices — ERP Hub
Hub multi-modules : BTP, Immobilier, Transport, Engins, Matériaux, Soudure, Froid.
Stack : HTML/CSS/JS ES modules, Supabase (Auth, Postgres, RLS), PWA, Vercel.

## Mise en service
1. Créer projet Supabase dédié (jamais partagé avec un autre client).
2. Exécuter `supabase/migrations/0001_core_hub.sql`.
3. Auth > créer 1er utilisateur ; exécuter `supabase/seed_tenant.sql` avec son UUID.
4. Renseigner `js/config.js` (URL + clé **anon** uniquement).
5. Déployer sur Vercel.

## Ajouter un module
`js/modules.js` (entrée) + `insert into public.modules` + tables préfixées `<code>_` avec RLS `tenant_id = auth_tenant() and has_module('<code>')`.
