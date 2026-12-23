import io
import json
import tempfile
import unittest
from contextlib import redirect_stdout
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

    def test_recent_deploy_delays_renewal_even_with_a_reused_profile(self):
        self.record['expires'] = {key: self.now + 5 * r.DAY for key in self.old}
        self.record['installed_at'] = self.now - r.DAY + 1
        self.write_record()
        self.assertEqual(self.run_renewal(), "Not due")
        self.url.assert_not_called()
        self.install.assert_not_called()
        self.now += 1
        with mock.patch.object(r.time, 'time', return_value=self.now + 45):
            self.assertEqual(self.run_renewal(), "Renewed")
        saved = json.loads((self.state / 'installed.json').read_text())
        self.assertEqual(saved['installed_at'], self.now + 45)

    def test_failed_attempt_allows_retry_next_check(self):
        self.url.side_effect = [RuntimeError('offline'), 'old', 'old', 'new']
        with self.assertRaisesRegex(RuntimeError, 'offline'):
            self.run_renewal()
        self.now += 900
        self.assertEqual(self.run_renewal(), "Renewed")
        self.install.assert_called_once()

    def test_renewal_rechecks_url_and_saves_installation(self):
        self.run_renewal()
        self.assertGreaterEqual(self.url.call_count, 2)
        self.install.assert_called_once_with('phone', self.app, r.APP)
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


class DualRenewTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.primary = root / 'PelicanRenewal'
        self.secondary = root / 'PelicanRenewal-secondary'
        self.now = 1_800_000_000
        self.records = {}
        self.apps = {}
        self.dates = {}
        for state, app_id, phone in (
                (self.primary, r.APP, 'first-phone'),
                (self.secondary, r.SECONDARY_APP, 'second-phone')):
            state.mkdir()
            self.apps[app_id] = state / 'PelicanReader.app'
            self.apps[app_id].mkdir()
            old = {app_id: self.now + 100, app_id + '.Share': self.now + 200}
            self.dates[app_id] = {key: self.now + 7 * r.DAY for key in old}
            self.records[app_id] = dict(udid=phone, team='TEAM', url=f'{phone}-old',
                                        expires=old, revision=phone)
            r.save(state / 'installed.json', self.records[app_id])
        self.patch(r, 'STATE', self.primary)
        self.patch(r, 'SECONDARY_STATE', self.secondary)
        self.patch(r.time, 'time', return_value=self.now)
        self.patch(r.os, 'umask')
        self.patch(r, 'warn')
        self.url = self.patch(r, 'current_url')
        self.refresh = self.patch(r, 'refresh', side_effect=lambda *args, app_id: self.apps[app_id])
        self.inspect = self.patch(r, 'inspect_app', side_effect=lambda *args, app_id: self.dates[app_id])
        self.install = self.patch(r, 'install', side_effect=lambda udid, app, app_id: f'{udid}-new')

    def patch(self, target, name, *args, **kwargs):
        patcher = mock.patch.object(target, name, *args, **kwargs)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def main(self, *args):
        output = io.StringIO()
        with mock.patch.object(r.sys, 'argv', ['pelican_renew.py', *args]), redirect_stdout(output):
            result = r.main()
        return result, output.getvalue()

    def assert_renewed(self, state, app_id):
        expected = dict(self.records[app_id], url=f'{self.records[app_id]["udid"]}-new',
                        expires=self.dates[app_id], installed_at=self.now)
        self.assertEqual(json.loads((state / 'installed.json').read_text()), expected)
        self.assertFalse((state / 'pending.json').exists())

    def assert_only_available_phone_renews(self, offline_state, offline_id, working_state, working_id):
        offline_phone = self.records[offline_id]['udid']
        phone = self.records[working_id]['udid']
        old_url = self.records[working_id]['url']
        self.url.side_effect = [RuntimeError('offline'), old_url, old_url, f'{phone}-new']
        offline_args = ('--secondary',) if offline_id == r.SECONDARY_APP else ()
        working_args = ('--secondary',) if working_id == r.SECONDARY_APP else ()
        self.assertEqual(self.main(*offline_args)[0], 1)
        self.assertEqual(self.main(*working_args)[0], 0)
        self.assertEqual(self.url.call_args_list, [mock.call(offline_phone, offline_id)] +
                         [mock.call(phone, working_id)] * 3)
        self.refresh.assert_called_once_with(working_state / 'source', working_state, 'TEAM', phone,
                                             self.records[working_id]['expires'], app_id=working_id)
        self.inspect.assert_called_once_with(self.apps[working_id], 'TEAM', phone, app_id=working_id)
        self.install.assert_called_once_with(phone, self.apps[working_id], working_id)
        self.assertEqual(json.loads((offline_state / 'installed.json').read_text()), self.records[offline_id])
        self.assertFalse((offline_state / 'pending.json').exists())
        self.assert_renewed(working_state, working_id)
        for args, result in ((offline_args, 'offline'), (working_args, 'Renewed')):
            status, output = self.main('--status', *args)
            self.assertEqual(status, 0)
            self.assertEqual(json.loads(output)['result'], result)

    def test_primary_offline_does_not_block_secondary_renewal(self):
        self.assert_only_available_phone_renews(self.primary, r.APP, self.secondary, r.SECONDARY_APP)

    def test_secondary_offline_does_not_block_primary_renewal(self):
        self.assert_only_available_phone_renews(self.secondary, r.SECONDARY_APP, self.primary, r.APP)

    def test_secondary_rejects_primary_install_record(self):
        r.save(self.secondary / 'installed.json', self.records[r.APP])
        self.assertEqual(self.main('--secondary')[0], 1)
        self.assertEqual(json.loads((self.secondary / 'status.json').read_text())['result'], 'Missing profile history')
        self.url.assert_not_called()
        self.refresh.assert_not_called()
        self.install.assert_not_called()

    def test_primary_lock_blocks_secondary_signing(self):
        self.url.return_value = 'second-phone-old'
        with r.exclusive(self.primary / 'lock'):
            self.assertEqual(self.main('--secondary')[0], 1)
        status = json.loads((self.secondary / 'status.json').read_text())
        self.assertIn('Another Pelican operation', status['result'])
        self.refresh.assert_not_called()
        self.install.assert_not_called()

        self.url.side_effect = ['second-phone-old', 'second-phone-old', 'second-phone-new']
        self.assertEqual(self.main('--secondary')[0], 0)
        self.assert_renewed(self.secondary, r.SECONDARY_APP)

    def test_secondary_lock_blocks_its_own_operation_only(self):
        self.url.side_effect = ['first-phone-old', 'first-phone-old', 'first-phone-new']
        with r.exclusive(self.secondary / 'lock'):
            with self.assertRaisesRegex(RuntimeError, 'Another Pelican operation'):
                self.main('--secondary')
            self.assertEqual(self.main()[0], 0)
        self.assert_renewed(self.primary, r.APP)
        self.assertFalse((self.secondary / 'status.json').exists())

    def test_secondary_retries_pending_build_while_primary_lock_is_held(self):
        self.url.side_effect = ['second-phone-old'] * 4 + ['second-phone-new']
        self.install.side_effect = [RuntimeError('install failed'), 'second-phone-new']
        self.assertEqual(self.main('--secondary')[0], 1)
        pending = json.loads((self.secondary / 'pending.json').read_text())
        self.assertEqual(pending['app'], str(self.apps[r.SECONDARY_APP]))
        self.assertEqual(pending['url'], self.records[r.SECONDARY_APP]['url'])
        self.assertFalse((self.primary / 'pending.json').exists())

        with r.exclusive(self.primary / 'lock'):
            self.assertEqual(self.main('--secondary')[0], 0)
        self.refresh.assert_called_once()
        retry = mock.call('second-phone', self.apps[r.SECONDARY_APP], r.SECONDARY_APP)
        self.assertEqual(self.install.call_args_list, [retry, retry])
        self.assert_renewed(self.secondary, r.SECONDARY_APP)

    def test_primary_renews_with_no_secondary_enrollment(self):
        self.apps[r.SECONDARY_APP].rmdir()
        (self.secondary / 'installed.json').unlink()
        self.secondary.rmdir()
        self.url.side_effect = ['first-phone-old', 'first-phone-old', 'first-phone-new']
        self.assertEqual(self.main()[0], 0)
        self.assert_renewed(self.primary, r.APP)
        self.assertEqual(self.main('--secondary', '--status'), (0, 'No checks yet\n'))
        self.assertFalse(self.secondary.exists())


if __name__ == '__main__':
    unittest.main()
