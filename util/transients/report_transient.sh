#!/usr/bin/env bash
#
# This script writes out a short summary about the possible transient.
# It is normally called by other scripts like util/transients/transient_factory_test31.sh
# and is not supposed to be run directly by user.
#

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

trap 'clean_tmp_files' EXIT HUP INT QUIT TERM


# Parse the command line arguments
if [ -z "$1" ]; then
 echo "Usage: $0 outNUMBER.dat"
 exit 1
fi
LIGHTCURVEFILE=$1

# Check that the input file is there
if [ ! -f "$LIGHTCURVEFILE" ];then
 echo "ERROR in $0: the input lightcurve file $LIGHTCURVEFILE does not exist!"
 exit 1
fi
if [ ! -s "$LIGHTCURVEFILE" ];then
 echo "ERROR in $0: the input lightcurve file $LIGHTCURVEFILE is empty!"
 exit 1
fi

## Find Source Extractor
#SEXTRACTOR=`command -v sex 2>/dev/null`
#if [ "" = "$SEXTRACTOR" ];then
# SEXTRACTOR=lib/bin/sex
#fi

#################################

REPORT_TRANSIENT_TMPFILE_JD=$(mktemp 2>/dev/null || echo "jd$$.dat")
export REPORT_TRANSIENT_TMPFILE_JD
REPORT_TRANSIENT_TMPFILE_RA=$(mktemp 2>/dev/null || echo "ra$$.dat")
export REPORT_TRANSIENT_TMPFILE_RA
REPORT_TRANSIENT_TMPFILE_DEC=$(mktemp 2>/dev/null || echo "dec$$.dat")
export REPORT_TRANSIENT_TMPFILE_DEC
REPORT_TRANSIENT_TMPFILE_MAG=$(mktemp 2>/dev/null || echo "mag$$.dat")
export REPORT_TRANSIENT_TMPFILE_MAG
REPORT_TRANSIENT_TMPFILE_X=$(mktemp 2>/dev/null || echo "x$$.dat")
export REPORT_TRANSIENT_TMPFILE_X
REPORT_TRANSIENT_TMPFILE_Y=$(mktemp 2>/dev/null || echo "y$$.dat")
export REPORT_TRANSIENT_TMPFILE_Y
REPORT_TRANSIENT_TMPFILE_SCRIPT=$(mktemp 2>/dev/null || echo "script$$.dat")
export REPORT_TRANSIENT_TMPFILE_SCRIPT

#################################


######### function to clean-up the temporary files before exiting #########
function clean_tmp_files {
 for TMP_FILE_TO_REMOVE in \
   "$REPORT_TRANSIENT_TMPFILE_JD" \
   "$REPORT_TRANSIENT_TMPFILE_RA" \
   "$REPORT_TRANSIENT_TMPFILE_DEC" \
   "$REPORT_TRANSIENT_TMPFILE_MAG" \
   "$REPORT_TRANSIENT_TMPFILE_X" \
   "$REPORT_TRANSIENT_TMPFILE_Y" \
   "$REPORT_TRANSIENT_TMPFILE_SCRIPT" \
   "${TEMP_FILE__SDWC_OUTPUT}" \
   "${TEMP_FILE__SDWC_OUTPUT}_exit_status.tmp" \
   "${TEMP_FILE__MPCheck_OUTPUT}" \
   "${TEMP_FILE__MPCheck_OUTPUT}_exit_status.tmp" \
   "${TEMP_FILE__UVCETI_OUTPUT}" \
   ra$$.dat dec$$.dat mag$$.dat script$$.dat dayfrac$$.dat jd$$.dat x$$.dat y$$.dat \
   tempilefallback_SDWC_OUTPUT_$$.tmp tempilefallback_MPCheck_OUTPUT_$$.tmp tempilefallback_UVCETI_OUTPUT_$$.tmp
 do
  if [ -n "$TMP_FILE_TO_REMOVE" ] && [ -f "$TMP_FILE_TO_REMOVE" ]; then
   rm -f "$TMP_FILE_TO_REMOVE"
  fi
 done
}


######### function to tell whether VizieR is unreachable #########
# VIZIER_UNREACHABLE comes from util/transients/transient_factory_test31.sh. When it is neither
# "yes" nor "no" (the factory does not probe VizieR when the known-star check reads a local
# catalog, and other callers do not set it), ask lib/choose_vizier_mirror.sh: it answers from
# the shared record of recent probes and probes the mirrors only when there is none. The answer
# is kept in VIZIER_UNREACHABLE (and the mirror that answered in VIZIER_SITE) for this process.
function vizier_is_unreachable {
 local VIZIER_SITE_FROM_PROBE
 if [ "$VIZIER_UNREACHABLE" != "yes" ] && [ "$VIZIER_UNREACHABLE" != "no" ];then
  if VIZIER_SITE_FROM_PROBE=$(lib/choose_vizier_mirror.sh 2>/dev/null) ;then
   VIZIER_UNREACHABLE="no"
   if [ -n "$VIZIER_SITE_FROM_PROBE" ];then
    VIZIER_SITE="$VIZIER_SITE_FROM_PROBE"
   fi
  else
   VIZIER_UNREACHABLE="yes"
  fi
 fi
 [ "$VIZIER_UNREACHABLE" = "yes" ]
}

######### function to tell whether the online identification can reach VizieR #########
# VIZIER_UNREACHABLE is about a mirror that serves the Gaia DR2 source table. The online
# identification (util/search_databases_with_vizquery.sh) does not need that table: it asks
# 2MASS and the variable star catalogs, which a mirror kept serving while CDS was down
# (vizier.idia.ac.za, Nov 2026), so it asks lib/choose_vizier_mirror.sh about 2MASS (from the
# shared record of recent probes; the mirrors are probed only when there is none). The answer
# is kept in ONLINE_ID_VIZIER_UNREACHABLE for this process.
function online_id_vizier_is_unreachable {
 if [ "$ONLINE_ID_VIZIER_UNREACHABLE" != "yes" ] && [ "$ONLINE_ID_VIZIER_UNREACHABLE" != "no" ];then
  if lib/choose_vizier_mirror.sh 2MASS > /dev/null 2>&1 ;then
   ONLINE_ID_VIZIER_UNREACHABLE="no"
  else
   ONLINE_ID_VIZIER_UNREACHABLE="yes"
  fi
 fi
 [ "$ONLINE_ID_VIZIER_UNREACHABLE" = "yes" ]
}


######### function to query Gaia DR2 (or a local catalog standing in for it) #########
# Uses the GAIA_DR2_CLIENT environment variable to select the source of the answer:
#  local         the local Gaia DR2 copy lib/catalogs/gaia_dr2 (lib/install_local_copy_of_GaiaDR2.sh),
#                the same release the online services are asked for
#  tycho2_ucac5  EXPERIMENTAL: the local Tycho-2 (lib/catalogs/tycho2_zones, built from
#                lib/catalogs/tycho2) and UCAC5 (lib/catalogs/ucac5) copies together
#  esa_tap       the ESA Gaia archive, then VizieR
#  vizquery      VizieR, then the ESA Gaia archive
# A local catalog that cannot be read falls back to the online services. VizieR is not
# asked when the factory found it unreachable (VIZIER_UNREACHABLE=yes). When none of these
# gives a query result, Gaia DR2 at the GAVO Data Center (Heidelberg, table gaia.dr2light) is
# asked as the last resort: from 2026-11-25 the ESA archive answered every query with its
# 'preparations for DR4' web page while CDS VizieR was down too, so on a host without the
# local copy the check found no star at all and kept every candidate. GAVO's gaia.dr2light
# gave the same answers as ESA and as the local copy in 506 test queries (2026-12-01).
# GAIA_DR2_GAVO_FALLBACK=no switches the GAVO fallback off.
# Arguments are passed through to the selected client in vizquery-compatible format.
# Output format is the same for all clients.
# Return code: 0 - a query result is printed (it may list no star);
#              2 - no result, and every source that was asked failed as a service: no
#                  complete reply in time, an overloaded or unreachable server, a web page
#                  in place of the table (exit code 2 of lib/gaia_dr2_cone_search.sh, no
#                  #END# marker from VizieR) - an outage;
#              1 - no result for any other reason: a local catalog that was chosen could not
#                  be read, a service rejected the query or sent a reply that makes no sense
#                  (exit code 1 of lib/gaia_dr2_cone_search.sh), or there was nothing to ask.
#                  This is a problem on our side until proven otherwise, and it must not be
#                  taken for an outage: a broken query would then hide behind one.
function query_gaia_dr2 {
 local coords="$1"
 local search_radius_arcsec="$2"
 local mag_bright="$3"
 local mag_faint="$4"
 local sort_band="$5"
 local max_results="$6"
 local VIZIER_REPLY
 local ESA_ASKED="no"
 local TAP_CLIENT_EXIT_CODE
 local A_SERVICE_WAS_ASKED="no"
 local ONLY_SERVICE_PROBLEMS="yes"

 # Default to vizquery if GAIA_DR2_CLIENT is not set
 if [ -z "$GAIA_DR2_CLIENT" ]; then
  GAIA_DR2_CLIENT="vizquery"
 fi

 if [ "$GAIA_DR2_CLIENT" = "local" ] && [ -x lib/catalogs/local_star_catalog ]; then
  if lib/catalogs/local_star_catalog search -cat=gaia_dr2:lib/catalogs/gaia_dr2 \
   -c="$coords" \
   -c.rs="$search_radius_arcsec" \
   -out.max="$max_results" \
   -sort="$sort_band" \
   "$sort_band=$mag_bright..$mag_faint" 2>/dev/null ;then
   return 0
  fi
  ONLY_SERVICE_PROBLEMS="no"
 fi
 if [ "$GAIA_DR2_CLIENT" = "tycho2_ucac5" ] && [ -x lib/catalogs/local_star_catalog ]; then
  if lib/catalogs/local_star_catalog search -cat=tycho2:lib/catalogs/tycho2_zones -cat=ucac5:lib/catalogs/ucac5 \
   -c="$coords" \
   -c.rs="$search_radius_arcsec" \
   -out.max="$max_results" \
   -sort="$sort_band" \
   "$sort_band=$mag_bright..$mag_faint" 2>/dev/null ;then
   return 0
  fi
  ONLY_SERVICE_PROBLEMS="no"
 fi

 # Ask ESA first when it was chosen, when VizieR is known to be unreachable, and when a
 # local catalog failed. When ESA does not reply with a query result the client prints
 # nothing on stdout and exits with a non-zero code: ask VizieR instead, otherwise the
 # known-star check below would silently treat every candidate as "no Gaia star here".
 # ESA's synchronous TAP service may keep a query queued for over a minute: on 2026-11-05 its
 # answers took 1.5-89 s (median 23 s), and the former 30 s limit discarded a third of them.
 # A refusal (HTTP 503, queue full) or an outage still fails within seconds, so the 90 s limit
 # costs time only while ESA is slow but answering.
 if [ "$GAIA_DR2_CLIENT" != "vizquery" ] || [ "$VIZIER_UNREACHABLE" = "yes" ]; then
  ESA_ASKED="yes"
  if [ -x lib/gaia_dr2_cone_search.sh ];then
   lib/gaia_dr2_cone_search.sh \
    -c="$coords" \
    -c.rs="$search_radius_arcsec" \
    -out.max="$max_results" \
    -sort="$sort_band" \
    "$sort_band=$mag_bright..$mag_faint" \
    -timeout=90 2>/dev/null
   TAP_CLIENT_EXIT_CODE=$?
   if [ $TAP_CLIENT_EXIT_CODE -eq 0 ];then
    return 0
   fi
   A_SERVICE_WAS_ASKED="yes"
   if [ $TAP_CLIENT_EXIT_CODE -ne 2 ];then
    ONLY_SERVICE_PROBLEMS="no"
   fi
  fi
 fi
 # VizieR (when it is not known whether VizieR answers, find out first: a local catalog that
 # cannot be read must not cost every candidate a VizieR timeout while CDS is down)
 if [ -n "$VIZIER_SITE" ] && ! vizier_is_unreachable ; then
  VIZIER_REPLY=$($TIMEOUTCOMMAND_GAIA_VIZIER lib/vizquery \
   -site="$VIZIER_SITE" \
   -mime=text \
   -source=I/345/gaia2 \
   -out.max="$max_results" \
   -out.add=_r \
   -out.form=mini \
   -sort="$sort_band" \
   "$sort_band=$mag_bright..$mag_faint" \
   -c="$coords" \
   -c.rs="$search_radius_arcsec" \
   -out=Source,RA_ICRS,DE_ICRS,Gmag,RPmag,Var 2>/dev/null)
  # A reply with the #END# marker is a complete answer, also when it lists no star
  if echo "$VIZIER_REPLY" | grep -q '#END#' ;then
   echo "$VIZIER_REPLY"
   return 0
  fi
  A_SERVICE_WAS_ASKED="yes"
 fi
 # VizieR gave no complete reply: when GAIA_DR2_CLIENT=vizquery was chosen at the start of
 # the run, ESA has not been asked yet. (Until 2026-11 the check relied on VizieR alone
 # whenever the per-run probe picked it, and found no star at all while CDS was down.)
 # Whether ESA was asked is tracked, not derived from VIZIER_UNREACHABLE: vizier_is_unreachable
 # may have changed it from "unknown" to "yes" above, and ESA was then never asked.
 if [ "$ESA_ASKED" = "no" ] && [ -x lib/gaia_dr2_cone_search.sh ]; then
  lib/gaia_dr2_cone_search.sh \
   -c="$coords" \
   -c.rs="$search_radius_arcsec" \
   -out.max="$max_results" \
   -sort="$sort_band" \
   "$sort_band=$mag_bright..$mag_faint" \
   -timeout=90 2>/dev/null
  TAP_CLIENT_EXIT_CODE=$?
  if [ $TAP_CLIENT_EXIT_CODE -eq 0 ];then
   return 0
  fi
  A_SERVICE_WAS_ASKED="yes"
  if [ $TAP_CLIENT_EXIT_CODE -ne 2 ];then
   ONLY_SERVICE_PROBLEMS="no"
  fi
 fi
 # The last resort: Gaia DR2 at the GAVO Data Center (see the note above this function).
 # The time limit is the same 90 s as for ESA. It used to be 30 s: from hawkeye on
 # 2026-12-01/02 GAVO answered all of 1082 timed queries within 5.7 s (median 2.4 s; one
 # earlier query took 98 s, apparently a cold start). From a GitHub runner on 2026-12-03,
 # with ESA answering HTTP 429 and CDS down, the same queries took 8-67 s (3 of 10 over
 # 30 s), and the Sgr-04 test field kept 187 candidates instead of about 130: a query without
 # an answer keeps its candidate. A refusal (an HTTP error, a closed port) still fails within
 # seconds; a host that does not reply at all now costs 90 s per candidate instead of 30 s.
 if [ "$GAIA_DR2_GAVO_FALLBACK" != "no" ] && [ -x lib/gaia_dr2_cone_search.sh ]; then
  lib/gaia_dr2_cone_search.sh \
   -service=gavo \
   -c="$coords" \
   -c.rs="$search_radius_arcsec" \
   -out.max="$max_results" \
   -sort="$sort_band" \
   "$sort_band=$mag_bright..$mag_faint" \
   -timeout=90 2>/dev/null
  TAP_CLIENT_EXIT_CODE=$?
  if [ $TAP_CLIENT_EXIT_CODE -eq 0 ];then
   return 0
  fi
  A_SERVICE_WAS_ASKED="yes"
  if [ $TAP_CLIENT_EXIT_CODE -ne 2 ];then
   ONLY_SERVICE_PROBLEMS="no"
  fi
 fi
 # No source gave a query result. The caller must tell this apart from a result that lists
 # no star, and an outage from a problem on our side (see the return codes above this
 # function and the status file written after the query_gaia_dr2 call below).
 if [ "$A_SERVICE_WAS_ASKED" = "yes" ] && [ "$ONLY_SERVICE_PROBLEMS" = "yes" ];then
  return 2
 fi
 return 1
}


