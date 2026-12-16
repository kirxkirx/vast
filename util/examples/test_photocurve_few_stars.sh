#!/usr/bin/env bash
# Magnitude calibration with too few comparison stars or a degenerate star set.
# fit_photocurve() (four parameters) used to abort the program with fewer than
# four stars (GSL "insufficient data points, n < p") or, with the GSL error
# handler switched off as in vast, crash it; wpolyfit() (parabola) and
# wlinearfit() (line) returned success with zero or non-finite coefficients for
# fewer than 3 and 2 points, which left every magnitude of the image NaN or 0.
# Check that all three refuse such input without touching the coefficients,
# still fit enough points, that fit_coefficients_are_finite() (the test vast
# uses to drop an image, ERROR05) catches a degenerate fit that reports
# success, and that lib/fit_photocurve reports a failure with an exit code.
# Uses the compiler and the GSL VaST was built with; no images, catalogs or
# network needed.
set -eu
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CC=$("$ROOT/lib/find_gcc_compiler.sh")
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vast-photocurve.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
cd "$WORK"

fail() {
 echo "FAIL: $*" >&2
 exit 1
}

cat > probe.c << 'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <gsl/gsl_errno.h>
#include "photocurve.h"
#include "wpolyfit.h"
// Print one line per check: the function, the number of points and the result.
// The result is "refused" (non-zero return, coefficients untouched), "fitted"
// (zero return, finite coefficients), or anything else for a broken case.
static void report( const char *name, int n, int rc, double *c, int ncoeff ) {
 int i, untouched= 1;
 for ( i= 0; i < ncoeff; i++ ) {
  if ( c[i] != -99.0 ) {
   untouched= 0;
  }
 }
 if ( rc != 0 && untouched == 1 ) {
  printf( "%s %d refused\n", name, n );
 } else if ( rc == 0 && fit_coefficients_are_finite( c, ncoeff ) == 1 ) {
  printf( "%s %d fitted\n", name, n );
 } else {
  printf( "%s %d rc=%d untouched=%d finite=%d\n", name, n, rc, untouched, fit_coefficients_are_finite( c, ncoeff ) );
 }
}
int main( int argc, char **argv ) {
 double x[10], y[10], e[10], c[10];
 double inf_or_nan[3];
 int i, n, type= 0;
 if ( atoi( argv[1] ) == 1 ) {
  gsl_set_error_handler_off();
 }
 for ( i= 0; i < 10; i++ ) {
  x[i]= -12.0 + 0.8 * i;
  y[i]= x[i] + 25.0 + 0.002 * x[i] * x[i];
  e[i]= 0.02;
 }
 for ( n= 1; n <= 5; n++ ) {
  for ( i= 0; i < 10; i++ )
   c[i]= -99.0;
  report( "fit_photocurve", n, fit_photocurve( x, y, e, n, c, &type, NULL ), c, 4 );
  for ( i= 0; i < 10; i++ )
   c[i]= -99.0;
  report( "wpolyfit", n, wpolyfit( x, y, e, n, c, NULL ), c, 3 );
  for ( i= 0; i < 10; i++ )
   c[i]= -99.0;
  report( "wlinearfit", n, wlinearfit( x, y, e, n, c, NULL ), c, 2 );
 }
 // A degenerate set that a fit accepts: two stars of the same instrumental
 // magnitude give the robust line an infinite slope with a success code
 x[1]= x[0];
 for ( i= 0; i < 10; i++ )
  c[i]= -99.0;
 i= robustlinefit( x, y, 2, c );
 printf( "robustlinefit_same_x rc=%d finite=%d\n", i, fit_coefficients_are_finite( c, 3 ) );
 // Only the first n values are checked
 inf_or_nan[0]= 1.0;
 inf_or_nan[1]= 2.0;
 inf_or_nan[2]= sqrt( -1.0 );
 printf( "finite_first_2 %d\n", fit_coefficients_are_finite( inf_or_nan, 2 ) );
 printf( "finite_first_3 %d\n", fit_coefficients_are_finite( inf_or_nan, 3 ) );
 inf_or_nan[1]= HUGE_VAL;
 printf( "finite_inf %d\n", fit_coefficients_are_finite( inf_or_nan, 2 ) );
 return 0;
}
EOF
"$CC" -o probe probe.c "$ROOT/src/photocurve.c" "$ROOT/src/wpolyfit.c" -I "$ROOT/src" -I "$ROOT/lib/include" "$ROOT/lib/lib/libgsl.a" "$ROOT/lib/lib/libgslcblas.a" -lm

cat > expected << 'EOF'
fit_photocurve 1 refused
wpolyfit 1 refused
wlinearfit 1 refused
fit_photocurve 2 refused
wpolyfit 2 refused
wlinearfit 2 fitted
fit_photocurve 3 refused
wpolyfit 3 fitted
wlinearfit 3 fitted
fit_photocurve 4 fitted
wpolyfit 4 fitted
wlinearfit 4 fitted
fit_photocurve 5 fitted
wpolyfit 5 fitted
wlinearfit 5 fitted
robustlinefit_same_x rc=0 finite=0
finite_first_2 1
finite_first_3 0
finite_inf 0
EOF
# with the default GSL error handler and with the handler off, as in vast
for HANDLER_OFF in 0 1 ;do
 ./probe "$HANDLER_OFF" > result 2> probe.log || fail "the probe crashed (GSL error handler off: $HANDLER_OFF)"
 if ! cmp -s result expected ;then
  diff expected result >&2 || true
  fail "unexpected fit results (GSL error handler off: $HANDLER_OFF)"
 fi
done

# The non-interactive calibration fitter: an error exit, not an abort
for N in 3 5 ;do
 awk -v n=$N 'BEGIN { for ( i= 0; i < n; i++ ) { x= -12 + 0.8 * i; printf "%.4f %.4f 0.02\n", x, x + 25 + 0.002 * x * x } }' > calib.txt
 STATUS=0
 ( unset DISPLAY ; "$ROOT/lib/fit_photocurve" > fit.out 2> fit.log ) || STATUS=$?
 if [ "$N" -lt 4 ];then
  test "$STATUS" -eq 1 || fail "lib/fit_photocurve with $N stars exited with $STATUS, expected 1"
  grep -q 'cannot fit the photocurve to 3 calibration stars' fit.log || fail 'lib/fit_photocurve did not explain the failure'
 else
  test "$STATUS" -eq 0 || fail "lib/fit_photocurve with $N stars exited with $STATUS"
  test "$(awk '{print NF}' fit.out)" -eq 5 || fail "lib/fit_photocurve printed '$(cat fit.out)'"
 fi
done
echo 'PASS magnitude calibration fits with too few or degenerate stars'
