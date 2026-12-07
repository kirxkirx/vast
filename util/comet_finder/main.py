#!/usr/bin/env python3

import pandas as pd
from skyfield.api import Loader, Topos, Time
from skyfield.data import mpc
from skyfield.constants import GM_SUN_Pitjeva_2005_km3_s2 as GM_SUN
import math, datetime, os, argparse, sys
import requests
import fcntl
import time
import io
import glob
import socket


DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")
COMETS_DATA_URL = "https://www.minorplanetcenter.net/iau/MPCORB/CometEls.txt"
COMETS_DATA_URL_BACKUP = "http://kirx.net/iau/MPCORB/CometEls.txt"
MPC_OBSERVATORY_URL = "https://www.minorplanetcenter.net/iau/lists/ObsCodes.html"
MPC_OBSERVATORY_URL_BACKUP = "http://kirx.net/iau/lists/ObsCodes.html"
FILTERED_COMETS_FILE = os.path.join(DIR, "filtered_comets.csv")

# ---------------------------------------------------------------------------------------
# The list of currently bright comets (filtered_comets.csv) and how it is kept up to date
#
# Making the list takes a download of the MPC elements (CometEls.txt) and about 20 s of
# computing (the magnitude of each of the ~1000 comets), so it is made once and reused:
# with the list at hand the positions for a date take under a second. It has to be remade
# from time to time: the MPC re-issues the elements every day with a new osculation epoch
# (the two-body positions computed here get worse away from that epoch: 5 arcsec after a
# year and 30 arcsec after two for 29P), and new comets are discovered.
#
# WHERE the list is kept: lib/catalogs/comet_finder/ of the VaST directory, not the data/
# directory next to this script. When VaST runs as a transient search server (unmw), every
# field is processed in its own copy of the VaST directory, made with rsync, in which
# lib/catalogs is a symbolic link to lib/catalogs of the reference copy. So this is the one
# place all the copies share: they read the same list, and its modification time is that
# of the last update (in a working copy the files copied by rsync --no-times all carry the
# time of the copy, so the age of anything in data/ cannot be told there).
#
# WHEN it is remade: when it is older than COMET_FINDER_LIST_MAX_AGE_SEC (a day), always
# for the current date, whatever date the positions are asked for.
#
# WHO remakes it: one process. Many copies of this script start within seconds of each
# other (one per field) and all find the same old list. Each tries to create a claim file
# whose name is made of the version (modification time and size) of the list it wants to
# replace; the file is created with O_CREAT|O_EXCL, which only one process can do. The
# winner downloads the elements and makes the new list. All the others go on at once with
# the list that is there: an old list is a perfectly good list for one more run. Nobody
# waits, except when there is no list at all (the very first run): then the others wait
# for the winner, for COMET_FINDER_LIST_WAIT_SEC at most and only while it is at work.
# There is no lock to release or to break: a claim is about one version of the list and
# means nothing once that version is replaced (the winner removes it then). If the winner
# fails or is killed, the list stays as it is, the claim stays too (marked as failed) and
# keeps the others from repeating the attempt, and the name of the claim changes after
# COMET_FINDER_LIST_RETRY_SEC (6 hours; 5 minutes while there is no list at all), so that
# one process, again, tries then. The MPC is asked once per update however many copies are
# running, and at most once per 6 hours while it cannot be reached. (Two processes can both
# download only if they start within the seconds an update takes on the two sides of one of
# those retry boundaries; each still replaces the list in one piece.)
#
# HOW it is written: to a temporary file in the same directory, which is then renamed over
# the list. A reader finds either the old list or the new one, never a part of one, and
# needs no lock.
#
# If lib/catalogs/comet_finder/ cannot be written, all of this happens in data/ instead:
# in a working copy of a transient search server that means for that copy alone.
#
# The JPL ephemeris (de421.bsp, 17 MB) is kept in the same shared directory, for the same
# reason. It never changes, so it is downloaded once per installation - by one process:
# kept in data/, as it used to be, it was downloaded by every working copy for itself, at
# the same time, in every run, unless the reference copy happened to have it. Here nobody
# can go on without the file, so the others do wait for the one that downloads (see
# load_eph() below). An ephemeris already in data/ is used from there.
VAST_DIR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SHARED_DATA_DIR = os.path.join(VAST_DIR, "lib", "catalogs", "comet_finder")
DEFAULT_MIN_MAG = 18.0
COMET_LIST_MAX_AGE_SEC = float(os.environ.get("COMET_FINDER_LIST_MAX_AGE_SEC", 86400))
COMET_LIST_RETRY_SEC = max(1.0, float(os.environ.get("COMET_FINDER_LIST_RETRY_SEC", 21600)))
# Without any list every run has to do without the local comet positions, so the next
# attempt to make the first one comes sooner
COMET_LIST_RETRY_NO_LIST_SEC = min(COMET_LIST_RETRY_SEC, 300.0)
# The transient search gives util/comets.sh 200 s in all: the wait has to leave time for
# asking JPL HORIZONS instead (making the list takes about 25 s)
COMET_LIST_WAIT_SEC = float(os.environ.get("COMET_FINDER_LIST_WAIT_SEC", 90))
# A mirror of CometEls.txt to ask instead of the two servers above
COMETS_DATA_URL_FROM_ENVIRONMENT = os.environ.get("COMET_FINDER_ELEMENTS_URL", "")
# A complete CometEls.txt is about 166 kB (2026-12); the floor is far below that
COMETS_DATA_MINIMUM_SIZE_BYTES = 50000
# The ephemeris: how long to wait for another process that is downloading it, how long a
# download may stand still, and how soon after a failed download the next one is tried
EPHEMERIS_WAIT_SEC = COMET_LIST_WAIT_SEC
EPHEMERIS_STALL_TIMEOUT_SEC = 60.0
EPHEMERIS_RETRY_SEC = 300.0
OBSERVATORY_CACHE_FILE = os.path.join(DIR, "observatory_codes.csv")
LOCAL_OBSERVATORY_FILE = "ObsCodes.html"
EPHEMERIDES_FILE = "de421.bsp"


