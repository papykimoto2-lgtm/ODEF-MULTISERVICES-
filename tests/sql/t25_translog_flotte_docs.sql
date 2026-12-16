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
grant execute on function pg_temp.u(int), pg_temp.chk(boolean,text,text), pg_temp.fails(text,text) to authenticated;
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client Koffi','{client}');
set role authenticated;
select pg_temp.u(2);
insert into trp_vehicles(plate, name, kind, capacity_t, insurance_expiry, inspection_expiry, registration_expiry, permit_expiry, fleet_no, brand, model, year, ownership, volume_m3, axles, fuel_type, odometer_km, status)
  values ('1111 AA 01','Frigo 1','camion_frigorifique',6,'2099-01-01','2099-01-01',current_date + 10,'2099-01-01','P-01','Volvo','FH',2022,'loue',32,3,'diesel',120000,'reserve');
select id as v1 from trp_vehicles where plate='1111 AA 01' \gset
select pg_temp.chk((select kind from trp_vehicles where id = :'v1') = 'camion_frigorifique' and (select status from trp_vehicles where id = :'v1') = 'reserve', 'catégorie extensible, statut réservé');
select pg_temp.fails($q$insert into trp_vehicles(plate, kind, year) values ('2222 BB 01','camion',1900)$q$, 'année invalide refusée');
select pg_temp.chk((select docs_alert from trp_vehicle_view where id = :'v1'), 'alerte : carte grise à 10 jours (délai 30)');
select pg_temp.fails($q$select trp_set_alert_days(5)$q$, 'délai d''alerte réservé au rang 3');
select pg_temp.u(6);
select trp_set_alert_days(5);
select pg_temp.chk(not (select docs_alert from trp_vehicle_view where id = :'v1'), 'alerte désactivée avec délai 5 jours');
select pg_temp.fails($q$select trp_set_alert_days(0)$q$, 'délai 0 refusé');
select trp_set_alert_days(30);
select pg_temp.u(2);
select trp_set_vehicle_status(:'v1', 'immobilise');
select pg_temp.chk((select status from trp_vehicles where id = :'v1') = 'immobilise', 'véhicule immobilisé');
select trp_set_vehicle_status(:'v1', 'disponible');
select pg_temp.fails($q$select trp_set_vehicle_status((select id from trp_vehicles limit 1), 'en_transit')$q$, 'statut de mission non posable à la main');
-- conducteurs
insert into trp_drivers(name, crew_role, licence_categories, licence_expiry, medical_expiry) values ('Koné','conducteur','C, EC','2099-01-01','2099-01-01'),('Bamba','manutentionnaire',null,null,'2099-01-01'),('Diallo','convoyeur',null,null,'2020-01-01'),('Traoré','accompagnateur',null,null,'2099-01-01');
select id as d1 from trp_drivers where name='Koné' \gset
select id as d2 from trp_drivers where name='Bamba' \gset
select id as d3 from trp_drivers where name='Diallo' \gset
select id as d4 from trp_drivers where name='Traoré' \gset
select trp_driver_note_add(:'d1','evaluation','Ponctuel et prudent', 5::smallint);
select pg_temp.chk((select count(*) from trp_driver_notes where driver_id = :'d1') = 1, 'évaluation enregistrée');
select pg_temp.fails(format($q$select trp_driver_note_add('%s','evaluation','Sans note')$q$, :'d1'), 'évaluation sans note refusée');
select pg_temp.fails(format($q$insert into trp_driver_notes(driver_id, kind, note) values ('%s','incident','direct')$q$, :'d1'), 'note directe refusée');
-- voyage + équipage
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client Test','{client}');
reset role;
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client X','{client}') on conflict do nothing;
set role authenticated; select pg_temp.u(2);
select id as c from parties where name='Client X' \gset
insert into trp_trips(vehicle_id, driver_id, customer_id, trip_date, origin, destination, cargo, price) values (:'v1', :'d1', :'c', current_date, 'Abidjan', 'Bouaké', 'Poisson', 300000);
select id as t1 from trp_trips order by created_at desc limit 1 \gset
select pg_temp.chk((select number is not null from trp_trips where id = :'t1'), 'voyage créé');
select trp_crew_set(:'t1', :'d2', 'manutentionnaire');
select pg_temp.chk((select count(*) from trp_trip_crew where trip_id = :'t1') = 1, 'équipage : manutentionnaire affecté');
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','convoyeur')$q$, :'t1', :'d2'), 'doublon équipage refusé');
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','convoyeur')$q$, :'t1', :'d1'), 'conducteur déjà affecté au voyage');
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','convoyeur')$q$, :'t1', :'d3'), 'visite médicale expirée refusée');
insert into trp_vehicles(plate, name, kind, capacity_t, insurance_expiry, inspection_expiry) values ('3333 CC 01','Camion 2','camion',5,'2099-01-01','2099-01-01');
select id as v1b from trp_vehicles where plate='3333 CC 01' \gset
insert into trp_trips(vehicle_id, driver_id, customer_id, trip_date, origin, destination, cargo, price) values (:'v1b', null, :'c', current_date, 'Abidjan', 'Yamoussoukro', 'Légumes', 100000);
select id as t2 from trp_trips where destination = 'Yamoussoukro' \gset
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','manutentionnaire')$q$, :'t2', :'d2'), 'personne déjà affectée à cette date');
select trp_crew_set(:'t2', :'d4', 'accompagnateur');
select pg_temp.chk((select count(*) from trp_trip_crew where trip_id = :'t2') = 1, 'autre personne affectable');
-- documents
select trp_trip_doc_issue(:'t1', 'ordre_mission', '{"observation":"Chaîne du froid"}') as n1 \gset
select pg_temp.chk(:'n1' like 'OM-%-0001', 'ordre de mission numéroté OM-AA-0001', :'n1');
select pg_temp.chk((select payload->>'plate' = '1111 AA 01' and payload->>'driver' = 'Koné' and jsonb_array_length(payload->'crew') = 1 from trp_trip_docs where trip_id = :'t1'), 'instantané : véhicule, conducteur, équipage');
select pg_temp.chk(trp_trip_doc_issue(:'t1', 'bon_chargement') like 'BC-%-0001', 'bon de chargement numéroté');
select pg_temp.fails(format($q$select trp_trip_doc_issue('%s','bon_livraison')$q$, :'t1'), 'bon de livraison avant livraison refusé');
select pg_temp.fails(format($q$select trp_trip_doc_issue('%s','facture')$q$, :'t1'), 'type inconnu refusé');
select pg_temp.fails(format($q$select trp_trip_doc_issue('%s','controle_vehicule','[1]')$q$, :'t1'), 'données non objet refusées');
select pg_temp.fails(format($q$update trp_trip_docs set number = 'X' where trip_id = '%s'$q$, :'t1'), 'document non modifiable');
select pg_temp.fails($q$insert into trp_trip_docs(trip_id, kind, number) values ((select id from trp_trips limit 1),'rapport_mission','ZZ-1')$q$, 'insertion directe refusée');
select pg_temp.chk(trp_trip_doc_issue(:'t1', 'controle_vehicule', '{"pneus":"ok","freins":"ok"}') like 'CV-%', 'fiche de contrôle émise');
select trp_crew_remove((select id from trp_trip_crew where trip_id = :'t1' limit 1));
select pg_temp.chk((select count(*) from trp_trip_crew where trip_id = :'t1') = 0, 'équipage retiré');
-- audit : habilitations obligatoires, suppression, droits RPC
insert into trp_drivers(name, crew_role, licence_expiry, medical_expiry) values ('SansPermis','conducteur',null,'2099-01-01'),('SansVisite','manutentionnaire',null,null);
select id as d5 from trp_drivers where name='SansPermis' \gset
select id as d6 from trp_drivers where name='SansVisite' \gset
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','conducteur')$q$, :'t2', :'d5'), 'conducteur sans permis refusé');
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','manutentionnaire')$q$, :'t2', :'d6'), 'visite médicale absente refusée');
select pg_temp.fails(format($q$delete from trp_trips where id = '%s'$q$, :'t1'), 'voyage documenté non supprimable');
select pg_temp.chk((select count(*) from trp_trip_docs where trip_id = :'t1') = 3, 'documents conservés');
select pg_temp.chk(not has_function_privilege('anon', 'public.trp_set_vehicle_status(uuid,text)', 'execute') and not has_function_privilege('anon', 'public.trp_crew_set(uuid,uuid,text)', 'execute'), 'anon : pas d''exécution des RPC');
select pg_temp.u(3);
select pg_temp.fails(format($q$select trp_set_vehicle_status('%s','maintenance')$q$, :'v1'), 'lecteur : pas de changement de statut');
select pg_temp.u(2);
-- isolation et droits
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_trip_docs) = 0 and (select count(*) from trp_trip_crew) = 0 and (select count(*) from trp_driver_notes) = 0, 'isolation inter-tenants');
select pg_temp.u(3);
select pg_temp.chk((select count(*) from trp_trip_docs) = 3, 'lecteur voit les documents');
select pg_temp.fails(format($q$select trp_trip_doc_issue('%s','bordereau')$q$, :'t1'), 'lecteur : pas d''émission');
select pg_temp.fails(format($q$select trp_crew_set('%s','%s','convoyeur')$q$, :'t1', :'d4'), 'lecteur : pas d''affectation');
