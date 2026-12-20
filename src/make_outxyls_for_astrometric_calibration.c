/*

  This program reads an ASCII SExtractor catalog created by VaST and converts it
  to a binary table readable for Astrometry.net software after doing some basic filtering.

 */

#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h> // for unlink()
#include <errno.h>
#include <math.h>

#include "fitsio.h"

#include "vast_limits.h"

#include "parse_sextractor_catalog.h"

#include "is_point_close_or_off_the_frame_edge.h" // for is_point_close_or_off_the_frame_edge()

// The optional extra outputs serve the unsaturated-star re-tweak of a wide-field plate
// solution in util/identify.sh (see unsaturated_star_retweak() there): a star list
// without the saturated stars, whose centroids are biased, and a plain-text list of
// well-measured stars on which that re-tweak is checked against a star catalog.
// Both take only stars with at least this signal-to-noise ratio: the stars of the
// plate-solve SExtractor pass, on which the re-tweak was validated, all have it.
#define MIN_SNR_UNSATURATED_STAR_LISTS 20.0
#define MAX_STARS_IN_UNSATURATED_LIST 10000
// a sanity limit on the number of catalog lines read for these lists
#define MAX_CATALOG_STARS_FOR_UNSATURATED_LISTS 10000000

struct star_for_list {
 float x;
 float y;
 float flux;
};

static int compare_stars_by_flux_descending( const void *a, const void *b ) {
 float fa, fb;
 fa= ( (const struct star_for_list *)a )->flux;
 fb= ( (const struct star_for_list *)b )->flux;
 if ( fa > fb )
  return -1;
 if ( fa < fb )
  return 1;
 return 0;
}

