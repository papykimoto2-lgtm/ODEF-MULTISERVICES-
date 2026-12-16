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
