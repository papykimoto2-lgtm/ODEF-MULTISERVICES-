-- J32 : application chauffeur — synchronisation hors ligne idempotente et preuves de livraison.
-- Les RPC de J31 acceptent l'heure réelle de l'action (saisie hors ligne) ; un registre d'opérations garantit un rejeu sans doublon.

-- ===================== Heure réelle des actions de tournée =====================
drop function public.trp_tour_depart(uuid);
drop function public.trp_stop_deliver(uuid, jsonb, text, text);
drop function public.trp_stop_fail(uuid, text, text);

create function public.trp_tour_depart(p_tour uuid, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tour public.trp_tours; tr public.trp_trips; at_ timestamptz := coalesce(p_at, now());
begin
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t;
  if not found then raise exception 'tournée introuvable'; end if;
  tr := public.trp_trip_actor(tour.trip_id, array['en_cours']);
  select * into tour from public.trp_tours where id = p_tour and tenant_id = t for update;
  if tour.status <> 'chargee' then raise exception 'tournée % : départ impossible', tour.status; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if at_ < tour.loaded_at then at_ := tour.loaded_at; end if;
  update public.trp_tours set status = 'en_cours', departed_at = at_ where id = p_tour;
end $$;

create function public.trp_stop_deliver(p_stop uuid, p_lines jsonb, p_receiver text, p_note text default null, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tour public.trp_tours; tr public.trp_trips; l record; q numeric; at_ timestamptz := coalesce(p_at, now());
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours']);
  select * into s from public.trp_stops where id = p_stop and tenant_id = t for update;
  select * into tour from public.trp_tours where id = s.tour_id for update;
  if tour.status <> 'en_cours' then raise exception 'tournée % : livraison impossible', tour.status; end if;
  if s.status <> 'a_livrer' then raise exception 'arrêt déjà %', s.status; end if;
  if length(trim(coalesce(p_receiver, ''))) < 3 then raise exception 'réceptionnaire obligatoire (3 caractères min.)'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if at_ < tour.departed_at then at_ := tour.departed_at; end if;
  for l in select sl.item_id, sl.qty_planned from public.trp_stop_lines sl where sl.stop_id = p_stop order by sl.item_id loop
    q := case when p_lines is null then l.qty_planned else coalesce((select x.qty from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) where x.item = l.item_id), 0) end;
    if q < 0 or q > l.qty_planned then raise exception 'quantité livrée invalide (0 à la quantité prévue)'; end if;
    update public.trp_stop_lines set qty_delivered = q where stop_id = p_stop and item_id = l.item_id;
  end loop;
  if p_lines is not null and exists (select 1 from jsonb_to_recordset(p_lines) as x(item uuid, qty numeric) where not exists (select 1 from public.trp_stop_lines sl where sl.stop_id = p_stop and sl.item_id = x.item)) then raise exception 'article hors arrêt'; end if;
  if not exists (select 1 from public.trp_stop_lines where stop_id = p_stop and qty_delivered > 0) then raise exception 'aucune quantité livrée : déclarer un échec'; end if;
  update public.trp_stops set status = 'livre', done_at = at_, receiver = trim(p_receiver), note = nullif(trim(p_note), ''), done_by = auth.uid() where id = p_stop;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, receiver, note)
    values (s.trip_id, 'livraison', at_, 'manuel', false, trim(p_receiver), left('Arrêt ' || s.seq || ' · ' || s.consignee, 500));
end $$;

