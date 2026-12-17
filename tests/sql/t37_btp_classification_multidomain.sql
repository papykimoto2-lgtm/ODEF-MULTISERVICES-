\set ON_ERROR_STOP off
\pset tuples_only on
create or replace function pg_temp.chk(c boolean, m text, detail text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, detail; end if; end $$;
create or replace function pg_temp.fails(q text, m text) returns void language plpgsql as $$ begin execute q; raise notice 'FAIL % (accepté)', m; exception when others then raise notice 'OK % : %', m, sqlerrm; end $$;
insert into auth.users(id,email,encrypted_password) values
 ('00000000-0000-0000-0000-000000000001','j31-owner@t.test','x'),
 ('00000000-0000-0000-0000-000000000004','j31-other@t.test','x');
insert into tenants(id,name,slug) values
 ('aaaaaaaa-0000-0000-0000-000000000001','ODEF J31','odef-j31'),
 ('aaaaaaaa-0000-0000-0000-000000000002','Autre J31','autre-j31');
insert into tenant_modules select id,'btp' from tenants;
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner J31'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000002','owner','Owner autre');
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
grant execute on function pg_temp.u(int), pg_temp.chk(boolean,text,text), pg_temp.fails(text,text) to authenticated;
set role authenticated;
select pg_temp.u(1);
insert into btp_projects(name,kind) values ('Projet multi-domaines J31','autre') returning id as pid \gset
insert into btp_project_classifications(project_id,domain_code,discipline_code,is_primary) values
 (:'pid','terrassements_amenagements','plateformes',true),
 (:'pid','routes_voiries','chaussees',false),
 (:'pid','hydraulique_assainissement','drainage',false);
select pg_temp.chk((select count(*)=3 from btp_project_classifications where project_id=:'pid'),'un projet accepte plusieurs domaines et disciplines');
select pg_temp.chk((select count(*)=8 from btp_domain_catalog),'catalogue des 8 domaines charge');
select pg_temp.chk((select count(*)=24 from btp_discipline_catalog),'catalogue des 24 disciplines charge');
select pg_temp.fails(format($q$insert into btp_project_classifications(project_id,domain_code,discipline_code) values (%L,'routes_voiries','drainage')$q$, :'pid'),'discipline incompatible avec le domaine refusee');
select pg_temp.fails(format($q$insert into btp_project_classifications(project_id,domain_code,discipline_code) values (%L,'routes_voiries','chaussees')$q$, :'pid'),'classification discipline en doublon refuse');
select pg_temp.fails(format($q$insert into btp_project_classifications(project_id,domain_code,discipline_code,is_primary) values (%L,'ouvrages_art','ponts',true)$q$, :'pid'),'second domaine principal refuse');
select pg_temp.fails(format($q$insert into btp_project_classifications(project_id,domain_code) values (%L,'domaine_inconnu')$q$, :'pid'),'domaine inconnu refuse');
select pg_temp.u(4);
select pg_temp.chk((select count(*)=0 from btp_project_classifications),'isolation inter-tenants');
select pg_temp.chk((select count(*)=8 from btp_domain_catalog),'catalogue reference consultable par tenant autorise');
reset role;
select pg_temp.chk((select count(*)=3 from audit_log where entity='btp_project_classifications'),'journal audit des classifications');
