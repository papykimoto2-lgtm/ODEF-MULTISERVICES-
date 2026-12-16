-- J13 — Couverture d'audit (révélée par le test t17).
-- 1) Les tables BTP utilisaient `btp_audit` (sans avant/après) : on les bascule sur `audit_row` (diff + motif).
-- 2) Tables jusque-là non auditées : phases, grand livre (écritures, journaux, exercices), mouvements de stock.
do $$
declare x record;
begin
  for x in select * from (values
    ('btp_projects','btp'),('btp_phases','btp'),('btp_expenses','btp'),('btp_quotes','btp'),('btp_situations','btp'),('btp_subcontracts','btp'),
    ('btp_sub_payments','btp'),('btp_reserves','btp'),('btp_site_log','btp'),
    ('acct_entries','compta'),('acct_years','compta'),('mat_movements','materiaux')) v(t, m)
  loop
    execute format('drop trigger if exists %I on public.%I', 'audit_' || x.t, x.t);
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_row(%L)', 'audit_' || x.t, x.t, x.m);
  end loop;
end $$;
drop function if exists public.btp_audit();
