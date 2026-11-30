"""Controlled tests for the pinned MDK SDK preparation scripts and CMake pin.

All fixtures are synthesised locally under .local/mdk-sdk-evidence; no live
network endpoint is required. The timeout test uses a loopback socket that
accepts a connection and never answers.
"""
import glob
import hashlib
import io
import json
import os
import pathlib
import shutil
import socket
import subprocess
import tarfile
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
PS_SCRIPT = ROOT / 'scripts/prepare_mdk_sdk.ps1'
SH_SCRIPT = ROOT / 'scripts/prepare_mdk_sdk.sh'
LOCK = ROOT / 'scripts/mdk-sdk.lock.json'
WINDOWS_CMAKE = ROOT / 'apps/desktop-flutter/windows/mdk_sdk_config.cmake'
LINUX_CMAKE = ROOT / 'apps/desktop-flutter/linux/mdk_sdk_config.cmake'
SCRATCH = ROOT / '.local/mdk-sdk-evidence'
SCRATCH.mkdir(parents=True, exist_ok=True)

def _probe(command, expect):
    """Return the executable only when it really runs (WSL stubs answer nothing)."""
    if not command:
        return None
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, encoding='utf-8', errors='replace', timeout=60)
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0 or expect not in (result.stdout or ''):
        return None
    return command[0]


def _find_bash():
    candidate = shutil.which('bash')
    return _probe([candidate, '-c', 'echo mdk-ok'], 'mdk-ok') if candidate else None


def _find_cmake():
    for name in ('cmake', 'cmake3'):
        candidate = shutil.which(name)
        if candidate:
            return candidate
    if os.name == 'nt':
        pattern = (r'C:\Program Files*\Microsoft Visual Studio\*\*\Common7\IDE'
                   r'\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe')
        for candidate in sorted(glob.glob(pattern)):
            return candidate
    return None


PWSH = shutil.which('pwsh')
BASH = _find_bash()
CMAKE = _find_cmake()

SDK_VERSION = '0.39.0'
MARKER_RELATIVE = 'lib/cmake/FindMDK.cmake'


def build_fixture_archive(path, version=SDK_VERSION, marker=True):
    """Create an archive shaped like the official SDK release."""
    major, minor, micro = version.split('.')
    payload = {
        'mdk-sdk/README.md': '# fixture\n',
        'mdk-sdk/include/mdk/c/global.h': (
            '#pragma once\n'
            '#define MDK_MAJOR {0}\n'
            '#define MDK_MINOR {1}\n'
            '#define MDK_MICRO {2}\n'.format(major, minor, micro)
        ),
        'mdk-sdk/bin/x64/mdk.dll': 'fixture dll',
        'mdk-sdk/bin/x64/ffmpeg-9.dll': 'fixture ffmpeg',
        'mdk-sdk/lib/amd64/libmdk.so.0': 'fixture so',
    }
    if marker:
        payload['mdk-sdk/' + MARKER_RELATIVE] = '# fixture FindMDK\n'
    with tarfile.open(path, 'w:xz') as archive:
        for name, content in payload.items():
            data = content.encode('utf-8')
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mtime = 0
            archive.addfile(info, io.BytesIO(data))
    return path


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(65536), b''):
            digest.update(chunk)
    return digest.hexdigest()


