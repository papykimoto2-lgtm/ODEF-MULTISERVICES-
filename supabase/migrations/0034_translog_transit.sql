-- J37 : transit & international. Dossier de transit par mission (import / export / transit), pièces exigées par type,
-- événements de frontière horodatés immuables, frais de douane/frontière. Aucune règle douanière codée en dur :
-- les types de pièces sont paramétrables (jeu de départ indicatif, à valider). Pas d'écriture comptable (débours : expert-comptable).
create table public.trp_transit_doc_types (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  code text not null check (code ~ '^[a-z0-9_]{2,30}$'), label text not null check (length(label) between 3 and 120),
  direction text not null default 'tous' check (direction in ('import','export','transit','tous')), required boolean not null default true, active boolean not null default true,
  unique (tenant_id, code), unique (id, tenant_id)
);
create table public.trp_transit_files (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid references public.parties(id), order_id uuid, trip_id uuid,
  direction text not null check (direction in ('import','export','transit')),
  origin_country text not null check (length(origin_country) between 2 and 60), destination_country text not null check (length(destination_country) between 2 and 60),
  border_post text check (length(border_post) <= 120), customs_office text check (length(customs_office) <= 120), regime text check (length(regime) <= 120),
  declaration_no text check (length(declaration_no) <= 60), manifest_no text check (length(manifest_no) <= 60),
  goods_desc text not null check (length(goods_desc) between 3 and 300), goods_value numeric(15,0) check (goods_value >= 0),
  status text not null default 'ouvert' check (status in ('ouvert','en_douane','dedouane','livre','clos','bloque','annule')), prev_status text,
  note text check (length(note) <= 500), created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, number),
  foreign key (order_id, tenant_id) references public.trp_orders(id, tenant_id), foreign key (trip_id, tenant_id) references public.trp_trips(id, tenant_id)
);
create unique index trp_transit_trip_uq on public.trp_transit_files (tenant_id, trip_id) where trip_id is not null and status <> 'annule';
create index on public.trp_transit_files (tenant_id, status, created_at desc);
create table public.trp_transit_docs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  file_id uuid not null, type_id uuid not null, reference text check (length(reference) <= 80), issued_on date, expires_on date,
  status text not null default 'attendu' check (status in ('attendu','recu','valide','rejete')), updated_by uuid default auth.uid(), updated_at timestamptz not null default now(),
  foreign key (file_id, tenant_id) references public.trp_transit_files(id, tenant_id), foreign key (type_id, tenant_id) references public.trp_transit_doc_types(id, tenant_id),
  unique (file_id, type_id), check (expires_on is null or issued_on is null or expires_on >= issued_on)
);
create table public.trp_transit_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  file_id uuid not null, kind text not null check (kind in ('arrivee_frontiere','depot_declaration','bon_a_enlever','sortie_frontiere','livraison','blocage','deblocage','cloture','annulation')),
  status_after text not null, at timestamptz not null default now(), note text check (length(note) <= 500), actor uuid default auth.uid(),
  foreign key (file_id, tenant_id) references public.trp_transit_files(id, tenant_id)
);
create index on public.trp_transit_events (file_id, at);
create table public.trp_transit_fees (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  file_id uuid not null, kind text not null check (kind in ('droits_douane','taxes','frais_transit','frais_frontiere','amende','surestaries','autre')),
  amount numeric(15,0) not null check (amount > 0), payer text not null default 'societe' check (payer in ('client','societe')), reinvoice boolean not null default false,
  note text check (length(note) <= 300), paid_on date, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  foreign key (file_id, tenant_id) references public.trp_transit_files(id, tenant_id)
);
create index on public.trp_transit_fees (file_id);

create function public.trp_transit_immutable() returns trigger language plpgsql as $$ begin raise exception 'événement de transit immuable'; end $$;
create trigger trp_transit_events_imm before update or delete on public.trp_transit_events for each row execute function public.trp_transit_immutable();
create function public.trp_transit_fee_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then raise exception 'frais non supprimable'; end if;
  if (new.file_id, new.kind, new.amount, new.payer, new.reinvoice, new.note) is distinct from (old.file_id, old.kind, old.amount, old.payer, old.reinvoice, old.note) or (old.paid_on is not null and new.paid_on is distinct from old.paid_on) then
    raise exception 'frais : seul le paiement est enregistrable, une fois'; end if;
  return new;
