#!/usr/bin/env python3
"""Offline Python dependency gate; never downloads, installs, or changes a bundle.

Usage: python3 -I -B scripts/check_python_runtime_dependencies.py \
  --wheel-dir /path/to/read-only/wheels [--release-metadata-dir /path/to/snapshots] \
  [--python /path/to/isolated/python --runtime-root /path/to/runtime]

Requires the build host's existing packaging library (or pip's vendored copy).
Supply saved PyPI version JSON as <normalized-name>-<version>.json. Snapshot
matching is not authentication of its origin. Actual wheel METADATA, not the
registry's requires_dist field, determines the closure. Missing evidence and
foreign-platform imports are failures, not permission to change the locks.
A successful audit does not build or certify a distributable bundle.
"""
import argparse
import contextlib
import email.parser
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import stat
import struct
import subprocess
import sys
import tempfile
import tarfile
import zipfile

try:
    from packaging.requirements import Requirement
    from packaging.specifiers import SpecifierSet
    from packaging.tags import parse_tag
    from packaging.utils import canonicalize_name, parse_wheel_filename
    from packaging.version import Version
except ImportError:
    from pip._vendor.packaging.requirements import Requirement
    from pip._vendor.packaging.specifiers import SpecifierSet
    from pip._vendor.packaging.tags import parse_tag
    from pip._vendor.packaging.utils import canonicalize_name, parse_wheel_filename
    from pip._vendor.packaging.version import Version

ROOT = Path(__file__).resolve().parents[1]
SELECTED = ("cryptography", "pywasm")
PROBES = ("requests", "Crypto.Cipher.AES", "lxml.etree", "bs4",
          "cryptography.hazmat.bindings._rust", "pywasm", "numpy")
ARCHIVE_CAP = 64 * 1024 * 1024
EXPANDED_CAP = 256 * 1024 * 1024
JSON_CAP = 4 * 1024 * 1024
FILE_CAP = 10000


def read_json(path):
    if not 0 < path.stat().st_size <= JSON_CAP:
        raise ValueError("JSON size is outside audit limits")
    def pairs(items):
        result = {}
        for key, value in items:
            if key in result:
                raise ValueError("Duplicate JSON key: " + key)
            result[key] = value
        return result
    value = json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=pairs)
    if not isinstance(value, dict):
        raise ValueError("Expected a JSON object")
    return value


def package_map(lock):
    if (type(lock.get("schemaVersion")) is not int or lock["schemaVersion"] != 1
            or lock.get("platform") not in ("linux-x64", "windows-x64")):
        raise ValueError("Unsupported lock schema/platform")
    if not isinstance(lock.get("python"), dict):
        raise ValueError("Expected a locked Python object")
    version = lock["python"].get("version", "")
    if not isinstance(version, str) or not re.fullmatch(r"3\.\d+\.\d+", version):
        raise ValueError("Expected a CPython 3 full version")
    if not isinstance(lock.get("packages"), list):
        raise ValueError("Expected locked packages")
    result = {}
    for package in lock["packages"]:
        if not isinstance(package, dict) or not isinstance(package.get("name"), str):
            raise ValueError("Invalid locked package")
        name = canonicalize_name(package["name"])
        if not name or name in result or not isinstance(package.get("version"), str):
            raise ValueError("Duplicate/invalid locked package")
        Version(package["version"])
        result[name] = package
    return result


def target_environment(lock):
    windows = lock["platform"] == "windows-x64"
    version = lock["python"]["version"]
    return dict(implementation_name="cpython", implementation_version=version,
                os_name="nt" if windows else "posix", platform_machine="AMD64" if windows else "x86_64",
                platform_release="", platform_system="Windows" if windows else "Linux", platform_version="",
                platform_python_implementation="CPython", python_full_version=version,
                python_version=".".join(version.split(".")[:2]), sys_platform="win32" if windows else "linux")


