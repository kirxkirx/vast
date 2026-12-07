#!/usr/bin/env python3
"""
Planet position calculator using skyfield library.
Computes apparent positions of major planets for a given Julian Date.

Usage: python3 main.py calc -d JD [-observatory CODE] [-q]

Output format matches util/planets.sh:
  HH:MM:SS.SS +DD:MM:SS.S Planet_Name (X.Xmag)
"""

import os
import sys
import argparse
import math
import fcntl
import time
import glob
import socket

# Attempt imports - will fail gracefully if not available
try:
    from skyfield.api import Loader, Topos
    from skyfield.magnitudelib import planetary_magnitude
    SKYFIELD_AVAILABLE = True
except ImportError:
    SKYFIELD_AVAILABLE = False

# Data directory - shared with comet_finder to avoid duplicate ephemeris downloads
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
COMET_FINDER_DATA_DIR = os.path.join(SCRIPT_DIR, "..", "comet_finder", "data")
LOCAL_DATA_DIR = os.path.join(SCRIPT_DIR, "data")

# Ephemeris file
EPHEMERIDES_FILE = "de421.bsp"
# The ephemeris is kept in lib/catalogs/comet_finder/ of the VaST directory, where
# util/comet_finder/main.py keeps it and its list of comets (see the note at the top of that
# file): on a transient search server lib/catalogs of every working copy is a link to the
# reference copy, so all the copies share one file and it is downloaded once, not by every
# copy for itself. An ephemeris already in one of the data directories above is used from
# there.
VAST_DIR = os.path.dirname(os.path.dirname(SCRIPT_DIR))
SHARED_DATA_DIR = os.path.join(VAST_DIR, "lib", "catalogs", "comet_finder")
# How long to wait for another process that is downloading the ephemeris, how long a
# download may stand still, and how soon after a failed download the next one is tried
# (the same values as in util/comet_finder/main.py)
EPHEMERIS_WAIT_SEC = float(os.environ.get("COMET_FINDER_LIST_WAIT_SEC", 90))
EPHEMERIS_STALL_TIMEOUT_SEC = 60.0
EPHEMERIS_RETRY_SEC = 300.0

# MPC observatory data
LOCAL_OBSERVATORY_FILE = "ObsCodes.html"
OBSERVATORY_CACHE_FILE = "observatory_codes.csv"
MPC_OBSERVATORY_URL = "https://www.minorplanetcenter.net/iau/lists/ObsCodes.html"
MPC_OBSERVATORY_URL_BACKUP = "http://kirx.net/iau/lists/ObsCodes.html"

# Planets to compute (matching planets.sh)
PLANETS = [
    ("mercury", "Mercury"),
    ("venus", "Venus"),
    ("mars", "Mars"),
    ("jupiter barycenter", "Jupiter"),
    ("saturn barycenter", "Saturn"),
    ("uranus barycenter", "Uranus"),
    ("neptune barycenter", "Neptune"),
    ("pluto barycenter", "Pluto"),
    ("moon", "Moon"),
]

# Global loader
load = None


def main():
    global load

    if not SKYFIELD_AVAILABLE:
        echo("ERROR: skyfield library not available", force_output=True)
        sys.exit(1)

    args = parse_args()

    # Initialize loader with appropriate data directory
    data_dir = get_data_directory()
    load = Loader(data_dir)
    load.verbose = not args.quiet

    # Create timescale and date
    # Input JD is in UT, not TT - use utc or ut1 for proper handling
    ts = load.timescale()
    if args.date != 0:
        # Input is JD(UT) - use ut1 for better accuracy with UT input
        # Note: ut1 and utc are very close (within 0.9 seconds)
        date = ts.ut1_jd(args.date)
    else:
        date = ts.now()

    try:
        # Get observer position
        lat, lon = get_observer_position(args.lat, args.long, args.observatory)

        if args.command == 'calc':
            calc_planets(date, lat, lon, ts)
        else:
            echo(f"Unknown command: {args.command}", force_output=True)
            sys.exit(1)

    except Exception as e:
        echo(f"ERROR: {e}", force_output=True)
        sys.exit(1)


