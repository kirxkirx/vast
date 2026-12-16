// The following line is just to make sure this file is not included twice in the code
#ifndef VAST_WPOLYFIT_INCLUDE_FILE

int wpolyfit(double *datax, double *datay, double *dataerr, int n, double *poly_coeff, double *chi2_not_reduced);

int wlinearfit(double *datax, double *datay, double *dataerr, int n, double *poly_coeff, double *chi2_not_reduced);

int robustlinefit(double *datax, double *datay, int n, double *poly_coeff);

int robustzeropointfit(double *datax, double *datay, double *dataerr, int n, double *poly_coeff);

// 1 if the first n values are all finite (neither NaN nor infinite), 0 otherwise
int fit_coefficients_are_finite(const double *values, int n);

// The macro below will tell the pre-processor that this header file is already included
#define VAST_WPOLYFIT_INCLUDE_FILE

#endif
// VAST_WPOLYFIT_INCLUDE_FILE
