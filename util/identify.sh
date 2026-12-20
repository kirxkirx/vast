#!/usr/bin/env bash
#
# This script will conduct astrometric calibration of an image. It may also identify a star using this calibrated image.
#
# ERROR_STATUS indicates error conditions
# 0 - OK
# 1 - field not solved, no need to retry
# 2 - possible server communication error, retry (with another plate solve server?)
ERROR_STATUS=0

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

# SIP polynomial order used by solve-field's tweak step. Default 3.
# Callers (e.g., transient_factory_test31.sh's WCS-quality retry block)
# may override this via the environment to fall back to a lower order
# when a higher-order fit produces poor residuals.
VAST_TWEAK_ORDER="${VAST_TWEAK_ORDER:-3}"
export VAST_TWEAK_ORDER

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
    echo "$1" | awk -F/ -v dir="$2" '{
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
 VAST_PATH=$(vastrealpath $0)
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

#
function rename_unpacked_image {
 # check if any images were converted
 if [ ! -s vast_unpacked_images.log ];then
  return 0
 fi
 IMG_WE_ARE_RENAMING="$1"
 if [ -z "$IMG_WE_ARE_RENAMING" ];then
  return 0
 fi
 IMG_WE_ARE_RENAMING=$(basename "$IMG_WE_ARE_RENAMING")
 # CONVERTED_IMAGE_PATH is not supposed to be multi-line, but let's add head -n1 in the end just in case
 CONVERTED_IMAGE_PATH=$(grep "$IMG_WE_ARE_RENAMING" vast_unpacked_images.log | awk '{print $2}' | head -n1)
 CONVERTED_IMAGE_NAME=wcs_$(basename "$CONVERTED_IMAGE_PATH")

 for FILE_TO_RENAME in "$CONVERTED_IMAGE_NAME"* ;do
  if [ -f "$FILE_TO_RENAME" ];then
   NEW_FILENAME=wcs_"${FILE_TO_RENAME/$CONVERTED_IMAGE_NAME/${IMG_WE_ARE_RENAMING/.fz/}}"
   NEW_FILENAME="${NEW_FILENAME/wcs_wcs_/wcs_}"
   mv -v "$FILE_TO_RENAME" "$NEW_FILENAME"
  fi
 done

}

# 0 - no, unknown telescope - have to plate-solve the image in the normal way
# 1 - yes, we trust WCS solution in images from this telescope
#
# On a positive answer the function also sets TRUSTED_WCS_ORIGIN to a short
# tag naming the rule that matched. That tag is informational - it is
# recorded in the marker file this script writes for
# util/solve_plate_with_UCAC5 so the log says WHY the solution was trusted.
# The policy itself does not depend on it: a trusted WCS is a trusted WCS,
# and util/solve_plate_with_UCAC5 leaves every one of them alone unless a
# refit is explicitly requested with VAST_FORCE_SIP_REFIT=1.
function check_if_we_know_the_telescope_and_can_blindly_trust_wcs_from_the_image {
 TRUSTED_WCS_ORIGIN=""
 if [ -z "$1" ];then
  return 0
 fi
 FITS_IMAGE_TO_CHECK="$1"
 if [ -z "$VAST_PATH" ];then
  VAST_PATH=$(get_vast_path_ends_with_slash_from_this_script_name "$0")
 fi
 # Check that VAST_PATH ends with '/'
 LAST_CHAR_OF_VAST_PATH="${VAST_PATH: -1}"
 if [ "$LAST_CHAR_OF_VAST_PATH" != "/" ];then
  VAST_PATH="$VAST_PATH/"
 fi
 #
 FITS_IMAGE_TO_CHECK_HEADER=$("$VAST_PATH"util/listhead "$FITS_IMAGE_TO_CHECK")
 # Check if it has WCS keywords
 for TYPICAL_WCS_KEYWORD in CTYPE1 CTYPE2 CRVAL1 CRVAL2 CRPIX1 CRPIX2 CD1_1 CD1_2 CD2_1 CD2_2 ;do
  echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q "$TYPICAL_WCS_KEYWORD"
  if [ $? -ne 0 ];then
   return 0
  fi
 done
 
 ### Some keywords identifying specific telescopes are to be added here in the future
 ### But for now...
 
 ### !!! Blindly trust WCS if it was created by Astrometry.net code !!! ###
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q -e 'HISTORY Created by the Astrometry.net suite.' -e 'HISTORY WCS created by AIJ link to Astronomy.net website'
 if [ $? -eq 0 ];then
  # TEST for the possibility that this is one of the messed-up NMW archive images
  echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q -e 'A_0_0' -e 'A_2_0' && echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q 'PV1_1'
  if [ $? -eq 0 ];then
   echo "$0  -- WARNING, the input image has both A_0_0 and PV1_1 distortions kewords! Will try to re-solve the image."
  else
   # Trust this image
   TRUSTED_WCS_ORIGIN="astrometrynet"
   return 1
  fi
 fi

 ### !!! Blindly trust WCS if it was created by SCAMP code !!! ###
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q -e 'HISTORY   Astrometric solution by SCAMP version'
 if [ $? -eq 0 ];then
  TRUSTED_WCS_ORIGIN="scamp"
  return 1
 fi
 
 ### !!! Blindly trust WCS if it was created by SWarp image stacking code !!! ###
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -q "SOFTNAME= 'SWarp"
 if [ $? -eq 0 ];then
  TRUSTED_WCS_ORIGIN="swarp"
  return 1
 fi
 
 ### !!! Blindly trust ZTF image astrometry !!! ###
 # (actually it will have the above SCAMP keyword too)
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -B500 -A500 "ORIGIN  = 'Zwicky Transient Facility'" | grep -B500 -A500 "INSTRUME= 'ZTF/MOSAIC'" |  grep -q "CTYPE1  = 'RA---TPV'"
 if [ $? -eq 0 ];then
  TRUSTED_WCS_ORIGIN="ztf"
  return 1
 fi

 ### !!! Blindly trust TESS FFI astrometry !!! ###
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -B500 -A500 "TELESCOP= 'TESS    '" | grep -B500 -A500 "INSTRUME= 'TESS Photometer'" |  grep -q "CTYPE1  = 'RA---TAN-SIP'"
 if [ $? -eq 0 ];then
  TRUSTED_WCS_ORIGIN="tess"
  return 1
 fi
 
 ### !!! Blindly trust ATLAS astrometry !!! ###
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -B500 -A500 "ATLAS camera ID" |  grep -q "CTYPE2  = 'DEC--TPV'"
 if [ $? -eq 0 ];then
  TRUSTED_WCS_ORIGIN="atlas"
  return 1
 fi
 
 ### !!! Blindly trust ASTAP astrometry !!! ###
 echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -B500 -A500 "ASTAP" |  grep -q "PLTSOLVD=                    T"
 if [ $? -eq 0 ];then
  TRUSTED_WCS_ORIGIN="astap"
  return 1
 fi
 
 # Nope, uncorrected LBT/LBC astrometry is pretty bad actually - can't trust it
 #### !!! Blindly trust LBT/LBC astrometry !!! ###
 #echo "$FITS_IMAGE_TO_CHECK_HEADER" | grep -B500 -A500 "LBCOBFIL" | grep -B500 -A500 "LBCCHIP" |  grep -q "CTYPE2  = 'DEC--TAN'"
 #if [ $? -eq 0 ];then
 # return 1
 #fi
 
 return 0
}

# Function to determine local vs remote astrometry.net availability
function determine_astrometry_method {
 echo "Determining astrometry method..." 1>&2
 
 # Check the default Astrometry.net install locations first
 if [ -d /usr/local/astrometry/bin ];then
  echo "$PATH" | grep -q '/usr/local/astrometry/bin'
  if [ $? -ne 0 ];then
   export PATH=$PATH:/usr/local/astrometry/bin
  fi
 fi
 # Check another default Astrometry.net install location
 if [ -d /usr/share/astrometry/bin ];then
  echo "$PATH" | grep -q '/usr/share/astrometry/bin'
  if [ $? -ne 0 ];then
   export PATH=$PATH:/usr/share/astrometry/bin
  fi
 fi

 # if ASTROMETRYNET_LOCAL_OR_REMOTE was not set externally to the script
 if [ -z "$ASTROMETRYNET_LOCAL_OR_REMOTE" ];then
  command -v solve-field &>/dev/null
  if [ $? -eq 0 ];then
   # Check that this is an executable file
   if [ -x $(command -v solve-field) ];then
    echo "Using the local copy of Astrometry.net software..." 1>&2
    ASTROMETRYNET_LOCAL_OR_REMOTE="local"
   else
    echo "WARNING: solve-field is found, but it is not an executable file!" 1>&2
    echo "Will try remote server..." 1>&2
    ASTROMETRYNET_LOCAL_OR_REMOTE="remote"
   fi
  else
   echo "Local solve-field not found, will try remote server..." 1>&2
   ASTROMETRYNET_LOCAL_OR_REMOTE="remote"
  fi
 else
  echo "environment variable set: ASTROMETRYNET_LOCAL_OR_REMOTE=$ASTROMETRYNET_LOCAL_OR_REMOTE" 1>&2
 fi
}

# Check that a WCS header file downloaded from a plate-solve server is a FITS header:
# curl saves whatever the server returns (an HTTP error page, or a file the server is
# still writing) and still exits with 0. A FITS header starts with SIMPLE and is made
# of whole 2880-byte blocks.
function wcs_header_file_looks_valid {
 if [ ! -s "$1" ];then
  return 1
 fi
 if ! head -c 9 "$1" | grep -q '^SIMPLE  =' ;then
  return 1
 fi
 # cfitsio (lib/astrometry/insert_wcs_header) rejects a header that is not a whole
 # number of 2880-byte blocks, like a file the server is still writing
 if [ $(( $(wc -c < "$1") % 2880 )) -ne 0 ];then
  return 1
 fi
 return 0
}

# Structural validation of fresh Astrometry.net TAN/SIP output. This is not
# an accuracy test: the post-tweak match strength is logged separately below.
# $2 = sip requires a usable forward SIP polynomial on both axes.
function astrometry_wcs_is_valid {
 local HEADER_TEXT
 wcs_header_file_looks_valid "$1" || return 1
 HEADER_TEXT=$("$VAST_PATH"util/listhead "$1" 2>/dev/null) || return 1
 printf '%s\n' "$HEADER_TEXT" | awk -v require_sip="${2:-tan}" '
 function finite_number(s) {
  gsub(/[dD]/, "E", s)
  return s ~ /^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$/ && s+0 < 1e100 && s+0 > -1e100
 }
 /^[A-Z0-9_]+ *=/ {
  key=$1; sub(/=.*/, "", key)
  # The installed image also contains camera metadata. For example, DATE
  # can occur both there and in the solver header; it does not describe WCS.
  # Reject duplicate WCS cards without rejecting unrelated repeated cards.
  if (key !~ /^(CTYPE[12]|CRVAL[12]|CRPIX[12]|CD[12]_[12]|[AB]P?_ORDER|[AB]P?_[0-9]+_[0-9]+)$/) next
  value=$0; sub(/^[^=]*= */, "", value); sub(/ *\/.*/, "", value)
  gsub(/[\047 ]/, "", value)
  if (key ~ /^(CRVAL[12]|CRPIX[12]|CD[12]_[12]|[AB]P?_ORDER|[AB]P?_[0-9]+_[0-9]+)$/) gsub(/[dD]/, "E", value)
  if (key ~ /^(CRVAL[12]|CRPIX[12]|CD[12]_[12]|[AB]P?_ORDER|[AB]P?_[0-9]+_[0-9]+)$/ && !finite_number(value)) bad=1
  if (key in v) bad=1
  v[key]=value
 }
 END {
  if (bad) exit 1
  split("CRVAL1 CRVAL2 CRPIX1 CRPIX2 CD1_1 CD1_2 CD2_1 CD2_2", keys, " ")
  for (i=1; i<=8; i++) if (!(keys[i] in v)) exit 1
  if (v["CRVAL2"]+0 < -90 || v["CRVAL2"]+0 > 90) exit 1
  det=v["CD1_1"]*v["CD2_2"]-v["CD1_2"]*v["CD2_1"]
  if (det==0 || det > 1e100 || det < -1e100) exit 1
  sip=(v["CTYPE1"]=="RA---TAN-SIP" && v["CTYPE2"]=="DEC--TAN-SIP")
  if (!sip) exit !(require_sip!="sip" && v["CTYPE1"]=="RA---TAN" && v["CTYPE2"]=="DEC--TAN" && !("A_ORDER" in v) && !("B_ORDER" in v))
  split("A B", axes, " ")
  for (i=1; i<=2; i++) {
   order=v[axes[i] "_ORDER"]
   if (order !~ /^[0-9]+$/ || order+0 < 2 || order+0 > 9) exit 1
  }
  for (key in v) {
   if (key ~ /^[AB]P?_[0-9]+_[0-9]+$/) {
    split(key, parts, "_")
    if (!(parts[1] "_ORDER" in v) || parts[2]+parts[3] > v[parts[1] "_ORDER"]+0) exit 1
   }
  }
  if (("AP_ORDER" in v) != ("BP_ORDER" in v)) exit 1
  if ("AP_ORDER" in v) {
   if (v["AP_ORDER"] !~ /^[0-9]+$/ || v["BP_ORDER"] !~ /^[0-9]+$/ || v["AP_ORDER"]+0 > 9 || v["BP_ORDER"]+0 > 9) exit 1
  }
 }'
}

# Astrometry.net writes the final (post-tweak) values in these COMMENT cards.
# Missing metrics mean unknown, not zero; no uncalibrated rejection threshold
# is imposed here. These comments must be read before any later UCAC5 refit.
function log_astrometry_repair_strength {
 "$VAST_PATH"util/listhead "$1" 2>/dev/null | awk -v route="$2" '
 BEGIN { odds="unknown"; nmatch="unknown" }
 /^COMMENT log odds:/ { odds=$4 }
 /^COMMENT nmatch:/ { nmatch=$3 }
 END { printf "ASTROMETRY_REPAIR_DIAG: site=local route=%s post_tweak_logodds=%s post_tweak_nmatch=%s\n", route, odds, nmatch }'
}

