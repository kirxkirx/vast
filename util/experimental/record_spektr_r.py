#!/usr/bin/env python3
r"""Measure Spektr-R in solved NMW-TexasTech images and write MPC astrometry.

Example (from VaST, using a local TTU topocentric ephemeris):
  python3 util/experimental/record_spektr_r.py --ephemeris ttu_ephemeris.csv \
      --gaia /data_ssd/GaiaDR2 --output Spektr-R.mpc wcs_fd_*.fits

The input CSV needs UTC,RA_deg,Dec_deg samples at <=5 min intervals. Use
full-frame 1x1 Q1/Q2 images. The calibration directory must contain each
camera's TTUQ1b1x1/TTUQ1_bad_region.lst or TTUQ2b1x1/TTUQ2_bad_region.lst.
Requires Astropy, NumPy, SciPy and VaST local_star_catalog with Gaia DR2.

Only isolated detections with S/N >= 5 and motion <= 3 pixels enter the
ASCII MPC file. Inspect them before sharing. Keep the adjacent .jsonl
processing log for incremental runs. It stores the latest result per
exposure, including rejected images and longer trails.
"""
import argparse
from collections import Counter
import csv
from datetime import datetime, timedelta
from decimal import Decimal, ROUND_HALF_UP
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
from astropy.io import fits
from astropy.time import Time
from astropy.wcs import WCS
from scipy.interpolate import CubicSpline
from scipy.optimize import least_squares
from scipy.spatial import cKDTree
from scipy.special import erf

CATALOG = Path(__file__).resolve().parents[2] / 'lib/catalogs/local_star_catalog'
CAMERAS = {'QHY600M-TTU1': 'TTUQ1', 'QHY600M-TTU2': 'TTUQ2'}


def calibration_root():
    # Same locations and order as util/transients/transient_factory_test31.sh.
    for root in (Path.home() / 'nmw_calibration', Path('/dataX/cgi-bin/unmw/uploads/nmw_calibration'),
                 Path('/home/apache/nmw_calibration')):
        if root.is_dir():
            return root
    return Path('/var/www/nmw_calibration')


def bad_pixels(path, lo, hi):
    """Rasterize one-based VaST rectangles in a zero-based FITS cutout."""
    mask = np.zeros((hi-lo)[::-1], dtype=bool)
    for n, line in enumerate(path.read_text().splitlines(), 1):
        for marker in ('#', '%', '/'):
            line = line.partition(marker)[0]
        if not line.strip():
            continue
        try:
            values = np.array(line.split(), dtype=float)
            if len(values) not in (2, 4) or not np.isfinite(values).all():
                raise ValueError
        except ValueError:
            raise ValueError(f'{path}:{n}: expected X Y or X1 Y1 X2 Y2') from None
        # src/exclude_region.c expands a single bad pixel by one in each axis.
        if len(values) == 2:
            a, b = values-1, values+1
        else:
            a, b = values[:2], values[2:]
        start = np.maximum(lo, np.ceil(np.minimum(a, b))-1)
        stop = np.minimum(hi, np.floor(np.maximum(a, b)))
        if np.all(start < stop):
            x, y = (start-lo).astype(int)
            xx, yy = (stop-lo).astype(int)
            mask[y:yy, x:xx] = True
    return mask


def scatter(x):
    return 1.4826 * np.median(np.abs(x - np.median(x)))


class Ephemeris:
    def __init__(self, path):
        self.digest = hashlib.sha256(path.read_bytes()).hexdigest()
        with path.open() as f:
            rows = list(csv.DictReader(f))
        t = Time([r['UTC'] for r in rows], format='isot', scale='utc').unix
        if len(t) < 4 or np.any(np.diff(t) > 300.001) or np.any(np.diff(t) <= 0):
            raise ValueError('expected ascending samples, gaps <=300 s, at least four rows')
        ra, dec = np.radians([[float(r[k]) for r in rows] for k in ('RA_deg', 'Dec_deg')])
        if np.any(np.abs(dec) > np.pi / 2):
            raise ValueError('invalid ephemeris declination')
        # Interpolate unit vectors to avoid angle wrapping at RA zero.
        xyz = np.column_stack((np.cos(dec)*np.cos(ra), np.cos(dec)*np.sin(ra), np.sin(dec)))
        self.spline = CubicSpline(t, xyz, extrapolate=False)

    def sky(self, seconds):
        x, y, z = self.spline(seconds).T
        return np.column_stack((np.degrees(np.arctan2(y, x)) % 360,
                                np.degrees(np.arctan2(z, np.hypot(x, y)))))


