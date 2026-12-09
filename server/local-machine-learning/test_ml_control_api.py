import importlib.util
import json
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest.mock import patch


spec = importlib.util.spec_from_file_location(
    'ml_control_api', Path(__file__).with_name('immich-ml-control-api.py')
)
api = importlib.util.module_from_spec(spec)
spec.loader.exec_module(api)


class ControlTests(unittest.TestCase):
    def setUp(self):
        self.config = {'machineLearning': {'enabled': False, 'urls': ['http://ml-host.example:3003']}}
        self.queues = [
            {'name': name, 'isPaused': True, 'statistics': {'active': 0, 'waiting': 0, 'delayed': 0}}
            for name in api.QUEUES
        ]

    def request(self, path, token, method='GET', body=None, **kwargs):
        if path == '/users/me':
            return {'isAdmin': True}
        if path == '/admin/config':
            return self.config
        if path == '/queues':
            return self.queues
        return None

    def test_stopped_gpu_keeps_control_online(self):
        with patch.object(api, 'request', side_effect=self.request), patch.object(api, 'local_online', return_value=False):
            result = api.control('test-session', 'status')
        self.assertTrue(result['online'])
        self.assertFalse(result['gpu_online'])
        self.assertFalse(result['manual_enabled'])

    def test_start_restores_all_machine_learning_queues(self):
        with patch.object(api, 'request', side_effect=self.request) as request, \
                patch.object(api, 'local_online', return_value=True), patch.object(api.subprocess, 'run') as run:
            result = api.control('test-session', 'start')
        run.assert_called_once_with(['/usr/local/sbin/immich-ml-control', 'start'], check=True, timeout=90)
        self.assertTrue(result['online'])
        self.assertTrue(result['gpu_online'])
        self.assertTrue(result['manual_enabled'])
        resumed = [call.args[0] for call in request.call_args_list
                   if len(call.args) > 3 and call.args[2] == 'PUT' and call.args[3] == {'isPaused': False}]
        self.assertEqual(set(resumed), {'/queues/' + name for name in api.QUEUES})

    def test_stop_keeps_control_available_and_pauses_queues(self):
        self.config['machineLearning']['enabled'] = True
        for queue in self.queues:
            queue['isPaused'] = False
        with patch.object(api, 'request', side_effect=self.request) as request, \
                patch.object(api, 'local_online', return_value=False), patch.object(api.subprocess, 'run') as run:
            result = api.control('test-session', 'stop')
        run.assert_called_once_with(['/usr/local/sbin/immich-ml-control', 'stop'], check=True, timeout=45)
        self.assertTrue(result['online'])
        self.assertFalse(result['gpu_online'])
        self.assertFalse(result['manual_enabled'])
        paused = [call.args[0] for call in request.call_args_list
                  if len(call.args) > 3 and call.args[2] == 'PUT' and call.args[3] == {'isPaused': True}]
        self.assertEqual(set(paused), {'/queues/' + name for name in api.QUEUES})

    def test_non_admin_cannot_control_gpu(self):
        with patch.object(api, 'request', return_value={'isAdmin': False}), patch.object(api.subprocess, 'run') as run:
            with self.assertRaises(PermissionError):
                api.control('test-session', 'start')
        run.assert_not_called()

    def test_status_does_not_wait_for_a_start_or_stop_lock(self):
        server = ThreadingHTTPServer(('127.0.0.1', 0), api.Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            with patch.object(api, 'control', return_value={'online': True, 'gpu_online': False}):
                with api.LOCK:
                    request = urllib.request.Request(
                        f'http://127.0.0.1:{server.server_port}/control',
                        headers={'Authorization': 'Bearer test-session'},
                    )
                    with urllib.request.urlopen(request, timeout=2) as response:
                        self.assertTrue(json.load(response)['online'])
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)


if __name__ == '__main__':
    unittest.main()
