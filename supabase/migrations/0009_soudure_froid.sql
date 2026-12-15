-- J8 : Soudure & fabrication métallique + Froid & climatisation
-- Même pattern : RLS partout, statuts/numéros/coûts via RPC SECURITY DEFINER, colonnes sensibles non inscriptibles.

-- ===================== SOUDURE =====================
create table public.sou_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid references public.parties(id), project_id uuid,
  kind text not null default 'autre' check (kind in ('portail','grille','charpente','escalier','garde_corps','autre')),
  title text not null check (length(title) between 2 and 160), description text check (length(description) <= 2000),
  price numeric(15,0) not null default 0 check (price >= 0), due_date date,
  status text not null default 'devis' check (status in ('devis','accepte','en_fabrication','termine','livre','annule')),
  mat_cost numeric(15,0) not null default 0, labor_cost numeric(15,0) not null default 0,
  delivered_on date, invoice_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (customer_id is not null or project_id is not null)
);
create index on public.sou_orders (tenant_id, status, due_date);
create table public.sou_consumptions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, order_id uuid not null, product_id uuid not null,
  qty numeric(14,3) not null check (qty > 0), unit_cost numeric(15,4) not null, amount numeric(15,0) not null,
  note text check (length(note) <= 300), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (order_id, tenant_id) references public.sou_orders(id, tenant_id),
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.sou_consumptions (order_id);
create table public.sou_labor (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, order_id uuid not null, work_date date not null,
  hours numeric(5,1) not null check (hours > 0 and hours <= 24), hourly_cost numeric(15,0) not null check (hourly_cost >= 0), amount numeric(15,0) not null,
  worker text check (length(worker) <= 120), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (order_id, tenant_id) references public.sou_orders(id, tenant_id)
);
create index on public.sou_labor (order_id, work_date);

-- ===================== FROID =====================
create table public.fro_contracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid not null references public.parties(id),
  start_date date not null default current_date, end_date date not null,
  visits_per_year int not null default 2 check (visits_per_year between 1 and 12), annual_amount numeric(15,0) not null check (annual_amount >= 0),
  status text not null default 'brouillon' check (status in ('brouillon','actif','termine','annule')),
  last_invoiced_on date, notes text check (length(notes) <= 1000), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (end_date > start_date)
);
create index on public.fro_contracts (tenant_id, status, end_date);
create table public.fro_equipment (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  customer_id uuid not null references public.parties(id), site text check (length(site) <= 200),
  kind text not null default 'split' check (kind in ('split','cassette','gainable','armoire','chambre_froide','autre')),
  brand text check (length(brand) <= 60), model text check (length(model) <= 80), serial text check (length(serial) <= 60), btu int check (btu > 0),
  install_date date, warranty_end date, contract_id uuid, next_service_due date, active boolean not null default true, created_at timestamptz not null default now(),
  unique (id, tenant_id), foreign key (contract_id, tenant_id) references public.fro_contracts(id, tenant_id)
);
create index on public.fro_equipment (tenant_id, next_service_due) where active;
create index on public.fro_equipment (customer_id);
create table public.fro_interventions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid not null references public.parties(id), equipment_id uuid,
  kind text not null default 'depannage' check (kind in ('installation','depannage','entretien','visite')),
  status text not null default 'planifie' check (status in ('planifie','en_cours','termine','annule')),
  planned_date date not null default current_date, technician text check (length(technician) <= 120),
  description text not null check (length(description) between 2 and 1000), report text check (length(report) <= 2000),
  labor_amount numeric(15,0) not null default 0 check (labor_amount >= 0), coverage text check (coverage in ('garantie','contrat')),
  done_at timestamptz, invoice_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), foreign key (equipment_id, tenant_id) references public.fro_equipment(id, tenant_id)
);
create index on public.fro_interventions (tenant_id, status, planned_date);
create table public.fro_parts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, intervention_id uuid not null, designation text not null check (length(designation) between 2 and 160),
  qty numeric(10,2) not null check (qty > 0), unit_price numeric(15,0) not null check (unit_price >= 0), unit_cost numeric(15,0) not null default 0 check (unit_cost >= 0),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (intervention_id, tenant_id) references public.fro_interventions(id, tenant_id)
);
create index on public.fro_parts (intervention_id);

