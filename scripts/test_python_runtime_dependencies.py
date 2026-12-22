"""Offline dependency/ABI audits; fixtures never install into the host Python."""
import copy
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import platform
import struct
import subprocess
import sys
import tempfile
import tarfile
import unittest
from unittest import mock
import zipfile

SCRIPT = Path(__file__).with_name("check_python_runtime_dependencies.py")
spec = importlib.util.spec_from_file_location("dependency_audit", SCRIPT) if SCRIPT.exists() else None
audit = importlib.util.module_from_spec(spec) if spec else None
if spec:
    spec.loader.exec_module(audit)


class DependencyAuditTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(audit, "independent dependency audit is missing")
        self.temp = tempfile.TemporaryDirectory(prefix="python-dependency-test-", dir=os.environ.get("WEBHTV_RUNTIME_TEST_TMP"))
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def wheel(self, name="pywasm", version="1.0", requirements=(), tag="py3-none-any", python=">=3.10", native=None):
        stem = name.replace("-", "_") + "-" + version
        filename = stem + "-" + tag + ".whl"
        prefix = stem + ".dist-info/"
        metadata = "Metadata-Version: 2.2\nName: " + name + "\nVersion: " + version + "\nRequires-Python: " + python + "\n"
        metadata += "".join("Requires-Dist: " + r + "\n" for r in requirements)
        with zipfile.ZipFile(self.root / filename, "w") as wheel:
            wheel.writestr(prefix + "METADATA", metadata)
            wheel.writestr(prefix + "WHEEL", "Wheel-Version: 1.0\nTag: " + tag + "\n")
            wheel.writestr(name.replace("-", "_") + "/__init__.py", "")
            if native:
                wheel.writestr(*native)
        data = (self.root / filename).read_bytes()
        return dict(name=name, version=version, filename=filename, size=len(data), sha256=hashlib.sha256(data).hexdigest(),
                    url="https://files.pythonhosted.org/packages/test/" + filename,
                    evidenceUrl="https://pypi.org/pypi/" + name + "/" + version + "/json",
                    requiresDist=list(requirements), requiresPython=python)

    def sdist(self, files=None, requirements=("numpy",)):
        files = files or {"pywasm/__init__.py": b"import numpy\n", "pywasm/engine.py": b"VALUE = 42\n", "LICENSE": b"license text\n"}
        filename = "pywasm-1.0.8.tar.gz"
        path = self.root / filename
        with tarfile.open(path, "w:gz") as archive:
            for name, data in files.items():
                entry = tarfile.TarInfo("pywasm-1.0.8/" + name)
                entry.size = len(data)
                archive.addfile(entry, io.BytesIO(data))
            metadata = ("Metadata-Version: 2.1\nName: pywasm\nVersion: 1.0.8\nRequires-Python: >=3.6\n").encode()
            entry = tarfile.TarInfo("pywasm-1.0.8/PKG-INFO")
            entry.size = len(metadata)
            archive.addfile(entry, io.BytesIO(metadata))
        data = path.read_bytes()
        source_files = {name: hashlib.sha256(contents).hexdigest() for name, contents in files.items()}
        return dict(name="pywasm", version="1.0.8", filename=filename, size=len(data),
                    sha256=hashlib.sha256(data).hexdigest(),
                    url="https://files.pythonhosted.org/packages/test/" + filename,
                    evidenceUrl="https://pypi.org/pypi/pywasm/1.0.8/json",
                    packaging="sdist-pure", sourceFiles=source_files,
                    requiresDist=list(requirements), requiresPython=">=3.6")

    def lock(self, *packages, platform="linux-x64"):
        return dict(schemaVersion=1, platform=platform, python=dict(version="3.14.10"), packages=list(packages))

    def issues(self, lock, **kwargs):
        return audit.audit_wheels(lock, [self.root], required_packages=(), **kwargs)["issues"]

    def codes(self, issues):
        return {issue["code"] for issue in issues}

    def test_real_wheel_metadata_not_empty_registry_dependencies_drives_closure(self):
        package = self.wheel(requirements=["numpy>=2"])
        package["requiresDist"] = [None]
        issues = self.issues(self.lock(package))
        self.assertIn("dependency-missing", self.codes(issues))
        self.assertIn("lock-metadata-mismatch", self.codes(issues))
        self.assertTrue(any(i.get("dependency") == "numpy" for i in issues))

    def test_marker_and_version_constraints_use_target_not_host(self):
        package = self.wheel(requirements=["colorama>=0.4; sys_platform == 'win32'", "numpy>=2; python_version >= '3.14'", "pytest; extra == 'test'"])
        numpy = self.wheel("numpy", "1.9")
        linux = self.issues(self.lock(package, numpy))
        windows = self.issues(self.lock(package, numpy, platform="windows-x64"))
        self.assertIn("dependency-version", self.codes(linux))
        self.assertFalse(any(i.get("dependency") == "colorama" for i in linux))
        self.assertTrue(any(i.get("dependency") == "colorama" for i in windows))
        self.assertFalse(any(i.get("dependency") == "pytest" for i in windows))

    def test_requested_dependency_extras_reach_fixed_point(self):
        package = self.wheel(requirements=["engine[fast]>=1"])
        engine = self.wheel("engine", requirements=["numpy>=2; extra == 'fast'"])
        issues = self.issues(self.lock(package, engine))
        self.assertTrue(any(i.get("dependency") == "numpy" for i in issues))

    def test_matching_closure_passes_and_python_constraint_fails(self):
        packages = [self.wheel(requirements=["numpy>=2"]), self.wheel("numpy", "2.1")]
        self.assertEqual(self.issues(self.lock(*packages)), [])
        package = self.wheel("too-new", python=">=3.15")
        self.assertIn("python-incompatible", self.codes(self.issues(self.lock(package))))

    def test_sdist_pure_hashes_declared_source_files_and_closes_numpy_dependency(self):
        pywasm = self.sdist()
        numpy = self.wheel("numpy", "2.1")
        self.assertEqual(self.issues(self.lock(pywasm, numpy)), [])

        path = self.root / pywasm["filename"]
        with tarfile.open(path, "w:gz") as archive:
            for name, data in {"pywasm/__init__.py": b"tampered\n", "pywasm/engine.py": b"VALUE = 42\n", "LICENSE": b"license text\n"}.items():
                entry = tarfile.TarInfo("pywasm-1.0.8/" + name)
                entry.size = len(data)
                archive.addfile(entry, io.BytesIO(data))
        data = path.read_bytes()
        pywasm.update(size=len(data), sha256=hashlib.sha256(data).hexdigest())
        self.assertIn("sdist-source-hash", self.codes(self.issues(self.lock(pywasm, numpy))))

    def test_archive_and_expanded_caps_allow_the_256_mib_bundle_contract(self):
        self.assertEqual(audit.ARCHIVE_CAP, 64 * 1024 * 1024)
        self.assertEqual(audit.EXPANDED_CAP, 256 * 1024 * 1024)

    def test_sdist_pure_rejects_unexpected_sources_and_unsafe_inventory(self):
        pywasm = self.sdist()
        numpy = self.wheel("numpy", "2.1")
        path = self.root / pywasm["filename"]
        with tarfile.open(path, "w:gz") as archive:
            for name, data in {"pywasm/__init__.py": b"import numpy\n", "pywasm/engine.py": b"VALUE = 42\n", "pywasm/extra.py": b"extra\n", "LICENSE": b"license text\n"}.items():
                entry = tarfile.TarInfo("pywasm-1.0.8/" + name)
                entry.size = len(data)
                archive.addfile(entry, io.BytesIO(data))
        data = path.read_bytes()
        pywasm.update(size=len(data), sha256=hashlib.sha256(data).hexdigest())
        self.assertIn("wheel-invalid", self.codes(self.issues(self.lock(pywasm, numpy))))
        unsafe = self.sdist()
        unsafe["sourceFiles"]["pywasm/../escape.py"] = "0" * 64
        self.assertIn("wheel-invalid", self.codes(self.issues(self.lock(unsafe, numpy))))
        unsafe = self.sdist()
        unsafe["packaging"] = "wheel"
        self.assertIn("wheel-invalid", self.codes(self.issues(self.lock(unsafe, numpy))))

    def test_hash_and_wheel_abi_mismatches_fail_closed(self):
        package = self.wheel()
        bad = copy.deepcopy(package)
        bad["sha256"] = "0" * 64
        self.assertIn("artifact-hash", self.codes(self.issues(self.lock(bad))))
        linux = self.wheel(tag="cp314-cp314-win_amd64")
        self.assertIn("wheel-incompatible", self.codes(self.issues(self.lock(linux))))
        older_abi = self.wheel(tag="cp310-abi3-manylinux_2_28_x86_64")
        self.assertEqual(self.issues(self.lock(older_abi)), [])

    def test_native_arch_and_glibc_baseline_are_checked(self):
        wrong = self.wheel(native=("pywasm/native.so", b"not an ELF"))
        self.assertIn("native-abi", self.codes(self.issues(self.lock(wrong))))
        elf = bytearray(64)
        elf[:7] = b"\x7fELF\x02\x01\x01"
        struct.pack_into("<H", elf, 18, 62)
        new_glibc = self.wheel(native=("pywasm/native.so", bytes(elf) + b"GLIBC_2.36\x00"))
        self.assertIn("native-abi", self.codes(self.issues(self.lock(new_glibc))))

    def test_windows_native_pe_machine_is_checked(self):
        pe = bytearray(160)
        pe[:2] = b"MZ"
        struct.pack_into("<I", pe, 60, 64)
        pe[64:68] = b"PE\x00\x00"
        struct.pack_into("<H", pe, 68, 0x8664)
        package = self.wheel(tag="cp314-cp314-win_amd64", native=("pywasm/native.pyd", bytes(pe)))
        self.assertEqual(self.issues(self.lock(package, platform="windows-x64")), [])
        struct.pack_into("<H", pe, 68, 0xAA64)
        package = self.wheel(tag="cp314-cp314-win_amd64", native=("pywasm/native.pyd", bytes(pe)))
        self.assertIn("native-abi", self.codes(self.issues(self.lock(package, platform="windows-x64"))))

    def test_release_snapshot_must_match_actual_locked_artifact(self):
        package = self.wheel()
        evidence = self.root / "evidence"
        evidence.mkdir()
        path = evidence / "pywasm-1.0.json"
        snapshot = dict(info=dict(name="pywasm", version="1.0", requires_dist=[]), urls=[dict(filename=package["filename"], url=package["url"], size=package["size"], digests=dict(sha256=package["sha256"]))])
        path.write_text(json.dumps(snapshot))
        self.assertEqual(self.issues(self.lock(package), release_metadata_dir=evidence), [])
        snapshot["urls"][0]["digests"]["sha256"] = "0" * 64
        path.write_text(json.dumps(snapshot))
        self.assertIn("release-evidence-mismatch", self.codes(self.issues(self.lock(package), release_metadata_dir=evidence)))

    def test_absent_selected_packages_and_cross_platform_drift_are_reported(self):
        linux = self.lock(self.wheel("requests", "2.0"))
        windows = self.lock(self.wheel("requests", "2.1"), platform="windows-x64")
        result = audit.audit_wheels(linux, [self.root])
        self.assertEqual(sorted(i["package"] for i in result["issues"] if i["code"] == "selected-package-missing"), ["cryptography", "pywasm"])
        self.assertIn("platform-lock-drift", self.codes(audit.compare_locks([linux, windows])))

    def test_actual_import_rejects_resolvable_but_broken_native_module(self):
        venv = self.root / "venv"
        subprocess.run([sys.executable, "-I", "-B", "-m", "venv", "--without-pip", str(venv)], check=True, capture_output=True, timeout=30)
        python = venv / ("Scripts/python.exe" if sys.platform == "win32" else "bin/python")
        site = subprocess.check_output([str(python), "-I", "-B", "-c", "import sysconfig;print(sysconfig.get_path('purelib'))"], text=True).strip()
        (Path(site) / "broken_native.py").write_text("raise ImportError('fixture ABI mismatch')\n")
        found = subprocess.check_output([str(python), "-I", "-B", "-c", "import importlib.util;print(importlib.util.find_spec('broken_native') is not None)"], text=True).strip()
        self.assertEqual(found, "True")
        result = audit.probe_runtime(python, ["broken_native", "json"], self.root)
        self.assertFalse(result["ok"])
        self.assertFalse(result["imports"]["broken_native"]["ok"])
        self.assertIn("fixture ABI mismatch", result["imports"]["broken_native"]["error"])
        self.assertTrue(result["imports"]["json"]["ok"])

    def test_probe_runs_isolated_and_reports_missing_metadata(self):
        result = audit.probe_runtime(sys.executable, ["json"], self.root, expected_packages={"webhtv-missing-fixture": "1.0"})
        self.assertFalse(result["ok"])
        self.assertTrue(result["isolated"])
        self.assertTrue(result["dontWriteBytecode"])
        self.assertIn("webhtv-missing-fixture", result["packageErrors"])

    def test_duplicate_metadata_identity_and_pure_wheel_native_payload_are_rejected(self):
        package = self.wheel()
        path = self.root / package["filename"]
        with zipfile.ZipFile(path) as wheel:
            entries = {entry.filename: wheel.read(entry) for entry in wheel.infolist()}
        metadata = next(name for name in entries if name.endswith("/METADATA"))
        entries[metadata] += b"Name: another-package\n"
        with zipfile.ZipFile(path, "w") as wheel:
            for name, data in entries.items():
                wheel.writestr(name, data)
        package.update(size=path.stat().st_size, sha256=hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertIn("wheel-invalid", self.codes(self.issues(self.lock(package))))
        elf = bytearray(64)
        elf[:7] = b"\x7fELF\x02\x01\x01"
        struct.pack_into("<H", elf, 18, 62)
        package = self.wheel(native=("pywasm/native.so", elf))
        self.assertIn("native-abi", self.codes(self.issues(self.lock(package))))

    def test_probe_compares_installed_metadata_not_only_distribution_version(self):
        venv = self.root / "metadata-venv"
        subprocess.run([sys.executable, "-I", "-B", "-m", "venv", "--without-pip", str(venv)], check=True, capture_output=True, timeout=30)
        python = venv / ("Scripts/python.exe" if sys.platform == "win32" else "bin/python")
        site = subprocess.check_output([str(python), "-I", "-B", "-c", "import sysconfig;print(sysconfig.get_path('purelib'))"], text=True).strip()
        dist = Path(site) / "fixture-1.0.dist-info"
        dist.mkdir()
        (dist / "METADATA").write_text("Metadata-Version: 2.2\nName: fixture\nVersion: 1.0\nRequires-Dist: missing-native>=2\nRequires-Python: >=3.10\n")
        result = audit.probe_runtime(python, ["json"], self.root, expected_packages={"fixture": "1.0"}, expected_metadata={"fixture": dict(requiresDist=[], requiresPython=">=3.10")})
        self.assertFalse(result["ok"])
        self.assertIn("fixture", result["packageErrors"])

    def test_malformed_lock_shape_is_reported_as_json_not_traceback(self):
        lockfile = self.root / "malformed.json"
        lockfile.write_text(json.dumps(dict(schemaVersion=1, platform="linux-x64", python=[], packages=[])))
        result = subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), "--lock-file", str(lockfile)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 1)
        report = json.loads(result.stdout)
        self.assertEqual(report["issues"][0]["code"], "audit-input-invalid")

    def test_malformed_release_snapshot_is_a_reported_failure(self):
        package = self.wheel()
        evidence = self.root / "evidence"
        evidence.mkdir()
        (evidence / "pywasm-1.0.json").write_text(json.dumps(dict(info=[], urls=[])))
        self.assertIn("release-evidence-mismatch", self.codes(self.issues(self.lock(package), release_metadata_dir=evidence)))

    def test_direct_url_and_unknown_target_marker_are_not_silently_accepted(self):
        package = self.wheel(requirements=["remote @ https://example.invalid/package.whl", "kernel-package; platform_release >= '6'"])
        issues = self.issues(self.lock(package))
        self.assertIn("dependency-direct-url", self.codes(issues))
        self.assertIn("target-marker-unverified", self.codes(issues))

    def test_probe_rejects_module_origin_outside_runtime_root(self):
        result = audit.probe_runtime(sys.executable, ["json"], self.root, runtime_root=self.root)
        self.assertFalse(result["ok"])
        self.assertIn("outside runtime root", result["imports"]["json"]["error"])

    def run_identity_audit(self, probe, lock_platform="linux-x64", host_platform="linux", host_machine="x86_64", host_bits=64):
        packages = [self.wheel("cryptography"), self.wheel()]
        lockfile = self.root / "identity-lock.json"
        lockfile.write_text(json.dumps(self.lock(*packages, platform=lock_platform)))
        evidence = self.root / "identity-evidence"
        evidence.mkdir(exist_ok=True)
        for package in packages:
            snapshot = dict(info=dict(name=package["name"], version=package["version"]), urls=[dict(filename=package["filename"], url=package["url"], size=package["size"], digests=dict(sha256=package["sha256"]))])
            (evidence / (package["name"] + "-" + package["version"] + ".json")).write_text(json.dumps(snapshot))
        output = io.StringIO()
        real_calcsize = struct.calcsize
        with mock.patch.object(audit.sys, "platform", host_platform), mock.patch.object(platform, "machine", return_value=host_machine), mock.patch.object(audit.struct, "calcsize", side_effect=lambda fmt: host_bits // 8 if fmt == "P" else real_calcsize(fmt)), mock.patch.object(audit, "probe_runtime", return_value=copy.deepcopy(probe)) as native_probe, contextlib.redirect_stdout(output):
            code = audit.main(["--lock-file", str(lockfile), "--wheel-dir", str(self.root), "--release-metadata-dir", str(evidence), "--python", sys.executable, "--runtime-root", str(self.root), "--scratch-dir", str(self.root)])
        return code, json.loads(output.getvalue()), native_probe.call_count

    def test_real_probe_reports_interpreter_implementation_and_architecture(self):
        result = audit.probe_runtime(sys.executable, ["json"], self.root)
        self.assertEqual(result.get("implementation"), sys.implementation.name)
        self.assertEqual(result.get("machine"), platform.machine())
        self.assertEqual(result.get("pointerBits"), struct.calcsize("P") * 8)
        self.assertEqual(result.get("platform"), sys.platform)

    def test_non_x64_or_32_bit_hosts_do_not_run_native_probes(self):
        probe = dict(ok=True, pythonVersion="3.14.10", implementation="cpython", platform="linux", machine="x86_64", pointerBits=64)
        for host_platform, machine, bits, lock_platform in [("linux", "aarch64", 64, "linux-x64"), ("linux", "arm64", 64, "linux-x64"), ("linux", "i686", 64, "linux-x64"), ("linux", "x86_64", 32, "linux-x64"), ("win32", "ARM64", 64, "windows-x64"), ("win32", "AMD64", 32, "windows-x64"), ("darwin", "x86_64", 64, "linux-x64")]:
            with self.subTest(host_platform=host_platform, machine=machine, bits=bits):
                code, report, calls = self.run_identity_audit(probe, lock_platform, host_platform, machine, bits)
                self.assertEqual(code, 1)
                self.assertFalse(report["ok"])
                self.assertIn("native-imports-unverified", self.codes(report["platforms"][0]["issues"]))
                self.assertEqual(calls, 0)

    def test_main_rejects_probe_identity_mismatch_despite_matching_python_version(self):
        valid = dict(ok=True, pythonVersion="3.14.10", implementation="cpython", platform="linux", machine="x86_64", pointerBits=64)
        mutations = [dict(implementation="pypy"), dict(machine="aarch64"), dict(machine="arm64"), dict(machine="i686"), dict(pointerBits=32), dict(pointerBits="64"), dict(platform="win32")]
        mutations += [{key: None} for key in ("implementation", "machine", "pointerBits", "platform")]
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                code, report, calls = self.run_identity_audit(dict(valid, **mutation))
                self.assertEqual(calls, 1)
                self.assertEqual(code, 1)
                self.assertFalse(report["ok"])
                result = report["platforms"][0]
                self.assertFalse(result["ok"])
                self.assertFalse(result["nativeProbe"]["ok"])
                self.assertIn("native-import-failed", self.codes(result["issues"]))

    def test_main_accepts_matching_cpython_x64_linux_and_windows_identities(self):
        for host_platform, machine, lock_platform in [("linux", "x86_64", "linux-x64"), ("linux", "AMD64", "linux-x64"), ("win32", "AMD64", "windows-x64"), ("win32", "x86_64", "windows-x64")]:
            with self.subTest(host_platform=host_platform, machine=machine):
                probe = dict(ok=True, pythonVersion="3.14.10", implementation="cpython", platform=host_platform, machine=machine, pointerBits=64)
                code, report, calls = self.run_identity_audit(probe, lock_platform, host_platform, machine)
                self.assertEqual(calls, 1)
                self.assertEqual(code, 0, report)
                self.assertTrue(report["ok"])
                self.assertTrue(report["platforms"][0]["nativeProbe"]["ok"])


    def test_cli_emits_actionable_json_without_mutating_locks(self):
        package = self.wheel()
        lockfile = self.root / "lock.json"
        lockfile.write_text(json.dumps(self.lock(package)))
        before = lockfile.read_bytes()
        result = subprocess.run([sys.executable, "-I", "-B", str(SCRIPT), "--lock-file", str(lockfile), "--wheel-dir", str(self.root)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 1, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report["ok"])
        self.assertFalse(report["packagingVerified"])
        self.assertEqual(report["platforms"][0]["platform"], "linux-x64")
        self.assertTrue(any(i["code"] == "native-imports-unverified" for i in report["platforms"][0]["issues"]))
        self.assertEqual(lockfile.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
