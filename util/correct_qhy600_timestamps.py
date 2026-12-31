#!/usr/bin/env python3
"""Correct QHY600M-TTU1/TTU2 rolling-shutter timestamps in VaST lightcurves.

Run as util/correct_qhy600_timestamps.py in the VaST directory, after all
frame-wise photometry steps and before transient reporting. The JD of each
out*.dat row is moved from the nominal mid-exposure time (DATE-OBS + EXPTIME/2)
to the GNSS-calibrated mid-exposure time of the detector row where the source
was measured.

Only a JD that still matches the nominal time is changed, so reruns, interrupted
runs and manual time corrections cannot cause a double shift. The outcome is one
line in vast_summary.log and on stderr, counting measurements as
  corrected   by this or an earlier run
  ineligible  other camera or readout setup
  unreadable  no usable FITS header
  unexpected  JD or Y disagrees with the header, e.g. a manual time correction
"""
import glob
import math
import os
import sys
import tempfile
import warnings
from collections import Counter

SUMMARY = "vast_summary.log"
NOTE = "QHY600 timestamp correction"
STATUSES = ("corrected", "ineligible", "unreadable", "unexpected")
SECONDS_PER_DAY = 86400.0
TOLERANCE = 0.003  # seconds, JDs in out*.dat are rounded to 1e-8 day (0.9 ms)

# Camera setup for which the correction was calibrated
TELESCOPES = ("QHY600M-TTU1", "QHY600M-TTU2")
SOFTWARE = ("N.I.N.A. 3.2.", "N.I.N.A. 3.3.")
PROFILE = {
    "INSTRUME": "QHY600M",
    "READOUTM": "2CMS-0",
    "QHY_LP": 85000.0,  # row period, ns
    "NAXIS1": 9576,
    "NAXIS2": 6388,
    "XBINNING": 1,
    "YBINNING": 1,
    "ROWORDER": "TOP-DOWN",
    "IMAGETYP": "LIGHT",
}


def eligible(header):
    """Return True if a FITS header matches the calibrated camera setup."""
    duration = header.get("EXPTIME")
    if not isinstance(duration, (float, int)) or not 0 < duration < math.inf:
        return False
    # A conflicting SDK duration or observing site invalidates the TTU
    # calibration. The SDK durations are in seconds and microseconds.
    try:
        for key, factor in (("QHY_EXP", 1.), ("QHY_AET", 1e-6)):
            if key in header and not abs(float(header[key])*factor - duration) < .001:
                return False
        for key, site in (("SITELAT", 33.74828), ("SITELONG", -101.95839)):
            if key in header and not abs(float(header[key]) - site) < .005:
                return False
    except (TypeError, ValueError):
        return False
    return (
        all(header.get(key) == value for key, value in PROFILE.items())
        and header.get("NAXIS") == 2
        and header.get("QHY_LEM") is True
        and header.get("TIMESYS", "UTC") in ("UTC", "UT")
        and header.get("TELESCOP") in TELESCOPES
        and str(header.get("SWCREATE")).startswith(SOFTWARE)
        and header.get("XORGSUBF", 0) == 0
        and header.get("YORGSUBF", 0) == 0
        and "GPS_SUTC" not in header and "GPS_EUTC" not in header
    )


def correction_seconds(y):
    """Return seconds to add to DATE-OBS + EXPTIME/2 at one-based detector row y."""
    y = float(y)
    if not 1 <= y <= PROFILE["NAXIS2"]:
        raise ValueError(f"QHY600 detector row is outside 1..6388: {y}")
    # Fitted to GNSS satellite trails using ESA SP3 orbits.
    # Held-out residuals: median 27 ms, 95th percentile 92 ms.
    return 0.98 + 0.000085 * (y - 3194.5)


def nominal_midpoint(path, scale):
    """Return (mid-exposure JD, None), or (None, status) if the frame is skipped."""
    from astropy.io import fits  # here to keep importing this module lightweight
    from astropy.time import Time

    try:
        with fits.open(path) as hdus:
            header = next(h.header for h in hdus if h.is_image and h.header.get("NAXIS") == 2)
        if not eligible(header):
            return None, "ineligible"
        start = Time(header["DATE-OBS"], format="isot", scale="utc")
        half_exposure = header["EXPTIME"] / 2 / SECONDS_PER_DAY
        return getattr(start, scale).jd + half_exposure, None
    except (OSError, ValueError, KeyError, TypeError, EOFError, StopIteration):
        return None, "unreadable"


def correct_row(row, fields, nominal):
    """Return (row, status), shifting the JD only if it is still the nominal one."""
    token = fields[0]
    try:
        jd = float(token)
        shift = correction_seconds(float(fields[4]))
    except ValueError:
        return row, "unexpected"
    offset = (jd - nominal) * SECONDS_PER_DAY
    if abs(offset) <= TOLERANCE:
        decimals = max(8, len(token.partition(b".")[2]))
        corrected = f"{jd + shift / SECONDS_PER_DAY:.{decimals}f}".encode()
        return row.replace(token, corrected, 1), "corrected"
    if abs(offset - shift) <= TOLERANCE:
        return row, "corrected"  # by an earlier run
    return row, "unexpected"


def replace_file(path, data):
    """Atomically replace a file in the current directory."""
    with tempfile.NamedTemporaryFile(dir=".", delete=False) as f:
        f.write(data)
        os.fchmod(f.fileno(), os.stat(path).st_mode & 0o777)
    os.replace(f.name, path)


def correct_lightcurves(scale):
    """Correct all out*.dat files and return the number of rows per status."""
    frames = {}  # image name -> result of nominal_midpoint()
    counts = Counter()
    for path in glob.glob("out*.dat"):
        with open(path, "rb") as f:
            old_rows = f.readlines()
        new_rows = []
        for row in old_rows:
            fields = row.split(None, 7)
            if len(fields) > 6 and fields[0][:1].isdigit():  # not a comment
                name = fields[6]
                if name not in frames:
                    frames[name] = nominal_midpoint(os.fsdecode(name), scale)
                nominal, status = frames[name]
                if nominal is not None:
                    row, status = correct_row(row, fields, nominal)
                counts[status] += 1
            new_rows.append(row)
        if new_rows != old_rows:
            replace_file(path, b"".join(new_rows))
    return counts


def write_note(note):
    """Put the note at the end of the summary log, replacing any earlier one."""
    with open(SUMMARY, "rb") as f:
        lines = [line for line in f if not line.startswith(NOTE.encode())]
    if lines and not lines[-1].endswith(b"\n"):
        lines.append(b"\n")
    replace_file(SUMMARY, b"".join(lines) + note.encode() + b"\n")
    print(note, file=sys.stderr)


def main():
    warnings.simplefilter("ignore")  # keep astropy messages out of the status
    with open(SUMMARY, "rb") as f:
        # Assume UTC if the time system is not stated. A wrong guess is harmless:
        # the JDs would not match the header time and would be left alone.
        is_tt = b"JD time system (TT/UTC/UNKNOWN): TT" in f.read()
    counts = correct_lightcurves("tt" if is_tt else "utc")
    outcome = "applied" if counts["corrected"] else "skipped"
    details = ", ".join(f"{counts[status]} {status}" for status in STATUSES)
    write_note(f"{NOTE} {outcome} ({details})")


if __name__ == "__main__":
    try:
        main()
    except (ImportError, OSError) as error:
        try:
            write_note(f"{NOTE} incomplete")
        except OSError:
            pass
        sys.exit(f"Warning: {NOTE} did not finish ({error})")
