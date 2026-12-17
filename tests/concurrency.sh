#!/usr/bin/env bash
# Concurrence : deux sessions affectent la même personne le même jour ; une seule doit réussir.
# Usage : PGHOST=… PGPORT=… PGUSER=… tests/concurrency.sh
set -u
cd "$(dirname "$0")/.."
db="erp_conc_$$"
psql -qX -d postgres -c "create database $db" >/dev/null || exit 2
trap 'psql -qX -d postgres -c "drop database $db" >/dev/null' EXIT
P="psql -qX -d $db -v ON_ERROR_STOP=1"
{ $P -f tests/sql/00_platform.sql && $P -f supabase/dist/all_0001_0034.sql; } >/dev/null 2>&1 || { echo "FAIL chargement schéma"; exit 1; }
$P >/dev/null <<'SQL'
insert into auth.users(id,email,encrypted_password) values ('00000000-0000-0000-0000-000000000002','m@t.test','x');
insert into tenants(id,name,slug) values ('aaaaaaaa-0000-0000-0000-000000000001','ODEF','odef');
insert into tenant_modules select id,'transport' from tenants;
insert into profiles(id,tenant_id,role,full_name) values ('00000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000001','manager','M');
insert into user_modules values ('00000000-0000-0000-0000-000000000002','transport','write');
grant usage on schema public to authenticated;
insert into trp_vehicles(tenant_id,plate,name,kind,capacity_t) values ('aaaaaaaa-0000-0000-0000-000000000001','1111 AA 01','V1','camion',5),('aaaaaaaa-0000-0000-0000-000000000001','2222 AA 01','V2','camion',5);
insert into trp_drivers(tenant_id,name,licence_expiry,medical_expiry) values ('aaaaaaaa-0000-0000-0000-000000000001','Chauffeur','2099-01-01','2099-01-01'),('aaaaaaaa-0000-0000-0000-000000000001','Aide','2099-01-01','2099-01-01');
insert into parties(tenant_id,name,roles) values ('aaaaaaaa-0000-0000-0000-000000000001','Client','{client}');
insert into trp_trips(tenant_id,vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price)
  select 'aaaaaaaa-0000-0000-0000-000000000001'::uuid, (select id from trp_vehicles where plate='1111 AA 01'), null::uuid, (select id from parties limit 1), current_date, 'Abidjan','Bouake','Sacs',1
  union all select 'aaaaaaaa-0000-0000-0000-000000000001'::uuid, (select id from trp_vehicles where plate='2222 AA 01'), null::uuid, (select id from parties limit 1), current_date, 'Abidjan','Daloa','Sacs',1;
