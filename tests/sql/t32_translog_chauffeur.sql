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

-- Fixture : tournée de 2 arrêts chargée, voyage démarré
select trp_wh_save(null,'ABJ','Entrepôt','propre',null,null,null,null) as w1 \gset
select trp_wh_item_save(null,'CIM-50','Ciment','sac',null) as i1 \gset
select trp_wh_receive(:'w1',:'i1',100,'BR-1');
select trp_tour_create(:'t1',:'w1') as tour \gset
select trp_stop_add(:'tour','Boutique A','Cocody',null,null,null,null,('[{"item":"'||:'i1'||'","qty":20}]')::jsonb) as sa \gset
select trp_stop_add(:'tour','Boutique B','Yopougon',null,null,null,null,('[{"item":"'||:'i1'||'","qty":10}]')::jsonb) as sb \gset
select trp_stop_add(:'tour','Boutique C','Marcory',null,null,null,null,('[{"item":"'||:'i1'||'","qty":5}]')::jsonb) as sc \gset
select trp_tour_load(:'tour');
select trp_start_trip(:'t1');
reset role; update trp_tours set loaded_at = now() - interval '3 hours' where id = :'tour'; set role authenticated; select pg_temp.u(2);
create or replace function pg_temp.jpeg() returns text language sql as $$ select encode('\xffd8ffe000104a46494600010100000100010000'::bytea, 'base64') $$;
create or replace function pg_temp.sha(t text) returns text language sql as $$ select encode(sha256(decode(t, 'base64')), 'hex') $$;
select gen_random_uuid() as o1, gen_random_uuid() as o2, gen_random_uuid() as o3, gen_random_uuid() as o4, gen_random_uuid() as o5, gen_random_uuid() as o6 \gset
select pg_temp.jpeg() as img \gset
select pg_temp.sha(:'img') as imgsha \gset
select to_char(now() - interval '90 minutes', 'YYYY-MM-DD"T"HH24:MI:SSOF') as at90, to_char(now() - interval '60 minutes', 'YYYY-MM-DD"T"HH24:MI:SSOF') as at60, to_char(now() - interval '30 minutes', 'YYYY-MM-DD"T"HH24:MI:SSOF') as at30 \gset
-- 1. Lot hors ligne du conducteur
select pg_temp.u(5);
select trp_sync_apply(jsonb_build_array(
  jsonb_build_object('op_id',:'o1','kind','depart','tour',:'tour','client_at',:'at90'),
  jsonb_build_object('op_id',:'o2','kind','proof','stop',:'sa','proof_kind','signature','mime','image/jpeg','data',:'img','sha256',:'imgsha','client_at',:'at60'),
  jsonb_build_object('op_id',:'o3','kind','deliver','stop',:'sa','receiver','M. Koffi','lines',jsonb_build_array(jsonb_build_object('item',:'i1','qty',18)),'client_at',:'at60'),
  jsonb_build_object('op_id',:'o4','kind','fail','stop',:'sb','reason','absent','client_at',:'at30'),
  jsonb_build_object('op_id',:'o5','kind','position','trip',:'t1','lat',5.3,'lng',-4.0,'accuracy',20,'client_at',:'at60')), 'Tecno test') as r1 \gset
select pg_temp.chk((select count(*) from jsonb_array_elements(:'r1'::jsonb -> 'results') x where x ->> 'status' = 'applied') = 5, 'lot hors ligne : 5 opérations appliquées', :'r1');
select pg_temp.chk((select abs(extract(epoch from (done_at - (now() - interval '60 minutes')))) < 5 from trp_stops where id = :'sa'), 'livraison horodatée à l''heure réelle (client_at)');
select pg_temp.chk((select abs(extract(epoch from (departed_at - (now() - interval '90 minutes')))) < 5 from trp_tours where id = :'tour'), 'départ horodaté à l''heure réelle');
select pg_temp.chk((select qty_delivered = 18 from trp_stop_lines where stop_id = :'sa'), 'quantité partielle livrée (18 sur 20)');
select pg_temp.chk((select count(*) from trp_proofs where stop_id = :'sa' and kind = 'signature') = 1, 'signature enregistrée');
select pg_temp.chk((select count(*) from trp_trip_events where kind = 'livraison' and receiver = 'M. Koffi') = 1, 'preuve inscrite au journal de mission');
select pg_temp.chk(:'r1'::jsonb ->> 'server_time' is not null, 'heure serveur renvoyée (correction d''horloge)');
-- 2. Rejeu : aucun doublon
select trp_sync_apply(jsonb_build_array(
  jsonb_build_object('op_id',:'o1','kind','depart','tour',:'tour'),
  jsonb_build_object('op_id',:'o3','kind','deliver','stop',:'sa','receiver','Autre nom'),
  jsonb_build_object('op_id',:'o5','kind','position','trip',:'t1','lat',5.3,'lng',-4.0))) as r2 \gset