def compatible_tag(tag, lock):
    minor = int(lock["python"]["version"].split(".")[1])
    cp = "cp3" + str(minor)
    if tag.abi == "none":
        interpreter = tag.interpreter in ("py3", "py3" + str(minor), cp)
    elif tag.abi == "abi3" and re.fullmatch(r"cp3\d+", tag.interpreter):
        interpreter = 2 <= int(tag.interpreter[3:]) <= minor
    else:
        interpreter = tag.interpreter == cp and tag.abi == cp
    if not interpreter:
        return False
    if tag.platform == "any":
        return tag.abi == "none"
    if lock["platform"] == "windows-x64":
        return tag.platform == "win_amd64"
    if tag.platform in ("manylinux1_x86_64", "manylinux2010_x86_64", "manylinux2014_x86_64"):
        return True
    linux = re.fullmatch(r"manylinux_2_(\d+)_x86_64", tag.platform)
    return linux is not None and int(linux[1]) <= 35


def check_native(data, name, target):
    if target == "linux-x64":
        if (len(data) < 64 or data[:7] != bytes([127, 69, 76, 70, 2, 1, 1])
                or struct.unpack_from("<H", data, 18)[0] != 62):
            raise ValueError("not Linux x86_64 ELF: " + name)
        for value in re.findall(rb"GLIBC_(\d+)\.(\d+)(?:\.(\d+))?\x00", data):
            if tuple(int(v or b"0") for v in value) > (2, 35, 0):
                raise ValueError("requires glibc newer than 2.35: " + name)
    else:
        if len(data) < 64 or data[:2] != b"MZ":
            raise ValueError("not Windows PE: " + name)
        offset = struct.unpack_from("<I", data, 60)[0]
        if offset + 24 > len(data) or data[offset:offset + 4] != bytes([80, 69, 0, 0]) or struct.unpack_from("<H", data, offset + 4)[0] != 0x8664:
            raise ValueError("not Windows x64 PE: " + name)


def wheel_metadata(path, package, lock, issue):
    filename = package["filename"]
    name, version, _, tags = parse_wheel_filename(filename)
    if canonicalize_name(package["name"]) != name or Version(package["version"]) != version:
        raise ValueError("Wheel filename does not match locked name/version")
    if not any(compatible_tag(tag, lock) for tag in tags):
        issue("wheel-incompatible", package=package["name"], detail=filename)
    with zipfile.ZipFile(path) as wheel:
        entries = wheel.infolist()
        if not entries or len(entries) > FILE_CAP or sum(e.file_size for e in entries) > EXPANDED_CAP:
            raise ValueError("Wheel expanded size/file count exceeds audit limits")
        seen = set()
        for entry in entries:
            parts = entry.filename.rstrip("/").split("/")
            if (any(p in ("", ".", "..") for p in parts) or "\\" in entry.filename or ":" in entry.filename
                    or entry.filename.casefold() in seen or entry.flag_bits & 1
                    or stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG, stat.S_IFDIR)):
                raise ValueError("Unsafe/duplicate wheel member")
            seen.add(entry.filename.casefold())
        metas = [e.filename for e in entries if e.filename.endswith(".dist-info/METADATA")]
        if len(metas) != 1:
            raise ValueError("Expected exactly one wheel METADATA")
        prefix = metas[0][:-len("METADATA")]
        if any(".dist-info/" in e.filename and not e.filename.startswith(prefix) for e in entries):
            raise ValueError("Unexpected additional dist-info")
        if wheel.getinfo(metas[0]).file_size > JSON_CAP or wheel.getinfo(prefix + "WHEEL").file_size > JSON_CAP:
            raise ValueError("Oversized wheel metadata")
        parser = email.parser.Parser()
        meta = parser.parsestr(wheel.read(metas[0]).decode("utf-8"))
        wheel_info = parser.parsestr(wheel.read(prefix + "WHEEL").decode("utf-8"))
        if (len(meta.get_all("Name", [])) != 1 or len(meta.get_all("Version", [])) != 1
                or len(meta.get_all("Requires-Python", [])) > 1):
            raise ValueError("Duplicate/missing wheel metadata identity")
        if canonicalize_name(meta.get("Name", "")) != name or meta.get("Version") != package["version"]:
            raise ValueError("Wheel METADATA name/version does not match lock")
        actual_tags = set()
        for value in wheel_info.get_all("Tag", []):
            actual_tags.update(parse_tag(value))
        if actual_tags != tags:
            raise ValueError("Wheel WHEEL tags do not match filename")
        for entry in entries:
            if re.search(r"\.(so(?:\.\d+)*|pyd|dll)$", entry.filename, re.I):
                if any(tag.platform == "any" for tag in tags):
                    issue("native-abi", package=package["name"], detail="Native payload in platform-independent wheel: " + entry.filename)
                try:
                    check_native(wheel.read(entry), entry.filename, lock["platform"])
                except ValueError as error:
                    issue("native-abi", package=package["name"], detail=str(error))
        return meta


