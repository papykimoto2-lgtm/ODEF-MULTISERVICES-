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
