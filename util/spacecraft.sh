#!/usr/bin/env bash

# Print J2000 RA, Dec and name for selected spacecraft at JD(UT).
# Use Project Pluto for Spektr-RG and JPL HORIZONS for the other spacecraft.

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

if [ -z "$MPC_CODE" ];then
 # Default MPC code is 500 - geocenter
 MPC_CODE=500
fi
if [[ "$MPC_CODE" != *@* ]]; then
 MPC_CODE="${MPC_CODE}@399"
fi

isFloat() {
    local num
    num=$(echo "$1" | awk '{$1=$1};1')  # remove leading/trailing white space
    if [[ $num =~ ^-?[0-9]+([.][0-9]+)?$ ]]; then
        return 0  # is a float (or an integer), return true (0)
    else
        return 1  # is not a float, return false (1)
    fi
}

JD="$1"

if [ -z "$JD" ];then
 echo "Usage: $0 JD(UT)"
 exit 1
fi

isFloat "$JD"
if [ $? -ne 0 ];then
 echo "ERROR in $0: the input JD #$JD# does not look like a floating point number"
 exit 1
fi

min=2400000.0
max=2500000.0
value=$JD

awk -v val="$value" -v min="$min" -v max="$max" 'BEGIN {if (val>=min && val<=max) exit 0; else exit 1}'
if [ $? -ne 0 ];then
 echo "ERROR in $0: the input JD #$JD# is out of the expected range between $min and $max"
 exit 1
fi

# JPL HORIZONS has answered every TLIST request with "LTP: input TIM outside +-500K range"
# since (at least) 2026-11-09, whatever the time format, while START_TIME/STOP_TIME requests
# work. Ask for a table that starts at the requested time (one row at that time and one a
# minute later) and use its first row.
JD_STOP=$(echo "$JD" | awk '{printf "%.8f", $1 + 0.0007}')
HORIZONS_TIME_PARAMETERS="START_TIME='JD${JD}'&STOP_TIME='JD${JD_STOP}'&STEP_SIZE='1%20m'"

for SPACECRAFT_NAME in JWST Chandra XMM-Newton ;do
 # Match the spacecraft name to its HORIZONS ID
 case "$SPACECRAFT_NAME" in
  "JWST") SPACECRAFT_ID="-170" ;;
  "Chandra") SPACECRAFT_ID="-151" ;;
  "XMM-Newton") SPACECRAFT_ID="-125989" ;;
  *) echo "Invalid spacecraft name" ; exit 1 ;;
 esac
 # As far as I can tell, JD is in UT time system
 # sed 's/ [*CNAmrets] /   /g' is to remove Moon Sun presence markers and the likes - they may appear if MPC_CODE is set
 #SPACECRAFT_RA_DEC_MAG_STRING=$(curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --insecure --silent --show-error "https://ssd.jpl.nasa.gov/api/horizons.api?format=text&COMMAND='$SPACECRAFT_ID'&OBJ_DATA='YES'&MAKE_EPHEM='YES'&EPHEM_TYPE='OBSERVER'&CENTER='$MPC_CODE'&TLIST='$JD'&QUANTITIES='1,9'" | grep -B1 '$$EOE' | head -n1 | sed 's/ [*CNAmrets][*CNAmrets ]/   /g' | awk '{printf "%02d:%02d:%05.2f %+03d:%02d:%04.1f %4.1fmag",$3,$4,$5,$6,$7,$8,$9}')
 SPACECRAFT_RA_DEC_MAG_STRING=$(curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --insecure --silent --show-error "https://ssd.jpl.nasa.gov/api/horizons.api?format=text&COMMAND='$SPACECRAFT_ID'&OBJ_DATA='YES'&MAKE_EPHEM='YES'&EPHEM_TYPE='OBSERVER'&CENTER='$MPC_CODE'&$HORIZONS_TIME_PARAMETERS&QUANTITIES='1,9'" | grep -A1 '$$SOE' | tail -n1 | sed 's/ [*CNAmrets][*CNAmrets ]/   /g' | awk '{printf "%02d:%02d:%05.2f %s:%02d:%04.1f %4.1fmag\n",$3,$4,$5,$6,$7,$8,$9}')
 if [ -z "$SPACECRAFT_RA_DEC_MAG_STRING" ];then
  # something is wrong - let's try to reconnect via the reverse proxy
  #SPACECRAFT_RA_DEC_MAG_STRING=$(curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --insecure --silent --show-error "https://kirx.net/horizons/api/horizons.api?format=text&COMMAND='$SPACECRAFT_ID'&OBJ_DATA='YES'&MAKE_EPHEM='YES'&EPHEM_TYPE='OBSERVER'&CENTER='$MPC_CODE'&TLIST='$JD'&QUANTITIES='1,9'" | grep -B1 '$$EOE' | head -n1 | sed 's/ [*CNAmrets][*CNAmrets ]/   /g' | awk '{printf "%02d:%02d:%05.2f %+03d:%02d:%04.1f %4.1fmag",$3,$4,$5,$6,$7,$8,$9}')
  SPACECRAFT_RA_DEC_MAG_STRING=$(curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --insecure --silent --show-error "https://kirx.net/horizons/api/horizons.api?format=text&COMMAND='$SPACECRAFT_ID'&OBJ_DATA='YES'&MAKE_EPHEM='YES'&EPHEM_TYPE='OBSERVER'&CENTER='$MPC_CODE'&$HORIZONS_TIME_PARAMETERS&QUANTITIES='1,9'" | grep -A1 '$$SOE' | tail -n1 | sed 's/ [*CNAmrets][*CNAmrets ]/   /g' | awk '{printf "%02d:%02d:%05.2f %s:%02d:%04.1f %4.1fmag\n",$3,$4,$5,$6,$7,$8,$9}')
  if [ -z "$SPACECRAFT_RA_DEC_MAG_STRING" ];then
   # last dirch effort - try to reconnect via HTTP reverse proxy
   #SPACECRAFT_RA_DEC_MAG_STRING=$(curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --insecure --silent --show-error "http://kirx.net/horizons/api/horizons.api?format=text&COMMAND='$SPACECRAFT_ID'&OBJ_DATA='YES'&MAKE_EPHEM='YES'&EPHEM_TYPE='OBSERVER'&CENTER='$MPC_CODE'&TLIST='$JD'&QUANTITIES='1,9'" | grep -B1 '$$EOE' | head -n1 | sed 's/ [*CNAmrets][*CNAmrets ]/   /g' | awk '{printf "%02d:%02d:%05.2f %+03d:%02d:%04.1f %4.1fmag",$3,$4,$5,$6,$7,$8,$9}')
   SPACECRAFT_RA_DEC_MAG_STRING=$(curl $VAST_CURL_PROXY --connect-timeout 10 --retry 1 --insecure --silent --show-error "http://kirx.net/horizons/api/horizons.api?format=text&COMMAND='$SPACECRAFT_ID'&OBJ_DATA='YES'&MAKE_EPHEM='YES'&EPHEM_TYPE='OBSERVER'&CENTER='$MPC_CODE'&$HORIZONS_TIME_PARAMETERS&QUANTITIES='1,9'" | grep -A1 '$$SOE' | tail -n1 | sed 's/ [*CNAmrets][*CNAmrets ]/   /g' | awk '{printf "%02d:%02d:%05.2f %s:%02d:%04.1f %4.1fmag\n",$3,$4,$5,$6,$7,$8,$9}')
  fi
 fi
 # print results only if communication with Horizons worked
 if [ -n "$SPACECRAFT_RA_DEC_MAG_STRING" ];then
  # Verify the coordinates before adding them to spacecraft.txt
  if lib/hms2deg $SPACECRAFT_RA_DEC_MAG_STRING &> /dev/null ;then
   echo "$SPACECRAFT_RA_DEC_MAG_STRING $SPACECRAFT_NAME" | awk '{print $1" "$2" "$4}'
  fi
 fi
