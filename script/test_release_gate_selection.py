#!/usr/bin/env python3
"""Fail closed on the release gate's quick and tooling selection contracts."""

from __future__ import annotations

import json
import subprocess
import tempfile
import os
from pathlib import Path

from check_swift_module_boundaries import EXPECTED_PRODUCTION_TARGET_TYPES
from release_gate_runner import select_tooling_checks, tooling_changed_paths


ROOT = Path(__file__).resolve().parent.parent
GATE = ROOT / "script" / "check_release_gate.sh"
MANIFEST = ROOT / "script" / "release_checks.json"

EXCLUDED_QUICK_IDS = {
    "typography-tests",
    "build-version-tests",
    "cloud-signature-tests",
    "build-cache-manager-tests",
    "article-version-stamp-tests",
    "swift-format-lint-tests",
    "swift-safety-tests",
    "swift-module-boundaries-tests",
    "swift-module-build-benchmark-tests",
    "swift-tests-sharding-tests",
    "release-performance-tests",
    "release-performance-trace-tests",
    "ci-quality",
    "swift-tests",
    "test-isolation-tests",
    "localization-tests",
    "swift-coverage",
    "release-performance",
    "swift-module-build-benchmark",
    "swift-strict-build",
}

REQUIRED_QUICK_PRODUCT_IDS = {
    "ui-product-contract",
    "repository-source-boundary",
    "shared-repopress-source-lock",
    "signing-identity-consistency",
    "localization",
    "typography",
    "build-version",
    "swift-format-lint",
    "swift-safety",
    "swift-module-boundaries",
}


def fail(message: str) -> None:
    raise SystemExit(f"release gate selection test: {message}")


def listed_ids(mode: str, *options: str) -> set[str]:
    completed = subprocess.run(
        [str(GATE), mode, *options, "--list"],
        cwd=ROOT,
        text=True,
        capture_output=True,
        check=False,
    )
    if completed.returncode != 0:
        fail(
            f"{mode} list failed ({completed.returncode}): "
            f"{completed.stdout}{completed.stderr}"
        )
    ids: set[str] = set()
    for line in completed.stdout.splitlines():
        fields = line.split("\t", maxsplit=2)
        if len(fields) != 3 or not all(fields):
            fail(f"{mode} list emitted an invalid row: {line!r}")
        check_id = fields[0]
        if check_id in ids:
            fail(f"{mode} list emitted duplicate check: {check_id}")
        ids.add(check_id)
    return ids


def has_test_command(check: dict[str, object]) -> bool:
    command = check["command"]
    if not isinstance(command, list):
        fail(f"manifest command is not a list: {check.get('id')}")
    return any(Path(value).name.startswith("test_") for value in command if isinstance(value, str))


