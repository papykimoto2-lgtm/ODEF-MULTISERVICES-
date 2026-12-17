-- J36 : tarification contractuelle. Contrats clients versionnés, grilles par axe, minimum de perception, indexation carburant.
-- Aucun tarif ni indice préchargé : tout est saisi par l'exploitant, validé (admin/owner) avant usage.
create table public.trp_fuel_prices (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  effective_date date not null, price numeric(8,2) not null check (price > 0), source text not null check (length(source) between 3 and 200),
  created_by uuid default auth.uid(), created_at timestamptz not null default now(), unique (tenant_id, effective_date)
);
create table public.trp_contracts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text, customer_id uuid not null references public.parties(id), label text not null check (length(label) between 3 and 160),
  valid_from date not null, valid_to date not null, check (valid_to >= valid_from),
  fuel_base numeric(8,2) check (fuel_base > 0), fuel_share numeric(4,3) not null default 0 check (fuel_share between 0 and 1), check (fuel_share = 0 or fuel_base is not null),
  status text not null default 'brouillon' check (status in ('brouillon','actif','clos')), closure_note text check (length(closure_note) <= 500),
  activated_by uuid, activated_at timestamptz, created_by uuid default auth.uid(), created_at timestamptz not null default now(),
  unique (id, tenant_id), unique (tenant_id, number)
);
create index on public.trp_contracts (tenant_id, customer_id, status);
create table public.trp_rate_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  contract_id uuid not null, origin text check (length(origin) between 2 and 120), destination text check (length(destination) between 2 and 120),
  basis text not null check (basis in ('voyage','tonne','km','tonne_km')), unit_price numeric(15,2) not null check (unit_price > 0),
  min_charge numeric(15,0) not null default 0 check (min_charge >= 0), vehicle_kind text check (length(vehicle_kind) <= 40),
  foreign key (contract_id, tenant_id) references public.trp_contracts(id, tenant_id) on delete cascade
);
create index on public.trp_rate_lines (contract_id);
alter table public.trp_orders add column contract_id uuid, add column rate_line_id uuid, add column price_breakdown jsonb;
grant select (contract_id, rate_line_id, price_breakdown) on public.trp_orders to authenticated;

create function public.trp_tarif_immutable() returns trigger language plpgsql as $$ begin raise exception 'indice carburant immuable'; end $$;
create trigger trp_fuel_prices_imm before update or delete on public.trp_fuel_prices for each row execute function public.trp_tarif_immutable();
create function public.trp_rate_lock() returns trigger language plpgsql as $$
declare st text;
begin
  select status into st from public.trp_contracts where id = coalesce(new.contract_id, old.contract_id);
  if st is not null and st <> 'brouillon' then raise exception 'contrat % : grille verrouillée', st; end if;
  return coalesce(new, old);
end $$;
create trigger trp_rate_lock before insert or update or delete on public.trp_rate_lines for each row execute function public.trp_rate_lock();
create function public.trp_contract_lock() returns trigger language plpgsql as $$
begin
  if tg_op = 'DELETE' then
    if old.status <> 'brouillon' then raise exception 'contrat non supprimable'; end if; return old;
  end if;
  if old.status = 'clos' then raise exception 'contrat clos'; end if;
  if old.status = 'actif' and (new.customer_id, new.valid_from, new.valid_to, new.fuel_base, new.fuel_share, new.label) is distinct from (old.customer_id, old.valid_from, old.valid_to, old.fuel_base, old.fuel_share, old.label) then
    raise exception 'contrat actif : conditions verrouillées (clore et recréer)'; end if;
  return new;
end $$;
create trigger trp_contract_lock before update or delete on public.trp_contracts for each row execute function public.trp_contract_lock();

