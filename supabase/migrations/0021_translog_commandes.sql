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