def sdist_metadata(path, package):
    """Verify the locked pure-Python source inventory, then model its wheel metadata."""
    if (package.get("name") != "pywasm" or package.get("version") != "1.0.8"
            or package.get("filename") != "pywasm-1.0.8.tar.gz"
            or package.get("packaging") != "sdist-pure"):
        raise ValueError("Unsupported sdist-pure package contract")
    expected = package.get("sourceFiles")
    if not isinstance(expected, dict) or not expected:
        raise ValueError("Missing per-source-file SHA256 inventory")
    def source_path(name):
        if name == "LICENSE":
            return True
        parts = name.split("/")
        return (len(parts) >= 2 and parts[0] == "pywasm" and name.endswith(".py")
                and all(part not in ("", ".", "..") and re.fullmatch(r"[A-Za-z0-9_.-]+", part) for part in parts))
    if (any(not isinstance(name, str) or not source_path(name)
            or not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest)
            for name, digest in expected.items())
            or len({name.casefold() for name in expected}) != len(expected)):
        raise ValueError("Invalid sdist-pure source inventory")
    if "LICENSE" not in expected or "pywasm/__init__.py" not in expected:
        raise ValueError("Incomplete sdist-pure source inventory")
    observed = {}
    seen = set()
    expanded = 0
    pkg_info = None
    try:
        with tarfile.open(path, "r:gz") as archive:
            members = archive.getmembers()
            if not members or len(members) > FILE_CAP:
                raise ValueError("sdist file count exceeds audit limits")
            for member in members:
                name = member.name.rstrip("/")
                if member.isdir() and name == "pywasm-1.0.8":
                    continue
                if (not name.startswith("pywasm-1.0.8/") or "\\" in name
                        or any(part in ("", ".", "..") for part in name.split("/"))):
                    raise ValueError("Unsafe sdist member: " + member.name)
                key = name.casefold()
                if key in seen or not (member.isfile() or member.isdir()):
                    raise ValueError("Duplicate or non-regular sdist member: " + member.name)
                seen.add(key)
                if member.size < 0:
                    raise ValueError("Invalid sdist member size")
                expanded += member.size
                if expanded > EXPANDED_CAP:
                    raise ValueError("sdist expanded size exceeds audit limits")
                relative = name[len("pywasm-1.0.8/"): ]
                if relative == "PKG-INFO":
                    if pkg_info is not None or not member.isfile() or member.size > JSON_CAP:
                        raise ValueError("Duplicate/oversized sdist PKG-INFO")
                    stream = archive.extractfile(member)
                    if stream is None:
                        raise ValueError("Missing sdist PKG-INFO")
                    pkg_info = email.parser.BytesParser().parsebytes(stream.read(JSON_CAP + 1))
                elif relative == "LICENSE" or (relative.startswith("pywasm/") and relative.endswith(".py")):
                    if relative not in expected:
                        raise ValueError("Unexpected sdist source outside lock: " + relative)
                    if not member.isfile():
                        raise ValueError("Expected regular sdist source: " + relative)
                    stream = archive.extractfile(member)
                    if stream is None:
                        raise ValueError("Missing sdist source: " + relative)
                    digest = hashlib.file_digest(stream, "sha256").hexdigest()
                    observed[relative] = digest
            if observed.keys() != expected.keys():
                raise ValueError("sdist source inventory differs from lock")
    except (tarfile.TarError, OSError) as error:
        raise ValueError("Invalid sdist archive: " + str(error)) from error
    for name, digest in expected.items():
        if observed[name] != digest:
            raise SdistSourceHashError("Source SHA256 mismatch: " + name)
    if (pkg_info is None or pkg_info.get("Name") != "pywasm" or pkg_info.get("Version") != "1.0.8"
            or str(SpecifierSet(pkg_info.get("Requires-Python", "")))
            != str(SpecifierSet(package.get("requiresPython", "")))):
        raise ValueError("sdist PKG-INFO identity or Requires-Python differs from lock")
    meta = email.message.Message()
    meta["Name"] = package["name"]
    meta["Version"] = package["version"]
    meta["Requires-Python"] = package.get("requiresPython", ">=3.6")
    for requirement in package.get("requiresDist", []):
        if not isinstance(requirement, str):
            raise ValueError("Invalid sdist-pure Requires-Dist lock")
        meta["Requires-Dist"] = requirement
    return meta


