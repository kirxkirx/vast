// The following line is just to make sure this file is not included twice in the code
#ifndef VAST_PARSE_SEXTRACTOR_CATALOG_H

#include <stdio.h>
#include <string.h>
#include "vast_limits.h"

static inline int parse_sextractor_catalog_string( char *input_sextractor_catalog_string,
                                                   int *star_number_in_sextractor_catalog,
                                                   double *flux_adu,
                                                   double *flux_adu_err,
                                                   double *mag,
                                                   double *sigma_mag,
                                                   double *position_x_pix,
                                                   double *position_y_pix,
                                                   double *a_a, // semi-major axis lengths
                                                   double *a_a_err,
                                                   double *a_b, // semi-minor axis lengths
                                                   double *a_b_err,
                                                   int *sextractor_flag,
                                                   int *external_flag,
                                                   double *psf_chi2,
                                                   float *float_parameters_array_output ) {

 char external_flag_string[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT];
 double double_external_flag;
 double tail_value;
 int number_of_tail_tokens;
 int first_tail_token_is_digits_only;
 int ii, jj; // for SExtractor catalog parsing

 float float_parameters_internalcopy[NUMBER_OF_FLOAT_PARAMETERS];
 

 ( *external_flag )= 0;
 external_flag_string[0]= '\0';
 
 // The input string length should be checked externally, but just in case let's double-check here
 if( MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT-1<strlen(input_sextractor_catalog_string) ) {
  fprintf( stderr, "ERROR in parse_sextractor_catalog_string() strlen(input_sextractor_catalog_string)=%ld>%d\n", strlen(input_sextractor_catalog_string), MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT-1 );
  input_sextractor_catalog_string[MAX_STRING_LENGTH_IN_SEXTARCTOR_CAT-1]='\0';
 }

 // Initialize the values to make the compiler happy
 for( ii=0; ii<NUMBER_OF_FLOAT_PARAMETERS; ii++ ){
  float_parameters_internalcopy[ii]= 0.0;
 }

 //if( 14>sscanf(input_sextractor_catalog_string, "%d %lf %lf %lf %lf %lf %lf %lf %lf %lf %lf %d  %f %f  %[^\t\n]", star_number_in_sextractor_catalog, flux_adu, flux_adu_err, mag, sigma_mag, position_x_pix, position_y_pix, a_a, a_a_err, a_b, a_b_err, sextractor_flag, &float_parameters_internalcopy[0], &float_parameters_internalcopy[1],  external_flag_string) ){
 if ( 24 > sscanf( input_sextractor_catalog_string, "%d %lf %lf %lf %f %f %f %f %f %lf %f %f %f %f %f  %lf %lf %lf %lf %lf %lf %d  %f %f  %[^\t\n]",
                   //                                                     -0.2  -0.1  -0.0  +0.1  +0.2
                   star_number_in_sextractor_catalog,
                   flux_adu,
                   flux_adu_err,
                   mag,                                // reference aperture or PSF-fitting magnitude
                   &float_parameters_internalcopy[2],  // aper+0.0*aper -- reference aperture (yes, again if PSF-fitting mode is off)
                   &float_parameters_internalcopy[4],  // aper-0.2*aper
                   &float_parameters_internalcopy[6],  // aper-0.1*aper
                   &float_parameters_internalcopy[8],  // aper+0.1*aper
                   &float_parameters_internalcopy[10], // aper+0.2*aper
                   sigma_mag,                          // error of the reference aperture or PSF-fitting magnitude
                   &float_parameters_internalcopy[3],  // aper+0.0*aper err -- reference aperture error
                   &float_parameters_internalcopy[5],  // aper-0.2*aper err
                   &float_parameters_internalcopy[7],  // aper-0.1*aper err
                   &float_parameters_internalcopy[9],  // aper+0.1*aper err
                   &float_parameters_internalcopy[11], // aper+0.2*aper err
                   position_x_pix,
                   position_y_pix,
                   a_a,
                   a_a_err,
                   a_b,
                   a_b_err,
                   sextractor_flag,
                   &float_parameters_internalcopy[0], // FWHM
                   &float_parameters_internalcopy[1], // Mag-Auto
                   external_flag_string ) ) {
  //fprintf(stderr,"WARNING: problem occurred while parsing SExtractor catalog %s\nThe offending line is:\n%s\n",sextractor_catalog,input_sextractor_catalog_string);
  return 1;
 }

// filter-out some outlandish measurements here
// Specifically, if the measurement in one apeture is bad - assume all other apertures are unreliable too
#ifdef STRICT_CHECK_OF_JD_AND_MAG_RANGE
#ifdef VAST_USE_BUILTIN_FUNCTIONS
// Make a proper check the input values if isnormal() is defined
#if defined _ISOC99_SOURCE || _POSIX_C_SOURCE >= 200112L
 // We use __builtin_isnormal() as we know it is working if VAST_USE_BUILTIN_FUNCTIONS is defined
 // Othervise even with the '_ISOC99_SOURCE || _POSIX_C_SOURCE >= 200112L' check
 // isnormal() doesn't work on Ubuntu 14.04 trusty (vast.sai.msu.ru)
 // BEWARE 0.0 is also not considered normal by isnormal() !!!

 if ( 0 == __builtin_isnormal( ( *mag ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[2] ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[4] ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[6] ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[8] ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[10] ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( *sigma_mag ) ) && ( *sigma_mag ) != 0.0 ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[3] ) ) && float_parameters_internalcopy[3] != 0.0 ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[5] ) ) && float_parameters_internalcopy[5] != 0.0 ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[7] ) ) && float_parameters_internalcopy[7] != 0.0 ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[9] ) ) && float_parameters_internalcopy[9] != 0.0 ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( float_parameters_internalcopy[11] ) )&& float_parameters_internalcopy[11] != 0.0  ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( *a_a ) ) ) {
  return 1;
 }
 if ( 0 == __builtin_isnormal( ( *a_b ) ) ) {
  return 1;
 }
 // Also it seems that it can be negative and the value is highly dependent on the SExtractor version
 //if( 0==__builtin_isnormal( (float_parameters_internalcopy[0]) ) ){return 1;} // FWHM can be zero! %(

