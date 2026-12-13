#!/usr/bin/env bash
# Compare the real fast and fallback branches without running the survey.
set -eu
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-prefilter.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
cd "$WORK"
mkdir -p lib/astrometry util/transients
printf '#!/bin/sh\necho Width 9576 Height 6388\n' > lib/astrometry/get_image_dimentions
chmod +x lib/astrometry/get_image_dimentions
awk '/^  CANDIDATE_FILTERING_TOTAL_START_UNIXSEC=/{copy=1}
     copy {print}
     /record_timing "    CANDIDATE_FILTERING_TOTAL"/{exit}' \
 "$ROOT/util/transients/transient_factory_test31.sh" > filter.sh
test -s filter.sh
export FRAME_EDGE_OFFSET_PIX=100
export FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH=-5
export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH=15.5
export SECOND_EPOCH__FIRST_IMAGE=../disc+1.fits
export SECOND_EPOCH__SECOND_IMAGE=../disc+2.fits
record_timing() { echo "$1" >> stages; }

# The shell uses grep basic regular expressions: literal '+' and wildcard '.'.
pair() {
 printf '2461179.0  %s  0.1  %s  %s  5  ../disc+1Xfits\n' "$2" "${4:-200}" "${5:-300}" > "out$1.dat"
 printf '2461179.1  %s  0.1  200  300  5  %s\n' "$3" "${6:-../disc+2.fits}" >> "out$1.dat"
}
reference() {
 printf '2461178.0  %s  0.1  200  300  5  ../ref.fits\n' "$2" > ref
 cat ref "out$1.dat" > combined
 mv combined "out$1.dat"
}
pair 1 15.5 15.5
pair 2 15.5 15.5001
pair 3 -5 -5
pair 4 -5 -5.01
pair 5 13.2 13.6
pair 6 13.2 13.6000001
pair 7 14 14 100
pair 8 14 14 100.00001
pair 9 14 14 9476
pair 10 14 14 9475.99999 6288
pair 11 14.500003 14.500003
reference 11 15.000001
pair 12 14.5 14.5
reference 12 14.99999
pair 13 14.5 14.5
reference 13 15
reference 13 16
pair 14 14.5 14.5
reference 14 14.999
reference 14 16
pair 15 14 14 200 300 ../other.fits
row=0
for n in 13 12 11 10 9 8 7 6 5 4 3 2 1 14 15 13; do
 row=$((row+1))
 echo "out$n.dat $row  ref 200 300 disc 200 300"
done > input

compare_branches() {
 local helper=util/transients/filter_transient_candidates.awk
 if [ -f "$helper" ]; then mv "$helper" saved.awk; fi
 cp input candidates-transients.lst
 # The production loops explicitly inspect commands returning nonzero.
 # shellcheck source=/dev/null
 (set +e; . ./filter.sh) > /dev/null
 cp candidates-transients.lst expected
 cp "$ROOT/$helper" "$helper"
 cp input candidates-transients.lst
 : > stages
 # shellcheck source=/dev/null
 (set +e; . ./filter.sh) > /dev/null
 grep -q "$1" stages
 cmp input DEBUG_BACKUP_candidates-transients.lst
 cmp expected candidates-transients.lst
}
compare_branches FILTER_MAGNITUDE_EDGE_SECOND_EPOCH
grep -q '^out11.dat ' expected
test "$(grep -c '^out13.dat 1 ' expected)" -eq 2
# A native transient list may contain a one-observation lightcurve. Each
# discovery-image regexp is matched against the whole line independently.
printf '%s\n' '2461179.0  0.1  0.1  200  300  5  ../disc+1.fits' > out18.dat
printf '%s\n' '2461179.0  0.4  0.1  200  300  5  ../disc+1.fits ../disc+2.fits' > out19.dat
printf '%s\n' '2461179.0  0.40001  0.1  200  300  5  ../disc+1.fits ../disc+2.fits' > out20.dat
for n in 18 19 20; do
 echo "out$n.dat  $n  ref 200 300 disc 200 300"
done >> input
compare_branches FILTER_MAGNITUDE_EDGE_SECOND_EPOCH
grep -q '^out19[.]dat ' expected
if grep -Eq '^out(18|20)[.]dat ' expected; then exit 1; fi
# awk prints an exact integer in decimal even past six significant digits.
# Use a wide instrumental zero point to distinguish that case from "%.6g".
pair 17 1234567 1234567
reference 17 1234567.5
echo 'out17.dat    18  ref 200 300 disc 200 300' >> input
FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH=2000000 compare_branches FILTER_MAGNITUDE_EDGE_SECOND_EPOCH
grep -q '^out17.dat ' expected
# A late failure must discard every row already printed by the helper.
echo 'out16.dat    17  ref 200 300 disc 200 300' >> input
pair 16 14 14
printf '2461179.2  14  0.1  200  300  5  ../disc+2.fits' >> out16.dat
compare_branches FILTER_MAGNITUDE_CONSOLIDATED
# A trailing record separator is invisible to awk variants without RT.
pair 16 14 14
printf '\034' >> out16.dat
compare_branches FILTER_MAGNITUDE_CONSOLIDATED
printf 'damaged\n' > out16.dat
compare_branches FILTER_MAGNITUDE_CONSOLIDATED
echo 'PASS candidate prefilter and fallback'
