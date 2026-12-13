#!/usr/bin/env bash

# VaST calls this after cleaning old catalogs and writing
# vast_images_catalogs.log, before starting the SExtractor workers.
# The nightly shared cache uses VAST_SEXTRACTOR_CACHE_DIR, the MD5 of
# default.sex, and FITS basenames (which are unique in ordinary NMW runs).
# The artificial-star driver uses a separate invocation-private cache for
# the explicitly selected reference paths. The factory calls this helper
# again with --save-references to save those catalogs after extraction.

# The artificial-star driver keeps a separate, private cache for one simulation.
# The factory supplies full image paths for the two references only. In
# particular, an injection can have the same basename as a cached reference.
artstar_reference_keys() (
 set -o pipefail
 local flag_option="$1"
 shift
 local -a hash_command
 if command -v sha256sum >/dev/null 2>&1; then
  hash_command=(sha256sum)
 elif command -v shasum >/dev/null 2>&1; then
  hash_command=(shasum -a 256)
 else
  return 0
 fi

 # VaST looks for sex on PATH with its own lib/bin as a fallback.
 local sex_path config_files config_data config_hash image image_hash key file digest
 sex_path=$(PATH="$PATH:lib/bin" type -P sex) || return 0
 [ -r default.sex ] && [ -r default.param ] && [ -r autodetect_aper.param ] || return 0

 # Include the ancillary files that affect extraction and aperture selection.
 # Use an explicit missing marker so creating or removing an input invalidates
 # a previous entry. Unresolved config substitutions use normal extraction.
 config_files=$(awk '
  { sub(/#.*/, "") }
  toupper($1) ~ /^(ASSOC_NAME|DGEO_IMAGE|FILTER_NAME|FLAG_IMAGE|PSF_NAME|SOM_NAME|STARNNW_NAME|WEIGHT_IMAGE)$/ {
   for (i = 2; i <= NF; i++) {
    n = split($i, names, ",")
    for (j = 1; j <= n; j++)
     if (names[j] != "") print names[j]
   }
  }
 ' default.sex) || return 0
 config_data=$(
  printf 'flag mode %s\n' "$flag_option"
  while IFS= read -r file; do
   [ -n "$file" ] || continue
   if [[ "$file" == *'$'* || "$file" == *'"'* || "$file" == *"'"* ||
         "$file" == *'['* || "$file" == *']'* ]]; then
    exit 1
   fi
   digest=missing
   if [ -f "$file" ]; then
    digest=$("${hash_command[@]}" < "$file") || exit 1
    digest="${digest%% *}"
   fi
   printf '%s %s\n' "$digest" "$file"
  done <<EOF
./vast
$sex_path
default.sex
default.param
autodetect_aper.param
default_flag.param
autodetect_aper_flag.param
bad_region.lst
default.conv
default.nnw
$config_files
EOF
 ) || return 0
 config_hash=$(printf '%s' "$config_data" | "${hash_command[@]}") || return 0

 for image in "$@"; do
  [ -f "$image" ] || continue
  image_hash=$("${hash_command[@]}" < "$image") || continue
  key=$(printf '%s\0%s\0%s' "${config_hash%% *}" "$image" "${image_hash%% *}" | "${hash_command[@]}") || continue
  printf '%s %s\n' "${key%% *}" "$image"
 done
)

# Simulated discovery files are rewritten under the same names. A direct
# invocation without a private cache must also bypass the shared name cache.
if [ "$THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH" = "1" ]; then
 [ -d "$NMW_ARTSTAR_REFERENCE_CACHE_DIR" ] && [ -n "$NMW_ARTSTAR_REFERENCE_CACHE_PATHS" ] &&
  [ -f vast_images_catalogs.log ] || exit 0
 CACHE_MANIFEST="$NMW_ARTSTAR_REFERENCE_CACHE_DIR/reference-keys"
 {
  IFS= read -r FIRST_REF_PATH
  IFS= read -r SECOND_REF_PATH
 } <<< "$NMW_ARTSTAR_REFERENCE_CACHE_PATHS"
 CURRENT_REFERENCE_KEYS=$(artstar_reference_keys "$NMW_ARTSTAR_REFERENCE_CACHE_FLAG_OPTION" "$FIRST_REF_PATH" "$SECOND_REF_PATH")
 case "$1" in
  --save-references)
   # Recheck the inputs after extraction so a change while VaST was running
   # cannot publish a catalog under the old reference identity.
   SAVE_REFERENCES=yes
   ;;
  '')
   SAVE_REFERENCES=no
   # Record which identities were valid at extraction time. The factory and
   # VaST run serially within this private directory.
   printf '%s\n' "$CURRENT_REFERENCE_KEYS" > "$CACHE_MANIFEST" || exit 0
   ;;
  *) exit 0 ;;
 esac
 [ -s "$CACHE_MANIFEST" ] || exit 0
 while read -r CATALOG_NAME FITS_IMAGE_PATH; do
  # Match the exact path in VaST's mapping, regardless of its catalog index.
  CACHE_KEY=$(while read -r KEY REF_PATH; do
   if [ "$REF_PATH" = "$FITS_IMAGE_PATH" ]; then
    printf '%s\n' "$KEY"
    break
   fi
  done < "$CACHE_MANIFEST")
  [[ "$CACHE_KEY" =~ ^[0-9a-f]{64}$ ]] || continue
  CACHED_CAT="$NMW_ARTSTAR_REFERENCE_CACHE_DIR/${CACHE_KEY}.cat"
  CACHED_APERTURE="${CACHED_CAT}.aperture"

  if [ "$SAVE_REFERENCES" = yes ]; then
   [ -s "$CATALOG_NAME" ] && [ -s "${CATALOG_NAME}.aperture" ] || continue
   grep -Fqx -- "$CACHE_KEY $FITS_IMAGE_PATH" <<< "$CURRENT_REFERENCE_KEYS" || continue
   [ -s "$CACHED_CAT" ] && [ -s "$CACHED_APERTURE" ] && continue
   # This cache has one writer. Publish the aperture first so a failed copy
   # can never leave a new catalog that VaST might use without its aperture.
   if cp "${CATALOG_NAME}.aperture" "${CACHED_APERTURE}.tmp.$$" &&
      cp "$CATALOG_NAME" "${CACHED_CAT}.tmp.$$" &&
      mv "${CACHED_APERTURE}.tmp.$$" "$CACHED_APERTURE" &&
      mv "${CACHED_CAT}.tmp.$$" "$CACHED_CAT"; then
    echo "SExtractor catalog cache: saved $FITS_IMAGE_PATH in private reference cache"
   else
    rm -f "${CACHED_APERTURE}.tmp.$$" "${CACHED_CAT}.tmp.$$"
   fi
  elif [ -s "$CACHED_CAT" ] && [ -s "$CACHED_APERTURE" ]; then
   [ -e "$CATALOG_NAME" ] && continue
   if cp "$CACHED_APERTURE" "${CATALOG_NAME}.aperture" &&
      cp "$CACHED_CAT" "$CATALOG_NAME" &&
      touch "$CATALOG_NAME" "${CATALOG_NAME}.aperture"; then
    echo "SExtractor catalog cache: restored $FITS_IMAGE_PATH from private reference cache" >&2
   else
    rm -f "$CATALOG_NAME" "${CATALOG_NAME}.aperture"
   fi
  fi
 done < vast_images_catalogs.log
 exit 0