select pg_temp.chk((select count(*) from jsonb_array_elements(:'r2'::jsonb -> 'results') x where (x ->> 'duplicate')::boolean and x ->> 'status' = 'applied') = 3, 'rejeu : 3 doublons, aucune ré-exécution', :'r2');
select pg_temp.chk((select receiver from trp_stops where id = :'sa') = 'M. Koffi' and (select count(*) from trp_positions where trip_id = :'t1') = 1 and (select count(*) from trp_sync_ops where op_id in (:'o1',:'o3',:'o5')) = 3, 'rejeu : données inchangées');
-- 3. Rejet isolé et définitif
select trp_sync_apply(jsonb_build_array(
  jsonb_build_object('op_id',:'o6','kind','deliver','stop',:'sa','receiver','Quelqu un'),
  jsonb_build_object('op_id',gen_random_uuid(),'kind','deliver','stop',:'sc','receiver','M. Yao','client_at',:'at30'))) as r3 \gset
select pg_temp.chk((:'r3'::jsonb -> 'results' -> 0 ->> 'status') = 'rejected' and (:'r3'::jsonb -> 'results' -> 1 ->> 'status') = 'applied', 'rejet isolé : l''opération suivante est appliquée', :'r3');
select pg_temp.chk((select status from trp_stops where id = :'sc') = 'livre', 'arrêt C livré malgré le rejet précédent');
select trp_sync_apply(jsonb_build_array(jsonb_build_object('op_id',:'o6','kind','deliver','stop',:'sa','receiver','Quelqu un'))) as r3b \gset
select pg_temp.chk((:'r3b'::jsonb -> 'results' -> 0 ->> 'status') = 'rejected' and (:'r3b'::jsonb -> 'results' -> 0 ->> 'duplicate')::boolean, 'rejet rejoué : renvoyé sans ré-exécution');
-- 4. Lots invalides
select pg_temp.fails($q$select trp_sync_apply('{"a":1}'::jsonb)$q$, 'lot non tableau refusé');
select pg_temp.fails($q$select trp_sync_apply('[{"op_id":"pas-un-uuid","kind":"position"}]'::jsonb)$q$, 'op_id invalide refusé');
select pg_temp.fails($q$select trp_sync_apply((select jsonb_agg(jsonb_build_object('op_id',gen_random_uuid(),'kind','x')) from generate_series(1,201)))$q$, 'plus de 200 opérations refusé');
select trp_sync_apply(jsonb_build_array(jsonb_build_object('op_id',gen_random_uuid(),'kind','inconnu'),jsonb_build_object('op_id',gen_random_uuid(),'kind','deliver','stop','00000000-0000-0000-0000-0000000000aa','receiver','Zed Zed'))) as r4 \gset
select pg_temp.chk((select count(*) from jsonb_array_elements(:'r4'::jsonb -> 'results') x where x ->> 'status' = 'rejected') = 2, 'type inconnu et arrêt inexistant : rejetés');
select trp_sync_apply(jsonb_build_array(jsonb_build_object('op_id',gen_random_uuid(),'kind','position','trip',:'t1','lat',5.3,'lng',-4.0,'client_at', to_char(now() + interval '1 hour', 'YYYY-MM-DD"T"HH24:MI:SSOF')),
  jsonb_build_object('op_id',gen_random_uuid(),'kind','position','trip',:'t1','lat',5.3,'lng',-4.0,'client_at', to_char(now() - interval '3 days', 'YYYY-MM-DD"T"HH24:MI:SSOF')))) as r5 \gset
