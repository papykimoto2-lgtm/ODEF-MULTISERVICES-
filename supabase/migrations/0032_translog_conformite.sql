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