def get_data_directory():
    """
    Determine the data directory of this script (for the list of observatory codes).
    Prefers comet_finder's data directory if it exists.
    Creates local data directory if needed.
    The ephemeris has its own place, see find_ephemeris().
    """
    if os.path.exists(COMET_FINDER_DATA_DIR):
        echo(f"Using comet_finder data directory: {COMET_FINDER_DATA_DIR}")
        return COMET_FINDER_DATA_DIR

    # Fall back to local data directory
    if not os.path.exists(LOCAL_DATA_DIR):
        os.makedirs(LOCAL_DATA_DIR)
    echo(f"Using local data directory: {LOCAL_DATA_DIR}")
    return LOCAL_DATA_DIR


def shared_data_dir_or_none():
    """lib/catalogs/comet_finder/ of this VaST directory if files can be written there"""
    try:
        os.makedirs(SHARED_DATA_DIR, exist_ok=True)
    except OSError:
        return None
    if os.access(SHARED_DATA_DIR, os.W_OK | os.X_OK):
        return SHARED_DATA_DIR
    return None


def find_ephemeris():
    """Where the JPL ephemeris is, or where it is to be downloaded to.

    Returns (path, exists). The shared directory comes first; a file in a data directory
    (downloaded by an earlier version of the scripts, or copied with the VaST directory)
    is as good."""
    shared_path = os.path.join(SHARED_DATA_DIR, EPHEMERIDES_FILE)
    old_paths = [os.path.join(COMET_FINDER_DATA_DIR, EPHEMERIDES_FILE),
                 os.path.join(LOCAL_DATA_DIR, EPHEMERIDES_FILE)]
    for eph_path in [shared_path] + old_paths:
        if os.path.exists(eph_path):
            return eph_path, True
    if shared_data_dir_or_none() is not None:
        return shared_path, False
    return os.path.join(load.directory, EPHEMERIDES_FILE), False


def open_ephemeris(eph_path):
    # (skyfield downloads the file if it is not in the directory of the loader)
    return Loader(os.path.dirname(eph_path), verbose=load.verbose)(os.path.basename(eph_path))


def remove_quietly(path):
    try:
        os.remove(path)
    except OSError:
        pass


def load_ephemeris():
    """
    Load the JPL ephemeris, downloading it first if this installation does not have it -
    once, whatever the number of processes that need it now.

    This script and util/comet_finder/main.py run at the same time, and on a transient
    search server so do the copies of both in every working copy; all of them look for the
    file in the same shared directory. The one that gets the lock downloads (skyfield
    writes to a temporary name and renames the complete file into place), the others wait
    for the file: as long as the download goes on, EPHEMERIS_WAIT_SEC at most, after which
    util/planets.sh and util/comets.sh ask JPL HORIZONS for this run. The lock is an flock,
    which the system releases if its holder dies, so there is no stale lock to break; the
    lock file itself is never removed (two processes could then lock two different files of
    the same name). A download that failed is not repeated before EPHEMERIS_RETRY_SEC.

    Keep in step with download_ephemeris() of util/comet_finder/main.py: the two have to
    agree on the names of the file, the lock and the failure marker.
    """
    eph_path, ephemeris_exists = find_ephemeris()
    if ephemeris_exists:
        echo(f"Using the ephemeris {eph_path}")
        return open_ephemeris(eph_path)

    echo("Ephemeris not found, downloading...")
    os.makedirs(os.path.dirname(eph_path), exist_ok=True)
    failure_marker_path = eph_path + ".fetch_failed"
    wait_until = time.time() + EPHEMERIS_WAIT_SEC
    with open(eph_path + ".lock", "a") as lock_file:
        while True:
            try:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                # Another process is downloading
                if os.path.exists(eph_path):
                    echo("Ephemeris downloaded by another process")
                    return open_ephemeris(eph_path)
                if time.time() >= wait_until:
                    raise TimeoutError("another process is still downloading the ephemeris")
                time.sleep(1)
        try:
            if os.path.exists(eph_path):
                echo("Ephemeris downloaded by another process")
                return open_ephemeris(eph_path)
            try:
                failure_marker_age_sec = time.time() - os.stat(failure_marker_path).st_mtime
            except OSError:
                failure_marker_age_sec = None
            if failure_marker_age_sec is not None and 0 <= failure_marker_age_sec < EPHEMERIS_RETRY_SEC:
                raise ConnectionError("the download of the ephemeris failed a moment ago - not trying again yet")
            # Whoever holds the lock is the only one downloading here, so any temporary file
            # of skyfield (de421.bsp.download, .download2, ...) was left by a killed process
            for leftover in glob.glob(glob.escape(eph_path) + ".download*"):
                remove_quietly(leftover)
            previous_socket_timeout = socket.getdefaulttimeout()
            socket.setdefaulttimeout(EPHEMERIS_STALL_TIMEOUT_SEC)
            try:
                eph = open_ephemeris(eph_path)
            except Exception:
                try:
                    with open(failure_marker_path, "w") as failure_marker:
                        failure_marker.write("%d\n" % int(time.time()))
                except OSError:
                    pass
                for leftover in glob.glob(glob.escape(eph_path) + ".download*"):
                    remove_quietly(leftover)
                raise
            finally:
                socket.setdefaulttimeout(previous_socket_timeout)
            remove_quietly(failure_marker_path)
            return eph
        finally:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)