#endif
#endif

 // The magnitude check is done outside this function in order to keep track of the counters
#endif
 //

 if ( NULL != float_parameters_array_output ) {
  float_parameters_internalcopy[1]= float_parameters_internalcopy[2] - float_parameters_internalcopy[1]; // MAG_AUTO
  float_parameters_internalcopy[4]= float_parameters_internalcopy[2] - float_parameters_internalcopy[4];
  float_parameters_internalcopy[6]= float_parameters_internalcopy[2] - float_parameters_internalcopy[6];
  float_parameters_internalcopy[8]= float_parameters_internalcopy[2] - float_parameters_internalcopy[8];
  float_parameters_internalcopy[10]= float_parameters_internalcopy[2] - float_parameters_internalcopy[10];
  float_parameters_internalcopy[2]= (float)( *mag ) - float_parameters_internalcopy[2]; // now this should be the last one as the other parameters use the reference aperture mag stored in float_parameters_internalcopy[2]
  // New
  float_parameters_internalcopy[12]= (float)( ( *a_a ) / ( *a_b ) ); // inverse elongation
  //
  for ( ii= NUMBER_OF_FLOAT_PARAMETERS; ii--; ) {
   float_parameters_array_output[ii]= float_parameters_internalcopy[ii];
  }
 }

 // Now this is some crazy stuff:
 // The columns after MAG_AUTO depend on the parameter file and on the PSF
 // model. Measured with both bundled SExtractor versions (2.19.5, 2.25.2):
 //   (none)                                      default.param
 //   IMAFLAGS_ISO                                default_flag.param
 //   CHI2_PSF                                    psfex_sextractor_2nd_pass.param, PSF model without context
 //   IMAFLAGS_ISO CHI2_PSF                       psfex_sextractor_2nd_pass_flag.param, PSF model without context
 //   CHI2_PSF XWIN_IMAGE YWIN_IMAGE              psfex_sextractor_2nd_pass.param, SExtractor 2.25.2
 //   IMAFLAGS_ISO CHI2_PSF XWIN_IMAGE YWIN_IMAGE psfex_sextractor_2nd_pass_flag.param, SExtractor 2.25.2
 // SExtractor 2.25.2 appends the context parameters of a variable PSF model
 // (PSFVAR_KEYS XWIN_IMAGE,YWIN_IMAGE in default.psfex) that the parameter
 // file does not request; 2.19.5 does not, and a PSF model made with
 // PSFVAR_DEGREES 0 has no context. So the number of tokens tells the layout:
 // 3 - CHI2_PSF and two context columns; 2, 4 or more - the flag first and
 // CHI2_PSF second. (Before 2026-12 three tokens were read as the flag and CHI2_PSF,
 // so CHI2_PSF became the flag and XWIN_IMAGE the chi2.) Only one token is
 // ambiguous: IMAFLAGS_ISO is printed as "%9u", CHI2_PSF as "%9.4g", which
 // has no decimal point for whole numbers (often "0") and for 1000-9999.
 // A token of digits only is taken as the flag, anything else as CHI2_PSF.
 // The tail is read only for a line with a good measurement.
 ( *psf_chi2 )= 1.0;        // no PSF fitting results
 double_external_flag= 0.0; // no external flag image used
 if ( strlen( external_flag_string ) > 0 && ( *flux_adu ) > 0.0 && ( *mag ) != 99.0000 ) {
  // Count the tokens and check whether the first one is digits only
  number_of_tail_tokens= 0;
  first_tail_token_is_digits_only= 1;
  for ( ii= 0, jj= 0; external_flag_string[ii] != '\0'; ii++ ) {
   if ( external_flag_string[ii] == ' ' || external_flag_string[ii] == '\t' || external_flag_string[ii] == '\r' || external_flag_string[ii] == '\n' ) {
    jj= 0;
    continue;
   }
   if ( jj == 0 ) {
    number_of_tail_tokens++;
    jj= 1;
   }
   if ( number_of_tail_tokens == 1 && ( external_flag_string[ii] < '0' || external_flag_string[ii] > '9' ) ) {
    first_tail_token_is_digits_only= 0;
   }
  }
  if ( number_of_tail_tokens == 3 || ( number_of_tail_tokens == 1 && first_tail_token_is_digits_only == 0 ) ) {
   // "CHI2_PSF XWIN_IMAGE YWIN_IMAGE" or "CHI2_PSF" - no external flag image used
   if ( 1 != sscanf( external_flag_string, "%lf", &tail_value ) ) {
    tail_value= 1.0; // no PSF fitting results
   }
   ( *psf_chi2 )= tail_value;
  } else if ( number_of_tail_tokens > 0 ) {
   // "IMAFLAGS_ISO", "IMAFLAGS_ISO CHI2_PSF" or "IMAFLAGS_ISO CHI2_PSF XWIN_IMAGE YWIN_IMAGE"
   if ( 1 != sscanf( external_flag_string, "%lf", &double_external_flag ) ) {
    double_external_flag= 0.0; // no external flag image used
   }
   if ( number_of_tail_tokens > 1 ) {
    if ( 1 == sscanf( external_flag_string, "%*f %lf", &tail_value ) ) {
     ( *psf_chi2 )= tail_value;
    }
   }
  }
 }
 ( *external_flag )= (int)double_external_flag;
 // End of crazy stuff!

 return 0;
}

// The macro below will tell the pre-processor that this header file is already included
#define VAST_PARSE_SEXTRACTOR_CATALOG_H
#endif
// VAST_PARSE_SEXTRACTOR_CATALOG_H
