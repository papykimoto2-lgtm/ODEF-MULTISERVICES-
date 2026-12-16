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
insert into trp_vehicles(plate, name, capacity_t, insurance_expiry) values ('1234 AB 01','Benne 1',10,'2099-01-01'),('5678 CD 01','Plateau 2',2,'2099-01-01'),('9999 ZZ 01','Vieille',10,'2020-01-01');
select id as v1 from trp_vehicles where plate='1234 AB 01' \gset
select id as v2 from trp_vehicles where plate='5678 CD 01' \gset
select id as v3 from trp_vehicles where plate='9999 ZZ 01' \gset
insert into trp_drivers(name, licence_expiry, medical_expiry) values ('Kouassi','2099-01-01','2099-01-01'),('Yao','2020-01-01','2099-01-01');
select id as d1 from trp_drivers where name='Kouassi' \gset
select id as d2 from trp_drivers where name='Yao' \gset
select id as c from parties where name='Client Koffi' \gset
insert into trp_orders(customer_id, channel, shipper, consignee, cargo, qty, unit, weight_kg, urgency) values (:'c','telephone','Dépôt Yopougon','Chantier Cocody','Ciment',8,'t',8000,'urgente') returning id as o1 \gset
select pg_temp.chk((select number like 'CDT-%-0001' from trp_orders where id = :'o1'), 'commande numérotée CDT-AA-0001');
select pg_temp.fails($q$insert into trp_orders(customer_id, shipper, consignee, cargo, status) values ((select id from parties limit 1),'aa','bb','cc','confirme')$q$, 'insertion directe confirmée refusée');
select pg_temp.fails($q$insert into trp_orders(customer_id, shipper, consignee, cargo, price) values ((select id from parties limit 1),'aa','bb','cc',1000)$q$, 'prix direct refusé');
select pg_temp.fails($q$insert into trp_orders(shipper, consignee, cargo) values ('aa','bb','cc')$q$, 'client ou chantier obligatoire');
select pg_temp.fails(format($q$update trp_orders set price = 1 where id = '%s'$q$, :'o1'), 'prix non modifiable en direct');
insert into trp_order_stops(order_id, seq, kind, place) values (:'o1',1,'chargement','Dépôt Yopougon'),(:'o1',2,'livraison','Chantier Cocody A'),(:'o1',3,'livraison','Chantier Cocody B');
select pg_temp.chk((select count(*) from trp_order_stops where order_id = :'o1') = 3, 'multi-points chargement/livraison');
select pg_temp.fails(format($q$select trp_order_quote('%s',20,0,0,0,0,0,10)$q$, :'o1'), 'devis sans coût refusé');
select pg_temp.fails(format($q$select trp_order_quote('%s',20,1000,0,0,0,0,300)$q$, :'o1'), 'marge > 200 % refusée');
select pg_temp.chk(trp_order_quote(:'o1', 25, 40000, 5000, 10000, 0, 15000, 20) = 84000, 'devis : (40+5+10+15) k × 1,20 = 84 000');
select pg_temp.chk((select status from trp_orders where id = :'o1') = 'devis' and (select margin_est from trp_order_summary where id = :'o1') = 14000, 'devis chiffré, marge prévue 14 000');
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s','%s',current_date)$q$, :'o1', :'v1', :'d1'), 'planification avant confirmation refusée');
select pg_temp.fails(format($q$select trp_order_decide('%s','refuse')$q$, :'o1'), 'refus sans motif refusé');
select pg_temp.fails(format($q$select trp_order_decide('%s','refuse')$q$, :'o1'), 'refus sans motif refusé (bis)');
select trp_order_decide(:'o1','confirme','Client OK');
select pg_temp.chk((select status from trp_orders where id = :'o1') = 'confirme', 'commande confirmée');
select pg_temp.fails(format($q$insert into trp_order_stops(order_id, seq, kind, place) values ('%s',9,'livraison','Autre')$q$, :'o1'), 'points figés après confirmation');
select pg_temp.fails(format($q$update trp_orders set cargo = 'Autre' where id = '%s'$q$, :'o1'), 'commande confirmée non modifiable');
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s','%s',current_date)$q$, :'o1', :'v2', :'d1'), 'charge 8 t > capacité 2 t refusée');
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s','%s',current_date)$q$, :'o1', :'v3', :'d1'), 'assurance expirée refusée');
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s','%s',current_date)$q$, :'o1', :'v1', :'d2'), 'permis expiré refusé');
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s','%s',current_date, true)$q$, :'o1', :'v2', :'d1'), 'dérogation charge réservée au rang 3');
select trp_order_dispatch(:'o1', :'v1', :'d1', current_date) as t1 \gset
select pg_temp.chk((select status from trp_orders where id = :'o1') = 'planifie', 'commande planifiée');
select pg_temp.chk((select origin || '>' || destination || '>' || price from trp_trips where id = :'t1') = 'Dépôt Yopougon>Chantier Cocody B>84000', 'voyage : départ, dernière livraison, prix');
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s','%s',current_date)$q$, :'o1', :'v1', :'d1'), 'véhicule déjà affecté à cette date');
select pg_temp.fails(format($q$select trp_order_decide('%s','annule','Test')$q$, :'o1'), 'annulation avec voyage actif refusée');
select pg_temp.fails(format($q$select trp_order_close('%s')$q$, :'o1'), 'clôture sans voyage livré refusée');
select trp_start_trip(:'t1');
select trp_complete_trip(:'t1', 25, 40000, 5000);
select trp_order_close(:'o1');
select pg_temp.chk((select status from trp_orders where id = :'o1') = 'execute' and (select trips_done from trp_order_summary where id = :'o1') = 1, 'commande exécutée après livraison');
-- 2e commande : annulation / refus, voyage second à prix 0
insert into trp_orders(customer_id, shipper, consignee, cargo, weight_kg) values (:'c','A A','B B','Sable',1000) returning id as o2 \gset
select pg_temp.fails(format($q$select trp_order_decide('%s','confirme')$q$, :'o2'), 'confirmation sans devis refusée');
select trp_order_decide(:'o2','refuse','Prix trop élevé');
select pg_temp.chk((select status from trp_orders where id = :'o2') = 'refuse', 'demande refusée avec motif');
-- droits
select pg_temp.u(5);
select pg_temp.fails(format($q$select trp_order_dispatch('%s','%s',null,current_date)$q$, :'o1', :'v1'), 'rang insuffisant : pas de planification');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_orders) = 0 and (select count(*) from trp_order_summary) = 0, 'isolation inter-tenants');
select pg_temp.u(3);
select pg_temp.chk((select count(*) from trp_orders) = 2, 'lecteur voit les commandes');
select pg_temp.fails($q$insert into trp_orders(customer_id, shipper, consignee, cargo) values ((select id from parties limit 1),'aa','bb','cc')$q$, 'lecteur : pas de création');
