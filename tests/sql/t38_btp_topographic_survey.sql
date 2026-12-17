\set ON_ERROR_STOP off
\pset tuples_only on
create or replace function pg_temp.chk(c boolean, m text, d text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, d; end if; end $$;
create or replace function pg_temp.fails(q text, m text) returns void language plpgsql as $$ begin execute q; raise notice 'FAIL % (accepté)', m; exception when others then raise notice 'OK % : %', m, sqlerrm; end $$;
insert into auth.users(id,email,encrypted_password) values
 ('00000000-0000-0000-0000-000000000001','j33-owner@t.test','x'),
 ('00000000-0000-0000-0000-000000000004','j33-other@t.test','x');
insert into tenants(id,name,slug) values
 ('aaaaaaaa-0000-0000-0000-000000000001','ODEF J33','odef-j33'),
 ('aaaaaaaa-0000-0000-0000-000000000002','Autre J33','autre-j33');
insert into tenant_modules select id,'btp' from tenants;
insert into profiles(id,tenant_id,role,full_name) values
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-0000-0000-0000-000000000001','owner','Owner J33'),
 ('00000000-0000-0000-0000-000000000004','aaaaaaaa-0000-0000-0000-000000000002','owner','Owner autre');
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
grant execute on function pg_temp.u(int), pg_temp.chk(boolean,text,text), pg_temp.fails(text,text) to authenticated;
set role authenticated;
select pg_temp.u(1);
insert into btp_projects(name,kind) values ('Projet topo J33','autre') returning id as pid \gset
insert into btp_survey_sessions(project_id,survey_code,method,operator_name,coordinate_reference,horizontal_epsg,vertical_datum)
 values (:'pid','LEV-001','gnss','Equipe topo','WGS 84 / UTM zone 30N',32630,'Datum altimétrique local documenté')
 returning id as sid \gset
insert into btp_survey_points(project_id,session_id,point_code,point_kind,easting_m,northing_m,elevation_m,horizontal_accuracy_mm,vertical_accuracy_mm)
 values
 (:'pid',:'sid','B01','control',600000,5000000,100,5,8),
 (:'pid',:'sid','B02','control',600100,5000000,101,5,8),
 (:'pid',:'sid','P001','terrain',600050,5000050,102,10,15);
select pg_temp.fails(format($q$update btp_survey_sessions set status='validated' where id=%L$q$, :'sid'),'validation directe interdite');
select public.btp_survey_session_validate(:'sid');
select pg_temp.chk((select status='validated' and validated_by=auth.uid() from btp_survey_sessions where id=:'sid'),'session validée et signée');
select pg_temp.fails(format($q$insert into btp_survey_points(project_id,session_id,point_code,point_kind,easting_m,northing_m,elevation_m,horizontal_accuracy_mm,vertical_accuracy_mm) values (%L,%L,'P002','terrain',600020,5000020,100,5,5)$q$, :'pid',:'sid'),'ajout après validation interdit');
select pg_temp.fails(format($q$update btp_survey_points set elevation_m=999 where point_code='P001' and session_id=%L$q$, :'sid'),'modification après validation interdite');
select public.btp_survey_inverse(
 (select id from btp_survey_points where session_id=:'sid' and point_code='B01'),
 (select id from btp_survey_points where session_id=:'sid' and point_code='B02')
) as inv \gset
select pg_temp.chk((select outputs->>'horizontal_distance_m'='100.0000' and outputs->>'delta_elevation_m'='1.0000' from btp_survey_computations where id=:'inv'),'inverse topo : distance horizontale et delta Z');
select pg_temp.chk((select outputs->>'bearing_deg_from_north_clockwise'='90.000000' from btp_survey_computations where id=:'inv'),'gisement depuis le nord : 90 degrés');
select pg_temp.fails(format($q$select public.btp_survey_inverse(%L,%L)$q$,
 (select id from btp_survey_points where session_id=:'sid' and point_code='B01'),
 (select id from btp_survey_points where session_id=:'sid' and point_code='P001')),'le point cible doit être dans la même session mais le calcul reste autorisé');
select pg_temp.u(4);
select pg_temp.chk((select count(*)=0 from btp_survey_sessions),'isolation inter-tenants');
reset role;
select pg_temp.chk((select count(*)>=5 from audit_log where entity in ('btp_survey_sessions','btp_survey_points','btp_survey_computations')),'audit des levés et calculs topographiques');
