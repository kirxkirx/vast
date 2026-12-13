#!/usr/bin/env bash

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

function remove_all_report_transient_output_files() {
 for FILE_TO_REMOVE in transient_report/index.tmp2__report_transient_output__* exclusion_list_gaiadr2.txt__* exclusion_list_apass.txt__* exclusion_list_local.txt__* gaia_dr2_query_status.txt__* test.mpc__* ;do
  if [ -f "$FILE_TO_REMOVE" ];then
   rm -f "$FILE_TO_REMOVE"
  fi
 done
}

# MAKE_PNG_PLOTS should always be "yes" for producing finder chart images
if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" = "yes" ];then
 export MAKE_PNG_PLOTS=no
elif [ -z "$MAKE_PNG_PLOTS" ];then
 MAKE_PNG_PLOTS="yes"
 export MAKE_PNG_PLOTS
fi

# Finding-chart thumbnails (reference/discovery) are sharp, few-color images that
# compress ~40% smaller as LOSSLESS WebP with no quality loss. Full-frame previews
# are photographic and do NOT benefit from lossless WebP, so they stay PNG.
# Pick a lossless WebP encoder once: cwebp, else ImageMagick (which MUST be forced
# to lossless -- its default is lossy and larger than the PNG), else keep PNG.
# THUMB_EXT is used for the thumbnail <img> tags and the conversion pass near the
# end of this script. Each machine decides independently, so a box with no WebP
# encoder simply keeps PNG.
THUMB_EXT="png"
WEBP_ENCODER="none"
if command -v cwebp >/dev/null 2>&1; then
 THUMB_EXT="webp"
 WEBP_ENCODER="cwebp"
elif command -v convert >/dev/null 2>&1 && convert -list format 2>/dev/null | grep -i webp | grep -q 'rw'; then
 THUMB_EXT="webp"
 WEBP_ENCODER="imagemagick"
fi

# Convert one finding-chart PNG to lossless WebP in place (writes <base>.webp and
# removes the PNG on success). Leaves the PNG untouched if conversion fails.
function convert_thumbnail_png_to_webp() {
 local png_file="$1"
 local webp_file="${png_file%.png}.webp"
 case "$WEBP_ENCODER" in
  cwebp)
   cwebp -quiet -lossless "$png_file" -o "$webp_file" 2>/dev/null && rm -f "$png_file" ;;
  imagemagick)
   convert "$png_file" -define webp:lossless=true "$webp_file" 2>/dev/null && rm -f "$png_file" ;;
  *)
   return 1 ;;
 esac
}

if [ -z "$MPC_CODE" ];then
 # Default MPC code is C32 for tests
 MPC_CODE=C32
fi
# Check if MPC_CODE contains '@' symbol like 500@399
if [[ "$MPC_CODE" = *@* ]];then
 # No HORIZONS codes for astcheck - just the plain MPC codes please
 MPC_CODE=500
