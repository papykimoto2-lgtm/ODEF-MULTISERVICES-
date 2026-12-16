-- J12 — Traçabilité : anciennes/nouvelles valeurs, motifs, validations branchées.

-- 1) Journal enrichi
alter table public.audit_log add column reason text check (length(reason) <= 500), add column old_values jsonb, add column new_values jsonb;
create index on public.audit_log (tenant_id, entity, entity_id, created_at desc);

create function public.audit_immutable() returns trigger language plpgsql as $$
begin raise exception 'journal d''audit non modifiable'; end $$;
create trigger audit_log_no_update before update on public.audit_log for each row execute function public.audit_immutable();

-- Valeurs longues tronquées ; colonnes techniques ignorées
create function public.audit_clean(j jsonb) returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(key, case when jsonb_typeof(value) = 'string' and length(value #>> '{}') > 300 then to_jsonb(left(value #>> '{}', 300) || '…') else value end), '{}'::jsonb)
  from jsonb_each(j) where key not in ('tenant_id', 'created_at', 'updated_at') $$;

create or replace function public.audit_row() returns trigger language plpgsql security definer set search_path = '' as $$
declare r record; o jsonb; n jsonb; d_old jsonb; d_new jsonb; v_reason text := nullif(left(current_setting('app.reason', true), 500), '');
begin
  r := case when tg_op = 'DELETE' then old else new end;
  if tg_op = 'UPDATE' then
    o := to_jsonb(old); n := to_jsonb(new);
    select jsonb_object_agg(key, o -> key), jsonb_object_agg(key, n -> key) into d_old, d_new from jsonb_each(n) where (o -> key) is distinct from value;
    if d_new is null then return null; end if; -- aucun changement réel
    d_old := public.audit_clean(d_old); d_new := public.audit_clean(d_new);
  elsif tg_op = 'INSERT' then d_new := public.audit_clean(to_jsonb(new));
  else d_old := public.audit_clean(to_jsonb(old)); end if;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, reason, old_values, new_values)
  values (r.tenant_id, auth.uid(), tg_op, nullif(tg_argv[0], ''), tg_table_name, r.id::text, v_reason, d_old, d_new);
  return null;
end $$;

-- 2) Passerelle de validation : une action sensible n'a lieu que si une demande approuvée existe
alter table public.approvals add column consumed_at timestamptz;

create function public.gate_approval(p_kind text, p_module text, p_entity text, p_id text, p_title text, p_amount numeric) returns boolean
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); a public.approvals; v_apr uuid; v_st text;
begin
  if t is null then raise exception 'non autorisé'; end if;
  select * into a from public.approvals where tenant_id = t and kind = p_kind and entity = p_entity and entity_id = p_id and requested_by = auth.uid()
    and status = 'approved' and consumed_at is null and decided_at > now() - interval '7 days' order by decided_at limit 1 for update;
  if found then update public.approvals set consumed_at = now() where id = a.id; return true; end if;
  if exists (select 1 from public.approvals where tenant_id = t and kind = p_kind and entity = p_entity and entity_id = p_id and requested_by = auth.uid() and status = 'pending') then
    raise exception 'validation déjà en attente'; end if;
  v_apr := public.request_approval(p_kind, p_module, p_entity, p_id, p_title, p_amount);
  select status into v_st from public.approvals where id = v_apr;
  if v_st = 'approved' then update public.approvals set consumed_at = now() where id = v_apr; return true; end if;
  return false;
end $$;

-- Empreinte d'une opération sans entité (virement, décaissement) : même saisie = même demande
create function public.op_fingerprint(variadic p text[]) returns text language sql immutable set search_path = '' as $$
  select md5(array_to_string(p, '|')) $$;

