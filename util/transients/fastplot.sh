#!/usr/bin/env bash

# Function to check if a file exists
function check_file_exists {
    if [ ! -f "$1" ]; then
        echo "ERROR: File $1 does not exist."
        exit 1
    fi
}

# Function to check if a directory exists
function check_directory_exists {
    if [ ! -d "$1" ]; then
        echo "ERROR: Directory $1 does not exist."
        exit 1
    fi
}

#################################
# Set the safe locale that should be available on any POSIX system
LC_ALL=C
LANGUAGE=C
export LANGUAGE LC_ALL
#################################

# A more portable realpath wrapper
function vastrealpath {
  # On Linux, just go for the fastest option which is 'readlink -f'
  REALPATH=`readlink -f "$1" 2>/dev/null`
  if [ $? -ne 0 ];then
   # If we are on Mac OS X system, GNU readlink might be installed as 'greadlink'
   REALPATH=`greadlink -f "$1" 2>/dev/null`
   if [ $? -ne 0 ];then
    REALPATH=`realpath "$1" 2>/dev/null`
    if [ $? -ne 0 ];then
     REALPATH=`grealpath "$1" 2>/dev/null`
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
    echo "$1" | awk -F/ -v dir=$2 '{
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

VAST_PATH=$(get_vast_path_ends_with_slash_from_this_script_name "$0")
VAST_DIR="$VAST_PATH"


# check if all the needed programs are installed
for TESTED_PROGRAM in convert montage swarp ;do
 if ! command -v $TESTED_PROGRAM &>/dev/null ;then
  echo "Cannot find $TESTED_PROGRAM"
  if [ "$TESTED_PROGRAM" = "convert" ] || [ "$TESTED_PROGRAM" = "montage" ] ;then
   echo "Please install ImageMagick ($TESTED_PROGRAM is a part of it)"
  fi
  exit 1
 fi
done


if [ -z "$1" ];then
 echo "Usage: $0 http://kirx.net:8888/unmw/uploads/20231114_evening_STL-11000M.html#21474_047_2023-11-14_18-35-58_002"
 exit 1
fi

echo "$1" | grep -q '#'
if [ $? -ne 0 ];then
 echo "The input URL doesn't have '#' - it doesn't point to a specific source in the HTML report"
 echo "Usage: $0 http://kirx.net:8888/unmw/uploads/20231114_evening_STL-11000M.html#21474_047_2023-11-14_18-35-58_002"
 exit 1
fi

INPUT_TRANSIENT_URL="$1"


TRANSIENT_ID=$(echo "$INPUT_TRANSIENT_URL" | awk -F'#' '{print $2}')





# Get transient info from the results web page
# some web servers may want to conver all HTML tags to lowercase
CURL_REPLY=$(curl --insecure --silent "$INPUT_TRANSIENT_URL" | grep -A5000 "printCandidateNameWithAbsLink..$TRANSIENT_ID" | awk 'tolower($0) ~ /<hr>/{exit} {print}')
#CURL_REPLY=$(curl --insecure --silent "$INPUT_TRANSIENT_URL" | grep -A5000 "printCandidateNameWithAbsLink..$TRANSIENT_ID" | awk '/<HR>/{exit} {print}')
if [ -z "$CURL_REPLY" ];then
 echo "ERROR: empty CURL_REPLY"
 exit 1
fi

TARET_RADEC=$(echo "$CURL_REPLY" | grep -A1 'Mean magnitude and position on the discovery images:' | tail -n1 | awk '{print $6" "$7}')
TARET_RA=$(echo "$TARET_RADEC" | awk '{print $1}')
TARET_DEC=$(echo "$TARET_RADEC" | awk '{print $2}')
if [ -z "$TARET_DEC" ];then
 echo "ERROR: cannot get TARET_DEC"
 exit 1
fi

# some web servers change '&&' to '&amp;&amp;' while others don't 
THE_FOUR_IMAGE_FILES=$(echo "$CURL_REPLY" | grep './vast ' | awk -F'&&' '{print $1}' | awk -F'&amp;&amp;' '{print $1}' | awk -F'--nojdkeyword' '{print $2}')
if [ -z "$THE_FOUR_IMAGE_FILES" ];then
 echo "ERROR: cannot get THE_FOUR_IMAGE_FILES"
 exit 1
fi
IFS=$' \t\n' read -r -d '' -a REPORTED_IMAGES <<< "$THE_FOUR_IMAGE_FILES"
if [ "${#REPORTED_IMAGES[@]}" -ne 4 ];then
 echo "ERROR: expected four images in the report, found ${#REPORTED_IMAGES[@]}"
 exit 1
fi
for IMG_IDX in 0 1 2 3 ;do
 case "${REPORTED_IMAGES[$IMG_IDX]}" in
  /*) ;;
  *) REPORTED_IMAGES[$IMG_IDX]="$PWD/${REPORTED_IMAGES[$IMG_IDX]}" ;;
 esac
done

# Keep the original upload name in the archive name even if its frames now
# live in separate directories. Standalone runs can infer the work directory.
REPORTED_UPLOAD_DIR=$(dirname "${REPORTED_IMAGES[3]}")
IMG_DIR_WITH_CAMERA_NAME=$(basename "$REPORTED_UPLOAD_DIR")
IMAGE_ROOTS=()
IMAGE_ROOT="${IMAGE_DATA_ROOT:-${DATA_PROCESSING_ROOT:-}}"
if [ -z "$IMAGE_ROOT" ] && [[ "$IMG_DIR_WITH_CAMERA_NAME" == img_* ]];then
 IMAGE_ROOT=$(dirname "$REPORTED_UPLOAD_DIR")
 case "${IMAGE_ROOT##*/}" in
  good_wcs_fd_images|no_reference_image|other_images_to_delete) IMAGE_ROOT=$(dirname "$IMAGE_ROOT") ;;
 esac
