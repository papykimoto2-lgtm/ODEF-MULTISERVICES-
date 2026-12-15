-- J4 : comptabilité SYSCOHADA, analytique, facturation, règlements, trésorerie, point d'extension e-facture
-- Droits : lecture = rôle >= manager ; écriture = admin/owner (acct_can). À ajuster quand les profils du §15 seront définis.
create function public.acct_can(need text default 'read') returns boolean language sql stable security definer set search_path = '' as $$
  select public.auth_tenant() is not null and public.role_rank(public.auth_role()) >= case need when 'read' then 2 else 3 end $$;

create table public.tenant_settings (
  tenant_id uuid primary key default public.auth_tenant() references public.tenants(id) on delete cascade,
  legal_name text check (length(legal_name) <= 160), tax_id text check (length(tax_id) <= 40), rccm text check (length(rccm) <= 40),
  tax_regime text check (length(tax_regime) <= 60), address text check (length(address) <= 300), phone text check (length(phone) <= 40), email text check (length(email) <= 160),
  vat_rate numeric(4,2) not null default 18 check (vat_rate between 0 and 30),
  invoice_footer text check (length(invoice_footer) <= 500),
  einvoice_enabled boolean not null default false, einvoice_provider text check (length(einvoice_provider) <= 60)
);

create table public.acct_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text not null check (number ~ '^[1-9][0-9]{1,7}$'),
  label text not null check (length(label) between 2 and 160),
  postable boolean not null default true, active boolean not null default true,
  unique (tenant_id, number)
);
create table public.acct_journals (
  tenant_id uuid not null references public.tenants(id) on delete cascade, code text not null check (code ~ '^[A-Z]{2,4}$'), label text not null,
  primary key (tenant_id, code)
);
create table public.acct_years (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  label text not null check (label ~ '^[0-9]{4}$'), start_date date not null, end_date date not null,
  closed boolean not null default false,
  unique (tenant_id, label), check (end_date > start_date and end_date - start_date <= 400)
);
create table public.acct_counters (tenant_id uuid not null, key text not null, last int not null default 0, primary key (tenant_id, key));

create table public.acct_cash_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 80),
  kind text not null check (kind in ('caisse','banque','mobile_money')),
  gl_account text not null, active boolean not null default true,
  unique (tenant_id, name), unique (id, tenant_id),
  foreign key (tenant_id, gl_account) references public.acct_accounts(tenant_id, number)
);

create table public.acct_entries (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  number text not null, journal_code text not null, year_id uuid not null references public.acct_years(id),
  entry_date date not null, label text not null check (length(label) between 2 and 200), ref text check (length(ref) <= 60),
  source_type text, source_id uuid, reversal_of uuid references public.acct_entries(id),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id),
  foreign key (tenant_id, journal_code) references public.acct_journals(tenant_id, code)
);
create unique index on public.acct_entries (reversal_of) where reversal_of is not null;
create index on public.acct_entries (tenant_id, entry_date);
create index on public.acct_entries (source_type, source_id);

create table public.acct_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null, entry_id uuid not null, line_no smallint not null,
  account text not null,
  debit numeric(15,0) not null default 0 check (debit >= 0), credit numeric(15,0) not null default 0 check (credit >= 0),
  party_id uuid references public.parties(id),
  pole text references public.modules(code), project_id uuid, asset text check (length(asset) <= 60), cost_center text check (length(cost_center) <= 60),
  cash_account_id uuid, label text check (length(label) <= 200), reconciled_at date,
  foreign key (entry_id, tenant_id) references public.acct_entries(id, tenant_id),
  foreign key (tenant_id, account) references public.acct_accounts(tenant_id, number),
  check ((debit > 0) <> (credit > 0)),
  check (left(account, 1) not in ('6','7') or pole is not null)
);
create index on public.acct_lines (entry_id);
create index on public.acct_lines (tenant_id, account);
create index on public.acct_lines (cash_account_id) where cash_account_id is not null;
create index on public.acct_lines (party_id) where party_id is not null;

-- Intégrité : écritures équilibrées (différé), immuables
create function public.acct_check_balance() returns trigger language plpgsql as $$
declare d numeric; c numeric;
begin
  select sum(debit), sum(credit) into d, c from public.acct_lines where entry_id = new.entry_id;
  if d is distinct from c or d is null then raise exception 'écriture déséquilibrée'; end if;
  return null;
end $$;
create constraint trigger acct_bal after insert on public.acct_lines deferrable initially deferred for each row execute function public.acct_check_balance();

create function public.acct_immutable() returns trigger language plpgsql as $$
begin
  if tg_table_name = 'acct_lines' and tg_op = 'UPDATE' and current_setting('acct.internal', true) = '1'
     and (new.debit, new.credit, new.account, new.entry_id, new.party_id, new.pole, new.project_id) is not distinct from (old.debit, old.credit, old.account, old.entry_id, old.party_id, old.pole, old.project_id) then
    return new;
  end if;
  raise exception 'écriture comptable immuable : utiliser la contre-passation';
end $$;
create trigger acct_entries_imm before update or delete on public.acct_entries for each row execute function public.acct_immutable();
create trigger acct_lines_imm   before update or delete on public.acct_lines   for each row execute function public.acct_immutable();

create function public.acct_next(p_tenant uuid, p_key text) returns int language sql security definer set search_path = '' as $$
  insert into public.acct_counters (tenant_id, key, last) values (p_tenant, p_key, 1)
  on conflict (tenant_id, key) do update set last = public.acct_counters.last + 1 returning last $$;

