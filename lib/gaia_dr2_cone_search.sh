#!/usr/bin/env bash
#
# Alternative Gaia DR2 cone search using a TAP service (the ESA Gaia archive by default)
# Drop-in replacement for vizquery when querying I/345/gaia2
# Output format matches vizquery: dist_arcsec Source RA_ICRS DE_ICRS Gmag RPmag Var
#
# TAP services (-service=...):
#  esa   the default: the ESA Gaia archive, table gaiadr2.gaia_source
#  gavo  the GAVO Data Center (Heidelberg), table gaia.dr2light: the same Gaia DR2 sources with
#        the same source_id, positions and G and RP magnitudes, but without phot_variable_flag,
#        so the Var column is always NOT_AVAILABLE (the known-star check of
#        util/transients/report_transient.sh only uses that column to pick out the source lines).
#        The check asks GAVO as its last resort, added when, from 2026-11-25, the ESA archive
#        answered every query with its 'preparations for DR4' web page while CDS VizieR was down.
#
# Exit codes: 0 - the query result is printed (it ends with the #END# line);
#             1 - error in the arguments, the service rejected the query, or the reply does not
#                 make sense (a client problem);
#             2 - the TAP service gave no query result: no complete reply in time,
#                 an HTTP 5xx, 408 or 429 status or a web page instead of the table (a service problem).
#                 GAVO (DaCHS) sends HTTP status 500 also when it rejects the query: an error that
#                 names the query (a syntax error, an unknown table or column) gives exit code 1.
#

#################################
# Set the safe locale
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

# Default values
MAX_RESULTS=3
SEARCH_RADIUS_ARCSEC=""
MAG_BRIGHT=0.0
MAG_FAINT=99.0
# Gaia column the magnitude range applies to: Gmag=... or RPmag=... on the command line
MAG_COLUMN="phot_g_mean_mag"
RA_DEG=""
DEC_DEG=""
SORT_BY="phot_g_mean_mag"
TIMEOUT_SEC=90
TAP_SERVICE="esa"

# Function to convert HMS to degrees
hms_to_deg() {
 local hms="$1"
 local h m s
 # Handle formats like "06:13:37.32" or "06 13 37.32"
 h=$(echo "$hms" | awk -F'[: ]' '{print $1}')
 m=$(echo "$hms" | awk -F'[: ]' '{print $2}')
 s=$(echo "$hms" | awk -F'[: ]' '{print $3}')
 echo "$h $m $s" | awk '{printf "%.9f", ($1 + $2/60 + $3/3600) * 15}'
}

# Function to convert DMS to degrees
dms_to_deg() {
 local dms="$1"
 local sign d m s
 # Handle formats like "+21:54:26.0" or "-21:54:26.0" or "21:54:26.0"
 sign=1
 if [[ "$dms" == -* ]]; then
  sign=-1
  dms="${dms:1}"
 elif [[ "$dms" == +* ]]; then
  dms="${dms:1}"
 fi
 d=$(echo "$dms" | awk -F'[: ]' '{print $1}')
 m=$(echo "$dms" | awk -F'[: ]' '{print $2}')
 s=$(echo "$dms" | awk -F'[: ]' '{print $3}')
 echo "$sign $d $m $s" | awk '{printf "%.9f", $1 * ($2 + $3/60 + $4/3600)}'
}

