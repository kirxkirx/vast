// compare_two_plate_solutions - tell whether plate solution B of an image is at least
// as accurate as plate solution A everywhere on the image, judged against an
// independent star catalog.
//
// util/identify.sh uses it to decide whether a wide-field solution re-tweaked with the
// unsaturated stars only may replace the ordinary re-tweak (see
// unsaturated_star_retweak() there). The ordinary re-tweak fits the SIP polynomial to
// every detected star that matches an index star, and the centroids of saturated stars
// are biased; the unsaturated re-tweak removes that bias on most wide fields, but not on
// all of them, and even where it is better overall it may be worse in a corner. This
// program is the referee: it measures both solutions on the same unflagged stars
// against a catalog that neither solution was fitted to.
//
// Usage:
//  compare_two_plate_solutions catalog.txt stars_A.txt stars_B.txt grid_A.txt grid_B.txt grid_A_inverse.txt grid_B_inverse.txt image_width image_height pixel_scale_arcsec
//
//  catalog.txt        - output of lib/catalogs/local_star_catalog search (UCAC5 or Gaia
//                       DR2: lines "_r Source RA Dec mag ...", ending with #END#). Every
//                       star in it counts as a neighbour for the isolation test, but only
//                       the stars brighter than PAIR_MAG_LIMIT are paired, so the caller
//                       should extract the catalog about one magnitude deeper than that.
//  stars_A.txt        - lib/bin/xy2sky -d -n 9 output ("RA Dec J2000 x y" lines) for a list
//  stars_B.txt          of well-measured stars, through solution A and through solution B;
//                       both files must list the same stars in the same order.
//  grid_A.txt         - the same for a grid of points covering the whole image, corners
//  grid_B.txt           included.
//  grid_A_inverse.txt - lib/bin/sky2xy -j output ("RA Dec J2000 -> x y" lines) for the
//  grid_B_inverse.txt   positions of grid_A.txt through solution A and of grid_B.txt
//                       through solution B: the round trip through the inverse
//                       polynomial that sky2xy users (forced photometry, source
//                       monitoring) rely on.
//
// Each star is paired, through solution A, with the only catalog star within
// ISOLATION_RADIUS_PIX of it, if that one is closer than MATCH_RADIUS_PIX, brighter than
// PAIR_MAG_LIMIT and paired with no other star. Then, for each solution and the same
// pairs:
//  - the median offset of all the pairs;
//  - the worst median offset among the cells of a 3x3 grid over the image;
//  - the systematic error: the median offset VECTOR in each cell of a 5x5 grid, its RMS
//    over the cells and its largest value.
// The vector medians measure the error of the solution itself, the scalar medians also
// contain the centroid noise of the stars.
// Solution B is "not worse" only if
//  1. none of these four statistics is larger than for A,
//  2. the systematic error of no 5x5 cell is larger than for A by more than
//     CELL_TOLERANCE_SIGMA times the uncertainty of that cell's median (estimated from
//     the scatter of the A offsets in the cell), and never by more than
//     MAX_CELL_TOLERANCE_PIX, so that a cell with noisy stars cannot hide a real
//     deterioration: two different polynomial fits trade
//     errors between parts of the frame, and a solution that is better overall may be
//     worse in one corner (NMW-TexasTech Cas-02 and Gem-03: better by 0.15 arcsec
//     overall, worse by 0.3 arcsec in one corner against held-out Gaia stars),
//  3. B moves no point of the image grid by more than MAX_GRID_SHIFT_PIX from A: that
//     covers the corners beyond the outermost stars, where a polynomial is an
//     extrapolation (a verified re-tweak of NMW-TexasTech Cas-04-Q2b1x1 was 316 arcsec
//     off in one region; legitimate re-tweaks of the test frames moved the grid by at
//     most 0.45 pixel),
//  4. the inverse polynomial of B returns every grid point to its pixel as well as that
//     of A does for the same point, or within MAX_INVERSE_ROUND_TRIP_PIX, and sky2xy
//     reports no projection failure ("offscale") for B.
// The pairs must cover every cell of both grids with at least MIN_PAIRS_PER_CELL pairs,
// so that no part of the frame goes unchecked.
//
// Validated against held-out Gaia DR2 stars (G 12.5-15.5, not in the Tycho-2-based index
// files the solutions were fitted to), with UCAC5 as the catalog (2026-12-19): on 34
// wide-field frames (NMW-TexasTech 15.9x10.6 deg, NMW-STL 15.6x10.4 deg) the verdict on
// rule 1 agreed with the held-out stars on all 29 frames that had enough of them, and the
// per-cell differences of rule 2 matched theirs. On 94 frames solved end to end
// (78 NMW-TexasTech, 6 NMW-STL, 10 NMW) all four rules accepted B on 10; on the 7 of them
// with held-out stars none of the four statistics got worse (systematic RMS -0.04 to
// -0.17 arcsec). Rule 1 alone would have accepted 50, 40 of them with a 5x5 cell worse by
// 0.07-1.0 arcsec.
//
// Every non-comment line of the catalog except its column header must be a valid star,
// and the catalog must end with the #END# line; any malformed line of any input file
// makes the comparison impossible rather than being skipped.
//
// Exit codes: 0 - B is not worse than A; 1 - B is worse; 2 - the comparison is not
// possible (bad or incomplete input, too few pairs, a part of the frame without pairs).
// The caller should keep solution A for both 1 and 2.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

