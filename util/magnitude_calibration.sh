#!/usr/bin/env bash

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

# Each band occupies a magnitude/error pair in the match catalog. A zero
# magnitude means no match. A zero error is valid (usual for UCAC5 C).
# In check mode, stop at the first usable pair, before light-curve vetting.
function select_ucac5_calibration_candidates {
 awk -v mag_col="${2:-11}" -v mode="${3:-list}" '
 BEGIN { err_col = mag_col + 1 }
 function finite_number(s) {
  return s ~ /^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$/ && s+0 < 1e100 && s+0 > -1e100
 }
 NF >= err_col && $1 ~ /^[0-9]+$/ && $1 > 0 && finite_number($8) &&
   finite_number($mag_col) && $mag_col+0 != 0 && finite_number($err_col) && $err_col+0 >= 0 {
  if (mode == "check") { found=1; exit }
  printf "out%05d.dat %f %f %f\n", $1, $8, $mag_col, $err_col
 }
 END { if (mode == "check" && !found) exit 1 }' "$1"
}

# Keep the current catalog available to astrometry and other bands during a
# refresh. Publish the replacement only after the requested band is usable.
ensure_reference_image_catalog() (
 local catalog="$1" image="$2" band="$3" column="$4"
 local output="$catalog" status
 local -a solver_options=()

 if [ -s "$catalog" ] && select_ucac5_calibration_candidates "$catalog" "$column" check; then
  return 0
 fi
 if [ "$band" != C ] && [ "${FORCED_PHOTOMETRY_CALIBRATION_METHOD:-}" = tycho2 ]; then
  echo "ERROR: No usable $band magnitudes in $catalog. FORCED_PHOTOMETRY_CALIBRATION_METHOD=tycho2 disables the photometric catalog lookup." >&2
  return 1
 fi

 if [ -s "$catalog" ]; then
  echo "No usable $band magnitudes in $catalog. Rebuilding the reference-image match catalog." >&2
  output=$(mktemp "${catalog}.XXXXXX") || return 1
  trap 'rm -f -- "$output"' EXIT
  trap 'exit 1' HUP INT TERM
  # The solver preserves the permissions of its output file.
  cp -p -- "$catalog" "$output" || return 1
  solver_options=(--output_catalog "$output")
 fi
 util/solve_plate_with_UCAC5 "${solver_options[@]}" "$image" || {
  status=$?
  echo "ERROR: util/solve_plate_with_UCAC5 failed for $image (exit $status)." >&2
  return 1
 }
 if [ ! -s "$output" ] || ! select_ucac5_calibration_candidates "$output" "$column" check; then
  echo "ERROR: The plate solver produced no usable $band magnitudes for $image." >&2
  return 1
 fi
 if [ "$output" != "$catalog" ]; then
  mv -f -- "$output" "$catalog" || return 1
 fi
)

if [ -f calib.txt ];then
 rm -f calib.txt
fi
if [ -f calib.png ];then
 rm -f calib.png
fi

if [ ! -f data.m_sigma ];then
 util/nopgplot.sh
fi

if [ -z "$1" ] ;then
 echo "Performing manual magnitude calibration."
 echo "Please specify the comparison stars and their magnitudes!
Opening the reference image..."
 if ! ./pgfv calib ;then
  echo "ERROR running './pgfv calib'"
  exit 1
 fi