-- Passage d'écriture (interne)
create function public.acct_post(p_tenant uuid, p_journal text, p_date date, p_label text, p_ref text, p_stype text, p_sid uuid, p_lines jsonb, p_reversal uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare y public.acct_years; v_id uuid := gen_random_uuid(); l jsonb; i int := 0; d numeric := 0; c numeric := 0; v_deb numeric; v_cre numeric; v_acc text;
begin
  select * into y from public.acct_years where tenant_id = p_tenant and p_date between start_date and end_date;
  if not found then raise exception 'aucun exercice ouvert pour le %', p_date; end if;
  if y.closed then raise exception 'exercice % clôturé', y.label; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 then raise exception 'écriture incomplète'; end if;
  insert into public.acct_entries (id, tenant_id, number, journal_code, year_id, entry_date, label, ref, source_type, source_id, reversal_of)
  values (v_id, p_tenant, p_journal || '-' || y.label || '-' || lpad(public.acct_next(p_tenant, 'E-' || p_journal || '-' || y.label)::text, 5, '0'),
          p_journal, y.id, p_date, left(p_label, 200), left(p_ref, 60), p_stype, p_sid, p_reversal);
  for l in select * from jsonb_array_elements(p_lines) loop
    i := i + 1; v_acc := l->>'account'; v_deb := coalesce((l->>'debit')::numeric, 0); v_cre := coalesce((l->>'credit')::numeric, 0);
    if not exists (select 1 from public.acct_accounts where tenant_id = p_tenant and number = v_acc and postable and active) then raise exception 'compte % invalide ou non imputable', v_acc; end if;
    if left(v_acc, 2) in ('40', '41') and nullif(l->>'party_id', '') is null then raise exception 'tiers obligatoire sur le compte %', v_acc; end if;
    insert into public.acct_lines (tenant_id, entry_id, line_no, account, debit, credit, party_id, pole, project_id, asset, cost_center, cash_account_id, label)
    values (p_tenant, v_id, i, v_acc, v_deb, v_cre, nullif(l->>'party_id', '')::uuid, nullif(l->>'pole', ''), nullif(l->>'project_id', '')::uuid,
            nullif(l->>'asset', ''), nullif(l->>'cost_center', ''), nullif(l->>'cash_account_id', '')::uuid, left(l->>'label', 200));
    d := d + v_deb; c := c + v_cre;
  end loop;
  if d <> c or d = 0 then raise exception 'écriture déséquilibrée (débit % / crédit %)', d, c; end if;
  return v_id;
end $$;

create function public.acct_manual_entry(p_journal text, p_date date, p_label text, p_ref text, p_lines jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if p_journal not in ('OD', 'AN') then raise exception 'saisie manuelle réservée aux journaux OD et AN'; end if;
  return public.acct_post(public.auth_tenant(), p_journal, p_date, p_label, p_ref, null, null, p_lines);
end $$;

create function public.acct_reverse(p_entry uuid, p_date date, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e public.acct_entries; v_lines jsonb;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into e from public.acct_entries where id = p_entry and tenant_id = public.auth_tenant();
  if not found then raise exception 'écriture introuvable'; end if;
  if e.source_type is not null then raise exception 'écriture générée par un document : annuler le document (avoir / règlement)'; end if;
  if e.reversal_of is not null then raise exception 'contre-passation non annulable'; end if;
  select jsonb_agg(jsonb_build_object('account', account, 'debit', credit, 'credit', debit, 'party_id', party_id, 'pole', pole, 'project_id', project_id,
    'asset', asset, 'cost_center', cost_center, 'cash_account_id', cash_account_id, 'label', label) order by line_no) into v_lines from public.acct_lines where entry_id = p_entry;
  return public.acct_post(e.tenant_id, e.journal_code, p_date, 'Contre-passation ' || e.number || coalesce(' : ' || nullif(trim(p_reason), ''), ''), e.number, null, null, v_lines, p_entry);
end $$;

create function public.acct_open_year(p_label text, p_start date, p_end date) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if exists (select 1 from public.acct_years where tenant_id = t and daterange(start_date, end_date, '[]') && daterange(p_start, p_end, '[]')) then raise exception 'chevauchement d''exercice'; end if;
  insert into public.acct_years (tenant_id, label, start_date, end_date) values (t, p_label, p_start, p_end) returning id into v_id;
  return v_id;
end $$;
create function public.acct_set_year_closed(p_id uuid, p_closed boolean) returns void language plpgsql security definer set search_path = '' as $$
declare y public.acct_years;
begin
  if p_closed and not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if not p_closed and public.auth_role() <> 'owner' then raise exception 'réouverture réservée à la direction'; end if;
  select * into y from public.acct_years where id = p_id and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'exercice introuvable'; end if;
  if p_closed and exists (select 1 from public.acct_years where tenant_id = y.tenant_id and end_date < y.start_date and not closed) then raise exception 'clôturer d''abord l''exercice précédent'; end if;
  update public.acct_years set closed = p_closed where id = p_id;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id) values (y.tenant_id, auth.uid(), case when p_closed then 'CLOSE_YEAR' else 'REOPEN_YEAR' end, null, 'acct_years', p_id::text);
end $$;

-- ===== Facturation client =====
create table public.acct_invoices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  doc_type text not null default 'facture' check (doc_type in ('facture','avoir')),
  number text, party_id uuid references public.parties(id),
  pole text references public.modules(code), project_id uuid,
  invoice_date date not null default current_date, due_date date,
  status text not null default 'brouillon' check (status in ('brouillon','emise','payee_partielle','payee','annulee')),
  total_ht numeric(15,0), total_vat numeric(15,0), total_ttc numeric(15,0), paid numeric(15,0) not null default 0 check (paid >= 0),
  original_id uuid references public.acct_invoices(id), source_sale_id uuid,
  notes text check (length(notes) <= 1000), entry_id uuid,
  einvoice_status text not null default 'non_applicable', einvoice_ref text,
  issued_at timestamptz, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (paid <= coalesce(total_ttc, paid))
);
create unique index on public.acct_invoices (source_sale_id) where source_sale_id is not null and doc_type = 'facture';
create index on public.acct_invoices (tenant_id, status, due_date);
create table public.acct_invoice_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(), invoice_id uuid not null,
  designation text not null check (length(designation) between 1 and 300),
  qty numeric(14,3) not null default 1 check (qty > 0), unit_price numeric(15,2) not null default 0,
  vat_rate numeric(4,2) not null default 18 check (vat_rate between 0 and 30),
  account_number text not null default '706',
  foreign key (invoice_id, tenant_id) references public.acct_invoices(id, tenant_id) on delete cascade,
  foreign key (tenant_id, account_number) references public.acct_accounts(tenant_id, number), check (left(account_number, 1) = '7')
);
create index on public.acct_invoice_lines (invoice_id);

