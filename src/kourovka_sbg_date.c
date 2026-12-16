#include "kourovka_sbg_date.h"

// Find a key among the number_of_bytes_read bytes of the buffer and cut the
// text after it at the end of its 80-character card. The buffer must have a
// '\0' right after the bytes read, which ends a card cut short by the end of
// the data read. Never search past the bytes read: the rest of the buffer
// is not initialized.
static char *find_Kourovka_SBG_key( char *buffer, int number_of_bytes_read, const char *key, int key_length ) {
 char *pointer_to_the_key_start;
 pointer_to_the_key_start= (char *)memmem( buffer, (size_t)number_of_bytes_read, key, (size_t)key_length );
 if ( pointer_to_the_key_start != NULL && ( pointer_to_the_key_start - buffer ) + 79 < number_of_bytes_read ) {
  ( *( pointer_to_the_key_start + 79 * sizeof( char ) ) )= '\0';
 }
 return pointer_to_the_key_start;
}

int Kourovka_SBG_date_hack( char *fitsfilename, char *DATEOBS, int *date_parsed, double *exposure ) {
 // Kourovka-SBG camera images have a very unusual header.
 // This function is supposed to handle it.

 FILE *f;      // FITS file
 char *buffer; // buffer for a part of the header
 char *pointer_to_the_key_start;
 int i; // counter
 int c; // getc() result, int to tell a 0xFF byte from EOF
 char output_string[512];
 int day, month, year;
 int hour, minute;
 double second;
 double exp;
 char tmp[512];

 // allocate buffer
 buffer= malloc( 65536 * sizeof( char ) );
 if ( buffer == NULL ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot allocate buffer memory\n" );
  return 1;
 }
 // read first part of the file to the buffer
 f= fopen( fitsfilename, "r" );
 if ( f == NULL ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot open file %s\n", fitsfilename );
  free( buffer );
  return 1;
 }
 // Keep the getc() result in an int: stored in a char first, a 0xFF byte
 // used to end the reading like EOF, and where char is unsigned EOF was
 // never recognized
 for ( i= 0; i < 65535; i++ ) {
  c= getc( f );
  if ( c == EOF ) {
   break;
  }
  buffer[i]= (char)c;
 }
 buffer[i]= '\0';
 fclose( f );
 // search for the substrings among the i bytes actually read
 // date
 pointer_to_the_key_start= find_Kourovka_SBG_key( buffer, i, "Date      ", 10 );
 if ( pointer_to_the_key_start == NULL ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot find date\n" );
  free( buffer );
  return 1;
 }
 if ( 3 != sscanf( pointer_to_the_key_start, "Date                %d.%d.%d", &day, &month, &year ) ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot parse date\n" );
  free( buffer );
  return 1;
 }
 fprintf( stderr, "%s\n", pointer_to_the_key_start );
 // exposure
 pointer_to_the_key_start= find_Kourovka_SBG_key( buffer, i, "ExpTime", 7 );
 if ( pointer_to_the_key_start == NULL ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot find exposure time\n" );
  free( buffer );
  return 1;
 }
 if ( 2 != sscanf( pointer_to_the_key_start, "ExpTime,%511s = %lf", tmp, &exp ) ) {
  // The exposure range check below warns and assumes zero exposure time
  exp= -1.0;
 }
 fprintf( stderr, "%s\n", pointer_to_the_key_start );
 // time
 pointer_to_the_key_start= find_Kourovka_SBG_key( buffer, i, "UTC1, h:m:s =", 13 );
 if ( pointer_to_the_key_start == NULL ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot find date\n" );
  free( buffer );
  return 1;
 }
 if ( 3 != sscanf( pointer_to_the_key_start, "UTC1, h:m:s =      %d:%d:%lf", &hour, &minute, &second ) ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack(): cannot parse time\n" );
  free( buffer );
  return 1;
 }
 fprintf( stderr, "%s\n", pointer_to_the_key_start );

 sprintf( output_string, "%04d-%02d-%02dT%02d:%02d:%07.4lf", year, month, day, hour, minute, second );
 fprintf( stderr, "%s\nexposure = %.2lf\n", output_string, exp );
 free( buffer );

 if ( day < 0 || day > 31 ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack()\n" );
  return 1;
 }
 if ( month < 1 || month > 12 ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack()\n" );
  return 1;
 }
 if ( year < 1950 || year > 2200 ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack()\n" );
  return 1;
 }
 if ( hour < 0 || hour > 24 ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack()\n" );
  return 1;
 }
 if ( minute < 0 || minute > 60 ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack()\n" );
  return 1;
 }
 if ( second < 0.0 || second > 60.0 ) {
  fprintf( stderr, "ERROR in Kourovka_SBG_date_hack()\n" );
  return 1;
 }

 if ( exp < SHORTEST_EXPOSURE_SEC || exp > LONGEST_EXPOSURE_SEC ) {
  fprintf( stderr, "WARNING from Kourovka_SBG_date_hack(): cannot get exposure time from the image header!\nAssuming zero exposure time!\n" );
  exp= 0.0;
 }

 strcpy( DATEOBS, output_string );
 ( *date_parsed )= 1;
 ( *exposure )= exp;

 return 0;
}
