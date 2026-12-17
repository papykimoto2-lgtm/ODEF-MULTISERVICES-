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
-- ============ J37 : transit & international ============
select pg_temp.u(2);
select pg_temp.fails($q$select trp_transit_seed_doctypes()$q$, 'manager : paramétrage des pièces réservé admin/owner');
select pg_temp.u(1);
select pg_temp.chk(trp_transit_seed_doctypes() = 6, 'jeu de pièces de départ créé (indicatif)');
select pg_temp.chk(trp_transit_seed_doctypes() = 0, 'jeu de départ idempotent');
select trp_transit_doctype_save('permis_special','Autorisation spéciale','export',true,true);
select pg_temp.u(2);
select trp_transit_open('import','Côte d''Ivoire','Burkina Faso','Ciment en sacs',:'c',null,:'t1','Noé','Bureau frontière','Transit routier',5000000) as f1 \gset
select pg_temp.chk((select number like 'TRN-%' and status = 'ouvert' from trp_transit_files where id = :'f1') and (select count(*) = 4 from trp_transit_docs where file_id = :'f1'), 'dossier import ouvert : 4 pièces exigées (hors export)');
select pg_temp.fails(format($q$select trp_transit_open('import','CI','BF','Doublon',null,null,'%s')$q$, :'t1'), 'un seul dossier actif par voyage');
select pg_temp.fails($q$select trp_transit_open('fret','CI','BF','Direction invalide')$q$, 'direction invalide refusée');
select pg_temp.fails(format($q$select trp_transit_advance('%s','depot_declaration')$q$, :'f1'), 'dépôt sans déclaration refusé');
select trp_transit_set_refs(:'f1','DEC-2026-001','MAN-77');
select pg_temp.fails(format($q$select trp_transit_advance('%s','depot_declaration')$q$, :'f1'), 'dépôt sans pièces validées refusé');
select trp_transit_advance(:'f1','arrivee_frontiere','Arrivée au poste');
select pg_temp.fails(format($q$select trp_transit_doc_set('%s','%s','X',null,current_date - 1,'valide')$q$, :'f1', (select type_id from trp_transit_docs where file_id = :'f1' limit 1)), 'pièce périmée : validation refusée');
select pg_temp.fails(format($q$select trp_transit_doc_set('%s','%s',null,null,null,'valide')$q$, :'f1', (select type_id from trp_transit_docs where file_id = :'f1' limit 1)), 'validation sans référence refusée');
select trp_transit_doc_set(:'f1', type_id, 'REF-' || left(type_id::text, 4), current_date - 5, current_date + 90, 'valide') from trp_transit_docs where file_id = :'f1';
select pg_temp.chk((select docs_required = 4 and docs_valid = 4 from trp_transit_summary where id = :'f1'), 'résumé : 4/4 pièces exigées valides');
select trp_transit_fee_add(:'f1','droits_douane',350000,'client',true,'Droits de transit') as fee1 \gset
select trp_transit_fee_add(:'f1','frais_frontiere',25000,'societe',false,null) as fee2 \gset
select pg_temp.fails(format($q$select trp_transit_fee_add('%s','taxes',0)$q$, :'f1'), 'frais nul refusé');
select trp_transit_advance(:'f1','depot_declaration');
select pg_temp.chk((select status = 'en_douane' from trp_transit_files where id = :'f1'), 'dépôt : en douane');
select pg_temp.fails(format($q$select trp_transit_advance('%s','bon_a_enlever')$q$, :'f1'), 'bon à enlever refusé : droits impayés');
select trp_transit_fee_pay(:'fee1', current_date);
select pg_temp.fails(format($q$select trp_transit_fee_pay('%s')$q$, :'fee1'), 'frais déjà payé');
select pg_temp.fails($q$update trp_transit_fees set amount = 1$q$, 'frais : écriture directe refusée');
select trp_transit_advance(:'f1','bon_a_enlever');
select pg_temp.fails(format($q$select trp_transit_advance('%s','livraison')$q$, :'f1'), 'livraison sans sortie de frontière refusée');
select trp_transit_advance(:'f1','blocage','Contrôle sanitaire');
select pg_temp.chk((select status = 'bloque' and prev_status = 'dedouane' from trp_transit_files where id = :'f1'), 'dossier bloqué (statut précédent mémorisé)');
select pg_temp.fails(format($q$select trp_transit_advance('%s','sortie_frontiere')$q$, :'f1'), 'dossier bloqué : sortie refusée');
select trp_transit_advance(:'f1','deblocage');
select pg_temp.chk((select status = 'dedouane' from trp_transit_files where id = :'f1'), 'déblocage : retour au statut précédent');
select trp_transit_advance(:'f1','sortie_frontiere');
-- voyage non livrable avant livraison du dossier
select trp_start_trip(:'t1');
select pg_temp.fails(format($q$select trp_complete_trip('%s',100,0,0)$q$, :'t1'), 'voyage non terminable : dossier de transit non livré');
select trp_transit_advance(:'f1','livraison');
select pg_temp.fails(format($q$select trp_transit_advance('%s','cloture')$q$, :'f1'), 'clôture refusée : frais impayés');
select trp_transit_fee_pay(:'fee2');
select trp_transit_advance(:'f1','cloture');
select pg_temp.chk((select status = 'clos' and fees_total = 375000 and fees_unpaid = 0 and fees_reinvoice = 350000 from trp_transit_summary where id = :'f1'), 'dossier clos : frais 375 000, refacturables 350 000');
select pg_temp.chk((select count(*) = 8 from trp_transit_events where file_id = :'f1' and kind in ('arrivee_frontiere','depot_declaration','bon_a_enlever','blocage','deblocage','sortie_frontiere','livraison','cloture')), 'journal : 8 événements horodatés');
select pg_temp.fails($q$update trp_transit_events set note = 'x'$q$, 'événements immuables (update)');
select pg_temp.fails($q$delete from trp_transit_events$q$, 'événements immuables (delete)');
select pg_temp.fails(format($q$select trp_transit_advance('%s','annulation','Test annulation')$q$, :'f1'), 'dossier clos : annulation refusée');
select pg_temp.fails(format($q$select trp_transit_fee_add('%s','autre',1000)$q$, :'f1'), 'dossier clos : plus de frais');
select trp_complete_trip(:'t1',100,0,0) is not null as ok \gset
select pg_temp.chk((select status = 'livre' from trp_trips where id = :'t1'), 'voyage terminable après livraison du dossier');
-- annulation
select trp_transit_open('export','Côte d''Ivoire','Mali','Cajou',:'c') as f2 \gset
select pg_temp.fails(format($q$select trp_transit_advance('%s','annulation','x')$q$, :'f2'), 'annulation sans motif refusée');
select trp_transit_advance(:'f2','annulation','Marché annulé');
select pg_temp.chk((select status = 'annule' from trp_transit_files where id = :'f2'), 'dossier annulé');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from trp_transit_files) = 0 and (select count(*) from trp_transit_fees) = 0, 'autre organisation : rien de visible');
select pg_temp.fails(format($q$select trp_transit_advance('%s','blocage','Intrusion test')$q$, :'f2'), 'autre organisation : action refusée');
select pg_temp.u(3);
select pg_temp.fails($q$select trp_transit_open('import','CI','BF','Lecteur sans droit')$q$, 'lecteur : ouverture refusée');
select pg_temp.chk(not has_function_privilege('anon','public.trp_transit_advance(uuid,text,text)','execute') and not has_function_privilege('authenticated','public.trp_trip_transit_guard()','execute') and not has_table_privilege('anon','public.trp_transit_summary','select'), 'exécution : anon refusé, gardes non exposées');
reset role;
select pg_temp.chk((select count(*) = 0 from pg_tables where schemaname='public' and tablename like 'trp\_%' and not rowsecurity), 'RLS sur toutes les tables trp_*');
