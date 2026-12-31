#!/usr/bin/env python3
"""Offline tests of util/spacecraft_service.py with a mock service on the loopback interface."""
import http.server
import json
import math
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

CLIENT = Path(__file__).resolve().parents[1] / 'spacecraft_service.py'
sys.dont_write_bytecode = True
sys.path.insert(0, str(CLIENT.parent))
import spacecraft_service as client  # noqa: E402

JD = ['2461402.57656', '2461402.57716']
VALID = client.VALID
# The mean positions for the two epochs of reply()
SPEKTR_R = '08:13:00.120 +10:00:03.60 Spektr-R\n'
SPEKTR_RG = '05:50:20.376 +30:45:51.72 Spektr-RG\n'


def reply(spektr_rg=(VALID, VALID), stamps=JD, release='r1', latest='2026-12-27'):
    """Build a reply in the format of spacecraft.py from UNMW."""
    epochs = []
    for i, (stamp, status) in enumerate(zip(stamps, spektr_rg)):
        targets = []
        for cospar, ra, dec, status in (('2011-037A', 123.25 + 0.001*i, 10 + 0.002*i, VALID),
                                        ('2019-040A', 87.585 - 0.0002*i, 30.764166667 + 0.0004*i, status)):
            catalog_number, name = client.KNOWN_IDS[cospar]
            row = dict(name=name, cospar=cospar, norad=catalog_number, latest=latest, mode='forecast',
                       start=2461380.5, end=2461410.5, status=status)
            if status == VALID:
                text = client.radec_text(ra, dec).split()
                row.update(ra=text[0], dec=text[1], ra_deg=round(ra, 9), dec_deg=round(dec, 9),
                           east_as_min=-0.7, north_as_min=1.6, speed_as_min=1.8, distance_km=1687483.0)
            targets.append(row)
        epochs.append(dict(jd=float(stamp), utc='2026-12-28T01:50:14.784Z', targets=targets))
    return dict(version=1, release=release, site='TTU', timescale='UTC', frame='astrometric J2000',
                epochs=epochs, sources={})


class ReplyTest(unittest.TestCase):
    """Check the replies without a service."""

    def parse(self, data):
        return client.parse(json.dumps(data), 'TTU', JD)

    def statuses(self, data):
        return [epoch['status'] for epoch in self.parse(data)[1]['2019-040A']]

    def test_damaged_replies(self):
        row = ('epochs', 1, 'targets', 1)
        for path, value in (
                (('version',), 2), (('site',), 'V36'), (('timescale',), 'TDB'), (('frame',), 'apparent'),
                (('release',), '<b>'), (('release',), None), (('epochs',), []),
                (('epochs', 1, 'jd'), float(JD[0])), (row + ('name',), 'Spektr-R'), (row + ('norad',), 37755),
                (row + ('cospar',), '2011-037A'), (row + ('cospar',), '2019-040B'),
                (row + ('ra_deg',), math.nan), (row + ('ra_deg',), 1.5286), (row + ('dec_deg',), 90.5),
                (row + ('dec_deg',), '30.76'), (row + ('ra',), '05:50:20'), (row + ('dec',), '+30:45:61.00'),
                (row + ('distance_km',), math.inf), (row + ('start',), None),
                (row + ('recovery',), 'false'), (row + ('nominal_end',), math.nan)):
            with self.subTest(path=path, value=value):
                data = reply()
                item = data
                for key in path[:-1]:
                    item = item[key]
                item[path[-1]] = value
                if path[:len(row)] == row:
                    self.assertIn(self.statuses(data)[1], ('invalid', 'ambiguous'))
                    self.assertEqual(self.statuses(data)[0], VALID)
                else:
                    with self.assertRaises((KeyError, TypeError, ValueError)):
                        self.parse(data)
        swapped = reply()
        swapped['epochs'].reverse()
        with self.assertRaises(ValueError):
            self.parse(swapped)
        for text in ('', '<html>', '[]', json.dumps(reply())[:-20]):
            with self.subTest(text=text), self.assertRaises((KeyError, TypeError, ValueError)):
                client.parse(text, 'TTU', JD)

    def test_unusable_rows(self):
        data = reply()
        first, second = (epoch['targets'] for epoch in data['epochs'])
        first[1]['status'] = 'suspended'  # with the coordinates still in the reply
        second[1]['end'] = 2461402.0
        predictions = self.parse(data)[1]['2019-040A']
        self.assertEqual([epoch['status'] for epoch in predictions], ['suspended', 'outside_validity'])
        self.assertFalse(any('ra_deg' in epoch for epoch in predictions))
        # An unknown status, a missing target and a target added to the service later
        first[1]['status'] = 'degraded'
        second[1] = dict(name='Other', cospar='2099-001A', status=VALID)
        self.assertEqual(self.statuses(data), ['invalid', 'missing'])

    def test_geometry(self):
        self.assertEqual(client.radec_text(359.99999999, -0.5), '00:00:00.000 -00:30:00.00')
        mean = client.mean_position([(359.9999, -0.5), (0.0001, -0.5)])
        self.assertEqual(client.radec_text(*mean), '00:00:00.000 -00:30:00.00')
        east, north, distance = client.offset((0.001, 10.001), (359.999, 10))
        self.assertAlmostEqual(east, 7.2*math.cos(math.radians(10.001)), places=3)
        self.assertAlmostEqual(north, 3.6, places=3)
        self.assertAlmostEqual(distance, math.hypot(east, north), places=3)
        epoch = dict(ra_deg=359.9999, dec_deg=80, jd=float(JD[0]), east_as_min=120, north_as_min=-60)
        moved = client.position_at(epoch, epoch['jd'] + 1/86400)
        self.assertLess(moved[0], 1)
        east, north, _ = client.offset(moved, (359.9999, 80))
        self.assertAlmostEqual(east, 2, places=3)
        self.assertAlmostEqual(north, -1, places=3)


