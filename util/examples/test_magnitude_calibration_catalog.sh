#!/usr/bin/env bash
# Exercise the band-specific cache decision through magnitude_calibration.sh.
# Only the catalog reply and the final statistics refresh are stand-ins.
set -eu
export LC_ALL=C
unset FORCED_PHOTOMETRY_CALIBRATION_METHOD
repo=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/vast-magcal-catalog.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir util
ln -s "$repo/lib" lib
ln -s "$repo/util/calibrate_magnitude_scale" util/calibrate_magnitude_scale
ln -s "$(type -P true)" util/nopgplot.sh
catalog=wcs_frame.fits.wcscat.ucac5
touch data.m_sigma vast_autocandidates.log
cat > util/solve_plate_with_UCAC5 <<'EOF'
#!/usr/bin/env bash
set -eu
output=wcs_frame.fits.wcscat.ucac5
echo called >> solver.calls
if [ "$1" = --output_catalog ]; then
 cmp "$output" original.dat
 output="$2"
 shift 2
fi
[ "$#" -eq 1 ] && [ "$1" = "$REF_IMAGE" ] || exit 2
cp reply.dat "$output"
exit "${SOLVER_STATUS:-0}"
EOF
chmod +x util/solve_plate_with_UCAC5

write_row() {
 # A UCAC5 match with zero catalog error, plus an optional standard-band match.
 awk -v col="$1" -v mag="$2" 'BEGIN {
  for (i=1; i<=26; i++) f[i]=0
  f[1]=1; f[8]=-10; f[11]=12; f[col]=mag
  for (i=1; i<=26; i++) printf "%s%s", f[i], (i==26 ? "\n" : "  ")
 }'
}
run_calibration() {
 printf 'Ref.  image: 2450000.0 01.01.2000 00:00:00 %s\nMagnitude scale: instrumental\n' "$REF_IMAGE" > vast_summary.log
 echo '-10.0  0.02  10  10  out00001.dat' > vast_lightcurve_statistics.log
 echo '2450000.0  -10.0  0.02  10  10  3  frame.fits' > out00001.dat
 "$repo/util/magnitude_calibration.sh" "$1" zero_point > run.log 2>&1
}
fail() { cat run.log >&2; echo "FAILED: $*" >&2; exit 1; }

export REF_IMAGE=frame.fits
# A single usable row is enough. Other bands, including the unused Sloan g
# columns of an older catalog, need not be populated.
for pair in C:11 B:13 V:15 r:17 SR:17 i:19 SI:19 R:21 Rc:21 I:23 Ic:23 g:25 SG:25; do
 band=${pair%:*}
 write_row "${pair#*:}" 14.25 > "$catalog"
 run_calibration "$band" || fail "usable $band cache"
 awk 'NR==1 && $2==14.25 {ok=1} END {exit !ok}' calib.txt || fail "wrong column for $band"
done
[ ! -e solver.calls ] || fail 'solver called for a populated band'

# Simulate the file left by a previous outage. A malformed magnitude, a
# missing error column and valid photometry in another band cannot supply V.
write_row 13 14.5 > original.dat
write_row 15 NaN >> original.dat
write_row 15 13.5 | awk '{NF=15; print}' >> original.dat
cp original.dat "$catalog"
cp original.dat reply.dat
for status in 0 7; do
 : > solver.calls
 if SOLVER_STATUS="$status" run_calibration V; then fail "accepted unusable solver result (exit $status)"; fi
 [ "$(wc -l < solver.calls)" -eq 1 ] || fail 'expected one refresh attempt'
 cmp "$catalog" original.dat || fail 'lost existing catalog'
 [ ! -e calib.txt ] || fail 'started fitting without V photometry'
done

: > solver.calls
if FORCED_PHOTOMETRY_CALIBRATION_METHOD=tycho2 run_calibration V; then fail 'accepted missing V in astrometry-only mode'; fi
[ ! -s solver.calls ] || fail 'attempted a disabled photometric lookup'
FORCED_PHOTOMETRY_CALIBRATION_METHOD=tycho2 run_calibration B || fail 'discarded usable cached B'

export REF_IMAGE=wcs_frame.fits.fz
write_row 15 13.5 > reply.dat
run_calibration V || fail 'failed to recover V'
[ "$(wc -l < solver.calls)" -eq 1 ] || fail 'expected one successful rebuild'
cmp reply.dat "$catalog" || fail 'new catalog not installed'
awk 'NR==1 && $2==13.5 {ok=1} END {exit !ok}' out00001.dat || fail 'recovered V magnitude not applied'
run_calibration V || fail 'failed to reuse recovered V'
[ "$(wc -l < solver.calls)" -eq 1 ] || fail 'rebuilt an already recovered catalog'

# A field with catalog magnitudes can still lose every star to variability vetting.
: > solver.calls
echo out00001.dat > vast_autocandidates.log
if run_calibration V; then fail 'calibrated from a rejected comparison star'; fi
[ ! -s solver.calls ] || fail 'rebuilt a catalog because of light-curve vetting'
: > vast_autocandidates.log

# On a first run, keep any useful astrometry even if the requested band is absent.
rm -f "$catalog"
cp original.dat reply.dat
if run_calibration V; then fail 'accepted a first solve without V'; fi
[ "$(wc -l < solver.calls)" -eq 1 ] || fail 'expected one solve for a missing catalog'
cmp "$catalog" original.dat || fail 'lost astrometry from the first solve'
: > "$catalog"
: > solver.calls
write_row 15 13.5 > reply.dat
run_calibration V || fail 'failed to populate an empty catalog'
[ "$(wc -l < solver.calls)" -eq 1 ] || fail 'expected one solve for an empty catalog'

echo 'All magnitude calibration catalog checks passed'