create table public.acct_einvoice_outbox (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  invoice_id uuid not null unique,
  status text not null default 'pending' check (status in ('pending','sent','accepted','rejected','error')),
  provider text, payload jsonb not null, response jsonb, attempts int not null default 0,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

-- ===== Factures fournisseurs =====
create table public.acct_bills (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, supplier_id uuid not null references public.parties(id), supplier_ref text check (length(supplier_ref) <= 60),
  pole text not null references public.modules(code), project_id uuid,
  bill_date date not null default current_date, due_date date,
  status text not null default 'brouillon' check (status in ('brouillon','comptabilisee','payee_partielle','payee','annulee')),
  total_ht numeric(15,0), total_vat numeric(15,0), total_ttc numeric(15,0), paid numeric(15,0) not null default 0 check (paid >= 0),
  notes text check (length(notes) <= 1000), entry_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id), check (paid <= coalesce(total_ttc, paid))
);
create unique index on public.acct_bills (tenant_id, supplier_id, supplier_ref) where supplier_ref is not null;
create table public.acct_bill_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(), bill_id uuid not null,
  designation text not null check (length(designation) between 1 and 300),
  amount_ht numeric(15,0) not null check (amount_ht > 0), vat_rate numeric(4,2) not null default 18 check (vat_rate between 0 and 30),
  account_number text not null default '601',
  foreign key (bill_id, tenant_id) references public.acct_bills(id, tenant_id) on delete cascade,
  foreign key (tenant_id, account_number) references public.acct_accounts(tenant_id, number), check (left(account_number, 1) in ('2','6'))
);
create index on public.acct_bill_lines (bill_id);

-- ===== Règlements =====
create table public.acct_payments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('client','fournisseur')),
  party_id uuid not null references public.parties(id), invoice_id uuid, bill_id uuid,
  cash_account_id uuid not null, amount numeric(15,0) not null check (amount > 0), pay_date date not null,
  method text not null check (method in ('especes','virement','cheque','mobile_money')), ref text check (length(ref) <= 60),
  status text not null default 'enregistre' check (status in ('en_validation','enregistre','rejete')),
  approval_id uuid, entry_id uuid, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (cash_account_id, tenant_id) references public.acct_cash_accounts(id, tenant_id)
);
create index on public.acct_payments (tenant_id, pay_date desc);

-- Transferts analytiques internes (hors grand livre) — neutralisés en consolidation
create table public.acct_internal_transfers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  transfer_date date not null default current_date,
  from_pole text not null references public.modules(code), to_pole text not null references public.modules(code), project_id uuid,
  amount numeric(15,0) not null check (amount > 0), source_type text, source_id uuid, label text,
  created_at timestamptz not null default now(), check (from_pole <> to_pole)
);
create unique index on public.acct_internal_transfers (source_type, source_id) where source_id is not null;

-- Gardes (brouillon uniquement, sauf fonctions internes)
create function public.acct_guard() returns trigger language plpgsql as $$
declare st text;
begin
  if current_setting('acct.internal', true) = '1' then return coalesce(new, old); end if;
  if tg_table_name = 'acct_invoice_lines' then select status into st from public.acct_invoices where id = coalesce(new.invoice_id, old.invoice_id);
  elsif tg_table_name = 'acct_bill_lines' then select status into st from public.acct_bills where id = coalesce(new.bill_id, old.bill_id);
  else st := old.status; end if;
  if st is not null and st <> 'brouillon' then raise exception 'document verrouillé (statut %)', st; end if;
  return coalesce(new, old);
end $$;
create trigger g1 before insert or update or delete on public.acct_invoice_lines for each row execute function public.acct_guard();
create trigger g2 before insert or update or delete on public.acct_bill_lines    for each row execute function public.acct_guard();
create trigger g3 before update or delete on public.acct_invoices for each row execute function public.acct_guard();
create trigger g4 before update or delete on public.acct_bills    for each row execute function public.acct_guard();

