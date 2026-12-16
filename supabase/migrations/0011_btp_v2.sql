-- J10 : BTP v2 — devis -> chantier, situations de travaux (retenue de garantie paramétrable), sous-traitants,
-- journal de chantier, planning, réception & réserves, rentabilité. Aucun taux codé en dur : paramètre tenant + surcharge par chantier.
-- Hors périmètre (ImmoSuite) : déboursé sec détaillé, métré, bibliothèque d'ouvrages.

-- ===================== Paramètres =====================
alter table public.tenant_settings add column btp_retention_rate numeric(4,2) not null default 5 check (btp_retention_rate between 0 and 20);
grant update (btp_retention_rate) on public.tenant_settings to authenticated;

-- ===================== Chantiers : marché, client, réception =====================
alter table public.btp_projects
  add column client_id uuid references public.parties(id),
  add column contract_amount numeric(15,0) not null default 0 check (contract_amount >= 0),
  add column retention_rate numeric(4,2) check (retention_rate between 0 and 20),
  add column quote_id uuid,
  add column reception_date date,
  add column reception_status text not null default 'aucune' check (reception_status in ('aucune','pv_signe','reserves','levee')),
  add column retention_release_date date;
create unique index on public.btp_projects (quote_id) where quote_id is not null;

alter table public.btp_phases
  add column amount numeric(15,0) not null default 0 check (amount >= 0),
  add column start_date date, add column end_date date,
  add constraint btp_phases_dates check (end_date is null or start_date is null or end_date >= start_date);

-- Garde : montants / réception uniquement par procédures ; taux de retenue réservé aux admins
create function public.btp_project_guard() returns trigger language plpgsql as $$
begin
  if new.client_id is not null and not exists (select 1 from public.parties where id = new.client_id and tenant_id = new.tenant_id) then raise exception 'client invalide'; end if;
  if tg_op = 'INSERT' then
    if new.retention_rate is not null and public.auth_rank() < 3 then raise exception 'taux de retenue réservé aux administrateurs'; end if;
    if coalesce(current_setting('btp.internal', true), '') <> '1' and (new.contract_amount <> 0 or new.quote_id is not null or new.reception_date is not null
       or new.reception_status <> 'aucune' or new.retention_release_date is not null) then raise exception 'champ géré par procédure'; end if;
  else
    if new.retention_rate is distinct from old.retention_rate and public.auth_rank() < 3 then raise exception 'taux de retenue réservé aux administrateurs'; end if;
    if coalesce(current_setting('btp.internal', true), '') <> '1' and (new.contract_amount is distinct from old.contract_amount or new.quote_id is distinct from old.quote_id
       or new.reception_date is distinct from old.reception_date or new.reception_status is distinct from old.reception_status
       or new.retention_release_date is distinct from old.retention_release_date) then raise exception 'champ géré par procédure'; end if;
  end if;
  return new;
end $$;
create trigger btp_projects_guard before insert or update on public.btp_projects for each row execute function public.btp_project_guard();

create function public.btp_phase_guard() returns trigger language plpgsql as $$
begin
  if coalesce(current_setting('btp.internal', true), '') <> '1' and ((tg_op = 'INSERT' and new.amount <> 0) or (tg_op = 'UPDATE' and new.amount is distinct from old.amount)) then
    raise exception 'montant de phase géré par procédure';
  end if;
  return new;
end $$;
create trigger btp_phases_guard before insert or update on public.btp_phases for each row execute function public.btp_phase_guard();

-- ===================== Situations de travaux =====================
create table public.btp_situations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  project_id uuid not null, seq int not null check (seq > 0),
  situation_date date not null default current_date,
  status text not null default 'brouillon' check (status in ('brouillon','validee','facturee','annulee')),
  retention_rate numeric(4,2) not null check (retention_rate between 0 and 20),
  total_ht numeric(15,0) not null default 0 check (total_ht >= 0),
  retention numeric(15,0) not null default 0 check (retention >= 0),
  invoice_id uuid, created_by uuid default auth.uid(), validated_by uuid, created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (project_id, seq), unique (id, tenant_id)
);
create table public.btp_situation_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  situation_id uuid not null, phase_id uuid not null,
  prev_pct numeric(5,2) not null check (prev_pct between 0 and 100), cum_pct numeric(5,2) not null check (cum_pct between 0 and 100),
  amount numeric(15,0) not null check (amount >= 0),
  foreign key (situation_id, tenant_id) references public.btp_situations(id, tenant_id) on delete cascade,
  foreign key (phase_id, tenant_id) references public.btp_phases(id, tenant_id) on delete cascade,
  check (cum_pct >= prev_pct), unique (situation_id, phase_id)
);
create index on public.btp_situations (project_id, seq);
create index on public.btp_situation_lines (phase_id);