-- ===================== Numérotation + gardes =====================
create function public.ws_set_number() returns trigger language plpgsql security definer set search_path = '' as $$
declare yy text := to_char(now(), 'YY');
begin
  if tg_table_name = 'sou_orders' then new.number := 'SOU-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'SOU-' || yy)::text, 3, '0');
  elsif tg_table_name = 'fro_contracts' then new.number := 'ENT-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'ENT-' || yy)::text, 3, '0');
  else new.number := 'INT-' || yy || '-' || lpad(public.acct_next(new.tenant_id, 'INT-' || yy)::text, 4, '0'); end if;
  return new;
end $$;
create trigger sou_orders_number before insert on public.sou_orders for each row execute function public.ws_set_number();
create trigger fro_contracts_number before insert on public.fro_contracts for each row execute function public.ws_set_number();
create trigger fro_interventions_number before insert on public.fro_interventions for each row execute function public.ws_set_number();

create function public.sou_check() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.project_id is not null and not exists (select 1 from public.btp_projects where id = new.project_id and tenant_id = new.tenant_id) then raise exception 'chantier invalide'; end if;
  return new;
end $$;
create function public.fro_equipment_check() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.contract_id is not null and not exists (select 1 from public.fro_contracts where id = new.contract_id and tenant_id = new.tenant_id and customer_id = new.customer_id) then raise exception 'contrat d''un autre client'; end if;
  return new;
end $$;
create function public.fro_intervention_check() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.equipment_id is not null and not exists (select 1 from public.fro_equipment where id = new.equipment_id and tenant_id = new.tenant_id and customer_id = new.customer_id) then raise exception 'équipement d''un autre client'; end if;
  return new;
end $$;
create trigger sou_orders_check before insert or update of project_id on public.sou_orders for each row execute function public.sou_check();
create trigger fro_equipment_check before insert or update of contract_id, customer_id on public.fro_equipment for each row execute function public.fro_equipment_check();
create trigger fro_interventions_check before insert or update of equipment_id, customer_id on public.fro_interventions for each row execute function public.fro_intervention_check();

