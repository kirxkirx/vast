#!/usr/bin/env bash
# Offline regression test by default. Use --live to check the current services
# against the first Aur-06 pair without adding requests to the regular test suite.
set -eu
export LC_ALL=C
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-spacecraft.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
if [ "${1:-}" = --live ];then
 MPC_CODE=V36 util/spacecraft.sh 2461402.57656 > "$WORK/spacecraft.txt"
 cat "$WORK/spacecraft.txt"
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
 *"COMMAND='-170'"*) echo '$$SOE'
                     echo ' 2026-Dec-28 01:50  05 31 28.54 +12 10 23.1 n.a.' ;;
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
# Run the actual background lookup and report matching block in a private
# directory. The production wrapper discards both stdout and stderr.
ln -s "$PWD/util" "$WORK/util"
ln -s "$PWD/lib" "$WORK/lib"
cd "$WORK"
grep 'util/spacecraft[.]sh .* > spacecraft[.]txt' util/transients/transient_factory_test31.sh > lookup.sh
echo 'wait' >> lookup.sh
awk '/^# Check if the transient is a spacecraft$/ {copy=1}
     copy {print}
     copy && /^fi$/ {exit}' util/transients/report_transient.sh > match.sh
run_lookup() {
 echo 'Existing processing log' > transient_factory.log
 TIMEOUTCOMMAND='' JD_FIRSTIMAGE_FOR_PLANET_POSITIONS=2461402.57656 MPC_CODE=V36 bash lookup.sh &>/dev/null
 grep -Fxq 'Existing processing log' transient_factory.log
 grep -Fxq '05:31:28.54 +12:10:23.1 JWST' spacecraft.txt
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
 # The production block checks grep's exit code explicitly on a miss.
 # shellcheck source=/dev/null
 source ./match.sh || return 1
 test "$SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT" = 0
 if [ "$3" = match ];then
  echo "$STAR_IN_NEVEREXCLUDE_LIST_MESSAGE" | grep -q 'spacecraft.txt.*Spektr-RG'
 else
  test -z "$STAR_IN_NEVEREXCLUDE_LIST_MESSAGE"
 fi
}
cp good reply
run_lookup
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
 test "$(cat spacecraft.txt)" = '05:31:28.54 +12:10:23.1 JWST'
 grep -q 'Spektr-RG.*2461402.57656.*V36.*no valid position' transient_factory.log
 check_candidate 05:50:16.98 +30:45:30.9 miss
done
cp good reply
CURL_STATUS=28 run_lookup
test "$(cat spacecraft.txt)" = '05:31:28.54 +12:10:23.1 JWST'
grep -q 'Spektr-RG.*Could not retrieve' transient_factory.log

: > requests
MPC_CODE=500@-234 util/spacecraft.sh 2461402.57656 > list
MPC_CODE=V36 util/spacecraft.sh 2451545.0 > list
test ! -s requests
echo 'PASS spacecraft positions and Aur-06 identification'