# TRAP!! If we whant to identify a flare, there will be no sense to search for an asteroid on the reference image.
# Use the first discovery image instead!
REFERENCE_IMAGE=$(grep "Ref.  image:" vast_summary.log | awk '{print $6}')

# Assume that the second first-epoch image is always supplied as the second image on the command line
SECOND_REFERENCE_IMAGE=$(head -n2 vast_image_details.log | tail -n1 | awk '{print $17}')

#     Reference image    2010 12 10.0833  2455540.5834  13.61  06:29:12.25 +26:24:19.4
echo "<table style='font-family:monospace;font-size:12px;'>
<tr><th></th><th>                     Date (UTC)   </th><th>    JD(UTC)  </th><th>    mag. </th><th> R.A. & Dec.(J2000)   </th><th>X & Y (pix)</th><th>    Image</th></tr>"

N=0
SEXTRACTOR_FLAGS_COMMENTS=""
SPACECRAFT_DETECTIONS=""

# Make sure there are no files with names we want to use
clean_tmp_files

while read JD MAG MERR X Y APP FITSFILE REST ;do
 # At this point, we should somehow have a WCS calibrated image named $WCS_IMAGE_NAME
 WCS_IMAGE_NAME=wcs_$(basename "$FITSFILE")
 WCS_IMAGE_NAME="${WCS_IMAGE_NAME/wcs_wcs_/wcs_}"
 WCS_IMAGE_NAME="${WCS_IMAGE_NAME/.fz/}"
 if [ ! -f "$WCS_IMAGE_NAME" ];then
  echo "ERROR: cannot find plate-solved image $WCS_IMAGE_NAME" 
  clean_tmp_files
  exit 1
 fi
 SEXTRACTOR_CATALOG_NAME="$WCS_IMAGE_NAME".wcscat
 UCAC5_SOLUTION_NAME="$WCS_IMAGE_NAME".wcscat.ucac5
 # util/solve_plate_with_UCAC5 is supposed to be called before running this script
 DATE_INFO=$(util/get_image_date "$FITSFILE" 2>&1)
 JD_FROM_IMAGE_HEADER=$(echo "$DATE_INFO" | grep -v '= JD' | grep '        JD ' | awk '{print $2}')
 # The TTU factory runs VaST with --UTC and corrects each lightcurve row
 # after calibration. Verify the offset from correct_qhy600_timestamps.py
 # against this image and measured Y (3 ms tolerance), even on partial runs.
 # The unmodified frame time remains the spacecraft lookup key.
 JD_UTC="$JD_FROM_IMAGE_HEADER"
 if [[ ${CAMERA_SETTINGS:-} == TTUQ[12]b1x1 && "$JD" != "$JD_FROM_IMAGE_HEADER" ]] &&
    awk -v y="$Y" -v jd="$JD" -v image="$JD_FROM_IMAGE_HEADER" 'BEGIN {
      residual=(jd-image)*86400 - (0.98 + 0.000085*(y-3194.5))
      exit !(jd == jd+0 && y == y+0 && y >= 1 && y <= 6388 && residual >= -0.003 && residual <= 0.003)
    }' ;then
  JD_UTC="$JD"
  # Round before converting to a calendar date so the MPC day can roll
  # over at midnight. Dayfraction retains more digits than "MPC format".
  JD_SHORT=$(printf "%.6f" "$JD_UTC")
  DATE_INFO=$(util/get_image_date "$JD_SHORT" 2>&1)
  read -r YEAR MONTH DAYFRAC_SHORT < <(awk '$1=="Dayfraction" {printf "%s %s %09.6f\n",$2,$3,$4}' <<< "$DATE_INFO")
 else
  JD_SHORT=$(printf "%.5f" "$JD_UTC")
  read -r YEAR MONTH DAYFRAC_SHORT < <(awk '/MPC format/ {printf "%s %s %08.5f\n",$3,$4,$5}' <<< "$DATE_INFO")
 fi
 # If there is a UCAC5 plate solution with local corrections - use it,
 # otherwise rely on the positions computed using only the WCS header
 if [ -f "$UCAC5_SOLUTION_NAME" ];then
  # this is used by util/transients/transient_factory_test31.sh
  RADEC=$(lib/find_star_in_wcs_catalog "$X" "$Y" < "$UCAC5_SOLUTION_NAME")
  if [ $? -ne 0 ];then
   echo "(1) error in $0 failed to run  lib/find_star_in_wcs_catalog $X $Y < $UCAC5_SOLUTION_NAME"
   clean_tmp_files
   exit 1
  fi
 elif [ -f "$SEXTRACTOR_CATALOG_NAME" ];then
  echo "WARNING from $0 -- UCAC5 catalog $UCAC5_SOLUTION_NAME not found - falling back to uncorrected catalog $SEXTRACTOR_CATALOG_NAME"
  # this is used by util/transients/report_transient.sh
  RADEC=$(lib/find_star_in_wcs_catalog "$X" "$Y" < "$SEXTRACTOR_CATALOG_NAME")
  if [ $? -ne 0 ];then
   echo "(2) error in $0 failed to run  lib/find_star_in_wcs_catalog $X $Y < $SEXTRACTOR_CATALOG_NAME"
   clean_tmp_files
   exit 1
  fi
 else
  echo "ERROR in $0 -- cannot find any of the plate-solved-image-related catalogs: $UCAC5_SOLUTION_NAME $SEXTRACTOR_CATALOG_NAME" 
  clean_tmp_files
  exit 1
 fi
 #
 RA=$(echo "$RADEC" | awk '{print $1}')
 DEC=$(echo "$RADEC" | awk '{print $2}')
 MAG=$(echo "$MAG" | awk '{printf "%.2f",$1}')

 # Do not use the first-epoch images for computing average values (positions, dates, magnitdes)
 if [ "$FITSFILE" != "$REFERENCE_IMAGE" ] && [ "$FITSFILE" != "$SECOND_REFERENCE_IMAGE" ] ;then
  echo "$JD_UTC" >> "$REPORT_TRANSIENT_TMPFILE_JD"
  if [ -n "$VAST_SPACECRAFT_URL" ] && [ -s spacecraft_service.json ];then
   SPACECRAFT_DETECTIONS+="$JD_UTC $RA $DEC $JD_FROM_IMAGE_HEADER"$'\n'
  fi
  echo "$RA" >> "$REPORT_TRANSIENT_TMPFILE_RA"
  echo "$DEC" >> "$REPORT_TRANSIENT_TMPFILE_DEC"
  echo "$MAG" >> "$REPORT_TRANSIENT_TMPFILE_MAG"
  echo "$X" >> "$REPORT_TRANSIENT_TMPFILE_X"
  echo "$Y" >> "$REPORT_TRANSIENT_TMPFILE_Y"
 fi
 
 if [ "$FITSFILE" != "$REFERENCE_IMAGE" ] ;then
  N=$((N+1))
  echo -n "<tr><td>Discovery image $N   &nbsp;&nbsp;</td>"
 else
  echo -n "<tr><td>Reference image     &nbsp;&nbsp;</td>"
 fi # if [ "$FITSFILE" != "$REFERENCE_IMAGE" ] ;then
 X=$(printf "%04.0f" "$X") # purely for visualisation purposes
 Y=$(printf "%04.0f" "$Y") # purely for visualisation purposes
 echo "<td>$YEAR $MONTH $DAYFRAC_SHORT &nbsp;&nbsp;</td><td> $JD_SHORT &nbsp;&nbsp;</td><td> $MAG &nbsp;&nbsp;</td><td>" "$(lib/deg2hms $RADEC)" "&nbsp;&nbsp;</td><td>$X $Y &nbsp;&nbsp;</td><td>$FITSFILE</td></tr>"
 # Keep annotations outside the table: unmw parses numeric cells and the
 # MPC formatter parses the existing HTML tag positions.
 # Match a complete token; old lightcurves without metadata are unchanged.
 SE_FLAGS_VALUE=$(printf '%s\n' "$REST" | awk '{for (i=1;i<=NF;i++) if ($i ~ /^SE_FLAGS=[0-9]+$/) {split($i,a,"="); if (length(a[2])<=3 && a[2]+0<=255) print a[2]+0; exit}}')
 if [ -n "$SE_FLAGS_VALUE" ];then
  SE_FLAGS_NOTE=""
  if [ "$((SE_FLAGS_VALUE & 4))" -ne 0 ];then
   SE_FLAGS_NOTE=" <b>SATURATED - magnitude unreliable.</b>"
  fi
  SEXTRACTOR_FLAGS_COMMENTS="${SEXTRACTOR_FLAGS_COMMENTS}JD ${JD_SHORT}: SE_FLAGS=${SE_FLAGS_VALUE}.${SE_FLAGS_NOTE}<br>"
 fi