SQL
run() { # $1 = trip destination ; pg_sleep dans la transaction pour forcer le chevauchement
  psql -qXAt -d $db -v ON_ERROR_STOP=0 <<SQL 2>&1
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
begin;
select public.trp_crew_set((select id from public.trp_trips where destination='$1'), (select id from public.trp_drivers where name='Aide'), 'manutentionnaire');
select pg_sleep(1.5);
commit;
SQL
}
run Bouake > /tmp/conc_a.$$ & run Daloa > /tmp/conc_b.$$ & wait
n=$(psql -qXAt -d $db -c "select count(*) from trp_trip_crew")
rm -f /tmp/conc_a.$$ /tmp/conc_b.$$
# Scénario 2 : deux créations de voyage simultanées (même véhicule, même jour) — chemin de planification/changement de date
ins() {
  psql -qXAt -d $db -v ON_ERROR_STOP=0 <<SQL >/dev/null 2>&1
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
begin;
insert into public.trp_trips(vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values ((select id from public.trp_vehicles where plate='1111 AA 01'),(select id from public.parties limit 1),current_date+5,'Abidjan','$1','Sacs',1);
select pg_sleep(1.5);
commit;
SQL
}
ins Man & ins Odienne & wait
m=$(psql -qXAt -d $db -c "select count(*) from trp_trips where trip_date = current_date+5 and vehicle_id = (select id from trp_vehicles where plate='1111 AA 01')")
if [ "$m" != 1 ]; then echo "FAIL concurrence voyages : $m voyages (attendu 1)"; exit 1; fi
echo "PASS concurrence voyages : 1 voyage sur 2 créations simultanées"
# Scénario 3 (J28) : deux positions simultanées dans une même zone → une seule entrée de géofence
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into trp_drivers(tenant_id,name,licence_expiry,medical_expiry) values ('aaaaaaaa-0000-0000-0000-000000000001','Conc Geo','2099-01-01','2099-01-01');
insert into trp_trips(tenant_id,vehicle_id,driver_id,customer_id,trip_date,origin,destination,cargo,price,status)
  select 'aaaaaaaa-0000-0000-0000-000000000001'::uuid,(select id from trp_vehicles where plate='2222 AA 01'),(select id from trp_drivers where name='Conc Geo'),(select id from parties limit 1),current_date+3,'Abidjan','Yamoussoukro','Sacs',1,'planifie';
SQL
GT=$(psql -qXAt -d $db -c "select id from trp_trips where destination='Yamoussoukro'")
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
select trp_start_trip('$GT');
select trp_geofence_save(null,'Zone conc','client',5.34,-4.08,300);
SQL
pos() {
  psql -qXAt -d $db -v ON_ERROR_STOP=0 <<SQL >/dev/null 2>&1
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
begin;
select trp_position_report('$GT', 5.3401, -4.0801, now() - interval '$1 seconds', 'gps', 10);
select pg_sleep(1.5);
commit;
SQL
}
pos 20 & pos 10 & wait
g=$(psql -qXAt -d $db -c "select count(*) from trp_trip_events where kind='geofence_entree'")
if [ "$g" != 1 ]; then echo "FAIL concurrence géofence : $g entrées (attendu 1)"; exit 1; fi
echo "PASS concurrence géofence : 1 entrée sur 2 positions simultanées"
# Scénario 4 (J29) : même justificatif saisi en simultané → une seule dépense ; double validation simultanée → une seule, coût du voyage non cumulé
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into auth.users(id,email,encrypted_password) values ('00000000-0000-0000-0000-000000000007','m7@t.test','x'),('00000000-0000-0000-0000-000000000008','m8@t.test','x');
insert into profiles(id,tenant_id,role,full_name) values ('00000000-0000-0000-0000-000000000007','aaaaaaaa-0000-0000-0000-000000000001','manager','M7'),('00000000-0000-0000-0000-000000000008','aaaaaaaa-0000-0000-0000-000000000001','manager','M8');
insert into user_modules values ('00000000-0000-0000-0000-000000000007','transport','write'),('00000000-0000-0000-0000-000000000008','transport','write');
SQL
exp() { # $1 = montant
  psql -qXAt -d $db -v ON_ERROR_STOP=0 <<SQL >/dev/null 2>&1
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
begin;
select trp_expense_save(null,(select id from trp_vehicles where plate='1111 AA 01'),null,current_date,'peage',$1,null,null,false,null,'CC-1',null,null,null);
select pg_sleep(1.5);
commit;
SQL
}
exp 4000 & exp 4100 & wait
x=$(psql -qXAt -d $db -c "select count(*) from trp_expenses where receipt_ref = 'CC-1'")
if [ "$x" != 1 ]; then echo "FAIL concurrence justificatif : $x dépenses (attendu 1)"; exit 1; fi
echo "PASS concurrence justificatif : 1 dépense sur 2 saisies simultanées du même ticket"
EID=$(psql -qXAt -d $db -c "select id from trp_expenses where receipt_ref = 'CC-1'")
TID=$(psql -qXAt -d $db -c "select id from trp_trips where destination='Bouake'")
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
select trp_expense_save(null,(select id from trp_vehicles where plate='1111 AA 01'),'$TID',current_date,'carburant',30000,35,500,true,null,'CC-2',null,null,null);
SQL
FID=$(psql -qXAt -d $db -c "select id from trp_expenses where receipt_ref = 'CC-2'")
rev() { # $1 = utilisateur
  psql -qXAt -d $db -v ON_ERROR_STOP=0 <<SQL >/dev/null 2>&1
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-00000000000$1","role":"authenticated"}',false);
begin;
select trp_expense_review('$FID','valide');
select pg_sleep(1.5);
commit;
SQL
}
rev 7 & rev 8 & wait
v=$(psql -qXAt -d $db -c "select count(*) from trp_expenses where id = '$FID' and status = 'valide'")
c=$(psql -qXAt -d $db -c "select fuel_cost from trp_trips where id = '$TID'")
a=$(psql -qXAt -d $db -c "select count(*) from audit_log where entity = 'trp_expenses' and entity_id = '$FID' and action = 'UPDATE'")
if [ "$v" != 1 ] || [ "$c" != 30000 ] || [ "$a" != 1 ]; then echo "FAIL concurrence validation : valide=$v coût=$c mises à jour=$a (attendu 1 / 30000 / 1)"; exit 1; fi
echo "PASS concurrence validation : 1 validation sur 2, coût du voyage 30 000 (non cumulé)"
# Scénario 5 (J30) : démarrage de voyage et démarrage de maintenance simultanés sur un même véhicule → un seul gagne ; double clôture → un seul coût
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into trp_vehicles(tenant_id,plate,name,kind,capacity_t) values ('aaaaaaaa-0000-0000-0000-000000000001','3333 AA 03','V3','camion',5);
insert into trp_trips(tenant_id,vehicle_id,customer_id,trip_date,origin,destination,cargo,price)
  values ('aaaaaaaa-0000-0000-0000-000000000001',(select id from trp_vehicles where plate='3333 AA 03'),(select id from parties limit 1),current_date,'Abidjan','Korhogo','Sacs',1000);
SQL
V3=$(psql -qXAt -d $db -c "select id from trp_vehicles where plate='3333 AA 03'")
T3=$(psql -qXAt -d $db -c "select id from trp_trips where destination='Korhogo'")
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
select trp_maint_order_open('$V3','correctif','Panne conc','x',null,current_date,current_date + 1);
SQL
O3=$(psql -qXAt -d $db -c "select id from trp_maintenance_orders where title = 'Panne conc'")
act() { # $1 = requête
  psql -qXAt -d $db -v ON_ERROR_STOP=0 <<SQL >/dev/null 2>&1
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
begin;
$1
select pg_sleep(1.5);
commit;
SQL
}
act "select trp_start_trip('$T3');" & sleep 0.4; act "select trp_maint_order_start('$O3');" & wait   # le voyage prend le verrou en premier
w=$(psql -qXAt -d $db -c "select (select count(*) from trp_trips where id = '$T3' and status = 'en_cours') + (select count(*) from trp_maintenance_orders where id = '$O3' and status = 'en_cours')")
st=$(psql -qXAt -d $db -c "select status from trp_vehicles where id = '$V3'")
if [ "$w" != 1 ]; then echo "FAIL concurrence maintenance/voyage : $w démarrages (attendu 1), véhicule $st"; exit 1; fi
echo "PASS concurrence maintenance/voyage : 1 démarrage sur 2 (véhicule $st)"
# double clôture d'un même ordre
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
update trp_trips set status = 'annule' where id = '$T3';
update trp_vehicles set status = 'disponible' where id = '$V3';
update trp_maintenance_orders set status = 'annule', cancel_reason = 'reset test', closed_by = null where id = '$O3' and status <> 'en_cours';
SQL
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
select trp_maint_order_open('$V3','correctif','Panne clôture','x',null,current_date,current_date + 1);
SQL
O4=$(psql -qXAt -d $db -c "select id from trp_maintenance_orders where title = 'Panne clôture'")
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
set role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-0000-0000-000000000002","role":"authenticated"}',false);
select trp_maint_order_start('$O4');
SQL
act "select trp_maint_order_close('$O4', null, 10000, 5000, 'F-C1', null);" & act "select trp_maint_order_close('$O4', null, 10000, 5000, 'F-C2', null);" & wait
k=$(psql -qXAt -d $db -c "select count(*) from trp_costs where maintenance_order_id = '$O4'")
if [ "$k" != 1 ]; then echo "FAIL concurrence clôture : $k coûts (attendu 1)"; exit 1; fi
echo "PASS concurrence clôture : 1 coût sur 2 clôtures simultanées"
# Scénario 6 (J31) : deux chargements simultanés dépassant le stock → un seul réussit, stock jamais négatif
M='00000000-0000-0000-0000-000000000002'
q() { psql -qXAt -d $db -v ON_ERROR_STOP=1 -c "set role authenticated; select set_config('request.jwt.claims','{\"sub\":\"$M\",\"role\":\"authenticated\"}',false); $1" | tail -1; }
W1=$(q "select trp_wh_save(null,'CC1','Entrepôt conc','propre',null,null,null,null);")
I1=$(q "select trp_wh_item_save(null,'CONC-1','Article conc','sac',null);")
q "select trp_wh_receive('$W1','$I1',100,'BR-CONC');" >/dev/null
V1=$(psql -qXAt -d $db -c "select id from trp_vehicles where plate='1111 AA 01'")
V2=$(psql -qXAt -d $db -c "select id from trp_vehicles where plate='2222 AA 01'")
T1=$(psql -qXAt -d $db -c "select id from trp_trips where destination='Bouake'")
T2=$(psql -qXAt -d $db -c "select id from trp_trips where destination='Daloa'")
TRA=$(q "select trp_tour_create('$T1','$W1');")
TRB=$(q "select trp_tour_create('$T2','$W1');")
for TR in $TRA $TRB; do q "select trp_stop_add('$TR','Client','Plateau',null,null,null,null,'[{\"item\":\"$I1\",\"qty\":60}]'::jsonb);" >/dev/null; done
act "select trp_tour_load('$TRA');" & act "select trp_tour_load('$TRB');" & wait
ch=$(psql -qXAt -d $db -c "select count(*) from trp_tours where status = 'chargee'")
sq=$(psql -qXAt -d $db -c "select qty::int from trp_wh_stock where warehouse_id = '$W1'")
bal=$(psql -qXAt -d $db -c "select count(*) from trp_wh_balance_check")
if [ "$ch" != 1 ] || [ "$sq" != 40 ] || [ "$bal" != 0 ]; then echo "FAIL concurrence chargement : $ch chargées, stock $sq, écarts $bal (attendu 1, 40, 0)"; exit 1; fi
echo "PASS concurrence chargement : 1 tournée sur 2, stock 40, registre cohérent"
# Scénario 7 (J31) : deux transferts simultanés drainant le même stock → un seul réussit
W2=$(q "select trp_wh_save(null,'CC2','Entrepôt conc 2','propre',null,null,null,null);")
act "select trp_wh_transfer('$W1','$W2','$I1',30);" & act "select trp_wh_transfer('$W1','$W2','$I1',30);" & wait
a=$(psql -qXAt -d $db -c "select qty::int from trp_wh_stock where warehouse_id = '$W1'")
b=$(psql -qXAt -d $db -c "select coalesce(sum(qty),0)::int from trp_wh_stock where warehouse_id = '$W2'")
bal=$(psql -qXAt -d $db -c "select count(*) from trp_wh_balance_check")
if [ "$a" != 10 ] || [ "$b" != 30 ] || [ "$bal" != 0 ]; then echo "FAIL concurrence transfert : source $a, cible $b, écarts $bal (attendu 10, 30, 0)"; exit 1; fi
echo "PASS concurrence transfert : 1 transfert sur 2, stock jamais négatif"
# Scénario 8 (J31) : double livraison simultanée du même arrêt → une seule
TRL=$TRA
ST=$(psql -qXAt -d $db -c "select id from trp_stops where tour_id = '$TRL'")
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
update trp_trips set status = 'en_cours' where id = '$T1';
update trp_tours set status = 'en_cours' where id = '$TRL';
SQL
act "select trp_stop_deliver('$ST', null, 'Réceptionnaire A');" & act "select trp_stop_deliver('$ST', null, 'Réceptionnaire B');" & wait
ev=$(psql -qXAt -d $db -c "select count(*) from trp_trip_events where kind = 'livraison' and trip_id = '$T1'")
if [ "$ev" != 1 ]; then echo "FAIL concurrence livraison : $ev preuves (attendu 1)"; exit 1; fi
echo "PASS concurrence livraison : 1 preuve sur 2 livraisons simultanées"
# Scénario 9 (J32) : même lot hors ligne envoyé deux fois en simultané (réseau instable) → une seule application
OP=$(cat /proc/sys/kernel/random/uuid)
BATCH="[{\"op_id\":\"$OP\",\"kind\":\"event\",\"trip\":\"$T1\",\"event_kind\":\"note\",\"note\":\"Note hors ligne unique\"}]"
act "select trp_sync_apply('$BATCH'::jsonb);" & act "select trp_sync_apply('$BATCH'::jsonb);" & wait
ne=$(psql -qXAt -d $db -c "select count(*) from trp_trip_events where note = 'Note hors ligne unique'")
nl=$(psql -qXAt -d $db -c "select count(*) from trp_sync_ops where op_id = '$OP' and status = 'applied'")
if [ "$ne" != 1 ] || [ "$nl" != 1 ]; then echo "FAIL concurrence synchronisation : $ne événements, $nl entrées (attendu 1, 1)"; exit 1; fi
echo "PASS concurrence synchronisation : lot rejoué en simultané appliqué une seule fois"
# Scénario 10 (J33) : deux demandes de transport simultanées pour la même vente → un seul ordre
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into tenant_modules select id,'materiaux' from tenants on conflict do nothing;
insert into user_modules values ('$M','materiaux','write') on conflict do nothing;
insert into mat_products(tenant_id,ref,name,unit,sale_price,stock_qty) values ('aaaaaaaa-0000-0000-0000-000000000001','CONC-M','Matériau conc','sac',1000,100);
SQL
PR=$(psql -qXAt -d $db -c "select id from mat_products where ref='CONC-M'")
CU=$(psql -qXAt -d $db -c "select id from parties limit 1")
SL=$(q "select mat_save_sale(jsonb_build_object('channel','livraison','customer_id','$CU','delivery_address','Zone conc'), jsonb_build_array(jsonb_build_object('product_id','$PR','qty',5,'unit_price',1000)));")
q "select mat_confirm_sale('$SL');" >/dev/null
act "select ops_sale_request_transport('$SL');" & act "select ops_sale_request_transport('$SL');" & wait
no=$(psql -qXAt -d $db -c "select count(*) from trp_orders where source_id = '$SL'")
if [ "$no" != 1 ]; then echo "FAIL concurrence demande de transport : $no ordres (attendu 1)"; exit 1; fi
echo "PASS concurrence demande de transport : 1 ordre sur 2 demandes simultanées"
if [ "$n" = 1 ]; then echo "PASS concurrence : 1 affectation sur 2 tentatives simultanées"; else echo "FAIL concurrence : $n affectations (attendu 1)"; exit 1; fi
# Scénario 11 (J34) : deux facturations simultanées du même voyage livré → une seule facture
O='00000000-0000-0000-0000-000000000001'
VB=$(psql -qXAt -d $db -c "select id from trp_vehicles limit 1")
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into auth.users(id,email,encrypted_password) values ('$O','o@t.test','x');
select seed_compta('aaaaaaaa-0000-0000-0000-000000000001');
insert into profiles(id,tenant_id,role,full_name) values ('$O','aaaaaaaa-0000-0000-0000-000000000001','owner','O');
insert into trp_trips(tenant_id,vehicle_id,customer_id,trip_date,origin,destination,cargo,price,status,delivered_at) values ('aaaaaaaa-0000-0000-0000-000000000001','$VB','$CU',current_date - 30,'Abidjan','Facturation conc','Sacs',7000,'livre',now());
SQL
TF=$(psql -qXAt -d $db -c "select id from trp_trips where destination = 'Facturation conc'")
inv() { psql -qXAt -d $db -c "set role authenticated; select set_config('request.jwt.claims','{\"sub\":\"$O\",\"role\":\"authenticated\"}',false); select trp_invoice_trips(array['$TF']::uuid[]); select pg_sleep(1.5);" >/dev/null 2>/tmp/inv.err; }
inv & inv & wait
ni=$(psql -qXAt -d $db -c "select count(*) from acct_invoices where pole = 'transport' and id in (select invoice_id from trp_trips where id = '$TF')")
nl=$(psql -qXAt -d $db -c "select count(*) from acct_invoice_lines where designation like '%Facturation conc%'")
if [ "$ni" != 1 ] || [ "$nl" != 1 ]; then echo "FAIL concurrence facturation : $ni facture liée, $nl lignes (attendu 1, 1)"; exit 1; fi
echo "PASS concurrence facturation : 1 facture sur 2 demandes simultanées"
# Scénario 12 (J36) : deux contrats qui se chevauchent activés en simultané → un seul actif
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into trp_contracts(tenant_id,customer_id,label,valid_from,valid_to) values ('aaaaaaaa-0000-0000-0000-000000000001','$CU','Contrat conc A',current_date,current_date+100),('aaaaaaaa-0000-0000-0000-000000000001','$CU','Contrat conc B',current_date+10,current_date+200);
insert into trp_rate_lines(tenant_id,contract_id,origin,destination,basis,unit_price) select tenant_id,id,'Abidjan','Bouake','voyage',1000 from trp_contracts where label like 'Contrat conc%';
SQL
KA=$(psql -qXAt -d $db -c "select id from trp_contracts where label='Contrat conc A'"); KB=$(psql -qXAt -d $db -c "select id from trp_contracts where label='Contrat conc B'")
act2() { psql -qXAt -d $db -c "set role authenticated; select set_config('request.jwt.claims','{\"sub\":\"$O\",\"role\":\"authenticated\"}',false); select trp_contract_activate('$1'); select pg_sleep(1.5);" >/dev/null 2>&1; }
act2 "$KA" & act2 "$KB" & wait
na=$(psql -qXAt -d $db -c "select count(*) from trp_contracts where label like 'Contrat conc%' and status = 'actif'")
if [ "$na" != 1 ]; then echo "FAIL concurrence contrats : $na actifs (attendu 1)"; exit 1; fi
echo "PASS concurrence contrats : 1 contrat actif sur 2 activations chevauchantes"
# Scénario 13 (J37) : dépôt de déclaration simultané sur le même dossier de transit → un seul événement
psql -qX -d $db -v ON_ERROR_STOP=1 >/dev/null <<SQL
insert into trp_transit_files(tenant_id,number,direction,origin_country,destination_country,goods_desc,declaration_no) values ('aaaaaaaa-0000-0000-0000-000000000001','TRN-CONC-1','import','Côte d''Ivoire','Burkina Faso','Marchandise conc','DEC-CONC');
SQL
TFL=$(psql -qXAt -d $db -c "select id from trp_transit_files where number = 'TRN-CONC-1'")
adv() { psql -qXAt -d $db -c "set role authenticated; select set_config('request.jwt.claims','{\"sub\":\"$O\",\"role\":\"authenticated\"}',false); select trp_transit_advance('$TFL','depot_declaration'); select pg_sleep(1.5);" >/dev/null 2>&1; }
adv & adv & wait
ne=$(psql -qXAt -d $db -c "select count(*) from trp_transit_events where file_id = '$TFL' and kind = 'depot_declaration'")
if [ "$ne" != 1 ]; then echo "FAIL concurrence transit : $ne dépôts (attendu 1)"; exit 1; fi
echo "PASS concurrence transit : 1 dépôt sur 2 demandes simultanées"
