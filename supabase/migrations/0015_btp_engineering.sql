-- J15 : BTP Engineering — lots/ouvrages (DQE), bibliothèque, métrés & quantités réalisées (preuve), documents à révisions
-- immuables, imprévus. Montant = quantité × prix unitaire. Aucun dosage/section imposé : tout est paramétrable et validé par l'humain.

-- ===================== Lots (structure Projet → Phase → Lot → Ouvrage) =====================
create table public.btp_lots (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  phase_id uuid references public.btp_phases(id) on delete set null,
  code text not null check (length(code) between 1 and 20),
  name text not null check (length(name) between 2 and 160),
  sort smallint not null default 0,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, code)
);
create index on public.btp_lots (tenant_id, project_id);

-- ===================== Ouvrages (lignes DQE/BPU) =====================
create table public.btp_works (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  lot_id uuid not null,
  code text not null check (length(code) between 1 and 30),
  designation text not null check (length(designation) between 2 and 300),
  unit text not null check (length(unit) between 1 and 12),
  qty numeric(14,3) not null default 0 check (qty >= 0),
  unit_price numeric(15,2) not null default 0 check (unit_price >= 0),          -- prix de vente unitaire (BPU)
  cost_materials numeric(15,2) not null default 0 check (cost_materials >= 0),   -- déboursé sec unitaire
  cost_labor numeric(15,2) not null default 0 check (cost_labor >= 0),
  cost_equipment numeric(15,2) not null default 0 check (cost_equipment >= 0),
  cost_subcontract numeric(15,2) not null default 0 check (cost_subcontract >= 0),
  site_overhead_rate numeric(5,2) not null default 0 check (site_overhead_rate between 0 and 100),   -- frais de chantier
  general_overhead_rate numeric(5,2) not null default 0 check (general_overhead_rate between 0 and 100), -- frais généraux
  amount numeric(15,0) generated always as (round(qty * unit_price, 0)) stored,
  direct_cost numeric(15,2) generated always as (cost_materials + cost_labor + cost_equipment + cost_subcontract) stored,
  sort smallint not null default 0,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (lot_id, tenant_id) references public.btp_lots(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, code)
);
create index on public.btp_works (tenant_id, project_id, lot_id);
create function public.btp_works_chk() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.btp_lots where id = new.lot_id and tenant_id = new.tenant_id and project_id = new.project_id) then
    raise exception 'lot hors chantier'; end if;
  return new;
end $$;
create trigger btp_works_chk before insert or update on public.btp_works for each row execute function public.btp_works_chk();

-- ===================== Bibliothèque d'ouvrages (paramétrable, sans dosage imposé) =====================
create table public.btp_lib_items (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (length(code) between 1 and 30),
  designation text not null check (length(designation) between 2 and 300),
  unit text not null check (length(unit) between 1 and 12),
  validated boolean not null default false,       -- validation technique avant tout usage en chiffrage
  validated_by uuid, validated_at timestamptz,
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, code)
);
create table public.btp_lib_components (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  item_id uuid not null,
  kind text not null check (kind in ('materiaux','main_oeuvre','materiel','sous_traitance')),
  label text not null check (length(label) between 2 and 160),
  unit text not null check (length(unit) between 1 and 12),
  coef numeric(12,4) not null check (coef >= 0),            -- consommation par unité d'ouvrage (saisie libre)
  unit_cost numeric(15,2) not null default 0 check (unit_cost >= 0),
  foreign key (item_id, tenant_id) references public.btp_lib_items(id, tenant_id) on delete cascade
);
create index on public.btp_lib_components (item_id);