-- ===================== Sous-traitants =====================
create table public.btp_subcontracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  project_id uuid not null, party_id uuid not null references public.parties(id),
  scope text not null check (length(scope) between 2 and 300),
  amount numeric(15,0) not null check (amount > 0),
  status text not null default 'brouillon' check (status in ('brouillon','actif','solde','resilie')),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (id, tenant_id)
);
create table public.btp_sub_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  subcontract_id uuid not null, pay_date date not null default current_date,
  amount numeric(15,0) not null check (amount > 0), label text check (length(label) <= 200),
  expense_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (subcontract_id, tenant_id) references public.btp_subcontracts(id, tenant_id) on delete cascade
);
create index on public.btp_subcontracts (project_id);
create index on public.btp_sub_payments (subcontract_id);
create function public.btp_sub_guard() returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.parties where id = new.party_id and tenant_id = new.tenant_id and active) then raise exception 'sous-traitant invalide'; end if;
  return new;
end $$;
create trigger btp_subcontracts_guard before insert on public.btp_subcontracts for each row execute function public.btp_sub_guard();

-- ===================== Journal de chantier =====================
create table public.btp_site_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null, log_date date not null default current_date,
  weather text not null default 'soleil' check (weather in ('soleil','nuageux','pluie','orage','autre')),
  workers smallint not null default 0 check (workers between 0 and 5000),
  work_done text check (length(work_done) <= 2000), incidents text check (length(incidents) <= 2000),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade,
  unique (project_id, log_date)
);
create function public.btp_log_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and old.created_by is distinct from auth.uid() and public.auth_rank() < 2 then raise exception 'modification réservée à l''auteur ou à un responsable'; end if;
  if tg_op = 'UPDATE' and (new.project_id <> old.project_id or new.log_date <> old.log_date) then raise exception 'projet/date immuables'; end if;
  return new;
end $$;
create trigger btp_site_log_guard before update on public.btp_site_log for each row execute function public.btp_log_guard();

-- ===================== Réserves =====================
create table public.btp_reserves (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  project_id uuid not null, label text not null check (length(label) between 2 and 300),
  location text check (length(location) <= 160), due_date date,
  status text not null default 'ouverte' check (status in ('ouverte','levee')),
  lifted_on date, lifted_by uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id) on delete cascade
);
create index on public.btp_reserves (project_id, status);

-- Audit
create trigger audit_btp_situations  after insert or update or delete on public.btp_situations  for each row execute function public.btp_audit();
create trigger audit_btp_subcontracts after insert or update or delete on public.btp_subcontracts for each row execute function public.btp_audit();
create trigger audit_btp_sub_payments after insert or update or delete on public.btp_sub_payments for each row execute function public.btp_audit();
create trigger audit_btp_site_log    after insert or update or delete on public.btp_site_log    for each row execute function public.btp_audit();
create trigger audit_btp_reserves    after insert or update or delete on public.btp_reserves    for each row execute function public.btp_audit();

-- RLS (lecture/écriture module btp ; suppression : journal = admin, sous-traitance = brouillon, reste = procédures)
do $$
declare t text;
begin
  foreach t in array array['btp_situations','btp_situation_lines','btp_subcontracts','btp_sub_payments','btp_site_log','btp_reserves'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''btp''))', t||'_s', t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
create policy btp_subcontracts_i on public.btp_subcontracts for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_subcontracts_d on public.btp_subcontracts for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('btp','write'));
create policy btp_site_log_i on public.btp_site_log for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_site_log_u on public.btp_site_log for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','write')) with check (tenant_id = public.auth_tenant() and public.has_module('btp','write'));
create policy btp_site_log_d on public.btp_site_log for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module('btp','admin'));
create policy btp_reserves_d on public.btp_reserves for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'ouverte' and public.has_module('btp','admin'));
revoke insert, update on public.btp_reserves from authenticated;            -- ajout/levée par procédure
revoke insert, update, delete on public.btp_situations, public.btp_situation_lines, public.btp_sub_payments from authenticated;
revoke insert, update on public.btp_subcontracts from authenticated;
grant insert (project_id, party_id, scope, amount) on public.btp_subcontracts to authenticated;   -- statut par procédure

-- ===================== Procédures =====================
-- Devis accepté -> chantier (budget = débours, marché = prix HT du devis)
create function public.btp_accept_quote(p_quote uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); q public.btp_quotes; v_deb numeric; v_pid uuid := gen_random_uuid(); v_party uuid; v_n int;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  select * into q from public.btp_quotes where id = p_quote and tenant_id = t for update;
  if not found then raise exception 'devis introuvable'; end if;
  if q.status not in ('envoye','accepte') then raise exception 'devis à envoyer avant acceptation'; end if;
  if q.project_id is not null then raise exception 'devis déjà lié à un chantier'; end if;
  select coalesce(sum(qty * unit_cost), 0) into v_deb from public.btp_quote_lines where quote_id = p_quote;
  if v_deb <= 0 then raise exception 'devis sans montant'; end if;
  select count(*), min(id::text)::uuid into v_n, v_party from public.parties where tenant_id = t and active and lower(name) = lower(q.client_name);
  if v_n <> 1 then v_party := null; end if;
  perform set_config('btp.internal', '1', true);
  insert into public.btp_projects (id, tenant_id, name, client_name, client_id, status, budget, contract_amount, quote_id)
  values (v_pid, t, coalesce(nullif(q.title, ''), 'Chantier ' || q.client_name), q.client_name, v_party, 'en_cours', round(v_deb), round(v_deb * q.coef), p_quote);
  update public.btp_quotes set status = 'accepte', project_id = v_pid where id = p_quote;
  return v_pid;
