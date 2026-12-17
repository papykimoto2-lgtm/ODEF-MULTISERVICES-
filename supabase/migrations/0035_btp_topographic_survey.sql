-- J33 : levés topographiques géoréférencés, contrôlés et traçables.
create table public.btp_survey_sessions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  survey_code text not null check (length(survey_code) between 2 and 40),
  survey_date date not null default current_date,
  method text not null check (method in ('station_totale','gnss','nivellement','drone','mixte','manuel')),
  instrument text check (instrument is null or length(instrument) <= 160),
  operator_name text not null check (length(operator_name) between 2 and 160),
  coordinate_reference text not null check (length(coordinate_reference) between 3 and 120),
  horizontal_epsg integer check (horizontal_epsg is null or horizontal_epsg between 1000 and 999999),
  vertical_datum text not null check (length(vertical_datum) between 3 and 120),
  linear_unit text not null default 'm' check (linear_unit = 'm'),
  status text not null default 'draft' check (status in ('draft','validated')),
  notes text check (notes is null or length(notes) <= 2000),
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  validated_by uuid,
  validated_at timestamptz,
  foreign key (project_id,tenant_id) references public.btp_projects(id,tenant_id) on delete cascade,
  unique (id,tenant_id,project_id),
  unique (tenant_id,project_id,survey_code),
  check ((status='draft' and validated_by is null and validated_at is null)
      or (status='validated' and validated_by is not null and validated_at is not null))
);
create index btp_survey_sessions_project_idx
  on public.btp_survey_sessions(tenant_id,project_id,survey_date desc);

create table public.btp_survey_points (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  session_id uuid not null,
  point_code text not null check (length(point_code) between 1 and 40),
  point_kind text not null check (point_kind in ('control','detail','axis','terrain','structure')),
  easting_m numeric(14,4) not null check (easting_m between -100000000 and 100000000),
  northing_m numeric(14,4) not null check (northing_m between -100000000 and 100000000),
  elevation_m numeric(12,4) not null check (elevation_m between -12000 and 100000),
  horizontal_accuracy_mm numeric(10,3) not null check (horizontal_accuracy_mm between 0 and 100000),
  vertical_accuracy_mm numeric(10,3) not null check (vertical_accuracy_mm between 0 and 100000),
  point_description text check (point_description is null or length(point_description) <= 500),
  observed_at timestamptz,
  raw_observation jsonb not null default '{}'::jsonb check (jsonb_typeof(raw_observation)='object'),
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (session_id,tenant_id,project_id)
    references public.btp_survey_sessions(id,tenant_id,project_id) on delete cascade,
  unique (id,tenant_id,project_id),
  unique (session_id,point_code)
);
create index btp_survey_points_session_idx
  on public.btp_survey_points(tenant_id,session_id,point_kind,point_code);

create table public.btp_survey_computations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  session_id uuid not null,
  from_point_id uuid not null,
  to_point_id uuid not null,
  formula_code text not null default 'inverse_geodesic_grid_v1' check (formula_code='inverse_geodesic_grid_v1'),
  outputs jsonb not null check (jsonb_typeof(outputs)='object'),
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (session_id,tenant_id,project_id)
    references public.btp_survey_sessions(id,tenant_id,project_id) on delete cascade,
  foreign key (from_point_id,tenant_id,project_id)
    references public.btp_survey_points(id,tenant_id,project_id) on delete restrict,
  foreign key (to_point_id,tenant_id,project_id)
    references public.btp_survey_points(id,tenant_id,project_id) on delete restrict,
  check (from_point_id <> to_point_id)
);
create index btp_survey_computations_project_idx
  on public.btp_survey_computations(tenant_id,project_id,created_at desc);

alter table public.btp_survey_sessions enable row level security;
alter table public.btp_survey_points enable row level security;
alter table public.btp_survey_computations enable row level security;

