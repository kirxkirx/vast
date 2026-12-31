#!/usr/bin/env python3
"""Optional client of the UNMW service for selected distant spacecraft.

 spacecraft_service.py query SITE JD [JD...]    print RA, Dec and name for spacecraft.txt
 spacecraft_service.py match SIDECAR            compare "JD RA Dec [image_JD]" lines (degrees)
                                                to the predictions for the same images
 spacecraft_service.py providers SIDECAR LIST   name the providers of the positions in LIST

util/spacecraft.sh runs the query if VAST_SPACECRAFT_URL is set. The positions only add a note
to a nearby transient candidate. They are never a reason to reject it.

The query logs gaps and returns success even if neither spacecraft has a position.

Optional settings:
 VAST_CURL_PROXY          additional curl arguments
 VAST_SPACECRAFT_TIMEOUT  time limit for the entire request in seconds, 3 by default
 VAST_SPACECRAFT_LOG      processing log for the warnings
 VAST_SPACECRAFT_SIDECAR  where to keep the predictions for the other two commands
 VAST_SPACECRAFT_STATE    suspended orbits remembered between the jobs
"""
import fcntl
import json
import math
import os
import re
import select
import shutil
import subprocess
import sys
import time
from urllib.parse import urlencode, urlsplit

# Cross-check these familiar identities and report outages even without a reply.
# The service supplies the actual target list in each release.
KNOWN_IDS = {'2011-037A': (37755, 'Spektr-R'), '2019-040A': (44432, 'Spektr-RG')}
COSPAR = re.compile(r'[0-9]{4}-[0-9]{3}[A-Z]{1,3}')
VALID = 'warning_only'  # the only status with a usable position
MAX_REPLY_BYTES = 1024*1024
MATCH_RADIUS_ARCSEC = 1800  # the same as in util/transients/report_transient.sh
SAME_IMAGE_DAYS = 1e-8  # both times come from util/get_image_date, with eight decimals
ARCSEC = 3600*180/math.pi
JD_FORMAT = re.compile('[0-9]{7}([.][0-9]{1,12})?')
RA_FORMAT = re.compile(r'([01]\d|2[0-3]):([0-5]\d):([0-5]\d\.\d{3})', re.ASCII)
DEC_FORMAT = re.compile(r'([+-])([0-8]\d|90):([0-5]\d):([0-5]\d\.\d{2})', re.ASCII)


class Gap(Exception):
    """The service gives no usable positions. The text explains why in the processing log."""


def warn(message):
    """Log a gap. UNMW promotes uppercase WARNING lines to the nightly summary, so avoid these."""
    line = f'Warning: {message}\n'
    sys.stderr.write(line)
    log = os.environ.get('VAST_SPACECRAFT_LOG')
    if log:
        try:
            with open(log, 'a', encoding='ascii', errors='replace') as stream:
                stream.write(line)
        except OSError as error:
            sys.stderr.write(f'Warning: could not write to {log}: {error.strerror}\n')


def clean(value):
    """Reduce a value to plain text that is safe in the HTML report."""
    text = str(value) if isinstance(value, (str, int, float)) else ''
    return re.sub('[^A-Za-z0-9 .:+_-]', '', text)[:60].strip() or 'unknown'


def number(value, low, high):
    """Check a number from the reply. NaN fails the comparison too."""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not low <= value <= high:
        raise ValueError('number out of range')
    return float(value)


def unit(ra, dec):
    """Convert a position in degrees to a unit vector."""
    ra, dec = math.radians(ra), math.radians(dec)
    return math.cos(dec)*math.cos(ra), math.cos(dec)*math.sin(ra), math.sin(dec)


def mean_position(points):
    """Average the directions, not the coordinates: RA may cross 0h."""
    x, y, z = (sum(axis) for axis in zip(*(unit(*point) for point in points)))
    return math.degrees(math.atan2(y, x)) % 360, math.degrees(math.atan2(z, math.hypot(x, y)))


