#ifdef VAST_USE_SINCOS
#define _GNU_SOURCE // for sincos()
#endif

#define MAX_STARS_IN_VIZQUERY 1000
#define MAX_STARS_IN_LOCAL_CAT_QUERY MAX_STARS_IN_VIZQUERY
// Default star limit for the LOCAL UCAC5 catalog match (the remote/vizquery
// paths keep MAX_STARS_IN_VIZQUERY). The larger pool mainly feeds the
// higher-order SIP refit: with several thousand matches the order-5 fit is
// well constrained across the whole frame (measured on NMW-TTU Cas-02:
// DIAG sigma 0.42 -> 0.29 arcsec vs the 1000-star order-3 fit) at the
// price of roughly doubling the UCAC5 matching time. Tunable at runtime
// via VAST_UCAC5_LOCAL_QUERY_LIMIT (set 1000 to get the old behavior).
#define DEFAULT_UCAC5_LOCAL_QUERY_LIMIT 5000

#define MAX_DEVIATION_AT_FIRST_STEP 6.0 / 3600.0 // 5.0/3600.0 //1.8/3600.0
#define REFERENCE_LOCAL_SOLUTION_RADIUS_DEG 1.0

#define MIN_APASS_MAG 1.0
#define MAX_APASS_MAG 18.0
#define MIN_APASS_MAG_ERR 0.0
#define MAX_APASS_MAG_ERR 1.0
#define MIN_APASS_MATCHES 4

// Positional cut of the matches with a photometric catalog: a match is rejected when its
// offset (catalog position minus the measured position of the image star) differs from the
// median offset by more than PHOTOMETRIC_CATALOG_POSITION_CUT_SIGMA robust sigmas, computed
// as 1.4826 * MAD in each coordinate but never below
// PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_SIGMA_ARCSEC. With fewer than
// PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_MATCHES matches the cut is not applied.
#define PHOTOMETRIC_CATALOG_POSITION_CUT_SIGMA 5.0
#define PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_SIGMA_ARCSEC 1.0
#define PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_MATCHES 20

// Gaia DR3 synthetic photometry: the brightest Gaia star near a reference star supplies the
// photometry only if the absolute value of its corrected BP/RP flux excess factor c_star is
// at most GAIA_SYNTHETIC_PHOTOMETRY_MAX_ABS_C_STAR (larger values mark blended or otherwise
// disturbed BP/RP spectra) and it is not flagged as VARIABLE. Its magnitude errors, as small
// as 0.001 mag for bright stars, are raised to GAIA_SYNTHETIC_PHOTOMETRY_MIN_MAG_ERR.
#define GAIA_SYNTHETIC_PHOTOMETRY_MAX_ABS_C_STAR 0.1
#define GAIA_SYNTHETIC_PHOTOMETRY_MIN_MAG_ERR 0.01

#define DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN 40.0

// Toggle median implementation:
// - Set to 1 for GSL sort-based median.
// - Set to 0 for quickselect-based median (faster O(n) average vs O(n log n) for sort).
//
#define USE_GSL_MEDIAN 0

#define VIZIER_SITE "$(\"$VAST_PATH\"lib/choose_vizier_mirror.sh)"

// When VizieR is in a bad mood, 300 sec is not nearly enough
#define VIZIER_TIMEOUT_SEC 900

#include <stdio.h>
#include <stdlib.h>
#include <getopt.h>

#include <string.h>

#include <libgen.h>    // for basename()
#include <sys/types.h> // for getpid()
#include <sys/stat.h>  // for stat() used to tell the input image from a working copy of it
#include <unistd.h>    // also for getpid(), unlink(), sleep() ...
#include <math.h>
// isfinite() is a C99 macro that may not be available on older systems (e.g. Scientific Linux 5.6 with gcc 4.1).
// Fall back to finite() which is widely available as a BSD/POSIX legacy function.
#ifndef isfinite
#define isfinite(x) finite(x)
#endif

#include <time.h> // for seeding the random number generator with srand(time(NULL))

#include <sys/wait.h> // for waitpid() in execute_curl_direct()
#include <ctype.h>    // for isspace() in parse_shell_args()

#if defined( __linux__ )
#include <signal.h>    // for SIGTERM (used with PR_SET_PDEATHSIG)
#include <sys/prctl.h> // for prctl( PR_SET_PDEATHSIG, ... )
#endif

#include <gsl/gsl_statistics.h>
#include <gsl/gsl_sort.h>
#include <gsl/gsl_multifit.h> // for the UCAC5-based SIP refit

#ifdef _OPENMP
#include <omp.h> // omp_get_max_threads / omp_get_thread_num for the local-correction candidate buffers
#endif

#include "get_path_to_vast.h"

#include "fit_plane_lin.h"
#include "fitsio.h"
#include "fitsfile_read_check.h"
#include "vast_limits.h"
#include "vast_types.h"
#include "ident.h"

#include "wpolyfit.h"

#include "variability_indexes.h" // for esimate_sigma_from_MAD_of_unsorted_data() and c4()

#include "quickselect.h" // for quickselect_median_double() - O(n) median computation

#include "is_point_close_or_off_the_frame_edge.h" // for is_point_close_or_off_the_frame_edge()

#include "replace_file_with_symlink_if_filename_contains_white_spaces.h"

#include "count_lines_in_ASCII_file.h" // for count_lines_in_ASCII_file()

#include "vast_is_file.h"

// 8192 is out of nowhere
#define BASE_COMMAND_LENGTH ( 1024 + 3 * VAST_PATH_MAX + 2 * FILENAME_LENGTH + 8192 )

struct str_catalog_search_parameters {
 double search_radius_deg;
 double search_radius_second_step_deg;
 double brightest_mag;
 double faintest_mag;
};

struct detected_star {
 int n_current_frame; // star number in the input SExtractor catalog
 double x_pix;        // star position
 double y_pix;
 double ra_deg_measured;
 double dec_deg_measured;
 double cos_dec_measured; // precomputed cos(dec_deg_measured * M_PI / 180.0)
 double flux;
 double flux_err;
 double mag;
 double mag_err;
 int flag;
 /////////////////////////
 double ra_deg_measured_orig;
 double dec_deg_measured_orig;
 /////////////////////////
 int matched_with_astrometric_catalog;
 int matched_with_photometric_catalog;
 double match_distance_astrometric_catalog_arcsec;
 //  char ucac4id[32];
 double d_ra;
 double d_dec;
 double computed_d_ra;
 double computed_d_dec;
 double corrected_ra_planefit;
 double corrected_dec_planefit;
 double corrected_mag_ra;
 double corrected_mag_dec;
 double local_correction_ra;
 double local_correction_dec;
 double corrected_ra_local;
 double corrected_dec_local;
 double catalog_ra;           // catalog position computed for the observation epoch (taking proper motion into account)
 double catalog_dec;          // catalog position computed for the observation epoch (taking proper motion into account)
 double catalog_ra_original;  // originl position from the catalog for the catalog epoch
 double catalog_dec_original; // originl position from the catalog for the catalog epoch
 double catalog_mag;
 double catalog_mag_err;
 int good_star;
 /////////////////////////
 double APASS_B;
 double APASS_B_err;
 double APASS_V;
 double APASS_V_err;
 double APASS_r;
 double APASS_r_err;
 double APASS_i;
 double APASS_i_err;
 double APASS_g;
 double APASS_g_err;
 /////////////////////////
 double Rc_computed_from_APASS_ri;
 double Rc_computed_from_APASS_ri_err;
 //
 double Ic_computed_from_APASS_ri;
 double Ic_computed_from_APASS_ri_err;
 /////////////////////////
 double estimated_local_correction_accuracy;
 //
 double observing_epoch_jd;
 //
 // Position of the catalog star that supplied the photometry, for the positional cut
 // (at the epoch of the image for Gaia, at the catalog epoch for APASS and Pan-STARRS1)
 double photometric_catalog_ra;
 double photometric_catalog_dec;
 int has_photometric_catalog_position;
};

// Compute RA difference normalized to [-180, +180] to handle the 0/360 boundary
static inline double ra_diff_normalized_for_wraparound( double ra1_deg, double ra2_deg ) {
 double diff= ra1_deg - ra2_deg;
 if ( diff > 180.0 ) {
  diff-= 360.0;
 }
 if ( diff < -180.0 ) {
  diff+= 360.0;
 }
 return diff;
}

static inline double compute_distance_on_sphere( double RA1_deg, double DEC1_deg, double RA2_deg, double DEC2_deg ) {
 double distance;
 double deg2rad_conversion= M_PI / 180.0;
 double RA1_rad= RA1_deg * deg2rad_conversion;
 double DEC1_rad= DEC1_deg * deg2rad_conversion;
 double RA2_rad= RA2_deg * deg2rad_conversion;
 double DEC2_rad= DEC2_deg * deg2rad_conversion;

 double cos_DEC1_rad;
 double sin_DEC1_rad;
 double cos_DEC2_rad;
 double sin_DEC2_rad;

#ifdef VAST_USE_SINCOS
 sincos( DEC1_rad, &sin_DEC1_rad, &cos_DEC1_rad );
 sincos( DEC2_rad, &sin_DEC2_rad, &cos_DEC2_rad );
#else
 cos_DEC1_rad= cos( DEC1_rad );
 sin_DEC1_rad= sin( DEC1_rad );
 cos_DEC2_rad= cos( DEC2_rad );
 sin_DEC2_rad= sin( DEC2_rad );
#endif

 // distance=acos(cos(DEC1_rad)*cos(DEC2_rad)*cos(MAX(RA1_rad,RA2_rad)-MIN(RA1_rad,RA2_rad))+sin(DEC1_rad)*sin(DEC2_rad))/deg2rad_conversion;
 distance= acos( cos_DEC1_rad * cos_DEC2_rad * cos( MAX( RA1_rad, RA2_rad ) - MIN( RA1_rad, RA2_rad ) ) + sin_DEC1_rad * sin_DEC2_rad ) / deg2rad_conversion;

 return distance;
}

void debug_dump_star_struct( struct detected_star *stars, int N ) {
 int i;
 FILE *f;
 f= fopen( "debug_dump_star_struct.txt", "w" );
 if ( f == NULL ) {
  fprintf( stderr, "WARNING: Cannot open debug_dump_star_struct.txt for writing\n" );
  return;
 }
 for ( i= 0; i < N; i++ ) {
  fprintf( f, "%lf %lf %lf %lf %lf %lf\n",
           stars[i].ra_deg_measured,
           stars[i].dec_deg_measured,
           stars[i].match_distance_astrometric_catalog_arcsec,
           stars[i].catalog_ra,
           stars[i].catalog_dec,
           stars[i].catalog_mag );
 }
 fclose( f );
 return;
}

void wcs_basename( const char *filename, char *new_filename ) {
 // Duplicate the filename, as basename might modify the original string
 char filename_copy[FILENAME_LENGTH];
 char basename_str[FILENAME_LENGTH];
 char *fz_extension_position;
 size_t basename_len;

 strncpy( filename_copy, filename, FILENAME_LENGTH - 1 );
 filename_copy[FILENAME_LENGTH - 1]= '\0'; // just in case
 strncpy( basename_str, basename( filename_copy ), FILENAME_LENGTH - 1 );
 basename_str[FILENAME_LENGTH - 1]= '\0'; // just in case

 // Strip .fz extension if present
 basename_len= strlen( basename_str );
 if ( basename_len > 3 ) {
  fz_extension_position= basename_str + basename_len - 3;
  if ( strcmp( fz_extension_position, ".fz" ) == 0 ) {
   *fz_extension_position= '\0';
  }
 }

 // Check if the basename already starts with "wcs_"
 if ( strncmp( basename_str, "wcs_", 4 ) == 0 ) {
  // No need to add the prefix, copy the basename without .fz
  strncpy( new_filename, basename_str, FILENAME_LENGTH - 1 );
  new_filename[FILENAME_LENGTH - 1]= '\0';
  return;
 }

 // Copy the "wcs_" prefix and the basename to the new string
 strcpy( new_filename, "wcs_" );
 strcat( new_filename, basename_str );

 return;
}

void remove_outliers_from_a_pair_of_arrays( double *a, double *b, int *N_good ) {
 int i, j;
 double median1, MAD1, M1;
 double median2, MAD2, M2;
 double *copy_a;
 int copy_N_good= ( *N_good );
 if ( copy_N_good < 3 )
  return; // return right away if the input arrays are too small
 copy_a= malloc( copy_N_good * sizeof( double ) );
 if ( copy_a == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for copy_a\n" );
  exit( EXIT_FAILURE );
 };
 //
 for ( i= 0; i < copy_N_good; i++ )
  copy_a[i]= 0; //
 //
 // Compute median
#if USE_GSL_MEDIAN
 // O(n log n) sort-based median
 gsl_sort( a, 1, copy_N_good );
 median1= gsl_stats_median_from_sorted_data( a, 1, copy_N_good );
 gsl_sort( b, 1, copy_N_good );
 median2= gsl_stats_median_from_sorted_data( b, 1, copy_N_good );
#else
 // O(n) quickselect-based median - note: quickselect_median_double modifies the array
 median1= quickselect_median_double( a, copy_N_good );
 median2= quickselect_median_double( b, copy_N_good );
#endif
 // gsl_stats_absdev_m doesn't require sorted data
 MAD1= gsl_stats_absdev_m( a, 1, copy_N_good, median1 );
 MAD2= gsl_stats_absdev_m( b, 1, copy_N_good, median2 );
 // Guard against division by zero if all values are identical
 if ( MAD1 == 0.0 || MAD2 == 0.0 ) {
  free( copy_a );
  return; // cannot identify outliers if there's no spread in the data
 }
 for ( i= 0, j= 0; i < copy_N_good; i++ ) {
  // taken from http://www.itl.nist.gov/div898/handbook/eda/section3/eda35h.htm
  M1= 0.6745 * ( a[i] - median1 ) / MAD1;
  M2= 0.6745 * ( b[i] - median2 ) / MAD2;
  // fprintf(stderr,"%lf %lf  %lf %lf  %lf %lf\n",a[i]*3600,b[i]*3600,median1*3600,median2*3600,M1,M2);
  if ( fabs( M1 ) < 3.5 && fabs( M2 ) < 3.5 ) {
   copy_a[j]= a[i];
   j++;
  }
 }
 // for(i=0;i<j;i++)
 for ( i= 0; i < MIN( j, copy_N_good ); i++ ) {
  // fprintf(stderr,"%lg %d\n",copy_a[i],i);
  a[i]= copy_a[i];
 }
 //(*N_good)=j;
 ( *N_good )= MIN( j, copy_N_good );
 free( copy_a );
 return;
}

void set_catalog_search_parameters( double approximate_field_of_view_arcmin, struct str_catalog_search_parameters *catalog_search_parameters ) {
 catalog_search_parameters->search_radius_deg= MAX_DEVIATION_AT_FIRST_STEP * 0.5 * approximate_field_of_view_arcmin / 60.0;
 catalog_search_parameters->brightest_mag= 1.0;
 // catalog_search_parameters->faintest_mag= 9.0;
 //  We need fainter stars for UCAC5!
 catalog_search_parameters->faintest_mag= 13.5;
 // if ( approximate_field_of_view_arcmin < 500.0 ) {
 if ( approximate_field_of_view_arcmin < 600.0 ) {
  catalog_search_parameters->search_radius_deg= MAX_DEVIATION_AT_FIRST_STEP * 0.5 * approximate_field_of_view_arcmin / 60.0;
  catalog_search_parameters->brightest_mag= 2.0;
  catalog_search_parameters->faintest_mag= 13.5;
 }
 // NMW scale
 // change as the input approximate_field_of_view_arcmin is now the actual major side of the frame rather than a crude estiamte
 // if ( approximate_field_of_view_arcmin < 400.0 ) {
 if ( approximate_field_of_view_arcmin < 500.0 ) {
  catalog_search_parameters->search_radius_deg= MAX_DEVIATION_AT_FIRST_STEP * 0.5 * approximate_field_of_view_arcmin / 60.0;
  // catalog_search_parameters->brightest_mag= 5.0;
  catalog_search_parameters->brightest_mag= 2.0;
  catalog_search_parameters->faintest_mag= 13.5;
 }
 if ( approximate_field_of_view_arcmin < 240.0 ) {
  catalog_search_parameters->search_radius_deg= MAX_DEVIATION_AT_FIRST_STEP * 0.5 * approximate_field_of_view_arcmin / 60.0;
  catalog_search_parameters->brightest_mag= 6.0;
  catalog_search_parameters->faintest_mag= 14.0;
 }
 if ( approximate_field_of_view_arcmin < 120.0 ) {
  catalog_search_parameters->search_radius_deg= MAX_DEVIATION_AT_FIRST_STEP * approximate_field_of_view_arcmin / 60.0;
  catalog_search_parameters->brightest_mag= 7.0; // 9.0;
  catalog_search_parameters->faintest_mag= 16.5;
 }
 if ( approximate_field_of_view_arcmin < 60.0 ) {
  catalog_search_parameters->search_radius_deg= MAX_DEVIATION_AT_FIRST_STEP; // * approximate_field_of_view_arcmin / 60.0;
  //catalog_search_parameters->brightest_mag= 10.0;                            // let's keep it low becasue of the photographic plates
  catalog_search_parameters->brightest_mag= 6.0;
  catalog_search_parameters->faintest_mag= 17.0;
 }
 if ( approximate_field_of_view_arcmin < 30.0 ) {
  catalog_search_parameters->search_radius_deg= MAX( 2.0 / 3600.0, MAX_DEVIATION_AT_FIRST_STEP * approximate_field_of_view_arcmin / 60.0 );
  catalog_search_parameters->brightest_mag= 9.0;
  catalog_search_parameters->faintest_mag= 20.0;
 }
 if ( approximate_field_of_view_arcmin < 15.0 ) {
  catalog_search_parameters->search_radius_deg= MAX( 1.5 / 3600.0, MAX_DEVIATION_AT_FIRST_STEP * approximate_field_of_view_arcmin / 60.0 );
  catalog_search_parameters->brightest_mag= 12.0;
  catalog_search_parameters->faintest_mag= 20.0;
 }
 // HST
 if ( approximate_field_of_view_arcmin < 5.0 ) {
  catalog_search_parameters->search_radius_deg= 1.5 / 3600.0;
  catalog_search_parameters->brightest_mag= 12.0;
  catalog_search_parameters->faintest_mag= 22.0;
 }
 catalog_search_parameters->search_radius_second_step_deg= 0.8 * catalog_search_parameters->search_radius_deg;

 fprintf( stderr, "UCAC5 catalog search parameters:\n \
                   catalog_search_parameters->search_radius_deg= %lf (%.1lf arcsec)\n \
                   catalog_search_parameters->brightest_mag= %.2lf\n \
                   catalog_search_parameters->faintest_mag= %.2lf\n \
                   catalog_search_parameters->search_radius_second_step_deg %lf (%.1lf arcsec)\n",
          catalog_search_parameters->search_radius_deg, catalog_search_parameters->search_radius_deg * 3600,
          catalog_search_parameters->brightest_mag,
          catalog_search_parameters->faintest_mag,
          catalog_search_parameters->search_radius_second_step_deg, catalog_search_parameters->search_radius_second_step_deg * 3600 );

 return;
}

int blind_plate_solve_with_astrometry_net( char *fits_image_filename, double approximate_field_of_view_arcmin ) {
 char cmdstr[2 * FILENAME_LENGTH + VAST_PATH_MAX];
 char path_to_vast_string[VAST_PATH_MAX];
 get_path_to_vast( path_to_vast_string );
 // Skip the wide-field solve-field --verify re-tweak in identify.sh (unless
 // the user explicitly set the knob): in this code path the UCAC5-based SIP
 // refit runs right after the solve. The skip dates from the image-based
 // form of the re-tweak, which on dense wide fields could spend its whole
 // 120 s limit; since 2026-12 the re-tweak works on the star list in
 // seconds, and dropping this skip (so that the refit starts from a better
 // solution) is to be measured separately, together with the factory's
 // order-2 retry and util/solve_plate_with_best_sip_order.sh.
 // VAST_SKIP_IMAGE_BASED_RETWEAK is the old name of VAST_SKIP_VERIFY_RETWEAK,
 // still honoured by identify.sh.
 setenv( "VAST_SKIP_IMAGE_BASED_RETWEAK", "1", 0 );
 sprintf( cmdstr, "%sutil/wcs_image_calibration.sh %s %.1lf", path_to_vast_string, fits_image_filename, approximate_field_of_view_arcmin );
 fprintf( stderr, "Trying to blindly solve the plate (local solve-field or remote server)...\n%s\n", cmdstr );
 if ( 0 != system( cmdstr ) ) {
  fprintf( stderr, "ERROR solving the plate!\n" );
  return 1;
 }
 return 0;
}

void guess_wcs_catalog_filename( char *wcs_catalog_filename, char *fits_image_filename ) {
 char test_string[FILENAME_LENGTH];
 char *fz_extension_position;
 size_t test_string_len;

 strcpy( test_string, basename( fits_image_filename ) );

 // Strip .fz extension if present (to match shell script behavior)
 test_string_len= strlen( test_string );
 if ( test_string_len > 3 ) {
  fz_extension_position= test_string + test_string_len - 3;
  if ( strcmp( fz_extension_position, ".fz" ) == 0 ) {
   *fz_extension_position= '\0';
  }
 }

 if ( test_string[0] == 'w' && test_string[1] == 'c' && test_string[2] == 's' && test_string[3] == '_' ) {
  wcs_catalog_filename[0]= '\0';
 } else {
  strncpy( wcs_catalog_filename, "wcs_", FILENAME_LENGTH );
  wcs_catalog_filename[FILENAME_LENGTH - 1]= '\0';
 }
 strncat( wcs_catalog_filename, test_string, FILENAME_LENGTH - strlen( wcs_catalog_filename ) );
 wcs_catalog_filename[FILENAME_LENGTH - 1]= '\0';
 strncat( wcs_catalog_filename, ".wcscat", FILENAME_LENGTH - strlen( wcs_catalog_filename ) );
 wcs_catalog_filename[FILENAME_LENGTH - 1]= '\0';
 // fprintf(stderr,"test_string=#%s#\n",test_string);
 // fprintf(stderr,"fits_image_filename=#%s#\n",fits_image_filename);
 // fprintf(stderr,"wcs_catalog_filename=#%s#\n",wcs_catalog_filename);
 return;
}

/*
void guess_wcs_catalog_filename_old_does_not_hanlde_fz( char *wcs_catalog_filename, char *fits_image_filename ) {
 char test_string[FILENAME_LENGTH];
 strcpy( test_string, basename( fits_image_filename ) );
 if ( test_string[0] == 'w' && test_string[1] == 'c' && test_string[2] == 's' && test_string[3] == '_' ) {
  wcs_catalog_filename[0]= '\0';
 } else {
  strncpy( wcs_catalog_filename, "wcs_", FILENAME_LENGTH );
  wcs_catalog_filename[FILENAME_LENGTH - 1]= '\0';
 }
 strncat( wcs_catalog_filename, test_string, FILENAME_LENGTH - strlen( wcs_catalog_filename ) );
 wcs_catalog_filename[FILENAME_LENGTH - 1]= '\0';
 strncat( wcs_catalog_filename, ".wcscat", FILENAME_LENGTH - strlen( wcs_catalog_filename ) );
 wcs_catalog_filename[FILENAME_LENGTH - 1]= '\0';
 // fprintf(stderr,"test_string=#%s#\n",test_string);
 // fprintf(stderr,"fits_image_filename=#%s#\n",fits_image_filename);
 // fprintf(stderr,"wcs_catalog_filename=#%s#\n",wcs_catalog_filename);
 return;
}
*/

int check_if_the_output_catalog_already_exist( char *fits_image_filename ) {
 FILE *f;
 int i;
 char wcs_catalog_filename[FILENAME_LENGTH + 32];
 char string[1024];
 guess_wcs_catalog_filename( wcs_catalog_filename, fits_image_filename );
 strncat( wcs_catalog_filename, ".ucac5", sizeof( wcs_catalog_filename ) - strlen( wcs_catalog_filename ) - 1 );
 wcs_catalog_filename[sizeof( wcs_catalog_filename ) - 1]= '\0'; // just in case
 f= fopen( wcs_catalog_filename, "r" );
 if ( f == NULL ) {
  return 0; // OK, the catalog is not there
 }
 // Check that the catalog is not empty
 i= 0;
 while ( NULL != fgets( string, 1024, f ) ) {
  i++;
  if ( i > MIN_NUMBER_OF_STARS_FOR_UCAC5_MATCH )
   break;
 }
 fclose( f );
 if ( i > MIN_NUMBER_OF_STARS_FOR_UCAC5_MATCH ) {
  fprintf( stderr, "The output catalog %s already exist.\n", wcs_catalog_filename );
  return 1;
 }
 // hmm, the catalog is there but there are too few lines in it
 return 0;
}

int write_wcs_catalog( char *fits_image_filename, struct detected_star *stars, int number_of_stars_in_wcs_catalog, const char *wcs_catalog_filename ) {
 FILE *f;
 int i, fd, write_failed;
 mode_t catalog_mode, saved_umask;
 struct stat catalog_stat;
 char default_catalog_filename[FILENAME_LENGTH];
 char temporary_catalog_filename[FILENAME_LENGTH + 32];
 if ( wcs_catalog_filename == NULL ) {
  guess_wcs_catalog_filename( default_catalog_filename, fits_image_filename );
  strncat( default_catalog_filename, ".ucac5", sizeof( default_catalog_filename ) - strlen( default_catalog_filename ) - 1 );
  wcs_catalog_filename= default_catalog_filename;
 }
 if ( number_of_stars_in_wcs_catalog < 1 ) {
  fprintf( stderr, "ERROR: in write_wcs_catalog()  number_of_stars_in_wcs_catalog=%d\n", number_of_stars_in_wcs_catalog );
  return 1;
 }
 // Build beside the destination so a failed write leaves the previous
 // catalog intact and the final rename stays on the same filesystem.
 if ( snprintf( temporary_catalog_filename, sizeof( temporary_catalog_filename ), "%s.tmp.XXXXXX", wcs_catalog_filename ) >= (int)sizeof( temporary_catalog_filename ) ) {
  fprintf( stderr, "ERROR: output catalog path is too long\n" );
  return 1;
 }
 fd= mkstemp( temporary_catalog_filename );
 if ( fd < 0 ) {
  fprintf( stderr, "ERROR creating temporary catalog for %s\n", wcs_catalog_filename );
  return 1;
 }
 if ( 0 == stat( wcs_catalog_filename, &catalog_stat ) ) {
  catalog_mode= catalog_stat.st_mode & 0777;
 } else {
  saved_umask= umask( 0 );
  umask( saved_umask );
  catalog_mode= 0666 & ~saved_umask;
 }
 if ( 0 != fchmod( fd, catalog_mode ) ) {
  close( fd );
  unlink( temporary_catalog_filename );
  return 1;
 }
 f= fdopen( fd, "w" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR opening %s for writing!\n", wcs_catalog_filename );
  close( fd );
  unlink( temporary_catalog_filename );
  return 1;
 }
 for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
  fprintf( f, "%6d %11.7lf %+10.7lf %9.4lf %9.4lf  %9.1lf %9.1lf %+7.4lf %6.4lf %3d    %6.3lf %5.3lf  %6.3lf %5.3lf  %6.3lf %5.3lf  %6.3lf %5.3lf  %6.3lf %5.3lf  %6.3lf %5.3lf %6.3lf %5.3lf  %6.3lf %5.3lf\n",
           stars[i].n_current_frame,
           stars[i].corrected_ra_local,
           stars[i].corrected_dec_local,
           stars[i].x_pix,
           stars[i].y_pix,
           stars[i].flux,
           stars[i].flux_err,
           stars[i].mag,
           stars[i].mag_err,
           stars[i].flag,
           stars[i].matched_with_astrometric_catalog == 1 ? stars[i].catalog_mag : 0.0,
           stars[i].matched_with_astrometric_catalog == 1 ? stars[i].catalog_mag_err : 0.0,
           stars[i].APASS_B,
           stars[i].APASS_B_err,
           stars[i].APASS_V,
           stars[i].APASS_V_err,
           stars[i].APASS_r,
           stars[i].APASS_r_err,
           stars[i].APASS_i,
           stars[i].APASS_i_err,
           stars[i].Rc_computed_from_APASS_ri,
           stars[i].Rc_computed_from_APASS_ri_err,
           stars[i].Ic_computed_from_APASS_ri,
           stars[i].Ic_computed_from_APASS_ri_err,
           stars[i].APASS_g,
           stars[i].APASS_g_err );
 }
 write_failed= ferror( f );
 if ( 0 != fclose( f ) ) {
  write_failed= 1;
 }
 if ( write_failed != 0 || 0 != rename( temporary_catalog_filename, wcs_catalog_filename ) ) {
  fprintf( stderr, "ERROR writing catalog %s - previous catalog kept\n", wcs_catalog_filename );
  unlink( temporary_catalog_filename );
  return 1;
 }
 fprintf( stderr, "The image catalog is written to %s\n", wcs_catalog_filename );
 return 0;
}

void write_matched_stars_to_ds9_region( char *fits_image_filename, struct detected_star *stars, int number_of_stars_in_wcs_catalog ) {
 FILE *f;
 int i;
 char wcs_catalog_filename[FILENAME_LENGTH];
 guess_wcs_catalog_filename( wcs_catalog_filename, fits_image_filename );
 strncat( wcs_catalog_filename, ".ds9.reg", FILENAME_LENGTH - strlen( wcs_catalog_filename ) - 1 );
 f= fopen( wcs_catalog_filename, "w" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR opening %s for writing!\n", wcs_catalog_filename );
  return;
 }
 fprintf( f, "# Region file format: DS9 version 4.0\n" );
 fprintf( f, "# Filename:\n" );
 fprintf( f, "global color=green font=\"sans 10 normal\" select=1 highlite=1 edit=1 move=1 delete=1 include=1 fixed=0 source\n" );
 fprintf( f, "image\n" );
 for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ )
  if ( stars[i].matched_with_astrometric_catalog == 1 )
   fprintf( f, "# text(%lf,%lf) text={%5.2lf}\ncircle(%lf,%lf,4.0)\n", stars[i].x_pix, stars[i].y_pix, ( stars[i].catalog_dec - stars[i].corrected_dec_local ) * 3600, stars[i].x_pix, stars[i].y_pix );
 fclose( f );
 fprintf( stderr, "The DS9 region file with the matched stars is written to %s\nYou may view it with the command:\n ds9 %s -region %s\n", wcs_catalog_filename, fits_image_filename, wcs_catalog_filename );
 return;
}

void write_astrometric_residuals_vector_field( char *fits_image_filename, struct detected_star *stars, int number_of_stars_in_wcs_catalog ) {
 FILE *f;
 int i;
 char wcs_catalog_filename[FILENAME_LENGTH];
 guess_wcs_catalog_filename( wcs_catalog_filename, fits_image_filename );
 strncat( wcs_catalog_filename, ".astrometric_residuals", FILENAME_LENGTH - strlen( wcs_catalog_filename ) - 1 );
 if ( number_of_stars_in_wcs_catalog < 1 ) {
  fprintf( stderr, "ERROR: in write_wcs_catalog()  number_of_stars_in_wcs_catalog=%d\n", number_of_stars_in_wcs_catalog );
  return;
 }
 f= fopen( wcs_catalog_filename, "w" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR opening %s for writing!\n", wcs_catalog_filename );
  return;
 }
 for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   fprintf( f, "%11.7lf %+10.7lf %+10.7lf %+10.7lf  %11.7lf  %+10.7f %+10.7lf  %9.4lf %9.4lf \n",
            stars[i].corrected_ra_local,
            stars[i].corrected_dec_local,
            ra_diff_normalized_for_wraparound( stars[i].corrected_ra_local, stars[i].catalog_ra ),
            stars[i].corrected_dec_local - stars[i].catalog_dec,
            3600 * sqrt( ra_diff_normalized_for_wraparound( stars[i].corrected_ra_local, stars[i].catalog_ra ) * cos( stars[i].catalog_dec * M_PI / 180.0 ) * ra_diff_normalized_for_wraparound( stars[i].corrected_ra_local, stars[i].catalog_ra ) * cos( stars[i].catalog_dec * M_PI / 180.0 ) + ( stars[i].corrected_dec_local - stars[i].catalog_dec ) * ( stars[i].corrected_dec_local - stars[i].catalog_dec ) ),
            3600 * ra_diff_normalized_for_wraparound( stars[i].corrected_ra_local, stars[i].catalog_ra ) * cos( stars[i].catalog_dec * M_PI / 180.0 ),
            3600 * ( stars[i].corrected_dec_local - stars[i].catalog_dec ),
            stars[i].x_pix,
            stars[i].y_pix );
  }
 }
 fclose( f );
 fprintf( stderr, "The astrometric residuals vector field is written to %s\n", wcs_catalog_filename );
 return;
}

// Pre-local-correction astrometric residual diagnostic.
//
// The local-correction step in correct_measured_positions() applies a
// per-star delta computed from the average offset of nearby UCAC5-matched
// stars. By design it suppresses residuals where matches are dense, which
// can hide a poor underlying WCS solution. Here we report residuals at the
// pre-local-correction stage (corrected_mag_ra/_dec vs catalog_ra/_dec):
// these reflect the WCS quality as delivered by the solver, with global
// plane-fit and magnitude-dependent corrections applied but no per-star
// fudging.
//
// The statistic of interest is sigma estimated from the MAD of the
// residuals: 1.4826 * median(|x - median(x)|), which is robust to wrong
// matches up to a 50% contamination rate. We report:
//   N matched
//   sigma_overall (RA*cos(Dec) and Dec MAD-sigmas combined in quadrature, in arcsec)
//   sigma per quadrant (split by image x_pix vs NAXIS1/2, y_pix vs NAXIS2/2)
//   N per quadrant
//   ratio of worst-quadrant sigma to overall sigma (spatial-inhomogeneity proxy)
//
// Output is a single greppable stderr line tagged "WCS_QUALITY_DIAG:" so
// downstream scripts can extract values per image with grep + awk.
// This diagnostic is now partly redundant with the refit and saved-header
// diagnostics. Keep it for historical comparisons and the factory's existing
// decisions. Its median-centered scatter removes bias and, before a refit,
// includes global corrections: it is not an absolute saved-header error.
void print_wcs_quality_diagnostic( char *fits_image_filename, struct detected_star *stars, int N ) {
 double *resid_ra_arcsec_all;
 double *resid_dec_arcsec_all;
 double *resid_ra_arcsec_q[4];
 double *resid_dec_arcsec_q[4];
 int n_q[4];
 int n_all;
 int q;
 int i;
 double JD;
 int timesys;
 double X_im_size;
 double Y_im_size;
 double img_cx;
 double img_cy;
 double cosdec;
 double sigma_ra_arcsec;
 double sigma_dec_arcsec;
 double sigma_overall;
 double sigma_q[4];
 double max_q_sigma;
 double worst_to_overall_ratio;
 char *image_basename_for_diag;
 int alloc_failed;

 // Initialize sentinels
 for ( q= 0; q < 4; q++ ) {
  n_q[q]= 0;
  sigma_q[q]= -1.0;
  resid_ra_arcsec_q[q]= NULL;
  resid_dec_arcsec_q[q]= NULL;
 }
 n_all= 0;
 sigma_overall= -1.0;
 max_q_sigma= 0.0;
 worst_to_overall_ratio= -1.0;
 resid_ra_arcsec_all= NULL;
 resid_dec_arcsec_all= NULL;

 image_basename_for_diag= basename( fits_image_filename );

 // Get image dimensions from FITS header (handles compressed files).
 timesys= 0;
 X_im_size= 0.0;
 Y_im_size= 0.0;
 if ( 0 != gettime( fits_image_filename, &JD, &timesys, 0, &X_im_size, &Y_im_size, NULL, NULL, 0, 0, NULL ) ) {
  fprintf( stderr, "WCS_QUALITY_DIAG: could not determine image size for %s -- skipping diagnostic\n", image_basename_for_diag );
  return;
 }
 if ( X_im_size <= 0.0 || Y_im_size <= 0.0 ) {
  fprintf( stderr, "WCS_QUALITY_DIAG: invalid image size for %s (%.0fx%.0f) -- skipping diagnostic\n", image_basename_for_diag, X_im_size, Y_im_size );
  return;
 }
 img_cx= X_im_size / 2.0;
 img_cy= Y_im_size / 2.0;

 // Allocate residual arrays, sized for the worst case (all stars matched).
 alloc_failed= 0;
 if ( N > 0 ) {
  resid_ra_arcsec_all=  (double *)malloc( (size_t)N * sizeof( double ) );
  resid_dec_arcsec_all= (double *)malloc( (size_t)N * sizeof( double ) );
  if ( resid_ra_arcsec_all == NULL || resid_dec_arcsec_all == NULL ) {
   alloc_failed= 1;
  } else {
   for ( q= 0; q < 4; q++ ) {
    resid_ra_arcsec_q[q]=  (double *)malloc( (size_t)N * sizeof( double ) );
    resid_dec_arcsec_q[q]= (double *)malloc( (size_t)N * sizeof( double ) );
    if ( resid_ra_arcsec_q[q] == NULL || resid_dec_arcsec_q[q] == NULL ) {
     alloc_failed= 1;
    }
   }
  }
 }
 if ( alloc_failed == 1 ) {
  fprintf( stderr, "WCS_QUALITY_DIAG: malloc failed for N=%d -- skipping diagnostic\n", N );
  if ( resid_ra_arcsec_all != NULL )  free( resid_ra_arcsec_all );
  if ( resid_dec_arcsec_all != NULL ) free( resid_dec_arcsec_all );
  for ( q= 0; q < 4; q++ ) {
   if ( resid_ra_arcsec_q[q] != NULL )  free( resid_ra_arcsec_q[q] );
   if ( resid_dec_arcsec_q[q] != NULL ) free( resid_dec_arcsec_q[q] );
  }
  return;
 }

 // Fill residual arrays from matched stars (post-planefit, post-mag-correction,
 // pre-local-correction). MAD will absorb wrong-match contamination up to ~50%.
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog != 1 ) {
   continue;
  }
  cosdec= cos( stars[i].catalog_dec * M_PI / 180.0 );
  resid_ra_arcsec_all[n_all]= 3600.0 * cosdec *
   ra_diff_normalized_for_wraparound( stars[i].corrected_mag_ra, stars[i].catalog_ra );
  resid_dec_arcsec_all[n_all]= 3600.0 * ( stars[i].corrected_mag_dec - stars[i].catalog_dec );
  // Quadrant assignment by geometric image centre:
  //   q1 = lower-left, q2 = lower-right, q3 = upper-left, q4 = upper-right.
  if ( stars[i].x_pix < img_cx ) {
   q= ( stars[i].y_pix < img_cy ) ? 0 : 2;
  } else {
   q= ( stars[i].y_pix < img_cy ) ? 1 : 3;
  }
  resid_ra_arcsec_q[q][n_q[q]]=  resid_ra_arcsec_all[n_all];
  resid_dec_arcsec_q[q][n_q[q]]= resid_dec_arcsec_all[n_all];
  n_q[q]++;
  n_all++;
 }

 // Need a minimum sample for MAD to be meaningful.
 if ( n_all >= 5 ) {
  sigma_ra_arcsec=  esimate_sigma_from_MAD_of_unsorted_data( resid_ra_arcsec_all,  (long)n_all );
  sigma_dec_arcsec= esimate_sigma_from_MAD_of_unsorted_data( resid_dec_arcsec_all, (long)n_all );
  sigma_overall= sqrt( sigma_ra_arcsec * sigma_ra_arcsec + sigma_dec_arcsec * sigma_dec_arcsec );

  for ( q= 0; q < 4; q++ ) {
   if ( n_q[q] >= 5 ) {
    sigma_ra_arcsec=  esimate_sigma_from_MAD_of_unsorted_data( resid_ra_arcsec_q[q],  (long)n_q[q] );
    sigma_dec_arcsec= esimate_sigma_from_MAD_of_unsorted_data( resid_dec_arcsec_q[q], (long)n_q[q] );
    sigma_q[q]= sqrt( sigma_ra_arcsec * sigma_ra_arcsec + sigma_dec_arcsec * sigma_dec_arcsec );
    if ( sigma_q[q] > max_q_sigma ) {
     max_q_sigma= sigma_q[q];
    }
   }
  }
  if ( sigma_overall > 0.0 && max_q_sigma > 0.0 ) {
   worst_to_overall_ratio= max_q_sigma / sigma_overall;
  }
 }

 // Emit a single greppable line with all the values. NaN sentinels for fields
 // we could not compute (too few stars overall or in a particular quadrant).
 fprintf( stderr, "WCS_QUALITY_DIAG: file=%s N_match=%d sigma_overall_arcsec=", image_basename_for_diag, n_all );
 if ( sigma_overall >= 0.0 ) fprintf( stderr, "%.3f", sigma_overall ); else fprintf( stderr, "NaN" );
 for ( q= 0; q < 4; q++ ) {
  fprintf( stderr, " sigma_q%d_arcsec=", q + 1 );
  if ( sigma_q[q] >= 0.0 ) fprintf( stderr, "%.3f", sigma_q[q] ); else fprintf( stderr, "NaN" );
 }
 fprintf( stderr, " n_q1=%d n_q2=%d n_q3=%d n_q4=%d worst_quadrant_to_overall_ratio=", n_q[0], n_q[1], n_q[2], n_q[3] );
 if ( worst_to_overall_ratio >= 0.0 ) fprintf( stderr, "%.3f\n", worst_to_overall_ratio );
 else fprintf( stderr, "NaN\n" );

 free( resid_ra_arcsec_all );
 free( resid_dec_arcsec_all );
 for ( q= 0; q < 4; q++ ) {
  free( resid_ra_arcsec_q[q] );
  free( resid_dec_arcsec_q[q] );
 }
}

// Measure the actual saved header with WCSTools, without changing any pairs
// or applying the in-memory corrections. The reference positions are already
// propagated to the image epoch by the catalog matcher. This deliberately
// reports selection=current_pairs: missing or wrongly matched stars can bias
// it, so it must not be used as an independent whole-frame acceptance test.
static void print_saved_header_diagnostic( char *fits_image_filename, struct detected_star *stars, int N ) {
 char catalog_filename[FILENAME_LENGTH + 32];
 char image_filename[FILENAME_LENGTH + 32];
 char image_basename[FILENAME_LENGTH];
 char directory[FILENAME_LENGTH + 64];
 char positions_filename[FILENAME_LENGTH + 96];
 char command[2 * FILENAME_LENGTH + VAST_PATH_MAX + 256];
 char path_to_vast[VAST_PATH_MAX];
 char line[512], equinox[32];
 FILE *positions, *conversion;
 fitsfile *image;
 int status, write_failed, i, j, n, selected, q, cell, occupied;
 int n_q[4], cells[16];
 long width, height;
 double ra, dec, x, y, dx, dy;
 double *dra, *ddec, *separation;
 unsigned char *seen;

 if ( N < 1 ) return;
 guess_wcs_catalog_filename( catalog_filename, fits_image_filename );
 strcpy( image_filename, catalog_filename );
 image_filename[strlen( image_filename ) - strlen( ".wcscat" )]= '\0';
 strncpy( image_basename, fits_image_filename, sizeof( image_basename ) - 1 );
 image_basename[sizeof( image_basename ) - 1]= '\0';
 status= 0;
 if ( 0 != fits_open_file( &image, image_filename, READONLY, &status ) ) return;
 fits_read_key( image, TLONG, "NAXIS1", &width, NULL, &status );
 fits_read_key( image, TLONG, "NAXIS2", &height, NULL, &status );
 fits_close_file( image, &status );
 if ( status != 0 || width < 1 || height < 1 ) return;
 sprintf( directory, "%s.header_diag.XXXXXX", image_filename );
 if ( NULL == mkdtemp( directory ) ) return;
 sprintf( positions_filename, "%s/positions.txt", directory );
 dra= (double *)malloc( (size_t)N * sizeof( double ) );
 ddec= (double *)malloc( (size_t)N * sizeof( double ) );
 separation= (double *)malloc( (size_t)N * sizeof( double ) );
 seen= (unsigned char *)calloc( (size_t)N, 1 );
 if ( dra == NULL || ddec == NULL || separation == NULL || seen == NULL ) goto header_diag_cleanup;
 positions= fopen( positions_filename, "w" );
 if ( positions == NULL ) goto header_diag_cleanup;
 selected= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 && isfinite( stars[i].catalog_ra ) && isfinite( stars[i].catalog_dec ) ) {
   fprintf( positions, "%.8lf %.8lf %d\n", stars[i].x_pix, stars[i].y_pix, i );
   selected++;
  }
 }
 write_failed= ferror( positions );
 if ( 0 != fclose( positions ) ) write_failed= 1;
 if ( write_failed || selected == 0 ) goto header_diag_cleanup;
 get_path_to_vast( path_to_vast );
 sprintf( command, "\"%s\"lib/bin/xy2sky -a -k 1 -j -d -n 9 \"%s\" \"@%s\"", path_to_vast, image_filename, positions_filename );
 conversion= popen( command, "r" );
 if ( conversion == NULL ) goto header_diag_cleanup;
 n= 0;
 for ( q= 0; q < 4; q++ ) n_q[q]= 0;
 for ( cell= 0; cell < 16; cell++ ) cells[cell]= 0;
 while ( NULL != fgets( line, sizeof( line ), conversion ) ) {
  if ( 6 != sscanf( line, "%lf %lf %31s %lf %lf %d", &ra, &dec, equinox, &x, &y, &i ) ) continue;
  if ( i < 0 || i >= N || seen[i] || stars[i].matched_with_astrometric_catalog != 1 ) continue;
  if ( !isfinite( ra ) || !isfinite( dec ) || dec < -90.0 || dec > 90.0 ) continue;
  if ( strcmp( equinox, "J2000" ) != 0 || !isfinite( x ) || !isfinite( y ) ) continue;
  if ( fabs( x - stars[i].x_pix ) > 0.01 || fabs( y - stars[i].y_pix ) > 0.01 ) continue;
  seen[i]= 1;
  dx= ra_diff_normalized_for_wraparound( ra, stars[i].catalog_ra ) * cos( stars[i].catalog_dec * M_PI / 180.0 );
  dy= dec - stars[i].catalog_dec;
  dra[n]= 3600.0 * dx;
  ddec[n]= 3600.0 * dy;
  separation[n]= 3600.0 * compute_distance_on_sphere( ra, dec, stars[i].catalog_ra, stars[i].catalog_dec );
  q= ( x < width / 2.0 ? 0 : 1 ) + ( y < height / 2.0 ? 0 : 2 );
  n_q[q]++;
  if ( x >= 0.0 && y >= 0.0 && x < width && y < height ) {
   cell= (int)( 4.0 * x / width ) + 4 * (int)( 4.0 * y / height );
   cells[cell]++;
  }
  n++;
 }
 status= ferror( conversion );
 if ( 0 != pclose( conversion ) ) status= 1;
 if ( status == 0 && n > 0 ) {
  gsl_sort( dra, 1, (size_t)n );
  gsl_sort( ddec, 1, (size_t)n );
  gsl_sort( separation, 1, (size_t)n );
  occupied= 0;
  for ( j= 0; j < 16; j++ ) if ( cells[j] > 0 ) occupied++;
  fprintf( stderr, "WCS_HEADER_DIAG: file=%s selection=current_pairs N_selected=%d N_valid=%d bias_ra_arcsec=%.3lf bias_dec_arcsec=%.3lf median_sep_arcsec=%.3lf p95_sep_arcsec=%.3lf n_q1=%d n_q2=%d n_q3=%d n_q4=%d occupied_cells_4x4=%d/16\n", basename( image_basename ), selected, n,
           gsl_stats_median_from_sorted_data( dra, 1, (size_t)n ), gsl_stats_median_from_sorted_data( ddec, 1, (size_t)n ),
           gsl_stats_median_from_sorted_data( separation, 1, (size_t)n ), gsl_stats_quantile_from_sorted_data( separation, 1, (size_t)n, 0.95 ),
           n_q[0], n_q[1], n_q[2], n_q[3], occupied );
 } else {
  fprintf( stderr, "WCS_HEADER_DIAG: file=%s selection=current_pairs status=unavailable\n", basename( image_basename ) );
 }
header_diag_cleanup:
 free( dra ); free( ddec ); free( separation ); free( seen );
 unlink( positions_filename );
 rmdir( directory );
}

int read_wcs_catalog( char *fits_image_filename, struct detected_star *stars, int *number_of_stars_in_wcs_catalog ) {
 FILE *f;
 int i;
 char wcs_catalog_filename[FILENAME_LENGTH];
 double JD;
 int timesys;
 // char char_garbage[4096];
 double X_im_size;
 double Y_im_size;
 int good_stars_counter= 0;

 int nodrop_counter;
 int drop_zero_flux_counter;
 int drop_no_flux_err_counter;
 int drop_mag_99_counter;
 int drop_mag_err_99_counter;
 int drop_low_SNR_counter;
 int blend_counter;

 char sextractor_catalog_string[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT]; // this is for debug only!!!

 int max_acceptable_SE_flag= 1;

 // Bad CCD regions (bad_region.lst): detector pixel coordinates fixed to the
 // chip, so they apply to any image - including the one being plate-solved.
 double *bad_X1= NULL;
 double *bad_Y1= NULL;
 double *bad_X2= NULL;
 double *bad_Y2= NULL;
 int N_bad_regions= 0;
 int max_N_bad_regions_for_malloc;
 int counter_rejected_bad_region= 0;
 // Small margin around the centroid (half-aperture 0.5 pix) when testing
 // whether a detection falls inside a bad region.
 double bad_region_check_aperture_pix= 1.0;

 timesys= 0; // for gettime()
 // gettime( fits_image_filename, &double_garbage, &timesys, 0, &X_im_size, &Y_im_size, char_garbage, char_garbage, 0, 0); // This is just an overkill way to get X_im_size Y_im_size
 gettime( fits_image_filename, &JD, &timesys, 0, &X_im_size, &Y_im_size, NULL, NULL, 0, 0, NULL ); // This is to get observing time for proper motion correction and X_im_size Y_im_size

 guess_wcs_catalog_filename( wcs_catalog_filename, fits_image_filename );
 fprintf( stderr, "WCS catalog name: %s \n", wcs_catalog_filename );
 f= fopen( wcs_catalog_filename, "r" );
 if ( f == NULL ) {
  return 1;
 }
 // Load bad CCD regions so detections inside them can be excluded from UCAC5
 // matching, just as they are excluded from the main photometry in vast.c.
 max_N_bad_regions_for_malloc= 1 + count_lines_in_ASCII_file( "bad_region.lst" );
 bad_X1= (double *)malloc( max_N_bad_regions_for_malloc * sizeof( double ) );
 bad_Y1= (double *)malloc( max_N_bad_regions_for_malloc * sizeof( double ) );
 bad_X2= (double *)malloc( max_N_bad_regions_for_malloc * sizeof( double ) );
 bad_Y2= (double *)malloc( max_N_bad_regions_for_malloc * sizeof( double ) );
 if ( bad_X1 == NULL || bad_Y1 == NULL || bad_X2 == NULL || bad_Y2 == NULL ) {
  fprintf( stderr, "ERROR: cannot allocate memory for bad region arrays in read_wcs_catalog()\n" );
  if ( bad_X1 != NULL )
   free( bad_X1 );
  if ( bad_Y1 != NULL )
   free( bad_Y1 );
  if ( bad_X2 != NULL )
   free( bad_X2 );
  if ( bad_Y2 != NULL )
   free( bad_Y2 );
  fclose( f );
  return 1;
 }
 read_bad_CCD_regions_lst( bad_X1, bad_Y1, bad_X2, bad_Y2, &N_bad_regions );
 // count the proportion of blended sources
 i= 0;
 nodrop_counter= drop_zero_flux_counter= drop_no_flux_err_counter= drop_mag_99_counter= drop_mag_err_99_counter= drop_low_SNR_counter= blend_counter= 0;
 // Require ALL 10 fields to be parsed. fscanf returns the number of successful
 // conversions: 10 on a good line, -1 (EOF) at the end -- but 0..9 on a
 // malformed/truncated line, and it does NOT consume the offending input. The
 // old condition ( -1 < fscanf(...) ) was true for a 0 return, so a single
 // non-numeric/garbage token (e.g. a catalog left truncated or with an error
 // string when a child writing it was killed as the parent died, or a short
 // write on a full disk) made this loop re-read the same bytes forever -- a
 // 100% CPU, no-I/O infinite spin. Requiring == 10 stops cleanly on EOF and on
 // any corrupted line instead.
 while ( 10 == fscanf( f, "%d %lf %lf %lf %lf  %lf %lf %lf %lf %d", &stars[i].n_current_frame, &stars[i].ra_deg_measured, &stars[i].dec_deg_measured, &stars[i].x_pix, &stars[i].y_pix, &stars[i].flux, &stars[i].flux_err, &stars[i].mag, &stars[i].mag_err, &stars[i].flag ) ) {
  ///
  if ( stars[i].flux == 0 ) {
   drop_zero_flux_counter++;
   continue;
  }
  if ( stars[i].flux_err == 999999 ) {
   drop_no_flux_err_counter++;
   continue;
  }
  if ( stars[i].mag == 99.0000 ) {
   drop_mag_99_counter++;
   continue;
  }
  if ( stars[i].mag_err == 99.0000 ) {
   drop_mag_err_99_counter++;
   continue;
  }
  if ( stars[i].flux < MIN_SNR * stars[i].flux_err ) {
   drop_low_SNR_counter++;
   continue;
  }
  ///
  // if( stars[i].flag==0 )
  if ( stars[i].flag <= max_acceptable_SE_flag ) {
   stars[i].good_star= 1;
  } else {
   stars[i].good_star= 0;
   blend_counter++;
  }
 }
 if ( i > 0 && (double)blend_counter / (double)i > 0.33333 ) {
  fprintf( stderr, "The fraction of blended stars is high!\n" );
  // max_acceptable_SE_flag= 3;
  // fprintf( stderr, "The fraction of blended stars is high - will accept them for catalog matching!\nThe maximum acceptable Source Extractor flag is %d\n", max_acceptable_SE_flag);
 }
 fseek( f, 0, SEEK_SET ); // go back to the beginning of the log file
 // do the actual thing
 i= 0;
 nodrop_counter= drop_zero_flux_counter= drop_no_flux_err_counter= drop_mag_99_counter= drop_mag_err_99_counter= drop_low_SNR_counter= blend_counter= 0;
 // Require ALL 10 fields to be parsed. fscanf returns the number of successful
 // conversions: 10 on a good line, -1 (EOF) at the end -- but 0..9 on a
 // malformed/truncated line, and it does NOT consume the offending input. The
 // old condition ( -1 < fscanf(...) ) was true for a 0 return, so a single
 // non-numeric/garbage token (e.g. a catalog left truncated or with an error
 // string when a child writing it was killed as the parent died, or a short
 // write on a full disk) made this loop re-read the same bytes forever -- a
 // 100% CPU, no-I/O infinite spin. Requiring == 10 stops cleanly on EOF and on
 // any corrupted line instead.
 while ( 10 == fscanf( f, "%d %lf %lf %lf %lf  %lf %lf %lf %lf %d", &stars[i].n_current_frame, &stars[i].ra_deg_measured, &stars[i].dec_deg_measured, &stars[i].x_pix, &stars[i].y_pix, &stars[i].flux, &stars[i].flux_err, &stars[i].mag, &stars[i].mag_err, &stars[i].flag ) ) {
  ///
  if ( stars[i].flux == 0 ) {
   drop_zero_flux_counter++;
   continue;
  }
  if ( stars[i].flux_err == 999999 ) {
   drop_no_flux_err_counter++;
   continue;
  }
  if ( stars[i].mag == 99.0000 ) {
   drop_mag_99_counter++;
   continue;
  }
  if ( stars[i].mag_err == 99.0000 ) {
   drop_mag_err_99_counter++;
   continue;
  }
  if ( stars[i].flux < MIN_SNR * stars[i].flux_err ) {
   drop_low_SNR_counter++;
   continue;
  }
  ///
  // if( stars[i].flag==0 )
  if ( stars[i].flag <= max_acceptable_SE_flag ) {
   stars[i].good_star= 1;
  } else {
   stars[i].good_star= 0;
   blend_counter++;
  }
  //
  stars[i].ra_deg_measured_orig= stars[i].ra_deg_measured;
  stars[i].dec_deg_measured_orig= stars[i].dec_deg_measured;
  stars[i].cos_dec_measured= cos( stars[i].dec_deg_measured * M_PI / 180.0 ); // precompute for efficiency
  // set default values of the derived parameters
  stars[i].matched_with_astrometric_catalog= 0; // no catalog match at first
  stars[i].matched_with_photometric_catalog= 0; // no catalog match at first
  // stars[i].distance_from_image_edge= MIN( stars[i].x_pix, stars[i].y_pix );
  // stars[i].distance_from_image_edge= MIN( stars[i].distance_from_image_edge, X_im_size - stars[i].x_pix );
  // stars[i].distance_from_image_edge= MIN( stars[i].distance_from_image_edge, Y_im_size - stars[i].y_pix );
  // if ( stars[i].distance_from_image_edge < FRAME_EDGE_INDENT_PIXELS )
  if ( 1 == is_point_close_or_off_the_frame_edge( stars[i].x_pix, stars[i].y_pix, X_im_size, Y_im_size, FRAME_EDGE_INDENT_PIXELS ) ) {
   stars[i].good_star= 0;
  }
  // Reject detections that fall inside a bad CCD region (bad_region.lst)
  if ( N_bad_regions > 0 && 0 != exclude_region( bad_X1, bad_Y1, bad_X2, bad_Y2, N_bad_regions, stars[i].x_pix, stars[i].y_pix, bad_region_check_aperture_pix ) ) {
   stars[i].good_star= 0;
   counter_rejected_bad_region++;
  }
  if ( stars[i].good_star == 1 ) {
   good_stars_counter++;
  }
  //
  nodrop_counter++;
  //
  stars[i].estimated_local_correction_accuracy= 0.0; // initialize
  //
  // Initialize all the remaining stuff
  // stars[i].ucac4id[0]='\0';
  stars[i].d_ra= stars[i].d_dec= stars[i].computed_d_ra= stars[i].computed_d_dec= stars[i].corrected_ra_planefit= 0.0;
  stars[i].corrected_mag_ra= stars[i].catalog_mag_err= stars[i].local_correction_ra= stars[i].local_correction_dec= 0.0;
  stars[i].corrected_ra_local= stars[i].corrected_dec_local= stars[i].catalog_ra= stars[i].catalog_dec= 0.0;
  stars[i].catalog_ra_original= stars[i].catalog_dec_original= 0.0;
  stars[i].catalog_mag= stars[i].catalog_mag_err= stars[i].APASS_B= stars[i].APASS_B_err= stars[i].APASS_V= stars[i].APASS_V_err= 0.0;
  stars[i].APASS_r= stars[i].APASS_r_err= stars[i].APASS_i= stars[i].APASS_i_err= stars[i].Rc_computed_from_APASS_ri= stars[i].Rc_computed_from_APASS_ri_err= stars[i].Ic_computed_from_APASS_ri= stars[i].Ic_computed_from_APASS_ri_err= 0.0;
  stars[i].APASS_g= stars[i].APASS_g_err= 0.0;
  stars[i].photometric_catalog_ra= stars[i].photometric_catalog_dec= 0.0;
  stars[i].has_photometric_catalog_position= 0;
  //
  stars[i].observing_epoch_jd= JD;
  //
  i++;
  if ( i >= MAX_NUMBER_OF_STARS ) {
   fprintf( stderr, "ERROR: too many stars in the SExtractor catalog file %s\n", wcs_catalog_filename );
   fclose( f );
   free( bad_X1 );
   free( bad_Y1 );
   free( bad_X2 );
   free( bad_Y2 );
   return 1;
  }
 }
 //
 fprintf( stderr, "SExtractor catalog parsing summary: zero_flux=%d, no_flux_err=%d, no_mag=%d, no_mag_err=%d, low_SNR=%d, blended=%d, bad_region=%d, passed=%d\n", drop_zero_flux_counter, drop_no_flux_err_counter, drop_mag_99_counter, drop_mag_err_99_counter, drop_low_SNR_counter, blend_counter, counter_rejected_bad_region, nodrop_counter );
 //
 ( *number_of_stars_in_wcs_catalog )= i;
 fclose( f );
 free( bad_X1 );
 free( bad_Y1 );
 free( bad_X2 );
 free( bad_Y2 );
 if ( i < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR: too few stars (%d<%d) in the SExtractor catalog file %s\n", i, MIN_NUMBER_OF_STARS_ON_FRAME, wcs_catalog_filename );
  // Print the catalog for debug purposes
  fprintf( stderr, "Here are the first few lines of the catalog - check for obvious formatting problems:\n" );
  i= 0;
  f= fopen( wcs_catalog_filename, "r" );
  if ( f == NULL ) {
   fprintf( stderr, "ERROR: re-opening the catalog!\n" );
  } else {
   while ( NULL != fgets( sextractor_catalog_string, MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT, f ) ) {
    sextractor_catalog_string[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT - 1]= '\0'; // just in case
    fprintf( stderr, "%s\n", sextractor_catalog_string );
    // display only the first few lines
    i++;
    if ( i > 5 ) {
     break;
    }
   }
   fclose( f );
  }
  //
  return 1;
 }
 fprintf( stderr, "Got %d stars (including %d good ones) from the SExtractor catalog %s \n", i, good_stars_counter, wcs_catalog_filename );
 return 0;
}

// ----------------------------------------------------------------------
// Spatial index over the detected stars for UCAC5 catalog matching.
//
// The catalog matchers below used to scan the whole detected-star list for
// every catalog record - an O(N_catalog * N_detected) loop dominated by
// spherical-distance evaluations. This index cuts that to O(1) expected
// candidates per catalog record. The design follows the pixel-grid star
// matcher in src/ident_lib.c (build the index once over the fixed list,
// stream the other list as queries, scan the 3x3 cell neighborhood),
// adapted to the celestial sphere:
//  * Dec bands of height equal to the search radius; within each band, RA
//    columns of width radius/cos(Dec) so cells stay roughly square in true
//    angle. |Delta Dec| <= great-circle distance and the column width
//    covers the RA reach of the search circle at any Dec inside the band,
//    so the 3-band x 3-column neighborhood provably contains every star
//    within the search radius.
//  * The RA axis is bounded to the occupied arc instead of the full
//    circle. Fields straddling RA=0 are handled by the same shift-by-180
//    framing test as in src/catalogs/read_tycho2.c: RA spans are computed
//    in both the native and the 180-deg-shifted frame and the tighter
//    framing wins, so the occupied arc is always contiguous in the frame
//    the grid uses.
//  * Cells store detected-star indices in ascending order (flat CSR
//    layout, no per-query allocations - a lesson from ident_lib.c where
//    the per-query linked-list copying is pure overhead), and collected
//    candidates are returned in ascending index order. The ordering is
//    load-bearing: the matchers take the FIRST qualifying star in index
//    order, so candidate enumeration must reproduce the brute-force scan
//    order for the results to stay identical.
// The pre-index implementations are kept compiled as *_bruteforce()
// backups; set VAST_UCAC5_MATCH_BRUTEFORCE=1 to use them (A/B testing).
// ----------------------------------------------------------------------

#define SPATIAL_GRID_MIN_COS_DEC 0.02

struct detected_star_spatial_grid {
 double radius_deg;
 double ra_shift_deg;    // 0.0 or 180.0: frame shift applied to RA before computing offsets (RA=0 wrap)
 double ra_origin_deg;   // origin of the RA offset axis in the shifted frame
 double ra_span_deg;     // extent of the populated RA offset range
 double dec_origin_deg;
 int n_bands;
 int *band_ncols;
 double *band_col_width_deg;
 long *band_cell_offset; // index of each band's first cell in the flat cell arrays
 long n_cells;
 long *cell_start;       // CSR: items of cell c are item_idx[cell_start[c]..cell_start[c+1])
 int *item_idx;
 long n_items;
 int *scratch;           // candidate buffer sized n_items, so collection can never overflow
};

static void free_detected_star_spatial_grid( struct detected_star_spatial_grid *g ) {
 if ( g == NULL )
  return;
 if ( g->band_ncols != NULL )
  free( g->band_ncols );
 if ( g->band_col_width_deg != NULL )
  free( g->band_col_width_deg );
 if ( g->band_cell_offset != NULL )
  free( g->band_cell_offset );
 if ( g->cell_start != NULL )
  free( g->cell_start );
 if ( g->item_idx != NULL )
  free( g->item_idx );
 if ( g->scratch != NULL )
  free( g->scratch );
 free( g );
 return;
}

// Build the index over the detected stars. If use_good_star_limit != 0 only
// the first 'limit' stars with good_star==1 are indexed (in index order),
// reproducing the eligibility set of the brute-force local-UCAC5 scan;
// otherwise all N stars are indexed (the remote-path re-match loops scan
// every star). Returns NULL on allocation failure or an empty eligible set;
// the callers fall back to the brute-force implementations in that case.
static struct detected_star_spatial_grid *build_detected_star_spatial_grid( struct detected_star *stars, int N, int use_good_star_limit, int limit, double radius_deg ) {
 struct detected_star_spatial_grid *g;
 int *eligible;
 long n_eligible;
 long i;
 int star_index;
 double ra, dec, ras;
 double ra_min_native, ra_max_native, ra_min_shifted, ra_max_shifted;
 double dec_min, dec_max;
 double span_native, span_shifted;
 double dec_lo, dec_hi, cos_edge, cos_lo, cos_hi;
 int band, col;
 long cell, total_cells;
 long *fill_cursor;

 if ( N < 1 || radius_deg <= 0.0 ) {
  return NULL;
 }
 eligible= (int *)malloc( (size_t)N * sizeof( int ) );
 if ( eligible == NULL ) {
  return NULL;
 }
 n_eligible= 0;
 for ( star_index= 0; star_index < N; star_index++ ) {
  if ( use_good_star_limit != 0 ) {
   if ( stars[star_index].good_star != 1 ) {
    continue;
   }
   if ( n_eligible == (long)limit ) {
    break;
   }
  }
  eligible[n_eligible]= star_index;
  n_eligible++;
 }
 if ( n_eligible < 1 ) {
  free( eligible );
  return NULL;
 }

 g= (struct detected_star_spatial_grid *)malloc( sizeof( struct detected_star_spatial_grid ) );
 if ( g == NULL ) {
  free( eligible );
  return NULL;
 }
 g->band_ncols= NULL;
 g->band_col_width_deg= NULL;
 g->band_cell_offset= NULL;
 g->cell_start= NULL;
 g->item_idx= NULL;
 g->scratch= NULL;
 g->radius_deg= radius_deg;
 g->n_items= n_eligible;

 // RA framing: native vs shifted by 180 deg - the tighter span wins, so a
 // field straddling RA=0 is contiguous in the frame the grid uses
 ra_min_native= 360.0;
 ra_max_native= 0.0;
 ra_min_shifted= 360.0;
 ra_max_shifted= 0.0;
 dec_min= 90.0;
 dec_max= -90.0;
 for ( i= 0; i < n_eligible; i++ ) {
  ra= stars[eligible[i]].ra_deg_measured;
  dec= stars[eligible[i]].dec_deg_measured;
  if ( ra < ra_min_native )
   ra_min_native= ra;
  if ( ra > ra_max_native )
   ra_max_native= ra;
  ras= ra + 180.0;
  if ( ras >= 360.0 )
   ras= ras - 360.0;
  if ( ras < ra_min_shifted )
   ra_min_shifted= ras;
  if ( ras > ra_max_shifted )
   ra_max_shifted= ras;
  if ( dec < dec_min )
   dec_min= dec;
  if ( dec > dec_max )
   dec_max= dec;
 }
 span_native= ra_max_native - ra_min_native;
 span_shifted= ra_max_shifted - ra_min_shifted;
 if ( span_shifted < span_native ) {
  g->ra_shift_deg= 180.0;
  g->ra_origin_deg= ra_min_shifted - radius_deg;
  g->ra_span_deg= span_shifted + 2.0 * radius_deg;
 } else {
  g->ra_shift_deg= 0.0;
  g->ra_origin_deg= ra_min_native - radius_deg;
  g->ra_span_deg= span_native + 2.0 * radius_deg;
 }
 g->dec_origin_deg= dec_min - radius_deg;
 g->n_bands= (int)( ( dec_max + radius_deg - g->dec_origin_deg ) / radius_deg ) + 1;

 g->band_ncols= (int *)malloc( (size_t)g->n_bands * sizeof( int ) );
 g->band_col_width_deg= (double *)malloc( (size_t)g->n_bands * sizeof( double ) );
 g->band_cell_offset= (long *)malloc( (size_t)( g->n_bands + 1 ) * sizeof( long ) );
 if ( g->band_ncols == NULL || g->band_col_width_deg == NULL || g->band_cell_offset == NULL ) {
  free( eligible );
  free_detected_star_spatial_grid( g );
  return NULL;
 }
 total_cells= 0;
 for ( band= 0; band < g->n_bands; band++ ) {
  dec_lo= g->dec_origin_deg + (double)band * radius_deg;
  dec_hi= dec_lo + radius_deg;
  if ( dec_lo < -90.0 )
   dec_lo= -90.0;
  if ( dec_hi > 90.0 )
   dec_hi= 90.0;
  cos_lo= cos( dec_lo * M_PI / 180.0 );
  cos_hi= cos( dec_hi * M_PI / 180.0 );
  cos_edge= ( cos_lo < cos_hi ) ? cos_lo : cos_hi;
  if ( cos_edge < SPATIAL_GRID_MIN_COS_DEC )
   cos_edge= SPATIAL_GRID_MIN_COS_DEC;
  g->band_col_width_deg[band]= radius_deg / cos_edge;
  g->band_ncols[band]= (int)( g->ra_span_deg / g->band_col_width_deg[band] ) + 1;
  g->band_cell_offset[band]= total_cells;
  total_cells= total_cells + (long)g->band_ncols[band];
 }
 g->band_cell_offset[g->n_bands]= total_cells;
 g->n_cells= total_cells;

 g->cell_start= (long *)malloc( (size_t)( g->n_cells + 1 ) * sizeof( long ) );
 g->item_idx= (int *)malloc( (size_t)n_eligible * sizeof( int ) );
 g->scratch= (int *)malloc( (size_t)n_eligible * sizeof( int ) );
 fill_cursor= (long *)malloc( (size_t)g->n_cells * sizeof( long ) );
 if ( g->cell_start == NULL || g->item_idx == NULL || g->scratch == NULL || fill_cursor == NULL ) {
  if ( fill_cursor != NULL )
   free( fill_cursor );
  free( eligible );
  free_detected_star_spatial_grid( g );
  return NULL;
 }
 for ( cell= 0; cell <= g->n_cells; cell++ ) {
  g->cell_start[cell]= 0;
 }
 // counting pass
 for ( i= 0; i < n_eligible; i++ ) {
  ra= stars[eligible[i]].ra_deg_measured;
  dec= stars[eligible[i]].dec_deg_measured;
  ras= ra + g->ra_shift_deg;
  if ( ras >= 360.0 )
   ras= ras - 360.0;
  band= (int)( ( dec - g->dec_origin_deg ) / radius_deg );
  if ( band < 0 )
   band= 0;
  if ( band >= g->n_bands )
   band= g->n_bands - 1;
  col= (int)( ( ras - g->ra_origin_deg ) / g->band_col_width_deg[band] );
  if ( col < 0 )
   col= 0;
  if ( col >= g->band_ncols[band] )
   col= g->band_ncols[band] - 1;
  cell= g->band_cell_offset[band] + (long)col;
  g->cell_start[cell + 1]= g->cell_start[cell + 1] + 1;
 }
 for ( cell= 0; cell < g->n_cells; cell++ ) {
  g->cell_start[cell + 1]= g->cell_start[cell + 1] + g->cell_start[cell];
 }
 for ( cell= 0; cell < g->n_cells; cell++ ) {
  fill_cursor[cell]= g->cell_start[cell];
 }
 // fill pass: eligible[] is in ascending star-index order, so each cell's
 // item list comes out ascending - required for the first-match semantics
 for ( i= 0; i < n_eligible; i++ ) {
  ra= stars[eligible[i]].ra_deg_measured;
  dec= stars[eligible[i]].dec_deg_measured;
  ras= ra + g->ra_shift_deg;
  if ( ras >= 360.0 )
   ras= ras - 360.0;
  band= (int)( ( dec - g->dec_origin_deg ) / radius_deg );
  if ( band < 0 )
   band= 0;
  if ( band >= g->n_bands )
   band= g->n_bands - 1;
  col= (int)( ( ras - g->ra_origin_deg ) / g->band_col_width_deg[band] );
  if ( col < 0 )
   col= 0;
  if ( col >= g->band_ncols[band] )
   col= g->band_ncols[band] - 1;
  cell= g->band_cell_offset[band] + (long)col;
  g->item_idx[fill_cursor[cell]]= eligible[i];
  fill_cursor[cell]= fill_cursor[cell] + 1;
 }
 free( fill_cursor );
 free( eligible );
 return g;
}

// Collect the indices of all indexed stars that could match (ra_deg, dec_deg)
// into g->scratch, in ascending index order. Returns the number of candidates
// (never exceeds g->n_items). The column span is +-2 rather than +-1: the
// local matcher accepts on the true angular distance (a circle, for which
// +-1 column suffices), but the remote-path re-match loops accept on a BOX
// test (|dDec| < r AND dRA*cos(Dec) < r) whose RA extreme reaches a full
// column width from the query; with the query near a column boundary such a
// star lands two columns away. +-2 columns cover the box for any query
// position; the extra candidates are harmlessly rejected by the per-pair
// tests, which are unchanged from the brute-force implementations.
static long spatial_grid_collect_candidates( struct detected_star_spatial_grid *g, double ra_deg, double dec_deg ) {
 double ras, off_dec;
 int band_center, band, db;
 int col_center, col, dc;
 long cell, item;
 long n_collected;
 long sort_i, sort_j;
 int sort_tmp;

 ras= ra_deg + g->ra_shift_deg;
 if ( ras >= 360.0 )
  ras= ras - 360.0;
 off_dec= dec_deg - g->dec_origin_deg;
 band_center= (int)floor( off_dec / g->radius_deg );
 n_collected= 0;
 for ( db= -1; db <= 1; db++ ) {
  band= band_center + db;
  if ( band < 0 || band >= g->n_bands ) {
   continue;
  }
  col_center= (int)floor( ( ras - g->ra_origin_deg ) / g->band_col_width_deg[band] );
  for ( dc= -2; dc <= 2; dc++ ) {
   col= col_center + dc;
   if ( col < 0 || col >= g->band_ncols[band] ) {
    continue;
   }
   cell= g->band_cell_offset[band] + (long)col;
   for ( item= g->cell_start[cell]; item < g->cell_start[cell + 1]; item++ ) {
    g->scratch[n_collected]= g->item_idx[item];
    n_collected++;
   }
  }
 }
 // restore global ascending index order across the visited cells
 // (insertion sort - the candidate list is tiny)
 for ( sort_i= 1; sort_i < n_collected; sort_i++ ) {
  sort_tmp= g->scratch[sort_i];
  sort_j= sort_i - 1;
  while ( sort_j >= 0 && g->scratch[sort_j] > sort_tmp ) {
   g->scratch[sort_j + 1]= g->scratch[sort_j];
   sort_j= sort_j - 1;
  }
  g->scratch[sort_j + 1]= sort_tmp;
 }
 return n_collected;
}

// Pre-spatial-index implementations kept as compiled runtime-selectable
// backups (set VAST_UCAC5_MATCH_BRUTEFORCE=1 to use them)
int read_UCAC5_from_vizquery_bruteforce( struct detected_star *stars, int N, char *vizquery_output_filename, struct str_catalog_search_parameters *catalog_search_parameters );
int search_UCAC5_localcopy_bruteforce( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters );
int search_UCAC5_at_scan_bruteforce( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters );

int read_UCAC5_from_vizquery( struct detected_star *stars, int N, char *vizquery_output_filename, struct str_catalog_search_parameters *catalog_search_parameters ) {
 struct detected_star_spatial_grid *spatial_grid;
 long n_spatial_grid_candidates;
 long candidate_counter;
 FILE *f;
 char string[1024];
 int i;
 double measured_ra, measured_dec, distance, catalog_ra, catalog_dec, catalog_mag; //,catalog_mag_err;
 double catalog_ra_original, catalog_dec_original;
 double cos_delta;
 double ra_diff_rematch;
 int N_stars_matched_with_astrometric_catalog= 0;

 double epoch, pmRA, e_pmRA, pmDE, e_pmDE;

 double observing_epoch_jy, dt;

 if ( NULL != getenv( "VAST_UCAC5_MATCH_BRUTEFORCE" ) ) {
  return read_UCAC5_from_vizquery_bruteforce( stars, N, vizquery_output_filename, catalog_search_parameters );
 }
 f= fopen( vizquery_output_filename, "r" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR: Cannot open %s for reading in read_UCAC5_from_vizquery()\n", vizquery_output_filename );
  return 1;
 }
 spatial_grid= build_detected_star_spatial_grid( stars, N, 0, 0, catalog_search_parameters->search_radius_deg );
 if ( spatial_grid == NULL ) {
  fprintf( stderr, "WARNING: cannot build the spatial index - falling back to the brute-force match\n" );
  fclose( f );
  return read_UCAC5_from_vizquery_bruteforce( stars, N, vizquery_output_filename, catalog_search_parameters );
 }
 while ( NULL != fgets( string, 1024, f ) ) {
  if ( string[0] == '#' )
   continue;
  if ( string[0] == '\n' )
   continue;
  if ( string[0] == '-' )
   continue;
  if ( string[0] == '_' )
   continue;
  if ( string[0] == ' ' )
   continue;
  if ( string[0] != ' ' && string[0] != '0' && string[0] != '1' && string[0] != '2' && string[0] != '3' && string[0] != '4' && string[0] != '5' && string[0] != '6' && string[0] != '7' && string[0] != '8' && string[0] != '9' )
   continue;

  // This returns only stars with measured PM
  // if( 8>sscanf(string,"%lf %lf %lf  %lf %lf %lf  %lf %lf %lf %lf %lf",&measured_ra,&measured_dec,&distance, &catalog_ra,&catalog_dec,&catalog_mag,&epoch, &pmRA,&e_pmRA,&pmDE,&e_pmDE) )continue;
  epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  if ( 8 > sscanf( string, "%lf %lf %lf  %lf %lf %lf  %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &catalog_mag, &epoch, &pmRA, &e_pmRA, &pmDE, &e_pmDE ) ) {
   if ( 6 > sscanf( string, "%lf %lf %lf  %lf %lf %lf  %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &catalog_mag, &epoch, &pmRA, &e_pmRA, &pmDE, &e_pmDE ) ) {
    continue;
   }
   epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  }

  cos_delta= cos( catalog_dec * M_PI / 180.0 );

  ///////////////// Account for proper motion /////////////////
  catalog_ra_original= catalog_ra;
  catalog_dec_original= catalog_dec;
  //  assuming the epoch is a Julian Year https://en.wikipedia.org/wiki/Epoch_(astronomy)#Julian_years_and_J2000
  //  assuming observing_epoch_jd is the same for all stars!
  observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
  dt= observing_epoch_jy - epoch;
  // https://vizier.cds.unistra.fr/viz-bin/VizieR?-source=I/340
  // pmRA is UCAC/Gaia proper motion in RA*cosDE
  // Guard against division by zero near celestial poles
  if ( fabs( cos_delta ) > 1e-6 ) {
   catalog_ra= catalog_ra + pmRA / ( 3600000 * cos_delta ) * dt;
  }
  catalog_dec= catalog_dec + pmDE / 3600000 * dt;
  /////////////////////////////////////////////////////////////

  // Now find which input star that was
  n_spatial_grid_candidates= spatial_grid_collect_candidates( spatial_grid, measured_ra, measured_dec );
  for ( candidate_counter= 0; candidate_counter < n_spatial_grid_candidates; candidate_counter++ ) {
   i= spatial_grid->scratch[candidate_counter];
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    continue;
   }
   if ( fabs( stars[i].dec_deg_measured - measured_dec ) < catalog_search_parameters->search_radius_deg ) {
    // Handle RA wrapping near the 0/360 boundary
    ra_diff_rematch= fabs( stars[i].ra_deg_measured - measured_ra );
    if ( ra_diff_rematch > 180.0 ) {
     ra_diff_rematch= 360.0 - ra_diff_rematch;
    }
    if ( ra_diff_rematch * cos_delta < catalog_search_parameters->search_radius_deg ) {
     if ( distance > catalog_search_parameters->search_radius_deg * 3600 ) {
      continue;
     }

     // if we are here - this is a match
     stars[i].matched_with_astrometric_catalog= 1;
     stars[i].d_ra= ra_diff_normalized_for_wraparound( catalog_ra, measured_ra );
     stars[i].d_dec= catalog_dec - measured_dec;
     stars[i].catalog_ra= catalog_ra;
     stars[i].catalog_dec= catalog_dec;
     stars[i].catalog_mag= catalog_mag;
     // stars[i].catalog_mag_err=catalog_mag_err;
     stars[i].catalog_mag_err= 0.0;
     stars[i].catalog_ra_original= catalog_ra_original;
     stars[i].catalog_dec_original= catalog_dec_original;
     // strncpy(stars[i].ucac4id,ucac4id,32);stars[i].ucac4id[32-1]='\0';
     //
     stars[i].match_distance_astrometric_catalog_arcsec= distance;

     // reset photometric info
     stars[i].APASS_B= 0.0;
     stars[i].APASS_B_err= 0.0;
     stars[i].APASS_V= 0.0;
     stars[i].APASS_V_err= 0.0;
     stars[i].APASS_r= 0.0;
     stars[i].APASS_r_err= 0.0;
     stars[i].APASS_i= 0.0;
     stars[i].APASS_i_err= 0.0;
     stars[i].Rc_computed_from_APASS_ri= 0.0;
     stars[i].Rc_computed_from_APASS_ri_err= 0.0;
     stars[i].Ic_computed_from_APASS_ri= 0.0;
     stars[i].Ic_computed_from_APASS_ri_err= 0.0;
     stars[i].APASS_g= 0.0;
     stars[i].APASS_g_err= 0.0;
     //     }

     N_stars_matched_with_astrometric_catalog++;
     // fprintf(stderr,"DEBUG MATCHED: stars[i].x_pix= %8.3lf\n",stars[i].x_pix);
     break; // like if we assume there will be only one match within distance - why not?
    }
   }
  } // for(i=0;i<N;i++)
 }
 fclose( f );
 free_detected_star_spatial_grid( spatial_grid );
 fprintf( stderr, "Matched %d stars with UCAC5 using vizquery.\n", N_stars_matched_with_astrometric_catalog );
 if ( N_stars_matched_with_astrometric_catalog < 5 ) {
  fprintf( stderr, "ERROR: too few stars matched (%d, need at least 5) with the UCAC5 astrometric catalog via VizieR vizquery!\n", N_stars_matched_with_astrometric_catalog );
  return 1;
 }
 return 0;
}

// Pre-spatial-index implementation of read_UCAC5_from_vizquery(), kept compiled as a
// runtime-selectable backup: set VAST_UCAC5_MATCH_BRUTEFORCE=1 to use it.
int read_UCAC5_from_vizquery_bruteforce( struct detected_star *stars, int N, char *vizquery_output_filename, struct str_catalog_search_parameters *catalog_search_parameters ) {
 FILE *f;
 char string[1024];
 int i;
 double measured_ra, measured_dec, distance, catalog_ra, catalog_dec, catalog_mag; //,catalog_mag_err;
 double catalog_ra_original, catalog_dec_original;
 double cos_delta;
 double ra_diff_rematch;
 int N_stars_matched_with_astrometric_catalog= 0;

 double epoch, pmRA, e_pmRA, pmDE, e_pmDE;

 double observing_epoch_jy, dt;

 f= fopen( vizquery_output_filename, "r" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR: Cannot open %s for reading in read_UCAC5_from_vizquery()\n", vizquery_output_filename );
  return 1;
 }
 while ( NULL != fgets( string, 1024, f ) ) {
  if ( string[0] == '#' )
   continue;
  if ( string[0] == '\n' )
   continue;
  if ( string[0] == '-' )
   continue;
  if ( string[0] == '_' )
   continue;
  if ( string[0] == ' ' )
   continue;
  if ( string[0] != ' ' && string[0] != '0' && string[0] != '1' && string[0] != '2' && string[0] != '3' && string[0] != '4' && string[0] != '5' && string[0] != '6' && string[0] != '7' && string[0] != '8' && string[0] != '9' )
   continue;

  // This returns only stars with measured PM
  // if( 8>sscanf(string,"%lf %lf %lf  %lf %lf %lf  %lf %lf %lf %lf %lf",&measured_ra,&measured_dec,&distance, &catalog_ra,&catalog_dec,&catalog_mag,&epoch, &pmRA,&e_pmRA,&pmDE,&e_pmDE) )continue;
  epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  if ( 8 > sscanf( string, "%lf %lf %lf  %lf %lf %lf  %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &catalog_mag, &epoch, &pmRA, &e_pmRA, &pmDE, &e_pmDE ) ) {
   if ( 6 > sscanf( string, "%lf %lf %lf  %lf %lf %lf  %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &catalog_mag, &epoch, &pmRA, &e_pmRA, &pmDE, &e_pmDE ) ) {
    continue;
   }
   epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  }

  cos_delta= cos( catalog_dec * M_PI / 180.0 );

  ///////////////// Account for proper motion /////////////////
  catalog_ra_original= catalog_ra;
  catalog_dec_original= catalog_dec;
  //  assuming the epoch is a Julian Year https://en.wikipedia.org/wiki/Epoch_(astronomy)#Julian_years_and_J2000
  //  assuming observing_epoch_jd is the same for all stars!
  observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
  dt= observing_epoch_jy - epoch;
  // https://vizier.cds.unistra.fr/viz-bin/VizieR?-source=I/340
  // pmRA is UCAC/Gaia proper motion in RA*cosDE
  // Guard against division by zero near celestial poles
  if ( fabs( cos_delta ) > 1e-6 ) {
   catalog_ra= catalog_ra + pmRA / ( 3600000 * cos_delta ) * dt;
  }
  catalog_dec= catalog_dec + pmDE / 3600000 * dt;
  /////////////////////////////////////////////////////////////

  // Now find which input star that was
  for ( i= 0; i < N; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    continue;
   }
   if ( fabs( stars[i].dec_deg_measured - measured_dec ) < catalog_search_parameters->search_radius_deg ) {
    // Handle RA wrapping near the 0/360 boundary
    ra_diff_rematch= fabs( stars[i].ra_deg_measured - measured_ra );
    if ( ra_diff_rematch > 180.0 ) {
     ra_diff_rematch= 360.0 - ra_diff_rematch;
    }
    if ( ra_diff_rematch * cos_delta < catalog_search_parameters->search_radius_deg ) {
     if ( distance > catalog_search_parameters->search_radius_deg * 3600 ) {
      continue;
     }

     // if we are here - this is a match
     stars[i].matched_with_astrometric_catalog= 1;
     stars[i].d_ra= ra_diff_normalized_for_wraparound( catalog_ra, measured_ra );
     stars[i].d_dec= catalog_dec - measured_dec;
     stars[i].catalog_ra= catalog_ra;
     stars[i].catalog_dec= catalog_dec;
     stars[i].catalog_mag= catalog_mag;
     // stars[i].catalog_mag_err=catalog_mag_err;
     stars[i].catalog_mag_err= 0.0;
     stars[i].catalog_ra_original= catalog_ra_original;
     stars[i].catalog_dec_original= catalog_dec_original;
     // strncpy(stars[i].ucac4id,ucac4id,32);stars[i].ucac4id[32-1]='\0';
     //
     stars[i].match_distance_astrometric_catalog_arcsec= distance;

     // reset photometric info
     stars[i].APASS_B= 0.0;
     stars[i].APASS_B_err= 0.0;
     stars[i].APASS_V= 0.0;
     stars[i].APASS_V_err= 0.0;
     stars[i].APASS_r= 0.0;
     stars[i].APASS_r_err= 0.0;
     stars[i].APASS_i= 0.0;
     stars[i].APASS_i_err= 0.0;
     stars[i].Rc_computed_from_APASS_ri= 0.0;
     stars[i].Rc_computed_from_APASS_ri_err= 0.0;
     stars[i].Ic_computed_from_APASS_ri= 0.0;
     stars[i].Ic_computed_from_APASS_ri_err= 0.0;
     stars[i].APASS_g= 0.0;
     stars[i].APASS_g_err= 0.0;
     //     }

     N_stars_matched_with_astrometric_catalog++;
     // fprintf(stderr,"DEBUG MATCHED: stars[i].x_pix= %8.3lf\n",stars[i].x_pix);
     break; // like if we assume there will be only one match within distance - why not?
    }
   }
  } // for(i=0;i<N;i++)
 }
 fclose( f );
 fprintf( stderr, "Matched %d stars with UCAC5 using vizquery.\n", N_stars_matched_with_astrometric_catalog );
 if ( N_stars_matched_with_astrometric_catalog < 5 ) {
  fprintf( stderr, "ERROR: too few stars matched (%d, need at least 5) with the UCAC5 astrometric catalog via VizieR vizquery!\n", N_stars_matched_with_astrometric_catalog );
  return 1;
 }
 return 0;
}

int read_PANSTARRS1_from_vizquery( struct detected_star *stars, int N, char *vizquery_output_filename, struct str_catalog_search_parameters *catalog_search_parameters ) {
 FILE *f;
 char string[1024];
 int i;
 double measured_ra, measured_dec, distance, catalog_ra, catalog_dec;
 double cos_delta;
 int N_stars_matched_with_photometric_catalog= 0;

 double PS1_g;
 double PS1_g_err;
 double PS1_r;
 double PS1_r_err;
 double PS1_i;
 double PS1_i_err;
 double PS1_gr;
 double PS1_gr_err;
 double B0, B1, E;

 double APASS_B;
 double APASS_B_err;
 double APASS_V;
 double APASS_V_err;
 double APASS_r;
 double APASS_r_err;
 double APASS_i;
 double APASS_i_err;
 double APASS_g;
 double APASS_g_err;

 int found_end_marker= 0; // Variable to track if "#END#   " is present
 int found_vizier_error_marker= 0; // Set to 1 if VizieR internal error is found

 f= fopen( vizquery_output_filename, "r" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR: Cannot open %s for reading in read_PANSTARRS1_from_vizquery()\n", vizquery_output_filename );
  return 1;
 }
 while ( NULL != fgets( string, 1024, f ) ) {
  // quickly check the first character of the input string
  if ( string[0] == '\n' )
   continue;
  if ( string[0] == '-' )
   continue;
  if ( string[0] == '_' )
   continue;
  if ( string[0] == ' ' )
   continue;

  // Check for "#END#   " at the start of the line
  if ( strncmp( string, "#END#   ", 8 ) == 0 ) {
   found_end_marker= 1;
   break; // we are already at the end of input
  }

  // Check for "#INFO QUERY_STATUS=ERROR" - a sign of VizieR internal error
  if ( strncmp( string, "#INFO QUERY_STATUS=ERROR", 24 ) == 0 ) {
   found_vizier_error_marker= 1;
   fprintf( stderr, "WARNING: found an error message in VizieR response!\n" );
   break; // VizieR problem
  }

  // sadly, the following can only be checked after searching for "#END#   "
  if ( string[0] == '#' )
   continue;
  if ( string[0] != ' ' && string[0] != '0' && string[0] != '1' && string[0] != '2' && string[0] != '3' && string[0] != '4' && string[0] != '5' && string[0] != '6' && string[0] != '7' && string[0] != '8' && string[0] != '9' )
   continue;

  PS1_g= PS1_g_err= PS1_r= PS1_r_err= PS1_i= PS1_i_err= 0.0;                                   // reset, just in case
  APASS_B= APASS_B_err= APASS_V= APASS_V_err= APASS_r= APASS_r_err= APASS_i= APASS_i_err= 0.0; // reset, just in case
  //                                         g  eg   r  er   i  ei
  if ( 11 > sscanf( string, "%lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf ", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &PS1_g, &PS1_g_err, &PS1_r, &PS1_r_err, &PS1_i, &PS1_i_err ) )
   continue;
  // fprintf(stderr,"\n\n DEBUG \n#%s#%lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf\n",
  // string,
  // measured_ra,measured_dec,distance,catalog_ra,catalog_dec,   APASS_B, APASS_B_err, APASS_V, APASS_V_err, APASS_r, APASS_r_err, APASS_i, APASS_i_err
  //);

  // crude range check
  if ( 0.0 >= PS1_g )
   continue;
  if ( 0.0 >= PS1_g_err )
   continue;
  if ( 0.0 >= PS1_r )
   continue;
  if ( 0.0 >= PS1_r_err )
   continue;
  if ( 0.0 >= PS1_i )
   continue;
  if ( 0.0 >= PS1_i_err )
   continue;
  //
  // Convert PS1 to APASS following http://adsabs.harvard.edu/abs/2012ApJ...750...99T
  // y = A0 + A1 x + A2 x2 = B0 + B1 x
  PS1_gr= PS1_g - PS1_r;
  PS1_gr_err= sqrt( PS1_g_err * PS1_g_err + PS1_r_err * PS1_r_err );
  B0= 0.213;
  B1= 0.587;
  E= 0.034;
  APASS_B= PS1_g + B0 + B1 * PS1_gr;
  APASS_B_err= sqrt( PS1_g_err * PS1_g_err + B1 * PS1_gr_err * B1 * PS1_gr_err + E * E );
  B0= 0.006;
  B1= 0.474;
  E= 0.012;
  APASS_V= PS1_r + B0 + B1 * PS1_gr;
  APASS_V_err= sqrt( PS1_r_err * PS1_r_err + B1 * PS1_gr_err * B1 * PS1_gr_err + E * E );
  B0= -0.001;
  B1= 0.011;
  E= 0.004;
  APASS_r= PS1_r + B0 + B1 * PS1_gr;
  APASS_r_err= sqrt( PS1_r_err * PS1_r_err + B1 * PS1_gr_err * B1 * PS1_gr_err + E * E );
  B0= -0.004;
  B1= 0.020;
  E= 0.005;
  APASS_i= PS1_i + B0 + B1 * PS1_gr;
  APASS_i_err= sqrt( PS1_i_err * PS1_i_err + B1 * PS1_gr_err * B1 * PS1_gr_err + E * E );
  //
  APASS_g= PS1_g;
  APASS_g_err= PS1_g_err;
  //

  cos_delta= cos( measured_dec * M_PI / 180.0 );
  for ( i= 0; i < N; i++ ) {
   // Consider only stars matched earlier with the astrometric catalog
   if ( stars[i].matched_with_astrometric_catalog != 1 )
    continue;
   // Don not consider stars that were matched earlier
   if ( stars[i].matched_with_photometric_catalog == 1 )
    continue;
   if ( fabs( stars[i].dec_deg_measured - measured_dec ) < catalog_search_parameters->search_radius_deg )
    if ( fabs( stars[i].ra_deg_measured - measured_ra ) * cos_delta < catalog_search_parameters->search_radius_deg ) {
     if ( distance > catalog_search_parameters->search_radius_deg * 3600 )
      continue;
     stars[i].matched_with_photometric_catalog= 1;
     stars[i].has_photometric_catalog_position= 1;
     stars[i].photometric_catalog_ra= catalog_ra;
     stars[i].photometric_catalog_dec= catalog_dec;

     // if the star is matched with APASS
     if ( 0.0 != APASS_B && 0.0 != APASS_V && 0.0 != APASS_r && 0.0 != APASS_i ) {
      // If there is no error estimate, assume some typical value
      if ( 0.0 == APASS_B_err )
       APASS_B_err= 0.05;
      if ( 0.0 == APASS_V_err )
       APASS_V_err= 0.05;
      if ( 0.0 == APASS_r_err )
       APASS_r_err= 0.05;
      if ( 0.0 == APASS_i_err )
       APASS_i_err= 0.05;
      //
      stars[i].APASS_B= APASS_B;
      stars[i].APASS_B_err= APASS_B_err;
      stars[i].APASS_V= APASS_V;
      stars[i].APASS_V_err= APASS_V_err;
      stars[i].APASS_r= APASS_r;
      stars[i].APASS_r_err= APASS_r_err;
      stars[i].APASS_i= APASS_i;
      stars[i].APASS_i_err= APASS_i_err;
      stars[i].APASS_g= APASS_g;
      stars[i].APASS_g_err= APASS_g_err;

      // Jester et al. (2005) https://ui.adsabs.harvard.edu/abs/2005AJ....130..873J
      // All stars with Rc-Ic < 1.15
      // V-R    =    1.09*(r-i) + 0.22        0.03
      // R-I    =    1.00*(r-i) + 0.21        0.01
      stars[i].Rc_computed_from_APASS_ri= APASS_V - 1.09 * ( APASS_r - APASS_i ) - 0.22;
      stars[i].Rc_computed_from_APASS_ri_err= sqrt( 1.09 * 1.09 * ( APASS_r_err * APASS_r_err + APASS_i_err * APASS_i_err ) + 0.03 * 0.03 );
      // Forgot the V error
      stars[i].Rc_computed_from_APASS_ri_err= sqrt( stars[i].Rc_computed_from_APASS_ri_err * stars[i].Rc_computed_from_APASS_ri_err + APASS_V_err * APASS_V_err );
      //////////////////////////////////////////////////
      // Ic = Rc - (R-I); until 2026-11-23 the 0.21 was added instead of subtracted,
      // which made every Ic 0.42 mag too faint
      stars[i].Ic_computed_from_APASS_ri= stars[i].Rc_computed_from_APASS_ri - 1.00 * ( APASS_r - APASS_i ) - 0.21;
      stars[i].Ic_computed_from_APASS_ri_err= stars[i].Rc_computed_from_APASS_ri_err;
      //////////////////////////////////////////////////
     } else {
      stars[i].APASS_B= 0.0;
      stars[i].APASS_B_err= 0.0;
      stars[i].APASS_V= 0.0;
      stars[i].APASS_V_err= 0.0;
      stars[i].APASS_r= 0.0;
      stars[i].APASS_r_err= 0.0;
      stars[i].APASS_i= 0.0;
      stars[i].APASS_i_err= 0.0;
      stars[i].Rc_computed_from_APASS_ri= 0.0;
      stars[i].Rc_computed_from_APASS_ri_err= 0.0;
      stars[i].Ic_computed_from_APASS_ri= 0.0;
      stars[i].Ic_computed_from_APASS_ri_err= 0.0;
      stars[i].APASS_g= 0.0;
      stars[i].APASS_g_err= 0.0;
     }

     N_stars_matched_with_photometric_catalog++;
     // fprintf(stderr,"DEBUG MATCHED: stars[i].x_pix= %8.3lf\n",stars[i].x_pix);
    }
   // if( fabs(stars[i].dec_deg_measured-measured_dec)<MAX_DEVIATION_AT_FIRST_STEP )
  } // for(i=0;i<N;i++)
 }
 fclose( f );
 if ( 0 != found_end_marker ) {
  fprintf( stderr, "#END# marker found - VizieR output is complete!\n" );
 } else {
  if ( 0 == found_vizier_error_marker ) {
   fprintf( stderr, "#END# marker NOT found - VizieR output is truncated by network timeout!\n" );
  }
 }
 fprintf( stderr, "Matched %d stars with Pan-STARRS1.\n", N_stars_matched_with_photometric_catalog );
 if ( N_stars_matched_with_photometric_catalog < 5 ) {
  // remove matched with photometric catalog marker from all stars
  for ( i= 0; i < N; i++ ) {
   stars[i].matched_with_photometric_catalog= 0;
  }
  if ( 0 != found_vizier_error_marker ) {
   fprintf( stderr, "ERROR: VizieR internal error marker found!\n" );
   return 1; // return code 1 means 'may retry' - VizieR errors are often transient
  }
  if ( 0 != found_end_marker ) {
   fprintf( stderr, "ERROR: Too few stars matched and #END# marker found!\n" );
   return 2; // return code 2 means 'do not retry'
  } else {
   fprintf( stderr, "ERROR: too few stars matched (%d, need at least 5) with the PanSTARRS1 photometric catalog via VizieR - the query may be retried!\n", N_stars_matched_with_photometric_catalog );
   return 1; // return code 1 means 'may retry'
  }
 }
 return 0;
}

struct apass_photometry {
 double B, B_err;
 double V, V_err;
 double r, r_err;
 double i, i_err;
 double g, g_err;
};

static void set_apass_photometry( struct detected_star *star, struct apass_photometry photometry ) {
 if ( photometry.B == 0.0 || photometry.V == 0.0 || photometry.r == 0.0 || photometry.i == 0.0 ) {
  memset( &photometry, 0, sizeof( photometry ) );
  star->Rc_computed_from_APASS_ri= 0.0;
  star->Rc_computed_from_APASS_ri_err= 0.0;
  star->Ic_computed_from_APASS_ri= 0.0;
  star->Ic_computed_from_APASS_ri_err= 0.0;
 } else {
  // Use the same missing-error default for both APASS providers.
  if ( photometry.B_err == 0.0 )
   photometry.B_err= 0.02;
  if ( photometry.V_err == 0.0 )
   photometry.V_err= 0.02;
  if ( photometry.r_err == 0.0 )
   photometry.r_err= 0.02;
  if ( photometry.i_err == 0.0 )
   photometry.i_err= 0.02;
  if ( photometry.g_err == 0.0 )
   photometry.g_err= 0.02;

  // Jester et al. (2005), for stars with Rc-Ic < 1.15:
  // V-R = 1.09*(r-i) + 0.22 and R-I = 1.00*(r-i) + 0.21.
  star->Rc_computed_from_APASS_ri= photometry.V - 1.09 * ( photometry.r - photometry.i ) - 0.22;
  star->Rc_computed_from_APASS_ri_err= sqrt( 1.09 * 1.09 * ( photometry.r_err * photometry.r_err + photometry.i_err * photometry.i_err ) + 0.03 * 0.03 );
  star->Rc_computed_from_APASS_ri_err= sqrt( star->Rc_computed_from_APASS_ri_err * star->Rc_computed_from_APASS_ri_err + photometry.V_err * photometry.V_err );
  // Ic = Rc - (R-I); until 2026-11-23 the 0.21 was added instead of subtracted,
  // which made every Ic 0.42 mag too faint (APASS-derived Ic minus Gaia synthetic
  // Ic was +0.37 mag for 26,420 stars, and -0.05 mag with the correct sign).
  star->Ic_computed_from_APASS_ri= star->Rc_computed_from_APASS_ri - 1.00 * ( photometry.r - photometry.i ) - 0.21;
  star->Ic_computed_from_APASS_ri_err= star->Rc_computed_from_APASS_ri_err;
 }
 star->APASS_B= photometry.B;
 star->APASS_B_err= photometry.B_err;
 star->APASS_V= photometry.V;
 star->APASS_V_err= photometry.V_err;
 star->APASS_r= photometry.r;
 star->APASS_r_err= photometry.r_err;
 star->APASS_i= photometry.i;
 star->APASS_i_err= photometry.i_err;
 star->APASS_g= photometry.g;
 star->APASS_g_err= photometry.g_err;
}

// Forget the photometric catalog match of a star together with its photometry, so that
// no photometry from a source that failed is left in the output of the next source
static void clear_photometric_catalog_match( struct detected_star *star ) {
 star->matched_with_photometric_catalog= 0;
 star->has_photometric_catalog_position= 0;
 star->photometric_catalog_ra= star->photometric_catalog_dec= 0.0;
 star->APASS_B= star->APASS_B_err= star->APASS_V= star->APASS_V_err= 0.0;
 star->APASS_r= star->APASS_r_err= star->APASS_i= star->APASS_i_err= 0.0;
 star->APASS_g= star->APASS_g_err= 0.0;
 star->Rc_computed_from_APASS_ri= star->Rc_computed_from_APASS_ri_err= 0.0;
 star->Ic_computed_from_APASS_ri= star->Ic_computed_from_APASS_ri_err= 0.0;
}

static void reset_photometric_catalog_matches( struct detected_star *stars, int N ) {
 int i;
 for ( i= 0; i < N; i++ ) {
  clear_photometric_catalog_match( &stars[i] );
 }
}

static int star_has_photometry( const struct detected_star *star ) {
 if ( star->APASS_B != 0.0 || star->APASS_V != 0.0 || star->APASS_r != 0.0 || star->APASS_i != 0.0 ) {
  return 1;
 }
 if ( star->Rc_computed_from_APASS_ri != 0.0 || star->Ic_computed_from_APASS_ri != 0.0 || star->APASS_g != 0.0 ) {
  return 1;
 }
 return 0;
}

static int photometric_catalog_match_has_position_and_photometry( const struct detected_star *star ) {
 if ( star->matched_with_photometric_catalog != 1 || star->has_photometric_catalog_position != 1 ) {
  return 0;
 }
 return star_has_photometry( star );
}

// Reject the photometric catalog matches whose catalog position disagrees with the
// measured position of the image star (the final corrected position, as written to the
// output catalog): a blend, or another catalog star picked as the brightest one within
// the search radius. The offsets are compared with their median in units of the robust
// sigma of each coordinate (see PHOTOMETRIC_CATALOG_POSITION_CUT_SIGMA).
// Returns the number of matches with photometry that are left.
static int reject_photometric_catalog_position_outliers( struct detected_star *stars, int N, const char *catalog_name ) {
 double *offset_ra= NULL;
 double *offset_dec= NULL;
 double *work= NULL;
 double median_offset_ra, median_offset_dec, sigma_ra, sigma_dec;
 double normalized_ra, normalized_dec;
 int i, k, n, n_rejected;

 n= 0;
 for ( i= 0; i < N; i++ ) {
  if ( 1 == photometric_catalog_match_has_position_and_photometry( &stars[i] ) ) {
   n++;
  }
 }
 if ( n < PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_MATCHES ) {
  fprintf( stderr, "Positional cut of the %s matches not applied: %d matches, it needs at least %d\n", catalog_name, n, PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_MATCHES );
  return n;
 }
 offset_ra= (double *)malloc( n * sizeof( double ) );
 offset_dec= (double *)malloc( n * sizeof( double ) );
 work= (double *)malloc( n * sizeof( double ) );
 if ( NULL == offset_ra || NULL == offset_dec || NULL == work ) {
  fprintf( stderr, "ERROR allocating memory for the positional cut of the %s matches - the cut is not applied\n", catalog_name );
  free( offset_ra );
  free( offset_dec );
  free( work );
  return n;
 }
 k= 0;
 for ( i= 0; i < N; i++ ) {
  if ( 1 != photometric_catalog_match_has_position_and_photometry( &stars[i] ) ) {
   continue;
  }
  offset_ra[k]= ra_diff_normalized_for_wraparound( stars[i].photometric_catalog_ra, stars[i].corrected_ra_local ) * cos( stars[i].corrected_dec_local * M_PI / 180.0 ) * 3600.0;
  offset_dec[k]= ( stars[i].photometric_catalog_dec - stars[i].corrected_dec_local ) * 3600.0;
  k++;
 }
 // quickselect_median_double() reorders its input, so it gets a copy
 for ( k= 0; k < n; k++ ) {
  work[k]= offset_ra[k];
 }
 median_offset_ra= quickselect_median_double( work, n );
 for ( k= 0; k < n; k++ ) {
  work[k]= fabs( offset_ra[k] - median_offset_ra );
 }
 sigma_ra= MAX( 1.4826 * quickselect_median_double( work, n ), PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_SIGMA_ARCSEC );
 for ( k= 0; k < n; k++ ) {
  work[k]= offset_dec[k];
 }
 median_offset_dec= quickselect_median_double( work, n );
 for ( k= 0; k < n; k++ ) {
  work[k]= fabs( offset_dec[k] - median_offset_dec );
 }
 sigma_dec= MAX( 1.4826 * quickselect_median_double( work, n ), PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_SIGMA_ARCSEC );
 // The stars are visited in the same order as above, so star i has the offsets number k
 n_rejected= 0;
 k= 0;
 for ( i= 0; i < N; i++ ) {
  if ( 1 != photometric_catalog_match_has_position_and_photometry( &stars[i] ) ) {
   continue;
  }
  normalized_ra= ( offset_ra[k] - median_offset_ra ) / sigma_ra;
  normalized_dec= ( offset_dec[k] - median_offset_dec ) / sigma_dec;
  k++;
  if ( normalized_ra * normalized_ra + normalized_dec * normalized_dec > PHOTOMETRIC_CATALOG_POSITION_CUT_SIGMA * PHOTOMETRIC_CATALOG_POSITION_CUT_SIGMA ) {
   clear_photometric_catalog_match( &stars[i] );
   n_rejected++;
  }
 }
 fprintf( stderr, "Positional cut of the %s matches: %d matches, median offset of the catalog position from the measured one %+.2lf arcsec in RA*cos(Dec) and %+.2lf arcsec in Dec, robust sigma %.2lf and %.2lf arcsec (1.4826*MAD, at least %.1lf arcsec), %d rejected beyond %.1lf sigma\n",
          catalog_name, n, median_offset_ra, median_offset_dec, sigma_ra, sigma_dec, PHOTOMETRIC_CATALOG_POSITION_CUT_MIN_SIGMA_ARCSEC, n_rejected, PHOTOMETRIC_CATALOG_POSITION_CUT_SIGMA );
 free( offset_ra );
 free( offset_dec );
 free( work );
 return n - n_rejected;
}

int read_APASS_from_vizquery( struct detected_star *stars, int N, char *vizquery_output_filename, struct str_catalog_search_parameters *catalog_search_parameters ) {
 FILE *f;
 char string[1024];
 int i;
 double measured_ra, measured_dec, distance, catalog_ra, catalog_dec;
 double cos_delta;
 int N_stars_matched_with_photometric_catalog= 0;

 int N_catalog_lines_parsed= 0;
 int N_rejected_on_distance= 0;

 struct apass_photometry photometry;

 int found_end_marker= 0; // Variable to track if "#END#   " is present
                          // The presence of this marker will signify the VizieR output was not cut-off by a network error

 int found_vizier_error_marker= 0; // Set to 1 if VizieR internal error is found

 f= fopen( vizquery_output_filename, "r" );
 if ( NULL == f ) {
  return 1;
 }
 while ( NULL != fgets( string, 1024, f ) ) {

  // quickly check the first character of the input string
  if ( string[0] == '\n' )
   continue;
  if ( string[0] == '-' )
   continue;
  if ( string[0] == '_' )
   continue;
  if ( string[0] == ' ' )
   continue;

  // Check for "#END#   " at the start of the line
  if ( strncmp( string, "#END#   ", 8 ) == 0 ) {
   found_end_marker= 1;
   break; // we are already at the end of input
  }

  // Check for "#INFO QUERY_STATUS=ERROR" - a sign of VizieR internal error
  if ( strncmp( string, "#INFO QUERY_STATUS=ERROR", 24 ) == 0 ) {
   found_vizier_error_marker= 1;
   fprintf( stderr, "WARNING: found an error message in VizieR response!\n" );
   break; // VizieR problem
  }

  // sadly, the following can only be checked after searching for "#END#   "
  if ( string[0] == '#' )
   continue;
  if ( string[0] != ' ' && string[0] != '0' && string[0] != '1' && string[0] != '2' && string[0] != '3' && string[0] != '4' && string[0] != '5' && string[0] != '6' && string[0] != '7' && string[0] != '8' && string[0] != '9' )
   continue;

  // check if the string looks sufficiently long to contain useful data
  string[1024 - 1]= '\0'; // just in case
  if ( strlen( string ) < 123 ) {
   continue;
  }

  //                                            B  eB   V  eV   r  er   i  ei   g  eg
  if ( 15 > sscanf( string, "%lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &photometry.B, &photometry.B_err, &photometry.V, &photometry.V_err, &photometry.r, &photometry.r_err, &photometry.i, &photometry.i_err, &photometry.g, &photometry.g_err ) ) {
   continue;
  }
  N_catalog_lines_parsed++;

  cos_delta= cos( measured_dec * M_PI / 180.0 );
  for ( i= 0; i < N; i++ ) {
   // Consider only stars matched earlier with the astrometric catalog
   if ( stars[i].matched_with_astrometric_catalog != 1 )
    continue;
   // Don not consider stars that were matched earlier
   if ( stars[i].matched_with_photometric_catalog == 1 )
    continue;
   if ( fabs( stars[i].dec_deg_measured - measured_dec ) < catalog_search_parameters->search_radius_deg )
    if ( fabs( stars[i].ra_deg_measured - measured_ra ) * cos_delta < catalog_search_parameters->search_radius_deg ) {
     if ( distance > catalog_search_parameters->search_radius_deg * 3600 ) {
      N_rejected_on_distance++;
      continue;
     }
     stars[i].matched_with_photometric_catalog= 1;
     stars[i].has_photometric_catalog_position= 1;
     stars[i].photometric_catalog_ra= catalog_ra;
     stars[i].photometric_catalog_dec= catalog_dec;

     set_apass_photometry( &stars[i], photometry );

     N_stars_matched_with_photometric_catalog++;
     // fprintf(stderr,"DEBUG MATCHED: stars[i].x_pix= %8.3lf\n",stars[i].x_pix);
    }
   // if( fabs(stars[i].dec_deg_measured-measured_dec)<MAX_DEVIATION_AT_FIRST_STEP )
  } // for(i=0;i<N;i++)
 }
 fclose( f );
 if ( 0 != found_end_marker ) {
  fprintf( stderr, "#END# marker found - VizieR output is complete!\n" );
 } else {
  // We do not wait for the #END# marker if there was a VizieR error
  // If there is a VizieR error, do not confuse user with the 'no END maker' message
  if ( 0 == found_vizier_error_marker ) {
   fprintf( stderr, "#END# marker NOT found - VizieR output is truncated by network timeout!\n" );
  }
 }
 fprintf( stderr, "Parsed %d APASS catalog lines.\n", N_catalog_lines_parsed );
 fprintf( stderr, "%d stars rejected on distance.\n", N_rejected_on_distance );
 fprintf( stderr, "Matched %d stars with APASS.\n", N_stars_matched_with_photometric_catalog );
 if ( N_stars_matched_with_photometric_catalog < MIN_APASS_MATCHES ) {
  // remove matched with photometric catalog marker from all stars
  for ( i= 0; i < N; i++ ) {
   stars[i].matched_with_photometric_catalog= 0;
  }
  // this way after APASS search failure and success of another phtoometric catalog search we hopefully wouldn't end up with a mixture of two photometric catalogs in the output
  //
  // Check for an internal VizieR error that will be maked by non-zero value of found_vizier_error_marker
  if ( 0 != found_vizier_error_marker ) {
   fprintf( stderr, "ERROR: VizieR internal error marker found!\n" );
   return 1; // return code 1 means 'may retry' - VizieR errors are often transient
  }
  // Check if VizieR interaction was a success or was there a network error (if we didn't get the #END# marker)
  if ( 0 != found_end_marker ) {
   fprintf( stderr, "ERROR: Too few stars matched and #END# marker found!\n" );
   return 2; // return code 2 means 'do not retry'
  } else {
   fprintf( stderr, "ERROR: Too few stars matched!\n" );
   return 1; // return code 1 means 'may retry'
  }
 }
 return 0; // return code 0 means everything is fine - match success
}

int search_UCAC5_localcopy( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {

 double faintest_mag, brightest_mag;
 int local_cat_query_limit;
 char *env_local_query_limit_string;
 double faintest_mag_extension_mag;
 struct detected_star_spatial_grid *spatial_grid;
 long n_spatial_grid_candidates;
 long candidate_counter;

 double observing_epoch_jy, dt;

 double measured_ra, measured_dec, catalog_ra, catalog_dec, catalog_mag;
 double distance;
 double delta_ra_rough;
 double catalog_ra_original, catalog_dec_original;
 double cos_delta;
 int N_stars_matched_with_astrometric_catalog= 0;

 int search_stars_counter;

 double epoch, pmRA, pmDE;
 // double e_pmRA, e_pmDE;

 double search_ra_min_deg, search_ra_max_deg; //, search_ra_maxmin_deg, search_ra_mean_deg;
 double search_dec_min_deg, search_dec_max_deg, search_dec_maxmin_deg, search_dec_mean_deg;
 int ra_wraps; // 1 if the field straddles RA=0/360 boundary
 double ra_gap_start, ra_gap_end; // boundaries of the gap region when RA wraps
 int detected_star_counter;
 unsigned int zone_start, zone_end;

 // based on https://stackoverflow.com/questions/17598572/read-and-write-to-binary-files-in-c
 // and http://cdsarc.u-strasbg.fr/ftp/I/340/readmeU5.txt
 unsigned int zone_counter;
 char zonefilename[24]; // should match the length of sprintf string below
 int n_zone_files_with_read_errors= 0;

 // double gaia_ra_deg, garia_dec_deg;
 double ucac_ra_deg, ucac_dec_deg;
 double ucac_mag;
 double ucac_epoch;

 double ucac_pm_ra_masy;  //, ucac_pm_ra_err_masy;
 double ucac_pm_dec_masy; //, ucac_pm_dec_err_masy;

 int64_t srcid;                                                                    // long
 int32_t ira, idc, rag, dcg;                                                       // int
 int16_t epi, pmir, pmid, pmer, pmed, phgm, im1, rmag, jmag, hmag, kmag, erg, edg; // short
 int8_t flg, nu1;                                                                  // char

 // unsigned char buffer[52];
 FILE *ptr;

 if ( NULL != getenv( "VAST_UCAC5_MATCH_BRUTEFORCE" ) ) {
  return search_UCAC5_localcopy_bruteforce( stars, N, catalog_search_parameters );
 }

 // Check if a local copy of UCAC5 is found
 sprintf( zonefilename, "lib/catalogs/ucac5/z%03d", 1 );
 ptr= fopen( zonefilename, "rb" ); // r for read, b for binary
 if ( NULL == ptr ) {
  fprintf( stderr, "No local copy of UCAC5 is found\n" );
  return 1;
 } else {
  fprintf( stderr, "Found a local copy of UCAC5\n" );
 }
 fclose( ptr );

 // set zone search parameters
 search_ra_min_deg= 360.0;
 search_ra_max_deg= 0.0;
 search_dec_min_deg= 90.0;
 search_dec_max_deg= -90.0;
 for ( detected_star_counter= 0; detected_star_counter < N; detected_star_counter++ ) {
  if ( stars[detected_star_counter].ra_deg_measured < search_ra_min_deg )
   search_ra_min_deg= stars[detected_star_counter].ra_deg_measured;
  if ( stars[detected_star_counter].ra_deg_measured > search_ra_max_deg )
   search_ra_max_deg= stars[detected_star_counter].ra_deg_measured;
  if ( stars[detected_star_counter].dec_deg_measured < search_dec_min_deg )
   search_dec_min_deg= stars[detected_star_counter].dec_deg_measured;
  if ( stars[detected_star_counter].dec_deg_measured > search_dec_max_deg )
   search_dec_max_deg= stars[detected_star_counter].dec_deg_measured;
 }
 // search_ra_maxmin_deg=search_ra_max_deg-search_ra_min_deg;
 // search_ra_mean_deg=(search_ra_max_deg+search_ra_min_deg)/2.0;
 search_dec_maxmin_deg= search_dec_max_deg - search_dec_min_deg;
 search_dec_mean_deg= ( search_dec_max_deg + search_dec_min_deg ) / 2.0;
 // Detect RA wrapping: if the RA range is > 180 degrees, the field straddles the RA=0/360 boundary
 ra_wraps= 0;
 ra_gap_start= 0.0;
 ra_gap_end= 0.0;
 if ( search_ra_max_deg - search_ra_min_deg > 180.0 ) {
  ra_wraps= 1;
  // Compute the gap boundaries: the gap is the RA range NOT covered by the field
  // ra_gap_start = max RA among stars with RA < 180 (upper edge of the low-RA group)
  // ra_gap_end = min RA among stars with RA >= 180 (lower edge of the high-RA group)
  ra_gap_start= 0.0;
  ra_gap_end= 360.0;
  for ( detected_star_counter= 0; detected_star_counter < N; detected_star_counter++ ) {
   if ( stars[detected_star_counter].ra_deg_measured < 180.0 ) {
    if ( stars[detected_star_counter].ra_deg_measured > ra_gap_start ) {
     ra_gap_start= stars[detected_star_counter].ra_deg_measured;
    }
   } else {
    if ( stars[detected_star_counter].ra_deg_measured < ra_gap_end ) {
     ra_gap_end= stars[detected_star_counter].ra_deg_measured;
    }
   }
  }
  fprintf( stderr, "RA wraps around 0/360 boundary: field RA %.4f through 0 to %.4f, gap %.4f to %.4f\n", ra_gap_end, ra_gap_start, ra_gap_start, ra_gap_end );
 }
 //
 faintest_mag= catalog_search_parameters->faintest_mag;
 brightest_mag= catalog_search_parameters->brightest_mag;

 // Star limit for this local-catalog match: default
 // DEFAULT_UCAC5_LOCAL_QUERY_LIMIT (see the comment at its definition),
 // tunable via VAST_UCAC5_LOCAL_QUERY_LIMIT (set 1000 to get the old
 // 1000-brightest-stars behavior). Affects ONLY this local search: the
 // remote UCAC5/vizquery paths keep the 1000-star cap. Since the 1000
 // brightest detected stars already reach the default faintest_mag, the
 // UCAC5 magnitude window is deepened to keep pace with the fainter
 // detected stars a larger limit admits: cumulative star counts grow
 // roughly as 10^(0.35 m), so dm = log10(limit/1000)/0.35 (capped at
 // +3 mag; UCAC5 itself is complete to about R=16).
 local_cat_query_limit= DEFAULT_UCAC5_LOCAL_QUERY_LIMIT;
 env_local_query_limit_string= getenv( "VAST_UCAC5_LOCAL_QUERY_LIMIT" );
 if ( env_local_query_limit_string != NULL ) {
  local_cat_query_limit= atoi( env_local_query_limit_string );
  if ( local_cat_query_limit < 100 || local_cat_query_limit > 50000 ) {
   fprintf( stderr, "WARNING: ignoring out-of-range VAST_UCAC5_LOCAL_QUERY_LIMIT=%s (allowed 100..50000)\n", env_local_query_limit_string );
   local_cat_query_limit= DEFAULT_UCAC5_LOCAL_QUERY_LIMIT;
  }
 }
 if ( local_cat_query_limit > MAX_STARS_IN_LOCAL_CAT_QUERY ) {
  faintest_mag_extension_mag= log10( (double)local_cat_query_limit / (double)MAX_STARS_IN_LOCAL_CAT_QUERY ) / 0.35;
  if ( faintest_mag_extension_mag > 3.0 ) {
   faintest_mag_extension_mag= 3.0;
  }
  faintest_mag= faintest_mag + faintest_mag_extension_mag;
  fprintf( stderr, "UCAC5 local query limit %d: matching up to %d detected stars, deepening the UCAC5 window to mag %.2lf\n", local_cat_query_limit, local_cat_query_limit, faintest_mag );
 }

 fprintf( stderr, "Reading UCAC5 zone files...\n" );

 // Select only the relevant zone files based on declination
 // Each zone covers 0.2 degrees: zone 1 = Dec -90.0 to -89.8, zone 900 = Dec +89.8 to +90.0
 zone_start= (unsigned int)( ( search_dec_min_deg + 90.0 ) / 0.2 ) + 1;
 zone_end= (unsigned int)( ( search_dec_max_deg + 90.0 ) / 0.2 ) + 1;
 // Add padding for safety
 if ( zone_start > 1 ) {
  zone_start--;
 }
 zone_end++;
 if ( zone_start < 1 ) {
  zone_start= 1;
 }
 if ( zone_end > 900 ) {
  zone_end= 900;
 }
 fprintf( stderr, "Searching UCAC5 zones %u to %u (Dec %.1f to %.1f)\n", zone_start, zone_end, search_dec_min_deg, search_dec_max_deg );

 // Read each zone file
 // Build the spatial index over the eligible detected stars - the same
 // first-local_cat_query_limit good-star set the brute-force scan honors
 spatial_grid= build_detected_star_spatial_grid( stars, N, 1, local_cat_query_limit, catalog_search_parameters->search_radius_deg );
 if ( spatial_grid == NULL ) {
  fprintf( stderr, "WARNING: cannot build the spatial index - falling back to the brute-force UCAC5 match\n" );
  return search_UCAC5_localcopy_bruteforce( stars, N, catalog_search_parameters );
 }

 for ( zone_counter= zone_start; zone_counter <= zone_end; zone_counter++ ) {

  sprintf( zonefilename, "lib/catalogs/ucac5/z%03d", zone_counter );

  // fprintf(stderr,"%s\n",zonefilename);

  ptr= fopen( zonefilename, "rb" ); // r for read, b for binary
  if ( NULL == ptr ) {
   fprintf( stderr, "ERROR opening zone file %s\n", zonefilename );
   // assume this is just one missing file, but do we want crash on it?
   continue;
  }

  // fprintf(stderr,"DEBUG: reading %s\n",zonefilename);

  // Read all stars in the zone file
  while ( 1 == 1 ) {
   if ( 0 == fread( &srcid, sizeof( srcid ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &rag, sizeof( rag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &dcg, sizeof( dcg ), 1, ptr ) ) {
    break;
   }
   //
   // gaia_ra_deg=(double)rag/3600000.0;
   // garia_dec_deg=(double)dcg/3600000.0;
   //
   if ( 0 == fread( &erg, sizeof( erg ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &edg, sizeof( edg ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &flg, sizeof( flg ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &nu1, sizeof( nu1 ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &epi, sizeof( epi ), 1, ptr ) ) {
    break;
   }
   //
   ucac_epoch= (double)epi / 1000.0 + 1997.0;
   epoch= ucac_epoch;
   //
   if ( 0 == fread( &ira, sizeof( ira ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &idc, sizeof( idc ), 1, ptr ) ) {
    break;
   }
   //
   ucac_ra_deg= (double)ira / 3600000.0;
   ucac_dec_deg= (double)idc / 3600000.0;
   //
   if ( fabs( search_dec_mean_deg - ucac_dec_deg ) > search_dec_maxmin_deg / 2.0 + 0.2 ) {
    break;
   }
   //
   if ( 0 == fread( &pmir, sizeof( pmir ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &pmid, sizeof( pmid ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &pmer, sizeof( pmer ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &pmed, sizeof( pmed ), 1, ptr ) ) {
    break;
   }
   //
   ucac_pm_ra_masy= 0.1 * (double)pmir;
   // ucac_pm_ra_err_masy=0.1*(double)pmer;
   ucac_pm_dec_masy= 0.1 * (double)pmid;
   // ucac_pm_dec_err_masy=0.1*(double)pmed;

   //
   if ( 0 == fread( &phgm, sizeof( phgm ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &im1, sizeof( im1 ), 1, ptr ) ) {
    break;
   }
   //
   ucac_mag= (double)im1 / 1000.0;
   //
   if ( 0 == fread( &rmag, sizeof( rmag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &jmag, sizeof( jmag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &hmag, sizeof( hmag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &kmag, sizeof( kmag ), 1, ptr ) ) {
    break;
   }

   // Check the search parameters
   if ( ucac_mag > faintest_mag ) {
    continue;
   } // continue to the next star
   if ( ucac_mag < brightest_mag ) {
    continue;
   } // continue to the next star
   //
   if ( ra_wraps ) {
    // Field straddles RA=0/360: reject stars in the gap (between ra_gap_start and ra_gap_end)
    if ( ucac_ra_deg > ra_gap_start && ucac_ra_deg < ra_gap_end ) {
     continue;
    }
   } else {
    if ( ucac_ra_deg < search_ra_min_deg ) {
     continue;
    }
    if ( ucac_ra_deg > search_ra_max_deg ) {
     continue;
    }
   }
   if ( ucac_dec_deg < search_dec_min_deg ) {
    continue;
   }
   if ( ucac_dec_deg > search_dec_max_deg ) {
    continue;
   }
   //
   // Query the spatial index instead of scanning all detected stars: the
   // candidate list contains only the eligible stars, in ascending index
   // order - the order the brute-force scan would have visited them in
   n_spatial_grid_candidates= spatial_grid_collect_candidates( spatial_grid, ucac_ra_deg, ucac_dec_deg );
   for ( candidate_counter= 0; candidate_counter < n_spatial_grid_candidates; candidate_counter++ ) {
    detected_star_counter= spatial_grid->scratch[candidate_counter];
    //
    measured_ra= stars[detected_star_counter].ra_deg_measured;
    measured_dec= stars[detected_star_counter].dec_deg_measured;
    // Cheap prechecks before the expensive spherical-trigonometry distance:
    // |delta_Dec| is an exact lower bound on the great-circle distance, so
    // stars rejected on it are provably outside the search radius. The RA
    // arc precheck uses the small-angle approximation, hence the 1.2
    // safety factor. With a ~50 arcsec radius on a degrees-wide field
    // these two lines skip the trig for >99.9% of the pairs, which is
    // what makes the 5000-star default query limit affordable.
    if ( fabs( ucac_dec_deg - measured_dec ) > catalog_search_parameters->search_radius_deg ) {
     continue;
    }
    delta_ra_rough= fabs( ucac_ra_deg - measured_ra );
    if ( delta_ra_rough > 180.0 ) {
     delta_ra_rough= 360.0 - delta_ra_rough;
    }
    if ( delta_ra_rough * stars[detected_star_counter].cos_dec_measured > 1.2 * catalog_search_parameters->search_radius_deg ) {
     continue;
    }
    distance= compute_distance_on_sphere( ucac_ra_deg, ucac_dec_deg, measured_ra, measured_dec );
    if ( distance < catalog_search_parameters->search_radius_deg ) {
     if ( ( ucac_mag < stars[detected_star_counter].catalog_mag && stars[detected_star_counter].matched_with_astrometric_catalog == 1 ) || stars[detected_star_counter].matched_with_astrometric_catalog == 0 ) {
      //
      // fprintf(stderr,"DEBUG: we've got a match!\n");
      //
      if ( stars[detected_star_counter].matched_with_astrometric_catalog == 0 ) {
       N_stars_matched_with_astrometric_catalog++;
      }
      //
      catalog_ra= ucac_ra_deg;
      catalog_dec= ucac_dec_deg;
      pmRA= ucac_pm_ra_masy;
      pmDE= ucac_pm_dec_masy;
      catalog_mag= ucac_mag;
      ///////////////// Account for proper motion /////////////////
      cos_delta= cos( catalog_dec * M_PI / 180.0 );
      catalog_ra_original= catalog_ra;
      catalog_dec_original= catalog_dec;
      observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
      dt= observing_epoch_jy - epoch;
      if ( fabs( cos_delta ) > 1e-6 ) {
       catalog_ra= catalog_ra + pmRA / ( 3600000 * cos_delta ) * dt;
      }
      // catalog_ra= catalog_ra + pmRA / 3600000 * cos_delta * dt;
      catalog_dec= catalog_dec + pmDE / 3600000 * dt;
      //
      stars[detected_star_counter].matched_with_astrometric_catalog= 1;
      stars[detected_star_counter].d_ra= ra_diff_normalized_for_wraparound( catalog_ra, measured_ra );
      stars[detected_star_counter].d_dec= catalog_dec - measured_dec;
      stars[detected_star_counter].catalog_ra= catalog_ra;
      stars[detected_star_counter].catalog_dec= catalog_dec;
      stars[detected_star_counter].catalog_mag= catalog_mag;
      stars[detected_star_counter].catalog_mag_err= 0.0;
      stars[detected_star_counter].catalog_ra_original= catalog_ra_original;
      stars[detected_star_counter].catalog_dec_original= catalog_dec_original;
      //
      stars[detected_star_counter].match_distance_astrometric_catalog_arcsec= distance;
      // reset photometric info
      stars[detected_star_counter].APASS_B= 0.0;
      stars[detected_star_counter].APASS_B_err= 0.0;
      stars[detected_star_counter].APASS_V= 0.0;
      stars[detected_star_counter].APASS_V_err= 0.0;
      stars[detected_star_counter].APASS_r= 0.0;
      stars[detected_star_counter].APASS_r_err= 0.0;
      stars[detected_star_counter].APASS_i= 0.0;
      stars[detected_star_counter].APASS_i_err= 0.0;
      stars[detected_star_counter].Rc_computed_from_APASS_ri= 0.0;
      stars[detected_star_counter].Rc_computed_from_APASS_ri_err= 0.0;
      stars[detected_star_counter].Rc_computed_from_APASS_ri_err= 0.0;
      stars[detected_star_counter].Ic_computed_from_APASS_ri= 0.0;
      stars[detected_star_counter].Ic_computed_from_APASS_ri_err= 0.0;
      //
      break; // assume we have only one match
      //
     }
    }
   }
   //

   // fprintf(stderr, "%li  %.7lf %.7lf  %.3lf %.3lf  %.1lf %.1lf %.1lf %.1lf\n", srcid, ucac_ra_deg, ucac_dec_deg, ucac_epoch, ucac_mag,  ucac_pm_ra_masy, ucac_pm_ra_err_masy, ucac_pm_dec_masy, ucac_pm_dec_err_masy );
  } // while( 1 == 1 ) { // Read all stars in the zone file

  // A failing storage device makes fread() return 0 (looking like a normal
  // end-of-file to the reading loop above) while fopen() still succeeds, so
  // a zone silently reads as empty. Report it: this is how an unreadable
  // local UCAC5 copy manifests as the mysterious 'Matched 0 stars'.
  if ( 0 != ferror( ptr ) ) {
   n_zone_files_with_read_errors++;
  }

  fclose( ptr );
 } // for( zone_counter==0; zone_counter<900; zone_counter++ ) { // Read each zone file

 fprintf( stderr, "Done reading UCAC5 zone files...\n" );
 if ( n_zone_files_with_read_errors > 0 ) {
  fprintf( stderr, "ERROR: input/output errors while reading %d of %u UCAC5 zone files - the storage device hosting lib/catalogs/ucac5 may be failing or disconnected!\n", n_zone_files_with_read_errors, zone_end - zone_start + 1 );
 }

 free_detected_star_spatial_grid( spatial_grid );
 fprintf( stderr, "Matched %d stars with the local copy of UCAC5.\n", N_stars_matched_with_astrometric_catalog );
 if ( N_stars_matched_with_astrometric_catalog < 5 ) {
  fprintf( stderr, "ERROR: too few stars matched (%d, need at least 5) with the local copy of UCAC5 - will fall back to the remote UCAC5 servers!\n", N_stars_matched_with_astrometric_catalog );
  return 1;
 }

 return 0;
}

// Pre-spatial-index implementation of search_UCAC5_localcopy(), kept compiled as a
// runtime-selectable backup: set VAST_UCAC5_MATCH_BRUTEFORCE=1 to use it.
int search_UCAC5_localcopy_bruteforce( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {

 double faintest_mag, brightest_mag;
 int local_cat_query_limit;
 char *env_local_query_limit_string;
 double faintest_mag_extension_mag;

 double observing_epoch_jy, dt;

 double measured_ra, measured_dec, catalog_ra, catalog_dec, catalog_mag;
 double distance;
 double delta_ra_rough;
 double catalog_ra_original, catalog_dec_original;
 double cos_delta;
 int N_stars_matched_with_astrometric_catalog= 0;

 int search_stars_counter;

 double epoch, pmRA, pmDE;
 // double e_pmRA, e_pmDE;

 double search_ra_min_deg, search_ra_max_deg; //, search_ra_maxmin_deg, search_ra_mean_deg;
 double search_dec_min_deg, search_dec_max_deg, search_dec_maxmin_deg, search_dec_mean_deg;
 int ra_wraps; // 1 if the field straddles RA=0/360 boundary
 double ra_gap_start, ra_gap_end; // boundaries of the gap region when RA wraps
 int detected_star_counter;
 unsigned int zone_start, zone_end;

 // based on https://stackoverflow.com/questions/17598572/read-and-write-to-binary-files-in-c
 // and http://cdsarc.u-strasbg.fr/ftp/I/340/readmeU5.txt
 unsigned int zone_counter;
 char zonefilename[24]; // should match the length of sprintf string below
 int n_zone_files_with_read_errors= 0;

 // double gaia_ra_deg, garia_dec_deg;
 double ucac_ra_deg, ucac_dec_deg;
 double ucac_mag;
 double ucac_epoch;

 double ucac_pm_ra_masy;  //, ucac_pm_ra_err_masy;
 double ucac_pm_dec_masy; //, ucac_pm_dec_err_masy;

 int64_t srcid;                                                                    // long
 int32_t ira, idc, rag, dcg;                                                       // int
 int16_t epi, pmir, pmid, pmer, pmed, phgm, im1, rmag, jmag, hmag, kmag, erg, edg; // short
 int8_t flg, nu1;                                                                  // char

 // unsigned char buffer[52];
 FILE *ptr;

 // Check if a local copy of UCAC5 is found
 sprintf( zonefilename, "lib/catalogs/ucac5/z%03d", 1 );
 ptr= fopen( zonefilename, "rb" ); // r for read, b for binary
 if ( NULL == ptr ) {
  fprintf( stderr, "No local copy of UCAC5 is found\n" );
  return 1;
 } else {
  fprintf( stderr, "Found a local copy of UCAC5\n" );
 }
 fclose( ptr );

 // set zone search parameters
 search_ra_min_deg= 360.0;
 search_ra_max_deg= 0.0;
 search_dec_min_deg= 90.0;
 search_dec_max_deg= -90.0;
 for ( detected_star_counter= 0; detected_star_counter < N; detected_star_counter++ ) {
  if ( stars[detected_star_counter].ra_deg_measured < search_ra_min_deg )
   search_ra_min_deg= stars[detected_star_counter].ra_deg_measured;
  if ( stars[detected_star_counter].ra_deg_measured > search_ra_max_deg )
   search_ra_max_deg= stars[detected_star_counter].ra_deg_measured;
  if ( stars[detected_star_counter].dec_deg_measured < search_dec_min_deg )
   search_dec_min_deg= stars[detected_star_counter].dec_deg_measured;
  if ( stars[detected_star_counter].dec_deg_measured > search_dec_max_deg )
   search_dec_max_deg= stars[detected_star_counter].dec_deg_measured;
 }
 // search_ra_maxmin_deg=search_ra_max_deg-search_ra_min_deg;
 // search_ra_mean_deg=(search_ra_max_deg+search_ra_min_deg)/2.0;
 search_dec_maxmin_deg= search_dec_max_deg - search_dec_min_deg;
 search_dec_mean_deg= ( search_dec_max_deg + search_dec_min_deg ) / 2.0;
 // Detect RA wrapping: if the RA range is > 180 degrees, the field straddles the RA=0/360 boundary
 ra_wraps= 0;
 ra_gap_start= 0.0;
 ra_gap_end= 0.0;
 if ( search_ra_max_deg - search_ra_min_deg > 180.0 ) {
  ra_wraps= 1;
  // Compute the gap boundaries: the gap is the RA range NOT covered by the field
  // ra_gap_start = max RA among stars with RA < 180 (upper edge of the low-RA group)
  // ra_gap_end = min RA among stars with RA >= 180 (lower edge of the high-RA group)
  ra_gap_start= 0.0;
  ra_gap_end= 360.0;
  for ( detected_star_counter= 0; detected_star_counter < N; detected_star_counter++ ) {
   if ( stars[detected_star_counter].ra_deg_measured < 180.0 ) {
    if ( stars[detected_star_counter].ra_deg_measured > ra_gap_start ) {
     ra_gap_start= stars[detected_star_counter].ra_deg_measured;
    }
   } else {
    if ( stars[detected_star_counter].ra_deg_measured < ra_gap_end ) {
     ra_gap_end= stars[detected_star_counter].ra_deg_measured;
    }
   }
  }
  fprintf( stderr, "RA wraps around 0/360 boundary: field RA %.4f through 0 to %.4f, gap %.4f to %.4f\n", ra_gap_end, ra_gap_start, ra_gap_start, ra_gap_end );
 }
 //
 faintest_mag= catalog_search_parameters->faintest_mag;
 brightest_mag= catalog_search_parameters->brightest_mag;

 // Star limit for this local-catalog match: default
 // DEFAULT_UCAC5_LOCAL_QUERY_LIMIT (see the comment at its definition),
 // tunable via VAST_UCAC5_LOCAL_QUERY_LIMIT (set 1000 to get the old
 // 1000-brightest-stars behavior). Affects ONLY this local search: the
 // remote UCAC5/vizquery paths keep the 1000-star cap. Since the 1000
 // brightest detected stars already reach the default faintest_mag, the
 // UCAC5 magnitude window is deepened to keep pace with the fainter
 // detected stars a larger limit admits: cumulative star counts grow
 // roughly as 10^(0.35 m), so dm = log10(limit/1000)/0.35 (capped at
 // +3 mag; UCAC5 itself is complete to about R=16).
 local_cat_query_limit= DEFAULT_UCAC5_LOCAL_QUERY_LIMIT;
 env_local_query_limit_string= getenv( "VAST_UCAC5_LOCAL_QUERY_LIMIT" );
 if ( env_local_query_limit_string != NULL ) {
  local_cat_query_limit= atoi( env_local_query_limit_string );
  if ( local_cat_query_limit < 100 || local_cat_query_limit > 50000 ) {
   fprintf( stderr, "WARNING: ignoring out-of-range VAST_UCAC5_LOCAL_QUERY_LIMIT=%s (allowed 100..50000)\n", env_local_query_limit_string );
   local_cat_query_limit= DEFAULT_UCAC5_LOCAL_QUERY_LIMIT;
  }
 }
 if ( local_cat_query_limit > MAX_STARS_IN_LOCAL_CAT_QUERY ) {
  faintest_mag_extension_mag= log10( (double)local_cat_query_limit / (double)MAX_STARS_IN_LOCAL_CAT_QUERY ) / 0.35;
  if ( faintest_mag_extension_mag > 3.0 ) {
   faintest_mag_extension_mag= 3.0;
  }
  faintest_mag= faintest_mag + faintest_mag_extension_mag;
  fprintf( stderr, "UCAC5 local query limit %d: matching up to %d detected stars, deepening the UCAC5 window to mag %.2lf\n", local_cat_query_limit, local_cat_query_limit, faintest_mag );
 }

 fprintf( stderr, "Reading UCAC5 zone files...\n" );

 // Select only the relevant zone files based on declination
 // Each zone covers 0.2 degrees: zone 1 = Dec -90.0 to -89.8, zone 900 = Dec +89.8 to +90.0
 zone_start= (unsigned int)( ( search_dec_min_deg + 90.0 ) / 0.2 ) + 1;
 zone_end= (unsigned int)( ( search_dec_max_deg + 90.0 ) / 0.2 ) + 1;
 // Add padding for safety
 if ( zone_start > 1 ) {
  zone_start--;
 }
 zone_end++;
 if ( zone_start < 1 ) {
  zone_start= 1;
 }
 if ( zone_end > 900 ) {
  zone_end= 900;
 }
 fprintf( stderr, "Searching UCAC5 zones %u to %u (Dec %.1f to %.1f)\n", zone_start, zone_end, search_dec_min_deg, search_dec_max_deg );

 // Read each zone file
 for ( zone_counter= zone_start; zone_counter <= zone_end; zone_counter++ ) {

  sprintf( zonefilename, "lib/catalogs/ucac5/z%03d", zone_counter );

  // fprintf(stderr,"%s\n",zonefilename);

  ptr= fopen( zonefilename, "rb" ); // r for read, b for binary
  if ( NULL == ptr ) {
   fprintf( stderr, "ERROR opening zone file %s\n", zonefilename );
   // assume this is just one missing file, but do we want crash on it?
   continue;
  }

  // fprintf(stderr,"DEBUG: reading %s\n",zonefilename);

  // Read all stars in the zone file
  while ( 1 == 1 ) {
   if ( 0 == fread( &srcid, sizeof( srcid ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &rag, sizeof( rag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &dcg, sizeof( dcg ), 1, ptr ) ) {
    break;
   }
   //
   // gaia_ra_deg=(double)rag/3600000.0;
   // garia_dec_deg=(double)dcg/3600000.0;
   //
   if ( 0 == fread( &erg, sizeof( erg ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &edg, sizeof( edg ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &flg, sizeof( flg ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &nu1, sizeof( nu1 ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &epi, sizeof( epi ), 1, ptr ) ) {
    break;
   }
   //
   ucac_epoch= (double)epi / 1000.0 + 1997.0;
   epoch= ucac_epoch;
   //
   if ( 0 == fread( &ira, sizeof( ira ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &idc, sizeof( idc ), 1, ptr ) ) {
    break;
   }
   //
   ucac_ra_deg= (double)ira / 3600000.0;
   ucac_dec_deg= (double)idc / 3600000.0;
   //
   if ( fabs( search_dec_mean_deg - ucac_dec_deg ) > search_dec_maxmin_deg / 2.0 + 0.2 ) {
    break;
   }
   //
   if ( 0 == fread( &pmir, sizeof( pmir ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &pmid, sizeof( pmid ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &pmer, sizeof( pmer ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &pmed, sizeof( pmed ), 1, ptr ) ) {
    break;
   }
   //
   ucac_pm_ra_masy= 0.1 * (double)pmir;
   // ucac_pm_ra_err_masy=0.1*(double)pmer;
   ucac_pm_dec_masy= 0.1 * (double)pmid;
   // ucac_pm_dec_err_masy=0.1*(double)pmed;

   //
   if ( 0 == fread( &phgm, sizeof( phgm ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &im1, sizeof( im1 ), 1, ptr ) ) {
    break;
   }
   //
   ucac_mag= (double)im1 / 1000.0;
   //
   if ( 0 == fread( &rmag, sizeof( rmag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &jmag, sizeof( jmag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &hmag, sizeof( hmag ), 1, ptr ) ) {
    break;
   }
   if ( 0 == fread( &kmag, sizeof( kmag ), 1, ptr ) ) {
    break;
   }

   // Check the search parameters
   if ( ucac_mag > faintest_mag ) {
    continue;
   } // continue to the next star
   if ( ucac_mag < brightest_mag ) {
    continue;
   } // continue to the next star
   //
   if ( ra_wraps ) {
    // Field straddles RA=0/360: reject stars in the gap (between ra_gap_start and ra_gap_end)
    if ( ucac_ra_deg > ra_gap_start && ucac_ra_deg < ra_gap_end ) {
     continue;
    }
   } else {
    if ( ucac_ra_deg < search_ra_min_deg ) {
     continue;
    }
    if ( ucac_ra_deg > search_ra_max_deg ) {
     continue;
    }
   }
   if ( ucac_dec_deg < search_dec_min_deg ) {
    continue;
   }
   if ( ucac_dec_deg > search_dec_max_deg ) {
    continue;
   }
   //
   // Go through all the detected stars and search for a match
   search_stars_counter= 0;
   for ( detected_star_counter= 0; detected_star_counter < N; detected_star_counter++ ) {
    //
    if ( stars[detected_star_counter].good_star != 1 ) {
     continue;
    }
    if ( search_stars_counter == local_cat_query_limit ) {
     break;
    }
    search_stars_counter++;
    //
    measured_ra= stars[detected_star_counter].ra_deg_measured;
    measured_dec= stars[detected_star_counter].dec_deg_measured;
    // Cheap prechecks before the expensive spherical-trigonometry distance:
    // |delta_Dec| is an exact lower bound on the great-circle distance, so
    // stars rejected on it are provably outside the search radius. The RA
    // arc precheck uses the small-angle approximation, hence the 1.2
    // safety factor. With a ~50 arcsec radius on a degrees-wide field
    // these two lines skip the trig for >99.9% of the pairs, which is
    // what makes the 5000-star default query limit affordable.
    if ( fabs( ucac_dec_deg - measured_dec ) > catalog_search_parameters->search_radius_deg ) {
     continue;
    }
    delta_ra_rough= fabs( ucac_ra_deg - measured_ra );
    if ( delta_ra_rough > 180.0 ) {
     delta_ra_rough= 360.0 - delta_ra_rough;
    }
    if ( delta_ra_rough * stars[detected_star_counter].cos_dec_measured > 1.2 * catalog_search_parameters->search_radius_deg ) {
     continue;
    }
    distance= compute_distance_on_sphere( ucac_ra_deg, ucac_dec_deg, measured_ra, measured_dec );
    if ( distance < catalog_search_parameters->search_radius_deg ) {
     if ( ( ucac_mag < stars[detected_star_counter].catalog_mag && stars[detected_star_counter].matched_with_astrometric_catalog == 1 ) || stars[detected_star_counter].matched_with_astrometric_catalog == 0 ) {
      //
      // fprintf(stderr,"DEBUG: we've got a match!\n");
      //
      if ( stars[detected_star_counter].matched_with_astrometric_catalog == 0 ) {
       N_stars_matched_with_astrometric_catalog++;
      }
      //
      catalog_ra= ucac_ra_deg;
      catalog_dec= ucac_dec_deg;
      pmRA= ucac_pm_ra_masy;
      pmDE= ucac_pm_dec_masy;
      catalog_mag= ucac_mag;
      ///////////////// Account for proper motion /////////////////
      cos_delta= cos( catalog_dec * M_PI / 180.0 );
      catalog_ra_original= catalog_ra;
      catalog_dec_original= catalog_dec;
      observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
      dt= observing_epoch_jy - epoch;
      if ( fabs( cos_delta ) > 1e-6 ) {
       catalog_ra= catalog_ra + pmRA / ( 3600000 * cos_delta ) * dt;
      }
      // catalog_ra= catalog_ra + pmRA / 3600000 * cos_delta * dt;
      catalog_dec= catalog_dec + pmDE / 3600000 * dt;
      //
      stars[detected_star_counter].matched_with_astrometric_catalog= 1;
      stars[detected_star_counter].d_ra= ra_diff_normalized_for_wraparound( catalog_ra, measured_ra );
      stars[detected_star_counter].d_dec= catalog_dec - measured_dec;
      stars[detected_star_counter].catalog_ra= catalog_ra;
      stars[detected_star_counter].catalog_dec= catalog_dec;
      stars[detected_star_counter].catalog_mag= catalog_mag;
      stars[detected_star_counter].catalog_mag_err= 0.0;
      stars[detected_star_counter].catalog_ra_original= catalog_ra_original;
      stars[detected_star_counter].catalog_dec_original= catalog_dec_original;
      //
      stars[detected_star_counter].match_distance_astrometric_catalog_arcsec= distance;
      // reset photometric info
      stars[detected_star_counter].APASS_B= 0.0;
      stars[detected_star_counter].APASS_B_err= 0.0;
      stars[detected_star_counter].APASS_V= 0.0;
      stars[detected_star_counter].APASS_V_err= 0.0;
      stars[detected_star_counter].APASS_r= 0.0;
      stars[detected_star_counter].APASS_r_err= 0.0;
      stars[detected_star_counter].APASS_i= 0.0;
      stars[detected_star_counter].APASS_i_err= 0.0;
      stars[detected_star_counter].Rc_computed_from_APASS_ri= 0.0;
      stars[detected_star_counter].Rc_computed_from_APASS_ri_err= 0.0;
      stars[detected_star_counter].Rc_computed_from_APASS_ri_err= 0.0;
      stars[detected_star_counter].Ic_computed_from_APASS_ri= 0.0;
      stars[detected_star_counter].Ic_computed_from_APASS_ri_err= 0.0;
      //
      break; // assume we have only one match
      //
     }
    }
   }
   //

   // fprintf(stderr, "%li  %.7lf %.7lf  %.3lf %.3lf  %.1lf %.1lf %.1lf %.1lf\n", srcid, ucac_ra_deg, ucac_dec_deg, ucac_epoch, ucac_mag,  ucac_pm_ra_masy, ucac_pm_ra_err_masy, ucac_pm_dec_masy, ucac_pm_dec_err_masy );
  } // while( 1 == 1 ) { // Read all stars in the zone file

  // A failing storage device makes fread() return 0 (looking like a normal
  // end-of-file to the reading loop above) while fopen() still succeeds, so
  // a zone silently reads as empty. Report it: this is how an unreadable
  // local UCAC5 copy manifests as the mysterious 'Matched 0 stars'.
  if ( 0 != ferror( ptr ) ) {
   n_zone_files_with_read_errors++;
  }

  fclose( ptr );
 } // for( zone_counter==0; zone_counter<900; zone_counter++ ) { // Read each zone file

 fprintf( stderr, "Done reading UCAC5 zone files...\n" );
 if ( n_zone_files_with_read_errors > 0 ) {
  fprintf( stderr, "ERROR: input/output errors while reading %d of %u UCAC5 zone files - the storage device hosting lib/catalogs/ucac5 may be failing or disconnected!\n", n_zone_files_with_read_errors, zone_end - zone_start + 1 );
 }

 fprintf( stderr, "Matched %d stars with the local copy of UCAC5.\n", N_stars_matched_with_astrometric_catalog );
 if ( N_stars_matched_with_astrometric_catalog < 5 ) {
  fprintf( stderr, "ERROR: too few stars matched (%d, need at least 5) with the local copy of UCAC5 - will fall back to the remote UCAC5 servers!\n", N_stars_matched_with_astrometric_catalog );
  return 1;
 }

 return 0;
}

/**
 * Checks and sanitizes the VAST_CURL_PROXY environment variable.
 * Returns sanitized proxy string if valid, or NULL if invalid or not set.
 * The caller must free the returned string.
 */
char *get_sanitized_curl_proxy() {
 size_t i;
 const char *proxy_env;
 size_t len;
 char *proxy_str;
 const char *dangerous_chars[]= {
     ";", "&&", "||", "|", ">", "<", "`", "$", "(", ")", "{", "}",
     "\\", "\n", "\r", "\t", "\"", "'", "*", "?", "[", "]", "~", "#" };
 const char *allowed_options[]= {
     "--proxy", "--proxy-user", "--proxy-pass", "--proxy-insecure",
     "--proxy-header", "--proxy-basic", "--proxy-digest", "--proxy-negotiate",
     "--proxy-ntlm", "--proxy-anyauth", "--proxy-cacert", "--proxy-capath",
     "--proxy-cert", "--proxy-cert-type", "--proxy-ciphers", "--proxy-crlfile",
     "--proxy-key", "--proxy-key-type", "--proxy-pinnedpubkey",
     "--proxy-service-name", "--proxy-ssl-allow-beast", "--proxy-tls13-ciphers",
     "--proxy-tlsuser", "--proxy-tlspassword", "--proxy-tlsauthtype",
     "-L", "--location", NULL };
 char *proxy_copy;
 char *token;
 int has_valid_proxy_option;
 int is_allowed;
 char *proxy_option;
 char *url_start;
 char *url_end;
 char url_buf[256];
 size_t url_len;
 char *user_option;
 char *user_start;
 char *user_end;
 char user_buf[256];
 size_t user_len;
 char c;

 proxy_env= getenv( "VAST_CURL_PROXY" );

 // If not set, return NULL
 if ( proxy_env == NULL || strlen( proxy_env ) == 0 ) {
  return NULL;
 }

 // Check for reasonable length (arbitrary limit of 512 chars)
 len= strlen( proxy_env );
 if ( len > 512 ) {
  fprintf( stderr, "WARNING: VAST_CURL_PROXY environment variable is too long (max 512 chars)\n" );
  return NULL;
 }

 // Copy the string so we can safely work with it
 proxy_str= strdup( proxy_env );
 if ( proxy_str == NULL ) {
  fprintf( stderr, "ERROR: Memory allocation failed for proxy string\n" );
  return NULL;
 }

 // STRICT VALIDATION: Check for shell command separators and dangerous characters
 for ( i= 0; i < sizeof( dangerous_chars ) / sizeof( dangerous_chars[0] ); i++ ) {
  if ( strstr( proxy_str, dangerous_chars[i] ) != NULL ) {
   fprintf( stderr, "WARNING: VAST_CURL_PROXY contains forbidden character sequence: %s\n", dangerous_chars[i] );
   free( proxy_str );
   return NULL;
  }
 }

 // Validate that all space-separated tokens are allowed curl proxy options

 // Parse and validate each token
 proxy_copy= strdup( proxy_str );
 if ( proxy_copy == NULL ) {
  fprintf( stderr, "ERROR: Memory allocation failed\n" );
  free( proxy_str );
  return NULL;
 }

 token= strtok( proxy_copy, " " );
 has_valid_proxy_option= 0;

 while ( token != NULL ) {
  // Check if this token is a curl option (starts with -)
  if ( token[0] == '-' ) {
   is_allowed= 0;
   for ( i= 0; allowed_options[i] != NULL; i++ ) {
    if ( strcmp( token, allowed_options[i] ) == 0 ) {
     is_allowed= 1;
     if ( strstr( token, "proxy" ) != NULL ) {
      has_valid_proxy_option= 1;
     }
     break;
    }
   }

   if ( !is_allowed ) {
    fprintf( stderr, "WARNING: VAST_CURL_PROXY contains disallowed option: %s\n", token );
    free( proxy_copy );
    free( proxy_str );
    return NULL;
   }
  } else {
   // This is a value/argument, not an option - validate it's reasonable
   if ( strlen( token ) > 255 ) {
    fprintf( stderr, "WARNING: VAST_CURL_PROXY contains overly long argument: %s\n", token );
    free( proxy_copy );
    free( proxy_str );
    return NULL;
   }
  }

  token= strtok( NULL, " " );
 }

 free( proxy_copy );

 if ( !has_valid_proxy_option ) {
  fprintf( stderr, "WARNING: VAST_CURL_PROXY must contain at least one proxy-related option\n" );
  free( proxy_str );
  return NULL;
 }

 // Additional validation: if it contains --proxy, validate the URL format
 proxy_option= strstr( proxy_str, "--proxy " );
 if ( proxy_option != NULL ) {
  url_start= proxy_option + 8; // Skip "--proxy "
  url_end= strchr( url_start, ' ' );

  // Extract just the URL part
  if ( url_end != NULL ) {
   url_len= url_end - url_start;
  } else {
   url_len= strlen( url_start );
  }

  if ( url_len >= sizeof( url_buf ) ) {
   fprintf( stderr, "WARNING: Proxy URL too long\n" );
   free( proxy_str );
   return NULL;
  }

  strncpy( url_buf, url_start, url_len );
  url_buf[url_len]= '\0';

  // Validate URL format
  if ( !( strncmp( url_buf, "http://", 7 ) == 0 ||
          strncmp( url_buf, "https://", 8 ) == 0 ||
          strncmp( url_buf, "socks4://", 9 ) == 0 ||
          strncmp( url_buf, "socks5://", 9 ) == 0 ) ) {
   fprintf( stderr, "WARNING: Invalid proxy URL format. Must start with http://, https://, socks4://, or socks5://\n" );
   free( proxy_str );
   return NULL;
  }
 }

 // Additional validation: if it contains --proxy-user, validate the format
 user_option= strstr( proxy_str, "--proxy-user " );
 if ( user_option != NULL ) {
  user_start= user_option + 13; // Skip "--proxy-user "
  user_end= strchr( user_start, ' ' );

  // Extract just the user:pass part
  if ( user_end != NULL ) {
   user_len= user_end - user_start;
  } else {
   user_len= strlen( user_start );
  }

  if ( user_len >= sizeof( user_buf ) || user_len < 3 ) {
   fprintf( stderr, "WARNING: Invalid proxy user credentials format\n" );
   free( proxy_str );
   return NULL;
  }

  strncpy( user_buf, user_start, user_len );
  user_buf[user_len]= '\0';

  // Must contain a colon for user:pass format
  if ( strchr( user_buf, ':' ) == NULL ) {
   fprintf( stderr, "WARNING: Proxy user credentials must be in user:password format\n" );
   free( proxy_str );
   return NULL;
  }
 }

 // Final safety check: ensure only alphanumeric, dash, dot, colon, slash, and space characters
 for ( i= 0; i < strlen( proxy_str ); i++ ) {
  c= proxy_str[i];
  if ( !( isalnum( c ) || c == '-' || c == '.' || c == ':' || c == '/' || c == ' ' || c == '_' ) ) {
   fprintf( stderr, "WARNING: VAST_CURL_PROXY contains invalid character: %c\n", c );
   free( proxy_str );
   return NULL;
  }
 }

 fprintf( stderr, "solve_plate_with_UCAC5 is using curl proxy settings from VAST_CURL_PROXY\n" );
 return proxy_str;
}

/**
 * Parses a shell-style argument string into tokens, handling single and double quotes.
 * Adds parsed tokens to the provided argv array, updating argc and reallocating if needed.
 *
 * input_str: The string to parse (can be NULL or empty)
 * argv: Pointer to the argument array (will be reallocated if needed)
 * argc: Pointer to current argument count (will be updated)
 * capacity: Pointer to current array capacity (will be updated if reallocated)
 *
 * Returns 0 on success, -1 on memory allocation failure.
 */
static int parse_shell_args( const char *input_str, char ***argv, int *argc, int *capacity ) {
 char *str_copy;
 char *p;
 char quote_char;
 char token_buf[1024];
 int token_len;
 int new_capacity;
 char **new_argv;

 if ( input_str == NULL || strlen( input_str ) == 0 ) {
  return 0; // Nothing to parse
 }

 str_copy= strdup( input_str );
 if ( str_copy == NULL ) {
  return -1;
 }

 p= str_copy;

 while ( *p != '\0' ) {
  // Skip leading whitespace
  while ( *p != '\0' && isspace( (unsigned char)*p ) ) {
   p++;
  }
  if ( *p == '\0' ) {
   break;
  }

  token_len= 0;
  token_buf[0]= '\0';

  // Parse one token (may consist of multiple quoted/unquoted segments)
  while ( *p != '\0' && !isspace( (unsigned char)*p ) ) {
   if ( *p == '\'' || *p == '"' ) {
    // Quoted segment
    quote_char= *p;
    p++; // Skip opening quote
    while ( *p != '\0' && *p != quote_char ) {
     if ( token_len < (int)sizeof( token_buf ) - 1 ) {
      token_buf[token_len++]= *p;
     }
     p++;
    }
    if ( *p == quote_char ) {
     p++; // Skip closing quote
    }
   } else {
    // Unquoted segment
    if ( token_len < (int)sizeof( token_buf ) - 1 ) {
     token_buf[token_len++]= *p;
    }
    p++;
   }
  }
  token_buf[token_len]= '\0';

  // Add token to argv if non-empty
  if ( token_len > 0 ) {
   // Check if we need to grow the array
   if ( *argc >= *capacity - 1 ) { // -1 to leave room for NULL terminator
    new_capacity= *capacity * 2;
    new_argv= realloc( *argv, new_capacity * sizeof( char * ) );
    if ( new_argv == NULL ) {
     free( str_copy );
     return -1;
    }
    *argv= new_argv;
    *capacity= new_capacity;
   }

   ( *argv )[*argc]= strdup( token_buf );
   if ( ( *argv )[*argc] == NULL ) {
    free( str_copy );
    return -1;
   }
   ( *argc )++;
  }
 }

 free( str_copy );
 return 0;
}

/**
 * Frees an argv-style array of strings.
 */
static void free_argv( char **argv, int argc ) {
 int i;
 if ( argv == NULL ) {
  return;
 }
 for ( i= 0; i < argc; i++ ) {
  free( argv[i] );
 }
 free( argv );
}

/**
 * Executes curl directly without shell interpretation using fork() + execvp().
 * This avoids command injection vulnerabilities by passing arguments as an array.
 *
 * base_command: The curl arguments (without "curl" prefix)
 * proxy_settings: Optional proxy settings string (can be NULL)
 * print_command: If non-zero, print the command to stderr (with obscured credentials)
 *
 * Returns the exit status of curl, or -1 on error.
 */
static int execute_curl_direct( const char *base_command, const char *proxy_settings, int print_command ) {
 char **argv= NULL;
 int argc= 0;
 int capacity= 64;
 int status;
 pid_t pid;
 int i;

 // Allocate initial argv array
 argv= malloc( capacity * sizeof( char * ) );
 if ( argv == NULL ) {
  fprintf( stderr, "ERROR: Memory allocation failed for argv\n" );
  return -1;
 }

 // First argument is the program name
 argv[argc]= strdup( "curl" );
 if ( argv[argc] == NULL ) {
  free( argv );
  fprintf( stderr, "ERROR: Memory allocation failed for curl argument\n" );
  return -1;
 }
 argc++;

 // Parse proxy settings if provided
 if ( proxy_settings != NULL && strlen( proxy_settings ) > 0 ) {
  if ( parse_shell_args( proxy_settings, &argv, &argc, &capacity ) != 0 ) {
   free_argv( argv, argc );
   fprintf( stderr, "ERROR: Failed to parse proxy settings\n" );
   return -1;
  }
 }

 // Parse base command
 if ( parse_shell_args( base_command, &argv, &argc, &capacity ) != 0 ) {
  free_argv( argv, argc );
  fprintf( stderr, "ERROR: Failed to parse base command\n" );
  return -1;
 }

 // NULL-terminate the array
 argv[argc]= NULL;

 // Print command if requested (for debugging)
 if ( print_command ) {
  fprintf( stderr, "Executing:" );
  for ( i= 0; i < argc; i++ ) {
   // Obscure proxy credentials in output
   if ( i > 0 && strcmp( argv[i - 1], "--proxy-user" ) == 0 ) {
    fprintf( stderr, " user:password" );
   } else {
    fprintf( stderr, " %s", argv[i] );
   }
  }
  fprintf( stderr, "\n" );
 }

 // Fork and execute
 pid= fork();
 if ( pid == -1 ) {
  fprintf( stderr, "ERROR: fork() failed\n" );
  free_argv( argv, argc );
  return -1;
 }

 if ( pid == 0 ) {
  // Child process: execute curl
  execvp( "curl", argv );
  // If execvp returns, it failed
  _exit( 127 );
 }

 // Parent process: wait for child
 if ( waitpid( pid, &status, 0 ) == -1 ) {
  fprintf( stderr, "ERROR: waitpid() failed\n" );
  free_argv( argv, argc );
  return -1;
 }

 free_argv( argv, argc );

 if ( WIFEXITED( status ) ) {
  return WEXITSTATUS( status );
 } else {
  return -1; // Child terminated abnormally
 }
}

/**
 * Safely constructs a curl command with proxy settings if available.
 * Returns a dynamically allocated string that must be freed by the caller.
 * NOTE: This function is kept for backward compatibility and logging purposes.
 */
char *construct_safe_curl_command( const char *base_command, const char *proxy_settings ) {
 // Allocate memory for the full command
 // Size estimation: base command + proxy settings (if any) + null terminator
 size_t command_size;
 char *safe_command;

 command_size= strlen( base_command ) + ( proxy_settings ? strlen( proxy_settings ) + 1 : 0 ) + 7; // "curl" + space + space + null terminator
 safe_command= malloc( command_size );

 if ( safe_command == NULL ) {
  fprintf( stderr, "ERROR: Memory allocation failed for curl command\n" );
  return NULL;
 }

 // Initialize the allocated memory to null characters
 memset( safe_command, '\0', command_size );

 // Construct command with proxy settings if available
 if ( proxy_settings != NULL ) {
  snprintf( safe_command, command_size, "curl %s %s", proxy_settings, base_command );
 } else {
  snprintf( safe_command, command_size, "curl %s", base_command );
 }
 safe_command[command_size - 1]= '\0'; // just in case snprintf() messed up the last byte

 return safe_command;
}

/**
 * Obscures proxy login credentials in a string.
 * Searches for a pattern "--proxy-user xxxx:yyyy " where xxxx:yyyy is the credential part,
 * and replaces it with "user:password" padded with spaces to the original length.
 *
 * str: The input string to process (will be modified in-place)
 *
 * Returns 1 if replacement was made, 0 if pattern not found
 */
int obscure_proxy_credentials( char *str ) {
 const char *prefix;
 size_t prefix_len;
 char *start;
 char *end;
 size_t cred_len;
 const char *replacement;
 size_t replace_len;
 size_t i;

 if ( str == NULL ) {
  return 0;
 }

 prefix= "--proxy-user ";
 prefix_len= strlen( prefix );

 /* Find prefix in string */
 start= strstr( str, prefix );
 if ( start == NULL ) {
  return 0;
 }

 /* Skip to the beginning of credentials */
 start+= prefix_len;

 /* Find the end of credentials (space or end of string) */
 end= start;
 while ( *end != '\0' && *end != ' ' ) {
  end++;
 }

 /* Get original credential length */
 cred_len= end - start;
 if ( cred_len == 0 ) {
  return 0; /* No credentials found after prefix */
 }

 /* Create replacement with "user:password" */
 replacement= "user:password";
 replace_len= strlen( replacement );

 /* Replace credentials with replacement */
 for ( i= 0; i < replace_len && i < cred_len; i++ ) {
  start[i]= replacement[i];
 }

 /* Pad the remaining space with spaces */
 for ( ; i < cred_len; i++ ) {
  start[i]= ' ';
 }

 return 1;
}

// Set to 1 by the remote UCAC5 server search when one of our own UCAC5 servers
// (scan/vast/tau) answered at all, whether or not its answer could be used.
// search_UCAC5_with_vizquery() never falls back to VizieR in that case: our server is
// up, so a failed match is a problem of the image, not of the catalog service.
static int ucac5_remote_server_answered= 0;

/**
 * Modified search_UCAC5_at_scan function that uses safer command construction.
 */
// The number of lines holding catalog data (at least six numbers: the measured RA and Dec,
// the distance, the catalog RA, Dec and magnitude) in a reply of one of our UCAC5 servers.
// Counting all lines let an error page pass for a catalog reply: on 2026-11-09 the server
// at scan.sai.msu.ru answered every query with a 16-line HTML page (HTTP 500), which was
// accepted, matched no star and ended the plate solution without trying the other servers.
static int count_data_lines_in_UCAC5_server_reply( const char *filename ) {
 FILE *f;
 char string[1024];
 double value1, value2, value3, value4, value5, value6;
 int n_data_lines;
 n_data_lines= 0;
 f= fopen( filename, "r" );
 if ( NULL == f ) {
  return 0;
 }
 while ( NULL != fgets( string, 1024, f ) ) {
  if ( string[0] == '#' ) {
   continue;
  }
  if ( 6 == sscanf( string, "%lf %lf %lf %lf %lf %lf", &value1, &value2, &value3, &value4, &value5, &value6 ) ) {
   n_data_lines++;
  }
 }
 fclose( f );
 return n_data_lines;
}

int search_UCAC5_at_scan( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {
 struct detected_star_spatial_grid *spatial_grid;
 long n_spatial_grid_candidates;
 long candidate_counter;
 double epoch, pmRA, e_pmRA, pmDE, e_pmDE, dt, observing_epoch_jy, catalog_ra_original, catalog_dec_original;
 int N_stars_matched_with_astrometric_catalog= 0;
 double measured_ra, measured_dec, distance, catalog_ra, catalog_dec, catalog_mag;
 double cos_delta;
 double ra_diff_rematch;
 char string[1024];
 // char base_command[1024 + 3 * VAST_PATH_MAX + 2 * FILENAME_LENGTH];
 char base_command[BASE_COMMAND_LENGTH];
 FILE *vizquery_input;
 FILE *f;
 int i;
 int pid= getpid();
 char vizquery_input_filename[FILENAME_LENGTH];
 char vizquery_output_filename[FILENAME_LENGTH];
 int vizquery_run_success;
 int search_stars_counter;
 int zero_radec_counter;
 char *proxy_settings;
 const char *ucac5_servers[3];
 int server_order[3];
 int server_idx;
 int srv;
 int ucac5_success;
 FILE *ucac5_server_log;
 int log_idx;
 int sscanf_return_code;
 FILE *country_code_file;
 char country_code[8];
 char country_code_path[VAST_PATH_MAX];
 int num_ucac5_servers;

 char path_to_vast_string[VAST_PATH_MAX];
#ifdef DEBUGFILES
 FILE *scan_ucac5_debug_ds9_region;
#endif
 if ( NULL != getenv( "VAST_UCAC5_MATCH_BRUTEFORCE" ) ) {
  return search_UCAC5_at_scan_bruteforce( stars, N, catalog_search_parameters );
 }
 get_path_to_vast( path_to_vast_string );

 // try disabling scan UCAC5 access - this should trigger VizieR UCAC5 access
 // return 1;

#ifdef DEBUGFILES
 scan_ucac5_debug_ds9_region= fopen( "scan_ucac5_input_debug_ds9.reg", "w" );
 fprintf( scan_ucac5_debug_ds9_region, "# Region file format: DS9 version 4.0\n" );
 fprintf( scan_ucac5_debug_ds9_region, "# Filename:\n" );
 fprintf( scan_ucac5_debug_ds9_region, "global color=green font=\"sans 10 normal\" select=1 highlite=1 edit=1 move=1 delete=1 include=1 fixed=0 source\n" );
 fprintf( scan_ucac5_debug_ds9_region, "fk5\n" );
#endif

 // Initialize the allocated memory to null characters
 memset( vizquery_input_filename, '\0', FILENAME_LENGTH );
 memset( vizquery_output_filename, '\0', FILENAME_LENGTH );
 snprintf( vizquery_input_filename, FILENAME_LENGTH - 1, "scan_ucac5_%d.input", pid );
 snprintf( vizquery_output_filename, FILENAME_LENGTH - 1, "scan_ucac5_%d.output", pid );
 vizquery_input= fopen( vizquery_input_filename, "w" );
 if ( NULL == vizquery_input ) {
  fprintf( stderr, "ERROR in search_UCAC5_at_scan(): cannot open file %s for writing!\n", vizquery_input_filename );
  return 1;
 }
 search_stars_counter= 0;
 zero_radec_counter= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 ) {
   // check for a specific problem
   if ( stars[i].ra_deg_measured == 0.0 && stars[i].dec_deg_measured == 0.0 ) {
    zero_radec_counter++;
    if ( zero_radec_counter > 10 ) {
     fprintf( stderr, "ERROR in search_UCAC5_at_scan(): too many input positions are '0.000000 0.000000'\nWe cannot go to VizieR with that!\n" );
     exit( EXIT_FAILURE ); // terminate everything
    }
   }
   //
   fprintf( vizquery_input, "%lf %lf\n", stars[i].ra_deg_measured, stars[i].dec_deg_measured );
#ifdef DEBUGFILES
   fprintf( scan_ucac5_debug_ds9_region, "circle(%f,%f,%lf)\n", stars[i].ra_deg_measured, stars[i].dec_deg_measured, 5.0 * 21 / 3600 );
#endif
   search_stars_counter++;
   if ( search_stars_counter == MAX_STARS_IN_VIZQUERY ) {
    break;
   }
  }
 }
 fclose( vizquery_input );

#ifdef DEBUGFILES
 fclose( scan_ucac5_debug_ds9_region );
#endif

 if ( search_stars_counter < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR in search_UCAC5_at_scan(): only %d stars are in the vizquery input list - that's too few!\n", search_stars_counter );
  return 1;
 }

 // Print search stat
 fprintf( stderr, "Searchig scan/vast for %d good reference stars...\n", search_stars_counter );

 // Get proxy settings if available
 proxy_settings= get_sanitized_curl_proxy();

 // Astrometric catalog search

 // Read country code from cache file to determine which servers to use
 memset( country_code, '\0', sizeof( country_code ) );
 snprintf( country_code_path, VAST_PATH_MAX, "%s.vast_country_code", path_to_vast_string );
 country_code_file= fopen( country_code_path, "r" );
 if ( country_code_file != NULL ) {
  if ( fgets( country_code, sizeof( country_code ), country_code_file ) != NULL ) {
   // Remove trailing newline/whitespace
   country_code[strcspn( country_code, " \t\n\r" )]= '\0';
  }
  fclose( country_code_file );
 }

 // Set up server list based on country code
 ucac5_servers[0]= "scan.sai.msu.ru";
 ucac5_servers[1]= "vast.sai.msu.ru";
 ucac5_servers[2]= "tau.kirx.net";

 if ( strcmp( country_code, "RU" ) == 0 ) {
  // Russian users: random selection among scan and vast only (skip tau.kirx.net due to DPI blocking)
  num_ucac5_servers= 2;
  fprintf( stderr, "Searchig UCAC5 via remote servers (scan/vast, country=RU)...\n" );
 } else {
  // Other users: random selection among all three servers
  num_ucac5_servers= 3;
  fprintf( stderr, "Searchig UCAC5 via remote servers (scan/vast/tau)...\n" );
 }

 // Seed the random number generator and pick a random starting server
 srand( time( NULL ) );
 server_order[0]= rand() % num_ucac5_servers;
 server_order[1]= ( server_order[0] + 1 ) % num_ucac5_servers;
 server_order[2]= ( server_order[0] + 2 ) % num_ucac5_servers;

 ucac5_success= 0;
 for ( server_idx= 0; server_idx < num_ucac5_servers; server_idx++ ) {
  srv= server_order[server_idx];
  if ( server_idx == 0 ) {
   fprintf( stderr, "Trying UCAC5 server: %s\n", ucac5_servers[srv] );
  } else {
   fprintf( stderr, "Trying UCAC5 server: %s (fallback %d)\n", ucac5_servers[srv], server_idx );
  }
  memset( base_command, '\0', BASE_COMMAND_LENGTH );
  // --fail: an HTTP error (the server answered with an error page) is a failure of this server
  snprintf( base_command, BASE_COMMAND_LENGTH, "--silent --show-error --fail --insecure --connect-timeout 10 --retry 1 --max-time 600 -F file=@%s -F submit=\"Upload Image\" -F brightmag=%lf -F faintmag=%lf -F searcharcsec=%lf --output %s 'http://%s/cgi-bin/ucac5/search_ucac5.py'",
            vizquery_input_filename, catalog_search_parameters->brightest_mag,
            catalog_search_parameters->faintest_mag,
            catalog_search_parameters->search_radius_deg * 3600,
            vizquery_output_filename,
            ucac5_servers[srv] );
  base_command[BASE_COMMAND_LENGTH - 1]= '\0';

  fprintf( stderr, "Running curl to query UCAC5...\n" );
  vizquery_run_success= execute_curl_direct( base_command, proxy_settings, 1 );
  if ( vizquery_run_success == 0 ) {
   ucac5_remote_server_answered= 1;
  }

  // a reply without catalog data (an error page) is a failure of this server too
  if ( vizquery_run_success == 0 && count_data_lines_in_UCAC5_server_reply( vizquery_output_filename ) >= 5 ) {
   ucac5_success= 1;
   if ( server_idx > 0 ) {
    fprintf( stderr, "WARNING: UCAC5 server %s succeeded only on fallback attempt %d\n", ucac5_servers[srv], server_idx );
   }
   break;
  }
  fprintf( stderr, "UCAC5 server %s FAILED (attempt %d of %d)\n", ucac5_servers[srv], server_idx + 1, num_ucac5_servers );
 }

 // Write server status summary to a log file (append mode, safe for parallel runs)
 ucac5_server_log= fopen( "ucac5_server_status.log", "a" );
 if ( ucac5_server_log != NULL ) {
  for ( log_idx= 0; log_idx < num_ucac5_servers; log_idx++ ) {
   srv= server_order[log_idx];
   if ( log_idx < server_idx ) {
    fprintf( ucac5_server_log, "pid=%d server=%s status=FAILED\n", pid, ucac5_servers[srv] );
   } else if ( log_idx == server_idx && ucac5_success ) {
    fprintf( ucac5_server_log, "pid=%d server=%s status=OK\n", pid, ucac5_servers[srv] );
   }
  }
  if ( !ucac5_success ) {
   fprintf( ucac5_server_log, "pid=%d result=ALL_FAILED\n", pid );
  }
  fclose( ucac5_server_log );
 }

 if ( !ucac5_success ) {
  fprintf( stderr, "ERROR: All three UCAC5 server attempts failed\n" );
  if ( proxy_settings != NULL ) {
   free( proxy_settings );
  }
  return 1;
 }

 // Free proxy settings if allocated
 if ( proxy_settings != NULL ) {
  free( proxy_settings );
 }

#ifdef DEBUGFILES
 scan_ucac5_debug_ds9_region= fopen( "scan_ucac5_output_debug_ds9.reg", "w" );
 fprintf( scan_ucac5_debug_ds9_region, "# Region file format: DS9 version 4.0\n" );
 fprintf( scan_ucac5_debug_ds9_region, "# Filename:\n" );
 fprintf( scan_ucac5_debug_ds9_region, "global color=red font=\"sans 10 normal\" select=1 highlite=1 edit=1 move=1 delete=1 include=1 fixed=0 source\n" );
 fprintf( scan_ucac5_debug_ds9_region, "fk5\n" );
#endif

 f= fopen( vizquery_output_filename, "r" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR: Cannot open %s for reading\n", vizquery_output_filename );
  return 1;
 }
 spatial_grid= build_detected_star_spatial_grid( stars, N, 0, 0, catalog_search_parameters->search_radius_deg );
 if ( spatial_grid == NULL ) {
  fprintf( stderr, "WARNING: cannot build the spatial index - falling back to the brute-force match\n" );
  fclose( f );
  return search_UCAC5_at_scan_bruteforce( stars, N, catalog_search_parameters );
 }
 while ( NULL != fgets( string, 1024, f ) ) {
  if ( string[0] == '#' )
   continue;

  if ( string[0] == '\n' )
   continue;

  epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  sscanf_return_code= sscanf( string, "%lf %lf %lf %lf %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &catalog_mag, &epoch, &pmRA, &pmDE );
  if ( 6 > sscanf_return_code ) {
   continue;
  }
  if ( 9 > sscanf_return_code ) {
   epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  }

  cos_delta= cos( catalog_dec * M_PI / 180.0 );

  ///////////////// Account for proper motion /////////////////
  catalog_ra_original= catalog_ra;
  catalog_dec_original= catalog_dec;
  // assuming the epoch is a Julian Year https://en.wikipedia.org/wiki/Epoch_(astronomy)#Julian_years_and_J2000
  // assuming observing_epoch_jd is the same for all stars!
  observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
  dt= observing_epoch_jy - epoch;
  // https://vizier.cds.unistra.fr/viz-bin/VizieR?-source=I/340
  // pmRA is UCAC/Gaia proper motion in RA*cosDE
  if ( fabs( cos_delta ) > 1e-6 ) {
   catalog_ra= catalog_ra + pmRA / ( 3600000 * cos_delta ) * dt;
  }
  catalog_dec= catalog_dec + pmDE / 3600000 * dt;
  /////////////////////////////////////////////////////////////

  // Now find which input star that was - via the spatial index
  n_spatial_grid_candidates= spatial_grid_collect_candidates( spatial_grid, measured_ra, measured_dec );
  for ( candidate_counter= 0; candidate_counter < n_spatial_grid_candidates; candidate_counter++ ) {
   i= spatial_grid->scratch[candidate_counter];
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    continue;
   }
   if ( fabs( stars[i].dec_deg_measured - measured_dec ) < catalog_search_parameters->search_radius_deg ) {
    // Handle RA wrapping near the 0/360 boundary
    ra_diff_rematch= fabs( stars[i].ra_deg_measured - measured_ra );
    if ( ra_diff_rematch > 180.0 ) {
     ra_diff_rematch= 360.0 - ra_diff_rematch;
    }
    if ( ra_diff_rematch * cos_delta < catalog_search_parameters->search_radius_deg ) {
     if ( distance > catalog_search_parameters->search_radius_deg * 3600 ) {
      continue;
     }

#ifdef DEBUGFILES
     fprintf( scan_ucac5_debug_ds9_region, "circle(%f,%f,%lf)\n", measured_ra, measured_dec, 10.0 * 21 / 3600 );
#endif

     // if we are here - this is a match
     stars[i].matched_with_astrometric_catalog= 1;
     stars[i].d_ra= ra_diff_normalized_for_wraparound( catalog_ra, measured_ra );
     stars[i].d_dec= catalog_dec - measured_dec;
     stars[i].catalog_ra= catalog_ra;
     stars[i].catalog_dec= catalog_dec;
     stars[i].catalog_mag= catalog_mag;
     stars[i].catalog_mag_err= 0.0;
     stars[i].catalog_ra_original= catalog_ra_original;
     stars[i].catalog_dec_original= catalog_dec_original;

     //
     stars[i].match_distance_astrometric_catalog_arcsec= distance / 3600;

     // reset photometric info
     stars[i].APASS_B= 0.0;
     stars[i].APASS_B_err= 0.0;
     stars[i].APASS_V= 0.0;
     stars[i].APASS_V_err= 0.0;
     stars[i].APASS_r= 0.0;
     stars[i].APASS_r_err= 0.0;
     stars[i].APASS_i= 0.0;
     stars[i].APASS_i_err= 0.0;
     stars[i].Rc_computed_from_APASS_ri= 0.0;
     stars[i].Rc_computed_from_APASS_ri_err= 0.0;
     stars[i].Rc_computed_from_APASS_ri_err= 0.0;
     stars[i].Ic_computed_from_APASS_ri= 0.0;
     stars[i].Ic_computed_from_APASS_ri_err= 0.0;
     stars[i].APASS_g= 0.0;
     stars[i].APASS_g_err= 0.0;

     N_stars_matched_with_astrometric_catalog++;
     break; // like if we assume there will be only one match within distance - why not?
    }
   }
  } // for(i=0;i<N;i++)
 }
 fclose( f );
 free_detected_star_spatial_grid( spatial_grid );
 fprintf( stderr, "Matched %d stars with UCAC5 at %s.\n", N_stars_matched_with_astrometric_catalog, ucac5_servers[server_order[server_idx]] );
 if ( N_stars_matched_with_astrometric_catalog < 5 ) {
  fprintf( stderr, "WARNING: too few stars matched (%d, need at least 5) with UCAC5 at this remote server - will try the next UCAC5 server or VizieR!\n", N_stars_matched_with_astrometric_catalog );
  return 1;
 }

#ifdef DEBUGFILES
 fclose( scan_ucac5_debug_ds9_region );
#endif

 // delete temporary files only on success
 if ( 0 != unlink( vizquery_input_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_input_filename );
 if ( 0 != unlink( vizquery_output_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_output_filename );

 return 0;
}

// Pre-spatial-index implementation of search_UCAC5_at_scan(), kept compiled as a
// runtime-selectable backup: set VAST_UCAC5_MATCH_BRUTEFORCE=1 to use it.
int search_UCAC5_at_scan_bruteforce( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {
 double epoch, pmRA, e_pmRA, pmDE, e_pmDE, dt, observing_epoch_jy, catalog_ra_original, catalog_dec_original;
 int N_stars_matched_with_astrometric_catalog= 0;
 double measured_ra, measured_dec, distance, catalog_ra, catalog_dec, catalog_mag;
 double cos_delta;
 double ra_diff_rematch;
 char string[1024];
 // char base_command[1024 + 3 * VAST_PATH_MAX + 2 * FILENAME_LENGTH];
 char base_command[BASE_COMMAND_LENGTH];
 FILE *vizquery_input;
 FILE *f;
 int i;
 int pid= getpid();
 char vizquery_input_filename[FILENAME_LENGTH];
 char vizquery_output_filename[FILENAME_LENGTH];
 int vizquery_run_success;
 int search_stars_counter;
 int zero_radec_counter;
 char *proxy_settings;
 const char *ucac5_servers[3];
 int server_order[3];
 int server_idx;
 int srv;
 int ucac5_success;
 FILE *ucac5_server_log;
 int log_idx;
 int sscanf_return_code;
 FILE *country_code_file;
 char country_code[8];
 char country_code_path[VAST_PATH_MAX];
 int num_ucac5_servers;

 char path_to_vast_string[VAST_PATH_MAX];
#ifdef DEBUGFILES
 FILE *scan_ucac5_debug_ds9_region;
#endif
 get_path_to_vast( path_to_vast_string );

 // try disabling scan UCAC5 access - this should trigger VizieR UCAC5 access
 // return 1;

#ifdef DEBUGFILES
 scan_ucac5_debug_ds9_region= fopen( "scan_ucac5_input_debug_ds9.reg", "w" );
 fprintf( scan_ucac5_debug_ds9_region, "# Region file format: DS9 version 4.0\n" );
 fprintf( scan_ucac5_debug_ds9_region, "# Filename:\n" );
 fprintf( scan_ucac5_debug_ds9_region, "global color=green font=\"sans 10 normal\" select=1 highlite=1 edit=1 move=1 delete=1 include=1 fixed=0 source\n" );
 fprintf( scan_ucac5_debug_ds9_region, "fk5\n" );
#endif

 // Initialize the allocated memory to null characters
 memset( vizquery_input_filename, '\0', FILENAME_LENGTH );
 memset( vizquery_output_filename, '\0', FILENAME_LENGTH );
 snprintf( vizquery_input_filename, FILENAME_LENGTH - 1, "scan_ucac5_%d.input", pid );
 snprintf( vizquery_output_filename, FILENAME_LENGTH - 1, "scan_ucac5_%d.output", pid );
 vizquery_input= fopen( vizquery_input_filename, "w" );
 if ( NULL == vizquery_input ) {
  fprintf( stderr, "ERROR in search_UCAC5_at_scan(): cannot open file %s for writing!\n", vizquery_input_filename );
  return 1;
 }
 search_stars_counter= 0;
 zero_radec_counter= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 ) {
   // check for a specific problem
   if ( stars[i].ra_deg_measured == 0.0 && stars[i].dec_deg_measured == 0.0 ) {
    zero_radec_counter++;
    if ( zero_radec_counter > 10 ) {
     fprintf( stderr, "ERROR in search_UCAC5_at_scan(): too many input positions are '0.000000 0.000000'\nWe cannot go to VizieR with that!\n" );
     exit( EXIT_FAILURE ); // terminate everything
    }
   }
   //
   fprintf( vizquery_input, "%lf %lf\n", stars[i].ra_deg_measured, stars[i].dec_deg_measured );
#ifdef DEBUGFILES
   fprintf( scan_ucac5_debug_ds9_region, "circle(%f,%f,%lf)\n", stars[i].ra_deg_measured, stars[i].dec_deg_measured, 5.0 * 21 / 3600 );
#endif
   search_stars_counter++;
   if ( search_stars_counter == MAX_STARS_IN_VIZQUERY ) {
    break;
   }
  }
 }
 fclose( vizquery_input );

#ifdef DEBUGFILES
 fclose( scan_ucac5_debug_ds9_region );
#endif

 if ( search_stars_counter < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR in search_UCAC5_at_scan(): only %d stars are in the vizquery input list - that's too few!\n", search_stars_counter );
  return 1;
 }

 // Print search stat
 fprintf( stderr, "Searchig scan/vast for %d good reference stars...\n", search_stars_counter );

 // Get proxy settings if available
 proxy_settings= get_sanitized_curl_proxy();

 // Astrometric catalog search

 // Read country code from cache file to determine which servers to use
 memset( country_code, '\0', sizeof( country_code ) );
 snprintf( country_code_path, VAST_PATH_MAX, "%s.vast_country_code", path_to_vast_string );
 country_code_file= fopen( country_code_path, "r" );
 if ( country_code_file != NULL ) {
  if ( fgets( country_code, sizeof( country_code ), country_code_file ) != NULL ) {
   // Remove trailing newline/whitespace
   country_code[strcspn( country_code, " \t\n\r" )]= '\0';
  }
  fclose( country_code_file );
 }

 // Set up server list based on country code
 ucac5_servers[0]= "scan.sai.msu.ru";
 ucac5_servers[1]= "vast.sai.msu.ru";
 ucac5_servers[2]= "tau.kirx.net";

 if ( strcmp( country_code, "RU" ) == 0 ) {
  // Russian users: random selection among scan and vast only (skip tau.kirx.net due to DPI blocking)
  num_ucac5_servers= 2;
  fprintf( stderr, "Searchig UCAC5 via remote servers (scan/vast, country=RU)...\n" );
 } else {
  // Other users: random selection among all three servers
  num_ucac5_servers= 3;
  fprintf( stderr, "Searchig UCAC5 via remote servers (scan/vast/tau)...\n" );
 }

 // Seed the random number generator and pick a random starting server
 srand( time( NULL ) );
 server_order[0]= rand() % num_ucac5_servers;
 server_order[1]= ( server_order[0] + 1 ) % num_ucac5_servers;
 server_order[2]= ( server_order[0] + 2 ) % num_ucac5_servers;

 ucac5_success= 0;
 for ( server_idx= 0; server_idx < num_ucac5_servers; server_idx++ ) {
  srv= server_order[server_idx];
  if ( server_idx == 0 ) {
   fprintf( stderr, "Trying UCAC5 server: %s\n", ucac5_servers[srv] );
  } else {
   fprintf( stderr, "Trying UCAC5 server: %s (fallback %d)\n", ucac5_servers[srv], server_idx );
  }
  memset( base_command, '\0', BASE_COMMAND_LENGTH );
  // --fail: an HTTP error (the server answered with an error page) is a failure of this server
  snprintf( base_command, BASE_COMMAND_LENGTH, "--silent --show-error --fail --insecure --connect-timeout 10 --retry 1 --max-time 600 -F file=@%s -F submit=\"Upload Image\" -F brightmag=%lf -F faintmag=%lf -F searcharcsec=%lf --output %s 'http://%s/cgi-bin/ucac5/search_ucac5.py'",
            vizquery_input_filename, catalog_search_parameters->brightest_mag,
            catalog_search_parameters->faintest_mag,
            catalog_search_parameters->search_radius_deg * 3600,
            vizquery_output_filename,
            ucac5_servers[srv] );
  base_command[BASE_COMMAND_LENGTH - 1]= '\0';

  fprintf( stderr, "Running curl to query UCAC5...\n" );
  vizquery_run_success= execute_curl_direct( base_command, proxy_settings, 1 );
  if ( vizquery_run_success == 0 ) {
   ucac5_remote_server_answered= 1;
  }

  // a reply without catalog data (an error page) is a failure of this server too
  if ( vizquery_run_success == 0 && count_data_lines_in_UCAC5_server_reply( vizquery_output_filename ) >= 5 ) {
   ucac5_success= 1;
   if ( server_idx > 0 ) {
    fprintf( stderr, "WARNING: UCAC5 server %s succeeded only on fallback attempt %d\n", ucac5_servers[srv], server_idx );
   }
   break;
  }
  fprintf( stderr, "UCAC5 server %s FAILED (attempt %d of %d)\n", ucac5_servers[srv], server_idx + 1, num_ucac5_servers );
 }

 // Write server status summary to a log file (append mode, safe for parallel runs)
 ucac5_server_log= fopen( "ucac5_server_status.log", "a" );
 if ( ucac5_server_log != NULL ) {
  for ( log_idx= 0; log_idx < num_ucac5_servers; log_idx++ ) {
   srv= server_order[log_idx];
   if ( log_idx < server_idx ) {
    fprintf( ucac5_server_log, "pid=%d server=%s status=FAILED\n", pid, ucac5_servers[srv] );
   } else if ( log_idx == server_idx && ucac5_success ) {
    fprintf( ucac5_server_log, "pid=%d server=%s status=OK\n", pid, ucac5_servers[srv] );
   }
  }
  if ( !ucac5_success ) {
   fprintf( ucac5_server_log, "pid=%d result=ALL_FAILED\n", pid );
  }
  fclose( ucac5_server_log );
 }

 if ( !ucac5_success ) {
  fprintf( stderr, "ERROR: All three UCAC5 server attempts failed\n" );
  if ( proxy_settings != NULL ) {
   free( proxy_settings );
  }
  return 1;
 }

 // Free proxy settings if allocated
 if ( proxy_settings != NULL ) {
  free( proxy_settings );
 }

#ifdef DEBUGFILES
 scan_ucac5_debug_ds9_region= fopen( "scan_ucac5_output_debug_ds9.reg", "w" );
 fprintf( scan_ucac5_debug_ds9_region, "# Region file format: DS9 version 4.0\n" );
 fprintf( scan_ucac5_debug_ds9_region, "# Filename:\n" );
 fprintf( scan_ucac5_debug_ds9_region, "global color=red font=\"sans 10 normal\" select=1 highlite=1 edit=1 move=1 delete=1 include=1 fixed=0 source\n" );
 fprintf( scan_ucac5_debug_ds9_region, "fk5\n" );
#endif

 f= fopen( vizquery_output_filename, "r" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR: Cannot open %s for reading\n", vizquery_output_filename );
  return 1;
 }
 while ( NULL != fgets( string, 1024, f ) ) {
  if ( string[0] == '#' )
   continue;

  if ( string[0] == '\n' )
   continue;

  epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  sscanf_return_code= sscanf( string, "%lf %lf %lf %lf %lf %lf %lf %lf %lf", &measured_ra, &measured_dec, &distance, &catalog_ra, &catalog_dec, &catalog_mag, &epoch, &pmRA, &pmDE );
  if ( 6 > sscanf_return_code ) {
   continue;
  }
  if ( 9 > sscanf_return_code ) {
   epoch= pmRA= e_pmRA= pmDE= e_pmDE= 0.0;
  }

  cos_delta= cos( catalog_dec * M_PI / 180.0 );

  ///////////////// Account for proper motion /////////////////
  catalog_ra_original= catalog_ra;
  catalog_dec_original= catalog_dec;
  // assuming the epoch is a Julian Year https://en.wikipedia.org/wiki/Epoch_(astronomy)#Julian_years_and_J2000
  // assuming observing_epoch_jd is the same for all stars!
  observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
  dt= observing_epoch_jy - epoch;
  // https://vizier.cds.unistra.fr/viz-bin/VizieR?-source=I/340
  // pmRA is UCAC/Gaia proper motion in RA*cosDE
  if ( fabs( cos_delta ) > 1e-6 ) {
   catalog_ra= catalog_ra + pmRA / ( 3600000 * cos_delta ) * dt;
  }
  catalog_dec= catalog_dec + pmDE / 3600000 * dt;
  /////////////////////////////////////////////////////////////

  // Now find which input star that was
  for ( i= 0; i < N; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    continue;
   }
   if ( fabs( stars[i].dec_deg_measured - measured_dec ) < catalog_search_parameters->search_radius_deg ) {
    // Handle RA wrapping near the 0/360 boundary
    ra_diff_rematch= fabs( stars[i].ra_deg_measured - measured_ra );
    if ( ra_diff_rematch > 180.0 ) {
     ra_diff_rematch= 360.0 - ra_diff_rematch;
    }
    if ( ra_diff_rematch * cos_delta < catalog_search_parameters->search_radius_deg ) {
     if ( distance > catalog_search_parameters->search_radius_deg * 3600 ) {
      continue;
     }

#ifdef DEBUGFILES
     fprintf( scan_ucac5_debug_ds9_region, "circle(%f,%f,%lf)\n", measured_ra, measured_dec, 10.0 * 21 / 3600 );
#endif

     // if we are here - this is a match
     stars[i].matched_with_astrometric_catalog= 1;
     stars[i].d_ra= ra_diff_normalized_for_wraparound( catalog_ra, measured_ra );
     stars[i].d_dec= catalog_dec - measured_dec;
     stars[i].catalog_ra= catalog_ra;
     stars[i].catalog_dec= catalog_dec;
     stars[i].catalog_mag= catalog_mag;
     stars[i].catalog_mag_err= 0.0;
     stars[i].catalog_ra_original= catalog_ra_original;
     stars[i].catalog_dec_original= catalog_dec_original;

     //
     stars[i].match_distance_astrometric_catalog_arcsec= distance / 3600;

     // reset photometric info
     stars[i].APASS_B= 0.0;
     stars[i].APASS_B_err= 0.0;
     stars[i].APASS_V= 0.0;
     stars[i].APASS_V_err= 0.0;
     stars[i].APASS_r= 0.0;
     stars[i].APASS_r_err= 0.0;
     stars[i].APASS_i= 0.0;
     stars[i].APASS_i_err= 0.0;
     stars[i].Rc_computed_from_APASS_ri= 0.0;
     stars[i].Rc_computed_from_APASS_ri_err= 0.0;
     stars[i].Rc_computed_from_APASS_ri_err= 0.0;
     stars[i].Ic_computed_from_APASS_ri= 0.0;
     stars[i].Ic_computed_from_APASS_ri_err= 0.0;
     stars[i].APASS_g= 0.0;
     stars[i].APASS_g_err= 0.0;

     N_stars_matched_with_astrometric_catalog++;
     break; // like if we assume there will be only one match within distance - why not?
    }
   }
  } // for(i=0;i<N;i++)
 }
 fclose( f );
 fprintf( stderr, "Matched %d stars with UCAC5 at %s.\n", N_stars_matched_with_astrometric_catalog, ucac5_servers[server_order[server_idx]] );
 if ( N_stars_matched_with_astrometric_catalog < 5 ) {
  fprintf( stderr, "WARNING: too few stars matched (%d, need at least 5) with UCAC5 at this remote server - will try the next UCAC5 server or VizieR!\n", N_stars_matched_with_astrometric_catalog );
  return 1;
 }

#ifdef DEBUGFILES
 fclose( scan_ucac5_debug_ds9_region );
#endif

 // delete temporary files only on success
 if ( 0 != unlink( vizquery_input_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_input_filename );
 if ( 0 != unlink( vizquery_output_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_output_filename );

 return 0;
}

// 1 if the zone files of a local UCAC5 copy can be opened
static int ucac5_local_copy_is_present( void ) {
 FILE *f= fopen( "lib/catalogs/ucac5/z001", "rb" );
 if ( NULL == f ) {
  return 0;
 }
 fclose( f );
 return 1;
}

// The longest line of a tab-separated VizieR reply that select_columns_from_vizier_tsv_reply()
// reads (a UCAC5 row with all columns is about 230 characters long), the most columns in a line
// and the most columns it can select
#define VIZIER_TSV_LINE_LENGTH 4096
#define VIZIER_TSV_MAX_FIELDS 256
#define VIZIER_TSV_MAX_SELECTED_COLUMNS 32

// vizier.idia.ac.za, the VizieR mirror that kept serving UCAC5 while CDS was down in November
// 2026, fails UCAC5 queries that name some of the columns with -out=...: on 2026-11-12 the
// eight-column query this solver used to send got rows holding only the target positions, and
// so did most other column lists tried (the VOTable form says '(pipe) Request has been
// interrupted'), while a query for all columns always worked. So search_UCAC5_with_vizquery()
// asks for all columns, as tab-separated values so that the columns can be found by name and
// empty values keep their place, and this function writes the columns read_UCAC5_from_vizquery()
// reads, in its order, as a table separated by spaces. The names are taken from the header line,
// which VizieR repeats for each target of a list query that has a match. A row with an empty
// value in one of the first n_required_columns columns is skipped; a row with an empty value in
// one of the other columns is written with the required columns only (read_UCAC5_from_vizquery()
// then applies no proper motion). A last line without a newline is the cut-off end of an
// incomplete reply and is ignored. Returns the number of rows written (0 when VizieR found no
// star near any target), or -1 if the reply cannot be read, is empty, is not a VizieR table
// (an error page) or has no header line with all the required columns.
static int select_columns_from_vizier_tsv_reply( const char *tsv_filename, const char *output_filename, const char **column_names, int n_columns, int n_required_columns ) {
 FILE *tsv_file;
 FILE *output_file;
 char line[VIZIER_TSV_LINE_LENGTH];
 char *fields[VIZIER_TSV_MAX_FIELDS];
 int column_index[VIZIER_TSV_MAX_SELECTED_COLUMNS];
 int n_fields;
 int is_header_line;
 int header_is_usable;
 int n_header_lines;
 int n_usable_header_lines;
 const char *missing_column_name;
 int n_rows_written;
 int n_rows_skipped;
 int n_columns_to_write;
 int row_has_required_values;
 int n_lines_read;
 int n_vizier_resource_lines;
 int reply_is_cut_off;
 int i, j;
 int c;
 char *p;
 char *end;

 if ( n_columns < 1 || n_columns > VIZIER_TSV_MAX_SELECTED_COLUMNS || n_required_columns < 1 || n_required_columns > n_columns ) {
  fprintf( stderr, "ERROR in select_columns_from_vizier_tsv_reply(): wrong number of columns\n" );
  return -1;
 }
 tsv_file= fopen( tsv_filename, "r" );
 if ( tsv_file == NULL ) {
  fprintf( stderr, "ERROR in select_columns_from_vizier_tsv_reply(): cannot open %s for reading\n", tsv_filename );
  return -1;
 }
 output_file= fopen( output_filename, "w" );
 if ( output_file == NULL ) {
  fprintf( stderr, "ERROR in select_columns_from_vizier_tsv_reply(): cannot open %s for writing\n", output_filename );
  fclose( tsv_file );
  return -1;
 }
 header_is_usable= 0;
 n_header_lines= 0;
 n_usable_header_lines= 0;
 missing_column_name= NULL;
 n_rows_written= 0;
 n_rows_skipped= 0;
 n_lines_read= 0;
 n_vizier_resource_lines= 0;
 reply_is_cut_off= 0;
 while ( NULL != fgets( line, VIZIER_TSV_LINE_LENGTH, tsv_file ) ) {
  n_lines_read++;
  // A line without its newline either does not fit in the buffer, which no expected line does,
  // or is the cut-off end of an incomplete reply (a complete reply ends with a newline): drop it
  if ( NULL == strchr( line, '\n' ) ) {
   if ( 0 == feof( tsv_file ) ) {
    c= fgetc( tsv_file );
    while ( c != EOF && c != '\n' ) {
     c= fgetc( tsv_file );
    }
   } else {
    reply_is_cut_off= 1;
   }
   continue;
  }
  line[strcspn( line, "\r\n" )]= '\0';
  // Comments and empty lines. VizieR describes each table (in a list query, the table of each
  // target) in comment lines starting with '#RESOURCE=', also when it found nothing.
  if ( line[0] == '#' ) {
   if ( 0 == strncmp( line, "#RESOURCE=", 10 ) ) {
    n_vizier_resource_lines++;
   }
   continue;
  }
  if ( line[0] == '\0' ) {
   continue;
  }
  // Split the line at the tabs and trim the spaces that pad the values. The target position
  // in the '_1' column keeps the space between its RA and Dec.
  n_fields= 0;
  fields[n_fields]= line;
  n_fields++;
  for ( p= line; *p != '\0'; p++ ) {
   if ( *p == '\t' ) {
    *p= '\0';
    if ( n_fields < VIZIER_TSV_MAX_FIELDS ) {
     fields[n_fields]= p + 1;
     n_fields++;
    }
   }
  }
  for ( i= 0; i < n_fields; i++ ) {
   while ( *fields[i] == ' ' ) {
    fields[i]++;
   }
   end= fields[i] + strlen( fields[i] );
   while ( end > fields[i] && *( end - 1 ) == ' ' ) {
    end--;
   }
   *end= '\0';
  }
  // A header line names the first requested column ('_1', the target)
  is_header_line= 0;
  for ( i= 0; i < n_fields; i++ ) {
   if ( 0 == strcmp( fields[i], column_names[0] ) ) {
    is_header_line= 1;
    break;
   }
  }
  if ( is_header_line == 1 ) {
   n_header_lines++;
   header_is_usable= 1;
   for ( j= 0; j < n_columns; j++ ) {
    column_index[j]= -1;
    for ( i= 0; i < n_fields; i++ ) {
     if ( 0 == strcmp( fields[i], column_names[j] ) ) {
      column_index[j]= i;
      break;
     }
    }
    if ( column_index[j] < 0 && j < n_required_columns ) {
     header_is_usable= 0;
     missing_column_name= column_names[j];
    }
   }
   if ( header_is_usable == 1 ) {
    n_usable_header_lines++;
   }
   continue;
  }
  // A data row follows a usable header line and starts with the target position; the units
  // line and the line of dashes under the header do not
  if ( header_is_usable == 0 ) {
   continue;
  }
  if ( column_index[0] >= n_fields || 0 == isdigit( (unsigned char)fields[column_index[0]][0] ) ) {
   continue;
  }
  row_has_required_values= 1;
  for ( j= 0; j < n_required_columns; j++ ) {
   if ( column_index[j] >= n_fields || fields[column_index[j]][0] == '\0' ) {
    row_has_required_values= 0;
    break;
   }
  }
  if ( row_has_required_values == 0 ) {
   n_rows_skipped++;
   continue;
  }
  n_columns_to_write= n_columns;
  for ( j= n_required_columns; j < n_columns; j++ ) {
   if ( column_index[j] < 0 || column_index[j] >= n_fields || fields[column_index[j]][0] == '\0' ) {
    n_columns_to_write= n_required_columns;
    break;
   }
  }
  for ( j= 0; j < n_columns_to_write; j++ ) {
   if ( j > 0 ) {
    fputc( ' ', output_file );
   }
   fputs( fields[column_index[j]], output_file );
  }
  fputc( '\n', output_file );
  n_rows_written++;
 }
 fclose( tsv_file );
 fclose( output_file );
 if ( reply_is_cut_off == 1 ) {
  fprintf( stderr, "WARNING: the VizieR reply %s ends with an incomplete line (was the reply cut off?) - ignoring that line\n", tsv_filename );
 }
 if ( n_usable_header_lines == 0 ) {
  if ( n_header_lines > 0 ) {
   fprintf( stderr, "ERROR in select_columns_from_vizier_tsv_reply(): the column '%s' is not in the VizieR reply %s\n", missing_column_name, tsv_filename );
   return -1;
  }
  // A table header comes only with a target that has a match
  if ( n_vizier_resource_lines > 0 ) {
   fprintf( stderr, "VizieR found no catalog star near any of the targets (%s)\n", tsv_filename );
   return 0;
  }
  if ( n_lines_read == 0 ) {
   fprintf( stderr, "ERROR in select_columns_from_vizier_tsv_reply(): the VizieR reply %s is empty (a connection problem?)\n", tsv_filename );
  } else {
   fprintf( stderr, "ERROR in select_columns_from_vizier_tsv_reply(): %s is not a VizieR table (an error page?)\n", tsv_filename );
  }
  return -1;
 }
 if ( n_rows_skipped > 0 ) {
  fprintf( stderr, "WARNING: skipped %d rows with empty values in the VizieR reply %s\n", n_rows_skipped, tsv_filename );
 }
 return n_rows_written;
}

int search_UCAC5_with_vizquery( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {
 char command[BASE_COMMAND_LENGTH];
 FILE *vizquery_input;
 int i;
 int pid= getpid();
 char vizquery_input_filename[FILENAME_LENGTH];
 char vizquery_tsv_filename[FILENAME_LENGTH];
 char vizquery_output_filename[FILENAME_LENGTH];
 int vizquery_run_success;
 int search_stars_counter;
 int zero_radec_counter;
 int n_vizier_rows;
 // The columns read_UCAC5_from_vizquery() reads, in its order: the target position, the
 // distance to it, the catalog position and magnitude are required, the epoch and proper
 // motion are optional
 const char *ucac5_vizier_reply_columns[10]= { "_1", "_r", "RAJ2000", "DEJ2000", "f.mag", "EPucac", "pmRA", "e_pmRA", "pmDE", "e_pmDE" };

 char path_to_vast_string[VAST_PATH_MAX];
 get_path_to_vast( path_to_vast_string );

 // Try the local copy of UCAC5
 fprintf( stderr, "UCAC5 search strategy: trying local copy first\n" );
 if ( 0 == search_UCAC5_localcopy( stars, N, catalog_search_parameters ) ) {
  fprintf( stderr, "The local UCAC5 search seems to be a success\n" );
  return 0;
 } else {
  fprintf( stderr, "The local UCAC5 search failed. Trying remote UCAC5 servers (scan/vast/tau)\n" );
 }

 // Try the copy of UCAC5 at scan
 ucac5_remote_server_answered= 0;
 if ( 0 == search_UCAC5_at_scan( stars, N, catalog_search_parameters ) ) {
  fprintf( stderr, "The remote UCAC5 server search seems to be a success\n" );
  return 0;
 }

 // VizieR is only the last resort for when we have no UCAC5 of our own to ask. If a
 // local copy exists or one of our UCAC5 servers answered, the failure is not caused by
 // an unavailable catalog, VizieR would serve the same stars, and CDS has been
 // unreliable (2026-11): do not query it.
 if ( ucac5_local_copy_is_present() ) {
  fprintf( stderr, "The remote UCAC5 server search failed too. Not querying VizieR for UCAC5: a local copy of UCAC5 is present\n" );
  return 1;
 }
 if ( ucac5_remote_server_answered ) {
  fprintf( stderr, "The remote UCAC5 server search failed. Not querying VizieR for UCAC5: one of our UCAC5 servers answered\n" );
  return 1;
 }
 fprintf( stderr, "No local copy of UCAC5 and none of our UCAC5 servers answered. Trying VizieR as last resort\n" );

 // Initialize the allocated memory to null characters
 memset( vizquery_input_filename, '\0', FILENAME_LENGTH );
 memset( vizquery_tsv_filename, '\0', FILENAME_LENGTH );
 memset( vizquery_output_filename, '\0', FILENAME_LENGTH );
 snprintf( vizquery_input_filename, FILENAME_LENGTH - 1, "vizquery_%d.input", pid );
 snprintf( vizquery_tsv_filename, FILENAME_LENGTH - 1, "vizquery_%d.tsv", pid );
 snprintf( vizquery_output_filename, FILENAME_LENGTH - 1, "vizquery_%d.output", pid );
 vizquery_input= fopen( vizquery_input_filename, "w" );
 search_stars_counter= 0;
 zero_radec_counter= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 ) {
   // check for a specific problem
   if ( stars[i].ra_deg_measured == 0.0 && stars[i].dec_deg_measured == 0.0 ) {
    zero_radec_counter++;
    if ( zero_radec_counter > 10 ) {
     fprintf( stderr, "ERROR in search_UCAC5_with_vizquery(): too many input positions are '0.000000 0.000000'\nWe cannot go to VizieR with that!\n" );
     exit( EXIT_FAILURE ); // terminate everything
    }
   }
   //
   fprintf( vizquery_input, "%lf %lf\n", stars[i].ra_deg_measured, stars[i].dec_deg_measured );
   search_stars_counter++;
   if ( search_stars_counter == MAX_STARS_IN_VIZQUERY ) {
    break;
   }
  }
 }
 fclose( vizquery_input );

 if ( search_stars_counter < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR in search_UCAC5_with_vizquery(): only %d stars are in the vizquery input list - that's too few!\n", search_stars_counter );
  return 1;
 }

 // Print search stat
 fprintf( stderr, "Searchig VizieR for %d good reference stars...\n", search_stars_counter );

 // Astrometric catalog search
 fprintf( stderr, "Searchig UCAC5 via VizieR (mirror will be selected by lib/choose_vizier_mirror.sh UCAC5)...\n" );
 // yes, sorting in magnitude works
 // sprintf( command, "export PATH=\"$PATH:%slib/bin\"; $(%slib/find_timeout_command.sh) %.0lf %slib/vizquery -site=%s -mime=text -source=UCAC5 -out.max=1 -out.add=_1 -out.add=_r -out.form=mini -out=RAJ2000,DEJ2000,f.mag,EPucac,pmRA,e_pmRA,pmDE,e_pmDE f.mag=%.1lf..%.1lf -sort=f.mag -c.rs=%.1lf -list=%s > %s", path_to_vast_string, path_to_vast_string, (double)VIZIER_TIMEOUT_SEC, path_to_vast_string, VIZIER_SITE, catalog_search_parameters->brightest_mag, catalog_search_parameters->faintest_mag, catalog_search_parameters->search_radius_deg * 3600, vizquery_input_filename, vizquery_output_filename );
 // The mirror is chosen by a UCAC5 test query: the default test asks for Gaia DR2, which
 // vizier.idia.ac.za does not serve, so while CDS was down (November 2026) it pointed this query
 // at CDS although IDIA serves UCAC5. All columns are asked for, as tab-separated values, because
 // IDIA fails most UCAC5 queries that name some of them, this solver's old eight-column query
 // among them (see select_columns_from_vizier_tsv_reply()).
 sprintf( command, "export BEST_VIZIER_MIRROR=$(%slib/choose_vizier_mirror.sh UCAC5); echo $BEST_VIZIER_MIRROR; export PATH=\"$PATH:%slib/bin\"; $(%slib/find_timeout_command.sh) %.0lf %slib/vizquery -site=$BEST_VIZIER_MIRROR -mime=tsv -source=UCAC5 -out.max=1 -out.add=_1 -out.add=_r -out.all f.mag=%.1lf..%.1lf -sort=f.mag -c.rs=%.1lf -list=%s > %s", path_to_vast_string, path_to_vast_string, path_to_vast_string, (double)VIZIER_TIMEOUT_SEC, path_to_vast_string, catalog_search_parameters->brightest_mag, catalog_search_parameters->faintest_mag, catalog_search_parameters->search_radius_deg * 3600, vizquery_input_filename, vizquery_tsv_filename );

 fprintf( stderr, "%s\n", command );
 vizquery_run_success= system( command );
 if ( vizquery_run_success == 124 ) {
  fprintf( stderr, "ERROR: the script lib/vizquery has timed out :(\n" );
 }
 if ( vizquery_run_success != 0 ) {
  fprintf( stderr, "WARNING: some problem running lib/vizquery script. Is this an internet connection problem? Retrying...\n" );
  sleep( 10 );
  fprintf( stderr, "%s\n", command );
  vizquery_run_success= system( command );
  if ( vizquery_run_success == 124 ) {
   fprintf( stderr, "ERROR: the script lib/vizquery has timed out :(\n" );
  }
  if ( vizquery_run_success != 0 ) {
   fprintf( stderr, "WARNING: some problem running lib/vizquery script. Is this an internet connection problem? Retrying...\n" );
   sleep( 10 );
   fprintf( stderr, "%s\n", command );
   vizquery_run_success= system( command );
   if ( vizquery_run_success == 124 ) {
    fprintf( stderr, "ERROR: the script lib/vizquery has timed out :(\n" );
    exit( EXIT_FAILURE );
   }
   if ( vizquery_run_success != 0 ) {
    fprintf( stderr, "ERROR: problem running lib/vizquery script :(\n" );
    exit( EXIT_FAILURE );
   }
  }
 }

 n_vizier_rows= select_columns_from_vizier_tsv_reply( vizquery_tsv_filename, vizquery_output_filename, ucac5_vizier_reply_columns, 10, 5 );
 if ( n_vizier_rows < 0 ) {
  fprintf( stderr, "Problem getting UCAC5 data from VizieR. :(\n" );
  return 1;
 }
 fprintf( stderr, "Got %d UCAC5 stars from VizieR\n", n_vizier_rows );

 if ( 0 != read_UCAC5_from_vizquery( stars, N, vizquery_output_filename, catalog_search_parameters ) ) {
  fprintf( stderr, "Problem getting UCAC5 data from VizieR. :(\n" );
  return 1;
 }

 // delete temporary files only on success
 // if ( vizquery_run_success == 0 ) {
 if ( 0 != unlink( vizquery_input_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_input_filename );
 if ( 0 != unlink( vizquery_tsv_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_tsv_filename );
 if ( 0 != unlink( vizquery_output_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_output_filename );
 //}

 return 0;
}

int search_PANSTARRS1_with_vizquery( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {
 int backoff_retry_count= 0;
 int backoff_wait_time_sec= 1;

 char command[BASE_COMMAND_LENGTH];
 FILE *vizquery_input;
 int i;
 int pid= getpid();
 char vizquery_input_filename[FILENAME_LENGTH];
 char vizquery_output_filename[FILENAME_LENGTH];
 int vizquery_run_success;
 int search_stars_counter;

 char path_to_vast_string[VAST_PATH_MAX];
 get_path_to_vast( path_to_vast_string );

 // Initialize the allocated memory to null characters
 memset( vizquery_input_filename, '\0', FILENAME_LENGTH );
 memset( vizquery_output_filename, '\0', FILENAME_LENGTH );
 snprintf( vizquery_input_filename, FILENAME_LENGTH - 1, "vizquery_%d.input", pid );
 snprintf( vizquery_output_filename, FILENAME_LENGTH - 1, "vizquery_%d.output", pid );
 vizquery_input= fopen( vizquery_input_filename, "w" );
 search_stars_counter= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 && stars[i].matched_with_astrometric_catalog == 1 ) {
   // fprintf(vizquery_input,"%lf %lf\n",stars[i].ra_deg_measured,stars[i].dec_deg_measured);
   // fprintf(vizquery_input,"%lf %lf\n",stars[i].catalog_ra,stars[i].catalog_dec);
   //  The reference catalog epoch is expected to be closer to PANSTARRS1 epoch than some of the images we are going to process
   fprintf( vizquery_input, "%lf %lf\n", stars[i].catalog_ra_original, stars[i].catalog_dec_original );
   search_stars_counter++;
   // fprintf(stderr,"DEBUG  %lf %lf\n",stars[i].ra_deg_measured,stars[i].dec_deg_measured);
   if ( search_stars_counter == MAX_STARS_IN_VIZQUERY ) {
    break;
   }
  }
 }
 fclose( vizquery_input );

 if ( search_stars_counter < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR in search_PANSTARRS1_with_vizquery(): only %d stars are in the vizquery input list - that's too few!\n", search_stars_counter );
  return 1;
 }

 // Print search stat
 fprintf( stderr, "Searchig VizieR for %d good reference stars...\n", search_stars_counter );

 // Photometric catalog search
 fprintf( stderr, "Searchig PANSTARRS1...\n" );
 // sprintf( command, "export PATH=\"$PATH:%slib/bin\"; $(%slib/find_timeout_command.sh) %.0lf %slib/vizquery -site=%s -mime=text -source=PS1 -out.max=1 -out.add=_1 -out.add=_r -out.form=mini -out=RAJ2000,DEJ2000,gmag,e_gmag,rmag,e_rmag,imag,e_imag rmag=%.1lf..%.1lf -sort=rmag -c.rs=%.1lf -list=%s > %s", path_to_vast_string, path_to_vast_string, (double)VIZIER_TIMEOUT_SEC, path_to_vast_string, VIZIER_SITE, catalog_search_parameters->brightest_mag, catalog_search_parameters->faintest_mag, catalog_search_parameters->search_radius_deg * 3600, vizquery_input_filename, vizquery_output_filename );
 sprintf( command, "export BEST_VIZIER_MIRROR=%s; echo $BEST_VIZIER_MIRROR; export PATH=\"$PATH:%slib/bin\"; $(%slib/find_timeout_command.sh) %.0lf %slib/vizquery -site=$BEST_VIZIER_MIRROR -mime=text -source=PS1 -out.max=1 -out.add=_1 -out.add=_r -out.form=mini -out=RAJ2000,DEJ2000,gmag,e_gmag,rmag,e_rmag,imag,e_imag rmag=%.1lf..%.1lf -sort=rmag -c.rs=%.1lf -list=%s > %s", VIZIER_SITE, path_to_vast_string, path_to_vast_string, (double)VIZIER_TIMEOUT_SEC, path_to_vast_string, catalog_search_parameters->brightest_mag, catalog_search_parameters->faintest_mag, catalog_search_parameters->search_radius_deg * 3600, vizquery_input_filename, vizquery_output_filename );

 fprintf( stderr, "%s\n", command );
 vizquery_run_success= system( command );
 // Actually vizquery may return 0 on failure, it's the timeout that may return non-zero (while we may still have plenty of good data lines)
 if ( vizquery_run_success != 0 ) {
  fprintf( stderr, "WARNING: it looks like there was a timeout while running lib/vizquery script.\n" );
 }

 vizquery_run_success= read_PANSTARRS1_from_vizquery( stars, N, vizquery_output_filename, catalog_search_parameters );
 // If the output of vizquery looks bad or empty or whatever - this is when we retry
 // read_PANSTARRS1_from_vizquery returns 2 if the VizieR interaction was a success, but there are just too few stars
 while ( 0 != vizquery_run_success && 2 != vizquery_run_success && backoff_retry_count < 3 ) {
  backoff_retry_count= backoff_retry_count + 1;
  backoff_wait_time_sec= backoff_wait_time_sec * 2;
  fprintf( stderr, "WARNING: some problem reading the vizquery output for Pan-STARRS1. Is this an internet connection problem? Retrying in %d sec...\n", backoff_wait_time_sec );
  sleep( backoff_wait_time_sec );
  fprintf( stderr, "%s\n", command );
  vizquery_run_success= system( command );
  if ( vizquery_run_success != 0 ) {
   fprintf( stderr, "WARNING: it looks like there was a timeout while running lib/vizquery script. (retry %d)\n", backoff_retry_count );
  }
  vizquery_run_success= read_PANSTARRS1_from_vizquery( stars, N, vizquery_output_filename, catalog_search_parameters );
  if ( vizquery_run_success != 0 ) {
   fprintf( stderr, "WARNING: failed to get Pan-STARRS1 data with lib/vizquery script :(\n" );
  }
 }

 if ( vizquery_run_success == 0 ) {
  // the same minimum number of matches as in read_PANSTARRS1_from_vizquery()
  if ( reject_photometric_catalog_position_outliers( stars, N, "Pan-STARRS1" ) < 5 ) {
   fprintf( stderr, "ERROR: too few Pan-STARRS1 matches are left after the positional cut\n" );
   reset_photometric_catalog_matches( stars, N );
   vizquery_run_success= 2;
  }
 }

 // delete temporary files only on success
 // if ( vizquery_run_success == 0 ) {
 if ( 0 != unlink( vizquery_input_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_input_filename );
 if ( 0 != unlink( vizquery_output_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_output_filename );
 //}

 return vizquery_run_success;
}

// Photometric field catalogs. lib/photometric_field_catalog.sh fetches the stars of a
// photometric catalog around all good reference stars (a few cones that cover the field)
// and the functions below match them to the reference stars. This replaced one remote
// search around each reference star (a list or upload query), which the remote services
// cannot finish in time for hundreds of positions, so that it was limited to the
// MAX_STARS_IN_LOCAL_CAT_QUERY brightest reference stars; the field catalogs have no limit.
#define PHOTOMETRIC_FIELD_CATALOG_APASS 0
#define PHOTOMETRIC_FIELD_CATALOG_GAIA 1
// A row of the table: id ra dec pmra pmdec ref_mag in_phot c_star variable, then the
// magnitude, its error and the flag of each band, the bands in this order
#define FIELD_CATALOG_N_BANDS 7
#define FIELD_CATALOG_BAND_B 0
#define FIELD_CATALOG_BAND_V 1
#define FIELD_CATALOG_BAND_RC 2
#define FIELD_CATALOG_BAND_IC 3
#define FIELD_CATALOG_BAND_SLOAN_G 4
#define FIELD_CATALOG_BAND_SLOAN_R 5
#define FIELD_CATALOG_BAND_SLOAN_I 6
#define FIELD_CATALOG_N_NUMBERS_IN_ROW ( 8 + 3 * FIELD_CATALOG_N_BANDS )
#define FIELD_CATALOG_MAX_ID_LENGTH 23

struct field_catalog_star {
 double ra;      // degrees, at the epoch given in the table header (moved to the epoch of the image after reading)
 double dec;     // degrees
 double pmra;    // mas/yr, including cos(Dec); 0 if unknown
 double pmdec;   // mas/yr; 0 if unknown
 double ref_mag; // the magnitude the catalog stars are selected on: APASS V, Gaia G
 double c_star;  // Gaia: corrected BP/RP flux excess factor; APASS: 0
 double mag[FIELD_CATALOG_N_BANDS];     // 0.0 - no magnitude in this band
 double mag_err[FIELD_CATALOG_N_BANDS]; //
 int in_phot;                           // Gaia: 0 - no synthetic photometry; APASS: 1
 int variable;                          // Gaia: 1 - phot_variable_flag is VARIABLE
 char id[FIELD_CATALOG_MAX_ID_LENGTH + 1];
};

static int compare_field_catalog_star_on_dec( const void *a1, const void *a2 ) {
 const struct field_catalog_star *s1= (const struct field_catalog_star *)a1;
 const struct field_catalog_star *s2= (const struct field_catalog_star *)a2;
 if ( s1->dec < s2->dec ) {
  return -1;
 }
 if ( s1->dec > s2->dec ) {
  return 1;
 }
 return 0;
}

// Returns 1 if catalog star a is brighter than b. Of two equally bright stars the one with
// the smaller identifier counts as brighter, so that the choice does not depend on the order
// of the rows (it differs between the providers). The identifiers are digit strings.
static int field_catalog_star_is_brighter( const struct field_catalog_star *a, const struct field_catalog_star *b ) {
 size_t length_a, length_b;
 if ( a->ref_mag != b->ref_mag ) {
  return ( a->ref_mag < b->ref_mag ) ? 1 : 0;
 }
 length_a= strlen( a->id );
 length_b= strlen( b->id );
 if ( length_a != length_b ) {
  return ( length_a < length_b ) ? 1 : 0;
 }
 return ( strcmp( a->id, b->id ) < 0 ) ? 1 : 0;
}

// Convert a whole word into a finite number. Returns 0 on success.
static int parse_field_catalog_number( const char *word, double *value ) {
 char *endptr;
 double x;
 if ( NULL == word || '\0' == word[0] ) {
  return 1;
 }
 x= strtod( word, &endptr );
 if ( endptr == word || '\0' != *endptr ) {
  return 1;
 }
 // this also rejects NaN and infinity
 if ( !( x > -1.0e30 && x < 1.0e30 ) ) {
  return 1;
 }
 *value= x;
 return 0;
}

// Read a table written by lib/photometric_field_catalog.sh. Returns 0 and the stars, to be
// freed by the caller, only if the table is complete (the number of rows given in its header)
// and every row is valid; returns 1 otherwise.
static int read_photometric_field_catalog( const char *filename, int catalog_type, struct field_catalog_star **catalog_out, int *n_catalog_out, char *provider, size_t provider_size, double *epoch_jy ) {
 FILE *f;
 char line[4096];
 char key[64];
 char value[64];
 char *word;
 struct field_catalog_star *catalog= NULL;
 struct field_catalog_star *grown;
 double numbers[FIELD_CATALOG_N_NUMBERS_IN_ROW];
 size_t id_length;
 int allocated= 0;
 int n= 0;
 int expected_rows= -1;
 int format_ok= 0;
 int catalog_ok= 0;
 int epoch_ok= 0;
 int valid= 1;
 int n_numbers, b;

 *catalog_out= NULL;
 *n_catalog_out= 0;
 provider[0]= '\0';
 *epoch_jy= 0.0;
 f= fopen( filename, "r" );
 if ( NULL == f ) {
  return 1;
 }
 while ( NULL != fgets( line, sizeof( line ), f ) ) {
  if ( NULL == strchr( line, '\n' ) && 0 == feof( f ) ) {
   // a line longer than the buffer
   valid= 0;
   break;
  }
  if ( '#' == line[0] ) {
   key[0]= value[0]= '\0';
   if ( 2 != sscanf( line, "# %63s %63s", key, value ) ) {
    continue;
   }
   if ( 0 == strcmp( key, "vast_field_catalog" ) ) {
    format_ok= ( 0 == strcmp( value, "1" ) ) ? 1 : 0;
   } else if ( 0 == strcmp( key, "catalog" ) ) {
    catalog_ok= ( 0 == strcmp( value, ( catalog_type == PHOTOMETRIC_FIELD_CATALOG_GAIA ) ? "gaia" : "apass" ) ) ? 1 : 0;
   } else if ( 0 == strcmp( key, "provider" ) ) {
    strncpy( provider, value, provider_size - 1 );
    provider[provider_size - 1]= '\0';
   } else if ( 0 == strcmp( key, "epoch" ) ) {
    epoch_ok= ( 0 == parse_field_catalog_number( value, epoch_jy ) ) ? 1 : 0;
   } else if ( 0 == strcmp( key, "rows" ) ) {
    expected_rows= atoi( value );
   }
   continue;
  }
  word= strtok( line, " \t\r\n" );
  if ( NULL == word ) {
   // an empty line
   continue;
  }
  id_length= strlen( word );
  if ( id_length > FIELD_CATALOG_MAX_ID_LENGTH || strspn( word, "0123456789" ) != id_length ) {
   valid= 0;
   break;
  }
  if ( n == allocated ) {
   allocated= ( 0 == allocated ) ? 4096 : 2 * allocated;
   grown= (struct field_catalog_star *)realloc( catalog, allocated * sizeof( struct field_catalog_star ) );
   if ( NULL == grown ) {
    fprintf( stderr, "ERROR allocating memory for the photometric field catalog\n" );
    valid= 0;
    break;
   }
   catalog= grown;
  }
  memset( &catalog[n], 0, sizeof( struct field_catalog_star ) );
  strncpy( catalog[n].id, word, FIELD_CATALOG_MAX_ID_LENGTH );
  catalog[n].id[FIELD_CATALOG_MAX_ID_LENGTH]= '\0';
  n_numbers= 0;
  while ( NULL != ( word= strtok( NULL, " \t\r\n" ) ) ) {
   if ( FIELD_CATALOG_N_NUMBERS_IN_ROW == n_numbers || 0 != parse_field_catalog_number( word, &numbers[n_numbers] ) ) {
    valid= 0;
    break;
   }
   n_numbers++;
  }
  if ( 0 == valid || FIELD_CATALOG_N_NUMBERS_IN_ROW != n_numbers ) {
   valid= 0;
   break;
  }
  if ( numbers[0] < 0.0 || numbers[0] > 360.0 || numbers[1] < -90.0 || numbers[1] > 90.0 ) {
   valid= 0;
   break;
  }
  catalog[n].ra= numbers[0];
  catalog[n].dec= numbers[1];
  catalog[n].pmra= numbers[2];
  catalog[n].pmdec= numbers[3];
  catalog[n].ref_mag= numbers[4];
  catalog[n].in_phot= ( 0.0 != numbers[5] ) ? 1 : 0;
  catalog[n].c_star= numbers[6];
  catalog[n].variable= ( 0.0 != numbers[7] ) ? 1 : 0;
  for ( b= 0; b < FIELD_CATALOG_N_BANDS; b++ ) {
   catalog[n].mag[b]= numbers[8 + 3 * b];
   catalog[n].mag_err[b]= numbers[9 + 3 * b];
   if ( catalog[n].mag_err[b] < 0.0 ) {
    valid= 0;
   }
  }
  if ( 0 == valid ) {
   break;
  }
  n++;
 }
 if ( 0 != ferror( f ) ) {
  valid= 0;
 }
 fclose( f );
 if ( 0 == valid || 0 == format_ok || 0 == catalog_ok || 0 == epoch_ok || expected_rows != n ) {
  free( catalog );
  return 1;
 }
 *catalog_out= catalog;
 *n_catalog_out= n;
 return 0;
}

static double gaia_synthetic_mag_err( const struct field_catalog_star *gaia_star, int band ) {
 if ( 0.0 == gaia_star->mag[band] ) {
  return 0.0;
 }
 return MAX( gaia_star->mag_err[band], GAIA_SYNTHETIC_PHOTOMETRY_MIN_MAG_ERR );
}

// Gaia DR3 synthetic photometry: Johnson B and V, Cousins R and I, SDSS g, r and i. Every band
// is used on its own: 0.0 where Gaia has no magnitude in that band (B is missing for about 12
// percent of the stars). The Cousins magnitudes go into the columns that otherwise hold the
// Rc and Ic computed from APASS r' and i'; SDSS g, r and i take the place of APASS g', r', i'.
static void set_gaia_synthetic_photometry( struct detected_star *star, const struct field_catalog_star *gaia_star ) {
 star->APASS_B= gaia_star->mag[FIELD_CATALOG_BAND_B];
 star->APASS_B_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_B );
 star->APASS_V= gaia_star->mag[FIELD_CATALOG_BAND_V];
 star->APASS_V_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_V );
 star->Rc_computed_from_APASS_ri= gaia_star->mag[FIELD_CATALOG_BAND_RC];
 star->Rc_computed_from_APASS_ri_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_RC );
 star->Ic_computed_from_APASS_ri= gaia_star->mag[FIELD_CATALOG_BAND_IC];
 star->Ic_computed_from_APASS_ri_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_IC );
 star->APASS_g= gaia_star->mag[FIELD_CATALOG_BAND_SLOAN_G];
 star->APASS_g_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_SLOAN_G );
 star->APASS_r= gaia_star->mag[FIELD_CATALOG_BAND_SLOAN_R];
 star->APASS_r_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_SLOAN_R );
 star->APASS_i= gaia_star->mag[FIELD_CATALOG_BAND_SLOAN_I];
 star->APASS_i_err= gaia_synthetic_mag_err( gaia_star, FIELD_CATALOG_BAND_SLOAN_I );
}

// Match the catalog (sorted by Dec) to the good reference stars. As the list queries did,
// take the brightest catalog star within the search radius that is inside the magnitude
// range: the image star is often a blend of several catalog stars, of which the brightest
// dominates, and the astrometry of an image may be poor. If that star has no usable
// photometry, the reference star gets none: a fainter neighbour does not stand in for it.
// APASS needs B, V, r' and i' (g' may be missing); a Gaia star needs synthetic photometry,
// |c_star| <= GAIA_SYNTHETIC_PHOTOMETRY_MAX_ABS_C_STAR and no VARIABLE flag.
// APASS is searched around the reference catalog positions at the catalog epoch (as the
// list queries were), Gaia around the reference catalog positions at the epoch of the image,
// as the Gaia positions are moved there before.
// Returns the number of matched reference stars.
static int match_photometric_field_catalog( struct detected_star *stars, int N, const struct field_catalog_star *catalog, int n_catalog, int catalog_type, struct str_catalog_search_parameters *catalog_search_parameters, int *n_searched, int *n_without_photometry ) {
 const struct field_catalog_star *candidate;
 struct apass_photometry photometry;
 double center_ra, center_dec, radius_deg;
 int i, k, low, high, middle, best;
 int n_matched= 0;

 radius_deg= catalog_search_parameters->search_radius_deg;
 ( *n_searched )= 0;
 ( *n_without_photometry )= 0;
 for ( i= 0; i < N; i++ ) {
  if ( 1 != stars[i].good_star || 1 != stars[i].matched_with_astrometric_catalog ) {
   continue;
  }
  ( *n_searched )++;
  if ( PHOTOMETRIC_FIELD_CATALOG_GAIA == catalog_type ) {
   center_ra= stars[i].catalog_ra;
   center_dec= stars[i].catalog_dec;
  } else {
   center_ra= stars[i].catalog_ra_original;
   center_dec= stars[i].catalog_dec_original;
  }
  // the first catalog star at Dec >= center_dec - radius_deg
  low= 0;
  high= n_catalog;
  while ( low < high ) {
   middle= low + ( high - low ) / 2;
   if ( catalog[middle].dec < center_dec - radius_deg ) {
    low= middle + 1;
   } else {
    high= middle;
   }
  }
  best= -1;
  for ( k= low; k < n_catalog && catalog[k].dec <= center_dec + radius_deg; k++ ) {
   if ( catalog[k].ref_mag < catalog_search_parameters->brightest_mag || catalog[k].ref_mag > catalog_search_parameters->faintest_mag ) {
    continue;
   }
   if ( compute_distance_on_sphere( center_ra, center_dec, catalog[k].ra, catalog[k].dec ) > radius_deg ) {
    continue;
   }
   if ( best < 0 || 1 == field_catalog_star_is_brighter( &catalog[k], &catalog[best] ) ) {
    best= k;
   }
  }
  if ( best < 0 ) {
   continue;
  }
  candidate= &catalog[best];
  if ( PHOTOMETRIC_FIELD_CATALOG_GAIA == catalog_type ) {
   if ( 1 != candidate->in_phot || 0 != candidate->variable || fabs( candidate->c_star ) > GAIA_SYNTHETIC_PHOTOMETRY_MAX_ABS_C_STAR ) {
    ( *n_without_photometry )++;
    continue;
   }
   set_gaia_synthetic_photometry( &stars[i], candidate );
  } else {
   if ( 0.0 == candidate->mag[FIELD_CATALOG_BAND_B] || 0.0 == candidate->mag[FIELD_CATALOG_BAND_V] || 0.0 == candidate->mag[FIELD_CATALOG_BAND_SLOAN_R] || 0.0 == candidate->mag[FIELD_CATALOG_BAND_SLOAN_I] ) {
    ( *n_without_photometry )++;
    continue;
   }
   photometry.B= candidate->mag[FIELD_CATALOG_BAND_B];
   photometry.B_err= candidate->mag_err[FIELD_CATALOG_BAND_B];
   photometry.V= candidate->mag[FIELD_CATALOG_BAND_V];
   photometry.V_err= candidate->mag_err[FIELD_CATALOG_BAND_V];
   photometry.r= candidate->mag[FIELD_CATALOG_BAND_SLOAN_R];
   photometry.r_err= candidate->mag_err[FIELD_CATALOG_BAND_SLOAN_R];
   photometry.i= candidate->mag[FIELD_CATALOG_BAND_SLOAN_I];
   photometry.i_err= candidate->mag_err[FIELD_CATALOG_BAND_SLOAN_I];
   photometry.g= candidate->mag[FIELD_CATALOG_BAND_SLOAN_G];
   photometry.g_err= candidate->mag_err[FIELD_CATALOG_BAND_SLOAN_G];
   set_apass_photometry( &stars[i], photometry );
  }
  if ( 0 == star_has_photometry( &stars[i] ) ) {
   clear_photometric_catalog_match( &stars[i] );
   ( *n_without_photometry )++;
   continue;
  }
  stars[i].matched_with_photometric_catalog= 1;
  stars[i].has_photometric_catalog_position= 1;
  stars[i].photometric_catalog_ra= candidate->ra;
  stars[i].photometric_catalog_dec= candidate->dec;
  n_matched++;
 }
 return n_matched;
}

// Get the stars of a photometric catalog around the field with lib/photometric_field_catalog.sh
// and match them to the good reference stars (all of them: there is no limit on the number).
// Returns 0 - at least MIN_APASS_MATCHES stars matched after the positional cut;
//         1 - the catalog stars could not be fetched or read (another route may still work);
//         2 - the complete catalog of the field has too few matching stars (no other copy of
//             the same catalog can do better).
static int search_photometric_field_catalog( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters, int catalog_type ) {
 char command[BASE_COMMAND_LENGTH];
 char positions_filename[FILENAME_LENGTH];
 char table_filename[FILENAME_LENGTH];
 char provider[64];
 char path_to_vast_string[VAST_PATH_MAX];
 const char *catalog_name;
 FILE *positions_file;
 struct field_catalog_star *catalog= NULL;
 double table_epoch_jy, observing_epoch_jy, years, cos_dec;
 int n_catalog= 0;
 int i, k, n_positions, n_searched, n_without_photometry, n_matched, n_left;
 int result= 1;
 int pid= getpid();

 catalog_name= ( PHOTOMETRIC_FIELD_CATALOG_GAIA == catalog_type ) ? "Gaia DR3 synthetic photometry" : "APASS DR9";
 get_path_to_vast( path_to_vast_string );
 snprintf( positions_filename, sizeof( positions_filename ), "photometric_field_catalog_%d.positions", pid );
 snprintf( table_filename, sizeof( table_filename ), "photometric_field_catalog_%d.table", pid );

 positions_file= fopen( positions_filename, "w" );
 if ( NULL == positions_file ) {
  fprintf( stderr, "ERROR in search_photometric_field_catalog(): cannot open %s for writing\n", positions_filename );
  return 1;
 }
 n_positions= 0;
 for ( i= 0; i < N; i++ ) {
  if ( 1 == stars[i].good_star && 1 == stars[i].matched_with_astrometric_catalog ) {
   if ( PHOTOMETRIC_FIELD_CATALOG_GAIA == catalog_type ) {
    fprintf( positions_file, "%.8lf %+.8lf\n", stars[i].catalog_ra, stars[i].catalog_dec );
   } else {
    fprintf( positions_file, "%.8lf %+.8lf\n", stars[i].catalog_ra_original, stars[i].catalog_dec_original );
   }
   n_positions++;
  }
 }
 if ( 0 != fclose( positions_file ) ) {
  fprintf( stderr, "ERROR in search_photometric_field_catalog(): cannot write %s\n", positions_filename );
  unlink( positions_filename );
  return 1;
 }
 if ( n_positions < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR in search_photometric_field_catalog(): only %d reference stars are available\n", n_positions );
  unlink( positions_filename );
  return 1;
 }

 fprintf( stderr, "Getting the %s stars around the %d good reference stars...\n", catalog_name, n_positions );
 snprintf( command, sizeof( command ), "\"%slib/photometric_field_catalog.sh\" %s %s %.3lf %.2lf %.2lf %s",
           path_to_vast_string,
           ( PHOTOMETRIC_FIELD_CATALOG_GAIA == catalog_type ) ? "gaia" : "apass",
           positions_filename,
           catalog_search_parameters->search_radius_deg * 3600.0,
           catalog_search_parameters->brightest_mag,
           catalog_search_parameters->faintest_mag,
           table_filename );
 fprintf( stderr, "%s\n", command );
 if ( 0 != system( command ) ) {
  fprintf( stderr, "WARNING: could not get the %s stars around the field\n", catalog_name );
  goto cleanup;
 }
 if ( 0 != read_photometric_field_catalog( table_filename, catalog_type, &catalog, &n_catalog, provider, sizeof( provider ), &table_epoch_jy ) ) {
  fprintf( stderr, "WARNING: the table of %s stars %s is incomplete or not valid\n", catalog_name, table_filename );
  goto cleanup;
 }

 // Move the catalog positions to the epoch of the image (for the stars with a known proper
 // motion, which are the Gaia stars), then sort them by Dec for the search
 observing_epoch_jy= 2000.0 + ( stars[0].observing_epoch_jd - 2451545.0 ) / 365.25;
 years= observing_epoch_jy - table_epoch_jy;
 for ( k= 0; k < n_catalog; k++ ) {
  if ( 0.0 == catalog[k].pmra && 0.0 == catalog[k].pmdec ) {
   continue;
  }
  cos_dec= cos( catalog[k].dec * M_PI / 180.0 );
  if ( cos_dec > 1.0e-6 ) {
   catalog[k].ra+= catalog[k].pmra / 3600000.0 * years / cos_dec;
  }
  catalog[k].dec+= catalog[k].pmdec / 3600000.0 * years;
  if ( catalog[k].dec > 90.0 ) {
   catalog[k].dec= 90.0;
  }
  if ( catalog[k].dec < -90.0 ) {
   catalog[k].dec= -90.0;
  }
  while ( catalog[k].ra < 0.0 ) {
   catalog[k].ra+= 360.0;
  }
  while ( catalog[k].ra >= 360.0 ) {
   catalog[k].ra-= 360.0;
  }
 }
 qsort( catalog, n_catalog, sizeof( struct field_catalog_star ), compare_field_catalog_star_on_dec );

 reset_photometric_catalog_matches( stars, N );
 n_matched= match_photometric_field_catalog( stars, N, catalog, n_catalog, catalog_type, catalog_search_parameters, &n_searched, &n_without_photometry );
 fprintf( stderr, "Matched %d of %d reference stars with %s (%d catalog stars from %s); for %d more the brightest catalog star within %.1lf arcsec has no usable photometry\n",
          n_matched, n_searched, catalog_name, n_catalog, provider, n_without_photometry, catalog_search_parameters->search_radius_deg * 3600.0 );
 n_left= reject_photometric_catalog_position_outliers( stars, N, catalog_name );
 if ( n_left < MIN_APASS_MATCHES ) {
  fprintf( stderr, "WARNING: too few stars matched with %s (%d, need at least %d)\n", catalog_name, n_left, MIN_APASS_MATCHES );
  reset_photometric_catalog_matches( stars, N );
  result= 2;
  goto cleanup;
 }
 fprintf( stderr, "Using %d stars matched with %s (%s)\n", n_left, catalog_name, provider );
 result= 0;

cleanup:
 free( catalog );
 unlink( positions_filename );
 unlink( table_filename );
 return result;
}

// VAST_PHOTOMETRIC_CATALOG=gaia makes the solver try Gaia DR3 synthetic photometry before
// APASS. Without it (or with any other value) APASS comes first, as before.
static int gaia_synthetic_photometry_requested( void ) {
 const char *value= getenv( "VAST_PHOTOMETRIC_CATALOG" );
 if ( NULL != value && 0 == strcmp( value, "gaia" ) ) {
  return 1;
 }
 return 0;
}

static int search_APASS( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {

 int backoff_retry_count= 0;
 int backoff_wait_time_sec= 1;

 char command[BASE_COMMAND_LENGTH];
 FILE *vizquery_input;
 int i;
 int pid= getpid();
 char vizquery_input_filename[FILENAME_LENGTH];
 char vizquery_output_filename[FILENAME_LENGTH];
 int vizquery_run_success;
 int search_stars_counter;
 int field_catalog_result;

 char path_to_vast_string[VAST_PATH_MAX];
 get_path_to_vast( path_to_vast_string );

 // The APASS stars around the field, matched here: all good reference stars take part
 field_catalog_result= search_photometric_field_catalog( stars, N, catalog_search_parameters, PHOTOMETRIC_FIELD_CATALOG_APASS );
 if ( 0 == field_catalog_result ) {
  return 0;
 }
 if ( 2 == field_catalog_result ) {
  // The table holds every APASS star around the field: VizieR would find no more
  return 2;
 }

 // The old route: the APASS list query via VizieR, for at most MAX_STARS_IN_LOCAL_CAT_QUERY
 // reference stars (the brightest ones, the stars are sorted by magnitude)
 fprintf( stderr, "WARNING: trying the APASS list query via VizieR for up to %d reference stars...\n", MAX_STARS_IN_LOCAL_CAT_QUERY );
 reset_photometric_catalog_matches( stars, N );

 // Initialize the allocated memory to null characters
 memset( vizquery_input_filename, '\0', FILENAME_LENGTH );
 memset( vizquery_output_filename, '\0', FILENAME_LENGTH );
 snprintf( vizquery_input_filename, FILENAME_LENGTH - 1, "vizquery_%d.input", pid );
 snprintf( vizquery_output_filename, FILENAME_LENGTH - 1, "vizquery_%d.output", pid );
 vizquery_input= fopen( vizquery_input_filename, "w" );
 if ( vizquery_input == NULL ) {
  fprintf( stderr, "ERROR in search_APASS(): Cannot open file %s for writing.\n", vizquery_input_filename );
  return 1;
 }
 search_stars_counter= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 && stars[i].matched_with_astrometric_catalog == 1 ) {
   //  The reference catalog epoch is expected to be closer to APASS epoch than some of the images we are going to process
   fprintf( vizquery_input, "%lf %lf\n", stars[i].catalog_ra_original, stars[i].catalog_dec_original );
   search_stars_counter++;
   if ( search_stars_counter == MAX_STARS_IN_LOCAL_CAT_QUERY ) {
    break;
   }
  }
 }
 if ( fclose( vizquery_input ) != 0 ) {
  fprintf( stderr, "ERROR in search_APASS(): Cannot write %s.\n", vizquery_input_filename );
  unlink( vizquery_input_filename );
  return 1;
 }

 if ( search_stars_counter < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR in search_APASS(): only %d reference stars are available.\n", search_stars_counter );
  unlink( vizquery_input_filename );
  return 1;
 }

 sprintf( command,
          "export PATH=\"$PATH:%slib/bin\"; $(%slib/find_timeout_command.sh) %.0lf %slib/vizquery -site=$(%slib/choose_vizier_mirror.sh APASS) -mime=text -source=II/336/apass9 -out.max=1 -out.add=_1 -out.add=_r -out.form=mini -out=RAJ2000,DEJ2000,Bmag,e_Bmag,Vmag,e_Vmag,r\\'mag,e_r\\'mag,i\\'mag,e_i\\'mag,g\\'mag,e_g\\'mag Vmag=%.1lf..%.1lf -sort=Vmag -c.rs=%.1lf -list=%s > %s",
          path_to_vast_string,
          path_to_vast_string,
          (double)VIZIER_TIMEOUT_SEC,
          path_to_vast_string,
          path_to_vast_string,
          catalog_search_parameters->brightest_mag,
          catalog_search_parameters->faintest_mag,
          catalog_search_parameters->search_radius_deg * 3600,
          vizquery_input_filename, vizquery_output_filename );

 fprintf( stderr, "%s\n", command );
 vizquery_run_success= system( command );
 // Actually vizquery may return 0 on failure, it's the timeout that may return non-zero (while we may still have planty of good data lines)
 if ( vizquery_run_success != 0 ) {
  fprintf( stderr, "WARNING: it looks like there was a timeout while running lib/vizquery script.\n" );
 }

 vizquery_run_success= read_APASS_from_vizquery( stars, N, vizquery_output_filename, catalog_search_parameters );
 // If the output of vizquery looks bad or empty or whatever - this is when we retry
 // read_APASS_from_vizquery returns 2 if the VizieR interaction was a success, but there are just too few stars
 // while ( 0 != vizquery_run_success && 2 != vizquery_run_success && backoff_retry_count < 5 ) {
 while ( 0 != vizquery_run_success && 2 != vizquery_run_success && backoff_retry_count < 3 ) {
  backoff_retry_count= backoff_retry_count + 1;
  backoff_wait_time_sec= backoff_wait_time_sec * 2;
  fprintf( stderr, "WARNING: some problem reading the vizquery output. Is this an internet connection problem? Retrying in %d sec...\n", backoff_wait_time_sec );
  sleep( backoff_retry_count );
  fprintf( stderr, "%s\n", command );
  vizquery_run_success= system( command );
  if ( vizquery_run_success != 0 ) {
   fprintf( stderr, "WARNING: it looks like there was a timeout while running lib/vizquery script. (retry %d)\n", backoff_retry_count );
  }
  vizquery_run_success= read_APASS_from_vizquery( stars, N, vizquery_output_filename, catalog_search_parameters );
  if ( vizquery_run_success != 0 ) {
   fprintf( stderr, "WARNING: failed to get APASS data with lib/vizquery script :(\n" );
   // return 1; // we don't want to quit, the function will later return vizquery_run_success
  }
 }

 if ( vizquery_run_success == 0 ) {
  if ( reject_photometric_catalog_position_outliers( stars, N, "APASS DR9 (VizieR)" ) < MIN_APASS_MATCHES ) {
   fprintf( stderr, "ERROR: too few APASS matches are left after the positional cut\n" );
   reset_photometric_catalog_matches( stars, N );
   vizquery_run_success= 2;
  }
 }

 if ( 0 != unlink( vizquery_input_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_input_filename );
 if ( 0 != unlink( vizquery_output_filename ) )
  fprintf( stderr, "WARNING! Cannot delete temporary file %s\n", vizquery_output_filename );
 return vizquery_run_success;
}

// static inline int compare_star_on_mag_solve(const void *a1, const void *a2) {
static int compare_star_on_mag_solve( const void *a1, const void *a2 ) {
 struct detected_star *s1, *s2;
 s1= (struct detected_star *)a1;
 s2= (struct detected_star *)a2;
 //
 //     The comparison function must return an integer less than, equal to, or
 //     greater than zero if the first argument is	considered to be respectively
 //     less than,	equal to, or greater than the second.
 if ( s1->mag < s2->mag ) {
  return -1;
 }
 return 1;
 /* THIS WAS SO WRONG -- 0
 if( s1->mag < s2->mag )
  return 0;
 else
  return 1;
*/
}

// ----------------------------------------------------------------------
// Pixel-coordinate bucket grid over the matched-star pool used by the
// local-correction loops in correct_measured_positions(). Mirrors the
// pixel grid of src/ident_lib.c (build once over the fixed list, stream
// queries, scan the 3x3 cell neighborhood) in a flat CSR layout. The cell
// size equals the fixed 500-pixel search box of the local-correction
// scans, so the 3x3 neighborhood provably contains every pool star the
// brute-force |dx|,|dy| < 500 prechecks could accept (floor-based cell
// mapping: |dx| <= cellSize implies a cell index difference of at most 1).
// Candidates are returned in DESCENDING pool-index order - the exact order
// the brute-force "for ( i= N_only_good; i--; )" scans visit them in,
// which matters when the 501-star cap trips in the second scan (the local
// correction is the mean of whichever stars entered before the cap).
// Unlike the sky-grid used by the catalog matchers, the query here writes
// into a CALLER-SUPPLIED buffer: the local-correction loop is
// OpenMP-parallel, so each thread passes its own buffer.
// The pre-index implementation is kept compiled as
// correct_measured_positions_bruteforce(); set
// VAST_LOCAL_CORRECTION_BRUTEFORCE=1 to use it (A/B testing).
// ----------------------------------------------------------------------

#define LOCAL_CORRECTION_SEARCH_BOX_PIX 500.0

struct matched_pool_pixel_grid {
 double cell_size_pix;
 double x_origin_pix;
 double y_origin_pix;
 int n_cols;
 int n_rows;
 long n_cells;
 long *cell_start; // CSR: items of cell c are item_idx[cell_start[c]..cell_start[c+1])
 int *item_idx;    // pool indices, DESCENDING within each cell
 long n_items;
};

static void free_matched_pool_pixel_grid( struct matched_pool_pixel_grid *g ) {
 if ( g == NULL )
  return;
 if ( g->cell_start != NULL )
  free( g->cell_start );
 if ( g->item_idx != NULL )
  free( g->item_idx );
 free( g );
 return;
}

static struct matched_pool_pixel_grid *build_matched_pool_pixel_grid( struct detected_star *pool, int n_pool ) {
 struct matched_pool_pixel_grid *g;
 double x_min, x_max, y_min, y_max;
 int i, col, row;
 long cell;
 long *fill_cursor;

 if ( n_pool < 1 ) {
  return NULL;
 }
 g= (struct matched_pool_pixel_grid *)malloc( sizeof( struct matched_pool_pixel_grid ) );
 if ( g == NULL ) {
  return NULL;
 }
 g->cell_start= NULL;
 g->item_idx= NULL;
 g->cell_size_pix= LOCAL_CORRECTION_SEARCH_BOX_PIX;
 g->n_items= (long)n_pool;

 x_min= x_max= pool[0].x_pix;
 y_min= y_max= pool[0].y_pix;
 for ( i= 1; i < n_pool; i++ ) {
  if ( pool[i].x_pix < x_min )
   x_min= pool[i].x_pix;
  if ( pool[i].x_pix > x_max )
   x_max= pool[i].x_pix;
  if ( pool[i].y_pix < y_min )
   y_min= pool[i].y_pix;
  if ( pool[i].y_pix > y_max )
   y_max= pool[i].y_pix;
 }
 g->x_origin_pix= x_min - g->cell_size_pix;
 g->y_origin_pix= y_min - g->cell_size_pix;
 g->n_cols= (int)( ( x_max - g->x_origin_pix ) / g->cell_size_pix ) + 2;
 g->n_rows= (int)( ( y_max - g->y_origin_pix ) / g->cell_size_pix ) + 2;
 g->n_cells= (long)g->n_cols * (long)g->n_rows;

 g->cell_start= (long *)malloc( (size_t)( g->n_cells + 1 ) * sizeof( long ) );
 g->item_idx= (int *)malloc( (size_t)n_pool * sizeof( int ) );
 fill_cursor= (long *)malloc( (size_t)g->n_cells * sizeof( long ) );
 if ( g->cell_start == NULL || g->item_idx == NULL || fill_cursor == NULL ) {
  if ( fill_cursor != NULL )
   free( fill_cursor );
  free_matched_pool_pixel_grid( g );
  return NULL;
 }
 for ( cell= 0; cell <= g->n_cells; cell++ ) {
  g->cell_start[cell]= 0;
 }
 for ( i= 0; i < n_pool; i++ ) {
  col= (int)floor( ( pool[i].x_pix - g->x_origin_pix ) / g->cell_size_pix );
  row= (int)floor( ( pool[i].y_pix - g->y_origin_pix ) / g->cell_size_pix );
  if ( col < 0 )
   col= 0;
  if ( col >= g->n_cols )
   col= g->n_cols - 1;
  if ( row < 0 )
   row= 0;
  if ( row >= g->n_rows )
   row= g->n_rows - 1;
  cell= (long)row * (long)g->n_cols + (long)col;
  g->cell_start[cell + 1]= g->cell_start[cell + 1] + 1;
 }
 for ( cell= 0; cell < g->n_cells; cell++ ) {
  g->cell_start[cell + 1]= g->cell_start[cell + 1] + g->cell_start[cell];
 }
 for ( cell= 0; cell < g->n_cells; cell++ ) {
  fill_cursor[cell]= g->cell_start[cell];
 }
 // fill in DESCENDING pool-index order so each cell's list is descending
 for ( i= n_pool; i--; ) {
  col= (int)floor( ( pool[i].x_pix - g->x_origin_pix ) / g->cell_size_pix );
  row= (int)floor( ( pool[i].y_pix - g->y_origin_pix ) / g->cell_size_pix );
  if ( col < 0 )
   col= 0;
  if ( col >= g->n_cols )
   col= g->n_cols - 1;
  if ( row < 0 )
   row= 0;
  if ( row >= g->n_rows )
   row= g->n_rows - 1;
  cell= (long)row * (long)g->n_cols + (long)col;
  g->item_idx[fill_cursor[cell]]= i;
  fill_cursor[cell]= fill_cursor[cell] + 1;
 }
 free( fill_cursor );
 return g;
}

// Collect the pool indices of all stars within the 3x3 cell neighborhood of
// (x_pix, y_pix) into out_buffer (which must hold at least g->n_items
// entries), in globally DESCENDING pool-index order via a 9-way merge of
// the per-cell descending lists. Returns the number of candidates.
static long matched_pool_pixel_grid_collect( struct matched_pool_pixel_grid *g, double x_pix, double y_pix, int *out_buffer ) {
 int col_center, row_center, col, row;
 long cell;
 long heads[9], ends[9];
 int n_lists, list_index, best_list;
 int best_value;
 long n_collected;

 col_center= (int)floor( ( x_pix - g->x_origin_pix ) / g->cell_size_pix );
 row_center= (int)floor( ( y_pix - g->y_origin_pix ) / g->cell_size_pix );
 n_lists= 0;
 for ( row= row_center - 1; row <= row_center + 1; row++ ) {
  if ( row < 0 || row >= g->n_rows ) {
   continue;
  }
  for ( col= col_center - 1; col <= col_center + 1; col++ ) {
   if ( col < 0 || col >= g->n_cols ) {
    continue;
   }
   cell= (long)row * (long)g->n_cols + (long)col;
   if ( g->cell_start[cell] == g->cell_start[cell + 1] ) {
    continue;
   }
   heads[n_lists]= g->cell_start[cell];
   ends[n_lists]= g->cell_start[cell + 1];
   n_lists++;
  }
 }
 n_collected= 0;
 while ( 1 ) {
  best_list= -1;
  best_value= -1;
  for ( list_index= 0; list_index < n_lists; list_index++ ) {
   if ( heads[list_index] >= ends[list_index] ) {
    continue;
   }
   if ( g->item_idx[heads[list_index]] > best_value ) {
    best_value= g->item_idx[heads[list_index]];
    best_list= list_index;
   }
  }
  if ( best_list < 0 ) {
   break;
  }
  out_buffer[n_collected]= best_value;
  n_collected++;
  heads[best_list]= heads[best_list] + 1;
 }
 return n_collected;
}

int correct_measured_positions_bruteforce( struct detected_star *stars, int N, double search_radius, int process_only_stars_matched_with_catalog, struct str_catalog_search_parameters *catalog_search_parameters );

int correct_measured_positions( struct detected_star *stars, int N, double search_radius, int process_only_stars_matched_with_catalog, struct str_catalog_search_parameters *catalog_search_parameters ) {

 double estimated_output_accuracy_of_the_plate_solution_arcsec;

 int i, j, N_good;
 int n_matched_entering;

 double A1, B1, C1, A2, B2, C2;

 double *x;
 double *y;
 double *z1;
 double *z2;

 double distance;

 struct detected_star *only_good_starsmatched_with_catalog;
 int N_only_good; // counter for the structures array above

 double poly_coeff[10];

 double local_correction_ra;
 double local_correction_dec;
 // double target_mag;
 double target_ra;
 double target_dec;
 double target_x_pix;
 double target_y_pix;
 double current_accuracy, current_accuracy_ra, current_accuracy_dec;
 double best_accuracy;
 double current_search_radius;
 double best_search_radius;
 double best_local_correction_ra;
 double best_local_correction_dec;
 double cos_delta;
 double z1_local[502];
 double z2_local[502];
 struct matched_pool_pixel_grid *correction_pool_grid;
 int *correction_candidate_buffers;
 int *my_candidate_buffer;
 long n_candidates_for_target;
 long candidate_scan;
 int n_correction_threads;
 int thread_index;

 // debug_dump_star_struct( stars, N ); exit(1); // !!!!!!!!!!!!!!!!!!!!!!!!!!

 if ( NULL != getenv( "VAST_LOCAL_CORRECTION_BRUTEFORCE" ) ) {
  return correct_measured_positions_bruteforce( stars, N, search_radius, process_only_stars_matched_with_catalog, catalog_search_parameters );
 }

 x= malloc( N * sizeof( double ) );
 if ( x == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for x(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };
 y= malloc( N * sizeof( double ) );
 if ( y == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for y(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };
 z1= malloc( N * sizeof( double ) );
 if ( z1 == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for z1(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };
 z2= malloc( N * sizeof( double ) );
 if ( z2 == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for z2(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };

 // *** Find global linear solution  ***
 for ( i= 0, N_good= 0; i < N; i++ ) {
  if ( stars[i].good_star != 1 )
   continue;
  // if( stars[i].good_star==1 && stars[i].matched_with_catalog==1 ){
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   x[N_good]= stars[i].x_pix;
   y[N_good]= stars[i].y_pix;
   z1[N_good]= stars[i].d_ra;
   z2[N_good]= stars[i].d_dec;
   N_good++;
  }
 }

 // for(i=0;i<N_good;i++)
 //  fprintf(stderr,"%lf %lf %lf OGAOGA\n",x[i],y[i],z2[i]);

 fit_plane_lin( x, y, z1, (unsigned int)N_good, &A1, &B1, &C1 );
 fit_plane_lin( x, y, z2, (unsigned int)N_good, &A2, &B2, &C2 );

// apply the linear correction
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( i )
#endif
#endif
 for ( i= 0; i < N; i++ ) {
  stars[i].computed_d_ra= A1 * stars[i].x_pix + B1 * stars[i].y_pix + C1;
  stars[i].computed_d_dec= A2 * stars[i].x_pix + B2 * stars[i].y_pix + C2;
  stars[i].corrected_ra_planefit= stars[i].ra_deg_measured + stars[i].computed_d_ra;
  stars[i].corrected_dec_planefit= stars[i].dec_deg_measured + stars[i].computed_d_dec;
  // clean-up outliers after the linear fit
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   if ( compute_distance_on_sphere( stars[i].catalog_ra, stars[i].catalog_dec, stars[i].corrected_ra_planefit, stars[i].corrected_dec_planefit ) > catalog_search_parameters->search_radius_second_step_deg ) {
    stars[i].matched_with_astrometric_catalog= 0;
   }
  }
 }

 // *** Find astrometric correction as a function of magnitude  ***

 for ( N_good= 0, i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 && stars[i].matched_with_astrometric_catalog == 1 ) {
   x[N_good]= stars[i].mag;
   y[N_good]= 0.1; // fake error, same for all stars since we want an unweighted fit
   z1[N_good]= ra_diff_normalized_for_wraparound( stars[i].catalog_ra, stars[i].corrected_ra_planefit );
   z2[N_good]= stars[i].catalog_dec - stars[i].corrected_dec_planefit;
   N_good++;
  }
 }

 if ( 0 != wlinearfit( x, z1, y, N_good, poly_coeff, NULL ) ) {
  // fewer than two matched stars: no magnitude-dependent correction
  poly_coeff[0]= poly_coeff[1]= 0.0;
 }
 C1= poly_coeff[0];
 A1= poly_coeff[1];
 if ( 0 != wlinearfit( x, z2, y, N_good, poly_coeff, NULL ) ) {
  poly_coeff[0]= poly_coeff[1]= 0.0;
 }
 C2= poly_coeff[0];
 A2= poly_coeff[1];
//
// A1=A2=C1=C2=0.0;
// apply the correction
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( i )
#endif
#endif
 for ( i= 0; i < N; i++ ) {
  // for(i=N;i--;){
  stars[i].corrected_mag_ra= stars[i].corrected_ra_planefit + ( A1 * stars[i].mag + C1 );
  stars[i].corrected_mag_dec= stars[i].corrected_dec_planefit + ( A2 * stars[i].mag + C2 );
 }

 // *** Find local corrections  ***

 // Create a copy of the star catalog containing only the good ones matched with catalog
 only_good_starsmatched_with_catalog= malloc( N * sizeof( struct detected_star ) );
 if ( only_good_starsmatched_with_catalog == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for x(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };

 N_only_good= 0;
 for ( i= N; i--; ) {
  if ( stars[i].matched_with_astrometric_catalog != 1 )
   continue;
  if ( stars[i].good_star != 1 )
   continue;
  only_good_starsmatched_with_catalog[N_only_good]= stars[i];
  N_only_good++;
 }

 // Spatial index over the matched-star pool (see the comment at
 // build_matched_pool_pixel_grid above): built once here, queried once per
 // target star below, so the radius-annealing ladder rescans a ~100-star
 // candidate list instead of the whole pool ~40 times per target.
 n_correction_threads= 1;
#ifdef _OPENMP
 n_correction_threads= omp_get_max_threads();
#endif
 correction_pool_grid= NULL;
 correction_candidate_buffers= NULL;
 if ( N_only_good > 0 ) {
  correction_pool_grid= build_matched_pool_pixel_grid( only_good_starsmatched_with_catalog, N_only_good );
  correction_candidate_buffers= (int *)malloc( (size_t)n_correction_threads * (size_t)N_only_good * sizeof( int ) );
 }
 if ( N_only_good > 0 && ( correction_pool_grid == NULL || correction_candidate_buffers == NULL ) ) {
  fprintf( stderr, "WARNING: cannot build the local-correction spatial index - falling back to the brute-force implementation\n" );
  free_matched_pool_pixel_grid( correction_pool_grid );
  if ( correction_candidate_buffers != NULL )
   free( correction_candidate_buffers );
  free( only_good_starsmatched_with_catalog );
  free( x );
  free( y );
  free( z1 );
  free( z2 );
  return correct_measured_positions_bruteforce( stars, N, search_radius, process_only_stars_matched_with_catalog, catalog_search_parameters );
 }

// Option C (see MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION): only
// attempt the local, position-dependent correction when the frame carries
// enough catalog-matched stars to support it. A sparse field cannot give each
// target the >=5 matched neighbours the local correction needs, so we skip the
// whole stage and keep the global (plane-fit + magnitude) solution (the else
// branch below zeroes the local corrections).
 if ( N_only_good >= MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION ) {

// Parallelize the local corrections loop - each iteration is independent
// Each thread uses its own stack-allocated z1_local/z2_local arrays (max 502 elements needed)
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( j, i, N_good, target_x_pix, target_y_pix, target_ra, target_dec, cos_delta, \
                                  best_accuracy, best_search_radius, current_search_radius, distance, \
                                  current_accuracy_ra, current_accuracy_dec, current_accuracy, \
                                  best_local_correction_ra, best_local_correction_dec, \
                                  local_correction_ra, local_correction_dec, z1_local, z2_local, \
                                  thread_index, my_candidate_buffer, n_candidates_for_target, candidate_scan )
#endif
#endif
 for ( j= 0; j < N; j++ ) {

  if ( process_only_stars_matched_with_catalog == 1 && stars[j].matched_with_astrometric_catalog != 1 )
   continue;
  // set target star
  // target_mag=stars[j].mag;
  target_x_pix= stars[j].x_pix;
  target_y_pix= stars[j].y_pix;
  target_ra= stars[j].ra_deg_measured;
  target_dec= stars[j].dec_deg_measured;
  cos_delta= stars[j].cos_dec_measured; // use precomputed value

  // try various corrections
  best_accuracy= 9980.0;    // 99.9*99.9;
  best_search_radius= 99.9; // just so we can distinguish if the value comes from a previous star or not
  N_good= 0;                // just in case
  // for(current_search_radius=search_radius;current_search_radius>0.05*search_radius;current_search_radius=current_search_radius-0.1*current_search_radius){
  // One spatial-index query per target: the 500-pixel search box of the
  // scans below does not depend on the annealing radius, so the candidate
  // list is valid for every ladder step and for the final scan
  thread_index= 0;
#ifdef _OPENMP
  thread_index= omp_get_thread_num();
#endif
  my_candidate_buffer= correction_candidate_buffers + (long)thread_index * (long)N_only_good;
  n_candidates_for_target= 0;
  if ( correction_pool_grid != NULL ) {
   n_candidates_for_target= matched_pool_pixel_grid_collect( correction_pool_grid, target_x_pix, target_y_pix, my_candidate_buffer );
  }
  for ( current_search_radius= search_radius; current_search_radius > 0.01 * search_radius; current_search_radius= current_search_radius - 0.1 * current_search_radius ) {
   // determine the best search radius for local correction
   // for(i=0,N_good=0;i<N;i++){
   N_good= 0;
   for ( candidate_scan= 0; candidate_scan < n_candidates_for_target; candidate_scan++ ) {
    i= my_candidate_buffer[candidate_scan];
    // if( stars[i].matched_with_catalog!=1 )continue;
    // if( stars[i].good_star!=1 )continue;
    //  It turns out we should not make the serach box smaller than 500 pix, test on ../M31_ISON_test/M31-1-001-001_dupe-1.fts
    if ( fabs( target_x_pix - only_good_starsmatched_with_catalog[i].x_pix ) > 500 )
     continue; // a miserable attempt to optimize
    if ( fabs( target_y_pix - only_good_starsmatched_with_catalog[i].y_pix ) > 500 )
     continue; // a miserable attempt to optimize
    if ( fabs( target_dec - only_good_starsmatched_with_catalog[i].dec_deg_measured ) > current_search_radius )
     continue; // a miserable attempt to optimize
    //
    // if( target_mag<stars[i].mag-1.5 )continue;
    ///
    distance= compute_distance_on_sphere( only_good_starsmatched_with_catalog[i].ra_deg_measured, only_good_starsmatched_with_catalog[i].dec_deg_measured, target_ra, target_dec );
    if ( distance < current_search_radius ) {
     // Identify the target by its pixel position, not by distance == 0.0:
     // the self-distance acos( cos^2(dec) + sin^2(dec) ) rounds to 0, to a
     // tiny positive number (about one star in six) or to NaN.
     if ( only_good_starsmatched_with_catalog[i].x_pix == target_x_pix && only_good_starsmatched_with_catalog[i].y_pix == target_y_pix )
      continue; // the target star itself
     z1_local[N_good]= ra_diff_normalized_for_wraparound( only_good_starsmatched_with_catalog[i].catalog_ra, only_good_starsmatched_with_catalog[i].corrected_mag_ra );
     z2_local[N_good]= only_good_starsmatched_with_catalog[i].catalog_dec - only_good_starsmatched_with_catalog[i].corrected_mag_dec;
     N_good++;
     if ( N_good > 501 )
      break; // too many stars
     //}
    }
   }
   if ( N_good > 500 )
    continue; // too many stars
   ///
   /// EXPERIMENTAL attempt to avoid the situation that the initial value for the search radius is too small
   // if this is the first iteration
   if ( current_search_radius == search_radius && best_search_radius == 99.9 ) {
    if ( N_good < 10 )
     current_search_radius= 3.0 * current_search_radius;
   }
   ///
   // if( N_good<5 )break; // too few stars
   // remove_outliers_from_a_pair_of_arrays( z1_local, z2_local, &N_good);
   ///
   if ( N_good < 5 )
    break; // too few stars
   // if( N_good<10 )break; // too few stars
   current_accuracy_ra= gsl_stats_variance( z1_local, 1, N_good );
   // current_accuracy_ra=gsl_stats_sd(z1_local,1,N_good);
   // current_accuracy_ra=esimate_sigma_from_MAD_of_unsorted_data( z1_local, N_good);
   current_accuracy_dec= gsl_stats_variance( z2_local, 1, N_good );
   // current_accuracy_dec=gsl_stats_sd(z2_local,1,N_good);
   // current_accuracy_dec=esimate_sigma_from_MAD_of_unsorted_data( z2_local, N_good);
   // current_accuracy=sqrt(current_accuracy_ra*cos_delta*current_accuracy_ra*cos_delta+current_accuracy_dec*current_accuracy_dec);
   // current_accuracy=current_accuracy_ra*cos_delta*current_accuracy_ra*cos_delta+current_accuracy_dec*current_accuracy_dec;
   current_accuracy= current_accuracy_ra * cos_delta * cos_delta + current_accuracy_dec; // for gsl_stats_variance()
   if ( current_accuracy < best_accuracy ) {
    best_accuracy= current_accuracy;
    best_search_radius= current_search_radius;
   }
  }

  // fprintf(stderr,"############### DEBUG ###############\n");
  // fprintf(stderr,"%lf %lf\n",target_ra, target_dec);

  // determine the local correction using the best search radius
  N_good= 0;
  for ( candidate_scan= 0; candidate_scan < n_candidates_for_target; candidate_scan++ ) {
   i= my_candidate_buffer[candidate_scan];
   // for(i=0,N_good=0;i<N;i++){
   //  if( stars[i].matched_with_catalog!=1 )continue;
   //  if( stars[i].good_star!=1 )continue;
   if ( fabs( target_x_pix - only_good_starsmatched_with_catalog[i].x_pix ) > 500 )
    continue; // a miserable attempt to optimize
   if ( fabs( target_y_pix - only_good_starsmatched_with_catalog[i].y_pix ) > 500 )
    continue; // a miserable attempt to optimize
   if ( fabs( target_dec - only_good_starsmatched_with_catalog[i].dec_deg_measured ) > best_search_radius )
    continue; // a miserable attempt to optimize
   //
   // if( target_mag<stars[i].mag-1.5 )continue;
   //
   distance= compute_distance_on_sphere( only_good_starsmatched_with_catalog[i].ra_deg_measured, only_good_starsmatched_with_catalog[i].dec_deg_measured, target_ra, target_dec );
   if ( distance < best_search_radius ) {
    if ( only_good_starsmatched_with_catalog[i].x_pix == target_x_pix && only_good_starsmatched_with_catalog[i].y_pix == target_y_pix )
     continue; // the target star itself
    // Wrap-normalized, like the first scan above: a raw difference across
    // the RA=0/360 seam contributes ~+-360 deg to the correction MEAN and
    // wrecks the corrected positions of every target near the seam (found
    // via the TICA TESS zero-RA test: the deepened 5000-star matched pool
    // made cross-seam pairs common enough to lose a real asteroid there)
    z1_local[N_good]= ra_diff_normalized_for_wraparound( only_good_starsmatched_with_catalog[i].catalog_ra, only_good_starsmatched_with_catalog[i].corrected_mag_ra );
    z2_local[N_good]= only_good_starsmatched_with_catalog[i].catalog_dec - only_good_starsmatched_with_catalog[i].corrected_mag_dec;
    N_good++;
    if ( N_good > 501 )
     break; // too many stars
    // fprintf(stderr,"%lf %lf\n",only_good_starsmatched_with_catalog[i].ra_deg_measured,only_good_starsmatched_with_catalog[i].dec_deg_measured);
   }
  }
  // exit(1);

  /// Somehow this seems very dangerous
  // remove_outliers_from_a_pair_of_arrays( z1_local, z2_local, &N_good);
  ///

  if ( N_good >= 3 ) {

   best_local_correction_ra= gsl_stats_mean( z1_local, 1, N_good );
   best_local_correction_dec= gsl_stats_mean( z2_local, 1, N_good );

   /*
   gsl_sort(z1_local,1,N_good);
   gsl_sort(z2_local,1,N_good);
   best_local_correction_ra=gsl_stats_median_from_sorted_data(z1_local,1,N_good);
   best_local_correction_dec=gsl_stats_median_from_sorted_data(z2_local,1,N_good);
*/
  } else {
   // fprintf(stderr,"DEBUG: best_accuracy=%lf best_search_radius=%lf (arcmin)\n",best_accuracy,best_search_radius*60);
   best_local_correction_ra= 0.0;
   best_local_correction_dec= 0.0;
   best_accuracy= 9998.0;
  }

  // fprintf(stderr,"DEBUG: best_accuracy=%lf best_search_radius=%lf stars[j].matched_with_catalog=%d best_local_correction_ra=%lf best_local_correction_dec=%lf\n",best_accuracy*3600,best_search_radius,stars[j].matched_with_catalog,best_local_correction_ra*3600,best_local_correction_dec*3600);

  local_correction_ra= best_local_correction_ra;
  local_correction_dec= best_local_correction_dec;

  // save the determined value of the local correction for this star
  stars[j].local_correction_ra= local_correction_ra;
  stars[j].local_correction_dec= local_correction_dec;
  //  If no correction was applied
  if ( best_accuracy > 9000 ) {
   stars[j].estimated_local_correction_accuracy= 0.0;
   // Emergency! No correction computed!
  } else {
   stars[j].estimated_local_correction_accuracy= sqrt( best_accuracy ) / c4( N_good );
  }

 } // for(j=0;j<N;j++){
 //}
 } else {
  // Field too sparse for a local correction: zero it so the positions fall
  // back to the global (plane-fit + magnitude) solution, and let the accuracy
  // estimation below report the plate accuracy from the matched-star residuals.
  fprintf( stderr, "Local astrometric correction skipped: only %d catalog-matched stars on the frame (need >= %d for a position-dependent correction); using the global (plane-fit + magnitude) plate solution.\n", N_only_good, MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION );
  for ( j= 0; j < N; j++ ) {
   stars[j].local_correction_ra= 0.0;
   stars[j].local_correction_dec= 0.0;
   stars[j].estimated_local_correction_accuracy= 0.0;
  }
 } // if ( N_only_good >= MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION )
 free_matched_pool_pixel_grid( correction_pool_grid );
 if ( correction_candidate_buffers != NULL )
  free( correction_candidate_buffers );
 free( only_good_starsmatched_with_catalog );

// Taken out of the above for cycle so we can parallelize these actions
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( j )
#endif
#endif
 for ( j= 0; j < N; j++ ) {
  // Apply previously determined local corrections to each star
  stars[j].corrected_ra_local= stars[j].corrected_mag_ra + stars[j].local_correction_ra;
  // keep RA in [0,360) for stars right at the RA=0/360 seam
  if ( stars[j].corrected_ra_local < 0.0 )
   stars[j].corrected_ra_local= stars[j].corrected_ra_local + 360.0;
  if ( stars[j].corrected_ra_local >= 360.0 )
   stars[j].corrected_ra_local= stars[j].corrected_ra_local - 360.0;
  stars[j].corrected_dec_local= stars[j].corrected_mag_dec + stars[j].local_correction_dec;
  // Clean-up outliers
  if ( stars[j].matched_with_astrometric_catalog == 1 ) {
   distance= compute_distance_on_sphere( stars[j].corrected_ra_local, stars[j].corrected_dec_local, stars[j].catalog_ra, stars[j].catalog_dec );
   if ( distance > catalog_search_parameters->search_radius_second_step_deg )
    stars[j].matched_with_astrometric_catalog= 0;
  }
  //
 }

 // Estimate accuracy
 n_matched_entering= 0;
 for ( j= 0; j < N; j++ ) {
  if ( stars[j].matched_with_astrometric_catalog == 1 ) {
   n_matched_entering++;
  }
 }
 for ( i= 0, j= 0; j < N; j++ ) {
  if ( stars[j].estimated_local_correction_accuracy != 0.0 ) {
   z1[i]= stars[j].estimated_local_correction_accuracy;
   i++;
  }
 }
 fprintf( stderr, "Accuracy estimation diagnostic: %d matched stars entering correct_measured_positions(), %d with non-zero local correction accuracy\n", n_matched_entering, i );
 if ( i == 0 ) {
  // Option A: no local correction accuracy is available - either the field was
  // too sparse and the local correction stage was skipped above (Option C), or
  // the annealing loop found no target with enough neighbours. The positions
  // have gracefully fallen back to the global (plane-fit + magnitude) solution
  // (corrected_?_local == corrected_mag_?). A sparse-but-clean solution is
  // perfectly usable, so instead of failing, report the plate accuracy from the
  // residuals of the matched stars against the catalog. The >60" upper sanity
  // gate below still rejects a genuinely broken solution.
  for ( i= 0, j= 0; j < N; j++ ) {
   if ( stars[j].matched_with_astrometric_catalog == 1 ) {
    z1[i]= compute_distance_on_sphere( stars[j].corrected_ra_local, stars[j].corrected_dec_local, stars[j].catalog_ra, stars[j].catalog_dec );
    i++;
   }
  }
  if ( i == 0 ) {
   fprintf( stderr, "ERROR: no catalog-matched stars remain after the correction - cannot estimate the plate solution accuracy.\n" );
   free( x );
   free( y );
   free( z1 );
   free( z2 );
   return 1;
  }
  fprintf( stderr, "Local correction unavailable for this sparse field - reporting the plate solution accuracy from the residuals of %d matched stars against the catalog.\n", i );
 }
#if USE_GSL_MEDIAN
 // O(n log n) sort-based median
 gsl_sort( z1, 1, i );
 estimated_output_accuracy_of_the_plate_solution_arcsec= 3600 * gsl_stats_median_from_sorted_data( z1, 1, i );
#else
 // O(n) quickselect-based median
 estimated_output_accuracy_of_the_plate_solution_arcsec= 3600 * quickselect_median_double( z1, i );
#endif
 fprintf( stderr, "Estimated accuracy of the plate solution: %.2lf\" \n", estimated_output_accuracy_of_the_plate_solution_arcsec );

 free( x );
 free( y );
 free( z1 );
 free( z2 );

 // Check if the estimated accuracy is unreallistically large
 if ( estimated_output_accuracy_of_the_plate_solution_arcsec > 60.0 ) {
  fprintf( stderr, "ERROR: the estimated accuracy of the plate solution seems unrealistically large!\nSomething is very wrong!\nDoes the image have *many* hot pixels that are incorrectly identified as stats?\n" );
  return 1;
 }
 // Check if the estimated accuracy is unreallistically small
 if ( estimated_output_accuracy_of_the_plate_solution_arcsec <= 0.0 ) {
  fprintf( stderr, "ERROR: the estimated accuracy of the plate solution seems unrealistically small!\nSomething is very wrong!\n" );
  return 1;
 }

 return 0;
}

// Pre-spatial-index implementation of correct_measured_positions(), kept
// compiled as a runtime-selectable backup: set
// VAST_LOCAL_CORRECTION_BRUTEFORCE=1 to use it.
int correct_measured_positions_bruteforce( struct detected_star *stars, int N, double search_radius, int process_only_stars_matched_with_catalog, struct str_catalog_search_parameters *catalog_search_parameters ) {

 double estimated_output_accuracy_of_the_plate_solution_arcsec;

 int i, j, N_good;
 int n_matched_entering;

 double A1, B1, C1, A2, B2, C2;

 double *x;
 double *y;
 double *z1;
 double *z2;

 double distance;

 struct detected_star *only_good_starsmatched_with_catalog;
 int N_only_good; // counter for the structures array above

 double poly_coeff[10];

 double local_correction_ra;
 double local_correction_dec;
 // double target_mag;
 double target_ra;
 double target_dec;
 double target_x_pix;
 double target_y_pix;
 double current_accuracy, current_accuracy_ra, current_accuracy_dec;
 double best_accuracy;
 double current_search_radius;
 double best_search_radius;
 double best_local_correction_ra;
 double best_local_correction_dec;
 double cos_delta;
 double z1_local[502];
 double z2_local[502];

 // debug_dump_star_struct( stars, N ); exit(1); // !!!!!!!!!!!!!!!!!!!!!!!!!!

 x= malloc( N * sizeof( double ) );
 if ( x == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for x(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };
 y= malloc( N * sizeof( double ) );
 if ( y == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for y(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };
 z1= malloc( N * sizeof( double ) );
 if ( z1 == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for z1(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };
 z2= malloc( N * sizeof( double ) );
 if ( z2 == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for z2(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };

 // *** Find global linear solution  ***
 for ( i= 0, N_good= 0; i < N; i++ ) {
  if ( stars[i].good_star != 1 )
   continue;
  // if( stars[i].good_star==1 && stars[i].matched_with_catalog==1 ){
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   x[N_good]= stars[i].x_pix;
   y[N_good]= stars[i].y_pix;
   z1[N_good]= stars[i].d_ra;
   z2[N_good]= stars[i].d_dec;
   N_good++;
  }
 }

 // for(i=0;i<N_good;i++)
 //  fprintf(stderr,"%lf %lf %lf OGAOGA\n",x[i],y[i],z2[i]);

 fit_plane_lin( x, y, z1, (unsigned int)N_good, &A1, &B1, &C1 );
 fit_plane_lin( x, y, z2, (unsigned int)N_good, &A2, &B2, &C2 );

// apply the linear correction
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( i )
#endif
#endif
 for ( i= 0; i < N; i++ ) {
  stars[i].computed_d_ra= A1 * stars[i].x_pix + B1 * stars[i].y_pix + C1;
  stars[i].computed_d_dec= A2 * stars[i].x_pix + B2 * stars[i].y_pix + C2;
  stars[i].corrected_ra_planefit= stars[i].ra_deg_measured + stars[i].computed_d_ra;
  stars[i].corrected_dec_planefit= stars[i].dec_deg_measured + stars[i].computed_d_dec;
  // clean-up outliers after the linear fit
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   if ( compute_distance_on_sphere( stars[i].catalog_ra, stars[i].catalog_dec, stars[i].corrected_ra_planefit, stars[i].corrected_dec_planefit ) > catalog_search_parameters->search_radius_second_step_deg ) {
    stars[i].matched_with_astrometric_catalog= 0;
   }
  }
 }

 // *** Find astrometric correction as a function of magnitude  ***

 for ( N_good= 0, i= 0; i < N; i++ ) {
  if ( stars[i].good_star == 1 && stars[i].matched_with_astrometric_catalog == 1 ) {
   x[N_good]= stars[i].mag;
   y[N_good]= 0.1; // fake error, same for all stars since we want an unweighted fit
   z1[N_good]= ra_diff_normalized_for_wraparound( stars[i].catalog_ra, stars[i].corrected_ra_planefit );
   z2[N_good]= stars[i].catalog_dec - stars[i].corrected_dec_planefit;
   N_good++;
  }
 }

 if ( 0 != wlinearfit( x, z1, y, N_good, poly_coeff, NULL ) ) {
  // fewer than two matched stars: no magnitude-dependent correction
  poly_coeff[0]= poly_coeff[1]= 0.0;
 }
 C1= poly_coeff[0];
 A1= poly_coeff[1];
 if ( 0 != wlinearfit( x, z2, y, N_good, poly_coeff, NULL ) ) {
  poly_coeff[0]= poly_coeff[1]= 0.0;
 }
 C2= poly_coeff[0];
 A2= poly_coeff[1];
//
// A1=A2=C1=C2=0.0;
// apply the correction
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( i )
#endif
#endif
 for ( i= 0; i < N; i++ ) {
  // for(i=N;i--;){
  stars[i].corrected_mag_ra= stars[i].corrected_ra_planefit + ( A1 * stars[i].mag + C1 );
  stars[i].corrected_mag_dec= stars[i].corrected_dec_planefit + ( A2 * stars[i].mag + C2 );
 }

 // *** Find local corrections  ***

 // Create a copy of the star catalog containing only the good ones matched with catalog
 only_good_starsmatched_with_catalog= malloc( N * sizeof( struct detected_star ) );
 if ( only_good_starsmatched_with_catalog == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for x(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };

 N_only_good= 0;
 for ( i= N; i--; ) {
  if ( stars[i].matched_with_astrometric_catalog != 1 )
   continue;
  if ( stars[i].good_star != 1 )
   continue;
  only_good_starsmatched_with_catalog[N_only_good]= stars[i];
  N_only_good++;
 }

// Option C (see MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION): only
// attempt the local, position-dependent correction when the frame carries
// enough catalog-matched stars to support it. A sparse field cannot give each
// target the >=5 matched neighbours the local correction needs, so we skip the
// whole stage and keep the global (plane-fit + magnitude) solution (the else
// branch below zeroes the local corrections).
 if ( N_only_good >= MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION ) {

// Parallelize the local corrections loop - each iteration is independent
// Each thread uses its own stack-allocated z1_local/z2_local arrays (max 502 elements needed)
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( j, i, N_good, target_x_pix, target_y_pix, target_ra, target_dec, cos_delta, \
                                  best_accuracy, best_search_radius, current_search_radius, distance, \
                                  current_accuracy_ra, current_accuracy_dec, current_accuracy, \
                                  best_local_correction_ra, best_local_correction_dec, \
                                  local_correction_ra, local_correction_dec, z1_local, z2_local )
#endif
#endif
 for ( j= 0; j < N; j++ ) {

  if ( process_only_stars_matched_with_catalog == 1 && stars[j].matched_with_astrometric_catalog != 1 )
   continue;
  // set target star
  // target_mag=stars[j].mag;
  target_x_pix= stars[j].x_pix;
  target_y_pix= stars[j].y_pix;
  target_ra= stars[j].ra_deg_measured;
  target_dec= stars[j].dec_deg_measured;
  cos_delta= stars[j].cos_dec_measured; // use precomputed value

  // try various corrections
  best_accuracy= 9980.0;    // 99.9*99.9;
  best_search_radius= 99.9; // just so we can distinguish if the value comes from a previous star or not
  N_good= 0;                // just in case
  // for(current_search_radius=search_radius;current_search_radius>0.05*search_radius;current_search_radius=current_search_radius-0.1*current_search_radius){
  for ( current_search_radius= search_radius; current_search_radius > 0.01 * search_radius; current_search_radius= current_search_radius - 0.1 * current_search_radius ) {
   // determine the best search radius for local correction
   // for(i=0,N_good=0;i<N;i++){
   N_good= 0;
   for ( i= N_only_good; i--; ) {
    // if( stars[i].matched_with_catalog!=1 )continue;
    // if( stars[i].good_star!=1 )continue;
    //  It turns out we should not make the serach box smaller than 500 pix, test on ../M31_ISON_test/M31-1-001-001_dupe-1.fts
    if ( fabs( target_x_pix - only_good_starsmatched_with_catalog[i].x_pix ) > 500 )
     continue; // a miserable attempt to optimize
    if ( fabs( target_y_pix - only_good_starsmatched_with_catalog[i].y_pix ) > 500 )
     continue; // a miserable attempt to optimize
    if ( fabs( target_dec - only_good_starsmatched_with_catalog[i].dec_deg_measured ) > current_search_radius )
     continue; // a miserable attempt to optimize
    //
    // if( target_mag<stars[i].mag-1.5 )continue;
    ///
    distance= compute_distance_on_sphere( only_good_starsmatched_with_catalog[i].ra_deg_measured, only_good_starsmatched_with_catalog[i].dec_deg_measured, target_ra, target_dec );
    if ( distance < current_search_radius ) {
     if ( only_good_starsmatched_with_catalog[i].x_pix == target_x_pix && only_good_starsmatched_with_catalog[i].y_pix == target_y_pix )
      continue; // the target star itself
     z1_local[N_good]= ra_diff_normalized_for_wraparound( only_good_starsmatched_with_catalog[i].catalog_ra, only_good_starsmatched_with_catalog[i].corrected_mag_ra );
     z2_local[N_good]= only_good_starsmatched_with_catalog[i].catalog_dec - only_good_starsmatched_with_catalog[i].corrected_mag_dec;
     N_good++;
     if ( N_good > 501 )
      break; // too many stars
     //}
    }
   }
   if ( N_good > 500 )
    continue; // too many stars
   ///
   /// EXPERIMENTAL attempt to avoid the situation that the initial value for the search radius is too small
   // if this is the first iteration
   if ( current_search_radius == search_radius && best_search_radius == 99.9 ) {
    if ( N_good < 10 )
     current_search_radius= 3.0 * current_search_radius;
   }
   ///
   // if( N_good<5 )break; // too few stars
   // remove_outliers_from_a_pair_of_arrays( z1_local, z2_local, &N_good);
   ///
   if ( N_good < 5 )
    break; // too few stars
   // if( N_good<10 )break; // too few stars
   current_accuracy_ra= gsl_stats_variance( z1_local, 1, N_good );
   // current_accuracy_ra=gsl_stats_sd(z1_local,1,N_good);
   // current_accuracy_ra=esimate_sigma_from_MAD_of_unsorted_data( z1_local, N_good);
   current_accuracy_dec= gsl_stats_variance( z2_local, 1, N_good );
   // current_accuracy_dec=gsl_stats_sd(z2_local,1,N_good);
   // current_accuracy_dec=esimate_sigma_from_MAD_of_unsorted_data( z2_local, N_good);
   // current_accuracy=sqrt(current_accuracy_ra*cos_delta*current_accuracy_ra*cos_delta+current_accuracy_dec*current_accuracy_dec);
   // current_accuracy=current_accuracy_ra*cos_delta*current_accuracy_ra*cos_delta+current_accuracy_dec*current_accuracy_dec;
   current_accuracy= current_accuracy_ra * cos_delta * cos_delta + current_accuracy_dec; // for gsl_stats_variance()
   if ( current_accuracy < best_accuracy ) {
    best_accuracy= current_accuracy;
    best_search_radius= current_search_radius;
   }
  }

  // fprintf(stderr,"############### DEBUG ###############\n");
  // fprintf(stderr,"%lf %lf\n",target_ra, target_dec);

  // determine the local correction using the best search radius
  N_good= 0;
  for ( i= N_only_good; i--; ) {
   // for(i=0,N_good=0;i<N;i++){
   //  if( stars[i].matched_with_catalog!=1 )continue;
   //  if( stars[i].good_star!=1 )continue;
   if ( fabs( target_x_pix - only_good_starsmatched_with_catalog[i].x_pix ) > 500 )
    continue; // a miserable attempt to optimize
   if ( fabs( target_y_pix - only_good_starsmatched_with_catalog[i].y_pix ) > 500 )
    continue; // a miserable attempt to optimize
   if ( fabs( target_dec - only_good_starsmatched_with_catalog[i].dec_deg_measured ) > best_search_radius )
    continue; // a miserable attempt to optimize
   //
   // if( target_mag<stars[i].mag-1.5 )continue;
   //
   distance= compute_distance_on_sphere( only_good_starsmatched_with_catalog[i].ra_deg_measured, only_good_starsmatched_with_catalog[i].dec_deg_measured, target_ra, target_dec );
   if ( distance < best_search_radius ) {
    if ( only_good_starsmatched_with_catalog[i].x_pix == target_x_pix && only_good_starsmatched_with_catalog[i].y_pix == target_y_pix )
     continue; // the target star itself
    // Wrap-normalized, like the first scan above: a raw difference across
    // the RA=0/360 seam contributes ~+-360 deg to the correction MEAN and
    // wrecks the corrected positions of every target near the seam (found
    // via the TICA TESS zero-RA test: the deepened 5000-star matched pool
    // made cross-seam pairs common enough to lose a real asteroid there)
    z1_local[N_good]= ra_diff_normalized_for_wraparound( only_good_starsmatched_with_catalog[i].catalog_ra, only_good_starsmatched_with_catalog[i].corrected_mag_ra );
    z2_local[N_good]= only_good_starsmatched_with_catalog[i].catalog_dec - only_good_starsmatched_with_catalog[i].corrected_mag_dec;
    N_good++;
    if ( N_good > 501 )
     break; // too many stars
    // fprintf(stderr,"%lf %lf\n",only_good_starsmatched_with_catalog[i].ra_deg_measured,only_good_starsmatched_with_catalog[i].dec_deg_measured);
   }
  }
  // exit(1);

  /// Somehow this seems very dangerous
  // remove_outliers_from_a_pair_of_arrays( z1_local, z2_local, &N_good);
  ///

  if ( N_good >= 3 ) {

   best_local_correction_ra= gsl_stats_mean( z1_local, 1, N_good );
   best_local_correction_dec= gsl_stats_mean( z2_local, 1, N_good );

   /*
   gsl_sort(z1_local,1,N_good);
   gsl_sort(z2_local,1,N_good);
   best_local_correction_ra=gsl_stats_median_from_sorted_data(z1_local,1,N_good);
   best_local_correction_dec=gsl_stats_median_from_sorted_data(z2_local,1,N_good);
*/
  } else {
   // fprintf(stderr,"DEBUG: best_accuracy=%lf best_search_radius=%lf (arcmin)\n",best_accuracy,best_search_radius*60);
   best_local_correction_ra= 0.0;
   best_local_correction_dec= 0.0;
   best_accuracy= 9998.0;
  }

  // fprintf(stderr,"DEBUG: best_accuracy=%lf best_search_radius=%lf stars[j].matched_with_catalog=%d best_local_correction_ra=%lf best_local_correction_dec=%lf\n",best_accuracy*3600,best_search_radius,stars[j].matched_with_catalog,best_local_correction_ra*3600,best_local_correction_dec*3600);

  local_correction_ra= best_local_correction_ra;
  local_correction_dec= best_local_correction_dec;

  // save the determined value of the local correction for this star
  stars[j].local_correction_ra= local_correction_ra;
  stars[j].local_correction_dec= local_correction_dec;
  //  If no correction was applied
  if ( best_accuracy > 9000 ) {
   stars[j].estimated_local_correction_accuracy= 0.0;
   // Emergency! No correction computed!
  } else {
   stars[j].estimated_local_correction_accuracy= sqrt( best_accuracy ) / c4( N_good );
  }

 } // for(j=0;j<N;j++){
 //}
 } else {
  // Field too sparse for a local correction: zero it so the positions fall
  // back to the global (plane-fit + magnitude) solution, and let the accuracy
  // estimation below report the plate accuracy from the matched-star residuals.
  fprintf( stderr, "Local astrometric correction skipped: only %d catalog-matched stars on the frame (need >= %d for a position-dependent correction); using the global (plane-fit + magnitude) plate solution.\n", N_only_good, MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION );
  for ( j= 0; j < N; j++ ) {
   stars[j].local_correction_ra= 0.0;
   stars[j].local_correction_dec= 0.0;
   stars[j].estimated_local_correction_accuracy= 0.0;
  }
 } // if ( N_only_good >= MIN_MATCHED_STARS_FOR_LOCAL_ASTROMETRIC_CORRECTION )
 free( only_good_starsmatched_with_catalog );

// Taken out of the above for cycle so we can parallelize these actions
#ifdef VAST_ENABLE_OPENMP
#ifdef _OPENMP
#pragma omp parallel for private( j )
#endif
#endif
 for ( j= 0; j < N; j++ ) {
  // Apply previously determined local corrections to each star
  stars[j].corrected_ra_local= stars[j].corrected_mag_ra + stars[j].local_correction_ra;
  // keep RA in [0,360) for stars right at the RA=0/360 seam
  if ( stars[j].corrected_ra_local < 0.0 )
   stars[j].corrected_ra_local= stars[j].corrected_ra_local + 360.0;
  if ( stars[j].corrected_ra_local >= 360.0 )
   stars[j].corrected_ra_local= stars[j].corrected_ra_local - 360.0;
  stars[j].corrected_dec_local= stars[j].corrected_mag_dec + stars[j].local_correction_dec;
  // Clean-up outliers
  if ( stars[j].matched_with_astrometric_catalog == 1 ) {
   distance= compute_distance_on_sphere( stars[j].corrected_ra_local, stars[j].corrected_dec_local, stars[j].catalog_ra, stars[j].catalog_dec );
   if ( distance > catalog_search_parameters->search_radius_second_step_deg )
    stars[j].matched_with_astrometric_catalog= 0;
  }
  //
 }

 // Estimate accuracy
 n_matched_entering= 0;
 for ( j= 0; j < N; j++ ) {
  if ( stars[j].matched_with_astrometric_catalog == 1 ) {
   n_matched_entering++;
  }
 }
 for ( i= 0, j= 0; j < N; j++ ) {
  if ( stars[j].estimated_local_correction_accuracy != 0.0 ) {
   z1[i]= stars[j].estimated_local_correction_accuracy;
   i++;
  }
 }
 fprintf( stderr, "Accuracy estimation diagnostic: %d matched stars entering correct_measured_positions(), %d with non-zero local correction accuracy\n", n_matched_entering, i );
 if ( i == 0 ) {
  // Option A: no local correction accuracy is available - either the field was
  // too sparse and the local correction stage was skipped above (Option C), or
  // the annealing loop found no target with enough neighbours. The positions
  // have gracefully fallen back to the global (plane-fit + magnitude) solution
  // (corrected_?_local == corrected_mag_?). A sparse-but-clean solution is
  // perfectly usable, so instead of failing, report the plate accuracy from the
  // residuals of the matched stars against the catalog. The >60" upper sanity
  // gate below still rejects a genuinely broken solution.
  for ( i= 0, j= 0; j < N; j++ ) {
   if ( stars[j].matched_with_astrometric_catalog == 1 ) {
    z1[i]= compute_distance_on_sphere( stars[j].corrected_ra_local, stars[j].corrected_dec_local, stars[j].catalog_ra, stars[j].catalog_dec );
    i++;
   }
  }
  if ( i == 0 ) {
   fprintf( stderr, "ERROR: no catalog-matched stars remain after the correction - cannot estimate the plate solution accuracy.\n" );
   free( x );
   free( y );
   free( z1 );
   free( z2 );
   return 1;
  }
  fprintf( stderr, "Local correction unavailable for this sparse field - reporting the plate solution accuracy from the residuals of %d matched stars against the catalog.\n", i );
 }
#if USE_GSL_MEDIAN
 // O(n log n) sort-based median
 gsl_sort( z1, 1, i );
 estimated_output_accuracy_of_the_plate_solution_arcsec= 3600 * gsl_stats_median_from_sorted_data( z1, 1, i );
#else
 // O(n) quickselect-based median
 estimated_output_accuracy_of_the_plate_solution_arcsec= 3600 * quickselect_median_double( z1, i );
#endif
 fprintf( stderr, "Estimated accuracy of the plate solution: %.2lf\" \n", estimated_output_accuracy_of_the_plate_solution_arcsec );

 free( x );
 free( y );
 free( z1 );
 free( z2 );

 // Check if the estimated accuracy is unreallistically large
 if ( estimated_output_accuracy_of_the_plate_solution_arcsec > 60.0 ) {
  fprintf( stderr, "ERROR: the estimated accuracy of the plate solution seems unrealistically large!\nSomething is very wrong!\nDoes the image have *many* hot pixels that are incorrectly identified as stats?\n" );
  return 1;
 }
 // Check if the estimated accuracy is unreallistically small
 if ( estimated_output_accuracy_of_the_plate_solution_arcsec <= 0.0 ) {
  fprintf( stderr, "ERROR: the estimated accuracy of the plate solution seems unrealistically small!\nSomething is very wrong!\n" );
  return 1;
 }

 return 0;
}

// Ask the kernel to terminate this process if its parent dies.
//
// solve_plate_with_UCAC5 is routinely launched by a wrapper/parent (e.g. a
// forced-photometry request handled by unmw's coord_forced_photometry.py).
// If that parent is killed -- say its own timeout fires -- the orphaned
// solve_plate_with_UCAC5 is simply reparented to init: orphaning does NOT
// deliver any signal, so nothing tells it to stop. Its heavy phase (UCAC5
// matching / local correction / polynomial fit on very crowded wide fields)
// does essentially no I/O on the captured stdout/stderr pipe, so it also never
// trips SIGPIPE/EOF that might otherwise stop it. The result is a process that
// keeps burning a full CPU core for hours/days.
//
// PR_SET_PDEATHSIG makes the kernel send us SIGTERM the moment our parent
// terminates, so we die promptly instead of lingering. This is Linux-specific;
// on other platforms it is a no-op and we rely on the caller's own timeout
// (which kills the whole process group) for cleanup.
//
// A parent PID of 1 does not mean that the parent is gone: the parent may be
// PID 1 itself, for example a script started as the main command of a Docker
// container ('docker run image util/examples/test_vast.sh'). Treating that as
// orphaning made every direct call of solve_plate_with_UCAC5 from such a script
// fail. So we remember the parent we started with and only exit if it changes.
// This is called first thing in main(), so the window in which an orphaning
// would go unnoticed is the program start-up; the caller's own timeout covers it.
static void exit_when_parent_dies( void ) {
#if defined( __linux__ )
 pid_t parent_pid;
 parent_pid= getppid();
 if ( prctl( PR_SET_PDEATHSIG, SIGTERM ) != 0 ) {
  // Non-fatal: we just lose this safety net.
  fprintf( stderr, "solve_plate_with_UCAC5: WARNING: prctl(PR_SET_PDEATHSIG) failed -- parent-death watchdog not armed\n" );
  return;
 }
 // Race: the parent may have died between the getppid() call above and the
 // prctl() call, in which case the death signal was never scheduled and we have
 // been reparented (to init or to a subreaper). Re-check and self-terminate if so.
 if ( getppid() != parent_pid ) {
  fprintf( stderr, "solve_plate_with_UCAC5: parent died during startup -- exiting\n" );
  _exit( EXIT_FAILURE );
 }
#endif
}


// ----------------------------------------------------------------------
// UCAC5-based TAN-SIP refit.
//
// solve-field fits its SIP distortion polynomial using only the stars of
// the index containing the matching quad, which on wide dense fields is a
// sparse and non-uniform subset - the fit often fails silently (leaving a
// TAN-only header) or blows up in one image corner. At this point of the
// program we hold something far better: hundreds of UCAC5 cross-matches
// distributed uniformly over the frame. The functions below refit the
// full TAN-SIP solution (CRVAL shift + CD matrix + SIP polynomial of
// VAST_SIP_REFIT_ORDER, default 3) from those matches by direct linear
// least squares in intermediate TAN coordinates, with iterative
// MAD-clipping. The refit solution replaces the header WCS ONLY when its
// clipped residual RMS improves on the original solution, so images that
// are already well solved are never degraded. Set
// VAST_DISABLE_UCAC5_SIP_REFIT=1 to turn the refit off entirely.
// Measured on the Cas-02 NMW-TTU test frame: 2.5 arcsec TAN-only ->
// 0.41 arcsec order-3 SIP, uniform over the frame, tripling the number of
// Tycho-2 calibration matches relative to the best solve-field solution.
// ----------------------------------------------------------------------

#define SIP_REFIT_MIN_MATCHED_STARS 100
#define SIP_REFIT_MAX_ORDER 5
#define SIP_REFIT_CLIP_ITERATIONS 5
#define SIP_REFIT_INVERSE_GRID 25
// The refit must beat the original solution by this factor to be applied.
// The margin keeps solutions stable across repeated runs: refitting an
// already-refit (or otherwise good) image yields rms_after ~= rms_before,
// and without the margin the header would be rewritten on every run -
// bad for reference images living in a shared directory that concurrent
// pipeline runs may process at the same time.
#define SIP_REFIT_MIN_IMPROVEMENT_FACTOR 0.9
// If the corrected catalog wins, require at least a twofold improvement
// over the saved WCS (overall AND worst region) to repair the header alone.
// Leave marginal cases and already good headers alone on repeated runs.
#define SIP_REFIT_HEADER_ONLY_FACTOR 0.5
#define SIP_REFIT_HEADER_ONLY 3
// Frame-coverage requirement. A high-order polynomial fitted on catalog
// matches that all sit in one part of the frame interpolates well where the
// stars are and extrapolates wildly where they are not, so the frame-wide
// robust RMS can improve a lot while a star-poor corner gets much worse.
// Seen on the NMW-STL plate-solve-failure test reference image: 6 and 9
// matches in the two lower quadrants against 194 and 223 in the upper ones;
// after the refit the lower-left residual went from 26.9 to 30.1 arcsec and
// the lower-right one from 29.9 to 57.5 arcsec while the frame-wide robust
// RMS improved from 5.8 to 2.2 arcsec - enough for the (spatially blind)
// calibration-star yield check to stop reporting the broken solution.
// Every quadrant must therefore hold at least this many matches AND at
// least this share of the average per-quadrant count.
#define SIP_REFIT_MIN_MATCHED_STARS_PER_QUADRANT 10
#define SIP_REFIT_MIN_QUADRANT_SHARE 0.25
// When the SIP order is chosen from the data, a higher order is accepted
// only if it improves the robust residual by more than this factor. Optics
// with little real distortion (wide-field camera lenses) fit noise into the
// extra terms and blow up towards the frame edges, so the simpler model is
// preferred unless the data clearly ask for the more complex one.
#define SIP_REFIT_HIGHER_ORDER_GAIN 0.95
// Order 5 joins the order scan only when at least this many UCAC5 matches
// constrain its 2x21 coefficients (order 4 is deliberately never tried: on
// the NMW-TTU optics it never measurably beats order 3, while order 5 does)
#define SIP_REFIT_MIN_MATCHES_FOR_ORDER5 1000

// The outer annulus: a fifth region judged alongside the four quadrants.
// A quadrant covers a quarter of the frame, so a defect confined to the
// extreme corners is a couple of percent of its stars and cannot move a
// median-based quadrant statistic - while being the largest astrometric
// error on the frame. Measured on NMW-TexasTech Cyg-05-Q2b1x1 2026-09-11:
// the delivered order-3 solution left 2.5-3.1 arcsec median residual in the
// extreme upper-left and lower-left corners against 0.50 arcsec along the
// middle of the left edge, while all four quadrant values sat at 0.39-0.58
// arcsec and the order-5 fit that removes the defect was rejected because it
// moved the worst quadrant by only 1.7 percent. Scoring the same fits on the
// worst of the four quadrants PLUS this annulus turns that into a 26 percent
// improvement, which clears the usual margin without changing it.
// The annulus deliberately OVERLAPS the quadrants - a star may be counted in
// both. The quadrants keep their guarding role unchanged: the statistic is a
// maximum over the five regions, so any region that degrades still blocks the
// refit.
#define SIP_REFIT_OUTER_ANNULUS_RADIUS_FRACTION 0.75
// ... but only when the annulus holds enough stars for a median-based
// statistic to mean anything. Below this it is skipped and the metric falls
// back to the worst of the four quadrants, so small or sparse fields behave
// exactly as before.
#define SIP_REFIT_MIN_STARS_IN_OUTER_ANNULUS 30
// Rescue of a refused refit. The quality gate judges a refit on the catalog
// pairs made BEFORE it, through the solution it is meant to replace. When
// that solution is badly off in one region - a TAN-only solve-field solution
// on a wide field, see the silently-failed-tweak guard in util/identify.sh -
// the stars there were paired with wrong catalog neighbours. A refit fitted
// to the frame as a whole then shows a tiny overall residual but an enormous
// worst-region one (the wrong pairs), and the gate refuses it, leaving the
// bad solution in place. That signature - overall residual well below a
// pixel while the solution being kept is off by more than a pixel - is the
// rescue trigger: the caller (main()) applies the refit provisionally,
// re-matches the catalog through it, refits once more on the corrected pairs
// and keeps the result only if it beats the solution it replaced on the usual
// worst-region gate, restoring the original header and pairs otherwise.
// Among the candidate orders the LOWEST one whose overall residual passes is
// taken: into a region with no good anchors the polynomial is an
// extrapolation, and a lower order extrapolates more gently.
// Measured on the NMW-TexasTech Cas-04-Q2b1x1 frame 0094 of 2026-09-30
// (5.9 arcsec/pix): kept baseline 19.0 arcsec (10.8 in the bad quadrant),
// order-3 trial 0.52 arcsec overall but 69 arcsec in that quadrant; after the
// provisional apply the re-match found 4735 pairs and the second refit gave
// 0.56 arcsec with the worst region at 0.85 arcsec.
#define SIP_REFIT_RESCUE_MAX_RMS_PIX 0.5
#define SIP_REFIT_RESCUE_MIN_BASELINE_PIX 1.0
// The post-refit catalog re-match + refit cycle (see main()) is repeated
// until the solution settles - a refit that moves no more detected stars
// than SIP_REFIT_SETTLE_MAX_MOVED_PER_PAIR times the number of catalog pairs
// by more than SIP_REFIT_SETTLE_RADIUS_FRACTION of the re-match radius - up to
// SIP_REFIT_MAX_REMATCH_CYCLES catalog passes; the loop always ends with
// pairs matched through the solution that is kept. One cycle was not enough: a
// refit (the provisional rescue one, or a first refit that is merely better
// than a bad start) can still be off by tens of arcsec in one region, so the
// few-arcsec re-match pairs no star there; the next refit, fitted without
// that region, then fixes the header - but with a single cycle the pair
// set, the WCS_QUALITY_DIAG counts, the residual file and the output
// catalog kept describing the hole. NMW-TexasTech Cyg-04-Q2b1x1 0078 of
// 2026-10-05: 4284 pairs and n_q4=662 were reported for a header that
// actually matched 4778 UCAC5 stars with n_q4=998, which raised a false
// 'large change in astrometric-star counts' ERROR in the transient
// pipeline and refused the source-monitoring measurements of that field.
// A normal frame, whose first refit is already good, still costs exactly
// one re-match: the refit on the re-matched pairs then moves the stars by
// hundredths of an arcsec and the solution counts as settled at once.
// The first version of this loop judged convergence by the change of the
// TOTAL pair count, which a frame can keep small while its pairs are
// redistributed: NMW-TexasTech Cyg-05-Q1b1x1 0037 of 2026-10-08 went
// 4169 -> 4299 pairs (+3.1%) on the first re-match while the refit on them
// moved 9827 of 50544 stars by more than 1 arcsec (up to 26 arcsec in the
// upper-right corner, where the first refit had extrapolated); the loop
// stopped there and reported n_q4=648 instead of 1006, raising the same
// false 'large change in astrometric-star counts' ERROR it was written to
// prevent. Measured on that frame, the refits of the following cycles moved
// 1421 stars (up to 5.6 arcsec) and then none (at most 0.34 arcsec); on its
// sibling 0036, a normal frame, the refit on the re-matched pairs moved no
// star by more than 0.016 arcsec.
// The moved stars are counted over ALL detections, matched or not, because a
// hole in the pair set is exactly where no matched star can show the shift;
// their number is compared with the number of pairs, which bounds how many
// pairs a re-match could change (1% here) independently of how many faint
// detections the SExtractor pass produced or how dense the field is.
#define SIP_REFIT_MAX_REMATCH_CYCLES 4
#define SIP_REFIT_SETTLE_RADIUS_FRACTION 0.333
#define SIP_REFIT_SETTLE_MAX_MOVED_PER_PAIR 0.01
// A rescue is only a success if the pairs it ends with still cover the
// frame: every quadrant must keep at least this fraction of the pairs the
// initial matching had there. The worst-region gate alone judges the pairs
// that exist, so a provisional solution that is tens of arcsec off in one
// quadrant - where the few-arcsec re-match then pairs nothing and the next
// refit is refused for lack of coverage - would pass it on the three good
// quadrants and keep a header that is badly wrong in the fourth
// (NMW-TexasTech Aql-01-Q2b1x1 0052, 2026-10-01: 166 of 385 q4 pairs left,
// worst region 51 arcsec there). Such a rescue is reported as a refusal
// (SIP_REFIT_REJECTED with the original bad baseline) so that the caller
// can re-solve the plate instead. Calibration on the 2026-10-01..05
// NMW-TexasTech rescues replayed offline: every quadrant of a genuinely
// recovered frame kept at least 96% of its initial pairs (the few-arcsec
// re-match drops only the wrong pairs of the wide initial matching), while
// the unmeasured quadrants of the five frames that had to be refused kept
// 23-51% (Cas-04-Q2b1x1 0129 of 2026-10-04: 479 of 934). 0.7 sits between
// the two groups with a margin on both sides.
#define SIP_REFIT_RESCUE_MIN_QUADRANT_RETENTION 0.7

// Gnomonic (TAN) projection of ra,dec (deg) about a0,d0 (rad) to xi,eta (deg)
static void sip_refit_tan_project( double ra_deg, double dec_deg, double a0_rad, double d0_rad, double *xi_deg, double *eta_deg ) {
 double a, d, da, den;
 a= ra_deg * M_PI / 180.0;
 d= dec_deg * M_PI / 180.0;
 da= a - a0_rad;
 den= sin( d ) * sin( d0_rad ) + cos( d ) * cos( d0_rad ) * cos( da );
 ( *xi_deg )= ( cos( d ) * sin( da ) / den ) * 180.0 / M_PI;
 ( *eta_deg )= ( ( sin( d ) * cos( d0_rad ) - cos( d ) * sin( d0_rad ) * cos( da ) ) / den ) * 180.0 / M_PI;
 return;
}

static void sip_refit_tan_deproject( double xi_deg, double eta_deg, double a0_rad, double d0_rad, double *ra_deg, double *dec_deg ) {
 double X, Y, den, a, d;
 X= xi_deg * M_PI / 180.0;
 Y= eta_deg * M_PI / 180.0;
 den= cos( d0_rad ) - Y * sin( d0_rad );
 a= a0_rad + atan2( X, den );
 d= atan( ( sin( d0_rad ) + Y * cos( d0_rad ) ) / sqrt( X * X + den * den ) );
 ( *ra_deg )= a * 180.0 / M_PI;
 if ( ( *ra_deg ) < 0.0 )
  ( *ra_deg )= ( *ra_deg ) + 360.0;
 if ( ( *ra_deg ) >= 360.0 )
  ( *ra_deg )= ( *ra_deg ) - 360.0;
 ( *dec_deg )= d * 180.0 / M_PI;
 return;
}

// Fill row[] with the 2D monomials us^i * vs^j, i+j <= deg, in a fixed order.
// Returns the number of terms.
static int sip_refit_monomials( double us, double vs, int deg, double *row ) {
 int total, i, k;
 double pu, pv;
 int j;
 k= 0;
 for ( total= 0; total <= deg; total++ ) {
  for ( i= 0; i <= total; i++ ) {
   j= total - i;
   pu= pow( us, (double)i );
   pv= pow( vs, (double)j );
   row[k]= pu * pv;
   k++;
  }
 }
 return k;
}

// Robust (MAD-clipped) RMS of the input values; does not modify the input.
// Note on the clipping threshold: sigma_from_mad below is the standard
// deviation ESTIMATED from the median absolute deviation (MAD scaled by
// 1.4826), not the raw MAD, so "median + 3.0 * sigma_from_mad" is a 3 sigma
// cut and not a 3 MAD cut. This clip defines what the reported robust RMS
// means, so it is deliberately kept at 3 sigma: loosening it here would
// inflate every reported number and silently shift all the acceptance ratios.
// The clip that selects the stars the model is FITTED to is a separate one,
// inside refit_sip_from_catalog_matches().
static double sip_refit_robust_rms( double *values, int n ) {
 double *work;
 double median, sigma_from_mad, threshold, sum;
 int i, nkept;
 if ( n < 3 )
  return -1.0;
 work= (double *)malloc( n * sizeof( double ) );
 if ( work == NULL )
  return -1.0;
 for ( i= 0; i < n; i++ )
  work[i]= values[i];
 gsl_sort( work, 1, n );
 median= gsl_stats_median_from_sorted_data( work, 1, n );
 for ( i= 0; i < n; i++ )
  work[i]= fabs( values[i] - median );
 gsl_sort( work, 1, n );
 sigma_from_mad= 1.4826 * gsl_stats_median_from_sorted_data( work, 1, n );
 if ( sigma_from_mad < 0.05 )
  sigma_from_mad= 0.05;
 threshold= median + 3.0 * sigma_from_mad;
 sum= 0.0;
 nkept= 0;
 for ( i= 0; i < n; i++ ) {
  if ( values[i] < threshold ) {
   sum= sum + values[i] * values[i];
   nkept++;
  }
 }
 free( work );
 if ( nkept < 3 )
  return -1.0;
 return sqrt( sum / (double)nkept );
}

// Worst-REGION robust RMS of the residuals: the same MAD-clipped RMS as
// sip_refit_robust_rms(), computed over five overlapping regions - the four
// image quadrants (same quadrant convention as print_wcs_quality_diagnostic())
// and the outer annulus - and maximized over the regions with enough stars.
// This is the minimax quality metric the SIP order selection and the
// keep-if-better guard judge on.
// The QUADRANTS catch a fit that is excellent in three quadrants but blows up
// in the fourth: such a fit must lose to a uniformly acceptable one. The
// overall MAD-clipped RMS alone is blind to exactly that failure - on the
// Cyg-08 single-frame reference an order-5 fit reached 0.53 arcsec clipped
// overall while one quadrant sat at 145 arcsec (the clipping silently
// discarded the bad quadrant's stars).
// The ANNULUS catches the opposite blind spot: a defect confined to the
// extreme corners is only a couple of percent of a quadrant's stars and
// cannot move a median-based quadrant statistic, however large it is. See
// the comment at SIP_REFIT_OUTER_ANNULUS_RADIUS_FRACTION.
// Regions with too few stars are skipped (5 for a quadrant,
// SIP_REFIT_MIN_STARS_IN_OUTER_ANNULUS for the annulus); if no region has
// enough, the overall robust RMS is returned as a fallback.
// outer_annulus_rms_out (may be NULL): the annulus value on its own, for the
// log - -1.0 when the annulus held too few stars and was skipped.
static double sip_refit_worst_region_robust_rms( double *sep_values, double *x_pix_values, double *y_pix_values, int n, double img_cx, double img_cy, double *outer_annulus_rms_out ) {
 double *quadrant_scratch;
 double worst, quadrant_rms, annulus_rms;
 double half_diagonal_pix, annulus_inner_radius_pix, dx_pix, dy_pix;
 int q, i, n_in_quadrant, q_of_star, n_in_annulus;

 if ( outer_annulus_rms_out != NULL )
  *outer_annulus_rms_out= -1.0;
 if ( n < 1 )
  return -1.0;
 quadrant_scratch= (double *)malloc( (size_t)n * sizeof( double ) );
 if ( quadrant_scratch == NULL )
  return -1.0;
 worst= -1.0;
 for ( q= 0; q < 4; q++ ) {
  n_in_quadrant= 0;
  for ( i= 0; i < n; i++ ) {
   if ( x_pix_values[i] < img_cx ) {
    q_of_star= ( y_pix_values[i] < img_cy ) ? 0 : 2;
   } else {
    q_of_star= ( y_pix_values[i] < img_cy ) ? 1 : 3;
   }
   if ( q_of_star != q ) {
    continue;
   }
   quadrant_scratch[n_in_quadrant]= sep_values[i];
   n_in_quadrant++;
  }
  if ( n_in_quadrant < 5 ) {
   continue;
  }
  quadrant_rms= sip_refit_robust_rms( quadrant_scratch, n_in_quadrant );
  if ( quadrant_rms > worst ) {
   worst= quadrant_rms;
  }
 }

 // The fifth region: the outer annulus, overlapping the quadrants.
 // The image centre passed in is NAXIS/2, so the distance from it to a frame
 // corner is the half-diagonal.
 half_diagonal_pix= sqrt( img_cx * img_cx + img_cy * img_cy );
 annulus_inner_radius_pix= SIP_REFIT_OUTER_ANNULUS_RADIUS_FRACTION * half_diagonal_pix;
 n_in_annulus= 0;
 for ( i= 0; i < n; i++ ) {
  dx_pix= x_pix_values[i] - img_cx;
  dy_pix= y_pix_values[i] - img_cy;
  if ( sqrt( dx_pix * dx_pix + dy_pix * dy_pix ) < annulus_inner_radius_pix ) {
   continue;
  }
  quadrant_scratch[n_in_annulus]= sep_values[i];
  n_in_annulus++;
 }
 if ( n_in_annulus >= SIP_REFIT_MIN_STARS_IN_OUTER_ANNULUS ) {
  annulus_rms= sip_refit_robust_rms( quadrant_scratch, n_in_annulus );
  if ( outer_annulus_rms_out != NULL )
   *outer_annulus_rms_out= annulus_rms;
  if ( annulus_rms > worst ) {
   worst= annulus_rms;
  }
 }

 free( quadrant_scratch );
 if ( worst <= 0.0 ) {
  return sip_refit_robust_rms( sep_values, n );
 }
 return worst;
}

// Additional safeguard for a header-only repair. Compare the same pairs
// in each populated cell of the WCS_HEADER_DIAG grid. The worst quadrant
// can improve even if one corner gets worse. Stars in bad_region.lst were
// excluded before matching, so a masked cell may have no usable pairs.
// Require at least one well-sampled cell in each quadrant.
static int sip_refit_header_cells_not_worse( int order, double *before, double *after, double *x, double *y, int n, double width, double height ) {
 double *work, old_rms, new_rms;
 int cell, i, count, checked[4]= { 0, 0, 0, 0 };
 work= (double *)malloc( 2 * (size_t)n * sizeof( double ) );
 if ( work == NULL ) return 0;
 for ( cell= 0; cell < 16; cell++ ) {
  count= 0;
  for ( i= 0; i < n; i++ ) {
   if ( !( x[i] >= 0 && x[i] < width && y[i] >= 0 && y[i] < height ) ) continue;
   if ( (int)( 4.0 * x[i] / width ) + 4 * (int)( 4.0 * y[i] / height ) != cell ) continue;
   work[count]= before[i];
   work[n + count]= after[i];
   count++;
  }
  if ( count < SIP_REFIT_MIN_MATCHED_STARS_PER_QUADRANT ) continue;
  old_rms= sip_refit_robust_rms( work, count );
  new_rms= sip_refit_robust_rms( work + n, count );
  if ( !( isfinite( old_rms ) && old_rms > 0.0 && new_rms > 0.0 && new_rms <= old_rms ) ) {
   fprintf( stderr, "SIP_REFIT: order %d fails the header-only check in cell %d of 16 (%d pairs, robust RMS %.3lf -> %.3lf arcsec)\n", order, cell + 1, count, old_rms, new_rms );
   free( work );
   return 0;
  }
  checked[( cell % 4 ) / 2 + 2 * ( cell / 8 )]= 1;
 }
 free( work );
 return checked[0] && checked[1] && checked[2] && checked[3];
}

// Delete a FITS header keyword if present (ignoring 'not found' errors)
static void sip_refit_delete_key( fitsfile *fptr, char *keyname, int *status ) {
 int key_status;
 if ( *status != 0 ) {
  return;
 }
 key_status= 0;
 fits_delete_key( fptr, keyname, &key_status );
 if ( key_status != 0 && key_status != KEY_NO_EXIST ) {
  *status= key_status;
 }
 return;
}

// Information exchanged with the caller about a refit that the quality gate
// refused but that looks rescuable (see SIP_REFIT_RESCUE_MAX_RMS_PIX).
// Filled by refit_sip_from_catalog_matches() when it returns 2; the caller
// passes it back for the provisional (accept_if_not_worse == 2) pass.
struct sip_refit_rescue_info {
 int rescue_order;               // SIP order to apply provisionally, -1 = nothing to rescue
 double worstq_baseline_arcsec;  // worst-region robust RMS of the solution being kept
 double rms_baseline_arcsec;     // overall robust RMS of the solution being kept
 double rescue_trial_rms_arcsec; // overall robust RMS of the rescue candidate
 int nmatched;                   // catalog pairs the refused refit was fitted to
 double img_center_x;            // NAXIS1/2 and NAXIS2/2 - the region split the gate uses
 double img_center_y;
};

// The machine-readable line the calling pipeline keys on when the refit is
// refused and the solution being kept is bad, see the comment where it is
// printed. basename() may modify its argument, so it gets a private copy;
// the name is formed exactly as in the WCS_QUALITY_DIAG line so the two can
// be matched up by the pipeline.
static void print_sip_refit_rejected_line( char *fits_image_filename, double worstq_baseline, double rms_baseline, int nmatched ) {
 char image_basename_for_refit_log[FILENAME_LENGTH];
 strncpy( image_basename_for_refit_log, fits_image_filename, sizeof( image_basename_for_refit_log ) - 1 );
 image_basename_for_refit_log[sizeof( image_basename_for_refit_log ) - 1]= '\0';
 fprintf( stderr, "SIP_REFIT_REJECTED: file=%s worst_region_rms_kept=%.3lf arcsec robust_rms_kept=%.3lf arcsec matched=%d\n", basename( image_basename_for_refit_log ), worstq_baseline, rms_baseline, nmatched );
 return;
}

// Worst-region robust RMS (the gate metric) of the catalog pairs under the
// solution the stars currently carry, taken on the corrected_mag chain - the
// same chain the gate judges its baseline on. For the rescue decision in
// main(). Returns -1.0 if it cannot be computed.
static double worst_region_rms_of_current_pairs( struct detected_star *stars, int N, double img_cx, double img_cy ) {
 double *sep_arcsec;
 double *x_pix;
 double *y_pix;
 int i, n;
 double cosd, dra, worst;
 sep_arcsec= (double *)malloc( (size_t)N * sizeof( double ) );
 x_pix= (double *)malloc( (size_t)N * sizeof( double ) );
 y_pix= (double *)malloc( (size_t)N * sizeof( double ) );
 if ( sep_arcsec == NULL || x_pix == NULL || y_pix == NULL ) {
  if ( sep_arcsec != NULL )
   free( sep_arcsec );
  if ( x_pix != NULL )
   free( x_pix );
  if ( y_pix != NULL )
   free( y_pix );
  return -1.0;
 }
 n= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog != 1 ) {
   continue;
  }
  cosd= cos( stars[i].catalog_dec * M_PI / 180.0 );
  dra= ra_diff_normalized_for_wraparound( stars[i].corrected_mag_ra, stars[i].catalog_ra );
  sep_arcsec[n]= 3600.0 * sqrt( dra * cosd * dra * cosd + ( stars[i].corrected_mag_dec - stars[i].catalog_dec ) * ( stars[i].corrected_mag_dec - stars[i].catalog_dec ) );
  x_pix[n]= stars[i].x_pix;
  y_pix[n]= stars[i].y_pix;
  n++;
 }
 worst= -1.0;
 if ( n > 0 ) {
  worst= sip_refit_worst_region_robust_rms( sep_arcsec, x_pix, y_pix, n, img_cx, img_cy, NULL );
 }
 free( sep_arcsec );
 free( x_pix );
 free( y_pix );
 return worst;
}

// Byte-for-byte file copy, for the backup of the plate-solved image before a
// provisional refit. Returns 0 on success; a partial copy is removed.
static int copy_file_bytes( const char *source_filename, const char *destination_filename ) {
 FILE *source_file;
 FILE *destination_file;
 char *buffer;
 size_t bytes_read;
 int copy_failed;
 buffer= (char *)malloc( 1048576 );
 if ( buffer == NULL ) {
  return 1;
 }
 source_file= fopen( source_filename, "rb" );
 if ( source_file == NULL ) {
  free( buffer );
  return 1;
 }
 destination_file= fopen( destination_filename, "wb" );
 if ( destination_file == NULL ) {
  fclose( source_file );
  free( buffer );
  return 1;
 }
 copy_failed= 0;
 while ( ( bytes_read= fread( buffer, 1, 1048576, source_file ) ) > 0 ) {
  if ( bytes_read != fwrite( buffer, 1, bytes_read, destination_file ) ) {
   copy_failed= 1;
   break;
  }
 }
 if ( ferror( source_file ) ) {
  copy_failed= 1;
 }
 fclose( source_file );
 if ( 0 != fclose( destination_file ) ) {
  copy_failed= 1;
 }
 free( buffer );
 if ( copy_failed == 1 ) {
  unlink( destination_filename );
  return 1;
 }
 return 0;
}

// The main refit routine, see the block comment above.
// Returns 0 if the catalog refit was applied (header updated unless a
// symlink, stars[] recomputed from the new solution), 1 on rejection (original solution
// kept untouched), 2 if it was refused but looks rescuable - nothing is
// touched in that case either, and rescue (which must then be non-NULL)
// describes the candidate, see SIP_REFIT_RESCUE_MAX_RMS_PIX.
// SIP_REFIT_HEADER_ONLY updates the FITS and .wcscat but leaves stars[]
// and its catalog matches intact. No re-match is needed in this case.
// Returns -1 on a failed publication/rollback that needs the caller to abort.
// accept_if_not_worse: 0 = the refit must beat the solution it replaces by
// the usual margin (SIP_REFIT_MIN_IMPROVEMENT_FACTOR); 1 = the post-re-match
// pass, accepted whenever it is not worse (the pairs it is fitted to are the
// corrected ones, so a fit with more anchors is preferred at equal quality);
// 2 = the provisional rescue pass: the order given in rescue->rescue_order is
// applied without any gate, the caller judges the outcome after re-matching.
// rms_after_out (may be NULL): the robust RMS of the applied solution in
// arcsec, -1.0 when the refit was not applied.
// rescue (may be NULL): see struct sip_refit_rescue_info; with NULL a refused
// refit is never reported as rescuable.
static int refit_sip_from_catalog_matches( char *fits_image_filename, struct detected_star *stars, int N, int accept_if_not_worse, double *rms_after_out, struct sip_refit_rescue_info *rescue ) {
 double *mx, *my, *mra, *mdec, *sep_arcsec, *sep_before;
 int *keep;
 double crval1, crval2, crpix1, crpix2;
 long naxis1, naxis2;
 double a0_rad, d0_rad, scale_norm;
 int nmatched, i, k, term, nterms, deg, clip_iter, crval_pass, nkept, changed;
 double xi, eta, us, vs, ra_model, dec_model, dra, cosd;
 double median, sigma_from_mad, threshold;
 double rms_before, rms_after;
 // the outer-annulus region on its own, for the log only (-1.0 = skipped)
 double outer_annulus_rms_before, outer_annulus_rms_after;
 double *row;
 gsl_matrix *X_design, *cov;
 gsl_vector *y_xi, *y_eta, *c_xi, *c_eta;
 double chisq;
 double cd11, cd12, cd21, cd22, cd_det;
 double a_coef[SIP_REFIT_MAX_ORDER + 1][SIP_REFIT_MAX_ORDER + 1];
 double b_coef[SIP_REFIT_MAX_ORDER + 1][SIP_REFIT_MAX_ORDER + 1];
 double ap_coef[SIP_REFIT_MAX_ORDER + 1][SIP_REFIT_MAX_ORDER + 1];
 double bp_coef[SIP_REFIT_MAX_ORDER + 1][SIP_REFIT_MAX_ORDER + 1];
 double coefxi_unscaled, coefeta_unscaled;
 int ii, jj, gtotal, gi;
 double gu, gv, gU, gV, du_val, dv_val;
 int ngrid, gx, gy;
 gsl_matrix *Xg;
 gsl_vector *ygu, *ygv, *cgu, *cgv;
 fitsfile *fptr;
 int status;
 char keyname[32];
 char history_string[256];
 double xi0, eta0, new_a0, new_d0;
 int env_order;
 char *env_string;
 gsl_matrix *Xk;
 gsl_vector *yxk, *yek;
 gsl_multifit_linear_workspace *fit_wk;
 int kk;
 double *worksep;
 int nk2;
 gsl_multifit_linear_workspace *fit_wg;
 int gk;
 long order_long;
 char regen_command[2 * FILENAME_LENGTH + VAST_PATH_MAX + 512];
 char path_to_vast_string[VAST_PATH_MAX];
 char wcs_catalog_filename_for_regen[FILENAME_LENGTH + 32];
 char solved_image_filename[FILENAME_LENGTH + 32];
 // A private copy for basename(), which is allowed to modify its argument
 double *sep_before_corrected;
 double *sep_before_corrected_x;
 double *sep_before_corrected_y;
 double rms_before_corrected, rms_baseline;
 double worstq_after, best_worstq_after;
 double worstq_before, worstq_before_corrected, worstq_baseline;
 int n_quadrant[4];
 int q_index, min_quadrant_count, required_quadrant_count;
 double img_center_x, img_center_y;
 char telescop_keyword[FLEN_VALUE];
 char instrume_keyword[FLEN_VALUE];
 char ctype1_keyword[FLEN_VALUE];
 int keyword_status;
 struct stat stat_of_solved_image;
 struct stat stat_of_input_image;
 char blindly_trusted_wcs_marker_filename[FILENAME_LENGTH + 64];
 char blindly_trusted_wcs_origin[FILENAME_LENGTH];
 FILE *blindly_trusted_wcs_marker_file;
 int force_sip_refit;
 int header_write_blocked_symlink;
 int order_candidates[3];
 int n_order_candidates, order_candidate_index;
 int best_deg, header_deg;
 double header_worstq;
 double original_crval1, original_crval2;
 int refit_rejected, header_only;
 // rescue of a refused refit, see SIP_REFIT_RESCUE_MAX_RMS_PIX
 double header_cd11, header_cd12, header_cd21, header_cd22, pixel_scale_arcsec;
 int cd_status;
 int rescue_candidate_order;
 double rescue_candidate_rms;
 char refit_directory[FILENAME_LENGTH + 64];
 char candidate_image[FILENAME_LENGTH + 128];
 char candidate_catalog[FILENAME_LENGTH + 128];
 char original_image_link[FILENAME_LENGTH + 128];
 int refit_write_result;

 if ( rms_after_out != NULL ) {
  *rms_after_out= -1.0;
 }

 if ( NULL != getenv( "VAST_DISABLE_UCAC5_SIP_REFIT" ) ) {
  fprintf( stderr, "SIP_REFIT: disabled via VAST_DISABLE_UCAC5_SIP_REFIT\n" );
  return 1;
 }

 deg= 3;
 env_string= getenv( "VAST_SIP_REFIT_ORDER" );
 if ( env_string != NULL ) {
  env_order= atoi( env_string );
  if ( env_order >= 2 && env_order <= SIP_REFIT_MAX_ORDER )
   deg= env_order;
 }

 // The refit operates on the plate-solved (wcs_) image. When this program
 // was started on an unsolved image, the solved copy is wcs_<basename> in
 // the current directory rather than the input file itself. The WCS catalog
 // name is <solved_image>.wcscat by construction, so derive the solved
 // image name from it by stripping the ".wcscat" suffix.
 guess_wcs_catalog_filename( wcs_catalog_filename_for_regen, fits_image_filename );
 strncpy( solved_image_filename, wcs_catalog_filename_for_regen, sizeof( solved_image_filename ) - 1 );
 solved_image_filename[sizeof( solved_image_filename ) - 1]= '\0';
 solved_image_filename[strlen( solved_image_filename ) - strlen( ".wcscat" )]= '\0';

 // ---- Should this image be refit at all? ----
 //
 // The rule: a plate solution that VaST considers TRUSTED is left alone.
 // Only an image that arrived without a trusted WCS - one that VaST had to
 // solve itself - gets its distortion polynomial refit from the UCAC5
 // matches, and for such an image the SIP order is chosen here as well.
 //
 // "Trusted" is decided in one place, by
 // check_if_we_know_the_telescope_and_can_blindly_trust_wcs_from_the_image()
 // in util/identify.sh, which covers solutions made by Astrometry.net,
 // SCAMP and SWarp as well as the mission pipelines (ZTF, TESS, ATLAS,
 // ASTAP). util/identify.sh passes that decision on by writing a marker
 // file next to the plate-solved image, which is what we read below - the
 // decision is never duplicated here.
 //
 // Set VAST_FORCE_SIP_REFIT=1 to refit anyway. That is the switch a user or
 // a script uses to say "yes, I really do want this solution recomputed":
 // util/solve_plate_with_best_sip_order.sh sets it. Because forcing a refit
 // on an image VaST did not solve itself means rewriting a file the caller
 // owns, the switch also lifts the file-safety guards below.
 force_sip_refit= 0;
 if ( NULL != getenv( "VAST_FORCE_SIP_REFIT" ) ) {
  force_sip_refit= 1;
  fprintf( stderr, "SIP_REFIT: VAST_FORCE_SIP_REFIT is set - refitting regardless of whether the input WCS is trusted\n" );
 }

 // Never write through a symbolic link, not even when a refit was asked for.
 // util/transients/transient_factory_test31.sh links cached solved reference
 // images into the run directory, and cfitsio follows the link straight into
 // the shared cache - where a concurrent pipeline run may be reading the very
 // same file. Note that the link target is NOT the image path we were given
 // (the factory passes the original reference image), so comparing inodes
 // with our own argument does not catch this; lstat() on the write target
 // does. Anyone who really wants the link target refit can resolve the link
 // and refit the real file.
 // A symbolic link blocks only the HEADER rewrite: the refit itself still
 // runs and, if it wins, the recomputed star positions still go into the
 // output .ucac5 catalog written by this run. Without this the stale header
 // behind the link (e.g. a pre-refit TAN solution cached by the transient
 // factory before the asynchronous refit finished) poisons the catalog
 // positions with no way to repair them - the exact failure that put the
 // Mira NP Lyr 65 arcsec off in the 2026-08-13 Cyg-05 report.
 header_write_blocked_symlink= 0;
 if ( 0 == lstat( solved_image_filename, &stat_of_solved_image ) && S_ISLNK( stat_of_solved_image.st_mode ) ) {
  fprintf( stderr, "SIP_REFIT: %s is a symbolic link - will not rewrite the WCS of whatever it points to, but will still refit the output catalog positions\n", solved_image_filename );
  header_write_blocked_symlink= 1;
 }

 if ( force_sip_refit == 0 ) {
  // The trust decision made by util/identify.sh for this image
  blindly_trusted_wcs_origin[0]= '\0';
  sprintf( blindly_trusted_wcs_marker_filename, "%s.blindly_trusted_wcs", solved_image_filename );
  blindly_trusted_wcs_marker_file= fopen( blindly_trusted_wcs_marker_filename, "r" );
  if ( NULL != blindly_trusted_wcs_marker_file ) {
   if ( 1 != fscanf( blindly_trusted_wcs_marker_file, "%255s", blindly_trusted_wcs_origin ) ) {
    blindly_trusted_wcs_origin[0]= '\0';
   }
   fclose( blindly_trusted_wcs_marker_file );
  }
  if ( blindly_trusted_wcs_origin[0] != '\0' ) {
   fprintf( stderr, "SIP_REFIT: util/identify.sh trusts the WCS of %s (%s) - keeping it, no refit (set VAST_FORCE_SIP_REFIT=1 to refit anyway)\n", solved_image_filename, blindly_trusted_wcs_origin );
   return 1;
  }

  // File safety: the write target IS the caller's input image, which happens
  // when an already-wcs_-named image sits in the current directory. The
  // refit is meant to improve a working copy VaST made for itself, not to
  // silently rewrite a file that belongs to the caller.
  if ( 0 == stat( solved_image_filename, &stat_of_solved_image ) && 0 == stat( fits_image_filename, &stat_of_input_image ) ) {
   if ( stat_of_solved_image.st_dev == stat_of_input_image.st_dev && stat_of_solved_image.st_ino == stat_of_input_image.st_ino ) {
    fprintf( stderr, "SIP_REFIT: %s is the input image itself, not a working copy of it - not rewriting its WCS (set VAST_FORCE_SIP_REFIT=1 to allow that), keeping the original solution\n", solved_image_filename );
    return 1;
   }
  }
 }

 nmatched= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 )
   nmatched++;
 }
 if ( nmatched < SIP_REFIT_MIN_MATCHED_STARS ) {
  fprintf( stderr, "SIP_REFIT: only %d catalog matches (<%d) - keeping the original solution\n", nmatched, SIP_REFIT_MIN_MATCHED_STARS );
  return 1;
 }

 // Read the current reference point and image size from the header
 status= 0;
 if ( 0 != fits_open_file( &fptr, solved_image_filename, READONLY, &status ) ) {
  fprintf( stderr, "SIP_REFIT: cannot open %s - keeping the original solution\n", solved_image_filename );
  return 1;
 }
 fits_read_key( fptr, TDOUBLE, "CRVAL1", &crval1, NULL, &status );
 fits_read_key( fptr, TDOUBLE, "CRVAL2", &crval2, NULL, &status );
 fits_read_key( fptr, TDOUBLE, "CRPIX1", &crpix1, NULL, &status );
 fits_read_key( fptr, TDOUBLE, "CRPIX2", &crpix2, NULL, &status );
 fits_read_key( fptr, TLONG, "NAXIS1", &naxis1, NULL, &status );
 fits_read_key( fptr, TLONG, "NAXIS2", &naxis2, NULL, &status );
 // The pixel scale, for the rescue thresholds (which are in pixels so they
 // mean the same on every camera). Read with its own status: a header
 // without a CD matrix disables the rescue and the header-only repair.
 cd_status= 0;
 pixel_scale_arcsec= -1.0;
 fits_read_key( fptr, TDOUBLE, "CD1_1", &header_cd11, NULL, &cd_status );
 fits_read_key( fptr, TDOUBLE, "CD1_2", &header_cd12, NULL, &cd_status );
 fits_read_key( fptr, TDOUBLE, "CD2_1", &header_cd21, NULL, &cd_status );
 fits_read_key( fptr, TDOUBLE, "CD2_2", &header_cd22, NULL, &cd_status );
 if ( cd_status == 0 ) {
  pixel_scale_arcsec= 3600.0 * sqrt( fabs( header_cd11 * header_cd22 - header_cd12 * header_cd21 ) );
 }
 // Keywords identifying a TESS FFI carrying the mission plate solution.
 // Read here so we do not have to open the file a second time; a missing
 // keyword is not an error, it just means this is not a TESS FFI.
 telescop_keyword[0]= '\0';
 instrume_keyword[0]= '\0';
 ctype1_keyword[0]= '\0';
 keyword_status= 0;
 fits_read_key( fptr, TSTRING, "TELESCOP", telescop_keyword, NULL, &keyword_status );
 keyword_status= 0;
 fits_read_key( fptr, TSTRING, "INSTRUME", instrume_keyword, NULL, &keyword_status );
 keyword_status= 0;
 fits_read_key( fptr, TSTRING, "CTYPE1", ctype1_keyword, NULL, &keyword_status );
 fits_close_file( fptr, &status );
 if ( status != 0 ) {
  fprintf( stderr, "SIP_REFIT: cannot read WCS reference keywords - keeping the original solution\n" );
  return 1;
 }

 // Never touch the plate solution of a TESS FFI (this includes the TICA
 // FFIs, https://archive.stsci.edu/hlsp/tica). The mission solution is a
 // TAN-SIP fit made against thousands of catalog stars, and at 21 arcsec
 // per pixel our UCAC5 refit cannot improve on it - measured on the TICA
 // Nova Vul 2024 test frames it made things worse (residual 2.32 -> 2.45
 // arcsec, worst-quadrant ratio 1.10 -> 1.25). This is the same rule
 // util/identify.sh already applies when it decides not to re-solve such
 // an image ("Blindly trust TESS FFI astrometry"), and it is deliberately
 // spelled the same way here: requiring CTYPE1 to be TAN-SIP leaves the
 // escape hatch open for a TESS frame that arrives without a usable
 // mission solution, which would still be refit as before.
 // The check lives in the C code rather than in the calling scripts
 // because the transient search pipeline invokes util/solve_plate_with_UCAC5
 // as a separate process on the original image path
 // (util/transients/transient_factory_test31.sh), so the decision
 // util/identify.sh makes never reaches this program.
 if ( force_sip_refit == 0 && 0 == strncmp( telescop_keyword, "TESS", 4 ) && 0 == strncmp( instrume_keyword, "TESS Photometer", 15 ) && 0 == strncmp( ctype1_keyword, "RA---TAN-SIP", 12 ) ) {
  fprintf( stderr, "SIP_REFIT: %s is a TESS FFI with a mission TAN-SIP solution - blindly trusting it, no refit\n", solved_image_filename );
  return 1;
 }

 // Frame-coverage guard, see SIP_REFIT_MIN_QUADRANT_SHARE above. Counted
 // before the fit so a badly covered frame costs nothing.
 img_center_x= (double)naxis1 / 2.0;
 img_center_y= (double)naxis2 / 2.0;
 for ( q_index= 0; q_index < 4; q_index++ ) {
  n_quadrant[q_index]= 0;
 }
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog != 1 ) {
   continue;
  }
  // same quadrant convention as print_wcs_quality_diagnostic():
  // q1 = lower-left, q2 = lower-right, q3 = upper-left, q4 = upper-right
  if ( stars[i].x_pix < img_center_x ) {
   q_index= ( stars[i].y_pix < img_center_y ) ? 0 : 2;
  } else {
   q_index= ( stars[i].y_pix < img_center_y ) ? 1 : 3;
  }
  n_quadrant[q_index]++;
 }
 min_quadrant_count= n_quadrant[0];
 for ( q_index= 1; q_index < 4; q_index++ ) {
  if ( n_quadrant[q_index] < min_quadrant_count ) {
   min_quadrant_count= n_quadrant[q_index];
  }
 }
 required_quadrant_count= (int)( SIP_REFIT_MIN_QUADRANT_SHARE * (double)nmatched / 4.0 );
 if ( required_quadrant_count < SIP_REFIT_MIN_MATCHED_STARS_PER_QUADRANT ) {
  required_quadrant_count= SIP_REFIT_MIN_MATCHED_STARS_PER_QUADRANT;
 }
 if ( min_quadrant_count < required_quadrant_count ) {
  fprintf( stderr, "SIP_REFIT: the %d catalog matches do not cover the frame (%d/%d/%d/%d per quadrant, need %d in each) - keeping the original solution\n", nmatched, n_quadrant[0], n_quadrant[1], n_quadrant[2], n_quadrant[3], required_quadrant_count );
  return 1;
 }

 // Residuals of the CORRECTED position chain - the one the refit will
 // actually replace (corrected_ra_planefit / corrected_mag_ra /
 // corrected_ra_local are all overwritten with the refit model below).
 // correct_measured_positions() has always run by this point, so these
 // positions are normally better than the raw header solution the SIP fit
 // starts from, and a refit judged only against the raw residuals may be
 // accepted while making the delivered positions worse. Computed in its own
 // short-lived array so the many error paths below need no extra cleanup.
 rms_before_corrected= -1.0;
 worstq_before_corrected= -1.0;
 sep_before_corrected= (double *)malloc( nmatched * sizeof( double ) );
 sep_before_corrected_x= (double *)malloc( nmatched * sizeof( double ) );
 sep_before_corrected_y= (double *)malloc( nmatched * sizeof( double ) );
 if ( sep_before_corrected != NULL && sep_before_corrected_x != NULL && sep_before_corrected_y != NULL ) {
  k= 0;
  for ( i= 0; i < N; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    cosd= cos( stars[i].catalog_dec * M_PI / 180.0 );
    dra= ra_diff_normalized_for_wraparound( stars[i].corrected_mag_ra, stars[i].catalog_ra );
    sep_before_corrected[k]= 3600.0 * sqrt( dra * cosd * dra * cosd + ( stars[i].corrected_mag_dec - stars[i].catalog_dec ) * ( stars[i].corrected_mag_dec - stars[i].catalog_dec ) );
    sep_before_corrected_x[k]= stars[i].x_pix;
    sep_before_corrected_y[k]= stars[i].y_pix;
    k++;
   }
  }
  rms_before_corrected= sip_refit_robust_rms( sep_before_corrected, nmatched );
  worstq_before_corrected= sip_refit_worst_region_robust_rms( sep_before_corrected, sep_before_corrected_x, sep_before_corrected_y, nmatched, img_center_x, img_center_y, NULL );
 }
 if ( sep_before_corrected != NULL )
  free( sep_before_corrected );
 if ( sep_before_corrected_x != NULL )
  free( sep_before_corrected_x );
 if ( sep_before_corrected_y != NULL )
  free( sep_before_corrected_y );

 mx= (double *)malloc( nmatched * sizeof( double ) );
 my= (double *)malloc( nmatched * sizeof( double ) );
 mra= (double *)malloc( nmatched * sizeof( double ) );
 mdec= (double *)malloc( nmatched * sizeof( double ) );
 sep_arcsec= (double *)malloc( nmatched * sizeof( double ) );
 sep_before= (double *)malloc( nmatched * sizeof( double ) );
 keep= (int *)malloc( nmatched * sizeof( int ) );
 row= (double *)malloc( ( ( SIP_REFIT_MAX_ORDER + 1 ) * ( SIP_REFIT_MAX_ORDER + 2 ) / 2 ) * sizeof( double ) );
 if ( mx == NULL || my == NULL || mra == NULL || mdec == NULL || sep_arcsec == NULL || sep_before == NULL || keep == NULL || row == NULL ) {
  fprintf( stderr, "SIP_REFIT: memory allocation failure - keeping the original solution\n" );
  if ( mx != NULL ) free( mx );
  if ( my != NULL ) free( my );
  if ( mra != NULL ) free( mra );
  if ( mdec != NULL ) free( mdec );
  if ( sep_arcsec != NULL ) free( sep_arcsec );
  if ( sep_before != NULL ) free( sep_before );
  if ( keep != NULL ) free( keep );
  if ( row != NULL ) free( row );
  return 1;
 }

 k= 0;
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   mx[k]= stars[i].x_pix;
   my[k]= stars[i].y_pix;
   mra[k]= stars[i].catalog_ra;
   mdec[k]= stars[i].catalog_dec;
   // residuals of the ORIGINAL solution (raw projected positions)
   cosd= cos( stars[i].catalog_dec * M_PI / 180.0 );
   dra= ra_diff_normalized_for_wraparound( stars[i].ra_deg_measured_orig, stars[i].catalog_ra );
   sep_before[k]= 3600.0 * sqrt( dra * cosd * dra * cosd + ( stars[i].dec_deg_measured_orig - stars[i].catalog_dec ) * ( stars[i].dec_deg_measured_orig - stars[i].catalog_dec ) );
   k++;
  }
 }

 rms_before= sip_refit_robust_rms( sep_before, nmatched );
 worstq_before= sip_refit_worst_region_robust_rms( sep_before, mx, my, nmatched, img_center_x, img_center_y, &outer_annulus_rms_before );
 // The catalog refit must beat the better of the raw and corrected
 // worst-region baselines, including the outer annulus when available.
 worstq_baseline= worstq_before;
 if ( worstq_before_corrected > 0.0 && ( worstq_baseline <= 0.0 || worstq_before_corrected < worstq_baseline ) ) {
  worstq_baseline= worstq_before_corrected;
 }

 scale_norm= 0.5 * (double)( naxis1 > naxis2 ? naxis1 : naxis2 );
 original_crval1= crval1;
 original_crval2= crval2;

 // ---- Which SIP order? ----
 //
 // Why order selection exists BOTH here and at the astrometry.net level
 // (the VAST_TWEAK_ORDER scan in util/solve_plate_with_best_sip_order.sh):
 // the two selections protect against different failure modes and cannot
 // replace each other. The refit below can only work with the star pairs
 // the UCAC5 matching produced, and that matching starts from the
 // astrometry.net solution. If THAT solution is bad (wrong-order tweak
 // gone degenerate, a corner off by arcminutes), the stars in the bad
 // region find no catalog counterparts at all - the match set is silently
 // censored to the well-solved part of the frame, every statistic this
 // function computes is computed on that censored set, and no choice of
 // polynomial order here can resurrect a region it has no pairs in. Only
 // re-solving at a different astrometry.net tweak order (and judging the
 // candidates on a frame-wide statistic like the tight-radius Tycho-2
 // yield, as the wrapper script does) can recover such an image. The
 // order scan HERE is the cheap complement: given a usable starting
 // solution and a healthy match set, it picks the distortion order the
 // data actually support - in milliseconds, with no extra solve-field
 // runs.
 //
 // An image that reaches this point had no trusted WCS, so nothing is known
 // in advance about its distortion and the order has to be determined from
 // the data. Orders 2, 3 and 5 are tried against the same UCAC5 matches and
 // the one that actually fits better wins - but a higher order has to EARN
 // it: it is accepted only if it improves the robust residual by more
 // than SIP_REFIT_HIGHER_ORDER_GAIN, because on optics with little real
 // distortion (wide-field lenses) the extra terms just fit noise and blow
 // up towards the frame edges. Order 4 is deliberately not tried (see
 // SIP_REFIT_MIN_MATCHES_FOR_ORDER5 above), and order 5 with its 2x21
 // coefficients enters the scan only when more than
 // SIP_REFIT_MIN_MATCHES_FOR_ORDER5 matches constrain it - typically when
 // the local UCAC5 copy is available and VAST_UCAC5_LOCAL_QUERY_LIMIT
 // admits several thousand stars. Candidates are tried in ascending order
 // so the simpler model is the default. An explicit VAST_SIP_REFIT_ORDER
 // overrides the search and pins the order.
 // Each candidate is evaluated on its own; a final pass then re-fits with
 // the winning order so the coefficients, CRVAL and the clipping mask that
 // the rest of this function uses all belong to the order that won.
 n_order_candidates= 2;
 order_candidates[0]= 2;
 order_candidates[1]= 3;
 if ( nmatched > SIP_REFIT_MIN_MATCHES_FOR_ORDER5 ) {
  order_candidates[n_order_candidates]= 5;
  n_order_candidates= n_order_candidates + 1;
 }
 if ( env_string != NULL ) {
  n_order_candidates= 1;
  order_candidates[0]= deg;
 }
 // the provisional rescue pass refits with the order chosen for it
 if ( accept_if_not_worse == 2 && rescue != NULL && rescue->rescue_order >= 2 && rescue->rescue_order <= SIP_REFIT_MAX_ORDER ) {
  n_order_candidates= 1;
  order_candidates[0]= rescue->rescue_order;
 }
 rescue_candidate_order= -1;
 rescue_candidate_rms= -1.0;
 best_deg= -1;
 best_worstq_after= -1.0;
 header_deg= -1;
 header_worstq= -1.0;
 header_only= 0;

 for ( order_candidate_index= 0; order_candidate_index <= n_order_candidates; order_candidate_index++ ) {

  if ( order_candidate_index < n_order_candidates ) {
   deg= order_candidates[order_candidate_index];
  } else {
   // final pass with the winner
   if ( best_deg < 0 ) {
    fprintf( stderr, "SIP_REFIT: no usable fit at any of the tried SIP orders - keeping the original solution\n" );
    free( mx ); free( my ); free( mra ); free( mdec ); free( sep_arcsec ); free( sep_before ); free( keep ); free( row );
    return 1;
   }
   deg= best_deg;
   // The normal catalog decision has priority. Only when it would
   // reject the winner can we select an order for the header alone.
   if ( header_deg >= 2 && best_worstq_after >= SIP_REFIT_MIN_IMPROVEMENT_FACTOR * worstq_baseline ) {
    deg= header_deg;
    header_only= 1;
   }
  }

  // every candidate starts from the reference point in the original header
  crval1= original_crval1;
  crval2= original_crval2;
  a0_rad= crval1 * M_PI / 180.0;
  d0_rad= crval2 * M_PI / 180.0;

  nterms= sip_refit_monomials( 0.0, 0.0, deg, row ); // just to get the count
  X_design= gsl_matrix_alloc( nmatched, nterms );
  cov= gsl_matrix_alloc( nterms, nterms );
  y_xi= gsl_vector_alloc( nmatched );
  y_eta= gsl_vector_alloc( nmatched );
  c_xi= gsl_vector_alloc( nterms );
  c_eta= gsl_vector_alloc( nterms );
  if ( X_design == NULL || cov == NULL || y_xi == NULL || y_eta == NULL || c_xi == NULL || c_eta == NULL ) {
   fprintf( stderr, "SIP_REFIT: GSL allocation failure - keeping the original solution\n" );
   free( mx ); free( my ); free( mra ); free( mdec ); free( sep_arcsec ); free( sep_before ); free( keep ); free( row );
   if ( X_design != NULL ) gsl_matrix_free( X_design );
   if ( cov != NULL ) gsl_matrix_free( cov );
   if ( y_xi != NULL ) gsl_vector_free( y_xi );
   if ( y_eta != NULL ) gsl_vector_free( y_eta );
   if ( c_xi != NULL ) gsl_vector_free( c_xi );
   if ( c_eta != NULL ) gsl_vector_free( c_eta );
   return 1;
  }

  for ( i= 0; i < nmatched; i++ )
   keep[i]= 1;

  rms_after= -1.0;

 // Two passes: after the first fit the constant terms are absorbed into
 // CRVAL and the fit is repeated about the updated reference point.
 for ( crval_pass= 0; crval_pass < 2; crval_pass++ ) {
  for ( clip_iter= 0; clip_iter < SIP_REFIT_CLIP_ITERATIONS; clip_iter++ ) {
   nkept= 0;
   for ( i= 0; i < nmatched; i++ ) {
    if ( keep[i] == 1 )
     nkept++;
   }
   if ( nkept < SIP_REFIT_MIN_MATCHED_STARS / 2 )
    break;
   Xk= gsl_matrix_alloc( nkept, nterms );
   yxk= gsl_vector_alloc( nkept );
   yek= gsl_vector_alloc( nkept );
   fit_wk= gsl_multifit_linear_alloc( nkept, nterms );
   if ( Xk == NULL || yxk == NULL || yek == NULL || fit_wk == NULL ) {
    if ( Xk != NULL ) gsl_matrix_free( Xk );
    if ( yxk != NULL ) gsl_vector_free( yxk );
    if ( yek != NULL ) gsl_vector_free( yek );
    if ( fit_wk != NULL ) gsl_multifit_linear_free( fit_wk );
    break;
   }
   kk= 0;
   for ( i= 0; i < nmatched; i++ ) {
    if ( keep[i] != 1 )
     continue;
    us= ( mx[i] - crpix1 ) / scale_norm;
    vs= ( my[i] - crpix2 ) / scale_norm;
    sip_refit_monomials( us, vs, deg, row );
    for ( term= 0; term < nterms; term++ )
     gsl_matrix_set( Xk, kk, term, row[term] );
    sip_refit_tan_project( mra[i], mdec[i], a0_rad, d0_rad, &xi, &eta );
    gsl_vector_set( yxk, kk, xi );
    gsl_vector_set( yek, kk, eta );
    kk++;
   }
   gsl_multifit_linear( Xk, yxk, c_xi, cov, &chisq, fit_wk );
   gsl_multifit_linear( Xk, yek, c_eta, cov, &chisq, fit_wk );
   gsl_matrix_free( Xk );
   gsl_vector_free( yxk );
   gsl_vector_free( yek );
   gsl_multifit_linear_free( fit_wk );
   // residuals of the current model over ALL matched stars
   for ( i= 0; i < nmatched; i++ ) {
    us= ( mx[i] - crpix1 ) / scale_norm;
    vs= ( my[i] - crpix2 ) / scale_norm;
    sip_refit_monomials( us, vs, deg, row );
    xi= 0.0;
    eta= 0.0;
    for ( term= 0; term < nterms; term++ ) {
     xi= xi + gsl_vector_get( c_xi, term ) * row[term];
     eta= eta + gsl_vector_get( c_eta, term ) * row[term];
    }
    sip_refit_tan_deproject( xi, eta, a0_rad, d0_rad, &ra_model, &dec_model );
    cosd= cos( mdec[i] * M_PI / 180.0 );
    dra= ra_diff_normalized_for_wraparound( ra_model, mra[i] );
    sep_arcsec[i]= 3600.0 * sqrt( dra * cosd * dra * cosd + ( dec_model - mdec[i] ) * ( dec_model - mdec[i] ) );
   }
   // MAD clip
   worksep= (double *)malloc( nmatched * sizeof( double ) );
   if ( worksep == NULL )
    break;
   nk2= 0;
   for ( i= 0; i < nmatched; i++ ) {
    if ( keep[i] == 1 ) {
     worksep[nk2]= sep_arcsec[i];
     nk2++;
    }
   }
   gsl_sort( worksep, 1, nk2 );
   median= gsl_stats_median_from_sorted_data( worksep, 1, nk2 );
   for ( i= 0; i < nk2; i++ )
    worksep[i]= fabs( worksep[i] - median );
   gsl_sort( worksep, 1, nk2 );
   // sigma_from_mad is the standard deviation ESTIMATED from the median
   // absolute deviation (MAD scaled by 1.4826), not the raw MAD, so the
   // threshold below is a sigma cut and not a MAD cut.
   sigma_from_mad= 1.4826 * gsl_stats_median_from_sorted_data( worksep, 1, nk2 );
   free( worksep );
   if ( sigma_from_mad < 0.05 )
    sigma_from_mad= 0.05;
   // 5 sigma rather than 3: at 3 sigma this clip throws away the very stars
   // that prove the model is wrong. The corner stars of a frame whose
   // distortion the model cannot follow look like outliers, are discarded,
   // the interior fit tightens, the threshold drops and more corner stars go
   // - a self-reinforcing loop. Measured on NMW-TexasTech Cyg-05-Q2b1x1: at
   // order 3 the corner residual falls 2.46 -> 1.99 arcsec (lower left) and
   // 2.79 -> 2.33 (upper left) going from 3 to 5 sigma, for 0.01 arcsec
   // frame-wide. Robustness is unaffected - the clip still rejects gross
   // mismatches: with 40 percent of the matches deliberately corrupted by
   // 5-40 arcsec offsets the fitted solution stays at 0.563 arcsec frame-wide
   // (0.555 at 3 sigma), while removing the clip entirely gives 0.784.
   // Note this is the clip that selects the stars the model is FITTED to;
   // the clip inside sip_refit_robust_rms() defines the reported statistic
   // and stays at 3 sigma so the reported numbers keep their meaning.
   threshold= median + 5.0 * sigma_from_mad;
   changed= 0;
   for ( i= 0; i < nmatched; i++ ) {
    nkept= ( sep_arcsec[i] < threshold ) ? 1 : 0;
    if ( nkept != keep[i] )
     changed= 1;
    keep[i]= nkept;
   }
   if ( changed == 0 )
    break;
  } // clip_iter
  // absorb the constant terms into CRVAL and refit (first pass only)
  if ( crval_pass == 0 ) {
   xi0= gsl_vector_get( c_xi, 0 );
   eta0= gsl_vector_get( c_eta, 0 );
   sip_refit_tan_deproject( xi0, eta0, a0_rad, d0_rad, &new_a0, &new_d0 );
   crval1= new_a0;
   crval2= new_d0;
   a0_rad= crval1 * M_PI / 180.0;
   d0_rad= crval2 * M_PI / 180.0;
  }
 } // crval_pass

  rms_after= sip_refit_robust_rms( sep_arcsec, nmatched );
  // Minimax quality metric: candidates are ranked (and the final solution
  // judged) on the WORST-quadrant robust RMS, not the overall one - see
  // the comment at sip_refit_worst_region_robust_rms()
  worstq_after= sip_refit_worst_region_robust_rms( sep_arcsec, mx, my, nmatched, img_center_x, img_center_y, &outer_annulus_rms_after );

  if ( order_candidate_index >= n_order_candidates ) {
   // Final pass: this fit is the one the rest of the function works with,
   // so leave the loop without freeing anything.
   if ( n_order_candidates > 1 ) {
    fprintf( stderr, "SIP_REFIT: selected SIP order %d\n", deg );
   }
   break;
  }

  // worst_region_rms is the maximum over the four quadrants AND the outer
  // annulus; outer_annulus_rms is that one region on its own (-1 = too few
  // stars in it, so only the quadrants were used)
  fprintf( stderr, "SIP_REFIT: SIP order %d trial: matched=%d robust_rms=%.3lf arcsec worst_region_rms=%.3lf arcsec outer_annulus_rms=%.3lf arcsec\n", deg, nmatched, rms_after, worstq_after, outer_annulus_rms_after );
  // The lowest order whose overall residual is small is the rescue
  // candidate, should the gate below refuse the winner (see
  // SIP_REFIT_RESCUE_MAX_RMS_PIX); the candidates come in ascending order.
  if ( rescue_candidate_order < 0 && rms_after > 0.0 && pixel_scale_arcsec > 0.0 && rms_after < SIP_REFIT_RESCUE_MAX_RMS_PIX * pixel_scale_arcsec ) {
   rescue_candidate_order= deg;
   rescue_candidate_rms= rms_after;
  }
  if ( rms_after > 0.0 && worstq_after > 0.0 && ( best_deg < 0 || worstq_after < SIP_REFIT_HIGHER_ORDER_GAIN * best_worstq_after ) ) {
   best_deg= deg;
   best_worstq_after= worstq_after;
  }
  // The corrected positions protecting .ucac5 never reach the FITS WCS.
  // Hya-03 Q2 (2026-12-27) missed the 10% catalog margin (0.647 -> 0.607
  // arcsec worst region), leaving a 2.93 arcsec RMS header despite a
  // 0.365 arcsec fit. Rank the safe header repairs separately. On Gem-05
  // Q2 order 3 won the normal scan but made a corner worse, while order
  // 5 improved every populated cell. Neither should replace the catalog.
  if ( accept_if_not_worse == 0 && !header_write_blocked_symlink &&
       pixel_scale_arcsec > 0.0 && isfinite( pixel_scale_arcsec ) &&
       rms_before_corrected > 0.0 && worstq_before_corrected > 0.0 &&
       worstq_before_corrected < SIP_REFIT_RESCUE_MAX_RMS_PIX * pixel_scale_arcsec &&
       rms_after > 0.0 && worstq_after > 0.0 && worstq_after < SIP_REFIT_RESCUE_MAX_RMS_PIX * pixel_scale_arcsec &&
       isfinite( rms_before ) && rms_after <= SIP_REFIT_HEADER_ONLY_FACTOR * rms_before &&
       isfinite( worstq_before ) && worstq_after <= SIP_REFIT_HEADER_ONLY_FACTOR * worstq_before &&
       ( header_deg < 0 || worstq_after < SIP_REFIT_HIGHER_ORDER_GAIN * header_worstq ) &&
       sip_refit_header_cells_not_worse( deg, sep_before, sep_arcsec, mx, my, nmatched, (double)naxis1, (double)naxis2 ) ) {
   header_deg= deg;
   header_worstq= worstq_after;
  }
  gsl_matrix_free( X_design ); gsl_matrix_free( cov );
  gsl_vector_free( y_xi ); gsl_vector_free( y_eta ); gsl_vector_free( c_xi ); gsl_vector_free( c_eta );

 } // for ( order_candidate_index ... ) -- SIP order selection

 // The catalog refit has to beat BOTH the raw header solution it is fitted against
 // and the corrected position chain it would discard. Judging it only
 // against the raw residuals is what degraded the TICA TESS astrometry:
 // raw 2.86 arcsec, corrected chain 2.32 arcsec, refit 2.43 arcsec - an
 // improvement on the raw header but a step backwards for the positions
 // actually delivered to the pipeline.
 rms_baseline= rms_before;
 if ( rms_before_corrected > 0.0 ) {
  if ( rms_baseline <= 0.0 || rms_before_corrected < rms_baseline ) {
   rms_baseline= rms_before_corrected;
  }
 }

 // worst_region_rms_* is the maximum over the four quadrants AND the outer
 // annulus (the field was called worst_quadrant_rms_* while the metric was
 // quadrants only); outer_annulus_rms_* is that region on its own, -1 when it
 // held too few stars and the metric fell back to the quadrants alone
 fprintf( stderr, "SIP_REFIT: order=%d matched=%d robust_rms_before=%.3lf arcsec robust_rms_before_corrected=%.3lf arcsec robust_rms_after=%.3lf arcsec worst_region_rms_before=%.3lf worst_region_rms_after=%.3lf outer_annulus_rms_before=%.3lf outer_annulus_rms_after=%.3lf worst_region_rms_raw=%.3lf worst_region_rms_corrected=%.3lf\n", deg, nmatched, rms_before, rms_before_corrected, rms_after, worstq_baseline, worstq_after, outer_annulus_rms_before, outer_annulus_rms_after, worstq_before, worstq_before_corrected );

 refit_rejected= 0;
 if ( rms_after <= 0.0 || worstq_after <= 0.0 || worstq_baseline <= 0.0 ) {
  refit_rejected= 1;
 } else {
  if ( accept_if_not_worse == 1 ) {
   // post-re-match pass: taken over unless it is worse than the solution
   // it would replace
   if ( worstq_after > worstq_baseline ) {
    refit_rejected= 1;
   }
  } else if ( accept_if_not_worse == 2 ) {
   // provisional rescue pass: applied unconditionally, the caller judges
   // the outcome after the catalog re-match (see SIP_REFIT_RESCUE_MAX_RMS_PIX)
   refit_rejected= 0;
  } else {
   if ( !header_only && worstq_after >= SIP_REFIT_MIN_IMPROVEMENT_FACTOR * worstq_baseline ) {
    refit_rejected= 1;
   }
  }
 }
 if ( refit_rejected == 1 ) {
  if ( accept_if_not_worse == 1 ) {
   fprintf( stderr, "SIP_REFIT: the refit on the re-matched pairs is worse than the solution it would replace (worst-region %.3lf vs %.3lf arcsec) - keeping the current solution\n", worstq_after, worstq_baseline );
  } else if ( accept_if_not_worse == 2 ) {
   fprintf( stderr, "SIP_REFIT: the provisional rescue refit could not be evaluated - keeping the current solution\n" );
  } else {
   fprintf( stderr, "SIP_REFIT: refit does not sufficiently improve on the solution it would replace (best worst-region baseline %.3lf arcsec) - keeping the original\n", worstq_baseline );
   // Machine-readable companion to the line above, for the calling pipeline.
   //
   // Refusing the refit is normally the right answer and means nothing is
   // wrong: on a solution that is already good there is simply nothing left to
   // improve, and that is what almost every rejection is (measured over 643
   // rejections in one night of NMW-TexasTech data, the kept worst-region
   // baseline had a median of 0.44 arcsec and never exceeded 1.10 arcsec).
   //
   // The rare case that matters is a rejection where the solution being KEPT is
   // itself bad. Then the refusal is a symptom, not a verdict: the catalog
   // cross-match was made through a WCS too far off to pair stars with their
   // real counterparts in some region, so the pairs the refit was fitted to
   // are wrong there and no refit of THOSE pairs can be judged fairly. When
   // the refit nevertheless fits the frame as a whole to a small fraction of
   // a pixel, the wrong pairs are the only thing standing in its way, and the
   // caller can rescue the frame without a new plate solve: apply the refit
   // provisionally, re-match the catalog through it, refit again and judge
   // the result - see SIP_REFIT_RESCUE_MAX_RMS_PIX. That is reported with
   // return code 2 and nothing is printed as a rejection yet; the caller
   // prints the SIP_REFIT_REJECTED line itself if the rescue fails. When no
   // candidate fits that well the frame needs a fresh plate solve, which this
   // program does not do - so state the fact and let the caller act. In one
   // night of NMW-TexasTech data the two rejections with a bad baseline (21.2
   // and 24.5 arcsec) were exactly the two frames that needed re-solving.
   //
   // The caller decides what counts as "bad" because the caller knows the pixel
   // scale; here we only report, in a form a script can grep.
   if ( rescue != NULL && NULL == getenv( "VAST_SIP_REFIT_NO_RESCUE" ) && pixel_scale_arcsec > 0.0 && rescue_candidate_order >= 2 && worstq_baseline > SIP_REFIT_RESCUE_MIN_BASELINE_PIX * pixel_scale_arcsec ) {
    rescue->rescue_order= rescue_candidate_order;
    rescue->worstq_baseline_arcsec= worstq_baseline;
    rescue->rms_baseline_arcsec= rms_baseline;
    rescue->rescue_trial_rms_arcsec= rescue_candidate_rms;
    rescue->nmatched= nmatched;
    rescue->img_center_x= img_center_x;
    rescue->img_center_y= img_center_y;
    fprintf( stderr, "SIP_REFIT: the solution being kept is bad (worst region %.3lf arcsec, more than %.1lf pixel) while the order-%d trial fits the frame as a whole to %.3lf arcsec - the catalog pairs in the bad region are probably wrong rather than the model; attempting a rescue: provisional refit, catalog re-match, second refit\n", worstq_baseline, SIP_REFIT_RESCUE_MIN_BASELINE_PIX, rescue_candidate_order, rescue_candidate_rms );
    free( mx ); free( my ); free( mra ); free( mdec ); free( sep_arcsec ); free( sep_before ); free( keep ); free( row );
    gsl_matrix_free( X_design ); gsl_matrix_free( cov );
    gsl_vector_free( y_xi ); gsl_vector_free( y_eta ); gsl_vector_free( c_xi ); gsl_vector_free( c_eta );
    return 2;
   }
   print_sip_refit_rejected_line( fits_image_filename, worstq_baseline, rms_baseline, nmatched );
  }
  free( mx ); free( my ); free( mra ); free( mdec ); free( sep_arcsec ); free( sep_before ); free( keep ); free( row );
  gsl_matrix_free( X_design ); gsl_matrix_free( cov );
  gsl_vector_free( y_xi ); gsl_vector_free( y_eta ); gsl_vector_free( c_xi ); gsl_vector_free( c_eta );
  return 1;
 }

 // ---- Decompose the fitted polynomial into CD matrix + SIP coefficients ----
 // Term order in the fit: (i,j) with i+j=total, i ascending:
 // index 0: (0,0); 1: (0,1)->vs; 2: (1,0)->us; then higher totals.
 // Linear terms (unscaled pixels): coefficient/scale_norm.
 cd11= gsl_vector_get( c_xi, 2 ) / scale_norm;  // d xi / d u
 cd12= gsl_vector_get( c_xi, 1 ) / scale_norm;  // d xi / d v
 cd21= gsl_vector_get( c_eta, 2 ) / scale_norm; // d eta / d u
 cd22= gsl_vector_get( c_eta, 1 ) / scale_norm; // d eta / d v
 cd_det= cd11 * cd22 - cd12 * cd21;
 if ( fabs( cd_det ) < 1e-30 ) {
  fprintf( stderr, "SIP_REFIT: degenerate CD matrix - keeping the original solution\n" );
  free( mx ); free( my ); free( mra ); free( mdec ); free( sep_arcsec ); free( sep_before ); free( keep ); free( row );
  gsl_matrix_free( X_design ); gsl_matrix_free( cov );
  gsl_vector_free( y_xi ); gsl_vector_free( y_eta ); gsl_vector_free( c_xi ); gsl_vector_free( c_eta );
  return 1;
 }
 for ( ii= 0; ii <= SIP_REFIT_MAX_ORDER; ii++ ) {
  for ( jj= 0; jj <= SIP_REFIT_MAX_ORDER; jj++ ) {
   a_coef[ii][jj]= 0.0;
   b_coef[ii][jj]= 0.0;
   ap_coef[ii][jj]= 0.0;
   bp_coef[ii][jj]= 0.0;
  }
 }
 // SIP convention: xi = CD11*(u + A(u,v)) + CD12*(v + B(u,v)), analogous eta.
 // For each term with i+j>=2: [p_ij; q_ij]_unscaled = CD * [A_ij; B_ij]
 k= 0;
 for ( gtotal= 0; gtotal <= deg; gtotal++ ) {
  for ( gi= 0; gi <= gtotal; gi++ ) {
   jj= gtotal - gi;
   if ( gtotal >= 2 ) {
    coefxi_unscaled= gsl_vector_get( c_xi, k ) / pow( scale_norm, (double)gtotal );
    coefeta_unscaled= gsl_vector_get( c_eta, k ) / pow( scale_norm, (double)gtotal );
    a_coef[gi][jj]= ( cd22 * coefxi_unscaled - cd12 * coefeta_unscaled ) / cd_det;
    b_coef[gi][jj]= ( -cd21 * coefxi_unscaled + cd11 * coefeta_unscaled ) / cd_det;
   }
   k++;
  }
 }
 // ---- Fit the inverse SIP (AP/BP) on a regular grid ----
 ngrid= SIP_REFIT_INVERSE_GRID * SIP_REFIT_INVERSE_GRID;
 Xg= gsl_matrix_alloc( ngrid, nterms );
 ygu= gsl_vector_alloc( ngrid );
 ygv= gsl_vector_alloc( ngrid );
 cgu= gsl_vector_alloc( nterms );
 cgv= gsl_vector_alloc( nterms );
 if ( Xg != NULL && ygu != NULL && ygv != NULL && cgu != NULL && cgv != NULL ) {
  fit_wg= gsl_multifit_linear_alloc( ngrid, nterms );
  gk= 0;
  for ( gx= 0; gx < SIP_REFIT_INVERSE_GRID; gx++ ) {
   for ( gy= 0; gy < SIP_REFIT_INVERSE_GRID; gy++ ) {
    gu= -crpix1 + (double)naxis1 * (double)gx / (double)( SIP_REFIT_INVERSE_GRID - 1 );
    gv= -crpix2 + (double)naxis2 * (double)gy / (double)( SIP_REFIT_INVERSE_GRID - 1 );
    // forward distortion
    du_val= 0.0;
    dv_val= 0.0;
    for ( gtotal= 2; gtotal <= deg; gtotal++ ) {
     for ( gi= 0; gi <= gtotal; gi++ ) {
      jj= gtotal - gi;
      du_val= du_val + a_coef[gi][jj] * pow( gu, (double)gi ) * pow( gv, (double)jj );
      dv_val= dv_val + b_coef[gi][jj] * pow( gu, (double)gi ) * pow( gv, (double)jj );
     }
    }
    gU= gu + du_val;
    gV= gv + dv_val;
    sip_refit_monomials( gU / scale_norm, gV / scale_norm, deg, row );
    for ( term= 0; term < nterms; term++ )
     gsl_matrix_set( Xg, gk, term, row[term] );
    gsl_vector_set( ygu, gk, gu - gU );
    gsl_vector_set( ygv, gk, gv - gV );
    gk++;
   }
  }
  gsl_multifit_linear( Xg, ygu, cgu, cov, &chisq, fit_wg );
  gsl_multifit_linear( Xg, ygv, cgv, cov, &chisq, fit_wg );
  gsl_multifit_linear_free( fit_wg );
  k= 0;
  for ( gtotal= 0; gtotal <= deg; gtotal++ ) {
   for ( gi= 0; gi <= gtotal; gi++ ) {
    jj= gtotal - gi;
    ap_coef[gi][jj]= gsl_vector_get( cgu, k ) / pow( scale_norm, (double)gtotal );
    bp_coef[gi][jj]= gsl_vector_get( cgv, k ) / pow( scale_norm, (double)gtotal );
    k++;
   }
  }
 }
 if ( Xg != NULL ) gsl_matrix_free( Xg );
 if ( ygu != NULL ) gsl_vector_free( ygu );
 if ( ygv != NULL ) gsl_vector_free( ygv );
 if ( cgu != NULL ) gsl_vector_free( cgu );
 if ( cgv != NULL ) gsl_vector_free( cgv );

 // ---- Write the refit solution into the FITS header ----
 // (skipped when the solved image is a symbolic link - see the
 // header_write_blocked_symlink comment above; the in-memory star position
 // recompute below still runs so the output catalog carries the refit)
 if ( header_write_blocked_symlink == 0 ) {
 // Work beside the original. The hard link saves its old inode without a
 // second image copy; it is retained if rollback ever fails. Neither the
 // published header nor stars[] changes until regeneration has succeeded.
 refit_write_result= 1;
 sprintf( refit_directory, "%s.sip_refit.XXXXXX", solved_image_filename );
 if ( NULL == mkdtemp( refit_directory ) ) {
  fprintf( stderr, "SIP_REFIT: cannot create a private directory - keeping the original solution\n" );
  goto refit_cleanup;
 }
 sprintf( candidate_image, "%s/candidate.fits", refit_directory );
 sprintf( candidate_catalog, "%s/candidate.wcscat", refit_directory );
 sprintf( original_image_link, "%s/original.fits", refit_directory );
 if ( 0 != copy_file_bytes( solved_image_filename, candidate_image ) ||
      0 != copy_file_bytes( wcs_catalog_filename_for_regen, candidate_catalog ) ||
      0 != link( solved_image_filename, original_image_link ) ) {
  fprintf( stderr, "SIP_REFIT: cannot prepare the candidate and backup - keeping the original solution\n" );
  goto refit_candidate_failed;
 }
 if ( 0 == stat( solved_image_filename, &stat_of_solved_image ) ) {
  if ( 0 != chmod( candidate_image, stat_of_solved_image.st_mode & 0777 ) ) {
   goto refit_candidate_failed;
  }
 }
 status= 0;
 if ( 0 != fits_open_file( &fptr, candidate_image, READWRITE, &status ) ) {
  fprintf( stderr, "SIP_REFIT: cannot open the candidate for writing - keeping the original solution\n" );
  goto refit_candidate_failed;
 }
 fits_update_key( fptr, TSTRING, "CTYPE1", (void *)"RA---TAN-SIP", NULL, &status );
 fits_update_key( fptr, TSTRING, "CTYPE2", (void *)"DEC--TAN-SIP", NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CRVAL1", &crval1, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CRVAL2", &crval2, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CRPIX1", &crpix1, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CRPIX2", &crpix2, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CD1_1", &cd11, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CD1_2", &cd12, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CD2_1", &cd21, NULL, &status );
 fits_update_key( fptr, TDOUBLE, "CD2_2", &cd22, NULL, &status );
 // remove keywords of possible previous distortion representations
 for ( ii= 0; ii <= 9; ii++ ) {
  for ( jj= 0; jj <= 9; jj++ ) {
   sprintf( keyname, "A_%d_%d", ii, jj );
   sip_refit_delete_key( fptr, keyname, &status );
   sprintf( keyname, "B_%d_%d", ii, jj );
   sip_refit_delete_key( fptr, keyname, &status );
   sprintf( keyname, "AP_%d_%d", ii, jj );
   sip_refit_delete_key( fptr, keyname, &status );
   sprintf( keyname, "BP_%d_%d", ii, jj );
   sip_refit_delete_key( fptr, keyname, &status );
  }
 }
 for ( ii= 0; ii <= 39; ii++ ) {
  sprintf( keyname, "PV1_%d", ii );
  sip_refit_delete_key( fptr, keyname, &status );
  sprintf( keyname, "PV2_%d", ii );
  sip_refit_delete_key( fptr, keyname, &status );
 }
 sip_refit_delete_key( fptr, (char *)"CDELT1", &status );
 sip_refit_delete_key( fptr, (char *)"CDELT2", &status );
 sip_refit_delete_key( fptr, (char *)"CROTA1", &status );
 sip_refit_delete_key( fptr, (char *)"CROTA2", &status );
 sip_refit_delete_key( fptr, (char *)"A_ORDER", &status );
 sip_refit_delete_key( fptr, (char *)"B_ORDER", &status );
 sip_refit_delete_key( fptr, (char *)"AP_ORDER", &status );
 sip_refit_delete_key( fptr, (char *)"BP_ORDER", &status );
 order_long= (long)deg;
 fits_update_key( fptr, TLONG, "A_ORDER", &order_long, NULL, &status );
 fits_update_key( fptr, TLONG, "B_ORDER", &order_long, NULL, &status );
 fits_update_key( fptr, TLONG, "AP_ORDER", &order_long, NULL, &status );
 fits_update_key( fptr, TLONG, "BP_ORDER", &order_long, NULL, &status );
 for ( gtotal= 2; gtotal <= deg; gtotal++ ) {
  for ( gi= 0; gi <= gtotal; gi++ ) {
   jj= gtotal - gi;
   sprintf( keyname, "A_%d_%d", gi, jj );
   fits_update_key( fptr, TDOUBLE, keyname, &a_coef[gi][jj], NULL, &status );
   sprintf( keyname, "B_%d_%d", gi, jj );
   fits_update_key( fptr, TDOUBLE, keyname, &b_coef[gi][jj], NULL, &status );
  }
 }
 for ( gtotal= 0; gtotal <= deg; gtotal++ ) {
  for ( gi= 0; gi <= gtotal; gi++ ) {
   jj= gtotal - gi;
   sprintf( keyname, "AP_%d_%d", gi, jj );
   fits_update_key( fptr, TDOUBLE, keyname, &ap_coef[gi][jj], NULL, &status );
   sprintf( keyname, "BP_%d_%d", gi, jj );
   fits_update_key( fptr, TDOUBLE, keyname, &bp_coef[gi][jj], NULL, &status );
  }
 }
 sprintf( history_string, "VaST SIP refit from %d UCAC5 matches: order %d, robust RMS %.3lf->%.3lf arcsec", nmatched, deg, rms_before, rms_after );
 fits_write_history( fptr, history_string, &status );
 fits_close_file( fptr, &status );
 if ( status != 0 ) {
  fprintf( stderr, "SIP_REFIT: FITS status %d while writing the candidate - keeping the original solution\n", status );
  goto refit_candidate_failed;
 }
 get_path_to_vast( path_to_vast_string );
 sprintf( regen_command, "\"%s\"lib/correct_sextractor_wcs_catalog_using_xy2sky.sh \"%s\" \"%s\"", path_to_vast_string, candidate_image, candidate_catalog );
 if ( 0 != system( regen_command ) ) {
  fprintf( stderr, "SIP_REFIT: failed to regenerate the candidate catalog - keeping the original solution\n" );
  goto refit_candidate_failed;
 }
 if ( 0 != rename( candidate_image, solved_image_filename ) ) {
  fprintf( stderr, "SIP_REFIT: cannot publish the candidate image - keeping the original solution\n" );
  goto refit_candidate_failed;
 }
 if ( 0 != rename( candidate_catalog, wcs_catalog_filename_for_regen ) ) {
  fprintf( stderr, "SIP_REFIT: cannot publish the candidate catalog - restoring the original image\n" );
  if ( 0 != rename( original_image_link, solved_image_filename ) ) {
   fprintf( stderr, "SIP_REFIT: ERROR restoring %s; the original is retained in %s\n", solved_image_filename, original_image_link );
   refit_write_result= -1;
   goto refit_cleanup;
  }
  goto refit_candidate_failed;
 }
 unlink( original_image_link );
 rmdir( refit_directory );
 } // if ( header_write_blocked_symlink == 0 ) - end of the FITS header write

 if ( header_only ) {
  fprintf( stderr, "SIP_REFIT: applied the refit solution (order %d, robust RMS %.3lf -> %.3lf arcsec) to the FITS header and .wcscat only, keeping the corrected catalog positions\n", deg, rms_before, rms_after );
  refit_write_result= SIP_REFIT_HEADER_ONLY;
  goto refit_cleanup;
 }

 // ---- Recompute the star positions from the refit solution ----
 for ( i= 0; i < N; i++ ) {
  us= ( stars[i].x_pix - crpix1 ) / scale_norm;
  vs= ( stars[i].y_pix - crpix2 ) / scale_norm;
  sip_refit_monomials( us, vs, deg, row );
  xi= 0.0;
  eta= 0.0;
  for ( term= 0; term < nterms; term++ ) {
   xi= xi + gsl_vector_get( c_xi, term ) * row[term];
   eta= eta + gsl_vector_get( c_eta, term ) * row[term];
  }
  sip_refit_tan_deproject( xi, eta, a0_rad, d0_rad, &ra_model, &dec_model );
  stars[i].ra_deg_measured= ra_model;
  stars[i].dec_deg_measured= dec_model;
  stars[i].ra_deg_measured_orig= ra_model;
  stars[i].dec_deg_measured_orig= dec_model;
  stars[i].cos_dec_measured= cos( dec_model * M_PI / 180.0 );
  // refresh the catalog-minus-measured offsets consumed by the plane-fit
  // stage of correct_measured_positions(); leaving the pre-refit values
  // here would re-apply the old TAN error field to the refit positions
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   stars[i].d_ra= ra_diff_normalized_for_wraparound( stars[i].catalog_ra, ra_model );
   stars[i].d_dec= stars[i].catalog_dec - dec_model;
  }
  stars[i].corrected_ra_planefit= ra_model;
  stars[i].corrected_dec_planefit= dec_model;
  stars[i].corrected_mag_ra= ra_model;
  stars[i].corrected_mag_dec= dec_model;
  stars[i].corrected_ra_local= ra_model;
  stars[i].corrected_dec_local= dec_model;
 }

 // The candidate header and catalog were published with checked rollback
 // above (two renames, not an atomic transaction for concurrent readers). A
 // protected symlink deliberately uses catalog-only in-memory coordinates.
 if ( header_write_blocked_symlink == 0 ) {
  fprintf( stderr, "SIP_REFIT: applied the refit solution (order %d, robust RMS %.3lf -> %.3lf arcsec)\n", deg, rms_before, rms_after );
 } else {
  fprintf( stderr, "SIP_REFIT: applied the refit solution to the output catalog positions only (order %d, robust RMS %.3lf -> %.3lf arcsec); the image header was NOT rewritten as %s is a symbolic link\n", deg, rms_before, rms_after, solved_image_filename );
 }

 if ( rms_after_out != NULL ) {
  *rms_after_out= rms_after;
 }
 refit_write_result= 0;
 goto refit_cleanup;

refit_candidate_failed:
 unlink( candidate_image );
 unlink( candidate_catalog );
 unlink( original_image_link );
 rmdir( refit_directory );
refit_cleanup:
 free( mx ); free( my ); free( mra ); free( mdec ); free( sep_arcsec ); free( sep_before ); free( keep ); free( row );
 gsl_matrix_free( X_design ); gsl_matrix_free( cov );
 gsl_vector_free( y_xi ); gsl_vector_free( y_eta ); gsl_vector_free( c_xi ); gsl_vector_free( c_eta );
 return refit_write_result;
}

// Catalog-match fields of a detected star, saved before the post-refit
// catalog re-match so a failed re-match can restore the pairs of the initial
// matching. The corrected-position chains are not touched by the search
// itself (they change only in correct_measured_positions(), which runs after
// a successful re-match), and the photometric catalog fields are still unset
// at that point, so neither needs a backup.
struct detected_star_match_backup {
 int matched_with_astrometric_catalog;
 int matched_with_photometric_catalog;
 double match_distance_astrometric_catalog_arcsec;
 double d_ra;
 double d_dec;
 double catalog_ra;
 double catalog_dec;
 double catalog_ra_original;
 double catalog_dec_original;
 double catalog_mag;
 double catalog_mag_err;
};

static void save_catalog_match_state( struct detected_star *stars, int N, struct detected_star_match_backup *backup ) {
 int i;
 for ( i= 0; i < N; i++ ) {
  backup[i].matched_with_astrometric_catalog= stars[i].matched_with_astrometric_catalog;
  backup[i].matched_with_photometric_catalog= stars[i].matched_with_photometric_catalog;
  backup[i].match_distance_astrometric_catalog_arcsec= stars[i].match_distance_astrometric_catalog_arcsec;
  backup[i].d_ra= stars[i].d_ra;
  backup[i].d_dec= stars[i].d_dec;
  backup[i].catalog_ra= stars[i].catalog_ra;
  backup[i].catalog_dec= stars[i].catalog_dec;
  backup[i].catalog_ra_original= stars[i].catalog_ra_original;
  backup[i].catalog_dec_original= stars[i].catalog_dec_original;
  backup[i].catalog_mag= stars[i].catalog_mag;
  backup[i].catalog_mag_err= stars[i].catalog_mag_err;
 }
 return;
}

static void restore_catalog_match_state( struct detected_star *stars, int N, struct detected_star_match_backup *backup ) {
 int i;
 for ( i= 0; i < N; i++ ) {
  stars[i].matched_with_astrometric_catalog= backup[i].matched_with_astrometric_catalog;
  stars[i].matched_with_photometric_catalog= backup[i].matched_with_photometric_catalog;
  stars[i].match_distance_astrometric_catalog_arcsec= backup[i].match_distance_astrometric_catalog_arcsec;
  stars[i].d_ra= backup[i].d_ra;
  stars[i].d_dec= backup[i].d_dec;
  stars[i].catalog_ra= backup[i].catalog_ra;
  stars[i].catalog_dec= backup[i].catalog_dec;
  stars[i].catalog_ra_original= backup[i].catalog_ra_original;
  stars[i].catalog_dec_original= backup[i].catalog_dec_original;
  stars[i].catalog_mag= backup[i].catalog_mag;
  stars[i].catalog_mag_err= backup[i].catalog_mag_err;
 }
 return;
}

// Number of stars whose current position (stars[].ra_deg_measured, which an
// applied refit sets to the refit model for every star) differs from the
// saved one by more than limit_arcsec; the largest shift is returned in
// *max_shift_arcsec. For the settle test of the re-match loop in main().
static int count_stars_moved_by_refit( struct detected_star *stars, int N, double *previous_ra_deg, double *previous_dec_deg, double limit_arcsec, double *max_shift_arcsec ) {
 int i, n_moved;
 double cos_dec, delta_ra, shift_arcsec;
 n_moved= 0;
 *max_shift_arcsec= 0.0;
 for ( i= 0; i < N; i++ ) {
  cos_dec= cos( previous_dec_deg[i] * M_PI / 180.0 );
  delta_ra= ra_diff_normalized_for_wraparound( stars[i].ra_deg_measured, previous_ra_deg[i] );
  shift_arcsec= 3600.0 * sqrt( delta_ra * cos_dec * delta_ra * cos_dec + ( stars[i].dec_deg_measured - previous_dec_deg[i] ) * ( stars[i].dec_deg_measured - previous_dec_deg[i] ) );
  if ( shift_arcsec > *max_shift_arcsec ) {
   *max_shift_arcsec= shift_arcsec;
  }
  if ( shift_arcsec > limit_arcsec ) {
   n_moved++;
  }
 }
 return n_moved;
}

// Quadrant of a pixel position, same convention as print_wcs_quality_diagnostic():
// 0 = lower-left, 1 = lower-right, 2 = upper-left, 3 = upper-right
static int quadrant_index_of_pixel_position( double x_pix, double y_pix, double img_cx, double img_cy ) {
 if ( x_pix < img_cx ) {
  return ( y_pix < img_cy ) ? 0 : 2;
 }
 return ( y_pix < img_cy ) ? 1 : 3;
}

// Local position corrections on the final solution after a catalog
// re-match (the same sequence as in the iteration loop of main()): fit the
// corrections, drop the pairs that fall outside the second-step radius, fit
// again. A failure is not fatal: the positions then stay at the refit model.
static void recompute_local_corrections_after_rematch( struct detected_star *stars, int N, struct str_catalog_search_parameters *catalog_search_parameters ) {
 int i;
 if ( 0 != correct_measured_positions( stars, N, REFERENCE_LOCAL_SOLUTION_RADIUS_DEG, 1, catalog_search_parameters ) ) {
  fprintf( stderr, "WARNING: correct_measured_positions() failed after the re-match - the positions stay at the refit model\n" );
  return;
 }
 for ( i= 0; i < N; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 ) {
   if ( compute_distance_on_sphere( stars[i].catalog_ra, stars[i].catalog_dec, stars[i].corrected_ra_local, stars[i].corrected_dec_local ) > catalog_search_parameters->search_radius_second_step_deg ) {
    stars[i].matched_with_astrometric_catalog= 0;
   }
  }
 }
 if ( 0 != correct_measured_positions( stars, N, REFERENCE_LOCAL_SOLUTION_RADIUS_DEG, 0, catalog_search_parameters ) ) {
  fprintf( stderr, "WARNING: correct_measured_positions() failed after the re-match - the positions stay at the refit model\n" );
 }
 return;
}

int main( int argc, char **argv ) {

 /////////////////////////////////////
 // Options for getopt()
 char *cvalue= NULL;
 char *env_forced_phot_calib_method= NULL;
 const char *output_catalog= NULL;
 const char *const shortopt= "ni:f:o:";
 const struct option longopt[]= {
     { "no_photometric_catalog", 0, NULL, 'n' }, { "iterations", 1, NULL, 'i' }, { "fov", 1, NULL, 'f' }, { "output_catalog", 1, NULL, 'o' }, { NULL, 0, NULL, 0 } }; // NULL string must be in the end
 int nextopt;
 /////////////////////////////////////

 int use_photometric_catalog= 1;
 int photometric_lookup_result;
 int requested_number_of_iterations= MAX_NUMBER_OF_ITERATIONS_FOR_UCAC5_MATCH;

 int number_of_stars_in_wcs_catalog;
 struct detected_star *stars;
 char fits_image_filename[FILENAME_LENGTH];
 char wcs_basename_fits_image_filename[FILENAME_LENGTH];
 int i;

 double approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;

 int stars_matched_at_previous_iteration, stars_matched_at_this_iteration;

 struct str_catalog_search_parameters catalog_search_parameters;

 int solution_iteration;

 // Post-refit catalog re-match
 int refit_applied;
 double refit_rms_after_arcsec;
 double second_refit_rms_after_arcsec;
 double rematch_radius_deg;
 double saved_search_radius_deg;
 int stars_matched_before_rematch, stars_matched_after_rematch;
 int rematch_ok;
 struct detected_star_match_backup *match_backup;
 int rematch_cycle;
 double *settle_previous_ra_deg;
 double *settle_previous_dec_deg;
 int settle_n_moved;
 double settle_limit_arcsec;
 double settle_max_shift_arcsec;
 int rescue_initial_quadrant_count[4];
 int rescue_final_quadrant_count[4];
 int rescue_quadrant_index;
 int rescue_coverage_ok;
 // Rescue of a refused refit, see SIP_REFIT_RESCUE_MAX_RMS_PIX
 int refit_result;
 struct sip_refit_rescue_info rescue_info;
 int rescue_attempted;
 struct detected_star *rescue_backup_stars;
 char rescue_solved_image_filename[FILENAME_LENGTH];
 char rescue_wcs_catalog_filename[FILENAME_LENGTH];
 char rescue_backup_image_filename[FILENAME_LENGTH + 32];
 char rescue_backup_catalog_filename[FILENAME_LENGTH + 32];
 char rescue_image_basename_for_log[FILENAME_LENGTH];
 struct stat rescue_stat_of_solved_image;
 double rescue_final_worstq_arcsec;
 int rescue_nmatched_final;

 FILE *pipe_for_try_to_guess_image_fov;
 char command_string[2 * FILENAME_LENGTH + VAST_PATH_MAX];

 char path_to_vast_string[VAST_PATH_MAX];
#ifdef DEBUGFILES
 FILE *solve_plate_debug;
#endif
 // Arm the parent-death watchdog as early as possible so an orphaned
 // solve_plate_with_UCAC5 cannot keep running after its launcher is killed.
 exit_when_parent_dies();

 get_path_to_vast( path_to_vast_string );

 number_of_stars_in_wcs_catalog= 0; // =0 just in case

 if ( argc < 2 ) {
  fprintf( stderr, "Usage: %s myfitsimage.fits [--fov APPROXIMATE_FIELD_OF_VIEW_ARCMIN] [--iterations NUMBER_OF_ITERATIONS] [--no_photometric_catalog] [--output_catalog FILE]\nWith --output_catalog, compute a fresh match catalog and write it to FILE.\n\nExamples: %s myfitsimage.fits\n          %s myfitsimage.fits -f 40\n", argv[0], argv[0], argv[0] );
  return 1;
 }

 // Parse command line arguments
 fprintf( stderr, "Parsing command line arguments...\n" );
 while ( nextopt= getopt_long( argc, argv, shortopt, longopt, NULL ), nextopt != -1 ) {
  switch ( nextopt ) {
  case 'o':
   output_catalog= optarg;
   break;
  case 'n':
   fprintf( stdout, "Option '-n' not using photometric catalogs, just stick with astrometry\n" );
   use_photometric_catalog= 0;
   break;
  case 'i':
   cvalue= optarg;
   if ( 1 == is_file( cvalue ) ) {
    fprintf( stderr, "Option '-i' requires an argument: maximum number of iterations\n" );
    exit( EXIT_FAILURE );
   }
   requested_number_of_iterations= atoi( cvalue );
   if ( requested_number_of_iterations < 1 || requested_number_of_iterations > 10 ) {
    fprintf( stderr, "WARNING: maximum number of iterations %d is set incorrectly!\nResorting to the default value of %d\n", requested_number_of_iterations, MAX_NUMBER_OF_ITERATIONS_FOR_UCAC5_MATCH );
    requested_number_of_iterations= MAX_NUMBER_OF_ITERATIONS_FOR_UCAC5_MATCH;
   }
   fprintf( stdout, "opt '-i': %d is the maximum number of iterations\n", requested_number_of_iterations );
   break;
  case 'f':
   cvalue= optarg;
   if ( 1 == is_file( cvalue ) ) {
    fprintf( stderr, "Option '-%c' requires an argument: field of view in arcminutes\n", optopt );
    exit( EXIT_FAILURE );
   }
   approximate_field_of_view_arcmin= atof( cvalue );
   if ( approximate_field_of_view_arcmin < 2.0 || approximate_field_of_view_arcmin > 600.0 ) {
    fprintf( stderr, "WARNING: the field of view %lf seems to be set incorrectly!\nResorting to the default value of %lf\n", approximate_field_of_view_arcmin, DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN );
    approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
   }
   fprintf( stdout, "opt '-%c': %lf is the field of view in arcminutes\n", optopt, approximate_field_of_view_arcmin );
   break;
  case '?':
   fprintf( stderr, "ERROR: unknown option!\n" );
   exit( EXIT_FAILURE );
   break;
  case -1:
   fprintf( stderr, "Done parsing the options\n" );
   break;
  }
 }

 if ( optind >= argc ) {
  fprintf( stderr, "ERROR: missing input FITS image\n" );
  return 1;
 }

 // A deployment that calibrates magnitudes with the local Tycho-2 catalog
 // (util/calibrate_single_image_with_tycho2.sh keys on the same environment
 // variable) never reads the APASS columns of the output catalog, so skip
 // the slow remote APASS/Pan-STARRS VizieR queries in that configuration.
 // The explicit --no_photometric_catalog command line option does the same.
 env_forced_phot_calib_method= getenv( "FORCED_PHOTOMETRY_CALIBRATION_METHOD" );
 if ( NULL != env_forced_phot_calib_method ) {
  if ( 0 == strcmp( env_forced_phot_calib_method, "tycho2" ) ) {
   fprintf( stdout, "FORCED_PHOTOMETRY_CALIBRATION_METHOD=tycho2 - not using remote photometric catalogs, just stick with astrometry\n" );
   use_photometric_catalog= 0;
  }
 }

 // strncpy(fits_image_filename, argv[optind], FILENAME_LENGTH);
 if ( 0 != any_unusual_characters_in_string( argv[optind] ) ) {
  fprintf( stderr, "ERROR preparing to encode the input file name\n" );
  exit( EXIT_FAILURE );
 }
 if ( 0 != safely_encode_user_input_string( fits_image_filename, argv[optind], FILENAME_LENGTH ) ) {
  fprintf( stderr, "ERROR trying to encode the input file name\n" );
  exit( EXIT_FAILURE );
 }
 fits_image_filename[FILENAME_LENGTH - 1]= '\0';

 //
 replace_file_with_symlink_if_filename_contains_white_spaces( fits_image_filename );
 cutout_green_channel_out_of_RGB_DSLR_image( fits_image_filename );
 //

 // Check if the input file has already been processed
 if ( output_catalog == NULL && 1 == check_if_the_output_catalog_already_exist( fits_image_filename ) ) {
  return 0;
 }

 // Test if whatever is provided as argv[1] is actually a readable FITS file
 if ( 0 != fitsfile_read_check( fits_image_filename ) ) {
  fprintf( stderr, "ERROR reading FITS file %s\n", fits_image_filename );
  return 1;
 }

 if ( approximate_field_of_view_arcmin == DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN ) {
  if ( NULL != strstr( fits_image_filename, "wcs_" ) ) {
   // If the input is already a VaST plate-solved image, we want the exact field of view, not a guess
   sprintf( command_string, "%sutil/fov_of_wcs_calibrated_image.sh %s | grep 'Image size:' | awk -F\"[ 'x]\" '{if ($3 > $4) print $3; else print $4}'", path_to_vast_string, fits_image_filename );
   pipe_for_try_to_guess_image_fov= popen( command_string, "r" );
   if ( NULL == pipe_for_try_to_guess_image_fov ) {
    fprintf( stderr, "WARNING: failed to run command: %s\n", command_string );
    approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
   } else {
    if ( 1 == fscanf( pipe_for_try_to_guess_image_fov, "%lf", &approximate_field_of_view_arcmin ) ) {
     pclose( pipe_for_try_to_guess_image_fov );
     // A wcs_*-named image that carries no actual WCS (e.g. a deliberately
     // stripped working copy made for a fresh solve) yields a zero or absurd
     // field of view here - reset to the default so the guessing code below runs
     if ( approximate_field_of_view_arcmin < 2.0 ) {
      fprintf( stderr, "WARNING: implausible field of view %lf arcmin extracted from the image WCS - will try to guess the field of view another way\n", approximate_field_of_view_arcmin );
      approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
     }
    } else {
     pclose( pipe_for_try_to_guess_image_fov ); // ???
     fprintf( stderr, "WARNING: error parsing the output of the command: %s\n", command_string );
     approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
    }
   }
  }
 } // if ( approximate_field_of_view_arcmin == DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN ) {

 if ( approximate_field_of_view_arcmin == DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN ) {
  // If the input image is not plate-solved or something whent wrong while extracting its Fov - we try to guess
  sprintf( command_string, "%slib/try_to_guess_image_fov %s", path_to_vast_string, fits_image_filename );
  pipe_for_try_to_guess_image_fov= popen( command_string, "r" );
  if ( NULL == pipe_for_try_to_guess_image_fov ) {
   fprintf( stderr, "WARNING: failed to run command: %s\n", command_string );
   approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
  } else {
   if ( 1 == fscanf( pipe_for_try_to_guess_image_fov, "%lf", &approximate_field_of_view_arcmin ) ) {
    pclose( pipe_for_try_to_guess_image_fov );
   } else {
    pclose( pipe_for_try_to_guess_image_fov ); // ???
    fprintf( stderr, "WARNING: error parsing the output of the command: %s\n", command_string );
    approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
   }
  }
 } // if ( approximate_field_of_view_arcmin == DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN ) {

 // **** Blind plate solution with Astrometry.net ****
 if ( 0 != blind_plate_solve_with_astrometry_net( fits_image_filename, approximate_field_of_view_arcmin ) ) {
  fprintf( stderr, "ERROR: cannot perform blind plate solution.\n" );
  return 1;
 }

 stars= malloc( MAX_NUMBER_OF_STARS * sizeof( struct detected_star ) );
 if ( stars == NULL ) {
  fprintf( stderr, "ERROR: Couldn't allocate memory for stars(solve_plate_with_UCAC5.c)\n" );
  exit( EXIT_FAILURE );
 };

 // **** Read the star catalog ****
 fprintf( stderr, "%s is preparing to read a catalog corresponding to the image %s\n", argv[0], fits_image_filename );
 if ( 0 != read_wcs_catalog( fits_image_filename, stars, &number_of_stars_in_wcs_catalog ) ) {
  fprintf( stderr, "ERROR: reading SExtractor catalog file...\n" );
  free( stars );
  return 1;
 }
 if ( number_of_stars_in_wcs_catalog < MIN_NUMBER_OF_STARS_ON_FRAME ) {
  fprintf( stderr, "ERROR: number_of_stars_in_wcs_catalog=%d", number_of_stars_in_wcs_catalog );
  free( stars );
  return 1;
 } else {
  fprintf( stderr, "%s got %d stars from the SExtractor catalog\n", argv[0], number_of_stars_in_wcs_catalog );
 }
 qsort( stars, number_of_stars_in_wcs_catalog, sizeof( struct detected_star ), compare_star_on_mag_solve );

 // TEST //
 // for(i=0;i<number_of_stars_in_wcs_catalog;i++){
 // if( i==1000 )break;
 // fprintf(stderr, "%04d  %8.4lf %d\n", i, stars[i].mag, stars[i].flag );
 //}
 //////////

 // Make sure all stars have a flag that they are not matched with a catalog yet
 // for(i=0;i<number_of_stars_in_wcs_catalog;i++)stars[i].matched_with_catalog=0;

 // Update cataog search parameters base on FoV of the solved image
 wcs_basename( fits_image_filename, wcs_basename_fits_image_filename );
 sprintf( command_string, "%sutil/fov_of_wcs_calibrated_image.sh %s | grep 'Image size:' | awk -F\"[ 'x]\" '{if ($3 > $4) print $3; else print $4}'", path_to_vast_string, wcs_basename_fits_image_filename );
 // sprintf( command_string, "%sutil/fov_of_wcs_calibrated_image.sh %s | grep 'Image size:' | awk -F\"[ 'x]\" '{if ($3 > $4) print $3; else print $4}'", path_to_vast_string, wcs_basename( fits_image_filename ) );
 pipe_for_try_to_guess_image_fov= popen( command_string, "r" );
 if ( NULL == pipe_for_try_to_guess_image_fov ) {
  fprintf( stderr, "WARNING: failed to run command: %s\n", command_string );
  // approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
 } else {
  if ( 1 == fscanf( pipe_for_try_to_guess_image_fov, "%lf", &approximate_field_of_view_arcmin ) ) {
   pclose( pipe_for_try_to_guess_image_fov );
  } else {
   pclose( pipe_for_try_to_guess_image_fov ); // ???
   fprintf( stderr, "WARNING: error parsing the output of the command: %s\n", command_string );
   approximate_field_of_view_arcmin= DEFAULT_APPROXIMATE_FIELD_OF_VIEW_ARCMIN;
  }
  fprintf( stderr, "Updated FoV from the plate-solved image: %.1lf'\n", approximate_field_of_view_arcmin );
 }

 fprintf( stderr, "Seting catalog search parameters based on the expected field of view %.1lf arcmin\n", approximate_field_of_view_arcmin );
 set_catalog_search_parameters( approximate_field_of_view_arcmin, &catalog_search_parameters );

 // **** Querry UCAC5 ****
 fprintf( stderr, "\nITERATION 01 -- talking to VizieR, this might be slow!\n" );
 // if( 0!=search_UCAC4_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters) ){fprintf(stderr,"ERROR running vizquery\n");return 1;}
 if ( 0 != search_UCAC5_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters ) ) {
  fprintf( stderr, "ERROR: the UCAC5 catalog search failed\n" );
  free( stars );
  return 1;
 }

 // Check if there is any hope
 // compute the number of matched stars
 for ( stars_matched_at_this_iteration= 0, i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 )
   stars_matched_at_this_iteration++;
 }
 //////// EVIL HARDCODED NUMBER
 if ( stars_matched_at_this_iteration < 50 ) {
  fprintf( stderr, "\nRetrying with a larger catalog search radius.\n" );
  catalog_search_parameters.search_radius_deg= 2.0 * catalog_search_parameters.search_radius_deg;
  catalog_search_parameters.search_radius_second_step_deg= 2.0 * catalog_search_parameters.search_radius_second_step_deg;
  // We need to reset matched_with_astrometric_catalog flags before re-running the search!
  for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   stars[i].matched_with_astrometric_catalog= 0;
  }
  //
  // if( 0!=search_UCAC4_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters) ){fprintf(stderr,"ERROR running vizquery\n");return 1;}
  if ( 0 != search_UCAC5_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters ) ) {
   fprintf( stderr, "ERROR: the UCAC5 catalog search failed\n" );
   free( stars );
   return 1;
  }
  // if we are still here - re-compute the number of stars matched at this iteration
  for ( stars_matched_at_this_iteration= 0, i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 )
    stars_matched_at_this_iteration++;
  }
 } // if( stars_matched_at_this_iteration < 50 ) {

 // Correct the measured positions
 fprintf( stderr, "Correcting the measured astrometric positions...\n" );
 if ( 0 != correct_measured_positions( stars, number_of_stars_in_wcs_catalog, REFERENCE_LOCAL_SOLUTION_RADIUS_DEG, 1, &catalog_search_parameters ) ) {
  fprintf( stderr, "\nERROR running correct_measured_positions()\n\n" );
  free( stars );
  return 1;
 }

 fprintf( stderr, "Removing outliers...\n" );
 // Remove outliers (likley wrong identifications)
 for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ )
  if ( stars[i].matched_with_astrometric_catalog == 1 )
   if ( compute_distance_on_sphere( stars[i].catalog_ra, stars[i].catalog_dec, stars[i].corrected_ra_local, stars[i].corrected_dec_local ) > catalog_search_parameters.search_radius_second_step_deg )
    stars[i].matched_with_astrometric_catalog= 0;

 // re-compute correct the measured positions
 fprintf( stderr, "Correcting the measured astrometric positions...\n" );
 if ( 0 != correct_measured_positions( stars, number_of_stars_in_wcs_catalog, REFERENCE_LOCAL_SOLUTION_RADIUS_DEG, 0, &catalog_search_parameters ) ) {
  fprintf( stderr, "\nERROR running correct_measured_positions()\n\n" );
  free( stars );
  return 1;
 }

 // compute the number of matched stars
 for ( stars_matched_at_this_iteration= 0, i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 )
   stars_matched_at_this_iteration++;
 }
 stars_matched_at_previous_iteration= stars_matched_at_this_iteration;

 // Apply the local corrections and iterate to find a better plate solution
 // for ( solution_iteration= 2; solution_iteration <= MAX_NUMBER_OF_ITERATIONS_FOR_UCAC5_MATCH; solution_iteration++ ) {
 for ( solution_iteration= 2; solution_iteration <= requested_number_of_iterations; solution_iteration++ ) {

  fprintf( stderr, "\nITERATION %02d -- talking to VizieR, this might be slow!\n", solution_iteration );
  for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   stars[i].ra_deg_measured= stars[i].corrected_ra_local;
   stars[i].dec_deg_measured= stars[i].corrected_dec_local;
   stars[i].cos_dec_measured= cos( stars[i].dec_deg_measured * M_PI / 180.0 ); // update precomputed value
   // Make sure all stars have a flag that they are not matched with a catalog yet
   stars[i].matched_with_astrometric_catalog= 0;
   //
   stars[i].matched_with_photometric_catalog= 0;
  }
  // search_UCAC4_with_vizquery( stars, number_of_stars_in_wcs_catalog);
  // if( 0!=search_UCAC4_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters) ){fprintf(stderr,"ERROR running vizquery\n");return 1;}
  if ( 0 != search_UCAC5_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters ) ) {
   fprintf( stderr, "ERROR: the UCAC5 catalog search failed\n" );
   free( stars );
   return 1;
  }
  if ( 0 != correct_measured_positions( stars, number_of_stars_in_wcs_catalog, REFERENCE_LOCAL_SOLUTION_RADIUS_DEG, 1, &catalog_search_parameters ) ) {
   fprintf( stderr, "\nERROR running correct_measured_positions()\n\n" );
   free( stars );
   return 1;
  }

  // remove outliers
  for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ )
   if ( stars[i].matched_with_astrometric_catalog == 1 )
    if ( compute_distance_on_sphere( stars[i].catalog_ra, stars[i].catalog_dec, stars[i].corrected_ra_local, stars[i].corrected_dec_local ) > catalog_search_parameters.search_radius_second_step_deg )
     stars[i].matched_with_astrometric_catalog= 0;
  // re-compute the corrections, now applying them to all stars
  if ( 0 != correct_measured_positions( stars, number_of_stars_in_wcs_catalog, REFERENCE_LOCAL_SOLUTION_RADIUS_DEG, 0, &catalog_search_parameters ) ) {
   fprintf( stderr, "\nERROR running correct_measured_positions()\n\n" );
   free( stars );
   return 1;
  }

  // compute the number of matched stars
  stars_matched_at_previous_iteration= stars_matched_at_this_iteration;
  for ( stars_matched_at_this_iteration= 0, i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 )
    stars_matched_at_this_iteration++;
  }

  // Report the current status
  fprintf( stderr, "Excluding outliers - %d stars left (next iteration limit %d)\n", stars_matched_at_this_iteration, stars_matched_at_previous_iteration + (int)( 0.1 * stars_matched_at_previous_iteration ) );

  // check if there was a noticable improvement in the solution
  if ( stars_matched_at_this_iteration < stars_matched_at_previous_iteration + (int)( 0.1 * (double)stars_matched_at_previous_iteration + 0.5 ) || stars_matched_at_this_iteration == 0 ) {
   fprintf( stderr, "Stop iterations.\n" );
   if ( stars_matched_at_this_iteration < MIN_NUMBER_OF_STARS_FOR_UCAC5_MATCH ) {
    fprintf( stderr, "\n\n The number of stars matched with the catalog is suspiciously low!\n Something is not right here... :(\n\n" );
   } else {
    fprintf( stderr, "\n\n The field is successfully solved and matched with the astrometric catalog! :)\n\n" );
   }
   break;
  }

 } // for(solution_iteration=2;solution_iteration<=MAX_NUMBER_OF_ITERATIONS_FOR_UCAC5_MATCH;solution_iteration++){

 // Refit the TAN-SIP solution from the UCAC5 matches (see the block
 // comment at refit_sip_from_catalog_matches). Applied only when it
 // improves on the original solution. A header-only repair leaves the
 // catalog and its pairs alone. After a successful catalog refit all the
 // corrected-position chains are set to the refit model itself (done
 // inside the refit function): the plane-fit and magnitude-dependent
 // corrections are not re-fitted on top of the refit solution, as on
 // sub-arcsecond residuals they only add their own fit noise, and this
 // way the quality diagnostic below and all the output catalogs
 // consistently describe the header WCS.
 refit_applied= 0;
 refit_rms_after_arcsec= -1.0;
 rescue_attempted= 0;
 rescue_backup_stars= NULL;
 rescue_info.rescue_order= -1;
 refit_result= refit_sip_from_catalog_matches( fits_image_filename, stars, number_of_stars_in_wcs_catalog, 0, &refit_rms_after_arcsec, &rescue_info );
 if ( refit_result < 0 ) {
  free( stars );
  return 1;
 }
 if ( refit_result == 0 ) {
  refit_applied= 1;
 }

 // Rescue of a refused refit (see SIP_REFIT_RESCUE_MAX_RMS_PIX): apply the
 // candidate provisionally, so that the re-match block below runs on it,
 // and judge the outcome after that block. Everything the provisional pass
 // changes is backed up first - the star array as a whole (it holds no
 // pointers), the plate-solved image whose header the refit rewrites and the
 // .wcscat catalog it regenerates from that header - so a failed rescue can
 // put the original solution back exactly. A plate-solved image that is a
 // symbolic link is never rewritten (see header_write_blocked_symlink in the
 // refit), so such an image is not rescued either.
 if ( refit_result == 2 && rescue_info.rescue_order >= 2 ) {
  guess_wcs_catalog_filename( rescue_wcs_catalog_filename, fits_image_filename );
  strncpy( rescue_solved_image_filename, rescue_wcs_catalog_filename, sizeof( rescue_solved_image_filename ) - 1 );
  rescue_solved_image_filename[sizeof( rescue_solved_image_filename ) - 1]= '\0';
  rescue_solved_image_filename[strlen( rescue_solved_image_filename ) - strlen( ".wcscat" )]= '\0';
  sprintf( rescue_backup_image_filename, "%s.sip_refit_rescue_backup", rescue_solved_image_filename );
  sprintf( rescue_backup_catalog_filename, "%s.sip_refit_rescue_backup", rescue_wcs_catalog_filename );
  if ( 0 != lstat( rescue_solved_image_filename, &rescue_stat_of_solved_image ) || !S_ISREG( rescue_stat_of_solved_image.st_mode ) ) {
   fprintf( stderr, "SIP_REFIT: %s is not a regular file - not attempting the rescue\n", rescue_solved_image_filename );
   print_sip_refit_rejected_line( fits_image_filename, rescue_info.worstq_baseline_arcsec, rescue_info.rms_baseline_arcsec, rescue_info.nmatched );
  } else {
   rescue_backup_stars= (struct detected_star *)malloc( (size_t)number_of_stars_in_wcs_catalog * sizeof( struct detected_star ) );
   if ( rescue_backup_stars == NULL ) {
    fprintf( stderr, "SIP_REFIT: cannot allocate memory for the rescue backup - not attempting the rescue\n" );
    print_sip_refit_rejected_line( fits_image_filename, rescue_info.worstq_baseline_arcsec, rescue_info.rms_baseline_arcsec, rescue_info.nmatched );
   } else if ( 0 != copy_file_bytes( rescue_solved_image_filename, rescue_backup_image_filename ) || 0 != copy_file_bytes( rescue_wcs_catalog_filename, rescue_backup_catalog_filename ) ) {
    fprintf( stderr, "SIP_REFIT: cannot back up %s and its catalog - not attempting the rescue\n", rescue_solved_image_filename );
    unlink( rescue_backup_image_filename );
    unlink( rescue_backup_catalog_filename );
    free( rescue_backup_stars );
    rescue_backup_stars= NULL;
    print_sip_refit_rejected_line( fits_image_filename, rescue_info.worstq_baseline_arcsec, rescue_info.rms_baseline_arcsec, rescue_info.nmatched );
   } else {
    memcpy( rescue_backup_stars, stars, (size_t)number_of_stars_in_wcs_catalog * sizeof( struct detected_star ) );
    // per-quadrant pair counts of the initial matching, for the coverage
    // test of the rescue outcome (SIP_REFIT_RESCUE_MIN_QUADRANT_RETENTION)
    for ( rescue_quadrant_index= 0; rescue_quadrant_index < 4; rescue_quadrant_index++ ) {
     rescue_initial_quadrant_count[rescue_quadrant_index]= 0;
    }
    for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
     if ( stars[i].matched_with_astrometric_catalog != 1 ) {
      continue;
     }
     rescue_initial_quadrant_count[quadrant_index_of_pixel_position( stars[i].x_pix, stars[i].y_pix, rescue_info.img_center_x, rescue_info.img_center_y )]++;
    }
    refit_result= refit_sip_from_catalog_matches( fits_image_filename, stars, number_of_stars_in_wcs_catalog, 2, &refit_rms_after_arcsec, &rescue_info );
    if ( refit_result < 0 ) {
     // Keep the rescue backups for recovery after an I/O failure.
     free( rescue_backup_stars );
     free( stars );
     return 1;
    }
    if ( refit_result == 0 ) {
     refit_applied= 1;
     rescue_attempted= 1;
    } else {
     fprintf( stderr, "SIP_REFIT: the provisional refit could not be applied - keeping the original solution\n" );
     unlink( rescue_backup_image_filename );
     unlink( rescue_backup_catalog_filename );
     free( rescue_backup_stars );
     rescue_backup_stars= NULL;
     print_sip_refit_rejected_line( fits_image_filename, rescue_info.worstq_baseline_arcsec, rescue_info.rms_baseline_arcsec, rescue_info.nmatched );
    }
   }
  }
 }

 // Post-refit catalog re-match. The pairs the refit was fitted to were
 // assigned with the pre-refit solution and the wide first-pass search
 // radius: where that solution was badly off, stars were paired with a
 // wrong catalog neighbour or not at all, the refit rejected them as
 // outliers and its polynomial is a mere extrapolation there (and the
 // wrong pairs still show up in the residual diagnostics). Re-matching
 // with the refit positions and a radius of a few arcsec assigns the
 // correct counterparts, so the extrapolated regions become measured ones;
 // a second refit on the corrected pairs may then improve the solution
 // (accepted only if it is not worse than the first refit), and the local
 // position corrections are recomputed on the final solution. A failed
 // re-match (remote catalog server down, or a collapsed pair count) keeps
 // the pairs of the previous matching. The cycle is repeated until a refit
 // leaves the solution where it was (see the comment at
 // SIP_REFIT_MAX_REMATCH_CYCLES): the pairs behind the quality diagnostic
 // and the output catalog must describe the header that is finally kept,
 // so the loop ends either on a refit that moved (almost) no star by more
 // than a fraction of the re-match radius, on a refused refit (header
 // unchanged since the re-match) or, at the cycle limit, on a re-match
 // without a refit. Disable with VAST_SIP_REFIT_NO_REMATCH.
 rematch_cycle= 0;
 settle_previous_ra_deg= NULL;
 settle_previous_dec_deg= NULL;
 if ( refit_applied == 1 && NULL == getenv( "VAST_SIP_REFIT_NO_REMATCH" ) ) {
  // NULL here (no memory) only means the settle test cannot be made: the
  // loop then treats every applied refit as having moved the solution
  settle_previous_ra_deg= (double *)malloc( (size_t)number_of_stars_in_wcs_catalog * sizeof( double ) );
  settle_previous_dec_deg= (double *)malloc( (size_t)number_of_stars_in_wcs_catalog * sizeof( double ) );
 }
 while ( refit_applied == 1 && NULL == getenv( "VAST_SIP_REFIT_NO_REMATCH" ) ) {
  rematch_cycle++;
  rematch_radius_deg= 5.0 * refit_rms_after_arcsec / 3600.0;
  if ( rematch_radius_deg < 3.0 / 3600.0 ) {
   rematch_radius_deg= 3.0 / 3600.0;
  }
  if ( rematch_radius_deg > catalog_search_parameters.search_radius_second_step_deg ) {
   rematch_radius_deg= catalog_search_parameters.search_radius_second_step_deg;
  }
  for ( stars_matched_before_rematch= 0, i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    stars_matched_before_rematch++;
   }
  }
  match_backup= (struct detected_star_match_backup *)malloc( number_of_stars_in_wcs_catalog * sizeof( struct detected_star_match_backup ) );
  if ( match_backup == NULL ) {
   fprintf( stderr, "SIP_REFIT: cannot allocate memory for the re-match backup - keeping the pairs from the previous matching\n" );
   break;
  }
  save_catalog_match_state( stars, number_of_stars_in_wcs_catalog, match_backup );
  fprintf( stderr, "SIP_REFIT: re-matching the catalog with the refit solution (cycle %d, search radius %.1lf arcsec, %d pairs from the previous matching)\n", rematch_cycle, rematch_radius_deg * 3600.0, stars_matched_before_rematch );
  for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   stars[i].matched_with_astrometric_catalog= 0;
   stars[i].matched_with_photometric_catalog= 0;
  }
  saved_search_radius_deg= catalog_search_parameters.search_radius_deg;
  catalog_search_parameters.search_radius_deg= rematch_radius_deg;
  rematch_ok= 0;
  if ( 0 == search_UCAC5_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters ) ) {
   rematch_ok= 1;
  }
  catalog_search_parameters.search_radius_deg= saved_search_radius_deg;
  stars_matched_after_rematch= 0;
  if ( rematch_ok == 1 ) {
   for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
    if ( stars[i].matched_with_astrometric_catalog == 1 ) {
     stars_matched_after_rematch++;
    }
   }
   if ( stars_matched_after_rematch < SIP_REFIT_MIN_MATCHED_STARS || 2 * stars_matched_after_rematch < stars_matched_before_rematch ) {
    fprintf( stderr, "SIP_REFIT: the re-match found only %d pairs (%d from the previous matching) - keeping the pairs from the previous matching\n", stars_matched_after_rematch, stars_matched_before_rematch );
    rematch_ok= 0;
   }
  } else {
   fprintf( stderr, "SIP_REFIT: the catalog re-match failed - keeping the pairs from the previous matching\n" );
  }
  if ( rematch_ok == 0 ) {
   restore_catalog_match_state( stars, number_of_stars_in_wcs_catalog, match_backup );
   free( match_backup );
   break;
  }
  free( match_backup );
  fprintf( stderr, "SIP_REFIT: re-match found %d pairs (%d from the previous matching)\n", stars_matched_after_rematch, stars_matched_before_rematch );
  if ( rematch_cycle >= SIP_REFIT_MAX_REMATCH_CYCLES ) {
   // End on this re-match, without another refit, so that the pairs
   // describe the solution that is kept.
   fprintf( stderr, "SIP_REFIT: re-match cycle limit (%d) reached - keeping the current solution with the pairs just matched through it\n", SIP_REFIT_MAX_REMATCH_CYCLES );
   recompute_local_corrections_after_rematch( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters );
   break;
  }
  // The re-match radius never exceeds the second-step radius, so the
  // outlier removal of the iteration loop above is not needed before
  // the refit. That refit is accepted only if it is not worse than the
  // solution the stars carry now. The positions it starts from are kept
  // for the settle test below.
  if ( settle_previous_ra_deg != NULL && settle_previous_dec_deg != NULL ) {
   for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
    settle_previous_ra_deg[i]= stars[i].ra_deg_measured;
    settle_previous_dec_deg[i]= stars[i].dec_deg_measured;
   }
  }
  second_refit_rms_after_arcsec= -1.0;
  refit_result= refit_sip_from_catalog_matches( fits_image_filename, stars, number_of_stars_in_wcs_catalog, 1, &second_refit_rms_after_arcsec, NULL );
  if ( refit_result < 0 ) {
   free( settle_previous_ra_deg );
   free( settle_previous_dec_deg );
   free( rescue_backup_stars );
   free( stars );
   return 1;
  }
  if ( refit_result != 0 ) {
   // header unchanged since the re-match: the pairs just matched describe it
   fprintf( stderr, "SIP_REFIT: the refit on the re-matched pairs was not applied - keeping the current solution\n" );
   recompute_local_corrections_after_rematch( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters );
   break;
  }
  // the settle limit refers to the radius the current pairs were matched with
  settle_limit_arcsec= SIP_REFIT_SETTLE_RADIUS_FRACTION * rematch_radius_deg * 3600.0;
  // the re-match radius of the next cycle follows the solution it will use
  if ( second_refit_rms_after_arcsec > 0.0 ) {
   refit_rms_after_arcsec= second_refit_rms_after_arcsec;
  }
  // Recompute the local position corrections on the current solution.
  recompute_local_corrections_after_rematch( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters );
  // Settle test: did the refit move the solution enough for a re-match
  // through it to find different pairs? A refit that keeps every star within
  // a fraction of the re-match radius of where the re-match saw it leaves the
  // pairs valid for the new solution; anything more and the pairs must be
  // matched again (see the comment at SIP_REFIT_MAX_REMATCH_CYCLES).
  if ( settle_previous_ra_deg != NULL && settle_previous_dec_deg != NULL ) {
   settle_n_moved= count_stars_moved_by_refit( stars, number_of_stars_in_wcs_catalog, settle_previous_ra_deg, settle_previous_dec_deg, settle_limit_arcsec, &settle_max_shift_arcsec );
   if ( (double)settle_n_moved <= SIP_REFIT_SETTLE_MAX_MOVED_PER_PAIR * (double)stars_matched_after_rematch ) {
    if ( rematch_cycle > 1 ) {
     fprintf( stderr, "SIP_REFIT: the solution settled after %d re-match cycles (the last refit moved %d of %d stars by more than %.2lf arcsec, at most %.2lf arcsec) - keeping it with the current pairs\n", rematch_cycle, settle_n_moved, number_of_stars_in_wcs_catalog, settle_limit_arcsec, settle_max_shift_arcsec );
    }
    break;
   }
   fprintf( stderr, "SIP_REFIT: the refit moved %d of %d stars by more than %.2lf arcsec (at most %.2lf arcsec) - the pairs no longer describe the solution, matching the catalog again\n", settle_n_moved, number_of_stars_in_wcs_catalog, settle_limit_arcsec, settle_max_shift_arcsec );
  } else {
   fprintf( stderr, "SIP_REFIT: cannot tell how far the refit moved the solution (no memory for the settle test) - matching the catalog again\n" );
  }
 }
 if ( settle_previous_ra_deg != NULL ) {
  free( settle_previous_ra_deg );
  settle_previous_ra_deg= NULL;
 }
 if ( settle_previous_dec_deg != NULL ) {
  free( settle_previous_dec_deg );
  settle_previous_dec_deg= NULL;
 }

 // Outcome of the rescue (see SIP_REFIT_RESCUE_MAX_RMS_PIX): the solution
 // the stars carry now - the provisional refit, re-matched and refit again
 // above when the re-match succeeded - has to beat the solution it replaced
 // on the same worst-region gate as any refit; otherwise everything is put
 // back as it was and the refusal is reported as usual.
 if ( rescue_attempted == 1 ) {
  rescue_final_worstq_arcsec= worst_region_rms_of_current_pairs( stars, number_of_stars_in_wcs_catalog, rescue_info.img_center_x, rescue_info.img_center_y );
  for ( rescue_quadrant_index= 0; rescue_quadrant_index < 4; rescue_quadrant_index++ ) {
   rescue_final_quadrant_count[rescue_quadrant_index]= 0;
  }
  for ( rescue_nmatched_final= 0, i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
   if ( stars[i].matched_with_astrometric_catalog == 1 ) {
    rescue_nmatched_final++;
    rescue_final_quadrant_count[quadrant_index_of_pixel_position( stars[i].x_pix, stars[i].y_pix, rescue_info.img_center_x, rescue_info.img_center_y )]++;
   }
  }
  // coverage: no quadrant may have lost most of its pairs, see
  // SIP_REFIT_RESCUE_MIN_QUADRANT_RETENTION
  fprintf( stderr, "SIP_REFIT: rescue pairs per quadrant (q1/q2/q3/q4): initial matching %d/%d/%d/%d, final %d/%d/%d/%d\n", rescue_initial_quadrant_count[0], rescue_initial_quadrant_count[1], rescue_initial_quadrant_count[2], rescue_initial_quadrant_count[3], rescue_final_quadrant_count[0], rescue_final_quadrant_count[1], rescue_final_quadrant_count[2], rescue_final_quadrant_count[3] );
  rescue_coverage_ok= 1;
  for ( rescue_quadrant_index= 0; rescue_quadrant_index < 4; rescue_quadrant_index++ ) {
   if ( (double)rescue_final_quadrant_count[rescue_quadrant_index] < SIP_REFIT_RESCUE_MIN_QUADRANT_RETENTION * (double)rescue_initial_quadrant_count[rescue_quadrant_index] ) {
    rescue_coverage_ok= 0;
   }
  }
  if ( rescue_coverage_ok == 0 ) {
   fprintf( stderr, "SIP_REFIT: the rescued solution is not measured over the whole frame (pairs per quadrant %d/%d/%d/%d, the initial matching had %d/%d/%d/%d; a quadrant with less than %.0lf%% of its pairs left is unmeasured) - treating the rescue as failed\n", rescue_final_quadrant_count[0], rescue_final_quadrant_count[1], rescue_final_quadrant_count[2], rescue_final_quadrant_count[3], rescue_initial_quadrant_count[0], rescue_initial_quadrant_count[1], rescue_initial_quadrant_count[2], rescue_initial_quadrant_count[3], 100.0 * SIP_REFIT_RESCUE_MIN_QUADRANT_RETENTION );
  }
  if ( rescue_coverage_ok == 1 && rescue_final_worstq_arcsec > 0.0 && rescue_final_worstq_arcsec < SIP_REFIT_MIN_IMPROVEMENT_FACTOR * rescue_info.worstq_baseline_arcsec ) {
   // Machine-readable companion of SIP_REFIT_REJECTED: the frame was
   // recovered from a bad solution without a new plate solve. basename()
   // gets a private copy as it may modify its argument.
   strncpy( rescue_image_basename_for_log, fits_image_filename, sizeof( rescue_image_basename_for_log ) - 1 );
   rescue_image_basename_for_log[sizeof( rescue_image_basename_for_log ) - 1]= '\0';
   fprintf( stderr, "SIP_REFIT_RESCUED: file=%s worst_region_rms_before=%.3lf arcsec worst_region_rms_after=%.3lf arcsec matched_before=%d matched_after=%d\n", basename( rescue_image_basename_for_log ), rescue_info.worstq_baseline_arcsec, rescue_final_worstq_arcsec, rescue_info.nmatched, rescue_nmatched_final );
   unlink( rescue_backup_image_filename );
   unlink( rescue_backup_catalog_filename );
  } else {
   fprintf( stderr, "SIP_REFIT: the rescue did not beat the solution it replaced (worst region %.3lf vs %.3lf arcsec) - restoring the original solution and catalog pairs\n", rescue_final_worstq_arcsec, rescue_info.worstq_baseline_arcsec );
   memcpy( stars, rescue_backup_stars, (size_t)number_of_stars_in_wcs_catalog * sizeof( struct detected_star ) );
   if ( 0 != rename( rescue_backup_image_filename, rescue_solved_image_filename ) ) {
    fprintf( stderr, "SIP_REFIT: ERROR restoring %s from %s\n", rescue_solved_image_filename, rescue_backup_image_filename );
    free( rescue_backup_stars );
    free( stars );
    return 1;
   }
   if ( 0 != rename( rescue_backup_catalog_filename, rescue_wcs_catalog_filename ) ) {
    fprintf( stderr, "SIP_REFIT: ERROR restoring %s from %s\n", rescue_wcs_catalog_filename, rescue_backup_catalog_filename );
    free( rescue_backup_stars );
    free( stars );
    return 1;
   }
   refit_applied= 0;
   print_sip_refit_rejected_line( fits_image_filename, rescue_info.worstq_baseline_arcsec, rescue_info.rms_baseline_arcsec, rescue_info.nmatched );
  }
  free( rescue_backup_stars );
  rescue_backup_stars= NULL;
 }

 // Pre-local-correction astrometric residual diagnostic. Emits a single
 // "WCS_QUALITY_DIAG: ..." stderr line so downstream pipeline scripts can
 // grep this image's residual statistics and compare against other images
 // (e.g. reference vs new in transient_factory_test31.sh).
 print_wcs_quality_diagnostic( fits_image_filename, stars, number_of_stars_in_wcs_catalog );
 print_saved_header_diagnostic( fits_image_filename, stars, number_of_stars_in_wcs_catalog );

#ifdef DEBUGFILES
 // Inspect the output
 // Note that the content of solve_plate_debug.txt corresponds to the LAST iteration
 solve_plate_debug= fopen( "solve_plate_debug.txt", "w" );
 for ( i= 0; i < number_of_stars_in_wcs_catalog; i++ ) {
  if ( stars[i].matched_with_astrometric_catalog == 1 )
   fprintf( solve_plate_debug, "%10lf %10lf  %+10lf %+10lf  %+10lf %+10lf  %+10lf %+10lf %+10lf %+10lf  %+10lf %+10lf   %+10lf %+10lf %+10lf %+10lf  %+10lf  %+10lf %+10lf\n", // 1 2
            stars[i].x_pix, stars[i].y_pix,                                                                                                                                    // 3 4
            stars[i].d_ra * 3600, stars[i].d_dec * 3600,                                                                                                                       // 5 6
            stars[i].local_correction_ra * 3600, stars[i].local_correction_dec * 3600,                                                                                         // 7 8
            ra_diff_normalized_for_wraparound( stars[i].catalog_ra, stars[i].corrected_ra_local ) * 3600, ( stars[i].catalog_dec - stars[i].corrected_dec_local ) * 3600,                      // 9 10
            ra_diff_normalized_for_wraparound( stars[i].catalog_ra, stars[i].ra_deg_measured_orig ) * 3600, ( stars[i].catalog_dec - stars[i].dec_deg_measured_orig ) * 3600,                  // 11 12
            ra_diff_normalized_for_wraparound( stars[i].catalog_ra, stars[i].corrected_ra_planefit ) * 3600, ( stars[i].catalog_dec - stars[i].corrected_dec_planefit ) * 3600,                // 13 14
            stars[i].catalog_ra, stars[i].catalog_dec,                                                                                                                         // 15 16
            stars[i].computed_d_ra * 3600, stars[i].computed_d_dec * 3600,                                                                                                     // 17
            stars[i].mag,
            ra_diff_normalized_for_wraparound( stars[i].catalog_ra, stars[i].corrected_mag_ra ) * 3600, ( stars[i].catalog_dec - stars[i].corrected_mag_dec ) * 3600 );
 }
 fclose( solve_plate_debug );
#endif

 if ( use_photometric_catalog == 1 ) {
  // Photometric calibration
  photometric_lookup_result= 1;
  if ( 1 == gaia_synthetic_photometry_requested() ) {
   fprintf( stderr, "VAST_PHOTOMETRIC_CATALOG=gaia - trying Gaia DR3 synthetic photometry before APASS\n" );
   photometric_lookup_result= search_photometric_field_catalog( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters, PHOTOMETRIC_FIELD_CATALOG_GAIA );
   if ( 0 != photometric_lookup_result ) {
    fprintf( stderr, "WARNING: no usable Gaia DR3 synthetic photometry for this field - trying APASS\n" );
    reset_photometric_catalog_matches( stars, number_of_stars_in_wcs_catalog );
   }
  }
  if ( 0 != photometric_lookup_result && 0 != search_APASS( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters ) ) {
   fprintf( stderr, "ERROR running search_APASS()\n" );
   fprintf( stderr, "Maybe this sky area is not covered by APASS yet?\nMaybe the image is too deep and narrow-field that there are not unaturated APASS stars in it?\n\nTrying the Pan-STARRS1 catalog as the fallback option...\n\nWARNING: using Pan-STARRS1 instead of APASS for magnitude calibration!!!!\n\n" );
   // Forget whatever the APASS search left (matches and photometry) before the next search
   reset_photometric_catalog_matches( stars, number_of_stars_in_wcs_catalog );
   if ( 0 != search_PANSTARRS1_with_vizquery( stars, number_of_stars_in_wcs_catalog, &catalog_search_parameters ) ) {
    fprintf( stderr, "ERROR running search_PANSTARRS1_with_vizquery()\n" );
    reset_photometric_catalog_matches( stars, number_of_stars_in_wcs_catalog );
    // Fail if no photometric catalogs could be reached
    // free( stars );
    // return 1;
    // Real use case: VizieR down so photoemtric catalogs cannot be reached.
    // That's bad but what's even worse is that we also can't determine coordinates.
    // Let's print a big error and continue.
    fprintf( stderr, "\n\n !!!! Photometric calibration ERROR !!!!\nCannot reach photometric catalogs! Only astrometry will be calibrated.\nYou may measure coordinates of stars, but automated magnitude scale calibration will not work!\n\n" );
   }
  }
 } // if ( use_photometric_catalog == 1 ) {

 // Write output
 if ( 0 != write_wcs_catalog( fits_image_filename, stars, number_of_stars_in_wcs_catalog, output_catalog ) ) {
  free( stars );
  return 1;
 }
 write_matched_stars_to_ds9_region( fits_image_filename, stars, number_of_stars_in_wcs_catalog );
 write_astrometric_residuals_vector_field( fits_image_filename, stars, number_of_stars_in_wcs_catalog );

 free( stars );
 return 0;
}