-- 3) Avoir : motif obligatoire + validation « annulation_facture »
drop function public.acct_credit_note(uuid);
create function public.acct_credit_note(p_invoice uuid, p_reason text) returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); o public.acct_invoices; v_id uuid := gen_random_uuid(); v_reason text := trim(coalesce(p_reason, ''));
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if length(v_reason) < 5 then raise exception 'motif obligatoire (5 caractères minimum)'; end if;
  select * into o from public.acct_invoices where id = p_invoice and tenant_id = t and doc_type = 'facture' and status in ('emise','payee_partielle') for update;
  if not found then raise exception 'avoir impossible sur cette facture'; end if;
  if exists (select 1 from public.acct_invoices where original_id = p_invoice and doc_type = 'avoir' and status <> 'annulee') then raise exception 'un avoir existe déjà sur cette facture'; end if;
  if not public.gate_approval('annulation_facture', null, 'acct_invoices', p_invoice::text, 'Avoir sur ' || o.number || ' : ' || left(v_reason, 120), coalesce(o.total_ttc, 0)) then return null; end if;
  perform set_config('acct.internal', '1', true);
  perform set_config('app.reason', left(v_reason, 500), true);
  insert into public.acct_invoices (id, tenant_id, doc_type, party_id, pole, project_id, invoice_date, original_id, notes)
  values (v_id, t, 'avoir', o.party_id, o.pole, o.project_id, current_date, o.id, 'Avoir sur ' || o.number || ' — ' || left(v_reason, 200));
  insert into public.acct_invoice_lines (tenant_id, invoice_id, designation, qty, unit_price, vat_rate, account_number)
  select t, v_id, designation, qty, unit_price, vat_rate, account_number from public.acct_invoice_lines where invoice_id = p_invoice;
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, reason, new_values)
  values (t, auth.uid(), 'CREDIT_NOTE', 'compta', 'acct_invoices', p_invoice::text, left(v_reason, 500), jsonb_build_object('credit_note', v_id, 'invoice', o.number, 'ttc', o.total_ttc));
  return v_id;
end $$;

-- 4) Contre-passation : motif obligatoire et tracé
create or replace function public.acct_reverse(p_entry uuid, p_date date, p_reason text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e public.acct_entries; v_lines jsonb; v_reason text := trim(coalesce(p_reason, '')); v_id uuid;
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  if length(v_reason) < 5 then raise exception 'motif obligatoire (5 caractères minimum)'; end if;
  select * into e from public.acct_entries where id = p_entry and tenant_id = public.auth_tenant();
  if not found then raise exception 'écriture introuvable'; end if;
  if e.source_type is not null then raise exception 'écriture générée par un document : annuler le document (avoir / règlement)'; end if;
  if e.reversal_of is not null then raise exception 'contre-passation non annulable'; end if;
  select jsonb_agg(jsonb_build_object('account', account, 'debit', credit, 'credit', debit, 'party_id', party_id, 'pole', pole, 'project_id', project_id,
    'asset', asset, 'cost_center', cost_center, 'cash_account_id', cash_account_id, 'label', label) order by line_no) into v_lines from public.acct_lines where entry_id = p_entry;
  v_id := public.acct_post(e.tenant_id, e.journal_code, p_date, 'Contre-passation ' || e.number || ' : ' || left(v_reason, 200), e.number, null, null, v_lines, p_entry);
  insert into public.audit_log (tenant_id, user_id, action, module_code, entity, entity_id, reason, old_values, new_values)
  values (e.tenant_id, auth.uid(), 'REVERSE_ENTRY', 'compta', 'acct_entries', p_entry::text, left(v_reason, 500), jsonb_build_object('number', e.number), jsonb_build_object('reversal', v_id));
  return v_id;
end $$;

-- 5) Trésorerie : dépense exceptionnelle et transfert financier validés
create or replace function public.acct_cash_operation(p_kind text, p_cash uuid, p_amount numeric, p_date date, p_label text, p_account text, p_pole text, p_project uuid, p_party uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); c public.acct_cash_accounts; v_lines jsonb; v_label text := trim(coalesce(p_label, ''));
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into c from public.acct_cash_accounts where id = p_cash and tenant_id = t and active;
  if not found then raise exception 'compte de trésorerie invalide'; end if;
  if p_kind not in ('encaissement', 'decaissement') or p_amount is null or p_amount <= 0 then raise exception 'opération invalide'; end if;
  if length(v_label) < 3 then raise exception 'libellé / motif obligatoire'; end if;
  if p_kind = 'decaissement' and not public.gate_approval('depense_exceptionnelle', null, 'acct_cash_op',
       public.op_fingerprint(p_cash::text, p_amount::text, p_date::text, v_label, p_account), 'Décaissement ' || c.name || ' : ' || left(v_label, 120), p_amount) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  v_lines := jsonb_build_array(
    jsonb_build_object('account', c.gl_account, case when p_kind = 'encaissement' then 'debit' else 'credit' end, p_amount, 'cash_account_id', c.id),
    jsonb_build_object('account', p_account, case when p_kind = 'encaissement' then 'credit' else 'debit' end, p_amount, 'pole', p_pole, 'project_id', p_project, 'party_id', p_party));
  return public.acct_post(t, case when c.kind = 'caisse' then 'CA' else 'BQ' end, p_date, v_label, null, null, null, v_lines);