# Parse arguments (mimicking vizquery style)
while [[ $# -gt 0 ]]; do
 case "$1" in
  -c=*)
   # Coordinates: "-c=06:13:37.32 +21:54:26.0"
   COORDS="${1#-c=}"
   RA_HMS=$(echo "$COORDS" | awk '{print $1}')
   DEC_DMS=$(echo "$COORDS" | awk '{print $2}')
   RA_DEG=$(hms_to_deg "$RA_HMS")
   DEC_DEG=$(dms_to_deg "$DEC_DMS")
   shift
   ;;
  -c.rs=*)
   # Search radius in arcsec
   SEARCH_RADIUS_ARCSEC="${1#-c.rs=}"
   shift
   ;;
  -out.max=*)
   MAX_RESULTS="${1#-out.max=}"
   shift
   ;;
  Gmag=*|phot_g_mean_mag=*|RPmag=*|phot_rp_mean_mag=*)
   # Magnitude range: "Gmag=0.0..13.13" or "RPmag=0.0..13.13" - util/transients/report_transient.sh
   # passes "$GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK=..." and the TICA TESS camera settings use RPmag
   if [[ "$1" == RPmag=* ]] || [[ "$1" == phot_rp_mean_mag=* ]]; then
    MAG_COLUMN="phot_rp_mean_mag"
   else
    MAG_COLUMN="phot_g_mean_mag"
   fi
   MAG_RANGE="${1#*=}"
   MAG_BRIGHT=$(echo "$MAG_RANGE" | awk -F'[.][.]' '{print $1}')
   MAG_FAINT=$(echo "$MAG_RANGE" | awk -F'[.][.]' '{print $2}')
   shift
   ;;
  -sort=*)
   SORT_FIELD="${1#-sort=}"
   if [[ "$SORT_FIELD" == "Gmag" ]]; then
    SORT_BY="phot_g_mean_mag"
   elif [[ "$SORT_FIELD" == "RPmag" ]]; then
    SORT_BY="phot_rp_mean_mag"
   else
    echo "ERROR: Unknown sort field '$SORT_FIELD'. Supported values: Gmag, RPmag" >&2
    exit 1
   fi
   shift
   ;;
  -timeout=*)
   TIMEOUT_SEC="${1#-timeout=}"
   shift
   ;;
  -service=*)
   # The TAP service to ask: esa or gavo (see the top of this file)
   TAP_SERVICE="${1#-service=}"
   shift
   ;;
  -source=*|-site=*|-mime=*|-out.add=*|-out.form=*|-out=*)
   # Ignore vizquery-specific options
   shift
   ;;
  [!-]*=*)
   # Never drop a constraint silently: without its magnitude range the query
   # returns every star in the cone and each candidate looks like a known star
   echo "ERROR: unsupported constraint '$1'" >&2
   exit 1
   ;;
  *)
   shift
   ;;
 esac
done

# Validate required parameters
if [[ -z "$RA_DEG" ]] || [[ -z "$DEC_DEG" ]] || [[ -z "$SEARCH_RADIUS_ARCSEC" ]]; then
 echo "ERROR: Missing required parameters (coordinates or search radius)" >&2
 exit 1
fi

# The TAP service: its synchronous query endpoint, its Gaia DR2 source table and the select-list
# item that gives the variability flag column of the CSV reply
case "$TAP_SERVICE" in
 esa)
  TAP_SERVICE_NAME="ESA TAP"
  TAP_SYNC_URL="https://gea.esac.esa.int/tap-server/tap/sync"
  GAIA_DR2_TABLE="gaiadr2.gaia_source"
  VARFLAG_SELECT="phot_variable_flag"
  ;;
 gavo)
  # gaia.dr2light has no phot_variable_flag column: a constant takes its place, so the reply
  # has the same columns as ESA's and the conversion below is the same for both services
  TAP_SERVICE_NAME="GAVO TAP"
  TAP_SYNC_URL="https://dc.g-vo.org/tap/sync"
  GAIA_DR2_TABLE="gaia.dr2light"
  VARFLAG_SELECT="'NOT_AVAILABLE' AS phot_variable_flag"
  ;;
 *)
  echo "ERROR: Unknown TAP service '$TAP_SERVICE'. Supported values: esa, gavo" >&2
  exit 1
  ;;
esac

# Convert search radius from arcsec to degrees
SEARCH_RADIUS_DEG=$(echo "$SEARCH_RADIUS_ARCSEC" | awk '{printf "%.9f", $1/3600}')

# Build ADQL query
# Note: DISTANCE returns degrees, multiply by 3600 to get arcsec
ADQL_QUERY="SELECT TOP ${MAX_RESULTS} source_id, ra, dec, phot_g_mean_mag, phot_rp_mean_mag, ${VARFLAG_SELECT}, DISTANCE(POINT('ICRS', ra, dec), POINT('ICRS', ${RA_DEG}, ${DEC_DEG})) * 3600 AS dist_arcsec FROM ${GAIA_DR2_TABLE} WHERE 1=CONTAINS(POINT('ICRS', ra, dec), CIRCLE('ICRS', ${RA_DEG}, ${DEC_DEG}, ${SEARCH_RADIUS_DEG})) AND ${MAG_COLUMN} >= ${MAG_BRIGHT} AND ${MAG_COLUMN} <= ${MAG_FAINT} ORDER BY ${SORT_BY}"

# Query the TAP service
# -w appends the HTTP status code as the last line of the output.
# --max-filesize: the replies to the queries VaST sends (TOP 10 or fewer rows) are under 2 kB.
# From 2026-11-25 the ESA archive answered every query with its 1.5 MB 'preparations for DR4'
# web page, sent with HTTP status 200 and its size in the Content-Length header: curl now
# refuses it at once (exit code 63, 0.6 s) instead of downloading it for every candidate.
RESPONSE=$(curl -s --max-time "$TIMEOUT_SEC" --max-filesize 1000000 -w '\n%{http_code}' "$TAP_SYNC_URL" \
 -d "REQUEST=doQuery" \
 -d "LANG=ADQL" \
 -d "FORMAT=csv" \
 --data-urlencode "QUERY=${ADQL_QUERY}" 2>/dev/null)
