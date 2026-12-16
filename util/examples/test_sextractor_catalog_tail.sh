#!/usr/bin/env bash
# Check how src/parse_sextractor_catalog.h reads the columns after MAG_AUTO
# (external flag, PSF-fitting chi2) for every catalog layout the bundled
# SExtractor writes with VaST's parameter files. Compiles a tiny probe with
# the compiler VaST was built with; no images, catalogs or network needed.
set -eu
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CC=$("$ROOT/lib/find_gcc_compiler.sh")
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-catalog-tail.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
cd "$WORK"

cat > probe.c << 'EOF'
#include <stdio.h>
#include "vast_limits.h"
#include "parse_sextractor_catalog.h"
int main( void ) {
 char line[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT];
 int number, se_flag, ext_flag;
 double flux, flux_err, mag, mag_err, x, y, a, a_err, b, b_err, chi2;
 float fp[NUMBER_OF_FLOAT_PARAMETERS];
 while ( NULL != fgets( line, MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT, stdin ) ) {
  if ( 0 != parse_sextractor_catalog_string( line, &number, &flux, &flux_err, &mag, &mag_err, &x, &y, &a, &a_err, &b, &b_err, &se_flag, &ext_flag, &chi2, fp ) ) {
   printf( "parse error\n" );
   continue;
  }
  printf( "%d %d %g\n", number, ext_flag, chi2 );
 }
 return 0;
}
EOF
"$CC" -o probe probe.c -I "$ROOT/src" -lm

# The first 24 columns (NUMBER ... MAG_AUTO) are the same in every layout.
# Tails, as SExtractor writes them: IMAFLAGS_ISO is "%9u", CHI2_PSF "%9.4g"
# (no decimal point for 0 and 1000-9999), the PSF context columns that
# SExtractor 2.25.2 appends (XWIN_IMAGE YWIN_IMAGE of default.psfex) "%11.4f".
# Expected: line number, external flag, chi2 (1 = no PSF fit).
HEAD='424651.5 324.5369 -14.0701 -14.0665 -14.0218 -14.0982 -14.1200 -14.1351 0.0008 0.0009 0.0009 0.0009 0.0009 0.0009 446.9002 43.7102 1.923 0.00398 1.778 0.00372 0 2.94 -14.1865'
n=0
: > catalog
: > expected
add() {
 n=$((n+1))
 printf '%10d %s %s\n' "$n" "$HEAD" "$1" >> catalog
 echo "$n $2" >> expected
}
add '' '0 1'                                 # default.param
add '        4' '4 1'                        # default_flag.param
add '      1.5' '0 1.5'                      # PSF, no context (SExtractor 2.19.5 or PSFVAR_DEGREES 0)
add '        4       1.5' '4 1.5'            # the same with a flag image
add '      1.5    446.9037     43.7099' '0 1.5'               # PSF, SExtractor 2.25.2: chi2 and the two context columns
add '        4       1.5    446.9037     43.7099' '4 1.5'     # the same with a flag image
add '        0    446.9037     43.7099' '0 0'                 # chi2 printed as "0"
add '     1234    446.9037     43.7099' '0 1234'              # chi2 printed without a decimal point
add '        0         0    446.9037     43.7099' '0 0'
add '        2      1234    446.9037     43.7099' '2 1234'
add '9.523e-14' '0 9.523e-14'
add '        0      1234' '0 1234'
# A line without a good measurement never gets a flag or a chi2
printf '%10d %s %s\n' 13 "-1.0${HEAD#424651.5}" '        4       1.5    446.9037     43.7099' >> catalog
echo '13 0 1' >> expected

./probe < catalog > result
if ! cmp -s result expected ;then
 echo 'FAIL: catalog tail parsed as (line, external flag, chi2):' >&2
 paste result expected | awk '{ got= $1 " " $2 " " $3; want= $4 " " $5 " " $6; mark= ""; if ( got != want ) mark= "   <- expected " $5 " " $6; print got mark }' >&2
 exit 1
fi
echo 'PASS SExtractor catalog tail layouts'
