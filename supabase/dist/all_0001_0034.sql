-- ODEF MULTISERVICES — noyau hub (multi-tenant, RLS, audit)
create extension if not exists pgcrypto;

create table public.tenants (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(name) between 2 and 120),
  slug text not null unique check (slug ~ '^[a-z0-9-]{3,40}$'),
  country text not null default 'CI',
  currency text not null default 'XOF',
  created_at timestamptz not null default now()
);

create table public.modules (
  code text primary key check (code ~ '^[a-z_]{2,20}$'),
  label text not null,
  icon text,
  sort smallint not null default 0
);

create table public.tenant_modules (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  module_code text not null references public.modules(code),
  enabled boolean not null default true,
  primary key (tenant_id, module_code)
);

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  full_name text check (length(full_name) <= 120),
  role text not null default 'user' check (role in ('owner','admin','manager','user')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index on public.profiles (tenant_id);

create table public.user_modules (
  user_id uuid not null references public.profiles(id) on delete cascade,
  module_code text not null references public.modules(code),
  level text not null default 'read' check (level in ('read','write','admin')),
  primary key (user_id, module_code)
);

create table public.audit_log (
  id bigint generated always as identity primary key,
  tenant_id uuid references public.tenants(id) on delete cascade,
  user_id uuid,
  action text not null,
  module_code text,
  entity text,
  entity_id text,
  meta jsonb,
  created_at timestamptz not null default now()
);
create index on public.audit_log (tenant_id, created_at desc);

-- Helpers (security definer : évitent la récursion RLS)
create function public.auth_tenant() returns uuid
language sql stable security definer set search_path = '' as $$
  select tenant_id from public.profiles where id = auth.uid() and active
$$;

create function public.auth_role() returns text
language sql stable security definer set search_path = '' as $$
  select role from public.profiles where id = auth.uid() and active
$$;

create function public.has_module(m text, need text default 'read') returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles p
    join public.tenant_modules tm on tm.tenant_id = p.tenant_id and tm.module_code = m and tm.enabled
    left join public.user_modules um on um.user_id = p.id and um.module_code = m
    where p.id = auth.uid() and p.active
      and (p.role in ('owner','admin')
        or case need
             when 'read'  then um.level in ('read','write','admin')
             when 'write' then um.level in ('write','admin')
             else um.level = 'admin' end)
  )
$$;

create function public.log_action(p_action text, p_module text default null,
  p_entity text default null, p_entity_id text default null, p_meta jsonb default null)
returns void language sql security definer set search_path = '' as $$
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, meta)
  select tenant_id, id, left(p_action, 80), p_module, p_entity, p_entity_id, p_meta
  from public.profiles where id = auth.uid() and active
$$;

create function public.set_my_name(p_name text) returns void
language sql security definer set search_path = '' as $$
  update public.profiles set full_name = left(trim(p_name), 120) where id = auth.uid()
$$;

-- RLS
alter table public.tenants        enable row level security;
alter table public.modules        enable row level security;
alter table public.tenant_modules enable row level security;
alter table public.profiles       enable row level security;
alter table public.user_modules   enable row level security;
alter table public.audit_log      enable row level security;

create policy modules_read on public.modules for select to authenticated using (true);
create policy tenants_read on public.tenants for select to authenticated using (id = public.auth_tenant());
create policy tm_read on public.tenant_modules for select to authenticated using (tenant_id = public.auth_tenant());
create policy tm_admin on public.tenant_modules for all to authenticated
  using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'))
  with check (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));

create policy profiles_read on public.profiles for select to authenticated using (tenant_id = public.auth_tenant());
create policy profiles_admin_upd on public.profiles for update to authenticated
  using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'))
  with check (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));

create policy um_read on public.user_modules for select to authenticated
  using (user_id = auth.uid() or (public.auth_role() in ('owner','admin')
    and user_id in (select id from public.profiles where tenant_id = public.auth_tenant())));
create policy um_admin on public.user_modules for all to authenticated
  using (public.auth_role() in ('owner','admin')
    and user_id in (select id from public.profiles where tenant_id = public.auth_tenant()))
  with check (public.auth_role() in ('owner','admin')
    and user_id in (select id from public.profiles where tenant_id = public.auth_tenant()));

create policy audit_read on public.audit_log for select to authenticated
  using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));

-- Moindre privilège : aucune écriture directe hors RLS/RPC
revoke all on public.audit_log from anon, authenticated;
grant select on public.audit_log to authenticated;
revoke all on public.tenants, public.modules, public.tenant_modules, public.profiles, public.user_modules from anon;
revoke insert, delete on public.profiles from authenticated;
revoke insert, update, delete on public.tenants, public.modules from authenticated;
revoke update (id, tenant_id, role, active, created_at) on public.profiles from authenticated; -- ré-accordé ci-dessous aux colonnes admin
grant update (role, active, full_name) on public.profiles to authenticated;
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;

insert into public.modules (code, label, icon, sort) values
 ('btp','BTP & Construction','🏗️',1),
 ('immo','Immobilier','🏠',2),
 ('transport','Transport & Logistique','🚛',3),
 ('engins','Location d''engins','🚜',4),
 ('materiaux','Matériaux de construction','🧱',5),
 ('soudure','Soudure & Fabrication métallique','🔧',6),
 ('froid','Froid & Climatisation','❄️',7);
-- Module BTP : chantiers, phases, dépenses, devis (débours sec x coefficient)
create table public.btp_projects (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text,
  name text not null check (length(name) between 2 and 160),
  client_name text check (length(client_name) <= 160),
  client_phone text check (length(client_phone) <= 30),
  site_address text check (length(site_address) <= 300),
  kind text not null default 'villa' check (kind in ('villa','magasin','immeuble','renovation','autre')),
  status text not null default 'devis' check (status in ('devis','en_cours','suspendu','termine','annule')),
  budget numeric(15,0) not null default 0 check (budget >= 0),
  start_date date, end_date date,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check (end_date is null or start_date is null or end_date >= start_date),
  unique (id, tenant_id), unique (tenant_id, code)
);
create index on public.btp_projects (tenant_id, created_at desc);

create table public.btp_phases (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  name text not null check (length(name) between 2 and 120),
  progress smallint not null default 0 check (progress between 0 and 100),
  sort smallint not null default 0,
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id)
);
create index on public.btp_phases (project_id);

create table public.btp_expenses (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  phase_id uuid references public.btp_phases(id) on delete set null,
  spent_on date not null default current_date,
  category text not null check (category in ('materiaux','main_oeuvre','sous_traitance','transport','engins','divers')),
  label text not null check (length(label) between 2 and 200),
  supplier text check (length(supplier) <= 160),
  amount numeric(15,0) not null check (amount > 0),
  paid boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade
);
create index on public.btp_expenses (project_id, spent_on desc);

create table public.btp_quotes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text,
  project_id uuid,
  client_name text not null check (length(client_name) between 2 and 160),
  title text check (length(title) <= 200),
  coef numeric(5,3) not null default 1.250 check (coef between 1 and 5),
  tva_rate numeric(4,2) not null default 18 check (tva_rate between 0 and 30),
  status text not null default 'brouillon' check (status in ('brouillon','envoye','accepte','refuse')),
  valid_until date,
  notes text check (length(notes) <= 2000),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id),
  unique (id, tenant_id), unique (tenant_id, number)
);
create index on public.btp_quotes (tenant_id, created_at desc);

create table public.btp_quote_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  quote_id uuid not null,
  position int not null default 0,
  designation text not null check (length(designation) between 1 and 300),
  unit text not null default 'u' check (length(unit) <= 12),
  qty numeric(14,3) not null default 1 check (qty >= 0),
  unit_cost numeric(15,2) not null default 0 check (unit_cost >= 0),
  foreign key (quote_id, tenant_id) references public.btp_quotes(id, tenant_id) on delete cascade
);
create index on public.btp_quote_lines (quote_id, position);

-- Numérotation (verrou par tenant)
create function public.btp_project_code() returns trigger language plpgsql as $$
declare n int;
begin
  if new.code is null then
    perform pg_advisory_xact_lock(hashtext(new.tenant_id::text || 'p'));
    select coalesce(max(substring(code from '(\d+)$')::int), 0) + 1 into n from public.btp_projects where tenant_id = new.tenant_id;
    new.code := 'CH-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  end if;
  return new;
end $$;
create function public.btp_quote_number() returns trigger language plpgsql as $$
declare n int;
begin
  if new.number is null then
    perform pg_advisory_xact_lock(hashtext(new.tenant_id::text || 'q'));
    select coalesce(max(substring(number from '(\d+)$')::int), 0) + 1 into n from public.btp_quotes where tenant_id = new.tenant_id;
    new.number := 'DV-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  end if;
  return new;
end $$;
create trigger btp_projects_code before insert on public.btp_projects for each row execute function public.btp_project_code();
create trigger btp_quotes_code   before insert on public.btp_quotes   for each row execute function public.btp_quote_number();

create function public.btp_default_phases() returns trigger language plpgsql as $$
begin
  insert into public.btp_phases (tenant_id, project_id, name, sort) values
    (new.tenant_id, new.id, 'Terrassement & fondations', 1),
    (new.tenant_id, new.id, 'Gros œuvre', 2),
    (new.tenant_id, new.id, 'Second œuvre', 3),
    (new.tenant_id, new.id, 'Finitions', 4);
  return new;
end $$;
create trigger btp_projects_phases after insert on public.btp_projects for each row execute function public.btp_default_phases();

-- Audit
create function public.btp_audit() returns trigger language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  r := case when tg_op = 'DELETE' then old else new end;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id)
  values (r.tenant_id, auth.uid(), tg_op, 'btp', tg_table_name, r.id::text);
  return null;
end $$;
create trigger audit_btp_projects after insert or update or delete on public.btp_projects for each row execute function public.btp_audit();
create trigger audit_btp_expenses after insert or update or delete on public.btp_expenses for each row execute function public.btp_audit();
create trigger audit_btp_quotes   after insert or update or delete on public.btp_quotes   for each row execute function public.btp_audit();

-- Vues (droits de l'appelant => RLS appliquée)
create view public.btp_project_summary with (security_invoker = true) as
select p.*, coalesce(e.spent, 0) as spent, coalesce(ph.progress, 0) as progress
from public.btp_projects p
left join (select project_id, sum(amount) spent from public.btp_expenses group by 1) e on e.project_id = p.id
left join (select project_id, round(avg(progress))::int progress from public.btp_phases group by 1) ph on ph.project_id = p.id;

create view public.btp_quote_summary with (security_invoker = true) as
select q.*, coalesce(sum(l.qty * l.unit_cost), 0) as debourse
from public.btp_quotes q left join public.btp_quote_lines l on l.quote_id = q.id
group by q.id;

-- Sauvegarde atomique d'un devis (security invoker => RLS)
create function public.btp_save_quote(p_quote jsonb, p_lines jsonb) returns uuid
language plpgsql as $$
declare v_id uuid := nullif(p_quote->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) > 500 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.btp_quotes (client_name, title, coef, tva_rate, status, valid_until, notes, project_id)
    values (p_quote->>'client_name', nullif(p_quote->>'title',''), (p_quote->>'coef')::numeric, (p_quote->>'tva_rate')::numeric,
            coalesce(p_quote->>'status','brouillon'), nullif(p_quote->>'valid_until','')::date, nullif(p_quote->>'notes',''), nullif(p_quote->>'project_id','')::uuid)
    returning id into v_id;
  else
    update public.btp_quotes set client_name = p_quote->>'client_name', title = nullif(p_quote->>'title',''),
      coef = (p_quote->>'coef')::numeric, tva_rate = (p_quote->>'tva_rate')::numeric, status = coalesce(p_quote->>'status','brouillon'),
      valid_until = nullif(p_quote->>'valid_until','')::date, notes = nullif(p_quote->>'notes',''), project_id = nullif(p_quote->>'project_id','')::uuid
    where id = v_id;
    if not found then raise exception 'devis introuvable'; end if;
    delete from public.btp_quote_lines where quote_id = v_id;
  end if;
  insert into public.btp_quote_lines (quote_id, position, designation, unit, qty, unit_cost)
  select v_id, ord, l->>'designation', coalesce(nullif(l->>'unit',''), 'u'), (l->>'qty')::numeric, (l->>'unit_cost')::numeric
  from jsonb_array_elements(p_lines) with ordinality t(l, ord);
  return v_id;
end $$;

-- RLS
do $$
declare t text;
begin
  foreach t in array array['btp_projects','btp_phases','btp_expenses','btp_quotes','btp_quote_lines'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp''))', t||'_s', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write''))', t||'_i', t);
    execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'')) with check (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write''))', t||'_u', t);
    execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp'',%L))', t||'_d', t, case when t = 'btp_projects' then 'admin' else 'write' end);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
revoke all on public.btp_project_summary, public.btp_quote_summary from anon;
grant select on public.btp_project_summary, public.btp_quote_summary to authenticated;
revoke execute on function public.btp_save_quote(jsonb, jsonb) from public, anon;
grant execute on function public.btp_save_quote(jsonb, jsonb) to authenticated;
-- J2 : services transverses — tiers, documents, notifications, validations
create function public.role_rank(r text) returns int language sql immutable as $$
  select case r when 'owner' then 4 when 'admin' then 3 when 'manager' then 2 else 1 end $$;

create function public.has_any_module(need text default 'read') returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.active and (
      p.role in ('owner','admin') or exists (
        select 1 from public.user_modules um
        join public.tenant_modules tm on tm.tenant_id = p.tenant_id and tm.module_code = um.module_code and tm.enabled
        where um.user_id = p.id and case need
          when 'read' then um.level in ('read','write','admin')
          when 'write' then um.level in ('write','admin')
          else um.level = 'admin' end))) $$;

create function public.audit_row() returns trigger language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  r := case when tg_op = 'DELETE' then old else new end;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id)
  values (r.tenant_id, auth.uid(), tg_op, nullif(tg_argv[0], ''), tg_table_name, r.id::text);
  return null;
end $$;

-- ===== Tiers partagés =====
create table public.parties (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 160),
  roles text[] not null default '{client}'
    check (cardinality(roles) between 1 and 5 and roles <@ array['client','fournisseur','prospect','employe','autre']),
  is_company boolean not null default false,
  phone text check (length(phone) <= 30),
  whatsapp text check (length(whatsapp) <= 30),
  email text check (length(email) <= 160 and (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')),
  address text check (length(address) <= 300),
  city text check (length(city) <= 80),
  tax_id text check (length(tax_id) <= 40),
  notes text check (length(notes) <= 1000),
  active boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (id, tenant_id)
);
create index on public.parties (tenant_id, lower(name));
create index on public.parties using gin (roles);

-- ===== Documents =====
create table public.documents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  module_code text references public.modules(code),
  title text not null check (length(title) between 2 and 200),
  kind text not null default 'autre' check (kind in ('contrat','devis','facture','bon','photo','rapport','plan','technique','administratif','justificatif','autre')),
  storage_path text not null unique check (storage_path !~ '\.\.'),
  mime text not null check (mime in ('application/pdf','image/jpeg','image/png','image/webp',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')),
  size_bytes int not null check (size_bytes between 1 and 10485760),
  doc_group uuid not null default gen_random_uuid(),
  version int not null default 1 check (version >= 1),
  party_id uuid references public.parties(id),
  entity text check (length(entity) <= 60),
  entity_id text check (length(entity_id) <= 60),
  uploaded_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  unique (doc_group, version)
);
create index on public.documents (tenant_id, created_at desc);
create index on public.documents (entity, entity_id);

-- ===== Notifications =====
create table public.notifications (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  title text not null, body text,
  level text not null default 'info' check (level in ('info','warn','alert')),
  link text check (link is null or link ~ '^#/[A-Za-z0-9/_-]*$'),
  module_code text,
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index on public.notifications (user_id, read_at, created_at desc);

-- ===== Validations =====
create table public.approval_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('demande_achat','depense_exceptionnelle','paiement_fournisseur','remise_commerciale','annulation_facture','ajustement_stock','transfert_financier')),
  module_code text references public.modules(code),
  threshold numeric(15,0) not null default 0 check (threshold >= 0),
  approver_role text not null check (approver_role in ('manager','admin','owner')),
  enabled boolean not null default true,
  unique nulls not distinct (tenant_id, kind, module_code, threshold)
);

create table public.approvals (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('demande_achat','depense_exceptionnelle','paiement_fournisseur','remise_commerciale','annulation_facture','ajustement_stock','transfert_financier')),
  module_code text references public.modules(code),
  entity text check (length(entity) <= 60), entity_id text check (length(entity_id) <= 60),
  title text not null check (length(title) between 2 and 200),
  amount numeric(15,0) not null default 0 check (amount >= 0),
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  required_role text check (required_role in ('manager','admin','owner')),
  requested_by uuid not null,
  decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 500),
  created_at timestamptz not null default now()
);
create index on public.approvals (tenant_id, status, created_at desc);

create function public.request_approval(p_kind text, p_module text, p_entity text, p_entity_id text, p_title text, p_amount numeric default 0)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_t uuid := public.auth_tenant(); v_rule record; v_id uuid; v_status text := 'pending'; v_req text;
begin
  if v_t is null then raise exception 'non autorisé'; end if;
  if p_module is null then
    if not public.has_any_module() then raise exception 'non autorisé'; end if;
  elsif not public.has_module(p_module) then raise exception 'module interdit'; end if;
  select * into v_rule from public.approval_rules
    where tenant_id = v_t and kind = p_kind and enabled and (module_code is null or module_code = p_module) and threshold <= coalesce(p_amount, 0)
    order by threshold desc, (module_code is not null) desc limit 1;
  if found then v_req := v_rule.approver_role;
  elsif exists (select 1 from public.approval_rules where tenant_id = v_t and kind = p_kind and enabled) then v_status := 'approved'; -- sous le plus petit seuil
  else v_req := 'admin'; end if; -- aucune règle : prudence
  insert into public.approvals (tenant_id, kind, module_code, entity, entity_id, title, amount, status, required_role, requested_by,
                                decided_by, decided_at, decision_note)
  values (v_t, p_kind, p_module, p_entity, p_entity_id, left(p_title, 200), coalesce(p_amount, 0), v_status, v_req, auth.uid(),
          case when v_status = 'approved' then auth.uid() end, case when v_status = 'approved' then now() end,
          case when v_status = 'approved' then 'Sous le seuil : validation automatique' end)
  returning id into v_id;
  if v_status = 'pending' then
    insert into public.notifications (tenant_id, user_id, title, body, level, link, module_code)
    select v_t, p.id, 'Validation requise', left(p_title, 200), 'warn', '#/s/approvals', p_module
    from public.profiles p where p.tenant_id = v_t and p.active and p.id <> auth.uid() and public.role_rank(p.role) >= public.role_rank(v_req);
  end if;
  return v_id;
end $$;

create function public.decide_approval(p_id uuid, p_approve boolean, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.approvals; v_t uuid := public.auth_tenant();
begin
  select * into a from public.approvals where id = p_id and tenant_id = v_t for update;
  if not found then raise exception 'demande introuvable'; end if;
  if a.status <> 'pending' then raise exception 'demande déjà traitée'; end if;
  if public.role_rank(public.auth_role()) < public.role_rank(a.required_role) then raise exception 'rôle insuffisant'; end if;
  if a.requested_by = auth.uid() and exists (select 1 from public.profiles p where p.tenant_id = v_t and p.active and p.id <> auth.uid()
       and public.role_rank(p.role) >= public.role_rank(a.required_role)) then
    raise exception 'auto-validation interdite'; end if;
  if not p_approve and coalesce(trim(p_note), '') = '' then raise exception 'motif obligatoire'; end if;
  update public.approvals set status = case when p_approve then 'approved' else 'rejected' end, decided_by = auth.uid(),
    decided_at = now(), decision_note = left(nullif(trim(p_note), ''), 500) where id = p_id;
  insert into public.notifications (tenant_id, user_id, title, body, level, link, module_code)
  values (v_t, a.requested_by, case when p_approve then 'Demande approuvée' else 'Demande refusée' end, left(a.title, 200),
          case when p_approve then 'info' else 'alert' end, '#/s/approvals', a.module_code);
end $$;

create function public.cancel_approval(p_id uuid) returns void language sql security definer set search_path = '' as $$
  update public.approvals set status = 'cancelled' where id = p_id and requested_by = auth.uid() and status = 'pending' $$;

create function public.seed_default_rules(p_tenant uuid) returns void language sql security definer set search_path = '' as $$
  insert into public.approval_rules (tenant_id, kind, threshold, approver_role)
  select p_tenant, k, t.th, t.r from unnest(array['demande_achat','depense_exceptionnelle','paiement_fournisseur','transfert_financier']) k,
    (values (100000, 'manager'), (1000000, 'admin'), (5000000, 'owner')) t(th, r)
  union all select p_tenant, 'remise_commerciale', 50000, 'manager' union all select p_tenant, 'remise_commerciale', 500000, 'admin'
  union all select p_tenant, 'annulation_facture', 0, 'admin' union all select p_tenant, 'ajustement_stock', 0, 'manager'
  on conflict do nothing $$;

-- Audit
create trigger audit_parties   after insert or update or delete on public.parties        for each row execute function public.audit_row('');
create trigger audit_documents after insert or update or delete on public.documents      for each row execute function public.audit_row('');
create trigger audit_rules     after insert or update or delete on public.approval_rules for each row execute function public.audit_row('');
create trigger audit_approvals after insert or update or delete on public.approvals      for each row execute function public.audit_row('');

-- RLS
alter table public.parties enable row level security;
alter table public.documents enable row level security;
alter table public.notifications enable row level security;
alter table public.approval_rules enable row level security;
alter table public.approvals enable row level security;

create policy parties_s on public.parties for select to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module());
create policy parties_i on public.parties for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_any_module('write'));
create policy parties_u on public.parties for update to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module('write'))
  with check (tenant_id = public.auth_tenant() and public.has_any_module('write'));

create policy docs_s on public.documents for select to authenticated using (tenant_id = public.auth_tenant()
  and case when module_code is null then public.has_any_module() else public.has_module(module_code) end);
create policy docs_i on public.documents for insert to authenticated with check (tenant_id = public.auth_tenant() and uploaded_by = auth.uid()
  and storage_path like tenant_id::text || '/%'
  and case when module_code is null then public.has_any_module('write') else public.has_module(module_code, 'write') end);
create policy docs_d on public.documents for delete to authenticated using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));

create policy notif_s on public.notifications for select to authenticated using (user_id = auth.uid());
create policy notif_u on public.notifications for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy notif_d on public.notifications for delete to authenticated using (user_id = auth.uid());

create policy rules_s on public.approval_rules for select to authenticated using (tenant_id = public.auth_tenant() and public.has_any_module());
create policy rules_w on public.approval_rules for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'))
  with check (tenant_id = public.auth_tenant() and public.auth_role() in ('owner','admin'));
create policy appr_s on public.approvals for select to authenticated using (tenant_id = public.auth_tenant()
  and (requested_by = auth.uid() or public.role_rank(public.auth_role()) >= 2));

-- Privilèges : écritures uniquement via RLS / RPC
revoke all on public.parties, public.documents, public.notifications, public.approval_rules, public.approvals from anon;
revoke delete on public.parties from authenticated;
revoke update on public.documents from authenticated;
revoke insert, update, delete on public.approvals from authenticated;
revoke insert on public.notifications from authenticated;
revoke update on public.notifications from authenticated;
grant update (read_at) on public.notifications to authenticated;

revoke execute on function public.request_approval(text,text,text,text,text,numeric), public.decide_approval(uuid,boolean,text),
  public.cancel_approval(uuid), public.seed_default_rules(uuid), public.role_rank(text), public.has_any_module(text), public.audit_row() from public, anon;
grant execute on function public.request_approval(text,text,text,text,text,numeric), public.decide_approval(uuid,boolean,text),
  public.cancel_approval(uuid), public.role_rank(text), public.has_any_module(text) to authenticated;
revoke execute on function public.seed_default_rules(uuid) from authenticated;

-- Durcissement global : TRUNCATE contourne la RLS, jamais utile côté API
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

-- Lecture d'un fichier : même droit que la ligne `documents` correspondante
create function public.can_read_doc(p_path text) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.documents d where d.storage_path = p_path and d.tenant_id = public.auth_tenant()
    and case when d.module_code is null then public.has_any_module() else public.has_module(d.module_code) end) $$;
revoke execute on function public.can_read_doc(text) from public, anon;
grant execute on function public.can_read_doc(text) to authenticated;

-- Storage (si présent : Supabase) : bucket privé, 10 Mo, types limités
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('docs', 'docs', false, 10485760, array['application/pdf','image/jpeg','image/png','image/webp',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'])
    on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
    execute $p$create policy docs_obj_s on storage.objects for select to authenticated using (bucket_id = 'docs' and public.can_read_doc(name))$p$;
    execute $p$create policy docs_obj_i on storage.objects for insert to authenticated with check (bucket_id = 'docs'
      and (storage.foldername(name))[1] = public.auth_tenant()::text and public.has_any_module('write'))$p$;
    execute $p$create policy docs_obj_d on storage.objects for delete to authenticated using (bucket_id = 'docs'
      and (storage.foldername(name))[1] = public.auth_tenant()::text and (public.auth_role() in ('owner','admin') or owner_id = auth.uid()::text))$p$;
  end if;
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;
-- J3 : Matériaux — catalogue, stock CMUP, achats, ventes, inventaire, approvisionnement chantiers
create table public.mat_categories (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 80),
  unique (tenant_id, name)
);

create table public.mat_products (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  ref text not null check (length(ref) between 1 and 40),
  name text not null check (length(name) between 2 and 160),
  category_id uuid references public.mat_categories(id),
  unit text not null default 'u' check (length(unit) between 1 and 12),
  sale_price numeric(15,0) not null default 0 check (sale_price >= 0),
  wholesale_price numeric(15,0) not null default 0 check (wholesale_price >= 0),
  avg_cost numeric(15,4) not null default 0 check (avg_cost >= 0),          -- CMUP (géré par le serveur)
  stock_qty numeric(14,3) not null default 0 check (stock_qty >= 0),
  reserved_qty numeric(14,3) not null default 0 check (reserved_qty >= 0),
  alert_threshold numeric(14,3) not null default 0 check (alert_threshold >= 0),
  supplier_id uuid references public.parties(id),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, ref), unique (id, tenant_id),
  check (reserved_qty <= stock_qty)
);

create table public.mat_movements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  product_id uuid not null,
  kind text not null check (kind in ('entree_achat','sortie_vente','sortie_chantier','retour_client','retour_fournisseur','inventaire','ajustement')),
  qty numeric(14,3) not null check (qty <> 0),
  unit_cost numeric(15,4) not null default 0,
  stock_after numeric(14,3) not null,
  avg_cost_after numeric(15,4) not null,
  ref_type text, ref_id uuid, project_id uuid, note text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.mat_movements (product_id, created_at desc);

create table public.mat_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text,
  supplier_id uuid not null references public.parties(id),
  status text not null default 'brouillon' check (status in ('brouillon','en_validation','commande','recu_partiel','recu','annule')),
  order_date date not null default current_date,
  notes text check (length(notes) <= 1000),
  approval_id uuid,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id)
);
create table public.mat_order_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  order_id uuid not null, product_id uuid not null,
  qty_ordered numeric(14,3) not null check (qty_ordered > 0),
  qty_received numeric(14,3) not null default 0 check (qty_received >= 0),
  unit_cost numeric(15,2) not null default 0 check (unit_cost >= 0),
  check (qty_received <= qty_ordered),
  foreign key (order_id, tenant_id) references public.mat_orders(id, tenant_id) on delete cascade,
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.mat_order_lines (order_id);

create table public.mat_sales (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text,
  customer_id uuid references public.parties(id),
  channel text not null default 'comptoir' check (channel in ('comptoir','livraison','chantier_interne')),
  tier text not null default 'detail' check (tier in ('detail','gros')),
  project_id uuid,
  status text not null default 'brouillon' check (status in ('brouillon','en_validation','confirme','livre','annule')),
  discount numeric(15,0) not null default 0 check (discount >= 0),
  delivery_address text check (length(delivery_address) <= 300),
  notes text check (length(notes) <= 1000),
  delivery_number text,
  approval_id uuid,
  delivered_at timestamptz,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id),
  check (channel <> 'chantier_interne' or project_id is not null)
);
create table public.mat_sale_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  sale_id uuid not null, product_id uuid not null,
  qty numeric(14,3) not null check (qty > 0),
  unit_price numeric(15,2) not null default 0 check (unit_price >= 0),
  unit_cost numeric(15,4) not null default 0,
  foreign key (sale_id, tenant_id) references public.mat_sales(id, tenant_id) on delete cascade,
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.mat_sale_lines (sale_id);

create table public.mat_adjustments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  product_id uuid not null,
  counted_qty numeric(14,3) not null check (counted_qty >= 0),
  note text check (length(note) <= 300),
  status text not null default 'pending' check (status in ('pending','applied','rejected')),
  approval_id uuid,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);

alter table public.btp_expenses add column source_sale_id uuid;
create unique index on public.btp_expenses (source_sale_id) where source_sale_id is not null;

-- Numérotation
create function public.mat_number() returns trigger language plpgsql as $$
declare n int;
begin
  if new.number is null then
    perform pg_advisory_xact_lock(hashtext(new.tenant_id::text || tg_table_name));
    execute format('select coalesce(max(substring(number from ''(\d+)$'')::int), 0) + 1 from public.%I where tenant_id = $1', tg_table_name) into n using new.tenant_id;
    new.number := tg_argv[0] || '-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  end if;
  return new;
end $$;
create trigger mat_orders_num before insert on public.mat_orders for each row execute function public.mat_number('BC');
create trigger mat_sales_num  before insert on public.mat_sales  for each row execute function public.mat_number('VT');

-- Garde : lignes et en-têtes modifiables seulement en brouillon (sauf fonctions internes)
create function public.mat_guard() returns trigger language plpgsql as $$
declare st text;
begin
  if current_setting('mat.internal', true) = '1' then return coalesce(new, old); end if;
  if tg_table_name = 'mat_order_lines' then select status into st from public.mat_orders where id = coalesce(new.order_id, old.order_id);
  elsif tg_table_name = 'mat_sale_lines' then select status into st from public.mat_sales where id = coalesce(new.sale_id, old.sale_id);
  else st := old.status; end if;
  if st is not null and st <> 'brouillon' then raise exception 'document verrouillé (statut %)', st; end if;
  return coalesce(new, old);
end $$;
create trigger g1 before insert or update or delete on public.mat_order_lines for each row execute function public.mat_guard();
create trigger g2 before insert or update or delete on public.mat_sale_lines  for each row execute function public.mat_guard();
create trigger g3 before update or delete on public.mat_orders for each row execute function public.mat_guard();
create trigger g4 before update or delete on public.mat_sales  for each row execute function public.mat_guard();

-- Mouvement de stock unique : CMUP, stock >= réservé, alerte de seuil
create function public.mat_post_movement(p_tenant uuid, p_product uuid, p_kind text, p_qty numeric, p_cost numeric,
  p_ref_type text, p_ref_id uuid, p_project uuid, p_note text) returns numeric
language plpgsql security definer set search_path = '' as $$
declare pr public.mat_products; v_cost numeric; v_avg numeric; v_stock numeric;
begin
  select * into pr from public.mat_products where id = p_product and tenant_id = p_tenant for update;
  if not found then raise exception 'produit introuvable'; end if;
  v_stock := pr.stock_qty + p_qty;
  if v_stock < 0 then raise exception 'stock insuffisant : % (disponible %)', pr.ref, pr.stock_qty; end if;
  if v_stock < pr.reserved_qty then raise exception 'stock réservé : % (libre %)', pr.ref, pr.stock_qty - pr.reserved_qty; end if;
  if p_kind = 'entree_achat' then
    v_cost := p_cost;
    v_avg := case when v_stock > 0 then round((pr.stock_qty * pr.avg_cost + p_qty * p_cost) / v_stock, 4) else p_cost end;
  else v_cost := pr.avg_cost; v_avg := pr.avg_cost; end if;
  update public.mat_products set stock_qty = v_stock, avg_cost = v_avg where id = p_product;
  insert into public.mat_movements (tenant_id, product_id, kind, qty, unit_cost, stock_after, avg_cost_after, ref_type, ref_id, project_id, note)
  values (p_tenant, p_product, p_kind, p_qty, v_cost, v_stock, v_avg, p_ref_type, p_ref_id, p_project, left(p_note, 300));
  if pr.alert_threshold > 0 and v_stock <= pr.alert_threshold and pr.stock_qty > pr.alert_threshold then
    insert into public.notifications (tenant_id, user_id, title, body, level, link, module_code)
    select p_tenant, id, 'Stock critique', pr.ref || ' · ' || pr.name || ' : ' || v_stock || ' ' || pr.unit, 'alert', '#/m/materiaux', 'materiaux'
    from public.profiles where tenant_id = p_tenant and active and role in ('owner','admin','manager');
  end if;
  return v_cost;
end $$;

-- Utilitaire : droit d'écriture module + document de l'appelant
create function public.mat_need_write() returns uuid language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('materiaux', 'write') then raise exception 'droit insuffisant'; end if;
  return public.auth_tenant();
end $$;

-- ===== Sauvegarde brouillons (security invoker : RLS) =====
create function public.mat_save_order(p_order jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_order->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.mat_orders (supplier_id, order_date, notes)
    values ((p_order->>'supplier_id')::uuid, coalesce(nullif(p_order->>'order_date', '')::date, current_date), nullif(p_order->>'notes', '')) returning id into v_id;
  else
    update public.mat_orders set supplier_id = (p_order->>'supplier_id')::uuid, order_date = coalesce(nullif(p_order->>'order_date', '')::date, order_date),
      notes = nullif(p_order->>'notes', '') where id = v_id;
    if not found then raise exception 'commande introuvable'; end if;
    delete from public.mat_order_lines where order_id = v_id;
  end if;
  insert into public.mat_order_lines (order_id, product_id, qty_ordered, unit_cost)
  select v_id, (l->>'product_id')::uuid, (l->>'qty')::numeric, (l->>'unit_cost')::numeric from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

create function public.mat_save_sale(p_sale jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_sale->>'id', '')::uuid; v_sub numeric;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  select sum((l->>'qty')::numeric * (l->>'unit_price')::numeric) into v_sub from jsonb_array_elements(p_lines) l;
  if coalesce((p_sale->>'discount')::numeric, 0) > v_sub then raise exception 'remise supérieure au total'; end if;
  if v_id is null then
    insert into public.mat_sales (customer_id, channel, tier, project_id, discount, delivery_address, notes)
    values (nullif(p_sale->>'customer_id', '')::uuid, p_sale->>'channel', coalesce(p_sale->>'tier', 'detail'), nullif(p_sale->>'project_id', '')::uuid,
      coalesce((p_sale->>'discount')::numeric, 0), nullif(p_sale->>'delivery_address', ''), nullif(p_sale->>'notes', '')) returning id into v_id;
  else
    update public.mat_sales set customer_id = nullif(p_sale->>'customer_id', '')::uuid, channel = p_sale->>'channel', tier = coalesce(p_sale->>'tier', 'detail'),
      project_id = nullif(p_sale->>'project_id', '')::uuid, discount = coalesce((p_sale->>'discount')::numeric, 0),
      delivery_address = nullif(p_sale->>'delivery_address', ''), notes = nullif(p_sale->>'notes', '') where id = v_id;
    if not found then raise exception 'vente introuvable'; end if;
    delete from public.mat_sale_lines where sale_id = v_id;
  end if;
  insert into public.mat_sale_lines (sale_id, product_id, qty, unit_price)
  select v_id, (l->>'product_id')::uuid, (l->>'qty')::numeric, (l->>'unit_price')::numeric from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

-- ===== Achats =====
create function public.mat_confirm_order(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); o public.mat_orders; v_total numeric; v_apr uuid; v_st text;
begin
  select * into o from public.mat_orders where id = p_id and tenant_id = t for update;
  if not found or o.status <> 'brouillon' then raise exception 'commande non confirmable'; end if;
  select coalesce(sum(qty_ordered * unit_cost), 0) into v_total from public.mat_order_lines where order_id = p_id;
  if not exists (select 1 from public.mat_order_lines where order_id = p_id) then raise exception 'commande vide'; end if;
  v_apr := public.request_approval('demande_achat', 'materiaux', 'mat_orders', p_id::text, 'Commande ' || o.number, v_total);
  select status into v_st from public.approvals where id = v_apr;
  perform set_config('mat.internal', '1', true);
  update public.mat_orders set approval_id = v_apr, status = case when v_st = 'approved' then 'commande' else 'en_validation' end where id = p_id;
  return case when v_st = 'approved' then 'commande' else 'en_validation' end;
end $$;

create function public.mat_cancel_order(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write();
begin
  perform set_config('mat.internal', '1', true);
  update public.mat_orders set status = 'annule' where id = p_id and tenant_id = t and status in ('brouillon','en_validation','commande')
    and not exists (select 1 from public.mat_order_lines where order_id = p_id and qty_received > 0);
  if not found then raise exception 'annulation impossible'; end if;
  update public.approvals set status = 'cancelled' where tenant_id = t and entity = 'mat_orders' and entity_id = p_id::text and status = 'pending';
end $$;

create function public.mat_receive(p_order uuid, p_lines jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); o public.mat_orders; l jsonb; ol public.mat_order_lines; v_q numeric; v_st text; n int := 0;
begin
  select * into o from public.mat_orders where id = p_order and tenant_id = t for update;
  if not found or o.status not in ('commande','recu_partiel') then raise exception 'réception impossible'; end if;
  perform set_config('mat.internal', '1', true);
  for l in select * from jsonb_array_elements(p_lines) loop
    v_q := (l->>'qty')::numeric;
    if v_q is null or v_q <= 0 then continue; end if;
    select * into ol from public.mat_order_lines where id = (l->>'line_id')::uuid and order_id = p_order for update;
    if not found then raise exception 'ligne inconnue'; end if;
    if ol.qty_received + v_q > ol.qty_ordered then raise exception 'quantité reçue supérieure à la commande'; end if;
    perform public.mat_post_movement(t, ol.product_id, 'entree_achat', v_q, ol.unit_cost, 'mat_orders', p_order, null, 'Réception ' || o.number);
    update public.mat_order_lines set qty_received = qty_received + v_q where id = ol.id;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'aucune quantité reçue'; end if;
  v_st := case when exists (select 1 from public.mat_order_lines where order_id = p_order and qty_received < qty_ordered) then 'recu_partiel' else 'recu' end;
  update public.mat_orders set status = v_st where id = p_order;
  return v_st;
end $$;

-- ===== Ventes =====
create function public.mat_reserve(p_sale uuid, p_dir int) returns void language plpgsql security definer set search_path = '' as $$
declare l record; pr public.mat_products;
begin
  for l in select * from public.mat_sale_lines where sale_id = p_sale loop
    select * into pr from public.mat_products where id = l.product_id for update;
    if p_dir > 0 and l.qty > pr.stock_qty - pr.reserved_qty then raise exception 'stock insuffisant : % (libre %)', pr.ref, pr.stock_qty - pr.reserved_qty; end if;
    update public.mat_products set reserved_qty = greatest(0, reserved_qty + p_dir * l.qty) where id = l.product_id;
  end loop;
end $$;

create function public.mat_do_deliver(p_sale uuid, p_reserved boolean) returns void language plpgsql security definer set search_path = '' as $$
declare s public.mat_sales; l record; v_cost numeric; v_bl text; n int; v_total numeric;
begin
  select * into s from public.mat_sales where id = p_sale for update;
  perform set_config('mat.internal', '1', true);
  if p_reserved then perform public.mat_reserve(p_sale, -1); end if;
  for l in select * from public.mat_sale_lines where sale_id = p_sale loop
    v_cost := public.mat_post_movement(s.tenant_id, l.product_id, case when s.channel = 'chantier_interne' then 'sortie_chantier' else 'sortie_vente' end,
      -l.qty, 0, 'mat_sales', p_sale, s.project_id, 'Vente ' || s.number);
    update public.mat_sale_lines set unit_cost = v_cost where id = l.id;
  end loop;
  perform pg_advisory_xact_lock(hashtext(s.tenant_id::text || 'bl'));
  select coalesce(max(substring(delivery_number from '(\d+)$')::int), 0) + 1 into n from public.mat_sales where tenant_id = s.tenant_id;
  v_bl := 'BL-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  update public.mat_sales set status = 'livre', delivered_at = now(), delivery_number = v_bl where id = p_sale;
  if s.channel = 'chantier_interne' then
    select round(coalesce(sum(qty * unit_price), 0) - s.discount) into v_total from public.mat_sale_lines where sale_id = p_sale;
    if v_total > 0 then
      insert into public.btp_expenses (tenant_id, project_id, category, label, supplier, amount, paid, created_by, source_sale_id)
      values (s.tenant_id, s.project_id, 'materiaux', 'Matériaux ' || s.number || ' (interne)', 'Pôle matériaux', v_total, false, auth.uid(), p_sale);
    end if;
  end if;
end $$;

create function public.mat_do_confirm(p_sale uuid) returns text language plpgsql security definer set search_path = '' as $$
declare s public.mat_sales;
begin
  select * into s from public.mat_sales where id = p_sale for update;
  perform set_config('mat.internal', '1', true);
  if s.channel = 'comptoir' then perform public.mat_do_deliver(p_sale, false); return 'livre'; end if;
  perform public.mat_reserve(p_sale, 1);
  update public.mat_sales set status = 'confirme' where id = p_sale;
  return 'confirme';
end $$;

create function public.mat_confirm_sale(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); s public.mat_sales; v_apr uuid; v_st text;
begin
  select * into s from public.mat_sales where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'brouillon' then raise exception 'vente non confirmable'; end if;
  if not exists (select 1 from public.mat_sale_lines where sale_id = p_id) then raise exception 'vente vide'; end if;
  if s.discount > 0 then
    v_apr := public.request_approval('remise_commerciale', 'materiaux', 'mat_sales', p_id::text, 'Remise ' || s.number, s.discount);
    select status into v_st from public.approvals where id = v_apr;
    perform set_config('mat.internal', '1', true);
    update public.mat_sales set approval_id = v_apr where id = p_id;
    if v_st = 'pending' then update public.mat_sales set status = 'en_validation' where id = p_id; return 'en_validation'; end if;
  end if;
  return public.mat_do_confirm(p_id);
end $$;

create function public.mat_deliver_sale(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write();
begin
  if not exists (select 1 from public.mat_sales where id = p_id and tenant_id = t and status = 'confirme') then raise exception 'livraison impossible'; end if;
  perform public.mat_do_deliver(p_id, true);
end $$;

create function public.mat_cancel_sale(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); s public.mat_sales;
begin
  select * into s from public.mat_sales where id = p_id and tenant_id = t for update;
  if not found or s.status not in ('brouillon','en_validation','confirme') then raise exception 'annulation impossible'; end if;
  perform set_config('mat.internal', '1', true);
  if s.status = 'confirme' then perform public.mat_reserve(p_id, -1); end if;
  update public.mat_sales set status = 'annule' where id = p_id;
  update public.approvals set status = 'cancelled' where tenant_id = t and entity = 'mat_sales' and entity_id = p_id::text and status = 'pending';
end $$;

-- ===== Inventaire (ajustement soumis à validation) =====
create function public.mat_apply_adjustment(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare a public.mat_adjustments; pr public.mat_products; d numeric;
begin
  select * into a from public.mat_adjustments where id = p_id and status = 'pending' for update;
  if not found then return; end if;
  select * into pr from public.mat_products where id = a.product_id for update;
  d := a.counted_qty - pr.stock_qty;
  if d <> 0 then perform public.mat_post_movement(a.tenant_id, a.product_id, 'inventaire', d, 0, 'mat_adjustments', a.id, null, coalesce(a.note, 'Inventaire')); end if;
  update public.mat_adjustments set status = 'applied' where id = p_id;
end $$;

create function public.mat_request_adjustment(p_product uuid, p_counted numeric, p_note text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); pr public.mat_products; v_id uuid := gen_random_uuid(); v_apr uuid; v_st text;
begin
  select * into pr from public.mat_products where id = p_product and tenant_id = t;
  if not found then raise exception 'produit introuvable'; end if;
  if p_counted is null or p_counted < 0 then raise exception 'quantité invalide'; end if;
  insert into public.mat_adjustments (id, tenant_id, product_id, counted_qty, note) values (v_id, t, p_product, p_counted, left(p_note, 300));
  v_apr := public.request_approval('ajustement_stock', 'materiaux', 'mat_adjustments', v_id::text,
    'Inventaire ' || pr.ref || ' : ' || pr.stock_qty || ' → ' || p_counted, round(abs(p_counted - pr.stock_qty) * pr.avg_cost));
  update public.mat_adjustments set approval_id = v_apr where id = v_id;
  select status into v_st from public.approvals where id = v_apr;
  if v_st = 'approved' then perform public.mat_apply_adjustment(v_id); return 'applied'; end if;
  return 'pending';
end $$;

-- ===== Réaction aux décisions de validation =====
create function public.mat_on_approval() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = old.status or old.status <> 'pending' or new.module_code is distinct from 'materiaux' then return null; end if;
  perform set_config('mat.internal', '1', true);
  if new.entity = 'mat_orders' then
    update public.mat_orders set status = case when new.status = 'approved' then 'commande' else 'brouillon' end
      where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation';
  elsif new.entity = 'mat_sales' then
    if new.status = 'approved' then
      if exists (select 1 from public.mat_sales where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation') then
        perform public.mat_do_confirm(new.entity_id::uuid);
      end if;
    else update public.mat_sales set status = 'brouillon' where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation'; end if;
  elsif new.entity = 'mat_adjustments' then
    if new.status = 'approved' then perform public.mat_apply_adjustment(new.entity_id::uuid);
    else update public.mat_adjustments set status = 'rejected' where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'pending'; end if;
  end if;
  return null;
end $$;
create trigger mat_on_approval after update of status on public.approvals for each row execute function public.mat_on_approval();

-- ===== Vues =====
create view public.mat_product_view with (security_invoker = true) as
select p.*, p.stock_qty - p.reserved_qty as available, round(p.stock_qty * p.avg_cost) as stock_value,
       (p.alert_threshold > 0 and p.stock_qty <= p.alert_threshold) as low
from public.mat_products p;
create view public.mat_order_summary with (security_invoker = true) as
select o.*, coalesce(sum(l.qty_ordered * l.unit_cost), 0) as total from public.mat_orders o left join public.mat_order_lines l on l.order_id = o.id group by o.id;
create view public.mat_sale_summary with (security_invoker = true) as
select s.*, coalesce(sum(l.qty * l.unit_price), 0) - s.discount as total, coalesce(sum(l.qty * l.unit_cost), 0) as cost
from public.mat_sales s left join public.mat_sale_lines l on l.sale_id = s.id group by s.id;

-- Catalogue initial (§8.2)
create function public.seed_materiaux_catalog(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.mat_categories (tenant_id, name) select p_tenant, c from unnest(array['Tôles','Fer à béton','Ciment','Sable & gravier','Carreaux','Bois']) c on conflict do nothing;
  insert into public.mat_products (tenant_id, ref, name, category_id, unit)
  select p_tenant, v.r, v.n, (select id from public.mat_categories where tenant_id = p_tenant and name = v.c), v.u from (values
    ('TOL-ALU','Tôle bac aluminium','Tôles','feuille'), ('TOL-BLE','Tôle bac bleu','Tôles','feuille'),
    ('FER-06','Fer à béton 6 mm','Fer à béton','barre'), ('FER-08','Fer à béton 8 mm','Fer à béton','barre'), ('FER-10','Fer à béton 10 mm','Fer à béton','barre'),
    ('FER-12','Fer à béton 12 mm','Fer à béton','barre'), ('FER-14','Fer à béton 14 mm','Fer à béton','barre'), ('FER-16','Fer à béton 16 mm','Fer à béton','barre'),
    ('CIM-01','Ciment','Ciment','sac'), ('SAB-01','Sable','Sable & gravier','m3'), ('GRA-01','Gravier','Sable & gravier','m3'),
    ('CAR-01','Carreaux','Carreaux','m2'), ('BOI-01','Bois','Bois','pièce')) v(r, n, c, u) on conflict do nothing;
end $$;

-- Audit + RLS
create trigger audit_mat_products    after insert or update or delete on public.mat_products    for each row execute function public.audit_row('materiaux');
create trigger audit_mat_orders      after insert or update or delete on public.mat_orders      for each row execute function public.audit_row('materiaux');
create trigger audit_mat_sales       after insert or update or delete on public.mat_sales       for each row execute function public.audit_row('materiaux');
create trigger audit_mat_adjustments after insert or update or delete on public.mat_adjustments for each row execute function public.audit_row('materiaux');

do $$
declare t text;
begin
  foreach t in array array['mat_categories','mat_products','mat_movements','mat_orders','mat_order_lines','mat_sales','mat_sale_lines','mat_adjustments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''materiaux''))', t||'_s', t);
    if t not in ('mat_movements','mat_adjustments') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write''))', t||'_i', t);
      execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write'')) with check (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write''))', t||'_u', t);
      execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write''))', t||'_d', t);
    end if;
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;

-- Colonnes gérées par le serveur : non modifiables par l'API
revoke insert, update, delete on public.mat_movements, public.mat_adjustments from authenticated;
revoke update on public.mat_products, public.mat_orders, public.mat_sales, public.mat_order_lines, public.mat_sale_lines from authenticated;
revoke delete on public.mat_products, public.mat_categories from authenticated;
grant update (ref, name, category_id, unit, sale_price, wholesale_price, alert_threshold, supplier_id, active) on public.mat_products to authenticated;
grant update (supplier_id, order_date, notes) on public.mat_orders to authenticated;
grant update (customer_id, channel, tier, project_id, discount, delivery_address, notes) on public.mat_sales to authenticated;
revoke insert (avg_cost, stock_qty, reserved_qty) on public.mat_products from authenticated;
revoke insert (status, approval_id, number) on public.mat_orders from authenticated;
revoke insert (status, approval_id, number, delivery_number, delivered_at) on public.mat_sales from authenticated;
revoke insert (qty_received) on public.mat_order_lines from authenticated;
revoke insert (unit_cost) on public.mat_sale_lines from authenticated;
grant select on public.mat_product_view, public.mat_order_summary, public.mat_sale_summary to authenticated;
revoke all on public.mat_product_view, public.mat_order_summary, public.mat_sale_summary from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on all functions in schema public from public, anon;
grant execute on function public.role_rank(text), public.has_any_module(text), public.has_module(text,text), public.auth_tenant(), public.auth_role(),
  public.request_approval(text,text,text,text,text,numeric), public.decide_approval(uuid,boolean,text), public.cancel_approval(uuid), public.can_read_doc(text),
  public.log_action(text,text,text,text,jsonb), public.set_my_name(text), public.btp_save_quote(jsonb,jsonb),
  public.mat_save_order(jsonb,jsonb), public.mat_save_sale(jsonb,jsonb), public.mat_confirm_order(uuid), public.mat_cancel_order(uuid),
  public.mat_receive(uuid,jsonb), public.mat_confirm_sale(uuid), public.mat_deliver_sale(uuid), public.mat_cancel_sale(uuid),
  public.mat_request_adjustment(uuid,numeric,text) to authenticated;
-- J4 : comptabilité SYSCOHADA, analytique, facturation, règlements, trésorerie, point d'extension e-facture
-- Droits : lecture = rôle >= manager ; écriture = admin/owner (acct_can). À ajuster quand les profils du §15 seront définis.
create function public.acct_can(need text default 'read') returns boolean language sql stable security definer set search_path = '' as $$
  select public.auth_tenant() is not null and public.role_rank(public.auth_role()) >= case need when 'read' then 2 else 3 end $$;

create table public.tenant_settings (
  tenant_id uuid primary key default public.auth_tenant() references public.tenants(id) on delete cascade,
  legal_name text check (length(legal_name) <= 160), tax_id text check (length(tax_id) <= 40), rccm text check (length(rccm) <= 40),
  tax_regime text check (length(tax_regime) <= 60), address text check (length(address) <= 300), phone text check (length(phone) <= 40), email text check (length(email) <= 160),
  vat_rate numeric(4,2) not null default 18 check (vat_rate between 0 and 30),
  invoice_footer text check (length(invoice_footer) <= 500),
  einvoice_enabled boolean not null default false, einvoice_provider text check (length(einvoice_provider) <= 60)
);

create table public.acct_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text not null check (number ~ '^[1-9][0-9]{1,7}$'),
  label text not null check (length(label) between 2 and 160),
  postable boolean not null default true, active boolean not null default true,
  unique (tenant_id, number)
);
create table public.acct_journals (
  tenant_id uuid not null references public.tenants(id) on delete cascade, code text not null check (code ~ '^[A-Z]{2,4}$'), label text not null,
  primary key (tenant_id, code)
);
create table public.acct_years (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  label text not null check (label ~ '^[0-9]{4}$'), start_date date not null, end_date date not null,
  closed boolean not null default false,
  unique (tenant_id, label), check (end_date > start_date and end_date - start_date <= 400)
);
create table public.acct_counters (tenant_id uuid not null, key text not null, last int not null default 0, primary key (tenant_id, key));

create table public.acct_cash_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 80),
  kind text not null check (kind in ('caisse','banque','mobile_money')),
  gl_account text not null, active boolean not null default true,
  unique (tenant_id, name), unique (id, tenant_id),
  foreign key (tenant_id, gl_account) references public.acct_accounts(tenant_id, number)
);

create table public.acct_entries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  number text not null, journal_code text not null, year_id uuid not null references public.acct_years(id),
  entry_date date not null, label text not null check (length(label) between 2 and 200), ref text check (length(ref) <= 60),
  source_type text, source_id uuid, reversal_of uuid references public.acct_entries(id),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id),
  foreign key (tenant_id, journal_code) references public.acct_journals(tenant_id, code)
);
create unique index on public.acct_entries (reversal_of) where reversal_of is not null;
create index on public.acct_entries (tenant_id, entry_date);
create index on public.acct_entries (source_type, source_id);

create table public.acct_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, entry_id uuid not null, line_no smallint not null,
  account text not null,
  debit numeric(15,0) not null default 0 check (debit >= 0), credit numeric(15,0) not null default 0 check (credit >= 0),
  party_id uuid references public.parties(id),
  pole text references public.modules(code), project_id uuid, asset text check (length(asset) <= 60), cost_center text check (length(cost_center) <= 60),
  cash_account_id uuid, label text check (length(label) <= 200), reconciled_at date,
  foreign key (entry_id, tenant_id) references public.acct_entries(id, tenant_id),
  foreign key (tenant_id, account) references public.acct_accounts(tenant_id, number),
  check ((debit > 0) <> (credit > 0)),
  check (left(account, 1) not in ('6','7') or pole is not null)
);
create index on public.acct_lines (entry_id);
create index on public.acct_lines (tenant_id, account);
create index on public.acct_lines (cash_account_id) where cash_account_id is not null;
create index on public.acct_lines (party_id) where party_id is not null;

-- Intégrité : écritures équilibrées (différé), immuables
create function public.acct_check_balance() returns trigger language plpgsql as $$
declare d numeric; c numeric;
begin
  select sum(debit), sum(credit) into d, c from public.acct_lines where entry_id = new.entry_id;
  if d is distinct from c or d is null then raise exception 'écriture déséquilibrée'; end if;
  return null;
end $$;
create constraint trigger acct_bal after insert on public.acct_lines deferrable initially deferred for each row execute function public.acct_check_balance();

create function public.acct_immutable() returns trigger language plpgsql as $$
begin
  if tg_table_name = 'acct_lines' and tg_op = 'UPDATE' and current_setting('acct.internal', true) = '1'
     and (new.debit, new.credit, new.account, new.entry_id, new.party_id, new.pole, new.project_id) is not distinct from (old.debit, old.credit, old.account, old.entry_id, old.party_id, old.pole, old.project_id) then
    return new;
  end if;
  raise exception 'écriture comptable immuable : utiliser la contre-passation';
end $$;
create trigger acct_entries_imm before update or delete on public.acct_entries for each row execute function public.acct_immutable();
create trigger acct_lines_imm   before update or delete on public.acct_lines   for each row execute function public.acct_immutable();

create function public.acct_next(p_tenant uuid, p_key text) returns int language sql security definer set search_path = '' as $$
  insert into public.acct_counters (tenant_id, key, last) values (p_tenant, p_key, 1)
  on conflict (tenant_id, key) do update set last = public.acct_counters.last + 1 returning last $$;

-- Passage d'écriture (interne)
create function public.acct_post(p_tenant uuid, p_journal text, p_date date, p_label text, p_ref text, p_stype text, p_sid uuid, p_lines jsonb, p_reversal uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare y public.acct_years; v_id uuid := gen_random_uuid(); l jsonb; i int := 0; d numeric := 0; c numeric := 0; v_deb numeric; v_cre numeric; v_acc text;
begin
  select * into y from public.acct_years where tenant_id = p_tenant and p_date between start_date and end_date;
  if not found then raise exception 'aucun exercice ouvert pour le %', p_date; end if;
  if y.closed then raise exception 'exercice % clôturé', y.label; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 then raise exception 'écriture incomplète'; end if;
  insert into public.acct_entries (id, tenant_id, number, journal_code, year_id, entry_date, label, ref, source_type, source_id, reversal_of)
  values (v_id, p_tenant, p_journal || '-' || y.label || '-' || lpad(public.acct_next(p_tenant, 'E-' || p_journal || '-' || y.label)::text, 5, '0'),
          p_journal, y.id, p_date, left(p_label, 200), left(p_ref, 60), p_stype, p_sid, p_reversal);
  for l in select * from jsonb_array_elements(p_lines) loop
    i := i + 1; v_acc := l->>'account'; v_deb := coalesce((l->>'debit')::numeric, 0); v_cre := coalesce((l->>'credit')::numeric, 0);
    if not exists (select 1 from public.acct_accounts where tenant_id = p_tenant and number = v_acc and postable and active) then raise exception 'compte % invalide ou non imputable', v_acc; end if;
    if left(v_acc, 2) in ('40', '41') and nullif(l->>'party_id', '') is null then raise exception 'tiers obligatoire sur le compte %', v_acc; end if;
    insert into public.acct_lines (tenant_id, entry_id, line_no, account, debit, credit, party_id, pole, project_id, asset, cost_center, cash_account_id, label)
    values (p_tenant, v_id, i, v_acc, v_deb, v_cre, nullif(l->>'party_id', '')::uuid, nullif(l->>'pole', ''), nullif(l->>'project_id', '')::uuid,
            nullif(l->>'asset', ''), nullif(l->>'cost_center', ''), nullif(l->>'cash_account_id', '')::uuid, left(l->>'label', 200));
    d := d + v_deb; c := c + v_cre;
  end loop;
  if d <> c or d = 0 then raise exception 'écriture déséquilibrée (débit % / crédit %)', d, c; end if;
  return v_id;
end $$;

create function public.acct_manual_entry(p_journal text, p_date date, p_label text, p_ref text, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if p_journal not in ('OD', 'AN') then raise exception 'saisie manuelle réservée aux journaux OD et AN'; end if;
  return public.acct_post(public.auth_tenant(), p_journal, p_date, p_label, p_ref, null, null, p_lines);
end $$;

create function public.acct_reverse(p_entry uuid, p_date date, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e public.acct_entries; v_lines jsonb;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into e from public.acct_entries where id = p_entry and tenant_id = public.auth_tenant();
  if not found then raise exception 'écriture introuvable'; end if;
  if e.source_type is not null then raise exception 'écriture générée par un document : annuler le document (avoir / règlement)'; end if;
  if e.reversal_of is not null then raise exception 'contre-passation non annulable'; end if;
  select jsonb_agg(jsonb_build_object('account', account, 'debit', credit, 'credit', debit, 'party_id', party_id, 'pole', pole, 'project_id', project_id,
    'asset', asset, 'cost_center', cost_center, 'cash_account_id', cash_account_id, 'label', label) order by line_no) into v_lines from public.acct_lines where entry_id = p_entry;
  return public.acct_post(e.tenant_id, e.journal_code, p_date, 'Contre-passation ' || e.number || coalesce(' : ' || nullif(trim(p_reason), ''), ''), e.number, null, null, v_lines, p_entry);
end $$;

create function public.acct_open_year(p_label text, p_start date, p_end date) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if exists (select 1 from public.acct_years where tenant_id = t and daterange(start_date, end_date, '[]') && daterange(p_start, p_end, '[]')) then raise exception 'chevauchement d''exercice'; end if;
  insert into public.acct_years (tenant_id, label, start_date, end_date) values (t, p_label, p_start, p_end) returning id into v_id;
  return v_id;
end $$;
create function public.acct_set_year_closed(p_id uuid, p_closed boolean) returns void language plpgsql security definer set search_path = '' as $$
declare y public.acct_years;
begin
  if p_closed and not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if not p_closed and public.auth_role() <> 'owner' then raise exception 'réouverture réservée à la direction'; end if;
  select * into y from public.acct_years where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'exercice introuvable'; end if;
  if p_closed and exists (select 1 from public.acct_years where tenant_id = y.tenant_id and end_date < y.start_date and not closed) then raise exception 'clôturer d''abord l''exercice précédent'; end if;
  update public.acct_years set closed = p_closed where id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id) values (y.tenant_id, auth.uid(), case when p_closed then 'CLOSE_YEAR' else 'REOPEN_YEAR' end, null, 'acct_years', p_id::text);
end $$;

-- ===== Facturation client =====
create table public.acct_invoices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  doc_type text not null default 'facture' check (doc_type in ('facture','avoir')),
  number text, party_id uuid references public.parties(id),
  pole text references public.modules(code), project_id uuid,
  invoice_date date not null default current_date, due_date date,
  status text not null default 'brouillon' check (status in ('brouillon','emise','payee_partielle','payee','annulee')),
  total_ht numeric(15,0), total_vat numeric(15,0), total_ttc numeric(15,0), paid numeric(15,0) not null default 0 check (paid >= 0),
  original_id uuid references public.acct_invoices(id), source_sale_id uuid,
  notes text check (length(notes) <= 1000), entry_id uuid,
  einvoice_status text not null default 'non_applicable', einvoice_ref text,
  issued_at timestamptz, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (paid <= coalesce(total_ttc, paid))
);
create unique index on public.acct_invoices (source_sale_id) where source_sale_id is not null and doc_type = 'facture';
create index on public.acct_invoices (tenant_id, status, due_date);
create table public.acct_invoice_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(), invoice_id uuid not null,
  designation text not null check (length(designation) between 1 and 300),
  qty numeric(14,3) not null default 1 check (qty > 0), unit_price numeric(15,2) not null default 0,
  vat_rate numeric(4,2) not null default 18 check (vat_rate between 0 and 30),
  account_number text not null default '706',
  foreign key (invoice_id, tenant_id) references public.acct_invoices(id, tenant_id) on delete cascade,
  foreign key (tenant_id, account_number) references public.acct_accounts(tenant_id, number), check (left(account_number, 1) = '7')
);
create index on public.acct_invoice_lines (invoice_id);

create table public.acct_einvoice_outbox (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  invoice_id uuid not null unique,
  status text not null default 'pending' check (status in ('pending','sent','accepted','rejected','error')),
  provider text, payload jsonb not null, response jsonb, attempts int not null default 0,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

-- ===== Factures fournisseurs =====
create table public.acct_bills (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, supplier_id uuid not null references public.parties(id), supplier_ref text check (length(supplier_ref) <= 60),
  pole text not null references public.modules(code), project_id uuid,
  bill_date date not null default current_date, due_date date,
  status text not null default 'brouillon' check (status in ('brouillon','comptabilisee','payee_partielle','payee','annulee')),
  total_ht numeric(15,0), total_vat numeric(15,0), total_ttc numeric(15,0), paid numeric(15,0) not null default 0 check (paid >= 0),
  notes text check (length(notes) <= 1000), entry_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (paid <= coalesce(total_ttc, paid))
);
create unique index on public.acct_bills (tenant_id, supplier_id, supplier_ref) where supplier_ref is not null;
create table public.acct_bill_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(), bill_id uuid not null,
  designation text not null check (length(designation) between 1 and 300),
  amount_ht numeric(15,0) not null check (amount_ht > 0), vat_rate numeric(4,2) not null default 18 check (vat_rate between 0 and 30),
  account_number text not null default '601',
  foreign key (bill_id, tenant_id) references public.acct_bills(id, tenant_id) on delete cascade,
  foreign key (tenant_id, account_number) references public.acct_accounts(tenant_id, number), check (left(account_number, 1) in ('2','6'))
);
create index on public.acct_bill_lines (bill_id);

-- ===== Règlements =====
create table public.acct_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('client','fournisseur')),
  party_id uuid not null references public.parties(id), invoice_id uuid, bill_id uuid,
  cash_account_id uuid not null, amount numeric(15,0) not null check (amount > 0), pay_date date not null,
  method text not null check (method in ('especes','virement','cheque','mobile_money')), ref text check (length(ref) <= 60),
  status text not null default 'enregistre' check (status in ('en_validation','enregistre','rejete')),
  approval_id uuid, entry_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (cash_account_id, tenant_id) references public.acct_cash_accounts(id, tenant_id)
);
create index on public.acct_payments (tenant_id, pay_date desc);

-- Transferts analytiques internes (hors grand livre) — neutralisés en consolidation
create table public.acct_internal_transfers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  transfer_date date not null default current_date,
  from_pole text not null references public.modules(code), to_pole text not null references public.modules(code), project_id uuid,
  amount numeric(15,0) not null check (amount > 0), source_type text, source_id uuid, label text,
  created_at timestamptz not null default now(), check (from_pole <> to_pole)
);
create unique index on public.acct_internal_transfers (source_type, source_id) where source_id is not null;

-- Gardes (brouillon uniquement, sauf fonctions internes)
create function public.acct_guard() returns trigger language plpgsql as $$
declare st text;
begin
  if current_setting('acct.internal', true) = '1' then return coalesce(new, old); end if;
  if tg_table_name = 'acct_invoice_lines' then select status into st from public.acct_invoices where id = coalesce(new.invoice_id, old.invoice_id);
  elsif tg_table_name = 'acct_bill_lines' then select status into st from public.acct_bills where id = coalesce(new.bill_id, old.bill_id);
  else st := old.status; end if;
  if st is not null and st <> 'brouillon' then raise exception 'document verrouillé (statut %)', st; end if;
  return coalesce(new, old);
end $$;
create trigger g1 before insert or update or delete on public.acct_invoice_lines for each row execute function public.acct_guard();
create trigger g2 before insert or update or delete on public.acct_bill_lines    for each row execute function public.acct_guard();
create trigger g3 before update or delete on public.acct_invoices for each row execute function public.acct_guard();
create trigger g4 before update or delete on public.acct_bills    for each row execute function public.acct_guard();

-- Brouillons (security invoker => RLS)
create function public.acct_save_invoice(p_inv jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_inv->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.acct_invoices (party_id, pole, project_id, invoice_date, due_date, notes)
    values ((p_inv->>'party_id')::uuid, p_inv->>'pole', nullif(p_inv->>'project_id', '')::uuid, coalesce(nullif(p_inv->>'invoice_date', '')::date, current_date),
            nullif(p_inv->>'due_date', '')::date, nullif(p_inv->>'notes', '')) returning id into v_id;
  else
    update public.acct_invoices set party_id = (p_inv->>'party_id')::uuid, pole = p_inv->>'pole', project_id = nullif(p_inv->>'project_id', '')::uuid,
      invoice_date = coalesce(nullif(p_inv->>'invoice_date', '')::date, invoice_date), due_date = nullif(p_inv->>'due_date', '')::date, notes = nullif(p_inv->>'notes', '') where id = v_id;
    if not found then raise exception 'facture introuvable'; end if;
    delete from public.acct_invoice_lines where invoice_id = v_id;
  end if;
  insert into public.acct_invoice_lines (invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select v_id, l->>'designation', (l->>'qty')::numeric, (l->>'unit_price')::numeric, (l->>'vat_rate')::numeric, l->>'account_number' from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

create function public.acct_save_bill(p_bill jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_bill->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.acct_bills (supplier_id, supplier_ref, pole, project_id, bill_date, due_date, notes)
    values ((p_bill->>'supplier_id')::uuid, nullif(p_bill->>'supplier_ref', ''), p_bill->>'pole', nullif(p_bill->>'project_id', '')::uuid,
            coalesce(nullif(p_bill->>'bill_date', '')::date, current_date), nullif(p_bill->>'due_date', '')::date, nullif(p_bill->>'notes', '')) returning id into v_id;
  else
    update public.acct_bills set supplier_id = (p_bill->>'supplier_id')::uuid, supplier_ref = nullif(p_bill->>'supplier_ref', ''), pole = p_bill->>'pole',
      project_id = nullif(p_bill->>'project_id', '')::uuid, bill_date = coalesce(nullif(p_bill->>'bill_date', '')::date, bill_date), due_date = nullif(p_bill->>'due_date', '')::date,
      notes = nullif(p_bill->>'notes', '') where id = v_id;
    if not found then raise exception 'facture introuvable'; end if;
    delete from public.acct_bill_lines where bill_id = v_id;
  end if;
  insert into public.acct_bill_lines (bill_id, designation, amount_ht, vat_rate, account_number)
  select v_id, l->>'designation', (l->>'amount_ht')::numeric, (l->>'vat_rate')::numeric, l->>'account_number' from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

-- Payload e-facture neutre (point d'extension)
create function public.acct_einvoice_payload(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('schema', 'odef.einvoice.v1', 'type', i.doc_type, 'number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'currency', 'XOF',
    'seller', jsonb_build_object('name', s.legal_name, 'tax_id', s.tax_id, 'rccm', s.rccm, 'address', s.address),
    'buyer', jsonb_build_object('name', p.name, 'tax_id', p.tax_id, 'address', p.address),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('designation', l.designation, 'qty', l.qty, 'unit_price', l.unit_price, 'vat_rate', l.vat_rate) order by l.id), '[]')
              from public.acct_invoice_lines l where l.invoice_id = i.id),
    'totals', jsonb_build_object('ht', i.total_ht, 'vat', i.total_vat, 'ttc', i.total_ttc), 'original_number', (select number from public.acct_invoices o where o.id = i.original_id))
  from public.acct_invoices i left join public.tenant_settings s on s.tenant_id = i.tenant_id left join public.parties p on p.id = i.party_id
  where i.id = p_id and i.tenant_id = public.auth_tenant() $$;

create function public.acct_issue_invoice(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); inv public.acct_invoices; r record; o public.acct_invoices; v_lines jsonb := '[]'; v_ht numeric := 0; v_vat numeric := 0; v_ttc numeric;
  v_sign int; v_yr text; v_num text; v_entry uuid; v_n int;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into inv from public.acct_invoices where id = p_id and tenant_id = t for update;
  if not found or inv.status <> 'brouillon' then raise exception 'facture non émettable'; end if;
  if inv.party_id is null or inv.pole is null then raise exception 'client et pôle obligatoires'; end if;
  if not exists (select 1 from public.acct_invoice_lines where invoice_id = p_id) then raise exception 'facture vide'; end if;
  v_sign := case when inv.doc_type = 'avoir' then -1 else 1 end;
  for r in select account_number a, sum(round(qty * unit_price)) amt from public.acct_invoice_lines where invoice_id = p_id group by 1 having sum(round(qty * unit_price)) <> 0 loop
    v_ht := v_ht + r.amt;
    v_lines := v_lines || jsonb_build_object('account', r.a, 'pole', inv.pole, 'project_id', inv.project_id,
      case when r.amt * v_sign > 0 then 'credit' else 'debit' end, abs(r.amt), 'label', inv.doc_type);
  end loop;
  for r in select vat_rate vr, sum(round(qty * unit_price)) base from public.acct_invoice_lines where invoice_id = p_id group by 1 loop
    v_n := round(r.base * r.vr / 100); v_vat := v_vat + v_n;
    if v_n <> 0 then v_lines := v_lines || jsonb_build_object('account', '443', case when v_n * v_sign > 0 then 'credit' else 'debit' end, abs(v_n), 'label', 'TVA facturée'); end if;
  end loop;
  v_ttc := v_ht + v_vat;
  if v_ttc <= 0 then raise exception 'total TTC doit être positif'; end if;
  v_lines := v_lines || jsonb_build_object('account', '411', case when v_sign > 0 then 'debit' else 'credit' end, v_ttc, 'party_id', inv.party_id, 'pole', inv.pole, 'project_id', inv.project_id);
  if inv.doc_type = 'avoir' then
    select * into o from public.acct_invoices where id = inv.original_id and tenant_id = t for update;
    if not found or o.status not in ('emise','payee_partielle') or v_ttc > o.total_ttc - o.paid then raise exception 'avoir supérieur au solde de la facture d''origine'; end if;
  end if;
  v_yr := to_char(inv.invoice_date, 'YYYY');
  v_num := case when inv.doc_type = 'avoir' then 'AV' else 'FA' end || '-' || v_yr || '-' || lpad(public.acct_next(t, 'I-' || inv.doc_type || '-' || v_yr)::text, 5, '0');
  v_entry := public.acct_post(t, 'VE', inv.invoice_date, (case when inv.doc_type = 'avoir' then 'Avoir ' else 'Facture ' end) || v_num, v_num, 'invoice', p_id, v_lines);
  perform set_config('acct.internal', '1', true);
  update public.acct_invoices set number = v_num, total_ht = v_ht, total_vat = v_vat, total_ttc = v_ttc, entry_id = v_entry, issued_at = now(),
    due_date = coalesce(due_date, invoice_date + 30),
    status = case when inv.doc_type = 'avoir' then 'payee' else 'emise' end, paid = case when inv.doc_type = 'avoir' then v_ttc else 0 end where id = p_id;
  if inv.doc_type = 'avoir' then
    update public.acct_invoices set paid = paid + v_ttc, status = case when paid + v_ttc >= total_ttc then 'payee' else 'payee_partielle' end where id = inv.original_id;
  end if;
  if exists (select 1 from public.tenant_settings where tenant_id = t and einvoice_enabled) then
    update public.acct_invoices set einvoice_status = 'pending' where id = p_id;
    insert into public.acct_einvoice_outbox (tenant_id, invoice_id, provider, payload)
    values (t, p_id, (select einvoice_provider from public.tenant_settings where tenant_id = t), public.acct_einvoice_payload(p_id));
  end if;
  return v_num;
end $$;

create function public.acct_credit_note(p_invoice uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.acct_invoices; v_id uuid := gen_random_uuid();
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.acct_invoices where id = p_invoice and tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');
  if not found then raise exception 'avoir impossible sur cette facture'; end if;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, doc_type, party_id, pole, project_id, invoice_date, original_id, notes)
  values (v_id, t, 'avoir', o.party_id, o.pole, o.project_id, current_date, o.id, 'Avoir sur ' || o.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, designation, qty, unit_price, vat_rate, account_number from public.acct_invoice_lines where invoice_id = p_invoice;
  return v_id;
end $$;

create function public.acct_invoice_from_sale(p_sale uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.mat_sales; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into s from public.mat_sales where id = p_sale and tenant_id = t and status = 'livre';
  if not found then raise exception 'vente non livrée'; end if;
  if s.channel = 'chantier_interne' then raise exception 'vente interne : pas de facture (transfert analytique)'; end if;
  if s.customer_id is null then raise exception 'client obligatoire pour facturer'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, source_sale_id, notes) values (v_id, t, s.customer_id, 'materiaux', current_date, p_sale, 'Vente ' || s.number || ' / ' || coalesce(s.delivery_number, ''));
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, p.name, l.qty, l.unit_price, coalesce(v_vat, 18), '701' from public.mat_sale_lines l join public.mat_products p on p.id = l.product_id where l.sale_id = p_sale;
  if s.discount > 0 then insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number) values (t, v_id, 'Remise commerciale', 1, -s.discount, coalesce(v_vat, 18), '701'); end if;
  return v_id;
end $$;

create function public.acct_post_bill(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); b public.acct_bills; r record; v_lines jsonb := '[]'; v_ht numeric := 0; v_vat numeric := 0; v_n numeric; v_num text; v_entry uuid; v_yr text;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into b from public.acct_bills where id = p_id and tenant_id = t for update;
  if not found or b.status <> 'brouillon' then raise exception 'facture non comptabilisable'; end if;
  for r in select account_number a, sum(amount_ht) amt from public.acct_bill_lines where bill_id = p_id group by 1 loop
    v_ht := v_ht + r.amt; v_lines := v_lines || jsonb_build_object('account', r.a, 'debit', r.amt, 'pole', b.pole, 'project_id', b.project_id);
  end loop;
  if v_ht = 0 then raise exception 'facture vide'; end if;
  for r in select vat_rate vr, sum(amount_ht) base from public.acct_bill_lines where bill_id = p_id group by 1 loop
    v_n := round(r.base * r.vr / 100); v_vat := v_vat + v_n;
    if v_n > 0 then v_lines := v_lines || jsonb_build_object('account', '4452', 'debit', v_n, 'label', 'TVA récupérable sur achats'); end if;
  end loop;
  v_lines := v_lines || jsonb_build_object('account', '401', 'credit', v_ht + v_vat, 'party_id', b.supplier_id);
  v_yr := to_char(b.bill_date, 'YYYY');
  v_num := 'AF-' || v_yr || '-' || lpad(public.acct_next(t, 'B-' || v_yr)::text, 5, '0');
  v_entry := public.acct_post(t, 'AC', b.bill_date, 'Facture fournisseur ' || coalesce(b.supplier_ref, v_num), coalesce(b.supplier_ref, v_num), 'bill', p_id, v_lines);
  perform set_config('acct.internal', '1', true);
  update public.acct_bills set number = v_num, total_ht = v_ht, total_vat = v_vat, total_ttc = v_ht + v_vat, entry_id = v_entry, status = 'comptabilisee', due_date = coalesce(due_date, bill_date + 30) where id = p_id;
  return v_num;
end $$;

-- Règlements
create function public.acct_finalize_payment(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare p public.acct_payments; c public.acct_cash_accounts; v_lines jsonb; v_entry uuid; v_ttc numeric; v_paid numeric;
begin
  select * into p from public.acct_payments where id = p_id and status in ('en_validation', 'enregistre') and entry_id is null for update;
  if not found then return; end if;
  select * into c from public.acct_cash_accounts where id = p.cash_account_id;
  perform set_config('acct.internal', '1', true);
  if p.kind = 'client' then
    v_lines := jsonb_build_array(jsonb_build_object('account', c.gl_account, 'debit', p.amount, 'cash_account_id', c.id),
                                 jsonb_build_object('account', case when p.invoice_id is null then '419' else '411' end, 'credit', p.amount, 'party_id', p.party_id));
    if p.invoice_id is not null then
      select total_ttc, paid into v_ttc, v_paid from public.acct_invoices where id = p.invoice_id for update;
      if p.amount > v_ttc - v_paid then raise exception 'règlement supérieur au solde de la facture'; end if;
      update public.acct_invoices set paid = paid + p.amount, status = case when paid + p.amount >= total_ttc then 'payee' else 'payee_partielle' end where id = p.invoice_id;
    end if;
  else
    v_lines := jsonb_build_array(jsonb_build_object('account', case when p.bill_id is null then '409' else '401' end, 'debit', p.amount, 'party_id', p.party_id),
                                 jsonb_build_object('account', c.gl_account, 'credit', p.amount, 'cash_account_id', c.id));
    if p.bill_id is not null then
      select total_ttc, paid into v_ttc, v_paid from public.acct_bills where id = p.bill_id for update;
      if p.amount > v_ttc - v_paid then raise exception 'règlement supérieur au solde de la facture'; end if;
      update public.acct_bills set paid = paid + p.amount, status = case when paid + p.amount >= total_ttc then 'payee' else 'payee_partielle' end where id = p.bill_id;
    end if;
  end if;
  v_entry := public.acct_post(p.tenant_id, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p.pay_date,
    (case when p.kind = 'client' then 'Encaissement ' else 'Paiement ' end) || coalesce(p.ref, p.method), p.ref, 'payment', p.id, v_lines);
  update public.acct_payments set entry_id = v_entry, status = 'enregistre' where id = p_id;
end $$;

create function public.acct_record_payment(p_kind text, p_party uuid, p_invoice uuid, p_bill uuid, p_cash uuid, p_amount numeric, p_date date, p_method text, p_ref text)
returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid(); v_apr uuid; v_st text; v_party uuid := p_party; v_out numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.acct_cash_accounts where id = p_cash and tenant_id = t and active) then raise exception 'compte de trésorerie invalide'; end if;
  if p_kind = 'client' and p_invoice is not null then
    select party_id, total_ttc - paid into v_party, v_out from public.acct_invoices where id = p_invoice and tenant_id = t and doc_type = 'facture' and status in ('emise', 'payee_partielle');
    if v_party is null then raise exception 'facture non réglable'; end if;
  elsif p_kind = 'fournisseur' and p_bill is not null then
    select supplier_id, total_ttc - paid into v_party, v_out from public.acct_bills where id = p_bill and tenant_id = t and status in ('comptabilisee', 'payee_partielle');
    if v_party is null then raise exception 'facture non réglable'; end if;
  end if;
  if v_out is not null and p_amount > v_out then raise exception 'montant supérieur au solde (%)', v_out; end if;
  if v_party is null or not exists (select 1 from public.parties where id = v_party and tenant_id = t) then raise exception 'tiers invalide'; end if;
  insert into public.acct_payments (id, tenant_id, kind, party_id, invoice_id, bill_id, cash_account_id, amount, pay_date, method, ref, status)
  values (v_id, t, p_kind, v_party, case when p_kind = 'client' then p_invoice end, case when p_kind = 'fournisseur' then p_bill end, p_cash, p_amount, p_date, p_method, left(p_ref, 60), 'en_validation');
  if p_kind = 'fournisseur' then
    v_apr := public.request_approval('paiement_fournisseur', null, 'acct_payments', v_id::text, 'Paiement fournisseur ' || coalesce(p_ref, ''), p_amount);
    perform set_config('acct.internal', '1', true);
    update public.acct_payments set approval_id = v_apr where id = v_id;
    select status into v_st from public.approvals where id = v_apr;
    if v_st <> 'approved' then return 'en_validation'; end if;
  end if;
  perform public.acct_finalize_payment(v_id);
  return 'enregistre';
end $$;

create function public.acct_on_approval() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = old.status or old.status <> 'pending' or new.entity is distinct from 'acct_payments' then return null; end if;
  perform set_config('acct.internal', '1', true);
  if new.status = 'approved' then perform public.acct_finalize_payment(new.entity_id::uuid);
  else update public.acct_payments set status = 'rejete' where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation'; end if;
  return null;
end $$;
create trigger acct_on_approval after update of status on public.approvals for each row execute function public.acct_on_approval();

-- Trésorerie : opérations diverses, transferts, pointage
create function public.acct_cash_operation(p_kind text, p_cash uuid, p_amount numeric, p_date date, p_label text, p_account text, p_pole text, p_project uuid, p_party uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.acct_cash_accounts; v_lines jsonb;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.acct_cash_accounts where id = p_cash and tenant_id = t and active;
  if not found then raise exception 'compte de trésorerie invalide'; end if;
  if p_kind not in ('encaissement', 'decaissement') or p_amount is null or p_amount <= 0 then raise exception 'opération invalide'; end if;
  v_lines := jsonb_build_array(
    jsonb_build_object('account', c.gl_account, case when p_kind = 'encaissement' then 'debit' else 'credit' end, p_amount, 'cash_account_id', c.id),
    jsonb_build_object('account', p_account, case when p_kind = 'encaissement' then 'credit' else 'debit' end, p_amount, 'pole', p_pole, 'project_id', p_project, 'party_id', p_party));
  return public.acct_post(t, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p_date, p_label, null, null, null, v_lines);
end $$;

create function public.acct_cash_transfer(p_from uuid, p_to uuid, p_amount numeric, p_date date, p_label text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); a public.acct_cash_accounts; b public.acct_cash_accounts;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into a from public.acct_cash_accounts where id = p_from and tenant_id = t and active;
  select * into b from public.acct_cash_accounts where id = p_to and tenant_id = t and active;
  if a.id is null or b.id is null or a.id = b.id or p_amount is null or p_amount <= 0 then raise exception 'transfert invalide'; end if;
  return public.acct_post(t, 'OD', p_date, coalesce(nullif(p_label, ''), 'Virement interne ' || a.name || ' → ' || b.name), null, null, null, jsonb_build_array(
    jsonb_build_object('account', '585', 'debit', p_amount), jsonb_build_object('account', a.gl_account, 'credit', p_amount, 'cash_account_id', a.id),
    jsonb_build_object('account', b.gl_account, 'debit', p_amount, 'cash_account_id', b.id), jsonb_build_object('account', '585', 'credit', p_amount)));
end $$;

create function public.acct_reconcile(p_lines uuid[], p_date date) returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  perform set_config('acct.internal', '1', true);
  update public.acct_lines set reconciled_at = p_date where id = any(p_lines) and tenant_id = public.auth_tenant() and cash_account_id is not null
    and exists (select 1 from public.acct_cash_accounts c where c.id = cash_account_id and c.kind <> 'caisse');
  get diagnostics n = row_count;
  return n;
end $$;

-- Rapports (security invoker)
create function public.acct_balance(p_from date, p_to date) returns table (account text, label text, debit numeric, credit numeric)
language sql stable as $$
  select l.account, a.label, sum(l.debit), sum(l.credit) from public.acct_lines l
  join public.acct_entries e on e.id = l.entry_id join public.acct_accounts a on a.tenant_id = l.tenant_id and a.number = l.account
  where e.entry_date between p_from and p_to group by l.account, a.label order by l.account $$;

create function public.acct_pole_result(p_from date, p_to date) returns table (pole text, produits numeric, charges numeric, resultat numeric, interne_produits numeric, interne_charges numeric)
language sql stable as $$
  with ext as (
    select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id where e.entry_date between p_from and p_to and l.pole is not null group by l.pole),
  inn as (select from_pole pole, amount ip, 0::numeric ic from public.acct_internal_transfers where transfer_date between p_from and p_to
          union all select to_pole, 0, amount from public.acct_internal_transfers where transfer_date between p_from and p_to),
  innagg as (select pole, sum(ip) ip, sum(ic) ic from inn group by pole)
  select m.code, coalesce(ext.p, 0), coalesce(ext.c, 0), coalesce(ext.p, 0) - coalesce(ext.c, 0), coalesce(innagg.ip, 0), coalesce(innagg.ic, 0)
  from public.modules m left join ext on ext.pole = m.code left join innagg on innagg.pole = m.code order by m.sort $$;

create function public.acct_forecast(p_weeks int default 8) returns table (week_start date, inflow numeric, outflow numeric)
language sql stable as $$
  with w as (select (date_trunc('week', current_date)::date + 7 * g) as ws from generate_series(0, greatest(p_weeks, 1) - 1) g),
  inflow as (select greatest(coalesce(due_date, invoice_date), date_trunc('week', current_date)::date) d, total_ttc - paid amt from public.acct_invoices where doc_type = 'facture' and status in ('emise','payee_partielle')),
  outflow as (select greatest(coalesce(due_date, bill_date), date_trunc('week', current_date)::date) d, total_ttc - paid amt from public.acct_bills where status in ('comptabilisee','payee_partielle'))
  select w.ws, coalesce((select sum(amt) from inflow where d >= w.ws and d < w.ws + 7), 0), coalesce((select sum(amt) from outflow where d >= w.ws and d < w.ws + 7), 0) from w order by w.ws $$;

create view public.acct_cash_balance with (security_invoker = true) as
select c.*, coalesce(sum(l.debit - l.credit), 0) as balance from public.acct_cash_accounts c left join public.acct_lines l on l.cash_account_id = c.id group by c.id;
create view public.acct_invoice_summary with (security_invoker = true) as
select i.*, coalesce(i.total_ttc, (select round(sum(round(l.qty * l.unit_price) * (1 + l.vat_rate / 100))) from public.acct_invoice_lines l where l.invoice_id = i.id)) as ttc_preview
from public.acct_invoices i;

-- Mise à jour 0004 : vente interne => transfert analytique (hors grand livre)
create or replace function public.mat_do_deliver(p_sale uuid, p_reserved boolean) returns void language plpgsql security definer set search_path = '' as $$
declare s public.mat_sales; l record; v_cost numeric; v_bl text; n int; v_total numeric;
begin
  select * into s from public.mat_sales where id = p_sale for update;
  perform set_config('mat.internal', '1', true);
  if p_reserved then perform public.mat_reserve(p_sale, -1); end if;
  for l in select * from public.mat_sale_lines where sale_id = p_sale loop
    v_cost := public.mat_post_movement(s.tenant_id, l.product_id, case when s.channel = 'chantier_interne' then 'sortie_chantier' else 'sortie_vente' end,
      -l.qty, 0, 'mat_sales', p_sale, s.project_id, 'Vente ' || s.number);
    update public.mat_sale_lines set unit_cost = v_cost where id = l.id;
  end loop;
  perform pg_advisory_xact_lock(hashtext(s.tenant_id::text || 'bl'));
  select coalesce(max(substring(delivery_number from '(\d+)$')::int), 0) + 1 into n from public.mat_sales where tenant_id = s.tenant_id;
  v_bl := 'BL-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  update public.mat_sales set status = 'livre', delivered_at = now(), delivery_number = v_bl where id = p_sale;
  if s.channel = 'chantier_interne' then
    select round(coalesce(sum(qty * unit_price), 0) - s.discount) into v_total from public.mat_sale_lines where sale_id = p_sale;
    if v_total > 0 then
      insert into public.btp_expenses (tenant_id, project_id, category, label, supplier, amount, paid, created_by, source_sale_id)
      values (s.tenant_id, s.project_id, 'materiaux', 'Matériaux ' || s.number || ' (interne)', 'Pôle matériaux', v_total, false, auth.uid(), p_sale);
      insert into public.acct_internal_transfers (tenant_id, from_pole, to_pole, project_id, amount, source_type, source_id, label)
      values (s.tenant_id, 'materiaux', 'btp', s.project_id, v_total, 'mat_sales', p_sale, 'Vente interne ' || s.number);
    end if;
  end if;
end $$;


-- ===== Plan comptable SYSCOHADA révisé — socle initial, À VALIDER par l'expert-comptable =====
create function public.seed_compta(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_y int := extract(year from current_date);
begin
  insert into public.acct_accounts (tenant_id, number, label, postable)
  select p_tenant, n, l, true from (values
    ('101','Capital social'),('111','Réserve légale'),('118','Autres réserves'),('121','Report à nouveau créditeur'),('129','Report à nouveau débiteur'),
    ('131','Résultat net de l''exercice : bénéfice'),('139','Résultat net de l''exercice : perte'),('162','Emprunts auprès des établissements de crédit'),
    ('22','Terrains'),('23','Bâtiments, installations techniques et agencements'),('241','Matériel et outillage industriel et commercial'),
    ('244','Matériel et mobilier'),('245','Matériel de transport'),('28','Amortissements des immobilisations'),
    ('311','Marchandises'),
    ('401','Fournisseurs, dettes en compte'),('408','Fournisseurs, factures non parvenues'),('409','Fournisseurs débiteurs : avances et acomptes versés'),
    ('411','Clients'),('416','Clients douteux ou litigieux'),('419','Clients créditeurs : avances et acomptes reçus'),
    ('421','Personnel, avances et acomptes'),('422','Personnel, rémunérations dues'),('431','Sécurité sociale'),
    ('441','État, impôt sur les bénéfices'),('443','État, TVA facturée'),('444','État, TVA due ou crédit de TVA'),('4451','État, TVA récupérable sur immobilisations'),
    ('4452','État, TVA récupérable sur achats'),('447','État, impôts retenus à la source'),
    ('521','Banques locales'),('54','Instruments de monnaie électronique'),('571','Caisse'),('585','Virements de fonds'),
    ('601','Achats de marchandises'),('6031','Variations des stocks de marchandises'),('604','Achats stockés de matières et fournitures consommables'),('605','Autres achats'),
    ('611','Transports sur achats'),('612','Transports sur ventes'),('614','Transports du personnel'),
    ('621','Sous-traitance générale'),('622','Locations et charges locatives'),('624','Entretien, réparations et maintenance'),('625','Primes d''assurance'),
    ('627','Publicité, publications, relations publiques'),('628','Frais de télécommunications'),('631','Frais bancaires'),('641','Impôts et taxes directs'),
    ('661','Rémunérations directes versées au personnel national'),('664','Charges sociales'),('671','Intérêts des emprunts'),('681','Dotations aux amortissements d''exploitation'),
    ('701','Ventes de marchandises'),('702','Ventes de produits finis'),('705','Travaux facturés'),('706','Services vendus'),('707','Produits accessoires'),
    ('758','Produits divers'),('771','Intérêts de prêts et créances'),('891','Impôts sur les bénéfices')) v(n, l)
  on conflict do nothing;
  insert into public.acct_journals (tenant_id, code, label) values (p_tenant,'VE','Journal des ventes'),(p_tenant,'AC','Journal des achats'),(p_tenant,'CA','Journal de caisse'),
    (p_tenant,'BQ','Journal de banque'),(p_tenant,'OD','Opérations diverses'),(p_tenant,'AN','À-nouveaux') on conflict do nothing;
  insert into public.tenant_settings (tenant_id) values (p_tenant) on conflict do nothing;
  insert into public.acct_years (tenant_id, label, start_date, end_date) values (p_tenant, v_y::text, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) on conflict do nothing;
  insert into public.acct_cash_accounts (tenant_id, name, kind, gl_account) values (p_tenant, 'Caisse principale', 'caisse', '571'), (p_tenant, 'Banque principale', 'banque', '521') on conflict do nothing;
end $$;

-- Audit
create trigger audit_acct_invoices after insert or update or delete on public.acct_invoices for each row execute function public.audit_row('compta');
create trigger audit_acct_bills    after insert or update or delete on public.acct_bills    for each row execute function public.audit_row('compta');
create trigger audit_acct_payments after insert or update or delete on public.acct_payments for each row execute function public.audit_row('compta');
create trigger audit_acct_accounts after insert or update or delete on public.acct_accounts for each row execute function public.audit_row('compta');
create trigger audit_acct_cash     after insert or update or delete on public.acct_cash_accounts for each row execute function public.audit_row('compta');

-- RLS
do $$
declare t text;
begin
  foreach t in array array['tenant_settings','acct_accounts','acct_journals','acct_years','acct_counters','acct_cash_accounts','acct_entries','acct_lines','acct_invoices','acct_invoice_lines',
    'acct_einvoice_outbox','acct_bills','acct_bill_lines','acct_payments','acct_internal_transfers'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    if t <> 'acct_counters' then
      execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and %s)', t||'_s', t,
        case when t = 'tenant_settings' then 'public.has_any_module()' when t = 'acct_einvoice_outbox' then 'public.acct_can(''write'')' else 'public.acct_can(''read'')' end);
    end if;
    if t in ('acct_accounts','acct_cash_accounts','acct_invoices','acct_invoice_lines','acct_bills','acct_bill_lines') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.acct_can(''write''))', t||'_i', t);
      execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.acct_can(''write'')) with check (tenant_id = public.auth_tenant() and public.acct_can(''write''))', t||'_u', t);
    end if;
    if t in ('acct_invoice_lines','acct_bill_lines','acct_invoices','acct_bills') then
      execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.acct_can(''write''))', t||'_d', t);
    end if;
  end loop;
end $$;
create policy tenant_settings_u on public.tenant_settings for update to authenticated using (tenant_id = public.auth_tenant() and public.acct_can('write')) with check (tenant_id = public.auth_tenant() and public.acct_can('write'));

-- Compta : écritures et statuts gérés par le serveur uniquement
revoke insert, update, delete on public.acct_journals, public.acct_years, public.acct_counters, public.acct_entries, public.acct_lines, public.acct_payments,
  public.acct_internal_transfers, public.acct_einvoice_outbox from authenticated;
revoke insert, update, delete on public.acct_accounts, public.acct_cash_accounts from authenticated;
revoke update on public.tenant_settings from authenticated;
revoke insert, update on public.acct_invoices, public.acct_bills from authenticated;
grant insert (number, label, postable, active), update (label, postable, active) on public.acct_accounts to authenticated;
grant insert (name, kind, gl_account, active), update (name, active) on public.acct_cash_accounts to authenticated;
grant update (legal_name, tax_id, rccm, tax_regime, address, phone, email, vat_rate, invoice_footer, einvoice_enabled, einvoice_provider) on public.tenant_settings to authenticated;
grant insert (party_id, pole, project_id, invoice_date, due_date, notes), update (party_id, pole, project_id, invoice_date, due_date, notes) on public.acct_invoices to authenticated;
grant insert (supplier_id, supplier_ref, pole, project_id, bill_date, due_date, notes), update (supplier_id, supplier_ref, pole, project_id, bill_date, due_date, notes) on public.acct_bills to authenticated;
grant insert, update, delete on public.acct_invoice_lines, public.acct_bill_lines to authenticated;
grant delete on public.acct_invoices, public.acct_bills to authenticated;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
grant select on public.acct_cash_balance, public.acct_invoice_summary to authenticated;
revoke all on public.acct_cash_balance, public.acct_invoice_summary from anon;

revoke execute on all functions in schema public from public, anon;
grant execute on function public.acct_can(text), public.acct_manual_entry(text,date,text,text,jsonb), public.acct_reverse(uuid,date,text), public.acct_open_year(text,date,date),
  public.acct_set_year_closed(uuid,boolean), public.acct_save_invoice(jsonb,jsonb), public.acct_save_bill(jsonb,jsonb), public.acct_issue_invoice(uuid), public.acct_credit_note(uuid),
  public.acct_invoice_from_sale(uuid), public.acct_post_bill(uuid), public.acct_record_payment(text,uuid,uuid,uuid,uuid,numeric,date,text,text),
  public.acct_cash_operation(text,uuid,numeric,date,text,text,text,uuid,uuid), public.acct_cash_transfer(uuid,uuid,numeric,date,text), public.acct_reconcile(uuid[],date),
  public.acct_balance(date,date), public.acct_pole_result(date,date), public.acct_forecast(int) to authenticated;
-- J5 : cockpit DG (consolidation hors opérations internes, alertes)
-- Un seul appel RPC, lecture seule, réservé admin/owner, filtré par tenant.
create function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'alerts', v_alerts);
  return r;
end $$;

revoke execute on function public.dg_cockpit(date, date) from public, anon;
grant execute on function public.dg_cockpit(date, date) to authenticated;
-- J6 : Engins (parc, contrats de location, heures, maintenance) + Transport (véhicules, chauffeurs, voyages, coûts)
-- Même pattern que Matériaux : RLS partout, statuts/numéros/totaux gérés par RPC SECURITY DEFINER.

-- ===================== ENGINS =====================
create table public.eng_machines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (length(code) between 1 and 30), name text not null check (length(name) between 2 and 120),
  kind text not null default 'autre' check (kind in ('poclain','bulldozer','camion_benne','chargeuse','compacteur','autre')),
  plate text check (length(plate) <= 20),
  status text not null default 'disponible' check (status in ('disponible','loue','maintenance','hors_service')),
  hourly_rate numeric(15,0) not null default 0 check (hourly_rate >= 0), daily_rate numeric(15,0) not null default 0 check (daily_rate >= 0),
  hour_meter numeric(10,1) not null default 0 check (hour_meter >= 0), next_service_hours numeric(10,1) check (next_service_hours >= 0),
  active boolean not null default true, created_at timestamptz not null default now(),
  unique (tenant_id, code), unique (id, tenant_id)
);
create table public.eng_contracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, machine_id uuid not null, customer_id uuid references public.parties(id), project_id uuid,
  start_date date not null default current_date, end_date date not null,
  rate_type text not null default 'jour' check (rate_type in ('heure','jour','forfait')), rate numeric(15,0) not null check (rate >= 0),
  operator text check (length(operator) <= 120),
  status text not null default 'brouillon' check (status in ('brouillon','actif','termine','annule')),
  started_at timestamptz, closed_on date, total numeric(15,0), billed_qty numeric(10,1), invoice_id uuid,
  notes text check (length(notes) <= 1000), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (end_date >= start_date),
  check (customer_id is not null or project_id is not null),
  foreign key (machine_id, tenant_id) references public.eng_machines(id, tenant_id)
);
create index on public.eng_contracts (tenant_id, status, end_date);
create index on public.eng_contracts (machine_id, start_date);
create table public.eng_hours (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, contract_id uuid not null, work_date date not null,
  hours numeric(4,1) not null check (hours > 0 and hours <= 24), fuel_liters numeric(7,1) not null default 0 check (fuel_liters >= 0),
  operator text check (length(operator) <= 120), note text check (length(note) <= 300),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (contract_id, tenant_id) references public.eng_contracts(id, tenant_id)
);
create index on public.eng_hours (contract_id, work_date);
create table public.eng_maintenance (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, machine_id uuid not null, done_on date not null default current_date,
  kind text not null check (kind in ('preventive','corrective')), description text not null check (length(description) between 2 and 500),
  cost numeric(15,0) not null default 0 check (cost >= 0), hour_meter numeric(10,1), next_due_hours numeric(10,1), supplier text check (length(supplier) <= 160),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (machine_id, tenant_id) references public.eng_machines(id, tenant_id)
);
create index on public.eng_maintenance (machine_id, done_on desc);

-- ===================== TRANSPORT =====================
create table public.trp_vehicles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  plate text not null check (length(plate) between 3 and 20), name text check (length(name) <= 120),
  kind text not null default 'camion_benne' check (kind in ('camion_benne','camion_plateau','pickup','autre')),
  capacity_t numeric(6,2) check (capacity_t > 0),
  status text not null default 'disponible' check (status in ('disponible','en_mission','maintenance','hors_service')),
  insurance_expiry date, inspection_expiry date, active boolean not null default true, created_at timestamptz not null default now(),
  unique (tenant_id, plate), unique (id, tenant_id)
);
create table public.trp_drivers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 120), phone text check (length(phone) <= 30),
  licence_no text check (length(licence_no) <= 40), licence_expiry date, active boolean not null default true, created_at timestamptz not null default now(),
  unique (id, tenant_id)
);
create table public.trp_trips (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, trip_date date not null default current_date, vehicle_id uuid not null, driver_id uuid,
  customer_id uuid references public.parties(id), project_id uuid,
  origin text not null check (length(origin) between 2 and 200), destination text not null check (length(destination) between 2 and 200),
  cargo text check (length(cargo) <= 200), qty numeric(10,2) check (qty >= 0), unit text check (length(unit) <= 12), km numeric(7,1) check (km >= 0),
  price numeric(15,0) not null default 0 check (price >= 0), fuel_cost numeric(15,0) not null default 0 check (fuel_cost >= 0), other_cost numeric(15,0) not null default 0 check (other_cost >= 0),
  status text not null default 'planifie' check (status in ('planifie','en_cours','livre','annule')),
  delivered_at timestamptz, delivery_number text, invoice_id uuid, notes text check (length(notes) <= 1000),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (customer_id is not null or project_id is not null),
  foreign key (vehicle_id, tenant_id) references public.trp_vehicles(id, tenant_id),
  foreign key (driver_id, tenant_id) references public.trp_drivers(id, tenant_id)
);
create index on public.trp_trips (tenant_id, status, trip_date desc);
create table public.trp_costs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  vehicle_id uuid not null, cost_date date not null default current_date,
  kind text not null check (kind in ('carburant','entretien','reparation','assurance','peage','autre')),
  amount numeric(15,0) not null check (amount > 0), liters numeric(7,1) check (liters > 0), note text check (length(note) <= 300),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (vehicle_id, tenant_id) references public.trp_vehicles(id, tenant_id)
);
create index on public.trp_costs (vehicle_id, cost_date desc);

-- ===================== Numérotation + garde de planning =====================
create function public.ops_set_number() returns trigger language plpgsql security definer set search_path = '' as $$
declare yy text := to_char(now(), 'YY');
begin
  if tg_table_name = 'eng_contracts' then new.number := 'LOC-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'LOC-' || yy)::text, 3, '0');
  else new.number := 'TRP-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'TRP-' || yy)::text, 4, '0'); end if;
  return new;
end $$;
create trigger eng_contracts_number before insert on public.eng_contracts for each row execute function public.ops_set_number();
create trigger trp_trips_number before insert on public.trp_trips for each row execute function public.ops_set_number();

create function public.eng_check_overlap() returns trigger language plpgsql security definer set search_path = '' as $$
declare c record;
begin
  if new.status in ('brouillon','actif') then
    select number into c from public.eng_contracts o where o.tenant_id = new.tenant_id and o.machine_id = new.machine_id and o.id <> new.id and o.status in ('brouillon','actif')
      and daterange(o.start_date, o.end_date, '[]') && daterange(new.start_date, new.end_date, '[]') limit 1;
    if found then raise exception 'engin déjà réservé sur cette période (contrat %)', c.number; end if;
  end if;
  if new.project_id is not null and not exists (select 1 from public.btp_projects where id = new.project_id and tenant_id = new.tenant_id) then raise exception 'chantier invalide'; end if;
  return new;
end $$;
create trigger eng_contracts_overlap before insert or update of machine_id, start_date, end_date, status on public.eng_contracts for each row execute function public.eng_check_overlap();

create function public.trp_check_trip() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.project_id is not null and not exists (select 1 from public.btp_projects where id = new.project_id and tenant_id = new.tenant_id) then raise exception 'chantier invalide'; end if;
  return new;
end $$;
create trigger trp_trips_check before insert or update of project_id on public.trp_trips for each row execute function public.trp_check_trip();

-- Charge interne vers un chantier BTP (charge BTP + transfert analytique hors grand livre)
create function public.ops_internal_charge(p_tenant uuid, p_project uuid, p_from text, p_category text, p_label text, p_amount numeric, p_stype text, p_sid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_amount <= 0 then return; end if;
  insert into public.btp_expenses (tenant_id, project_id, category, label, supplier, amount, paid, created_by)
  values (p_tenant, p_project, p_category, p_label, 'Pôle ' || p_from, p_amount, false, auth.uid());
  insert into public.acct_internal_transfers (tenant_id, from_pole, to_pole, project_id, amount, source_type, source_id, label)
  values (p_tenant, p_from, 'btp', p_project, p_amount, p_stype, p_sid, p_label);
end $$;

-- ===================== RPC Engins =====================
create function public.eng_start_contract(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.eng_contracts; m public.eng_machines;
begin
  if not public.has_module('engins', 'write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.eng_contracts where id = p_id and tenant_id = t for update;
  if not found or c.status <> 'brouillon' then raise exception 'contrat introuvable ou déjà démarré'; end if;
  select * into m from public.eng_machines where id = c.machine_id for update;
  if m.status <> 'disponible' or not m.active then raise exception 'engin non disponible (%)', m.status; end if;
  update public.eng_contracts set status = 'actif', started_at = now() where id = p_id;
  update public.eng_machines set status = 'loue' where id = m.id;
  return c.number;
end $$;

create function public.eng_log_hours(p_contract uuid, p_date date, p_hours numeric, p_fuel numeric, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.eng_contracts;
begin
  if not public.has_module('engins', 'write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.eng_contracts where id = p_contract and tenant_id = t and status = 'actif' for update;
  if not found then raise exception 'contrat non actif'; end if;
  if p_date < c.start_date or p_date > current_date then raise exception 'date hors contrat'; end if;
  insert into public.eng_hours (tenant_id, contract_id, work_date, hours, fuel_liters, operator, note)
  values (t, p_contract, p_date, p_hours, coalesce(p_fuel, 0), c.operator, left(p_note, 300));
  update public.eng_machines set hour_meter = hour_meter + p_hours where id = c.machine_id;
end $$;

create function public.eng_close_contract(p_id uuid, p_end date default current_date) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.eng_contracts; m public.eng_machines; v_qty numeric; v_total numeric;
begin
  if not public.has_module('engins', 'write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.eng_contracts where id = p_id and tenant_id = t and status = 'actif' for update;
  if not found then raise exception 'contrat non actif'; end if;
  if p_end < c.start_date or p_end > current_date then raise exception 'date de fin invalide'; end if;
  select * into m from public.eng_machines where id = c.machine_id;
  if c.rate_type = 'heure' then select coalesce(sum(hours), 0) into v_qty from public.eng_hours where contract_id = p_id;
  elsif c.rate_type = 'jour' then v_qty := p_end - c.start_date + 1;
  else v_qty := 1; end if;
  v_total := round(v_qty * c.rate);
  update public.eng_contracts set status = 'termine', closed_on = p_end, total = v_total, billed_qty = v_qty where id = p_id;
  update public.eng_machines set status = 'disponible' where id = c.machine_id and status = 'loue';
  if c.customer_id is null then
    perform public.ops_internal_charge(t, c.project_id, 'engins', 'engins', 'Location ' || m.name || ' (' || c.number || ')', v_total, 'eng_contracts', p_id);
  end if;
  return v_total;
end $$;

create function public.eng_cancel_contract(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.eng_contracts;
begin
  if not public.has_module('engins', 'write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.eng_contracts where id = p_id and tenant_id = t and status in ('brouillon','actif') for update;
  if not found then raise exception 'contrat introuvable'; end if;
  if c.status = 'actif' and exists (select 1 from public.eng_hours where contract_id = p_id) then raise exception 'contrat avec heures saisies : clôturer plutôt qu''annuler'; end if;
  update public.eng_contracts set status = 'annule' where id = p_id;
  update public.eng_machines set status = 'disponible' where id = c.machine_id and status = 'loue';
end $$;

create function public.eng_set_machine_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('engins', 'write') then raise exception 'droit insuffisant'; end if;
  if p_status not in ('disponible','maintenance','hors_service') then raise exception 'statut invalide'; end if;
  if exists (select 1 from public.eng_contracts where machine_id = p_id and tenant_id = public.auth_tenant() and status = 'actif') then raise exception 'engin sous contrat actif'; end if;
  update public.eng_machines set status = p_status where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'engin introuvable'; end if;
end $$;

create function public.eng_add_maintenance(p_machine uuid, p_kind text, p_desc text, p_cost numeric, p_meter numeric, p_next numeric, p_supplier text) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if not public.has_module('engins', 'write') then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.eng_machines where id = p_machine and tenant_id = t) then raise exception 'engin introuvable'; end if;
  insert into public.eng_maintenance (tenant_id, machine_id, kind, description, cost, hour_meter, next_due_hours, supplier) values (t, p_machine, p_kind, p_desc, coalesce(p_cost, 0), p_meter, p_next, left(p_supplier, 160));
  update public.eng_machines set next_service_hours = coalesce(p_next, next_service_hours), hour_meter = greatest(hour_meter, coalesce(p_meter, 0)) where id = p_machine;
end $$;

create function public.eng_invoice_contract(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.eng_contracts; m public.eng_machines; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.eng_contracts where id = p_id and tenant_id = t and status = 'termine' for update;
  if not found then raise exception 'contrat non terminé'; end if;
  if c.customer_id is null then raise exception 'location interne : pas de facture (transfert analytique)'; end if;
  if c.invoice_id is not null then raise exception 'déjà facturé'; end if;
  select * into m from public.eng_machines where id = c.machine_id;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes) values (v_id, t, c.customer_id, 'engins', c.project_id, current_date, 'Contrat ' || c.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, 'Location ' || m.name || ' du ' || to_char(c.start_date, 'DD/MM/YYYY') || ' au ' || to_char(c.closed_on, 'DD/MM/YYYY') || ' (' || c.rate_type || ')', greatest(c.billed_qty, 0.1), c.rate, coalesce(v_vat, 18), '706');
  update public.eng_contracts set invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- ===================== RPC Transport =====================
create function public.trp_start_trip(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips; v public.trp_vehicles; d public.trp_drivers;
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status = 'planifie' for update;
  if not found then raise exception 'voyage introuvable ou déjà démarré'; end if;
  select * into v from public.trp_vehicles where id = tr.vehicle_id for update;
  if v.status <> 'disponible' or not v.active then raise exception 'véhicule non disponible (%)', v.status; end if;
  if v.insurance_expiry is not null and v.insurance_expiry < current_date then raise exception 'assurance du véhicule expirée'; end if;
  if v.inspection_expiry is not null and v.inspection_expiry < current_date then raise exception 'visite technique expirée'; end if;
  if tr.driver_id is not null then
    select * into d from public.trp_drivers where id = tr.driver_id;
    if d.licence_expiry is not null and d.licence_expiry < current_date then raise exception 'permis du chauffeur expiré'; end if;
    if exists (select 1 from public.trp_trips where driver_id = tr.driver_id and status = 'en_cours' and tenant_id = t) then raise exception 'chauffeur déjà en mission'; end if;
  end if;
  update public.trp_trips set status = 'en_cours' where id = p_id;
  update public.trp_vehicles set status = 'en_mission' where id = v.id;
end $$;

create function public.trp_complete_trip(p_id uuid, p_km numeric, p_fuel numeric, p_other numeric) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips; v_bl text; yy text := to_char(now(), 'YY');
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status = 'en_cours' for update;
  if not found then raise exception 'voyage non en cours'; end if;
  v_bl := 'BLT-' || yy || '-' || lpad(public.acct_next(t, 'BLT-' || yy)::text, 4, '0');
  update public.trp_trips set status = 'livre', delivered_at = now(), delivery_number = v_bl, km = coalesce(p_km, km), fuel_cost = coalesce(p_fuel, fuel_cost), other_cost = coalesce(p_other, other_cost) where id = p_id;
  update public.trp_vehicles set status = 'disponible' where id = tr.vehicle_id and status = 'en_mission';
  if tr.customer_id is null then
    perform public.ops_internal_charge(t, tr.project_id, 'transport', 'transport', 'Transport ' || tr.number || ' ' || tr.origin || ' → ' || tr.destination, tr.price, 'trp_trips', p_id);
  end if;
  return v_bl;
end $$;

create function public.trp_cancel_trip(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips;
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status in ('planifie','en_cours') for update;
  if not found then raise exception 'voyage introuvable'; end if;
  update public.trp_trips set status = 'annule' where id = p_id;
  update public.trp_vehicles set status = 'disponible' where id = tr.vehicle_id and status = 'en_mission';
end $$;

create function public.trp_set_vehicle_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  if p_status not in ('disponible','maintenance','hors_service') then raise exception 'statut invalide'; end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_id and tenant_id = public.auth_tenant() and status = 'en_cours') then raise exception 'véhicule en mission'; end if;
  update public.trp_vehicles set status = p_status where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'véhicule introuvable'; end if;
end $$;

create function public.trp_invoice_trips(p_ids uuid[]) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid(); v_vat numeric; n int; k int; v_cust uuid;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select count(*), count(distinct customer_id), min(customer_id::text)::uuid into n, k, v_cust from public.trp_trips
   where id = any(p_ids) and tenant_id = t and status = 'livre' and invoice_id is null and customer_id is not null;
  if n = 0 or k <> 1 or n <> cardinality(p_ids) then raise exception 'sélection invalide : voyages livrés, non facturés, d''un seul client'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, notes) values (v_id, t, v_cust, 'transport', current_date, 'Voyages transport');
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, 'Transport ' || number || ' du ' || to_char(trip_date, 'DD/MM/YYYY') || ' : ' || origin || ' → ' || destination || coalesce(' (' || cargo || ')', ''), 1, price, coalesce(v_vat, 18), '706'
  from public.trp_trips where id = any(p_ids) order by trip_date, number;
  update public.trp_trips set invoice_id = v_id where id = any(p_ids);
  return v_id;
end $$;

-- ===================== Vues =====================
create view public.eng_machine_view with (security_invoker = true) as
select m.*, (m.next_service_hours is not null and m.hour_meter >= m.next_service_hours) as service_due,
  (select min(c.start_date) from public.eng_contracts c where c.machine_id = m.id and c.status in ('brouillon','actif') and c.end_date >= current_date) as next_booking
from public.eng_machines m;
create view public.eng_contract_summary with (security_invoker = true) as
select c.*, m.name as machine_name, m.code as machine_code, coalesce((select sum(h.hours) from public.eng_hours h where h.contract_id = c.id), 0) as hours_total,
  (c.status = 'actif' and c.end_date < current_date) as overdue
from public.eng_contracts c join public.eng_machines m on m.id = c.machine_id;
create view public.trp_vehicle_view with (security_invoker = true) as
select v.*, (v.insurance_expiry is not null and v.insurance_expiry <= current_date + 30) or (v.inspection_expiry is not null and v.inspection_expiry <= current_date + 30) as docs_alert,
  coalesce((select sum(c.amount) from public.trp_costs c where c.vehicle_id = v.id), 0) as costs_total
from public.trp_vehicles v;
create view public.trp_trip_summary with (security_invoker = true) as
select t.*, v.plate, d.name as driver_name, t.price - t.fuel_cost - t.other_cost as margin
from public.trp_trips t join public.trp_vehicles v on v.id = t.vehicle_id left join public.trp_drivers d on d.id = t.driver_id;

-- ===================== Audit + RLS + privilèges =====================
do $$
declare t text; mod text;
begin
  foreach t in array array['eng_machines','eng_contracts','eng_hours','eng_maintenance','trp_vehicles','trp_drivers','trp_trips','trp_costs'] loop
    mod := case when t like 'eng_%' then 'engins' else 'transport' end;
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, mod);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L))', t || '_s', t, mod);
    if t not in ('eng_hours','eng_maintenance') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(%L,''write''))', t || '_i', t, mod);
    end if;
    if t in ('eng_machines','trp_vehicles','trp_drivers') then
      execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L,''write'')) with check (tenant_id = public.auth_tenant() and public.has_module(%L,''write''))', t || '_u', t, mod, mod);
    end if;
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
create policy eng_contracts_u on public.eng_contracts for update to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('engins','write')) with check (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('engins','write'));
create policy eng_contracts_d on public.eng_contracts for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('engins','write'));
create policy trp_trips_u on public.trp_trips for update to authenticated using (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('transport','write')) with check (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('transport','write'));
create policy trp_trips_d on public.trp_trips for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('transport','write'));

revoke insert, update, delete on public.eng_hours, public.eng_maintenance from authenticated;
revoke update, delete on public.eng_machines, public.eng_contracts, public.trp_vehicles, public.trp_drivers, public.trp_trips, public.trp_costs from authenticated;
revoke delete on public.eng_machines, public.trp_vehicles, public.trp_drivers, public.trp_costs from authenticated;
grant update (code, name, kind, plate, hourly_rate, daily_rate, next_service_hours, active) on public.eng_machines to authenticated;
grant update (machine_id, customer_id, project_id, start_date, end_date, rate_type, rate, operator, notes) on public.eng_contracts to authenticated;
grant delete on public.eng_contracts, public.trp_trips to authenticated;
grant update (plate, name, kind, capacity_t, insurance_expiry, inspection_expiry, active) on public.trp_vehicles to authenticated;
grant update (name, phone, licence_no, licence_expiry, active) on public.trp_drivers to authenticated;
grant update (trip_date, vehicle_id, driver_id, customer_id, project_id, origin, destination, cargo, qty, unit, km, price, notes) on public.trp_trips to authenticated;
revoke insert (status) on public.eng_machines, public.trp_vehicles, public.eng_contracts, public.trp_trips from authenticated;
revoke insert (number, started_at, closed_on, total, billed_qty, invoice_id) on public.eng_contracts from authenticated;
revoke insert (number, delivered_at, delivery_number, invoice_id) on public.trp_trips from authenticated;
grant select on public.eng_machine_view, public.eng_contract_summary, public.trp_vehicle_view, public.trp_trip_summary to authenticated;
revoke all on public.eng_machine_view, public.eng_contract_summary, public.trp_vehicle_view, public.trp_trip_summary from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on function public.ops_set_number(), public.eng_check_overlap(), public.trp_check_trip(), public.ops_internal_charge(uuid,uuid,text,text,text,numeric,text,uuid) from public, anon, authenticated;
revoke execute on function public.eng_start_contract(uuid), public.eng_log_hours(uuid,date,numeric,numeric,text), public.eng_close_contract(uuid,date), public.eng_cancel_contract(uuid),
  public.eng_set_machine_status(uuid,text), public.eng_add_maintenance(uuid,text,text,numeric,numeric,numeric,text), public.eng_invoice_contract(uuid),
  public.trp_start_trip(uuid), public.trp_complete_trip(uuid,numeric,numeric,numeric), public.trp_cancel_trip(uuid), public.trp_set_vehicle_status(uuid,text), public.trp_invoice_trips(uuid[]) from public, anon;
grant execute on function public.eng_start_contract(uuid), public.eng_log_hours(uuid,date,numeric,numeric,text), public.eng_close_contract(uuid,date), public.eng_cancel_contract(uuid),
  public.eng_set_machine_status(uuid,text), public.eng_add_maintenance(uuid,text,text,numeric,numeric,numeric,text), public.eng_invoice_contract(uuid),
  public.trp_start_trip(uuid), public.trp_complete_trip(uuid,numeric,numeric,numeric), public.trp_cancel_trip(uuid), public.trp_set_vehicle_status(uuid,text), public.trp_invoice_trips(uuid[]) to authenticated;

-- Cockpit : alertes engins/transport
-- J5 : cockpit DG (consolidation hors opérations internes, alertes)
-- Un seul appel RPC, lecture seule, réservé admin/owner, filtré par tenant.
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'alerts', v_alerts);
  return r;
end $$;

-- J7 : intégration ImmoSuite (même projet Supabase). Phases A (lien) + B (indicateurs) + C (porte SSO côté base).
-- ImmoSuite stocke ses données dans public.pi_*(id text, data jsonb, updated_at). Le HUB ne lit jamais ces tables en direct :
-- il passe par des fonctions d'agrégats SECURITY DEFINER filtrées par droit module 'immo'.

alter table public.tenant_settings add column immosuite_url text
  check (immosuite_url is null or immosuite_url ~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%/-]*)?$');
grant update (immosuite_url) on public.tenant_settings to authenticated;

-- Conversion numérique tolérante (les données JSON d'ImmoSuite peuvent contenir du texte libre)
create function public.immo_num(v text) returns numeric language sql immutable parallel safe as $$
  select case when regexp_replace(v, '[\s\u00a0]', '', 'g') ~ '^-?[0-9]+([.][0-9]+)?$' then regexp_replace(v, '[\s\u00a0]', '', 'g')::numeric else 0 end $$;

-- Porte SSO : seul un jeton émis par l'Edge Function sso-immosuite (claim app='immosuite') ouvre les tables pi_*.
create function public.immo_gate(need text default 'read') returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(auth.jwt() ->> 'app', '') = 'immosuite'
     and coalesce(auth.jwt() ->> 'immo_level', '') = any (case when need = 'write' then array['write','admin'] else array['read','write','admin'] end) $$;

-- À exécuter par l'administrateur du projet (SQL Editor) APRÈS création des tables pi_* par ImmoSuite.
-- Supprime les politiques ouvertes (using true), garde les autres (portails clients), ajoute la porte SSO.
create function public.immo_secure_tables() returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; p record; v_dropped int; v_report jsonb := '[]'::jsonb;
begin
  for r in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'pi\_%' order by 1 loop
    execute format('alter table public.%I enable row level security', r.relname);
    v_dropped := 0;
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = r.relname and (qual is null or qual = 'true') and (with_check is null or with_check = 'true') and policyname not like 'immo_gate_%' loop
      execute format('drop policy %I on public.%I', p.policyname, r.relname); v_dropped := v_dropped + 1;
    end loop;
    execute format('drop policy if exists immo_gate_s on public.%I', r.relname);
    execute format('drop policy if exists immo_gate_i on public.%I', r.relname);
    execute format('drop policy if exists immo_gate_u on public.%I', r.relname);
    execute format('drop policy if exists immo_gate_d on public.%I', r.relname);
    execute format('create policy immo_gate_s on public.%I for select to authenticated using (public.immo_gate())', r.relname);
    execute format('create policy immo_gate_i on public.%I for insert to authenticated with check (public.immo_gate(''write''))', r.relname);
    execute format('create policy immo_gate_u on public.%I for update to authenticated using (public.immo_gate(''write'')) with check (public.immo_gate(''write''))', r.relname);
    execute format('create policy immo_gate_d on public.%I for delete to authenticated using (public.immo_gate(''write''))', r.relname);
    execute format('grant select, insert, update, delete on public.%I to authenticated', r.relname);
    v_report := v_report || jsonb_build_object('table', r.relname, 'open_policies_dropped', v_dropped);
  end loop;
  return v_report;
end $$;

-- Indicateurs ImmoSuite (agrégats). Tolère l'absence des tables (projet ImmoSuite pas encore branché).
create function public.immo_kpi_raw(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb := jsonb_build_object('available', false); x jsonb; f text := p_from::text; tt text := p_to::text;
begin
  if to_regclass('public.pi_lots') is not null then
    execute $q$select jsonb_build_object('lots_total', count(*), 'lots_disponibles', count(*) filter (where data->>'statut' = 'disponible'), 'lots_vendus', count(*) filter (where data->>'statut' = 'vendu'),
      'stock_valeur', coalesce(sum(public.immo_num(data->>'prix')) filter (where data->>'statut' = 'disponible'), 0),
      'ca_vendu', coalesce(sum(public.immo_num(data->>'prix')) filter (where data->>'statut' = 'vendu' and left(coalesce(data->>'date_vente', ''), 10) between $1 and $2), 0),
      'ventes_periode', count(*) filter (where data->>'statut' = 'vendu' and left(coalesce(data->>'date_vente', ''), 10) between $1 and $2)) from public.pi_lots$q$ into x using f, tt;
    r := r || x || jsonb_build_object('available', true);
  end if;
  if to_regclass('public.pi_versements') is not null then
    execute $q$select jsonb_build_object('encaissements', coalesce(sum(public.immo_num(data->>'montant')), 0), 'versements_nb', count(*)) from public.pi_versements where left(coalesce(data->>'date', ''), 10) between $1 and $2$q$ into x using f, tt;
    r := r || x;
  end if;
  if to_regclass('public.pi_baux') is not null then
    execute $q$select jsonb_build_object('baux_actifs', count(*), 'loyer_mensuel', coalesce(sum(public.immo_num(data->>'loyer')), 0)) from public.pi_baux where coalesce(data->>'statut', 'actif') = 'actif'$q$ into x;
    r := r || x;
  end if;
  return r;
end $$;

create function public.immo_kpi(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.has_module('immo') then raise exception 'droit insuffisant'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;
  return public.immo_kpi_raw(p_from, p_to);
end $$;

revoke execute on function public.immo_secure_tables(), public.immo_kpi_raw(date, date) from public, anon, authenticated;
revoke execute on function public.immo_kpi(date, date), public.immo_num(text), public.immo_gate(text) from public, anon;
grant execute on function public.immo_kpi(date, date), public.immo_num(text), public.immo_gate(text) to authenticated;

-- Cockpit DG : bloc ImmoSuite
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb; v_immo jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;

  -- ImmoSuite (indicateurs, hors consolidation comptable)
  if exists (select 1 from public.tenant_modules where tenant_id = t and module_code = 'immo') then
    v_immo := public.immo_kpi_raw(p_from, p_to);
    if not coalesce((v_immo->>'available')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'immo_offline', 'text', 'ImmoSuite non connecté : tables pi_* absentes', 'link', '#/m/immo');
    end if;
  end if;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

-- J8 : Soudure & fabrication métallique + Froid & climatisation
-- Même pattern : RLS partout, statuts/numéros/coûts via RPC SECURITY DEFINER, colonnes sensibles non inscriptibles.

-- ===================== SOUDURE =====================
create table public.sou_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid references public.parties(id), project_id uuid,
  kind text not null default 'autre' check (kind in ('portail','grille','charpente','escalier','garde_corps','autre')),
  title text not null check (length(title) between 2 and 160), description text check (length(description) <= 2000),
  price numeric(15,0) not null default 0 check (price >= 0), due_date date,
  status text not null default 'devis' check (status in ('devis','accepte','en_fabrication','termine','livre','annule')),
  mat_cost numeric(15,0) not null default 0, labor_cost numeric(15,0) not null default 0,
  delivered_on date, invoice_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (customer_id is not null or project_id is not null)
);
create index on public.sou_orders (tenant_id, status, due_date);
create table public.sou_consumptions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, order_id uuid not null, product_id uuid not null,
  qty numeric(14,3) not null check (qty > 0), unit_cost numeric(15,4) not null, amount numeric(15,0) not null,
  note text check (length(note) <= 300), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (order_id, tenant_id) references public.sou_orders(id, tenant_id),
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.sou_consumptions (order_id);
create table public.sou_labor (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, order_id uuid not null, work_date date not null,
  hours numeric(5,1) not null check (hours > 0 and hours <= 24), hourly_cost numeric(15,0) not null check (hourly_cost >= 0), amount numeric(15,0) not null,
  worker text check (length(worker) <= 120), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (order_id, tenant_id) references public.sou_orders(id, tenant_id)
);
create index on public.sou_labor (order_id, work_date);

-- ===================== FROID =====================
create table public.fro_contracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid not null references public.parties(id),
  start_date date not null default current_date, end_date date not null,
  visits_per_year int not null default 2 check (visits_per_year between 1 and 12), annual_amount numeric(15,0) not null check (annual_amount >= 0),
  status text not null default 'brouillon' check (status in ('brouillon','actif','termine','annule')),
  last_invoiced_on date, notes text check (length(notes) <= 1000), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (end_date > start_date)
);
create index on public.fro_contracts (tenant_id, status, end_date);
create table public.fro_equipment (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  customer_id uuid not null references public.parties(id), site text check (length(site) <= 200),
  kind text not null default 'split' check (kind in ('split','cassette','gainable','armoire','chambre_froide','autre')),
  brand text check (length(brand) <= 60), model text check (length(model) <= 80), serial text check (length(serial) <= 60), btu int check (btu > 0),
  install_date date, warranty_end date, contract_id uuid, next_service_due date, active boolean not null default true, created_at timestamptz not null default now(),
  unique (id, tenant_id), foreign key (contract_id, tenant_id) references public.fro_contracts(id, tenant_id)
);
create index on public.fro_equipment (tenant_id, next_service_due) where active;
create index on public.fro_equipment (customer_id);
create table public.fro_interventions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid not null references public.parties(id), equipment_id uuid,
  kind text not null default 'depannage' check (kind in ('installation','depannage','entretien','visite')),
  status text not null default 'planifie' check (status in ('planifie','en_cours','termine','annule')),
  planned_date date not null default current_date, technician text check (length(technician) <= 120),
  description text not null check (length(description) between 2 and 1000), report text check (length(report) <= 2000),
  labor_amount numeric(15,0) not null default 0 check (labor_amount >= 0), coverage text check (coverage in ('garantie','contrat')),
  done_at timestamptz, invoice_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), foreign key (equipment_id, tenant_id) references public.fro_equipment(id, tenant_id)
);
create index on public.fro_interventions (tenant_id, status, planned_date);
create table public.fro_parts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, intervention_id uuid not null, designation text not null check (length(designation) between 2 and 160),
  qty numeric(10,2) not null check (qty > 0), unit_price numeric(15,0) not null check (unit_price >= 0), unit_cost numeric(15,0) not null default 0 check (unit_cost >= 0),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (intervention_id, tenant_id) references public.fro_interventions(id, tenant_id)
);
create index on public.fro_parts (intervention_id);

-- ===================== Numérotation + gardes =====================
create function public.ws_set_number() returns trigger language plpgsql security definer set search_path = '' as $$
declare yy text := to_char(now(), 'YY');
begin
  if tg_table_name = 'sou_orders' then new.number := 'SOU-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'SOU-' || yy)::text, 3, '0');
  elsif tg_table_name = 'fro_contracts' then new.number := 'ENT-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'ENT-' || yy)::text, 3, '0');
  else new.number := 'INT-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'INT-' || yy)::text, 4, '0'); end if;
  return new;
end $$;
create trigger sou_orders_number before insert on public.sou_orders for each row execute function public.ws_set_number();
create trigger fro_contracts_number before insert on public.fro_contracts for each row execute function public.ws_set_number();
create trigger fro_interventions_number before insert on public.fro_interventions for each row execute function public.ws_set_number();

create function public.sou_check() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.project_id is not null and not exists (select 1 from public.btp_projects where id = new.project_id and tenant_id = new.tenant_id) then raise exception 'chantier invalide'; end if;
  return new;
end $$;
create function public.fro_equipment_check() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.contract_id is not null and not exists (select 1 from public.fro_contracts where id = new.contract_id and tenant_id = new.tenant_id and customer_id = new.customer_id) then raise exception 'contrat d''un autre client'; end if;
  return new;
end $$;
create function public.fro_intervention_check() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.equipment_id is not null and not exists (select 1 from public.fro_equipment where id = new.equipment_id and tenant_id = new.tenant_id and customer_id = new.customer_id) then raise exception 'équipement d''un autre client'; end if;
  return new;
end $$;
create trigger sou_orders_check before insert or update of project_id on public.sou_orders for each row execute function public.sou_check();
create trigger fro_equipment_check before insert or update of contract_id, customer_id on public.fro_equipment for each row execute function public.fro_equipment_check();
create trigger fro_interventions_check before insert or update of equipment_id, customer_id on public.fro_interventions for each row execute function public.fro_intervention_check();

-- ===================== RPC Soudure =====================
create function public.sou_set_status(p_id uuid, p_to text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders;
begin
  if not public.has_module('soudure', 'write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.sou_orders where id = p_id and tenant_id = t for update;
  if not found then raise exception 'commande introuvable'; end if;
  if not ((o.status, p_to) in (('devis','accepte'),('accepte','en_fabrication'),('en_fabrication','termine'),('termine','livre'),('devis','annule'),('accepte','annule'))) then
    raise exception 'transition % → % interdite', o.status, p_to; end if;
  if p_to = 'accepte' and o.price <= 0 then raise exception 'prix convenu obligatoire'; end if;
  if p_to = 'annule' and (exists (select 1 from public.sou_consumptions where order_id = p_id) or exists (select 1 from public.sou_labor where order_id = p_id)) then raise exception 'commande avec consommations : impossible d''annuler'; end if;
  update public.sou_orders set status = p_to, delivered_on = case when p_to = 'livre' then current_date else delivered_on end where id = p_id;
  if p_to = 'livre' and o.customer_id is null then
    perform public.ops_internal_charge(t, o.project_id, 'soudure', 'divers', 'Fabrication ' || o.number || ' ' || o.title, o.price, 'sou_orders', p_id);
  end if;
end $$;

create function public.sou_consume(p_order uuid, p_product uuid, p_qty numeric, p_note text default null) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders; v_cost numeric; v_amt numeric; v_id uuid := gen_random_uuid();
begin
  if not (public.has_module('soudure', 'write') and public.has_module('materiaux', 'read')) then raise exception 'droit insuffisant'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'quantité invalide'; end if;
  select * into o from public.sou_orders where id = p_order and tenant_id = t and status = 'en_fabrication' for update;
  if not found then raise exception 'commande non en fabrication'; end if;
  v_cost := public.mat_post_movement(t, p_product, 'sortie_chantier', -p_qty, 0, 'sou_orders', p_order, null, 'Fabrication ' || o.number || coalesce(' · ' || p_note, ''));
  v_amt := round(p_qty * v_cost);
  insert into public.sou_consumptions (id, tenant_id, order_id, product_id, qty, unit_cost, amount, note) values (v_id, t, p_order, p_product, p_qty, v_cost, v_amt, left(p_note, 300));
  update public.sou_orders set mat_cost = mat_cost + v_amt where id = p_order;
  if v_amt > 0 then
    insert into public.acct_internal_transfers (tenant_id, from_pole, to_pole, amount, source_type, source_id, label)
    values (t, 'materiaux', 'soudure', v_amt, 'sou_consumptions', v_id, 'Acier/matériaux ' || o.number);
  end if;
  return v_amt;
end $$;

create function public.sou_log_labor(p_order uuid, p_date date, p_hours numeric, p_rate numeric, p_worker text default null) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders; v_amt numeric;
begin
  if not public.has_module('soudure', 'write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.sou_orders where id = p_order and tenant_id = t and status = 'en_fabrication' for update;
  if not found then raise exception 'commande non en fabrication'; end if;
  if p_date > current_date or p_date < o.created_at::date - 1 then raise exception 'date invalide'; end if;
  if coalesce(p_rate, -1) < 0 then raise exception 'taux horaire invalide'; end if;
  v_amt := round(p_hours * p_rate);
  insert into public.sou_labor (tenant_id, order_id, work_date, hours, hourly_cost, amount, worker) values (t, p_order, p_date, p_hours, p_rate, v_amt, left(p_worker, 120));
  update public.sou_orders set labor_cost = labor_cost + v_amt where id = p_order;
  return v_amt;
end $$;

create function public.sou_invoice_order(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.sou_orders where id = p_id and tenant_id = t and status in ('termine','livre') for update;
  if not found then raise exception 'commande non terminée'; end if;
  if o.customer_id is null then raise exception 'fabrication interne : pas de facture (transfert analytique)'; end if;
  if o.invoice_id is not null then raise exception 'déjà facturé'; end if;
  if o.price <= 0 then raise exception 'prix nul'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes) values (v_id, t, o.customer_id, 'soudure', o.project_id, current_date, 'Commande ' || o.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, o.title || ' (' || o.number || ')', 1, o.price, coalesce(v_vat, 18), '702');
  update public.sou_orders set invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- ===================== RPC Froid =====================
create function public.fro_set_contract_status(p_id uuid, p_to text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.fro_contracts;
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.fro_contracts where id = p_id and tenant_id = t for update;
  if not found then raise exception 'contrat introuvable'; end if;
  if not ((c.status, p_to) in (('brouillon','actif'),('actif','termine'),('brouillon','annule'),('actif','annule'))) then raise exception 'transition % → % interdite', c.status, p_to; end if;
  update public.fro_contracts set status = p_to where id = p_id;
  if p_to = 'actif' then
    update public.fro_equipment set next_service_due = coalesce(next_service_due, c.start_date + make_interval(months => 12 / c.visits_per_year)) where contract_id = p_id and tenant_id = t;
  end if;
end $$;

create function public.fro_invoice_contract(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.fro_contracts; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.fro_contracts where id = p_id and tenant_id = t and status = 'actif' for update;
  if not found then raise exception 'contrat non actif'; end if;
  if c.annual_amount <= 0 then raise exception 'montant nul'; end if;
  if c.last_invoiced_on is not null and c.last_invoiced_on > current_date - interval '11 months' then raise exception 'déjà facturé le %', c.last_invoiced_on; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, notes) values (v_id, t, c.customer_id, 'froid', current_date, 'Contrat ' || c.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, 'Contrat d''entretien ' || c.number || ' (' || c.visits_per_year || ' visite(s)/an)', 1, c.annual_amount, coalesce(v_vat, 18), '706');
  update public.fro_contracts set last_invoiced_on = current_date where id = p_id;
  return v_id;
end $$;

create function public.fro_start_intervention(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  update public.fro_interventions set status = 'en_cours' where id = p_id and tenant_id = public.auth_tenant() and status = 'planifie';
  if not found then raise exception 'intervention introuvable ou déjà démarrée'; end if;
end $$;

create function public.fro_add_part(p_intervention uuid, p_designation text, p_qty numeric, p_price numeric, p_cost numeric default 0) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.fro_interventions where id = p_intervention and tenant_id = t and status = 'en_cours') then raise exception 'intervention non en cours'; end if;
  insert into public.fro_parts (tenant_id, intervention_id, designation, qty, unit_price, unit_cost) values (t, p_intervention, trim(p_designation), p_qty, p_price, coalesce(p_cost, 0));
end $$;

create function public.fro_complete_intervention(p_id uuid, p_labor numeric, p_report text) returns text
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); i public.fro_interventions; e public.fro_equipment; c public.fro_contracts; v_cov text; v_next date; v_visits int := 2;
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  select * into i from public.fro_interventions where id = p_id and tenant_id = t and status = 'en_cours' for update;
  if not found then raise exception 'intervention non en cours'; end if;
  if coalesce(p_labor, -1) < 0 then raise exception 'main d''œuvre invalide'; end if;
  if i.equipment_id is not null then
    select * into e from public.fro_equipment where id = i.equipment_id;
    if i.kind = 'depannage' and e.warranty_end is not null and e.warranty_end >= current_date then v_cov := 'garantie';
    elsif i.kind = 'entretien' and e.contract_id is not null then
      select * into c from public.fro_contracts where id = e.contract_id;
      if c.status = 'actif' and current_date between c.start_date and c.end_date then v_cov := 'contrat'; v_visits := c.visits_per_year; end if;
    end if;
  end if;
  update public.fro_interventions set status = 'termine', done_at = now(), labor_amount = round(p_labor), report = left(p_report, 2000), coverage = v_cov where id = p_id;
  if i.kind = 'entretien' and i.equipment_id is not null then
    v_next := current_date + make_interval(months => 12 / v_visits);
    update public.fro_equipment set next_service_due = v_next where id = i.equipment_id;
  end if;
  return coalesce(v_cov, 'facturable');
end $$;

create function public.fro_cancel_intervention(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  if exists (select 1 from public.fro_parts where intervention_id = p_id and tenant_id = public.auth_tenant()) then raise exception 'pièces saisies : terminer plutôt qu''annuler'; end if;
  update public.fro_interventions set status = 'annule' where id = p_id and tenant_id = public.auth_tenant() and status in ('planifie','en_cours');
  if not found then raise exception 'intervention introuvable'; end if;
end $$;

create function public.fro_invoice_intervention(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); i public.fro_interventions; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into i from public.fro_interventions where id = p_id and tenant_id = t and status = 'termine' for update;
  if not found then raise exception 'intervention non terminée'; end if;
  if i.invoice_id is not null then raise exception 'déjà facturée'; end if;
  if i.coverage = 'garantie' then raise exception 'sous garantie : rien à facturer'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, notes) values (v_id, t, i.customer_id, 'froid', current_date, 'Intervention ' || i.number);
  if i.coverage is null and i.labor_amount > 0 then
    insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
    values (t, v_id, 'Main d''œuvre ' || i.kind || ' (' || i.number || ')', 1, i.labor_amount, coalesce(v_vat, 18), '706');
  end if;
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, designation, qty, unit_price, coalesce(v_vat, 18), '701' from public.fro_parts where intervention_id = p_id and unit_price > 0 order by created_at;
  if not exists (select 1 from public.acct_invoice_lines where invoice_id = v_id) then raise exception 'rien à facturer'; end if;
  update public.fro_interventions set invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- ===================== Vues =====================
create view public.sou_order_view with (security_invoker = true) as
select o.*, o.mat_cost + o.labor_cost as cost_total, o.price - o.mat_cost - o.labor_cost as margin,
  (o.status in ('accepte','en_fabrication') and o.due_date is not null and o.due_date < current_date) as late
from public.sou_orders o;
create view public.fro_equipment_view with (security_invoker = true) as
select e.*, p.name as customer_name, (e.next_service_due is not null and e.next_service_due <= current_date + 30) as service_due,
  (e.warranty_end is not null and e.warranty_end >= current_date) as under_warranty
from public.fro_equipment e join public.parties p on p.id = e.customer_id;
create view public.fro_intervention_view with (security_invoker = true) as
select i.*, p.name as customer_name, coalesce((select sum(round(f.qty * f.unit_price)) from public.fro_parts f where f.intervention_id = i.id), 0) as parts_total,
  (i.status in ('planifie','en_cours') and i.planned_date < current_date) as late
from public.fro_interventions i join public.parties p on p.id = i.customer_id;

-- ===================== Audit + RLS + privilèges =====================
do $$
declare t text; mod text;
begin
  foreach t in array array['sou_orders','sou_consumptions','sou_labor','fro_contracts','fro_equipment','fro_interventions','fro_parts'] loop
    mod := case when t like 'sou_%' then 'soudure' else 'froid' end;
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, mod);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L))', t || '_s', t, mod);
    if t in ('sou_orders','fro_contracts','fro_equipment','fro_interventions') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(%L,''write''))', t || '_i', t, mod);
    end if;
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
create policy sou_orders_u on public.sou_orders for update to authenticated using (tenant_id = public.auth_tenant() and status in ('devis','accepte') and public.has_module('soudure','write')) with check (tenant_id = public.auth_tenant() and status in ('devis','accepte') and public.has_module('soudure','write'));
create policy sou_orders_d on public.sou_orders for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'devis' and public.has_module('soudure','write'));
create policy fro_contracts_u on public.fro_contracts for update to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('froid','write')) with check (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('froid','write'));
create policy fro_contracts_d on public.fro_contracts for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('froid','write'));
create policy fro_equipment_u on public.fro_equipment for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('froid','write')) with check (tenant_id = public.auth_tenant() and public.has_module('froid','write'));
create policy fro_interventions_u on public.fro_interventions for update to authenticated using (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('froid','write')) with check (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('froid','write'));
create policy fro_interventions_d on public.fro_interventions for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('froid','write'));

revoke insert, update, delete on public.sou_consumptions, public.sou_labor, public.fro_parts from authenticated;
revoke update, delete on public.sou_orders, public.fro_contracts, public.fro_equipment, public.fro_interventions from authenticated;
revoke delete on public.fro_equipment from authenticated;
grant update (customer_id, project_id, kind, title, description, price, due_date) on public.sou_orders to authenticated;
grant delete on public.sou_orders, public.fro_contracts, public.fro_interventions to authenticated;
grant update (customer_id, start_date, end_date, visits_per_year, annual_amount, notes) on public.fro_contracts to authenticated;
grant update (customer_id, site, kind, brand, model, serial, btu, install_date, warranty_end, contract_id, next_service_due, active) on public.fro_equipment to authenticated;
grant update (customer_id, equipment_id, kind, planned_date, technician, description) on public.fro_interventions to authenticated;
revoke insert (status, mat_cost, labor_cost, number, delivered_on, invoice_id) on public.sou_orders from authenticated;
revoke insert (status, number, last_invoiced_on) on public.fro_contracts from authenticated;
revoke insert (status, number, labor_amount, coverage, done_at, invoice_id, report) on public.fro_interventions from authenticated;
grant select on public.sou_order_view, public.fro_equipment_view, public.fro_intervention_view to authenticated;
revoke all on public.sou_order_view, public.fro_equipment_view, public.fro_intervention_view from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on function public.ws_set_number(), public.sou_check(), public.fro_equipment_check(), public.fro_intervention_check() from public, anon, authenticated;
revoke execute on function public.sou_set_status(uuid,text), public.sou_consume(uuid,uuid,numeric,text), public.sou_log_labor(uuid,date,numeric,numeric,text), public.sou_invoice_order(uuid),
  public.fro_set_contract_status(uuid,text), public.fro_invoice_contract(uuid), public.fro_start_intervention(uuid), public.fro_add_part(uuid,text,numeric,numeric,numeric),
  public.fro_complete_intervention(uuid,numeric,text), public.fro_cancel_intervention(uuid), public.fro_invoice_intervention(uuid) from public, anon;
grant execute on function public.sou_set_status(uuid,text), public.sou_consume(uuid,uuid,numeric,text), public.sou_log_labor(uuid,date,numeric,numeric,text), public.sou_invoice_order(uuid),
  public.fro_set_contract_status(uuid,text), public.fro_invoice_contract(uuid), public.fro_start_intervention(uuid), public.fro_add_part(uuid,text,numeric,numeric,numeric),
  public.fro_complete_intervention(uuid,numeric,text), public.fro_cancel_intervention(uuid), public.fro_invoice_intervention(uuid) to authenticated;

-- ===================== Cockpit : alertes soudure/froid =====================
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb; v_immo jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;
  v_ops := v_ops || jsonb_build_object(
    'sou_late', (select count(*) from public.sou_orders where tenant_id = t and status in ('accepte','en_fabrication') and due_date is not null and due_date < current_date),
    'sou_unbilled', (select count(*) from public.sou_orders where tenant_id = t and status in ('termine','livre') and customer_id is not null and invoice_id is null),
    'fro_late', (select count(*) from public.fro_interventions where tenant_id = t and status in ('planifie','en_cours') and planned_date < current_date),
    'fro_service_due', (select count(*) from public.fro_equipment e join public.fro_contracts k on k.id = e.contract_id where e.tenant_id = t and e.active and k.status = 'actif' and e.next_service_due is not null and e.next_service_due <= current_date + 30),
    'fro_unbilled', (select count(*) from public.fro_interventions where tenant_id = t and status = 'termine' and invoice_id is null and coverage is distinct from 'garantie' and (labor_amount > 0 or exists (select 1 from public.fro_parts f where f.intervention_id = fro_interventions.id and f.unit_price > 0))),
    'fro_contracts_expiring', (select count(*) from public.fro_contracts where tenant_id = t and status = 'actif' and end_date <= current_date + 30));


  -- ImmoSuite (indicateurs, hors consolidation comptable)
  if exists (select 1 from public.tenant_modules where tenant_id = t and module_code = 'immo') then
    v_immo := public.immo_kpi_raw(p_from, p_to);
    if not coalesce((v_immo->>'available')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'immo_offline', 'text', 'ImmoSuite non connecté : tables pi_* absentes', 'link', '#/m/immo');
    end if;
  end if;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  if (v_ops->>'sou_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'sou_late', 'text', (v_ops->>'sou_late') || ' commande(s) de fabrication en retard', 'link', '#/m/soudure'); end if;
  if (v_ops->>'fro_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_late', 'text', (v_ops->>'fro_late') || ' intervention(s) froid en retard', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_service', 'text', (v_ops->>'fro_service_due') || ' entretien(s) sous contrat à planifier (30 j)', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'fro_expiring', 'text', (v_ops->>'fro_contracts_expiring') || ' contrat(s) d''entretien expirent sous 30 j', 'link', '#/m/froid'); end if;
  if (v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ws_unbilled', 'text', ((v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int) || ' commande(s)/intervention(s) non facturée(s)', 'link', '#/s/facturation'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

-- J9 : CRM commercial centralisé + Ressources humaines (dossiers, présences, congés, affectations, évaluations, états de paie)
-- Paie : AUCUN taux légal (CNPS/ITS) n'est codé. Paramètres explicites, à valider par l'expert paie avant génération.
-- Les écritures de paie ne sont pas passées en comptabilité (à valider par l'expert-comptable).

create function public.auth_rank() returns int language sql stable security definer set search_path = '' as $$
  select case when public.auth_tenant() is null then 0 else public.role_rank(public.auth_role()) end $$;

-- ===================== CRM =====================
create table public.crm_stages (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (code ~ '^[a-z0-9_]{2,30}$'), label text not null check (length(label) between 2 and 60), sort int not null,
  kind text not null default 'open' check (kind in ('open','quote','won','lost')), active boolean not null default true,
  unique (tenant_id, code), unique (id, tenant_id)
);
create table public.crm_leads (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 160), company text check (length(company) <= 160),
  phone text check (length(phone) <= 30), whatsapp text check (length(whatsapp) <= 30),
  email text check (length(email) <= 160 and (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')),
  source text not null default 'autre' check (source in ('whatsapp','facebook','instagram','linkedin','terrain','recommandation','site','appel','autre')),
  pole text not null references public.modules(code), need text check (length(need) <= 1000),
  owner_id uuid default auth.uid() references public.profiles(id), stage_id uuid not null, est_amount numeric(15,0) not null default 0 check (est_amount >= 0),
  next_action text check (length(next_action) <= 300), next_action_date date,
  party_id uuid references public.parties(id), lost_reason text check (length(lost_reason) <= 300), won_at timestamptz,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), foreign key (stage_id, tenant_id) references public.crm_stages(id, tenant_id)
);
create index on public.crm_leads (tenant_id, stage_id);
create index on public.crm_leads (tenant_id, next_action_date) where next_action_date is not null;
create index on public.crm_leads (owner_id);
create table public.crm_stage_log (
  id bigint generated always as identity primary key, tenant_id uuid not null, lead_id uuid not null, stage_id uuid not null,
  at timestamptz not null default now(), by_user uuid default auth.uid(),
  foreign key (lead_id, tenant_id) references public.crm_leads(id, tenant_id) on delete cascade, foreign key (stage_id, tenant_id) references public.crm_stages(id, tenant_id)
);
create index on public.crm_stage_log (lead_id);
create table public.crm_activities (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(), lead_id uuid not null,
  kind text not null check (kind in ('appel','whatsapp','email','visite','note','rappel')), direction text check (direction in ('sortant','entrant')),
  summary text not null check (length(summary) between 2 and 1000), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (lead_id, tenant_id) references public.crm_leads(id, tenant_id) on delete cascade
);
create index on public.crm_activities (lead_id, created_at desc);
create table public.crm_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 80), channel text not null check (channel in ('whatsapp','email')), subject text check (length(subject) <= 160),
  body text not null check (length(body) between 2 and 2000), active boolean not null default true, created_at timestamptz not null default now()
);
-- Point d'extension : file d'envoi pour les API officielles WhatsApp / email (aucun envoi automatique tant qu'aucun connecteur n'est branché)
create table public.crm_outbox (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, lead_id uuid not null, channel text not null check (channel in ('whatsapp','email')),
  to_addr text not null check (length(to_addr) <= 160), subject text check (length(subject) <= 160), body text not null check (length(body) <= 4000),
  status text not null default 'queued' check (status in ('queued','sent','failed','cancelled')), provider text, error text,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), sent_at timestamptz,
  foreign key (lead_id, tenant_id) references public.crm_leads(id, tenant_id) on delete cascade
);
create index on public.crm_outbox (tenant_id, status);

create function public.seed_crm(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.crm_stages (tenant_id, code, label, sort, kind) values
    (p_tenant,'nouveau','Nouveau prospect',1,'open'),(p_tenant,'qualifie','Prospect qualifié',2,'open'),(p_tenant,'contact','Contact établi',3,'open'),
    (p_tenant,'besoin','Besoin identifié',4,'open'),(p_tenant,'devis','Devis transmis',5,'quote'),(p_tenant,'negociation','Négociation',6,'quote'),
    (p_tenant,'signe','Contrat signé',7,'won'),(p_tenant,'client','Client actif',8,'won'),(p_tenant,'perdu','Perdu',9,'lost')
  on conflict (tenant_id, code) do nothing;
end $$;
create function public.crm_init() returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  perform public.seed_crm(public.auth_tenant());
end $$;

create function public.crm_lead_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    select id into new.stage_id from public.crm_stages where tenant_id = new.tenant_id and active order by sort limit 1;
    if new.stage_id is null then raise exception 'pipeline non initialisé'; end if;
    new.party_id := null; new.won_at := null; new.lost_reason := null;
  end if;
  if new.owner_id is not null and not exists (select 1 from public.profiles where id = new.owner_id and tenant_id = new.tenant_id and active) then raise exception 'responsable invalide'; end if;
  if not exists (select 1 from public.tenant_modules where tenant_id = new.tenant_id and module_code = new.pole) then raise exception 'activité non activée'; end if;
  return new;
end $$;
create trigger crm_leads_guard before insert or update of owner_id, pole on public.crm_leads for each row execute function public.crm_lead_guard();
create function public.crm_lead_log() returns trigger language plpgsql security definer set search_path = '' as $$
begin insert into public.crm_stage_log (tenant_id, lead_id, stage_id) values (new.tenant_id, new.id, new.stage_id); return null; end $$;
create trigger crm_leads_log after insert on public.crm_leads for each row execute function public.crm_lead_log();

create function public.crm_can_touch(p_lead uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.crm_leads where id = p_lead and tenant_id = public.auth_tenant()
    and (owner_id = auth.uid() or created_by = auth.uid() or public.auth_rank() >= 2)) $$;

create function public.crm_move_lead(p_id uuid, p_stage text, p_reason text default null) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); l public.crm_leads; s public.crm_stages; cur public.crm_stages; v_party uuid;
begin
  if not public.crm_can_touch(p_id) then raise exception 'prospect introuvable'; end if;
  select * into l from public.crm_leads where id = p_id and tenant_id = t for update;
  select * into s from public.crm_stages where tenant_id = t and code = p_stage and active;
  if not found then raise exception 'étape inconnue'; end if;
  select * into cur from public.crm_stages where id = l.stage_id;
  if cur.kind in ('won','lost') and public.auth_rank() < 2 then raise exception 'prospect clôturé : demandez à un responsable'; end if;
  if s.id = l.stage_id then return; end if;
  if s.kind = 'lost' and length(coalesce(trim(p_reason), '')) < 3 then raise exception 'motif de perte obligatoire'; end if;
  if s.kind = 'won' and l.party_id is null then
    insert into public.parties (tenant_id, name, roles, is_company, phone, whatsapp, email, notes)
    values (t, coalesce(nullif(l.company, ''), l.name), '{client}', l.company is not null and l.company <> '', l.phone, l.whatsapp, l.email, 'Issu du CRM')
    returning id into v_party;
    update public.crm_leads set party_id = v_party where id = p_id;
  end if;
  update public.crm_leads set stage_id = s.id, won_at = case when s.kind = 'won' then coalesce(won_at, now()) else null end,
    lost_reason = case when s.kind = 'lost' then left(trim(p_reason), 300) else null end where id = p_id;
  insert into public.crm_stage_log (tenant_id, lead_id, stage_id) values (t, p_id, s.id);
  insert into public.crm_activities (tenant_id, lead_id, kind, summary) values (t, p_id, 'note', 'Étape : ' || cur.label || ' → ' || s.label);
end $$;

create function public.crm_enqueue(p_lead uuid, p_channel text, p_subject text, p_body text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); l public.crm_leads; v_to text; v_id uuid;
begin
  if not public.crm_can_touch(p_lead) then raise exception 'prospect introuvable'; end if;
  select * into l from public.crm_leads where id = p_lead and tenant_id = t;
  v_to := case p_channel when 'whatsapp' then coalesce(l.whatsapp, l.phone) when 'email' then l.email end;
  if v_to is null then raise exception 'coordonnée manquante pour ce canal'; end if;
  insert into public.crm_outbox (tenant_id, lead_id, channel, to_addr, subject, body) values (t, p_lead, p_channel, v_to, left(p_subject, 160), left(p_body, 4000)) returning id into v_id;
  insert into public.crm_activities (tenant_id, lead_id, kind, direction, summary) values (t, p_lead, case p_channel when 'whatsapp' then 'whatsapp' else 'email' end, 'sortant', 'Message préparé : ' || left(p_body, 200));
  return v_id;
end $$;

create function public.crm_stats(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb;
begin
  if public.auth_rank() < 2 then raise exception 'accès réservé aux responsables'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;
  with l as (select * from public.crm_leads where tenant_id = t and created_at::date between p_from and p_to),
  st as (select l.*, s.kind from l join public.crm_stages s on s.id = l.stage_id),
  q as (select distinct g.lead_id from public.crm_stage_log g join public.crm_stages s on s.id = g.stage_id where g.tenant_id = t and s.kind = 'quote' and g.at::date between p_from and p_to),
  w as (select lead_id, (select est_amount from public.crm_leads c where c.id = g.lead_id) amt from public.crm_stage_log g join public.crm_stages s on s.id = g.stage_id where g.tenant_id = t and s.kind = 'won' and g.at::date between p_from and p_to group by g.lead_id)
  select jsonb_build_object('leads', (select count(*) from l), 'quotes', (select count(*) from q), 'won', (select count(*) from w), 'lost', (select count(*) from st where kind = 'lost'),
    'revenue', (select coalesce(sum(amt), 0) from w), 'pipeline', (select coalesce(sum(est_amount), 0) from st where kind in ('open','quote')), 'open', (select count(*) from st where kind in ('open','quote')),
    'conversion', (select case when count(*) = 0 then 0 else round(100.0 * count(*) filter (where kind = 'won') / count(*), 1) end from st),
    'by_pole', coalesce((select jsonb_agg(jsonb_build_object('pole', pole, 'leads', n, 'won', w2)) from (select pole, count(*) n, count(*) filter (where kind = 'won') w2 from st group by pole order by pole) z), '[]'),
    'by_owner', coalesce((select jsonb_agg(jsonb_build_object('owner', coalesce(p.full_name, '—'), 'leads', n, 'won', w2, 'amount', a)) from (select owner_id, count(*) n, count(*) filter (where kind = 'won') w2, coalesce(sum(est_amount) filter (where kind = 'won'), 0) a from st group by owner_id) z left join public.profiles p on p.id = z.owner_id), '[]'))
  into r;
  return r;
end $$;

create view public.crm_lead_view with (security_invoker = true) as
select l.*, s.label as stage_label, s.kind as stage_kind, s.sort as stage_sort, p.full_name as owner_name,
  (l.next_action_date is not null and l.next_action_date < current_date and s.kind in ('open','quote')) as overdue
from public.crm_leads l join public.crm_stages s on s.id = l.stage_id left join public.profiles p on p.id = l.owner_id;

-- ===================== RH =====================
create table public.hr_settings (
  tenant_id uuid primary key default public.auth_tenant() references public.tenants(id) on delete cascade,
  monthly_hours numeric(6,2) not null default 173.33 check (monthly_hours > 0),
  overtime_multiplier numeric(4,2) not null default 1.00 check (overtime_multiplier between 1 and 3),
  social_rate_employee numeric(5,2) not null default 0 check (social_rate_employee between 0 and 50),
  social_rate_employer numeric(5,2) not null default 0 check (social_rate_employer between 0 and 100),
  params_validated boolean not null default false, validated_by uuid, validated_at timestamptz
);
create table public.hr_employees (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  matricule text, full_name text not null check (length(full_name) between 2 and 160), birth_date date, phone text check (length(phone) <= 30),
  email text check (length(email) <= 160), address text check (length(address) <= 300), emergency_contact text check (length(emergency_contact) <= 200),
  position text check (length(position) <= 120), pole text references public.modules(code),
  contract_type text not null default 'cdi' check (contract_type in ('cdi','cdd','journalier','stage','prestataire')),
  hire_date date not null default current_date, end_date date, status text not null default 'actif' check (status in ('actif','suspendu','sorti')),
  profile_id uuid references public.profiles(id), notes text check (length(notes) <= 1000),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, matricule), unique (id, tenant_id), check (end_date is null or end_date >= hire_date)
);
create unique index on public.hr_employees (profile_id) where profile_id is not null;
create table public.hr_pay_profiles (
  employee_id uuid primary key, tenant_id uuid not null, base_salary numeric(15,0) not null check (base_salary >= 0),
  pay_method text not null default 'especes' check (pay_method in ('especes','virement','mobile_money')), pay_ref text check (length(pay_ref) <= 60), social_no text check (length(social_no) <= 40),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create table public.hr_attendance (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_id uuid not null, day date not null,
  status text not null check (status in ('present','absent','retard','mission')), hours numeric(4,1) check (hours between 0 and 24), overtime numeric(4,1) not null default 0 check (overtime between 0 and 16),
  note text check (length(note) <= 300), marked_by uuid default auth.uid(), unique (employee_id, day),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create index on public.hr_attendance (tenant_id, day);
create table public.hr_leaves (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_id uuid not null,
  kind text not null check (kind in ('annuel','maladie','maternite','sans_solde','autre')), start_date date not null, end_date date not null, days int not null check (days between 1 and 366),
  reason text check (length(reason) <= 500), status text not null default 'demande' check (status in ('demande','approuve','refuse','annule')),
  decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 300), requested_by uuid default auth.uid(), created_at timestamptz not null default now(),
  check (end_date >= start_date), foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create index on public.hr_leaves (tenant_id, status, start_date);
create table public.hr_assignments (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null default public.auth_tenant(), employee_id uuid not null,
  title text not null check (length(title) between 2 and 160), pole text references public.modules(code), project_id uuid,
  start_date date not null default current_date, end_date date, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  check (end_date is null or end_date >= start_date), foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create table public.hr_evaluations (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null default public.auth_tenant(), employee_id uuid not null,
  period text not null check (period ~ '^[0-9]{4}(-S[12]|-T[1-4]|-[0-9]{2})?$'), score int not null check (score between 1 and 5),
  strengths text check (length(strengths) <= 1000), improvements text check (length(improvements) <= 1000), evaluator uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade
);
create table public.hr_payruns (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  period date not null check (period = date_trunc('month', period)::date), status text not null default 'brouillon' check (status in ('brouillon','valide','paye')),
  total_gross numeric(15,0) not null default 0, total_net numeric(15,0) not null default 0, total_employer numeric(15,0) not null default 0,
  created_by uuid default auth.uid(), validated_by uuid, validated_at timestamptz, paid_on date, created_at timestamptz not null default now(),
  unique (tenant_id, period), unique (id, tenant_id)
);
create table public.hr_pay_items (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, employee_id uuid not null, period date not null check (period = date_trunc('month', period)::date),
  kind text not null check (kind in ('prime','indemnite','retenue','avance','retenue_legale')), label text not null check (length(label) between 2 and 120), amount numeric(15,0) not null check (amount > 0),
  payrun_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id) on delete cascade, foreign key (payrun_id, tenant_id) references public.hr_payruns(id, tenant_id) on delete set null (payrun_id)
);
create index on public.hr_pay_items (tenant_id, period);
create table public.hr_payslips (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, payrun_id uuid not null, employee_id uuid not null,
  base numeric(15,0) not null, overtime_hours numeric(6,1) not null default 0, overtime_amount numeric(15,0) not null default 0, gains numeric(15,0) not null default 0,
  gross numeric(15,0) not null, social_employee numeric(15,0) not null default 0, legal_deductions numeric(15,0) not null default 0, deductions numeric(15,0) not null default 0,
  net numeric(15,0) not null check (net >= 0), social_employer numeric(15,0) not null default 0, paid boolean not null default false,
  unique (payrun_id, employee_id), foreign key (payrun_id, tenant_id) references public.hr_payruns(id, tenant_id) on delete cascade, foreign key (employee_id, tenant_id) references public.hr_employees(id, tenant_id)
);

create function public.hr_set_matricule() returns trigger language plpgsql security definer set search_path = '' as $$
begin new.matricule := 'EMP-' || lpad(public.acct_next(new.tenant_id, 'EMP')::text, 4, '0'); return new; end $$;
create trigger hr_employees_matricule before insert on public.hr_employees for each row execute function public.hr_set_matricule();
create function public.hr_emp_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.profile_id is not null and not exists (select 1 from public.profiles where id = new.profile_id and tenant_id = new.tenant_id) then raise exception 'utilisateur invalide'; end if;
  if new.pole is not null and not exists (select 1 from public.tenant_modules where tenant_id = new.tenant_id and module_code = new.pole) then raise exception 'activité non activée'; end if;
  return new;
end $$;
create trigger hr_employees_guard before insert or update of profile_id, pole on public.hr_employees for each row execute function public.hr_emp_guard();

create function public.my_employee() returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.hr_employees where profile_id = auth.uid() and tenant_id = public.auth_tenant() $$;

-- ----- RPC RH -----
create function public.hr_mark(p_employee uuid, p_day date, p_status text, p_hours numeric, p_overtime numeric, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  if p_day > current_date or p_day < current_date - 62 then raise exception 'date hors fenêtre (62 jours passés)'; end if;
  if not exists (select 1 from public.hr_employees where id = p_employee and tenant_id = t and status <> 'sorti') then raise exception 'employé introuvable'; end if;
  if exists (select 1 from public.hr_payruns where tenant_id = t and period = date_trunc('month', p_day)::date and status <> 'brouillon') then raise exception 'mois de paie validé : présence verrouillée'; end if;
  insert into public.hr_attendance (tenant_id, employee_id, day, status, hours, overtime, note) values (t, p_employee, p_day, p_status, p_hours, coalesce(p_overtime, 0), left(p_note, 300))
  on conflict (employee_id, day) do update set status = excluded.status, hours = excluded.hours, overtime = excluded.overtime, note = excluded.note, marked_by = auth.uid();
end $$;

create function public.hr_request_leave(p_employee uuid, p_kind text, p_start date, p_end date, p_reason text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_emp uuid := p_employee; v_id uuid;
begin
  if t is null then raise exception 'accès refusé'; end if;
  if public.auth_rank() < 2 then v_emp := public.my_employee(); end if;
  if v_emp is null or not exists (select 1 from public.hr_employees where id = v_emp and tenant_id = t and status <> 'sorti') then raise exception 'employé introuvable'; end if;
  if p_end < p_start or p_start < current_date - 31 then raise exception 'dates invalides'; end if;
  if exists (select 1 from public.hr_leaves where employee_id = v_emp and status in ('demande','approuve') and daterange(start_date, end_date, '[]') && daterange(p_start, p_end, '[]')) then raise exception 'chevauche un congé existant'; end if;
  insert into public.hr_leaves (tenant_id, employee_id, kind, start_date, end_date, days, reason) values (t, v_emp, p_kind, p_start, p_end, p_end - p_start + 1, left(p_reason, 500)) returning id into v_id;
  insert into public.notifications (tenant_id, user_id, title, body, level, link)
  select t, id, 'Demande de congé', (select full_name from public.hr_employees where id = v_emp) || ' : ' || p_start || ' → ' || p_end, 'info', '#/s/rh' from public.profiles where tenant_id = t and active and role in ('owner','admin','manager');
  return v_id;
end $$;

create function public.hr_decide_leave(p_id uuid, p_approve boolean, p_note text default null) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); lv public.hr_leaves; e public.hr_employees;
begin
  if public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  select * into lv from public.hr_leaves where id = p_id and tenant_id = t and status = 'demande' for update;
  if not found then raise exception 'demande introuvable'; end if;
  select * into e from public.hr_employees where id = lv.employee_id;
  if e.profile_id = auth.uid() then raise exception 'impossible de décider de son propre congé'; end if;
  update public.hr_leaves set status = case when p_approve then 'approuve' else 'refuse' end, decided_by = auth.uid(), decided_at = now(), decision_note = left(p_note, 300) where id = p_id;
  if e.profile_id is not null then
    insert into public.notifications (tenant_id, user_id, title, body, level, link) values (t, e.profile_id, 'Congé ' || case when p_approve then 'approuvé' else 'refusé' end, lv.start_date || ' → ' || lv.end_date, 'info', '#/s/rh');
  end if;
end $$;

create function public.hr_cancel_leave(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  update public.hr_leaves set status = 'annule' where id = p_id and tenant_id = t and status in ('demande','approuve') and start_date >= current_date
    and (public.auth_rank() >= 2 or employee_id = public.my_employee());
  if not found then raise exception 'annulation impossible'; end if;
end $$;

create function public.hr_set_pay_profile(p_employee uuid, p_base numeric, p_method text, p_ref text, p_social_no text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.hr_employees where id = p_employee and tenant_id = t) then raise exception 'employé introuvable'; end if;
  insert into public.hr_pay_profiles (employee_id, tenant_id, base_salary, pay_method, pay_ref, social_no) values (p_employee, t, round(p_base), p_method, left(p_ref, 60), left(p_social_no, 40))
  on conflict (employee_id) do update set base_salary = excluded.base_salary, pay_method = excluded.pay_method, pay_ref = excluded.pay_ref, social_no = excluded.social_no;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id) values (t, auth.uid(), 'PAYPROFILE', null, 'hr_pay_profiles', p_employee::text);
end $$;

create function public.hr_save_settings(p_hours numeric, p_ot numeric, p_soc_emp numeric, p_soc_er numeric, p_validated boolean) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 4 then raise exception 'réservé au propriétaire'; end if;
  insert into public.hr_settings (tenant_id, monthly_hours, overtime_multiplier, social_rate_employee, social_rate_employer, params_validated, validated_by, validated_at)
  values (t, p_hours, p_ot, p_soc_emp, p_soc_er, coalesce(p_validated, false), case when p_validated then auth.uid() end, case when p_validated then now() end)
  on conflict (tenant_id) do update set monthly_hours = excluded.monthly_hours, overtime_multiplier = excluded.overtime_multiplier, social_rate_employee = excluded.social_rate_employee,
    social_rate_employer = excluded.social_rate_employer, params_validated = excluded.params_validated, validated_by = excluded.validated_by, validated_at = excluded.validated_at;
  insert into public.audit_log (tenant_id, user_id, action, entity, meta) values (t, auth.uid(), 'HR_SETTINGS', 'hr_settings', jsonb_build_object('validated', coalesce(p_validated, false)));
end $$;

create function public.hr_add_pay_item(p_employee uuid, p_period date, p_kind text, p_label text, p_amount numeric) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_per date := date_trunc('month', p_period)::date; v_id uuid;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.hr_employees where id = p_employee and tenant_id = t) then raise exception 'employé introuvable'; end if;
  if exists (select 1 from public.hr_payruns where tenant_id = t and period = v_per and status <> 'brouillon') then raise exception 'période de paie validée'; end if;
  insert into public.hr_pay_items (tenant_id, employee_id, period, kind, label, amount) values (t, p_employee, v_per, p_kind, trim(p_label), round(p_amount)) returning id into v_id;
  return v_id;
end $$;

create function public.hr_delete_pay_item(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  delete from public.hr_pay_items i where id = p_id and tenant_id = t and not exists (select 1 from public.hr_payruns r where r.id = i.payrun_id and r.status <> 'brouillon');
  if not found then raise exception 'élément introuvable ou période validée'; end if;
end $$;

create function public.hr_generate_payrun(p_period date) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_per date := date_trunc('month', p_period)::date; v_end date := (date_trunc('month', p_period) + interval '1 month - 1 day')::date;
  s public.hr_settings; run public.hr_payruns; e record; v_ot numeric; v_otamt numeric; v_gains numeric; v_ded numeric; v_leg numeric; v_gross numeric; v_soc numeric; v_net numeric;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if v_per > date_trunc('month', current_date)::date then raise exception 'période future'; end if;
  select * into s from public.hr_settings where tenant_id = t;
  if not found or not s.params_validated then raise exception 'paramètres de paie non validés par le propriétaire'; end if;
  select * into run from public.hr_payruns where tenant_id = t and period = v_per for update;
  if found and run.status <> 'brouillon' then raise exception 'paie déjà validée'; end if;
  if not found then insert into public.hr_payruns (tenant_id, period) values (t, v_per) returning * into run; end if;
  update public.hr_pay_items set payrun_id = null where payrun_id = run.id;
  delete from public.hr_payslips where payrun_id = run.id;
  for e in select em.id, em.full_name, pp.base_salary from public.hr_employees em join public.hr_pay_profiles pp on pp.employee_id = em.id
           where em.tenant_id = t and em.status <> 'sorti' and em.hire_date <= v_end and (em.end_date is null or em.end_date >= v_per) loop
    select coalesce(sum(overtime), 0) into v_ot from public.hr_attendance where employee_id = e.id and day between v_per and v_end;
    v_otamt := round(v_ot * e.base_salary / s.monthly_hours * s.overtime_multiplier);
    select coalesce(sum(amount) filter (where kind in ('prime','indemnite')), 0), coalesce(sum(amount) filter (where kind in ('retenue','avance')), 0), coalesce(sum(amount) filter (where kind = 'retenue_legale'), 0)
      into v_gains, v_ded, v_leg from public.hr_pay_items where employee_id = e.id and period = v_per;
    v_gross := e.base_salary + v_otamt + v_gains; v_soc := round(v_gross * s.social_rate_employee / 100); v_net := v_gross - v_soc - v_ded - v_leg;
    if v_net < 0 then raise exception 'net négatif pour % : revoir retenues/avances', e.full_name; end if;
    insert into public.hr_payslips (tenant_id, payrun_id, employee_id, base, overtime_hours, overtime_amount, gains, gross, social_employee, legal_deductions, deductions, net, social_employer)
    values (t, run.id, e.id, e.base_salary, v_ot, v_otamt, v_gains, v_gross, v_soc, v_leg, v_ded, v_net, round(v_gross * s.social_rate_employer / 100));
    update public.hr_pay_items set payrun_id = run.id where employee_id = e.id and period = v_per;
  end loop;
  update public.hr_payruns set total_gross = coalesce((select sum(gross) from public.hr_payslips where payrun_id = run.id), 0), total_net = coalesce((select sum(net) from public.hr_payslips where payrun_id = run.id), 0),
    total_employer = coalesce((select sum(social_employer) from public.hr_payslips where payrun_id = run.id), 0) where id = run.id;
  return run.id;
end $$;

create function public.hr_validate_payrun(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r public.hr_payruns;
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  select * into r from public.hr_payruns where id = p_id and tenant_id = t and status = 'brouillon' for update;
  if not found then raise exception 'paie introuvable ou déjà validée'; end if;
  if not exists (select 1 from public.hr_payslips where payrun_id = p_id) then raise exception 'aucun bulletin'; end if;
  if r.created_by = auth.uid() and public.auth_rank() < 4 then raise exception 'validation par une autre personne (ou le propriétaire)'; end if;
  update public.hr_payruns set status = 'valide', validated_by = auth.uid(), validated_at = now() where id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id) values (t, auth.uid(), 'PAYRUN_VALIDATED', 'hr_payruns', p_id::text);
end $$;

create function public.hr_mark_paid(p_id uuid, p_date date default current_date) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_date > current_date then raise exception 'date future'; end if;
  update public.hr_payruns set status = 'paye', paid_on = p_date where id = p_id and tenant_id = t and status = 'valide';
  if not found then raise exception 'paie non validée'; end if;
  update public.hr_payslips set paid = true where payrun_id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, entity, entity_id) values (t, auth.uid(), 'PAYRUN_PAID', 'hr_payruns', p_id::text);
end $$;

-- ===================== Audit + RLS + privilèges =====================
do $$
declare x text;
begin
  foreach x in array array['crm_stages','crm_leads','crm_activities','crm_templates','crm_outbox','hr_employees','hr_attendance','hr_leaves','hr_assignments','hr_evaluations','hr_payruns','hr_pay_items','hr_payslips'] loop
    if x not in ('crm_stages') then execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, ''); end if;
    execute format('alter table public.%I enable row level security', x);
    execute format('revoke all on public.%I from anon', x);
  end loop;
  foreach x in array array['crm_stage_log','hr_pay_profiles','hr_settings'] loop
    execute format('alter table public.%I enable row level security', x); execute format('revoke all on public.%I from anon', x);
  end loop;
end $$;

-- CRM
create policy crm_stages_s on public.crm_stages for select to authenticated using (tenant_id = public.auth_tenant());
create policy crm_stages_w on public.crm_stages for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy crm_leads_s on public.crm_leads for select to authenticated using (tenant_id = public.auth_tenant() and (owner_id = auth.uid() or created_by = auth.uid() or public.auth_rank() >= 2));
create policy crm_leads_i on public.crm_leads for insert to authenticated with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 1 and (owner_id = auth.uid() or public.auth_rank() >= 2));
create policy crm_leads_u on public.crm_leads for update to authenticated using (tenant_id = public.auth_tenant() and (owner_id = auth.uid() or created_by = auth.uid() or public.auth_rank() >= 2))
  with check (tenant_id = public.auth_tenant() and (owner_id = auth.uid() or public.auth_rank() >= 2));
create policy crm_leads_d on public.crm_leads for delete to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy crm_log_s on public.crm_stage_log for select to authenticated using (tenant_id = public.auth_tenant() and public.crm_can_touch(lead_id));
create policy crm_act_s on public.crm_activities for select to authenticated using (tenant_id = public.auth_tenant() and public.crm_can_touch(lead_id));
create policy crm_act_i on public.crm_activities for insert to authenticated with check (tenant_id = public.auth_tenant() and public.crm_can_touch(lead_id));
create policy crm_tpl_s on public.crm_templates for select to authenticated using (tenant_id = public.auth_tenant());
create policy crm_tpl_w on public.crm_templates for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 2) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 2);
create policy crm_out_s on public.crm_outbox for select to authenticated using (tenant_id = public.auth_tenant() and (created_by = auth.uid() or public.auth_rank() >= 3));
-- RH
create policy hr_emp_s on public.hr_employees for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or profile_id = auth.uid()));
create policy hr_emp_i on public.hr_employees for insert to authenticated with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_emp_u on public.hr_employees for update to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_att_s on public.hr_attendance for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or employee_id = public.my_employee()));
create policy hr_lv_s on public.hr_leaves for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or employee_id = public.my_employee()));
create policy hr_asg_s on public.hr_assignments for select to authenticated using (tenant_id = public.auth_tenant() and (public.auth_rank() >= 2 or employee_id = public.my_employee()));
create policy hr_asg_w on public.hr_assignments for all to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 2) with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 2);
create policy hr_ev_s on public.hr_evaluations for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_ev_i on public.hr_evaluations for insert to authenticated with check (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_pp_s on public.hr_pay_profiles for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_set_s on public.hr_settings for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_run_s on public.hr_payruns for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_item_s on public.hr_pay_items for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);
create policy hr_slip_s on public.hr_payslips for select to authenticated using (tenant_id = public.auth_tenant() and public.auth_rank() >= 3);

-- Colonnes : écritures directes limitées, tout le reste par RPC
revoke insert, update, delete on all tables in schema public from anon;
revoke insert, update, delete on public.crm_stage_log, public.crm_outbox, public.hr_pay_profiles, public.hr_settings, public.hr_attendance, public.hr_leaves, public.hr_pay_items, public.hr_payruns, public.hr_payslips from authenticated;
revoke update, delete on public.crm_activities, public.hr_evaluations from authenticated;
revoke delete on public.hr_employees, public.crm_stages from authenticated;
revoke update, insert on public.crm_stages from authenticated;
grant insert (code, label, sort, kind) on public.crm_stages to authenticated;
grant update (label, sort, active) on public.crm_stages to authenticated;
revoke insert (stage_id, party_id, lost_reason, won_at, created_by) on public.crm_leads from authenticated;
revoke update on public.crm_leads from authenticated;
grant update (name, company, phone, whatsapp, email, source, pole, need, owner_id, est_amount, next_action, next_action_date) on public.crm_leads to authenticated;
grant update on public.crm_templates to authenticated;
revoke insert (created_by) on public.crm_activities from authenticated;
revoke insert (matricule, created_by) on public.hr_employees from authenticated;
revoke update on public.hr_employees from authenticated;
grant update (full_name, birth_date, phone, email, address, emergency_contact, position, pole, contract_type, hire_date, end_date, status, profile_id, notes) on public.hr_employees to authenticated;
revoke update (employee_id, tenant_id) on public.hr_assignments from authenticated;
revoke insert (evaluator) on public.hr_evaluations from authenticated;
create view public.hr_employee_view with (security_invoker = true) as
select e.*, (e.end_date is not null and e.end_date <= current_date + 30 and e.status = 'actif') as contract_expiring from public.hr_employees e;
grant select on public.crm_lead_view, public.hr_employee_view to authenticated;
revoke all on public.crm_lead_view, public.hr_employee_view from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on function public.auth_rank(), public.my_employee(), public.crm_can_touch(uuid), public.seed_crm(uuid), public.crm_lead_guard(), public.crm_lead_log(), public.hr_set_matricule(), public.hr_emp_guard() from public, anon;
grant execute on function public.auth_rank(), public.my_employee(), public.crm_can_touch(uuid) to authenticated;
revoke execute on function public.seed_crm(uuid), public.crm_lead_guard(), public.crm_lead_log(), public.hr_set_matricule(), public.hr_emp_guard() from authenticated;
revoke execute on function public.crm_init(), public.crm_move_lead(uuid,text,text), public.crm_enqueue(uuid,text,text,text), public.crm_stats(date,date), public.hr_mark(uuid,date,text,numeric,numeric,text),
  public.hr_request_leave(uuid,text,date,date,text), public.hr_decide_leave(uuid,boolean,text), public.hr_cancel_leave(uuid), public.hr_set_pay_profile(uuid,numeric,text,text,text),
  public.hr_save_settings(numeric,numeric,numeric,numeric,boolean), public.hr_add_pay_item(uuid,date,text,text,numeric), public.hr_delete_pay_item(uuid), public.hr_generate_payrun(date),
  public.hr_validate_payrun(uuid), public.hr_mark_paid(uuid,date) from public, anon;
grant execute on function public.crm_init(), public.crm_move_lead(uuid,text,text), public.crm_enqueue(uuid,text,text,text), public.crm_stats(date,date), public.hr_mark(uuid,date,text,numeric,numeric,text),
  public.hr_request_leave(uuid,text,date,date,text), public.hr_decide_leave(uuid,boolean,text), public.hr_cancel_leave(uuid), public.hr_set_pay_profile(uuid,numeric,text,text,text),
  public.hr_save_settings(numeric,numeric,numeric,numeric,boolean), public.hr_add_pay_item(uuid,date,text,text,numeric), public.hr_delete_pay_item(uuid), public.hr_generate_payrun(date),
  public.hr_validate_payrun(uuid), public.hr_mark_paid(uuid,date) to authenticated;

-- ===================== Cockpit : alertes CRM / RH =====================
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb; v_immo jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;
  v_ops := v_ops || jsonb_build_object(
    'sou_late', (select count(*) from public.sou_orders where tenant_id = t and status in ('accepte','en_fabrication') and due_date is not null and due_date < current_date),
    'sou_unbilled', (select count(*) from public.sou_orders where tenant_id = t and status in ('termine','livre') and customer_id is not null and invoice_id is null),
    'fro_late', (select count(*) from public.fro_interventions where tenant_id = t and status in ('planifie','en_cours') and planned_date < current_date),
    'fro_service_due', (select count(*) from public.fro_equipment e join public.fro_contracts k on k.id = e.contract_id where e.tenant_id = t and e.active and k.status = 'actif' and e.next_service_due is not null and e.next_service_due <= current_date + 30),
    'fro_unbilled', (select count(*) from public.fro_interventions where tenant_id = t and status = 'termine' and invoice_id is null and coverage is distinct from 'garantie' and (labor_amount > 0 or exists (select 1 from public.fro_parts f where f.intervention_id = fro_interventions.id and f.unit_price > 0))),
    'fro_contracts_expiring', (select count(*) from public.fro_contracts where tenant_id = t and status = 'actif' and end_date <= current_date + 30));

  v_ops := v_ops || jsonb_build_object(
    'crm_overdue', (select count(*) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote') and l.next_action_date < current_date),
    'crm_open_amount', (select coalesce(sum(l.est_amount), 0) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote')),
    'hr_leaves_pending', (select count(*) from public.hr_leaves where tenant_id = t and status = 'demande' and created_at < now() - interval '3 days'),
    'hr_contracts_expiring', (select count(*) from public.hr_employees where tenant_id = t and status = 'actif' and end_date is not null and end_date <= current_date + 30));


  -- ImmoSuite (indicateurs, hors consolidation comptable)
  if exists (select 1 from public.tenant_modules where tenant_id = t and module_code = 'immo') then
    v_immo := public.immo_kpi_raw(p_from, p_to);
    if not coalesce((v_immo->>'available')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'immo_offline', 'text', 'ImmoSuite non connecté : tables pi_* absentes', 'link', '#/m/immo');
    end if;
  end if;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  if (v_ops->>'sou_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'sou_late', 'text', (v_ops->>'sou_late') || ' commande(s) de fabrication en retard', 'link', '#/m/soudure'); end if;
  if (v_ops->>'fro_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_late', 'text', (v_ops->>'fro_late') || ' intervention(s) froid en retard', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_service', 'text', (v_ops->>'fro_service_due') || ' entretien(s) sous contrat à planifier (30 j)', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'fro_expiring', 'text', (v_ops->>'fro_contracts_expiring') || ' contrat(s) d''entretien expirent sous 30 j', 'link', '#/m/froid'); end if;
  if (v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ws_unbilled', 'text', ((v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int) || ' commande(s)/intervention(s) non facturée(s)', 'link', '#/s/facturation'); end if;
  if (v_ops->>'crm_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'crm_overdue', 'text', (v_ops->>'crm_overdue') || ' relance(s) commerciale(s) en retard', 'link', '#/s/crm'); end if;
  if (v_ops->>'hr_leaves_pending')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'hr_leaves', 'text', (v_ops->>'hr_leaves_pending') || ' demande(s) de congé en attente depuis plus de 3 jours', 'link', '#/s/rh'); end if;
  if (v_ops->>'hr_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'hr_contracts', 'text', (v_ops->>'hr_contracts_expiring') || ' contrat(s) de travail arrivent à échéance (30 j)', 'link', '#/s/rh'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

-- J10 : BTP v2 — devis -> chantier, situations de travaux (retenue de garantie paramétrable), sous-traitants,
-- journal de chantier, planning, réception & réserves, rentabilité. Aucun taux codé en dur : paramètre tenant + surcharge par chantier.
-- Hors périmètre (ImmoSuite) : déboursé sec détaillé, métré, bibliothèque d'ouvrages.

-- ===================== Paramètres =====================
alter table public.tenant_settings add column btp_retention_rate numeric(4,2) not null default 5 check (btp_retention_rate between 0 and 20);
grant update (btp_retention_rate) on public.tenant_settings to authenticated;

-- ===================== Chantiers : marché, client, réception =====================
alter table public.btp_projects
  add column client_id uuid references public.parties(id),
  add column contract_amount numeric(15,0) not null default 0 check (contract_amount >= 0),
  add column retention_rate numeric(4,2) check (retention_rate between 0 and 20),
  add column quote_id uuid,
  add column reception_date date,
  add column reception_status text not null default 'aucune' check (reception_status in ('aucune','pv_signe','reserves','levee')),
  add column retention_release_date date;
create unique index on public.btp_projects (quote_id) where quote_id is not null;

alter table public.btp_phases
  add column amount numeric(15,0) not null default 0 check (amount >= 0),
  add column start_date date, add column end_date date,
  add constraint btp_phases_dates check (end_date is null or start_date is null or end_date >= start_date);

-- Garde : montants / réception uniquement par procédures ; taux de retenue réservé aux admins
create function public.btp_project_guard() returns trigger language plpgsql as $$
begin
  if new.client_id is not null and not exists (select 1 from public.parties where id = new.client_id and tenant_id = new.tenant_id) then raise exception 'client invalide'; end if;
  if tg_op = 'INSERT' then
    if new.retention_rate is not null and public.auth_rank() < 3 then raise exception 'taux de retenue réservé aux administrateurs'; end if;
    if coalesce(current_setting('btp.internal', true), '') <> '1' and (new.contract_amount <> 0 or new.quote_id is not null or new.reception_date is not null
       or new.reception_status <> 'aucune' or new.retention_release_date is not null) then raise exception 'champ géré par procédure'; end if;
  else
    if new.retention_rate is distinct from old.retention_rate and public.auth_rank() < 3 then raise exception 'taux de retenue réservé aux administrateurs'; end if;
    if coalesce(current_setting('btp.internal', true), '') <> '1' and (new.contract_amount is distinct from old.contract_amount or new.quote_id is distinct from old.quote_id
       or new.reception_date is distinct from old.reception_date or new.reception_status is distinct from old.reception_status
       or new.retention_release_date is distinct from old.retention_release_date) then raise exception 'champ géré par procédure'; end if;
  end if;
  return new;
end $$;
create trigger btp_projects_guard before insert or update on public.btp_projects for each row execute function public.btp_project_guard();

create function public.btp_phase_guard() returns trigger language plpgsql as $$
begin
  if coalesce(current_setting('btp.internal', true), '') <> '1' and ((tg_op = 'INSERT' and new.amount <> 0) or (tg_op = 'UPDATE' and new.amount is distinct from old.amount)) then
    raise exception 'montant de phase géré par procédure';
  end if;
  return new;
end $$;
create trigger btp_phases_guard before insert or update on public.btp_phases for each row execute function public.btp_phase_guard();

-- ===================== Situations de travaux =====================
create table public.btp_situations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  project_id uuid not null, seq int not null check (seq > 0),
  situation_date date not null default current_date,
  status text not null default 'brouillon' check (status in ('brouillon','validee','facturee','annulee')),
  retention_rate numeric(4,2) not null check (retention_rate between 0 and 20),
  total_ht numeric(15,0) not null default 0 check (total_ht >= 0),
  retention numeric(15,0) not null default 0 check (retention >= 0),
  invoice_id uuid, created_by uuid default auth.uid(), validated_by uuid, created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (project_id, seq), unique (id, tenant_id)
);
create table public.btp_situation_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  situation_id uuid not null, phase_id uuid not null,
  prev_pct numeric(5,2) not null check (prev_pct between 0 and 100), cum_pct numeric(5,2) not null check (cum_pct between 0 and 100),
  amount numeric(15,0) not null check (amount >= 0),
  foreign key (situation_id, tenant_id) references public.btp_situations(id, tenant_id) on delete cascade,
  foreign key (phase_id, tenant_id) references public.btp_phases(id, tenant_id) on delete cascade,
  check (cum_pct >= prev_pct), unique (situation_id, phase_id)
);
create index on public.btp_situations (project_id, seq);
create index on public.btp_situation_lines (phase_id);

-- ===================== Sous-traitants =====================
create table public.btp_subcontracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  project_id uuid not null, party_id uuid not null references public.parties(id),
  scope text not null check (length(scope) between 2 and 300),
  amount numeric(15,0) not null check (amount > 0),
  status text not null default 'brouillon' check (status in ('brouillon','actif','solde','resilie')),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id)
);
create table public.btp_sub_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  subcontract_id uuid not null, pay_date date not null default current_date,
  amount numeric(15,0) not null check (amount > 0), label text check (length(label) <= 200),
  expense_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (subcontract_id, tenant_id) references public.btp_subcontracts(id, tenant_id) on delete cascade
);
create index on public.btp_subcontracts (project_id);
create index on public.btp_sub_payments (subcontract_id);
create function public.btp_sub_guard() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.parties where id = new.party_id and tenant_id = new.tenant_id and active) then raise exception 'sous-traitant invalide'; end if;
  return new;
end $$;
create trigger btp_subcontracts_guard before insert on public.btp_subcontracts for each row execute function public.btp_sub_guard();

-- ===================== Journal de chantier =====================
create table public.btp_site_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null, log_date date not null default current_date,
  weather text not null default 'soleil' check (weather in ('soleil','nuageux','pluie','orage','autre')),
  workers smallint not null default 0 check (workers between 0 and 5000),
  work_done text check (length(work_done) <= 2000), incidents text check (length(incidents) <= 2000),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (project_id, log_date)
);
create function public.btp_log_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and old.created_by is distinct from auth.uid() and public.auth_rank() < 2 then raise exception 'modification réservée à l''auteur ou à un responsable'; end if;
  if tg_op = 'UPDATE' and (new.project_id <> old.project_id or new.log_date <> old.log_date) then raise exception 'projet/date immuables'; end if;
  return new;
end $$;
create trigger btp_site_log_guard before update on public.btp_site_log for each row execute function public.btp_log_guard();

-- ===================== Réserves =====================
create table public.btp_reserves (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null, label text not null check (length(label) between 2 and 300),
  location text check (length(location) <= 160), due_date date,
  status text not null default 'ouverte' check (status in ('ouverte','levee')),
  lifted_on date, lifted_by uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade
);
create index on public.btp_reserves (project_id, status);

-- Audit
create trigger audit_btp_situations  after insert or update or delete on public.btp_situations  for each row execute function public.btp_audit();
create trigger audit_btp_subcontracts after insert or update or delete on public.btp_subcontracts for each row execute function public.btp_audit();
create trigger audit_btp_sub_payments after insert or update or delete on public.btp_sub_payments for each row execute function public.btp_audit();
create trigger audit_btp_site_log    after insert or update or delete on public.btp_site_log    for each row execute function public.btp_audit();
create trigger audit_btp_reserves    after insert or update or delete on public.btp_reserves    for each row execute function public.btp_audit();

-- RLS (lecture/écriture module btp ; suppression : journal = admin, sous-traitance = brouillon, reste = procédures)
do $$
declare t text;
begin
  foreach t in array array['btp_situations','btp_situation_lines','btp_subcontracts','btp_sub_payments','btp_site_log','btp_reserves'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp''))', t||'_s', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
create policy btp_subcontracts_i on public.btp_subcontracts for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_subcontracts_d on public.btp_subcontracts for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('btp','write'));
create policy btp_site_log_i on public.btp_site_log for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_site_log_u on public.btp_site_log for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write')) with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_site_log_d on public.btp_site_log for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','admin'));
create policy btp_reserves_d on public.btp_reserves for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'ouverte' and public.has_module('btp','admin'));
revoke insert, update on public.btp_reserves from authenticated;            -- ajout/levée par procédure
revoke insert, update, delete on public.btp_situations, public.btp_situation_lines, public.btp_sub_payments from authenticated;
revoke insert, update on public.btp_subcontracts from authenticated;
grant insert (project_id, party_id, scope, amount) on public.btp_subcontracts to authenticated;   -- statut par procédure

-- ===================== Procédures =====================
-- Devis accepté -> chantier (budget = débours, marché = prix HT du devis)
create function public.btp_accept_quote(p_quote uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); q public.btp_quotes; v_deb numeric; v_pid uuid := gen_random_uuid(); v_party uuid; v_n int;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  select * into q from public.btp_quotes where id = p_quote and tenant_id = t for update;
  if not found then raise exception 'devis introuvable'; end if;
  if q.status not in ('envoye','accepte') then raise exception 'devis à envoyer avant acceptation'; end if;
  if q.project_id is not null then raise exception 'devis déjà lié à un chantier'; end if;
  select coalesce(sum(qty * unit_cost), 0) into v_deb from public.btp_quote_lines where quote_id = p_quote;
  if v_deb <= 0 then raise exception 'devis sans montant'; end if;
  select count(*), min(id::text)::uuid into v_n, v_party from public.parties where tenant_id = t and active and lower(name) = lower(q.client_name);
  if v_n <> 1 then v_party := null; end if;
  perform set_config('btp.internal', '1', true);
  insert into public.btp_projects (id, tenant_id, name, client_name, client_id, status, budget, contract_amount, quote_id)
  values (v_pid, t, coalesce(nullif(q.title, ''), 'Chantier ' || q.client_name), q.client_name, v_party, 'en_cours', round(v_deb), round(v_deb * q.coef), p_quote);
  update public.btp_quotes set status = 'accepte', project_id = v_pid where id = p_quote;
  return v_pid;
end $$;

-- Marché saisi manuellement (chantier sans devis) : administrateur, avant toute situation
create function public.btp_set_contract(p_project uuid, p_amount numeric) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 or not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if p_amount is null or p_amount < 0 or p_amount <> trunc(p_amount) then raise exception 'montant invalide'; end if;
  perform 1 from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if exists (select 1 from public.btp_situations where project_id = p_project and status <> 'annulee') then raise exception 'situations existantes : marché verrouillé'; end if;
  if (select coalesce(sum(amount), 0) from public.btp_phases where project_id = p_project) > p_amount then raise exception 'inférieur à la répartition par phase'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set contract_amount = p_amount where id = p_project;
end $$;

-- Répartition du marché par phase [{phase_id, amount}]
create function public.btp_set_phase_amounts(p_project uuid, p_amounts jsonb) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); pr public.btp_projects; x jsonb; v_sum numeric;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if jsonb_typeof(p_amounts) <> 'array' then raise exception 'répartition invalide'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if exists (select 1 from public.btp_situations where project_id = p_project and status <> 'annulee') then raise exception 'situations existantes : répartition verrouillée'; end if;
  perform set_config('btp.internal', '1', true);
  for x in select value from jsonb_array_elements(p_amounts) loop
    if (x->>'amount')::numeric < 0 then raise exception 'montant négatif'; end if;
    update public.btp_phases set amount = round((x->>'amount')::numeric) where id = (x->>'phase_id')::uuid and project_id = p_project and tenant_id = t;
    if not found then raise exception 'phase invalide'; end if;
  end loop;
  select coalesce(sum(amount), 0) into v_sum from public.btp_phases where project_id = p_project;
  if v_sum > pr.contract_amount then raise exception 'répartition (%) supérieure au marché (%)', v_sum, pr.contract_amount; end if;
end $$;

-- Situation brouillon : p_pcts = [{phase_id, cum_pct}] (cumul d'avancement par phase)
create function public.btp_create_situation(p_project uuid, p_date date, p_pcts jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); pr public.btp_projects; v_id uuid := gen_random_uuid(); v_seq int; v_rate numeric; v_tot numeric := 0;
        ph record; v_prev numeric; v_cum numeric; v_amt numeric; v_x jsonb;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if jsonb_typeof(p_pcts) <> 'array' then raise exception 'avancement invalide'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if pr.status <> 'en_cours' then raise exception 'chantier non en cours'; end if;
  if pr.contract_amount <= 0 then raise exception 'montant du marché non défini'; end if;
  if exists (select 1 from public.btp_situations where project_id = p_project and status = 'brouillon') then raise exception 'une situation brouillon existe déjà'; end if;
  if not exists (select 1 from public.btp_phases where project_id = p_project and amount > 0) then raise exception 'répartir le marché par phase'; end if;
  select coalesce(max(seq), 0) + 1 into v_seq from public.btp_situations where project_id = p_project;
  v_rate := coalesce(pr.retention_rate, (select btp_retention_rate from public.tenant_settings where tenant_id = t), 0);
  insert into public.btp_situations (id, tenant_id, project_id, seq, situation_date, retention_rate)
  values (v_id, t, p_project, v_seq, coalesce(p_date, current_date), v_rate);
  for ph in select * from public.btp_phases where project_id = p_project and amount > 0 order by sort loop
    select coalesce(max(l.cum_pct), 0) into v_prev from public.btp_situation_lines l join public.btp_situations s on s.id = l.situation_id
     where l.phase_id = ph.id and s.status in ('validee','facturee');
    select e.value into v_x from jsonb_array_elements(p_pcts) e(value) where e.value->>'phase_id' = ph.id::text limit 1;
    v_cum := case when v_x is null then v_prev else (v_x->>'cum_pct')::numeric end;
    if v_cum < v_prev or v_cum > 100 then raise exception 'avancement invalide pour la phase %', ph.name; end if;
    v_amt := round(ph.amount * (v_cum - v_prev) / 100);
    insert into public.btp_situation_lines (tenant_id, situation_id, phase_id, prev_pct, cum_pct, amount) values (t, v_id, ph.id, v_prev, v_cum, v_amt);
    v_tot := v_tot + v_amt;
  end loop;
  if v_tot <= 0 then raise exception 'aucun avancement à facturer'; end if;
  update public.btp_situations set total_ht = v_tot, retention = round(v_tot * v_rate / 100) where id = v_id;
  return v_id;
end $$;

-- Validation : responsable (rang >= 2), distinct de l'auteur sauf propriétaire
create function public.btp_validate_situation(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_situations;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'validation réservée aux responsables'; end if;
  select * into s from public.btp_situations where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'brouillon' then raise exception 'situation non validable'; end if;
  if s.created_by = auth.uid() and public.auth_rank() < 4 then raise exception 'validation par un autre responsable'; end if;
  update public.btp_situations set status = 'validee', validated_by = auth.uid() where id = p_id;
  update public.btp_phases p set progress = round(l.cum_pct)::smallint from public.btp_situation_lines l where l.situation_id = p_id and l.phase_id = p.id;
end $$;

create function public.btp_cancel_situation(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_situations;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'annulation réservée aux responsables'; end if;
  select * into s from public.btp_situations where id = p_id and tenant_id = t for update;
  if not found or s.status not in ('brouillon','validee') then raise exception 'situation non annulable (facturée ou déjà annulée)'; end if;
  if s.seq < (select max(seq) from public.btp_situations where project_id = s.project_id and status <> 'annulee') then raise exception 'seule la dernière situation est annulable'; end if;
  if s.status = 'validee' then
    update public.btp_phases p set progress = round(l.prev_pct)::smallint from public.btp_situation_lines l where l.situation_id = p_id and l.phase_id = p.id;
  end if;
  update public.btp_situations set status = 'annulee' where id = p_id;
end $$;

-- Facturation : ligne compte 705 (travaux) ; la retenue reste à encaisser (créance client) jusqu'à levée
create function public.btp_invoice_situation(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_situations; pr public.btp_projects; v_id uuid := gen_random_uuid(); v_vat numeric; v_cum numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into s from public.btp_situations where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'validee' then raise exception 'situation non validée'; end if;
  select * into pr from public.btp_projects where id = s.project_id;
  if pr.client_id is null then raise exception 'renseigner le client (fiche tiers) du chantier'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  select round(sum(l.cum_pct * ph.amount) / nullif(sum(ph.amount), 0), 1) into v_cum
    from public.btp_situation_lines l join public.btp_phases ph on ph.id = l.phase_id where l.situation_id = p_id;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes)
  values (v_id, t, pr.client_id, 'btp', pr.id, current_date,
          'Situation n° ' || s.seq || ' — ' || pr.code || ' · retenue de garantie ' || s.retention_rate || ' % (' || s.retention || ' F) à régler à la levée');
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, 'Situation de travaux n° ' || s.seq || ' — ' || pr.name || ' (avancement cumulé ' || coalesce(v_cum, 0) || ' %)', 1, s.total_ht, coalesce(v_vat, 18), '705');
  update public.btp_situations set status = 'facturee', invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- Sous-traitance
create function public.btp_set_subcontract_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_subcontracts; b numeric; v_committed numeric;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'réservé aux responsables'; end if;
  select * into s from public.btp_subcontracts where id = p_id and tenant_id = t for update;
  if not found then raise exception 'contrat introuvable'; end if;
  if not ((s.status = 'brouillon' and p_status in ('actif','resilie')) or (s.status = 'actif' and p_status = 'resilie')) then raise exception 'transition interdite'; end if;
  if p_status = 'actif' then
    select budget into b from public.btp_projects where id = s.project_id;
    select coalesce(sum(amount), 0) into v_committed from public.btp_subcontracts where project_id = s.project_id and status in ('actif','solde');
    if b > 0 and v_committed + s.amount > b then raise exception 'engagements sous-traitance (%) supérieurs au budget du chantier (%)', v_committed + s.amount, b; end if;
  end if;
  update public.btp_subcontracts set status = p_status where id = p_id;
end $$;

create function public.btp_pay_subcontract(p_id uuid, p_amount numeric, p_date date, p_label text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_subcontracts; v_paid numeric; v_exp uuid := gen_random_uuid(); v_pay uuid := gen_random_uuid(); v_name text;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if p_amount is null or p_amount <= 0 or p_amount <> trunc(p_amount) then raise exception 'montant invalide'; end if;
  select * into s from public.btp_subcontracts where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'actif' then raise exception 'contrat non actif'; end if;
  select coalesce(sum(amount), 0) into v_paid from public.btp_sub_payments where subcontract_id = p_id;
  if v_paid + p_amount > s.amount then raise exception 'dépasse le contrat (reste %)', s.amount - v_paid; end if;
  select name into v_name from public.parties where id = s.party_id;
  insert into public.btp_expenses (id, tenant_id, project_id, spent_on, category, label, supplier, amount, paid)
  values (v_exp, t, s.project_id, coalesce(p_date, current_date), 'sous_traitance', coalesce(nullif(p_label, ''), 'Sous-traitance : ' || s.scope), v_name, p_amount, true);
  insert into public.btp_sub_payments (id, tenant_id, subcontract_id, pay_date, amount, label, expense_id)
  values (v_pay, t, p_id, coalesce(p_date, current_date), p_amount, nullif(p_label, ''), v_exp);
  if v_paid + p_amount = s.amount then update public.btp_subcontracts set status = 'solde' where id = p_id; end if;
  return v_pay;
end $$;

-- Réception / réserves
create function public.btp_add_reserve(p_project uuid, p_label text, p_location text, p_due date) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid();
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  perform 1 from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  insert into public.btp_reserves (id, tenant_id, project_id, label, location, due_date) values (v_id, t, p_project, p_label, nullif(p_location, ''), p_due);
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set reception_status = 'reserves' where id = p_project and reception_date is not null;
  return v_id;
end $$;

create function public.btp_lift_reserve(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r public.btp_reserves;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  select * into r from public.btp_reserves where id = p_id and tenant_id = t for update;
  if not found or r.status <> 'ouverte' then raise exception 'réserve introuvable ou déjà levée'; end if;
  update public.btp_reserves set status = 'levee', lifted_on = current_date, lifted_by = auth.uid() where id = p_id;
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set reception_status = 'levee'
   where id = r.project_id and reception_date is not null and not exists (select 1 from public.btp_reserves where project_id = r.project_id and status = 'ouverte');
end $$;

create function public.btp_receive_project(p_project uuid, p_date date, p_release date) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); pr public.btp_projects;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'réception réservée aux responsables'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if pr.status not in ('en_cours','termine') then raise exception 'chantier non en cours'; end if;
  if pr.reception_date is not null then raise exception 'réception déjà prononcée'; end if;
  if p_date is null or p_date > current_date then raise exception 'date de réception invalide'; end if;
  if p_release is not null and p_release < p_date then raise exception 'date de levée de retenue antérieure à la réception'; end if;
  if exists (select 1 from public.btp_phases where project_id = p_project and amount > 0 and progress < 100) then raise exception 'avancement inférieur à 100 pour cent sur certaines phases'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set reception_date = p_date, retention_release_date = p_release, status = 'termine',
    reception_status = case when exists (select 1 from public.btp_reserves where project_id = p_project and status = 'ouverte') then 'reserves' else 'pv_signe' end
  where id = p_project;
end $$;

-- Taux de retenue par défaut du tenant (administrateur)
create function public.btp_set_default_retention(p_rate numeric) returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_rate is null or p_rate < 0 or p_rate > 20 then raise exception 'taux invalide'; end if;
  update public.tenant_settings set btp_retention_rate = p_rate where tenant_id = public.auth_tenant();
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id) values (public.auth_tenant(), auth.uid(), 'UPDATE', 'btp', 'btp_retention_default', p_rate::text);
end $$;

-- ===================== Vue rentabilité =====================
create view public.btp_finance_view with (security_invoker = true) as
select p.id as project_id, p.tenant_id, p.contract_amount, p.budget, p.reception_status, p.reception_date, p.retention_release_date,
  coalesce(e.spent, 0) as spent,
  coalesce(s.billed, 0) as billed_ht, coalesce(s.retention_held, 0) as retention_held,
  coalesce(s.committed, 0) as situated_ht, p.contract_amount - coalesce(s.committed, 0) as remaining_ht,
  coalesce(s.to_invoice, 0) as sit_to_invoice,
  coalesce(s.billed, 0) - coalesce(e.spent, 0) as margin_actual,
  p.contract_amount - greatest(p.budget, coalesce(e.spent, 0)) as margin_forecast,
  coalesce(r.open, 0) as reserves_open,
  coalesce(sc.committed, 0) as sub_committed, coalesce(sc.paid, 0) as sub_paid
from public.btp_projects p
left join (select project_id, sum(amount) spent from public.btp_expenses group by 1) e on e.project_id = p.id
left join (select project_id,
             sum(total_ht) filter (where status = 'facturee') billed, sum(retention) filter (where status = 'facturee') retention_held,
             sum(total_ht) filter (where status in ('brouillon','validee','facturee')) committed, count(*) filter (where status = 'validee') to_invoice
           from public.btp_situations group by 1) s on s.project_id = p.id
left join (select project_id, count(*) open from public.btp_reserves where status = 'ouverte' group by 1) r on r.project_id = p.id
left join (select c.project_id, sum(c.amount) filter (where c.status in ('actif','solde')) committed,
             (select coalesce(sum(pp.amount), 0) from public.btp_sub_payments pp join public.btp_subcontracts c2 on c2.id = pp.subcontract_id where c2.project_id = c.project_id) paid
           from public.btp_subcontracts c group by c.project_id) sc on sc.project_id = p.id;
revoke all on public.btp_finance_view from anon;
grant select on public.btp_finance_view to authenticated;

revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke execute on function public.btp_project_guard(), public.btp_phase_guard(), public.btp_sub_guard(), public.btp_log_guard() from public, anon, authenticated;
revoke execute on function public.btp_accept_quote(uuid), public.btp_set_contract(uuid,numeric), public.btp_set_phase_amounts(uuid,jsonb), public.btp_create_situation(uuid,date,jsonb),
  public.btp_validate_situation(uuid), public.btp_cancel_situation(uuid), public.btp_invoice_situation(uuid), public.btp_set_subcontract_status(uuid,text),
  public.btp_pay_subcontract(uuid,numeric,date,text), public.btp_add_reserve(uuid,text,text,date), public.btp_lift_reserve(uuid), public.btp_receive_project(uuid,date,date),
  public.btp_set_default_retention(numeric) from public, anon;
grant execute on function public.btp_accept_quote(uuid), public.btp_set_contract(uuid,numeric), public.btp_set_phase_amounts(uuid,jsonb), public.btp_create_situation(uuid,date,jsonb),
  public.btp_validate_situation(uuid), public.btp_cancel_situation(uuid), public.btp_invoice_situation(uuid), public.btp_set_subcontract_status(uuid,text),
  public.btp_pay_subcontract(uuid,numeric,date,text), public.btp_add_reserve(uuid,text,text,date), public.btp_lift_reserve(uuid), public.btp_receive_project(uuid,date,date),
  public.btp_set_default_retention(numeric) to authenticated;

-- ===================== Cockpit DG : indicateurs BTP v2 =====================
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb; v_immo jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;
  v_ops := v_ops || jsonb_build_object(
    'sou_late', (select count(*) from public.sou_orders where tenant_id = t and status in ('accepte','en_fabrication') and due_date is not null and due_date < current_date),
    'sou_unbilled', (select count(*) from public.sou_orders where tenant_id = t and status in ('termine','livre') and customer_id is not null and invoice_id is null),
    'fro_late', (select count(*) from public.fro_interventions where tenant_id = t and status in ('planifie','en_cours') and planned_date < current_date),
    'fro_service_due', (select count(*) from public.fro_equipment e join public.fro_contracts k on k.id = e.contract_id where e.tenant_id = t and e.active and k.status = 'actif' and e.next_service_due is not null and e.next_service_due <= current_date + 30),
    'fro_unbilled', (select count(*) from public.fro_interventions where tenant_id = t and status = 'termine' and invoice_id is null and coverage is distinct from 'garantie' and (labor_amount > 0 or exists (select 1 from public.fro_parts f where f.intervention_id = fro_interventions.id and f.unit_price > 0))),
    'fro_contracts_expiring', (select count(*) from public.fro_contracts where tenant_id = t and status = 'actif' and end_date <= current_date + 30));

  v_ops := v_ops || jsonb_build_object(
    'crm_overdue', (select count(*) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote') and l.next_action_date < current_date),
    'crm_open_amount', (select coalesce(sum(l.est_amount), 0) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote')),
    'hr_leaves_pending', (select count(*) from public.hr_leaves where tenant_id = t and status = 'demande' and created_at < now() - interval '3 days'),
    'hr_contracts_expiring', (select count(*) from public.hr_employees where tenant_id = t and status = 'actif' and end_date is not null and end_date <= current_date + 30));
  v_ops := v_ops || jsonb_build_object(
    'btp_late', (select count(distinct p.project_id) from public.btp_phases p join public.btp_projects j on j.id = p.project_id where p.tenant_id = t and j.status = 'en_cours' and p.end_date is not null and p.end_date < current_date and p.progress < 100),
    'btp_sit_unbilled', (select count(*) from public.btp_situations where tenant_id = t and status = 'validee'),
    'btp_reserves_open', (select count(*) from public.btp_reserves where tenant_id = t and status = 'ouverte'));


  -- ImmoSuite (indicateurs, hors consolidation comptable)
  if exists (select 1 from public.tenant_modules where tenant_id = t and module_code = 'immo') then
    v_immo := public.immo_kpi_raw(p_from, p_to);
    if not coalesce((v_immo->>'available')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'immo_offline', 'text', 'ImmoSuite non connecté : tables pi_* absentes', 'link', '#/m/immo');
    end if;
  end if;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  if (v_ops->>'sou_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'sou_late', 'text', (v_ops->>'sou_late') || ' commande(s) de fabrication en retard', 'link', '#/m/soudure'); end if;
  if (v_ops->>'fro_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_late', 'text', (v_ops->>'fro_late') || ' intervention(s) froid en retard', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_service', 'text', (v_ops->>'fro_service_due') || ' entretien(s) sous contrat à planifier (30 j)', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'fro_expiring', 'text', (v_ops->>'fro_contracts_expiring') || ' contrat(s) d''entretien expirent sous 30 j', 'link', '#/m/froid'); end if;
  if (v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ws_unbilled', 'text', ((v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int) || ' commande(s)/intervention(s) non facturée(s)', 'link', '#/s/facturation'); end if;
  if (v_ops->>'crm_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'crm_overdue', 'text', (v_ops->>'crm_overdue') || ' relance(s) commerciale(s) en retard', 'link', '#/s/crm'); end if;
  if (v_ops->>'hr_leaves_pending')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'hr_leaves', 'text', (v_ops->>'hr_leaves_pending') || ' demande(s) de congé en attente depuis plus de 3 jours', 'link', '#/s/rh'); end if;
  if (v_ops->>'hr_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'hr_contracts', 'text', (v_ops->>'hr_contracts_expiring') || ' contrat(s) de travail arrivent à échéance (30 j)', 'link', '#/s/rh'); end if;
  if (v_ops->>'btp_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'btp_late', 'text', (v_ops->>'btp_late') || ' chantier(s) avec phase en retard', 'link', '#/m/btp'); end if;
  if (v_ops->>'btp_sit_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'btp_sit_unbilled', 'text', (v_ops->>'btp_sit_unbilled') || ' situation(s) validée(s) non facturée(s)', 'link', '#/m/btp'); end if;
  if (v_ops->>'btp_reserves_open')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'btp_reserves', 'text', (v_ops->>'btp_reserves_open') || ' réserve(s) de réception ouverte(s)', 'link', '#/m/btp'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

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
-- J12 — Traçabilité : anciennes/nouvelles valeurs, motifs, validations branchées.

-- 1) Journal enrichi
alter table public.audit_log add column reason text check (length(reason) <= 500), add column old_values jsonb, add column new_values jsonb;
create index on public.audit_log (tenant_id, entity, entity_id, created_at desc);

create function public.audit_immutable() returns trigger language plpgsql as $$
begin raise exception 'journal d''audit non modifiable'; end $$;
create trigger audit_log_no_update before update on public.audit_log for each row execute function public.audit_immutable();

-- Valeurs longues tronquées ; colonnes techniques ignorées
create function public.audit_clean(j jsonb) returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(key, case when jsonb_typeof(value) = 'string' and length(value #>> '{}') > 300 then to_jsonb(left(value #>> '{}', 300) || '…') else value end), '{}'::jsonb)
  from jsonb_each(j) where key not in ('tenant_id', 'created_at', 'updated_at') $$;

create or replace function public.audit_row() returns trigger language plpgsql security definer set search_path = '' as $$
declare r record; o jsonb; n jsonb; d_old jsonb; d_new jsonb; v_reason text := nullif(left(current_setting('app.reason', true), 500), '');
begin
  r := case when tg_op = 'DELETE' then old else new end;
  if tg_op = 'UPDATE' then
    o := to_jsonb(old); n := to_jsonb(new);
    select jsonb_object_agg(key, o -> key), jsonb_object_agg(key, n -> key) into d_old, d_new from jsonb_each(n) where (o -> key) is distinct from value;
    if d_new is null then return null; end if; -- aucun changement réel
    d_old := public.audit_clean(d_old); d_new := public.audit_clean(d_new);
  elsif tg_op = 'INSERT' then d_new := public.audit_clean(to_jsonb(new));
  else d_old := public.audit_clean(to_jsonb(old)); end if;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, reason, old_values, new_values)
  values (r.tenant_id, auth.uid(), tg_op, nullif(tg_argv[0], ''), tg_table_name, r.id::text, v_reason, d_old, d_new);
  return null;
end $$;

-- 2) Passerelle de validation : une action sensible n'a lieu que si une demande approuvée existe
alter table public.approvals add column consumed_at timestamptz;

create function public.gate_approval(p_kind text, p_module text, p_entity text, p_id text, p_title text, p_amount numeric) returns boolean
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); a public.approvals; v_apr uuid; v_st text;
begin
  if t is null then raise exception 'non autorisé'; end if;
  select * into a from public.approvals where tenant_id = t and kind = p_kind and entity = p_entity and entity_id = p_id and requested_by = auth.uid()
    and status = 'approved' and consumed_at is null and decided_at > now() - interval '7 days' order by decided_at limit 1 for update;
  if found then update public.approvals set consumed_at = now() where id = a.id; return true; end if;
  if exists (select 1 from public.approvals where tenant_id = t and kind = p_kind and entity = p_entity and entity_id = p_id and requested_by = auth.uid() and status = 'pending') then
    raise exception 'validation déjà en attente'; end if;
  v_apr := public.request_approval(p_kind, p_module, p_entity, p_id, p_title, p_amount);
  select status into v_st from public.approvals where id = v_apr;
  if v_st = 'approved' then update public.approvals set consumed_at = now() where id = v_apr; return true; end if;
  return false;
end $$;

-- Empreinte d'une opération sans entité (virement, décaissement) : même saisie = même demande
create function public.op_fingerprint(variadic p text[]) returns text language sql immutable set search_path = '' as $$
  select md5(array_to_string(p, '|')) $$;

-- 3) Avoir : motif obligatoire + validation « annulation_facture »
drop function public.acct_credit_note(uuid);
create function public.acct_credit_note(p_invoice uuid, p_reason text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.acct_invoices; v_id uuid := gen_random_uuid(); v_reason text := trim(coalesce(p_reason, ''));
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if length(v_reason) < 5 then raise exception 'motif obligatoire (5 caractères minimum)'; end if;
  select * into o from public.acct_invoices where id = p_invoice and tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle') for update;
  if not found then raise exception 'avoir impossible sur cette facture'; end if;
  if exists (select 1 from public.acct_invoices where original_id = p_invoice and doc_type = 'avoir' and status <> 'annulee') then raise exception 'un avoir existe déjà sur cette facture'; end if;
  if not public.gate_approval('annulation_facture', null, 'acct_invoices', p_invoice::text, 'Avoir sur ' || o.number || ' : ' || left(v_reason, 120), coalesce(o.total_ttc, 0)) then return null; end if;
  perform set_config('acct.internal', '1', true);
  perform set_config('app.reason', left(v_reason, 500), true);
  insert into public.acct_invoices (id, tenant_id, doc_type, party_id, pole, project_id, invoice_date, original_id, notes)
  values (v_id, t, 'avoir', o.party_id, o.pole, o.project_id, current_date, o.id, 'Avoir sur ' || o.number || ' — ' || left(v_reason, 200));
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, designation, qty, unit_price, vat_rate, account_number from public.acct_invoice_lines where invoice_id = p_invoice;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, reason, new_values)
  values (t, auth.uid(), 'CREDIT_NOTE', 'compta', 'acct_invoices', p_invoice::text, left(v_reason, 500), jsonb_build_object('credit_note', v_id, 'invoice', o.number, 'ttc', o.total_ttc));
  return v_id;
end $$;

-- 4) Contre-passation : motif obligatoire et tracé
create or replace function public.acct_reverse(p_entry uuid, p_date date, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e public.acct_entries; v_lines jsonb; v_reason text := trim(coalesce(p_reason, '')); v_id uuid;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if length(v_reason) < 5 then raise exception 'motif obligatoire (5 caractères minimum)'; end if;
  select * into e from public.acct_entries where id = p_entry and tenant_id = public.auth_tenant();
  if not found then raise exception 'écriture introuvable'; end if;
  if e.source_type is not null then raise exception 'écriture générée par un document : annuler le document (avoir / règlement)'; end if;
  if e.reversal_of is not null then raise exception 'contre-passation non annulable'; end if;
  select jsonb_agg(jsonb_build_object('account', account, 'debit', credit, 'credit', debit, 'party_id', party_id, 'pole', pole, 'project_id', project_id,
    'asset', asset, 'cost_center', cost_center, 'cash_account_id', cash_account_id, 'label', label) order by line_no) into v_lines from public.acct_lines where entry_id = p_entry;
  v_id := public.acct_post(e.tenant_id, e.journal_code, p_date, 'Contre-passation ' || e.number || ' : ' || left(v_reason, 200), e.number, null, null, v_lines, p_entry);
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, reason, old_values, new_values)
  values (e.tenant_id, auth.uid(), 'REVERSE_ENTRY', 'compta', 'acct_entries', p_entry::text, left(v_reason, 500), jsonb_build_object('number', e.number), jsonb_build_object('reversal', v_id));
  return v_id;
end $$;

-- 5) Trésorerie : dépense exceptionnelle et transfert financier validés
create or replace function public.acct_cash_operation(p_kind text, p_cash uuid, p_amount numeric, p_date date, p_label text, p_account text, p_pole text, p_project uuid, p_party uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.acct_cash_accounts; v_lines jsonb; v_label text := trim(coalesce(p_label, ''));
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.acct_cash_accounts where id = p_cash and tenant_id = t and active;
  if not found then raise exception 'compte de trésorerie invalide'; end if;
  if p_kind not in ('encaissement', 'decaissement') or p_amount is null or p_amount <= 0 then raise exception 'opération invalide'; end if;
  if length(v_label) < 3 then raise exception 'libellé / motif obligatoire'; end if;
  if p_kind = 'decaissement' and not public.gate_approval('depense_exceptionnelle', null, 'acct_cash_op',
       public.op_fingerprint(p_cash::text, p_amount::text, p_date::text, v_label, p_account), 'Décaissement ' || c.name || ' : ' || left(v_label, 120), p_amount) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  v_lines := jsonb_build_array(
    jsonb_build_object('account', c.gl_account, case when p_kind = 'encaissement' then 'debit' else 'credit' end, p_amount, 'cash_account_id', c.id),
    jsonb_build_object('account', p_account, case when p_kind = 'encaissement' then 'credit' else 'debit' end, p_amount, 'pole', p_pole, 'project_id', p_project, 'party_id', p_party));
  return public.acct_post(t, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p_date, v_label, null, null, null, v_lines);
end $$;

create or replace function public.acct_cash_transfer(p_from uuid, p_to uuid, p_amount numeric, p_date date, p_label text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); a public.acct_cash_accounts; b public.acct_cash_accounts; v_label text := trim(coalesce(p_label, ''));
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into a from public.acct_cash_accounts where id = p_from and tenant_id = t and active;
  select * into b from public.acct_cash_accounts where id = p_to and tenant_id = t and active;
  if a.id is null or b.id is null or a.id = b.id or p_amount is null or p_amount <= 0 then raise exception 'transfert invalide'; end if;
  if length(v_label) < 3 then raise exception 'motif obligatoire'; end if;
  if not public.gate_approval('transfert_financier', null, 'acct_cash_transfer',
       public.op_fingerprint(p_from::text, p_to::text, p_amount::text, p_date::text, v_label), 'Virement ' || a.name || ' → ' || b.name || ' : ' || left(v_label, 100), p_amount) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  return public.acct_post(t, 'OD', p_date, v_label || ' (' || a.name || ' → ' || b.name || ')', null, null, null, jsonb_build_array(
    jsonb_build_object('account', '585', 'debit', p_amount), jsonb_build_object('account', a.gl_account, 'credit', p_amount, 'cash_account_id', a.id),
    jsonb_build_object('account', b.gl_account, 'debit', p_amount, 'cash_account_id', b.id), jsonb_build_object('account', '585', 'credit', p_amount)));
end $$;

-- Les demandes liées aux opérations de trésorerie sont aussi annulables et consommées une seule fois
-- 6) Consultation de l'historique (administrateurs) : filtres + noms
create function public.audit_search(p_from date default null, p_to date default null, p_entity text default null, p_user uuid default null, p_action text default null,
  p_limit int default 100, p_offset int default 0) returns table (id bigint, created_at timestamptz, user_name text, action text, module_code text, entity text, entity_id text, reason text, old_values jsonb, new_values jsonb, meta jsonb)
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  return query select a.id, a.created_at, p.full_name, a.action, a.module_code, a.entity, a.entity_id, a.reason, a.old_values, a.new_values, a.meta
    from public.audit_log a left join public.profiles p on p.id = a.user_id
    where a.tenant_id = public.auth_tenant() and (p_from is null or a.created_at >= p_from) and (p_to is null or a.created_at < p_to + 1)
      and (p_entity is null or a.entity = p_entity) and (p_user is null or a.user_id = p_user) and (p_action is null or a.action = p_action)
    order by a.created_at desc, a.id desc limit least(greatest(p_limit, 1), 500) offset greatest(p_offset, 0);
end $$;

revoke execute on function public.audit_immutable(), public.audit_clean(jsonb), public.gate_approval(text,text,text,text,text,numeric), public.op_fingerprint(text[]) from public, anon, authenticated;
revoke execute on function public.acct_credit_note(uuid,text), public.audit_search(date,date,text,uuid,text,int,int) from public, anon;
grant execute on function public.acct_credit_note(uuid,text), public.audit_search(date,date,text,uuid,text,int,int) to authenticated;
-- J13 — Couverture d'audit (révélée par le test t17).
-- 1) Les tables BTP utilisaient `btp_audit` (sans avant/après) : on les bascule sur `audit_row` (diff + motif).
-- 2) Tables jusque-là non auditées : phases, grand livre (écritures, journaux, exercices), mouvements de stock.
do $$
declare x record;
begin
  for x in select * from (values
    ('btp_projects','btp'),('btp_phases','btp'),('btp_expenses','btp'),('btp_quotes','btp'),('btp_situations','btp'),('btp_subcontracts','btp'),
    ('btp_sub_payments','btp'),('btp_reserves','btp'),('btp_site_log','btp'),
    ('acct_entries','compta'),('acct_years','compta'),('mat_movements','materiaux')) v(t, m)
  loop
    execute format('drop trigger if exists %I on public.%I', 'audit_' || x.t, x.t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x.t, x.t, x.m);
  end loop;
end $$;
drop function if exists public.btp_audit();
-- J15 : BTP Engineering — lots/ouvrages (DQE), bibliothèque, métrés & quantités réalisées (preuve), documents à révisions
-- immuables, imprévus. Montant = quantité × prix unitaire. Aucun dosage/section imposé : tout est paramétrable et validé par l'humain.

-- ===================== Lots (structure Projet → Phase → Lot → Ouvrage) =====================
create table public.btp_lots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  phase_id uuid references public.btp_phases(id) on delete set null,
  code text not null check (length(code) between 1 and 20),
  name text not null check (length(name) between 2 and 160),
  sort smallint not null default 0,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, code)
);
create index on public.btp_lots (tenant_id, project_id);

-- ===================== Ouvrages (lignes DQE/BPU) =====================
create table public.btp_works (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  lot_id uuid not null,
  code text not null check (length(code) between 1 and 30),
  designation text not null check (length(designation) between 2 and 300),
  unit text not null check (length(unit) between 1 and 12),
  qty numeric(14,3) not null default 0 check (qty >= 0),
  unit_price numeric(15,2) not null default 0 check (unit_price >= 0),          -- prix de vente unitaire (BPU)
  cost_materials numeric(15,2) not null default 0 check (cost_materials >= 0),   -- déboursé sec unitaire
  cost_labor numeric(15,2) not null default 0 check (cost_labor >= 0),
  cost_equipment numeric(15,2) not null default 0 check (cost_equipment >= 0),
  cost_subcontract numeric(15,2) not null default 0 check (cost_subcontract >= 0),
  site_overhead_rate numeric(5,2) not null default 0 check (site_overhead_rate between 0 and 100),   -- frais de chantier
  general_overhead_rate numeric(5,2) not null default 0 check (general_overhead_rate between 0 and 100), -- frais généraux
  amount numeric(15,0) generated always as (round(qty * unit_price, 0)) stored,
  direct_cost numeric(15,2) generated always as (cost_materials + cost_labor + cost_equipment + cost_subcontract) stored,
  sort smallint not null default 0,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (lot_id, tenant_id) references public.btp_lots(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, code)
);
create index on public.btp_works (tenant_id, project_id, lot_id);
create function public.btp_works_chk() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.btp_lots where id = new.lot_id and tenant_id = new.tenant_id and project_id = new.project_id) then
    raise exception 'lot hors chantier'; end if;
  return new;
end $$;
create trigger btp_works_chk before insert or update on public.btp_works for each row execute function public.btp_works_chk();

-- ===================== Bibliothèque d'ouvrages (paramétrable, sans dosage imposé) =====================
create table public.btp_lib_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (length(code) between 1 and 30),
  designation text not null check (length(designation) between 2 and 300),
  unit text not null check (length(unit) between 1 and 12),
  validated boolean not null default false,       -- validation technique avant tout usage en chiffrage
  validated_by uuid, validated_at timestamptz,
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, code)
);
create table public.btp_lib_components (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  item_id uuid not null,
  kind text not null check (kind in ('materiaux','main_oeuvre','materiel','sous_traitance')),
  label text not null check (length(label) between 2 and 160),
  unit text not null check (length(unit) between 1 and 12),
  coef numeric(12,4) not null check (coef >= 0),            -- consommation par unité d'ouvrage (saisie libre)
  unit_cost numeric(15,2) not null default 0 check (unit_cost >= 0),
  foreign key (item_id, tenant_id) references public.btp_lib_items(id, tenant_id) on delete cascade
);
create index on public.btp_lib_components (item_id);

-- ===================== Métrés & quantités réalisées =====================
create table public.btp_measures (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  work_id uuid not null,
  kind text not null default 'prevu' check (kind in ('prevu','realise')),
  revision smallint not null default 0 check (revision >= 0),
  measured_on date not null default current_date,
  label text not null check (length(label) between 2 and 200),
  formula text check (length(formula) <= 200),               -- libellé de la formule (traçabilité)
  n numeric(12,3), l numeric(12,3), w numeric(12,3), h numeric(12,3),
  qty numeric(14,3) generated always as (round(coalesce(n,1) * coalesce(l,1) * coalesce(w,1) * coalesce(h,1), 3)) stored,
  justification text check (length(justification) <= 500),
  proof_path text check (length(proof_path) <= 300 and proof_path !~ '\.\.'),
  validated boolean not null default false, validated_by uuid, validated_at timestamptz,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (work_id, tenant_id) references public.btp_works(id, tenant_id) on delete cascade,
  check (kind = 'prevu' or justification is not null or proof_path is not null)    -- réalisé : toute quantité justifiable
);
create index on public.btp_measures (tenant_id, project_id, work_id, kind);
create function public.btp_measures_chk() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.btp_works where id = new.work_id and tenant_id = new.tenant_id and project_id = new.project_id) then
    raise exception 'ouvrage hors chantier'; end if;
  if tg_op = 'UPDATE' and old.validated and (new.n, new.l, new.w, new.h, new.work_id, new.kind, new.revision) is distinct from (old.n, old.l, old.w, old.h, old.work_id, old.kind, old.revision) then
    raise exception 'métré validé : créer une nouvelle révision'; end if;
  if tg_op = 'INSERT' and (new.validated or new.validated_by is not null) then raise exception 'validation par procédure'; end if;
  return new;
end $$;
create trigger btp_measures_chk before insert or update on public.btp_measures for each row execute function public.btp_measures_chk();

-- ===================== Documents techniques à révisions immuables =====================
create table public.btp_documents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  ref text not null check (length(ref) between 2 and 60),
  title text not null check (length(title) between 2 and 200),
  discipline text not null default 'architecture' check (discipline in ('architecture','structure','electricite','plomberie','cvc','vrd','securite','autre')),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, ref)
);
create table public.btp_doc_revisions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  document_id uuid not null,
  indice text not null check (length(indice) between 1 and 10),
  rev_date date not null default current_date,
  author text check (length(author) <= 120),
  status text not null default 'provisoire' check (status in ('provisoire','soumis','approuve','rejete','remplace')),
  file_path text check (length(file_path) <= 300 and file_path !~ '\.\.'),
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (document_id, tenant_id) references public.btp_documents(id, tenant_id) on delete cascade,
  unique (document_id, indice)
);
create index on public.btp_doc_revisions (document_id, created_at desc);
-- Immuabilité : seul le statut évolue, jamais le contenu ; une révision n'est jamais supprimée individuellement.
create function public.btp_rev_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'provisoire' then raise exception 'nouvelle révision : statut provisoire'; end if;
    update public.btp_doc_revisions set status = 'remplace' where document_id = new.document_id and status in ('provisoire','soumis','approuve') and id <> new.id;
    return new;
  end if;
  if (new.indice, new.rev_date, new.author, new.file_path, new.note, new.document_id) is distinct from (old.indice, old.rev_date, old.author, old.file_path, old.note, old.document_id) then
    raise exception 'révision immuable : créer un nouvel indice'; end if;
  if new.status is distinct from old.status then
    if old.status = 'remplace' then raise exception 'révision remplacée'; end if;
    if new.status in ('approuve','rejete') and (old.status <> 'soumis' or public.auth_rank() < 2) then raise exception 'approbation : révision soumise, responsable requis'; end if;
    if new.status = 'soumis' and old.status <> 'provisoire' then raise exception 'transition invalide'; end if;
    if new.status = 'provisoire' then raise exception 'transition invalide'; end if;
  end if;
  return new;
end $$;
create trigger btp_rev_guard before insert or update on public.btp_doc_revisions for each row execute function public.btp_rev_guard();
create function public.btp_rev_nodelete() returns trigger language plpgsql as $$
begin
  if pg_trigger_depth() = 1 then raise exception 'révision non supprimable'; end if;
  return old;
end $$;
create trigger btp_rev_nodelete before delete on public.btp_doc_revisions for each row execute function public.btp_rev_nodelete();

-- ===================== Imprévus / retards =====================
create table public.btp_incidents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  work_id uuid,
  occurred_on date not null default current_date,
  category text not null default 'autre' check (category in ('meteo','approvisionnement','main_oeuvre','materiel','conception','client','securite','autre')),
  cause text not null check (length(cause) between 3 and 500),
  responsible text check (length(responsible) <= 160),
  cost_impact numeric(15,0) not null default 0 check (cost_impact >= 0),
  delay_days integer not null default 0 check (delay_days between 0 and 3650),
  corrective text check (length(corrective) <= 500),
  status text not null default 'ouvert' check (status in ('ouvert','valide','rejete','clos')),
  decided_by uuid, decided_at timestamptz,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (work_id, tenant_id) references public.btp_works(id, tenant_id) on delete set null (work_id)
);
create index on public.btp_incidents (tenant_id, project_id, status);
create function public.btp_incidents_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' and (new.status <> 'ouvert' or new.decided_by is not null) then raise exception 'décision par procédure'; end if;
  if tg_op = 'UPDATE' and (new.status, new.decided_by, new.decided_at) is distinct from (old.status, old.decided_by, old.decided_at) and coalesce(current_setting('btp.internal', true), '') <> '1' then
    raise exception 'décision par procédure'; end if;
  if tg_op = 'UPDATE' and old.status in ('valide','rejete','clos') and (new.cost_impact, new.delay_days, new.cause) is distinct from (old.cost_impact, old.delay_days, old.cause) then
    raise exception 'imprévu décidé : non modifiable'; end if;
  return new;
end $$;
create trigger btp_incidents_guard before insert or update on public.btp_incidents for each row execute function public.btp_incidents_guard();

-- ===================== Audit =====================
do $$
declare t text;
begin
  foreach t in array array['btp_lots','btp_works','btp_lib_items','btp_lib_components','btp_measures','btp_documents','btp_doc_revisions','btp_incidents'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, 'btp');
  end loop;
end $$;

-- ===================== RLS =====================
do $$
declare t text;
begin
  foreach t in array array['btp_lots','btp_works','btp_lib_items','btp_lib_components','btp_measures','btp_documents','btp_doc_revisions','btp_incidents'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
-- Lecture : chantier dans le périmètre (lots, ouvrages, documents, métrés, imprévus) ; bibliothèque : tout le tenant ayant le module
create policy btp_lots_s on public.btp_lots for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_works_s on public.btp_works for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_measures_s on public.btp_measures for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_documents_s on public.btp_documents for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_incidents_s on public.btp_incidents for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_doc_revisions_s on public.btp_doc_revisions for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp')
  and exists (select 1 from public.btp_documents d where d.id = document_id and public.btp_in_scope(d.project_id)));
create policy btp_lib_items_s on public.btp_lib_items for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.scope_all());
create policy btp_lib_components_s on public.btp_lib_components for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.scope_all());
-- Écriture : chiffrage, structure et bibliothèque = périmètre complet ; terrain (métrés réalisés, imprévus, révisions) = chantier affecté
do $$
declare x record;
begin
  for x in select * from (values
    ('btp_lots','public.scope_all()'),('btp_works','public.scope_all()'),('btp_lib_items','public.scope_all()'),('btp_lib_components','public.scope_all()'),
    ('btp_measures','public.btp_in_scope(project_id)'),('btp_incidents','public.btp_in_scope(project_id)'),('btp_documents','public.btp_in_scope(project_id)'),
    ('btp_doc_revisions','exists (select 1 from public.btp_documents d where d.id = document_id and public.btp_in_scope(d.project_id))')) v(t, c) loop
    execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'') and %s)', x.t||'_i', x.t, x.c);
    execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'') and %s) with check (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'') and %s)', x.t||'_u', x.t, x.c, x.c);
    execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp'',''admin'') and %s)', x.t||'_d', x.t, x.c);
  end loop;
end $$;
-- Intégrité : colonnes sensibles toujours pilotées par procédure
revoke update on public.btp_lib_items, public.btp_measures, public.btp_incidents, public.btp_doc_revisions from authenticated;
grant update (code, designation, unit, note) on public.btp_lib_items to authenticated;
grant update (kind, revision, measured_on, label, formula, n, l, w, h, justification, proof_path, work_id) on public.btp_measures to authenticated;
grant update (work_id, occurred_on, category, cause, responsible, cost_impact, delay_days, corrective) on public.btp_incidents to authenticated;
revoke delete on public.btp_doc_revisions from authenticated;

-- ===================== Procédures =====================
create function public.btp_eng_check(p_project uuid, p_level text default 'write', p_rank int default 1) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('btp', p_level) or public.auth_rank() < p_rank or not public.btp_in_scope(p_project)
     or not exists (select 1 from public.btp_projects where id = p_project and tenant_id = public.auth_tenant()) then raise exception 'droit insuffisant'; end if;
end $$;

-- Validation d'un élément de bibliothèque (responsable technique)
create function public.btp_lib_validate(p_item uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('btp','write') or public.auth_rank() < 2 or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  update public.btp_lib_items set validated = true, validated_by = auth.uid(), validated_at = now() where id = p_item and tenant_id = public.auth_tenant();
  if not found then raise exception 'élément introuvable'; end if;
end $$;

-- Ajoute un ouvrage au DQE depuis la bibliothèque (déboursés recalculés depuis les composants ; prix de vente saisi)
create function public.btp_work_from_library(p_lot uuid, p_item uuid, p_qty numeric, p_unit_price numeric, p_site_rate numeric default 0, p_general_rate numeric default 0)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l record; it record; w uuid; n int;
begin
  select * into l from public.btp_lots where id = p_lot and tenant_id = public.auth_tenant();
  if not found then raise exception 'lot introuvable'; end if;
  perform public.btp_eng_check(l.project_id, 'write', 2);
  if not public.scope_all() then raise exception 'droit insuffisant'; end if;
  select * into it from public.btp_lib_items where id = p_item and tenant_id = public.auth_tenant();
  if not found then raise exception 'élément introuvable'; end if;
  if not it.validated then raise exception 'élément non validé techniquement'; end if;
  select count(*)+1 into n from public.btp_works where project_id = l.project_id;
  insert into public.btp_works(project_id, lot_id, code, designation, unit, qty, unit_price, site_overhead_rate, general_overhead_rate,
      cost_materials, cost_labor, cost_equipment, cost_subcontract, sort)
    select l.project_id, p_lot, l.code || '.' || lpad(n::text, 3, '0'), it.designation, it.unit, p_qty, p_unit_price, p_site_rate, p_general_rate,
      coalesce(sum(coef*unit_cost) filter (where kind='materiaux'),0), coalesce(sum(coef*unit_cost) filter (where kind='main_oeuvre'),0),
      coalesce(sum(coef*unit_cost) filter (where kind='materiel'),0), coalesce(sum(coef*unit_cost) filter (where kind='sous_traitance'),0), n
    from public.btp_lib_components where item_id = p_item and tenant_id = public.auth_tenant() returning id into w;
  return w;
end $$;

-- Validation d'un métré/quantité réalisée (responsable) — le métré validé n'est plus modifiable (nouvelle révision)
create function public.btp_measure_validate(p_measure uuid) returns void language plpgsql security definer set search_path = '' as $$
declare m record;
begin
  select * into m from public.btp_measures where id = p_measure and tenant_id = public.auth_tenant();
  if not found then raise exception 'métré introuvable'; end if;
  perform public.btp_eng_check(m.project_id, 'write', 2);
  perform set_config('btp.internal', '1', true);
  update public.btp_measures set validated = true, validated_by = auth.uid(), validated_at = now() where id = p_measure;
end $$;

-- Nouvelle révision d'un métré (copie, indice +1, l'ancienne reste consultable)
create function public.btp_measure_revise(p_measure uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare m record; nid uuid;
begin
  select * into m from public.btp_measures where id = p_measure and tenant_id = public.auth_tenant();
  if not found then raise exception 'métré introuvable'; end if;
  perform public.btp_eng_check(m.project_id, 'write', 1);
  insert into public.btp_measures(project_id, work_id, kind, revision, measured_on, label, formula, n, l, w, h, justification, proof_path)
    values (m.project_id, m.work_id, m.kind, (select max(revision)+1 from public.btp_measures where work_id = m.work_id and kind = m.kind and label = m.label),
            current_date, m.label, m.formula, m.n, m.l, m.w, m.h, m.justification, m.proof_path) returning id into nid;
  return nid;
end $$;

-- Nouvelle révision d'un document (ancienne marquée « remplacée » par le garde)
create function public.btp_doc_new_revision(p_doc uuid, p_indice text, p_file text default null, p_note text default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare d record; rid uuid;
begin
  select * into d from public.btp_documents where id = p_doc and tenant_id = public.auth_tenant();
  if not found then raise exception 'document introuvable'; end if;
  perform public.btp_eng_check(d.project_id, 'write', 1);
  insert into public.btp_doc_revisions(document_id, indice, file_path, note, author)
    values (p_doc, p_indice, p_file, p_note, (select full_name from public.profiles where id = auth.uid())) returning id into rid;
  return rid;
end $$;
create function public.btp_doc_set_status(p_rev uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare d record;
begin
  select dr.id, dd.project_id into d from public.btp_doc_revisions dr join public.btp_documents dd on dd.id = dr.document_id and dd.tenant_id = dr.tenant_id
    where dr.id = p_rev and dr.tenant_id = public.auth_tenant();
  if not found then raise exception 'révision introuvable'; end if;
  perform public.btp_eng_check(d.project_id, 'write', 1);
  update public.btp_doc_revisions set status = p_status where id = p_rev;
end $$;

-- Décision direction sur un imprévu
create function public.btp_incident_decide(p_incident uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare i record;
begin
  if p_status not in ('valide','rejete','clos') then raise exception 'statut invalide'; end if;
  select * into i from public.btp_incidents where id = p_incident and tenant_id = public.auth_tenant();
  if not found then raise exception 'imprévu introuvable'; end if;
  perform public.btp_eng_check(i.project_id, 'write', 3);
  if p_status = 'clos' and i.status <> 'valide' then raise exception 'clôture : imprévu validé requis'; end if;
  if p_status in ('valide','rejete') and i.status <> 'ouvert' then raise exception 'imprévu déjà décidé'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_incidents set status = p_status, decided_by = auth.uid(), decided_at = now() where id = p_incident;
end $$;

-- ===================== Vues =====================
create view public.btp_work_progress with (security_invoker = true) as
select w.id as work_id, w.tenant_id, w.project_id, w.lot_id, w.code, w.designation, w.unit, w.qty as qty_planned, w.unit_price, w.amount,
       coalesce(sum(m.qty) filter (where m.kind = 'realise' and m.validated), 0) as qty_done,
       case when w.qty > 0 then round(100 * coalesce(sum(m.qty) filter (where m.kind = 'realise' and m.validated), 0) / w.qty, 1) else 0 end as pct_done,
       round(coalesce(sum(m.qty) filter (where m.kind = 'realise' and m.validated), 0) * w.unit_price, 0) as amount_done
from public.btp_works w
left join public.btp_measures m on m.work_id = w.id and m.tenant_id = w.tenant_id
group by w.id;

create view public.btp_dqe_summary with (security_invoker = true) as
select p.id as project_id, p.tenant_id,
       coalesce(sum(w.amount), 0) as dqe_total,
       coalesce(sum(round(w.qty * w.direct_cost * (1 + w.site_overhead_rate/100) * (1 + w.general_overhead_rate/100), 0)), 0) as cost_total,
       coalesce(sum(w.amount), 0) - coalesce(sum(round(w.qty * w.direct_cost * (1 + w.site_overhead_rate/100) * (1 + w.general_overhead_rate/100), 0)), 0) as margin,
       count(w.id) as works
from public.btp_projects p left join public.btp_works w on w.project_id = p.id and w.tenant_id = p.tenant_id
group by p.id;
grant select on public.btp_work_progress, public.btp_dqe_summary to authenticated;
revoke all on public.btp_work_progress, public.btp_dqe_summary from anon;

-- ===================== Durcissement =====================
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke execute on function public.btp_works_chk(), public.btp_measures_chk(), public.btp_rev_guard(), public.btp_rev_nodelete(), public.btp_incidents_guard(),
  public.btp_eng_check(uuid,text,int) from public, anon, authenticated;
revoke execute on function public.btp_lib_validate(uuid), public.btp_work_from_library(uuid,uuid,numeric,numeric,numeric,numeric), public.btp_measure_validate(uuid),
  public.btp_measure_revise(uuid), public.btp_doc_new_revision(uuid,text,text,text), public.btp_doc_set_status(uuid,text), public.btp_incident_decide(uuid,text) from public, anon;
grant execute on function public.btp_lib_validate(uuid), public.btp_work_from_library(uuid,uuid,numeric,numeric,numeric,numeric), public.btp_measure_validate(uuid),
  public.btp_measure_revise(uuid), public.btp_doc_new_revision(uuid,text,text,text), public.btp_doc_set_status(uuid,text), public.btp_incident_decide(uuid,text) to authenticated;
-- J16 : finance par pôle — caisse, validation, comptabilité propres à chaque application métier.
-- Même moteur que le hub (acct_*, approvals, gate_approval) : aucune duplication, seulement un périmètre « pôle ».

alter table public.acct_cash_accounts add column pole text references public.modules(code);
create index on public.acct_cash_accounts (tenant_id, pole);

-- Le contrôle d'équilibre doit voir toutes les lignes de la pièce, même pour un caissier sans droit de lecture du grand livre
create or replace function public.acct_check_balance() returns trigger language plpgsql security definer set search_path = '' as $$
declare d numeric; c numeric;
begin
  select sum(debit), sum(credit) into d, c from public.acct_lines where entry_id = new.entry_id and tenant_id = new.tenant_id;
  if d is distinct from c or d is null then raise exception 'écriture déséquilibrée'; end if;
  return null;
end $$;
revoke execute on function public.acct_check_balance() from public, anon, authenticated;

-- Contrôle commun : module du pôle + niveau + rang
create function public.pole_check(p_pole text, p_level text default 'read', p_rank int default 1) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_pole is null or not public.has_module(p_pole, p_level) or public.role_rank(public.auth_role()) < p_rank then raise exception 'droit insuffisant'; end if;
end $$;

-- Création d'une caisse / banque / mobile money rattachée au pôle (administrateur)
create function public.pole_cash_create(p_pole text, p_name text, p_kind text default 'caisse') returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_gl text := case p_kind when 'caisse' then '571' when 'banque' then '521' when 'mobile_money' then '54' end;
begin
  perform public.pole_check(p_pole, 'write', 3);
  if v_gl is null then raise exception 'type invalide'; end if;
  insert into public.acct_cash_accounts(tenant_id, name, kind, gl_account, pole) values (public.auth_tenant(), trim(p_name), p_kind, v_gl, p_pole) returning id into v_id;
  return v_id;
end $$;

-- Seuil de validation des sorties de caisse du pôle (administrateur) : au-delà, un responsable doit valider
create function public.pole_set_threshold(p_pole text, p_threshold numeric, p_role text default 'manager') returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'write', 3);
  if p_threshold is null or p_threshold < 0 or p_role not in ('manager','admin','owner') then raise exception 'paramètres invalides'; end if;
  insert into public.approval_rules(tenant_id, kind, module_code, threshold, approver_role) values (public.auth_tenant(), 'depense_exceptionnelle', p_pole, p_threshold, p_role)
  on conflict (tenant_id, kind, module_code, threshold) do update set approver_role = excluded.approver_role, enabled = true;
end $$;

-- Caisses du pôle avec solde (lecture : tout utilisateur du module)
create function public.pole_caisses(p_pole text) returns table (id uuid, name text, kind text, gl_account text, balance numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole);
  return query select c.id, c.name, c.kind, c.gl_account, coalesce(sum(l.debit - l.credit), 0)
    from public.acct_cash_accounts c left join public.acct_lines l on l.cash_account_id = c.id and l.tenant_id = c.tenant_id
    where c.tenant_id = public.auth_tenant() and c.pole = p_pole and c.active group by c.id order by c.name;
end $$;

-- Opération de caisse du pôle : encaissement direct ; décaissement soumis à validation au-delà du seuil du pôle
create function public.pole_cash_operation(p_cash uuid, p_kind text, p_amount numeric, p_date date, p_label text, p_account text, p_project uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.acct_cash_accounts; v_label text := trim(coalesce(p_label, '')); v_lines jsonb;
begin
  select * into c from public.acct_cash_accounts where id = p_cash and tenant_id = t and active and pole is not null;
  if not found then raise exception 'caisse introuvable'; end if;
  perform public.pole_check(c.pole, 'write', 1);
  if p_kind not in ('encaissement','decaissement') or p_amount is null or p_amount <= 0 or p_amount <> trunc(p_amount) then raise exception 'opération invalide'; end if;
  if length(v_label) < 3 then raise exception 'libellé / motif obligatoire'; end if;
  if p_account is null or left(p_account, 2) in ('57','52','54','58') then raise exception 'compte de contrepartie invalide'; end if;
  if p_project is not null and c.pole <> 'btp' then raise exception 'chantier réservé au pôle BTP'; end if;
  if p_project is not null and not exists (select 1 from public.btp_projects where id = p_project and tenant_id = t) then raise exception 'chantier invalide'; end if;
  if p_kind = 'decaissement' and not public.gate_approval('depense_exceptionnelle', c.pole, 'pole_cash_op',
       public.op_fingerprint(p_cash::text, p_amount::text, p_date::text, v_label, p_account), 'Sortie de caisse ' || c.name || ' : ' || left(v_label, 120), p_amount) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  v_lines := jsonb_build_array(
    jsonb_build_object('account', c.gl_account, case when p_kind = 'encaissement' then 'debit' else 'credit' end, p_amount, 'cash_account_id', c.id, 'pole', c.pole),
    jsonb_build_object('account', p_account, case when p_kind = 'encaissement' then 'credit' else 'debit' end, p_amount, 'pole', c.pole, 'project_id', p_project));
  return public.acct_post(t, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p_date, v_label, null, 'pole_cash', null, v_lines);
end $$;

-- Mouvements des caisses du pôle
create function public.pole_cash_moves(p_pole text, p_from date, p_to date, p_limit int default 300)
returns table (entry_id uuid, number text, entry_date date, label text, cash text, debit numeric, credit numeric, project_id uuid)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole);
  return query select e.id, e.number, e.entry_date, e.label, c.name, l.debit, l.credit,
    (select o.project_id from public.acct_lines o where o.entry_id = e.id and o.tenant_id = e.tenant_id and o.cash_account_id is null and o.project_id is not null limit 1)
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id join public.acct_cash_accounts c on c.id = l.cash_account_id
    where l.tenant_id = public.auth_tenant() and c.pole = p_pole and e.entry_date between p_from and p_to order by e.entry_date desc, e.number desc limit least(p_limit, 1000);
end $$;

-- Validations du pôle : un responsable voit tout ; les autres leurs propres demandes
create function public.pole_approvals(p_pole text, p_status text default 'pending') returns table (id uuid, kind text, title text, amount numeric, status text, required_role text, requested_by uuid, created_at timestamptz, decision_note text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole);
  return query select a.id, a.kind, a.title, a.amount, a.status, a.required_role, a.requested_by, a.created_at, a.decision_note from public.approvals a
    where a.tenant_id = public.auth_tenant() and a.module_code = p_pole and (p_status = 'tous' or a.status = p_status)
      and (public.role_rank(public.auth_role()) >= 2 or a.requested_by = auth.uid()) order by a.created_at desc limit 300;
end $$;

-- Grand livre du pôle (responsable) : lignes imputées au pôle ou passant par ses caisses
create function public.pole_ledger(p_pole text, p_from date, p_to date, p_limit int default 500)
returns table (entry_id uuid, number text, journal_code text, entry_date date, label text, account text, debit numeric, credit numeric, project_id uuid)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query select e.id, e.number, e.journal_code, e.entry_date, e.label, l.account, l.debit, l.credit, l.project_id
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and e.entry_date between p_from and p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole))
    order by e.entry_date desc, e.number desc, l.line_no limit least(p_limit, 2000);
end $$;

-- Résultat du pôle (produits − charges) et balance par compte
create function public.pole_result(p_pole text, p_from date, p_to date) returns table (produits numeric, charges numeric, resultat numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query select coalesce(sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end), 0), coalesce(sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end), 0),
    coalesce(sum(case when left(l.account,1) = '7' then l.credit - l.debit when left(l.account,1) = '6' then l.credit - l.debit else 0 end), 0)
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and l.pole = p_pole and e.entry_date between p_from and p_to;
end $$;
create function public.pole_balance(p_pole text, p_from date, p_to date) returns table (account text, label text, debit numeric, credit numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query select l.account, a.label, sum(l.debit), sum(l.credit)
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id join public.acct_accounts a on a.tenant_id = l.tenant_id and a.number = l.account
    where l.tenant_id = public.auth_tenant() and e.entry_date between p_from and p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole))
    group by l.account, a.label order by l.account;
end $$;

revoke execute on function public.pole_check(text,text,int) from public, anon, authenticated;
revoke execute on function public.pole_cash_create(text,text,text), public.pole_set_threshold(text,numeric,text), public.pole_caisses(text), public.pole_cash_operation(uuid,text,numeric,date,text,text,uuid),
  public.pole_cash_moves(text,date,date,int), public.pole_approvals(text,text), public.pole_ledger(text,date,date,int), public.pole_result(text,date,date), public.pole_balance(text,date,date) from public, anon;
grant execute on function public.pole_cash_create(text,text,text), public.pole_set_threshold(text,numeric,text), public.pole_caisses(text), public.pole_cash_operation(uuid,text,numeric,date,text,text,uuid),
  public.pole_cash_moves(text,date,date,int), public.pole_approvals(text,text), public.pole_ledger(text,date,date,int), public.pole_result(text,date,date), public.pole_balance(text,date,date) to authenticated;
-- J18 : états comptables du pôle (balance avec reports, grand livre par compte avec solde progressif).
-- Même périmètre que pole_ledger : lignes imputées au pôle ou passant par ses caisses. Lecture réservée aux responsables.

create function public.pole_trial_balance(p_pole text, p_from date, p_to date)
returns table (account text, label text, open_net numeric, debit numeric, credit numeric, close_net numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query
  with s as (
    select l.account, e.entry_date, l.debit, l.credit from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and e.entry_date <= p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole)))
  select s.account, a.label,
         coalesce(sum(s.debit - s.credit) filter (where s.entry_date < p_from), 0),
         coalesce(sum(s.debit) filter (where s.entry_date >= p_from), 0), coalesce(sum(s.credit) filter (where s.entry_date >= p_from), 0),
         coalesce(sum(s.debit - s.credit), 0)
  from s join public.acct_accounts a on a.tenant_id = public.auth_tenant() and a.number = s.account
  group by s.account, a.label order by s.account;
end $$;

create function public.pole_account_ledger(p_pole text, p_account text, p_from date, p_to date)
returns table (seq int, entry_date date, number text, journal_code text, label text, debit numeric, credit numeric, balance numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query
  with s as (
    select e.entry_date ed, e.number n, e.journal_code j, e.label lb, l.line_no ln, l.debit d, l.credit c from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and l.account = p_account and e.entry_date <= p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts cc where cc.id = l.cash_account_id and cc.pole = p_pole))),
  op as (select coalesce(sum(d - c), 0) b from s where ed < p_from),
  mv as (select ed, n, j, lb, d, c, row_number() over (order by ed, n, ln) rn from s where ed >= p_from)
  select 0, p_from, '—'::text, '—'::text, 'Report à nouveau'::text, greatest(op.b, 0), greatest(-op.b, 0), op.b from op
  union all
  select mv.rn::int, mv.ed, mv.n, mv.j, mv.lb, mv.d, mv.c, (select b from op) + sum(mv.d - mv.c) over (order by mv.rn) from mv
  order by 1;
end $$;

revoke execute on function public.pole_trial_balance(text,date,date), public.pole_account_ledger(text,text,date,date) from public, anon;
grant execute on function public.pole_trial_balance(text,date,date), public.pole_account_ledger(text,text,date,date) to authenticated;
-- J21 : opérations diverses (OD) saisies par le pôle + export des écritures du pôle au format FEC.
-- OD : responsable ou plus, journal OD, équilibre vérifié, imputation forcée au pôle, comptes de trésorerie interdits
-- (les mouvements de caisse passent par pole_cash_operation), validation selon le montant (règle depense_exceptionnelle).

create function public.pole_od_post(p_pole text, p_date date, p_label text, p_ref text, p_lines jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_label text := trim(coalesce(p_label, '')); l jsonb; v_lines jsonb := '[]'::jsonb; v_acc text; v_deb numeric; v_cre numeric; d numeric := 0; c numeric := 0;
begin
  perform public.pole_check(p_pole, 'write', 2);
  if p_date is null or length(v_label) < 3 then raise exception 'date et libellé obligatoires'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 or jsonb_array_length(p_lines) > 60 then raise exception 'écriture incomplète (2 à 60 lignes)'; end if;
  for l in select * from jsonb_array_elements(p_lines) loop
    v_acc := l->>'account'; v_deb := coalesce((l->>'debit')::numeric, 0); v_cre := coalesce((l->>'credit')::numeric, 0);
    if v_acc is null or v_acc !~ '^[0-9]{2,8}$' then raise exception 'compte invalide'; end if;
    if left(v_acc, 2) in ('52','53','54','57','58') then raise exception 'compte de trésorerie % interdit en OD : utiliser la caisse du pôle', v_acc; end if;
    if v_deb < 0 or v_cre < 0 or (v_deb > 0) = (v_cre > 0) or v_deb <> trunc(v_deb) or v_cre <> trunc(v_cre) then raise exception 'ligne invalide : un montant entier, au débit ou au crédit'; end if;
    d := d + v_deb; c := c + v_cre;
    v_lines := v_lines || jsonb_build_object('account', v_acc, 'debit', v_deb, 'credit', v_cre, 'party_id', nullif(l->>'party_id', ''), 'pole', p_pole,
                 'project_id', case when p_pole = 'btp' then nullif(l->>'project_id', '') end, 'label', left(coalesce(nullif(trim(l->>'label'), ''), v_label), 200));
  end loop;
  if d <> c or d = 0 then raise exception 'écriture déséquilibrée (débit % / crédit %)', d, c; end if;
  if not public.gate_approval('depense_exceptionnelle', p_pole, 'pole_od', public.op_fingerprint(p_pole, p_date::text, v_label, coalesce(p_ref, ''), p_lines::text),
       'OD ' || p_pole || ' : ' || left(v_label, 120), d) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  return public.acct_post(t, 'OD', p_date, v_label, nullif(trim(p_ref), ''), 'pole_od', null, v_lines);
end $$;

-- Écritures du pôle au format FEC (direction : rang 3). Extrait du pôle, pas le FEC légal de la société.
create function public.pole_fec(p_pole text, p_from date, p_to date, p_limit int default 20000)
returns table ("JournalCode" text, "JournalLib" text, "EcritureNum" text, "EcritureDate" text, "CompteNum" text, "CompteLib" text, "CompAuxNum" text, "CompAuxLib" text,
  "PieceRef" text, "PieceDate" text, "EcritureLib" text, "Debit" numeric, "Credit" numeric, "EcritureLet" text, "DateLet" text, "ValidDate" text, "Montantdevise" text, "Idevise" text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 3);
  return query
  select e.journal_code, j.label, e.number, to_char(e.entry_date, 'YYYYMMDD'), l.account, a.label, p.id::text, p.name,
         coalesce(e.ref, e.number), to_char(e.entry_date, 'YYYYMMDD'), coalesce(l.label, e.label), l.debit, l.credit,
         null::text, case when l.reconciled_at is not null then to_char(l.reconciled_at, 'YYYYMMDD') end, to_char(e.created_at, 'YYYYMMDD'), null::text, 'XOF'
  from public.acct_lines l
  join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
  join public.acct_journals j on j.tenant_id = e.tenant_id and j.code = e.journal_code
  join public.acct_accounts a on a.tenant_id = l.tenant_id and a.number = l.account
  left join public.parties p on p.id = l.party_id
  where l.tenant_id = public.auth_tenant() and e.entry_date between p_from and p_to
    and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole))
  order by e.entry_date, e.number, l.line_no limit least(greatest(p_limit, 1), 50000);
end $$;

revoke execute on function public.pole_od_post(text,date,text,text,jsonb), public.pole_fec(text,date,date,int) from public, anon;
grant execute on function public.pole_od_post(text,date,text,text,jsonb), public.pole_fec(text,date,date,int) to authenticated;
-- J22 : bibliothèque d'ouvrages — un élément validé techniquement est figé (traçabilité des prix) ; on le duplique pour le faire évoluer.

create function public.btp_lib_lock() returns trigger language plpgsql set search_path = '' as $$
begin
  if pg_trigger_depth() > 1 then return coalesce(new, old); end if;   -- suppression en cascade de l'élément : autorisée
  if tg_table_name = 'btp_lib_items' then
    if old.validated and new.validated and (new.code, new.designation, new.unit, new.note) is distinct from (old.code, old.designation, old.unit, old.note) then
      raise exception 'élément validé : dupliquer pour le modifier'; end if;
    return new;
  end if;
  if exists (select 1 from public.btp_lib_items i where i.validated and i.tenant_id = coalesce(new.tenant_id, old.tenant_id) and i.id = coalesce(new.item_id, old.item_id))
     or (tg_op = 'UPDATE' and exists (select 1 from public.btp_lib_items i where i.validated and i.tenant_id = old.tenant_id and i.id = old.item_id)) then
    raise exception 'élément validé : dupliquer pour le modifier'; end if;
  return coalesce(new, old);
end $$;
create trigger btp_lib_items_lock before update on public.btp_lib_items for each row execute function public.btp_lib_lock();
create trigger btp_lib_components_lock before insert or update or delete on public.btp_lib_components for each row execute function public.btp_lib_lock();

create function public.btp_lib_duplicate(p_item uuid, p_code text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); it public.btp_lib_items; v_id uuid; v_code text := upper(trim(coalesce(p_code, '')));
begin
  if auth.uid() is null or not public.has_module('btp', 'write') or public.auth_rank() < 2 or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if v_code !~ '^[A-Z0-9._-]{1,30}$' then raise exception 'code invalide'; end if;
  select * into it from public.btp_lib_items where id = p_item and tenant_id = t;
  if not found then raise exception 'élément introuvable'; end if;
  insert into public.btp_lib_items (tenant_id, code, designation, unit, note) values (t, v_code, it.designation, it.unit, 'Copie de ' || it.code) returning id into v_id;
  insert into public.btp_lib_components (tenant_id, item_id, kind, label, unit, coef, unit_cost) select t, v_id, kind, label, unit, coef, unit_cost from public.btp_lib_components where item_id = p_item and tenant_id = t;
  return v_id;
end $$;
revoke execute on function public.btp_lib_duplicate(uuid, text) from public, anon;
grant execute on function public.btp_lib_duplicate(uuid, text) to authenticated;
-- J24 BTP : avenants, ordres de service, DPGF
-- Avenant approuvé = marché et délai révisés par procédure (jamais en écriture directe). OS numérotés, non modifiables.

create table public.btp_amendments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  number integer not null default 0,
  title text not null check (length(title) between 3 and 200),
  reason text check (length(reason) <= 1000),
  amount_delta numeric(15,0) not null default 0,           -- signé : plus-value / moins-value (HT)
  days_delta integer not null default 0 check (days_delta between -3650 and 3650),
  status text not null default 'brouillon' check (status in ('brouillon','soumis','approuve','refuse')),
  submitted_at timestamptz, decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, number)
);
create index on public.btp_amendments (tenant_id, project_id, status);

create table public.btp_service_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  number integer not null default 0,
  kind text not null check (kind in ('demarrage','arret','reprise','modification','autre')),
  issued_on date not null default current_date,
  effective_on date not null default current_date,
  description text not null check (length(description) between 3 and 1000),
  amendment_id uuid,
  notified_on date,                                         -- accusé de réception par l'entreprise / le client
  issued_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (amendment_id, tenant_id) references public.btp_amendments(id, tenant_id) on delete set null (amendment_id),
  unique (id, tenant_id), unique (project_id, number),
  check (notified_on is null or notified_on >= issued_on)
);
create index on public.btp_service_orders (tenant_id, project_id);

-- Garde avenants : numérotation, statut par procédure, brouillon seul modifiable
create function public.btp_amend_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'brouillon' or new.decided_by is not null then raise exception 'décision par procédure'; end if;
    select coalesce(max(number), 0) + 1 into new.number from public.btp_amendments where project_id = new.project_id;
  else
    if (new.status, new.decided_by, new.decided_at, new.submitted_at, new.number) is distinct from (old.status, old.decided_by, old.decided_at, old.submitted_at, old.number)
       and coalesce(current_setting('btp.internal', true), '') <> '1' then raise exception 'décision par procédure'; end if;
    if old.status <> 'brouillon' and (new.title, new.reason, new.amount_delta, new.days_delta) is distinct from (old.title, old.reason, old.amount_delta, old.days_delta) then
      raise exception 'avenant soumis : non modifiable'; end if;
  end if;
  return new;
end $$;
create trigger btp_amend_guard before insert or update on public.btp_amendments for each row execute function public.btp_amend_guard();
create function public.btp_amend_nodelete() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status <> 'brouillon' and pg_trigger_depth() = 1 then raise exception 'avenant soumis : non supprimable'; end if;
  return old;
end $$;
create trigger btp_amend_nodelete before delete on public.btp_amendments for each row execute function public.btp_amend_nodelete();

-- Garde OS : numérotation, aucune modification sauf accusé de réception, jamais supprimé
create function public.btp_os_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.notified_on is not null then raise exception 'accusé par procédure'; end if;
    select coalesce(max(number), 0) + 1 into new.number from public.btp_service_orders where project_id = new.project_id;
  elsif tg_op = 'UPDATE' then
    if (new.kind, new.issued_on, new.effective_on, new.description, new.amendment_id, new.number, new.project_id) is distinct from
       (old.kind, old.issued_on, old.effective_on, old.description, old.amendment_id, old.number, old.project_id) then raise exception 'ordre de service non modifiable'; end if;
    if new.notified_on is distinct from old.notified_on and coalesce(current_setting('btp.internal', true), '') <> '1' then raise exception 'accusé par procédure'; end if;
  else
    if pg_trigger_depth() = 1 then raise exception 'ordre de service non supprimable'; end if;
    return old;
  end if;
  return new;
end $$;
create trigger btp_os_guard before insert or update or delete on public.btp_service_orders for each row execute function public.btp_os_guard();

-- Audit + RLS
create trigger audit_btp_amendments after insert or update or delete on public.btp_amendments for each row execute function public.audit_row('btp');
create trigger audit_btp_service_orders after insert or update or delete on public.btp_service_orders for each row execute function public.audit_row('btp');
alter table public.btp_amendments enable row level security;
alter table public.btp_service_orders enable row level security;
revoke all on public.btp_amendments, public.btp_service_orders from anon;
create policy btp_amendments_s on public.btp_amendments for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_service_orders_s on public.btp_service_orders for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
-- Écriture directe : brouillon d'avenant uniquement (chiffrage = périmètre complet). OS : uniquement via procédure.
create policy btp_amendments_i on public.btp_amendments for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all());
create policy btp_amendments_u on public.btp_amendments for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all() and status = 'brouillon')
  with check (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all());
create policy btp_amendments_d on public.btp_amendments for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all() and status = 'brouillon');
revoke insert, update, delete on public.btp_service_orders from authenticated;
revoke update on public.btp_amendments from authenticated;
grant update (title, reason, amount_delta, days_delta) on public.btp_amendments to authenticated;

-- Soumission d'un avenant (chiffrage)
create function public.btp_amend_submit(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare a record;
begin
  select * into a from public.btp_amendments where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'avenant introuvable'; end if;
  perform public.btp_eng_check(a.project_id, 'write', 2);
  if not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if a.status <> 'brouillon' then raise exception 'avenant déjà soumis'; end if;
  if a.amount_delta = 0 and a.days_delta = 0 then raise exception 'avenant sans incidence (montant ou délai)'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_amendments set status = 'soumis', submitted_at = now() where id = p_id;
end $$;

-- Décision direction : approuvé => marché et délai révisés. Plus-value : validation selon le seuil (depense_exceptionnelle).
-- Retour : 'approuve' | 'refuse' | 'en_attente' (validation requise)
create function public.btp_amend_decide(p_id uuid, p_approve boolean, p_note text default null) returns text language plpgsql security definer set search_path = '' as $$
declare a record; pr record;
begin
  select * into a from public.btp_amendments where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'avenant introuvable'; end if;
  perform public.btp_eng_check(a.project_id, 'write', 3);
  if a.status <> 'soumis' then raise exception 'avenant non soumis ou déjà décidé'; end if;
  perform set_config('btp.internal', '1', true);
  if not p_approve then
    if length(trim(coalesce(p_note, ''))) < 3 then raise exception 'motif de refus obligatoire'; end if;
    update public.btp_amendments set status = 'refuse', decided_by = auth.uid(), decided_at = now(), decision_note = left(trim(p_note), 500) where id = p_id;
    return 'refuse';
  end if;
  select * into pr from public.btp_projects where id = a.project_id and tenant_id = a.tenant_id for update;
  if pr.contract_amount + a.amount_delta < 0 then raise exception 'moins-value supérieure au marché'; end if;
  if a.amount_delta > 0 and not public.gate_approval('depense_exceptionnelle', 'btp', 'btp_amendments', p_id::text, 'Avenant n°' || a.number || ' : ' || left(a.title, 120), a.amount_delta) then
    return 'en_attente'; end if;
  update public.btp_projects set contract_amount = contract_amount + a.amount_delta,
    end_date = case when end_date is null then null else end_date + a.days_delta end where id = a.project_id;
  update public.btp_amendments set status = 'approuve', decided_by = auth.uid(), decided_at = now(), decision_note = left(trim(coalesce(p_note, '')), 500) where id = p_id;
  return 'approuve';
end $$;

-- Émission d'un ordre de service (numéroté). Démarrage/arrêt/reprise pilotent le statut du chantier.
create function public.btp_os_issue(p_project uuid, p_kind text, p_effective date, p_description text, p_amendment uuid default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid; pr record;
begin
  perform public.btp_eng_check(p_project, 'write', 2);
  if not public.scope_all() then raise exception 'droit insuffisant'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = public.auth_tenant();
  if p_amendment is not null and not exists (select 1 from public.btp_amendments where id = p_amendment and project_id = p_project and tenant_id = public.auth_tenant() and status = 'approuve') then
    raise exception 'avenant approuvé requis pour un OS de modification'; end if;
  if p_kind = 'modification' and p_amendment is null then raise exception 'OS de modification : avenant approuvé requis'; end if;
  if p_kind = 'demarrage' and exists (select 1 from public.btp_service_orders where project_id = p_project and kind = 'demarrage') then raise exception 'OS de démarrage déjà émis'; end if;
  if p_kind = 'reprise' and pr.status <> 'suspendu' then raise exception 'reprise : chantier non suspendu'; end if;
  if p_kind = 'arret' and pr.status <> 'en_cours' then raise exception 'arrêt : chantier non en cours'; end if;
  insert into public.btp_service_orders(project_id, kind, effective_on, description, amendment_id) values (p_project, p_kind, coalesce(p_effective, current_date), trim(p_description), p_amendment) returning id into v;
  perform set_config('btp.internal', '1', true);
  if p_kind in ('demarrage','reprise') then update public.btp_projects set status = 'en_cours', start_date = coalesce(start_date, coalesce(p_effective, current_date)) where id = p_project;
  elsif p_kind = 'arret' then update public.btp_projects set status = 'suspendu' where id = p_project; end if;
  return v;
end $$;

-- Accusé de réception d'un OS
create function public.btp_os_notify(p_id uuid, p_on date default current_date) returns void language plpgsql security definer set search_path = '' as $$
declare o record;
begin
  select * into o from public.btp_service_orders where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'OS introuvable'; end if;
  perform public.btp_eng_check(o.project_id, 'write', 1);
  if o.notified_on is not null then raise exception 'accusé déjà enregistré'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_service_orders set notified_on = coalesce(p_on, current_date) where id = p_id;
end $$;

-- DPGF : décomposition du prix global et forfaitaire (ouvrages par lot)
create view public.btp_dpgf with (security_invoker = true) as
select w.tenant_id, w.project_id, l.code as lot_code, l.name as lot_name, w.code, w.designation, w.unit, w.qty, w.unit_price, w.amount, l.sort as lot_sort, w.sort
from public.btp_works w join public.btp_lots l on l.id = w.lot_id and l.tenant_id = w.tenant_id;

revoke execute on function public.btp_amend_submit(uuid), public.btp_amend_decide(uuid,boolean,text), public.btp_os_issue(uuid,text,date,text,uuid), public.btp_os_notify(uuid,date) from public, anon;
grant execute on function public.btp_amend_submit(uuid), public.btp_amend_decide(uuid,boolean,text), public.btp_os_issue(uuid,text,date,text,uuid), public.btp_os_notify(uuid,date) to authenticated;
grant select on public.btp_dpgf to authenticated;
revoke all on public.btp_dpgf from anon;
revoke truncate, references, trigger on public.btp_amendments, public.btp_service_orders, public.btp_dpgf from anon, authenticated;
-- J25 ODEF TRANSLOG : commandes de transport (demande → devis → commande → planification des voyages)

create table public.trp_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text,
  channel text not null default 'commercial' check (channel in ('commercial','portail','telephone','whatsapp','pole','import')),
  customer_id uuid references public.parties(id), project_id uuid,
  shipper text not null check (length(shipper) between 2 and 200), shipper_contact text check (length(shipper_contact) <= 120),
  consignee text not null check (length(consignee) between 2 and 200), consignee_contact text check (length(consignee_contact) <= 120),
  cargo text not null check (length(cargo) between 2 and 200),
  qty numeric(12,3) check (qty >= 0), unit text check (length(unit) <= 12),
  weight_kg numeric(12,1) check (weight_kg >= 0), volume_m3 numeric(10,2) check (volume_m3 >= 0),
  packaging text check (packaging in ('palette','sac','vrac','colis','autre')),
  vehicle_kind text check (length(vehicle_kind) <= 40),
  requested_date date, urgency text not null default 'normale' check (urgency in ('normale','urgente','critique')),
  instructions text check (length(instructions) <= 1000),
  distance_km numeric(8,1) check (distance_km >= 0),
  cost_fuel numeric(15,0) not null default 0 check (cost_fuel >= 0), cost_toll numeric(15,0) not null default 0 check (cost_toll >= 0),
  cost_handling numeric(15,0) not null default 0 check (cost_handling >= 0), cost_other numeric(15,0) not null default 0 check (cost_other >= 0),
  cost_return numeric(15,0) not null default 0 check (cost_return >= 0),   -- retour à vide
  margin_pct numeric(5,2) not null default 0 check (margin_pct between 0 and 200),
  price numeric(15,0) not null default 0 check (price >= 0),
  status text not null default 'demande' check (status in ('demande','devis','confirme','planifie','execute','refuse','annule')),
  decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id),
  check (customer_id is not null or project_id is not null)
);
create index on public.trp_orders (tenant_id, status, created_at desc);

create table public.trp_order_stops (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  order_id uuid not null,
  seq smallint not null default 1 check (seq between 1 and 50),
  kind text not null check (kind in ('chargement','livraison')),
  place text not null check (length(place) between 2 and 200), contact text check (length(contact) <= 120),
  planned_on date,
  foreign key (order_id, tenant_id) references public.trp_orders(id, tenant_id) on delete cascade,
  unique (order_id, seq)
);

alter table public.trp_trips add column order_id uuid;
alter table public.trp_trips add foreign key (order_id, tenant_id) references public.trp_orders(id, tenant_id);
create index on public.trp_trips (order_id) where order_id is not null;

-- Numérotation + garde (statut et chiffrage par procédure ; édition libre seulement avant confirmation)
create function public.trp_orders_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare yy text := to_char(now(), 'YY');
begin
  if new.project_id is not null and not exists (select 1 from public.btp_projects where id = new.project_id and tenant_id = new.tenant_id) then raise exception 'chantier invalide'; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'demande' or new.price <> 0 or new.decided_by is not null or new.cost_fuel + new.cost_toll + new.cost_handling + new.cost_other + new.cost_return <> 0 then raise exception 'chiffrage et statut par procédure'; end if;
    new.number := 'CDT-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'CDT-' || yy)::text, 4, '0');
  else
    new.number := old.number;
    if coalesce(current_setting('trp.internal', true), '') <> '1' and
       (new.status, new.price, new.cost_fuel, new.cost_toll, new.cost_handling, new.cost_other, new.cost_return, new.margin_pct, new.decided_by, new.decided_at) is distinct from
       (old.status, old.price, old.cost_fuel, old.cost_toll, old.cost_handling, old.cost_other, old.cost_return, old.margin_pct, old.decided_by, old.decided_at) then raise exception 'chiffrage et statut par procédure'; end if;
    if old.status not in ('demande','devis') and coalesce(current_setting('trp.internal', true), '') <> '1' then raise exception 'commande confirmée : non modifiable'; end if;
  end if;
  return new;
end $$;
create trigger trp_orders_guard before insert or update on public.trp_orders for each row execute function public.trp_orders_guard();
create function public.trp_orders_nodelete() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'commande non supprimable : annuler'; end $$;
create trigger trp_orders_nodelete before delete on public.trp_orders for each row execute function public.trp_orders_nodelete();
create function public.trp_stops_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare o text;
begin
  select status into o from public.trp_orders where id = coalesce(new.order_id, old.order_id);
  if o not in ('demande','devis') then raise exception 'points modifiables avant confirmation uniquement'; end if;
  return coalesce(new, old);
end $$;
create trigger trp_stops_guard before insert or update or delete on public.trp_order_stops for each row execute function public.trp_stops_guard();

create trigger audit_trp_orders after insert or update or delete on public.trp_orders for each row execute function public.audit_row('transport');
alter table public.trp_orders enable row level security; alter table public.trp_order_stops enable row level security;
revoke all on public.trp_orders, public.trp_order_stops from anon;
create policy trp_orders_s on public.trp_orders for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.scope_all());
create policy trp_orders_i on public.trp_orders for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('transport','write') and public.scope_all());
create policy trp_orders_u on public.trp_orders for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport','write') and public.scope_all())
  with check (tenant_id = public.auth_tenant() and public.has_module('transport','write') and public.scope_all());
create policy trp_stops_s on public.trp_order_stops for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.scope_all());
create policy trp_stops_w on public.trp_order_stops for all to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport','write') and public.scope_all())
  with check (tenant_id = public.auth_tenant() and public.has_module('transport','write') and public.scope_all());
revoke truncate, references, trigger, delete on public.trp_orders from anon, authenticated;
revoke truncate, references, trigger on public.trp_order_stops from anon, authenticated;
revoke update on public.trp_orders from authenticated;
grant update (channel, customer_id, project_id, shipper, shipper_contact, consignee, consignee_contact, cargo, qty, unit, weight_kg, volume_m3, packaging, vehicle_kind, requested_date, urgency, instructions) on public.trp_orders to authenticated;

create function public.trp_chk(p_rank int default 1) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or public.auth_rank() < p_rank or not public.scope_all() then raise exception 'droit insuffisant'; end if;
end $$;

-- Devis : coût prévisionnel + marge → prix arrondi à 500 F supérieurs
create function public.trp_order_quote(p_id uuid, p_distance numeric, p_fuel numeric, p_toll numeric, p_handling numeric, p_other numeric, p_return numeric, p_margin numeric) returns numeric
language plpgsql security definer set search_path = '' as $$
declare o public.trp_orders; v_cost numeric; v_price numeric;
begin
  perform public.trp_chk(1);
  select * into o from public.trp_orders where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'commande introuvable'; end if;
  if o.status not in ('demande','devis') then raise exception 'commande déjà confirmée'; end if;
  if least(coalesce(p_fuel,0), coalesce(p_toll,0), coalesce(p_handling,0), coalesce(p_other,0), coalesce(p_return,0)) < 0 or p_margin is null or p_margin < 0 or p_margin > 200 then raise exception 'valeurs invalides'; end if;
  v_cost := coalesce(p_fuel,0) + coalesce(p_toll,0) + coalesce(p_handling,0) + coalesce(p_other,0) + coalesce(p_return,0);
  if v_cost <= 0 then raise exception 'coût prévisionnel requis'; end if;
  v_price := ceil(v_cost * (1 + p_margin / 100) / 500) * 500;
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'devis', distance_km = p_distance, cost_fuel = round(coalesce(p_fuel,0)), cost_toll = round(coalesce(p_toll,0)), cost_handling = round(coalesce(p_handling,0)),
    cost_other = round(coalesce(p_other,0)), cost_return = round(coalesce(p_return,0)), margin_pct = p_margin, price = v_price where id = p_id;
  return v_price;
end $$;

-- Décision : confirmation (validation client), refus ou annulation
create function public.trp_order_decide(p_id uuid, p_to text, p_note text default null) returns void language plpgsql security definer set search_path = '' as $$
declare o public.trp_orders;
begin
  perform public.trp_chk(case when p_to = 'confirme' then 2 else 1 end);
  select * into o from public.trp_orders where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'commande introuvable'; end if;
  if p_to = 'confirme' then
    if o.status <> 'devis' or o.price <= 0 then raise exception 'confirmation : devis chiffré requis'; end if;
  elsif p_to = 'refuse' then
    if o.status not in ('demande','devis') then raise exception 'refus impossible à ce stade'; end if;
  elsif p_to = 'annule' then
    if o.status in ('execute','refuse','annule') then raise exception 'commande déjà clôturée'; end if;
    if exists (select 1 from public.trp_trips where order_id = p_id and status <> 'annule') then raise exception 'voyages actifs : annuler les voyages d''abord'; end if;
  else raise exception 'décision invalide'; end if;
  if p_to in ('refuse','annule') and length(trim(coalesce(p_note, ''))) < 3 then raise exception 'motif obligatoire'; end if;
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = p_to, decided_by = auth.uid(), decided_at = now(), decision_note = left(trim(coalesce(p_note, '')), 500) where id = p_id;
end $$;

-- Dispatching : affecte véhicule + chauffeur, crée le voyage. Contrôles : charge, documents, double affectation.
create function public.trp_order_dispatch(p_id uuid, p_vehicle uuid, p_driver uuid, p_date date, p_override boolean default false) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o public.trp_orders; v public.trp_vehicles; d public.trp_drivers; v_trip uuid; v_from text; v_to text; v_price numeric; v_date date := coalesce(p_date, current_date);
begin
  perform public.trp_chk(2);
  select * into o from public.trp_orders where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'commande introuvable'; end if;
  if o.status not in ('confirme','planifie') then raise exception 'commande à confirmer avant planification'; end if;
  select * into v from public.trp_vehicles where id = p_vehicle and tenant_id = o.tenant_id and active;
  if not found then raise exception 'véhicule introuvable'; end if;
  if v.status in ('maintenance','hors_service') then raise exception 'véhicule indisponible (%)', v.status; end if;
  if v.insurance_expiry is not null and v.insurance_expiry < v_date then raise exception 'assurance du véhicule expirée à la date du voyage'; end if;
  if v.inspection_expiry is not null and v.inspection_expiry < v_date then raise exception 'visite technique expirée à la date du voyage'; end if;
  if o.weight_kg is not null and v.capacity_t is not null and o.weight_kg > v.capacity_t * 1000 then
    if not (p_override and public.auth_rank() >= 3) then raise exception 'charge (% kg) supérieure à la capacité du véhicule (% kg)', o.weight_kg, v.capacity_t * 1000; end if;
  end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_vehicle and trip_date = v_date and status in ('planifie','en_cours') and tenant_id = o.tenant_id) then raise exception 'véhicule déjà affecté à cette date'; end if;
  if p_driver is not null then
    select * into d from public.trp_drivers where id = p_driver and tenant_id = o.tenant_id and active;
    if not found then raise exception 'chauffeur introuvable'; end if;
    if d.licence_expiry is not null and d.licence_expiry < v_date then raise exception 'permis du chauffeur expiré à la date du voyage'; end if;
    if exists (select 1 from public.trp_trips where driver_id = p_driver and trip_date = v_date and status in ('planifie','en_cours') and tenant_id = o.tenant_id) then raise exception 'chauffeur déjà affecté à cette date'; end if;
  end if;
  select coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'chargement' order by seq limit 1), o.shipper),
         coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'livraison' order by seq desc limit 1), o.consignee) into v_from, v_to;
  v_price := case when exists (select 1 from public.trp_trips where order_id = p_id and status <> 'annule') then 0 else o.price end;   -- prix porté par le premier voyage
  insert into public.trp_trips(vehicle_id, driver_id, customer_id, project_id, trip_date, origin, destination, cargo, qty, unit, price, order_id, notes)
    values (p_vehicle, p_driver, o.customer_id, o.project_id, v_date, v_from, v_to, o.cargo, o.qty, o.unit, v_price, p_id, left(o.instructions, 1000)) returning id into v_trip;
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'planifie' where id = p_id;
  return v_trip;
end $$;

-- Clôture : tous les voyages livrés
create function public.trp_order_close(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare o public.trp_orders;
begin
  perform public.trp_chk(2);
  select * into o from public.trp_orders where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found or o.status <> 'planifie' then raise exception 'commande non planifiée'; end if;
  if not exists (select 1 from public.trp_trips where order_id = p_id and status = 'livre') then raise exception 'aucun voyage livré'; end if;
  if exists (select 1 from public.trp_trips where order_id = p_id and status in ('planifie','en_cours')) then raise exception 'voyages en cours ou planifiés'; end if;
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'execute' where id = p_id;
end $$;

create view public.trp_order_summary with (security_invoker = true) as
select o.*, (select count(*) from public.trp_trips t where t.order_id = o.id and t.status <> 'annule') as trips,
       (select count(*) from public.trp_trips t where t.order_id = o.id and t.status = 'livre') as trips_done,
       o.cost_fuel + o.cost_toll + o.cost_handling + o.cost_other + o.cost_return as cost_est, o.price - (o.cost_fuel + o.cost_toll + o.cost_handling + o.cost_other + o.cost_return) as margin_est
from public.trp_orders o;

revoke execute on function public.trp_chk(int), public.trp_order_quote(uuid,numeric,numeric,numeric,numeric,numeric,numeric,numeric), public.trp_order_decide(uuid,text,text), public.trp_order_dispatch(uuid,uuid,uuid,date,boolean), public.trp_order_close(uuid) from public, anon;
grant execute on function public.trp_order_quote(uuid,numeric,numeric,numeric,numeric,numeric,numeric,numeric), public.trp_order_decide(uuid,text,text), public.trp_order_dispatch(uuid,uuid,uuid,date,boolean), public.trp_order_close(uuid) to authenticated;
grant select on public.trp_order_summary to authenticated;
revoke all on public.trp_order_summary from anon; revoke truncate, references, trigger on public.trp_order_summary from anon, authenticated;
revoke execute on function public.trp_orders_guard(), public.trp_stops_guard(), public.trp_orders_nodelete() from public, anon, authenticated;
-- J26 ODEF TRANSLOG : fiches véhicules/conducteurs, alertes paramétrables, équipages, documents de mission horodatés

create table public.trp_settings (
  tenant_id uuid primary key default public.auth_tenant() references public.tenants(id) on delete cascade,
  alert_days integer not null default 30 check (alert_days between 1 and 365),
  updated_by uuid default auth.uid(), updated_at timestamptz not null default now()
);
create function public.trp_alert_days() returns integer language sql stable security definer set search_path = '' as $$
  select coalesce((select alert_days from public.trp_settings where tenant_id = public.auth_tenant()), 30) $$;
create function public.trp_set_alert_days(p_days integer) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_days is null or p_days not between 1 and 365 then raise exception 'délai invalide (1 à 365 jours)'; end if;
  insert into public.trp_settings(tenant_id, alert_days) values (public.auth_tenant(), p_days)
    on conflict (tenant_id) do update set alert_days = excluded.alert_days, updated_by = auth.uid(), updated_at = now();
end $$;
alter table public.trp_settings enable row level security;
revoke all on public.trp_settings from anon; revoke insert, update, delete, truncate, references, trigger on public.trp_settings from authenticated;
create policy trp_settings_s on public.trp_settings for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport'));

-- Véhicules : fiche technique complète, catégories extensibles
alter table public.trp_vehicles drop constraint trp_vehicles_kind_check;
alter table public.trp_vehicles add constraint trp_vehicles_kind_check check (length(kind) between 2 and 40);
alter table public.trp_vehicles drop constraint trp_vehicles_status_check;
alter table public.trp_vehicles add constraint trp_vehicles_status_check check (status in ('disponible','reserve','en_mission','maintenance','immobilise','hors_service'));
alter table public.trp_vehicles
  add column fleet_no text check (length(fleet_no) <= 30), add column brand text check (length(brand) <= 60), add column model text check (length(model) <= 60),
  add column year smallint check (year between 1970 and 2100), add column ownership text not null default 'propre' check (ownership in ('propre','loue','partenaire')),
  add column volume_m3 numeric(7,2) check (volume_m3 >= 0), add column axles smallint check (axles between 1 and 12),
  add column fuel_type text check (fuel_type in ('diesel','essence','gaz','electrique','autre')), add column odometer_km integer check (odometer_km >= 0), add column engine_hours numeric(9,1) check (engine_hours >= 0),
  add column condition text check (length(condition) <= 200), add column registration_expiry date, add column permit_expiry date,
  add column photo_path text check (length(photo_path) <= 300);
alter table public.trp_vehicles alter column kind set default 'camion_benne';
create or replace function public.trp_set_vehicle_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  if p_status not in ('disponible','reserve','maintenance','immobilise','hors_service') then raise exception 'statut invalide'; end if;
  perform 1 from public.trp_vehicles where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'véhicule introuvable'; end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_id and tenant_id = public.auth_tenant() and status = 'en_cours') then raise exception 'véhicule en mission'; end if;
  update public.trp_vehicles set status = p_status where id = p_id and tenant_id = public.auth_tenant();
end $$;
grant update (fleet_no, brand, model, year, ownership, volume_m3, axles, fuel_type, odometer_km, engine_hours, condition, registration_expiry, permit_expiry, photo_path) on public.trp_vehicles to authenticated;
drop view public.trp_vehicle_view;
create view public.trp_vehicle_view with (security_invoker = true) as
select v.*, least(v.insurance_expiry, v.inspection_expiry, v.registration_expiry, v.permit_expiry) <= current_date + public.trp_alert_days() as docs_alert,
  coalesce((select sum(c.amount) from public.trp_costs c where c.vehicle_id = v.id), 0) as costs_total
from public.trp_vehicles v;
grant select on public.trp_vehicle_view to authenticated; revoke all on public.trp_vehicle_view from anon; revoke truncate, references, trigger on public.trp_vehicle_view from anon, authenticated;

-- Conducteurs : dossier
alter table public.trp_drivers
  add column crew_role text not null default 'conducteur' check (crew_role in ('conducteur','convoyeur','manutentionnaire','accompagnateur')),
  add column licence_categories text check (length(licence_categories) <= 40), add column qualifications text check (length(qualifications) <= 500),
  add column medical_expiry date, add column contract_ref text check (length(contract_ref) <= 60), add column address text check (length(address) <= 200);
grant update (crew_role, licence_categories, qualifications, medical_expiry, contract_ref, address) on public.trp_drivers to authenticated;

create table public.trp_driver_notes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  driver_id uuid not null, kind text not null check (kind in ('incident','evaluation','formation')),
  noted_on date not null default current_date, score smallint check (score between 1 and 5),
  note text not null check (length(note) between 3 and 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (driver_id, tenant_id) references public.trp_drivers(id, tenant_id) on delete cascade,
  check (kind <> 'evaluation' or score is not null)
);
create index on public.trp_driver_notes (tenant_id, driver_id, noted_on desc);

-- Équipage d'un voyage : un seul voyage actif par personne et par date
create table public.trp_trip_crew (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  trip_id uuid not null, driver_id uuid not null,
  role text not null default 'convoyeur' check (role in ('conducteur','convoyeur','manutentionnaire','accompagnateur')),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete cascade,
  foreign key (driver_id, tenant_id) references public.trp_drivers(id, tenant_id),
  unique (trip_id, driver_id)
);
create function public.trp_crew_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare t public.trp_trips; d public.trp_drivers;
begin
  select * into d from public.trp_drivers where id = new.driver_id and tenant_id = new.tenant_id and active for update;   -- verrou : sérialise les affectations de la personne
  if not found then raise exception 'personne introuvable ou inactive'; end if;
  select * into t from public.trp_trips where id = new.trip_id and tenant_id = new.tenant_id;
  if not found or t.status not in ('planifie','en_cours') then raise exception 'équipage : voyage planifié ou en cours uniquement'; end if;
  if new.role = 'conducteur' and (d.licence_expiry is null or d.licence_expiry < t.trip_date) then raise exception 'permis absent ou expiré à la date du voyage'; end if;
  if d.medical_expiry is null or d.medical_expiry < t.trip_date then raise exception 'visite médicale absente ou expirée à la date du voyage'; end if;
  if t.driver_id = new.driver_id or exists (select 1 from public.trp_trips x where x.driver_id = new.driver_id and x.id <> t.id and x.trip_date = t.trip_date and x.status in ('planifie','en_cours') and x.tenant_id = t.tenant_id)
     or exists (select 1 from public.trp_trip_crew c join public.trp_trips x on x.id = c.trip_id where c.driver_id = new.driver_id and c.trip_id <> t.id and x.trip_date = t.trip_date and x.status in ('planifie','en_cours') and c.tenant_id = t.tenant_id) then
    raise exception 'personne déjà affectée à cette date'; end if;
  return new;
end $$;
create trigger trp_crew_guard before insert on public.trp_trip_crew for each row execute function public.trp_crew_guard();

-- Documents de mission : instantané serveur, numéroté, horodaté, immuable
create table public.trp_trip_docs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  trip_id uuid not null,
  kind text not null check (kind in ('ordre_mission','bon_chargement','bon_livraison','lettre_voiture','bordereau','controle_vehicule','rapport_mission','justificatif_peage','justificatif_carburant')),
  number text not null, payload jsonb not null default '{}'::jsonb,
  issued_by uuid default auth.uid(), issued_at timestamptz not null default now(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  unique (tenant_id, number)
);
create index on public.trp_trip_docs (tenant_id, trip_id);
create function public.trp_trip_nodelete_docs() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.trp_trip_docs where trip_id = old.id and tenant_id = old.tenant_id) then raise exception 'voyage documenté : annuler au lieu de supprimer'; end if;
  return old;
end $$;
create trigger trp_trips_nodelete_docs before delete on public.trp_trips for each row execute function public.trp_trip_nodelete_docs();
create function public.trp_doc_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'document émis : non modifiable ni supprimable'; end $$;
create trigger trp_doc_immutable before update or delete on public.trp_trip_docs for each row execute function public.trp_doc_immutable();

create function public.trp_trip_doc_issue(p_trip uuid, p_kind text, p_extra jsonb default '{}'::jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare t public.trp_trips; v public.trp_vehicles; d public.trp_drivers; c text; o text; pre text; n text; yy text := to_char(now(), 'YY'); snap jsonb;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  select * into t from public.trp_trips where id = p_trip and tenant_id = public.auth_tenant();
  if not found or not public.trp_in_scope(p_trip) then raise exception 'voyage introuvable'; end if;
  if t.status = 'annule' then raise exception 'voyage annulé'; end if;
  if p_kind = 'bon_livraison' and t.status <> 'livre' then raise exception 'bon de livraison : voyage livré requis'; end if;
  if p_kind in ('rapport_mission') and t.status <> 'livre' then raise exception 'rapport : voyage livré requis'; end if;
  if jsonb_typeof(coalesce(p_extra, '{}'::jsonb)) <> 'object' or length(coalesce(p_extra, '{}'::jsonb)::text) > 4000 then raise exception 'données complémentaires invalides'; end if;
  pre := case p_kind when 'ordre_mission' then 'OM' when 'bon_chargement' then 'BC' when 'bon_livraison' then 'BL' when 'lettre_voiture' then 'LV' when 'bordereau' then 'BT'
    when 'controle_vehicule' then 'CV' when 'rapport_mission' then 'RM' when 'justificatif_peage' then 'JP' when 'justificatif_carburant' then 'JC' else null end;
  if pre is null then raise exception 'type de document invalide'; end if;
  select * into v from public.trp_vehicles where id = t.vehicle_id;
  select * into d from public.trp_drivers where id = t.driver_id;
  select name into c from public.parties where id = t.customer_id;
  select number into o from public.trp_orders where id = t.order_id;
  snap := jsonb_build_object('trip', t.number, 'trip_date', t.trip_date, 'order', o, 'customer', c, 'plate', v.plate, 'vehicle', v.name, 'capacity_t', v.capacity_t, 'driver', d.name, 'driver_phone', d.phone,
    'origin', t.origin, 'destination', t.destination, 'cargo', t.cargo, 'qty', t.qty, 'unit', t.unit, 'km', t.km, 'price', t.price, 'extra', coalesce(p_extra, '{}'::jsonb),
    'crew', (select coalesce(jsonb_agg(jsonb_build_object('name', x.name, 'role', k.role)), '[]'::jsonb) from public.trp_trip_crew k join public.trp_drivers x on x.id = k.driver_id where k.trip_id = p_trip));
  n := pre || '-' || yy || '-' || lpad(public.acct_next(public.auth_tenant(), pre || '-' || yy)::text, 4, '0');
  insert into public.trp_trip_docs(trip_id, kind, number, payload) values (p_trip, p_kind, n, snap);
  return n;
end $$;

-- Planification : mêmes contrôles, verrous de ligne véhicule/chauffeur, permis obligatoire
create or replace function public.trp_order_dispatch(p_id uuid, p_vehicle uuid, p_driver uuid, p_date date, p_override boolean default false) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o public.trp_orders; v public.trp_vehicles; d public.trp_drivers; v_trip uuid; v_from text; v_to text; v_price numeric; v_date date := coalesce(p_date, current_date);
begin
  perform public.trp_chk(2);
  select * into o from public.trp_orders where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'commande introuvable'; end if;
  if o.status not in ('confirme','planifie') then raise exception 'commande à confirmer avant planification'; end if;
  select * into v from public.trp_vehicles where id = p_vehicle and tenant_id = o.tenant_id and active for update;   -- verrou anti-double affectation
  if not found then raise exception 'véhicule introuvable'; end if;
  if v.status in ('maintenance','hors_service') then raise exception 'véhicule indisponible (%)', v.status; end if;
  if v.insurance_expiry is not null and v.insurance_expiry < v_date then raise exception 'assurance du véhicule expirée à la date du voyage'; end if;
  if v.inspection_expiry is not null and v.inspection_expiry < v_date then raise exception 'visite technique expirée à la date du voyage'; end if;
  if o.weight_kg is not null and v.capacity_t is not null and o.weight_kg > v.capacity_t * 1000 then
    if not (p_override and public.auth_rank() >= 3) then raise exception 'charge (% kg) supérieure à la capacité du véhicule (% kg)', o.weight_kg, v.capacity_t * 1000; end if;
  end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_vehicle and trip_date = v_date and status in ('planifie','en_cours') and tenant_id = o.tenant_id) then raise exception 'véhicule déjà affecté à cette date'; end if;
  if p_driver is not null then
    select * into d from public.trp_drivers where id = p_driver and tenant_id = o.tenant_id and active for update;
    if not found then raise exception 'chauffeur introuvable'; end if;
    if d.licence_expiry is null or d.licence_expiry < v_date then raise exception 'permis du chauffeur absent ou expiré à la date du voyage'; end if;
    if d.medical_expiry is not null and d.medical_expiry < v_date then raise exception 'visite médicale du chauffeur expirée à la date du voyage'; end if;
    if exists (select 1 from public.trp_trips where driver_id = p_driver and trip_date = v_date and status in ('planifie','en_cours') and tenant_id = o.tenant_id) then raise exception 'chauffeur déjà affecté à cette date'; end if;
  end if;
  select coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'chargement' order by seq limit 1), o.shipper),
         coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'livraison' order by seq desc limit 1), o.consignee) into v_from, v_to;
  v_price := case when exists (select 1 from public.trp_trips where order_id = p_id and status <> 'annule') then 0 else o.price end;   -- prix porté par le premier voyage
  insert into public.trp_trips(vehicle_id, driver_id, customer_id, project_id, trip_date, origin, destination, cargo, qty, unit, price, order_id, notes)
    values (p_vehicle, p_driver, o.customer_id, o.project_id, v_date, v_from, v_to, o.cargo, o.qty, o.unit, v_price, p_id, left(o.instructions, 1000)) returning id into v_trip;
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'planifie' where id = p_id;
  return v_trip;
end $$;

-- Affectation d'équipage
create function public.trp_crew_set(p_trip uuid, p_driver uuid, p_role text) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or not public.scope_all() or public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.trp_trips where id = p_trip and tenant_id = public.auth_tenant()) then raise exception 'voyage introuvable'; end if;
  insert into public.trp_trip_crew(trip_id, driver_id, role) values (p_trip, p_driver, p_role);
end $$;
create function public.trp_crew_remove(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or not public.scope_all() or public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  delete from public.trp_trip_crew where id = p_id and tenant_id = public.auth_tenant();
end $$;

do $$
declare t text;
begin
  foreach t in array array['trp_driver_notes','trp_trip_crew','trp_trip_docs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, 'transport');
  end loop;
end $$;
create policy trp_driver_notes_s on public.trp_driver_notes for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.scope_all());
create policy trp_trip_crew_s on public.trp_trip_crew for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_trip_docs_s on public.trp_trip_docs for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
-- Notes conducteurs : ajout par procédure (rang manager), jamais modifiées
create function public.trp_driver_note_add(p_driver uuid, p_kind text, p_note text, p_score smallint default null, p_on date default current_date) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or not public.scope_all() or public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.trp_drivers where id = p_driver and tenant_id = public.auth_tenant()) then raise exception 'personne introuvable'; end if;
  insert into public.trp_driver_notes(driver_id, kind, note, score, noted_on) values (p_driver, p_kind, trim(p_note), p_score, coalesce(p_on, current_date));
end $$;

revoke execute on function public.trp_alert_days(), public.trp_set_alert_days(integer), public.trp_trip_doc_issue(uuid,text,jsonb), public.trp_crew_set(uuid,uuid,text), public.trp_crew_remove(uuid),
  public.trp_driver_note_add(uuid,text,text,smallint,date), public.trp_crew_guard(), public.trp_doc_immutable(), public.trp_trip_nodelete_docs(), public.trp_set_vehicle_status(uuid,text) from public, anon;
grant execute on function public.trp_alert_days(), public.trp_set_alert_days(integer), public.trp_trip_doc_issue(uuid,text,jsonb), public.trp_crew_set(uuid,uuid,text), public.trp_crew_remove(uuid), public.trp_driver_note_add(uuid,text,text,smallint,date) to authenticated;
revoke execute on function public.trp_crew_guard(), public.trp_doc_immutable(), public.trp_trip_nodelete_docs() from authenticated;
-- J27 : sécurisation post-audit J26
-- 1. Planification : visite médicale obligatoire (NULL refusé)
create or replace function public.trp_order_dispatch(p_id uuid, p_vehicle uuid, p_driver uuid, p_date date, p_override boolean default false) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o public.trp_orders; v public.trp_vehicles; d public.trp_drivers; v_trip uuid; v_from text; v_to text; v_price numeric; v_date date := coalesce(p_date, current_date);
begin
  perform public.trp_chk(2);
  select * into o from public.trp_orders where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'commande introuvable'; end if;
  if o.status not in ('confirme','planifie') then raise exception 'commande à confirmer avant planification'; end if;
  select * into v from public.trp_vehicles where id = p_vehicle and tenant_id = o.tenant_id and active for update;   -- verrou anti-double affectation
  if not found then raise exception 'véhicule introuvable'; end if;
  if v.status in ('maintenance','hors_service') then raise exception 'véhicule indisponible (%)', v.status; end if;
  if v.insurance_expiry is not null and v.insurance_expiry < v_date then raise exception 'assurance du véhicule expirée à la date du voyage'; end if;
  if v.inspection_expiry is not null and v.inspection_expiry < v_date then raise exception 'visite technique expirée à la date du voyage'; end if;
  if o.weight_kg is not null and v.capacity_t is not null and o.weight_kg > v.capacity_t * 1000 then
    if not (p_override and public.auth_rank() >= 3) then raise exception 'charge (% kg) supérieure à la capacité du véhicule (% kg)', o.weight_kg, v.capacity_t * 1000; end if;
  end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_vehicle and trip_date = v_date and status in ('planifie','en_cours') and tenant_id = o.tenant_id) then raise exception 'véhicule déjà affecté à cette date'; end if;
  if p_driver is not null then
    select * into d from public.trp_drivers where id = p_driver and tenant_id = o.tenant_id and active for update;
    if not found then raise exception 'chauffeur introuvable'; end if;
    if d.licence_expiry is null or d.licence_expiry < v_date then raise exception 'permis du chauffeur absent ou expiré à la date du voyage'; end if;
    if d.medical_expiry is null or d.medical_expiry < v_date then raise exception 'visite médicale du chauffeur absente ou expirée à la date du voyage'; end if;
    if exists (select 1 from public.trp_trips where driver_id = p_driver and trip_date = v_date and status in ('planifie','en_cours') and tenant_id = o.tenant_id) then raise exception 'chauffeur déjà affecté à cette date'; end if;
  end if;
  select coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'chargement' order by seq limit 1), o.shipper),
         coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'livraison' order by seq desc limit 1), o.consignee) into v_from, v_to;
  v_price := case when exists (select 1 from public.trp_trips where order_id = p_id and status <> 'annule') then 0 else o.price end;   -- prix porté par le premier voyage
  insert into public.trp_trips(vehicle_id, driver_id, customer_id, project_id, trip_date, origin, destination, cargo, qty, unit, price, order_id, notes)
    values (p_vehicle, p_driver, o.customer_id, o.project_id, v_date, v_from, v_to, o.cargo, o.qty, o.unit, v_price, p_id, left(o.instructions, 1000)) returning id into v_trip;
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'planifie' where id = p_id;
  return v_trip;
end $$;

-- 2. Voyage planifié/en cours : toute création ou changement de date/véhicule/chauffeur est revérifié (verrous + conflits + habilitations)
create function public.trp_trip_assign_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare d public.trp_drivers;
begin
  if new.status not in ('planifie','en_cours') then return new; end if;
  perform 1 from public.trp_vehicles where id = new.vehicle_id and tenant_id = new.tenant_id for update;
  if exists (select 1 from public.trp_trips x where x.vehicle_id = new.vehicle_id and x.id <> new.id and x.trip_date = new.trip_date and x.status in ('planifie','en_cours') and x.tenant_id = new.tenant_id) then
    raise exception 'véhicule déjà affecté à cette date'; end if;
  if new.driver_id is not null then
    select * into d from public.trp_drivers where id = new.driver_id and tenant_id = new.tenant_id for update;
    if not found then raise exception 'chauffeur introuvable'; end if;
    if d.licence_expiry is null or d.licence_expiry < new.trip_date then raise exception 'permis du chauffeur absent ou expiré à la date du voyage'; end if;
    if d.medical_expiry is null or d.medical_expiry < new.trip_date then raise exception 'visite médicale du chauffeur absente ou expirée à la date du voyage'; end if;
    if exists (select 1 from public.trp_trips x where x.driver_id = new.driver_id and x.id <> new.id and x.trip_date = new.trip_date and x.status in ('planifie','en_cours') and x.tenant_id = new.tenant_id)
       or exists (select 1 from public.trp_trip_crew c join public.trp_trips x on x.id = c.trip_id where c.driver_id = new.driver_id and c.trip_id <> new.id and x.trip_date = new.trip_date and x.status in ('planifie','en_cours') and c.tenant_id = new.tenant_id) then
      raise exception 'chauffeur déjà affecté à cette date'; end if;
  end if;
  if tg_op = 'UPDATE' and new.trip_date is distinct from old.trip_date and exists (
      select 1 from public.trp_trip_crew k join public.trp_drivers m on m.id = k.driver_id
      where k.trip_id = new.id and k.tenant_id = new.tenant_id and (
        (k.role = 'conducteur' and (m.licence_expiry is null or m.licence_expiry < new.trip_date)) or m.medical_expiry is null or m.medical_expiry < new.trip_date
        or exists (select 1 from public.trp_trips x where x.driver_id = k.driver_id and x.id <> new.id and x.trip_date = new.trip_date and x.status in ('planifie','en_cours') and x.tenant_id = new.tenant_id)
        or exists (select 1 from public.trp_trip_crew c2 join public.trp_trips x on x.id = c2.trip_id where c2.driver_id = k.driver_id and c2.trip_id <> new.id and x.trip_date = new.trip_date and x.status in ('planifie','en_cours') and c2.tenant_id = new.tenant_id))) then
    raise exception 'équipage indisponible ou non habilité à la nouvelle date'; end if;
  return new;
end $$;
create trigger trp_trips_assign_guard before insert or update of trip_date, vehicle_id, driver_id on public.trp_trips for each row execute function public.trp_trip_assign_guard();
revoke execute on function public.trp_trip_assign_guard() from public, anon, authenticated;
-- J28 ODEF TRANSLOG : suivi opérationnel des missions (positions, géofences, journal d'événements, alertes)
-- Principes : écriture uniquement par RPC (SECURITY DEFINER), RLS par tenant et périmètre, journal immuable,
-- distinction explicite position GPS vérifiée / déclaration manuelle. Le modèle de statut des voyages (0007) est inchangé.

alter table public.trp_settings add column signal_minutes integer not null default 30 check (signal_minutes between 5 and 1440);
create function public.trp_signal_minutes() returns integer language sql stable security definer set search_path = '' as $$
  select coalesce((select signal_minutes from public.trp_settings where tenant_id = public.auth_tenant()), 30) $$;
create function public.trp_set_signal_minutes(p_min integer) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_min is null or p_min not between 5 and 1440 then raise exception 'délai invalide (5 à 1440 minutes)'; end if;
  insert into public.trp_settings(tenant_id, signal_minutes) values (public.auth_tenant(), p_min)
    on conflict (tenant_id) do update set signal_minutes = excluded.signal_minutes, updated_by = auth.uid(), updated_at = now();
end $$;

-- Zones (clients, entrepôts, dépôts)
create table public.trp_geofences (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 80),
  kind text not null default 'client' check (kind in ('client','entrepot','depot','chantier','zone')),
  lat numeric(9,6) not null check (lat between -90 and 90), lng numeric(9,6) not null check (lng between -180 and 180),
  radius_m integer not null default 200 check (radius_m between 20 and 50000),
  active boolean not null default true,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, name)
);

-- Positions : appareil (gps) ou déclaration (manuel) ; verified = calculé par le serveur, jamais fourni par le client
create table public.trp_positions (
  id bigint generated always as identity primary key,
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  trip_id uuid not null, vehicle_id uuid not null,
  at timestamptz not null, recorded_at timestamptz not null default now(),
  lat numeric(9,6) not null check (lat between -90 and 90), lng numeric(9,6) not null check (lng between -180 and 180),
  speed_kmh numeric(5,1) check (speed_kmh between 0 and 250), heading smallint check (heading between 0 and 359),
  accuracy_m numeric(8,1) check (accuracy_m >= 0),
  source text not null check (source in ('gps','manuel')),
  verified boolean not null default false,
  reported_by uuid default auth.uid(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  unique (trip_id, at, source)
);
create index on public.trp_positions (tenant_id, trip_id, at desc);
create index on public.trp_positions (tenant_id, vehicle_id, at desc);

-- Journal chronologique de mission (immuable)
create table public.trp_trip_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  trip_id uuid not null,
  kind text not null check (kind in ('depart','arrivee_etape','depart_etape','arrivee','livraison','retard','incident','incident_resolu','pause','reprise','geofence_entree','geofence_sortie','note')),
  at timestamptz not null, recorded_at timestamptz not null default now(),
  source text not null check (source in ('gps','manuel','systeme')),
  verified boolean not null default false,
  lat numeric(9,6) check (lat between -90 and 90), lng numeric(9,6) check (lng between -180 and 180),
  geofence_id uuid, receiver text check (length(receiver) <= 120),
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  foreign key (geofence_id, tenant_id) references public.trp_geofences(id, tenant_id),
  check (kind not in ('incident','retard','livraison') or length(trim(coalesce(note, receiver, ''))) >= 3)
);
create index on public.trp_trip_events (tenant_id, trip_id, at, recorded_at);
create index on public.trp_trip_events (tenant_id, trip_id, geofence_id, at desc) where geofence_id is not null;

create function public.trp_events_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'journal de mission : non modifiable ni supprimable'; end $$;
create trigger trp_events_immutable before update or delete on public.trp_trip_events for each row execute function public.trp_events_immutable();
create trigger trp_positions_immutable before update or delete on public.trp_positions for each row execute function public.trp_events_immutable();

do $$
declare t text;
begin
  foreach t in array array['trp_geofences','trp_positions','trp_trip_events'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
  end loop;
  -- audit : zones et événements (les positions, à fort volume, sont déjà horodatées et immuables)
  execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_trp_geofences', 'trp_geofences', 'transport');
  execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_trp_trip_events', 'trp_trip_events', 'transport');
end $$;
create policy trp_geofences_s on public.trp_geofences for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport'));
create policy trp_positions_s on public.trp_positions for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_trip_events_s on public.trp_trip_events for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));

-- Zones : création/modification par rang manager, jamais supprimées (désactivées)
create function public.trp_geofence_save(p_id uuid, p_name text, p_kind text, p_lat numeric, p_lng numeric, p_radius integer, p_active boolean default true) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  perform public.trp_chk(2);
  if p_id is null then
    insert into public.trp_geofences(name, kind, lat, lng, radius_m, active) values (trim(p_name), p_kind, p_lat, p_lng, p_radius, coalesce(p_active, true)) returning id into v;
  else
    update public.trp_geofences set name = trim(p_name), kind = p_kind, lat = p_lat, lng = p_lng, radius_m = p_radius, active = coalesce(p_active, true)
      where id = p_id and tenant_id = public.auth_tenant() returning id into v;
    if v is null then raise exception 'zone introuvable'; end if;
  end if;
  return v;
end $$;

-- Distance (haversine, mètres)
create function public.trp_dist_m(a_lat numeric, a_lng numeric, b_lat numeric, b_lng numeric) returns numeric language sql immutable set search_path = '' as $$
  select 2 * 6371000 * asin(least(1, sqrt(power(sin(radians(b_lat - a_lat) / 2), 2) + cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lng - a_lng) / 2), 2)))) $$;

-- Accès aux voyages : écriture seulement pour le conducteur du voyage ou le rang manager, voyage en cours
create function public.trp_trip_actor(p_trip uuid, p_states text[]) returns public.trp_trips language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_trip and tenant_id = public.auth_tenant() for update;
  if not found or not public.trp_in_scope(p_trip) then raise exception 'voyage introuvable'; end if;
  if not (tr.status = any (p_states)) then raise exception 'voyage au statut % : opération refusée', tr.status; end if;
  return tr;
end $$;

-- Remontée de position (appareil ou déclaration). Vérifiée = source gps, précision ≤ 100 m, horodatage dans ±10 min.
create function public.trp_position_report(p_trip uuid, p_lat numeric, p_lng numeric, p_at timestamptz default now(), p_source text default 'gps',
  p_accuracy numeric default null, p_speed numeric default null, p_heading integer default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; ver boolean; g record; inside boolean; last text; at_ timestamptz := coalesce(p_at, now());
begin
  tr := public.trp_trip_actor(p_trip, array['en_cours']);
  if p_source not in ('gps','manuel') then raise exception 'source invalide'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'coordonnées invalides'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  ver := p_source = 'gps' and p_accuracy is not null and p_accuracy <= 100 and abs(extract(epoch from (now() - at_))) <= 600;
  insert into public.trp_positions(trip_id, vehicle_id, at, lat, lng, speed_kmh, heading, accuracy_m, source, verified)
    values (p_trip, tr.vehicle_id, at_, p_lat, p_lng, p_speed, p_heading, p_accuracy, p_source, ver)
    on conflict (trip_id, at, source) do nothing;
  if not found then return false; end if;   -- doublon (rejeu hors ligne) : ignoré
  if ver then   -- géofencing : uniquement sur position vérifiée
    for g in select * from public.trp_geofences where tenant_id = tr.tenant_id and active order by id limit 200 loop
      inside := public.trp_dist_m(p_lat, p_lng, g.lat, g.lng) <= g.radius_m;
      select kind into last from public.trp_trip_events where trip_id = p_trip and tenant_id = tr.tenant_id and geofence_id = g.id order by at desc, recorded_at desc limit 1;
      if inside and coalesce(last, 'geofence_sortie') <> 'geofence_entree' then
        insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_entree', at_, 'gps', true, p_lat, p_lng, g.id, g.name);
      elsif not inside and last = 'geofence_entree' then
        insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_sortie', at_, 'gps', true, p_lat, p_lng, g.id, g.name);
      end if;
    end loop;
  end if;
  return true;
end $$;

-- Événement de mission déclaré (étapes, retard, incident, preuve de livraison…). Les événements géofence sont réservés au système.
create function public.trp_trip_event_add(p_trip uuid, p_kind text, p_note text default null, p_receiver text default null, p_at timestamptz default now(),
  p_lat numeric default null, p_lng numeric default null, p_accuracy numeric default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; id_ uuid; at_ timestamptz := coalesce(p_at, now()); ver boolean;
begin
  if p_kind not in ('depart','arrivee_etape','depart_etape','arrivee','livraison','retard','incident','incident_resolu','pause','reprise','note') then raise exception 'type d''événement invalide'; end if;
  tr := public.trp_trip_actor(p_trip, case when p_kind in ('livraison','arrivee','incident','incident_resolu','note') then array['en_cours','livre'] else array['en_cours'] end);
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if (p_lat is null) <> (p_lng is null) then raise exception 'latitude et longitude vont ensemble'; end if;
  ver := p_lat is not null and p_accuracy is not null and p_accuracy <= 100 and abs(extract(epoch from (now() - at_))) <= 600;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, receiver, note)
    values (p_trip, p_kind, at_, case when p_lat is not null then 'gps' else 'manuel' end, ver, p_lat, p_lng, nullif(trim(p_receiver), ''), nullif(trim(p_note), '')) returning id into id_;
  return id_;
end $$;

-- Un voyage portant documents, positions ou événements ne se supprime pas : il s'annule
create or replace function public.trp_trip_nodelete_docs() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.trp_trip_docs where trip_id = old.id and tenant_id = old.tenant_id)
     or exists (select 1 from public.trp_trip_events where trip_id = old.id and tenant_id = old.tenant_id)
     or exists (select 1 from public.trp_positions where trip_id = old.id and tenant_id = old.tenant_id) then
    raise exception 'voyage documenté ou suivi : annuler au lieu de supprimer'; end if;
  return old;
end $$;

-- Vue d'exploitation : une ligne par voyage non clos, dernière position, dernier événement, alertes
create view public.trp_trip_follow with (security_invoker = true) as
select t.id, t.number, t.trip_date, t.status, t.origin, t.destination, t.vehicle_id, v.plate, v.name as vehicle_name, t.driver_id, d.name as driver_name, t.order_id,
  lp.at as last_pos_at, lp.lat as last_lat, lp.lng as last_lng, lp.verified as last_pos_verified, lp.source as last_pos_source,
  le.kind as last_event_kind, le.at as last_event_at,
  case when t.status = 'en_cours' and lp.at is not null then floor(extract(epoch from (now() - lp.at)) / 60)::int end as minutes_since_signal,
  (t.status = 'en_cours' and (lp.at is null or lp.at < now() - make_interval(mins => public.trp_signal_minutes()))) as alert_no_signal,
  (t.status = 'planifie' and t.trip_date < current_date) as alert_late_start,
  (t.status = 'en_cours' and t.trip_date < current_date - 1) as alert_overdue,
  (select count(*) from public.trp_trip_events e where e.trip_id = t.id and e.kind = 'incident') - (select count(*) from public.trp_trip_events e where e.trip_id = t.id and e.kind = 'incident_resolu') as open_incidents
from public.trp_trips t
join public.trp_vehicles v on v.id = t.vehicle_id
left join public.trp_drivers d on d.id = t.driver_id
left join lateral (select p.at, p.lat, p.lng, p.verified, p.source from public.trp_positions p where p.trip_id = t.id order by p.at desc limit 1) lp on true
left join lateral (select e.kind, e.at from public.trp_trip_events e where e.trip_id = t.id order by e.at desc, e.recorded_at desc limit 1) le on true
where t.status in ('planifie','en_cours') or t.delivered_at > now() - interval '2 days';

grant select on public.trp_trip_follow to authenticated;
revoke all on public.trp_trip_follow from anon; revoke truncate, references, trigger on public.trp_trip_follow from anon, authenticated;

-- Droits d'exécution
revoke execute on function public.trp_signal_minutes(), public.trp_set_signal_minutes(integer), public.trp_geofence_save(uuid,text,text,numeric,numeric,integer,boolean),
  public.trp_dist_m(numeric,numeric,numeric,numeric), public.trp_trip_actor(uuid,text[]),
  public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer),
  public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric), public.trp_events_immutable() from public, anon;
grant execute on function public.trp_signal_minutes(), public.trp_set_signal_minutes(integer), public.trp_geofence_save(uuid,text,text,numeric,numeric,integer,boolean),
  public.trp_dist_m(numeric,numeric,numeric,numeric), public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer),
  public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric) to authenticated;
revoke execute on function public.trp_trip_actor(uuid,text[]), public.trp_events_immutable() from authenticated;
-- J28.1 : une position envoyée par un client authentifié n'est jamais une preuve.
-- Sources : navigateur (déclarée par l'appareil), manuel, boitier (source de confiance, ingestion service_role seulement).
-- verified = vrai UNIQUEMENT pour source 'boitier' ; imposé par contrainte.
-- Livraison : réceptionnaire obligatoire en base.

-- Données existantes (aucune preuve possible) : gps -> navigateur, non vérifié
alter table public.trp_positions disable trigger trp_positions_immutable;
alter table public.trp_trip_events disable trigger trp_events_immutable;
do $$ declare c record; begin
  for c in select conrelid::regclass as t, conname from pg_constraint
    where contype = 'c' and conrelid in ('public.trp_positions'::regclass, 'public.trp_trip_events'::regclass)
      and (pg_get_constraintdef(oid) like '%''gps''%' or pg_get_constraintdef(oid) like '%coalesce%')
  loop execute format('alter table %s drop constraint %I', c.t, c.conname); end loop;
end $$;
update public.trp_positions set source = 'navigateur', verified = false where source = 'gps';
update public.trp_trip_events set source = 'navigateur', verified = false where source = 'gps';
update public.trp_positions set verified = false where verified;
update public.trp_trip_events set verified = false where verified;
alter table public.trp_positions enable trigger trp_positions_immutable;
alter table public.trp_trip_events enable trigger trp_events_immutable;

alter table public.trp_positions
  add constraint trp_positions_source_chk check (source in ('navigateur','manuel','boitier')),
  add constraint trp_positions_verified_chk check (not verified or source = 'boitier');
alter table public.trp_trip_events
  add constraint trp_events_source_chk check (source in ('navigateur','manuel','systeme','boitier')),
  add constraint trp_events_verified_chk check (not verified or source = 'boitier'),
  add constraint trp_events_note_chk check (kind not in ('incident','retard') or length(trim(coalesce(note, receiver, ''))) >= 3) not valid,
  add constraint trp_events_receiver_chk check (kind <> 'livraison' or length(trim(coalesce(receiver, ''))) >= 3) not valid;

-- Géofencing partagé (interne)
create function public.trp_geo_eval(p_trip uuid, p_tenant uuid, p_lat numeric, p_lng numeric, p_at timestamptz, p_src text, p_ver boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare g record; inside boolean; last text;
begin
  for g in select * from public.trp_geofences where tenant_id = p_tenant and active order by id limit 200 loop
    inside := public.trp_dist_m(p_lat, p_lng, g.lat, g.lng) <= g.radius_m;
    select kind into last from public.trp_trip_events where trip_id = p_trip and tenant_id = p_tenant and geofence_id = g.id order by at desc, recorded_at desc limit 1;
    if inside and coalesce(last, 'geofence_sortie') <> 'geofence_entree' then
      insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_entree', p_at, p_src, p_ver, p_lat, p_lng, g.id, g.name);
    elsif not inside and last = 'geofence_entree' then
      insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_sortie', p_at, p_src, p_ver, p_lat, p_lng, g.id, g.name);
    end if;
  end loop;
end $$;

-- Remontée client : jamais vérifiée. Géofencing indicatif si précision ≤ 100 m et horodatage récent.
create or replace function public.trp_position_report(p_trip uuid, p_lat numeric, p_lng numeric, p_at timestamptz default now(), p_source text default 'navigateur',
  p_accuracy numeric default null, p_speed numeric default null, p_heading integer default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; src text := case when p_source = 'gps' then 'navigateur' else p_source end; at_ timestamptz := coalesce(p_at, now()); plausible boolean;
begin
  tr := public.trp_trip_actor(p_trip, array['en_cours']);
  if src not in ('navigateur','manuel') then raise exception 'source invalide'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'coordonnées invalides'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  plausible := src = 'navigateur' and p_accuracy is not null and p_accuracy <= 100 and abs(extract(epoch from (now() - at_))) <= 600;
  insert into public.trp_positions(trip_id, vehicle_id, at, lat, lng, speed_kmh, heading, accuracy_m, source, verified)
    values (p_trip, tr.vehicle_id, at_, p_lat, p_lng, p_speed, p_heading, p_accuracy, src, false)
    on conflict (trip_id, at, source) do nothing;
  if not found then return false; end if;
  if plausible then perform public.trp_geo_eval(p_trip, tr.tenant_id, p_lat, p_lng, at_, 'navigateur', false); end if;
  return true;
end $$;

-- Ingestion de confiance (boîtier / passerelle) : service_role uniquement, jamais exposée au client
create function public.trp_position_ingest(p_trip uuid, p_lat numeric, p_lng numeric, p_at timestamptz, p_accuracy numeric default null,
  p_speed numeric default null, p_heading integer default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips;
begin
  select * into tr from public.trp_trips where id = p_trip for update;
  if not found or tr.status <> 'en_cours' then raise exception 'voyage introuvable ou non en cours'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'coordonnées invalides'; end if;
  if p_at is null or p_at > now() + interval '5 minutes' or p_at < now() - interval '48 hours' then raise exception 'horodatage invalide'; end if;
  insert into public.trp_positions(tenant_id, trip_id, vehicle_id, at, lat, lng, speed_kmh, heading, accuracy_m, source, verified, reported_by)
    values (tr.tenant_id, p_trip, tr.vehicle_id, p_at, p_lat, p_lng, p_speed, p_heading, p_accuracy, 'boitier', true, null)
    on conflict (trip_id, at, source) do nothing;
  if not found then return false; end if;
  perform public.trp_geo_eval(p_trip, tr.tenant_id, p_lat, p_lng, p_at, 'boitier', true);
  return true;
end $$;

-- Événement déclaré : jamais vérifié ; livraison = réceptionnaire obligatoire
create or replace function public.trp_trip_event_add(p_trip uuid, p_kind text, p_note text default null, p_receiver text default null, p_at timestamptz default now(),
  p_lat numeric default null, p_lng numeric default null, p_accuracy numeric default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; id_ uuid; at_ timestamptz := coalesce(p_at, now());
begin
  if p_kind not in ('depart','arrivee_etape','depart_etape','arrivee','livraison','retard','incident','incident_resolu','pause','reprise','note') then raise exception 'type d''événement invalide'; end if;
  tr := public.trp_trip_actor(p_trip, case when p_kind in ('livraison','arrivee','incident','incident_resolu','note') then array['en_cours','livre'] else array['en_cours'] end);
  if p_kind = 'livraison' and length(trim(coalesce(p_receiver, ''))) < 3 then raise exception 'réceptionnaire obligatoire (3 caractères min.)'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if (p_lat is null) <> (p_lng is null) then raise exception 'latitude et longitude vont ensemble'; end if;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, receiver, note)
    values (p_trip, p_kind, at_, case when p_lat is not null then 'navigateur' else 'manuel' end, false, p_lat, p_lng, nullif(trim(p_receiver), ''), nullif(trim(p_note), '')) returning id into id_;
  return id_;
end $$;

revoke execute on function public.trp_geo_eval(uuid,uuid,numeric,numeric,timestamptz,text,boolean), public.trp_position_ingest(uuid,numeric,numeric,timestamptz,numeric,numeric,integer) from public, anon, authenticated;
revoke execute on function public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer), public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric) from public, anon;
grant execute on function public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer), public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric) to authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.trp_position_ingest(uuid,numeric,numeric,timestamptz,numeric,numeric,integer) to service_role;
  end if;
end $$;
-- J29 ODEF TRANSLOG : carburant, péages, frais de route ; justificatifs, validation, consommation, coût réel et rentabilité par voyage.
-- Source unique des coûts de route = trp_expenses (valides). Aucune écriture au grand livre ici (comptes SYSCOHADA à valider avec l'expert-comptable).

alter table public.trp_settings add column fuel_alert_pct integer not null default 25 check (fuel_alert_pct between 5 and 200);
create function public.trp_fuel_alert_pct() returns integer language sql stable security definer set search_path = '' as $$
  select coalesce((select fuel_alert_pct from public.trp_settings where tenant_id = public.auth_tenant()), 25) $$;
create function public.trp_set_fuel_alert_pct(p_pct integer) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_pct is null or p_pct not between 5 and 200 then raise exception 'seuil invalide (5 à 200 %%)'; end if;
  insert into public.trp_settings(tenant_id, fuel_alert_pct) values (public.auth_tenant(), p_pct)
    on conflict (tenant_id) do update set fuel_alert_pct = excluded.fuel_alert_pct, updated_by = auth.uid(), updated_at = now();
end $$;

create table public.trp_expenses (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  vehicle_id uuid not null, trip_id uuid,
  expense_date date not null,
  kind text not null check (kind in ('carburant','peage','stationnement','frais_route','reparation_route','autre')),
  amount numeric(15,0) not null check (amount > 0 and amount <= 50000000),
  liters numeric(7,1) check (liters > 0 and liters <= 2000),
  odometer_km numeric(8,0) check (odometer_km >= 0),
  full_tank boolean not null default false,
  supplier text check (length(supplier) <= 120),
  receipt_ref text check (length(receipt_ref) between 2 and 60),
  receipt_doc uuid references public.documents(id),
  no_receipt_reason text check (length(no_receipt_reason) between 5 and 200),
  note text check (length(note) <= 300),
  status text not null default 'saisi' check (status in ('saisi','valide','rejete','annule')),
  reviewed_by uuid, reviewed_at timestamptz, review_note text check (length(review_note) <= 300),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, tenant_id),
  foreign key (vehicle_id, tenant_id) references public.trp_vehicles(id, tenant_id),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  check ((kind = 'carburant') = (liters is not null)),
  check (not full_tank or (kind = 'carburant' and odometer_km is not null)),
  check (receipt_ref is not null or receipt_doc is not null or no_receipt_reason is not null),
  check (status not in ('valide','rejete') or (reviewed_by is not null and reviewed_at is not null)),
  check (status <> 'rejete' or length(trim(coalesce(review_note, ''))) >= 3)
);
create index on public.trp_expenses (tenant_id, vehicle_id, expense_date, created_at);
create index on public.trp_expenses (tenant_id, trip_id) where trip_id is not null;
create index on public.trp_expenses (tenant_id, status, expense_date desc);
-- Un même justificatif ne peut porter qu'une dépense active (anti double imputation)
create unique index trp_expenses_receipt_uq on public.trp_expenses (tenant_id, kind, lower(receipt_ref)) where receipt_ref is not null and status in ('saisi','valide');

create table public.trp_trip_budget (
  trip_id uuid primary key, id uuid not null default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  fuel numeric(15,0) not null default 0 check (fuel >= 0), toll numeric(15,0) not null default 0 check (toll >= 0), other numeric(15,0) not null default 0 check (other >= 0),
  updated_by uuid default auth.uid(), updated_at timestamptz not null default now(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict
);

-- Synchronise les coûts du voyage depuis les dépenses validées (idempotent : recalcul, jamais cumul)
create function public.trp_trip_costs_sync(p_trip uuid, p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.trp_trips set
    fuel_cost = coalesce((select sum(amount) from public.trp_expenses where trip_id = p_trip and tenant_id = p_tenant and status = 'valide' and kind = 'carburant'), 0),
    other_cost = coalesce((select sum(amount) from public.trp_expenses where trip_id = p_trip and tenant_id = p_tenant and status = 'valide' and kind <> 'carburant'), 0)
  where id = p_trip and tenant_id = p_tenant;
end $$;

create function public.trp_expense_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare keep text[] := array['status','reviewed_by','reviewed_at','review_note','updated_at'];
begin
  if tg_op = 'DELETE' then raise exception 'dépense non supprimable : annuler avec motif'; end if;
  if tg_op = 'UPDATE' then
    if old.status = 'annule' then raise exception 'dépense annulée : immuable'; end if;
    if old.status = 'valide' and not (new.status = 'annule' and not exists (
         select 1 from jsonb_each(to_jsonb(new)) n where n.key <> all (keep) and n.value is distinct from (to_jsonb(old) -> n.key))) then
      raise exception 'dépense validée : seule l''annulation motivée est possible';
    end if;
  end if;
  return new;
end $$;
create trigger trp_expenses_guard before update or delete on public.trp_expenses for each row execute function public.trp_expense_guard();

create function public.trp_expense_after() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.trip_id is not null and (new.status = 'valide' or (tg_op = 'UPDATE' and old.status = 'valide')) then
    perform public.trp_trip_costs_sync(new.trip_id, new.tenant_id);
  end if;
  return null;
end $$;
create trigger trp_expenses_after after insert or update on public.trp_expenses for each row execute function public.trp_expense_after();

-- Les carburants et péages ne s'enregistrent plus au niveau véhicule seul (historique conservé) : source unique = dépenses de route
create function public.trp_costs_legacy_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.kind in ('carburant','peage') then raise exception 'carburant et péages : utiliser les dépenses de route (justificatif et validation)'; end if;
  return new;
end $$;
create trigger trp_costs_legacy_guard before insert on public.trp_costs for each row execute function public.trp_costs_legacy_guard();

-- ===================== RPC =====================
create function public.trp_expense_save(p_id uuid, p_vehicle uuid, p_trip uuid, p_date date, p_kind text, p_amount numeric, p_liters numeric default null,
  p_odometer numeric default null, p_full boolean default false, p_supplier text default null, p_receipt_ref text default null, p_receipt_doc uuid default null,
  p_no_receipt_reason text default null, p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v public.trp_vehicles; tr public.trp_trips; ex public.trp_expenses; id_ uuid; ref text := nullif(trim(p_receipt_ref), ''); why text := nullif(trim(p_no_receipt_reason), '');
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  select * into v from public.trp_vehicles where id = p_vehicle and tenant_id = t for update;
  if not found or not public.trp_vehicle_in_scope(p_vehicle) then raise exception 'véhicule introuvable'; end if;
  if p_trip is not null then
    select * into tr from public.trp_trips where id = p_trip and tenant_id = t;
    if not found or not public.trp_in_scope(p_trip) then raise exception 'voyage introuvable'; end if;
    if tr.vehicle_id <> p_vehicle then raise exception 'le véhicule ne correspond pas au voyage'; end if;
    if tr.status = 'annule' then raise exception 'voyage annulé'; end if;
  end if;
  if p_date is null or p_date > current_date or p_date < current_date - 120 then raise exception 'date invalide (aujourd''hui à 120 jours en arrière)'; end if;
  if p_amount is null or p_amount <> trunc(p_amount) or p_amount <= 0 or p_amount > 50000000 then raise exception 'montant invalide (entier en F CFA)'; end if;
  if p_kind = 'carburant' then
    if p_liters is null or p_liters <= 0 then raise exception 'litres obligatoires pour le carburant'; end if;
    if p_amount / p_liters not between 50 and 10000 then raise exception 'prix au litre incohérent'; end if;
  elsif p_liters is not null or coalesce(p_full, false) then raise exception 'litres et plein réservés au carburant'; end if;
  if coalesce(p_full, false) and p_odometer is null then raise exception 'plein complet : kilométrage obligatoire'; end if;
  if ref is null and p_receipt_doc is null and (why is null or length(why) < 5) then raise exception 'justificatif ou motif d''absence (5 caractères min.) obligatoire'; end if;
  if p_receipt_doc is not null and not exists (select 1 from public.documents where id = p_receipt_doc and tenant_id = t) then raise exception 'document introuvable'; end if;
  if p_odometer is not null and exists (select 1 from public.trp_expenses e where e.vehicle_id = p_vehicle and e.tenant_id = t and e.status in ('saisi','valide') and e.id is distinct from p_id
       and e.odometer_km is not null and ((e.expense_date < p_date and e.odometer_km > p_odometer) or (e.expense_date > p_date and e.odometer_km < p_odometer))) then
    raise exception 'kilométrage incohérent avec les relevés voisins';
  end if;
  if exists (select 1 from public.trp_expenses e where e.vehicle_id = p_vehicle and e.tenant_id = t and e.status in ('saisi','valide') and e.id is distinct from p_id
       and e.expense_date = p_date and e.kind = p_kind and e.amount = p_amount and e.liters is not distinct from p_liters) then
    raise exception 'doublon probable (même véhicule, date, nature et montant)';
  end if;
  if p_id is null then
    insert into public.trp_expenses(tenant_id, vehicle_id, trip_id, expense_date, kind, amount, liters, odometer_km, full_tank, supplier, receipt_ref, receipt_doc, no_receipt_reason, note)
      values (t, p_vehicle, p_trip, p_date, p_kind, p_amount, p_liters, p_odometer, coalesce(p_full, false), nullif(trim(p_supplier), ''), ref, p_receipt_doc, why, nullif(trim(p_note), ''))
      returning id into id_;
  else
    select * into ex from public.trp_expenses where id = p_id and tenant_id = t for update;
    if not found then raise exception 'dépense introuvable'; end if;
    if ex.status not in ('saisi','rejete') then raise exception 'dépense % : non modifiable', ex.status; end if;
    if ex.created_by is distinct from auth.uid() and public.auth_rank() < 2 then raise exception 'seule votre propre saisie est modifiable'; end if;
    update public.trp_expenses set vehicle_id = p_vehicle, trip_id = p_trip, expense_date = p_date, kind = p_kind, amount = p_amount, liters = p_liters, odometer_km = p_odometer,
      full_tank = coalesce(p_full, false), supplier = nullif(trim(p_supplier), ''), receipt_ref = ref, receipt_doc = p_receipt_doc, no_receipt_reason = why, note = nullif(trim(p_note), ''),
      status = 'saisi', reviewed_by = null, reviewed_at = null, review_note = null, updated_at = now() where id = p_id;
    id_ := p_id;
  end if;
  return id_;
end $$;

create function public.trp_expense_review(p_id uuid, p_decision text, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare ex public.trp_expenses;
begin
  perform public.trp_chk(2);
  if p_decision not in ('valide','rejete') then raise exception 'décision invalide'; end if;
  select * into ex from public.trp_expenses where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'dépense introuvable'; end if;
  if ex.status <> 'saisi' then raise exception 'dépense déjà %', ex.status; end if;
  if ex.created_by = auth.uid() and public.auth_rank() < 3 then raise exception 'validation par une autre personne requise'; end if;
  if p_decision = 'rejete' and length(trim(coalesce(p_note, ''))) < 3 then raise exception 'motif de rejet obligatoire'; end if;
  update public.trp_expenses set status = p_decision, reviewed_by = auth.uid(), reviewed_at = now(), review_note = nullif(trim(p_note), ''), updated_at = now() where id = p_id;
end $$;

create function public.trp_expense_void(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare ex public.trp_expenses;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'motif d''annulation obligatoire (5 caractères min.)'; end if;
  select * into ex from public.trp_expenses where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'dépense introuvable'; end if;
  if ex.status = 'annule' then raise exception 'dépense déjà annulée'; end if;
  if ex.status = 'valide' then perform public.trp_chk(2);
  elsif ex.created_by is distinct from auth.uid() and public.auth_rank() < 2 then raise exception 'seule votre propre saisie est annulable'; end if;
  update public.trp_expenses set status = 'annule', reviewed_by = auth.uid(), reviewed_at = now(), review_note = trim(p_reason), updated_at = now() where id = p_id;
end $$;

create function public.trp_trip_budget_set(p_trip uuid, p_fuel numeric, p_toll numeric, p_other numeric) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  perform public.trp_chk(2);
  if not exists (select 1 from public.trp_trips where id = p_trip and tenant_id = t) then raise exception 'voyage introuvable'; end if;
  if coalesce(p_fuel, 0) < 0 or coalesce(p_toll, 0) < 0 or coalesce(p_other, 0) < 0 then raise exception 'budget invalide'; end if;
  insert into public.trp_trip_budget(trip_id, tenant_id, fuel, toll, other) values (p_trip, t, coalesce(p_fuel, 0), coalesce(p_toll, 0), coalesce(p_other, 0))
    on conflict (trip_id) do update set fuel = excluded.fuel, toll = excluded.toll, other = excluded.other, updated_by = auth.uid(), updated_at = now();
end $$;

-- ===================== Vues =====================
create view public.trp_expense_view with (security_invoker = true) as
select e.*, 'transport'::text as pole, v.plate, t.number as trip_number, t.project_id,
  case when e.liters is not null then round(e.amount / e.liters) end as unit_price,
  (e.kind = 'carburant' and e.liters is not null and e.status in ('saisi','valide') and
    (select count(*) from public.trp_expenses o where o.tenant_id = e.tenant_id and o.kind = 'carburant' and o.status = 'valide' and o.id <> e.id and o.expense_date between e.expense_date - 60 and e.expense_date) >= 5 and
    e.amount / e.liters > 1.4 * (select avg(o.amount / o.liters) from public.trp_expenses o where o.tenant_id = e.tenant_id and o.kind = 'carburant' and o.status = 'valide' and o.id <> e.id and o.expense_date between e.expense_date - 60 and e.expense_date)) as price_alert,
  (e.receipt_ref is null and e.receipt_doc is null) as without_receipt
from public.trp_expenses e join public.trp_vehicles v on v.id = e.vehicle_id left join public.trp_trips t on t.id = e.trip_id;

-- Consommation par plein complet à plein complet (pleins partiels intermédiaires inclus)
create view public.trp_fuel_consumption with (security_invoker = true) as
with f as (
  select e.*, coalesce(count(*) filter (where e.full_tank) over (partition by e.vehicle_id order by e.expense_date, e.created_at, e.id rows between unbounded preceding and 1 preceding), 0) as seg
  from public.trp_expenses e where e.kind = 'carburant' and e.status = 'valide'),
c as (
  select tenant_id, vehicle_id, seg, sum(liters) as liters, sum(amount) as amount,
    max(odometer_km) filter (where full_tank) as odo_end, max(expense_date) filter (where full_tank) as end_date
  from f group by tenant_id, vehicle_id, seg having bool_or(full_tank)),
d as (select c.*, lag(odo_end) over (partition by vehicle_id order by seg) as odo_start from c),
k as (select d.*, odo_end - odo_start as km, case when odo_end - odo_start > 0 then round(liters * 100 / (odo_end - odo_start), 1) end as l100 from d)
select k.tenant_id, k.vehicle_id, v.plate, k.end_date, k.km, k.liters, k.amount, k.l100,
  case when k.km > 0 then round(k.amount / k.km) end as cost_per_km,
  round(avg(k.l100) over (partition by k.vehicle_id order by k.seg rows between 5 preceding and 1 preceding), 1) as l100_ref,
  coalesce(k.l100 > avg(k.l100) over (partition by k.vehicle_id order by k.seg rows between 5 preceding and 1 preceding) * (1 + public.trp_fuel_alert_pct() / 100.0), false) as anomaly
from k join public.trp_vehicles v on v.id = k.vehicle_id where k.odo_start is not null;

create view public.trp_trip_profit with (security_invoker = true) as
select t.id, t.tenant_id, t.number, t.trip_date, t.status, t.vehicle_id, v.plate, t.customer_id, t.project_id, t.origin, t.destination, t.km, t.price,
  coalesce(x.fuel, 0) as fuel_real, coalesce(x.toll, 0) as toll_real, coalesce(x.other, 0) as other_real, coalesce(x.cnt, 0) as expenses_valid, coalesce(x.pending, 0) as expenses_pending,
  case when coalesce(x.cnt, 0) > 0 then coalesce(x.fuel, 0) + coalesce(x.toll, 0) + coalesce(x.other, 0) else t.fuel_cost + t.other_cost end as cost_real,
  case when coalesce(x.cnt, 0) > 0 then 'depenses' else 'declare' end as cost_basis,
  b.fuel + b.toll + b.other as budget_total,
  t.price - case when coalesce(x.cnt, 0) > 0 then coalesce(x.fuel, 0) + coalesce(x.toll, 0) + coalesce(x.other, 0) else t.fuel_cost + t.other_cost end as margin,
  case when t.price > 0 then round((t.price - case when coalesce(x.cnt, 0) > 0 then coalesce(x.fuel, 0) + coalesce(x.toll, 0) + coalesce(x.other, 0) else t.fuel_cost + t.other_cost end) * 100.0 / t.price, 1) end as margin_pct,
  case when t.km > 0 then round((case when coalesce(x.cnt, 0) > 0 then coalesce(x.fuel, 0) + coalesce(x.toll, 0) + coalesce(x.other, 0) else t.fuel_cost + t.other_cost end) / t.km) end as cost_per_km
from public.trp_trips t join public.trp_vehicles v on v.id = t.vehicle_id
left join public.trp_trip_budget b on b.trip_id = t.id
left join lateral (select sum(e.amount) filter (where e.status = 'valide' and e.kind = 'carburant') as fuel, sum(e.amount) filter (where e.status = 'valide' and e.kind = 'peage') as toll,
    sum(e.amount) filter (where e.status = 'valide' and e.kind not in ('carburant','peage')) as other, count(*) filter (where e.status = 'valide') as cnt, count(*) filter (where e.status = 'saisi') as pending
  from public.trp_expenses e where e.trip_id = t.id and e.tenant_id = t.tenant_id) x on true;

-- Coût cumulé véhicule : historique trp_costs + dépenses de route validées (les carburants/péages ne s'ajoutent plus à trp_costs)
create or replace view public.trp_vehicle_view with (security_invoker = true) as
select v.*, least(v.insurance_expiry, v.inspection_expiry, v.registration_expiry, v.permit_expiry) <= current_date + public.trp_alert_days() as docs_alert,
  coalesce((select sum(c.amount) from public.trp_costs c where c.vehicle_id = v.id), 0) + coalesce((select sum(e.amount) from public.trp_expenses e where e.vehicle_id = v.id and e.status = 'valide'), 0) as costs_total
from public.trp_vehicles v;

-- ===================== RLS, audit, droits =====================
do $$ declare t text; begin
  foreach t in array array['trp_expenses','trp_trip_budget'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, 'transport');
  end loop;
end $$;
create policy trp_expenses_s on public.trp_expenses for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport')
  and (created_by = auth.uid() or case when trip_id is not null then public.trp_in_scope(trip_id) else public.trp_vehicle_in_scope(vehicle_id) end));
create policy trp_trip_budget_s on public.trp_trip_budget for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
grant select on public.trp_expense_view, public.trp_fuel_consumption, public.trp_trip_profit to authenticated;
revoke all on public.trp_expense_view, public.trp_fuel_consumption, public.trp_trip_profit from anon;
revoke truncate, references, trigger on public.trp_expense_view, public.trp_fuel_consumption, public.trp_trip_profit from authenticated;

revoke execute on function public.trp_fuel_alert_pct(), public.trp_set_fuel_alert_pct(integer), public.trp_trip_costs_sync(uuid,uuid), public.trp_expense_guard(), public.trp_expense_after(), public.trp_costs_legacy_guard(),
  public.trp_expense_save(uuid,uuid,uuid,date,text,numeric,numeric,numeric,boolean,text,text,uuid,text,text), public.trp_expense_review(uuid,text,text), public.trp_expense_void(uuid,text),
  public.trp_trip_budget_set(uuid,numeric,numeric,numeric) from public, anon;
grant execute on function public.trp_fuel_alert_pct(), public.trp_set_fuel_alert_pct(integer),
  public.trp_expense_save(uuid,uuid,uuid,date,text,numeric,numeric,numeric,boolean,text,text,uuid,text,text), public.trp_expense_review(uuid,text,text), public.trp_expense_void(uuid,text),
  public.trp_trip_budget_set(uuid,numeric,numeric,numeric) to authenticated;
revoke execute on function public.trp_trip_costs_sync(uuid,uuid), public.trp_expense_guard(), public.trp_expense_after(), public.trp_costs_legacy_guard() from authenticated;
-- J30 ODEF TRANSLOG : maintenance préventive/corrective, ordres de travail, disponibilité réelle de la flotte.
-- Un ordre démarré immobilise le véhicule (verrou véhicule partagé avec les voyages) ; un coût d'ordre = une seule ligne trp_costs.

create table public.trp_maintenance_plans (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  vehicle_id uuid not null,
  name text not null check (length(name) between 2 and 80),
  interval_km integer check (interval_km > 0), interval_days integer check (interval_days > 0),
  warn_km integer not null default 500 check (warn_km >= 0), warn_days integer not null default 15 check (warn_days >= 0),
  last_done_date date, last_done_km integer check (last_done_km >= 0),
  active boolean not null default true,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, tenant_id),
  foreign key (vehicle_id, tenant_id) references public.trp_vehicles(id, tenant_id),
  check (interval_km is not null or interval_days is not null),
  check (interval_km is null or last_done_km is not null), check (interval_days is null or last_done_date is not null)
);
create unique index trp_maint_plans_name_uq on public.trp_maintenance_plans (tenant_id, vehicle_id, lower(name));

create table public.trp_maintenance_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, vehicle_id uuid not null, plan_id uuid,
  kind text not null check (kind in ('preventif','correctif')),
  title text not null check (length(title) between 3 and 120), description text check (length(description) <= 1000),
  status text not null default 'planifie' check (status in ('planifie','en_cours','termine','annule')),
  planned_start date not null, planned_end date not null,
  started_at timestamptz, done_at timestamptz, odometer_km integer check (odometer_km >= 0),
  garage text check (length(garage) <= 120),
  labor_cost numeric(15,0) not null default 0 check (labor_cost >= 0), parts_cost numeric(15,0) not null default 0 check (parts_cost >= 0),
  invoice_ref text check (length(invoice_ref) between 2 and 60), no_invoice_reason text check (length(no_invoice_reason) between 5 and 200),
  cancel_reason text check (length(cancel_reason) <= 300),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), closed_by uuid, updated_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, number),
  foreign key (vehicle_id, tenant_id) references public.trp_vehicles(id, tenant_id),
  foreign key (plan_id, tenant_id) references public.trp_maintenance_plans(id, tenant_id),
  check (planned_end >= planned_start),
  check (status <> 'en_cours' or started_at is not null),
  check (status <> 'termine' or (done_at is not null and started_at is not null and closed_by is not null)),
  check (status <> 'annule' or length(trim(coalesce(cancel_reason, ''))) >= 5),
  check (labor_cost + parts_cost = 0 or status <> 'termine' or invoice_ref is not null or no_invoice_reason is not null)
);
create index on public.trp_maintenance_orders (tenant_id, vehicle_id, status);
create index on public.trp_maintenance_orders (tenant_id, status, planned_start);

-- Un ordre ne porte qu'un coût comptable (anti double imputation)
alter table public.trp_costs add column maintenance_order_id uuid references public.trp_maintenance_orders(id);
create unique index trp_costs_order_uq on public.trp_costs (maintenance_order_id) where maintenance_order_id is not null;

create function public.trp_maint_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'ordre non supprimable : annuler avec motif'; end if;
  if old.status in ('termine','annule') then raise exception 'ordre % : immuable', old.status; end if;
  return new;
end $$;
create trigger trp_maint_orders_guard before update or delete on public.trp_maintenance_orders for each row execute function public.trp_maint_guard();

-- Un voyage ne se planifie pas sur un véhicule en maintenance prévue ce jour-là (verrou véhicule déjà pris par trp_trips_assign_guard)
create function public.trp_trip_maint_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status in ('planifie','en_cours') and exists (select 1 from public.trp_maintenance_orders o where o.vehicle_id = new.vehicle_id and o.tenant_id = new.tenant_id
       and o.status in ('planifie','en_cours') and new.trip_date between o.planned_start and o.planned_end) then
    raise exception 'véhicule en maintenance prévue à cette date'; end if;
  return new;
end $$;
create trigger trp_trips_maint_guard before insert or update of trip_date, vehicle_id on public.trp_trips for each row execute function public.trp_trip_maint_guard();

-- Statut manuel : interdit de remettre un véhicule disponible tant qu'un ordre est en cours
create or replace function public.trp_set_vehicle_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  if p_status not in ('disponible','reserve','maintenance','immobilise','hors_service') then raise exception 'statut invalide'; end if;
  perform 1 from public.trp_vehicles where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'véhicule introuvable'; end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_id and tenant_id = public.auth_tenant() and status = 'en_cours') then raise exception 'véhicule en mission'; end if;
  if p_status in ('disponible','reserve') and exists (select 1 from public.trp_maintenance_orders where vehicle_id = p_id and tenant_id = public.auth_tenant() and status = 'en_cours') then
    raise exception 'ordre de maintenance en cours : le clôturer ou l''annuler'; end if;
  update public.trp_vehicles set status = p_status where id = p_id and tenant_id = public.auth_tenant();
end $$;

-- ===================== RPC =====================
create function public.trp_maint_plan_save(p_id uuid, p_vehicle uuid, p_name text, p_interval_km integer, p_interval_days integer, p_warn_km integer,
  p_warn_days integer, p_last_date date, p_last_km integer, p_active boolean default true) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); id_ uuid;
begin
  perform public.trp_chk(2);
  perform 1 from public.trp_vehicles where id = p_vehicle and tenant_id = t for update;
  if not found then raise exception 'véhicule introuvable'; end if;
  if p_interval_km is null and p_interval_days is null then raise exception 'périodicité (km ou jours) obligatoire'; end if;
  if p_interval_km is not null and p_last_km is null then raise exception 'dernier kilométrage d''entretien obligatoire'; end if;
  if p_interval_days is not null and p_last_date is null then raise exception 'date du dernier entretien obligatoire'; end if;
  if p_last_date > current_date then raise exception 'date du dernier entretien dans le futur'; end if;
  if p_id is null then
    insert into public.trp_maintenance_plans(tenant_id, vehicle_id, name, interval_km, interval_days, warn_km, warn_days, last_done_date, last_done_km, active)
      values (t, p_vehicle, trim(p_name), p_interval_km, p_interval_days, coalesce(p_warn_km, 500), coalesce(p_warn_days, 15), p_last_date, p_last_km, coalesce(p_active, true)) returning id into id_;
  else
    update public.trp_maintenance_plans set name = trim(p_name), interval_km = p_interval_km, interval_days = p_interval_days, warn_km = coalesce(p_warn_km, 500), warn_days = coalesce(p_warn_days, 15),
      last_done_date = p_last_date, last_done_km = p_last_km, active = coalesce(p_active, true), updated_at = now() where id = p_id and tenant_id = t and vehicle_id = p_vehicle returning id into id_;
    if id_ is null then raise exception 'plan introuvable'; end if;
  end if;
  return id_;
end $$;

create function public.trp_maint_order_open(p_vehicle uuid, p_kind text, p_title text, p_description text, p_plan uuid, p_start date, p_end date, p_garage text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v public.trp_vehicles; id_ uuid; n int;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  if p_kind not in ('preventif','correctif') then raise exception 'nature invalide'; end if;
  if p_kind = 'preventif' then perform public.trp_chk(2); end if;
  select * into v from public.trp_vehicles where id = p_vehicle and tenant_id = t for update;
  if not found or not public.trp_vehicle_in_scope(p_vehicle) then raise exception 'véhicule introuvable'; end if;
  if p_start is null or p_end is null or p_end < p_start then raise exception 'période invalide'; end if;
  if p_start < current_date - 7 then raise exception 'date de début trop ancienne'; end if;
  if p_plan is not null and not exists (select 1 from public.trp_maintenance_plans where id = p_plan and tenant_id = t and vehicle_id = p_vehicle) then raise exception 'plan inconnu pour ce véhicule'; end if;
  if p_kind = 'preventif' then
    select count(*) into n from public.trp_trips where vehicle_id = p_vehicle and tenant_id = t and status in ('planifie','en_cours') and trip_date between p_start and p_end;
    if n > 0 then raise exception '% voyage(s) planifié(s) sur la période : les réaffecter d''abord', n; end if;
  end if;
  insert into public.trp_maintenance_orders(tenant_id, number, vehicle_id, plan_id, kind, title, description, planned_start, planned_end, garage)
    values (t, 'MNT-' || to_char(now(), 'YY') || '-' || lpad(public.acct_next(t, 'MNT-' || to_char(now(), 'YY'))::text, 4, '0'), p_vehicle, p_plan, p_kind, trim(p_title), nullif(trim(p_description), ''), p_start, p_end, nullif(trim(p_garage), ''))
    returning id into id_;
  return id_;
end $$;

create function public.trp_maint_order_start(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.trp_maintenance_orders; v public.trp_vehicles;
begin
  perform public.trp_chk(2);
  select vehicle_id into strict o.vehicle_id from public.trp_maintenance_orders where id = p_id and tenant_id = t;
  select * into v from public.trp_vehicles where id = o.vehicle_id and tenant_id = t for update;     -- même verrou que les voyages
  select * into o from public.trp_maintenance_orders where id = p_id and tenant_id = t for update;
  if o.status <> 'planifie' then raise exception 'ordre déjà %', o.status; end if;
  if exists (select 1 from public.trp_trips where vehicle_id = v.id and tenant_id = t and status = 'en_cours') then raise exception 'véhicule en mission'; end if;
  if v.status = 'hors_service' then raise exception 'véhicule hors service'; end if;
  update public.trp_maintenance_orders set status = 'en_cours', started_at = now(), updated_at = now() where id = p_id;
  update public.trp_vehicles set status = 'maintenance' where id = v.id;
exception when no_data_found then raise exception 'ordre introuvable';
end $$;

create function public.trp_maint_order_close(p_id uuid, p_odometer integer, p_labor numeric, p_parts numeric, p_invoice_ref text default null, p_no_invoice_reason text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.trp_maintenance_orders; v public.trp_vehicles; p public.trp_maintenance_plans; ref text := nullif(trim(p_invoice_ref), ''); why text := nullif(trim(p_no_invoice_reason), ''); total numeric := coalesce(p_labor, 0) + coalesce(p_parts, 0); cur int;
begin
  perform public.trp_chk(2);
  select vehicle_id into o.vehicle_id from public.trp_maintenance_orders where id = p_id and tenant_id = t;
  if not found then raise exception 'ordre introuvable'; end if;
  select * into v from public.trp_vehicles where id = o.vehicle_id and tenant_id = t for update;
  select * into o from public.trp_maintenance_orders where id = p_id and tenant_id = t for update;
  if o.status <> 'en_cours' then raise exception 'ordre % : clôture impossible', o.status; end if;
  if coalesce(p_labor, 0) < 0 or coalesce(p_parts, 0) < 0 or coalesce(p_labor, 0) <> trunc(coalesce(p_labor, 0)) or coalesce(p_parts, 0) <> trunc(coalesce(p_parts, 0)) then raise exception 'coûts invalides (entiers positifs en F CFA)'; end if;
  if total > 0 and ref is null and (why is null or length(why) < 5) then raise exception 'facture ou motif d''absence (5 caractères min.) obligatoire'; end if;
  cur := greatest(coalesce(v.odometer_km, 0), coalesce((select max(odometer_km) from public.trp_expenses where vehicle_id = v.id and tenant_id = t and status = 'valide'), 0));
  if o.plan_id is not null then select * into p from public.trp_maintenance_plans where id = o.plan_id and tenant_id = t for update; end if;
  if p_odometer is null and (o.kind = 'preventif' and p.interval_km is not null) then raise exception 'kilométrage obligatoire pour ce plan'; end if;
  if p_odometer is not null and p_odometer < cur then raise exception 'kilométrage inférieur au dernier relevé (%)', cur; end if;
  update public.trp_maintenance_orders set status = 'termine', done_at = now(), odometer_km = p_odometer, labor_cost = coalesce(p_labor, 0), parts_cost = coalesce(p_parts, 0),
    invoice_ref = ref, no_invoice_reason = why, closed_by = auth.uid(), updated_at = now() where id = p_id;
  if total > 0 then
    insert into public.trp_costs(tenant_id, vehicle_id, cost_date, kind, amount, note, maintenance_order_id)
      values (t, v.id, current_date, case when o.kind = 'preventif' then 'entretien' else 'reparation' end, total, left('Ordre ' || o.number || ' ' || o.title, 300), p_id);
  end if;
  if o.plan_id is not null and o.kind = 'preventif' then
    update public.trp_maintenance_plans set last_done_date = current_date, last_done_km = coalesce(p_odometer, last_done_km), updated_at = now() where id = o.plan_id and tenant_id = t;
  end if;
  if p_odometer is not null and p_odometer > coalesce(v.odometer_km, 0) then update public.trp_vehicles set odometer_km = p_odometer where id = v.id; end if;
  if v.status = 'maintenance' and not exists (select 1 from public.trp_maintenance_orders where vehicle_id = v.id and tenant_id = t and status = 'en_cours' and id <> p_id) then
    update public.trp_vehicles set status = 'disponible' where id = v.id;
  end if;
end $$;

create function public.trp_maint_order_cancel(p_id uuid, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.trp_maintenance_orders; v public.trp_vehicles;
begin
  perform public.trp_chk(2);
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'motif d''annulation obligatoire (5 caractères min.)'; end if;
  select vehicle_id into o.vehicle_id from public.trp_maintenance_orders where id = p_id and tenant_id = t;
  if not found then raise exception 'ordre introuvable'; end if;
  select * into v from public.trp_vehicles where id = o.vehicle_id and tenant_id = t for update;
  select * into o from public.trp_maintenance_orders where id = p_id and tenant_id = t for update;
  if o.status not in ('planifie','en_cours') then raise exception 'ordre % : annulation impossible', o.status; end if;
  update public.trp_maintenance_orders set status = 'annule', cancel_reason = trim(p_reason), closed_by = auth.uid(), updated_at = now() where id = p_id;
  if o.status = 'en_cours' and v.status = 'maintenance' and not exists (select 1 from public.trp_maintenance_orders where vehicle_id = v.id and tenant_id = t and status = 'en_cours' and id <> p_id) then
    update public.trp_vehicles set status = 'disponible' where id = v.id;
  end if;
end $$;

-- ===================== Vues =====================
create view public.trp_maintenance_due with (security_invoker = true) as
with k as (
  select p.*, v.plate, greatest(v.odometer_km, (select max(e.odometer_km)::int from public.trp_expenses e where e.vehicle_id = v.id and e.tenant_id = v.tenant_id and e.status = 'valide')) as current_km
  from public.trp_maintenance_plans p join public.trp_vehicles v on v.id = p.vehicle_id where p.active and v.active),
r as (
  select k.*, k.last_done_km + k.interval_km as next_km, k.last_done_date + k.interval_days as next_date,
    k.last_done_km + k.interval_km - k.current_km as remaining_km, k.last_done_date + k.interval_days - current_date as remaining_days from k)
select r.id, r.tenant_id, r.vehicle_id, r.plate, r.name, r.interval_km, r.interval_days, r.current_km, r.next_km, r.next_date, r.remaining_km, r.remaining_days,
  case when r.remaining_km < 0 or r.remaining_days < 0 then 'depasse'
       when r.remaining_km <= r.warn_km or r.remaining_days <= r.warn_days then 'proche' else 'ok' end as due_status,
  exists (select 1 from public.trp_maintenance_orders o where o.plan_id = r.id and o.tenant_id = r.tenant_id and o.status in ('planifie','en_cours')) as has_open_order
from r;

create view public.trp_fleet_availability with (security_invoker = true) as
select v.id, v.tenant_id, v.plate, v.name, v.status,
  case when v.status = 'disponible' and ((v.insurance_expiry is not null and v.insurance_expiry < current_date) or (v.inspection_expiry is not null and v.inspection_expiry < current_date)) then 'bloque_documents' else v.status end as effective_status,
  (select count(*) from public.trp_maintenance_orders o where o.vehicle_id = v.id and o.tenant_id = v.tenant_id and o.status in ('planifie','en_cours')) as open_orders,
  (select min(o.planned_start) from public.trp_maintenance_orders o where o.vehicle_id = v.id and o.tenant_id = v.tenant_id and o.status = 'planifie') as next_planned,
  (select count(*) from public.trp_maintenance_due d where d.vehicle_id = v.id and d.due_status = 'depasse' and not d.has_open_order) as overdue_plans,
  (select count(*) from public.trp_maintenance_due d where d.vehicle_id = v.id and d.due_status = 'proche' and not d.has_open_order) as soon_plans,
  coalesce((select sum(greatest(0, least(coalesce(o.done_at, now())::date, current_date) - greatest(o.started_at::date, current_date - 29) + 1))
            from public.trp_maintenance_orders o where o.vehicle_id = v.id and o.tenant_id = v.tenant_id and o.status in ('en_cours','termine') and o.started_at::date <= current_date
              and coalesce(o.done_at, now())::date >= current_date - 29), 0) as downtime_days_30,
  coalesce((select sum(o.labor_cost + o.parts_cost) from public.trp_maintenance_orders o where o.vehicle_id = v.id and o.tenant_id = v.tenant_id and o.status = 'termine' and o.done_at >= now() - interval '12 months'), 0) as maint_cost_12m
from public.trp_vehicles v where v.active;

-- ===================== RLS, audit, droits =====================
do $$ declare t text; begin
  foreach t in array array['trp_maintenance_plans','trp_maintenance_orders'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, 'transport');
  end loop;
end $$;
create policy trp_maint_plans_s on public.trp_maintenance_plans for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_vehicle_in_scope(vehicle_id));
create policy trp_maint_orders_s on public.trp_maintenance_orders for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and (created_by = auth.uid() or public.trp_vehicle_in_scope(vehicle_id)));
grant select on public.trp_maintenance_due, public.trp_fleet_availability to authenticated;
revoke all on public.trp_maintenance_due, public.trp_fleet_availability from anon;
revoke truncate, references, trigger on public.trp_maintenance_due, public.trp_fleet_availability from authenticated;
revoke execute on function public.trp_maint_guard(), public.trp_trip_maint_guard(), public.trp_maint_plan_save(uuid,uuid,text,integer,integer,integer,integer,date,integer,boolean),
  public.trp_maint_order_open(uuid,text,text,text,uuid,date,date,text), public.trp_maint_order_start(uuid), public.trp_maint_order_close(uuid,integer,numeric,numeric,text,text), public.trp_maint_order_cancel(uuid,text) from public, anon;
grant execute on function public.trp_maint_plan_save(uuid,uuid,text,integer,integer,integer,integer,date,integer,boolean), public.trp_maint_order_open(uuid,text,text,text,uuid,date,date,text),
  public.trp_maint_order_start(uuid), public.trp_maint_order_close(uuid,integer,numeric,numeric,text,text), public.trp_maint_order_cancel(uuid,text) to authenticated;
revoke execute on function public.trp_maint_guard(), public.trp_trip_maint_guard() from authenticated;
-- J31 ODEF TRANSLOG : entrepôts logistiques, stock tracé (registre immuable), tournées de distribution et dernier kilomètre.
-- Indépendant du stock Matériaux (mat_*). Invariants : stock jamais négatif ; chargé = livré + retourné ; un arrêt livré ou en échec est figé.

create table public.trp_warehouses (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (code = upper(code) and length(code) between 2 and 20),
  name text not null check (length(name) between 2 and 120),
  kind text not null default 'propre' check (kind in ('propre','loue','client','partenaire')),
  city text check (length(city) <= 80), address text check (length(address) <= 200),
  lat numeric(9,6) check (lat between -90 and 90), lng numeric(9,6) check (lng between -180 and 180),
  active boolean not null default true,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, code), unique (id, tenant_id),
  check ((lat is null) = (lng is null))
);
create table public.trp_wh_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  ref text not null check (length(ref) between 1 and 40), name text not null check (length(name) between 2 and 160),
  unit text not null default 'u' check (length(unit) between 1 and 12),
  customer_id uuid references public.parties(id), active boolean not null default true,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id)
);
create unique index trp_wh_items_ref_uq on public.trp_wh_items (tenant_id, lower(ref));

create table public.trp_wh_stock (
  tenant_id uuid not null, warehouse_id uuid not null, item_id uuid not null,
  qty numeric(14,3) not null default 0 check (qty >= 0), updated_at timestamptz not null default now(),
  primary key (warehouse_id, item_id),
  foreign key (warehouse_id, tenant_id) references public.trp_warehouses(id, tenant_id),
  foreign key (item_id, tenant_id) references public.trp_wh_items(id, tenant_id)
);
create table public.trp_wh_moves (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, warehouse_id uuid not null, item_id uuid not null,
  kind text not null check (kind in ('reception','inventaire','transfert_sortie','transfert_entree','chargement_tournee','retour_tournee')),
  qty numeric(14,3) not null check (qty <> 0), qty_after numeric(14,3) not null check (qty_after >= 0),
  doc_ref text check (length(doc_ref) <= 60), note text check (length(note) <= 300),
  ref_type text check (ref_type in ('tournee','transfert')), ref_id uuid,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (warehouse_id, tenant_id) references public.trp_warehouses(id, tenant_id),
  foreign key (item_id, tenant_id) references public.trp_wh_items(id, tenant_id)
);
create index on public.trp_wh_moves (tenant_id, warehouse_id, item_id, created_at);
create index on public.trp_wh_moves (ref_type, ref_id);

create table public.trp_tours (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  trip_id uuid not null, warehouse_id uuid not null,
  status text not null default 'preparee' check (status in ('preparee','chargee','en_cours','terminee','annulee')),
  loaded_at timestamptz, departed_at timestamptz, closed_at timestamptz, closed_by uuid, cancel_reason text check (length(cancel_reason) <= 300),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (trip_id),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  foreign key (warehouse_id, tenant_id) references public.trp_warehouses(id, tenant_id),
  check (status <> 'annulee' or length(trim(coalesce(cancel_reason, ''))) >= 5)
);
create table public.trp_stops (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, tour_id uuid not null, trip_id uuid not null, seq integer not null check (seq > 0),
  consignee text not null check (length(consignee) between 2 and 160), address text not null check (length(address) between 2 and 240),
  lat numeric(9,6) check (lat between -90 and 90), lng numeric(9,6) check (lng between -180 and 180),
  window_from time, window_to time,
  status text not null default 'a_livrer' check (status in ('a_livrer','livre','echec')),
  done_at timestamptz, receiver text check (length(receiver) <= 120),
  fail_reason text check (fail_reason in ('absent','adresse_introuvable','refus','acces_impossible','autre')), note text check (length(note) <= 300),
  done_by uuid,
  unique (id, tenant_id), unique (tour_id, seq),
  foreign key (tour_id, tenant_id) references public.trp_tours(id, tenant_id) on delete restrict,
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  check ((lat is null) = (lng is null)), check (window_to is null or window_from is null or window_to > window_from),
  check (status <> 'livre' or (done_at is not null and length(trim(coalesce(receiver, ''))) >= 3)),
  check (status <> 'echec' or (done_at is not null and fail_reason is not null))
);
create table public.trp_stop_lines (
  stop_id uuid not null, tenant_id uuid not null, item_id uuid not null,
  qty_planned numeric(14,3) not null check (qty_planned > 0), qty_delivered numeric(14,3) not null default 0 check (qty_delivered >= 0),
  primary key (stop_id, item_id), check (qty_delivered <= qty_planned),
  foreign key (stop_id, tenant_id) references public.trp_stops(id, tenant_id) on delete restrict,
  foreign key (item_id, tenant_id) references public.trp_wh_items(id, tenant_id)
);

-- Immuabilités
create function public.trp_wh_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'registre de stock immuable'; end $$;
create trigger trp_wh_moves_immutable before update or delete on public.trp_wh_moves for each row execute function public.trp_wh_immutable();
create function public.trp_tour_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'tournée non supprimable : annuler avec motif'; end if;
  if old.status in ('terminee','annulee') then raise exception 'tournée %: immuable', old.status; end if;
  return new;
end $$;
create trigger trp_tours_guard before update or delete on public.trp_tours for each row execute function public.trp_tour_guard();
create function public.trp_stop_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'arrêt non supprimable'; end if;
  if old.status <> 'a_livrer' then raise exception 'arrêt % : figé', old.status; end if;
  return new;
end $$;
create trigger trp_stops_guard before update or delete on public.trp_stops for each row execute function public.trp_stop_guard();
create function public.trp_stop_line_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'DELETE' then raise exception 'ligne non supprimable'; end if;
  if (select status from public.trp_stops where id = old.stop_id) <> 'a_livrer' then raise exception 'arrêt figé : ligne non modifiable'; end if;
  if new.item_id <> old.item_id or new.qty_planned <> old.qty_planned then raise exception 'quantité prévue non modifiable'; end if;
  return new;
end $$;
create trigger trp_stop_lines_guard before update or delete on public.trp_stop_lines for each row execute function public.trp_stop_line_guard();

-- Mouvement de stock atomique : la mise à jour conditionnelle verrouille la ligne et interdit tout stock négatif
create function public.trp_wh_post(p_tenant uuid, p_wh uuid, p_item uuid, p_kind text, p_qty numeric, p_ref_type text, p_ref_id uuid, p_doc text, p_note text) returns numeric
language plpgsql security definer set search_path = '' as $$
declare q numeric;
begin
  insert into public.trp_wh_stock(tenant_id, warehouse_id, item_id, qty) values (p_tenant, p_wh, p_item, 0) on conflict (warehouse_id, item_id) do nothing;
  update public.trp_wh_stock set qty = qty + p_qty, updated_at = now() where warehouse_id = p_wh and item_id = p_item and tenant_id = p_tenant and qty + p_qty >= 0 returning qty into q;
  if q is null then raise exception 'stock insuffisant'; end if;
  insert into public.trp_wh_moves(tenant_id, warehouse_id, item_id, kind, qty, qty_after, doc_ref, note, ref_type, ref_id) values (p_tenant, p_wh, p_item, p_kind, p_qty, q, p_doc, p_note, p_ref_type, p_ref_id);
  return q;
end $$;

-- ===================== RPC entrepôts =====================
create function public.trp_wh_save(p_id uuid, p_code text, p_name text, p_kind text, p_city text, p_address text, p_lat numeric, p_lng numeric, p_active boolean default true) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); id_ uuid;
begin
  perform public.trp_chk(2);
  if p_id is null then
    insert into public.trp_warehouses(tenant_id, code, name, kind, city, address, lat, lng, active) values (t, upper(trim(p_code)), trim(p_name), coalesce(p_kind, 'propre'), nullif(trim(p_city), ''), nullif(trim(p_address), ''), p_lat, p_lng, coalesce(p_active, true)) returning id into id_;
  else
    if coalesce(p_active, true) = false and exists (select 1 from public.trp_wh_stock where warehouse_id = p_id and tenant_id = t and qty > 0) then raise exception 'entrepôt non vide : transférer le stock avant désactivation'; end if;
    update public.trp_warehouses set code = upper(trim(p_code)), name = trim(p_name), kind = coalesce(p_kind, 'propre'), city = nullif(trim(p_city), ''), address = nullif(trim(p_address), ''), lat = p_lat, lng = p_lng, active = coalesce(p_active, true)
      where id = p_id and tenant_id = t returning id into id_;
    if id_ is null then raise exception 'entrepôt introuvable'; end if;
  end if;
  return id_;
end $$;
create function public.trp_wh_item_save(p_id uuid, p_ref text, p_name text, p_unit text, p_customer uuid, p_active boolean default true) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); id_ uuid;
begin
  perform public.trp_chk(2);
  if p_customer is not null and not exists (select 1 from public.parties where id = p_customer and tenant_id = t) then raise exception 'client introuvable'; end if;
  if p_id is null then
    insert into public.trp_wh_items(tenant_id, ref, name, unit, customer_id, active) values (t, trim(p_ref), trim(p_name), coalesce(nullif(trim(p_unit), ''), 'u'), p_customer, coalesce(p_active, true)) returning id into id_;
  else
    update public.trp_wh_items set ref = trim(p_ref), name = trim(p_name), unit = coalesce(nullif(trim(p_unit), ''), 'u'), customer_id = p_customer, active = coalesce(p_active, true) where id = p_id and tenant_id = t returning id into id_;
    if id_ is null then raise exception 'article introuvable'; end if;
  end if;
  return id_;
end $$;
create function public.trp_wh_receive(p_wh uuid, p_item uuid, p_qty numeric, p_doc_ref text, p_note text default null) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  perform public.trp_chk(2);
  if p_qty is null or p_qty <= 0 then raise exception 'quantité invalide'; end if;
  if length(trim(coalesce(p_doc_ref, ''))) < 2 then raise exception 'document de réception obligatoire'; end if;
  if not exists (select 1 from public.trp_warehouses where id = p_wh and tenant_id = t and active) then raise exception 'entrepôt introuvable ou inactif'; end if;
  if not exists (select 1 from public.trp_wh_items where id = p_item and tenant_id = t and active) then raise exception 'article introuvable ou inactif'; end if;
  return public.trp_wh_post(t, p_wh, p_item, 'reception', p_qty, null, null, trim(p_doc_ref), nullif(trim(p_note), ''));
end $$;
create function public.trp_wh_adjust(p_wh uuid, p_item uuid, p_new_qty numeric, p_reason text) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); cur numeric;
begin
  perform public.trp_chk(2);
  if p_new_qty is null or p_new_qty < 0 then raise exception 'quantité invalide'; end if;
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'motif d''inventaire obligatoire (5 caractères min.)'; end if;
  if not exists (select 1 from public.trp_warehouses where id = p_wh and tenant_id = t) or not exists (select 1 from public.trp_wh_items where id = p_item and tenant_id = t) then raise exception 'entrepôt ou article introuvable'; end if;
  insert into public.trp_wh_stock(tenant_id, warehouse_id, item_id, qty) values (t, p_wh, p_item, 0) on conflict (warehouse_id, item_id) do nothing;
  select qty into cur from public.trp_wh_stock where warehouse_id = p_wh and item_id = p_item for update;
  if cur = p_new_qty then raise exception 'aucun écart à enregistrer'; end if;
  return public.trp_wh_post(t, p_wh, p_item, 'inventaire', p_new_qty - cur, null, null, null, trim(p_reason));
end $$;
create function public.trp_wh_transfer(p_from uuid, p_to uuid, p_item uuid, p_qty numeric, p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tid uuid := gen_random_uuid();
begin
  perform public.trp_chk(2);
  if p_from = p_to then raise exception 'entrepôts identiques'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'quantité invalide'; end if;
  if (select count(*) from public.trp_warehouses where id in (p_from, p_to) and tenant_id = t and active) <> 2 then raise exception 'entrepôt introuvable ou inactif'; end if;
  if not exists (select 1 from public.trp_wh_items where id = p_item and tenant_id = t and active) then raise exception 'article introuvable ou inactif'; end if;
  perform public.trp_wh_post(t, p_from, p_item, 'transfert_sortie', -p_qty, 'transfert', tid, null, nullif(trim(p_note), ''));
  perform public.trp_wh_post(t, p_to, p_item, 'transfert_entree', p_qty, 'transfert', tid, null, nullif(trim(p_note), ''));
  return tid;
end $$;

-- ===================== RPC tournées / dernier kilomètre =====================
create function public.trp_tour_create(p_trip uuid, p_wh uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips; id_ uuid;
begin
  perform public.trp_chk(2);
  select * into tr from public.trp_trips where id = p_trip and tenant_id = t for update;
  if not found then raise exception 'voyage introuvable'; end if;
  if tr.status not in ('planifie','en_cours') then raise exception 'voyage % : tournée impossible', tr.status; end if;
  if not exists (select 1 from public.trp_warehouses where id = p_wh and tenant_id = t and active) then raise exception 'entrepôt introuvable ou inactif'; end if;
  if exists (select 1 from public.trp_tours where trip_id = p_trip) then raise exception 'ce voyage a déjà une tournée'; end if;
  insert into public.trp_tours(tenant_id, trip_id, warehouse_id) values (t, p_trip, p_wh) returning id into id_;
  return id_;
end $$;
create function public.trp_stop_add(p_tour uuid, p_consignee text, p_address text, p_lat numeric, p_lng numeric, p_from time, p_to time, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours; id_ uuid; l record;
begin
  perform public.trp_chk(2);
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if not found then raise exception 'tournée introuvable'; end if;
  if tour.status <> 'preparee' then raise exception 'tournée % : arrêts figés', tour.status; end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'au moins une ligne (article, quantité)'; end if;
  insert into public.trp_stops(tenant_id, tour_id, trip_id, seq, consignee, address, lat, lng, window_from, window_to)
    values (t, p_tour, tour.trip_id, coalesce((select max(seq) from public.trp_stops where tour_id = p_tour), 0) + 1, trim(p_consignee), trim(p_address), p_lat, p_lng, p_from, p_to) returning id into id_;
  for l in select * from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) loop
    if l.item is null or l.qty is null or l.qty <= 0 then raise exception 'ligne invalide'; end if;
    if not exists (select 1 from public.trp_wh_items where id = l.item and tenant_id = t and active) then raise exception 'article introuvable ou inactif'; end if;
    insert into public.trp_stop_lines(stop_id, tenant_id, item_id, qty_planned) values (id_, t, l.item, l.qty);   -- doublon d'article : clé primaire
  end loop;
  return id_;
end $$;
create function public.trp_tour_load(p_tour uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours; l record;
begin
  perform public.trp_chk(2);
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if not found then raise exception 'tournée introuvable'; end if;
  if tour.status <> 'preparee' then raise exception 'tournée déjà %', tour.status; end if;
  if not exists (select 1 from public.trp_stops where tour_id = p_tour) then raise exception 'aucun arrêt'; end if;
  for l in select sl.item_id, sum(sl.qty_planned) as q from public.trp_stop_lines sl join public.trp_stops s on s.id = sl.stop_id where s.tour_id = p_tour group by sl.item_id order by sl.item_id loop
    perform public.trp_wh_post(t, tour.warehouse_id, l.item_id, 'chargement_tournee', -l.q, 'tournee', p_tour, null, null);
  end loop;
  update public.trp_tours set status = 'chargee', loaded_at = now() where id = p_tour;
end $$;
create function public.trp_tour_depart(p_tour uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours; tr public.trp_trips;
begin
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t;
  if not found then raise exception 'tournée introuvable'; end if;
  tr := public.trp_trip_actor(tour.trip_id, array['en_cours']);
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if tour.status <> 'chargee' then raise exception 'tournée % : départ impossible', tour.status; end if;
  update public.trp_tours set status = 'en_cours', departed_at = now() where id = p_tour;
end $$;
create function public.trp_stop_deliver(p_stop uuid, p_lines jsonb, p_receiver text, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tour public.trp_tours; tr public.trp_trips; l record; q numeric;
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours']);
  select * into s from public.trp_stops where id = p_stop and tenant_id = t for update;
  select * into tour from public.trp_tours where id = s.tour_id for update;
  if tour.status <> 'en_cours' then raise exception 'tournée % : livraison impossible', tour.status; end if;
  if s.status <> 'a_livrer' then raise exception 'arrêt déjà %', s.status; end if;
  if length(trim(coalesce(p_receiver, ''))) < 3 then raise exception 'réceptionnaire obligatoire (3 caractères min.)'; end if;
  for l in select sl.item_id, sl.qty_planned from public.trp_stop_lines sl where sl.stop_id = p_stop order by sl.item_id loop
    q := case when p_lines is null then l.qty_planned else coalesce((select x.qty from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) where x.item = l.item_id), 0) end;
    if q < 0 or q > l.qty_planned then raise exception 'quantité livrée invalide (0 à la quantité prévue)'; end if;
    update public.trp_stop_lines set qty_delivered = q where stop_id = p_stop and item_id = l.item_id;
  end loop;
  if p_lines is not null and exists (select 1 from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) where not exists (select 1 from public.trp_stop_lines sl where sl.stop_id = p_stop and sl.item_id = x.item)) then raise exception 'article hors arrêt'; end if;
  if not exists (select 1 from public.trp_stop_lines where stop_id = p_stop and qty_delivered > 0) then raise exception 'aucune quantité livrée : déclarer un échec'; end if;
  update public.trp_stops set status = 'livre', done_at = now(), receiver = trim(p_receiver), note = nullif(trim(p_note), ''), done_by = auth.uid() where id = p_stop;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, receiver, note)
    values (s.trip_id, 'livraison', now(), 'manuel', false, trim(p_receiver), left('Arrêt ' || s.seq || ' · ' || s.consignee, 500));
end $$;
create function public.trp_stop_fail(p_stop uuid, p_reason text, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tour public.trp_tours; tr public.trp_trips;
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours']);
  select * into s from public.trp_stops where id = p_stop and tenant_id = t for update;
  select * into tour from public.trp_tours where id = s.tour_id for update;
  if tour.status <> 'en_cours' then raise exception 'tournée % : opération impossible', tour.status; end if;
  if s.status <> 'a_livrer' then raise exception 'arrêt déjà %', s.status; end if;
  if p_reason not in ('absent','adresse_introuvable','refus','acces_impossible','autre') then raise exception 'motif d''échec invalide'; end if;
  if p_reason = 'autre' and length(trim(coalesce(p_note, ''))) < 5 then raise exception 'précision obligatoire (5 caractères min.)'; end if;
  update public.trp_stops set status = 'echec', done_at = now(), fail_reason = p_reason, note = nullif(trim(p_note), ''), done_by = auth.uid() where id = p_stop;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, note) values (s.trip_id, 'incident', now(), 'manuel', false, left('Échec arrêt ' || s.seq || ' (' || p_reason || ') · ' || s.consignee, 500));
end $$;
-- Retour au dépôt de tout ce qui n'a pas été livré (calculé par le serveur)
create function public.trp_tour_return(p_tour uuid, p_wh uuid, p_t uuid) returns void language plpgsql security definer set search_path = '' as $$
declare l record;
begin
  for l in select sl.item_id, sum(sl.qty_planned - sl.qty_delivered) as q from public.trp_stop_lines sl join public.trp_stops s on s.id = sl.stop_id where s.tour_id = p_tour group by sl.item_id having sum(sl.qty_planned - sl.qty_delivered) > 0 order by sl.item_id loop
    perform public.trp_wh_post(p_t, p_wh, l.item_id, 'retour_tournee', l.q, 'tournee', p_tour, null, null);
  end loop;
end $$;
create function public.trp_tour_close(p_tour uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours;
begin
  perform public.trp_chk(2);
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if not found then raise exception 'tournée introuvable'; end if;
  if tour.status <> 'en_cours' then raise exception 'tournée % : clôture impossible', tour.status; end if;
  if exists (select 1 from public.trp_stops where tour_id = p_tour and status = 'a_livrer') then raise exception 'arrêts restant à traiter'; end if;
  perform public.trp_tour_return(p_tour, tour.warehouse_id, t);
  update public.trp_tours set status = 'terminee', closed_at = now(), closed_by = auth.uid() where id = p_tour;
end $$;
create function public.trp_tour_cancel(p_tour uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours;
begin
  perform public.trp_chk(2);
  if length(trim(coalesce(p_reason, ''))) < 5 then raise exception 'motif d''annulation obligatoire (5 caractères min.)'; end if;
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if not found then raise exception 'tournée introuvable'; end if;
  if tour.status in ('terminee','annulee') then raise exception 'tournée déjà %', tour.status; end if;
  if exists (select 1 from public.trp_stops where tour_id = p_tour and status <> 'a_livrer') then raise exception 'des arrêts sont traités : clôturer la tournée'; end if;
  if tour.status in ('chargee','en_cours') then perform public.trp_tour_return(p_tour, tour.warehouse_id, t); end if;
  update public.trp_tours set status = 'annulee', cancel_reason = trim(p_reason), closed_at = now(), closed_by = auth.uid() where id = p_tour;
end $$;

-- ===================== Vues =====================
create view public.trp_wh_stock_view with (security_invoker = true) as
select s.tenant_id, s.warehouse_id, w.code as warehouse_code, w.name as warehouse_name, s.item_id, i.ref, i.name as item_name, i.unit, s.qty, s.updated_at
from public.trp_wh_stock s join public.trp_warehouses w on w.id = s.warehouse_id join public.trp_wh_items i on i.id = s.item_id;
-- Contrôle d'intégrité : le stock doit toujours égaler la somme du registre (toute ligne retournée est une anomalie)
create view public.trp_wh_balance_check with (security_invoker = true) as
select s.warehouse_id, s.item_id, s.qty as stock, coalesce(m.total, 0) as ledger from public.trp_wh_stock s
left join (select warehouse_id, item_id, sum(qty) as total from public.trp_wh_moves group by warehouse_id, item_id) m on m.warehouse_id = s.warehouse_id and m.item_id = s.item_id
where s.qty <> coalesce(m.total, 0);
create view public.trp_tour_summary with (security_invoker = true) as
select t.id, t.tenant_id, t.trip_id, tr.number as trip_number, t.warehouse_id, w.code as warehouse_code, t.status, t.loaded_at, t.departed_at, t.closed_at,
  (select count(*) from public.trp_stops s where s.tour_id = t.id) as stops,
  (select count(*) from public.trp_stops s where s.tour_id = t.id and s.status = 'livre') as delivered_stops,
  (select count(*) from public.trp_stops s where s.tour_id = t.id and s.status = 'echec') as failed_stops,
  (select count(*) from public.trp_stops s where s.tour_id = t.id and s.status = 'a_livrer') as pending_stops,
  (select count(*) from public.trp_stops s where s.tour_id = t.id and s.status = 'livre' and s.window_to is not null and (s.done_at at time zone 'UTC')::time > s.window_to) as late_stops,
  coalesce((select sum(sl.qty_planned) from public.trp_stop_lines sl join public.trp_stops s on s.id = sl.stop_id where s.tour_id = t.id), 0) as planned_qty,
  coalesce((select sum(sl.qty_delivered) from public.trp_stop_lines sl join public.trp_stops s on s.id = sl.stop_id where s.tour_id = t.id), 0) as delivered_qty,
  coalesce((select sum(m.qty) from public.trp_wh_moves m where m.ref_type = 'tournee' and m.ref_id = t.id and m.kind = 'retour_tournee'), 0) as returned_qty
from public.trp_tours t join public.trp_trips tr on tr.id = t.trip_id join public.trp_warehouses w on w.id = t.warehouse_id;

-- ===================== RLS, audit, droits =====================
do $$ declare t text; begin
  foreach t in array array['trp_warehouses','trp_wh_items','trp_wh_stock','trp_wh_moves','trp_tours','trp_stops','trp_stop_lines'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
  end loop;
  foreach t in array array['trp_warehouses','trp_wh_items','trp_wh_moves','trp_tours','trp_stops'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, 'transport');
  end loop;
end $$;
create policy trp_warehouses_s on public.trp_warehouses for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport'));
create policy trp_wh_items_s on public.trp_wh_items for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport'));
create policy trp_wh_stock_s on public.trp_wh_stock for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.scope_all());
create policy trp_wh_moves_s on public.trp_wh_moves for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.scope_all());
create policy trp_tours_s on public.trp_tours for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_stops_s on public.trp_stops for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_stop_lines_s on public.trp_stop_lines for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport')
  and exists (select 1 from public.trp_stops s where s.id = stop_id and public.trp_in_scope(s.trip_id)));
grant select on public.trp_wh_stock_view, public.trp_wh_balance_check, public.trp_tour_summary to authenticated;
revoke all on public.trp_wh_stock_view, public.trp_wh_balance_check, public.trp_tour_summary from anon;
revoke truncate, references, trigger on public.trp_wh_stock_view, public.trp_wh_balance_check, public.trp_tour_summary from authenticated;

revoke execute on function public.trp_wh_immutable(), public.trp_tour_guard(), public.trp_stop_guard(), public.trp_stop_line_guard(),
  public.trp_wh_post(uuid,uuid,uuid,text,numeric,text,uuid,text,text), public.trp_tour_return(uuid,uuid,uuid),
  public.trp_wh_save(uuid,text,text,text,text,text,numeric,numeric,boolean), public.trp_wh_item_save(uuid,text,text,text,uuid,boolean),
  public.trp_wh_receive(uuid,uuid,numeric,text,text), public.trp_wh_adjust(uuid,uuid,numeric,text), public.trp_wh_transfer(uuid,uuid,uuid,numeric,text),
  public.trp_tour_create(uuid,uuid), public.trp_stop_add(uuid,text,text,numeric,numeric,time,time,jsonb), public.trp_tour_load(uuid), public.trp_tour_depart(uuid),
  public.trp_stop_deliver(uuid,jsonb,text,text), public.trp_stop_fail(uuid,text,text), public.trp_tour_close(uuid), public.trp_tour_cancel(uuid,text) from public, anon;
grant execute on function public.trp_wh_save(uuid,text,text,text,text,text,numeric,numeric,boolean), public.trp_wh_item_save(uuid,text,text,text,uuid,boolean),
  public.trp_wh_receive(uuid,uuid,numeric,text,text), public.trp_wh_adjust(uuid,uuid,numeric,text), public.trp_wh_transfer(uuid,uuid,uuid,numeric,text),
  public.trp_tour_create(uuid,uuid), public.trp_stop_add(uuid,text,text,numeric,numeric,time,time,jsonb), public.trp_tour_load(uuid), public.trp_tour_depart(uuid),
  public.trp_stop_deliver(uuid,jsonb,text,text), public.trp_stop_fail(uuid,text,text), public.trp_tour_close(uuid), public.trp_tour_cancel(uuid,text) to authenticated;
revoke execute on function public.trp_wh_immutable(), public.trp_tour_guard(), public.trp_stop_guard(), public.trp_stop_line_guard(),
  public.trp_wh_post(uuid,uuid,uuid,text,numeric,text,uuid,text,text), public.trp_tour_return(uuid,uuid,uuid) from authenticated;
-- J32 : application chauffeur — synchronisation hors ligne idempotente et preuves de livraison.
-- Les RPC de J31 acceptent l'heure réelle de l'action (saisie hors ligne) ; un registre d'opérations garantit un rejeu sans doublon.

-- ===================== Heure réelle des actions de tournée =====================
drop function public.trp_tour_depart(uuid);
drop function public.trp_stop_deliver(uuid, jsonb, text, text);
drop function public.trp_stop_fail(uuid, text, text);

create function public.trp_tour_depart(p_tour uuid, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours; tr public.trp_trips; at_ timestamptz := coalesce(p_at, now());
begin
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t;
  if not found then raise exception 'tournée introuvable'; end if;
  tr := public.trp_trip_actor(tour.trip_id, array['en_cours']);
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if tour.status <> 'chargee' then raise exception 'tournée % : départ impossible', tour.status; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if at_ < tour.loaded_at then at_ := tour.loaded_at; end if;
  update public.trp_tours set status = 'en_cours', departed_at = at_ where id = p_tour;
end $$;

create function public.trp_stop_deliver(p_stop uuid, p_lines jsonb, p_receiver text, p_note text default null, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tour public.trp_tours; tr public.trp_trips; l record; q numeric; at_ timestamptz := coalesce(p_at, now());
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours']);
  select * into s from public.trp_stops where id = p_stop and tenant_id = t for update;
  select * into tour from public.trp_tours where id = s.tour_id for update;
  if tour.status <> 'en_cours' then raise exception 'tournée % : livraison impossible', tour.status; end if;
  if s.status <> 'a_livrer' then raise exception 'arrêt déjà %', s.status; end if;
  if length(trim(coalesce(p_receiver, ''))) < 3 then raise exception 'réceptionnaire obligatoire (3 caractères min.)'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if at_ < tour.departed_at then at_ := tour.departed_at; end if;
  for l in select sl.item_id, sl.qty_planned from public.trp_stop_lines sl where sl.stop_id = p_stop order by sl.item_id loop
    q := case when p_lines is null then l.qty_planned else coalesce((select x.qty from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) where x.item = l.item_id), 0) end;
    if q < 0 or q > l.qty_planned then raise exception 'quantité livrée invalide (0 à la quantité prévue)'; end if;
    update public.trp_stop_lines set qty_delivered = q where stop_id = p_stop and item_id = l.item_id;
  end loop;
  if p_lines is not null and exists (select 1 from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) where not exists (select 1 from public.trp_stop_lines sl where sl.stop_id = p_stop and sl.item_id = x.item)) then raise exception 'article hors arrêt'; end if;
  if not exists (select 1 from public.trp_stop_lines where stop_id = p_stop and qty_delivered > 0) then raise exception 'aucune quantité livrée : déclarer un échec'; end if;
  update public.trp_stops set status = 'livre', done_at = at_, receiver = trim(p_receiver), note = nullif(trim(p_note), ''), done_by = auth.uid() where id = p_stop;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, receiver, note)
    values (s.trip_id, 'livraison', at_, 'manuel', false, trim(p_receiver), left('Arrêt ' || s.seq || ' · ' || s.consignee, 500));
end $$;

create function public.trp_stop_fail(p_stop uuid, p_reason text, p_note text default null, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tour public.trp_tours; tr public.trp_trips; at_ timestamptz := coalesce(p_at, now());
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours']);
  select * into s from public.trp_stops where id = p_stop and tenant_id = t for update;
  select * into tour from public.trp_tours where id = s.tour_id for update;
  if tour.status <> 'en_cours' then raise exception 'tournée % : opération impossible', tour.status; end if;
  if s.status <> 'a_livrer' then raise exception 'arrêt déjà %', s.status; end if;
  if p_reason not in ('absent','adresse_introuvable','refus','acces_impossible','autre') then raise exception 'motif d''échec invalide'; end if;
  if p_reason = 'autre' and length(trim(coalesce(p_note, ''))) < 5 then raise exception 'précision obligatoire (5 caractères min.)'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if at_ < tour.departed_at then at_ := tour.departed_at; end if;
  update public.trp_stops set status = 'echec', done_at = at_, fail_reason = p_reason, note = nullif(trim(p_note), ''), done_by = auth.uid() where id = p_stop;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, note) values (s.trip_id, 'incident', at_, 'manuel', false, left('Échec arrêt ' || s.seq || ' (' || p_reason || ') · ' || s.consignee, 500));
end $$;

-- ===================== Preuves de livraison =====================
create table public.trp_proofs (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, trip_id uuid not null, stop_id uuid not null,
  kind text not null check (kind in ('photo','signature')),
  mime text not null check (mime in ('image/jpeg','image/png','image/webp')),
  size_bytes integer not null check (size_bytes between 1 and 400000),
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  data bytea not null,
  taken_at timestamptz not null,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (stop_id, tenant_id) references public.trp_stops(id, tenant_id) on delete restrict,
  unique (stop_id, sha256)
);
create index on public.trp_proofs (tenant_id, stop_id);
create function public.trp_proofs_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'preuve immuable'; end $$;
create trigger trp_proofs_immutable before update or delete on public.trp_proofs for each row execute function public.trp_proofs_immutable();

create function public.trp_proof_add(p_stop uuid, p_kind text, p_mime text, p_data text, p_sha256 text, p_at timestamptz default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tr public.trp_trips; raw bytea; id_ uuid; at_ timestamptz := coalesce(p_at, now());
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours','livre']);
  if p_kind not in ('photo','signature') then raise exception 'type de preuve invalide'; end if;
  if length(coalesce(p_data, '')) > 560000 then raise exception 'preuve trop volumineuse (400 Ko max)'; end if;
  begin raw := decode(p_data, 'base64'); exception when others then raise exception 'données de preuve illisibles'; end;
  if raw is null or length(raw) = 0 or length(raw) > 400000 then raise exception 'preuve vide ou trop volumineuse (400 Ko max)'; end if;
  if encode(sha256(raw), 'hex') <> lower(coalesce(p_sha256, '')) then raise exception 'empreinte de preuve incorrecte'; end if;
  if not ((p_mime = 'image/jpeg' and substring(raw from 1 for 3) = '\xffd8ff'::bytea)
       or (p_mime = 'image/png' and substring(raw from 1 for 4) = '\x89504e47'::bytea)
       or (p_mime = 'image/webp' and substring(raw from 1 for 4) = '\x52494646'::bytea and substring(raw from 9 for 4) = '\x57454250'::bytea)) then
    raise exception 'format de preuve invalide'; end if;
  if (select count(*) from public.trp_proofs where stop_id = p_stop) >= 6 then raise exception 'six preuves maximum par arrêt'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  insert into public.trp_proofs(tenant_id, trip_id, stop_id, kind, mime, size_bytes, sha256, data, taken_at)
    values (t, s.trip_id, p_stop, p_kind, p_mime, length(raw), lower(p_sha256), raw, at_) returning id into id_;
  return id_;
end $$;

create function public.trp_proof_get(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare p public.trp_proofs;
begin
  if auth.uid() is null or not public.has_module('transport') then raise exception 'droit insuffisant'; end if;
  select * into p from public.trp_proofs where id = p_id and tenant_id = public.auth_tenant();
  if not found or not public.trp_in_scope(p.trip_id) then raise exception 'preuve introuvable'; end if;
  return encode(p.data, 'base64');
end $$;

-- ===================== Registre de synchronisation =====================
create table public.trp_sync_ops (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, op_id uuid not null,
  kind text not null, status text not null check (status in ('applied','rejected')), error text check (length(error) <= 300),
  client_at timestamptz, received_at timestamptz not null default now(), actor uuid default auth.uid(), device text check (length(device) <= 80),
  unique (tenant_id, op_id)
);
create index on public.trp_sync_ops (tenant_id, actor, received_at desc);
create trigger trp_sync_ops_immutable before update or delete on public.trp_sync_ops for each row execute function public.trp_proofs_immutable();

-- Applique un lot d'opérations dans l'ordre. Chaque opération est isolée (sous-transaction) et enregistrée une seule fois.
-- Un rejeu du même op_id ne ré-exécute rien et renvoie le résultat d'origine.
create function public.trp_sync_apply(p_ops jsonb, p_device text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o jsonb; opid uuid; k text; res jsonb := '[]'::jsonb; prev public.trp_sync_ops; err text; cat timestamptz;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  if jsonb_typeof(p_ops) <> 'array' then raise exception 'lot invalide'; end if;
  if jsonb_array_length(p_ops) > 200 then raise exception '200 opérations maximum par lot'; end if;
  -- verrous pris dans un ordre stable : deux lots identiques simultanés ne s'interbloquent pas et ne s'appliquent qu'une fois
  perform pg_advisory_xact_lock(hashtextextended(t::text || (x ->> 'op_id'), 32))
    from (select x from jsonb_array_elements(p_ops) x where x ->> 'op_id' ~ '^[0-9a-f-]{36}$' order by x ->> 'op_id') s;
  for o in select * from jsonb_array_elements(p_ops) loop
    begin opid := (o ->> 'op_id')::uuid; exception when others then raise exception 'identifiant d''opération invalide'; end;
    k := o ->> 'kind';
    select * into prev from public.trp_sync_ops where tenant_id = t and op_id = opid;
    if found then
      res := res || jsonb_build_object('op_id', opid, 'status', prev.status, 'error', prev.error, 'duplicate', true);
      continue;
    end if;
    err := null;
    begin
      cat := nullif(o ->> 'client_at', '')::timestamptz;
      if k = 'trip_start' then perform public.trp_start_trip((o ->> 'trip')::uuid);
      elsif k = 'position' then perform public.trp_position_report((o ->> 'trip')::uuid, (o ->> 'lat')::numeric, (o ->> 'lng')::numeric, cat, 'navigateur', (o ->> 'accuracy')::numeric, (o ->> 'speed')::numeric, (o ->> 'heading')::integer);
      elsif k = 'event' then perform public.trp_trip_event_add((o ->> 'trip')::uuid, o ->> 'event_kind', o ->> 'note', o ->> 'receiver', cat, (o ->> 'lat')::numeric, (o ->> 'lng')::numeric, (o ->> 'accuracy')::numeric);
      elsif k = 'depart' then perform public.trp_tour_depart((o ->> 'tour')::uuid, cat);
      elsif k = 'deliver' then perform public.trp_stop_deliver((o ->> 'stop')::uuid, o -> 'lines', o ->> 'receiver', o ->> 'note', cat);
      elsif k = 'fail' then perform public.trp_stop_fail((o ->> 'stop')::uuid, o ->> 'reason', o ->> 'note', cat);
      elsif k = 'proof' then perform public.trp_proof_add((o ->> 'stop')::uuid, o ->> 'proof_kind', o ->> 'mime', o ->> 'data', o ->> 'sha256', cat);
      else raise exception 'type d''opération inconnu';
      end if;
    exception
      when deadlock_detected or serialization_failure or lock_not_available then raise;   -- transitoire : le client rejoue le lot
      when others then err := left(sqlerrm, 300);
    end;
    insert into public.trp_sync_ops(tenant_id, op_id, kind, status, error, client_at, device)
      values (t, opid, left(coalesce(k, '?'), 30), case when err is null then 'applied' else 'rejected' end, err, cat, left(p_device, 80));
    res := res || jsonb_build_object('op_id', opid, 'status', case when err is null then 'applied' else 'rejected' end, 'error', err, 'duplicate', false);
  end loop;
  return jsonb_build_object('server_time', now(), 'results', res);
end $$;

create function public.trp_server_time() returns timestamptz language sql stable security definer set search_path = '' as $$ select now() $$;

-- ===================== Droits =====================
alter table public.trp_proofs enable row level security;
alter table public.trp_sync_ops enable row level security;
revoke all on public.trp_proofs, public.trp_sync_ops from anon;
revoke all on public.trp_proofs, public.trp_sync_ops from authenticated;
grant select (id, tenant_id, trip_id, stop_id, kind, mime, size_bytes, sha256, taken_at, created_by, created_at) on public.trp_proofs to authenticated;
grant select on public.trp_sync_ops to authenticated;
create policy trp_proofs_s on public.trp_proofs for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_sync_ops_s on public.trp_sync_ops for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and (actor = auth.uid() or (public.auth_rank() >= 2 and public.scope_all())));
create trigger audit_trp_proofs after insert on public.trp_proofs for each row execute function public.audit_row('transport');

revoke execute on function public.trp_tour_depart(uuid, timestamptz), public.trp_stop_deliver(uuid, jsonb, text, text, timestamptz), public.trp_stop_fail(uuid, text, text, timestamptz),
  public.trp_proof_add(uuid, text, text, text, text, timestamptz), public.trp_proof_get(uuid), public.trp_sync_apply(jsonb, text), public.trp_server_time(),
  public.trp_proofs_immutable() from public, anon;
grant execute on function public.trp_tour_depart(uuid, timestamptz), public.trp_stop_deliver(uuid, jsonb, text, text, timestamptz), public.trp_stop_fail(uuid, text, text, timestamptz),
  public.trp_proof_add(uuid, text, text, text, text, timestamptz), public.trp_proof_get(uuid), public.trp_sync_apply(jsonb, text), public.trp_server_time() to authenticated;
revoke execute on function public.trp_proofs_immutable() from authenticated;
-- J33 : interconnexion des pôles — cohérence voyage/tournée/coûts, Matériaux → Transport, vue consolidée chantier.

-- ===================== 1. Cohérence Transport =====================
-- Un voyage ne se termine ni ne s'annule tant que sa tournée n'est pas clôturée/annulée (sinon stock sorti jamais restitué).
-- Les coûts carburant/péages/frais proviennent uniquement des dépenses validées (J29) : les paramètres p_fuel/p_other sont conservés pour compatibilité mais ignorés.
create or replace function public.trp_complete_trip(p_id uuid, p_km numeric, p_fuel numeric, p_other numeric) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips; v_bl text; yy text := to_char(now(), 'YY');
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status = 'en_cours' for update;
  if not found then raise exception 'voyage non en cours'; end if;
  if exists (select 1 from public.trp_tours where trip_id = p_id and status not in ('terminee', 'annulee')) then raise exception 'tournée non clôturée : clôturer ou annuler la tournée avant de terminer le voyage'; end if;
  if p_km is not null and p_km < 0 then raise exception 'kilométrage invalide'; end if;
  v_bl := 'BLT-' || yy || '-' || lpad(public.acct_next(t, 'BLT-' || yy)::text, 4, '0');
  update public.trp_trips set status = 'livre', delivered_at = now(), delivery_number = v_bl, km = coalesce(p_km, km) where id = p_id;
  update public.trp_vehicles set status = 'disponible' where id = tr.vehicle_id and status = 'en_mission';
  if tr.customer_id is null then
    perform public.ops_internal_charge(t, tr.project_id, 'transport', 'transport', 'Transport ' || tr.number || ' ' || tr.origin || ' → ' || tr.destination, tr.price, 'trp_trips', p_id);
  end if;
  return v_bl;
end $$;

create or replace function public.trp_cancel_trip(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips;
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status in ('planifie','en_cours') for update;
  if not found then raise exception 'voyage introuvable'; end if;
  if exists (select 1 from public.trp_tours where trip_id = p_id and status in ('chargee', 'en_cours')) then raise exception 'tournée chargée : annuler la tournée (retour du stock) avant d''annuler le voyage'; end if;
  update public.trp_tours set status = 'annulee', cancel_reason = 'Voyage annulé', closed_at = now(), closed_by = auth.uid() where trip_id = p_id and status = 'preparee';
  update public.trp_trips set status = 'annule' where id = p_id;
  update public.trp_vehicles set status = 'disponible' where id = tr.vehicle_id and status = 'en_mission';
end $$;

-- ===================== 2. Matériaux → Transport =====================
alter table public.trp_orders add column source_type text check (source_type in ('mat_sale'));
alter table public.trp_orders add column source_id uuid;
alter table public.trp_orders add check ((source_type is null) = (source_id is null));
create unique index trp_orders_source_uq on public.trp_orders (tenant_id, source_type, source_id) where source_id is not null and status not in ('refuse', 'annule');
grant select (source_type, source_id) on public.trp_orders to authenticated;

-- Demande de transport pour une vente de matériaux confirmée (livraison ou chantier interne). Idempotente.
create function public.ops_sale_request_transport(p_sale uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.mat_sales; o uuid; v_to text; v_n int; v_cust text; v_site text;
begin
  if auth.uid() is null or not public.has_module('materiaux', 'write') then raise exception 'droit insuffisant'; end if;
  select * into s from public.mat_sales where id = p_sale and tenant_id = t for update;
  if not found then raise exception 'vente introuvable'; end if;
  if s.channel not in ('livraison', 'chantier_interne') then raise exception 'vente au comptoir : pas de transport'; end if;
  if s.status <> 'confirme' then raise exception 'vente % : transport possible uniquement après confirmation, avant livraison', s.status; end if;
  select id into o from public.trp_orders where tenant_id = t and source_type = 'mat_sale' and source_id = p_sale and status not in ('refuse', 'annule');
  if found then return o; end if;
  if not public.has_module('transport') then raise exception 'module Transport non activé pour cette organisation'; end if;
  select name into v_cust from public.parties where id = s.customer_id and tenant_id = t;
  select site_address into v_site from public.btp_projects where id = s.project_id and tenant_id = t;
  v_to := left(coalesce(nullif(trim(s.delivery_address), ''), nullif(trim(v_site), ''), v_cust), 200);
  if length(coalesce(v_to, '')) < 2 then raise exception 'adresse de livraison requise'; end if;
  if s.customer_id is null and s.project_id is null then raise exception 'client ou chantier requis'; end if;
  select count(*) into v_n from public.mat_sale_lines where sale_id = p_sale;
  if v_n = 0 then raise exception 'vente sans ligne'; end if;
  perform set_config('trp.internal', '1', true);
  insert into public.trp_orders(tenant_id, channel, customer_id, project_id, shipper, consignee, cargo, instructions, source_type, source_id, created_by)
    values (t, 'pole', s.customer_id, s.project_id, 'Pôle Matériaux', v_to, left('Matériaux ' || s.number || ' (' || v_n || ' ligne' || case when v_n > 1 then 's' else '' end || ')', 200),
            left('Vente ' || s.number || coalesce(' — ' || s.notes, ''), 1000), 'mat_sale', p_sale, auth.uid())
    returning id into o;
  return o;
end $$;

-- État de livraison de ventes (lisible depuis Matériaux sans ouvrir l'accès aux tables Transport)
create function public.ops_sales_delivery(p_ids uuid[]) returns table (sale_id uuid, order_id uuid, order_number text, order_status text, trips integer, delivered_trips integer, last_delivered_at timestamptz, state text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('materiaux') then raise exception 'droit insuffisant'; end if;
  if cardinality(p_ids) > 200 then raise exception '200 ventes maximum'; end if;
  return query
  select s.id, o.id, o.number, o.status,
         coalesce(tt.n, 0)::int, coalesce(tt.livre, 0)::int, tt.last_at,
         case when o.id is null then 'aucune'
              when o.status in ('refuse', 'annule') then 'refusee'
              when coalesce(tt.n, 0) > 0 and tt.livre = tt.n then 'livree'
              when coalesce(tt.en_cours, 0) > 0 then 'en_cours'
              when coalesce(tt.n, 0) > 0 then 'planifiee'
              when o.status in ('demande', 'devis') then 'demandee'
              else 'confirmee' end
  from public.mat_sales s
  left join lateral (select x.* from public.trp_orders x where x.tenant_id = s.tenant_id and x.source_type = 'mat_sale' and x.source_id = s.id order by (x.status in ('refuse', 'annule')), x.created_at desc limit 1) o on true
  left join lateral (select count(*) filter (where tr.status <> 'annule') n, count(*) filter (where tr.status = 'livre') livre, count(*) filter (where tr.status = 'en_cours') en_cours, max(tr.delivered_at) last_at
                     from public.trp_trips tr where tr.order_id = o.id and tr.tenant_id = s.tenant_id) tt on true
  where s.id = any (p_ids) and s.tenant_id = public.auth_tenant();
end $$;

-- ===================== 3. Chantier : consolidation inter-pôles =====================
-- Chaque bloc n'est renvoyé que si l'appelant a accès au module concerné (moindre privilège).
create function public.ops_project_poles(p_project uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); p public.btp_projects; r jsonb;
begin
  if auth.uid() is null or not public.has_module('btp') then raise exception 'droit insuffisant'; end if;
  select * into p from public.btp_projects where id = p_project and tenant_id = t;
  if not found then raise exception 'chantier introuvable'; end if;
  r := jsonb_build_object('project', p.id, 'budget', p.budget,
    'origins', coalesce((select jsonb_agg(jsonb_build_object('origin', origin, 'amount', amount, 'unpaid', unpaid) order by amount desc)
       from (select case when supplier like 'Pôle %' then supplier else 'Direct / externe' end as origin, sum(amount) amount, sum(amount) filter (where not paid) unpaid
             from public.btp_expenses where project_id = p_project and tenant_id = t group by 1) x), '[]'::jsonb),
    'spent', coalesce((select sum(amount) from public.btp_expenses where project_id = p_project and tenant_id = t), 0));
  if public.has_module('transport') then
    r := r || jsonb_build_object('transport', (select jsonb_build_object('trips', count(*) filter (where status <> 'annule'), 'delivered', count(*) filter (where status = 'livre'),
        'in_progress', count(*) filter (where status = 'en_cours'), 'km', coalesce(sum(km) filter (where status = 'livre'), 0))
      from public.trp_trips where project_id = p_project and tenant_id = t),
      'transport_orders_open', (select count(*) from public.trp_orders where project_id = p_project and tenant_id = t and status in ('demande', 'devis', 'confirme', 'planifie')));
  end if;
  if public.has_module('materiaux') then
    r := r || jsonb_build_object('materiaux', (select jsonb_build_object('sales', count(*) filter (where status <> 'annule'), 'delivered', count(*) filter (where status = 'livre'),
        'to_deliver', count(*) filter (where status = 'confirme'))
      from public.mat_sales where project_id = p_project and tenant_id = t));
  end if;
  if public.has_module('engins') then
    r := r || jsonb_build_object('engins', (select jsonb_build_object('contracts', count(*) filter (where status <> 'annule'), 'active', count(*) filter (where status = 'actif'))
      from public.eng_contracts where project_id = p_project and tenant_id = t));
  end if;
  return r;
end $$;

-- ===================== Droits =====================
revoke execute on function public.ops_sale_request_transport(uuid), public.ops_sales_delivery(uuid[]), public.ops_project_poles(uuid) from public, anon;
grant execute on function public.ops_sale_request_transport(uuid), public.ops_sales_delivery(uuid[]), public.ops_project_poles(uuid) to authenticated;
-- J34 : facturation transport. Réutilise acct_invoices / acct_issue_invoice (écritures VE SYSCOHADA : 411/706/4431). Aucun compte nouveau.
create table public.trp_billing_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('facture','liberation')),
  invoice_id uuid, trip_ids uuid[] not null, order_id uuid,
  note text check (length(note) <= 300),
  actor uuid default auth.uid(), at timestamptz not null default now()
);
create index on public.trp_billing_events (tenant_id, at desc);
create index on public.trp_billing_events (invoice_id);
alter table public.trp_billing_events enable row level security;
create policy trp_billing_events_s on public.trp_billing_events for select to authenticated
  using (tenant_id = public.auth_tenant() and public.has_module('transport', 'read') and public.auth_rank() >= 2);
revoke all on public.trp_billing_events from public, anon, authenticated;
grant select on public.trp_billing_events to authenticated;
create function public.trp_billing_immutable() returns trigger language plpgsql as $$
begin raise exception 'journal de facturation immuable'; end $$;
create trigger trp_billing_events_imm before update or delete on public.trp_billing_events for each row execute function public.trp_billing_immutable();

-- Cœur : facture des voyages livrés (verrou, périmètre, prix > 0, un seul client)
create function public.trp_invoice_core(p_ids uuid[], p_order uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid(); v_vat numeric; n int; k int; v_cust uuid; v_proj uuid; np int; v_ref text;
begin
  if not public.acct_can('write') or not public.has_module('transport', 'write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if p_ids is null or cardinality(p_ids) not between 1 and 200 then raise exception 'sélection invalide : 1 à 200 voyages'; end if;
  perform 1 from public.trp_trips where id = any(p_ids) and tenant_id = t order by id for update;
  select count(*), count(distinct customer_id), min(customer_id::text)::uuid, count(distinct project_id), min(project_id::text)::uuid
    into n, k, v_cust, np, v_proj from public.trp_trips
   where id = any(p_ids) and tenant_id = t and status = 'livre' and invoice_id is null and customer_id is not null;
  if n = 0 or k <> 1 or n <> cardinality(p_ids) then raise exception 'sélection invalide : voyages livrés, non facturés, d''un seul client'; end if;
  if exists (select 1 from public.trp_trips where id = any(p_ids) and price <= 0) then raise exception 'prix à renseigner avant facturation'; end if;
  if np > 1 then v_proj := null; end if;
  select string_agg(distinct s.number, ', ') into v_ref from public.trp_trips tr join public.trp_orders o on o.id = tr.order_id
    join public.mat_sales s on s.id = o.source_id and o.source_type = 'mat_sale' where tr.id = any(p_ids);
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes)
  values (v_id, t, v_cust, 'transport', v_proj, current_date, left('Voyages transport' || coalesce(' — livraison vente ' || v_ref, ''), 1000));
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, left('Transport ' || number || ' du ' || to_char(trip_date, 'DD/MM/YYYY') || ' : ' || origin || ' → ' || destination || coalesce(' (' || cargo || ')', ''), 300),
         1, price, coalesce(v_vat, 18), '706'
  from public.trp_trips where id = any(p_ids) order by trip_date, number;
  update public.trp_trips set invoice_id = v_id where id = any(p_ids);
  insert into public.trp_billing_events (tenant_id, kind, invoice_id, trip_ids, order_id) values (t, 'facture', v_id, p_ids, p_order);
  return v_id;
end $$;

create or replace function public.trp_invoice_trips(p_ids uuid[]) returns uuid language sql security definer set search_path = '' as $$ select public.trp_invoice_core(p_ids, null) $$;

-- Facture tous les voyages d'une commande (tous livrés, aucun actif restant)
create function public.trp_invoice_order(p_order uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); ids uuid[]; v_inv uuid;
begin
  if not public.acct_can('write') or not public.has_module('transport', 'write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  perform 1 from public.trp_orders where id = p_order and tenant_id = t for update;
  if not found then raise exception 'commande introuvable'; end if;
  if exists (select 1 from public.trp_trips where order_id = p_order and tenant_id = t and status not in ('livre', 'annule')) then raise exception 'voyages non livrés : facturation impossible'; end if;
  select array_agg(id order by trip_date, number) into ids from public.trp_trips where order_id = p_order and tenant_id = t and status = 'livre' and invoice_id is null;
  if ids is null then raise exception 'rien à facturer'; end if;
  v_inv := public.trp_invoice_core(ids, p_order);
  return v_inv;
end $$;

-- File de facturation : voyages livrés non facturés, avec origine (vente Matériaux)
create view public.trp_billing_queue with (security_invoker = true) as
select tr.id as trip_id, tr.number, tr.trip_date, tr.customer_id, p.name as customer_name, tr.price, tr.origin, tr.destination, tr.cargo,
       tr.order_id, o.number as order_number, o.source_type, o.source_id, s.number as sale_number,
       (current_date - coalesce(tr.delivered_at::date, tr.trip_date)) as days_waiting
from public.trp_trips tr left join public.parties p on p.id = tr.customer_id
left join public.trp_orders o on o.id = tr.order_id
left join public.mat_sales s on o.source_type = 'mat_sale' and s.id = o.source_id
where tr.status = 'livre' and tr.invoice_id is null and tr.customer_id is not null;

-- Libération : brouillon supprimé ou facture annulée par avoir total → voyages refacturables
create function public.trp_billing_release() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_id uuid; ids uuid[];
begin
  if tg_op = 'DELETE' then
    if old.pole is distinct from 'transport' or old.doc_type <> 'facture' then return old; end if;
    v_id := old.id;
  else
    if new.doc_type <> 'facture' or new.pole is distinct from 'transport' or new.paid is not distinct from old.paid or new.status not in ('payee', 'payee_partielle') then return new; end if;
    if coalesce((select sum(a.total_ttc) from public.acct_invoices a where a.original_id = new.id and a.doc_type = 'avoir' and a.status = 'payee'), 0) < new.total_ttc then return new; end if;
    v_id := new.id;
  end if;
  select array_agg(id) into ids from public.trp_trips where invoice_id = v_id;
  if ids is not null then
    update public.trp_trips set invoice_id = null where invoice_id = v_id;
    insert into public.trp_billing_events (tenant_id, kind, invoice_id, trip_ids, note)
    select coalesce(old.tenant_id, new.tenant_id), 'liberation', v_id, ids, case when tg_op = 'DELETE' then 'brouillon supprimé' else 'avoir total' end;
  end if;
  return coalesce(new, old);
end $$;
create trigger trp_billing_release_d after delete on public.acct_invoices for each row execute function public.trp_billing_release();
create trigger trp_billing_release_u after update on public.acct_invoices for each row execute function public.trp_billing_release();

revoke execute on function public.trp_invoice_core(uuid[],uuid), public.trp_invoice_trips(uuid[]), public.trp_invoice_order(uuid), public.trp_billing_release(), public.trp_billing_immutable() from public, anon;
grant execute on function public.trp_invoice_trips(uuid[]), public.trp_invoice_order(uuid) to authenticated;
revoke all on public.trp_billing_queue from public, anon, authenticated;
grant select on public.trp_billing_queue to authenticated;
-- J35 : conformité routière (charge / PTAC, pesées, dérogations) et incidents. Aucune valeur réglementaire codée en dur :
-- limites par nombre d'essieux saisies par l'exploitant avec leur source (UEMOA/CEDEAO/pays), à valider.
alter table public.trp_vehicles add column tare_kg integer check (tare_kg > 0), add column gvw_max_kg integer check (gvw_max_kg > 0);
grant update (tare_kg, gvw_max_kg) on public.trp_vehicles to authenticated;
alter table public.trp_settings add column require_weighing boolean not null default false;

create table public.trp_axle_limits (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  axles smallint not null check (axles between 1 and 12), max_gvw_kg integer not null check (max_gvw_kg > 0),
  source text not null check (length(source) between 3 and 200),
  updated_by uuid default auth.uid(), updated_at timestamptz not null default now(), unique (tenant_id, axles)
);
create table public.trp_weighings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  trip_id uuid not null, vehicle_id uuid not null,
  kind text not null check (kind in ('chargement','pont_bascule')),
  gross_kg integer not null check (gross_kg > 0), tare_kg integer not null check (tare_kg >= 0), net_kg integer generated always as (gross_kg - tare_kg) stored,
  limit_kg integer, overload_kg integer not null default 0 check (overload_kg >= 0),
  ticket_no text check (length(ticket_no) <= 40), site text check (length(site) <= 120),
  weighed_at timestamptz not null default now(), recorded_by uuid default auth.uid(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id), foreign key (vehicle_id, tenant_id) references public.trp_vehicles(id, tenant_id),
  check (gross_kg > tare_kg)
);
create index on public.trp_weighings (trip_id, weighed_at desc);
create unique index on public.trp_weighings (tenant_id, ticket_no) where ticket_no is not null;
create table public.trp_overload_waivers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  weighing_id uuid not null unique references public.trp_weighings(id),
  reason text not null check (length(reason) between 10 and 500), granted_by uuid default auth.uid(), granted_at timestamptz not null default now()
);
create table public.trp_incidents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, kind text not null check (kind in ('accident','panne','vol','surcharge','infraction','litige','autre')),
  severity smallint not null default 1 check (severity between 1 and 4),
  trip_id uuid, vehicle_id uuid, driver_id uuid, occurred_at timestamptz not null default now(), location text check (length(location) <= 200),
  description text not null check (length(description) between 5 and 1000), estimated_cost numeric(15,0) check (estimated_cost >= 0),
  status text not null default 'ouvert' check (status in ('ouvert','en_analyse','clos')), closure_note text check (length(closure_note) <= 500), closed_at timestamptz,
  weighing_id uuid unique references public.trp_weighings(id),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), unique (id, tenant_id)
);
create index on public.trp_incidents (tenant_id, status, occurred_at desc);

-- Immuabilité
create function public.trp_conf_immutable() returns trigger language plpgsql as $$ begin raise exception 'enregistrement réglementaire immuable'; end $$;
create trigger trp_weighings_imm before update or delete on public.trp_weighings for each row execute function public.trp_conf_immutable();
create trigger trp_waivers_imm before update or delete on public.trp_overload_waivers for each row execute function public.trp_conf_immutable();

-- Limite effective d'un véhicule : la plus basse entre PTAC constructeur et limite légale par essieux
create function public.trp_vehicle_limit(p_vehicle uuid) returns integer language sql stable security definer set search_path = '' as $$
  select nullif(least(coalesce(v.gvw_max_kg, 2147483647), coalesce(l.max_gvw_kg, 2147483647)), 2147483647)
  from public.trp_vehicles v left join public.trp_axle_limits l on l.tenant_id = v.tenant_id and l.axles = v.axles
  where v.id = p_vehicle and v.tenant_id = public.auth_tenant() $$;

create function public.trp_axle_limit_set(p_axles int, p_max_kg int, p_source text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(3);
  insert into public.trp_axle_limits (axles, max_gvw_kg, source) values (p_axles, p_max_kg, p_source)
  on conflict (tenant_id, axles) do update set max_gvw_kg = excluded.max_gvw_kg, source = excluded.source, updated_by = auth.uid(), updated_at = now();
end $$;
create function public.trp_set_compliance(p_require_weighing boolean) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(3);
  insert into public.trp_settings (tenant_id, require_weighing) values (public.auth_tenant(), p_require_weighing)
  on conflict (tenant_id) do update set require_weighing = excluded.require_weighing, updated_by = auth.uid(), updated_at = now();
end $$;

-- Pesée : fige la limite applicable, calcule la surcharge, ouvre un incident si dépassement
create function public.trp_weigh(p_trip uuid, p_kind text, p_gross int, p_tare int default null, p_ticket text default null, p_site text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips; v public.trp_vehicles; v_lim int; v_tare int; v_over int; v_id uuid;
begin
  perform public.trp_chk(2);
  select * into tr from public.trp_trips where id = p_trip and tenant_id = t for update;
  if not found or tr.status in ('annule', 'livre') then raise exception 'voyage introuvable ou clos'; end if;
  select * into v from public.trp_vehicles where id = tr.vehicle_id and tenant_id = t;
  v_tare := coalesce(p_tare, v.tare_kg);
  if v_tare is null then raise exception 'tare inconnue : renseigner la tare du véhicule ou de la pesée'; end if;
  if p_gross <= v_tare then raise exception 'poids brut inférieur à la tare'; end if;
  v_lim := public.trp_vehicle_limit(tr.vehicle_id);
  v_over := case when v_lim is null then 0 else greatest(0, p_gross - v_lim) end;
  insert into public.trp_weighings (trip_id, vehicle_id, kind, gross_kg, tare_kg, limit_kg, overload_kg, ticket_no, site)
  values (p_trip, tr.vehicle_id, p_kind, p_gross, v_tare, v_lim, v_over, nullif(trim(p_ticket), ''), nullif(trim(p_site), '')) returning id into v_id;
  if v_over > 0 then
    insert into public.trp_incidents (kind, severity, trip_id, vehicle_id, driver_id, description, weighing_id, number)
    values ('surcharge', 3, p_trip, tr.vehicle_id, tr.driver_id, 'Surcharge de ' || v_over || ' kg (brut ' || p_gross || ' kg, limite ' || v_lim || ' kg)', v_id,
            'INC-' || to_char(now(), 'YYYY') || '-' || lpad(public.acct_next(t, 'INC-' || to_char(now(), 'YYYY'))::text, 5, '0'));
  end if;
  return v_id;
end $$;

create function public.trp_overload_waive(p_weighing uuid, p_reason text) returns void language plpgsql security definer set search_path = '' as $$
declare w public.trp_weighings;
begin
  perform public.trp_chk(3);
  select * into w from public.trp_weighings where id = p_weighing and tenant_id = public.auth_tenant();
  if not found or w.overload_kg = 0 then raise exception 'pesée sans surcharge'; end if;
  insert into public.trp_overload_waivers (weighing_id, reason) values (p_weighing, p_reason);
end $$;

-- Garde au démarrage : surcharge non dérogée ou pesée exigée
create function public.trp_trip_compliance_guard() returns trigger language plpgsql security definer set search_path = '' as $$
declare w public.trp_weighings;
begin
  if new.status <> 'en_cours' or old.status = 'en_cours' then return new; end if;
  select * into w from public.trp_weighings where trip_id = new.id order by weighed_at desc, id desc limit 1;
  if not found then
    if coalesce((select require_weighing from public.trp_settings where tenant_id = new.tenant_id), false) then raise exception 'pesée obligatoire avant départ'; end if;
    return new;
  end if;
  if w.overload_kg > 0 and not exists (select 1 from public.trp_overload_waivers where weighing_id = w.id) then
    raise exception 'surcharge de % kg : décharger ou obtenir une dérogation', w.overload_kg;
  end if;
  return new;
end $$;
create trigger trp_trips_compliance before update of status on public.trp_trips for each row execute function public.trp_trip_compliance_guard();

-- Incidents
create function public.trp_incident_open(p_kind text, p_severity int, p_description text, p_trip uuid default null, p_vehicle uuid default null, p_driver uuid default null,
  p_location text default null, p_cost numeric default null, p_at timestamptz default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid; tr public.trp_trips;
begin
  perform public.trp_chk(1);
  if p_trip is not null then
    select * into tr from public.trp_trips where id = p_trip and tenant_id = t;
    if not found then raise exception 'voyage introuvable'; end if;
    p_vehicle := coalesce(p_vehicle, tr.vehicle_id); p_driver := coalesce(p_driver, tr.driver_id);
  end if;
  insert into public.trp_incidents (kind, severity, trip_id, vehicle_id, driver_id, description, location, estimated_cost, occurred_at, number)
  values (p_kind, p_severity, p_trip, p_vehicle, p_driver, p_description, p_location, p_cost, least(coalesce(p_at, now()), now()),
          'INC-' || to_char(now(), 'YYYY') || '-' || lpad(public.acct_next(t, 'INC-' || to_char(now(), 'YYYY'))::text, 5, '0')) returning id into v_id;
  return v_id;
end $$;
create function public.trp_incident_status(p_id uuid, p_status text, p_note text default null) returns void language plpgsql security definer set search_path = '' as $$
declare i public.trp_incidents;
begin
  perform public.trp_chk(2);
  select * into i from public.trp_incidents where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found or i.status = 'clos' then raise exception 'incident introuvable ou clos'; end if;
  if p_status not in ('en_analyse', 'clos') or (p_status = 'clos' and length(trim(coalesce(p_note, ''))) < 5) then raise exception 'statut invalide ou motif de clôture manquant'; end if;
  update public.trp_incidents set status = p_status, closure_note = case when p_status = 'clos' then left(trim(p_note), 500) else closure_note end,
    closed_at = case when p_status = 'clos' then now() end where id = p_id;
end $$;

-- Synthèse conformité par véhicule
create view public.trp_compliance_view with (security_invoker = true) as
select v.id as vehicle_id, v.plate, v.axles, v.tare_kg, v.gvw_max_kg, public.trp_vehicle_limit(v.id) as limit_kg,
  (public.trp_vehicle_limit(v.id) is null) as limit_missing,
  (select count(*) from public.trp_incidents i where i.vehicle_id = v.id and i.status <> 'clos') as open_incidents,
  (select w.overload_kg from public.trp_weighings w where w.vehicle_id = v.id order by w.weighed_at desc, w.id desc limit 1) as last_overload_kg,
  (select count(*) from public.trp_weighings w where w.vehicle_id = v.id and w.overload_kg > 0 and w.weighed_at > now() - interval '90 days') as overloads_90d
from public.trp_vehicles v where v.active;

-- Audit, RLS, privilèges
do $$ declare x text; begin
  foreach x in array array['trp_axle_limits','trp_weighings','trp_overload_waivers','trp_incidents'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, 'transport');
    execute format('alter table public.%I enable row level security', x);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L, %L) and public.auth_rank() >= 2)', x || '_s', x, 'transport', 'read');
    execute format('revoke all on public.%I from public, anon, authenticated', x);
    execute format('grant select on public.%I to authenticated', x);
  end loop; end $$;
revoke all on public.trp_compliance_view from public, anon, authenticated;
grant select on public.trp_compliance_view to authenticated;
revoke execute on function public.trp_conf_immutable(), public.trp_trip_compliance_guard(), public.trp_vehicle_limit(uuid), public.trp_axle_limit_set(int,int,text), public.trp_set_compliance(boolean),
  public.trp_weigh(uuid,text,int,int,text,text), public.trp_overload_waive(uuid,text), public.trp_incident_open(text,int,text,uuid,uuid,uuid,text,numeric,timestamptz), public.trp_incident_status(uuid,text,text) from public, anon;
grant execute on function public.trp_vehicle_limit(uuid), public.trp_axle_limit_set(int,int,text), public.trp_set_compliance(boolean), public.trp_weigh(uuid,text,int,int,text,text), public.trp_overload_waive(uuid,text),
  public.trp_incident_open(text,int,text,uuid,uuid,uuid,text,numeric,timestamptz), public.trp_incident_status(uuid,text,text) to authenticated;
-- J36 : tarification contractuelle. Contrats clients versionnés, grilles par axe, minimum de perception, indexation carburant.
-- Aucun tarif ni indice préchargé : tout est saisi par l'exploitant, validé (admin/owner) avant usage.
create table public.trp_fuel_prices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  effective_date date not null, price numeric(8,2) not null check (price > 0), source text not null check (length(source) between 3 and 200),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), unique (tenant_id, effective_date)
);
create table public.trp_contracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid not null references public.parties(id), label text not null check (length(label) between 3 and 160),
  valid_from date not null, valid_to date not null, check (valid_to >= valid_from),
  fuel_base numeric(8,2) check (fuel_base > 0), fuel_share numeric(4,3) not null default 0 check (fuel_share between 0 and 1), check (fuel_share = 0 or fuel_base is not null),
  status text not null default 'brouillon' check (status in ('brouillon','actif','clos')), closure_note text check (length(closure_note) <= 500),
  activated_by uuid, activated_at timestamptz, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, number)
);
create index on public.trp_contracts (tenant_id, customer_id, status);
create table public.trp_rate_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  contract_id uuid not null, origin text check (length(origin) between 2 and 120), destination text check (length(destination) between 2 and 120),
  basis text not null check (basis in ('voyage','tonne','km','tonne_km')), unit_price numeric(15,2) not null check (unit_price > 0),
  min_charge numeric(15,0) not null default 0 check (min_charge >= 0), vehicle_kind text check (length(vehicle_kind) <= 40),
  foreign key (contract_id, tenant_id) references public.trp_contracts(id, tenant_id) on delete cascade
);
create index on public.trp_rate_lines (contract_id);
alter table public.trp_orders add column contract_id uuid, add column rate_line_id uuid, add column price_breakdown jsonb;
grant select (contract_id, rate_line_id, price_breakdown) on public.trp_orders to authenticated;

create function public.trp_tarif_immutable() returns trigger language plpgsql as $$ begin raise exception 'indice carburant immuable'; end $$;
create trigger trp_fuel_prices_imm before update or delete on public.trp_fuel_prices for each row execute function public.trp_tarif_immutable();
create function public.trp_rate_lock() returns trigger language plpgsql as $$
declare st text;
begin
  select status into st from public.trp_contracts where id = coalesce(new.contract_id, old.contract_id);
  if st is not null and st <> 'brouillon' then raise exception 'contrat % : grille verrouillée', st; end if;
  return coalesce(new, old);
end $$;
create trigger trp_rate_lock before insert or update or delete on public.trp_rate_lines for each row execute function public.trp_rate_lock();
create function public.trp_contract_lock() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    if old.status <> 'brouillon' then raise exception 'contrat non supprimable'; end if; return old;
  end if;
  if old.status = 'clos' then raise exception 'contrat clos'; end if;
  if old.status = 'actif' and (new.customer_id, new.valid_from, new.valid_to, new.fuel_base, new.fuel_share, new.label) is distinct from (old.customer_id, old.valid_from, old.valid_to, old.fuel_base, old.fuel_share, old.label) then
    raise exception 'contrat actif : conditions verrouillées (clore et recréer)'; end if;
  return new;
end $$;
create trigger trp_contract_lock before update or delete on public.trp_contracts for each row execute function public.trp_contract_lock();

-- Indice carburant (historique daté, jamais modifié)
create function public.trp_fuel_price_set(p_date date, p_price numeric, p_source text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(3);
  if p_date > current_date then raise exception 'date future refusée'; end if;
  insert into public.trp_fuel_prices (effective_date, price, source) values (p_date, p_price, p_source);
end $$;

-- Brouillons
create function public.trp_contract_save(p_id uuid, p_customer uuid, p_label text, p_from date, p_to date, p_fuel_base numeric default null, p_fuel_share numeric default 0) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := p_id;
begin
  perform public.trp_chk(2);
  if not exists (select 1 from public.parties where id = p_customer and tenant_id = t) then raise exception 'client introuvable'; end if;
  if v_id is null then
    insert into public.trp_contracts (customer_id, label, valid_from, valid_to, fuel_base, fuel_share) values (p_customer, p_label, p_from, p_to, p_fuel_base, coalesce(p_fuel_share, 0)) returning id into v_id;
  else
    update public.trp_contracts set customer_id = p_customer, label = p_label, valid_from = p_from, valid_to = p_to, fuel_base = p_fuel_base, fuel_share = coalesce(p_fuel_share, 0)
     where id = v_id and tenant_id = t and status = 'brouillon';
    if not found then raise exception 'contrat introuvable ou non modifiable'; end if;
  end if;
  return v_id;
end $$;
create function public.trp_rate_save(p_contract uuid, p_origin text, p_destination text, p_basis text, p_price numeric, p_min numeric default 0, p_kind text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.trp_chk(2);
  perform 1 from public.trp_contracts where id = p_contract and tenant_id = public.auth_tenant() and status = 'brouillon' for update;
  if not found then raise exception 'contrat introuvable ou non modifiable'; end if;
  insert into public.trp_rate_lines (contract_id, origin, destination, basis, unit_price, min_charge, vehicle_kind)
  values (p_contract, nullif(trim(p_origin), ''), nullif(trim(p_destination), ''), p_basis, p_price, coalesce(p_min, 0), nullif(trim(p_kind), '')) returning id into v_id;
  return v_id;
end $$;
create function public.trp_rate_delete(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  delete from public.trp_rate_lines where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'ligne introuvable'; end if;
end $$;

-- Validation : admin/owner, pas de chevauchement pour un même client
create function public.trp_contract_activate(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.trp_contracts; v_num text; yy text := to_char(now(), 'YY');
begin
  perform public.trp_chk(3);
  select * into c from public.trp_contracts where id = p_id and tenant_id = t for update;
  if not found or c.status <> 'brouillon' then raise exception 'contrat non activable'; end if;
  perform pg_advisory_xact_lock(hashtextextended(t::text || c.customer_id::text, 0));
  if not exists (select 1 from public.trp_rate_lines where contract_id = p_id) then raise exception 'grille vide'; end if;
  if c.fuel_share > 0 and not exists (select 1 from public.trp_fuel_prices where tenant_id = t) then raise exception 'indice carburant requis (indexation)'; end if;
  if exists (select 1 from public.trp_contracts where tenant_id = t and customer_id = c.customer_id and status = 'actif' and id <> p_id and daterange(valid_from, valid_to, '[]') && daterange(c.valid_from, c.valid_to, '[]')) then
    raise exception 'chevauchement avec un contrat actif du même client'; end if;
  v_num := 'CTT-' || yy || '-' || lpad(public.acct_next(t, 'CTT-' || yy)::text, 4, '0');
  update public.trp_contracts set status = 'actif', number = v_num, activated_by = auth.uid(), activated_at = now() where id = p_id;
  return v_num;
end $$;
create function public.trp_contract_close(p_id uuid, p_note text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(3);
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'motif obligatoire'; end if;
  update public.trp_contracts set status = 'clos', closure_note = left(trim(p_note), 500) where id = p_id and tenant_id = public.auth_tenant() and status = 'actif';
  if not found then raise exception 'contrat actif introuvable'; end if;
end $$;

-- Calcul (lecture seule) : meilleure ligne = origine/destination exactes puis jokers, type de véhicule en départage
create function public.trp_contract_quote(p_customer uuid, p_origin text, p_destination text, p_tonnes numeric default null, p_km numeric default null,
  p_on date default null, p_vehicle_kind text default null) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); d date := coalesce(p_on, current_date); c public.trp_contracts; l public.trp_rate_lines; v_base numeric; v_min boolean := false; v_fp numeric := 0; v_cur numeric; v_sur numeric := 0;
begin
  if t is null or not public.has_module('transport', 'read') or public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  select * into c from public.trp_contracts where tenant_id = t and customer_id = p_customer and status = 'actif' and d between valid_from and valid_to;
  if not found then raise exception 'aucun contrat actif pour ce client à cette date'; end if;
  select * into l from public.trp_rate_lines r where r.contract_id = c.id
    and (r.origin is null or lower(r.origin) = lower(trim(p_origin))) and (r.destination is null or lower(r.destination) = lower(trim(p_destination)))
    and (r.vehicle_kind is null or r.vehicle_kind = p_vehicle_kind)
  order by (r.origin is not null)::int + (r.destination is not null)::int desc, (r.vehicle_kind is not null) desc, r.id limit 1;
  if not found then raise exception 'aucune ligne tarifaire pour ce trajet'; end if;
  if l.basis in ('tonne', 'tonne_km') and coalesce(p_tonnes, 0) <= 0 then raise exception 'tonnage requis'; end if;
  if l.basis in ('km', 'tonne_km') and coalesce(p_km, 0) <= 0 then raise exception 'distance requise'; end if;
  v_base := l.unit_price * case l.basis when 'voyage' then 1 when 'tonne' then p_tonnes when 'km' then p_km else p_tonnes * p_km end;
  if v_base < l.min_charge then v_base := l.min_charge; v_min := true; end if;
  if c.fuel_share > 0 then
    select price into v_cur from public.trp_fuel_prices where tenant_id = t and effective_date <= d order by effective_date desc limit 1;
    if v_cur is null then raise exception 'indice carburant requis à cette date'; end if;
    v_fp := c.fuel_share * (v_cur - c.fuel_base) / c.fuel_base;
    v_sur := round(v_base * v_fp);
  end if;
  return jsonb_build_object('contract_id', c.id, 'contract', c.number, 'line_id', l.id, 'basis', l.basis, 'unit_price', l.unit_price, 'base', round(v_base), 'minimum_applied', v_min,
    'fuel_pct', round(v_fp * 100, 2), 'fuel_surcharge', v_sur, 'total', round(v_base) + v_sur);
end $$;

-- Chiffrage d'une commande depuis le contrat (statut devis ; la confirmation reste une décision humaine)
create function public.trp_order_price_from_contract(p_id uuid, p_km numeric default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.trp_orders; v_from text; v_to text; v_t numeric; v_q jsonb;
begin
  perform public.trp_chk(2);
  select * into o from public.trp_orders where id = p_id and tenant_id = t for update;
  if not found then raise exception 'commande introuvable'; end if;
  if o.status not in ('demande', 'devis') then raise exception 'commande déjà confirmée'; end if;
  if o.customer_id is null then raise exception 'client requis'; end if;
  v_from := coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'chargement' order by seq limit 1), o.shipper);
  v_to := coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'livraison' order by seq desc limit 1), o.consignee);
  v_t := case when o.weight_kg > 0 then o.weight_kg / 1000 when o.unit = 't' then o.qty end;
  v_q := public.trp_contract_quote(o.customer_id, v_from, v_to, v_t, coalesce(p_km, o.distance_km), current_date, o.vehicle_kind);
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'devis', price = (v_q->>'total')::numeric, distance_km = coalesce(p_km, distance_km), margin_pct = 0,
    contract_id = (v_q->>'contract_id')::uuid, rate_line_id = (v_q->>'line_id')::uuid, price_breakdown = v_q where id = p_id;
  return v_q;
end $$;

create view public.trp_contract_view with (security_invoker = true) as
select c.*, p.name as customer_name, (select count(*) from public.trp_rate_lines r where r.contract_id = c.id) as lines_count
from public.trp_contracts c join public.parties p on p.id = c.customer_id;

do $$ declare x text; begin
  foreach x in array array['trp_fuel_prices','trp_contracts','trp_rate_lines'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, 'transport');
    execute format('alter table public.%I enable row level security', x);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L, %L) and public.auth_rank() >= 2 and public.scope_all())', x || '_s', x, 'transport', 'read');
    execute format('revoke all on public.%I from public, anon, authenticated', x);
    execute format('grant select on public.%I to authenticated', x);
  end loop; end $$;
revoke all on public.trp_contract_view from public, anon, authenticated;
grant select on public.trp_contract_view to authenticated;
revoke execute on function public.trp_tarif_immutable(), public.trp_rate_lock(), public.trp_contract_lock(), public.trp_fuel_price_set(date,numeric,text), public.trp_contract_save(uuid,uuid,text,date,date,numeric,numeric),
  public.trp_rate_save(uuid,text,text,text,numeric,numeric,text), public.trp_rate_delete(uuid), public.trp_contract_activate(uuid), public.trp_contract_close(uuid,text),
  public.trp_contract_quote(uuid,text,text,numeric,numeric,date,text), public.trp_order_price_from_contract(uuid,numeric) from public, anon;
grant execute on function public.trp_fuel_price_set(date,numeric,text), public.trp_contract_save(uuid,uuid,text,date,date,numeric,numeric), public.trp_rate_save(uuid,text,text,text,numeric,numeric,text),
  public.trp_rate_delete(uuid), public.trp_contract_activate(uuid), public.trp_contract_close(uuid,text), public.trp_contract_quote(uuid,text,text,numeric,numeric,date,text),
  public.trp_order_price_from_contract(uuid,numeric) to authenticated;
-- J37 : transit & international. Dossier de transit par mission (import / export / transit), pièces exigées par type,
-- événements de frontière horodatés immuables, frais de douane/frontière. Aucune règle douanière codée en dur :
-- les types de pièces sont paramétrables (jeu de départ indicatif, à valider). Pas d'écriture comptable (débours : expert-comptable).
create table public.trp_transit_doc_types (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (code ~ '^[a-z0-9_]{2,30}$'), label text not null check (length(label) between 3 and 120),
  direction text not null default 'tous' check (direction in ('import','export','transit','tous')), required boolean not null default true, active boolean not null default true,
  unique (tenant_id, code), unique (id, tenant_id)
);
create table public.trp_transit_files (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid references public.parties(id), order_id uuid, trip_id uuid,
  direction text not null check (direction in ('import','export','transit')),
  origin_country text not null check (length(origin_country) between 2 and 60), destination_country text not null check (length(destination_country) between 2 and 60),
  border_post text check (length(border_post) <= 120), customs_office text check (length(customs_office) <= 120), regime text check (length(regime) <= 120),
  declaration_no text check (length(declaration_no) <= 60), manifest_no text check (length(manifest_no) <= 60),
  goods_desc text not null check (length(goods_desc) between 3 and 300), goods_value numeric(15,0) check (goods_value >= 0),
  status text not null default 'ouvert' check (status in ('ouvert','en_douane','dedouane','livre','clos','bloque','annule')), prev_status text,
  note text check (length(note) <= 500), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, number),
  foreign key (order_id, tenant_id) references public.trp_orders(id, tenant_id), foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id)
);
create unique index trp_transit_trip_uq on public.trp_transit_files (tenant_id, trip_id) where trip_id is not null and status <> 'annule';
create index on public.trp_transit_files (tenant_id, status, created_at desc);
create table public.trp_transit_docs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  file_id uuid not null, type_id uuid not null, reference text check (length(reference) <= 80), issued_on date, expires_on date,
  status text not null default 'attendu' check (status in ('attendu','recu','valide','rejete')), updated_by uuid default auth.uid(), updated_at timestamptz not null default now(),
  foreign key (file_id, tenant_id) references public.trp_transit_files(id, tenant_id), foreign key (type_id, tenant_id) references public.trp_transit_doc_types(id, tenant_id),
  unique (file_id, type_id), check (expires_on is null or issued_on is null or expires_on >= issued_on)
);
create table public.trp_transit_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  file_id uuid not null, kind text not null check (kind in ('arrivee_frontiere','depot_declaration','bon_a_enlever','sortie_frontiere','livraison','blocage','deblocage','cloture','annulation')),
  status_after text not null, at timestamptz not null default now(), note text check (length(note) <= 500), actor uuid default auth.uid(),
  foreign key (file_id, tenant_id) references public.trp_transit_files(id, tenant_id)
);
create index on public.trp_transit_events (file_id, at);
create table public.trp_transit_fees (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  file_id uuid not null, kind text not null check (kind in ('droits_douane','taxes','frais_transit','frais_frontiere','amende','surestaries','autre')),
  amount numeric(15,0) not null check (amount > 0), payer text not null default 'societe' check (payer in ('client','societe')), reinvoice boolean not null default false,
  note text check (length(note) <= 300), paid_on date, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (file_id, tenant_id) references public.trp_transit_files(id, tenant_id)
);
create index on public.trp_transit_fees (file_id);

create function public.trp_transit_immutable() returns trigger language plpgsql as $$ begin raise exception 'événement de transit immuable'; end $$;
create trigger trp_transit_events_imm before update or delete on public.trp_transit_events for each row execute function public.trp_transit_immutable();
create function public.trp_transit_fee_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'frais non supprimable'; end if;
  if (new.file_id, new.kind, new.amount, new.payer, new.reinvoice, new.note) is distinct from (old.file_id, old.kind, old.amount, old.payer, old.reinvoice, old.note) or (old.paid_on is not null and new.paid_on is distinct from old.paid_on) then
    raise exception 'frais : seul le paiement est enregistrable, une fois'; end if;
  return new;
end $$;
create trigger trp_transit_fee_guard before update or delete on public.trp_transit_fees for each row execute function public.trp_transit_fee_guard();

-- Paramétrage des pièces (admin/owner) ; jeu de départ indicatif sur demande explicite
create function public.trp_transit_doctype_save(p_code text, p_label text, p_direction text, p_required boolean, p_active boolean default true) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.trp_chk(3);
  insert into public.trp_transit_doc_types (code, label, direction, required, active) values (p_code, p_label, p_direction, p_required, coalesce(p_active, true))
  on conflict (tenant_id, code) do update set label = excluded.label, direction = excluded.direction, required = excluded.required, active = excluded.active returning id into v_id;
  return v_id;
end $$;
create function public.trp_transit_seed_doctypes() returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  perform public.trp_chk(3);
  insert into public.trp_transit_doc_types (code, label, direction, required) values
    ('facture_commerciale','Facture commerciale','tous',true), ('liste_colisage','Liste de colisage','tous',true), ('lettre_voiture','Lettre de voiture','tous',true),
    ('declaration_douane','Déclaration en douane','tous',true), ('certificat_origine','Certificat d''origine','import',false), ('assurance_marchandise','Assurance marchandise','tous',false)
  on conflict (tenant_id, code) do nothing;
  get diagnostics n = row_count; return n;
end $$;

-- Ouverture d'un dossier ; pièces exigées créées à l'ouverture
create function public.trp_transit_open(p_direction text, p_origin text, p_dest text, p_goods text, p_customer uuid default null, p_order uuid default null, p_trip uuid default null,
  p_border text default null, p_office text default null, p_regime text default null, p_value numeric default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid; yy text := to_char(now(), 'YY');
begin
  perform public.trp_chk(2);
  if p_customer is not null and not exists (select 1 from public.parties where id = p_customer and tenant_id = t) then raise exception 'client introuvable'; end if;
  if p_order is not null and not exists (select 1 from public.trp_orders where id = p_order and tenant_id = t) then raise exception 'commande introuvable'; end if;
  if p_trip is not null and not exists (select 1 from public.trp_trips where id = p_trip and tenant_id = t and status <> 'annule') then raise exception 'voyage introuvable'; end if;
  insert into public.trp_transit_files (number, customer_id, order_id, trip_id, direction, origin_country, destination_country, border_post, customs_office, regime, goods_desc, goods_value)
  values ('TRN-' || yy || '-' || lpad(public.acct_next(t, 'TRN-' || yy)::text, 4, '0'), p_customer, p_order, p_trip, p_direction, p_origin, p_dest, nullif(trim(p_border), ''), nullif(trim(p_office), ''), nullif(trim(p_regime), ''), p_goods, p_value)
  returning id into v_id;
  insert into public.trp_transit_docs (file_id, type_id) select v_id, id from public.trp_transit_doc_types where tenant_id = t and active and required and direction in ('tous', p_direction);
  return v_id;
end $$;

-- Pièces : réception, validation (jamais valide si périmée), rejet
create function public.trp_transit_doc_set(p_file uuid, p_type uuid, p_reference text, p_issued date, p_expires date, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare f public.trp_transit_files;
begin
  perform public.trp_chk(2);
  select * into f from public.trp_transit_files where id = p_file and tenant_id = public.auth_tenant() for update;
  if not found or f.status in ('clos', 'annule') then raise exception 'dossier introuvable ou clos'; end if;
  if not exists (select 1 from public.trp_transit_doc_types where id = p_type and tenant_id = f.tenant_id) then raise exception 'type de pièce inconnu'; end if;
  if p_status not in ('attendu', 'recu', 'valide', 'rejete') then raise exception 'statut invalide'; end if;
  if p_status = 'valide' and (length(trim(coalesce(p_reference, ''))) < 2 or (p_expires is not null and p_expires < current_date)) then raise exception 'validation : référence requise et pièce non périmée'; end if;
  insert into public.trp_transit_docs (file_id, type_id, reference, issued_on, expires_on, status) values (p_file, p_type, nullif(trim(p_reference), ''), p_issued, p_expires, p_status)
  on conflict (file_id, type_id) do update set reference = excluded.reference, issued_on = excluded.issued_on, expires_on = excluded.expires_on, status = excluded.status, updated_by = auth.uid(), updated_at = now();
end $$;
create function public.trp_transit_set_refs(p_file uuid, p_declaration text, p_manifest text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  update public.trp_transit_files set declaration_no = nullif(trim(p_declaration), ''), manifest_no = nullif(trim(p_manifest), '') where id = p_file and tenant_id = public.auth_tenant() and status in ('ouvert', 'en_douane', 'bloque');
  if not found then raise exception 'dossier introuvable ou clos'; end if;
end $$;

-- Frais
create function public.trp_transit_fee_add(p_file uuid, p_kind text, p_amount numeric, p_payer text default 'societe', p_reinvoice boolean default false, p_note text default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.trp_chk(2);
  perform 1 from public.trp_transit_files where id = p_file and tenant_id = public.auth_tenant() and status not in ('clos', 'annule') for update;
  if not found then raise exception 'dossier introuvable ou clos'; end if;
  insert into public.trp_transit_fees (file_id, kind, amount, payer, reinvoice, note) values (p_file, p_kind, round(p_amount), p_payer, coalesce(p_reinvoice, false), nullif(trim(p_note), '')) returning id into v_id;
  return v_id;
end $$;
create function public.trp_transit_fee_pay(p_fee uuid, p_on date default null) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  if coalesce(p_on, current_date) > current_date then raise exception 'date future refusée'; end if;
  update public.trp_transit_fees set paid_on = coalesce(p_on, current_date) where id = p_fee and tenant_id = public.auth_tenant() and paid_on is null;
  if not found then raise exception 'frais introuvable ou déjà payé'; end if;
end $$;

-- Machine à états : chaque passage vérifie ses conditions et journalise l'événement
create function public.trp_transit_advance(p_file uuid, p_kind text, p_note text default null) returns text language plpgsql security definer set search_path = '' as $$
declare f public.trp_transit_files; v_new text; v_missing int;
begin
  perform public.trp_chk(2);
  select * into f from public.trp_transit_files where id = p_file and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'dossier introuvable'; end if;
  if p_kind in ('blocage', 'annulation') and length(trim(coalesce(p_note, ''))) < 5 then raise exception 'motif obligatoire'; end if;
  if p_kind = 'arrivee_frontiere' then
    if f.status <> 'ouvert' then raise exception 'arrivée frontière : dossier ouvert requis'; end if; v_new := 'ouvert';
  elsif p_kind = 'depot_declaration' then
    if f.status <> 'ouvert' then raise exception 'dépôt : dossier ouvert requis'; end if;
    if f.declaration_no is null then raise exception 'numéro de déclaration requis'; end if;
    select count(*) into v_missing from public.trp_transit_docs d join public.trp_transit_doc_types y on y.id = d.type_id where d.file_id = p_file and y.required and (d.status <> 'valide' or (d.expires_on is not null and d.expires_on < current_date));
    if v_missing > 0 then raise exception '% pièce(s) exigée(s) non validée(s) ou périmée(s)', v_missing; end if;
    v_new := 'en_douane';
  elsif p_kind = 'bon_a_enlever' then
    if f.status <> 'en_douane' then raise exception 'bon à enlever : dossier en douane requis'; end if;
    if exists (select 1 from public.trp_transit_fees where file_id = p_file and kind in ('droits_douane', 'taxes') and paid_on is null) then raise exception 'droits et taxes impayés'; end if;
    v_new := 'dedouane';
  elsif p_kind = 'sortie_frontiere' then
    if f.status <> 'dedouane' then raise exception 'sortie : dossier dédouané requis'; end if; v_new := 'dedouane';
  elsif p_kind = 'livraison' then
    if f.status <> 'dedouane' or not exists (select 1 from public.trp_transit_events where file_id = p_file and kind = 'sortie_frontiere') then raise exception 'livraison : sortie de frontière requise'; end if; v_new := 'livre';
  elsif p_kind = 'blocage' then
    if f.status not in ('ouvert', 'en_douane', 'dedouane') then raise exception 'blocage impossible à ce stade'; end if; v_new := 'bloque';
  elsif p_kind = 'deblocage' then
    if f.status <> 'bloque' then raise exception 'dossier non bloqué'; end if; v_new := f.prev_status;
  elsif p_kind = 'cloture' then
    if f.status <> 'livre' then raise exception 'clôture : dossier livré requis'; end if;
    if exists (select 1 from public.trp_transit_fees where file_id = p_file and paid_on is null) then raise exception 'frais impayés : clôture impossible'; end if;
    v_new := 'clos';
  elsif p_kind = 'annulation' then
    if f.status not in ('ouvert', 'bloque') then raise exception 'annulation impossible à ce stade'; end if; v_new := 'annule';
  else raise exception 'événement invalide'; end if;
  update public.trp_transit_files set status = v_new, prev_status = case when p_kind = 'blocage' then f.status else null end where id = p_file;
  insert into public.trp_transit_events (file_id, kind, status_after, note) values (p_file, p_kind, v_new, left(trim(coalesce(p_note, '')), 500));
  return v_new;
end $$;

-- Un voyage ne peut être livré tant que son dossier de transit ne l'est pas
create function public.trp_trip_transit_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'livre' and old.status <> 'livre' and exists (select 1 from public.trp_transit_files where trip_id = new.id and status not in ('livre', 'clos', 'annule')) then
    raise exception 'dossier de transit non livré : voyage non terminable'; end if;
  return new;
end $$;
create trigger trp_trips_transit before update of status on public.trp_trips for each row execute function public.trp_trip_transit_guard();

create view public.trp_transit_summary with (security_invoker = true) as
select f.*, p.name as customer_name,
  (select count(*) from public.trp_transit_docs d join public.trp_transit_doc_types y on y.id = d.type_id where d.file_id = f.id and y.required) as docs_required,
  (select count(*) from public.trp_transit_docs d join public.trp_transit_doc_types y on y.id = d.type_id where d.file_id = f.id and y.required and d.status = 'valide' and (d.expires_on is null or d.expires_on >= current_date)) as docs_valid,
  (select coalesce(sum(amount), 0) from public.trp_transit_fees x where x.file_id = f.id) as fees_total,
  (select coalesce(sum(amount), 0) from public.trp_transit_fees x where x.file_id = f.id and x.paid_on is null) as fees_unpaid,
  (select coalesce(sum(amount), 0) from public.trp_transit_fees x where x.file_id = f.id and x.reinvoice) as fees_reinvoice,
  (select round(extract(epoch from (coalesce(max(e.at) filter (where e.kind = 'sortie_frontiere'), now()) - min(e.at))) / 3600, 1) from public.trp_transit_events e where e.file_id = f.id and e.kind = 'arrivee_frontiere') as border_hours
from public.trp_transit_files f left join public.parties p on p.id = f.customer_id;

do $$ declare x text; begin
  foreach x in array array['trp_transit_doc_types','trp_transit_files','trp_transit_docs','trp_transit_events','trp_transit_fees'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, 'transport');
    execute format('alter table public.%I enable row level security', x);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L, %L) and public.auth_rank() >= 2 and public.scope_all())', x || '_s', x, 'transport', 'read');
    execute format('revoke all on public.%I from public, anon, authenticated', x);
    execute format('grant select on public.%I to authenticated', x);
  end loop; end $$;
revoke all on public.trp_transit_summary from public, anon, authenticated;
grant select on public.trp_transit_summary to authenticated;
revoke execute on function public.trp_transit_immutable(), public.trp_transit_fee_guard(), public.trp_trip_transit_guard(), public.trp_transit_doctype_save(text,text,text,boolean,boolean), public.trp_transit_seed_doctypes(),
  public.trp_transit_open(text,text,text,text,uuid,uuid,uuid,text,text,text,numeric), public.trp_transit_doc_set(uuid,uuid,text,date,date,text), public.trp_transit_set_refs(uuid,text,text),
  public.trp_transit_fee_add(uuid,text,numeric,text,boolean,text), public.trp_transit_fee_pay(uuid,date), public.trp_transit_advance(uuid,text,text) from public, anon;
grant execute on function public.trp_transit_doctype_save(text,text,text,boolean,boolean), public.trp_transit_seed_doctypes(), public.trp_transit_open(text,text,text,text,uuid,uuid,uuid,text,text,text,numeric),
  public.trp_transit_doc_set(uuid,uuid,text,date,date,text), public.trp_transit_set_refs(uuid,text,text), public.trp_transit_fee_add(uuid,text,numeric,text,boolean,text), public.trp_transit_fee_pay(uuid,date),
  public.trp_transit_advance(uuid,text,text) to authenticated;
