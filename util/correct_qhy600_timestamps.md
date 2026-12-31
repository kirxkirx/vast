# TTU QHY600M timing correction

## Light curves

When processing TTU Q1 or Q2, the transient factory runs
`python3 util/correct_qhy600_timestamps.py` after magnitude calibration.
The result appears in the terminal, the processing log and a single line
at the end of `vast_summary.log`. The UNMW field verdict is unchanged.
For other workflows run the same command manually in the VaST working
directory **after** steps that group measurements by frame JD. Python 3
and Astropy must be installed for the interpreter running the tool.

This overwrites the JDs in `out*.dat`. It keeps all other columns and
the FITS images unchanged. It checks the original FITS header of each
distinct image and only shifts rows still at the nominal midpoint within
3 ms. The count of corrected rows includes previously corrected rows.
Rerunning after an interruption is safe. Check the counts of unreadable
headers and unexpected dates or coordinates before using the results.

For an eligible exposure the physical UTC midpoint in seconds is

    DATE-OBS + EXPTIME/2 + 0.98 + 0.000085 * (Y - 3194.5)

Y is the fractional SExtractor detector row in column 5. Row 1 is the
first row in the original FITS image. The additive correction ranges
from +0.7085525 s to +1.2514475 s. VaST already included EXPTIME/2.
Use the same rule for every long-mode exposure duration. The spacecraft
worker and standalone recorder read their own FITS headers and use the
fitted source row, independently of the light curves. Update VaST before
updating the UNMW worker. Old measurements retain their original times
until explicitly remeasured. The standalone recorder warns about legacy
entries when merging new measurements into an existing MPC file.

The profile in `util/correct_qhy600_timestamps.py` requires TTU1 or TTU2,
QHY600M, N.I.N.A. 3.2 or 3.3, 2CMS-0, long mode (QHY_LEM true), 85000 ns
per line and native top-down, unbinned 9576 x 6388 light frames. Use only
the original detector geometry. Resampled or flipped images that retain
all the original headers cannot be distinguished by this tool. DATE-OBS
must denote the software command in UTC. The constant includes any host
clock offset. Recheck the delay after changing acquisition software,
computer or camera settings.

## Accuracy and checks

For steady sources in 20 s exposures, allow about 0.05 s RMS for the
corrected midpoint. On Dec 11 and 16, 2026 UTC, 69 clear GNSS trails
in 67 exposures held out of the calibration gave 46 ms RMS, a median
absolute residual of 27 ms and a 95th percentile of 92 ms. Trail fitting,
plate and orbit errors contribute to these residuals. A brief flash can
occur anywhere within the exposure. A six-decimal MPC date introduces
up to 43.2 ms of additional rounding error.

Run `util/examples/test_correct_qhy600_timestamps.py` for the light-curve
tests. For a whole observing night, use the
[UNMW GNSS clock check](https://github.com/kirxkirx/unmw/blob/main/gnss_clock.md).