-- ===================== RPC Soudure =====================
create function public.sou_set_status(p_id uuid, p_to text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders;
begin
  if not public.has_module('soudure', 'write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.sou_orders where id = p_id and tenant_id = t for update;
  if not found then raise exception 'commande introuvable'; end if;
  if not ((o.status, p_to) in (('devis','accepte'),('accepte','en_fabrication'),('en_fabrication','termine'),('termine','livre'),('devis','annule'),('accepte','annule'))) then
    raise exception 'transition % → % interdite', o.status, p_to; end if;
  if p_to = 'accepte' and o.price <= 0 then raise exception 'prix convenu obligatoire'; end if;
  if p_to = 'annule' and (exists (select 1 from public.sou_consumptions where order_id = p_id) or exists (select 1 from public.sou_labor where order_id = p_id)) then raise exception 'commande avec consommations : impossible d''annuler'; end if;
  update public.sou_orders set status = p_to, delivered_on = case when p_to = 'livre' then current_date else delivered_on end where id = p_id;
  if p_to = 'livre' and o.customer_id is null then
    perform public.ops_internal_charge(t, o.project_id, 'soudure', 'divers', 'Fabrication ' || o.number || ' ' || o.title, o.price, 'sou_orders', p_id);
  end if;
end $$;

create function public.sou_consume(p_order uuid, p_product uuid, p_qty numeric, p_note text default null) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders; v_cost numeric; v_amt numeric; v_id uuid := gen_random_uuid();
begin
  if not (public.has_module('soudure', 'write') and public.has_module('materiaux', 'read')) then raise exception 'droit insuffisant'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'quantité invalide'; end if;
  select * into o from public.sou_orders where id = p_order and tenant_id = t and status = 'en_fabrication' for update;
  if not found then raise exception 'commande non en fabrication'; end if;
  v_cost := public.mat_post_movement(t, p_product, 'sortie_chantier', -p_qty, 0, 'sou_orders', p_order, null, 'Fabrication ' || o.number || coalesce(' · ' || p_note, ''));
  v_amt := round(p_qty * v_cost);
  insert into public.sou_consumptions (id, tenant_id, order_id, product_id, qty, unit_cost, amount, note) values (v_id, t, p_order, p_product, p_qty, v_cost, v_amt, left(p_note, 300));
  update public.sou_orders set mat_cost = mat_cost + v_amt where id = p_order;
  if v_amt > 0 then
    insert into public.acct_internal_transfers (tenant_id, from_pole, to_pole, amount, source_type, source_id, label)
    values (t, 'materiaux', 'soudure', v_amt, 'sou_consumptions', v_id, 'Acier/matériaux ' || o.number);
  end if;
  return v_amt;
end $$;

create function public.sou_log_labor(p_order uuid, p_date date, p_hours numeric, p_rate numeric, p_worker text default null) returns numeric
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders; v_amt numeric;
begin
  if not public.has_module('soudure', 'write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.sou_orders where id = p_order and tenant_id = t and status = 'en_fabrication' for update;
  if not found then raise exception 'commande non en fabrication'; end if;
  if p_date > current_date or p_date < o.created_at::date - 1 then raise exception 'date invalide'; end if;
  if coalesce(p_rate, -1) < 0 then raise exception 'taux horaire invalide'; end if;
  v_amt := round(p_hours * p_rate);
  insert into public.sou_labor (tenant_id, order_id, work_date, hours, hourly_cost, amount, worker) values (t, p_order, p_date, p_hours, p_rate, v_amt, left(p_worker, 120));
  update public.sou_orders set labor_cost = labor_cost + v_amt where id = p_order;
  return v_amt;
end $$;

create function public.sou_invoice_order(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.sou_orders; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.sou_orders where id = p_id and tenant_id = t and status in ('termine','livre') for update;
  if not found then raise exception 'commande non terminée'; end if;
  if o.customer_id is null then raise exception 'fabrication interne : pas de facture (transfert analytique)'; end if;
  if o.invoice_id is not null then raise exception 'déjà facturé'; end if;
  if o.price <= 0 then raise exception 'prix nul'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes) values (v_id, t, o.customer_id, 'soudure', o.project_id, current_date, 'Commande ' || o.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, o.title || ' (' || o.number || ')', 1, o.price, coalesce(v_vat, 18), '702');
  update public.sou_orders set invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- ===================== RPC Froid =====================
create function public.fro_set_contract_status(p_id uuid, p_to text) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.fro_contracts;
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.fro_contracts where id = p_id and tenant_id = t for update;
  if not found then raise exception 'contrat introuvable'; end if;
  if not ((c.status, p_to) in (('brouillon','actif'),('actif','termine'),('brouillon','annule'),('actif','annule'))) then raise exception 'transition % → % interdite', c.status, p_to; end if;
  update public.fro_contracts set status = p_to where id = p_id;
  if p_to = 'actif' then
    update public.fro_equipment set next_service_due = coalesce(next_service_due, c.start_date + make_interval(months => 12 / c.visits_per_year)) where contract_id = p_id and tenant_id = t;
  end if;
end $$;

create function public.fro_invoice_contract(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.fro_contracts; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.fro_contracts where id = p_id and tenant_id = t and status = 'actif' for update;
  if not found then raise exception 'contrat non actif'; end if;
  if c.annual_amount <= 0 then raise exception 'montant nul'; end if;
  if c.last_invoiced_on is not null and c.last_invoiced_on > current_date - interval '11 months' then raise exception 'déjà facturé le %', c.last_invoiced_on; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, notes) values (v_id, t, c.customer_id, 'froid', current_date, 'Contrat ' || c.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  values (t, v_id, 'Contrat d''entretien ' || c.number || ' (' || c.visits_per_year || ' visite(s)/an)', 1, c.annual_amount, coalesce(v_vat, 18), '706');
  update public.fro_contracts set last_invoiced_on = current_date where id = p_id;
  return v_id;
end $$;

create function public.fro_start_intervention(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  update public.fro_interventions set status = 'en_cours' where id = p_id and tenant_id = public.auth_tenant() and status = 'planifie';
  if not found then raise exception 'intervention introuvable ou déjà démarrée'; end if;
end $$;

create function public.fro_add_part(p_intervention uuid, p_designation text, p_qty numeric, p_price numeric, p_cost numeric default 0) returns void
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant();
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.fro_interventions where id = p_intervention and tenant_id = t and status = 'en_cours') then raise exception 'intervention non en cours'; end if;
  insert into public.fro_parts (tenant_id, intervention_id, designation, qty, unit_price, unit_cost) values (t, p_intervention, trim(p_designation), p_qty, p_price, coalesce(p_cost, 0));
end $$;

create function public.fro_complete_intervention(p_id uuid, p_labor numeric, p_report text) returns text
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); i public.fro_interventions; e public.fro_equipment; c public.fro_contracts; v_cov text; v_next date; v_visits int := 2;
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  select * into i from public.fro_interventions where id = p_id and tenant_id = t and status = 'en_cours' for update;
  if not found then raise exception 'intervention non en cours'; end if;
  if coalesce(p_labor, -1) < 0 then raise exception 'main d''œuvre invalide'; end if;
  if i.equipment_id is not null then
    select * into e from public.fro_equipment where id = i.equipment_id;
    if i.kind = 'depannage' and e.warranty_end is not null and e.warranty_end >= current_date then v_cov := 'garantie';
    elsif i.kind = 'entretien' and e.contract_id is not null then
      select * into c from public.fro_contracts where id = e.contract_id;
      if c.status = 'actif' and current_date between c.start_date and c.end_date then v_cov := 'contrat'; v_visits := c.visits_per_year; end if;
    end if;
  end if;
  update public.fro_interventions set status = 'termine', done_at = now(), labor_amount = round(p_labor), report = left(p_report, 2000), coverage = v_cov where id = p_id;
  if i.kind = 'entretien' and i.equipment_id is not null then
    v_next := current_date + make_interval(months => 12 / v_visits);
    update public.fro_equipment set next_service_due = v_next where id = i.equipment_id;
  end if;
  return coalesce(v_cov, 'facturable');
end $$;

create function public.fro_cancel_intervention(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('froid', 'write') then raise exception 'droit insuffisant'; end if;
  if exists (select 1 from public.fro_parts where intervention_id = p_id and tenant_id = public.auth_tenant()) then raise exception 'pièces saisies : terminer plutôt qu''annuler'; end if;
  update public.fro_interventions set status = 'annule' where id = p_id and tenant_id = public.auth_tenant() and status in ('planifie','en_cours');
  if not found then raise exception 'intervention introuvable'; end if;
end $$;

create function public.fro_invoice_intervention(p_id uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); i public.fro_interventions; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into i from public.fro_interventions where id = p_id and tenant_id = t and status = 'termine' for update;
  if not found then raise exception 'intervention non terminée'; end if;
  if i.invoice_id is not null then raise exception 'déjà facturée'; end if;
  if i.coverage = 'garantie' then raise exception 'sous garantie : rien à facturer'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, notes) values (v_id, t, i.customer_id, 'froid', current_date, 'Intervention ' || i.number);
  if i.coverage is null and i.labor_amount > 0 then
    insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
    values (t, v_id, 'Main d''œuvre ' || i.kind || ' (' || i.number || ')', 1, i.labor_amount, coalesce(v_vat, 18), '706');
  end if;
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, designation, qty, unit_price, coalesce(v_vat, 18), '701' from public.fro_parts where intervention_id = p_id and unit_price > 0 order by created_at;
  if not exists (select 1 from public.acct_invoice_lines where invoice_id = v_id) then raise exception 'rien à facturer'; end if;
  update public.fro_interventions set invoice_id = v_id where id = p_id;
  return v_id;
end $$;

-- ===================== Vues =====================
create view public.sou_order_view with (security_invoker = true) as
select o.*, o.mat_cost + o.labor_cost as cost_total, o.price - o.mat_cost - o.labor_cost as margin,
  (o.status in ('accepte','en_fabrication') and o.due_date is not null and o.due_date < current_date) as late
from public.sou_orders o;
create view public.fro_equipment_view with (security_invoker = true) as
select e.*, p.name as customer_name, (e.next_service_due is not null and e.next_service_due <= current_date + 30) as service_due,
  (e.warranty_end is not null and e.warranty_end >= current_date) as under_warranty
from public.fro_equipment e join public.parties p on p.id = e.customer_id;
create view public.fro_intervention_view with (security_invoker = true) as
select i.*, p.name as customer_name, coalesce((select sum(round(f.qty * f.unit_price)) from public.fro_parts f where f.intervention_id = i.id), 0) as parts_total,
  (i.status in ('planifie','en_cours') and i.planned_date < current_date) as late
from public.fro_interventions i join public.parties p on p.id = i.customer_id;

-- ===================== Audit + RLS + privilèges =====================
do $$
declare t text; mod text;
begin
  foreach t in array array['sou_orders','sou_consumptions','sou_labor','fro_contracts','fro_equipment','fro_interventions','fro_parts'] loop
    mod := case when t like 'sou_%' then 'soudure' else 'froid' end;
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || t, t, mod);
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L))', t || '_s', t, mod);
    if t in ('sou_orders','fro_contracts','fro_equipment','fro_interventions') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(%L,''write''))', t || '_i', t, mod);
    end if;
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;
create policy sou_orders_u on public.sou_orders for update to authenticated using (tenant_id = public.auth_tenant() and status in ('devis','accepte') and public.has_module('soudure','write')) with check (tenant_id = public.auth_tenant() and status in ('devis','accepte') and public.has_module('soudure','write'));
create policy sou_orders_d on public.sou_orders for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'devis' and public.has_module('soudure','write'));
create policy fro_contracts_u on public.fro_contracts for update to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('froid','write')) with check (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('froid','write'));
create policy fro_contracts_d on public.fro_contracts for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'brouillon' and public.has_module('froid','write'));
create policy fro_equipment_u on public.fro_equipment for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module('froid','write')) with check (tenant_id = public.auth_tenant() and public.has_module('froid','write'));
create policy fro_interventions_u on public.fro_interventions for update to authenticated using (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('froid','write')) with check (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('froid','write'));
create policy fro_interventions_d on public.fro_interventions for delete to authenticated using (tenant_id = public.auth_tenant() and status = 'planifie' and public.has_module('froid','write'));