else
 BAND="$1"
 case "$BAND" in
 "C")      MAG_COLUMN=11 ;;
 "B")      MAG_COLUMN=13 ;;
 "V")      MAG_COLUMN=15 ;;
 "r"|"SR") MAG_COLUMN=17 ;;
 "i"|"SI") MAG_COLUMN=19 ;;
 "R"|"Rc") MAG_COLUMN=21 ;;
 "I"|"Ic") MAG_COLUMN=23 ;;
 "g"|"SG") MAG_COLUMN=25 ;;
 *) 
  echo "ERROR: unknown band $BAND"
  exit 1
 esac
 
 echo "Performing automatic magnitude calibration in band $BAND."
 
 if [ ! -f vast_summary.log ];then
  echo "ERROR: cannot find vast_summary.log file!"
  exit 1
 fi

 grep "Ref.  image: " vast_summary.log &>/dev/null
 if [ $? -ne 0 ];then
  echo "ERROR: cannot parse vast_summary.log file!"
  exit 1
 fi 
 
 REFERENCE_IMAGE=$(grep "Ref.  image: " vast_summary.log  |awk '{print $6}')

 # Match the plate solver's filename for plain, wcs_-prefixed and fpacked images.
 REFERENCE_BASENAME=${REFERENCE_IMAGE##*/}
 REFERENCE_BASENAME=${REFERENCE_BASENAME%.fz}
 UCAC5_REFERENCE_IMAGE_MATCH_FILE="wcs_${REFERENCE_BASENAME#wcs_}.wcscat.ucac5"
 ensure_reference_image_catalog "$UCAC5_REFERENCE_IMAGE_MATCH_FILE" "$REFERENCE_IMAGE" "$BAND" "$MAG_COLUMN" || exit 1

 if [ "$BAND" = C ]; then
  N_COMP_STARS=$(select_ucac5_calibration_candidates "$UCAC5_REFERENCE_IMAGE_MATCH_FILE" "$MAG_COLUMN" | wc -l)
 else
  # Preserve the standard-band count used to enable strict variability vetting.
  N_COMP_STARS=$(select_ucac5_calibration_candidates "$UCAC5_REFERENCE_IMAGE_MATCH_FILE" "$MAG_COLUMN" | grep -v '0.000000' | wc -l)
 fi
 export N_COMP_STARS
 select_ucac5_calibration_candidates "$UCAC5_REFERENCE_IMAGE_MATCH_FILE" "$MAG_COLUMN" | while read -r OUTDATFILE _ CATALOG_MAG CATALOG_ERROR ;do
  # strict variability check only if we have many comparison stars
  # The likely-constant-star list is written by lib/index_vs_mag, which
  # transient-mode runs skip (VAST_SKIP_INDEX_VS_MAG in util/nopgplot.sh);
  # apply the strict constant-star vetting only when the list exists -
  # the vast_autocandidates.log and vast_lightcurve_statistics.log checks
  # below plus the robust zero-point fit still guard the calibration.
  if [ "$N_COMP_STARS" -gt 100 ] && [ -s vast_list_of_likely_constant_stars.log ];then
   # Check if this star is constant
   grep -q "$OUTDATFILE" vast_list_of_likely_constant_stars.log
   if [ $? -ne 0 ];then
    continue
   fi
  fi
  # Check if this star not variable
  grep -q "$OUTDATFILE" vast_autocandidates.log
  if [ $? -eq 0 ];then
   continue
  fi
  # Check if this star is good enough to be listed in vast_lightcurve_statistics.log (useful if we did not check vast_list_of_likely_constant_stars.log )
  grep -q "$OUTDATFILE" vast_lightcurve_statistics.log
  if [ $? -ne 0 ];then
   continue
  fi
  # Replace the magnitude and error measured at this image with the median mag and scatter from all images
  MEDIAN_MAG_AND_SCATTER=$(grep "$OUTDATFILE" vast_lightcurve_statistics.log | awk '{print $1" "$2}')
  MEDIAN_MAG=$(echo $MEDIAN_MAG_AND_SCATTER | awk '{print $1}')
  SCATTER=$(echo $MEDIAN_MAG_AND_SCATTER | awk '{print $2}')
  COMBINED_ERROR=$(echo "$SCATTER $CATALOG_ERROR" | awk '{print sqrt($1*$1+$2*$2)}')
  # Write output
  echo "$MEDIAN_MAG  $CATALOG_MAG  $COMBINED_ERROR"
 done | sort -n > calib.txt

fi

if [ -f calib.txt ];then
 echo "Saving a copy of calib.txt in calib.txt_backup"
 cp calib.txt calib.txt_backup
fi
if [ -f calib.txt_param ];then
 echo "Saving a copy of calib.txt_param in calib.txt_param_backup"
 cp calib.txt_param calib.txt_param_backup
fi
if [ -f calib.png ];then
 echo "Saving a copy of calib.png in calib_backup.png"
 cp calib.png calib_backup.png
fi

# Calibration-star yield check, mirroring the one in
# util/transients/calibrate_current_field_with_tycho2.sh: with a healthy
# reference-image plate solution at least a few percent of the stars
# detected on the reference image match the photometric catalog; ~0.1%
# means the plate solution is broken and the zero point fitted from the
# chance matches is off by magnitudes. ERROR is reported (for the NMW
# summary page log grep) but the script continues so the results are
# still produced for inspection. Skipped when the detected-star catalog
# is unavailable (manual calib.txt runs) or too shallow for the fraction
# to be meaningful.
# The threshold is env-overridable: cameras with a naturally low match fraction
# (e.g. TICA TESS FFIs at 21 arcsec/pix detect tens of thousands of mostly
# blended sources of which only a few hundred match the calibration catalog)
# set a lower per-camera value in transient_factory_test31.sh.
: "${MIN_PERCENT_OF_DETECTED_STARS_MATCHED_FOR_MAG_CALIBRATION:=1.0}"
# Stricter companion threshold used when the matched fraction is normalized by
# the number of catalog stars available in the frame (see below): a healthy
# plate solution matches 4-17 percent of the AVAILABLE catalog stars, while a
# broken one still reaches ~1.5 percent there (65 chance matches of 4411
# catalog stars in the NMW-STL plate-solve-failure test), so the 1.0 default
# tuned for the detected-star denominator is far too lenient for this one.
: "${MIN_PERCENT_OF_CATALOG_STARS_MATCHED_FOR_MAG_CALIBRATION:=2.5}"
MIN_DETECTED_STARS_FOR_MATCH_FRACTION_CHECK=1000
if [ -n "$UCAC5_REFERENCE_IMAGE_MATCH_FILE" ] && [ -s "${UCAC5_REFERENCE_IMAGE_MATCH_FILE%.ucac5}" ] && [ -s calib.txt ];then
 N_CALIBRATION_STARS=$(wc -l < calib.txt)
 N_DETECTED_STARS_FOR_CALIBRATION=$(wc -l < "${UCAC5_REFERENCE_IMAGE_MATCH_FILE%.ucac5}")
 # Normalize the matched fraction by the number of catalog stars available in
 # the frame when that count is known (written by lib/catalogs/read_tycho2):
 # a deep detection catalog can never match more stars than the calibration
 # catalog holds in the field, so the detected-star denominator alone flags
 # healthy plate solutions of deep dense-field catalogs (300k detections vs
 # ~30k Tycho-2 stars puts even a perfect solution below a percent). Fall
 # back to the old detected-only denominator when the count file is absent.
 N_FRACTION_CHECK_DENOMINATOR="$N_DETECTED_STARS_FOR_CALIBRATION"
 MIN_PERCENT_FOR_FRACTION_CHECK="$MIN_PERCENT_OF_DETECTED_STARS_MATCHED_FOR_MAG_CALIBRATION"
 if [ -s calibration_catalog_stars_in_frame.count ];then
  N_CATALOG_STARS_IN_FRAME=$(head -n 1 calibration_catalog_stars_in_frame.count | awk '{print $1}')
  if [ -n "$N_CATALOG_STARS_IN_FRAME" ] && [ "$N_CATALOG_STARS_IN_FRAME" -gt 0 ] 2>/dev/null && [ "$N_CATALOG_STARS_IN_FRAME" -lt "$N_DETECTED_STARS_FOR_CALIBRATION" ];then
   N_FRACTION_CHECK_DENOMINATOR="$N_CATALOG_STARS_IN_FRAME"
   MIN_PERCENT_FOR_FRACTION_CHECK="$MIN_PERCENT_OF_CATALOG_STARS_MATCHED_FOR_MAG_CALIBRATION"
  fi
 fi
 if [ "$N_DETECTED_STARS_FOR_CALIBRATION" -ge "$MIN_DETECTED_STARS_FOR_MATCH_FRACTION_CHECK" ];then
  if awk -v n="$N_CALIBRATION_STARS" -v d="$N_FRACTION_CHECK_DENOMINATOR" -v p="$MIN_PERCENT_FOR_FRACTION_CHECK" 'BEGIN { exit !( 100.0 * n / d < p ) }' ;then
   MATCH_PERCENT_FOR_DISPLAY=$(awk -v n="$N_CALIBRATION_STARS" -v d="$N_FRACTION_CHECK_DENOMINATOR" 'BEGIN { printf "%.2f", 100.0 * n / d }')
   echo "ERROR: only $N_CALIBRATION_STARS of $N_FRACTION_CHECK_DENOMINATOR matchable stars ($N_DETECTED_STARS_FOR_CALIBRATION detected on the reference image) matched the photometric calibration catalog ($MATCH_PERCENT_FOR_DISPLAY%) - the reference image plate solution is likely broken and the magnitude calibration is unreliable"
  fi
 fi
fi

if [ "$2" == "linear" ];then
 FIT_MAG_CALIB_RESULTING_PARARMETERS=$(lib/fit_linear)
 if [ $? -ne 0 ];then
  echo "ERROR fitting the magnitude scale! :("
  exit 1
 fi
elif [ "$2" == "robust_linear" ];then
 FIT_MAG_CALIB_RESULTING_PARARMETERS=$(lib/fit_robust_linear)
 if [ $? -ne 0 ];then
  echo "ERROR fitting the magnitude scale! :("
  exit 1
 fi
elif [ "$2" == "zero_point" ];then
 FIT_MAG_CALIB_RESULTING_PARARMETERS=$(lib/fit_zeropoint)
 if [ $? -ne 0 ];then
  echo "ERROR fitting the magnitude scale! :("
  exit 1
 fi
elif [ "$2" == "photocurve" ];then
 FIT_MAG_CALIB_RESULTING_PARARMETERS=$(lib/fit_photocurve)
 if [ $? -ne 0 ];then
  echo "ERROR fitting the magnitude scale! :("
  exit 1
 fi
else
 FIT_MAG_CALIB_RESULTING_PARARMETERS=$(lib/fit_mag_calib)
 if [ $? -ne 0 ];then
  echo "ERROR fitting the magnitude scale! :("
  exit 1
 fi
fi

if [ -z "$FIT_MAG_CALIB_RESULTING_PARARMETERS" ];then
 echo "ERROR in the output parameters of the magnitude scale fit! :("
 exit 1
fi

# save input to the log file
echo "# The magnitude calibration script was started as
$0 $1 $2
# The scrip altered the lightcurves with the command
util/calibrate_magnitude_scale $FIT_MAG_CALIB_RESULTING_PARARMETERS
# Here are the 'Istrumental_mag Catalog_mag mag_err' data saved in calib.txt" > vast_magnitude_calibration.log
cat calib.txt >> vast_magnitude_calibration.log

# update lightcurve files
echo "Proceeding with the calibration..."
util/calibrate_magnitude_scale $FIT_MAG_CALIB_RESULTING_PARARMETERS
if [ $? -ne 0 ];then
 echo "ERROR running 'util/calibrate_magnitude_scale $FIT_MAG_CALIB_RESULTING_PARARMETERS'"
 exit 1
fi

# Update the "Magnitude scale:" line in vast_summary.log if a band was specified
if [ -n "$BAND" ] && [ -f vast_summary.log ];then
 # 'sed -i' works differently on MacOS
 #sed -i "s/Magnitude scale: instrumental/Magnitude scale: $BAND/" vast_summary.log
 sed "s/Magnitude scale: instrumental/Magnitude scale: $BAND/" vast_summary.log > vast_summary.log.tmp && mv vast_summary.log.tmp vast_summary.log
fi

util/nopgplot.sh -q
echo "Magnitde calibration complete. :)"