# A single deadline covers the optional client repairs, including escalation
# to another server. Each individual solver still gets at most 120 seconds.
# The default preserves the former maximum of three local repair calls; it
# does not include the initial local or remote solve or the image diagnostic.
function start_astrometry_repair_budget {
 local REPAIR_BUDGET
 if [ -z "$ASTROMETRY_REPAIR_DEADLINE" ];then
  REPAIR_BUDGET=${VAST_LOCAL_ASTROMETRY_REPAIR_TIMEOUT:-360}
  case "$REPAIR_BUDGET" in ''|*[!0-9]*) echo "Invalid VAST_LOCAL_ASTROMETRY_REPAIR_TIMEOUT"; return 1 ;; esac
  # Avoid octal arithmetic and overflow on older shells.
  if [ "${#REPAIR_BUDGET}" -gt 5 ] || [ "$REPAIR_BUDGET" -lt 1 ] || [ "$REPAIR_BUDGET" -gt 86400 ];then
   echo "VAST_LOCAL_ASTROMETRY_REPAIR_TIMEOUT must be 1..86400 seconds"
   return 1
  fi
  ASTROMETRY_REPAIR_DEADLINE=$(( $(date +%s) + 10#$REPAIR_BUDGET ))
 fi
}

function astrometry_repair_seconds_left {
 local REMAINING=120
 if [ -n "$ASTROMETRY_REPAIR_DEADLINE" ];then
  REMAINING=$((ASTROMETRY_REPAIR_DEADLINE - $(date +%s)))
 fi
 [ "$REMAINING" -gt 0 ] || return 1
 [ "$REMAINING" -le 120 ] || REMAINING=120
 echo "$REMAINING"
}

# Prepare an image privately, including provenance, before replacing a usable
# WCS. All work is beside the destination; a failed strip, insert, header write
# or rename leaves the previous image intact. Never write through a symlink.
# $1 header, $2 source image, $3 destination image, $4 VAST004 value.
function install_astrometry_wcs {
 local INSTALL_DIR INSTALL_HEADER INSTALL_SOURCE INSTALL_DESTINATION
 INSTALL_HEADER=$(vastrealpath "$1") || return 1
 INSTALL_SOURCE=$(vastrealpath "$2") || return 1
 INSTALL_DESTINATION="$3"
 [ ! -L "$INSTALL_DESTINATION" ] && [ ! -d "$INSTALL_DESTINATION" ] || return 1
 astrometry_wcs_is_valid "$INSTALL_HEADER" || return 1
 INSTALL_DIR=$(mktemp -d "${INSTALL_DESTINATION}.install.XXXXXX") || return 1
 if (
  cd "$INSTALL_DIR" || exit 1
  cp "$INSTALL_SOURCE" input.fits &&
   "$VAST_PATH"lib/astrometry/strip_wcs_keywords input.fits &&
   "$VAST_PATH"lib/astrometry/insert_wcs_header "$INSTALL_HEADER" input.fits &&
   "$VAST_PATH"util/modhead wcs_input.fits VAST001 "$(basename "$0") / VaST script name" &&
   "$VAST_PATH"util/modhead wcs_input.fits VAST002 "$ASTROMETRYNET_LOCAL_OR_REMOTE / ASTROMETRYNET_LOCAL_OR_REMOTE" &&
   "$VAST_PATH"util/modhead wcs_input.fits VAST003 "$PLATE_SOLVE_SERVER / PLATE_SOLVE_SERVER" &&
   "$VAST_PATH"util/modhead wcs_input.fits VAST004 "$4 / astrometry.net run" &&
   astrometry_wcs_is_valid wcs_input.fits &&
   "$VAST_PATH"util/listhead wcs_input.fits | awk -F "'" -v script="$(basename "$0")" -v mode="$ASTROMETRYNET_LOCAL_OR_REMOTE" -v server="$PLATE_SOLVE_SERVER" -v tag="$4" '
    /^VAST00[1234] / {value=$2; sub(/ *$/, "", value); key=substr($0,1,7); seen[key]=value}
    END {exit !(seen["VAST001"]==script && seen["VAST002"]==mode && seen["VAST003"]==server && seen["VAST004"]==tag)}'
 ) && mv -f "$INSTALL_DIR/wcs_input.fits" "$INSTALL_DESTINATION" ;then
  rm -rf "$INSTALL_DIR"
  return 0
 fi
 rm -rf "$INSTALL_DIR"
 echo "WARNING: could not install the candidate WCS in $INSTALL_DESTINATION; the previous image was kept"
 return 1
}

# Re-tweak a wide-field solve-field solution against ALL the index files,
# working on the star list rather than on the image.
#
# solve-field fits its SIP distortion polynomial using only the stars of the
# index file that contained the matching quad (still so in Astrometry.net
# main as of 2026-12, see its open issue #237). On a wide field that quad is
# often found in one of the coarse index files (index-4116 and up), which
# hold only a few dozen stars within the frame. With a handful of them the
# polynomial is poorly constrained: 4-17 arcsec median and up to 25 arcsec
# in the corners against Tycho-2 on 16 deg TTU and STL frames. When
# too few of them verify, the fit gives up ("fit-wcs.c: fit_sip_wcs: Too few
# correspondences for the SIP order specified") and solve-field quietly keeps
# a rigid TAN solution anchored at the matched quad: accurate there, tens of
# arcseconds off at the far corners of the frame. The remedy is the one
# Dustin Lang describes (https://groups.google.com/g/astrometry/c/1Pw6WjGmJD8):
# "if you re-run solve-field using the --verify option on the wcs file you
# get, it will then check that WCS file against ALL the index files, and tune
# up the best one". The best-verifying index is a far denser one (index-4110,
# ~1400 matched stars on a TTU frame), and the result was 0.7-1.7 arcsec
# median, 1.0-2.0 arcsec in the worst corner, in 1-5 seconds.
# Until 2026-12 VaST did this by running solve-field on the FITS image that
# already carried the solution: for a FITS image solve-field verifies the
# WCS it finds in the header by itself (augment-xylist.c, try_verify), which
# made the image look necessary. It is not: it only adds Astrometry.net's own
# source extraction, whose centroids can be offset from SExtractor's (by 0.4
# pixel in X over a whole STL frame) while VaST measures every position with
# SExtractor. Explicit --verify on the SExtractor star list is as good or
# better on every frame tested, and much faster.
# When verification fails on every index (a solution too far off, like a
# TAN-only one), solve-field silently falls back to an ordinary blind quad
# search and may return a solution from a coarse index again. The
# "verified_only" mode rejects such a result: a verification solution has no
# quad behind it, so its header says "stars: 0,0,0,0" and "quads tried: 0".
# Test case: NMW-TexasTech Cas-04-Q2b1x1 frame 0094 of 2026-09-30. The quad
# came from index-4116 with 8 of its 26 stars verified (5 correspondences
# where the tweak needed 6), and the remote plate-solve server returned the
# same TAN-only solution; this re-tweak picked index-4113 with 176 of its
# 179 stars, after which the UCAC5 refit brought the frame to 0.49 arcsec.
#
# $1 - the star list (xyls) the solution was made from
# $2 - solve-field WCS header file holding the solution to re-tweak
# $3 - name for the output WCS header file (must end with .wcs)
# $4 - optional: "verified_only" also rejects a blind-search fallback result
# Returns 0 if $3 was written and carries a SIP polynomial, 1 otherwise.
function star_list_verify_retweak {
 local VERIFY_XYLS="$1"
 local VERIFY_INPUT_WCS="$2"
 local VERIFY_OUTPUT_WCS="$3"
 local VERIFY_MODE="$4"
 local VERIFY_OUTBASE VERIFY_IMAGE_SIZE VERIFY_DIR VERIFY_SECONDS VERIFY_STATUS VERIFY_PROVENANCE
 [ ! -d "$VERIFY_OUTPUT_WCS" ] || return 1
 if [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" = "1" ];then
  echo "star_list_verify_retweak(): disabled by VAST_SKIP_LOCAL_ASTROMETRY_REPAIR=1"
  return 1
 fi
 if ! command -v solve-field > /dev/null 2>&1 ;then
  echo "star_list_verify_retweak(): solve-field is not available locally - cannot re-tweak the solution"
  return 1
 fi
 if [ ! -s "$VERIFY_XYLS" ] || [ ! -s "$VERIFY_INPUT_WCS" ];then
  echo "star_list_verify_retweak(): the star list $VERIFY_XYLS or the WCS header $VERIFY_INPUT_WCS is missing"
  return 1
 fi
 VERIFY_SECONDS=$(astrometry_repair_seconds_left) || return 1
 VERIFY_IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions "$FITSFILE") || return 1
 VERIFY_DIR=$(mktemp -d "${VERIFY_OUTPUT_WCS%.wcs}.verify.XXXXXX") || return 1
 # solve-field joins --dir and --out; keep the directory separate from the
 # basename so absolute input star-list paths work too.
 VERIFY_DIR=$(cd "$VERIFY_DIR" && pwd) || return 1
 VERIFY_OUTBASE="$VERIFY_DIR/solution"
 echo "Re-tweaking the solution against all the index files using the star list: solve-field --verify $VERIFY_INPUT_WCS --tweak-order $VAST_TWEAK_ORDER"
 # The timeout (at most 120 s, see astrometry_repair_seconds_left()): when
 # the verification scores badly, solve-field falls back to a blind quad
 # search that may take many minutes, and a failed re-tweak costs nothing.
 VERIFY_STATUS=0
 $TIMEOUT_COMMAND "$VERIFY_SECONDS" solve-field "$VERIFY_XYLS" $VERIFY_IMAGE_SIZE --verify "$VERIFY_INPUT_WCS" --objs 10000 --tweak-order "$VAST_TWEAK_ORDER" --cpulimit "$VERIFY_SECONDS" --cancel "$VERIFY_DIR/cancel" --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER --dir "$VERIFY_DIR" --out solution || VERIFY_STATUS=$?
 if [ "$VERIFY_STATUS" -eq 0 ] && [ -s "$VERIFY_OUTBASE.solved" ] && astrometry_wcs_is_valid "$VERIFY_OUTBASE.wcs" sip ;then
  # A solution found by the verification has no quad behind it: solve-field
  # writes "stars: 0,0,0,0" and "quads tried: 0" in its header (a zero-filled
  # match, solver.c solver_verify_sip_wcs()), while a blind-search fallback
  # lists its quad stars and the number of quads tried.
  VERIFY_PROVENANCE=$("$VAST_PATH"util/listhead "$VERIFY_OUTBASE.wcs" 2>/dev/null | awk '/^COMMENT +stars: +0,0,0,0 *$/ {s=1} /^COMMENT +quads tried: +0 *$/ {q=1} END {print s+q}') || VERIFY_PROVENANCE=0
  if [ "$VERIFY_MODE" = "verified_only" ] && [ "$VERIFY_PROVENANCE" != "2" ];then
   echo "The verification failed on every index file and solve-field fell back to a blind quad search; its result is not used as a re-tweak"
  else
   log_astrometry_repair_strength "$VERIFY_OUTBASE.wcs" verify
   if mv -f "$VERIFY_OUTBASE.wcs" "$VERIFY_OUTPUT_WCS" ;then
    rm -rf "$VERIFY_DIR"
    echo "The star-list re-tweak produced a structurally valid SIP solution"
    return 0
   fi
  fi
 fi
 echo "The star-list re-tweak did not produce a usable SIP solution (solver status $VERIFY_STATUS)"
 if [ "$VERIFY_STATUS" -ne 0 ];then
  # Keep the cancellation marker for an engine orphaned by lib/timeout.
  # Its private directory cannot contaminate any subsequent attempt.
  touch "$VERIFY_DIR/cancel"
  echo "Cancelled repair work files retained in $VERIFY_DIR"
 else
  rm -rf "$VERIFY_DIR"
 fi
 return 1
}

# Re-tweak a wide-field solution once more, with the unsaturated stars only, and
# accept the result only if, against an independent star catalog, it is not
# measurably worse anywhere on the image.
#
# star_list_verify_retweak() fits the SIP polynomial to every star of the list
# that matches a star of the best-verifying index file, saturated ones included,
# and the centroids of saturated stars are biased. Seeded with that re-tweak, a
# second one on a list without them (SExtractor FLAGS bit 4) took the systematic
# error of the solution (the RMS over a 5x5 grid of the median offset of held-out
# Gaia DR2 stars, G 12.5-15.5, that cannot be in the Tycho-2-based index files)
# down by 0.10 arcsec on average and the worst cell by 0.14 arcsec, 15 per cent,
# on 34 wide-field NMW-TexasTech and NMW-STL frames (2026-12-19). The
# unsaturated stars alone cannot replace the first re-tweak: from a poor start
# (a TAN-only solution 10-22 arcsec off, NMW-TexasTech Cyg-02-Q1b1x1) they fail
# to verify and solve-field falls back to a blind search, while the bright
# saturated stars still anchor the verification.
# The second re-tweak is not better everywhere: worse overall on some frames
# (Mon-02-Q1b1x1, Com-01-Q2b1x1: by 0.05-0.09 arcsec), and on others better
# overall but worse in one corner (Cas-02, Gem-03: by 0.3 arcsec). So it has a
# referee, lib/astrometry/compare_two_plate_solutions: it measures both
# solutions on the same unflagged stars against a local copy of UCAC5 (or else
# Gaia DR2), which neither solution was fitted to, over the whole frame and cell
# by cell, and accepts the second one only if it is not measurably worse
# anywhere (see that program for the exact rules). That is strict: on 94 frames
# (78 NMW-TexasTech, 6 NMW-STL, 10 NMW) it accepted the second re-tweak on 10;
# on the 7 of them with enough held-out Gaia stars the systematic error went
# down by 0.04-0.17 arcsec (0.10 on average) and the worst cell by 0.04-0.28
# arcsec, none of the statistics got worse, and the other 84 frames kept their
# solution unchanged (2026-12-19). Without a local catalog copy this step is
# skipped. It takes 1-5 seconds, never more than VAST_UNSATURATED_RETWEAK_TIMEOUT
# (default 60) seconds. It is disabled together with the first re-tweak
# (VAST_SKIP_VERIFY_RETWEAK=1, VAST_SKIP_IMAGE_BASED_RETWEAK=1,
# VAST_SKIP_LOCAL_ASTROMETRY_REPAIR=1) or alone with VAST_SKIP_UNSATURATED_RETWEAK=1.
#
# $1 - the star list without the saturated stars (xyls), see lib/make_outxyls_for_astrometric_calibration
# $2 - the check-star list (x y) of the unflagged stars, written with it
# $3 - solve-field WCS header file holding the solution to improve
# $4 - name for the output WCS header file (must end with .wcs)
# Returns 0 if $4 was written and is not worse than $3, 1 otherwise.
function unsaturated_star_retweak {
 local UNSAT_XYLS="$1"
 local UNSAT_CHECK_STARS="$2"
 local UNSAT_SOLUTION_WCS="$3"
 local UNSAT_OUTPUT_WCS="$4"
 local UNSAT_DIR UNSAT_IMAGE_SIZE UNSAT_WIDTH UNSAT_HEIGHT UNSAT_SCALE UNSAT_CENTER UNSAT_RADIUS_ARCSEC
 local UNSAT_CATALOG_NAME UNSAT_CATALOG_DIR UNSAT_CATALOG_FOUND UNSAT_CATALOG_ROWS UNSAT_STATUS
 local UNSAT_BUDGET UNSAT_DEADLINE UNSAT_SECONDS UNSAT_SOLUTION UNSAT_N_CHECK UNSAT_N UNSAT_MARKERS UNSAT_CENTER_LINE
 # The catalog search stops at this many stars; a search that reaches it is incomplete
 local UNSAT_CATALOG_MAX=3000000
 [ ! -d "$UNSAT_OUTPUT_WCS" ] || return 1
 if [ "$VAST_SKIP_UNSATURATED_RETWEAK" = "1" ] || [ "$VAST_SKIP_VERIFY_RETWEAK" = "1" ] || [ "$VAST_SKIP_IMAGE_BASED_RETWEAK" = "1" ] || [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" = "1" ];then
  echo "unsaturated_star_retweak(): disabled"
  return 1
 fi
 if [ ! -s "$UNSAT_XYLS" ] || [ ! -s "$UNSAT_CHECK_STARS" ] || [ ! -s "$UNSAT_SOLUTION_WCS" ];then
  echo "unsaturated_star_retweak(): the unsaturated star list, the check-star list or the solution is missing"
  return 1
 fi
 if [ ! -x "$VAST_PATH"lib/astrometry/compare_two_plate_solutions ] || [ ! -x "$VAST_PATH"lib/catalogs/local_star_catalog ] || [ ! -x "$VAST_PATH"lib/bin/xy2sky ] || [ ! -x "$VAST_PATH"lib/bin/sky2xy ];then
  echo "unsaturated_star_retweak(): the programs to judge the result are missing"
  return 1
 fi
 # One deadline for all of this step, never later than that of the repairs. The
 # local copy of ASTROMETRY_REPAIR_DEADLINE is what astrometry_repair_seconds_left()
 # sees, here and in the nested star_list_verify_retweak().
 UNSAT_BUDGET=${VAST_UNSATURATED_RETWEAK_TIMEOUT:-60}
 case "$UNSAT_BUDGET" in ''|*[!0-9]*) echo "Invalid VAST_UNSATURATED_RETWEAK_TIMEOUT"; return 1 ;; esac
 if [ "${#UNSAT_BUDGET}" -gt 5 ] || [ "$UNSAT_BUDGET" -lt 1 ];then
  echo "VAST_UNSATURATED_RETWEAK_TIMEOUT must be 1..99999 seconds"
  return 1
 fi
 UNSAT_DEADLINE=$(( $(date +%s) + 10#$UNSAT_BUDGET ))
 if [ -n "$ASTROMETRY_REPAIR_DEADLINE" ] && [ "$ASTROMETRY_REPAIR_DEADLINE" -lt "$UNSAT_DEADLINE" ];then
  UNSAT_DEADLINE="$ASTROMETRY_REPAIR_DEADLINE"
 fi
 local ASTROMETRY_REPAIR_DEADLINE="$UNSAT_DEADLINE"
 astrometry_repair_seconds_left > /dev/null || return 1
 UNSAT_IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions "$FITSFILE") || return 1
 UNSAT_WIDTH=$(echo "$UNSAT_IMAGE_SIZE" | awk '{print $2}')
 UNSAT_HEIGHT=$(echo "$UNSAT_IMAGE_SIZE" | awk '{print $4}')
 # the pixel scale at the reference point, from the CD matrix (FITS allows D exponents)
 UNSAT_SCALE=$("$VAST_PATH"util/listhead "$UNSAT_SOLUTION_WCS" 2>/dev/null | awk '/^CD[12]_[12] *=/ {
  key=$1; sub(/=.*/, "", key); value=$0; sub(/^[^=]*= */, "", value); sub(/ *\/.*/, "", value)
  gsub(/[\047 ]/, "", value); gsub(/[dD]/, "E", value); v[key]=value+0 }
  END {det=v["CD1_1"]*v["CD2_2"]-v["CD1_2"]*v["CD2_1"]; if (det<0) det=-det; if (det>0) printf "%f", sqrt(det)*3600.0}')
 UNSAT_SECONDS=$(astrometry_repair_seconds_left) || return 1
 UNSAT_CENTER_LINE=$($TIMEOUT_COMMAND "$UNSAT_SECONDS" "$VAST_PATH"lib/bin/xy2sky -d -n 9 "$UNSAT_SOLUTION_WCS" "$(echo "$UNSAT_WIDTH" | awk '{printf "%.1f", $1/2.0}')" "$(echo "$UNSAT_HEIGHT" | awk '{printf "%.1f", $1/2.0}')" 2>/dev/null) || return 1
 UNSAT_CENTER=$(echo "$UNSAT_CENTER_LINE" | awk 'NF >= 2 {print $1" "$2; exit}')
 if [ -z "$UNSAT_WIDTH" ] || [ -z "$UNSAT_HEIGHT" ] || [ -z "$UNSAT_SCALE" ] || [ -z "$UNSAT_CENTER" ];then
  echo "unsaturated_star_retweak(): cannot read the image size, pixel scale or centre of the solution $UNSAT_SOLUTION_WCS"
  return 1
 fi
 # the half-diagonal of the frame, with room for the distortion
 UNSAT_RADIUS_ARCSEC=$(echo "$UNSAT_WIDTH $UNSAT_HEIGHT $UNSAT_SCALE" | awk '{printf "%.1f", sqrt($1*$1+$2*$2)/2.0*$3*1.05+600.0}')
 UNSAT_DIR=$(mktemp -d "${UNSAT_OUTPUT_WCS%.wcs}.unsaturated.XXXXXX") || return 1
 UNSAT_DIR=$(cd "$UNSAT_DIR" && pwd) || return 1
 # The reference catalog, from the area of the frame: UCAC5, or Gaia DR2 when
 # there is no local UCAC5 or it gives no complete result. One magnitude deeper
 # than the stars compare_two_plate_solutions pairs (PAIR_MAG_LIMIT 13.5): the
 # fainter ones count as neighbours that make a star unsafe to pair.
 UNSAT_CATALOG_FOUND=0
 for UNSAT_CATALOG_NAME in ucac5 gaia_dr2 ;do
  UNSAT_CATALOG_DIR="$VAST_PATH"lib/catalogs/"$UNSAT_CATALOG_NAME"
  [ -d "$UNSAT_CATALOG_DIR" ] || continue
  UNSAT_SECONDS=$(astrometry_repair_seconds_left) || break
  # The output must end with the #END# line and hold enough stars, and fewer than
  # the limit; compare_two_plate_solutions then checks every line of it.
  # shellcheck disable=SC2016 # an awk program behind the timeout command
  if $TIMEOUT_COMMAND "$UNSAT_SECONDS" "$VAST_PATH"lib/catalogs/local_star_catalog search -cat="$UNSAT_CATALOG_NAME:$UNSAT_CATALOG_DIR" -c="$UNSAT_CENTER" -c.rs="$UNSAT_RADIUS_ARCSEC" -out.max="$UNSAT_CATALOG_MAX" Gmag=0..14.5 > "$UNSAT_DIR/catalog.txt" 2> /dev/null &&
   UNSAT_SECONDS=$(astrometry_repair_seconds_left) &&
   UNSAT_CATALOG_ROWS=$($TIMEOUT_COMMAND "$UNSAT_SECONDS" awk 'NF > 0 {last=$0} !/^#/ && NF >= 5 && $1 != "_r" {n++} END {if (last == "#END#") print n+0; else print -1}' "$UNSAT_DIR/catalog.txt") ;then
   case "$UNSAT_CATALOG_ROWS" in ''|*[!0-9]*) UNSAT_CATALOG_ROWS=0 ;; esac
   if [ "$UNSAT_CATALOG_ROWS" -ge 500 ] && [ "$UNSAT_CATALOG_ROWS" -lt "$UNSAT_CATALOG_MAX" ];then
    UNSAT_CATALOG_FOUND=1
    break
   fi
  fi
 done
 if [ "$UNSAT_CATALOG_FOUND" -ne 1 ];then
  echo "unsaturated_star_retweak(): no complete result from a local copy of UCAC5 or Gaia DR2 in ${VAST_PATH}lib/catalogs to judge the result - skipping it"
  rm -rf "$UNSAT_DIR"
  return 1
 fi
 echo "Re-tweaking the re-tweaked solution once more with the unsaturated stars only"
 if ! star_list_verify_retweak "$UNSAT_XYLS" "$UNSAT_SOLUTION_WCS" "$UNSAT_DIR/unsaturated.wcs" verified_only ;then
  # A timed-out verifier retains its cancellation marker; nothing else is kept.
  rm -f "$UNSAT_DIR/catalog.txt"
  if UNSAT_MARKERS=$(find "$UNSAT_DIR" -name cancel -print) && [ -z "$UNSAT_MARKERS" ];then
   rm -rf "$UNSAT_DIR"
  fi
  return 1
 fi
 # The positions of the check stars and of a grid over the whole image (its
 # edges and corners included) through both solutions, and the round trip of the
 # grid through each inverse polynomial.
 UNSAT_STATUS=0
 awk -v w="$UNSAT_WIDTH" -v h="$UNSAT_HEIGHT" 'BEGIN {for (j=0; j<9; j++) for (i=0; i<9; i++) printf "%.3f %.3f\n", 1.0+(w-1.0)*i/8.0, 1.0+(h-1.0)*j/8.0}' > "$UNSAT_DIR/grid.txt" || UNSAT_STATUS=1
 UNSAT_N_CHECK=$(awk 'NF > 0 {n++} END {print n+0}' "$UNSAT_CHECK_STARS") || UNSAT_STATUS=1
 case "$UNSAT_N_CHECK" in ''|*[!0-9]*) UNSAT_STATUS=1 ;; esac
 for UNSAT_SOLUTION in A B ;do
  if [ "$UNSAT_SOLUTION" = A ];then
   cp "$UNSAT_SOLUTION_WCS" "$UNSAT_DIR/solution_A.wcs" || UNSAT_STATUS=1
  else
   cp "$UNSAT_DIR/unsaturated.wcs" "$UNSAT_DIR/solution_B.wcs" || UNSAT_STATUS=1
  fi
  [ "$UNSAT_STATUS" -eq 0 ] || break
  UNSAT_SECONDS=$(astrometry_repair_seconds_left) &&
   $TIMEOUT_COMMAND "$UNSAT_SECONDS" "$VAST_PATH"lib/bin/xy2sky -d -n 9 "$UNSAT_DIR/solution_$UNSAT_SOLUTION.wcs" @"$UNSAT_CHECK_STARS" > "$UNSAT_DIR/stars_$UNSAT_SOLUTION.txt" 2> /dev/null &&
   UNSAT_SECONDS=$(astrometry_repair_seconds_left) &&
   $TIMEOUT_COMMAND "$UNSAT_SECONDS" "$VAST_PATH"lib/bin/xy2sky -d -n 9 "$UNSAT_DIR/solution_$UNSAT_SOLUTION.wcs" @"$UNSAT_DIR/grid.txt" > "$UNSAT_DIR/grid_$UNSAT_SOLUTION.txt" 2> /dev/null &&
   awk '{print $1" "$2}' "$UNSAT_DIR/grid_$UNSAT_SOLUTION.txt" > "$UNSAT_DIR/grid_${UNSAT_SOLUTION}_radec.txt" &&
   UNSAT_SECONDS=$(astrometry_repair_seconds_left) &&
   $TIMEOUT_COMMAND "$UNSAT_SECONDS" "$VAST_PATH"lib/bin/sky2xy -j "$UNSAT_DIR/solution_$UNSAT_SOLUTION.wcs" @"$UNSAT_DIR/grid_${UNSAT_SOLUTION}_radec.txt" > "$UNSAT_DIR/grid_${UNSAT_SOLUTION}_inverse.txt" 2> /dev/null || UNSAT_STATUS=1
  [ "$UNSAT_STATUS" -eq 0 ] || break
  # one output line per input point; the counts are joined into one word so that
  # a failed count cannot pass for a match
  UNSAT_N=$(awk 'NF > 0 {n++} END {printf "%d", n+0}' "$UNSAT_DIR/stars_$UNSAT_SOLUTION.txt")_$(awk 'NF > 0 {n++} END {printf "%d", n+0}' "$UNSAT_DIR/grid_$UNSAT_SOLUTION.txt")_$(awk 'NF > 0 {n++} END {printf "%d", n+0}' "$UNSAT_DIR/grid_${UNSAT_SOLUTION}_inverse.txt")
  if [ "$UNSAT_N" != "${UNSAT_N_CHECK}_81_81" ];then
   echo "unsaturated_star_retweak(): incomplete position lists for solution $UNSAT_SOLUTION ($UNSAT_N points instead of ${UNSAT_N_CHECK}_81_81)"
   UNSAT_STATUS=1
   break
  fi
 done
 if [ "$UNSAT_STATUS" -eq 0 ];then
  UNSAT_SECONDS=$(astrometry_repair_seconds_left) &&
   $TIMEOUT_COMMAND "$UNSAT_SECONDS" "$VAST_PATH"lib/astrometry/compare_two_plate_solutions "$UNSAT_DIR/catalog.txt" "$UNSAT_DIR/stars_A.txt" "$UNSAT_DIR/stars_B.txt" "$UNSAT_DIR/grid_A.txt" "$UNSAT_DIR/grid_B.txt" "$UNSAT_DIR/grid_A_inverse.txt" "$UNSAT_DIR/grid_B_inverse.txt" "$UNSAT_WIDTH" "$UNSAT_HEIGHT" "$UNSAT_SCALE" > "$UNSAT_DIR/compare.log" 2>&1 || UNSAT_STATUS=1
  echo "Checking the two solutions on the unflagged stars against $UNSAT_CATALOG_NAME (A - the re-tweak, B - with the unsaturated stars only):"
  [ -f "$UNSAT_DIR/compare.log" ] && cat "$UNSAT_DIR/compare.log"
 fi
 # accepted only with exit code 0 AND the verdict line, within the deadline
 if [ "$UNSAT_STATUS" -eq 0 ] && grep -q '^VERDICT: B_NOT_WORSE$' "$UNSAT_DIR/compare.log" && astrometry_repair_seconds_left > /dev/null && mv -f "$UNSAT_DIR/unsaturated.wcs" "$UNSAT_OUTPUT_WCS" ;then
  rm -rf "$UNSAT_DIR"
  echo "The unsaturated-star re-tweak passed the overall, per-cell and WCS consistency checks - using it"
  return 0
 fi
 rm -rf "$UNSAT_DIR"
 echo "Keeping the re-tweak: the unsaturated-star re-tweak is worse in some part of the frame, or could not be judged"
 return 1
}

