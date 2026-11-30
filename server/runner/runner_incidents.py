"""Bounded crash history independent of runner.py and its job database."""
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import time

# -I keeps the installed script directory off sys.path.
if __name__ == '__main__':
    sys.path.insert(0, str(Path(__file__).resolve().parent))

from contract import SCHEMA

STATE = Path('/var/lib/antirkn-runner')
FILE = 'incidents.json'
MAX_BYTES = 8192
SPEC = SCHEMA['incidents']
VERSION = re.compile(r'v[1-9][0-9]{0,4}')


def read_history(directory):
    parent = os.open(str(directory), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        meta = os.fstat(parent)
        if meta.st_uid != 0 or stat.S_IMODE(meta.st_mode) != 0o700:
            raise ValueError('incident_directory')
        fd = os.open(FILE, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        with os.fdopen(fd, 'rb') as stream:
            meta = os.fstat(stream.fileno())
            if (not stat.S_ISREG(meta.st_mode) or meta.st_uid != 0
                    or stat.S_IMODE(meta.st_mode) != 0o600 or meta.st_size > MAX_BYTES):
                raise ValueError('incident_file')
            data = stream.read(MAX_BYTES + 1)
            if len(data) > MAX_BYTES:
                raise ValueError('incident_file')
    finally:
        os.close(parent)
    events = json.loads(data)
    if not isinstance(events, list) or len(events) > SPEC['limit']:
        raise ValueError('incident_history')
    for event in events:
        if (not isinstance(event, dict) or set(event) != {'at', 'result', 'version', 'exitStatus', 'signal'}
                or type(event['at']) is not int or not 0 < event['at'] <= 253402300799
                or not isinstance(event['version'], str) or not VERSION.fullmatch(event['version'])
                or event['result'] not in SPEC['results']
                or event['exitStatus'] is not None and (type(event['exitStatus']) is not int
                                                        or not 0 <= event['exitStatus'] <= 255)
                or event['signal'] is not None and event['signal'] not in SPEC['signals']
                or event['exitStatus'] is not None and event['signal'] is not None):
            raise ValueError('incident_entry')
    return events


def record(directory, version, env):
    result = env.get('SERVICE_RESULT')
    if result not in SPEC['results'] or not VERSION.fullmatch(version):
        return
    kind, status = env.get('EXIT_CODE'), env.get('EXIT_STATUS', '')
    event = dict(at=int(time.time()), result=result, version=version, exitStatus=None, signal=None)
    if kind == 'exited' and re.fullmatch(r'[0-9]{1,3}', status) and int(status) <= 255:
        event['exitStatus'] = int(status)
    if kind in ('killed', 'dumped') and status in SPEC['signals']:
        event['signal'] = status
    try:
        events = read_history(directory)
    except FileNotFoundError:
        events = []
    # systemd runs this hook serially, before it can start the service again.
    events.append(event)
    from panel import atomic_file
    atomic_file(directory / FILE, json.dumps(events[-SPEC['limit']:], separators=(',', ':')).encode())


def unit_properties():
    names = ('LoadState', 'ActiveState', 'Result', 'ExecStart', 'ExecStopPost')
    result = subprocess.run(
        ['/usr/bin/systemctl', 'show', 'antirkn-runner.service', '--no-pager']
        + ['--property=' + name for name in names],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        errors='replace', timeout=5, check=False,
    )
    return dict(line.split('=', 1) for line in result.stdout.splitlines() if '=' in line)


def report_response(directory=STATE):
    try:
        properties = unit_properties()
    except (OSError, subprocess.TimeoutExpired):
        properties = {}
    state = properties.get('ActiveState')
    if properties.get('LoadState') == 'not-found':
        state = 'missing'
    if state not in SPEC['states']:
        state = 'unknown'
    version = re.search(r'/usr/local/lib/antirkn-runner/(v[1-9][0-9]{0,4})/runner\.py\b',
                        properties.get('ExecStart', ''))
    result = properties.get('Result')
    try:
        events = read_history(directory)
        history = 'ready'
    except FileNotFoundError:
        events = []
        history = ('ready' if '/runner_incidents.py record' in properties.get('ExecStopPost', '')
                   else 'unavailable' if state == 'unknown' else 'unsupported')
    except (OSError, ValueError, RecursionError):
        events = []
        history = 'unavailable'
    return dict(version=SCHEMA['version'], code='ok', alive=False, jobs=[], incidents=dict(
        state=state, history=history, version=version.group(1) if version else None,
        result=result if result in SPEC['results'] else None, events=events))


if __name__ == '__main__':
    try:
        if sys.argv[1:] == ['record']:
            record(STATE, Path(__file__).absolute().parent.name, os.environ)
    except (OSError, ValueError, RecursionError) as error:
        print('[runner] incident record failed: ' + type(error).__name__, file=sys.stderr)
