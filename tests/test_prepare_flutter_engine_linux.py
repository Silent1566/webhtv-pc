"""Offline fail-closed tests; fixtures are disposable independent Git checkouts."""
import copy
import hashlib
import importlib.util
import json
import pathlib
import subprocess
import tempfile
import unittest
import zipfile
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'scripts/prepare_flutter_engine_linux.py'
if SCRIPT.exists():
    spec = importlib.util.spec_from_file_location('engine_builder', SCRIPT)
    builder = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(builder)
else:
    builder = None

PREFIX = 'engine/src/flutter/shell/platform/linux/'
FILES = ['fl_engine.cc', 'fl_engine_test.cc', 'fl_view.cc', 'fl_view_test.cc']


def git(root, *args):
    return subprocess.check_output(['git', '-C', str(root), *args], stderr=subprocess.STDOUT)


class EngineBuilderFixture(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(builder, 'Fail-closed engine builder is not implemented')
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = pathlib.Path(self.temp.name)
        self.repo = self.base / 'project'
        self.checkout = self.base / 'flutter'
        self.repo.mkdir()
        self.checkout.mkdir()
        git(self.checkout, 'init', '-q')
        git(self.checkout, 'config', 'user.email', 'fixture@example.invalid')
        git(self.checkout, 'config', 'user.name', 'Fixture')
        self.originals = {PREFIX + name: (name + '\noriginal\n').encode() for name in FILES}
        for path, content in self.originals.items():
            self.put(path, content)
        self.put('bin/internal/engine.version', b'e' * 40 + b'\n')
        self.put('unrelated.txt', b'clean\n')
        git(self.checkout, 'add', '.')
        git(self.checkout, 'commit', '-qm', 'fixture')
        self.lock = copy.deepcopy(json.loads((ROOT / 'scripts/flutter-engine-linux.lock.json').read_text()))
        self.lock['framework_revision'] = git(self.checkout, 'rev-parse', 'HEAD').decode().strip()
        self.lock['engine_revision'] = 'e' * 40
        self.lock['source_sha256'] = {p: hashlib.sha256(c).hexdigest() for p, c in self.originals.items()}
        for path in self.originals:
            self.put(path, self.originals[path].replace(b'original', b'patched'))
        patch = git(self.checkout, 'diff', '--no-ext-diff')
        for path, content in self.originals.items():
            self.put(path, content)
        self.patch = self.repo / self.lock['patch']
        self.patch.parent.mkdir(parents=True)
        self.patch.write_bytes(patch)
        self.lock['patch_sha256'] = hashlib.sha256(patch).hexdigest()
        self.save_lock()
        self.subject = builder.Builder(self.checkout, repository=self.repo)
        self.subject.tools.update(python3="/usr/bin/python3", ninja="/native/ninja", **{"xvfb-run": "/native/xvfb-run"})
        self.prereqs = mock.patch.object(builder.Builder, 'check_prerequisites')
        self.resources = mock.patch.object(builder.Builder, 'check_resources')
        self.prereqs.start()
        self.resources.start()
        self.addCleanup(mock.patch.stopall)

    def put(self, path, content):
        target = self.checkout / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)

    def save_lock(self):
        path = self.repo / 'scripts/flutter-engine-linux.lock.json'
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(self.lock))

