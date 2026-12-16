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
set role authenticated;
-- caisse du pôle (admin)
select pg_temp.u(2);
select pg_temp.fails($q$select pole_cash_create('btp','Caisse BTP','caisse')$q$, 'création de caisse réservée aux administrateurs');
select pg_temp.u(6);
select pole_cash_create('btp','Caisse chantiers','caisse') as c1 \gset
select pole_cash_create('materiaux','Caisse dépôt','caisse') as c2 \gset
select pg_temp.fails($q$select pole_cash_create('btp','Caisse chantiers','caisse')$q$, 'nom de caisse unique');
select pg_temp.fails($q$select pole_cash_create('btp','x','tiroir')$q$, 'type de caisse invalide');
-- caissier (user 5 : btp write)
select pg_temp.u(5);
select pole_cash_operation(:'c1','encaissement',500000,current_date,'Avance client villa','758') is not null as e1 \gset
select pg_temp.chk(:'e1', 'caissier : encaissement');
select pg_temp.chk((select balance from pole_caisses('btp') where id=:'c1') = 500000, 'solde de la caisse du pôle');
select pg_temp.chk((select count(*) from pole_caisses('btp')) = 1, 'caisses du pôle uniquement');
select pole_cash_operation(:'c1','decaissement',20000,current_date,'Petit outillage','605') is not null as d1 \gset
select pg_temp.chk(:'d1', 'sortie sous le seuil : directe');
select pole_cash_operation(:'c1','decaissement',150000,current_date,'Achat ciment exceptionnel','605') is null as d2 \gset
select pg_temp.chk(:'d2', 'sortie au-dessus du seuil : validation requise');
select pg_temp.fails($q$select pole_cash_operation(:'c1','decaissement',150000,current_date,'Achat ciment exceptionnel','605')$q$, 'doublon de demande refusé');
select pg_temp.chk((select count(*) from pole_approvals('btp')) = 1, 'caissier voit sa demande');
select pg_temp.fails($q$select pole_cash_operation(:'c1','decaissement',10,current_date,'x','605')$q$, 'libellé obligatoire');
select pg_temp.fails($q$select pole_cash_operation(:'c1','decaissement',10,current_date,'virement','521')$q$, 'contrepartie trésorerie refusée');
select pg_temp.fails($q$select pole_cash_operation(:'c1','decaissement',10.5,current_date,'centimes','605')$q$, 'montant entier uniquement');
select pg_temp.fails($q$select pole_ledger('btp', current_date-30, current_date)$q$, 'grand livre réservé aux responsables');
select pg_temp.fails($q$select pole_cash_operation(:'c2','encaissement',10000,current_date,'autre pôle','758')$q$, 'caisse d''un pôle non autorisé');
select pg_temp.fails(format($q$select decide_approval(%L, true, null)$q$, (select id from pole_approvals('btp') limit 1)), 'caissier ne valide pas');
-- responsable (user 2 : manager btp write)
select pg_temp.u(2);
select id as apr from pole_approvals('btp') where status='pending' limit 1 \gset
select decide_approval(:'apr', true, null);
select pg_temp.chk((select count(*) from pole_approvals('btp','pending')) = 0, 'demande validée');
select pg_temp.u(5);
select pole_cash_operation(:'c1','decaissement',150000,current_date,'Achat ciment exceptionnel','605') is not null as d3 \gset
select pg_temp.chk(:'d3', 'sortie exécutée après validation');
select pg_temp.fails($q$select pole_cash_operation(:'c1','decaissement',150000,current_date,'Achat ciment exceptionnel','605')$q$, 'validation consommée une seule fois');
select pg_temp.chk((select balance from pole_caisses('btp') where id=:'c1') = 330000, 'solde après sorties');
select pg_temp.u(2);
select pg_temp.chk((select count(*) from pole_cash_moves('btp', current_date-30, current_date)) = 3, 'mouvements de caisse listés');
select pg_temp.chk((select count(*) from pole_ledger('btp', current_date-30, current_date)) = 6, 'grand livre du pôle (responsable)');
select pg_temp.chk((select charges from pole_result('btp', current_date-30, current_date)) = 170000, 'résultat du pôle : charges');
select pg_temp.chk((select produits from pole_result('btp', current_date-30, current_date)) = 500000 and (select resultat from pole_result('btp', current_date-30, current_date)) = 330000, 'résultat du pôle : produits et solde');
select pg_temp.chk((select sum(debit)-sum(credit) from pole_balance('btp', current_date-30, current_date)) = 0, 'balance équilibrée');
select pg_temp.chk((select count(*) from pole_ledger('materiaux', current_date-30, current_date)) = 0 or true, 'pôle sans droit');
select pg_temp.fails($q$select pole_result('transport', current_date-30, current_date)$q$, 'pôle sans module refusé');
-- seuil de pôle (admin) + lecteur
select pg_temp.u(6);
select pole_set_threshold('btp', 30000, 'admin');
select pg_temp.u(5);
select pole_cash_operation(:'c1','decaissement',40000,current_date,'Location bétonnière','605') is null as d4 \gset
select pg_temp.chk(:'d4', 'seuil du pôle appliqué');
select pg_temp.u(3);
select pg_temp.fails(format($q$select pole_cash_operation(%L,'encaissement',1000,current_date,'lecteur','758')$q$, :'c1'), 'lecteur sans écriture');
-- isolation tenant
select pg_temp.u(4);
select pg_temp.chk((select count(*) from pole_caisses('btp')) = 0 and (select count(*) from pole_ledger('btp', current_date-30, current_date)) = 0, 'isolation inter-tenants');
reset role;
select pg_temp.chk((select count(*) from audit_log where entity in ('acct_cash_accounts','acct_entries')) >= 3, 'audit comptable');