def gaia_stars(directory, ra, dec):
    result = subprocess.run([str(CATALOG), 'search', str(directory),
                             f'-c={ra} {dec}', '-c.rs=1600', '-out.max=30000',
                             '-sort=_r'], check=True, capture_output=True, text=True)
    stars = [line.split()[2:5] for line in result.stdout.splitlines()
             if line.strip() and not line.lstrip().startswith(('#', '_r'))]
    return np.array(stars, dtype=float).reshape(-1, 3)


def measure(row, data, center, trail, stars, xy, pixel_to_sky, bad, *,
            minimum_snr=5., reference=False):
    """Fit field stars and a Gaussian. All internal pixels are zero based.

    A reference measurement returns signed S/N at a fixed sky coordinate
    without selecting a peak or fitting a centroid. The paired worker can
    lower the discovery floor when it also checks motion and both images.
    """
    height, width = data.shape
    length = np.linalg.norm(trail)
    if reference and length != 0:
        raise ValueError('A reference measurement must be stationary')
    if length > 32:
        return 'long_trail'
    radius = 6 if length <= 3 else int(np.ceil(length/2)) + 6
    if np.any(center < radius+4) or np.any(center >= np.array([width, height])-radius-4):
        return 'edge'
    # Subtract local background independently in every stamp.
    grid = np.mgrid[-6:7, -6:7][::-1].reshape(2, -1).T

    along = trail / max(length, 1.e-8)
    # Use a strip around the whole segment for elongated trails.
    large = np.mgrid[-radius:radius+1, -radius:radius+1][::-1].reshape(2, -1).T
    dist = np.linalg.norm(large - np.clip(large @ along, -length/2, length/2)[:, None]*along, axis=1)
    strip = large[dist <= 6.5] if radius > 6 else grid

    def clean(points, footprint):
        # Reject any stamp touching the detector mask, including its sky pixels.
        ij = np.rint(points).astype(int)[:, None, :] + footprint
        return ~bad[ij[:, :, 1], ij[:, :, 0]].any(axis=1)

    if not clean(center[None], strip)[0]:
        return 'bad_region'

    def stamps(points, moving=False):
        ij = np.rint(points).astype(int)[:, None, :] + (strip if moving else grid)
        r = ij - points[:, None, :]
        z = data[ij[:, :, 1], ij[:, :, 0]]
        rel = r
        if moving and radius > 6:
            rel = r - np.clip(r @ along, -length/2, length/2)[..., None]*along
        bg = np.nanmedian(np.where((rel*rel).sum(axis=2) > 16, z, np.nan), axis=1)
        return r, z - bg[:, None]

    g = stars[:, 2]
    bright = g < 16.5
    if bright.sum() < 5:
        return 'few_stars'
    isolated = cKDTree(xy[bright]).query(xy, k=2)[0][:, 1] > 5
    inside = ((xy > 8) & (xy < [width-9, height-9])).all(axis=1)
    ids = np.flatnonzero(inside & isolated & (g > 10) & (g < 13.8))
    ids = ids[clean(xy[ids], grid)][:40]
    if len(ids) < 5:
        return 'few_stars'
    offsets, widths, good = [], [], []
    for j, r, z in zip(ids, *stamps(xy[ids])):
        if not np.all(np.isfinite(z)) or z.max() > 50000 or z.max() <= 0:
            continue

        def residual(p):
            return p[2] * np.exp(-0.5 * ((r-p[:2])**2).sum(axis=1)/p[3]**2) - z

        fit = least_squares(residual, [0, 0, z.max(), 1], max_nfev=30)
        dx, dy, _, sigma = fit.x
        if fit.success and np.hypot(dx, dy) < 2 and 0.45 < sigma < 2:
            offsets.append([dx, dy])
            widths.append(sigma)
            good.append(j)
    row['nref'] = len(good)
    if len(good) < 5:
        return 'few_stars'
    shift = np.median(offsets, axis=0)
    sigma = np.median(widths)
    row['sigma_px'] = round(sigma, 3)
    if np.median(np.linalg.norm(offsets-shift, axis=1)) > 0.35:
        return 'poor_wcs'
    center = center + shift
    xy = xy + shift
    if not clean(center[None], strip)[0]:
        return 'bad_region'
    good = np.asarray(good)[clean(xy[good], grid)]
    row['nref'] = len(good)
    if len(good) < 5:
        return 'few_stars'
    row['pred_x'] = round(row['pred_x'] + shift[0], 3)
    row['pred_y'] = round(row['pred_y'] + shift[1], 3)

    # Allow for motion during the integration. Fit amplitude at the
    # prediction first, then estimate an independent centroid on strong hits.
    def profile(r, moving):
        if not moving or length < .01:
            return np.exp(-0.5 * (r*r).sum(axis=-1)/sigma**2)
        # Integrate a Gaussian along a uniform linear trail.
        parallel = r @ along
        cross = r[..., 0]*along[1] - r[..., 1]*along[0]
        scale = np.sqrt(2)*sigma
        ends = erf((parallel+length/2)/scale) - erf((parallel-length/2)/scale)
        return np.exp(-0.5*(cross/sigma)**2) * ends*sigma*np.sqrt(np.pi/2)/length

    def flux(points, moving):
        r, z = stamps(points, moving)
        p = profile(r, moving)
        return (z*p).sum(axis=1)/(p*p).sum(axis=1)

    def clear(points):
        mask = np.ones(len(points), dtype=bool)
        for limit, radius in [(16.6, 3.5), (13, 5.5), (10, 12)]:
            tree = cKDTree(xy[g < limit])
            for step in np.linspace(-.5, .5, max(2, int(np.ceil(length))+1)):
                mask &= tree.query(points+step*trail)[0] > max(2.8, radius*sigma)
        return mask

    margin = radius + 4
    controls = np.random.default_rng(18).uniform(
        [margin, margin], [width-margin, height-margin], (1200, 2))
    controls = controls[clean(controls, strip)]
    sky = controls[clear(controls) & (np.linalg.norm(controls-center, axis=1) > length+10)]
    if len(sky) < 80:
        return 'crowded'
    blanks = flux(sky, True)
    signal = flux(center[None], True)[0] - np.median(blanks)
    noise = scatter(blanks)
    if not np.isfinite(signal + noise) or noise <= 0:
        return 'bad_pixels'
    snr = signal/noise
    # Pair selection uses the unrounded value, including at the 5-sigma
    # boundary where the permitted positional error changes.
    row['snr'] = float(snr)
    if reference:
        return 'reference'
    zp = g[good] + 2.5*np.log10(np.maximum(1, flux(xy[good], False)))
    if scatter(zp) > 0.3:
        return 'poor_calibration'
    if not clear(center[None])[0]:
        return 'blended'
    row['mag_5sigma'] = round(np.median(zp) - 2.5*np.log10(5*noise), 2)
    if snr < minimum_snr:
        return 'weak'
    r, z = stamps(center[None], True)
    fit = least_squares(lambda p: p[2]*profile(r[0]-p[:2], True)-z[0],
                        [0, 0, signal], bounds=([-2, -2, 0], [2, 2, np.inf]))
    offset = fit.x[:2]
    if not fit.success or np.linalg.norm(offset) > 1.5 or z.max() > 50000:
        return 'inspect'
    if not clean((center+offset)[None], strip)[0]:
        return 'bad_region'
    row['detector_xy'] = (center+offset).tolist()
    ra, dec = pixel_to_sky(center-shift+offset)
    east = ((ra-row['pred_ra_deg']+180) % 360-180)*np.cos(np.radians(dec))*3600
    north = (dec-row['pred_dec_deg'])*3600
    row.update(ra_deg=round(ra, 7), dec_deg=round(dec, 7),
               east_resid_as=round(east, 2), north_resid_as=round(north, 2),
               mag_G_like=round(np.median(zp) - 2.5*np.log10(signal), 2),
               mag_err=round(np.hypot(1.086/snr, scatter(zp)), 2))
    return 'candidate' if length <= 3 else 'trail_review'


