#!/usr/bin/env python3
"""Regression test for timeout, incremental output, and release artifact binding."""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent


def load_runner(path: Path) -> object:
    specification = importlib.util.spec_from_file_location("release_gate_runner_fixture", path)
    assert specification is not None and specification.loader is not None
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    return module


def check_linux_child_reaping(fixture: Path) -> None:
    script = fixture / "script"
    manifest_path = script / "release_checks.json"
    manifest = json.loads(manifest_path.read_text())
    check = next(item for item in manifest["checks"] if item["id"] == "standard")
    helper = script / "orphan.py"
    helper.write_text(
        """import os, signal, sys, time
from pathlib import Path

# A double fork leaves a short-lived process while the check is still running.
mode = sys.argv[1]
early = Path(mode + ".early")
bridge = os.fork()
if not bridge:
    os.setsid()
    if not os.fork():
        early.write_text(str(os.getpid()))
    os._exit(19)
os.waitpid(bridge, 0)
deadline = time.monotonic() + 2
while not early.exists() or not early.read_text() or Path("/proc", early.read_text()).exists():
    assert time.monotonic() < deadline, "orphan not collected during check"
    time.sleep(0.02)

# This child starts a new session and outlives the check, retaining stdout.
parent = os.getpid()
if not os.fork():
    os.setsid()
    if mode in ("timeout", "leak"):
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        time.sleep(12)
    while os.getppid() == parent:
        time.sleep(0.01)
    time.sleep(0.08)
    os._exit(23)
if mode == "timeout":
    time.sleep(12)
sys.exit(7 if mode == "failure" else 0)
""",
        encoding="utf-8",
    )
    for mode, status, code, forced in (
        ("normal", "passed", 0, False),
        ("failure", "failed", 7, False),
        ("timeout", "timed_out", 124, True),
        ("leak", "failed", 1, True),
    ):
        check["command"] = [sys.executable, "script/orphan.py", mode]
        check["timeoutSeconds"] = 3 if mode == "timeout" else 5
        manifest_path.write_text(json.dumps(manifest))
        result = fixture / ".build" / f"reaper-{mode}.json"
        completed = subprocess.run(
            [sys.executable, str(script / "release_gate_runner.py"), "--check", "standard",
             "--result-json", str(result)],
            cwd=fixture, text=True, capture_output=True, timeout=10,
        )
        assert completed.returncode == int(code != 0), (completed.stdout, completed.stderr)
        assert f"reaped 2 adopted children, forced={forced}" in completed.stdout, completed.stdout
        payload = json.loads(result.read_text())
        assert payload["runState"] == "complete", payload
        [actual] = payload["checks"]
        assert (actual["status"], actual["returnCode"]) == (status, code), actual
        if mode == "leak":
            assert "running descendants" in actual["executionError"], actual


