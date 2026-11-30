import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'server/runner'))
from contract import validate_request
from runner import Store
from panel import PanelInstaller, PanelError, access_for


def request():
    return dict(version=1, action='submit', kind='panel_install', id='1' * 32,
                count=6, interval=1, port=2053, fingerprint='a' * 64)


class PanelTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.store = Store(self.root)
    def tearDown(self):
        self.store.close()
        self.temp.cleanup()

    def status(self):
        return self.store.request(dict(version=1, action='status', id=request()['id'], cursor=0))['jobs'][0]

    def test_component_contract_rejects_arbitrary_code_url_and_wrong_steps(self):
        for delta in ({'kind':'shell'}, {'port':True}, {'port':22}, {'url':'http://invalid'},
                      {'count':7}, {'interval':2}, {'fingerprint':'../file'}):
            with self.subTest(delta=delta), self.assertRaises(ValueError):
                validate_request({**request(), **delta})

    def test_preflight_refusal_has_no_component_effect(self):
        self.store.request(request())
        with patch('panel.prerequisites', return_value=['disk_space']):
            self.store.tick()
        job = self.status()
        self.assertEqual(job['status'], 'failed')
        self.assertEqual(job['events'][-1]['code'], 'panel_prerequisites')
        self.assertFalse((self.root / ('panel-' + request()['id'])).exists())

    def test_download_failure_remains_retryable_with_same_identity(self):
        self.store.request(request())
        with patch.object(PanelInstaller, 'step', side_effect=PanelError('panel_download_failed')):
            self.store.tick()
        self.assertEqual(self.status()['status'], 'failed')
        result = self.store.request(dict(version=1, action='resume', id=request()['id']))
        self.assertEqual(result['code'], 'ok')
        self.assertEqual(self.status()['checkpoint'], 0)
        self.assertEqual(self.store.db.execute('SELECT COUNT(*) FROM jobs').fetchone()[0], 1)

    def test_cancel_after_effect_is_partial_not_rollback(self):
        self.store.request(request())
        self.store.request(dict(version=1, action='cancel', id=request()['id']))
        with patch.object(PanelInstaller, 'abort', return_value='partially_applied'):
            self.store.tick()
        self.assertEqual(self.status()['status'], 'partially_applied')
        self.assertEqual(self.status()['events'][-1]['code'], 'panel_cancelled_partial')

    def test_crash_and_resume_preserve_checkpoint_and_request(self):
        self.store.request(request())
        with self.store.db:
            self.store.db.execute("UPDATE jobs SET checkpoint=3,status='running'")
        self.store.recover()
        def step(installer, checkpoint):
            self.assertEqual(checkpoint, 3)
            installer.checkpoint(4, 'panel_configure')
        with patch.object(PanelInstaller, 'step', step):
            self.store.tick()
        self.assertEqual(self.status()['checkpoint'], 4)
        self.assertEqual(self.status()['kind'], 'panel_install')
        self.assertEqual(self.store.request(request())['code'], 'ok')

    def test_archive_traversal_and_links_never_reach_destinations(self):
        for name, kind in [('x-ui/../../escape', tarfile.REGTYPE), ('x-ui/x-ui', tarfile.SYMTYPE)]:
            with self.subTest(name=name):
                installer = PanelInstaller(self.store, request())
                installer.directory.mkdir(exist_ok=True)
                archive = self.root / 'bad.tar.gz'
                with tarfile.open(archive, 'w:gz') as stream:
                    item = tarfile.TarInfo(name); item.type = kind
                    if kind == tarfile.SYMTYPE: item.linkname = '/etc/passwd'
                    stream.addfile(item, io.BytesIO(b''))
                with self.assertRaises(PanelError): installer.extract(archive)
                self.assertFalse(installer.ownership.exists())

    def test_pinned_core_replaces_the_bundled_xray(self):
        """The release's Xray comes from its own Xray-core archive, verified,
        instead of the older one bundled in the 3x-ui archive."""
        import hashlib, zipfile
        sha = lambda data: hashlib.sha256(data).hexdigest()
        archive = self.root / 'release.tar.gz'
        with tarfile.open(archive, 'w:gz') as stream:
            for name, data in (('x-ui/x-ui', b'panel'), ('x-ui/bin/xray-linux-amd64', b'bundled core')):
                item = tarfile.TarInfo(name); item.size = len(data)
                stream.addfile(item, io.BytesIO(data))
        for core, expected in ((b'pinned core', None), (b'other core', PanelError)):
            with self.subTest(core=core):
                installer = PanelInstaller(self.store, request())
                installer.directory.mkdir(exist_ok=True)
                with zipfile.ZipFile(installer.directory / 'core.zip', 'w') as bundle:
                    bundle.writestr('xray', core)
                    bundle.writestr('geoip.dat', b'ignored')
                zipped = (installer.directory / 'core.zip').read_bytes()
                installer.release = dict(sha256=sha(archive.read_bytes()),
                    files={'x-ui': sha(b'panel'), 'bin/xray-linux-amd64': sha(b'pinned core')},
                    core=dict(sha256=sha(zipped), bytes=len(zipped), binarySha256=sha(b'pinned core')))
                if expected:
                    with self.assertRaises(expected): installer.unpack(archive)
                    continue
                target = installer.unpack(archive)
                self.assertEqual((target / 'bin/xray-linux-amd64').read_bytes(), b'pinned core')
                self.assertEqual((target / 'x-ui').read_bytes(), b'panel')

    def test_generated_credentials_are_stable_and_absent_from_job_records(self):
        key = self.root / 'key'; key.write_bytes(bytes(range(32)))
        self.store.request(request())
        with patch('panel.KEY', key), patch('panel.safe_file'):
            access = access_for(request()['id'], 2053)
            again = access_for(request()['id'], 2053)
        self.assertEqual(access, again)
        self.assertEqual(len(access['password']), 43)
        row = self.store.db.execute('SELECT request FROM jobs').fetchone()[0]
        self.assertNotIn(access['password'], row + json.dumps(self.status()))

    def test_access_not_returned_before_verified_completion(self):
        self.store.request(request())
        result = self.store.request(dict(version=1, action='panel_access', id=request()['id']))
        self.assertEqual(result['code'], 'missing')
        self.assertNotIn('panelAccess', result)


    def test_verify_waits_for_an_empty_status_instead_of_crashing(self):
        # 3x-ui answers success with obj null / xray null right after start;
        # that raised AttributeError and killed the runner daemon.
        import panel
        installer = PanelInstaller(self.store, request())
        good = dict(xray=dict(state='running', version=panel.RELEASE['xrayVersion']),
                    panelVersion=panel.RELEASE['panelVersion'])
        statuses = iter([None, dict(xray=None), good])
        logins = []
        class Api:
            def __init__(self, *a, **k): pass
            def login(self, *a): logins.append(a)
            def call(self, path, data=None):
                if path.endswith('setting/all'):
                    return dict(webListen='127.0.0.1', webPort=2053, webBasePath='/x/', subEnable=False)
                if path.endswith('inbounds/list'):
                    return []
                return next(statuses)
        def command(argv, **k):
            return (panel.RELEASE['panelVersion'] if argv[0].endswith('x-ui')
                    else 'Xray ' + panel.RELEASE['xrayVersion'] + ' (fixture)').encode()
        with patch.object(installer, 'assert_owned'), \
                patch('panel.access_for', return_value=dict(port=2053, basePath='/x/', username='u', password='p')), \
                patch('panel_api.PanelApi', Api), patch('panel.command', side_effect=command), \
                patch('panel.systemctl'), patch('panel.time.sleep'):
            installer.verify()
        self.assertIsNone(next(statuses, None))
        # One session for the whole wait: 3x-ui limits repeated logins.
        self.assertEqual(len(logins), 1)

    def test_download_polls_cancel_cheaply_and_never_commits_heartbeats(self):
        import hashlib, io
        from unittest.mock import Mock
        data = bytes(range(256)) * 4096 * 8  # 8 MiB
        installer = PanelInstaller(self.store, request())
        installer.directory.mkdir()
        installer.release = dict(url='https://fixture.invalid/x.tar.gz', bytes=len(data),
                                 sha256=hashlib.sha256(data).hexdigest())
        response = io.BytesIO(data); response.geturl = lambda: 'https://fixture.invalid/x.tar.gz'
        self.store.heartbeat = Mock()
        polls = []
        installer.cancelled = lambda: polls.append(1) or False
        with patch('panel.urllib.request.build_opener') as opener:
            opener.return_value.open.return_value = response
            archive = installer.download()
        self.assertEqual(archive.read_bytes(), data)
        self.store.heartbeat.assert_not_called()
        self.assertLessEqual(len(polls), 2)
        # A verified archive is reused without a request.
        self.assertEqual(installer.download(), archive)
        self.assertEqual(opener.return_value.open.call_count, 1)

    def test_cancelled_download_leaves_no_partial_file(self):
        import io
        installer = PanelInstaller(self.store, request())
        installer.directory.mkdir()
        installer.release = dict(url='https://fixture.invalid/x', bytes=4, sha256='0' * 64)
        response = io.BytesIO(b'data'); response.geturl = lambda: 'https://fixture.invalid/x'
        installer.cancelled = lambda: True
        with patch('panel.urllib.request.build_opener') as opener:
            opener.return_value.open.return_value = response
            with self.assertRaises(PanelError) as ctx:
                installer.download()
        self.assertEqual(ctx.exception.code, 'cancelled')
        self.assertEqual(list(installer.directory.iterdir()), [])

    def test_xray_status_tolerates_missing_parts(self):
        from panel_api import xray_status
        for value in (None, [], {}, dict(xray=None), dict(xray='running')):
            self.assertEqual(xray_status(value), {})
        self.assertEqual(xray_status(dict(xray=dict(state='running'))), dict(state='running'))


if __name__ == '__main__': unittest.main()