def inspect(path, ephem, catalog, calibration):
    with fits.open(path, do_not_scale_image_data=True) as hdus:
        hdu = next(h for h in hdus if h.header.get('NAXIS') == 2)
        h = hdu.header
        if abs(float(h['SITELAT'])-33.74824) > .005 or abs(float(h['SITELONG'])+101.95839) > .005:
            raise ValueError('not a TTU image')
        camera = CAMERAS.get(h['TELESCOP'])
        if (not camera or any(h.get(k, 1) != 1 for k in ('XBINNING', 'YBINNING'))
                or any(h.get(k, 0) for k in ('XORGSUBF', 'YORGSUBF'))):
            raise ValueError('expected full-frame TTU Q1 or Q2 at 1x1 binning')
        mask_path = calibration / (camera + 'b1x1') / (camera + '_bad_region.lst')
        exp = float(h['EXPTIME'])
        if not np.isfinite(exp) or exp <= 0:
            raise ValueError('invalid exposure duration')
        start = Time(h['DATE-OBS'], format='isot', scale='utc')
        times = start.unix + exp*np.array([0, .5, 1])
        row = dict(camera=h['TELESCOP'], field=h.get('OBJECT', ''), start_utc=h['DATE-OBS'],
                   mid_utc=Time(times[1], format='unix', precision=6).utc.isot,
                   exposure_s=exp, timing_allowance_s=1, date_avg=h.get('DATE-AVG', ''),
                   row_us=float(h['QHY_LP'])/1000 if 'QHY_LP' in h else '',
                   image=str(path.resolve()), ephem_sha256=ephem.digest, gaia=str(catalog),
                   bad_regions=str(mask_path))
        sky = ephem.sky(times)
        if not np.all(np.isfinite(sky)):
            row['status'] = 'no_ephemeris'
            return row
        w = WCS(h).celestial
        if w.pixel_n_dim != 2:
            raise ValueError('no celestial WCS')
        ra, dec = sky[1]
        row.update(pred_ra_deg=round(ra, 8), pred_dec_deg=round(dec, 8))
        # The linear projection may be safely tested before inverting SIP.
        size = np.array(hdu.shape[::-1])
        approx = w.wcs_world2pix(sky[1:2], 0)[0]
        if not np.all(np.isfinite(approx)) or np.any((approx < -500) | (approx > size+500)):
            row['status'] = 'outside'
            return row
        pixels = w.all_world2pix(sky, 0)
        center = pixels[1]
        trail = pixels[2]-pixels[0]
        dra = ((sky[2, 0]-sky[0, 0]+180) % 360-180)*np.cos(np.radians(dec))
        rate = np.hypot(dra, sky[2, 1]-sky[0, 1])*3600*60/exp
        row.update(pred_x=round(center[0]+1, 3), pred_y=round(center[1]+1, 3),
                   trail_px=round(np.linalg.norm(trail), 3), rate_as_min=round(rate, 3))
        if np.any((center < 0) | (center >= size)):
            row['status'] = 'outside'
            return row
        if np.any((center < 12) | (center >= size-12)):
            row['status'] = 'edge'
            return row
        lo = np.maximum(0, center.astype(int)-180)
        hi = np.minimum(size, center.astype(int)+181)
        bad = bad_pixels(mask_path, lo, hi)
        x, y = np.rint(center-lo).astype(int)
        if bad[y, x]:
            row['status'] = 'bad_region'
            return row
        data = hdu.section[lo[1]:hi[1], lo[0]:hi[0]].astype(float)
        data = data*h.get('BSCALE', 1) + h.get('BZERO', 0)
        stars = gaia_stars(catalog, ra, dec)
        xy = w.all_world2pix(stars[:, :2], 0) - lo if len(stars) else np.empty((0, 2))
        row['status'] = measure(row, data, center-lo, trail, stars, xy,
                                lambda p: w.all_pix2world([p+lo], 0)[0], bad)
        if 'snr' in row:
            row['snr'] = round(row['snr'], 2)
        row.pop('detector_xy', None)  # cutout coordinates are internal
        return row


