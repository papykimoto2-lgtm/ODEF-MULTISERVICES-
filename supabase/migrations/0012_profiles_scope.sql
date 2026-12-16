-- J11 : profils métier (17, extensibles), permissions par module/opération, périmètre des données (chantiers, missions, interventions).
-- Corrige aussi une élévation de privilèges : un administrateur pouvait modifier directement role/active (y compris se promouvoir propriétaire).
-- Le rôle hiérarchique (owner/admin/manager/user) reste le niveau de responsabilité ; le profil métier fournit modules, périmètre et permissions.

-- ===================== Profils métier =====================
create table public.job_profiles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (code ~ '^[a-z][a-z0-9_]{1,40}$'),
  label text not null check (length(label) between 2 and 80),
  description text check (length(description) <= 300),
  base_role text not null default 'user' check (base_role in ('admin','manager','user')),
  data_scope text not null default 'all' check (data_scope in ('all','assigned')),
  perms text[] not null default '{}' check (perms <@ array['compta.write']),
  is_system boolean not null default false, active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, code), unique (id, tenant_id)
);
create table public.job_profile_modules (
  tenant_id uuid not null, profile_id uuid not null, module_code text not null references public.modules(code),
  level text not null check (level in ('read','write','admin')),
  primary key (profile_id, module_code),
  foreign key (profile_id, tenant_id) references public.job_profiles(id, tenant_id) on delete cascade
);
alter table public.profiles add column job_profile_id uuid references public.job_profiles(id) on delete set null,
  add column data_scope text not null default 'all' check (data_scope in ('all','assigned'));

-- ===================== Aides d'autorisation =====================
create function public.auth_scope() returns text language sql stable security definer set search_path = '' as $$
  select data_scope from public.profiles where id = auth.uid() and active $$;
create function public.scope_all() returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(public.auth_scope(), 'all') = 'all' $$;
create function public.has_perm(p_perm text) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles p join public.job_profiles j on j.id = p.job_profile_id where p.id = auth.uid() and p.active and p_perm = any (j.perms)) $$;

-- Un compte à périmètre restreint n'accède qu'aux modules qui savent le filtrer (btp, transport, froid)
create or replace function public.has_module(m text, need text default 'read') returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles p
    join public.tenant_modules tm on tm.tenant_id = p.tenant_id and tm.module_code = m and tm.enabled
    left join public.user_modules um on um.user_id = p.id and um.module_code = m
    where p.id = auth.uid() and p.active
      and (p.data_scope = 'all' or m in ('btp','transport','froid'))
      and (p.role in ('owner','admin')
        or case need
             when 'read'  then um.level in ('read','write','admin')
             when 'write' then um.level in ('write','admin')
             else um.level = 'admin' end)
  )
$$;
-- Comptabilité : lecture rang >= 2 ; écriture rang >= 3 ou permission « compta.write » (comptable)
create or replace function public.acct_can(need text default 'read') returns boolean language sql stable security definer set search_path = '' as $$
  select public.auth_tenant() is not null and (
    public.role_rank(public.auth_role()) >= case need when 'read' then 2 else 3 end
    or (need <> 'read' and public.role_rank(public.auth_role()) >= 2 and public.has_perm('compta.write'))) $$;

-- ===================== Affectations =====================
create table public.btp_project_members (
  tenant_id uuid not null, project_id uuid not null, user_id uuid not null references public.profiles(id) on delete cascade,
  added_by uuid default auth.uid(), created_at timestamptz not null default now(),
  primary key (project_id, user_id),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade
);
alter table public.trp_drivers add column user_id uuid references public.profiles(id);
create unique index on public.trp_drivers (user_id) where user_id is not null;
alter table public.fro_interventions add column technician_id uuid references public.profiles(id);
create index on public.fro_interventions (technician_id) where technician_id is not null;