end $$;

-- Marché saisi manuellement (chantier sans devis) : administrateur, avant toute situation
create function public.btp_set_contract(p_project uuid, p_amount numeric) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if public.auth_rank() < 3 or not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if p_amount is null or p_amount < 0 or p_amount <> trunc(p_amount) then raise exception 'montant invalide'; end if;
  perform 1 from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if exists (select 1 from public.btp_situations where project_id = p_project and status <> 'annulee') then raise exception 'situations existantes : marché verrouillé'; end if;
  if (select coalesce(sum(amount), 0) from public.btp_phases where project_id = p_project) > p_amount then raise exception 'inférieur à la répartition par phase'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set contract_amount = p_amount where id = p_project;
end $$;

-- Répartition du marché par phase [{phase_id, amount}]
create function public.btp_set_phase_amounts(p_project uuid, p_amounts jsonb) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); pr public.btp_projects; x jsonb; v_sum numeric;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if jsonb_typeof(p_amounts) <> 'array' then raise exception 'répartition invalide'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if exists (select 1 from public.btp_situations where project_id = p_project and status <> 'annulee') then raise exception 'situations existantes : répartition verrouillée'; end if;
  perform set_config('btp.internal', '1', true);
  for x in select value from jsonb_array_elements(p_amounts) loop
    if (x->>'amount')::numeric < 0 then raise exception 'montant négatif'; end if;
    update public.btp_phases set amount = round((x->>'amount')::numeric) where id = (x->>'phase_id')::uuid and project_id = p_project and tenant_id = t;
    if not found then raise exception 'phase invalide'; end if;
  end loop;
  select coalesce(sum(amount), 0) into v_sum from public.btp_phases where project_id = p_project;
  if v_sum > pr.contract_amount then raise exception 'répartition (%) supérieure au marché (%)', v_sum, pr.contract_amount; end if;
end $$;

-- Situation brouillon : p_pcts = [{phase_id, cum_pct}] (cumul d'avancement par phase)
create function public.btp_create_situation(p_project uuid, p_date date, p_pcts jsonb) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); pr public.btp_projects; v_id uuid := gen_random_uuid(); v_seq int; v_rate numeric; v_tot numeric := 0;
        ph record; v_prev numeric; v_cum numeric; v_amt numeric; v_x jsonb;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if jsonb_typeof(p_pcts) <> 'array' then raise exception 'avancement invalide'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if pr.status <> 'en_cours' then raise exception 'chantier non en cours'; end if;
  if pr.contract_amount <= 0 then raise exception 'montant du marché non défini'; end if;
  if exists (select 1 from public.btp_situations where project_id = p_project and status = 'brouillon') then raise exception 'une situation brouillon existe déjà'; end if;
  if not exists (select 1 from public.btp_phases where project_id = p_project and amount > 0) then raise exception 'répartir le marché par phase'; end if;
  select coalesce(max(seq), 0) + 1 into v_seq from public.btp_situations where project_id = p_project;
  v_rate := coalesce(pr.retention_rate, (select btp_retention_rate from public.tenant_settings where tenant_id = t), 0);
  insert into public.btp_situations (id, tenant_id, project_id, seq, situation_date, retention_rate)
  values (v_id, t, p_project, v_seq, coalesce(p_date, current_date), v_rate);
  for ph in select * from public.btp_phases where project_id = p_project and amount > 0 order by sort loop
    select coalesce(max(l.cum_pct), 0) into v_prev from public.btp_situation_lines l join public.btp_situations s on s.id = l.situation_id
     where l.phase_id = ph.id and s.status in ('validee','facturee');
    select e.value into v_x from jsonb_array_elements(p_pcts) e(value) where e.value->>'phase_id' = ph.id::text limit 1;
    v_cum := case when v_x is null then v_prev else (v_x->>'cum_pct')::numeric end;
    if v_cum < v_prev or v_cum > 100 then raise exception 'avancement invalide pour la phase %', ph.name; end if;
    v_amt := round(ph.amount * (v_cum - v_prev) / 100);
    insert into public.btp_situation_lines (tenant_id, situation_id, phase_id, prev_pct, cum_pct, amount) values (t, v_id, ph.id, v_prev, v_cum, v_amt);
    v_tot := v_tot + v_amt;
  end loop;
  if v_tot <= 0 then raise exception 'aucun avancement à facturer'; end if;
  update public.btp_situations set total_ht = v_tot, retention = round(v_tot * v_rate / 100) where id = v_id;
  return v_id;
end $$;

