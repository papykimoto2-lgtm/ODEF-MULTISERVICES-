-- J3 : Matériaux — catalogue, stock CMUP, achats, ventes, inventaire, approvisionnement chantiers
create table public.mat_categories (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  name text not null check (length(name) between 2 and 80),
  unique (tenant_id, name)
);

create table public.mat_products (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  ref text not null check (length(ref) between 1 and 40),
  name text not null check (length(name) between 2 and 160),
  category_id uuid references public.mat_categories(id),
  unit text not null default 'u' check (length(unit) between 1 and 12),
  sale_price numeric(15,0) not null default 0 check (sale_price >= 0),
  wholesale_price numeric(15,0) not null default 0 check (wholesale_price >= 0),
  avg_cost numeric(15,4) not null default 0 check (avg_cost >= 0),          -- CMUP (géré par le serveur)
  stock_qty numeric(14,3) not null default 0 check (stock_qty >= 0),
  reserved_qty numeric(14,3) not null default 0 check (reserved_qty >= 0),
  alert_threshold numeric(14,3) not null default 0 check (alert_threshold >= 0),
  supplier_id uuid references public.parties(id),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, ref), unique (id, tenant_id),
  check (reserved_qty <= stock_qty)
);

create table public.mat_movements (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  product_id uuid not null,
  kind text not null check (kind in ('entree_achat','sortie_vente','sortie_chantier','retour_client','retour_fournisseur','inventaire','ajustement')),
  qty numeric(14,3) not null check (qty <> 0),
  unit_cost numeric(15,4) not null default 0,
  stock_after numeric(14,3) not null,
  avg_cost_after numeric(15,4) not null,
  ref_type text, ref_id uuid, project_id uuid, note text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.mat_movements (product_id, created_at desc);

create table public.mat_orders (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text,
  supplier_id uuid not null references public.parties(id),
  status text not null default 'brouillon' check (status in ('brouillon','en_validation','commande','recu_partiel','recu','annule')),
  order_date date not null default current_date,
  notes text check (length(notes) <= 1000),
  approval_id uuid,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id)
);
create table public.mat_order_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  order_id uuid not null, product_id uuid not null,
  qty_ordered numeric(14,3) not null check (qty_ordered > 0),
  qty_received numeric(14,3) not null default 0 check (qty_received >= 0),
  unit_cost numeric(15,2) not null default 0 check (unit_cost >= 0),
  check (qty_received <= qty_ordered),
  foreign key (order_id, tenant_id) references public.mat_orders(id, tenant_id) on delete cascade,
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.mat_order_lines (order_id);

create table public.mat_sales (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  number text,
  customer_id uuid references public.parties(id),
  channel text not null default 'comptoir' check (channel in ('comptoir','livraison','chantier_interne')),
  tier text not null default 'detail' check (tier in ('detail','gros')),
  project_id uuid,
  status text not null default 'brouillon' check (status in ('brouillon','en_validation','confirme','livre','annule')),
  discount numeric(15,0) not null default 0 check (discount >= 0),
  delivery_address text check (length(delivery_address) <= 300),
  notes text check (length(notes) <= 1000),
  delivery_number text,
  approval_id uuid,
  delivered_at timestamptz,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, number), unique (id, tenant_id),
  foreign key (project_id, tenant_id) references public.btp_projects(id, tenant_id),
  check (channel <> 'chantier_interne' or project_id is not null)
);
create table public.mat_sale_lines (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant(),
  sale_id uuid not null, product_id uuid not null,
  qty numeric(14,3) not null check (qty > 0),
  unit_price numeric(15,2) not null default 0 check (unit_price >= 0),
  unit_cost numeric(15,4) not null default 0,
  foreign key (sale_id, tenant_id) references public.mat_sales(id, tenant_id) on delete cascade,
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);
create index on public.mat_sale_lines (sale_id);

create table public.mat_adjustments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  product_id uuid not null,
  counted_qty numeric(14,3) not null check (counted_qty >= 0),
  note text check (length(note) <= 300),
  status text not null default 'pending' check (status in ('pending','applied','rejected')),
  approval_id uuid,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (product_id, tenant_id) references public.mat_products(id, tenant_id)
);

alter table public.btp_expenses add column source_sale_id uuid;
create unique index on public.btp_expenses (source_sale_id) where source_sale_id is not null;

