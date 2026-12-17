-- J34 : facturation transport. Réutilise acct_invoices / acct_issue_invoice (écritures VE SYSCOHADA : 411/706/4431). Aucun compte nouveau.
create table public.trp_billing_events (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null default public.auth_tenant() references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('facture','liberation')),
  invoice_id uuid, trip_ids uuid[] not null, order_id uuid,
  note text check (length(note) <= 300),
  actor uuid default auth.uid(), at timestamptz not null default now()
);
create index on public.trp_billing_events (tenant_id, at desc);
create index on public.trp_billing_events (invoice_id);
alter table public.trp_billing_events enable row level security;
create policy trp_billing_events_s on public.trp_billing_events for select to authenticated
  using (tenant_id = public.auth_tenant() and public.has_module('transport', 'read') and public.auth_rank() >= 2);
revoke all on public.trp_billing_events from public, anon, authenticated;
grant select on public.trp_billing_events to authenticated;
create function public.trp_billing_immutable() returns trigger language plpgsql as $$
begin raise exception 'journal de facturation immuable'; end $$;
create trigger trp_billing_events_imm before update or delete on public.trp_billing_events for each row execute function public.trp_billing_immutable();

-- Cœur : facture des voyages livrés (verrou, périmètre, prix > 0, un seul client)
create function public.trp_invoice_core(p_ids uuid[], p_order uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_id uuid := gen_random_uuid(); v_vat numeric; n int; k int; v_cust uuid; v_proj uuid; np int; v_ref text;
begin
  if not public.acct_can('write') or not public.has_module('transport', 'write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  if p_ids is null or cardinality(p_ids) not between 1 and 200 then raise exception 'sélection invalide : 1 à 200 voyages'; end if;
  perform 1 from public.trp_trips where id = any(p_ids) and tenant_id = t order by id for update;
  select count(*), count(distinct customer_id), min(customer_id::text)::uuid, count(distinct project_id), min(project_id::text)::uuid
    into n, k, v_cust, np, v_proj from public.trp_trips
   where id = any(p_ids) and tenant_id = t and status = 'livre' and invoice_id is null and customer_id is not null;
  if n = 0 or k <> 1 or n <> cardinality(p_ids) then raise exception 'sélection invalide : voyages livrés, non facturés, d''un seul client'; end if;
  if exists (select 1 from public.trp_trips where id = any(p_ids) and price <= 0) then raise exception 'prix à renseigner avant facturation'; end if;
  if np > 1 then v_proj := null; end if;
  select string_agg(distinct s.number, ', ') into v_ref from public.trp_trips tr join public.trp_orders o on o.id = tr.order_id
    join public.mat_sales s on s.id = o.source_id and o.source_type = 'mat_sale' where tr.id = any(p_ids);
  select coalesce(vat_rate, 18) into v_vat from public.tenant_settings where tenant_id = t;
  perform set_config('acct.internal', '1', true);
  insert into public.acct_invoices (id, tenant_id, party_id, pole, project_id, invoice_date, notes)
  values (v_id, t, v_cust, 'transport', v_proj, current_date, left('Voyages transport' || coalesce(' — livraison vente ' || v_ref, ''), 1000));
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, left('Transport ' || number || ' du ' || to_char(trip_date, 'DD/MM/YYYY') || ' : ' || origin || ' → ' || destination || coalesce(' (' || cargo || ')', ''), 300),
         1, price, coalesce(v_vat, 18), '706'
  from public.trp_trips where id = any(p_ids) order by trip_date, number;
  update public.trp_trips set invoice_id = v_id where id = any(p_ids);
  insert into public.trp_billing_events (tenant_id, kind, invoice_id, trip_ids, order_id) values (t, 'facture', v_id, p_ids, p_order);
  return v_id;
end $$;

create or replace function public.trp_invoice_trips(p_ids uuid[]) returns uuid language sql security definer set search_path = '' as $$ select public.trp_invoice_core(p_ids, null) $$;

-- Facture tous les voyages d'une commande (tous livrés, aucun actif restant)
create function public.trp_invoice_order(p_order uuid) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); ids uuid[]; v_inv uuid;
begin
  if not public.acct_can('write') or not public.has_module('transport', 'write') or not public.scope_all() then raise exception 'droit insuffisant'; end if;
  perform 1 from public.trp_orders where id = p_order and tenant_id = t for update;
  if not found then raise exception 'commande introuvable'; end if;
  if exists (select 1 from public.trp_trips where order_id = p_order and tenant_id = t and status not in ('livre', 'annule')) then raise exception 'voyages non livrés : facturation impossible'; end if;
  select array_agg(id order by trip_date, number) into ids from public.trp_trips where order_id = p_order and tenant_id = t and status = 'livre' and invoice_id is null;
  if ids is null then raise exception 'rien à facturer'; end if;
  v_inv := public.trp_invoice_core(ids, p_order);
  return v_inv;
end $$;

-- File de facturation : voyages livrés non facturés, avec origine (vente Matériaux)
create view public.trp_billing_queue with (security_invoker = true) as
select tr.id as trip_id, tr.number, tr.trip_date, tr.customer_id, p.name as customer_name, tr.price, tr.origin, tr.destination, tr.cargo,
       tr.order_id, o.number as order_number, o.source_type, o.source_id, s.number as sale_number,
       (current_date - coalesce(tr.delivered_at::date, tr.trip_date)) as days_waiting
from public.trp_trips tr left join public.parties p on p.id = tr.customer_id
left join public.trp_orders o on o.id = tr.order_id
left join public.mat_sales s on o.source_type = 'mat_sale' and s.id = o.source_id
where tr.status = 'livre' and tr.invoice_id is null and tr.customer_id is not null;

-- Libération : brouillon supprimé ou facture annulée par avoir total → voyages refacturables
create function public.trp_billing_release() returns trigger language plpgsql security definer set search_path = '' as $$
declare v_id uuid; ids uuid[];
begin
  if tg_op = 'DELETE' then
    if old.pole is distinct from 'transport' or old.doc_type <> 'facture' then return old; end if;
    v_id := old.id;
  else
    if new.doc_type <> 'facture' or new.pole is distinct from 'transport' or new.paid is not distinct from old.paid or new.status not in ('payee', 'payee_partielle') then return new; end if;
    if coalesce((select sum(a.total_ttc) from public.acct_invoices a where a.original_id = new.id and a.doc_type = 'avoir' and a.status = 'payee'), 0) < new.total_ttc then return new; end if;
    v_id := new.id;
  end if;
  select array_agg(id) into ids from public.trp_trips where invoice_id = v_id;
  if ids is not null then
    update public.trp_trips set invoice_id = null where invoice_id = v_id;
    insert into public.trp_billing_events (tenant_id, kind, invoice_id, trip_ids, note)
    select coalesce(old.tenant_id, new.tenant_id), 'liberation', v_id, ids, case when tg_op = 'DELETE' then 'brouillon supprimé' else 'avoir total' end;
  end if;
  return coalesce(new, old);
end $$;
create trigger trp_billing_release_d after delete on public.acct_invoices for each row execute function public.trp_billing_release();
create trigger trp_billing_release_u after update on public.acct_invoices for each row execute function public.trp_billing_release();

revoke execute on function public.trp_invoice_core(uuid[],uuid), public.trp_invoice_trips(uuid[]), public.trp_invoice_order(uuid), public.trp_billing_release(), public.trp_billing_immutable() from public, anon;
grant execute on function public.trp_invoice_trips(uuid[]), public.trp_invoice_order(uuid) to authenticated;
revoke all on public.trp_billing_queue from public, anon, authenticated;
grant select on public.trp_billing_queue to authenticated;