-- ===================== Métrés & quantités réalisées =====================
create table public.btp_measures (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  work_id uuid not null,
  kind text not null default 'prevu' check (kind in ('prevu','realise')),
  revision smallint not null default 0 check (revision >= 0),
  measured_on date not null default current_date,
  label text not null check (length(label) between 2 and 200),
  formula text check (length(formula) <= 200),               -- libellé de la formule (traçabilité)
  n numeric(12,3), l numeric(12,3), w numeric(12,3), h numeric(12,3),
  qty numeric(14,3) generated always as (round(coalesce(n,1) * coalesce(l,1) * coalesce(w,1) * coalesce(h,1), 3)) stored,
  justification text check (length(justification) <= 500),
  proof_path text check (length(proof_path) <= 300 and proof_path !~ '\.\.'),
  validated boolean not null default false, validated_by uuid, validated_at timestamptz,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (work_id, tenant_id) references public.btp_works(id, tenant_id) on delete cascade,
  check (kind = 'prevu' or justification is not null or proof_path is not null)    -- réalisé : toute quantité justifiable
);
create index on public.btp_measures (tenant_id, project_id, work_id, kind);
create function public.btp_measures_chk() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.btp_works where id = new.work_id and tenant_id = new.tenant_id and project_id = new.project_id) then
    raise exception 'ouvrage hors chantier'; end if;
  if tg_op = 'UPDATE' and old.validated and (new.n, new.l, new.w, new.h, new.work_id, new.kind, new.revision) is distinct from (old.n, old.l, old.w, old.h, old.work_id, old.kind, old.revision) then
    raise exception 'métré validé : créer une nouvelle révision'; end if;
  if tg_op = 'INSERT' and (new.validated or new.validated_by is not null) then raise exception 'validation par procédure'; end if;
  return new;
end $$;
create trigger btp_measures_chk before insert or update on public.btp_measures for each row execute function public.btp_measures_chk();

-- ===================== Documents techniques à révisions immuables =====================
create table public.btp_documents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  ref text not null check (length(ref) between 2 and 60),
  title text not null check (length(title) between 2 and 200),
  discipline text not null default 'architecture' check (discipline in ('architecture','structure','electricite','plomberie','cvc','vrd','securite','autre')),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id), unique (project_id, ref)
);
create table public.btp_doc_revisions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  document_id uuid not null,
  indice text not null check (length(indice) between 1 and 10),
  rev_date date not null default current_date,
  author text check (length(author) <= 120),
  status text not null default 'provisoire' check (status in ('provisoire','soumis','approuve','rejete','remplace')),
  file_path text check (length(file_path) <= 300 and file_path !~ '\.\.'),
  note text check (length(note) <= 500),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (document_id, tenant_id) references public.btp_documents(id, tenant_id) on delete cascade,
  unique (document_id, indice)
);
create index on public.btp_doc_revisions (document_id, created_at desc);
-- Immuabilité : seul le statut évolue, jamais le contenu ; une révision n'est jamais supprimée individuellement.
create function public.btp_rev_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'provisoire' then raise exception 'nouvelle révision : statut provisoire'; end if;
    update public.btp_doc_revisions set status = 'remplace' where document_id = new.document_id and status in ('provisoire','soumis','approuve') and id <> new.id;
    return new;
  end if;
  if (new.indice, new.rev_date, new.author, new.file_path, new.note, new.document_id) is distinct from (old.indice, old.rev_date, old.author, old.file_path, old.note, old.document_id) then
    raise exception 'révision immuable : créer un nouvel indice'; end if;
  if new.status is distinct from old.status then
    if old.status = 'remplace' then raise exception 'révision remplacée'; end if;
    if new.status in ('approuve','rejete') and (old.status <> 'soumis' or public.auth_rank() < 2) then raise exception 'approbation : révision soumise, responsable requis'; end if;
    if new.status = 'soumis' and old.status <> 'provisoire' then raise exception 'transition invalide'; end if;
    if new.status = 'provisoire' then raise exception 'transition invalide'; end if;
  end if;
  return new;
end $$;
create trigger btp_rev_guard before insert or update on public.btp_doc_revisions for each row execute function public.btp_rev_guard();
create function public.btp_rev_nodelete() returns trigger language plpgsql as $$
begin
  if pg_trigger_depth() = 1 then raise exception 'révision non supprimable'; end if;
  return old;
end $$;
create trigger btp_rev_nodelete before delete on public.btp_doc_revisions for each row execute function public.btp_rev_nodelete();