def calc_planets(date, lat, lon, ts):
    """Calculate and print positions of all planets."""
    eph = load_ephemeris()

    earth = eph['earth']
    sun = eph['sun']

    # Create observer location
    # If lat=0 and lon=0 (default geocentric), use Earth center directly
    # This matches HORIZONS behavior with MPC code 500
    if lat == 0.0 and lon == 0.0:
        observer = earth
        echo("Using geocentric observer (Earth center)")
    else:
        observer = earth + Topos(latitude_degrees=lat, longitude_degrees=lon)

    for skyfield_name, display_name in PLANETS:
        try:
            planet = eph[skyfield_name]

            # Compute apparent position from observer
            astrometric = observer.at(date).observe(planet)
            apparent = astrometric.apparent()
            ra, dec, distance = apparent.radec()

            # Compute magnitude
            mag = compute_magnitude(skyfield_name, date, observer, planet, sun, eph)

            # Format output to match planets.sh
            ra_str = format_ra(ra)
            dec_str = format_dec(dec)

            print(f"{ra_str} {dec_str} {display_name} ({mag:.1f}mag)")

        except Exception as e:
            echo(f"Error computing {display_name}: {e}")


def compute_magnitude(planet_name, date, observer, planet, sun, eph):
    """
    Compute apparent magnitude of a planet.
    Uses skyfield's planetary_magnitude where available, otherwise estimates.
    """
    earth = eph['earth']

    # Get distances
    sun_to_planet = sun.at(date).observe(planet).distance().au
    earth_to_planet = observer.at(date).observe(planet).distance().au
    sun_to_earth = sun.at(date).observe(earth).distance().au

    # For Moon, use a simple formula
    if planet_name == "moon":
        # Moon apparent magnitude varies roughly from -2.5 to -12.7
        # Simplified formula based on phase and distance
        # Full moon at mean distance ~ -12.7, new moon not visible
        # This is approximate - real magnitude depends on phase angle
        phase_angle = compute_phase_angle(sun_to_planet, earth_to_planet, sun_to_earth)
        # Very rough approximation
        if phase_angle > 170:  # Near new moon
            return 99.9  # Not visible
        mag = -12.7 + 0.026 * phase_angle  # Rough linear approximation
        return max(-13.0, min(mag, 0.0))

    # For Pluto, use simple formula
    if planet_name == "pluto barycenter":
        # Pluto has H=15.1, G=0.15 approximately
        H = -1.0  # Absolute magnitude (adjusted for Pluto's actual brightness)
        phase_angle = compute_phase_angle(sun_to_planet, earth_to_planet, sun_to_earth)
        # Standard HG magnitude formula (simplified)
        mag = H + 5 * math.log10(sun_to_planet * earth_to_planet)
        return mag

    # Try skyfield's planetary_magnitude for major planets
    try:
        # planetary_magnitude expects the apparent position
        astrometric = observer.at(date).observe(planet)
        apparent = astrometric.apparent()
        mag = planetary_magnitude(apparent)
        return mag
    except Exception:
        pass

    # Fallback: approximate magnitudes using standard formulas
    # Absolute magnitudes (H) for planets at 1 AU from Sun and Earth
    abs_mags = {
        "mercury": -0.36,
        "venus": -4.40,
        "mars": -1.52,
        "jupiter barycenter": -9.40,
        "saturn barycenter": -8.88,
        "uranus barycenter": -7.19,
        "neptune barycenter": -6.87,
    }

    if planet_name in abs_mags:
        H = abs_mags[planet_name]
        phase_angle = compute_phase_angle(sun_to_planet, earth_to_planet, sun_to_earth)

        # Simple magnitude formula
        mag = H + 5 * math.log10(sun_to_planet * earth_to_planet)

        # Phase angle correction (approximate)
        if planet_name in ["mercury", "venus"]:
            # Inner planets have significant phase effects
            mag += 0.01 * phase_angle

        return mag

    # Default fallback
    return 99.9