end $$;
create trigger trp_transit_fee_guard before update or delete on public.trp_transit_fees for each row execute function public.trp_transit_fee_guard();

-- Paramétrage des pièces (admin/owner) ; jeu de départ indicatif sur demande explicite
create function public.trp_transit_doctype_save(p_code text, p_label text, p_direction text, p_required boolean, p_active boolean default true) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.trp_chk(3);
  insert into public.trp_transit_doc_types (code, label, direction, required, active) values (p_code, p_label, p_direction, p_required, coalesce(p_active, true))
  on conflict (tenant_id, code) do update set label = excluded.label, direction = excluded.direction, required = excluded.required, active = excluded.active returning id into v_id;
  return v_id;
end $$;
create function public.trp_transit_seed_doctypes() returns int language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  perform public.trp_chk(3);
  insert into public.trp_transit_doc_types (code, label, direction, required) values
    ('facture_commerciale','Facture commerciale','tous',true), ('liste_colisage','Liste de colisage','tous',true), ('lettre_voiture','Lettre de voiture','tous',true),
    ('declaration_douane','Déclaration en douane','tous',true), ('certificat_origine','Certificat d''origine','import',false), ('assurance_marchandise','Assurance marchandise','tous',false)
  on conflict (tenant_id, code) do nothing;
  get diagnostics n = row_count; return n;
end $$;

