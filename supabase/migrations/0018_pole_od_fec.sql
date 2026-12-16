-- J21 : opérations diverses (OD) saisies par le pôle + export des écritures du pôle au format FEC.
-- OD : responsable ou plus, journal OD, équilibre vérifié, imputation forcée au pôle, comptes de trésorerie interdits
-- (les mouvements de caisse passent par pole_cash_operation), validation selon le montant (règle depense_exceptionnelle).

create function public.pole_od_post(p_pole text, p_date date, p_label text, p_ref text, p_lines jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare t uuid := public.auth_tenant(); v_label text := trim(coalesce(p_label, '')); l jsonb; v_lines jsonb := '[]'::jsonb; v_acc text; v_deb numeric; v_cre numeric; d numeric := 0; c numeric := 0;
begin
  perform public.pole_check(p_pole, 'write', 2);
  if p_date is null or length(v_label) < 3 then raise exception 'date et libellé obligatoires'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) < 2 or jsonb_array_length(p_lines) > 60 then raise exception 'écriture incomplète (2 à 60 lignes)'; end if;
  for l in select * from jsonb_array_elements(p_lines) loop
    v_acc := l->>'account'; v_deb := coalesce((l->>'debit')::numeric, 0); v_cre := coalesce((l->>'credit')::numeric, 0);
    if v_acc is null or v_acc !~ '^[0-9]{2,8}$' then raise exception 'compte invalide'; end if;
    if left(v_acc, 2) in ('52','53','54','57','58') then raise exception 'compte de trésorerie % interdit en OD : utiliser la caisse du pôle', v_acc; end if;
    if v_deb < 0 or v_cre < 0 or (v_deb > 0) = (v_cre > 0) or v_deb <> trunc(v_deb) or v_cre <> trunc(v_cre) then raise exception 'ligne invalide : un montant entier, au débit ou au crédit'; end if;
    d := d + v_deb; c := c + v_cre;
    v_lines := v_lines || jsonb_build_object('account', v_acc, 'debit', v_deb, 'credit', v_cre, 'party_id', nullif(l->>'party_id', ''), 'pole', p_pole,
                 'project_id', case when p_pole = 'btp' then nullif(l->>'project_id', '') end, 'label', left(coalesce(nullif(trim(l->>'label'), ''), v_label), 200));
  end loop;
  if d <> c or d = 0 then raise exception 'écriture déséquilibrée (débit % / crédit %)', d, c; end if;
  if not public.gate_approval('depense_exceptionnelle', p_pole, 'pole_od', public.op_fingerprint(p_pole, p_date::text, v_label, coalesce(p_ref, ''), p_lines::text),
       'OD ' || p_pole || ' : ' || left(v_label, 120), d) then return null; end if;
  perform set_config('app.reason', left(v_label, 500), true);
  return public.acct_post(t, 'OD', p_date, v_label, nullif(trim(p_ref), ''), 'pole_od', null, v_lines);
end $$;

-- Écritures du pôle au format FEC (direction : rang 3). Extrait du pôle, pas le FEC légal de la société.
create function public.pole_fec(p_pole text, p_from date, p_to date, p_limit int default 20000)
returns table ("JournalCode" text, "JournalLib" text, "EcritureNum" text, "EcritureDate" text, "CompteNum" text, "CompteLib" text, "CompAuxNum" text, "CompAuxLib" text,
  "PieceRef" text, "PieceDate" text, "EcritureLib" text, "Debit" numeric, "Credit" numeric, "EcritureLet" text, "DateLet" text, "ValidDate" text, "Montantdevise" text, "Idevise" text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 3);
  return query
  select e.journal_code, j.label, e.number, to_char(e.entry_date, 'YYYYMMDD'), l.account, a.label, p.id::text, p.name,
         coalesce(e.ref, e.number), to_char(e.entry_date, 'YYYYMMDD'), coalesce(l.label, e.label), l.debit, l.credit,
         null::text, case when l.reconciled_at is not null then to_char(l.reconciled_at, 'YYYYMMDD') end, to_char(e.created_at, 'YYYYMMDD'), null::text, 'XOF'
  from public.acct_lines l
  join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
  join public.acct_journals j on j.tenant_id = e.tenant_id and j.code = e.journal_code
  join public.acct_accounts a on a.tenant_id = l.tenant_id and a.number = l.account
  left join public.parties p on p.id = l.party_id
  where l.tenant_id = public.auth_tenant() and e.entry_date between p_from and p_to
    and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole))
  order by e.entry_date, e.number, l.line_no limit least(greatest(p_limit, 1), 50000);
end $$;

revoke execute on function public.pole_od_post(text,date,text,text,jsonb), public.pole_fec(text,date,date,int) from public, anon;
grant execute on function public.pole_od_post(text,date,text,text,jsonb), public.pole_fec(text,date,date,int) to authenticated;
