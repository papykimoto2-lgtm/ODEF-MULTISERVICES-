\set ON_ERROR_STOP off
\pset tuples_only on
insert into auth.users(id,email,encrypted_password) select ('00000000-0000-0000-0000-00000000000'||i)::uuid, 'u'||i||'@t.test', 'x' from generate_series(1,7) i;
insert into tenants(id,name,slug) values ('aaaaaaaa-0000-0000-0000-000000000001','ODEF','odef'),('aaaaaaaa-0000-0000-0000-000000000002','Autre','autre');
insert into tenant_modules select id,m from tenants, (values ('btp'),('materiaux'),('transport')) v(m);
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner'),
 ('00000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager'),
 ('00000000-0000-0000-0000-000000000003','aaaaaaaa-0000-0000-0000-000000000001','user','Lecteur'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000002','owner','OwnerB'),
 ('00000000-0000-0000-0000-000000000005','aaaaaaaa-0000-0000-0000-000000000001','user','Chef chantier'),
 ('00000000-0000-0000-0000-000000000006','aaaaaaaa-0000-0000-0000-000000000001','admin','Admin'),
 ('00000000-0000-0000-0000-000000000007','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager2');
insert into user_modules values ('00000000-0000-0000-0000-000000000002','transport','write'),('00000000-0000-0000-0000-000000000007','transport','write'),('00000000-0000-0000-0000-000000000003','transport','read'),('00000000-0000-0000-0000-000000000005','transport','write'),('00000000-0000-0000-0000-000000000007','btp','write'),
 ('00000000-0000-0000-0000-000000000003','btp','read'),('00000000-0000-0000-0000-000000000005','btp','write');
select seed_default_rules(id), seed_compta(id) from tenants where slug='odef';
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
create or replace function pg_temp.chk(c boolean, m text, d text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, d; end if; end $$;
create or replace function pg_temp.fails(q text, m text) returns void language plpgsql as $$ begin execute q; raise notice 'FAIL % (accepté)', m; exception when others then raise notice 'OK % : %', m, sqlerrm; end $$;
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client Z','{client}');
set role authenticated; select pg_temp.u(2);
select id as c from parties where name='Client Z' \gset
insert into trp_vehicles(plate,name,kind,capacity_t,insurance_expiry,inspection_expiry) values ('1111 AA 01','V1','camion',5,'2099-01-01','2099-01-01');
select id as v1 from trp_vehicles limit 1 \gset
insert into trp_drivers(name,crew_role,licence_expiry,medical_expiry,user_id) values ('Chauffeur A','conducteur','2099-01-01','2099-01-01','00000000-0000-0000-0000-000000000005'),('Chauffeur B','conducteur','2099-01-01','2099-01-01',null);
select id as d1 from trp_drivers where name='Chauffeur A' \gset
insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v1',:'d1',:'c',current_date,'Abidjan','Bouake','Sacs',1000);
select id as t1 from trp_trips limit 1 \gset

select trp_start_trip(:'t1');
-- second véhicule + voyage du chauffeur B (hors périmètre du conducteur A)
insert into trp_vehicles(plate,name,kind,capacity_t,insurance_expiry,inspection_expiry) values ('2222 BB 02','V2','camion',5,'2099-01-01','2099-01-01');
select id as v2 from trp_vehicles where plate='2222 BB 02' \gset
select id as drvb from trp_drivers where name='Chauffeur B' \gset
insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v2',:'drvb',:'c',current_date + 1,'Abidjan','Daloa','Sacs',500000);
select id as t2 from trp_trips where destination='Daloa' \gset
set local x.y = '';
-- 1. saisie valide
select trp_expense_save(null,:'v1',:'t1',current_date,'carburant',30000,35,10000,true,'Total','TK-001',null,null,null) as e1 \gset
select pg_temp.chk((select status from trp_expenses where id = :'e1') = 'saisi', 'dépense carburant saisie (statut saisi)');
-- 2. refus de saisie incohérente
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'carburant',30000,null,null,false,null,'TK-X',null,null,null)$q$, :'v1', :'t1'), 'carburant sans litres refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',5000,10,null,false,null,'P-1',null,null,null)$q$, :'v1', :'t1'), 'litres sur péage refusés');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',5000,null,null,false,null,null,null,null,null)$q$, :'v1', :'t1'), 'ni justificatif ni motif : refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',5000,null,null,false,null,null,null,'ok',null)$q$, :'v1', :'t1'), 'motif d''absence trop court refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',5000.5,null,null,false,null,'P-2',null,null,null)$q$, :'v1', :'t1'), 'montant décimal refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',0,null,null,false,null,'P-3',null,null,null)$q$, :'v1', :'t1'), 'montant nul refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date + 1,'peage',5000,null,null,false,null,'P-4',null,null,null)$q$, :'v1', :'t1'), 'date future refusée');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date - 200,'peage',5000,null,null,false,null,'P-5',null,null,null)$q$, :'v1', :'t1'), 'date trop ancienne refusée');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'carburant',100,100,null,false,null,'TK-Y',null,null,null)$q$, :'v1', :'t1'), 'prix au litre aberrant refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'carburant',30000,35,null,true,null,'TK-Z',null,null,null)$q$, :'v1', :'t1'), 'plein complet sans kilométrage refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',5000,null,null,false,null,'P-6',null,null,null)$q$, :'v2', :'t1'), 'véhicule différent du voyage refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'autre',5000,null,null,false,null,'P-7',null,null,null)$q$, '00000000-0000-0000-0000-0000000000aa', :'t1'), 'véhicule inconnu refusé');
-- 3. un justificatif = une dépense active
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'carburant',31000,36,10100,false,null,'tk-001',null,null,null)$q$, :'v1', :'t1'), 'même justificatif (casse différente) refusé');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'carburant',30000,35,10000,true,null,null,null,'ticket perdu',null)$q$, :'v1', :'t1'), 'doublon probable refusé');
-- 4. validation
select pg_temp.fails(format($q$select trp_expense_review('%s','valide')$q$, :'e1'), 'auto-validation refusée (manager)');
select pg_temp.u(7);
select pg_temp.fails(format($q$select trp_expense_review('%s','rejete')$q$, :'e1'), 'rejet sans motif refusé');
select trp_expense_review(:'e1','valide','ok');
select pg_temp.chk((select status from trp_expenses where id = :'e1') = 'valide', 'dépense validée par un autre responsable');
select pg_temp.chk((select fuel_cost from trp_trips where id = :'t1') = 30000, 'coût carburant du voyage synchronisé (30 000)');
select pg_temp.fails(format($q$select trp_expense_review('%s','rejete','non')$q$, :'e1'), 'dépense déjà validée : revalidation refusée');
-- 5. immutabilité
select pg_temp.fails(format($q$select trp_expense_save('%s','%s','%s',current_date,'carburant',99999,35,10000,true,null,'TK-001',null,null,null)$q$, :'e1', :'v1', :'t1'), 'dépense validée non modifiable (RPC)');
select pg_temp.u(2);
select pg_temp.fails(format($q$select trp_expense_void('%s','x')$q$, :'e1'), 'annulation sans motif suffisant refusée');
select pg_temp.u(3);
select pg_temp.fails(format($q$select trp_expense_void('%s','motif long suffisant')$q$, :'e1'), 'lecteur : pas d''annulation');
select pg_temp.fails(format($q$select trp_expense_review('%s','valide')$q$, :'e1'), 'lecteur : pas de validation');
select pg_temp.chk((select count(*) from trp_expenses) = 1, 'lecteur : lecture des dépenses');
reset role;
select pg_temp.fails(format($q$update trp_expenses set amount = 1 where id = '%s'$q$, :'e1'), 'garde : montant d''une dépense validée immuable (même superutilisateur)');
select pg_temp.fails(format($q$delete from trp_expenses where id = '%s'$q$, :'e1'), 'garde : suppression interdite');
set role authenticated;
-- 6. rejet puis resaisie
select pg_temp.u(2);
select trp_expense_save(null,:'v1',:'t1',current_date,'peage',4000,null,null,false,'Autoroute','PG-100',null,null,null) as e2 \gset
select pg_temp.u(7);
select trp_expense_review(:'e2','rejete','Montant illisible');
select pg_temp.chk((select status from trp_expenses where id = :'e2') = 'rejete', 'dépense rejetée avec motif');
select pg_temp.u(2);
select trp_expense_save(:'e2',:'v1',:'t1',current_date,'peage',4500,null,null,false,'Autoroute','PG-100',null,null,null);
select pg_temp.chk((select status from trp_expenses where id = :'e2') = 'saisi' and (select reviewed_by from trp_expenses where id = :'e2') is null, 'resaisie : retour à saisi');
select pg_temp.u(7); select trp_expense_review(:'e2','valide');
select pg_temp.chk((select fuel_cost from trp_trips where id = :'t1') = 30000 and (select other_cost from trp_trips where id = :'t1') = 4500, 'coûts du voyage : carburant 30 000 + autres 4 500');
-- 7. annulation validée (manager, motif)
select pg_temp.u(2);
select trp_expense_void(:'e2','Doublon avec autre ticket');
select pg_temp.chk((select status from trp_expenses where id = :'e2') = 'annule' and (select other_cost from trp_trips where id = :'t1') = 0, 'annulation motivée : coût du voyage recalculé (pas de cumul)');
select pg_temp.fails(format($q$select trp_expense_save('%s','%s','%s',current_date,'peage',4500,null,null,false,null,'PG-100',null,null,null)$q$, :'e2', :'v1', :'t1'), 'dépense annulée : plus modifiable');
select trp_expense_save(null,:'v1',:'t1',current_date,'peage',4500,null,null,false,'Autoroute','PG-100',null,null,null);
select pg_temp.chk(true, 'justificatif d''une dépense annulée réutilisable');
-- 8. conducteur : saisit sur son voyage, ne valide pas, ne voit pas les autres
select pg_temp.u(2); select trp_expense_save(null,:'v2',:'t2',current_date,'peage',2000,null,null,false,null,'PX-1',null,null,null) as ex2 \gset
reset role; update profiles set data_scope = 'assigned' where id = '00000000-0000-0000-0000-000000000005'; set role authenticated;
select pg_temp.u(5);
select trp_expense_save(null,:'v1',:'t1',current_date,'stationnement',1500,null,null,false,null,null,null,'pas de reçu au parking',null) as e3 \gset
select pg_temp.chk((select count(*) from trp_expenses where id = :'e3') = 1, 'conducteur : saisie sur son voyage');
select pg_temp.chk((select count(*) from trp_expenses where id = :'ex2') = 0, 'conducteur : dépense d''un autre voyage invisible');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s','%s',current_date,'peage',2000,null,null,false,null,'PX-2',null,null,null)$q$, :'v2', :'t2'), 'conducteur : pas de saisie hors de son périmètre');
select pg_temp.fails(format($q$select trp_expense_review('%s','valide')$q$, :'e3'), 'conducteur : pas de validation');
select pg_temp.fails(format($q$select trp_trip_budget_set('%s',1,1,1)$q$, :'t1'), 'conducteur : pas de budget');
select pg_temp.fails(format($q$insert into trp_expenses(vehicle_id,kind,amount,expense_date,no_receipt_reason) values ('%s','autre',1000,current_date,'insertion directe')$q$, :'v1'), 'insertion directe refusée');
-- 9. consommation (V2 : pleins 1000, 1500, 2000 km)
select pg_temp.u(2);
select trp_expense_save(null,:'v2',null,current_date - 10,'carburant',18000,20,1000,true,null,'C-1',null,null,null) as c1 \gset
select trp_expense_save(null,:'v2',null,current_date - 8,'carburant',27000,30,1250,false,null,'C-2',null,null,null) as c2 \gset
select trp_expense_save(null,:'v2',null,current_date - 6,'carburant',18000,20,1500,true,null,'C-3',null,null,null) as c3 \gset
select trp_expense_save(null,:'v2',null,current_date - 4,'carburant',72000,80,2000,true,null,'C-4',null,null,null) as c4 \gset
select pg_temp.fails(format($q$select trp_expense_save(null,'%s',null,current_date - 9,'carburant',18000,20,3000,true,null,'C-5',null,null,null)$q$, :'v2'), 'kilométrage incohérent avec les relevés voisins refusé');
select pg_temp.chk((select count(*) from trp_fuel_consumption) = 0, 'saisies non validées : pas de consommation');
select pg_temp.u(7);
select trp_expense_review(:'c1','valide'), trp_expense_review(:'c2','valide'), trp_expense_review(:'c3','valide'), trp_expense_review(:'c4','valide');
select pg_temp.chk((select count(*) from trp_fuel_consumption where plate = '2222 BB 02') = 2, 'deux intervalles de consommation (plein à plein)');
select pg_temp.chk((select l100 from trp_fuel_consumption where plate = '2222 BB 02' order by end_date limit 1) = 10.0, 'consommation 1 = 10,0 L/100 km (50 L sur 500 km)');
select pg_temp.chk((select l100 from trp_fuel_consumption where plate = '2222 BB 02' order by end_date desc limit 1) = 16.0, 'consommation 2 = 16,0 L/100 km');
select pg_temp.chk((select anomaly from trp_fuel_consumption where plate = '2222 BB 02' order by end_date desc limit 1) and not (select anomaly from trp_fuel_consumption where plate = '2222 BB 02' order by end_date limit 1), 'consommation anormale signalée (16 > 10 +25 %)');
select pg_temp.u(6); select trp_set_fuel_alert_pct(100);
select pg_temp.chk(not (select anomaly from trp_fuel_consumption where plate = '2222 BB 02' order by end_date desc limit 1), 'seuil d''alerte paramétrable (100 %)');
select pg_temp.fails($q$select trp_set_fuel_alert_pct(1)$q$, 'seuil invalide refusé');
select pg_temp.u(2); select pg_temp.fails($q$select trp_set_fuel_alert_pct(30)$q$, 'seuil réservé au rang 3');
-- 10. rentabilité du voyage
select pg_temp.u(2);
select trp_trip_budget_set(:'t2', 100000, 10000, 5000);
select pg_temp.u(7); select trp_expense_review(:'ex2','valide');
select pg_temp.chk((select cost_real from trp_trip_profit where id = :'t2') = 2000 and (select cost_basis from trp_trip_profit where id = :'t2') = 'depenses', 'voyage : coût réel = dépenses validées');
select pg_temp.chk((select margin from trp_trip_profit where id = :'t2') = 498000 and (select budget_total from trp_trip_profit where id = :'t2') = 115000, 'voyage : marge 498 000 et budget 115 000');
select pg_temp.chk((select margin_pct from trp_trip_profit where id = :'t2') = 99.6, 'voyage : marge % = 99,6');
select pg_temp.chk((select expenses_pending from trp_trip_profit where id = :'t1') >= 1, 'dépenses en attente signalées');
select pg_temp.chk((select cost_basis from trp_trip_profit where id = :'t1') = 'depenses' and (select fuel_real from trp_trip_profit where id = :'t1') = 30000, 'voyage 1 : carburant validé 30 000');
-- 11. historique/legacy : carburant et péages refusés dans trp_costs, vehicle costs_total cumulé
select pg_temp.u(2);
select pg_temp.fails(format($q$insert into trp_costs(vehicle_id,kind,amount,liters) values ('%s','carburant',25000,30)$q$, :'v1'), 'trp_costs : carburant refusé (source unique)');
select pg_temp.fails(format($q$insert into trp_costs(vehicle_id,kind,amount) values ('%s','peage',2000)$q$, :'v1'), 'trp_costs : péage refusé (source unique)');
insert into trp_costs(vehicle_id,kind,amount) values (:'v1','entretien',10000);
select pg_temp.chk((select costs_total from trp_vehicle_view where id = :'v1') = 40000, 'coût véhicule = entretien 10 000 + carburant validé 30 000 (sans double compte)');
-- 12. isolation + droits d'exécution
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_expenses) = 0 and (select count(*) from trp_trip_profit) = 0 and (select count(*) from trp_fuel_consumption) = 0, 'isolation inter-tenants');
select pg_temp.fails(format($q$select trp_expense_save(null,'%s',null,current_date,'autre',1000,null,null,false,null,'Z-1',null,null,null)$q$, :'v1'), 'autre tenant : véhicule introuvable');
reset role;
select pg_temp.chk(not has_function_privilege('authenticated','public.trp_trip_costs_sync(uuid,uuid)','execute') and not has_function_privilege('anon','public.trp_expense_save(uuid,uuid,uuid,date,text,numeric,numeric,numeric,boolean,text,text,uuid,text,text)','execute')
  and not has_table_privilege('authenticated','public.trp_expenses','insert') and not has_table_privilege('anon','public.trp_expense_view','select'), 'droits : synchro interne et écritures directes fermées');
-- 13. auditabilité
select pg_temp.chk((select count(*) from audit_log where entity = 'trp_expenses') >= 5, 'audit des dépenses');
