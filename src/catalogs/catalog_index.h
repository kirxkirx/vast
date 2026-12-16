// Optional local acceleration for check_catalogs_offline.c. The original
// files remain authoritative. Only offsets and coarse RA are cached, never
// classifications, magnitudes, or even the records themselves.
//
// The cache is local to this installation (native byte order). Bump the
// version if the layout, coordinate parsing or band selection changes.
#ifndef VAST_CATALOG_INDEX_H
#define VAST_CATALOG_INDEX_H

#include <stdint.h>
#include <stddef.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>

#define VSX_FILE "lib/catalogs/vsx.dat"
#define ASASSNV_FILE "lib/catalogs/asassnv.csv"
#define INDEX_VERSION 0x56415303 // 03: VSX coordinates of records with 8-digit OIDs
#define DEC_BANDS 1800
#define BAND_MARGIN 0.01 // 36 arcsec, comfortably wider than either search
#define ANY_RA 65535

struct catalog_stamp {
 uint64_t device, inode, bytes, mtime, ctime, mtime_ns, ctime_ns;
};

struct catalog_index {
 struct catalog_stamp source;
 uint64_t start[DEC_BANDS + 1];
 uint32_t band_hash[DEC_BANDS];
 uint32_t version, is_csv, header_hash;
};

struct catalog_band {
 uint64_t *entries;
 size_t used, allocated;
};

// Validate both the open file and its name. The updater replaces files by
// rename, while observers may also edit a local catalog in place. Use ctime
// too, since a copy can preserve both the length and modification time.
static int catalog_stamp( FILE *source, const char *path, struct catalog_stamp *stamp ) {
 struct stat st, named;
 if ( fstat( fileno( source ), &st ) || !S_ISREG( st.st_mode ) || st.st_size <= 0 ||
      stat( path, &named ) || st.st_dev != named.st_dev || st.st_ino != named.st_ino )
  return 0;
 stamp->device= st.st_dev;
 stamp->inode= st.st_ino;
 stamp->bytes= st.st_size;
 stamp->mtime= st.st_mtime;
 stamp->ctime= st.st_ctime;
#if defined( __APPLE__ ) || defined( __FreeBSD__ ) || defined( __NetBSD__ ) || defined( __OpenBSD__ )
 // The BSD names also cover older releases that predate POSIX st_mtim.
 stamp->mtime_ns= st.st_mtimespec.tv_nsec;
 stamp->ctime_ns= st.st_ctimespec.tv_nsec;
#elif defined( __linux__ )
 stamp->mtime_ns= st.st_mtim.tv_nsec;
 stamp->ctime_ns= st.st_ctim.tv_nsec;
#else
 // A seconds-only timestamp cannot distinguish rapid edits reliably.
 return 0;
#endif
 return 1;
}

// FNV-1a guards the header and the offsets used by this query. A truncated
// or damaged cache must never turn into a confident negative identification.
static uint32_t catalog_hash( const void *data, size_t n ) {
 const unsigned char *p= data;
 uint32_t hash= 2166136261U;
 while ( n-- )
  hash= ( hash ^ *p++ ) * 16777619U;
 return hash;
}

static int catalog_band_number( double dec ) {
 int band= (int)( ( dec + 90.0 ) * ( DEC_BANDS / 180 ) );
 return MAX( 0, MIN( DEC_BANDS - 1, band ) );
}

// Index the same nine-byte fields as search_vsx(), at the same shifted
// columns for a record with an 8-digit OID (vsx_record_column_shift()).
// A short record could inherit column values from the preceding fgets
// buffer, so decline to index the whole file if records are incomplete.
static int vsx_index_position( const char *row, double *ra, double *dec ) {
 char field[10];
 int shift;
 shift= vsx_record_column_shift( row );
 memcpy( field, row + 41 + shift, 9 );
 field[9]= '\0';
 *ra= atof( field );
 memcpy( field, row + 51 + shift, 9 );
 *dec= atof( field );
 return 1;
}

