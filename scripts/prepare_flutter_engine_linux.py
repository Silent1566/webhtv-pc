#!/usr/bin/env python3
"""Build a locked Linux x64 engine in an already provisioned separate clone.

Never sync, download, install into an SDK, or activate release workflows.
"""
import argparse
import ast
import hashlib
import json
import os
import pathlib
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
PREFIX = "engine/src/flutter/shell/platform/linux/"
SOURCE_FILES = {PREFIX + name for name in (
    "fl_engine.cc", "fl_engine_test.cc", "fl_view.cc", "fl_view_test.cc")}
PATCH = "scripts/linux/patches/flutter-linux-shutdown.patch"
GIB = 1024 ** 3
VARIANTS = ('host_debug_unopt', 'host_release')
ICU = 'engine/src/flutter/third_party/icu/flutter/icudtl.dat'
DART = 'engine/src/flutter/prebuilts/linux-x64/dart-sdk'
PRODUCT_DILLS = ('platform_strong.dill', 'vm_outline_strong.dill')


class BuildError(RuntimeError):
    """Failed precondition or command; never a build success."""


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def overlaps(first, second):
    return first == second or first in second.parents or second in first.parents


def parse_deps(data, manifest):
    def unsupported(detail):
        raise BuildError(f'Unsupported DEPS in {manifest}: {detail}')

    declarations = {}
    allowed = {'vars', 'deps', 'recursedeps', 'use_relative_paths', 'allowed_hosts',
               'hooks', 'gclient_gn_args', 'gclient_gn_args_file', 'git_dependencies'}
    try:
        tree = ast.parse(data)
    except SyntaxError as error:
        unsupported(str(error))
    for statement in tree.body:
        if (not isinstance(statement, ast.Assign) or len(statement.targets) != 1
                or not isinstance(statement.targets[0], ast.Name)):
            unsupported('expected simple assignments')
        name = statement.targets[0].id
        if name not in allowed or name in declarations:
            unsupported(f'unknown or duplicate declaration {name}')
        declarations[name] = statement.value

    def value(node):
        if isinstance(node, ast.Constant) and isinstance(node.value, (str, bool)):
            return node.value
        if isinstance(node, ast.Dict):
            result = {}
            for key, item in zip(node.keys, node.values):
                key = value(key)
                if not isinstance(key, str) or key in result:
                    unsupported('non-string or duplicate dictionary key')
                result[key] = value(item)
            return result
        if isinstance(node, (ast.List, ast.Tuple)):
            return [value(item) for item in node.elts]
        if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
            left, right = value(node.left), value(node.right)
            if isinstance(left, str) and isinstance(right, str):
                return left + right
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == 'Var'
                and len(node.args) == 1 and not node.keywords):
            key = value(node.args[0])
            if isinstance(key, str) and key in variables:
                return variables[key]
        unsupported(f'expression at line {getattr(node, "lineno", "?")}')

    variables = {'host_os': 'linux', 'host_cpu': 'x64'}
    if 'vars' in declarations:
        defaults = value(declarations['vars'])
        if not isinstance(defaults, dict) or any(not isinstance(item, (str, bool)) for item in defaults.values()):
            unsupported('expected string/boolean vars')
        variables = {**defaults, **variables}

    def condition(expression, active=frozenset()):
        def operand(node):
            if isinstance(node, ast.Constant) and isinstance(node.value, (str, bool)):
                return node.value
            if isinstance(node, ast.Name) and node.id in variables and node.id not in active:
                return variables[node.id]
            unsupported(f'condition operand in {expression!r}')

        def test(node):
            if isinstance(node, ast.BoolOp) and isinstance(node.op, (ast.And, ast.Or)):
                results = [test(item) for item in node.values]
                return all(results) if isinstance(node.op, ast.And) else any(results)
            if isinstance(node, ast.UnaryOp) and isinstance(node.op, ast.Not):
                return not test(node.operand)
            if isinstance(node, ast.Compare) and len(node.ops) == 1 and isinstance(node.ops[0], (ast.Eq, ast.NotEq)):
                equal = operand(node.left) == operand(node.comparators[0])
                return equal if isinstance(node.ops[0], ast.Eq) else not equal
            result = operand(node)
            if isinstance(result, bool):
                return result
            if isinstance(node, ast.Name):
                return condition(result, active | {node.id})
            unsupported(f'non-boolean condition {expression!r}')

        if not isinstance(expression, str):
            unsupported('condition must be a string')
        try:
            node = ast.parse(expression, mode='eval').body
        except SyntaxError:
            unsupported(f'condition {expression!r}')
        return test(node)

    if 'git_dependencies' in declarations:
        mode = declarations['git_dependencies']
        if not isinstance(mode, ast.Constant) or mode.value != 'SYNC':
            unsupported('git_dependencies must be literal SYNC; submodule modes are not supported')
    dependencies = value(declarations.get('deps'))
    recursive = value(declarations['recursedeps']) if 'recursedeps' in declarations else []
    relative = value(declarations['use_relative_paths']) if 'use_relative_paths' in declarations else False
    if not isinstance(dependencies, dict) or not isinstance(recursive, list) or not isinstance(relative, bool):
        unsupported('invalid deps, recursedeps or use_relative_paths')
    required = {}
    for path, entry in dependencies.items():
        posix = pathlib.PurePosixPath(path)
        if posix.is_absolute() or '..' in posix.parts or not posix.parts or posix.as_posix() != path:
            unsupported(f'unsafe dependency path {path!r}')
        if isinstance(entry, str):
            entry = {'url': entry}
        if not isinstance(entry, dict) or set(entry) - {'url', 'packages', 'dep_type', 'condition'}:
            unsupported(f'unsupported entry {path}')
        enabled = condition(entry['condition']) if 'condition' in entry else True
        kind = entry.get('dep_type', 'git')
        if kind == 'cipd' and isinstance(entry.get('packages'), list) and 'url' not in entry:
            continue
        if kind != 'git' or 'packages' in entry:
            unsupported(f'unsupported dependency kind for {path}')
        if not enabled:
            continue
        url = entry.get('url')
        if isinstance(url, str):
            url = re.sub(r'\{([A-Za-z_][A-Za-z0-9_]*)\}',
                         lambda match: str(variables.get(match[1], match[0])), url)
        if not isinstance(url, str) or not re.fullmatch(r'[^{}\s]+@[0-9a-f]{40}', url):
            unsupported(f'missing immutable Git pin for {path}')
        required[path] = url
    if any(not isinstance(item, str) or item not in required for item in recursive):
        unsupported('recursedeps must name an active pinned Git dependency and use its DEPS')
    if len(set(recursive)) != len(recursive):
        unsupported('duplicate recursedeps')
    return required, recursive, relative

