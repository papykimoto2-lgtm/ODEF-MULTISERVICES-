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