select pg_temp.chk((select count(*) from jsonb_array_elements(:'r5'::jsonb -> 'results') x where x ->> 'status' = 'rejected') = 2, 'horloge : futur et plus de 48 h rejetés');
-- 5. Preuves
select pg_temp.fails(format($q$select trp_proof_add('%s','photo','image/jpeg','%s','%s')$q$, :'sb', :'img', repeat('0', 64)), 'empreinte incorrecte refusée');
select pg_temp.fails(format($q$select trp_proof_add('%s','photo','image/png','%s','%s')$q$, :'sb', :'img', :'imgsha'), 'type MIME incohérent avec le contenu refusé');
select pg_temp.fails(format($q$select trp_proof_add('%s','photo','image/jpeg','%s','%s')$q$, :'sb', 'bm90IGFuIGltYWdl', pg_temp.sha('bm90IGFuIGltYWdl')), 'contenu non image refusé');
select pg_temp.fails(format($q$select trp_proof_add('%s','video','image/jpeg','%s','%s')$q$, :'sb', :'img', :'imgsha'), 'type de preuve inconnu refusé');
select encode('\xffd8ff'::bytea || decode(repeat('00', 400001), 'hex'), 'base64') as big \gset
select pg_temp.fails(format($q$select trp_proof_add('%s','photo','image/jpeg','%s','%s')$q$, :'sb', replace(:'big', E'\n', ''), pg_temp.sha(replace(:'big', E'\n', ''))), 'preuve > 400 Ko refusée');
select pg_temp.fails(format($q$select trp_proof_add('%s','signature','image/jpeg','%s','%s')$q$, :'sa', :'img', :'imgsha'), 'même preuve dupliquée refusée');
select trp_proof_add(:'sb','photo','image/jpeg',:'img',:'imgsha') as pid \gset
select pg_temp.chk(:'pid' is not null, 'photo valide ajoutée à un arrêt en échec');
select pg_temp.chk(trp_proof_get(:'pid') = replace(:'img', E'\n', ''), 'relecture de la preuve : contenu identique');
select pg_temp.fails($q$select data from trp_proofs limit 1$q$, 'colonne data non lisible directement');
select pg_temp.chk((select count(*) from trp_proofs) = 2, 'métadonnées des preuves lisibles');
-- 6. Périmètre et droits
reset role; update profiles set data_scope = 'assigned' where id = '00000000-0000-0000-0000-000000000007'; set role authenticated;
select pg_temp.u(7);
select trp_sync_apply(jsonb_build_array(jsonb_build_object('op_id',gen_random_uuid(),'kind','fail','stop',:'sb','reason','absent'),jsonb_build_object('op_id',gen_random_uuid(),'kind','position','trip',:'t1','lat',5.3,'lng',-4.0))) as r7 \gset
select pg_temp.chk((select count(*) from jsonb_array_elements(:'r7'::jsonb -> 'results') x where x ->> 'status' = 'rejected') = 2, 'hors périmètre : opérations rejetées');
select pg_temp.chk((select count(*) from trp_proofs) = 0 and (select count(*) from trp_sync_ops) = 2, 'hors périmètre : aucune preuve, registre limité à ses 2 propres opérations');
select pg_temp.fails(format($q$select trp_proof_get('%s')$q$, :'pid'), 'hors périmètre : preuve illisible');
select pg_temp.u(3);
select pg_temp.fails($q$select trp_sync_apply('[]'::jsonb)$q$, 'lecteur : synchronisation refusée');
select pg_temp.chk((select count(*) from trp_proofs) = 2 and trp_proof_get(:'pid') is not null, 'lecteur : lecture des preuves');
select pg_temp.chk((select count(*) from trp_sync_ops) = 0, 'lecteur : registre limité à ses propres opérations');
select pg_temp.u(2);
select pg_temp.chk((select count(*) from trp_sync_ops) >= 8, 'manager : voit le registre de synchronisation');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_proofs) = 0 and (select count(*) from trp_sync_ops) = 0, 'isolation inter-tenants');
select pg_temp.fails(format($q$select trp_proof_get('%s')$q$, :'pid'), 'autre tenant : preuve illisible');
reset role;
select pg_temp.chk(not has_function_privilege('anon','public.trp_sync_apply(jsonb,text)','execute') and not has_function_privilege('anon','public.trp_proof_add(uuid,text,text,text,text,timestamptz)','execute') and not has_table_privilege('anon','public.trp_proofs','select')
  and not has_table_privilege('authenticated','public.trp_sync_ops','insert') and not has_table_privilege('authenticated','public.trp_proofs','insert') and not has_column_privilege('authenticated','public.trp_proofs','data','select'), 'droits : anon sans accès, écritures directes et colonne data fermées');
select pg_temp.fails(format($q$update trp_proofs set kind = 'photo' where id = '%s'$q$, :'pid'), 'preuve immuable (update)');
select pg_temp.fails(format($q$delete from trp_proofs where id = '%s'$q$, :'pid'), 'preuve immuable (delete)');
select pg_temp.fails($q$update trp_sync_ops set status = 'applied'$q$, 'registre immuable (update)');
select pg_temp.fails($q$delete from trp_sync_ops$q$, 'registre immuable (delete)');
select pg_temp.chk((select count(*) from audit_log where entity = 'trp_proofs') = 2, 'audit des preuves');
select pg_temp.chk((select count(*) from trp_wh_balance_check) = 0, 'stock cohérent');
-- 7. Rétro-compatibilité des RPC J31 (appel sans heure)
set role authenticated; select pg_temp.u(2);
select trp_tour_close(:'tour');
select pg_temp.chk((select status from trp_tours where id = :'tour') = 'terminee' and (select returned_qty = 12 from trp_tour_summary where id = :'tour'), 'clôture J31 inchangée : reliquat 12 (35 prévus − 23 livrés)', (select returned_qty::text from trp_tour_summary where id = :'tour'));
