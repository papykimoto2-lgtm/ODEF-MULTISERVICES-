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
select trp_geofence_save(null,'Entrepôt','entrepot',5.3400,-4.0800,300) as g1 \gset
-- 1. Le client ne peut jamais produire une position vérifiée
select pg_temp.chk(trp_position_report(:'t1', 5.4, -4.1, now(), 'navigateur', 5), 'navigateur précis enregistré');
select pg_temp.chk(not (select verified from trp_positions where source = 'navigateur'), 'navigateur précis : verified faux');
select trp_position_report(:'t1', 5.4001, -4.1001, now() - interval '1 minute', 'gps', 5);
select pg_temp.chk((select count(*) from trp_positions where source = 'navigateur') = 2 and not exists (select 1 from trp_positions where verified), 'alias gps -> navigateur, jamais vérifié');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.41, -4.11, now(), 'boitier', 5)$q$, :'t1'), 'source boitier refusée au client');
select pg_temp.fails(format($q$select trp_position_report('%s', 5.41, -4.11, now(), 'verifie', 5)$q$, :'t1'), 'source inconnue refusée');
select pg_temp.fails(format($q$insert into trp_positions(trip_id,vehicle_id,at,lat,lng,source,verified) values ('%s','%s',now(),5,-4,'navigateur',true)$q$, :'t1', :'v1'), 'insertion directe refusée (RLS/droits)');
-- 2. Géofencing indicatif : événement non vérifié, source navigateur
select trp_position_report(:'t1', 5.3402, -4.0801, now() - interval '30 seconds', 'navigateur', 10);
select pg_temp.chk((select count(*) from trp_trip_events where kind='geofence_entree' and source='navigateur' and not verified) = 1, 'entrée de zone indicative : navigateur, non vérifiée');
-- 3. Livraison : réceptionnaire obligatoire même avec note
select pg_temp.fails(format($q$select trp_trip_event_add('%s','livraison','Livré conforme sans nom')$q$, :'t1'), 'livraison avec note seule refusée');
select pg_temp.fails(format($q$select trp_trip_event_add('%s','livraison','Livré', 'ab')$q$, :'t1'), 'réceptionnaire trop court refusé');
select pg_temp.chk(trp_trip_event_add(:'t1','livraison','Livré', 'M. Koffi') is not null, 'livraison avec réceptionnaire acceptée');
select pg_temp.chk(not exists (select 1 from trp_trip_events where verified), 'aucun événement client vérifié');
select trp_trip_event_add(:'t1','note','position arrivée', null, now(), 5.3, -4.0, 5);
select pg_temp.chk((select source from trp_trip_events where kind='note') = 'navigateur' and not (select verified from trp_trip_events where kind='note'), 'événement avec coordonnées : navigateur non vérifié');
-- 4. Droits d'exécution
select pg_temp.chk(not has_function_privilege('authenticated','public.trp_position_ingest(uuid,numeric,numeric,timestamptz,numeric,numeric,integer)','execute')
  and not has_function_privilege('anon','public.trp_position_ingest(uuid,numeric,numeric,timestamptz,numeric,numeric,integer)','execute')
  and not has_function_privilege('authenticated','public.trp_geo_eval(uuid,uuid,numeric,numeric,timestamptz,text,boolean)','execute'), 'ingestion et géofencing internes inaccessibles aux clients');
select pg_temp.fails(format($q$select trp_position_ingest('%s', 5.5, -4.2, now(), 5)$q$, :'t1'), 'ingestion refusée au rôle authenticated');
reset role;
-- 5. Contraintes (même superutilisateur) : verified réservé à la source boitier
select pg_temp.fails(format($q$insert into trp_positions(tenant_id,trip_id,vehicle_id,at,lat,lng,source,verified) values ('aaaaaaaa-0000-0000-0000-000000000001','%s','%s',now(),5,-4,'navigateur',true)$q$, :'t1', :'v1'), 'contrainte : position navigateur ne peut être vérifiée');
select pg_temp.fails(format($q$insert into trp_trip_events(tenant_id,trip_id,kind,at,source,verified,note) values ('aaaaaaaa-0000-0000-0000-000000000001','%s','note',now(),'manuel',true,'x')$q$, :'t1'), 'contrainte : événement manuel ne peut être vérifié');
select pg_temp.fails(format($q$insert into trp_trip_events(tenant_id,trip_id,kind,at,source,note) values ('aaaaaaaa-0000-0000-0000-000000000001','%s','livraison',now(),'manuel','Livré sans nom')$q$, :'t1'), 'contrainte base : livraison sans réceptionnaire');
select pg_temp.fails(format($q$insert into trp_positions(tenant_id,trip_id,vehicle_id,at,lat,lng,source) values ('aaaaaaaa-0000-0000-0000-000000000001','%s','%s',now(),5,-4,'gps')$q$, :'t1', :'v1'), 'contrainte : source gps obsolète');
-- 6. Source de confiance (service_role / propriétaire uniquement)
select pg_temp.chk(trp_position_ingest(:'t1', 5.3500, -4.0900, now() - interval '20 seconds', 8), 'ingestion boîtier acceptée');
select pg_temp.chk((select verified and source = 'boitier' from trp_positions where source = 'boitier'), 'position boîtier : vérifiée');
select pg_temp.chk(not trp_position_ingest(:'t1', 5.3500, -4.0900, (select at from trp_positions where source='boitier'), 8), 'ingestion rejouée ignorée');
select trp_position_ingest(:'t1', 5.3401, -4.0801, now() - interval '10 seconds', 8);
select pg_temp.chk((select count(*) from trp_trip_events where kind='geofence_entree' and source='boitier' and verified) = 1, 'entrée de zone vérifiée par boîtier');
select pg_temp.fails(format($q$select trp_position_ingest('%s', 95, -4, now(), 5)$q$, :'t1'), 'ingestion : coordonnées invalides refusées');
select pg_temp.fails(format($q$select trp_position_ingest('%s', 5, -4, now() + interval '1 hour', 5)$q$, :'t1'), 'ingestion : horodatage futur refusé');
-- 7. Vue : le statut vérifié suit la dernière position
select pg_temp.chk((select last_pos_verified is not distinct from (select verified from trp_positions order by at desc limit 1) from trp_trip_follow where id = :'t1'), 'vue : statut du dernier signal fidèle à la position');