-- Brouillons (security invoker => RLS)
create function public.acct_save_invoice(p_inv jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_inv->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.acct_invoices (party_id, pole, project_id, invoice_date, due_date, notes)
    values ((p_inv->>'party_id')::uuid, p_inv->>'pole', nullif(p_inv->>'project_id', '')::uuid, coalesce(nullif(p_inv->>'invoice_date', '')::date, current_date),
            nullif(p_inv->>'due_date', '')::date, nullif(p_inv->>'notes', '')) returning id into v_id;
  else
    update public.acct_invoices set party_id = (p_inv->>'party_id')::uuid, pole = p_inv->>'pole', project_id = nullif(p_inv->>'project_id', '')::uuid,
      invoice_date = coalesce(nullif(p_inv->>'invoice_date', '')::date, invoice_date), due_date = nullif(p_inv->>'due_date', '')::date, notes = nullif(p_inv->>'notes', '') where id = v_id;
    if not found then raise exception 'facture introuvable'; end if;
    delete from public.acct_invoice_lines where invoice_id = v_id;
  end if;
  insert into public.acct_invoice_lines (invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select v_id, l->>'designation', (l->>'qty')::numeric, (l->>'unit_price')::numeric, (l->>'vat_rate')::numeric, l->>'account_number' from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

create function public.acct_save_bill(p_bill jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_bill->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.acct_bills (supplier_id, supplier_ref, pole, project_id, bill_date, due_date, notes)
    values ((p_bill->>'supplier_id')::uuid, nullif(p_bill->>'supplier_ref', ''), p_bill->>'pole', nullif(p_bill->>'project_id', '')::uuid,
            coalesce(nullif(p_bill->>'bill_date', '')::date, current_date), nullif(p_bill->>'due_date', '')::date, nullif(p_bill->>'notes', '')) returning id into v_id;
  else
    update public.acct_bills set supplier_id = (p_bill->>'supplier_id')::uuid, supplier_ref = nullif(p_bill->>'supplier_ref', ''), pole = p_bill->>'pole',
      project_id = nullif(p_bill->>'project_id', '')::uuid, bill_date = coalesce(nullif(p_bill->>'bill_date', '')::date, bill_date), due_date = nullif(p_bill->>'due_date', '')::date,
      notes = nullif(p_bill->>'notes', '') where id = v_id;
    if not found then raise exception 'facture introuvable'; end if;
    delete from public.acct_bill_lines where bill_id = v_id;
  end if;
  insert into public.acct_bill_lines (bill_id, designation, amount_ht, vat_rate, account_number)
  select v_id, l->>'designation', (l->>'amount_ht')::numeric, (l->>'vat_rate')::numeric, l->>'account_number' from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

-- Payload e-facture neutre (point d'extension)
create function public.acct_einvoice_payload(p_id uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('schema', 'odef.einvoice.v1', 'type', i.doc_type, 'number', i.number, 'date', i.invoice_date, 'due_date', i.due_date, 'currency', 'XOF',
    'seller', jsonb_build_object('name', s.legal_name, 'tax_id', s.tax_id, 'rccm', s.rccm, 'address', s.address),
    'buyer', jsonb_build_object('name', p.name, 'tax_id', p.tax_id, 'address', p.address),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('designation', l.designation, 'qty', l.qty, 'unit_price', l.unit_price, 'vat_rate', l.vat_rate) order by l.id), '[]')
              from public.acct_invoice_lines l where l.invoice_id = i.id),
    'totals', jsonb_build_object('ht', i.total_ht, 'vat', i.total_vat, 'ttc', i.total_ttc), 'original_number', (select number from public.acct_invoices o where o.id = i.original_id))
  from public.acct_invoices i left join public.tenant_settings s on s.tenant_id = i.tenant_id left join public.parties p on p.id = i.party_id
  where i.id = p_id and i.tenant_id = public.auth_tenant() $$;

create function public.acct_issue_invoice(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); inv public.acct_invoices; r record; o public.acct_invoices; v_lines jsonb := '[]'; v_ht numeric := 0; v_vat numeric := 0; v_ttc numeric;
  v_sign int; v_yr text; v_num text; v_entry uuid; v_n int;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into inv from public.acct_invoices where id = p_id and tenant_id = t for update;
  if not found or inv.status <> 'brouillon' then raise exception 'facture non émettable'; end if;
  if inv.party_id is null or inv.pole is null then raise exception 'client et pôle obligatoires'; end if;
  if not exists (select 1 from public.acct_invoice_lines where invoice_id = p_id) then raise exception 'facture vide'; end if;
  v_sign := case when inv.doc_type = 'avoir' then -1 else 1 end;
  for r in select account_number a, sum(round(qty * unit_price)) amt from public.acct_invoice_lines where invoice_id = p_id group by 1 having sum(round(qty * unit_price)) <> 0 loop
    v_ht := v_ht + r.amt;
    v_lines := v_lines || jsonb_build_object('account', r.a, 'pole', inv.pole, 'project_id', inv.project_id,
      case when r.amt * v_sign > 0 then 'credit' else 'debit' end, abs(r.amt), 'label', inv.doc_type);
  end loop;
  for r in select vat_rate vr, sum(round(qty * unit_price)) base from public.acct_invoice_lines where invoice_id = p_id group by 1 loop
    v_n := round(r.base * r.vr / 100); v_vat := v_vat + v_n;
    if v_n <> 0 then v_lines := v_lines || jsonb_build_object('account', '443', case when v_n * v_sign > 0 then 'credit' else 'debit' end, abs(v_n), 'label', 'TVA facturée'); end if;
  end loop;
  v_ttc := v_ht + v_vat;
  if v_ttc <= 0 then raise exception 'total TTC doit être positif'; end if;
  v_lines := v_lines || jsonb_build_object('account', '411', case when v_sign > 0 then 'debit' else 'credit' end, v_ttc, 'party_id', inv.party_id, 'pole', inv.pole, 'project_id', inv.project_id);
  if inv.doc_type = 'avoir' then
    select * into o from public.acct_invoices where id = inv.original_id and tenant_id = t for update;
    if not found or o.status not in ('emise','payee_partielle') or v_ttc > o.total_ttc - o.paid then raise exception 'avoir supérieur au solde de la facture d''origine'; end if;
  end if;
  v_yr := to_char(inv.invoice_date, 'YYYY');
  v_num := case when inv.doc_type = 'avoir' then 'AV' else 'FA' end || '-' || v_yr || '-' || lpad(public.acct_next(t, 'I-' || inv.doc_type || '-' || v_yr)::text, 5, '0');
  v_entry := public.acct_post(t, 'VE', inv.invoice_date, (case when inv.doc_type = 'avoir' then 'Avoir ' else 'Facture ' end) || v_num, v_num, 'invoice', p_id, v_lines);
  perform set_config('acct.internal', '1', true);
  update public.acct_invoices set number = v_num, total_ht = v_ht, total_vat = v_vat, total_ttc = v_ttc, entry_id = v_entry, issued_at = now(),
    due_date = coalesce(due_date, invoice_date + 30),
    status = case when inv.doc_type = 'avoir' then 'payee' else 'emise' end, paid = case when inv.doc_type = 'avoir' then v_ttc else 0 end where id = p_id;
  if inv.doc_type = 'avoir' then
    update public.acct_invoices set paid = paid + v_ttc, status = case when paid + v_ttc >= total_ttc then 'payee' else 'payee_partielle' end where id = inv.original_id;
  end if;
  if exists (select 1 from public.tenant_settings where tenant_id = t and einvoice_enabled) then
    update public.acct_invoices set einvoice_status = 'pending' where id = p_id;
    insert into public.acct_einvoice_outbox (tenant_id, invoice_id, provider, payload)
    values (t, p_id, (select einvoice_provider from public.tenant_settings where tenant_id = t), public.acct_einvoice_payload(p_id));
  end if;
  return v_num;
end $$;

create function public.acct_credit_note(p_invoice uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.acct_invoices; v_id uuid := gen_random_uuid();
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into o from public.acct_invoices where id = p_invoice and tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle');
  if not found then raise exception 'avoir impossible sur cette facture'; end if;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, doc_type, party_id, pole, project_id, invoice_date, original_id, notes)
  values (v_id, t, 'avoir', o.party_id, o.pole, o.project_id, current_date, o.id, 'Avoir sur ' || o.number);
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, designation, qty, unit_price, vat_rate, account_number from public.acct_invoice_lines where invoice_id = p_invoice;
  return v_id;
end $$;

create function public.acct_invoice_from_sale(p_sale uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.mat_sales; v_id uuid := gen_random_uuid(); v_vat numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into s from public.mat_sales where id = p_sale and tenant_id = t and status = 'livre';
  if not found then raise exception 'vente non livrée'; end if;
  if s.channel = 'chantier_interne' then raise exception 'vente interne : pas de facture (transfert analytique)'; end if;
  if s.customer_id is null then raise exception 'client obligatoire pour facturer'; end if;
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, invoice_date, source_sale_id, notes) values (v_id, t, s.customer_id, 'materiaux', current_date, p_sale, 'Vente ' || s.number || ' / ' || coalesce(s.delivery_number, ''));
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, p.name, l.qty, l.unit_price, coalesce(v_vat, 18), '701' from public.mat_sale_lines l join public.mat_products p on p.id = l.product_id where l.sale_id = p_sale;
  if s.discount > 0 then insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number) values (t, v_id, 'Remise commerciale', 1, -s.discount, coalesce(v_vat, 18), '701'); end if;
  return v_id;
end $$;

create function public.acct_post_bill(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); b public.acct_bills; r record; v_lines jsonb := '[]'; v_ht numeric := 0; v_vat numeric := 0; v_n numeric; v_num text; v_entry uuid; v_yr text;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into b from public.acct_bills where id = p_id and tenant_id = t for update;
  if not found or b.status <> 'brouillon' then raise exception 'facture non comptabilisable'; end if;
  for r in select account_number a, sum(amount_ht) amt from public.acct_bill_lines where bill_id = p_id group by 1 loop
    v_ht := v_ht + r.amt; v_lines := v_lines || jsonb_build_object('account', r.a, 'debit', r.amt, 'pole', b.pole, 'project_id', b.project_id);
  end loop;
  if v_ht = 0 then raise exception 'facture vide'; end if;
  for r in select vat_rate vr, sum(amount_ht) base from public.acct_bill_lines where bill_id = p_id group by 1 loop
    v_n := round(r.base * r.vr / 100); v_vat := v_vat + v_n;
    if v_n > 0 then v_lines := v_lines || jsonb_build_object('account', '4452', 'debit', v_n, 'label', 'TVA récupérable sur achats'); end if;
  end loop;
  v_lines := v_lines || jsonb_build_object('account', '401', 'credit', v_ht + v_vat, 'party_id', b.supplier_id);
  v_yr := to_char(b.bill_date, 'YYYY');
  v_num := 'AF-' || v_yr || '-' || lpad(public.acct_next(t, 'B-' || v_yr)::text, 5, '0');
  v_entry := public.acct_post(t, 'AC', b.bill_date, 'Facture fournisseur ' || coalesce(b.supplier_ref, v_num), coalesce(b.supplier_ref, v_num), 'bill', p_id, v_lines);
  perform set_config('acct.internal', '1', true);
  update public.acct_bills set number = v_num, total_ht = v_ht, total_vat = v_vat, total_ttc = v_ht + v_vat, entry_id = v_entry, status = 'comptabilisee', due_date = coalesce(due_date, bill_date + 30) where id = p_id;
  return v_num;
end $$;

-- Règlements
create function public.acct_finalize_payment(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare p public.acct_payments; c public.acct_cash_accounts; v_lines jsonb; v_entry uuid; v_ttc numeric; v_paid numeric;
begin
  select * into p from public.acct_payments where id = p_id and status in ('en_validation', 'enregistre') and entry_id is null for update;
  if not found then return; end if;
  select * into c from public.acct_cash_accounts where id = p.cash_account_id;
  perform set_config('acct.internal', '1', true);
  if p.kind = 'client' then
    v_lines := jsonb_build_array(jsonb_build_object('account', c.gl_account, 'debit', p.amount, 'cash_account_id', c.id),
                                 jsonb_build_object('account', case when p.invoice_id is null then '419' else '411' end, 'credit', p.amount, 'party_id', p.party_id));
    if p.invoice_id is not null then
      select total_ttc, paid into v_ttc, v_paid from public.acct_invoices where id = p.invoice_id for update;
      if p.amount > v_ttc - v_paid then raise exception 'règlement supérieur au solde de la facture'; end if;
      update public.acct_invoices set paid = paid + p.amount, status = case when paid + p.amount >= total_ttc then 'payee' else 'payee_partielle' end where id = p.invoice_id;
    end if;
  else
    v_lines := jsonb_build_array(jsonb_build_object('account', case when p.bill_id is null then '409' else '401' end, 'debit', p.amount, 'party_id', p.party_id),
                                 jsonb_build_object('account', c.gl_account, 'credit', p.amount, 'cash_account_id', c.id));
    if p.bill_id is not null then
      select total_ttc, paid into v_ttc, v_paid from public.acct_bills where id = p.bill_id for update;
      if p.amount > v_ttc - v_paid then raise exception 'règlement supérieur au solde de la facture'; end if;
      update public.acct_bills set paid = paid + p.amount, status = case when paid + p.amount >= total_ttc then 'payee' else 'payee_partielle' end where id = p.bill_id;
    end if;
  end if;
  v_entry := public.acct_post(p.tenant_id, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p.pay_date,
    (case when p.kind = 'client' then 'Encaissement ' else 'Paiement ' end) || coalesce(p.ref, p.method), p.ref, 'payment', p.id, v_lines);
  update public.acct_payments set entry_id = v_entry, status = 'enregistre' where id = p_id;
end $$;

create function public.acct_record_payment(p_kind text, p_party uuid, p_invoice uuid, p_bill uuid, p_cash uuid, p_amount numeric, p_date date, p_method text, p_ref text)
returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid(); v_apr uuid; v_st text; v_party uuid := p_party; v_out numeric;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if not exists (select 1 from public.acct_cash_accounts where id = p_cash and tenant_id = t and active) then raise exception 'compte de trésorerie invalide'; end if;
  if p_kind = 'client' and p_invoice is not null then
    select party_id, total_ttc - paid into v_party, v_out from public.acct_invoices where id = p_invoice and tenant_id = t and doc_type = 'facture' and status in ('emise', 'payee_partielle');
    if v_party is null then raise exception 'facture non réglable'; end if;
  elsif p_kind = 'fournisseur' and p_bill is not null then
    select supplier_id, total_ttc - paid into v_party, v_out from public.acct_bills where id = p_bill and tenant_id = t and status in ('comptabilisee', 'payee_partielle');
    if v_party is null then raise exception 'facture non réglable'; end if;
  end if;
  if v_out is not null and p_amount > v_out then raise exception 'montant supérieur au solde (%)', v_out; end if;
  if v_party is null or not exists (select 1 from public.parties where id = v_party and tenant_id = t) then raise exception 'tiers invalide'; end if;
  insert into public.acct_payments (id, tenant_id, kind, party_id, invoice_id, bill_id, cash_account_id, amount, pay_date, method, ref, status)
  values (v_id, t, p_kind, v_party, case when p_kind = 'client' then p_invoice end, case when p_kind = 'fournisseur' then p_bill end, p_cash, p_amount, p_date, p_method, left(p_ref, 60), 'en_validation');
  if p_kind = 'fournisseur' then
    v_apr := public.request_approval('paiement_fournisseur', null, 'acct_payments', v_id::text, 'Paiement fournisseur ' || coalesce(p_ref, ''), p_amount);
    perform set_config('acct.internal', '1', true);
    update public.acct_payments set approval_id = v_apr where id = v_id;
    select status into v_st from public.approvals where id = v_apr;
    if v_st <> 'approved' then return 'en_validation'; end if;
  end if;
  perform public.acct_finalize_payment(v_id);
  return 'enregistre';
end $$;

create function public.acct_on_approval() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = old.status or old.status <> 'pending' or new.entity is distinct from 'acct_payments' then return null; end if;
  perform set_config('acct.internal', '1', true);
  if new.status = 'approved' then perform public.acct_finalize_payment(new.entity_id::uuid);
  else update public.acct_payments set status = 'rejete' where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation'; end if;
  return null;
end $$;
create trigger acct_on_approval after update of status on public.approvals for each row execute function public.acct_on_approval();

-- Trésorerie : opérations diverses, transferts, pointage
create function public.acct_cash_operation(p_kind text, p_cash uuid, p_amount numeric, p_date date, p_label text, p_account text, p_pole text, p_project uuid, p_party uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.acct_cash_accounts; v_lines jsonb;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.acct_cash_accounts where id = p_cash and tenant_id = t and active;
  if not found then raise exception 'compte de trésorerie invalide'; end if;
  if p_kind not in ('encaissement', 'decaissement') or p_amount is null or p_amount <= 0 then raise exception 'opération invalide'; end if;
  v_lines := jsonb_build_array(
    jsonb_build_object('account', c.gl_account, case when p_kind = 'encaissement' then 'debit' else 'credit' end, p_amount, 'cash_account_id', c.id),
    jsonb_build_object('account', p_account, case when p_kind = 'encaissement' then 'credit' else 'debit' end, p_amount, 'pole', p_pole, 'project_id', p_project, 'party_id', p_party));
  return public.acct_post(t, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p_date, p_label, null, null, null, v_lines);
end $$;

create function public.acct_cash_transfer(p_from uuid, p_to uuid, p_amount numeric, p_date date, p_label text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); a public.acct_cash_accounts; b public.acct_cash_accounts;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into a from public.acct_cash_accounts where id = p_from and tenant_id = t and active;
  select * into b from public.acct_cash_accounts where id = p_to and tenant_id = t and active;
  if a.id is null or b.id is null or a.id = b.id or p_amount is null or p_amount <= 0 then raise exception 'transfert invalide'; end if;
  return public.acct_post(t, 'OD', p_date, coalesce(nullif(p_label, ''), 'Virement interne ' || a.name || ' → ' || b.name), null, null, null, jsonb_build_array(
    jsonb_build_object('account', '585', 'debit', p_amount), jsonb_build_object('account', a.gl_account, 'credit', p_amount, 'cash_account_id', a.id),
    jsonb_build_object('account', b.gl_account, 'debit', p_amount, 'cash_account_id', b.id), jsonb_build_object('account', '585', 'credit', p_amount)));
end $$;

create function public.acct_reconcile(p_lines uuid[], p_date date) returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  perform set_config('acct.internal', '1', true);
  update public.acct_lines set reconciled_at = p_date where id = any(p_lines) and tenant_id = public.auth_tenant() and cash_account_id is not null
    and exists (select 1 from public.acct_cash_accounts c where c.id = cash_account_id and c.kind <> 'caisse');
  get diagnostics n = row_count;
  return n;
end $$;

-- Rapports (security invoker)
create function public.acct_balance(p_from date, p_to date) returns table (account text, label text, debit numeric, credit numeric)
language sql stable as $$
  select l.account, a.label, sum(l.debit), sum(l.credit) from public.acct_lines l
  join public.acct_entries e on e.id = l.entry_id join public.acct_accounts a on a.tenant_id = l.tenant_id and a.number = l.account
  where e.entry_date between p_from and p_to group by l.account, a.label order by l.account $$;

create function public.acct_pole_result(p_from date, p_to date) returns table (pole text, produits numeric, charges numeric, resultat numeric, interne_produits numeric, interne_charges numeric)
language sql stable as $$
  with ext as (
    select l.pole, sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end) p, sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end) c
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id where e.entry_date between p_from and p_to and l.pole is not null group by l.pole),
  inn as (select from_pole pole, amount ip, 0::numeric ic from public.acct_internal_transfers where transfer_date between p_from and p_to
          union all select to_pole, 0, amount from public.acct_internal_transfers where transfer_date between p_from and p_to),
  innagg as (select pole, sum(ip) ip, sum(ic) ic from inn group by pole)
  select m.code, coalesce(ext.p, 0), coalesce(ext.c, 0), coalesce(ext.p, 0) - coalesce(ext.c, 0), coalesce(innagg.ip, 0), coalesce(innagg.ic, 0)
  from public.modules m left join ext on ext.pole = m.code left join innagg on innagg.pole = m.code order by m.sort $$;

create function public.acct_forecast(p_weeks int default 8) returns table (week_start date, inflow numeric, outflow numeric)
language sql stable as $$
  with w as (select (date_trunc('week', current_date)::date + 7 * g) as ws from generate_series(0, greatest(p_weeks, 1) - 1) g),
  inflow as (select greatest(coalesce(due_date, invoice_date), date_trunc('week', current_date)::date) d, total_ttc - paid amt from public.acct_invoices where doc_type = 'facture' and status in ('emise','payee_partielle')),
  outflow as (select greatest(coalesce(due_date, bill_date), date_trunc('week', current_date)::date) d, total_ttc - paid amt from public.acct_bills where status in ('comptabilisee','payee_partielle'))
  select w.ws, coalesce((select sum(amt) from inflow where d >= w.ws and d < w.ws + 7), 0), coalesce((select sum(amt) from outflow where d >= w.ws and d < w.ws + 7), 0) from w order by w.ws $$;

create view public.acct_cash_balance with (security_invoker = true) as
select c.*, coalesce(sum(l.debit - l.credit), 0) as balance from public.acct_cash_accounts c left join public.acct_lines l on l.cash_account_id = c.id group by c.id;
create view public.acct_invoice_summary with (security_invoker = true) as
select i.*, coalesce(i.total_ttc, (select round(sum(round(l.qty * l.unit_price) * (1 + l.vat_rate / 100))) from public.acct_invoice_lines l where l.invoice_id = i.id)) as ttc_preview
from public.acct_invoices i;

-- Mise à jour 0004 : vente interne => transfert analytique (hors grand livre)
create or replace function public.mat_do_deliver(p_sale uuid, p_reserved boolean) returns void language plpgsql security definer set search_path = '' as $$
declare s public.mat_sales; l record; v_cost numeric; v_bl text; n int; v_total numeric;
begin
  select * into s from public.mat_sales where id = p_sale for update;
  perform set_config('mat.internal', '1', true);
  if p_reserved then perform public.mat_reserve(p_sale, -1); end if;
  for l in select * from public.mat_sale_lines where sale_id = p_sale loop
    v_cost := public.mat_post_movement(s.tenant_id, l.product_id, case when s.channel = 'chantier_interne' then 'sortie_chantier' else 'sortie_vente' end,
      -l.qty, 0, 'mat_sales', p_sale, s.project_id, 'Vente ' || s.number);
    update public.mat_sale_lines set unit_cost = v_cost where id = l.id;
  end loop;
  perform pg_advisory_xact_lock(hashtext(s.tenant_id::text || 'bl'));
  select coalesce(max(substring(delivery_number from '(\d+)$')::int), 0) + 1 into n from public.mat_sales where tenant_id = s.tenant_id;
  v_bl := 'BL-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  update public.mat_sales set status = 'livre', delivered_at = now(), delivery_number = v_bl where id = p_sale;
  if s.channel = 'chantier_interne' then
    select round(coalesce(sum(qty * unit_price), 0) - s.discount) into v_total from public.mat_sale_lines where sale_id = p_sale;
    if v_total > 0 then
      insert into public.btp_expenses (tenant_id, project_id, category, label, supplier, amount, paid, created_by, source_sale_id)
      values (s.tenant_id, s.project_id, 'materiaux', 'Matériaux ' || s.number || ' (interne)', 'Pôle matériaux', v_total, false, auth.uid(), p_sale);
      insert into public.acct_internal_transfers (tenant_id, from_pole, to_pole, project_id, amount, source_type, source_id, label)
      values (s.tenant_id, 'materiaux', 'btp', s.project_id, v_total, 'mat_sales', p_sale, 'Vente interne ' || s.number);
    end if;
  end if;
end $$;


-- ===== Plan comptable SYSCOHADA révisé — socle initial, À VALIDER par l'expert-comptable =====
create function public.seed_compta(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
declare v_y int := extract(year from current_date);
begin
  insert into public.acct_accounts (tenant_id, number, label, postable)
  select p_tenant, n, l, true from (values
    ('101','Capital social'),('111','Réserve légale'),('118','Autres réserves'),('121','Report à nouveau créditeur'),('129','Report à nouveau débiteur'),
    ('131','Résultat net de l''exercice : bénéfice'),('139','Résultat net de l''exercice : perte'),('162','Emprunts auprès des établissements de crédit'),
    ('22','Terrains'),('23','Bâtiments, installations techniques et agencements'),('241','Matériel et outillage industriel et commercial'),
    ('244','Matériel et mobilier'),('245','Matériel de transport'),('28','Amortissements des immobilisations'),
    ('311','Marchandises'),
    ('401','Fournisseurs, dettes en compte'),('408','Fournisseurs, factures non parvenues'),('409','Fournisseurs débiteurs : avances et acomptes versés'),
    ('411','Clients'),('416','Clients douteux ou litigieux'),('419','Clients créditeurs : avances et acomptes reçus'),
    ('421','Personnel, avances et acomptes'),('422','Personnel, rémunérations dues'),('431','Sécurité sociale'),
    ('441','État, impôt sur les bénéfices'),('443','État, TVA facturée'),('444','État, TVA due ou crédit de TVA'),('4451','État, TVA récupérable sur immobilisations'),
    ('4452','État, TVA récupérable sur achats'),('447','État, impôts retenus à la source'),
    ('521','Banques locales'),('54','Instruments de monnaie électronique'),('571','Caisse'),('585','Virements de fonds'),
    ('601','Achats de marchandises'),('6031','Variations des stocks de marchandises'),('604','Achats stockés de matières et fournitures consommables'),('605','Autres achats'),
    ('611','Transports sur achats'),('612','Transports sur ventes'),('614','Transports du personnel'),
    ('621','Sous-traitance générale'),('622','Locations et charges locatives'),('624','Entretien, réparations et maintenance'),('625','Primes d''assurance'),
    ('627','Publicité, publications, relations publiques'),('628','Frais de télécommunications'),('631','Frais bancaires'),('641','Impôts et taxes directs'),
    ('661','Rémunérations directes versées au personnel national'),('664','Charges sociales'),('671','Intérêts des emprunts'),('681','Dotations aux amortissements d''exploitation'),
    ('701','Ventes de marchandises'),('702','Ventes de produits finis'),('705','Travaux facturés'),('706','Services vendus'),('707','Produits accessoires'),
    ('758','Produits divers'),('771','Intérêts de prêts et créances'),('891','Impôts sur les bénéfices')) v(n, l)
  on conflict do nothing;
  insert into public.acct_journals (tenant_id, code, label) values (p_tenant,'VE','Journal des ventes'),(p_tenant,'AC','Journal des achats'),(p_tenant,'CA','Journal de caisse'),
    (p_tenant,'BQ','Journal de banque'),(p_tenant,'OD','Opérations diverses'),(p_tenant,'AN','À-nouveaux') on conflict do nothing;
  insert into public.tenant_settings (tenant_id) values (p_tenant) on conflict do nothing;
  insert into public.acct_years (tenant_id, label, start_date, end_date) values (p_tenant, v_y::text, make_date(v_y, 1, 1), make_date(v_y, 12, 31)) on conflict do nothing;
  insert into public.acct_cash_accounts (tenant_id, name, kind, gl_account) values (p_tenant, 'Caisse principale', 'caisse', '571'), (p_tenant, 'Banque principale', 'banque', '521') on conflict do nothing;
end $$;

-- Audit
create trigger audit_acct_invoices after insert or update or delete on public.acct_invoices for each row execute function public.audit_row('compta');
create trigger audit_acct_bills    after insert or update or delete on public.acct_bills    for each row execute function public.audit_row('compta');
create trigger audit_acct_payments after insert or update or delete on public.acct_payments for each row execute function public.audit_row('compta');
create trigger audit_acct_accounts after insert or update or delete on public.acct_accounts for each row execute function public.audit_row('compta');
create trigger audit_acct_cash     after insert or update or delete on public.acct_cash_accounts for each row execute function public.audit_row('compta');

-- RLS
do $$
declare t text;
begin
  foreach t in array array['tenant_settings','acct_accounts','acct_journals','acct_years','acct_counters','acct_cash_accounts','acct_entries','acct_lines','acct_invoices','acct_invoice_lines',
    'acct_einvoice_outbox','acct_bills','acct_bill_lines','acct_payments','acct_internal_transfers'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    if t <> 'acct_counters' then
      execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and %s)', t||'_s', t,
        case when t = 'tenant_settings' then 'public.has_any_module()' when t = 'acct_einvoice_outbox' then 'public.acct_can(''write'')' else 'public.acct_can(''read'')' end);
    end if;
    if t in ('acct_accounts','acct_cash_accounts','acct_invoices','acct_invoice_lines','acct_bills','acct_bill_lines') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.acct_can(''write''))', t||'_i', t);
      execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.acct_can(''write'')) with check (tenant_id = public.auth_tenant() and public.acct_can(''write''))', t||'_u', t);
    end if;
    if t in ('acct_invoice_lines','acct_bill_lines','acct_invoices','acct_bills') then
      execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.acct_can(''write''))', t||'_d', t);
    end if;
  end loop;