load = Loader(DIR)


def main():
    args = parse_args()
    
    load.verbose = args.quiet != True

    # Create date from argument
    # Input JD is in UT, not TT - use ut1 for proper handling
    ts = load.timescale()
    if args.date != 0:
        date = ts.ut1_jd(args.date)
    else:
        date = ts.now()  
        
    start_time = datetime.datetime.now()

    try:
        # Get lat/long either from direct input or observatory code
        lat, long = get_observer_position(args.lat, args.long, args.observatory)
        
        if args.command == 'calc':
            calc(date, args.mag, lat, long, args.file, args.force)
        elif args.command == 'prepare':
            prepare(date, args.mag, lat, long)
        else:
            print("-> Unknown command:", args.command, file=sys.stderr)
            sys.exit(1)
                
        end_time = datetime.datetime.now()
        echo(f"-> Execution time: {end_time - start_time}.")
    except Exception as e:
        # Always show errors even in quiet mode
        echo(f"-> Error: {e}", force_output=True)
        exit(1)


def get_observer_position(lat, long, observatory_code):
    """Get observer's latitude and longitude either directly or via MPC observatory code"""
    if observatory_code:
        echo(f"-> Using MPC observatory code: {observatory_code}")
        lat, long = get_observatory_coordinates(observatory_code)
        echo(f"-> Observatory coordinates (geodetic): Lat {lat}, Long {long}")
    
    # Always print the final coordinates to stderr, regardless of source
    import sys
    print(f"Observer position (geodetic, East longitudes are positive): Latitude = {lat}, Longitude = {long}", file=sys.stderr)
    
    # Verify coordinates are within valid ranges
    if lat < -90 or lat > 90:
        echo(f"-> Warning: Latitude {lat} is outside valid range [-90, 90]", force_output=True)
    if long < -180 or long > 180:
        echo(f"-> Warning: Longitude {long} is outside valid range [-180, 180]", force_output=True)
    
    return lat, long


