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
-- ============ 1. Cohérence voyage / tournée / coûts ============
select trp_wh_save(null,'ABJ','Entrepôt','propre',null,null,null,null) as w1 \gset
select trp_wh_item_save(null,'CIM-50','Ciment','sac',null) as i1 \gset
select trp_wh_receive(:'w1',:'i1',100,'BR-1');
select trp_tour_create(:'t1',:'w1') as tour \gset
select trp_stop_add(:'tour','Boutique A','Cocody',null,null,null,null,('[{"item":"'||:'i1'||'","qty":20}]')::jsonb) as sa \gset
select trp_tour_load(:'tour');
select trp_start_trip(:'t1');
select pg_temp.fails(format($q$select trp_complete_trip('%s',100,0,0)$q$, :'t1'), 'voyage non terminable : tournée chargée non clôturée');
select pg_temp.fails(format($q$select trp_cancel_trip('%s')$q$, :'t1'), 'voyage non annulable : tournée chargée (stock sorti)');
select pg_temp.chk((select status from trp_trips where id = :'t1') = 'en_cours', 'voyage inchangé après refus');
select trp_tour_depart(:'tour');
select pg_temp.fails(format($q$select trp_complete_trip('%s',100,0,0)$q$, :'t1'), 'voyage non terminable : tournée en cours');
select trp_stop_deliver(:'sa', null, 'M. Koffi');
select trp_expense_save(null,:'v1',:'t1',current_date,'carburant',30000,40,null,false,'Total','T-1',null,null,null) as e1 \gset
select pg_temp.u(7); select trp_expense_review(:'e1','valide'); select pg_temp.u(2);
select pg_temp.chk((select fuel_cost from trp_trips where id = :'t1') = 30000, 'carburant du voyage = dépenses validées');
select trp_tour_close(:'tour');
select pg_temp.chk(trp_complete_trip(:'t1',120,1,2) like 'BLT-%', 'voyage terminé après clôture de la tournée');
select pg_temp.chk((select fuel_cost = 30000 and other_cost = 0 and km = 120 from trp_trips where id = :'t1'), 'p_fuel/p_other ignorés : coûts issus des dépenses validées', (select fuel_cost||'/'||other_cost from trp_trips where id = :'t1'));
-- annulation avec tournée préparée : tournée annulée en cascade
insert into trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v2',:'c',current_date + 1,'Abidjan','Daloa','Sacs',1000);
select id as t2 from trp_trips where destination='Daloa' \gset
select trp_tour_create(:'t2',:'w1') as tour2 \gset
select trp_cancel_trip(:'t2');
select pg_temp.chk((select status from trp_tours where id = :'tour2') = 'annulee' and (select status from trp_trips where id = :'t2') = 'annule', 'voyage annulé : tournée préparée annulée avec lui');
-- ============ 2. Matériaux → Transport ============
select mat_save_sale(jsonb_build_object('channel','livraison','customer_id',:'c','delivery_address','Zone 4, Abidjan','notes','Urgent'), jsonb_build_array(jsonb_build_object('product_id',:'pr','qty',40,'unit_price',5000))) as s1 \gset
select pg_temp.fails(format($q$select ops_sale_request_transport('%s')$q$, :'s1'), 'vente non confirmée : transport refusé');
select mat_confirm_sale(:'s1');
select ops_sale_request_transport(:'s1') as o1 \gset
select pg_temp.chk((select channel = 'pole' and status = 'demande' and source_type = 'mat_sale' and source_id = :'s1' and consignee = 'Zone 4, Abidjan' and number like 'CDT-%' and shipper = 'Pôle Matériaux' from trp_orders where id = :'o1'), 'ordre de transport créé depuis la vente');
select pg_temp.chk(ops_sale_request_transport(:'s1') = :'o1' and (select count(*) from trp_orders where source_id = :'s1') = 1, 'demande idempotente : un seul ordre');
select pg_temp.chk((select state = 'demandee' and order_number like 'CDT-%' from ops_sales_delivery(array[:'s1']::uuid[])), 'état de livraison : demandée');
select trp_order_quote(:'o1',15,5000,0,0,0,0,20);
select trp_order_decide(:'o1','confirme');
select pg_temp.chk((select state = 'confirmee' from ops_sales_delivery(array[:'s1']::uuid[])), 'état de livraison : confirmée');
select trp_order_dispatch(:'o1',:'v2',:'d1',current_date) as t3 \gset
select pg_temp.chk((select state = 'planifiee' and trips = 1 from ops_sales_delivery(array[:'s1']::uuid[])), 'état de livraison : planifiée (1 voyage)');
select trp_start_trip(:'t3');
select pg_temp.chk((select state = 'en_cours' from ops_sales_delivery(array[:'s1']::uuid[])), 'état de livraison : en cours');
select trp_complete_trip(:'t3',15,null,null);
select pg_temp.chk((select state = 'livree' and delivered_trips = 1 and last_delivered_at is not null from ops_sales_delivery(array[:'s1']::uuid[])), 'état de livraison : livrée');
-- refus puis nouvelle demande
select mat_save_sale(jsonb_build_object('channel','livraison','customer_id',:'c','delivery_address','Marcory'), jsonb_build_array(jsonb_build_object('product_id',:'pr','qty',10,'unit_price',5000))) as s2 \gset
select mat_confirm_sale(:'s2'); select ops_sale_request_transport(:'s2') as o2 \gset
select trp_order_decide(:'o2','refuse','Zone non desservie');
select pg_temp.chk((select state = 'refusee' from ops_sales_delivery(array[:'s2']::uuid[])), 'état de livraison : refusée');
select ops_sale_request_transport(:'s2') as o2b \gset
select pg_temp.chk(:'o2b' <> :'o2' and (select state = 'demandee' from ops_sales_delivery(array[:'s2']::uuid[])), 'nouvelle demande possible après refus');
-- comptoir, chantier interne
select mat_save_sale(jsonb_build_object('channel','comptoir','customer_id',:'c'), jsonb_build_array(jsonb_build_object('product_id',:'pr','qty',1,'unit_price',5000))) as s3 \gset
select mat_confirm_sale(:'s3');
select pg_temp.fails(format($q$select ops_sale_request_transport('%s')$q$, :'s3'), 'vente comptoir : pas de transport');
select mat_save_sale(jsonb_build_object('channel','chantier_interne','project_id',:'bp'), jsonb_build_array(jsonb_build_object('product_id',:'pr','qty',20,'unit_price',5000))) as s4 \gset
select mat_confirm_sale(:'s4'); select ops_sale_request_transport(:'s4') as o4 \gset
select pg_temp.chk((select consignee = 'Cocody Riviera' and project_id = :'bp' from trp_orders where id = :'o4'), 'chantier interne : adresse du chantier, ordre rattaché au chantier');
-- droits
select pg_temp.u(3);
select pg_temp.fails(format($q$select ops_sale_request_transport('%s')$q$, :'s4'), 'lecteur Matériaux : demande refusée');
select pg_temp.chk((select count(*) from ops_sales_delivery(array[:'s1',:'s2']::uuid[])) = 2, 'lecteur Matériaux : état de livraison lisible');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from ops_sales_delivery(array[:'s1']::uuid[])) = 0, 'autre organisation : aucune vente visible');
select pg_temp.fails(format($q$select ops_sale_request_transport('%s')$q$, :'s4'), 'autre organisation : demande refusée');
-- ============ 3. Consolidation chantier ============
select pg_temp.u(2);
insert into trp_trips(vehicle_id,project_id,trip_date,origin,destination,cargo,price) values (:'v2',:'bp',current_date,'Abidjan','Cocody Riviera','Sable',200000);
select id as t4 from trp_trips where destination = 'Cocody Riviera' \gset
select trp_start_trip(:'t4'); select trp_complete_trip(:'t4',12,null,null);
select pg_temp.u(1); select ops_project_poles(:'bp') as pp \gset
select pg_temp.chk((:'pp'::jsonb -> 'origins') @> '[{"origin":"Pôle transport","amount":200000}]'::jsonb, 'chantier : charge interne Pôle transport 200 000', :'pp');
select pg_temp.chk((:'pp'::jsonb #>> '{transport,delivered}')::int = 1 and (:'pp'::jsonb #>> '{transport,trips}')::int = 1 and (:'pp'::jsonb #>> '{materiaux,sales}')::int = 1 and (:'pp'::jsonb #>> '{transport_orders_open}')::int = 1, 'chantier : transport et matériaux consolidés', :'pp');
select pg_temp.chk((:'pp'::jsonb ->> 'spent')::numeric >= 200000 and (:'pp'::jsonb ->> 'budget')::numeric = 10000000, 'chantier : dépensé et budget');
select pg_temp.fails(format($q$select ops_project_poles('%s')$q$, :'bpx'), 'chantier d''une autre organisation introuvable');
reset role; delete from user_modules where user_id = '00000000-0000-0000-0000-000000000003' and module_code in ('transport','materiaux'); set role authenticated; select pg_temp.u(3);
select ops_project_poles(:'bp') as pp3 \gset
select pg_temp.chk(not (:'pp3'::jsonb ? 'transport') and not (:'pp3'::jsonb ? 'materiaux') and (:'pp3'::jsonb ? 'origins'), 'lecteur BTP seul : pas de blocs Transport ni Matériaux', :'pp3');
select pg_temp.u(4);
select pg_temp.fails(format($q$select ops_project_poles('%s')$q$, :'bp'), 'autre organisation : consolidation refusée');
reset role;
select pg_temp.chk(not has_function_privilege('anon','public.ops_project_poles(uuid)','execute') and not has_function_privilege('anon','public.ops_sale_request_transport(uuid)','execute') and not has_function_privilege('anon','public.ops_sales_delivery(uuid[])','execute'), 'droits : anon sans exécution');
select pg_temp.chk((select count(*) from trp_wh_balance_check) = 0, 'stock cohérent');
