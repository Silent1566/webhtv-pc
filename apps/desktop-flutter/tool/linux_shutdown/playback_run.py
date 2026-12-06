#!/usr/bin/env python3
"""Run the local-only Linux profile shutdown probe in an isolated session."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import resource
import select
import signal
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[4]
DEFAULT_FIXTURE = ROOT / 'packages/test-fixtures/media/sample.mp4'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def accepted(returncode, stages, playback, timed_out=False):
    expected = ['mounted']
    if playback:
        expected += ['played-0', 'close-cancelled', 'seeked-0', 'disposed-0',
                     'played-1', 'seeked-1', 'disposed-1']
    expected += ['closing']
    return not timed_out and returncode == 0 and stages == expected


def stop(process):
    if process is not None and process.poll() is None:
        os.killpg(process.pid, signal.SIGTERM)
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait(timeout=5)


def run(bundle, destination, playback, library_dir=None):
    binary = bundle.resolve(strict=True) / 'webhtv_pc'
    hashes = {name: digest(binary.parent / name) for name in
              ('webhtv_pc', 'lib/libapp.so', 'lib/libfvp.so', 'lib/libflutter_linux_gtk.so')}
    fixture_hash = digest(DEFAULT_FIXTURE) if playback else None
    destination.mkdir(mode=0o700, parents=True, exist_ok=False)
    for name in ('home', 'config', 'data', 'cache', 'state', 'runtime', 'tmp'):
        (destination / name).mkdir(mode=0o700)
    env = {'PATH': '/usr/bin:/bin', 'LANG': 'C.UTF-8',
           'HOME': str(destination / 'home'),
           'XDG_CONFIG_HOME': str(destination / 'config'),
           'XDG_DATA_HOME': str(destination / 'data'),
           'XDG_CACHE_HOME': str(destination / 'cache'),
           'XDG_STATE_HOME': str(destination / 'state'),
           'XDG_RUNTIME_DIR': str(destination / 'runtime'),
           'TMPDIR': str(destination / 'tmp'),
           'LIBGL_ALWAYS_SOFTWARE': '1', 'GDK_SCALE': '1', 'GDK_DPI_SCALE': '1',
           'NO_AT_BRIDGE': '1', 'MDK_SHUTDOWN_OPT_IN': '1',
           'MDK_SHUTDOWN_RESULT': str(destination / 'stages.json')}
    if playback:
        env['MDK_SHUTDOWN_FIXTURE'] = str(DEFAULT_FIXTURE)
    if library_dir is not None:
        env['LD_LIBRARY_PATH'] = str(library_dir.resolve(strict=True))
    bus = xvfb = app = None
    timed_out = False
    try:
        with tempfile.TemporaryDirectory(prefix='mdk-exit-', dir='/tmp') as sockets, \
                (destination / 'bus.log').open('w') as buslog, \
                (destination / 'xvfb.log').open('w') as xvlog, \
                (destination / 'runtime.log').open('w') as runtime:
            address = 'unix:path=' + sockets + '/bus'
            config = destination / 'bus.conf'
            config.write_text('<busconfig><type>session</type><listen>' + address +
                              '</listen><auth>EXTERNAL</auth><policy context="default">'
                              '<allow own="*"/><allow send_destination="*"/>'
                              '<allow receive_sender="*"/></policy></busconfig>')
            env['DBUS_SESSION_BUS_ADDRESS'] = address
            bus = subprocess.Popen(['dbus-daemon', '--nofork', '--print-address=1',
                                    '--config-file=' + str(config)], env=env,
                                   stdout=subprocess.PIPE, stderr=buslog,
                                   start_new_session=True)
            if not select.select([bus.stdout], [], [], 10)[0]:
                raise RuntimeError('isolated D-Bus startup timed out')
            announced = os.read(bus.stdout.fileno(), 4096).decode().strip()
            if bus.poll() is not None or announced.split(',', 1)[0] != address:
                raise RuntimeError('isolated D-Bus startup failed')
            readfd, writefd = os.pipe()
            try:
                xvfb = subprocess.Popen(['Xvfb', '-displayfd', str(writefd),
                                         '-screen', '0', '1280x800x24', '-nolisten',
                                         'tcp', '-noreset'], env=env,
                                        pass_fds=(writefd,), stdout=xvlog,
                                        stderr=xvlog, start_new_session=True)
            finally:
                os.close(writefd)
            try:
                if not select.select([readfd], [], [], 10)[0]:
                    raise RuntimeError('isolated Xvfb startup timed out')
                display = os.read(readfd, 64).decode().strip()
            finally:
                os.close(readfd)
            if not display.isdigit() or xvfb.poll() is not None:
                raise RuntimeError('isolated Xvfb startup failed')
            env['DISPLAY'] = ':' + display
            app = subprocess.Popen([str(binary), '--enable-software-rendering'],
                                   cwd=binary.parent, env=env, stdout=runtime,
                                   stderr=runtime, start_new_session=True)
            try:
                app.wait(timeout=60)
            except subprocess.TimeoutExpired:
                timed_out = True
                stop(app)
    finally:
        for process in (app, xvfb, bus):
            stop(process)
        if bus is not None and bus.stdout is not None:
            bus.stdout.close()
    stages_file = destination / 'stages.json'
    stages = json.loads(stages_file.read_text()).get('stages', []) if stages_file.exists() else []
    result = {'returncode': app.returncode, 'timed_out': timed_out,
              'mode': 'playback' if playback else 'idle', 'stages': stages,
              'sha256': hashes, 'fixture_sha256': fixture_hash,
              'passed': accepted(app.returncode, stages, playback, timed_out)}
    (destination / 'result.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({k: result[k] for k in ('mode', 'returncode', 'timed_out', 'stages', 'passed')}))
    return 0 if result['passed'] else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--opt-in', action='store_true')
    parser.add_argument('--bundle', type=Path, required=True)
    parser.add_argument('--output-dir', type=Path, required=True)
    parser.add_argument('--mode', choices=('idle', 'playback'), required=True)
    parser.add_argument('--library-dir', type=Path)
    args = parser.parse_args()
    if not args.opt_in:
        parser.error('--opt-in required')
    os.umask(0o077)
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    return run(args.bundle, args.output_dir.resolve(), args.mode == 'playback', args.library_dir)


if __name__ == '__main__':
    raise SystemExit(main())