class EngineBuilderTests(EngineBuilderFixture):
    def test_check_is_read_only_and_patch_checks(self):
        before = git(self.checkout, 'status', '--porcelain=v1')
        self.assertEqual(self.subject.check(), 'original')
        self.assertEqual(before, git(self.checkout, 'status', '--porcelain=v1'))
        self.assertFalse((self.checkout / 'engine/src/out').exists())
        git(self.checkout, 'apply', '--check', str(self.patch))

    def test_revision_mismatch(self):
        self.lock['framework_revision'] = '0' * 40
        self.save_lock()
        with self.assertRaisesRegex(builder.BuildError, 'revision'):
            self.subject.check()

    def test_engine_revision_mismatch(self):
        self.put('bin/internal/engine.version', b'wrong\n')
        with self.assertRaisesRegex(builder.BuildError, 'revision'):
            self.subject.check()

    def test_baseline_hash_mismatch(self):
        self.lock['source_sha256'][PREFIX + FILES[0]] = '0' * 64
        self.save_lock()
        with self.assertRaisesRegex(builder.BuildError, 'hash'):
            self.subject.check()

    def test_dirty_unrelated_file(self):
        self.put('unrelated.txt', b'dirty\n')
        with self.assertRaisesRegex(builder.BuildError, 'dirty'):
            self.subject.apply()
        self.assertEqual((self.checkout / (PREFIX + FILES[0])).read_bytes(), self.originals[PREFIX + FILES[0]])

    def test_staged_change_rejected(self):
        self.put(PREFIX + FILES[0], b'dirty\n')
        git(self.checkout, 'add', '.')
        with self.assertRaisesRegex(builder.BuildError, 'staged|dirty'):
            self.subject.check()

    def test_wrong_patch_scope(self):
        self.patch.write_text(self.patch.read_text().replace('fl_view_test.cc', 'other.cc'))
        with self.assertRaisesRegex(builder.BuildError, 'scope'):
            self.subject.apply()

    def test_plain_unified_patch(self):
        lines = self.patch.read_text().splitlines(keepends=True)
        self.patch.write_text(''.join(line for line in lines if not line.startswith(('diff --git ', 'index '))))
        self.lock['patch_sha256'] = hashlib.sha256(self.patch.read_bytes()).hexdigest()
        self.save_lock()
        self.assertEqual(self.subject.check(), 'original')
        self.assertEqual(self.subject.apply(), 'applied')

    def test_valid_scope_wrong_patch_digest(self):
        self.patch.write_bytes(self.patch.read_bytes().replace(b'+patched', b'+unexpected'))
        with self.assertRaisesRegex(builder.BuildError, 'digest'):
            self.subject.apply()
        self.assertEqual(git(self.checkout, 'diff'), b'')

    def test_product_dills_are_staged_from_expected_archive_members_only(self):
        release = self.subject.out / 'host_release'
        archive = release / 'zip_archives/flutter_patched_sdk_product.zip'
        archive.parent.mkdir(parents=True)
        self.put(builder.ICU, b'icu')
        with zipfile.ZipFile(archive, 'w') as bundle:
            for name in builder.PRODUCT_DILLS:
                bundle.writestr(f'flutter_patched_sdk_product/{name}', name)
            bundle.writestr('../unrelated.txt', 'unsafe')
        self.subject.prepare_local_engine(release)
        self.assertEqual((release / 'icudtl.dat').read_bytes(), b'icu')
        for name in builder.PRODUCT_DILLS:
            self.assertEqual((release / 'flutter_patched_sdk_product' / name).read_text(), name)
        self.assertFalse((self.subject.out / 'unrelated.txt').exists())

    def test_preexisting_variant_cannot_supply_stale_artifacts(self):
        self.subject.apply()
        (self.subject.out / 'host_release').mkdir(parents=True)
        with self.assertRaisesRegex(builder.BuildError, 'fresh|existing'):
            self.subject.build()
        self.assertFalse(self.subject.manifest.exists())

    def test_missing_patch_file_scope(self):
        sections = self.patch.read_text().split('diff --git ')
        self.patch.write_text('diff --git '.join(sections[:-1]))
        with self.assertRaisesRegex(builder.BuildError, 'scope'):
            self.subject.check()

    def test_idempotent_apply_validates_exact_content(self):
        self.assertEqual(self.subject.apply(), 'applied')
        first = git(self.checkout, 'diff')
        self.assertEqual(self.subject.apply(), 'applied')
        self.assertEqual(git(self.checkout, 'diff'), first)
        path = PREFIX + FILES[0]
        self.put(path, (self.checkout / path).read_bytes() + b'unrelated edit\n')
        with self.assertRaisesRegex(builder.BuildError, 'dirty|content'):
            self.subject.apply()

    def test_partial_patch_rejected(self):
        path = PREFIX + FILES[0]
        self.put(path, self.originals[path].replace(b'original', b'patched'))
        with self.assertRaisesRegex(builder.BuildError, 'partial|dirty'):
            self.subject.check()

    def test_repository_and_symlink_overlap_rejected(self):
        alias = self.base / 'alias'
        alias.symlink_to(self.repo, target_is_directory=True)
        for path in (self.repo, self.base, alias):
            with self.subTest(path=path), self.assertRaisesRegex(builder.BuildError, 'isolat|overlap'):
                builder.Builder(path, repository=self.repo).check()

    def test_shared_sdk_symlink_rejected(self):
        sdk = self.repo / '.tools/flutter'
        sdk.parent.mkdir()
        sdk.symlink_to(self.checkout, target_is_directory=True)
        with self.assertRaisesRegex(builder.BuildError, 'shared|isolat'):
            self.subject.check()

    def test_source_symlink_escape_rejected(self):
        target = self.checkout / (PREFIX + FILES[0])
        external = self.base / 'external'
        external.write_bytes(target.read_bytes())
        target.unlink()
        target.symlink_to(external)
        with self.assertRaisesRegex(builder.BuildError, 'symlink|isolat'):
            self.subject.check()

    def test_output_symlink_escape_rejected(self):
        (self.checkout / 'engine/src/out').symlink_to(self.repo, target_is_directory=True)
        with self.assertRaisesRegex(builder.BuildError, 'symlink|isolat'):
            self.subject.check()

    def test_missing_prerequisites_do_not_apply(self):
        self.prereqs.stop()
        with self.assertRaisesRegex(builder.BuildError, 'prerequisite|provision'):
            self.subject.apply()
        self.assertEqual(git(self.checkout, 'diff'), b'')

    def test_low_disk_rejected_without_mutation(self):
        self.resources.stop()
        usage = type('Usage', (), {'free': 14 * 1024 ** 3})()
        with mock.patch.object(builder.shutil, 'disk_usage', return_value=usage):
            with self.assertRaisesRegex(builder.BuildError, 'disk|GiB'):
                self.subject.apply()
        self.assertEqual(git(self.checkout, 'diff'), b'')

    def test_disk_floor_cannot_be_bypassed(self):
        with self.assertRaisesRegex(builder.BuildError, '40|minimum'):
            builder.Builder(self.checkout, repository=self.repo, min_free_gib=1).check()

    def test_build_requires_applied_patch(self):
        with self.assertRaisesRegex(builder.BuildError, 'apply'):
            self.subject.build()
        self.assertFalse(self.subject.manifest.exists())

    def test_build_failure_has_no_success_provenance(self):
        self.subject.apply()
        with mock.patch.object(self.subject, 'run_build_command', side_effect=builder.BuildError('build failed')):
            with self.assertRaisesRegex(builder.BuildError, 'build failed'):
                self.subject.build()
        self.assertFalse(self.subject.manifest.exists())

    def test_mock_commands_cannot_publish_success(self):
        self.subject.apply()
        with mock.patch.object(self.subject, 'run_build_command', return_value={}):
            with self.assertRaises(builder.BuildError):
                self.subject.build()
        self.assertFalse(self.subject.manifest.exists())

    def test_prior_manifest_blocks_rebuild_without_deleting(self):
        self.subject.apply()
        self.subject.manifest.parent.mkdir(parents=True, exist_ok=True)
        self.subject.manifest.write_text('old evidence')
        with self.assertRaisesRegex(builder.BuildError, 'manifest|provenance'):
            self.subject.build()
        self.assertEqual(self.subject.manifest.read_text(), 'old evidence')