// Write the brightest unsaturated stars (SExtractor FLAGS without bit 4) as an xyls
// star list, and, if check_list_filename is not NULL, the unflagged (FLAGS == 0) stars
// as "x y" lines. The stars must pass the same cuts as those of the main star list.
// Returns 0 on success.
static int write_unsaturated_star_lists( const char *ascii_catalog_filename, const char *xyls_filename, const char *check_list_filename, float X_im_size, float Y_im_size ) {
 FILE *ascii_catalog;
 FILE *check_list;
 fitsfile *fptr;
 struct star_for_list *stars;
 struct star_for_list *tmp;
 float *X;
 float *Y;
 float *FLUX;
 char ascii_catalog_string[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT];
 int star_number_in_sextractor_catalog, previous_star_number_in_sextractor_catalog, flags, external_flag;
 double flux, flux_err, mag, mag_err, x, y, a, a_err, b, b_err, psf_chi2;
 int n_stars, n_allocated, i, write_failed;
 int status= 0;
 char *ttype[3]= { "X_IMAGE", "Y_IMAGE", "FLUX_APER" };
 char *tform[3]= { "1E", "1E", "1E" };
 char *tunit[3]= { "pixel", "pixel", "count" };

 ascii_catalog= fopen( ascii_catalog_filename, "r" );
 if ( NULL == ascii_catalog )
  return 1;
 check_list= NULL;
 if ( NULL != check_list_filename ) {
  // a fresh file: never write through an existing file or link of that name
  if ( 0 != unlink( check_list_filename ) && ENOENT != errno ) {
   fclose( ascii_catalog );
   return 1;
  }
  check_list= fopen( check_list_filename, "w" );
  if ( NULL == check_list ) {
   fclose( ascii_catalog );
   return 1;
  }
 }
 n_stars= 0;
 n_allocated= 4096;
 stars= malloc( (size_t)n_allocated * sizeof( struct star_for_list ) );
 if ( NULL == stars ) {
  fclose( ascii_catalog );
  if ( NULL != check_list )
   fclose( check_list );
  return 1;
 }
 previous_star_number_in_sextractor_catalog= 0;
 write_failed= 0;
 while ( NULL != fgets( ascii_catalog_string, MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT, ascii_catalog ) ) {
  if ( 0 != parse_sextractor_catalog_string( ascii_catalog_string, &star_number_in_sextractor_catalog, &flux, &flux_err, &mag, &mag_err, &x, &y, &a, &a_err, &b, &b_err, &flags, &external_flag, &psf_chi2, NULL ) )
   continue;
  // only the first FITS image extension, as for the main star list
  if ( star_number_in_sextractor_catalog < previous_star_number_in_sextractor_catalog )
   break;
  previous_star_number_in_sextractor_catalog= star_number_in_sextractor_catalog;
  // finite, usable numbers only (written so that NaN fails)
  if ( !( flux > 0.0 && flux < 1.0e30 && flux_err > 0.0 && flux_err < 1.0e30 && x > -1.0e7 && x < 1.0e7 && y > -1.0e7 && y < 1.0e7 ) )
   continue;
  // the cuts of the main star list
  if ( flux == 0 || flux_err == 999999 || mag == 99.0000 || mag_err == 99.0000 )
   continue;
  if ( a + a_err < FWHM_MIN || b + b_err < FWHM_MIN )
   continue;
  if ( 1 == is_point_close_or_off_the_frame_edge( x, y, X_im_size, Y_im_size, FRAME_EDGE_INDENT_PIXELS ) )
   continue;
  if ( flux_err <= 0.0 || flux / flux_err < MIN_SNR_UNSATURATED_STAR_LISTS )
   continue;
  // SExtractor FLAGS bit 4: the object has saturated pixels
  if ( 0 != ( flags & 4 ) )
   continue;
  if ( NULL != check_list && 0 == flags ) {
   if ( fprintf( check_list, "%.3f %.3f\n", x, y ) < 0 )
    write_failed= 1;
  }
  if ( n_stars == n_allocated ) {
   if ( n_allocated >= MAX_CATALOG_STARS_FOR_UNSATURATED_LISTS ) {
    write_failed= 1;
    break;
   }
   n_allocated*= 2;
   tmp= realloc( stars, (size_t)n_allocated * sizeof( struct star_for_list ) );
   if ( NULL == tmp ) {
    free( stars );
    fclose( ascii_catalog );
    if ( NULL != check_list )
     fclose( check_list );
    return 1;
   }
   stars= tmp;
  }
  stars[n_stars].x= (float)x;
  stars[n_stars].y= (float)y;
  stars[n_stars].flux= (float)flux;
  n_stars++;
 }
 if ( 0 != ferror( ascii_catalog ) )
  write_failed= 1;
 fclose( ascii_catalog );
 if ( NULL != check_list ) {
  if ( 0 != ferror( check_list ) )
   write_failed= 1;
  if ( 0 != fclose( check_list ) )
   write_failed= 1;
 }
 if ( n_stars < 4 || 1 == write_failed ) {
  free( stars );
  return 1;
 }
 qsort( stars, (size_t)n_stars, sizeof( struct star_for_list ), compare_stars_by_flux_descending );
 if ( n_stars > MAX_STARS_IN_UNSATURATED_LIST )
  n_stars= MAX_STARS_IN_UNSATURATED_LIST;
 X= malloc( (size_t)n_stars * sizeof( float ) );
 Y= malloc( (size_t)n_stars * sizeof( float ) );
 FLUX= malloc( (size_t)n_stars * sizeof( float ) );
 if ( NULL == X || NULL == Y || NULL == FLUX ) {
  free( X );
  free( Y );
  free( FLUX );
  free( stars );
  return 1;
 }
 for ( i= 0; i < n_stars; i++ ) {
  X[i]= stars[i].x;
  Y[i]= stars[i].y;
  FLUX[i]= stars[i].flux;
 }
 free( stars );
 unlink( xyls_filename );
 fits_create_file( &fptr, xyls_filename, &status );
 fits_create_tbl( fptr, BINARY_TBL, (long)n_stars, 3, ttype, tform, tunit, "OBJECTS", &status );
 fits_write_col( fptr, TFLOAT, 1, 1, 1, (long)n_stars, X, &status );
 fits_write_col( fptr, TFLOAT, 2, 1, 1, (long)n_stars, Y, &status );
 fits_write_col( fptr, TFLOAT, 3, 1, 1, (long)n_stars, FLUX, &status );
 fits_close_file( fptr, &status );
 free( X );
 free( Y );
 free( FLUX );
 if ( 0 != status ) {
  fits_report_error( stderr, status );
  unlink( xyls_filename );
  return 1;
 }
 return 0;
}

