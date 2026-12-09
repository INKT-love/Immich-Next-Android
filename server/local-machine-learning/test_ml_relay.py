import importlib.util
import unittest
import urllib.error
from pathlib import Path
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location('ml_relay', Path(__file__).with_name('immich-ml-relay.py'))
relay = importlib.util.module_from_spec(spec)
spec.loader.exec_module(relay)


class RelayTests(unittest.TestCase):
    def test_missing_credentials_cannot_contact_pc(self):
        with patch.object(relay, 'read_json') as request:
            with self.assertRaises(relay.RelayError) as error:
                relay.relay({}, 'start')
        self.assertEqual(error.exception.status, 401)
        request.assert_not_called()

    def test_non_admin_cannot_contact_pc(self):
        with patch.object(relay, 'read_json', return_value={'isAdmin': False}) as request:
            with self.assertRaises(relay.RelayError) as error:
                relay.relay({'Authorization': 'Bearer test-session'}, 'start')
        self.assertEqual(error.exception.status, 403)
        self.assertEqual(request.call_count, 1)

    def test_uses_configured_host_and_cookie_session_for_control(self):
        host_file = Mock()
        host_file.read_text.return_value = '192.168.100.25\n'
        result = {'online': True, 'gpu_online': True, 'manual_enabled': True}
        headers = {'Cookie': 'immich_access_token=test-session; other=value'}
        with patch.object(relay, 'HOST_FILE', host_file), \
                patch.object(relay, 'read_json', side_effect=[{'isAdmin': True}, result]) as request:
            self.assertEqual(relay.relay(headers, 'start'), result)
        self.assertEqual(request.call_args.args[0], 'http://192.168.100.25:3004/control')
        self.assertEqual(request.call_args.args[1]['Authorization'], 'Bearer test-session')
        self.assertEqual(request.call_args.args[2], {'action': 'start'})

    def test_offline_pc_returns_status_but_rejects_start(self):
        host_file = Mock()
        host_file.read_text.return_value = '192.168.100.25'
        for action in ['status', 'start', 'stop']:
            with self.subTest(action=action), patch.object(relay, 'HOST_FILE', host_file), \
                    patch.object(relay, 'read_json', side_effect=[{'isAdmin': True}, urllib.error.URLError('offline')]):
                if action == 'status':
                    self.assertFalse(relay.relay({'Authorization': 'Bearer test-session'}, action)['online'])
                else:
                    with self.assertRaises(relay.RelayError) as error:
                        relay.relay({'Authorization': 'Bearer test-session'}, action)
                    self.assertEqual(error.exception.status, 503)

    def test_invalid_action_and_public_target_are_rejected(self):
        with self.assertRaises(relay.RelayError) as error:
            relay.relay({'Authorization': 'Bearer test-session'}, 'http://other-host')
        self.assertEqual(error.exception.status, 400)
        host_file = Mock()
        host_file.read_text.return_value = '8.8.8.8'
        with patch.object(relay, 'HOST_FILE', host_file), patch.object(relay, 'read_json', return_value={'isAdmin': True}):
            with self.assertRaises(relay.RelayError) as error:
                relay.relay({'Authorization': 'Bearer test-session'}, 'start')
        self.assertEqual(error.exception.status, 503)


if __name__ == '__main__':
    unittest.main()
