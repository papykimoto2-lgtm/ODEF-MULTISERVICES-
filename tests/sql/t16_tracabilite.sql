\set ON_ERROR_STOP off
\pset tuples_only on
insert into auth.users(id,email,encrypted_password) select ('00000000-0000-0000-0000-00000000000'||i)::uuid, 'u'||i||'@t.test', 'x' from generate_series(1,4) i;
insert into tenants(id,name,slug) values ('aaaaaaaa-0000-0000-0000-000000000001','ODEF','odef');
insert into tenant_modules select id,m from tenants, (values ('btp'),('materiaux')) v(m);
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner'),
 ('00000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','admin','Admin'),
 ('00000000-0000-0000-0000-000000000003','aaaaaaaa-0000-0000-0000-000000000001','admin','Admin2'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000001','user','Simple');
select seed_default_rules(id), seed_compta(id) from tenants;
insert into tenant_settings(tenant_id) select id from tenants on conflict do nothing;
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client Koffi','{client}');
grant usage on schema public to authenticated;
create or replace function pg_temp.chk(c boolean, m text) returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL %', m; end if; end $$;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
select 'caisses: '||string_agg(name||'/'||kind, ',') from acct_cash_accounts;
select pg_temp.u(2); set role authenticated;
select acct_save_invoice(json_build_object('party_id',(select id from parties limit 1),'pole','btp')::jsonb, '[{"designation":"Travaux","qty":1,"unit_price":5000000,"vat_rate":18,"account_number":"705"}]'::jsonb) as inv \gset
select acct_issue_invoice(:'inv') as num \gset
select pg_temp.chk(:'num' like 'FA-%', 'facture emise');
\echo '== avoir'
do $$ begin perform acct_credit_note((select id from acct_invoices limit 1), 'x'); raise notice 'FAIL motif court'; exception when others then raise notice 'OK motif obligatoire: %', sqlerrm; end $$;
select acct_credit_note((select id from acct_invoices where doc_type='facture'), 'Erreur de prix unitaire') is null as pending \gset
select pg_temp.chk(:'pending'::boolean, 'avoir en attente de validation');
select pg_temp.chk(count(*)=1 and min(status)='pending', 'une demande en attente') from approvals where kind='annulation_facture';
do $$ begin perform acct_credit_note((select id from acct_invoices where doc_type='facture'), 'Erreur de prix unitaire'); raise notice 'FAIL double demande'; exception when others then raise notice 'OK double demande: %', sqlerrm; end $$;
select pg_temp.chk(count(*)=0, 'aucun avoir avant validation') from acct_invoices where doc_type='avoir';
do $$ begin perform decide_approval((select id from approvals where kind='annulation_facture'), true, null); raise notice 'FAIL auto-validation'; exception when others then raise notice 'OK auto-validation admin: %', sqlerrm; end $$;
reset role; select pg_temp.u(1); set role authenticated;
do $$ begin perform decide_approval((select id from approvals where kind='annulation_facture'), true, null); raise notice 'OK owner approuve'; exception when others then raise notice 'FAIL approbation: %', sqlerrm; end $$;
select pg_temp.u(3);
select pg_temp.chk(acct_credit_note((select id from acct_invoices where doc_type='facture'), 'Erreur de prix unitaire') is null, 'autre demandeur ne consomme pas la validation');
select pg_temp.u(2);
select acct_credit_note((select id from acct_invoices where doc_type='facture'), 'Erreur de prix unitaire') is not null as done \gset
select pg_temp.chk(:'done'::boolean, 'avoir cree apres validation');
select pg_temp.chk(count(*)=1, 'un seul avoir apres validation') from acct_invoices where doc_type='avoir';
do $$ begin perform acct_credit_note((select id from acct_invoices where doc_type='facture'), 'Erreur de prix unitaire'); raise notice 'FAIL reutilisation'; exception when others then raise notice 'OK 2e avoir refuse: %', sqlerrm; end $$;
select pg_temp.chk(bool_or(consumed_at is not null), 'approbation consommee') from approvals where kind='annulation_facture';
select pg_temp.chk(reason='Erreur de prix unitaire' and new_values->>'invoice' like 'FA-%', 'audit avoir motif + facture') from audit_log where action='CREDIT_NOTE';
select pg_temp.chk(count(*)>=1, 'audit factures avec motif') from audit_log where entity='acct_invoices' and reason is not null;
\echo '== tresorerie'
select id as c1 from acct_cash_accounts where kind='caisse' limit 1 \gset
select id as c2 from acct_cash_accounts where kind<>'caisse' limit 1 \gset
do $$ begin perform acct_cash_transfer((select id from acct_cash_accounts where kind='caisse' limit 1),(select id from acct_cash_accounts where kind<>'caisse' limit 1),50000,current_date,''); raise notice 'FAIL sans motif'; exception when others then raise notice 'OK transfert motif obligatoire: %', sqlerrm; end $$;
select acct_cash_transfer(:'c1',:'c2',50000,current_date,'Versement banque') is not null as ok \gset
select pg_temp.chk(:'ok'::boolean, 'transfert 50 000 sous seuil (auto)');
select acct_cash_transfer(:'c1',:'c2',2000000,current_date,'Versement banque') is null as pend \gset
select pg_temp.chk(:'pend'::boolean, 'transfert 2 000 000 en attente');
select pg_temp.chk(required_role='admin', 'regle transfert 2M = admin') from approvals where kind='transfert_financier' and status='pending';
select acct_cash_operation('decaissement',:'c1',3000000,current_date,'Achat exceptionnel','605','btp',null,null) is null as pend2 \gset
select pg_temp.chk(:'pend2'::boolean, 'decaissement 3 000 000 en attente');
select acct_cash_operation('encaissement',:'c1',3000000,current_date,'Apport','758','btp',null,null) is not null as ok2 \gset
select pg_temp.chk(:'ok2'::boolean, 'encaissement libre');
reset role; select pg_temp.u(1); set role authenticated;
select decide_approval(id, true, null) from approvals where status='pending' and kind in ('transfert_financier','depense_exceptionnelle');
select pg_temp.u(2);
select acct_cash_transfer(:'c1',:'c2',2000000,current_date,'Versement banque') is not null as ok3 \gset
select pg_temp.chk(:'ok3'::boolean, 'transfert apres validation');
select acct_cash_transfer(:'c1',:'c2',2000000,current_date,'Versement banque') is null as pend3 \gset
select pg_temp.chk(:'pend3'::boolean, 'meme transfert re-demande');
select acct_cash_operation('decaissement',:'c1',3000000,current_date,'Achat exceptionnel','605','btp',null,null) is not null as ok4 \gset
select pg_temp.chk(:'ok4'::boolean, 'decaissement apres validation');
select acct_cash_operation('decaissement',:'c1',3000000,current_date,'Autre libelle','605','btp',null,null) is null as pend4 \gset
select pg_temp.chk(:'pend4'::boolean, 'autre libelle = nouvelle demande');
\echo '== contre-passation'
select id as e1 from acct_entries where source_type is null order by created_at desc limit 1 \gset
do $$ begin perform acct_reverse((select id from acct_entries where source_type is null limit 1), current_date, ''); raise notice 'FAIL contre-passation sans motif'; exception when others then raise notice 'OK motif obligatoire contre-passation: %', sqlerrm; end $$;
select acct_reverse(:'e1', current_date, 'Saisie en double') is not null as okr \gset
select pg_temp.chk(:'okr'::boolean, 'contre-passation');
select pg_temp.chk(reason='Saisie en double', 'audit contre-passation motif') from audit_log where action='REVERSE_ENTRY';
\echo '== journal'
select pg_temp.u(2);
select 'journal: update parties -> '||count(*) from (select 1) x;
update parties set city='Abidjan';
select pg_temp.chk(old_values=jsonb_build_object('city',null) and new_values=jsonb_build_object('city','Abidjan'), 'journal : diff avant/apres') from audit_log where entity='parties' and action='UPDATE';
update parties set city='Abidjan';
select pg_temp.chk(count(*)=1, 'mise a jour sans changement non journalisee') from audit_log where entity='parties' and action='UPDATE';
do $$ begin update audit_log set reason='x'; raise notice 'FAIL audit modifiable'; exception when others then raise notice 'OK audit non modifiable: %', sqlerrm; end $$;
select pg_temp.chk(count(*)>=1, 'audit_search admin') from audit_search(current_date, current_date, 'parties', null, null);
select pg_temp.u(4);
do $$ begin perform audit_search(); raise notice 'FAIL user lit audit'; exception when others then raise notice 'OK user sans acces audit: %', sqlerrm; end $$;
