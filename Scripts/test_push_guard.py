"""Integration tests for the pre-push guard against local repositories."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[1]


SCANNER = ROOT / '.git/tools/gitleaks'


@unittest.skipUnless(SCANNER.is_file() or shutil.which('gitleaks'), 'gitleaks is required')
class PushGuardTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.repo = self.base / 'repo'
        self.remote = self.base / 'remote.git'
        self.run_git('init', '--bare', str(self.remote), cwd=self.base)
        self.run_git('init', '-b', 'master', str(self.repo), cwd=self.base)
        self.git('config', 'user.name', 'Test User')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('remote', 'add', 'origin', str(self.remote))
        self.write('.gitignore', 'journal/\nLocal.xcconfig\n')
        self.write('README.md', 'safe\n')
        self.commit('initial')
        self.git('push', '-u', 'origin', 'master')
        for name in ('.githooks/pre-push', 'Scripts/push_guard.py'):
            target = self.repo / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, target)
        self.git('config', 'core.hooksPath', '.githooks')

    def run_git(self, *args, cwd, check=True, env=None):
        if env is None and SCANNER.is_file():
            env = dict(os.environ, PATH=str(SCANNER.parent) + os.pathsep + os.environ['PATH'])
        result = subprocess.run(['git', *args], cwd=cwd, env=env,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if check and result.returncode:
            self.fail('git command failed: ' + ' '.join(args[:2]))
        return result

    def git(self, *args, check=True, env=None):
        return self.run_git(*args, cwd=self.repo, check=check, env=env)

    def write(self, name, content):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    def commit(self, message, force=None):
        self.git('add', '-A')
        if force:
            self.git('add', '-f', force)
        self.git('commit', '-m', message)

    def push(self, *args, allowed):
        result = self.git('push', 'origin', *args, check=False)
        self.assertEqual(result.returncode == 0, allowed, 'unexpected push result')

    def test_safe_push(self):
        self.write('safe.txt', 'safe\n')
        self.commit('safe')
        self.push('master', allowed=True)

    def test_deleted_private_file_in_history(self):
        name = 'journal/sessions/notes.md'
        self.write(name, 'private\n')
        self.commit('private', force=name)
        (self.repo / name).unlink()
        self.commit('remove private')
        self.push('master', allowed=False)

    def test_deleted_secret_in_history(self):
        self.write('secret.txt', 'gh' + 'p_' + uuid.uuid4().hex + 'abcd\n')
        self.commit('add credential')
        (self.repo / 'secret.txt').unlink()
        self.commit('remove credential')
        self.push('master', allowed=False)

    def test_secret_in_commit_message(self):
        self.write('safe.txt', 'safe\n')
        self.commit('gh' + 'p_' + uuid.uuid4().hex + 'abcd')
        self.push('master', allowed=False)

    def test_secret_in_annotated_tag(self):
        self.git('tag', '-a', 'v2', '-m', 'gh' + 'p_' + uuid.uuid4().hex + 'abcd')
        self.push('v2', allowed=False)

    def test_private_config(self):
        name = 'Config/Local.xcconfig'
        self.write(name, 'local setting\n')
        self.commit('local config', force=name)
        self.push('master', allowed=False)

    def test_nested_test_result(self):
        name = 'Artifacts/Reader.xcresult/Data/screenshot.png'
        self.write(name, 'private screenshot')
        self.commit('test results', force=name)
        self.push('master', allowed=False)

    def test_annotated_tag(self):
        self.git('tag', '-a', 'v1', '-m', 'release')
        self.push('v1', allowed=True)

    def test_new_branch_private_file(self):
        self.git('checkout', '-b', 'new-branch')
        name = 'journal/sessions/notes.md'
        self.write(name, 'private\n')
        self.commit('private', force=name)
        self.push('new-branch', allowed=False)

    def test_missing_scanner_fails_closed(self):
        self.write('safe.txt', 'safe\n')
        self.commit('safe')
        # Keep standard utilities available but hide any scanner installed elsewhere.
        bindir = self.base / 'bin'
        bindir.mkdir()
        for name in ('git', 'python3', 'sh', 'env'):
            executable = shutil.which(name)
            if executable:
                (bindir / name).symlink_to(executable)
        env = dict(os.environ, PATH=str(bindir))
        result = self.git('push', 'origin', 'master', check=False, env=env)
        self.assertNotEqual(result.returncode, 0)


if __name__ == '__main__':
    unittest.main()
