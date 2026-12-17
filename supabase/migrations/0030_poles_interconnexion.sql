-- J33 : interconnexion des pôles — cohérence voyage/tournée/coûts, Matériaux → Transport, vue consolidée chantier.

-- ===================== 1. Cohérence Transport =====================
-- Un voyage ne se termine ni ne s'annule tant que sa tournée n'est pas clôturée/annulée (sinon stock sorti jamais restitué).
-- Les coûts carburant/péages/frais proviennent uniquement des dépenses validées (J29) : les paramètres p_fuel/p_other sont conservés pour compatibilité mais ignorés.
create or replace function public.trp_complete_trip(p_id uuid, p_km numeric, p_fuel numeric, p_other numeric) returns text language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips; v_bl text; yy text := to_char(now(), 'YY');
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status = 'en_cours' for update;
  if not found then raise exception 'voyage non en cours'; end if;
  if exists (select 1 from public.trp_tours where trip_id = p_id and status not in ('terminee', 'annulee')) then raise exception 'tournée non clôturée : clôturer ou annuler la tournée avant de terminer le voyage'; end if;
  if p_km is not null and p_km < 0 then raise exception 'kilométrage invalide'; end if;
  v_bl := 'BLT-' || yy || '-' || lpad(public.acct_next(t, 'BLT-' || yy)::text, 4, '0');
  update public.trp_trips set status = 'livre', delivered_at = now(), delivery_number = v_bl, km = coalesce(p_km, km) where id = p_id;
  update public.trp_vehicles set status = 'disponible' where id = tr.vehicle_id and status = 'en_mission';
  if tr.customer_id is null then
    perform public.ops_internal_charge(t, tr.project_id, 'transport', 'transport', 'Transport ' || tr.number || ' ' || tr.origin || ' → ' || tr.destination, tr.price, 'trp_trips', p_id);
  end if;
  return v_bl;
end $$;

create or replace function public.trp_cancel_trip(p_id uuid) returns void language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); tr public.trp_trips;
begin
  if not public.has_module('transport', 'write') then raise exception 'droit insuffisant'; end if;
  select * into tr from public.trp_trips where id = p_id and tenant_id = t and status in ('planifie','en_cours') for update;
  if not found then raise exception 'voyage introuvable'; end if;
  if exists (select 1 from public.trp_tours where trip_id = p_id and status in ('chargee', 'en_cours')) then raise exception 'tournée chargée : annuler la tournée (retour du stock) avant d''annuler le voyage'; end if;
  update public.trp_tours set status = 'annulee', cancel_reason = 'Voyage annulé', closed_at = now(), closed_by = auth.uid() where trip_id = p_id and status = 'preparee';
  update public.trp_trips set status = 'annule' where id = p_id;
  update public.trp_vehicles set status = 'disponible' where id = tr.vehicle_id and status = 'en_mission';
end $$;

-- ===================== 2. Matériaux → Transport =====================
alter table public.trp_orders add column source_type text check (source_type in ('mat_sale'));
alter table public.trp_orders add column source_id uuid;
alter table public.trp_orders add check ((source_type is null) = (source_id is null));
create unique index trp_orders_source_uq on public.trp_orders (tenant_id, source_type, source_id) where source_id is not null and status not in ('refuse', 'annule');
grant select (source_type, source_id) on public.trp_orders to authenticated;

-- Demande de transport pour une vente de matériaux confirmée (livraison ou chantier interne). Idempotente.
create function public.ops_sale_request_transport(p_sale uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); s public.mat_sales; o uuid; v_to text; v_n int; v_cust text; v_site text;
begin
  if auth.uid() is null or not public.has_module('materiaux', 'write') then raise exception 'droit insuffisant'; end if;
  select * into s from public.mat_sales where id = p_sale and tenant_id = t for update;
  if not found then raise exception 'vente introuvable'; end if;
  if s.channel not in ('livraison', 'chantier_interne') then raise exception 'vente au comptoir : pas de transport'; end if;
  if s.status <> 'confirme' then raise exception 'vente % : transport possible uniquement après confirmation, avant livraison', s.status; end if;
  select id into o from public.trp_orders where tenant_id = t and source_type = 'mat_sale' and source_id = p_sale and status not in ('refuse', 'annule');
  if found then return o; end if;
  if not public.has_module('transport') then raise exception 'module Transport non activé pour cette organisation'; end if;
  select name into v_cust from public.parties where id = s.customer_id and tenant_id = t;
  select site_address into v_site from public.btp_projects where id = s.project_id and tenant_id = t;
  v_to := left(coalesce(nullif(trim(s.delivery_address), ''), nullif(trim(v_site), ''), v_cust), 200);
  if length(coalesce(v_to, '')) < 2 then raise exception 'adresse de livraison requise'; end if;
  if s.customer_id is null and s.project_id is null then raise exception 'client ou chantier requis'; end if;
  select count(*) into v_n from public.mat_sale_lines where sale_id = p_sale;
  if v_n = 0 then raise exception 'vente sans ligne'; end if;
  perform set_config('trp.internal', '1', true);
  insert into public.trp_orders(tenant_id, channel, customer_id, project_id, shipper, consignee, cargo, instructions, source_type, source_id, created_by)
    values (t, 'pole', s.customer_id, s.project_id, 'Pôle Matériaux', v_to, left('Matériaux ' || s.number || ' (' || v_n || ' ligne' || case when v_n > 1 then 's' else '' end || ')', 200),
            left('Vente ' || s.number || coalesce(' — ' || s.notes, ''), 1000), 'mat_sale', p_sale, auth.uid())
    returning id into o;
  return o;
