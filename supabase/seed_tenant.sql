-- À exécuter UNE fois (SQL editor, rôle postgres) après création du 1er utilisateur Auth.
-- Remplacer :uid par l'UUID de l'utilisateur (Auth > Users).
with t as (
  insert into public.tenants (name, slug) values ('ODEF Multiservices','odef') returning id
), m as (
  insert into public.tenant_modules (tenant_id, module_code)
  select t.id, code from t, public.modules returning tenant_id
)
insert into public.profiles (id, tenant_id, full_name, role)
select ':uid'::uuid, id, 'Administrateur', 'owner' from t;

-- Règles de validation par défaut (paramétrables ensuite dans l'application)
select public.seed_default_rules(id) from public.tenants where slug = 'odef';

-- Catalogue matériaux initial
select public.seed_materiaux_catalog(id) from public.tenants where slug = 'odef';

-- Comptabilité (plan SYSCOHADA socle, journaux, exercice courant, caisse/banque)
select public.seed_compta(id) from public.tenants where slug = 'odef';

-- CRM : pipeline commercial par défaut (9 étapes, configurables ensuite)
select public.seed_crm(id) from public.tenants where slug = 'odef';

-- Profils de poste (17 profils types)
select public.seed_job_profiles(id) from public.tenants where slug = 'odef';
