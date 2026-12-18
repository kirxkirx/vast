#define _GNU_SOURCE // for memmem() defined in string.h
#include <string.h>
// these should go first, ohterwise GCC will complain about implicit declaration of memmem

#include <stdio.h>
#include <stdlib.h>
#include <ctype.h>     // for tolower()
#include <libgen.h>    // for basename()
#include <sys/stat.h>  // for stat(), also requires #include <sys/types.h> and #include <unistd.h>
#include <sys/types.h> // for stat()
#include <unistd.h>    // for stat()

#include <gsl/gsl_sort.h>
#include <gsl/gsl_statistics.h>

#include "fitsio.h"

#include "vast_limits.h"

#include "vast_utils.h"

#include "variability_indexes.h" // for esimate_sigma_from_MAD_of_sorted_data_float()

#include "fitsfile_read_check.h"

#define COUNT_N_PIXELS_AROUND_BAD_ONE 2

// SExtractor replaces the GAIN of its configuration file and command line
// with the value of the image header keyword named by GAIN_KEY (GAIN by
// default) whenever the header has that keyword (see field.c of both bundled
// SExtractor versions). So an image with "EGAIN = 0.38 / e-/ADU" and
// "GAIN = 30 / Sensor gain" was measured with gain 30, although guess_gain()
// chose 0.38, and the GAIN of a default.sex that guess_gain() reported as
// used was overridden the same way. Whenever guess_gain() decides on the
// gain, it therefore also points GAIN_KEY at a keyword that no header has:
// FITS keywords are upper case and SExtractor compares them case-sensitively.
// SExtractor keeps GAIN_KEY in a char[8], so the name must not be longer
// than 7 characters.
#define SEXTRACTOR_IGNORE_HEADER_GAIN "-GAIN_KEY nogain "

// defined in autodetect_aperture.c
// therefore any program that uses guess_saturation_limit() should be linked against autodetect_aperture.o
// int find_catalog_in_vast_images_catalogs_log( char *fitsfilename, char *catalogfilename );

// 1 - default gain value is found in default.sex
//     will alow the program to change it
// 0 - non-default gain value is found in default.sex
//     the program will use the value from default.sex
// 2 - GAIN_KEY is present in default.sex - do nothing
int check_gain_in_default_sex( double *out_gain_from_default_sex ) {
 double gain_in_default_sex;
 int i, j;
 char str1[256];
 FILE *f;
 f= fopen( "default.sex", "r" );
 if ( NULL == f ) {
  fprintf( stderr, "ERROR: Can't open default.sex\n" );
  return 1;
 };
 // first check if GAIN_KEY is present
 while ( NULL != fgets( str1, 256, f ) ) {
  str1[255]= '\0'; // just in case
  if ( str1[0] == '#' )
   continue;
  if ( strlen( str1 ) < 9 )
   continue;
  for ( i= 0; i < (int)strlen( str1 ) - 9; i++ ) {
   if ( str1[i] == '#' )
    break; // go to next line
   if ( str1[i] == 'G' && str1[i + 1] == 'A' && str1[i + 2] == 'I' && str1[i + 3] == 'N' && str1[i + 4] == '_' && str1[i + 5] == 'K' && str1[i + 6] == 'E' && str1[i + 7] == 'Y' ) {
    // GAIN_KEY is found
    fclose( f );
    return 2;
   }
  }
 }
 fseek( f, 0, SEEK_SET ); // go back to the beginning of the file
 // then try to read the GAIN value
 while ( NULL != fgets( str1, 256, f ) ) {
  str1[255]= '\0'; // just in case
  if ( str1[0] == '#' )
   continue;
  if ( strlen( str1 ) < 6 )
   continue;
  for ( i= 0; i < (int)strlen( str1 ) - 6; i++ ) {
   if ( str1[i] == '#' )
    break; // go to next line
   if ( str1[i] == 'G' && str1[i + 1] == 'A' && str1[i + 2] == 'I' && str1[i + 3] == 'N' && str1[i + 4] == ' ' ) {
    // this is our key
    // make sure there is no other stuff written after the gain value
    for ( j= i + 5; j < (int)strlen( str1 ) - 6; j++ ) {
     if ( str1[j] == '#' ) {
      str1[j]= '\0';
      break;
     }
     if ( str1[j] != '0' && str1[j] != '1' && str1[j] != '2' && str1[j] != '3' && str1[j] != '4' && str1[j] != '5' && str1[j] != '6' && str1[j] != '7' && str1[j] != '8' && str1[j] != '9' && str1[j] != '.' && str1[j] != ' ' && str1[j] != '\t' ) {
      str1[j]= '\0';
      break;
     }
    }
    // read the gain value
    sscanf( str1, "GAIN %lf", &gain_in_default_sex );
    ( *out_gain_from_default_sex )= gain_in_default_sex;
    fclose( f );
    if ( gain_in_default_sex == 5.0 || gain_in_default_sex == 0.0 ) {
     return 1;
    } else {
     return 0;
    }
   }
  }
 }
 fclose( f );
 return 1;
}

// Some cameras write the position of their gain switch (a setting, not
// e-/ADU) into the GAIN keyword, like "GAIN = 2 / Gain switch position".
// Such a value must not be used as the gain.
// The words are matched anywhere in the comment and in any letter case.
// (Until 2026-12 this test could never succeed: memmem() was given the size
// of the pointer as the length of the comment and the terminating '\0' as
// part of the words.)
// 0 - no
// 1 - yes
int check_if_gain_keyword_comment_looks_suspicious( char *gain_keyword_comment ) {
 char lowercase_comment[FLEN_COMMENT];
 int i;
 if ( NULL == gain_keyword_comment ) {
  return 0;
 }
 if ( strlen( gain_keyword_comment ) < 7 ) {
  return 0;
 }
 if ( strlen( gain_keyword_comment ) > FLEN_COMMENT ) {
  return 0;
 }
 for ( i= 0; i < FLEN_COMMENT - 1 && gain_keyword_comment[i] != '\0'; i++ ) {
  lowercase_comment[i]= (char)tolower( (unsigned char)gain_keyword_comment[i] );
 }
 lowercase_comment[i]= '\0';
 if ( NULL != strstr( lowercase_comment, "switch" ) ) {
  if ( NULL != strstr( lowercase_comment, "position" ) ) {
   return 1;
  }
 }
 return 0;
}

// 1 - a 2-D floating-point image with no pixel above 1.0 and at least one above 0.0:
//     processing software rescaled the data to [0,1] (PixInsight writes calibrated frames
//     like this), while the header may still carry the EGAIN/GAIN of the original integer
//     data, which does not describe these pixel values
// 0 - an integer image, a pixel above 1.0 found, or the pixels could not be read
// Reading stops at the first pixel above 1.0, so an image in ADU costs about one row.
static int is_floating_point_image_normalized_to_unity( fitsfile *fptr ) {
 int status= 0;
 int bitpix;
 int naxis;
 int anynul;
 long naxes[2];
 long fpixel[2];
 long i;
 double *row;
 int found_positive_pixel= 0;
 int result= 1;

 if ( 0 != fits_get_img_type( fptr, &bitpix, &status ) ) {
  return 0;
 }
 if ( bitpix != FLOAT_IMG && bitpix != DOUBLE_IMG ) {
  return 0;
 }
 if ( 0 != fits_get_img_dim( fptr, &naxis, &status ) || naxis != 2 ) {
  return 0;
 }
 if ( 0 != fits_get_img_size( fptr, 2, naxes, &status ) || naxes[0] < 1 || naxes[1] < 1 ) {
  return 0;
 }
 row= (double *)malloc( naxes[0] * sizeof( double ) );
 if ( row == NULL ) {
  return 0;
 }
 fpixel[0]= 1;
 for ( fpixel[1]= 1; fpixel[1] <= naxes[1]; fpixel[1]++ ) {
  if ( 0 != fits_read_pix( fptr, TDOUBLE, fpixel, naxes[0], NULL, row, &anynul, &status ) ) {
   result= 0;
   break;
  }
  for ( i= 0; i < naxes[0]; i++ ) {
   // a NaN pixel fails both comparisons and is skipped
   if ( row[i] > 1.0 ) {
    result= 0;
    break;
   }
   if ( row[i] > 0.0 ) {
    found_positive_pixel= 1;
   }
  }
  if ( result == 0 ) {
   break;
  }
 }
 free( row );
 if ( found_positive_pixel == 0 ) {
  result= 0;
 }
 return result;
}

