import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import pelican_renew as r


class RenewTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.state = Path(self.tmp.name)
        self.now = 1_800_000_000
        self.old = {r.APP: self.now + 100, r.APP + '.Share': self.now + 200}
        self.new = {key: self.now + 900_000 for key in self.old}
        self.record = {'udid': 'phone', 'team': 'TEAM', 'url': 'old',
                       'expires': self.old, 'revision': 'abc'}
        self.write_record()
        self.app = self.state / 'new.app'
        self.app.mkdir()
        self.url = self.patch('current_url', side_effect=['old', 'old', 'new'])
        self.refresh = self.patch('refresh', return_value=self.app)
        self.inspect = self.patch('inspect_app', return_value=self.new)
        self.install = self.patch('install', return_value='new')
        self.patch('warn')

    def patch(self, name, **kwargs):
        patcher = mock.patch.object(r, name, **kwargs)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def write_record(self):
        (self.state / 'installed.json').write_text(json.dumps(self.record))

    def run_renewal(self, force=False):
        return r.run(self.state, self.now, force=force)

    def test_skips_fresh_installation_unless_forced(self):
        self.record['expires'] = {key: self.now + 7 * 86400 for key in self.old}
        self.write_record()
        self.run_renewal()
        self.refresh.assert_not_called()
        self.run_renewal(force=True)
        self.refresh.assert_called_once()

    def test_renewal_rechecks_url_and_saves_installation(self):
        self.run_renewal()
        self.assertGreaterEqual(self.url.call_count, 2)
        self.install.assert_called_once_with('phone', self.app)
        saved = json.loads((self.state / 'installed.json').read_text())
        self.assertEqual(saved['url'], 'new')
        self.assertEqual(saved['expires'], self.new)

    def test_unreachable_device_never_signs(self):
        self.url.side_effect = RuntimeError('unreachable')
        with self.assertRaises(RuntimeError):
            self.run_renewal()
        self.refresh.assert_not_called()
        self.install.assert_not_called()

    def test_changed_url_never_signs(self):
        self.url.side_effect = ['different']
        with self.assertRaises(RuntimeError):
            self.run_renewal()
        self.refresh.assert_not_called()
        self.install.assert_not_called()

    def test_url_changed_after_signing_never_installs(self):
        self.url.side_effect = ['old', 'different']
        with self.assertRaises(RuntimeError):
            self.run_renewal()
        self.install.assert_not_called()

    def test_each_expiry_must_improve(self):
        for key in self.old:
            with self.subTest(bundle=key):
                self.inspect.return_value = dict(self.new, **{key: self.old[key]})
                with self.assertRaises(RuntimeError):
                    self.run_renewal()
                self.install.assert_not_called()

    def test_unlocked_running_reader_defers(self):
        with mock.patch.object(r, 'device', side_effect=[
                {'passcodeRequired': False}, {'runningProcesses': [{}]}]) as device:
            with self.assertRaisesRegex(RuntimeError, 'Deferring'):
                r.require_idle('phone')
            self.assertEqual(device.call_count, 2)

    def test_verification_failure_keeps_install_receipt(self):
        self.url.side_effect = ['old', 'old', RuntimeError('disconnected')]
        with self.assertRaisesRegex(RuntimeError, 'disconnected'):
            self.run_renewal()
        saved = json.loads((self.state / 'installed.json').read_text())
        self.assertEqual(saved['url'], 'new')

    def test_stale_pending_is_rebuilt(self):
        staged = dict(url='old', until=self.now + r.DAY, app=str(self.app))
        (self.state / 'pending.json').write_text(json.dumps(staged))
        self.run_renewal()
        self.refresh.assert_called_once()

    def test_install_failure_reuses_pending_build(self):
        self.url.side_effect = ['old', 'old', 'old', 'old', 'new']
        self.install.side_effect = RuntimeError('install failed')
        with self.assertRaises(RuntimeError):
            self.run_renewal()
        self.assertTrue((self.state / 'pending.json').exists())
        self.install.side_effect = None
        self.install.return_value = 'new'
        self.now += 1800
        self.run_renewal()
        self.refresh.assert_called_once()
        saved = json.loads((self.state / 'installed.json').read_text())
        self.assertEqual(saved['url'], 'new')
        self.assertEqual(saved['expires'], self.new)


if __name__ == '__main__':
    unittest.main()
