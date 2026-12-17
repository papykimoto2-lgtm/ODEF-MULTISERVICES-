#!/usr/bin/env bash
# Prouve que run_sql.sh échoue sur assertion fausse, erreur SQL ou suite vide ; réussit sur suite saine.
set -u
cd "$(dirname "$0")/.."
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
H='create or replace function pg_temp.chk(c boolean, m text) returns void language plpgsql as $$ begin if coalesce(c,false) then raise notice '"'OK %'"', m; else raise notice '"'FAIL %'"', m; end if; end $$;'
printf '%s\nselect pg_temp.chk(true,%s);\n' "$H" "'ok'" > "$d/s_ok.sql"
printf '%s\nselect pg_temp.chk(true,%s);\nselect pg_temp.chk(1=2,%s);\n' "$H" "'ok'" "'volontairement faux'" > "$d/s_false.sql"
printf '%s\nselect pg_temp.chk(true,%s);\nselect 1/0;\n' "$H" "'ok'" > "$d/s_err.sql"
printf 'select 1;\n' > "$d/s_empty.sql"
bad=0
SUITE_DIR=$d bash tests/run_sql.sh s_ok >"$d/healthy.log" 2>&1 && echo "PASS suite saine acceptée" || { echo "FAIL suite saine refusée"; cat "$d/healthy.log"; bad=1; }
for s in s_false s_err s_empty; do
  SUITE_DIR=$d bash tests/run_sql.sh $s >/dev/null 2>&1 && { echo "FAIL $s accepté"; bad=1; } || echo "PASS $s rejeté"
done
exit $bad