-- Numérotation
create function public.mat_number() returns trigger language plpgsql as $$
declare n int;
begin
  if new.number is null then
    perform pg_advisory_xact_lock(hashtext(new.tenant_id::text || tg_table_name));
    execute format('select coalesce(max(substring(number from ''(\d+)$'')::int), 0) + 1 from public.%I where tenant_id = $1', tg_table_name) into n using new.tenant_id;
    new.number := tg_argv[0] || '-' || to_char(now(), 'YY') || '-' || lpad(n::text, 3, '0');
  end if;
  return new;
end $$;
create trigger mat_orders_num before insert on public.mat_orders for each row execute function public.mat_number('BC');
create trigger mat_sales_num  before insert on public.mat_sales  for each row execute function public.mat_number('VT');

-- Garde : lignes et en-têtes modifiables seulement en brouillon (sauf fonctions internes)
create function public.mat_guard() returns trigger language plpgsql as $$
declare st text;
begin
  if current_setting('mat.internal', true) = '1' then return coalesce(new, old); end if;
  if tg_table_name = 'mat_order_lines' then select status into st from public.mat_orders where id = coalesce(new.order_id, old.order_id);
  elsif tg_table_name = 'mat_sale_lines' then select status into st from public.mat_sales where id = coalesce(new.sale_id, old.sale_id);
  else st := old.status; end if;
  if st is not null and st <> 'brouillon' then raise exception 'document verrouillé (statut %)', st; end if;
  return coalesce(new, old);
end $$;
create trigger g1 before insert or update or delete on public.mat_order_lines for each row execute function public.mat_guard();
create trigger g2 before insert or update or delete on public.mat_sale_lines  for each row execute function public.mat_guard();
create trigger g3 before update or delete on public.mat_orders for each row execute function public.mat_guard();
create trigger g4 before update or delete on public.mat_sales  for each row execute function public.mat_guard();

-- Mouvement de stock unique : CMUP, stock >= réservé, alerte de seuil
create function public.mat_post_movement(p_tenant uuid, p_product uuid, p_kind text, p_qty numeric, p_cost numeric,
  p_ref_type text, p_ref_id uuid, p_project uuid, p_note text) returns numeric
language plpgsql security definer set search_path = '' as $$
declare pr public.mat_products; v_cost numeric; v_avg numeric; v_stock numeric;
begin
  select * into pr from public.mat_products where id = p_product and tenant_id = p_tenant for update;
  if not found then raise exception 'produit introuvable'; end if;
  v_stock := pr.stock_qty + p_qty;
  if v_stock < 0 then raise exception 'stock insuffisant : % (disponible %)', pr.ref, pr.stock_qty; end if;
  if v_stock < pr.reserved_qty then raise exception 'stock réservé : % (libre %)', pr.ref, pr.stock_qty - pr.reserved_qty; end if;
  if p_kind = 'entree_achat' then
    v_cost := p_cost;
    v_avg := case when v_stock > 0 then round((pr.stock_qty * pr.avg_cost + p_qty * p_cost) / v_stock, 4) else p_cost end;
  else v_cost := pr.avg_cost; v_avg := pr.avg_cost; end if;
  update public.mat_products set stock_qty = v_stock, avg_cost = v_avg where id = p_product;
  insert into public.mat_movements (tenant_id, product_id, kind, qty, unit_cost, stock_after, avg_cost_after, ref_type, ref_id, project_id, note)
  values (p_tenant, p_product, p_kind, p_qty, v_cost, v_stock, v_avg, p_ref_type, p_ref_id, p_project, left(p_note, 300));
  if pr.alert_threshold > 0 and v_stock <= pr.alert_threshold and pr.stock_qty > pr.alert_threshold then
    insert into public.notifications (tenant_id, user_id, title, body, level, link, module_code)
    select p_tenant, id, 'Stock critique', pr.ref || ' · ' || pr.name || ' : ' || v_stock || ' ' || pr.unit, 'alert', '#/m/materiaux', 'materiaux'
    from public.profiles where tenant_id = p_tenant and active and role in ('owner','admin','manager');
  end if;
  return v_cost;
end $$;

-- Utilitaire : droit d'écriture module + document de l'appelant
create function public.mat_need_write() returns uuid language plpgsql security definer set search_path = '' as $$
begin
  if not public.has_module('materiaux', 'write') then raise exception 'droit insuffisant'; end if;
  return public.auth_tenant();
end $$;