end $$;

-- État de livraison de ventes (lisible depuis Matériaux sans ouvrir l'accès aux tables Transport)
create function public.ops_sales_delivery(p_ids uuid[]) returns table (sale_id uuid, order_id uuid, order_number text, order_status text, trips integer, delivered_trips integer, last_delivered_at timestamptz, state text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.has_module('materiaux') then raise exception 'droit insuffisant'; end if;
  if cardinality(p_ids) > 200 then raise exception '200 ventes maximum'; end if;
  return query
  select s.id, o.id, o.number, o.status,
         coalesce(tt.n, 0)::int, coalesce(tt.livre, 0)::int, tt.last_at,
         case when o.id is null then 'aucune'
              when o.status in ('refuse', 'annule') then 'refusee'
              when coalesce(tt.n, 0) > 0 and tt.livre = tt.n then 'livree'
              when coalesce(tt.en_cours, 0) > 0 then 'en_cours'
              when coalesce(tt.n, 0) > 0 then 'planifiee'
              when o.status in ('demande', 'devis') then 'demandee'
              else 'confirmee' end
  from public.mat_sales s
  left join lateral (select x.* from public.trp_orders x where x.tenant_id = s.tenant_id and x.source_type = 'mat_sale' and x.source_id = s.id order by (x.status in ('refuse', 'annule')), x.created_at desc limit 1) o on true
  left join lateral (select count(*) filter (where tr.status <> 'annule') n, count(*) filter (where tr.status = 'livre') livre, count(*) filter (where tr.status = 'en_cours') en_cours, max(tr.delivered_at) last_at
                     from public.trp_trips tr where tr.order_id = o.id and tr.tenant_id = s.tenant_id) tt on true
  where s.id = any (p_ids) and s.tenant_id = public.auth_tenant();
end $$;

-- ===================== 3. Chantier : consolidation inter-pôles =====================
-- Chaque bloc n'est renvoyé que si l'appelant a accès au module concerné (moindre privilège).
create function public.ops_project_poles(p_project uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); p public.btp_projects; r jsonb;
begin
  if auth.uid() is null or not public.has_module('btp') then raise exception 'droit insuffisant'; end if;
  select * into p from public.btp_projects where id = p_project and tenant_id = t;
  if not found then raise exception 'chantier introuvable'; end if;
  r := jsonb_build_object('project', p.id, 'budget', p.budget,
    'origins', coalesce((select jsonb_agg(jsonb_build_object('origin', origin, 'amount', amount, 'unpaid', unpaid) order by amount desc)
       from (select case when supplier like 'Pôle %' then supplier else 'Direct / externe' end as origin, sum(amount) amount, sum(amount) filter (where not paid) unpaid
             from public.btp_expenses where project_id = p_project and tenant_id = t group by 1) x), '[]'::jsonb),
    'spent', coalesce((select sum(amount) from public.btp_expenses where project_id = p_project and tenant_id = t), 0));
  if public.has_module('transport') then
    r := r || jsonb_build_object('transport', (select jsonb_build_object('trips', count(*) filter (where status <> 'annule'), 'delivered', count(*) filter (where status = 'livre'),
        'in_progress', count(*) filter (where status = 'en_cours'), 'km', coalesce(sum(km) filter (where status = 'livre'), 0))
      from public.trp_trips where project_id = p_project and tenant_id = t),
      'transport_orders_open', (select count(*) from public.trp_orders where project_id = p_project and tenant_id = t and status in ('demande', 'devis', 'confirme', 'planifie')));
  end if;
  if public.has_module('materiaux') then
    r := r || jsonb_build_object('materiaux', (select jsonb_build_object('sales', count(*) filter (where status <> 'annule'), 'delivered', count(*) filter (where status = 'livre'),
        'to_deliver', count(*) filter (where status = 'confirme'))
      from public.mat_sales where project_id = p_project and tenant_id = t));
  end if;
  if public.has_module('engins') then
    r := r || jsonb_build_object('engins', (select jsonb_build_object('contracts', count(*) filter (where status <> 'annule'), 'active', count(*) filter (where status = 'actif'))
      from public.eng_contracts where project_id = p_project and tenant_id = t));
  end if;
  return r;
end $$;

-- ===================== Droits =====================
revoke execute on function public.ops_sale_request_transport(uuid), public.ops_sales_delivery(uuid[]), public.ops_project_poles(uuid) from public, anon;
grant execute on function public.ops_sale_request_transport(uuid), public.ops_sales_delivery(uuid[]), public.ops_project_poles(uuid) to authenticated;
