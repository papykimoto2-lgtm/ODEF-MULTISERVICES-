-- J32 : noyau de calculs BTP reproductibles, versionnés et auditables.
-- Les résultats sont des aides au calcul ; la validation technique reste une décision humaine.
create table public.btp_calculations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  formula_code text not null check (formula_code in (
    'volume_prism', 'earthwork_average_end_area', 'rebar_mass', 'longitudinal_slope', 'manning_open_channel'
  )),
  formula_version smallint not null default 1 check (formula_version > 0),
  inputs jsonb not null check (jsonb_typeof(inputs) = 'object'),
  outputs jsonb not null check (jsonb_typeof(outputs) = 'object'),
  units jsonb not null check (jsonb_typeof(units) = 'object'),
  assumptions text not null check (length(assumptions) between 3 and 2000),
  reference_code text check (reference_code is null or length(reference_code) <= 120),
  status text not null default 'draft' check (status in ('draft','validated','rejected')),
  review_note text check (review_note is null or length(review_note) <= 1000),
  calculated_by uuid not null default auth.uid(),
  calculated_at timestamptz not null default now(),
  reviewed_by uuid,
  reviewed_at timestamptz,
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id),
  check ((status = 'draft' and reviewed_by is null and reviewed_at is null)
      or (status in ('validated','rejected') and reviewed_by is not null and reviewed_at is not null))
);
create index btp_calculations_project_idx
  on public.btp_calculations (tenant_id, project_id, calculated_at desc);
create index btp_calculations_formula_idx
  on public.btp_calculations (tenant_id, formula_code, calculated_at desc);

alter table public.btp_calculations enable row level security;
create policy btp_calculations_read on public.btp_calculations
  for select to authenticated
  using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
revoke all on public.btp_calculations from anon;
revoke insert, update, delete on public.btp_calculations from authenticated;
grant select on public.btp_calculations to authenticated;

create function public.btp_calculation_compute(p_formula text, p_inputs jsonb)
returns jsonb
language plpgsql immutable security invoker set search_path = ''
as $$
declare
  v_a numeric; v_b numeric; v_c numeric; v_d numeric; v_result numeric;
  v_required text[];
