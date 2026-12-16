\set ON_ERROR_STOP off
\pset tuples_only on
create or replace function pg_temp.chk(c boolean, m text, detail text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, detail; end if; end $$;
-- 1. RLS partout
select pg_temp.chk(count(*) = 0, 'RLS activée sur toutes les tables public', string_agg(relname, ',')) from pg_class c where relnamespace = 'public'::regnamespace and relkind = 'r' and not relrowsecurity;
-- 2. Tables multi-tenant : au moins une politique qui référence le tenant ou le périmètre
select pg_temp.chk(count(*) = 0, 'toute table avec tenant_id a une politique liée au tenant', string_agg(c.relname, ',')) from pg_class c
 where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
   and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'tenant_id' and not a.attisdropped)
   and c.relname not in ('notifications','acct_counters') -- notifications : politique par utilisateur ; acct_counters : interne, RPC uniquement (aucune politique = refus)
   and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and coalesce(p.qual, '') || coalesce(p.with_check, '') ~* '(auth_tenant|has_module|in_scope|scope_all|acct_can|crm_can_touch|tenant_id|my_employee|can_read_doc)');
-- 3. Aucune politique pour anon / public
select pg_temp.chk(count(*) = 0, 'aucune politique pour anon/public', string_agg(tablename || '.' || policyname, ',')) from pg_policies where schemaname = 'public' and ('anon' = any(roles) or 'public' = any(roles));
-- 4. SECURITY DEFINER : search_path figé
select pg_temp.chk(count(*) = 0, 'toute fonction SECURITY DEFINER fige search_path', string_agg(proname, ',')) from pg_proc
 where pronamespace = 'public'::regnamespace and prosecdef and not exists (select 1 from unnest(coalesce(proconfig, '{}')) x where x like 'search_path=%');
-- 5. anon n'exécute aucune fonction SECURITY DEFINER sensible
select pg_temp.chk(count(*) = 0, 'anon sans EXECUTE sur les RPC SECURITY DEFINER', string_agg(proname, ',')) from pg_proc
 where pronamespace = 'public'::regnamespace and prosecdef and has_function_privilege('anon', oid, 'execute')
   and proname !~ '^(auth_|has_|role_rank|acct_can|scope_all|auth_scope|has_perm|btp_in_scope|trp_in_scope|trp_vehicle_in_scope|fro_in_scope|fro_equipment_in_scope|crm_can_touch|my_employee|can_read_doc|immo_)';
-- 6. Fonctions internes non exécutables par authenticated
select pg_temp.chk(count(*) = 0, 'fonctions internes (triggers, gate, audit) non exécutables par authenticated', string_agg(proname, ',')) from pg_proc
 where pronamespace = 'public'::regnamespace and proname in ('scope_guard','audit_immutable','audit_clean','gate_approval','op_fingerprint','seed_job_profiles','access_target_check','access_snapshot','audit_row') and has_function_privilege('authenticated', oid, 'execute');
-- 7. Privilèges de colonnes
select pg_temp.chk(not has_column_privilege('authenticated', 'public.profiles', 'role', 'update') and not has_column_privilege('authenticated', 'public.profiles', 'active', 'update') and not has_column_privilege('authenticated', 'public.profiles', 'tenant_id', 'update'), 'profiles : role/active/tenant_id non modifiables');
select pg_temp.chk(has_column_privilege('authenticated', 'public.profiles', 'full_name', 'update'), 'profiles : full_name modifiable');
select pg_temp.chk(not has_table_privilege('authenticated', 'public.user_modules', 'insert') and not has_table_privilege('authenticated', 'public.user_modules', 'update') and not has_table_privilege('authenticated', 'public.user_modules', 'delete'), 'user_modules : écriture directe interdite');
select pg_temp.chk(not has_table_privilege('authenticated', 'public.audit_log', 'insert') and not has_table_privilege('authenticated', 'public.audit_log', 'update') and not has_table_privilege('authenticated', 'public.audit_log', 'delete'), 'audit_log : écriture interdite');
select pg_temp.chk(not has_table_privilege('authenticated', 'public.acct_entries', 'insert') and not has_table_privilege('authenticated', 'public.acct_entries', 'update') and not has_table_privilege('authenticated', 'public.acct_entries', 'delete'), 'écritures comptables : écriture directe interdite');
select pg_temp.chk(not has_table_privilege('authenticated', 'public.acct_lines', 'insert') and not has_table_privilege('authenticated', 'public.acct_lines', 'update') and not has_table_privilege('authenticated', 'public.acct_lines', 'delete'), 'lignes comptables : écriture directe interdite');
-- 8. Journal non modifiable
select pg_temp.chk(exists (select 1 from pg_trigger where tgrelid = 'public.audit_log'::regclass and tgname = 'audit_log_no_update'), 'trigger audit_log_no_update présent');
-- 9. Aucun TRUNCATE/TRIGGER/REFERENCES pour les rôles API
select pg_temp.chk(count(*) = 0, 'aucun privilège TRUNCATE/TRIGGER/REFERENCES pour anon/authenticated', string_agg(distinct table_name, ',')) from information_schema.role_table_grants where table_schema = 'public' and grantee in ('anon', 'authenticated') and privilege_type in ('TRUNCATE', 'TRIGGER', 'REFERENCES');
-- 10. Audit présent sur les tables sensibles
select pg_temp.chk(count(*) = 0, 'audit_row sur les tables sensibles', string_agg(t, ',')) from unnest(array['parties','acct_invoices','acct_bills','acct_payments','acct_entries','approvals','btp_projects','btp_expenses','btp_situations','btp_subcontracts','mat_products','mat_movements','trp_trips','fro_interventions']) t
 where not exists (select 1 from pg_trigger g where g.tgrelid = ('public.' || t)::regclass and g.tgfoid = 'public.audit_row'::regproc);
-- 11. Les 7 pôles
select pg_temp.chk((select count(*) from public.modules where code in ('btp','immo','transport','engins','materiaux','soudure','froid')) = 7, '7 pôles présents dans modules');
select pg_temp.chk((select count(*) from pg_tables where schemaname = 'public') >= 79, 'au moins 79 tables (non-régression du périmètre)', (select count(*)::text from pg_tables where schemaname = 'public'));
select pg_temp.chk(not exists (select 1 from pg_policies where schemaname='public' and tablename='acct_counters') and (select relrowsecurity from pg_class where oid='public.acct_counters'::regclass), 'acct_counters : RLS sans politique (refus total)');