def test_tooling_dependency_selection(checks, policy):
    tooling = [check for check in checks if has_test_command(check)]
    ids = lambda selected: {check["id"] for check in selected}
    expected = {
        "script/check_accessibility.sh": {"ui-product-contract-tests"},
        "script/check_ui_product_contract.sh": {"ui-product-contract-tests"},
        "script/test_ui_product_contract.py": {"ui-product-contract-tests"},
        "script/check_swift_accessibility_fields.py": {"accessibility-field-tests", "ui-product-contract-tests"},
        "script/test_swift_accessibility_fields.py": {"accessibility-field-tests"},
        "script/test_release_artifact_manifest.py": {"release-artifact-manifest-tests"},
        "script/check_localization_gate.sh": {"localization-tests"},
        "script/sync_ui_localizations.py": {"localization-tests"},
        "script/test_sync_ui_localizations.py": {"localization-tests"},
        "script/verify_cloud_signature.py": {
            "cloud-signature-tests",
            "direct-release-package-tests",
        },
        "script/test_verify_cloud_signature.py": {
            "cloud-signature-tests",
            "direct-release-package-tests",
        },
        "script/manage_build_cache.py": {
            "build-cache-manager-tests",
            "swift-coverage-tests",
            "swift-tests-sharding-tests",
        },
        "script/test_manage_build_cache.py": {"build-cache-manager-tests"},
        "script/stamp_article_version.py": {"article-version-stamp-tests"},
        "script/test_stamp_article_version.py": {"article-version-stamp-tests"},
    }
    assert {path: set(value) for path, value in policy.items()} == expected
    for path, selected in expected.items():
        assert ids(select_tooling_checks(tooling, policy, {path})) == selected, path
    assert ids(select_tooling_checks(tooling, policy, set(expected))) == set.union(*expected.values())
    for changes in (None, set(), {"Sources/New.swift"}, {"Package.swift"},
                    {"script/release_gate_runner.py"}, {".github/workflows/tooling.yml"},
                    {"script/check_accessibility.sh", "unknown-file"}):
        assert select_tooling_checks(tooling, policy, changes) == tooling, changes
    for invalid in (None, {}, {"script/example.py": []}, {"script/example.py": ["unknown-check"]}):
        assert select_tooling_checks(tooling, invalid, {"script/example.py"}) == tooling
    with tempfile.TemporaryDirectory(prefix="tooling-diff-fixture-") as temporary:
        root = Path(temporary)
        env = os.environ | {"GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "test@example.invalid",
                            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "test@example.invalid"}
        def git(*arguments):
            return subprocess.check_output(["git", *arguments], cwd=root, env=env, stderr=subprocess.PIPE)
        git("init", "-q")
        (root / "known").write_text("before")
        git("add", "."); git("commit", "-qm", "fixture baseline")
        base = git("rev-parse", "HEAD").decode().strip()
        assert tooling_changed_paths(root, base) is None
        git("mv", "known", "renamed")
        git("commit", "-qm", "fixture rename")
        (root / "untracked").write_text("new input")
        (root / "renamed").write_text("local edit")
        (root / "staged").write_text("staged input")
        git("add", "staged")
        assert tooling_changed_paths(root, base) == {"known", "renamed", "untracked", "staged"}
        assert tooling_changed_paths(root, "missing-ref") is None
        assert tooling_changed_paths(root, "") is None
    # Run the actual CLI with a small complete manifest. This verifies that
    # dependency selection, executed checks, mode and sidecar evidence agree.
    with tempfile.TemporaryDirectory(prefix="tooling-cli-fixture-") as temporary:
        root = Path(temporary)
        scripts = root / "script"; scripts.mkdir()
        (scripts / "release_gate_runner.py").write_bytes((ROOT / "script/release_gate_runner.py").read_bytes())
        fixture_checks = []
        for name in ("one", "two"):
            (scripts / f"test_{name}.py").write_text('print("fixture passed")\n')
            fixture_checks.append({"id": name, "title": name, "source": ["script/reviewed.py"],
                                   "evidence": ["fixture"], "strictness": "always",
                                   "command": ["python3", f"script/test_{name}.py"]})
        (scripts / "release_checks.json").write_text(json.dumps({
            "schemaVersion": 2, "defaultTimeoutSeconds": 10, "checks": fixture_checks,
            "profiles": {"common": ["one", "two"], "direct": []},
            "toolingChangeDependencies": {"script/reviewed.py": ["one"]},
        }))
        (scripts / "reviewed.py").write_text("before")
        (root / ".gitignore").write_text(".build/\n")
        (root / "Packaging").mkdir()
        (root / "Packaging/BuildVersion.xcconfig").write_text(
            "MARKETING_VERSION = 1.0\nCURRENT_PROJECT_VERSION = 1\n")
        environment = os.environ | {"GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "test@example.invalid",
                                    "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "test@example.invalid",
                                    "SWIFT_BUILD_HOME": str(root / ".build/swift-home")}
        for arguments in (["init", "-q"], ["add", "."], ["commit", "-qm", "fixture"]):
            subprocess.run(["git", *arguments], cwd=root, env=environment, check=True, capture_output=True)
        (scripts / "reviewed.py").write_text("changed")
        for unknown, expected in ((False, {"one"}), (True, {"one", "two"})):
            if unknown: (root / "unknown-path").write_text("unknown")
            result_path = root / ".build/result.json"
            result = subprocess.run(["python3", str(scripts / "release_gate_runner.py"),
                                     "--tooling", "--changed-from", "HEAD", "--result-json", str(result_path)],
                                    cwd=root, env=environment, capture_output=True, text=True, timeout=30)
            assert result.returncode == 0, result.stdout + result.stderr
            payload = json.loads(result_path.read_text())
            selection = json.loads(result_path.with_name("result.selection.json").read_text())
            assert payload["mode"] == "selected"
            assert {check["id"] for check in payload["checks"]} == expected
            assert set(selection["selectedCheckIds"]) == expected
            assert selection["usedFullSuite"] == unknown
    full = subprocess.run([str(GATE), "--tooling", "--changed-from", "missing-ref", "--list"],
                          cwd=ROOT, capture_output=True, text=True, check=True)
    assert {line.split("\t")[0] for line in full.stdout.splitlines()} == ids(tooling)
    invalid = subprocess.run([str(GATE), "--quick", "--changed-from", "HEAD", "--list"],
                             cwd=ROOT, capture_output=True, text=True)
    assert invalid.returncode != 0 and "requires --tooling" in invalid.stderr