-- Ouverture d'un dossier ; pièces exigées créées à l'ouverture
create function public.trp_transit_open(p_direction text, p_origin text, p_dest text, p_goods text, p_customer uuid default null, p_order uuid default null, p_trip uuid default null,
  p_border text default null, p_office text default null, p_regime text default null, p_value numeric default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid; yy text := to_char(now(), 'YY');
begin
  perform public.trp_chk(2);
  if p_customer is not null and not exists (select 1 from public.parties where id = p_customer and tenant_id = t) then raise exception 'client introuvable'; end if;
  if p_order is not null and not exists (select 1 from public.trp_orders where id = p_order and tenant_id = t) then raise exception 'commande introuvable'; end if;
  if p_trip is not null and not exists (select 1 from public.trp_trips where id = p_trip and tenant_id = t and status <> 'annule') then raise exception 'voyage introuvable'; end if;
  insert into public.trp_transit_files (number, customer_id, order_id, trip_id, direction, origin_country, destination_country, border_post, customs_office, regime, goods_desc, goods_value)
  values ('TRN-' || yy || '-' || lpad(public.acct_next(t, 'TRN-' || yy)::text, 4, '0'), p_customer, p_order, p_trip, p_direction, p_origin, p_dest, nullif(trim(p_border), ''), nullif(trim(p_office), ''), nullif(trim(p_regime), ''), p_goods, p_value)
  returning id into v_id;
  insert into public.trp_transit_docs (file_id, type_id) select v_id, id from public.trp_transit_doc_types where tenant_id = t and active and required and direction in ('tous', p_direction);
  return v_id;
end $$;

-- Pièces : réception, validation (jamais valide si périmée), rejet
create function public.trp_transit_doc_set(p_file uuid, p_type uuid, p_reference text, p_issued date, p_expires date, p_status text) returns void language plpgsql security definer set search_path = '' as $$
declare f public.trp_transit_files;
begin
  perform public.trp_chk(2);
  select * into f from public.trp_transit_files where id = p_file and tenant_id = public.auth_tenant() for update;
  if not found or f.status in ('clos', 'annule') then raise exception 'dossier introuvable ou clos'; end if;
  if not exists (select 1 from public.trp_transit_doc_types where id = p_type and tenant_id = f.tenant_id) then raise exception 'type de pièce inconnu'; end if;
  if p_status not in ('attendu', 'recu', 'valide', 'rejete') then raise exception 'statut invalide'; end if;
  if p_status = 'valide' and (length(trim(coalesce(p_reference, ''))) < 2 or (p_expires is not null and p_expires < current_date)) then raise exception 'validation : référence requise et pièce non périmée'; end if;
  insert into public.trp_transit_docs (file_id, type_id, reference, issued_on, expires_on, status) values (p_file, p_type, nullif(trim(p_reference), ''), p_issued, p_expires, p_status)
  on conflict (file_id, type_id) do update set reference = excluded.reference, issued_on = excluded.issued_on, expires_on = excluded.expires_on, status = excluded.status, updated_by = auth.uid(), updated_at = now();
end $$;
create function public.trp_transit_set_refs(p_file uuid, p_declaration text, p_manifest text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  update public.trp_transit_files set declaration_no = nullif(trim(p_declaration), ''), manifest_no = nullif(trim(p_manifest), '') where id = p_file and tenant_id = public.auth_tenant() and status in ('ouvert', 'en_douane', 'bloque');
  if not found then raise exception 'dossier introuvable ou clos'; end if;
end $$;

-- Frais
create function public.trp_transit_fee_add(p_file uuid, p_kind text, p_amount numeric, p_payer text default 'societe', p_reinvoice boolean default false, p_note text default null) returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.trp_chk(2);
  perform 1 from public.trp_transit_files where id = p_file and tenant_id = public.auth_tenant() and status not in ('clos', 'annule') for update;
  if not found then raise exception 'dossier introuvable ou clos'; end if;
  insert into public.trp_transit_fees (file_id, kind, amount, payer, reinvoice, note) values (p_file, p_kind, round(p_amount), p_payer, coalesce(p_reinvoice, false), nullif(trim(p_note), '')) returning id into v_id;
  return v_id;
end $$;
create function public.trp_transit_fee_pay(p_fee uuid, p_on date default null) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  if coalesce(p_on, current_date) > current_date then raise exception 'date future refusée'; end if;
  update public.trp_transit_fees set paid_on = coalesce(p_on, current_date) where id = p_fee and tenant_id = public.auth_tenant() and paid_on is null;
  if not found then raise exception 'frais introuvable ou déjà payé'; end if;
end $$;

-- Machine à états : chaque passage vérifie ses conditions et journalise l'événement
create function public.trp_transit_advance(p_file uuid, p_kind text, p_note text default null) returns text language plpgsql security definer set search_path = '' as $$
declare f public.trp_transit_files; v_new text; v_missing int;
begin
  perform public.trp_chk(2);
  select * into f from public.trp_transit_files where id = p_file and tenant_id = public.auth_tenant() for update;
  if not found then raise exception 'dossier introuvable'; end if;
  if p_kind in ('blocage', 'annulation') and length(trim(coalesce(p_note, ''))) < 5 then raise exception 'motif obligatoire'; end if;
  if p_kind = 'arrivee_frontiere' then
    if f.status <> 'ouvert' then raise exception 'arrivée frontière : dossier ouvert requis'; end if; v_new := 'ouvert';
  elsif p_kind = 'depot_declaration' then
    if f.status <> 'ouvert' then raise exception 'dépôt : dossier ouvert requis'; end if;
    if f.declaration_no is null then raise exception 'numéro de déclaration requis'; end if;
    select count(*) into v_missing from public.trp_transit_docs d join public.trp_transit_doc_types y on y.id = d.type_id where d.file_id = p_file and y.required and (d.status <> 'valide' or (d.expires_on is not null and d.expires_on < current_date));
    if v_missing > 0 then raise exception '% pièce(s) exigée(s) non validée(s) ou périmée(s)', v_missing; end if;
    v_new := 'en_douane';
  elsif p_kind = 'bon_a_enlever' then
    if f.status <> 'en_douane' then raise exception 'bon à enlever : dossier en douane requis'; end if;
    if exists (select 1 from public.trp_transit_fees where file_id = p_file and kind in ('droits_douane', 'taxes') and paid_on is null) then raise exception 'droits et taxes impayés'; end if;
    v_new := 'dedouane';
  elsif p_kind = 'sortie_frontiere' then
    if f.status <> 'dedouane' then raise exception 'sortie : dossier dédouané requis'; end if; v_new := 'dedouane';
  elsif p_kind = 'livraison' then
    if f.status <> 'dedouane' or not exists (select 1 from public.trp_transit_events where file_id = p_file and kind = 'sortie_frontiere') then raise exception 'livraison : sortie de frontière requise'; end if; v_new := 'livre';
  elsif p_kind = 'blocage' then
    if f.status not in ('ouvert', 'en_douane', 'dedouane') then raise exception 'blocage impossible à ce stade'; end if; v_new := 'bloque';
  elsif p_kind = 'deblocage' then
    if f.status <> 'bloque' then raise exception 'dossier non bloqué'; end if; v_new := f.prev_status;
  elsif p_kind = 'cloture' then
    if f.status <> 'livre' then raise exception 'clôture : dossier livré requis'; end if;
    if exists (select 1 from public.trp_transit_fees where file_id = p_file and paid_on is null) then raise exception 'frais impayés : clôture impossible'; end if;
    v_new := 'clos';
  elsif p_kind = 'annulation' then
    if f.status not in ('ouvert', 'bloque') then raise exception 'annulation impossible à ce stade'; end if; v_new := 'annule';
  else raise exception 'événement invalide'; end if;
  update public.trp_transit_files set status = v_new, prev_status = case when p_kind = 'blocage' then f.status else null end where id = p_file;
  insert into public.trp_transit_events (file_id, kind, status_after, note) values (p_file, p_kind, v_new, left(trim(coalesce(p_note, '')), 500));
  return v_new;
end $$;

-- Un voyage ne peut être livré tant que son dossier de transit ne l'est pas
create function public.trp_trip_transit_guard() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'livre' and old.status <> 'livre' and exists (select 1 from public.trp_transit_files where trip_id = new.id and status not in ('livre', 'clos', 'annule')) then
    raise exception 'dossier de transit non livré : voyage non terminable'; end if;
  return new;
end $$;
create trigger trp_trips_transit before update of status on public.trp_trips for each row execute function public.trp_trip_transit_guard();

create view public.trp_transit_summary with (security_invoker = true) as
select f.*, p.name as customer_name,
  (select count(*) from public.trp_transit_docs d join public.trp_transit_doc_types y on y.id = d.type_id where d.file_id = f.id and y.required) as docs_required,
  (select count(*) from public.trp_transit_docs d join public.trp_transit_doc_types y on y.id = d.type_id where d.file_id = f.id and y.required and d.status = 'valide' and (d.expires_on is null or d.expires_on >= current_date)) as docs_valid,
  (select coalesce(sum(amount), 0) from public.trp_transit_fees x where x.file_id = f.id) as fees_total,
  (select coalesce(sum(amount), 0) from public.trp_transit_fees x where x.file_id = f.id and x.paid_on is null) as fees_unpaid,
  (select coalesce(sum(amount), 0) from public.trp_transit_fees x where x.file_id = f.id and x.reinvoice) as fees_reinvoice,
  (select round(extract(epoch from (coalesce(max(e.at) filter (where e.kind = 'sortie_frontiere'), now()) - min(e.at))) / 3600, 1) from public.trp_transit_events e where e.file_id = f.id and e.kind = 'arrivee_frontiere') as border_hours
from public.trp_transit_files f left join public.parties p on p.id = f.customer_id;

do $$ declare x text; begin
  foreach x in array array['trp_transit_doc_types','trp_transit_files','trp_transit_docs','trp_transit_events','trp_transit_fees'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, 'transport');
    execute format('alter table public.%I enable row level security', x);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L, %L) and public.auth_rank() >= 2 and public.scope_all())', x || '_s', x, 'transport', 'read');
    execute format('revoke all on public.%I from public, anon, authenticated', x);
    execute format('grant select on public.%I to authenticated', x);
  end loop; end $$;