// Try to set the correct CCD gain (in the units of e-/ADU) from FITS image header
// operation_mode=0 // do nothing
// operation_mode=1 // force the use of gain guessed from images
// operation_mode=2 // try to be clever
//
// if raise_unset_gain_warning=1 - warn the user that gain value should be set manually
// if raise_unset_gain_warning=0 - silently ignore the problem
int guess_gain( char *fitsfilename, char *resulting_sextractor_cl_parameter_string, int operation_mode, int raise_unset_gain_warning ) {

 char str[256]; // for TSTRING type keys from FITS header
 char comment_str[FLEN_COMMENT];

 fitsfile *fptr; // FITS file pointer
 int status= 0;  // CFITSIO status value MUST be initialized to zero!
 int hdutype;

 double guessed_gain, gain_from_fits_header, double_trash;

 double exposure= 0.0;

 int check_gain_in_default_sex_result;

 int bitpix;

 // Check the input
 if ( operation_mode < 0 || operation_mode > 2 ) {
  fprintf( stderr, "ERROR: unknown operation_mode=%d (should be 0, 1 or 2)\n", operation_mode );
  return 1;
 }

 // do nothing if we don't need to
 if ( operation_mode == 0 ) {
  resulting_sextractor_cl_parameter_string[0]= '\0';
  return 0;
 }

 // Try to play smart here: if a non-default gain value is specified in default.sex - use this one, don't try to guess
 if ( operation_mode == 2 ) {
  check_gain_in_default_sex_result= check_gain_in_default_sex( &guessed_gain );
  if ( 1 != check_gain_in_default_sex_result ) {
   resulting_sextractor_cl_parameter_string[0]= '\0';
   if ( 2 != check_gain_in_default_sex_result ) {
    // A GAIN_KEY set in default.sex (result 2) is the user's choice; otherwise
    // keep SExtractor from replacing the GAIN of default.sex with a header value
    strcpy( resulting_sextractor_cl_parameter_string, SEXTRACTOR_IGNORE_HEADER_GAIN );
    fprintf( stderr, "The gain value (GAIN=%.3lf) from default.sex will be used for image %s\nThe above guess is based on the non-default gain value specified in default.sex by user\n", guessed_gain, fitsfilename );
   }
   return 0;
  }
 }

 if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {
  if ( fits_get_hdu_type( fptr, &hdutype, &status ) || hdutype != IMAGE_HDU ) {
   fprintf( stderr, "ERROR: this program only works on images, not tables\n" );
   return 1;
  }
  // Special case for HST images
  fits_read_key( fptr, TSTRING, "BUNIT", str, NULL, &status );
  if ( status == 0 ) {
   gain_from_fits_header= -99.9;
   // if( 0 == strncmp(str, "count   ", 8) )
   if ( 0 == strncasecmp( str, "count   ", 8 ) )
    gain_from_fits_header= 1.0; // Swift/UVOT
   // if( 0 == strncmp(str, "ELECTRONS", 9) )
   if ( 0 == strncasecmp( str, "ELECTRONS", 9 ) )
    gain_from_fits_header= 1.0; // HST raw images
   // if( 0 == strncmp(str, "ELECTRONS/S", 11) ) { // HST level 1 (drizzled/resampled images)
   if ( 0 == strncasecmp( str, "ELECTRONS/S", 11 ) ) { // HST level 1 (drizzled/resampled images) and TESS FFI (lowercase)
    // This is how the exposure time is stored for HST
    fits_read_key( fptr, TDOUBLE, "EXPTIME", &exposure, NULL, &status );
    if ( status == 0 ) {
     gain_from_fits_header= exposure; // Gain is equal to exposure time if this is a count rate image!
    } else {
     status= 0;
     // exposure time in days (sic!) in TESS FFI
     fits_read_key( fptr, TDOUBLE, "EXPOSURE", &exposure, NULL, &status );
     if ( status == 0 ) {
      gain_from_fits_header= exposure * 86400; // Gain is equal to exposure time in seconds if this is a count rate image!
     }
    }
    status= 0;
   }
   // If we managed to recognize the BUNIT key...
   if ( gain_from_fits_header != -99.9 ) {
    fits_close_file( fptr, &status ); // close file
    guessed_gain= gain_from_fits_header;
    sprintf( resulting_sextractor_cl_parameter_string, " -GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
    fprintf( stderr, "The gain value (GAIN=%.3lf) is set based on the FITS header key BUNIT=%s of the image %s\n", guessed_gain, str, fitsfilename );
    return 0;
   }
  }
  status= 0; // reset status, it is OK not to find this keyword
  // Special case for TICA TESS images
  fits_read_key( fptr, TSTRING, "UNITS", str, NULL, &status );
  if ( status == 0 ) {
   if ( 0 == strncasecmp( str, "electrons", 9 ) ) {
    gain_from_fits_header= 1.0;       // TICA TESS FFI
    fits_close_file( fptr, &status ); // close file
    guessed_gain= gain_from_fits_header;
    sprintf( resulting_sextractor_cl_parameter_string, " -GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
    fprintf( stderr, "The gain value (GAIN=%.3lf) is set based on the FITS header key UNITS=%s of the image %s\n", guessed_gain, str, fitsfilename );
    return 0;
   }
  }
  status= 0; // reset status, it is OK not to find this keyword

  // Special case Siril image stacking code producess some really strange normalization when writing 32bit floating-point images.
  // As the result, the default non-zero gain value completely messes up error estimation for the detected sources.
  // If this is a DSLR image (as indicated by the presence of ISOSPEED key) and it is 32bit floatng point - set gain to 0.
  status= 0;
  fits_read_key( fptr, TDOUBLE, "ISOSPEED", &double_trash, NULL, &status );
  if ( status == 0 ) {
   fits_get_img_type( fptr, &bitpix, &status );
   if ( status != 0 ) {
    fprintf( stderr, "ERROR: cannot get FITS image type!\n" );
   } else {
    if ( bitpix == -32 ) {
     fits_close_file( fptr, &status ); // close file
     guessed_gain= 0.0;
     sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
     fprintf( stderr, "The gain value is set to 0 for a BITPIX = -32 DSLR image %s\n", fitsfilename );
     return 0;
    }
   }
  }

  // The same for any floating-point image rescaled to [0,1]: a PixInsight-calibrated frame
  // of a N.I.N.A. raw file keeps "EGAIN = 1.001 / [e-/ADU]" of the 16-bit data. With that
  // gain SExtractor counted a star of flux ~1 as ~1 electron, FLUXERR was all Poisson noise
  // and no star reached the SNR needed for plate solving (SN2023ixf N130 test). Gain 0 leaves
  // the Poisson term out. This goes before EGAIN/GAIN as neither describes these pixel values.
  status= 0;
  if ( 1 == is_floating_point_image_normalized_to_unity( fptr ) ) {
   fits_close_file( fptr, &status ); // close file
   guessed_gain= 0.0;
   sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
   fprintf( stderr, "The gain value is set to 0 for the floating-point image %s with pixel values normalized to [0,1] (a gain from the header would be in e-/ADU of the original data)\n", fitsfilename );
   return 0;
  }

  // N.I.N.A. (or is it PixInsight?) writes both EGAIN and GAIN keywords and the gain value is in EGAIN, so we try to find this keyword first
  // EGAIN keyword
  status= 0;
  fits_read_key( fptr, TDOUBLE, "EGAIN", &gain_from_fits_header, NULL, &status );
  if ( status == 0 ) {
   fits_close_file( fptr, &status ); // close file
   guessed_gain= gain_from_fits_header;
   sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
   fprintf( stderr, "The gain value (EGAIN=%.3lf) is obtained from the FITS header of the image %s\n", guessed_gain, fitsfilename );
   return 0;
  }

  // Normal GAIN keyword
  status= 0;
  fits_read_key( fptr, TDOUBLE, "GAIN", &gain_from_fits_header, comment_str, &status );
  if ( status == 0 ) {
   if ( 0 == check_if_gain_keyword_comment_looks_suspicious( comment_str ) ) {
    // check if the gain value looks reasonable
    if ( gain_from_fits_header >= 0.0 ) {
     // Close the file only here: a negative GAIN falls through to the
     // keyword reads below, which need the file open (they used to read
     // the freed fitsfile structure and crashed)
     fits_close_file( fptr, &status ); // close file
     guessed_gain= gain_from_fits_header;
     sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
     fprintf( stderr, "The gain value (GAIN=%.3lf) is obtained from the FITS header of the image %s\n", guessed_gain, fitsfilename );
     return 0;
    } // if( gain_from_fits_header >= 0.0 ) {
   } // if( 0 == check_if_gain_keyword_comment_looks_suspicious(comment_str) ) {
  } // if( status == 0 ) { // after fits_read_key()

  // CCDSENS keyword
  status= 0;
  fits_read_key( fptr, TDOUBLE, "CCDSENS", &gain_from_fits_header, NULL, &status );
  if ( status == 0 ) {
   fits_close_file( fptr, &status ); // close file
   guessed_gain= gain_from_fits_header;
   sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
   fprintf( stderr, "The gain value (CCDSENS=%.3lf) is obtained from the FITS header of the image %s\n", guessed_gain, fitsfilename );
   return 0;
  }
  // CCDGAIN keyword
  status= 0;
  fits_read_key( fptr, TDOUBLE, "CCDGAIN", &gain_from_fits_header, NULL, &status );
  if ( status == 0 ) {
   fits_close_file( fptr, &status ); // close file
   guessed_gain= gain_from_fits_header;
   sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
   fprintf( stderr, "The gain value (CCDGAIN=%.3lf) is obtained from the FITS header of the image %s\n", guessed_gain, fitsfilename );
   return 0;
  }
  // CVF keyword
  status= 0;
  fits_read_key( fptr, TDOUBLE, "CVF", &gain_from_fits_header, NULL, &status );
  if ( status == 0 ) {
   fits_close_file( fptr, &status ); // close file
   guessed_gain= gain_from_fits_header;
   sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
   fprintf( stderr, "The gain value (CVF=%.3lf) is obtained from the FITS header of the image %s\n", guessed_gain, fitsfilename );
   return 0;
  }
  // GAINCCD keyword
  status= 0;
  fits_read_key( fptr, TDOUBLE, "GAINCCD", &gain_from_fits_header, NULL, &status );
  if ( status == 0 ) {
   fits_close_file( fptr, &status ); // close file
   guessed_gain= gain_from_fits_header;
   sprintf( resulting_sextractor_cl_parameter_string, "-GAIN %.3lf " SEXTRACTOR_IGNORE_HEADER_GAIN, guessed_gain );
   fprintf( stderr, "The gain value (GAINCCD=%.3lf) is obtained from the FITS header of the image %s\n", guessed_gain, fitsfilename );
   return 0;
  } else {
   status= 0;                        // reset status, it's OK not to find the GAIN keyword in the header
   fits_close_file( fptr, &status ); // close file
   if ( raise_unset_gain_warning == 1 )
    fprintf( stderr, "WARNING: no gain value could be found for the image %s\nPlease specify it using GAIN keyword in default.sex or image FITS header,\notherwise aperture photometry error estimates will be unreliable and\nPSF-fitting photometry with PSFEx will not be possible at all.\n", fitsfilename );
   // A GAIN keyword rejected above (a gain switch position, a negative value)
   // must not reach SExtractor either: it should use the GAIN of default.sex
   strcpy( resulting_sextractor_cl_parameter_string, SEXTRACTOR_IGNORE_HEADER_GAIN );
   return 0;
  }
  //
  fits_close_file( fptr, &status ); // close file
 }

 if ( status != 0 ) {
  fits_report_error( stderr, status ); // print any error message
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  return 1;
 }

 resulting_sextractor_cl_parameter_string[0]= '\0';

 return 1; // we are not supposed to get here under the normal circumstances
}

int try_to_recognize_TESS_FFI_for_flag_image_creation( char *fitsfilename ) {
 char telescop[1024];
 char telescop_comment[1024];

 // fitsio
 long naxes[2];
 int hdutype;
 int status= 0;
 fitsfile *fptr; /* pointer to the FITS file; defined in fitsio.h */
 // Extract data from fits header
 fits_open_file( &fptr, fitsfilename, READONLY, &status );
 if ( 0 != status ) {
  fits_report_error( stderr, status ); // print out any error messages
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  return status;
 }

 fits_read_key( fptr, TSTRING, "TELESCOP", telescop, telescop_comment, &status );
 if ( 0 != status ) {
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }
 if ( 0 != strncasecmp( telescop, "TESS", 4 ) ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TSTRING, "INSTRUME", telescop, telescop_comment, &status );
 if ( 0 != status ) {
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }
 if ( 0 != strncasecmp( telescop, "TESS Photometer", 15 ) ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_movabs_hdu( fptr, 2, &hdutype, &status ); // move to the second HDU where the actual image is
 if ( 0 != status ) {
  // if we can't move to the second HDU - this is probably not a TESS FFI
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TLONG, "NAXIS1", &naxes[0], NULL, &status );
 if ( 0 != status ) {
  fits_report_error( stderr, status ); // print out any error messages
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  fits_close_file( fptr, &status );
  return status;
 }
 if ( naxes[0] != 2136 ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TLONG, "NAXIS2", &naxes[1], NULL, &status );
 if ( 0 != status ) {
  fits_report_error( stderr, status ); // print out any error messages
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  fits_close_file( fptr, &status );
  return status;
 }
 if ( naxes[1] != 2078 ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_close_file( fptr, &status );
 return 0; // if we are still here - this is TESS FFI
}

int try_to_recognize_TICA_TESS_FFI_for_flag_image_creation( char *fitsfilename ) {
 char telescop[1024];
 char telescop_comment[1024];

 double tjd_zero= 0.0; // for parsing TESS TICA FFIs
 double midtjd= 0.0;   // for parsing TESS TICA FFIs

 // fitsio
 long naxes[2];
 // int hdutype;
 int status= 0;
 fitsfile *fptr; /* pointer to the FITS file; defined in fitsio.h */
 // Extract data from fits header
 fits_open_file( &fptr, fitsfilename, READONLY, &status );
 if ( 0 != status ) {
  fits_report_error( stderr, status ); // print out any error messages
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  return status;
 }

 fits_read_key( fptr, TSTRING, "TELESCOP", telescop, telescop_comment, &status );
 if ( 0 != status ) {
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }
 if ( 0 != strncasecmp( telescop, "TESS", 4 ) ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TSTRING, "INSTRUME", telescop, telescop_comment, &status );
 if ( 0 != status ) {
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }
 if ( 0 != strncasecmp( telescop, "TESS Photometer", 15 ) ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TDOUBLE, "TJD_ZERO", &tjd_zero, NULL, &status );
 if ( 0 != status ) {
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }
 fits_read_key( fptr, TDOUBLE, "MIDTJD", &midtjd, NULL, &status );
 if ( 0 != status ) {
  status= 0;
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TLONG, "NAXIS1", &naxes[0], NULL, &status );
 if ( 0 != status ) {
  fits_report_error( stderr, status ); // print out any error messages
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  fits_close_file( fptr, &status );
  return status;
 }
 if ( naxes[0] != 2136 ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_read_key( fptr, TLONG, "NAXIS2", &naxes[1], NULL, &status );
 if ( 0 != status ) {
  fits_report_error( stderr, status ); // print out any error messages
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  fits_close_file( fptr, &status );
  return status;
 }
 if ( naxes[1] != 2078 ) {
  fits_close_file( fptr, &status );
  return 1;
 }

 fits_close_file( fptr, &status );
 return 0; // if we are still here - this is TICA TESS FFI
}

// This function will count the number of zeroes in an image and if there are many - will create a flag image
// for the SExtractor to flag-out stars near zero-leel pixels
//
// Note that is_flag_image_used HAS TO BE INITIALIZED to 2, 1 or 0
// 2 - guess by default, 1 - always use the flag image, 0 - never use the flag image
int check_if_we_need_flag_image( char *fitsfilename, char *resulting_sextractor_cl_parameter_string, int *is_flag_image_used, char *flag_image_filename, char *weight_image_filename ) {

 fitsfile *fptr; // FITS file pointer
 int status= 0;  // CFITSIO status value MUST be initialized to zero!
 int hdutype, naxis, ii;
 // long naxes[2], totpix, fpixel[2];
 long naxes[3], totpix, fpixel[3]; // we need naxes[3], fpixel[3] to handle 3D cube slice case with dimentions X*Y*1
 double *pix;
 long number_of_zeroes= 0;
 long number_of_negatives= 0;
 long number_of_subthreshold_pix= 0;
 int flag_subthreshould_pixels_but_not_zeroes= 0;
 char *flag;
 char *weight;
 fitsfile *outfptr_flag;   // FITS file pointer
 fitsfile *outfptr_weight; // FITS file pointer
 char outfilename_flag[FILENAME_LENGTH];
 char outfilename_weight[FILENAME_LENGTH];
 struct stat sb; // structure returned by stat() system call

 int anynul= 0;
 double nullval= 0.0;

 long X, Y, X0, Y0;

 long j, k, l;

 int *number_of_zero_neighbors; // this array will store how many zero-value neighbors each image pixel has
 int number_of_zeroes_tmp;
 int number_of_zeroes2; // yeah, silly

 int hdunum, hducounter;

 double median;
 double sigma_estimated_from_MAD;
 double pixel_value_threshold= MIN_PIX_VALUE; // set to the default value so the compiler is happy

 long naxes3;

 totpix= 0;   // reset
 median= 0.0; // reset

 // If user requests not to use the flag image by setting is_flag_image_used=0
 if ( ( *is_flag_image_used ) == 0 ) {
  // Nothing to do, we'll be fine even without a flag image
  ( *is_flag_image_used )= 0;
  resulting_sextractor_cl_parameter_string[0]= '\0';
  flag_image_filename[0]= '\0';
  return 0;
 }

 if ( 0 != fitsfile_read_check( fitsfilename ) ) {
  fprintf( stderr, "ERROR: the input file did not pass fitsfile_read_check()\n" );
  return 1;
 }

 // Calculate image median and sigma
 if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {

  // actually, this should be handled by fitsfile_read_check()
  fits_get_img_dim( fptr, &naxis, &status );
  if ( naxis > 3 ) {
   fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (1)\n", naxis );
   fits_close_file( fptr, &status );
   return 1;
  }
  // with the above check naxes should not overflow
  // maxdim = 2 also protects
  fits_get_img_size( fptr, 2, naxes, &status );

  if ( status || naxis != 2 ) {
   if ( naxis == 3 ) {
    fits_read_key( fptr, TLONG, "NAXIS3", &naxes3, NULL, &status );
    if ( naxes3 != 1 && naxes3 != 3 ) {
     fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (2)\n", naxis );
     ( *is_flag_image_used )= 0;                        // just in case
     resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
     flag_image_filename[0]= '\0';                      // just in case
     fits_close_file( fptr, &status );
     return 1;
    }
   } else {
    fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (3)\n", naxis );
    ( *is_flag_image_used )= 0;                        // just in case
    resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
    flag_image_filename[0]= '\0';                      // just in case
    fits_close_file( fptr, &status );
    return 1;
   }
  }
  if ( naxes[0] < 1 || naxes[1] < 1 ) {
   fprintf( stderr, "ERROR in check_if_we_need_flag_image() the image dimensions are clearly wrong!\n" );
   fits_close_file( fptr, &status );
   return 1;
  }
  totpix= naxes[0] * naxes[1];
  pix= (double *)malloc( totpix * sizeof( double ) ); // memory for the input image
  if ( pix == NULL ) {
   fprintf( stderr, "ERROR: Couldn't allocate memory for pix(guess_saturation_limit.c)\n" );
   ( *is_flag_image_used )= 0;                        // just in case
   resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
   flag_image_filename[0]= '\0';                      // just in case
   fits_close_file( fptr, &status );
   return 1;
  }
  fits_read_img( fptr, TDOUBLE, 1, totpix, &nullval, pix, &anynul, &status );
  if ( status != 0 ) {
   fprintf( stderr, "WARNING! Non-zero status after reading the image\n" );
   fits_report_error( stderr, status ); // print any error message
   fits_clear_errmsg();                 // clear the CFITSIO error message stack
   status= 0;
  }
  fits_close_file( fptr, &status );
  gsl_sort( pix, 1, totpix );
  median= gsl_stats_median_from_sorted_data( pix, 1, totpix );
  // sigma_estimated_from_MAD= esimate_sigma_from_MAD_of_sorted_data_and_ruin_input_array(pix, totpix);
  //  this should be faster than MAD as it avoids an additional sorting
  sigma_estimated_from_MAD= estimate_sigma_from_IQR_of_sorted_data( pix, totpix );
  free( pix ); // we'll mess-up the order of pix while calculating median
  pixel_value_threshold= median - 7.0 * sigma_estimated_from_MAD;
  //
  fprintf( stderr, "Image stats for %s  median=%lf sigma=%lf threshold=%lf\n", basename( fitsfilename ), median, sigma_estimated_from_MAD, pixel_value_threshold );
 } else {
  fprintf( stderr, "ERROR in check_if_we_need_flag_image(): cannot open image to get stats!\n" );
  status= 0; // just in case
  // Nothing to do, we'll be fine even without a flag image
  ( *is_flag_image_used )= 0;
  resulting_sextractor_cl_parameter_string[0]= '\0';
  flag_image_filename[0]= '\0';
  return 0;
 } // if( 0==fits_open_image(&fptr, fitsfilename, READONLY, &status) ){

 // Override what was done above if this is a known image type
 //
 // Check if we know the input image and therefore know if a flag image is needed for it
 if ( 0 == try_to_recognize_TESS_FFI_for_flag_image_creation( fitsfilename ) ) {
  ( *is_flag_image_used )= 1;
  pixel_value_threshold= 10.0;
  flag_subthreshould_pixels_but_not_zeroes= 1;
  median= sigma_estimated_from_MAD= 0.1; // fake placeholder value
 }
 if ( 0 == try_to_recognize_TICA_TESS_FFI_for_flag_image_creation( fitsfilename ) ) {
  ( *is_flag_image_used )= 1;
  pixel_value_threshold= 10.0;
  flag_subthreshould_pixels_but_not_zeroes= 1;
  median= sigma_estimated_from_MAD= 0.1; // fake placeholder value
 }

 // If user requests to use the flag image, we don't need to guess
 if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {
  // fits_open_image actually ensures that we'll open the first IMAGE_HDU
  if ( fits_get_hdu_type( fptr, &hdutype, &status ) || hdutype != IMAGE_HDU ) {
   fprintf( stderr, "ERROR: this program only works on images, not tables\n" );
   ( *is_flag_image_used )= 0;                        // just in case
   resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
   flag_image_filename[0]= '\0';                      // just in case
   return 1;
  }

  fits_get_img_dim( fptr, &naxis, &status );
  if ( naxis > 3 ) {
   fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (4)\n", naxis );
   fits_close_file( fptr, &status );
   return 1;
  }
  // with the above check naxes should not overflow
  // maxdim = 2 also protects
  fits_get_img_size( fptr, 2, naxes, &status );

  if ( status || naxis != 2 ) {
   if ( naxis == 3 ) {
    fits_read_key( fptr, TLONG, "NAXIS3", &naxes3, NULL, &status );
    if ( naxes3 != 1 && naxes3 != 3 ) {
     fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (5)\n", naxis );
     ( *is_flag_image_used )= 0;                        // just in case
     resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
     flag_image_filename[0]= '\0';                      // just in case
     fits_close_file( fptr, &status );
     return 1;
    }
   } else {
    fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (6)\n", naxis );
    ( *is_flag_image_used )= 0;                        // just in case
    resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
    flag_image_filename[0]= '\0';                      // just in case
    fits_close_file( fptr, &status );
    return 1;
   }
  }
  status= 0;                                            // if we are still here, one way or the other the status is OK
  pix= (double *)malloc( naxes[0] * sizeof( double ) ); /* memory for 1 row */

  if ( pix == NULL ) {
   fprintf( stderr, "ERROR2: Couldn't allocate memory for pix(guess_saturation_limit.c)\n" );
   ( *is_flag_image_used )= 0;                        // just in case
   resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
   flag_image_filename[0]= '\0';                      // just in case
   return 1;
  }

  totpix= naxes[0] * naxes[1];
  fpixel[0]= 1; // read starting with first pixel in each row

  fpixel[2]= 1; // this is needed to handle the X*Y*1 case

  // process image one row at a time; increment row # in each loop
  for ( fpixel[1]= 1; fpixel[1] <= naxes[1]; fpixel[1]++ ) {
   // this loop executes only once in the X*Y*1 case i.e. only the first row gets to be read
   // fprintf( stderr, "DEBUG: reading line fpixel[1]=%ld out of naxes[1]=%ld, meanwhile naxes[0]=%ld\n", fpixel[1], naxes[1], naxes[0]);
   // give starting pixel coordinate and number of pixels to read
   // int fits_read_pix(fitsfile *fptr, int  datatype, long *fpixel,
   //             long nelements, void *nulval, void *array,
   //             int *anynul, int *status)
   if ( fits_read_pix( fptr, TDOUBLE, fpixel, naxes[0], 0, pix, 0, &status ) ) {
    break; // jump out of loop on error
   }

   for ( ii= 0; ii < naxes[0]; ii++ ) {
    if ( pix[ii] == 0.0 ) {
     number_of_zeroes++;
     continue;
    }
    if ( pix[ii] < MIN_PIX_VALUE ) {
     number_of_zeroes++;
     continue;
    }
    if ( pix[ii] > MAX_PIX_VALUE ) {
     number_of_zeroes++;
     continue;
    }
    if ( pix[ii] < 0.0 ) {
     number_of_negatives++;
    }
    if ( pix[ii] < pixel_value_threshold ) {
     number_of_subthreshold_pix++;
    }
   }
  }

  free( pix );
  fits_close_file( fptr, &status );

 } // if ( !fits_open_image(&fptr, fitsfilename, READONLY, &status) ){

 if ( status != 0 ) {
  fits_report_error( stderr, status );               /* print any error message */
  fits_clear_errmsg();                               // clear the CFITSIO error message stack
  ( *is_flag_image_used )= 0;                        // just in case
  resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
  flag_image_filename[0]= '\0';                      // just in case
  return 1;
 }

 if ( 1 != ( *is_flag_image_used ) ) {

  // First check the sub-threshold pix count
  if ( (double)number_of_subthreshold_pix / (double)totpix < FRACTION_OF_ZERO_PIXEL_TO_USE_FLAG_IMG ) {

   // If the image has only a few zero-value pixels
   // or if the image has many negative pixels (meaning that a zero-value is not an extreme)
   // - we do not need to create a flag image.
   fprintf( stderr, "number_of_zeroes = %ld (%.4lf%%)  number_of_negatives = %ld (%.4lf%%)\n", number_of_zeroes, (double)number_of_zeroes / (double)totpix * 100, number_of_negatives, (double)number_of_negatives / (double)totpix * 100 );
   if ( (double)number_of_zeroes / (double)totpix < FRACTION_OF_ZERO_PIXEL_TO_USE_FLAG_IMG || number_of_negatives > number_of_zeroes ) {
    // Nothing to do, we'll be fine even without a flag image
    ( *is_flag_image_used )= 0;
    resulting_sextractor_cl_parameter_string[0]= '\0';
    flag_image_filename[0]= '\0';
    fprintf( stderr, "Flag and weight images will NOT be created for %s\n", fitsfilename );
    return 0;
   }
  } else {
   if ( number_of_negatives > number_of_zeroes ) {
    flag_subthreshould_pixels_but_not_zeroes= 1; // KZ Her example
    fprintf( stderr, "flag_subthreshould_pixels_but_not_zeroes= 1\n" );
   }
  } // else if ( (double)number_of_subthreshold_pix / (double)totpix < FRACTION_OF_ZERO_PIXEL_TO_USE_FLAG_IMG ) {
 } // if( 1!=is_flag_image_used ){

 fprintf( stderr, "Flag and weight images will be created for %s\n", fitsfilename );

 ///// If we are still here, check how many zero-value neighbors each zero-value pixel has?
 ///// If there are only few for each pixel -- assume we don't need a flag image
 if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {
  pix= (double *)malloc( totpix * sizeof( double ) ); // memory for the input image
  if ( pix == NULL ) {
   fprintf( stderr, "ERROR3: Couldn't allocate memory for pix(guess_saturation_limit.c)\n" );
   ( *is_flag_image_used )= 0;                        // just in case
   resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
   flag_image_filename[0]= '\0';                      // just in case
   return 1;
  }

  fits_read_img( fptr, TDOUBLE, 1, totpix, &nullval, pix, &anynul, &status );
  if ( status != 0 ) {
   fprintf( stderr, "WARNING! Non-zero status after reading the image\n" );
   fits_report_error( stderr, status ); // print any error message
   fits_clear_errmsg();                 // clear the CFITSIO error message stack
   status= 0;
  }
  fits_close_file( fptr, &status );

  number_of_zero_neighbors= (int *)malloc( totpix * sizeof( int ) );
  if ( number_of_zero_neighbors == NULL ) {
   fprintf( stderr, "ERROR: Couldn't allocate memory for number_of_zero_neighbours(guess_saturation_limit.c)\n" );
   ( *is_flag_image_used )= 0;                        // just in case
   resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
   flag_image_filename[0]= '\0';                      // just in case
   return 1;
  }

  //-------------------------------------
  // array index to X Y
  // Y=1+(int)((float)i/(float)naxes[0]);
  // X=i+1-(Y-1)*naxes[0];
  //-------------------------------------
  // X Y to array index
  // i=X-1+(Y-1)*naxes[0];
  //-------------------------------------
  // reset
  // for(ii = 0; ii < totpix; ii++)number_of_zero_neighbors[ii]=0;
  number_of_zeroes2= 0;
  for ( ii= 0; ii < totpix; ii++ ) {
   // If the pixel does not need to be flagged - continue

   // First consider the special case of an HST image that is mostly zeroes
   if ( median == 0.0 && sigma_estimated_from_MAD == 0.0 ) {
    // we want to flag only the exact 0.0 values leaving all positive and negative values unflaged
    if ( pix[ii] != 0.0 ) {
     continue;
    }
   } else {
    // Consider all other images where sigma and pixel_value_threshold are meaningful
    if ( flag_subthreshould_pixels_but_not_zeroes == 0 ) {
     if ( pix[ii] != 0.0 && pix[ii] > pixel_value_threshold && pix[ii] > MIN_PIX_VALUE && pix[ii] < MAX_PIX_VALUE ) {
      continue;
     }
    } else {
     if ( pix[ii] > pixel_value_threshold && pix[ii] > MIN_PIX_VALUE && pix[ii] < MAX_PIX_VALUE ) {
      continue;
     }
    } // if ( flag_subthreshould_pixels_but_not_zeroes == 0 ) {
   } // if ( median == 0.0 && sigma_estimated_from_MAD == 0.0 ) {
   ///
   /// indent
   {
    number_of_zeroes_tmp= 0;
    // count its neighbors with zero values
    Y0= 1 + (long)( (float)ii / (float)naxes[0] );
    X0= ii + 1 - ( Y0 - 1 ) * naxes[0];
    for ( j= -1 * COUNT_N_PIXELS_AROUND_BAD_ONE; j <= COUNT_N_PIXELS_AROUND_BAD_ONE; j++ ) {
     X= X0 + j;
     if ( X < 1 )
      continue;
     if ( X > naxes[0] )
      continue;
     for ( k= -1 * COUNT_N_PIXELS_AROUND_BAD_ONE; k <= COUNT_N_PIXELS_AROUND_BAD_ONE; k++ ) {
      Y= Y0 + k;
      if ( Y < 1 )
       continue;
      if ( Y > naxes[1] )
       continue;
      l= X - 1 + ( Y - 1 ) * naxes[0];
      if ( pix[l] == 0.0 || pix[ii] < pixel_value_threshold || pix[l] < MIN_PIX_VALUE || pix[l] > MAX_PIX_VALUE ) {
       number_of_zeroes_tmp++;
      }
     }
    }
    //
    number_of_zero_neighbors[number_of_zeroes2]= number_of_zeroes_tmp;
    number_of_zeroes2++;
   }
   ///
  }
  free( pix );
  gsl_sort_int( number_of_zero_neighbors, 1, number_of_zeroes2 );
  number_of_zeroes_tmp= gsl_stats_int_median_from_sorted_data( number_of_zero_neighbors, 1, number_of_zeroes2 );

  free( number_of_zero_neighbors );

  if ( 1 != ( *is_flag_image_used ) ) {
   // If there are many zero-value neighbors to each zero-value pixel - do not create flag image
   if ( 0.5 > (double)number_of_zeroes_tmp / ( (double)( 2 * COUNT_N_PIXELS_AROUND_BAD_ONE + 1 ) * (double)( 2 * COUNT_N_PIXELS_AROUND_BAD_ONE + 1 ) ) ) {
    // Nothing to do, we'll be fine even without a flag image
    ( *is_flag_image_used )= 0;
    resulting_sextractor_cl_parameter_string[0]= '\0';
    flag_image_filename[0]= '\0';
    fprintf( stderr, "(There are many zero-value neighbors to a typical zero-value pixel)\nNot creating the flag image after all -- 0.5 > %d/( 2*%d + 1 )^2 = %lf\n", number_of_zeroes_tmp, COUNT_N_PIXELS_AROUND_BAD_ONE, (double)number_of_zeroes_tmp / ( (double)( 2 * COUNT_N_PIXELS_AROUND_BAD_ONE + 1 ) * (double)( 2 * COUNT_N_PIXELS_AROUND_BAD_ONE + 1 ) ) );
    return 0;
   } else {
    fprintf( stderr, "(There are not too many zero-value neighbors to a typical zero-value pixel)\nCreating the flag image -- 0.5 <= %d/( 2*%d + 1 )^2 = %lf\n", number_of_zeroes_tmp, COUNT_N_PIXELS_AROUND_BAD_ONE, (double)number_of_zeroes_tmp / ( (double)( 2 * COUNT_N_PIXELS_AROUND_BAD_ONE + 1 ) * (double)( 2 * COUNT_N_PIXELS_AROUND_BAD_ONE + 1 ) ) );
   }
  } else {
   fprintf( stderr, " ( *is_flag_image_used ) = %d   -- not checking the number of zero neighbors\n", ( *is_flag_image_used ) );
  } // if( 1!=is_flag_image_used ){
 } // if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {

 if ( status != 0 ) {
  fprintf( stderr, "WARNING! Cannot open FITS image %s\n", fitsfilename );
  fits_report_error( stderr, status );               // print any error message
  fits_clear_errmsg();                               // clear the CFITSIO error message stack
  ( *is_flag_image_used )= 0;                        // just in case
  resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
  flag_image_filename[0]= '\0';                      // just in case
  return 1;
 }
 /////

 // else ...

 // re-open the image

 // if ( !fits_open_image(&fptr, fitsfilename, READONLY, &status) ){
 if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {

  find_catalog_in_vast_images_catalogs_log( fitsfilename, outfilename_flag );
  outfilename_flag[strlen( outfilename_flag ) - 4]= '\0';
  strcat( outfilename_flag, ".flag" );
  //
  strcpy( outfilename_weight, outfilename_flag );
  outfilename_weight[strlen( outfilename_weight ) - 5]= '\0';
  strcat( outfilename_weight, ".weight" );
  //

  fprintf( stderr, "Creating a flag image %s for the input image %s\n", outfilename_flag, fitsfilename );
  fprintf( stderr, "Creating a weight image %s for the input image %s\n", outfilename_weight, fitsfilename );

  // Remove the old flag image with this name if exist
  // Try to stat() the flag file
  if ( 0 == stat( outfilename_flag, &sb ) ) {
   fprintf( stderr, "Hmm... Found an old flag file %s\n", outfilename_flag );
   // Make sure this is not a directory or some funny file
   if ( ( sb.st_mode & S_IFMT ) != S_IFREG ) {
    fprintf( stderr, "%s is not a regular file or symlink!\nSomething is very-very wrong. Aborting computations.\n", outfilename_flag );
    exit( EXIT_FAILURE );
   }
   // If this is just an old file - delete it.
   fprintf( stderr, "Removing the old flag file %s\n", outfilename_flag );
   unlink( outfilename_flag );
  }
  // Remove the old weight image with this name if exist
  // Try to stat() the flag file
  if ( 0 == stat( outfilename_weight, &sb ) ) {
   fprintf( stderr, "Hmm... Found an old weight file %s\n", outfilename_weight );
   // Make sure this is not a directory or some funny file
   if ( ( sb.st_mode & S_IFMT ) != S_IFREG ) {
    fprintf( stderr, "%s is not a regular file or symlink!\nSomething is very-very wrong. Aborting computations.\n", outfilename_flag );
    exit( EXIT_FAILURE );
   }
   // If this is just an old file - delete it.
   fprintf( stderr, "Removing the old weight file %s\n", outfilename_weight );
   unlink( outfilename_weight );
  }

  // create the new empty output file for the weight image
  if ( 0 != fits_create_file( &outfptr_weight, outfilename_weight, &status ) ) {
   fprintf( stderr, "ERROR creating the weight image file %s\n", outfilename_weight );
   exit( EXIT_FAILURE );
  }
  // create the new empty output file if the above checks are OK
  if ( 0 == fits_create_file( &outfptr_flag, outfilename_flag, &status ) ) {
   fits_create_img( outfptr_flag, BYTE_IMG, 2, naxes, &status );
   fits_create_img( outfptr_weight, BYTE_IMG, 2, naxes, &status );

   pix= (double *)malloc( totpix * sizeof( double ) ); // memory for the input image
   if ( pix == NULL ) {
    fprintf( stderr, "ERROR4: Couldn't allocate memory for pix(guess_saturation_limit.c)\n" );
    ( *is_flag_image_used )= 0;                        // just in case
    resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
    flag_image_filename[0]= '\0';                      // just in case
    return 1;
   }
   flag= (char *)malloc( totpix * sizeof( char ) ); // memory for the flag image
   if ( flag == NULL ) {
    fprintf( stderr, "ERROR: Couldn't allocate memory for flag(guess_saturation_limit.c)\n" );
    ( *is_flag_image_used )= 0;                        // just in case
    resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
    flag_image_filename[0]= '\0';                      // just in case
    return 1;
   }
   //
   weight= (char *)malloc( totpix * sizeof( char ) ); // memory for the flag image
   if ( weight == NULL ) {
    fprintf( stderr, "ERROR: Couldn't allocate memory for weight(guess_saturation_limit.c)\n" );
    ( *is_flag_image_used )= 0;                        // just in case
    resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
    flag_image_filename[0]= '\0';                      // just in case
    return 1;
   }

   fits_read_img( fptr, TDOUBLE, 1, totpix, &nullval, pix, &anynul, &status );
   if ( status != 0 ) {
    fprintf( stderr, "WARNING! \n" );
    fits_report_error( stderr, status ); // print any error message
    fits_clear_errmsg();                 // clear the CFITSIO error message stack
    return 1;                            // ???
   }

   //-------------------------------------
   // array index to X Y
   // Y=1+(int)((float)i/(float)naxes[0]);
   // X=i+1-(Y-1)*naxes[0];
   //-------------------------------------
   // X Y to array index
   // i=X-1+(Y-1)*naxes[0];
   //-------------------------------------
   // reset flag values
   for ( ii= 0; ii < totpix; ii++ ) {
    flag[ii]= 0;
   }
   // and weight values
   for ( ii= 0; ii < totpix; ii++ ) {
    weight[ii]= 1;
   }
   //
   for ( ii= 0; ii < totpix; ii++ ) {
    // First consider the special case of an HST image that is mostly zeroes
    if ( median == 0.0 && sigma_estimated_from_MAD == 0.0 ) {
     // we want to flag only the exact 0.0 values leaving all positive and negative values unflaged
     if ( pix[ii] != 0.0 ) {
      continue;
     }
    } else {
     if ( flag_subthreshould_pixels_but_not_zeroes == 0 ) {
      if ( pix[ii] != 0.0 && pix[ii] > pixel_value_threshold && pix[ii] > MIN_PIX_VALUE && pix[ii] < MAX_PIX_VALUE ) {
       continue;
      }
     } else {
      if ( pix[ii] > pixel_value_threshold && pix[ii] > MIN_PIX_VALUE && pix[ii] < MAX_PIX_VALUE ) {
       continue;
      }
     } // if ( flag_subthreshould_pixels_but_not_zeroes == 0 ) {
    } // if ( median == 0.0 && sigma_estimated_from_MAD == 0.0 ) {
    ///
    //  Mark as suspicious also FLAG_N_PIXELS_AROUND_BAD_ONE pixels around the bad one
    Y0= 1 + (long)( (float)ii / (float)naxes[0] );
    X0= ii + 1 - ( Y0 - 1 ) * naxes[0];
    for ( j= -1 * FLAG_N_PIXELS_AROUND_BAD_ONE; j <= FLAG_N_PIXELS_AROUND_BAD_ONE; j++ ) {
     X= X0 + j;
     if ( X < 1 )
      continue;
     if ( X > naxes[0] )
      continue;
     for ( k= -1 * FLAG_N_PIXELS_AROUND_BAD_ONE; k <= FLAG_N_PIXELS_AROUND_BAD_ONE; k++ ) {
      Y= Y0 + k;
      if ( Y < 1 )
       continue;
      if ( Y > naxes[1] )
       continue;
      l= X - 1 + ( Y - 1 ) * naxes[0];
      flag[l]= 1;
      //
      weight[l]= 0;
      //
     }
    }
    ///
   }
   free( pix );
   fits_write_img( outfptr_flag, TBYTE, 1, totpix, flag, &status );
   fits_write_img( outfptr_weight, TBYTE, 1, totpix, weight, &status );

   //// Handle the situation if we have multiple image HDUs and we want to flag all of them except the first one ////
   fits_get_num_hdus( fptr, &hdunum, &status );
   if ( hdunum > 1 ) {
    fprintf( stderr, "WARNING: trying to handle a multiple-HDU image. Sources will be detected only on the first image HDU!\n" );
    for ( hducounter= 2; hducounter < hdunum; hducounter++ ) {
     // a new IMAGE extension is appended to end of the file following the other HDUs in the file
     fits_create_img( outfptr_flag, BYTE_IMG, 2, naxes, &status );
     fits_write_img( outfptr_flag, TBYTE, 1, totpix, flag, &status );
     //
     fits_create_img( outfptr_weight, BYTE_IMG, 2, naxes, &status );
     fits_write_img( outfptr_weight, TBYTE, 1, totpix, weight, &status );
    }
    status= 0;
   }
   //////////////////////////////////////////////////////////////////////////////////////////////////////////////////

   fits_close_file( outfptr_flag, &status );
   fits_close_file( outfptr_weight, &status );
   free( flag );
   free( weight );
  } // create the new empty output file
  fits_close_file( fptr, &status );
 }

 if ( status != 0 ) {
  fits_report_error( stderr, status );               // print any error message
  fits_clear_errmsg();                               // clear the CFITSIO error message stack
  ( *is_flag_image_used )= 0;                        // just in case
  resulting_sextractor_cl_parameter_string[0]= '\0'; // just in case
  flag_image_filename[0]= '\0';                      // just in case
  return 1;
 }

 ( *is_flag_image_used )= 1;
 sprintf( resulting_sextractor_cl_parameter_string, "-FLAG_IMAGE %s   -WEIGHT_IMAGE %s  -WEIGHT_TYPE MAP_WEIGHT  ", outfilename_flag, outfilename_weight );
 sprintf( flag_image_filename, "%s", outfilename_flag );
 sprintf( weight_image_filename, "%s", outfilename_weight );

 return 0;
}

// 1 - default saturation level value is found in default.sex
//     will alow the program to change it
// 0 - non-default saturation level value is found in default.sex
//     the program will use the value from default.sex
int check_saturation_limit_in_default_sex( double *out_saturation_level_from_default_sex ) {
 double satur_level_in_default_sex;
 int i, j;
 char str1[256];
 FILE *f;
 f= fopen( "default.sex", "r" );
 if ( NULL == f ) {
  fprintf( stderr, "EROR: Can't open file default.sex\n" );
  return 1;
 };
 while ( NULL != fgets( str1, 256, f ) ) {
  str1[255]= '\0'; // just in case
  if ( str1[0] == '#' )
   continue;
  if ( strlen( str1 ) < 13 )
   continue;
  for ( i= 0; i < (int)strlen( str1 ) - 13; i++ ) {
   if ( str1[i] == '#' )
    break; // go to next line
   if ( str1[i] == 'S' && str1[i + 1] == 'A' && str1[i + 2] == 'T' && str1[i + 3] == 'U' && str1[i + 4] == 'R' && str1[i + 5] == '_' && str1[i + 6] == 'L' && str1[i + 7] == 'E' && str1[i + 8] == 'V' && str1[i + 9] == 'E' && str1[i + 10] == 'L' ) {
    // this is our key
    // make sure there is no other stuff written after the key value
    for ( j= i + 12; j < (int)strlen( str1 ) - 13; j++ ) {
     if ( str1[j] == '#' ) {
      str1[j]= '\0';
      break;
     }
     if ( str1[j] != '0' && str1[j] != '1' && str1[j] != '2' && str1[j] != '3' && str1[j] != '4' && str1[j] != '5' && str1[j] != '6' && str1[j] != '7' && str1[j] != '8' && str1[j] != '9' && str1[j] != '.' && str1[j] != ' ' && str1[j] != '\t' ) {
      str1[j]= '\0';
      break;
     }
    }
    sscanf( str1, "SATUR_LEVEL %lf", &satur_level_in_default_sex );
    ( *out_saturation_level_from_default_sex )= satur_level_in_default_sex;
    fclose( f );
    if ( satur_level_in_default_sex == 60000.0 ) {
     return 0;
    } else {
     return 1;
    }
   }
  }
 }
 fclose( f );
 return 1;
}

// operation_mode=0 // do nothing
// operation_mode=1 // force the use of satuation limit guessed from images
// operation_mode=2 // try to be clever
int guess_saturation_limit( char *fitsfilename, char *resulting_sextractor_cl_parameter_string, int operation_mode ) {

 fitsfile *fptr; // FITS file pointer
 int status= 0;  // CFITSIO status value MUST be initialized to zero!
 int hdutype, naxis, ii;
 // long naxes[2], fpixel[2];
 long naxes[3], fpixel[3]; // we need naxes[3], fpixel[3] to handle 3D cube slice case with dimentions X*Y*1
 double *pix, minval= 1.E33, maxval= -1.E33;

 double guessed_saturation_limit= 0.0;

 double exposure= 0.0;

 double saturation_level_from_default_sex= 0.0;

 char str[256]; // for TSTRING type keys from FITS header

 long naxes3;

 // do nothing if we don't need to
 if ( operation_mode == 0 ) {
  resulting_sextractor_cl_parameter_string[0]= '\0';
  return 0;
 }

 // Check the input
 if ( operation_mode < 0 || operation_mode > 2 ) {
  fprintf( stderr, "ERROR: unknown operation_mode=%d (should be 0, 1 or 2)\n", operation_mode );
  return 1;
 }

 if ( 0 == fits_open_image( &fptr, fitsfilename, READONLY, &status ) ) {

  if ( fits_get_hdu_type( fptr, &hdutype, &status ) || hdutype != IMAGE_HDU ) {
   fprintf( stderr, "ERROR: this program only works on images, not tables\n" );
   //
   fits_report_error( stderr, status ); /* print any error message */
   fits_clear_errmsg();                 // clear the CFITSIO error message stack
   status= 0;
   fits_close_file( fptr, &status );
   //
   return 1;
  }

  fits_get_img_dim( fptr, &naxis, &status );
  fits_get_img_size( fptr, 2, naxes, &status );

  if ( status || naxis != 2 ) {
   if ( naxis == 3 ) {
    fits_read_key( fptr, TLONG, "NAXIS3", &naxes3, NULL, &status );
    if ( naxes3 != 1 && naxes3 != 3 ) {
     fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (7)\n", naxis );
     //
     fits_report_error( stderr, status ); /* print any error message */
     fits_clear_errmsg();                 // clear the CFITSIO error message stack
     status= 0;
     fits_close_file( fptr, &status );
     //
     return 1;
    }
   } else {
    fprintf( stderr, "ERROR: NAXIS = %d.  Only 2-D images are supported. (8)\n", naxis );
    //
    fits_report_error( stderr, status ); /* print any error message */
    fits_clear_errmsg();                 // clear the CFITSIO error message stack
    status= 0;
    fits_close_file( fptr, &status );
    //
    return 1;
   }
  }

  // Get exposure time
  fits_read_key( fptr, TDOUBLE, "EXPTIME", &exposure, NULL, &status );
  if ( status == 202 ) {
   fits_clear_errmsg(); // clear the CFITSIO error message stack
   status= 0;
   fits_read_key( fptr, TDOUBLE, "EXPOSURE", &exposure, NULL, &status );
   if ( status == 202 ) {
    exposure= 0.0;
    fits_clear_errmsg(); // clear the CFITSIO error message stack
    status= 0;
   }
  }

  // Try to play smart here: if the image is small, it is unlikely to have saturated stars on it
  // In that case, revert back to the default SATUR_LEVEL set by user in SExtractor configuration file default.sex
  if ( operation_mode == 2 ) {
   if ( 1 == check_saturation_limit_in_default_sex( &saturation_level_from_default_sex ) ) {
    resulting_sextractor_cl_parameter_string[0]= '\0';
    fprintf( stderr, "The value of saturation limit (SATUR_LEVEL=%.1lf) from default.sex will be used for image %s\nThe above guess is based on the non-default saturation level specified in default.sex by user\n", saturation_level_from_default_sex, fitsfilename );
    //
    fits_report_error( stderr, status ); /* print any error message */
    fits_clear_errmsg();                 // clear the CFITSIO error message stack
    status= 0;
    fits_close_file( fptr, &status );
    //
    return 0;
   }
   // if( naxes[0] < 3000 || naxes[1] < 3000 ) {
   if ( naxes[0] < 3000 || naxes[1] < 2500 ) {
    resulting_sextractor_cl_parameter_string[0]= '\0';
    fprintf( stderr, "The value of saturation limit (SATUR_LEVEL=%.1lf) from default.sex will be used for image %s\nThe above guess is based on the small image size of %ldx%ld pix (the silly idea here is that a small image might not have a saturated star in it at all)\n", saturation_level_from_default_sex, fitsfilename, naxes[0], naxes[1] );
    //
    fits_report_error( stderr, status ); /* print any error message */
    fits_clear_errmsg();                 // clear the CFITSIO error message stack
    status= 0;
    fits_close_file( fptr, &status );
    //
    return 0;
   }
   if ( exposure > 0.0 && exposure < 15.0 ) {
    resulting_sextractor_cl_parameter_string[0]= '\0';
    fprintf( stderr, "The value of saturation limit (SATUR_LEVEL=%.1lf) from default.sex will be used for image %s\nThe above guess is based on the short exposure time of %.1lf sec\n", saturation_level_from_default_sex, fitsfilename, exposure );
    //
    fits_report_error( stderr, status ); /* print any error message */
    fits_clear_errmsg();                 // clear the CFITSIO error message stack
    status= 0;
    fits_close_file( fptr, &status );
    //
    return 0;
   }
  }
  // fprintf(stderr,"Guessing saturation limit for %s\n",fitsfilename);

  pix= (double *)malloc( naxes[0] * sizeof( double ) ); // memory for 1 row
  // pix= (double *)malloc( (naxes[0]+1) * sizeof( double ) ); // memory for 1 row

  if ( pix == NULL ) {
   fprintf( stderr, "ERROR5: Couldn't allocate memory for pix(quess_saturation_limit.c)\n" );
   //
   fits_report_error( stderr, status ); /* print any error message */
   fits_clear_errmsg();                 // clear the CFITSIO error message stack
   status= 0;
   fits_close_file( fptr, &status );
   //
   return 1;
  }

  fpixel[0]= 1; /* read starting with first pixel in each row */

  fpixel[2]= 1; // this is needed to handle the X*Y*1 case

  /* process image one row at a time; increment row # in each loop */
  for ( fpixel[1]= 1; fpixel[1] <= naxes[1]; fpixel[1]++ ) {
   /* give starting pixel coordinate and number of pixels to read */
   if ( fits_read_pix( fptr, TDOUBLE, fpixel, naxes[0], 0, pix, 0, &status ) )
    break; /* jump out of loop on error */

   for ( ii= 0; ii < naxes[0]; ii++ ) {
    // sum += pix[ii];                      /* accumlate sum */
    if ( pix[ii] < minval )
     minval= pix[ii]; /* find min and  */
    if ( pix[ii] > maxval )
     maxval= pix[ii]; /* max values    */
   }
  }

  // Special case of HST countrate images
  fits_read_key( fptr, TSTRING, "BUNIT", str, NULL, &status );
  if ( status == 0 ) {
   if ( 0 == strncmp( str, "ELECTRONS/S", 11 ) ) { // HST level 1 (drizzled/resampled images)
    guessed_saturation_limit= 70000.0 / exposure;  // The maximum full well depth of the pixels on the WFC3/UVIS chips is ~72500 e-
   }
  }
  status= 0; // we want to continue as usual if BUNIT keyword is not found

  free( pix );
  fits_close_file( fptr, &status );
 }

 if ( status != 0 ) {
  fits_report_error( stderr, status ); /* print any error message */
  fits_clear_errmsg();                 // clear the CFITSIO error message stack
  return 1;
 }

 // if guessed_saturation_limit was not set above
 if ( guessed_saturation_limit == 0.0 ) {
  guessed_saturation_limit= maxval - SATURATION_LIMIT_INDENT * maxval;
 } else {
  guessed_saturation_limit= MIN( maxval - SATURATION_LIMIT_INDENT * maxval, guessed_saturation_limit ); // take minimmum of the values based on the assumed well depth and on the actually found brightest pixel
 }

 fprintf( stderr, "Guessing that the saturation limit for %s is %.2lf ADU\n", fitsfilename, guessed_saturation_limit );

 // Suggest saturation level based on image pixel values
 sprintf( resulting_sextractor_cl_parameter_string, "-SATUR_LEVEL %.2lf ", guessed_saturation_limit );

 return 0;
}