class Handler(http.server.BaseHTTPRequestHandler):
    """Send whatever the test has prepared."""

    def do_GET(self):
        self.server.paths.append(self.path)
        self.send_response(self.server.status)
        self.send_header('Location', '/elsewhere')
        self.end_headers()
        try:
            for _ in range(self.server.slow_bytes):
                self.wfile.write(b' ')
                time.sleep(0.1)
            self.wfile.write(self.server.body)
        except OSError:
            pass  # the client did not wait

    def log_message(self, *arguments):
        pass


class ServiceTest(unittest.TestCase):
    """Run the client like the VaST scripts do."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.work = Path(directory.name)
        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.addCleanup(self.server.server_close)
        self.server.paths, self.server.slow_bytes = [], 0
        self.answer(reply())
        threading.Thread(target=self.server.serve_forever, args=(0.05,), daemon=True).start()
        self.addCleanup(self.server.shutdown)

    def answer(self, data, status=200):
        self.server.body = data if isinstance(data, bytes) else json.dumps(data).encode()
        self.server.status = status

    def run_client(self, *arguments, detections='', **settings):
        environment = {name: value for name, value in os.environ.items()
                       if not name.startswith('VAST_') and name not in ('CURL_HOME', 'XDG_CONFIG_HOME')}
        # Nothing listens to this proxy. A request to the loopback address should not use it.
        environment.update(HOME=str(self.work), http_proxy='http://127.0.0.1:9',
                           VAST_SPACECRAFT_URL=f'http://127.0.0.1:{self.server.server_port}/spacecraft.py',
                           VAST_SPACECRAFT_LOG=str(self.work/'log'),
                           VAST_SPACECRAFT_STATE=str(self.work/'state.json'),
                           VAST_SPACECRAFT_SIDECAR=str(self.work/'sidecar.json'),
                           VAST_SPACECRAFT_TIMEOUT='20')
        environment.update(settings)
        done = subprocess.run([sys.executable, '-I', str(CLIENT), *arguments], input=detections, text=True,
                              env=environment, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60)
        return done.returncode, done.stdout

    def query(self, *stamps, **settings):
        return self.run_client('query', 'TTU', *(stamps or JD), **settings)

    def saved(self):
        return json.loads((self.work/'sidecar.json').read_text())

    def log(self):
        """Return the new lines of the processing log."""
        path = self.work/'log'
        text = path.read_text() if path.exists() else ''
        path.unlink(missing_ok=True)
        self.assertNotRegex(text, 'WARNING|ERROR')
        return text

    def test_one_request_for_both_images(self):
        self.assertEqual(self.query(), (0, SPEKTR_R + SPEKTR_RG))
        self.assertEqual(self.server.paths, ['/spacecraft.py?site=TTU&jd=2461402.57656&jd=2461402.57716'])
        self.assertEqual(self.log(), '')
        self.assertEqual([self.saved()[key] for key in ('site', 'release', 'jd')], ['TTU', 'r1', JD])
        self.assertFalse((self.work/'state.json').exists())

    def test_new_service_target(self):
        data = reply()
        for i, epoch in enumerate(data['epochs']):
            row = dict(epoch['targets'][1], name='New-Object', cospar='2026-999A', norad=90001)
            # Reorder the rows. COSPAR IDs link the two epochs.
            epoch['targets'].insert(2-i, row)
        self.answer(data)
        expected = SPEKTR_RG.replace('Spektr-RG', 'New-Object')
        self.assertEqual(self.query(), (0, SPEKTR_R + SPEKTR_RG + expected))
        self.assertIn('New-Object (2026-999A)', self.match(self.near(0, 0, 0), self.near(1, 0, 0)))
        self.assertEqual(self.log(), '')
        data['epochs'][0]['targets'].pop(2)
        self.answer(data)
        self.assertIn('New-Object', self.query()[1])
        self.assertIn('no position of New-Object', self.log())
        # A suspension survives a different request and an older release.
        data['epochs'][1]['targets'][1]['status'] = 'suspended'
        self.answer(dict(data, release='r2'))
        self.assertEqual(self.query()[1], SPEKTR_R + SPEKTR_RG)
        self.answer(reply())
        self.query()
        data['epochs'][1]['targets'][1]['status'] = VALID
        self.answer(data)
        self.assertEqual(self.query()[1], SPEKTR_R + SPEKTR_RG)
        self.answer(dict(data, release='r3'))
        self.assertIn('New-Object', self.query()[1])
        # A service may have a completely different catalog.
        self.log()
        for epoch in data['epochs']:
            epoch['targets'] = [dict(epoch['targets'][0], name='Other', cospar='2026-999B', norad=None)]
        self.answer(data)
        self.assertEqual(self.query()[1], SPEKTR_R.replace('Spektr-R', 'Other'))
        self.assertEqual(self.log(), '')

    def test_service_labels_and_horizons_cache(self):
        data = reply()
        for epoch in data['epochs']:
            row = epoch['targets'][1]
            epoch['targets'].extend([dict(row, name='JWST', cospar='2021-130A', norad=50463),
                                     dict(row, name='<bad>', cospar='2026-999A', norad=90001)])
        self.answer(data)
        positions = self.query()[1]
        self.assertEqual(positions, SPEKTR_R + SPEKTR_RG + SPEKTR_RG.replace('Spektr-RG', 'JWST:2021-130A'))
        (self.work/'list').write_text('05:31:28.54 +12:10:23.1 JWST\n' + positions)
        providers = self.run_client('providers', str(self.work/'sidecar.json'), str(self.work/'list'))[1]
        self.assertIn('JPL HORIZONS (JWST), spacecraft service 127.0.0.1 (Spektr-R, Spektr-RG, JWST:2021-130A,', providers)

    def test_images_with_the_same_time(self):
        self.answer(reply(stamps=JD[:1]))
        self.assertEqual(self.query(JD[0], JD[0]), (0, '08:13:00.000 +10:00:00.00 Spektr-R\n'
                                                       '05:50:20.400 +30:45:51.00 Spektr-RG\n'))
        self.assertEqual(self.server.paths, ['/spacecraft.py?site=TTU&jd=2461402.57656'])

    def test_partial_coverage(self):
        for i, statuses in enumerate((('outside_validity', VALID), (VALID, 'degraded'),
                                      ('outside_validity', 'outside_validity'), ('outside_validity', 'suspended'))):
            with self.subTest(statuses=statuses):
                self.answer(reply(statuses))
                status, output = self.query(VAST_SPACECRAFT_STATE=str(self.work/f'state{i}.json'))
                self.assertEqual(status, 0)
                self.assertTrue(output.startswith(SPEKTR_R))
                self.assertEqual('Spektr-RG' in output, VALID in statuses)
                log = self.log()
                self.assertIn('Spektr-RG from the spacecraft service 127.0.0.1', log)
                self.assertNotIn('Spektr-R from', log)

    def check_gap(self, reason, result):
        self.assertEqual(result, (0, ''))
        log = self.log()
        for text in ('Spektr-R from', 'Spektr-RG from', 'JD ' + ' '.join(JD), reason):
            self.assertIn(text, log)
        self.assertIsNone(self.saved()['release'])

    def test_failures(self):
        self.query()  # these predictions should not outlive the next request
        self.answer(reply(), status=503)
        self.check_gap('HTTP error', self.query())
        self.server.paths.clear()
        self.answer(b'<html>', status=302)
        self.check_gap('Malformed reply', self.query())
        self.assertEqual(len(self.server.paths), 1)
        self.answer({**reply(), 'site': 'V36'})
        self.check_gap('Malformed reply', self.query())
        self.answer(b' '*client.MAX_REPLY_BYTES + json.dumps(reply()).encode())
        self.check_gap('too large', self.query())
        self.answer(reply())
        self.server.paths.clear()
        for address in ('http://spacecraft.invalid/spacecraft.py', 'https://spacecraft.invalid/?x=1', 'file:///etc/hosts'):
            with self.subTest(address=address):
                self.check_gap('HTTPS', self.query(VAST_SPACECRAFT_URL=address))
        self.check_gap('fixed location', self.run_client('query', '247', *JD))
        self.assertEqual(self.server.paths, [])

    def test_time_limit_for_a_slow_reply(self):
        self.server.slow_bytes = 100  # one byte in 0.1 s
        started = time.monotonic()
        self.check_gap('No complete reply within 1 s', self.query(VAST_SPACECRAFT_TIMEOUT='1'))
        self.assertLess(time.monotonic() - started, 8)

    def test_suspension(self):
        self.answer(reply(('suspended', 'suspended'), release='r2'))
        self.assertEqual(self.query(), (0, SPEKTR_R))
        self.assertIn('suspended in release r2', self.log())
        # A suspension applies to the entire orbit, including older requests during an outage.
        self.answer(b'', status=503)
        self.assertEqual(self.query(), (0, ''))
        self.assertIn('suspended in release r2', self.log())
        self.assertEqual(self.query('2461390.5'), (0, ''))
        # Neither does the same or an older release
        self.answer(reply(release='r2'))
        self.assertEqual(self.query(), (0, SPEKTR_R))
        self.answer(reply(release='r1', latest='2026-12-01'))
        self.assertEqual(self.query(), (0, SPEKTR_R))
        self.answer(reply(release='r3', latest='2026-12-30'))
        self.assertEqual(self.query(), (0, SPEKTR_R + SPEKTR_RG))
        self.answer(b'', status=503)
        self.assertEqual(self.query(), (0, ''))
        (self.work/'state.json').write_text('{')
        self.assertEqual(self.query(), (0, ''))

    def install(self, name):
        """Make a download program that saves its arguments and prints a good reply."""
        (self.work/'bin').mkdir()
        (self.work/'reply').write_text(json.dumps(reply()))
        program = self.work/'bin'/name
        program.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > "{self.work}/arguments"\n'
                           f'PATH=/usr/bin:/bin\ncat "{self.work}/reply"\n')
        program.chmod(0o755)
        return str(program.parent)

    def arguments(self):
        return (self.work/'arguments').read_text().splitlines()

    def test_curl_settings(self):
        path = self.install('curl') + os.pathsep + os.environ['PATH']
        self.assertEqual(self.query(PATH=path, VAST_SPACECRAFT_URL='https://spacecraft.invalid/spacecraft.py',
                                    VAST_CURL_PROXY='--insecure --proxy socks5h://127.0.0.1:1080'),
                         (0, SPEKTR_R + SPEKTR_RG))
        arguments = self.arguments()
        self.assertEqual(arguments[:4], ['--disable', '--insecure', '--proxy', 'socks5h://127.0.0.1:1080'])
        self.assertIn('--no-insecure', arguments[3:])
        self.assertNotIn('--noproxy', arguments)
        self.assertEqual(arguments[arguments.index('--proto') + 1], '=https')
        self.assertEqual(arguments[-1],
                         'https://spacecraft.invalid/spacecraft.py?site=TTU&jd=2461402.57656&jd=2461402.57716')

    def test_wget_without_curl(self):
        self.assertEqual(self.query(PATH=self.install('wget')), (0, SPEKTR_R + SPEKTR_RG))
        self.assertIn('--no-proxy', self.arguments())

    def near(self, i, east, north):
        """Return a detection at this offset in arcsec from Spektr-RG on one of the two images."""
        dec = 30.764166667 + 0.0004*i + north/3600
        return JD[i], 87.585 - 0.0002*i + east/3600/math.cos(math.radians(dec)), dec

    def match(self, *detections):
        lines = ''.join(f'{jd} {ra:.7f} {dec:.7f}\n' for jd, ra, dec in detections)
        return self.run_client('match', str(self.work/'sidecar.json'), detections=lines)[1]

    def test_match(self):
        self.query()
        pair = self.near(0, 10, 3), self.near(1, 10, -4)
        note = self.match(*pair)
        self.assertIn('Spektr-RG (2019-040A)', note)
        self.assertIn('10.4 arcsec (E +10.0, N +3.0) at JD 2461402.57656, '
                      '10.8 arcsec (E +10.0, N -4.0) at JD 2461402.57716', note)
        self.assertIn('Station TTU, orbit release r1, latest observation 2026-12-27, forecast', note)
        self.assertNotIn('recovery', note)
        self.assertNotIn('2011-037A', note)
        self.assertEqual(self.match(self.near(0, 0, 1900), self.near(1, 0, 1900)), '')
        self.assertEqual(self.match(('2461402.6', 87.585, 30.764)), '')
        self.answer(reply((VALID, 'outside_validity')))
        self.query()
        self.assertIn('at JD 2461402.57656, no prediction at JD 2461402.57716', self.match(*pair))
        self.answer(b'', status=503)
        self.query()
        self.assertEqual(self.match(*pair), '')

    def test_recovery_predictions(self):
        data = reply()
        for i, epoch in enumerate(data['epochs']):
            epoch['targets'][1].update(recovery=bool(i), nominal_end=float(JD[0]) + 0.5/86400)
        self.answer(data)
        self.assertEqual(self.query(), (0, SPEKTR_R + SPEKTR_RG))
        note = self.match(self.near(0, 0, 0), self.near(1, 0, 0))
        self.assertIn('at JD 2461402.57656, ', note)
        self.assertIn('at JD 2461402.57716 (uncertain prediction for recovery only)', note)
        # The nominal first image is inside the forecast, but this detector row is just beyond it.
        row = f'2461402.57657134 87.585 30.764166667 {JD[0]}\n'
        note = self.run_client('match', str(self.work/'sidecar.json'), detections=row)[1]
        self.assertIn('at JD 2461402.576571 (uncertain prediction for recovery only)', note)

    def test_row_time_needs_the_same_frame_and_valid_orbit(self):
        data = reply()
        data['epochs'][1]['targets'][1]['end'] = float(JD[1]) + 0.5/86400
        self.answer(data)
        self.query()

        def note(image_jd):
            detections = (f'2461402.57657134 87.585 30.764166667 {image_jd}\n'
                          f'2461402.57717134 87.5848 30.764566667 {JD[1]}\n')
            return self.run_client('match', str(self.work/'sidecar.json'), detections=detections)[1]

        self.assertIn('at JD 2461402.576571, no prediction at JD 2461402.577171', note(JD[0]))
        self.assertEqual(note('2461402.576561'), '')  # nearby, but a different image
        self.assertEqual(len(self.server.paths), 1)

    def test_providers(self):
        self.answer(reply(('outside_validity', 'outside_validity')))
        positions = self.query()[1]
        (self.work/'list').write_text('05:31:28.54 +12:10:23.1 JWST\n' + positions)
        self.assertEqual(
            self.run_client('providers', str(self.work/'sidecar.json'), str(self.work/'list')),
            (0, 'JPL HORIZONS (JWST), spacecraft service 127.0.0.1 (Spektr-R, station TTU, release r1, '
                'JD 2461402.57656 2461402.57716)\n'))


if __name__ == '__main__':
    unittest.main()
