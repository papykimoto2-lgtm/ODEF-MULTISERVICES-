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
-- ============ J36 : tarification contractuelle ============
select pg_temp.u(1);
select trp_fuel_price_set(current_date - 60, 700, 'Relevé station (test)');
select pg_temp.fails($q$select trp_fuel_price_set(current_date + 5, 700, 'futur test')$q$, 'indice carburant daté futur refusé');
select pg_temp.fails($q$select trp_fuel_price_set(current_date - 60, 710, 'doublon test')$q$, 'un indice par date');
select pg_temp.fails($q$update trp_fuel_prices set price = 1$q$, 'indice carburant immuable');
select pg_temp.u(2);
select pg_temp.fails($q$select trp_fuel_price_set(current_date - 1, 750, 'manager test')$q$, 'manager : indice réservé admin/owner');
select trp_contract_save(null, :'c', 'Contrat cadre Client Z', current_date - 30, current_date + 300, 700, 0.30) as k1 \gset
select pg_temp.fails(format($q$select trp_contract_activate('%s')$q$, :'k1'), 'manager : activation refusée');
select pg_temp.u(1);
select pg_temp.fails(format($q$select trp_contract_activate('%s')$q$, :'k1'), 'grille vide : activation refusée');
select pg_temp.u(2);
select trp_rate_save(:'k1', 'Abidjan', 'Bouake', 'tonne', 8000, 100000) as r1 \gset
select trp_rate_save(:'k1', null, 'Bouake', 'tonne', 9000, 0) as r2 \gset
select trp_rate_save(:'k1', 'Abidjan', 'Daloa', 'voyage', 250000, 0) as r3 \gset
select trp_rate_save(:'k1', 'Abidjan', 'San Pedro', 'tonne_km', 40, 0) as r4 \gset
select pg_temp.fails($q$select trp_rate_save(gen_random_uuid(), 'A', 'B', 'voyage', 1, 0)$q$, 'contrat inconnu refusé');
select pg_temp.fails(format($q$select trp_rate_save('%s','Abidjan','Man','voyage',0,0)$q$, :'k1'), 'prix nul refusé');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','Bouake',10,null)$q$, :'c'), 'contrat brouillon : pas de calcul');
select pg_temp.u(1);
select trp_contract_activate(:'k1') as num \gset
select pg_temp.chk(:'num' like 'CTT-%', 'contrat activé, numéro attribué');
select pg_temp.u(2);
select pg_temp.fails(format($q$select trp_rate_save('%s','A','B','voyage',100,0)$q$, :'k1'), 'contrat actif : grille verrouillée');
select pg_temp.fails(format($q$select trp_contract_save('%s','%s','Autre libellé',current_date,current_date + 10,null,0)$q$, :'k1', :'c'), 'contrat actif : non modifiable');
select pg_temp.fails($q$delete from trp_rate_lines$q$, 'écriture directe refusée');
-- carburant : 700 → 700, surcharge 0
select pg_temp.chk((trp_contract_quote(:'c','Abidjan','Bouake',20,null)->>'total')::numeric = 160000 and (trp_contract_quote(:'c','Abidjan','Bouake',20,null)->>'fuel_surcharge')::numeric = 0, 'tonne : 20 t × 8 000 = 160 000, indice stable');
select pg_temp.chk((trp_contract_quote(:'c','abidjan ','BOUAKE',5,null)->>'base')::numeric = 100000 and (trp_contract_quote(:'c','Abidjan','Bouake',5,null)->>'minimum_applied')::boolean, 'minimum de perception appliqué (5 t → 100 000), casse/espaces ignorés');
select pg_temp.chk((trp_contract_quote(:'c','Yamoussoukro','Bouake',10,null)->>'unit_price')::numeric = 9000, 'ligne joker (origine libre) utilisée');
select pg_temp.chk((trp_contract_quote(:'c','Abidjan','Daloa',null,null)->>'total')::numeric = 250000, 'forfait voyage');
select pg_temp.chk((trp_contract_quote(:'c','Abidjan','San Pedro',10,350)->>'total')::numeric = 140000, 'tonne-km : 10 t × 350 km × 40');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','San Pedro',10,null)$q$, :'c'), 'distance requise');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','Bouake',null,null)$q$, :'c'), 'tonnage requis');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','Man',10,null)$q$, :'c'), 'trajet sans ligne refusé');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','Bouake',10,null,current_date + 400)$q$, :'c'), 'hors période : refusé');
-- indexation carburant : +10 % de gasoil × 30 % = +3 %
select pg_temp.u(1); select trp_fuel_price_set(current_date - 1, 770, 'Relevé station (test)'); select pg_temp.u(2);
select pg_temp.chk((trp_contract_quote(:'c','Abidjan','Daloa',null,null)->>'fuel_surcharge')::numeric = 7500 and (trp_contract_quote(:'c','Abidjan','Daloa',null,null)->>'total')::numeric = 257500, 'indexation : +10 % gasoil × 30 % = +3 % (7 500)');
select pg_temp.chk((trp_contract_quote(:'c','Abidjan','Daloa',null,null,current_date - 30)->>'fuel_surcharge')::numeric = 0, 'indice appliqué à la date de transport');
-- chevauchement
select trp_contract_save(null, :'c', 'Contrat concurrent', current_date, current_date + 50, null, 0) as k2 \gset
select trp_rate_save(:'k2', 'Abidjan', 'Bouake', 'voyage', 1000, 0);
select pg_temp.u(1);
select pg_temp.fails(format($q$select trp_contract_activate('%s')$q$, :'k2'), 'chevauchement refusé');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_contracts) = 0 and (select count(*) from trp_rate_lines) = 0, 'autre organisation : rien de visible');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','Bouake',10,null)$q$, :'c'), 'autre organisation : calcul refusé');
-- commande
select pg_temp.u(2);
insert into trp_orders(customer_id,shipper,consignee,cargo,weight_kg) values (:'c','Abidjan','Bouake','Ciment',20000);
select id as oc from trp_orders where consignee = 'Bouake' \gset
select trp_order_price_from_contract(:'oc') is not null as ok \gset
select pg_temp.chk((select status = 'devis' and price = 164800 and contract_id = :'k1' and rate_line_id = :'r1' and (price_breakdown->>'total')::numeric = 164800 from trp_orders where id = :'oc'), 'commande chiffrée depuis le contrat (devis), traçabilité du contrat et de la ligne');
select pg_temp.fails($q$update trp_orders set price = 1$q$, 'prix de commande non modifiable à la main');
select trp_order_decide(:'oc','confirme');
select pg_temp.fails(format($q$select trp_order_price_from_contract('%s')$q$, :'oc'), 'commande confirmée : re-chiffrage refusé');
select pg_temp.u(1);
select trp_contract_close(:'k1', 'Fin de contrat');
select pg_temp.chk((select status = 'clos' from trp_contracts where id = :'k1'), 'contrat clos');
select pg_temp.fails(format($q$select trp_contract_quote('%s','Abidjan','Bouake',10,null)$q$, :'c'), 'contrat clos : plus de calcul');
select pg_temp.chk(not has_function_privilege('anon','public.trp_contract_quote(uuid,text,text,numeric,numeric,date,text)','execute') and not has_function_privilege('authenticated','public.trp_contract_lock()','execute') and not has_table_privilege('anon','public.trp_contract_view','select'), 'exécution : anon refusé, gardes non exposées');
reset role;
select pg_temp.chk((select count(*) = 0 from pg_tables where schemaname='public' and tablename like 'trp\_%' and not rowsecurity), 'RLS sur toutes les tables trp_*');