def offset(observed, predicted):
    """Return the offsets to the east and north and the angular distance in arcsec."""
    x, y, z = unit(*observed)
    ra, dec = math.radians(predicted[0]), math.radians(predicted[1])
    along = x*math.cos(ra) + y*math.sin(ra)
    east = y*math.cos(ra) - x*math.sin(ra)
    north = z*math.cos(dec) - along*math.sin(dec)
    distance = math.atan2(math.hypot(east, north), z*math.sin(dec) + along*math.cos(dec))
    return east*ARCSEC, north*ARCSEC, distance*ARCSEC


def radec_text(ra, dec):
    """Format a position in degrees as HH:MM:SS.sss +DD:MM:SS.ss"""
    t = round(ra*240000) % 86400000
    d = round(abs(dec)*360000)
    return (f'{t//3600000:02d}:{t//60000 % 60:02d}:{t//1000 % 60:02d}.{t % 1000:03d} '
            f'{"-" if dec < 0 else "+"}{d//360000:02d}:{d//6000 % 60:02d}:{d//100 % 60:02d}.{d % 100:02d}')


def sexagesimal(ra, dec):
    """Convert HH:MM:SS.sss and +DD:MM:SS.ss to degrees."""
    ra, dec = RA_FORMAT.fullmatch(ra), DEC_FORMAT.fullmatch(dec)
    if not ra or not dec:
        raise ValueError('invalid coordinates')
    hours, minutes, seconds = (float(part) for part in ra.groups())
    sign, *parts = dec.groups()
    degrees, arcmin, arcsec = (float(part) for part in parts)
    return (15*(hours + minutes/60 + seconds/3600),
            (-1 if sign == '-' else 1)*(degrees + arcmin/60 + arcsec/3600))


def prediction(row, jd):
    """Check one target at one epoch. Keep the coordinates only if they can be used."""
    kept = {'jd': jd, 'status': clean(row['status']),
            'latest': clean(row.get('latest')), 'mode': clean(row.get('mode'))}
    if row['status'] not in (VALID, 'outside_validity', 'suspended'):
        raise ValueError('unexpected status')
    if row['status'] != VALID:
        return kept
    if not number(row['start'], 0, 1e7) <= jd < number(row['end'], 0, 1e7):
        return {**kept, 'status': 'outside_validity'}
    ra, dec = number(row['ra_deg'], 0, 360), number(row['dec_deg'], -90, 90)
    check = sexagesimal(row['ra'], row['dec'])
    if ra == 360 or abs(check[1]) > 90 or offset(check, (ra, dec))[2] > 0.1:
        raise ValueError('inconsistent coordinates')
    if row.get('uncertainty_arcsec') is not None:
        number(row['uncertainty_arcsec'], 0, MATCH_RADIUS_ARCSEC)
    recovery = row.get('recovery', False)
    if not isinstance(recovery, bool):
        raise ValueError('invalid recovery flag')
    return {**kept, 'ra_deg': ra, 'dec_deg': dec, 'end': row['end'],
            'recovery': recovery, 'nominal_end': number(row.get('nominal_end', row['end']), 0, 1e7),
            'east_as_min': number(row['east_as_min'], -1e6, 1e6),
            'north_as_min': number(row['north_as_min'], -1e6, 1e6),
            'distance_km': number(row['distance_km'], 1, 1e9)}


