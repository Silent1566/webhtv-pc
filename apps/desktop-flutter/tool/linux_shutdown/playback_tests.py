#!/usr/bin/env python3
"""Independent shutdown regressions; never launches Flutter or the app.

Pure Python: python3 -B apps/desktop-flutter/tool/linux_shutdown/playback_tests.py -v
Optional GTK: source .local/linux-build/environment.sh  # if needed for headers
  MDK_SHUTDOWN_NATIVE_TESTS=1 python3 -B apps/desktop-flutter/tool/linux_shutdown/playback_tests.py -v
Native runtime uses host libraries, a private Xvfb, and no session bus.
"""
import os
from pathlib import Path
import resource
import select
import shlex
import shutil
import signal
import subprocess
import tempfile
import unittest

from playback_run import accepted


EXPECTED = {
    False: ["mounted", "closing"],
    True: ["mounted", "played-0", "close-cancelled", "seeked-0",
           "disposed-0", "played-1", "seeked-1", "disposed-1", "closing"],
}


class AcceptanceTests(unittest.TestCase):
    def test_nominal_complete_stages(self):
        for playback, stages in EXPECTED.items():
            with self.subTest(playback=playback):
                self.assertTrue(accepted(0, stages[:], playback))
                self.assertTrue(accepted(0, stages[:], playback, timed_out=False))

    def test_every_incomplete_prefix_is_rejected(self):
        for playback, stages in EXPECTED.items():
            for end in range(len(stages)):
                with self.subTest(playback=playback, end=end):
                    self.assertFalse(accepted(0, stages[:end], playback))

    def test_each_missing_stage_is_rejected(self):
        for playback, stages in EXPECTED.items():
            for index in range(len(stages)):
                with self.subTest(playback=playback, index=index):
                    self.assertFalse(accepted(0, stages[:index] + stages[index + 1:], playback))

    def test_extra_and_duplicate_stages_are_rejected(self):
        for playback, stages in EXPECTED.items():
            for index in range(len(stages) + 1):
                for extra in ("unexpected", *stages):
                    with self.subTest(playback=playback, index=index, extra=extra):
                        self.assertFalse(accepted(0, stages[:index] + [extra] + stages[index:], playback))

    def test_reordered_stages_are_rejected(self):
        for playback, stages in EXPECTED.items():
            for index in range(len(stages) - 1):
                reordered = stages[:]
                reordered[index:index + 2] = reversed(reordered[index:index + 2])
                with self.subTest(playback=playback, index=index):
                    self.assertFalse(accepted(0, reordered, playback))

    def test_wrong_mode_is_rejected(self):
        for playback, stages in EXPECTED.items():
            with self.subTest(playback=playback):
                self.assertFalse(accepted(0, stages, not playback))

    def test_nonzero_signal_and_unfinished_exit_are_rejected(self):
        for playback, stages in EXPECTED.items():
            for returncode in (1, 124, 128 + signal.SIGTERM, -signal.SIGTERM,
                               -signal.SIGKILL, -signal.SIGSEGV, -signal.SIGABRT, None):
                for end in range(len(stages) + 1):
                    with self.subTest(playback=playback, returncode=returncode, end=end):
                        self.assertFalse(accepted(returncode, stages[:end], playback))

    def test_timeout_is_rejected_even_with_successful_exit(self):
        for playback, stages in EXPECTED.items():
            for end in range(len(stages) + 1):
                with self.subTest(playback=playback, end=end):
                    self.assertFalse(accepted(0, stages[:end], playback, timed_out=True))


@unittest.skipUnless(os.environ.get("MDK_SHUTDOWN_NATIVE_TESTS") == "1",
                     "optional GTK tests: set MDK_SHUTDOWN_NATIVE_TESTS=1")
class NativeShutdownTests(unittest.TestCase):
    def test_production_header_with_real_gtk_lifecycle(self):
        for tool in ("c++", "pkg-config"):
            if shutil.which(tool) is None:
                self.skipTest(f"native prerequisite not installed: {tool}")
        xvfb_path = shutil.which("Xvfb", path="/usr/bin:/bin")
        if xvfb_path is None:
            self.skipTest("native prerequisite not installed: host Xvfb")
        metadata = subprocess.run(["pkg-config", "--cflags", "--libs", "gtk+-3.0"],
                                  capture_output=True, text=True, timeout=10)
        if metadata.returncode != 0:
            self.skipTest("native prerequisite not installed: GTK 3 development metadata")
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        with tempfile.TemporaryDirectory(prefix="mdk-log-test-") as directory:
            root = Path(directory)
            binary = root / "mdk-log-test"
            source = Path(__file__).with_name("mdk_log_shutdown_test.cc").resolve()
            build = subprocess.run(["c++", "-std=c++17", "-Wall", "-Wextra", "-Werror",
                                    str(source), "-o", str(binary), *shlex.split(metadata.stdout)],
                                   capture_output=True, text=True, timeout=60)
            self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
            for name in ("home", "runtime", "tmp", "config", "data", "cache"):
                (root / name).mkdir(mode=0o700)
            env = {"PATH": "/usr/bin:/bin", "LANG": "C.UTF-8",
                   "HOME": str(root / "home"), "TMPDIR": str(root / "tmp"),
                   "XDG_RUNTIME_DIR": str(root / "runtime"),
                   "XDG_CONFIG_HOME": str(root / "config"),
                   "XDG_DATA_HOME": str(root / "data"),
                   "XDG_CACHE_HOME": str(root / "cache"),
                   "DBUS_SESSION_BUS_ADDRESS": "unix:path=" + str(root / "no-bus"),
                   "NO_AT_BRIDGE": "1", "GIO_USE_VFS": "local",
                   "GTK_IM_MODULE": "gtk-im-context-simple", "GDK_BACKEND": "x11"}
            readfd, writefd = os.pipe()
            xvfb = None
            try:
                try:
                    xvfb = subprocess.Popen([xvfb_path, "-displayfd", str(writefd),
                                             "-screen", "0", "800x600x24", "-nolisten", "tcp"],
                                            env=env, pass_fds=(writefd,),
                                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                finally:
                    os.close(writefd)
                self.assertTrue(select.select([readfd], [], [], 10)[0], "Xvfb startup timed out")
                display = os.read(readfd, 64).decode().strip()
                self.assertTrue(display.isdigit(), "Xvfb did not announce a display")
                env["DISPLAY"] = ":" + display
                result = subprocess.run([str(binary)], env=env, cwd=root,
                                        capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                print(result.stdout, end="")
            finally:
                os.close(readfd)
                if xvfb is not None:
                    xvfb.terminate()
                    try:
                        xvfb.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        xvfb.kill()
                        xvfb.wait(timeout=5)


if __name__ == "__main__":
    unittest.main()