// A catalog star is paired only if no other catalog star is within this radius...
#define ISOLATION_RADIUS_PIX 3.0
// ... and it is itself within this radius (through solution A)
#define MATCH_RADIUS_PIX 1.0
// Only catalog stars brighter than this are paired: the stars of the plate-solve
// SExtractor pass reach G ~ 12.5 on 16 deg TTU frames
#define PAIR_MAG_LIMIT 13.5
// The smallest number of pairs on the validation frames was 1039 (NMW-STL)
#define MIN_PAIRS 500
// Every cell of both grids needs this many pairs
#define MIN_PAIRS_PER_CELL 20
// Rule 2: the allowed increase of a cell's systematic error, in units of the
// uncertainty of its median. The uncertainty is that of a median of the cell's pairs,
// 1.2533 sigma / sqrt(n), with sigma from the MAD of the A offsets; on the 16 deg TTU
// frames it is 0.02-0.04 arcsec, as a split-half test of the pairs confirmed.
#define CELL_TOLERANCE_SIGMA 3.0
// ... but at most this (pixels): 0.12 arcsec on 6 arcsec/pix TTU frames, 0.28 on 14 arcsec/pix STL
#define MAX_CELL_TOLERANCE_PIX 0.02
// Rule 3
#define MAX_GRID_SHIFT_PIX 1.0
// Rule 4
#define MAX_INVERSE_ROUND_TRIP_PIX 0.1
// Two position lists must describe the same points to this accuracy (pixels)
#define XY_TOLERANCE_PIX 0.01
// Sanity limit for pixel coordinates
#define MAX_ABS_PIXEL_COORDINATE 1.0e7

struct position {
 double ra;
 double dec;
 double x;
 double y;
};

struct statistics {
 double median;
 double worst_3x3_cell;
 double systematic_rms_5x5;
 double systematic_max_5x5;
 double cell_systematic[25];
 double cell_sigma[25];
 int cell_n[25];
 int cell3_n[9];
};

// the sort keys of the catalog grid, for qsort() which has no context argument
static double *grid_keys_for_sort= NULL;

static int compare_index_by_grid_key( const void *a, const void *b ) {
 double ka, kb;
 ka= grid_keys_for_sort[*(const int *)a];
 kb= grid_keys_for_sort[*(const int *)b];
 if ( ka < kb )
  return -1;
 if ( ka > kb )
  return 1;
 return 0;
}

static int compare_doubles( const void *a, const void *b ) {
 double da, db;
 da= *(const double *)a;
 db= *(const double *)b;
 if ( da < db )
  return -1;
 if ( da > db )
  return 1;
 return 0;
}

// median of n values; sorts the array in place
static double median_in_place( double *values, int n ) {
 if ( n < 1 )
  return 0.0;
 qsort( values, (size_t)n, sizeof( double ), compare_doubles );
 if ( n % 2 == 1 )
  return values[n / 2];
 return 0.5 * ( values[n / 2 - 1] + values[n / 2] );
}

// median absolute deviation from the median; sorts the array in place
static double mad_in_place( double *values, int n ) {
 double m;
 int i;
 if ( n < 1 )
  return 0.0;
 m= median_in_place( values, n );
 for ( i= 0; i < n; i++ )
  values[i]= fabs( values[i] - m );
 return median_in_place( values, n );
}

// true for a finite value inside [lo, hi]; written so that NaN fails
static int value_in_range( double v, double lo, double hi ) {
 if ( v >= lo && v <= hi )
  return 1;
 return 0;
}

// gnomonic projection around (ra0, dec0); xi and eta in arcsec; returns 0 if the point
// is more than 80 deg away from the projection centre
static int tangent_plane( double ra_deg, double dec_deg, double ra0_deg, double dec0_deg, double *xi, double *eta ) {
 double ra, dec, ra0, dec0, cosc;
 ra= ra_deg * M_PI / 180.0;
 dec= dec_deg * M_PI / 180.0;
 ra0= ra0_deg * M_PI / 180.0;
 dec0= dec0_deg * M_PI / 180.0;
 cosc= sin( dec0 ) * sin( dec ) + cos( dec0 ) * cos( dec ) * cos( ra - ra0 );
 if ( !( cosc >= 0.17 ) )
  return 0;
 ( *xi )= cos( dec ) * sin( ra - ra0 ) / cosc * 180.0 / M_PI * 3600.0;
 ( *eta )= ( cos( dec0 ) * sin( dec ) - sin( dec0 ) * cos( dec ) * cos( ra - ra0 ) ) / cosc * 180.0 / M_PI * 3600.0;
 return 1;
}

static double grid_key( long cx, long cy ) {
 return ( (double)cx + 1.0e6 ) * 2.0e6 + ( (double)cy + 1.0e6 );
}

