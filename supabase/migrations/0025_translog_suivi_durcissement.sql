-- J28.1 : une position envoyée par un client authentifié n'est jamais une preuve.
-- Sources : navigateur (déclarée par l'appareil), manuel, boitier (source de confiance, ingestion service_role seulement).
-- verified = vrai UNIQUEMENT pour source 'boitier' ; imposé par contrainte.
-- Livraison : réceptionnaire obligatoire en base.

-- Données existantes (aucune preuve possible) : gps -> navigateur, non vérifié
alter table public.trp_positions disable trigger trp_positions_immutable;
alter table public.trp_trip_events disable trigger trp_events_immutable;
do $$ declare c record; begin
  for c in select conrelid::regclass as t, conname from pg_constraint
    where contype = 'c' and conrelid in ('public.trp_positions'::regclass, 'public.trp_trip_events'::regclass)
      and (pg_get_constraintdef(oid) like '%''gps''%' or pg_get_constraintdef(oid) like '%coalesce%')
  loop execute format('alter table %s drop constraint %I', c.t, c.conname); end loop;
end $$;
update public.trp_positions set source = 'navigateur', verified = false where source = 'gps';
update public.trp_trip_events set source = 'navigateur', verified = false where source = 'gps';
update public.trp_positions set verified = false where verified;
update public.trp_trip_events set verified = false where verified;
alter table public.trp_positions enable trigger trp_positions_immutable;
alter table public.trp_trip_events enable trigger trp_events_immutable;

alter table public.trp_positions
  add constraint trp_positions_source_chk check (source in ('navigateur','manuel','boitier')),
  add constraint trp_positions_verified_chk check (not verified or source = 'boitier');
alter table public.trp_trip_events
  add constraint trp_events_source_chk check (source in ('navigateur','manuel','systeme','boitier')),
  add constraint trp_events_verified_chk check (not verified or source = 'boitier'),
  add constraint trp_events_note_chk check (kind not in ('incident','retard') or length(trim(coalesce(note, receiver, ''))) >= 3) not valid,
  add constraint trp_events_receiver_chk check (kind <> 'livraison' or length(trim(coalesce(receiver, ''))) >= 3) not valid;

-- Géofencing partagé (interne)
create function public.trp_geo_eval(p_trip uuid, p_tenant uuid, p_lat numeric, p_lng numeric, p_at timestamptz, p_src text, p_ver boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare g record; inside boolean; last text;
begin
  for g in select * from public.trp_geofences where tenant_id = p_tenant and active order by id limit 200 loop
    inside := public.trp_dist_m(p_lat, p_lng, g.lat, g.lng) <= g.radius_m;
    select kind into last from public.trp_trip_events where trip_id = p_trip and tenant_id = p_tenant and geofence_id = g.id order by at desc, recorded_at desc limit 1;
    if inside and coalesce(last, 'geofence_sortie') <> 'geofence_entree' then
      insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_entree', p_at, p_src, p_ver, p_lat, p_lng, g.id, g.name);
    elsif not inside and last = 'geofence_entree' then
      insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, geofence_id, note) values (p_trip, 'geofence_sortie', p_at, p_src, p_ver, p_lat, p_lng, g.id, g.name);
    end if;
  end loop;
end $$;

-- Remontée client : jamais vérifiée. Géofencing indicatif si précision ≤ 100 m et horodatage récent.
create or replace function public.trp_position_report(p_trip uuid, p_lat numeric, p_lng numeric, p_at timestamptz default now(), p_source text default 'navigateur',
  p_accuracy numeric default null, p_speed numeric default null, p_heading integer default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; src text := case when p_source = 'gps' then 'navigateur' else p_source end; at_ timestamptz := coalesce(p_at, now()); plausible boolean;
begin
  tr := public.trp_trip_actor(p_trip, array['en_cours']);
  if src not in ('navigateur','manuel') then raise exception 'source invalide'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'coordonnées invalides'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  plausible := src = 'navigateur' and p_accuracy is not null and p_accuracy <= 100 and abs(extract(epoch from (now() - at_))) <= 600;
  insert into public.trp_positions(trip_id, vehicle_id, at, lat, lng, speed_kmh, heading, accuracy_m, source, verified)
    values (p_trip, tr.vehicle_id, at_, p_lat, p_lng, p_speed, p_heading, p_accuracy, src, false)
    on conflict (trip_id, at, source) do nothing;
  if not found then return false; end if;
  if plausible then perform public.trp_geo_eval(p_trip, tr.tenant_id, p_lat, p_lng, at_, 'navigateur', false); end if;
  return true;
end $$;

-- Ingestion de confiance (boîtier / passerelle) : service_role uniquement, jamais exposée au client
create function public.trp_position_ingest(p_trip uuid, p_lat numeric, p_lng numeric, p_at timestamptz, p_accuracy numeric default null,
  p_speed numeric default null, p_heading integer default null) returns boolean
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips;
begin
  select * into tr from public.trp_trips where id = p_trip for update;
  if not found or tr.status <> 'en_cours' then raise exception 'voyage introuvable ou non en cours'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'coordonnées invalides'; end if;
  if p_at is null or p_at > now() + interval '5 minutes' or p_at < now() - interval '48 hours' then raise exception 'horodatage invalide'; end if;
  insert into public.trp_positions(tenant_id, trip_id, vehicle_id, at, lat, lng, speed_kmh, heading, accuracy_m, source, verified, reported_by)
    values (tr.tenant_id, p_trip, tr.vehicle_id, p_at, p_lat, p_lng, p_speed, p_heading, p_accuracy, 'boitier', true, null)
    on conflict (trip_id, at, source) do nothing;
  if not found then return false; end if;
  perform public.trp_geo_eval(p_trip, tr.tenant_id, p_lat, p_lng, p_at, 'boitier', true);
  return true;
end $$;

-- Événement déclaré : jamais vérifié ; livraison = réceptionnaire obligatoire
create or replace function public.trp_trip_event_add(p_trip uuid, p_kind text, p_note text default null, p_receiver text default null, p_at timestamptz default now(),
  p_lat numeric default null, p_lng numeric default null, p_accuracy numeric default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare tr public.trp_trips; id_ uuid; at_ timestamptz := coalesce(p_at, now());
begin
  if p_kind not in ('depart','arrivee_etape','depart_etape','arrivee','livraison','retard','incident','incident_resolu','pause','reprise','note') then raise exception 'type d''événement invalide'; end if;
  tr := public.trp_trip_actor(p_trip, case when p_kind in ('livraison','arrivee','incident','incident_resolu','note') then array['en_cours','livre'] else array['en_cours'] end);
  if p_kind = 'livraison' and length(trim(coalesce(p_receiver, ''))) < 3 then raise exception 'réceptionnaire obligatoire (3 caractères min.)'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if (p_lat is null) <> (p_lng is null) then raise exception 'latitude et longitude vont ensemble'; end if;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, lat, lng, receiver, note)
    values (p_trip, p_kind, at_, case when p_lat is not null then 'navigateur' else 'manuel' end, false, p_lat, p_lng, nullif(trim(p_receiver), ''), nullif(trim(p_note), '')) returning id into id_;
  return id_;
end $$;

revoke execute on function public.trp_geo_eval(uuid,uuid,numeric,numeric,timestamptz,text,boolean), public.trp_position_ingest(uuid,numeric,numeric,timestamptz,numeric,numeric,integer) from public, anon, authenticated;
revoke execute on function public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer), public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric) from public, anon;
grant execute on function public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer), public.trp_trip_event_add(uuid,text,text,text,timestamptz,numeric,numeric,numeric) to authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.trp_position_ingest(uuid,numeric,numeric,timestamptz,numeric,numeric,integer) to service_role;
  end if;
end $$;
