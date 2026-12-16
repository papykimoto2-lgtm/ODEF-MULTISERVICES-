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
select pg_temp.chk((select count(*) from pole_trial_balance('btp', current_date-30, current_date)) = 3, 'balance : 3 comptes mouvementés');
select pg_temp.chk((select debit from pole_trial_balance('btp', current_date-30, current_date) where account='571') = 500000 and (select credit from pole_trial_balance('btp', current_date-30, current_date) where account='571') = 20000, 'balance : mouvements du compte 571');
select pg_temp.chk((select close_net from pole_trial_balance('btp', current_date-30, current_date) where account='571') = 480000, 'balance : solde de clôture');
select pg_temp.chk((select sum(debit) - sum(credit) from pole_trial_balance('btp', current_date-30, current_date)) = 0 and (select sum(close_net) from pole_trial_balance('btp', current_date-30, current_date)) = 0, 'balance équilibrée (débit = crédit, soldes = 0)');
select pg_temp.chk((select open_net from pole_trial_balance('btp', current_date+1, current_date+2) where account='571') = 480000 and (select debit from pole_trial_balance('btp', current_date+1, current_date+2) where account='571') = 0, 'report à nouveau sur période suivante');
select pg_temp.chk((select count(*) from pole_account_ledger('btp','571', current_date-30, current_date)) = 3, 'grand livre : report + 2 lignes');
select pg_temp.chk((select balance from pole_account_ledger('btp','571', current_date-30, current_date) order by seq desc limit 1) = 480000, 'grand livre : solde progressif');
select pg_temp.chk((select balance from pole_account_ledger('btp','571', current_date+1, current_date+2) where seq = 0) = 480000, 'grand livre : report calculé');
select pg_temp.chk((select count(*) from pole_account_ledger('btp','411', current_date-30, current_date)) = 1, 'compte sans mouvement : report seul');
select pg_temp.fails($q$select * from pole_trial_balance('transport', current_date-30, current_date)$q$, 'pôle sans module refusé');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from pole_trial_balance('btp', current_date-30, current_date)) = 0, 'isolation inter-tenants');
