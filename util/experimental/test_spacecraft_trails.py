#!/usr/bin/env python3
"""Independent integrations of moving stars and a real Spektr-R discovery pair.

spektr_r_uma02.fits.gz preserves unresampled 96 x 96 pixel crops from
the 2026-01-21 NMW-TexasTech UMa-02 Q1 images 0328 and 0329 with the
original astrometric solution shifted to the crop. XORGSUBF and YORGSUBF
are zero-based offsets. The frozen star registration and seeing are
from the surrounding field. Each GAIA extension gives the registered
one-based X, Y and G of nearby Gaia DR2 stars for the actual masks.
Gaia data from ESA's Gaia mission and the DPAC consortium.
"""
from pathlib import Path
import unittest

from astropy.io import fits
from astropy.wcs import WCS
import numpy as np

from spacecraft_trails import _fading_profile, fit_trail


UMA = Path(__file__).with_name('spektr_r_uma02.fits.gz')


def inject(data, center, vector, peak=260., gradient=.3, sigma=1.):
    """Sample short steps of a moving Gaussian, independently of the fitter."""
    length = np.linalg.norm(vector)
    n = int(4*length)+5
    strength = peak*length/(sigma*np.sqrt(2*np.pi)*n)
    image = data.astype(float)
    for t in (np.arange(n)+.5)/n-.5:
        x, y = center+t*vector
        i, j = np.rint([x, y]).astype(int)
        v, u = np.ogrid[j-6:j+7, i-6:i+7]
        psf = np.exp(-.5*((u-x)**2+(v-y)**2)/sigma**2)
        image[j-6:j+7, i-6:i+7] += strength*(1+2*gradient*t)*psf
    return image


