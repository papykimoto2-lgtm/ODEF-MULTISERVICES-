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
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client Y','{client}');
set role authenticated; select pg_temp.u(2);
select id as c from parties where name='Client Y' \gset
insert into trp_vehicles(plate,name,kind,capacity_t,insurance_expiry,inspection_expiry) values ('1111 AA 01','V1','camion',5,'2099-01-01','2099-01-01'),('2222 AA 01','V2','camion',5,'2099-01-01','2099-01-01');
select id as v1 from trp_vehicles where plate='1111 AA 01' \gset
select id as v2 from trp_vehicles where plate='2222 AA 01' \gset
insert into trp_drivers(name,crew_role,licence_expiry,medical_expiry) values ('Ok','conducteur','2099-01-01','2099-01-01'),('SansVisite','conducteur','2099-01-01',null),('SansPermis','conducteur',null,'2099-01-01'),('Autre','conducteur','2099-01-01','2099-01-01');
select id as d1 from trp_drivers where name='Ok' \gset
select id as d2 from trp_drivers where name='SansVisite' \gset
select id as d3 from trp_drivers where name='SansPermis' \gset
select id as d4 from trp_drivers where name='Autre' \gset
-- création directe : habilitations
select pg_temp.fails(format($q$insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values ('%s','%s','%s',current_date,'Abidjan','Bouake','Sacs',1)$q$, :'v1', :'d2', :'c'), 'visite médicale absente refusée (création)');
select pg_temp.fails(format($q$insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values ('%s','%s','%s',current_date,'Abidjan','Bouake','Sacs',1)$q$, :'v1', :'d3', :'c'), 'permis absent refusé (création)');
insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v1',:'d1',:'c',current_date,'Abidjan','Bouake','Sacs',1);
insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v1',:'d1',:'c',current_date+1,'Abidjan','Daloa','Sacs',1);
select id as t1 from trp_trips where destination='Bouake' \gset
select id as t2 from trp_trips where destination='Daloa' \gset
select pg_temp.chk((select count(*) from trp_trips) = 2, 'deux voyages à dates distinctes');
-- changement de date vers un conflit
select pg_temp.fails(format($q$update trp_trips set trip_date = current_date where id = '%s'$q$, :'t2'), 'décalage de date vers un conflit véhicule/chauffeur refusé');
select pg_temp.chk((select trip_date from trp_trips where id = :'t2') = current_date + 1, 'date inchangée après refus');
-- changement de chauffeur vers une personne non habilitée
select pg_temp.fails(format($q$update trp_trips set driver_id = '%s' where id = '%s'$q$, :'d2', :'t2'), 'changement vers chauffeur sans visite refusé');
-- changement de véhicule vers un véhicule occupé
insert into trp_trips(vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v2',:'d4',:'c',current_date+1,'Abidjan','Korhogo','Sacs',1);
select id as t3 from trp_trips where destination='Korhogo' \gset
select pg_temp.fails(format($q$update trp_trips set vehicle_id = '%s' where id = '%s'$q$, :'v2', :'t2'), 'véhicule déjà pris refusé');
-- date valide
update trp_trips set trip_date = current_date + 2 where id = :'t2';
select pg_temp.chk((select trip_date from trp_trips where id = :'t2') = current_date + 2, 'décalage vers date libre accepté');
-- équipage : décalage de date vers conflit d'équipage
select trp_crew_set(:'t2', :'d4', 'convoyeur');
select pg_temp.fails(format($q$update trp_trips set trip_date = current_date + 1 where id = '%s'$q$, :'t2'), 'décalage refusé : membre d''équipage déjà affecté ce jour');
-- annulation : n'est pas bloquée
select pg_temp.chk(true, 'fin de suite');