// Only use the standard ASAS-SN layout with intact coordinate fields in
// the parser's 100-byte prefix. Unknown records go to ALL bands: in
// particular, malformed records can emit a warning before the first match.
// A second header can change how later rows are parsed. Return -1 when one
// might be present, even if delimiters would shift its token position.
// The legacy scanner still handles old layouts and headerless catalogs.
static int asassnv_index_position( const char *row, size_t length, int commas, double *ra, double *dec ) {
 char prefix[101];
 const char *name, *other, *ra_field, *dec_field, *end;
 int count= 0;
 if ( length < 180 )
  return 0;
 memcpy( prefix, row, sizeof( prefix ) - 1 );
 prefix[sizeof( prefix ) - 1]= '\0';
 if ( strstr( prefix, "source_id" ) || strstr( prefix, "ASAS-SN Name" ) )
  return -1;
 if ( row[0] == ',' )
  return 0;
 for ( end= row; *end; end++ )
  if ( *end == ',' )
   count++;
 if ( count != commas || count < 5 )
  return 0;
 name= strchr( row, ',' ) + 1;
 other= strchr( name, ',' ) + 1;
 ra_field= strchr( other, ',' ) + 1;
 dec_field= strchr( ra_field, ',' ) + 1;
 if ( strchr( dec_field, ',' ) >= row + 100 )
  return 0;
 *ra= atof( ra_field );
 *dec= atof( dec_field );
 return 1;
}

static int append_catalog_entry( struct catalog_band *band, uint64_t entry ) {
 uint64_t *entries;
 if ( band->used == band->allocated ) {
  size_t size= band->allocated ? 2 * band->allocated : 32;
  if ( size > (size_t)-1 / sizeof( *entries ) )
   return 0;
  entries= realloc( band->entries, size * sizeof( *entries ) );
  if ( entries == NULL )
   return 0;
  band->entries= entries;
  band->allocated= size;
 }
 band->entries[band->used++]= entry;
 return 1;
}

static int collect_catalog_offsets( FILE *source, struct catalog_band *bands, const struct catalog_index *header ) {
 char row[4096];
 const char *p;
 double ra, dec;
 int first, last, b, known;
 int commas= 0, replicated= 0;
 uint64_t offset= 0, entry;
 int limit= header->is_csv ? 4095 : 256;
 size_t n;
 while ( fgets( row, limit, source ) ) {
  n= strlen( row );
  if ( !n || row[n - 1] != '\n' || offset >= ( (uint64_t)1 << 48 ) )
   return 0;
  if ( !header->is_csv ) {
   if ( n < 71 || n > 218 )
    return 0;
   known= vsx_index_position( row, &ra, &dec );
  } else if ( offset == 0 ) {
   const char *prefix= "source_id,asassn_name,other_names,raj2000,dej2000,";
   if ( n < 180 || strncmp( row, prefix, strlen( prefix ) ) )
    return 0;
   for ( p= row; *p; p++ )
    if ( *p == ',' )
     commas++;
   known= 0; // Preserve the header, even for a band with no matching stars.
  } else {
   known= asassnv_index_position( row, n, commas, &ra, &dec );
   if ( known < 0 )
    return 0;
  }
  // Pack a 48-bit file offset and RA to 0.01 degree into eight bytes.
  // Append in source order: ASAS-SN uses the first match, VSX breaks
  // equal-distance ties by order, and both decisions must survive indexing.
  entry= offset << 16;
  if ( known && ra >= 0 && ra <= 360 && dec >= -90 && dec <= 90 ) {
   entry|= (unsigned int)( ra * 100 );
   first= catalog_band_number( dec - BAND_MARGIN );
   last= catalog_band_number( dec + BAND_MARGIN );
  } else {
   if ( ++replicated > 256 )
    return 0; // likely a format change, avoid unbounded expansion
   entry|= ANY_RA;
   first= 0;
   last= DEC_BANDS - 1;
  }
  for ( b= first; b <= last; b++ )
   if ( !append_catalog_entry( &bands[b], entry ) )
    return 0;
  offset+= n;
 }
 return !ferror( source ) && offset == header->source.bytes;
}

