#!/usr/bin/env python3
"""Offline checks of in-place QHY600 lightcurve correction. No survey data needed."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from astropy.io import fits
from astropy.time import Time

UTIL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(UTIL))
import correct_qhy600_timestamps as clock


def header():
    # The lightcurve tests need only the acquisition keys of a TTU frame.
    h = fits.Header()
    h.update(SIMPLE=True, BITPIX=16, NAXIS=2, NAXIS1=9576, NAXIS2=6388,
             XORGSUBF=0, YORGSUBF=0, INSTRUME='QHY600M', TELESCOP='QHY600M-TTU2',
             SWCREATE='N.I.N.A. 3.2.0.9001', READOUTM='2CMS-0', QHY_LEM=True,
             QHY_LP=85000, XBINNING=1, YBINNING=1, ROWORDER='TOP-DOWN',
             IMAGETYP='LIGHT', EXPTIME=20.)
    h['DATE-OBS'] = '2026-02-22T06:02:05.1843637'
    return h


class TestClock(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.log = self.root/'vast_summary.log'
        self.entry = (b'Images processed 5\nImages used for photometry 4\nRef.  image: 1\n'
                      b'First image: 2\nLast  image: 3\nJD time system (TT/UTC/UNKNOWN): UTC\n'
                      b'Custom note\n')
        self.log.write_bytes(self.entry)

    def frame(self, name, seconds=20, scale='utc', **options):
        h = header()
        h.update(EXPTIME=seconds, QHY_EXP=seconds+.000096, QHY_AET=seconds*1e6+96, **options)
        # Sparse full-frame file. The program only needs the header.
        with (self.root/name).open('wb') as f:
            f.write(h.tostring().encode())
            f.truncate(f.tell() + ((9576*6388*2+2879)//2880)*2880)
        start = getattr(Time(h['DATE-OBS'], scale='utc'), scale)
        return start.jd+seconds/172800

    def run_tool(self):
        result = subprocess.run([sys.executable, str(UTIL/'correct_qhy600_timestamps.py')],
                                cwd=str(self.root), stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True)
        log = self.log.read_bytes()
        self.assertIn(result.stderr.strip(), log)
        self.assertEqual(log.count(clock.NOTE.encode()), 1)
        return result.stderr

    def test_profile(self):
        h = header()
        self.assertTrue(clock.eligible(h))
        for key, value in dict(INSTRUME='QHY600', TELESCOP='QHY600M-TTU3', READOUTM='2CMS-1',
                               QHY_LEM=False, QHY_LP=84999, IMAGETYP='FLAT', NAXIS1=6388,
                               NAXIS2=6387, XBINNING=2, YBINNING=2, ROWORDER='BOTTOM-UP',
                               SWCREATE='Another driver', EXPTIME=0).items():
            with self.subTest(key=key):
                copy = h.copy()
                copy[key] = value
                self.assertFalse(clock.eligible(copy))
                del copy[key]
                self.assertFalse(clock.eligible(copy))
        for k, value in [('TIMESYS', 'TT'), ('GPS_SUTC', 0), ('GPS_EUTC', 1), ('XORGSUBF', 1),
                         ('YORGSUBF', 1), ('QHY_EXP', 2.), ('QHY_AET', 9), ('SITELAT', 41.)]:
            self.assertFalse(clock.eligible(dict(h, **{k: value})))
        for y in (0, 6389, float('nan')):
            with self.assertRaises(ValueError):
                clock.correction_seconds(y)
        for y, delay in [(1, .7085525), (1.5, .708595), (3194.5, .98), (6388, 1.2514475)]:
            self.assertAlmostEqual(clock.correction_seconds(y), delay, places=9)

    def test_multiple_files_mixed_rows_and_restart(self):
        jd = self.frame('q2.fits')
        other = self.frame('other.fits', READOUTM='Other')
        comments = b'# unchanged\n\n'
        tail = b'  12.0000  0.2201 350.01  1 6.7 q2.fits  1.2 SE_FLAGS=0\r\n'
        untouched = (f'{other:.8f} 12 0.1 20 333 6 other.fits\n'
                     f'{jd:.8f} 12 0.1 20 333 6 missing.fits\n'
                     f'{jd:.8f} 12 0.1 20 0 6 q2.fits\n'
                     f'{jd-.4:.8f} 12 0.1 20 15 6 q2.fits\n').encode()
        first = self.root/'out00001.dat'
        second = self.root/'out00200.dat'
        first.write_bytes(comments+b' '+f'{jd:.8f}'.encode()+tail+untouched)
        first.chmod(0o640)
        second.write_bytes(f'{jd:.8f} 12 0.1 21 6388 6 q2.fits'.encode())
        note = self.run_tool()
        self.assertIn(b'2 corrected, 1 ineligible, 1 unreadable, 2 unexpected', note)
        self.assertTrue(self.log.read_bytes().startswith(self.entry))
        self.assertEqual(first.stat().st_mode & 0o777, 0o640)
        new_jd = float(f'{jd:.8f}')+.7085525/86400
        self.assertEqual(first.read_bytes(), comments+b' '+f'{new_jd:.8f}'.encode()+tail+untouched)
        self.assertAlmostEqual((float(second.read_bytes().split()[0])-jd)*86400, 1.2514475, delta=.001)
        after = {path.name: path.read_bytes() for path in self.root.iterdir() if path.suffix != '.fits'}
        self.assertEqual(self.run_tool(), note)
        for name, data in after.items():
            self.assertEqual((self.root/name).read_bytes(), data)
        self.log.write_bytes(self.entry)
        second.write_text(f'{jd:.8f} 12 0.1 21 6388 6 q2.fits')
        self.run_tool()
        for name, data in after.items():
            self.assertEqual((self.root/name).read_bytes(), data)

    def test_all_long_exposure_times_and_tt(self):
        self.log.write_bytes(self.entry.replace(b': UTC', b': TT'))
        curve = self.root/'out00123.dat'
        durations = [1., 2., 5., 10., 20., 40., 63.5]
        nominal = [self.frame(f'{n}.fits', sec, 'tt', TELESCOP='QHY600M-TTU1',
                              SWCREATE='N.I.N.A. 3.3.0.1073 (x64)')
                   for n,sec in enumerate(durations)]
        curve.write_text(''.join(f'{jd:.8f} 12 .2 30 3194.5 6 {n}.fits\n'
                                 for n,jd in enumerate(nominal)))
        self.assertIn(b'7 corrected', self.run_tool())
        for jd,line in zip(nominal,curve.read_text().splitlines()):
            self.assertAlmostEqual((float(line.split()[0])-jd)*86400, .98, delta=.001)

    @unittest.skipUnless((UTIL/'get_image_date').is_file(), 'requires a built VaST')
    def test_get_image_date_rollover(self):
        def read_date(arg):
            return subprocess.check_output([str(UTIL/'get_image_date'), arg], cwd=str(self.root),
                                           stderr=subprocess.DEVNULL).decode().splitlines()

        nominal = self.frame('late.fits', **{'DATE-OBS': '2026-11-30T23:59:49.7864000'})
        stamp = next(line.split()[1] for line in read_date('late.fits') if line.strip().startswith('JD '))
        self.assertLess(abs(float(stamp)-nominal)*86400, .003)
        curve = self.root/'out00001.dat'
        curve.write_text(f'{stamp} 11 .1 32 3194.5 6 late.fits\n')
        self.run_tool()
        jd = float(curve.read_text().split()[0])
        self.assertAlmostEqual((jd-float(stamp))*86400, .98, delta=.001)
        day = next(line.split() for line in read_date(f'{jd:.6f}') if line.startswith('Dayfraction'))
        self.assertEqual(day[1:3], ['2026', '12'])
        self.assertAlmostEqual(float(day[3]), 1.000009, places=7)

    def test_skipped(self):
        self.frame('short.fits', QHY_LEM=False)
        curve = self.root/'out12345.dat'
        line = b'2459000.00000000 10 .1 1 17 10 short.fits\n'
        curve.write_bytes(line)
        self.assertIn(b'skipped', self.run_tool())
        self.assertEqual(line, curve.read_bytes())


if __name__ == '__main__':
    unittest.main()