-- ===== Sauvegarde brouillons (security invoker : RLS) =====
create function public.mat_save_order(p_order jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_order->>'id', '')::uuid;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  if v_id is null then
    insert into public.mat_orders (supplier_id, order_date, notes)
    values ((p_order->>'supplier_id')::uuid, coalesce(nullif(p_order->>'order_date', '')::date, current_date), nullif(p_order->>'notes', '')) returning id into v_id;
  else
    update public.mat_orders set supplier_id = (p_order->>'supplier_id')::uuid, order_date = coalesce(nullif(p_order->>'order_date', '')::date, order_date),
      notes = nullif(p_order->>'notes', '') where id = v_id;
    if not found then raise exception 'commande introuvable'; end if;
    delete from public.mat_order_lines where order_id = v_id;
  end if;
  insert into public.mat_order_lines (order_id, product_id, qty_ordered, unit_cost)
  select v_id, (l->>'product_id')::uuid, (l->>'qty')::numeric, (l->>'unit_cost')::numeric from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

create function public.mat_save_sale(p_sale jsonb, p_lines jsonb) returns uuid language plpgsql as $$
declare v_id uuid := nullif(p_sale->>'id', '')::uuid; v_sub numeric;
begin
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 200 then raise exception 'lignes invalides'; end if;
  select sum((l->>'qty')::numeric * (l->>'unit_price')::numeric) into v_sub from jsonb_array_elements(p_lines) l;
  if coalesce((p_sale->>'discount')::numeric, 0) > v_sub then raise exception 'remise supérieure au total'; end if;
  if v_id is null then
    insert into public.mat_sales (customer_id, channel, tier, project_id, discount, delivery_address, notes)
    values (nullif(p_sale->>'customer_id', '')::uuid, p_sale->>'channel', coalesce(p_sale->>'tier', 'detail'), nullif(p_sale->>'project_id', '')::uuid,
      coalesce((p_sale->>'discount')::numeric, 0), nullif(p_sale->>'delivery_address', ''), nullif(p_sale->>'notes', '')) returning id into v_id;
  else
    update public.mat_sales set customer_id = nullif(p_sale->>'customer_id', '')::uuid, channel = p_sale->>'channel', tier = coalesce(p_sale->>'tier', 'detail'),
      project_id = nullif(p_sale->>'project_id', '')::uuid, discount = coalesce((p_sale->>'discount')::numeric, 0),
      delivery_address = nullif(p_sale->>'delivery_address', ''), notes = nullif(p_sale->>'notes', '') where id = v_id;
    if not found then raise exception 'vente introuvable'; end if;
    delete from public.mat_sale_lines where sale_id = v_id;
  end if;
  insert into public.mat_sale_lines (sale_id, product_id, qty, unit_price)
  select v_id, (l->>'product_id')::uuid, (l->>'qty')::numeric, (l->>'unit_price')::numeric from jsonb_array_elements(p_lines) l;
  return v_id;
end $$;

-- ===== Achats =====
create function public.mat_confirm_order(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); o public.mat_orders; v_total numeric; v_apr uuid; v_st text;
begin
  select * into o from public.mat_orders where id = p_id and tenant_id = t for update;
  if not found or o.status <> 'brouillon' then raise exception 'commande non confirmable'; end if;
  select coalesce(sum(qty_ordered * unit_cost), 0) into v_total from public.mat_order_lines where order_id = p_id;
  if not exists (select 1 from public.mat_order_lines where order_id = p_id) then raise exception 'commande vide'; end if;
  v_apr := public.request_approval('demande_achat', 'materiaux', 'mat_orders', p_id::text, 'Commande ' || o.number, v_total);
  select status into v_st from public.approvals where id = v_apr;
  perform set_config('mat.internal', '1', true);
  update public.mat_orders set approval_id = v_apr, status = case when v_st = 'approved' then 'commande' else 'en_validation' end where id = p_id;
  return case when v_st = 'approved' then 'commande' else 'en_validation' end;
end $$;