// offset of a position from a reference position, arcsec, in the local (RA cos Dec, Dec) frame
static void offset_arcsec( double ra, double dec, double ref_ra, double ref_dec, double *dx, double *dy ) {
 double dra;
 dra= ra - ref_ra;
 while ( dra > 180.0 )
  dra-= 360.0;
 while ( dra < -180.0 )
  dra+= 360.0;
 ( *dx )= dra * cos( ref_dec * M_PI / 180.0 ) * 3600.0;
 ( *dy )= ( dec - ref_dec ) * 3600.0;
}

static int line_is_blank( const char *line ) {
 while ( *line != '\0' ) {
  if ( *line != ' ' && *line != '\t' && *line != '\n' && *line != '\r' )
   return 0;
  line++;
 }
 return 1;
}

// Read xy2sky -d output ("RA Dec J2000 x y") or, with inverse=1, sky2xy -j output
// ("RA Dec J2000 -> x y"). Every non-blank line must be a valid position: returns the
// number of positions, or -1 on any error.
static int read_positions( const char *filename, int inverse, struct position **positions ) {
 FILE *f;
 char line[1024];
 char system_name[64];
 char arrow[16];
 int n, allocated, nfields, bad;
 struct position *p;
 struct position *tmp;
 double ra, dec, x, y;
 ( *positions )= NULL;
 f= fopen( filename, "r" );
 if ( NULL == f ) {
  fprintf( stderr, "ERROR: cannot open %s\n", filename );
  return -1;
 }
 n= 0;
 bad= 0;
 allocated= 4096;
 p= malloc( (size_t)allocated * sizeof( struct position ) );
 if ( NULL == p ) {
  fclose( f );
  fprintf( stderr, "ERROR allocating memory\n" );
  return -1;
 }
 while ( NULL != fgets( line, sizeof( line ), f ) ) {
  if ( line_is_blank( line ) )
   continue;
  if ( 1 == inverse ) {
   nfields= sscanf( line, "%lf %lf %63s %15s %lf %lf", &ra, &dec, system_name, arrow, &x, &y );
   // sky2xy marks a projection failure with "offscale" (a point off the image is
   // marked "off image" and still has valid pixel coordinates)
   if ( nfields != 6 || 0 != strcmp( arrow, "->" ) || NULL != strstr( line, "offscale" ) ) {
    bad= 1;
    break;
   }
  } else {
   nfields= sscanf( line, "%lf %lf %63s %lf %lf", &ra, &dec, system_name, &x, &y );
   if ( nfields != 5 ) {
    bad= 1;
    break;
   }
  }
  if ( !value_in_range( ra, 0.0, 360.0 ) || !value_in_range( dec, -90.0, 90.0 ) || !value_in_range( x, -MAX_ABS_PIXEL_COORDINATE, MAX_ABS_PIXEL_COORDINATE ) || !value_in_range( y, -MAX_ABS_PIXEL_COORDINATE, MAX_ABS_PIXEL_COORDINATE ) ) {
   bad= 1;
   break;
  }
  if ( n == allocated ) {
   if ( allocated > 50000000 ) {
    bad= 1;
    break;
   }
   allocated*= 2;
   tmp= realloc( p, (size_t)allocated * sizeof( struct position ) );
   if ( NULL == tmp ) {
    bad= 1;
    break;
   }
   p= tmp;
  }
  p[n].ra= ra;
  p[n].dec= dec;
  p[n].x= x;
  p[n].y= y;
  n++;
 }
 if ( 0 != ferror( f ) )
  bad= 1;
 fclose( f );
 if ( 1 == bad ) {
  fprintf( stderr, "ERROR: %s holds a line that is not a valid position\n", filename );
  free( p );
  return -1;
 }
 ( *positions )= p;
 return n;
}

// Two position lists (or a list and its round trip) describe the same pixels
static int same_pixels( const struct position *a, const struct position *b, int n, double tolerance ) {
 int i;
 for ( i= 0; i < n; i++ ) {
  if ( !( fabs( a[i].x - b[i].x ) <= tolerance && fabs( a[i].y - b[i].y ) <= tolerance ) )
   return 0;
 }
 return 1;
}

// the pixel distance between a grid point and its round trip through an inverse polynomial
static double pixel_distance( const struct position *a, const struct position *b ) {
 return sqrt( ( a->x - b->x ) * ( a->x - b->x ) + ( a->y - b->y ) * ( a->y - b->y ) );
}

// the angular distance between two positions, arcsec
static double angular_distance_arcsec( double ra1, double dec1, double ra2, double dec2 ) {
 double s1, s2, h;
 s1= sin( ( dec2 - dec1 ) * M_PI / 360.0 );
 s2= sin( ( ra2 - ra1 ) * M_PI / 360.0 );
 h= s1 * s1 + cos( dec1 * M_PI / 180.0 ) * cos( dec2 * M_PI / 180.0 ) * s2 * s2;
 if ( h > 1.0 )
  h= 1.0;
 return 2.0 * asin( sqrt( h ) ) * 180.0 / M_PI * 3600.0;
}