class SdistSourceHashError(ValueError):
    pass


def release_evidence(package, directory):
    name = canonicalize_name(package["name"])
    expected_url = "https://pypi.org/pypi/" + package["name"] + "/" + package["version"] + "/json"
    if package.get("evidenceUrl") != expected_url or not package.get("url", "").startswith("https://files.pythonhosted.org/packages/"):
        raise ValueError("Locked source is not the official PyPI version/artifact URL")
    snapshot = read_json(directory / (name + "-" + package["version"] + ".json"))
    info = snapshot.get("info", {})
    if (not isinstance(info, dict) or not isinstance(info.get("name"), str)
            or not isinstance(snapshot.get("urls"), list)
            or any(not isinstance(value, dict) for value in snapshot["urls"])):
        raise ValueError("Malformed release snapshot info/urls")
    if canonicalize_name(info.get("name", "")) != name or info.get("version") != package["version"]:
        raise ValueError("Release snapshot name/version mismatch")
    matches = [value for value in snapshot.get("urls", []) if value.get("filename") == package["filename"]]
    if len(matches) != 1:
        raise ValueError("Locked filename absent/duplicate in release snapshot")
    release = matches[0]
    if not isinstance(release.get("digests"), dict):
        raise ValueError("Malformed release snapshot digests")
    if (release.get("url") != package["url"] or release.get("size") != package["size"]
            or release.get("digests", {}).get("sha256") != package["sha256"]
            or release.get("yanked", False)):
        raise ValueError("Release snapshot URL/hash/size/yanked mismatch")


