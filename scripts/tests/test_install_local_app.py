"""Filesystem fixtures for the local replacement tool. No app is launched."""

import importlib.util
import os
from types import SimpleNamespace
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("install_local_app",
                                              Path(__file__).resolve().parents[1] / "install-local-app.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class Interrupted(BaseException):
    """Simulate losing the caller before its cleanup gets a chance to run."""


def interrupt_install(path):
    raise Interrupted()


class ReplacementTests(unittest.TestCase):
    def setUp(self):
        fixture = tempfile.TemporaryDirectory(prefix="menu-bar-dock-install-", suffix=".noindex")
        self.addCleanup(fixture.cleanup)
        self.root = Path(fixture.name).resolve()
        self.installed = self.root / "Applications" / installer.APP
        self.source = self.root / "build.noindex" / installer.APP
        self.state = self.root / "state"
        self.journal = self.state / "transaction.json"
        self.temporary = self.root / "temporary"
        self.temporary.mkdir()
        self.make_app(self.installed, "old")
        self.make_app(self.source, "new")
        self.original = installer.directory_id(self.installed)
        self.assertIn(self.root, self.installed.parents)
        self.assertNotEqual(self.installed.parent, Path("/Applications"))
        self.stage_patch = patch.object(installer, "native_stage", side_effect=self.new_fixture_stage)
        self.stage_patch.start()
        self.addCleanup(self.stage_patch.stop)

    def new_fixture_stage(self, destination):
        self.assertEqual(destination, self.installed)
        return Path(tempfile.mkdtemp(dir=self.temporary))

    def make_app(self, path, version):
        path.mkdir(parents=True)
        (path / "Contents").mkdir()
        (path / "Contents/version").write_text(version)

    def read_version(self, bundle):
        return (bundle / "Contents/version").read_text()

    def replace(self, launch=lambda path: None, stopped=lambda: None, copy=installer.copy_bundle):
        installer.replace(self.source, self.installed, self.state, "b" * 40,
                          self.validate, launch, stopped, copy)

    def recover(self, stopped=lambda: None):
        installer.replace(None, self.installed, self.state, None, None, None, stopped, None)

    def validate(self, first, second):
        for path in (first, second):
            self.assertIn(self.root, path.parents)
            self.assertIn(self.read_version(path), ("old", "new"))

    def assert_restored(self):
        self.assertEqual(self.read_version(self.installed), "old")
        self.assertEqual(installer.directory_id(self.installed), self.original)
        self.assertFalse(self.journal.exists())
        self.assertEqual(list(self.temporary.iterdir()), [])

    def test_replacement_verifies_before_discarding_the_outgoing_app(self):
        def verify(path):
            self.assertEqual(self.read_version(path), "new")
            transaction = installer.Transaction.read(self.journal)
            stage, _, outgoing = transaction.owned_paths(path)
            self.assertNotIn(self.installed.parent, stage.parents)
            self.assertEqual(stage.stat().st_dev, self.installed.stat().st_dev)
            self.assertEqual(self.read_version(outgoing), "old")

        self.replace(verify)
        self.assertEqual(self.read_version(self.installed), "new")
        self.assertFalse(self.journal.exists())
        self.assertEqual(list(self.temporary.iterdir()), [])

    def test_failed_launch_restores_the_original_bundle(self):
        def fail(path):
            self.assertEqual(self.read_version(path), "new")
            raise installer.InstallError("launch failed")

        with self.assertRaisesRegex(installer.InstallError, "launch failed"):
            self.replace(fail)
        self.assert_restored()

    def test_interrupted_copy_is_reconciled_before_retry(self):
        def interrupt(source, staged, lock_fd):
            (staged / "partial").write_text("copy hasn't finished")
            raise Interrupted()

        with self.assertRaises(Interrupted):
            self.replace(copy=interrupt)
        self.assertTrue(self.journal.exists())
        self.replace()
        self.assertEqual(self.read_version(self.installed), "new")
        self.assertFalse(self.journal.exists())
        self.assertEqual(list(self.temporary.iterdir()), [])

    def test_interrupted_swap_preserves_pending_recovery_while_running(self):
        def running():
            raise installer.InstallError("still running")

        with self.assertRaises(Interrupted):
            self.replace(interrupt_install)
        self.assertEqual(self.read_version(self.installed), "new")
        with self.assertRaisesRegex(installer.InstallError, "still running"):
            self.recover(running)
        self.assertTrue(self.journal.exists())
        self.assertEqual(self.read_version(self.installed), "new")
        self.recover()
        self.assert_restored()

    def test_interrupted_verified_cleanup_keeps_the_new_app(self):
        remove_tree = installer.shutil.rmtree

        def remove_then_interrupt(path):
            remove_tree(path)
            raise Interrupted()

        with patch.object(installer.shutil, "rmtree", side_effect=remove_then_interrupt):
            with self.assertRaises(Interrupted):
                self.replace()
        self.assertTrue(installer.Transaction.read(self.journal).verified)
        self.recover()
        self.assertEqual(self.read_version(self.installed), "new")
        self.assertFalse(self.journal.exists())
        self.assertEqual(list(self.temporary.iterdir()), [])

    def test_missing_temporary_recovery_bundle_keeps_the_journal(self):
        with self.assertRaises(Interrupted):
            self.replace(interrupt_install)
        transaction = installer.Transaction.read(self.journal)
        stage, _, _ = transaction.owned_paths(self.installed)
        self.assertIn(self.root, stage.parents)
        installer.shutil.rmtree(stage)
        with self.assertRaisesRegex(installer.InstallError, "b" * 40):
            self.recover()
        self.assertEqual(self.read_version(self.installed), "new")
        self.assertTrue(self.journal.exists())

    def test_foreign_file_preserves_the_transaction_and_both_bundles(self):
        with self.assertRaises(Interrupted):
            self.replace(interrupt_install)
        transaction = installer.Transaction.read(self.journal)
        stage, payload, outgoing = transaction.owned_paths(self.installed)
        for directory in (stage, payload):
            foreign = directory / "foreign.txt"
            foreign.write_text("leave this alone")
            with self.assertRaisesRegex(installer.InstallError, "Unexpected ownership or contents"):
                self.recover()
            self.assertEqual(foreign.read_text(), "leave this alone")
            self.assertEqual(self.read_version(self.installed), "new")
            self.assertEqual(self.read_version(outgoing), "old")
            self.assertTrue(self.journal.exists())
            foreign.unlink()
        self.recover()
        self.assert_restored()

    def test_foreign_bundle_replacing_the_staged_app_is_preserved(self):
        with self.assertRaises(Interrupted):
            self.replace(interrupt_install)
        transaction = installer.Transaction.read(self.journal)
        _, _, staged = transaction.owned_paths(self.installed)
        moved = self.root / "previous-app"
        staged.rename(moved)
        self.make_app(staged, "foreign")
        with self.assertRaisesRegex(installer.InstallError, "Cannot reconcile"):
            self.recover()
        self.assertEqual(self.read_version(staged), "foreign")
        self.assertEqual(self.read_version(moved), "old")
        self.assertEqual(self.read_version(self.installed), "new")

    def test_live_lock_refuses_a_second_transaction(self):
        self.state.mkdir(mode=0o700)
        with (self.state / "lock").open("w") as lock:
            installer.fcntl.flock(lock, installer.fcntl.LOCK_EX)
            with self.assertRaisesRegex(installer.InstallError, "replacement is active"):
                self.replace()
        self.assert_restored()

    def test_copy_holds_the_lock_if_the_caller_exits(self):
        self.state.mkdir(mode=0o700)
        inherited_lock = None
        try:
            def interrupt(source, staged, lock_fd):
                nonlocal inherited_lock
                # A copied descriptor models ditto retaining the same lock after the caller exits.
                inherited_lock = os.dup(lock_fd)
                raise Interrupted()

            with self.assertRaises(Interrupted):
                self.replace(copy=interrupt)
            with self.assertRaisesRegex(installer.InstallError, "replacement is active"):
                self.recover()
        finally:
            if inherited_lock is not None:
                os.close(inherited_lock)
        self.recover()
        self.assert_restored()

    def test_no_safe_same_volume_fallback_leaves_the_app_in_place(self):
        real_stat = Path.stat

        def stat_with_cross_volume(path, *args, **kwargs):
            result = real_stat(path, *args, **kwargs)
            if path == self.temporary:
                return SimpleNamespace(st_mode=result.st_mode, st_dev=result.st_dev + 1)
            return result

        with (patch.object(installer, "native_stage", side_effect=installer.InstallError("native failed")),
              patch.object(installer.tempfile, "gettempdir", return_value=str(self.temporary)),
              patch.object(Path, "home", return_value=self.root / "fixture-home"),
              patch.object(Path, "stat", stat_with_cross_volume)):
            with self.assertRaisesRegex(installer.InstallError, "No safe temporary replacement"):
                self.replace()
        self.assert_restored()

    def test_native_failure_uses_a_unique_same_volume_fallback(self):
        with (patch.object(installer, "native_stage", side_effect=installer.InstallError("native failed")),
              patch.object(installer.tempfile, "gettempdir", return_value=str(self.temporary))):
            first = installer.stage_directory(self.installed)
            second = installer.stage_directory(self.installed)
        self.assertNotEqual(first, second)
        for stage in (first, second):
            self.assertEqual(stage.parent, self.temporary)
            self.assertEqual(stage.stat().st_dev, self.installed.stat().st_dev)
            stage.rmdir()

    def test_native_directory_is_outside_applications_and_on_the_destination_volume(self):
        # Only create and remove the empty, uniquely named Foundation directory. No fixture app is moved there.
        self.stage_patch.stop()
        with patch.object(installer.tempfile, "mkdtemp", side_effect=AssertionError("native allocation failed")):
            stage = installer.stage_directory(self.installed)
        try:
            self.assertEqual(stage.stat().st_dev, self.installed.stat().st_dev)
            self.assertTrue(installer.safe_location(stage, self.installed))
        finally:
            stage.rmdir()

    def test_unsafe_native_result_in_applications_is_ignored(self):
        unsafe = self.installed.parent / "native-result"
        unsafe.mkdir()
        with (patch.object(installer, "native_stage", return_value=unsafe),
              patch.object(installer.tempfile, "gettempdir", return_value=str(self.temporary))):
            first = installer.stage_directory(self.installed)
        self.assertEqual(first.parent, self.temporary)
        self.assertTrue(unsafe.is_dir())
        self.assertEqual(installer.directory_id(self.installed), self.original)


if __name__ == "__main__":
    unittest.main()
