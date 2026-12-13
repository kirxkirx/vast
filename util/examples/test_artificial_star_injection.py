#!/usr/bin/env python3
"""Compare the artificial-star writer with a full-frame Gaussian at every pixel."""
import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import warnings

import numpy as np
from astropy.io import fits


def full_frame(source, output, positions, fwhm):
    with fits.open(source) as hdus:
        data = hdus[0].data.copy()
        header = hdus[0].header.copy()
    y, x = np.indices(data.shape)
    addition = np.zeros(data.shape, dtype=np.float64)
    sigma = fwhm / 2.355
    for cx, cy, flux in positions:
        amplitude = flux / (2 * np.pi * sigma * sigma)
        addition += amplitude * np.exp(-(((x - cx) / sigma) ** 2 +
                                         ((y - cy) / sigma) ** 2) / 2)
    result = data + addition
    if np.issubdtype(data.dtype, np.integer):
        limits = np.iinfo(data.dtype)
        result = np.round(np.clip(result, limits.min, limits.max)).astype(data.dtype)
    fits.PrimaryHDU(result, header).writeto(output, overwrite=True)


def main():
    script = (Path(__file__).resolve().parents[1] / "artificial_star_test_for_transient_search"
              / "insert_artificial_stars_in_image.py")
    spec = importlib.util.spec_from_file_location("injector", str(script))
    injector = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(injector)

    random = np.random.RandomState(5182)
    # Fractional edges and overlaps exercise coordinate origin and addition order.
    positions = [(-0.6, 20, 1e3), (192.2, 136.8, -2e7), (-10000, 41, 1e8),
                 (87.3, 52.1, 15.3), (87.3, 52.1, 1e-8), (36, 69, 2e8)]
    positions += list(zip(random.uniform(-30, 223, 16), random.uniform(-30, 167, 16),
                          random.uniform(-1000, 6000, 16)))
    checked = 0
    with tempfile.TemporaryDirectory(prefix="vast-injector-") as temp:
        base = Path(temp)
        source, old, new = [base / (name + ".fits") for name in ("input", "full", "bounded")]
        for dtype in (np.uint16, np.int16, np.float32, np.float64):
            data = random.uniform(0, 3000, (137, 193)).astype(dtype)
            cases = [(width, positions) for width in (0.45, 2.355, 21.5)]
            if np.issubdtype(dtype, np.floating):
                data[1, :4] = [np.nan, np.inf, -np.inf, -0.]
                cases.extend([(2.355, [(np.nan, 2, 0.1)]), (2.355, [(10, 9, np.inf)]),
                              (-2.355, positions), (np.inf, positions)])
            fits.PrimaryHDU(data, fits.Header({"OBJECT": "overlapping test sources"})).writeto(
                source, overwrite=True)
            for width, stars in cases:
                xs, ys, fluxes = zip(*stars)
                with warnings.catch_warnings(), contextlib.redirect_stdout(io.StringIO()):
                    warnings.simplefilter("ignore", RuntimeWarning)
                    full_frame(source, old, stars, width)
                    injector.insert_artificial_star(source, new, xs, ys, fluxes, width)
                # The full FITS bytes check header cards, scaling, storage type,
                # integer clipping and all floating pixels, including NaNs.
                if old.read_bytes() != new.read_bytes():
                    raise AssertionError("FITS difference for {} and FWHM {}".format(dtype, width))
                checked += 1
    print("{} full-frame and bounded FITS files matched byte for byte.".format(checked))


if __name__ == "__main__":
    main()