create function public.mat_cancel_order(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write();
begin
  perform set_config('mat.internal', '1', true);
  update public.mat_orders set status = 'annule' where id = p_id and tenant_id = t and status in ('brouillon','en_validation','commande')
    and not exists (select 1 from public.mat_order_lines where order_id = p_id and qty_received > 0);
  if not found then raise exception 'annulation impossible'; end if;
  update public.approvals set status = 'cancelled' where tenant_id = t and entity = 'mat_orders' and entity_id = p_id::text and status = 'pending';
end $$;

create function public.mat_receive(p_order uuid, p_lines jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); o public.mat_orders; l jsonb; ol public.mat_order_lines; v_q numeric; v_st text; n int := 0;
begin
  select * into o from public.mat_orders where id = p_order and tenant_id = t for update;
  if not found or o.status not in ('commande','recu_partiel') then raise exception 'réception impossible'; end if;
  perform set_config('mat.internal', '1', true);
  for l in select * from jsonb_array_elements(p_lines) loop
    v_q := (l->>'qty')::numeric;
    if v_q is null or v_q <= 0 then continue; end if;
    select * into ol from public.mat_order_lines where id = (l->>'line_id')::uuid and order_id = p_order for update;
    if not found then raise exception 'ligne inconnue'; end if;
    if ol.qty_received + v_q > ol.qty_ordered then raise exception 'quantité reçue supérieure à la commande'; end if;
    perform public.mat_post_movement(t, ol.product_id, 'entree_achat', v_q, ol.unit_cost, 'mat_orders', p_order, null, 'Réception ' || o.number);
    update public.mat_order_lines set qty_received = qty_received + v_q where id = ol.id;
    n := n + 1;
  end loop;
  if n = 0 then raise exception 'aucune quantité reçue'; end if;
  v_st := case when exists (select 1 from public.mat_order_lines where order_id = p_order and qty_received < qty_ordered) then 'recu_partiel' else 'recu' end;
  update public.mat_orders set status = v_st where id = p_order;
  return v_st;
end $$;

-- ===== Ventes =====
create function public.mat_reserve(p_sale uuid, p_dir int) returns void language plpgsql security definer set search_path = '' as $$
declare l record; pr public.mat_products;
begin
  for l in select * from public.mat_sale_lines where sale_id = p_sale loop
    select * into pr from public.mat_products where id = l.product_id for update;
    if p_dir > 0 and l.qty > pr.stock_qty - pr.reserved_qty then raise exception 'stock insuffisant : % (libre %)', pr.ref, pr.stock_qty - pr.reserved_qty; end if;
    update public.mat_products set reserved_qty = greatest(0, reserved_qty + p_dir * l.qty) where id = l.product_id;
  end loop;
end $$;

create function public.mat_do_deliver(p_sale uuid, p_reserved boolean) returns void language plpgsql security definer set search_path = '' as $$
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
    end if;
  end if;
end $$;

create function public.mat_do_confirm(p_sale uuid) returns text language plpgsql security definer set search_path = '' as $$
declare s public.mat_sales;
begin
  select * into s from public.mat_sales where id = p_sale for update;
  perform set_config('mat.internal', '1', true);
  if s.channel = 'comptoir' then perform public.mat_do_deliver(p_sale, false); return 'livre'; end if;
  perform public.mat_reserve(p_sale, 1);
  update public.mat_sales set status = 'confirme' where id = p_sale;
  return 'confirme';
end $$;

create function public.mat_confirm_sale(p_id uuid) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); s public.mat_sales; v_apr uuid; v_st text;
begin
  select * into s from public.mat_sales where id = p_id and tenant_id = t for update;
  if not found or s.status <> 'brouillon' then raise exception 'vente non confirmable'; end if;
  if not exists (select 1 from public.mat_sale_lines where sale_id = p_id) then raise exception 'vente vide'; end if;
  if s.discount > 0 then
    v_apr := public.request_approval('remise_commerciale', 'materiaux', 'mat_sales', p_id::text, 'Remise ' || s.number, s.discount);
    select status into v_st from public.approvals where id = v_apr;
    perform set_config('mat.internal', '1', true);
    update public.mat_sales set approval_id = v_apr where id = p_id;
    if v_st = 'pending' then update public.mat_sales set status = 'en_validation' where id = p_id; return 'en_validation'; end if;
  end if;
  return public.mat_do_confirm(p_id);
end $$;

