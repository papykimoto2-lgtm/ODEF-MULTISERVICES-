-- J7 : intégration ImmoSuite (même projet Supabase). Phases A (lien) + B (indicateurs) + C (porte SSO côté base).
-- ImmoSuite stocke ses données dans public.pi_*(id text, data jsonb, updated_at). Le HUB ne lit jamais ces tables en direct :
-- il passe par des fonctions d'agrégats SECURITY DEFINER filtrées par droit module 'immo'.

alter table public.tenant_settings add column immosuite_url text
  check (immosuite_url is null or immosuite_url ~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%/-]*)?$');
grant update (immosuite_url) on public.tenant_settings to authenticated;

-- Conversion numérique tolérante (les données JSON d'ImmoSuite peuvent contenir du texte libre)
create function public.immo_num(v text) returns numeric language sql immutable parallel safe as $$
  select case when regexp_replace(v, '[\s\u00a0]', '', 'g') ~ '^-?[0-9]+([.][0-9]+)?$' then regexp_replace(v, '[\s\u00a0]', '', 'g')::numeric else 0 end $$;

-- Porte SSO : seul un jeton émis par l'Edge Function sso-immosuite (claim app='immosuite') ouvre les tables pi_*.
create function public.immo_gate(need text default 'read') returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(auth.jwt() ->> 'app', '') = 'immosuite'
     and coalesce(auth.jwt() ->> 'immo_level', '') = any (case when need = 'write' then array['write','admin'] else array['read','write','admin'] end) $$;

-- À exécuter par l'administrateur du projet (SQL Editor) APRÈS création des tables pi_* par ImmoSuite.
-- Supprime les politiques ouvertes (using true), garde les autres (portails clients), ajoute la porte SSO.
create function public.immo_secure_tables() returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; p record; v_dropped int; v_report jsonb := '[]'::jsonb;
begin
  for r in select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'pi\_%' order by 1 loop
    execute format('alter table public.%I enable row level security', r.relname);
    v_dropped := 0;
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = r.relname and (qual is null or qual = 'true') and (with_check is null or with_check = 'true') and policyname not like 'immo_gate_%' loop
      execute format('drop policy %I on public.%I', p.policyname, r.relname); v_dropped := v_dropped + 1;
    end loop;
    execute format('drop policy if exists immo_gate_s on public.%I', r.relname);
    execute format('drop policy if exists immo_gate_i on public.%I', r.relname);
    execute format('drop policy if exists immo_gate_u on public.%I', r.relname);
    execute format('drop policy if exists immo_gate_d on public.%I', r.relname);
    execute format('create policy immo_gate_s on public.%I for select to authenticated using (public.immo_gate())', r.relname);
    execute format('create policy immo_gate_i on public.%I for insert to authenticated with check (public.immo_gate(''write''))', r.relname);
    execute format('create policy immo_gate_u on public.%I for update to authenticated using (public.immo_gate(''write'')) with check (public.immo_gate(''write''))', r.relname);
    execute format('create policy immo_gate_d on public.%I for delete to authenticated using (public.immo_gate(''write''))', r.relname);
    execute format('grant select, insert, update, delete on public.%I to authenticated', r.relname);
    v_report := v_report || jsonb_build_object('table', r.relname, 'open_policies_dropped', v_dropped);
  end loop;
  return v_report;
end $$;

-- Indicateurs ImmoSuite (agrégats). Tolère l'absence des tables (projet ImmoSuite pas encore branché).
create function public.immo_kpi_raw(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb := jsonb_build_object('available', false); x jsonb; f text := p_from::text; tt text := p_to::text;
begin
  if to_regclass('public.pi_lots') is not null then
    execute $q$select jsonb_build_object('lots_total', count(*), 'lots_disponibles', count(*) filter (where data->>'statut' = 'disponible'), 'lots_vendus', count(*) filter (where data->>'statut' = 'vendu'),
      'stock_valeur', coalesce(sum(public.immo_num(data->>'prix')) filter (where data->>'statut' = 'disponible'), 0),
      'ca_vendu', coalesce(sum(public.immo_num(data->>'prix')) filter (where data->>'statut' = 'vendu' and left(coalesce(data->>'date_vente', ''), 10) between $1 and $2), 0),
      'ventes_periode', count(*) filter (where data->>'statut' = 'vendu' and left(coalesce(data->>'date_vente', ''), 10) between $1 and $2)) from public.pi_lots$q$ into x using f, tt;
    r := r || x || jsonb_build_object('available', true);
  end if;
  if to_regclass('public.pi_versements') is not null then
    execute $q$select jsonb_build_object('encaissements', coalesce(sum(public.immo_num(data->>'montant')), 0), 'versements_nb', count(*)) from public.pi_versements where left(coalesce(data->>'date', ''), 10) between $1 and $2$q$ into x using f, tt;
    r := r || x;
  end if;
  if to_regclass('public.pi_baux') is not null then
    execute $q$select jsonb_build_object('baux_actifs', count(*), 'loyer_mensuel', coalesce(sum(public.immo_num(data->>'loyer')), 0)) from public.pi_baux where coalesce(data->>'statut', 'actif') = 'actif'$q$ into x;
    r := r || x;
  end if;
  return r;
end $$;

create function public.immo_kpi(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.has_module('immo') then raise exception 'droit insuffisant'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 800 then raise exception 'période invalide'; end if;
  return public.immo_kpi_raw(p_from, p_to);
end $$;

revoke execute on function public.immo_secure_tables(), public.immo_kpi_raw(date, date) from public, anon, authenticated;
revoke execute on function public.immo_kpi(date, date), public.immo_num(text), public.immo_gate(text) from public, anon;
grant execute on function public.immo_kpi(date, date), public.immo_num(text), public.immo_gate(text) to authenticated;

-- Cockpit DG : bloc ImmoSuite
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
  select count(*) into n from public.acct_invoices where tenant_id = t and status = 'brouillon' and created_at < now() - interval '7 days';
  if n > 0 then v_alerts := v_alerts || jsonb_build_object('level', 'info', 'code', 'drafts_old', 'text', n || ' facture(s) en brouillon depuis plus de 7 jours', 'link', '#/s/facturation'); end if;

  select coalesce(sum((x->>'produits')::numeric), 0), coalesce(sum((x->>'charges')::numeric), 0) into n, m from jsonb_array_elements(v_poles) x;
  r := jsonb_build_object('from', p_from, 'to', p_to, 'generated_at', now(),
    'consolidated', jsonb_build_object('produits', n, 'charges', m, 'resultat', n - m,
       'interne_exclu', coalesce((select sum(amount) from public.acct_internal_transfers where tenant_id = t and transfer_date between p_from and p_to), 0)),
    'poles', v_poles, 'trend', v_trend, 'cash', v_cash, 'receivables', v_ar, 'payables', v_ap, 'approvals', v_appr, 'stock', v_stock, 'btp', v_btp, 'ops', v_ops, 'immo', v_immo, 'alerts', v_alerts);
  return r;
end $$;

