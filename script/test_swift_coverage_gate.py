#!/usr/bin/env python3
"""Regression tests for target and changed-line Swift coverage enforcement."""

from __future__ import annotations

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from quality_gate_common import changed_lines, parse_unified_zero_diff


ROOT = Path(__file__).resolve().parent.parent
GATE = ROOT / "script" / "check_swift_coverage.py"


def load_gate_module() -> object:
    spec = importlib.util.spec_from_file_location("check_swift_coverage", GATE)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def run(*arguments: str, cwd: Path) -> None:
    subprocess.run(arguments, cwd=cwd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def baseline(target_b_minimum: float = 40, changed_minimum: float = 50) -> dict[str, object]:
    return {
        "schemaVersion": 2,
        "sourceLineCoveragePercentMinimum": 40,
        "sourceLineCoveragePercentMinimumByTarget": {"TargetA": 40, "TargetB": target_b_minimum},
        "changedExecutableSourceLineCoveragePercentMinimum": changed_minimum,
        "sourceFileLineMaximums": {
            "defaultMaximum": 600,
            "existingFileMaximums": {},
        },
        "swiftFormatWarningMaximums": {
            "sourcesByTarget": {"TargetA": 0, "TargetB": 0},
            "testsByTarget": {},
            "packageSwift": 0,
            "changedLines": 0,
        },
    }


def coverage_payload(root: Path, target_b_covered: int = 1) -> dict[str, object]:
    def entry(target: str, covered: int, segments: list[list[object]]) -> dict[str, object]:
        return {
            "filename": str(root / "Sources" / target / "Feature.swift"),
            "summary": {"lines": {"count": 2, "covered": covered}},
            "segments": segments,
        }

    return {
        "data": [{"files": [
            entry("TargetA", 1, [[1, 1, 1, True, True, False], [2, 1, 0, True, True, False], [3, 1, 0, False, False, False]]),
            entry("TargetB", target_b_covered, [[1, 1, 1, True, True, False], [2, 1, 0, True, True, False], [3, 1, 0, False, False, False]]),
            {
                "filename": str(root / "Tests" / "TargetATests" / "FeatureTests.swift"),
                "summary": {"lines": {"count": 99, "covered": 99}},
                "segments": [[1, 1, 1, True, True, False]],
            },
        ]}]}


def test_sharded_coverage_configuration_paths(gate: object) -> None:
    with tempfile.TemporaryDirectory(prefix="swift-coverage-configuration.") as temporary:
        root = Path(temporary).resolve()
        run_directory = root / "coverage-run"
        run_directory.mkdir()
        for configuration in ("debug", "release"):
            directory = root / ".build" / configuration
            binary = directory / "Fixture.xctest/Contents/MacOS/Fixture"
            binary.parent.mkdir(parents=True)
            binary.write_text("fixture binary\n")
            binary.chmod(0o755)
            (directory / "description.json").write_text(json.dumps({
                "builtTestProducts": [{"binaryPath": str(binary)}],
            }))
        for configuration in ("debug", "release"):
            coverage = {"runDirectory": str(run_directory)}
            if configuration == "debug":
                gate.set_sharded_coverage_artifacts(root, coverage)
            else:
                gate.set_sharded_coverage_artifacts(root, coverage, configuration=configuration)
            expected = root / ".build" / configuration
            assert coverage["configuration"] == configuration, coverage
            assert Path(coverage["testBinary"]).parents[3] == expected, coverage
            assert coverage["codecovDirectory"] == str(expected / "codecov"), coverage
        (root / ".build/release/description.json").unlink()
        try:
            gate.set_sharded_coverage_artifacts(
                root, {"runDirectory": str(run_directory)}, configuration="release"
            )
        except FileNotFoundError:
            pass
        else:
            raise AssertionError("missing Release artifacts fell back to Debug")
        try:
            gate.set_sharded_coverage_artifacts(root, {}, configuration="../debug")
        except gate.QualityGateError as error:
            assert "configuration" in str(error), error
        else:
            raise AssertionError("invalid coverage configuration was accepted")

        (root / "Package.swift").write_text("// fixture\n")
        runner = root / "script/run_swift_test_process.py"
        runner.parent.mkdir()
        runner.write_text("# initial runner\n")
        coverage = gate.prepare_sharded_coverage(root, root / ".build/swift-test-shards")
        runner.write_text("# changed while tests were running\n")
        try:
            gate.finish_sharded_coverage(root, coverage, {})
        except gate.QualityGateError as error:
            assert "inputs changed while collecting coverage" in str(error), error
        else:
            raise AssertionError("changed test runner was accepted during coverage collection")


def test_reused_coverage(gate: object) -> None:
    with tempfile.TemporaryDirectory(prefix="swift-coverage-reuse.") as temporary:
        fixture = Path(temporary).resolve()
        for relative, content in {
            "Package.swift": "// fixture build inputs\n",
            "Sources/TargetA/Feature.swift": "let value = 1\n",
            "Sources/TargetB/Feature.swift": "let value = 1\nlet other = 2\n",
            "Tests/TargetATests/FeatureTests.swift": "func testFeature() {}\n",
            "script/run_swift_test_process.py": "# fixture test runner\n",
            "script/run_swift_tests.sh": "# fixture test entrypoint\n",
            "script/check_swift_coverage.py": "# fixture coverage collector\n",
            "script/quality_gate_common.py": "# fixture gate helpers\n",
            "script/manage_build_cache.py": "# fixture build cache helper\n",
            "script/release_gate_runner.py": "# fixture release runner\n",
            "script/release_checks.json": "{}\n",
            "script/quality_baselines.json": "{}\n",
        }.items():
            path = fixture / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content)
        run("git", "init", "-q", cwd=fixture)
        run("git", "add", "Package.swift", "Sources", "Tests", "script", cwd=fixture)
        run("git", "-c", "user.name=gate", "-c", "user.email=gate@example.invalid", "commit", "-qm", "base", cwd=fixture)
        base = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=fixture, text=True).strip()
        (fixture / "Sources/TargetA/Feature.swift").write_text("let value = 2\nlet newValue = 3\n")
        run("git", "add", "Sources", cwd=fixture)
        run("git", "-c", "user.name=gate", "-c", "user.email=gate@example.invalid", "commit", "-qm", "candidate", cwd=fixture)
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=fixture, text=True).strip()
        baseline_path = fixture / "baseline.json"
        baseline_path.write_text(json.dumps(baseline(changed_minimum=100)))
        result_directory = fixture / ".build/swift-test-shards"
        artifacts = result_directory / "coverage/run-1"
        artifacts.mkdir(parents=True)
        coverage = artifacts / "coverage.json"
        coverage.write_text(json.dumps(coverage_payload(fixture)))
        description = artifacts / "description.json"
        description.write_text(json.dumps({"swiftCommands": {
            target: {"sources": [str(fixture / "Sources" / target / "Feature.swift")]}
            for target in ("TargetA", "TargetB")
        }}))
        report_path = result_directory / "result.json"
        report = {
            "schemaVersion": 1, "status": "passed", "returnCode": 0,
            "swiftTestConfiguration": "debug",
            "shards": [{"status": "passed", "coverageProfileCount": 1} for _ in range(2)],
            "coverage": {
                "schemaVersion": 1, "enabled": True, "status": "passed", "runID": "run-1",
                "configuration": "debug",
                "workspaceRoot": str(fixture), "sourceDigest": gate.coverage_source_digest(fixture),
                "collectedShardCount": 2, "profileCount": 2,
                "coverageJSON": str(coverage), "coverageJSONSHA256": gate.file_digest(coverage),
                "swiftBuildDescription": str(description),
                "swiftBuildDescriptionSHA256": gate.file_digest(description),
            },
        }
        report_path.write_text(json.dumps(report))
        result_path = fixture / "gate-result.json"
        marker = fixture / "unexpected-tool-invocation"
        forbidden_tool = fixture / "forbidden-tool"
        forbidden_tool.write_text('#!/bin/sh\ntouch "' + str(marker) + '"\nexit 94\n')
        forbidden_tool.chmod(0o755)
        environment = {key: value for key, value in os.environ.items() if key not in {
            "QUALITY_DIFF_BASE", "GITHUB_BASE_REF", "SWIFT_COVERAGE_TEST_RESULT",
            "SWIFT_COVERAGE_REQUIRE_DIFF_BASE", "SWIFT_TEST_CONFIGURATION",
        }}
        environment.update({"SWIFT_BIN": str(forbidden_tool), "XCRUN_BIN": str(forbidden_tool),
                            "SWIFT_COVERAGE_REQUIRE_DIFF_BASE": "1"})
        command = [sys.executable, str(GATE), "--root", str(fixture), "--baseline", str(baseline_path),
                   "--test-result", str(report_path), "--result-json", str(result_path)]

        def invoke(arguments: list[str], overrides: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
            return subprocess.run(command + arguments, env={**environment, **(overrides or {})},
                                  text=True, capture_output=True, check=False)

        # Committed PR changes must be compared to the pinned base, not clean HEAD.
        rejected = invoke(["--diff-base", base])
        assert rejected.returncode != 0 and "changed executable" in rejected.stderr, rejected.stderr
        measured = json.loads(result_path.read_text())
        assert measured["diffBase"] == base and measured["testedCommit"] == head, measured
        assert measured["coverageMode"] == "reused-test-run" and measured["reusedTestRunID"] == "run-1"
        assert measured["changedExecutableSourceLines"]["count"] == 2, measured
        assert measured["changedExecutableSourceLines"]["covered"] == 1, measured

        covered_payload = coverage_payload(fixture)
        covered_payload["data"][0]["files"][0]["summary"]["lines"]["covered"] = 2
        covered_payload["data"][0]["files"][0]["segments"][1][2] = 1
        coverage.write_text(json.dumps(covered_payload))
        report["coverage"]["coverageJSONSHA256"] = gate.file_digest(coverage)
        report_path.write_text(json.dumps(report))
        accepted = invoke(["--diff-base", base])
        assert accepted.returncode == 0, accepted.stderr
        assert invoke([], {"QUALITY_DIFF_BASE": base}).returncode == 0
        assert invoke(["--diff-base", "HEAD^"]).returncode == 0
        env_command = command[:command.index("--test-result")] + ["--diff-base", base]
        env_accepted = subprocess.run(env_command, env={**environment, "SWIFT_COVERAGE_TEST_RESULT": str(report_path)},
                                      text=True, capture_output=True, check=False)
        assert env_accepted.returncode == 0, env_accepted.stderr

        for arguments, overrides, message in (
            ([], {}, "explicit"),
            ([], {"GITHUB_BASE_REF": "HEAD^"}, "explicit"),
            (["--diff-base", "HEAD"], {}, "tested HEAD"),
            (["--diff-base", "missing-base"], {}, "invalid"),
            (["--diff-base", base], {"SWIFT_COVERAGE_REQUIRE_DIFF_BASE": "typo"}, "boolean"),
            (["--diff-base", base, "--coverage-json", str(coverage)], {}, "cannot be combined"),
            (["--diff-base", base, "--swift-build-description", str(description)], {}, "cannot be combined"),
        ):
            rejected = invoke(arguments, overrides)
            assert rejected.returncode != 0 and message in rejected.stderr, rejected.stderr

        mutations = [
            lambda value: value.update(status="failed"),
            lambda value: value.update(returnCode=1),
            lambda value: value.update(schemaVersion=0),
            lambda value: value.pop("swiftTestConfiguration"),
            lambda value: value.update(swiftTestConfiguration="release"),
            lambda value: value["coverage"].pop("configuration"),
            lambda value: value["coverage"].update(configuration="release"),
            lambda value: value.update(shards=[]),
            lambda value: value["shards"][0].update(status="pending"),
            lambda value: value["shards"][0].update(coverageProfileCount=0),
            lambda value: value["shards"][0].update(coverageProfileCount=True),
            lambda value: value["coverage"].update(enabled=False),
            lambda value: value["coverage"].update(status="collecting"),
            lambda value: value["coverage"].update(profileCount=1),
            lambda value: value["coverage"].update(collectedShardCount=1),
            lambda value: value["coverage"].pop("runID"),
            lambda value: value["coverage"].update(workspaceRoot="/another-workspace"),
            lambda value: value["coverage"].update(sourceDigest="stale"),
            lambda value: value["coverage"].pop("coverageJSON"),
            lambda value: value["coverage"].update(coverageJSON=str(artifacts / "missing.json")),
            lambda value: value["coverage"].update(coverageJSON=str(baseline_path)),
            lambda value: value["coverage"].update(coverageJSONSHA256="changed"),
            lambda value: value["coverage"].update(swiftBuildDescriptionSHA256="changed"),
        ]
        for mutate in mutations:
            altered = json.loads(json.dumps(report))
            mutate(altered)
            report_path.write_text(json.dumps(altered))
            rejected = invoke(["--diff-base", base])
            assert rejected.returncode != 0 and "cannot reuse test coverage" in rejected.stderr, rejected.stderr
        report_path.write_text("{")
        assert invoke(["--diff-base", base]).returncode != 0
        report_path.unlink()
        assert invoke(["--diff-base", base]).returncode != 0
        report_path.write_text(json.dumps(report))

        for relative in ("Package.swift", "Package.resolved", "Sources/TargetA/Feature.swift",
                         "Sources/TargetA/Added.swift", "Tests/TargetATests/FeatureTests.swift",
                         "Shared/RepoPressCoreContracts/swift/source-lock.json",
                         "script/run_swift_tests.sh", "script/run_swift_test_process.py",
                         "script/check_swift_coverage.py",
                         "script/quality_gate_common.py", "script/manage_build_cache.py",
                         "script/release_gate_runner.py", "script/release_checks.json",
                         "script/quality_baselines.json"):
            path = fixture / relative
            original = path.read_bytes() if path.exists() else None
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("// changed after tests\n")
            rejected = invoke(["--diff-base", base])
            assert rejected.returncode != 0 and "inputs no longer match" in rejected.stderr, rejected.stderr
            if original is None:
                path.unlink()
            else:
                path.write_bytes(original)
        runner = fixture / "script/run_swift_test_process.py"
        original_runner = runner.read_bytes()
        runner.unlink()
        rejected = invoke(["--diff-base", base])
        assert rejected.returncode != 0 and "inputs no longer match" in rejected.stderr, rejected.stderr
        runner.write_bytes(original_runner)
        for artifact in (coverage, description):
            original = artifact.read_bytes()
            artifact.write_text("{}")
            rejected = invoke(["--diff-base", base])
            assert rejected.returncode != 0 and "changed since the test run" in rejected.stderr, rejected.stderr
            artifact.write_bytes(original)
        assert invoke(["--diff-base", base]).returncode == 0
        assert not marker.exists(), "coverage reuse must never build, test, merge, or export again"


def test_automatic_coverage_collection(gate: object) -> None:
    """Exercise the CLI with a Python-only runner; never start Swift or LLVM."""
    with tempfile.TemporaryDirectory(prefix="swift-coverage-collection.") as temporary:
        fixture = Path(temporary).resolve()
        for relative in ("Package.swift", "Sources/TargetA/Feature.swift",
                         "Sources/TargetB/Feature.swift"):
            path = fixture / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("let value = 1\nlet other = 2\n")
        run("git", "init", "-q", cwd=fixture)
        run("git", "add", "Package.swift", "Sources", cwd=fixture)
        run("git", "-c", "user.name=gate", "-c", "user.email=gate@example.invalid",
            "commit", "-qm", "base", cwd=fixture)
        scripts = fixture / "script"
        scripts.mkdir()
        for name in (GATE.name, "quality_gate_common.py"):
            shutil.copy2(ROOT / "script" / name, scripts / name)
        calls_path = fixture / "runner-calls.jsonl"
        template_path = fixture / "runner-result.json"
        (scripts / "run_swift_test_process.py").write_text('''\
import json
import os
import sys
from pathlib import Path

root = Path(sys.argv[sys.argv.index("--root") + 1])
with (root / "runner-calls.jsonl").open("a") as calls:
    calls.write(json.dumps({"configuration": os.environ["SWIFT_TEST_CONFIGURATION"],
                            "coverage": os.environ["SWIFT_TEST_ENABLE_COVERAGE"],
                            "arguments": sys.argv[1:]}) + "\\n")
if os.environ.get("STUB_RUNNER_OUTCOME") == "failed":
    raise SystemExit(23)
report = json.loads((root / "runner-result.json").read_text())
configuration = os.environ["SWIFT_TEST_CONFIGURATION"]
report["swiftTestConfiguration"] = configuration
report["coverage"]["configuration"] = configuration
if os.environ.get("STUB_RUNNER_OUTCOME") == "mismatched-result":
    report["coverage"]["configuration"] = "release" if configuration == "debug" else "debug"
if os.environ.get("STUB_RUNNER_OUTCOME") == "incomplete-result":
    report["coverage"]["collectedShardCount"] = 0
(root / ".build/swift-test-shards/result.json").write_text(json.dumps(report))
''')
        result_directory = fixture / ".build/swift-test-shards"
        artifacts = result_directory / "coverage/run-1"
        artifacts.mkdir(parents=True)
        coverage_path = artifacts / "coverage.json"
        coverage_path.write_text(json.dumps(coverage_payload(fixture)))
        description_path = artifacts / "description.json"
        description_path.write_text(json.dumps({"swiftCommands": {
            target: {"sources": [str(fixture / "Sources" / target / "Feature.swift")]}
            for target in ("TargetA", "TargetB")
        }}))
        report = {
            "schemaVersion": 1, "status": "passed", "returnCode": 0,
            "swiftTestConfiguration": "debug",
            "shards": [{"status": "passed", "coverageProfileCount": 1}],
            "coverage": {
                "schemaVersion": 1, "enabled": True, "status": "passed", "runID": "run-1",
                "configuration": "debug", "workspaceRoot": str(fixture),
                "sourceDigest": gate.coverage_source_digest(fixture),
                "collectedShardCount": 1, "profileCount": 1,
                "coverageJSON": str(coverage_path),
                "coverageJSONSHA256": gate.file_digest(coverage_path),
                "swiftBuildDescription": str(description_path),
                "swiftBuildDescriptionSHA256": gate.file_digest(description_path),
            },
        }
        template_path.write_text(json.dumps(report))
        baseline_path = fixture / "baseline.json"
        baseline_path.write_text(json.dumps(baseline()))
        report_path = result_directory / "result.json"
        gate_result = fixture / "gate-result.json"
        environment = {key: value for key, value in os.environ.items() if key not in {
            "QUALITY_DIFF_BASE", "GITHUB_BASE_REF", "SWIFT_COVERAGE_TEST_RESULT",
            "SWIFT_COVERAGE_REQUIRE_DIFF_BASE", "SWIFT_TEST_CONFIGURATION",
            "STUB_RUNNER_OUTCOME",
        }}
        command = [sys.executable, "-B", str(scripts / GATE.name), "--root", str(fixture),
                   "--baseline", str(baseline_path), "--result-json", str(gate_result)]

        def invoke(configuration: str = "debug", *, explicit: bool = False,
                   outcome: str = "passed", extra: list[str] | None = None) -> subprocess.CompletedProcess[str]:
            calls_path.unlink(missing_ok=True)
            gate_result.unlink(missing_ok=True)
            return subprocess.run(
                command + (["--test-result", str(report_path)] if explicit else []) + (extra or []),
                env={**environment, "SWIFT_TEST_CONFIGURATION": configuration,
                     "STUB_RUNNER_OUTCOME": outcome}, text=True, capture_output=True, check=False,
            )

        # Same source and requested configuration reuse the complete measurement.
        for configuration in ("debug", "release"):
            matching = json.loads(json.dumps(report))
            matching["swiftTestConfiguration"] = configuration
            matching["coverage"]["configuration"] = configuration
            report_path.write_text(json.dumps(matching))
            accepted = invoke(configuration)
            assert accepted.returncode == 0, accepted.stderr
            assert not calls_path.exists(), "valid coverage must not start the runner"
            assert json.loads(gate_result.read_text())["coverageMode"] == "reused-test-run"

        # An automatically discovered missing/invalid result requests one collection.
        for configuration in ("debug", "release"):
            for invalid in (None, "{", {**report, "status": "failed"},
                            {**report, "coverage": {**report["coverage"], "sourceDigest": "stale"}},
                            {**report, "coverage": {**report["coverage"], "coverageJSONSHA256": "stale"}},
                            {**report, "coverage": {**report["coverage"], "collectedShardCount": 0}},
                            {**report, "swiftTestConfiguration": "other"}):
                if invalid is None:
                    report_path.unlink(missing_ok=True)
                else:
                    report_path.write_text(invalid if isinstance(invalid, str) else json.dumps(invalid))
                accepted = invoke(configuration)
                assert accepted.returncode == 0, accepted.stderr
                calls = [json.loads(row) for row in calls_path.read_text().splitlines()]
                assert calls == [{"configuration": configuration, "coverage": "1",
                                  "arguments": ["--root", str(fixture)]}], calls
                assert json.loads(gate_result.read_text())["coverageMode"] == "standalone"

        # Explicit failure and either configuration mismatch never fall back.
        for invalid in (None, "{", {**report, "status": "failed"},
                        {**report, "swiftTestConfiguration": "release"},
                        {**report, "coverage": {**report["coverage"], "configuration": "release"}}):
            if invalid is None:
                report_path.unlink(missing_ok=True)
            else:
                report_path.write_text(invalid if isinstance(invalid, str) else json.dumps(invalid))
            rejected = invoke(explicit=True)
            assert rejected.returncode != 0 and "cannot reuse test coverage" in rejected.stderr, rejected.stderr
            assert not calls_path.exists(), "explicit result failure must not start the runner"

        # A failed or invalid new collection is final; never start a second runner.
        for outcome in ("failed", "mismatched-result", "incomplete-result"):
            report_path.unlink(missing_ok=True)
            rejected = invoke("release", outcome=outcome)
            assert rejected.returncode != 0, rejected.stdout
            assert len(calls_path.read_text().splitlines()) == 1
            assert not gate_result.exists(), "failed collection must not emit passing gate evidence"
        report_path.unlink()
        rejected = invoke("invalid")
        assert rejected.returncode != 0 and "SWIFT_TEST_CONFIGURATION" in rejected.stderr, rejected.stderr
        assert not calls_path.exists()

        # Raw input remains an independent LLVM JSON contract.
        accepted = invoke("invalid", extra=["--coverage-json", str(coverage_path)])
        assert accepted.returncode == 0, accepted.stderr
        assert not calls_path.exists()
        assert json.loads(gate_result.read_text())["coverageMode"] == "provided-json"


def test_pr_workflow_contract() -> None:
    with tempfile.TemporaryDirectory(prefix="swift-coverage-workflow.") as temporary:
        fixture = Path(temporary)
        # Use the real checker and its existing source inputs, including public CI.
        shutil.copytree(ROOT / "script", fixture / "script", ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copytree(ROOT / ".github", fixture / ".github")
        command = ["bash", str(fixture / "script/check_ci_quality_workflow.sh")]
        accepted = subprocess.run(command, text=True, capture_output=True, check=False)
        assert accepted.returncode == 0, accepted.stderr
        step_name = "      - name: Enforce PR Swift coverage from the completed test run\n"
        for relative in (".github/workflows/quality.yml", "script/public-repository/quality.yml"):
            path = fixture / relative
            original = path.read_text()
            start = original.index(step_name)
            end = original.index("      - name:", start + len(step_name))
            step = original[start:end]
            for changed_step in (
                "",
                step.replace("if: github.event_name == 'pull_request'", "if: false"),
                step.replace("--check swift-coverage", "--check swift-format-lint"),
                step.replace("        run: |", "        continue-on-error: true\n        run: |"),
                step.replace("SWIFT_COVERAGE_TEST_RESULT: .build/swift-test-shards/result.json", "SWIFT_COVERAGE_TEST_RESULT: .build/other.json"),
                step.replace('SWIFT_COVERAGE_REQUIRE_DIFF_BASE: "1"', 'SWIFT_COVERAGE_REQUIRE_DIFF_BASE: "0"'),
            ):
                path.write_text(original[:start] + changed_step + original[end:])
                rejected = subprocess.run(command, text=True, capture_output=True, check=False)
                assert rejected.returncode != 0, f"PR coverage bypass accepted: {relative}: {changed_step}"
            for old, new in (
                ("SWIFT_TEST_ENABLE_COVERAGE:", "DISABLED_COVERAGE:"),
                ("github.event.pull_request.base.sha", "github.sha"),
            ):
                path.write_text(original.replace(old, new))
                rejected = subprocess.run(command, text=True, capture_output=True, check=False)
                assert rejected.returncode != 0, f"PR coverage input bypass accepted: {relative}: {new}"
            without_step = original[:start] + original[end:]
            job_start = without_step.index("  quality-quick:") if relative.startswith(".github") else 0
            insert_at = without_step.index(
                "      - name: Build strictly and run complete test inventory\n", job_start
            )
            path.write_text(without_step[:insert_at] + step + without_step[insert_at:])
            rejected = subprocess.run(command, text=True, capture_output=True, check=False)
            assert rejected.returncode != 0, f"coverage before tests accepted: {relative}"
            path.write_text(original)


        # Removing or conditionally disabling the explicit suite must not turn
        # the now-lightweight quick check into a silently incomplete CI lane.
        for relative, job in ((".github/workflows/quality.yml", "main-push-quick"),
                              (".github/workflows/quality.yml", "quality-quick"),
                              ("script/public-repository/quality.yml", "source-quality")):
            path = fixture / relative
            original = path.read_text()
            job_start = original.index("  " + job + ":") if relative.startswith(".github") else 0
            start = original.index(
                "      - name: Build strictly and run complete test inventory\n", job_start)
            end = original.index("      - name:", start + len("      - name:"))
            step = original[start:end]
            for changed in ("", step.replace("        run: |", "        if: false\n        run: |")):
                path.write_text(original[:start] + changed + original[end:])
                rejected = subprocess.run(command, text=True, capture_output=True, check=False)
                assert rejected.returncode != 0, f"complete CI behavior suite bypass accepted: {relative}: {job}"
            path.write_text(original)


def test_sharded_coverage_pruning_and_profraw_cleanup(gate: object) -> None:
    with tempfile.TemporaryDirectory(prefix="swift-coverage-prune.") as temporary:
        fixture = Path(temporary).resolve()
        source = fixture / "Sources/TargetA/Feature.swift"
        source.parent.mkdir(parents=True)
        source.write_text("let value = 1\n", encoding="utf-8")
        (fixture / "Package.swift").write_text("// stub\n", encoding="utf-8")

        output_dir = fixture / ".build/swift-test-shards"
        coverage_root = output_dir / "coverage"
        coverage_root.mkdir(parents=True)
        for index in range(4):
            stale = coverage_root / f"stale-run-{index}"
            stale.mkdir()
            (stale / "coverage.json").write_text("{}", encoding="utf-8")
            ts = 1_700_000_000 + index * 100
            os.utime(stale, (ts, ts))

        state = gate.prepare_sharded_coverage(fixture, output_dir)
        remaining = sorted(entry.name for entry in coverage_root.iterdir() if entry.is_dir())
        assert len(remaining) == gate.COVERAGE_RUN_RETENTION_LIMIT, remaining
        assert state["runID"] in remaining and "stale-run-3" in remaining, remaining
        assert "stale-run-0" not in remaining and "stale-run-1" not in remaining, remaining

        run_dir = Path(state["runDirectory"])
        raw_profile = run_dir / "shard-0001-attempt-1-000.profraw"
        raw_profile.write_bytes(b"fake-profraw")
        state["profiles"] = [str(raw_profile)]
        state["testBinary"] = str(fixture / "stub-test-binary")

        fake_xcrun = fixture / "fake-xcrun.sh"
        expected_json = json.dumps(coverage_payload(fixture))
        fake_xcrun.write_text(
            "#!/bin/sh\n"
            "if [ \"$1\" = \"llvm-profdata\" ]; then\n"
            "  while [ \"$#\" -gt 0 ]; do\n"
            "    if [ \"$1\" = \"-o\" ]; then shift; printf 'profdata' > \"$1\"; exit 0; fi\n"
            "    shift\n"
            "  done\n"
            "fi\n"
            f"printf '%s\\n' '{expected_json}'\n",
            encoding="utf-8",
        )
        fake_xcrun.chmod(0o755)
        gate.finish_sharded_coverage(fixture, state, {**os.environ, "XCRUN_BIN": str(fake_xcrun)})

        coverage_json = Path(state["coverageJSON"])
        assert coverage_json.is_file(), "coverage.json must be preserved"
        assert not raw_profile.exists(), "raw .profraw should be removed after export"
        assert not coverage_json.with_suffix(".profdata").exists(), "merged .profdata should be removed"


def main() -> int:
    # Each fixture owns its Git history and explicit comparison policy.
    for key in ("QUALITY_DIFF_BASE", "GITHUB_BASE_REF", "SWIFT_COVERAGE_TEST_RESULT",
                "SWIFT_COVERAGE_REQUIRE_DIFF_BASE", "SWIFT_TEST_CONFIGURATION"):
        os.environ.pop(key, None)
    gate = load_gate_module()
    test_sharded_coverage_configuration_paths(gate)
    test_sharded_coverage_pruning_and_profraw_cleanup(gate)
    test_reused_coverage(gate)
    test_automatic_coverage_collection(gate)
    test_pr_workflow_contract()
    assert not gate.meets_minimum(1, 15_000, 0.01)
    assert gate.meets_minimum(1, 10_000, 0.01)
    assert not gate.meets_minimum(19_999, 20_000, 100)
    assert gate.meets_minimum(20_000, 20_000, 100)

    assert parse_unified_zero_diff(
        "+++ b/Sources/A/F.swift\n@@ -2,2 +2,3 @@\n-x\n+y\n+z\n+++ b/Sources/A/G.swift\n@@ -1 +0,0 @@\n-x\n"
    ) == {"Sources/A/F.swift": {2, 3, 4}}
    interval_evidence = gate.executable_line_evidence(
        {
            "segments": [
                [1, 1, 3, True, True, False],
                [2, 10, 0, True, False, False],
                [4, 1, 0, False, False, False],
            ]
        }
    )
    assert interval_evidence == {1: True, 2: True, 3: False}, interval_evidence
    changed_covered, changed_count, _files, unmatched, no_executable = gate.changed_source_line_coverage(
        Path("/fixture"),
        {"Sources/TargetA/Feature.swift": {2, 3}},
        {Path("/fixture/Sources/TargetA/Feature.swift"): interval_evidence},
    )
    assert (changed_covered, changed_count) == (1, 2)
    assert unmatched == [] and no_executable == []

    compiled_declaration = Path("/fixture/Sources/TargetA/CompiledDeclaration.swift")
    changed_covered, changed_count, _files, unmatched, no_executable = gate.changed_source_line_coverage(
        Path("/fixture"),
        {"Sources/TargetA/CompiledDeclaration.swift": {1}},
        {},
        {compiled_declaration},
    )
    assert (changed_covered, changed_count) == (0, 0)
    assert unmatched == []
    assert no_executable == ["Sources/TargetA/CompiledDeclaration.swift"]

    with tempfile.TemporaryDirectory(prefix="swift-coverage-gate.") as temporary:
        fixture = Path(temporary)
        for target in ("TargetA", "TargetB"):
            path = fixture / "Sources" / target / "Feature.swift"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("let value = 1\n", encoding="utf-8")
        test_path = fixture / "Tests" / "TargetATests" / "FeatureTests.swift"
        test_path.parent.mkdir(parents=True)
        test_path.write_text("func testFeature() {}\n", encoding="utf-8")
        run("git", "init", "-q", cwd=fixture)
        run("git", "add", "Sources", "Tests", cwd=fixture)
        run("git", "-c", "user.name=gate", "-c", "user.email=gate@example.invalid", "commit", "-qm", "baseline", cwd=fixture)
        (fixture / "Sources" / "TargetA" / "Feature.swift").write_text("let value = 2\nlet newValue = 3\n", encoding="utf-8")
        # A changed Tests line must not enter the changed executable Sources denominator.
        test_path.write_text("func testFeature() { _ = 1 }\n", encoding="utf-8")

        coverage = fixture / "coverage.json"
        coverage.write_text(json.dumps(coverage_payload(fixture)), encoding="utf-8")
        baseline_path = fixture / "baseline.json"
        baseline_path.write_text(json.dumps(baseline()), encoding="utf-8")
        result_path = fixture / "result.json"
        command = ["python3", str(GATE), "--root", str(fixture), "--baseline", str(baseline_path),
                   "--coverage-json", str(coverage), "--result-json", str(result_path)]
        accepted = subprocess.run(command, text=True, capture_output=True, check=False)
        assert accepted.returncode == 0, accepted.stderr
        result = json.loads(result_path.read_text(encoding="utf-8"))
        assert result["sourceLines"]["count"] == 4 and result["targets"]["TargetA"]["count"] == 2, result
        assert result["sourceLines"]["meetsMinimum"] is True, result
        assert result["targets"]["TargetA"]["meetsMinimum"] is True, result
        assert result["changedExecutableSourceLines"]["covered"] == 1
        assert result["changedExecutableSourceLines"]["count"] == 2, result
        assert result["changedExecutableSourceLines"]["meetsMinimum"] is True, result
        assert result["changedExecutableSourceLines"]["unmatchedChangedSourceFiles"] == [], result
        assert result["changedExecutableSourceLines"]["noExecutableChangedLineFiles"] == [], result

        no_executable_path = fixture / "Sources" / "TargetA" / "Declarations.swift"
        no_executable_path.write_text("struct DeclarationOnly {}\n", encoding="utf-8")
        payload_with_declaration = coverage_payload(fixture)
        payload_with_declaration["data"][0]["files"].append(
            {
                "filename": str(no_executable_path),
                "summary": {"lines": {"count": 0, "covered": 0}},
                "segments": [[1, 1, 0, False, False, False]],
            }
        )
        coverage.write_text(json.dumps(payload_with_declaration), encoding="utf-8")
        declaration_accepted = subprocess.run(command, text=True, capture_output=True, check=False)
        assert declaration_accepted.returncode == 0, declaration_accepted.stderr
        declaration_result = json.loads(result_path.read_text(encoding="utf-8"))
        assert declaration_result["changedExecutableSourceLines"]["noExecutableChangedLineFiles"] == [
            "Sources/TargetA/Declarations.swift"
        ], declaration_result

        missing_path = fixture / "Sources" / "TargetA" / "Missing.swift"
        missing_path.write_text("let missingFromCoverage = true\n", encoding="utf-8")
        missing_rejected = subprocess.run(command, text=True, capture_output=True, check=False)
        assert missing_rejected.returncode != 0, missing_rejected.stdout
        assert "coverage JSON contains no file entry" in missing_rejected.stderr, missing_rejected.stderr
        missing_result = json.loads(result_path.read_text(encoding="utf-8"))
        assert missing_result["changedExecutableSourceLines"]["unmatchedChangedSourceFiles"] == [
            "Sources/TargetA/Missing.swift"
        ], missing_result
        missing_path.unlink()

        compiled_only_path = fixture / "Sources" / "TargetA" / "CompiledOnly.swift"
        compiled_only_path.write_text("struct CompiledOnly {}\n", encoding="utf-8")
        build_description = fixture / "description.json"
        build_description.write_text(
            json.dumps(
                {
                    "swiftCommands": {
                        "TargetA": {
                            "sources": [
                                str(fixture / "Sources" / "TargetA" / "Feature.swift"),
                                str(no_executable_path),
                                str(compiled_only_path),
                            ]
                        },
                        "TargetB": {
                            "sources": [str(fixture / "Sources" / "TargetB" / "Feature.swift")]
                        },
                    }
                }
            ),
            encoding="utf-8",
        )
        compiled_only_accepted = subprocess.run(
            command + ["--swift-build-description", str(build_description)],
            text=True,
            capture_output=True,
            check=False,
        )
        assert compiled_only_accepted.returncode == 0, compiled_only_accepted.stderr
        compiled_only_result = json.loads(result_path.read_text(encoding="utf-8"))
        assert compiled_only_result["changedExecutableSourceLines"]["unmatchedChangedSourceFiles"] == []
        assert "Sources/TargetA/CompiledOnly.swift" in compiled_only_result[
            "changedExecutableSourceLines"
        ]["noExecutableChangedLineFiles"]
        compiled_only_path.unlink()

        baseline_path.write_text(json.dumps(baseline(changed_minimum=100)), encoding="utf-8")
        uncovered = subprocess.run(command, text=True, capture_output=True, check=False)
        assert uncovered.returncode != 0 and "changed executable" in uncovered.stderr, uncovered.stderr

        baseline_path.write_text(json.dumps(baseline(target_b_minimum=60)), encoding="utf-8")
        target_failure = subprocess.run(command, text=True, capture_output=True, check=False)
        assert target_failure.returncode != 0 and "TargetB" in target_failure.stderr, target_failure.stderr

        invalid_base = subprocess.run(command + ["--diff-base", "does-not-exist"], text=True, capture_output=True, check=False)
        assert invalid_base.returncode != 0 and "invalid" in invalid_base.stderr, invalid_base.stderr

        invalid_schema = baseline()
        invalid_schema["schemaVersion"] = 1
        baseline_path.write_text(json.dumps(invalid_schema), encoding="utf-8")
        schema_failure = subprocess.run(command, text=True, capture_output=True, check=False)
        assert schema_failure.returncode != 0 and "schemaVersion" in schema_failure.stderr, schema_failure.stderr

        # A clean checkout can still compare committed work to an explicit local base.
        baseline_commit = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=fixture, text=True, capture_output=True, check=True
        ).stdout.strip()
        run("git", "add", "Sources", "Tests", cwd=fixture)
        run("git", "-c", "user.name=gate", "-c", "user.email=gate@example.invalid", "commit", "-qm", "changed", cwd=fixture)
        committed = changed_lines(fixture, baseline_commit)
        assert committed["Sources/TargetA/Feature.swift"] == {1, 2}, committed
        zero_sha_fallback = changed_lines(fixture, "0" * 40)
        assert zero_sha_fallback["Sources/TargetA/Feature.swift"] == {1, 2}, zero_sha_fallback
        untracked = fixture / "Sources" / "TargetA" / "Untracked.swift"
        untracked.write_text("let fresh = 1\nlet second = 2\n", encoding="utf-8")
        assert changed_lines(fixture, baseline_commit)["Sources/TargetA/Untracked.swift"] == {1, 2}

    print("swift coverage gate test: passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
