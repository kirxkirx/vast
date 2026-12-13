#!/usr/bin/env python3
"""Compare single-position and list photometry on local synthetic FITS images."""

import gzip
import os
from pathlib import Path
import random
import struct
import subprocess
import sys
import tempfile


WIDTH, HEIGHT = 271, 203
APERTURE = "7.7"
POSITIONS = [
    ("source", "127.37", "110.61", "detection"),
    ("exact_edge", "232.5", "164.5", "detection"),
    ("past_edge", "232.500001", "164.5", "edge"),
    ("saturated", "181", "97", "saturated"),
    ("sky", "197.2", "130.8", "upperlimit"),
    ("masked", "82", "82", "bad_region"),
]


def fits_image(bitpix, pixels, **keywords):
    """Encode a 2-D FITS primary HDU without external Python packages."""
    cards = [("SIMPLE", "T"), ("BITPIX", bitpix), ("NAXIS", 2),
             ("NAXIS1", WIDTH), ("NAXIS2", HEIGHT)]
    cards.extend(keywords.items())
    header = "".join("{:<8}= {:>20}".format(key, value).ljust(80)
                     for key, value in cards) + "END".ljust(80)
    data = struct.pack(">" + {16: "h", -32: "f"}[bitpix] * len(pixels), *pixels)
    return (header.encode("ascii") + b" " * (-len(header) % 2880)
            + data + b"\0" * (-len(data) % 2880))


def make_fixtures(directory):
    rng = random.Random(149)
    pixels = [rng.randrange(1240, 1270) for _ in range(WIDTH * HEIGHT)]
    primary_center = (111 - 1) * WIDTH + 126
    for center_x, center_y in ((127, 111), (233, 165)):
        for y in range(center_y - 2, center_y + 3):
            start = (y - 1) * WIDTH + center_x - 3
            for index in range(start, start + 5):
                pixels[index] += 4500
    saturation = (97 - 1) * WIDTH + 180
    pixels[saturation] = 60000

    unsigned = fits_image(16, [p - 32768 for p in pixels], BZERO=32768, BSCALE=1)
    (directory / "unsigned.fits").write_bytes(unsigned)
    with gzip.open(str(directory / "unsigned.fits.gz"), "wb") as output:
        output.write(unsigned)

    # Include missing samples in both the aperture and the sky annulus.
    signed = [p - 30000 for p in pixels]
    signed[primary_center] = signed[primary_center - 30] = -32768
    (directory / "signed-blank.fits").write_bytes(fits_image(16, signed, BLANK=-32768))
    scaled = [p // 2 for p in pixels]
    (directory / "scaled.fits").write_bytes(fits_image(16, scaled, BZERO=0.5, BSCALE=2))
    pixels[primary_center] = float("nan")
    (directory / "float-nan.fits").write_bytes(fits_image(-32, pixels))

    # The source is readable, but trailing rows are missing. Both entry points
    # must retain the full-image read error.
    (directory / "truncated.fits").write_bytes(unsigned[:2880 + WIDTH * 2 * 160])
    (directory / "empty.dat").write_text("", encoding="ascii")
    (directory / "positions.dat").write_text(
        "".join("{} {} {}\n".format(x, y, label) for label, x, y, _ in POSITIONS),
        encoding="ascii",
    )
    (directory / "default.sex").write_text("SATUR_LEVEL 55000.0\n", encoding="ascii")
    (directory / "bad_region.lst").write_text("75 75 90 90\n", encoding="ascii")
    (directory / "calib.txt_param").write_text("0 0 0 1 22.0\n", encoding="ascii")


def check_photometry(program, directory):
    env = dict(os.environ, LC_ALL="C")
    for name in ("FORCED_PHOTOMETRY_EDGE_MARGIN_PIX", "FORCED_PHOTOMETRY_FRAME_CHECKS"):
        env.pop(name, None)

    def run(image, *args):
        return subprocess.run([str(program), image] + list(args) + [APERTURE],
                              cwd=str(directory), env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE)

    cases = [
        ("unsigned.fits", {}),
        ("unsigned.fits.gz", {}),
        ("signed-blank.fits", {"saturated": "detection"}),
        ("scaled.fits", {}),
        ("float-nan.fits", {"source": "nan_pixel"}),
    ]
    for image, exceptions in cases:
        batch = run(image, "--list", "positions.dat")
        assert batch.returncode == 0, (image, batch.stderr)
        rows = batch.stdout.splitlines()
        assert len(rows) == len(POSITIONS), (image, rows)
        for row, (label, x, y, status) in zip(rows, POSITIONS):
            single = run(image, x, y)
            expected = exceptions.get(label, status)
            assert single.returncode == 0, (image, label, single.stderr)
            fields = single.stdout.split()
            assert len(fields) == 3 and fields[-1].decode("ascii") == expected, (image, label, fields)
            values = row.split()
            assert values[0].decode("ascii") == label, (image, values)
            assert values[1:3] == ["{:.4f}".format(float(p)).encode("ascii") for p in (x, y)]
            assert values[3:] == fields, (image, label, values, fields)

    empty = run("unsigned.fits", "--list", "empty.dat")
    assert empty.returncode == 0 and not empty.stdout, (empty.stdout, empty.stderr)
    for args in (("127.37", "110.61"), ("--list", "positions.dat")):
        short = run("truncated.fits", *args)
        assert short.returncode == 1 and not short.stdout, (args, short.stdout, short.stderr)
        assert b"cannot read image pixels" in short.stderr, (args, short.stderr)


if __name__ == "__main__":
    repository = Path(__file__).resolve().parents[2]
    program = Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else repository / "util/forced_photometry"
    if not os.access(str(program), os.X_OK):
        sys.exit("Build VaST or supply the path to a compiled util/forced_photometry")
    with tempfile.TemporaryDirectory(prefix="vast-forced-photometry-") as work:
        make_fixtures(Path(work))
        check_photometry(program, Path(work))
    print("PASS forced-photometry window, list and FITS fallbacks")