done < "$LIGHTCURVEFILE"
# Keep the closing tag and optional paragraph on the same output line.
# test_vast.sh and unmw/autoprocess.sh look back a fixed number of lines
# from the mean position to the candidate anchor and discovery rows.
printf '</table>'
if [ -n "$SEXTRACTOR_FLAGS_COMMENTS" ];then
 printf '<p>SExtractor measurement flags:<br>%s</p>' "$SEXTRACTOR_FLAGS_COMMENTS"
fi
printf '\n'

# We need to reformat util/colstat output to make it look like a small shell script
util/colstat < "$REPORT_TRANSIENT_TMPFILE_RA" 2>/dev/null | sed 's: ::g' | sed 's:MAX-MIN:MAXtoMIN:g' | sed 's:MAD\*1.48:MADx148:g' | sed 's:IQR/1.34:IQRd134:g' > "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR running util/colstat in $0" 
 clean_tmp_files
 exit 1
fi
. "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR running $REPORT_TRANSIENT_TMPFILE_SCRIPT in $0" 
 clean_tmp_files
 exit 1
fi
RA_MEAN=$MEAN
# We remove '+' because bc doesn't like it
RA_MEAN=${RA_MEAN//"+"/}
RA_MAX=$MAX
RA_MAX=${RA_MAX//"+"/}
RA_MIN=$MIN
RA_MIN=${RA_MIN//"+"/}
# The transient may sit right at the RA=0/360 seam, with one detection
# reporting RA ~359.999 and the other ~0.001. A naive column mean then
# lands near RA=180 - the opposite side of the sky - and every downstream
# catalog lookup (astcheck asteroids, exclusion lists, VSX, TNS links...)
# quietly queries the wrong position (found via the TICA TESS zero RA
# test: asteroid Whittemora at RA=00:00:00 was silently lost this way).
# Detect the seam by the absurd RA spread, recompute the statistics with
# the low-side RA values unwrapped by +360, and bring the mean back into
# [0,360). RA_MAX/RA_MIN keep the unwrapped values: they are only used as
# floats (span/validity checks), where the unwrapped frame is the
# meaningful one. The raw per-detection RA file is left untouched - the
# pairwise angular distances below are computed with
# lib/put_two_sources_in_one_field, which handles the wrap correctly.
TEST=$(awk -v a="$RA_MAX" -v b="$RA_MIN" 'BEGIN {print (a-b > 180.0) ? 1 : 0}')
if [ "$TEST" -eq 1 ];then
 awk '{if ($1 < 180.0) print $1+360.0; else print $1}' "$REPORT_TRANSIENT_TMPFILE_RA" > "$REPORT_TRANSIENT_TMPFILE_RA".unwrap
 util/colstat < "$REPORT_TRANSIENT_TMPFILE_RA".unwrap 2>/dev/null | sed 's: ::g' | sed 's:MAX-MIN:MAXtoMIN:g' | sed 's:MAD\*1.48:MADx148:g' | sed 's:IQR/1.34:IQRd134:g' > "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
 rm -f "$REPORT_TRANSIENT_TMPFILE_RA".unwrap
 . "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
 RA_MEAN=$MEAN
 RA_MEAN=${RA_MEAN//"+"/}
 RA_MAX=$MAX
 RA_MAX=${RA_MAX//"+"/}
 RA_MIN=$MIN
 RA_MIN=${RA_MIN//"+"/}
 RA_MEAN=$(awk -v a="$RA_MEAN" 'BEGIN {printf "%.7f", (a >= 360.0) ? a-360.0 : a}')
fi

util/colstat < "$REPORT_TRANSIENT_TMPFILE_DEC" 2>/dev/null | sed 's: ::g' | sed 's:MAX-MIN:MAXtoMIN:g' | sed 's:MAD\*1.48:MADx148:g' | sed 's:IQR/1.34:IQRd134:g' > "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR0003 in $0" 
 clean_tmp_files
 exit 1
fi
. "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR0004 in $0" 
 clean_tmp_files
 exit 1
fi
DEC_MEAN=$MEAN
DEC_MEAN=${DEC_MEAN//"+"/}
DEC_MAX=$MAX
DEC_MAX=${DEC_MAX//"+"/}
DEC_MIN=$MIN
DEC_MIN=${DEC_MIN//"+"/}

util/colstat < "$REPORT_TRANSIENT_TMPFILE_MAG" 2>/dev/null | sed 's: ::g' | sed 's:MAX-MIN:MAXtoMIN:g' | sed 's:MAD\*1.48:MADx148:g' | sed 's:IQR/1.34:IQRd134:g' > "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR0005 in $0" 
 clean_tmp_files
 exit 1
fi
. "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR0006 in $0" 
 clean_tmp_files
 exit 1
fi
MAG_MEAN=$(echo "$MEAN" | awk '{printf "%5.2f",$1}')
MAG_MEAN=${MAG_MEAN//"+"/}


util/colstat < "$REPORT_TRANSIENT_TMPFILE_JD" 2>/dev/null | sed 's: ::g' | sed 's:MAX-MIN:MAXtoMIN:g' | sed 's:MAD\*1.48:MADx148:g' | sed 's:IQR/1.34:IQRd134:g' > "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR0009 in $0" 
 clean_tmp_files
 exit 1
fi
##########################
# debug
#cp "$REPORT_TRANSIENT_TMPFILE_SCRIPT" /tmp/script_test.tmp
#cp "$REPORT_TRANSIENT_TMPFILE_JD" /tmp/jd_test.tmp
##########################
. "$REPORT_TRANSIENT_TMPFILE_SCRIPT"
if [ $? -ne 0 ];then
 echo "ERROR0010 in $0" 
 clean_tmp_files
 exit 1
fi
JD_MEAN="$MEAN"
JD_MEAN_SHORT=$(echo "$JD_MEAN" | awk '{printf "%.4f",$1}')
DATE_INFO=$(util/get_image_date "$JD_MEAN" 2>&1)
#YEAR_MEAN=$(echo "$DATE_INFO" | grep 'MPC format' | awk '{print $3}')
#MONTH_MEAN=$(echo "$DATE_INFO" | grep 'MPC format' | awk '{print $4}')
#DAYFRAC_MEAN=$(echo "$DATE_INFO" | grep 'MPC format' | awk '{printf "%08.5f",$5}')
#DAYFRAC_MEAN_SHORT=$(echo "$DAYFRAC_MEAN" | awk '{printf "%07.4f",$1}')
#DAYFRAC_MEAN_SUPERSHORT=$(echo "$DAYFRAC_MEAN" | awk '{printf "%05.2f",$1}')
YEAR_MEAN=$(echo "$DATE_INFO" | grep 'Dayfraction' | awk '{print $2}')
MONTH_MEAN=$(echo "$DATE_INFO" | grep 'Dayfraction' | awk '{print $3}')
DAYFRAC_MEAN=$(echo "$DATE_INFO" | grep 'Dayfraction' | awk '{printf "%08.5f",$4}')
DAYFRAC_MEAN_SHORT=$(echo "$DATE_INFO" | grep 'Dayfraction' | awk '{printf "%07.4f",$4}')
DAYFRAC_MEAN_SUPERSHORT=$(echo "$DATE_INFO" | grep 'Dayfraction' | awk '{printf "%05.2f",$4}')


#### Test for float numbers ####
for STRING_TO_TEST in "$RA_MEAN" "$RA_MAX" "$RA_MIN" "$DEC_MEAN" "$DEC_MAX" "$DEC_MIN" "$MAG_MEAN" "$DAYFRAC_MEAN" "$DAYFRAC_MEAN_SHORT" "$DAYFRAC_MEAN_SUPERSHORT" "$JD_MEAN" "$JD_MEAN_SHORT" ;do
 # remove leading and trailing white spaces from STRING_TO_TEST
 STRING_TO_TEST_NO_WHITESPACES=$(echo "$STRING_TO_TEST" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
 re='^[+-]?[0-9]+([.][0-9]+)?$'
 #if ! [[ $STRING_TO_TEST =~ $re ]] ; then
 if ! [[ $STRING_TO_TEST_NO_WHITESPACES =~ $re ]] ; then
  echo "ERROR in $0 : the string #$STRING_TO_TEST# is not a floating point number" 
  clean_tmp_files
  exit 1
 fi
done
################################
RA_SECOND_EPOCH_1=$(head -n1 "$REPORT_TRANSIENT_TMPFILE_RA")
DEC_SECOND_EPOCH_1=$(head -n1 "$REPORT_TRANSIENT_TMPFILE_DEC")
RA_SECOND_EPOCH_2=$(tail -n1 "$REPORT_TRANSIENT_TMPFILE_RA")
DEC_SECOND_EPOCH_2=$(tail -n1 "$REPORT_TRANSIENT_TMPFILE_DEC")

ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING=$(lib/put_two_sources_in_one_field "$RA_SECOND_EPOCH_1" "$DEC_SECOND_EPOCH_1"  "$RA_SECOND_EPOCH_2" "$DEC_SECOND_EPOCH_2" 2>&1 | grep 'Angular distance')
ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING="${ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING/Angular/angular}"
ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING="${ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING/degrees/deg}"
ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC=$(echo "$ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING" | awk '{printf "%.1f", $5*3600}')
ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_STRING="$ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC"
#
if [ -z "$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT" ];then
 MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT=8.4
fi
if [ -z "$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT" ];then
 MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT=11
fi
if [ -z "$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC" ];then
 MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC=$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT
fi
#
# Drop the coordinates consistencey test for super-bright objects (that will have large astrometic errors)
TEST=$(awk -v a="$MAG_MEAN" -v b="7.0" 'BEGIN {print (a > b) ? 1 : 0}')
if [ $TEST -eq 1 ];then
 # Reject candidates with large distance between the two second-epoch detections
 ### ==> Assumption about positional accuracy hardcoded here <===
 TEST=$(awk -v a="$ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC" -v b="$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT" 'BEGIN {print (a > b) ? 1 : 0}')
 if [ $TEST -eq 1 ];then
  echo "Rejecting candidate due to large distance ($ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC\") between the two second-epoch detections"
  clean_tmp_files
  exit 1
 fi
 #
fi
# Highlight candidates with suspiciously large distance between the two second-epoch detections
### ==> Assumption about positional accuracy hardcoded here <===
TEST=$(awk -v a="$ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC" -v b="$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT" 'BEGIN {print (a > b) ? 1 : 0}')
if [ $TEST -eq 1 ];then
 ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_STRING="<b><font color=\"red\">$ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC</font></b>"
else
 ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_STRING="<font color=\"green\">$ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC</font>"
fi

PIX_X_SECOND_EPOCH_1=$(head -n1 "$REPORT_TRANSIENT_TMPFILE_X")
PIX_Y_SECOND_EPOCH_1=$(head -n1 "$REPORT_TRANSIENT_TMPFILE_Y")
PIX_X_SECOND_EPOCH_2=$(tail -n1 "$REPORT_TRANSIENT_TMPFILE_X")
PIX_Y_SECOND_EPOCH_2=$(tail -n1 "$REPORT_TRANSIENT_TMPFILE_Y")
PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS=$(echo "$PIX_X_SECOND_EPOCH_1 $PIX_X_SECOND_EPOCH_2 $PIX_Y_SECOND_EPOCH_1 $PIX_Y_SECOND_EPOCH_2" | awk '{printf "%.1f", sqrt( ($1-$2)*($1-$2) + ($3-$4)*($3-$4) )}')
PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING="$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS"
### ==> Assumption about shift between second-epoch images hardcoded here <===
if [ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" = "0.0" ] || [ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" = "0.1" ] || [ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" = "0.2" ] || [ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" = "0.3" ] ;then
 PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING="<b><font color=\"red\">$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS</font></b>"
 if [ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ];then
  if [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "yes" ];then
   echo "Rejecting candidate as there is no shift in pixel position (shift $PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS pix) between the two second-epoch detections and REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES is set to '$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES'"
   clean_tmp_files
   exit 1   
  fi
 fi
else
 PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING="<font color=\"green\">$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS</font>"
fi

# Remove temporary files in case the script will exit after the final check
clean_tmp_files


RADEC_MEAN_HMS="$(lib/deg2hms $RA_MEAN $DEC_MEAN)"
RADEC_MEAN_HMS=${RADEC_MEAN_HMS//'\n'/}
RA_MEAN_HMS=$(echo "$RADEC_MEAN_HMS" | awk '{print $1}')
DEC_MEAN_HMS=$(echo "$RADEC_MEAN_HMS" | awk '{print $2}')
RA_MEAN_SPACES=${RA_MEAN_HMS//":"/" "}
DEC_MEAN_SPACES=${DEC_MEAN_HMS//":"/" "}



############
### Apply the never_exclude list to override all the following exclusion lists
SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=0
STAR_IN_NEVEREXCLUDE_LIST_MESSAGE=""
EXCLUSION_LIST_FILE="neverexclude_list.txt"
if [ -s "$EXCLUSION_LIST_FILE" ];then
 MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC)
 echo "$MATCH_OUTPUT" | grep -q "FOUND"
 if [ $? -eq 0 ];then
  SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
  STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
 fi
fi
#
# Check if the transient is a planetary moon
# The difference with the never_exclude list is the search radius
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="moons.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC=180
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   if [ -z "$THIS_IS_VAST_TEST" ];then
    SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
  fi
 fi
fi
#
# Check if the transient is a major planet
# The difference with the never_exclude list is the search radius
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="planets.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC=900
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   if [ -z "$THIS_IS_VAST_TEST" ];then
    SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
  fi
 fi
fi
#
#
# Check if the transient is a bright comet
# The difference with the never_exclude list is the search radius
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="comets.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  # The search radius has to match the one in util/transients/MPCheck_v2.sh
  EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC=120
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   if [ -z "$THIS_IS_VAST_TEST" ];then
    SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
  fi
 fi
fi
#
# Check if the transient was reported at TOCP
# The difference with the never_exclude list is the search radius
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="tocp_transients_list.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC=10
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   # note that this might cause different behavior between the test and manual runs
   # by affecting the content of exclusion_list_local.txt
   if [ -z "$THIS_IS_VAST_TEST" ];then
    SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
  fi
 fi
fi
#
#
# Check if the transient was recently seen by ASAS-SN
# The difference with the never_exclude list is the search radius
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="asassn_transients_list.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   if [ -z "$THIS_IS_VAST_TEST" ];then
    SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
  fi
 fi
fi
#
#
# Check if the transient is listed in the Transient Name Server
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="tns_transients_list.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   if [ -z "$THIS_IS_VAST_TEST" ];then
    SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
  fi
 fi
fi
#
#
# Check if the transient is a spacecraft
# The difference with the never_exclude list is the search radius
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
 EXCLUSION_LIST_FILE="spacecraft.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC=1800
  MATCH_OUTPUT=$(lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $EXCLUSION_LIST_FILE_CUSTOM_SEARCH_RADIUS_ARCSEC)
  echo "$MATCH_OUTPUT" | grep -q "FOUND"
  if [ $? -eq 0 ];then
   # I don't want this set for spacecraft as false IDs are very likely
   #if [ -z "$THIS_IS_VAST_TEST" ];then
   # SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT=1
   #fi
   STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="<b><font color=\"red\">This object is listed in $EXCLUSION_LIST_FILE</font> "$(echo "$MATCH_OUTPUT" | grep "FOUND" | awk -F'FOUND' '{print $2}')"</b>"
   # If the optional spacecraft service was used, compare each detection to the prediction for its own time.
   # The note is for the reader of the report only: a slow spacecraft may look like a stationary transient.
   if [ -n "${SPACECRAFT_DETECTIONS:-}" ];then
    SPACECRAFT_SERVICE_NOTE=$(python3 -I util/spacecraft_service.py match spacecraft_service.json <<< "$SPACECRAFT_DETECTIONS")
    if [ -n "$SPACECRAFT_SERVICE_NOTE" ];then
     STAR_IN_NEVEREXCLUDE_LIST_MESSAGE="$STAR_IN_NEVEREXCLUDE_LIST_MESSAGE<br>$SPACECRAFT_SERVICE_NOTE"
    fi
   fi
  fi
 fi
fi
#
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ];then
 ### Apply the exclusion list. It may be generated from the previous-day(s) report file(s) 
 #
 # We are not making a 'for' cycle here because we want different exclusion radii to be applied to different catalogs
 EXCLUSION_LIST_FILE="exclusion_list.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  # Exclude previously considered candidates
  lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC | grep -q "FOUND"
  if [ $? -eq 0 ];then
   echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in the exclusion list $EXCLUSION_LIST_FILE ****"
   clean_tmp_files
   exit 1
  fi
 fi 
 ### Apply the bright BSC bright stars exclusion list
 EXCLUSION_LIST_FILE="exclusion_list_bbsc.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" 240 | grep -q "FOUND"
  if [ $? -eq 0 ];then
   echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in the exclusion list $EXCLUSION_LIST_FILE ****"
   clean_tmp_files
   exit 1
  fi
 fi
 ### Apply the BSC bright stars exclusion list
 EXCLUSION_LIST_FILE="exclusion_list_bsc.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" 130 | grep -q "FOUND"
  if [ $? -eq 0 ];then
   echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in the exclusion list $EXCLUSION_LIST_FILE ****"
   clean_tmp_files
   exit 1
  fi
 fi
 ### Apply the Tycho-2 bright stars exclusion list
 EXCLUSION_LIST_FILE="exclusion_list_tycho2.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" 20 | grep -q "FOUND"
  if [ $? -eq 0 ];then
   echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in the exclusion list $EXCLUSION_LIST_FILE ****"
   clean_tmp_files
   exit 1
  fi
 fi 
 # It may be generated from the local
 EXCLUSION_LIST_FILE="exclusion_list_local.txt"
 if [ -s "$EXCLUSION_LIST_FILE" ];then
  lib/put_two_sources_in_one_field "$RA_MEAN_HMS" "$DEC_MEAN_HMS" "$EXCLUSION_LIST_FILE" $MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC | grep -q "FOUND"
  if [ $? -eq 0 ];then
   echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in the exclusion list $EXCLUSION_LIST_FILE ****"
   clean_tmp_files
   exit 1
  fi
 fi
 # -------- Forced-photometry-on-reference-images filter --------
 # See .claude/forced_photometry_reference_filter_design.md.
 # Runs BEFORE the Gaia DR2 / APASS network queries because it is local-only
 # and rejects ~95% of candidates that reach this stage; moving it earlier
 # saves a Gaia + APASS query per rejected candidate, and a later MPCheck +
 # online_id VizieR query that would have been spent on a doomed candidate.
 # Guarded by SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT (same as Gaia/APASS)
 # so never_exclude_list candidates are exempt.  Gated by
 # FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER=yes AND a 2-to-4-point
 # lightcurve:
 #   2 points = new-epoch-only source (classic transient candidate),
 #   3 points = 1 reference detection + 2 new (one-ref-match brightening),
 #   4 points = 2 reference detections + 2 new (brightening of an already
 #              catalogued star; including this case guards against star
 #              misidentifications where a ref-epoch detection gets matched
 #              to a different nearby star on the new images by mistake -
 #              forced photometry at (RA_MEAN_HMS, DEC_MEAN_HMS) on the ref
 #              images should recover the TRUE ref-epoch brightness at the
 #              candidate's position and therefore correctly reject the
 #              mis-match if it does not actually brighten).
 # Measures aperture photometry at (RA_MEAN_HMS, DEC_MEAN_HMS)
 # on both reference images, combines the per-ref detections with an
 # inverse-variance weighted average, and rejects unless
 #     FORCED_REF_MAG - NEW_MEAN_MAG > FLARE_MAG (0.9).
 # Additionally, if any reference image reports "edge" status (sky2xy places
 # the candidate position off the image, or the aperture/annulus extends
 # past the image boundary), the candidate is rejected unconditionally: the
 # forced-phot cross-check cannot be performed and an off-image position is
 # usually a symptom of a plate-solve / dither edge that produced a spurious
 # SExtractor detection in the first place.
 # All filter-status output goes to stderr so it lands in
 # transient_factory_test31.txt but does NOT clutter the HTML candidate
 # entry (which is produced later, only for survivors).
 # Buffer for up to 3 diagnostic lines (2 per-ref + 1 weighted average) to be
 # emitted inside this candidate's HTML <pre> block after the online_id line
 # for survivors; filter-decision lines (REJECTED/KEPT) stay on stderr only.
 FORCED_PHOT_HTML_BUFFER=""
 if [ "$FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER" = "yes" ];then
  FORCED_PHOT_NUM_LC=$(wc -l < "$LIGHTCURVEFILE")
  if [ "$FORCED_PHOT_NUM_LC" -ge 2 ] && [ "$FORCED_PHOT_NUM_LC" -le 4 ];then
   # NEW_MEAN_MAG = inverse-variance weighted average of the two newest
   # lightcurve points (new-epoch).  For a 2-point lightcurve both points
   # are new-epoch; for a 3-point lightcurve we drop the earliest JD (ref).
   FORCED_PHOT_NEW_MEAN_MAG=$(awk '
     BEGIN { n = 0; k = 0; sum_mw = 0; sum_w = 0; }
     { if (NF >= 3 && ($1+0)==$1 && ($2+0)==$2 && ($3+0)==$3) {
         jd[n]=$1; mag[n]=$2; err[n]=$3; n++;
       }
     }
     END {
       for (i=0; i<n; i++) for (j=i+1; j<n; j++) if (jd[i] > jd[j]) {
         t=jd[i];  jd[i]=jd[j];   jd[j]=t;
         t=mag[i]; mag[i]=mag[j]; mag[j]=t;
         t=err[i]; err[i]=err[j]; err[j]=t;
       }
       start = (n >= 2) ? n - 2 : 0;
       for (i=start; i<n; i++) {
         e = err[i];
         w = (e > 0 && e < 99) ? 1.0/(e*e) : 1.0;
         sum_mw += mag[i]*w; sum_w += w; k++;
       }
       if (k > 0 && sum_w > 0) printf "%.4f", sum_mw/sum_w; else print "";
     }
   ' "$LIGHTCURVEFILE")
   if [ -n "$FORCED_PHOT_NEW_MEAN_MAG" ];then
    FORCED_PHOT_DET_LIST=""
    FORCED_PHOT_HAD_EDGE=0
    FORCED_PHOT_HAD_SATURATED=0
    FORCED_PHOT_BAD_REGION_COUNT=0
    FORCED_PHOT_MEASURED_COUNT=0
    for FORCED_PHOT_REF_IMAGE_PATH in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" ;do
     if [ -z "$FORCED_PHOT_REF_IMAGE_PATH" ];then
      continue
     fi
     FORCED_PHOT_REF_BASENAME=$(basename "$FORCED_PHOT_REF_IMAGE_PATH")
     FORCED_PHOT_WCS_REF="wcs_$FORCED_PHOT_REF_BASENAME"
     FORCED_PHOT_WCS_REF="${FORCED_PHOT_WCS_REF/wcs_wcs_/wcs_}"
     FORCED_PHOT_WCS_REF="${FORCED_PHOT_WCS_REF/.fz/}"
     FORCED_PHOT_CALIB="calib.txt_param_ref_${FORCED_PHOT_WCS_REF}"
     if [ -f "${FORCED_PHOT_CALIB}.FAIL" ] || [ ! -s "$FORCED_PHOT_CALIB" ] || [ ! -s "${FORCED_PHOT_CALIB}.aperture" ] || [ ! -s "$FORCED_PHOT_WCS_REF" ];then
      FORCED_PHOT_LINE="Forced photometry on $FORCED_PHOT_WCS_REF at $RA_MEAN_HMS $DEC_MEAN_HMS:  99.00 +/- 99.00  calib_fail"
      echo "$FORCED_PHOT_LINE" >&2
      FORCED_PHOT_HTML_BUFFER="${FORCED_PHOT_HTML_BUFFER}${FORCED_PHOT_LINE}"$'\n'
      continue
     fi
     FORCED_PHOT_APER=$(cat "${FORCED_PHOT_CALIB}.aperture")
     FORCED_PHOT_SKY2XY=$(lib/bin/sky2xy "$FORCED_PHOT_WCS_REF" "$RA_MEAN_HMS" "$DEC_MEAN_HMS" 2>&1)
     if echo "$FORCED_PHOT_SKY2XY" | grep -q -e "off image" -e "offscale" ;then
      FORCED_PHOT_LINE="Forced photometry on $FORCED_PHOT_WCS_REF at $RA_MEAN_HMS $DEC_MEAN_HMS:  99.00 +/- 99.00  edge"
      echo "$FORCED_PHOT_LINE" >&2
      FORCED_PHOT_HTML_BUFFER="${FORCED_PHOT_HTML_BUFFER}${FORCED_PHOT_LINE}"$'\n'
      FORCED_PHOT_HAD_EDGE=1
      continue
     fi
     FORCED_PHOT_PX=$(echo "$FORCED_PHOT_SKY2XY" | awk '{print $5}')
     FORCED_PHOT_PY=$(echo "$FORCED_PHOT_SKY2XY" | awk '{print $6}')
     if [ -z "$FORCED_PHOT_PX" ] || [ -z "$FORCED_PHOT_PY" ];then
      FORCED_PHOT_LINE="Forced photometry on $FORCED_PHOT_WCS_REF at $RA_MEAN_HMS $DEC_MEAN_HMS:  99.00 +/- 99.00  edge"
      echo "$FORCED_PHOT_LINE" >&2
      FORCED_PHOT_HTML_BUFFER="${FORCED_PHOT_HTML_BUFFER}${FORCED_PHOT_LINE}"$'\n'
      FORCED_PHOT_HAD_EDGE=1
      continue
     fi
     FORCED_PHOT_RESULT=$(util/forced_photometry "$FORCED_PHOT_WCS_REF" "$FORCED_PHOT_PX" "$FORCED_PHOT_PY" "$FORCED_PHOT_APER" --calib "$FORCED_PHOT_CALIB" 2>/dev/null)
     if [ -z "$FORCED_PHOT_RESULT" ];then
      FORCED_PHOT_LINE="Forced photometry on $FORCED_PHOT_WCS_REF at $RA_MEAN_HMS $DEC_MEAN_HMS:  99.00 +/- 99.00  tool_fail"
      echo "$FORCED_PHOT_LINE" >&2
      FORCED_PHOT_HTML_BUFFER="${FORCED_PHOT_HTML_BUFFER}${FORCED_PHOT_LINE}"$'\n'
      continue
     fi
     FORCED_PHOT_RESULT_MAG=$(echo "$FORCED_PHOT_RESULT" | awk '{print $1}')
     FORCED_PHOT_RESULT_ERR=$(echo "$FORCED_PHOT_RESULT" | awk '{print $2}')
     FORCED_PHOT_RESULT_STATUS=$(echo "$FORCED_PHOT_RESULT" | awk '{print $3}')
     # Airmass-aware zero-point term (see .claude/airmass_zeropoint_forced_photometry_design.md):
     # adjust the magnitude before it enters the HTML line and the filter decision below
     FORCED_PHOT_AIRMASS_NOTE=""
     if [ "$FORCED_PHOTOMETRY_AIRMASS_ZEROPOINT" = "yes" ] && [ -s "${FORCED_PHOT_CALIB}.airmass" ];then
      FORCED_PHOT_AIRMASS_LINE=$(head -n1 "${FORCED_PHOT_CALIB}.airmass")
      if [ "$(echo "$FORCED_PHOT_AIRMASS_LINE" | awk '{print $1}')" = "OK" ];then
       FORCED_PHOT_AMXY_TMP=$(mktemp 2>/dev/null || echo "forcedphot_amxy_$$.tmp")
       printf '%s %s\n' "$FORCED_PHOT_PX" "$FORCED_PHOT_PY" > "$FORCED_PHOT_AMXY_TMP"
       FORCED_PHOT_SITE_ARGS=()
       if [ -n "$AIRMASS_ZP_SITELAT" ] && [ -n "$AIRMASS_ZP_SITELONG" ];then
        FORCED_PHOT_SITE_ARGS=(--sitelat "$AIRMASS_ZP_SITELAT" --sitelong "$AIRMASS_ZP_SITELONG")
       fi
       FORCED_PHOT_XT=$(util/pixel_flux_airmass_correction -k 1 --predict-list "$FORCED_PHOT_AMXY_TMP" "${FORCED_PHOT_SITE_ARGS[@]}" "$FORCED_PHOT_WCS_REF" 2>/dev/null | awk 'f {print $4} /^# X_pix/ {f=1}')
       rm -f "$FORCED_PHOT_AMXY_TMP"
       if [ -n "$FORCED_PHOT_XT" ];then
        FORCED_PHOT_RESULT_MAG=$(echo "$FORCED_PHOT_AIRMASS_LINE" | awk -v m="$FORCED_PHOT_RESULT_MAG" -v xt="$FORCED_PHOT_XT" '{x=xt+0; if (x<$9) x=$9; if (x>$10) x=$10; if (m+0 < 90.0) {printf "%.4f", m+$2+$3*x} else {printf "%s", m} }')
        FORCED_PHOT_AIRMASS_NOTE="  airmass-corrected"
       fi
      fi
     fi
     # Round only for display; internal math below keeps the full precision
     FORCED_PHOT_RESULT_DISPLAY=$(awk -v m="$FORCED_PHOT_RESULT_MAG" -v e="$FORCED_PHOT_RESULT_ERR" 'BEGIN {printf "%.2f +/- %.2f", m, e}')
     FORCED_PHOT_LINE="Forced photometry on $FORCED_PHOT_WCS_REF at $RA_MEAN_HMS $DEC_MEAN_HMS:  $FORCED_PHOT_RESULT_DISPLAY  $FORCED_PHOT_RESULT_STATUS$FORCED_PHOT_AIRMASS_NOTE"
     echo "$FORCED_PHOT_LINE" >&2
     FORCED_PHOT_HTML_BUFFER="${FORCED_PHOT_HTML_BUFFER}${FORCED_PHOT_LINE}"$'\n'
     # Count this reference image as actually measured (a status string was returned)
     FORCED_PHOT_MEASURED_COUNT=$((FORCED_PHOT_MEASURED_COUNT + 1))
     if [ "$FORCED_PHOT_RESULT_STATUS" = "edge" ];then
      # The util/forced_photometry binary itself can report "edge" when the
      # aperture or background annulus extends past the image boundary even
      # though sky2xy placed the center on the image.  Treat that the same
      # as an sky2xy edge: remember it and reject after the loop.
      FORCED_PHOT_HAD_EDGE=1
     fi
     if [ "$FORCED_PHOT_RESULT_STATUS" = "saturated" ];then
      # The source is present at this position but too bright to be measured
      # (saturated) on the reference image. This is almost always a VaST
      # star-matching failure -- the bright source was on the reference all
      # along and got mis-flagged as a new object -- so reject after the loop.
      FORCED_PHOT_HAD_SATURATED=1
     fi
     if [ "$FORCED_PHOT_RESULT_STATUS" = "bad_region" ];then
      # The position falls inside a bad CCD region (bad_region.lst) on this
      # reference image, so no useful reference measurement is possible here.
      # If this is true for every measured reference image, reject after the
      # loop (see below).
      FORCED_PHOT_BAD_REGION_COUNT=$((FORCED_PHOT_BAD_REGION_COUNT + 1))
     fi
     if [ "$FORCED_PHOT_RESULT_STATUS" = "detection" ];then
      FORCED_PHOT_USE_ERR="$FORCED_PHOT_RESULT_ERR"
      if ! awk -v e="$FORCED_PHOT_USE_ERR" 'BEGIN {exit !(e > 0.0 && e < 99.0)}' ;then
       FORCED_PHOT_USE_ERR="1.0"
      fi
      FORCED_PHOT_DET_LIST="$FORCED_PHOT_DET_LIST $FORCED_PHOT_RESULT_MAG $FORCED_PHOT_USE_ERR"
     fi
    done
    if [ "$FORCED_PHOT_HAD_EDGE" = "1" ];then
     echo "Forced photometry filter REJECTED candidate at $RA_MEAN_HMS $DEC_MEAN_HMS: at least one reference image reported edge (off-image or aperture/annulus past image boundary); cannot perform the forced-photometry cross-check" >&2
     clean_tmp_files
     exit 1
    fi
    if [ "$FORCED_PHOT_HAD_SATURATED" = "1" ];then
     echo "Forced photometry filter REJECTED candidate at $RA_MEAN_HMS $DEC_MEAN_HMS: the source is saturated (present but too bright to measure) on at least one reference image -- likely a star-matching failure rather than a new transient" >&2
     clean_tmp_files
     exit 1
    fi
    if [ "$FORCED_PHOT_MEASURED_COUNT" -ge 1 ] && [ "$FORCED_PHOT_BAD_REGION_COUNT" -eq "$FORCED_PHOT_MEASURED_COUNT" ];then
     echo "Forced photometry filter REJECTED candidate at $RA_MEAN_HMS $DEC_MEAN_HMS: the position falls in a bad CCD region (bad_region.lst) on all measured reference images -- cannot perform the forced-photometry cross-check" >&2
     clean_tmp_files
     exit 1
    fi
    if [ -n "$FORCED_PHOT_DET_LIST" ];then
     FORCED_PHOT_COMBINED=$(echo "$FORCED_PHOT_DET_LIST" | awk '
       { for (i=1; i<=NF; i+=2) { m=$i; e=$(i+1); w=1.0/(e*e); sum_mw += m*w; sum_w += w; n++; } }
       END { if (n > 0 && sum_w > 0) printf "%.4f %.4f", sum_mw/sum_w, sqrt(1.0/sum_w); else print ""; }
     ')
     if [ -n "$FORCED_PHOT_COMBINED" ];then
      FORCED_PHOT_REF_MAG=$(echo "$FORCED_PHOT_COMBINED" | awk '{print $1}')
      FORCED_PHOT_REF_ERR=$(echo "$FORCED_PHOT_COMBINED" | awk '{print $2}')
      FORCED_PHOT_REF_DISPLAY=$(awk -v m="$FORCED_PHOT_REF_MAG" -v e="$FORCED_PHOT_REF_ERR" 'BEGIN {printf "%.2f +/- %.2f", m, e}')
      FORCED_PHOT_LINE="Forced photometry reference-image weighted average:  $FORCED_PHOT_REF_DISPLAY"
      echo "$FORCED_PHOT_LINE" >&2
      FORCED_PHOT_HTML_BUFFER="${FORCED_PHOT_HTML_BUFFER}${FORCED_PHOT_LINE}"$'\n'
      FORCED_PHOT_DELTA=$(awk -v r="$FORCED_PHOT_REF_MAG" -v n="$FORCED_PHOT_NEW_MEAN_MAG" 'BEGIN {printf "%.2f", r - n}')
      FORCED_PHOT_KEEP=$(awk -v r="$FORCED_PHOT_REF_MAG" -v n="$FORCED_PHOT_NEW_MEAN_MAG" 'BEGIN {print ((r - n) > 0.9) ? 1 : 0}')
      if [ "$FORCED_PHOT_KEEP" != "1" ];then
       echo "Forced photometry filter REJECTED candidate at $RA_MEAN_HMS $DEC_MEAN_HMS: ref_mag=$FORCED_PHOT_REF_DISPLAY new_mean_mag=$FORCED_PHOT_NEW_MEAN_MAG delta=$FORCED_PHOT_DELTA (need > 0.90)" >&2
       clean_tmp_files
       exit 1
      fi
      echo "Forced photometry filter KEPT candidate at $RA_MEAN_HMS $DEC_MEAN_HMS: ref_mag=$FORCED_PHOT_REF_DISPLAY new_mean_mag=$FORCED_PHOT_NEW_MEAN_MAG delta=$FORCED_PHOT_DELTA (need > 0.90)" >&2
     fi
    fi
   fi
  fi
 fi
 # -------- End forced-photometry-on-reference-images filter --------
 ############
 # Known-star check: do this unless it was switched off with GAIA_DR2_CLIENT=none, and only
 # if VIZIER_SITE is set or the ESA client is forced. util/transients/transient_factory_test31.sh
 # always sets VIZIER_SITE (also when VizieR is unreachable and a local catalog answers);
 # util/transients/search_for_transients_single_field.sh unsets it to skip this check.
 if [ "$GAIA_DR2_CLIENT" != "none" ] && { [ -n "$VIZIER_SITE" ] || [ "$GAIA_DR2_CLIENT" = "esa_tap" ]; };then
  # if this is a new source
  NUBER_OF_LIGHTCURVE_POINTS=$(wc -l < "$LIGHTCURVEFILE")
  # Assume that two-reference-images detections are good match, check only new sources and one-reference-images detections to speed things up
  # If it's a flare with only one reference-image detection - check Gaia anyway as the first detection migth be a mismatch
  if [ "$NUBER_OF_LIGHTCURVE_POINTS" -eq 2 ] || [ "$NUBER_OF_LIGHTCURVE_POINTS" -eq 3 ] ;then
   # New last-ditch effort, search Gaia DR2 for a known star of approximately the same brightenss
   if [ -z "$GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK" ];then
    GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK="Gmag"
   fi
   ### ===> MAGNITUDE LIMITS HARDCODED HERE <===
   MAG_BRIGHT_SEARCH_LIMIT=0.0
   # V1858 Sgr from NMW_Sgr9_crash_test is the borderline case
   MAG_FAINT_SEARCH_LIMIT=$(echo "$MAG_MEAN" | awk '{printf "%.2f", $1+0.98}')
   RA_MEAN_HMS_DEC_MEAN_HMS_ONSESTRING="$RA_MEAN_HMS $DEC_MEAN_HMS"
   # Special treatment for blends and individual Gaia DR2 source matches
   # 2pix blend rejection works well. Let's try 2.5 pix
   BLEND_SEARCH_RADIUS_ARCSEC=$(echo "$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC" | awk '{printf "%.2f", $1*2.5}')
   # Query Gaia DR2 using either VizieR or ESA TAP based on GAIA_DR2_CLIENT
   # let's be paranoid about GAIADR2_OUTPUT containing only source records and no garbage
   NETWORK_TIMING_START=$(date +%s)
   # The reply is kept as it is before the source lines are picked out of it: in a pipeline
   # the return code of query_gaia_dr2 would be lost, and it is the only thing that tells
   # "no Gaia DR2 source gave a query result" from "the result lists no star here"
   # (and an outage from a query that failed on our side)
   GAIADR2_REPLY=$(query_gaia_dr2 "$RA_MEAN_HMS_DEC_MEAN_HMS_ONSESTRING" "$BLEND_SEARCH_RADIUS_ARCSEC" "$MAG_BRIGHT_SEARCH_LIMIT" "$MAG_FAINT_SEARCH_LIMIT" "$GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK" 3)
   GAIADR2_QUERY_EXIT_CODE=$?
   GAIADR2_OUTPUT=$(echo "$GAIADR2_REPLY" | grep -B10 '#END#' | grep -vE "#|---|sec|Gma|RA_ICRS" | grep -E "NOT_AVAILABLE|CONSTANT|VARIABLE" | awk 'NF > 5' | awk '{if (NF >= 3 && length($1) > 0 && ($1 + 0) == $1 && $1 >= 0 && length($3) > 0 && ($3 + 0) == $3 && $3 > 0 && $3 < 360) print}')
   NETWORK_TIMING_END=$(date +%s)
   if [ -n "$NETWORK_TIMING_LOG" ]; then
    echo "GAIA_DR2_QUERY $LIGHTCURVEFILE $((NETWORK_TIMING_END - NETWORK_TIMING_START))s" >> "$NETWORK_TIMING_LOG"
   fi
   # Record whether the known-star check of this candidate got a query result. A candidate
   # whose query nobody answered is kept as if no star were there, so a Gaia DR2 outage
   # inflates the candidate list without a trace in the report. "no_answer" is an outage
   # (return code 2 of query_gaia_dr2), "client_problem" any other failure: the two are kept
   # apart so that a query broken on our side cannot pass for an outage. The candidates are
   # checked in parallel, hence one status file per candidate (like
   # exclusion_list_gaiadr2.txt__*); util/transients/make_report_in_HTML.sh counts them,
   # prints one summary line to the processing log and removes them.
   if [ "$GAIADR2_QUERY_EXIT_CODE" -eq 0 ];then
    echo "answered" > gaia_dr2_query_status.txt__"$LIGHTCURVEFILE"
   elif [ "$GAIADR2_QUERY_EXIT_CODE" -eq 2 ];then
    echo "no_answer" > gaia_dr2_query_status.txt__"$LIGHTCURVEFILE"
   else
    echo "client_problem" > gaia_dr2_query_status.txt__"$LIGHTCURVEFILE"
   fi
   if [ -n "$GAIADR2_OUTPUT" ];then
    # | awk 'NF > 0' is needed to exclude empty lines as echo "$GAIADR2_OUTPUT" will produce an empty line even when $GAIADR2_OUTPUT contains nothing
    # let's do echo -n as the second line of defense against the empty lines
    N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS=$(echo -n "$GAIADR2_OUTPUT" | awk 'NF > 0' | wc -l | awk '{print $1}')
    # Ensure N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS is a valid integer, default to 0 if not
    # Note: BSD wc (macOS) pads output with leading spaces, so we use awk above to strip them
    if ! [[ "$N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS" =~ ^[0-9]+$ ]]; then
     N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS=0
    fi
    if [ "$N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS" -eq 1 ];then
     # If there is only one star - check how far is it from the candidate position
     # Try to be robust against $GAIADR2_OUTPUT containing garbage - set DISTANCE_ARCSEC to 999.99 if unsure
     DISTANCE_ARCSEC=$(echo "$GAIADR2_OUTPUT" | head -n1 | awk '{print (NF > 0 && length($1) > 0 && ($1 + 0) == $1 && $1 >= 0) ? $1 : "999.99"}')
     if awk -v max="$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC" -v dist="$DISTANCE_ARCSEC" 'BEGIN {if (dist < max) exit 0; exit 1}' ;then
      echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in Gaia DR2 single (GAIA_DR2_CLIENT=#$GAIA_DR2_CLIENT#, MAG_MEAN=$MAG_MEAN, MAG_FAINT_SEARCH_LIMIT=$MAG_FAINT_SEARCH_LIMIT)GAIADR2_OUTPUT=#$GAIADR2_OUTPUT#N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS=#$N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS#DISTANCE_ARCSEC=#$DISTANCE_ARCSEC#MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC=#$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC#"
      echo "$RA_MEAN_HMS $DEC_MEAN_HMS" >> exclusion_list_gaiadr2.txt__"$LIGHTCURVEFILE"
      clean_tmp_files
      exit 1
     fi
    elif [ "$N_GAIA_STARS_WITIN_BLEND_SEARCH_RADIUS" -ge 2 ];then
     echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in Gaia DR2 blend (GAIA_DR2_CLIENT=#$GAIA_DR2_CLIENT#, MAG_MEAN=$MAG_MEAN, MAG_FAINT_SEARCH_LIMIT=$MAG_FAINT_SEARCH_LIMIT)"
     echo "$RA_MEAN_HMS $DEC_MEAN_HMS" >> exclusion_list_gaiadr2.txt__"$LIGHTCURVEFILE"
     clean_tmp_files
     exit 1
    fi # if Gaia DR2 match found (single star or blend)
   fi # non-empty $GAIADR2_OUTPUT
   #
   # NOTE: the APASS known-star check below is disabled by default since 2026-11-04.
   # It caught bright stars missing from Gaia DR2 with a per-candidate VizieR query of
   # APASS (II/336), but APASS is available only from CDS VizieR - there is no local
   # copy and no other server - and CDS stopped answering in 2026-10/11, so the check
   # cost two failed 25 s queries per candidate and found nothing. Stars brighter than
   # V = 9.1, where Gaia DR2 is least complete, are excluded earlier by the BSC and
   # Tycho-2 exclusion lists. To use the check again once CDS VizieR answers, export
   # APASS_KNOWN_STAR_CHECK=yes before running util/transients/transient_factory_test31.sh
   # (in unmw's local_config.sh, for example). It is skipped anyway when the factory
   # found VizieR unreachable. Without it, util/transients/make_report_in_HTML.sh finds
   # exclusion_list_apass.txt empty.
   if [ "$APASS_KNOWN_STAR_CHECK" = "yes" ] && [ -n "$VIZIER_SITE" ] && [ "$VIZIER_UNREACHABLE" != "yes" ];then
    # The trouble is... Gaia catalog is missing many obvious bright stars
    # So if the Gaia search didn't work well - let's try APASS (chosen because it has good magnitudes and is deep enough for NMW)
    # The awk 'NF > 0' command is equivalent to sed '/^[[:space:]]*$/d', but is generally faster and more efficient. It checks if the number of fields (NF) is greater than 0, which means the line is not empty.
    #NUMBER_OF_NONEMPTY_LINES=$($TIMEOUTCOMMAND_GAIA_VIZIER lib/vizquery -site="$VIZIER_SITE" -mime=text -source=II/336  -out.max=1 -out.add=_r -out.form=mini  -sort=Vmag Vmag=$MAG_BRIGHT_SEARCH_LIMIT..$MAG_FAINT_SEARCH_LIMIT  -c="$RA_MEAN_HMS $DEC_MEAN_HMS" -c.rs=$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC  -out=RAJ2000,DEJ2000,Vmag 2>/dev/null | grep -B10 '#END#' | grep -vE "#|---|sec|Vma|RAJ" | awk 'NF > 3' | wc -l)
    NETWORK_TIMING_START=$(date +%s)
    NUMBER_OF_NONEMPTY_LINES=$($TIMEOUTCOMMAND_GAIA_VIZIER lib/vizquery -site="$VIZIER_SITE" -mime=text -source=II/336  -out.max=1 -out.add=_r -out.form=mini  -sort=Vmag Vmag=$MAG_BRIGHT_SEARCH_LIMIT..$MAG_FAINT_SEARCH_LIMIT  -c="$RA_MEAN_HMS $DEC_MEAN_HMS" -c.rs=$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC  -out=RAJ2000,DEJ2000,Vmag 2>/dev/null | grep -B10 '#END#' | grep -vE "#|---|sec|Vma|RAJ" | awk 'NF > 3' | awk '{if (NF >= 2 && length($1) > 0 && ($1 + 0) == $1 && $1 >= 0 && length($2) > 0 && ($2 + 0) == $2 && $2 >= 0 && $2 < 360) print}' | wc -l | awk '{print $1}')
    NETWORK_TIMING_END=$(date +%s)
    if [ -n "$NETWORK_TIMING_LOG" ]; then
     echo "APASS_QUERY $LIGHTCURVEFILE $((NETWORK_TIMING_END - NETWORK_TIMING_START))s" >> "$NETWORK_TIMING_LOG"
    fi
    # Ensure NUMBER_OF_NONEMPTY_LINES is a valid integer, default to 0 if not
    # Note: BSD wc (macOS) pads output with leading spaces, so we use awk above to strip them
    if ! [[ "$NUMBER_OF_NONEMPTY_LINES" =~ ^[0-9]+$ ]]; then
     NUMBER_OF_NONEMPTY_LINES=0
    fi
    if [ "$NUMBER_OF_NONEMPTY_LINES" -gt 0 ];then
     echo "**** FOUND  $RA_MEAN_HMS $DEC_MEAN_HMS in APASS   (TIMEOUTCOMMAND_GAIA_VIZIER=#$TIMEOUTCOMMAND_GAIA_VIZIER#, MAG_MEAN=$MAG_MEAN, MAG_FAINT_SEARCH_LIMIT=$MAG_FAINT_SEARCH_LIMIT)"
     #echo "$RA_MEAN_HMS $DEC_MEAN_HMS" >> exclusion_list_apass.txt
     echo "$RA_MEAN_HMS $DEC_MEAN_HMS" >> exclusion_list_apass.txt__"$LIGHTCURVEFILE"
     clean_tmp_files
     exit 1
    fi # if APASS match found  
   fi # if APASS_KNOWN_STAR_CHECK=yes
  fi # if this is a new source
 fi # if $VIZIER_SITE is set
 ############
fi # if [ SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ];then

### Print it only if the source passes the final check in order not to confuse the test script
#     Reference image    2010 12 10.0833  2455540.5834  13.61  06:29:12.25 +26:24:19.4
echo "<pre class='folding-pre'>
Mean magnitude and position on the discovery images: 
                   $YEAR_MEAN $MONTH_MEAN $DAYFRAC_MEAN_SHORT  $JD_MEAN_SHORT  $MAG_MEAN  $RADEC_MEAN_HMS"



# Additional info
# Galactic coordinates of the transient
GALACTIC_COORDINATES=$(lib/bin/skycoor -g $RADEC_MEAN_HMS J2000)

# Constellation where the transient is located
CONSTELLATION=$(util/constellation.sh $RADEC_MEAN_HMS)

echo "$GALACTIC_COORDINATES  $CONSTELLATION  Second-epoch detections are separated by $ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_STRING\" and $PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_STRING pix   $STAR_IN_NEVEREXCLUDE_LIST_MESSAGE"

# Check if this is a known source or if it looks like a hot pixel
TEMP_FILE__SDWC_OUTPUT=$(mktemp 2>/dev/null || echo "tempilefallback_SDWC_OUTPUT_$$.tmp")
{
 # $MAG_MEAN enables the comparison of the measured transient brightness with the VSX/ASASSN-V record
 lib/catalogs/check_catalogs_offline $RA_MEAN $DEC_MEAN H $MAG_MEAN > "$TEMP_FILE__SDWC_OUTPUT"
 echo $? > "${TEMP_FILE__SDWC_OUTPUT}_exit_status.tmp"
} &
TEMP_FILE__MPCheck_OUTPUT=$(mktemp 2>/dev/null || echo "tempilefallback_MPCheck_OUTPUT_$$.tmp")
NETWORK_TIMING_MPCHECK_START=$(date +%s)
{
 util/transients/MPCheck_v2.sh $RADEC_MEAN_HMS $YEAR_MEAN $MONTH_MEAN $DAYFRAC_MEAN H $MAG_MEAN test.mpc__"$LIGHTCURVEFILE" > "$TEMP_FILE__MPCheck_OUTPUT"
 echo $? > "${TEMP_FILE__MPCheck_OUTPUT}_exit_status.tmp"
} &
# UV Ceti check: is there a Gaia DR3 star closer than 200 pc (a red dwarf, most likely) at the
# position once its proper motion is applied? It runs for every surviving candidate, known
# variables included (a VSX match alone does not tell whether the star is a nearby red dwarf).
# util/transients/check_nearby_red_dwarf.sh reads the local copy lib/catalogs/gaia_dr3_nearby
# (lib/install_local_copy_of_GaiaDR3_nearby_stars.sh) and asks the ESA Gaia archive, then VizieR,
# only without it. The tolerance is the catalog-match one (the image scale), like the known-star
# check. The result is printed after the forced-photometry lines below. UV_CETI_CHECK=no disables
# the check; the test suite runs it only with the local copy, so the tests never send a query per
# candidate to the online services.
TEMP_FILE__UVCETI_OUTPUT=$(mktemp 2>/dev/null || echo "tempilefallback_UVCETI_OUTPUT_$$.tmp")
RUN_UVCETI_CHECK="yes"
# Compact reporting skips this annotation. The Gaia DR2 veto, offline
# variable-star lookup, and astcheck classification use their usual paths.
if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" = "yes" ] ||
   [ "$UV_CETI_CHECK" = "no" ] || [ ! -x util/transients/check_nearby_red_dwarf.sh ];then
 RUN_UVCETI_CHECK="no"
fi
if [ -n "$THIS_IS_VAST_TEST" ] && [ ! -s lib/catalogs/gaia_dr3_nearby/catalog_info.txt ];then
 RUN_UVCETI_CHECK="no"
fi
if [ "$RUN_UVCETI_CHECK" = "yes" ];then
 {
  NETWORK_TIMING_UVCETI_START=$(date +%s)
  util/transients/check_nearby_red_dwarf.sh "$RA_MEAN" "$DEC_MEAN" "$JD_MEAN" "$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC" > "$TEMP_FILE__UVCETI_OUTPUT" 2>/dev/null
  if [ -n "$NETWORK_TIMING_LOG" ]; then
   echo "UVCETI_CHECK $LIGHTCURVEFILE $(( $(date +%s) - NETWORK_TIMING_UVCETI_START ))s" >> "$NETWORK_TIMING_LOG"
  fi
 } &
fi
wait
NETWORK_TIMING_MPCHECK_END=$(date +%s)
if [ -n "$NETWORK_TIMING_LOG" ]; then
 echo "MPCHECK_QUERY $LIGHTCURVEFILE $((NETWORK_TIMING_MPCHECK_END - NETWORK_TIMING_MPCHECK_START))s" >> "$NETWORK_TIMING_LOG"
fi
VARIABLE_STAR_ID=$(cat "${TEMP_FILE__SDWC_OUTPUT}_exit_status.tmp")
ASTEROID_ID=$(cat "${TEMP_FILE__MPCheck_OUTPUT}_exit_status.tmp")
# Cross-check the variable-star and asteroid identifications before printing:
# an ATTENTION line raised because the measured brightness is inconsistent
# with one record is silenced (replaced with a calm NOTE line) when the OTHER
# identification accounts for the object. Both ATTENTION lines survive only
# when both the variable-star record and the asteroid prediction are too
# faint for the measured magnitude - the genuinely suspicious case.
# An identification accounts for the object simply when its own ATTENTION
# line did not fire: for the asteroid this means the predicted brightness is
# consistent with the measured one (or this is a planet/comet match that
# carries no magnitude), for the variable star that the record maximum is not
# much fainter than the measured magnitude (or the record has no maximum).
# The NOTE wording must avoid the marker substrings relied upon by the
# downstream parsers (unmw filter_report.py, transient_factory_test31.sh,
# the artificial star test): 'The object was', 'found in', 'not found' and
# 'mag brighter than the'. The replacement never makes the block longer (one
# NOTE line replaces one or more ATTENTION lines), so the grep -A10 context
# window in transient_factory_test31.sh still covers the block.
# IMPORTANT: in the HTML output mode used here the found-line phrase is
# broken up by font tags ('The object was <font ...>found</font> in ...'),
# so the tags must be stripped before testing for 'The object was found in'
# (a plain grep of the raw file NEVER matches in HTML mode - that bug kept
# this whole cross-check inactive in production). The ATTENTION marker
# 'mag brighter than the' is not tag-split, so it is safe to grep raw.
if grep -q -e 'mag brighter than the VSX record' -e 'mag brighter than the ASASSN-V record' "$TEMP_FILE__SDWC_OUTPUT" ;then
 if sed 's:<[^>]*>::g' "$TEMP_FILE__MPCheck_OUTPUT" | grep -q 'The object was found in' && ! grep -q 'mag brighter than the predicted asteroid brightness' "$TEMP_FILE__MPCheck_OUTPUT" ;then
  awk -v note="NOTE: the measured brightness disagrees with the variable-star record above, but is consistent with the asteroid identification below - so this is likely the asteroid rather than an outburst of the variable." \
      'index($0, "mag brighter than the VSX record") > 0 || index($0, "mag brighter than the ASASSN-V record") > 0 { if ( note_printed != 1 ) { print note ; note_printed=1 } ; next } { print }' \
      "$TEMP_FILE__SDWC_OUTPUT" > "${TEMP_FILE__SDWC_OUTPUT}_noattention.tmp" && mv "${TEMP_FILE__SDWC_OUTPUT}_noattention.tmp" "$TEMP_FILE__SDWC_OUTPUT"
 fi
fi
if grep -q 'mag brighter than the predicted asteroid brightness' "$TEMP_FILE__MPCheck_OUTPUT" ;then
 if sed 's:<[^>]*>::g' "$TEMP_FILE__SDWC_OUTPUT" | grep -q 'The object was found in' && ! grep -q 'mag brighter than the' "$TEMP_FILE__SDWC_OUTPUT" ;then
  awk -v note="NOTE: the measured brightness disagrees with the predicted asteroid brightness, but the matched variable star above likely accounts for this object." \
      'index($0, "mag brighter than the predicted asteroid brightness") > 0 { if ( note_printed != 1 ) { print note ; note_printed=1 } ; next } { print }' \
      "$TEMP_FILE__MPCheck_OUTPUT" > "${TEMP_FILE__MPCheck_OUTPUT}_noattention.tmp" && mv "${TEMP_FILE__MPCheck_OUTPUT}_noattention.tmp" "$TEMP_FILE__MPCheck_OUTPUT"
 fi
fi
cat "$TEMP_FILE__SDWC_OUTPUT"
cat "$TEMP_FILE__MPCheck_OUTPUT"
rm -f "$TEMP_FILE__SDWC_OUTPUT" "$TEMP_FILE__MPCheck_OUTPUT" "${TEMP_FILE__SDWC_OUTPUT}_exit_status.tmp" "${TEMP_FILE__MPCheck_OUTPUT}_exit_status.tmp"
if [ -z "$VARIABLE_STAR_ID" ] || [ -z "$ASTEROID_ID" ] ;then
 echo "ERROR in $0  VARIABLE_STAR_ID or ASTEROID_ID are not set"
 clean_tmp_files
 exit 1
fi
# Validate that VARIABLE_STAR_ID and ASTEROID_ID are integers
if ! [[ "$VARIABLE_STAR_ID" =~ ^[0-9]+$ ]] || ! [[ "$ASTEROID_ID" =~ ^[0-9]+$ ]]; then
 echo "ERROR in $0  VARIABLE_STAR_ID (#$VARIABLE_STAR_ID#) or ASTEROID_ID (#$ASTEROID_ID#) are not valid integers"
 clean_tmp_files
 exit 1
fi
# If the candidate transient is not a known variable star or asteroid and doesn't seem to be a hot pixel - try online search
if [ "$VARIABLE_STAR_ID" -ne 0 ] && [ "$ASTEROID_ID" -ne 0 ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ] ;then
 # Proceed if: (pixel shift exists) OR (pixel shift requirement is disabled)
 if ( [[ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" != "0.0" ]] &&
      [[ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" != "0.1" ]] &&
      [[ "$PIX_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS" != "0.2" ]] ) ||
    ( [[ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ]] &&
      [[ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" == "no" ]] ); then
  # Slow online ID
  # Instead of a guess, use the actual field of view - the reference image is supposed to be solved by now
  WCS_REFERENCE_IMAGE_NAME=wcs_$(basename "$REFERENCE_IMAGE")
  WCS_REFERENCE_IMAGE_NAME=${WCS_REFERENCE_IMAGE_NAME/wcs_wcs_/wcs_}
  WCS_REFERENCE_IMAGE_NAME=${WCS_REFERENCE_IMAGE_NAME/.fz/}
  # The online name lookup asks VizieR about ten catalogs one after another. While CDS was
  # down (Nov 2026) each query waited for its timeout, costing 4-8 min per unidentified
  # candidate for no answer. When no mirror serves its catalogs, the lookup runs without
  # VizieR (SEARCH_DATABASES_SKIP_VIZIER=yes): 2MASS, Gaia DR3 and the Gaia DR3 variability
  # information come from the ESA Gaia archive, the VizieR-only catalogs are skipped. Exit
  # code 3 means the ESA archive did not answer either.
  if online_id_vizier_is_unreachable ;then
   ONLINE_ID_RESULTS=$(SEARCH_DATABASES_SKIP_VIZIER=yes util/search_databases_with_vizquery.sh $RADEC_MEAN_HMS online_id $(util/fov_of_wcs_calibrated_image.sh $WCS_REFERENCE_IMAGE_NAME | grep 'Image size:' | awk -F"[ 'x]" '{if ($3 > $4) print $3; else print $4}') no_online_vsx 2>&1)
   if [ $? -eq 3 ];then
    # No ' online_id ' with a space on both sides here: util/transients/make_report_in_HTML.sh
    # takes the object name from such a line
    echo "online_id skipped: neither VizieR nor the ESA Gaia archive answers"
   else
    echo "$ONLINE_ID_RESULTS" | grep '|' | tail -n1
   fi
  else
   #util/search_databases_with_vizquery.sh $RADEC_MEAN_HMS online_id $(util/fov_of_wcs_calibrated_image.sh $WCS_REFERENCE_IMAGE_NAME | grep 'Image size:' | awk -F"[ 'x]" '{if ($3 > $4) print $3; else print $4}') 2>&1 | grep '|' | tail -n1
   # Disable online VSX search
   util/search_databases_with_vizquery.sh $RADEC_MEAN_HMS online_id $(util/fov_of_wcs_calibrated_image.sh $WCS_REFERENCE_IMAGE_NAME | grep 'Image size:' | awk -F"[ 'x]" '{if ($3 > $4) print $3; else print $4}') no_online_vsx 2>&1 | grep '|' | tail -n1
  fi
  #
 fi
fi

# Emit the buffered forced-photometry diagnostic lines (per-ref measurements +
# weighted-average) inside this candidate's <pre> block right after the online
# identification line.  Only populated when the candidate survived the filter;
# rejected candidates have already exited above.
if [ -n "$FORCED_PHOT_HTML_BUFFER" ];then
 printf '%s' "$FORCED_PHOT_HTML_BUFFER"
fi

# The UV Ceti check line (started above, in parallel with the VSX and asteroid checks).
# It is appended here, after everything the report parsers look for, and begins with
# 'UV Ceti check' - the prefix unmw/filter_report.py uses to end the astcheck match block.
# A check that could not be done prints 'UV Ceti check: not performed (why)', like the
# 'online_id skipped' line above; a disabled check prints nothing.
if [ "$RUN_UVCETI_CHECK" = "yes" ] && [ -s "$TEMP_FILE__UVCETI_OUTPUT" ];then
 grep '^UV Ceti check' "$TEMP_FILE__UVCETI_OUTPUT" | head -n 1
fi
rm -f "$TEMP_FILE__UVCETI_OUTPUT"

# The compact report ends after the discovery and catalog diagnostics.
if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" = "yes" ];then
 echo "</pre>"
else

# Is the Online MPChecker search radius is not set - use the default one
if [ -z "$ONLINE_MPCHECKER_BUTTON_ASTEROID_SEARCH_RADIUS_ARCMIN" ];then
 ONLINE_MPCHECKER_BUTTON_ASTEROID_SEARCH_RADIUS_ARCMIN=20
fi

# Determine limiting magnitude for manual asteroid search
ASTEROID_SEARCH_MAG_LIMIT=16
if [ -n "$FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH" ];then
 ASTEROID_SEARCH_MAG_LIMIT=$(echo "$FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH" | awk '{printf "%.1f", 2.5+$1}')
fi

# Aladin Lite: the fallback landing page CDS has served since 2026-11-10 reads the position
# only from ra= and dec= (decimal degrees) and the field width from fov= (degrees); it ignores
# target= and silently replaces a missing or out-of-range ra or dec with that of a random
# popular object. Older copies of the page (one is at /AladinLite/old/) read only target=,
# so the link gives the position both ways.
# WISE: the current IRSA WISE app ignores the parameters of the old '#id=Hydra_wise...' links
# and opens an empty search form; its URL API (api=searchPos ... execute=true) runs the
# search (imagesize=600s is the old 10 arcmin cutout size).
echo -n "<a href=\"https://www.wis-tns.org/search?ra=$RA_MEAN&decl=$DEC_MEAN&radius=15&coords_unit=arcsec\" target=\"_blank\">Check this position in <font color=\"DarkSalmon\">TNS</font>.</a>                         <a href='http://www.astronomy.ohio-state.edu/asassn/transients.html' target='_blank'>Manually check the ASAS-SN list of transients!</a>
<a href=\"https://simbad.cds.unistra.fr/simbad/sim-coo?Coord=$RA_MEAN%20$DEC_MEAN&CooDefinedFrames=J2000&Radius=1.0&Radius.unit=arcmin\" target=\"_blank\">Search this object in <font color=\"maroon\">SIMBAD</font>.</a>
<a href=\"https://vizier.cds.unistra.fr/viz-bin/VizieR?-source=&-out.add=_r&-out.add=_RAJ%2C_DEJ&-sort=_r&-to=&-out.max=20&-meta.ucd=2&-meta.foot=1&-c=$RA_MEAN+$DEC_MEAN&-c.rs=$MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC\" target=\"_blank\">Search this object in <font color=\"FF9900\">VizieR</font> catalogs.</a>  <a href=\"https://irsa.ipac.caltech.edu/applications/wise/?api=searchPos&ra=$RA_MEAN&dec=$DEC_MEAN&imageset=allsky-4band&intersect=CENTER&imagesize=600s&dataproductlevel=3a&imageband=1,2,3,4&execute=true\" target=\"_blank\"><font color=\"green\">WISE</font> atlas</a>  <a href=\"https://aladin.cds.unistra.fr/AladinLite/?ra=$RA_MEAN&dec=$DEC_MEAN&fov=0.1&target=$RA_MEAN+$DEC_MEAN\" target='_blank'>Aladin Lite</a>"
# Dispaly SNAD ZTF link only if there is a hope to have ZTF data for this declination
TEST=$(awk -v a="$DEC_MEAN" -v b="-30" 'BEGIN {print (a > b) ? 1 : 0}')
if [ $TEST -eq 1 ];then
 echo -n "  <a href=\"https://ztf.snad.space/dr24/search/$RA_MEAN%20$DEC_MEAN/4\" target='_blank'>SNAD ZTF viewer</a>"
fi
#
echo -n "
Online MPChecker may fail to identify bright comets! Please manually check the <a href='http://aerith.net/comet/weekly/current.html' target='_blank'>Seiichi Yoshida's</a> and <a href='https://astro.vanbuitenen.nl/comets' target='_blank'>Gideon van Buitenen's</a> pages.
</pre>
<form style='display: inline;' NAME='$$FORMMPC$1' METHOD=POST TARGET='_blank' ACTION='https://minorplanetcenter.net/cgi-bin/mpcheck.cgi'>
<input type=submit value=' Online MPChecker '>
<input type='hidden' name='year' maxlength=4 size=4 value='$YEAR_MEAN'>
<input type='hidden' name='month' maxlength=2 size=2 value='$MONTH_MEAN'>
<input type='hidden' name='day' maxlength=5 size=5 value='$DAYFRAC_MEAN_SUPERSHORT'>
<input type='radio' name='which' VALUE='pos' CHECKED style='display:none;'>
<input type='hidden' name='ra' value='$RA_MEAN_SPACES' maxlength=12 size=12>
<input type='hidden' name='decl' value='$DEC_MEAN_SPACES' maxlength=12 size=12>
<input type='radio' name='which' VALUE='obs' style='display:none;'>
<textarea name='TextArea' cols=81 rows=10 style='display:none;'></textarea>
<input type='hidden' name='radius' maxlength=3 size=3 VALUE='$ONLINE_MPCHECKER_BUTTON_ASTEROID_SEARCH_RADIUS_ARCMIN'>
<input type='hidden' name='limit' maxlength=4 size=4 VALUE='$ASTEROID_SEARCH_MAG_LIMIT'>
<input type='hidden' name='oc' maxlength=3 size=3 VALUE='500'>
<input type='radio' name='sort' VALUE='d' CHECKED style='display:none;'>
<input type='radio' name='sort' VALUE='r' style='display:none;'>
<input type='radio' name='mot' VALUE='m' style='display:none;'>
<input type='radio' name='mot' VALUE='h' CHECKED style='display:none;'>
<input type='radio' name='mot' value='d' style='display:none;'>
<input type='radio' name='tmot' VALUE='t' style='display:none;'>
<input type='radio' name='tmot' VALUE='s' CHECKED style='display:none;'>
<input type='radio' name='pdes' VALUE='u' CHECKED style='display:none;'>
<input type='radio' name='pdes' VALUE='p' style='display:none;'>
<input type='radio' name='needed' VALUE='f' CHECKED style='display:none;'>
<input type='radio' name='needed' VALUE='t' style='display:none;'>
<input type='radio' name='needed' VALUE='n' style='display:none;'>
<input type='radio' name='needed' VALUE='u' style='display:none;'>
<input type='radio' name='needed' VALUE='N' style='display:none;'>
<input type='hidden' name='ps' VALUE='n'>
<input type='radio' name='type' VALUE='p' CHECKED style='display:none;'>
<input type='radio' name='type' VALUE='m' style='display:none;'>
</form>
<form style='display: inline;' NAME='$$FORMVSX$1' method='post' TARGET='_blank' action='https://vsx.aavso.org/index.php?view=results.submit1' enctype='application/x-www-form-urlencoded'>
<input type='hidden' name='ql' value='1'>
<input type='hidden' name='getCoordinates' value='0'>
<input type='hidden' name='plotType' value='Search'>
<input type='hidden' name='special' value='index.php?view=results.special&sid=2'>
<input type='hidden' name='ident' value=''>
<input type='hidden' name='constid' value='0'>
<input type='hidden' name='targetcenter' value='$RADEC_MEAN_HMS'>
<input type='hidden' name='format' value='s'>
<input type='hidden' name='fieldsize' value='60'>
<input type='hidden' name='fieldunit' value='3'>
<input type='hidden' name='geometry' value='r'>
<input type='hidden' name='filter[]' value='0'>
<input type='hidden' name='filter[]' value='1'>
<input type='hidden' name='filter[]' value='2'>
<input type='hidden' name='filter[]' value='3'>
<input type='hidden' name='order' value='9'>
<input class='formbutton' type='Submit' value='Search VSX online'>
</form>
<form style='display: inline;' NAME=\"$$FORMNMW$1\" method=\"get\" TARGET=\"_blank\" action=\"http://scan.sai.msu.ru/cgi-bin/nmw/sky_archive\" enctype=\"application/x-www-form-urlencoded\">
<input id=\"h2\" name=\"ra\" type=\"hidden\" required value=\"$RA_MEAN_HMS\">
<input id=\"h3\" name=\"dec\" type=\"hidden\" required value=\"$DEC_MEAN_HMS\"> 
<input id=\"h4\" name=\"r\" type=\"hidden\" required value=\"32\"> 
<input id=\"h5\" name=\"n\" type=\"hidden\" required value=\"0\">
<input type=\"submit\" value='NMW images'>
</form>
<input type='button' value='Download charts archive' onclick=\"if(location.protocol==='file:'){alert('Download charts archive is available only when this report is viewed via the unmw web server (http/https).');return;}var u=window.location.href.split('#')[0];if(u.endsWith('/'))u+='index.html';u+='#__FASTPLOT_TRANSIENT_NAME__';window.open(window.location.origin+'/cgi-bin/unmw/fastplot.py?candidate_url='+encodeURIComponent(u),'_blank');\">
<input type='button' value='Forced photometry' onclick=\"if(location.protocol==='file:'){alert('Forced photometry is available only when this report is viewed via the unmw web server (http/https).');return;}window.open(window.location.origin+'/cgi-bin/unmw/coord_forced_photometry.py?coords='+encodeURIComponent('$RA_MEAN_HMS $DEC_MEAN_HMS'),'_blank');\">
"

# Show the ASAS-3 button only for sources with declination below +28
TEST=$(awk -v a="$DEC_MEAN" -v b="28" 'BEGIN {print (a < b) ? 1 : 0}')
re='^[0-9]+$'
if ! [[ $TEST =~ $re ]] ; then
 echo "TEST ERROR in $DEC_MEAN<28" 
 clean_tmp_files
 exit 1
else
 if [ $TEST -eq 1 ];then
  echo -n "<form style='display: inline;' action='https://www.astrouw.edu.pl/cgi-asas/asas_cat_input' method='post' target='_blank'><input type='hidden' name='source' value='asas3'><input type='hidden' name='coo' value='$RADEC_MEAN_HMS'><input type='hidden' name='equinox' value='2000'><input type='hidden' name='nmin' value='4'><input type='hidden' name='box' value='15'><input type='submit' name='submit' value='ASAS-3 lightcurve'></form>"
 fi
fi

echo "<br>"
fi

# no local exclusions speed-up for the tests
if [ $SKIP_ALL_EXCLUSION_LISTS_FOR_THIS_TRANSIENT -eq 0 ] && [ -z "$THIS_IS_VAST_TEST" ];then
 # Write this transient to local exclusion list
 #echo "$RADEC_MEAN_HMS" >> exclusion_list_local.txt
 echo "$RADEC_MEAN_HMS" >> exclusion_list_local.txt__"$LIGHTCURVEFILE"
fi

# just in case
clean_tmp_files

exit 0
# everything is fine!