def catalog(epochs):
    """Take the union across epochs. Never use a name as a second object's alias."""
    targets = {}
    names = {name for _, name in KNOWN_IDS.values()}
    numbers = {n for n, _ in KNOWN_IDS.values()}
    for epoch in epochs:
        for row in epoch['targets']:
            if not isinstance(row, dict):
                continue
            code, name, n = row.get('cospar'), row.get('name'), row.get('norad')
            if not isinstance(code, str) or not COSPAR.fullmatch(code) or code in targets:
                continue
            if code in KNOWN_IDS:
                targets[code] = KNOWN_IDS[code]
                continue
            # UNMW uses the same single-token names for MPC filenames.
            # These appear verbatim in spacecraft.txt and the HTML report.
            if (not isinstance(name, str) or not re.fullmatch('[A-Za-z0-9_-]{1,60}', name)
                    or name in names or (n is not None and (type(n) is not int or n <= 0 or n in numbers))):
                continue
            targets[code] = (n, name)
            names.add(name)
            numbers.add(n)
    if not targets:
        raise ValueError('no spacecraft identities')
    return targets


def parse(reply, site, stamps):
    """Return the release, checked predictions by COSPAR ID and spacecraft identities."""
    data = json.loads(reply)
    release = data['release']
    if (type(data['version']) is not int or data['version'] != 1 or data['site'] != site or data['timescale'] != 'UTC'
            or data['frame'] != 'astrometric J2000'
            or not re.fullmatch('[A-Za-z0-9._-]{1,80}', release)):
        raise ValueError('unexpected header')
    if len(data['epochs']) != len(stamps):
        raise ValueError('wrong number of epochs')
    identities = catalog(data['epochs'])
    result = {cospar: [] for cospar in identities}
    for epoch, stamp in zip(data['epochs'], stamps):
        jd = float(stamp)
        if abs(number(epoch['jd'], 0, 1e7) - jd) > 1e-8:
            raise ValueError('wrong epoch')
        # Isolate a damaged row to its object and epoch. Match either ID
        # or alias here so a second, conflicting identification is caught.
        for cospar, (number_id, name) in identities.items():
            rows = [r for r in epoch['targets'] if isinstance(r, dict)
                    and (r.get('cospar') == cospar or r.get('name') == name)]
            try:
                if not rows:
                    checked = {'jd': jd, 'status': 'missing'}
                elif (len(rows) != 1 or rows[0]['cospar'] != cospar
                      or rows[0]['name'] != name or rows[0]['norad'] != number_id):
                    checked = {'jd': jd, 'status': 'ambiguous'}
                else:
                    checked = prediction(rows[0], jd)
            except (ArithmeticError, KeyError, TypeError, ValueError):
                checked = {'jd': jd, 'status': 'invalid'}
            result[cospar].append(checked)
    return release, result, identities


def split_address(endpoint):
    """Return the scheme and the host name of the service."""
    if re.fullmatch('[!-~]+', endpoint) and not set(endpoint) & set('?#'):
        try:
            address = urlsplit(endpoint)
            if address.hostname and not address.username:
                return address.scheme, address.hostname
        except ValueError:
            pass
    return '', 'unknown'


def time_limit():
    """Return the time limit for the entire request in seconds."""
    try:
        seconds = float(os.environ.get('VAST_SPACECRAFT_TIMEOUT', ''))
        return min(max(seconds, 0.1), 60.0) if math.isfinite(seconds) else 3.0
    except ValueError:
        return 3.0


def download_command(address, scheme, local, seconds):
    """Use curl with its usual VaST and user settings, or wget if there is no curl."""
    limit = str(math.ceil(seconds))
    if shutil.which('curl'):
        # VAST_CURL_PROXY can contain multiple arguments. Always verify the certificate.
        command = ['curl', '--disable', *os.environ.get('VAST_CURL_PROXY', '').split(), '--fail', '--silent',
                   '--globoff', '--no-insecure', '--proto', '=' + scheme, '--max-time', limit]
        command += ['--noproxy', '*'] if local else []
    elif shutil.which('wget'):
        command = ['wget', '--quiet', '--output-document=-', '--tries=1', '--max-redirect=0',
                   '--timeout=' + limit]
        command += ['--no-proxy'] if local else []
    else:
        raise Gap('Neither curl nor wget is available.')
    return command + [address]


