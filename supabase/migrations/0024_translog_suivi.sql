-- J28 ODEF TRANSLOG : suivi opérationnel des missions (positions, géofences, journal d'événements, alertes)
-- Principes : écriture uniquement par RPC (SECURITY DEFINER), RLS par tenant et périmètre, journal immuable,
-- distinction explicite position GPS vérifiée / déclaration manuelle. Le modèle de statut des voyages (0007) est inchangé.

alter table public.trp_settings add column signal_minutes integer not null default 30 check (signal_minutes between 5 and 1440);
create function public.trp_signal_minutes() returns integer language sql stable security definer set search_path = '' as $$
  select coalesce((select signal_minutes from public.trp_settings where tenant_id = public.auth_tenant()), 30) $$;
create function public.trp_set_signal_minutes(p_min integer) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('transport','write') or public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_min is null or p_min not between 5 and 1440 then raise exception 'délai invalide (5 à 1440 minutes)'; end if;
  insert into public.trp_settings(tenant_id, signal_minutes) values (public.auth_tenant(), p_min)
    on conflict (tenant_id) do update set signal_minutes = excluded.signal_minutes, updated_by = auth.uid(), updated_at = now();
end $$;

-- Zones (clients, entrepôts, dépôts)
create table public.trp_geofences (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(trim(name)) between 2 and 80),
  kind text not null default 'client' check (kind in ('client','entrepot','depot','chantier','zone')),
  lat numeric(9,6) not null check (lat between -90 and 90), lng numeric(9,6) not null check (lng between -180 and 180),
  radius_m integer not null default 200 check (radius_m between 20 and 50000),
  active boolean not null default true,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, name)
);

-- Positions : appareil (gps) ou déclaration (manuel) ; verified = calculé par le serveur, jamais fourni par le client
create table public.trp_positions (
  id bigint generated always as identity primary key,
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  trip_id uuid not null, vehicle_id uuid not null,
  at timestamptz not null, recorded_at timestamptz not null default now(),
  lat numeric(9,6) not null check (lat between -90 and 90), lng numeric(9,6) not null check (lng between -180 and 180),
  speed_kmh numeric(5,1) check (speed_kmh between 0 and 250), heading smallint check (heading between 0 and 359),
  accuracy_m numeric(8,1) check (accuracy_m >= 0),
  source text not null check (source in ('gps','manuel')),
  verified boolean not null default false,
  reported_by uuid default auth.uid(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  unique (trip_id, at, source)
);
create index on public.trp_positions (tenant_id, trip_id, at desc);
create index on public.trp_positions (tenant_id, vehicle_id, at desc);

-- Journal chronologique de mission (immuable)
create table public.trp_trip_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  trip_id uuid not null,
  kind text not null check (kind in ('depart','arrivee_etape','depart_etape','arrivee','livraison','retard','incident','incident_resolu','pause','reprise','geofence_entree','geofence_sortie','note')),
  at timestamptz not null, recorded_at timestamptz not null default now(),
  source text not null check (source in ('gps','manuel','systeme')),
  verified boolean not null default false,
  lat numeric(9,6) check (lat between -90 and 90), lng numeric(9,6) check (lng between -180 and 180),
  geofence_id uuid, receiver text check (length(receiver) <= 120),
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(),
  foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id) on delete restrict,
  foreign key (geofence_id, tenant_id) references public.trp_geofences(id, tenant_id),
  check (kind not in ('incident','retard','livraison') or length(trim(coalesce(note, receiver, ''))) >= 3)
);
create index on public.trp_trip_events (tenant_id, trip_id, at, recorded_at);
create index on public.trp_trip_events (tenant_id, trip_id, geofence_id, at desc) where geofence_id is not null;

create function public.trp_events_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'journal de mission : non modifiable ni supprimable'; end $$;
create trigger trp_events_immutable before update or delete on public.trp_trip_events for each row execute function public.trp_events_immutable();
create trigger trp_positions_immutable before update or delete on public.trp_positions for each row execute function public.trp_events_immutable();

do $$
declare t text;
begin
  foreach t in array array['trp_geofences','trp_positions','trp_trip_events'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('revoke insert, update, delete, truncate, references, trigger on public.%I from authenticated', t);
  end loop;
  -- audit : zones et événements (les positions, à fort volume, sont déjà horodatées et immuables)
  execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_trp_geofences', 'trp_geofences', 'transport');
  execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_trp_trip_events', 'trp_trip_events', 'transport');
end $$;
create policy trp_geofences_s on public.trp_geofences for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport'));
create policy trp_positions_s on public.trp_positions for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_trip_events_s on public.trp_trip_events for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));