def main() -> int:
    # An outer gate's real artifact never belongs to these synthetic fixtures.
    os.environ.pop("RELEASE_ARTIFACT_MANIFEST", None)
    synthetic_github_token = "ghp_" + "0" * 36
    bundle_revision = "1" * 40
    with tempfile.TemporaryDirectory(prefix="release-runner-contract.") as temporary:
        fixture = Path(temporary).resolve()
        script = fixture / "script"
        app = fixture / "dist" / "RepoPress Studio.app"
        executable = app / "Contents" / "MacOS" / "PersonalSitePublisherMac"
        resource = app / "Contents" / "Resources" / "fixture.txt"
        script.mkdir(parents=True)
        executable.parent.mkdir(parents=True)
        resource.parent.mkdir(parents=True)
        (fixture / "Packaging").mkdir()
        shutil.copy2(ROOT / "script" / "release_gate_runner.py", script / "release_gate_runner.py")
        shutil.copy2(ROOT / "script" / "release_gate_result.schema.json", script / "release_gate_result.schema.json")
        (fixture / "Packaging" / "BuildVersion.xcconfig").write_text(
            "MARKETING_VERSION = 2.4\nCURRENT_PROJECT_VERSION = 91\n",
            encoding="utf-8",
        )
        executable.write_bytes(b"fixture executable")
        resource.write_text("artifact payload\n", encoding="utf-8")
        (app / "Contents" / "Info.plist").write_bytes(
            plistlib.dumps(
                {
                    "CFBundleName": "RepoPress Studio",
                    "CFBundleDisplayName": "RepoPress Studio",
                    "CFBundleExecutable": "PersonalSitePublisherMac",
                    "CFBundleIdentifier": "com.jinfang.PersonalSitePublisherMac",
                    "CFBundleShortVersionString": "2.4",
                    "CFBundleVersion": "91",
                    "PersonalSitePublisherSourceRevision": bundle_revision,
                    "PersonalSitePublisherSourceState": "clean",
                }
            )
        )
        (script / "bytecode_helper.py").write_text("VALUE = 1\n", encoding="utf-8")
        (script / "package-ok.sh").write_text(
            "#!/bin/sh\n"
            "python3 -c \"import sys; sys.path.insert(0, 'script'); import bytecode_helper\"\n",
            encoding="utf-8",
        )
        (script / "timeout.sh").write_text("#!/bin/sh\nsleep 4\n", encoding="utf-8")
        (script / "failure.sh").write_text(
            "#!/bin/sh\n"
            f"printf 'token={synthetic_github_token} %s /Users/fixture/private /private/tmp/fixture\\n' "
            "\"$RELEASE_RUNNER_SECRET\"\n"
            "printf '%s\\n' '-----BEGIN RSA " "PRIVATE KEY-----' 'fixture-private-material' "
            "'-----END RSA PRIVATE KEY-----'\n"
            f"printf '%s\\n' 'ASIA{'1' * 16}' 'gho_{'2' * 28}'\n"
            "printf 'warning artifact.json\\n'\n"
            "yes x | head -c 70000\n"
            "exit 7\n",
            encoding="utf-8",
        )
        (script / "release_checks.json").write_text(
            json.dumps(
                {
                    "schemaVersion": 2,
                    "description": "fixture",
                    "defaultTimeoutSeconds": 1,
                    "profiles": {
                        "common": ["ui-runtime", "timeout", "failure", "standard", "strict"],
                        "direct": [],
                    },
                    "checks": [
                        {
                            "id": "ui-runtime",
                            "title": "Package fixture",
                            "groups": ["quick"],
                            "source": ["dist"],
                            "evidence": ["fixture app"],
                            "strictness": "always",
                            "command": ["bash", "script/package-ok.sh"],
                        },
                        {
                          "id": "timeout",
                            "title": "Timeout fixture",
                            "groups": ["quick"],
                            "source": ["script/timeout.sh"],
                            "evidence": ["timeout classification"],
                            "strictness": "always",
                          "command": ["bash", "script/timeout.sh"],
                        },
                        {
                            "id": "failure",
                            "title": "Redacted failure fixture",
                            "groups": ["quick"],
                            "source": ["script/failure.sh"],
                            "evidence": ["bounded redacted failure diagnostics"],
                            "strictness": "always",
                            "environment": {"RELEASE_RUNNER_SECRET": "fixture-environment-secret"},
                            "command": ["bash", "script/failure.sh"],
                        },
                        {
                            "id": "standard",
                            "title": "Standard fixture",
                            "source": ["script/package-ok.sh"],
                            "evidence": ["standard profile inclusion"],
                            "strictness": "standard",
                            "command": ["bash", "script/package-ok.sh"],
                        },
                        {
                            "id": "strict",
                            "title": "Strict fixture",
                            "source": ["script/package-ok.sh"],
                            "evidence": ["strict profile inclusion"],
                            "strictness": "strict",
                            "command": ["bash", "script/package-ok.sh"],
                        },
                    ],
                }
            ),
            encoding="utf-8",
        )
        (fixture / ".gitignore").write_text(".build/\n", encoding="utf-8")
        subprocess.run(["git", "init", "-q"], cwd=fixture, check=True)
        subprocess.run(["git", "add", "."], cwd=fixture, check=True)
        subprocess.run(
            [
                "git",
                "-c",
                "user.name=Release Fixture",
                "-c",
                "user.email=fixture@example.invalid",
                "commit",
                "-qm",
                "fixture",
            ],
            cwd=fixture,
            check=True,
        )
        direct_list = subprocess.run(
            [
                "python3",
                str(script / "release_gate_runner.py"),
                "--profile",
                "direct",
                "--list",
            ],
            cwd=fixture,
            text=True,
            capture_output=True,
            check=True,
        ).stdout
        assert "ui-runtime\talways\t" in direct_list, direct_list
        assert "standard\tstandard\t" in direct_list, direct_list
        assert "strict\tstrict\t" in direct_list, direct_list
        standard_list = subprocess.run(
            ["python3", str(script / "release_gate_runner.py"), "--list"],
            cwd=fixture,
            text=True,
            capture_output=True,
            check=True,
        ).stdout
        assert "standard\tstandard\t" in standard_list, standard_list
        assert "strict\tstrict\t" not in standard_list, standard_list
        explicit_strict_list = subprocess.run(
            [
                "python3",
                str(script / "release_gate_runner.py"),
                "--check",
                "strict",
                "--list",
            ],
            cwd=fixture,
            text=True,
            capture_output=True,
            check=True,
        ).stdout
        assert "strict\tstrict\t" in explicit_strict_list, explicit_strict_list
        result_path = fixture / ".build" / "result.json"
        quick_env = os.environ.copy()
        quick_env.pop("PYTHONDONTWRITEBYTECODE", None)
        process = subprocess.Popen(
            [
                "python3",
                str(script / "release_gate_runner.py"),
                "--quick",
                "--result-json",
                str(result_path),
            ],
            cwd=fixture,
            env=quick_env,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        partial = None
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if result_path.is_file():
                candidate = json.loads(result_path.read_text(encoding="utf-8"))
                if (
                    candidate.get("runState") == "partial"
                    and (candidate.get("activeCheck") or {}).get("id") == "timeout"
                ):
                    partial = candidate
                    break
            time.sleep(0.05)
        assert partial is not None, "runner did not incrementally persist the active timeout check"
        assert partial["summary"]["completedCheckCount"] == 1, partial
        runner = load_runner(script / "release_gate_runner.py")
        runner.validate_result_payload(partial)
        stdout, stderr = process.communicate(timeout=10)
        assert process.returncode == 1, (stdout, stderr)
        assert not (script / "__pycache__").exists(), "runner checks must not pollute script/__pycache__"

        payload = json.loads(result_path.read_text(encoding="utf-8"))
        assert payload["schemaVersion"] == 2, payload
        assert payload["runState"] == "complete", payload
        assert payload["startedAt"] <= payload["generatedAt"], payload
        assert payload["releaseIdentity"]["marketingVersion"] == "2.4", payload
        assert payload["releaseIdentity"]["buildNumber"] == "91", payload
        assert payload["releaseIdentity"]["sourceCommit"], payload
        assert payload["releaseIdentity"]["sourceDirty"] is False, payload
        timeout_result = next(item for item in payload["checks"] if item["id"] == "timeout")
        assert timeout_result["status"] == "timed_out", timeout_result
        assert timeout_result["returnCode"] == 124, timeout_result
        assert timeout_result["timeoutSeconds"] == 1, timeout_result
        assert timeout_result["diagnostics"]["logPath"].startswith(".build/"), timeout_result
        assert timeout_result["diagnostics"]["tail"], timeout_result
        failure_result = next(item for item in payload["checks"] if item["id"] == "failure")
        diagnostics = failure_result["diagnostics"]
        assert failure_result["status"] == "failed", failure_result
        assert failure_result["returnCode"] == 7, failure_result
        assert diagnostics["truncated"] is True, diagnostics
        assert diagnostics["capturedBytes"] <= 64 * 1024, diagnostics
        assert diagnostics["logPath"].startswith(".build/"), diagnostics
        log_path = fixture / diagnostics["logPath"]
        log_content = log_path.read_text(encoding="utf-8")
        assert len(log_content.encode("utf-8")) <= 64 * 1024 + 64, diagnostics
        assert hashlib.sha256(log_content.encode("utf-8")).hexdigest() == diagnostics["sha256"], diagnostics
        for forbidden in (
            "fixture-environment-secret",
            synthetic_github_token,
            "fixture-private-material",
            "ASIA" + "1" * 16,
            "gho_" + "2" * 28,
            "/Users/fixture",
            "/private/tmp/fixture",
        ):
            assert forbidden not in log_content, diagnostics
            assert forbidden not in diagnostics["tail"], diagnostics
        assert "<redacted" in log_content, diagnostics
        assert "warning artifact.json" in log_content, diagnostics
        assert next(item for item in payload["checks"] if item["id"] == "ui-runtime")["diagnostics"] is None
        runner.validate_result_payload(payload)

        malformed_payloads = []
        malformed_date = copy.deepcopy(payload)
        malformed_date["generatedAt"] = "not-a-date"
        malformed_payloads.append(malformed_date)
        malformed_timeout = copy.deepcopy(payload)
        malformed_timeout["checks"][0]["timeoutSeconds"] = -1
        malformed_payloads.append(malformed_timeout)
        malformed_return_code = copy.deepcopy(payload)
        malformed_return_code["checks"][0]["returnCode"] = "zero"
        malformed_payloads.append(malformed_return_code)
        malformed_status = copy.deepcopy(payload)
        malformed_status["checks"][0]["status"] = "unknown"
        malformed_payloads.append(malformed_status)
        missing_field = copy.deepcopy(payload)
        del missing_field["summary"]["passedCount"]
        malformed_payloads.append(missing_field)
        extra_field = copy.deepcopy(payload)
        extra_field["unexpected"] = True
        malformed_payloads.append(extra_field)
        incomplete_complete = copy.deepcopy(payload)
        incomplete_complete["summary"]["completedCheckCount"] -= 1
        malformed_payloads.append(incomplete_complete)
        for malformed in malformed_payloads:
            try:
                runner.validate_result_payload(malformed)
            except ValueError:
                pass
            else:
                raise AssertionError(f"malformed result was accepted: {malformed}")

        stable_complete = result_path.read_text(encoding="utf-8")
        invalid_result = copy.deepcopy(payload["checks"])
        invalid_result[0]["returnCode"] = "not-an-integer"
        try:
            runner.write_result_json(
                result_path,
                "quick",
                None,
                invalid_result,
                0,
                [],
                repository=payload["repository"],
                execution=payload["execution"],
                run_started_at=payload["startedAt"],
                run_state="complete",
                expected_check_count=len(invalid_result),
            )
        except ValueError:
            pass
        else:
            raise AssertionError("invalid complete result was written")
        assert result_path.read_text(encoding="utf-8") == stable_complete
        artifact = payload["artifacts"]["packagedApp"]
        assert artifact["status"] == "hashed", artifact
        assert artifact["identity"]["marketingVersion"] == "2.4", artifact
        assert artifact["identity"]["buildNumber"] == "91", artifact
        assert artifact["identity"]["sourceCommit"] == bundle_revision, artifact
        assert artifact["identity"]["sourceCommit"] != payload["repository"]["commit"], artifact
        assert artifact["identity"]["sourceDirty"] is False, artifact
        assert artifact["identity"]["versionMatchesConfiguration"] is True, artifact
        assert artifact["identity"]["buildMatchesConfiguration"] is True, artifact
        assert artifact["observedAt"], artifact
        if sys.platform == "linux" and not Path("/usr/bin/codesign").is_file():
            assert artifact["codeSignature"] == {
                "status": "tool_unavailable", "codeDirectory": None, "cdHash": None,
                "teamIdentifier": None, "authorities": [], "verified": None,
            }, artifact
        else:
            assert artifact["codeSignature"]["status"] in {"inspected", "inspection_failed"}, artifact
        paths = {entry["path"] for entry in artifact["content"]["entries"]}
        assert "Contents/MacOS/PersonalSitePublisherMac" in paths, artifact
        assert "Contents/Info.plist" in paths, artifact
        assert "Contents/Resources/fixture.txt" in paths, artifact
        assert len(artifact["content"]["treeSha256"]) == 64, artifact

        # Same version and build are insufficient to accept a stale signed
        # Direct bundle as evidence for the checkout under review.
        direct_result = [{"id": "direct-release-notarization-readiness", "status": "passed"}]
        saved_app_input = os.environ.get("DIRECT_DISTRIBUTION_APP_BUNDLE_PATH")
        os.environ["DIRECT_DISTRIBUTION_APP_BUNDLE_PATH"] = str(app)
        try:
            stale = runner.packaged_artifact_metadata(
                direct_result, "direct", payload["repository"], artifact["observedAt"],
            )
            assert stale["status"] == "identity_mismatch", stale
            assert stale["identity"]["sourceCommit"] == bundle_revision, stale
            assert "signed app source identity" in stale["error"], stale
            matching_repository = {**payload["repository"], "commit": bundle_revision}
            current = runner.packaged_artifact_metadata(
                direct_result, "direct", matching_repository, artifact["observedAt"],
            )
            assert current["status"] == "hashed", current
        finally:
            if saved_app_input is None:
                os.environ.pop("DIRECT_DISTRIBUTION_APP_BUNDLE_PATH", None)
            else:
                os.environ["DIRECT_DISTRIBUTION_APP_BUNDLE_PATH"] = saved_app_input

        # Local acceptance packages may coexist with the canonical output.
        # Only an explicitly selected, fully validated manifest disambiguates
        # them; neither the filename alone nor a stale manifest is sufficient.
        shutil.copy2(
            ROOT / "script/release_artifact_manifest.py",
            script / "release_artifact_manifest.py",
        )
        for directory in (
            "Sources", "ShareExtension", "ShortcutExtension",
            "Shared/RepoPressCoreContracts/swift/Sources",
        ):
            (fixture / directory).mkdir(parents=True, exist_ok=True)
        for filename in (
            "Package.swift", "Package.resolved", "script/build_and_run.sh",
            "Shared/RepoPressCoreContracts/swift/Package.swift",
        ):
            (fixture / filename).write_text("fixture build input\n")
        input_source = fixture / "Sources/fixture.swift"
        input_source.write_text("// fixture source\n")
        manifest = fixture / ".build/explicit-artifact.json"
        subprocess.run(
            ["python3", str(script / "release_artifact_manifest.py"), "create",
             "--root", str(fixture), "--manifest", str(manifest)],
            check=True, capture_output=True, text=True,
        )
        manifest_bytes = manifest.read_bytes()
        secondary = fixture / "dist/Retained Acceptance.app"
        secondary.mkdir()
        retained = secondary / "retained.txt"
        retained.write_text("unrelated acceptance evidence\n")

        def check_selection(
            name: str, explicit: Path | None, expected_status: str = "hashed",
        ) -> dict[str, object]:
            selected_result = fixture / f".build/{name}.json"
            environment = os.environ.copy()
            environment.pop("RELEASE_ARTIFACT_MANIFEST", None)
            if explicit is not None:
                environment["RELEASE_ARTIFACT_MANIFEST"] = str(explicit)
            completed = subprocess.run(
                ["python3", str(script / "release_gate_runner.py"), "--check", "ui-runtime",
                 "--result-json", str(selected_result)],
                cwd=fixture, env=environment, capture_output=True, text=True,
            )
            selected = json.loads(selected_result.read_text())
            diagnostic = (completed.returncode, completed.stdout, completed.stderr, selected)
            assert selected["runState"] == "complete", diagnostic
            passed = expected_status == "hashed"
            assert completed.returncode == (0 if passed else 1), diagnostic
            assert selected["summary"]["status"] == ("passed" if passed else "failed"), diagnostic
            assert selected["artifacts"]["packagedApp"]["status"] == expected_status, diagnostic
            if passed:
                assert not selected["blockers"], diagnostic
            else:
                blocker = "artifact is ambiguous" if expected_status == "ambiguous" else "identity mismatch"
                assert any(blocker in item for item in selected["blockers"]), diagnostic
            return selected

        ambiguous = check_selection("multiple-without-manifest", None, "ambiguous")
        assert ambiguous["artifacts"]["packagedApp"]["status"] == "ambiguous", ambiguous
        selected = check_selection("multiple-explicit-manifest", manifest)
        assert selected["summary"]["status"] == "passed", selected
        selected_app = selected["artifacts"]["packagedApp"]
        assert selected_app["appBundle"] == runner.evidence_path(app), selected_app
        assert selected_app["expectedAppBundle"] == runner.evidence_path(
            expected_bundle
        ) if "expected_bundle" in locals() else selected_app["expectedAppBundle"] is None or not str(selected_app["expectedAppBundle"]).startswith("/"), selected_app
        assert not str(selected_app["appBundle"]).startswith("/"), selected_app
        assert selected_app["provenance"] == "explicit-release-manifest", selected_app

        invalid = check_selection("missing-explicit-manifest", fixture / "missing.json", "identity_mismatch")
        assert invalid["artifacts"]["packagedApp"]["status"] == "identity_mismatch", invalid
        manifest.write_text("not JSON")
        invalid = check_selection("malformed-explicit-manifest", manifest, "identity_mismatch")
        assert invalid["artifacts"]["packagedApp"]["status"] == "identity_mismatch", invalid
        early_failure = invalid["artifacts"]
        runner.validate_packaged_artifact(early_failure, "complete")
        malformed_artifacts = []
        for key in ("identity", "codeSignature", "content"):
            partial_evidence = copy.deepcopy(early_failure)
            partial_evidence["packagedApp"][key] = {}
            malformed_artifacts.append(partial_evidence)
        missing_error = copy.deepcopy(early_failure)
        del missing_error["packagedApp"]["error"]
        malformed_artifacts.append(missing_error)
        for malformed in malformed_artifacts:
            try:
                runner.validate_packaged_artifact(malformed, "complete")
            except ValueError:
                pass
            else:
                raise AssertionError(f"incomplete identity failure was accepted: {malformed}")
        manifest.write_bytes(manifest_bytes)
        for field, value in (("bundle", str(secondary)), ("commit", "0" * 40)):
            edited = json.loads(manifest_bytes)
            edited[field] = value
            manifest.write_text(json.dumps(edited))
            invalid = check_selection(f"drifted-{field}-manifest", manifest, "identity_mismatch")
            assert invalid["artifacts"]["packagedApp"]["status"] == "identity_mismatch", invalid
            manifest.write_bytes(manifest_bytes)
        for changed_file in (resource, input_source):
            original = changed_file.read_bytes()
            changed_file.write_bytes(original + b"drift\n")
            invalid = check_selection(f"drifted-{changed_file.stem}", manifest, "identity_mismatch")
            assert invalid["artifacts"]["packagedApp"]["status"] == "identity_mismatch", invalid
            changed_file.write_bytes(original)
        assert retained.read_text() == "unrelated acceptance evidence\n"
        assert check_selection("restored-explicit-manifest", manifest)["summary"]["status"] == "passed"
        shutil.rmtree(secondary)

        # Regression: the historical executable-named bundle must not be
        # accepted as release evidence after build_and_run produces the
        # user-facing RepoPress Studio.app bundle.
        legacy_app = fixture / "dist" / "PersonalSitePublisherMac.app"
        app.rename(legacy_app)
        legacy_result_path = fixture / ".build" / "legacy-name-result.json"
        legacy_process = subprocess.run(
            [
                "python3",
                str(script / "release_gate_runner.py"),
                "--quick",
                "--result-json",
                str(legacy_result_path),
            ],
            cwd=fixture,
            text=True,
            capture_output=True,
            check=False,
        )
        assert legacy_process.returncode == 1, legacy_process.stderr
        legacy_payload = json.loads(legacy_result_path.read_text(encoding="utf-8"))
        assert legacy_payload["artifacts"]["packagedApp"]["status"] == "identity_mismatch", legacy_payload
        assert any("identity mismatch" in blocker for blocker in legacy_payload["blockers"]), legacy_payload
        legacy_app.rename(app)

        # Regression: a passing package check cannot hide a missing artifact.
        shutil.rmtree(app)
        missing_result_path = fixture / ".build" / "missing-artifact-result.json"
        missing_process = subprocess.run(
            [
                "python3",
                str(script / "release_gate_runner.py"),
                "--quick",
                "--result-json",
                str(missing_result_path),
            ],
            cwd=fixture,
            text=True,
            capture_output=True,
            check=False,
        )
        assert missing_process.returncode == 1, missing_process.stderr
        missing_payload = json.loads(missing_result_path.read_text(encoding="utf-8"))
        assert missing_payload["artifacts"]["packagedApp"]["status"] == "missing", missing_payload
        assert any("artifact is missing" in blocker for blocker in missing_payload["blockers"]), missing_payload

        # Regression: malformed bundle contents must be a blocker, never a
        # successful result with an absent content hash.
        app.mkdir(parents=True)
        (app / "Contents" / "MacOS").mkdir(parents=True)
        (app / "Contents" / "MacOS" / "PersonalSitePublisherMac").write_bytes(b"fixture executable")
        (app / "Contents" / "MacOS" / "PersonalSitePublisherMac").chmod(0o755)
        (app / "Contents" / "Info.plist").write_bytes(b"not-a-plist")
        unhashable_result_path = fixture / ".build" / "unhashable-artifact-result.json"
        unhashable_process = subprocess.run(
            [
                "python3",
                str(script / "release_gate_runner.py"),
                "--quick",
                "--result-json",
                str(unhashable_result_path),
            ],
            cwd=fixture,
            text=True,
            capture_output=True,
            check=False,
        )
        assert unhashable_process.returncode == 1, unhashable_process.stderr
        unhashable_payload = json.loads(unhashable_result_path.read_text(encoding="utf-8"))
        assert unhashable_payload["artifacts"]["packagedApp"]["status"] == "unhashable", unhashable_payload
        assert any("not hashable" in blocker for blocker in unhashable_payload["blockers"]), unhashable_payload

        if sys.platform == "linux":
            check_linux_child_reaping(fixture)

    print("release gate runner contract test: passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
