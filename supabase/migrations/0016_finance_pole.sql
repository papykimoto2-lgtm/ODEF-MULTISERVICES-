-- J16 : finance par pôle — caisse, validation, comptabilité propres à chaque application métier.
-- Même moteur que le hub (acct_*, approvals, gate_approval) : aucune duplication, seulement un périmètre « pôle ».

alter table public.acct_cash_accounts add column pole text references public.modules(code);
create index on public.acct_cash_accounts (tenant_id, pole);

-- Le contrôle d'équilibre doit voir toutes les lignes de la pièce, même pour un caissier sans droit de lecture du grand livre
create or replace function public.acct_check_balance() returns trigger language plpgsql security definer set search_path = '' as $$
declare d numeric; c numeric;
begin
  select sum(debit), sum(credit) into d, c from public.acct_lines where entry_id = new.entry_id and tenant_id = new.tenant_id;
  if d is distinct from c or d is null then raise exception 'écriture déséquilibrée'; end if;
  return null;
end $$;
revoke execute on function public.acct_check_balance() from public, anon, authenticated;

-- Contrôle commun : module du pôle + niveau + rang
create function public.pole_check(p_pole text, p_level text default 'read', p_rank int default 1) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_pole is null or not public.has_module(p_pole, p_level) or public.role_rank(public.auth_role()) < p_rank then raise exception 'droit insuffisant'; end if;
end $$;

-- Création d'une caisse / banque / mobile money rattachée au pôle (administrateur)
create function public.pole_cash_create(p_pole text, p_name text, p_kind text default 'caisse') returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_gl text := case p_kind when 'caisse' then '571' when 'banque' then '521' when 'mobile_money' then '54' end;
begin
  perform public.pole_check(p_pole, 'write', 3);
  if v_gl is null then raise exception 'type invalide'; end if;
  insert into public.acct_cash_accounts(tenant_id, name, kind, gl_account, pole) values (public.auth_tenant(), trim(p_name), p_kind, v_gl, p_pole) returning id into v_id;
  return v_id;
end $$;

-- Seuil de validation des sorties de caisse du pôle (administrateur) : au-delà, un responsable doit valider
create function public.pole_set_threshold(p_pole text, p_threshold numeric, p_role text default 'manager') returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'write', 3);
  if p_threshold is null or p_threshold < 0 or p_role not in ('manager','admin','owner') then raise exception 'paramètres invalides'; end if;
  insert into public.approval_rules(tenant_id, kind, module_code, threshold, approver_role) values (public.auth_tenant(), 'depense_exceptionnelle', p_pole, p_threshold, p_role)
  on conflict (tenant_id, kind, module_code, threshold) do update set approver_role = excluded.approver_role, enabled = true;
end $$;

-- Caisses du pôle avec solde (lecture : tout utilisateur du module)
create function public.pole_caisses(p_pole text) returns table (id uuid, name text, kind text, gl_account text, balance numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole);
  return query select c.id, c.name, c.kind, c.gl_account, coalesce(sum(l.debit - l.credit), 0)
    from public.acct_cash_accounts c left join public.acct_lines l on l.cash_account_id = c.id and l.tenant_id = c.tenant_id
    where c.tenant_id = public.auth_tenant() and c.pole = p_pole and c.active group by c.id order by c.name;
end $$;

-- Opération de caisse du pôle : encaissement direct ; décaissement soumis à validation au-delà du seuil du pôle
create function public.pole_cash_operation(p_cash uuid, p_kind text, p_amount numeric, p_date date, p_label text, p_account text, p_project uuid default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.acct_cash_accounts; v_label text := trim(coalesce(p_label, '')); v_lines jsonb;
begin
  select * into c from public.acct_cash_accounts where id = p_cash and tenant_id = t and active and pole is not null;
  if not found then raise exception 'caisse introuvable'; end if;
  perform public.pole_check(c.pole, 'write', 1);
  if p_kind not in ('encaissement','decaissement') or p_amount is null or p_amount <= 0 or p_amount <> trunc(p_amount) then raise exception 'opération invalide'; end if;
  if length(v_label) < 3 then raise exception 'libellé / motif obligatoire'; end if;
  if p_account is null or left(p_account, 2) in ('57','52','54','58') then raise exception 'compte de contrepartie invalide'; end if;
  if p_project is not null and c.pole <> 'btp' then raise exception 'chantier réservé au pôle BTP'; end if;
  if p_project is not null and not exists (select 1 from public.btp_projects where id = p_project and tenant_id = t) then raise exception 'chantier invalide'; end if;
  if p_kind = 'decaissement' and not public.gate_approval('depense_exceptionnelle', c.pole, 'pole_cash_op',
       public.op_fingerprint(p_cash::text, p_amount::text, p_date::text, v_label, p_account), 'Sortie de caisse ' || c.name || ' : ' || left(v_label, 120), p_amount) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  v_lines := jsonb_build_array(
    jsonb_build_object('account', c.gl_account, case when p_kind = 'encaissement' then 'debit' else 'credit' end, p_amount, 'cash_account_id', c.id, 'pole', c.pole),
    jsonb_build_object('account', p_account, case when p_kind = 'encaissement' then 'credit' else 'debit' end, p_amount, 'pole', c.pole, 'project_id', p_project));
  return public.acct_post(t, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p_date, v_label, null, 'pole_cash', null, v_lines);
end $$;

-- Mouvements des caisses du pôle
create function public.pole_cash_moves(p_pole text, p_from date, p_to date, p_limit int default 300)
returns table (entry_id uuid, number text, entry_date date, label text, cash text, debit numeric, credit numeric, project_id uuid)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole);
  return query select e.id, e.number, e.entry_date, e.label, c.name, l.debit, l.credit,
    (select o.project_id from public.acct_lines o where o.entry_id = e.id and o.tenant_id = e.tenant_id and o.cash_account_id is null and o.project_id is not null limit 1)
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id join public.acct_cash_accounts c on c.id = l.cash_account_id
    where l.tenant_id = public.auth_tenant() and c.pole = p_pole and e.entry_date between p_from and p_to order by e.entry_date desc, e.number desc limit least(p_limit, 1000);
