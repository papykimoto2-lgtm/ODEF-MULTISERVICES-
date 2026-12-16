\set ON_ERROR_STOP off
\pset tuples_only on
insert into auth.users(id,email,encrypted_password) select ('00000000-0000-0000-0000-00000000000'||i)::uuid, 'u'||i||'@t.test', 'x' from generate_series(1,7) i;
insert into tenants(id,name,slug) values ('aaaaaaaa-0000-0000-0000-000000000001','ODEF','odef'),('aaaaaaaa-0000-0000-0000-000000000002','Autre','autre');
insert into tenant_modules select id,m from tenants, (values ('btp'),('materiaux')) v(m);
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner'),
 ('00000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager'),
 ('00000000-0000-0000-0000-000000000003','aaaaaaaa-0000-0000-0000-000000000001','user','Lecteur'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000002','owner','OwnerB'),
 ('00000000-0000-0000-0000-000000000005','aaaaaaaa-0000-0000-0000-000000000001','user','Chef chantier'),
 ('00000000-0000-0000-0000-000000000006','aaaaaaaa-0000-0000-0000-000000000001','admin','Admin'),
 ('00000000-0000-0000-0000-000000000007','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager2');
insert into user_modules values ('00000000-0000-0000-0000-000000000002','btp','write'),('00000000-0000-0000-0000-000000000007','btp','write'),
 ('00000000-0000-0000-0000-000000000003','btp','read'),('00000000-0000-0000-0000-000000000005','btp','write');
select seed_default_rules(id), seed_compta(id) from tenants where slug='odef';
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
create or replace function pg_temp.chk(c boolean, m text, d text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, d; end if; end $$;
create or replace function pg_temp.fails(q text, m text) returns void language plpgsql as $$ begin execute q; raise notice 'FAIL % (accepté)', m; exception when others then raise notice 'OK % : %', m, sqlerrm; end $$;
grant execute on function pg_temp.u(int), pg_temp.chk(boolean,text,text), pg_temp.fails(text,text) to authenticated;
set role authenticated; select pg_temp.u(6);
select pole_cash_create('btp','Caisse chantiers','caisse') as c1 \gset
select pg_temp.u(5);
select pole_cash_operation(:'c1','encaissement',500000,current_date,'Avance client','758') is not null as ok1 \gset
select pole_cash_operation(:'c1','decaissement',20000,current_date,'Outillage','605') is not null as ok2 \gset
select pg_temp.chk(:'ok1' and :'ok2', 'écritures de caisse passées');
select pg_temp.fails($q$select * from pole_trial_balance('btp', current_date-30, current_date)$q$, 'balance réservée aux responsables');
select pg_temp.fails($q$select * from pole_account_ledger('btp','571', current_date-30, current_date)$q$, 'grand livre réservé aux responsables');
select pg_temp.u(2);
select pole_od_post('btp', current_date, 'Régularisation charges', 'OD-1', '[{"account":"605","debit":30000},{"account":"622","credit":30000}]'::jsonb) is not null as ok \gset
select pg_temp.chk(:'ok', 'OD passée par un responsable');
select pg_temp.chk((select count(*) from acct_entries where journal_code='OD' and source_type='pole_od') = 1, 'journal OD');
select pg_temp.chk((select sum(debit)-sum(credit) from acct_lines l join acct_entries e on e.id=l.entry_id where e.journal_code='OD') = 0, 'OD équilibrée');
select pg_temp.chk((select bool_and(pole='btp') from acct_lines l join acct_entries e on e.id=l.entry_id where e.journal_code='OD'), 'imputation forcée au pôle');
select pg_temp.fails($q$select pole_od_post('btp', current_date, 'Déséquilibre', null, '[{"account":"605","debit":30000},{"account":"622","credit":20000}]'::jsonb)$q$, 'OD déséquilibrée refusée');
select pg_temp.fails($q$select pole_od_post('btp', current_date, 'Trésorerie', null, '[{"account":"571","debit":30000},{"account":"622","credit":30000}]'::jsonb)$q$, 'compte de trésorerie refusé');
select pg_temp.fails($q$select pole_od_post('btp', current_date, 'Une ligne', null, '[{"account":"605","debit":30000}]'::jsonb)$q$, 'écriture à une ligne refusée');
select pg_temp.fails($q$select pole_od_post('btp', current_date, 'Compte absent', null, '[{"account":"999999","debit":10},{"account":"622","credit":10}]'::jsonb)$q$, 'compte inexistant refusé');
select pg_temp.fails($q$select pole_od_post('btp', current_date, 'Tiers manquant', null, '[{"account":"411","debit":10},{"account":"622","credit":10}]'::jsonb)$q$, 'tiers obligatoire sur 411');
select pg_temp.fails($q$select pole_od_post('transport', current_date, 'Autre pôle', null, '[{"account":"605","debit":10},{"account":"622","credit":10}]'::jsonb)$q$, 'pôle sans module refusé');
select pg_temp.u(3);
select pg_temp.fails($q$select pole_od_post('btp', current_date, 'Lecteur', null, '[{"account":"605","debit":10},{"account":"622","credit":10}]'::jsonb)$q$, 'lecteur refusé');
select pg_temp.u(2);
select pole_od_post('btp', current_date, 'Grosse OD', null, '[{"account":"605","debit":2000000},{"account":"622","credit":2000000}]'::jsonb) is null as held \gset
select pg_temp.chk(:'held', 'OD élevée : validation demandée, pas d''écriture');
select pg_temp.chk((select count(*) from acct_entries where journal_code='OD') = 1, 'aucune écriture avant validation');
select pg_temp.fails($q$select * from pole_fec('btp', current_date-30, current_date)$q$, 'FEC réservé à la direction');
select pg_temp.u(1);
select pg_temp.chk((select count(*) from pole_fec('btp', current_date-30, current_date) where "JournalCode"='OD') = 2, 'FEC : lignes de l''OD');
select pg_temp.chk((select sum("Debit")-sum("Credit") from pole_fec('btp', current_date-30, current_date)) = 0, 'FEC équilibré');
select pg_temp.chk((select "JournalLib" from pole_fec('btp', current_date-30, current_date) where "JournalCode"='OD' limit 1) is not null, 'FEC : code journal');
select pg_temp.chk((select count(*) from pole_fec('btp', current_date+1, current_date+2)) = 0, 'FEC : période vide');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from pole_fec('btp', current_date-30, current_date)) = 0, 'isolation inter-tenants');