class Fixture(object):
    """Lock file plus a source tree holding fixture archives."""

    STAGED_NAMES = {
        'windows-x64': 'mdk-sdk-windows-x64.7z',
        'linux-x64': 'mdk-sdk-linux-x64.tar.xz',
    }

    def __init__(self, root, corrupt_pin=False, platforms=('windows-x64', 'linux-x64')):
        self.root = pathlib.Path(root)
        self.source = self.root / 'source'
        self.source.mkdir(parents=True, exist_ok=True)
        self.cache = self.root / 'cache'
        self.lock = json.loads(LOCK.read_text(encoding='utf-8'))
        self.lock['platforms'] = {}
        for platform in platforms:
            staged = self.STAGED_NAMES[platform]
            archive = build_fixture_archive(self.source / staged)
            digest = 'f' * 64 if corrupt_pin else sha256_of(archive)
            self.lock['platforms'][platform] = {
                'asset': staged,
                'stagedName': staged,
                'url': 'https://fixtures.invalid/' + staged,
                'sha256': digest,
                'size': archive.stat().st_size,
                'archiveFormat': 'tar.xz',
            }
        self.lock_path = self.root / 'lock.json'
        self.lock_path.write_text(json.dumps(self.lock, indent=2), encoding='utf-8')

    def source_url(self):
        return self.source.resolve().as_uri()

    def staged_name(self, platform='windows-x64'):
        return self.lock['platforms'][platform]['stagedName']

    def archive_path(self, platform='windows-x64'):
        return self.cache / self.staged_name(platform)

    def sdk_dir(self, platform='windows-x64'):
        return self.cache / 'extracted' / platform

    def pin_sha(self, platform='windows-x64'):
        return self.lock['platforms'][platform]['sha256']


def run_ps(fixture, *args, **kwargs):
    expect_success = kwargs.pop('expect_success', True)
    command = [
        PWSH, '-NoProfile', '-File', str(PS_SCRIPT),
        '-LockFile', str(fixture.lock_path),
        '-CacheDir', str(fixture.cache),
        '-SourceBaseUrl', fixture.source_url(),
        '-RetryDelaySeconds', '0',
    ]
    command.extend(args)
    return _run(command, expect_success)


def run_sh(fixture, *args, **kwargs):
    expect_success = kwargs.pop('expect_success', True)
    command = [
        BASH, str(SH_SCRIPT),
        '--lock-file', str(fixture.lock_path),
        '--cache-dir', str(fixture.cache),
        '--source-base-url', fixture.source_url(),
        '--retry-delay-seconds', '0',
    ]
    command.extend(args)
    return _run(command, expect_success)


def _run(command, expect_success):
    result = subprocess.run(
        command, cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding='utf-8', errors='replace', timeout=300,
    )
    if expect_success and result.returncode != 0:
        raise AssertionError(
            'command failed ({0}): {1}\n{2}'.format(result.returncode, ' '.join(command), result.stdout)
        )
    if not expect_success and result.returncode == 0:
        raise AssertionError(
            'command unexpectedly succeeded: {0}\n{1}'.format(' '.join(command), result.stdout)
        )
    return result


class LockFileTests(unittest.TestCase):
    def setUp(self):
        self.lock = json.loads(LOCK.read_text(encoding='utf-8'))

    def test_pin_records_official_immutable_release(self):
        self.assertEqual(self.lock['sdk']['version'], SDK_VERSION)
        release = self.lock['sdk']['releaseUrl']
        self.assertTrue(release.startswith('https://github.com/wang-bin/mdk-sdk/releases/tag/v'))
        for platform in ('windows-x64', 'linux-x64'):
            entry = self.lock['platforms'][platform]
            self.assertEqual(len(entry['sha256']), 64)
            self.assertEqual(entry['sha256'], entry['sha256'].lower())
            self.assertGreater(entry['size'], 1024 * 1024)
            expected_prefix = (
                'https://github.com/wang-bin/mdk-sdk/releases/download/'
                + self.lock['sdk']['tag'] + '/'
            )
            self.assertTrue(entry['url'].startswith(expected_prefix), entry['url'])
            self.assertEqual(entry['url'].rsplit('/', 1)[1], entry['asset'])

    def test_windows_archive_is_staged_under_the_name_fvp_requests(self):
        # fvp 0.40.0 appends mdk-sdk-windows-x64.7z on Windows x64; the release
        # asset carries a toolchain suffix, so the staged name must differ.
        entry = self.lock['platforms']['windows-x64']
        self.assertEqual(entry['stagedName'], 'mdk-sdk-windows-x64.7z')
        self.assertNotEqual(entry['stagedName'], entry['asset'])

    def test_linux_archive_name_matches_fvp_expectation(self):
        entry = self.lock['platforms']['linux-x64']
        self.assertEqual(entry['stagedName'], 'mdk-sdk-linux-x64.tar.xz')
        self.assertEqual(entry['stagedName'], entry['asset'])

    def test_pin_is_not_a_nightly_url(self):
        text = LOCK.read_text(encoding='utf-8')
        self.assertNotIn('nightly', text)
        self.assertNotIn('sourceforge', text)


