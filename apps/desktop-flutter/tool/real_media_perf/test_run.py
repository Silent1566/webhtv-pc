import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).parent))
spec = importlib.util.spec_from_file_location('perf_run', Path(__file__).with_name('run.py'))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='perf-launch-test-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / ('long-checkout-' * 9)
        self.app = self.root / 'apps/desktop-flutter'
        self.private = self.root / 'evidence/private/probe'
        self.binary = self.app / 'build/linux/x64/profile/bundle/webhtv_pc'
        self.generated = [self.app / 'linux/flutter' / name for name in
                          ('generated_plugin_registrant.cc', 'generated_plugin_registrant.h', 'generated_plugins.cmake')]
        for path in [self.binary, self.binary.parent / 'lib/libapp.so', *self.generated]:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'fixture')
        for key, value in dict(ROOT=self.root, APP=self.app, PRIVATE=self.private,
                               EVIDENCE=self.root / 'evidence', BINARY=self.binary,
                               GENERATED=self.generated).items():
            patcher = mock.patch.object(m, key, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        patcher = mock.patch.object(m, 'source_hashes', return_value={})
        patcher.start()
        self.addCleanup(patcher.stop)

    def build_capture(self, cache):
        environment = self.root / '.local/linux-build/environment.sh'
        environment.parent.mkdir(parents=True)
        environment.write_text('export PUB_CACHE=/tmp/from-build-environment\n')
        fake = self.root / '.tools/flutter/bin/flutter'
        fake.parent.mkdir(parents=True)
        capture = self.root / 'capture.json'
        fake.write_text('#!' + sys.executable + '\nimport json, os, sys\n'
                        'with open(os.environ["CAPTURE"], "w") as f:\n'
                        '    json.dump({"cache": os.environ.get("PUB_CACHE"), "args": sys.argv[1:]}, f)\n'
                        'sys.exit(7)\n')
        fake.chmod(0o700)
        home = str(self.root / 'user home')
        env = dict(os.environ, HOME=home, CAPTURE=str(capture))
        env.pop('PUB_CACHE', None)
        if cache is not None:
            env['PUB_CACHE'] = cache
        with mock.patch.dict(os.environ, env, clear=True):
            with self.assertRaisesRegex(RuntimeError, 'build failed'):
                m.build()
        self.assertFalse((self.private / 'current-build.json').exists())
        self.assertTrue(all(p.read_bytes() == b'fixture' for p in self.generated))
        data = json.loads(capture.read_text())
        self.assertEqual(data['args'], ['build', 'linux', '--profile', '--no-pub', '--target', 'tool/real_media_perf/probe.dart'])
        return data['cache'], home

    def test_build_preserves_caller_cache_with_shell_characters(self):
        cache = str(self.root / 'cache with spaces;$(touch INJECTED)"\'')
        actual, _ = self.build_capture(cache)
        self.assertEqual(actual, cache)
        self.assertFalse((self.app / 'INJECTED').exists())

    def test_build_preserves_explicit_empty_cache(self):
        actual, _ = self.build_capture('')
        self.assertEqual(actual, '')

    def test_build_defaults_cache_to_current_home(self):
        actual, home = self.build_capture(None)
        self.assertEqual(actual, home + '/.pub-cache')

    def prepare_run(self):
        source = self.root / 'evidence/private/snapshot/config/webhtv-pc/settings.json'
        source.parent.mkdir(parents=True)
        source.write_text('{}')
        build = self.private / 'builds/fixture'
        build.mkdir(parents=True)
        manifest = build / 'source-hashes.json'
        manifest.write_text('{}')
        (self.private / 'current-build.json').write_text(json.dumps(dict(
            build='fixture', binary_sha256=m.sha(self.binary),
            app_so_sha256=m.sha(self.binary.parent / 'lib/libapp.so'),
            source_manifest_sha256=m.sha(manifest))))

    def exercise_run(self, *, bus_mode='ready', app_mode='success'):
        self.prepare_run()
        real_popen = subprocess.Popen
        real_temporary_directory = tempfile.TemporaryDirectory
        socket_directories = []
        processes = []
        sockets = []
        launch_order = []

        def socket_directory(*args, **kwargs):
            directory = real_temporary_directory(*args, **kwargs)
            socket_directories.append(directory)
            return directory

        def launch(command, **kwargs):
            kind = command[0]
            launch_order.append(kind)
            if kind == 'dbus-daemon':
                config = Path(next(c.split('=', 1)[1] for c in command if c.startswith('--config-file=')))
                address = ET.parse(config).findtext('listen')
                self.assertEqual(kwargs['env']['DBUS_SESSION_BUS_ADDRESS'], address)
                socket_path = Path(address.removeprefix('unix:path='))
                sockets.append(socket_path)
                if bus_mode == 'failed':
                    code = 'raise SystemExit(23)'
                elif bus_mode == 'timeout':
                    code = 'import time; time.sleep(60)'
                else:
                    code = ('import os,socket,sys,time\n'
                            's=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen()\n'
                            'print("unix:path="+sys.argv[1]+",guid=0123456789abcdef", flush=True)\n'
                            'time.sleep(60)\n')
                command = [sys.executable, '-c', code, str(socket_path)]
                process = real_popen(command, **kwargs)
                if bus_mode == 'failed':
                    process.wait(timeout=5)
            elif kind == 'Xvfb':
                self.assertTrue(sockets[0].is_socket(), 'session bus must be ready before Xvfb')
                self.assertLess(len(os.fsencode(sockets[0])), 108)
                self.assertEqual(stat.S_IMODE(sockets[0].parent.stat().st_mode), 0o700)
                fd = command[command.index('-displayfd') + 1]
                process = real_popen([sys.executable, '-c',
                    'import os,sys,time; os.write(int(sys.argv[1]), b"99\\n"); time.sleep(60)', fd], **kwargs)
            else:
                self.assertEqual(kind, str(self.binary))
                self.assertEqual(kwargs['env']['DBUS_SESSION_BUS_ADDRESS'], 'unix:path=' + str(sockets[0]))
                self.assertTrue(sockets[0].exists())
                if app_mode == 'launch_failure':
                    raise OSError('synthetic app launch failed')
                code = 'import time; time.sleep(60)' if app_mode == 'timeout' else 'pass'
                process = real_popen([sys.executable, '-c', code], **kwargs)
                if app_mode != 'timeout':
                    process.wait(timeout=5)
            processes.append(process)
            return process

        try:
            with mock.patch.object(m.subprocess, 'Popen', side_effect=launch), mock.patch.object(
                    m.tempfile, 'TemporaryDirectory', side_effect=socket_directory):
                if bus_mode == 'timeout':
                    with mock.patch('select.select', return_value=([], [], [])):
                        with self.assertRaisesRegex(RuntimeError, 'D-Bus.*timed out'):
                            m.run('test')
                elif bus_mode == 'failed':
                    with self.assertRaisesRegex(RuntimeError, 'D-Bus.*(failed|exited)'):
                        m.run('test')
                elif app_mode == 'launch_failure':
                    with self.assertRaisesRegex(OSError, 'synthetic app launch failed'):
                        m.run('test')
                elif app_mode == 'timeout':
                    with mock.patch.object(m.time, 'monotonic', side_effect=[0, 601, 602]):
                        self.assertEqual(m.run('test'), 124)
                else:
                    self.assertEqual(m.run('test'), 0)
            if bus_mode != 'ready':
                self.assertEqual(launch_order, ['dbus-daemon'])
            self.assertTrue(sockets)
            self.assertTrue(all(not path.parent.exists() for path in sockets))
            self.assertTrue(all(process.poll() is not None for process in processes))
        finally:
            for process in processes:
                m.stop(process)

    def test_long_checkout_uses_short_private_socket_and_cleans_success(self):
        self.exercise_run()

    def test_app_launch_failure_cleans_bus_and_socket(self):
        self.exercise_run(app_mode='launch_failure')

    def test_app_timeout_cleans_bus_and_socket(self):
        self.exercise_run(app_mode='timeout')

    def test_early_bus_exit_fails_before_launch_and_cleans_socket(self):
        self.exercise_run(bus_mode='failed')

    def test_bus_startup_timeout_cleans_socket(self):
        self.exercise_run(bus_mode='timeout')


if __name__ == '__main__':
    unittest.main()