end $$;
create policy tenant_settings_u on public.tenant_settings for update to authenticated using (tenant_id = public.auth_tenant() and public.acct_can('write')) with check (tenant_id = public.auth_tenant() and public.acct_can('write'));

-- Compta : écritures et statuts gérés par le serveur uniquement
revoke insert, update, delete on public.acct_journals, public.acct_years, public.acct_counters, public.acct_entries, public.acct_lines, public.acct_payments,
  public.acct_internal_transfers, public.acct_einvoice_outbox from authenticated;
revoke insert, update, delete on public.acct_accounts, public.acct_cash_accounts from authenticated;
revoke update on public.tenant_settings from authenticated;
revoke insert, update on public.acct_invoices, public.acct_bills from authenticated;
grant insert (number, label, postable, active), update (label, postable, active) on public.acct_accounts to authenticated;
grant insert (name, kind, gl_account, active), update (name, active) on public.acct_cash_accounts to authenticated;
grant update (legal_name, tax_id, rccm, tax_regime, address, phone, email, vat_rate, invoice_footer, einvoice_enabled, einvoice_provider) on public.tenant_settings to authenticated;
grant insert (party_id, pole, project_id, invoice_date, due_date, notes), update (party_id, pole, project_id, invoice_date, due_date, notes) on public.acct_invoices to authenticated;
grant insert (supplier_id, supplier_ref, pole, project_id, bill_date, due_date, notes), update (supplier_id, supplier_ref, pole, project_id, bill_date, due_date, notes) on public.acct_bills to authenticated;
grant insert, update, delete on public.acct_invoice_lines, public.acct_bill_lines to authenticated;
grant delete on public.acct_invoices, public.acct_bills to authenticated;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
grant select on public.acct_cash_balance, public.acct_invoice_summary to authenticated;
revoke all on public.acct_cash_balance, public.acct_invoice_summary from anon;

revoke execute on all functions in schema public from public, anon;
grant execute on function public.acct_can(text), public.acct_manual_entry(text,date,text,text,jsonb), public.acct_reverse(uuid,date,text), public.acct_open_year(text,date,date),
  public.acct_set_year_closed(uuid,boolean), public.acct_save_invoice(jsonb,jsonb), public.acct_save_bill(jsonb,jsonb), public.acct_issue_invoice(uuid), public.acct_credit_note(uuid),
  public.acct_invoice_from_sale(uuid), public.acct_post_bill(uuid), public.acct_record_payment(text,uuid,uuid,uuid,uuid,numeric,date,text,text),
  public.acct_cash_operation(text,uuid,numeric,date,text,text,text,uuid,uuid), public.acct_cash_transfer(uuid,uuid,numeric,date,text), public.acct_reconcile(uuid[],date),
  public.acct_balance(date,date), public.acct_pole_result(date,date), public.acct_forecast(int) to authenticated;