revoke insert, update, delete on public.sou_consumptions, public.sou_labor, public.fro_parts from authenticated;
revoke update, delete on public.sou_orders, public.fro_contracts, public.fro_equipment, public.fro_interventions from authenticated;
revoke delete on public.fro_equipment from authenticated;
grant update (customer_id, project_id, kind, title, description, price, due_date) on public.sou_orders to authenticated;
grant delete on public.sou_orders, public.fro_contracts, public.fro_interventions to authenticated;
grant update (customer_id, start_date, end_date, visits_per_year, annual_amount, notes) on public.fro_contracts to authenticated;
grant update (customer_id, site, kind, brand, model, serial, btu, install_date, warranty_end, contract_id, next_service_due, active) on public.fro_equipment to authenticated;
grant update (customer_id, equipment_id, kind, planned_date, technician, description) on public.fro_interventions to authenticated;
revoke insert (status, mat_cost, labor_cost, number, delivered_on, invoice_id) on public.sou_orders from authenticated;
revoke insert (status, number, last_invoiced_on) on public.fro_contracts from authenticated;
revoke insert (status, number, labor_amount, coverage, done_at, invoice_id, report) on public.fro_interventions from authenticated;
grant select on public.sou_order_view, public.fro_equipment_view, public.fro_intervention_view to authenticated;
revoke all on public.sou_order_view, public.fro_equipment_view, public.fro_intervention_view from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on function public.ws_set_number(), public.sou_check(), public.fro_equipment_check(), public.fro_intervention_check() from public, anon, authenticated;
revoke execute on function public.sou_set_status(uuid,text), public.sou_consume(uuid,uuid,numeric,text), public.sou_log_labor(uuid,date,numeric,numeric,text), public.sou_invoice_order(uuid),
  public.fro_set_contract_status(uuid,text), public.fro_invoice_contract(uuid), public.fro_start_intervention(uuid), public.fro_add_part(uuid,text,numeric,numeric,numeric),
  public.fro_complete_intervention(uuid,numeric,text), public.fro_cancel_intervention(uuid), public.fro_invoice_intervention(uuid) from public, anon;
grant execute on function public.sou_set_status(uuid,text), public.sou_consume(uuid,uuid,numeric,text), public.sou_log_labor(uuid,date,numeric,numeric,text), public.sou_invoice_order(uuid),
  public.fro_set_contract_status(uuid,text), public.fro_invoice_contract(uuid), public.fro_start_intervention(uuid), public.fro_add_part(uuid,text,numeric,numeric,numeric),
  public.fro_complete_intervention(uuid,numeric,text), public.fro_cancel_intervention(uuid), public.fro_invoice_intervention(uuid) to authenticated;

-- ===================== Cockpit : alertes soudure/froid =====================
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
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