@unittest.skipIf(PWSH is None, 'PowerShell 7 is not available on this host')
class PowerShellPreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=str(SCRATCH))
        self.addCleanup(self.temp.cleanup)

    def new_fixture(self, **kwargs):
        return Fixture(self.temp.name, **kwargs)

    def test_prepares_cache_and_is_idempotent(self):
        fixture = self.new_fixture()
        first = run_ps(fixture, '-Platform', 'windows-x64')
        self.assertIn('mdk-sdk', first.stdout)
        self.assertTrue(fixture.archive_path().is_file())
        self.assertEqual(sha256_of(fixture.archive_path()), fixture.pin_sha())
        self.assertTrue((fixture.sdk_dir() / MARKER_RELATIVE).is_file())
        stamp = fixture.sdk_dir() / '.mdk-sdk-archive.sha256'
        self.assertEqual(stamp.read_text(encoding='ascii').strip(), fixture.pin_sha())
        manifest = json.loads(
            (fixture.cache / 'manifest-windows-x64.json').read_text(encoding='utf-8')
        )
        self.assertEqual(manifest['version'], SDK_VERSION)
        self.assertEqual(manifest['sha256'], fixture.pin_sha())
        self.assertEqual(manifest['platform'], 'windows-x64')
        self.assertGreaterEqual(len(manifest['runtime']), 2)
        source_archive = fixture.source / fixture.staged_name()
        source_mtime = source_archive.stat().st_mtime_ns
        cached_mtime = fixture.archive_path().stat().st_mtime_ns

        second = run_ps(fixture, '-Platform', 'windows-x64')
        self.assertIn('mdk-sdk', second.stdout)
        self.assertEqual(fixture.archive_path().stat().st_mtime_ns, cached_mtime)
        self.assertEqual(source_archive.stat().st_mtime_ns, source_mtime)
        self.assertEqual(sha256_of(fixture.archive_path()), fixture.pin_sha())

    def test_rejects_checksum_mismatch_and_leaves_no_cache(self):
        fixture = self.new_fixture(corrupt_pin=True)
        result = run_ps(fixture, '-Platform', 'windows-x64', expect_success=False)
        self.assertIn('SHA-256 mismatch', result.stdout)
        self.assertFalse(fixture.archive_path().exists())
        self.assertFalse(pathlib.Path(str(fixture.archive_path()) + '.part').exists())
        self.assertFalse(fixture.sdk_dir().exists())

    def test_failed_download_keeps_the_last_good_cache(self):
        fixture = self.new_fixture()
        run_ps(fixture, '-Platform', 'windows-x64')
        marker = fixture.sdk_dir() / MARKER_RELATIVE
        self.assertTrue(marker.is_file())
        pin = fixture.pin_sha()
        with open(fixture.archive_path(), 'r+b') as handle:
            handle.seek(64)
            handle.write(b'\x00\x01\x02')
        shutil.rmtree(fixture.source)
        result = run_ps(fixture, '-Platform', 'windows-x64', '-Retries', '2', expect_success=False)
        self.assertIn('Failed to download', result.stdout)
        self.assertFalse(pathlib.Path(str(fixture.archive_path()) + '.part').exists())
        self.assertFalse(fixture.archive_path().exists())
        self.assertTrue(marker.is_file())
        stamp = fixture.sdk_dir() / '.mdk-sdk-archive.sha256'
        self.assertEqual(stamp.read_text(encoding='ascii').strip(), pin)

    def test_validate_only_rejects_missing_and_corrupt_cache(self):
        fixture = self.new_fixture()
        run_ps(fixture, '-Platform', 'windows-x64', '-ValidateOnly', expect_success=False)
        run_ps(fixture, '-Platform', 'windows-x64')
        run_ps(fixture, '-Platform', 'windows-x64', '-ValidateOnly')
        with open(fixture.archive_path(), 'r+b') as handle:
            handle.seek(200)
            handle.write(b'\xff\xff')
        result = run_ps(fixture, '-Platform', 'windows-x64', '-ValidateOnly', expect_success=False)
        self.assertIn('not usable', result.stdout)

    def test_recovery_replaces_broken_extraction_atomically(self):
        fixture = self.new_fixture()
        run_ps(fixture, '-Platform', 'windows-x64')
        marker = fixture.sdk_dir() / MARKER_RELATIVE
        marker.unlink()
        run_ps(fixture, '-Platform', 'windows-x64')
        self.assertTrue(marker.is_file())
        leftovers = [
            item.name for item in (fixture.cache / 'extracted').iterdir()
            if item.name.startswith('.tmp-') or '.bak-' in item.name
        ]
        self.assertEqual(leftovers, [])

    def test_offline_refuses_to_download(self):
        fixture = self.new_fixture()
        result = run_ps(fixture, '-Platform', 'windows-x64', '-Offline', expect_success=False)
        self.assertIn('Offline', result.stdout)
        self.assertFalse(fixture.archive_path().exists())

    def test_version_mismatch_in_archive_is_rejected(self):
        fixture = self.new_fixture()
        wrong = build_fixture_archive(fixture.source / 'wrong.tar.xz', version='0.38.0')
        staged = fixture.archive_path()
        staged.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(str(wrong), str(staged))
        fixture.lock['platforms']['windows-x64']['sha256'] = sha256_of(staged)
        fixture.lock['platforms']['windows-x64']['size'] = staged.stat().st_size
        fixture.lock_path.write_text(json.dumps(fixture.lock, indent=2), encoding='utf-8')
        result = run_ps(fixture, '-Platform', 'windows-x64', expect_success=False)
        self.assertIn('0.38.0', result.stdout)

    def test_stalled_download_times_out(self):
        fixture = self.new_fixture()
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(('127.0.0.1', 0))
        listener.listen(4)
        port = listener.getsockname()[1]
        stop = threading.Event()

        def serve():
            connections = []
            while not stop.is_set():
                try:
                    listener.settimeout(0.2)
                    connection, _ = listener.accept()
                except (socket.timeout, OSError):
                    continue
                connections.append(connection)
            for connection in connections:
                connection.close()

        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        self.addCleanup(stop.set)
        self.addCleanup(listener.close)
        started = time.time()
        result = subprocess.run(
            [
                PWSH, '-NoProfile', '-File', str(PS_SCRIPT),
                '-LockFile', str(fixture.lock_path),
                '-CacheDir', str(fixture.cache),
                '-SourceBaseUrl', 'http://127.0.0.1:{0}'.format(port),
                '-Retries', '1',
                '-TimeoutSeconds', '2',
                '-RetryDelaySeconds', '0',
                '-Platform', 'windows-x64',
            ],
            cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding='utf-8', errors='replace', timeout=120,
        )
        elapsed = time.time() - started
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertLess(elapsed, 60, 'stalled download was not bounded: {0}s'.format(elapsed))
        self.assertIn('Failed to download', result.stdout)
        self.assertFalse(fixture.archive_path().exists())