revoke all on public.trp_transit_summary from public, anon, authenticated;
grant select on public.trp_transit_summary to authenticated;
revoke execute on function public.trp_transit_immutable(), public.trp_transit_fee_guard(), public.trp_trip_transit_guard(), public.trp_transit_doctype_save(text,text,text,boolean,boolean), public.trp_transit_seed_doctypes(),
  public.trp_transit_open(text,text,text,text,uuid,uuid,uuid,text,text,text,numeric), public.trp_transit_doc_set(uuid,uuid,text,date,date,text), public.trp_transit_set_refs(uuid,text,text),
  public.trp_transit_fee_add(uuid,text,numeric,text,boolean,text), public.trp_transit_fee_pay(uuid,date), public.trp_transit_advance(uuid,text,text) from public, anon;
grant execute on function public.trp_transit_doctype_save(text,text,text,boolean,boolean), public.trp_transit_seed_doctypes(), public.trp_transit_open(text,text,text,text,uuid,uuid,uuid,text,text,text,numeric),
  public.trp_transit_doc_set(uuid,uuid,text,date,date,text), public.trp_transit_set_refs(uuid,text,text), public.trp_transit_fee_add(uuid,text,numeric,text,boolean,text), public.trp_transit_fee_pay(uuid,date),
  public.trp_transit_advance(uuid,text,text) to authenticated;
