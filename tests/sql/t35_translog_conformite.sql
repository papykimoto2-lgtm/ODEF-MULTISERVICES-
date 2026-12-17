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

reset role;
insert into user_modules values ('00000000-0000-0000-0000-000000000002','materiaux','write'),('00000000-0000-0000-0000-000000000003','materiaux','read'),('00000000-0000-0000-0000-000000000003','btp','read')
  on conflict do nothing;
insert into mat_products(tenant_id,ref,name,unit,sale_price,stock_qty) values ('aaaaaaaa-0000-0000-0000-000000000001','CIM','Ciment','sac',5000,500);
select id as pr from mat_products where ref = 'CIM' \gset
insert into btp_projects(tenant_id,name,site_address,budget) values ('aaaaaaaa-0000-0000-0000-000000000001','Villa Test','Cocody Riviera',10000000);
select id as bp from btp_projects where name = 'Villa Test' \gset
insert into btp_projects(tenant_id,name,budget) values ('aaaaaaaa-0000-0000-0000-000000000002','Chantier autre',1000);
select id as bpx from btp_projects where name = 'Chantier autre' \gset
set role authenticated; select pg_temp.u(2);
insert into trp_vehicles(plate,name,kind,capacity_t,insurance_expiry,inspection_expiry) values ('2222 BB 02','V2','camion',5,'2099-01-01','2099-01-01');
select id as v2 from trp_vehicles where plate='2222 BB 02' \gset
-- ============ J35 : conformité ============
select pg_temp.u(1);
select trp_axle_limit_set(5, 51000, 'Règlement à valider (test)');
select pg_temp.u(2);
select pg_temp.fails($q$select trp_axle_limit_set(3, 26000, 'x test')$q$, 'manager : limite légale réservée admin/owner');
reset role; update trp_vehicles set axles = 5, tare_kg = 14000, gvw_max_kg = 40000 where id = :'v1'; set role authenticated; select pg_temp.u(2);
select pg_temp.chk(trp_vehicle_limit(:'v1') = 40000, 'limite effective = min(PTAC, limite essieux)');
select pg_temp.chk((select limit_missing from trp_compliance_view where vehicle_id = :'v2'), 'véhicule sans limite signalé');
select trp_weigh(:'t1','chargement',38000,null,'PB-001','Pont Abidjan') as w1 \gset
select pg_temp.chk((select overload_kg = 0 and net_kg = 24000 and limit_kg = 40000 from trp_weighings where id = :'w1'), 'pesée conforme : net 24 000, pas de surcharge');
select pg_temp.fails(format($q$select trp_weigh('%s','chargement',38000,null,'PB-001',null)$q$, :'t1'), 'ticket de pesée en double refusé');
select pg_temp.fails(format($q$select trp_weigh('%s','chargement',10000,null,null,null)$q$, :'t1'), 'brut < tare refusé');
select pg_temp.fails($q$update trp_weighings set gross_kg = 1$q$, 'pesée immuable');
select trp_weigh(:'t1','pont_bascule',43500,null,'PB-002','Pont Bouaké') as w2 \gset
select pg_temp.chk((select overload_kg = 3500 from trp_weighings where id = :'w2') and (select count(*) = 1 from trp_incidents where weighing_id = :'w2' and kind = 'surcharge' and severity = 3), 'surcharge 3 500 kg : incident ouvert automatiquement');
select pg_temp.fails(format($q$select trp_start_trip('%s')$q$, :'t1'), 'départ refusé en surcharge');
select pg_temp.fails(format($q$select trp_overload_waive('%s','trop court')$q$, :'w2'), 'dérogation : manager refusé');
select pg_temp.u(1);
select pg_temp.fails(format($q$select trp_overload_waive('%s','court')$q$, :'w2'), 'dérogation : motif court refusé');
select pg_temp.fails(format($q$select trp_overload_waive('%s','Pesée de contrôle')$q$, :'w1'), 'dérogation sans surcharge refusée');
select trp_overload_waive(:'w2','Marchandise déchargée partiellement, contrôle autorisé');
select pg_temp.fails(format($q$select trp_overload_waive('%s','Deuxième dérogation tentée')$q$, :'w2'), 'dérogation unique');
select pg_temp.u(2);
select trp_start_trip(:'t1');
select pg_temp.chk((select status from trp_trips where id = :'t1') = 'en_cours', 'départ autorisé après dérogation');
-- pesée obligatoire
select pg_temp.u(1); select trp_set_compliance(true); select pg_temp.u(2);
insert into trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v2',:'c',current_date + 3,'Abidjan','Korhogo','Sacs',1000);
select id as t9 from trp_trips where destination = 'Korhogo' \gset
select pg_temp.fails(format($q$select trp_start_trip('%s')$q$, :'t9'), 'pesée obligatoire avant départ (paramètre)');
-- incidents
select trp_incident_open('panne', 2, 'Crevaison essieu avant', :'t1') as i1 \gset
select pg_temp.chk((select number like 'INC-%' and vehicle_id = :'v1' and status = 'ouvert' from trp_incidents where id = :'i1'), 'incident ouvert, véhicule/chauffeur hérités du voyage');
select pg_temp.fails($q$select trp_incident_open('panne', 9, 'gravité invalide')$q$, 'gravité invalide refusée');
select pg_temp.fails(format($q$select trp_incident_status('%s','clos','x')$q$, :'i1'), 'clôture sans motif refusée');
select trp_incident_status(:'i1','en_analyse'); select trp_incident_status(:'i1','clos','Pneu remplacé, véhicule reparti');
select pg_temp.chk((select status = 'clos' and closed_at is not null from trp_incidents where id = :'i1'), 'incident clos avec motif');
select pg_temp.fails(format($q$select trp_incident_status('%s','en_analyse')$q$, :'i1'), 'incident clos non modifiable');
select pg_temp.fails($q$update trp_incidents set status = 'ouvert'$q$, 'écriture directe incident refusée');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_incidents) = 0 and (select count(*) from trp_weighings) = 0, 'autre organisation : rien de visible');
select pg_temp.u(3);
select pg_temp.fails($q$select trp_incident_open('panne', 1, 'lecteur sans droit')$q$, 'lecteur : incident refusé');
select pg_temp.chk(not has_function_privilege('anon','public.trp_weigh(uuid,text,int,int,text,text)','execute') and not has_function_privilege('authenticated','public.trp_trip_compliance_guard()','execute'), 'exécution : anon refusé, garde non exposée');
reset role;
select pg_temp.chk((select count(*) = 0 from pg_tables where schemaname='public' and tablename like 'trp\_%' and not rowsecurity), 'RLS sur toutes les tables trp_*');
