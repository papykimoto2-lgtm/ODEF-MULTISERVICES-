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

insert into trp_vehicles(plate,name,kind,capacity_t,insurance_expiry,inspection_expiry) values ('2222 BB 02','V2','camion',5,'2099-01-01','2099-01-01');
select id as v2 from trp_vehicles where plate='2222 BB 02' \gset
-- 1. Plans et échéances
select trp_maint_plan_save(null,:'v1','Vidange',10000,180,500,15,current_date - 100,5000) as p1 \gset
update trp_vehicles set odometer_km = 14000 where id = :'v1';
select pg_temp.chk((select next_km from trp_maintenance_due where id = :'p1') = 15000 and (select remaining_km from trp_maintenance_due where id = :'p1') = 1000, 'échéance : prochaine à 15 000 km, 1 000 km restants');
select pg_temp.chk((select remaining_days from trp_maintenance_due where id = :'p1') = 80 and (select due_status from trp_maintenance_due where id = :'p1') = 'ok', 'échéance : 80 jours restants, statut ok');
update trp_vehicles set odometer_km = 14600 where id = :'v1';
select pg_temp.chk((select due_status from trp_maintenance_due where id = :'p1') = 'proche', 'échéance proche (≤ 500 km)');
update trp_vehicles set odometer_km = 15200 where id = :'v1';
select pg_temp.chk((select due_status from trp_maintenance_due where id = :'p1') = 'depasse', 'échéance dépassée (15 200 > 15 000)');
select pg_temp.chk((select overdue_plans from trp_fleet_availability where id = :'v1') = 1, 'disponibilité : plan dépassé signalé');
select pg_temp.fails(format($q$select trp_maint_plan_save(null,'%s','Sans période',null,null,500,15,current_date,1)$q$, :'v1'), 'plan sans périodicité refusé');
select pg_temp.fails(format($q$select trp_maint_plan_save(null,'%s','Km sans base',5000,null,500,15,null,null)$q$, :'v1'), 'plan au km sans dernier relevé refusé');
select pg_temp.fails(format($q$select trp_maint_plan_save(null,'%s','Futur',null,90,500,15,current_date + 3,null)$q$, :'v1'), 'date d''entretien future refusée');
select pg_temp.fails(format($q$select trp_maint_plan_save(null,'%s','vidange',10000,null,500,15,null,5000)$q$, :'v1'), 'doublon de plan (casse) refusé');
select pg_temp.fails(format($q$select trp_maint_plan_save(null,'%s','Freins',20000,null,500,15,null,5000)$q$, '00000000-0000-0000-0000-0000000000aa'), 'véhicule inconnu refusé');
-- 2. Ordres : ouverture
select pg_temp.fails(format($q$select trp_maint_order_open('%s','preventif','Vidange','x',null,current_date,current_date + 1)$q$, :'v1'), 'préventif sur période avec voyage planifié refusé');
select pg_temp.fails(format($q$select trp_maint_order_open('%s','preventif','Vidange','x',null,current_date + 5,current_date + 2)$q$, :'v1'), 'période inversée refusée');
select pg_temp.fails(format($q$select trp_maint_order_open('%s','autre','Vidange','x',null,current_date + 5,current_date + 6)$q$, :'v1'), 'nature inconnue refusée');
select pg_temp.fails(format($q$select trp_maint_order_open('%s','preventif','Vidange','x','%s',current_date + 5,current_date + 6)$q$, :'v2', :'p1'), 'plan d''un autre véhicule refusé');
select trp_maint_order_open(:'v1','preventif','Vidange 15 000 km','Vidange + filtres',:'p1',current_date + 10,current_date + 12,'Garage Plateau') as o1 \gset
select pg_temp.chk((select number from trp_maintenance_orders where id = :'o1') ~ '^MNT-[0-9]{2}-[0-9]{4}$', 'ordre numéroté MNT-AA-NNNN');
select pg_temp.fails(format($q$insert into trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values ('%s','%s',current_date + 11,'Abidjan','Man','Sacs',1000)$q$, :'v1', :'c'), 'voyage sur véhicule en maintenance prévue refusé');
insert into trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v1',:'c',current_date + 20,'Abidjan','Man','Sacs',1000);
select pg_temp.chk(true, 'voyage hors période de maintenance accepté');
-- 3. Droits
select pg_temp.u(3);
select pg_temp.chk((select count(*) from trp_maintenance_orders) = 1, 'lecteur : lecture des ordres');
select pg_temp.fails(format($q$select trp_maint_order_open('%s','correctif','Panne','x',null,current_date,current_date + 1)$q$, :'v1'), 'lecteur : pas d''ordre');
select pg_temp.fails(format($q$select trp_maint_order_start('%s')$q$, :'o1'), 'lecteur : pas de démarrage');
reset role; update profiles set data_scope = 'assigned' where id = '00000000-0000-0000-0000-000000000005'; set role authenticated;
select pg_temp.u(5);
select pg_temp.fails(format($q$select trp_maint_order_open('%s','preventif','Vidange','x',null,current_date + 30,current_date + 31)$q$, :'v1'), 'conducteur : préventif réservé aux responsables');
select pg_temp.fails(format($q$select trp_maint_order_open('%s','correctif','Panne','x',null,current_date,current_date + 1)$q$, :'v2'), 'conducteur : véhicule hors périmètre');
select trp_maint_order_open(:'v1','correctif','Fuite d''huile','Signalée par le conducteur',null,current_date,current_date + 1) as o2 \gset
select pg_temp.chk((select count(*) from trp_maintenance_orders where id = :'o2') = 1, 'conducteur : déclaration de panne (correctif)');
select pg_temp.fails(format($q$select trp_maint_order_start('%s')$q$, :'o2'), 'conducteur : pas de démarrage');
select pg_temp.fails(format($q$select trp_maint_plan_save(null,'%s','Pneus',null,90,500,15,current_date,null)$q$, :'v1'), 'conducteur : pas de plan');
select pg_temp.u(2);
-- 4. Démarrage, immobilisation
select trp_maint_order_start(:'o2');
select pg_temp.chk((select status from trp_vehicles where id = :'v1') = 'maintenance', 'démarrage : véhicule en maintenance');
select pg_temp.fails(format($q$select trp_start_trip('%s')$q$, :'t1'), 'voyage : véhicule en maintenance refusé');
select pg_temp.fails(format($q$select trp_set_vehicle_status('%s','disponible')$q$, :'v1'), 'statut disponible refusé tant qu''un ordre est en cours');
select pg_temp.fails(format($q$select trp_maint_order_start('%s')$q$, :'o2'), 'ordre déjà démarré : redémarrage refusé');
select pg_temp.chk((select count(*) from trp_fleet_availability where id = :'v1' and status = 'maintenance' and open_orders = 2) = 1, 'disponibilité : véhicule en maintenance, 2 ordres ouverts');
-- 5. Clôture
select pg_temp.fails(format($q$select trp_maint_order_close('%s',15100,20000,35000,'F-123',null)$q$, :'o2'), 'kilométrage inférieur au dernier relevé refusé');
select pg_temp.fails(format($q$select trp_maint_order_close('%s',15300,20000,35000,null,null)$q$, :'o2'), 'coût sans facture ni motif refusé');
select pg_temp.fails(format($q$select trp_maint_order_close('%s',15300,20000.5,35000,'F-123',null)$q$, :'o2'), 'coût décimal refusé');
select pg_temp.fails(format($q$select trp_maint_order_close('%s',15300,-1,0,'F-123',null)$q$, :'o1'), 'ordre non démarré : clôture refusée');
select trp_maint_order_close(:'o2',15300,20000,35000,'F-123',null);
select pg_temp.chk((select status from trp_maintenance_orders where id = :'o2') = 'termine' and (select status from trp_vehicles where id = :'v1') = 'disponible', 'clôture : ordre terminé, véhicule disponible');
select pg_temp.chk((select count(*) from trp_costs where maintenance_order_id = :'o2' and amount = 55000 and kind = 'reparation') = 1, 'clôture : un seul coût de 55 000 (réparation)');
select pg_temp.chk((select odometer_km from trp_vehicles where id = :'v1') = 15300, 'clôture : compteur du véhicule mis à jour');
select pg_temp.chk((select costs_total from trp_vehicle_view where id = :'v1') = 55000, 'coût véhicule cumulé = 55 000');
select pg_temp.fails(format($q$select trp_maint_order_close('%s',15400,1,1,'F-1',null)$q$, :'o2'), 'ordre terminé : reclôture refusée');
select pg_temp.fails(format($q$select trp_maint_order_cancel('%s','motif suffisant')$q$, :'o2'), 'ordre terminé : annulation refusée');
reset role;
select pg_temp.fails(format($q$update trp_maintenance_orders set title = 'modifié' where id = '%s'$q$, :'o2'), 'garde : ordre terminé immuable (même superutilisateur)');
select pg_temp.fails(format($q$delete from trp_maintenance_orders where id = '%s'$q$, :'o2'), 'garde : suppression interdite');
select pg_temp.fails(format($q$insert into trp_costs(tenant_id,vehicle_id,kind,amount,maintenance_order_id) values ('aaaaaaaa-0000-0000-0000-000000000001','%s','reparation',1000,'%s')$q$, :'v1', :'o2'), 'un ordre ne porte qu''un coût (anti double imputation)');
set role authenticated; select pg_temp.u(2);
-- 6. Plan préventif : remise à zéro de l'échéance
select trp_maint_order_start(:'o1');
select trp_maint_order_close(:'o1',15310,15000,10000,null,'facture en attente du garage');
select pg_temp.chk((select last_done_km from trp_maintenance_plans where id = :'p1') = 15310 and (select last_done_date from trp_maintenance_plans where id = :'p1') = current_date, 'préventif clôturé : plan remis à zéro (15 310 km, aujourd''hui)');
select pg_temp.chk((select due_status from trp_maintenance_due where id = :'p1') = 'ok' and (select next_km from trp_maintenance_due where id = :'p1') = 25310, 'échéance suivante à 25 310 km');
select pg_temp.chk((select count(*) from trp_costs where maintenance_order_id = :'o1' and kind = 'entretien' and amount = 25000) = 1, 'préventif : coût entretien 25 000');
-- 7. Véhicule en mission : pas de démarrage ; annulation motivée
select trp_start_trip(:'t1');
select trp_maint_order_open(:'v1','correctif','Panne pneu','x',null,current_date,current_date + 1) as o3 \gset
select pg_temp.fails(format($q$select trp_maint_order_start('%s')$q$, :'o3'), 'démarrage refusé : véhicule en mission');
select pg_temp.fails(format($q$select trp_maint_order_cancel('%s','non')$q$, :'o3'), 'annulation sans motif suffisant refusée');
select trp_maint_order_cancel(:'o3','Pneu réparé sur place par le conducteur');
select pg_temp.chk((select status from trp_maintenance_orders where id = :'o3') = 'annule' and (select status from trp_vehicles where id = :'v1') = 'en_mission', 'annulation motivée, véhicule inchangé (en mission)');
-- 8. Deux ordres en cours sur un même véhicule
select trp_maint_order_open(:'v2','correctif','Freins','x',null,current_date,current_date + 2) as oa \gset
select trp_maint_order_open(:'v2','correctif','Embrayage','x',null,current_date,current_date + 2) as ob \gset
select trp_maint_order_start(:'oa'); select trp_maint_order_start(:'ob');
select trp_maint_order_close(:'oa',null,0,0);
select pg_temp.chk((select status from trp_vehicles where id = :'v2') = 'maintenance', 'un ordre restant : le véhicule reste en maintenance');
select trp_maint_order_cancel(:'ob','Pièce indisponible, véhicule renvoyé');
select pg_temp.chk((select status from trp_vehicles where id = :'v2') = 'disponible', 'dernier ordre clos : véhicule de nouveau disponible');
-- 9. Disponibilité réelle
reset role; update trp_vehicles set insurance_expiry = current_date - 1 where id = :'v2'; set role authenticated; select pg_temp.u(2);
select pg_temp.chk((select effective_status from trp_fleet_availability where id = :'v2') = 'bloque_documents', 'véhicule disponible mais assurance expirée : bloqué (documents)');
select pg_temp.chk((select downtime_days_30 from trp_fleet_availability where id = :'v1') >= 1 and (select maint_cost_12m from trp_fleet_availability where id = :'v1') = 80000, 'immobilisation 30 j et coût de maintenance 12 mois (80 000)');
-- 10. Isolation et droits d'exécution
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_maintenance_orders) = 0 and (select count(*) from trp_maintenance_plans) = 0 and (select count(*) from trp_fleet_availability) = 0 and (select count(*) from trp_maintenance_due) = 0, 'isolation inter-tenants');
select pg_temp.fails(format($q$select trp_maint_order_open('%s','correctif','Panne','x',null,current_date,current_date + 1)$q$, :'v1'), 'autre tenant : véhicule introuvable');
reset role;
select pg_temp.chk(not has_function_privilege('authenticated','public.trp_maint_guard()','execute') and not has_function_privilege('anon','public.trp_maint_order_open(uuid,text,text,text,uuid,date,date,text)','execute')
  and not has_table_privilege('authenticated','public.trp_maintenance_orders','insert') and not has_table_privilege('anon','public.trp_fleet_availability','select'), 'droits : gardes internes et écritures directes fermées');
select pg_temp.chk((select count(*) from audit_log where entity = 'trp_maintenance_orders') >= 8, 'audit des ordres de maintenance');