create function public.mat_deliver_sale(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write();
begin
  if not exists (select 1 from public.mat_sales where id = p_id and tenant_id = t and status = 'confirme') then raise exception 'livraison impossible'; end if;
  perform public.mat_do_deliver(p_id, true);
end $$;

create function public.mat_cancel_sale(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); s public.mat_sales;
begin
  select * into s from public.mat_sales where id = p_id and tenant_id = t for update;
  if not found or s.status not in ('brouillon','en_validation','confirme') then raise exception 'annulation impossible'; end if;
  perform set_config('mat.internal', '1', true);
  if s.status = 'confirme' then perform public.mat_reserve(p_id, -1); end if;
  update public.mat_sales set status = 'annule' where id = p_id;
  update public.approvals set status = 'cancelled' where tenant_id = t and entity = 'mat_sales' and entity_id = p_id::text and status = 'pending';
end $$;

-- ===== Inventaire (ajustement soumis à validation) =====
create function public.mat_apply_adjustment(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare a public.mat_adjustments; pr public.mat_products; d numeric;
begin
  select * into a from public.mat_adjustments where id = p_id and status = 'pending' for update;
  if not found then return; end if;
  select * into pr from public.mat_products where id = a.product_id for update;
  d := a.counted_qty - pr.stock_qty;
  if d <> 0 then perform public.mat_post_movement(a.tenant_id, a.product_id, 'inventaire', d, 0, 'mat_adjustments', a.id, null, coalesce(a.note, 'Inventaire')); end if;
  update public.mat_adjustments set status = 'applied' where id = p_id;
end $$;

create function public.mat_request_adjustment(p_product uuid, p_counted numeric, p_note text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.mat_need_write(); pr public.mat_products; v_id uuid := gen_random_uuid(); v_apr uuid; v_st text;
begin
  select * into pr from public.mat_products where id = p_product and tenant_id = t;
  if not found then raise exception 'produit introuvable'; end if;
  if p_counted is null or p_counted < 0 then raise exception 'quantité invalide'; end if;
  insert into public.mat_adjustments (id, tenant_id, product_id, counted_qty, note) values (v_id, t, p_product, p_counted, left(p_note, 300));
  v_apr := public.request_approval('ajustement_stock', 'materiaux', 'mat_adjustments', v_id::text,
    'Inventaire ' || pr.ref || ' : ' || pr.stock_qty || ' → ' || p_counted, round(abs(p_counted - pr.stock_qty) * pr.avg_cost));
  update public.mat_adjustments set approval_id = v_apr where id = v_id;
  select status into v_st from public.approvals where id = v_apr;
  if v_st = 'approved' then perform public.mat_apply_adjustment(v_id); return 'applied'; end if;
  return 'pending';
end $$;

-- ===== Réaction aux décisions de validation =====
create function public.mat_on_approval() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = old.status or old.status <> 'pending' or new.module_code is distinct from 'materiaux' then return null; end if;
  perform set_config('mat.internal', '1', true);
  if new.entity = 'mat_orders' then
    update public.mat_orders set status = case when new.status = 'approved' then 'commande' else 'brouillon' end
      where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation';
  elsif new.entity = 'mat_sales' then
    if new.status = 'approved' then
      if exists (select 1 from public.mat_sales where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation') then
        perform public.mat_do_confirm(new.entity_id::uuid);
      end if;
    else update public.mat_sales set status = 'brouillon' where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'en_validation'; end if;
  elsif new.entity = 'mat_adjustments' then
    if new.status = 'approved' then perform public.mat_apply_adjustment(new.entity_id::uuid);
    else update public.mat_adjustments set status = 'rejected' where id = new.entity_id::uuid and tenant_id = new.tenant_id and status = 'pending'; end if;
  end if;
  return null;
end $$;
create trigger mat_on_approval after update of status on public.approvals for each row execute function public.mat_on_approval();

-- ===== Vues =====
create view public.mat_product_view with (security_invoker = true) as
select p.*, p.stock_qty - p.reserved_qty as available, round(p.stock_qty * p.avg_cost) as stock_value,
       (p.alert_threshold > 0 and p.stock_qty <= p.alert_threshold) as low
from public.mat_products p;
create view public.mat_order_summary with (security_invoker = true) as
select o.*, coalesce(sum(l.qty_ordered * l.unit_cost), 0) as total from public.mat_orders o left join public.mat_order_lines l on l.order_id = o.id group by o.id;
create view public.mat_sale_summary with (security_invoker = true) as
select s.*, coalesce(sum(l.qty * l.unit_price), 0) - s.discount as total, coalesce(sum(l.qty * l.unit_cost), 0) as cost
from public.mat_sales s left join public.mat_sale_lines l on l.sale_id = s.id group by s.id;

-- Catalogue initial (§8.2)
create function public.seed_materiaux_catalog(p_tenant uuid) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.mat_categories (tenant_id, name) select p_tenant, c from unnest(array['Tôles','Fer à béton','Ciment','Sable & gravier','Carreaux','Bois']) c on conflict do nothing;
  insert into public.mat_products (tenant_id, ref, name, category_id, unit)
  select p_tenant, v.r, v.n, (select id from public.mat_categories where tenant_id = p_tenant and name = v.c), v.u from (values
    ('TOL-ALU','Tôle bac aluminium','Tôles','feuille'), ('TOL-BLE','Tôle bac bleu','Tôles','feuille'),
    ('FER-06','Fer à béton 6 mm','Fer à béton','barre'), ('FER-08','Fer à béton 8 mm','Fer à béton','barre'), ('FER-10','Fer à béton 10 mm','Fer à béton','barre'),
    ('FER-12','Fer à béton 12 mm','Fer à béton','barre'), ('FER-14','Fer à béton 14 mm','Fer à béton','barre'), ('FER-16','Fer à béton 16 mm','Fer à béton','barre'),
    ('CIM-01','Ciment','Ciment','sac'), ('SAB-01','Sable','Sable & gravier','m3'), ('GRA-01','Gravier','Sable & gravier','m3'),
    ('CAR-01','Carreaux','Carreaux','m2'), ('BOI-01','Bois','Bois','pièce')) v(r, n, c, u) on conflict do nothing;
end $$;

-- Audit + RLS
create trigger audit_mat_products    after insert or update or delete on public.mat_products    for each row execute function public.audit_row('materiaux');
create trigger audit_mat_orders      after insert or update or delete on public.mat_orders      for each row execute function public.audit_row('materiaux');
create trigger audit_mat_sales       after insert or update or delete on public.mat_sales       for each row execute function public.audit_row('materiaux');
create trigger audit_mat_adjustments after insert or update or delete on public.mat_adjustments for each row execute function public.audit_row('materiaux');

do $$
declare t text;
begin
  foreach t in array array['mat_categories','mat_products','mat_movements','mat_orders','mat_order_lines','mat_sales','mat_sale_lines','mat_adjustments'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''materiaux''))', t||'_s', t);
    if t not in ('mat_movements','mat_adjustments') then
      execute format('create policy %I on public.%I for insert to authenticated with check (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write''))', t||'_i', t);
      execute format('create policy %I on public.%I for update to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write'')) with check (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write''))', t||'_u', t);
      execute format('create policy %I on public.%I for delete to authenticated using (tenant_id = public.auth_tenant() and public.has_module(''materiaux'',''write''))', t||'_d', t);
    end if;
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;

-- Colonnes gérées par le serveur : non modifiables par l'API
revoke insert, update, delete on public.mat_movements, public.mat_adjustments from authenticated;
revoke update on public.mat_products, public.mat_orders, public.mat_sales, public.mat_order_lines, public.mat_sale_lines from authenticated;
revoke delete on public.mat_products, public.mat_categories from authenticated;
grant update (ref, name, category_id, unit, sale_price, wholesale_price, alert_threshold, supplier_id, active) on public.mat_products to authenticated;
grant update (supplier_id, order_date, notes) on public.mat_orders to authenticated;
grant update (customer_id, channel, tier, project_id, discount, delivery_address, notes) on public.mat_sales to authenticated;
revoke insert (avg_cost, stock_qty, reserved_qty) on public.mat_products from authenticated;
revoke insert (status, approval_id, number) on public.mat_orders from authenticated;
revoke insert (status, approval_id, number, delivery_number, delivered_at) on public.mat_sales from authenticated;
revoke insert (qty_received) on public.mat_order_lines from authenticated;
revoke insert (unit_cost) on public.mat_sale_lines from authenticated;
grant select on public.mat_product_view, public.mat_order_summary, public.mat_sale_summary to authenticated;
revoke all on public.mat_product_view, public.mat_order_summary, public.mat_sale_summary from anon;
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

revoke execute on all functions in schema public from public, anon;
grant execute on function public.role_rank(text), public.has_any_module(text), public.has_module(text,text), public.auth_tenant(), public.auth_role(),
  public.request_approval(text,text,text,text,text,numeric), public.decide_approval(uuid,boolean,text), public.cancel_approval(uuid), public.can_read_doc(text),
  public.log_action(text,text,text,text,jsonb), public.set_my_name(text), public.btp_save_quote(jsonb,jsonb),
  public.mat_save_order(jsonb,jsonb), public.mat_save_sale(jsonb,jsonb), public.mat_confirm_order(uuid), public.mat_cancel_order(uuid),
  public.mat_receive(uuid,jsonb), public.mat_confirm_sale(uuid), public.mat_deliver_sale(uuid), public.mat_cancel_sale(uuid),
  public.mat_request_adjustment(uuid,numeric,text) to authenticated;