fi

# Only the private simulation cache has a save operation.
[ "$#" -eq 0 ] || exit 0

# Exit silently if cache directory is not configured or does not exist
if [ -z "$VAST_SEXTRACTOR_CACHE_DIR" ] || [ ! -d "$VAST_SEXTRACTOR_CACHE_DIR" ]; then
 exit 0
fi

# Both files must exist at this point (called after write_images_catalogs_logfile)
if [ ! -f default.sex ] || [ ! -f vast_images_catalogs.log ]; then
 exit 0
fi

# Compute MD5 hash of default.sex to find the right cache subdirectory.
# Portable: Linux has md5sum, macOS/FreeBSD have md5 -r.
if command -v md5sum > /dev/null 2>&1 ; then
 CONFIG_HASH=$(md5sum default.sex | awk '{print $1}')
elif command -v md5 > /dev/null 2>&1 ; then
 CONFIG_HASH=$(md5 -r default.sex | awk '{print $1}')
else
 # No md5 tool available — cannot identify cache subdirectory
 exit 0
fi

if [ -z "$CONFIG_HASH" ]; then
 exit 0
fi

CACHE_SUBDIR="$VAST_SEXTRACTOR_CACHE_DIR/$CONFIG_HASH"
if [ ! -d "$CACHE_SUBDIR" ]; then
 exit 0
fi

# Read vast_images_catalogs.log and restore cached catalogs.
# Each line has the format: imageNNNNN.cat /path/to/fits_image.fits
while read -r CATALOG_NAME FITS_IMAGE_PATH ; do
 FITS_BASENAME=$(basename "$FITS_IMAGE_PATH")
 CACHED_CAT="$CACHE_SUBDIR/${FITS_BASENAME}.cat"
 CACHED_APR="$CACHE_SUBDIR/${FITS_BASENAME}.cat.aperture"
 if [ -f "$CACHED_CAT" ] && [ -f "$CACHED_APR" ]; then
  cp "$CACHED_CAT" "$CATALOG_NAME"
  cp "$CACHED_APR" "${CATALOG_NAME}.aperture"
  # Touch so mtime is newer than default.sex — this is what makes
  # find_catalog_in_vast_images_catalogs_log() skip SExtractor.
  touch "$CATALOG_NAME" "${CATALOG_NAME}.aperture"
  echo "SExtractor catalog cache: restored ${FITS_BASENAME} catalog from cache" >&2
 fi
done < vast_images_catalogs.log