-- Zones : création/modification par rang manager, jamais supprimées (désactivées)
create function public.trp_geofence_save(p_id uuid, p_name text, p_kind text, p_lat numeric, p_lng numeric, p_radius integer, p_active boolean default true) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  perform public.trp_chk(2);
  if p_id is null then
    insert into public.trp_geofences(name, kind, lat, lng, radius_m, active) values (trim(p_name), p_kind, p_lat, p_lng, p_radius, coalesce(p_active, true)) returning id into v;
  else
    update public.trp_geofences set name = trim(p_name), kind = p_kind, lat = p_lat, lng = p_lng, radius_m = p_radius, active = coalesce(p_active, true)
      where id = p_id and tenant_id = public.auth_tenant() returning id into v;
    if v is null then raise exception 'zone introuvable'; end if;
  end if;
  return v;
end $$;

-- Distance (haversine, mètres)
create function public.trp_dist_m(a_lat numeric, a_lng numeric, b_lat numeric, b_lng numeric) returns numeric language sql immutable set search_path = '' as $$
  select 2 * 6371000 * asin(least(1, sqrt(power(sin(radians(b_lat - a_lat) / 2), 2) + cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lng - a_lng) / 2), 2)))) $$;

-- Accès aux voyages : écriture seulement pour le conducteur du voyage ou le rang manager, voyage en cours
create function public.trp_trip_actor(p_trip uuid, p_states text[]) returns public.trp_trips language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_trip and tenant_id = public.auth_tenant() for update;
  if not found or not public.trp_in_scope(p_trip) then raise exception 'voyage introuvable'; end if;
  if not (tr.status = any (p_states)) then raise exception 'voyage au statut % : opération refusée', tr.status; end if;
  return tr;
end $$;

-- Remontée de position (appareil ou déclaration). Vérifiée = source gps, précision ≤ 100 m, horodatage dans ±10 min.
create function public.trp_position_report(p_trip uuid, p_lat numeric, p_lng numeric, p_at timestamptz default now(), p_source text default 'gps',
  p_accuracy numeric default null, p_speed numeric default null, p_heading integer default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; ver boolean; g record; inside boolean; last text; at_ timestamptz := coalesce(p_at, now());
begin
  tr := public.trp_trip_actor(p_trip, array['en_cours']);
  if p_source not in ('gps','manuel') then raise exception 'source invalide'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'coordonnées invalides'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  ver := p_source = 'gps' and p_accuracy is not null and p_accuracy <= 100 and abs(extract(epoch from (now() - at_))) <= 600;
  insert into public.trp_positions(trip_id, vehicle_id, at, lat, lng, speed_kmh, heading, accuracy_m, source, verified)
    values (p_trip, tr.vehicle_id, at_, p_lat, p_lng, p_speed, p_heading, p_accuracy, p_source, ver)
    on conflict (trip_id, at, source) do nothing;
  if not found then return false; end if;   -- doublon (rejeu hors ligne) : ignoré
  if ver then   -- géofencing : uniquement sur position vérifiée
    for g in select * from public.trp_geofences where tenant_id = tr.tenant_id and active order by id limit 200 loop
      inside := public.trp_dist_m(p_lat, p_lng, g.lat, g.lng) <= g.radius_m;
      select kind into last from public.trp_trip_events where trip_id = p_trip and tenant_id = tr.tenant_id and geofence_id = g.id order by at desc, recorded_at desc limit 1;
      if inside and coalesce(last, 'geofence_sortie') <> 'geofence_entree' then
        insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_entree', at_, 'gps', true, p_lat, p_lng, g.id, g.name);
      elsif not inside and last = 'geofence_entree' then
        insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_sortie', at_, 'gps', true, p_lat, p_lng, g.id, g.name);
      end if;
    end loop;
  end if;
  return true;
end $$;

-- Événement de mission déclaré (étapes, retard, incident, preuve de livraison…). Les événements géofence sont réservés au système.
create function public.trp_trip_event_add(p_trip uuid, p_kind text, p_note text default null, p_receiver text default null, p_at timestamptz default now(),
  p_lat numeric default null, p_lng numeric default null, p_accuracy numeric default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; id_ uuid; at_ timestamptz := coalesce(p_at, now()); ver boolean;
begin
  if p_kind not in ('depart','arrivee_etape','depart_etape','arrivee','livraison','retard','incident','incident_resolu','pause','reprise','note') then raise exception 'type d''événement invalide'; end if;
  tr := public.trp_trip_actor(p_trip, case when p_kind in ('livraison','arrivee','incident','incident_resolu','note') then array['en_cours','livre'] else array['en_cours'] end);
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if (p_lat is null) <> (p_lng is null) then raise exception 'latitude et longitude vont ensemble'; end if;
  ver := p_lat is not null and p_accuracy is not null and p_accuracy <= 100 and abs(extract(epoch from (now() - at_))) <= 600;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, receiver, note)
    values (p_trip, p_kind, at_, case when p_lat is not null then 'gps' else 'manuel' end, ver, p_lat, p_lng, nullif(trim(p_receiver), ''), nullif(trim(p_note), '')) returning id into id_;
  return id_;
end $$;

-- Un voyage portant documents, positions ou événements ne se supprime pas : il s'annule
create or replace function public.trp_trip_nodelete_docs() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.trp_trip_docs where trip_id = old.id and tenant_id = old.tenant_id)
     or exists (select 1 from public.trp_trip_events where trip_id = old.id and tenant_id = old.tenant_id)
     or exists (select 1 from public.trp_positions where trip_id = old.id and tenant_id = old.tenant_id) then
    raise exception 'voyage documenté ou suivi : annuler au lieu de supprimer'; end if;
  return old;