-- Indice carburant (historique daté, jamais modifié)
create function public.trp_fuel_price_set(p_date date, p_price numeric, p_source text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(3);
  if p_date > current_date then raise exception 'date future refusée'; end if;
  insert into public.trp_fuel_prices (effective_date, price, source) values (p_date, p_price, p_source);
end $$;

-- Brouillons
create function public.trp_contract_save(p_id uuid, p_customer uuid, p_label text, p_from date, p_to date, p_fuel_base numeric default null, p_fuel_share numeric default 0) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := p_id;
begin
  perform public.trp_chk(2);
  if not exists (select 1 from public.parties where id = p_customer and tenant_id = t) then raise exception 'client introuvable'; end if;
  if v_id is null then
    insert into public.trp_contracts (customer_id, label, valid_from, valid_to, fuel_base, fuel_share) values (p_customer, p_label, p_from, p_to, p_fuel_base, coalesce(p_fuel_share, 0)) returning id into v_id;
  else
    update public.trp_contracts set customer_id = p_customer, label = p_label, valid_from = p_from, valid_to = p_to, fuel_base = p_fuel_base, fuel_share = coalesce(p_fuel_share, 0)
     where id = v_id and tenant_id = t and status = 'brouillon';
    if not found then raise exception 'contrat introuvable ou non modifiable'; end if;
  end if;
  return v_id;
end $$;
create function public.trp_rate_save(p_contract uuid, p_origin text, p_destination text, p_basis text, p_price numeric, p_min numeric default 0, p_kind text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  perform public.trp_chk(2);
  perform 1 from public.trp_contracts where id = p_contract and tenant_id = public.auth_tenant() and status = 'brouillon' for update;
  if not found then raise exception 'contrat introuvable ou non modifiable'; end if;
  insert into public.trp_rate_lines (contract_id, origin, destination, basis, unit_price, min_charge, vehicle_kind)
  values (p_contract, nullif(trim(p_origin), ''), nullif(trim(p_destination), ''), p_basis, p_price, coalesce(p_min, 0), nullif(trim(p_kind), '')) returning id into v_id;
  return v_id;
end $$;
create function public.trp_rate_delete(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(2);
  delete from public.trp_rate_lines where id = p_id and tenant_id = public.auth_tenant();
  if not found then raise exception 'ligne introuvable'; end if;
end $$;

-- Validation : admin/owner, pas de chevauchement pour un même client
create function public.trp_contract_activate(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.trp_contracts; v_num text; yy text := to_char(now(), 'YY');
begin
  perform public.trp_chk(3);
  select * into c from public.trp_contracts where id = p_id and tenant_id = t for update;
  if not found or c.status <> 'brouillon' then raise exception 'contrat non activable'; end if;
  perform pg_advisory_xact_lock(hashtextextended(t::text || c.customer_id::text, 0));
  if not exists (select 1 from public.trp_rate_lines where contract_id = p_id) then raise exception 'grille vide'; end if;
  if c.fuel_share > 0 and not exists (select 1 from public.trp_fuel_prices where tenant_id = t) then raise exception 'indice carburant requis (indexation)'; end if;
  if exists (select 1 from public.trp_contracts where tenant_id = t and customer_id = c.customer_id and status = 'actif' and id <> p_id and daterange(valid_from, valid_to, '[]') && daterange(c.valid_from, c.valid_to, '[]')) then
    raise exception 'chevauchement avec un contrat actif du même client'; end if;
  v_num := 'CTT-' || yy || '-' || lpad(public.acct_next(t, 'CTT-' || yy)::text, 4, '0');
  update public.trp_contracts set status = 'actif', number = v_num, activated_by = auth.uid(), activated_at = now() where id = p_id;
  return v_num;
end $$;
create function public.trp_contract_close(p_id uuid, p_note text) returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.trp_chk(3);
  if length(trim(coalesce(p_note, ''))) < 5 then raise exception 'motif obligatoire'; end if;
  update public.trp_contracts set status = 'clos', closure_note = left(trim(p_note), 500) where id = p_id and tenant_id = public.auth_tenant() and status = 'actif';
  if not found then raise exception 'contrat actif introuvable'; end if;
end $$;

-- Calcul (lecture seule) : meilleure ligne = origine/destination exactes puis jokers, type de véhicule en départage
create function public.trp_contract_quote(p_customer uuid, p_origin text, p_destination text, p_tonnes numeric default null, p_km numeric default null,
  p_on date default null, p_vehicle_kind text default null) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); d date := coalesce(p_on, current_date); c public.trp_contracts; l public.trp_rate_lines; v_base numeric; v_min boolean := false; v_fp numeric := 0; v_cur numeric; v_sur numeric := 0;
begin
  if t is null or not public.has_module('transport', 'read') or public.auth_rank() < 2 then raise exception 'droit insuffisant'; end if;
  select * into c from public.trp_contracts where tenant_id = t and customer_id = p_customer and status = 'actif' and d between valid_from and valid_to;
  if not found then raise exception 'aucun contrat actif pour ce client à cette date'; end if;
  select * into l from public.trp_rate_lines r where r.contract_id = c.id
    and (r.origin is null or lower(r.origin) = lower(trim(p_origin))) and (r.destination is null or lower(r.destination) = lower(trim(p_destination)))
    and (r.vehicle_kind is null or r.vehicle_kind = p_vehicle_kind)
  order by (r.origin is not null)::int + (r.destination is not null)::int desc, (r.vehicle_kind is not null) desc, r.id limit 1;
  if not found then raise exception 'aucune ligne tarifaire pour ce trajet'; end if;
  if l.basis in ('tonne', 'tonne_km') and coalesce(p_tonnes, 0) <= 0 then raise exception 'tonnage requis'; end if;
  if l.basis in ('km', 'tonne_km') and coalesce(p_km, 0) <= 0 then raise exception 'distance requise'; end if;
  v_base := l.unit_price * case l.basis when 'voyage' then 1 when 'tonne' then p_tonnes when 'km' then p_km else p_tonnes * p_km end;
  if v_base < l.min_charge then v_base := l.min_charge; v_min := true; end if;
  if c.fuel_share > 0 then
    select price into v_cur from public.trp_fuel_prices where tenant_id = t and effective_date <= d order by effective_date desc limit 1;
    if v_cur is null then raise exception 'indice carburant requis à cette date'; end if;
    v_fp := c.fuel_share * (v_cur - c.fuel_base) / c.fuel_base;
    v_sur := round(v_base * v_fp);
  end if;
  return jsonb_build_object('contract_id', c.id, 'contract', c.number, 'line_id', l.id, 'basis', l.basis, 'unit_price', l.unit_price, 'base', round(v_base), 'minimum_applied', v_min,
    'fuel_pct', round(v_fp * 100, 2), 'fuel_surcharge', v_sur, 'total', round(v_base) + v_sur);
end $$;

-- Chiffrage d'une commande depuis le contrat (statut devis ; la confirmation reste une décision humaine)
create function public.trp_order_price_from_contract(p_id uuid, p_km numeric default null) returns jsonb language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.trp_orders; v_from text; v_to text; v_t numeric; v_q jsonb;
begin
  perform public.trp_chk(2);
  select * into o from public.trp_orders where id = p_id and tenant_id = t for update;
  if not found then raise exception 'commande introuvable'; end if;
  if o.status not in ('demande', 'devis') then raise exception 'commande déjà confirmée'; end if;
  if o.customer_id is null then raise exception 'client requis'; end if;
  v_from := coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'chargement' order by seq limit 1), o.shipper);
  v_to := coalesce((select place from public.trp_order_stops where order_id = p_id and kind = 'livraison' order by seq desc limit 1), o.consignee);
  v_t := case when o.weight_kg > 0 then o.weight_kg / 1000 when o.unit = 't' then o.qty end;
  v_q := public.trp_contract_quote(o.customer_id, v_from, v_to, v_t, coalesce(p_km, o.distance_km), current_date, o.vehicle_kind);
  perform set_config('trp.internal', '1', true);
  update public.trp_orders set status = 'devis', price = (v_q->>'total')::numeric, distance_km = coalesce(p_km, distance_km), margin_pct = 0,
    contract_id = (v_q->>'contract_id')::uuid, rate_line_id = (v_q->>'line_id')::uuid, price_breakdown = v_q where id = p_id;
  return v_q;
end $$;

create view public.trp_contract_view with (security_invoker = true) as
select c.*, p.name as customer_name, (select count(*) from public.trp_rate_lines r where r.contract_id = c.id) as lines_count
from public.trp_contracts c join public.parties p on p.id = c.customer_id;

do $$ declare x text; begin
  foreach x in array array['trp_fuel_prices','trp_contracts','trp_rate_lines'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x, x, 'transport');
    execute format('alter table public.%I enable row level security', x);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(%L, %L) and public.auth_rank() >= 2 and public.scope_all())', x || '_s', x, 'transport', 'read');
    execute format('revoke all on public.%I from public, anon, authenticated', x);
    execute format('grant select on public.%I to authenticated', x);
  end loop; end $$;
revoke all on public.trp_contract_view from public, anon, authenticated;
grant select on public.trp_contract_view to authenticated;
revoke execute on function public.trp_tarif_immutable(), public.trp_rate_lock(), public.trp_contract_lock(), public.trp_fuel_price_set(date,numeric,text), public.trp_contract_save(uuid,uuid,text,date,date,numeric,numeric),
  public.trp_rate_save(uuid,text,text,text,numeric,numeric,text), public.trp_rate_delete(uuid), public.trp_contract_activate(uuid), public.trp_contract_close(uuid,text),
  public.trp_contract_quote(uuid,text,text,numeric,numeric,date,text), public.trp_order_price_from_contract(uuid,numeric) from public, anon;
grant execute on function public.trp_fuel_price_set(date,numeric,text), public.trp_contract_save(uuid,uuid,text,date,date,numeric,numeric), public.trp_rate_save(uuid,text,text,text,numeric,numeric,text),
  public.trp_rate_delete(uuid), public.trp_contract_activate(uuid), public.trp_contract_close(uuid,text), public.trp_contract_quote(uuid,text,text,numeric,numeric,date,text),
  public.trp_order_price_from_contract(uuid,numeric) to authenticated;
