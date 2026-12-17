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
