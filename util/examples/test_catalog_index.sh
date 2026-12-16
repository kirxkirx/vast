#!/usr/bin/env bash
# Exercise the native catalog search offline using only small synthetic files.
set -eu
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CHECK="$ROOT/lib/catalogs/check_catalogs_offline"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-catalog-index.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
cd "$WORK"
mkdir -p lib/catalogs
printf '#!/bin/sh\nexit 0\n' > lib/update_offline_catalogs.sh
chmod +x lib/update_offline_catalogs.sh
echo '1 01 23 45.67 89 10 11.1 TEST' > lib/myMDV.dat
vsx=lib/catalogs/vsx.dat
csv=lib/catalogs/asassnv.csv
vsx_row() {
 printf '%-8s%-30s %s %9.5f %9.5f %-9s                     %s\n' 1 "$1" 0 "$2" "$3" L "    $4   G"
}
# An OID of 10000000 or more is one digit wider than the I7 OID field and
# shifts every following field one byte to the right, as in the real vsx.dat.
vsx_row8() {
 printf '%s %-30s %s %9.5f %9.5f %-9s                     %s\n' 10870000 "$1" 0 "$2" "$3" "$4" "    $5   V"
}
{
 vsx_row FAINT 100.0 -0.00056 19.050
 vsx_row BRIGHT 100.0 0.00222 12.100
 vsx_row FIRST 359.999 1.09995 12.000
 vsx_row TIED 359.999 1.09995 12.000
 vsx_row POLAR 180 89.999 12.000
 vsx_row SOUTH 230 -89.999 12.000
 # Read at the unshifted columns, the 8-digit records would lose the last
 # digit of Dec (NEAR8) or RA (EAST8) and tie with the record before them,
 # and the Mira would lose its type and get a false ATTENTION line.
 vsx_row NEAR7 50 20 12.000
 vsx_row8 NEAR8 50 20.00009 SR 12.000
 vsx_row EAST7 60 30 12.000
 vsx_row8 EAST8 60.00009 30 SR 12.000
 vsx_row8 MIRA8 272.32858 -25.90994 M 6.950
} > "$vsx"
{
 printf '%s%180s\n' 'source_id,asassn_name,other_names,raj2000,dej2000,l,b,mean_vmag,amplitude,period,variable_type,' tail
 printf '%s%180s\n' ',malformed,' tail
 printf '%s%180s\n' '1,EARLIER,,123.456,4.09999,0,0,15,0.5,3,SR,' tail
 printf '%s%180s\n' '2,LATER,,123.456,4.10001,0,0,15,0.5,3,SR,' tail
} > "$csv"

# Use the very same scanner with index creation disabled as the oracle.
query() {
 local status=0
 "$CHECK" "$@" > result 2> warning || status=$?
 echo "$status" > status
}
run_cases() {
 query 100 0 H 12
 grep -q BRIGHT result
 cat status result warning
 query 0.0001 1.10001
 grep -q FIRST result
 cat status result warning
 query 0 90
 grep -q POLAR result
 cat status result warning
 query 31 -90
 grep -q SOUTH result
 cat status result warning
 query 123.456 4.10001 H 10
 grep -q EARLIER result
 grep -q 'malformed record' warning
 cat status result warning
 query 1 2
 grep -qx 1 status
 cat status result warning
 query 50 20.00009
 grep -q '"  NEAR8' result
 grep -qx 'Type: SR' result
 cat status result warning
 query 60.00009 30
 grep -q '"  EAST8' result
 cat status result warning
 query 272.32858 -25.90994 H 3.4
 grep -q '"  MIRA8' result
 grep -qx 'Type: M' result
 grep -A 1 '#   Max.' result | tail -n 1 | grep -q '^    6.950   V'
 # A Mira 3.55 mag above its maximum is within the 4 mag Mira threshold
 if grep -q 'mag brighter than the' result; then
  echo 'FAIL: false ATTENTION for a Mira with an 8-digit OID' >&2
  exit 1
 fi
 cat status result warning
}
mkdir "$vsx.idx.lock" "$csv.idx.lock"
run_cases > full
rmdir "$vsx.idx.lock" "$csv.idx.lock"
"$CHECK" --prepare-indexes &
pid=$!
"$CHECK" --prepare-indexes
wait "$pid"
test -s "$vsx.idx"
test -s "$csv.idx"
run_cases > indexed
cmp full indexed

# Damaged offsets, broken headers and truncated indexes must be harmless.
size=$(wc -c < "$vsx.idx")
printf '\377\377\377\377' | dd of="$vsx.idx" bs=1 seek=$((size-4)) conv=notrunc 2>/dev/null
printf 'bad index' > "$csv.idx"
run_cases > damaged
cmp full damaged

# Reuse the length and mtime while moving a star to a different band.
touch -r "$vsx" stamp
vsx_row MOVED 120 5.00001 12.000 > new
tail -n +2 "$vsx" >> new
test "$(wc -c < new)" -eq "$(wc -c < "$vsx")"
cat new > "$vsx"
touch -r stamp "$vsx"
query 120 5
grep -q MOVED result
# Normal atomic replacement, followed by missing and empty optional catalogs.
vsx_row REPLACED 222 10.00001 12.000 > new
mv new "$vsx"
mv "$csv" missing
query 222 10.004
grep -q REPLACED result
grep -q 'cannot open' warning
query 1 2
grep -qx 3 status
query 20.9402917 89.1697500
grep -q TEST result
: > "$csv"
query 1 2
grep -qx 1 status

# A second header changes the legacy comma count. Even a row in another
# declination band can then produce the first malformed-record warning.
rm -f "$csv.idx"
{
 printf '%s%180s\n' 'source_id,asassn_name,other_names,raj2000,dej2000,l,b,mean_vmag,amplitude,period,variable_type,' tail
 printf '%s%180s\n' '0,ASAS-SN Name,other_names,raj2000,dej2000,' tail
 printf '%s%180s\n' '1,OFF_BAND,,123.456,44.10001,0,0,15,0.5,3,SR,' tail
} > "$csv"
"$CHECK" --prepare-indexes
test ! -e "$csv.idx"
query 123.456 4.10001
grep -qx 1 status
grep -q '12 comma-separated fields where the header has 6' warning
echo 'PASS catalog index, fallback and refresh'
