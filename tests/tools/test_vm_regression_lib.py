import importlib
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


TOOL = Path(__file__).resolve().parents[2] / 'tool'
with patch.object(sys, 'path', [str(TOOL), *sys.path]):
    lib = importlib.import_module('vm_regression_lib')


JOB_ID = 'a' * 32


class FakeRpc(lib.Rpc):
    def __init__(self, responses):
        super().__init__('v1')
        self.responses = iter(responses)
        self.calls = []

    def __call__(self, request, timeout=120):
        self.calls.append((request, timeout))
        response = next(self.responses)
        if isinstance(response, Exception):
            raise response
        return response


def job_response(state):
    return {'code': 'ok', 'jobs': [{'id': JOB_ID, 'status': state, 'checkpoint': 0}]}


class RpcJobTests(unittest.TestCase):
    def setUp(self):
        self.now = 0
        clock = SimpleNamespace(monotonic=lambda: self.now, sleep=self.advance)
        self.enterContext(patch.object(lib, 'time', clock))

    def advance(self, seconds):
        self.now += seconds

    def test_retries_busy_empty_and_interrupted_status_calls(self):
        rpc = FakeRpc([
            {'code': 'busy', 'jobs': []},
            {'code': 'ok', 'jobs': []},
            {'code': 'rpc_unparsable'},
            subprocess.TimeoutExpired('ssh', .25),
            job_response('running'),
            job_response('succeeded'),
        ])

        result = rpc.wait_job(JOB_ID, timeout=2, interval=.25)

        self.assertEqual(result['status'], 'succeeded')
        self.assertEqual([timeout for _, timeout in rpc.calls], [2, 1.75, 1.5, 1.25, 1, .75])

    def test_busy_stops_at_deadline_and_keeps_last_job_state(self):
        rpc = FakeRpc([job_response('running'), *[{'code': 'busy', 'jobs': []}] * 30])

        with self.assertRaisesRegex(TimeoutError, f'{JOB_ID}.*running.*busy'):
            rpc.wait_job(JOB_ID, timeout=1, interval=.75)

        self.assertEqual(self.now, 1)
        self.assertEqual([timeout for _, timeout in rpc.calls], [1, .25])

    def test_empty_result_times_out_with_job_id_and_poll_state(self):
        rpc = FakeRpc([{'code': 'ok', 'jobs': []}])

        with self.assertRaisesRegex(TimeoutError, f'{JOB_ID}.*empty'):
            rpc.wait_job(JOB_ID, timeout=.25)

        self.assertEqual(self.now, .25)

    def test_status_timeout_consumes_the_remaining_budget(self):
        class HangingRpc(FakeRpc):
            def __call__(inner, request, timeout=120):
                self.advance(timeout)
                return super().__call__(request, timeout=timeout)

        rpc = HangingRpc([subprocess.TimeoutExpired('ssh', .5)])

        with self.assertRaisesRegex(TimeoutError, f'{JOB_ID}.*rpc_timeout'):
            rpc.wait_job(JOB_ID, timeout=.5)

        self.assertEqual(self.now, .5)
        self.assertEqual([timeout for _, timeout in rpc.calls], [.5])

    def test_recovers_when_ssh_closes_without_a_response(self):
        rpc = lib.Rpc('v1')
        responses = [
            subprocess.CompletedProcess('ssh', 255, stdout=b''),
            subprocess.CompletedProcess('ssh', 0, stdout=b'{"code":"ok","jobs":[{"status":"succeeded"}]}'),
        ]

        with patch.object(lib, 'remote', side_effect=responses) as remote:
            self.assertEqual(rpc.wait_job(JOB_ID, timeout=2)['status'], 'succeeded')

        self.assertEqual([call.kwargs['timeout'] for call in remote.call_args_list], [2, 1])

    def test_refused_submit_does_not_poll(self):
        request = {'version': 1, 'action': 'submit', 'id': JOB_ID}
        for code in ('busy', 'conflict'):
            with self.subTest(code=code):
                rpc = FakeRpc([{'code': code, 'jobs': []}])
                with self.assertRaisesRegex(RuntimeError, f'submit refused: {code}'):
                    rpc.run_job(request)
                self.assertEqual(rpc.calls, [(request, 120)])

    def test_returns_failed_job_to_caller(self):
        request = {'version': 1, 'action': 'submit', 'id': JOB_ID}
        rpc = FakeRpc([{'code': 'ok'}, job_response('failed')])

        self.assertEqual(rpc.run_job(request)['status'], 'failed')

    def test_reports_progress_changes_and_returns_cancelled_job(self):
        planned = job_response('planned')
        running = job_response('running')
        checkpoint = job_response('running')
        checkpoint['jobs'][0]['checkpoint'] = 1
        cancelled = job_response('cancelled')
        rpc = FakeRpc([planned, planned, running, checkpoint, cancelled])
        observed = []

        self.assertEqual(rpc.wait_job(JOB_ID, on_progress=observed.append)['status'], 'cancelled')
        self.assertEqual(observed, [response['jobs'][0] for response in (planned, running, checkpoint, cancelled)])


class Fail2banRepoTests(unittest.TestCase):
    def test_uploads_pinned_packages_then_makes_them_the_only_source(self):
        calls = []
        with tempfile.TemporaryDirectory() as directory, patch.object(lib, 'fixture', return_value=Path(directory)):
            for filename, _, _ in lib.FAIL2BAN_DEBS:
                (Path(directory) / filename).write_bytes(filename.encode())
            lib.fail2ban_repo(lambda command, data=b'': calls.append((command, data)))

        self.assertEqual(calls[0], ('mkdir -p -m 755 ' + lib.FAIL2BAN_REPO, b''))
        uploads = calls[1:-1]
        self.assertEqual([data for _, data in uploads], [name.encode() for name, _, _ in lib.FAIL2BAN_DEBS])
        for (command, _), (name, _, _) in zip(uploads, lib.FAIL2BAN_DEBS):
            self.assertTrue(command.endswith('cat > ' + lib.FAIL2BAN_REPO + '/' + name))
        script = calls[-1][0]
        self.assertTrue(script.startswith('set -e\n'))
        self.assertIn("echo 'deb [trusted=yes] file:%s ./'" % lib.FAIL2BAN_REPO, script)
        self.assertIn('apt-ftparchive packages . > Packages', script)