def download(command, seconds):
    """Return the reply. The time limit covers the entire transfer, even if the data trickle in."""
    late = Gap(f'No complete reply within {seconds:g} s.')
    deadline = time.monotonic() + seconds
    reply = bytearray()
    with subprocess.Popen(command, bufsize=0, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        try:
            while True:
                left = deadline - time.monotonic()
                if left <= 0 or not select.select([process.stdout], [], [], left)[0]:
                    raise late
                block = process.stdout.read(65536)
                if not block:
                    break
                reply += block
                if len(reply) > MAX_REPLY_BYTES:
                    raise Gap('The reply is too large.')
            status = process.wait(max(deadline - time.monotonic(), 0.1))
        except subprocess.TimeoutExpired:
            raise late from None
        finally:
            process.kill()
    if (command[0], status) == ('curl', 28):
        raise late
    if (command[0], status) in (('curl', 22), ('wget', 8)):
        raise Gap('The service returned an HTTP error.')
    if status:
        raise Gap(f'{command[0]} failed with exit status {status}.')
    return bytes(reply)


def ask_service(endpoint, site, stamps):
    """Request all targets and epochs at once."""
    scheme, host = split_address(endpoint)
    local = host in ('127.0.0.1', '::1', 'localhost')
    if scheme != 'https' and not (scheme == 'http' and local):
        raise Gap('VAST_SPACECRAFT_URL should be an HTTPS address without a query.')
    if not re.fullmatch('[A-Z0-9]{3}', site) or site == '247':
        raise Gap('The service needs the code of a station with a fixed location.')
    address = endpoint + '?' + urlencode([('site', site)] + [('jd', stamp) for stamp in stamps])
    seconds = time_limit()
    try:
        reply = download(download_command(address, scheme, local, seconds), seconds)
    except OSError as error:
        raise Gap(f'Could not run the download, {type(error).__name__}.') from error
    try:
        return parse(reply, site, stamps)
    except (ArithmeticError, KeyError, RecursionError, TypeError, ValueError) as error:
        raise Gap(f'Malformed reply, {type(error).__name__}.') from error


def write_json(path, data):
    """Replace the file in one step, so nobody reads a part of it."""
    temporary = f'{path}.{os.getpid()}.tmp'
    try:
        with open(temporary, 'w', encoding='ascii') as stream:
            json.dump(data, stream, indent=1)
            stream.write('\n')
        os.replace(temporary, path)
    except OSError as error:
        warn(f'could not write {path}: {error.strerror}')
        if os.path.exists(temporary):
            os.remove(temporary)


def read_state(path):
    """Return the release and the latest observation of each suspended orbit."""
    try:
        with open(path, encoding='ascii') as stream:
            saved = json.load(stream)
        return {cospar: {'release': clean(saved[cospar]['release']),
                         'latest': clean(saved[cospar]['latest'])}
                for cospar in saved if COSPAR.fullmatch(cospar)}
    except FileNotFoundError:
        return {}
    except (OSError, KeyError, TypeError, ValueError) as error:
        warn(f'could not read the suspended orbits from {path}, {type(error).__name__}')
        return {}


def older(latest, reference):
    """Compare the latest observations of two orbits. Do not guess if the format is unknown."""
    dates = [re.match(r'\d{4}-\d\d-\d\d|\d{7}', text) for text in (latest, reference)]
    return all(dates) and len(dates[0][0]) == len(dates[1][0]) and latest < reference


def apply_suspensions(release, result, held):
    """Keep an orbit suspended until a newer release has a valid position for it.

    The CGI suspends a whole orbit, regardless of which image requested it.
    Production release IDs start with the UTC publication timestamp.
    """
    for cospar, predictions in result.items():
        hold = held.get(cospar)
        suspended = next((p for p in predictions if p['status'] == 'suspended'), None)
        if suspended:
            if not hold or release > hold['release']:
                hold = held[cospar] = {'release': release, 'latest': suspended['latest']}
        elif not hold:
            continue
        elif (release and release > hold['release'] and
              any(p['status'] == VALID and not older(p['latest'], hold['latest']) for p in predictions)):
            del held[cospar]
            continue
        for i, epoch in enumerate(predictions):
            predictions[i] = {'jd': epoch['jd'], 'status': 'suspended', 'release': hold['release']}


def explain(epoch, release, problem):
    """Tell why there is no position."""
    status = epoch['status']
    if status == 'no_reply':
        return problem
    if status == 'suspended':
        return f'The orbit is suspended in release {epoch["release"]}.'
    if status == 'outside_validity':
        return f'The orbit from release {release} is not valid at this time.'
    if status == 'missing':
        return f'The target is not in release {release}.'
    if status in ('invalid', 'ambiguous'):
        return f'The target in release {release} is {status}.'
    return f'Release {release} has an unknown status {status.lower()}.'


def query(site, stamps):
    """Print the mean position of each target for all epochs. A failure is only a gap."""
    endpoint = os.environ.get('VAST_SPACECRAFT_URL', '')
    host = clean(split_address(endpoint)[1])
    site = site.upper().removesuffix('@399')
    stamps = list(dict.fromkeys(stamps))  # the two images may have the same time
    release, problem = None, ''
    try:
        release, result, identities = ask_service(endpoint, site, stamps)
    except Gap as gap:
        problem = str(gap)
        identities = KNOWN_IDS
        result = {cospar: [{'jd': float(stamp), 'status': 'no_reply'} for stamp in stamps]
                  for cospar in identities}

    state = os.environ.get('VAST_SPACECRAFT_STATE') or '../spacecraft_service_state.json'
    # Multiple fields may finish concurrently. Serialise updates only, never
    # the network call, and do not lock an inode replaced by write_json().
    try:
        with open(state + '.lock', 'a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            held = read_state(state)
            previously_held = dict(held)
            apply_suspensions(release, result, held)
            if held != previously_held:
                write_json(state, held)
    except OSError as error:
        warn(f'could not lock the suspended orbits file: {error.strerror}')
        apply_suspensions(release, result, read_state(state))

    targets = {}
    for cospar, epochs in result.items():
        points = [(epoch['ra_deg'], epoch['dec_deg']) for epoch in epochs if epoch['status'] == VALID]
        name = identities[cospar][1]
        # Keep a service prediction distinct from the separately cached Horizons list.
        if name in ('JWST', 'Euclid', 'Roman'):
            name += ':' + cospar
        targets[name] = {
            'cospar': cospar, 'epochs': epochs,
            'position': radec_text(*mean_position(points)) if points else None}
    sidecar = os.environ.get('VAST_SPACECRAFT_SIDECAR')
    if sidecar:
        write_json(sidecar, {'service': host, 'release': release, 'site': site, 'jd': stamps,
                             'targets': targets})
    for name, target in targets.items():
        if target['position']:
            print(target['position'], name, flush=True)

    for name, target in targets.items():
        statuses = [epoch['status'] for epoch in target['epochs']]
        for status in dict.fromkeys(statuses):
            if status != VALID:
                times = ' '.join(stamp for stamp, other in zip(stamps, statuses) if other == status)
                reason = explain(target['epochs'][statuses.index(status)], release, problem)
                warn(f'no position of {name} from the spacecraft service {host} '
                     f'for JD {times} at {site}. {reason}')

    return 0


def position_at(epoch, jd):
    """Advance the cached direction by the small TTU clock correction using the sky rates."""
    if abs(jd - epoch['jd']) < SAME_IMAGE_DAYS:
        return epoch['ra_deg'], epoch['dec_deg']
    # Tangent-plane displacement in radians, including the cos(dec) factor in east.
    minutes = (jd - epoch['jd'])*1440
    east = epoch['east_as_min']*minutes/ARCSEC
    north = epoch['north_as_min']*minutes/ARCSEC
    dec = math.radians(epoch['dec_deg'])
    x = math.cos(dec) - north*math.sin(dec)
    z = math.sin(dec) + north*math.cos(dec)
    ra = (epoch['ra_deg'] + math.degrees(math.atan2(east, x))) % 360
    return ra, math.degrees(math.atan2(z, math.hypot(x, east)))


def match(path):
    """Print a note for the HTML report about the spacecraft predicted near the detections."""
    with open(path, encoding='ascii') as stream:
        saved = json.load(stream)
    detections = [[float(value) for value in line.split()] for line in sys.stdin if line.strip()]
    notes = []
    for name, target in saved['targets'].items():
        offsets, nearest, orbit = [], math.inf, {}
        for jd, ra, dec, *image_time in detections:
            # Match on the nominal image JD, even for a row-corrected observation.
            image_jd, = image_time or [jd]
            stamp = f'{jd:.6f}' if image_jd != jd else f'{jd:.5f}'
            text = f'no prediction at JD {stamp}'
            for epoch in target['epochs']:
                if (epoch['status'] == VALID and abs(epoch['jd'] - image_jd) < SAME_IMAGE_DAYS
                        and 0 <= (jd - image_jd)*86400 < 1.5 and jd < epoch.get('end', math.inf)):
                    east, north, distance = offset((ra, dec), position_at(epoch, jd))
                    text = f'{distance:.1f} arcsec (E {east:+.1f}, N {north:+.1f}) at JD {stamp}'
                    # The TTU row correction can move a detection past the nominal forecast.
                    if epoch.get('recovery') or jd >= epoch.get('nominal_end', math.inf):
                        text += ' (uncertain prediction for recovery only)'
                    nearest, orbit = min(nearest, distance), epoch
            offsets.append(text)
        if nearest <= MATCH_RADIUS_ARCSEC:
            notes.append(f'Possible positional coincidence with {name} ({target["cospar"]}). '
                         f'Observed minus predicted position: {", ".join(offsets)}. '
                         f'Station {saved["site"]}, orbit release {saved["release"]}, '
                         f'latest observation {orbit["latest"]}, {orbit["mode"]}, uncertainty unknown.')
    if notes:
        print('<br>'.join(notes))
    return 0


def providers(path, list_path, horizons_jd=None):
    """Print the provider of each position with its own JD or JD pair."""
    with open(path, encoding='ascii') as stream:
        saved = json.load(stream)
    service = f'spacecraft service {saved["service"]}'
    names = {'JPL HORIZONS': [], service: []}
    with open(list_path, encoding='ascii', errors='replace') as stream:
        for fields in (line.split() for line in stream):
            if len(fields) != 3:
                continue
            target = saved['targets'].get(fields[2])
            if target is None:
                names['JPL HORIZONS'].append(fields[2])
            elif target['position'] == ' '.join(fields[:2]):
                names[service].append(fields[2])
    details = {service: f', station {saved["site"]}, release {saved["release"]}, '
                        f'JD {" ".join(saved["jd"])}'}
    if horizons_jd:
        details['JPL HORIZONS'] = f', JD {horizons_jd}'
    print(', '.join(f'{provider} ({", ".join(found)}{details.get(provider, "")})'
                    for provider, found in names.items() if found) or 'no provider')
    return 0


def main(arguments):
    command, *rest = arguments or ['']
    try:
        if command == 'query' and 2 <= len(rest) <= 9 and all(map(JD_FORMAT.fullmatch, rest[1:])):
            return query(rest[0], rest[1:])
        if command == 'match' and len(rest) == 1:
            return match(rest[0])
        if command == 'providers' and len(rest) in (2, 3):
            return providers(*rest)
    except (OSError, KeyError, TypeError, ValueError) as error:
        sys.stderr.write(f'Warning: {command} failed, {type(error).__name__}: {error}\n')
        return 1
    sys.stderr.write(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