end $$;

-- Validations du pôle : un responsable voit tout ; les autres leurs propres demandes
create function public.pole_approvals(p_pole text, p_status text default 'pending') returns table (id uuid, kind text, title text, amount numeric, status text, required_role text, requested_by uuid, created_at timestamptz, decision_note text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole);
  return query select a.id, a.kind, a.title, a.amount, a.status, a.required_role, a.requested_by, a.created_at, a.decision_note from public.approvals a
    where a.tenant_id = public.auth_tenant() and a.module_code = p_pole and (p_status = 'tous' or a.status = p_status)
      and (public.role_rank(public.auth_role()) >= 2 or a.requested_by = auth.uid()) order by a.created_at desc limit 300;
end $$;

-- Grand livre du pôle (responsable) : lignes imputées au pôle ou passant par ses caisses
create function public.pole_ledger(p_pole text, p_from date, p_to date, p_limit int default 500)
returns table (entry_id uuid, number text, journal_code text, entry_date date, label text, account text, debit numeric, credit numeric, project_id uuid)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query select e.id, e.number, e.journal_code, e.entry_date, e.label, l.account, l.debit, l.credit, l.project_id
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and e.entry_date between p_from and p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole))
    order by e.entry_date desc, e.number desc, l.line_no limit least(p_limit, 2000);
end $$;

-- Résultat du pôle (produits − charges) et balance par compte
create function public.pole_result(p_pole text, p_from date, p_to date) returns table (produits numeric, charges numeric, resultat numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query select coalesce(sum(case when left(l.account,1) = '7' then l.credit - l.debit else 0 end), 0), coalesce(sum(case when left(l.account,1) = '6' then l.debit - l.credit else 0 end), 0),
    coalesce(sum(case when left(l.account,1) = '7' then l.credit - l.debit when left(l.account,1) = '6' then l.credit - l.debit else 0 end), 0)
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and l.pole = p_pole and e.entry_date between p_from and p_to;
end $$;
create function public.pole_balance(p_pole text, p_from date, p_to date) returns table (account text, label text, debit numeric, credit numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query select l.account, a.label, sum(l.debit), sum(l.credit)
    from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id join public.acct_accounts a on a.tenant_id = l.tenant_id and a.number = l.account
    where l.tenant_id = public.auth_tenant() and e.entry_date between p_from and p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole))
    group by l.account, a.label order by l.account;
end $$;

revoke execute on function public.pole_check(text,text,int) from public, anon, authenticated;
revoke execute on function public.pole_cash_create(text,text,text), public.pole_set_threshold(text,numeric,text), public.pole_caisses(text), public.pole_cash_operation(uuid,text,numeric,date,text,text,uuid),
  public.pole_cash_moves(text,date,date,int), public.pole_approvals(text,text), public.pole_ledger(text,date,date,int), public.pole_result(text,date,date), public.pole_balance(text,date,date) from public, anon;
grant execute on function public.pole_cash_create(text,text,text), public.pole_set_threshold(text,numeric,text), public.pole_caisses(text), public.pole_cash_operation(uuid,text,numeric,date,text,text,uuid),
  public.pole_cash_moves(text,date,date,int), public.pole_approvals(text,text), public.pole_ledger(text,date,date,int), public.pole_result(text,date,date), public.pole_balance(text,date,date) to authenticated;
