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
-- avant démarrage : pas de position
select pg_temp.fails(format($q$select trp_position_report('%s', 5.3, -4.0)$q$, :'t1'), 'position refusée : voyage non démarré');
select trp_start_trip(:'t1');
-- zones
select trp_geofence_save(null,'Entrepôt Yopougon','entrepot',5.3400,-4.0800,300) as g1 \gset
select pg_temp.fails($q$select trp_geofence_save(null,'Zone invalide','zone',95,-4.0,200)$q$, 'latitude invalide refusée');
select pg_temp.fails($q$select trp_geofence_save(null,'Zone rayon','zone',5.3,-4.0,5)$q$, 'rayon trop petit refusé');
-- positions : hors zone, puis dans zone, puis sortie
select pg_temp.chk(trp_position_report(:'t1', 5.4000, -4.1000, now() - interval '3 minutes', 'navigateur', 20, 40, 90), 'position navigateur enregistrée');
select pg_temp.chk(not (select verified from trp_positions order by at desc limit 1), 'position précise : jamais vérifiée par le client');
select pg_temp.chk(trp_position_report(:'t1', 5.3402, -4.0801, now() - interval '2 minutes', 'navigateur', 15), 'position dans la zone');
select pg_temp.chk((select count(*) from trp_trip_events where kind = 'geofence_entree' and geofence_id = :'g1') = 1, 'entrée de zone détectée');
select trp_position_report(:'t1', 5.3403, -4.0802, now() - interval '1 minute', 'navigateur', 15);
select pg_temp.chk((select count(*) from trp_trip_events where kind = 'geofence_entree') = 1, 'pas de doublon d''entrée');
select trp_position_report(:'t1', 5.4000, -4.1000, now(), 'navigateur', 15);
select pg_temp.chk((select count(*) from trp_trip_events where kind = 'geofence_sortie' and geofence_id = :'g1') = 1, 'sortie de zone détectée');
-- manuel / imprécis : jamais vérifié, pas de géofencing
select trp_position_report(:'t1', 5.3402, -4.0801, now() - interval '30 seconds', 'manuel');
select pg_temp.chk(not (select verified from trp_positions where source = 'manuel'), 'position manuelle non vérifiée');
select trp_position_report(:'t1', 5.3402, -4.0801, now() - interval '20 seconds', 'navigateur', 500);
select pg_temp.chk(not (select verified from trp_positions where accuracy_m = 500), 'navigateur imprécis (500 m) non vérifié');
select pg_temp.chk((select count(*) from trp_trip_events where kind = 'geofence_entree') = 1, 'position imprécise : pas de géofencing');
-- rejeu hors ligne
select pg_temp.chk(not trp_position_report(:'t1', 5.4000, -4.1000, (select at from trp_positions order by at limit 1), 'navigateur', 20), 'rejeu hors ligne ignoré (doublon)');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.4, -4.1, now() + interval '1 hour')$q$, :'t1'), 'horodatage futur refusé');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.4, -4.1, now() - interval '3 days')$q$, :'t1'), 'horodatage trop ancien refusé');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.4, -4.1, now(), 'satellite')$q$, :'t1'), 'source inconnue refusée');
-- événements
select trp_trip_event_add(:'t1','depart','Départ dépôt');
select pg_temp.fails(format($q$select trp_trip_event_add('%s','geofence_entree','x')$q$, :'t1'), 'événement géofence réservé au système');
select pg_temp.fails(format($q$select trp_trip_event_add('%s','incident')$q$, :'t1'), 'incident sans description refusé');
select trp_trip_event_add(:'t1','incident','Crevaison, remplacement en cours');
select pg_temp.chk((select open_incidents from trp_trip_follow where id = :'t1') = 1, 'incident ouvert compté');
select trp_trip_event_add(:'t1','incident_resolu','Roue changée');
select pg_temp.chk((select open_incidents from trp_trip_follow where id = :'t1') = 0, 'incident résolu');
select pg_temp.chk((select source from trp_trip_events where kind = 'depart') = 'manuel', 'événement sans coordonnées = manuel');
select pg_temp.fails(format($q$update trp_trip_events set note = 'x' where trip_id = '%s'$q$, :'t1'), 'journal non modifiable');
select pg_temp.fails(format($q$delete from trp_positions where trip_id = '%s'$q$, :'t1'), 'positions non supprimables');
delete from trp_trips where id = :'t1';
select pg_temp.chk((select count(*) from trp_trips where id = :'t1') = 1, 'voyage suivi non supprimable');
select pg_temp.fails(format($q$insert into trp_trip_events(trip_id,kind,at,source) values ('%s','note',now(),'manuel')$q$, :'t1'), 'insertion directe refusée');
-- alertes
select pg_temp.chk(not (select alert_no_signal from trp_trip_follow where id = :'t1'), 'signal récent : pas d''alerte');
-- livraison avec preuve
select pg_temp.fails(format($q$select trp_trip_event_add('%s','livraison')$q$, :'t1'), 'livraison sans preuve refusée');
select trp_trip_event_add(:'t1','livraison','Livré conforme', 'M. Koffi');
select pg_temp.chk((select receiver from trp_trip_events where kind = 'livraison') = 'M. Koffi', 'preuve de livraison : réceptionnaire');
-- isolation et rôles
select pg_temp.u(5);
select pg_temp.chk((select count(*) from trp_positions) > 0, 'conducteur du voyage voit ses positions');
select trp_position_report(:'t1', 5.41, -4.11, now(), 'navigateur', 20);
select pg_temp.u(3);
select pg_temp.chk((select count(*) from trp_positions) > 0, 'lecteur voit les positions (lecture)');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.4, -4.1)$q$, :'t1'), 'lecteur : pas d''écriture position');
select pg_temp.fails($q$select trp_geofence_save(null,'Zone L','zone',5.3,-4.0,200)$q$, 'lecteur : pas de création de zone');
select pg_temp.fails(format($q$select trp_trip_event_add('%s','note','x')$q$, :'t1'), 'lecteur : pas d''événement');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_positions) = 0 and (select count(*) from trp_trip_events) = 0 and (select count(*) from trp_geofences) = 0, 'isolation inter-tenants');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.4, -4.1)$q$, :'t1'), 'autre tenant : voyage introuvable');
select pg_temp.u(2);
select pg_temp.fails($q$select trp_set_signal_minutes(10)$q$, 'délai de signal réservé au rang 3');
select pg_temp.u(6);
select trp_set_signal_minutes(10);
select pg_temp.chk(trp_signal_minutes() = 10, 'délai de signal paramétré');
select pg_temp.fails($q$select trp_set_signal_minutes(2)$q$, 'délai de signal trop court refusé');
reset role;
select pg_temp.fails(format($q$delete from trp_trips where id = '%s'$q$, :'t1'), 'garde de suppression : voyage suivi (même superutilisateur)');
select pg_temp.chk(not has_function_privilege('anon','public.trp_position_report(uuid,numeric,numeric,timestamptz,text,numeric,numeric,integer)','execute') and not has_function_privilege('authenticated','public.trp_trip_actor(uuid,text[])','execute'), 'REVOKE anon / helper interne');