@unittest.skipIf(BASH is None, 'bash is not available on this host')
class LinuxPreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=str(SCRATCH))
        self.addCleanup(self.temp.cleanup)
        self.fixture = Fixture(self.temp.name)

    def test_script_parses(self):
        result = subprocess.run(
            [BASH, '-n', str(SH_SCRIPT)], stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, encoding='utf-8', errors='replace', timeout=120,
        )
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_prepares_cache_and_is_idempotent(self):
        run_sh(self.fixture, '--platform', 'linux-x64')
        archive = self.fixture.archive_path('linux-x64')
        self.assertTrue(archive.is_file())
        self.assertEqual(sha256_of(archive), self.fixture.pin_sha('linux-x64'))
        sdk_dir = self.fixture.sdk_dir('linux-x64')
        self.assertTrue((sdk_dir / MARKER_RELATIVE).is_file())
        manifest = json.loads(
            (self.fixture.cache / 'manifest-linux-x64.json').read_text(encoding='utf-8')
        )
        self.assertEqual(manifest['platform'], 'linux-x64')
        self.assertEqual(manifest['version'], SDK_VERSION)
        stat_before = archive.stat().st_mtime_ns
        run_sh(self.fixture, '--platform', 'linux-x64')
        self.assertEqual(archive.stat().st_mtime_ns, stat_before)
        run_sh(self.fixture, '--platform', 'linux-x64', '--validate-only')

    def test_rejects_checksum_mismatch(self):
        fixture = Fixture(self.temp.name, corrupt_pin=True)
        result = run_sh(fixture, '--platform', 'linux-x64', expect_success=False)
        self.assertIn('SHA-256 mismatch', result.stdout)
        self.assertFalse(fixture.archive_path('linux-x64').exists())
        self.assertFalse(fixture.sdk_dir('linux-x64').exists())

    def test_offline_refuses_to_download(self):
        result = run_sh(self.fixture, '--platform', 'linux-x64', '--offline', expect_success=False)
        self.assertIn('offline', result.stdout)
        self.assertFalse(self.fixture.archive_path('linux-x64').exists())

    def test_failed_download_keeps_the_last_good_cache(self):
        run_sh(self.fixture, '--platform', 'linux-x64')
        archive = self.fixture.archive_path('linux-x64')
        with open(archive, 'r+b') as handle:
            handle.seek(64)
            handle.write(b'\x00\x01\x02')
        shutil.rmtree(self.fixture.source)
        result = run_sh(self.fixture, '--platform', 'linux-x64', '--retries', '2', expect_success=False)
        self.assertIn('Failed to download', result.stdout)
        self.assertFalse(
            pathlib.Path(str(self.fixture.archive_path('linux-x64')) + '.part').exists()
        )
        self.assertTrue((self.fixture.sdk_dir('linux-x64') / MARKER_RELATIVE).is_file())