def test_quick_and_release_execution():
    """Real CLI, stub checks: quick starts no matrix; release still starts each once."""
    with tempfile.TemporaryDirectory(prefix="workflow-selection-fixture-") as temporary:
        root = Path(temporary).resolve()
        scripts = root / "script"
        scripts.mkdir()
        (scripts / "release_gate_runner.py").write_bytes(
            (ROOT / "script/release_gate_runner.py").read_bytes())
        (scripts / "fixture_check.py").write_text(
            'import json,os,sys\n'
            'from pathlib import Path\n'
            'p=Path("calls.jsonl")\n'
            'with p.open("a") as f: f.write(json.dumps({"id":sys.argv[1],'
            '"coverage":os.environ.get("SWIFT_TEST_ENABLE_COVERAGE"),'
            '"result":os.environ.get("SWIFT_COVERAGE_TEST_RESULT")})+"\\n")\n')
        ids = ["swift-coverage", "swift-tests", "fast", "release-performance",
               "swift-module-build-benchmark", "swift-strict-build"]
        checks = [{"id": name, "title": name, "source": ["fixture"],
                   "evidence": ["stub invocation only"], "strictness": "always",
                   "command": ["python3", "script/fixture_check.py", name]}
                  for name in ids]
        for check in checks:
            if check["id"] == "fast": check["groups"] = ["quick"]
            elif "performance" in check["id"] or "benchmark" in check["id"]:
                check["groups"] = ["performance"]
        (scripts / "release_checks.json").write_text(json.dumps({
            "schemaVersion": 2, "defaultTimeoutSeconds": 10, "checks": checks,
            "profiles": {"common": ids[:-1], "direct": [ids[-1]]},
        }))
        (root / "Packaging").mkdir()
        (root / "Packaging/BuildVersion.xcconfig").write_text(
            "MARKETING_VERSION = 1.0\nCURRENT_PROJECT_VERSION = 1\n")
        environment = os.environ | {"SWIFT_BUILD_HOME": str(root / ".build/swift-home")}
        for mode, expected in ((["--quick"], {"fast"}),
                               ([], set(ids) - {"release-performance", "swift-module-build-benchmark"}),
                               (["--profile", "direct"], set(ids))):
            calls_path = root / "calls.jsonl"
            calls_path.unlink(missing_ok=True)
            report_path = root / ".build/result.json"
            completed = subprocess.run(
                ["python3", str(scripts / "release_gate_runner.py"), *mode,
                 "--result-json", str(report_path)], cwd=root, env=environment,
                capture_output=True, text=True)
            report = json.loads(report_path.read_text())
            calls = [json.loads(line) for line in calls_path.read_text().splitlines()]
            assert {call["id"] for call in calls} == expected, calls
            assert len(calls) == len(expected), calls
            assert all(check["status"] == "passed" for check in report["checks"]), report
            if "--quick" in mode:
                assert completed.returncode == 0, completed.stderr
            else:
                assert completed.returncode == 0, completed.stderr
                if "--profile" in mode:
                    assert report["profile"] == "direct", report
                names = [call["id"] for call in calls]
                assert names.index("swift-tests") < names.index("swift-coverage"), names
                tests = next(call for call in calls if call["id"] == "swift-tests")
                coverage = next(call for call in calls if call["id"] == "swift-coverage")
                assert tests["coverage"] == "1", calls
                assert coverage["result"] == str(root / ".build/swift-test-shards/result.json"), calls
            print("fixture selection", mode or ["standard"], [call["id"] for call in calls])