def get_observatory_coordinates(code):
    """Get observatory coordinates by MPC code"""
    # Check if we have observatory data
    observatories = None

    try:
        # First check if local file exists in current directory
        if os.path.exists(LOCAL_OBSERVATORY_FILE):
            echo(f"-> Using local observatory data file: {LOCAL_OBSERVATORY_FILE}")
            with open(LOCAL_OBSERVATORY_FILE, 'r', encoding='utf-8') as f:
                observatories = parse_observatory_data(f.read())
        # Then check if we have cached data
        elif os.path.exists(OBSERVATORY_CACHE_FILE):
            echo("-> Using cached observatory data")
            observatories = pd.read_csv(OBSERVATORY_CACHE_FILE)
        # Finally download if needed
        else:
            echo("-> Downloading MPC observatory data")
            observatories = fetch_observatory_data_with_lock()
            # Cache for future use (already done in fetch_observatory_data_with_lock)
        
        # Add debugging info about available codes
        echo(f"-> Number of observatories loaded: {len(observatories)}")
        echo(f"-> First few observatory codes: {observatories['code'].head(5).tolist()}")
        
        # Find the observatory by code (case insensitive comparison)
        # Some MPC codes might be lowercase in the file but uppercase in user input or vice versa
        observatory = observatories[observatories['code'].str.upper() == code.upper()]
        
        if observatory.empty:
            raise ValueError(f"Observatory code '{code}' not found in MPC database")
        
        lat = observatory.iloc[0]['latitude']  # This is now geodetic latitude
        lon = observatory.iloc[0]['longitude']
        
        if 'geocentric_latitude' in observatory.iloc[0]:
            geocentric_lat = observatory.iloc[0]['geocentric_latitude']
            echo(f"-> Found observatory: {observatory.iloc[0]['name']}")
            echo(f"-> Geocentric lat={geocentric_lat}, Geodetic lat={lat}, lon={lon}")
        else:
            echo(f"-> Found observatory: {observatory.iloc[0]['name']}, lat={lat}, lon={lon}")
            
        return lat, lon
        
    except Exception as e:
        echo(f"-> Error in get_observatory_coordinates: {e}", force_output=True)
        echo(f"-> Debug info: Looking for code '{code}'", force_output=True)
        raise


def fetch_observatory_data_with_lock():
    """
    Fetch observatory data with file locking to prevent race conditions
    when planet_finder and comet_finder run simultaneously.
    """
    lock_path = OBSERVATORY_CACHE_FILE + ".lock"

    # Create data directory if needed
    if not os.path.exists(DIR):
        os.makedirs(DIR)

    # Check if cache already exists (another process might have created it)
    if os.path.exists(OBSERVATORY_CACHE_FILE):
        echo("-> Using cached observatory data (created by another process)")
        return pd.read_csv(OBSERVATORY_CACHE_FILE)

    max_wait = 60  # 1 minute max wait for observatory data
    wait_time = 0

    try:
        lock_file = open(lock_path, 'w')
        while wait_time < max_wait:
            try:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                # Got the lock - check if another process created cache while we waited
                if os.path.exists(OBSERVATORY_CACHE_FILE):
                    echo("-> Using cached observatory data (created by another process)")
                    fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
                    lock_file.close()
                    return pd.read_csv(OBSERVATORY_CACHE_FILE)

                # Download and cache
                observatories = fetch_observatory_data()
                observatories.to_csv(OBSERVATORY_CACHE_FILE, index=False)
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
                lock_file.close()
                return observatories

            except IOError:
                # Another process has the lock - wait
                echo(f"-> Waiting for observatory data download... {wait_time}s")
                time.sleep(2)
                wait_time += 2

                # Check if it's now available
                if os.path.exists(OBSERVATORY_CACHE_FILE):
                    lock_file.close()
                    return pd.read_csv(OBSERVATORY_CACHE_FILE)

        lock_file.close()
        raise TimeoutError("Timeout waiting for observatory data download")

    except TimeoutError:
        raise
    except Exception as e:
        # Clean up lock file on error, then re-raise
        try:
            os.remove(lock_path)
        except:
            pass
        raise


def fetch_observatory_data():
    """Fetch and parse MPC observatory codes list with fallback to backup URL"""
    last_error = None

    # Try primary URL
    try:
        echo(f"-> Attempting to download from {MPC_OBSERVATORY_URL}")
        response = requests.get(MPC_OBSERVATORY_URL, timeout=30)
        if response.status_code == 200:
            return parse_observatory_data(response.text)
        last_error = f"HTTP status {response.status_code}"
    except Exception as e:
        last_error = str(e)
        echo(f"-> Primary URL failed: {last_error}")

    # Try backup URL
    try:
        echo(f"-> Attempting backup URL: {MPC_OBSERVATORY_URL_BACKUP}")
        response = requests.get(MPC_OBSERVATORY_URL_BACKUP, timeout=30)
        if response.status_code == 200:
            echo("-> Successfully downloaded from backup URL")
            return parse_observatory_data(response.text)
        last_error = f"HTTP status {response.status_code} from backup URL"
    except Exception as e:
        last_error = f"Backup URL also failed: {e}"

    raise ConnectionError(f"cannot download observatory data because {last_error}")


