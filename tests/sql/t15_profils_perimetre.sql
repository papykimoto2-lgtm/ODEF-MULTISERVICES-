\set ON_ERROR_STOP off
\pset tuples_only on
insert into auth.users(id,email,encrypted_password) select ('00000000-0000-0000-0000-00000000000'||i)::uuid, 'u'||i||'@t.test','x' from generate_series(1,9) i;
insert into tenants(id,name,slug) values ('aaaaaaaa-0000-0000-0000-000000000001','ODEF','odef'),('aaaaaaaa-0000-0000-0000-000000000002','Autre','autre');
insert into tenant_modules select id,m from tenants, (values ('btp'),('materiaux'),('transport'),('froid'),('engins'),('soudure'),('immo')) v(m);
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner'),
 ('00000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager'),
 ('00000000-0000-0000-0000-000000000003','aaaaaaaa-0000-0000-0000-000000000001','user','Chef'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000001','user','Chauffeur'),
 ('00000000-0000-0000-0000-000000000005','aaaaaaaa-0000-0000-0000-000000000001','user','Tech'),
 ('00000000-0000-0000-0000-000000000006','aaaaaaaa-0000-0000-0000-000000000001','admin','Admin'),
 ('00000000-0000-0000-0000-000000000007','aaaaaaaa-0000-0000-0000-000000000001','user','Compta'),
 ('00000000-0000-0000-0000-000000000008','aaaaaaaa-0000-0000-0000-000000000002','owner','OwnerB'),
 ('00000000-0000-0000-0000-000000000009','aaaaaaaa-0000-0000-0000-000000000001','user','Stock');
select seed_default_rules(id), seed_compta(id), seed_job_profiles(id) from tenants;
insert into tenant_settings(tenant_id) select id from tenants on conflict do nothing;
select 'profils seedes: '||count(*)||' / modules: '||(select count(*) from job_profile_modules)||' / systeme='||count(*) filter (where is_system) from job_profiles where tenant_id='aaaaaaaa-0000-0000-0000-000000000001';
select 'idempotent: '||(select count(*) from (select seed_job_profiles(id) from tenants) x)||' -> '||count(*) from job_profiles where tenant_id='aaaaaaaa-0000-0000-0000-000000000001';
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
insert into user_modules values ('00000000-0000-0000-0000-000000000002','btp','write'),('00000000-0000-0000-0000-000000000002','transport','write'),('00000000-0000-0000-0000-000000000002','froid','write');
-- donnees metier (proprietaire)
select pg_temp.u(1);
reset role; select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000001","role":"authenticated"}',false);
insert into parties(name,roles) values ('Client A','{client}'),('Client B','{client}');
insert into btp_projects(name,client_name,status,budget) values ('Chantier P1','A','en_cours',1000000),('Chantier P2','B','en_cours',2000000);
insert into btp_expenses(project_id,category,label,amount) select id,'materiaux','Ciment '||name,100000 from btp_projects;
insert into trp_vehicles(plate,name) values ('AA-111-CI','Camion 1'),('BB-222-CI','Camion 2');
insert into trp_drivers(name,phone,licence_expiry,medical_expiry) values ('Kone','0101','2099-01-01','2099-01-01'),('Yao','0202','2099-01-01','2099-01-01');
select id as v1 from trp_vehicles where plate='AA-111-CI' \gset
select id as v2 from trp_vehicles where plate='BB-222-CI' \gset
select id as d1 from trp_drivers where name='Kone' \gset
select id as d2 from trp_drivers where name='Yao' \gset
insert into trp_trips(vehicle_id,driver_id,customer_id,origin,destination) select :'v1'::uuid,:'d1'::uuid,id,'Abidjan','Anyama' from parties where name='Client A' union all select :'v2'::uuid,:'d2'::uuid,id,'Abidjan','Bingerville' from parties where name='Client B';
insert into fro_equipment(customer_id,site,kind) select id,'Bureau A','split' from parties where name='Client A';
insert into fro_equipment(customer_id,site,kind) select id,'Bureau B','split' from parties where name='Client B';
insert into fro_interventions(customer_id,equipment_id,kind,description) select customer_id,id,'depannage','Panne '||site from fro_equipment;
\echo '== escalade de privileges'
set role authenticated; select pg_temp.u(6);
do $$ begin update profiles set role='owner' where id='00000000-0000-0000-0000-000000000006'; raise notice 'FAIL admin se promeut'; exception when others then raise notice 'OK admin ne peut pas modifier role: %', sqlerrm; end $$;
do $$ begin update profiles set active=false where id='00000000-0000-0000-0000-000000000001'; raise notice 'FAIL admin desactive owner'; exception when others then raise notice 'OK admin ne peut pas modifier active: %', sqlerrm; end $$;
do $$ begin insert into user_modules values ('00000000-0000-0000-0000-000000000006','materiaux','admin'); raise notice 'FAIL ecriture user_modules'; exception when others then raise notice 'OK user_modules direct: %', sqlerrm; end $$;
do $$ begin perform assign_job_profile('00000000-0000-0000-0000-000000000006',(select id from job_profiles where code='resp_btp'),'x'); raise notice 'FAIL auto-affectation'; exception when others then raise notice 'OK auto-affectation: %', sqlerrm; end $$;
do $$ begin perform assign_job_profile('00000000-0000-0000-0000-000000000001',(select id from job_profiles where code='chauffeur'),'x'); raise notice 'FAIL admin vs owner'; exception when others then raise notice 'OK admin ne touche pas owner: %', sqlerrm; end $$;
do $$ begin perform assign_job_profile('00000000-0000-0000-0000-000000000003',(select id from job_profiles where code='admin_general'),'x'); raise notice 'FAIL admin cree admin'; exception when others then raise notice 'OK profil niveau admin reserve owner: %', sqlerrm; end $$;
select pg_temp.u(2);
do $$ begin perform assign_job_profile('00000000-0000-0000-0000-000000000003',(select id from job_profiles where code='chef_chantier'),'x'); raise notice 'FAIL manager affecte'; exception when others then raise notice 'OK manager ne gere pas les acces: %', sqlerrm; end $$;
\echo '== affectation des profils (admin)'
select pg_temp.u(6);
select assign_job_profile('00000000-0000-0000-0000-000000000003',(select id from job_profiles where code='chef_chantier'),'Prise de poste');
select assign_job_profile('00000000-0000-0000-0000-000000000004',(select id from job_profiles where code='chauffeur'),'Prise de poste');
select assign_job_profile('00000000-0000-0000-0000-000000000005',(select id from job_profiles where code='technicien'),'Prise de poste');
select assign_job_profile('00000000-0000-0000-0000-000000000007',(select id from job_profiles where code='comptable'),'Prise de poste');
select assign_job_profile('00000000-0000-0000-0000-000000000009',(select id from job_profiles where code='gest_stock'),'Prise de poste');
select 'chef: '||role||' scope='||data_scope||' modules='||modules::text from user_access_view where id='00000000-0000-0000-0000-000000000003';
select 'comptable: '||role||' profil='||profile_label from user_access_view where id='00000000-0000-0000-0000-000000000007';
select 'audit: '||action||' from='||(meta->'from'->>'role')||' to='||(meta->'to'->>'role')||' motif='||(meta->>'reason') from audit_log where action='ASSIGN_PROFILE' order by id limit 1;
do $$ begin perform set_user_active('00000000-0000-0000-0000-000000000009', false, null); raise notice 'FAIL sans motif'; exception when others then raise notice 'OK motif obligatoire: %', sqlerrm; end $$;
do $$ begin perform set_user_modules('00000000-0000-0000-0000-000000000003','{"materiaux":"read"}','test'); raise notice 'FAIL scope assigned + materiaux'; exception when others then raise notice 'OK perimetre restreint refuse materiaux: %', sqlerrm; end $$;
select pg_temp.u(8);
do $$ begin perform assign_job_profile('00000000-0000-0000-0000-000000000003',(select id from job_profiles where tenant_id='aaaaaaaa-0000-0000-0000-000000000001' and code='dg'),'x'); raise notice 'FAIL inter-tenant'; exception when others then raise notice 'OK inter-tenant: %', sqlerrm; end $$;
\echo '== profil personnalise'
select pg_temp.u(1);
select save_job_profile('{"code":"conducteur_travaux","label":"Conducteur de travaux","base_role":"manager","data_scope":"all","perms":[],"modules":{"btp":"write","materiaux":"read"}}'::jsonb) as cp \gset
select 'profil perso: '||label||' modules='||(select count(*) from job_profile_modules where profile_id=:'cp') from job_profiles where id=:'cp';
do $$ begin perform save_job_profile('{"code":"X1","label":"Mauvais","base_role":"manager","data_scope":"all","modules":{}}'::jsonb); raise notice 'FAIL code invalide'; exception when others then raise notice 'OK code invalide: %', sqlerrm; end $$;
do $$ begin perform save_job_profile('{"code":"zz","label":"Mauvais","base_role":"owner","data_scope":"all","modules":{}}'::jsonb); raise notice 'FAIL base owner'; exception when others then raise notice 'OK base owner interdit: %', sqlerrm; end $$;
do $$ begin perform save_job_profile('{"code":"zz","label":"Mauvais","base_role":"user","data_scope":"assigned","modules":{"materiaux":"read"}}'::jsonb); raise notice 'FAIL assigned+materiaux'; exception when others then raise notice 'OK profil assigned limite aux modules filtres: %', sqlerrm; end $$;
do $$ begin perform delete_job_profile((select id from job_profiles where code='dg' and tenant_id='aaaaaaaa-0000-0000-0000-000000000001')); raise notice 'FAIL suppr systeme'; exception when others then raise notice 'OK suppression profil systeme: %', sqlerrm; end $$;
select delete_job_profile(:'cp'); select 'profil perso supprime: '||count(*) from job_profiles where id=:'cp';
\echo '== perimetre BTP (chef de chantier)'
select pg_temp.u(3);
select 'chef avant affectation: projets='||(select count(*) from btp_projects)||' depenses='||(select count(*) from btp_expenses);
select pg_temp.u(2);
select btp_set_member((select id from btp_projects where name='Chantier P1'),'00000000-0000-0000-0000-000000000003',true);
select pg_temp.u(3);
select 'chef apres: projets='||(select count(*) from btp_projects)||' ('||(select string_agg(name,',') from btp_projects)||') phases='||(select count(*) from btp_phases)||' depenses='||(select count(*) from btp_expenses)||' devis='||(select count(*) from btp_quotes)||' situations='||(select count(*) from btp_situations)||' tiers='||(select count(*) from parties);
insert into btp_expenses(project_id,category,label,amount) select id,'transport','Camion benne',50000 from btp_projects where name='Chantier P1';
do $$ begin insert into btp_expenses(project_id,category,label,amount) select id,'transport','Hors perimetre',1 from (select id from btp_projects where name='Chantier P2' union all select '00000000-0000-0000-0000-0000000000ff') x limit 1; raise notice 'FAIL depense P2 (projet invisible: 0 ligne)'; exception when others then raise notice 'OK depense hors perimetre: %', sqlerrm; end $$;
update btp_phases set progress=50 where project_id=(select id from btp_projects limit 1) and sort=1;
select 'phase P1 maj: '||progress from btp_phases where sort=1;
do $$ begin update btp_phases set name='Renomme'; raise notice 'FAIL renommage phase'; exception when others then raise notice 'OK chef ne renomme pas: %', sqlerrm; end $$;
do $$ begin update btp_expenses set amount=1 where label like 'Ciment%'; raise notice 'FAIL depense d autrui'; exception when others then raise notice 'OK depense d autrui: %', sqlerrm; end $$;
update btp_expenses set amount=60000 where label='Camion benne';
select 'sa depense modifiee: '||amount from btp_expenses where label='Camion benne';
do $$ begin insert into btp_projects(name) values ('Pirate'); raise notice 'FAIL creation projet'; exception when others then raise notice 'OK chef ne cree pas de projet: %', sqlerrm; end $$;
do $$ begin perform btp_accept_quote((select id from btp_quotes limit 1)); raise notice 'FAIL accept_quote'; exception when others then raise notice 'OK procedures devis: %', sqlerrm; end $$;
do $$ begin perform btp_create_situation((select id from btp_projects limit 1), current_date, '[]'); raise notice 'FAIL situation'; exception when others then raise notice 'OK situation hors perimetre: %', sqlerrm; end $$;
do $$ begin perform btp_set_member((select id from btp_projects limit 1),'00000000-0000-0000-0000-000000000003',true); raise notice 'FAIL auto-assignation'; exception when others then raise notice 'OK chef ne s''assigne pas: %', sqlerrm; end $$;
select 'has_module(materiaux): '||has_module('materiaux');
\echo '== perimetre transport (chauffeur)'
reset role; select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000001","role":"authenticated"}',false); update trp_drivers set user_id='00000000-0000-0000-0000-000000000004' where name='Kone'; set role authenticated;
select pg_temp.u(4);
select 'chauffeur: trajets='||(select count(*) from trp_trips)||' vehicules='||(select count(*) from trp_vehicles)||' chauffeurs='||(select count(*) from trp_drivers)||' tiers='||(select count(*) from parties);
select trp_start_trip(id) from trp_trips where destination='Anyama';
select 'statut mission: '||status from trp_trips;
do $$ begin perform trp_start_trip((select id from trp_trips where destination='Bingerville')); raise notice 'FAIL mission autre chauffeur'; exception when others then raise notice 'OK mission d''un autre: %', sqlerrm; end $$;
do $$ begin insert into trp_trips(vehicle_id,customer_id,origin,destination) select (select id from trp_vehicles limit 1), id, 'AA','BB' from btp_projects limit 0; insert into trp_trips(vehicle_id,project_id,origin,destination) values ((select id from trp_vehicles limit 1),'00000000-0000-0000-0000-0000000000ff','AA','BB'); raise notice 'FAIL creation mission'; exception when others then raise notice 'OK chauffeur ne cree pas de mission: %', sqlerrm; end $$;
insert into trp_costs(vehicle_id,kind,amount,liters) select id,'entretien',25000,null from trp_vehicles;
select 'frais carburant saisi: '||count(*) from trp_costs;
do $$ begin insert into trp_costs(vehicle_id,kind,amount) values ((select id from trp_vehicles where plate='BB-222-CI' union all select '00000000-0000-0000-0000-0000000000ff' limit 1),'autre',1); raise notice 'FAIL frais autre vehicule'; exception when others then raise notice 'OK frais vehicule non affecte: %', sqlerrm; end $$;
do $$ begin perform trp_link_driver((select id from trp_drivers limit 1),'00000000-0000-0000-0000-000000000004'); raise notice 'FAIL auto-liaison'; exception when others then raise notice 'OK chauffeur ne se lie pas: %', sqlerrm; end $$;
do $$ begin update trp_trips set price=1; raise notice 'FAIL prix modifie'; exception when others then raise notice 'OK chauffeur ne change pas le prix: %', sqlerrm; end $$;
do $$ begin update trp_vehicles set plate='ZZ-999'; raise notice 'FAIL plaque modifiee'; exception when others then raise notice 'OK chauffeur ne change pas le vehicule: %', sqlerrm; end $$;
select 'mission: '||status||' vehicule: '||(select status from trp_vehicles) from trp_trips;
\echo '== perimetre froid (technicien)'
select pg_temp.u(2);
select fro_assign_technician(id,'00000000-0000-0000-0000-000000000005') from fro_interventions where description like '%Bureau A';
select pg_temp.u(5);
select 'technicien: interventions='||(select count(*) from fro_interventions)||' equipements='||(select count(*) from fro_equipment)||' contrats='||(select count(*) from fro_contracts);
select fro_start_intervention(id) from fro_interventions;
select fro_add_part(id,'Gaz R410',1,15000,9000) from fro_interventions;
select fro_complete_intervention(id,20000,'Fuite reparee') from fro_interventions;
select 'intervention: '||status||' pieces='||(select count(*) from fro_parts) from fro_interventions;
reset role; select id as ib from fro_interventions where description like '%Bureau B' \gset
set role authenticated; select pg_temp.u(5);
do $$ begin perform fro_start_intervention((select id from fro_interventions where false union all select '00000000-0000-0000-0000-0000000000ff')); raise notice 'FAIL'; exception when others then raise notice 'OK intervention inexistante/hors perimetre: %', sqlerrm; end $$;
select format('do $x$ begin perform fro_start_intervention(%L); raise notice %L; exception when others then raise notice %L, sqlerrm; end $x$;', :'ib', 'FAIL autre intervention', 'OK intervention d''un autre technicien: %') as q \gset
:q
\echo '== comptable'
select pg_temp.u(7);
select 'comptable acct_can(read)='||acct_can('read')||' write='||acct_can('write')||' role='||auth_role();
select pg_temp.u(9);
select 'stock acct_can(write)='||acct_can('write')||' has_module(materiaux,write)='||has_module('materiaux','write')||' btp='||has_module('btp');
select pg_temp.u(2);
select 'manager sans perm: acct_can(write)='||acct_can('write');
\echo '== modules interdits au perimetre restreint'
reset role; insert into user_modules values ('00000000-0000-0000-0000-000000000004','materiaux','admin'); set role authenticated; select pg_temp.u(4);
select 'chauffeur has_module(materiaux) malgre user_modules: '||has_module('materiaux');
\echo '== regression non-restreint'
select pg_temp.u(2);
select 'manager: projets='||(select count(*) from btp_projects)||' trajets='||(select count(*) from trp_trips)||' interventions='||(select count(*) from fro_interventions)||' tiers='||(select count(*) from parties);
select pg_temp.u(1);
select 'owner audit profils: '||count(*) from audit_log where action in ('ASSIGN_PROFILE','SAVE_PROFILE','DELETE_PROFILE','ASSIGN');
select 'mon acces: '||my_access()::text;
