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
