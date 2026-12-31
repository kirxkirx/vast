#!/usr/bin/env python3
"""Offline tests for the TTU Spektr-R recorder."""
from datetime import datetime
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from astropy.io import fits
from astropy.wcs import WCS
import numpy as np

import record_spektr_r as rec


class SyntheticField(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.w = WCS(naxis=2)
        self.w.wcs.ctype = ['RA---TAN', 'DEC--TAN']
        self.w.wcs.crval = [0, 4]
        self.w.wcs.crpix = [201, 201]
        self.w.wcs.cdelt = [-6/3600, 6/3600]
        self.h = self.w.to_header()
        self.h.update(TELESCOP='QHY600M-TTU1', EXPTIME=20., SITELAT=33.74824,
                      SITELONG=-101.95839, QHY_LP=85000, OBJECT='Synthetic')
        self.h['DATE-AVG'] = '2026-12-28T09:00:09.900'
        # Source crosses RA zero moving north at 10 arcsec/min.
        path = self.folder / 'ephem.csv'
        self.ephem = path
        rows = ['UTC,RA_deg,Dec_deg']
        for minute in [0, 5, 10, 15]:
            ra = ((minute-5)*.00001) % 360
            rows.append(f'2026-12-28T09:{minute:02d}:10Z,{ra},{4+(minute-5)*10/3600}')
        path.write_text('\n'.join(rows))
        self.tab = rec.Ephemeris(path)
        xy = np.array([[x, y] for x in range(60, 350, 70) for y in [90, 310]])
        self.mag = np.linspace(10.5, 13, len(xy))
        self.stars = np.column_stack((self.w.all_pix2world(xy, 0), self.mag))
        self.y, self.x = np.mgrid[:400, :400]
        self.background = np.zeros((400, 400)) + 1000
        for (x, y), m in zip(xy, self.mag):
            self.background += 10**((20-m)/2.5)*self.psf(x, y)

    def psf(self, x, y):
        return np.exp(-.5*((self.x-x)**2+(self.y-y)**2))

    def image(self, minute=5, strength=300):
        path = self.folder / f'f{minute}.fits'
        self.h['DATE-OBS'] = f'2026-12-28T09:{minute:02d}:00'
        noise = np.random.default_rng(minute).normal(0, 7, self.x.shape)
        data = self.background + noise + strength*self.psf(200.25, 200+(minute-5)*10/6)
        fits.PrimaryHDU(data.astype('uint16'), self.h).writeto(path)
        return path


class RecorderTest(SyntheticField):
    def setUp(self):
        super().setUp()
        self.q1 = self.folder/'TTUQ1b1x1'/'TTUQ1_bad_region.lst'
        self.q2 = self.folder/'TTUQ2b1x1'/'TTUQ2_bad_region.lst'
        for path in (self.q1, self.q2):
            path.parent.mkdir()
            path.write_text('# example entries\n0 0\n0 0 0 0\n')

    def test_ledger(self):
        with patch.object(rec, 'gaia_stars', return_value=self.stars):
            row = rec.inspect(self.image(), self.tab, 'test', self.folder)
            weak = rec.inspect(self.image(8, 0), self.tab, 'test', self.folder)
            expired = rec.inspect(self.image(22), self.tab, 'test', self.folder)
        self.assertEqual(row['status'], 'candidate')
        self.assertTrue(row['mid_utc'].endswith('05:10.000000'))
        self.assertEqual(row['timing_offset_s'], 0)
        self.assertAlmostEqual(row['rate_as_min'], 10, places=2)
        self.assertAlmostEqual(row['east_resid_as'], -1.5, delta=.4)
        self.assertAlmostEqual(row['mag_G_like'], 13.81, delta=.1)
        self.assertEqual(weak['status'], 'weak')
        self.assertNotIn('ra_deg', weak)
        self.assertEqual(expired['status'], 'no_ephemeris')
        out = self.folder/'test.mpc'
        rec.save(out, [row, weak, expired])
        rec.save(out, [row, dict(row, status='no_ephemeris')])
        with (self.folder/'test.mpc.jsonl').open() as f:
            rows = list(map(json.loads, f))
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0]['status'], 'candidate')
        self.assertEqual(out.read_bytes(), rec.mpc_pair(row).encode('ascii'))
        # The cameras can share a midpoint. A rejected remeasurement of Q1
        # must remove its old record without removing the Q2 pair.
        q2 = dict(row, camera='QHY600M-TTU2', mag_G_like=12.2)
        rec.save(out, [q2])
        self.assertEqual(len(out.read_bytes().splitlines()), 4)
        rec.save(out, [dict(row, status='bad_region')])
        self.assertEqual(out.read_bytes(), rec.mpc_pair(q2).encode('ascii'))

    def test_measured_detector_row_sets_epoch_and_prediction(self):
        path = self.image()
        # Shift all pixels one row relative to the WCS. The fitted detector
        # row is near 202, distinct from the predicted row and cutout row.
        with fits.open(path, mode='update') as hdus:
            hdus[0].data[:] = np.roll(hdus[0].data, 1, axis=0)
        with patch.object(rec, 'eligible', return_value=True), \
                patch.object(rec, 'gaia_stars', return_value=self.stars):
            row = rec.inspect(path, self.tab, 'test', self.folder)
        self.assertEqual(row['status'], 'candidate')
        self.assertAlmostEqual(row['detector_y'], 202, delta=.1)
        offset = .98 + .000085*(row['detector_y']-3194.5)
        nominal = datetime(2026, 12, 28, 9, 5, 10)
        self.assertAlmostEqual((datetime.fromisoformat(row['mid_utc'])-nominal).total_seconds(),
                               offset, delta=1.e-6)
        self.assertAlmostEqual(row['pred_dec_deg'], 4 + offset*10/60/3600, places=8)
        self.assertAlmostEqual(row['north_resid_as'], (row['dec_deg']-row['pred_dec_deg'])*3600,
                               delta=.005)
        self.assertEqual(row['start_utc'], self.h['DATE-OBS'])

    def test_mpc_columns_and_rounding(self):
        row = dict(mid_utc='2026-12-06T07:24:42.244056', ra_deg=109.1570241,
                   dec_deg=-11.5782153, mag_G_like=13.99)
        obs, site = rec.mpc_pair(row).splitlines()
        self.assertEqual((len(obs), len(site)), (80, 80))
        self.assertEqual(obs[:32], '2011-037A     V2026 12 06.308822')
        self.assertEqual(obs[32:56], '07 16 37.686-11 34 41.58')
        self.assertEqual(obs[56:], '         14.0 GV     247')
        self.assertEqual(site[:32], obs[:14]+'v'+obs[15:32])
        self.assertEqual(site[32:], '1 258.041610 +33.748280   994'+' '*16+'247')
        row.update(mid_utc='2026-12-31T23:59:59.998', ra_deg=359.9999999,
                   dec_deg=4.9999999, mag_G_like=12.25)
        obs = rec.mpc_pair(row).splitlines()[0]
        self.assertEqual(obs[15:56], '2027 01 01.00000000 00 00.000+05 00 00.00')
        self.assertEqual(obs[65:70], '12.3 ')

    def test_region_coordinates(self):
        self.q1.write_text('# masked\n105 206 103 205 # reversed corners\n109 202\n')
        bad = rec.bad_pixels(self.q1, np.array([100, 200]), np.array([110, 210]))
        expected = np.zeros((10, 10), bool)
        expected[4:6, 2:5] = True
        expected[:3, 7:10] = True  # point expanded by one pixel
        np.testing.assert_array_equal(bad, expected)
        self.q1.write_text('203 201 0\n')
        with self.assertRaisesRegex(ValueError, 'bad_region.lst:1'):
            rec.bad_pixels(self.q1, np.zeros(2, int), np.ones(2, int))

    def test_camera_masks(self):
        # The source is at one-based (201,201). Only Q2 has a bad strip.
        self.q2.write_text('201 0 400 400\n')
        q1 = self.image()
        self.h['TELESCOP'] = 'QHY600M-TTU2'
        q2 = self.image(6)
        with patch.object(rec, 'gaia_stars', return_value=self.stars):
            self.assertEqual(rec.inspect(q1, self.tab, 'test', self.folder)['status'], 'candidate')
            self.assertEqual(rec.inspect(q2, self.tab, 'test', self.folder)['status'], 'bad_region')
            self.q1.write_text('208 201\n')  # overlaps the edge of the 13x13 stamp
            self.assertEqual(rec.inspect(q1, self.tab, 'test', self.folder)['status'], 'bad_region')
            self.q1.write_text('061 091\n')  # one of the ten Gaia stars
            self.assertEqual(rec.inspect(q1, self.tab, 'test', self.folder)['nref'], 9)
        self.q2.unlink()
        with self.assertRaises(FileNotFoundError):
            rec.inspect(q2, self.tab, 'test', self.folder)

    def test_unmanaged_output(self):
        out = self.folder/'external.mpc'
        out.write_text('other observers\n')
        with self.assertRaisesRegex(ValueError, 'overwrite'):
            rec.save(out, [])
        self.assertEqual(out.read_text(), 'other observers\n')

    def test_cli_reprocessing(self):
        path = self.image()
        out = self.folder/'measurements.mpc'
        args = ['record_spektr_r.py', '--output', str(out), '--calibration', str(self.folder),
                '--ephemeris', str(self.ephem), '--gaia', 'test', str(path)]
        with patch.object(rec.sys, 'argv', args), patch.object(rec, 'gaia_stars', return_value=self.stars):
            with patch.object(rec.sys, 'stderr'):
                self.assertEqual(rec.main(), 0)
                initial = out.read_bytes()
                self.assertEqual(len(initial), 164)  # Two 80-byte lines with CRLF
                self.q1.unlink()
                self.assertEqual(rec.main(), 1)
                self.assertEqual(out.read_bytes(), initial)
                self.q1.write_text('201 201\n')
                self.assertEqual(rec.main(), 0)
                self.assertEqual(out.read_bytes(), b'')
        log = json.loads((self.folder/'measurements.mpc.jsonl').read_text())
        self.assertEqual(log['status'], 'bad_region')

    def test_blend_and_time_guard(self):
        fake = np.vstack([self.stars, [0, 4, 14]])
        with patch.object(rec, 'gaia_stars', return_value=fake):
            row = rec.inspect(self.image(), self.tab, 'test', self.folder)
        self.assertEqual(row['status'], 'blended')
        self.assertNotIn('ra_deg', row)
        self.ephem.write_text(self.ephem.read_text().replace('09:15:', '09:25:'))
        with self.assertRaises(ValueError):
            rec.Ephemeris(self.ephem)

    def test_long_trail_is_separate(self):
        # A six-pixel streak warrants review even with an excellent fit.
        rng = np.random.default_rng(320)
        data = self.background + rng.normal(0, 7, self.background.shape)
        for y in np.linspace(197.05, 202.95, 60):
            data += 6*self.psf(200, y)
        path = self.folder / 'trail.fits'
        self.h['DATE-OBS'] = '2026-12-28T09:05:00'
        fits.PrimaryHDU(data.astype('uint16'), self.h).writeto(path)
        with self.ephem.open('w') as f:
            print('UTC,RA_deg,Dec_deg', file=f)
            for minute in [0, 5, 10, 15]:
                print(f'2026-12-28T09:{minute:02d}:10Z,0,{4+(minute-5)*.03}', file=f)
        with patch.object(rec, 'gaia_stars', return_value=self.stars):
            row = rec.inspect(path, rec.Ephemeris(self.ephem), 'test', self.folder)
        self.assertEqual(row['status'], 'trail_review')
        self.assertAlmostEqual(row['trail_px'], 6., places=2)
        self.assertAlmostEqual(row['north_resid_as'], 0, delta=.6)
        out = self.folder/'test.mpc'
        rec.save(out, [row])
        self.assertEqual(out.read_bytes(), b'')
        self.q1.write_text('201 210 201 210\n')  # touches only the elongated stamp
        with patch.object(rec, 'gaia_stars', return_value=self.stars):
            masked = rec.inspect(path, rec.Ephemeris(self.ephem), 'test', self.folder)
        self.assertEqual(masked['status'], 'bad_region')

    def test_resolved_ramp_uses_mean_of_the_measured_shutter_edges(self):
        # Increasing brightness displaces the intensity centroid by 1.25 px.
        # Solve for the row at which each shutter sweep crosses this track.
        speed = 1.25  # pixels per second
        dt = (np.array([-10., 10.]) + rec.correction_seconds(201))/(1-85e-6*speed)
        ends = 200 + speed*dt
        data = self.background + np.random.default_rng(521).normal(0, 7, self.background.shape)
        for u in (np.arange(250)+.5)/250:
            data += 10*(.7+.6*u)*self.psf(200, ends[0]+u*np.ptp(ends))
        path = self.folder/'ramp.fits'
        self.h['DATE-OBS'] = '2026-12-28T09:05:00'
        fits.PrimaryHDU(data.astype('uint16'), self.h).writeto(path)
        with self.ephem.open('w') as f:
            print('UTC,RA_deg,Dec_deg', file=f)
            for minute in [0, 5, 10, 15]:
                print(f'2026-12-28T09:{minute:02d}:10Z,0,{4+(minute-5)*.125}', file=f)
        with patch.object(rec, 'eligible', return_value=True), \
                patch.object(rec, 'gaia_stars', return_value=self.stars):
            row = rec.inspect(path, rec.Ephemeris(self.ephem), 'test', self.folder)
        self.assertEqual(row['status'], 'trail_review')
        measured = np.array(row['detector_endpoints'])[:, 1]
        np.testing.assert_allclose(measured, ends+1, atol=.3)
        self.assertAlmostEqual(row['detector_y'], np.mean(measured), places=8)
        edge_delay = np.mean([rec.correction_seconds(y) for y in measured])
        nominal = datetime(2026, 12, 28, 9, 5, 10)
        self.assertAlmostEqual((datetime.fromisoformat(row['mid_utc'])-nominal).total_seconds(),
                               edge_delay, delta=1.e-6)
        self.assertAlmostEqual(row['north_resid_as'], 0., delta=1.)


if __name__ == '__main__':
    unittest.main()