@unittest.skipIf(CMAKE is None, 'cmake is not available on this host')
class CMakePinTests(unittest.TestCase):
    """The pin must be wired into the build, not only into the scripts."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=str(SCRATCH))
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        self.fixture = Fixture(self.root)
        self.project = self.root / 'probe'
        self.project.mkdir()
        probe_cmake = '\n'.join([
            'cmake_minimum_required(VERSION 3.19)',
            'project(mdk_pin_probe NONE)',
            'include("${PROBE_CONFIG}")',
            'message(STATUS "PROBE_URL=${FVP_DEPS_URL}")',
            'message(STATUS "PROBE_SHA=${FVP_DEPS_SHA256}")',
            'message(STATUS "PROBE_VERSION=${WEBHTV_MDK_SDK_VERSION}")',
            'file(DOWNLOAD "${FVP_DEPS_URL}/${WEBHTV_MDK_SDK_ARCHIVE_NAME}"',
            '  "${CMAKE_BINARY_DIR}/staged.bin" STATUS download_status)',
            'list(GET download_status 0 download_code)',
            'if(NOT download_code EQUAL 0)',
            '  message(FATAL_ERROR "download failed: ${download_status}")',
            'endif()',
            'file(SHA256 "${CMAKE_BINARY_DIR}/staged.bin" staged_sha)',
            'message(STATUS "PROBE_STAGED_SHA=${staged_sha}")',
            '',
        ])
        (self.project / 'CMakeLists.txt').write_text(probe_cmake, encoding='utf-8')

    def prepare(self, config):
        command = [CMAKE, '-S', str(self.project), '-B', str(self.root / 'build')]
        if os.name == 'nt':
            command.extend(['-A', 'x64'])
        command.extend([
            '-DPROBE_CONFIG=' + str(config),
            '-DWEBHTV_MDK_SDK_CACHE_DIR=' + str(self.fixture.cache),
            '-DWEBHTV_MDK_SDK_LOCK_FILE=' + str(self.fixture.lock_path),
        ])
        return command

    def configure(self, command, expect_success=True):
        result = subprocess.run(
            command, cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding='utf-8', errors='replace', timeout=300,
        )
        if expect_success and result.returncode != 0:
            raise AssertionError('configure failed:\n' + result.stdout)
        if not expect_success and result.returncode == 0:
            raise AssertionError('configure unexpectedly succeeded:\n' + result.stdout)
        return result

    def test_windows_config_pins_the_prepared_cache(self):
        if PWSH is None:
            self.skipTest('PowerShell is needed to prepare the fixture cache')
        run_ps(self.fixture, '-Platform', 'windows-x64')
        result = self.configure(self.prepare(WINDOWS_CMAKE))
        self.assertIn('PROBE_SHA=' + self.fixture.pin_sha(), result.stdout)
        self.assertIn('PROBE_VERSION=' + SDK_VERSION, result.stdout)
        self.assertIn('PROBE_STAGED_SHA=' + self.fixture.pin_sha(), result.stdout)

    def test_linux_config_pins_the_prepared_cache(self):
        if BASH is None:
            self.skipTest('bash is needed to prepare the fixture cache')
        run_sh(self.fixture, '--platform', 'linux-x64')
        result = self.configure(self.prepare(LINUX_CMAKE))
        self.assertIn('PROBE_SHA=' + self.fixture.pin_sha('linux-x64'), result.stdout)
        self.assertIn('PROBE_STAGED_SHA=' + self.fixture.pin_sha('linux-x64'), result.stdout)

    def test_missing_cache_fails_instead_of_downloading_a_nightly(self):
        result = self.configure(self.prepare(WINDOWS_CMAKE), expect_success=False)
        self.assertIn('is not prepared', result.stdout)
        self.assertIn('prepare_mdk_sdk', result.stdout)

    def test_conflicting_pin_variable_is_rejected(self):
        if PWSH is None:
            self.skipTest('PowerShell is needed to prepare the fixture cache')
        run_ps(self.fixture, '-Platform', 'windows-x64')
        command = self.prepare(WINDOWS_CMAKE)
        command.append('-DFVP_DEPS_SHA256=' + 'a' * 64)
        result = self.configure(command, expect_success=False)
        self.assertIn('FVP_DEPS_SHA256', result.stdout)
        self.assertIn('bypasses the MDK SDK pin', result.stdout)

    def test_corrupt_archive_is_rejected(self):
        if PWSH is None:
            self.skipTest('PowerShell is needed to prepare the fixture cache')
        run_ps(self.fixture, '-Platform', 'windows-x64')
        with open(self.fixture.archive_path(), 'r+b') as handle:
            handle.seek(32)
            handle.write(b'\xff\x00')
        result = self.configure(self.prepare(WINDOWS_CMAKE), expect_success=False)
        self.assertIn('does not match the pin', result.stdout)


class BuildWiringTests(unittest.TestCase):
    def test_project_cmakelists_include_the_pin_before_plugins(self):
        for platform in ('windows', 'linux'):
            text = (ROOT / 'apps/desktop-flutter' / platform / 'CMakeLists.txt').read_text(encoding='utf-8')
            include_index = text.index('include(mdk_sdk_config.cmake)')
            plugins_index = text.index('include(flutter/generated_plugins.cmake)')
            self.assertLess(include_index, plugins_index, platform)
        self.assertTrue(WINDOWS_CMAKE.is_file())
        self.assertTrue(LINUX_CMAKE.is_file())

    def test_config_files_do_not_patch_the_pub_cache(self):
        for config in (WINDOWS_CMAKE, LINUX_CMAKE):
            text = config.read_text(encoding='utf-8')
            self.assertNotIn('pub_cache', text)
            self.assertNotIn('.pub-cache', text)
            self.assertIn('FVP_DEPS_URL', text)
            self.assertIn('FVP_DEPS_SHA256', text)
            self.assertIn('string(JSON', text)

    def test_every_native_workflow_job_prepares_the_pinned_mdk_sdk(self):
        cases = (
            ('desktop-ci.yml', '  build-windows:\n', '  build-linux:\n',
             'prepare_mdk_sdk.ps1', 'flutter build windows'),
            ('desktop-ci.yml', '  build-linux:\n', '  e2e-linux-trial:\n',
             'bash scripts/prepare_mdk_sdk.sh', 'flutter build linux --release'),
            ('desktop-ci.yml', '  e2e-linux-trial:\n', None,
             'bash scripts/prepare_mdk_sdk.sh', 'flutter build linux --debug'),
            ('desktop-release.yml', '  build-windows:\n', '  build-linux:\n',
             'prepare_mdk_sdk.ps1', 'flutter build windows'),
            ('desktop-release.yml', '  build-linux:\n', None,
             'bash scripts/prepare_mdk_sdk.sh', 'flutter build linux --release'),
        )
        for workflow, start, end, prepare, build in cases:
            with self.subTest(workflow=workflow, job=start.strip()):
                text = (ROOT / '.github/workflows' / workflow).read_text(encoding='utf-8')
                begin = text.index(start)
                finish = text.index(end, begin + len(start)) if end else len(text)
                job = text[begin:finish]
                self.assertIn(prepare, job, 'job must stage the locked SDK')
                self.assertLess(job.index(prepare), job.index(build))

    def test_native_job_cache_tracks_the_sdk_pin_and_prepared_archive(self):
        for workflow in ('desktop-ci.yml', 'desktop-release.yml'):
            with self.subTest(workflow=workflow):
                text = (ROOT / '.github/workflows' / workflow).read_text(encoding='utf-8')
                self.assertIn('.local/mdk-sdk', text)
                self.assertIn('scripts/mdk-sdk.lock.json', text)
                self.assertIn('scripts/prepare_mdk_sdk.ps1', text)
                self.assertIn('scripts/prepare_mdk_sdk.sh', text)
    def test_bash_lock_reader_accepts_a_single_json_key(self):
        text = SH_SCRIPT.read_text(encoding='utf-8')
        helper = text.split('lock_get() {', 1)[1].split('\n}', 1)[0]
        self.assertIn('python3 - "$LOCK_FILE" "$1"', helper)
        self.assertNotIn('\"$2\"', helper)
    def test_powershell_resolves_native_tools_without_windows_suffixes(self):
        script = PS_SCRIPT.read_text(encoding='utf-8')
        for tool in ('curl', 'tar'):
            with self.subTest(tool=tool):
                self.assertNotIn('& ' + tool + '.exe', script)
                self.assertIn('Get-Command ' + tool + ' -CommandType Application', script)

    def test_prepare_scripts_cover_both_hosts(self):
        self.assertTrue(PS_SCRIPT.is_file())
        self.assertTrue(SH_SCRIPT.is_file())
        for script, markers in (
            (PS_SCRIPT, ('ValidateOnly', 'max-time', 'mdk-sdk.lock.json')),
            (SH_SCRIPT, ('validate-only', 'max-time', 'mdk-sdk.lock.json')),
        ):
            text = script.read_text(encoding='utf-8')
            for marker in markers:
                self.assertIn(marker, text, script.name)


if __name__ == '__main__':
    unittest.main()