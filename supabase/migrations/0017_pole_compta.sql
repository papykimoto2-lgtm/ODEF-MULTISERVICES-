-- J18 : états comptables du pôle (balance avec reports, grand livre par compte avec solde progressif).
-- Même périmètre que pole_ledger : lignes imputées au pôle ou passant par ses caisses. Lecture réservée aux responsables.

create function public.pole_trial_balance(p_pole text, p_from date, p_to date)
returns table (account text, label text, open_net numeric, debit numeric, credit numeric, close_net numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query
  with s as (
    select l.account, e.entry_date, l.debit, l.credit from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and e.entry_date <= p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts c where c.id = l.cash_account_id and c.pole = p_pole)))
  select s.account, a.label,
         coalesce(sum(s.debit - s.credit) filter (where s.entry_date < p_from), 0),
         coalesce(sum(s.debit) filter (where s.entry_date >= p_from), 0), coalesce(sum(s.credit) filter (where s.entry_date >= p_from), 0),
         coalesce(sum(s.debit - s.credit), 0)
  from s join public.acct_accounts a on a.tenant_id = public.auth_tenant() and a.number = s.account
  group by s.account, a.label order by s.account;
end $$;

create function public.pole_account_ledger(p_pole text, p_account text, p_from date, p_to date)
returns table (seq int, entry_date date, number text, journal_code text, label text, debit numeric, credit numeric, balance numeric)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.pole_check(p_pole, 'read', 2);
  return query
  with s as (
    select e.entry_date ed, e.number n, e.journal_code j, e.label lb, l.line_no ln, l.debit d, l.credit c from public.acct_lines l join public.acct_entries e on e.id = l.entry_id and e.tenant_id = l.tenant_id
    where l.tenant_id = public.auth_tenant() and l.account = p_account and e.entry_date <= p_to
      and (l.pole = p_pole or exists (select 1 from public.acct_cash_accounts cc where cc.id = l.cash_account_id and cc.pole = p_pole))),
  op as (select coalesce(sum(d - c), 0) b from s where ed < p_from),
  mv as (select ed, n, j, lb, d, c, row_number() over (order by ed, n, ln) rn from s where ed >= p_from)
  select 0, p_from, '—'::text, '—'::text, 'Report à nouveau'::text, greatest(op.b, 0), greatest(-op.b, 0), op.b from op
  union all
  select mv.rn::int, mv.ed, mv.n, mv.j, mv.lb, mv.d, mv.c, (select b from op) + sum(mv.d - mv.c) over (order by mv.rn) from mv
  order by 1;
end $$;

revoke execute on function public.pole_trial_balance(text,date,date), public.pole_account_ledger(text,text,date,date) from public, anon;
grant execute on function public.pole_trial_balance(text,date,date), public.pole_account_ledger(text,text,date,date) to authenticated;