def parse_observatory_data(data_text):
    """Parse MPC observatory data from fixed-width text format
    
    Format: Code  Long.   cos      sin    Name
    Where cos and sin are parallax constants (rho*cos(phi) and rho*sin(phi))
    """
    data = []
    for line in data_text.splitlines():
        if len(line) >= 30:  # Make sure the line is long enough
            try:
                code = line[0:3].strip()
                if not code:  # Skip blank lines
                    continue
                    
                # Parse the longitude from MPC format
                longitude = float(line[4:13])
                
                # CRITICAL FIX: For C32 and default coordinates to match
                # Do NOT flip the sign - MPC appears to use East positive in this file
                # longitude = longitude  # No sign change
                
                # Get parallax constants
                cos_phi = float(line[13:21])
                sin_phi = float(line[21:30])
                
                # The MPC parallax constants give geocentric coordinates
                # First calculate the geocentric latitude
                geocentric_latitude = math.degrees(math.atan2(sin_phi, cos_phi))
                
                # Convert from geocentric to geodetic latitude
                # Earth flattening factor (WGS84)
                f = 1/298.257223563
                
                # Convert geocentric latitude to geodetic latitude
                # Formula from: https://en.wikipedia.org/wiki/Geographic_coordinate_conversion#From_geocentric_to_geodetic_coordinates
                # tan(geodetic) = tan(geocentric) / (1 - f)^2
                geocentric_latitude_rad = math.radians(geocentric_latitude)
                geodetic_latitude_rad = math.atan(math.tan(geocentric_latitude_rad) / ((1 - f) ** 2))
                geodetic_latitude = math.degrees(geodetic_latitude_rad)
                
                name = line[30:].strip()
                data.append({
                    'code': code, 
                    'longitude': longitude,  # Standard convention: East positive, West negative
                    'latitude': geodetic_latitude,  # Geodetic latitude
                    'geocentric_latitude': geocentric_latitude,
                    'cos_phi': cos_phi,
                    'sin_phi': sin_phi,
                    'name': name
                })
            except (ValueError, IndexError) as e:
                echo(f"-> Warning: Skipping line due to parsing error: {e}")
                continue  # Skip lines that don't parse properly
    
    return pd.DataFrame(data)


def calc(date: Time, min_mag: float, lat: float, long: float, result_file_name: str, force: bool):
    filtered_comets = get_comet_list(min_mag, lat, long, force)
    echo(f"-> The list has '{len(filtered_comets)}' comets.")

    echo("-> Calculating of RA/Dec/Mag.")
    results = calc_ra_dec(filtered_comets, date, lat, long)

    if (result_file_name != None):
        echo(f"-> Save filtered comets to the file '{result_file_name}'.")
        save_results_to_file(results, result_file_name)
    else:
        print_results_to_stdout(results)


def prepare(date: Time, min_mag: float, lat: float, long: float):
    # The list is always made for the current date (see the note at the top of this file):
    # the date argument is kept for the callers of this function only
    return get_comet_list(min_mag, lat, long, True)


def shared_data_dir_or_none():
    """lib/catalogs/comet_finder/ of this VaST directory if files can be written there"""
    try:
        os.makedirs(SHARED_DATA_DIR, exist_ok=True)
    except OSError:
        return None
    if os.access(SHARED_DATA_DIR, os.W_OK | os.X_OK):
        return SHARED_DATA_DIR
    return None


def comet_list_path(min_mag: float):
    """The reference copy of the list of comets brighter than min_mag"""
    list_dir = shared_data_dir_or_none()
    if list_dir is None:
        list_dir = DIR
    if abs(min_mag - DEFAULT_MIN_MAG) < 0.05:
        return os.path.join(list_dir, "filtered_comets.csv")
    return os.path.join(list_dir, "filtered_comets_mag%.1f.csv" % min_mag)


def stat_or_none(path):
    try:
        return os.stat(path)
    except OSError:
        return None