class ResolvedTrailTest(unittest.TestCase):
    def setUp(self):
        self.data = np.random.default_rng(12).normal(1000, 10, (330, 330))
        self.bad = np.zeros(self.data.shape, bool)
        self.center = np.array([165.7, 166.3])
        self.trail = np.array([48., -36.])

    def fit(self, image, stars=(), shift=(0, 0), search=8.):
        return fit_trail(image, self.center+shift, self.trail, stars,
                         np.full(len(stars), 14.), 1., self.bad, search_px=search)

    def test_equal_endpoint_weight_with_brightness_gradient(self):
        for length in (5., 25., 80., 150.):
            with self.subTest(length=length):
                vector = np.array([.8, .6])*length
                self.trail = vector+[.75, -.8]
                image = inject(self.data, self.center, vector, gradient=.4)
                row = self.fit(image, shift=(-5., 2.))
                self.assertEqual(row['status'], 'candidate', row)
                np.testing.assert_allclose(row['detector_xy'], self.center, atol=.2)
                np.testing.assert_allclose(row['measured_trail_xy'], vector, atol=.35)
                ends = np.asarray(row['endpoints_xy'])
                np.testing.assert_allclose(ends.mean(axis=0), row['detector_xy'])
                errors = np.array(row['endpoint_errors_px'])
                self.assertTrue(np.all(errors < 1))
                # Sum of marginal variances is invariant under rotation.
                mid = np.array(row['midpoint_cov_px2'])
                sweep = np.array(row['sweep_cov_px2'])
                self.assertTrue(np.all(np.linalg.eigvalsh([mid, sweep]) > 0))
                self.assertAlmostEqual(np.trace(4*mid+sweep), 2*np.sum(errors**2))
                self.assertAlmostEqual(row['snr'], row['flux']/row['noise'])
                self.assertAlmostEqual(row['flux']/length, 260/np.sqrt(2*np.pi), delta=5)

    def test_recovery_and_two_candidates(self):
        image = inject(self.data, self.center, self.trail)
        row = self.fit(image, shift=(35., 25.), search=50.)
        self.assertEqual(row['status'], 'candidate')
        np.testing.assert_allclose(row['detector_xy'], self.center, atol=.2)
        pair = inject(image, self.center+[0., 25.], self.trail)
        self.assertEqual(self.fit(pair, search=50.)['status'], 'ambiguous')

    def test_reversal_changes_order_and_slope(self):
        image = inject(self.data, self.center, self.trail)
        forward = self.fit(image)
        self.trail = -self.trail
        backward = self.fit(image)
        np.testing.assert_allclose(forward['endpoints_xy'], backward['endpoints_xy'][::-1],
                                   atol=.001)
        self.assertAlmostEqual(forward['gradient'], -backward['gradient'], delta=.001)

    def test_mask_interior_star_but_veto_endpoint_and_bad_pixels(self):
        image = inject(self.data, self.center, self.trail)
        y, x = np.indices(image.shape)
        image += 3000*np.exp(-.5*((x-self.center[0])**2+(y-self.center[1])**2))
        stars = [self.center]
        self.assertEqual(self.fit(image, stars)['status'], 'candidate')
        self.assertEqual(self.fit(image, stars+[self.center+self.trail/2])['status'], 'blended')
        self.bad[166, 166] = True
        self.assertEqual(self.fit(image, stars)['status'], 'bad_region')

    def test_blank_glint_saturation_and_missing_end(self):
        self.assertNotEqual(self.fit(self.data)['status'], 'candidate')
        y, x = np.indices(self.data.shape)
        glint = self.data + 5000*np.exp(-.5*((x-165)**2+(y-166)**2))
        self.assertNotEqual(self.fit(glint)['status'], 'candidate')
        image = inject(self.data, self.center, self.trail)
        image[166, 166] = 65535
        self.assertEqual(self.fit(image)['status'], 'saturated')
        continued = inject(self.data, self.center+self.trail*.25, 1.5*self.trail)
        self.assertNotEqual(self.fit(continued)['status'], 'candidate')

    def test_fading_trail_flux(self):
        # Compare with numerical integration of a Gaussian moving at constant
        # speed. Check the sign of the slope as well as the total flux.
        u = np.linspace(-5, 16, 211)
        t = (np.arange(5000)+.5)/5000
        for ratio in (.05, 1., 20.):
            brightness = ratio**t
            psf = np.exp(-.5*((u[:, None]-10*t)/.8)**2)
            expected = 10*np.average(psf, weights=brightness, axis=1)/(.8*np.sqrt(2*np.pi))
            profile = _fading_profile(u, 0., 10., .8, (ratio-1)/(ratio+1))
            np.testing.assert_allclose(profile, expected, atol=5.e-7)

    def test_spektr_r_uma02_pair(self):
        # Original 2026-01-21 discovery frames. The January 7-18 optical
        # orbit contains no TTU data. Only use it to locate and order the ends.
        sky = []
        with fits.open(UMA) as images:
            for i, expected in [(0, 10.36), (2, 9.70)]:
                data, h = images[i].data.astype(float), images[i].header
                cat = images[i+1].data
                stars = np.column_stack((cat['X'], cat['Y']))-1
                center = np.array([h['PREDX'], h['PREDY']])-1
                motion = np.array([h['TRAILX'], h['TRAILY']])
                row = fit_trail(data, center, motion, stars, cat['G'], h['PSFSIGMA'],
                                np.zeros(data.shape, dtype=bool))
                self.assertEqual(row['status'], 'candidate', row)
                self.assertEqual(row['brightness_model'], 'log-linear' if i == 0 else 'linear')
                self.assertAlmostEqual(row['measured_length_px'], expected, delta=.1)
                self.assertGreater(min(row['endpoint_snr']), 3)
                self.assertGreater(row['gradient'] * (-1 if i == 0 else 1), .3)
                midpoint = np.mean(row['endpoints_xy'], axis=0)
                np.testing.assert_allclose(row['detector_xy'], midpoint)
                self.assertGreater(np.linalg.norm(midpoint-center), 2.)
                pixel = midpoint-[h['SHIFTX'], h['SHIFTY']]
                sky.append(WCS(h).pixel_to_world(*pixel))
        self.assertAlmostEqual(sky[0].separation(sky[1]).arcsec, 140.7, delta=.5)
        self.assertAlmostEqual(sky[0].position_angle(sky[1]).deg, 179.55, delta=.5)

    def test_injected_trail_in_real_ttu_background(self):
        data = fits.getdata(UMA)
        cat = fits.getdata(UMA, 1)
        stars = np.column_stack((cat['X'], cat['Y']))-1
        center = np.array([47.8, 22.2])  # Away from the actual trail.
        vector = np.array([47., -6.])
        image = inject(data, center, vector, peak=800., gradient=-.2, sigma=.757)
        row = fit_trail(image, center+[1., -2.], vector+[.7, -.6], stars, cat['G'], .757,
                        np.zeros_like(image, dtype=bool))
        self.assertEqual(row['status'], 'candidate')
        np.testing.assert_allclose(row['detector_xy'], center, atol=.2)


if __name__ == '__main__':
    unittest.main()
