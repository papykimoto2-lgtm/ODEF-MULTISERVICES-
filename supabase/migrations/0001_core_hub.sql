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
