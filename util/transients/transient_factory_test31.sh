#!/usr/bin/env bash

# shellcheck disable=SC2012,SC2002,SC2086,SC2181,SC2013,SC2015,SC2001,SC2046

# When adapting this script for a new dataset, watch for the signs
### ===> MAGNITUDE LIMITS HARDCODED HERE <===
### ===> APERTURE LIMITS HARDCODED HERE <===
### ===> ASTROMETRIC ACCURACY LIMITS HARDCODED HERE <===
### ===> POINTING ACCURACY LIMITS HARDCODED HERE <===

# Also watch for
### ===> SExtractor config file <===
### ===> IMAGE EDGE OFFSET HARDCODED HERE <===
### ===> ASSUMED MAX NUMBER OF CANDIDATES <===
### ===> FIELD NAME HARDCODED HERE <===

#
# This script is used to run transient search in the NMW survey http://scan.sai.msu.ru/nmw/
# It is intended as an example of how an automated transient-detection pipeline may be set up using VaST.
# Note, that in this example there are two reference and two second-epoch images.
# The results will be presented as an HTML page transient_report/index.html
#
#################################

#################################
# We need to check the input early - we may need to set camera settings based on the input path
if [ -z "$1" ]; then
 echo "Usage: $0 PATH_TO_DIRECTORY_WITH_IMAGE_PAIRS" | tee transient_factory_test31.txt
 exit 1
fi
INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING="$1"
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"Stas"* ]] ; then
 echo "The input path indicates the images are from Stas ST-8300M camera" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="Stas"
fi
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"STL-11000M"* ]] || [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"NMW-STL"* ]] ; then
 echo "The input indicates the images are from STL-11000M camera" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="STL-11000M"
fi
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"TICA_TESS"* ]] ; then
 echo "The input indicates the images are TICA TESS FFIs" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="TICA_TESS_FFI"
fi
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"STEREO-A-H1"* ]] ; then
 echo "The input indicates the images are from STEREO-A-H1" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="STEREO-A-H1"
fi
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"ED80__Black"* ]] ; then
 echo "The input indicates the images are from ED80 Black Mazan" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="ED80__Black"
fi
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"TTUQ1b1x1"* ]] || [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"Q1b1x1"* ]] ; then
 echo "The input indicates the images are from NMW-TexasTech" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="TTUQ1b1x1"
fi
if [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"TTUQ2b1x1"* ]] || [[ "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING" == *"Q2b1x1"* ]] ; then
 echo "The input indicates the images are from NMW-TexasTech" | tee -a transient_factory_test31.txt
 export CAMERA_SETTINGS="TTUQ2b1x1"
fi


########### Default settings based on the old NMW camera (aka ST-8300 aka Stas):
# Canon 135 mm f/2.0 telephoto lens + SBIG ST-8300M CCD, 20 sec exposures
#
# !!! You probably want to override these default parameters below to match your camera !!!

# Normally should be YES,
# if set to NO '===> POINTING ACCURACY LIMITS HARDCODED HERE <===' will be ignored.
CHECK_POINTING_ACCURACY="YES"

# Gate for the forced-photometry reference-image filter (see
# .claude/forced_photometry_reference_filter_design.md).
# When set to "yes", transient_factory_test31.sh performs an extra
# per-reference-image photometric calibration after the main lightcurve
# calibration plot has been archived, and report_transient.sh then measures
# aperture photometry at each candidate's RA/Dec on both reference images.
# Candidates whose two-new-epoch mean magnitude is less than FLARE_MAG (0.9)
# brighter than the weighted-average forced reference magnitude are rejected.
# Enabled by default: validated on ~32 test fields with zero regressions in
# real-transient preservation and a measurable reduction in false-positive
# blend/variable candidates; per-reference-image calibration uses the local
# Tycho-2 catalogue on TYCHO2_V fields so the runtime overhead stays in the
# seconds range.  To disable, set FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER=no
# in the environment or in the per-camera block below.
: "${FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER:=yes}"
export FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER
# Airmass-aware zero-point for the forced-photometry filter (see
# .claude/airmass_zeropoint_forced_photometry_design.md): per-reference-image
# linear-in-airmass zero-point term, fitted from the calibration stars and gated
# on fit quality (narrow-field images never pass the gates and keep the constant
# zero-point). Default off.
: "${FORCED_PHOTOMETRY_AIRMASS_ZEROPOINT:=no}"
export FORCED_PHOTOMETRY_AIRMASS_ZEROPOINT

# Limits on the size of stars in pixels
# (star size is implied by the size of the automatically chosen aperture that is listed for each image in vast_image_details.log)
# Images with very large or very small stars must have some problem.
# The aperture limits are applied only when there are more than two second-epoch images (in the
# preliminary VaST run that picks the best two). FILTER_BAD_IMG__MAX_FWHM_PIX, if set (in the
# per-camera block below or in the environment), rejects a field whose second-epoch images have
# a median FWHM of isolated stars larger than this, also when there are only two of them. A large
# value (e.g. 99) switches that check off.
FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX=2.0
FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX=9.6
FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX=0.55

# Set the default MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO to a high value will make sure it is computed and reported
# (not computed if MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO is not set)
MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=50

# Magnitude limits for transient search.
# If a candidate is too bright - something is very wrong with it.
# If the candidate is too faint - it's likely to be a false positive from noise.
# !!! Obviously, the faint magnitude cut-off needs to be customized for your cmera below !!!
FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH="-5"
FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="14.0"
export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH

# If there are too many candidate transients in the field - something is wrong
# and we probably don't want to clog the output with many false candidates.
# Raised from 40/100 in 2026-09 together with the more sensitive NMW-TexasTech
# detection settings (default.sex.telephoto_lens_vTTU DETECT_THRESH 2.0 and
# MIN_SNR_TRANSIENT_DETECTION 4.5) that roughly double the number of candidates
# on a crowded field. Measured on 600 production fields (2026-09-08..10): with
# the old 40/100 limits three fields would stop updating their exclusion list,
# eight would with doubled counts, three again with these values.
# All three limits below may be exported (in unmw's local_config.sh, for example) to
# override the defaults on a particular host.
if [ -z "$MAX_NUMBER_OF_CANDIDATES_PER_FIELD" ];then
 MAX_NUMBER_OF_CANDIDATES_PER_FIELD=80
fi
# Higher limit when most candidates are already identified (known variable stars etc.)
# This allows fields with many known objects to still update the exclusion list.
# Raised from 200 to 400 in 2026-11. On the night of 2026-11-03 CDS VizieR was down
# and the ESA Gaia archive failed intermittently, so the Gaia known-star check found
# nothing in many runs, and crowded Milky Way fields reported up to 222 candidates,
# almost all of them known variable stars (Vul-01 8 unidentified of 222, Cyg-08 5 of
# 217). Those two fields failed this limit, so their exclusion lists were not updated
# and the same stars would have come back every night of the outage. In the 338
# NMW-TexasTech summary pages of 2025-12..2026-11 (58969 field reports) no other field
# with at most 19 unidentified candidates had more than 200 candidates, while all 166
# fields with more than 200 candidates and more unidentified ones still fail the lower
# limit above.
if [ -z "$MAX_NUMBER_OF_CANDIDATES_PER_FIELD_IF_MOST_ARE_KNOWN" ];then
 MAX_NUMBER_OF_CANDIDATES_PER_FIELD_IF_MOST_ARE_KNOWN=400
fi
# Number of unidentified candidates up to which the higher limit above applies.
# Keep this in step with the same threshold in the unmw combine_reports.sh gate
# (both scripts read the same variable name from the environment).
if [ -z "$MAX_UNIDENTIFIED_CANDIDATES_FOR_RELAXED_LIMIT" ];then
 MAX_UNIDENTIFIED_CANDIDATES_FOR_RELAXED_LIMIT=19
fi

# The high-priority fields: crowded Galactic Center region fields where a real
# transient is most likely to hide among the many known variable stars.
# Two things are done differently for them:
#  - the candidate-number limits above are lifted, so a crowded field still
#    updates its exclusion list (see is_high_priority_field below);
#  - on the cameras that define SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA
#    (currently the two NMW-TexasTech ones) an extra, more sensitive SExtractor
#    pass is run on top of the usual ones. That pass roughly doubles the
#    processing time of a field, which is why it is not run on every field.
# Field names are matched EXACTLY against the first underscore-separated token
# of the image file name, e.g. Sgr-04-Q1b1x1. Keep this list in step with the
# one in the unmw combine_reports.sh; both scripts pick up the same
# HIGH_PRIORITY_FIELDS if it is exported from local_config.sh.
# allow HIGH_PRIORITY_FIELDS to be set externally
if [ -z "$HIGH_PRIORITY_FIELDS" ];then
 HIGH_PRIORITY_FIELDS="Sco6 Oph-08-Q1b1x1 Oph-08-Q2b1x1 Sco-04-Q1b1x1 Sco-04-Q2b1x1 Sgr-04-Q1b1x1 Sgr-04-Q2b1x1 242"
fi

# Default values
NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=800
NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=1000

# allow SEXTRACTOR_CONFIG_FILES to be set externally
if [ -z "$SEXTRACTOR_CONFIG_FILES" ];then
 # One or more Source Extractor configuration files to run the analysis with
 # Typically, the first run is optimized to detect bright targets while the second one is optimized for faint targets
 SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_v4"
 #SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_v4 default.sex.telephoto_lens_v5"
fi
# The first SExtractor config file in the list should be optimized for detecting bright stars
SEXTRACTOR_CONFIG_BRIGHTSTARPASS=$(echo "$SEXTRACTOR_CONFIG_FILES" | awk '{print $1}')

# Note that this is an additional (normally more strict) filter to the FRAME_EDGE_INDENT_PIXELS parameter defined in src/vast_limits.h
FRAME_EDGE_OFFSET_PIX=30

# Comment-out TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION if unsure
TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="NMW_camera"

EXCLUSION_LIST="../exclusion_list.txt"
SYSREM_ITERATIONS=1
UCAC5_PLATESOLVE_ITERATIONS=2
STARMATCH_RADIUS_PIX=3.5
# Disable flag image check to speed-up processing
VAST_OPTION_NOFLAGIMAGE="--noflagimage"

# Compress calibrated-platesolved images using fpack?
# Useful to reduce file size for archival storage at the cost of more disk I/O
FPACK_FULLY_CALIBRATED_IMAGE="yes"

for dir in "$HOME/nmw_calibration" \
           "/dataX/cgi-bin/unmw/uploads/nmw_calibration" \
           "/home/apache/nmw_calibration" \
           "/var/www/nmw_calibration"; do
  NMW_CALIBRATION="$dir"
  [ -d "$dir" ] && break
done

# CAMERA_SETTINGS environment vairable may be set to override the default settings with the ones needed for a different camera
# Only the TTU cameras use a service site different from MPC_CODE.
unset VAST_SPACECRAFT_SITE
if [ -n "$CAMERA_SETTINGS" ];then
 if [ "$CAMERA_SETTINGS" = "Stas" ];then
  # The old NMW camera (aka ST-8300 aka Stas):
  # Canon 135 mm f/2.0 telephoto lens + SBIG ST-8300M CCD, 20 sec exposures
  export AAVSO_COMMENT_STRING="NMW Camera-1 Canon 135mm f/2.0 telephoto lens + SBIG ST-8300M CCD"
  TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="NMW_camera"
  #BAD_REGION_FILE="../Stas_bad_region.lst"
  BAD_REGION_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/Stas_bad_region.lst"
  EXCLUSION_LIST="../exclusion_list.txt"
  MAX_NEW_IMG_MEAN_VALUE=25000
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=100
  # Passing-clouds limits, relaxed in 2026-11 from 0.18 and 0.12: uniform dimming
  # by thin clouds does not matter for bright transients. On the raw Stas images
  # the SD ratio follows the transparency change between the two images: 0.70
  # and 0.30 correspond to about 1.0 and 0.5 mag when the second image is the
  # fainter one (2.3 and 0.7 mag when it is the brighter one).
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS=0.70
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT=0.30
  FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX=0.50
  export MPC_CODE=C32
  # NMW site coordinates for the airmass computations: never trust SITELAT/SITELONG
  # in Stas/STL headers (they have been seen swapped by the acquisition software)
  export AIRMASS_ZP_SITELAT='43 38 58'
  export AIRMASS_ZP_SITELONG='41 25 34'
  # Calibration data
  if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
   #export DARK_FRAMES_DIR_OR_FILE=/dataX/cgi-bin/unmw/uploads/darks
   export DARK_FRAMES_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/darks"
  fi
  if [ -z "$FLAT_FIELD_DIR_OR_FILE" ];then
   #export FLAT_FIELD_DIR_OR_FILE=/dataX/cgi-bin/unmw/uploads/flats/mff_0013_tail1_notbad.fit
   #export FLAT_FIELD_DIR_OR_FILE=/dataX/cgi-bin/unmw/uploads/flats/mff_2024febmar_full_moon.fit
   #export FLAT_FIELD_DIR_OR_FILE=/dataX/cgi-bin/unmw/uploads/flats/mff_2024jun_full_moon.fit
   #export FLAT_FIELD_DIR_OR_FILE=/dataX/cgi-bin/unmw/uploads/flats/mff_2024jul17_flatbox.fit
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_2024jul17_flatbox.fit"
   export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_2025sep.fit"
  fi
 fi
 #
 if [ "$CAMERA_SETTINGS" = "STL-11000M" ];then
  # Canon 135 mm f/2.0 telephoto lens + SBIG STL-11000 CCD, 20 sec exposures
  echo "### Using search settings for $CAMERA_SETTINGS camera ###" | tee -a transient_factory_test31.txt
  export AAVSO_COMMENT_STRING="NMW Camera-2 Canon 135mm f/2.0 telephoto lens + SBIG STL-11000M CCD"
  export MPC_CODE=C32
  # NMW site coordinates for the airmass computations: never trust SITELAT/SITELONG
  # in Stas/STL headers (they have been seen swapped by the acquisition software)
  export AIRMASS_ZP_SITELAT='43 38 58'
  export AIRMASS_ZP_SITELONG='41 25 34'
  # The reference frames are very dark, but we want to process very bright frames
  MAX_NEW_IMG_MEAN_VALUE=25000
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=100
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS=0.18
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT=0.12
  # The input images will be calibrated
  # DARK_FRAMES_DIR_OR_FILE may point to a directory of dark frames or to a single dark frame file;
  # if it is a directory,
  # the script will try to find the most appropriate one based on temperature and time
  if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
   #export DARK_FRAMES_DIR_OR_FILE=/home/apache/darks
   export DARK_FRAMES_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/darks"
  fi
  # we don't usually have a luxury of multiple flat field frames to choose from
  # FLAT_FIELD_DIR_OR_FILE may point to one specific flat field file, or to a directory of flats;
  # if it is a directory, the best match (same dimensions/FILTER/CAMERA/CAMERAID/TELESCOP, closest in time) is picked
  if [ -z "$FLAT_FIELD_DIR_OR_FILE" ];then
   #export FLAT_FIELD_DIR_OR_FILE=/home/apache/flats/mff_2023-07-14.fit
   #export FLAT_FIELD_DIR_OR_FILE=/home/apache/flats/STL__mff_2024_febmar_full_moon.fit
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/STL__mff_2024_febmar_full_moon.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_2023-07-14.fit"
   export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/STL__mff_2025sep.fit"
  fi
  #
  TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="STL-11000M"
  export TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
# production value
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=2000
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=3000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=8000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=10000
  export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="14.5"
  FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX=12.5
  # You will likely need custom SEXTRACTOR_CONFIG_FILES because GAIN is different
  SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_vSTL"
  #SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_vSTL2"
  # REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES rejects candidates with exactly the same pixel coordinates on two new images
  # as these are likely to be hot pixels sneaking into the list of candidates if no shift has been applied between the two second-epoch images.
  #export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="yes"
  export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="no"
  #BAD_REGION_FILE="../STL_bad_region.lst"
  BAD_REGION_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/STL_bad_region.lst"
  EXCLUSION_LIST="../exclusion_list_STL.txt"
  #export OMP_NUM_THREADS=4
  SYSREM_ITERATIONS=0
  # Skip the expensive lib/index_vs_mag variability-index fitting inside
  # util/nopgplot.sh: the transient search does not use its output and this
  # camera runs with SYSREM_ITERATIONS=0 (SysRem workflows need the
  # variability-index selection, so the skip would be incompatible there).
  # Pre-set the variable to an empty string to re-enable the fitting.
  export VAST_SKIP_INDEX_VS_MAG="${VAST_SKIP_INDEX_VS_MAG-1}"
  UCAC5_PLATESOLVE_ITERATIONS=2
  #STARMATCH_RADIUS_PIX=4 # testing new values
  # The funny ghost image seems to be no more than 80pix away from frame edge
  FRAME_EDGE_OFFSET_PIX=100
 fi
 #
 if [ "$CAMERA_SETTINGS" = "TICA_TESS_FFI" ];then
  # TICA TESS FFIs downloaded from https://archive.stsci.edu/hlsp/tica#section-c34b9669-b0be-40b2-853e-a59997d1b7c5
  echo "### Using search settings for $CAMERA_SETTINGS camera ###" | tee -a transient_factory_test31.txt
  export MPC_CODE="500@-95"
  export ONLINE_MPCHECKER_BUTTON_ASTEROID_SEARCH_RADIUS_ARCMIN=60
  export ASTCHECK_ASTEROID_SEARCH_RADIUS_ARCSEC=1800
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=1000
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=1500
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=8000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=10000
  export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="15.0"
  SEXTRACTOR_CONFIG_FILES="default.sex.TICA_TESS"
  # REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES rejects candidates with exactly the same pixel coordinates on two new images
  # as these are likely to be hot pixels sneaking into the list of candidates if no shift has been applied between the two second-epoch images.
  export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="no"
  BAD_REGION_FILE="../TICA_TESS_bad_region.lst"
  EXCLUSION_LIST="../exclusion_list_TICATESS.txt"
  # We do want flag images to be created for TICA TESS images, so disable --noflagimage option
  VAST_OPTION_NOFLAGIMAGE=" "
  SYSREM_ITERATIONS=0
  # Skip the expensive lib/index_vs_mag variability-index fitting inside
  # util/nopgplot.sh: the transient search does not use its output and this
  # camera runs with SYSREM_ITERATIONS=0 (SysRem workflows need the
  # variability-index selection, so the skip would be incompatible there).
  # Pre-set the variable to an empty string to re-enable the fitting.
  export VAST_SKIP_INDEX_VS_MAG="${VAST_SKIP_INDEX_VS_MAG-1}"
  UCAC5_PLATESOLVE_ITERATIONS=1
  PHOTOMETRIC_CALIBRATION="APASS_I"
  export GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK="RPmag"
  # TESS FFIs at 21 arcsec/pix detect tens of thousands of mostly blended sources
  # of which only a few hundred (~0.6 percent) match the photometric calibration
  # catalog even with a perfectly healthy plate solution, so the default 1 percent
  # calibration-star yield threshold would raise a false plate-solution ERROR on
  # every TICA field. Lower the threshold for this camera.
  export MIN_PERCENT_OF_DETECTED_STARS_MATCHED_FOR_MAG_CALIBRATION=0.2
  # Set a limit on how much higher background on the second epoch images can be compared to the reference
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=5
 fi
 #
 if [ "$CAMERA_SETTINGS" = "ED80__Black" ];then
  export AAVSO_COMMENT_STRING="NMW ED80 Black 80mm telescope + SBIG STF-8300M CCD"
  #TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="NMW_camera"
  unset TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
  #NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=2000
  #NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=2500
  export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="18.0"
  FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX=12.0
  # You will likely need custom SEXTRACTOR_CONFIG_FILES because GAIN is different
  SEXTRACTOR_CONFIG_FILES="default.sex__80ED_STF-8300"
  BAD_REGION_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/bad_region_ED80__Black.lst"
  EXCLUSION_LIST="../exclusion_list_ED80__Black.txt"
  SYSREM_ITERATIONS=0
  MAX_NEW_IMG_MEAN_VALUE=25000
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=100
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS=0.18
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT=0.12
  export MPC_CODE=C32
  # Calibration data
  if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
   export DARK_FRAMES_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/darks"
  fi
  # no flats without a shutter
  #if [ -z "$FLAT_FIELD_DIR_OR_FILE" ];then
  # export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_2024jul17_flatbox.fit"
  #fi
 fi
 #
 #
 if [ "$CAMERA_SETTINGS" = "TTUQ1b1x1" ];then
  # 135 mm f/2.2 telephoto lens + QHY600M CMOS, 20 sec exposures
  echo "### Using search settings for $CAMERA_SETTINGS camera ###" | tee -a transient_factory_test31.txt
  export AAVSO_COMMENT_STRING="NMW-TexasTech Camera-1 135mm f/2.2 telephoto lens + QHY600M CMOS"
  export MPC_CODE=500
  # The reference frames are very dark, but we want to process very bright frames
  MAX_NEW_IMG_MEAN_VALUE=25000
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=100
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS=0.18
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT=0.12
  # The reference images for this camera may be background-subtracted stacks,
  # whose mean level is near zero. The new-to-reference mean ratio is then
  # meaningless and rejects every normal frame, so it is off by default here.
  # Export DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK=no to switch it back on.
  # The absolute MAX_NEW_IMG_MEAN_VALUE limit above and the passing-clouds
  # checks are unaffected and still guard against genuinely bright frames.
  if [ -z "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" ];then
   DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK="yes"
  fi
  # Look for new images taken with the observatory roof closed while the camera
  # kept imaging (no stars, background at the dark-frame level). Such a field is
  # reported with an "OBSERVATORY ROOF CLOSED" ERROR, and unmw sends an alert.
  # Export CHECK_FOR_CLOSED_ROOF=no to switch the check off.
  if [ -z "$CHECK_FOR_CLOSED_ROOF" ];then
   CHECK_FOR_CLOSED_ROOF="yes"
  fi
  # Frames taken with the roof closed show only the read noise (4-7 ADU for these
  # cameras, the faintest sky gives more than 25 ADU): a starless frame at the dark
  # level with more noise than this means the dark frame does not match the image.
  if [ -z "$CLOSED_ROOF_CHECK_MAX_NOISE_ADU" ];then
   CLOSED_ROOF_CHECK_MAX_NOISE_ADU=15
  fi
  # This is NOT where the camera is actually located!
  # V36 is the nearest observatory that has an MPC code almost 200 miles away.
  export MPC_CODE=V36
  export VAST_SPACECRAFT_SITE=TTU
  # The input images will be calibrated
  # DARK_FRAMES_DIR_OR_FILE may point to a directory of dark frames or to a single dark frame file;
  # if it is a directory,
  # the script will try to find the most appropriate one based on temperature and time
  if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
   #export DARK_FRAMES_DIR_OR_FILE=/home/apache/darks
   export DARK_FRAMES_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/darks"
  fi
  # we don't usually have a luxury of multiple flat field frames to choose from
  # FLAT_FIELD_DIR_OR_FILE may point to one specific flat field file, or to a directory of flats;
  # if it is a directory, the best match (same dimensions/FILTER/CAMERA/CAMERAID/TELESCOP, closest in time) is picked
  if [ -z "$FLAT_FIELD_DIR_OR_FILE" ];then
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2025-12-22.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-01-17.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-02-21.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-02-26.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-04-08.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-04-22_multinight.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-05-11.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-05-12.fit"
   export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats"
  fi
  #
  #TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="STL-11000M"
  #export TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
  unset TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
# production value
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=2000
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=3000
# test values
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=4000
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=8000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=8000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=10000
  export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="15.5"
  FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX=12.5
  # Blurred images (focus drift, dew) flood the candidate list: on 2026-11-04 the TTUQ1 images
  # went from 2.2 to 4.7-5.6 pix FWHM, and its fields got up to 74 candidates instead of 0-3.
  if [ -z "$FILTER_BAD_IMG__MAX_FWHM_PIX" ];then
   FILTER_BAD_IMG__MAX_FWHM_PIX=4.5
  fi
  # You will likely need custom SEXTRACTOR_CONFIG_FILES because GAIN is different
  SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_vSTL"
  #SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_vSTL2"
  # An extra SExtractor pass, run ONLY on the high-priority fields listed in
  # HIGH_PRIORITY_FIELDS. default.sex.telephoto_lens_vTTU is
  # default.sex.telephoto_lens_vSTL with DETECT_THRESH and ANALYSIS_THRESH
  # lowered from 3.0 to 2.0. It is run IN ADDITION to the usual faint pass,
  # never instead of it: the lower threshold finds faint transients on bright
  # twilight/bulge frames (the 2026-09-07 Sgr-04 nova), but in crowded fields
  # it also MERGES close neighbours into one detection island and the deblender
  # then loses sources that the 3.0 pass detects cleanly (measured on the
  # Gem-03 test field: asteroid 243 Ida, 14.0 mag, FLAGS=0 at threshold 3.0,
  # absent at 2.0). Running both passes keeps what the 3.0 pass finds and adds
  # what only the 2.0 pass sees, at the cost of roughly doubling the processing
  # time of the field - which is why it is limited to the high-priority fields.
  # The extra pass goes LAST so objects found by both are reported with the
  # cleaner 3.0-pass photometry (the local exclusion list gives the object to
  # whichever pass finds it first).
  SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA="default.sex.telephoto_lens_vTTU"
  # REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES rejects candidates with exactly the same pixel coordinates on two new images
  # as these are likely to be hot pixels sneaking into the list of candidates if no shift has been applied between the two second-epoch images.
  export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="yes"
  #export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="no"
  #BAD_REGION_FILE="../STL_bad_region.lst"
  BAD_REGION_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/TTUQ1_bad_region.lst"
  EXCLUSION_LIST="../exclusion_list_TTUQ1.txt"
  #export OMP_NUM_THREADS=4
  SYSREM_ITERATIONS=0
  # Skip the expensive lib/index_vs_mag variability-index fitting inside
  # util/nopgplot.sh: the transient search does not use its output (the
  # candidate list and the lightcurve statistics are written before it
  # runs) and on dense TTU fields it dominates the whole VaST run wall
  # time. Only safe while SYSREM_ITERATIONS=0 above - SysRem workflows
  # need the variability-index selection. Pre-set the variable to an
  # empty string in the environment to re-enable the fitting.
  export VAST_SKIP_INDEX_VS_MAG="${VAST_SKIP_INDEX_VS_MAG-1}"
  UCAC5_PLATESOLVE_ITERATIONS=2
  # Widened from the 3.5 pix default: at very low altitude (airmass >4) the
  # differential-refraction distortion between the reference and second-epoch
  # frames leaves multi-pixel residuals at the frame corners even after the
  # polynomial correction in the star matcher; the wider radius together with
  # the matcher's radius annealing recovers those corner stars instead of
  # reporting them as false transient candidates (validated on the
  # 2026-07-12 Cam-10/Per-05/Per-02/Aur-02 airmass-4.3 fields).
  STARMATCH_RADIUS_PIX=5
  # Let's try to reduce from 50 to 25
  # Nope, looks like we can avoid many mismatches with a larger edge ident
  FRAME_EDGE_OFFSET_PIX=100
  # Do not compress fully calibrated images to reduce disk load
  FPACK_FULLY_CALIBRATED_IMAGE="no"
 fi
 #
 if [ "$CAMERA_SETTINGS" = "TTUQ2b1x1" ];then
  # 135 mm f/2.2 telephoto lens + QHY600M CMOS, 20 sec exposures
  echo "### Using search settings for $CAMERA_SETTINGS camera ###" | tee -a transient_factory_test31.txt
  export AAVSO_COMMENT_STRING="NMW-TexasTech Camera-2 135mm f/2.2 telephoto lens + QHY600M CMOS"
  export MPC_CODE=500
  # The reference frames are very dark, but we want to process very bright frames
  MAX_NEW_IMG_MEAN_VALUE=25000
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=100
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS=0.18
  MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT=0.12
  # The reference images for this camera may be background-subtracted stacks,
  # whose mean level is near zero. The new-to-reference mean ratio is then
  # meaningless and rejects every normal frame, so it is off by default here.
  # Export DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK=no to switch it back on.
  # The absolute MAX_NEW_IMG_MEAN_VALUE limit above and the passing-clouds
  # checks are unaffected and still guard against genuinely bright frames.
  if [ -z "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" ];then
   DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK="yes"
  fi
  # Look for new images taken with the observatory roof closed while the camera
  # kept imaging (no stars, background at the dark-frame level). Such a field is
  # reported with an "OBSERVATORY ROOF CLOSED" ERROR, and unmw sends an alert.
  # Export CHECK_FOR_CLOSED_ROOF=no to switch the check off.
  if [ -z "$CHECK_FOR_CLOSED_ROOF" ];then
   CHECK_FOR_CLOSED_ROOF="yes"
  fi
  # Frames taken with the roof closed show only the read noise (4-7 ADU for these
  # cameras, the faintest sky gives more than 25 ADU): a starless frame at the dark
  # level with more noise than this means the dark frame does not match the image.
  if [ -z "$CLOSED_ROOF_CHECK_MAX_NOISE_ADU" ];then
   CLOSED_ROOF_CHECK_MAX_NOISE_ADU=15
  fi
  # This is NOT where the camera is actually located!
  # V36 is the nearest observatory that has an MPC code almost 200 miles away.
  export MPC_CODE=V36
  export VAST_SPACECRAFT_SITE=TTU
  # The input images will be calibrated
  # DARK_FRAMES_DIR_OR_FILE may point to a directory of dark frames or to a single dark frame file;
  # if it is a directory,
  # the script will try to find the most appropriate one based on temperature and time
  if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
   export DARK_FRAMES_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/darks"
  fi
  # we don't usually have a luxury of multiple flat field frames to choose from
  # FLAT_FIELD_DIR_OR_FILE may point to one specific flat field file, or to a directory of flats;
  # if it is a directory, the best match (same dimensions/FILTER/CAMERA/CAMERAID/TELESCOP, closest in time) is picked
  if [ -z "$FLAT_FIELD_DIR_OR_FILE" ];then
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ2b1x1_2026-02-21.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ2b1x1_2026-03-20.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ2b1x1_2026-04-08_multinight.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ2b1x1_2026-04-22_multinight.fit"
   #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ2b1x1_2026-05-11.fit"
   export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats"
  fi
  #
  #TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="STL-11000M"
  #export TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
  unset TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
# production value
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=2000
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=3000
# test values
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=4000
#  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=8000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=8000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=10000
  export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="15.5"
  FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX=12.5
  # Blurred images: see the TTUQ1b1x1 block
  if [ -z "$FILTER_BAD_IMG__MAX_FWHM_PIX" ];then
   FILTER_BAD_IMG__MAX_FWHM_PIX=4.5
  fi
  # You will likely need custom SEXTRACTOR_CONFIG_FILES because GAIN is different
  SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_vSTL"
  #SEXTRACTOR_CONFIG_FILES="default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_vSTL2"
  # An extra SExtractor pass, run ONLY on the high-priority fields listed in
  # HIGH_PRIORITY_FIELDS. default.sex.telephoto_lens_vTTU is
  # default.sex.telephoto_lens_vSTL with DETECT_THRESH and ANALYSIS_THRESH
  # lowered from 3.0 to 2.0. It is run IN ADDITION to the usual faint pass,
  # never instead of it: the lower threshold finds faint transients on bright
  # twilight/bulge frames (the 2026-09-07 Sgr-04 nova), but in crowded fields
  # it also MERGES close neighbours into one detection island and the deblender
  # then loses sources that the 3.0 pass detects cleanly (measured on the
  # Gem-03 test field: asteroid 243 Ida, 14.0 mag, FLAGS=0 at threshold 3.0,
  # absent at 2.0). Running both passes keeps what the 3.0 pass finds and adds
  # what only the 2.0 pass sees, at the cost of roughly doubling the processing
  # time of the field - which is why it is limited to the high-priority fields.
  # The extra pass goes LAST so objects found by both are reported with the
  # cleaner 3.0-pass photometry (the local exclusion list gives the object to
  # whichever pass finds it first).
  SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA="default.sex.telephoto_lens_vTTU"
  # REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES rejects candidates with exactly the same pixel coordinates on two new images
  # as these are likely to be hot pixels sneaking into the list of candidates if no shift has been applied between the two second-epoch images.
  export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="yes"
  #export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="no"
  #BAD_REGION_FILE="../STL_bad_region.lst"
  BAD_REGION_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/TTUQ2_bad_region.lst"
  EXCLUSION_LIST="../exclusion_list_TTUQ2.txt"
  #export OMP_NUM_THREADS=4
  SYSREM_ITERATIONS=0
  # Skip the expensive lib/index_vs_mag variability-index fitting inside
  # util/nopgplot.sh: the transient search does not use its output (the
  # candidate list and the lightcurve statistics are written before it
  # runs) and on dense TTU fields it dominates the whole VaST run wall
  # time. Only safe while SYSREM_ITERATIONS=0 above - SysRem workflows
  # need the variability-index selection. Pre-set the variable to an
  # empty string in the environment to re-enable the fitting.
  export VAST_SKIP_INDEX_VS_MAG="${VAST_SKIP_INDEX_VS_MAG-1}"
  UCAC5_PLATESOLVE_ITERATIONS=2
  # Widened to 5 pix consistent with TTUQ1b1x1 (see the comment in that camera
  # block: low-altitude differential-refraction distortion at the frame corners)
  STARMATCH_RADIUS_PIX=5
  # Let's try to reduce from 50 to 25
  # Nope, looks like we can avoid many mismatches with a larger edge ident
  #FRAME_EDGE_OFFSET_PIX=100
  # Trying to mask bad focus regions
  FRAME_EDGE_OFFSET_PIX=600
  # Do not compress fully calibrated images to reduce disk load
  FPACK_FULLY_CALIBRATED_IMAGE="no"
 fi
 #
 #
 if [ "$CAMERA_SETTINGS" = "STEREO-A-H1" ];then
  # STEREO-A-H1 solar corona imager
  echo "### Using search settings for $CAMERA_SETTINGS camera ###" | tee -a transient_factory_test31.txt
  export AAVSO_COMMENT_STRING="STEREO-A H1 solar corona imager"
  export MPC_CODE="500@-234"
  POINTING_ACCURACY_LIMIT_DEG_SOFT=2.0
  POINTING_ACCURACY_LIMIT_DEG_HARD=2.0
  MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT=70
  MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT=70
  MAX_NEW_IMG_MEAN_VALUE=999000
  MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO=100
  #MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS=0.18
  #MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT=0.12
  # The input images will be calibrated
  # DARK_FRAMES_DIR_OR_FILE may point to a directory of dark frames or to a single dark frame file;
  # if it is a directory,
  # the script will try to find the most appropriate one based on temperature and time
  #if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
  # #export DARK_FRAMES_DIR_OR_FILE=/home/apache/darks
  # export DARK_FRAMES_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/darks"
  #fi
  # we don't usually have a luxury of multiple flat field frames to choose from
  # FLAT_FIELD_DIR_OR_FILE may point to one specific flat field file, or to a directory of flats;
  # if it is a directory, the best match (same dimensions/FILTER/CAMERA/CAMERAID/TELESCOP, closest in time) is picked
  #if [ -z "$FLAT_FIELD_DIR_OR_FILE" ];then
  # #export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2025-12-22.fit"
  # export FLAT_FIELD_DIR_OR_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/flats/mff_TTUQ1b1x1_2026-01-17.fit"
  #fi
  #
  #TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION="STL-11000M"
  #export TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
  unset TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
# production value
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT=2000
  NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT=3000
  export FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH="12.0"
  FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX=12.5
  # You will likely need custom SEXTRACTOR_CONFIG_FILES because GAIN is different
  SEXTRACTOR_CONFIG_FILES="default.sex.${CAMERA_SETTINGS}"
  # REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES rejects candidates with exactly the same pixel coordinates on two new images
  # as these are likely to be hot pixels sneaking into the list of candidates if no shift has been applied between the two second-epoch images.
  export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="yes"
  BAD_REGION_FILE="$NMW_CALIBRATION/$CAMERA_SETTINGS/${CAMERA_SETTINGS}_bad_region.lst"
  EXCLUSION_LIST="../exclusion_list_${CAMERA_SETTINGS}.txt"
  SYSREM_ITERATIONS=0
  UCAC5_PLATESOLVE_ITERATIONS=1
  #STARMATCH_RADIUS_PIX=4 # testing new values
  # Let's try to reduce from 50 to 25
  # Nope, looks like we can avoid many mismatches with a larger edge ident
  FRAME_EDGE_OFFSET_PIX=10
  # Do not compress fully calibrated images to reduce disk load
  FPACK_FULLY_CALIBRATED_IMAGE="no"
 fi
 #

fi

# You probably don't need to change anything below this line
#################################

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################



#################################
# Homogenize optional variables
if [ -n "$CHECK_POINTING_ACCURACY" ];then
 if [ "$CHECK_POINTING_ACCURACY" = "y" ] || [ "$CHECK_POINTING_ACCURACY" = "Y" ] || [ "$CHECK_POINTING_ACCURACY" = "yes" ] || [ "$CHECK_POINTING_ACCURACY" = "Yes" ] || [ "$CHECK_POINTING_ACCURACY" = "YES" ] || [ "$CHECK_POINTING_ACCURACY" = "true" ] || [ "$CHECK_POINTING_ACCURACY" = "True" ] || [ "$CHECK_POINTING_ACCURACY" = "TRUE" ];then
  CHECK_POINTING_ACCURACY="yes"
  export CHECK_POINTING_ACCURACY
 fi
fi

if [ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ];then
 if [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "y" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "Y" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "yes" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "Yes" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "YES" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "true" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "True" ] || [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "TRUE" ];then
  REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES="yes"
  export REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES
 fi
fi

if [ -n "$FPACK_FULLY_CALIBRATED_IMAGE" ];then
 if [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "y" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "Y" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "yes" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "Yes" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "YES" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "true" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "True" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "TRUE" ];then
  FPACK_FULLY_CALIBRATED_IMAGE="yes"
  export FPACK_FULLY_CALIBRATED_IMAGE
 fi
fi

if [ -n "$CHECK_FOR_CLOSED_ROOF" ];then
 if [ "$CHECK_FOR_CLOSED_ROOF" = "y" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "Y" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "yes" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "Yes" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "YES" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "true" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "True" ] || [ "$CHECK_FOR_CLOSED_ROOF" = "TRUE" ];then
  CHECK_FOR_CLOSED_ROOF="yes"
  export CHECK_FOR_CLOSED_ROOF
 fi
fi

if [ -n "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" ];then
 if [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "y" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "Y" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "yes" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "Yes" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "YES" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "true" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "True" ] || [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "TRUE" ];then
  DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK="yes"
  export DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK
 fi
fi

#################################

if [ -n "$TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION" ];then
 export TELESCOP="$TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION"
fi

#################################
# helper functions

function is_high_priority_field {
 # Check if the field name provided as the first argument is one of the
 # high-priority fields listed in HIGH_PRIORITY_FIELDS (see the comment there).
 # Returns 0 (true) if it is, 1 (false) otherwise.
 # The comparison is exact - no patterns, no substrings - which matches the way
 # the field name is derived from the image file name.
 local field_to_check
 local known_high_priority_field

 field_to_check="$1"

 if [ -z "$field_to_check" ];then
  return 1
 fi

 for known_high_priority_field in $HIGH_PRIORITY_FIELDS ;do
  if [ "$field_to_check" = "$known_high_priority_field" ];then
   return 0
  fi
 done

 return 1
}

function is_this_test_run_based_on_input_img_path {
 # Check if the provided path suggests this is a test run
 # Returns 0 (true) if this is a test run, 1 (false) otherwise
 local path_to_check
 
 if [ -n "$1" ]; then
  path_to_check="$1"
 else
  echo "ERROR in is_this_test_run_based_on_input_img_path(): no argument provided"
  return 1
 fi
 
 # -i (ignore case)
 # Check for 'test' or known test dataset names like 'NMW_ATLAS_Mira_in_Ser1'
 echo "$path_to_check" | grep -q -i -e 'test' -e 'NMW_ATLAS_Mira_in_Ser1'
 if [ $? -eq 0 ]; then
  # Pattern found - this IS a test run
  return 0
 else
  # Pattern not found - this is NOT a test run
  return 1
 fi
}

function get_file_size() {
    local file="$1"
    if [ -f "$file" ]; then
        if stat -c %s /dev/null >/dev/null 2>&1; then
            # GNU stat (Linux)
            stat -c %s "$file"
        elif stat -f %z /dev/null >/dev/null 2>&1; then
            # BSD stat (macOS, FreeBSD)
            stat -f %z "$file"
        else
            # Fallback to 'wc -c' (less efficient for large files)
            wc -c < "$file" | tr -d ' '
        fi
    else
        echo "0"
    fi
}

# Note that the same function is found in autoprocess.sh
function check_free_space() {
    if [ -n "$1" ];then
     dir_to_check="$1"
    else
     dir_to_check="."
    fi
    
    if [ ! -d "$dir_to_check" ];then
     echo "WARNING from check_free_space(): $dir_to_check is not a directory"
     return 0
    fi


    # Check free space in the current directory
    local free_space_kb free_space_gb

    # Use 'df -k .' for portability across Linux, macOS, and FreeBSD
    # May not work because if the volume name is long df will move the stats to the next line
    #free_space_kb=$(df -k "$dir_to_check" | awk 'NR==2 {print $4}')
    # Trying a workaround
    free_space_kb=$(df -k "$dir_to_check" | awk '
  NR==2 {if (NF >= 4) print $4; else line2=1}
  NR==3 && line2==1 {print $4}
')

    if [ -z "$free_space_kb" ] ;then
     echo "A problem in function check_free_space(): free_space_kb is empty!"
     return 0
    fi
    
    if [[ ! "$free_space_kb" =~ ^[0-9]+$ ]]; then
     echo "A problem in function check_free_space(): $free_space_kb is not a valid integer!"
     return 0
    fi

    # Hard limit for minimum required space in KB (5 GB = 5 * 1024 * 1024 KB)
    local required_space_kb_hardlimit=5242880

    # Soft limit for minimum required space in KB (100 GB = 100 * 1024 * 1024 KB)
    local required_space_kb_softlimit=104857600
    # Or change it to an externally set value if $WARN_ON_LOW_DISK_SPACE_SOFTLIMIT_KB is set
    if [ -n "$WARN_ON_LOW_DISK_SPACE_SOFTLIMIT_KB" ];then
     if [[ "$WARN_ON_LOW_DISK_SPACE_SOFTLIMIT_KB" =~ ^[0-9]+$ ]] && [ "$WARN_ON_LOW_DISK_SPACE_SOFTLIMIT_KB" -gt "$required_space_kb_hardlimit" ]; then
      required_space_kb_softlimit="$WARN_ON_LOW_DISK_SPACE_SOFTLIMIT_KB"
     fi
    fi
    # Or change it to an externally set value if $WARN_ON_LOW_DISK_SPACE_HARDLIMIT_KB is set
    if [ -n "$WARN_ON_LOW_DISK_SPACE_HARDLIMIT_KB" ];then
     if [[ "$WARN_ON_LOW_DISK_SPACE_HARDLIMIT_KB" =~ ^[0-9]+$ ]] && [ "$WARN_ON_LOW_DISK_SPACE_HARDLIMIT_KB" -gt 0 ]; then
      required_space_kb_hardlimit="$WARN_ON_LOW_DISK_SPACE_HARDLIMIT_KB"
     fi
    fi
    # Ensure softlimit >= hardlimit
    if [ "$required_space_kb_softlimit" -lt "$required_space_kb_hardlimit" ]; then
     required_space_kb_softlimit="$required_space_kb_hardlimit"
    fi
    
    if [ -z "$required_space_kb_softlimit" ] ;then
     echo "A problem in function check_free_space(): required_space_kb_softlimit is empty!"
     return 0
    fi


    if [ -z "$required_space_kb_hardlimit" ] ;then
     echo "A problem in function check_free_space(): required_space_kb_hardlimit is empty!"
     return 0
    fi

    
    free_space_gb=$(awk -v kb="$free_space_kb" 'BEGIN {printf "%.1f", kb / (1024 * 1024)}')
    if [ "$free_space_kb" -ge "$required_space_kb_softlimit" ]; then
        echo "server $HOSTNAME has sufficient free disk space available: $free_space_gb GB at $dir_to_check"
        return 0
    elif [ "$free_space_kb" -ge "$required_space_kb_hardlimit" ]; then
        echo "WARNING: server $HOSTNAME is low on disk space, only $free_space_gb GB free at $dir_to_check"
        return 0
    else
        echo "ERROR: server $HOSTNAME is out of disk space, only $free_space_gb GB free at $dir_to_check"
        return 1
    fi
}


function try_to_calibrate_the_input_frame {

 # this function is expected to print the calibrated image name on stdout,
 # so all other output should go to stderr!

 # check if we have calibration data at all
 if [ -z "$DARK_FRAMES_DIR_OR_FILE" ];then
  echo "try_to_calibrate_the_input_frame(): DARK_FRAMES_DIR_OR_FILE is not set - not attempting to dark-subtract the input frames" 1>&2
  return 1
 fi
 # DARK_FRAMES_DIR_OR_FILE may point to a directory of dark frames (the best
 # matching one will be selected) or to a single dark frame file to use directly
 if [ ! -d "$DARK_FRAMES_DIR_OR_FILE" ] && [ ! -f "$DARK_FRAMES_DIR_OR_FILE" ];then
  echo "try_to_calibrate_the_input_frame(): DARK_FRAMES_DIR_OR_FILE=$DARK_FRAMES_DIR_OR_FILE is neither a directory nor a file" 1>&2
  return 1
 fi

 # check the input image
 INPUT_FRAME_PATH="$1"
 if [ -z "$INPUT_FRAME_PATH" ];then
  echo "try_to_calibrate_the_input_frame(): INPUT_FRAME_PATH is not set" 1>&2
  return 1
 fi
 if [ ! -s "$INPUT_FRAME_PATH" ];then
  echo "try_to_calibrate_the_input_frame(): INPUT_FRAME_PATH=$INPUT_FRAME_PATH is empty or does not exist" 1>&2
  return 1
 fi
 # util/ccd/ms will write HISTORY Dark frame subtraction in the dark-frame-subtracted file
 # We test this in order not to do the dark frame subtraction twice
 util/listhead "$INPUT_FRAME_PATH" | grep -q 'Dark frame subtraction'
 if [ $? -eq 0 ];then
  echo "try_to_calibrate_the_input_frame(): the dark frame has already been subtracted from the input image" 1>&2
  return 1
 fi
 
 # figure out the input and output file names
 INPUT_FRAME_BASENAME=$(basename "$INPUT_FRAME_PATH")
 INPUT_FRAME_DIRNAME=$(dirname "$INPUT_FRAME_PATH")
 OUTPUT_DARK_SUBTRACTED_FRAME_BASENAME=d_"$INPUT_FRAME_BASENAME"
 OUTPUT_DARK_SUBTRACTED_FRAME_PATH="$INPUT_FRAME_DIRNAME/$OUTPUT_DARK_SUBTRACTED_FRAME_BASENAME"
 OUTPUT_FLATFIELDED_FRAME_BASENAME=fd_"$INPUT_FRAME_BASENAME"
 OUTPUT_FLATFIELDED_FRAME_PATH="$INPUT_FRAME_DIRNAME/$OUTPUT_FLATFIELDED_FRAME_BASENAME"
 #
 OUTPUT_PLATESOLVED_FLATFIELDED_FRAME_PATH="$INPUT_FRAME_DIRNAME/wcs_$OUTPUT_FLATFIELDED_FRAME_BASENAME"
 
 # check if calibrated frame is already present in the input directory from a previous run
 if [ -s "$OUTPUT_PLATESOLVED_FLATFIELDED_FRAME_PATH" ];then
  echo "try_to_calibrate_the_input_frame(): found a platesolved calibrated frame from a previosu run $OUTPUT_PLATESOLVED_FLATFIELDED_FRAME_PATH" 1>&2
  echo "$OUTPUT_PLATESOLVED_FLATFIELDED_FRAME_PATH"
  return 0
 fi
 if [ -s "$OUTPUT_FLATFIELDED_FRAME_PATH" ];then
  echo "try_to_calibrate_the_input_frame(): found a calibrated frame from a previosu run $OUTPUT_FLATFIELDED_FRAME_PATH" 1>&2
  echo "$OUTPUT_FLATFIELDED_FRAME_PATH"
  return 0
 fi
 
 # check if the input image directory is writable
 if [ ! -w "$INPUT_FRAME_DIRNAME" ];then
  echo "try_to_calibrate_the_input_frame(): the input directory $INPUT_FRAME_DIRNAME is not writable - cannot perform image calibration" 1>&2
  return 1
 fi
 
 # Print the temperature keywords SET-TEMP and CCD-TEMP
 util/listhead "$INPUT_FRAME_PATH" | grep -e 'TEMP' -e 'EXPTIME' 1>&2
 
 # find the best dark: use the specified file directly, or search the directory
 if [ -f "$DARK_FRAMES_DIR_OR_FILE" ];then
  echo "try_to_calibrate_the_input_frame(): using the specified dark frame file $DARK_FRAMES_DIR_OR_FILE" 1>&2
  DARK_FRAME="$DARK_FRAMES_DIR_OR_FILE"
 else
  DARK_FRAME=$(DARK_FRAMES_DIR="$DARK_FRAMES_DIR_OR_FILE" util/find_best_dark.sh "$INPUT_FRAME_PATH")
  if [ $? -ne 0 ];then
   echo "try_to_calibrate_the_input_frame(): cannot find a good dark frame by running util/find_best_dark.sh $INPUT_FRAME_PATH" 1>&2
   return 1
  fi
 fi
 if [ ! -f "$DARK_FRAME" ];then
  echo "try_to_calibrate_the_input_frame(): dark frame file does not exist: DARK_FRAME=$DARK_FRAME" 1>&2
  return 1
 fi
 if [ ! -s "$DARK_FRAME" ];then
  echo "try_to_calibrate_the_input_frame(): dark frame file is empty: DARK_FRAME=$DARK_FRAME" 1>&2
  return 1
 fi
 
 # clean-up if this is not the first run
 if [ -f "$OUTPUT_DARK_SUBTRACTED_FRAME_PATH" ];then
  rm -f "$OUTPUT_DARK_SUBTRACTED_FRAME_PATH" 1>&2
 fi
 
 # subtract dark frame from the input frame
 util/ccd/ms "$INPUT_FRAME_PATH" "$DARK_FRAME" "$OUTPUT_DARK_SUBTRACTED_FRAME_PATH" 1>&2
 if [ $? -ne 0 ];then
  echo "try_to_calibrate_the_input_frame(): a problem occurred while running util/ccd/ms $INPUT_FRAME_PATH $DARK_FRAME $OUTPUT_DARK_SUBTRACTED_FRAME_PATH" 1>&2
  return 1
 else
  # Plot the dark frame for log display
  export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
  util/fits2png "$DARK_FRAME" &> /dev/null && mv -v "$(basename ${DARK_FRAME%.*}).png" transient_report/dark.png 1>&2
  if [ $? -ne 0 ] || [ ! -s transient_report/dark.png ] ;then
   echo "try_to_calibrate_the_input_frame(): something went wrong while producing the dark image PNG plot" 1>&2
  fi
  unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
 fi
 
 OUTPUT_CALIBRATED_FRAME_PATH="$OUTPUT_DARK_SUBTRACTED_FRAME_PATH"
 
 # now attempt flat fielding
 if [ -n "$FLAT_FIELD_DIR_OR_FILE" ];then
  # Resolve the flat field: use the specified file directly, or pick the best
  # matching flat (same dimensions/FILTER/CAMERA/CAMERAID/TELESCOP, closest in
  # time) from the specified directory
  FLAT_FIELD_FILE_TO_USE=""
  if [ -f "$FLAT_FIELD_DIR_OR_FILE" ];then
   FLAT_FIELD_FILE_TO_USE="$FLAT_FIELD_DIR_OR_FILE"
  elif [ -d "$FLAT_FIELD_DIR_OR_FILE" ];then
   FLAT_FIELD_FILE_TO_USE=$(FLAT_FIELDS_DIR="$FLAT_FIELD_DIR_OR_FILE" util/find_best_flat.sh "$INPUT_FRAME_PATH")
   if [ $? -ne 0 ];then
    echo "try_to_calibrate_the_input_frame(): cannot find a matching flat field in $FLAT_FIELD_DIR_OR_FILE by running util/find_best_flat.sh - proceeding with dark-only correction" 1>&2
    FLAT_FIELD_FILE_TO_USE=""
   else
    echo "try_to_calibrate_the_input_frame(): selected flat field $FLAT_FIELD_FILE_TO_USE from directory $FLAT_FIELD_DIR_OR_FILE" 1>&2
   fi
  else
   echo "try_to_calibrate_the_input_frame(): FLAT_FIELD_DIR_OR_FILE=$FLAT_FIELD_DIR_OR_FILE is neither a file nor a directory" 1>&2
  fi
  if [ -n "$FLAT_FIELD_FILE_TO_USE" ] && [ -s "$FLAT_FIELD_FILE_TO_USE" ];then
   # clean-up if this is not the first run
   if [ -f "$OUTPUT_FLATFIELDED_FRAME_PATH" ];then
    rm -f "$OUTPUT_FLATFIELDED_FRAME_PATH" 1>&2
   fi
   # divide the dark-subtracted frame by the flat field
   util/ccd/md "$OUTPUT_DARK_SUBTRACTED_FRAME_PATH" "$FLAT_FIELD_FILE_TO_USE" "$OUTPUT_FLATFIELDED_FRAME_PATH" 1>&2
   if [ $? -ne 0 ];then
    echo "try_to_calibrate_the_input_frame(): a problem occurred while running util/ccd/md $OUTPUT_DARK_SUBTRACTED_FRAME_PATH $FLAT_FIELD_FILE_TO_USE $OUTPUT_FLATFIELDED_FRAME_PATH" 1>&2
    # do not return: if things are bad we'll got with dark-only corrected frame
    #return 1
   else
    # remove the non-flat-fielded dark-subtracted image to save space
    rm -f "$OUTPUT_DARK_SUBTRACTED_FRAME_PATH"
    # use flat-fielded image
    OUTPUT_CALIBRATED_FRAME_PATH="$OUTPUT_FLATFIELDED_FRAME_PATH"
    # Plot the flat field for log display
    export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
    util/fits2png "$FLAT_FIELD_FILE_TO_USE" &> /dev/null && mv -v "$(basename ${FLAT_FIELD_FILE_TO_USE%.*}).png" transient_report/flat.png 1>&2
    if [ $? -ne 0 ] || [ ! -s transient_report/flat.png ] ;then
     echo "try_to_calibrate_the_input_frame(): something went wrong while producing the flat field image PNG plot" 1>&2
    fi
    unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
   fi
  else
   echo "try_to_calibrate_the_input_frame(): no usable flat field to apply (FLAT_FIELD_DIR_OR_FILE=$FLAT_FIELD_DIR_OR_FILE) - proceeding with dark-only correction" 1>&2
  fi
 else
  echo "try_to_calibrate_the_input_frame(): FLAT_FIELD_DIR_OR_FILE is not set" 1>&2
 fi
 
 echo "$OUTPUT_CALIBRATED_FRAME_PATH"
 
 return 0
}

function make_small_field_preview_png {

  FRAME="$1"

  # Plot the dark frame for log display
  export PGPLOT_PNG_WIDTH=128 ; export PGPLOT_PNG_HEIGHT=128
  util/fits2png "$FRAME" &> /dev/null && mv -v "$(basename ${FRAME%.*}).png" transient_report/small_field_preview.png 1>&2
  if [ $? -ne 0 ] || [ ! -s transient_report/dark.png ] ;then
   echo "make_small_field_preview_png(): something went wrong while producing the small field preview PNG plot" 1>&2
  fi
  unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT

 return 0
}

function print_image_date_for_logs_in_case_of_emergency_stop {
 # $hell4eck says $@ needs to be double-quotted
 for INTPUT_IMAGE in "$@" ;do
  if [ -f "$INTPUT_IMAGE" ];then
   util/get_image_date "$INTPUT_IMAGE" 2>&1 | grep 'Exposure' | awk '{if ($6 == "=") {printf "Last  image: %s %s %s\n", $8, $4, $5} else {printf "Last  image: %s %s %s %s\n", $9, $4, $5, $6}}'
   break
  fi
 done
 return 0
}

function find_any_dark_frame_of_the_same_size_as_image {
 # Print the newest dark frame in the directory $2 that has the same size as the image $1.
 # The closed roof check uses it when util/find_best_dark.sh finds no dark frame matching
 # the temperature and exposure time of the image: the dark (bias) level hardly depends
 # on them (a few ADU), while the check needs it only to about 100 ADU.
 local IMAGE_SIZE_STRING
 local DARK_FRAME_TO_TEST
 IMAGE_SIZE_STRING=$(lib/astrometry/get_image_dimentions "$1" 2>/dev/null)
 if [ -z "$IMAGE_SIZE_STRING" ];then
  return 1
 fi
 # ls -t lists the newest files first
 ls -t "$2"/ 2>/dev/null | while read -r DARK_FRAME_TO_TEST ;do
  if [ ! -f "$2/$DARK_FRAME_TO_TEST" ];then
   continue
  fi
  if [ "$(lib/astrometry/get_image_dimentions "$2/$DARK_FRAME_TO_TEST" 2>/dev/null)" = "$IMAGE_SIZE_STRING" ];then
   echo "$2/$DARK_FRAME_TO_TEST"
   break
  fi
 done
 return 0
}

function closed_roof_check_inspect_new_images {
 # Run util/detect_closed_roof on every new image of the field $FIELD - never on the
 # reference images, which may be background-subtracted stacks - and log one line per
 # image. Sets the CLOSED_ROOF_CHECK__N_* counters, CLOSED_ROOF_CHECK__PROBLEM_IMAGES and
 # CLOSED_ROOF_CHECK__LATEST_{JD,IMAGE,VERDICT} describing the latest image (by the
 # observing date). Uses NEW_IMAGES, CALIBRATION_STATUS_PREFIX, FIELD, FITS_FILE_EXT,
 # FITS_FILE_COMPRESSION_POSTFIX and DARK_FRAMES_DIR_OR_FILE of the field loop.
 local FITS_FILE_TO_CHECK
 local CLOSED_ROOF_CHECK__DARK
 local CLOSED_ROOF_CHECK__OUTPUT
 local CLOSED_ROOF_CHECK__VERDICT
 local CLOSED_ROOF_CHECK__JD
 # Optional overrides of the util/detect_closed_roof defaults (validated here, so a bad
 # value is reported instead of making the tool fail on every image)
 CLOSED_ROOF_CHECK__OPTIONS=""
 if [ -n "$CLOSED_ROOF_CHECK_MAX_STARS" ];then
  if echo "$CLOSED_ROOF_CHECK_MAX_STARS" | grep -q '^[0-9]\{1,9\}$' && [ "$CLOSED_ROOF_CHECK_MAX_STARS" -ge 1 ] 2>/dev/null ;then
   CLOSED_ROOF_CHECK__OPTIONS="$CLOSED_ROOF_CHECK__OPTIONS -n $CLOSED_ROOF_CHECK_MAX_STARS"
  else
   echo "WARNING: ignoring CLOSED_ROOF_CHECK_MAX_STARS=$CLOSED_ROOF_CHECK_MAX_STARS (expecting a positive integer below 1000000000), using the default" | tee -a transient_factory_test31.txt
  fi
 fi
 if [ -n "$CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC" ];then
  if echo "$CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC" | grep -q -e '^[0-9][0-9]*$' -e '^[0-9][0-9]*[.][0-9]*$' -e '^[.][0-9][0-9]*$' ;then
   CLOSED_ROOF_CHECK__OPTIONS="$CLOSED_ROOF_CHECK__OPTIONS -r $CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC"
  else
   echo "WARNING: ignoring CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC=$CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC (expecting a non-negative number), using the default" | tee -a transient_factory_test31.txt
  fi
 fi
 if [ -n "$CLOSED_ROOF_CHECK_MAX_NOISE_ADU" ];then
  if echo "$CLOSED_ROOF_CHECK_MAX_NOISE_ADU" | grep -q -e '^[0-9][0-9]*$' -e '^[0-9][0-9]*[.][0-9]*$' -e '^[.][0-9][0-9]*$' ;then
   CLOSED_ROOF_CHECK__OPTIONS="$CLOSED_ROOF_CHECK__OPTIONS -s $CLOSED_ROOF_CHECK_MAX_NOISE_ADU"
  else
   echo "WARNING: ignoring CLOSED_ROOF_CHECK_MAX_NOISE_ADU=$CLOSED_ROOF_CHECK_MAX_NOISE_ADU (expecting a non-negative number), no noise limit" | tee -a transient_factory_test31.txt
  fi
 fi
 CLOSED_ROOF_CHECK__N_NEW=0
 CLOSED_ROOF_CHECK__N_OK=0
 CLOSED_ROOF_CHECK__N_CLOSED=0
 CLOSED_ROOF_CHECK__N_PARTLY_DARK=0
 CLOSED_ROOF_CHECK__N_NO_STARS=0
 CLOSED_ROOF_CHECK__NO_STARS_DARK_LEVEL_UNKNOWN=0
 CLOSED_ROOF_CHECK__PROBLEM_IMAGES=""
 CLOSED_ROOF_CHECK__LATEST_JD=""
 CLOSED_ROOF_CHECK__LATEST_IMAGE=""
 CLOSED_ROOF_CHECK__LATEST_VERDICT=""
 for FITS_FILE_TO_CHECK in "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" ;do
  if [ ! -f "$FITS_FILE_TO_CHECK" ];then
   continue
  fi
  CLOSED_ROOF_CHECK__N_NEW=$((CLOSED_ROOF_CHECK__N_NEW + 1))
  # The dark frame matching this image (not needed if the image has been dark-subtracted already)
  CLOSED_ROOF_CHECK__DARK=""
  if ! util/listhead "$FITS_FILE_TO_CHECK" 2>/dev/null | grep -q -e 'Dark frame subtraction' -e 'Bias frame subtraction' ;then
   if [ -f "$DARK_FRAMES_DIR_OR_FILE" ];then
    CLOSED_ROOF_CHECK__DARK="$DARK_FRAMES_DIR_OR_FILE"
   elif [ -d "$DARK_FRAMES_DIR_OR_FILE" ];then
    # Trust the output of util/find_best_dark.sh only if it succeeded (its stdout is the dark frame path)
    if CLOSED_ROOF_CHECK__DARK=$(DARK_FRAMES_DIR="$DARK_FRAMES_DIR_OR_FILE" util/find_best_dark.sh "$FITS_FILE_TO_CHECK" 2>/dev/null) ;then
     CLOSED_ROOF_CHECK__DARK=$(echo "$CLOSED_ROOF_CHECK__DARK" | tail -n1)
    else
     CLOSED_ROOF_CHECK__DARK=""
    fi
    if [ ! -f "$CLOSED_ROOF_CHECK__DARK" ] || [ "$CLOSED_ROOF_CHECK__DARK" = "$FITS_FILE_TO_CHECK" ];then
     CLOSED_ROOF_CHECK__DARK=$(find_any_dark_frame_of_the_same_size_as_image "$FITS_FILE_TO_CHECK" "$DARK_FRAMES_DIR_OR_FILE")
     if [ -f "$CLOSED_ROOF_CHECK__DARK" ] && [ "$CLOSED_ROOF_CHECK__DARK" != "$FITS_FILE_TO_CHECK" ];then
      echo " no dark frame matches the temperature and exposure time of $(basename "$FITS_FILE_TO_CHECK"), using $(basename "$CLOSED_ROOF_CHECK__DARK") of the same size for this check" | tee -a transient_factory_test31.txt
     else
      CLOSED_ROOF_CHECK__DARK=""
     fi
    fi
   fi
  fi
  # Never compare an image with itself
  if [ "$CLOSED_ROOF_CHECK__DARK" = "$FITS_FILE_TO_CHECK" ];then
   CLOSED_ROOF_CHECK__DARK=""
  fi
  if [ -n "$CLOSED_ROOF_CHECK__DARK" ];then
   CLOSED_ROOF_CHECK__OUTPUT=$(util/detect_closed_roof $CLOSED_ROOF_CHECK__OPTIONS "$FITS_FILE_TO_CHECK" "$CLOSED_ROOF_CHECK__DARK" 2>/dev/null | head -n1)
  else
   CLOSED_ROOF_CHECK__OUTPUT=$(util/detect_closed_roof $CLOSED_ROOF_CHECK__OPTIONS "$FITS_FILE_TO_CHECK" 2>/dev/null | head -n1)
  fi
  CLOSED_ROOF_CHECK__VERDICT=$(echo "$CLOSED_ROOF_CHECK__OUTPUT" | awk '{print $1}')
  case "$CLOSED_ROOF_CHECK__VERDICT" in
   CLOSED_ROOF)
    CLOSED_ROOF_CHECK__N_CLOSED=$((CLOSED_ROOF_CHECK__N_CLOSED + 1))
    CLOSED_ROOF_CHECK__PROBLEM_IMAGES="$CLOSED_ROOF_CHECK__PROBLEM_IMAGES $(basename "$FITS_FILE_TO_CHECK")"
    ;;
   PARTLY_DARK)
    CLOSED_ROOF_CHECK__N_PARTLY_DARK=$((CLOSED_ROOF_CHECK__N_PARTLY_DARK + 1))
    CLOSED_ROOF_CHECK__PROBLEM_IMAGES="$CLOSED_ROOF_CHECK__PROBLEM_IMAGES $(basename "$FITS_FILE_TO_CHECK")"
    ;;
   NO_STARS)
    CLOSED_ROOF_CHECK__N_NO_STARS=$((CLOSED_ROOF_CHECK__N_NO_STARS + 1))
    CLOSED_ROOF_CHECK__PROBLEM_IMAGES="$CLOSED_ROOF_CHECK__PROBLEM_IMAGES $(basename "$FITS_FILE_TO_CHECK")"
    # zero_level=none: no dark frame; zero_level=mismatch: the dark frame does not match the image
    if echo "$CLOSED_ROOF_CHECK__OUTPUT" | grep -q -e ' zero_level=none ' -e ' zero_level=mismatch ' ;then
     CLOSED_ROOF_CHECK__NO_STARS_DARK_LEVEL_UNKNOWN=1
    fi
    ;;
   OK)
    CLOSED_ROOF_CHECK__N_OK=$((CLOSED_ROOF_CHECK__N_OK + 1))
    ;;
   *)
    # The tool failed on this image - do not reject the image because of that
    CLOSED_ROOF_CHECK__VERDICT="UNKNOWN"
    CLOSED_ROOF_CHECK__OUTPUT="UNKNOWN (cannot check) image=$(basename "$FITS_FILE_TO_CHECK")"
    CLOSED_ROOF_CHECK__N_OK=$((CLOSED_ROOF_CHECK__N_OK + 1))
    ;;
  esac
  echo " $CLOSED_ROOF_CHECK__OUTPUT" | tee -a transient_factory_test31.txt
  # Remember the latest image (by the observing date)
  CLOSED_ROOF_CHECK__JD=$(util/get_image_date "$FITS_FILE_TO_CHECK" 2>/dev/null | awk '$1 == "JD" {print $2; exit}')
  if [ -z "$CLOSED_ROOF_CHECK__LATEST_IMAGE" ] || awk -v jd="$CLOSED_ROOF_CHECK__JD" -v latest="$CLOSED_ROOF_CHECK__LATEST_JD" 'BEGIN {if (jd + 0 > latest + 0) exit 0; exit 1}' ;then
   CLOSED_ROOF_CHECK__LATEST_JD="$CLOSED_ROOF_CHECK__JD"
   CLOSED_ROOF_CHECK__LATEST_IMAGE="$FITS_FILE_TO_CHECK"
   CLOSED_ROOF_CHECK__LATEST_VERDICT="$CLOSED_ROOF_CHECK__VERDICT"
  fi
 done
 CLOSED_ROOF_CHECK__N_PROBLEM=$((CLOSED_ROOF_CHECK__N_CLOSED + CLOSED_ROOF_CHECK__N_PARTLY_DARK + CLOSED_ROOF_CHECK__N_NO_STARS))
 return 0
}

function closed_roof_check_report_closed_roof {
 # The latest new image of the field was taken with the roof closed. The banner in
 # transient_factory.log becomes the first ERROR line of the report, and every banner
 # has its ERROR line in transient_factory_test31.txt. The phrase "OBSERVATORY ROOF
 # CLOSED" is a contract with unmw, which sends an alert: these two lines are the only
 # messages that may contain it.
 print_image_date_for_logs_in_case_of_emergency_stop "$CLOSED_ROOF_CHECK__LATEST_IMAGE" >> transient_factory_test31.txt
 echo "***** ACTION NEEDED - OBSERVATORY ROOF CLOSED? *****   IMAGE PROCESSING ERROR (no stars and no sky light on the latest new image - camera ${CAMERA_SETTINGS:-unknown} keeps imaging with the roof closed) " >> transient_factory.log
 echo "###################################################################################" >> transient_factory.log
 echo "ERROR: OBSERVATORY ROOF CLOSED? No stars and no sky light on the latest new image $(basename "$CLOSED_ROOF_CHECK__LATEST_IMAGE") of the field $FIELD (camera ${CAMERA_SETTINGS:-unknown}, $CLOSED_ROOF_CHECK__N_CLOSED of $CLOSED_ROOF_CHECK__N_NEW new images are dark)" | tee -a transient_factory_test31.txt
 return 0
}

function report_second_epoch_image_altaz {
 # Report the header altitude and azimuth of each new image, independently.
 # CENTALT/CENTAZ take precedence over OBJCTALT/OBJCTAZ; azimuth is degrees
 # from North through East. Missing or invalid coordinates get a note, not
 # a fabricated value. These lines feed the unmw summary table: retain the
 # existing altitude format and use the same format for azimuth. Reading the
 # headers here also works when no dark subtraction/header dump is performed.
 local IMAGE_TO_CHECK IMAGE_HEADER COORDINATE CENTER_KEY TARGET_KEY MIN_DEG MAX_DEG
 local COORDINATE_DEG_AND_KEYWORD COORDINATE_DEG COORDINATE_KEYWORD UNROUNDED_DEG
 local IMAGE_INDEX=-1
 # Keep the measured center altitudes in the order of the selected pair.
 # The bright-star check needs the precision before rounding for display.
 SECOND_EPOCH_CENTER_ALTITUDES=()
 for IMAGE_TO_CHECK in "$@" ;do
  IMAGE_INDEX=$((IMAGE_INDEX + 1))
  SECOND_EPOCH_CENTER_ALTITUDES[IMAGE_INDEX]=""
  if [ -z "$IMAGE_TO_CHECK" ] || [ ! -s "$IMAGE_TO_CHECK" ];then
   continue
  fi
  IMAGE_HEADER=$(util/listhead "$IMAGE_TO_CHECK" 2>/dev/null)
  for COORDINATE in altitude azimuth ;do
   if [ "$COORDINATE" = "altitude" ];then
    CENTER_KEY=CENTALT
    TARGET_KEY=OBJCTALT
    MIN_DEG=-90
    MAX_DEG=90
   else
    CENTER_KEY=CENTAZ
    TARGET_KEY=OBJCTAZ
    MIN_DEG=0
    MAX_DEG=360
   fi
   COORDINATE_DEG_AND_KEYWORD=$(printf '%s\n' "$IMAGE_HEADER" | awk -v center_key="$CENTER_KEY" -v target_key="$TARGET_KEY" -v min_deg="$MIN_DEG" -v max_deg="$MAX_DEG" '
# The value of a FITS card: the text after the "=" value indicator in
# column 9, right after the 8-character keyword, without the quotes of a
# string value and without the comment that follows the "/"; "" for a card
# with no value indicator.
function card_value(line,  value, quote_position) {
 if (substr(line, 9, 1) != "=") return ""
 value = substr(line, 10)
 sub(/^[ \t]+/, "", value)
 if (substr(value, 1, 1) == "\047") {
  value = substr(value, 2)
  quote_position = index(value, "\047")
  if (quote_position > 0) value = substr(value, 1, quote_position - 1)
 } else {
  sub(/\/.*$/, "", value)
 }
 sub(/^[ \t]+/, "", value)
 sub(/[ \t]+$/, "", value)
 return value
}
# Decimal degrees from a number (FITS allows a D exponent) or from a
# sexagesimal "D M S" or "D:M:S" string; "" when the value is neither.
function to_degrees(value,  n_parts, parts, i, sign, degrees) {
 if (value ~ /^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)([eEdD][-+]?[0-9]+)?$/) {
  sub(/[dD]/, "e", value)
  return value + 0
 }
 gsub(/:/, " ", value)
 n_parts = split(value, parts, /[ \t]+/)
 if (n_parts < 2 || n_parts > 3) return ""
 for (i = 1; i <= n_parts; i++) {
  if (parts[i] !~ /^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)$/) return ""
 }
 for (i = 2; i <= n_parts; i++) {
  if (parts[i] + 0 < 0 || parts[i] + 0 >= 60) return ""
 }
 sign = (parts[1] ~ /^-/) ? -1 : 1
 degrees = parts[1]
 sub(/^[-+]/, "", degrees)
 degrees = degrees + parts[2] / 60.0
 if (n_parts == 3) degrees = degrees + parts[3] / 3600.0
 return sign * degrees
}
{
 key = substr($0, 1, 8)
 sub(/ +$/, "", key)
 if (key == center_key) { center_card = 1; if (center == "") center = to_degrees(card_value($0)) }
 if (key == target_key) { target_card = 1; if (target == "") target = to_degrees(card_value($0)) }
}
END {
 if (center != "" && center >= min_deg && center <= max_deg) { printf "%.1f %s %.17g\n", center, center_key, center; exit }
 if (target != "" && target >= min_deg && target <= max_deg) { printf "%.1f %s\n", target, target_key; exit }
 if (center_card) { print "unusable " center_key; exit }
 if (target_card) print "unusable " target_key
}')
   case "$COORDINATE_DEG_AND_KEYWORD" in
    "")
     echo "No field $COORDINATE in the FITS header (no $CENTER_KEY or $TARGET_KEY keyword)  $(basename "$IMAGE_TO_CHECK")" | tee -a transient_factory_test31.txt
     ;;
    unusable*)
     echo "No field $COORDINATE in the FITS header (the ${COORDINATE_DEG_AND_KEYWORD#unusable } value is not a valid $COORDINATE in degrees)  $(basename "$IMAGE_TO_CHECK")" | tee -a transient_factory_test31.txt
     ;;
    *)
     read -r COORDINATE_DEG COORDINATE_KEYWORD UNROUNDED_DEG <<< "$COORDINATE_DEG_AND_KEYWORD"
     echo "Field $COORDINATE during imaging: $COORDINATE_DEG deg (FITS keyword $COORDINATE_KEYWORD)  $(basename "$IMAGE_TO_CHECK")" | tee -a transient_factory_test31.txt
     if [ "$COORDINATE_KEYWORD" = CENTALT ];then
      SECOND_EPOCH_CENTER_ALTITUDES[IMAGE_INDEX]="$UNROUNDED_DEG"
     fi
     ;;
   esac
  done
 done
 return 0
}

function choose_second_epoch_pair_for_passing_clouds_check {
 # Called when there are more than two second-epoch images, after the
 # preliminary VaST run has picked the pair with the best seeing
 # (SECOND_EPOCH__FIRST_IMAGE and SECOND_EPOCH__SECOND_IMAGE) and before that
 # pair is written to the log. If the SD ratio of the pair fails the soft
 # passing-clouds limit (the hard one when there is no soft limit), another
 # pair of the images that passed the preliminary run may replace it: the pair
 # with the best seeing (smallest sum of the two aperture sizes, the later pair
 # on a tie) among those under the soft limit or, when the best-seeing pair
 # also fails the hard limit, among those under the hard limit. A replacement
 # pair has to pass the checks the chosen pair goes through below: the
 # elongation (tracking error) check on both images, the bright background
 # checks on the first image, the hard SD ratio limit and, if
 # FILTER_BAD_IMG__MAX_FWHM_PIX is set, the FWHM limit on both images (measured
 # here on the preliminary-run catalogs, which come from the same bright-star
 # SExtractor settings as the catalogs that limit is checked on after the main
 # VaST run). Without one, the best-seeing pair is kept and the checks below
 # treat it as before. Nothing changes either when those checks would not run
 # (no measurable mean value of the reference image or of the first image).
 # Formerly a field was rejected whenever the best-seeing pair failed the hard
 # limit, even if another pair of its images was fine: thin clouds over one
 # image, an aircraft trail or a pointing jump between two images was enough.
 # Set DISABLE_SECOND_EPOCH_PAIR_FALLBACK=yes to always keep the best-seeing pair.
 # The SECOND_EPOCH__FIRST_IMAGE= and SECOND_EPOCH__SECOND_IMAGE= lines are
 # written after this choice, so they name the pair that is actually used:
 # the unmw summary takes the FWHM column from the first such lines.
 local SECOND_EPOCH_IMAGE_TABLE
 local IMAGE_AP
 local IMAGE_JD
 local IMAGE_PATH
 local IMAGE_STATS
 local IMAGE_MEAN
 local IMAGE_SD
 local IMAGE_CATALOG
 local IMAGE_ELONGATION
 local IMAGE_FWHM
 local REFERENCE_IMAGE_MEAN_FOR_PAIR_CHOICE
 local MAX_MEAN_RATIO_FOR_PAIR_CHOICE
 local PAIR_CHOICE
 local PAIR_CHOICE_ACTION
 local BEST_SEEING_PAIR_SD_RATIO
 local FAILED_LIMIT
 local SD_RATIO_LIMITS
 local NEW_PAIR_SD_RATIO
 local NEW_FIRST_IMAGE
 local NEW_SECOND_IMAGE
 if [ "$DISABLE_SECOND_EPOCH_PAIR_FALLBACK" = "yes" ];then
  return 0
 fi
 # The passing-clouds checks run only when MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO is set
 if [ -z "$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS" ] || [ -z "$MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO" ];then
  return 0
 fi
 if [ ! -s vast_image_details.log ] || [ -z "$SECOND_EPOCH__FIRST_IMAGE" ] || [ -z "$SECOND_EPOCH__SECOND_IMAGE" ] || [ -z "$REFERENCE_EPOCH__FIRST_IMAGE" ];then
  return 0
 fi
 # The bright background and passing-clouds checks below are all skipped when
 # the mean value of the reference image cannot be measured
 REFERENCE_IMAGE_MEAN_FOR_PAIR_CHOICE=$(util/imstat_vast_fast "$REFERENCE_EPOCH__FIRST_IMAGE" 2> /dev/null | grep ' MEAN= ' | awk '{print $2}')
 if [ -z "$REFERENCE_IMAGE_MEAN_FOR_PAIR_CHOICE" ];then
  return 0
 fi
 MAX_MEAN_RATIO_FOR_PAIR_CHOICE="$MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO"
 if [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "yes" ];then
  MAX_MEAN_RATIO_FOR_PAIR_CHOICE=""
 fi
 # One line per image that passed the preliminary run, with the same selection
 # as above: aperture JD mean SD elongation FWHM image ('-' for what could not
 # be measured; the FWHM only when FILTER_BAD_IMG__MAX_FWHM_PIX is set)
 SECOND_EPOCH_IMAGE_TABLE=$(grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' vast_image_details.log | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print $9, $7, $17}' | while read -r IMAGE_AP IMAGE_JD IMAGE_PATH ;do
  IMAGE_STATS=$(util/imstat_vast_fast "$IMAGE_PATH" 2> /dev/null)
  IMAGE_MEAN=$(echo "$IMAGE_STATS" | grep ' MEAN= ' | awk '{print $2}')
  IMAGE_SD=$(echo "$IMAGE_STATS" | grep ' SD= ' | awk '{print $2}')
  # median (A-B) of the sources in the preliminary-run catalog, as in the
  # elongation check below, and the median FWHM of its isolated stars, as in
  # the FWHM check after the main VaST run
  IMAGE_ELONGATION=""
  IMAGE_FWHM=""
  IMAGE_CATALOG=$(grep -F "$IMAGE_PATH" vast_images_catalogs.log 2> /dev/null | awk '{print $1}' | head -n1)
  if [ -n "$IMAGE_CATALOG" ] && [ -s "$IMAGE_CATALOG" ];then
   IMAGE_ELONGATION=$(awk '{print $18-$20}' "$IMAGE_CATALOG" | util/colstat 2> /dev/null | grep 'MEDIAN=' | awk '{printf "%.2f", $2}')
   if [ -n "$FILTER_BAD_IMG__MAX_FWHM_PIX" ];then
    IMAGE_FWHM=$(awk '{if( $22 < 2 && $23 > 0 ) print $23}' "$IMAGE_CATALOG" | util/colstat 2>&1 | grep ' MEDIAN= ' | awk '{printf "%.1f", $2}')
   fi
  fi
  echo "$IMAGE_AP $IMAGE_JD ${IMAGE_MEAN:--} ${IMAGE_SD:--} ${IMAGE_ELONGATION:--} ${IMAGE_FWHM:--} $IMAGE_PATH"
 done)
 # Prints nothing when the best-seeing pair passes, else
 # 'keep <SD ratio of the best-seeing pair> <soft|hard: the limit it fails>' or
 # 'switch <SD ratio of the best-seeing pair> <SD ratio of the new pair> <first image> <second image>'
 PAIR_CHOICE=$(echo "$SECOND_EPOCH_IMAGE_TABLE" | awk -v first="$SECOND_EPOCH__FIRST_IMAGE" -v second="$SECOND_EPOCH__SECOND_IMAGE" -v hard="$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS" -v soft="$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT" -v max_elongation="$FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX" -v max_fwhm="$FILTER_BAD_IMG__MAX_FWHM_PIX" -v max_mean="$MAX_NEW_IMG_MEAN_VALUE" -v max_mean_ratio="$MAX_MEAN_RATIO_FOR_PAIR_CHOICE" -v ref_mean="$REFERENCE_IMAGE_MEAN_FOR_PAIR_CHOICE" '
# |SD(i1) - SD(i2)| / SD(i2) as the passing-clouds check computes it, -1 if undefined
function sd_ratio(i1, i2) {
 if ( sd[i1] == "-" || sd[i2] == "-" || sd[i2] + 0 == 0 ) return -1
 return ( sd[i1] + 0 > sd[i2] + 0 ? sd[i1] - sd[i2] : sd[i2] - sd[i1] ) / sd[i2]
}
NF >= 7 {
 n++
 ap[n] = $1; jd[n] = $2; mean[n] = $3; sd[n] = $4; elongation[n] = $5; fwhm[n] = $6; image[n] = $7
 if ( $7 == first ) best_seeing_first = n
 if ( $7 == second ) best_seeing_second = n
}
END {
 if ( best_seeing_first == "" || best_seeing_second == "" ) exit
 # without the mean value of the first image the checks below are skipped
 if ( mean[best_seeing_first] == "-" ) exit
 r0 = sd_ratio(best_seeing_first, best_seeing_second)
 # an undefined ratio is skipped by the check below as well
 if ( r0 < 0 ) exit
 hard_limit = hard + 0
 have_soft_limit = ( soft != "" )
 soft_limit = soft + 0
 if ( r0 < ( have_soft_limit ? soft_limit : hard_limit ) ) exit
 found = 0
 for ( i = 1; i <= n; i++ ) {
  for ( j = i + 1; j <= n; j++ ) {
   if ( ( i == best_seeing_first && j == best_seeing_second ) || ( i == best_seeing_second && j == best_seeing_first ) ) continue
   # the image with the better seeing first, the earlier one on a tie
   a = i; b = j
   if ( ap[j] + 0 < ap[i] + 0 || ( ap[j] + 0 == ap[i] + 0 && jd[j] + 0 < jd[i] + 0 ) ) { a = j; b = i }
   if ( mean[a] == "-" || elongation[a] == "-" || elongation[b] == "-" ) continue
   if ( max_elongation != "" && ( elongation[a] + 0 > max_elongation + 0 || elongation[b] + 0 > max_elongation + 0 ) ) continue
   # an unmeasured FWHM is not checked after the main VaST run either
   if ( max_fwhm != "" && ( ( fwhm[a] != "-" && fwhm[a] + 0 > max_fwhm + 0 ) || ( fwhm[b] != "-" && fwhm[b] + 0 > max_fwhm + 0 ) ) ) continue
   if ( max_mean != "" && mean[a] + 0 > max_mean + 0 ) continue
   if ( max_mean_ratio != "" && mean[a] + 0 > max_mean_ratio * ref_mean ) continue
   r = sd_ratio(a, b)
   if ( r < 0 || r >= hard_limit ) continue
   tier = ( have_soft_limit && r < soft_limit ) ? 0 : 1
   # rounded, so that equal sums of the 0.1 pix aperture sizes compare equal
   sum_ap = sprintf("%.2f", ap[a] + ap[b]) + 0
   sum_jd = jd[a] + jd[b]
   if ( found == 0 || tier < best_tier || ( tier == best_tier && ( sum_ap < best_sum_ap || ( sum_ap == best_sum_ap && sum_jd > best_sum_jd ) ) ) ) {
    found = 1; best_tier = tier; best_sum_ap = sum_ap; best_sum_jd = sum_jd; best_a = a; best_b = b; best_r = r
   }
  }
 }
 # A pair over the soft limit replaces the best-seeing one only if that one fails the hard limit
 if ( found == 0 || ( best_tier == 1 && r0 < hard_limit ) ) {
  printf "keep %.3f %s\n", r0, ( r0 < hard_limit ? "soft" : "hard" )
  exit
 }
 printf "switch %.3f %.3f %s %s\n", r0, best_r, image[best_a], image[best_b]
}')
 if [ -z "$PAIR_CHOICE" ];then
  return 0
 fi
 PAIR_CHOICE_ACTION=$(echo "$PAIR_CHOICE" | awk '{print $1}')
 BEST_SEEING_PAIR_SD_RATIO=$(echo "$PAIR_CHOICE" | awk '{print $2}')
 if [ "$PAIR_CHOICE_ACTION" = "switch" ];then
  NEW_PAIR_SD_RATIO=$(echo "$PAIR_CHOICE" | awk '{print $3}')
  NEW_FIRST_IMAGE=$(echo "$PAIR_CHOICE" | awk '{print $4}')
  NEW_SECOND_IMAGE=$(echo "$PAIR_CHOICE" | awk '{print $5}')
  if [ -z "$NEW_FIRST_IMAGE" ] || [ -z "$NEW_SECOND_IMAGE" ];then
   return 0
  fi
  if [ -n "$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT" ];then
   SD_RATIO_LIMITS="soft threshold=$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT hard threshold=$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS"
  else
   SD_RATIO_LIMITS="hard threshold=$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS"
  fi
  # No 'ERROR' in this line: the unmw summary marks every field whose log has one as failed
  echo "WARNING: passing clouds on the second-epoch images with the best seeing $(basename "$SECOND_EPOCH__FIRST_IMAGE") $(basename "$SECOND_EPOCH__SECOND_IMAGE") (SD ratio=$BEST_SEEING_PAIR_SD_RATIO $SD_RATIO_LIMITS), using $(basename "$NEW_FIRST_IMAGE") $(basename "$NEW_SECOND_IMAGE") (SD ratio=$NEW_PAIR_SD_RATIO) instead" | tee -a transient_factory_test31.txt
  SECOND_EPOCH__FIRST_IMAGE="$NEW_FIRST_IMAGE"
  SECOND_EPOCH__SECOND_IMAGE="$NEW_SECOND_IMAGE"
  return 0
 fi
 FAILED_LIMIT=$(echo "$PAIR_CHOICE" | awk '{print $3}')
 echo "INFO: keeping the second-epoch images with the best seeing (SD ratio=$BEST_SEEING_PAIR_SD_RATIO): no other pair of them passes the $FAILED_LIMIT passing-clouds limit" | tee -a transient_factory_test31.txt
 return 0
}

function report_pointing_of_unmatched_second_epoch_image {
 # When VaST cannot match the second-epoch images to the reference image,
 # blind plate solve one second-epoch image and compare its center with the
 # reference image center. A successful solve with a large offset means a
 # telescope pointing problem, while a failed solve points to clouds or very
 # bad focus. The 'Angular distance between the image centers' line is picked
 # up by the unmw summary page generator for the pointing offset column.
 local UNMATCHED_WCS_IMAGE_NAME
 local FOV_SCRIPT_OUTPUT
 local UNMATCHED_IMAGE_CENTER
 local UNMATCHED_IMAGE_FOV_ARCMIN
 local REFERENCE_IMAGE_CENTER
 local UNMATCHED_IMAGE_OFFSET_DEG
 local POINTING_DIAG_LIMIT_DEG
 # The blind plate solve is slow - run this diagnostic only once per field,
 # not once per SExtractor config file
 if [ "$POINTING_CHECK_FOR_UNMATCHED_FIELD_DONE" = "yes" ];then
  return 0
 fi
 POINTING_CHECK_FOR_UNMATCHED_FIELD_DONE="yes"
 if [ -z "$SECOND_EPOCH__FIRST_IMAGE" ] || [ ! -s "$SECOND_EPOCH__FIRST_IMAGE" ];then
  return 0
 fi
 echo "Blind plate solve of the unmatched second-epoch image $(basename "$SECOND_EPOCH__FIRST_IMAGE") to check the telescope pointing" | tee -a transient_factory_test31.txt
 util/wcs_image_calibration.sh "$SECOND_EPOCH__FIRST_IMAGE" >> transient_factory_test31.txt 2>&1
 UNMATCHED_WCS_IMAGE_NAME=wcs_"$(basename "$SECOND_EPOCH__FIRST_IMAGE")"
 # make sure we do not have wcs_wcs_
 UNMATCHED_WCS_IMAGE_NAME="${UNMATCHED_WCS_IMAGE_NAME/wcs_wcs_/wcs_}"
 UNMATCHED_WCS_IMAGE_NAME="${UNMATCHED_WCS_IMAGE_NAME/.fz/}"
 if [ ! -s "$UNMATCHED_WCS_IMAGE_NAME" ];then
  echo "The blind plate solve of the second-epoch image failed - cannot check the telescope pointing (clouds? very bad focus?)" | tee -a transient_factory_test31.txt
  return 0
 fi
 FOV_SCRIPT_OUTPUT=$(util/fov_of_wcs_calibrated_image.sh "$UNMATCHED_WCS_IMAGE_NAME" 2>/dev/null)
 UNMATCHED_IMAGE_CENTER=$(echo "$FOV_SCRIPT_OUTPUT" | grep 'Image center:' | awk '{print $3" "$4}')
 UNMATCHED_IMAGE_FOV_ARCMIN=$(echo "$FOV_SCRIPT_OUTPUT" | grep 'Image size:' | awk '{print $3}' | awk -F"'" '{print $1}')
 # The reference image is not plate-solved by the pipeline at this point,
 # but the reference images normally carry a WCS solution in their headers
 REFERENCE_IMAGE_CENTER=$(util/fov_of_wcs_calibrated_image.sh "$REFERENCE_EPOCH__FIRST_IMAGE" 2>/dev/null | grep 'Image center:' | awk '{print $3" "$4}')
 if [ -z "$UNMATCHED_IMAGE_CENTER" ] || [ -z "$REFERENCE_IMAGE_CENTER" ];then
  echo "Cannot determine the reference and second-epoch image centers for the pointing check" | tee -a transient_factory_test31.txt
  return 0
 fi
 UNMATCHED_IMAGE_OFFSET_DEG=$(lib/put_two_sources_in_one_field $REFERENCE_IMAGE_CENTER $UNMATCHED_IMAGE_CENTER 2>/dev/null | grep 'Angular distance' | awk '{printf "%.4f", $5}')
 if [ -z "$UNMATCHED_IMAGE_OFFSET_DEG" ];then
  echo "Cannot compute the angular distance between the reference and second-epoch image centers for the pointing check" | tee -a transient_factory_test31.txt
  return 0
 fi
 echo "###################################
# Check the image center offset between the reference and the blindly solved unmatched second-epoch image (pointing accuracy)
Reference image center $REFERENCE_IMAGE_CENTER
Second-epoch image center $UNMATCHED_IMAGE_CENTER
Angular distance between the image centers $UNMATCHED_IMAGE_OFFSET_DEG deg.
###################################" | tee -a transient_factory_test31.txt
 # Same hard limit formula as the pointing accuracy check in the normal processing path
 POINTING_DIAG_LIMIT_DEG="$POINTING_ACCURACY_LIMIT_DEG_HARD"
 if [ -z "$POINTING_DIAG_LIMIT_DEG" ];then
  POINTING_DIAG_LIMIT_DEG=$(echo "$UNMATCHED_IMAGE_FOV_ARCMIN" | awk '{val = $1/466.5*1.0; if (val < 0.2) val = 0.2; else if (val > 1.0) val = 1.0; printf "%.2f", val}')
 fi
 if [ -z "$POINTING_DIAG_LIMIT_DEG" ];then
  POINTING_DIAG_LIMIT_DEG=1.0
 fi
 if awk -v x="$UNMATCHED_IMAGE_OFFSET_DEG" -v y="$POINTING_DIAG_LIMIT_DEG" 'BEGIN {exit !(x>y)}'; then
  echo "ERROR: the blindly solved second-epoch image is pointed $UNMATCHED_IMAGE_OFFSET_DEG deg. away from the reference image center of the field $FIELD - telescope pointing problem?" | tee -a transient_factory_test31.txt
  echo "ERROR: the blindly solved second-epoch image is pointed $UNMATCHED_IMAGE_OFFSET_DEG deg. away from the reference image center of the field $FIELD - telescope pointing problem?" >> transient_factory.log
 else
  echo "The second-epoch image center is consistent with the reference image center (offset $UNMATCHED_IMAGE_OFFSET_DEG deg.) - the star matching failure is probably not a pointing problem" | tee -a transient_factory_test31.txt
 fi
 return 0
}

function record_timing {
 local SECTION_NAME="$1"
 local START_TIME="$2"
 local END_TIME
 END_TIME=$(date +%s)
 local ELAPSED_SEC=$((END_TIME - START_TIME))
 local ELAPSED_MIN
 ELAPSED_MIN=$(echo "$ELAPSED_SEC" | awk '{printf "%.2f", $1/60.0}')
 echo "$SECTION_NAME: ${ELAPSED_SEC}s (${ELAPSED_MIN} min)" >> "$PROFILING_LOG"
}

# Compute MD5 checksum of a file, portable across Linux (md5sum), macOS/FreeBSD (md5 -r).
# Returns empty string if no md5 tool is available, which signals the caller to disable caching.
function compute_md5_of_file {
 if command -v md5sum > /dev/null 2>&1 ; then
  md5sum "$1" | awk '{print $1}'
 elif command -v md5 > /dev/null 2>&1 ; then
  md5 -r "$1" | awk '{print $1}'
 else
  echo ""
 fi
}

# Bare basename of an input image as printed by util/solve_plate_with_UCAC5
# in its "WCS_QUALITY_DIAG: file=..." line. The script invokes the solver
# with the original (un-prefixed) image path (see the parallel solver loop
# below), so the DIAG file= field is just basename("$i"). No wcs_ prefix
# and no .fz stripping -- whatever path went in is what the DIAG line shows.
function image_basename_for_wcs_quality_diag {
 basename "$1"
}

# Extract one numeric field from the most recent WCS_QUALITY_DIAG line for the
# given image basename in transient_factory_test31.txt. Echoes the value, or
# empty string if the field is absent or NaN.
function extract_wcs_quality_field {
 awk -v img="$1" -v fld="$2" '
  $0 ~ ("WCS_QUALITY_DIAG: file=" img " ") {
   for ( i= 1; i <= NF; i++ ) {
    if ( substr( $i, 1, length(fld) + 1 ) == ( fld "=" ) ) {
     last_val= substr( $i, length(fld) + 2 )
    }
   }
  }
  END { if ( last_val != "" && last_val != "NaN" ) print last_val }
 ' transient_factory_test31.txt
}

# Compare only the two new images' astrometric-star counts in detector
# quadrants, ignoring residual values and the small inter-image shift.
# Change is 100 * abs(N2 - N1) / max(N1, N2), with no total-count scaling.
# Run on the bright-star pass, AFTER the WCS retries, so that the counts being
# compared belong to the plate solutions the run actually keeps.
# Report it through both factory logs, but never abort processing.
#
# On the causes, in the order the archive says they occur: a bad plate solution
# on one of the two images censors its catalog cross-match unevenly and is by
# far the commonest explanation; a large inter-image offset moves stars across a
# quadrant boundary, which this check ignores by construction; a transparency
# change (clouds) would do it too, but in the 31 occurrences between 2026-09-11
# and 2026-09-13 not one coincided with VaST's own bad-image detector flagging
# anything, so it is listed last rather than first.
function report_new_image_quadrant_count_changes {
 # Disabled by default: a large pointing shift between the two new images
 # can move stars across quadrant boundaries and mimic a cloud-related change.
 # Enable only for the two NMW-TTU cameras, whose good pointing keeps the
 # intended inter-image shifts small enough for this unaligned count check.
 case "${CAMERA_SETTINGS:-}" in
  TTUQ1b1x1|TTUQ2b1x1) ;;
  *) return 0 ;;
 esac

 local new1="$1" new2="$2"
 awk -v new1="$new1" -v new2="$new2" '
  $1 == "WCS_QUALITY_DIAG:" && ($2 == "file=" new1 || $2 == "file=" new2) {
   image= ($2 == "file=" new1) ? 1 : 2
   # Use only the latest diagnostic for each image; do not retain fields
   # from an older line if the latest line is incomplete.
   for (q=1; q<=4; q++) counts[image,q]=""
   for (i=3; i<=NF; i++) {
    if ($i ~ /^n_q[1-4]=[0-9]+$/) {
     split($i, field, "=")
     q=substr(field[1], 4)+0
     counts[image,q]=field[2]
    }
   }
  }
  END {
   for (q=1; q<=4; q++) {
    if (counts[1,q] == "" || counts[2,q] == "") {
     printf "INFO: astrometric-star count comparison unavailable for q%d (%s vs %s)\n", q, new1, new2
     continue
    }
    a=counts[1,q]+0; b=counts[2,q]+0
    largest=(a>b ? a : b)
    difference=(a>b ? a-b : b-a)
    # Compare before rounding; exactly 20 percent is not a large change.
    # Both zero means no change; zero versus nonzero means 100 percent.
    if (largest>0 && 100*difference>20*largest) {
     printf "ERROR: large change in astrometric-star counts between the two new images (q%d: %d -> %d, %.3f%% > 20%%; %s vs %s) - usually a bad plate solution on one of them, sometimes stars crossing a quadrant boundary when the two images are widely offset, rarely a transparency change; continuing processing\n", q, a, b, 100*difference/largest, new1, new2
    }
   }
  }
 ' transient_factory_test31.txt | tee -a transient_factory_test31.txt transient_factory.log
 return 0
}

# Absolute check of a new image's final plate solution, made after the
# WCS-quality retries: a worst quadrant whose sigma exceeds the limit (one
# pixel at the call site) means positions there are off by more than the soft
# astrometric limit, whatever the reference images or the sibling frame look
# like. The count comparison above cannot see a run in which BOTH new images
# are solved equally badly, because it compares the two images with each
# other: on Her-09-Q1b1x1 2026-10-08 both frames had two quadrants about 27
# arcsec off, and the only ERRORs the run raised came from the retry keeping a
# worse re-solve of one frame, which changed its counts; once the retry stops
# doing that, nothing else flags the run. In the 2026-09..10 NMW-TexasTech
# archive a new image ended with a worst quadrant above one pixel in 16 runs,
# all of them frames that had been retried, and 11 of those runs raised an
# ERROR for another reason anyway. Limited to the two NMW-TTU cameras, the only
# ones it was calibrated on, as the quadrant-count check is.
# Args: 1=diag basename  2=human label  3=limit in arcsec
function report_new_image_bad_worst_quadrant {
 case "${CAMERA_SETTINGS:-}" in
  TTUQ1b1x1|TTUQ2b1x1) ;;
  *) return 0 ;;
 esac
 local diag_basename="$1" image_label="$2" limit_arcsec="$3"
 local sigma ratio
 sigma=$(extract_wcs_quality_field "$diag_basename" "sigma_overall_arcsec")
 ratio=$(extract_wcs_quality_field "$diag_basename" "worst_quadrant_to_overall_ratio")
 awk -v s="$sigma" -v r="$ratio" -v t="$limit_arcsec" -v img="$diag_basename" -v lab="$image_label" '
  BEGIN {
   # NaN or a missing value means there is nothing to judge
   if (s !~ /^[0-9]+([.][0-9]*)?$/ || r !~ /^[0-9]+([.][0-9]*)?$/ || t !~ /^[0-9]+([.][0-9]*)?$/) { exit }
   if (t+0 > 0 && (s+0)*(r+0) > t+0) {
    printf "ERROR: bad plate solution of the %s (%s): the sigma of its worst quadrant is %.2f arcsec (overall sigma %s arcsec, ratio %s), above the %.2f arcsec (one pixel) limit - positions in that part of the image are unreliable\n", lab, img, (s+0)*(r+0), s, r, t+0
   }
  }' | tee -a transient_factory_test31.txt transient_factory.log
 return 0
}

# Average two numeric values; if only one is present, return it; if both empty,
# return empty. Used to combine the two reference-image diagnostics.
function average_two_numbers {
 if [ -n "$1" ] && [ -n "$2" ]; then
  awk -v a="$1" -v b="$2" 'BEGIN { print (a + b) / 2.0 }'
 elif [ -n "$1" ]; then
  echo "$1"
 elif [ -n "$2" ]; then
  echo "$2"
 fi
}

# Compare a new-image WCS quality metric to the reference-image average; emit
# WARNING (which the _summary page picks up via the existing log machinery) if
# the new value exceeds the reference value by more than the configured ratio.
# Args: label new_value ref_value metric_name
function warn_if_wcs_quality_worse_than_reference {
 local label="$1" new_val="$2" ref_val="$3" metric="$4"
 local ratio
 if [ -z "$new_val" ] || [ -z "$ref_val" ]; then
  echo "INFO: WCS quality $metric not available for comparison ($label new=${new_val:-N/A} ref_avg=${ref_val:-N/A})" | tee -a transient_factory_test31.txt
  return
 fi
 if awk -v n="$new_val" -v r="$ref_val" -v t="$WCS_QUALITY_RATIO_THRESHOLD" \
        'BEGIN { exit !(r > 0 && (n / r) > t) }' ; then
  ratio=$(awk -v n="$new_val" -v r="$ref_val" 'BEGIN { printf "%.2f", n / r }')
  echo "WARNING: $label has $metric=$new_val -- ${ratio}x the reference average ($ref_val); plate solution may be of low accuracy" | tee -a transient_factory_test31.txt
 fi
}

# A valid SIP polynomial can still be grossly wrong away from the index stars
# that verified it. Her-09-Q1 frame 0091 of 2026-10-12 reached this state after
# a successful star-list re-tweak; repeating it at order 2 was worse. Try a
# tightly hinted solve at order 3 before that fallback, but only for the two
# cameras and the one-pixel failure threshold already calibrated here.
# Args: original image, human label, one-pixel limit in arcsec, UCAC5 iterations.
# A safe skip/rejection returns 0. Only an incomplete rollback returns 1.
# WCS_SMALL_RADIUS_RETRY_KEPT distinguishes acceptance from a safe rejection.
function retry_wcs_with_small_radius {
 local image_path="$1" image_label="$2" pixel_limit="$3" plate_solve_iterations="$4"
 # identify.sh discovers these installations in a child process; its PATH
 # changes do not propagate back to the factory.
 local PATH="$PATH:/usr/local/astrometry/bin:/usr/share/astrometry/bin"
 local diag_basename wcs_basename original_diag original_header original_rejection
 local rejected_baseline field_size backup_dir f attempt_status verdict cache_temp restore_failed
 local products
 WCS_SMALL_RADIUS_RETRY_KEPT=0
 case "${CAMERA_SETTINGS:-}" in TTUQ1b1x1|TTUQ2b1x1) ;; *) return 0 ;; esac
 if [ "${VAST_SKIP_LOCAL_ASTROMETRY_REPAIR:-}" = 1 ] || [ "${VAST_SKIP_SMALL_RADIUS_RESOLVE:-}" = 1 ]; then
  return 0
 fi
 command -v solve-field >/dev/null 2>&1 || return 0
 diag_basename=$(image_basename_for_wcs_quality_diag "$image_path")
 wcs_basename="wcs_$(basename "$image_path")"
 wcs_basename="${wcs_basename/wcs_wcs_/wcs_}"
 wcs_basename="${wcs_basename/.fz/}"
 [ -s "$wcs_basename" ] && [ ! -L "$wcs_basename" ] || return 0
 original_diag=$(awk -v img="$diag_basename" '$1=="WCS_QUALITY_DIAG:" && $2==("file=" img) {line=$0} END {print line}' transient_factory_test31.txt)
 original_header=$(awk -v img="$diag_basename" '$1=="WCS_HEADER_DIAG:" && $2==("file=" img) {line=$0} END {print line}' transient_factory_test31.txt)
 original_rejection=$(awk -v img="$diag_basename" '$1=="SIP_REFIT_REJECTED:" && $2==("file=" img) {line=$0} END {print line}' transient_factory_test31.txt)
 rejected_baseline=$(echo "$original_rejection" | awk '{for(i=1;i<=NF;i++) if($i~/^worst_region_rms_kept=/) {sub(/^worst_region_rms_kept=/,"",$i); print $i}}')
 # Relative-to-reference warnings alone do not justify this extra solve. Both
 # the old sample and an absolute failure must be measurable before touching it.
 if ! echo "$original_diag" | awk -v limit="$pixel_limit" -v rejected="$rejected_baseline" '
   function number(x) {return x ~ /^[0-9]+([.][0-9]+)?$/}
   {for(i=1;i<=NF;i++) {split($i,p,"="); v[p[1]]=p[2]}}
   END {
    if(!number(limit) || limit+0<=0 || !number(v["sigma_overall_arcsec"]) || !number(v["worst_quadrant_to_overall_ratio"]) || v["N_match"] !~ /^[0-9]+$/ || v["N_match"]+0<=0) exit 1
    if(v["sigma_overall_arcsec"]+0<=0 || v["worst_quadrant_to_overall_ratio"]+0<=0) exit 1
    for(q=1;q<=4;q++) if(v["n_q" q] !~ /^[0-9]+$/) exit 1
    exit !(v["sigma_overall_arcsec"]*v["worst_quadrant_to_overall_ratio"]>limit || (number(rejected) && rejected+0>limit+0))
   }' ; then
  return 0
 fi
 field_size=$(util/fov_of_wcs_calibrated_image.sh "$wcs_basename" 2>/dev/null | awk '
   /^Image size:/ {gsub(/\047/,"",$3); if(split($3,s,"x")==2 && s[1]~/^[0-9]+([.][0-9]+)?$/ && s[2]~/^[0-9]+([.][0-9]+)?$/) print (s[1]>s[2] ? s[1] : s[2])/60}')
 awk -v size="$field_size" 'BEGIN {exit !(size+0>5)}' || return 0

 # Refuse shared/protected outputs. Snapshot every existing sidecar before
 # removing any of them; a failed copy must leave the original set untouched.
 products=("$wcs_basename")
 for f in "$wcs_basename".* ; do
  if [ -e "$f" ] || [ -L "$f" ]; then products+=("$f"); fi
 done
 for f in "${products[@]}" ; do
  if [ ! -f "$f" ] || [ -L "$f" ]; then
   echo "WCS_SMALL_RADIUS_RETRY: leaving protected output $f unchanged" | tee -a transient_factory_test31.txt
   return 0
  fi
 done
 if [ -e local_wcs_cache ] || [ -L local_wcs_cache ]; then
  if [ ! -d local_wcs_cache ] || [ -L local_wcs_cache ] || [ -L "local_wcs_cache/$wcs_basename" ] || { [ -e "local_wcs_cache/$wcs_basename" ] && [ ! -f "local_wcs_cache/$wcs_basename" ]; }; then
   echo "WCS_SMALL_RADIUS_RETRY: leaving protected local_wcs_cache unchanged" | tee -a transient_factory_test31.txt
   return 0
  fi
 fi
 backup_dir=$(mktemp -d wcs_small_radius_retry.XXXXXX) || return 0
 backup_dir=$(cd "$backup_dir" && pwd) || return 0
 for f in "${products[@]}" ; do
  if ! cp -p "$f" "$backup_dir/"; then
   echo "WCS_SMALL_RADIUS_RETRY: cannot back up $f; keeping the original solution" | tee -a transient_factory_test31.txt
   rm -rf "$backup_dir"
   return 0
  fi
 done
 echo "WCS_SMALL_RADIUS_RETRY: $image_label ($diag_basename) has bad absolute astrometry; trying a bounded small-radius solve with --tweak-order 3" | tee -a transient_factory_test31.txt
 attempt_status=1
 if rm -f "${products[@]}"; then
  attempt_status=0
  VAST_ASTROMETRY_SMALL_RADIUS_SEED="$backup_dir/$wcs_basename" VAST_TWEAK_ORDER=3 util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations "$plate_solve_iterations" "$image_path" > "$backup_dir/attempt.log" 2>&1 || attempt_status=$?
 else
  echo "Could not remove the backed-up WCS products" > "$backup_dir/attempt.log"
 fi
 cat "$backup_dir/attempt.log" >> transient_factory_test31.txt || attempt_status=1
 verdict=solver_failed
 if [ "$attempt_status" -eq 0 ]; then
  verdict=$(awk -v img="$diag_basename" -v old="$original_diag" -v limit="$pixel_limit" '
    function number(x) {return x ~ /^[0-9]+([.][0-9]+)?$/}
    function integer(x) {return x ~ /^[0-9]+$/}
    BEGIN {n=split(old,a," "); for(i=1;i<=n;i++) {split(a[i],p,"="); previous[p[1]]=p[2]}}
    $1=="WCS_QUALITY_DIAG:" && $2==("file=" img) {
     for(key in current) delete current[key]
     for(i=1;i<=NF;i++) {split($i,p,"="); current[p[1]]=p[2]} quality=1
    }
    $1=="WCS_HEADER_DIAG:" && $2==("file=" img) {
     for(key in header) delete header[key]
     for(i=1;i<=NF;i++) {split($i,p,"="); header[p[1]]=p[2]} saved=1
    }
    END {
     s=current["sigma_overall_arcsec"]; r=current["worst_quadrant_to_overall_ratio"]
     if(!quality || !saved || !number(s) || !number(r) || s+0<=0 || r+0<=0) {print "missing_or_invalid_diagnostic"; exit}
     if(s*r>=previous["sigma_overall_arcsec"]*previous["worst_quadrant_to_overall_ratio"] || s*r>limit) {print "worst_quadrant_not_repaired"; exit}
     n=current["N_match"]
     if(!integer(n) || n+0<=0 || n<0.5*previous["N_match"]) {print "lost_matches"; exit}
     if(header["selection"]!="current_pairs" || !integer(header["N_selected"]) || !integer(header["N_valid"]) || header["N_selected"]+0!=n+0 || header["N_valid"]+0!=n+0) {print "incomplete_header_diagnostic"; exit}
     if(!number(header["p95_sep_arcsec"]) || header["p95_sep_arcsec"]+0>limit+0) {print "saved_header_inaccurate"; exit}
     if(header["occupied_cells_4x4"]!="16/16") {print "lost_spatial_coverage"; exit}
     total=0
     for(q=1;q<=4;q++) {
      count=current["n_q" q]; scatter=current["sigma_q" q "_arcsec"]
      if(!integer(count) || count<0.7*previous["n_q" q] || count<n/16 || !integer(header["n_q" q]) || header["n_q" q]+0!=count+0) {print "lost_quadrant_coverage"; exit}
      if(!number(scatter) || scatter+0>limit+0) {print "bad_quadrant_scatter"; exit}
      total+=count
     }
     if(total!=n+0) {print "inconsistent_match_counts"; exit}
     print "keep"
    }' "$backup_dir/attempt.log")
 fi
 if [ "$verdict" = keep ]; then
  for f in "$wcs_basename" "$wcs_basename.wcscat" "$wcs_basename.wcscat.ucac5"; do
   if [ ! -s "$f" ] || [ ! -f "$f" ] || [ -L "$f" ]; then verdict=missing_or_protected_output; fi
  done
  for f in "$wcs_basename".* ; do
   if [ -L "$f" ] || { [ -e "$f" ] && [ ! -f "$f" ]; }; then verdict=protected_sidecar; fi
  done
 fi
 # Stage the cache replacement in its own directory and rename it only after
 # every quality check passed. A copy/rename failure leaves the old cache intact
 # and rejects the candidate, so the next extraction pass cannot resurrect it.
 if [ "$verdict" = keep ] && [ -d local_wcs_cache ]; then
  cache_temp=$(mktemp local_wcs_cache/.wcs_small_radius_retry.XXXXXX) || cache_temp=""
  if [ -z "$cache_temp" ]; then
   verdict=cache_update_failed
  elif ! cp -p "$wcs_basename" "$cache_temp" || ! mv -f "$cache_temp" "local_wcs_cache/$wcs_basename"; then
   rm -f "$cache_temp"
   verdict=cache_update_failed
  fi
 fi
 if [ "$verdict" = keep ]; then
  WCS_SMALL_RADIUS_RETRY_KEPT=1
  echo "WCS_SMALL_RADIUS_RETRY: keeping small-radius result for $image_label ($diag_basename); accurate saved header and full-frame coverage verified" | tee -a transient_factory_test31.txt
  rm -rf "$backup_dir"
  return 0
 fi

 echo "WCS_SMALL_RADIUS_RETRY: rejecting candidate for $image_label ($diag_basename): $verdict; restoring the original solution" | tee -a transient_factory_test31.txt
 restore_failed=0
 # Delete new-only sidecars too. Do not recursively remove an unexpected
 # directory: retain the backup and stop processing if restoration is unsafe.
 for f in "$wcs_basename" "$wcs_basename".* ; do
  if [ -d "$f" ] && [ ! -L "$f" ]; then
   restore_failed=1
  elif ! rm -f "$f"; then
   restore_failed=1
  fi
 done
 for f in "${products[@]}" ; do
  if [ -e "$f" ] || [ -L "$f" ] || ! cp -p "$backup_dir/$f" "$f"; then restore_failed=1; fi
 done
 if [ "$restore_failed" -ne 0 ]; then
  echo "ERROR: WCS_SMALL_RADIUS_RETRY: rollback failed for $diag_basename; original files retained in $backup_dir" | tee -a transient_factory_test31.txt transient_factory.log
  return 1
 fi
 # Both machine-readable diagnostics must describe the restored header. Clear
 # a candidate-only rejection baseline as well, rather than leaving it current.
 [ -n "$original_header" ] || original_header="WCS_HEADER_DIAG: file=$diag_basename selection=current_pairs status=unavailable"
 [ -n "$original_rejection" ] || original_rejection="SIP_REFIT_REJECTED: file=$diag_basename worst_region_rms_kept=NaN status=not_reported_for_restored_wcs"
 if ! printf '%s\n%s\n%s\n' "$original_rejection" "$original_diag" "$original_header" >> transient_factory_test31.txt; then
  echo "ERROR: WCS_SMALL_RADIUS_RETRY: cannot restore diagnostics; original files retained in $backup_dir" >&2
  return 1
 fi
 rm -rf "$backup_dir"
 return 0
}

###################################
# WCS-quality retry helper.
#
# When the initial solve_plate_with_UCAC5 run on a new image yields a
# pre-local-correction sigma or worst-quadrant-to-overall ratio more than
# WCS_QUALITY_RATIO_THRESHOLD x the reference-image average, this function
# first tries bounded small-radius recovery for an absolute TTU failure.
# If that candidate is not accepted, it re-runs the plate-solve for that
# one new image with VAST_TWEAK_ORDER=2, retaining the historical fallback.
# The default order 3 is fine for fields with real distortion but
# over-fits on fields whose underlying optics has very little distortion
# (e.g., wide-field DSLR lenses); the lower order collapses the SIP fit
# back to near-zero and recovers a uniform residual coverage. The order-2 retry
# keeps the new WCS only if its sigma*ratio scalar improves on the
# original; otherwise the order-3 WCS is restored from a per-image backup.
# Reference images are not retried.
#
# Args: 1=image path  2=human label  3=current_sigma  4=current_ratio
#       5=ref_sigma_avg  6=ref_ratio_avg  7=threshold
#       8=UCAC5_PLATESOLVE_ITERATIONS to pass to solve_plate_with_UCAC5
###################################
function retry_wcs_with_lower_tweak_order {
 local image_path="$1"
 local image_label="$2"
 local current_sigma="$3"
 local current_ratio="$4"
 local ref_sigma_avg="$5"
 local ref_ratio_avg="$6"
 local threshold="$7"
 local plate_solve_iterations="$8"
 # Both optional, and referenced with :- so that a caller passing only the first
 # eight arguments keeps the original behaviour instead of tripping set -u.
 local sigma_floor_arcsec="${9:-}"
 local bad_refit_baseline_arcsec="${10:-}"

 local diag_basename
 diag_basename=$(image_basename_for_wcs_quality_diag "$image_path")

 # Decide whether to retry. Either metric exceeding the threshold triggers.
 #
 # Both tests are RATIOS to the reference average, which on a night with
 # unusually sharp reference images makes an entirely ordinary new-image
 # solution look bad: with both references at 0.28 arcsec, a 0.98 arcsec
 # solution is "3.5x worse" and gets re-solved for nothing. sigma_floor_arcsec
 # is the absolute residual below which the overall sigma is simply not a cause
 # for concern, whatever the ratio to the reference says.
 #
 # The floor is applied to the OVERALL-SIGMA test only, never to the
 # worst-quadrant test, and that distinction is the whole point. A SIP fit that
 # diverges in one corner barely moves the overall sigma while the quadrant
 # ratio explodes, and those are the retries most worth making: on 2026-09-13
 # one image with sigma 1.198 but ratio 12.595 was repaired to 0.391/1.103, and
 # another with sigma 0.691 and ratio 4.424 (a worst quadrant of 3.06 arcsec,
 # with only 10 matched stars) was retried too - its re-solve lowered that
 # quadrant to 2.64 arcsec while the other three got 27-36% worse. A floor on
 # sigma alone would have thrown away both retries in order to save the four
 # pointless re-solves it was written to prevent.
 local trigger
 trigger=$(awk -v s="$current_sigma" -v r="$current_ratio" \
               -v rs="$ref_sigma_avg" -v rr="$ref_ratio_avg" \
               -v t="$threshold" -v f="$sigma_floor_arcsec" '
   BEGIN {
    bad_sigma= (s != "" && rs != "" && rs+0 > 0 && (s+0)/(rs+0) > t+0)
    bad_ratio= (r != "" && rr != "" && rr+0 > 0 && (r+0)/(rr+0) > t+0)
    sigma_inside_floor= (f != "" && f+0 > 0 && s != "" && s+0 > 0 && s+0 < f+0)
    if (bad_sigma && sigma_inside_floor) {
     bad_sigma= 0
     floor_suppressed_it= 1
    }
    if (bad_sigma || bad_ratio) { print "retry" }
    else if (floor_suppressed_it)  { print "floor" }
    else                           { print "no" }
   }')
 # Third trigger, independent of the two above and of the reference images
 # altogether: the plate solver itself refused to refit this image's SIP and
 # kept a solution that is bad in absolute terms. It prints SIP_REFIT_REJECTED
 # with the worst-region residual of the solution it kept; see the long comment
 # at that fprintf in src/solve_plate_with_UCAC5.c for why the refusal is a
 # symptom rather than a verdict. What it means in practice is that the catalog
 # cross-match went through a WCS too far off to pair stars correctly, so no
 # amount of refitting those pairs helps and only a fresh plate solve will do.
 #
 # This matters because the two tests above are relative: if the reference
 # images are themselves mediocre, a badly solved new image can sit inside
 # ${threshold}x of them and never be retried at all. On 2026-09-13 the four
 # frames whose rejected baseline was above one pixel were all repaired by a
 # retry, but each of them reached it through the ratio test by luck rather
 # than because anything had noticed what the solver was saying.
 if [ "$trigger" != "retry" ] && [ -n "$bad_refit_baseline_arcsec" ]; then
  local rejected_baseline_arcsec
  rejected_baseline_arcsec=$(awk -v img="$diag_basename" '
    $1 == "SIP_REFIT_REJECTED:" && $2 == ("file=" img) {
     for ( i= 3; i <= NF; i++ ) {
      if ( substr( $i, 1, 22 ) == "worst_region_rms_kept=" ) {
       last_value= substr( $i, 23 )
      }
     }
    }
    END { print last_value }' transient_factory_test31.txt)
  if [ -n "$rejected_baseline_arcsec" ]; then
   if awk -v v="$rejected_baseline_arcsec" -v t="$bad_refit_baseline_arcsec" 'BEGIN { exit !( t+0 > 0 && v+0 > t+0 ) }' ; then
    echo "WCS_QUALITY_RETRY: $image_label ($diag_basename) flagged by the plate solver: it refused the SIP refit and kept a solution whose worst region is $rejected_baseline_arcsec arcsec, above the $bad_refit_baseline_arcsec arcsec limit. The catalog cross-match was made through a WCS too far off to pair stars correctly, which only a fresh plate solve can fix." | tee -a transient_factory_test31.txt
    trigger="retry"
   fi
  fi
 fi

 if [ "$trigger" = "floor" ]; then
  echo "WCS_QUALITY_RETRY: not retrying $image_label ($diag_basename): sigma=$current_sigma arcsec is inside the $sigma_floor_arcsec arcsec floor, so exceeding ${threshold}x of the reference average sigma is not worth a re-solve; the worst quadrant (ratio=${current_ratio:-N/A}) is within its own threshold too" | tee -a transient_factory_test31.txt
  return 0
 fi
 if [ "$trigger" != "retry" ]; then
  return 0
 fi

 # A structurally valid SIP is not necessarily accurate. Try the calibrated
 # small-radius recovery before the historical order-2 fallback. An unsafe
 # rollback must stop the caller rather than let it operate on mixed products.
 if ! retry_wcs_with_small_radius "$image_path" "$image_label" "$bad_refit_baseline_arcsec" "$plate_solve_iterations"; then
  return 1
 fi
 if [ "$WCS_SMALL_RADIUS_RETRY_KEPT" -eq 1 ]; then return 0; fi

 echo "WCS_QUALITY_RETRY: $image_label ($diag_basename) flagged: sigma=${current_sigma:-N/A} (ref avg ${ref_sigma_avg:-N/A}), ratio=${current_ratio:-N/A} (ref avg ${ref_ratio_avg:-N/A}), threshold=${threshold}x. Retrying with --tweak-order 2." | tee -a transient_factory_test31.txt

 # Everything downstream that asks "how good is this image's plate solution?"
 # reads the LAST WCS_QUALITY_DIAG line for the image. The solver we are about
 # to run appends its own DIAG line whatever the outcome, so on the revert path
 # we have to put this one back: otherwise the log's last word about the image
 # describes a solution that is no longer on disk, and both the post-retry
 # metric re-extraction and the quadrant-count comparison would be reading a
 # result that was thrown away.
 local original_diag_line
 original_diag_line=$(awk -v img="$diag_basename" '$1 == "WCS_QUALITY_DIAG:" && $2 == ("file=" img) { last_line=$0 } END { print last_line }' transient_factory_test31.txt)

 local wcs_basename
 wcs_basename="wcs_$(basename "$image_path")"
 wcs_basename="${wcs_basename/wcs_wcs_/wcs_}"
 wcs_basename="${wcs_basename/.fz/}"

 # Per-image backup directory. mktemp -d is portable; if it is somehow
 # unavailable, fall back to a deterministic name.
 local backup_dir
 backup_dir=$(mktemp -d "wcs_quality_retry_backup_${diag_basename}.XXXXXX" 2>/dev/null || echo "wcs_quality_retry_backup_${diag_basename}_$$")
 mkdir -p "$backup_dir"

 local f
 for f in "$wcs_basename" "$wcs_basename".wcscat "$wcs_basename".wcscat.ucac5 "$wcs_basename".wcscat.ds9.reg "$wcs_basename".wcscat.astrometric_residuals ; do
  if [ -f "$f" ]; then
   cp -p "$f" "$backup_dir/" 2>/dev/null
   rm -f "$f"
  fi
 done

 echo "Running with VAST_TWEAK_ORDER=2: util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations $plate_solve_iterations $image_path" | tee -a transient_factory_test31.txt
 VAST_TWEAK_ORDER=2 util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations "$plate_solve_iterations" "$image_path" >> transient_factory_test31.txt 2>&1

 # Re-extract the WCS_QUALITY_DIAG values: extract_wcs_quality_field returns
 # the LAST matching line in the log, which is the one we just appended.
 local new_sigma new_ratio
 new_sigma=$(extract_wcs_quality_field "$diag_basename" "sigma_overall_arcsec")
 new_ratio=$(extract_wcs_quality_field "$diag_basename" "worst_quadrant_to_overall_ratio")

 # Score: sigma * ratio, which is the worst quadrant's sigma (the diagnostic
 # defines the ratio as the worst quadrant's sigma over the overall sigma).
 # Lower is better. On its own it is not enough: when one quadrant is broken
 # in both solutions its sigma saturates near the matching radius and the
 # comparison is decided by noise, while the rest of the frame can get much
 # worse. Her-09-Q1b1x1 frames of 2026-10-06 and 2026-10-08 kept re-solves
 # whose worst quadrant went 27.70->26.97 and 27.55->27.48 arcsec while the
 # overall sigma went 5.93->14.31 and 5.93->15.19 and a quadrant that had
 # been 3.5 arcsec became 18-20 arcsec. So a re-solve that more than doubles
 # the overall sigma is refused too, unless that sigma is still inside the
 # floor. Over the 230 retry decisions of 2026-09-01..10-08 no other kept
 # re-solve raised the overall sigma by more than 1.34x.
 # If either side is missing we keep the order-3 result so we never make
 # things worse via a parse failure.
 # Note: avoid awk variable name `or` -- it collides with gawk's builtin.
 local retry_verdict old_worst_quadrant_sigma new_worst_quadrant_sigma
 retry_verdict=$(awk -v ns="$new_sigma" -v nr="$new_ratio" \
                     -v cur_s="$current_sigma" -v cur_r="$current_ratio" \
                     -v f="$sigma_floor_arcsec" '
   BEGIN {
    # a NaN would read as 0 and look like a perfect score
    if (ns !~ /^[0-9]+([.][0-9]*)?$/ || nr !~ /^[0-9]+([.][0-9]*)?$/ || cur_s !~ /^[0-9]+([.][0-9]*)?$/ || cur_r !~ /^[0-9]+([.][0-9]*)?$/) { print "no_diagnostic"; exit }
    new_score= (ns+0) * (nr+0)
    old_score= (cur_s+0) * (cur_r+0)
    if (new_score >= old_score) { print "worst_quadrant_not_lower"; exit }
    if (ns+0 >= 2.0 * (cur_s+0) && !(f != "" && f+0 > 0 && ns+0 <= f+0)) { print "overall_sigma_doubled"; exit }
    print "keep"
   }')
 old_worst_quadrant_sigma=$(awk -v s="$current_sigma" -v r="$current_ratio" 'BEGIN { if (s != "" && r != "") printf "%.2f", s * r; else printf "N/A" }')
 new_worst_quadrant_sigma=$(awk -v s="$new_sigma" -v r="$new_ratio" 'BEGIN { if (s != "" && r != "") printf "%.2f", s * r; else printf "N/A" }')

 if [ "$retry_verdict" = keep ]; then
  echo "WCS_QUALITY_RETRY: --tweak-order 2 lowered the worst-quadrant sigma of $image_label ($diag_basename) from $old_worst_quadrant_sigma to $new_worst_quadrant_sigma arcsec (overall sigma ${current_sigma}->${new_sigma} arcsec, ratio ${current_ratio}->${new_ratio}); keeping retry result" | tee -a transient_factory_test31.txt
  # The brightstar pass cached the order-3 WCS to local_wcs_cache/ BEFORE
  # this retry ran (see "Saving ... to local_wcs_cache/" upstream). The next
  # SExtractor pass repopulates wcs_<image>.fts in cwd as a symlink into
  # that cache, which would silently overwrite our retried order-2 WCS with
  # the cached order-3 one. Refresh the cache copy here so the symlink
  # points to the order-2 result instead.
  if [ -d local_wcs_cache ] && [ -f "$wcs_basename" ]; then
   cp -p "$wcs_basename" local_wcs_cache/ 2>/dev/null
   echo "WCS_QUALITY_RETRY: updated local_wcs_cache/$wcs_basename with order-2 result" | tee -a transient_factory_test31.txt
  fi
  rm -rf "$backup_dir"
 else
  if [ -n "$new_sigma" ] && [ "$new_sigma" = "$current_sigma" ] && [ "$new_ratio" = "$current_ratio" ];then
   echo "WCS_QUALITY_RETRY: the retry reproduced the identical solution for $image_label ($diag_basename) - the plate solve is deterministic for this image and the tweak order is not the problem (suspect a marginal quad match; see the silently-failed-tweak guard in util/wcs_image_calibration.sh)" | tee -a transient_factory_test31.txt
  fi
  local retry_rejection_reason
  case "$retry_verdict" in
   overall_sigma_doubled)
    retry_rejection_reason="the worst-quadrant sigma went $old_worst_quadrant_sigma->$new_worst_quadrant_sigma arcsec but the overall sigma more than doubled, ${current_sigma}->${new_sigma} arcsec" ;;
   worst_quadrant_not_lower)
    retry_rejection_reason="worst-quadrant sigma $old_worst_quadrant_sigma->$new_worst_quadrant_sigma arcsec, overall sigma ${current_sigma}->${new_sigma} arcsec" ;;
   *)
    retry_rejection_reason="no usable diagnostic for the re-solve (overall sigma ${current_sigma}->${new_sigma:-N/A} arcsec)" ;;
  esac
  echo "WCS_QUALITY_RETRY: --tweak-order 2 did NOT improve $image_label ($diag_basename): $retry_rejection_reason, ratio ${current_ratio}->${new_ratio:-N/A}; reverting to order 3" | tee -a transient_factory_test31.txt
  for f in "$wcs_basename" "$wcs_basename".wcscat "$wcs_basename".wcscat.ucac5 "$wcs_basename".wcscat.ds9.reg "$wcs_basename".wcscat.astrometric_residuals ; do
   if [ -f "$backup_dir/$(basename "$f")" ]; then
    cp -p "$backup_dir/$(basename "$f")" "$f"
   fi
  done
  # The WCS files are back; put the matching diagnostic back too, so that the
  # last WCS_QUALITY_DIAG line for this image again describes what is on disk.
  if [ -n "$original_diag_line" ]; then
   echo "WCS_QUALITY_RETRY: re-stating the kept diagnostic for $diag_basename below, so the last WCS_QUALITY_DIAG line matches the restored WCS" | tee -a transient_factory_test31.txt
   echo "$original_diag_line" >> transient_factory_test31.txt
  fi
  rm -rf "$backup_dir"
 fi
}

# Produce the per-image astrometric residual diagnostic plot.
# Prefers the richer Python plotter (lib/plot_astrometric_residuals_xy.py:
# grid-averaged residual vector field + per-star magnitude map; needs numpy +
# matplotlib). Silently falls back to the PGPLOT C tool
# (lib/plot_astrometric_residuals_xy) if Python or the packages are missing, or
# if the Python plotter produced no file. Writes
# <basename>_astrometric_residuals.png in the current directory.
# Returns 0 if a plot was produced by either tool, 1 if none was.
function make_astrometric_residuals_plot {
 local plot_input="$1" # wcs_<basename>.fits; residuals in $plot_input.wcscat.astrometric_residuals
 local expected_png
 local python_bin
 expected_png=$(echo "$plot_input" | sed -e 's/\.fts$//' -e 's/\.fits$//' -e 's/\.fit$//')_astrometric_residuals.png
 # Remove any stale plot so its presence afterwards is an unambiguous success signal.
 rm -f "$expected_png"
 # 1) Preferred: richer Python plotter. Pick whichever interpreter exists.
 python_bin=""
 if command -v python3 >/dev/null 2>&1 ; then
  python_bin="python3"
 elif command -v python >/dev/null 2>&1 ; then
  python_bin="python"
 fi
 if [ -f lib/plot_astrometric_residuals_xy.py ] && [ -n "$python_bin" ] ; then
  "$python_bin" lib/plot_astrometric_residuals_xy.py "$plot_input" >> transient_factory_test31.txt 2>&1
  if [ -s "$expected_png" ]; then
   return 0
  fi
 fi
 # 2) Fall back silently to the PGPLOT C tool.
 if [ -x lib/plot_astrometric_residuals_xy ]; then
  lib/plot_astrometric_residuals_xy "$plot_input" >> transient_factory_test31.txt 2>&1
  if [ -s "$expected_png" ]; then
   return 0
  fi
 fi
 return 1
}

# Source monitoring: the pixel position of a monitored sky position on a
# plate-solved image. Prints "X Y" when sky2xy puts the position on the image
# and the round trip back to the sky lands within 30 arcsec of the target;
# prints nothing otherwise, and the caller records the position as 'edge'.
# The round-trip verification guards against the inverse SIP distortion
# polynomial: evaluated for a position far outside the frame, it can fold
# that position onto valid-looking pixel coordinates, and the aperture would
# silently measure blank sky (GK Per got fake upper limits from Lac-01 frames
# 50 deg away this way; the forward direction is safe). An empty separation
# means the verification tooling itself failed - fail open and keep the
# position. Arguments: image RA Dec source_id (the id is for the log only).
function monitoring_position_on_image {
 local IMAGE="$1"
 local RA="$2"
 local DEC="$3"
 local SOURCE_ID="$4"
 local S2X PX PY X2S X2S_RA X2S_DEC SEP_ARCSEC
 S2X=$(lib/bin/sky2xy "$IMAGE" "$RA" "$DEC" 2>&1)
 if echo "$S2X" | grep -q -e 'off image' -e 'offscale' ;then
  return 0
 fi
 PX=$(echo "$S2X" | awk '{print $5}')
 PY=$(echo "$S2X" | awk '{print $6}')
 if [ -z "$PX" ] || [ -z "$PY" ];then
  return 0
 fi
 X2S=$(lib/bin/xy2sky -d "$IMAGE" "$PX" "$PY" 2>/dev/null)
 X2S_RA=$(echo "$X2S" | awk '{print $1}')
 X2S_DEC=$(echo "$X2S" | awk '{print $2}')
 SEP_ARCSEC=""
 if [ -n "$X2S_RA" ] && [ -n "$X2S_DEC" ];then
  SEP_ARCSEC=$(lib/bin/skycoor -r "$RA" "$DEC" "$X2S_RA" "$X2S_DEC" 2>/dev/null)
 fi
 if [ -n "$SEP_ARCSEC" ] && ! awk -v s="$SEP_ARCSEC" 'BEGIN{exit !(s+0<30.0)}' ;then
  echo "Source monitoring: $SOURCE_ID failed the sky-to-pixel round-trip verification on $IMAGE (the computed pixel position maps back $SEP_ARCSEC arcsec away from the target) - recording as edge" | tee -a transient_factory_test31.txt >&2
  return 0
 fi
 echo "$PX $PY"
}

function check_if_vast_install_looks_reasonably_healthy {
 for FILE_TO_CHECK in ./vast GNUmakefile makefile lib/autodetect_aperture_main lib/bin/xy2sky lib/catalogs/check_catalogs_offline lib/choose_vizier_mirror.sh lib/deeming_compute_periodogram lib/deg2hms_uas lib/drop_bright_points lib/drop_faint_points lib/fit_robust_linear lib/guess_saturation_limit_main lib/hms2deg lib/lk_compute_periodogram lib/new_lightcurve_sigma_filter lib/put_two_sources_in_one_field lib/remove_bad_images lib/remove_lightcurves_with_small_number_of_points lib/select_only_n_random_points_from_set_of_lightcurves lib/sextract_single_image_noninteractive lib/try_to_guess_image_fov lib/update_offline_catalogs.sh lib/update_tai-utc.sh lib/vizquery util/calibrate_magnitude_scale util/calibrate_single_image.sh util/ccd/md util/ccd/mk util/ccd/ms util/clean_data.sh util/examples/test_coordinate_converter.sh util/examples/test__dark_flat_flag.sh util/examples/test_heliocentric_correction.sh util/fov_of_wcs_calibrated_image.sh util/get_image_date util/hjd_input_in_UTC util/load.sh util/magnitude_calibration.sh util/make_finding_chart util/nopgplot.sh util/rescale_photometric_errors util/save.sh util/search_databases_with_curl.sh util/search_databases_with_vizquery.sh util/solve_plate_with_UCAC5 util/stat_outfile util/sysrem2 util/transients/transient_factory_test31.sh util/wcs_image_calibration.sh ;do
  if [ ! -s "$FILE_TO_CHECK" ];then
   echo "
ERROR: cannot find a proper VaST installation in the current directory
$PWD

check_if_vast_install_looks_reasonably_healthy() failed while checking the file $FILE_TO_CHECK
CANCEL TEST"
   return 1
  fi
 done
 return 0
}


# Find the real path to VaST home directory
# A more portable realpath wrapper
function vastrealpath {
  # On Linux, just go for the fastest option which is 'readlink -f'
  REALPATH=$(readlink -f "$1" 2>/dev/null)
  if [ $? -ne 0 ];then
   # If we are on Mac OS X system, GNU readlink might be installed as 'greadlink'
   REALPATH=$(greadlink -f "$1" 2>/dev/null)
   if [ $? -ne 0 ];then
    REALPATH=$(realpath "$1" 2>/dev/null)
    if [ $? -ne 0 ];then
     REALPATH=$(grealpath "$1" 2>/dev/null)
     if [ $? -ne 0 ];then
      # Something that should work well enough in practice
      OURPWD=$PWD
      cd "$(dirname "$1")" || exit 1
      REALPATH="$PWD/$(basename "$1")"
      cd "$OURPWD" || exit 1
     fi # grealpath
    fi # realpath
   fi # greadlink -f
  fi # readlink -f
  echo "$REALPATH"
}

# Function to remove the last occurrence of a directory from a path
remove_last_occurrence() {
    echo "$1" | awk -F'/' -v dir="$2" '{
        found = 0;
        for (i=NF; i>0; i--) {
            if ($i == dir && found == 0) {
                found = 1;
                continue;
            }
            res = (i==NF ? $i : $i "/" res);
        }
        print res;
    }'
}

# Function to get full path to vast main directory from the script name
get_vast_path_ends_with_slash_from_this_script_name() {
 VAST_PATH=$(vastrealpath "$0")
 VAST_PATH=$(dirname "$VAST_PATH")

 # Remove last occurrences of util, lib, examples
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "util")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "lib")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "examples")
 VAST_PATH=$(remove_last_occurrence "$VAST_PATH" "transients")

 # Make sure no '//' are left in the path (they look ugly)
 VAST_PATH="${VAST_PATH/'//'/'/'}"
 # In case the above line didn't work
 VAST_PATH=$(echo "$VAST_PATH" | sed "s:/'/:/:g")

 # Make sure no quotation marks are left in VAST_PATH
 VAST_PATH=$(echo "$VAST_PATH" | sed "s:'::g")

 # Check that VAST_PATH ends with '/'
 LAST_CHAR_OF_VAST_PATH="${VAST_PATH: -1}"
 if [ "$LAST_CHAR_OF_VAST_PATH" != "/" ];then
  VAST_PATH="$VAST_PATH/"
 fi

 echo "$VAST_PATH"
}

#################################



if [ -z "$VAST_PATH" ];then
 VAST_PATH=$(get_vast_path_ends_with_slash_from_this_script_name "$0")
fi
# Check that VAST_PATH ends with '/'
LAST_CHAR_OF_VAST_PATH="${VAST_PATH: -1}"
if [ "$LAST_CHAR_OF_VAST_PATH" != "/" ];then
 VAST_PATH="$VAST_PATH/"
fi
#

# Go to VaST working directory
cd "$VAST_PATH" || exit 1
# Make sure the current directly has compiled VaST installation
check_if_vast_install_looks_reasonably_healthy
if [ $? -ne 0 ];then
 exit 1
fi

# Set the directory with reference images
# You may set a few alternative locations, but only the first one that exist will be used
# The best way is to set the environment variable REFERENCE_IMAGES pointing to the reference image directory
#
if [ -z "$REFERENCE_IMAGES" ];then
 REFERENCE_IMAGES=/mnt/usb/NMW_NG/NMW_reference_images_2012
 # scan
 if [ ! -d "$REFERENCE_IMAGES" ];then
  REFERENCE_IMAGES=/home/NMW_reference_images_2012
 fi
 # vast
 if [ ! -d "$REFERENCE_IMAGES" ];then
  REFERENCE_IMAGES=/dataX/kirx/NMW_reference_images_2012 
 fi
 if [ ! -d "$REFERENCE_IMAGES" ];then
  REFERENCE_IMAGES=/dataY/kirx/NMW_reference_images_2012 
 fi
 if [ ! -d "$REFERENCE_IMAGES" ];then
  REFERENCE_IMAGES=/home/kirx/current_work/NMW_crashtest/ref 
 fi
fi

# Clean whatever may remain from a possible incomplete previous run
if [ -f transient_factory_test31.txt ];then
 rm -f transient_factory_test31.txt
fi
# clean up the local cache (just in case - the proper cache cleaning is done for every new field below)
for FILE_TO_REMOVE in local_wcs_cache/* exclusion_list.txt exclusion_list_bsc.txt exclusion_list_bbsc.txt exclusion_list_tycho2.txt exclusion_list_gaiadr2.txt exclusion_list_apass.txt ;do
 if [ -f "$FILE_TO_REMOVE" ];then
  rm -f "$FILE_TO_REMOVE"
 fi
done

# Initialize profiling log
PROFILING_LOG="transient_factory_test31_profiling.log"
rm -f "$PROFILING_LOG" 2>/dev/null
SCRIPT_START_UNIXSEC=$(date +%s)
echo "=== Transient Factory Profiling ===" >> "$PROFILING_LOG"
echo "Started: $(date)" >> "$PROFILING_LOG"
echo "=======================================" >> "$PROFILING_LOG"

# Enable network timing log for report_transient.sh to record per-query durations
export NETWORK_TIMING_LOG="transient_factory_test31_network_timing.log"
rm -f "$NETWORK_TIMING_LOG" 2>/dev/null

#### Start writing the new log file transient_factory_test31.txt ####
# Print the processing parameters for diagnostic purposes:
echo "######## Processing parameters ########
AAVSO_COMMENT_STRING= $AAVSO_COMMENT_STRING
ASTCHECK_ASTEROID_SEARCH_RADIUS_ARCSEC= $ASTCHECK_ASTEROID_SEARCH_RADIUS_ARCSEC
BAD_REGION_FILE= $BAD_REGION_FILE
CAMERA_SETTINGS= $CAMERA_SETTINGS
CHECK_FOR_CLOSED_ROOF= $CHECK_FOR_CLOSED_ROOF
CLOSED_ROOF_CHECK_MAX_STARS= $CLOSED_ROOF_CHECK_MAX_STARS
CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC= $CLOSED_ROOF_CHECK_MAX_SKY_ADU_PER_SEC
CLOSED_ROOF_CHECK_MAX_NOISE_ADU= $CLOSED_ROOF_CHECK_MAX_NOISE_ADU
CHECK_POINTING_ACCURACY= $CHECK_POINTING_ACCURACY
DARK_FRAMES_DIR_OR_FILE= $DARK_FRAMES_DIR_OR_FILE
EXCLUSION_LIST= $EXCLUSION_LIST
FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX= $FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX
FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX= $FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX
FILTER_BAD_IMG__MAX_FWHM_PIX= $FILTER_BAD_IMG__MAX_FWHM_PIX
FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX= $FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX
FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH= $FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH
FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH= $FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH
FLAT_FIELD_DIR_OR_FILE= $FLAT_FIELD_DIR_OR_FILE
FRAME_EDGE_OFFSET_PIX= $FRAME_EDGE_OFFSET_PIX
GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK= $GAIA_BAND_FOR_CATALOGED_SOURCE_CHECK
MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO= $MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO
DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK= $DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK
MAX_NEW_IMG_MEAN_VALUE= $MAX_NEW_IMG_MEAN_VALUE
MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS= $MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS
MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT= $MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT
MPC_CODE= $MPC_CODE
NMW_CALIBRATION= $NMW_CALIBRATION
NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT= $NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT
NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT= $NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT
OMP_NUM_THREADS= $OMP_NUM_THREADS
ONLINE_MPCHECKER_BUTTON_ASTEROID_SEARCH_RADIUS_ARCMIN= $ONLINE_MPCHECKER_BUTTON_ASTEROID_SEARCH_RADIUS_ARCMIN
PHOTOMETRIC_CALIBRATION= $PHOTOMETRIC_CALIBRATION
REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES= $REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES
SEXTRACTOR_CONFIG_BRIGHTSTARPASS= $SEXTRACTOR_CONFIG_BRIGHTSTARPASS
SEXTRACTOR_CONFIG_FILES= $SEXTRACTOR_CONFIG_FILES
SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA= $SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA
HIGH_PRIORITY_FIELDS= $HIGH_PRIORITY_FIELDS
STARMATCH_RADIUS_PIX= $STARMATCH_RADIUS_PIX
SYSREM_ITERATIONS= $SYSREM_ITERATIONS
TELESCOP= $TELESCOP
TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION= $TELESCOP_NAME_KNOWN_TO_VaST_FOR_FOV_DETERMINATION
UCAC5_PLATESOLVE_ITERATIONS= $UCAC5_PLATESOLVE_ITERATIONS
FPACK_FULLY_CALIBRATED_IMAGE= $FPACK_FULLY_CALIBRATED_IMAGE
#######################################
HOSTNAME= $HOSTNAME
USER= $USER
HOME= $HOME
#######################################" | tee -a transient_factory_test31.txt
#################################

# Direct artificial-star runs must follow the same rule as the simulation
# driver: a shared basename may refer to different injected pixels each time.
if [ "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" = "1" ]; then
 unset VAST_SEXTRACTOR_CACHE_DIR
fi

# Log whether the global SExtractor catalog cache is enabled or disabled.
# The cache allows skipping SExtractor for reference images on subsequent runs
# when the same SExtractor config is used, saving CPU time in multi-field operation.
if [ "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" = "1" ] && [ -d "$NMW_ARTSTAR_REFERENCE_CACHE_DIR" ]; then
 echo "SExtractor catalog cache: using a private artificial-star reference cache" | tee -a transient_factory_test31.txt
elif [ -n "$VAST_SEXTRACTOR_CACHE_DIR" ] && [ -d "$VAST_SEXTRACTOR_CACHE_DIR" ]; then
 echo "SExtractor catalog cache: enabled, directory $VAST_SEXTRACTOR_CACHE_DIR" | tee -a transient_factory_test31.txt
else
 echo "SExtractor catalog cache: disabled (VAST_SEXTRACTOR_CACHE_DIR not set or directory does not exist)" | tee -a transient_factory_test31.txt
fi

# Check the reference images
if [ ! -d "$REFERENCE_IMAGES" ];then
 echo "ERROR: cannot find the reference image directory REFERENCE_IMAGES=$REFERENCE_IMAGES" | tee -a transient_factory_test31.txt
 exit 1
else
 # make sure the reference image directory is not empty
 for FILE_TO_TEST in "$REFERENCE_IMAGES"/* ;do
  # If the content of the direcotry is no a regular file and is not a symlink
  if [ ! -f "$FILE_TO_TEST" ] && [ ! -L "$FILE_TO_TEST" ];then
   echo "ERROR: empty reference image directory REFERENCE_IMAGES=$REFERENCE_IMAGES" | tee -a transient_factory_test31.txt
   exit 1
  else
   break
  fi
 done
fi

# Check for a local copy of UCAC5
# (this is specific to our in-house setup)
if [ ! -d lib/catalogs/ucac5 ];then
 # Before 2026-11 the relative directories in the list below (../UCAC5, ../ucac5) were
 # linked as they are, but a relative link target is read from lib/catalogs/, so those
 # links lead nowhere. The link target is made absolute now, and such an old link is
 # replaced in one step with ln -f, so that parallel runs never find it missing. Any
 # other link is left alone: its disk may just be unmounted.
 UCAC5_LINK_REPLACE=""
 if [ -L lib/catalogs/ucac5 ];then
  case "$(readlink lib/catalogs/ucac5 2>/dev/null)" in
   ../UCAC5|../ucac5) UCAC5_LINK_REPLACE="-f" ;;
  esac
 fi
 for TEST_THIS_DIR in /mnt/usb/UCAC5 /dataX/kirx/UCAC5 /data/kirx/UCAC5 /home/kirx/UCAC5 /home/apache/ucac5 "$HOME"/UCAC5 "$HOME"/ucac5 ../UCAC5 ../ucac5 ;do
  if [ -d "$TEST_THIS_DIR" ];then
   TEST_THIS_DIR=$(cd "$TEST_THIS_DIR" && pwd)
   if [ -n "$TEST_THIS_DIR" ] && ln -s -n ${UCAC5_LINK_REPLACE:+"$UCAC5_LINK_REPLACE"} "$TEST_THIS_DIR" lib/catalogs/ucac5 ;then
    echo "Linking the local copy of UCAC5 from $TEST_THIS_DIR" | tee -a transient_factory_test31.txt
   fi
   break
  fi
 done
fi
#### Even more specific case: /mnt/usb/UCAC5 is present but the link is set to /dataX/kirx/UCAC5 ####
if [ -d /mnt/usb/UCAC5 ];then
 # This will not work on Mac OS X, but I don't care as this trap is specific to my Linux box
 LINK_POINTS_TO=$(readlink -f lib/catalogs/ucac5)
 if [ "$LINK_POINTS_TO" = "/dataX/kirx/UCAC5" ];then
  rm -f lib/catalogs/ucac5
  ln -s /mnt/usb/UCAC5 lib/catalogs/ucac5
 fi
fi
#####################################################################################################
if [ ! -d lib/catalogs/ucac5 ];then
 echo "WARNING: no local copy of UCAC5 was found (will be using a remote one)" | tee -a transient_factory_test31.txt
fi
# Check for a local copy of Gaia DR2 (built by lib/install_local_copy_of_GaiaDR2.sh) for
# the known-star check of transient candidates in util/transients/report_transient.sh.
# Unlike UCAC5 its absence is not worth a warning: the check then asks the ESA Gaia
# archive and VizieR, as before.
# The link target is made absolute: a relative one like ../GaiaDR2 would be read from
# lib/catalogs/. Anything already at lib/catalogs/gaia_dr2 (even a broken link) is left alone.
if [ ! -e lib/catalogs/gaia_dr2 ] && [ ! -L lib/catalogs/gaia_dr2 ];then
 for TEST_THIS_DIR in /data_ssd/GaiaDR2 /mnt/usb/GaiaDR2 /dataX/kirx/GaiaDR2 /data/kirx/GaiaDR2 /home/kirx/GaiaDR2 /home/apache/gaia_dr2 "$HOME"/GaiaDR2 "$HOME"/gaia_dr2 ../GaiaDR2 ../gaia_dr2 ;do
  if [ -s "$TEST_THIS_DIR/catalog_info.txt" ];then
   TEST_THIS_DIR=$(cd "$TEST_THIS_DIR" && pwd)
   if [ -n "$TEST_THIS_DIR" ] && ln -s -n "$TEST_THIS_DIR" lib/catalogs/gaia_dr2 ;then
    echo "Linking the local copy of Gaia DR2 from $TEST_THIS_DIR" | tee -a transient_factory_test31.txt
   fi
   break
  fi
 done
fi
# The artificial-star driver runs the clean-image purity baseline separately.
# Only the opt-in run on its single injected directory uses compact reporting.
unset NMW_ARTSTAR_INJECTED_COMPACT_REPORT
if [ "$NMW_ARTSTAR_COMPACT_REPORT" = "yes" ] &&
   [ "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" = "1" ] &&
   [ "$#" -eq 1 ] && [[ "${1%/}" = *__artificialstars ]];then
 export NMW_ARTSTAR_INJECTED_COMPACT_REPORT=yes
fi

# The same for the local copy of the Gaia DR3 nearby stars (parallax > 5 mas, built by
# lib/install_local_copy_of_GaiaDR3_nearby_stars.sh) that serves the UV Ceti check of the
# candidates, util/transients/check_nearby_red_dwarf.sh. Without it the check asks the ESA
# Gaia archive, then VizieR, for every surviving candidate.
if [ ! -e lib/catalogs/gaia_dr3_nearby ] && [ ! -L lib/catalogs/gaia_dr3_nearby ];then
 for TEST_THIS_DIR in /data_ssd/GaiaDR3_nearby /mnt/usb/GaiaDR3_nearby /dataX/kirx/GaiaDR3_nearby /data/kirx/GaiaDR3_nearby /home/kirx/GaiaDR3_nearby /home/apache/gaia_dr3_nearby "$HOME"/GaiaDR3_nearby "$HOME"/gaia_dr3_nearby ../GaiaDR3_nearby ../gaia_dr3_nearby ;do
  if [ -s "$TEST_THIS_DIR/catalog_info.txt" ];then
   TEST_THIS_DIR=$(cd "$TEST_THIS_DIR" && pwd)
   if [ -n "$TEST_THIS_DIR" ] && ln -s -n "$TEST_THIS_DIR" lib/catalogs/gaia_dr3_nearby ;then
    echo "Linking the local copy of the Gaia DR3 nearby stars from $TEST_THIS_DIR" | tee -a transient_factory_test31.txt
   fi
   break
  fi
 done
fi
if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" != "yes" ] && [ "$UV_CETI_CHECK" != "no" ];then
 if [ -s lib/catalogs/gaia_dr3_nearby/catalog_info.txt ];then
  echo "UV Ceti check of the candidates: reading the local copy of the Gaia DR3 nearby stars" | tee -a transient_factory_test31.txt
 else
  echo "UV Ceti check of the candidates: no local copy of the Gaia DR3 nearby stars (see lib/install_local_copy_of_GaiaDR3_nearby_stars.sh), the ESA Gaia archive will be asked for each candidate" | tee -a transient_factory_test31.txt
 fi
fi
#####################################################################################################
# This script should take care of updating astorb.dat and other catalogs
lib/update_offline_catalogs.sh all
if [ $? -ne 0 ];then
 echo "ERROR updating catalogs (including astorb.dat)" | tee -a transient_factory_test31.txt
 exit 1
fi
# The ASASSN-V catalog is optional: lib/update_offline_catalogs.sh does NOT abort when it cannot
# be downloaded (no source serving a complete copy), and lib/catalogs/check_catalogs_offline
# simply skips the ASAS-SN part of the search. Keep going - the ASASSN-V identification of
# candidates is skipped for this run - and say so in the report.
# This must be a WARNING, not an ERROR. Any line containing ERROR in the report is a run status
# (see the source-monitoring run-status guard below): unmw's combine_reports.sh turns the field
# red and shows the FIRST ERROR line - this one, as it is printed before any field is processed,
# masking a real per-field error - and unmw's autoprocess.sh refuses to ingest the monitoring
# measurements. A catalog outage on the server says nothing about the images, yet as an ERROR it
# failed every field of the night, and every test_vast.sh section that checks the report for
# ERROR lines (Sep 2026). As a WARNING it still shows in the nightly summary, which displays
# the last WARNING line of each report, unless a later field-specific WARNING takes its place.
if [ ! -s lib/catalogs/asassnv.csv ];then
 echo "WARNING: ASASSN-V catalog lib/catalogs/asassnv.csv is missing or empty - the ASASSN-V identification of transient candidates will be SKIPPED for this run" | tee -a transient_factory_test31.txt
fi

echo "Reference image directory is set to $REFERENCE_IMAGES" | tee -a transient_factory_test31.txt
if [ -z "$1" ]; then
 echo "Usage: $0 PATH_TO_DIRECTORY_WITH_IMAGE_PAIRS" | tee -a transient_factory_test31.txt
 exit 1
fi

# Select the source for the known-star (Gaia DR2) check of the candidates. GAIA_DR2_CLIENT
# can be set externally to force one: "local" (the local Gaia DR2 copy), "tycho2_ucac5"
# (EXPERIMENTAL: the local Tycho-2 and UCAC5 copies), "esa_tap", "vizquery", "none" (no
# known-star check), or "auto" (the default: the local Gaia DR2 copy if there is one,
# otherwise the online service that answers lib/choose_gaia_dr2_client.sh first).
LOCAL_GAIA_DR2_COPY_IS_USABLE="no"
if [ -x lib/catalogs/local_star_catalog ] && [ -s lib/catalogs/gaia_dr2/catalog_info.txt ];then
 LOCAL_GAIA_DR2_COPY_IS_USABLE="yes"
fi
if [ "$GAIA_DR2_CLIENT" = "local" ] && [ "$LOCAL_GAIA_DR2_COPY_IS_USABLE" != "yes" ];then
 echo "The local Gaia DR2 copy lib/catalogs/gaia_dr2 is not usable - choosing an online Gaia client instead" | tee -a transient_factory_test31.txt
 GAIA_DR2_CLIENT="auto"
fi
if [ "$GAIA_DR2_CLIENT" = "tycho2_ucac5" ];then
 # The Tycho-2 zones are built from the local Tycho-2 copy in a few seconds. Runs that
 # share lib/catalogs (unmw's working copies) may do this at the same time: each stages
 # in its own directory, and every zone file is replaced atomically.
 if [ -x lib/catalogs/local_star_catalog ] && [ ! -s lib/catalogs/tycho2_zones/catalog_info.txt ] && [ -s lib/catalogs/tycho2/tyc2.dat.00 ];then
  echo "Building lib/catalogs/tycho2_zones from the local Tycho-2 copy" | tee -a transient_factory_test31.txt
  # The messages go to their own log: a failed build only means this optional client is
  # not available, and an ERROR line in transient_factory_test31.txt would fail the field
  if lib/catalogs/local_star_catalog tycho2-extract "lib/catalogs/tycho2_zones/.staging.$$" tycho2 lib/catalogs/tycho2/tyc2.dat.* >> local_star_catalog_build.log 2>&1 ;then
   lib/catalogs/local_star_catalog finalize "lib/catalogs/tycho2_zones/.staging.$$" lib/catalogs/tycho2_zones tycho2 "Tycho-2 main catalog, positions at epoch 2016.0, V from BT and VT" >> local_star_catalog_build.log 2>&1
  fi
  rm -rf "lib/catalogs/tycho2_zones/.staging.$$"
 fi
 if [ ! -s lib/catalogs/tycho2_zones/catalog_info.txt ] || [ ! -s lib/catalogs/ucac5/z001 ];then
  echo "The local Tycho-2 and UCAC5 copies are not both usable - choosing a Gaia client instead" | tee -a transient_factory_test31.txt
  GAIA_DR2_CLIENT="auto"
 fi
fi
if [ -z "$GAIA_DR2_CLIENT" ] || [ "$GAIA_DR2_CLIENT" = "auto" ];then
 if [ "$LOCAL_GAIA_DR2_COPY_IS_USABLE" = "yes" ];then
  GAIA_DR2_CLIENT="local"
 fi
fi
# VizieR mirror for util/transients/report_transient.sh. The known-star check needs VizieR only
# with an online Gaia client, and the APASS check only when it is enabled. Do not probe the
# mirrors when the check reads a local catalog (or is off) and APASS is off: while CDS was
# down in Nov 2026 every failed probe cost the run 96-162 s. Take a recent result recorded by
# another run instead, if there is one; without it VIZIER_UNREACHABLE is "unknown" and the
# online name lookup of unidentified candidates probes for itself, only when it is needed.
if { [ "$GAIA_DR2_CLIENT" = "local" ] || [ "$GAIA_DR2_CLIENT" = "tycho2_ucac5" ] || [ "$GAIA_DR2_CLIENT" = "none" ]; } && [ "$APASS_KNOWN_STAR_CHECK" != "yes" ];then
 VIZIER_MIRROR_PROBED="no"
 VIZIER_SITE=$(VIZIER_MIRROR_RECORD_ONLY=yes lib/choose_vizier_mirror.sh)
 VIZIER_MIRROR_PROBE_EXIT_CODE=$?
else
 VIZIER_MIRROR_PROBED="yes"
 VIZIER_SITE=$(lib/choose_vizier_mirror.sh)
 VIZIER_MIRROR_PROBE_EXIT_CODE=$?
fi
# The known-star check in report_transient.sh runs only when VIZIER_SITE is set
if [ -z "$VIZIER_SITE" ];then
 VIZIER_SITE="vizier.cds.unistra.fr"
fi
export VIZIER_SITE
echo "VIZIER_SITE=$VIZIER_SITE" | tee -a transient_factory_test31.txt
# lib/choose_vizier_mirror.sh exits with code 1 when no VizieR mirror answered its test query
# (it then prints the main CDS site anyway) and, with VIZIER_MIRROR_RECORD_ONLY=yes, with code
# 2 when there is no recent result. With VIZIER_UNREACHABLE=yes report_transient.sh does not
# wait for VizieR for every candidate.
case "$VIZIER_MIRROR_PROBE_EXIT_CODE" in
 0) VIZIER_UNREACHABLE="no" ;;
 1) VIZIER_UNREACHABLE="yes" ;;
 *) VIZIER_UNREACHABLE="unknown" ;;
esac
export VIZIER_UNREACHABLE
if [ "$VIZIER_MIRROR_PROBED" = "no" ];then
 # (No "GAIA_DR2_CLIENT=" or "VIZIER_SITE=" in this line: the test suite reads the first such line)
 case "$VIZIER_UNREACHABLE" in
  yes) VIZIER_RECENT_PROBE_RESULT="no mirror answered" ;;
  no) VIZIER_RECENT_PROBE_RESULT="$VIZIER_SITE answered" ;;
  *) VIZIER_RECENT_PROBE_RESULT="none" ;;
 esac
 echo "Not probing the VizieR mirrors: the known-star check does not use VizieR (client: $GAIA_DR2_CLIENT) and the APASS check is off. Recent probe by another run: $VIZIER_RECENT_PROBE_RESULT" | tee -a transient_factory_test31.txt
fi
if [ -z "$GAIA_DR2_CLIENT" ] || [ "$GAIA_DR2_CLIENT" = "auto" ];then
 if [ -x lib/choose_gaia_dr2_client.sh ];then
  GAIA_DR2_CLIENT=$(lib/choose_gaia_dr2_client.sh "$VIZIER_SITE")
 else
  GAIA_DR2_CLIENT="vizquery"
 fi
fi
export GAIA_DR2_CLIENT
# The online services are followed by Gaia DR2 at the GAVO Data Center as the last resort of
# the known-star check, unless GAIA_DR2_GAVO_FALLBACK=no (see query_gaia_dr2 in
# util/transients/report_transient.sh)
GAIA_DR2_GAVO_FALLBACK_TEXT=", then the GAVO TAP service as the last resort"
if [ "$GAIA_DR2_GAVO_FALLBACK" = "no" ];then
 GAIA_DR2_GAVO_FALLBACK_TEXT=""
fi
case "$GAIA_DR2_CLIENT" in
 local)
  echo "GAIA_DR2_CLIENT=$GAIA_DR2_CLIENT (lib/catalogs/local_star_catalog -> local copy: $(grep '^description=' lib/catalogs/gaia_dr2/catalog_info.txt | cut -d= -f2-))" ;;
 tycho2_ucac5)
  echo "GAIA_DR2_CLIENT=$GAIA_DR2_CLIENT (EXPERIMENTAL: lib/catalogs/local_star_catalog -> local Tycho-2 and UCAC5 copies)" ;;
 esa_tap)
  echo "GAIA_DR2_CLIENT=$GAIA_DR2_CLIENT (lib/gaia_dr2_cone_search.sh -> ESA Gaia Archive TAP service, then VizieR$GAIA_DR2_GAVO_FALLBACK_TEXT)" ;;
 none)
  echo "GAIA_DR2_CLIENT=$GAIA_DR2_CLIENT (no known-star check of the candidates)" ;;
 *)
  echo "GAIA_DR2_CLIENT=$GAIA_DR2_CLIENT (lib/vizquery -> VizieR $VIZIER_SITE, then the ESA Gaia Archive TAP service$GAIA_DR2_GAVO_FALLBACK_TEXT)" ;;
esac | tee -a transient_factory_test31.txt
if [ "$APASS_KNOWN_STAR_CHECK" = "yes" ];then
 echo "The APASS known-star check of the candidates is enabled with APASS_KNOWN_STAR_CHECK=yes (it needs CDS VizieR)" | tee -a transient_factory_test31.txt
else
 echo "The APASS known-star check of the candidates is disabled (see the note in util/transients/report_transient.sh)" | tee -a transient_factory_test31.txt
fi
# Per .claude/notes.md a host-environment problem is a WARNING, never an ERROR (an ERROR
# fails the field in unmw), and it is printed once, here, not repeated at the end of
# the report, where it would hide the field-specific warnings on the unmw summary page.
# DISABLED 2026-11-23 on the user's request: CDS VizieR has been down for days and the
# warning on every run only scares the users. Re-enable these lines once VizieR is back
# online. VIZIER_UNREACHABLE is still set and used above and in report_transient.sh.
#if [ "$VIZIER_UNREACHABLE" = "yes" ];then
# if [ "$GAIA_DR2_CLIENT" = "local" ] || [ "$GAIA_DR2_CLIENT" = "tycho2_ucac5" ] || [ "$GAIA_DR2_CLIENT" = "none" ];then
#  echo "WARNING: VizieR is unreachable (no mirror answered the test query) - the online identification of candidates is degraded for this run" | tee -a transient_factory_test31.txt
# else
#  echo "WARNING: VizieR is unreachable (no mirror answered the test query) - the known-star check relies on the ESA Gaia archive alone and the online identification of candidates is degraded for this run" | tee -a transient_factory_test31.txt
# fi
#fi
###
TIMEOUTCOMMAND=$("$VAST_PATH"lib/find_timeout_command.sh)
if [ $? -ne 0 ];then
 echo "WARNING: cannot find timeout command" | tee -a transient_factory_test31.txt
else
 TIMEOUTCOMMAND_GAIA_VIZIER="$TIMEOUTCOMMAND 40 "
 export TIMEOUTCOMMAND_GAIA_VIZIER
 # The paginated TNS transient list download is rate-limited by the server
 # and takes minutes - give it more time than the general 200 sec limit
 TIMEOUTCOMMAND_TNS="$TIMEOUTCOMMAND 400 "
 TIMEOUTCOMMAND="$TIMEOUTCOMMAND 200 "
 export TIMEOUTCOMMAND
fi

# Remove filenames that will confuse vast command line parser
for SUSPICIOUS_FILE in 1 2 3 4 5 6 7 8 9 10 11 12 ;do
 if [ -f "$SUSPICIOUS_FILE" ];then
  rm -f "$SUSPICIOUS_FILE"
 fi
done

# Compact runs skip the chart generation and its plotting-library probe.
MAKE_PNG_PLOTS="yes"
if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" = "yes" ];then
 MAKE_PNG_PLOTS="no"
 echo "Compact artificial-star report enabled for injected images" | tee -a transient_factory_test31.txt
elif [ -x lib/test_libpng_justtest_nomovepgplot.sh ];then
 lib/test_libpng_justtest_nomovepgplot.sh 
 if [ $? -ne 0 ];then
  MAKE_PNG_PLOTS="no"
  echo "INFO: lib/test_libpng_justtest_nomovepgplot.sh failed, so we are setting MAKE_PNG_PLOTS to $MAKE_PNG_PLOTS" | tee -a transient_factory_test31.txt
  echo "INFO: make sure cgi scripts can write to /tmp - that is needed by lib/test_libpng_justtest_nomovepgplot.sh" | tee -a transient_factory_test31.txt
 fi
else
 echo "INFO: lib/test_libpng_justtest_nomovepgplot.sh is not an executable file" | tee -a transient_factory_test31.txt
fi
export MAKE_PNG_PLOTS
echo "INFO: MAKE_PNG_PLOTS is set to $MAKE_PNG_PLOTS" | tee -a transient_factory_test31.txt

# do this only if transient_report is not a symlink
if [ ! -L transient_report ];then
 if [ ! -d transient_report ];then
  mkdir transient_report
 fi
fi

# remove any remanants of a previous run
rm -f transient_report/* transient_factory.log
# clean up the local cache
# We should not remove exclusion_list_gaiadr2.txt and exclusion_list_apass.txt as we want to use them later
for FILE_TO_REMOVE in local_wcs_cache/* exclusion_list.txt exclusion_list_bsc.txt exclusion_list_bbsc.txt exclusion_list_tycho2.txt ;do
 if [ -f "$FILE_TO_REMOVE" ];then
  rm -f "$FILE_TO_REMOVE"
  echo "Removing $FILE_TO_REMOVE" | tee -a transient_factory_test31.txt
 fi
done

# Convert the array of arguments to string so shellcheck does not complain
# Use * instead of @ to concatenate the array elements into a single string, like this:
string_command_line_argumants="$*"

# Write the HTML report header
echo "<!DOCTYPE html>
<HTML>

<HEAD>

<meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\">

<script type='text/javascript'>
(function() {
    var savedTheme;

    savedTheme = localStorage.getItem('pageTheme');

    if (savedTheme === 'dark-theme') {
        document.write(\"<style>body{background-color:#121212;color:#d0d0d0;}</style>\");
    } else {
        document.write(\"<style>body{background-color:#ffffff;color:#000000;}</style>\");
    }
})();
</script>

<style>
 body {
       font-family: monospace;
       font-size: 12px;
       min-width: 1650px;
       margin: 8px;
 }

 body.light-theme {
       background-color: #ffffff;
       color: #000000;
 }

 body.light-theme a {
       color: #0000ee;
 }

 body.light-theme a:visited {
       color: #551a8b;
 }

 body.dark-theme {
       background-color: #121212;
       color: #d0d0d0;
 }

 body.dark-theme a {
       color: #7aa2f7;
 }

 body.dark-theme a:visited {
       color: #5c7fa3;
 }

 body.dark-theme b,
 body.dark-theme strong,
 body.dark-theme h1,
 body.dark-theme h2,
 body.dark-theme h3 {
       color: #ffffff;
       font-weight: 600;
 }

 .inverted {
       filter: invert(100%);
 }

 .rotated {
       transform: rotate(180deg);
 }

 .floating-btn {
       position: fixed;
       top: 5vh;
       background-color: #007bff;
       color: white;
       border: none;
       border-radius: 5px;
       padding: 10px 20px;
       font-size: 16px;
       cursor: pointer;
       z-index: 1000;
       box-shadow: 0 4px 8px rgba(0, 0, 0, 0.2);
 }

 /* Only override buttons in dark theme */
 body.dark-theme input[type=\"submit\"],
 body.dark-theme input[type=\"button\"] {
    background-color: #2a2a2a;
    color: #d0d0d0;
    border: 1px solid #555;
    border-radius: 4px;
    padding: 4px 10px;
    font-family: monospace;
    font-size: 12px;
    cursor: pointer;
 }

 /* Hover in dark theme */
 body.dark-theme input[type=\"submit\"]:hover,
 body.dark-theme input[type=\"button\"]:hover {
    background-color: #3a3a3a;
 }

 .floating-btn:hover {
       background-color: #0056b3;
 }

 #invert-btn {
       left: calc(max(420px, 85vw));
       top: 5vh;
 }

 #theme-btn {
       left: calc(max(420px, 85vw));
       top: calc(5vh + 60px);
 }

 body.dark-theme .floating-btn {
       background-color: #2d6cdf;
       color: #ffffff;
 }

 body.dark-theme .floating-btn:hover {
       background-color: #1f56b5;
 }
</style>

<script type='text/javascript'>
function toggleElement(id)
{
    var el = document.getElementById(id);
    if (el.style.display == 'none') {
        el.style.display = '';
        // Lazy-load deferred images (full-frame previews carry the URL in
        // data-src instead of src, so the browser does not fetch them while
        // the section is hidden). Load them only on first open.
        var imgs = el.getElementsByTagName('img');
        for (var i = 0; i < imgs.length; i++) {
            if (!imgs[i].getAttribute('src') && imgs[i].getAttribute('data-src')) {
                imgs[i].setAttribute('src', imgs[i].getAttribute('data-src'));
            }
        }
    } else {
        el.style.display = 'none';
    }
}

function printCandidateNameWithAbsLink(transientname)
{
    var currentLocation;
    var n;
    var transientLink;
    var targetURL;
    var outputString;

    currentLocation = window.location.href;
    n = currentLocation.indexOf('#');
    currentLocation = currentLocation.substring(0, n != -1 ? n : currentLocation.length);
    transientLink = \"#\";
    transientLink = transientLink.concat(transientname);
    targetURL = currentLocation.concat(transientLink);

    outputString = \"<h3><a href='\";
    outputString = outputString.concat(targetURL);
    outputString = outputString.concat(\"'>\");
    outputString = outputString.concat(transientname);
    outputString = outputString.concat(\"</a></h3>\");

    document.write(outputString);
}

function invertAllImages()
{
    const images = document.querySelectorAll('img');
    images.forEach(img => {
        img.classList.toggle('inverted');
    });
}

function rotateImage(event)
{
    event.preventDefault();
    this.classList.toggle('rotated');
}

function toggleTheme()
{
    const body = document.body;
    const themeButton = document.getElementById('theme-btn');

    if (body.classList.contains('dark-theme')) {
        body.classList.remove('dark-theme');
        body.classList.add('light-theme');
        themeButton.textContent = 'Dark theme';
        localStorage.setItem('pageTheme', 'light-theme');
    } else {
        body.classList.remove('light-theme');
        body.classList.add('dark-theme');
        themeButton.textContent = 'Light theme';
        localStorage.setItem('pageTheme', 'dark-theme');
    }
}

document.addEventListener('DOMContentLoaded', () => {
    const savedTheme = localStorage.getItem('pageTheme');
    const themeButton = document.getElementById('theme-btn');

    if (savedTheme === 'dark-theme') {
        document.body.classList.add('dark-theme');
        themeButton.textContent = 'Light theme';
    } else {
        document.body.classList.add('light-theme');
        themeButton.textContent = 'Dark theme';
    }

    const images = document.querySelectorAll('img');
    images.forEach(img => {
        img.addEventListener('click', rotateImage);
        img.addEventListener('contextmenu', invertAllImages);
    });
});
</script>

</HEAD>

<BODY>
<button id=\"invert-btn\" class=\"floating-btn\" onclick=\"invertAllImages()\">Invert</button>
<button id=\"theme-btn\" class=\"floating-btn\" onclick=\"toggleTheme()\">Dark theme</button>

<h2>NMW transient search results</h2>
This analysis is done by the script  <code>$0 $string_command_line_argumants</code><br><br>
The list of candidates will appear below. Please <b>manually reload the page</b> every few minutes untill the 'Processing complete' message appears.
<br><br>" >> transient_report/index.html

# Allow for multiple image directories to be specified on the command line
for NEW_IMAGES in "$@" ;do

if [ ! -d "$NEW_IMAGES" ];then
 echo "ERROR: $NEW_IMAGES is not a directory" | tee -a transient_factory_test31.txt
 continue
fi

# Naturally, we assume that fits file extension and calibration status prefix are the same for all data in the input dir

# Figure out fits file extension for this dataset
FITS_FILE_EXT=$(for POSSIBLE_FITS_FILE_EXT in fts fit fits ;do for IMGFILE in "$NEW_IMAGES"/*.{"$POSSIBLE_FITS_FILE_EXT","$POSSIBLE_FITS_FILE_EXT".fz} ;do if [ -f "$IMGFILE" ];then echo "$POSSIBLE_FITS_FILE_EXT"; break; fi ;done ;done)
if [ -z "$FITS_FILE_EXT" ];then
 echo "ERROR in $0 cannot determine FITS_FILE_EXT"
 exit 1
 #FITS_FILE_EXT="fts"
fi
export FITS_FILE_EXT
echo "FITS_FILE_EXT=$FITS_FILE_EXT" | tee -a transient_factory_test31.txt

# Figure out fits file calibration status prefix for this dataset
CALIBRATION_STATUS_PREFIX=$(for POSSIBLE_CALIBRATION_STATUS_PREFIX in wcs_fd_ fd_ ;do for IMGFILE in "$NEW_IMAGES"/"$POSSIBLE_CALIBRATION_STATUS_PREFIX"*.{"$FITS_FILE_EXT","$FITS_FILE_EXT".fz} ;do if [ -f "$IMGFILE" ];then echo "$POSSIBLE_CALIBRATION_STATUS_PREFIX"; break; fi ;done ;done | head -n1)
export CALIBRATION_STATUS_PREFIX
echo "CALIBRATION_STATUS_PREFIX=$CALIBRATION_STATUS_PREFIX" | tee -a transient_factory_test31.txt

# Figure out fits file compression postfix for this dataset
FITS_FILE_COMPRESSION_POSTFIX=$(for POSSIBLE_FITS_FILE_COMPRESSION_POSTFIX in .fz ;do for IMGFILE in "$NEW_IMAGES"/"$POSSIBLE_CALIBRATION_STATUS_PREFIX"*."$FITS_FILE_EXT""$POSSIBLE_FITS_FILE_COMPRESSION_POSTFIX" ;do if [ -f "$IMGFILE" ];then echo "$POSSIBLE_FITS_FILE_COMPRESSION_POSTFIX"; break; fi ;done ;done)
export FITS_FILE_COMPRESSION_POSTFIX


#LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR=$(for IMGFILE in "$NEW_IMAGES"/*."$FITS_FILE_EXT" ;do if [ -f "$IMGFILE" ];then basename "$IMGFILE" ;fi ;done | awk '{if (length($1) >= 3) print $1}' FS='_' | sort | uniq)
#LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR=$(for IMGFILE in "$NEW_IMAGES"/*."$FITS_FILE_EXT" ;do if [ -f "$IMGFILE" ];then B=$(basename "$IMGFILE") ; BB=$(echo "${B/wcs_fd_/}") ; echo "${BB/fd_/}" ;fi ;done | awk '{if (length($1) >= 3) print $1}' FS='_' | sort | uniq)
LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR=$(for IMGFILE in "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX"*.{"$FITS_FILE_EXT","$FITS_FILE_EXT".fz} ;do if [ -f "$IMGFILE" ];then B=$(basename "$IMGFILE"); echo "${B/$CALIBRATION_STATUS_PREFIX/}" ;fi ;done | awk '{if (length($1) >= 3) print $1}' FS='_' | sort | uniq)

echo "Fields in the data directory: 
$LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR
#######################################" | tee -a transient_factory_test31.txt

echo "Processing fields $LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR <br>" >> transient_report/index.html

if [ -z "$LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR" ];then
 echo "ERROR: cannot find image files obeying the assumed naming convention in $string_command_line_argumants" | tee -a transient_factory_test31.txt | tee -a transient_report/index.html
 continue
fi

# Make sure there are no pleantes/comets/transients files
for FILE_TO_REMOVE in planets.txt planets_header.txt comets.txt comets_header.txt moons.txt spacecraft.txt spacecraft_service.json spacecraft_horizons.txt asassn_transients_list.txt tocp_transients_list.txt tns_transients_list.txt ;do
 if [ -f "$FILE_TO_REMOVE" ];then
  rm -f "$FILE_TO_REMOVE"
 fi
done

PREVIOUS_FIELD="none"
JD_PAIR_IN_SPACECRAFT_LIST=""

for FIELD in $LIST_OF_FIELDS_IN_THE_NEW_IMAGES_DIR ;do

 FIELD_START_UNIXSEC=$(date +%s)
 echo "########### Starting $FIELD ###########" | tee -a transient_factory_test31.txt

 # Remember how long the filtering log is at the start of this field: the
 # source-monitoring block at the end of the field loop checks only the lines
 # written after this point, so a processing ERROR raised for this field (and
 # only this field) blocks the monitoring measurements on its images.
 MONITORING_FIELD_LOG_LINES_AT_START=$(wc -l 2>/dev/null < transient_factory_test31.txt | awk '{print $1}')
 if [ -z "$MONITORING_FIELD_LOG_LINES_AT_START" ];then
  MONITORING_FIELD_LOG_LINES_AT_START=0
 fi

 echo "Processing $FIELD" | tee -a transient_factory_test31.txt
 if [ "$FIELD" == "$PREVIOUS_FIELD" ];then
  echo "Script ERROR! This field has been processed just before!" | tee -a transient_factory_test31.txt | tee -a transient_report/index.html
  continue
 fi
 PREVIOUS_FIELD="$FIELD"

 # The list of SExtractor passes to run on THIS field.
 #
 # Why an extra PASS rather than simply a lower detection threshold:
 # the obvious way to find fainter transients would be to lower DETECT_THRESH
 # in the one faint pass we already run. That does not work. A lower threshold
 # makes the detection footprint of every source grow, so close neighbours merge
 # into a single detection island, and the deblender then has to split that
 # island back into separate sources. Sometimes it cannot, and a source that was
 # detected cleanly at the higher threshold simply disappears from the catalog.
 # In other words, lowering the threshold does not only ADD faint detections -
 # it also LOSES real objects in crowded fields, which for a transient search is
 # exactly the wrong trade. It was measured on the Gem-03 test field: at
 # DETECT_THRESH 3.0 the 14.0 mag asteroid 243 Ida is detected cleanly
 # (FLAGS=0), at 2.0 nothing is detected within 12 pixels of it, even though the
 # frame as a whole yields 31% MORE detections and its immediate neighbourhood
 # 40% more.
 # So the two thresholds are run as INDEPENDENT passes over the same images and
 # their candidates are merged: the high-threshold pass keeps the objects that
 # deblending would swallow, the low-threshold pass adds the faint ones that
 # only it can see (this is how the 2026-09-07 Sgr-04 nova is recovered), and
 # nothing that either pass finds on its own is lost.
 # The extra pass roughly doubles the processing time of a field, which is why
 # it is limited to the high-priority fields - see HIGH_PRIORITY_FIELDS near the
 # top of this script.
 #
 # The list is rebuilt from SEXTRACTOR_CONFIG_FILES on every iteration - that
 # unconditional assignment is also the reset, so nothing can leak from one field
 # into the next no matter which of the many 'continue' statements below ends the
 # iteration early. SEXTRACTOR_CONFIG_FILES itself is never modified here: the
 # run-wide parameter dump above and SEXTRACTOR_CONFIG_BRIGHTSTARPASS both
 # depend on it.
 SEXTRACTOR_CONFIG_FILES_THIS_FIELD="$SEXTRACTOR_CONFIG_FILES"
 if [ -n "$SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA" ];then
  if is_high_priority_field "$FIELD" ;then
   SEXTRACTOR_CONFIG_FILES_THIS_FIELD="$SEXTRACTOR_CONFIG_FILES $SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA"
   echo "$FIELD is a high-priority field: running the extra SExtractor pass $SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA in addition to $SEXTRACTOR_CONFIG_FILES" | tee -a transient_factory_test31.txt
  fi
 fi

 # clean up the local cache
 for FILE_TO_REMOVE in local_wcs_cache/* exclusion_list.txt exclusion_list_bsc.txt exclusion_list_bbsc.txt exclusion_list_tycho2.txt ;do
  if [ -f "$FILE_TO_REMOVE" ];then
   rm -f "$FILE_TO_REMOVE"
   echo "Removing $FILE_TO_REMOVE" | tee -a transient_factory_test31.txt
  fi
 done
 
 ############## Check the available disk space ##############
 # Check free disk space at the input image directory, as presumably more images are coming
 output=$(check_free_space "$(dirname "$NEW_IMAGES")")
 exit_code=$?
 echo "$output" | tee -a transient_factory_test31.txt
 if [ $exit_code -ne 0 ]; then
  echo "$output" >> transient_report/index.html
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  exit 1
 fi
 unset exit_code
 unset output
 #
 # Check free disk space at the current directory
 output=$(check_free_space)
 exit_code=$?
 echo "$output" | tee -a transient_factory_test31.txt
 if [ $exit_code -ne 0 ]; then
  echo "$output" >> transient_report/index.html
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  exit 1
 fi
 unset exit_code
 unset output
 #

 ############## Two reference images and two second-epoch images # check if all images are actually there
 # check if all images are actually there
 N=$(ls "$REFERENCE_IMAGES"/"$FIELD"_*_*."$FITS_FILE_EXT" | wc -l)
 if [ $N -lt 2 ];then
  # The roof may also close while a field without reference images is imaged: report
  # that (unmw then sends its alert) instead of the missing reference images
  if [ "$CHECK_FOR_CLOSED_ROOF" = "yes" ] && [ -x util/detect_closed_roof ];then
   echo "Closed roof check of the new images:" | tee -a transient_factory_test31.txt
   closed_roof_check_inspect_new_images
   if [ "$CLOSED_ROOF_CHECK__LATEST_VERDICT" = "CLOSED_ROOF" ];then
    closed_roof_check_report_closed_roof
    continue
   fi
  fi
  # Save image date for it to be displayed in the summary file
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  echo "ERROR: too few refereence images for the field $FIELD" | tee -a transient_factory_test31.txt
  continue
 fi
 N=$(ls "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" | wc -l)
 if [ $N -lt 2 ];then
  # Save image date for it to be displayed in the summary file
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  echo "ERROR: too few new images for the field $FIELD" | tee -a transient_factory_test31.txt
  continue
 fi
 echo "Checking input images ($N new)" | tee -a transient_factory_test31.txt
 ################################
 # Choose first epoch images
 # We assume there are two first epoch images, both of them are supposedly good
 REFERENCE_EPOCH__FIRST_IMAGE=$(ls "$REFERENCE_IMAGES"/"$FIELD"_*_*."$FITS_FILE_EXT" | head -n1)
 echo "REFERENCE_EPOCH__FIRST_IMAGE= $REFERENCE_EPOCH__FIRST_IMAGE" | tee -a transient_factory_test31.txt
 REFERENCE_EPOCH__SECOND_IMAGE=$(ls "$REFERENCE_IMAGES"/"$FIELD"_*_*."$FITS_FILE_EXT" | tail -n1)
 echo "REFERENCE_EPOCH__SECOND_IMAGE= $REFERENCE_EPOCH__SECOND_IMAGE" | tee -a transient_factory_test31.txt

 # Record the reference and second-epoch images of this field for the
 # 'FITS images used in this processing run' download-link section of the
 # HTML report. That section is written after the 'Processing complete!'
 # line, so the links are available even when no transient candidates pass
 # the selection for this field (allowing one to download the input images
 # and reproduce the processing locally).
 {
  if [ -n "$REFERENCE_EPOCH__FIRST_IMAGE" ];then
   echo "$FIELD reference $REFERENCE_EPOCH__FIRST_IMAGE"
  fi
  if [ -n "$REFERENCE_EPOCH__SECOND_IMAGE" ] && [ "$REFERENCE_EPOCH__SECOND_IMAGE" != "$REFERENCE_EPOCH__FIRST_IMAGE" ];then
   echo "$FIELD reference $REFERENCE_EPOCH__SECOND_IMAGE"
  fi
  for SECOND_EPOCH_IMAGE_TO_RECORD in "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" ;do
   if [ -f "$SECOND_EPOCH_IMAGE_TO_RECORD" ];then
    echo "$FIELD second-epoch $SECOND_EPOCH_IMAGE_TO_RECORD"
   fi
  done
 } >> transient_report/fits_images_for_download.txt

 # Choose second epoch images
 # first, count how many there are
 NUMBER_OF_SECOND_EPOCH_IMAGES=$(ls "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" | wc -l)
  
 if [ $NUMBER_OF_SECOND_EPOCH_IMAGES -gt 1 ];then
  # Make image previews
  echo "Small preview (one of the new images): <img src=\"small_field_preview.png\"><br>" >> transient_factory_test31.txt
  echo "Large previews of the second-epoch (new) images:<br>" >> transient_factory_test31.txt
  echo "MAKE_PNG_PLOTS=$MAKE_PNG_PLOTS<br>" >> transient_factory_test31.txt
  echo "<a name='small_field_preview_log_section'></a>" >> transient_factory_test31.txt
  for FITS_IMAGE_TO_PREVIEW in "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" ;do
   BASENAME_FITS_IMAGE_TO_PREVIEW=$(basename "$FITS_IMAGE_TO_PREVIEW")
   PREVIEW_IMAGE="$BASENAME_FITS_IMAGE_TO_PREVIEW"_preview.png
   ######
   if [ -n "$MAKE_PNG_PLOTS" ];then
    if [ "$MAKE_PNG_PLOTS" == "yes" ];then
     if [ ! -f transient_report/"$PREVIEW_IMAGE" ];then
      # Check if the FITS image is still there (if not - report a warning and let the thing crash later)
      if [ ! -f "$FITS_IMAGE_TO_PREVIEW" ];then
       echo "WARNING from $0: missing FITS file for PNG preview generation $FITS_IMAGE_TO_PREVIEW" | tee -a transient_factory_test31.txt
      fi
      if [ ! -s "$FITS_IMAGE_TO_PREVIEW" ];then
       echo "WARNING from $0: empty FITS file for PNG preview generation $FITS_IMAGE_TO_PREVIEW" | tee -a transient_factory_test31.txt
      fi
      # image size needs to match the one set in util/transients/make_report_in_HTML.sh
      export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
      util/fits2png "$FITS_IMAGE_TO_PREVIEW" &> /dev/null && mv -v "$(basename ${FITS_IMAGE_TO_PREVIEW%.*}).png" transient_report/"$PREVIEW_IMAGE" | tee -a transient_factory_test31.txt
      if [ $? -ne 0 ] || [ ! -s transient_report/"$PREVIEW_IMAGE" ] ;then
       echo "WARNING: something went wrong while producing the image PNG plot for $FITS_IMAGE_TO_PREVIEW" | tee -a transient_factory_test31.txt
      fi
      unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
      #
      if [ ! -f transient_report/small_field_preview.png ];then
       make_small_field_preview_png "$FITS_IMAGE_TO_PREVIEW"
      fi
      #
     fi # if [ ! -f transient_report/$PREVIEW_IMAGE ];then
    else
     echo "INFO: MAKE_PNG_PLOTS is not set to 'yes', so not making full-frame PNG preview for $FITS_IMAGE_TO_PREVIEW  " | tee -a transient_factory_test31.txt
    fi
   else
    echo "INFO: MAKE_PNG_PLOTS is not set, not making full-frame PNG preview for $FITS_IMAGE_TO_PREVIEW  " | tee -a transient_factory_test31.txt
   fi
   ######
   echo "<br>$BASENAME_FITS_IMAGE_TO_PREVIEW<br><img src=\"$PREVIEW_IMAGE\"><br>" >> transient_factory_test31.txt
  done
  echo "<br>" >> transient_factory_test31.txt
 fi
 
 # The following three if statements should cover all the possibilities:
 # less than 2 images, 2 images, mere than 2 images
 if [ $NUMBER_OF_SECOND_EPOCH_IMAGES -lt 2 ];then
  # Save image date for it to be displayed in the summary file
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  echo "ERROR processing the image series - only $NUMBER_OF_SECOND_EPOCH_IMAGES second-epoch images found" | tee -a transient_factory_test31.txt
  continue
 fi
 # Test if the images look like FITS images
 echo -n "Read-check the input FITS images... " | tee -a transient_factory_test31.txt
 for FITS_FILE_TO_CHECK in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" ;do
  # We assume that if util/listhead can read it - chances are the input is a readable FITS file
  util/listhead "$FITS_FILE_TO_CHECK" > /dev/null
  if [ $? -ne 0 ];then
   echo "ERROR reading the FITS file $FITS_FILE_TO_CHECK"
  fi
 done | grep 'ERROR reading the FITS file' >> transient_factory_test31.txt && continue # continue to the next field
 #
 echo "read-check OK" | tee -a transient_factory_test31.txt
 #
 # Test if any images are blank (constant values - camera error)
 if [ -x lib/is_fits_image_blank ];then
  echo -n "Blank image check the input FITS images... " | tee -a transient_factory_test31.txt
  for FITS_FILE_TO_CHECK in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" ;do
   lib/is_fits_image_blank "$FITS_FILE_TO_CHECK" > /dev/null 2>&1
   BLANK_CHECK_EXIT_CODE=$?
   if [ $BLANK_CHECK_EXIT_CODE -eq 1 ];then
    echo "ERROR: blank image (camera error?) $FITS_FILE_TO_CHECK"
   fi
  done | grep 'ERROR: blank image' >> transient_factory_test31.txt && continue # continue to the next field
  #
  echo "blank-image-check OK" | tee -a transient_factory_test31.txt
 fi
 #
 # Test if we can get the observing date from FITS images
 echo -n "Read date check the input FITS images... " | tee -a transient_factory_test31.txt
 for FITS_FILE_TO_CHECK in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" ;do
  # We assume that if util/listhead can read it - chances are the input is a readable FITS file
  util/get_image_date "$FITS_FILE_TO_CHECK" > /dev/null
  if [ $? -ne 0 ];then
   echo "ERROR getting the observing date from the FITS file $FITS_FILE_TO_CHECK"
  fi  
 done | grep 'ERROR getting the observing date from the FITS file' >> transient_factory_test31.txt && continue # continue to the next field
 #
 echo "read-date-check OK" | tee -a transient_factory_test31.txt
 #
 # Early check of image mean values (if this filter is defined)
 if [ -n "$MAX_NEW_IMG_MEAN_VALUE" ]; then
  echo -n "Mean value check the input FITS images... "
  echo -n "Mean value check the input FITS images... " >> transient_factory_test31.txt

  BELOW_THRESHOLD_COUNT=0

  for FITS_FILE_TO_CHECK in "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX"; do
   util/imstat_vast_fast "$FITS_FILE_TO_CHECK" | awk -v max="$MAX_NEW_IMG_MEAN_VALUE" '/ MEAN= / {
     if ($2 < max) {
       exit 0
     } else {
       exit 1
     }
   }' && BELOW_THRESHOLD_COUNT=$((BELOW_THRESHOLD_COUNT + 1))
   # terminate the loop early if there are at least two good images
   if (( BELOW_THRESHOLD_COUNT >= 2 )); then
    break
   fi
  done

  # Check that at least two images have below-threshold mean values
  if (( BELOW_THRESHOLD_COUNT >= 2 )); then
   echo "OK, at least two new images have mean values below the threshold." | tee -a transient_factory_test31.txt
  else
   echo "ERROR: the images are too bright (mean value > $MAX_NEW_IMG_MEAN_VALUE)" | tee -a transient_factory_test31.txt
   # Whatever. Proceed with the analysis.
  fi
 fi # if [ -n "$MAX_NEW_IMG_MEAN_VALUE" ]; then
 #
 # Closed roof check: look for new images taken with the observatory roof (dome)
 # closed - the camera control software may not know that the roof is closed and
 # keep imaging. util/detect_closed_roof counts star-like peaks and compares the
 # image background with the matching dark frame. Only the new (second-epoch)
 # images are checked: the reference images may be background-subtracted stacks.
 # The "OBSERVATORY ROOF CLOSED" ERROR is a contract with unmw (it sends an alert):
 # it is written only when the latest new image of the field was taken with the
 # roof closed, and no other message may contain this phrase.
 if [ "$CHECK_FOR_CLOSED_ROOF" = "yes" ] && [ ! -x util/detect_closed_roof ];then
  # e.g. the code was updated without running make
  echo "WARNING: CHECK_FOR_CLOSED_ROOF=yes, but util/detect_closed_roof is not built - run make to enable the closed roof check" | tee -a transient_factory_test31.txt
 fi
 if [ "$CHECK_FOR_CLOSED_ROOF" = "yes" ] && [ -x util/detect_closed_roof ];then
  echo "Closed roof check of the new images:" | tee -a transient_factory_test31.txt
  closed_roof_check_inspect_new_images
  if [ "$CLOSED_ROOF_CHECK__LATEST_VERDICT" = "CLOSED_ROOF" ];then
   # The roof is closed now: this is the case unmw sends an alert for
   closed_roof_check_report_closed_roof
   continue
  fi
  if [ $CLOSED_ROOF_CHECK__N_PROBLEM -gt 0 ] && [ $CLOSED_ROOF_CHECK__N_OK -lt 2 ];then
   # Fewer than two usable new images: the field cannot be processed
   print_image_date_for_logs_in_case_of_emergency_stop "$CLOSED_ROOF_CHECK__LATEST_IMAGE" >> transient_factory_test31.txt
   if [ $CLOSED_ROOF_CHECK__N_CLOSED -gt 0 ];then
    echo "***** IMAGE PROCESSING ERROR (no stars and no sky light on $CLOSED_ROOF_CHECK__N_CLOSED of $CLOSED_ROOF_CHECK__N_NEW new images, but not on the latest one - was the roof opening?) *****" >> transient_factory.log
    echo "ERROR: no stars and no sky light on $CLOSED_ROOF_CHECK__N_CLOSED of $CLOSED_ROOF_CHECK__N_NEW new images of the field $FIELD, but the latest image $(basename "$CLOSED_ROOF_CHECK__LATEST_IMAGE") is not dark (was the roof opening during the image series?):$CLOSED_ROOF_CHECK__PROBLEM_IMAGES" | tee -a transient_factory_test31.txt
   elif [ $CLOSED_ROOF_CHECK__N_PARTLY_DARK -gt 0 ];then
    echo "***** IMAGE PROCESSING ERROR (a part of the field of view gets no sky light on $CLOSED_ROOF_CHECK__N_PARTLY_DARK of $CLOSED_ROOF_CHECK__N_NEW new images - roof partly closed or moving? obstruction?) *****" >> transient_factory.log
    echo "ERROR: a part of the field of view gets no sky light on $CLOSED_ROOF_CHECK__N_PARTLY_DARK of $CLOSED_ROOF_CHECK__N_NEW new images of the field $FIELD (roof partly closed or moving? obstruction?):$CLOSED_ROOF_CHECK__PROBLEM_IMAGES" | tee -a transient_factory_test31.txt
   elif [ $CLOSED_ROOF_CHECK__NO_STARS_DARK_LEVEL_UNKNOWN -eq 1 ];then
    echo "***** IMAGE PROCESSING ERROR (no stars on $CLOSED_ROOF_CHECK__N_NO_STARS of $CLOSED_ROOF_CHECK__N_NEW new images - closed roof or thick clouds? no matching dark frame to tell) *****" >> transient_factory.log
    echo "ERROR: no stars on $CLOSED_ROOF_CHECK__N_NO_STARS of $CLOSED_ROOF_CHECK__N_NEW new images of the field $FIELD (closed roof or thick clouds? there is no matching dark frame to tell them apart):$CLOSED_ROOF_CHECK__PROBLEM_IMAGES" | tee -a transient_factory_test31.txt
   else
    echo "***** IMAGE PROCESSING ERROR (no stars on $CLOSED_ROOF_CHECK__N_NO_STARS of $CLOSED_ROOF_CHECK__N_NEW new images while the sky background is bright - thick clouds? fog? dew? light inside the dome?) *****" >> transient_factory.log
    echo "ERROR: no stars on $CLOSED_ROOF_CHECK__N_NO_STARS of $CLOSED_ROOF_CHECK__N_NEW new images of the field $FIELD while the background is well above the dark level (thick clouds? fog? dew? light inside the dome?):$CLOSED_ROOF_CHECK__PROBLEM_IMAGES" | tee -a transient_factory_test31.txt
   fi
   echo "###################################################################################" >> transient_factory.log
   continue
  fi
  if [ $CLOSED_ROOF_CHECK__N_PROBLEM -gt 0 ];then
   echo "WARNING: no stars, or a part of the field of view gets no sky light, on $CLOSED_ROOF_CHECK__N_PROBLEM of $CLOSED_ROOF_CHECK__N_NEW new images of the field $FIELD:$CLOSED_ROOF_CHECK__PROBLEM_IMAGES" | tee -a transient_factory_test31.txt
  fi
  echo "closed-roof-check OK" | tee -a transient_factory_test31.txt
 fi # if [ "$CHECK_FOR_CLOSED_ROOF" = "yes" ] && [ -x util/detect_closed_roof ];then
 #
 # $NUMBER_OF_SECOND_EPOCH_IMAGES -lt 2 is handled above
 if [ $NUMBER_OF_SECOND_EPOCH_IMAGES -eq 2 ];then
  SECOND_EPOCH__FIRST_IMAGE=$(ls "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" | head -n1)
  SECOND_EPOCH__SECOND_IMAGE=$(ls "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" | tail -n1)
 elif [ $NUMBER_OF_SECOND_EPOCH_IMAGES -gt 2 ];then
  # There are more than two second-epoch images - do a preliminary VaST run to choose the two images with best seeing
  cp -v "$SEXTRACTOR_CONFIG_BRIGHTSTARPASS" default.sex >> transient_factory_test31.txt 2>&1
  echo "Preliminary VaST run on the second-epoch images only" | tee -a transient_factory_test31.txt
  # --type 2 zero-point-only magnitude calibration requires fewer matched stars - useful for oblybrigthstars SE settings on very bright twilight images
  echo "./vast --type 2 $VAST_OPTION_NOFLAGIMAGE --autoselectrefimage --matchstarnumber 100 --UTC --nofind --failsafe --nomagsizefilter --noerrorsrescale --notremovebadimages --no_guess_saturation_limit"  "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" | tee -a transient_factory_test31.txt
  ./vast --type 2 $VAST_OPTION_NOFLAGIMAGE --autoselectrefimage --matchstarnumber 100 --UTC --nofind --failsafe --nomagsizefilter --noerrorsrescale --notremovebadimages --no_guess_saturation_limit  "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" > prelim_vast_run.log 2>&1  
  echo "wait" | tee -a transient_factory_test31.txt
  wait
  ## Special test for stuck camera ##
  if [ -s vast_image_details.log ];then
   N_SAME_IMAGE=$(grep -c ' rotation= 180.000 ' vast_image_details.log)
   if [ $N_SAME_IMAGE -gt 1 ];then
    # Save image date for it to be displayed in the summary file
    print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
    # Stuck camera
    #echo "ERROR the camera is stuck repeatedly sending the same image!"
    echo "***** ACTION NEEDED - RESET CAMERA!!! *****   IMAGE PROCESSING ERROR (stuck camera repeatedly sending the same image) " >> transient_factory.log
    echo "###################################################################################" >> transient_factory.log
    echo "ERROR the camera is stuck repeatedly sending the same image!" | tee -a transient_factory_test31.txt
    rm -f prelim_vast_run.log
    continue
   fi
  fi
  grep 'Bad reference image...' prelim_vast_run.log >> transient_factory.log
  if [ $? -eq 0 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   # Bad reference image
   #echo "ERROR clouds on second-epoch images?"
   echo "***** IMAGE PROCESSING ERROR (clouds?) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   echo "ERROR clouds on second-epoch images?" | tee -a transient_factory_test31.txt
   rm -f prelim_vast_run.log
   continue
  fi
  if [ -f prelim_vast_run.log ];then
   rm -f prelim_vast_run.log
  fi
  if [ ! -s vast_summary.log ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   echo "ERROR: vast_summary.log is not created during the preliminary VaST run" | tee -a transient_factory_test31.txt
   continue
  fi
  N_PROCESSED_IMAGES_PRELIM_RUN=$(grep 'Images processed' vast_summary.log | awk '{print $3}')
  if [ $N_PROCESSED_IMAGES_PRELIM_RUN -lt 2 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   #echo "ERROR processing second-epoch images!"
   echo "***** IMAGE PROCESSING ERROR (preliminary VaST run) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   echo "ERROR processing second-epoch images (preliminary VaST run 01)!" | tee -a transient_factory_test31.txt
   continue   
  fi
  N_PROCESSED_IMAGES_PRELIM_RUN=$(grep 'Images used for photometry' vast_summary.log | awk '{print $5}')
  if [ $N_PROCESSED_IMAGES_PRELIM_RUN -lt 2 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   #echo "ERROR processing second-epoch images!"
   echo "***** IMAGE PROCESSING ERROR (preliminary VaST run) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   echo "ERROR processing second-epoch images (preliminary VaST run 02)!" | tee -a transient_factory_test31.txt
   continue   
  fi
  if [ ! -s vast_image_details.log ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   echo "ERROR: vast_image_details.log is not created (preliminary VaST run)" | tee -a transient_factory_test31.txt
   continue
  fi
  # we can't print the content of vast_image_details.log to transient_factory_test31.txt
  # as it may contain status=ERROR message that will trigger the log parser
  #echo "___ vast_image_details.log from the preliminary VaST run ___" >> transient_factory_test31.txt
  #cat vast_image_details.log >> transient_factory_test31.txt
  #
  # column 9 in vast_image_details.log is the aperture size in pixels
  #### In the following the exclusion of ' ap=  0.0 ' ' ap= 99.0 ' ' status=ERROR ' is needed to handle the case where one new image is bad while the other two are good.
  ### ===> APERTURE LIMITS HARDCODED HERE <===
  #NUMBER_OF_IMAGES_WITH_REASONABLE_SEEING=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk '{if ( $9 > 2 ) print }' | awk '{if ( $9 < 8.5 ) print }' | wc -l)
  #NUMBER_OF_IMAGES_WITH_REASONABLE_SEEING=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk '{if ( $9 > 2 ) print }' | awk -v var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 < var ) print }' | wc -l)
  NUMBER_OF_IMAGES_WITH_REASONABLE_SEEING=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print }' | wc -l)
  if [ $NUMBER_OF_IMAGES_WITH_REASONABLE_SEEING -lt 2 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   #echo "ERROR: seeing on second-epoch images is out of range - ap. size outside ($FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX,$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX) pix. range"
   echo "***** ERROR: seeing on second-epoch images is out of range *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   echo "ERROR: seeing on second-epoch images is out of range - ap. size outside ($FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX,$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX) pix. range" | tee -a transient_factory_test31.txt
   # We are throwing ERROR message anyway, so it's OK to print out vast_image_details.log content that may include the word 'ERROR'
   cat vast_image_details.log >> transient_factory_test31.txt
   continue
  fi
  # Many (like 1 in 3) images are affected by bad tracking and bad pointing (being centered away from the target field center)
  # Bad tracking will result in elongated stars and degraded "seeing"
  ###### All that sounds reasonable but doesn't do any good to pass NMW_find_NovaCas21_test
  # Check if the seeing (reflected in the aperture size) is the same for the three images
  SEEING_AP_FIRST_IMG=$(grep 'status=OK' vast_image_details.log | awk '{if ( $9 > 2 ) print $9}' | head -n1)
  N_IMAGES_WITH_EXACTLY_THIS_SEEING_AP=$(grep 'status=OK' vast_image_details.log | awk '{if ( $9 > 2 ) print $9}' | grep -c "$SEEING_AP_FIRST_IMG")
  if [ $N_IMAGES_WITH_EXACTLY_THIS_SEEING_AP -eq $NUMBER_OF_IMAGES_WITH_REASONABLE_SEEING ];then
   # Consider a special case where the seeing is the same to within 0.1pix on all three images
   # Sort the images on JD and take the two latest ones assuming it's the first image that is most likely affected by bad pointing
   echo "INFO: same seeing for all $NUMBER_OF_IMAGES_WITH_REASONABLE_SEEING images with reasonable seeing" | tee -a transient_factory_test31.txt
   # Take the second-to-last image as SECOND_EPOCH__FIRST_IMAGE
   ### ===> APERTURE LIMITS HARDCODED HERE <===
   #SECOND_EPOCH__FIRST_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk '{if ( $9 > 2 ) print }' | awk '{if ( $9 < 8.5 ) print }' | sort -nk7 | tail -n2 | head -n1 | awk '{print $17}')
   SECOND_EPOCH__FIRST_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print }' | sort -nk7 | tail -n2 | head -n1 | awk '{print $17}')
   # Take the last image as SECOND_EPOCH__SECOND_IMAGE
   ### ===> APERTURE LIMITS HARDCODED HERE <===
   #SECOND_EPOCH__SECOND_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk '{if ( $9 > 2 ) print }' | awk '{if ( $9 < 8.5 ) print }' | sort -nk7 | tail -n1 | awk '{print $17}')
   SECOND_EPOCH__SECOND_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print }' | sort -nk7 | tail -n1 | awk '{print $17}')
  else
   # Consider the usual case where the seeing is somewhat different - pick the two images with the best seeing
   echo "INFO: selecting two second-epoch images with best seeing (using aperture size as a proxy for seeing)" | tee -a transient_factory_test31.txt
   cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print }' | sort -nk9 | tee -a transient_factory_test31.txt
   #### In the following the exclusion of ' ap=  0.0 ' ' ap= 99.0 ' ' status=ERROR ' is needed to handle the case where one new image is bad while the other two are good.
   ### ===> APERTURE LIMITS HARDCODED HERE <===
   #SECOND_EPOCH__FIRST_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk '{if ( $9 > 2 ) print }' | awk '{if ( $9 < 8.5 ) print }' | sort -nk9 | head -n1 | awk '{print $17}')
   SECOND_EPOCH__FIRST_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print }' | sort -nk9 | head -n1 | awk '{print $17}')
   ### ===> APERTURE LIMITS HARDCODED HERE <===
   #SECOND_EPOCH__SECOND_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk '{if ( $9 > 2 ) print }' | awk '{if ( $9 < 8.5 ) print }' | sort -nk9 | head -n2 | tail -n1 | awk '{print $17}')
   SECOND_EPOCH__SECOND_IMAGE=$(cat vast_image_details.log | grep -v -e ' ap=  0.0 ' -e ' ap= 99.0 ' -e ' status=ERROR ' | awk -v min_var="$FILTER_BAD_IMG__MIN_APERTURE_STAR_SIZE_PIX" -v max_var="$FILTER_BAD_IMG__MAX_APERTURE_STAR_SIZE_PIX" '{if ( $9 > min_var && $9 < max_var ) print }' | sort -nk9 | head -n2 | tail -n1 | awk '{print $17}')
  fi
  # Make sure SECOND_EPOCH__FIRST_IMAGE and SECOND_EPOCH__SECOND_IMAGE are set
  if [ -z "$SECOND_EPOCH__FIRST_IMAGE" ];then
   echo "ERROR: SECOND_EPOCH__FIRST_IMAGE is not defined!" | tee -a transient_factory_test31.txt
   cat vast_image_details.log >> transient_factory_test31.txt
   continue
  fi
  if [ -z "$SECOND_EPOCH__SECOND_IMAGE" ];then
   echo "ERROR: SECOND_EPOCH__SECOND_IMAGE is not defined!" | tee -a transient_factory_test31.txt
   cat vast_image_details.log >> transient_factory_test31.txt
   continue
  fi
  if [ "$SECOND_EPOCH__FIRST_IMAGE" = "$SECOND_EPOCH__SECOND_IMAGE" ];then
   echo "ERROR: SECOND_EPOCH__FIRST_IMAGE = SECOND_EPOCH__SECOND_IMAGE" | tee -a transient_factory_test31.txt
   cat vast_image_details.log >> transient_factory_test31.txt
   continue
  fi
  # If the brightness of the two images differs too much (the passing-clouds
  # check below), another pair of the second-epoch images may replace them
  choose_second_epoch_pair_for_passing_clouds_check
  echo "SECOND_EPOCH__FIRST_IMAGE= $SECOND_EPOCH__FIRST_IMAGE" | tee -a transient_factory_test31.txt
  echo "SECOND_EPOCH__SECOND_IMAGE= $SECOND_EPOCH__SECOND_IMAGE" | tee -a transient_factory_test31.txt
  ###
  # Check for elliptical star images (tracking error)
  SE_CATALOG_FOR_SECOND_EPOCH__FIRST_IMAGE=$(grep "$SECOND_EPOCH__FIRST_IMAGE" vast_images_catalogs.log | awk '{print $1}')
  MEDIAN_DIFFERENCE_AminusB_PIX=$(cat "$SE_CATALOG_FOR_SECOND_EPOCH__FIRST_IMAGE" | awk '{print $18-$20}' | util/colstat 2> /dev/null | grep 'MEDIAN=' | awk '{printf "%.2f", $2}')
  ### ===> APERTURE LIMITS HARDCODED HERE <=== (this is median difference in pixels between semi-major and semi-minor axes of the source)
  #TEST=`echo "$MEDIAN_DIFFERENCE_AminusB_PIX < 0.45" | bc -ql`
  #TEST=`echo "$MEDIAN_DIFFERENCE_AminusB_PIX<0.45" | awk -F'<' '{if ( $1 < $2 ) print 1 ;else print 0 }'`
  #TEST=$(echo "$MEDIAN_DIFFERENCE_AminusB_PIX<0.30" | awk -F'<' '{if ( $1 < $2 ) print 1 ;else print 0 }')
  #TEST=$(echo "$MEDIAN_DIFFERENCE_AminusB_PIX<$FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX" | awk -F'<' '{if ( $1 < $2 ) print 1 ;else print 0 }')
  #if [ $TEST -eq 0 ];then
  # # Save image date for it to be displayed in the summary file
  # print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT" >> transient_factory_test31.txt
  # echo "ERROR: tracking error (elongated stars), median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__FIRST_IMAGE)" >> transient_factory_test31.txt
  # continue
  #else
  # echo "The star elongation is within the allowed range: median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__FIRST_IMAGE)" >> transient_factory_test31.txt
  #fi
  if awk -v x="$MEDIAN_DIFFERENCE_AminusB_PIX" -v y="$FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX" 'BEGIN {exit !(x>y)}'; then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   echo "ERROR: tracking error (elongated stars), median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__FIRST_IMAGE)" | tee -a transient_factory_test31.txt
   continue
  else
   echo "The star elongation is within the allowed range: median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__FIRST_IMAGE)" | tee -a transient_factory_test31.txt
  fi
  #
  SE_CATALOG_FOR_SECOND_EPOCH__SECOND_IMAGE=$(grep "$SECOND_EPOCH__SECOND_IMAGE" vast_images_catalogs.log | awk '{print $1}')
  MEDIAN_DIFFERENCE_AminusB_PIX=$(cat "$SE_CATALOG_FOR_SECOND_EPOCH__SECOND_IMAGE" | awk '{print $18-$20}' | util/colstat 2> /dev/null | grep 'MEDIAN=' | awk '{printf "%.2f", $2}')
  ### ===> APERTURE LIMITS HARDCODED HERE <=== (this is median difference in pixels between semi-major and semi-minor axes of the source)
  #TEST=$(echo "$MEDIAN_DIFFERENCE_AminusB_PIX<0.30" | awk -F'<' '{if ( $1 < $2 ) print 1 ;else print 0 }')
  #TEST=$(echo "$MEDIAN_DIFFERENCE_AminusB_PIX<$FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX" | awk -F'<' '{if ( $1 < $2 ) print 1 ;else print 0 }')
  #if [ $TEST -eq 0 ];then
  # # Save image date for it to be displayed in the summary file
  # print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT" >> transient_factory_test31.txt
  # echo "ERROR: tracking error (elongated stars) median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__SECOND_IMAGE)" >> transient_factory_test31.txt
  # continue
  #else
  # echo "The star elongation is within the allowed range: median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__SECOND_IMAGE)" >> transient_factory_test31.txt
  #fi
  if awk -v x="$MEDIAN_DIFFERENCE_AminusB_PIX" -v y="$FILTER_BAD_IMG__MAX_ELONGATION_AminusB_PIX" 'BEGIN {exit !(x>y)}'; then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   echo "ERROR: tracking error (elongated stars) median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__SECOND_IMAGE)" | tee -a transient_factory_test31.txt
   continue
  else
   echo "The star elongation is within the allowed range: median(A-B)=$MEDIAN_DIFFERENCE_AminusB_PIX pix  $(basename $SECOND_EPOCH__SECOND_IMAGE)" | tee -a transient_factory_test31.txt
  fi

  ###
 fi # above was the procedure for handling more than two second-epoch images
 
 # Report the altitude and azimuth at the time of imaging if the FITS headers
 # record it. Both the two-image path and the more-than-two-images path above
 # arrive here with SECOND_EPOCH__FIRST_IMAGE and SECOND_EPOCH__SECOND_IMAGE set.
 report_second_epoch_image_altaz "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE"
 
 ################################
 # check mean image value ratio, if asked to do so by setting $MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO
 if [ -n "$MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO" ];then
  #
  REFERENCE_EPOCH__FIRST_IMAGE_STATS=$(util/imstat_vast_fast "$REFERENCE_EPOCH__FIRST_IMAGE" 2> /dev/null)
  REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE=$(echo "$REFERENCE_EPOCH__FIRST_IMAGE_STATS" | grep ' MEAN= ' | awk '{print $2}')
  REFERENCE_EPOCH__FIRST_IMAGE_SD=$(echo "$REFERENCE_EPOCH__FIRST_IMAGE_STATS" | grep ' SD= ' | awk '{print $2}')
  #
  SECOND_EPOCH__FIRST_IMAGE_STATS=$(util/imstat_vast_fast "$SECOND_EPOCH__FIRST_IMAGE" 2> /dev/null)
  SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE=$(echo "$SECOND_EPOCH__FIRST_IMAGE_STATS" | grep ' MEAN= ' | awk '{print $2}')
  SECOND_EPOCH__FIRST_IMAGE_SD=$(echo "$SECOND_EPOCH__FIRST_IMAGE_STATS" | grep ' SD= ' | awk '{print $2}')
  #
  SECOND_EPOCH__SECOND_IMAGE_STATS=$(util/imstat_vast_fast "$SECOND_EPOCH__SECOND_IMAGE" 2> /dev/null)
  SECOND_EPOCH__SECOND_IMAGE_MEAN_VALUE=$(echo "$SECOND_EPOCH__SECOND_IMAGE_STATS" | grep ' MEAN= ' | awk '{print $2}')
  SECOND_EPOCH__SECOND_IMAGE_SD=$(echo "$SECOND_EPOCH__SECOND_IMAGE_STATS" | grep ' SD= ' | awk '{print $2}')
  #
  if [ -n "$REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE" ] && [ -n "$SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE" ];then
   echo "----------------------------------------------" | tee -a transient_factory_test31.txt
   echo "INFO: REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE= $REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE" | tee -a transient_factory_test31.txt
   echo "INFO:         REFERENCE_EPOCH__FIRST_IMAGE_SD= $REFERENCE_EPOCH__FIRST_IMAGE_SD" | tee -a transient_factory_test31.txt
   echo "INFO:    SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE= $SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE" | tee -a transient_factory_test31.txt
   echo "INFO:            SECOND_EPOCH__FIRST_IMAGE_SD= $SECOND_EPOCH__FIRST_IMAGE_SD" | tee -a transient_factory_test31.txt
   echo "INFO:   SECOND_EPOCH__SECOND_IMAGE_MEAN_VALUE= $SECOND_EPOCH__SECOND_IMAGE_MEAN_VALUE" | tee -a transient_factory_test31.txt
   echo "INFO:           SECOND_EPOCH__SECOND_IMAGE_SD= $SECOND_EPOCH__SECOND_IMAGE_SD" | tee -a transient_factory_test31.txt
   echo "----------------------------------------------" | tee -a transient_factory_test31.txt
   # Both ratios below divide by a measured image statistic that may legitimately
   # be zero - the mean of a background-subtracted stacked reference image, or the
   # SD of a flat/blank frame. GNU Awk treats division by zero as a FATAL error,
   # so an unguarded division does not merely print a wrong number: awk dies, the
   # value comes out empty and the log fills with "fatal: division by zero
   # attempted". Guard the divisor and report the ratio as undefined instead.
   echo "INFO:      ref_to_second_epoch_img_mean_ratio= "$(echo "$REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE $SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE" | awk '{if ( $1 == 0 ) print "undefined (the reference image mean value is zero)"; else print $2/$1}') | tee -a transient_factory_test31.txt
   SECOND_EPOCH__SD_ratio=$(echo "$SECOND_EPOCH__FIRST_IMAGE_SD $SECOND_EPOCH__SECOND_IMAGE_SD" | awk '{A=$1; B=$2; if ( B == 0 ) {printf "undefined"; exit} result=(A > B ? (A - B) : (B - A)) / B; printf "%.3f", result}')
   echo "INFO:                  SECOND_EPOCH__SD_ratio= $SECOND_EPOCH__SD_ratio" | tee -a transient_factory_test31.txt
   # Check ratio of the mean image values against the user-specified threshold.
   # This comparison assumes the reference image has a sky background comparable
   # to the new image. That is false for a background-subtracted reference - a
   # stacked reference image has a mean level near zero, so ANY normal new frame
   # looks "too bright" next to it (seen with the NMW-TexasTech stacks: new mean
   # 2652 against reference mean 10.2, i.e. a ratio of 259 against a threshold
   # of 100). Set DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK=yes to skip just this
   # relative test; the absolute MAX_NEW_IMG_MEAN_VALUE limit and the
   # passing-clouds SD checks below keep working, which is why this is a
   # separate switch rather than simply leaving
   # MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO unset (that would disable all of them).
   if [ "$DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK" = "yes" ];then
    echo "INFO: the new-to-reference mean image value ratio check is disabled (DISABLE_NEW_TO_REF_MEAN_IMG_RATIO_CHECK=yes) - expected with a background-subtracted reference image" | tee -a transient_factory_test31.txt
   elif awk -v maxratio="$MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO" -v ref="$REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE" -v second="$SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE" 'BEGIN {if (second > maxratio * ref) exit 0; exit 1}'; then
    print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
    echo "ERROR: bright background on new image  $SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE > $MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO * $REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE" | tee -a transient_factory_test31.txt
    continue
   fi # awk ...
   # Check the mean value itself (if this filter is defined)
   if [ -n "$MAX_NEW_IMG_MEAN_VALUE" ];then
    if awk -v max="$MAX_NEW_IMG_MEAN_VALUE" -v second="$SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE" 'BEGIN {if (second > max) exit 0; exit 1}'; then
     print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
     echo "ERROR: bright background on new image  $SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE > $MAX_NEW_IMG_MEAN_VALUE" | tee -a transient_factory_test31.txt
     continue
    fi # awk ... 
   fi
   # Check the ratio of standard deviations of the second-epoch images (a large change may indicate passing clouds)
   if [ -n "$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS" ] && [ -n "$SECOND_EPOCH__FIRST_IMAGE_SD" ] && [ -n "$SECOND_EPOCH__SECOND_IMAGE_SD" ]; then
    # A zero SD makes the ratio undefined; GNU Awk would die with a fatal
    # division-by-zero error and its exit status 2 would read here as "the
    # ratio exceeded the threshold", aborting the field with a bogus
    # "passing clouds" message. Skip the test instead - a flat frame is caught
    # by the blank-image checks, not by this one.
    echo "$SECOND_EPOCH__FIRST_IMAGE_SD $SECOND_EPOCH__SECOND_IMAGE_SD $MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS" | awk '{A=$1; B=$2; C=$3; if ( B == 0 ) exit 0; result=(A > B ? (A - B) : (B - A)) / B; exit (result < C ? 0 : 1)}'
    if [ $? -ne 0 ];then
     print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
     echo "ERROR: passing clouds (SD ratio=$SECOND_EPOCH__SD_ratio hard threshold=$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS)" | tee -a transient_factory_test31.txt
     continue
    fi
   fi
   # Same as above, but soft limit (throw error but don't stop)
   if [ -n "$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT" ] && [ -n "$SECOND_EPOCH__FIRST_IMAGE_SD" ] && [ -n "$SECOND_EPOCH__SECOND_IMAGE_SD" ]; then
    # same zero-SD guard as the hard limit above
    echo "$SECOND_EPOCH__FIRST_IMAGE_SD $SECOND_EPOCH__SECOND_IMAGE_SD $MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT" | awk '{A=$1; B=$2; C=$3; if ( B == 0 ) exit 0; result=(A > B ? (A - B) : (B - A)) / B; exit (result < C ? 0 : 1)}'
    if [ $? -ne 0 ];then
     #print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT" >> transient_factory_test31.txt
     echo "ERROR: passing clouds (SD ratio=$SECOND_EPOCH__SD_ratio soft threshold=$MAX_SD_RATIO_OF_SECOND_EPOCH_IMGS_SOFT_LIMIT)" | tee -a transient_factory_test31.txt
     # Don't stop on soft limit
     #continue
    fi
   fi
   echo "----------------------------------------------" | tee -a transient_factory_test31.txt
  else
   # util/imstat_vast_fast has its stderr discarded above, so a reference or new
   # image it cannot read leaves the mean value empty and silently takes ALL of
   # the checks in this block with it - the bright-background limits and both
   # passing-clouds tests. Say so rather than letting a field sail through
   # unchecked; stacked reference images are new files and are exactly the kind
   # of input worth noticing this on.
   echo "WARNING: could not measure the mean image value (reference= '$REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE' new= '$SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE') - the bright-background and passing-clouds checks are ALL skipped for this field" | tee -a transient_factory_test31.txt
  fi # if [ -n "$REFERENCE_EPOCH__FIRST_IMAGE_MEAN_VALUE" ] && [ -n "$SECOND_EPOCH__FIRST_IMAGE_MEAN_VALUE" ];then
 fi # if [ -n "$MAX_NEW_TO_REF_MEAN_IMG_VALUE_RATIO" ];then
 
 ################################
 # double-check the files
 for FILE_TO_CHECK in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ;do
  ls "$FILE_TO_CHECK" 
  if [ $? -ne 0 ];then
   echo "ERROR opening file $FILE_TO_CHECK" 1>&2
   echo "ERROR opening file $FILE_TO_CHECK"
  fi
 done | grep "ERROR opening file"
 if [ $? -eq 0 ];then
  # Save image date for it to be displayed in the summary file
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  echo "ERROR processing the image series: ls failed on one of the input images" | tee -a transient_factory_test31.txt
  continue
 fi
 ################################
 
 # I guess we should be including the calibration attempt here resetting SECOND_EPOCH__FIRST_IMAGE and SECOND_EPOCH__SECOND_IMAGE
 ################################
 echo "Calibration settings: DARK_FRAMES_DIR_OR_FILE=$DARK_FRAMES_DIR_OR_FILE FLAT_FIELD_DIR_OR_FILE=$FLAT_FIELD_DIR_OR_FILE" | tee -a transient_factory_test31.txt
 CALIBRATED_SECOND_EPOCH__FIRST_IMAGE=$(try_to_calibrate_the_input_frame "$SECOND_EPOCH__FIRST_IMAGE" 2>> transient_factory_test31.txt)
 if [ $? -eq 0 ];then
  if [ -n "$CALIBRATED_SECOND_EPOCH__FIRST_IMAGE" ];then
   echo "Using calibrated image CALIBRATED_SECOND_EPOCH__FIRST_IMAGE=$CALIBRATED_SECOND_EPOCH__FIRST_IMAGE" | tee -a transient_factory_test31.txt
   SECOND_EPOCH__FIRST_IMAGE="$CALIBRATED_SECOND_EPOCH__FIRST_IMAGE"
  fi
 fi
 CALIBRATED_SECOND_EPOCH__SECOND_IMAGE=$(try_to_calibrate_the_input_frame "$SECOND_EPOCH__SECOND_IMAGE" 2>> transient_factory_test31.txt)
 if [ $? -eq 0 ];then
  if [ -n "$CALIBRATED_SECOND_EPOCH__SECOND_IMAGE" ];then
   echo "Using calibrated image CALIBRATED_SECOND_EPOCH__SECOND_IMAGE=$CALIBRATED_SECOND_EPOCH__SECOND_IMAGE" | tee -a transient_factory_test31.txt
   SECOND_EPOCH__SECOND_IMAGE="$CALIBRATED_SECOND_EPOCH__SECOND_IMAGE"
   
   # Display the dark and falt frames in the log
   echo "Dark frame used to calibrate the second-epoch images:<br>" >> transient_factory_test31.txt
   if [ -s "transient_report/dark.png" ];then
    echo "<img src=\"dark.png\"><br>" >> transient_factory_test31.txt
   else
    echo "<b>No good dark!</b><br>" >> transient_factory_test31.txt
   fi
   echo "Flat field used to calibrate the second-epoch images:<br>" >> transient_factory_test31.txt
   if [ -s "transient_report/flat.png" ];then
    echo "<img src=\"flat.png\"><br>" >> transient_factory_test31.txt
   else
    echo "<b>No good flat!</b><br>" >> transient_factory_test31.txt
   fi
   #
   
  fi
 fi
 echo "after the calibration attempt:
SECOND_EPOCH__FIRST_IMAGE=$SECOND_EPOCH__FIRST_IMAGE
SECOND_EPOCH__SECOND_IMAGE=$SECOND_EPOCH__SECOND_IMAGE" | tee -a transient_factory_test31.txt
 ################################

 

 ################################
 # triple-check the files as they may have been altered by calibration
 for FILE_TO_CHECK in "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ;do
  ls "$FILE_TO_CHECK" 
  if [ $? -ne 0 ];then
   echo "ERROR opening file $FILE_TO_CHECK" 1>&2
   echo "ERROR opening file $FILE_TO_CHECK"
  fi
 done | grep "ERROR opening file"
 if [ $? -eq 0 ];then
  # Save image date for it to be displayed in the summary file
  print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
  echo "ERROR processing the image series: ls failed on one of the second-epoch images" | tee -a transient_factory_test31.txt
  continue
 fi
 ################################

 if [ -n "$CALIBRATED_SECOND_EPOCH__FIRST_IMAGE" ] && [ -n "$CALIBRATED_SECOND_EPOCH__SECOND_IMAGE" ];then
  # Make image previews
  echo "Previews of the CALIBRATED second-epoch images:<br>" >> transient_factory_test31.txt
  for FITS_IMAGE_TO_PREVIEW in "$CALIBRATED_SECOND_EPOCH__FIRST_IMAGE" "$CALIBRATED_SECOND_EPOCH__SECOND_IMAGE" ;do
   BASENAME_FITS_IMAGE_TO_PREVIEW=$(basename "$FITS_IMAGE_TO_PREVIEW")
   PREVIEW_IMAGE="$BASENAME_FITS_IMAGE_TO_PREVIEW"_preview.png
   ######
   if [ -n "$MAKE_PNG_PLOTS" ];then
    if [ "$MAKE_PNG_PLOTS" == "yes" ];then
     if [ ! -f transient_report/"$PREVIEW_IMAGE" ];then
      # Check if the FITS image is still there (if not - report a warning and let the thing crash later)
      if [ ! -f "$FITS_IMAGE_TO_PREVIEW" ];then
       echo "WARNING from $0: missing FITS file for PNG preview generation $FITS_IMAGE_TO_PREVIEW" | tee -a transient_factory_test31.txt
      fi
      if [ ! -s "$FITS_IMAGE_TO_PREVIEW" ];then
       echo "WARNING from $0: empty FITS file for PNG preview generation $FITS_IMAGE_TO_PREVIEW" | tee -a transient_factory_test31.txt
      fi
      # Generate full-frame image previews
      # !!! image size needs to match the one set in util/transients/make_report_in_HTML.sh !!!
      export PGPLOT_PNG_WIDTH=1000 ; export PGPLOT_PNG_HEIGHT=1000
      max_attempts=3
      attempt=1
      success=false
      while [ $attempt -le $max_attempts ]; do
       if [ -s "transient_report/$PREVIEW_IMAGE" ];then
        # not printing 'already exist' to stdout to avoid bloating the filtering log
        success=true
        break
       fi
       if util/fits2png "$FITS_IMAGE_TO_PREVIEW" &> /dev/null; then
        source_file="$(basename ${FITS_IMAGE_TO_PREVIEW%.*}).png"
        dest_file="transient_report/$PREVIEW_IMAGE"
        
        # Check if the source file exists
        if [ -f "$source_file" ]; then
         if mv -v "$source_file" "$dest_file"; then
          echo "Successfully moved $source_file to $dest_file"
          success=true
          break
         else
          echo "WARNING from $0: Move failed. Source $source_file exists: Yes. Destination dir exists: $([ -d transient_report ] && echo 'Yes' || echo 'No')." | tee -a transient_factory_test31.txt
         fi
        else
         echo "WARNING from $0: $source_file was not created. Retrying..." | tee -a transient_factory_test31.txt
        fi
       else
        echo "WARNING from $0: fits2png failed for $FITS_IMAGE_TO_PREVIEW" | tee -a transient_factory_test31.txt
       fi
       # Increment attempt counter and sleep before retry
       attempt=$((attempt + 1))
       if [ $attempt -le $max_attempts ]; then
        echo "Retrying (attempt $attempt of $max_attempts)..." | tee -a transient_factory_test31.txt
        sleep 5
       fi
      done
      if [ "$success" = false ]; then
       echo "ERROR in $0: Failed to create or move PNG file after $max_attempts attempts" | tee -a transient_factory_test31.txt
      fi
      unset PGPLOT_PNG_WIDTH ; unset PGPLOT_PNG_HEIGHT
     fi # if [ ! -f transient_report/$PREVIEW_IMAGE ];then
    fi
   fi
   ######
   echo "<br>$BASENAME_FITS_IMAGE_TO_PREVIEW<br><img src=\"$PREVIEW_IMAGE\"><br>" >> transient_factory_test31.txt
  done
  echo "<br>" >> transient_factory_test31.txt
 fi

 
 ###############################################
 # Update neverexclude_list.txt
 if [ -f "$NMW_CALIBRATION/neverexclude_list.txt" ];then
  echo "Updating neverexclude_list.txt" | tee -a transient_factory_test31.txt
  cp -v "$NMW_CALIBRATION/neverexclude_list.txt" . 2>&1 | tee -a transient_factory_test31.txt
 elif [ -f ../neverexclude_list.txt ];then
  echo "Updating neverexclude_list.txt" | tee -a transient_factory_test31.txt
  cp -v ../neverexclude_list.txt . 2>&1 | tee -a transient_factory_test31.txt
 fi
 ###############################################
 # We may have images from two different cameras that require two different bad region lists
 # ./Nazar_bad_region.lst and ../bad_region.lst
 echo "Choosing bad regions list" | tee -a transient_factory_test31.txt
 # Set custom bad_region.lst if there is one
 # the camera name should be present in the input file (directory) name
 KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE=0
 echo "$SECOND_EPOCH__FIRST_IMAGE" | grep -q -e "Nazar" -e "nazar" -e "NAZAR"
 if [ $? -eq 0 ];then
  KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE=1
  if [ -f ../Nazar_bad_region.lst ];then
   cp -v ../Nazar_bad_region.lst bad_region.lst >> transient_factory_test31.txt 2>&1
  fi
 fi
 echo "$SECOND_EPOCH__FIRST_IMAGE" | grep -q -e "Planeta" -e "planeta" -e "PLANETA"
 if [ $? -eq 0 ];then
  KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE=1
  if [ -f ../Planeta_bad_region.lst ];then
   cp -v ../Planeta_bad_region.lst bad_region.lst >> transient_factory_test31.txt 2>&1
  fi
 fi
 echo "$SECOND_EPOCH__FIRST_IMAGE" | grep -q -e "Stas" -e "stas" -e "STAS"
 if [ $? -eq 0 ];then
  KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE=1
  if [ -f ../Stas_bad_region.lst ];then
   cp -v ../Stas_bad_region.lst bad_region.lst >> transient_factory_test31.txt 2>&1
  fi
 fi
 echo "$SECOND_EPOCH__FIRST_IMAGE" | grep -q -e "STL-11000M" -e "NMW-STL"
 if [ $? -eq 0 ];then
  KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE=1
  if [ -f ../STL_bad_region.lst ];then
   cp -v ../STL_bad_region.lst bad_region.lst >> transient_factory_test31.txt 2>&1
  fi
 fi
 if [ -n "$BAD_REGION_FILE" ];then
  if [ -f "$BAD_REGION_FILE" ];then
   KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE=1
   cp -v "$BAD_REGION_FILE" bad_region.lst >> transient_factory_test31.txt 2>&1
  fi
 fi
 if [ $KNOW_THIS_CAMERA_NAME_FOR_BAD_REGION_FILE -eq 0 ];then
  if [ -f ../bad_region.lst ];then
   cp -v ../bad_region.lst . >> transient_factory_test31.txt 2>&1
  else
   echo "No bad regions file found ../bad_region.lst" | tee -a transient_factory_test31.txt
  fi
 fi
 ###############################################
 # Bad region file for shutterless camera
 if [ "$CAMERA_SETTINGS" = "ED80__Black" ];then
  echo "Writing a special bad_region.lst for shutterless camera $CAMERA_SETTINGS" | tee -a transient_factory_test31.txt
  cp -v bad_region.lst_default bad_region.lst >> transient_factory_test31.txt 2>&1
  lib/shutterless_bad_regions_hack "$REFERENCE_EPOCH__FIRST_IMAGE" >> bad_region.lst
  lib/shutterless_bad_regions_hack "$REFERENCE_EPOCH__SECOND_IMAGE" >> bad_region.lst
  lib/shutterless_bad_regions_hack "$SECOND_EPOCH__FIRST_IMAGE" >> bad_region.lst
  lib/shutterless_bad_regions_hack "$SECOND_EPOCH__SECOND_IMAGE" >> bad_region.lst
  cat bad_region.lst | tee -a transient_factory_test31.txt
 fi
 ###############################################

 # We need a local exclusion list not to find the same things in multiple SExtractor runs
 # But is this actually the desired behavior? (Some SE runs may or may not have better photometry than others)
 if [ -f exclusion_list_local.txt ];then
  rm -f exclusion_list_local.txt
 fi

 # Allow the pointing check for unmatched second-epoch images to run once per field
 POINTING_CHECK_FOR_UNMATCHED_FIELD_DONE=""

 # Make multiple VaST runs with different SExtractor config files
 ### ===> SExtractor config file <===
 #for SEXTRACTOR_CONFIG_FILE in default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_v4 ;do
 # SEXTRACTOR_CONFIG_FILES_THIS_FIELD is SEXTRACTOR_CONFIG_FILES plus, on the
 # high-priority fields only, SEXTRACTOR_CONFIG_FILES_HIGH_PRIORITY_EXTRA;
 # it is set at the top of the field loop
 for SEXTRACTOR_CONFIG_FILE in $SEXTRACTOR_CONFIG_FILES_THIS_FIELD ;do

  # make sure nothing is left running from the previous run (in case it ended early with 'continue')
  echo "wait" | tee -a transient_factory_test31.txt
  wait
  #
  
  # just to make sure all the child loops will see it
  export SEXTRACTOR_CONFIG_FILE
  
  echo "*------ $SEXTRACTOR_CONFIG_FILE ------*" | tee -a transient_factory_test31.txt
  SEXCONFIG_START_UNIXSEC=$(date +%s)

  ## Set the SExtractor parameters file
  if [ ! -f "$SEXTRACTOR_CONFIG_FILE" ];then
   echo "ERROR finding $SEXTRACTOR_CONFIG_FILE" | tee -a transient_factory_test31.txt
   continue
  fi
  cp -v "$SEXTRACTOR_CONFIG_FILE" default.sex >> transient_factory_test31.txt 2>&1

  # --- SExtractor catalog cache: compute config hash for save section ---
  # Cache loading is handled inside ./vast by lib/restore_cached_sextractor_catalogs.sh
  # (which runs after clean_data.sh, so cached files are not deleted).
  # Here we only compute CONFIG_HASH, needed later by the cache save section.
  CONFIG_HASH=""
  ARTSTAR_REFERENCE_CACHE_PATHS=""
  if [ "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" = "1" ] && [ -d "$NMW_ARTSTAR_REFERENCE_CACHE_DIR" ]; then
   # Give the restore hook only the reference paths. Clear its previous run
   # record so an early VaST exit cannot publish entries from an earlier pass.
   if : > "$NMW_ARTSTAR_REFERENCE_CACHE_DIR/reference-keys"; then
    ARTSTAR_REFERENCE_CACHE_PATHS=$(printf '%s\n%s' "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE")
   fi
  elif [ -n "$VAST_SEXTRACTOR_CACHE_DIR" ] && [ -d "$VAST_SEXTRACTOR_CACHE_DIR" ]; then
   CONFIG_HASH=$(compute_md5_of_file "$SEXTRACTOR_CONFIG_FILE")
   if [ -z "$CONFIG_HASH" ]; then
    echo "SExtractor catalog cache: disabled (md5sum/md5 not available)" | tee -a transient_factory_test31.txt
   fi
  fi

  echo "Starting VaST with $SEXTRACTOR_CONFIG_FILE" | tee -a transient_factory_test31.txt
  VAST_RUN_START_UNIXSEC=$(date +%s)
  # Both new images can be heavily clouded at once, with similar backgrounds
  # and enough peaks to pass the roof check. Compare bright-star counts to
  # the same field's references before matching stars or looking for transients.
  # Low elevation can also cause a large deficit in clear, moonlit images.
  # Use only center altitudes already read and reported for this pair.
  MIN_NEW_IMAGE_BRIGHT_STAR_PERCENT=""
  BRIGHT_STAR_CHECK_IMAGE_MASK="00"
  if [ "$SEXTRACTOR_CONFIG_FILE" = "default.sex.telephoto_lens_onlybrightstars_v1" ];then
   case "$CAMERA_SETTINGS" in
    TTUQ1b1x1|TTUQ2b1x1)
     # Each comparison is in parentheses: in a printf argument list mawk reads
     # a bare '>' as output redirection, also the one of '>='.
     BRIGHT_STAR_CHECK_IMAGE_MASK=$(awk -v first="${SECOND_EPOCH_CENTER_ALTITUDES[0]}" -v second="${SECOND_EPOCH_CENTER_ALTITUDES[1]}" 'BEGIN {printf "%d%d", (first != "" && first + 0 >= 20), (second != "" && second + 0 >= 20)}')
     if [ "$BRIGHT_STAR_CHECK_IMAGE_MASK" != "00" ];then
      MIN_NEW_IMAGE_BRIGHT_STAR_PERCENT=10
     fi
     ;;
   esac
  fi
  # Run VaST
  echo "
  ./vast $VAST_OPTION_NOFLAGIMAGE --starmatchraius $STARMATCH_RADIUS_PIX --matchstarnumber 500 --selectbestaperture --sysrem $SYSREM_ITERATIONS --type 4 --maxsextractorflag 99 --UTC --nofind --nojdkeyword $REFERENCE_EPOCH__FIRST_IMAGE $REFERENCE_EPOCH__SECOND_IMAGE $SECOND_EPOCH__FIRST_IMAGE $SECOND_EPOCH__SECOND_IMAGE
  " | tee -a transient_factory_test31.txt
  NMW_ARTSTAR_REFERENCE_CACHE_PATHS="$ARTSTAR_REFERENCE_CACHE_PATHS" \
   NMW_ARTSTAR_REFERENCE_CACHE_FLAG_OPTION="$VAST_OPTION_NOFLAGIMAGE" \
   VAST_MIN_NEW_IMAGE_BRIGHT_STAR_PERCENT="$MIN_NEW_IMAGE_BRIGHT_STAR_PERCENT" VAST_BRIGHT_STAR_CHECK_IMAGE_MASK="$BRIGHT_STAR_CHECK_IMAGE_MASK" \
   ./vast $VAST_OPTION_NOFLAGIMAGE --starmatchraius $STARMATCH_RADIUS_PIX --matchstarnumber 500 --selectbestaperture --sysrem $SYSREM_ITERATIONS --type 4 --maxsextractorflag 99 --UTC --nofind --nojdkeyword "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" &> vast_output_$$.tmp
  VAST_EXIT_CODE=$?
  if [ -n "$MIN_NEW_IMAGE_BRIGHT_STAR_PERCENT" ];then
   grep '^Bright-star check:' vast_output_$$.tmp | tee -a transient_factory_test31.txt
   if [ "$VAST_EXIT_CODE" -ne 0 ] && grep -q '^ERROR: too few bright stars on second-epoch image ' vast_output_$$.tmp;then
    print_image_date_for_logs_in_case_of_emergency_stop "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" >> transient_factory_test31.txt
    grep '^ERROR: too few bright stars on second-epoch image ' vast_output_$$.tmp | tee -a transient_factory_test31.txt transient_factory.log
    grep '^TIMING ' vast_output_$$.tmp >> "$PROFILING_LOG"
    rm -f vast_output_$$.tmp
    record_timing "    VAST_RUN_${SEXTRACTOR_CONFIG_FILE}" "$VAST_RUN_START_UNIXSEC"
    # The faint passes would search the same shallow images.
    break
   fi
  fi
  # Blurred second-epoch images (focus drift, dew) flood the candidate list. With
  # FILTER_BAD_IMG__MAX_FWHM_PIX set for the camera, reject the field when the median FWHM of the
  # isolated stars on either second-epoch image is larger. It is measured on the catalogs of the
  # bright-star pass, the same way and with the same rounding as the "Median FWHM seeing for
  # isolated stars" lines that pass writes to the report: the passes with fainter stars measure
  # the same images about 15% smaller. SExtractor has written the catalogs also when VaST failed
  # later on (star matching), so this comes before the VaST exit code is examined; without a
  # catalog there is no check.
  if [ -n "$FILTER_BAD_IMG__MAX_FWHM_PIX" ] && [ "$SEXTRACTOR_CONFIG_FILE" = "$SEXTRACTOR_CONFIG_BRIGHTSTARPASS" ];then
   FWHM_CHECK_VALUES=""
   FWHM_CHECK_FAILED="no"
   for SE_IMG in "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ;do
    SE_CATALOG_NAME=$(grep -F "$SE_IMG" vast_images_catalogs.log 2>/dev/null | awk '{print $1}' | head -n1)
    if [ -z "$SE_CATALOG_NAME" ] || [ ! -s "$SE_CATALOG_NAME" ];then
     continue
    fi
    SE_IMG_MEDIAN_FWHM_PIX=$(awk '{if( $22 < 2 && $23 > 0 ) print $23}' "$SE_CATALOG_NAME" | util/colstat 2>&1 | grep ' MEDIAN= ' | awk '{printf "%.1f", $2}')
    if [ -z "$SE_IMG_MEDIAN_FWHM_PIX" ];then
     continue
    fi
    # In the format of the "Median FWHM seeing" lines: unmw reads its FWHM column from such lines
    echo "$SE_IMG_MEDIAN_FWHM_PIX $(basename "$SE_IMG") $FILTER_BAD_IMG__MAX_FWHM_PIX" | awk '{printf "%4.1f pix  %s  (median FWHM of isolated stars, limit %s pix)\n", $1, $2, $3}' | tee -a transient_factory_test31.txt
    FWHM_CHECK_VALUES="${FWHM_CHECK_VALUES:+$FWHM_CHECK_VALUES and }$SE_IMG_MEDIAN_FWHM_PIX"
    if awk -v fwhm="$SE_IMG_MEDIAN_FWHM_PIX" -v limit="$FILTER_BAD_IMG__MAX_FWHM_PIX" 'BEGIN {exit !(fwhm + 0 > limit + 0)}' ;then
     FWHM_CHECK_FAILED="yes"
    fi
   done
   if [ "$FWHM_CHECK_FAILED" = "yes" ];then
    # Save image date for it to be displayed in the summary file
    print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
    echo "***** ERROR: seeing on second-epoch images is out of range (median FWHM $FWHM_CHECK_VALUES pix, limit $FILTER_BAD_IMG__MAX_FWHM_PIX pix) *****" >> transient_factory.log
    echo "############################################################" >> transient_factory.log
    echo "ERROR: seeing on second-epoch images is out of range - median FWHM $FWHM_CHECK_VALUES pix, above the limit of $FILTER_BAD_IMG__MAX_FWHM_PIX pix (blurred images: focus? dew?)" | tee -a transient_factory_test31.txt
    rm -f vast_output_$$.tmp
    record_timing "    VAST_RUN_${SEXTRACTOR_CONFIG_FILE}" "$VAST_RUN_START_UNIXSEC"
    # The images are just as blurred for the other SExtractor passes: skip them
    break
   fi
  fi
  if [ $VAST_EXIT_CODE -ne 0 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   # A non-zero exit code does not always mean the science failed. VaST prints
   # "Done with measurements! =)" once all four images have been measured and the
   # outNNNNN.dat lightcurves have been written to disk. If VaST exits non-zero
   # AFTER printing that, the crash happened while freeing memory during cleanup --
   # the measurements are complete and it is a VaST bug to be reported, NOT a wrong
   # field / clouds / bad focus. Only a failure BEFORE that point means the data
   # (or the pointing) is bad. Distinguish the two so we do not throw away good data
   # and do not mislabel a code crash as a weather/focus problem.
   # The one exception: VaST prints 'Low percentage of matched images' right before
   # deliberately exiting with code 1 when fewer than 75 percent of the input images
   # were matched to the reference image (see the end of main() in src/vast.c).
   # 'Done with measurements' is also present in the output in that case, so check
   # the marker of the deliberate exit first: it is a genuine star matching failure
   # (wrong pointing? clouds? very bad focus?), not a memory cleanup crash.
   if grep -q 'Low percentage of matched images' vast_output_$$.tmp ;then
    echo "WARNING: VaST exited with code $VAST_EXIT_CODE on the field $FIELD as too few input images were matched to the reference image - wrong pointing? clouds? very bad focus?" | tee -a transient_factory_test31.txt
    # A blind plate solve of one second-epoch image tells a telescope pointing problem from clouds
    report_pointing_of_unmatched_second_epoch_image
    # Preserve the profiling info before we drop the captured output
    grep '^TIMING ' vast_output_$$.tmp >> "$PROFILING_LOG" 2>/dev/null
    # Display and save VaST output to the log file
    echo "____ VaST output ____" | tee -a transient_factory_test31.txt
    cat vast_output_$$.tmp | tee -a transient_factory_test31.txt
    echo "_____________________" | tee -a transient_factory_test31.txt
    rm -f vast_output_$$.tmp
    # Report the failed field the same way as the 'Images used for photometry 4' check below
    echo "***** IMAGE PROCESSING ERROR (less than 4 images processed) *****" >> transient_factory.log
    echo "############################################################" >> transient_factory.log
    echo "ERROR running VaST on the field $FIELD (less than 4 images processed)" | tee -a transient_factory_test31.txt
    cat vast_image_details.log >> transient_factory_test31.txt
    # Move on to the next SExtractor config file - there are examples where the
    # bright star run fails, but the faint star run works fine
    continue
   elif grep -q 'Done with measurements' vast_output_$$.tmp ;then
    # Science complete: rebuild the summary the transient search needs and continue.
    # The per-image image*.log files are still present because the crash skipped the
    # normal exit path where lib/create_vast_image_details_log.sh consumes them.
    if [ ! -s vast_summary.log ] || ! grep -q 'Images used for photometry' vast_summary.log ;then
     lib/create_vast_image_details_log.sh >> transient_factory_test31.txt 2>&1
     lib/vast_image_details_log_parser.sh > vast_summary.log 2>> transient_factory_test31.txt
    fi
    # Preserve the profiling info before we drop the captured output
    grep '^TIMING ' vast_output_$$.tmp >> "$PROFILING_LOG" 2>/dev/null
    echo "WARNING: VaST exited with code $VAST_EXIT_CODE on the field $FIELD AFTER completing the measurements. This is a memory-management crash during cleanup (a VaST bug to report), NOT a wrong field / clouds / bad focus. The lightcurves were written, so the transient search continues." | tee -a transient_factory_test31.txt
    echo "WARNING: VaST exited with code $VAST_EXIT_CODE on the field $FIELD after completing the measurements (memory cleanup crash); the transient search continues." >> transient_factory.log
    echo "____ VaST output (crashed during memory cleanup; the measurements above are complete) ____" >> transient_factory_test31.txt
    cat vast_output_$$.tmp >> transient_factory_test31.txt
    echo "_____________________" >> transient_factory_test31.txt
    rm -f vast_output_$$.tmp
    # Do NOT 'continue' here -- fall through and finish processing this field.
   else
    echo "ERROR running VaST on the field $FIELD (exit code $VAST_EXIT_CODE before the measurements were completed - wrong field? clouds? very bad focus? too few matched stars? --stdout)"
    echo "ERROR running VaST on the field $FIELD (exit code $VAST_EXIT_CODE before the measurements were completed - wrong field? clouds? very bad focus? -- transient_factory_test31.txt)" >> transient_factory_test31.txt
    echo "ERROR running VaST on the field $FIELD (exit code $VAST_EXIT_CODE before the measurements were completed - wrong field? clouds? very bad focus?)" >> transient_factory.log
    # Display and save VaST output to the log file if the run failed
    echo "____ VaST output ____" | tee -a transient_factory_test31.txt
    cat vast_output_$$.tmp | tee -a transient_factory_test31.txt
    echo "_____________________" | tee -a transient_factory_test31.txt
    rm -f vast_output_$$.tmp
    # drop this field and continue to the next one
    # We want to continue the SExtractor settings files loop here as there are
    # examples where the bright star run fails, but faint star run works fine:
    # NMW_Sirius_magnitude_calibration_failure_test
    continue
   fi
  fi
  #
  if [ -f vast_output_$$.tmp ];then
   # Propagate SExtractor catalog cache restore messages to stderr
   # so they are visible to the calling process
   grep 'SExtractor catalog cache: restored' vast_output_$$.tmp >&2 2>/dev/null
   # Extract TIMING lines from vast output to the profiling log before cleanup
   grep '^TIMING ' vast_output_$$.tmp >> "$PROFILING_LOG" 2>/dev/null
   rm -f vast_output_$$.tmp
  fi

  # --- SExtractor catalog cache: save reference image catalogs to cache ---
  # After a successful VaST run, save the catalogs and aperture files for reference
  # images to the cache directory so they can be reused on subsequent runs with the
  # same SExtractor config. Uses atomic write (cp to .tmp, then mv) for concurrency safety.
  # A run that reported a late error can still yield a useful search result,
  # but only a clean extraction may populate the cache for future trials.
  if [ -n "$ARTSTAR_REFERENCE_CACHE_PATHS" ] && [ "$VAST_EXIT_CODE" -eq 0 ]; then
   NMW_ARTSTAR_REFERENCE_CACHE_PATHS="$ARTSTAR_REFERENCE_CACHE_PATHS" \
    NMW_ARTSTAR_REFERENCE_CACHE_FLAG_OPTION="$VAST_OPTION_NOFLAGIMAGE" \
    lib/restore_cached_sextractor_catalogs.sh --save-references | tee -a transient_factory_test31.txt
  elif [ -n "$VAST_SEXTRACTOR_CACHE_DIR" ] && [ -n "$CONFIG_HASH" ]; then
   CACHE_SUBDIR="$VAST_SEXTRACTOR_CACHE_DIR/$CONFIG_HASH"
   mkdir -p "$CACHE_SUBDIR"
   for CACHE_REF_IMAGE in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" ; do
    CACHE_REF_BASENAME=$(basename "$CACHE_REF_IMAGE")
    # Look up the catalog file name assigned to this reference image by VaST
    CACHE_CATALOG_NAME=$(grep "$CACHE_REF_IMAGE" vast_images_catalogs.log | awk '{print $1}')
    if [ -n "$CACHE_CATALOG_NAME" ] && [ -f "$CACHE_CATALOG_NAME" ] && [ -f "${CACHE_CATALOG_NAME}.aperture" ]; then
     # Atomic write: copy to a temporary file, then rename to the final name.
     # If two instances write the same file, last writer wins (both produce identical content).
     cp "$CACHE_CATALOG_NAME" "$CACHE_SUBDIR/${CACHE_REF_BASENAME}.cat.tmp.$$"
     mv "$CACHE_SUBDIR/${CACHE_REF_BASENAME}.cat.tmp.$$" "$CACHE_SUBDIR/${CACHE_REF_BASENAME}.cat"
     cp "${CACHE_CATALOG_NAME}.aperture" "$CACHE_SUBDIR/${CACHE_REF_BASENAME}.cat.aperture.tmp.$$"
     mv "$CACHE_SUBDIR/${CACHE_REF_BASENAME}.cat.aperture.tmp.$$" "$CACHE_SUBDIR/${CACHE_REF_BASENAME}.cat.aperture"
     echo "SExtractor catalog cache: saved ${CACHE_REF_BASENAME}.cat to cache" | tee -a transient_factory_test31.txt
    else
     echo "SExtractor catalog cache: could not save ${CACHE_REF_BASENAME}.cat (catalog not found in vast_images_catalogs.log)" | tee -a transient_factory_test31.txt
    fi
   done
  fi
  # --- End SExtractor catalog cache save ---

  # --- Save second-epoch SExtractor catalogs next to their image files ---
  # Mirrors the reference-image cache save above, but writes the catalog and
  # aperture file into the persistent image directory (alongside the wcs_fd_
  # FITS file itself) instead of the shared cache. This lets
  # coord_forced_photometry.py reuse the SExtractor results -- and skip the
  # SExtractor run -- when measuring those images later. The file is named
  # <basename(image)>.cat so the suffix follows the image (including .fz when
  # the upload is funpack-compressed). The last SExtractor pass in the
  # SEXTRACTOR_CONFIG_FILES loop wins by overwrite, which matches the
  # second-of-two faint-target convention coord_forced_photometry.py picks.
  for SE_IMG in "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ; do
   SE_BASENAME=$(basename "$SE_IMG")
   SE_PERSIST_DIR=$(dirname "$SE_IMG")
   SE_CATALOG_NAME=$(grep "$SE_IMG" vast_images_catalogs.log | awk '{print $1}')
   if [ -n "$SE_CATALOG_NAME" ] && [ -f "$SE_CATALOG_NAME" ] && [ -f "${SE_CATALOG_NAME}.aperture" ]; then
    # Atomic write: copy to temp, then rename. If two passes finish nearly
    # simultaneously, last writer wins; both files have valid SExtractor
    # output produced with the same image, just possibly different settings.
    cp "$SE_CATALOG_NAME"           "$SE_PERSIST_DIR/${SE_BASENAME}.cat.tmp.$$"
    mv "$SE_PERSIST_DIR/${SE_BASENAME}.cat.tmp.$$"           "$SE_PERSIST_DIR/${SE_BASENAME}.cat"
    cp "${SE_CATALOG_NAME}.aperture" "$SE_PERSIST_DIR/${SE_BASENAME}.cat.aperture.tmp.$$"
    mv "$SE_PERSIST_DIR/${SE_BASENAME}.cat.aperture.tmp.$$"  "$SE_PERSIST_DIR/${SE_BASENAME}.cat.aperture"
   fi
  done
  # --- End second-epoch SExtractor catalog save ---

  #
  echo "VaST run complete with $SEXTRACTOR_CONFIG_FILE" | tee -a transient_factory_test31.txt
  record_timing "    VAST_RUN_${SEXTRACTOR_CONFIG_FILE}" "$VAST_RUN_START_UNIXSEC"
  echo "The four input images were $REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" | tee -a transient_factory_test31.txt
  echo "## VaST run with SExtractor config file $SEXTRACTOR_CONFIG_FILE ##" >> transient_factory.log
  cat vast_summary.log >> transient_factory.log
  # double-check that the VaST run was OK
  grep -q 'Images used for photometry 4' vast_summary.log
  if [ $? -ne 0 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   echo "***** IMAGE PROCESSING ERROR (less than 4 images processed) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   echo "ERROR running VaST on the field $FIELD (less than 4 images processed)" | tee -a transient_factory_test31.txt
   cat vast_image_details.log >> transient_factory_test31.txt
   continue
  fi
  echo "############################################################" >> transient_factory.log
  
  # Use cache if possible to speed-up WCS calibration
  WCS_CACHE_SETUP_START_UNIXSEC=$(date +%s)
  for WCSCACHEDIR in "local_wcs_cache" "/mnt/usb/NMW_NG/solved_reference_images" "/home/NMW_web_upload/solved_reference_images" "/dataX/kirx/NMW_NG_rt3_autumn2019/solved_reference_images" ;do
   echo "Checking WCS cache directory $WCSCACHEDIR" | tee -a transient_factory_test31.txt
   if [ -d "$WCSCACHEDIR" ];then
    echo "Found WCS cache directory $WCSCACHEDIR" | tee -a transient_factory_test31.txt
    for i in "$WCSCACHEDIR"/wcs_"$FIELD"_*."$FITS_FILE_EXT" "$WCSCACHEDIR"/wcs_fd_"$FIELD"_*."$FITS_FILE_EXT" "$WCSCACHEDIR"/exclusion_list*; do
     if [ -s "$i" ];then
      # We need some quality check before trusting the solved reference images
      # It may be one of the NMW archive images with broken WCS
      # (pubdate this check - some problematic NMW archive images have no 'A_0_0')
      FITS_IMAGE_TO_CHECK_HEADER=$("$VAST_PATH"util/listhead "$i")
      echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q -e 'A_0_0' -e 'A_2_0' && echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q 'PV1_1'
      if [ $? -eq 0 ];then
       echo "$0  -- WARNING, the input image has both SIP and PV distortions kewords! Will try to re-solve the image."
      else
       #
       echo "Creating symlink $i" | tee -a transient_factory_test31.txt
       ln -s "$i" "$(basename "$i")"
      fi
     fi # if [ -s "$i" ];then
    done # for i in "$WCSCACHEDIR"/wcs_"$FIELD"_*."$FITS_FILE_EXT" "$WCSCACHEDIR"/exclusion_list*; do
   fi # if [ -d "$WCSCACHEDIR" ];then
  done # for WCSCACHEDIR in
  record_timing "    WCS_CACHE_SETUP" "$WCS_CACHE_SETUP_START_UNIXSEC"

  WCS_EPHEMERIS_START_UNIXSEC=$(date +%s)
  # The optional spacecraft service uses both discovery image midpoints.
  # The wait before make_report_in_HTML.sh covers this background job too.
  if [ -n "$VAST_SPACECRAFT_URL" ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
   JD_PAIR_FOR_SPACECRAFT="$SECOND_EPOCH__FIRST_IMAGE $SECOND_EPOCH__SECOND_IMAGE"
   if [ "$JD_PAIR_FOR_SPACECRAFT" != "$JD_PAIR_IN_SPACECRAFT_LIST" ];then
    JD_PAIR_IN_SPACECRAFT_LIST="$JD_PAIR_FOR_SPACECRAFT"
    rm -f spacecraft.txt spacecraft_service.json
    JD_SPACECRAFT_FIRST=$(util/get_image_date "$SECOND_EPOCH__FIRST_IMAGE" 2>&1 | awk '$1=="JD" {jd=$2} END{print jd}')
    JD_SPACECRAFT_SECOND=$(util/get_image_date "$SECOND_EPOCH__SECOND_IMAGE" 2>&1 | awk '$1=="JD" {jd=$2} END{print jd}')
    if [ -n "$JD_SPACECRAFT_FIRST" ] && [ -n "$JD_SPACECRAFT_SECOND" ];then
     echo "Discovery image pair JD(UT) for spacecraft positions $JD_SPACECRAFT_FIRST $JD_SPACECRAFT_SECOND" | tee -a transient_factory_test31.txt
     (
      # Ask HORIZONS once per job and the spacecraft service once per image pair.
      export VAST_SPACECRAFT_LOG=transient_factory.log VAST_SPACECRAFT_SIDECAR=spacecraft_service.json
      export VAST_SPACECRAFT_HORIZONS_LIST=spacecraft_horizons.txt
      if $TIMEOUTCOMMAND util/spacecraft.sh "$JD_SPACECRAFT_FIRST" "$JD_SPACECRAFT_SECOND" > spacecraft.txt.tmp ;then
       if [ ! -f spacecraft_horizons.txt ];then
        awk '$3=="JWST" || $3=="Euclid" || $3=="Roman"' spacecraft.txt.tmp > spacecraft_horizons.txt
       fi
       mv -f spacecraft.txt.tmp spacecraft.txt
      else
       rm -f spacecraft.txt.tmp spacecraft_service.json
       echo "Warning: spacecraft lookup failed for JD $JD_SPACECRAFT_FIRST $JD_SPACECRAFT_SECOND" >> transient_factory.log
      fi
     ) &
    else
     echo "Warning: missing discovery image midpoint for spacecraft lookup on $FIELD" >> transient_factory.log
    fi
   fi
  fi
  if [ ! -f planets.txt ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ];then
   JD_FIRSTIMAGE_FOR_PLANET_POSITIONS=$(util/get_image_date "$SECOND_EPOCH__FIRST_IMAGE" 2>&1 | grep ' JD ' | tail -n1 | awk '{print $2}')
   echo "The reference JD(UT) for computing planet and comet positions: $JD_FIRSTIMAGE_FOR_PLANET_POSITIONS" | tee -a transient_factory_test31.txt
   $TIMEOUTCOMMAND util/planets.sh "$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS" > planets.txt &
   $TIMEOUTCOMMAND util/comets.sh "$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS" > comets.txt &
   $TIMEOUTCOMMAND util/moons.sh "$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS" > moons.txt &
   if [ -z "$VAST_SPACECRAFT_URL" ];then
    VAST_SPACECRAFT_LOG=transient_factory.log $TIMEOUTCOMMAND util/spacecraft.sh "$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS" > spacecraft.txt &
   fi
   #
   if [ -n "$(find ../asassn_transients_list.txt -mmin -30 2>/dev/null)" ]; then
    # there is a fresh file - let's reuse it
    echo "Re-using ../asassn_transients_list.txt" | tee -a transient_factory_test31.txt
    cp -v ../asassn_transients_list.txt asassn_transients_list.txt >> transient_factory_test31.txt 2>&1
   else
    # the file was modified less than 30 min ago, or it isn't there at all or 'find' command didn't work
    { $TIMEOUTCOMMAND lib/asassn_transients_list.sh > asassn_transients_list.txt && cp -v asassn_transients_list.txt ../asassn_transients_list.txt >> transient_factory_test31.txt 2>&1 || cp -v ../asassn_transients_list.txt asassn_transients_list.txt >> transient_factory_test31.txt 2>&1; } &
   fi
   #
   if [ -n "$(find ../tocp_transients_list.txt -mmin -10 2>/dev/null)" ]; then
    # there is a fresh file - let's reuse it
    echo "Re-using ../tocp_transients_list.txt" | tee -a transient_factory_test31.txt
    cp -v ../tocp_transients_list.txt tocp_transients_list.txt >> transient_factory_test31.txt 2>&1
   else
    # the file was modified less than 10 min ago, or it isn't there at all or 'find' command didn't work
    { $TIMEOUTCOMMAND lib/tocp_transients_list.sh > tocp_transients_list.txt && cp -v tocp_transients_list.txt ../tocp_transients_list.txt >> transient_factory_test31.txt 2>&1 || cp -v ../tocp_transients_list.txt tocp_transients_list.txt >> transient_factory_test31.txt 2>&1 ; } &
   fi
   #
   # Download the TNS transients list (only if TNS credentials are configured)
   if [ -n "$TNS_ID" ] && [ -n "$TNS_NAME" ];then
    if [ -n "$(find ../tns_transients_list.txt -mmin -120 2>/dev/null)" ]; then
     echo "Re-using ../tns_transients_list.txt" | tee -a transient_factory_test31.txt
     cp -v ../tns_transients_list.txt tns_transients_list.txt >> transient_factory_test31.txt 2>&1
    else
     # The paginated TNS download is slow (minutes) and multiple factory
     # instances processing different fields may reach this point at the same
     # time. The mkdir-based lock makes sure only ONE instance downloads.
     # The instance holding the lock touches the shared file right away, so
     # the freshness check above holds the other instances off meanwhile.
     TNS_UPDATE_LOCKDIR="../tns_transients_list_update.lockdir"
     # Remove a stale lock possibly left behind by a dead process
     if [ -n "$(find "$TNS_UPDATE_LOCKDIR" -maxdepth 0 -mmin +10 2>/dev/null)" ];then
      rmdir "$TNS_UPDATE_LOCKDIR" 2>/dev/null
     fi
     if mkdir "$TNS_UPDATE_LOCKDIR" 2>/dev/null ;then
      if [ -f ../tns_transients_list.txt ];then
       touch ../tns_transients_list.txt
      fi
      { $TIMEOUTCOMMAND_TNS lib/update_tns_transients_list.sh && cp -v tns_transients_list.txt ../tns_transients_list.txt >> transient_factory_test31.txt 2>&1 || cp -v ../tns_transients_list.txt tns_transients_list.txt >> transient_factory_test31.txt 2>&1 ; rmdir "$TNS_UPDATE_LOCKDIR" 2>/dev/null ; } &
     else
      echo "Another process is updating the TNS transients list - re-using the current ../tns_transients_list.txt" | tee -a transient_factory_test31.txt
      cp -v ../tns_transients_list.txt tns_transients_list.txt >> transient_factory_test31.txt 2>&1
     fi
    fi
   fi
   #
  fi
  
  echo "Plate-solving the images" | tee -a transient_factory_test31.txt
  # Clean up UCAC5 server status log from previous run
  rm -f ucac5_server_status.log
  # WCS-calibration (plate-solving)
  # This modified code should allow us to wait for plate solutions while allowing util/comets.sh et al. to run in the background
  declare -a calibrationPIDs calibrationImages
  calibrationPIDs=()
  calibrationImages=()

  for i in $(awk '{print $17}' vast_image_details.log | sort | uniq); do
   # can't do parallell solving for compresed images
   #echo $(basename "$i") | grep -q '\.fz$'
   #if [ $? -eq 0 ];then
   # # do it serial
   # util/wcs_image_calibration.sh "$i"
   #else
    # do it parallel
    util/wcs_image_calibration.sh "$i" &
    calibrationPIDs+=($!)  # Append PID of the background process to the array
    calibrationImages+=("$i")
   #fi
  done

  # Wait for all wcs_image_calibration.sh processes to end processing
  CALIBRATION_FAILED=0
  for calibrationIndex in "${!calibrationPIDs[@]}"; do
   if ! wait "${calibrationPIDs[$calibrationIndex]}";then
    CALIBRATION_FAILED=1
    echo "ERROR: WCS calibration failed for ${calibrationImages[$calibrationIndex]}" | tee -a transient_factory_test31.txt transient_factory.log
   fi
  done
  record_timing "    WCS_CALIBRATION_AND_EPHEMERIS" "$WCS_EPHEMERIS_START_UNIXSEC"
  #

  PLATE_VERIFY_AND_POINTING_START_UNIXSEC=$(date +%s)
  # Check that the plates were actually solved
  for i in $(cat vast_image_details.log | awk '{print $17}') ;do 
   WCS_IMAGE_NAME_FOR_CHECKS=wcs_"$(basename "$i")"
   # make sure we do not have wcs_wcs_
   WCS_IMAGE_NAME_FOR_CHECKS=${WCS_IMAGE_NAME_FOR_CHECKS/wcs_wcs_/wcs_}
   #
   WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/.fz/}"
   #
   if [ ! -s "$WCS_IMAGE_NAME_FOR_CHECKS" ];then
    echo "***** PLATE SOLVE PROCESSING ERROR *****
***** cannot find $WCS_IMAGE_NAME_FOR_CHECKS  *****
############################################################" >> transient_factory.log
    echo 'UNSOLVED_PLATE'
   else
    echo "$WCS_IMAGE_NAME_FOR_CHECKS exists and is non-empty" | tee -a transient_factory_test31.txt
    # The solved plate is cached to local_wcs_cache/ ONLY after the
    # background util/solve_plate_with_UCAC5 jobs are drained (see the
    # "Saving the final (post-refit)" block below): at this point the
    # asynchronous SIP refit may still be running and the header here is
    # the pre-refit astrometry.net solution - caching it now would hand a
    # stale header to the next SExtractor pass.
   fi
  done | grep -q 'UNSOLVED_PLATE'
  if [ $? -eq 0 ] || [ "$CALIBRATION_FAILED" -ne 0 ];then
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   #echo "ERROR found an unsoved plate in the field $FIELD" >> transient_factory.log
   #echo "ERROR found an unsoved plate in the field $FIELD" >> transient_factory_test31.txt
   echo "ERROR found an unsoved plate in the field $FIELD" | tee -a transient_factory_test31.txt
   # Dump UCAC5 server status log if it exists, to help diagnose which server(s) failed
   if [ -s ucac5_server_status.log ];then
    echo "=== UCAC5 server status log ===" | tee -a transient_factory_test31.txt
    cat ucac5_server_status.log | tee -a transient_factory_test31.txt
    echo "===============================" | tee -a transient_factory_test31.txt
   fi
   break # no I actually want to abort on platte solve failure
   #continue
  fi

  # Determine image FoV to compute limits on the pointing accuracy
  WCS_IMAGE_NAME_FOR_CHECKS=wcs_"$(basename "$REFERENCE_EPOCH__FIRST_IMAGE")"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/wcs_wcs_/wcs_}"
    WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/.fz/}"
  FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS=$(util/fov_of_wcs_calibrated_image.sh "$WCS_IMAGE_NAME_FOR_CHECKS" 2>&1)
  echo "###################################
# fov_of_wcs_calibrated_image.sh output for $WCS_IMAGE_NAME_FOR_CHECKS (1st reference image)
$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS
###################################" | tee -a transient_factory_test31.txt
  #IMAGE_FOV_ARCMIN=$(util/fov_of_wcs_calibrated_image.sh "$WCS_IMAGE_NAME_FOR_CHECKS" | grep 'Image size:' | awk '{print $3}' | awk -F"'" '{print $1}')
  IMAGE_FOV_ARCMIN=$(echo "$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS" | grep 'Image size:' | awk '{print $3}' | awk -F"'" '{print $1}')

  ##### Set astrometric match limits
  #IMAGE_SCALE_ARCSECPIX_STRING=$(util/fov_of_wcs_calibrated_image.sh "$WCS_IMAGE_NAME_FOR_CHECKS" | grep 'Image scale:' | awk '{print $3}')
  IMAGE_SCALE_ARCSECPIX_STRING=$(echo "$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS" | grep 'Image scale:' | awk '{print $3}')
  IMAGE_SCALE_ARCSECPIX=$(echo "$IMAGE_SCALE_ARCSECPIX_STRING" | awk -F'"' '{print $1}')
  ### ===> ASTROMETRIC ACCURACY LIMITS HARDCODED HERE <===
  # MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT and MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_OFTLIMIT
  # are used for filtering candidates in util/transients/report_transient.sh
  if [ -z "$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT" ];then
   MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{printf "%.1f", ($1 > 10 ? 10 : $1)}')
  fi
  export MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT
  ### ===> ASTROMETRIC ACCURACY LIMITS HARDCODED HERE <===
  if [ -z "$MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT" ];then
   MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{printf "%.1f", ($1*1.5 > 15 ? 15 : $1*1.5)}')
  fi
  export MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT
  ### ===> ASTROMETRIC ACCURACY LIMITS HARDCODED HERE <===
  ### assume the astrometry is never worse than 10", even with huge TESS pixels (which is true, btw)
  #MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{printf "%.1f", ($1*2.0 > 10 ? 10 : $1*2.0)}')
  MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{printf "%.1f",$1}')
  export MAX_ANGULAR_DISTANCE_BETWEEN_MEASURED_POSITION_AND_CATALOG_MATCH_ARCSEC
  echo "The image scale is $IMAGE_SCALE_ARCSECPIX_STRING, setting the soft and hard astrometric limits for filtering second-epoch detections: $MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_SOFTLIMIT\" and $MAX_ANGULAR_DISTANCE_BETWEEN_SECOND_EPOCH_DETECTIONS_ARCSEC_HARDLIMIT\"" | tee -a transient_factory_test31.txt

  ##### Set pointing accuracy limits
  if [ -z "$POINTING_ACCURACY_LIMIT_DEG_HARD" ];then
   POINTING_ACCURACY_LIMIT_DEG_HARD=$(echo "$IMAGE_FOV_ARCMIN" | awk '{val = $1/466.5*1.0; if (val < 0.2) val = 0.2; else if (val > 1.0) val = 1.0; printf "%.2f", val}')
  fi
  if [ -z "$POINTING_ACCURACY_LIMIT_DEG_SOFT" ];then
   POINTING_ACCURACY_LIMIT_DEG_SOFT=$(echo "$IMAGE_FOV_ARCMIN" | awk '{val = $1/466.5*0.5; if (val < 0.1) val = 0.1; else if (val > 0.5) val = 0.5; printf "%.2f", val}')
  fi

  # Compare image centers of the reference and second-epoch image
  IMAGE_CENTER__REFERENCE_EPOCH__FIRST_IMAGE=$(echo "$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS" | grep 'Image center:' | awk '{print $3" "$4}')

  #### Do the pointing check for the first image of the second epoch
  WCS_IMAGE_NAME_FOR_CHECKS=wcs_"$(basename "$SECOND_EPOCH__FIRST_IMAGE")"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/wcs_wcs_/wcs_}"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/.fz/}"
  FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS_SECOND_EPOCH__FIRST_IMAGE=$(util/fov_of_wcs_calibrated_image.sh "$WCS_IMAGE_NAME_FOR_CHECKS" 2>&1)
  echo "###################################
# fov_of_wcs_calibrated_image.sh output for $WCS_IMAGE_NAME_FOR_CHECKS (1st new image)
$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS_SECOND_EPOCH__FIRST_IMAGE
###################################" | tee -a transient_factory_test31.txt
  IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE=$(echo "$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS_SECOND_EPOCH__FIRST_IMAGE" | grep 'Image center:' | awk '{print $3" "$4}')
  if [ -z "$IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE" ];then
   echo "ERROR in $0: cannot determine IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE" | tee -a transient_factory_test31.txt
   echo "The command line was: util/fov_of_wcs_calibrated_image.sh $WCS_IMAGE_NAME_FOR_CHECKS | grep 'Image center:' | awk '{print $3\" \"$4}'" | tee -a transient_factory_test31.txt
   break
  fi
  DISTANCE_BETWEEN_IMAGE_CENTERS_DEG=$(lib/put_two_sources_in_one_field $IMAGE_CENTER__REFERENCE_EPOCH__FIRST_IMAGE $IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE 2>/dev/null | grep 'Angular distance' | awk '{printf "%.4f", $5}')
  if [ -z "$DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" ];then
   echo "ERROR: cannot determine DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" | tee -a transient_factory_test31.txt
   break
  fi
  echo "###################################
# Check the image center offset between the reference and the first second-epoch image (pointing accuracy)
Reference image center $IMAGE_CENTER__REFERENCE_EPOCH__FIRST_IMAGE
Second-epoch image center $IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE
Angular distance between the image centers $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg.
Soft limit: $POINTING_ACCURACY_LIMIT_DEG_SOFT deg.  Hard limit: $POINTING_ACCURACY_LIMIT_DEG_HARD deg.
###################################" | tee -a transient_factory_test31.txt
  #  Pointing accuracy - check hard limit
  if awk -v x="$DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" -v y="$POINTING_ACCURACY_LIMIT_DEG_HARD" 'BEGIN {exit !(x>y)}'; then
   if [ "$CHECK_POINTING_ACCURACY" = "yes" ]; then
    print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
    echo "ERROR: distance between 1st reference and 1st new image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (Hard limit: $POINTING_ACCURACY_LIMIT_DEG_HARD deg.)" | tee -a transient_factory_test31.txt
    break
   fi
  fi
  # Pointing accuracy - check soft limit
  if awk -v x="$DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" -v y="$POINTING_ACCURACY_LIMIT_DEG_SOFT" 'BEGIN {exit !(x>y)}'; then
   if [ "$CHECK_POINTING_ACCURACY" = "yes" ]; then
    #echo "WARNING: distance between 1st reference and 1st new image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (Soft limit: $POINTING_ACCURACY_LIMIT_DEG_SOFT deg.)" | tee -a transient_factory_test31.txt
    # We want this to be ERROR for clear indication that this field should be reobserved
    echo "ERROR: distance between 1st reference and 1st new image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (Soft limit: $POINTING_ACCURACY_LIMIT_DEG_SOFT deg.)" | tee -a transient_factory_test31.txt
    # Not breaking here. The offset is not hopelessly large and we want to keep candidates from this field
   fi
  fi



  #### Do the pointing check for the second image of the second epoch
  WCS_IMAGE_NAME_FOR_CHECKS=wcs_"$(basename "$SECOND_EPOCH__SECOND_IMAGE")"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/wcs_wcs_/wcs_}"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/.fz/}"
  FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS_SECOND_EPOCH__SECOND_IMAGE=$(util/fov_of_wcs_calibrated_image.sh "$WCS_IMAGE_NAME_FOR_CHECKS" 2>&1)
  echo "###################################
# fov_of_wcs_calibrated_image.sh output for $WCS_IMAGE_NAME_FOR_CHECKS (2nd new image)
$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS_SECOND_EPOCH__SECOND_IMAGE
###################################" | tee -a transient_factory_test31.txt
  IMAGE_CENTER__SECOND_EPOCH__SECOND_IMAGE=$(echo "$FOV_OF_WCS_CALIBRATED_IMAGE_RESULTS_SECOND_EPOCH__SECOND_IMAGE" | grep 'Image center:' | awk '{print $3" "$4}')
  DISTANCE_BETWEEN_IMAGE_CENTERS_DEG=$(lib/put_two_sources_in_one_field $IMAGE_CENTER__REFERENCE_EPOCH__FIRST_IMAGE $IMAGE_CENTER__SECOND_EPOCH__SECOND_IMAGE 2>/dev/null | grep 'Angular distance' | awk '{printf "%.4f", $5}')
  echo "###################################
# Check the image center offset between the reference and the second second-epoch image (pointing accuracy)
Reference image center $IMAGE_CENTER__REFERENCE_EPOCH__FIRST_IMAGE
Second-epoch image center $IMAGE_CENTER__SECOND_EPOCH__SECOND_IMAGE
Angular distance between the image centers $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg.
###################################" | tee -a transient_factory_test31.txt
  # Pointing accuracy - check hard limit
  if awk -v x="$DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" -v y="$POINTING_ACCURACY_LIMIT_DEG_HARD" 'BEGIN {exit !(x>y)}'; then
   if [ "$CHECK_POINTING_ACCURACY" = "yes" ]; then
    print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
    echo "ERROR: distance between 1st reference and 2nd new image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (Hard limit: $POINTING_ACCURACY_LIMIT_DEG_HARD deg.)" | tee -a transient_factory_test31.txt
    break
   fi
  fi
  # Pointing accuracy - check soft limit
  if awk -v x="$DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" -v y="$POINTING_ACCURACY_LIMIT_DEG_SOFT" 'BEGIN {exit !(x>y)}'; then
   if [ "$CHECK_POINTING_ACCURACY" = "yes" ]; then
    #echo "WARNING: distance between 1st reference and 2nd new image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (Soft limit: $POINTING_ACCURACY_LIMIT_DEG_SOFT deg.)" | tee -a transient_factory_test31.txt
    # We want this to be ERROR for clear indication that this field should be reobserved
    echo "ERROR: distance between 1st reference and 2nd new image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (Soft limit: $POINTING_ACCURACY_LIMIT_DEG_SOFT deg.)" | tee -a transient_factory_test31.txt
    # Not breaking here, as the offset isn't hopelessly large.
   fi
  fi


  # Check if shift is applied to secondepoch images
  if [ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ];then
   if [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "yes" ];then
    ### ===> POINTING ACCURACY LIMITS HARDCODED HERE <===
    # Require a 3 pixel shift, but no less than 1"
    # OK, let's make it 1 pix
    MIN_IMAGE_SHIFT_ARCSEC=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{val = 1*$1; printf "%.1f", (val<1.0?1.0:val)}')
    MIN_IMAGE_SHIFT_DEG=$(echo "$MIN_IMAGE_SHIFT_ARCSEC" | awk '{printf "%.5f", $1/3600}')
    #
    DISTANCE_BETWEEN_IMAGE_CENTERS_DEG=$(lib/put_two_sources_in_one_field $IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE $IMAGE_CENTER__SECOND_EPOCH__SECOND_IMAGE 2>/dev/null | grep 'Angular distance' | awk '{printf "%.5f", $5}')
    echo "###################################
# Check the image center offset between the first and the second second-epoch image (shift should be applied between the second-epoch images)
Second-epoch first image center  $IMAGE_CENTER__SECOND_EPOCH__FIRST_IMAGE
Second-epoch second image center $IMAGE_CENTER__SECOND_EPOCH__SECOND_IMAGE
Angular distance between the image centers $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg.
###################################" | tee -a transient_factory_test31.txt
    if awk -v x="$DISTANCE_BETWEEN_IMAGE_CENTERS_DEG" -v y="$MIN_IMAGE_SHIFT_DEG" 'BEGIN {exit !(x<y)}'; then
     if [ "$CHECK_POINTING_ACCURACY" = "yes" ]; then
      echo "ERROR: no shift applied between second-epoch images! The distance between image centers is $DISTANCE_BETWEEN_IMAGE_CENTERS_DEG deg. (min. required shift: $MIN_IMAGE_SHIFT_DEG deg.)" | tee -a transient_factory_test31.txt
      # Not break'ing here
     fi
    fi
    #
   fi # if [ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" = "yes" ]
  fi # if [ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ];then


  # Here we need to know if we need photometic calibration for hte astrometic catalog - it's slow
  if [ -z "$PHOTOMETRIC_CALIBRATION" ];then
   if awk -v x="$IMAGE_FOV_ARCMIN" 'BEGIN {exit !(x<240)}'; then
    # APASS magnitude calibration for narrow-field images
    PHOTOMETRIC_CALIBRATION="APASS_V"
   else
    # Tycho-2 magnitude calibration for wide-field images
    # (Tycho-2 is relatively small, so it's convenient to have a local copy of the catalog)
    PHOTOMETRIC_CALIBRATION="TYCHO2_V"
   fi
   #
  fi # if [ -z "$PHOTOMETRIC_CALIBRATION" ];then

  
  record_timing "    PLATE_VERIFY_AND_POINTING" "$PLATE_VERIFY_AND_POINTING_START_UNIXSEC"
  echo "Running solve_plate_with_UCAC5..." | tee -a transient_factory_test31.txt
  
    
  # We need photometric info for the reference image, and we need it now, so solving in the foreground
  if [ "$PHOTOMETRIC_CALIBRATION" != "TYCHO2_V" ];then
   echo "First running on the reference image as we need photometric info:
util/solve_plate_with_UCAC5 --iterations $UCAC5_PLATESOLVE_ITERATIONS $REFERENCE_EPOCH__FIRST_IMAGE" | tee -a transient_factory_test31.txt
   util/solve_plate_with_UCAC5 --iterations $UCAC5_PLATESOLVE_ITERATIONS $REFERENCE_EPOCH__FIRST_IMAGE >> transient_factory_test31.txt 2>&1
  fi

  UCAC5_START_UNIXSEC=$(date +%s)
  echo "Preparing for a parallel run" | tee -a transient_factory_test31.txt
  # Array to hold names of temporary files
  declare -a solve_plate_with_UCAC5_tempFiles
  # Now solve all images in parallel with no photomeric calibration
  for i in $(cat vast_image_details.log | awk '{print $17}' | sort | uniq) ;do
   # Create a temporary file for this iteration's output
   solve_plate_with_UCAC5_tempFile=$(mktemp 2>/dev/null || echo "tempilefallback_solve_plate_with_UCAC5_OUTPUT_$$.tmp")
   # Store the temporary file name for later use
   solve_plate_with_UCAC5_tempFiles+=("$solve_plate_with_UCAC5_tempFile")
   echo "Running  util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations $UCAC5_PLATESOLVE_ITERATIONS  $i &> $solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
   #util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations $UCAC5_PLATESOLVE_ITERATIONS  $i &> "$solve_plate_with_UCAC5_tempFile"  &
   # Same as above - do not run plate solving in parallel on compressed images - just in case
   # Tested - we actually need to serialize the compressed image processing - doesn't work otherwise
   #echo $(basename "$i") | grep -q '\.fz$'
   #if [ $? -eq 0 ];then
   # echo "Sequential run for $i" | tee -a transient_factory_test31.txt
   # util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations $UCAC5_PLATESOLVE_ITERATIONS  $i &> "$solve_plate_with_UCAC5_tempFile"
   #else
    echo "Parallel run for $i" | tee -a transient_factory_test31.txt
    util/solve_plate_with_UCAC5 --no_photometric_catalog --iterations $UCAC5_PLATESOLVE_ITERATIONS  $i &> "$solve_plate_with_UCAC5_tempFile"  &
   #fi
  done
  
  # Calibrate magnitude scale with Tycho-2 or APASS stars in the field
  # In order for this to work, we need the plate-solved reference image 
  echo "Calibrating the magnitude scale" | tee -a transient_factory_test31.txt
  if [ -f 'lightcurve.tmp_emergency_stop_debug' ];then
   rm -f 'lightcurve.tmp_emergency_stop_debug'
  fi
  WCS_IMAGE_NAME_FOR_CHECKS=wcs_"$(basename "$REFERENCE_EPOCH__FIRST_IMAGE")"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/wcs_wcs_/wcs_}"
  WCS_IMAGE_NAME_FOR_CHECKS="${WCS_IMAGE_NAME_FOR_CHECKS/.fz/}"
  if [ ! -s "$WCS_IMAGE_NAME_FOR_CHECKS" ];then
   echo "$WCS_IMAGE_NAME_FOR_CHECKS does not exist or is empty: waiting for solve_plate_with_UCAC5" | tee -a transient_factory_test31.txt
   # Wait here hoping util/solve_plate_with_UCAC5 will plate-solve the reference image
   echo "wait" | tee -a transient_factory_test31.txt
   wait
   # Print the output from each temporary file and then delete the file
   for solve_plate_with_UCAC5_tempFile in "${solve_plate_with_UCAC5_tempFiles[@]}"; do
    if [ -f "$solve_plate_with_UCAC5_tempFile" ];then
     echo "############ $solve_plate_with_UCAC5_tempFile (1) ############" | tee -a transient_factory_test31.txt
     cat "$solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
     rm -f "$solve_plate_with_UCAC5_tempFile"
    fi
   done
  else
   echo "Found non-empty $WCS_IMAGE_NAME_FOR_CHECKS" | tee -a transient_factory_test31.txt
  fi
  record_timing "    UCAC5_PLATE_SOLVING" "$UCAC5_START_UNIXSEC"
  MAGCAL_START_UNIXSEC=$(date +%s)
  echo "____ Start of magnitude calibration ____" | tee -a transient_factory_test31.txt
  #
  # Double-check that PHOTOMETRIC_CALIBRATION is set earlier
  if [ -z "$PHOTOMETRIC_CALIBRATION" ];then
   echo "ERROR: how did we get in here?! PHOTOMETRIC_CALIBRATION is supposed to be set earlier" | tee -a transient_factory_test31.txt
   exit 1
  fi
  #
  echo "PHOTOMETRIC_CALIBRATION=$PHOTOMETRIC_CALIBRATION" | tee -a transient_factory_test31.txt
  case $PHOTOMETRIC_CALIBRATION in
   "APASS_B")
    echo "Calibrating the magnitude scale with APASS B stars" | tee -a transient_factory_test31.txt
    util/magnitude_calibration.sh B zero_point >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   "APASS_g")
    echo "Calibrating the magnitude scale with APASS g stars" | tee -a transient_factory_test31.txt
    util/magnitude_calibration.sh g zero_point >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   "APASS_V")
    echo "Calibrating the magnitude scale with APASS V stars" | tee -a transient_factory_test31.txt
    util/magnitude_calibration.sh V zero_point >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   "APASS_r")
    echo "Calibrating the magnitude scale with APASS r stars" | tee -a transient_factory_test31.txt
    util/magnitude_calibration.sh r zero_point >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   "APASS_R")
    echo "Calibrating the magnitude scale with APASS R stars" | tee -a transient_factory_test31.txt
    util/magnitude_calibration.sh R zero_point >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   "APASS_I")
    echo "Calibrating the magnitude scale with APASS I stars" | tee -a transient_factory_test31.txt
    util/magnitude_calibration.sh I zero_point >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   "TYCHO2_V")
    echo "Calibrating the magnitude scale with Tycho-2 stars" | tee -a transient_factory_test31.txt
    #############
    #
    # Make sure the WCS-calibrated reference image and the corresponding catalog are here
    # - they will be used by util/transients/calibrate_current_field_with_tycho2.sh
    # (if not present calibrate_current_field_with_tycho2.sh may try to recreate them and collide with a plate solution launched by $0)
    REFERENCE_IMAGE=$(cat vast_summary.log | grep "Ref.  image:" | awk '{print $6}')
    TEST_SUBSTRING=$(basename "$REFERENCE_IMAGE")
    TEST_SUBSTRING="${TEST_SUBSTRING:0:4}"
    if [ "$TEST_SUBSTRING" = "wcs_" ];then
     WCS_CALIBRATED_REFERENCE_IMAGE=$(basename "$REFERENCE_IMAGE")
    else
     WCS_CALIBRATED_REFERENCE_IMAGE=wcs_$(basename "$REFERENCE_IMAGE")
    fi
    SEXTRACTOR_CATALOG_NAME="$WCS_CALIBRATED_REFERENCE_IMAGE".wcscat
    echo "$0 is checking for the presence of non-empty $WCS_CALIBRATED_REFERENCE_IMAGE and $SEXTRACTOR_CATALOG_NAME " | tee -a transient_factory_test31.txt
    if [ ! -s "$WCS_CALIBRATED_REFERENCE_IMAGE" ] || [ ! -s "$SEXTRACTOR_CATALOG_NAME" ] ;then
     echo "$0 has not found non-empty $WCS_CALIBRATED_REFERENCE_IMAGE and $SEXTRACTOR_CATALOG_NAME" | tee -a transient_factory_test31.txt
     echo "wait" | tee -a transient_factory_test31.txt
     wait
    fi
    #############
    # Drain the background util/solve_plate_with_UCAC5 jobs dispatched in the
    # parallel for-loop above BEFORE letting calibrate_current_field_with_tycho2.sh
    # touch the working directory.
    #
    # Why: each of those background jobs runs an internal
    # util/wcs_image_calibration.sh on its image, because
    # util/solve_plate_with_UCAC5 unconditionally re-solves the plate with
    # Astrometry.net (blind_plate_solve_with_astrometry_net() in
    # src/solve_plate_with_UCAC5.c does system("wcs_image_calibration.sh ..."))
    # regardless of whether the input already carries a usable WCS.
    # Separately, calibrate_current_field_with_tycho2.sh itself invokes
    # util/wcs_image_calibration.sh on the reference image when its own
    # SExtractor-catalog check fails. Without the drain here, those two
    # wcs_image_calibration.sh chains run concurrently in the same working
    # directory and race on the reference image's wcs_<basename>.fits
    # (each does cp + strip_wcs_keywords + insert_wcs_header in place on
    # the same filename). The loser aborts with
    #   FITSIO status = 105: couldn't create the named file
    #   ERROR inserting WCS header in ... !!! Aborting further actions!
    # which is non-fatal to the field run (the winner leaves a valid
    # wcs_<basename>.fits behind, downstream uses it) but loud and wasteful.
    #
    # The conditional `wait` above only fires when the WCS image is missing
    # at check time; the race here happens while the file is being modified
    # mid-operation, so the conditional check doesn't catch it. Force an
    # unconditional drain.
    echo "wait (drain background util/solve_plate_with_UCAC5 jobs before Tycho-2 calibration -- avoids wcs_<basename>.fits write race)" | tee -a transient_factory_test31.txt
    wait
    #############
    echo "y" | util/transients/calibrate_current_field_with_tycho2.sh >> transient_factory_test31.txt 2>&1
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$?
    ;;
   *)
    echo "ERROR: unknown value PHOTOMETRIC_CALIBRATION=$PHOTOMETRIC_CALIBRATION" | tee -a transient_factory_test31.txt
    MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=1
    ;;
  esac
  grep 'Estimated ref. image limiting mag.:' vast_summary.log >> transient_factory_test31.txt 2>&1
  # Preserve calib.png plot for this field/config combination
  if [ -f calib.png ];then
   CALIB_PNG_NAME="calib_${FIELD}_$(basename "$SEXTRACTOR_CONFIG_FILE").png"
   if cp calib.png transient_report/"$CALIB_PNG_NAME" ;then
    echo "<br><b>Lightcurve magnitude calibration plot:</b><br><img src=\"$CALIB_PNG_NAME\"><br>" >> transient_factory_test31.txt
   fi
  fi
  # -------- Forced-photometry-on-reference-images filter: per-ref calibration --------
  # See .claude/forced_photometry_reference_filter_design.md.  Gated by
  # FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER=yes.  Must run AFTER the
  # lightcurve calib.png was archived just above, so the archived plot in
  # transient_report/ belongs to the lightcurve calibration and is not later
  # replaced by a per-ref one.  CWD calib.txt / calib.txt_param / calib.png
  # are all free to be clobbered below.
  if [ "$FORCED_PHOTOMETRY_ON_REFERENCE_IMAGES_FILTER" = "yes" ];then
   FORCED_PHOT_ARCHIVED_PNG="transient_report/calib_${FIELD}_$(basename "$SEXTRACTOR_CONFIG_FILE").png"
   if [ ! -f "$FORCED_PHOT_ARCHIVED_PNG" ];then
    echo "Forced-photometry filter: lightcurve calib.png was not archived at $FORCED_PHOT_ARCHIVED_PNG; skipping per-reference-image calibration" | tee -a transient_factory_test31.txt
   else
    # Pick per-reference-image calibration method.  For TYCHO2_V fields the
    # lightcurve uses the LOCAL Tycho-2 catalog; re-using Tycho-2 here keeps
    # the per-ref calibration consistent with the lightcurve calibration AND
    # avoids an expensive VizieR UCAC5/APASS round trip (which is the main
    # source of the forced-photometry-filter runtime overhead).
    FORCED_PHOT_REF_BAND=""
    FORCED_PHOT_REF_CALIB_METHOD=""
    case "$PHOTOMETRIC_CALIBRATION" in
     "APASS_B")  FORCED_PHOT_REF_BAND="B" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "APASS_V")  FORCED_PHOT_REF_BAND="V" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "APASS_g")  FORCED_PHOT_REF_BAND="g" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "APASS_r")  FORCED_PHOT_REF_BAND="r" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "APASS_i")  FORCED_PHOT_REF_BAND="i" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "APASS_R")  FORCED_PHOT_REF_BAND="R" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "APASS_I")  FORCED_PHOT_REF_BAND="I" ; FORCED_PHOT_REF_CALIB_METHOD="apass" ;;
     "TYCHO2_V") FORCED_PHOT_REF_BAND="V" ; FORCED_PHOT_REF_CALIB_METHOD="tycho2" ;;
    esac
    if [ -z "$FORCED_PHOT_REF_CALIB_METHOD" ];then
     echo "Forced-photometry filter: cannot map PHOTOMETRIC_CALIBRATION=$PHOTOMETRIC_CALIBRATION to a calibration method; skipping per-reference-image calibration" | tee -a transient_factory_test31.txt
    else
     echo "Preparing per-reference-image forced-photometry calibration (method=$FORCED_PHOT_REF_CALIB_METHOD band=$FORCED_PHOT_REF_BAND)" | tee -a transient_factory_test31.txt
     for FORCED_PHOT_REF_IMAGE_PATH in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" ;do
      if [ -z "$FORCED_PHOT_REF_IMAGE_PATH" ];then
       continue
      fi
      FORCED_PHOT_REF_BASENAME=$(basename "$FORCED_PHOT_REF_IMAGE_PATH")
      FORCED_PHOT_WCS_REF="wcs_$FORCED_PHOT_REF_BASENAME"
      FORCED_PHOT_WCS_REF="${FORCED_PHOT_WCS_REF/wcs_wcs_/wcs_}"
      FORCED_PHOT_WCS_REF="${FORCED_PHOT_WCS_REF/.fz/}"
      FORCED_PHOT_CALIB_OUT="calib.txt_param_ref_${FORCED_PHOT_WCS_REF}"
      rm -f "${FORCED_PHOT_CALIB_OUT}" "${FORCED_PHOT_CALIB_OUT}.aperture" "${FORCED_PHOT_CALIB_OUT}.FAIL"
      # Remove any stale calib.png from the previous calibration so the one we
      # archive below is guaranteed to correspond to this reference image.
      rm -f calib.png
      if [ ! -s "$FORCED_PHOT_WCS_REF" ];then
       echo "Forced-photometry filter: plate-solved reference image $FORCED_PHOT_WCS_REF is missing; marking FAIL" | tee -a transient_factory_test31.txt
       touch "${FORCED_PHOT_CALIB_OUT}.FAIL"
       continue
      fi
      if [ "$FORCED_PHOT_REF_CALIB_METHOD" = "tycho2" ];then
       # util/calibrate_single_image_with_tycho2.sh runs read_tycho2 + fit_zeropoint
       # internally; on success calib.txt_param is written in CWD.
       util/calibrate_single_image_with_tycho2.sh "$FORCED_PHOT_WCS_REF" >> transient_factory_test31.txt 2>&1
       if [ $? -ne 0 ] || [ ! -s calib.txt_param ];then
        echo "Forced-photometry filter: util/calibrate_single_image_with_tycho2.sh failed for $FORCED_PHOT_WCS_REF; marking FAIL" | tee -a transient_factory_test31.txt
        touch "${FORCED_PHOT_CALIB_OUT}.FAIL"
        continue
       fi
      else
       # APASS / UCAC5 path: calibrate_single_image.sh writes calib.txt, then
       # fit_zeropoint converts it to calib.txt_param.
       util/calibrate_single_image.sh "$FORCED_PHOT_WCS_REF" "$FORCED_PHOT_REF_BAND" >> transient_factory_test31.txt 2>&1
       if [ $? -ne 0 ] || [ ! -s calib.txt ];then
        echo "Forced-photometry filter: util/calibrate_single_image.sh failed for $FORCED_PHOT_WCS_REF; marking FAIL" | tee -a transient_factory_test31.txt
        touch "${FORCED_PHOT_CALIB_OUT}.FAIL"
        continue
       fi
       lib/fit_zeropoint > /dev/null 2>&1
       if [ $? -ne 0 ] || [ ! -s calib.txt_param ];then
        echo "Forced-photometry filter: lib/fit_zeropoint failed for $FORCED_PHOT_WCS_REF; marking FAIL" | tee -a transient_factory_test31.txt
        touch "${FORCED_PHOT_CALIB_OUT}.FAIL"
        continue
       fi
      fi
      mv calib.txt_param "$FORCED_PHOT_CALIB_OUT"
      # Archive the per-reference-image calibration plot produced by
      # lib/fit_zeropoint, clearly labeled so that the lightcurve calibration
      # plot (archived earlier as calib_<FIELD>_<CONFIG>.png) is not confused
      # with the single-image forced-photometry calibration plots.
      if [ -f calib.png ];then
       PER_REF_PNG_NAME="calib_ref_${FORCED_PHOT_WCS_REF%.fits}.png"
       if cp calib.png transient_report/"$PER_REF_PNG_NAME" ;then
        echo "<br><b>Single-image forced-photometry magnitude calibration plot for $FORCED_PHOT_WCS_REF:</b><br><img src=\"$PER_REF_PNG_NAME\"><br>" >> transient_factory_test31.txt
       fi
      fi
      # Reuse the aperture auto-selected by this pass's VaST run for the
      # original reference image instead of re-extracting the plate-solved
      # copy: wcs_<basename>.fits differs from the original only in the FITS
      # header, so the pixel-derived aperture is identical. The aperture is
      # default.sex-specific, so the imageNNNNN.cat.aperture file is accepted
      # only if it is newer than default.sex (the factory installs a fresh
      # default.sex at the start of each config pass, and the VaST run and the
      # SExtractor cache restore both leave the aperture file newer than it) -
      # the same staleness convention find_catalog_in_vast_images_catalogs_log()
      # uses in the C code. Any lookup failure falls through to the original
      # extraction of the wcs_ image, so this is a pure fast path.
      FORCED_PHOT_APERTURE_FROM_VAST_RUN=""
      FORCED_PHOT_VASTRUN_CAT=$(awk -v img="$FORCED_PHOT_REF_IMAGE_PATH" '$2 == img {print $1; exit}' vast_images_catalogs.log 2>/dev/null)
      if [ -n "$FORCED_PHOT_VASTRUN_CAT" ] && [ -s "${FORCED_PHOT_VASTRUN_CAT}.aperture" ] && [ "${FORCED_PHOT_VASTRUN_CAT}.aperture" -nt default.sex ];then
       FORCED_PHOT_APERTURE_FROM_VAST_RUN=$(awk 'NR==1 && $1+0 > 0 {print $1; exit}' "${FORCED_PHOT_VASTRUN_CAT}.aperture")
      fi
      if [ -n "$FORCED_PHOT_APERTURE_FROM_VAST_RUN" ];then
       echo "$FORCED_PHOT_APERTURE_FROM_VAST_RUN" > "${FORCED_PHOT_CALIB_OUT}.aperture"
       echo "Forced-photometry filter: reusing the VaST-run aperture from ${FORCED_PHOT_VASTRUN_CAT}.aperture for $FORCED_PHOT_WCS_REF" >> transient_factory_test31.txt
      elif [ -s "${FORCED_PHOT_WCS_REF}.cat.aperture" ];then
       awk 'NR==1 {print $1; exit}' "${FORCED_PHOT_WCS_REF}.cat.aperture" > "${FORCED_PHOT_CALIB_OUT}.aperture"
      else
       lib/sextract_single_image_noninteractive "$FORCED_PHOT_WCS_REF" 2>/dev/null > "${FORCED_PHOT_CALIB_OUT}.aperture"
      fi
      if [ ! -s "${FORCED_PHOT_CALIB_OUT}.aperture" ];then
       echo "Forced-photometry filter: cannot determine aperture for $FORCED_PHOT_WCS_REF; marking FAIL" | tee -a transient_factory_test31.txt
       rm -f "$FORCED_PHOT_CALIB_OUT" "${FORCED_PHOT_CALIB_OUT}.aperture"
       touch "${FORCED_PHOT_CALIB_OUT}.FAIL"
       continue
      fi
      echo "Forced-photometry filter: calibrated $FORCED_PHOT_WCS_REF -> $FORCED_PHOT_CALIB_OUT (aperture=$(cat "${FORCED_PHOT_CALIB_OUT}.aperture"))" | tee -a transient_factory_test31.txt
      # Airmass-aware zero-point fit for this reference image (optional; see
      # .claude/airmass_zeropoint_forced_photometry_design.md). The fit result is
      # stored next to the per-ref calibration and applied by report_transient.sh;
      # a rejected fit (narrow field, too few stars, noisy slope) means no term.
      if [ "$FORCED_PHOTOMETRY_AIRMASS_ZEROPOINT" = "yes" ];then
       AIRMASS_ZP_SITE_ARGS=()
       if [ -n "$AIRMASS_ZP_SITELAT" ] && [ -n "$AIRMASS_ZP_SITELONG" ];then
        AIRMASS_ZP_SITE_ARGS=(--sitelat "$AIRMASS_ZP_SITELAT" --sitelong "$AIRMASS_ZP_SITELONG")
       fi
       AIRMASS_ZP_REF_TABLE="airmass_zeropoint_fit_table_ref$$.txt"
       AIRMASS_ZP_REF_LINE=$(util/pixel_flux_airmass_correction --fit-airmass-zeropoint "${AIRMASS_ZP_SITE_ARGS[@]}" --calib-param "$FORCED_PHOT_CALIB_OUT" --fit-table "$AIRMASS_ZP_REF_TABLE" calib.txt "${FORCED_PHOT_WCS_REF}.wcscat" "$FORCED_PHOT_WCS_REF" 2>> transient_factory_test31.txt)
       if [ $? -ne 0 ] || [ -z "$AIRMASS_ZP_REF_LINE" ];then
        AIRMASS_ZP_REF_LINE="REJECT_FIT_FAILED 0 0 0 0 0 0 0 0 0"
       fi
       echo "$AIRMASS_ZP_REF_LINE" > "${FORCED_PHOT_CALIB_OUT}.airmass"
       echo "Airmass zero-point for $FORCED_PHOT_WCS_REF: $AIRMASS_ZP_REF_LINE" | tee -a transient_factory_test31.txt
       # Diagnostic plot, gated on matplotlib availability (never an error if missing)
       if [ -f lib/plot_airmass_zeropoint.py ];then
        AIRMASS_ZP_PYBIN=""
        if command -v python3 >/dev/null 2>&1 ;then
         AIRMASS_ZP_PYBIN="python3"
        elif command -v python >/dev/null 2>&1 ;then
         AIRMASS_ZP_PYBIN="python"
        fi
        if [ -n "$AIRMASS_ZP_PYBIN" ];then
         AIRMASS_ZP_REF_PNG="calib_ref_${FORCED_PHOT_WCS_REF%.fits}_airmass.png"
         rm -f "transient_report/$AIRMASS_ZP_REF_PNG"
         "$AIRMASS_ZP_PYBIN" lib/plot_airmass_zeropoint.py "$AIRMASS_ZP_REF_TABLE" "${FORCED_PHOT_CALIB_OUT}.airmass" "transient_report/$AIRMASS_ZP_REF_PNG" "$FORCED_PHOT_WCS_REF" >> transient_factory_test31.txt 2>&1
         if [ -s "transient_report/$AIRMASS_ZP_REF_PNG" ];then
          echo "<br><b>Airmass zero-point diagnostic for $FORCED_PHOT_WCS_REF:</b><br><img src=\"$AIRMASS_ZP_REF_PNG\"><br>" >> transient_factory_test31.txt
         else
          echo "Airmass zero-point diagnostic plot was not produced (matplotlib missing?)" >> transient_factory_test31.txt
         fi
        fi
       fi
       rm -f "$AIRMASS_ZP_REF_TABLE"
      fi
     done
     export REFERENCE_EPOCH__FIRST_IMAGE REFERENCE_EPOCH__SECOND_IMAGE
    fi
   fi
  fi
  # -------- End forced-photometry-on-reference-images filter: per-ref calibration --------
  echo "____ End of magnitude calibration ____" | tee -a transient_factory_test31.txt
  record_timing "    MAGNITUDE_CALIBRATION" "$MAGCAL_START_UNIXSEC"
  MAGCAL_SANITY_CHECK_START_UNIXSEC=$(date +%s)
  # Check that the magnitude calibration actually worked
  for i in $(cat candidates-transients.lst | awk '{print $1}') ;do 
   ### ===> MAGNITUDE LIMITS HARDCODED HERE <===
   #cat "$i" | awk '{print $2}' | util/colstat 2>&1 | grep 'MEAN=' | awk '{if ( $2 < -5 && $2 >18 ) print "ERROR"}' | grep 'ERROR' && break
   # The reference frame might be a few magnitudes deeper than the new frames
   cat "$i" | awk '{print $2}' | util/colstat 2>&1 | grep 'MEAN=' | awk -v var="$FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH" -v var2="$FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH" '{if ( $2 < var && $2 > var2+5.0 ) print "ERROR"}' | grep 'ERROR' && break
  done | grep -q 'ERROR'
  #
  if [ $? -eq 0 ];then
   # Wait for the solve_plate_with_UCAC5 stuff to finish
   echo "wait" | tee -a transient_factory_test31.txt
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   wait
   # Print the output from each temporary file and then delete the file
   for solve_plate_with_UCAC5_tempFile in "${solve_plate_with_UCAC5_tempFiles[@]}"; do
    if [ -f "$solve_plate_with_UCAC5_tempFile" ];then
     echo "############ $solve_plate_with_UCAC5_tempFile (2) ############" | tee -a transient_factory_test31.txt
     cat "$solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
     rm -f "$solve_plate_with_UCAC5_tempFile"
    fi
   done
   # Throw an error
   #echo "ERROR calibrating magnitudes in the field $FIELD (mean mag outside of range)"
   #echo "ERROR calibrating magnitudes in the field $FIELD (mean mag outside of range)" >> transient_factory_test31.txt
   echo "ERROR calibrating magnitudes in the field $FIELD (mean mag outside of range)" | tee -a transient_factory_test31.txt
   echo "***** MAGNITUDE CALIBRATION ERROR (candidate mag is out of the expected range) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   # continue to the next field
   continue
  fi
  if [ $MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE -ne 0 ];then
   # Wait for the solve_plate_with_UCAC5 stuff to finish
   echo "wait" | tee -a transient_factory_test31.txt
   wait
   # Print the output from each temporary file and then delete the file
   for solve_plate_with_UCAC5_tempFile in "${solve_plate_with_UCAC5_tempFiles[@]}"; do
    if [ -f "$solve_plate_with_UCAC5_tempFile" ];then
     echo "############ $solve_plate_with_UCAC5_tempFile (3) ############" | tee -a transient_factory_test31.txt
     cat "$solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
     rm -f "$solve_plate_with_UCAC5_tempFile"
    fi
   done
   # Save image date for it to be displayed in the summary file
   print_image_date_for_logs_in_case_of_emergency_stop "$NEW_IMAGES"/"$CALIBRATION_STATUS_PREFIX""$FIELD"_*_*."$FITS_FILE_EXT""$FITS_FILE_COMPRESSION_POSTFIX" >> transient_factory_test31.txt
   # Throw an error
   #echo "ERROR calibrating magnitudes in the field $FIELD MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE"
   #echo "ERROR calibrating magnitudes in the field $FIELD MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE" >> transient_factory_test31.txt
   echo "ERROR calibrating magnitudes in the field $FIELD MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE=$MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE" | tee -a transient_factory_test31.txt
   echo "***** MAGNITUDE CALIBRATION ERROR (mag calibration script exited with code $MAGNITUDE_CALIBRATION_SCRIPT_EXIT_CODE) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   # continue to the next field
   continue
  fi
  if [ -f 'lightcurve.tmp_emergency_stop_debug' ];then
   # Wait for the solve_plate_with_UCAC5 stuff to finish
   echo "wait" | tee -a transient_factory_test31.txt
   wait
   # Print the output from each temporary file and then delete the file
   for solve_plate_with_UCAC5_tempFile in "${solve_plate_with_UCAC5_tempFiles[@]}"; do
    if [ -f "$solve_plate_with_UCAC5_tempFile" ];then
     echo "############ $solve_plate_with_UCAC5_tempFile (4) ############" | tee -a transient_factory_test31.txt
     cat "$solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
     rm -f "$solve_plate_with_UCAC5_tempFile"
    fi
   done
   # Throw an error
   #echo "ERROR calibrating magnitudes in the field $FIELD (found lightcurve.tmp_emergency_stop_debug)"
   #echo "ERROR calibrating magnitudes in the field $FIELD (found lightcurve.tmp_emergency_stop_debug)" >> transient_factory_test31.txt
   echo "ERROR calibrating magnitudes in the field $FIELD (found lightcurve.tmp_emergency_stop_debug)" | tee -a transient_factory_test31.txt
   echo "############################################################" | tee -a transient_factory_test31.txt
   cat lightcurve.tmp_emergency_stop_debug | tee -a transient_factory_test31.txt
   echo "############################################################" | tee -a transient_factory_test31.txt
   echo "***** MAGNITUDE CALIBRATION ERROR (lightcurve.tmp_emergency_stop_debug) *****" >> transient_factory.log
   echo "############################################################" >> transient_factory.log
   # continue to the next field
   continue
  fi

  record_timing "    MAGCAL_SANITY_CHECK" "$MAGCAL_SANITY_CHECK_START_UNIXSEC"

  # Keep a common JD per frame until all photometry and calibration are
  # complete. The TTU lightcurves now get the UTC midpoint at each source's Y.
  case "${CAMERA_SETTINGS:-}" in
   TTUQ1b1x1|TTUQ2b1x1)
    python3 util/correct_qhy600_timestamps.py 2>&1 | tee -a transient_factory_test31.txt transient_factory.log
    if [ "${PIPESTATUS[0]}" -ne 0 ];then
     echo "Warning: QHY600 timestamp correction did not complete for $FIELD" | tee -a transient_factory_test31.txt transient_factory.log
    fi
    ;;
  esac

  ################## Quality cuts applied to calibrated magnitudes of the candidate transients ##################
  CANDIDATE_FILTERING_TOTAL_START_UNIXSEC=$(date +%s)
  FILTER_START_UNIXSEC=$(date +%s)
  cp -v candidates-transients.lst DEBUG_BACKUP_candidates-transients.lst
  echo "Applying consolidated magnitude filters..." | tee -a transient_factory_test31.txt
  # here we assume that all images are the samesize as $SECOND_EPOCH__SECOND_IMAGE
  IMG_SIZE_STR=$(lib/astrometry/get_image_dimentions "$SECOND_EPOCH__SECOND_IMAGE")
  DIMX=$(echo "$IMG_SIZE_STR" | awk '{print $2}')
  DIMY=$(echo "$IMG_SIZE_STR" | awk '{print $4}')
  if [ -z "$DIMX" ] || [ -z "$DIMY" ]; then
   echo "ERROR in $0 -- cannot get image size using  lib/astrometry/get_image_dimentions $SECOND_EPOCH__SECOND_IMAGE"
   continue
  fi

  if [ $DIMX -lt 300 ];then
   echo "ERROR in $0 -- DIMX=$DIMX seems too small" | tee -a transient_factory_test31.txt
   continue
  fi
  if [ $DIMY -lt 300 ];then
   echo "ERROR in $0 -- DIMY=$DIMY seems too small" | tee -a transient_factory_test31.txt
   continue
  fi
  # Avoid a pipeline of tail/head, awk and grep processes per candidate.
  # Write separately so a missing helper, malformed lightcurve or unsupported
  # filename runs *all* original cuts on the untouched input, in input order.
  if [ -r util/transients/filter_transient_candidates.awk ] &&
     awk -f util/transients/filter_transient_candidates.awk candidates-transients.lst \
         "$DIMX" "$DIMY" "$FRAME_EDGE_OFFSET_PIX" \
         "$FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH" "$FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH" \
         "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" > candidates-transients.tmp &&
     mv candidates-transients.tmp candidates-transients.lst ;then
   record_timing "      FILTER_MAGNITUDE_EDGE_SECOND_EPOCH" "$FILTER_START_UNIXSEC"
  else
   ### ===> MAGNITUDE LIMITS HARDCODED HERE <===
   # Consolidated magnitude filter: applies faint cutoff, bright cutoff, epoch2 mag difference,
   # epoch1 mag difference, and small-amplitude flare filter in a single pass per candidate.
   # This replaces 6 separate loops that each re-read the lightcurve files.
   for i in $(awk '{print $1}' candidates-transients.lst) ;do
    NLINES=$(wc -l < "$i")
    TAIL2_MAG=$(tail -n2 "$i" | awk '{print $2}')
    # Convert newlines/tabs to spaces for awk processing
    TAIL2_MAG_ONELINE=${TAIL2_MAG//[$'\t\r\n ']/ }
    # Faint magnitude cutoff: average of last 2 mags > faint limit?
    TEST=$(echo "$TAIL2_MAG_ONELINE" | awk -v var="$FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH" '{print ((($1+$2)/2>var)?1:0)}')
    if [ $TEST -ne 0 ];then continue ;fi
    # Bright magnitude cutoff: average of last 2 mags < bright limit?
    TEST=$(echo "$TAIL2_MAG_ONELINE" | awk -v var="$FILTER_BRIGHT_MAG_CUTOFF_TRANSIENT_SEARCH" '{print ((($1+$2)/2<var)?1:0)}')
    if [ $TEST -ne 0 ];then continue ;fi
    # Epoch 2 mag difference: |mag1 - mag2| > 0.4?
    TEST=$(echo "$TAIL2_MAG_ONELINE" | awk '{d=$1-$2; if(d<0)d=-d; if(d>0.4) print 1; else print 0}')
    if [ $TEST -ne 0 ];then continue ;fi
    # Epoch 1 mag difference (only for 4+ line lightcurves with two reference images)
    if [ $NLINES -ge 4 ];then
     HEAD2_MAG=$(head -n2 "$i" | awk '{print $2}')
     HEAD2_MAG_ONELINE=${HEAD2_MAG//[$'\t\r\n ']/ }
     TEST=$(echo "$HEAD2_MAG_ONELINE" | awk '{d=$1-$2; if(d<0)d=-d; if(d>1.0) print 1; else print 0}')
     if [ $TEST -ne 0 ];then continue ;fi
    fi
    # Small-amplitude flare filter (only for 3+ line lightcurves)
    if [ $NLINES -ge 3 ];then
     FIRSTEPOCH_MAG=$(head -n1 "$i" | awk '{print $2}')
     MEANMAGSECONDEPOCH=$(echo "$TAIL2_MAG_ONELINE" | awk '{print ($1+$2)/2}')
     TEST=$(echo "$FIRSTEPOCH_MAG" "$MEANMAGSECONDEPOCH" | awk '{if ( ($1-$2)<0.5 ) print 1; else print 0}')
     if [ $TEST -ne 0 ];then continue ;fi
    fi
    grep "$i" candidates-transients.lst | head -n1
   done > candidates-transients.tmp ; mv candidates-transients.tmp candidates-transients.lst
   record_timing "      FILTER_MAGNITUDE_CONSOLIDATED" "$FILTER_START_UNIXSEC"

   ############################################
   # Remove candidates close to frame edge
   FILTER_START_UNIXSEC=$(date +%s)
   ### ===> IMAGE EDGE OFFSET HARDCODED HERE <===
   for i in $(cat candidates-transients.lst | awk '{print $1}') ;do
    cat "$i" | awk "{if ( \$4>$FRAME_EDGE_OFFSET_PIX && \$4<$DIMX-$FRAME_EDGE_OFFSET_PIX && \$5>$FRAME_EDGE_OFFSET_PIX && \$5<$DIMY-$FRAME_EDGE_OFFSET_PIX ) print \"YES\"; else print \"NO\" }" | grep -q 'NO'
    if [ $? -ne 0 ];then
     # If there was no "NO" answer for any of the lines
     grep "$i" candidates-transients.lst | head -n1
    fi
   done > candidates-transients.tmp ; mv candidates-transients.tmp candidates-transients.lst
   record_timing "      FILTER_FRAME_EDGE" "$FILTER_START_UNIXSEC"
   ############################################

   FILTER_START_UNIXSEC=$(date +%s)
   # Make sure each candidate is detected on the two second-epoch images, not any other combination
   for i in $(cat candidates-transients.lst | awk '{print $1}') ;do
    grep -q "$SECOND_EPOCH__FIRST_IMAGE" "$i"
    if [ $? -ne 0 ];then
     continue
    fi
    grep -q "$SECOND_EPOCH__SECOND_IMAGE" "$i"
    if [ $? -ne 0 ];then
     continue
    fi
    grep "$i" candidates-transients.lst | head -n1
   done > candidates-transients.tmp ; mv candidates-transients.tmp candidates-transients.lst
   record_timing "      FILTER_SECOND_EPOCH_VERIFY" "$FILTER_START_UNIXSEC"

  fi
  record_timing "    CANDIDATE_FILTERING_TOTAL" "$CANDIDATE_FILTERING_TOTAL_START_UNIXSEC"

  ### Prepare the exclusion lists for this field
  EXCLUSION_LIST_PREPARATION_START_UNIXSEC=$(date +%s)
  echo "Preparing the exclusion lists for this field" | tee -a transient_factory_test31.txt
  # move it here to do it once
  SECOND_EPOCH_IMAGE_ONE=$(cat vast_image_details.log | awk '{print $17}' | head -n3 | tail -n1)
  WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE="wcs_$(basename "$SECOND_EPOCH_IMAGE_ONE")"
  WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE="${WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE/wcs_wcs_/wcs_}"
  WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE="${WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE/.fz/}"
  # We must double-check here that the input is not a compressed image as sky2xy will not be able to handle it
  basename "$WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE" | grep -q '\.fz$' || file "$WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE" | grep 'FITS image' | grep -q 'compress'
  if [ $? -eq 0 ];then
   echo "ERROR in $0 -- $WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE is a compressed FITS image about to be passed to sky2xy" | tee -a transient_factory_test31.txt
   exit 1
  fi
  # Exclude the previously considered candidates
  if [ ! -s exclusion_list.txt ];then
   if [ -s "$EXCLUSION_LIST" ];then
    #SECOND_EPOCH_IMAGE_ONE=$(cat vast_image_details.log | awk '{print $17}' | head -n3 | tail -n1)
    #WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE=wcs_"$(basename $SECOND_EPOCH_IMAGE_ONE)"
    {
     lib/bin/sky2xy "$WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE" "@$EXCLUSION_LIST" | grep -v -e 'off image' -e 'offscale' | awk '{print $1" "$2}' > exclusion_list.txt
     cp exclusion_list.txt local_wcs_cache/ >> transient_factory_test31.txt 2>&1
    } &
   fi
  fi
  # Exclude stars from the Bright Star Catalog with magnitudes < 3
  if [ ! -s exclusion_list_bbsc.txt ];then
   if [ -s lib/catalogs/brightbright_star_catalog_radeconly.txt ];then
    #SECOND_EPOCH_IMAGE_ONE=$(cat vast_image_details.log | awk '{print $17}' | head -n3 | tail -n1)
    #WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE=wcs_"$(basename $SECOND_EPOCH_IMAGE_ONE)"
    {
     lib/bin/sky2xy "$WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE" @lib/catalogs/brightbright_star_catalog_radeconly.txt | grep -v -e 'off image' -e 'offscale' | awk '{print $1" "$2}' > exclusion_list_bbsc.txt
     # No need to copy to local_wcs_cache/ - the file survives in the working directory between SExtractor config runs
     #cp exclusion_list_bbsc.txt local_wcs_cache/ >> transient_factory_test31.txt 2>&1
    } &
   fi
  fi
  # Exclude stars from the Bright Star Catalog with magnitudes < 7
  if [ ! -s exclusion_list_bsc.txt ];then
   if [ -s lib/catalogs/bright_star_catalog_radeconly.txt ];then
    #SECOND_EPOCH_IMAGE_ONE=$(cat vast_image_details.log | awk '{print $17}' | head -n3 | tail -n1)
    #WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE=wcs_"$(basename $SECOND_EPOCH_IMAGE_ONE)"
    {
     lib/bin/sky2xy "$WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE" @lib/catalogs/bright_star_catalog_radeconly.txt | grep -v -e 'off image' -e 'offscale' | awk '{print $1" "$2}' > exclusion_list_bsc.txt
     # No need to copy to local_wcs_cache/ - the file survives in the working directory between SExtractor config runs
     #cp exclusion_list_bsc.txt local_wcs_cache/ >> transient_factory_test31.txt 2>&1
    } &
   fi
  fi
  # Exclude bright Tycho-2 stars, by default the magnitude limit is set to vt < 9
  if [ ! -s exclusion_list_tycho2.txt ];then
   if [ -s lib/catalogs/list_of_bright_stars_from_tycho2.txt ];then
    #SECOND_EPOCH_IMAGE_ONE=$(cat vast_image_details.log | awk '{print $17}' | head -n3 | tail -n1)
    #WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE=wcs_"$(basename $SECOND_EPOCH_IMAGE_ONE)"
    {
     lib/bin/sky2xy "$WCS_SOLVED_SECOND_EPOCH_IMAGE_ONE" @lib/catalogs/list_of_bright_stars_from_tycho2.txt | grep -v -e 'off image' -e 'offscale' | awk '{print $1" "$2}' | lib/deg2hms - > exclusion_list_tycho2.txt
     # No need to copy to local_wcs_cache/ - the file survives in the working directory between SExtractor config runs
     #cp exclusion_list_tycho2.txt local_wcs_cache/ >> transient_factory_test31.txt 2>&1
    } &
   fi
  fi
  ###
  record_timing "    EXCLUSION_LIST_PREPARATION" "$EXCLUSION_LIST_PREPARATION_START_UNIXSEC"
  echo "Done with filtering" | tee -a transient_factory_test31.txt
  ###############################################################################################################

  ###############################################################################################################
  # Check if the number of detected transients is suspiciously large
  NUMBER_OF_DETECTED_TRANSIENTS=$(wc -l < candidates-transients.lst)
  echo "Found $NUMBER_OF_DETECTED_TRANSIENTS candidate transients before the final filtering.  (Hard limit: $NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT)" | tee -a transient_factory_test31.txt
  if [ $NUMBER_OF_DETECTED_TRANSIENTS -gt $NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_HARD_LIMIT ];then
   echo "ERROR Too many candidates before filtering ($NUMBER_OF_DETECTED_TRANSIENTS)... Skipping SE run ($SEXTRACTOR_CONFIG_FILE)" | tee -a transient_factory_test31.txt
   # this is for UCAC5 plate solver
   echo "wait" | tee -a transient_factory_test31.txt
   wait
   # Print the output from each temporary file and then delete the file
   for solve_plate_with_UCAC5_tempFile in "${solve_plate_with_UCAC5_tempFiles[@]}"; do
    if [ -f "$solve_plate_with_UCAC5_tempFile" ];then
     echo "############ $solve_plate_with_UCAC5_tempFile (5) ############" | tee -a transient_factory_test31.txt
     cat "$solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
     rm -f "$solve_plate_with_UCAC5_tempFile"
    fi
   done
   #
   #continue
   # The NUMBER_OF_DETECTED_TRANSIENTS limit may be reached at the first SE run,
   # In that case, we want to drop this run and continue with the second run hoping it will be better
  else
   if [ $NUMBER_OF_DETECTED_TRANSIENTS -gt $NUMBER_OF_DETECTED_TRANSIENTS_BEFORE_FILTERING_SOFT_LIMIT ];then
    echo "ERROR Too many candidates before filtering ($NUMBER_OF_DETECTED_TRANSIENTS)... Dropping flares..." | tee -a transient_factory_test31.txt
    # if yes, remove flares, keep only new objects
    while read -r FLAREOUTFILE A B ;do
     grep -v "$FLAREOUTFILE" candidates-transients.lst > candidates-transients.tmp
     mv candidates-transients.tmp candidates-transients.lst
    done < candidates-flares.lst
   fi
   
   # Can do more stuff while waiting
   #
   # Print seeing statistics
   SEEING_AND_LIMITING_MAG_START_UNIXSEC=$(date +%s)
   echo "Median FWHM seeing for isolated stars:" | tee -a transient_factory_test31.txt
   #for IMG_CATALOG_FOR_SEEING_STAT in image0000?.cat ;do
   # There may be image00000.cat in the current directory
   for IMG_CATALOG_FOR_SEEING_STAT in $(cat vast_images_catalogs.log | awk '{print $1}') ;do
    cat "$IMG_CATALOG_FOR_SEEING_STAT" | awk '{if( $22 < 2 && $23 > 0 ) print $23}' | util/colstat 2>&1 | grep ' MEDIAN= ' | awk '{printf "%4.1f pix  ",$2}'
    basename $(grep "$IMG_CATALOG_FOR_SEEING_STAT" vast_images_catalogs.log  | awk '{print $2}')
   done | tee -a transient_factory_test31.txt
   #
   #
   echo "Limiting magnitude estimates:" | tee -a transient_factory_test31.txt
   grep -v \# vast_limiting_magnitude.log | while read -r IMGPATH LIM_MAG_INST LIM_MAG REST_JUST_IN_CASE ;do
    echo "$LIM_MAG "$(basename "$IMGPATH") | awk '{printf " %4.1f mag.  %s\n", $1, $2}'
   done | tee -a transient_factory_test31.txt
   SNR_LIM=$(grep MIN_SNR_TRANSIENT_DETECTION src/vast_limits.h | awk '{print $3}')
   SNR_MAG_LIM=$(grep -v '^#' vast_limiting_magnitude.log | tail -n 2 | awk '{print $NF}' | sort -n | head -n 1 | awk '{printf "%4.1f", $1}')
   lib/create_data
   ALLIMG_MAG_LIM=$(grep '  4  ' vast_lightcurve_statistics.log | awk '{print $1}'  | util/colstat 2>&1 | grep 'percen80= ' | awk '{printf "%4.1f", $2}')
   echo "All-image limiting magnitude estimate:  $SNR_MAG_LIM (SNR $SNR_LIM)  $ALLIMG_MAG_LIM (80% of stars)  with $SEXTRACTOR_CONFIG_FILE
The first estimate is the magnitude of a star detected with a signal-to-noise ratio of $SNR_LIM following Karpov (2025, Acta Polytechnica, 65, 50). 
This value should be representative of the faintest stars clearly visible in the image. 
The brighter of the limiting magnitude estimates for the two second-epoch images is reported here.
The second estimate is the 80th percentile of the magnitude distribution of stars detected on all four images.
This value is representative of the faintest object that may enter the candidate transients list.
The hard cut-off for the candidate transients is $FILTER_FAINT_MAG_CUTOFF_TRANSIENT_SEARCH mag." | tee -a transient_factory_test31.txt

   record_timing "    SEEING_AND_LIMITING_MAG" "$SEEING_AND_LIMITING_MAG_START_UNIXSEC"

   WAIT_FOR_UCAC5_START_UNIXSEC=$(date +%s)
   echo "Waiting for UCAC5 plate solver" | tee -a transient_factory_test31.txt
   # this is for UCAC5 plate solver AND parallel exclusion list preparation AND planets.txt and friends
   echo "wait" | tee -a transient_factory_test31.txt
   wait
   # Print the output from each temporary file and then delete the file
   for solve_plate_with_UCAC5_tempFile in "${solve_plate_with_UCAC5_tempFiles[@]}"; do
    if [ -f "$solve_plate_with_UCAC5_tempFile" ];then
     echo "############ $solve_plate_with_UCAC5_tempFile (6) ############" | tee -a transient_factory_test31.txt
     cat "$solve_plate_with_UCAC5_tempFile" | tee -a transient_factory_test31.txt
     rm -f "$solve_plate_with_UCAC5_tempFile"
    fi
   done

   # Save the solved plates to the local WCS cache - this is the ONE place
   # that writes local_wcs_cache/. It deliberately runs only after the
   # background util/solve_plate_with_UCAC5 jobs have been drained above,
   # so the cached header is the FINAL one including the SIP refit.
   # Caching any earlier (e.g. in the plate-verify block) would store the
   # pre-refit astrometry.net solution, and the next SExtractor pass would
   # symlink that stale header back in - every sky position computed from
   # it then inherits its corner errors (the 2026-08-13 Cyg-05 NP Lyr
   # 65-arcsec misplacement).
   if [ "$SEXTRACTOR_CONFIG_FILE" == "$SEXTRACTOR_CONFIG_BRIGHTSTARPASS" ];then
    if [ ! -d local_wcs_cache/ ];then
     mkdir local_wcs_cache
    fi
    for WCS_CACHE_SAVE_IMAGE in $(awk '{print $17}' vast_image_details.log) ;do
     WCS_CACHE_SAVE_NAME=wcs_"$(basename "$WCS_CACHE_SAVE_IMAGE")"
     WCS_CACHE_SAVE_NAME=${WCS_CACHE_SAVE_NAME/wcs_wcs_/wcs_}
     WCS_CACHE_SAVE_NAME="${WCS_CACHE_SAVE_NAME/.fz/}"
     if [ -s "$WCS_CACHE_SAVE_NAME" ] && [ ! -L "$WCS_CACHE_SAVE_NAME" ];then
      echo "Saving the final (post-refit) $WCS_CACHE_SAVE_NAME to local_wcs_cache/" | tee -a transient_factory_test31.txt
      cp -v "$WCS_CACHE_SAVE_NAME" local_wcs_cache/ >> transient_factory_test31.txt 2>&1
     fi
    done
   fi

   ###################################
   # Pre-local-correction WCS quality comparison.
   # By this point the parallel util/solve_plate_with_UCAC5 invocations above
   # have completed and their stdout+stderr (containing one
   # "WCS_QUALITY_DIAG: file=... ..." line per image) have been cat'd into
   # transient_factory_test31.txt by the (6) loop just above. Compare each
   # new image's overall MAD-derived sigma and worst-quadrant-to-overall-
   # sigma ratio against the average of the two reference images. A
   # worsening of more than WCS_QUALITY_RATIO_THRESHOLD-fold raises a
   # WARNING that the _summary page picks up via the existing log-grepping
   # machinery (same path the pointing-accuracy WARNINGs use).
   #
   # Only run on the brightstar (= first) SExtractor pass. The WCS solution
   # itself does not change between passes, but the matched-star sample fed
   # to util/solve_plate_with_UCAC5 does (each pass uses a different
   # SExtractor catalogue), so the MAD-based sigmas come out very close
   # but not exactly equal. The differences are well below the 2x warn
   # threshold, so re-running the comparison would just duplicate the same
   # conclusion at the cost of 8 awk passes over the steadily-growing
   # transient_factory_test31.txt log per pass. Skip them.
   ###################################
   if [ "$SEXTRACTOR_CONFIG_FILE" == "$SEXTRACTOR_CONFIG_BRIGHTSTARPASS" ]; then
    WCS_QUALITY_RATIO_THRESHOLD=2.0

    REF1_DIAG_NAME=$(image_basename_for_wcs_quality_diag "$REFERENCE_EPOCH__FIRST_IMAGE")
    REF2_DIAG_NAME=$(image_basename_for_wcs_quality_diag "$REFERENCE_EPOCH__SECOND_IMAGE")
    NEW1_DIAG_NAME=$(image_basename_for_wcs_quality_diag "$SECOND_EPOCH__FIRST_IMAGE")
    NEW2_DIAG_NAME=$(image_basename_for_wcs_quality_diag "$SECOND_EPOCH__SECOND_IMAGE")

    REF1_SIGMA=$(extract_wcs_quality_field "$REF1_DIAG_NAME" "sigma_overall_arcsec")
    REF2_SIGMA=$(extract_wcs_quality_field "$REF2_DIAG_NAME" "sigma_overall_arcsec")
    NEW1_SIGMA=$(extract_wcs_quality_field "$NEW1_DIAG_NAME" "sigma_overall_arcsec")
    NEW2_SIGMA=$(extract_wcs_quality_field "$NEW2_DIAG_NAME" "sigma_overall_arcsec")

    REF1_RATIO=$(extract_wcs_quality_field "$REF1_DIAG_NAME" "worst_quadrant_to_overall_ratio")
    REF2_RATIO=$(extract_wcs_quality_field "$REF2_DIAG_NAME" "worst_quadrant_to_overall_ratio")
    NEW1_RATIO=$(extract_wcs_quality_field "$NEW1_DIAG_NAME" "worst_quadrant_to_overall_ratio")
    NEW2_RATIO=$(extract_wcs_quality_field "$NEW2_DIAG_NAME" "worst_quadrant_to_overall_ratio")

    REF_SIGMA_AVG=$(average_two_numbers "$REF1_SIGMA" "$REF2_SIGMA")
    REF_RATIO_AVG=$(average_two_numbers "$REF1_RATIO" "$REF2_RATIO")

    echo "###################################
# Pre-local-correction WCS quality summary (see WCS_QUALITY_DIAG lines above)
ref1=$REF1_DIAG_NAME sigma_overall=${REF1_SIGMA:-N/A} worst_q_ratio=${REF1_RATIO:-N/A}
ref2=$REF2_DIAG_NAME sigma_overall=${REF2_SIGMA:-N/A} worst_q_ratio=${REF2_RATIO:-N/A}
new1=$NEW1_DIAG_NAME sigma_overall=${NEW1_SIGMA:-N/A} worst_q_ratio=${NEW1_RATIO:-N/A}
new2=$NEW2_DIAG_NAME sigma_overall=${NEW2_SIGMA:-N/A} worst_q_ratio=${NEW2_RATIO:-N/A}
reference average sigma_overall=${REF_SIGMA_AVG:-N/A} worst_q_ratio=${REF_RATIO_AVG:-N/A}
warn-on-ratio threshold: ${WCS_QUALITY_RATIO_THRESHOLD}x reference
###################################" | tee -a transient_factory_test31.txt

    # Reference-image plate-solution consistency check. The two reference
    # images show the same sky field, so their astrometric residuals must
    # be similar; a large mismatch means the worse one carries a broken
    # (usually cached or header-inherited) plate solution. The magnitude
    # calibration is performed against the FIRST reference image, so a bad
    # reference plate solution silently shifts every reported magnitude by
    # magnitudes (and floods the report with bogus "brightenings").
    # Report an ERROR (the summary page turns the field row red) but
    # continue processing so the report is still produced for inspection.
    # The case of BOTH reference images having bad plate solutions slips
    # past this ratio test by construction; it is caught instead by the
    # calibration-star yield check in the magnitude calibration scripts.
    WCS_REF_SIGMA_CONSISTENCY_RATIO_THRESHOLD=10.0
    if [ -n "$REF1_SIGMA" ] && [ -n "$REF2_SIGMA" ]; then
     if awk -v a="$REF1_SIGMA" -v b="$REF2_SIGMA" -v t="$WCS_REF_SIGMA_CONSISTENCY_RATIO_THRESHOLD" 'BEGIN { exit !( a > 0 && b > 0 && ( a / b > t || b / a > t ) ) }' ; then
      if awk -v a="$REF1_SIGMA" -v b="$REF2_SIGMA" 'BEGIN { exit !( a > b ) }' ; then
       BAD_REF_DIAG_NAME="$REF1_DIAG_NAME"
       BAD_REF_SIGMA="$REF1_SIGMA"
       GOOD_REF_SIGMA="$REF2_SIGMA"
      else
       BAD_REF_DIAG_NAME="$REF2_DIAG_NAME"
       BAD_REF_SIGMA="$REF2_SIGMA"
       GOOD_REF_SIGMA="$REF1_SIGMA"
      fi
      echo "ERROR: reference image $BAD_REF_DIAG_NAME has a bad plate solution (astrometric residuals $BAD_REF_SIGMA arcsec while the other reference image of the same field has $GOOD_REF_SIGMA arcsec) - the magnitude calibration relying on it is unreliable" | tee -a transient_factory_test31.txt
      echo "***** REFERENCE IMAGE PLATE SOLUTION ERROR ($BAD_REF_DIAG_NAME residuals $BAD_REF_SIGMA arcsec vs $GOOD_REF_SIGMA arcsec) *****" >> transient_factory.log
      echo "############################################################" >> transient_factory.log
     fi
    fi

    # If either new image's sigma or worst_quadrant_to_overall_ratio exceeds
    # the threshold relative to the reference average, retry that image's
    # plate solve. Absolute TTU failures first get bounded small-radius
    # recovery; order 2 remains the fallback. Reference images are not retried.
    # The sigma floor suppresses only the overall-sigma trigger below a
    # quarter of a pixel. The independent worst-quadrant trigger still applies.
    # Without the floor, unusually sharp reference images would cause retries
    # of ordinary sub-arcsecond solutions.
    WCS_QUALITY_RETRY_SIGMA_FLOOR_ARCSEC=$(echo "${IMAGE_SCALE_ARCSECPIX:-0}" | awk '{floor_arcsec= 0.25 * ($1+0); if (floor_arcsec <= 0) floor_arcsec= 1.0; printf "%.2f", floor_arcsec}')
    # The last argument is the absolute worst-region residual above which a
    # plate solver that REFUSED to refit the SIP is telling us the frame needs
    # re-solving rather than that it was already good enough to leave alone.
    # One pixel, and the separation is not marginal: over the 643 refit
    # rejections of 2026-09-13 the kept baseline had a median of 0.44 arcsec and
    # a maximum of 1.10 arcsec, then jumped straight to 19.8-24.5 arcsec for the
    # four frames that genuinely needed a fresh solve. One pixel sits in that
    # gap with a factor of five of clearance on either side.
    WCS_QUALITY_RETRY_BAD_REFIT_BASELINE_ARCSEC=$(echo "${IMAGE_SCALE_ARCSECPIX:-0}" | awk '{limit_arcsec= 1.0 * ($1+0); if (limit_arcsec <= 0) limit_arcsec= 5.0; printf "%.2f", limit_arcsec}')
    if ! retry_wcs_with_lower_tweak_order "$SECOND_EPOCH__FIRST_IMAGE"  "1st new image" "$NEW1_SIGMA" "$NEW1_RATIO" "$REF_SIGMA_AVG" "$REF_RATIO_AVG" "$WCS_QUALITY_RATIO_THRESHOLD" "$UCAC5_PLATESOLVE_ITERATIONS" "$WCS_QUALITY_RETRY_SIGMA_FLOOR_ARCSEC" "$WCS_QUALITY_RETRY_BAD_REFIT_BASELINE_ARCSEC"; then
     echo "ERROR: cannot safely restore the plate solution after a quality retry; stopping processing" | tee -a transient_factory_test31.txt transient_factory.log
     exit 1
    fi
    if ! retry_wcs_with_lower_tweak_order "$SECOND_EPOCH__SECOND_IMAGE" "2nd new image" "$NEW2_SIGMA" "$NEW2_RATIO" "$REF_SIGMA_AVG" "$REF_RATIO_AVG" "$WCS_QUALITY_RATIO_THRESHOLD" "$UCAC5_PLATESOLVE_ITERATIONS" "$WCS_QUALITY_RETRY_SIGMA_FLOOR_ARCSEC" "$WCS_QUALITY_RETRY_BAD_REFIT_BASELINE_ARCSEC"; then
     echo "ERROR: cannot safely restore the plate solution after a quality retry; stopping processing" | tee -a transient_factory_test31.txt transient_factory.log
     exit 1
    fi

    # Re-extract metrics after possible retries so the warnings below
    # reflect the FINAL post-retry quality, not the pre-retry state.
    NEW1_SIGMA=$(extract_wcs_quality_field "$NEW1_DIAG_NAME" "sigma_overall_arcsec")
    NEW2_SIGMA=$(extract_wcs_quality_field "$NEW2_DIAG_NAME" "sigma_overall_arcsec")
    NEW1_RATIO=$(extract_wcs_quality_field "$NEW1_DIAG_NAME" "worst_quadrant_to_overall_ratio")
    NEW2_RATIO=$(extract_wcs_quality_field "$NEW2_DIAG_NAME" "worst_quadrant_to_overall_ratio")

    # Non-fatal per-quadrant coverage check, run HERE rather than before the
    # retries: a retry that repairs a broken solution would otherwise leave an
    # ERROR standing about a problem the pipeline had just fixed, which is what
    # happened to Lac-01-Q2b1x1 on 2026-09-13 - the message survived a retry
    # that took the image from 7.578 to 0.516 arcsec and brought all four
    # quadrants back to within 1.4% of the other image. Running it after the
    # re-extraction above is only safe because the revert path inside
    # retry_wcs_with_lower_tweak_order now re-states the diagnostic of the
    # solution it restores.
    report_new_image_quadrant_count_changes "$NEW1_DIAG_NAME" "$NEW2_DIAG_NAME"
    # ... and the absolute check, which also catches two equally bad images
    report_new_image_bad_worst_quadrant "$NEW1_DIAG_NAME" "1st new image" "$WCS_QUALITY_RETRY_BAD_REFIT_BASELINE_ARCSEC"
    report_new_image_bad_worst_quadrant "$NEW2_DIAG_NAME" "2nd new image" "$WCS_QUALITY_RETRY_BAD_REFIT_BASELINE_ARCSEC"

    warn_if_wcs_quality_worse_than_reference "1st new image" "$NEW1_SIGMA" "$REF_SIGMA_AVG" "sigma_overall_arcsec"
    warn_if_wcs_quality_worse_than_reference "2nd new image" "$NEW2_SIGMA" "$REF_SIGMA_AVG" "sigma_overall_arcsec"
    warn_if_wcs_quality_worse_than_reference "1st new image" "$NEW1_RATIO" "$REF_RATIO_AVG" "worst_quadrant_to_overall_ratio"
    warn_if_wcs_quality_worse_than_reference "2nd new image" "$NEW2_RATIO" "$REF_RATIO_AVG" "worst_quadrant_to_overall_ratio"

    # Diagnostic plot per image: the astrometric residual vector field of all
    # UCAC5-matched stars (measured minus catalog position). Reads the same
    # .wcscat.astrometric_residuals files that fed the sigma statistics above.
    # A radial fall-off, a one-sided gap, or a clear diagonal cut signals an
    # unmodeled spatial distortion the SIP fit could not absorb (e.g., a
    # TAN-only solution over a wide field, or differential atmospheric
    # refraction at high airmass). One PNG per image, embedded in the HTML
    # processing log next to the WCS quality summary just printed.
    # make_astrometric_residuals_plot prefers the Python plotter and falls back
    # to the PGPLOT C tool. If neither produces a plot we emit a WARNING so the
    # absence is visible in the log rather than silently swallowed.
    if [ "$NMW_ARTSTAR_INJECTED_COMPACT_REPORT" = "yes" ];then
     echo "Compact artificial-star report: skipping astrometric residual plots" >> transient_factory_test31.txt
    elif [ -f lib/plot_astrometric_residuals_xy.py ] || [ -x lib/plot_astrometric_residuals_xy ];then
     echo "<br><b>Astrometric residual vector field (catalog-matched stars):</b><br>" >> transient_factory_test31.txt
     for WCS_RES_IMG_FOR_PLOT in "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ; do
      if [ -z "$WCS_RES_IMG_FOR_PLOT" ];then
       continue
      fi
      # The residuals file written by util/solve_plate_with_UCAC5 lives in
      # cwd as wcs_<basename without .fz>.wcscat.astrometric_residuals. Build
      # the matching wcs_-prefixed image path to hand to the plotter.
      WCS_MATCH_PLOT_INPUT="wcs_$(basename "$WCS_RES_IMG_FOR_PLOT")"
      WCS_MATCH_PLOT_INPUT="${WCS_MATCH_PLOT_INPUT/wcs_wcs_/wcs_}"
      WCS_MATCH_PLOT_INPUT="${WCS_MATCH_PLOT_INPUT/.fz/}"
      if [ ! -s "${WCS_MATCH_PLOT_INPUT}.wcscat.astrometric_residuals" ];then
       echo "WARNING: no astrometric residual plot for ${WCS_MATCH_PLOT_INPUT}: residuals file ${WCS_MATCH_PLOT_INPUT}.wcscat.astrometric_residuals is missing or empty (plate solve produced no catalog matches?)" | tee -a transient_factory_test31.txt
       continue
      fi
      # The plotters strip .fts/.fits/.fit before appending the suffix.
      WCS_MATCH_PLOT_PNG=$(echo "$WCS_MATCH_PLOT_INPUT" | sed -e 's/\.fts$//' -e 's/\.fits$//' -e 's/\.fit$//')_astrometric_residuals.png
      if make_astrometric_residuals_plot "$WCS_MATCH_PLOT_INPUT" ;then
       if cp "$WCS_MATCH_PLOT_PNG" "transient_report/$WCS_MATCH_PLOT_PNG" ;then
        echo "<img src=\"$WCS_MATCH_PLOT_PNG\"><br>" >> transient_factory_test31.txt
       else
        echo "WARNING: astrometric residual plot $WCS_MATCH_PLOT_PNG was produced but could not be copied into transient_report/" | tee -a transient_factory_test31.txt
       fi
      else
       echo "WARNING: no astrometric residual plot produced for ${WCS_MATCH_PLOT_INPUT} -- both lib/plot_astrometric_residuals_xy.py and lib/plot_astrometric_residuals_xy failed to create ${WCS_MATCH_PLOT_PNG} (see messages above)" | tee -a transient_factory_test31.txt
      fi
     done
    else
     echo "WARNING: no astrometric residual plotter available (neither lib/plot_astrometric_residuals_xy.py nor lib/plot_astrometric_residuals_xy) -- skipping residual plots" | tee -a transient_factory_test31.txt
    fi
   else
    echo "Skipping WCS quality comparison: not the first SExtractor pass ($SEXTRACTOR_CONFIG_FILE)" | tee -a transient_factory_test31.txt
   fi

   record_timing "    WAIT_FOR_UCAC5" "$WAIT_FOR_UCAC5_START_UNIXSEC"

   # UNMW saves the inputs once, on the normal faint pass. The
   # bright-star lists miss faint reference sources, and the optional deeper
   # pass can merge neighbours. Use the final WCS and .wcscat files before
   # the next pass replaces them, even on fields with zero candidates.
   if [ -n "${UNMW_SPACECRAFT_HOOK:-}" ] && [ -z "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" ] &&
      [ "$SEXTRACTOR_CONFIG_FILE" = "default.sex.telephoto_lens_vSTL" ];then
    case "$CAMERA_SETTINGS" in
     TTUQ1b1x1|TTUQ2b1x1)
      # Skip even the snapshot on known failures (including no dither).
      # The wrapper checks the final report, including later passes and
      # the nightly summary limits, before starting the actual search.
      if grep --quiet 'ERROR' transient_factory_test31.txt ;then
       echo "Warning: spacecraft inputs skipped for $FIELD (transient search error)" >> transient_factory.log
      elif [ "$GAIA_DR2_CLIENT" = "none" ];then
       echo "Warning: spacecraft measurements skipped for $FIELD (catalog check disabled)" >> transient_factory.log
      elif [[ "$UNMW_SPACECRAFT_HOOK" != /* ]] || [ ! -r "$UNMW_SPACECRAFT_HOOK" ] || [ -z "${UNMW_SPACECRAFT_PYTHON:-}" ];then
       echo "Warning: spacecraft measurements skipped for $FIELD (check hook and interpreter settings)" >> transient_factory.log
      elif ! $TIMEOUTCOMMAND "$UNMW_SPACECRAFT_PYTHON" "$UNMW_SPACECRAFT_HOOK" --capture "$FIELD" \
          "$REFERENCE_EPOCH__FIRST_IMAGE" "$REFERENCE_EPOCH__SECOND_IMAGE" \
          "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" >> "${UNMW_SPACECRAFT_LOG:-/dev/null}" 2>&1 ;then
       echo "Warning: saving spacecraft inputs failed for $FIELD (see UNMW processing log)" >> transient_factory.log
      fi
      ;;
    esac
   fi

   #
   WCS_IMAGE_ARCHIVING_START_UNIXSEC=$(date +%s)
   ##########################################################
   is_this_test_run_based_on_input_img_path "$INPUT_PATH_FOR_DETERMINING_CAMERA_SETTING"
   if [ $? -ne 0 ]; then
    echo "Copying WCS-calibrated images back to input directory" | tee -a transient_factory_test31.txt
    # Copy the WCS-calibrated NEW images back to the input directory.
    # Iterate the two known new-image paths instead of globbing
    # wcs_${CALIBRATION_STATUS_PREFIX}*.${FITS_FILE_EXT}: when the prefix is
    # empty (e.g. the upload contains only raw frames) the glob also matches
    # the plate-solved reference images (wcs_<field>_<ref_date>_...fits) sitting
    # in the current working directory and copies them into the input dir,
    # bloating it with reference-image copies.
    for NEW_IMAGE_PATH in "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ; do
     if [ -z "$NEW_IMAGE_PATH" ];then
      continue
     fi
     WCS_CALIBRATED_IMAGE_FOR_ARCHIVE="wcs_$(basename "$NEW_IMAGE_PATH")"
     WCS_CALIBRATED_IMAGE_FOR_ARCHIVE="${WCS_CALIBRATED_IMAGE_FOR_ARCHIVE/wcs_wcs_/wcs_}"
     WCS_CALIBRATED_IMAGE_FOR_ARCHIVE="${WCS_CALIBRATED_IMAGE_FOR_ARCHIVE/.fz/}"
     #
     if [ ! -f "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ] ;then
      if [ -n "$DARK_FRAMES_DIR_OR_FILE" ] && [ -n "$FLAT_FIELD_DIR_OR_FILE" ] ;then
       echo "WARNING: no fully-calibrated image to save: $WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" | tee -a transient_factory_test31.txt
      fi
      continue
     fi
     #
     echo "Saving fully-calibrated image $WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" | tee -a transient_factory_test31.txt
     if [ -n "$FPACK_FULLY_CALIBRATED_IMAGE" ] ;then
      if [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "y" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "yes" ] ;then
       # Compress the image
       if [ -f "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE".fz ];then
        rm -f "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE".fz
       fi
       util/fpack "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" 2>&1 | tee -a transient_factory_test31.txt
       if [ $? -ne 0 ];then
        echo "ERROR running  util/fpack $WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" | tee -a transient_factory_test31.txt
       elif [ -f "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE".fz ];then
        WCS_CALIBRATED_IMAGE_FOR_ARCHIVE="$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE".fz
       else
        echo "ERROR: fpack did not create the expected compressed file $WCS_CALIBRATED_IMAGE_FOR_ARCHIVE.fz" | tee -a transient_factory_test31.txt
       fi
      else
       echo "INFO: FPACK_FULLY_CALIBRATED_IMAGE=$FPACK_FULLY_CALIBRATED_IMAGE (not compressing the image)" | tee -a transient_factory_test31.txt
      fi # if [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "y" ] || [ "$FPACK_FULLY_CALIBRATED_IMAGE" = "yes" ] ;then
     else
      echo "INFO: FPACK_FULLY_CALIBRATED_IMAGE is not set" | tee -a transient_factory_test31.txt
     fi # if [ -n "$FPACK_FULLY_CALIBRATED_IMAGE" ] ;then
     #
     if [ -f "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ] && [ -s "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ]; then 
      if [ ! -f "$NEW_IMAGES/$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ]; then
       cp -v "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" "$NEW_IMAGES/" | tee -a transient_factory_test31.txt
      else
       echo "The destination file is already there - not rewriting $NEW_IMAGES/$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" | tee -a transient_factory_test31.txt
      fi # if [ ! -f "$ABSOLUTE_PATH_TO_IMAGES/$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ]; then
     fi # if [ -f "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ] && [ -s "$WCS_CALIBRATED_IMAGE_FOR_ARCHIVE" ]; then
    done
   else
    echo "This is a test - NOT copying WCS-calibrated images back to input directory" | tee -a transient_factory_test31.txt
   fi
   ##########################################################
   record_timing "    WCS_IMAGE_ARCHIVING" "$WCS_IMAGE_ARCHIVING_START_UNIXSEC"
   #
   echo "Preparing the HTML report for the field $FIELD with $SEXTRACTOR_CONFIG_FILE" | tee -a transient_factory_test31.txt
   export REPORT_MAX_THREADS=10
   # FIELD is set above as a for-loop variable; export it so make_report_in_HTML.sh
   # (invoked as a child process) can render it inside the "field processing log" link.
   export FIELD
   HTML_REPORT_START_UNIXSEC=$(date +%s)
   # stderr is intentionally captured in the log file along with stdout
   util/transients/make_report_in_HTML.sh >> transient_factory_test31.txt 2>&1
   record_timing "    HTML_REPORT" "$HTML_REPORT_START_UNIXSEC"
   echo "Prepared the HTML report for the field $FIELD with $SEXTRACTOR_CONFIG_FILE" | tee -a transient_factory_test31.txt
  fi # else if [ $NUMBER_OF_DETECTED_TRANSIENTS -gt 500 ];then
  
  record_timing "  SE_CONFIG_${SEXTRACTOR_CONFIG_FILE}" "$SEXCONFIG_START_UNIXSEC"
  echo "*------ done with $SEXTRACTOR_CONFIG_FILE ------*" | tee -a transient_factory_test31.txt

  echo "#### The local exclusion list is exclusion_list_local.txt ####" | tee -a transient_factory_test31.txt
  cat exclusion_list_local.txt | tee -a transient_factory_test31.txt
  #
  
 done # for SEXTRACTOR_CONFIG_FILE in default.sex.telephoto_lens_onlybrightstars_v1 default.sex.telephoto_lens_v4 ;do

 # -------- Source monitoring: forced photometry of monitored sources --------
 # Gated by MONITORING_POSITIONS_FILE (set by the unmw wrapper when activated
 # monitoring sources fall on this field; see source_monitoring_design.md in
 # the unmw repository). Measures the monitored positions on the SECOND-EPOCH
 # images only, reusing this run's plate solutions and SExtractor catalogs
 # (the per-image zero-point calibration is cheap because wcs_*.wcscat already
 # exists). Results go to an ASCII hand-off file next to the report for the
 # unmw ingest. Any failure here is logged and never fatal to the pipeline.
 # Run-status guard: if the transient search raised any ERROR for this field
 # (any line containing ERROR written to the filtering log since the field
 # started - no distinction between fatal and non-fatal conditions, the same
 # rule that turns the field red in the nightly summary), the monitored
 # positions are NOT measured on its images. The unmw ingest applies the same
 # rule to the finished report, which also covers ERRORs raised after this block.
 # The hand-off file for the unmw ingest has one row per monitored position
 # and image: source_id image_basename JD mag err status camera; a measured
 # row adds the geometry of the measurement: aperture_pix x_pix y_pix - the
 # aperture diameter and the aperture centre in pixels (the unmw source
 # pages show it on the image and per-source aperture limits use it; an
 # older unmw ingest reads the first seven fields only)
 MONITORING_RAW_OUTPUT="transient_report/monitoring_raw_measurements.txt"
 MONITORING_FIELD_ERROR_LINE=""
 if [ -n "$MONITORING_POSITIONS_FILE" ] && [ -s "$MONITORING_POSITIONS_FILE" ];then
  MONITORING_FIELD_ERROR_LINE=$(tail -n +"$((${MONITORING_FIELD_LOG_LINES_AT_START:-0} + 1))" transient_factory_test31.txt 2>/dev/null | grep 'ERROR' | head -n 1)
 fi
 if [ -n "$MONITORING_FIELD_ERROR_LINE" ];then
  echo "Source monitoring: NOT measuring the monitored positions on the field $FIELD - the transient search raised a processing error: $MONITORING_FIELD_ERROR_LINE" | tee -a transient_factory_test31.txt
  # Record the refusal instead of measuring: a run_error row for every
  # monitored position on each second-epoch image, so the unmw ingest lists
  # the images as processed and rejected for every monitored source, and no
  # manual rescan measures them later. A position off the field gets no row
  # rather than a permanent 'edge' one: the plate solution of a rejected run
  # may be the very thing that failed, and a run_error row is replaced when
  # a later reprocessing of the upload succeeds. The plate-solved image may
  # be gone (a failed VaST pass deletes all wcs_* files), so the on-field
  # test falls back to the field's reference image, and the date comes from
  # the original image.
  for MONITORING_IMAGE_PATH in "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ;do
   if [ -z "$MONITORING_IMAGE_PATH" ];then
    continue
   fi
   MONITORING_BASENAME=$(basename "$MONITORING_IMAGE_PATH")
   MONITORING_WCS="wcs_$MONITORING_BASENAME"
   MONITORING_WCS="${MONITORING_WCS/wcs_wcs_/wcs_}"
   MONITORING_WCS="${MONITORING_WCS/.fz/}"
   MONITORING_ONFIELD_IMAGE="$MONITORING_WCS"
   if [ ! -s "$MONITORING_ONFIELD_IMAGE" ];then
    MONITORING_ONFIELD_IMAGE="$REFERENCE_EPOCH__FIRST_IMAGE"
   fi
   MONITORING_JD=$(util/get_image_date "$MONITORING_IMAGE_PATH" 2>&1 | grep '  JD ' | awk '{print $2}' | head -n1)
   if [ -z "$MONITORING_JD" ];then
    MONITORING_JD="na"
   fi
   while read -r MONITORING_RA MONITORING_DEC MONITORING_ID ;do
    if [ -z "$MONITORING_ID" ];then
     continue
    fi
    if [ -z "$(monitoring_position_on_image "$MONITORING_ONFIELD_IMAGE" "$MONITORING_RA" "$MONITORING_DEC" "$MONITORING_ID")" ];then
     continue
    fi
    echo "$MONITORING_ID $MONITORING_WCS $MONITORING_JD 99.0000 99.0000 run_error ${CAMERA_SETTINGS:-unknown}" >> "$MONITORING_RAW_OUTPUT"
   done < "$MONITORING_POSITIONS_FILE"
  done
  echo "Source monitoring: the monitored positions on the field $FIELD are recorded as run_error (rejected by this run, never measured later)" | tee -a transient_factory_test31.txt
 elif [ -n "$MONITORING_POSITIONS_FILE" ] && [ -s "$MONITORING_POSITIONS_FILE" ];then
  echo "Source monitoring: measuring positions from $MONITORING_POSITIONS_FILE" | tee -a transient_factory_test31.txt
  # Minimum distance (pixels) from any frame edge for a monitored position to
  # be measured: util/forced_photometry reports closer positions as 'edge'
  # (never published, never re-measured). Override per camera block or from
  # the environment; the unmw backfill applies the same default.
  : "${MONITORING_EDGE_MARGIN_PIX:=100}"
  echo "Source monitoring: positions closer than $MONITORING_EDGE_MARGIN_PIX pix to a frame edge are recorded as edge" | tee -a transient_factory_test31.txt
  # Map PHOTOMETRIC_CALIBRATION to the single-image calibration method
  # (same mapping as the forced-photometry reference filter above)
  MONITORING_CALIB_METHOD=""
  MONITORING_CALIB_BAND=""
  case "$PHOTOMETRIC_CALIBRATION" in
   "APASS_B")  MONITORING_CALIB_BAND="B" ; MONITORING_CALIB_METHOD="apass" ;;
   "APASS_V")  MONITORING_CALIB_BAND="V" ; MONITORING_CALIB_METHOD="apass" ;;
   "APASS_g")  MONITORING_CALIB_BAND="g" ; MONITORING_CALIB_METHOD="apass" ;;
   "APASS_r")  MONITORING_CALIB_BAND="r" ; MONITORING_CALIB_METHOD="apass" ;;
   "APASS_i")  MONITORING_CALIB_BAND="i" ; MONITORING_CALIB_METHOD="apass" ;;
   "APASS_R")  MONITORING_CALIB_BAND="R" ; MONITORING_CALIB_METHOD="apass" ;;
   "APASS_I")  MONITORING_CALIB_BAND="I" ; MONITORING_CALIB_METHOD="apass" ;;
   "TYCHO2_V") MONITORING_CALIB_BAND="V" ; MONITORING_CALIB_METHOD="tycho2" ;;
  esac
  if [ -z "$MONITORING_CALIB_METHOD" ];then
   echo "Source monitoring: cannot map PHOTOMETRIC_CALIBRATION=$PHOTOMETRIC_CALIBRATION to a calibration method - skipping" | tee -a transient_factory_test31.txt
  else
   for MONITORING_IMAGE_PATH in "$SECOND_EPOCH__FIRST_IMAGE" "$SECOND_EPOCH__SECOND_IMAGE" ;do
    if [ -z "$MONITORING_IMAGE_PATH" ];then
     continue
    fi
    MONITORING_BASENAME=$(basename "$MONITORING_IMAGE_PATH")
    MONITORING_WCS="wcs_$MONITORING_BASENAME"
    MONITORING_WCS="${MONITORING_WCS/wcs_wcs_/wcs_}"
    MONITORING_WCS="${MONITORING_WCS/.fz/}"
    if [ ! -s "$MONITORING_WCS" ];then
     echo "Source monitoring: plate-solved image $MONITORING_WCS not found - skipping this image" | tee -a transient_factory_test31.txt
     continue
    fi
    # Per-image zero-point calibration reusing the existing .wcscat catalog
    rm -f calib.txt calib.txt_param calib.txt_param_monitoring
    if [ "$MONITORING_CALIB_METHOD" = "tycho2" ];then
     util/calibrate_single_image_with_tycho2.sh "$MONITORING_WCS" >> transient_factory_test31.txt 2>&1
    else
     util/calibrate_single_image.sh "$MONITORING_WCS" "$MONITORING_CALIB_BAND" >> transient_factory_test31.txt 2>&1 && lib/fit_zeropoint > /dev/null 2>&1
    fi
    if [ ! -s calib.txt_param ];then
     echo "Source monitoring: per-image calibration failed for $MONITORING_WCS - skipping this image" | tee -a transient_factory_test31.txt
     continue
    fi
    mv calib.txt_param calib.txt_param_monitoring
    # Airmass-aware zero-point: always on for monitoring measurements
    MONITORING_SITE_ARGS=()
    if [ -n "$AIRMASS_ZP_SITELAT" ] && [ -n "$AIRMASS_ZP_SITELONG" ];then
     MONITORING_SITE_ARGS=(--sitelat "$AIRMASS_ZP_SITELAT" --sitelong "$AIRMASS_ZP_SITELONG")
    fi
    MONITORING_AIRMASS_LINE=$(util/pixel_flux_airmass_correction --fit-airmass-zeropoint "${MONITORING_SITE_ARGS[@]}" --calib-param calib.txt_param_monitoring calib.txt "${MONITORING_WCS}.wcscat" "$MONITORING_WCS" 2>> transient_factory_test31.txt)
    if [ $? -ne 0 ] || [ -z "$MONITORING_AIRMASS_LINE" ];then
     MONITORING_AIRMASS_LINE="REJECT_FIT_FAILED 0 0 0 0 0 0 0 0 0"
    fi
    echo "Source monitoring: airmass zero-point for $MONITORING_WCS: $MONITORING_AIRMASS_LINE" | tee -a transient_factory_test31.txt
    # Measurement aperture: reuse the aperture VaST selected for this image
    # (key-based extraction of the ap= value from vast_image_details.log)
    MONITORING_AP=$(grep "$MONITORING_IMAGE_PATH" vast_image_details.log | head -n1 | sed 's/.*ap=[ ]*//' | awk '{print $1}')
    if [ -z "$(echo "$MONITORING_AP" | grep -E '^[0-9]+(\.[0-9]+)?$')" ];then
     MONITORING_AP=$(lib/sextract_single_image_noninteractive "$MONITORING_WCS" 2>/dev/null)
    fi
    if [ -z "$MONITORING_AP" ];then
     echo "Source monitoring: cannot determine the measurement aperture for $MONITORING_WCS - skipping this image" | tee -a transient_factory_test31.txt
     continue
    fi
    # Observation time (mid-exposure JD, UTC)
    MONITORING_JD=$(util/get_image_date "$MONITORING_WCS" 2>&1 | grep '  JD ' | awk '{print $2}' | head -n1)
    if [ -z "$MONITORING_JD" ];then
     MONITORING_JD="na"
    fi
    # Convert the monitored positions to pixel coordinates on this image;
    # off-frame positions are recorded as 'edge' so they are never retried
    MONITORING_PIXLIST="monitoring_pixlist$$.tmp"
    : > "$MONITORING_PIXLIST"
    while read -r MONITORING_RA MONITORING_DEC MONITORING_ID ;do
     if [ -z "$MONITORING_ID" ];then
      continue
     fi
     # (monitoring_position_on_image verifies the sky-to-pixel conversion
     # with a round trip, see the comment above the function)
     MONITORING_PXY=$(monitoring_position_on_image "$MONITORING_WCS" "$MONITORING_RA" "$MONITORING_DEC" "$MONITORING_ID")
     if [ -z "$MONITORING_PXY" ];then
      echo "$MONITORING_ID $MONITORING_WCS $MONITORING_JD 99.0000 99.0000 edge ${CAMERA_SETTINGS:-unknown}" >> "$MONITORING_RAW_OUTPUT"
      continue
     fi
     echo "$MONITORING_PXY $MONITORING_ID" >> "$MONITORING_PIXLIST"
    done < "$MONITORING_POSITIONS_FILE"
    if [ ! -s "$MONITORING_PIXLIST" ];then
     rm -f "$MONITORING_PIXLIST"
     continue
    fi
    # Measure all monitored positions on this image in one list-mode call.
    # The frame-level checks of util/forced_photometry are on: a would-be
    # detection or upper limit comes back as bad_wcs (TAN-only plate solution
    # of a wide field) or no_nearby_stars (no stars detected around the
    # position in ${MONITORING_WCS}.wcscat - a thick cloud over it), which the
    # unmw ingest records but never publishes.
    MONITORING_MEAS_TMP="monitoring_meas$$.tmp"
    # (empty FORCED_PHOTOMETRY_WCS_IMAGE and FORCED_PHOTOMETRY_STAR_CATALOG
    # mean unset to the tool: values inherited from the environment must not
    # point the checks at another image or catalog)
    FORCED_PHOTOMETRY_FRAME_CHECKS="yes" FORCED_PHOTOMETRY_WCS_IMAGE="" FORCED_PHOTOMETRY_STAR_CATALOG="" FORCED_PHOTOMETRY_EDGE_MARGIN_PIX="$MONITORING_EDGE_MARGIN_PIX" util/forced_photometry "$MONITORING_WCS" --list "$MONITORING_PIXLIST" "$MONITORING_AP" --calib calib.txt_param_monitoring > "$MONITORING_MEAS_TMP" 2>> transient_factory_test31.txt
    # Apply the airmass zero-point term (clamped to the fitted airmass span)
    if [ "$(echo "$MONITORING_AIRMASS_LINE" | awk '{print $1}')" = "OK" ] && [ -s "$MONITORING_MEAS_TMP" ];then
     MONITORING_AMASS_TMP="monitoring_amass$$.tmp"
     util/pixel_flux_airmass_correction -k 1 --predict-list "$MONITORING_PIXLIST" "${MONITORING_SITE_ARGS[@]}" "$MONITORING_WCS" 2>/dev/null | awk 'f {print $4} /^# X_pix/ {f=1}' > "$MONITORING_AMASS_TMP"
     if [ -s "$MONITORING_AMASS_TMP" ] && [ "$(wc -l < "$MONITORING_AMASS_TMP")" -eq "$(wc -l < "$MONITORING_MEAS_TMP")" ];then
      MONITORING_MEAS_ADJ="monitoring_measadj$$.tmp"
      paste -d' ' "$MONITORING_MEAS_TMP" "$MONITORING_AMASS_TMP" | \
       awk -v d0="$(echo "$MONITORING_AIRMASS_LINE" | awk '{print $2}')" -v b="$(echo "$MONITORING_AIRMASS_LINE" | awk '{print $3}')" -v xmin="$(echo "$MONITORING_AIRMASS_LINE" | awk '{print $9}')" -v xmax="$(echo "$MONITORING_AIRMASS_LINE" | awk '{print $10}')" \
           '{x=$NF+0; if (x<xmin) x=xmin; if (x>xmax) x=xmax; if ($4+0 < 90.0) {$4=sprintf("%.4f", $4+d0+b*x)}; NF=NF-1; print}' > "$MONITORING_MEAS_ADJ"
      mv "$MONITORING_MEAS_ADJ" "$MONITORING_MEAS_TMP"
      echo "Source monitoring: airmass zero-point term applied to the measurements on $MONITORING_WCS" | tee -a transient_factory_test31.txt
     else
      echo "Source monitoring: airmass prediction count mismatch - term NOT applied on $MONITORING_WCS" | tee -a transient_factory_test31.txt
     fi
     rm -f "$MONITORING_AMASS_TMP"
    fi
    # Emit the hand-off rows:
    # source_id image_basename JD mag err status camera aperture_pix x_pix y_pix
    if [ -s "$MONITORING_MEAS_TMP" ];then
     # list-mode output rows are: label X Y mag err status
     # (an aperture value that is not a plain number is written as na)
     awk -v img="$MONITORING_WCS" -v jd="$MONITORING_JD" -v cam="${CAMERA_SETTINGS:-unknown}" -v ap="$MONITORING_AP" \
         'BEGIN {if (ap !~ /^[0-9]+([.][0-9]+)?$/) ap = "na"} NF >= 6 {printf "%s %s %s %s %s %s %s %s %s %s\n", $1, img, jd, $4, $5, $6, cam, ap, $2, $3}' "$MONITORING_MEAS_TMP" >> "$MONITORING_RAW_OUTPUT"
     echo "Source monitoring: $(grep -c '' "$MONITORING_PIXLIST") position(s) measured on $MONITORING_WCS (aperture $MONITORING_AP pix)" | tee -a transient_factory_test31.txt
    else
     echo "Source monitoring: WARNING - util/forced_photometry produced no output for $MONITORING_WCS" | tee -a transient_factory_test31.txt
    fi
    rm -f "$MONITORING_PIXLIST" "$MONITORING_MEAS_TMP" calib.txt_param_monitoring
   done
  fi
 fi
 # -------- End source monitoring --------

 # We need a local exclusion list not to find the same things in multiple SExtractor runs
 if [ -f exclusion_list_local.txt ];then
  rm -f exclusion_list_local.txt
 fi
 
 record_timing "FIELD_$FIELD" "$FIELD_START_UNIXSEC"
 echo "########### Completed $FIELD ###########" | tee -a transient_factory_test31.txt

done # for i in "$NEW_IMAGES"/ ...

done # for NEW_IMAGES in $@ ;do




## Automatically update the exclusion list if we are on a production server
HOST=$(hostname)
echo "The analysis was running at $HOST" | tee -a transient_factory_test31.txt
# remove restrictions on host for exclusion list update
#if [ "$HOST" = "scan" ] || [ "$HOST" = "vast" ] || [ "$HOST" = "eridan" ];then
 echo "We are allowed to update the exclusion list at $HOST host" | tee -a transient_factory_test31.txt
 IS_THIS_TEST_RUN="NO"
 # Determine if this is a test run based on the input image paths only.
 # Do not include $PWD in the check: the VaST installation directory
 # (e.g. /home/kirx/vast_test/vast) may contain 'test' in its path,
 # which would cause production runs from that directory to be
 # misidentified as test runs.
 #echo "$PWD" "$@" | grep -q -e 'vast_test' -e 'saturn_test' -e 'test' -e 'Test' -e 'TEST'
 is_this_test_run_based_on_input_img_path "$string_command_line_argumants"
 if [ $? -eq 0 ] ;then
  IS_THIS_TEST_RUN="YES"
  echo "The names $string_command_line_argumants suggest this is a test run" | tee -a transient_factory_test31.txt
 fi
 echo "$1" | grep -q -e 'NMW_Vul2_magnitude_calibration_exit_code_test' -e 'NMW_Sgr9_crash_test'
 if [ $? -eq 0 ] ;then
  IS_THIS_TEST_RUN="NO"
  echo "Allowing the exclusion list update for $1" | tee -a transient_factory_test31.txt
 fi
 ALLOW_EXCLUSION_LIST_UPDATE="YES"
 # We want 'Found $NUMBER_OF_UNIDENTIFIED_CANDIDATES unidentified candidates' in the log output even for test runs and stuff
 echo "Found $EXCLUSION_LIST" | tee -a transient_factory_test31.txt
 grep -A1 'Mean magnitude and position on the discovery images:' transient_report/index.html | grep -v 'Mean magnitude and position on the discovery images:' | awk '{print $6" "$7}' | sed '/^\s*$/d' > exclusion_list_index_html.txt
 # Filter-out asteroids
 echo "#### The exclusion list before filtering-out asteroids, bad pixels and adding Gaia sources ####" | tee -a transient_factory_test31.txt
 cat exclusion_list_index_html.txt | tee -a transient_factory_test31.txt
 echo "###################################################################################" | tee -a transient_factory_test31.txt
 while read -r RADECSTR ;do
  # The following line should match that in util/transients/report_transient.sh
  grep -A8 "$RADECSTR" transient_report/index.html | grep 'neverexclude_list.txt' | grep -q 'This object is listed in'
  if [ $? -eq 0 ];then
   #echo "$RADECSTR  -- listed in neverexclude_list.txt (will NOT add it to exclusion list)" | tee -a transient_factory_test31.txt
   # stdout goes to exclusion_list_index_html.txt_noasteroids in this loop, so this line ended up in exclusion list - very silly
   echo "$RADECSTR  -- listed in neverexclude_list.txt (will NOT add it to exclusion list)" >> transient_factory_test31.txt
   continue
  fi
  # Mac OS X grep does not handle well the combination --max-count=1 -A8
  #grep --max-count=1 -A8 "$RADECSTR" transient_report/index.html | grep 'astcheck' | grep -q 'not found'
  # -A10 (not -A8) as the VSX/ASASSN-V block may include an extra 'ATTENTION: ... mag brighter than the ...' line
  grep -A10 "$RADECSTR" transient_report/index.html | grep 'astcheck' | grep -q 'not found'
  if [ $? -eq 0 ];then
   echo "$RADECSTR"
   echo "$RADECSTR  -- not an asteroid (will add it to exclusion list)" >> transient_factory_test31.txt
  else
   echo "$RADECSTR  -- asteroid (will NOT add it to exclusion list)" >> transient_factory_test31.txt
  fi
 done < exclusion_list_index_html.txt | sort | uniq > exclusion_list_index_html.txt_noasteroids
 # adding sort | uniq above just in case
 mv -v exclusion_list_index_html.txt_noasteroids exclusion_list_index_html.txt >> transient_factory_test31.txt 2>&1
 #
 while read -r RADECSTR ;do
  grep -A8 "$RADECSTR" transient_report/index.html | grep 'galactic' | grep -q -e '<font color="red">0.0</font></b> pix' -e '<font color="red">0.1</font></b> pix' -e '<font color="red">0.2</font></b> pix'
  #if [ $? -ne 0 ] || ( [[ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ]] &&
  # [[ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" == "no" ]] ); then
  if [ $? -ne 0 ] || { [[ -n "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" ]] &&
                       [[ "$REQUIRE_PIX_SHIFT_BETWEEN_IMAGES_FOR_TRANSIENT_CANDIDATES" == "no" ]]; }; then
   # assume there are no hot pixels in TICA TESS images
   echo "$RADECSTR"
   echo "$RADECSTR  -- does not seem to be a hot pixel (will add it to exclusion list)" >> transient_factory_test31.txt
  else
   echo "$RADECSTR  -- seems to be a hot pixel (will NOT add it to exclusion list)" >> transient_factory_test31.txt
  fi
 done < exclusion_list_index_html.txt > exclusion_list_index_html.txt_nohotpixels
 mv -v exclusion_list_index_html.txt_nohotpixels exclusion_list_index_html.txt >> transient_factory_test31.txt 2>&1
 # Count known variable stars. We want them in the exclusion list,
 # but we also want to see how many completely "new" candidates we have - for logging and quality control.
 echo "# Count candidates with no identification (that also don't look like hot pix)" | tee -a transient_factory_test31.txt
 NUMBER_OF_UNIDENTIFIED_CANDIDATES=0
 while read -r RADECSTR ;do
  grep -A8 "$RADECSTR" transient_report/index.html | grep 'VSX' | grep -q 'not found' && grep -A8 "$RADECSTR" transient_report/index.html | grep 'ASASSN-V' | grep -q 'not found' 
  if [ $? -eq 0 ];then
   grep -A8 "$RADECSTR" transient_report/index.html | grep -q 'This object is listed in'
   if [ $? -ne 0 ];then
    ((NUMBER_OF_UNIDENTIFIED_CANDIDATES = NUMBER_OF_UNIDENTIFIED_CANDIDATES + 1))
    echo "$RADECSTR  -- not a known variable star" >> transient_factory_test31.txt
   else
    echo "$RADECSTR  -- a known object" >> transient_factory_test31.txt
   fi
  else
   echo "$RADECSTR  -- a known variable star" >> transient_factory_test31.txt
  fi
 done < exclusion_list_index_html.txt
 #
 echo "Found $NUMBER_OF_UNIDENTIFIED_CANDIDATES unidentified candidates (excluding asteroids, hot pixels and known variable stars)." | tee -a transient_factory_test31.txt
 #
 echo "###################################################################################" | tee -a transient_factory_test31.txt
 ALLOW_EXCLUSION_LIST_UPDATE="YES"
 N_CANDIDATES_EXCLUDING_ASTEROIDS_AND_HOT_PIXELS=$(wc -l < exclusion_list_index_html.txt)
 echo "$N_CANDIDATES_EXCLUDING_ASTEROIDS_AND_HOT_PIXELS candidates found (excluding asteroids and hot pixels)" | tee -a transient_factory_test31.txt
 #
 if [ "$IS_THIS_TEST_RUN" != "YES" ];then
  # the NMW_Vul2_magnitude_calibration_exit_code_test tests for exclusion listupdate
  # and ../NMW_Sgr9_crash_test/second_epoch_images is for that purpose too
  echo "This does not look like a test run" | tee -a transient_factory_test31.txt
  if [ -f "$EXCLUSION_LIST" ];then
   #
   # Do this check only if we are processing a single field
   if [ -z "$2" ];then
    ### ===> ASSUMED MAX NUMBER OF CANDIDATES <===
    ### ===> FIELD NAME HARDCODED HERE <===
    # drop the limit on the number of candidates for the all-important Galactic Center field
    # Use a higher limit if most candidates are already identified (few new ones)
    if [ "$NUMBER_OF_UNIDENTIFIED_CANDIDATES" -le "$MAX_UNIDENTIFIED_CANDIDATES_FOR_RELAXED_LIMIT" ];then
     EFFECTIVE_MAX_CANDIDATES=$MAX_NUMBER_OF_CANDIDATES_PER_FIELD_IF_MOST_ARE_KNOWN
    else
     EFFECTIVE_MAX_CANDIDATES=$MAX_NUMBER_OF_CANDIDATES_PER_FIELD
    fi
    # Skip the candidate limit for the high-priority crowded Galactic Center
    # region fields listed in HIGH_PRIORITY_FIELDS near the top of this script
    IS_GALACTIC_CENTER_CANDIDATE_LIMIT_EXEMPT_FIELD="no"
    if is_high_priority_field "$FIELD" ;then
     IS_GALACTIC_CENTER_CANDIDATE_LIMIT_EXEMPT_FIELD="yes"
    fi
    if [ $N_CANDIDATES_EXCLUDING_ASTEROIDS_AND_HOT_PIXELS -gt $EFFECTIVE_MAX_CANDIDATES ] && [ "$IS_GALACTIC_CENTER_CANDIDATE_LIMIT_EXEMPT_FIELD" != "yes" ] ;then
     echo "ERROR: too many candidates -- $N_CANDIDATES_EXCLUDING_ASTEROIDS_AND_HOT_PIXELS (excluding asteroids and hot pixels, $NUMBER_OF_UNIDENTIFIED_CANDIDATES new), not updating the exclusion list!" | tee -a transient_factory_test31.txt
     ALLOW_EXCLUSION_LIST_UPDATE="NO"
    fi
   fi
   echo "###################################################################################" | tee -a transient_factory_test31.txt
   if [ "$ALLOW_EXCLUSION_LIST_UPDATE" = "YES" ];then
    #
    if [ -f exclusion_list_gaiadr2.txt ];then
     if [ -s exclusion_list_gaiadr2.txt ];then
      echo "Adding identified Gaia sources from exclusion_list_gaiadr2.txt" | tee -a transient_factory_test31.txt
      cat exclusion_list_gaiadr2.txt >> exclusion_list_index_html.txt
     else
      echo "exclusion_list_gaiadr2.txt is empty - nothing to add to the exclusion list" | tee -a transient_factory_test31.txt
     fi
     rm -f exclusion_list_gaiadr2.txt
    else
     echo "exclusion_list_gaiadr2.txt NOT FOUND" | tee -a transient_factory_test31.txt
    fi
    #
    if [ -f exclusion_list_apass.txt ];then
     if [ -s exclusion_list_apass.txt ];then
      echo "Adding identified Gaia sources from exclusion_list_apass.txt" | tee -a transient_factory_test31.txt
      cat exclusion_list_apass.txt >> exclusion_list_index_html.txt
     else
      echo "exclusion_list_apass.txt is empty - nothing to add to the exclusion list" | tee -a transient_factory_test31.txt
     fi
     rm -f exclusion_list_apass.txt
    else
     echo "exclusion_list_apass.txt NOT FOUND" | tee -a transient_factory_test31.txt
    fi
    #
    # Write to ../exclusion_list.txt in a single operation in a miserable attempt to minimize chances of a race condition
    if [ -f exclusion_list_index_html.txt ];then
     if [ -s exclusion_list_index_html.txt ];then
      echo "IS_THIS_TEST_RUN= $IS_THIS_TEST_RUN   ALLOW_EXCLUSION_LIST_UPDATE= $ALLOW_EXCLUSION_LIST_UPDATE
#### Adding the following to the exclusion list ####"  | tee -a transient_factory_test31.txt
      cat exclusion_list_index_html.txt | tee -a transient_factory_test31.txt
      echo "####################################################" | tee -a transient_factory_test31.txt
      cat exclusion_list_index_html.txt >> "$EXCLUSION_LIST"
     else
      echo "IS_THIS_TEST_RUN=$IS_THIS_TEST_RUN  ALLOW_EXCLUSION_LIST_UPDATE= $ALLOW_EXCLUSION_LIST_UPDATE
#### Nothing to add to the exclusion list ####" | tee -a transient_factory_test31.txt
     fi # if [ -s exclusion_list_index_html.txt ];then
     rm -f exclusion_list_index_html.txt
    else
     echo "IS_THIS_TEST_RUN=$IS_THIS_TEST_RUN  ALLOW_EXCLUSION_LIST_UPDATE= $ALLOW_EXCLUSION_LIST_UPDATE
exclusion_list_index_html.txt NOT FOUND" | tee -a transient_factory_test31.txt
    fi # if [ -f exclusion_list_index_html.txt ];then
   else
    echo "Not allowed to update the exclusion list IS_THIS_TEST_RUN=$IS_THIS_TEST_RUN  ALLOW_EXCLUSION_LIST_UPDATE= $ALLOW_EXCLUSION_LIST_UPDATE" | tee -a transient_factory_test31.txt
   fi # if [ "$ALLOW_EXCLUSION_LIST_UPDATE" = "YES" ];then
  else
   echo "No $EXCLUSION_LIST so we are not updating exclusion list IS_THIS_TEST_RUN=$IS_THIS_TEST_RUN  ALLOW_EXCLUSION_LIST_UPDATE= $ALLOW_EXCLUSION_LIST_UPDATE" | tee -a transient_factory_test31.txt
  fi # if [ -f $EXCLUSION_LIST ];then
 else
  echo "This looks like a test run so we are not updating exclusion list  IS_THIS_TEST_RUN=$IS_THIS_TEST_RUN  ALLOW_EXCLUSION_LIST_UPDATE= $ALLOW_EXCLUSION_LIST_UPDATE" | tee -a transient_factory_test31.txt
  #echo "$PWD" | grep -q -e 'vast_test' -e 'saturn_test' -e 'test' -e 'Test' -e 'TEST' | tee -a transient_factory_test31.txt
 fi # if [ "$IS_THIS_TEST_RUN" != "YES" ];then
#fi # host
## exclusion list update

###############################################################################################################
# Moved here as we run HORIZONS script in parallel to the main script
if [ -n "$MPC_CODE" ];then
 echo "The observatory MPC code is $MPC_CODE" | tee -a transient_factory_test31.txt
fi
echo "############################################################" | tee -a transient_factory_test31.txt
if [ -s planets_header.txt ];then
 cat planets_header.txt | tee -a transient_factory_test31.txt
fi
cat planets.txt | tee -a transient_factory_test31.txt
ls -lh planets.txt 2>&1 | tee -a transient_factory_test31.txt
echo "############################################################
Positions of selected moons from JPL HORIZONS for JD(UT)$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS:" | tee -a transient_factory_test31.txt
cat moons.txt | tee -a transient_factory_test31.txt
ls -lh moons.txt 2>&1 | tee -a transient_factory_test31.txt
# List the actual providers if the optional spacecraft service was asked for the last field
SPACECRAFT_PROVIDERS="JPL HORIZONS and Project Pluto (Spektr-RG) for JD(UT)$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS"
if [ -s spacecraft_service.json ];then
 SPACECRAFT_PROVIDERS=$(python3 -I util/spacecraft_service.py providers spacecraft_service.json spacecraft.txt "$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS")
elif [ -n "$VAST_SPACECRAFT_URL" ];then
 SPACECRAFT_PROVIDERS="the configured providers (spacecraft service details unavailable)"
fi
echo "############################################################
Positions of selected spacecraft from $SPACECRAFT_PROVIDERS:" | tee -a transient_factory_test31.txt
cat spacecraft.txt | tee -a transient_factory_test31.txt
ls -lh spacecraft.txt 2>&1 | tee -a transient_factory_test31.txt
#echo "############################################################
#Positions of bright comets (listed at https://astro.vanbuitenen.nl/comets and http://aerith.net/comet/weekly/current.html ) from JPL HORIZONS for JD(UT)$JD_FIRSTIMAGE_FOR_PLANET_POSITIONS:" | tee -a transient_factory_test31.txt
echo "############################################################" | tee -a transient_factory_test31.txt
if [ -s comets_header.txt ];then
 cat comets_header.txt | tee -a transient_factory_test31.txt
fi
cat comets.txt | tee -a transient_factory_test31.txt
ls -lh comets.txt 2>&1 | tee -a transient_factory_test31.txt
echo "############################################################
List of recent ASAS-SN transients from https://www.astronomy.ohio-state.edu/asassn/transients.html :" | tee -a transient_factory_test31.txt
cat asassn_transients_list.txt | tee -a transient_factory_test31.txt
ls -lh asassn_transients_list.txt 2>&1 | tee -a transient_factory_test31.txt
echo "############################################################
Truncated list of TOCP transients from http://www.cbat.eps.harvard.edu/unconf/tocp.html :" | tee -a transient_factory_test31.txt
cat tocp_transients_list.txt | tail -n20 | tee -a transient_factory_test31.txt
ls -lh tocp_transients_list.txt 2>&1 | tee -a transient_factory_test31.txt
if [ -s tns_transients_list.txt ];then
 echo "############################################################
Truncated list of recent TNS transients from https://www.wis-tns.org/ :" | tee -a transient_factory_test31.txt
 cat tns_transients_list.txt | tail -n20 | tee -a transient_factory_test31.txt
 ls -lh tns_transients_list.txt 2>&1 | tee -a transient_factory_test31.txt
fi
#

# Record total script runtime
SCRIPT_END_UNIXSEC=$(date +%s)
TOTAL_ELAPSED_SEC=$((SCRIPT_END_UNIXSEC - SCRIPT_START_UNIXSEC))
TOTAL_ELAPSED_MIN=$(echo "$TOTAL_ELAPSED_SEC" | awk '{printf "%.2f", $1/60.0}')
echo "=======================================" >> "$PROFILING_LOG"
echo "TOTAL_RUNTIME: ${TOTAL_ELAPSED_SEC}s (${TOTAL_ELAPSED_MIN} min)" >> "$PROFILING_LOG"
echo "Finished: $(date)" >> "$PROFILING_LOG"

# Print profiling results to the terminal but not to transient_factory_test31.txt
# to avoid bloating the filtering log
echo ""
echo "=== PROFILING RESULTS ==="
cat "$PROFILING_LOG"
###############################################################################################################

## Finalize the HTML report
echo "<H2>Processing complete!</H2>" >> transient_report/index.html

TOTAL_NUMBER_OF_CANDIDATES=$(grep 'script' transient_report/index.html | grep -c 'printCandidateNameWithAbsLink')
echo "Total number of candidates identified: $TOTAL_NUMBER_OF_CANDIDATES" >> transient_report/index.html

# List the reference and second-epoch FITS images of each processed field so
# they can be downloaded (when URL_OF_DATA_PROCESSING_ROOT is set by the
# calling script) and the processing reproduced locally. This section is
# intentionally placed after the 'Processing complete!' line: unmw's
# combine_reports.sh copies the report content between 'Processing fields'
# and 'Processing complete!' into the combined candidates page, and these
# links should appear only on the per-run page. The links are constructed
# the same way as the per-candidate full-frame image links in
# util/transients/make_report_in_HTML.sh: the images are expected to be
# served from URL_OF_DATA_PROCESSING_ROOT/<last path element of the dir>/.
if [ -s transient_report/fits_images_for_download.txt ];then
 {
  echo "<div id=\"downloadable_fits_images\"><H3>FITS images used in this processing run:</H3>"
  while read -r DOWNLOAD_LINK_FIELD DOWNLOAD_LINK_IMG_TYPE DOWNLOAD_LINK_IMG_PATH ;do
   if [ -z "$DOWNLOAD_LINK_IMG_PATH" ];then
    continue
   fi
   BASENAME_DOWNLOAD_LINK_IMG=$(basename "$DOWNLOAD_LINK_IMG_PATH")
   if [ -n "$URL_OF_DATA_PROCESSING_ROOT" ];then
    DIRNAME_DOWNLOAD_LINK_IMG=$(dirname "$DOWNLOAD_LINK_IMG_PATH")
    DIRNAME_DOWNLOAD_LINK_IMG=$(basename "$DIRNAME_DOWNLOAD_LINK_IMG")
    echo "Field $DOWNLOAD_LINK_FIELD $DOWNLOAD_LINK_IMG_TYPE image: <a href='$URL_OF_DATA_PROCESSING_ROOT/$DIRNAME_DOWNLOAD_LINK_IMG/$BASENAME_DOWNLOAD_LINK_IMG'>$BASENAME_DOWNLOAD_LINK_IMG</a><br>"
   else
    echo "Field $DOWNLOAD_LINK_FIELD $DOWNLOAD_LINK_IMG_TYPE image: $BASENAME_DOWNLOAD_LINK_IMG<br>"
   fi
  done < transient_report/fits_images_for_download.txt
  echo "</div>"
 } >> transient_report/index.html
fi

echo "<a href=\"javascript:toggleElement('processing_log')\"><H3>Processing log:</H3></a>
<div id=\"processing_log\" style=\"display:none\">
<pre class='folding-pre'>" >> transient_report/index.html
FILENAME="transient_factory.log"
THRESHOLD=$((10 * 1024 * 1024))  # 10 MB in bytes
FILESIZE=$(get_file_size "$FILENAME")
if [ "$FILESIZE" -gt "$THRESHOLD" ]; then
 echo "ERROR: '$FILENAME' is larger than 10MB!" | tee -a transient_factory_test31.txt
else
 cat transient_factory.log >> transient_report/index.html
fi
echo "</pre>
</div>" >> transient_report/index.html

echo "<a href=\"javascript:toggleElement('filtering_log')\"><H3>Filtering log:</H3></a>
<div id=\"filtering_log\">
<pre class='folding-pre'>" >> transient_report/index.html
FILENAME="transient_factory_test31.txt"
THRESHOLD=$((10 * 1024 * 1024))  # 10 MB in bytes
FILESIZE=$(get_file_size "$FILENAME")

if [ "$FILESIZE" -gt "$THRESHOLD" ]; then
 echo "ERROR: '$FILENAME' is larger than 10MB!" | tee -a transient_factory_test31.txt
else
 cat transient_factory_test31.txt >> transient_report/index.html
fi
echo "</pre>
</div>" >> transient_report/index.html

echo "<a href=\"javascript:toggleElement('profiling_log')\"><H3>Profiling:</H3></a>
<div id=\"profiling_log\" style=\"display:none\">
<pre class='folding-pre'>" >> transient_report/index.html
cat "$PROFILING_LOG" >> transient_report/index.html
echo "</pre>
</div>" >> transient_report/index.html

echo "</BODY></HTML>" >> transient_report/index.html

for FILE_TO_REMOVE in planets.txt planets_header.txt comets.txt comets_header.txt moons.txt spacecraft.txt spacecraft_service.json spacecraft_horizons.txt asassn_transients_list.txt tocp_transients_list.txt tns_transients_list.txt ;do
 if [ -f "$FILE_TO_REMOVE" ];then
  rm -f "$FILE_TO_REMOVE"
 fi
done

# The uncleaned directory is needed for the test script!!!
#util/clean_data.sh