begin
  if p_inputs is null or jsonb_typeof(p_inputs) <> 'object' then
    raise exception 'les paramètres doivent être un objet JSON';
  end if;

  case p_formula
    when 'volume_prism' then
      v_required := array['n','length_m','width_m','height_m'];
      if not (p_inputs ?& v_required) then raise exception 'paramètres requis : n, length_m, width_m, height_m'; end if;
      v_a := (p_inputs->>'n')::numeric;
      v_b := (p_inputs->>'length_m')::numeric;
      v_c := (p_inputs->>'width_m')::numeric;
      v_d := (p_inputs->>'height_m')::numeric;
      if v_a <= 0 or v_b <= 0 or v_c <= 0 or v_d <= 0 then raise exception 'dimensions et quantité strictement positives requises'; end if;
      v_result := round(v_a * v_b * v_c * v_d, 6);
      return jsonb_build_object('volume_m3',v_result);

    when 'earthwork_average_end_area' then
      v_required := array['area_start_m2','area_end_m2','length_m'];
      if not (p_inputs ?& v_required) then raise exception 'paramètres requis : area_start_m2, area_end_m2, length_m'; end if;
      v_a := (p_inputs->>'area_start_m2')::numeric;
      v_b := (p_inputs->>'area_end_m2')::numeric;
      v_c := (p_inputs->>'length_m')::numeric;
      if v_a < 0 or v_b < 0 or v_c <= 0 or (v_a + v_b) = 0 then raise exception 'sections positives ou nulles et longueur positive requises'; end if;
      v_result := round(((v_a + v_b) / 2) * v_c, 6);
      return jsonb_build_object('volume_m3',v_result);

    when 'rebar_mass' then
      v_required := array['diameter_mm','length_m','quantity'];
      if not (p_inputs ?& v_required) then raise exception 'paramètres requis : diameter_mm, length_m, quantity'; end if;
      v_a := (p_inputs->>'diameter_mm')::numeric;
      v_b := (p_inputs->>'length_m')::numeric;
      v_c := (p_inputs->>'quantity')::numeric;
      if v_a <= 0 or v_b <= 0 or v_c <= 0 or v_a > 80 then raise exception 'diamètre (0,80 mm], longueur et quantité positives requises'; end if;
      v_result := round((v_a * v_a / 162) * v_b * v_c, 6);
      return jsonb_build_object('mass_kg',v_result,'unit_mass_kg_m',round(v_a * v_a / 162,6));

    when 'longitudinal_slope' then
      v_required := array['delta_elevation_m','horizontal_distance_m'];
      if not (p_inputs ?& v_required) then raise exception 'paramètres requis : delta_elevation_m, horizontal_distance_m'; end if;
      v_a := (p_inputs->>'delta_elevation_m')::numeric;
      v_b := (p_inputs->>'horizontal_distance_m')::numeric;
      if v_b <= 0 then raise exception 'distance horizontale strictement positive requise'; end if;
      v_result := round((v_a / v_b) * 100, 6);
      return jsonb_build_object('slope_percent',v_result,'slope_ratio',round(v_a / v_b,8));

    when 'manning_open_channel' then
      v_required := array['roughness_n','area_m2','hydraulic_radius_m','slope_m_m'];
      if not (p_inputs ?& v_required) then raise exception 'paramètres requis : roughness_n, area_m2, hydraulic_radius_m, slope_m_m'; end if;
      v_a := (p_inputs->>'roughness_n')::numeric;
      v_b := (p_inputs->>'area_m2')::numeric;
      v_c := (p_inputs->>'hydraulic_radius_m')::numeric;
      v_d := (p_inputs->>'slope_m_m')::numeric;
      if v_a <= 0 or v_b <= 0 or v_c <= 0 or v_d <= 0 then raise exception 'n, section, rayon hydraulique et pente doivent être strictement positifs'; end if;
      v_result := round((1 / v_a) * v_b * power(v_c, (2::numeric/3::numeric)) * sqrt(v_d), 8);
      return jsonb_build_object('discharge_m3_s',v_result,'velocity_m_s',round(v_result / v_b,8));

    else
      raise exception 'formule non prise en charge : %', p_formula;
  end case;
end $$;
revoke all on function public.btp_calculation_compute(text,jsonb) from public, anon, authenticated;

create function public.btp_calculations_guard()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'draft' or new.reviewed_by is not null or new.reviewed_at is not null then
      raise exception 'une note de calcul doit être créée en brouillon';
    end if;
    return new;
  end if;
  if current_setting('btp.calculation_internal', true) is distinct from '1' then
    raise exception 'modification directe interdite : utiliser la procédure de revue';
  end if;
  if (new.id,new.tenant_id,new.project_id,new.formula_code,new.formula_version,new.inputs,new.outputs,new.units,
      new.assumptions,new.reference_code,new.calculated_by,new.calculated_at)
     is distinct from
     (old.id,old.tenant_id,old.project_id,old.formula_code,old.formula_version,old.inputs,old.outputs,old.units,
      old.assumptions,old.reference_code,old.calculated_by,old.calculated_at) then
    raise exception 'données de calcul immuables ; créer une nouvelle note';
  end if;
  if old.status <> 'draft' then raise exception 'revue déjà clôturée'; end if;
  return new;
end $$;
create trigger btp_calculations_guard
  before insert or update on public.btp_calculations
  for each row execute function public.btp_calculations_guard();
create trigger audit_btp_calculations
  after insert or update on public.btp_calculations
  for each row execute function public.audit_row('btp');

