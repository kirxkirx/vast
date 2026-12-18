#!/usr/bin/env bash
# Offline checks of what VaST reads from unusual image headers, on images
# made here: the gain passed to SExtractor (src/guess_saturation_limit.c)
# and the Kourovka SBG date fallback (src/kourovka_sbg_date.c).
set -eu
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
GUESS="$ROOT/lib/guess_saturation_limit_main"
GET_IMAGE_DATE="$ROOT/util/get_image_date"
SEX="$ROOT/lib/bin/sex"
if [ ! -x "$SEX" ];then
 SEX=$(command -v sex) || { echo 'FAIL: no SExtractor' >&2; exit 1; }
fi
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-header-guesses.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
cd "$WORK"

fail() {
 echo "FAIL: $*" >&2
 exit 1
}

# Write a FITS image: $1 is the file name, the other arguments are extra
# header cards. The 128x128 16-bit image has a noisy sky and a few stars, the
# same pixels for every file. No byte is zero, so every awk can print it.
make_image() {
 local name=$1 card
 shift
 {
  for card in 'SIMPLE  =                    T' 'BITPIX  =                   16' \
              'NAXIS   =                    2' 'NAXIS1  =                  128' \
              'NAXIS2  =                  128' "$@" 'END' ;do
   printf '%-80s' "$card"
  done
 } > header
 head -c "$(( ( $(wc -c < header) + 2879 ) / 2880 * 2880 - $(wc -c < header) ))" /dev/zero | tr '\0' ' ' > pad
 awk 'BEGIN {
  srand( 1 )
  nstar= split( "20 30 15000 60 25 6000 100 40 2500 35 90 12000 70 75 4000 105 100 800 25 110 9000 90 15 1500", s, " " ) / 3
  for ( y= 1; y <= 128; y++ ) {
   for ( x= 1; x <= 128; x++ ) {
    v= 1000 + 20 * ( rand() + rand() + rand() - 1.5 ) * 2
    for ( k= 0; k < nstar; k++ ) {
     dx= x - s[3 * k + 1]
     dy= y - s[3 * k + 2]
     if ( dx * dx + dy * dy < 100 )
      v+= s[3 * k + 3] * exp( -( dx * dx + dy * dy ) / ( 2 * 1.6 * 1.6 ) )
    }
    v= int( v )
    if ( v % 256 == 0 )
     v++
    printf "%c%c", int( v / 256 ), v % 256
   }
  }
 }' > data
 cat header pad data > "$name"
 # pad the data unit to a whole number of 2880-byte blocks
 head -c "$(( ( 128 * 128 * 2 + 2879 ) / 2880 * 2880 - 128 * 128 * 2 ))" /dev/zero | tr '\0' '\1' >> "$name"
}

# guess_gain() reads default.sex in the current directory: GAIN 5.0 is the
# default value that lets it look at the image header.
cp "$ROOT/default.sex.ccd_example" default.sex
cp "$ROOT/default.conv" "$ROOT/default.nnw" .
printf 'NUMBER\nX_IMAGE\nY_IMAGE\nFLUX_APER(1)\nFLUXERR_APER(1)\n' > gain.param
DATE="DATE-OBS= '2026-12-01T03:00:00'"
EXPTIME='EXPTIME =                 60.0'
make_image egain_gain.fits "$DATE" "$EXPTIME" 'EGAIN   =                 0.38 / Electronic gain in e-/ADU' \
                           'GAIN    =                   30 / Sensor gain'
make_image egain_only.fits "$DATE" "$EXPTIME" 'EGAIN   =                 0.38 / Electronic gain in e-/ADU'
make_image gain_switch.fits "$DATE" "$EXPTIME" 'GAIN    =                    2 / Gain switch position' \
                            'CCDSENS =                  1.5 / e-/ADU'
make_image gain_negative.fits "$DATE" "$EXPTIME" 'GAIN    =                 -1.0 / not a gain' \
                              'CCDSENS =                  1.5 / e-/ADU'
make_image gain_good.fits "$DATE" "$EXPTIME" 'GAIN    =                 1.75 / ADU conversion factor [electrons/ADU]'