# Re-solve a wide-field star list with the search restricted to a small
# circle around the centre of an existing solution - the second repair of a
# TAN-only solution (see the silently-failed-tweak guard below), tried when
# the star-list re-tweak cannot fix it.
#
# The hinted second solve-field pass searches a circle as wide as the field
# itself (--radius $FOV_MAJORAXIS_DEG). On a sparse or hazy wide-field frame
# that lets solve-field accept a marginal quad from a coarse index, anchored
# near the edge of the frame and verified by a handful of index stars; its SIP
# tweak fails, and the star-list re-tweak fails with it because the solution
# verifies against too few index stars anywhere. A circle of an eighth of the
# field around the centre leaves no room for such quads, and the same pass
# then finds a fine-index quad verified by hundreds of index stars. With a
# circle this small the 100 brightest objects of a 15-degree field may hold
# too few stars inside it for a quad, so the search goes on in steps down to
# the 500th object (that failed 5 of 16 ordinary NMW-TexasTech frames at
# --depth 100; with the steps all of them solved, in under 2 s).
# Test cases: NMW-TexasTech Her-09-Q1b1x1 frames 0112 and 0113 of 2026-10-08
# and 0104 of 2026-10-06. The hinted pass took index-4115 quads (340-480
# arcmin) with 8 index stars - TAN-only, rotated by 1.5 deg, a median error
# of 10 arcsec - and the star-list re-tweak reached only 5 index stars; this
# re-solve found index-4113 and index-4112 quads with 189-366 index stars and
# a raw solution good to 1.0-1.4 arcsec (median, against UCAC5).
# --odds-to-solve 1e50 requires a strong initial match (log-odds 115 versus
# the default 20.7). Tweaking can weaken it afterwards, so this is not a
# guarantee of final strength. Log the final COMMENT metrics below; a
# post-tweak acceptance threshold still needs calibration on real fields.
# Sets SMALL_RADIUS_RESOLVE_RETWEAKED to 1 when the result needed the
# star-list re-tweak to get its SIP polynomial, to 0 otherwise.
# Disable with VAST_SKIP_SMALL_RADIUS_RESOLVE=1.
#
# $1 - the star list (xyls) the solution was made from
# $2 - a FITS image carrying the solution; its centre and pixel scale seed the search
# $3 - name for the output WCS header file (must end with .wcs)
# Returns 0 if $3 was written and carries a SIP polynomial, 1 otherwise.
function small_radius_hinted_resolve {
 local RESOLVE_XYLS="$1"
 local RESOLVE_SEED_IMAGE="$2"
 local RESOLVE_OUTPUT_WCS="$3"
 local RESOLVE_OUTBASE RESOLVE_IMAGE_SIZE RESOLVE_FOV_INFO RESOLVE_RADEC RESOLVE_FOV_MAJORAXIS_DEG RESOLVE_RADIUS_DEG
 local RESOLVE_SCALE RESOLVE_SCALE_LOW RESOLVE_SCALE_HIGH RESOLVE_QUAD_OPTION RESOLVE_CD_SCALE
 local RESOLVE_DIR RESOLVE_SECONDS RESOLVE_STATUS
 [ ! -d "$RESOLVE_OUTPUT_WCS" ] || return 1
 SMALL_RADIUS_RESOLVE_RETWEAKED=0
 if [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" = "1" ];then
  echo "small_radius_hinted_resolve(): disabled by VAST_SKIP_LOCAL_ASTROMETRY_REPAIR=1"
  return 1
 fi
 if [ "$VAST_SKIP_SMALL_RADIUS_RESOLVE" = "1" ];then
  echo "small_radius_hinted_resolve(): disabled by VAST_SKIP_SMALL_RADIUS_RESOLVE=1"
  return 1
 fi
 if ! command -v solve-field > /dev/null 2>&1 ;then
  echo "small_radius_hinted_resolve(): solve-field is not available locally - cannot re-solve"
  return 1
 fi
 if [ ! -s "$RESOLVE_XYLS" ] || [ ! -s "$RESOLVE_SEED_IMAGE" ];then
  echo "small_radius_hinted_resolve(): the star list $RESOLVE_XYLS or the image $RESOLVE_SEED_IMAGE is missing"
  return 1
 fi
 astrometry_wcs_is_valid "$RESOLVE_SEED_IMAGE" || return 1
 RESOLVE_FOV_INFO=$("$VAST_PATH"util/fov_of_wcs_calibrated_image.sh "$RESOLVE_SEED_IMAGE" 2>/dev/null)
 RESOLVE_RADEC=$(echo "$RESOLVE_FOV_INFO" | grep 'Image center:' | awk '{print "--ra "$3" --dec "$4}')
 RESOLVE_FOV_MAJORAXIS_DEG=$(echo "$RESOLVE_FOV_INFO" | grep 'Image size:' | awk '{print $3}' | sed "s:'::g" | sed "s:x: :g" | awk '{if ( $1 < $2 ) print $2/60 ;else print $1/60 }')
 RESOLVE_SCALE=$(echo "$RESOLVE_FOV_INFO" | grep 'Image scale:' | awk '{print $3}' | awk -F '"' '{print $1}')
 if [ -z "$RESOLVE_RADEC" ] || [ -z "$RESOLVE_FOV_MAJORAXIS_DEG" ] || [ -z "$RESOLVE_SCALE" ];then
  echo "small_radius_hinted_resolve(): cannot read the centre, size and pixel scale of the solution in $RESOLVE_SEED_IMAGE"
  return 1
 fi
 RESOLVE_RADIUS_DEG=$(echo "$RESOLVE_FOV_MAJORAXIS_DEG" | awk '{printf "%.2f", $1/8.0}')
 # The "Image scale" above is an edge length over the image width, which for
 # a TAN solution anchored at a quad near the edge of a wide field comes out a
 # few per cent low (5.82 against 5.99 arcsec/pix on Her-09-Q1b1x1). The CD
 # matrix gives the scale at the reference point; use it when the header has
 # one, and search +-10% around it.
 RESOLVE_CD_SCALE=$("$VAST_PATH"util/listhead "$RESOLVE_SEED_IMAGE" 2>/dev/null | awk -F'[= /]+' '$1=="CD1_1"{a=$2} $1=="CD1_2"{b=$2} $1=="CD2_1"{c=$2} $1=="CD2_2"{d=$2} END{det=a*d-b*c; if (det<0) det=-det; if (det>0) printf "%f", sqrt(det)*3600.0}')
 if [ -n "$RESOLVE_CD_SCALE" ];then
  RESOLVE_SCALE="$RESOLVE_CD_SCALE"
 fi
 RESOLVE_SCALE_LOW=$(echo "$RESOLVE_SCALE" | awk '{printf "%f",0.90*$1}')
 RESOLVE_SCALE_HIGH=$(echo "$RESOLVE_SCALE" | awk '{printf "%f",1.10*$1}')
 # the quad options of the hinted second pass, which this repeats
 RESOLVE_QUAD_OPTION=""
 if [ "$(echo "$RESOLVE_FOV_MAJORAXIS_DEG" | awk '{if ( $1 > 10.0 ) print 1 ;else print 0 }')" -eq 1 ];then
  RESOLVE_QUAD_OPTION="--quad-size-max 0.5 --uniformize 0"
 fi
 # Work files of their own (not the output name, which the re-tweak tried
 # just before uses as its work base): with a timeout that kills only the
 # solve-field process (busybox, lib/timeout) an engine left over from a
 # timed-out run could otherwise write into this run's files. --cpulimit makes
 # such an engine stop by itself as well.
 RESOLVE_SECONDS=$(astrometry_repair_seconds_left) || return 1
 RESOLVE_IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions "$FITSFILE") || return 1
 RESOLVE_DIR=$(mktemp -d "${RESOLVE_OUTPUT_WCS%.wcs}.resolve.XXXXXX") || return 1
 RESOLVE_DIR=$(cd "$RESOLVE_DIR" && pwd) || return 1
 RESOLVE_OUTBASE="$RESOLVE_DIR/solution"
 echo "Re-solving with the search restricted to $RESOLVE_RADIUS_DEG deg around the solution centre: solve-field $RESOLVE_RADEC --radius $RESOLVE_RADIUS_DEG --tweak-order $VAST_TWEAK_ORDER"
 # The same 120 s timeout as the re-tweak caps the cost of a failure (240 s
 # with the re-tweak below); what happens then is up to the caller.
 RESOLVE_STATUS=0
 $TIMEOUT_COMMAND "$RESOLVE_SECONDS" solve-field "$RESOLVE_XYLS" $RESOLVE_IMAGE_SIZE $RESOLVE_QUAD_OPTION --crpix-center $RESOLVE_RADEC --radius "$RESOLVE_RADIUS_DEG" --scale-low "$RESOLVE_SCALE_LOW" --scale-high "$RESOLVE_SCALE_HIGH" --scale-units arcsecperpix --objs 10000 --depth 10,20,30,40,50,100,200,300,500 --odds-to-solve 1e50 --cpulimit "$RESOLVE_SECONDS" --cancel "$RESOLVE_DIR/cancel" --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER --tweak-order "$VAST_TWEAK_ORDER" --dir "$RESOLVE_DIR" --out solution || RESOLVE_STATUS=$?
 if [ "$RESOLVE_STATUS" -ne 0 ];then
  touch "$RESOLVE_DIR/cancel"
  echo "The small-radius re-solve failed (solver status $RESOLVE_STATUS); cancelled work files retained in $RESOLVE_DIR"
  return 1
 fi
 if [ ! -s "$RESOLVE_OUTBASE.solved" ] || ! astrometry_wcs_is_valid "$RESOLVE_OUTBASE.wcs" ;then
  echo "The small-radius re-solve did not produce a valid solution"
  rm -rf "$RESOLVE_DIR"
  return 1
 fi
 log_astrometry_repair_strength "$RESOLVE_OUTBASE.wcs" small_radius
 if ! astrometry_wcs_is_valid "$RESOLVE_OUTBASE.wcs" sip ;then
  # A fine-index quad with a failed tweak is still a far better start for
  # the re-tweak than the marginal coarse quad was.
  echo "The small-radius re-solve produced a solution without SIP terms - re-tweaking it"
  if star_list_verify_retweak "$RESOLVE_XYLS" "$RESOLVE_OUTBASE.wcs" "$RESOLVE_OUTBASE"_retweak.wcs && mv -f "$RESOLVE_OUTBASE"_retweak.wcs "$RESOLVE_OUTPUT_WCS" ;then
   rm -rf "$RESOLVE_DIR"
   SMALL_RADIUS_RESOLVE_RETWEAKED=1
   echo "The small-radius re-solve, re-tweaked, produced a solution with a SIP polynomial"
   return 0
  fi
  # A timed-out nested verifier retains its cancellation marker.
  if [ -z "$(find "$RESOLVE_DIR" -name cancel -print)" ];then
   rm -rf "$RESOLVE_DIR"
  fi
  return 1
 fi
 if ! mv -f "$RESOLVE_OUTBASE.wcs" "$RESOLVE_OUTPUT_WCS" ;then
  rm -rf "$RESOLVE_DIR"
  return 1
 fi
 rm -rf "$RESOLVE_DIR"
 echo "The small-radius re-solve produced a structurally valid SIP solution"
 return 0
}