// strict conversion of a command-line number; returns 0 on success
static int parse_number( const char *text, double *value ) {
 char *end;
 ( *value )= strtod( text, &end );
 if ( end == text || *end != '\0' )
  return 1;
 return 0;
}

static int cell_index( double coordinate, double size, int ncells ) {
 int c;
 // SExtractor pixel coordinates start at 1
 c= (int)floor( (double)ncells * ( coordinate - 1.0 ) / size );
 if ( c < 0 )
  c= 0;
 if ( c > ncells - 1 )
  c= ncells - 1;
 return c;
}

// statistics of one solution over the pairs; returns 0 on success
// pos - positions through the solution being measured; pix - those through solution A,
// whose pixel coordinates place each pair in its cell for both solutions alike
static int solution_statistics( const struct position *pos, const struct position *pix, const int *pair_star, const int *pair_cat, int npairs,
                                const double *cat_ra, const double *cat_dec, double width, double height, struct statistics *s ) {
 double *dx;
 double *dy;
 double *r;
 double *cell_values;
 double *cell_values_y;
 double cell_median, sum_sq, mx, my, v, sigma;
 int *cell3;
 int *cell5;
 int i, c, n, nfilled;
 dx= malloc( (size_t)npairs * sizeof( double ) );
 dy= malloc( (size_t)npairs * sizeof( double ) );
 r= malloc( (size_t)npairs * sizeof( double ) );
 cell_values= malloc( (size_t)npairs * sizeof( double ) );
 cell_values_y= malloc( (size_t)npairs * sizeof( double ) );
 cell3= malloc( (size_t)npairs * sizeof( int ) );
 cell5= malloc( (size_t)npairs * sizeof( int ) );
 if ( NULL == dx || NULL == dy || NULL == r || NULL == cell_values || NULL == cell_values_y || NULL == cell3 || NULL == cell5 ) {
  fprintf( stderr, "ERROR allocating memory\n" );
  free( dx );
  free( dy );
  free( r );
  free( cell_values );
  free( cell_values_y );
  free( cell3 );
  free( cell5 );
  return 1;
 }
 for ( i= 0; i < npairs; i++ ) {
  offset_arcsec( pos[pair_star[i]].ra, pos[pair_star[i]].dec, cat_ra[pair_cat[i]], cat_dec[pair_cat[i]], &dx[i], &dy[i] );
  r[i]= sqrt( dx[i] * dx[i] + dy[i] * dy[i] );
  cell3[i]= cell_index( pix[pair_star[i]].y, height, 3 ) * 3 + cell_index( pix[pair_star[i]].x, width, 3 );
  cell5[i]= cell_index( pix[pair_star[i]].y, height, 5 ) * 5 + cell_index( pix[pair_star[i]].x, width, 5 );
 }
 // the median over all pairs
 for ( i= 0; i < npairs; i++ )
  cell_values[i]= r[i];
 s->median= median_in_place( cell_values, npairs );
 // the worst cell of the 3x3 grid
 s->worst_3x3_cell= 0.0;
 for ( c= 0; c < 9; c++ ) {
  n= 0;
  for ( i= 0; i < npairs; i++ ) {
   if ( cell3[i] == c ) {
    cell_values[n]= r[i];
    n++;
   }
  }
  s->cell3_n[c]= n;
  if ( n < 1 )
   continue;
  cell_median= median_in_place( cell_values, n );
  if ( cell_median > s->worst_3x3_cell )
   s->worst_3x3_cell= cell_median;
 }
 // the systematic error over the 5x5 grid, and the uncertainty of each cell median
 sum_sq= 0.0;
 nfilled= 0;
 s->systematic_max_5x5= 0.0;
 for ( c= 0; c < 25; c++ ) {
  n= 0;
  for ( i= 0; i < npairs; i++ ) {
   if ( cell5[i] == c ) {
    cell_values[n]= dx[i];
    cell_values_y[n]= dy[i];
    n++;
   }
  }
  s->cell_n[c]= n;
  s->cell_systematic[c]= 0.0;
  s->cell_sigma[c]= 0.0;
  if ( n < 1 )
   continue;
  nfilled++;
  mx= median_in_place( cell_values, n );
  my= median_in_place( cell_values_y, n );
  v= sqrt( mx * mx + my * my );
  s->cell_systematic[c]= v;
  // the MAD-based sigma of the two offset components, then that of their median
  sigma= 1.4826 * 0.5 * ( mad_in_place( cell_values, n ) + mad_in_place( cell_values_y, n ) );
  s->cell_sigma[c]= 1.2533 * sigma / sqrt( (double)n );
  sum_sq+= v * v;
  if ( v > s->systematic_max_5x5 )
   s->systematic_max_5x5= v;
 }
 s->systematic_rms_5x5= 0.0;
 if ( nfilled > 0 )
  s->systematic_rms_5x5= sqrt( sum_sq / (double)nfilled );
 free( dx );
 free( dy );
 free( r );
 free( cell_values );
 free( cell_values_y );
 free( cell3 );
 free( cell5 );
 return 0;
}

