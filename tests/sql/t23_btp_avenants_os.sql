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
select pg_temp.u(2);
insert into btp_lib_items(code, designation, unit) values ('BET-B25','Béton dosé à 350 kg/m³','m³') returning id as it \gset
select pg_temp.u(6);
insert into btp_projects(name, client_name, status, budget, start_date, end_date) values ('Villa A','Client','devis',0,'2026-01-01','2026-06-30') returning id as p \gset
select btp_set_contract(:'p', 10000000);
select pg_temp.u(2);
insert into btp_amendments(project_id, title, reason, amount_delta, days_delta) values (:'p','Terrasse supplémentaire','Demande client',50000,10) returning id as a1 \gset
select pg_temp.chk((select number from btp_amendments where id = :'a1') = 1, 'avenant n°1 numéroté');
select pg_temp.fails($q$insert into btp_amendments(project_id, title, status) values ('$$ || :'p' || $$','x y z','approuve')$q$, 'insertion directe approuvée refusée');
select pg_temp.fails(format($q$update btp_amendments set status='approuve' where id='%s'$q$, :'a1'), 'statut non modifiable en direct');
select pg_temp.fails(format($q$select btp_amend_decide('%s', true)$q$, :'a1'), 'décision avant soumission refusée');
select pg_temp.fails(format($q$select btp_amend_decide('%s', true)$q$, :'a1'), 'décision manager refusée (rang 3)');
select btp_amend_submit(:'a1');
select pg_temp.chk((select status from btp_amendments where id = :'a1') = 'soumis', 'avenant soumis');
update btp_amendments set amount_delta = 1 where id = :'a1';
delete from btp_amendments where id = :'a1';
select pg_temp.chk((select amount_delta from btp_amendments where id = :'a1') = 50000, 'soumis non modifiable ni supprimable (RLS)');
select pg_temp.fails(format($q$select btp_amend_decide('%s', true)$q$, :'a1'), 'manager ne décide pas');
select pg_temp.u(6);
select pg_temp.chk(btp_amend_decide(:'a1', true, 'OK client') = 'approuve', 'avenant < seuil approuvé');
select pg_temp.chk((select contract_amount from btp_projects where id = :'p') = 10050000, 'marché révisé +50 000');
select pg_temp.chk((select end_date from btp_projects where id = :'p') = '2026-07-10', 'délai révisé +10 j');
select pg_temp.fails(format($q$select btp_amend_decide('%s', true)$q$, :'a1'), 'double décision refusée');
-- plus-value au-dessus du seuil : validation requise
select pg_temp.u(2);
insert into btp_amendments(project_id, title, amount_delta) values (:'p','Extension R+1',2000000) returning id as a2 \gset
select btp_amend_submit(:'a2');
select pg_temp.u(6);
select pg_temp.chk(btp_amend_decide(:'a2', true) = 'en_attente', 'grosse plus-value : en attente de validation');
select pg_temp.chk((select contract_amount from btp_projects where id = :'p') = 10050000, 'marché inchangé en attente');
select pg_temp.u(1);
select decide_approval(id, true, null) from approvals where status='pending' and kind='depense_exceptionnelle';
select pg_temp.u(6);
select pg_temp.chk(btp_amend_decide(:'a2', true) = 'approuve', 'approuvé après validation');
select pg_temp.chk((select contract_amount from btp_projects where id = :'p') = 12050000, 'marché 12 050 000');
-- refus : motif obligatoire ; moins-value excessive
select pg_temp.u(2);
insert into btp_amendments(project_id, title, amount_delta) values (:'p','Suppression lot',-99999999) returning id as a3 \gset
select btp_amend_submit(:'a3');
select pg_temp.u(6);
select pg_temp.fails(format($q$select btp_amend_decide('%s', true)$q$, :'a3'), 'moins-value > marché refusée');
select pg_temp.fails(format($q$select btp_amend_decide('%s', false, '')$q$, :'a3'), 'refus sans motif refusé');
select pg_temp.chk(btp_amend_decide(:'a3', false, 'Hors périmètre') = 'refuse', 'avenant refusé');
-- OS
select pg_temp.u(5);
select pg_temp.fails(format($q$select btp_os_issue('%s','demarrage',current_date,'Démarrage des travaux')$q$, :'p'), 'chef de chantier ne délivre pas d''OS');
select pg_temp.u(2);
select btp_os_issue(:'p','demarrage','2026-02-01','Démarrage des travaux') as o1 \gset
select pg_temp.chk((select number from btp_service_orders where id = :'o1') = 1 and (select status from btp_projects where id = :'p') = 'en_cours', 'OS n°1 : chantier en cours');
select pg_temp.fails(format($q$select btp_os_issue('%s','demarrage',current_date,'Doublon')$q$, :'p'), 'second démarrage refusé');
select pg_temp.fails(format($q$select btp_os_issue('%s','modification',current_date,'Sans avenant')$q$, :'p'), 'modification sans avenant refusée');
select pg_temp.fails(format($q$select btp_os_issue('%s','modification',current_date,'Avenant refusé','%s')$q$, :'p', :'a3'), 'avenant refusé inutilisable');
select pg_temp.chk(btp_os_issue(:'p','modification',current_date,'Terrasse supplémentaire', :'a1') is not null, 'OS modification sur avenant approuvé');
select pg_temp.fails($q$insert into btp_service_orders(project_id, kind, description) values ('$q$ || :'p' || $q$','autre','direct')$q$, 'insertion OS directe refusée');
select pg_temp.fails(format($q$update btp_service_orders set description='x y z' where id='%s'$q$, :'o1'), 'OS non modifiable');
select pg_temp.fails(format($q$delete from btp_service_orders where id='%s'$q$, :'o1'), 'OS non supprimable');
select btp_os_issue(:'p','arret',current_date,'Intempéries') ;
select pg_temp.chk((select status from btp_projects where id = :'p') = 'suspendu', 'arrêt : chantier suspendu');
select pg_temp.fails(format($q$select btp_os_issue('%s','arret',current_date,'Encore')$q$, :'p'), 'arrêt sur chantier suspendu refusé');
select btp_os_issue(:'p','reprise',current_date,'Reprise');
select pg_temp.chk((select status from btp_projects where id = :'p') = 'en_cours', 'reprise : chantier en cours');
select btp_os_notify(:'o1', current_date);
select pg_temp.chk((select notified_on from btp_service_orders where id = :'o1') is not null, 'accusé de réception');
select pg_temp.fails(format($q$select btp_os_notify('%s')$q$, :'o1'), 'double accusé refusé');
-- DPGF
insert into btp_lots(project_id, code, name) values (:'p','01','Gros œuvre') returning id as l \gset
insert into btp_works(project_id, lot_id, code, designation, unit, qty, unit_price) values (:'p', :'l', '01.001','Béton','m³',10,150000);
select pg_temp.chk((select sum(amount) from btp_dpgf where project_id = :'p') = 1500000, 'DPGF : total ouvrages');
-- isolation et lecture seule
select pg_temp.u(4);
select pg_temp.chk((select count(*) from btp_amendments) = 0 and (select count(*) from btp_service_orders) = 0 and (select count(*) from btp_dpgf) = 0, 'isolation inter-tenants');
select pg_temp.u(3);
select pg_temp.chk((select count(*) from btp_amendments) = 3, 'lecteur voit les avenants');
select pg_temp.fails(format($q$select btp_os_issue('%s','autre',current_date,'Lecteur')$q$, :'p'), 'lecteur : pas d''OS');
select pg_temp.fails(format($q$select btp_amend_submit('%s')$q$, :'a1'), 'lecteur : pas de soumission');