def compute_phase_angle(r_sun_planet, r_earth_planet, r_sun_earth):
    """Compute phase angle in degrees using law of cosines."""
    # cos(phase) = (r_sp^2 + r_ep^2 - r_se^2) / (2 * r_sp * r_ep)
    try:
        cos_phase = (r_sun_planet**2 + r_earth_planet**2 - r_sun_earth**2) / (2 * r_sun_planet * r_earth_planet)
        cos_phase = max(-1, min(1, cos_phase))  # Clamp to valid range
        return math.degrees(math.acos(cos_phase))
    except:
        return 0.0


def format_ra(ra):
    """Format RA as HH:MM:SS.SS"""
    h, m, s = ra.hms()
    return f"{int(h):02d}:{int(m):02d}:{s:05.2f}"


def format_dec(dec):
    """Format Dec as +DD:MM:SS.S"""
    sign, d, m, s = dec.signed_dms()
    sign_char = '+' if sign >= 0 else '-'
    return f"{sign_char}{int(d):02d}:{int(m):02d}:{s:04.1f}"


def get_observer_position(lat, lon, observatory_code):
    """Get observer position from direct coordinates or MPC observatory code."""
    if observatory_code:
        echo(f"Using MPC observatory code: {observatory_code}")
        lat, lon = get_observatory_coordinates(observatory_code)
        echo(f"Observatory coordinates: Lat {lat}, Lon {lon}")

    return lat, lon


def get_observatory_coordinates(code):
    """Get observatory coordinates from MPC code."""
    import pandas as pd

    global load
    cache_path = os.path.join(load.directory, OBSERVATORY_CACHE_FILE)

    # Try to load from local ObsCodes.html first
    if os.path.exists(LOCAL_OBSERVATORY_FILE):
        echo(f"Using local observatory file: {LOCAL_OBSERVATORY_FILE}")
        with open(LOCAL_OBSERVATORY_FILE, 'r', encoding='utf-8') as f:
            observatories = parse_observatory_data(f.read())
    elif os.path.exists(cache_path):
        echo("Using cached observatory data")
        observatories = pd.read_csv(cache_path)
    else:
        echo("Downloading observatory data...")
        observatories = fetch_observatory_data_with_lock(cache_path)

    # Find observatory
    obs = observatories[observatories['code'].str.upper() == code.upper()]

    if obs.empty:
        raise ValueError(f"Observatory code '{code}' not found")

    lat = obs.iloc[0]['latitude']
    lon = obs.iloc[0]['longitude']

    echo(f"Found observatory: {obs.iloc[0].get('name', 'Unknown')}")
    return lat, lon