CURL_EXIT_CODE=$?
# GAVO ends the CSV lines with CR LF: remove every CR before the reply is read, or it would
# stick to the last column of each line
RESPONSE=$(echo "$RESPONSE" | tr -d '\r')
HTTP_STATUS=$(echo "$RESPONSE" | tail -n 1)
RESPONSE=$(echo "$RESPONSE" | sed '$d')

# The reply is larger than --max-filesize allows: a web page, not the requested table
if [[ "$CURL_EXIT_CODE" -eq 63 ]]; then
 echo "ERROR: the $TAP_SERVICE_NAME service sent a reply larger than 1 MB (HTTP status $HTTP_STATUS) - a web page instead of the requested table, the service is probably down for maintenance" >&2
 exit 2
fi

# No complete reply: the time limit was reached, the connection failed or the transfer was cut short
if [[ "$CURL_EXIT_CODE" -ne 0 ]]; then
 echo "ERROR: no complete reply from the $TAP_SERVICE_NAME service within ${TIMEOUT_SEC}s (curl exit code $CURL_EXIT_CODE, HTTP status $HTTP_STATUS)" >&2
 exit 2
fi

# The service replied, but not with a query result: 5xx, 408 and 429 (overload, rate limit)
# are service problems, any other status (a malformed query, a missing table) is a client problem
if [[ "$HTTP_STATUS" != "200" ]]; then
 echo "ERROR: the $TAP_SERVICE_NAME service replied with HTTP status $HTTP_STATUS" >&2
 echo "$RESPONSE" | head -n 5 >&2
 # GAVO (DaCHS) rejects a query it cannot run with HTTP status 500, not 4xx: its error document
 # then names the problem of the query (checked 2026-12: a syntax error, an unknown table or
 # column, a bad value). That is a client problem - a broken query or a renamed table - not an
 # outage, which util/examples/test_gaia_dr2_clients.sh would let pass. Errors that do not name
 # the query (the database is down, a time limit) stay service problems.
 if echo "$RESPONSE" | grep -E -q 'value="ERROR">[^<]*(Could not parse your query|Could not locate table|No such field known|(column|relation|function|schema|operator)[^<]* does not exist|invalid input syntax)'; then
  echo "ERROR: the $TAP_SERVICE_NAME service rejected the query - a client problem, not an outage" >&2
  exit 1
 fi
 if [[ "$HTTP_STATUS" == 5* ]] || [[ "$HTTP_STATUS" == "408" ]] || [[ "$HTTP_STATUS" == "429" ]]; then
  exit 2
 fi
 exit 1
fi

if [[ -z "$RESPONSE" ]]; then
 echo "ERROR: empty reply from the $TAP_SERVICE_NAME service" >&2
 exit 2
fi

# Check for error response
if echo "$RESPONSE" | grep -E -q "ERROR|Exception"; then
 echo "$RESPONSE" >&2
 exit 1
fi

# The first line must be the header of the requested CSV table. Anything else (an HTML error
# or maintenance page) would be converted line by line into fake sources by the loop below.
if [[ "$(echo "$RESPONSE" | head -n 1)" != *source_id* ]]; then
 echo "ERROR: the $TAP_SERVICE_NAME reply is not the requested CSV table:" >&2
 echo "$RESPONSE" | head -n 5 >&2
 # A web page (HTML/XML) is the service talking, anything else means the client misread the reply
 if [[ "$(echo "$RESPONSE" | head -n 1)" == "<"* ]]; then
  exit 2
 fi
 exit 1
fi

# Convert CSV output to vizquery-like format
# Input:  source_id,ra,dec,phot_g_mean_mag,phot_rp_mean_mag,phot_variable_flag,dist_arcsec
# Output: dist_arcsec source_id RA_deg Dec_deg Gmag RPmag Var
echo "$RESPONSE" | tail -n +2 | while IFS=',' read -r source_id ra dec gmag rpmag varflag dist_arcsec; do
 # Handle empty/null values
 if [[ -z "$varflag" ]] || [[ "$varflag" == "" ]]; then
  varflag="NOT_AVAILABLE"
 fi
 if [[ -z "$rpmag" ]] || [[ "$rpmag" == "" ]]; then
  rpmag="99.9999"
 fi
 # Format to match vizquery output format
 # dist: 3 decimal places, RA: 11 decimal places with leading zeros, Dec: signed with 11 decimals, mags: 4 decimals
 printf " %.3f %s %015.11f %+.11f %.4f %.4f %s\n" "$dist_arcsec" "$source_id" "$ra" "$dec" "$gmag" "$rpmag" "$varflag"
done

echo "#END#"