fi
# Check if the length of MPC_CODE is not equal to 3 characters
if [ ${#MPC_CODE} -ne 3 ];then
 MPC_CODE=500
fi


# Make sure there is a directory to put the report in
if [ ! -d transient_report/ ];then
# mkdir transient_report
 if ! mkdir transient_report; then
  echo "ERROR in $0: Failed to create directory transient_report/"
  exit 1
 fi
fi

if [ ! -s candidates-transients.lst ];then
 echo "No candidates found here"
 exit 0
fi

USE_JAVASCRIPT=0
grep -q "<script type='text/javascript'>" transient_report/index.html
if [ $? -eq 0 ];then
 USE_JAVASCRIPT=1
fi

# individual files cleanup
remove_all_report_transient_output_files

MAKE_REPORT_START_UNIXSEC=$(date +%s)

# do not start the parallel run befor making sure the offline catalogs (that will be used by report_transient.sh) are up to date
# Note: This script must be run from the VaST root directory for the relative path to work correctly.
lib/update_offline_catalogs.sh all

# Parallel run - ckeck candidates and create result files
# Limit the number of threads running in parallel
# Allow configuration via environment variable
if [ -z "$REPORT_MAX_THREADS" ]; then
 max_threads=5
else
 max_threads="$REPORT_MAX_THREADS"
fi
# Check if 'wait -n' is available (bash 4.3+) for better job scheduling.
# With wait -n, we immediately fill any freed slot instead of waiting for
# the entire batch to complete, improving utilization with uneven job times.
USE_WAIT_N=0
if [ "${BASH_VERSINFO[0]}" -ge 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -ge 3 ]; }; then
 USE_WAIT_N=1
fi
thread_count=0
while read LIGHTCURVE_FILE_OUTDAT B C D E REFERENCE_IMAGE G H ;do

 if [ ! -s "$LIGHTCURVE_FILE_OUTDAT" ];then
  echo "WARNING: $LIGHTCURVE_FILE_OUTDAT lightcurve file does not exist!!!"
  continue
 fi

 {
  util/transients/report_transient.sh "$LIGHTCURVE_FILE_OUTDAT"  > transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT"
  if [ $? -eq 0 ];then
   touch transient_report/index.tmp2__report_transient_output__GOOD__"$LIGHTCURVE_FILE_OUTDAT"
  fi
 } &

 thread_count=$((thread_count+1))
 if [ "$thread_count" -ge "$max_threads" ]; then
  if [ $USE_WAIT_N -eq 1 ]; then
   # Wait for any single job to finish, then continue launching
   wait -n 2>/dev/null # bash32-ok: USE_WAIT_N=1 only with bash 4.3+ (see the BASH_VERSINFO check above)
   thread_count=$((thread_count-1))
  else
   # Fallback: wait for all jobs in this batch to finish
   wait
   thread_count=0
  fi
 fi

done < candidates-transients.lst

# Wait for all report_transient.sh processes to finish
wait

# combine all exclusion list entries from individual files created by report_transient.sh
for LISTFILE_COMBINED in exclusion_list_gaiadr2.txt exclusion_list_apass.txt exclusion_list_local.txt ;do
 for LISTFILE_INDIVIDUAL in ${LISTFILE_COMBINED}__* ;do
  if [ -f "$LISTFILE_INDIVIDUAL" ];then
   echo "Adding $LISTFILE_INDIVIDUAL to $LISTFILE_COMBINED"
   cat "$LISTFILE_INDIVIDUAL" >> "$LISTFILE_COMBINED"
   rm -f "$LISTFILE_INDIVIDUAL"
  fi
 done
done

# Known-star check accounting. report_transient.sh leaves one status file for each candidate
# it asked Gaia DR2 about: "answered"; "no_answer" when no Gaia DR2 source (local copy, ESA,
# VizieR, GAVO) gave a query result because of an outage; "client_problem" when the query
# failed for another reason (see the return codes of query_gaia_dr2 in report_transient.sh).
# A candidate without a result is kept as if no star were there, so an outage of the Gaia
# DR2 services inflates the candidate list (Sgr-04 test field: about 130 candidates with
# every query answered, 250 with none). The one line printed here goes to the processing
# log; test_vast.sh reads the no_answer_kept number from it.
# The line is not a WARNING on purpose: during a long outage it would be the last WARNING
# of every field, the only one unmw combine_reports.sh shows.
GAIA_DR2_CANDIDATES_QUERIED=0
GAIA_DR2_CANDIDATES_NO_ANSWER=0
GAIA_DR2_CANDIDATES_NO_ANSWER_KEPT=0
GAIA_DR2_CANDIDATES_CLIENT_PROBLEM=0
for GAIA_DR2_STATUS_FILE in gaia_dr2_query_status.txt__* ;do
 if [ -f "$GAIA_DR2_STATUS_FILE" ];then
  GAIA_DR2_CANDIDATES_QUERIED=$((GAIA_DR2_CANDIDATES_QUERIED+1))
  GAIA_DR2_STATUS=$(head -n1 "$GAIA_DR2_STATUS_FILE")
  if [ "$GAIA_DR2_STATUS" = "no_answer" ];then
   GAIA_DR2_CANDIDATES_NO_ANSWER=$((GAIA_DR2_CANDIDATES_NO_ANSWER+1))
   # ...and report_transient.sh kept the candidate (no later check rejected it)
   if [ -f transient_report/index.tmp2__report_transient_output__GOOD__"${GAIA_DR2_STATUS_FILE#gaia_dr2_query_status.txt__}" ];then
    GAIA_DR2_CANDIDATES_NO_ANSWER_KEPT=$((GAIA_DR2_CANDIDATES_NO_ANSWER_KEPT+1))
   fi
  elif [ "$GAIA_DR2_STATUS" != "answered" ];then
   GAIA_DR2_CANDIDATES_CLIENT_PROBLEM=$((GAIA_DR2_CANDIDATES_CLIENT_PROBLEM+1))
  fi
  rm -f "$GAIA_DR2_STATUS_FILE"
 fi
done
if [ "$GAIA_DR2_CANDIDATES_QUERIED" -gt 0 ];then
 echo "Gaia DR2 known-star check: queried=$GAIA_DR2_CANDIDATES_QUERIED no_answer=$GAIA_DR2_CANDIDATES_NO_ANSWER no_answer_kept=$GAIA_DR2_CANDIDATES_NO_ANSWER_KEPT client_problem=$GAIA_DR2_CANDIDATES_CLIENT_PROBLEM (candidates queried; queries lost to an outage of the Gaia DR2 services; of those candidates, kept in the list; queries that failed for another reason)"
fi

PHASE1_END_UNIXSEC=$(date +%s)
echo "make_report_in_HTML.sh Phase 1 (network queries): $((PHASE1_END_UNIXSEC - MAKE_REPORT_START_UNIXSEC))s" >&2

# --- Pre-generate preview images in parallel ---
# This avoids serial fits2png calls in the per-candidate loop below.
# Each unique FITS file produces a uniquely-named preview PNG, so no filename conflicts.
if [ -n "$MAKE_PNG_PLOTS" ] && [ "$MAKE_PNG_PLOTS" = "yes" ]; then
 echo "Pre-generating preview images in parallel..."
 PREGEN_MAX_THREADS=4
 pregen_thread_count=0
 # Collect all unique FITS images (reference + discovery) from candidates-transients.lst and lightcurves
 # Use process substitution so the while-read loop runs in the current shell,
 # ensuring 'wait' below can catch all background jobs launched inside the loop.
 while read FITS_IMAGE_FOR_PREVIEW ;do
  BASENAME_IMG=$(basename "$FITS_IMAGE_FOR_PREVIEW")
  PREVIEW_FILE="transient_report/${BASENAME_IMG}_preview.png"
  if [ -s "$PREVIEW_FILE" ]; then
   continue
  fi
  {
   export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
   SOURCE_PNG="$(basename "${FITS_IMAGE_FOR_PREVIEW%.*}").png"
   if util/fits2png "$FITS_IMAGE_FOR_PREVIEW" &> /dev/null; then
    if [ -f "$SOURCE_PNG" ]; then
     mv "$SOURCE_PNG" "$PREVIEW_FILE" 2>/dev/null
    fi
   fi
   unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
  } &
  pregen_thread_count=$((pregen_thread_count + 1))
  if [ "$pregen_thread_count" -ge "$PREGEN_MAX_THREADS" ]; then
   wait
   pregen_thread_count=0
  fi
 done < <({
  # Reference images (column 6)
  awk '{print $6}' candidates-transients.lst
  # Discovery images from lightcurve files
  while read PREGEN_LC_FILE PREGEN_B PREGEN_C PREGEN_D PREGEN_E PREGEN_REF_IMAGE PREGEN_G PREGEN_H ;do
   if [ -s "$PREGEN_LC_FILE" ] && [ -f transient_report/index.tmp2__report_transient_output__GOOD__"$PREGEN_LC_FILE" ]; then
    while read PREGEN_JD PREGEN_MAG PREGEN_ERR PREGEN_X PREGEN_Y PREGEN_APP PREGEN_IMAGE PREGEN_REST ;do
     if [ "$PREGEN_IMAGE" != "$PREGEN_REF_IMAGE" ]; then
      echo "$PREGEN_IMAGE"
     fi
    done < "$PREGEN_LC_FILE"
   fi
  done < candidates-transients.lst
 } | sort -u)
 wait
 echo "Done pre-generating preview images."
fi

# --- Pre-generate finding charts in parallel ---
# Finding charts use make_finding_chart which outputs $(basename "${IMAGE%.*}").png
# in the current directory. Multiple candidates from the SAME FITS image would collide,
# so we use mkdir-based locking per FITS image basename to serialize access.
if [ -n "$MAKE_PNG_PLOTS" ] && [ "$MAKE_PNG_PLOTS" = "yes" ]; then
 echo "Pre-generating finding charts in parallel..."
 FINDCHART_MAX_THREADS=4
 findchart_thread_count=0
 while read FC_LC_FILE FC_B FC_C FC_D FC_E FC_REF_IMAGE FC_G FC_H ;do
  if [ ! -s "$FC_LC_FILE" ]; then
   continue
  fi
  if [ ! -f transient_report/index.tmp2__report_transient_output__GOOD__"$FC_LC_FILE" ]; then
   continue
  fi
  FC_TRANSIENT_NAME=$(basename "$FC_LC_FILE" .dat)
  FC_TRANSIENT_NAME="${FC_TRANSIENT_NAME/out/}"
  FC_TRANSIENT_NAME="${FC_TRANSIENT_NAME}_$(basename "$FC_C" .fts)"
  FC_TRANSIENT_NAME=$(basename "$FC_TRANSIENT_NAME" .fits)
  FC_TRANSIENT_NAME=$(basename "$FC_TRANSIENT_NAME" .fit)

  # Reference finding chart
  FC_OUTPUT_FILE="transient_report/${FC_TRANSIENT_NAME}_reference.png"
  if [ ! -s "$FC_OUTPUT_FILE" ]; then
   {
    FC_LOCK_DIR="/tmp/vast_findchart_$(basename "${FC_REF_IMAGE%.*}").lock"
    while ! mkdir "$FC_LOCK_DIR" 2>/dev/null; do sleep 0.1 ; done
    export PGPLOT_PNG_HEIGHT=400 ; export PGPLOT_PNG_WIDTH=400
    FC_SOURCE="$(basename "${FC_REF_IMAGE%.*}").png"
    if util/make_finding_chart "$FC_REF_IMAGE" "$FC_G" "$FC_H" &>/dev/null; then
     if [ -f "$FC_SOURCE" ]; then
      mv "$FC_SOURCE" "$FC_OUTPUT_FILE" 2>/dev/null
     fi
    fi
    unset PGPLOT_PNG_HEIGHT ; unset PGPLOT_PNG_WIDTH
    rmdir "$FC_LOCK_DIR" 2>/dev/null
   } &
   findchart_thread_count=$((findchart_thread_count + 1))
   if [ "$findchart_thread_count" -ge "$FINDCHART_MAX_THREADS" ]; then
    wait
    findchart_thread_count=0
   fi
  fi

  # Discovery finding charts
  FC_N=0
  while read FC_JD FC_MAG FC_ERR FC_X FC_Y FC_APP FC_IMAGE FC_REST ;do
   if [ "$FC_IMAGE" != "$FC_REF_IMAGE" ]; then
    FC_N=$((FC_N + 1))
    FC_DISC_OUTPUT="transient_report/${FC_TRANSIENT_NAME}_discovery${FC_N}.png"
    if [ ! -s "$FC_DISC_OUTPUT" ]; then
     {
      FC_LOCK_DIR="/tmp/vast_findchart_$(basename "${FC_IMAGE%.*}").lock"
      while ! mkdir "$FC_LOCK_DIR" 2>/dev/null; do sleep 0.1 ; done
      export PGPLOT_PNG_HEIGHT=400 ; export PGPLOT_PNG_WIDTH=400
      FC_SOURCE="$(basename "${FC_IMAGE%.*}").png"
      if util/make_finding_chart "$FC_IMAGE" "$FC_X" "$FC_Y" &>/dev/null; then
       if [ -f "$FC_SOURCE" ]; then
        mv "$FC_SOURCE" "$FC_DISC_OUTPUT" 2>/dev/null
       fi
      fi
      unset PGPLOT_PNG_HEIGHT ; unset PGPLOT_PNG_WIDTH
      rmdir "$FC_LOCK_DIR" 2>/dev/null
     } &
     findchart_thread_count=$((findchart_thread_count + 1))
     if [ "$findchart_thread_count" -ge "$FINDCHART_MAX_THREADS" ]; then
      wait
      findchart_thread_count=0
     fi
    fi
   fi
  done < "$FC_LC_FILE"
 done < candidates-transients.lst
 wait
 # Clean up any stale lock dirs
 rm -rf /tmp/vast_findchart_*.lock 2>/dev/null
 echo "Done pre-generating finding charts."
fi

PREGEN_END_UNIXSEC=$(date +%s)
echo "make_report_in_HTML.sh Pre-generation: $((PREGEN_END_UNIXSEC - PHASE1_END_UNIXSEC))s" >&2

# Searial run - read the results files and produce HTML output
while read LIGHTCURVE_FILE_OUTDAT B C D E REFERENCE_IMAGE G H ;do
 if ! rm -f transient_report/index.tmp; then
  echo "ERROR in $0: Failed to remove transient_report/index.tmp"
  exit 1
 fi
 #if ! rm -f transient_report/index.tmp2__report_transient_output; then
 # echo "ERROR in $0: Failed to remove transient_report/index.tmp2__report_transient_output"
 # exit 1
 #fi
 
 if [ ! -s "$LIGHTCURVE_FILE_OUTDAT" ];then
  echo "WARNING: $LIGHTCURVE_FILE_OUTDAT lightcurve file does not exist!!!"
  continue
 fi
 
 TRANSIENT_NAME=$(basename "$LIGHTCURVE_FILE_OUTDAT" .dat)
 TRANSIENT_NAME="${TRANSIENT_NAME/out/}"
 if [ -z "$TRANSIENT_NAME" ];then
  echo "ERROR in $0: failed to determine the transient name (1)"
  continue
 fi
 TRANSIENT_NAME="$TRANSIENT_NAME"_$(basename "$C" .fts)
 TRANSIENT_NAME=$(basename "$TRANSIENT_NAME" .fits)
 TRANSIENT_NAME=$(basename "$TRANSIENT_NAME" .fit)
 if [ -z "$TRANSIENT_NAME" ];then
  echo "ERROR in $0: failed to determine the transient name (2)"
  continue
 fi
 
 # Make nice-looking output
 echo "  "
 echo "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
 echo "Considering the candidate $TRANSIENT_NAME"
 
 # Moved the final check here
 #util/transients/report_transient.sh "$LIGHTCURVE_FILE_OUTDAT"  > transient_report/index.tmp2__report_transient_output
 #if [ $? -ne 0 ];then
 if [ ! -f transient_report/index.tmp2__report_transient_output__GOOD__"$LIGHTCURVE_FILE_OUTDAT" ];then
  echo "The candidate $TRANSIENT_NAME did not pass the final checks"
  if [ -f transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" ];then
   tail -n3 transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT"
   rm -f transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT"
  fi
  continue
 fi

 echo "Preparing report for the candidate $TRANSIENT_NAME"
 if [ $USE_JAVASCRIPT -eq 1 ];then
  echo "
<a name='$TRANSIENT_NAME'></a>
<script>printCandidateNameWithAbsLink('$TRANSIENT_NAME');</script>" >> transient_report/index.tmp
 else
  echo "<h3>$TRANSIENT_NAME</h3>" >> transient_report/index.tmp
 fi
 if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" = "yes" ];then
  # Keep the original candidate identity, discovery table, mean coordinates
  # and catalog classification. The factory uses these for its exclusion
  # lists and the simulation consumes the discovery table directly.
  if ! {
   cat transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" &&
   # The factory looks up catalog classifications within 10 lines of the
   # mean position. Keep the next candidate outside that window.
   printf '<HR>\n\n\n\n\n\n\n\n\n\n\n'
  } >> transient_report/index.tmp ||
     ! cat transient_report/index.tmp >> transient_report/index.html;then
   echo "ERROR in $0: Could not append the compact report for $TRANSIENT_NAME" >&2
   exit 1
  fi
  continue
 fi
 #####
 if [ -n "$MAKE_PNG_PLOTS" ];then
  if [ "$MAKE_PNG_PLOTS" == "yes" ];then
   # plot reference image - a zoomed-in view centered on the transient object.
   # Set PNG finding chart dimensions
   export PGPLOT_PNG_HEIGHT=400 ; export PGPLOT_PNG_WIDTH=400
   output_file="transient_report/${TRANSIENT_NAME}_reference.png"
   source_file="$(basename "${REFERENCE_IMAGE%.*}").png"
   max_attempts=1
   attempt=1
   success=false
   while [ $attempt -le $max_attempts ]; do
    # check if the file already exists somehow
    if [ -s "$output_file" ];then
     # not printing 'already exist' to stdout to avoid bloating the filtering log
     success=true
     break
    fi
    #
    if util/make_finding_chart "$REFERENCE_IMAGE" "$G" "$H" &>/dev/null; then
     #sleep 1
     if [ -f "$source_file" ]; then
      if mv "$source_file" "$output_file"; then
       echo "Successfully moved $source_file to $output_file"
       success=true
       break
      else
       echo "WARNING from $0 (attempt $attempt): Move failed. Source $source_file exists: Yes. Destination dir exists: $([ -d transient_report ] && echo 'Yes' || echo 'No')."
      fi
     else
      echo "WARNING from $0 (attempt $attempt): $source_file was not created. Retrying..."
     fi
    else
     echo "WARNING from $0 (attempt $attempt): make_finding_chart failed for $REFERENCE_IMAGE"
    fi
    attempt=$((attempt + 1))
    [ $attempt -le $max_attempts ] && echo "Retrying (attempt $attempt of $max_attempts)..." && sleep 1
   done
   if [ "$success" = false ]; then
    echo "WARNING in $0: (1) Failed to create or move $source_file to $output_file after $max_attempts attempts  util/make_finding_chart $REFERENCE_IMAGE $G $H"
   fi
   #
   unset PGPLOT_PNG_HEIGHT ; unset PGPLOT_PNG_WIDTH
  fi
 fi
 #####
 echo "<img src=\""$TRANSIENT_NAME"_reference.$THUMB_EXT\">" >> transient_report/index.tmp
 # plot reference image preview - full frame image to check for clouds, scattered light, etc
 BASENAME_REFERENCE_IMAGE=$(basename "$REFERENCE_IMAGE")
 REFERENCE_IMAGE_PREVIEW="$BASENAME_REFERENCE_IMAGE"_preview.png
 #####
 if [ -n "$MAKE_PNG_PLOTS" ];then
  if [ "$MAKE_PNG_PLOTS" == "yes" ];then
   # image size needs to match the one set in util/transients/transient_factory_test31.sh and below
   export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
   output_file="transient_report/$REFERENCE_IMAGE_PREVIEW"
   source_file="$(basename "${REFERENCE_IMAGE%.*}").png"
   max_attempts=1
   attempt=1
   success=false
   while [ $attempt -le $max_attempts ]; do
    # check if the file already exists somehow
    if [ -s "$output_file" ];then
     # not printing 'already exist' to stdout to avoid bloating the filtering log
     success=true
     break
    fi
    #
    if util/fits2png "$REFERENCE_IMAGE" &> /dev/null; then
     #sleep 1
     if [ -f "$source_file" ]; then
      if mv "$source_file" "$output_file"; then
       echo "Successfully moved $source_file to $output_file"
       success=true
       break
      else
       echo "WARNING from $0 (attempt $attempt): Move failed. Source $source_file exists: Yes. Destination dir exists: $([ -d transient_report ] && echo 'Yes' || echo 'No')."
      fi
     else
      echo "WARNING from $0 (attempt $attempt): $source_file was not created. Retrying..."
     fi
    else
     echo "WARNING from $0 (attempt $attempt): fits2png failed for $REFERENCE_IMAGE"
    fi
    attempt=$((attempt + 1))
    [ $attempt -le $max_attempts ] && echo "Retrying (attempt $attempt of $max_attempts)..." && sleep 1
   done
   if [ "$success" = false ]; then
     echo "WARNING in $0: (2) Failed to create or move $source_file to $output_file after $max_attempts attempts   util/fits2png $REFERENCE_IMAGE"
   fi
   #
   unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
  fi
 fi
 #####                       

 #DATE=$(grep $REFERENCE_IMAGE vast_image_details.log |awk '{print $2" "$3"  "$7}')
 #rm -f tmp.description


 #echo "Reference image: $DATE  $REFERENCE_IMAGE  $G $H (pix)" >> tmp.description 
 # read the lightcurve file, plot discovery images
 N=0;
 while read JD MAG ERR X Y APP IMAGE REST ;do
  #echo "--- $TRANSIENT_NAME ---: $IMAGE $REFERENCE_IMAGE $JD"
  # If this is not the reference image again
  if [ "$IMAGE" != "$REFERENCE_IMAGE" ];then
   # Plot the discovery image
   #N=`echo $N+1|bc -q`
   N=$((N+1))
   #DATE=$(grep $IMAGE vast_image_details.log |awk '{print $2" "$3"  "$7}')
   #####
   if [ -n "$MAKE_PNG_PLOTS" ];then
    if [ "$MAKE_PNG_PLOTS" == "yes" ];then
     # Set PNG finding chart dimensions
     export PGPLOT_PNG_HEIGHT=400 ; export PGPLOT_PNG_WIDTH=400
     output_file="transient_report/${TRANSIENT_NAME}_discovery${N}.png"
     source_file="$(basename "${IMAGE%.*}").png"
     max_attempts=1
     attempt=1
     success=false
     while [ $attempt -le $max_attempts ]; do
      # check if the file already exists somehow
      if [ -s "$output_file" ];then
       # not printing 'already exist' to stdout to avoid bloating the filtering log
       success=true
       break
      fi
      #
      if util/make_finding_chart "$IMAGE" "$X" "$Y" &>/dev/null; then
       # Wait for a short time to allow for I/O completion
       #sleep 1
    
       # Check if the source file exists
       if [ -f "$source_file" ]; then
        if mv "$source_file" "$output_file"; then
         echo "Successfully moved $source_file to $output_file"
         success=true
         break
        else
         echo "WARNING from $0 (attempt $attempt): Move failed. Source $source_file exists: Yes. Destination dir exists: $([ -d transient_report ] && echo 'Yes' || echo 'No')."
        fi
       else
        echo "WARNING from $0 (attempt $attempt): $source_file was not created. Retrying..."
       fi
      else
       echo "WARNING from $0 (attempt $attempt): make_finding_chart failed for $IMAGE"
      fi
      # Increment attempt counter and sleep before retry
      attempt=$((attempt + 1))
      if [ $attempt -le $max_attempts ]; then
       echo "Retrying (attempt $attempt of $max_attempts)..."
       sleep 1
      fi
     done
     if [ "$success" = false ]; then
      echo "WARNING in $0: (3) Failed to create or move $source_file to $output_file after $max_attempts attempts   util/make_finding_chart $IMAGE $X $Y"
      # do not exit on failed png preview creation
      #exit 1
     fi
     #
     unset PGPLOT_PNG_HEIGHT ; unset PGPLOT_PNG_WIDTH
    fi
   fi
   #####
   echo "<img src=\""$TRANSIENT_NAME"_discovery"$N".$THUMB_EXT\">" >> transient_report/index.tmp
   
  fi # if [ "$IMAGE" != "$REFERENCE_IMAGE" ];then
 done < "$LIGHTCURVE_FILE_OUTDAT"
 
 echo "</br>" >> transient_report/index.tmp
 #util/transients/report_transient.sh $LIGHTCURVE_FILE_OUTDAT  >> transient_report/index.tmp
 # if the final check passed well
 #if [ $? -eq 0 ];then

  # Validate TRANSIENT_NAME before substituting into onclick handler to prevent
  # JavaScript injection from malicious FITS filenames (e.g. uploaded outside
  # the web interface which validates filenames). Only allow safe characters.
  if echo "$TRANSIENT_NAME" | grep -qE '^[a-zA-Z0-9_.-]+$' && ! echo "$TRANSIENT_NAME" | grep -q '\.\.'; then
   sed "s|__FASTPLOT_TRANSIENT_NAME__|${TRANSIENT_NAME}|g" transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" >> transient_report/index.tmp
  else
   echo "WARNING: TRANSIENT_NAME '$TRANSIENT_NAME' contains unsafe characters, skipping fastplot button substitution"
   # Fall back to cat - button will have the raw placeholder and won't work,
   # but the rest of the report is unaffected
   cat transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" >> transient_report/index.tmp
  fi

  #echo "</pre>" >> transient_report/index.tmp
  
  # Only do this if we are going for javascript
  if [ $USE_JAVASCRIPT -eq 1 ];then
  
   # Get constellation name
   CONSTELLATION=$(grep 'Second-epoch detections' transient_report/index.tmp | awk '{print $4}')
   if [ -z "$CONSTELLATION" ];then
    CONSTELLATION="Con"
   fi

   # The "field processing log" link below points to './' so that on the standalone
   # per-field page it harmlessly reloads the same page. When unmw's combine_reports.sh
   # assembles the per-field blocks into the combined candidates page, it rewrites the
   # href to the field's results directory (matching on class='field-processing-log-link').
   # This lets the reader of the combined page jump straight to the originating field log.
   echo "<a href=\"javascript:toggleElement('fullframepreview_$TRANSIENT_NAME')\">Full images</a> (clouds? trees? ice on chip?) &nbsp; <a class='field-processing-log-link' href='./'>$FIELD field processing log</a>" >> transient_report/index.tmp
   if [ ! -z "$URL_OF_DATA_PROCESSING_ROOT" ];then
    DIRNAME_2ND_EPOCH_IMAGES=$(dirname "$REFERENCE_IMAGE")
    DIRNAME_2ND_EPOCH_IMAGES=$(basename "$DIRNAME_2ND_EPOCH_IMAGES")
    echo "<div id=\"fullframepreview_$TRANSIENT_NAME\" style=\"display:none\"><a href='$URL_OF_DATA_PROCESSING_ROOT/$DIRNAME_2ND_EPOCH_IMAGES/$BASENAME_REFERENCE_IMAGE'>$BASENAME_REFERENCE_IMAGE</a><br><img data-src=\"$REFERENCE_IMAGE_PREVIEW\"><br>" >> transient_report/index.tmp
   else
    echo "<div id=\"fullframepreview_$TRANSIENT_NAME\" style=\"display:none\">$BASENAME_REFERENCE_IMAGE<br><img data-src=\"$REFERENCE_IMAGE_PREVIEW\"><br>" >> transient_report/index.tmp
   fi
   while read JD MAG ERR X Y APP IMAGE REST ;do
    if [ "$IMAGE" != "$REFERENCE_IMAGE" ];then
     BASENAME_IMAGE=$(basename "$IMAGE")
     PREVIEW_IMAGE="$BASENAME_IMAGE"_preview.png
     if [ ! -f "transient_report/$PREVIEW_IMAGE" ];then
      #####
      if [ -n "$MAKE_PNG_PLOTS" ];then
       if [ "$MAKE_PNG_PLOTS" == "yes" ];then
        # image size needs to match the one set in util/transients/transient_factory_test31.sh and above
        export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
        #
        #if [ ! -f transient_report/$PREVIEW_IMAGE ]; then
        # if util/fits2png "$IMAGE" &> /dev/null; then
        #  if ! mv "$(basename ${IMAGE%.*}).png" "transient_report/$PREVIEW_IMAGE"; then
        #   echo "ERROR in $0: Failed to move $(basename ${IMAGE%.*}).png to transient_report/$PREVIEW_IMAGE"
        #  fi # if ! mv pgplot.png "transient_report/$PREVIEW_IMAGE"; then
        # else
        #  echo "ERROR in $0: fits2png failed for $IMAGE"
        # fi # else if util/fits2png "$IMAGE" &> /dev/null; then
        #fi # if [ ! -f transient_report/$PREVIEW_IMAGE ]; then
        if [ ! -f "transient_report/$PREVIEW_IMAGE" ]; then
         max_attempts=1
         attempt=1
         success=false
         while [ $attempt -le $max_attempts ]; do
          if util/fits2png "$IMAGE" &> /dev/null; then
           if mv "$(basename "${IMAGE%.*}").png" "transient_report/$PREVIEW_IMAGE"; then
            echo "Successfully moved $(basename "${IMAGE%.*}").png to transient_report/$PREVIEW_IMAGE"
            success=true
            break
           else
            echo "WARNING from $0 (attempt $attempt): Move failed. Source $(basename "${IMAGE%.*}").png exists: $([ -f "$(basename "${IMAGE%.*}").png" ] && echo 'Yes' || echo 'No'). Destination dir exists: $([ -d transient_report ] && echo 'Yes' || echo 'No')."
           fi
          else
           echo "WARNING from $0 (attempt $attempt): fits2png failed for $IMAGE"
          fi
          attempt=$((attempt + 1))
          [ $attempt -le $max_attempts ] && echo "Retrying (attempt $attempt of $max_attempts)..." && sleep 1
         done
         if [ "$success" = false ]; then
          echo "ERROR in $0: Failed to create or move $(basename "${IMAGE%.*}").png to transient_report/$PREVIEW_IMAGE after $max_attempts attempts"
         fi
        fi # if [ ! -f transient_report/$PREVIEW_IMAGE ]; then
        #
        unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
       fi
      fi
      #####
     fi # if [ ! -f "transient_report/$PREVIEW_IMAGE" ];then
     # Link to the images dir if $URL_OF_DATA_PROCESSING_ROOT is set
     if [ ! -z "$URL_OF_DATA_PROCESSING_ROOT" ];then
      DIRNAME_2ND_EPOCH_IMAGES=$(dirname "$IMAGE")
      DIRNAME_2ND_EPOCH_IMAGES=$(basename "$DIRNAME_2ND_EPOCH_IMAGES")
      echo "<br><a href='$URL_OF_DATA_PROCESSING_ROOT/$DIRNAME_2ND_EPOCH_IMAGES/$BASENAME_IMAGE'>$BASENAME_IMAGE</a><br><img data-src=\"$PREVIEW_IMAGE\"><br>" >> transient_report/index.tmp
     else
      echo "<br>$BASENAME_IMAGE<br><img data-src=\"$PREVIEW_IMAGE\"><br>" >> transient_report/index.tmp
     fi
    fi
   done < "$LIGHTCURVE_FILE_OUTDAT"
   # we are not using convert for some time now...
   # not sure if wait here is of any use now...
   #wait
   echo "</div>" >> transient_report/index.tmp

   #if [ ! -z "$URL_OF_DATA_PROCESSING_ROOT" ];then
   # echo -n " <a href='$URL_OF_DATA_PROCESSING_ROOT/$DIRNAME_2ND_EPOCH_IMAGES'>2nd epoch FITS</a> " >> transient_report/index.tmp
   #fi

   echo "</br>" >> transient_report/index.tmp 
   
   #
   echo "<a href=\"javascript:toggleElement('manualvast_$TRANSIENT_NAME')\">Platesolve and blink FITS with VaST+ds9</a> " >> transient_report/index.tmp  
   echo -n "<div id=\"manualvast_$TRANSIENT_NAME\" style=\"display:none\">
<pre class='folding-pre'>
# Set SExtractor parameters file
cp default.sex.telephoto_lens_onlybrightstars_v1 default.sex
# Plate-solve the FITS images
export TELESCOP='$TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION'
for i in $REFERENCE_IMAGE " >> transient_report/index.tmp
   while read JD MAG ERR X Y APP IMAGE REST ;do
    if [ "$IMAGE" != "$REFERENCE_IMAGE" ];then
     echo -n "$IMAGE "
    fi
   done < "$LIGHTCURVE_FILE_OUTDAT" >> transient_report/index.tmp
   echo -n ";do util/wcs_image_calibration.sh \$i ;done
# Display the solved FITS images
ds9 -frame lock wcs  " >> transient_report/index.tmp
   # We should always display the reference image, even if it's not in the lightcurve file
   grep -q "$REFERENCE_IMAGE" $LIGHTCURVE_FILE_OUTDAT
   if [ $? -ne 0 ];then
    echo -n "wcs_"`basename "$REFERENCE_IMAGE"`" " >> transient_report/index.tmp
   fi
   while read JD MAG ERR X Y APP IMAGE REST ;do
    echo -n " wcs_"`basename "$IMAGE"`" -crosshair $X $Y image   "
   done < "$LIGHTCURVE_FILE_OUTDAT" >> transient_report/index.tmp
   echo "
</pre>
</div>" >> transient_report/index.tmp
   #

   # util/transients/search_for_transients_single_field.sh is oboslete, we are now using util/transients/transient_factory_test31.sh for the search
   # HOWEVER, util/transients/fastplot.sh relies on the vast command line logged here!!
   #
   echo "<a href=\"javascript:toggleElement('vastcommandline_$TRANSIENT_NAME')\">VaST command line</a>" >> transient_report/index.tmp  
   echo -n "<div id=\"vastcommandline_$TRANSIENT_NAME\" style=\"display:none\">
<pre class='folding-pre'>
" >> transient_report/index.tmp
   cat vast_command_line.log >> transient_report/index.tmp
   echo " && util/transients/search_for_transients_single_field.sh
</pre>
</div>" >> transient_report/index.tmp
   #

   #
   grep -m 1 -q 'done by the script' transient_report/index.html
   if [ $? -eq 0 ];then
    echo "<a href=\"javascript:toggleElement('analysisscript_$TRANSIENT_NAME')\">Re-run transient search script</a>" >> transient_report/index.tmp  
    echo -n "<div id=\"analysisscript_$TRANSIENT_NAME\" style=\"display:none\">
<pre class='folding-pre'>
REFERENCE_IMAGES="`dirname $REFERENCE_IMAGE` >> transient_report/index.tmp
    echo -n "  " >> transient_report/index.tmp
    grep -m 1 'done by the script' transient_report/index.html | awk -F'<code>' '{print $2}' | awk -F'</code>' '{print $1}' >> transient_report/index.tmp
    echo "</pre>
</div>" >> transient_report/index.tmp
   fi
   #


   #
   #if [ -f test.mpc ];then
   if [ -f test.mpc__"$LIGHTCURVE_FILE_OUTDAT" ];then
    # Stub MPC report
    echo "<a href=\"javascript:toggleElement('mpcstub_$TRANSIENT_NAME')\">Stub MPC report</a> (for online MPChecker) " >> transient_report/index.tmp  
    echo -n "<div id=\"mpcstub_$TRANSIENT_NAME\" style=\"display:none\">
Don't forget to copy the leading white spaces and change the observatory code! 
The code 'C32' is 'Ka-Dar Observatory, TAU Station, Nizhny Arkhyz', the code '500' is the geocenter.
Make sure there are no trailing white spaces after the observatory code. 
The string should be exactly 80 characters long to conform to the MPC format.<br>
Mean position:
<pre class='folding-pre'>
" >> transient_report/index.tmp
    #cat test.mpc | sed 's: 500: C32:g' >> transient_report/index.tmp
    #cat test.mpc__"$LIGHTCURVE_FILE_OUTDAT" | sed 's: 500: C32:g' >> transient_report/index.tmp
    # Maybe we don't need that as test.mpc__"$LIGHTCURVE_FILE_OUTDAT" should already include a correct MPC_CODE
    sed "s: 500: $MPC_CODE:g" test.mpc__"$LIGHTCURVE_FILE_OUTDAT" >> transient_report/index.tmp
    echo "</pre>
Position measured on individual images:
<pre class='folding-pre'>" >> transient_report/index.tmp
    # We are getting DAYFRAC with fewer significant digits as we are getting it from the visual output
    grep 'Discovery image' transient_report/index.tmp | tail -n 2 | head -n1 | awk -F'>' '{print $5" "$11" "$9}' | sed 's:&nbsp;::g' | sed 's:</td::g' | sed 's:\:: :g' | awk -v mpccode="$MPC_CODE" '{printf "     TAU0008  C%s %02.0f %08.5f %02.0f %02.0f %05.2f %+03.0f %02.0f %04.1f          %4.1f R      %s\n",$1,$2,$3,$4,$5,$6,$7,$8,$9,$10,mpccode}' >> transient_report/index.tmp
    grep 'Discovery image' transient_report/index.tmp | tail -n 1 | awk -F'>' '{print $5" "$11" "$9}' | sed 's:&nbsp;::g' | sed 's:</td::g' | sed 's:\:: :g' | awk -v mpccode="$MPC_CODE" '{printf "     TAU0008  C%s %02.0f %08.5f %02.0f %02.0f %05.2f %+03.0f %02.0f %04.1f          %4.1f R      %s\n",$1,$2,$3,$4,$5,$6,$7,$8,$9,$10,mpccode}' >> transient_report/index.tmp
    echo "</pre>" >> transient_report/index.tmp
    echo "You may copy/paste the above measurements to the following online services:<br>
<a href='https://minorplanetcenter.net/cgi-bin/checkmp.cgi'>MPChecker</a> (in case the button does not work)<br>
<a href='https://minorplanetcenter.net/cgi-bin/checkneocmt.cgi'>NEOCMTChecker</a> (NEO's and comets)<br>
<a href='https://www.projectpluto.com/sat_id2.htm'>sat_id2</a> (artificial satellites; needs at least two observations to work)<br>
<a href='http://www.fitsblink.net/satellites/'>fitsblink_satellites</a> (art. sat.; you'll need to save the astrometry as a text file and upload it)
<br>
</div>" >> transient_report/index.tmp
    # Stub TOCP report
    echo "<a href=\"javascript:toggleElement('tocpstub_$TRANSIENT_NAME')\">Stub TOCP report</a> " >> transient_report/index.tmp  
    echo -n "<div id=\"tocpstub_$TRANSIENT_NAME\" style=\"display:none\">
Here is a stub line for <a href='http://www.cbat.eps.harvard.edu/tocp_report'>reporting a new transient to the TOCP</a>. 
Don't forget to set the constellation name and the number of days since the last non-detection!
<pre class='folding-pre'>
" >> transient_report/index.tmp
    #cat test.mpc | sed 's: C2: 2:g' | awk -v val="$CONSTELLATION" '{printf "TCP %d %02d %07.4f*  %02d %02d %05.2f %+03d %02d %04.1f  %4.1f U             %s       9 0\n", $2, $3, $4,  $5, $6, $7,  $8, $9, $10,  $11,  val}' >> transient_report/index.tmp
    sed 's: C2: 2:g' test.mpc__"$LIGHTCURVE_FILE_OUTDAT" | awk -v val="$CONSTELLATION" '{printf "TCP %d %02d %07.4f*  %02d %02d %05.2f %+03d %02d %04.1f  %4.1f U             %s       9 0\n", $2, $3, $4,  $5, $6, $7,  $8, $9, $10,  $11,  val}' >> transient_report/index.tmp
    echo "</pre>
<br>
</div>" >> transient_report/index.tmp
   else
    echo " ERROR: cannot find test.mpc__$LIGHTCURVE_FILE_OUTDAT <br>"
   fi
   #

   # Stub variable star reports
   echo "<a href=\"javascript:toggleElement('varstarstub_$TRANSIENT_NAME')\"><b>Stub variable star reports</b></a> " >> transient_report/index.tmp  
   echo -n "<div id=\"varstarstub_$TRANSIENT_NAME\" style=\"display:none\">
Don't forget to change the observer code for the AAVSO and VSNET format data!<br>
<pre class='folding-pre'>" >> transient_report/index.tmp
if [ -z "$AAVSO_OBSCODE" ];then
 AAVSO_OBSCODE="SKA"
fi
if [ -z "$SOFTWARE_VERSION" ];then
 if [ -s vast_summary.log ];then
  SOFTWARE_VERSION=$(grep 'Software:' vast_summary.log | awk '{print $2" "$3}')
 fi
 SOFTWARE_VERSION="$SOFTWARE_VERSION transient pipeline"
fi

# Reset VARIABLE_NAME 
VARIABLE_NAME=""
VARIABLE_NAME_NO_WHITESPACES=""

grep -q 'The object was <font color="red">found</font> in <font color="blue">VSX</font>' transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT"
if [ $? -eq 0 ];then
 VARIABLE_NAME=$(grep -A1 'The object was <font color="red">found</font> in <font color="blue">VSX</font>' transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" | tail -n1 | awk -F'"' '{print $2}' | grep -i -v '</body></html>')
 # remove leading and trailing white spaces from string
 # VARIABLE_NAME will be somehting like:
 # #KR Sco                        </b>#
 VARIABLE_NAME_NO_WHITESPACES=$(echo "$VARIABLE_NAME" | awk -F'<' '{print $1}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
 VARIABLE_NAME="$VARIABLE_NAME_NO_WHITESPACES"
fi

if [ -z "$VARIABLE_NAME" ];then
 grep -q ' online_id ' transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT"
 if [ $? -eq 0 ];then
  VARIABLE_NAME=$(grep ' online_id ' transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" | awk -F'|' '{print $2}'  | grep -i -v '</body></html>')
  # remove leading and trailing white spaces from string
  VARIABLE_NAME_NO_WHITESPACES=$(echo "$VARIABLE_NAME" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  VARIABLE_NAME="$VARIABLE_NAME_NO_WHITESPACES" 
 fi
fi

# debug
#cp -v transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" /tmp/"$TRANSIENT_NAME"__index.tmp2__report_transient_output

if [ -z "$VARIABLE_NAME" ];then
 VARIABLE_NAME="VARIABLE_NAME"
fi

if [ -z "$AAVSO_COMMENT_STRING" ];then
 AAVSO_COMMENT_STRING="na"
fi

# make sure there is no coma in the AAVSO notes string
AAVSO_COMMENT_STRING="${AAVSO_COMMENT_STRING//,/}"

echo   " **** AAVSO file format ****

#TYPE=EXTENDED
#OBSCODE=$AAVSO_OBSCODE
#SOFTWARE=$SOFTWARE_VERSION
#DELIM=,
#DATE=JD
#NAME,DATE,MAG,MERR,FILT,TRANS,MTYPE,CNAME,CMAG,KNAME,KMAG,AMASS,GROUP,CHART,NOTES"  >> transient_report/index.tmp
grep -A1 'Mean magnitude and position on the discovery images: ' transient_report/index.tmp | tail -n1 | awk -v val="$VARIABLE_NAME" -v aavsocomment="$AAVSO_COMMENT_STRING" '{printf "%s,%s,%s,0.05,CV,NO,STD,ENSEMBLE,na,na,na,na,1,na,%s\n", val, $4, $5, aavsocomment}' >> transient_report/index.tmp

echo   "

 **** VSNET file format ****

# Here are some valid formatiing examples:
#CETFZ 20230815.9829   <13.5CV NMW
#CETFZ 20230818.9746    12.5CV NMW
#CETFZ 20230819.9732    12.6CV NMW
#TCPJ17453768-1756253 20230831.7290 12.7CV NMW"  >> transient_report/index.tmp
grep -A1 'Mean magnitude and position on the discovery images: ' transient_report/index.tmp | tail -n1 | awk -v val="$VARIABLE_NAME" '{printf "%s %d%02d%07.4f %sCV NMW\n", val, $1, $2, $3, $5}' >> transient_report/index.tmp

echo "

The AAVSO data should be submitted to https://www.aavso.org/webobs

The VSNET data, depending on how interesting the target is, should be e-mailed to
vsnet-alert@ooruri.kusastro.kyoto-u.ac.jp
vsnet-outburst-wanted@ooruri.kusastro.kyoto-u.ac.jp
vsnet-obs@ooruri.kusastro.kyoto-u.ac.jp
# Time-series data may be sent to  vsnet-campaign-report@ooruri.kusastro.kyoto-u.ac.jp

" >> transient_report/index.tmp


   echo "</pre>
<br>
</div>" >> transient_report/index.tmp



#   #
#   TARGET_MEAN_POSITION=`grep -A1 'Mean magnitude and position on the discovery images: ' transient_report/index.tmp | tail -n1 | awk '{print $6" "$7}'`
#   #
#   echo "<a href=\"javascript:toggleElement('findercharts_$TRANSIENT_NAME')\">Make finder charts with VaST</a>" >> transient_report/index.tmp  
#   echo -n "<div id=\"findercharts_$TRANSIENT_NAME\" style=\"display:none\">
#<pre class='folding-pre'>
## Set SExtractor parameters file
#cp default.sex.telephoto_lens_onlybrightstars_v1 default.sex
## Plate-solve the FITS images and produce the finder charts
#export TELESCOP='$TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION'
#for i in $REFERENCE_IMAGE " >> transient_report/index.tmp
#   while read JD MAG ERR X Y APP IMAGE REST ;do
#    if [ "$IMAGE" != "$REFERENCE_IMAGE" ];then
#     echo -n "$IMAGE "
#    fi
#   done < "$LIGHTCURVE_FILE_OUTDAT" >> transient_report/index.tmp
#   echo -n ";do util/wcs_image_calibration.sh \$i && util/make_finding_chart_script.sh wcs_\`basename \$i\` $TARGET_MEAN_POSITION ;done 
## Combine the finder charts into one image (note the '*' symbols meaning the command will work only if you have a single transient in that field)
#montage " >> transient_report/index.tmp
#ORIG_FITS_IMG="$REFERENCE_IMAGE"
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$REFERENCE_IMAGE"`
## nope, we don't have a solved image when we run this
#PIXEL_POSITION_TO_MARK="*"
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
#echo -n $FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
##
#ORIG_FITS_IMG=`tail -n1 $LIGHTCURVE_FILE_OUTDAT | awk '{print $7}'`
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$ORIG_FITS_IMG"`
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
##   echo -n " "$FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
#   echo -n " "$FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix_nofov.png" >> transient_report/index.tmp
#   echo " -tile 2x1 -geometry +0+0 finder_chart_v1.png" >> transient_report/index.tmp
#### 2nd version of the finder chart
#   echo -n "montage " >> transient_report/index.tmp
#PIXEL_POSITION_TO_MARK="*"
#ORIG_FITS_IMG="$REFERENCE_IMAGE"
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$REFERENCE_IMAGE"`
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
#echo -n $FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
##
#ORIG_FITS_IMG=`tail -n2 $LIGHTCURVE_FILE_OUTDAT | head -n1 | awk '{print $7}'`
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$ORIG_FITS_IMG"`
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
##   echo -n " "$FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
#   echo -n " "$FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix_nofov.png" >> transient_report/index.tmp
#   echo " -tile 2x1 -geometry +0+0 finder_chart_v2.png" >> transient_report/index.tmp
#### Animated GIF 
#   echo -n "# Create GIF animation
#convert -delay 50 -loop 0   " >> transient_report/index.tmp
#ORIG_FITS_IMG="$REFERENCE_IMAGE"
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$REFERENCE_IMAGE"`
## nope, we don't have a solved image when we run this
#PIXEL_POSITION_TO_MARK="*"
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
#echo -n $FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
##
#ORIG_FITS_IMG=`tail -n1 $LIGHTCURVE_FILE_OUTDAT | awk '{print $7}'`
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$ORIG_FITS_IMG"`
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
#   echo -n " "$FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
#   echo " animation_v1.gif" >> transient_report/index.tmp
#### Animated GIF v2
#   echo -n "convert -delay 50 -loop 0   " >> transient_report/index.tmp
#PIXEL_POSITION_TO_MARK="*"
#ORIG_FITS_IMG="$REFERENCE_IMAGE"
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$REFERENCE_IMAGE"`
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
#echo -n $FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
##
#ORIG_FITS_IMG=`tail -n2 $LIGHTCURVE_FILE_OUTDAT | head -n1 | awk '{print $7}'`
#BASENAME_RESAMPLE_WCS_FITS_IMG="resample_wcs_"`basename "$ORIG_FITS_IMG"`
#FITSFILE=${BASENAME_RESAMPLE_WCS_FITS_IMG//./_}
#FITSFILE=${FITSFILE//" "/_}
#   echo -n " "$FITSFILE"__"$PIXEL_POSITION_TO_MARK"pix.png" >> transient_report/index.tmp
#   echo " animation_v2.gif" >> transient_report/index.tmp
#
#   echo "
#</pre>
#</div>" >> transient_report/index.tmp
#   #

  fi # if [ $USE_JAVASCRIPT -eq 1 ];then

  echo "<HR>" >> transient_report/index.tmp
  # ??? why $1 ???
  #cat transient_report/index.tmp >> transient_report/index$1.html
  cat transient_report/index.tmp >> transient_report/index.html

 
 # remove_all_report_transient_output_files should take care of them
 #if [ -f transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT" ];then
 # rm -f transient_report/index.tmp2__report_transient_output__"$LIGHTCURVE_FILE_OUTDAT"
 #fi


done < candidates-transients.lst
if [ -f transient_report/index.tmp ];then
 rm -f transient_report/index.tmp
fi

# Convert finding-chart thumbnails (reference/discovery) to lossless WebP; the
# full-frame previews stay PNG. All thumbnails are fully generated by now, so a
# single pass here leaves the per-candidate generation/fallback logic untouched.
# The <img> tags above already reference the .$THUMB_EXT extension.
if [ "$THUMB_EXT" = "webp" ];then
 wait
 for THUMBNAIL_PNG in transient_report/*_reference.png transient_report/*_discovery*.png ;do
  [ -f "$THUMBNAIL_PNG" ] || continue
  convert_thumbnail_png_to_webp "$THUMBNAIL_PNG"
 done
fi
#if [ -f transient_report/index.tmp2__report_transient_output ];then
# rm -f transient_report/index.tmp2__report_transient_output
#fi

PHASE2_END_UNIXSEC=$(date +%s)
echo "make_report_in_HTML.sh Phase 2 (HTML assembly): $((PHASE2_END_UNIXSEC - PREGEN_END_UNIXSEC))s" >&2
echo "make_report_in_HTML.sh TOTAL: $((PHASE2_END_UNIXSEC - MAKE_REPORT_START_UNIXSEC))s" >&2

# individual files cleanup
remove_all_report_transient_output_files

