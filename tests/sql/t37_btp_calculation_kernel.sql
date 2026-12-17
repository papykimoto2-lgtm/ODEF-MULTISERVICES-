\\set ON_ERROR_STOP off
\\pset tuples_only on
create or replace function pg_temp.chk(c boolean, m text, d text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, d; end if; end $$;
create or replace function pg_temp.fails(q text, m text) returns void language plpgsql as $$ begin execute q; raise notice 'FAIL % (accepté)', m; exception when others then raise notice 'OK % : %', m, sqlerrm; end $$;
insert into auth.users(id,email,encrypted_password) values
 ('00000000-0000-0000-0000-000000000001','j32-owner@t.test','x'),
 ('00000000-0000-0000-0000-000000000004','j32-other@t.test','x');
insert into tenants(id,name,slug) values
 ('aaaaaaaa-0000-0000-0000-000000000001','ODEF J32','odef-j32'),
 ('aaaaaaaa-0000-0000-0000-000000000002','Autre J32','autre-j32');
insert into tenant_modules select id,'btp' from tenants;
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner J32'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000002','owner','Owner autre');
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
grant execute on function pg_temp.u(int), pg_temp.chk(boolean,text,text), pg_temp.fails(text,text) to authenticated;
set role authenticated;
select pg_temp.u(1);
insert into btp_projects(name,kind) values ('Projet calculs J32','autre') returning id as pid \\gset
select public.btp_calculate(:'pid','volume_prism','{"n":4,"length_m":0.5,"width_m":0.5,"height_m":3}'::jsonb,'Poteaux BA, dimensions géométriques relevées','NOTE-EXE-001') as c1 \\gset
select pg_temp.chk((select outputs->>'volume_m3'='3.000000' from btp_calculations where id=:'c1'),'volume prisme : 3 m3');
select public.btp_calculate(:'pid','earthwork_average_end_area','{"area_start_m2":10,"area_end_m2":14,"length_m":20}'::jsonb,'Cubature par moyenne des aires extrêmes','NOTE-TOPO-001') as c2 \\gset
select pg_temp.chk((select outputs->>'volume_m3'='240.000000' from btp_calculations where id=:'c2'),'cubature : 240 m3');
select public.btp_calculate(:'pid','rebar_mass','{"diameter_mm":12,"length_m":10,"quantity":2}'::jsonb,'Estimation théorique masse linéique acier','NOTE-ARM-001') as c3 \\gset
select pg_temp.chk((select outputs->>'mass_kg'='17.777778' from btp_calculations where id=:'c3'),'masse acier : formule d2/162');
select public.btp_calculate(:'pid','longitudinal_slope','{"delta_elevation_m":-0.5,"horizontal_distance_m":10}'::jsonb,'Pente longitudinale signée entre deux profils','NOTE-ROUTE-001') as c4 \\gset
select pg_temp.chk((select outputs->>'slope_percent'='-5.000000' from btp_calculations where id=:'c4'),'pente signée : -5 %');
select public.btp_calculate(:'pid','manning_open_channel','{"roughness_n":0.013,"area_m2":2,"hydraulic_radius_m":0.5,"slope_m_m":0.001}'::jsonb,'Estimation hydraulique uniforme, Manning-Strickler','NOTE-HYD-001') as c5 \\gset
select pg_temp.chk((select (outputs->>'discharge_m3_s')::numeric>0 from btp_calculations where id=:'c5'),'Manning : débit positif calculé');
select pg_temp.fails(format($q$select public.btp_calculate(%L,'volume_prism','{"n":1,"length_m":0,"width_m":1,"height_m":1}'::jsonb,'dimensions invalides')$q$, :'pid'),'dimension nulle refusée');
select pg_temp.fails(format($q$select public.btp_calculate(%L,'volume_prism','{"n":1,"length_m":1}'::jsonb,'paramètres incomplets')$q$, :'pid'),'paramètres incomplets refusés');
select pg_temp.fails(format($q$select public.btp_calculate(%L,'formule_inconnue','{}'::jsonb,'test formule')$q$, :'pid'),'formule inconnue refusée');
select pg_temp.fails(format($q$insert into btp_calculations(project_id,formula_code,inputs,outputs,units,assumptions) values (%L,'volume_prism','{}','{}','{}','direct insert')$q$, :'pid'),'insertion directe interdite');
select public.btp_calculation_review(:'c1','validated','Vérification indépendante effectuée') ;
select pg_temp.chk((select status='validated' and reviewed_by=auth.uid() from btp_calculations where id=:'c1'),'revue technique tracée');
select pg_temp.fails(format($q$select public.btp_calculation_review(%L,'validated','double revue')$q$, :'c1'),'double revue interdite');
select pg_temp.fails(format($q$update btp_calculations set outputs='{}' where id=%L$q$, :'c2'),'résultat immuable');
select pg_temp.u(4);
select pg_temp.chk((select count(*)=0 from btp_calculations),'isolation inter-tenants');
reset role;
select pg_temp.chk((select count(*)=5 from audit_log where entity='btp_calculations'),'audit des calculs et de la revue');
