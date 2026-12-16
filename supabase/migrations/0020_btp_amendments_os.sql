-- J24 BTP : avenants, ordres de service, DPGF
-- Avenant approuvé = marché et délai révisés par procédure (jamais en écriture directe). OS numérotés, non modifiables.

create table public.btp_amendments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  number integer not null default 0,
  title text not null check (length(title) between 3 and 200),
  reason text check (length(reason) <= 1000),
  amount_delta numeric(15,0) not null default 0,           -- signé : plus-value / moins-value (HT)
  days_delta integer not null default 0 check (days_delta between -3650 and 3650),
  status text not null default 'brouillon' check (status in ('brouillon','soumis','approuve','refuse')),
  submitted_at timestamptz, decided_by uuid, decided_at timestamptz, decision_note text check (length(decision_note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, number)
);
create index on public.btp_amendments (tenant_id, project_id, status);

create table public.btp_service_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  number integer not null default 0,
  kind text not null check (kind in ('demarrage','arret','reprise','modification','autre')),
  issued_on date not null default current_date,
  effective_on date not null default current_date,
  description text not null check (length(description) between 3 and 1000),
  amendment_id uuid,
  notified_on date,                                         -- accusé de réception par l'entreprise / le client
  issued_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (amendment_id, tenant_id) references public.btp_amendments(id, tenant_id) on delete set null (amendment_id),
  unique (id, tenant_id), unique (project_id, number),
  check (notified_on is null or notified_on >= issued_on)
);
create index on public.btp_service_orders (tenant_id, project_id);

-- Garde avenants : numérotation, statut par procédure, brouillon seul modifiable
create function public.btp_amend_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'brouillon' or new.decided_by is not null then raise exception 'décision par procédure'; end if;
    select coalesce(max(number), 0) + 1 into new.number from public.btp_amendments where project_id = new.project_id;
  else
    if (new.status, new.decided_by, new.decided_at, new.submitted_at, new.number) is distinct from (old.status, old.decided_by, old.decided_at, old.submitted_at, old.number)
       and coalesce(current_setting('btp.internal', true), '') <> '1' then raise exception 'décision par procédure'; end if;
    if old.status <> 'brouillon' and (new.title, new.reason, new.amount_delta, new.days_delta) is distinct from (old.title, old.reason, old.amount_delta, old.days_delta) then
      raise exception 'avenant soumis : non modifiable'; end if;
  end if;
  return new;
end $$;
create trigger btp_amend_guard before insert or update on public.btp_amendments for each row execute function public.btp_amend_guard();
create function public.btp_amend_nodelete() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status <> 'brouillon' and pg_trigger_depth() = 1 then raise exception 'avenant soumis : non supprimable'; end if;
  return old;
end $$;
create trigger btp_amend_nodelete before delete on public.btp_amendments for each row execute function public.btp_amend_nodelete();

-- Garde OS : numérotation, aucune modification sauf accusé de réception, jamais supprimé
create function public.btp_os_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.notified_on is not null then raise exception 'accusé par procédure'; end if;
    select coalesce(max(number), 0) + 1 into new.number from public.btp_service_orders where project_id = new.project_id;
  elsif tg_op = 'UPDATE' then
    if (new.kind, new.issued_on, new.effective_on, new.description, new.amendment_id, new.number, new.project_id) is distinct from
       (old.kind, old.issued_on, old.effective_on, old.description, old.amendment_id, old.number, old.project_id) then raise exception 'ordre de service non modifiable'; end if;
    if new.notified_on is distinct from old.notified_on and coalesce(current_setting('btp.internal', true), '') <> '1' then raise exception 'accusé par procédure'; end if;
  else
    if pg_trigger_depth() = 1 then raise exception 'ordre de service non supprimable'; end if;
    return old;
  end if;
  return new;
end $$;
create trigger btp_os_guard before insert or update or delete on public.btp_service_orders for each row execute function public.btp_os_guard();

-- Audit + RLS
create trigger audit_btp_amendments after insert or update or delete on public.btp_amendments for each row execute function public.audit_row('btp');
create trigger audit_btp_service_orders after insert or update or delete on public.btp_service_orders for each row execute function public.audit_row('btp');
alter table public.btp_amendments enable row level security;
alter table public.btp_service_orders enable row level security;
revoke all on public.btp_amendments, public.btp_service_orders from anon;
create policy btp_amendments_s on public.btp_amendments for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_service_orders_s on public.btp_service_orders for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
-- Écriture directe : brouillon d'avenant uniquement (chiffrage = périmètre complet). OS : uniquement via procédure.
create policy btp_amendments_i on public.btp_amendments for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all());
create policy btp_amendments_u on public.btp_amendments for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all() and status = 'brouillon')
  with check (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all());
create policy btp_amendments_d on public.btp_amendments for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write') and public.scope_all() and status = 'brouillon');
revoke insert, update, delete on public.btp_service_orders from authenticated;
revoke update on public.btp_amendments from authenticated;
grant update (title, reason, amount_delta, days_delta) on public.btp_amendments to authenticated;