end $$;

-- Vue d'exploitation : une ligne par voyage non clos, dernière position, dernier événement, alertes
create view public.trp_trip_follow with (security_invoker = true) as
select t.id, t.number, t.trip_date, t.status, t.origin, t.destination, t.vehicle_id, v.plate, v.name as vehicle_name, t.driver_id, d.name as driver_name, t.order_id,
  lp.at as last_pos_at, lp.lat as last_lat, lp.lng as last_lng, lp.verified as last_pos_verified, lp.source as last_pos_source,
  le.kind as last_event_kind, le.at as last_event_at,
  case when t.status = 'en_cours' and lp.at is not null then floor(extract(epoch from (now() - lp.at)) / 60)::int end as minutes_since_signal,
  (t.status = 'en_cours' and (lp.at is null or lp.at < now() - make_interval(mins => public.trp_signal_minutes()))) as alert_no_signal,
  (t.status = 'planifie' and t.trip_date < current_date) as alert_late_start,
  (t.status = 'en_cours' and t.trip_date < current_date - 1) as alert_overdue,
  (select count(*) from public.trp_trip_events e where e.trip_id = t.id and e.kind = 'incident') - (select count(*) from public.trp_trip_events e where e.trip_id = t.id and e.kind = 'incident_resolu') as open_incidents
from public.trp_trips t
join public.trp_vehicles v on v.id = t.vehicle_id
left join public.trp_drivers d on d.id = t.driver_id
left join lateral (select p.at, p.lat, p.lng, p.verified, p.source from public.trp_positions p where p.trip_id = t.id order by p.at desc limit 1) lp on true
left join lateral (select e.kind, e.at from public.trp_trip_events e where e.trip_id = t.id order by e.at desc, e.recorded_at desc limit 1) le on true
where t.status in ('planifie','en_cours') or t.delivered_at > now() - interval '2 days';

grant select on public.trp_trip_follow to authenticated;
revoke all on public.trp_trip_follow from anon; revoke truncate, references, trigger on public.trp_trip_follow from anon, authenticated;

-- Droits d'exécution
revoke execute on function public.trp_signal_minutes(), public.trp_set_signal_minutes(integer), public.trp_geofence_save(uuid,text,text,numeric,numeric,integer,boolean),
  public.trp_dist_m(numeric,numeric,numeric,numeric), public.trp_trip_actor(uuid,text[]),
  public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer),
  public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric), public.trp_events_immutable() from public, anon;
grant execute on function public.trp_signal_minutes(), public.trp_set_signal_minutes(integer), public.trp_geofence_save(uuid,text,text,numeric,numeric,integer,boolean),
  public.trp_dist_m(numeric,numeric,numeric,numeric), public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer),
  public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric) to authenticated;
revoke execute on function public.trp_trip_actor(uuid,text[]), public.trp_events_immutable() from authenticated;