-- Validation : responsable (rang >= 2), distinct de l'auteur sauf propriétaire
create function public.btp_validate_situation(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_situations;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'validation réservée aux responsables'; end if;
  select * into s from public.btp_situations where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'brouillon' then raise exception 'situation non validable'; end if;
  if s.created_by = auth.uid() and public.auth_rank() < 4 then raise exception 'validation par un autre responsable'; end if;
  update public.btp_situations set status = 'validee', validated_by = auth.uid() where id = p_id;
  update public.btp_phases p set progress = round(l.cum_pct)::smallint from public.btp_situation_lines l where l.situation_id = p_id and l.phase_id = p.id;
end $$;

create function public.btp_cancel_situation(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_situations;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'annulation réservée aux responsables'; end if;
  select * into s from public.btp_situations where id = p_id and tenant_id = t for update;
  if not found or s.status not in ('brouillon','validee') then raise exception 'situation non annulable (facturée ou déjà annulée)'; end if;
  if s.seq < (select max(seq) from public.btp_situations where project_id = s.project_id and status <> 'annulee') then raise exception 'seule la dernière situation est annulable'; end if;
  if s.status = 'validee' then
    update public.btp_phases p set progress = round(l.prev_pct)::smallint from public.btp_situation_lines l where l.situation_id = p_id and l.phase_id = p.id;
  end if;
  update public.btp_situations set status = 'annulee' where id = p_id;
end $$;

-- Facturation : ligne compte 705 (travaux) ; la retenue reste à encaisser (créance client) jusqu'à levée
create function public.btp_invoice_situation(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_situations; pr public.btp_projects; v_id uuid := gen_random_uuid(); v_vat numeric; v_cum numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into s from public.btp_situations where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'validee' then raise exception 'situation non validée'; end if;
  select * into pr from public.btp_projects where id = s.project_id;
  if pr.client_id is null then raise exception 'renseigner le client (fiche tiers) du chantier'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  select round(sum(l.cum_pct * ph.amount) / nullif(sum(ph.amount), 0), 1) into v_cum
    from public.btp_situation_lines l join public.btp_phases ph on ph.id = l.phase_id where l.situation_id = p_id;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes)
  values (v_id, t, pr.client_id, 'btp', pr.id, current_date,
          'Situation n° ' || s.seq || ' — ' || pr.code || ' · retenue de garantie ' || s.retention_rate || ' % (' || s.retention || ' F) à régler à la levée');
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, 'Situation de travaux n° ' || s.seq || ' — ' || pr.name || ' (avancement cumulé ' || coalesce(v_cum, 0) || ' %)', 1, s.total_ht, coalesce(v_vat, 18), '705');
  update public.btp_situations set status = 'facturee', invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- Sous-traitance
create function public.btp_set_subcontract_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_subcontracts; b numeric; v_committed numeric;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'réservé aux responsables'; end if;
  select * into s from public.btp_subcontracts where id = p_id and tenant_id = t for update;
  if not found then raise exception 'contrat introuvable'; end if;
  if not ((s.status = 'brouillon' and p_status in ('actif','resilie')) or (s.status = 'actif' and p_status = 'resilie')) then raise exception 'transition interdite'; end if;
  if p_status = 'actif' then
    select budget into b from public.btp_projects where id = s.project_id;
    select coalesce(sum(amount), 0) into v_committed from public.btp_subcontracts where project_id = s.project_id and status in ('actif','solde');
    if b > 0 and v_committed + s.amount > b then raise exception 'engagements sous-traitance (%) supérieurs au budget du chantier (%)', v_committed + s.amount, b; end if;
  end if;
  update public.btp_subcontracts set status = p_status where id = p_id;
end $$;

create function public.btp_pay_subcontract(p_id uuid, p_amount numeric, p_date date, p_label text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.btp_subcontracts; v_paid numeric; v_exp uuid := gen_random_uuid(); v_pay uuid := gen_random_uuid(); v_name text;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  if p_amount is null or p_amount <= 0 or p_amount <> trunc(p_amount) then raise exception 'montant invalide'; end if;
  select * into s from public.btp_subcontracts where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'actif' then raise exception 'contrat non actif'; end if;
  select coalesce(sum(amount), 0) into v_paid from public.btp_sub_payments where subcontract_id = p_id;
  if v_paid + p_amount > s.amount then raise exception 'dépasse le contrat (reste %)', s.amount - v_paid; end if;
  select name into v_name from public.parties where id = s.party_id;
  insert into public.btp_expenses (id, tenant_id, project_id, spent_on, category, label, supplier, amount, paid)
  values (v_exp, t, s.project_id, coalesce(p_date, current_date), 'sous_traitance', coalesce(nullif(p_label, ''), 'Sous-traitance : ' || s.scope), v_name, p_amount, true);
  insert into public.btp_sub_payments (id, tenant_id, subcontract_id, pay_date, amount, label, expense_id)
  values (v_pay, t, p_id, coalesce(p_date, current_date), p_amount, nullif(p_label, ''), v_exp);
  if v_paid + p_amount = s.amount then update public.btp_subcontracts set status = 'solde' where id = p_id; end if;
  return v_pay;
end $$;

-- Réception / réserves
create function public.btp_add_reserve(p_project uuid, p_label text, p_location text, p_due date) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid();
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  perform 1 from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  insert into public.btp_reserves (id, tenant_id, project_id, label, location, due_date) values (v_id, t, p_project, p_label, nullif(p_location, ''), p_due);
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set reception_status = 'reserves' where id = p_project and reception_date is not null;
  return v_id;
end $$;

create function public.btp_lift_reserve(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r public.btp_reserves;
begin
  if not public.has_module('btp','write') then raise exception 'droit insuffisant'; end if;
  select * into r from public.btp_reserves where id = p_id and tenant_id = t for update;
  if not found or r.status <> 'ouverte' then raise exception 'réserve introuvable ou déjà levée'; end if;
  update public.btp_reserves set status = 'levee', lifted_on = current_date, lifted_by = auth.uid() where id = p_id;
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set reception_status = 'levee'
   where id = r.project_id and reception_date is not null and not exists (select 1 from public.btp_reserves where project_id = r.project_id and status = 'ouverte');
end $$;

create function public.btp_receive_project(p_project uuid, p_date date, p_release date) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); pr public.btp_projects;
begin
  if public.auth_rank() < 2 or not public.has_module('btp','write') then raise exception 'réception réservée aux responsables'; end if;
  select * into pr from public.btp_projects where id = p_project and tenant_id = t for update;
  if not found then raise exception 'chantier introuvable'; end if;
  if pr.status not in ('en_cours','termine') then raise exception 'chantier non en cours'; end if;
  if pr.reception_date is not null then raise exception 'réception déjà prononcée'; end if;
  if p_date is null or p_date > current_date then raise exception 'date de réception invalide'; end if;
  if p_release is not null and p_release < p_date then raise exception 'date de levée de retenue antérieure à la réception'; end if;
  if exists (select 1 from public.btp_phases where project_id = p_project and amount > 0 and progress < 100) then raise exception 'avancement inférieur à 100 pour cent sur certaines phases'; end if;
  perform set_config('btp.internal', '1', true);
  update public.btp_projects set reception_date = p_date, retention_release_date = p_release, status = 'termine',
    reception_status = case when exists (select 1 from public.btp_reserves where project_id = p_project and status = 'ouverte') then 'reserves' else 'pv_signe' end
  where id = p_project;
end $$;

-- Taux de retenue par défaut du tenant (administrateur)
create function public.btp_set_default_retention(p_rate numeric) returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  if p_rate is null or p_rate < 0 or p_rate > 20 then raise exception 'taux invalide'; end if;
  update public.tenant_settings set btp_retention_rate = p_rate where tenant_id = public.auth_tenant();
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id) values (public.auth_tenant(), auth.uid(), 'UPDATE', 'btp', 'btp_retention_default', p_rate::text);
end $$;

-- ===================== Vue rentabilité =====================
create view public.btp_finance_view with (security_invoker = true) as
select p.id as project_id, p.tenant_id, p.contract_amount, p.budget, p.reception_status, p.reception_date, p.retention_release_date,
  coalesce(e.spent, 0) as spent,
  coalesce(s.billed, 0) as billed_ht, coalesce(s.retention_held, 0) as retention_held,
  coalesce(s.committed, 0) as situated_ht, p.contract_amount - coalesce(s.committed, 0) as remaining_ht,
  coalesce(s.to_invoice, 0) as sit_to_invoice,
  coalesce(s.billed, 0) - coalesce(e.spent, 0) as margin_actual,
  p.contract_amount - greatest(p.budget, coalesce(e.spent, 0)) as margin_forecast,
  coalesce(r.open, 0) as reserves_open,
  coalesce(sc.committed, 0) as sub_committed, coalesce(sc.paid, 0) as sub_paid
from public.btp_projects p
left join (select project_id, sum(amount) spent from public.btp_expenses group by 1) e on e.project_id = p.id
left join (select project_id,
             sum(total_ht) filter (where status = 'facturee') billed, sum(retention) filter (where status = 'facturee') retention_held,
             sum(total_ht) filter (where status in ('brouillon','validee','facturee')) committed, count(*) filter (where status = 'validee') to_invoice
           from public.btp_situations group by 1) s on s.project_id = p.id
left join (select project_id, count(*) open from public.btp_reserves where status = 'ouverte' group by 1) r on r.project_id = p.id
left join (select c.project_id, sum(c.amount) filter (where c.status in ('actif','solde')) committed,
             (select coalesce(sum(pp.amount), 0) from public.btp_sub_payments pp join public.btp_subcontracts c2 on c2.id = pp.subcontract_id where c2.project_id = c.project_id) paid
           from public.btp_subcontracts c group by c.project_id) sc on sc.project_id = p.id;
revoke all on public.btp_finance_view from anon;
grant select on public.btp_finance_view to authenticated;

revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
revoke execute on function public.btp_project_guard(), public.btp_phase_guard(), public.btp_sub_guard(), public.btp_log_guard() from public, anon, authenticated;
revoke execute on function public.btp_accept_quote(uuid), public.btp_set_contract(uuid,numeric), public.btp_set_phase_amounts(uuid,jsonb), public.btp_create_situation(uuid,date,jsonb),
  public.btp_validate_situation(uuid), public.btp_cancel_situation(uuid), public.btp_invoice_situation(uuid), public.btp_set_subcontract_status(uuid,text),
  public.btp_pay_subcontract(uuid,numeric,date,text), public.btp_add_reserve(uuid,text,text,date), public.btp_lift_reserve(uuid), public.btp_receive_project(uuid,date,date),
  public.btp_set_default_retention(numeric) from public, anon;
grant execute on function public.btp_accept_quote(uuid), public.btp_set_contract(uuid,numeric), public.btp_set_phase_amounts(uuid,jsonb), public.btp_create_situation(uuid,date,jsonb),
  public.btp_validate_situation(uuid), public.btp_cancel_situation(uuid), public.btp_invoice_situation(uuid), public.btp_set_subcontract_status(uuid,text),
  public.btp_pay_subcontract(uuid,numeric,date,text), public.btp_add_reserve(uuid,text,text,date), public.btp_lift_reserve(uuid), public.btp_receive_project(uuid,date,date),
  public.btp_set_default_retention(numeric) to authenticated;

-- ===================== Cockpit DG : indicateurs BTP v2 =====================
create or replace function public.dg_cockpit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); r jsonb; v_alerts jsonb := '[]'::jsonb; n numeric; m numeric;
  v_poles jsonb; v_trend jsonb; v_cash numeric; v_ar jsonb; v_ap jsonb; v_appr jsonb; v_stock jsonb; v_btp jsonb; v_year boolean; v_ops jsonb; v_immo jsonb;