-- Soumission d'un avenant (chiffrage)
create function public.btp_amend_submit(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare a record;
begin
  select * into a from public.btp_amendments where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'avenant introuvable'; end if;
  perform public.btp_eng_check(a.project_id, 'write', 2);
  if not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if a.status <> 'brouillon' then raise exception 'avenant déjà soumis'; end if;
  if a.amount_delta = 0 and a.days_delta = 0 then raise exception 'avenant sans incidence (montant ou délai)'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_amendments set status = 'soumis', submitted_at = now() where id = p_id;
end $$;

-- Décision direction : approuvé => marché et délai révisés. Plus-value : validation selon le seuil (depense_exceptionnelle).
-- Retour : 'approuve' | 'refuse' | 'en_attente' (validation requise)
create function public.btp_amend_decide(p_id uuid, p_approve boolean, p_note text default null) returns text language plpgsql security definer set search_path = '' as $$
declare a record; pr record;
begin
  select * into a from public.btp_amendments where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'avenant introuvable'; end if;
  perform public.btp_eng_check(a.project_id, 'write', 3);
  if a.status <> 'soumis' then raise exception 'avenant non soumis ou déjà décidé'; end if;
  perform set_config('btp.internal', '1', true);
  if not p_approve then
    if length(trim(coalesce(p_note, ''))) < 3 then raise exception 'motif de refus obligatoire'; end if;
    update public.btp_amendments set status = 'refuse', decided_by = auth.uid(), decided_at = now(), decision_note = left(trim(p_note), 500) where id = p_id;
    return 'refuse';
  end if;
  select * into pr from public.btp_projects where id = a.project_id and tenant_id = a.tenant_id for update;
  if pr.contract_amount + a.amount_delta < 0 then raise exception 'moins-value supérieure au marché'; end if;
  if a.amount_delta > 0 and not public.gate_approval('depense_exceptionnelle', 'btp', 'btp_amendments', p_id::text, 'Avenant n°' || a.number || ' : ' || left(a.title, 120), a.amount_delta) then
    return 'en_attente'; end if;
  update public.btp_projects set contract_amount = contract_amount + a.amount_delta,
    end_date = case when end_date is null then null else end_date + a.days_delta end where id = a.project_id;
  update public.btp_amendments set status = 'approuve', decided_by = auth.uid(), decided_at = now(), decision_note = left(trim(coalesce(p_note, '')), 500) where id = p_id;
  return 'approuve';
end $$;

-- Émission d'un ordre de service (numéroté). Démarrage/arrêt/reprise pilotent le statut du chantier.
create function public.btp_os_issue(p_project uuid, p_kind text, p_effective date, p_description text, p_amendment uuid default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid; pr record;
begin
  perform public.btp_eng_check(p_project, 'write', 2);
  if not public.scope_all() then raise exception 'droit insuffisant'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = public.auth_tenant();
  if p_amendment is not null and not exists (select 1 from public.btp_amendments where id = p_amendment and project_id = p_project and tenant_id = public.auth_tenant() and status = 'approuve') then
    raise exception 'avenant approuvé requis pour un OS de modification'; end if;
  if p_kind = 'modification' and p_amendment is null then raise exception 'OS de modification : avenant approuvé requis'; end if;
  if p_kind = 'demarrage' and exists (select 1 from public.btp_service_orders where project_id = p_project and kind = 'demarrage') then raise exception 'OS de démarrage déjà émis'; end if;
  if p_kind = 'reprise' and pr.status <> 'suspendu' then raise exception 'reprise : chantier non suspendu'; end if;
  if p_kind = 'arret' and pr.status <> 'en_cours' then raise exception 'arrêt : chantier non en cours'; end if;
  insert into public.btp_service_orders(project_id, kind, effective_on, description, amendment_id) values (p_project, p_kind, coalesce(p_effective, current_date), trim(p_description), p_amendment) returning id into v;
  perform set_config('btp.internal', '1', true);
  if p_kind in ('demarrage','reprise') then update public.btp_projects set status = 'en_cours', start_date = coalesce(start_date, coalesce(p_effective, current_date)) where id = p_project;
  elsif p_kind = 'arret' then update public.btp_projects set status = 'suspendu' where id = p_project; end if;
  return v;
end $$;

-- Accusé de réception d'un OS
create function public.btp_os_notify(p_id uuid, p_on date default current_date) returns void language plpgsql security definer set search_path = '' as $$
declare o record;
begin
  select * into o from public.btp_service_orders where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'OS introuvable'; end if;
  perform public.btp_eng_check(o.project_id, 'write', 1);
  if o.notified_on is not null then raise exception 'accusé déjà enregistré'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_service_orders set notified_on = coalesce(p_on, current_date) where id = p_id;
end $$;

-- DPGF : décomposition du prix global et forfaitaire (ouvrages par lot)
create view public.btp_dpgf with (security_invoker = true) as
select w.tenant_id, w.project_id, l.code as lot_code, l.name as lot_name, w.code, w.designation, w.unit, w.qty, w.unit_price, w.amount, l.sort as lot_sort, w.sort
from public.btp_works w join public.btp_lots l on l.id = w.lot_id and l.tenant_id = w.tenant_id;

revoke execute on function public.btp_amend_submit(uuid), public.btp_amend_decide(uuid,boolean,text), public.btp_os_issue(uuid,text,date,text,uuid), public.btp_os_notify(uuid,date) from public, anon;
grant execute on function public.btp_amend_submit(uuid), public.btp_amend_decide(uuid,boolean,text), public.btp_os_issue(uuid,text,date,text,uuid), public.btp_os_notify(uuid,date) to authenticated;
grant select on public.btp_dpgf to authenticated;
revoke all on public.btp_dpgf from anon;
revoke truncate, references, trigger on public.btp_amendments, public.btp_service_orders, public.btp_dpgf from anon, authenticated;
