#!/usr/bin/env bash
set -euo pipefail

VAST_ROOT=$(cd "$(dirname "$0")/../.." && pwd -P)
CACHE_HELPER="$VAST_ROOT/lib/restore_cached_sextractor_catalogs.sh"
TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/vast-reference-cache-test.XXXXXXXX")
trap 'rm -rf "$TEST_DIR"' EXIT
cd "$TEST_DIR"

mkdir -p refs/a refs/b discovery private shared lib/bin
printf 'reference A\n' > refs/a/same.fits
printf 'reference B\n' > refs/b/same.fits
printf 'first draw\n' > discovery/same.fits
printf 'DETECT_THRESH 3\nFILTER_NAME filter.conv\n' > default.sex
printf 'fixed filter\n' > filter.conv
printf 'X_IMAGE\n' > default.param
cp default.param autodetect_aper.param
printf '#!/bin/sh\n' > lib/bin/sex
chmod +x lib/bin/sex

export THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH=1
export NMW_ARTSTAR_REFERENCE_CACHE_DIR="$TEST_DIR/private"
export NMW_ARTSTAR_REFERENCE_CACHE_PATHS=$'refs/a/same.fits\nrefs/b/same.fits'
export NMW_ARTSTAR_REFERENCE_CACHE_FLAG_OPTION=--noflagimage
export VAST_SEXTRACTOR_CACHE_DIR="$TEST_DIR/shared"

clear_catalogs() {
 rm -f image*.cat image*.cat.aperture
}

write_pair() {
 printf '%s\n' "$2" > "$1"
 printf '%s\n' "$3" > "$1.aperture"
}

check_pair() {
 [ "$(cat "$1")" = "$2" ] && [ "$(cat "$1.aperture")" = "$3" ]
}

cat > vast_images_catalogs.log <<'EOF'
image00001.cat refs/a/same.fits
image00002.cat refs/b/same.fits
image00003.cat discovery/same.fits
EOF

"$CACHE_HELPER"
[ ! -e image00001.cat ]
[ ! -e image00002.cat ]
[ ! -e image00003.cat ]
write_pair image00001.cat catalog-a 3.2
write_pair image00002.cat catalog-b 4.8
write_pair image00003.cat first-draw 5.5
"$CACHE_HELPER" --save-references
[ "$(find private -name '*.cat' | wc -l)" -eq 2 ]
cat > vast_images_catalogs.log <<'EOF'
image00001.cat discovery/same.fits
image00002.cat refs/b/same.fits
image00003.cat refs/a/same.fits
EOF

printf 'fresh draw\n' > discovery/same.fits
clear_catalogs
"$CACHE_HELPER"
check_pair image00002.cat catalog-b 4.8
check_pair image00003.cat catalog-a 3.2
[ ! -e image00001.cat ]
[ ! -e image00001.cat.aperture ]
printf 'References reused after index changes, leaving the same-basename injection uncached\n'

clear_catalogs
changed=$(awk '$2 == "refs/b/same.fits" {print $1}' private/reference-keys)
mv "private/$changed.cat.aperture" "private/$changed.saved"
"$CACHE_HELPER"
check_pair image00003.cat catalog-a 3.2
[ ! -e image00002.cat ]
[ ! -e image00002.cat.aperture ]
mv "private/$changed.saved" "private/$changed.cat.aperture"

clear_catalogs
mv refs/b/same.fits refs/b/backup
"$CACHE_HELPER"
check_pair image00003.cat catalog-a 3.2
[ ! -e image00002.cat ]
printf 'reference C\n' > refs/b/same.fits
touch -r refs/b/backup refs/b/same.fits
clear_catalogs
"$CACHE_HELPER"
check_pair image00003.cat catalog-a 3.2
[ ! -e image00002.cat ]
write_pair image00002.cat catalog-c 6.1
printf 'reference D\n' > refs/b/same.fits
"$CACHE_HELPER" --save-references
[ "$(find private -name '*.cat' | wc -l)" -eq 2 ]
mv refs/b/backup refs/b/same.fits
printf 'Missing apertures and missing or changed images bypassed the cache without blocking other references\n'

for input in default.sex default.param filter.conv; do
 cp "$input" "$input.orig"
 printf '# edit\n' >> "$input"
 clear_catalogs
 "$CACHE_HELPER"
 [ ! -e image00002.cat ]
 [ ! -e image00003.cat ]
 mv "$input.orig" "$input"
done
printf 'Changed extraction config, parameter list and filter all invalidated entries\n'

if command -v md5sum >/dev/null 2>&1; then
 config_hash=$(md5sum default.sex | awk '{print $1}')
else
 config_hash=$(md5 -r default.sex | awk '{print $1}')
fi
mkdir "shared/$config_hash"
write_pair "shared/$config_hash/same.fits.cat" legacy-global 8.0
clear_catalogs
THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH=1 "$CACHE_HELPER"
[ ! -e image00001.cat ]
check_pair image00002.cat catalog-b 4.8
clear_catalogs
NMW_ARTSTAR_REFERENCE_CACHE_DIR="" "$CACHE_HELPER"
[ ! -e image00001.cat ]
[ ! -e image00002.cat ]
THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH="" "$CACHE_HELPER" --save-references
[ ! -e image00001.cat ]
THIS_IS_ARTIFICIAL_STAR_TEST_DO_NO_ONLINE_VSX_SEARCH="" "$CACHE_HELPER"
check_pair image00001.cat legacy-global 8.0
printf 'Private mode bypassed the basename cache and the legacy shared mode still restored it\n'

mkdir -p driver-input util
cat > util/clean_data.sh <<'EOF'
#!/usr/bin/env bash
test -z "$VAST_SEXTRACTOR_CACHE_DIR" || exit 1
if [ "$NMW_ARTSTAR_REFERENCE_CACHE" = no ]; then
 test -z "$NMW_ARTSTAR_REFERENCE_CACHE_DIR" || exit 1
 printf 'disabled\n' > cache-disabled.dat
else
 test -d "$NMW_ARTSTAR_REFERENCE_CACHE_DIR" || exit 1
 printf '%s\n' "$NMW_ARTSTAR_REFERENCE_CACHE_DIR" > created-cache.dat
fi
EOF
chmod +x util/clean_data.sh
if TMPDIR="$TEST_DIR" NMW_ARTSTAR_REFERENCE_CACHE=yes \
 "$VAST_ROOT/util/artificial_star_test_for_transient_search/run_artificial_star_test.sh" driver-input > driver.log 2>&1; then
 echo "Expected the driver to exit early without input FITS files" >&2
 exit 1
fi
created=$(cat created-cache.dat)
[ ! -e "$created" ]
[ -d "$TEST_DIR/private" ]
[ -d "$TEST_DIR/shared" ]
printf 'Driver created a separate cache and cleaned up only its own directory on exit\n'
if TMPDIR="$TEST_DIR" NMW_ARTSTAR_REFERENCE_CACHE=no \
 "$VAST_ROOT/util/artificial_star_test_for_transient_search/run_artificial_star_test.sh" driver-input > driver.log 2>&1; then
 echo "Expected the driver to exit early without input FITS files" >&2
 exit 1
fi
[ -s cache-disabled.dat ]
printf 'Explicit cache opt-out left both cache modes disabled for the simulation\n'