begin
  if t is null or public.role_rank(public.auth_role()) < 3 then raise exception 'accès réservé à la direction'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;

  -- Résultat par pôle (opérations externes uniquement ; transferts internes affichés à part)
  select coalesce(jsonb_agg(x order by x->>'pole'), '[]') into v_poles from (
    select jsonb_build_object('pole', tm.module_code,
      'produits', coalesce(e.p, 0), 'charges', coalesce(e.c, 0), 'resultat', coalesce(e.p, 0) - coalesce(e.c, 0),
      'interne_vendu', coalesce(i.v, 0), 'interne_achete', coalesce(i.a, 0)) x
    from public.tenant_modules tm
    left join (select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
               from public.acct_lines l join public.acct_entries en on en.id = l.entry_id
               where l.tenant_id = t and en.entry_date between p_from and p_to and l.pole is not null group by l.pole) e on e.pole = tm.module_code
    left join (select p, sum(v) v, sum(a) a from (
                 select from_pole p, amount v, 0::numeric a from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to
                 union all select to_pole, 0, amount from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to) u group by p) i on i.p = tm.module_code
    where tm.tenant_id = t) q;

  -- Tendance mensuelle (6 mois glissants jusqu'à p_to)
  select coalesce(jsonb_agg(jsonb_build_object('month', to_char(g, 'YYYY-MM'), 'produits', coalesce(s.p, 0), 'charges', coalesce(s.c, 0)) order by g), '[]') into v_trend
  from generate_series(date_trunc('month', p_to)::date - interval '5 months', date_trunc('month', p_to)::date, interval '1 month') g
  left join (select date_trunc('month', en.entry_date)::date mth, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
             from public.acct_lines l join public.acct_entries en on en.id = l.entry_id where l.tenant_id = t and l.pole is not null and en.entry_date >= date_trunc('month', p_to)::date - interval '5 months' and en.entry_date <= p_to group by 1) s on s.mth = g::date;

  select coalesce(sum(debit - credit), 0) into v_cash from public.acct_lines where tenant_id = t and cash_account_id is not null;

  -- Créances clients
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date),
    'top', coalesce((select jsonb_agg(z) from (select jsonb_build_object('number', i.number, 'party', p.name, 'due', i.due_date, 'amount', i.total_ttc - i.paid, 'days', current_date - i.due_date) z
        from public.acct_invoices i join public.parties p on p.id = i.party_id where i.tenant_id = t and i.doc_type = 'facture' and i.status in ('emise','payee_partielle') and i.due_date < current_date
        order by i.total_ttc - i.paid desc limit 5) y), '[]'))
  into v_ar from public.acct_invoices where tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');

  -- Dettes fournisseurs
  select jsonb_build_object('open', coalesce(sum(total_ttc - paid), 0), 'overdue', coalesce(sum(case when due_date < current_date then total_ttc - paid else 0 end), 0),
    'overdue_count', count(*) filter (where due_date < current_date))
  into v_ap from public.acct_bills where tenant_id = t and status in ('comptabilisee','payee_partielle');

  -- Validations en attente
  select jsonb_build_object('pending', count(*), 'older_48h', count(*) filter (where created_at < now() - interval '48 hours'), 'amount', coalesce(sum(amount), 0))
  into v_appr from public.approvals where tenant_id = t and status = 'pending';

  -- Stock matériaux
  select jsonb_build_object('value', coalesce(sum(round(stock_qty * avg_cost)), 0), 'low_count', count(*) filter (where alert_threshold > 0 and stock_qty <= alert_threshold),
    'low', coalesce((select jsonb_agg(z) from (select jsonb_build_object('ref', ref, 'name', name, 'qty', stock_qty, 'threshold', alert_threshold) z from public.mat_products
        where tenant_id = t and active and alert_threshold > 0 and stock_qty <= alert_threshold order by stock_qty limit 5) y), '[]'))
  into v_stock from public.mat_products where tenant_id = t and active;

  -- Chantiers : budget consommé
  select jsonb_build_object('active', count(*) filter (where p.status = 'en_cours'),
    'over_budget', coalesce((select jsonb_agg(z) from (select jsonb_build_object('code', p2.code, 'name', p2.name, 'budget', p2.budget, 'spent', s.spent) z
        from public.btp_projects p2 join (select project_id, sum(amount) spent from public.btp_expenses where tenant_id = t group by project_id) s on s.project_id = p2.id
        where p2.tenant_id = t and p2.status = 'en_cours' and p2.budget > 0 and s.spent > p2.budget order by s.spent - p2.budget desc limit 5) y), '[]'))
  into v_btp from public.btp_projects p where p.tenant_id = t;

  select exists (select 1 from public.acct_years where tenant_id = t and current_date between start_date and end_date and not closed) into v_year;

  -- Opérations : engins et transport
  select jsonb_build_object(
    'contracts_overdue', (select count(*) from public.eng_contracts where tenant_id = t and status = 'actif' and end_date < current_date),
    'machines_service_due', (select count(*) from public.eng_machines where tenant_id = t and active and next_service_hours is not null and hour_meter >= next_service_hours),
    'vehicles_docs', (select count(*) from public.trp_vehicles where tenant_id = t and active and ((insurance_expiry is not null and insurance_expiry <= current_date + 30) or (inspection_expiry is not null and inspection_expiry <= current_date + 30))),
    'drivers_licence', (select count(*) from public.trp_drivers where tenant_id = t and active and licence_expiry is not null and licence_expiry <= current_date + 30),
    'trips_unbilled', (select count(*) from public.trp_trips where tenant_id = t and status = 'livre' and customer_id is not null and invoice_id is null),
    'contracts_unbilled', (select count(*) from public.eng_contracts where tenant_id = t and status = 'termine' and customer_id is not null and invoice_id is null)) into v_ops;
  v_ops := v_ops || jsonb_build_object(
    'sou_late', (select count(*) from public.sou_orders where tenant_id = t and status in ('accepte','en_fabrication') and due_date is not null and due_date < current_date),
    'sou_unbilled', (select count(*) from public.sou_orders where tenant_id = t and status in ('termine','livre') and customer_id is not null and invoice_id is null),
    'fro_late', (select count(*) from public.fro_interventions where tenant_id = t and status in ('planifie','en_cours') and planned_date < current_date),
    'fro_service_due', (select count(*) from public.fro_equipment e join public.fro_contracts k on k.id = e.contract_id where e.tenant_id = t and e.active and k.status = 'actif' and e.next_service_due is not null and e.next_service_due <= current_date + 30),
    'fro_unbilled', (select count(*) from public.fro_interventions where tenant_id = t and status = 'termine' and invoice_id is null and coverage is distinct from 'garantie' and (labor_amount > 0 or exists (select 1 from public.fro_parts f where f.intervention_id = fro_interventions.id and f.unit_price > 0))),
    'fro_contracts_expiring', (select count(*) from public.fro_contracts where tenant_id = t and status = 'actif' and end_date <= current_date + 30));

  v_ops := v_ops || jsonb_build_object(
    'crm_overdue', (select count(*) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote') and l.next_action_date < current_date),
    'crm_open_amount', (select coalesce(sum(l.est_amount), 0) from public.crm_leads l join public.crm_stages s on s.id = l.stage_id where l.tenant_id = t and s.kind in ('open','quote')),
    'hr_leaves_pending', (select count(*) from public.hr_leaves where tenant_id = t and status = 'demande' and created_at < now() - interval '3 days'),
    'hr_contracts_expiring', (select count(*) from public.hr_employees where tenant_id = t and status = 'actif' and end_date is not null and end_date <= current_date + 30));
  v_ops := v_ops || jsonb_build_object(
    'btp_late', (select count(distinct p.project_id) from public.btp_phases p join public.btp_projects j on j.id = p.project_id where p.tenant_id = t and j.status = 'en_cours' and p.end_date is not null and p.end_date < current_date and p.progress < 100),
    'btp_sit_unbilled', (select count(*) from public.btp_situations where tenant_id = t and status = 'validee'),
    'btp_reserves_open', (select count(*) from public.btp_reserves where tenant_id = t and status = 'ouverte'));


  -- ImmoSuite (indicateurs, hors consolidation comptable)
  if exists (select 1 from public.tenant_modules where tenant_id = t and module_code = 'immo') then
    v_immo := public.immo_kpi_raw(p_from, p_to);
    if not coalesce((v_immo->>'available')::boolean, false) then
      v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'immo_offline', 'text', 'ImmoSuite non connecté : tables pi_* absentes', 'link', '#/m/immo');
    end if;
  end if;

  -- Alertes
  if (v_ar->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'ar_overdue', 'text', (v_ar->>'overdue_count') || ' facture(s) client échue(s)', 'amount', (v_ar->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_ap->>'overdue_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'ap_overdue', 'text', (v_ap->>'overdue_count') || ' facture(s) fournisseur échue(s)', 'amount', (v_ap->>'overdue')::numeric, 'link', '#/s/facturation'); end if;
  if (v_appr->>'older_48h')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'approvals_late', 'text', (v_appr->>'older_48h') || ' validation(s) en attente depuis plus de 48 h', 'link', '#/s/approvals'); end if;
  if (v_stock->>'low_count')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'stock_low', 'text', (v_stock->>'low_count') || ' produit(s) sous le seuil d''alerte', 'link', '#/m/materiaux'); end if;
  if jsonb_array_length(v_btp->'over_budget') > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'btp_over_budget', 'text', jsonb_array_length(v_btp->'over_budget') || ' chantier(s) au-dessus du budget', 'link', '#/m/btp'); end if;
  if v_cash < 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'cash_negative', 'text', 'Trésorerie négative', 'amount', v_cash, 'link', '#/s/tresorerie'); end if;
  if not v_year then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'no_open_year', 'text', 'Aucun exercice comptable ouvert pour aujourd''hui', 'link', '#/s/compta'); end if;
  if (v_ops->>'contracts_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'alert', 'code', 'eng_overdue', 'text', (v_ops->>'contracts_overdue') || ' location(s) d''engin au-delà de la date de fin', 'link', '#/m/engins'); end if;
  if (v_ops->>'machines_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'eng_service', 'text', (v_ops->>'machines_service_due') || ' engin(s) à réviser (compteur atteint)', 'link', '#/m/engins'); end if;
  if (v_ops->>'vehicles_docs')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_docs', 'text', (v_ops->>'vehicles_docs') || ' véhicule(s) : assurance ou visite technique à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'drivers_licence')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'trp_licence', 'text', (v_ops->>'drivers_licence') || ' permis de chauffeur à renouveler (30 j)', 'link', '#/m/transport'); end if;
  if (v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ops_unbilled', 'text', ((v_ops->>'trips_unbilled')::int + (v_ops->>'contracts_unbilled')::int) || ' prestation(s) transport/engins à facturer', 'link', '#/m/transport'); end if;
  if (v_ops->>'sou_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'sou_late', 'text', (v_ops->>'sou_late') || ' commande(s) de fabrication en retard', 'link', '#/m/soudure'); end if;
  if (v_ops->>'fro_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_late', 'text', (v_ops->>'fro_late') || ' intervention(s) froid en retard', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_service_due')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'fro_service', 'text', (v_ops->>'fro_service_due') || ' entretien(s) sous contrat à planifier (30 j)', 'link', '#/m/froid'); end if;
  if (v_ops->>'fro_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'fro_expiring', 'text', (v_ops->>'fro_contracts_expiring') || ' contrat(s) d''entretien expirent sous 30 j', 'link', '#/m/froid'); end if;
  if (v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'ws_unbilled', 'text', ((v_ops->>'sou_unbilled')::int + (v_ops->>'fro_unbilled')::int) || ' commande(s)/intervention(s) non facturée(s)', 'link', '#/s/facturation'); end if;
  if (v_ops->>'crm_overdue')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'crm_overdue', 'text', (v_ops->>'crm_overdue') || ' relance(s) commerciale(s) en retard', 'link', '#/s/crm'); end if;
  if (v_ops->>'hr_leaves_pending')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'hr_leaves', 'text', (v_ops->>'hr_leaves_pending') || ' demande(s) de congé en attente depuis plus de 3 jours', 'link', '#/s/rh'); end if;
  if (v_ops->>'hr_contracts_expiring')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'hr_contracts', 'text', (v_ops->>'hr_contracts_expiring') || ' contrat(s) de travail arrivent à échéance (30 j)', 'link', '#/s/rh'); end if;
  if (v_ops->>'btp_late')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'warn', 'code', 'btp_late', 'text', (v_ops->>'btp_late') || ' chantier(s) avec phase en retard', 'link', '#/m/btp'); end if;
  if (v_ops->>'btp_sit_unbilled')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'btp_sit_unbilled', 'text', (v_ops->>'btp_sit_unbilled') || ' situation(s) validée(s) non facturée(s)', 'link', '#/m/btp'); end if;
  if (v_ops->>'btp_reserves_open')::int > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'btp_reserves', 'text', (v_ops->>'btp_reserves_open') || ' réserve(s) de réception ouverte(s)', 'link', '#/m/btp'); end if;
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