static int save_catalog_index( FILE *out, struct catalog_index *header, const struct catalog_band *bands ) {
 int b;
 header->start[0]= sizeof( *header );
 for ( b= 0; b < DEC_BANDS; b++ ) {
  size_t bytes= sizeof( uint64_t ) * bands[b].used;
  header->start[b + 1]= header->start[b] + bytes;
  header->band_hash[b]= catalog_hash( bands[b].entries, bytes );
 }
 header->header_hash= catalog_hash( header, offsetof( struct catalog_index, header_hash ) );
 if ( fwrite( header, sizeof( *header ), 1, out ) != 1 )
  return 0;
 for ( b= 0; b < DEC_BANDS; b++ )
  if ( bands[b].used && fwrite( bands[b].entries, sizeof( uint64_t ), bands[b].used, out ) != bands[b].used )
   return 0;
 return !ferror( out );
}

static FILE *open_catalog_index( const char *index_path, struct catalog_index *header ) {
 FILE *in;
 struct stat st;
 struct catalog_index saved;
 in= fopen( index_path, "rb" );
 if ( in == NULL )
  return NULL;
 if ( fread( &saved, sizeof( saved ), 1, in ) != 1 ||
      saved.version != INDEX_VERSION || saved.is_csv != header->is_csv ||
      saved.header_hash != catalog_hash( &saved, offsetof( struct catalog_index, header_hash ) ) ||
      memcmp( &saved.source, &header->source, sizeof( saved.source ) ) ||
      fstat( fileno( in ), &st ) || saved.start[DEC_BANDS] != (uint64_t)st.st_size ) {
  fclose( in );
  return NULL;
 }
 *header= saved;
 return in;
}

// Only one writer needs to scan a multi-GB file. The advisory lock goes
// away even on a crash. Readers see only complete indexes via rename and
// can always fall back to the ordinary catalog when the cache is unavailable.
static FILE *build_catalog_index( FILE *source, const char *path, const char *index_path, struct catalog_index *header ) {
 char lock_path[128], tmp[128];
 int fd, lock_fd, b, ok;
 struct flock lock;
 struct catalog_band *bands;
 struct catalog_stamp after;
 FILE *out, *index_file= NULL;
 snprintf( lock_path, sizeof( lock_path ), "%s.lock", index_path );
 lock_fd= open( lock_path, O_WRONLY | O_CREAT, 0600 );
 if ( lock_fd < 0 )
  return NULL;
 memset( &lock, 0, sizeof( lock ) );
 lock.l_type= F_WRLCK;
 if ( fcntl( lock_fd, F_SETLK, &lock ) != 0 )
  goto done;
 index_file= open_catalog_index( index_path, header );
 if ( index_file )
  goto done;
 snprintf( tmp, sizeof( tmp ), "%s.XXXXXX", index_path );
 fd= mkstemp( tmp );
 if ( fd < 0 )
  goto done;
 out= fdopen( fd, "wb" );
 if ( out == NULL ) {
  close( fd );
  unlink( tmp );
  goto done;
 }
 bands= calloc( DEC_BANDS, sizeof( *bands ) );
 ok= bands && collect_catalog_offsets( source, bands, header ) && save_catalog_index( out, header, bands );
 if ( bands ) {
  for ( b= 0; b < DEC_BANDS; b++ )
   free( bands[b].entries );
  free( bands );
 }
 if ( fclose( out ) || !ok || !catalog_stamp( source, path, &after ) ||
      memcmp( &header->source, &after, sizeof( after ) ) || rename( tmp, index_path ) ) {
  unlink( tmp );
  goto done;
 }
 index_file= open_catalog_index( index_path, header );
done:
 close( lock_fd );
 return index_file;
}

