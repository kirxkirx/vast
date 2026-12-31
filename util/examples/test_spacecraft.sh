#!/usr/bin/env bash
# Offline regression test by default. Use --live to check the current services
# against the first Aur-06 pair without adding requests to the regular test suite.
set -Eeu
export LC_ALL=C
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-spacecraft.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
trap 'echo "FAIL $0 line $LINENO" >&2' ERR
# Start without the optional spacecraft service, whatever the settings of this host
unset VAST_SPACECRAFT_URL VAST_SPACECRAFT_SITE VAST_SPACECRAFT_SIDECAR VAST_SPACECRAFT_STATE
unset VAST_SPACECRAFT_HORIZONS_LIST VAST_SPACECRAFT_TIMEOUT
if [ "${1:-}" = --live ];then
 MPC_CODE=V36 util/spacecraft.sh 2461402.57656 > "$WORK/spacecraft.txt"
 cat "$WORK/spacecraft.txt"
 for target in JWST Euclid Roman ;do
  if ! grep -q " $target$" "$WORK/spacecraft.txt" ;then
   echo "FAIL live HORIZONS lookup for $target at V36" >&2
   exit 1
  fi
 done
 if ! lib/put_two_sources_in_one_field 05:50:16.98 +30:45:30.9 "$WORK/spacecraft.txt" 1800 | grep 'FOUND.*Spektr-RG' ;then
  echo 'FAIL live Spektr-RG lookup for Aur-06 at V36' >&2
  exit 1
 fi
 echo 'PASS live Spektr-RG lookup for Aur-06 at V36'
 exit 0
fi
export PATH="$WORK:$PATH"
unset VAST_CURL_PROXY VAST_SPACECRAFT_LOG CURL_STATUS

# Replay the first Aur-06 observation on 2026-12-28 UT. Only the ephemeris
# services are mocked. Use the real coordinate validator and list matcher.
cat > "$WORK/curl" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
 *horizons.api*) echo "$*" >> "$WORK/horizons.requests" ;;