fi
for ROOT in "$IMAGE_ROOT" "${IMAGE_QUARANTINE_DIR:-}" ;do
 [ -n "$ROOT" ] || continue
 case "$ROOT" in
  /*) IMAGE_ROOTS+=( "$ROOT" ) ;;
  *) IMAGE_ROOTS+=( "$PWD/$ROOT" ) ;;
 esac
done

upload_image_dirs() {
 local directory upload root
 directory=$(dirname "$1")
 upload=${directory##*/}
 printf '%s\n' "$directory"
 [[ "$upload" == img_* ]] || return 0
 for root in "${IMAGE_ROOTS[@]}" ;do
  printf '%s\n' "$root/$upload" "$root/good_wcs_fd_images/$upload" \
   "$root/no_reference_image/$upload" "$root/other_images_to_delete/$upload"
 done
}

find_archived_image() {
 local reported="$1" name exposure directory root reason candidate base
 local -a directories names
 name=${reported##*/}
 name=${name%.fz}
 exposure=${name#wcs_}
 exposure=${exposure#fd_}
 directories=()
 names=()
 while IFS= read -r directory ;do
  directories+=( "$directory" )
 done < <(upload_image_dirs "$reported")
 # Quality-sorted frames are stored by basename in flat reason directories.
 # The fixed-depth globs also work when any of these directories is a symlink.
 for root in "${IMAGE_ROOTS[@]}" ;do
  for reason in "$root"/frame_quality/{review,rejected}/* ;do
   [ -d "$reason" ] || continue
   directories+=( "$reason/good" "$reason" "$reason/bad" )
  done
 done
 # Prefer a plate-solved copy even when an unsolved original still exists.
 [[ "$name" == wcs_* ]] && names+=( "$name" )
 names+=( "wcs_fd_$exposure" "wcs_$exposure" "$name" "fd_$exposure" "$exposure" )
 for base in "${names[@]}" ;do
  for directory in "${directories[@]}" ;do
   for candidate in "$directory/$base" "$directory/$base.fz" ;do
    [ -f "$candidate" ] || continue
    # The archive directories may be links. New matches are regular FITS files.
    if [ "$candidate" = "$reported" ] || [ ! -L "$candidate" ];then
     printf '%s\n' "$candidate"
     return 0
    fi
   done
  done
 done
 return 1
}

IMAGE_FILES=( "${REPORTED_IMAGES[@]}" )
for IMG_IDX in 0 1 2 3 ;do
 REPORTED_DIR=${REPORTED_IMAGES[$IMG_IDX]%/*}
 # References normally live in a separate tree, but a reference from an
 # upload can have been sorted too.
 if [ "$IMG_IDX" -ge 2 ] ||
    { [ ! -f "${REPORTED_IMAGES[$IMG_IDX]}" ] && [[ "${REPORTED_DIR##*/}" == img_* ]]; };then
  IMAGE_FILES[$IMG_IDX]=$(find_archived_image "${REPORTED_IMAGES[$IMG_IDX]}") || {
   echo "ERROR: could not find ${REPORTED_IMAGES[$IMG_IDX]} or its calibrated copy in the image archives"
   exit 1
  }
 fi
 echo "Using ${IMAGE_FILES[$IMG_IDX]}"
 check_file_exists "${IMAGE_FILES[$IMG_IDX]}"
done

#######################
check_directory_exists "$VAST_DIR"
cd "$VAST_DIR" || exit 1
util/clean_data.sh
rm -f *.gif *.png
cp default.sex.telephoto_lens_onlybrightstars_v1 default.sex

OUTPUT_DIR="fastplot__$IMG_DIR_WITH_CAMERA_NAME"__"$TRANSIENT_ID"
if [ -d "$OUTPUT_DIR" ];then
 rm -rf "$OUTPUT_DIR"
fi
mkdir "$OUTPUT_DIR"
check_directory_exists "$OUTPUT_DIR"
mkdir "$OUTPUT_DIR"/reference_platesolved_FITS
mkdir "$OUTPUT_DIR"/new_platesolved_FITS
mkdir "$OUTPUT_DIR"/resampled_FITS
mkdir "$OUTPUT_DIR"/finder_charts_PNG
mkdir "$OUTPUT_DIR"/animation_GIF



# write a ds9 region file, handy to find the transient in FITS images
echo "# Region file format: DS9 version 4.1
global color=green dashlist=8 3 width=1 font=\"helvetica 10 normal roman\" select=1 highlite=1 dash=0 fixed=0 edit=1 move=1 delete=1 include=1 source=1
fk5
circle($TARET_RA,$TARET_DEC,60\")
circle($TARET_RA,$TARET_DEC,300\")
" > "$OUTPUT_DIR"/ds9.reg

# write summary
TRANSIENT_SUMMARY=$(echo "$CURL_REPLY" | grep -A2 'Mean magnitude and position on the discovery images:' | sed 's/<[^>]*>//g' | sed 's/galactic/galactic coordinates.  Constellation:/g')
echo "*** Transient detection summary ***

$TRANSIENT_SUMMARY

Both reference and new epochs have two images each. 
The images are shifted with respect to each other to aid in distinguishing stars from image artifacts.
The transient position and magnitude listed above are the average of the values measured on the two second-epoch images.


*** Directory structure *** 
 * reference_platesolved_FITS/ - plate solved (WCS-calibrated) FITS images for the reference epoch, when the transient was weak or invisible.
 * new_platesolved_FITS/ - plate solved (WCS-calibrated) FITS images for the new epoch, when the transient was bright.
 * raw_new_FITS/ - original uncalibrated new epoch FITS images, when available
 * resampled_FITS/ - reference and new-epoch FITS images resampled to the standard 'North is Up, East is Left' orientation.
 * finder_charts_PNG/ - PNG finder charts generated from the reference and new-epoch images cantered on the transient.
 * animation_GIF/ - GIF animation of the reference and new-epoch images centered on the transient's location.
 * ds9.reg - DS9 region file marking the transient's position.
 * readme.txt - this file


*** Examples ***

1. Blink the images in DS9 marking the transient position:

ds9 reference_platesolved_FITS/* new_platesolved_FITS/* -region ds9.reg -frame lock wcs

After starting the ds9 zoom out, locate and center the transient marked with the green circles defined in the region file,
then compare the four images by clicking frame->blink


2. Re-run transient search with VaST:

cd vast
REFERENCE_IMAGES=/tmp/$OUTPUT_DIR/reference_platesolved_FITS util/transients/transient_factory_test31.sh /tmp/$OUTPUT_DIR/new_platesolved_FITS

The above example assumes that VaST is installed in vast/ folder and this directory $OUTPUT_DIR is located at /tmp/
More information about VaST may be found at http://scan.sai.msu.ru/vast/
" > "$OUTPUT_DIR"/readme.txt

# Copy the raw siblings when they are available, including after sorting.
while IFS= read -r RAW_DIR ;do
 for RAW_FILE in "$RAW_DIR"/*.{fit,fits,fts,FIT,FITS,FTS}{,.fz} ;do
  [ -f "$RAW_FILE" ] && [ ! -L "$RAW_FILE" ] || continue
  case "${RAW_FILE##*/}" in
   fd_*|wcs_*) continue ;;
  esac
  [ ! -e "$OUTPUT_DIR/raw_new_FITS/${RAW_FILE##*/}" ] || continue
  mkdir -p "$OUTPUT_DIR/raw_new_FITS" || exit 1
  cp -v "$RAW_FILE" "$OUTPUT_DIR/raw_new_FITS/" || exit 1
 done
done < <(upload_image_dirs "${REPORTED_IMAGES[3]}")


# Function to plate-solve an image, generate finding charts, and copy results
# Arguments: $1 = input file path, $2 = destination subdir (reference_platesolved_FITS or new_platesolved_FITS)
# Sets global: PROCESS_IMAGE_CHARTS_BASENAME
process_image() {
 local INPUTFILE="$1"
 local DEST_SUBDIR="$2"
 check_file_exists "$INPUTFILE"
 local INPUTFILE_BASENAME=${INPUTFILE##*/}
 local WCS_INPUTFILE=wcs_${INPUTFILE_BASENAME#wcs_}
 WCS_INPUTFILE=${WCS_INPUTFILE%.fz}
 if [[ "$INPUTFILE_BASENAME" != wcs_* ]];then
  # The reference directory may have a solved sibling of the report image.
  local PRESOLVED_INPUTFILE
  for PRESOLVED_INPUTFILE in "${INPUTFILE%/*}/$WCS_INPUTFILE" "${INPUTFILE%/*}/$WCS_INPUTFILE.fz" ;do
   [ -f "$PRESOLVED_INPUTFILE" ] || continue
   INPUTFILE="$PRESOLVED_INPUTFILE"
   break
  done
 fi
 if [[ "${INPUTFILE##*/}" == wcs_* ]];then
  # Use the archived WCS directly. Unpack into the disposable VaST copy.
  if [[ "$INPUTFILE" == *.fz ]];then
   util/funpack -O "$WCS_INPUTFILE" "$INPUTFILE" || exit 1
  elif [ ! "$INPUTFILE" -ef "$WCS_INPUTFILE" ];then
   cp -v "$INPUTFILE" "$WCS_INPUTFILE" || exit 1
  fi
 elif ! util/wcs_image_calibration.sh "$INPUTFILE" ;then
  echo "ERROR running util/wcs_image_calibration.sh $INPUTFILE"
  exit 1
 fi
 check_file_exists "$WCS_INPUTFILE"
 cp -v "$WCS_INPUTFILE" "$OUTPUT_DIR"/"$DEST_SUBDIR"
 util/make_finding_chart_script.sh "$WCS_INPUTFILE" "$TARET_RA" "$TARET_DEC"
 if [ $? -ne 0 ];then
  echo "ERROR running util/make_finding_chart_script.sh $WCS_INPUTFILE $TARET_RA $TARET_DEC"
  exit 1
 fi
 check_file_exists r_"$WCS_INPUTFILE"
 cp -v r_"$WCS_INPUTFILE" "$OUTPUT_DIR"/resampled_FITS
 # Return the charts basename via global variable
 PROCESS_IMAGE_CHARTS_BASENAME="${WCS_INPUTFILE#wcs_}"
 PROCESS_IMAGE_CHARTS_BASENAME="${PROCESS_IMAGE_CHARTS_BASENAME//./_}"
}

# make plate solved and resampled FITS images and finder charts
# Image 1,2 = reference; Image 3,4 = new
IMAGE_DEST_DIRS=( reference_platesolved_FITS reference_platesolved_FITS new_platesolved_FITS new_platesolved_FITS )
CHARTS_BASENAMES=()
for IMG_IDX in 0 1 2 3 ;do
 process_image "${IMAGE_FILES[$IMG_IDX]}" "${IMAGE_DEST_DIRS[$IMG_IDX]}"
 CHARTS_BASENAMES+=( "$PROCESS_IMAGE_CHARTS_BASENAME" )
done
CHARTS_REF1_BASENAME="${CHARTS_BASENAMES[0]}"
CHARTS_REF2_BASENAME="${CHARTS_BASENAMES[1]}"
CHARTS_NEW1_BASENAME="${CHARTS_BASENAMES[2]}"
CHARTS_NEW2_BASENAME="${CHARTS_BASENAMES[3]}"

# Combine the finder charts into one image (note the '*' symbols meaning the command will work only if you have a single transient in that field)
#
REF_BASENAMES=( "$CHARTS_REF1_BASENAME" "$CHARTS_REF2_BASENAME" )
NEW_BASENAMES=( "$CHARTS_NEW1_BASENAME" "$CHARTS_NEW2_BASENAME" )
# With target mark: pixel sizes 0032, 0064, 0128
for PPPP in 0032 0064 0128 ;do
 for R in 1 2 ;do
  for N in 1 2 ;do
   montage finder_"$PPPP"pix_r_wcs_"${REF_BASENAMES[$R-1]}"__*pix.png finder_"$PPPP"pix_r_wcs_"${NEW_BASENAMES[$N-1]}"__*pix_nofov.png -tile 2x1 -geometry +0+0 -border 1 -bordercolor white finder_chart_"$PPPP"pix_targetmark_v"$R""$N".png
  done
 done
done
# Without target mark: pixel sizes 0020, 0032, 0064, 0128
for PPPP in 0020 0032 0064 0128 ;do
 for R in 1 2 ;do
  for N in 1 2 ;do
   montage finder_"$PPPP"pix_r_wcs_"${REF_BASENAMES[$R-1]}"__*pix_notargetmark.png finder_"$PPPP"pix_r_wcs_"${NEW_BASENAMES[$N-1]}"__*pix_nofov_notargetmark.png -tile 2x1 -geometry +0+0 -border 1 -bordercolor white finder_chart_"$PPPP"pix_v"$R""$N".png
  done
 done
done

# Create GIF animation
#
for PPPP in 0020 0032 0064 0128 ;do
 for R in 1 2 ;do
  for N in 1 2 ;do
   convert -delay 50 -loop 0 finder_"$PPPP"pix_r_wcs_"${REF_BASENAMES[$R-1]}"__*pix_notargetmark.png finder_"$PPPP"pix_r_wcs_"${NEW_BASENAMES[$N-1]}"__*pix_notargetmark.png animation_"$PPPP"pix_v"$R""$N".gif
  done
 done
done

# save visual inspection plots
mv -v *.png "$OUTPUT_DIR"/finder_charts_PNG
mv -v *.gif "$OUTPUT_DIR"/animation_GIF

#
echo "###############################
The files are saved to: $OUTPUT_DIR
###############################"

ARCHIVE_NAME="$OUTPUT_DIR".tar.gz
# Remove any stale archives from older runs (bzip2 leftover from before
# this script switched compressors, and any leftover .tar.gz of the same
# name).
rm -f "$OUTPUT_DIR".tar.bz2 "$ARCHIVE_NAME"
# Prefer pigz (parallel gzip) when available; fall back to plain gzip.
# Both produce a standard .tar.gz that gunzip/tar -xzf can read.
if command -v pigz &>/dev/null ;then
 tar -cf - "$OUTPUT_DIR" | pigz > "$ARCHIVE_NAME"
else
 tar -czf "$ARCHIVE_NAME" "$OUTPUT_DIR"
fi

ls -lhdt "$OUTPUT_DIR" "$ARCHIVE_NAME"
echo "###############################
Full path to the archive file:
$PWD/$ARCHIVE_NAME
###############################"