# Repair a wide-field solution whose SIP tweak silently failed (see the guard
# below): the star-list verify re-tweak first, then the small-radius re-solve.
# Sets TAN_ONLY_REPAIR_DESCRIPTION (for the log) and TAN_ONLY_REPAIR_TAG (for
# the VAST004 header card) to the repair that worked.
# $1 - the star list (xyls) the solution was made from
# $2 - solve-field WCS header file holding the TAN-only solution
# $3 - a FITS image carrying that solution
# $4 - name for the output WCS header file (must end with .wcs)
# $5 - optional: "no_resolve" skips the small-radius re-solve
# Returns 0 if $4 was written and carries a SIP polynomial, 1 otherwise.
function repair_tan_only_solution {
 TAN_ONLY_REPAIR_DESCRIPTION=""
 TAN_ONLY_REPAIR_TAG=""
 if [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" = "1" ];then
  echo "Local astrometry repair disabled by VAST_SKIP_LOCAL_ASTROMETRY_REPAIR=1"
  return 1
 fi
 start_astrometry_repair_budget || return 1
 if star_list_verify_retweak "$1" "$2" "$4" ;then
  TAN_ONLY_REPAIR_DESCRIPTION="star-list re-tweak"
  TAN_ONLY_REPAIR_TAG="verify_retweak"
  echo "Local repair succeeded: $TAN_ONLY_REPAIR_DESCRIPTION"
  return 0
 fi
 if [ "$5" = "no_resolve" ];then
  echo "Not repeating the small-radius re-solve, which already failed on this star list"
  return 1
 fi
 if small_radius_hinted_resolve "$1" "$3" "$4" ;then
  if [ "$SMALL_RADIUS_RESOLVE_RETWEAKED" = "1" ];then
   TAN_ONLY_REPAIR_DESCRIPTION="small-radius re-solve and star-list re-tweak"
   TAN_ONLY_REPAIR_TAG="small_radius_resolve_retweak"
  else
   TAN_ONLY_REPAIR_DESCRIPTION="small-radius re-solve"
   TAN_ONLY_REPAIR_TAG="small_radius_resolve"
  fi
  echo "Local repair succeeded: $TAN_ONLY_REPAIR_DESCRIPTION"
  return 0
 fi
 return 1
}

# Install a re-tweaked or repaired wide-field solution in wcs_$BASENAME_FITSFILE,
# then replace it with its unsaturated-star re-tweak if unsaturated_star_retweak()
# accepts that one. The solution as it is goes in first: the optional second
# re-tweak never puts the installation of a solution already found at risk, and
# a failure to install the second one leaves the first one in place.
# $1 - solve-field WCS header file of the solution (must end with .wcs)
# $2 - its VAST004 tag; "_unsaturated" is appended for the unsaturated-star re-tweak
# $3 - the star list without the saturated stars (xyls)
# $4 - the check-star list (x y)
# Returns 0 if a solution was installed, 1 otherwise.
function install_wide_field_solution {
 local WIDE_SOLUTION_WCS="$1"
 local WIDE_SOLUTION_TAG="$2"
 local WIDE_UNSATURATED_WCS="${1%.wcs}_unsaturated.wcs"
 install_astrometry_wcs "$WIDE_SOLUTION_WCS" "$FITSFILE" "wcs_$BASENAME_FITSFILE" "$WIDE_SOLUTION_TAG" || return 1
 if unsaturated_star_retweak "$3" "$4" "$WIDE_SOLUTION_WCS" "$WIDE_UNSATURATED_WCS" ;then
  if install_astrometry_wcs "$WIDE_UNSATURATED_WCS" "$FITSFILE" "wcs_$BASENAME_FITSFILE" "${WIDE_SOLUTION_TAG}_unsaturated" ;then
   echo "Installed the unsaturated-star re-tweak in place of the re-tweak"
  fi
 fi
 rm -f "$WIDE_UNSATURATED_WCS"
 return 0
}

# A factory quality retry can start from valid but inaccurate SIP, not only
# TAN. The factory keeps the original products and measures this candidate
# against UCAC5 before accepting it. Failure here must not fall back to an
# unbounded blind/remote search or silently reuse the old cached image.
# Args: star list, seed WCS image, source image, destination image.
function install_small_radius_retry {
 local RETRY_DIR RETRY_STATUS=1 RETRY_TAG=small_radius_resolve
 local ASTROMETRYNET_LOCAL_OR_REMOTE=local PLATE_SOLVE_SERVER=local
 if [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" = "1" ] || [ "$VAST_SKIP_SMALL_RADIUS_RESOLVE" = "1" ];then
  echo "The requested small-radius retry is disabled"
  return 1
 fi
 start_astrometry_repair_budget || return 1
 RETRY_DIR=$(mktemp -d "out$$_small_radius_retry.XXXXXX") || return 1
 if small_radius_hinted_resolve "$1" "$2" "$RETRY_DIR/candidate.wcs" ;then
  if [ "$SMALL_RADIUS_RESOLVE_RETWEAKED" = "1" ];then
   RETRY_TAG=small_radius_resolve_retweak
  fi
  if install_astrometry_wcs "$RETRY_DIR/candidate.wcs" "$3" "$4" "$RETRY_TAG" ;then
   RETRY_STATUS=0
  fi
 fi
 # A timed-out engine may still need its cancellation marker.
 if [ -z "$(find "$RETRY_DIR" -name cancel -print)" ];then
  rm -rf "$RETRY_DIR"
 fi
 return "$RETRY_STATUS"
}

# Function to check remote server availability and set up remote astrometry
function setup_remote_astrometry {
 echo "Setting up remote astrometry servers..." 1>&2
 
 local HOST_WE_ARE_RUNNING_AT=$(hostname)
 # Determine country code to select server order
 local IDENTIFY_COUNTRY_CODE=""
 if [ -n "$VAST_COUNTRY_CODE" ];then
  IDENTIFY_COUNTRY_CODE="$VAST_COUNTRY_CODE"
 elif [ -x lib/get_country_code.sh ];then
  IDENTIFY_COUNTRY_CODE=$(lib/get_country_code.sh)
 fi
 # NOT local: the main-body retry loop (see "retry with another plate-solve
 # server" below) reads PLATE_SOLVE_SERVERS after this function returns to fall
 # back to the next server. Declaring it local here left that list empty, so a
 # transient failure on the first server aborted plate solving instead of retrying.
 if [ "$IDENTIFY_COUNTRY_CODE" = "RU" ];then
  # Russian users: prefer local server, keep tau.kirx.net as fallback
  PLATE_SOLVE_SERVERS="scan.sai.msu.ru tau.kirx.net"
 else
  PLATE_SOLVE_SERVERS="tau.kirx.net scan.sai.msu.ru"
 fi

 # Check if we are requested to use a specific plate solve server
 if [ -n "$FORCE_PLATE_SOLVE_SERVER" ];then
  if [ "$FORCE_PLATE_SOLVE_SERVER" != "none" ];then
   echo "WARNING: using the user-specified plate solve server $FORCE_PLATE_SOLVE_SERVER" 1>&2
   PLATE_SOLVE_SERVER="$FORCE_PLATE_SOLVE_SERVER"
   PLATE_SOLVE_SERVERS="$PLATE_SOLVE_SERVER"
  fi
 fi

 ###################################################
 echo -n "Checking if we can reach any plate solve servers... " 1>&2
 # Decide on which plate solve server to use
 # first - set the initial list of servers
 for FILE_TO_CHECK in server$$_*.ping_ok ;do
  if [ -f "$FILE_TO_CHECK" ];then
   rm -f "$FILE_TO_CHECK"
  fi
 done
 for i in $PLATE_SOLVE_SERVERS ;do
  # ping to the outside world may be blocked
  if [ "$(uname)" = "Linux" ]; then
   # -W1 is set 1 sec timeout on Linux
   ping -c1 -n "$i" -W1 &>/dev/null && echo "$i" > server$$_"$i".ping_ok &
  else
   # -W1000 is set 1 sec timeout on FreeBSD/MacOS
   ping -c1 -n "$i" -W1000 &>/dev/null && echo "$i" > server$$_"$i".ping_ok &
  fi
  echo -n "$i " 1>&2
 done

 wait
 ### The ping test will not work if we are behind a firewall that doesn't let ping out
 # If no servers could be reached, try to test for this possibility
 ########################################
 for SERVER_PING_OK_FILE in server$$_*.ping_ok ;do
  if [ -f $SERVER_PING_OK_FILE ];then
   # OK we could ping at least one server
   break
  fi
  # If we are still here, that means we are either offline or behind a firewall that doesn't let ping out
  # How many of the candidate servers are not us? The "don't connect to
  # ourselves" test below is a substring match of the local hostname against
  # the server name, which cannot tell "I am running ON tau.kirx.net" from
  # "I am running on a different machine that merely happens to be called
  # tau". The second case is real: this development box has hostname 'tau'
  # while tau.kirx.net is a different host entirely, so the guard silently
  # removed a perfectly good server. When excluding "ourselves" would leave
  # nothing at all to talk to, it is better to try the server than to fail
  # with "no servers could be reached" - talking to ourselves still works,
  # whereas having no server at all does not.
  N_PLATE_SOLVE_SERVERS_THAT_ARE_NOT_US=0
  for i in $PLATE_SOLVE_SERVERS ;do
   if [ -n "$HOST_WE_ARE_RUNNING_AT" ];then
    if echo "$i" | grep -q "$HOST_WE_ARE_RUNNING_AT" ;then
     continue
    fi
   fi
   N_PLATE_SOLVE_SERVERS_THAT_ARE_NOT_US=$((N_PLATE_SOLVE_SERVERS_THAT_ARE_NOT_US + 1))
  done
  for i in $PLATE_SOLVE_SERVERS ;do
   # make sure we'll not remotely connect to ourselves - but only for as long
   # as we still have some other server left to use (see the comment above)
   if [ -n "$HOST_WE_ARE_RUNNING_AT" ] && [ "$N_PLATE_SOLVE_SERVERS_THAT_ARE_NOT_US" -gt 0 ];then
    echo "$i" | grep -q "$HOST_WE_ARE_RUNNING_AT"
    if [ $? -eq 0 ];then
     continue
    fi
   fi
   #
   #curl --max-time 10 --silent http://"$i"/astrometry_engine/files/ | grep -q 'Parent Directory' && echo "$i" > server$$_"$i".ping_ok &
   curl $VAST_CURL_PROXY --max-time 10 --silent http://"$i"/lk/ | grep -q '/cgi-bin/lk/process_lightcurve.py' && echo "$i" > server$$_"$i".ping_ok &
   echo -n "$i " 1>&2
  done
  wait
 done
 ########################################

 cat server$$_*.ping_ok > servers$$.ping_ok 2>/dev/null

 echo "" 1>&2
 echo "The reachable servers are:" 1>&2
 cat servers$$.ping_ok 1>&2

 if [ ! -s servers$$.ping_ok ];then
  echo "ERROR: no servers could be reached" 1>&2
  rm -f server$$_*.ping_ok servers$$.ping_ok 2>/dev/null
  return 1
 fi

 local SERVER
 local -a REACHABLE_SERVERS=()
 while IFS= read -r SERVER ;do
  REACHABLE_SERVERS+=("$SERVER")
 done < servers$$.ping_ok
 # Bash can choose among the reachable servers on both GNU and BSD systems.
 PLATE_SOLVE_SERVER=${REACHABLE_SERVERS[RANDOM % ${#REACHABLE_SERVERS[@]}]}
 PLATE_SOLVE_SERVERS="${REACHABLE_SERVERS[*]}"
 echo "Updated list of available servers: $PLATE_SOLVE_SERVERS" 1>&2

 rm -f server$$_*.ping_ok servers$$.ping_ok

 if [ "$PLATE_SOLVE_SERVER" = "" ];then
  echo "ERROR choosing the plate solve server" 1>&2
  return 1
 else
  echo "We choose the plate solve server $PLATE_SOLVE_SERVER" 1>&2
 fi
 ###################################################

 # Find curl
 CURL=$(command -v curl)
 if [ $? -ne 0 ];then
  echo "ERROR: cannot find curl in PATH" 1>&2
  return 1
 else
  # Set max time for all network communications
  # note that this is ALSO acomplished by the timeout command before curl
  # AND at the server side
  #CURL="$CURL --max-time 299 "
  # --connect-timeout 10, as for the UCAC5 queries to the same servers: the
  # reachability test above can pass for a server whose web port drops every
  # connection (it answered ping), and then each upload waited for the kernel's
  # TCP connect timeout (~135 s, seen on 2026-11-29 with scan.sai.msu.ru from a
  # GitHub Actions runner) before the next plate-solve server was tried.
  # Needed for POST queries to work with cURL
  CURL="$CURL $VAST_CURL_PROXY --connect-timeout 10 --max-time 299 -H 'Expect:'"
 fi 

 return 0
}

########### Main part of the script begins here ###########

VAST_PATH=$(get_vast_path_ends_with_slash_from_this_script_name "$0")

export VAST_PATH
OLDDDIR_TO_CHECK_INPUT_FILE="$PWD"
cd "$VAST_PATH" || exit 1

# Set the correct path to 'timeout'
TIMEOUT_COMMAND=$("$VAST_PATH"lib/find_timeout_command.sh)
export TIMEOUT_COMMAND

# Set by the silently-failed-tweak guard when no repair of a TAN-only local
# solution worked and the frame was escalated to a remote server: the local
# solution set aside meanwhile, and the deadline shared by client repairs.
TAN_ONLY_FALLBACK_IMAGE=""
ASTROMETRY_REPAIR_DEADLINE=""


# Set SExtractor executable
SEXTRACTOR=sex
echo "$PATH" | grep -q "$VAST_PATH"lib/bin/
if [ $? -ne 0 ];then
 export PATH=$PATH:"$VAST_PATH"lib/bin/
fi

# Determine working mode: star identification or image WCS calibration
START_NAME=$(basename $0)
if [ "$START_NAME" = "wcs_image_calibration.sh" ] || [ "$START_NAME" = "wcs_image_nocatalog.sh" ];then
 echo "Entering WCS image calibration mode."
 if [ -z "$1" ]; then
  echo "
Usage: $0 image.fit
 or
       $0 image.fit FIELD_OF_VIEW_IN_ARCMIN"
  exit 1
 fi
 FITSFILE="$1"
 if [ ! -f "$FITSFILE" ];then
  if [ -f "$OLDDDIR_TO_CHECK_INPUT_FILE"/"$FITSFILE" ];then
   FITSFILE="$OLDDDIR_TO_CHECK_INPUT_FILE/$FITSFILE"
  else
   echo "ERROR cannot find the input FITS image $FITSFILE"
   exit 1
  fi
 fi
 APP=6.0 
else
 echo "Entering star identification mode."
 if [ -z "$1" ]; then
  echo "
Usage: $0 outNUMBER.dat
 or
       $0 outNUMBER.dat FIELD_OF_VIEW_IN_ARCMIN"
  exit 1
 fi
 LIGHTCURVEFILE="$1"
 # Check if that file actually exists
 if [ ! -f "$LIGHTCURVEFILE" ];then
  if [ -f "$OLDDDIR_TO_CHECK_INPUT_FILE"/"$LIGHTCURVEFILE" ];then
   LIGHTCURVEFILE="$OLDDDIR_TO_CHECK_INPUT_FILE/$LIGHTCURVEFILE"
  elif [ -f out"$LIGHTCURVEFILE".dat ];then
   # Maybe it was the star number specified on the command line, not the fulll lightcurv filename
   LIGHTCURVEFILE=out"$LIGHTCURVEFILE".dat
  elif [ -f out$(echo "$LIGHTCURVEFILE" | awk '{printf "%05.0f", $1}').dat ];then
   LIGHTCURVEFILE=out$(echo "$LIGHTCURVEFILE" | awk '{printf "%05.0f", $1}').dat
  else
   echo "ERROR: the lightcurve file $LIGHTCURVEFILE does not exist!"
   exit 1
  fi
 fi
 # Get the image name from the lightcurve file (first line, last column)
 echo -ne "reading light curve $LIGHTCURVEFILE - "
 read JD MAG MERR X Y APP FITSFILE REST < $LIGHTCURVEFILE && echo "ok"
 # TRAP!! If we whant to identify a flare, there will be no sence to search for an asteroid on the reference image.
 # Use the first discovery image instead!
 REFERENCE_IMAGE=$(grep "Ref.  image:" "$VAST_PATH"vast_summary.log | awk '{print $6}')
 if [ "$START_NAME" = "identify_transient.sh" ];then
  while read JD MAG MERR X Y APP FITSFILE REST ;do
  if [ "$FITSFILE" != "$REFERENCE_IMAGE" ] ;then 
   break
  fi
  done < "$LIGHTCURVEFILE"
 fi
fi

# Check if FITSFILE variable is set correctly
if [ -z "$FITSFILE" ];then
 echo "ERROR: FITSFILE variable is not set while it is supposed to be set befor reaching this point in the script."
 exit 1
fi

# Check if the image actually exists
if [ ! -f "$FITSFILE" ];then
 echo "ERROR: cannot find the image file $FITSFILE"
 exit 1
fi
# Check if the image file is not empty
if [ ! -s "$FITSFILE" ];then
 echo "ERROR: the input image file $FITSFILE is empty"
 exit 1
fi
###############
# Handle special case - fully calibrated compressed image from NMW archive
#echo $(basename $FITSFILE) | grep 'wcs_fd_' | grep -q '\.fz' || file "$FITSFILE" | grep 'FITS image' | grep 'compress'
# OK here we actually want to trigger funpack only based on the filename patern for fully-calibrated images
echo $(basename $FITSFILE) | grep 'wcs_fd_' | grep -q '\.fz$'
if [ $? -eq 0 ];then
 echo "Handling the special case of a fully calibrated compressed image from NMW archive"
 cp -v "$FITSFILE" $(basename $FITSFILE)
 # -D delete the input file after creating the uncompressed output file
 "$VAST_PATH"/util/funpack -D $(basename $FITSFILE)
 FITSFILE=$(basename $FITSFILE)
 FITSFILE=${FITSFILE/.fz/}
fi
###############
ORIGINAL_FITSFILE="$FITSFILE"
# On-the fly convert the input image if necessary
# This should also uncompress .fz image, but note that the image file name will change 
# (will attempt to rename at the endof the script)
echo "ORIGINAL_FITSFILE=$ORIGINAL_FITSFILE"
echo "FITSFILE before on_the_fly=$FITSFILE"
FITSFILE=$("$VAST_PATH"lib/on_the_fly_symlink_or_convert "$FITSFILE")
echo "FITSFILE after on_the_fly=$FITSFILE"
###############
# Verify that the input file is a valid FITS file
if [ -x "$VAST_PATH"lib/fitsverify ];then
 "$VAST_PATH"lib/fitsverify -q -e "$FITSFILE"
 if [ $? -ne 0 ];then
  echo "WARNING: the input file $FITSFILE seems to be a FITS image that does not fully comply with the FITS standard.
Checking if the filename extension and FITS header look reasonable..."
  ## Exempt from the rule for files that contain at least some correct keywords
  echo "$FITSFILE" | grep  -e ".fits"  -e ".FITS"  -e ".fts" -e ".FTS"  -e ".fit"  -e ".FIT" && "$VAST_PATH"util/listhead "$FITSFILE" | grep -e "SIMPLE  =                    T" -e "TELESCOP= 'Aristarchos'" && "$VAST_PATH"util/listhead "$FITSFILE" | grep -e "NAXIS   =                    2"  -e "NAXIS3  =                    1" -e "TELESCOP= 'Aristarchos'"
  if [ $? -eq 0 ];then
   echo "OK, let's assume this is a valid FITS file"
  else
   echo "ERROR: the input image file $FITSFILE did not pass verification as a valid FITS file"
   exit 1
  fi
 fi
else
 echo "WARNING: ${VAST_PATH}lib/fitsverify is not an executable file! Skipping FITS format checks."
fi # else if [ -x "$VAST_PATH"lib/fitsverify ];then

###
# conversion/uncompression may change FITSFILE
BASENAME_FITSFILE=$(basename "$FITSFILE")
#BASENAME_ORIGINAL_FITSFILE=$(basename "$ORIGINAL_FITSFILE")
###

# Supposedly FITSFILE should have been uncompressed at this point even if it was compressed originally

# Test if the original image is already a calibrated one
# (Test by checking the file name)
TEST_SUBSTRING="$BASENAME_FITSFILE"
TEST_SUBSTRING="${TEST_SUBSTRING:0:4}"
if [ "$TEST_SUBSTRING" = "wcs_" ];then
 echo "Special case: the file name suggests the file has already been plate-solved with VaST"
 cp -v "$FITSFILE" .
 WCS_IMAGE_NAME="$BASENAME_FITSFILE"
 # A marker left behind by an earlier run must never be taken for this run's decision
 rm -f "$WCS_IMAGE_NAME".blindly_trusted_wcs
else
 WCS_IMAGE_NAME=wcs_"$BASENAME_FITSFILE"
 WCS_IMAGE_NAME="${WCS_IMAGE_NAME/.fz/}"
 rm -f "$WCS_IMAGE_NAME".blindly_trusted_wcs
 # Test if the original image has a WCS header and we should just blindly trust it
 check_if_we_know_the_telescope_and_can_blindly_trust_wcs_from_the_image "$FITSFILE"
 if [ $? -eq 1 ];then
  echo "It's a known telescope with plate solutions that are supposed to be good."
  if echo "$FITSFILE" | grep -q '\.fz$' ; then
   echo "The input image $FITSFILE is apcked and has a WCS header - will unpack it and blindly trust the solution is good..."
   "$VAST_PATH"util/funpack -O "$WCS_IMAGE_NAME" "$FITSFILE" || exit 1
  else
   echo "The input image $FITSFILE has a WCS header - will blindly trust it is good..."
   cp -v "$FITSFILE" "$WCS_IMAGE_NAME"
  fi
  # Record the decision for util/solve_plate_with_UCAC5, which reads this
  # marker and leaves the trusted solution alone instead of refitting it.
  # Under normal operation a trusted WCS is kept as it is; a refit has to be
  # asked for explicitly with VAST_FORCE_SIP_REFIT=1 (which is what
  # util/solve_plate_with_best_sip_order.sh does). The marker is removed by
  # util/clean_data.sh together with the other wcs_* files.
  echo "${TRUSTED_WCS_ORIGIN:-trusted}" > "$WCS_IMAGE_NAME".blindly_trusted_wcs
  echo "This WCS solution (${TRUSTED_WCS_ORIGIN:-trusted}) will be kept as is, not refit by util/solve_plate_with_UCAC5"
 else
  echo "It's not one of the telescopes that are know to produce images with good WCS solutions - will try to re-solve!"
 fi
fi

echo "FITSFILE after on_the_fly=$FITSFILE"
echo "WCS_IMAGE_NAME=$WCS_IMAGE_NAME"

SEXTRACTOR_CATALOG_NAME="$WCS_IMAGE_NAME".wcscat

# Check if vast_summary.log file is present
if [ ! -f "$VAST_PATH"vast_summary.log ];then
 echo "vast_summary.log not found! Creating a fake one..."
 # Note, we set default.sex.PHOTO instead of default.sex file because the situation when we have
 # a dataset reduced with an old version of vast which does not write the log file is more likely
 # to occur with photographic data
 #echo "SExtractor parameter file: default.sex.PHOTO " > vast_summary.log 
 # No, this was stupid! The data loading script will make sure the proper default.sex file is in the directory!
 echo "SExtractor parameter file: default.sex " > "$VAST_PATH"vast_summary.log 
fi


# Parse the command line arguments
if [ -z "$2" ];then 
 echo "Field of view for the image $FITSFILE was not set. Trying to guess..."
 FIELD_OF_VIEW_ARCMIN=$("$VAST_PATH"lib/try_to_guess_image_fov "$FITSFILE" 2>/dev/null)
 if [ -n "$FIELD_OF_VIEW_ARCMIN" ];then
  echo "The guess is $FIELD_OF_VIEW_ARCMIN arcmin."
 fi
  
else
 #FIELD_OF_VIEW_ARCMIN="$2"
 # Take maximum of 5 characters, just to be safe
 FIELD_OF_VIEW_ARCMIN="${2:0:5}"
fi

#### Check if FIELD_OF_VIEW_ARCMIN is reasonable ####
if [ -n "$FIELD_OF_VIEW_ARCMIN" ];then

 # Make sure there are no white spaces in FIELD_OF_VIEW_ARCMIN
 FIELD_OF_VIEW_ARCMIN="${FIELD_OF_VIEW_ARCMIN// /}"
 
 # Make sure there is no trailing decimal point before the format check
 FIELD_OF_VIEW_ARCMIN=$(echo "$FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.0f", $1}')

 echo "$FIELD_OF_VIEW_ARCMIN" | awk '/^[0-9]*\.?[0-9]+$/ {exit !($1 > 0)}; {exit 1}'
 if [ $? -ne 0 ]; then
  echo "ERROR in $0: FIELD_OF_VIEW_ARCMIN=#$FIELD_OF_VIEW_ARCMIN# must be a positive number" >&2
  exit 1
 fi

 echo "$FIELD_OF_VIEW_ARCMIN" | awk '{exit !($1 > 0.0 && $1 < 21600)}'
 if [ $? -ne 0 ]; then
  echo "ERROR in $0: the supplied field-of-view guess ($FIELD_OF_VIEW_ARCMIN arcmin) seems totally unreasonable!"
  exit 1
 fi

 # Check if it's hopelessly small
 #TEST=`echo "$FIELD_OF_VIEW_ARCMIN<1.0"| awk -F'<' '{if ( $1 < $2 ) print 1 ;else print 0 }'`
 #if [ $TEST -eq 1 ];then
 echo "$FIELD_OF_VIEW_ARCMIN<1.0" | awk -F'<' '{exit !($1 < $2)}'
 if [ $? -eq 0 ]; then
  # If we know FIELD_OF_VIEW_ARCMIN is so small we have no hope to blindly solve it 
  # - try to rely on WCS information that may be already inserted in the image
  if [ ! -f $WCS_IMAGE_NAME ];then
   echo $SEXTRACTOR -c $(grep "SExtractor parameter file:" "$VAST_PATH"vast_summary.log |awk '{print $4}') -PARAMETERS_NAME "$VAST_PATH"wcs.param -CATALOG_NAME $SEXTRACTOR_CATALOG_NAME -PHOT_APERTURES $("$VAST_PATH"lib/autodetect_aperture_main $FITSFILE 2>/dev/null) $("$VAST_PATH"lib/guess_saturation_limit_main $FITSFILE 2>/dev/null)  $FITSFILE 
   $SEXTRACTOR -c "$VAST_PATH"$(grep "SExtractor parameter file:" "$VAST_PATH"vast_summary.log |awk '{print $4}') -PARAMETERS_NAME "$VAST_PATH"wcs.param -CATALOG_NAME $SEXTRACTOR_CATALOG_NAME -PHOT_APERTURES $("$VAST_PATH"lib/autodetect_aperture_main $FITSFILE 2>/dev/null) $("$VAST_PATH"lib/guess_saturation_limit_main $FITSFILE 2>/dev/null)  $FITSFILE && echo "Using WCS information from the original image" 1>&2 && cp $FITSFILE $WCS_IMAGE_NAME
   "$VAST_PATH"lib/correct_sextractor_wcs_catalog_using_xy2sky.sh "$WCS_IMAGE_NAME" "$SEXTRACTOR_CATALOG_NAME"
  fi
 fi # if [ $TEST -eq 1 ];then
fi

# Set the default filed-of-view guess value if it was not set
if [ -z "$FIELD_OF_VIEW_ARCMIN" ];then
 echo "ERROR guessing the field of view, assuming the default value"
 FIELD_OF_VIEW_ARCMIN=40
fi

#### ####

# Now the interesting part...

if [ -n "$VAST_ASTROMETRY_SMALL_RADIUS_SEED" ] && [ -e "$WCS_IMAGE_NAME" ];then
 echo "ERROR: a requested small-radius retry needs the previous WCS set aside by its caller"
 exit 1
fi

if [ ! -s "$WCS_IMAGE_NAME" ];then
 # Handle the situation where the file exist but is empty
 if [ -f "$WCS_IMAGE_NAME" ];then
  rm -f "$WCS_IMAGE_NAME"
 fi
 #
 echo -n "No image with WCS calibration found for $FITSFILE .... "
 
 # Only NOW determine the astrometry method - when we actually need plate solving
 determine_astrometry_method
 
 #IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions $FITSFILE | awk '{print "width="$2" -F hight="$4}')
 # The stuff below seems to work fine
 CATALOG_NAME=$("$VAST_PATH"lib/fits2cat $FITSFILE)
 if [ -f "$CATALOG_NAME".apphot ];then
  CATALOG_NAME="$CATALOG_NAME".apphot
 fi
 # The unsaturated star list and the check-star list are for
 # unsaturated_star_retweak(), written only when that step is enabled; the main
 # list out$$.xyls is the same without them.
 UNSATURATED_STAR_LISTS=()
 if [ "$VAST_SKIP_UNSATURATED_RETWEAK" != "1" ] && [ "$VAST_SKIP_VERIFY_RETWEAK" != "1" ] && [ "$VAST_SKIP_IMAGE_BASED_RETWEAK" != "1" ] && [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" != "1" ];then
  UNSATURATED_STAR_LISTS=(out$$_unsaturated.xyls out$$_check_stars.txt)
 fi
 "$VAST_PATH"lib/make_outxyls_for_astrometric_calibration "$CATALOG_NAME" out$$.xyls $("$VAST_PATH"lib/astrometry/get_image_dimentions $FITSFILE | awk '{print $2" "$4}') "${UNSATURATED_STAR_LISTS[@]}"
 if [ $? -ne 0 ];then
  echo "ERROR running $VAST_PATH""lib/make_outxyls_for_astrometric_calibration!"
  exit 1
 fi
 if [ ! -f out$$.xyls ];then
  echo "ERROR: out$$.xyls not found!"
  exit 1
 fi
 echo " 
This service uses tools provided by Astrometry.net.
For more information visit http://astrometry.net/ 
"

# Print the small FoV warning only if the guessed FoV is actually small
TEST=$(echo "$FIELD_OF_VIEW_ARCMIN" | awk '{if ( $1 < 20 ) print 1 ;else print 0 }')
if [ $TEST -eq 1 ];then
 echo "Please note, the automatic identification usually works fine with a large field 
of view (say, >40 arcmin). If the images are smaller than 20', the automatic 
field identification have good chances to fail. Sorry... :(
"
fi

 # Explicit quality-retry mode: one bounded local attempt, with no blind
 # solving or remote escalation. The normal catalog-generation path below
 # still runs so UCAC5 can independently judge the resulting candidate.
 if [ -n "$VAST_ASTROMETRY_SMALL_RADIUS_SEED" ];then
  if install_small_radius_retry out$$.xyls "$VAST_ASTROMETRY_SMALL_RADIUS_SEED" "$FITSFILE" "$WCS_IMAGE_NAME" ;then
   ERROR_STATUS=0
  else
   rm -f out$$.xyls out$$_unsaturated.xyls out$$_check_stars.txt
   echo "ERROR: the requested small-radius quality retry failed"
   exit 1
  fi
 else
 # Try to solve the image with a range of trial FIELD_OF_VIEW_ARCMINs

 #for TRIAL_FIELD_OF_VIEW_ARCMIN in $FIELD_OF_VIEW_ARCMIN `echo "$FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.1f",3*$1}'` `echo "$FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.1f",$1*3/4}'` ;do
 for TRIAL_FIELD_OF_VIEW_ARCMIN in $FIELD_OF_VIEW_ARCMIN $(echo "$FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.1f",3*$1}') $(echo "$FIELD_OF_VIEW_ARCMIN" | awk '{if ( $1 < 60 ) printf "%.1f",$1*3/4; else printf "%.1f",0.5*$1}') ;do
 
 echo "######### Trying to solve plate assuming $TRIAL_FIELD_OF_VIEW_ARCMIN' field of view #########
 $FITSFILE"

 ############################################################################
 # Local plate-solving software
 if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" = "local" ];then
  
  echo "Using the local copy of Astrometry.net code"
  
  IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions $FITSFILE)
  # "0.9*$TRIAL_FIELD_OF_VIEW_ARCMIN matches the remote server parameters
  SCALE_LOW=$(echo "$TRIAL_FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.1f",0.9*$1}')
  # Yes, works fine with 1.2*$TRIAL_FIELD_OF_VIEW_ARCMIN but does not work with 1.0*$TRIAL_FIELD_OF_VIEW_ARCMIN
  SCALE_HIGH=$(echo "$TRIAL_FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.1f",5.0*$1}')
  #
  echo "IMAGE_SIZE=$IMAGE_SIZE   SCALE_LOW=$SCALE_LOW SCALE_HIGH=$SCALE_HIGH"
  #
  echo "Using solve-field binary"
  command -v solve-field
  #
  # Blind solve
  # old parameters - they work
  #`"$VAST_PATH"lib/find_timeout_command.sh` 600 solve-field --objs 1000 --depth 10,20,30,40,50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH out$$.xyls
  # VAST_REUSE_ITER1_WCS: path to a saved iteration-1 (blind solve) WCS of
  # THIS SAME star list from a previous run. The blind quad-match solve is
  # deterministic for a given star list and does not depend on
  # VAST_TWEAK_ORDER, so callers that solve the same image several times
  # with different tweak orders (util/solve_plate_with_best_sip_order.sh)
  # can skip re-running it. The companion VAST_SAVE_ITER1_WCS knob below
  # saves the file this one consumes. The caller is responsible for only
  # reusing a WCS that belongs to the same image.
  if [ -n "$VAST_REUSE_ITER1_WCS" ] && [ -s "$VAST_REUSE_ITER1_WCS" ];then
   echo "Reusing the saved iteration-1 WCS $VAST_REUSE_ITER1_WCS (skipping the blind solve)"
   cp "$VAST_REUSE_ITER1_WCS" out$$.wcs && touch out$$.solved
  else
   $TIMEOUT_COMMAND 900 solve-field  --crpix-center --uniformize 0  --objs 1000 --depth 10,20,30-50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH  out$$.xyls
  fi
  #$TIMEOUT_COMMAND 900 solve-field  --crpix-center --uniformize 0  --objs 1000 --depth 10,20,30-50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH out$$.xyls
  # the command below sometimes fails on STL images, so we try the above version that works at scab and also set SCALE_HIGH
  #$TIMEOUT_COMMAND 900 solve-field  --objs 1000 --depth 10,20,30-50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH out$$.xyls
  # the above 30-50 parameter is to handle the situation when there are many saturated stars that bleed out so their position cannot be determined well
  #$TIMEOUT_COMMAND 900 solve-field  --objs 1000 --depth 10,20,30  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH out$$.xyls
  # has to be 900, otherwise cannot solve ../individual_images_test/J20210770+2914093-1MHz-76mcs-PreampX4-0001B.fit resulting in test error SAIRC600B000
  #$TIMEOUT_COMMAND 600 solve-field  --objs 1000 --depth 1-10,11-20,21-30  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH out$$.xyls
  #$TIMEOUT_COMMAND 600 solve-field --objs 1000 --depth 10,20,30,40,50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER $IMAGE_SIZE --scale-units arcminwidth --scale-low $SCALE_LOW --scale-high $SCALE_HIGH out$$.xyls
  #
  # The if below doesn't work, dont know why
  #if [ $? -ge 130 ];then
  # # Exit if solve-field was killed by user
  # exit 1
  #fi
  if [ $? -ne 0 ];then
   echo "ERROR running solve-field locally. Retrying with a remote plate-solve server."
   ASTROMETRYNET_LOCAL_OR_REMOTE="remote"
   # need the awk post-processing for curl request to work
   IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions $FITSFILE | awk '{print "width="$2" -F hight="$4}')
  else
   # solve-field didn't crash
   if [ ! -f out$$.solved ];then
    echo "The field could not be sloved :("
    continue
    #exit 1
   fi
   if [ -s out$$.wcs ];then
    # Save the iteration-1 WCS for reuse by subsequent same-image solves
    # (see the VAST_REUSE_ITER1_WCS comment above)
    if [ -n "$VAST_SAVE_ITER1_WCS" ];then
     cp out$$.wcs "$VAST_SAVE_ITER1_WCS"
    fi
    PLATE_SOLVE_SERVER="${PLATE_SOLVE_SERVER:-local}"
    if ! install_astrometry_wcs out$$.wcs "$FITSFILE" "wcs_$BASENAME_FITSFILE" iteration01 ;then
     echo "ERROR: cannot install the first local WCS for $FITSFILE"
     exit 1
    fi
    ERROR_STATUS=0
    #
    # clean up
    #rm -f "$BASENAME_FITSFILE" out$$.wcs out$$.axy out$$.corr out$$.match out$$.rdls out$$.solved out$$.xyls out$$-indx.xyls
    # The original input is read only; each installation makes its own copy.
    rm -f out$$.wcs out$$.axy out$$.corr out$$.match out$$.rdls out$$.solved out$$-indx.xyls
    ############
    # Attempt the second iteration with restricted parameters
    RADECCOMMAND=$("$VAST_PATH"util/fov_of_wcs_calibrated_image.sh wcs_"$BASENAME_FITSFILE" | grep 'Image center:' | awk '{print "--ra "$3" --dec "$4}')
    FOV_MAJORAXIS_DEG=$("$VAST_PATH"util/fov_of_wcs_calibrated_image.sh wcs_"$BASENAME_FITSFILE" | grep 'Image size:' | awk '{print $3}' | sed "s:'::g" | sed "s:x: :g"  | awk '{if ( $1 < $2 ) print $2/60 ;else print $1/60 }')
    IMAGE_SCALE_ARCSECPIX=$("$VAST_PATH"util/fov_of_wcs_calibrated_image.sh wcs_"$BASENAME_FITSFILE" | grep 'Image scale:' | awk '{print $3}' | awk -F '"' '{print $1}')
    IMAGE_SCALE_ARCSECPIX_LOW=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{printf "%f",0.95*$1}')
    IMAGE_SCALE_ARCSECPIX_HIGH=$(echo "$IMAGE_SCALE_ARCSECPIX" | awk '{printf "%f",1.05*$1}')
    # We need to add an additional parameter '--uniformize 0' for the newer version of Astrometry.net code
    # --uniformize <int> select sources uniformly using roughly this many boxes (0=disable; default 10)
    # as the quality of the solution degrades for wide-field images when this feature is enabled.
    # Test case: ../NMW-STL__plate_solve_failure_test/second_epoch_images/025_2023-8-20_20-51-4_003.fts
    # '--quad-size-max <fraction>' restricts solve-field to quads spanning at most this fraction of image size.
    # For wide-field distorted images this can keep the matching quad inside a less-distorted region.
    # Earlier we used 0.25 here, but for ~16 deg fields with sparse index files (e.g. NMW-TexasTech QHY600M)
    # 0.25 forced all matched stars into a single corner of the frame: too few/clustered points for the
    # tweak step to fit a SIP polynomial, so solve-field silently fell back to a TAN-only WCS with
    # CRPIX placed at the matched-quad centroid (off image center, despite --crpix-center). The resulting
    # WCS was accurate near that corner and degraded badly toward the opposite corner (RMS ~145" across
    # the field, MAX ~350"). 0.5 is loose enough to allow well-distributed matches and recover SIP, while
    # still excluding very large quads that the original 0.25 was meant to avoid.
    QUAD_SIZE_MAX_OPTION=""
    TEST=$(echo "$FOV_MAJORAXIS_DEG" | awk '{if ( $1 > 10.0 ) print 1 ;else print 0 }')
    if [ $TEST -eq 1 ];then
     #QUAD_SIZE_MAX_OPTION="--quad-size-max 0.25"
     QUAD_SIZE_MAX_OPTION="--quad-size-max 0.5 --uniformize 0"
    fi
    #RADECCOMMAND="$QUAD_SIZE_MAX_OPTION --crpix-center --uniformize 0 $RADECCOMMAND --radius $FOV_MAJORAXIS_DEG --scale-low $IMAGE_SCALE_ARCSECPIX_LOW --scale-high $IMAGE_SCALE_ARCSECPIX_HIGH --scale-units arcsecperpix"
    RADECCOMMAND="$QUAD_SIZE_MAX_OPTION --crpix-center $RADECCOMMAND --radius $FOV_MAJORAXIS_DEG --scale-low $IMAGE_SCALE_ARCSECPIX_LOW --scale-high $IMAGE_SCALE_ARCSECPIX_HIGH --scale-units arcsecperpix"
    #`"$VAST_PATH"lib/find_timeout_command.sh` 600 solve-field out$$.xyls $IMAGE_SIZE $RADECCOMMAND --objs 10000 --depth 10,20,30,40,50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER
    #$TIMEOUT_COMMAND 600 solve-field out$$.xyls $IMAGE_SIZE $RADECCOMMAND --objs 10000 --depth 10,20,30,40,50  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER
    # --tweak-order 3 lets solve-field fit a 3rd-order SIP polynomial during this starlist solve.
    # Historically this was deemed "unreliable" with starlists, but that was observed together with the
    # too-restrictive --quad-size-max 0.25 above (which caused the fit to be derived from clustered
    # corner stars). With --quad-size-max 0.5 the matches are well-distributed and order-3 SIP fits
    # cleanly, matching what the reference-image pipeline produces and bringing per-pixel residuals
    # against the reference WCS down to ~25-30".
    $TIMEOUT_COMMAND 600 solve-field out$$.xyls $IMAGE_SIZE $RADECCOMMAND --objs 10000 --depth 100  --overwrite --no-plots --x-column X_IMAGE --y-column Y_IMAGE --sort-column FLUX_APER --tweak-order "$VAST_TWEAK_ORDER"
    SECOND_SOLVE_STATUS=$?
    if [ "$SECOND_SOLVE_STATUS" -ge 130 ];then
     echo "Second local solve interrupted; stopping with the first-pass image preserved"
     exit "$SECOND_SOLVE_STATUS"
    fi
    if [ "$SECOND_SOLVE_STATUS" -eq 0 ] && [ -s out$$.solved ] && astrometry_wcs_is_valid out$$.wcs && install_astrometry_wcs out$$.wcs "$FITSFILE" "wcs_$BASENAME_FITSFILE" iteration02 ;then
     ERROR_STATUS=0
    else
     # The first pass remains a validated working solution. Send it through
     # the same repair/fallback policy instead of leaving a failed job with
     # an apparently successful first-pass image on disk.
     echo "WARNING: second local solve or WCS installation failed (solver status $SECOND_SOLVE_STATUS); using the first-pass solution"
     if ! astrometry_wcs_is_valid "wcs_$BASENAME_FITSFILE" || ! cp "wcs_$BASENAME_FITSFILE" out$$.wcs ;then
      echo "ERROR: cannot retain the first-pass WCS"
      exit 1
     fi
     ERROR_STATUS=0
    fi
    # Re-tweak a wide-field solution against ALL the index files with the
    # star list (see star_list_verify_retweak() for why). The hinted pass
    # above fits the SIP polynomial with the stars of the one index that held
    # the matching quad, often a coarse one: 4-17 arcsec median errors on
    # 16 deg TTU and STL frames, 0.7-1.7 arcsec after this re-tweak.
    # Until 2026-12 this step ran solve-field on the FITS image instead (with
    # Astrometry.net's own source extraction); the star list does as well or
    # better, in seconds instead of up to 120 s.
    # Only a solution that already has a SIP polynomial is re-tweaked here,
    # and only a result of the verification itself is accepted
    # ("verified_only"): a TAN-only solution is left to the
    # silently-failed-tweak guard below, whose repair keeps its own rescue
    # policy, and a failed re-tweak keeps the solution installed above.
    # VAST_SKIP_VERIFY_RETWEAK=1 (or its old name VAST_SKIP_IMAGE_BASED_RETWEAK=1,
    # which util/solve_plate_with_UCAC5 sets for its own blind solves) skips
    # this step; VAST_SKIP_LOCAL_ASTROMETRY_REPAIR=1 skips it too.
    if [ -s "wcs_$BASENAME_FITSFILE" ];then
     TEST=$(echo "$FOV_MAJORAXIS_DEG" | awk '{if ( $1 > 5.0 ) print 1 ;else print 0 }')
     if [ "$VAST_SKIP_VERIFY_RETWEAK" = "1" ] || [ "$VAST_SKIP_IMAGE_BASED_RETWEAK" = "1" ] || [ "$VAST_SKIP_LOCAL_ASTROMETRY_REPAIR" = "1" ];then
      TEST=0
     fi
     if [ "$TEST" -eq 1 ] && [ "$("$VAST_PATH"util/listhead out$$.wcs 2>/dev/null | grep -c '^A_ORDER')" -eq 0 ];then
      TEST=0
     fi
     if [ "$TEST" -eq 1 ];then
      # install_wide_field_solution() also tries the unsaturated-star
      # re-tweak, see unsaturated_star_retweak()
      if start_astrometry_repair_budget && star_list_verify_retweak out$$.xyls out$$.wcs out$$_verify.wcs verified_only && install_wide_field_solution out$$_verify.wcs verify_retweak out$$_unsaturated.xyls out$$_check_stars.txt ;then
       echo "Installed the star-list re-tweak of the wide-field solution"
      else
       echo "Keeping the wide-field solution without the star-list re-tweak"
      fi
      rm -f out$$_verify.wcs
     fi
    fi
    # Silently-failed-tweak guard: when solve-field matches only a marginal
    # quad (few verified index stars clustered in one spot), the SIP tweak
    # of the requested --tweak-order quietly fails and the solution stays a
    # rigid TAN anchored at the matched quad - accurate there, but off by
    # tens of arcseconds across the rest of a wide field. Catalog matching
    # against such a solution is dominated by spurious pairs in the bad
    # region, so the downstream UCAC5-based refit normally refuses it (its
    # rescue path, see src/solve_plate_with_UCAC5.c, is the last resort).
    # A missing SIP polynomial in the final header is the telltale sign.
    # Only wide fields are affected (narrow-field TAN-only solutions are
    # fine), so reuse the same >5 deg threshold as the verify re-tweak
    # above. The cure is the star-list verify re-tweak, see
    # star_list_verify_retweak(), and if that fails the small-radius
    # re-solve, see small_radius_hinted_resolve(); only if both fail is the
    # solution discarded in favour of a remote plate-solve server - which,
    # running the same solve-field on the same star list, may well return the
    # same TAN-only solution, so the remote result is checked the same way below.
    # Test cases: NMW-TexasTech Cas-04-Q2b1x1 frames of 2026-08-24,
    # 2026-08-27 and 2026-09-30 (the last one is in test_vast.sh; the
    # re-tweak repairs it), Her-09-Q1b1x1 frames of 2026-10-06 and 2026-10-08
    # (the re-tweak fails, the small-radius re-solve repairs them).
    TEST=$(echo "$FOV_MAJORAXIS_DEG" | awk '{if ( $1 > 5.0 ) print 1 ;else print 0 }')
    if [ $TEST -eq 1 ] && [ -s wcs_"$BASENAME_FITSFILE" ];then
     if [ "$("$VAST_PATH"util/listhead wcs_"$BASENAME_FITSFILE" 2>/dev/null | grep -c '^A_ORDER')" -eq 0 ];then
      echo "WARNING: the local solve-field solution for $BASENAME_FITSFILE carries no SIP distortion terms while --tweak-order $VAST_TWEAK_ORDER was requested: the tweak silently failed on a marginal quad match and the TAN-only solution is unreliable away from the matched quad."
      if repair_tan_only_solution out$$.xyls out$$.wcs "wcs_$BASENAME_FITSFILE" out$$_verify.wcs && install_wide_field_solution out$$_verify.wcs "$TAN_ONLY_REPAIR_TAG" out$$_unsaturated.xyls out$$_check_stars.txt ;then
       rm -f out$$_verify.wcs
      else
       echo "No repair of the TAN-only solution of $BASENAME_FITSFILE succeeded (see above)"
       # Keep a checked fallback until a remote solution is installed. A
       # failed move leaves this image in place for downstream UCAC5 rescue.
       if mv -f "wcs_$BASENAME_FITSFILE" "out$$_tan_only_wcs.fits" ;then
        TAN_ONLY_FALLBACK_IMAGE="out$$_tan_only_wcs.fits"
       else
        echo "WARNING: cannot set aside the TAN-only solution; keeping it for UCAC5 rescue"
       fi
       rm -f out$$_verify.wcs
      fi
      if [ ! -s wcs_"$BASENAME_FITSFILE" ];then
       echo "Discarding the TAN-only solution and retrying with a remote plate-solve server."
       rm -f wcs_"$BASENAME_FITSFILE"
       ASTROMETRYNET_LOCAL_OR_REMOTE="remote"
       # need the awk post-processing for curl request to work
       IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions $FITSFILE | awk '{print "width="$2" -F hight="$4}')
      fi
     fi
    fi
    # clean up
    rm -f out$$.wcs out$$.axy out$$.corr out$$.match out$$.rdls out$$.solved out$$-indx.xyls
    # Keep the star list out$$.xyls when the silently-failed-tweak guard
    # above escalated to a remote plate-solve server - the remote solve
    # below uploads exactly this file
    if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" != "remote" ];then
     rm -f out$$.xyls out$$_unsaturated.xyls out$$_check_stars.txt
    fi
   else
    if [ -f out$$.wcs ];then
     echo "ERROR: out$$.wcs is empty"
    else
     echo "ERROR: cannot find out$$.wcs "
    fi
    ERROR_STATUS=2
   fi
   # Clean-up
   rm -f out$$.axy
   # Keep the star list for the remote solve when the silently-failed-tweak
   # guard escalated (see above)
   if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" != "remote" ];then
    rm -f out$$.xyls out$$_unsaturated.xyls out$$_check_stars.txt
   fi
   # end of clean-up
  fi # solve-field didn't crash
 fi # if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" = "local" ];then
 ############################################################################
 
 if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" = "remote" ];then
 
  echo "Local astrometry not available or failed, trying remote servers..."
  
  # NOW we check for remote server availability - only when we actually need remote servers
  if ! setup_remote_astrometry; then
   echo "ERROR: Cannot reach any remote plate solve servers"
   ERROR_STATUS=2
   break
  fi
  ERROR_STATUS=0
 
  echo "Using the remote server with Astrometry.net code"
 
  # Web-based processing
  while true ;do
   #################### Check if we want to retry with another server ####################
   if [ $ERROR_STATUS -eq 2 ];then
    echo "Will retry with another plate-solve server"
    # Remove the current server from the list
    PLATE_SOLVE_SERVERS=${PLATE_SOLVE_SERVERS//$PLATE_SOLVE_SERVER/}
    # Pick the next server in line
    PLATE_SOLVE_SERVER=$(echo $PLATE_SOLVE_SERVERS | awk '{print $1}')
    # break if there are no more servers left
    if [ "$PLATE_SOLVE_SERVER" = "" ];then
     echo "No more plate-solve servers left"
     break
    fi
   fi
   #################### Start of single-server communication ####################
   echo "Plate solve server: $PLATE_SOLVE_SERVER" 1>&2
   echo -e "Submitting the plates solving job to the server \033[01;34m $PLATE_SOLVE_SERVER \033[00m"
   echo -e "This may take \033[01;31mup to a few minutes\033[00m..."
   if [ ! -f out$$.xyls ];then
    echo "ERROR: the file out$$.xyls is lost somewhere on the way!"
    exit 1
   fi
   
   # Moved here as IMAGE_SIZE without awk postprocessing is defined and used above
   IMAGE_SIZE=$("$VAST_PATH"lib/astrometry/get_image_dimentions $FITSFILE | awk '{print "width="$2" -F hight="$4}')
   
   echo "Plate solving parameters: -F fov=$TRIAL_FIELD_OF_VIEW_ARCMIN -F $IMAGE_SIZE http://$PLATE_SOLVE_SERVER/cgi-bin/process_file/process_sextractor_list.py"
   
   # Note that the timeout is also enforced at the server side
   $TIMEOUT_COMMAND 600 $CURL -F file=@out$$.xyls -F submit="Upload Image" -F fov=$TRIAL_FIELD_OF_VIEW_ARCMIN -F $IMAGE_SIZE "http://$PLATE_SOLVE_SERVER/cgi-bin/process_file/process_sextractor_list.py" --user vast48:khyzbaojMhztNkWd > server_reply$$.html
   CURL_EXIT_CODE=$?
   cp -v out$$.xyls out$$_remote_debug.xyls
   echo "$CURL -F file=@out$$_remote_debug.xyls -F submit='Upload Image' -F fov=$TRIAL_FIELD_OF_VIEW_ARCMIN -F $IMAGE_SIZE \"http://$PLATE_SOLVE_SERVER/cgi-bin/process_file/process_sextractor_list.py\" --user vast48:khyzbaojMhztNkWd > server_reply$$.html" > out$$_remote_debug.txt
   # A reminder from 'man timout':
   # If the command times out, and --preserve-status is not set, then exit with status 124.
   # Otherwise, exit with  the  status of  COMMAND.
   if [ $CURL_EXIT_CODE -eq 124 ];then
    # the command has timed out 
    # actually, the course of actions is exactly the same as with any other error
    echo "Communication with the plate solve server  $PLATE_SOLVE_SERVER  has timed out!"
    ERROR_STATUS=2
    continue
   fi
   if [ $CURL_EXIT_CODE -ne 0 ];then
    # something else went wrong
    echo "WARNING: uploading the star list to the server $PLATE_SOLVE_SERVER failed - trying the next plate-solve server"
    echo "The failed command (see out$$_remote_debug.txt): "
    cat out$$_remote_debug.txt
    ERROR_STATUS=2
    continue
   fi
   if [ ! -s server_reply$$.html ];then
    echo "WARNING: the reply of the plate-solve server $PLATE_SOLVE_SERVER is empty - trying the next plate-solve server"
    ERROR_STATUS=2
    continue
   fi
   if grep -q -e  '404 Not Found' -e '500 Internal Server Error' server_reply$$.html ;then
    # A failure of one server is a WARNING: the next server may solve the field, and every
    # ERROR line marks the field as failed on the unmw summary page. The reply is shown made
    # safe for the HTML log it may end up in (no tags: an error page would add a second
    # </body></html> to the transient report; no 'ERROR'), as for the WCS header below.
    echo "WARNING: plate-solve server $PLATE_SOLVE_SERVER reports an error - trying the next plate-solve server"
    echo "#### Server reply listing ####"
    head -c 1000 server_reply$$.html | tr -c '\040-\176\n' ' ' | sed -e 's/</[/g' -e 's/>/]/g' -e 's/ERROR/Error/g'
    echo
    echo "##############################"
    ERROR_STATUS=2
    continue    
   fi
   EXPECTED_WCS_HEAD_URL=$(grep WCS_HEADER_FILE= server_reply$$.html | awk '{print $2}')
   if [ "$EXPECTED_WCS_HEAD_URL" = "" ];then
    echo "WARNING: cannot parse the reply of the plate-solve server $PLATE_SOLVE_SERVER to get the 'WCS_HEADER_FILE=' line - trying the next plate-solve server"
    echo "#### Server reply listing ####"
    head -c 1000 server_reply$$.html | tr -c '\040-\176\n' ' ' | sed -e 's/</[/g' -e 's/>/]/g' -e 's/ERROR/Error/g'
    echo
    echo "##############################"
    ERROR_STATUS=2
    continue
   fi
   echo "#### Plate solution log ####"
   SOLVE_PROGRAM_LOG_URL=${EXPECTED_WCS_HEAD_URL//out.wcs/program.log}
   if ! SOLVE_PROGRAM_LOG=$($TIMEOUT_COMMAND 300 $CURL "$SOLVE_PROGRAM_LOG_URL" --user vast48:khyzbaojMhztNkWd);then
    echo "WARNING: cannot get the processing log from the server $PLATE_SOLVE_SERVER - trying the next plate-solve server"
    ERROR_STATUS=2
    continue
   fi
   printf '%s\n' "$SOLVE_PROGRAM_LOG"
   echo "############################"
   SOLVE_FILE_URL=${EXPECTED_WCS_HEAD_URL//out.wcs/out.solved}
   # The web endpoint can respond even if its solver executable cannot start.
   if printf '%s\n' "$SOLVE_PROGRAM_LOG" | grep -Eq 'error while loading shared libraries:|failed to run command .*solve-field|solve-field: ((command )?not found|Permission denied|No such file or directory)' ;then
    echo "WARNING: the solver on $PLATE_SOLVE_SERVER could not start - trying the next plate-solve server"
    ERROR_STATUS=2
   elif $TIMEOUT_COMMAND 300 $CURL "$SOLVE_FILE_URL" --user vast48:khyzbaojMhztNkWd 2>/dev/null | grep -q '404 Not Found' ;then
    echo -e "Sadly, the field was \033[01;31mNOT SOLVED\033[00m. :("
    echo "Try to set a smaller field of view size, for example:  $0 $1 " $(echo "$TRIAL_FIELD_OF_VIEW_ARCMIN" | awk '{printf "%.1f", $1/2}')
    ERROR_STATUS=1
   else
    echo -e "Field \033[01;32mSOLVED\033[00m =)"
    rm -f out.solved
    echo -n "Downloading WCS header...  "
    #`"$VAST_PATH"lib/find_timeout_command.sh` 300 $CURL "$EXPECTED_WCS_HEAD_URL" -o out$$.wcs --user vast48:khyzbaojMhztNkWd &>/dev/null  && echo "done"
    $TIMEOUT_COMMAND 300 $CURL "$EXPECTED_WCS_HEAD_URL" -o out$$.wcs --user vast48:khyzbaojMhztNkWd &>/dev/null 
    CURL_EXIT_CODE=$? 
    # This one should not interfere with the if below
    if [ $CURL_EXIT_CODE -ge 130 ];then
     # Exit if the process is killed by user
     exit 1
    fi
    if [ $CURL_EXIT_CODE -ne 0 ];then
     echo "The curl exit code was $CURL_EXIT_CODE
Retrying..."
     sleep 3
     $TIMEOUT_COMMAND 300 $CURL "$EXPECTED_WCS_HEAD_URL" -o out$$.wcs --user vast48:khyzbaojMhztNkWd &>/dev/null
     CURL_EXIT_CODE=$? 
     # This one should not interfere with the if below
     if [ $CURL_EXIT_CODE -ge 130 ];then
      # Exit if the process is killed by user
      exit 1
     fi
     if [ $CURL_EXIT_CODE -ne 0 ];then
      echo "The curl exit code is still $CURL_EXIT_CODE"
      ERROR_STATUS=2
     else
      echo "done"
     fi
    else
     echo "done"
    fi
    # A non-empty download that is not a FITS header would make insert_wcs_header fail
    # below, which ends this script, while another plate-solve server may still solve
    # the field. Re-download once (the server may have been still writing the file),
    # then fall back to the next server.
    if [ -s out$$.wcs ] && ! wcs_header_file_looks_valid out$$.wcs ;then
     echo "WARNING: the WCS header downloaded from $PLATE_SOLVE_SERVER is not a FITS header ($(wc -c < out$$.wcs | awk '{print $1}') bytes) - downloading it again"
     sleep 3
     $TIMEOUT_COMMAND 300 $CURL "$EXPECTED_WCS_HEAD_URL" -o out$$.wcs --user vast48:khyzbaojMhztNkWd &>/dev/null
     if [ $? -ge 130 ];then
      # Exit if the process is killed by user
      exit 1
     fi
     if ! wcs_header_file_looks_valid out$$.wcs ;then
      if [ -s out$$.wcs ];then
       # Show what the server sent, made safe for the HTML log this output may end up in:
       # printable ASCII only, no HTML tags (an unclosed one would hide the rest of the log)
       # and no 'ERROR' (a proxy error page must not fail a field the next server may solve)
       echo "The server returned:"
       head -c 1000 out$$.wcs | tr -c '\040-\176\n' ' ' | sed -e 's/</[/g' -e 's/>/]/g' -e 's/ERROR/Error/g'
       echo
      fi
      rm -f out$$.wcs
      echo "WARNING: the WCS header downloaded from $PLATE_SOLVE_SERVER is still not a FITS header - trying the next plate-solve server"
      ERROR_STATUS=2
      continue
     fi
    fi
    if [ -s out$$.wcs ];then
     if ! install_astrometry_wcs out$$.wcs "$FITSFILE" "wcs_$BASENAME_FITSFILE" iteration01 ;then
      echo "WARNING: could not install the WCS from $PLATE_SOLVE_SERVER - trying the next server"
      ERROR_STATUS=2
      continue
     fi
     ERROR_STATUS=0
     #
     # The remote server runs the same solve-field on the same star list, so
     # its solution can carry the same silently-failed SIP tweak as a local
     # one (see the guard in the local branch above): on 2026-09-30 the
     # server returned exactly the TAN-only solution the local solve-field
     # had just been rejected for. Check it the same way. If solve-field is
     # installed here, repair it as the local branch does (star-list verify
     # re-tweak, then the small-radius re-solve); otherwise keep it with a
     # warning - another server would return the same thing, and the
     # UCAC5-based refit downstream may still rescue it.
     if [ -s wcs_"$BASENAME_FITSFILE" ];then
      REMOTE_FOV_MAJORAXIS_DEG=$("$VAST_PATH"util/fov_of_wcs_calibrated_image.sh wcs_"$BASENAME_FITSFILE" | grep 'Image size:' | awk '{print $3}' | sed "s:'::g" | sed "s:x: :g"  | awk '{if ( $1 < $2 ) print $2/60 ;else print $1/60 }')
      TEST=$(echo "${REMOTE_FOV_MAJORAXIS_DEG:-0}" | awk '{if ( $1 > 5.0 ) print 1 ;else print 0 }')
      if [ "$TEST" -eq 1 ] && [ "$("$VAST_PATH"util/listhead wcs_"$BASENAME_FITSFILE" 2>/dev/null | grep -c '^A_ORDER')" -eq 0 ];then
       echo "WARNING: the solution from $PLATE_SOLVE_SERVER for $BASENAME_FITSFILE carries no SIP distortion terms: the SIP tweak silently failed on a marginal quad match and the TAN-only solution is unreliable away from the matched quad."
       # A server may return a different seed. The shared deadline bounds
       # retries; failure of a previous seed does not suppress this one.
       if repair_tan_only_solution out$$.xyls out$$.wcs "wcs_$BASENAME_FITSFILE" out$$_verify.wcs && install_wide_field_solution out$$_verify.wcs "${TAN_ONLY_REPAIR_TAG}_remote" out$$_unsaturated.xyls out$$_check_stars.txt ;then
        rm -f out$$_verify.wcs
       else
        echo "WARNING: keeping the TAN-only solution from $PLATE_SOLVE_SERVER for $BASENAME_FITSFILE - the UCAC5-based refit will have to rescue it"
       fi
      fi
     fi
     #
     rm -f out$$.wcs out$$_verify.wcs
    else
     echo "ERROR: cannot download out.wcs for $BASENAME_FITSFILE"
     ERROR_STATUS=2
     continue
    fi
   fi
   # At this point we should remove the completed job from the server
   SERVER_JOB_ID=$(grep "Job ID:" server_reply$$.html | head -n1 | awk '{print $3}')
   if [ "$SERVER_JOB_ID" != "" ];then
    echo "Sending request to remove job $SERVER_JOB_ID from the server...  "
    VaSTID="XGkbtHTGfTPVLrZLBdtIDPzGAEAjaZWW"
    # Web-based processing - remove completed plate-solveing job from the server
    #`"$VAST_PATH"lib/find_timeout_command.sh` 300 $CURL -F JobID="$SERVER_JOB_ID" -F VaSTID=$VaSTID "http://$PLATE_SOLVE_SERVER/cgi-bin/process_file/remove_job.py" --user vast48:khyzbaojMhztNkWd 
    $TIMEOUT_COMMAND 300 $CURL -F JobID="$SERVER_JOB_ID" -F VaSTID=$VaSTID "http://$PLATE_SOLVE_SERVER/cgi-bin/process_file/remove_job.py" --user vast48:khyzbaojMhztNkWd 
    if [ $? -ne 0 ];then
     echo "Hmm... Some error?"
    fi
   else
    echo "ERROR: cannot get Job ID from server_reply$$.html"
    cat server_reply$$.html
   fi
   rm -f server_reply$$.html #out$$.xyls
   #################### End of single-server communication ####################
   # Check exit conditions
   if [ $ERROR_STATUS -eq 0 ];then
    break
   fi
   if [ $ERROR_STATUS -eq 1 ];then
    break
   fi
   ############################################################################
  done
 fi
 if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" != "remote" ] && [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" != "local" ] ;then
  echo "ERROR: the variable ASTROMETRYNET_LOCAL_OR_REMOTE should be set to 'remote' or 'local', instead ASTROMETRYNET_LOCAL_OR_REMOTE=$ASTROMETRYNET_LOCAL_OR_REMOTE"
  exit 1
 fi # if [ "$ASTROMETRYNET_LOCAL_OR_REMOTE" = "remote" ];then
 
 
 # if the wcs-calibrated image is created one way or another...
 if [ -f $WCS_IMAGE_NAME ];then
  # Success
  break
 fi
 
 done # for TRIAL_FIELD_OF_VIEW_ARCMIN in ...
 fi # explicit small-radius quality retry or ordinary solving

 # The local TAN-only solution the silently-failed-tweak guard set aside for
 # a remote solve: if that produced nothing (no server reachable, or the
 # server could not solve the frame), a TAN-only solution is still better
 # than none - put it back, as the guard behaved before the escalation was
 # restored, and clear the error the failed remote attempt left.
 if [ -n "$TAN_ONLY_FALLBACK_IMAGE" ] && [ -s "$TAN_ONLY_FALLBACK_IMAGE" ];then
  if [ ! -s wcs_"$BASENAME_FITSFILE" ];then
   echo "WARNING: no remote plate-solve server returned a solution for $BASENAME_FITSFILE - keeping the local TAN-only solution; the UCAC5-based refit will have to rescue it"
   if astrometry_wcs_is_valid "$TAN_ONLY_FALLBACK_IMAGE" && mv -f "$TAN_ONLY_FALLBACK_IMAGE" "wcs_$BASENAME_FITSFILE" ;then
    ERROR_STATUS=0
   else
    echo "ERROR: cannot restore the TAN-only fallback from $TAN_ONLY_FALLBACK_IMAGE"
    ERROR_STATUS=1
   fi
  else
   rm -f "$TAN_ONLY_FALLBACK_IMAGE"
  fi
 fi

 ########## Special clean-up for multiple tries with a remote server
 if [ -f out$$.xyls ];then
  #cp out$$.xyls /tmp
  rm -f out$$.xyls out$$_unsaturated.xyls out$$_check_stars.txt
 fi

else
 echo "WCS-calibrated image found: $WCS_IMAGE_NAME"
fi

# Check if the wcs-solved image could not be created
if [ ! -f "$WCS_IMAGE_NAME" ];then
 # Failure
 echo "The output plate-solved image $WCS_IMAGE_NAME does not exist!"
 exit 1
fi

# Check if the wcs-solved image could not be created
if [ ! -s "$WCS_IMAGE_NAME" ];then
 # Failure
 echo "The output plate-solved image $WCS_IMAGE_NAME exist, but its empty!"
 exit 1
fi

# Check for errors on previous steps
if [ $ERROR_STATUS -ne 0 ];then
 echo "ERROR: $ERROR_STATUS"
 exit $ERROR_STATUS
fi

# Check if a catalog is needed
if [ "$START_NAME" != "wcs_image_nocatalog.sh" ];then
 
 # At this point, we should have a WCS calibrated image named $WCS_IMAGE_NAME
 # Now create the catalog needed for star identification and UCAC5 matching
 echo "Checking if the catalog $SEXTRACTOR_CATALOG_NAME corresponding to the image $WCS_IMAGE_NAME alredy exist and is non-empty..."
 if [ ! -s "$SEXTRACTOR_CATALOG_NAME" ];then
  echo "Catalog $SEXTRACTOR_CATALOG_NAME corresponding to the image $WCS_IMAGE_NAME was not found."
  # Try to generate the catalog without re-running SExtractor
  "$VAST_PATH"lib/reformat_existing_sextractor_catalog_according_to_wcsparam.sh "$FITSFILE" "$WCS_IMAGE_NAME" "$SEXTRACTOR_CATALOG_NAME"
  if [ $? -ne 0 ];then
   echo "lib/reformat_existing_sextractor_catalog_according_to_wcsparam.sh did not work. Re-running SExtractor..." 1>&2
   echo "Running command '$SEXTRACTOR' from $0"
   echo $SEXTRACTOR -c "$VAST_PATH"$(grep "SExtractor parameter file:" "$VAST_PATH"vast_summary.log |awk '{print $4}') -PARAMETERS_NAME "$VAST_PATH"wcs.param -CATALOG_NAME $SEXTRACTOR_CATALOG_NAME -PHOT_APERTURES $("$VAST_PATH"lib/autodetect_aperture_main $WCS_IMAGE_NAME 2>/dev/null) $("$VAST_PATH"lib/guess_saturation_limit_main $WCS_IMAGE_NAME 2>/dev/null)  $WCS_IMAGE_NAME 1>&2
   $SEXTRACTOR -c "$VAST_PATH"default.sex -PARAMETERS_NAME "$VAST_PATH"wcs.param -CATALOG_NAME $SEXTRACTOR_CATALOG_NAME -PHOT_APERTURES $("$VAST_PATH"lib/autodetect_aperture_main $WCS_IMAGE_NAME 2>/dev/null) $("$VAST_PATH"lib/guess_saturation_limit_main $WCS_IMAGE_NAME 2>/dev/null)  $WCS_IMAGE_NAME && echo "ok"
  fi
  echo "Catalog $SEXTRACTOR_CATALOG_NAME corresponding to the image $WCS_IMAGE_NAME created."
  "$VAST_PATH"lib/correct_sextractor_wcs_catalog_using_xy2sky.sh "$WCS_IMAGE_NAME" "$SEXTRACTOR_CATALOG_NAME"
 else
  echo "Catalog $SEXTRACTOR_CATALOG_NAME corresponding to the image $WCS_IMAGE_NAME found." 
  
  # Check if the catalog looks big enough
  TEST=$(wc -l < "$SEXTRACTOR_CATALOG_NAME")
  if [ $TEST -lt 100 ];then
   echo "The catalog seems suspiciously small (only $TEST lines), re-generating the catalog with SExtractor..."
   $SEXTRACTOR -c "$VAST_PATH"$(grep "SExtractor parameter file:" "$VAST_PATH"vast_summary.log |awk '{print $4}') -PARAMETERS_NAME "$VAST_PATH"wcs.param -CATALOG_NAME $SEXTRACTOR_CATALOG_NAME -PHOT_APERTURES $("$VAST_PATH"lib/autodetect_aperture_main $WCS_IMAGE_NAME 2>/dev/null) $("$VAST_PATH"lib/guess_saturation_limit_main $WCS_IMAGE_NAME 2>/dev/null)  $WCS_IMAGE_NAME && echo "ok"
   if [ -f $SEXTRACTOR_CATALOG_NAME ];then
    echo "Catalog $SEXTRACTOR_CATALOG_NAME corresponding to the image $WCS_IMAGE_NAME created."
    "$VAST_PATH"lib/correct_sextractor_wcs_catalog_using_xy2sky.sh "$WCS_IMAGE_NAME" "$SEXTRACTOR_CATALOG_NAME"
   else
    echo "ERROR running SExtractor on $WCS_IMAGE_NAME to create catalog $SEXTRACTOR_CATALOG_NAME"
   fi
  fi
  
  # Checking the catalog format
  TEST=$(head -n1 "$SEXTRACTOR_CATALOG_NAME" | awk '{print $6}')
  if [ "$TEST" = "" ];then
   echo "The catalog is in the old format, re-generating the catalog..."
   $SEXTRACTOR -c "$VAST_PATH"$(grep "SExtractor parameter file:" "$VAST_PATH"vast_summary.log |awk '{print $4}') -PARAMETERS_NAME "$VAST_PATH"wcs.param -CATALOG_NAME $SEXTRACTOR_CATALOG_NAME -PHOT_APERTURES $("$VAST_PATH"lib/autodetect_aperture_main $WCS_IMAGE_NAME 2>/dev/null) $("$VAST_PATH"lib/guess_saturation_limit_main $WCS_IMAGE_NAME 2>/dev/null)  $WCS_IMAGE_NAME && echo "ok"
   if [ -f "$SEXTRACTOR_CATALOG_NAME" ];then
    echo "Catalog $SEXTRACTOR_CATALOG_NAME corresponding to the image $WCS_IMAGE_NAME created."
    "$VAST_PATH"lib/correct_sextractor_wcs_catalog_using_xy2sky.sh "$WCS_IMAGE_NAME" "$SEXTRACTOR_CATALOG_NAME"
   else
    echo "ERROR running SExtractor on $WCS_IMAGE_NAME to create catalog $SEXTRACTOR_CATALOG_NAME"
   fi
  else
   echo "The catalog is in the new format, as expected."  
  fi
  
 fi
fi # if [ "$START_NAME" != "wcs_image_nocatalog.sh" ];then

# If we are in the star identification mode - identify the star!
if [ "$START_NAME" != "wcs_image_calibration.sh" ] && [ "$START_NAME" != "wcs_image_nocatalog.sh" ] ;then
 
 # Check if ucac5 plate solution is available
 UCAC5_SOLUTION_NAME="$SEXTRACTOR_CATALOG_NAME".ucac5
 if [ ! -f "$UCAC5_SOLUTION_NAME" ];then
  ############################################################################
  # Check for a local copy of UCAC5
  # (this is specific to our in-house setup)
  #
  # Reminder to kirx: /mnt/usb/UCAC5 -- local, /dataN/kirx/UCAC5 -- scan, /dataX/kirx/UCAC5 -- vast
  # /data/cgi-bin/unmw/uploads/UCAC5 -- kadar2
  #
  if [ ! -d lib/catalogs/ucac5 ];then
   # Before 2026-11 the relative directory ../UCAC5 in the list below was linked as it
   # is, but a relative link target is read from lib/catalogs/, so that link leads
   # nowhere. The link target is made absolute now, and such an old link is replaced
   # in one step with ln -f, so that parallel runs never find it missing. Any other
   # link is left alone: its disk may just be unmounted.
   UCAC5_LINK_REPLACE=""
   if [ -L lib/catalogs/ucac5 ];then
    case "$(readlink lib/catalogs/ucac5 2>/dev/null)" in
     ../UCAC5|../ucac5) UCAC5_LINK_REPLACE="-f" ;;
    esac
   fi
   for TEST_THIS_DIR in /mnt/usb/UCAC5 /dataN/kirx/UCAC5 /dataX/kirx/UCAC5 /home/kirx/UCAC5 "$HOME"/UCAC5 ../UCAC5 /data/cgi-bin/unmw/uploads/UCAC5 ;do
    if [ -d "$TEST_THIS_DIR" ];then
     TEST_THIS_DIR=$(cd "$TEST_THIS_DIR" && pwd)
     if [ -n "$TEST_THIS_DIR" ] && ln -s -n ${UCAC5_LINK_REPLACE:+"$UCAC5_LINK_REPLACE"} "$TEST_THIS_DIR" lib/catalogs/ucac5 ;then
      echo "Linking the local copy of UCAC5 from $TEST_THIS_DIR"
      echo "Linking the local copy of UCAC5 from $TEST_THIS_DIR" >> transient_factory_test31.txt
     fi
     break
    fi
   done
  fi
  ############################################################################
  echo "Performing plate solution with UCAC5..."
  # If this is not the reference image - do not do the slow VizieR APASS search!
  REFERENCE_IMAGE=$(grep "Ref.  image:" "$VAST_PATH"vast_summary.log | awk '{print $6}')
  BASENAME_REFERENCE_IMAGE=$(basename "$REFERENCE_IMAGE")
  TEST_SUBSTRING="$BASENAME_REFERENCE_IMAGE"
  TEST_SUBSTRING="${TEST_SUBSTRING:0:4}"
  if [ "$TEST_SUBSTRING" = "wcs_" ];then
   WCS_REFERENCE_IMAGE_NAME="$BASENAME_REFERENCE_IMAGE"
  else
   WCS_REFERENCE_IMAGE_NAME=wcs_"$BASENAME_REFERENCE_IMAGE"
  fi
  if [ "$WCS_REFERENCE_IMAGE_NAME" = "$WCS_IMAGE_NAME" ];then
   echo "This is the reference image so we'll do the slow photometric catalog query"
   "$VAST_PATH"util/solve_plate_with_UCAC5 $WCS_IMAGE_NAME $FIELD_OF_VIEW_ARCMIN
   if [ $? -ne 0 ];then
    echo "ERROR matching the stars with UCAC5"
    exit 1
   fi
  else
   echo "This is not the reference image so we'll skip the slow photometric catalog query"
   "$VAST_PATH"util/solve_plate_with_UCAC5 --no_photometric_catalog $WCS_IMAGE_NAME $FIELD_OF_VIEW_ARCMIN
   if [ $? -ne 0 ];then
    echo "ERROR matching the stars with UCAC5"
    exit 1
   fi
  fi
  if [ ! -f $UCAC5_SOLUTION_NAME ];then
   echo "ERROR: cannot find the UCAC5 plate solution file $UCAC5_SOLUTION_NAME"
   exit 1
  fi
 else
  echo "Found the UCAC5 plate solution file $UCAC5_SOLUTION_NAME"
 fi

 STARNUM=$(basename "$LIGHTCURVEFILE" .dat)
 echo "Looking for a star near the position $X $Y (pix) in $UCAC5_SOLUTION_NAME ..."
  RADEC=$("$VAST_PATH"lib/find_star_in_wcs_catalog $X $Y < $UCAC5_SOLUTION_NAME)
  if [ $? -ne 0 ];then
   echo "ERROR searching for the target star in the WCS catalog $UCAC5_SOLUTION_NAME"
   exit 1
  fi
  echo " "
  echo "####### Catalog search for the star #######"
  echo "#########################################################################"
  echo "Star:   RA(J2000)   Dec(J2000)    X(pix)   Y(pix)   WCS_calibrated_image"
  ##################################################################################
  # Experimental feature: if you want to use spline correction for astrometry, uncomment
  # the following lines. The spline correction is useful for photographic plates
  # digitized using a flatbed scanner.
  ##################################################################################
  #RADEC_CORRECTED=`util/astrometric_correction.sh $SEXTRACTOR_CATALOG_NAME $RADEC`
  #RADEC=$RADEC_CORRECTED
  ##################################################################################
  #     00148  22:53:44.63 +16:09:08.1   283.894  280.149 wcs_3C454.3_R_20101127_0119.00027019.3C454.3.fts
  "$VAST_PATH"lib/deg2hms $RADEC &>/dev/null
  if [ $? -ne 0 ];then
   echo "ERROR parsing the coordinates string \"$RADEC\""
   exit 1
  fi
  echo ${STARNUM//out/" "} $("$VAST_PATH"lib/deg2hms $RADEC) $X $Y $WCS_IMAGE_NAME | awk '{printf "%s  %s %s  %8.3f %8.3f %s\n",$1,$2,$3,$4,$5,$6}'
  if [ "$START_NAME" = "identify_for_catalog.sh" ];then
   #rm -f tmp$$.cat
   exit 0
  fi
  echo " "
  if [ "$START_NAME" = "identify_transient.sh" ];then
   TEMP_FILE__SDWC_OUTPUT=$(mktemp 2>/dev/null || echo "tempilefallback_SDWC_OUTPUT_$$.tmp")
   # This will stop util/search_databases_with_curl.sh from using terminal colors
   "$VAST_PATH"util/search_databases_with_curl.sh $("$VAST_PATH"lib/deg2hms $RADEC) H > "$TEMP_FILE__SDWC_OUTPUT" &
   TEMP_FILE__MPCheck_OUTPUT=$(mktemp 2>/dev/null || echo "tempilefallback_MPCheck_OUTPUT_$$.tmp")
   UNCALIBRATED_IMAGE_NAME=$(echo ${WCS_IMAGE_NAME//"wcs_"/})
   # How did this work at all???? And what if the input image is compressed?
   DATEANDTIME=$(grep "$UNCALIBRATED_IMAGE_NAME" "$VAST_PATH"vast_image_details.log | head -n1 |awk '{print $2" "$3}')
   if [ -z "$DATEANDTIME" ];then
    echo "ERROR in $0 -- empty DATEANDTIME for util/transients/MPCheck_v2.sh"
    exit 1
   fi
   echo "$VAST_PATH"util/transients/MPCheck_v2.sh $("$VAST_PATH"lib/deg2hms $RADEC) $DATEANDTIME H
   #"$VAST_PATH"util/transients/MPCheck_v2.sh $("$VAST_PATH"lib/deg2hms $RADEC) $DATEANDTIME H > "$TEMP_FILE__MPCheck_OUTPUT" &
   "$VAST_PATH"util/transients/MPCheck_v2.sh $("$VAST_PATH"lib/deg2hms $RADEC) $(util/get_image_date $DATEANDTIME 2>&1 | grep 'MPC format ' | awk '{print $3" "$4" "$5}') H > "$TEMP_FILE__MPCheck_OUTPUT" &
   wait
   cat "$TEMP_FILE__SDWC_OUTPUT"
   cat "$TEMP_FILE__MPCheck_OUTPUT"
   rm -f "$TEMP_FILE__SDWC_OUTPUT" "$TEMP_FILE__MPCheck_OUTPUT"
  elif [ "$START_NAME" = "identify_justname.sh" ];then
   # awk -F'|' '{print $1}' is in case this will be a GCVS name
   # sed 's/^[ \t]*//;s/[ \t]*$//' is to remove the leading and trailing white spaces https://unix.stackexchange.com/questions/102008/how-do-i-trim-leading-and-trailing-whitespace-from-each-line-of-some-output
   # 's/^[[:space:]]*//;s/[[:space:]]*$//' is supposed to serve the same function
   #"$VAST_PATH"util/search_databases_with_curl.sh $("$VAST_PATH"lib/deg2hms $RADEC) | grep -v -e 'not found' -e 'Starting' -e 'Searching' | grep -v 'found' | tail -n1 | awk -F'|' '{print $1}' | sed 's/^[ \t]*//;s/[ \t]*$//'
   OUTPUTNAME=$("$VAST_PATH"util/search_databases_with_curl.sh $("$VAST_PATH"lib/deg2hms $RADEC) | grep -v -e 'not found' -e 'Starting' -e 'Searching' | grep -v 'found' | tail -n1 | awk -F'|' '{print $1}' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
   if [ -z "$OUTPUTNAME" ];then
    OUTPUTNAME=$(util/search_databases_with_vizquery.sh $("$VAST_PATH"lib/deg2hms $RADEC) object 1 no_online_vsx 2>/dev/null | grep '\|' | grep 'object' | awk -F'|' '{print $2}')
   fi
   echo $OUTPUTNAME
   exit 0
  else
   "$VAST_PATH"util/search_databases_with_curl.sh $("$VAST_PATH"lib/deg2hms $RADEC)
   ### Give user a chance to interrupt the script
   if [ $? -ne 0 ];then
    exit 1
   fi
   ###
   echo " "
   "$VAST_PATH"util/search_databases_with_vizquery.sh $("$VAST_PATH"lib/deg2hms $RADEC) ${STARNUM//out/" "} $FIELD_OF_VIEW_ARCMIN
   ###################################
   # If identification failed, try to find this star on another image
   if [ $? -ne 0 ];then
    ####
    #if [ $? -ne 100 ];then
    # exit 1
    #fi
    ##
    echo -e "\n\nTrying to measure this star on another image... "
    tail -n1 "$LIGHTCURVEFILE" > lightcurve.tmp
    read JD MAG MERR X Y APP FITSFILE REST < lightcurve.tmp && echo "ok $FITSFILE"
    # Tesit if the original image is already a calibrated one
    TEST_SUBSTRING="$BASENAME_FITSFILE"
    TEST_SUBSTRING="${TEST_SUBSTRING:0:4}"
    #TEST_SUBSTRING=`expr substr $TEST_SUBSTRING  1 4`
    if [ "$TEST_SUBSTRING" = "wcs_" ];then
     cp -v $FITSFILE .
     WCS_IMAGE_NAME="$BASENAME_FITSFILE"
    else
     WCS_IMAGE_NAME=wcs_"$BASENAME_FITSFILE"
    fi
    SEXTRACTOR_CATALOG_NAME="$WCS_IMAGE_NAME".wcscat
    # Check if ucac5 plate solution is available
    UCAC5_SOLUTION_NAME="$SEXTRACTOR_CATALOG_NAME".ucac5
    if [ ! -f $UCAC5_SOLUTION_NAME ];then
     echo "Performing plate solution with UCAC5..."
     "$VAST_PATH"util/solve_plate_with_UCAC5 $FITSFILE $FIELD_OF_VIEW_ARCMIN
     ### Give user a chance to interrupt the script
     if [ $? -ne 0 ];then
      exit 1
     fi
     ###
    else
     echo "Found the UCAC5 plate solution file $UCAC5_SOLUTION_NAME"
    fi
    RADEC=$("$VAST_PATH"lib/find_star_in_wcs_catalog $X $Y < $UCAC5_SOLUTION_NAME)
    "$VAST_PATH"util/search_databases_with_curl.sh $("$VAST_PATH"lib/deg2hms $RADEC)
    ### Give user a chance to interrupt the script
    if [ $? -ne 0 ];then
     exit 1
    fi
    ###
    echo " "
    "$VAST_PATH"util/search_databases_with_vizquery.sh $("$VAST_PATH"lib/deg2hms $RADEC) ${STARNUM//out/" "}  $FIELD_OF_VIEW_ARCMIN
   fi 
   ###################################
  fi
  echo " "
  echo "#########################################################################"
  #rm -f tmp$$.cat 
 if [ "$START_NAME" = "identify.sh" ];then
  echo -e "The identified star is marked with the cross. Please compare the image with Aladin sky chart to make sure the identification is correct.\n"
  # Write Aladin script
  # old syntax
  #echo -n "rm all; load $WCS_IMAGE_NAME/;" `"$VAST_PATH"lib/deg2hms $RADEC`" ; zoom 5 arcmin ; stick ; get Aladin(POSSII J,JPEG)" `"$VAST_PATH"lib/deg2hms $RADEC`" ; get VizieR(USNO-B1)" `"$VAST_PATH"lib/deg2hms $RADEC`" 1'; get Simbad " `"$VAST_PATH"lib/deg2hms $RADEC`" 1'; get VizieR(2MASS)" `"$VAST_PATH"lib/deg2hms $RADEC`" 1' ;" > Aladin.script
  # new syntax
  RADEC_HMS=$("$VAST_PATH"lib/deg2hms $RADEC)
  echo -n "rm all; get hips(CDS/P/DSS2/color) $RADEC_HMS ; load $WCS_IMAGE_NAME/; $RADEC_HMS ; zoom 5 arcmin ; get VizieR(USNO-B1) $RADEC_HMS 1'; get Simbad $RADEC_HMS 1'; get VizieR(2MASS) $RADEC_HMS 1' ; get hips(CDS/I/350/gaiaedr3) $RADEC_HMS ; get VizieR(J/AJ/156/241/table4) 18:46:37.16 -12:38:49.7 1'" > Aladin.script
  # If the star is matched with USNO-B1.0 - mark the USNO-B1.0 star in Aladin
  #if [ -f search_databases_with_vizquery_USNOB_ID_OK.tmp ];then
  # search_databases_with_vizquery_USNOB_ID_OK.tmp is no longer produced by the new version of util/search_databases_with_vizquery.sh
  if [ -f search_databases_with_vizquery_GAIA_ID_OK.tmp ];then
   echo -n " draw green circle("$(cat search_databases_with_vizquery_USNOB_ID_OK.tmp)" 2.5arcsec) ;" >> Aladin.script
  fi
  echo "" >> Aladin.script
  export PATH=$PATH:$HOME # Aladin is often saved in the home directory
  echo "Here is the Aladin script you may copy to Aladin console:"
  echo " "
  cat Aladin.script
  echo " "
  # Aladin command may be upper or lower case
  command -v Aladin &>/dev/null || command -v aladin &>/dev/null
  if [ $? -ne 0 ];then
   echo "Please note, that you may also put the Aladin executable and the Aladin.jar archive" 
   echo "into your home directory ( $HOME ) to let $0 start Aladin automatically."
  else
   echo "Aladin is starting..."
   if [ "$START_NAME" != "identify_noninteractive.sh" ];then
    command -v Aladin &>/dev/null
    if [ $? -ne 0 ];then
     Aladin < Aladin.script &>/dev/null &
    else
     aladin < Aladin.script &>/dev/null &
    fi
   fi # if [ "$START_NAME" != "identify_noninteractive.sh" ];then
  fi 
  echo " "
  if [ "$START_NAME" != "identify_noninteractive.sh" ];then
   "$VAST_PATH"pgfv $WCS_IMAGE_NAME $X $Y
  fi
 fi
else 
 echo "The plate-solved (WCS-calibrated) image is saved to $WCS_IMAGE_NAME"
fi # if [ "$START_NAME" != "wcs_image_calibration.sh" ] && [ "$START_NAME" != "wcs_image_nocatalog.sh" ];then

# Rename unpacked image
echo $(basename "$ORIGINAL_FITSFILE") | grep -q '\.fz$'
if [ $? -eq 0 ];then
 echo "Renaming unpacked FITS image and related files:"
 rename_unpacked_image "$ORIGINAL_FITSFILE"
fi