def mpc_pair(row):
    """Two MPC 80-column records for private exchange with Project Pluto.

    Code 247 carries the TTU GPS location from the survey paper in record v
    (east longitude, north latitude, WGS84 height). V36 is a different site.
    https://docs.minorplanetcenter.net/mpc-ops-docs/observations/roving-observers/
    """
    mid = datetime.fromisoformat(row['mid_utc'])
    # Round before splitting into fields to carry into the next day/hour/degree.
    us = ((mid.hour*60 + mid.minute)*60 + mid.second)*1000000 + mid.microsecond
    days, fraction = divmod((us + 43200)//86400, 1000000)
    date = (mid + timedelta(days=days)).strftime('%Y %m %d') + f'.{fraction:06d}'
    ra = float(row['ra_deg'])
    dec = float(row['dec_deg'])
    mag = Decimal(str(row['mag_G_like'])).quantize(Decimal('0.1'), rounding=ROUND_HALF_UP)
    if not np.isfinite(ra) or not -90 <= dec <= 90 or not mag.is_finite():
        raise ValueError('invalid MPC measurement')
    h, rem = divmod(round(ra*240000) % 86400000, 3600000)
    m, ms = divmod(rem, 60000)
    d, rem = divmod(round(abs(dec)*360000), 360000)
    arcmin, cs = divmod(rem, 6000)
    position = (f'{h:02d} {m:02d} {ms//1000:02d}.{ms % 1000:03d}'
                f'{"-" if dec < 0 else "+"}{d:02d} {arcmin:02d} {cs//100:02d}.{cs % 100:02d}')
    # Columns 71 and 72: Gaia G zero point and Gaia DR2 astrometric catalog.
    obs = f'2011-037A     V{date}{position}         {mag:<5.1f}GV     247'
    site = f'2011-037A     v{date}1 258.041610 +33.748280   994                247'
    if len(obs) != 80 or len(site) != 80:
        raise ValueError('measurement does not fit MPC columns')
    return f'{obs}\r\n{site}\r\n'


def write_atomic(path, text):
    tmp = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with tmp:
            tmp.write(text.encode('ascii'))
        os.replace(tmp.name, path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def save(output, rows):
    """Merge by camera and start time, retaining diagnostics outside the MPC file."""
    def key(r):
        return r['start_utc'], r['camera']

    # A rounded MPC midpoint alone cannot identify simultaneous Q1/Q2 frames.
    log = Path(str(output) + '.jsonl')
    with open(str(output)+'.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        history = {}
        if log.exists():
            with log.open() as f:
                history = {key(r): r for r in map(json.loads, f)}
        elif output.exists() and output.stat().st_size:
            raise ValueError(f'refusing to overwrite {output} without its processing log {log}')
        for row in rows:
            if row['status'] != 'no_ephemeris' or key(row) not in history:
                history[key(row)] = row
        ordered = sorted(history.values(), key=lambda r: (r['mid_utc'], r['camera']))
        observations = ''.join(mpc_pair(r) for r in ordered if r['status'] == 'candidate')
        write_atomic(log, ''.join(json.dumps(r)+'\n' for r in ordered))
        write_atomic(output, observations)


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--ephemeris', required=True, type=Path)
    parser.add_argument('--gaia', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True, help='MPC file, e.g. Spektr-R.mpc')
    parser.add_argument('--calibration', type=Path, default=calibration_root(),
                        help='root of the TTU camera calibration directories (default: %(default)s)')
    parser.add_argument('--list', type=Path, help='one FITS path per line')
    parser.add_argument('images', type=Path, nargs='*')
    args = parser.parse_args()
    if args.output.suffix.lower() == '.csv':
        parser.error('--output now takes an MPC filename, e.g. Spektr-R.mpc')
    paths = args.images
    if args.list:
        paths.extend(Path(z) for z in args.list.read_text().splitlines() if z.strip())
    if not paths:
        parser.error('supply FITS paths or --list')
    ephem = Ephemeris(args.ephemeris)
    rows = []
    errors = 0
    for path in dict.fromkeys(paths):
        try:
            rows.append(inspect(path, ephem, args.gaia, args.calibration))
        except Exception as exc:
            print(f'{path}: {exc}', file=sys.stderr)
            errors += 1
    if rows:
        try:
            save(args.output, rows)
        except (OSError, ValueError) as exc:
            parser.error(str(exc))
    totals = Counter(r['status'] for r in rows)
    print(dict(totals), 'errors', errors, file=sys.stderr)
    return int(errors > 0 or totals['no_ephemeris'] > 0)


if __name__ == '__main__':
    sys.exit(main())