def comet_list_version(file_stat):
    """What identifies one version of the list: when it was written and its size"""
    return "%d-%d" % (file_stat.st_mtime_ns // 1000, file_stat.st_size)


def comet_list_is_fresh(file_stat, now):
    if file_stat is None:
        return False
    age_sec = now - file_stat.st_mtime
    # A list dated more than a day into the future was written with a wrong clock
    return -86400.0 < age_sec < COMET_LIST_MAX_AGE_SEC


def claim_comet_list_update(list_path, file_stat, now):
    """Try to become the one process that replaces this version of the list.

    Returns (claim_path, status). "claimed": this process is the one, and claim_path is its
    claim file. "taken": another process is the one; claim_path is that process's claim
    file, or None if the list was replaced in the meantime. "unwritable": no claim can be
    made in this directory, so nobody will update the list there."""
    if file_stat is None:
        # No list yet: all the processes starting in the same short interval compete for
        # one claim
        version = "none"
        attempt = "t%d" % int(now // COMET_LIST_RETRY_NO_LIST_SEC)
    else:
        version = comet_list_version(file_stat)
        overdue_sec = now - file_stat.st_mtime - COMET_LIST_MAX_AGE_SEC
        if overdue_sec >= 0:
            # The attempt number is counted from the moment this version became too old,
            # which all the processes derive from the same file: 0 for the first
            # COMET_LIST_RETRY_SEC, then 1, ... (they get that far only if the earlier
            # attempts did not replace the list)
            attempt = "%d" % int(overdue_sec // COMET_LIST_RETRY_SEC)
        else:
            # Not old by its date and to be replaced all the same (it cannot be read, or it
            # is dated in the future): there is no such moment, count by the clock
            attempt = "t%d" % int(now // COMET_LIST_RETRY_SEC)
    claim_path = "%s.update_claim.%s.%s" % (list_path, version, attempt)
    try:
        claim_fd = os.open(claim_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
    except FileExistsError:
        return claim_path, "taken"
    except OSError:
        return None, "unwritable"
    try:
        os.write(claim_fd, ("%s %d %d\n" % (socket.gethostname(), os.getpid(), int(now))).encode("ascii", "replace"))
    finally:
        os.close(claim_fd)
    # The list may have been replaced between our look at it and the claim (by a process
    # that claimed, updated and tidied up in the meantime): then there is nothing to do
    stat_now = stat_or_none(list_path)
    if (stat_now is None) != (file_stat is None) or \
       (stat_now is not None and comet_list_version(stat_now) != version):
        remove_quietly(claim_path)
        return None, "taken"
    return claim_path, "claimed"


def remove_quietly(path):
    try:
        os.remove(path)
    except OSError:
        pass


def mark_claim_as_failed(claim_path, reason):
    """Tell the processes that wait for this claim not to wait any longer"""
    try:
        with open(claim_path, "a") as claim_file:
            claim_file.write("failed %d %s\n" % (int(time.time()), str(reason)[:200].replace("\n", " ")))
    except OSError:
        pass


def claim_is_being_worked_on(claim_path):
    """False if the process that made the claim said it failed, is gone, or removed the claim"""
    try:
        with open(claim_path) as claim_file:
            lines = claim_file.read().splitlines()
    except OSError:
        return False
    for line in lines[1:]:
        if line.startswith("failed"):
            return False
    words = lines[0].split() if lines else []
    if len(words) >= 2 and words[0] == socket.gethostname():
        try:
            os.kill(int(words[1]), 0)
        except ProcessLookupError:
            return False
        except (ValueError, OSError):
            # not a number, or a process of another user: cannot tell, take it as alive
            pass
    return True


def make_comet_list(min_mag: float, lat: float, long: float):
    """Download the MPC elements and keep the comets that are brighter than min_mag now"""
    ts = load.timescale()
    echo("-> Downloading comet data.")
    comets = fetch_cometas_data(ts, True)
    number_of_comets_downloaded = len(comets)
    echo(f"-> Loaded: '{number_of_comets_downloaded}' comets.")

    echo("-> Filter by magnitude.")
    filtered_comets = filter(comets, ts.now(), min_mag, lat, long)
    echo(f"-> Filtered '{len(filtered_comets)}' comets.")
    # An empty list is not a list to replace a good one with (29P alone is always brighter
    # than the default limit)
    if len(filtered_comets) < 1:
        raise RuntimeError(f"none of the {number_of_comets_downloaded} comets passed the magnitude filter")
    return filtered_comets


def publish_comet_list(filtered_comets, list_path):
    """Write the list next to the reference copy and rename it over the reference copy"""
    temporary_path = "%s.tmp.%s.%d" % (list_path, socket.gethostname(), os.getpid())
    try:
        filtered_comets.to_csv(temporary_path)
        os.replace(temporary_path, list_path)
    finally:
        remove_quietly(temporary_path)
    # Tidy up: claims of the versions that are gone and temporary files of processes that
    # were killed. Only old ones: a claim that is still being worked on must stay.
    now = time.time()
    leftover_age_sec = 2.0 * max(COMET_LIST_MAX_AGE_SEC, COMET_LIST_RETRY_SEC)
    for leftover in glob.glob(glob.escape(list_path) + ".update_claim.*") + \
            glob.glob(glob.escape(list_path) + ".tmp.*"):
        leftover_stat = stat_or_none(leftover)
        if leftover_stat is not None and now - leftover_stat.st_mtime > leftover_age_sec:
            remove_quietly(leftover)


def load_comet_list_or_none(list_path):
    try:
        comets = load_filtered_comets(list_path)
    except Exception as e:
        echo(f"-> Cannot read the list of comets {list_path}: {e}", force_output=True)
        return None
    if len(comets) < 1:
        return None
    return comets


def get_comet_list(min_mag: float, lat: float, long: float, force: bool):
    """The list of currently bright comets, updated if it is time and this process is the
    one to do it (see the note at the top of this file)"""
    list_path = comet_list_path(min_mag)
    list_stat = stat_or_none(list_path)
    now = time.time()

    if not force and comet_list_is_fresh(list_stat, now):
        comets = load_comet_list_or_none(list_path)
        if comets is not None:
            echo(f"-> Loaded the list of comets {list_path}")
            return comets
        # A list that cannot be read is replaced like an old one

    claim_path, claim_status = claim_comet_list_update(list_path, list_stat, now)
    if claim_status == "claimed" or force:
        try:
            comets = make_comet_list(min_mag, lat, long)
            echo(f"-> Save filtered comets to {list_path}")
            publish_comet_list(comets, list_path)
            # The claim has done its job. (A process that looked at the old list before it
            # was replaced may now make the same claim, but it checks the list again right
            # after claiming, finds the new one and steps back.)
            if claim_status == "claimed":
                remove_quietly(claim_path)
            return comets
        except Exception as e:
            # Not a reason to fail while there is a list to work with. The claim is left in
            # place on purpose: it keeps the other processes from repeating the attempt until
            # COMET_LIST_RETRY_SEC has passed, when one process, again, makes the next one.
            # It is marked, so that nobody waits for this process.
            echo(f"-> The list of comets was not updated: {e}", force_output=True)
            if claim_path is not None and claim_status == "claimed":
                mark_claim_as_failed(claim_path, e)

    # Somebody else is updating the list, or the update did not work: use the list that is there
    if stat_or_none(list_path) is not None:
        comets = load_comet_list_or_none(list_path)
        if comets is not None:
            echo(f"-> Loaded the list of comets {list_path} (it is being updated or could not be updated)")
            return comets
    # ... or the one that came with this copy of VaST, from before the list had a shared place
    if list_path != FILTERED_COMETS_FILE and os.path.exists(FILTERED_COMETS_FILE):
        comets = load_comet_list_or_none(FILTERED_COMETS_FILE)
        if comets is not None:
            echo(f"-> Loaded the list of comets {FILTERED_COMETS_FILE}")
            return comets
    # There is no list at all. If another process is making the first one, wait for it:
    # as long as it is at work, and not longer than COMET_LIST_WAIT_SEC. (A process that
    # failed or was killed is not waited for; the next attempt is made by whoever comes
    # after COMET_LIST_RETRY_NO_LIST_SEC, and until then util/comets.sh asks JPL HORIZONS.)
    if claim_status == "taken" and not force:
        echo("-> Waiting for another process to make the list of comets")
        wait_until = time.time() + COMET_LIST_WAIT_SEC
        while time.time() < wait_until:
            still_at_work = claim_path is not None and claim_is_being_worked_on(claim_path)
            # (looked at after the claim: the list is saved before the claim is removed)
            if stat_or_none(list_path) is not None:
                comets = load_comet_list_or_none(list_path)
                if comets is not None:
                    return comets
            if not still_at_work:
                break
            time.sleep(1)
    # Nothing can be written here (a read-only installation), so no process will ever leave
    # a list for the others: make one for this run only
    if claim_status == "unwritable" and not force:
        echo("-> The list of comets cannot be saved - making it for this run only")
        return make_comet_list(min_mag, lat, long)
    raise RuntimeError("there is no list of comets and it could not be made")


def calc_mag(g_absolute_mag, k_luminosity_index, earth_distance_au, sun_distance_au):
    return g_absolute_mag + \
           5 * math.log10(earth_distance_au) + \
           2.5 * k_luminosity_index * math.log10(sun_distance_au)


def filter(comets, date: Time, min_mag: float, lat: float, long: float):
    eph = load_eph()

    sun, earth = eph['sun'], eph['earth']
    observer = earth + Topos(latitude_degrees=lat, longitude_degrees=long)

    number_of_comets = len(comets)
    number_of_errors = 0
    for idx, row in comets.iterrows():
        try:
            # Panda reads year as string for some resources
            if type(row.perihelion_year) == str:
                row.perihelion_year = clean_int(row.perihelion_year)
            
            comet = sun + mpc.comet_orbit(row, date.ts, GM_SUN)

            sun_comet_distance = sun.at(date).observe(comet).distance()
            earth_cometa_distance = observer.at(date).observe(comet).distance()

            mag = calc_mag(
                row.get('magnitude_g'),
                row.get('magnitude_k'),
                earth_cometa_distance.au,
                sun_comet_distance.au
            )

            if mag > min_mag:
                comets.drop(idx, axis=0, inplace=True)

        except Exception as e:
            # Surface per-row errors even when running with --quiet so a
            # silently-empty filtered_comets.csv (every row threw) is not
            # mistaken for a successful "no bright comets" result by the
            # caller. Same rationale as in calc_ra_dec() below.
            echo(f"-> Error processing object {row.designation}: {e}", force_output=True)
            # A comet that cannot be computed here cannot be computed for any date
            number_of_errors += 1
            comets.drop(idx, axis=0, inplace=True)

    # A few odd records are one thing; when a large part of the file cannot be computed,
    # the data or the libraries are broken, and what is left is not a list to keep
    if number_of_errors > 0.2 * number_of_comets:
        raise RuntimeError(f"{number_of_errors} of {number_of_comets} comets could not be computed")

    return comets


def calc_ra_dec(filtered_comets, date: Time, lat: float, long: float):
    eph = load_eph()

    sun, earth = eph['sun'], eph['earth']
    observer = earth + Topos(latitude_degrees=lat, longitude_degrees=long)

    results = []
    for _, row in filtered_comets.iterrows():
        try:
            # Panda reads year as string for some resources
            if type(row.perihelion_year) == str:
                row.perihelion_year = clean_int(row.perihelion_year)

            comet = sun + mpc.comet_orbit(row, date.ts, GM_SUN)
            ra, dec, earth_cometa_distance = observer.at(date).observe(comet).radec()  
            sun_comet_distance = sun.at(date).observe(comet).distance()

            mag = calc_mag(
                row.get('magnitude_g'),
                row.get('magnitude_k'),
                earth_cometa_distance.au,
                sun_comet_distance.au
            )

            results.append({
                "name": row.designation,
                "ra": ra.hstr(format="{0}{1:02}:{2:02}:{3:02}.{4:0{5}}"),
                "dec": dec.dstr(format="{0:+>1}{1:02}:{2:02}:{3:02}.{4}"),
                "mag": mag
            })

        except Exception as e:
            # Surface per-row errors even when running with --quiet so that
            # a silently-empty result set (every row threw, exit code 0)
            # leaves a traceable trail in stderr -- otherwise the caller
            # cannot distinguish a real "no bright comets" outcome from a
            # broken-data / library-incompatibility failure.
            echo(f"-> Error processing object {row.designation}: {e}", force_output=True)

    return results


def fetch_cometas_data(ts, reload=False):
    """Fetch comet data with fallback to backup URL"""
    last_error = None

    if COMETS_DATA_URL_FROM_ENVIRONMENT:
        urls = [COMETS_DATA_URL_FROM_ENVIRONMENT]
    else:
        urls = [COMETS_DATA_URL, COMETS_DATA_URL_BACKUP]
    for url in urls:
        try:
            echo(f"-> Attempting to download from {url}")
            # With time limits (10 s to connect, 60 s without data): one process downloads
            # for all, and it must not hang on a server that stopped answering
            response = requests.get(url, timeout=(10, 60))
            if response.status_code != 200:
                last_error = f"HTTP status {response.status_code} from {url}"
                echo(f"-> {last_error}")
                continue
            # A web page sent in place of the file, or a part of the file
            if len(response.content) < COMETS_DATA_MINIMUM_SIZE_BYTES or response.content.lstrip()[:1] == b"<":
                last_error = f"{url} sent {len(response.content)} bytes that do not look like CometEls.txt"
                echo(f"-> {last_error}")
                continue
            return mpc.load_comets_dataframe(io.BytesIO(response.content))
        except Exception as e:
            last_error = f"{url}: {e}"
            echo(f"-> {last_error}")

    raise ConnectionError(f"cannot download the comet elements because {last_error}")


def find_ephemeris():
    """Where the JPL ephemeris is, or where it is to be downloaded to.

    Returns (path, exists). The shared directory comes first; a file in data/ (downloaded
    by an earlier version of this script, or copied with the VaST directory) is as good."""
    shared_path = os.path.join(SHARED_DATA_DIR, EPHEMERIDES_FILE)
    local_path = os.path.join(DIR, EPHEMERIDES_FILE)
    for eph_path in (shared_path, local_path):
        if os.path.exists(eph_path):
            return eph_path, True
    if shared_data_dir_or_none() is not None:
        return shared_path, False
    return local_path, False


def open_ephemeris(eph_path):
    # (skyfield downloads the file if it is not in the directory of the loader)
    return Loader(os.path.dirname(eph_path), verbose=load.verbose)(os.path.basename(eph_path))


def load_eph():
    """
    Load the JPL ephemeris, downloading it first if this installation does not have it.
    """
    eph_path, ephemeris_exists = find_ephemeris()
    if ephemeris_exists:
        return open_ephemeris(eph_path)
    return download_ephemeris(eph_path)


def download_ephemeris(eph_path):
    """
    Download the ephemeris - once, whatever the number of processes that need it now.

    This script and util/planet_finder/main.py run at the same time, and on a transient
    search server so do the copies of both in every working copy; all of them look for the
    file in the same shared directory. The one that gets the lock downloads (skyfield
    writes to a temporary name and renames the complete file into place), the others wait
    for the file: as long as the download goes on, EPHEMERIS_WAIT_SEC at most, after which
    util/comets.sh and util/planets.sh ask JPL HORIZONS for this run. The lock is an flock,
    which the system releases if its holder dies, so there is no stale lock to break; the
    lock file itself is never removed (two processes could then lock two different files of
    the same name). A download that failed is not repeated before EPHEMERIS_RETRY_SEC.

    Keep in step with load_ephemeris() of util/planet_finder/main.py: the two have to
    agree on the names of the file, the lock and the failure marker.
    """
    echo("-> Ephemeris not found, downloading...")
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
                    echo("-> Ephemeris downloaded by another process")
                    return open_ephemeris(eph_path)
                if time.time() >= wait_until:
                    raise TimeoutError("another process is still downloading the ephemeris")
                time.sleep(1)
        try:
            if os.path.exists(eph_path):
                echo("-> Ephemeris downloaded by another process")
                return open_ephemeris(eph_path)
            failure_marker_stat = stat_or_none(failure_marker_path)
            if failure_marker_stat is not None and \
               0 <= time.time() - failure_marker_stat.st_mtime < EPHEMERIS_RETRY_SEC:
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


def clean_int(value: str):
    try:
        return int(value.replace(" ", ""))
    except (ValueError, AttributeError):
        return 0


def save_filtered_comets(filtered_comets, filepath):   
    filtered_comets.to_csv(os.path.join(DIR, filepath)) 


def load_filtered_comets(filepath):
    return pd.read_csv(os.path.join(DIR, filepath))


def save_results_to_file(results, filename):
    with open(os.path.join(DIR, filename), "w", encoding="utf-8") as file:
        for result in results:
            file.write(f"{result['ra']} {result['dec']} {result['mag']:.1f}mag {result['name']}\n")


def print_results_to_stdout(results):
    for result in results:
        print(f"{result['ra']} {result['dec']} {result['mag']:.1f}mag {result['name']}")


def echo(text, force_output=False):
    if load.verbose or force_output:
        print(text, file=sys.stderr)


def parse_args():
    parser = argparse.ArgumentParser(
        prog='Cometas',
        description="Application for calculating the position and brightness of comets.",
    )

    parser.add_argument(
        "command",
        type=str,
        help="Launch command: calc -- calculation of RA/Dec/Mag, \
        prepare -- filtering comets by mag."
    )

    parser.add_argument(
        "--force", "-f",
        action='store_true',
        help="Complete recalculation of comet position and brightness values.",    
    )

    parser.add_argument(
        "-date", "-d",
        type=float,
        help="Date in JD format.",  
        default=0.0  
    )

    parser.add_argument(
        "-mag", "-m",
        type=float,
        help="Minimum required magnitud.",   
        default=18.0 
    )

    # Position specifying group
    position_group = parser.add_mutually_exclusive_group()
    
    position_group.add_argument(
        "-observatory", "-obs",
        type=str,
        help="MPC observatory code (e.g., '500' for Geocentric, 'C32' for custom sites).",
        default=None
    )
    
    # Keep the original arguments but put them in the same mutually exclusive group
    position_group.add_argument(
        "-lat",
        type=float,
        help="Observer's latitude in degrees (positive for North, negative for South).",   
        default=43.6497
    )

    parser.add_argument(
        "-long",
        type=float,
        help="Observer's longitude in degrees (positive for East, negative for West).",   
        default=41.4258  # Positive value representing East longitude
    )

    parser.add_argument(
        "--file", "-file",
        type=str,
        help="File name to save the result.",  
        default=None
    )

    parser.add_argument(
        "--quiet", "-q",
        action='store_true',
        help="Run without debugging output."
    )

    if len(sys.argv) == 1:
        parser.print_help(sys.stderr)
        sys.exit(1)

    return parser.parse_args()


if __name__ == "__main__":
    main()