int main( int argc, char **argv ) {

 int i, j, n, n_good, n_high_snr; // counters
 float *X;
 float *Y;
 float *FLUX;

 float Xtmp, Ytmp, FLUXtmp;

 int star_number_in_sextractor_catalog, flags;
 double flux, flux_err, mag, mag_err, x, y, a, a_err, b, b_err;

 int previous_star_number_in_sextractor_catalog; // !! to check that the star count in the output catalog is always increasing

 char ascii_catalog_string[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT];
 char ascii_catalog_filename[512];
 char fits_catalog_filename[512];
 // char tmpstring[ascii_catalog_string];

 // char external_flag_string[256];

 int external_flag;
 double psf_chi2;

 FILE *ascii_catalog;
 fitsfile *fptr;
 int status= 0;

 if ( argc < 5 ) {
  fprintf( stderr, "Usage: %s image00000.cat out12345.xyls X_image_size_pix Y_image_size_pix [out12345_unsaturated.xyls [out12345_check_stars.txt]]\n", argv[0] );
  return 1;
 }
 strcpy( ascii_catalog_filename, argv[1] );
 strcpy( fits_catalog_filename, argv[2] );
 float X_im_size= (float)atof( argv[3] );
 float Y_im_size= (float)atof( argv[4] );

 // Read ASCII catalog
 ascii_catalog= fopen( ascii_catalog_filename, "r" );
 if ( NULL == ascii_catalog ) {
  fprintf( stderr, "[%s] ERROR: cannot open %s\n", argv[0], ascii_catalog_filename );
  return 1;
 }
 // count the number of lines in the file
 for ( n= 0; NULL != fgets( ascii_catalog_string, MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT, ascii_catalog ); n++ )
  ;
 // allocate the appropriate ammount of memory
 X= malloc( n * sizeof( float ) );
 Y= malloc( n * sizeof( float ) );
 FLUX= malloc( n * sizeof( float ) );
 if ( NULL == X || NULL == Y || NULL == FLUX ) {
  fprintf( stderr, "[%s] ERROR allocating memory for X, Y or FLUX\n", argv[0] );
  fclose( ascii_catalog );
  return 1;
 }

 // go back to the beginning of the file
 fseek( ascii_catalog, 0, SEEK_SET );
 previous_star_number_in_sextractor_catalog= 0;
 for ( i= 0, n_good= 0, n_high_snr= 0; i < n; i++ ) {
  if ( NULL == fgets( ascii_catalog_string, MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT, ascii_catalog ) ) {
   break;
  }

  if ( 0 != parse_sextractor_catalog_string( ascii_catalog_string, &star_number_in_sextractor_catalog, &flux, &flux_err, &mag, &mag_err, &x, &y, &a, &a_err, &b, &b_err, &flags, &external_flag, &psf_chi2, NULL ) ) {
   fprintf( stderr, "WARNING: problem occurred while parsing SExtractor catalog %s\nThe offending line is:\n%s\n", ascii_catalog_filename, ascii_catalog_string );
   continue;
  }

  // Read only stars detected at the first FITS image extension.
  // The start of the second image extension will be signified by a jump in star numbering
  if ( star_number_in_sextractor_catalog < previous_star_number_in_sextractor_catalog ) {
   fprintf( stderr, "WARNING: it seems SExtractor catalog contains detection at multiple FITS extensions. Only the first extension detections are processed!\n" );
   break;
  } else {
   previous_star_number_in_sextractor_catalog= star_number_in_sextractor_catalog;
  }

  // legacy code
  if ( flux == 0 )
   continue;
  if ( flux_err == 999999 )
   continue;
  if ( mag == 99.0000 )
   continue;
  if ( mag_err == 99.0000 )
   continue;
  if ( a + a_err < FWHM_MIN )
   continue;
  if ( b + b_err < FWHM_MIN )
   continue;

  //
  if ( 1 == is_point_close_or_off_the_frame_edge( x, y, X_im_size, Y_im_size, FRAME_EDGE_INDENT_PIXELS ) ) {
   continue;
  }
  if ( flux / flux_err < MIN_SNR ) {
   continue;
  }
  // else this is a reasonably good star
  X[n_good]= x;
  Y[n_good]= y;
  FLUX[n_good]= flux;
  n_good++;
  if ( flux / flux_err > 50.0 ) {
   // if( flux / flux_err > 20.0 ){
   n_high_snr++;
  }
 }
 if ( n_high_snr < 100 ) {
  // if there are too few high-snr stars - lower the SNR limit
  fseek( ascii_catalog, 0, SEEK_SET ); // go back to the beginning of the file
  previous_star_number_in_sextractor_catalog= 0;
  for ( i= 0, n_good= 0, n_high_snr= 0; i < n; i++ ) {
   if ( NULL == fgets( ascii_catalog_string, MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT, ascii_catalog ) ) {
    break;
   }

   if ( 0 != parse_sextractor_catalog_string( ascii_catalog_string, &star_number_in_sextractor_catalog, &flux, &flux_err, &mag, &mag_err, &x, &y, &a, &a_err, &b, &b_err, &flags, &external_flag, &psf_chi2, NULL ) ) {
    fprintf( stderr, "WARNING: problem occurred while parsing SExtractor catalog %s\nThe offending line is:\n%s\n", ascii_catalog_filename, ascii_catalog_string );
    continue;
   }

   // Read only stars detected at the first FITS image extension.
   // The start of the second image extension will be signified by a jump in star numbering
   if ( star_number_in_sextractor_catalog < previous_star_number_in_sextractor_catalog ) {
    fprintf( stderr, "WARNING: it seems SExtractor catalog contains detection at multiple FITS extensions. Only the first extension detections are processed!\n" );
    break;
   } else {
    previous_star_number_in_sextractor_catalog= star_number_in_sextractor_catalog;
   }

   // legacy code
   if ( flux == 0 )
    continue;
   if ( flux_err == 999999 )
    continue;
   if ( mag == 99.0000 )
    continue;
   if ( mag_err == 99.0000 )
    continue;
   if ( a + a_err < FWHM_MIN )
    continue;
   if ( b + b_err < FWHM_MIN )
    continue;

   //
   if ( 1 == is_point_close_or_off_the_frame_edge( x, y, X_im_size, Y_im_size, FRAME_EDGE_INDENT_PIXELS ) ) {
    continue;
   }
   if ( flux / flux_err < MIN_SNR ) {
    continue;
   }
   // else this is a reasonably good star
   X[n_good]= x;
   Y[n_good]= y;
   FLUX[n_good]= flux;
   n_good++;
   if ( flux / flux_err > 20.0 ) {
    n_high_snr++;
   }
  }
 } // if too few high-SNR stars
 fclose( ascii_catalog );

 fprintf( stderr, "%s found %d high-SNR stars for plate solving\n", argv[0], n_high_snr );

 // Check if we have enough high-SNR stars to attempt plate solving
 // if ( n_high_snr < 10 ) {
 if ( n_high_snr < 4 ) {
  fprintf( stderr, "ERROR in %s : too few high-SNR stars detected on the image (%d<10).\nIs this a bad image?\n", argv[0], n_high_snr );
  free( X );
  free( Y );
  free( FLUX );
  return 1;
 }

 // Sort good stars in flux
 for ( i= 0; i < n_good - 1; i++ )
  for ( j= i + 1; j < n_good - 1; j++ ) {
   if ( FLUX[j] > FLUX[i] ) {
    Xtmp= X[i];
    Ytmp= Y[i];
    FLUXtmp= FLUX[i];

    X[i]= X[j];
    Y[i]= Y[j];
    FLUX[i]= FLUX[j];

    X[j]= Xtmp;
    Y[j]= Ytmp;
    FLUX[j]= FLUXtmp;
   }
  }

 // Use only N brightest stars!
 if ( n_good > 10000 )
  n_good= 10000;

 if ( n_good > n_high_snr )
  n_good= n_high_snr;

 // Create FITS table
 char *ttype[3]= { "X_IMAGE", "Y_IMAGE", "FLUX_APER" };
 char *tform[3]= { "1E", "1E", "1E" };
 char *tunit[3]= { "pixel", "pixel", "count" };
 unlink( fits_catalog_filename );                           // make sure there is no such file
 fits_create_file( &fptr, fits_catalog_filename, &status ); /* create new file */
 fits_create_tbl( fptr, BINARY_TBL, (long)n_good, 3, ttype, tform, tunit, "OBJECTS", &status );
 fits_write_col( fptr, TFLOAT, 1, 1, 1, (long)n_good, X, &status );
 fits_write_col( fptr, TFLOAT, 2, 1, 1, (long)n_good, Y, &status );
 fits_write_col( fptr, TFLOAT, 3, 1, 1, (long)n_good, FLUX, &status );
 fits_close_file( fptr, &status ); // close file
 fits_report_error( stderr, status );

 free( X );
 free( Y );
 free( FLUX );

 // The optional lists for the unsaturated-star re-tweak. A failure here is not an
 // error of this program: the main star list is written, and util/identify.sh skips
 // that re-tweak when its lists are missing.
 if ( argc > 5 ) {
  if ( 0 != write_unsaturated_star_lists( ascii_catalog_filename, argv[5], ( argc > 6 ) ? argv[6] : NULL, X_im_size, Y_im_size ) ) {
   fprintf( stderr, "WARNING: %s could not write the unsaturated star list %s\n", argv[0], argv[5] );
   unlink( argv[5] );
   if ( argc > 6 )
    unlink( argv[6] );
  }
 }

 return 0;
}
