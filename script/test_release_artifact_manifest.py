#!/usr/bin/env python3
"""Behavior tests for the Release artifact hand-off manifest."""
from __future__ import annotations

import os
import json
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("release_artifact_manifest.py")


class ReleaseArtifactManifestTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary_directory.name)
        self.manifest = self.root / ".build" / "release-artifact-manifest.json"
        self.bundle = self.root / "dist" / "RepoPress Studio.app"
        self.executable = self.bundle / "Contents" / "MacOS" / "PersonalSitePublisherMac"

        (self.root / "Sources" / "App").mkdir(parents=True)
        (self.root / "Packaging").mkdir()
        (self.root / "ShareExtension").mkdir()
        (self.root / "ShortcutExtension").mkdir()
        self.shared_package = self.root / "Shared" / "RepoPressCoreContracts" / "swift"
        (self.shared_package / "Sources" / "RepoPressCore").mkdir(parents=True)
        (self.shared_package / "Package.swift").write_text("// shared package\n")
        (self.shared_package / "Sources" / "RepoPressCore" / "Contract.swift").write_text("// shared source\n")
        (self.root / "script").mkdir()
        (self.bundle / "Contents" / "MacOS").mkdir(parents=True)
        (self.root / "Package.swift").write_text("// swift-tools-version: 6.0\n")
        (self.root / "Package.resolved").write_text("{}\n")
        (self.root / "Sources" / "App" / "main.swift").write_text("print(\"ok\")\n")
        (self.root / "Packaging" / "BuildVersion.xcconfig").write_text("MARKETING_VERSION = 1\n")
        (self.root / "ShareExtension" / "Info.plist").write_text("share\n")
        (self.root / "ShortcutExtension" / "Info.plist").write_text("shortcuts\n")
        (self.root / "script" / "build_and_run.sh").write_text("#!/usr/bin/env bash\n")
        (self.bundle / "Contents" / "Info.plist").write_text("plist\n")
        self.executable.write_text("binary\n")
        self.executable.chmod(0o755)

        environment = os.environ | {
            "GIT_AUTHOR_NAME": "Gate Test",
            "GIT_AUTHOR_EMAIL": "gate@example.invalid",
            "GIT_COMMITTER_NAME": "Gate Test",
            "GIT_COMMITTER_EMAIL": "gate@example.invalid",
        }
        subprocess.run(["git", "init", "-q", str(self.root)], check=True, env=environment)
        subprocess.run(["git", "-C", str(self.root), "add", "."], check=True, env=environment)
        subprocess.run(
            ["git", "-C", str(self.root), "commit", "-qm", "fixture"],
            check=True,
            env=environment,
        )
        self.run_manifest("create", check=True)

    def tearDown(self) -> None:
        self.temporary_directory.cleanup()

    def run_manifest(
        self,
        command: str,
        *arguments: str,
        check: bool = False,
        environment: dict[str, str] | None = None,
        checkout: Path | None = None,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                "python3",
                str(SCRIPT),
                command,
                "--root",
                str(checkout or self.root),
                "--manifest",
                str(self.manifest),
                *arguments,
            ],
            check=check,
            capture_output=True,
            text=True,
            env=environment,
        )

    def test_created_manifest_validates_without_drift(self) -> None:
        completed = self.run_manifest("validate")
        self.assertEqual(completed.returncode, 0, completed.stderr)

    def test_dirty_build_input_change_invalidates_manifest(self) -> None:
        (self.root / "Sources" / "App" / "main.swift").write_text("print(\"changed\")\n")

        completed = self.run_manifest("validate")

        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("build inputs changed", completed.stderr)

    def test_bundle_content_or_mode_change_invalidates_manifest(self) -> None:
        self.executable.chmod(0o644)

        completed = self.run_manifest("validate")

        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("artifact content digest changed", completed.stderr)

    def test_shared_package_changes_invalidate_manifest(self) -> None:
        for relative in ("Package.swift", "Sources/RepoPressCore/Contract.swift"):
            with self.subTest(relative=relative):
                path = self.shared_package / relative
                original = path.read_text()
                path.write_text(original + "// changed shared input\n")
                completed = self.run_manifest("validate")
                self.assertNotEqual(completed.returncode, 0)
                self.assertIn("build inputs changed", completed.stderr)
                path.write_text(original)

    def test_missing_shared_package_manifest_rejects_artifact(self) -> None:
        (self.shared_package / "Package.swift").unlink()
        completed = self.run_manifest("validate")
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("build input is missing: Shared/RepoPressCoreContracts/swift/Package.swift", completed.stderr)

    def test_shared_package_build_cache_does_not_invalidate_manifest(self) -> None:
        cache = self.shared_package / ".build"
        cache.mkdir()
        (cache / "generated-object.o").write_text("generated cache\n")
        completed = self.run_manifest("validate")
        self.assertEqual(completed.returncode, 0, completed.stderr)

    def prepare_launch_fixture(self):
        scripts = self.root / "script"
        shutil.copy2(SCRIPT, scripts / SCRIPT.name)
        for name in ("check_build_version.sh", "bundle_output_lock.sh"):
            shutil.copy2(SCRIPT.parent / name, scripts / name)
        (self.root / "Packaging/BuildVersion.xcconfig").write_text(
            "MARKETING_VERSION = 1.0\nCURRENT_PROJECT_VERSION = 1\n")
        info = {
            "CFBundleIdentifier": "com.jinfang.PersonalSitePublisherMac",
            "CFBundleExecutable": "PersonalSitePublisherMac",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
            "PersonalSitePublisherBuildConfiguration": "Release",
            "PersonalSitePublisherScreenshotCaptureBuild": False,
        }
        (self.bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        tools = self.root / "tools"
        tools.mkdir()
        self.calls = self.root / "tool-calls.txt"
        codesign = tools / "codesign"
        codesign.write_text(
            '#!/bin/sh\nprintf "codesign %s\\n" "$*" >> "$FIXTURE_CALLS"\n'
            'test "${FIXTURE_BAD_SIGNATURE:-0}" != 1 || exit 1\n'
            'if test "$1" = -d; then printf "%s" "${FIXTURE_ENTITLEMENTS:-}"; fi\n')
        codesign.chmod(0o755)
        swift = tools / "swift"
        swift.write_text('#!/bin/sh\necho swift >> "$FIXTURE_CALLS"\nexit 91\n')
        swift.chmod(0o755)
        pgrep = tools / "pgrep"
        pgrep.write_text('#!/bin/sh\nexit 1\n')
        pgrep.chmod(0o755)
        self.launch_environment = os.environ | {
            "CODESIGN_TOOL": str(codesign), "FIXTURE_CALLS": str(self.calls),
            "PATH": str(tools) + os.pathsep + os.environ["PATH"],
            "SWIFT_BUILD_HOME": str(self.root / "swift-home"),
        }
        # Keep the actual parsing, validation, build/fallback and locking path.
        # Replace only runtime dispatch: no GUI or shared app is ever touched.
        source = (SCRIPT.parent / "build_and_run.sh").read_text()
        source = source[:source.index('case "$MODE" in\n  run)')]
        source += '\nprepare_bundle_for_launch\necho fixture-launch-reached\n'
        (scripts / "build_and_run.sh").write_text(source)
        self.run_manifest("create", check=True)
        return info

    def run_launch_fixture(self, *, checkout=None, **environment):
        return subprocess.run(
            ["bash", str((checkout or self.root) / "script/build_and_run.sh"), "--release",
             "--launch-baseline", "--reuse-release-artifact"],
            env=self.launch_environment | environment, capture_output=True, text=True,
            timeout=20,
        )

    def test_release_launch_reuses_the_same_checkout_through_a_directory_alias(self):
        self.prepare_launch_fixture()
        with tempfile.TemporaryDirectory() as parent:
            alias = Path(parent) / "checkout alias"
            alias.symlink_to(self.root, target_is_directory=True)
            self.run_manifest("create", checkout=alias, check=True)
            payload = json.loads(self.manifest.read_text())
            self.assertEqual(Path(payload["bundle"]), self.bundle.resolve())
            self.assertEqual(Path(payload["executable"]), self.executable.resolve())
            self.run_manifest("validate", checkout=self.root.resolve(), check=True)
            result = self.run_launch_fixture(checkout=alias)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("reused validated Release artifact", result.stdout)
        self.assertIn("--verify --deep --strict", self.calls.read_text())
        self.assertNotIn("swift\n", self.calls.read_text())
        self.assertFalse(Path(str(self.bundle) + ".build-lock").exists())

    def test_release_launch_rejects_redirected_dist_before_verification_or_build(self):
        self.prepare_launch_fixture()
        dist = self.bundle.parent
        redirected = self.root / "other-output"
        dist.rename(redirected)
        dist.symlink_to(redirected, target_is_directory=True)
        result = self.run_launch_fixture()
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("requires the canonical", result.stderr)
        self.assertFalse(self.calls.exists())
        self.assertFalse(Path(str(self.bundle) + ".build-lock").exists())

    def test_verified_launch_reuses_bundle_without_build_or_mode_changes(self):
        self.prepare_launch_fixture()
        original = json.loads(self.manifest.read_text())["contentSHA256"]
        result = self.run_launch_fixture()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("fixture-launch-reached", result.stdout)
        self.assertNotIn("swift\n", self.calls.read_text())
        self.assertIn("--verify --deep --strict", self.calls.read_text())
        self.assertFalse(Path(str(self.bundle) + ".build-lock").exists())
        self.run_manifest("validate", check=True)
        self.assertEqual(json.loads(self.manifest.read_text())["contentSHA256"], original)

    def test_launch_validation_uses_custom_version_config_and_forwards_it(self):
        info = self.prepare_launch_fixture()
        custom_config = self.root / "Packaging/CustomVersion.xcconfig"
        custom_config.write_text(
            "MARKETING_VERSION = 2.0\nCURRENT_PROJECT_VERSION = 2\n")
        self.run_manifest("create", check=True)

        mismatch = self.run_manifest(
            "validate", "--for-launch", "--version-config", str(custom_config),
            environment=self.launch_environment,
        )
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn("application version differs", mismatch.stderr)
        self.run_manifest("validate", "--for-launch", environment=self.launch_environment, check=True)

        (self.bundle / "Contents/Info.plist").write_bytes(
            plistlib.dumps(info | {"CFBundleShortVersionString": "2.0", "CFBundleVersion": "2"})
        )
        self.run_manifest("create", check=True)
        matching = self.run_manifest(
            "validate", "--for-launch", "--version-config", str(custom_config),
            environment=self.launch_environment,
        )
        self.assertEqual(matching.returncode, 0, matching.stderr)

        result = self.run_launch_fixture(BUILD_VERSION_CONFIG=str(custom_config))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("fixture-launch-reached", result.stdout)
        # The fixture intentionally trims the final runtime dispatch, so inspect
        # the complete entrypoint for all three manifest validation call sites.
        build_script = (SCRIPT.parent / "build_and_run.sh").read_text()
        self.assertEqual(build_script.count("--version-config \"$VERSION_CONFIG\""), 3)

    def test_version_config_requires_launch_validation(self):
        self.prepare_launch_fixture()
        for command, arguments in (
            ("create", ("--version-config", str(self.root / "Packaging/BuildVersion.xcconfig"))),
            ("validate", ("--version-config", str(self.root / "Packaging/BuildVersion.xcconfig"))),
        ):
            with self.subTest(arguments=arguments):
                result = self.run_manifest(command, *arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("--version-config requires validate --for-launch", result.stderr)

    def test_stale_missing_or_unsigned_artifact_falls_back_before_launch(self):
        self.prepare_launch_fixture()
        original_manifest = self.manifest.read_bytes()
        source = self.root / "Sources/App/main.swift"
        original_source = source.read_bytes()
        original_binary = self.executable.read_bytes()
        for reason in ("source", "content", "missing", "signature", "sandbox"):
            with self.subTest(reason=reason):
                self.manifest.write_bytes(original_manifest)
                source.write_bytes(original_source)
                self.executable.write_bytes(original_binary)
                self.calls.write_text("")
                env = {}
                if reason == "source": source.write_text("changed")
                if reason == "content": self.executable.write_text("changed")
                if reason == "missing": self.manifest.unlink()
                if reason == "signature": env["FIXTURE_BAD_SIGNATURE"] = "1"
                if reason == "sandbox":
                    env["FIXTURE_ENTITLEMENTS"] = plistlib.dumps(
                        {"com.apple.security.app-sandbox": True}).decode()
                result = self.run_launch_fixture(**env)
                self.assertEqual(result.returncode, 91, result.stdout + result.stderr)
                self.assertIn("rebuilding normally", result.stderr)
                self.assertIn("swift\n", self.calls.read_text())
                self.assertNotIn("fixture-launch-reached", result.stdout)
                self.assertFalse(Path(str(self.bundle) + ".build-lock").exists())

    def test_preview_assets_require_pinned_bytes_and_notices(self):
        root = SCRIPT.parent.parent
        assets = root / "Sources/PersonalSitePublisherMac/Resources/BlockPreview"
        resources = self.root / "resources"
        shutil.copytree(assets, resources)
        command = ["python3", str(SCRIPT), "block-preview", "--root", str(root),
                   "--resources", str(resources), "--notices", str(assets)]
        subprocess.run(command, check=True)
        (resources / "katex.min.js").write_text("changed")
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("digest mismatch", result.stderr)

    def test_manifest_cannot_authorize_wrong_release_identity(self):
        info = self.prepare_launch_fixture()
        for key, value in (
            ("CFBundleIdentifier", "another.app"),
            ("PersonalSitePublisherBuildConfiguration", "Debug"),
            ("PersonalSitePublisherScreenshotCaptureBuild", True),
            ("CFBundleVersion", "2"),
        ):
            with self.subTest(key=key):
                (self.bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info | {key: value}))
                self.run_manifest("create", check=True)
                result = self.run_launch_fixture()
                self.assertEqual(result.returncode, 91, result.stdout + result.stderr)
                self.assertNotIn("fixture-launch-reached", result.stdout)

    def test_verified_launch_respects_existing_bundle_lock(self):
        self.prepare_launch_fixture()
        lock = Path(str(self.bundle) + ".build-lock")
        lock.mkdir()
        (lock / "owner").write_text("pid=0\ntoken=other-owner\n")
        result = self.run_launch_fixture()
        self.assertEqual(result.returncode, 73, result.stdout + result.stderr)
        self.assertTrue((lock / "owner").is_file())
        self.assertFalse(self.calls.exists())

    def test_release_launch_wrapper_requests_verified_reuse_only_for_release(self):
        scripts = self.root / "script"
        shutil.copy2(SCRIPT.parent / "check_launch_performance.sh", scripts)
        (scripts / "build_and_run.sh").write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
        for arguments, expected in (
            ([], ["--launch-baseline"]),
            (["--release"], ["--launch-baseline", "--release", "--reuse-release-artifact"]),
        ):
            result = subprocess.run(["bash", str(scripts / "check_launch_performance.sh"), *arguments],
                                    capture_output=True, text=True, check=True)
            self.assertEqual(result.stdout.splitlines(), expected)

    def test_explicit_signing_configuration_forces_normal_build(self):
        self.prepare_launch_fixture()
        result = self.run_launch_fixture(CODE_SIGN_IDENTITY="explicit-fixture-identity")
        self.assertEqual(result.returncode, 91, result.stdout + result.stderr)
        self.assertIn("explicit signing configuration", result.stderr)
        self.assertNotIn("fixture-launch-reached", result.stdout)

    def test_existing_bundle_lock_contract(self):
        result = subprocess.run(["bash", str(SCRIPT.parent / "test_build_and_run_lock.sh")],
                                capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_fallback_refreshes_manifest_and_next_launch_reuses_it(self):
        self.prepare_launch_fixture()
        script = self.root / "script/build_and_run.sh"
        source = script.read_text()
        start = source.index('if [[ "$REUSED_RELEASE_ARTIFACT" != "1" ]]; then\n')
        end_marker = 'fi # Normal build and packaging; verified artifact reuse bypasses this block.'
        end = source.index(end_marker, start) + len(end_marker)
        # Simulate only the expensive build, keeping the real fallback's
        # preparation, manifest creation, validation and next-run decision.
        source = (source[:start] + 'if [[ "$REUSED_RELEASE_ARTIFACT" != "1" ]]; then\n'
                  '  echo fixture-normal-build >> "$FIXTURE_CALLS"\nfi\n' + source[end:])
        script.write_text(source)
        self.manifest.unlink()
        first = self.run_launch_fixture()
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        self.assertIn("rebuilding normally", first.stderr)
        self.run_manifest("validate", check=True)
        second = self.run_launch_fixture()
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertIn("reused validated Release artifact", second.stdout)
        self.assertEqual(self.calls.read_text().splitlines().count("fixture-normal-build"), 1)



class CandidatePlanTests(unittest.TestCase):
    def setUp(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("candidate_artifact", SCRIPT)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        for relative in self.module.BUILD_INPUTS:
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.suffix:
                path.write_text("fixture")
            else:
                path.mkdir(exist_ok=True)
        (self.root / "script/release_artifact_manifest.py").write_text("fixture helper")
        (self.root / "Tests").mkdir()
        (self.root / "Tests/Test.swift").write_text("test v1")
        (self.root / ".build/checkouts/example").mkdir(parents=True)
        (self.root / ".build/tmp").mkdir()
        self.pin = {"revision": "fixture-revision", "version": "1.0.0"}
        (self.root / "Package.resolved").write_text(json.dumps({"pins": [{"identity": "example", "state": self.pin}]}))
        self.state = {"object": {"dependencies": [{"packageRef": {"identity": "example"}, "subpath": "example", "state": {"name": "sourceControlCheckout", "checkoutState": self.pin}}], "artifacts": []}}
        self.config = {"schemaVersion": 1, "bundleIdentifier": "com.jinfang.PersonalSitePublisherMac.exitrescue.test", "runDirectory": ".build/tmp/candidate"}
        self.save_state()

    def tearDown(self):
        self.temp.cleanup()

    def save_state(self):
        (self.root / ".build/workspace-state.json").write_text(json.dumps(self.state))

    def test_plan_is_read_only_and_explicit_about_cache_limits(self):
        from unittest.mock import patch
        with patch.object(Path, "mkdir", side_effect=AssertionError("write")), patch.object(Path, "write_text", side_effect=AssertionError("write")), patch.object(self.module.subprocess, "run", side_effect=AssertionError("process")), patch.object(self.module.subprocess, "check_output", side_effect=AssertionError("process")):
            plan = self.module.candidate_plan(self.root, self.config)
        self.assertFalse(plan["executionPermitted"])
        self.assertEqual(plan["dependencyGaps"], [])
        self.assertIn("not an isolated", plan["cacheScope"])
        self.assertNotIn("--disable-sandbox", plan["argv"])
        self.assertEqual(plan["argv"][-2:], ["--target", "PersonalSitePublisherMac"])
        self.assertFalse(plan["bundleCreated"])

    def test_absolute_parent_and_nested_checkout_paths_are_rejected(self):
        for subpath in [str(self.root / ".build/checkouts/example"), "../checkouts/example", "nested/example", "..", "example/", ""]:
            with self.subTest(subpath=subpath):
                self.state["object"]["dependencies"][0]["subpath"] = subpath
                self.save_state()
                self.assertTrue(self.module.candidate_dependency_gaps(self.root))

    def test_linked_checkout_and_parent_are_rejected(self):
        checkout = self.root / ".build/checkouts/example"
        checkout.rmdir()
        checkout.symlink_to(self.root / "Sources", target_is_directory=True)
        self.assertTrue(self.module.candidate_dependency_gaps(self.root))

    def test_malformed_dependency_state_fails_closed(self):
        for state in [{}, {"object": {"dependencies": [], "artifacts": []}}, {"object": {"dependencies": [None], "artifacts": []}}]:
            self.state = state
            self.save_state()
            self.assertTrue(self.module.candidate_dependency_gaps(self.root))

    def test_foreign_binary_artifact_rejected(self):
        self.state["object"]["artifacts"] = [{"path": str(self.root / "Sources"), "targetName": "fixture"}]
        self.save_state()
        self.assertTrue(self.module.candidate_dependency_gaps(self.root))

    def test_test_target_and_runner_digest_include_tests(self):
        for mode in [{"compileTarget": "PublishingAICoreTests"}, {"compileTestRunner": True}]:
            with self.subTest(mode=mode):
                config = self.config | mode
                before = self.module.candidate_plan(self.root, config)["sourceSHA256"]
                test = self.root / "Tests/Test.swift"
                test.write_text(test.read_text() + " changed")
                self.assertNotEqual(before, self.module.candidate_plan(self.root, config)["sourceSHA256"])

    def test_test_digest_tracks_added_and_removed_files(self):
        before = self.module.candidate_input_digest(self.root, True)
        extra = self.root / "Tests/Extra.swift"
        extra.write_text("new test")
        self.assertNotEqual(before, self.module.candidate_input_digest(self.root, True))
        extra.unlink()
        self.assertEqual(before, self.module.candidate_input_digest(self.root, True))

    def test_missing_tests_rejected_for_test_plan(self):
        (self.root / "Tests/Test.swift").unlink()
        (self.root / "Tests").rmdir()
        with self.assertRaises(ValueError):
            self.module.candidate_plan(self.root, self.config | {"compileTestRunner": True})

    def test_identity_scope_and_types_rejected(self):
        for override in [{"schemaVersion": True}, {"runDirectory": "/tmp/x"}, {"runDirectory": ".build/tmp/../x"}, {"bundleIdentifier": "com.jinfang.PersonalSitePublisherMac"}, {"compileTestRunner": 1}, {"compileTarget": "all"}, {"launch": True}]:
            with self.subTest(override=override), self.assertRaises(ValueError):
                self.module.candidate_plan(self.root, self.config | override)
        for config in [None, [], "x"]:
            with self.assertRaises(ValueError):
                self.module.candidate_plan(self.root, config)

    def test_candidate_cli_rejects_launch_validation_flags(self):
        config = self.root / "config.json"
        config.write_text(json.dumps(self.config))
        for flags in [["--for-launch"], ["--version-config", "fixture"]]:
            result = subprocess.run(["python3", "-B", str(SCRIPT), "candidate-plan", "--root", str(self.root), "--candidate-config", str(config), *flags], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