class DependencyTests(EngineBuilderFixture):
    def setUp(self):
        super().setUp()
        self.prereqs.stop()
        mocked_which = mock.patch.object(builder.shutil, 'which', side_effect=lambda name: '/native/' + name)
        mocked_which.start()
        self.addCleanup(mocked_which.stop)
        for marker in (
            '.gclient', 'engine/src/.gn', 'engine/src/flutter/tools/gn',
            'engine/src/build/config/BUILDCONFIG.gn', builder.ICU,
            f'{builder.DART}/bin/snapshots/frontend_server_aot.dart.snapshot',
            'engine/src/build/linux/debian_bullseye_amd64-sysroot/usr/include/stdio.h',
        ):
            self.put(marker, b'fixture')
        for exe in (
            'third_party/ninja/ninja', 'engine/src/flutter/third_party/gn/gn',
            'engine/src/flutter/buildtools/linux-x64/clang/bin/clang',
            'engine/src/flutter/buildtools/linux-x64/clang/bin/clang++',
            f'{builder.DART}/bin/dart', f'{builder.DART}/bin/dartaotruntime',
        ):
            self.put(exe, b'fixture')
            (self.checkout / exe).chmod(0o755)
        self.deps = {}
        self.entries = {}
        for name in ('dart', 'skia', 'googletest'):
            relative = f'engine/src/flutter/third_party/{name}'
            self.deps[name] = relative
            stale = self.commit_dependency(relative, b'older')
            current = self.commit_dependency(relative, b'current')
            self.entries[relative] = 'https://example.invalid/' + name + '@' + current
            if name == 'googletest':
                self.stale = stale
                self.current = current
        self.lock['dependency_revisions'] = {
            p: url.rsplit('@', 1)[1] for p, url in self.entries.items() if p != self.deps['googletest']
        }
        self.write_deps({p: url for p, url in self.entries.items()})

    def commit_dependency(self, relative, content):
        path = self.checkout / relative
        path.mkdir(parents=True, exist_ok=True)
        if not (path / '.git').exists():
            git(path, 'init', '-q')
            git(path, 'config', 'user.email', 'fixture@example.invalid')
            git(path, 'config', 'user.name', 'Fixture')
        self.put(relative + '/BUILD.gn', content)
        git(path, 'add', 'BUILD.gn')
        git(path, 'commit', '-qm', 'fixture dependency')
        return git(path, 'rev-parse', 'HEAD').decode().strip()

    def write_deps(self, deps, extra=''):
        deps_bytes = f'deps = {deps!r}\n{extra}'.encode()
        self.put('DEPS', deps_bytes)
        git(self.checkout, 'add', 'DEPS')
        git(self.checkout, 'commit', '--allow-empty', '-qm', 'fixture pinned DEPS')
        self.lock['framework_revision'] = git(self.checkout, 'rev-parse', 'HEAD').decode().strip()
        self.lock['deps_sha256'] = hashlib.sha256(deps_bytes).hexdigest()
        self.store_entries()
        self.save_lock()

    def store_entries(self):
        self.put('.gclient_entries', f'entries = {self.entries!r}\n'.encode())

    def test_stale_head_and_generated_entry_do_not_override_pinned_deps(self):
        dependency = self.deps['googletest']
        git(self.checkout / dependency, 'checkout', '--detach', self.stale)
        self.entries[dependency] = 'https://example.invalid/googletest@' + self.stale
        self.store_entries()
        with self.assertRaisesRegex(builder.BuildError, 'revision mismatch.*googletest'):
            self.subject.check()
        self.assertFalse(self.subject.manifest.exists())


    def test_current_git_deps_accepted_even_with_stale_entries(self):
        dependency = self.deps['googletest']
        self.entries[dependency] = 'https://example.invalid/googletest@' + self.stale
        self.store_entries()
        status = git(self.checkout, 'status', '--porcelain=v1')
        self.assertEqual(self.subject.check(), 'original')
        self.assertEqual(self.subject.dependencies[dependency]['revision'], self.current)
        self.assertEqual(git(self.checkout, 'status', '--porcelain=v1'), status)
        self.assertFalse(self.subject.manifest.exists())

    def test_required_dependency_directory_without_repository_rejected(self):
        missing = 'engine/src/flutter/third_party/missing'
        (self.checkout / missing).mkdir()
        self.write_deps({**self.entries, missing: 'https://example.invalid/missing@' + 'f' * 40})
        with self.assertRaisesRegex(builder.BuildError, 'Missing independent.*missing'):
            self.subject.check()

    def test_required_dependency_without_immutable_pin_rejected(self):
        self.write_deps({**self.entries, self.deps['googletest']: 'https://example.invalid/gtest@main'})
        with self.assertRaisesRegex(builder.BuildError, 'missing immutable Git pin.*googletest'):
            self.subject.check()

    def test_dirty_dependency_rejected(self):
        self.put(self.deps['googletest'] + '/BUILD.gn', b'dirty')
        with self.assertRaisesRegex(builder.BuildError, 'Tracked dirty dependency.*googletest'):
            self.subject.check()

    def test_stale_lock_digest_rejected_even_for_clean_deps(self):
        self.lock['deps_sha256'] = '0' * 64
        self.save_lock()
        with self.assertRaisesRegex(builder.BuildError, 'Root DEPS digest mismatch'):
            self.subject.check()

    def test_unknown_condition_rejected_even_in_false_branch(self):
        self.write_deps({**self.entries, self.deps['googletest']: {
            'url': self.entries[self.deps['googletest']],
            'condition': 'host_os == "mac" and unknown_switch',
        }})
        with self.assertRaisesRegex(builder.BuildError, 'condition operand'):
            self.subject.check()

    def nested_dependency(self, manifest):
        parent = 'engine/src/flutter/third_party/vulkan-deps'
        child = parent + '/glslang/src'
        old = self.commit_dependency(child, b'older')
        pin = self.commit_dependency(child, b'current')
        parent_revision = self.commit_dependency(parent, b'parent')
        if manifest is not None:
            self.put(parent + '/DEPS', manifest.format(pin=pin).encode())
            git(self.checkout / parent, 'add', 'DEPS')
            git(self.checkout / parent, 'commit', '-qm', 'fixture nested DEPS')
            parent_revision = git(self.checkout / parent, 'rev-parse', 'HEAD').decode().strip()
        self.write_deps({**self.entries, parent: 'https://example.invalid/vulkan@' + parent_revision},
                        f'recursedeps = {[parent]!r}\n')
        return parent, child, old, pin

    def test_required_nested_git_pin_and_relative_paths(self):
        parent, child, old, pin = self.nested_dependency("""
vars = {{'base_git': 'https://example.invalid', 'rev': '{pin}', 'enabled': True}}
git_dependencies = 'SYNC'
use_relative_paths = True
deps = {{
  'glslang/src': {{'url': '{{base_git}}/glslang@{{rev}}', 'condition': 'enabled and host_os == "linux"'}},
  'not-required': {{'url': Var('base_git') + '/optional@' + Var('rev'), 'condition': 'host_os == "mac"'}},
}}
""")
        self.assertEqual(self.subject.check(), 'original')
        self.assertEqual(self.subject.dependencies[child]['revision'], pin)
        self.assertEqual(self.subject.dependencies[child]['manifest'], parent + '/DEPS')
        git(self.checkout / child, 'checkout', '--detach', old)
        with self.assertRaisesRegex(builder.BuildError, 'revision mismatch.*glslang/src'):
            self.subject.check()
        self.assertFalse(self.subject.manifest.exists())

    def test_required_nested_manifest_cannot_be_missing(self):
        self.nested_dependency(None)
        with self.assertRaisesRegex(builder.BuildError, 'Missing.*manifest.*vulkan-deps'):
            self.subject.check()

    def test_unknown_nested_manifest_syntax_fails_closed(self):
        self.nested_dependency('deps = {{}}\ndeps_os = {{}}\n')
        with self.assertRaisesRegex(builder.BuildError, 'Unsupported DEPS.*vulkan-deps.*deps_os'):
            self.subject.check()

    def test_unsupported_nested_git_dependency_mode_rejected(self):
        self.nested_dependency("deps = {{}}\ngit_dependencies = 'SUBMODULES'\n")
        with self.assertRaisesRegex(builder.BuildError, 'git_dependencies must be literal SYNC'):
            self.subject.check()

    def test_nested_manifest_not_read_from_modified_worktree(self):
        parent, _, _, _ = self.nested_dependency('deps = {{}}\n')
        git(self.checkout / parent, 'update-index', '--assume-unchanged', 'DEPS')
        self.put(parent + '/DEPS', b'unsupported = True\n')
        with self.assertRaisesRegex(builder.BuildError, 'manifest differs from pinned Git content'):
            self.subject.check()

    def test_reject_recursion_beyond_one_nested_level(self):
        self.nested_dependency("""
use_relative_paths = True
deps = {{'glslang/src': 'https://example.invalid/glslang@{pin}'}}
recursedeps = ['glslang/src']
""")
        with self.assertRaisesRegex(builder.BuildError, 'recursion beyond depth 1'):
            self.subject.check()


if __name__ == '__main__':
    unittest.main()