def main() -> int:
    test_quick_and_release_execution()
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    checks = manifest.get("checks")
    profiles = manifest.get("profiles")
    if not isinstance(checks, list) or not isinstance(profiles, dict):
        fail("manifest must contain checks and profiles")
    test_tooling_dependency_selection(checks, manifest.get("toolingChangeDependencies"))

    checks_by_id: dict[str, dict[str, object]] = {}
    for check in checks:
        if not isinstance(check, dict) or not isinstance(check.get("id"), str):
            fail("manifest contains an invalid check")
        check_id = check["id"]
        if check_id in checks_by_id:
            fail(f"manifest contains duplicate check: {check_id}")
        checks_by_id[check_id] = check

    module_boundary_sources = checks_by_id["swift-module-boundaries"].get("source")
    if not isinstance(module_boundary_sources, list):
        fail("swift-module-boundaries sources must be a list")
    expected_module_sources = {
        f"Sources/{target}" for target in EXPECTED_PRODUCTION_TARGET_TYPES
    }
    missing_module_sources = expected_module_sources - set(module_boundary_sources)
    if missing_module_sources:
        fail(
            "swift-module-boundaries source metadata omits governed targets: "
            f"{sorted(missing_module_sources)}"
        )

    profile_ids: set[str] = set()
    for profile_name, ids in profiles.items():
        if not isinstance(profile_name, str) or not isinstance(ids, list):
            fail("manifest contains an invalid profile")
        profile_ids.update(ids)
    unprofiled_ids = set(checks_by_id) - profile_ids
    if unprofiled_ids:
        fail(f"manifest checks missing from profiles: {sorted(unprofiled_ids)}")

    quick_ids = listed_ids("--quick")
    tooling_ids = listed_ids("--tooling")
    expected_quick_ids = {
        check_id
        for check_id, check in checks_by_id.items()
        if "quick" in check.get("groups", []) and check.get("strictness") != "strict"
        and not has_test_command(check)
    }
    expected_tooling_ids = {
        check_id
        for check_id, check in checks_by_id.items()
        if has_test_command(check) and check.get("strictness") != "strict"
    }

    for profile in ("direct", "all"):
        missing = expected_tooling_ids - listed_ids("--profile", profile)
        if missing:
            fail(f"{profile} profile dropped declared tooling checks: {sorted(missing)}")
    if quick_ids != expected_quick_ids:
        fail(
            "quick selection differs from the manifest: "
            f"missing={sorted(expected_quick_ids - quick_ids)}, "
            f"unexpected={sorted(quick_ids - expected_quick_ids)}"
        )
    if tooling_ids != expected_tooling_ids:
        fail(
            "tooling selection differs from test-command coverage: "
            f"missing={sorted(expected_tooling_ids - tooling_ids)}, "
            f"unexpected={sorted(tooling_ids - expected_tooling_ids)}"
        )
    if "build-version-tests" not in tooling_ids:
        fail("version behavior tests must remain in tooling mode")
    included_excluded_ids = quick_ids & EXCLUDED_QUICK_IDS
    if included_excluded_ids:
        fail(f"quick selection retains tooling checks: {sorted(included_excluded_ids)}")
    missing_product_ids = REQUIRED_QUICK_PRODUCT_IDS - quick_ids
    if missing_product_ids:
        fail(f"quick selection lost product evidence: {sorted(missing_product_ids)}")
    if "release-gate-selection-tests" not in profiles.get("common", []):
        fail("selection contract test must remain in the common profile")
    if "release-gate-selection-tests" in quick_ids:
        fail("selection contract test must not run in quick mode")
    if "swift-strict-build" not in profiles.get("direct", []):
        fail("targeted strict build must remain available to the direct release profile")
    if "swift-strict-build" in profiles.get("common", []):
        fail("common profile must use swift-tests instead of a duplicate strict build")
    if "swift-tests" not in profiles.get("common", []):
        fail("common profile must retain the authoritative strict test inventory build")
    if "shared-repopress-source-lock" not in profiles.get("common", []):
        fail("common profile must retain the shared Swift source-lock check")
    if "swift-strict-build-tests" not in profiles.get("common", []):
        fail("strict-build contract test must remain in the common tooling profile")

    print(
        "release gate selection test: "
        f"quick={len(quick_ids)} tooling={len(tooling_ids)} profiles={len(profile_ids)} passed"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