create function public.trp_stop_fail(p_stop uuid, p_reason text, p_note text default null, p_at timestamptz default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tour public.trp_tours; tr public.trp_trips; at_ timestamptz := coalesce(p_at, now());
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
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  if at_ < tour.departed_at then at_ := tour.departed_at; end if;
  update public.trp_stops set status = 'echec', done_at = at_, fail_reason = p_reason, note = nullif(trim(p_note), ''), done_by = auth.uid() where id = p_stop;
  insert into public.trp_trip_events(trip_id, kind, at, source, verified, note) values (s.trip_id, 'incident', at_, 'manuel', false, left('Échec arrêt ' || s.seq || ' (' || p_reason || ') · ' || s.consignee, 500));
end $$;

-- ===================== Preuves de livraison =====================
create table public.trp_proofs (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, trip_id uuid not null, stop_id uuid not null,
  kind text not null check (kind in ('photo','signature')),
  mime text not null check (mime in ('image/jpeg','image/png','image/webp')),
  size_bytes integer not null check (size_bytes between 1 and 400000),
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  data bytea not null,
  taken_at timestamptz not null,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (stop_id, tenant_id) references public.trp_stops(id, tenant_id) on delete restrict,
  unique (stop_id, sha256)
);
create index on public.trp_proofs (tenant_id, stop_id);
create function public.trp_proofs_immutable() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'preuve immuable'; end $$;
create trigger trp_proofs_immutable before update or delete on public.trp_proofs for each row execute function public.trp_proofs_immutable();

create function public.trp_proof_add(p_stop uuid, p_kind text, p_mime text, p_data text, p_sha256 text, p_at timestamptz default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.trp_stops; tr public.trp_trips; raw bytea; id_ uuid; at_ timestamptz := coalesce(p_at, now());
begin
  select * into s from public.trp_stops where id = p_stop and tenant_id = t;
  if not found then raise exception 'arrêt introuvable'; end if;
  tr := public.trp_trip_actor(s.trip_id, array['en_cours','livre']);
  if p_kind not in ('photo','signature') then raise exception 'type de preuve invalide'; end if;
  if length(coalesce(p_data, '')) > 560000 then raise exception 'preuve trop volumineuse (400 Ko max)'; end if;
  begin raw := decode(p_data, 'base64'); exception when others then raise exception 'données de preuve illisibles'; end;
  if raw is null or length(raw) = 0 or length(raw) > 400000 then raise exception 'preuve vide ou trop volumineuse (400 Ko max)'; end if;
  if encode(sha256(raw), 'hex') <> lower(coalesce(p_sha256, '')) then raise exception 'empreinte de preuve incorrecte'; end if;
  if not ((p_mime = 'image/jpeg' and substring(raw from 1 for 3) = '\xffd8ff'::bytea)
       or (p_mime = 'image/png' and substring(raw from 1 for 4) = '\x89504e47'::bytea)
       or (p_mime = 'image/webp' and substring(raw from 1 for 4) = '\x52494646'::bytea and substring(raw from 9 for 4) = '\x57454250'::bytea)) then
    raise exception 'format de preuve invalide'; end if;
  if (select count(*) from public.trp_proofs where stop_id = p_stop) >= 6 then raise exception 'six preuves maximum par arrêt'; end if;
  if at_ > now() + interval '5 minutes' then raise exception 'horodatage dans le futur'; end if;
  if at_ < now() - interval '48 hours' then raise exception 'horodatage trop ancien (48 h max)'; end if;
  insert into public.trp_proofs(tenant_id, trip_id, stop_id, kind, mime, size_bytes, sha256, data, taken_at)
    values (t, s.trip_id, p_stop, p_kind, p_mime, length(raw), lower(p_sha256), raw, at_) returning id into id_;
  return id_;
end $$;

create function public.trp_proof_get(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare p public.trp_proofs;
begin
  if auth.uid() is null or not public.has_module('transport') then raise exception 'droit insuffisant'; end if;
  select * into p from public.trp_proofs where id = p_id and tenant_id = public.auth_tenant();
  if not found or not public.trp_in_scope(p.trip_id) then raise exception 'preuve introuvable'; end if;
  return encode(p.data, 'base64');
end $$;

-- ===================== Registre de synchronisation =====================
create table public.trp_sync_ops (
  id uuid primary key default gen_random_uuid(), tenant_id uuid not null, op_id uuid not null,
  kind text not null, status text not null check (status in ('applied','rejected')), error text check (length(error) <= 300),
  client_at timestamptz, received_at timestamptz not null default now(), actor uuid default auth.uid(), device text check (length(device) <= 80),
  unique (tenant_id, op_id)
);
create index on public.trp_sync_ops (tenant_id, actor, received_at desc);
create trigger trp_sync_ops_immutable before update or delete on public.trp_sync_ops for each row execute function public.trp_proofs_immutable();

-- Applique un lot d'opérations dans l'ordre. Chaque opération est isolée (sous-transaction) et enregistrée une seule fois.
-- Un rejeu du même op_id ne ré-exécute rien et renvoie le résultat d'origine.
create function public.trp_sync_apply(p_ops jsonb, p_device text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o jsonb; opid uuid; k text; res jsonb := '[]'::jsonb; prev public.trp_sync_ops; err text; cat timestamptz;
begin
  if auth.uid() is null or not public.has_module('transport','write') then raise exception 'droit insuffisant'; end if;
  if jsonb_typeof(p_ops) <> 'array' then raise exception 'lot invalide'; end if;
  if jsonb_array_length(p_ops) > 200 then raise exception '200 opérations maximum par lot'; end if;
  -- verrous pris dans un ordre stable : deux lots identiques simultanés ne s'interbloquent pas et ne s'appliquent qu'une fois
  perform pg_advisory_xact_lock(hashtextextended(t::text || (x ->> 'op_id'), 32))
    from (select x from jsonb_array_elements(p_ops) x where x ->> 'op_id' ~ '^[0-9a-f-]{36}$' order by x ->> 'op_id') s;
  for o in select * from jsonb_array_elements(p_ops) loop
    begin opid := (o ->> 'op_id')::uuid; exception when others then raise exception 'identifiant d''opération invalide'; end;
    k := o ->> 'kind';
    select * into prev from public.trp_sync_ops where tenant_id = t and op_id = opid;
    if found then
      res := res || jsonb_build_object('op_id', opid, 'status', prev.status, 'error', prev.error, 'duplicate', true);
      continue;
    end if;
    err := null;
    begin
      cat := nullif(o ->> 'client_at', '')::timestamptz;
      if k = 'trip_start' then perform public.trp_start_trip((o ->> 'trip')::uuid);
      elsif k = 'position' then perform public.trp_position_report((o ->> 'trip')::uuid, (o ->> 'lat')::numeric, (o ->> 'lng')::numeric, cat, 'navigateur', (o ->> 'accuracy')::numeric, (o ->> 'speed')::numeric, (o ->> 'heading')::integer);
      elsif k = 'event' then perform public.trp_trip_event_add((o ->> 'trip')::uuid, o ->> 'event_kind', o ->> 'note', o ->> 'receiver', cat, (o ->> 'lat')::numeric, (o ->> 'lng')::numeric, (o ->> 'accuracy')::numeric);
      elsif k = 'depart' then perform public.trp_tour_depart((o ->> 'tour')::uuid, cat);
      elsif k = 'deliver' then perform public.trp_stop_deliver((o ->> 'stop')::uuid, o -> 'lines', o ->> 'receiver', o ->> 'note', cat);
      elsif k = 'fail' then perform public.trp_stop_fail((o ->> 'stop')::uuid, o ->> 'reason', o ->> 'note', cat);
      elsif k = 'proof' then perform public.trp_proof_add((o ->> 'stop')::uuid, o ->> 'proof_kind', o ->> 'mime', o ->> 'data', o ->> 'sha256', cat);
      else raise exception 'type d''opération inconnu';
      end if;
    exception
      when deadlock_detected or serialization_failure or lock_not_available then raise;   -- transitoire : le client rejoue le lot
      when others then err := left(sqlerrm, 300);
    end;
    insert into public.trp_sync_ops(tenant_id, op_id, kind, status, error, client_at, device)
      values (t, opid, left(coalesce(k, '?'), 30), case when err is null then 'applied' else 'rejected' end, err, cat, left(p_device, 80));
    res := res || jsonb_build_object('op_id', opid, 'status', case when err is null then 'applied' else 'rejected' end, 'error', err, 'duplicate', false);
  end loop;
  return jsonb_build_object('server_time', now(), 'results', res);
end $$;

create function public.trp_server_time() returns timestamptz language sql stable security definer set search_path = '' as $$ select now() $$;

-- ===================== Droits =====================
alter table public.trp_proofs enable row level security;
alter table public.trp_sync_ops enable row level security;
revoke all on public.trp_proofs, public.trp_sync_ops from anon;
revoke all on public.trp_proofs, public.trp_sync_ops from authenticated;
grant select (id, tenant_id, trip_id, stop_id, kind, mime, size_bytes, sha256, taken_at, created_by, created_at) on public.trp_proofs to authenticated;
grant select on public.trp_sync_ops to authenticated;
create policy trp_proofs_s on public.trp_proofs for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and public.trp_in_scope(trip_id));
create policy trp_sync_ops_s on public.trp_sync_ops for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('transport') and (actor = auth.uid() or (public.auth_rank() >= 2 and public.scope_all())));
create trigger audit_trp_proofs after insert on public.trp_proofs for each row execute function public.audit_row('transport');

revoke execute on function public.trp_tour_depart(uuid, timestamptz), public.trp_stop_deliver(uuid, jsonb, text, text, timestamptz), public.trp_stop_fail(uuid, text, text, timestamptz),
  public.trp_proof_add(uuid, text, text, text, text, timestamptz), public.trp_proof_get(uuid), public.trp_sync_apply(jsonb, text), public.trp_server_time(),
  public.trp_proofs_immutable() from public, anon;
grant execute on function public.trp_tour_depart(uuid, timestamptz), public.trp_stop_deliver(uuid, jsonb, text, text, timestamptz), public.trp_stop_fail(uuid, text, text, timestamptz),
  public.trp_proof_add(uuid, text, text, text, text, timestamptz), public.trp_proof_get(uuid), public.trp_sync_apply(jsonb, text), public.trp_server_time() to authenticated;
revoke execute on function public.trp_proofs_immutable() from authenticated;
