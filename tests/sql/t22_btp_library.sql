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
grant usage on schema public to authenticated;
create or replace function pg_temp.u(n int) returns void language plpgsql as $$ begin perform set_config('request.jwt.claims', json_build_object('sub','00000000-0000-0000-0000-00000000000'||n,'role','authenticated')::text, false); end $$;
create or replace function pg_temp.chk(c boolean, m text, d text default '') returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice 'OK %', m; else raise notice 'FAIL % %', m, d; end if; end $$;
create or replace function pg_temp.fails(q text, m text) returns void language plpgsql as $$ begin execute q; raise notice 'FAIL % (accepté)', m; exception when others then raise notice 'OK % : %', m, sqlerrm; end $$;
grant execute on function pg_temp.u(int), pg_temp.chk(boolean,text,text), pg_temp.fails(text,text) to authenticated;
set role authenticated; select pg_temp.u(6);
select pg_temp.u(2);
insert into btp_lib_items(code, designation, unit) values ('BET-B25','Béton dosé à 350 kg/m³','m³') returning id as it \gset
insert into btp_lib_components(item_id, kind, label, unit, coef, unit_cost) values (:'it','materiaux','Ciment CPJ 42,5','kg',350,120),(:'it','main_oeuvre','Maçon','h',4,1500);
select pg_temp.chk((select count(*) from btp_lib_components where item_id = :'it') = 2, 'composants saisis avant validation');
update btp_lib_components set coef = 360 where item_id = :'it' and kind = 'materiaux';
select pg_temp.chk((select coef from btp_lib_components where item_id = :'it' and kind='materiaux') = 360, 'composant modifiable tant que non validé');
select pg_temp.u(5);
select pg_temp.fails($q$select btp_lib_validate((select id from btp_lib_items limit 1))$q$, 'validation réservée aux responsables');
select pg_temp.u(2);
select btp_lib_validate(:'it');
select pg_temp.chk((select validated from btp_lib_items where id = :'it'), 'élément validé');
select pg_temp.fails($q$update btp_lib_components set coef = 1 where kind='materiaux'$q$, 'composant figé après validation');
select pg_temp.fails($q$insert into btp_lib_components(item_id, kind, label, unit, coef, unit_cost) select id,'materiel','Bétonnière','h',1,500 from btp_lib_items limit 1$q$, 'ajout de composant refusé');
select pg_temp.u(1);
select pg_temp.fails($q$delete from btp_lib_components where kind='main_oeuvre'$q$, 'suppression de composant refusée (même direction)');
select pg_temp.u(2);
select pg_temp.fails($q$update btp_lib_items set designation = 'Autre' where code='BET-B25'$q$, 'élément figé après validation');
select btp_lib_duplicate(:'it', 'bet-b25-v2') as it2 \gset
select pg_temp.chk((select not validated and designation = 'Béton dosé à 350 kg/m³' from btp_lib_items where id = :'it2'), 'copie non validée');
select pg_temp.chk((select count(*) from btp_lib_components where item_id = :'it2') = 2, 'composants copiés');
update btp_lib_components set coef = 340 where item_id = :'it2' and kind = 'materiaux';
select pg_temp.chk((select coef from btp_lib_components where item_id = :'it2' and kind='materiaux') = 340, 'copie modifiable');
select pg_temp.chk((select coef from btp_lib_components where item_id = :'it' and kind='materiaux') = 360, 'original inchangé');
select pg_temp.fails($q$select btp_lib_duplicate((select id from btp_lib_items where code='BET-B25'), 'BET-B25-V2')$q$, 'code en doublon refusé');
select pg_temp.fails($q$select btp_lib_duplicate((select id from btp_lib_items where code='BET-B25'), 'a b')$q$, 'code invalide refusé');
select pg_temp.u(3);
select pg_temp.fails($q$select btp_lib_duplicate((select id from btp_lib_items limit 1), 'X1')$q$, 'lecteur : duplication refusée');
select pg_temp.u(1);
select pg_temp.chk((select count(*) from btp_lib_items where code like 'BET%') = 2, 'direction : voit la bibliothèque');
delete from btp_lib_items where code = 'BET-B25-V2';
select pg_temp.chk((select count(*) from btp_lib_components where item_id = :'it2') = 0, 'suppression en cascade autorisée (admin)');
select pg_temp.u(4);
select pg_temp.chk((select count(*) from btp_lib_items) = 0, 'isolation inter-tenants');