int main( int argc, char **argv ) {
 FILE *f;
 char line[2048];
 char source_id[256];
 double r_dummy, ra, dec, mag, width, height, scale, isolation_radius, match_radius;
 double ra0, dec0, ux, uy, uz, norm, xi, eta, d, best_distance, key;
 double grid_shift, grid_shift_max, round_trip_a, round_trip_b, rt_a, rt_b, excess, worst_excess, tolerance, cell_tolerance, increase, largest_increase;
 double xmin, xmax, ymin, ymax;
 double *cat_ra;
 double *cat_dec;
 double *cat_mag;
 double *cat_xi;
 double *cat_eta;
 double *cat_key;
 double *sorted_keys;
 double *dtmp;
 int *cat_order;
 int *cat_uses;
 int *pair_star;
 int *pair_cat;
 int ncat, allocated, nfields, na, nb, nga, ngb, ngai, ngbi, i, k, npairs, nkept, nnear, best, lo, hi, mid, j, end_seen, header_seen, bad_line;
 int worst_cell, largest_increase_cell, min_cell_n, aggregate_not_worse, cells_not_worse, inverse_ok;
 long cx, cy, dcx, dcy;
 struct position *pos_a;
 struct position *pos_b;
 struct position *grid_a;
 struct position *grid_b;
 struct position *grid_a_inverse;
 struct position *grid_b_inverse;
 struct statistics sa, sb;

 if ( argc != 11 ) {
  fprintf( stderr, "Usage: %s catalog.txt stars_A.txt stars_B.txt grid_A.txt grid_B.txt grid_A_inverse.txt grid_B_inverse.txt image_width image_height pixel_scale_arcsec\n", argv[0] );
  printf( "VERDICT: CANNOT_COMPARE bad arguments\n" );
  return 2;
 }
 if ( 0 != parse_number( argv[8], &width ) || 0 != parse_number( argv[9], &height ) || 0 != parse_number( argv[10], &scale ) || !value_in_range( width, 10.0, 1.0e6 ) || !value_in_range( height, 10.0, 1.0e6 ) || !value_in_range( scale, 1.0e-3, 3600.0 ) ) {
  fprintf( stderr, "ERROR: bad image size or pixel scale: %s %s %s\n", argv[8], argv[9], argv[10] );
  printf( "VERDICT: CANNOT_COMPARE bad arguments\n" );
  return 2;
 }
 isolation_radius= ISOLATION_RADIUS_PIX * scale;
 match_radius= MATCH_RADIUS_PIX * scale;

 // the position lists
 na= read_positions( argv[2], 0, &pos_a );
 nb= read_positions( argv[3], 0, &pos_b );
 nga= read_positions( argv[4], 0, &grid_a );
 ngb= read_positions( argv[5], 0, &grid_b );
 ngai= read_positions( argv[6], 1, &grid_a_inverse );
 ngbi= read_positions( argv[7], 1, &grid_b_inverse );
 if ( na < MIN_PAIRS || nb != na ) {
  fprintf( stderr, "ERROR: the star position lists %s and %s hold %d and %d stars\n", argv[2], argv[3], na, nb );
  printf( "VERDICT: CANNOT_COMPARE star position lists\n" );
  return 2;
 }
 if ( nga < 9 || ngb != nga || ngai != nga || ngbi != nga ) {
  fprintf( stderr, "ERROR: the grid lists hold %d, %d, %d and %d points\n", nga, ngb, ngai, ngbi );
  printf( "VERDICT: CANNOT_COMPARE grid lists\n" );
  return 2;
 }
 if ( 0 == same_pixels( pos_a, pos_b, na, XY_TOLERANCE_PIX ) || 0 == same_pixels( grid_a, grid_b, nga, XY_TOLERANCE_PIX ) ) {
  fprintf( stderr, "ERROR: the lists of solutions A and B describe different pixels\n" );
  printf( "VERDICT: CANNOT_COMPARE position lists\n" );
  return 2;
 }

 // the grid has to reach the corners of the image
 xmin= ymin= 1.0e30;
 xmax= ymax= -1.0e30;
 for ( i= 0; i < nga; i++ ) {
  if ( grid_a[i].x < xmin )
   xmin= grid_a[i].x;
  if ( grid_a[i].x > xmax )
   xmax= grid_a[i].x;
  if ( grid_a[i].y < ymin )
   ymin= grid_a[i].y;
  if ( grid_a[i].y > ymax )
   ymax= grid_a[i].y;
 }
 if ( !( xmin <= 1.5 && ymin <= 1.5 && xmax >= width - 0.5 && ymax >= height - 0.5 ) ) {
  fprintf( stderr, "ERROR: the grid does not cover the image\n" );
  printf( "VERDICT: CANNOT_COMPARE grid lists\n" );
  return 2;
 }
 // rule 3: the shift between the two solutions over the whole image
 grid_shift_max= 0.0;
 for ( i= 0; i < nga; i++ ) {
  grid_shift= angular_distance_arcsec( grid_a[i].ra, grid_a[i].dec, grid_b[i].ra, grid_b[i].dec ) / scale;
  if ( !( grid_shift <= grid_shift_max ) )
   grid_shift_max= grid_shift; // also turns a NaN into the result
 }
 // rule 4: the round trip through the inverse polynomials, point by point. The inverse
 // lists must echo the positions they were made from.
 round_trip_a= round_trip_b= 0.0;
 inverse_ok= 1;
 for ( i= 0; i < nga; i++ ) {
  if ( !( angular_distance_arcsec( grid_a[i].ra, grid_a[i].dec, grid_a_inverse[i].ra, grid_a_inverse[i].dec ) < 0.01 ) || !( angular_distance_arcsec( grid_b[i].ra, grid_b[i].dec, grid_b_inverse[i].ra, grid_b_inverse[i].dec ) < 0.01 ) ) {
   fprintf( stderr, "ERROR: the inverse grid lists do not match the forward ones (point %d)\n", i + 1 );
   printf( "VERDICT: CANNOT_COMPARE grid lists\n" );
   return 2;
  }
  rt_a= pixel_distance( &grid_a[i], &grid_a_inverse[i] );
  rt_b= pixel_distance( &grid_b[i], &grid_b_inverse[i] );
  if ( !( rt_a <= round_trip_a ) )
   round_trip_a= rt_a;
  if ( !( rt_b <= round_trip_b ) )
   round_trip_b= rt_b;
  if ( !( rt_b <= rt_a || rt_b <= MAX_INVERSE_ROUND_TRIP_PIX ) )
   inverse_ok= 0;
 }

 // the projection centre: the mean direction of the stars through solution A
 ux= uy= uz= 0.0;
 for ( i= 0; i < na; i++ ) {
  ux+= cos( pos_a[i].dec * M_PI / 180.0 ) * cos( pos_a[i].ra * M_PI / 180.0 );
  uy+= cos( pos_a[i].dec * M_PI / 180.0 ) * sin( pos_a[i].ra * M_PI / 180.0 );
  uz+= sin( pos_a[i].dec * M_PI / 180.0 );
 }
 norm= sqrt( ux * ux + uy * uy + uz * uz );
 if ( !( norm > 0.0 ) ) {
  printf( "VERDICT: CANNOT_COMPARE position lists\n" );
  return 2;
 }
 dec0= asin( uz / norm ) * 180.0 / M_PI;
 ra0= atan2( uy, ux ) * 180.0 / M_PI;
 if ( ra0 < 0.0 )
  ra0+= 360.0;

 // the catalog; it must end with the #END# line of a complete search
 f= fopen( argv[1], "r" );
 if ( NULL == f ) {
  fprintf( stderr, "ERROR: cannot open %s\n", argv[1] );
  printf( "VERDICT: CANNOT_COMPARE catalog\n" );
  return 2;
 }
 ncat= 0;
 end_seen= 0;
 header_seen= 0;
 bad_line= 0;
 allocated= 65536;
 cat_ra= malloc( (size_t)allocated * sizeof( double ) );
 cat_dec= malloc( (size_t)allocated * sizeof( double ) );
 cat_mag= malloc( (size_t)allocated * sizeof( double ) );
 cat_xi= malloc( (size_t)allocated * sizeof( double ) );
 cat_eta= malloc( (size_t)allocated * sizeof( double ) );
 if ( NULL == cat_ra || NULL == cat_dec || NULL == cat_mag || NULL == cat_xi || NULL == cat_eta ) {
  fprintf( stderr, "ERROR allocating memory\n" );
  fclose( f );
  printf( "VERDICT: CANNOT_COMPARE memory\n" );
  return 2;
 }
 while ( NULL != fgets( line, sizeof( line ), f ) ) {
  if ( line_is_blank( line ) )
   continue;
  // nothing may follow the end marker
  if ( 1 == end_seen ) {
   bad_line= 1;
   break;
  }
  if ( 0 == strncmp( line, "#END#", 5 ) && line_is_blank( line + 5 ) ) {
   end_seen= 1;
   continue;
  }
  if ( line[0] == '#' )
   continue;
  // the column header, once
  if ( 0 == header_seen && 1 == sscanf( line, "%255s", source_id ) && 0 == strcmp( source_id, "_r" ) ) {
   header_seen= 1;
   continue;
  }
  mag= 99.0;
  nfields= sscanf( line, "%lf %255s %lf %lf %lf", &r_dummy, source_id, &ra, &dec, &mag );
  if ( nfields < 4 || !value_in_range( ra, 0.0, 360.0 ) || !value_in_range( dec, -90.0, 90.0 ) ) {
   bad_line= 1;
   break;
  }
  // no usable magnitude: still a neighbour, never paired
  if ( nfields < 5 || !value_in_range( mag, -5.0, 30.0 ) )
   mag= 99.0;
  if ( 0 == tangent_plane( ra, dec, ra0, dec0, &xi, &eta ) )
   continue;
  if ( ncat == allocated ) {
   if ( allocated > 50000000 ) {
    fprintf( stderr, "ERROR: too many catalog stars\n" );
    fclose( f );
    printf( "VERDICT: CANNOT_COMPARE catalog\n" );
    return 2;
   }
   allocated*= 2;
   dtmp= realloc( cat_ra, (size_t)allocated * sizeof( double ) );
   if ( NULL != dtmp ) {
    cat_ra= dtmp;
    dtmp= realloc( cat_dec, (size_t)allocated * sizeof( double ) );
   }
   if ( NULL != dtmp ) {
    cat_dec= dtmp;
    dtmp= realloc( cat_mag, (size_t)allocated * sizeof( double ) );
   }
   if ( NULL != dtmp ) {
    cat_mag= dtmp;
    dtmp= realloc( cat_xi, (size_t)allocated * sizeof( double ) );
   }
   if ( NULL != dtmp ) {
    cat_xi= dtmp;
    dtmp= realloc( cat_eta, (size_t)allocated * sizeof( double ) );
   }
   if ( NULL == dtmp ) {
    fprintf( stderr, "ERROR allocating memory\n" );
    fclose( f );
    printf( "VERDICT: CANNOT_COMPARE memory\n" );
    return 2;
   }
   cat_eta= dtmp;
  }
  cat_ra[ncat]= ra;
  cat_dec[ncat]= dec;
  cat_mag[ncat]= mag;
  cat_xi[ncat]= xi;
  cat_eta[ncat]= eta;
  ncat++;
 }
 if ( 0 != ferror( f ) || 1 == bad_line )
  end_seen= 0;
 fclose( f );
 if ( 0 == end_seen || 0 == header_seen || ncat < MIN_PAIRS ) {
  fprintf( stderr, "ERROR: the catalog %s is incomplete or holds only %d stars\n", argv[1], ncat );
  printf( "VERDICT: CANNOT_COMPARE catalog\n" );
  return 2;
 }

 // a grid of cells as large as the isolation radius: sort the catalog by cell
 cat_key= malloc( (size_t)ncat * sizeof( double ) );
 sorted_keys= malloc( (size_t)ncat * sizeof( double ) );
 cat_order= malloc( (size_t)ncat * sizeof( int ) );
 cat_uses= calloc( (size_t)ncat, sizeof( int ) );
 pair_star= malloc( (size_t)na * sizeof( int ) );
 pair_cat= malloc( (size_t)na * sizeof( int ) );
 if ( NULL == cat_key || NULL == sorted_keys || NULL == cat_order || NULL == cat_uses || NULL == pair_star || NULL == pair_cat ) {
  fprintf( stderr, "ERROR allocating memory\n" );
  printf( "VERDICT: CANNOT_COMPARE memory\n" );
  return 2;
 }
 for ( i= 0; i < ncat; i++ ) {
  cat_key[i]= grid_key( (long)floor( cat_xi[i] / isolation_radius ), (long)floor( cat_eta[i] / isolation_radius ) );
  cat_order[i]= i;
 }
 grid_keys_for_sort= cat_key;
 qsort( cat_order, (size_t)ncat, sizeof( int ), compare_index_by_grid_key );
 for ( i= 0; i < ncat; i++ )
  sorted_keys[i]= cat_key[cat_order[i]];

 // pair each star (through solution A) with its only catalog neighbour
 npairs= 0;
 for ( i= 0; i < na; i++ ) {
  if ( 0 == tangent_plane( pos_a[i].ra, pos_a[i].dec, ra0, dec0, &xi, &eta ) )
   continue;
  cx= (long)floor( xi / isolation_radius );
  cy= (long)floor( eta / isolation_radius );
  nnear= 0;
  best= -1;
  best_distance= isolation_radius;
  for ( dcx= -1; dcx <= 1; dcx++ ) {
   for ( dcy= -1; dcy <= 1; dcy++ ) {
    key= grid_key( cx + dcx, cy + dcy );
    // the first sorted entry with this key
    lo= 0;
    hi= ncat;
    while ( lo < hi ) {
     mid= lo + ( hi - lo ) / 2;
     if ( sorted_keys[mid] < key )
      lo= mid + 1;
     else
      hi= mid;
    }
    for ( j= lo; j < ncat && sorted_keys[j] == key; j++ ) {
     k= cat_order[j];
     d= sqrt( ( cat_xi[k] - xi ) * ( cat_xi[k] - xi ) + ( cat_eta[k] - eta ) * ( cat_eta[k] - eta ) );
     if ( d < isolation_radius ) {
      nnear++;
      if ( d < best_distance ) {
       best_distance= d;
       best= k;
      }
     }
    }
   }
  }
  if ( nnear != 1 || best < 0 )
   continue;
  if ( !( best_distance < match_radius ) || !( cat_mag[best] <= PAIR_MAG_LIMIT ) )
   continue;
  pair_star[npairs]= i;
  pair_cat[npairs]= best;
  cat_uses[best]++;
  npairs++;
 }
 // one-to-one: drop every pair whose catalog star is claimed by another star too
 nkept= 0;
 for ( i= 0; i < npairs; i++ ) {
  if ( cat_uses[pair_cat[i]] != 1 )
   continue;
  pair_star[nkept]= pair_star[i];
  pair_cat[nkept]= pair_cat[i];
  nkept++;
 }
 npairs= nkept;
 printf( "%d catalog stars, %d stars, %d isolated one-to-one pairs\n", ncat, na, npairs );
 if ( npairs < MIN_PAIRS ) {
  printf( "VERDICT: CANNOT_COMPARE too few pairs\n" );
  return 2;
 }

 if ( 0 != solution_statistics( pos_a, pos_a, pair_star, pair_cat, npairs, cat_ra, cat_dec, width, height, &sa ) || 0 != solution_statistics( pos_b, pos_a, pair_star, pair_cat, npairs, cat_ra, cat_dec, width, height, &sb ) ) {
  printf( "VERDICT: CANNOT_COMPARE memory\n" );
  return 2;
 }
 printf( "solution A: median %.3f worst_3x3_cell %.3f systematic_rms_5x5 %.3f systematic_max_5x5 %.3f arcsec\n", sa.median, sa.worst_3x3_cell, sa.systematic_rms_5x5, sa.systematic_max_5x5 );
 printf( "solution B: median %.3f worst_3x3_cell %.3f systematic_rms_5x5 %.3f systematic_max_5x5 %.3f arcsec\n", sb.median, sb.worst_3x3_cell, sb.systematic_rms_5x5, sb.systematic_max_5x5 );

 // rule 2: the change of each cell's systematic error against the tolerance of that cell
 worst_cell= 0;
 worst_excess= -1.0e30;
 tolerance= 0.0;
 largest_increase_cell= 0;
 largest_increase= -1.0e30;
 min_cell_n= npairs;
 for ( i= 0; i < 25; i++ ) {
  if ( sa.cell_n[i] < min_cell_n )
   min_cell_n= sa.cell_n[i];
  cell_tolerance= CELL_TOLERANCE_SIGMA * sa.cell_sigma[i];
  if ( !( cell_tolerance <= MAX_CELL_TOLERANCE_PIX * scale ) )
   cell_tolerance= MAX_CELL_TOLERANCE_PIX * scale;
  increase= sb.cell_systematic[i] - sa.cell_systematic[i];
  excess= increase - cell_tolerance;
  if ( !( increase <= largest_increase ) ) {
   largest_increase= increase;
   largest_increase_cell= i;
  }
  if ( !( excess <= worst_excess ) ) {
   worst_excess= excess;
   worst_cell= i;
   tolerance= cell_tolerance;
  }
 }
 for ( i= 0; i < 9; i++ ) {
  if ( sa.cell3_n[i] < min_cell_n )
   min_cell_n= sa.cell3_n[i];
 }
 printf( "largest increase of a 5x5 cell systematic error: %+.3f arcsec (row %d column %d, from %.3f to %.3f); fewest pairs in a cell %d\n",
         largest_increase, largest_increase_cell / 5 + 1, largest_increase_cell % 5 + 1, sa.cell_systematic[largest_increase_cell], sb.cell_systematic[largest_increase_cell], min_cell_n );
 printf( "closest cell to its limit: %+.3f arcsec over its allowed %+.3f (row %d column %d)\n", worst_excess, tolerance, worst_cell / 5 + 1, worst_cell % 5 + 1 );
 printf( "largest shift of B from A over the image %.3f pix (allowed %.3f); inverse round trip A %.3f B %.3f pix\n", grid_shift_max, MAX_GRID_SHIFT_PIX, round_trip_a, round_trip_b );

 // the pairs are the same for both solutions, so are the cell counts
 if ( min_cell_n < MIN_PAIRS_PER_CELL ) {
  printf( "VERDICT: CANNOT_COMPARE a part of the image has only %d pairs\n", min_cell_n );
  return 2;
 }
 aggregate_not_worse= 0;
 if ( sb.median <= sa.median && sb.worst_3x3_cell <= sa.worst_3x3_cell && sb.systematic_rms_5x5 <= sa.systematic_rms_5x5 && sb.systematic_max_5x5 <= sa.systematic_max_5x5 )
  aggregate_not_worse= 1;
 cells_not_worse= 0;
 if ( worst_excess <= 0.0 )
  cells_not_worse= 1;
 printf( "checks: overall %s, every cell %s, shift %s, inverse %s\n",
         ( 1 == aggregate_not_worse ) ? "not_worse" : "WORSE",
         ( 1 == cells_not_worse ) ? "not_worse" : "WORSE",
         ( grid_shift_max <= MAX_GRID_SHIFT_PIX ) ? "ok" : "TOO_LARGE",
         ( 1 == inverse_ok ) ? "ok" : "WORSE" );
 if ( 1 == aggregate_not_worse && 1 == cells_not_worse && grid_shift_max <= MAX_GRID_SHIFT_PIX && 1 == inverse_ok ) {
  printf( "VERDICT: B_NOT_WORSE\n" );
  return 0;
 }
 printf( "VERDICT: B_WORSE\n" );
 return 1;
}