def audit_wheels(lock, wheel_dirs, required_packages=SELECTED, release_metadata_dir=None):
    packages = package_map(lock)
    issues = []
    seen_issues = set()
    def issue(code, **fields):
        value = dict(code=code, **fields)
        key = json.dumps(value, sort_keys=True)
        if key not in seen_issues:
            issues.append(value)
            seen_issues.add(key)
    for name in required_packages:
        if canonicalize_name(name) not in packages:
            issue("selected-package-missing", package=name)
    metadata = {}
    inspected = []
    for name, package in packages.items():
        try:
            filename = package.get("filename")
            if not isinstance(filename, str) or Path(filename).name != filename or "\\" in filename or ":" in filename:
                raise ValueError("Invalid locked wheel basename")
            if (not isinstance(package.get("sha256"), str) or not re.fullmatch(r"[0-9a-f]{64}", package["sha256"])
                    or type(package.get("size")) is not int or not 0 < package["size"] <= ARCHIVE_CAP):
                raise ValueError("Invalid locked artifact size/hash")
            path = next((Path(d) / filename for d in wheel_dirs if (Path(d) / filename).is_file()), None)
            if path is None:
                issue("artifact-missing", package=name, detail=filename)
                continue
            if path.stat().st_size != package["size"]:
                issue("artifact-hash", package=name, detail=filename)
                continue
            with path.open("rb") as source:
                digest = hashlib.file_digest(source, "sha256").hexdigest()
            if path.stat().st_size != package["size"] or digest != package["sha256"]:
                issue("artifact-hash", package=name, detail=filename)
                continue
            if package.get("packaging") == "sdist-pure":
                meta = sdist_metadata(path, package)
            else:
                if package.get("packaging") not in (None, "wheel"):
                    raise ValueError("Unsupported package artifact format")
                meta = wheel_metadata(path, package, lock, issue)
            python = meta.get("Requires-Python", "")
            if not SpecifierSet(python).contains(lock["python"]["version"], prereleases=True):
                issue("python-incompatible", package=name, detail=python)
            requirements = [Requirement(r) for r in meta.get_all("Requires-Dist", [])]
            declared = package.get("requiresDist", [])
            if not isinstance(declared, list) or any(r is not None and not isinstance(r, str) for r in declared):
                raise ValueError("Invalid locked dependency metadata")
            if (sorted(str(r) for r in requirements) != sorted(str(Requirement(r)) for r in declared if r)
                    or str(SpecifierSet(package.get("requiresPython") or "")) != str(SpecifierSet(python))):
                issue("lock-metadata-mismatch", package=name, detail="Requires-Dist/Requires-Python differs from actual wheel")
            metadata[name] = requirements
            inspected.append(dict(name=name, version=package["version"], filename=filename, requiresDist=[str(r) for r in requirements], requiresPython=python))
            if release_metadata_dir is not None:
                try:
                    release_evidence(package, Path(release_metadata_dir))
                except (ValueError, OSError, KeyError, TypeError) as error:
                    issue("release-evidence-mismatch", package=name, detail=str(error))
        except SdistSourceHashError as error:
            issue("sdist-source-hash", package=name, detail=str(error))
        except (ValueError, OSError, KeyError, TypeError, UnicodeError, zipfile.BadZipFile, RuntimeError, NotImplementedError) as error:
            issue("wheel-invalid", package=name, detail=str(error))
    environment = target_environment(lock)
    extras = {name: set() for name in packages}
    changed = True
    while changed:
        changed = False
        for name, requirements in metadata.items():
            for requirement in requirements:
                if requirement.marker:
                    if re.search(r"\bplatform_(release|version)\b", str(requirement.marker)):
                        issue("target-marker-unverified", package=name, detail=str(requirement))
                        continue
                    if not any(requirement.marker.evaluate(dict(environment, extra=extra)) for extra in extras[name] | {""}):
                        continue
                dependency = canonicalize_name(requirement.name)
                if requirement.url:
                    issue("dependency-direct-url", package=name, dependency=dependency, detail=str(requirement))
                if dependency not in packages:
                    issue("dependency-missing", package=name, dependency=dependency, detail=str(requirement))
                    continue
                if not requirement.specifier.contains(packages[dependency]["version"], prereleases=True):
                    issue("dependency-version", package=name, dependency=dependency, detail=str(requirement))
                new_extras = requirement.extras - extras[dependency]
                if new_extras:
                    extras[dependency].update(new_extras)
                    changed = True
    return dict(platform=lock["platform"], pythonVersion=lock["python"]["version"],
                inspectedPackages=inspected, issues=issues, ok=not issues,
                releaseEvidence="matches-supplied-snapshots" if release_metadata_dir is not None else "not-supplied")