create function public.btp_calculate(
  p_project uuid, p_formula text, p_inputs jsonb,
  p_assumptions text, p_reference text default null
) returns uuid
language plpgsql security definer set search_path = ''
as $$
declare v_outputs jsonb; v_units jsonb; v_id uuid;
begin
  perform public.btp_eng_check(p_project,'write',1);
  if p_assumptions is null or length(trim(p_assumptions)) < 3 then
    raise exception 'les hypothèses et conditions de calcul sont obligatoires';
  end if;
  if p_reference is not null and length(p_reference) > 120 then raise exception 'référence trop longue'; end if;
  v_outputs := public.btp_calculation_compute(p_formula,p_inputs);
  v_units := case p_formula
    when 'volume_prism' then jsonb_build_object('volume_m3','m³','length_m','m','width_m','m','height_m','m')
    when 'earthwork_average_end_area' then jsonb_build_object('volume_m3','m³','area_start_m2','m²','area_end_m2','m²','length_m','m')
    when 'rebar_mass' then jsonb_build_object('mass_kg','kg','unit_mass_kg_m','kg/m','diameter_mm','mm','length_m','m')
    when 'longitudinal_slope' then jsonb_build_object('slope_percent','%','delta_elevation_m','m','horizontal_distance_m','m')
    when 'manning_open_channel' then jsonb_build_object('discharge_m3_s','m³/s','velocity_m_s','m/s','area_m2','m²','hydraulic_radius_m','m')
    else '{}'::jsonb
  end;
  insert into public.btp_calculations(project_id,formula_code,inputs,outputs,units,assumptions,reference_code)
    values (p_project,p_formula,p_inputs,v_outputs,v_units,trim(p_assumptions),nullif(trim(p_reference),'')) returning id into v_id;
  perform public.log_action('calculation.created','btp','btp_calculations',v_id::text,
    jsonb_build_object('project_id',p_project,'formula_code',p_formula,'formula_version',1));
  return v_id;
end $$;

create function public.btp_calculation_review(p_calculation uuid,p_decision text,p_note text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare c record;
begin
  select * into c from public.btp_calculations
    where id=p_calculation and tenant_id=public.auth_tenant() for update;
  if not found then raise exception 'note de calcul introuvable'; end if;
  perform public.btp_eng_check(c.project_id,'write',2);
  if c.status <> 'draft' then raise exception 'note déjà revue'; end if;
  if p_decision not in ('validated','rejected') then raise exception 'décision invalide'; end if;
  if p_note is not null and length(p_note)>1000 then raise exception 'commentaire trop long'; end if;
  perform set_config('btp.calculation_internal','1',true);
  update public.btp_calculations
    set status=p_decision, review_note=nullif(trim(p_note),''), reviewed_by=auth.uid(), reviewed_at=now()
    where id=p_calculation;
  perform public.log_action('calculation.reviewed','btp','btp_calculations',p_calculation::text,
    jsonb_build_object('decision',p_decision,'note',p_note));
end $$;

revoke all on function public.btp_calculate(uuid,text,jsonb,text,text) from public, anon;
revoke all on function public.btp_calculation_review(uuid,text,text) from public, anon;
grant execute on function public.btp_calculate(uuid,text,jsonb,text,text) to authenticated;
grant execute on function public.btp_calculation_review(uuid,text,text) to authenticated;

comment on table public.btp_calculations is
'Notes de calcul BTP versionnées : entrées, résultats, unités, hypothèses, référence, revue technique et journalisation. Les formules ne remplacent pas une validation par ingénieur habilité.';

-- Aucun privilège structurel pour les rôles API sur les tables métier.
revoke truncate, references, trigger on public.btp_calculations from anon, authenticated;
revoke truncate, references, trigger on public.btp_domain_catalog from anon, authenticated;
revoke truncate, references, trigger on public.btp_discipline_catalog from anon, authenticated;
revoke truncate, references, trigger on public.btp_project_classifications from anon, authenticated;
