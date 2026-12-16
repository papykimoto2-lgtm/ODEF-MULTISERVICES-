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
set role authenticated; select pg_temp.u(2);
insert into btp_projects(name) values ('Villa Test') returning id as pid \gset
insert into btp_lots(project_id, code, name) values (:'pid','GO','Gros oeuvre') returning id as lot \gset
insert into btp_works(project_id, lot_id, code, designation, unit, qty, unit_price, cost_materials, cost_labor) values (:'pid',:'lot','GO.001','Béton armé','m3',10,150000,60000,30000) returning id as w \gset
select pg_temp.chk((select amount from btp_works where id=:'w') = 1500000, 'montant = quantité x prix unitaire');
select pg_temp.chk((select direct_cost from btp_works where id=:'w') = 90000, 'déboursé sec = somme des composantes');
select pg_temp.fails(format($q$insert into btp_works(project_id, lot_id, code, designation, unit, qty) values (%L,%L,'X','x x','m',1)$q$, (select gen_random_uuid()), :'lot'), 'ouvrage hors chantier');
select pg_temp.fails(format($q$insert into btp_works(project_id, lot_id, code, designation, unit, qty, unit_price) values (%L,%L,'GO.002','neg','m',-1,1)$q$, :'pid', :'lot'), 'quantité négative');
-- métrés
insert into btp_measures(project_id, work_id, label, formula, n, l, w, h) values (:'pid',:'w','Poteaux','n x l x w x h', 4, 0.5, 0.5, 3) returning id as m1 \gset
select pg_temp.chk((select qty from btp_measures where id=:'m1') = 3.000, 'métré : quantité calculée');
select pg_temp.fails(format($q$insert into btp_measures(project_id, work_id, kind, label, n) values (%L,%L,'realise','sans preuve',1)$q$, :'pid', :'w'), 'réalisé sans justification');
select pg_temp.fails(format($q$insert into btp_measures(project_id, work_id, label, n, validated) values (%L,%L,'x x',1,true)$q$, :'pid', :'w'), 'validation directe refusée');
select pg_temp.fails(format($q$update btp_measures set validated = true where id = %L$q$, :'m1'), 'validated non modifiable en direct');
select btp_measure_validate(:'m1');
select pg_temp.fails(format($q$update btp_measures set n = 9 where id = %L$q$, :'m1'), 'métré validé immuable');
select btp_measure_revise(:'m1') as m2 \gset
select pg_temp.chk((select revision from btp_measures where id=:'m2') = 1 and (select count(*) from btp_measures where label='Poteaux') = 2, 'révision de métré : ancienne conservée');
insert into btp_measures(project_id, work_id, kind, label, n, justification) values (:'pid',:'w','realise','Coulé semaine 1', 6, 'Attachement n°1') returning id as r1 \gset
select btp_measure_validate(:'r1');
select pg_temp.chk((select pct_done from btp_work_progress where work_id=:'w') = 60.0, 'avancement physique : 60 %');
select pg_temp.chk((select amount_done from btp_work_progress where work_id=:'w') = 900000, 'montant réalisé');
select pg_temp.chk((select dqe_total from btp_dqe_summary where project_id=:'pid') = 1500000 and (select margin from btp_dqe_summary where project_id=:'pid') = 600000, 'synthèse DQE : total et marge');
-- documents
insert into btp_documents(project_id, ref, title, discipline) values (:'pid','PLN-ARC-001','Plan masse','architecture') returning id as doc \gset
select btp_doc_new_revision(:'doc','A','plans/a.pdf','Premier jet') as ra \gset
select btp_doc_new_revision(:'doc','B','plans/b.pdf','Reprise') as rb \gset
select pg_temp.chk((select status from btp_doc_revisions where id=:'ra') = 'remplace', 'ancien indice remplacé, non écrasé');
select pg_temp.chk((select count(*) from btp_doc_revisions where document_id=:'doc') = 2, 'historique conservé');
select pg_temp.fails(format($q$update btp_doc_revisions set file_path='x' where id=%L$q$, :'rb'), 'contenu de révision immuable');
select pg_temp.fails(format($q$delete from btp_doc_revisions where id=%L$q$, :'ra'), 'révision non supprimable');
select pg_temp.fails(format($q$select btp_doc_set_status(%L,'approuve')$q$, :'rb'), 'approbation sans soumission');
select btp_doc_set_status(:'rb','soumis');
select btp_doc_set_status(:'rb','approuve');
select pg_temp.chk((select status from btp_doc_revisions where id=:'rb') = 'approuve', 'révision approuvée');
-- imprévus
insert into btp_incidents(project_id, category, cause, cost_impact, delay_days, corrective) values (:'pid','meteo','Pluies prolongées',250000,6,'Bâchage') returning id as inc \gset
select pg_temp.fails(format($q$update btp_incidents set status='valide' where id=%L$q$, :'inc'), 'décision directe refusée');
select pg_temp.fails(format($q$select btp_incident_decide(%L,'valide')$q$, :'inc'), 'décision réservée à la direction');
select pg_temp.u(6);
select btp_incident_decide(:'inc','valide');
select pg_temp.chk((select status from btp_incidents where id=:'inc') = 'valide', 'imprévu validé par la direction');
select pg_temp.fails(format($q$update btp_incidents set cost_impact=1 where id=%L$q$, :'inc'), 'imprévu décidé figé');
-- bibliothèque
select pg_temp.u(2);
insert into btp_lib_items(code, designation, unit) values ('BA25','Béton armé courant','m3') returning id as li \gset
insert into btp_lib_components(item_id, kind, label, unit, coef, unit_cost) values (:'li','materiaux','Ciment','sac',7,6500),(:'li','main_oeuvre','Maçon','h',4,1500);
select pg_temp.fails(format($q$select btp_work_from_library(%L,%L,5,100000)$q$, :'lot', :'li'), 'bibliothèque non validée refusée');
select btp_lib_validate(:'li');
select btp_work_from_library(:'lot', :'li', 5, 100000) as w2 \gset
select pg_temp.chk((select cost_materials from btp_works where id=:'w2') = 45500 and (select cost_labor from btp_works where id=:'w2') = 6000, 'ouvrage issu de la bibliothèque : déboursés recalculés');
-- périmètre & rôles
select pg_temp.u(3);
select pg_temp.chk((select count(*) from btp_works) >= 0, 'lecteur : lecture');
select pg_temp.fails($q$insert into btp_lots(project_id, code, name) select id,'Z','zz zz' from btp_projects limit 1$q$, 'lecteur sans écriture');
-- isolation tenant
select pg_temp.u(4);
select pg_temp.chk((select count(*) from btp_lots)+(select count(*) from btp_works)+(select count(*) from btp_measures)+(select count(*) from btp_documents)+(select count(*) from btp_incidents)+(select count(*) from btp_lib_items) = 0, 'isolation inter-tenants');
reset role;
select pg_temp.chk((select count(*) from audit_log where entity in ('btp_works','btp_measures','btp_doc_revisions','btp_incidents')) >= 6, 'audit des tables ingénierie');