def compare_locks(locks):
    if not locks:
        return []
    baseline = package_map(locks[0])
    expected = {name: package["version"] for name, package in baseline.items()}
    issues = []
    for lock in locks[1:]:
        actual = {name: package["version"] for name, package in package_map(lock).items()}
        if expected != actual or locks[0]["python"]["version"] != lock["python"]["version"]:
            issues.append(dict(code="platform-lock-drift", platform=lock["platform"], detail="Python/package versions differ across platform locks"))
    return issues


def x64_target(platform_name, machine, pointer_bits):
    if (type(pointer_bits) is not int or pointer_bits != 64
            or not isinstance(machine, str) or machine.casefold() not in ("x86_64", "amd64")):
        return None
    return {"linux": "linux-x64", "win32": "windows-x64"}.get(platform_name)


PROBE_CODE = "\n".join([
    "import contextlib,importlib,importlib.metadata as m,io,json,pathlib,platform,struct,sys",
    "options=json.loads(sys.argv[1]); imports={}; versions={}; package_errors={}; metadata={}",
    "root=pathlib.Path(options['root']).resolve() if options['root'] else None",
    "for name in options['modules']:",
    " try:",
    "  with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()): module=importlib.import_module(name)",
    "  origin=getattr(module,'__file__',None)",
    "  if root and origin and not pathlib.Path(origin).resolve().is_relative_to(root): raise ImportError('module outside runtime root: '+origin)",
    "  imports[name]={'ok':True,'origin':origin}",
    " except Exception as error: imports[name]={'ok':False,'error':type(error).__name__+': '+str(error)[:1000]}",
    "for name,expected in options['packages'].items():",
    " try:",
    "  dist=m.distribution(name); versions[name]=dist.version",
    "  metadata[name]=dict(requiresDist=dist.requires or [],requiresPython=dist.metadata.get('Requires-Python',''))",
    "  if dist.version!=expected: raise ValueError('expected '+expected+', got '+dist.version)",
    "  if root and not pathlib.Path(dist.locate_file('')).resolve().is_relative_to(root): raise ValueError('metadata outside runtime root')",
    " except Exception as error: package_errors[name]=type(error).__name__+': '+str(error)[:1000]",
    "ok=all(item['ok'] for item in imports.values()) and not package_errors and bool(sys.flags.isolated and sys.flags.dont_write_bytecode)",
    "print(json.dumps(dict(ok=ok,imports=imports,packages=versions,metadata=metadata,packageErrors=package_errors,pythonVersion=sys.version.split()[0],implementation=sys.implementation.name,machine=platform.machine(),pointerBits=struct.calcsize('P')*8,platform=sys.platform,isolated=bool(sys.flags.isolated),dontWriteBytecode=bool(sys.flags.dont_write_bytecode))))",
])


