\set ON_ERROR_STOP off
\pset tuples_only on
insert into auth.users(id,email,encrypted_password) select ('00000000-0000-0000-0000-00000000000'||i)::uuid, 'u'||i||'@t.test', 'x' from generate_series(1,7) i;
insert into tenants(id,name,slug) values ('aaaaaaaa-0000-0000-0000-000000000001','ODEF','odef'),('aaaaaaaa-0000-0000-0000-000000000002','Autre','autre');
insert into tenant_modules select id,m from tenants, (values ('btp'),('materiaux')) v(m);
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner'),
 ('00000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager'),
 ('00000000-0000-0000-0000-000000000003','aaaaaaaa-0000-0000-0000-000000000001','user','Lecteur'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000002','owner','OwnerB'),
 ('00000000-0000-0000-0000-000000000005','aaaaaaaa-0000-0000-0000-000000000001','user','Chef chantier'),
 ('00000000-0000-0000-0000-000000000006','aaaaaaaa-0000-0000-0000-000000000001','admin','Admin'),
 ('00000000-0000-0000-0000-000000000007','aaaaaaaa-0000-0000-0000-000000000001','manager','Manager2');
insert into user_modules values ('00000000-0000-0000-0000-000000000002','btp','write'),('00000000-0000-0000-0000-000000000007','btp','write'),
 ('00000000-0000-0000-0000-000000000003','btp','read'),('00000000-0000-0000-0000-000000000005','btp','write');
select seed_default_rules(id), seed_compta(id) from tenants where slug='odef';
insert into tenant_settings(tenant_id) select id from tenants on conflict do nothing;
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client Koffi','{client}'),('aaaaaaaa-0000-0000-0000-000000000001','Maçon Traoré','{fournisseur}'),('aaaaaaaa-0000-0000-0000-000000000002','Tiers B','{fournisseur}');
select set_config('t.partyb', (select id::text from parties where name='Tiers B'), false);
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
select 'taux defaut tenant: '||btp_retention_rate from tenant_settings where tenant_id='aaaaaaaa-0000-0000-0000-000000000001';
set role authenticated; select pg_temp.u(2);
\echo '== devis -> chantier'
select btp_save_quote('{"client_name":"Client Koffi","title":"Villa R+1","coef":1.25,"tva_rate":18,"status":"brouillon"}'::jsonb,'[{"designation":"Gros oeuvre","unit":"fft","qty":1,"unit_cost":8000000},{"designation":"Finitions","unit":"fft","qty":1,"unit_cost":2000000}]'::jsonb) as q \gset
do $$ begin perform btp_accept_quote((select id from btp_quotes limit 1)); raise notice 'FAIL brouillon'; exception when others then raise notice 'OK brouillon refuse: %', sqlerrm; end $$;
update btp_quotes set status='envoye';
select btp_accept_quote(id) as pid from btp_quotes \gset
select 'chantier: '||code||' marche='||contract_amount||' budget='||budget||' statut='||status||' client_lie='||(client_id is not null) from btp_projects where id=:'pid';
do $$ begin perform btp_accept_quote((select id from btp_quotes limit 1)); raise notice 'FAIL double'; exception when others then raise notice 'OK double conversion: %', sqlerrm; end $$;
do $$ begin update btp_projects set contract_amount=1 where true; raise notice 'FAIL marche direct'; exception when others then raise notice 'OK marche direct: %', sqlerrm; end $$;
do $$ begin update btp_phases set amount=5 where true; raise notice 'FAIL phase direct'; exception when others then raise notice 'OK phase direct: %', sqlerrm; end $$;
do $$ begin update btp_projects set retention_rate=0 where true; raise notice 'FAIL taux manager'; exception when others then raise notice 'OK taux manager: %', sqlerrm; end $$;
do $$ begin perform btp_create_situation((select id from btp_projects limit 1), current_date, '[]'); raise notice 'FAIL sans repartition'; exception when others then raise notice 'OK sans repartition: %', sqlerrm; end $$;
\echo '== repartition + planning'
select string_agg(id::text||'|'||name, ',' order by sort) as phs from btp_phases \gset
select btp_set_phase_amounts(:'pid', (select jsonb_agg(jsonb_build_object('phase_id',id,'amount', case sort when 1 then 3000000 when 2 then 5000000 when 3 then 3000000 else 1500000 end)) from btp_phases where project_id=:'pid'));
select 'somme phases: '||sum(amount) from btp_phases;
do $$ begin perform btp_set_phase_amounts((select id from btp_projects limit 1), (select jsonb_agg(jsonb_build_object('phase_id',id,'amount',9000000)) from btp_phases limit 1)); raise notice 'FAIL depasse marche'; exception when others then raise notice 'OK > marche: %', sqlerrm; end $$;
update btp_phases set start_date=current_date-30, end_date=current_date-5 where sort=1;
do $$ begin update btp_phases set start_date='2026-05-02', end_date='2026-05-01' where sort=2; raise notice 'FAIL dates'; exception when others then raise notice 'OK dates incoherentes: %', sqlerrm; end $$;
\echo '== situation 1 (retenue 5%)'
select btp_create_situation(:'pid', current_date, (select jsonb_agg(jsonb_build_object('phase_id',id,'cum_pct',case sort when 1 then 100 when 2 then 40 else 0 end)) from btp_phases where project_id=:'pid')) as s1 \gset
select 'S'||seq||' ht='||total_ht||' retenue='||retention||' taux='||retention_rate||' statut='||status from btp_situations where id=:'s1';
do $$ begin perform btp_create_situation((select id from btp_projects limit 1), current_date, '[]'); raise notice 'FAIL 2e brouillon'; exception when others then raise notice 'OK un seul brouillon: %', sqlerrm; end $$;
do $$ begin perform btp_validate_situation((select id from btp_situations limit 1)); raise notice 'FAIL auto-validation'; exception when others then raise notice 'OK auto-validation: %', sqlerrm; end $$;
do $$ begin insert into btp_situations(project_id,seq,retention_rate) values ((select id from btp_projects limit 1),9,0); raise notice 'FAIL insert direct'; exception when others then raise notice 'OK insert direct situation: %', sqlerrm; end $$;
select pg_temp.u(5);
do $$ begin perform btp_validate_situation((select id from btp_situations limit 1)); raise notice 'FAIL user valide'; exception when others then raise notice 'OK user ne valide pas: %', sqlerrm; end $$;
select pg_temp.u(7); select btp_validate_situation(:'s1');
select 'progress phases: '||string_agg(progress::text, ',' order by sort) from btp_phases;
do $$ begin perform btp_invoice_situation((select id from btp_situations limit 1)); raise notice 'FAIL manager facture'; exception when others then raise notice 'OK manager sans compta: %', sqlerrm; end $$;
select pg_temp.u(1);
select btp_invoice_situation(:'s1') as inv1 \gset
select 'facture: ht='||total_ht||' brouillon='||(status='brouillon')||' note='||notes from acct_invoices where id=:'inv1';
select 'ligne: '||designation||' compte='||account_number||' pu='||unit_price from acct_invoice_lines where invoice_id=:'inv1';
select acct_issue_invoice(:'inv1') as num \gset
select 'emise: '||:'num'||' ht='||total_ht||' tva='||total_vat||' ttc='||total_ttc||' ecriture='||(entry_id is not null) from acct_invoices where id=:'inv1';
select 'ecriture: debit 411='||coalesce(sum(debit) filter (where account like '411%'),0)||' credit 705='||coalesce(sum(credit) filter (where account='705'),0)||' credit 4431='||coalesce(sum(credit) filter (where account like '443%'),0) from acct_lines where entry_id=(select entry_id from acct_invoices where id=:'inv1');
do $$ begin perform btp_invoice_situation((select id from btp_situations limit 1)); raise notice 'FAIL double facture'; exception when others then raise notice 'OK double facturation: %', sqlerrm; end $$;
do $$ begin perform btp_cancel_situation((select id from btp_situations limit 1)); raise notice 'FAIL annule facturee'; exception when others then raise notice 'OK annulation facturee: %', sqlerrm; end $$;
\echo '== situation 2 : surcharge taux chantier (admin) + regression interdite'
select pg_temp.u(6);
update btp_projects set retention_rate=10;
select pg_temp.u(2);
select btp_create_situation(:'pid', current_date, (select jsonb_agg(jsonb_build_object('phase_id',id,'cum_pct',case sort when 2 then 80 when 3 then 20 else 100 end)) from btp_phases where project_id=:'pid')) as s2 \gset
select 'S2 ht='||total_ht||' retenue='||retention||' taux='||retention_rate from btp_situations where id=:'s2';
select 'lignes S2: '||string_agg(prev_pct||'->'||cum_pct||'='||amount, ' ; ' order by cum_pct) from btp_situation_lines where situation_id=:'s2';
select btp_cancel_situation(:'s2');
select 'S2 annulee, progress phase2 restaure: '||(select progress from btp_phases where sort=2);
select btp_create_situation(:'pid', current_date, (select jsonb_agg(jsonb_build_object('phase_id',id,'cum_pct',progress + case sort when 2 then 10 else 0 end)) from btp_phases where project_id=:'pid')) as s3 \gset
do $$ begin perform btp_create_situation((select id from btp_projects limit 1), current_date, '[]'); exception when others then null; end $$;
select btp_cancel_situation(:'s3');
do $$ begin perform btp_create_situation((select id from btp_projects limit 1), current_date, (select jsonb_agg(jsonb_build_object('phase_id',id,'cum_pct',10)) from btp_phases where sort=1)); raise notice 'FAIL regression'; exception when others then raise notice 'OK regression avancement refusee: %', sqlerrm; end $$;
\echo '== sous-traitance'
insert into btp_subcontracts(project_id,party_id,scope,amount) select :'pid', id, 'Maçonnerie gros oeuvre', 3000000 from parties where name='Maçon Traoré' \gset
select id as sc from btp_subcontracts \gset
do $$ begin insert into btp_subcontracts(project_id,party_id,scope,amount,status) select project_id, party_id,'x y',1000,'actif' from btp_subcontracts; raise notice 'FAIL statut direct'; exception when others then raise notice 'OK statut direct: %', sqlerrm; end $$;
do $$ begin insert into btp_subcontracts(project_id,party_id,scope,amount) values ((select id from btp_projects limit 1), current_setting('t.partyb')::uuid,'tiers autre tenant',1000); raise notice 'FAIL tiers autre tenant'; exception when others then raise notice 'OK tiers autre tenant: %', sqlerrm; end $$;
do $$ begin if (select count(*) from parties where name='Tiers B') = 0 then raise notice 'OK tiers autre tenant invisible'; else raise notice 'FAIL tiers autre tenant visible'; end if; end $$;
do $$ begin perform btp_pay_subcontract((select id from btp_subcontracts limit 1), 1000, current_date, 'x'); raise notice 'FAIL paiement brouillon'; exception when others then raise notice 'OK paiement brouillon: %', sqlerrm; end $$;
select btp_set_subcontract_status(:'sc','actif');
select btp_pay_subcontract(:'sc', 1000000, current_date, 'Acompte 1');
do $$ begin perform btp_pay_subcontract((select id from btp_subcontracts limit 1), 2500000, current_date, 'trop'); raise notice 'FAIL depasse contrat'; exception when others then raise notice 'OK depasse contrat: %', sqlerrm; end $$;
select 'depense creee: '||count(*)||' montant='||sum(amount) from btp_expenses where category='sous_traitance';
select btp_pay_subcontract(:'sc', 2000000, current_date, 'Solde');
select 'statut apres solde: '||status from btp_subcontracts;
do $$ begin update btp_sub_payments set amount=1; raise notice 'FAIL maj paiement'; exception when others then raise notice 'OK paiement immuable: %', sqlerrm; end $$;
insert into btp_subcontracts(project_id,party_id,scope,amount) select :'pid', id, 'Electricité', 20000000 from parties where name='Maçon Traoré';
do $$ begin perform btp_set_subcontract_status((select id from btp_subcontracts where scope='Electricité'), 'actif'); raise notice 'FAIL plafond budget'; exception when others then raise notice 'OK plafond budget: %', sqlerrm; end $$;
select pg_temp.u(5);
do $$ begin perform btp_set_subcontract_status((select id from btp_subcontracts where scope='Electricité'), 'actif'); raise notice 'FAIL user active'; exception when others then raise notice 'OK activation reservee: %', sqlerrm; end $$;
do $$ begin insert into btp_subcontracts(project_id,party_id,scope,amount) values ((select id from btp_projects limit 1),(select id from public.parties where name='Tiers B' union all select '99999999-0000-0000-0000-000000000000'::uuid limit 1),'forge',10); raise notice 'FAIL tiers forge'; exception when others then raise notice 'OK tiers inexistant/autre tenant: %', sqlerrm; end $$;
\echo '== journal'
insert into btp_site_log(project_id,weather,workers,work_done,incidents) values (:'pid','pluie',12,'Coulage dalle','Retard livraison béton');
do $$ begin insert into btp_site_log(project_id,weather) values ((select id from btp_projects limit 1),'soleil'); raise notice 'FAIL doublon jour'; exception when others then raise notice 'OK 1 journal par jour: %', sqlerrm; end $$;
select pg_temp.u(2);
update btp_site_log set workers=15;
select pg_temp.u(3);
do $$ begin insert into btp_site_log(project_id,weather) values ((select id from btp_projects limit 1),'soleil'); raise notice 'FAIL lecteur ecrit'; exception when others then raise notice 'OK lecteur sans ecriture: %', sqlerrm; end $$;
select 'lecteur voit '||count(*)||' journal / '||(select count(*) from btp_situations)||' situations' from btp_site_log;
\echo '== reception'
select pg_temp.u(2);
do $$ begin perform btp_receive_project((select id from btp_projects limit 1), current_date, null); raise notice 'FAIL < 100'; exception when others then raise notice 'OK reception < 100: %', sqlerrm; end $$;
select pg_temp.u(6);
reset role; update btp_phases set progress=100 where project_id=:'pid'; set role authenticated; select pg_temp.u(2);
select btp_add_reserve(:'pid','Fissure mur salon','Salon', current_date+15) as rs \gset
do $$ begin insert into btp_reserves(project_id,label) values ((select id from btp_projects limit 1),'direct'); raise notice 'FAIL reserve directe'; exception when others then raise notice 'OK reserve directe: %', sqlerrm; end $$;
do $$ begin perform btp_receive_project((select id from btp_projects limit 1), current_date+1, null); raise notice 'FAIL date future'; exception when others then raise notice 'OK date future: %', sqlerrm; end $$;
do $$ begin perform btp_receive_project((select id from btp_projects limit 1), current_date, current_date-1); raise notice 'FAIL levee<reception'; exception when others then raise notice 'OK levee avant reception: %', sqlerrm; end $$;
select btp_receive_project(:'pid', current_date, current_date+365);
select 'reception: '||reception_status||' statut='||status||' levee_retenue='||retention_release_date from btp_projects;
do $$ begin perform btp_receive_project((select id from btp_projects limit 1), current_date, null); raise notice 'FAIL double reception'; exception when others then raise notice 'OK double reception: %', sqlerrm; end $$;
select btp_lift_reserve(:'rs');
select 'apres levee: '||reception_status from btp_projects;
select btp_add_reserve(:'pid','Peinture reprise','Chambre 1', null);
select 'reserve ajoutee apres levee: '||reception_status from btp_projects;
\echo '== rentabilite'
select 'marche='||contract_amount||' budget='||budget||' depense='||spent||' facture_ht='||billed_ht||' retenue_tenue='||retention_held||' reste_a_situer='||remaining_ht||' marge_reelle='||margin_actual||' marge_prev='||margin_forecast||' reserves='||reserves_open||' st_engage='||sub_committed||' st_paye='||sub_paid from btp_finance_view;
\echo '== isolation / droits'
select pg_temp.u(4);
select 'autre tenant: projets='||(select count(*) from btp_projects)||' situations='||(select count(*) from btp_situations)||' st='||(select count(*) from btp_subcontracts)||' journal='||(select count(*) from btp_site_log);
do $$ begin perform btp_pay_subcontract((select id from btp_subcontracts limit 1), 1, current_date, 'x'); raise notice 'FAIL autre tenant'; exception when others then raise notice 'OK autre tenant: %', sqlerrm; end $$;
select pg_temp.u(2);
do $$ begin perform btp_set_default_retention(7); raise notice 'FAIL manager defaut'; exception when others then raise notice 'OK defaut reserve admin: %', sqlerrm; end $$;
select pg_temp.u(6); select btp_set_default_retention(7);
do $$ begin perform btp_set_default_retention(25); raise notice 'FAIL 25'; exception when others then raise notice 'OK taux > 20: %', sqlerrm; end $$;
select 'defaut tenant maintenant: '||btp_retention_rate from tenant_settings;
\echo '== cockpit'
select pg_temp.u(1);
reset role; update btp_phases set progress=50 where sort=1; update btp_projects set status='en_cours'; set role authenticated; select pg_temp.u(1);
select 'cockpit ops: late='||(dg_cockpit(current_date-30,current_date)->'ops'->>'btp_late')||' sit_unbilled='||(dg_cockpit(current_date-30,current_date)->'ops'->>'btp_sit_unbilled')||' reserves='||(dg_cockpit(current_date-30,current_date)->'ops'->>'btp_reserves_open');
select 'alertes btp: '||coalesce(string_agg(a->>'code', ','), '-') from jsonb_array_elements(dg_cockpit(current_date-30,current_date)->'alerts') a where a->>'code' like 'btp%';
select 'audit situations: '||count(*) from audit_log where entity='btp_situations';