create function public.btp_in_scope(p_project uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_all() or exists (select 1 from public.btp_project_members where project_id = p_project and user_id = auth.uid()) $$;
create function public.trp_in_scope(p_trip uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_all() or exists (select 1 from public.trp_trips t join public.trp_drivers d on d.id = t.driver_id where t.id = p_trip and d.user_id = auth.uid()) $$;
create function public.trp_vehicle_in_scope(p_vehicle uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_all() or exists (select 1 from public.trp_trips t join public.trp_drivers d on d.id = t.driver_id where t.vehicle_id = p_vehicle and d.user_id = auth.uid()) $$;
create function public.fro_in_scope(p_inter uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_all() or exists (select 1 from public.fro_interventions where id = p_inter and technician_id = auth.uid()) $$;
create function public.fro_equipment_in_scope(p_equipment uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.scope_all() or exists (select 1 from public.fro_interventions where equipment_id = p_equipment and technician_id = auth.uid()) $$;

-- ===================== Lecture : périmètre =====================
do $$
declare r record;
begin
  for r in select * from (values
    ('btp_projects',      'btp',       'public.btp_in_scope(id)'),
    ('btp_phases',        'btp',       'public.btp_in_scope(project_id)'),
    ('btp_expenses',      'btp',       'public.btp_in_scope(project_id)'),
    ('btp_site_log',      'btp',       'public.btp_in_scope(project_id)'),
    ('btp_reserves',      'btp',       'public.btp_in_scope(project_id)'),
    ('btp_quotes',        'btp',       'public.scope_all()'),
    ('btp_quote_lines',   'btp',       'public.scope_all()'),
    ('btp_situations',    'btp',       'public.scope_all()'),
    ('btp_situation_lines','btp',      'public.scope_all()'),
    ('btp_subcontracts',  'btp',       'public.scope_all()'),
    ('btp_sub_payments',  'btp',       'public.scope_all()'),
    ('trp_trips',         'transport', 'public.trp_in_scope(id)'),
    ('trp_costs',         'transport', 'public.trp_vehicle_in_scope(vehicle_id)'),
    ('trp_vehicles',      'transport', 'public.trp_vehicle_in_scope(id)'),
    ('trp_drivers',       'transport', '(public.scope_all() or user_id = auth.uid())'),
    ('fro_interventions', 'froid',     'public.fro_in_scope(id)'),
    ('fro_parts',         'froid',     'public.fro_in_scope(intervention_id)'),
    ('fro_equipment',     'froid',     'public.fro_equipment_in_scope(id)'),
    ('fro_contracts',     'froid',     'public.scope_all()')) v(t, m, c) loop
    execute format('drop policy %I on public.%I', r.t || '_s', r.t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L) and %s)', r.t || '_s', r.t, r.m, r.c);
  end loop;
end $$;
drop policy parties_s on public.parties;
create policy parties_s on public.parties for select to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module() and public.scope_all());

-- ===================== Écriture : périmètre (couvre aussi les procédures SECURITY DEFINER) =====================
create function public.scope_guard() returns trigger language plpgsql as $$
declare v jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end; ok boolean; allowed text[];
begin
  if not public.scope_all() then
    ok := case tg_table_name
      when 'btp_phases' then public.btp_in_scope((v->>'project_id')::uuid)
      when 'btp_expenses' then public.btp_in_scope((v->>'project_id')::uuid)
      when 'btp_site_log' then public.btp_in_scope((v->>'project_id')::uuid)
      when 'btp_reserves' then public.btp_in_scope((v->>'project_id')::uuid)
      when 'trp_trips' then public.trp_in_scope((v->>'id')::uuid)
      when 'trp_vehicles' then public.trp_vehicle_in_scope((v->>'id')::uuid)
      when 'trp_costs' then public.trp_vehicle_in_scope((v->>'vehicle_id')::uuid)
      when 'fro_interventions' then public.fro_in_scope((v->>'id')::uuid)
      when 'fro_parts' then public.fro_in_scope((v->>'intervention_id')::uuid)
      else false end;
    if not coalesce(ok, false) then raise exception 'opération hors de votre périmètre'; end if;
    -- Colonnes modifiables dans le périmètre (le reste : responsables)
    if tg_op = 'UPDATE' then
      allowed := case tg_table_name
        when 'trp_trips' then array['status','delivered_at','km','fuel_cost','other_cost','delivery_number','notes']
        when 'trp_vehicles' then array['status']
        when 'fro_interventions' then array['status','labor_amount','coverage','done_at','report']
        when 'btp_phases' then array['progress'] end;
      if allowed is not null and exists (select 1 from jsonb_each(v) n where n.value is distinct from (to_jsonb(old) -> n.key) and n.key <> all (allowed)) then
        raise exception 'champ non modifiable dans votre périmètre';
      end if;
    end if;
    -- Saisies propres : on ne corrige que ce qu'on a créé
    if tg_op in ('UPDATE','DELETE') and tg_table_name in ('btp_expenses','btp_site_log','trp_costs') and (to_jsonb(old)->>'created_by')::uuid is distinct from auth.uid() then
      raise exception 'seule votre propre saisie est modifiable';
    end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
do $$
declare t text;
begin
  foreach t in array array['btp_projects','btp_phases','btp_expenses','btp_site_log','btp_reserves','btp_quotes','btp_situations','btp_situation_lines','btp_subcontracts','btp_sub_payments',
                           'trp_trips','trp_costs','trp_vehicles','trp_drivers','fro_interventions','fro_parts','fro_equipment','fro_contracts'] loop
    execute format('create trigger %I before insert or update or delete on public.%I for each row execute function public.scope_guard()', 'scope_' || t, t);
  end loop;
end $$;

-- Affectation d'un utilisateur : seul un responsable, jamais le titulaire du périmètre lui-même
create function public.btp_set_member(p_project uuid, p_user uuid, p_on boolean) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  perform 1 from public.btp_projects where id = p_project and tenant_id = t; if not found then raise exception 'chantier introuvable'; end if;
  perform 1 from public.profiles where id = p_user and tenant_id = t and active; if not found then raise exception 'utilisateur introuvable'; end if;
  if p_on then insert into public.btp_project_members (tenant_id, project_id, user_id) values (t, p_project, p_user) on conflict do nothing;
  else delete from public.btp_project_members where project_id = p_project and user_id = p_user and tenant_id = t; end if;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, meta)
  values (t, auth.uid(), 'ASSIGN', 'btp', 'btp_project_members', p_project::text, jsonb_build_object('user', p_user, 'on', p_on));
end $$;
create function public.trp_link_driver(p_driver uuid, p_user uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 2 or not public.has_module('transport','write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if p_user is not null then perform 1 from public.profiles where id = p_user and tenant_id = t and active; if not found then raise exception 'utilisateur introuvable'; end if; end if;
  update public.trp_drivers set user_id = p_user where id = p_driver and tenant_id = t; if not found then raise exception 'chauffeur introuvable'; end if;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, meta)
  values (t, auth.uid(), 'ASSIGN', 'transport', 'trp_drivers', p_driver::text, jsonb_build_object('user', p_user));
end $$;
create function public.fro_assign_technician(p_intervention uuid, p_user uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 2 or not public.has_module('froid','write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if p_user is not null then perform 1 from public.profiles where id = p_user and tenant_id = t and active; if not found then raise exception 'utilisateur introuvable'; end if; end if;
  update public.fro_interventions set technician_id = p_user where id = p_intervention and tenant_id = t and status in ('planifie','en_cours'); if not found then raise exception 'intervention introuvable ou clôturée'; end if;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, meta)
  values (t, auth.uid(), 'ASSIGN', 'froid', 'fro_interventions', p_intervention::text, jsonb_build_object('user', p_user));
end $$;
-- user_id / technician_id ne se modifient que par ces procédures
revoke update (user_id) on public.trp_drivers from authenticated;
revoke insert (user_id) on public.trp_drivers from authenticated;
revoke insert (technician_id) on public.fro_interventions from authenticated;
alter table public.btp_project_members enable row level security;
create policy btp_members_s on public.btp_project_members for select to authenticated
  using (tenant_id = public.auth_tenant() and public.has_module('btp') and (user_id = auth.uid() or public.auth_rank() >= 2));
revoke all on public.btp_project_members from anon; revoke insert, update, delete on public.btp_project_members from authenticated;

-- ===================== Gestion des profils et des accès =====================
alter table public.job_profiles enable row level security; alter table public.job_profile_modules enable row level security;
create policy job_profiles_s on public.job_profiles for select to authenticated using (tenant_id = public.auth_tenant());
create policy job_profile_modules_s on public.job_profile_modules for select to authenticated using (tenant_id = public.auth_tenant());
revoke all on public.job_profiles, public.job_profile_modules from anon;
revoke insert, update, delete on public.job_profiles, public.job_profile_modules from authenticated;

-- Rôle/état/modules ne se modifient plus directement
-- (le REVOKE colonne de 0001 est sans effet quand le privilège UPDATE de table est accordé par défaut : on retire la table, puis on ré-accorde le seul nom d'affichage)
revoke update on public.profiles from authenticated;
grant update (full_name) on public.profiles to authenticated;
revoke insert, update, delete on public.user_modules from authenticated;

create function public.seed_job_profiles(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
declare r record; v_id uuid; m record;
begin
  for r in select * from (values
    ('admin_general',  'Administrateur général',                 'admin',   'all',      '{}'::text[],            '{"btp":"admin","immo":"admin","transport":"admin","engins":"admin","materiaux":"admin","soudure":"admin","froid":"admin"}'::jsonb),
    ('dg',             'Directeur général',                      'admin',   'all',      '{}',                    '{"btp":"read","immo":"read","transport":"read","engins":"read","materiaux":"read","soudure":"read","froid":"read"}'),
    ('daf',            'Directeur administratif et financier',   'admin',   'all',      '{}',                    '{"btp":"read","immo":"read","transport":"read","engins":"read","materiaux":"read","soudure":"read","froid":"read"}'),
    ('resp_commercial','Responsable commercial',                 'manager', 'all',      '{}',                    '{"btp":"read","immo":"read","transport":"read","engins":"read","materiaux":"read","soudure":"read","froid":"read"}'),
    ('resp_btp',       'Responsable BTP',                        'manager', 'all',      '{}',                    '{"btp":"admin","engins":"read","materiaux":"read"}'),
    ('resp_immo',      'Responsable immobilier',                 'manager', 'all',      '{}',                    '{"immo":"admin"}'),
    ('resp_transport', 'Responsable transport',                  'manager', 'all',      '{}',                    '{"transport":"admin","engins":"read"}'),
    ('resp_engins',    'Responsable location d''engins',         'manager', 'all',      '{}',                    '{"engins":"admin","transport":"read"}'),
    ('resp_materiaux', 'Responsable matériaux',                  'manager', 'all',      '{}',                    '{"materiaux":"admin"}'),
    ('resp_soudure',   'Responsable fabrication métallique',     'manager', 'all',      '{}',                    '{"soudure":"admin","materiaux":"read"}'),
    ('resp_froid',     'Responsable froid et climatisation',     'manager', 'all',      '{}',                    '{"froid":"admin","materiaux":"read"}'),
    ('comptable',      'Comptable',                              'manager', 'all',      '{compta.write}',        '{}'),
    ('gest_stock',     'Gestionnaire de stock',                  'user',    'all',      '{}',                    '{"materiaux":"write"}'),
    ('chauffeur',      'Chauffeur',                              'user',    'assigned', '{}',                    '{"transport":"write"}'),
    ('technicien',     'Technicien',                             'user',    'assigned', '{}',                    '{"froid":"write"}'),
    ('chef_chantier',  'Chef de chantier',                       'user',    'assigned', '{}',                    '{"btp":"write"}'),
    ('commercial',     'Commercial',                             'user',    'all',      '{}',                    '{"btp":"read","materiaux":"read"}')) v(code, label, base_role, scope, perms, mods) loop
    insert into public.job_profiles (tenant_id, code, label, base_role, data_scope, perms, is_system) values (p_tenant, r.code, r.label, r.base_role, r.scope, r.perms, true)
    on conflict (tenant_id, code) do nothing returning id into v_id;
    if v_id is not null then
      for m in select key, value #>> '{}' as lvl from jsonb_each(r.mods) loop
        insert into public.job_profile_modules (tenant_id, profile_id, module_code, level) values (p_tenant, v_id, m.key, m.lvl);
      end loop;
    end if;
    v_id := null;
  end loop;
end $$;

-- Création / modification d'un profil (administrateur ; profil de niveau admin réservé au propriétaire)
create function public.save_job_profile(p jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := nullif(p->>'id', '')::uuid; j public.job_profiles; k text; v text; v_perms text[];
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if coalesce(p->>'base_role', '') not in ('admin','manager','user') then raise exception 'niveau hiérarchique invalide'; end if;
  if (p->>'base_role') = 'admin' and public.auth_rank() < 4 then raise exception 'niveau administrateur réservé au propriétaire'; end if;
  if coalesce(p->>'data_scope', '') not in ('all','assigned') then raise exception 'périmètre invalide'; end if;
  select coalesce(array_agg(x), '{}') into v_perms from jsonb_array_elements_text(coalesce(p->'perms', '[]')) x;
  if jsonb_typeof(coalesce(p->'modules', '{}')) <> 'object' then raise exception 'modules invalides'; end if;
  for k, v in select key, value #>> '{}' from jsonb_each(coalesce(p->'modules', '{}')) loop
    if not exists (select 1 from public.modules where code = k) or v not in ('read','write','admin') then raise exception 'module/niveau invalide : %', k; end if;
    if (p->>'data_scope') = 'assigned' and k not in ('btp','transport','froid') then raise exception 'périmètre restreint non disponible pour le module %', k; end if;
  end loop;
  if v_id is null then
    insert into public.job_profiles (tenant_id, code, label, description, base_role, data_scope, perms)
    values (t, p->>'code', p->>'label', nullif(p->>'description', ''), p->>'base_role', p->>'data_scope', v_perms) returning id into v_id;
  else
    select * into j from public.job_profiles where id = v_id and tenant_id = t for update; if not found then raise exception 'profil introuvable'; end if;
    if j.base_role = 'admin' and public.auth_rank() < 4 then raise exception 'profil de niveau administrateur réservé au propriétaire'; end if;
    update public.job_profiles set label = p->>'label', description = nullif(p->>'description', ''), base_role = p->>'base_role', data_scope = p->>'data_scope', perms = v_perms,
      active = coalesce((p->>'active')::boolean, active) where id = v_id;
    delete from public.job_profile_modules where profile_id = v_id;
  end if;
  insert into public.job_profile_modules (tenant_id, profile_id, module_code, level) select t, v_id, key, value #>> '{}' from jsonb_each(coalesce(p->'modules', '{}'));
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, meta)
  values (t, auth.uid(), 'SAVE_PROFILE', null, 'job_profiles', v_id::text, jsonb_build_object('to', p));
  return v_id;
end $$;

create function public.delete_job_profile(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); j public.job_profiles;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  select * into j from public.job_profiles where id = p_id and tenant_id = t; if not found then raise exception 'profil introuvable'; end if;
  if j.is_system then raise exception 'profil système : désactivez-le plutôt'; end if;
  if exists (select 1 from public.profiles where job_profile_id = p_id) then raise exception 'profil utilisé par des utilisateurs'; end if;
  delete from public.job_profiles where id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id, meta) values (t, auth.uid(), 'DELETE_PROFILE', 'job_profiles', p_id::text, jsonb_build_object('from', to_jsonb(j)));
end $$;

-- Contrôle commun : l'appelant peut-il agir sur cet utilisateur ?
create function public.access_target_check(p_user uuid) returns text language plpgsql stable security definer set search_path = '' as $$
declare r text;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_user = auth.uid() then raise exception 'modification de son propre accès interdite'; end if;
  select role into r from public.profiles where id = p_user and tenant_id = public.auth_tenant();
  if r is null then raise exception 'utilisateur introuvable'; end if;
  if public.role_rank(r) >= public.auth_rank() then raise exception 'niveau hiérarchique insuffisant'; end if;
  return r;
end $$;

create function public.access_snapshot(p_user uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('role', p.role, 'active', p.active, 'scope', p.data_scope, 'profile', j.code,
    'modules', coalesce((select jsonb_object_agg(module_code, level) from public.user_modules where user_id = p.id), '{}'))
  from public.profiles p left join public.job_profiles j on j.id = p.job_profile_id where p.id = p_user $$;

create function public.assign_job_profile(p_user uuid, p_profile uuid, p_reason text default null) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); j public.job_profiles; v_old jsonb;
begin
  perform public.access_target_check(p_user);
  select * into j from public.job_profiles where id = p_profile and tenant_id = t and active; if not found then raise exception 'profil introuvable ou désactivé'; end if;
  if public.role_rank(j.base_role) >= public.auth_rank() and public.auth_rank() < 4 then raise exception 'profil supérieur à votre niveau'; end if;
  v_old := public.access_snapshot(p_user);
  update public.profiles set role = j.base_role, data_scope = j.data_scope, job_profile_id = j.id where id = p_user;
  delete from public.user_modules where user_id = p_user;
  insert into public.user_modules (user_id, module_code, level)
  select p_user, m.module_code, m.level from public.job_profile_modules m join public.tenant_modules tm on tm.tenant_id = t and tm.module_code = m.module_code and tm.enabled where m.profile_id = j.id;
  if j.data_scope = 'assigned' then delete from public.user_modules where user_id = p_user and module_code not in ('btp','transport','froid'); end if;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id, meta)
  values (t, auth.uid(), 'ASSIGN_PROFILE', 'profiles', p_user::text, jsonb_build_object('from', v_old, 'to', public.access_snapshot(p_user), 'reason', left(p_reason, 300)));
end $$;

create function public.set_user_active(p_user uuid, p_active boolean, p_reason text default null) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_old jsonb;
begin
  perform public.access_target_check(p_user);
  if not p_active and (p_reason is null or length(trim(p_reason)) < 3) then raise exception 'motif obligatoire'; end if;
  v_old := public.access_snapshot(p_user);
  update public.profiles set active = p_active where id = p_user;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id, meta)
  values (t, auth.uid(), case when p_active then 'ACTIVATE_USER' else 'DEACTIVATE_USER' end, 'profiles', p_user::text, jsonb_build_object('from', v_old, 'to', public.access_snapshot(p_user), 'reason', left(p_reason, 300)));
end $$;

-- Ajustement individuel des modules (en plus du profil)
create function public.set_user_modules(p_user uuid, p_levels jsonb, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); k text; v text; v_old jsonb; v_scope text;
begin
  perform public.access_target_check(p_user);
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'motif obligatoire'; end if;
  if jsonb_typeof(p_levels) <> 'object' then raise exception 'modules invalides'; end if;
  select data_scope into v_scope from public.profiles where id = p_user;
  for k, v in select key, value #>> '{}' from jsonb_each(p_levels) loop
    if not exists (select 1 from public.tenant_modules where tenant_id = t and module_code = k and enabled) or v not in ('read','write','admin') then raise exception 'module/niveau invalide : %', k; end if;
    if v_scope = 'assigned' and k not in ('btp','transport','froid') then raise exception 'périmètre restreint : module % indisponible', k; end if;
  end loop;
  v_old := public.access_snapshot(p_user);
  delete from public.user_modules where user_id = p_user;
  insert into public.user_modules (user_id, module_code, level) select p_user, key, value #>> '{}' from jsonb_each(p_levels);
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id, meta)
  values (t, auth.uid(), 'SET_MODULES', 'profiles', p_user::text, jsonb_build_object('from', v_old, 'to', public.access_snapshot(p_user), 'reason', left(p_reason, 300)));
end $$;

create function public.my_access() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('role', p.role, 'scope', p.data_scope, 'profile', j.label, 'perms', coalesce(to_jsonb(j.perms), '[]'::jsonb))
  from public.profiles p left join public.job_profiles j on j.id = p.job_profile_id where p.id = auth.uid() and p.active $$;

create view public.user_access_view with (security_invoker = true) as
select p.id, p.tenant_id, p.full_name, p.role, p.active, p.data_scope, p.job_profile_id, j.label as profile_label,
  coalesce((select jsonb_object_agg(um.module_code, um.level) from public.user_modules um where um.user_id = p.id), '{}'::jsonb) as modules
from public.profiles p left join public.job_profiles j on j.id = p.job_profile_id;
revoke all on public.user_access_view from anon; grant select on public.user_access_view to authenticated;

create index on public.job_profiles (tenant_id);
select public.seed_job_profiles(id) from public.tenants;

revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke execute on function public.scope_guard(), public.access_target_check(uuid), public.access_snapshot(uuid), public.seed_job_profiles(uuid) from public, anon, authenticated;
revoke execute on function public.btp_set_member(uuid,uuid,boolean), public.trp_link_driver(uuid,uuid), public.fro_assign_technician(uuid,uuid), public.save_job_profile(jsonb), public.delete_job_profile(uuid),
  public.assign_job_profile(uuid,uuid,text), public.set_user_active(uuid,boolean,text), public.set_user_modules(uuid,jsonb,text), public.my_access() from public, anon;
grant execute on function public.btp_set_member(uuid,uuid,boolean), public.trp_link_driver(uuid,uuid), public.fro_assign_technician(uuid,uuid), public.save_job_profile(jsonb), public.delete_job_profile(uuid),
  public.assign_job_profile(uuid,uuid,text), public.set_user_active(uuid,boolean,text), public.set_user_modules(uuid,jsonb,text), public.my_access() to authenticated;
-- Les helpers de périmètre sont appelés par les politiques RLS (rôle authenticated)
revoke execute on function public.auth_scope(), public.scope_all(), public.has_perm(text), public.btp_in_scope(uuid), public.trp_in_scope(uuid), public.trp_vehicle_in_scope(uuid), public.fro_in_scope(uuid), public.fro_equipment_in_scope(uuid) from public, anon;
grant execute on function public.auth_scope(), public.scope_all(), public.has_perm(text), public.btp_in_scope(uuid), public.trp_in_scope(uuid), public.trp_vehicle_in_scope(uuid), public.fro_in_scope(uuid), public.fro_equipment_in_scope(uuid) to authenticated;