esac
case "$*" in
 *"COMMAND='-170'"*) echo '$$SOE'
                     echo ' 2026-Dec-28 01:50  05 31 28.54 +12 10 23.1 n.a.' ;;
 *"COMMAND='-680'"*) echo '$$SOE'
                     echo ' 2026-Dec-28 01:50:14.784     06 51 46.72 +36 56 28.9 n.a. n.a.' ;;
 *"COMMAND='-211'"*) echo '$$SOE'
                     echo ' 2026-Dec-28 01:50:14.784     08 12 58.22 +25 10 14.7 n.a. n.a.' ;;
 *spacecraft.invalid/*)
  echo "$*" >> "$WORK/service.requests"
  # There is one reply for each second image. The service is down for the others.
  URL=${!#}
  cat "$WORK/service_${URL##*jd=}" 2>/dev/null || exit 22 ;;
 *projectpluto.com/*)
  echo "$*" >> "$WORK/requests"
  case "$*" in
   *"obj_name=2019-040A"*"time=JD%202461402.57656"*"obs_code=V36&"*"mjd=on"*)
    cat "$WORK/reply"
    exit "${CURL_STATUS:-0}" ;;
   *) exit 1 ;;
  esac ;;
esac
MOCK
chmod +x "$WORK/curl"
export WORK
cat > "$WORK/good" <<'EPHEMERIS'
Ephemerides for 44432 = 2019-040A
2019-040A = NORAD 44432 = Spektr-RG
Date (UTC)  Time       R.A. (J2000)  decl   Azim   Alt  Elong  LuElo  Dist(km) "/sec     PA      Mag
61402.07656  05 50 20.4  +30 45 51  71.9 +32.9  169.1   64.0  1687483  0.0296  335.9    18.6
EPHEMERIS
# Run the actual background lookups and report matching block in a private
# directory. The production wrapper discards both stdout and stderr.
mkdir "$WORK/util"
ln -s "$PWD"/util/{transients,spacecraft.sh,spacecraft_service.py} "$WORK/util/"
ln -s "$PWD/util/correct_qhy600_timestamps.py" "$WORK/util/clock_model.py"
ln -s "$PWD/lib" "$WORK/lib"
cd "$WORK"
# The names of the test images contain their Julian dates
cat > util/get_image_date <<'MOCK'
#!/usr/bin/env bash
JD=${1##*_}
JD=${JD%.fits}
echo "        JD $JD"
awk -v jd="$JD" 'BEGIN {
 day = 28 + jd - 2461402.5
 printf "Dayfraction 2026 12 %.8f\n MPC format 2026 12 %08.5f\n", day, day
}'
MOCK
chmod +x util/get_image_date
cat > horizons.expected <<'POSITIONS'
05:31:28.54 +12:10:23.1 JWST
06:51:46.72 +36:56:28.9 Euclid
08:12:58.22 +25:10:14.7 Roman
POSITIONS
# Like the production script, run the direct lookup and wait for everything only
# in the first pass, before there is planets.txt.
{
 awk '/^  # The optional spacecraft service uses both discovery/ {copy=1}
      copy {print}
      copy && /^  fi$/ {exit}' util/transients/transient_factory_test31.sh
 echo 'if [ ! -f planets.txt ];then'
 awk '/^   if .* "[$]VAST_SPACECRAFT_URL" .*then$/ {copy=1}
      copy {print}
      copy && /^   fi$/ {exit}' util/transients/transient_factory_test31.sh
 echo 'touch planets.txt ; fi ; wait'
} > lookup.sh
test "$(grep -c 'util/spacecraft[.]sh .* > spacecraft[.]txt' lookup.sh)" -eq 2
awk '/^  record_timing "    MAGCAL_SANITY_CHECK"/ {copy=1; next}
     /Quality cuts applied to calibrated magnitudes/ {exit}
     copy {print}' util/transients/transient_factory_test31.sh > correct.sh
awk '/^SPACECRAFT_PROVIDERS=/ {copy=1}
     copy {print}
     copy && /^cat spacecraft[.]txt/ {exit}' util/transients/transient_factory_test31.sh > summary.sh
awk '/^REFERENCE_IMAGE=\$\(grep/ {copy=1}
     /^# We need to reformat util\/colstat/ {exit}
     copy {print}' util/transients/report_transient.sh > table.sh
grep "grep 'Discovery image'.*TAU0008" util/transients/make_report_in_HTML.sh > individual_mpc.sh
awk '/^# Check if the transient is a spacecraft$/ {copy=1}
     copy {print}
     copy && /^fi$/ {exit}' util/transients/report_transient.sh > match.sh
run_lookup() {
 rm -f planets.txt spacecraft.txt
 echo 'Existing processing log' > transient_factory.log
 TIMEOUTCOMMAND='' JD_FIRSTIMAGE_FOR_PLANET_POSITIONS=2461402.57656 MPC_CODE=V36 bash lookup.sh &>/dev/null
 grep -Fxq 'Existing processing log' transient_factory.log
 head -n 3 spacecraft.txt | diff -u horizons.expected -
 if grep -Eq 'WARNING|ERROR' transient_factory.log ;then
  echo 'Spektr-RG outage would be promoted to the nightly summary' >&2
  exit 1
 fi
}
# The sourced report block reads these local variables.
# shellcheck disable=SC2034
check_candidate() {
 local RA_MEAN_HMS=$1 DEC_MEAN_HMS=$2 SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=0
 local THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH='' STAR_IN_NEVEREXCLUDE_LIST_MESSAGE=''
 local SPACECRAFT_DETECTIONS='' VAST_SPACECRAFT_URL=https://spacecraft.invalid
 local REPORT_TRANSIENT_TMPFILE_JD=detections.jd
 local REPORT_TRANSIENT_TMPFILE_RA=detections.ra REPORT_TRANSIENT_TMPFILE_DEC=detections.dec
 local REPORT_TRANSIENT_TMPFILE_MAG=detections.mag REPORT_TRANSIENT_TMPFILE_X=detections.x REPORT_TRANSIENT_TMPFILE_Y=detections.y
 local LIGHTCURVEFILE=out00001.dat
 if [ -s "$LIGHTCURVEFILE" ];then
  # shellcheck source=/dev/null
  source ./table.sh > table.html
 fi
 # shellcheck source=/dev/null
 source ./match.sh
 echo "$STAR_IN_NEVEREXCLUDE_LIST_MESSAGE" > message.html
 test "$SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT" = 0
 if [ "$3" = match ];then
  echo "$STAR_IN_NEVEREXCLUDE_LIST_MESSAGE" | grep -q "spacecraft.txt.*${4:-Spektr-RG}"
 else
  test -z "$STAR_IN_NEVEREXCLUDE_LIST_MESSAGE"
 fi
}
cp good reply
run_lookup
test "$(wc -l < horizons.requests)" -eq 3
check_candidate 06:51:46.72 +36:56:28.9 match Euclid
check_candidate 08:12:58.22 +25:10:14.7 match Roman
grep -Fxq '05:50:20.40 +30:45:51.0 Spektr-RG' spacecraft.txt
test "$(cat transient_factory.log)" = 'Existing processing log'
# First Q2 and last Q1 detections, then an unrelated candidate in Aur-06.
check_candidate 05:50:16.98 +30:45:30.9 match
check_candidate 05:49:59.88 +30:48:37.5 match
check_candidate 05:53:56.54 +26:06:02.0 miss

# Preserve the sign of a declination between -1 and 0 degrees.
sed 's/+30 45 51/-00 45 51/' good > reply
MPC_CODE=V36@399 util/spacecraft.sh 2461402.57656 | grep -Fxq '05:50:20.40 -00:45:51.0 Spektr-RG'

# Invalid or incomplete replies must leave the HORIZONS position intact.
for change in '/^61402/d' 's/61402/61401/' 's/44432/37755/g' 's/20[.]4 /n.a. /' 's/05 50/25 50/' ;do
 sed "$change" good > reply
 run_lookup
 diff -u horizons.expected spacecraft.txt
 grep -q 'Spektr-RG.*2461402.57656.*V36.*no valid position' transient_factory.log
 check_candidate 05:50:16.98 +30:45:30.9 miss
done
cp good reply
CURL_STATUS=28 run_lookup
diff -u horizons.expected spacecraft.txt
grep -q 'Spektr-RG.*Could not retrieve' transient_factory.log

: > requests
MPC_CODE=500@-234 util/spacecraft.sh 2461402.57656 > list
: > horizons.requests
MPC_CODE=V36 util/spacecraft.sh 2451545.0 > list
test ! -s requests
test "$(wc -l < horizons.requests)" -eq 1
grep -q "COMMAND='-170'" horizons.requests

providers_are() { # the expected list of providers in the summary
 JD_FIRSTIMAGE_FOR_PLANET_POSITIONS=2461402.57656 bash summary.sh > summary.txt
 grep -Fxq "Positions of selected spacecraft from $1:" summary.txt
}
# The optional service is disabled: no requests, no additional files, the same summary.
test ! -e service.requests
test ! -e spacecraft_service.json
test ! -e spacecraft_horizons.txt
providers_are 'JPL HORIZONS and Project Pluto (Spektr-RG) for JD(UT)2461402.57656'

############ Optional spacecraft service ############
# Run the lookups for all image pairs of one job in the same shell, like the
# transient search does for each field and SExtractor configuration file.
cat > job.sh <<'JOB'
rm -f planets.txt spacecraft.txt spacecraft_service.json spacecraft_horizons.txt
for IMAGE_PAIR in "$@" ;do
 SECOND_EPOCH__FIRST_IMAGE="Aur-06_${IMAGE_PAIR% *}.fits"
 SECOND_EPOCH__SECOND_IMAGE="Aur-06_${IMAGE_PAIR#* }.fits"
 source ./lookup.sh
done
JOB
run_job() {
 echo 'Existing processing log' > transient_factory.log
 : > service.requests
 : > horizons.requests
 : > requests
 TIMEOUTCOMMAND='' JD_FIRSTIMAGE_FOR_PLANET_POSITIONS=2461402.57656 MPC_CODE=V36 VAST_SPACECRAFT_SITE=TTU \
  VAST_SPACECRAFT_TIMEOUT=30 bash job.sh "$@" &>/dev/null
 if grep -Eq 'WARNING|ERROR' transient_factory.log ;then
  echo 'A gap in the spacecraft service would be promoted to the nightly summary' >&2
  exit 1
 fi
}
requests_are() { # expected numbers of requests to the service, HORIZONS and Project Pluto
 test "$(wc -l < service.requests)" -eq "$1"
 test "$(wc -l < horizons.requests)" -eq "$2"
 test "$(wc -l < requests)" -eq "$3"
}
positions_are() { # expected in spacecraft.txt in addition to HORIZONS, in any order
 { cat horizons.expected ; for POSITION in "$@" ;do echo "$POSITION" ;done ; } | sort > positions.expected
 sort spacecraft.txt | diff -u positions.expected -
}
clean_tmp_files() { rm -f detections.{jd,mag,ra,dec,x,y}; }
check_mpc_days() {
 mkdir -p transient_report
 cp table.html transient_report/index.tmp
 MPC_CODE=V36 bash individual_mpc.sh
 # The date occupies nine columns regardless of precision, RA begins at 33.
 tail -n2 transient_report/index.tmp | awk 'length != 80 || substr($0,33,2)!="08" {exit 1}'
 printf '%s\n' "$1" "$2" | diff -u - <(tail -n2 transient_report/index.tmp | cut -c24-32)
}
detections() { # RA and Dec in degrees on the first and second discovery image
 echo 'Ref.  image: 2461402.51000 28.12.2026 00:14:24 ref_2461402.51000.fits' > vast_summary.log
 printf '1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 %s\n' ref_2461402.51000.fits ref_2461402.52000.fits > vast_image_details.log
 for stamp in 51000 52000 57656 57716 ;do
  touch "wcs_ref_2461402.$stamp.fits"
  echo "1 $1 $2 100 3194.5" > "wcs_ref_2461402.$stamp.fits.wcscat.ucac5"
 done
 echo "1 $3 $4 102 3194.5" > wcs_ref_2461402.57716.fits.wcscat.ucac5
 cat > out00001.dat <<'ROWS'
2461402.51000 13 .02 100 3194.5 6 ref_2461402.51000.fits
2461402.52000 13 .02 100 3194.5 6 ref_2461402.52000.fits
2461402.57656 11 .02 100 3194.5 6 ref_2461402.57656.fits
2461402.57716 11 .02 102 3194.5 6 ref_2461402.57716.fits
ROWS
}
# Prepare a reply in the format of spacecraft.py from UNMW. The arguments are the release,
# the times of two images and the status of Spektr-RG at these times.
# An optional sed expression changes the reply as it is written.
service_reply() {
 sed -e "${6:-}" > "service_$3" <<REPLY
{"version": 1, "release": "$1", "site": "TTU", "timescale": "UTC", "frame": "astrometric J2000", "epochs": [
 {"jd": $2, "targets": [
  {"name": "Spektr-R", "cospar": "2011-037A", "norad": 37755, "latest": "2026-12-20", "mode": "forecast",
   "start": 2461380.5, "end": 2461410.5, "status": "warning_only",
   "ra": "08:12:58.000", "dec": "+10:00:00.00", "ra_deg": 123.241666667, "dec_deg": 10.0,
   "east_as_min": 6.8, "north_as_min": 4.6, "speed_as_min": 8.2, "distance_km": 250000.0},
  {"name": "Spektr-RG", "cospar": "2019-040A", "norad": 44432, "latest": "2026-12-27", "mode": "forecast",
   "start": 2461380.5, "end": 2461410.5, "status": "$4",
   "ra": "05:50:20.400", "dec": "+30:45:51.00", "ra_deg": 87.585, "dec_deg": 30.764166667,
   "east_as_min": -0.7, "north_as_min": 1.6, "speed_as_min": 1.8, "distance_km": 1687483.0}]},
 {"jd": $3, "targets": [
  {"name": "Spektr-R", "cospar": "2011-037A", "norad": 37755, "latest": "2026-12-20", "mode": "forecast",
   "start": 2461380.5, "end": 2461410.5, "status": "warning_only",
   "ra": "08:12:58.400", "dec": "+10:00:04.00", "ra_deg": 123.243333333, "dec_deg": 10.001111111,
   "east_as_min": 6.8, "north_as_min": 4.6, "speed_as_min": 8.2, "distance_km": 250000.0},
  {"name": "Spektr-RG", "cospar": "2019-040A", "norad": 44432, "latest": "2026-12-27", "mode": "forecast",
   "start": 2461380.5, "end": 2461410.5, "status": "$5",
   "ra": "05:50:20.352", "dec": "+30:45:52.40", "ra_deg": 87.5848, "dec_deg": 30.764555556,
   "east_as_min": -0.7, "north_as_min": 1.6, "speed_as_min": 1.8, "distance_km": 1687483.0}]}], "sources": {}}
REPLY
}
PAIR='2461402.57656 2461402.57716'
NEXT_PAIR='2461402.58000 2461402.58060'
SPEKTR_R='08:12:58.200 +10:00:02.00 Spektr-R'
SPEKTR_RG='05:50:20.376 +30:45:51.70 Spektr-RG'
export VAST_SPACECRAFT_URL=https://spacecraft.invalid/cgi-bin/unmw/spacecraft.py VAST_SPACECRAFT_STATE=state.json
# The image pairs below have to be split into two arguments.
# shellcheck disable=SC2086
{
 # Two SExtractor passes: one request for both images and none to Project Pluto
 service_reply r1 $PAIR warning_only warning_only
 run_job "$PAIR" "$PAIR"
 positions_are "$SPEKTR_R" "$SPEKTR_RG"
 requests_are 1 3 0
 grep -q 'site=TTU&jd=2461402.57656&jd=2461402.57716$' service.requests
 test "$(cat transient_factory.log)" = 'Existing processing log'
 providers_are 'JPL HORIZONS (JWST, Euclid, Roman, JD 2461402.57656), spacecraft service spacecraft.invalid (Spektr-R, Spektr-RG, station TTU, release r1, JD 2461402.57656 2461402.57716)'

 # The report compares each detection to the prediction for its own image
 detections 87.588233 30.765000 87.588033 30.763444
 check_candidate 05:50:21.15 +30:45:51.2 match
 grep -Fq '10.4 arcsec (E +10.0, N +3.0) at JD 2461402.57656, 10.8 arcsec (E +10.0, N -4.0) at JD 2461402.57716' message.html
 grep -Fq 'Station TTU, orbit release r1, latest observation 2026-12-27, forecast, uncertainty unknown.' message.html
 detections 123.241667 10.0 123.243333 10.001111
 check_candidate 08:12:58.20 +10:00:02.0 match 'Spektr-R[^G]'
 grep -Fq 'coincidence with Spektr-R (2011-037A)' message.html
 # A TTU row at Y=3194.5 is 0.98 s later. Keep the exact frame key,
 # advance the cached prediction and exclude both references from the mean.
 # Exercise the factory hook with the real row law, without requiring Astropy.
 cat > util/correct_qhy600_timestamps.py <<'PY'
from pathlib import Path
import sys
from clock_model import correction_seconds
curve = Path('out00001.dat')
rows = curve.read_text().splitlines(True)
for n in (2, 3):
    fields = rows[n].split()
    jd = float(fields[0]) + correction_seconds(fields[4])/86400
    rows[n] = rows[n].replace(fields[0], f'{jd:.8f}', 1)
curve.write_text(''.join(rows))
print('QHY600 clock correction: test', file=sys.stderr)
PY
 CAMERA_SETTINGS=Stas bash correct.sh > status.txt
 test ! -s status.txt
 CAMERA_SETTINGS=TTUQ1b1x1 bash correct.sh > status.txt
 for log in status.txt transient_factory_test31.txt transient_factory.log ;do
  grep -Fxq 'QHY600 clock correction: test' "$log"
 done
 CAMERA_SETTINGS=TTUQ1b1x1 check_candidate 08:12:58.20 +10:00:02.0 match 'Spektr-R[^G]'
 printf '%s\n' 2461402.57657134 2461402.57717134 | diff -u - detections.jd
 grep -q '2026 12 28.076571 .*2461402.576571 ' table.html
 check_mpc_days '28.076571' '28.077171'
 grep -Fq 'E -0.1, N -0.1) at JD 2461402.576571' message.html
 grep -Fq 'at JD 2461402.577171' message.html
 CAMERA_SETTINGS=Stas check_candidate 08:12:58.20 +10:00:02.0 match 'Spektr-R[^G]'
 printf '%s\n' 2461402.57656 2461402.57716 | diff -u - detections.jd
 check_mpc_days '28.07656 ' '28.07716 '
 # A different offset on the first image must not masquerade as a row correction.
 sed 's/^2461402[.]57657134 /2461402.57657300 /' out00001.dat > changed.dat
 mv changed.dat out00001.dat
 CAMERA_SETTINGS=TTUQ2b1x1 check_candidate 08:12:58.20 +10:00:02.0 match 'Spektr-R[^G]'
 printf '%s\n' 2461402.57656 2461402.57717134 | diff -u - detections.jd
 requests_are 1 3 0
 detections 102.944667 36.941361 102.944667 36.941361
 check_candidate 06:51:46.72 +36:56:28.9 match Euclid
 if grep -q 'coincidence' message.html ;then
  echo 'FAIL the spacecraft service has no prediction for Euclid' >&2
  exit 1
 fi
 check_candidate 05:53:56.54 +26:06:02.0 miss

 # A different target can replace Spektr-RG in a release without a client update.
 service_reply r1 $PAIR warning_only warning_only 's/Spektr-RG/Other-1/g; s/2019-040A/2026-999A/g; s/44432/90001/g'
 run_job "$PAIR"
 positions_are "$SPEKTR_R" '05:50:20.376 +30:45:51.70 Other-1'
 requests_are 1 3 0
 detections 87.588233 30.765000 87.588033 30.763444
 check_candidate 05:50:21.15 +30:45:51.2 match 'Other-1'
 grep -Fq 'coincidence with Other-1 (2026-999A)' message.html

 # Recovery predictions are still informational and marked as uncertain.
 service_reply r1 $PAIR warning_only warning_only 's/"end": 2461410.5/"end": 2461410.5, "nominal_end": 2461402.5, "recovery": true/g'
 run_job "$PAIR"
 positions_are "$SPEKTR_R" "$SPEKTR_RG"
 requests_are 1 3 0
 detections 87.588233 30.765000 87.588033 30.763444
 check_candidate 05:50:21.15 +30:45:51.2 match
 grep -Fq 'at JD 2461402.57716 (uncertain prediction for recovery only)' message.html

 # A damaged row never suppresses an unrelated target. A wrong station
 # or time invalidates the entire response.
 for bad in 's/"ra_deg": 123[.][0-9]*/"ra_deg": NaN/g' 's/"norad": 37755/"norad": 44432/g' ;do
  service_reply r1 $PAIR warning_only warning_only "$bad"
  run_job "$PAIR"
  positions_are "$SPEKTR_RG"
  requests_are 1 3 0
 done
 for bad in 's/"TTU"/"V36"/' 's/2461402.57716/2461402.57717/' 's/"UTC"/"TDB"/' ;do
  service_reply r1 $PAIR warning_only warning_only "$bad"
  run_job "$PAIR"
  positions_are
  requests_are 1 3 0
  grep -q 'Malformed reply' transient_factory.log
 done
 service_reply r1 $PAIR warning_only warning_only

 # The service goes down on the next field. Keep just the cached HORIZONS positions.
 run_job "$PAIR" "$NEXT_PAIR" "$NEXT_PAIR"
 positions_are
 requests_are 2 3 0
 grep -q 'Spektr-R from the spacecraft service spacecraft.invalid for JD 2461402.58000 2461402.58060 at TTU. The service returned an HTTP error.' transient_factory.log
 grep -q 'Spektr-RG from the spacecraft service spacecraft.invalid for JD 2461402.58000 2461402.58060 at TTU. The service returned an HTTP error.' transient_factory.log
 detections 87.588233 30.765000 87.588033 30.763444
 check_candidate 05:50:21.15 +30:45:51.2 miss

 # Never fill a service gap with Project Pluto, even when it would return a position.
 rm service_2461402.57716
 run_job "$PAIR"
 positions_are
 requests_are 1 3 0
 providers_are 'JPL HORIZONS (JWST, Euclid, Roman, JD 2461402.57656)'
 rm spacecraft_service.json
 providers_are 'the configured providers (spacecraft service details unavailable)'

 # If just one image has a position, use it and report the missing prediction.
 service_reply r1 $PAIR outside_validity warning_only
 run_job "$PAIR"
 positions_are "$SPEKTR_R" '05:50:20.352 +30:45:52.40 Spektr-RG'
 requests_are 1 3 0
 check_candidate 05:50:21.15 +30:45:51.2 match
 grep -Fq 'no prediction at JD 2461402.57656, 10.8 arcsec' message.html
 service_reply r1 $PAIR warning_only outside_validity
 run_job "$PAIR"
 positions_are "$SPEKTR_R" '05:50:20.400 +30:45:51.00 Spektr-RG'
 requests_are 1 3 0
 check_candidate 05:50:21.15 +30:45:51.2 match
 grep -Fq 'at JD 2461402.57656, no prediction at JD 2461402.57716' message.html

 # Ask nobody about a suspended orbit, even if the service is down later, until there is a newer release
 service_reply r2 $PAIR suspended suspended \
  's/"start": 2461380.5, "end": 2461410.5, "status": "suspended"/"start": 2461380.5, "end": 2461380.5, "status": "suspended"/'
 run_job "$PAIR"
 positions_are "$SPEKTR_R"
 requests_are 1 3 0
 service_reply r1 $PAIR warning_only warning_only
 run_job "$PAIR"
 positions_are "$SPEKTR_R"
 requests_are 1 3 0
 rm service_2461402.57716
 run_job "$PAIR"
 positions_are
 requests_are 1 3 0
 grep -q 'Spektr-RG .*suspended in release r2' transient_factory.log
 service_reply r3 $PAIR warning_only warning_only
 run_job "$PAIR"
 positions_are "$SPEKTR_R" "$SPEKTR_RG"
 requests_are 1 3 0
 rm service_2461402.57716
 run_job "$PAIR"
 positions_are
 requests_are 1 3 0

 # Artificial star tests and observers away from the Earth do not need the service
 THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH=1 run_job "$PAIR"
 test ! -e spacecraft.txt
 requests_are 0 0 0
 MPC_CODE=500@-234 util/spacecraft.sh $PAIR > list
 requests_are 0 3 0
 # One time and an ordinary observatory
 MPC_CODE=C32@399 util/spacecraft.sh 2461402.57656 > list 2>/dev/null
 grep -q 'site=C32&jd=2461402.57656$' service.requests
 requests_are 1 6 0

 # A reused list cannot fill a service gap, even if the client fails.
 cp horizons.expected cached.txt
 printf '%s\n' "$SPEKTR_R" "$SPEKTR_RG" '05:31:28.54 +12:10:23.1 New-Object' >> cached.txt
 MPC_CODE=V36 VAST_SPACECRAFT_HORIZONS_LIST=cached.txt util/spacecraft.sh 2461402.57656 bad-jd > list 2>/dev/null
 diff -u horizons.expected list
 requests_are 1 6 0
}
# The settings of both TTU cameras choose the site. The files of the service are removed with the others.
grep -q '^unset VAST_SPACECRAFT_SITE$' util/transients/transient_factory_test31.sh
test "$(grep -A2 '^  export MPC_CODE=V36$' util/transients/transient_factory_test31.sh | grep -c '^  export VAST_SPACECRAFT_SITE=TTU$')" -eq 2
test "$(grep -c 'spacecraft.txt spacecraft_service.json spacecraft_horizons.txt' util/transients/transient_factory_test31.sh)" -eq 2
echo 'PASS spacecraft positions and Aur-06 identification'