// Read the selected original rows into a private stream before parsing, so
// any seek, read or checksum error can restart a full scan without printing
// partial results. No RA restriction at the poles. Elsewhere the haversine
// formula bounds the wrapped RA difference by pi/2 times the angular
// separation divided by the smaller cos(dec). Use a factor of two and one
// extra RA bin for truncation. The scanner decides exact distances.
static FILE *catalog_subset( FILE *source, FILE *index_file, const struct catalog_index *header, double ra, double dec ) {
 int b= catalog_band_number( dec );
 uint64_t *entries;
 uint64_t bytes= header->start[b + 1] - header->start[b];
 size_t i;
 double delta, limit= 360;
 FILE *subset;
 char row[4096];
 if ( fabs( dec ) + BAND_MARGIN < 90 )
  limit= 2 * BAND_MARGIN / cos( ( fabs( dec ) + BAND_MARGIN ) * M_PI / 180.0 ) + 0.01;
 if ( bytes > (size_t)-1 || bytes % sizeof( *entries ) || fseeko( index_file, header->start[b], SEEK_SET ) )
  return NULL;
 entries= malloc( bytes ? (size_t)bytes : 1 );
 if ( entries == NULL )
  return NULL;
 subset= tmpfile();
 if ( !subset || fread( entries, 1, bytes, index_file ) != bytes ||
      catalog_hash( entries, bytes ) != header->band_hash[b] )
  goto failed;
 for ( i= 0; i < bytes / sizeof( *entries ); i++ ) {
  unsigned int bin= entries[i] & 65535;
  if ( bin != ANY_RA ) {
   delta= fabs( ra - bin / 100.0 );
   if ( MIN( delta, 360 - delta ) > limit )
    continue;
  }
  if ( fseeko( source, entries[i] >> 16, SEEK_SET ) ||
       !fgets( row, header->is_csv ? 4095 : 256, source ) ||
       !strchr( row, '\n' ) || fputs( row, subset ) == EOF )
   goto failed;
 }
 if ( fflush( subset ) || fseek( subset, 0, SEEK_SET ) )
  goto failed;
 free( entries );
 return subset;
failed:
 free( entries );
 if ( subset )
  fclose( subset );
 return NULL;
}

static FILE *open_catalog_rows( const char *path, double ra, double dec, double radius, int prepare_only ) {
 char index_path[96];
 struct catalog_index header;
 struct catalog_stamp after;
 FILE *source, *index_file, *subset= NULL;
 source= fopen( path, "r" );
 if ( !source )
  return NULL;
 memset( &header, 0, sizeof( header ) );
 if ( !( ra >= 0 && ra <= 360 && dec >= -90 && dec <= 90 && radius < BAND_MARGIN ) ||
      !catalog_stamp( source, path, &header.source ) )
  return source;
 header.version= INDEX_VERSION;
 header.is_csv= !strcmp( path, ASASSNV_FILE );
 snprintf( index_path, sizeof( index_path ), "%s.idx", path );
 index_file= open_catalog_index( index_path, &header );
 if ( !index_file )
  index_file= build_catalog_index( source, path, index_path, &header );
 if ( index_file ) {
  if ( !prepare_only )
   subset= catalog_subset( source, index_file, &header, ra, dec );
  fclose( index_file );
 }
 if ( prepare_only )
  return source;
 if ( !catalog_stamp( source, path, &after ) || memcmp( &header.source, &after, sizeof( after ) ) ) {
  if ( subset )
   fclose( subset );
  fclose( source );
  return fopen( path, "r" );
 }
 if ( subset ) {
  fclose( source );
  return subset;
 }
 rewind( source );
 return source;
}
#endif
