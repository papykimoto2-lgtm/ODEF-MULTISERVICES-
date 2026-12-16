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

