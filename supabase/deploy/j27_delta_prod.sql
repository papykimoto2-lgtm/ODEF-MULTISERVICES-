-- J27 : delta rejouable pour une base portant 0020–0022 d'AVANT audit (ne PAS rejouer 0022 / 0023 sur cette base).
-- Prérequis : snapshot vérifié ; contrôles docs/conflits (docs/DEPLOY_J27.md) OK ; accord explicite.
begin;
alter table public.trp_trip_docs drop constraint if exists trp_trip_docs_trip_id_tenant_id_fkey;
alter table public.trp_trip_docs add constraint trp_trip_docs_trip_id_tenant_id_fkey foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict;
create or replace function public.trp_set_vehicle_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  if p_status not in ('disponible','reserve','maintenance','immobilise','hors_service') then raise exception 'statut invalide'; end if;
  perform 1 from public.trp_vehicles where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'véhicule introuvable'; end if;
  if exists (select 1 from public.trp_trips where vehicle_id = p_id and tenant_id = public.auth_tenant() and status = 'en_cours') then raise exception 'véhicule en mission'; end if;
  update public.trp_vehicles set status = p_status where id = p_id and tenant_id = public.auth_tenant();
end $$;
create or replace function public.trp_crew_guard() returns trigger language plpgsql security definer set search_path = '' as $$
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
create or replace function public.trp_trip_nodelete_docs() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.trp_trip_docs where trip_id = old.id and tenant_id = old.tenant_id) then raise exception 'voyage documenté : annuler au lieu de supprimer'; end if;
  return old;
end $$;
drop trigger if exists trp_trips_nodelete_docs on public.trp_trips;
create trigger trp_trips_nodelete_docs before delete on public.trp_trips for each row execute function public.trp_trip_nodelete_docs();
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
create or replace function public.trp_trip_assign_guard() returns trigger language plpgsql security definer set search_path = '' as $$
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
drop trigger if exists trp_trips_assign_guard on public.trp_trips;
create trigger trp_trips_assign_guard before insert or update of trip_date, vehicle_id, driver_id on public.trp_trips for each row execute function public.trp_trip_assign_guard();
revoke execute on function public.trp_trip_nodelete_docs(), public.trp_trip_assign_guard(), public.trp_set_vehicle_status(uuid,text) from public, anon;
revoke execute on function public.trp_trip_nodelete_docs(), public.trp_trip_assign_guard() from authenticated;
grant execute on function public.trp_set_vehicle_status(uuid,text) to authenticated;
commit;
