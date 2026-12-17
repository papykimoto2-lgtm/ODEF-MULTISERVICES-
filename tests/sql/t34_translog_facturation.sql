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
select trp_start_trip(:'t1'); select trp_complete_trip(:'t1',120,0,0);
insert into trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values (:'v2',:'c',current_date - 1,'Abidjan','Yamoussoukro','Sacs',2000),(:'v2',:'c',current_date - 2,'Abidjan','Man','Sacs',0);
select id as t2 from trp_trips where destination='Yamoussoukro' \gset
select id as t3 from trp_trips where destination='Man' \gset
select trp_start_trip(:'t2'); select trp_complete_trip(:'t2',200,0,0);
select trp_start_trip(:'t3'); select trp_complete_trip(:'t3',300,0,0);
select pg_temp.chk((select count(*) from trp_billing_queue) = 3, 'file de facturation : 3 voyages livrés');
select pg_temp.fails(format($q$select trp_invoice_trips(array['%s']::uuid[])$q$, :'t3'), 'prix 0 : facturation refusée');
select pg_temp.fails(format($q$select trp_invoice_trips(array['%s','%s']::uuid[])$q$, :'t1', :'t3'), 'sélection avec prix 0 refusée (atomique)');
select pg_temp.chk((select invoice_id is null from trp_trips where id = :'t1'), 'rien facturé après refus');
select pg_temp.u(3);
select pg_temp.fails(format($q$select trp_invoice_trips(array['%s']::uuid[])$q$, :'t1'), 'lecteur : facturation refusée');
select pg_temp.u(4);
select pg_temp.fails(format($q$select trp_invoice_trips(array['%s']::uuid[])$q$, :'t1'), 'autre organisation : refusée');
select pg_temp.u(2);
select pg_temp.fails(format($q$select trp_invoice_trips(array['%s']::uuid[])$q$, :'t1'), 'manager sans droit compta : refusé');
select pg_temp.u(1);
select trp_invoice_trips(array[:'t1',:'t2']::uuid[]) as inv \gset
select pg_temp.chk((select count(*) = 2 and sum(price) = 3000 from trp_trips where invoice_id = :'inv'), 'voyages liés à la facture');
select pg_temp.chk((select pole = 'transport' and status = 'brouillon' and party_id = :'c' from acct_invoices where id = :'inv') and (select count(*) = 2 and bool_and(account_number = '706') from acct_invoice_lines where invoice_id = :'inv'), 'facture brouillon pôle transport, lignes 706');
select pg_temp.fails(format($q$select trp_invoice_trips(array['%s']::uuid[])$q$, :'t1'), 'double facturation refusée');
select pg_temp.chk((select kind = 'facture' and cardinality(trip_ids) = 2 from trp_billing_events where invoice_id = :'inv'), 'événement de facturation journalisé');
select pg_temp.fails($q$update trp_billing_events set note = 'x'$q$, 'journal de facturation immuable (update)');
select pg_temp.fails($q$delete from trp_billing_events$q$, 'journal de facturation immuable (delete)');
select pg_temp.chk((select count(*) from trp_billing_queue) = 1, 'file de facturation : 1 restant');
-- émission : écritures VE équilibrées
select acct_issue_invoice(:'inv') as num \gset
select pg_temp.chk(:'num' like 'FA-%' and (select status = 'emise' and total_ht = 3000 from acct_invoices where id = :'inv'), 'facture émise');
select pg_temp.chk((select sum(debit) = sum(credit) and sum(credit) > 0 from acct_lines l join acct_entries e on e.id = l.entry_id where e.source_id = :'inv'), 'écriture équilibrée');
-- avoir total → libération
select pg_temp.u(6); select acct_credit_note(:'inv', 'Erreur de facturation') is null as pend \gset
select pg_temp.u(1); select decide_approval((select id from approvals where kind='annulation_facture' and status='pending'), true, null);
select pg_temp.u(6); select acct_credit_note(:'inv', 'Erreur de facturation') as av \gset
select acct_issue_invoice(:'av'); select pg_temp.u(1);
select pg_temp.chk((select count(*) = 0 from trp_trips where invoice_id = :'inv') and (select count(*) = 3 from trp_billing_queue), 'avoir total : voyages refacturables');
select pg_temp.chk((select count(*) = 1 from trp_billing_events where kind = 'liberation' and invoice_id = :'inv'), 'libération journalisée');
-- brouillon supprimé → libération
select trp_invoice_trips(array[:'t1']::uuid[]) as inv2 \gset
delete from acct_invoices where id = :'inv2';
select pg_temp.chk((select invoice_id is null from trp_trips where id = :'t1'), 'brouillon supprimé : voyage libéré');
-- commande liée à une vente Matériaux
select mat_save_sale(jsonb_build_object('channel','livraison','customer_id',:'c','delivery_address','Zone 4','notes','x'), jsonb_build_array(jsonb_build_object('product_id',:'pr','qty',40,'unit_price',5000))) as s1 \gset
select mat_confirm_sale(:'s1'); select ops_sale_request_transport(:'s1') as o1 \gset
select trp_order_quote(:'o1',15,5000,0,0,0,0,20); select trp_order_decide(:'o1','confirme');
select trp_order_dispatch(:'o1',:'v2',:'d1',current_date) as t4 \gset
select pg_temp.fails(format($q$select trp_invoice_order('%s')$q$, :'o1'), 'commande : voyage non livré, facturation refusée');
select trp_start_trip(:'t4'); select trp_complete_trip(:'t4',100,0,0);
select trp_invoice_order(:'o1') as inv3 \gset
select pg_temp.chk((select notes like '%vente%' from acct_invoices where id = :'inv3'), 'facture : référence de la vente Matériaux');
select pg_temp.chk((select order_id = :'o1' from trp_billing_events where invoice_id = :'inv3'), 'événement lié à la commande');
select pg_temp.fails(format($q$select trp_invoice_order('%s')$q$, :'o1'), 'commande déjà facturée : rien à facturer');
select pg_temp.chk(not has_function_privilege('anon','public.trp_invoice_order(uuid)','execute') and not has_function_privilege('authenticated','public.trp_invoice_core(uuid[],uuid)','execute') and not has_function_privilege('authenticated','public.trp_billing_release()','execute'), 'exécution : anon refusé, interne non exposé');
reset role;
select pg_temp.chk((select count(*) = 0 from pg_tables where schemaname='public' and tablename like 'trp\_%' and not rowsecurity), 'RLS sur toutes les tables trp_*');