create policy btp_survey_sessions_read on public.btp_survey_sessions
  for select to authenticated using (tenant_id=public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_survey_sessions_write on public.btp_survey_sessions
  for insert to authenticated with check (tenant_id=public.auth_tenant() and public.has_module('btp','write') and public.btp_in_scope(project_id));
create policy btp_survey_sessions_update on public.btp_survey_sessions
  for update to authenticated using (tenant_id=public.auth_tenant() and public.has_module('btp','write') and public.btp_in_scope(project_id))
  with check (tenant_id=public.auth_tenant() and public.has_module('btp','write') and public.btp_in_scope(project_id));

create policy btp_survey_points_read on public.btp_survey_points
  for select to authenticated using (tenant_id=public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_survey_points_write on public.btp_survey_points
  for insert to authenticated with check (tenant_id=public.auth_tenant() and public.has_module('btp','write') and public.btp_in_scope(project_id));
create policy btp_survey_points_update on public.btp_survey_points
  for update to authenticated using (tenant_id=public.auth_tenant() and public.has_module('btp','write') and public.btp_in_scope(project_id))
  with check (tenant_id=public.auth_tenant() and public.has_module('btp','write') and public.btp_in_scope(project_id));

create policy btp_survey_computations_read on public.btp_survey_computations
  for select to authenticated using (tenant_id=public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));

revoke all on public.btp_survey_sessions,public.btp_survey_points,public.btp_survey_computations from anon;
grant select,insert,update on public.btp_survey_sessions,public.btp_survey_points to authenticated;
grant select on public.btp_survey_computations to authenticated;
revoke delete on public.btp_survey_sessions,public.btp_survey_points from authenticated;

create function public.btp_survey_session_guard()
returns trigger language plpgsql set search_path=''
as $$
begin
  if tg_op='UPDATE' then
    if old.status='validated' then raise exception 'levé validé : session verrouillée'; end if;
    if new.status is distinct from old.status
       and current_setting('btp.survey_internal',true) is distinct from '1' then
      raise exception 'statut modifiable uniquement par procédure';
    end if;
  end if;
  return new;
end $$;
create trigger btp_survey_session_guard
  before update on public.btp_survey_sessions
  for each row execute function public.btp_survey_session_guard();

create function public.btp_survey_point_guard()
returns trigger language plpgsql set search_path=''
as $$
declare v_status text;
begin
  select status into v_status from public.btp_survey_sessions
    where id=new.session_id and tenant_id=new.tenant_id and project_id=new.project_id;
  if not found then raise exception 'session de levé introuvable'; end if;
  if v_status<>'draft' then raise exception 'levé validé : points verrouillés'; end if;
  return new;
end $$;
create trigger btp_survey_point_guard
  before insert or update on public.btp_survey_points
  for each row execute function public.btp_survey_point_guard();

create function public.btp_survey_session_validate(p_session uuid)
returns void language plpgsql security definer set search_path=''
as $$
declare s record; v_control int; v_detail int; v_bad int;
begin
  select * into s from public.btp_survey_sessions
    where id=p_session and tenant_id=public.auth_tenant() for update;
  if not found then raise exception 'session de levé introuvable'; end if;
  perform public.btp_eng_check(s.project_id,'write',2);
  if s.status<>'draft' then raise exception 'session déjà validée'; end if;
  select count(*) filter(where point_kind='control'),
         count(*) filter(where point_kind in ('detail','axis','terrain','structure')),
         count(*) filter(where horizontal_accuracy_mm is null or vertical_accuracy_mm is null)
    into v_control,v_detail,v_bad
    from public.btp_survey_points where session_id=p_session and tenant_id=s.tenant_id;
  if v_control<2 then raise exception 'au moins deux points de contrôle sont requis'; end if;
  if v_detail<1 then raise exception 'au moins un point de détail est requis'; end if;
  if v_bad>0 then raise exception 'précisions de mesure incomplètes'; end if;
  perform set_config('btp.survey_internal','1',true);
  update public.btp_survey_sessions
    set status='validated',validated_by=auth.uid(),validated_at=now()
    where id=p_session;
  perform public.log_action('survey.validated','btp','btp_survey_sessions',p_session::text,
    jsonb_build_object('control_points',v_control,'detail_points',v_detail,'coordinate_reference',s.coordinate_reference));
end $$;
revoke all on function public.btp_survey_session_validate(uuid) from public,anon;
grant execute on function public.btp_survey_session_validate(uuid) to authenticated;

create function public.btp_survey_inverse(p_from uuid,p_to uuid)
returns uuid language plpgsql security definer set search_path=''
as $$
declare a record; b record; v_h numeric; v_d3 numeric; v_dz numeric; v_bearing numeric; v_slope numeric; v_id uuid;
begin
  select p.*,ss.status as session_status into a
    from public.btp_survey_points p join public.btp_survey_sessions ss on ss.id=p.session_id and ss.tenant_id=p.tenant_id
    where p.id=p_from and p.tenant_id=public.auth_tenant();
  if not found then raise exception 'point de départ introuvable'; end if;
  perform public.btp_eng_check(a.project_id,'write',1);
  select p.* into b from public.btp_survey_points p
    where p.id=p_to and p.tenant_id=a.tenant_id and p.project_id=a.project_id and p.session_id=a.session_id;
  if not found then raise exception 'point cible absent de la même session'; end if;
  if a.session_status<>'validated' then raise exception 'valider le levé avant les calculs'; end if;
  v_h:=sqrt(power(b.easting_m-a.easting_m,2)+power(b.northing_m-a.northing_m,2));
  if v_h=0 then raise exception 'distance horizontale nulle : gisement indéfini'; end if;
  v_dz:=b.elevation_m-a.elevation_m;
  v_d3:=sqrt(power(v_h,2)+power(v_dz,2));
  v_bearing:=degrees(atan2(b.easting_m-a.easting_m,b.northing_m-a.northing_m));
  if v_bearing<0 then v_bearing:=v_bearing+360; end if;
  v_slope:=(v_dz/v_h)*100;
  insert into public.btp_survey_computations(project_id,session_id,from_point_id,to_point_id,outputs)
    values (a.project_id,a.session_id,p_from,p_to,
      jsonb_build_object('delta_easting_m',round(b.easting_m-a.easting_m,4),
        'delta_northing_m',round(b.northing_m-a.northing_m,4),
        'delta_elevation_m',round(v_dz,4),
        'horizontal_distance_m',round(v_h,4),
        'spatial_distance_m',round(v_d3,4),
        'bearing_deg_from_north_clockwise',round(v_bearing,6),
        'slope_percent',round(v_slope,6))) returning id into v_id;
  perform public.log_action('survey.inverse_computed','btp','btp_survey_computations',v_id::text,
    jsonb_build_object('session_id',a.session_id,'from_point',p_from,'to_point',p_to));
  return v_id;
end $$;
revoke all on function public.btp_survey_inverse(uuid,uuid) from public,anon;
grant execute on function public.btp_survey_inverse(uuid,uuid) to authenticated;

create trigger audit_btp_survey_sessions
  after insert or update on public.btp_survey_sessions
  for each row execute function public.audit_row('btp');
create trigger audit_btp_survey_points
  after insert or update on public.btp_survey_points
  for each row execute function public.audit_row('btp');
create trigger audit_btp_survey_computations
  after insert on public.btp_survey_computations
  for each row execute function public.audit_row('btp');

comment on table public.btp_survey_sessions is
'Campagnes de levés topographiques : méthode, instrument, système de coordonnées, datum vertical, opérateur et validation.';
comment on table public.btp_survey_points is
'Points topographiques en coordonnées projetées métriques avec altitude et précisions horizontale/verticale.';
