#!/usr/bin/env python3
"""Offline regression for a good corrected catalog behind a bad FITS WCS."""

from math import atan, atan2, degrees, hypot, radians
import os
from pathlib import Path
import random
import re
import shutil
import struct
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]


def fixture(work, protect_corner=False):
    # Equatorial TAN field with a 3 arcsec pointing error at 6 arcsec/pixel.
    cards = dict(SIMPLE="T", BITPIX=16, NAXIS=2, NAXIS1=960, NAXIS2=960,
                 CTYPE1="'RA---TAN'", CTYPE2="'DEC--TAN'", EQUINOX=2000,
                 CRVAL1=120, CRVAL2=0, CRPIX1=480, CRPIX2=480,
                 CD1_1=-1/600, CD2_2=1/600, CD1_2=0, CD2_1=0, JD=2461400.5)
    header = "".join(f"{k:8}= {v:>20}".ljust(80) for k, v in cards.items())
    image = (header + "END").ljust(2880).encode("ascii") + bytes(960*960*2)
    (work / "field.fits").write_bytes(image)
    (work / "wcs_field.fits").write_bytes(image)
    (work / "bad_region.lst").touch()
    zones = work / "lib/catalogs/ucac5"
    zones.mkdir(parents=True, exist_ok=True)
    for z in [1] + list(range(446, 456)):
        (zones / f"z{z:03d}").write_bytes(b"")
    rng = random.Random(101)
    with (work / "wcs_field.fits.wcscat").open("w") as cat:
        for i in range(1024):
            x, y = 945 - (i % 32)*30, 15 + (i // 32)*30
            u, v = radians((480-x)/600), radians((y-480)/600)
            ra, dec = 120 + degrees(atan(u)), degrees(atan2(v, hypot(1, u)))
            mag = rng.uniform(10, 13)
            print(i+1, ra, dec, x, y, 10000, 100, mag-22, 0.01, 0, file=cat)
            # Native 52-byte UCAC5 zone record, zero PM and modest centroid noise.
            # In the negative case the lower right corner is already good,
            # while the upper left sets the noise floor for both solutions.
            shift = 600 if protect_corner and x > 720 and y < 240 else 3000
            noise = 3 if protect_corner and x < 480 and y > 480 else 1
            r = round(ra*3600000 - shift + rng.uniform(-200, 200))
            d = round(dec*3600000 + noise*rng.uniform(-200, 200))
            m = round(mag*1000)
            with (zones / f"z{451 + d//720000:03d}").open("ab") as zone:
                zone.write(struct.pack("=qiihhbbhiihhhhhhhhhh", i+1, r, d, 0, 0, 0, 0,
                                       0, r, d, 0, 0, 0, 0, m, m, 0, 0, 0, 0))


def solve(work, **options):
    # Force a fresh solve even when a previous invocation wrote a catalog.
    out = work / "wcs_field.fits.wcscat.ucac5"
    if out.exists():
        out.unlink()
    env = dict(PATH=str(work / "util") + os.pathsep + os.environ["PATH"],
               VAST_PATH=str(work) + "/", LC_ALL="C", OMP_NUM_THREADS="1", **options)
    result = subprocess.run(["util/solve_plate_with_UCAC5", "-n", "-f", "96", "field.fits"],
                            cwd=work, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            universal_newlines=True, timeout=30)
    log = result.stdout
    match = re.search(r"WCS_HEADER_DIAG: .*median_sep_arcsec=([0-9.]+)", log)
    assert result.returncode == 0 and match, log
    return float(match.group(1)), log


def test_header_only():
    with tempfile.TemporaryDirectory(prefix="vast_sip_") as temp:
        work = Path(temp).resolve()
        for path in ("util/solve_plate_with_UCAC5", "lib/correct_sextractor_wcs_catalog_using_xy2sky.sh",
                     "lib/bin/xy2sky", "lib/fitsverify"):
            (work / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(ROOT / path, work / path)
        # Supply the blind solution locally, and block even a fallback UCAC5 request.
        for name, cmd in (("wcs_image_calibration.sh", "exit 0"), ("curl", "exit 1"),
                          ("fov_of_wcs_calibrated_image.sh", 'echo "Image size: 96 x 96"')):
            stub = work / "util" / name
            stub.write_text("#!/bin/sh\n" + cmd + "\n")
            stub.chmod(0o755)
        fixture(work)
        image = work / "wcs_field.fits"
        catalog = work / "wcs_field.fits.wcscat"
        out = work / "wcs_field.fits.wcscat.ucac5"
        before, log = solve(work, VAST_DISABLE_UCAC5_SIP_REFIT="1")
        assert before > 2.5, log
        baseline = out.read_bytes()
        original = catalog.read_text().splitlines()

        # A cached image must stay protected even when the candidate wins.
        cached = work / "cache.fits"
        image.rename(cached)
        image.symlink_to(cached)
        kept, log = solve(work)
        assert image.is_symlink() and kept == before and out.read_bytes() == baseline, log
        image.unlink()
        cached.rename(image)

        after, log = solve(work)
        assert after < 0.4 and "keeping the corrected catalog positions" in log, log
        assert baseline and baseline == out.read_bytes()
        repaired = catalog.read_text().splitlines()
        assert len(original) == len(repaired) == 1024
        for old, new in zip(original, repaired):
            shift = 3600 * (float(old.split()[1]) - float(new.split()[1]))
            assert abs(shift - 3) < 0.2, (old, new)
        saved = image.read_bytes(), catalog.read_bytes()
        again, log = solve(work)
        assert again < 0.4 and saved == (image.read_bytes(), catalog.read_bytes()), log

        fixture(work, protect_corner=True)
        original = image.read_bytes(), catalog.read_bytes()
        kept, log = solve(work)
        assert "fails the header-only check in cell 4 " in log and kept > 2.5, log
        assert original == (image.read_bytes(), catalog.read_bytes())


if __name__ == "__main__":
    test_header_only()
    print("PASS: header-only SIP refit")
