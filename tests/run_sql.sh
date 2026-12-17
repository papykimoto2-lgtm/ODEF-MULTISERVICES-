#!/usr/bin/env bash
# Non-régression SQL : BD fraîche par suite, schéma complet, échec si FAIL/ERROR ou OK sous le seuil.
# Usage : PGHOST=… PGPORT=… PGUSER=… tests/run_sql.sh [suite…]   (défaut : toutes)
set -u
cd "$(dirname "$0")/.."
DIR=${SUITE_DIR:-tests/sql}   # SUITE_DIR : auto-test du runner
DIST=supabase/dist/all_0001_0035.sql
declare -A MIN=([t14_btp_v2]=35 [t15_profils_perimetre]=29 [t16_tracabilite]=33 [t17_securite_schema]=18 [t18_btp_engineering]=29 [t19_finance_pole]=30 [t20_pole_compta]=14 [t21_pole_od_fec]=22 [t22_btp_library]=18 [t23_btp_avenants_os]=24 [t24_translog_commandes]=22 [t25_translog_flotte_docs]=24 [t26_translog_securisation]=10 [t27_translog_suivi]=35 [t28_translog_suivi_durcissement]=18 [t29_translog_depenses]=55 [t30_translog_maintenance]=55 [t31_translog_entrepots]=70 [t32_translog_chauffeur]=44 [t33_poles_interconnexion]=32 [t34_translog_facturation]=25 [t35_translog_conformite]=25 [t36_btp_classification_multidomain]=10 [t37_btp_calculation_kernel]=14 [t38_btp_topographic_survey]=10)
SUITES=("${@:-t14_btp_v2 t15_profils_perimetre t16_tracabilite t17_securite_schema t18_btp_engineering t19_finance_pole t20_pole_compta t21_pole_od_fec t22_btp_library t23_btp_avenants_os t24_translog_commandes t25_translog_flotte_docs t26_translog_securisation t27_translog_suivi t28_translog_suivi_durcissement t29_translog_depenses t30_translog_maintenance t31_translog_entrepots t32_translog_chauffeur t33_poles_interconnexion t34_translog_facturation t35_translog_conformite t36_btp_classification_multidomain t37_btp_calculation_kernel t38_btp_topographic_survey}")
read -ra SUITES <<<"${SUITES[*]}"
cmp -s "$DIST" <(cat supabase/migrations/0*.sql) || { echo "FAIL dist != migrations"; exit 1; }
rc=0
for s in "${SUITES[@]}"; do
  db="erp_${s%%_*}_$$"
  psql -qX -d postgres -c "create database $db" >/dev/null || exit 2
  P="psql -qX -d $db -v ON_ERROR_STOP=1"
  out=$( { $P -f tests/sql/00_platform.sql && $P -f "$DIST"; } 2>&1 ) || { echo "FAIL $s : chargement schéma"; echo "$out" | tail -5; rc=1; psql -qX -d postgres -c "drop database $db" >/dev/null; continue; }
  log=$(psql -qX -d "$db" -f "$DIR/$s.sql" 2>&1)
  ok=$(grep -c 'NOTICE:  OK' <<<"$log"); ko=$(grep -c 'NOTICE:  FAIL' <<<"$log"); er=$(grep -c 'ERROR' <<<"$log")
  st=PASS; { [ "$ko" -gt 0 ] || [ "$er" -gt 0 ] || [ "$ok" -lt "${MIN[$s]:-1}" ]; } && { st=FAIL; rc=1; echo "$log" | grep -E 'FAIL|ERROR' | head -10; }
  echo "$st $s OK=$ok FAIL=$ko ERR=$er (min ${MIN[$s]:-1})"
  psql -qX -d postgres -c "drop database $db" >/dev/null
done
exit $rc