def fetch_observatory_data_with_lock(cache_path):
    """
    Fetch observatory data with file locking to prevent race conditions
    when planet_finder and comet_finder run simultaneously.
    """
    import pandas as pd

    lock_path = cache_path + ".lock"

    # Create directory if needed
    cache_dir = os.path.dirname(cache_path)
    if cache_dir and not os.path.exists(cache_dir):
        os.makedirs(cache_dir)

    # Check if cache already exists (another process might have created it)
    if os.path.exists(cache_path):
        echo("Using cached observatory data (created by another process)")
        return pd.read_csv(cache_path)

    max_wait = 60  # 1 minute max wait
    wait_time = 0

    try:
        lock_file = open(lock_path, 'w')
        while wait_time < max_wait:
            try:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                # Got the lock - check if another process created cache while we waited
                if os.path.exists(cache_path):
                    echo("Using cached observatory data (created by another process)")
                    fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
                    lock_file.close()
                    return pd.read_csv(cache_path)

                # Download and cache
                observatories = fetch_observatory_data()
                observatories.to_csv(cache_path, index=False)
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
                lock_file.close()
                return observatories

            except IOError:
                # Another process has the lock - wait
                echo(f"Waiting for observatory data download... {wait_time}s")
                time.sleep(2)
                wait_time += 2

                # Check if it's now available
                if os.path.exists(cache_path):
                    lock_file.close()
                    return pd.read_csv(cache_path)

        lock_file.close()
        raise TimeoutError("Timeout waiting for observatory data download")

    except TimeoutError:
        raise
    except Exception as e:
        # Clean up lock file on error
        try:
            os.remove(lock_path)
        except:
            pass
        raise


def fetch_observatory_data():
    """Fetch MPC observatory data with fallback."""
    import requests

    for url in [MPC_OBSERVATORY_URL, MPC_OBSERVATORY_URL_BACKUP]:
        try:
            echo(f"Trying {url}")
            response = requests.get(url, timeout=30)
            if response.status_code == 200:
                return parse_observatory_data(response.text)
        except Exception as e:
            echo(f"Failed: {e}")

    raise ConnectionError("Cannot download observatory data")


def parse_observatory_data(data_text):
    """Parse MPC observatory data."""
    import pandas as pd

    data = []
    for line in data_text.splitlines():
        if len(line) >= 30:
            try:
                code = line[0:3].strip()
                if not code:
                    continue

                longitude = float(line[4:13])
                cos_phi = float(line[13:21])
                sin_phi = float(line[21:30])

                # Geocentric latitude
                geocentric_lat = math.degrees(math.atan2(sin_phi, cos_phi))

                # Convert to geodetic latitude
                f = 1/298.257223563  # WGS84 flattening
                geodetic_lat = math.degrees(math.atan(math.tan(math.radians(geocentric_lat)) / ((1 - f) ** 2)))

                name = line[30:].strip()

                data.append({
                    'code': code,
                    'longitude': longitude,
                    'latitude': geodetic_lat,
                    'name': name
                })
            except (ValueError, IndexError):
                continue

    return pd.DataFrame(data)


def echo(text, force_output=False):
    """Print message to stderr if verbose or forced."""
    global load
    if load is None or load.verbose or force_output:
        print(text, file=sys.stderr)


def parse_args():
    parser = argparse.ArgumentParser(
        prog='planet_finder',
        description='Calculate positions of major planets using skyfield.'
    )

    parser.add_argument(
        'command',
        type=str,
        help='Command: calc'
    )

    parser.add_argument(
        '-date', '-d',
        type=float,
        help='Date in JD (TT) format',
        default=0.0
    )

    parser.add_argument(
        '-observatory', '-obs',
        type=str,
        help='MPC observatory code',
        default=None
    )

    parser.add_argument(
        '-lat',
        type=float,
        help='Observer latitude (degrees, North positive)',
        default=0.0
    )

    parser.add_argument(
        '-long',
        type=float,
        help='Observer longitude (degrees, East positive)',
        default=0.0
    )

    parser.add_argument(
        '--quiet', '-q',
        action='store_true',
        help='Suppress verbose output'
    )

    if len(sys.argv) == 1:
        parser.print_help(sys.stderr)
        sys.exit(1)

    return parser.parse_args()


if __name__ == "__main__":
    main()