done

warn_spektr_rg() {
 # The factory can run with stderr discarded. Its processing log is embedded
 # in HTML, where UNMW promotes uppercase WARNING lines to the nightly summary.
 local message="Spektr-RG check skipped for JD $JD at $MPC_CODE. $1"
 echo "WARNING: $message" >&2
 if [ -n "$VAST_SPACECRAFT_LOG" ];then
  echo "Warning: $message" >> "$VAST_SPACECRAFT_LOG"
 fi
}

# HORIZONS has Spektr-R (-557), a different spacecraft. For Spektr-RG use
# https://www.projectpluto.com/sat_eph.htm, which shares its orbits with sat_id2.
# Coverage starts on 2019-07-14 UT. Only use Earth observers (e.g. skip STEREO-A, 500@-234).
if [[ "$MPC_CODE" =~ ^[[:alnum:]]{3}@399$ ]] && awk -v jd="$JD" 'BEGIN {exit (jd < 2458678.5)}' ;then
 # Request one unrounded epoch. The service can return HTTP 200 without a
 # position outside its coverage. Check the object and UTC MJD (printed to 5 decimals).
 SPEKTR_RG_URL="https://www.projectpluto.com/cgi-bin/sat_id/sat_cgi?obj_name=2019-040A&time=JD%20${JD}&num_steps=1&step_size=1m&obs_code=${MPC_CODE%@399}&mjd=on"
 # VAST_CURL_PROXY can contain multiple curl arguments.
 # shellcheck disable=SC2086
 if SPEKTR_RG_REPLY=$(curl $VAST_CURL_PROXY --connect-timeout 5 --max-time 10 --fail --silent --show-error "$SPEKTR_RG_URL");then
  SPEKTR_RG_POSITION=$(awk -v jd="$JD" '
   BEGIN {mjd = jd - 2400000.5}
   /^Ephemerides for / {target = ($3 == 44432 && $5 == "2019-040A")}
   target && $1 ~ /^[0-9]+[.][0-9]+$/ && $1 > mjd - 0.00001 && $1 < mjd + 0.00001 &&
     $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+([.][0-9]+)?$/ &&
     $5 ~ /^[+-][0-9][0-9]$/ && $6 ~ /^[0-9]+$/ && $7 ~ /^[0-9]+([.][0-9]+)?$/ {
    printf "%02d:%02d:%05.2f %s:%02d:%04.1f\n", $2,$3,$4,$5,$6,$7
    exit
   }' <<< "$SPEKTR_RG_REPLY")
  read -r RA DEC <<< "$SPEKTR_RG_POSITION"
  if [ -n "$SPEKTR_RG_POSITION" ] && lib/hms2deg "$RA" "$DEC" &> /dev/null ;then
   echo "$RA $DEC Spektr-RG"
  else
   warn_spektr_rg "Project Pluto returned no valid position."
  fi
 else
  warn_spektr_rg "Could not retrieve the ephemeris from Project Pluto."
 fi
fi