end $$;

create or replace function public.acct_cash_transfer(p_from uuid, p_to uuid, p_amount numeric, p_date date, p_label text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); a public.acct_cash_accounts; b public.acct_cash_accounts; v_label text := trim(coalesce(p_label, ''));
begin
  if not public.acct_can('write') then raise exception 'droit insuffisant'; end if;
  select * into a from public.acct_cash_accounts where id = p_from and tenant_id = t and active;
  select * into b from public.acct_cash_accounts where id = p_to and tenant_id = t and active;
  if a.id is null or b.id is null or a.id = b.id or p_amount is null or p_amount <= 0 then raise exception 'transfert invalide'; end if;
  if length(v_label) < 3 then raise exception 'motif obligatoire'; end if;
  if not public.gate_approval('transfert_financier', null, 'acct_cash_transfer',
       public.op_fingerprint(p_from::text, p_to::text, p_amount::text, p_date::text, v_label), 'Virement ' || a.name || ' → ' || b.name || ' : ' || left(v_label, 100), p_amount) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  return public.acct_post(t, 'OD', p_date, v_label || ' (' || a.name || ' → ' || b.name || ')', null, null, null, jsonb_build_array(
    jsonb_build_object('account', '585', 'debit', p_amount), jsonb_build_object('account', a.gl_account, 'credit', p_amount, 'cash_account_id', a.id),
    jsonb_build_object('account', b.gl_account, 'debit', p_amount, 'cash_account_id', b.id), jsonb_build_object('account', '585', 'credit', p_amount)));
end $$;

-- Les demandes liées aux opérations de trésorerie sont aussi annulables et consommées une seule fois
-- 6) Consultation de l'historique (administrateurs) : filtres + noms
create function public.audit_search(p_from date default null, p_to date default null, p_entity text default null, p_user uuid default null, p_action text default null,
  p_limit int default 100, p_offset int default 0) returns table (id bigint, created_at timestamptz, user_name text, action text, module_code text, entity text, entity_id text, reason text, old_values jsonb, new_values jsonb, meta jsonb)
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.auth_rank() < 3 then raise exception 'droit insuffisant'; end if;
  return query select a.id, a.created_at, p.full_name, a.action, a.module_code, a.entity, a.entity_id, a.reason, a.old_values, a.new_values, a.meta
    from public.audit_log a left join public.profiles p on p.id = a.user_id
    where a.tenant_id = public.auth_tenant() and (p_from is null or a.created_at >= p_from) and (p_to is null or a.created_at < p_to + 1)
      and (p_entity is null or a.entity = p_entity) and (p_user is null or a.user_id = p_user) and (p_action is null or a.action = p_action)
    order by a.created_at desc, a.id desc limit least(greatest(p_limit, 1), 500) offset greatest(p_offset, 0);
end $$;

revoke execute on function public.audit_immutable(), public.audit_clean(jsonb), public.gate_approval(text,text,text,text,text,numeric), public.op_fingerprint(text[]) from public, anon, authenticated;
revoke execute on function public.acct_credit_note(uuid,text), public.audit_search(date,date,text,uuid,text,int,int) from public, anon;
grant execute on function public.acct_credit_note(uuid,text), public.audit_search(date,date,text,uuid,text,int,int) to authenticated;