-- ===================== Imprévus / retards =====================
create table public.btp_incidents (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null,
  work_id uuid,
  occurred_on date not null default current_date,
  category text not null default 'autre' check (category in ('meteo','approvisionnement','main_oeuvre','materiel','conception','client','securite','autre')),
  cause text not null check (length(cause) between 3 and 500),
  responsible text check (length(responsible) <= 160),
  cost_impact numeric(15,0) not null default 0 check (cost_impact >= 0),
  delay_days integer not null default 0 check (delay_days between 0 and 3650),
  corrective text check (length(corrective) <= 500),
  status text not null default 'ouvert' check (status in ('ouvert','valide','rejete','clos')),
  decided_by uuid, decided_at timestamptz,
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  foreign key (work_id, tenant_id) references public.btp_works(id, tenant_id) on delete set null (work_id)
);
create index on public.btp_incidents (tenant_id, project_id, status);
create function public.btp_incidents_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' and (new.status <> 'ouvert' or new.decided_by is not null) then raise exception 'décision par procédure'; end if;
  if tg_op = 'UPDATE' and (new.status, new.decided_by, new.decided_at) is distinct from (old.status, old.decided_by, old.decided_at) and coalesce(current_setting('btp.internal', true), '') <> '1' then
    raise exception 'décision par procédure'; end if;
  if tg_op = 'UPDATE' and old.status in ('valide','rejete','clos') and (new.cost_impact, new.delay_days, new.cause) is distinct from (old.cost_impact, old.delay_days, old.cause) then
    raise exception 'imprévu décidé : non modifiable'; end if;
  return new;
end $$;
create trigger btp_incidents_guard before insert or update on public.btp_incidents for each row execute function public.btp_incidents_guard();

-- ===================== Audit =====================
do $$
declare t text;
begin
  foreach t in array array['btp_lots','btp_works','btp_lib_items','btp_lib_components','btp_measures','btp_documents','btp_doc_revisions','btp_incidents'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, 'btp');
  end loop;
end $$;

-- ===================== RLS =====================
do $$
declare t text;
begin
  foreach t in array array['btp_lots','btp_works','btp_lib_items','btp_lib_components','btp_measures','btp_documents','btp_doc_revisions','btp_incidents'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
-- Lecture : chantier dans le périmètre (lots, ouvrages, documents, métrés, imprévus) ; bibliothèque : tout le tenant ayant le module
create policy btp_lots_s on public.btp_lots for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_works_s on public.btp_works for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_measures_s on public.btp_measures for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_documents_s on public.btp_documents for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_incidents_s on public.btp_incidents for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.btp_in_scope(project_id));
create policy btp_doc_revisions_s on public.btp_doc_revisions for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp')
  and exists (select 1 from public.btp_documents d where d.id = document_id and public.btp_in_scope(d.project_id)));
create policy btp_lib_items_s on public.btp_lib_items for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.scope_all());
create policy btp_lib_components_s on public.btp_lib_components for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp') and public.scope_all());
-- Écriture : chiffrage, structure et bibliothèque = périmètre complet ; terrain (métrés réalisés, imprévus, révisions) = chantier affecté
do $$
declare x record;
begin
  for x in select * from (values
    ('btp_lots','public.scope_all()'),('btp_works','public.scope_all()'),('btp_lib_items','public.scope_all()'),('btp_lib_components','public.scope_all()'),
    ('btp_measures','public.btp_in_scope(project_id)'),('btp_incidents','public.btp_in_scope(project_id)'),('btp_documents','public.btp_in_scope(project_id)'),
    ('btp_doc_revisions','exists (select 1 from public.btp_documents d where d.id = document_id and public.btp_in_scope(d.project_id))')) v(t, c) loop
    execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'') and %s)', x.t||'_i', x.t, x.c);
    execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'') and %s) with check (tenant_id = public.auth_tenant() and public.has_module(''btp'',''write'') and %s)', x.t||'_u', x.t, x.c, x.c);
    execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp'',''admin'') and %s)', x.t||'_d', x.t, x.c);
  end loop;
end $$;
-- Intégrité : colonnes sensibles toujours pilotées par procédure
revoke update on public.btp_lib_items, public.btp_measures, public.btp_incidents, public.btp_doc_revisions from authenticated;
grant update (code, designation, unit, note) on public.btp_lib_items to authenticated;
grant update (kind, revision, measured_on, label, formula, n, l, w, h, justification, proof_path, work_id) on public.btp_measures to authenticated;
grant update (work_id, occurred_on, category, cause, responsible, cost_impact, delay_days, corrective) on public.btp_incidents to authenticated;
revoke delete on public.btp_doc_revisions from authenticated;

-- ===================== Procédures =====================
create function public.btp_eng_check(p_project uuid, p_level text default 'write', p_rank int default 1) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('btp', p_level) or public.auth_rank() < p_rank or not public.btp_in_scope(p_project)
     or not exists (select 1 from public.btp_projects where id = p_project and tenant_id = public.auth_tenant()) then raise exception 'droit insuffisant'; end if;