class Builder:
    def __init__(self, checkout, *, repository=ROOT, min_free_gib=80, jobs=2):
        self.checkout = pathlib.Path(checkout).resolve()
        self.repository = pathlib.Path(repository).resolve()
        self.min_free_gib = min_free_gib
        self.jobs = jobs
        self.src = self.checkout / "engine/src"
        self.out = self.src / "out"
        self.manifest = self.out / "linux-shutdown-provenance.json"
        self.tools = {}
        self.dependencies = {}

    def command(self, args, *, cwd=None, data=None):
        env = os.environ.copy()
        env.update(GIT_OPTIONAL_LOCKS="0", GIT_CONFIG_NOSYSTEM="1", GIT_NO_LAZY_FETCH="1", GIT_NO_REPLACE_OBJECTS="1")
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_CONFIG_COUNT", "GIT_CONFIG_PARAMETERS"):
            env.pop(key, None)
        env['GIT_CEILING_DIRECTORIES'] = str(pathlib.Path(cwd or self.checkout).parent)
        result = subprocess.run(args, cwd=cwd or self.checkout, input=data,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        if result.returncode:
            detail = result.stderr.decode(errors="replace")[-2000:]
            raise BuildError(f"Command failed ({result.returncode}): {shlex.join(map(str, args))}\n{detail}")
        return result.stdout

    def git(self, *args, data=None, cwd=None):
        return self.command(["git", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                             *args], cwd=cwd, data=data)

    def local_path(self, relative):
        path = self.checkout / relative
        if not path.resolve().is_relative_to(self.checkout):
            raise BuildError(f"Isolation violation: symlink escapes checkout: {path}")
        return path

    def check_isolation(self):
        shared = (self.repository / ".tools/flutter").resolve()
        if overlaps(self.checkout, self.repository) or overlaps(self.checkout, shared):
            raise BuildError("Isolation violation: checkout overlaps project or shared .tools/flutter. "
                             "Use --checkout /separate/provisioned/flutter (not a shared SDK).")
        if not self.checkout.is_dir():
            raise BuildError(f"Provision the separate checkout first: {self.checkout}")
        top = pathlib.Path(self.git("rev-parse", "--show-toplevel").decode().strip()).resolve()
        common = pathlib.Path(self.git("rev-parse", "--path-format=absolute", "--git-common-dir").decode().strip()).resolve()
        if top != self.checkout or not common.is_relative_to(self.checkout):
            raise BuildError("Isolation violation: require independent clone, not nested directory or shared Git worktree.")
        for relative in SOURCE_FILES | {"bin/internal/engine.version", "engine/src/out"}:
            self.local_path(relative)
        if self.out.is_symlink():
            raise BuildError(f"Isolation violation: output directory is a symlink: {self.out}")
        if self.out.exists():
            for directory, dirs, files in os.walk(self.out, followlinks=False):
                for name in dirs + files:
                    path = pathlib.Path(directory) / name
                    if path.is_symlink() and not path.resolve().is_relative_to(self.checkout):
                        raise BuildError(f"Isolation violation: output symlink escapes checkout: {path}")

    def load_inputs(self):
        self.lock = json.loads((self.repository / "scripts/flutter-engine-linux.lock.json").read_text())
        if (self.lock.get("schema_version") != 1 or self.lock.get("patch") != PATCH
                or set(self.lock.get("source_sha256", {})) != SOURCE_FILES
                or tuple(self.lock.get("variants", ())) != VARIANTS):
            raise BuildError("Unsupported lock schema or source/patch scope; restore the reviewed lock file.")
        self.patch_path = self.repository / PATCH
        if not self.patch_path.is_file():
            raise BuildError(f"Missing reviewed patch: {self.patch_path}; restore it before check/apply/build.")
        self.patch = self.patch_path.read_bytes()
        text = self.patch.decode("utf-8")
        headers = re.findall(r"^diff --git a/(\S+) b/(\S+)$", text, re.MULTILINE)
        if headers and (len(headers) != len(SOURCE_FILES)
                        or {a for a, _ in headers} != SOURCE_FILES or any(a != b for a, b in headers)):
            raise BuildError("Unexpected Git patch scope.")
        if re.search(r"^(?:new file mode|deleted file mode|old mode|new mode|rename |copy |GIT binary patch)", text, re.MULTILINE):
            raise BuildError("Patch scope forbids file creation/deletion, modes, rename/copy and binary patches.")
        pairs = re.findall(r"^--- a/(\S+)\n\+\+\+ b/(\S+)$", text, re.MULTILINE)
        if (len(pairs) != len(SOURCE_FILES) or {a for a, _ in pairs} != SOURCE_FILES
                or any(a != b for a, b in pairs)):
            raise BuildError("Patch scope must be exactly the four locked Linux source/test files.")
        stats = self.git("apply", "--numstat", "-z", "-", data=self.patch).split(b"\0")[:-1]
        paths = [line.split(b"\t", 2)[2].decode() for line in stats if line.count(b"\t") == 2]
        if len(paths) != len(SOURCE_FILES) or set(paths) != SOURCE_FILES:
            raise BuildError("Git parsed unexpected effective patch scope.")
        if sha256(self.patch) != self.lock.get('patch_sha256'):
            raise BuildError('Patch digest mismatch; restore the exact reviewed patch and lock.')

    def check_sources(self):
        head = self.git("rev-parse", "HEAD").decode().strip()
        if head != self.lock["framework_revision"]:
            raise BuildError(f"Framework revision mismatch: need {self.lock['framework_revision']}, got {head}. "
                             "Provision a separate clone at the locked revision; do not reset this checkout.")
        version = self.local_path("bin/internal/engine.version").read_text().strip()
        if version != self.lock["engine_revision"]:
            raise BuildError(f"Engine revision mismatch: need {self.lock['engine_revision']}, got {version}.")
        if self.git("diff", "--cached", "--name-only", "-z"):
            raise BuildError("Checkout has staged/dirty changes. Preserve them and use a clean separate checkout.")
        dirty = set(filter(None, self.git("diff", "--name-only", "-z", "--no-ext-diff").decode().split("\0")))
        if dirty - SOURCE_FILES:
            raise BuildError(f"Checkout has unrelated tracked dirty files: {sorted(dirty - SOURCE_FILES)}. "
                             "Preserve them and use a clean checkout; no reset/clean is performed.")
        originals = {}
        for name, expected in self.lock["source_sha256"].items():
            content = self.git("show", f"HEAD:{name}")
            if sha256(content) != expected:
                raise BuildError(f"Original source hash mismatch: {name}; review upstream revision, never bypass the lock.")
            mode = self.git("ls-files", "-s", "--", name).decode().split()[0]
            source = self.local_path(name)
            if (mode != "100644" or source.is_symlink() or source.stat().st_mode & 0o111):
                raise BuildError(f"Unexpected source mode/symlink: {name}")
            originals[name] = content
        # Scratch reconstruction validates exact patched content, not only reverse applicability.
        with tempfile.TemporaryDirectory(prefix="flutter-engine-patch-", dir="/tmp") as temp:
            scratch = pathlib.Path(temp)
            for name, content in originals.items():
                path = scratch / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(content)
            self.git("apply", "--check", "--whitespace=error", "-", cwd=scratch, data=self.patch)
            self.git("apply", "--whitespace=error", "-", cwd=scratch, data=self.patch)
            patched = {name: (scratch / name).read_bytes() for name in originals}
        actual = {name: self.local_path(name).read_bytes() for name in originals}
        if actual == originals and not dirty:
            state = "original"
        elif actual == patched and dirty == SOURCE_FILES:
            state = "applied"
        else:
            raise BuildError("Partial patch or dirty source content: not exactly original or exactly reviewed patch. "
                             "Preserve local changes and use a clean checkout.")
        self.result_hashes = {name: sha256(data) for name, data in actual.items()}
        return state

    def check_prerequisites(self):
        if sys.platform != "linux" or platform.machine() not in ("x86_64", "AMD64"):
            raise BuildError("This pinned build entry supports only Linux x86_64; provision that host.")
        for name in ("git", "python3", "gclient", "vpython3", "pkg-config", "xvfb-run", "Xvfb", "xauth"):
            found = shutil.which(name)
            if not found:
                raise BuildError(f"Missing prerequisite executable {name}. Provision it manually on the build host; "
                                 "see docs/engine/contributing/Setting-up-the-Engine-development-environment.md.")
            self.tools[name] = found
        paths = {
            "ninja": "third_party/ninja/ninja",
            "gn": "engine/src/flutter/third_party/gn/gn",
            "clang": "engine/src/flutter/buildtools/linux-x64/clang/bin/clang",
            "clang++": "engine/src/flutter/buildtools/linux-x64/clang/bin/clang++",
            'dart': f'{DART}/bin/dart',
            'dartaotruntime': f'{DART}/bin/dartaotruntime',
        }
        for name, relative in paths.items():
            path = self.local_path(relative)
            if not path.is_file() or not os.access(path, os.X_OK):
                raise BuildError(f"Missing provisioned executable: {path}. Complete pinned engine provisioning elsewhere; "
                                 "this tool never runs gclient sync or downloads dependencies.")
            self.tools[name] = str(path)
        markers = (".gclient", "DEPS", "engine/src/.gn",
                   "engine/src/flutter/tools/gn", "engine/src/build/config/BUILDCONFIG.gn",
                   "engine/src/flutter/third_party/dart/BUILD.gn",
                   "engine/src/flutter/third_party/skia/BUILD.gn", ICU,
                   f'{DART}/bin/snapshots/frontend_server_aot.dart.snapshot',
                   "engine/src/build/linux/debian_bullseye_amd64-sysroot/usr/include/stdio.h")
        for relative in markers:
            if not self.local_path(relative).is_file():
                raise BuildError(f"Missing provisioned dependency {relative}; complete the pinned checkout before retrying.")
        self.check_dependencies()

    def check_dependencies(self):
        self.dependencies = {}
        self.deps_manifests = {}
        self.read_dependencies(self.checkout, 'DEPS', self.lock['framework_revision'], depth=0)

    def read_dependencies(self, root, name, revision, *, depth):
        manifest = self.local_path(root.relative_to(self.checkout) / 'DEPS')
        if not manifest.is_file() or manifest.is_symlink():
            raise BuildError(f'Missing or non-regular provisioned dependency manifest: {name}')
        committed = self.git('cat-file', 'blob', f'{revision}:DEPS', cwd=root)
        if manifest.read_bytes() != committed:
            raise BuildError(f'Dependency manifest differs from pinned Git content: {name}')
        digest = sha256(committed)
        if depth == 0 and digest != self.lock.get('deps_sha256'):
            raise BuildError('Root DEPS digest mismatch; restore the reviewed checkout and lock.')
        self.deps_manifests[name] = digest
        required, recursive, relative_paths = parse_deps(committed, name)
        if depth and recursive:
            raise BuildError(f'Unsupported nested DEPS recursion beyond depth 1: {name}')
        prefix = root.relative_to(self.checkout) if relative_paths else pathlib.Path()
        for dependency, url in required.items():
            relative = (prefix / dependency).as_posix()
            path = self.local_path(relative)
            if path.resolve() != path or not path.is_dir() or not (path / '.git').exists():
                raise BuildError(f'Missing independent provisioned Git dependency: {relative}')
            top = pathlib.Path(self.git('rev-parse', '--show-toplevel', cwd=path).decode().strip()).resolve()
            common = pathlib.Path(self.git('rev-parse', '--path-format=absolute', '--git-common-dir',
                                           cwd=path).decode().strip()).resolve()
            if top != path or not common.is_relative_to(path):
                raise BuildError(f'Isolation violation: shared Git metadata for {relative}')
            expected = url.rsplit('@', 1)[1]
            actual = self.git('rev-parse', 'HEAD', cwd=path).decode().strip()
            if actual != expected:
                raise BuildError(f'Provisioned dependency revision mismatch: {relative}, need {expected}, got {actual}')
            if self.git('status', '--porcelain=v1', '--untracked-files=no', cwd=path):
                raise BuildError(f'Tracked dirty dependency: {relative}; use clean pinned dependencies.')
            existing = self.dependencies.get(relative)
            if existing and existing['source'] != url:
                raise BuildError(f'Conflicting pinned dependency requirements: {relative}')
            self.dependencies.setdefault(relative, {'revision': actual, 'source': url, 'manifest': name})
        for dependency in recursive:
            relative = (prefix / dependency).as_posix()
            self.read_dependencies(self.checkout / relative, f'{relative}/DEPS',
                                   self.dependencies[relative]['revision'], depth=depth + 1)

    def check_resources(self):
        free = shutil.disk_usage(self.out if self.out.exists() else self.src).free / GIB
        if free < self.min_free_gib:
            raise BuildError(f"Insufficient free disk: {free:.1f} GiB; need {self.min_free_gib} GiB. "
                             "Use a provisioned larger disk; no automatic deletion. "
                             "--min-free-gib may lower the conservative 80 GiB default, never below 40.")
        memory = dict(line.split(":", 1) for line in pathlib.Path("/proc/meminfo").read_text().splitlines())
        available = int(memory["MemAvailable"].split()[0]) * 1024 / GIB
        required = max(16, self.jobs * 2)
        if available < required:
            raise BuildError(f"Insufficient available memory: {available:.1f} GiB; need {required} GiB "
                             f"for --jobs {self.jobs}. Conservative project gate, not an official Flutter minimum.")

    def check(self):
        if not 40 <= self.min_free_gib or not 1 <= self.jobs <= 64:
            raise BuildError("Resource minimum is 40 GiB free disk; --jobs must be 1..64.")
        self.check_isolation()
        self.load_inputs()
        state = self.check_sources()
        self.check_prerequisites()
        self.check_resources()
        return state

    def apply(self):
        if self.check() == "original":
            self.git("apply", "--check", "--whitespace=error", "-", data=self.patch)
            self.git("apply", "--whitespace=error", "-", data=self.patch)
        if self.check_sources() != "applied":
            raise BuildError("Patch application did not produce expected content; no build attempted.")
        return "applied"

    def run_build_command(self, command, *, env, log):
        started = time.time()
        with log.open("xb") as output:
            result = subprocess.run(command, cwd=self.src, env=env, stdout=output, stderr=subprocess.STDOUT)
        if result.returncode:
            raise BuildError(f"Build/test command failed ({result.returncode}): {shlex.join(command)}; "
                             f"inspect {log}. No successful provenance written.")
        return {"argv": command, "cwd": str(self.src), "exit_code": result.returncode,
                "started_unix": started, "finished_unix": time.time(),
                "log": str(log), "log_sha256": sha256_file(log)}

    def build(self):
        if self.check() != "applied":
            raise BuildError("Build requires the exact applied patch; run apply --checkout PATH first.")
        if self.manifest.exists():
            raise BuildError(f"Existing provenance manifest: {self.manifest}. Archive previous build/evidence "
                             "manually before rebuilding; it will not be overwritten or deleted.")
        for variant in VARIANTS:
            if os.path.lexists(self.out / variant):
                raise BuildError(f"Expected a fresh build directory; existing {self.out / variant}. "
                                 "Archive it manually before retrying; nothing is deleted automatically.")
        env = os.environ.copy()
        env.update(DEPOT_TOOLS_UPDATE="0", DEPOT_TOOLS_METRICS="0", G_DEBUG="fatal-criticals")
        env["PATH"] = str(pathlib.Path(self.tools["ninja"]).parent) + os.pathsep + env.get("PATH", "")
        for key in (*[name for name in env if name.startswith("GTEST_")], "LD_PRELOAD", "GDK_BACKEND"):
            env.pop(key, None)
        self.out.mkdir(parents=True, exist_ok=True)
        logs = pathlib.Path(tempfile.mkdtemp(prefix="linux-shutdown-build-", dir=self.out))
        python = self.tools["python3"]
        ninja = self.tools["ninja"]
        commands = [
            [python, "flutter/tools/gn", "--unoptimized", "--runtime-mode=debug", "--no-rbe", "--enable-unittests"],
            [ninja, "-C", "out/host_debug_unopt", "-j", str(self.jobs), "flutter_linux_unittests"],
        ]
        records = []
        for command in commands:
            records.append(self.run_build_command(command, env=env, log=logs / f"{len(records):02d}.log"))
        debug = self.out / "host_debug_unopt"
        test_binary = debug / "flutter_linux_unittests"
        self.require_elf(test_binary)
        test_env = dict(env, LD_LIBRARY_PATH=str(debug), FLUTTER_BUILD_DIRECTORY=str(debug),
                        VK_DRIVER_FILES=str(debug / "vk_swiftshader_icd.json"))
        test_command = [self.tools["xvfb-run"], "-a", str(test_binary), "--gtest_shuffle", "--gtest_repeat=2"]
        records.append(self.run_build_command(test_command, env=test_env, log=logs / f"{len(records):02d}.log"))
        test_log = logs / "02.log"
        if not test_log.is_file() or len(re.findall(rb"\[  PASSED  \] [1-9][0-9]* tests?\.", test_log.read_bytes())) != 2:
            raise BuildError(f"No complete positive repeated GoogleTest evidence in {test_log}; refusing provenance.")
        for command in ([python, "flutter/tools/gn", "--runtime-mode=release", "--no-rbe", "--no-enable-unittests"],
                        [ninja, "-C", "out/host_release", "-j", str(self.jobs), "default",
                         "flutter/shell/platform/linux:flutter_gtk", "flutter/build/archives:flutter_patched_sdk"]):
            records.append(self.run_build_command(command, env=env, log=logs / f"{len(records):02d}.log"))
        self.prepare_local_engine(self.out / 'host_release')
        artifacts = {}
        elf_outputs = ('host_debug_unopt/flutter_linux_unittests', 'host_release/libflutter_linux_gtk.so',
                       'host_release/gen_snapshot')
        for relative in (*elf_outputs, 'host_release/icudtl.dat',
                         'host_release/flutter_linux/flutter_linux.h',
                         *(f'host_release/flutter_patched_sdk_product/{name}' for name in PRODUCT_DILLS)):
            artifact = self.local_path(self.out.relative_to(self.checkout) / relative)
            if relative in elf_outputs:
                self.require_elf(artifact)
            if not artifact.is_file() or not artifact.stat().st_size:
                raise BuildError(f'Missing or empty local-engine artifact {artifact}; refusing provenance.')
            artifacts[relative] = sha256_file(artifact)
        if self.check_sources() != "applied" or sha256_file(self.patch_path) != self.lock["patch_sha256"]:
            raise BuildError("Locked inputs changed during build; refusing success provenance.")
        for index, record in enumerate(records):
            log = logs / f"{index:02d}.log"
            if (record.get("exit_code") != 0 or record.get("log") != str(log) or not log.is_file()
                    or record.get("log_sha256") != sha256_file(log)):
                raise BuildError("Missing actual command evidence; refusing success provenance.")
        payload = {"schema_version": 1, "status": "built-and-tested", "checkout": str(self.checkout),
                   "framework_revision": self.lock["framework_revision"], "engine_revision": self.lock["engine_revision"],
                   "patch": PATCH, "patch_sha256": sha256(self.patch), "source_sha256": self.result_hashes,
                   "dependencies": self.dependencies, "deps_manifest_sha256": self.deps_manifests, "tools": self.tools, "commands": records,
                   "test_environment": {key: test_env[key] for key in ("G_DEBUG", "LD_LIBRARY_PATH",
                                         "FLUTTER_BUILD_DIRECTORY", "VK_DRIVER_FILES")},
                   "artifact_sha256": artifacts, "resource_policy": {"min_free_gib": self.min_free_gib, "jobs": self.jobs},
                   "limitations": "Engine unit tests only; app plugins, native Chinese IME and release acceptance still required."}
        staged = logs / 'provenance.json'
        staged.write_text(json.dumps(payload, indent=2) + '\n')
        os.link(staged, self.manifest)
        return self.manifest

    def prepare_local_engine(self, release):
        archive = self.local_path((release / 'zip_archives/flutter_patched_sdk_product.zip').relative_to(self.checkout))
        product = self.local_path((release / 'flutter_patched_sdk_product').relative_to(self.checkout))
        product.mkdir()
        with zipfile.ZipFile(archive) as bundle:
            for name in PRODUCT_DILLS:
                with (product / name).open('xb') as output, bundle.open(f'flutter_patched_sdk_product/{name}') as source:
                    shutil.copyfileobj(source, output)
        with (release / 'icudtl.dat').open('xb') as output, self.local_path(ICU).open('rb') as source:
            shutil.copyfileobj(source, output)

    def require_elf(self, path):
        self.local_path(path.relative_to(self.checkout))
        if not path.is_file():
            raise BuildError(f"Missing actual build artifact {path}; no successful provenance.")
        with path.open("rb") as artifact:
            header = artifact.read(20)
        if len(header) < 20 or header[:7] != b"\x7fELF\x02\x01\x01" or header[18:20] != b"\x3e\x00":
            raise BuildError(f"Artifact is not Linux x86_64 ELF: {path}; refusing mock/invalid artifact.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("check", "apply", "build"))
    parser.add_argument("--checkout", required=True, type=pathlib.Path,
                        help="Separate, complete, already provisioned Flutter clone; never .tools/flutter")
    parser.add_argument("--min-free-gib", type=int, default=80,
                        help="Conservative free-disk gate (default 80, hard floor 40 GiB)")
    parser.add_argument("--jobs", type=int, default=2, help="Ninja parallelism (default 2; memory gate >=16 GiB)")
    args = parser.parse_args(argv)
    try:
        subject = Builder(args.checkout, min_free_gib=args.min_free_gib, jobs=args.jobs)
        result = getattr(subject, args.stage)()
    except (BuildError, OSError, ValueError, KeyError, SyntaxError, zipfile.BadZipFile) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(f"{args.stage}: {result}")
    if args.stage != "build":
        print("No engine built; no success provenance emitted.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