def probe_runtime(executable, modules, scratch, expected_packages=None, runtime_root=None, expected_metadata=None):
    options = dict(modules=list(modules), packages=expected_packages or {}, root=str(runtime_root) if runtime_root else None)
    environment = {key: value for key, value in os.environ.items() if not key.upper().startswith("PYTHON")}
    with tempfile.TemporaryDirectory(prefix="native-import-", dir=scratch) as work:
        environment.update(HOME=work, USERPROFILE=work, TMPDIR=work, TMP=work, TEMP=work, XDG_CACHE_HOME=work)
        try:
            result = subprocess.run([os.path.abspath(executable), "-I", "-B", "-c", PROBE_CODE, json.dumps(options)],
                                    cwd=work, env=environment, text=True, capture_output=True, timeout=30)
            if result.returncode:
                return dict(ok=False, error="Interpreter exited " + str(result.returncode), detail=(result.stderr + result.stdout)[-4000:])
            value = json.loads(result.stdout)
            if not isinstance(value, dict) or not isinstance(value.get("imports"), dict):
                raise ValueError("Invalid interpreter probe response")
            for name, expected in (expected_metadata or {}).items():
                actual = value.get("metadata", {}).get(name)
                if (actual is None
                        or sorted(str(Requirement(r)) for r in actual["requiresDist"]) != sorted(str(Requirement(r)) for r in expected["requiresDist"])
                        or str(SpecifierSet(actual["requiresPython"] or "")) != str(SpecifierSet(expected["requiresPython"] or ""))):
                    value["packageErrors"][name] = "Installed dependency metadata differs from hash-verified wheel"
            value["ok"] = value["ok"] and not value["packageErrors"]
            return value
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            return dict(ok=False, error=str(error))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--lock-file", type=Path, action="append", help="Repeat for Linux and Windows; defaults to both repository locks")
    parser.add_argument("--wheel-dir", type=Path, action="append", default=[], help="Read-only cache of locked wheels; repeatable")
    parser.add_argument("--release-metadata-dir", type=Path, help="Saved official PyPI version JSON; never fetched by this tool")
    parser.add_argument("--python", type=Path, help="Explicit target interpreter for real native imports; never auto-discovers a host Python")
    parser.add_argument("--runtime-root", type=Path, help="Require imported modules and installed metadata to remain under this runtime")
    parser.add_argument("--scratch-dir", type=Path, help="Existing task-owned directory for isolated probe temporary files")
    args = parser.parse_args(argv)
    lock_files = args.lock_file or [ROOT / "scripts/python-runtime-linux.lock.json", ROOT / "scripts/python-runtime.lock.json"]
    results = []; locks = []; errors = []
    for path in lock_files:
        try:
            lock = read_json(path)
            result = audit_wheels(lock, args.wheel_dir, release_metadata_dir=args.release_metadata_dir)
            locks.append(lock)
            if args.release_metadata_dir is None:
                result["issues"].append(dict(code="release-evidence-unverified", detail="Official release JSON snapshots were not supplied"))
            host_target = x64_target(sys.platform, platform.machine(), struct.calcsize("P") * 8)
            if args.python is not None and lock["platform"] == host_target:
                with contextlib.ExitStack() as stack:
                    scratch = args.scratch_dir or Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="python-dependency-audit-")))
                    probe = probe_runtime(args.python, PROBES, scratch,
                                          {p["name"]: p["version"] for p in lock["packages"]}, args.runtime_root,
                                          {p["name"]: p for p in result["inspectedPackages"]})
                result["nativeProbe"] = probe
                probe_target = x64_target(probe.get("platform"), probe.get("machine"), probe.get("pointerBits"))
                if (probe.get("ok") is not True or probe.get("pythonVersion") != lock["python"]["version"]
                        or probe.get("implementation") != "cpython" or probe_target != lock["platform"]):
                    probe["ok"] = False
                    result["issues"].append(dict(code="native-import-failed", detail="Import/version/installed-metadata or CPython/platform/x64 identity probe failed; see nativeProbe"))
                if args.runtime_root is None:
                    result["issues"].append(dict(code="runtime-origin-unverified", detail="Supply --runtime-root to reject ambient modules/metadata"))
            else:
                result["issues"].append(dict(code="native-imports-unverified", detail="Explicit native target interpreter not supplied or target is foreign"))
            result["ok"] = not result["issues"]
            results.append(result)
        except (ValueError, OSError, KeyError, TypeError) as error:
            errors.append(dict(code="audit-input-invalid", path=str(path), detail=str(error)))
    errors.extend(compare_locks(locks))
    ok = bool(results) and all(r["ok"] for r in results) and not errors
    print(json.dumps(dict(ok=ok, packagingVerified=False, platforms=results, issues=errors,
                          note="Offline audit only. Supplied release snapshots are not authenticated; no dependency or bundle was installed, changed, or certified."), indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