end $$;

-- Validation d'un élément de bibliothèque (responsable technique)
create function public.btp_lib_validate(p_item uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('btp','write') or public.auth_rank() < 2 or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  update public.btp_lib_items set validated = true, validated_by = auth.uid(), validated_at = now() where id = p_item and tenant_id = public.auth_tenant();
  if not found then raise exception 'élément introuvable'; end if;
end $$;

-- Ajoute un ouvrage au DQE depuis la bibliothèque (déboursés recalculés depuis les composants ; prix de vente saisi)
create function public.btp_work_from_library(p_lot uuid, p_item uuid, p_qty numeric, p_unit_price numeric, p_site_rate numeric default 0, p_general_rate numeric default 0)
returns uuid language plpgsql security definer set search_path = '' as $$
declare l record; it record; w uuid; n int;
begin
  select * into l from public.btp_lots where id = p_lot and tenant_id = public.auth_tenant();
  if not found then raise exception 'lot introuvable'; end if;
  perform public.btp_eng_check(l.project_id, 'write', 2);
  if not public.scope_all() then raise exception 'droit insuffisant'; end if;
  select * into it from public.btp_lib_items where id = p_item and tenant_id = public.auth_tenant();
  if not found then raise exception 'élément introuvable'; end if;
  if not it.validated then raise exception 'élément non validé techniquement'; end if;
  select count(*)+1 into n from public.btp_works where project_id = l.project_id;
  insert into public.btp_works(project_id, lot_id, code, designation, unit, qty, unit_price, site_overhead_rate, general_overhead_rate,
      cost_materials, cost_labor, cost_equipment, cost_subcontract, sort)
    select l.project_id, p_lot, l.code || '.' || lpad(n::text, 3, '0'), it.designation, it.unit, p_qty, p_unit_price, p_site_rate, p_general_rate,
      coalesce(sum(coef*unit_cost) filter (where kind='materiaux'),0), coalesce(sum(coef*unit_cost) filter (where kind='main_oeuvre'),0),
      coalesce(sum(coef*unit_cost) filter (where kind='materiel'),0), coalesce(sum(coef*unit_cost) filter (where kind='sous_traitance'),0), n
    from public.btp_lib_components where item_id = p_item and tenant_id = public.auth_tenant() returning id into w;
  return w;
end $$;

-- Validation d'un métré/quantité réalisée (responsable) — le métré validé n'est plus modifiable (nouvelle révision)
create function public.btp_measure_validate(p_measure uuid) returns void language plpgsql security definer set search_path = '' as $$
declare m record;
begin
  select * into m from public.btp_measures where id = p_measure and tenant_id = public.auth_tenant();
  if not found then raise exception 'métré introuvable'; end if;
  perform public.btp_eng_check(m.project_id, 'write', 2);
  perform set_config('btp.internal', '1', true);
  update public.btp_measures set validated = true, validated_by = auth.uid(), validated_at = now() where id = p_measure;
end $$;

-- Nouvelle révision d'un métré (copie, indice +1, l'ancienne reste consultable)
create function public.btp_measure_revise(p_measure uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare m record; nid uuid;
begin
  select * into m from public.btp_measures where id = p_measure and tenant_id = public.auth_tenant();
  if not found then raise exception 'métré introuvable'; end if;
  perform public.btp_eng_check(m.project_id, 'write', 1);
  insert into public.btp_measures(project_id, work_id, kind, revision, measured_on, label, formula, n, l, w, h, justification, proof_path)
    values (m.project_id, m.work_id, m.kind, (select max(revision)+1 from public.btp_measures where work_id = m.work_id and kind = m.kind and label = m.label),
            current_date, m.label, m.formula, m.n, m.l, m.w, m.h, m.justification, m.proof_path) returning id into nid;
  return nid;
end $$;

-- Nouvelle révision d'un document (ancienne marquée « remplacée » par le garde)
create function public.btp_doc_new_revision(p_doc uuid, p_indice text, p_file text default null, p_note text default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare d record; rid uuid;
begin
  select * into d from public.btp_documents where id = p_doc and tenant_id = public.auth_tenant();
  if not found then raise exception 'document introuvable'; end if;
  perform public.btp_eng_check(d.project_id, 'write', 1);
  insert into public.btp_doc_revisions(document_id, indice, file_path, note, author)
    values (p_doc, p_indice, p_file, p_note, (select full_name from public.profiles where id = auth.uid())) returning id into rid;
  return rid;
end $$;
create function public.btp_doc_set_status(p_rev uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare d record;
begin
  select dr.id, dd.project_id into d from public.btp_doc_revisions dr join public.btp_documents dd on dd.id = dr.document_id and dd.tenant_id = dr.tenant_id
    where dr.id = p_rev and dr.tenant_id = public.auth_tenant();
  if not found then raise exception 'révision introuvable'; end if;
  perform public.btp_eng_check(d.project_id, 'write', 1);
  update public.btp_doc_revisions set status = p_status where id = p_rev;
end $$;

-- Décision direction sur un imprévu
create function public.btp_incident_decide(p_incident uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare i record;
begin
  if p_status not in ('valide','rejete','clos') then raise exception 'statut invalide'; end if;
  select * into i from public.btp_incidents where id = p_incident and tenant_id = public.auth_tenant();
  if not found then raise exception 'imprévu introuvable'; end if;
  perform public.btp_eng_check(i.project_id, 'write', 3);
  if p_status = 'clos' and i.status <> 'valide' then raise exception 'clôture : imprévu validé requis'; end if;
  if p_status in ('valide','rejete') and i.status <> 'ouvert' then raise exception 'imprévu déjà décidé'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_incidents set status = p_status, decided_by = auth.uid(), decided_at = now() where id = p_incident;
end $$;

-- ===================== Vues =====================
create view public.btp_work_progress with (security_invoker = true) as
select w.id as work_id, w.tenant_id, w.project_id, w.lot_id, w.code, w.designation, w.unit, w.qty as qty_planned, w.unit_price, w.amount,
       coalesce(sum(m.qty) filter (where m.kind = 'realise' and m.validated), 0) as qty_done,
       case when w.qty > 0 then round(100 * coalesce(sum(m.qty) filter (where m.kind = 'realise' and m.validated), 0) / w.qty, 1) else 0 end as pct_done,
       round(coalesce(sum(m.qty) filter (where m.kind = 'realise' and m.validated), 0) * w.unit_price, 0) as amount_done
from public.btp_works w
left join public.btp_measures m on m.work_id = w.id and m.tenant_id = w.tenant_id
group by w.id;

create view public.btp_dqe_summary with (security_invoker = true) as
select p.id as project_id, p.tenant_id,
       coalesce(sum(w.amount), 0) as dqe_total,
       coalesce(sum(round(w.qty * w.direct_cost * (1 + w.site_overhead_rate/100) * (1 + w.general_overhead_rate/100), 0)), 0) as cost_total,
       coalesce(sum(w.amount), 0) - coalesce(sum(round(w.qty * w.direct_cost * (1 + w.site_overhead_rate/100) * (1 + w.general_overhead_rate/100), 0)), 0) as margin,
       count(w.id) as works
from public.btp_projects p left join public.btp_works w on w.project_id = p.id and w.tenant_id = p.tenant_id
group by p.id;
grant select on public.btp_work_progress, public.btp_dqe_summary to authenticated;
revoke all on public.btp_work_progress, public.btp_dqe_summary from anon;

-- ===================== Durcissement =====================
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke execute on function public.btp_works_chk(), public.btp_measures_chk(), public.btp_rev_guard(), public.btp_rev_nodelete(), public.btp_incidents_guard(),
  public.btp_eng_check(uuid,text,int) from public, anon, authenticated;
revoke execute on function public.btp_lib_validate(uuid), public.btp_work_from_library(uuid,uuid,numeric,numeric,numeric,numeric), public.btp_measure_validate(uuid),
  public.btp_measure_revise(uuid), public.btp_doc_new_revision(uuid,text,text,text), public.btp_doc_set_status(uuid,text), public.btp_incident_decide(uuid,text) from public, anon;
grant execute on function public.btp_lib_validate(uuid), public.btp_work_from_library(uuid,uuid,numeric,numeric,numeric,numeric), public.btp_measure_validate(uuid),
  public.btp_measure_revise(uuid), public.btp_doc_new_revision(uuid,text,text,text), public.btp_doc_set_status(uuid,text), public.btp_incident_decide(uuid,text) to authenticated;