# The gain VaST chooses, and the GAIN_KEY that keeps SExtractor from
# replacing it with the GAIN keyword of the header
ARGS=$("$GUESS" egain_gain.fits 2> guess.log) || fail "guess_saturation_limit_main egain_gain.fits"
echo "$ARGS" | grep -q -- '-GAIN 0.380 -GAIN_KEY nogain ' || fail "EGAIN+GAIN: $ARGS"
ARGS_EGAIN_ONLY=$("$GUESS" egain_only.fits 2>> guess.log) || fail "guess_saturation_limit_main egain_only.fits"
OUT=$("$GUESS" gain_switch.fits 2>> guess.log) || fail "guess_saturation_limit_main gain_switch.fits"
echo "$OUT" | grep -q -- '-GAIN 1.500 ' || fail "a gain switch position was taken as the gain: $OUT"
OUT=$("$GUESS" gain_negative.fits 2>> guess.log) || fail "guess_saturation_limit_main crashed on a negative GAIN"
echo "$OUT" | grep -q -- '-GAIN 1.500 ' || fail "negative GAIN: $OUT"
OUT=$("$GUESS" gain_good.fits 2>> guess.log) || fail "guess_saturation_limit_main gain_good.fits"
echo "$OUT" | grep -q -- '-GAIN 1.750 ' || fail "a good GAIN keyword was rejected: $OUT"

# A floating-point image rescaled to [0,1] (PixInsight writes calibrated frames like this)
# keeps the EGAIN of the original 16-bit data, which does not describe its pixel values:
# VaST must pass gain 0. The same image left in ADU must keep its EGAIN. The CFITSIO pixel
# filter writes BITPIX = -32 and copies the header.
"$ROOT/util/fitscopy" 'egain_only.fits[pixr X/65535.]' egain_normalized.fits >> fitscopy.log 2>&1 || fail "fitscopy could not make egain_normalized.fits"
"$ROOT/util/fitscopy" 'egain_only.fits[pixr X*1.]' egain_float_adu.fits >> fitscopy.log 2>&1 || fail "fitscopy could not make egain_float_adu.fits"
OUT=$("$GUESS" egain_normalized.fits 2>> guess.log) || fail "guess_saturation_limit_main egain_normalized.fits"
echo "$OUT" | grep -q -- '-GAIN 0.000 -GAIN_KEY nogain ' || fail "the EGAIN of a [0,1] floating-point image was used: $OUT"
OUT=$("$GUESS" egain_float_adu.fits 2>> guess.log) || fail "guess_saturation_limit_main egain_float_adu.fits"
echo "$OUT" | grep -q -- '-GAIN 0.380 -GAIN_KEY nogain ' || fail "the EGAIN of a floating-point image in ADU was not used: $OUT"

# SExtractor must measure the EGAIN+GAIN image with the gain VaST chose,
# exactly like the image without the GAIN keyword. The run without
# -GAIN_KEY shows that this SExtractor would read the header GAIN, so the
# comparison can fail.
# shellcheck disable=SC2086
"$SEX" -c default.sex $ARGS -PARAMETERS_NAME gain.param -CATALOG_NAME both.cat egain_gain.fits > sex.log 2>&1
# shellcheck disable=SC2086
"$SEX" -c default.sex $ARGS_EGAIN_ONLY -PARAMETERS_NAME gain.param -CATALOG_NAME egain.cat egain_only.fits >> sex.log 2>&1
"$SEX" -c default.sex -GAIN 0.380 -PARAMETERS_NAME gain.param -CATALOG_NAME header.cat egain_gain.fits >> sex.log 2>&1
test "$(grep -c -v '^#' egain.cat)" -ge 5 || fail "too few sources detected"
cmp -s both.cat egain.cat || fail "SExtractor did not use the gain chosen by VaST"
if cmp -s header.cat egain.cat ;then
 fail "SExtractor ignored the header GAIN even without GAIN_KEY - the check above proves nothing"
fi

# Kourovka SBG: the date and exposure come from non-standard text cards.
make_image sbg_good.fits 'Date                24.06.2015' 'ExpTime, sec       = 60.000' \
                         'UTC1, h:m:s =      21:15:33.12'
# A 0xFF byte before the cards used to end the reading of the header as EOF.
make_image sbg_ff.fits "COMMENT $(printf '\377')" 'Date                24.06.2015' \
                       'ExpTime, sec       = 60.000' 'UTC1, h:m:s =      21:15:33.12'
# An unparsable time used to leave the hour, minute and second uninitialized.
make_image sbg_badtime.fits 'Date                24.06.2015' 'ExpTime, sec       = 60.000' \
                            'UTC1, h:m:s =      unknown'
for IMAGE in sbg_good.fits sbg_ff.fits ;do
 "$GET_IMAGE_DATE" "$IMAGE" > date.log 2>&1 || true
 grep -q 'Kourovka SBG camera! start=2015-06-24T21:15:33.1200 exp=60.0' date.log || fail "$IMAGE: SBG date not recognized"
done
"$GET_IMAGE_DATE" sbg_badtime.fits > date.log 2>&1 || true
grep -q "No, it's not a Kourovka SBG camera image" date.log || fail 'an unparsable SBG time was accepted'
echo 'PASS image header gain and date guesses'
