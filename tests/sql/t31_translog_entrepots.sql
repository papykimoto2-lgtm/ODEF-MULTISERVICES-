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
insert into trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v2',:'c',current_date + 1,'Abidjan','Daloa','Sacs',1000),(:'v2',:'c',current_date + 2,'Abidjan','Man','Sacs',1000);
select id as t2 from trp_trips where destination='Daloa' \gset
select id as t3 from trp_trips where destination='Man' \gset
-- 1. Entrepôts et articles
select trp_wh_save(null,'abj','Entrepôt Abidjan','propre','Abidjan','Zone 4',5.30,-4.00) as w1 \gset
select pg_temp.chk((select code from trp_warehouses where id = :'w1') = 'ABJ', 'entrepôt créé (code en majuscules)');
select trp_wh_save(null,'BKE','Entrepôt Bouaké','loue','Bouaké',null,null,null) as w2 \gset
select pg_temp.fails($q$select trp_wh_save(null,'ABJ','Doublon','propre',null,null,null,null)$q$, 'code d''entrepôt en double refusé');
select pg_temp.fails($q$select trp_wh_save(null,'XXX','Sans lng','propre',null,null,5.3,null)$q$, 'latitude sans longitude refusée');
select pg_temp.fails($q$select trp_wh_save(null,'YYY','Type inconnu','espace',null,null,null,null)$q$, 'type d''entrepôt inconnu refusé');
select trp_wh_item_save(null,'CIM-50','Ciment 50 kg','sac',:'c') as i1 \gset
select pg_temp.fails($q$select trp_wh_item_save(null,'cim-50','Doublon','sac',null)$q$, 'référence d''article en double (casse) refusée');
-- 2. Réception, inventaire, transfert
select pg_temp.fails(format($q$select trp_wh_receive('%s','%s',100,null)$q$, :'w1', :'i1'), 'réception sans document refusée');
select pg_temp.fails(format($q$select trp_wh_receive('%s','%s',0,'BR-1')$q$, :'w1', :'i1'), 'quantité nulle refusée');
select pg_temp.chk(trp_wh_receive(:'w1',:'i1',100,'BR-001') = 100, 'réception de 100 sacs');
select pg_temp.fails(format($q$select trp_wh_adjust('%s','%s',90,'non')$q$, :'w1', :'i1'), 'inventaire sans motif suffisant refusé');
select pg_temp.fails(format($q$select trp_wh_adjust('%s','%s',100,'comptage identique')$q$, :'w1', :'i1'), 'inventaire sans écart refusé');
select pg_temp.chk(trp_wh_adjust(:'w1',:'i1',90,'Comptage physique : 10 sacs détériorés') = 90, 'inventaire : écart de -10');
select trp_wh_transfer(:'w1',:'w2',:'i1',30) as tr1 \gset
select pg_temp.chk((select qty from trp_wh_stock_view where warehouse_code='ABJ') = 60 and (select qty from trp_wh_stock_view where warehouse_code='BKE') = 30, 'transfert : 60 à Abidjan, 30 à Bouaké');
select pg_temp.chk((select count(*) from trp_wh_moves where ref_id = :'tr1') = 2, 'transfert : deux mouvements liés');
select pg_temp.fails(format($q$select trp_wh_transfer('%s','%s','%s',1000)$q$, :'w1', :'w2', :'i1'), 'transfert : stock insuffisant refusé');
select pg_temp.fails(format($q$select trp_wh_transfer('%s','%s','%s',1)$q$, :'w1', :'w1', :'i1'), 'transfert : même entrepôt refusé');
select pg_temp.fails(format($q$select trp_wh_save('%s','ABJ','Entrepôt Abidjan','propre',null,null,null,null,false)$q$, :'w1'), 'entrepôt non vide : désactivation refusée');
select pg_temp.chk((select count(*) from trp_wh_balance_check) = 0, 'intégrité : stock = somme du registre');
-- 3. Droits
select pg_temp.u(3);
select pg_temp.chk((select count(*) from trp_warehouses) = 2 and (select count(*) from trp_wh_stock) = 2, 'lecteur : lecture entrepôts et stock');
select pg_temp.fails(format($q$select trp_wh_receive('%s','%s',1,'BR-X')$q$, :'w1', :'i1'), 'lecteur : pas de réception');
select pg_temp.fails($q$select trp_wh_save(null,'LEC','Lecteur','propre',null,null,null,null)$q$, 'lecteur : pas de création d''entrepôt');
reset role; update profiles set data_scope = 'assigned' where id = '00000000-0000-0000-0000-000000000005'; set role authenticated;
select pg_temp.u(5);
select pg_temp.chk((select count(*) from trp_wh_stock) = 0 and (select count(*) from trp_wh_moves) = 0 and (select count(*) from trp_warehouses) = 2, 'conducteur : pas de stock, entrepôts visibles');
select pg_temp.fails(format($q$select trp_wh_adjust('%s','%s',1,'tentative conducteur')$q$, :'w1', :'i1'), 'conducteur : pas d''inventaire');
select pg_temp.u(2);
-- 4. Tournée : préparation
select trp_tour_create(:'t1',:'w1') as tour \gset
select pg_temp.fails(format($q$select trp_tour_create('%s','%s')$q$, :'t1', :'w1'), 'une seule tournée par voyage');
select pg_temp.fails(format($q$select trp_stop_add('%s','Client X','Cocody',null,null,null,null,'[]'::jsonb)$q$, :'tour'), 'arrêt sans ligne refusé');
select pg_temp.fails(format($q$select trp_stop_add('%s','Client X','Cocody',null,null,'10:00','09:00',('[{"item":"%s","qty":5}]')::jsonb)$q$, :'tour', :'i1'), 'fenêtre horaire inversée refusée');
select pg_temp.fails(format($q$select trp_stop_add('%s','Client X','Cocody',null,null,null,null,('[{"item":"%s","qty":0}]')::jsonb)$q$, :'tour', :'i1'), 'quantité nulle refusée');
select pg_temp.fails(format($q$select trp_stop_add('%s','Client X','Cocody',null,null,null,null,('[{"item":"%s","qty":5},{"item":"%s","qty":6}]')::jsonb)$q$, :'tour', :'i1', :'i1'), 'article en double sur un arrêt refusé');
select pg_temp.fails(format($q$select trp_stop_add('%s','Client X','Cocody',null,null,null,null,('[{"item":"00000000-0000-0000-0000-0000000000aa","qty":5}]')::jsonb)$q$, :'tour'), 'article inconnu refusé');
select pg_temp.chk((select count(*) from trp_stops) = 0, 'arrêts refusés : aucun enregistré (atomicité)');
select trp_stop_add(:'tour','Boutique A','Cocody',5.35,-4.00,'08:00','12:00',('[{"item":"'||:'i1'||'","qty":20}]')::jsonb) as sa \gset
select trp_stop_add(:'tour','Boutique B','Yopougon',null,null,null,null,('[{"item":"'||:'i1'||'","qty":25}]')::jsonb) as sb \gset
select trp_stop_add(:'tour','Chantier C','Marcory',null,null,null,null,('[{"item":"'||:'i1'||'","qty":10}]')::jsonb) as sc \gset
select pg_temp.chk((select array_agg(seq order by seq) from trp_stops) = array[1,2,3], 'arrêts numérotés 1, 2, 3');
-- 5. Chargement
select pg_temp.fails(format($q$select trp_tour_depart('%s')$q$, :'tour'), 'départ avant chargement refusé');
select trp_tour_load(:'tour');
select pg_temp.chk((select qty from trp_wh_stock_view where warehouse_code='ABJ') = 5 and (select status from trp_tours where id = :'tour') = 'chargee', 'chargement : 55 sacs sortis (stock 5), tournée chargée');
select pg_temp.fails(format($q$select trp_tour_load('%s')$q$, :'tour'), 'double chargement refusé');
select pg_temp.fails(format($q$select trp_stop_add('%s','Tardif','Plateau',null,null,null,null,('[{"item":"%s","qty":1}]')::jsonb)$q$, :'tour', :'i1'), 'ajout d''arrêt après chargement refusé');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',null,'M. Koffi')$q$, :'sa'), 'livraison avant départ refusée');
-- 6. Départ, livraisons, échecs
select trp_start_trip(:'t1');
select pg_temp.u(3); select pg_temp.fails(format($q$select trp_tour_depart('%s')$q$, :'tour'), 'lecteur : pas de départ'); select pg_temp.u(5);
select trp_tour_depart(:'tour');
select pg_temp.chk((select status from trp_tours where id = :'tour') = 'en_cours', 'conducteur : départ de la tournée');
select pg_temp.chk((select count(*) from trp_stops) = 3, 'conducteur : voit les arrêts de sa tournée');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',null,'  ')$q$, :'sa'), 'livraison sans réceptionnaire refusée');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',('[{"item":"%s","qty":21}]')::jsonb,'M. Koffi')$q$, :'sa', :'i1'), 'quantité livrée > prévue refusée');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',('[{"item":"%s","qty":0}]')::jsonb,'M. Koffi')$q$, :'sc', :'i1'), 'aucune quantité livrée : refusé');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',('[{"item":"00000000-0000-0000-0000-0000000000aa","qty":1}]')::jsonb,'M. Koffi')$q$, :'sa'), 'article hors arrêt refusé');
select trp_stop_deliver(:'sa',('[{"item":"'||:'i1'||'","qty":15}]')::jsonb,'M. Koffi','Palette abîmée, 5 refusés');
select pg_temp.chk((select status from trp_stops where id = :'sa') = 'livre' and (select qty_delivered from trp_stop_lines where stop_id = :'sa') = 15, 'livraison partielle : 15 sur 20');
select pg_temp.chk((select count(*) from trp_trip_events where kind = 'livraison' and receiver = 'M. Koffi') = 1, 'preuve de livraison inscrite au journal de mission');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',null,'M. Koffi')$q$, :'sa'), 'arrêt déjà livré : relivraison refusée');
select pg_temp.fails(format($q$select trp_stop_fail('%s','autre')$q$, :'sb'), 'échec « autre » sans précision refusé');
select pg_temp.fails(format($q$select trp_stop_fail('%s','inconnu','x')$q$, :'sb'), 'motif d''échec inconnu refusé');
select trp_stop_fail(:'sb','absent','Personne sur place');
select pg_temp.chk((select status from trp_stops where id = :'sb') = 'echec' and (select count(*) from trp_trip_events where kind = 'incident') = 1, 'échec : arrêt figé et incident au journal');
select pg_temp.fails(format($q$select trp_stop_deliver('%s',null,'M. Diallo')$q$, :'sb'), 'arrêt en échec : livraison refusée (nouvelle tournée requise)');
select pg_temp.fails(format($q$select trp_tour_close('%s')$q$, :'tour'), 'conducteur : pas de clôture');
select pg_temp.u(2);
select pg_temp.fails(format($q$select trp_tour_close('%s')$q$, :'tour'), 'clôture avec arrêt restant refusée');
select pg_temp.fails(format($q$select trp_tour_cancel('%s','motif suffisant')$q$, :'tour'), 'annulation refusée : des arrêts sont traités');
select pg_temp.u(5); select trp_stop_deliver(:'sc',null,'Chef de chantier Yao'); select pg_temp.u(2);
-- 7. Clôture et rapprochement
select trp_tour_close(:'tour');
select pg_temp.chk((select status from trp_tours where id = :'tour') = 'terminee' and (select qty from trp_wh_stock_view where warehouse_code='ABJ') = 35, 'clôture : retour de 30 sacs (stock 35)');
select pg_temp.chk((select planned_qty = delivered_qty + returned_qty and planned_qty = 55 and delivered_qty = 25 and returned_qty = 30 from trp_tour_summary where id = :'tour'), 'rapprochement : prévu 55 = livré 25 + retourné 30');
select pg_temp.chk((select delivered_stops = 2 and failed_stops = 1 and pending_stops = 0 from trp_tour_summary where id = :'tour'), 'tournée : 2 livrés, 1 échec');
select pg_temp.chk((select count(*) from trp_wh_balance_check) = 0, 'intégrité : stock = registre après tournée');
select pg_temp.fails(format($q$select trp_tour_close('%s')$q$, :'tour'), 'tournée terminée : reclôture refusée');
reset role;
select pg_temp.fails(format($q$update trp_tours set status = 'en_cours' where id = '%s'$q$, :'tour'), 'garde : tournée terminée immuable');
select pg_temp.fails(format($q$update trp_stops set status = 'a_livrer' where id = '%s'$q$, :'sb'), 'garde : arrêt en échec figé');
select pg_temp.fails(format($q$update trp_stop_lines set qty_delivered = 20 where stop_id = '%s'$q$, :'sa'), 'garde : ligne d''un arrêt figé');
select pg_temp.fails(format($q$update trp_wh_moves set qty = 1 where ref_id = '%s'$q$, :'tour'), 'garde : registre de stock immuable');
select pg_temp.fails(format($q$delete from trp_wh_moves where ref_id = '%s'$q$, :'tour'), 'garde : suppression du registre interdite');
select pg_temp.fails(format($q$delete from trp_tours where id = '%s'$q$, :'tour'), 'garde : tournée non supprimable');
set role authenticated; select pg_temp.u(2);
-- 8. Annulation, stock insuffisant
select trp_tour_create(:'t2',:'w1') as tour2 \gset
select trp_stop_add(:'tour2','Client D','Plateau',null,null,null,null,('[{"item":"'||:'i1'||'","qty":1000}]')::jsonb);
select pg_temp.fails(format($q$select trp_tour_load('%s')$q$, :'tour2'), 'chargement : stock insuffisant refusé');
select pg_temp.chk((select status from trp_tours where id = :'tour2') = 'preparee' and (select qty from trp_wh_stock_view where warehouse_code='ABJ') = 35, 'refus : tournée inchangée, stock inchangé');
select pg_temp.fails(format($q$select trp_tour_cancel('%s','non')$q$, :'tour2'), 'annulation sans motif suffisant refusée');
select trp_tour_cancel(:'tour2','Commande annulée par le client');
select pg_temp.chk((select status from trp_tours where id = :'tour2') = 'annulee', 'tournée préparée annulée (aucun mouvement)');
select trp_tour_create(:'t3',:'w1') as tour3 \gset
select trp_stop_add(:'tour3','Client E','Plateau',null,null,null,null,('[{"item":"'||:'i1'||'","qty":12}]')::jsonb);
select trp_tour_load(:'tour3');
select pg_temp.chk((select qty from trp_wh_stock_view where warehouse_code='ABJ') = 23, 'tournée 3 chargée : stock 23');
select trp_tour_cancel(:'tour3','Véhicule indisponible, tournée reportée');
select pg_temp.chk((select qty from trp_wh_stock_view where warehouse_code='ABJ') = 35 and (select count(*) from trp_wh_balance_check) = 0, 'annulation après chargement : stock restitué (35), intégrité OK');
-- 9. Isolation et privilèges
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_warehouses) = 0 and (select count(*) from trp_wh_stock) = 0 and (select count(*) from trp_tours) = 0 and (select count(*) from trp_stops) = 0, 'isolation inter-tenants');
select pg_temp.fails(format($q$select trp_wh_receive('%s','%s',5,'BR-Z')$q$, :'w1', :'i1'), 'autre tenant : entrepôt introuvable');
reset role;
select pg_temp.chk(not has_function_privilege('authenticated','public.trp_wh_post(uuid,uuid,uuid,text,numeric,text,uuid,text,text)','execute') and not has_function_privilege('anon','public.trp_wh_receive(uuid,uuid,numeric,text,text)','execute')
  and not has_table_privilege('authenticated','public.trp_wh_stock','update') and not has_table_privilege('authenticated','public.trp_wh_moves','insert') and not has_table_privilege('anon','public.trp_wh_stock_view','select'), 'droits : écritures directes et fonctions internes fermées');
select pg_temp.chk((select count(*) from audit_log where entity in ('trp_tours','trp_stops','trp_wh_moves','trp_warehouses')) >= 20, 'audit des opérations logistiques');
