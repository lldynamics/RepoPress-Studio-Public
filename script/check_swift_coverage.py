#!/usr/bin/env python3
"""Run Swift tests with coverage and enforce a progressive Sources line baseline."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import uuid
from decimal import Decimal
from pathlib import Path

if __package__:
    from .quality_gate_common import (
        QualityGateError, changed_lines, load_quality_baseline, resolve_diff_base,
        target_directories, validate_target_mapping,
    )
else:
    from quality_gate_common import (
        QualityGateError, changed_lines, load_quality_baseline, resolve_diff_base,
        target_directories, validate_target_mapping,
    )


ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BASELINES = ROOT / "script" / "quality_baselines.json"


def fail(message: str) -> None:
    print(f"swift coverage gate: {message}", file=sys.stderr)
    raise SystemExit(1)


def coverage_files(payload: dict[str, object], root: Path) -> list[dict[str, object]]:
    data = payload.get("data")
    if not isinstance(data, list) or not data or not isinstance(data[0], dict):
        fail("coverage JSON does not contain LLVM coverage data")
    files = data[0].get("files")
    if not isinstance(files, list):
        fail("coverage JSON does not contain a files list")
    source_root = (root / "Sources").resolve()
    result: list[dict[str, object]] = []
    for item in files:
        if not isinstance(item, dict) or not isinstance(item.get("filename"), str):
            continue
        try:
            raw_filename = Path(item["filename"])
            filename = (raw_filename if raw_filename.is_absolute() else root / raw_filename).resolve()
            filename.relative_to(source_root)
        except (OSError, ValueError):
            continue
        copy = dict(item)
        copy["_resolvedFilename"] = filename
        result.append(copy)
    if not result:
        fail("coverage JSON contains no executable lines under Sources")
    return result


def summary_line_counts(item: dict[str, object]) -> tuple[int, int]:
    summary = item.get("summary")
    lines = summary.get("lines") if isinstance(summary, dict) else None
    count = lines.get("count") if isinstance(lines, dict) else None
    covered = lines.get("covered") if isinstance(lines, dict) else None
    if not isinstance(count, int) or isinstance(count, bool) or not isinstance(covered, int) or isinstance(covered, bool):
        fail("coverage JSON file lacks integer summary.lines count and covered values")
    return covered, count


def executable_line_evidence(item: dict[str, object]) -> dict[int, bool]:
    """Expand executable LLVM segment intervals into covered/uncovered source lines."""
    segments = item.get("segments")
    if not isinstance(segments, list):
        fail("coverage JSON file lacks LLVM segments required for changed-line coverage")
    parsed_segments: list[tuple[int, int, int, bool, bool, bool]] = []
    previous_position: tuple[int, int] | None = None
    for segment in segments:
        if not isinstance(segment, list) or len(segment) < 6:
            fail("coverage JSON contains an invalid LLVM segment")
        line, column, executions, has_count, is_region_entry, is_gap = segment[:6]
        if (
            not isinstance(line, int)
            or isinstance(line, bool)
            or line < 1
            or not isinstance(column, int)
            or isinstance(column, bool)
            or column < 1
            or not isinstance(executions, int)
            or isinstance(executions, bool)
            or executions < 0
            or not isinstance(has_count, bool)
            or not isinstance(is_region_entry, bool)
            or not isinstance(is_gap, bool)
        ):
            fail("coverage JSON contains an invalid LLVM segment value")
        position = (line, column)
        if previous_position is not None and position <= previous_position:
            fail("coverage JSON LLVM segments must be in strictly increasing source order")
        parsed_segments.append((line, column, executions, has_count, is_region_entry, is_gap))
        previous_position = position

    evidence: dict[int, bool] = {}
    for index, (line, _column, executions, has_count, _region_entry, is_gap) in enumerate(parsed_segments):
        if has_count and not is_gap:
            if index + 1 == len(parsed_segments):
                fail("coverage JSON active LLVM segment has no terminating boundary")
            next_line, next_column, *_rest = parsed_segments[index + 1]
            # A next boundary at column 1 begins a new line; otherwise its line
            # still contains code governed by the current segment interval.
            final_line = next_line - 1 if next_column == 1 else next_line
            for executable_line in range(line, final_line + 1):
                evidence[executable_line] = evidence.get(executable_line, False) or executions > 0
    return evidence


def percent(covered: int, count: int) -> float:
    return round((covered / count) * 100, 2) if count else 100.0


def meets_minimum(covered: int, count: int, minimum_percent: float) -> bool:
    """Compare the exact ratio; rounded percentages are presentation-only."""
    if count == 0:
        return True
    return (
        Decimal(covered) * Decimal(100)
        >= Decimal(count) * Decimal(str(minimum_percent))
    )


def source_coverage_by_target(
    payload: dict[str, object], root: Path
) -> tuple[dict[str, dict[str, object]], dict[Path, dict[int, bool]]]:
    by_target: dict[str, dict[str, object]] = {}
    evidence_by_path: dict[Path, dict[int, bool]] = {}
    source_root = (root / "Sources").resolve()
    for item in coverage_files(payload, root):
        filename = item["_resolvedFilename"]
        assert isinstance(filename, Path)
        relative = filename.relative_to(source_root)
        target = relative.parts[0]
        covered, count = summary_line_counts(item)
        bucket = by_target.setdefault(target, {"covered": 0, "count": 0})
        bucket["covered"] = int(bucket["covered"]) + covered
        bucket["count"] = int(bucket["count"]) + count
        evidence_by_path[filename] = executable_line_evidence(item)
    for bucket in by_target.values():
        bucket["percent"] = percent(int(bucket["covered"]), int(bucket["count"]))
    return by_target, evidence_by_path


def compiled_source_paths_from_build_description(
    description_path: Path, root: Path
) -> set[Path]:
    """Return package Sources that SwiftPM proved were inputs to this build."""
    try:
        payload = json.loads(description_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot load SwiftPM build description {description_path}: {error}")
    commands = payload.get("swiftCommands")
    if not isinstance(commands, dict):
        fail(f"SwiftPM build description has no swiftCommands map: {description_path}")

    source_root = (root / "Sources").resolve()
    compiled: set[Path] = set()
    for command in commands.values():
        if not isinstance(command, dict):
            fail(f"SwiftPM build description contains an invalid Swift command: {description_path}")
        sources = command.get("sources")
        if not isinstance(sources, list) or not all(isinstance(item, str) for item in sources):
            fail(f"SwiftPM build description contains invalid Swift sources: {description_path}")
        for raw_source in sources:
            source = Path(raw_source)
            resolved = (source if source.is_absolute() else root / source).resolve()
            try:
                resolved.relative_to(source_root)
            except ValueError:
                continue
            if resolved.suffix == ".swift":
                compiled.add(resolved)
    if not compiled:
        fail(f"SwiftPM build description contains no package Sources inputs: {description_path}")
    return compiled


def changed_source_line_coverage(
    root: Path,
    changed: dict[str, set[int]],
    evidence_by_path: dict[Path, dict[int, bool]],
    compiled_source_paths: set[Path] | None = None,
) -> tuple[int, int, list[dict[str, object]], list[str], list[str]]:
    covered = 0
    count = 0
    files: list[dict[str, object]] = []
    unmatched_files: list[str] = []
    no_executable_line_files: list[str] = []
    for relative, lines in sorted(changed.items()):
        parts = Path(relative).parts
        if (
            len(parts) < 3
            or parts[0] != "Sources"
            or not relative.endswith(".swift")
            or not lines
        ):
            continue
        source_path = (root / relative).resolve()
        evidence = evidence_by_path.get(source_path)
        if evidence is None:
            # LLVM omits declaration/import-only files from its coverage map.
            # Treat them as non-executable only when this exact SwiftPM build
            # independently proves that the file was a compiler input.
            if compiled_source_paths is not None and source_path in compiled_source_paths:
                no_executable_line_files.append(relative)
            else:
                unmatched_files.append(relative)
            continue
        executable = sorted(line for line in lines if line in evidence)
        file_covered = sum(1 for line in executable if evidence[line])
        covered += file_covered
        count += len(executable)
        if executable:
            files.append({"path": relative, "covered": file_covered, "count": len(executable), "lines": executable})
        else:
            no_executable_line_files.append(relative)
    return covered, count, files, unmatched_files, no_executable_line_files


def file_digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def coverage_source_digest(root: Path) -> str:
    """Bind reusable measurements to the complete local build/test inputs."""
    paths = {root / "Package.swift"}
    for relative in (
        "Package.resolved", "Shared/RepoPressCoreContracts/swift/Package.swift",
        "Shared/RepoPressCoreContracts/swift/Package.resolved",
        "Shared/RepoPressCoreContracts/swift/source-lock.json",
        # These files choose, execute, or collect the instrumented test run.
        # A previous run cannot prove the behavior of a changed test pipeline.
        "script/run_swift_tests.sh", "script/run_swift_test_process.py", "script/check_swift_coverage.py",
        "script/quality_gate_common.py", "script/manage_build_cache.py",
        "script/release_gate_runner.py", "script/release_checks.json",
        "script/quality_baselines.json",
    ):
        path = root / relative
        if path.is_file():
            paths.add(path)
    for relative in (
        "Sources", "Tests", "Shared/RepoPressCoreContracts/swift/Sources",
        "Shared/RepoPressCoreContracts/swift/Tests",
    ):
        paths.update(path for path in (root / relative).rglob("*") if path.is_file())
    digest = hashlib.sha256()
    for path in sorted(paths):
        digest.update(path.relative_to(root).as_posix().encode("utf-8") + b"\0")
        digest.update(file_digest(path).encode("ascii") + b"\0")
    return digest.hexdigest()


COVERAGE_RUN_RETENTION_LIMIT = 2


def prune_stale_coverage_runs(
    output_directory: Path, *, keep_names: set[str] | None = None, retain: int = COVERAGE_RUN_RETENTION_LIMIT
) -> int:
    coverage_root = output_directory / "coverage"
    if not coverage_root.is_dir() or coverage_root.is_symlink():
        return 0
    resolved_root = coverage_root.resolve()
    if not resolved_root.is_relative_to(output_directory.resolve()):
        return 0
    protected = keep_names or set()
    candidates = [
        entry for entry in coverage_root.iterdir()
        if entry.is_dir() and not entry.is_symlink() and entry.name not in protected
    ]
    candidates.sort(key=lambda item: item.stat().st_mtime, reverse=True)
    removed = 0
    for stale in candidates[max(0, retain):]:
        if stale.resolve().parent == resolved_root:
            shutil.rmtree(stale, ignore_errors=True)
            removed += 1
    return removed


def prepare_sharded_coverage(root: Path, output_directory: Path) -> dict[str, object]:
    run_id = str(uuid.uuid4())
    directory = output_directory / "coverage" / run_id
    if not directory.resolve().is_relative_to(output_directory.resolve()):
        raise QualityGateError("coverage output directory escapes the test result directory")
    prune_stale_coverage_runs(output_directory, keep_names={run_id}, retain=COVERAGE_RUN_RETENTION_LIMIT - 1)
    directory.mkdir(parents=True)
    return {
        "schemaVersion": 1, "enabled": True, "status": "collecting", "runID": run_id,
        "workspaceRoot": str(root.resolve()), "sourceDigest": coverage_source_digest(root),
        "runDirectory": str(directory), "profiles": [], "profileCount": 0,
        "collectedShardCount": 0,
    }


def set_sharded_coverage_artifacts(
    root: Path, coverage: dict[str, object], *, configuration: str = "debug"
) -> None:
    if configuration not in {"debug", "release"}:
        raise QualityGateError("coverage configuration must be debug or release")
    description = (root / ".build" / configuration / "description.json").resolve()
    payload = json.loads(description.read_text(encoding="utf-8"))
    products = payload.get("builtTestProducts")
    if not isinstance(products, list) or len(products) != 1:
        raise QualityGateError("coverage requires exactly one native SwiftPM test product")
    product = products[0]
    raw_binary = product.get("binaryPath") if isinstance(product, dict) else None
    if not isinstance(raw_binary, str) or not raw_binary:
        raise QualityGateError("coverage build description is missing the test binary")
    binary = Path(raw_binary).resolve()
    build_root = (root / ".build").resolve()
    if (
        not description.is_relative_to(build_root) or not binary.is_relative_to(build_root)
        or not binary.is_file() or not os.access(binary, os.X_OK)
        or binary.parent.name != "MacOS" or binary.parent.parent.name != "Contents"
        or binary.parents[2].suffix != ".xctest"
        or binary.parents[3] != description.parent
    ):
        raise QualityGateError("coverage test product does not match this native build directory")
    copied_description = Path(str(coverage["runDirectory"])) / "description.json"
    codecov_directory = description.parent / "codecov"
    if codecov_directory.resolve().parent != description.parent:
        raise QualityGateError("coverage raw-profile directory escapes this native build")
    shutil.copy2(description, copied_description)
    coverage.update({
        "configuration": configuration,
        "testBinary": str(binary), "codecovDirectory": str(codecov_directory),
        "swiftBuildDescription": str(copied_description),
        "swiftBuildDescriptionSHA256": file_digest(copied_description),
    })


def clear_sharded_coverage_profiles(coverage: dict[str, object]) -> None:
    # SwiftPM also clears this directory; do it explicitly so missing output
    # cannot accidentally reuse profiles from an earlier attempt or invocation.
    for path in Path(str(coverage["codecovDirectory"])).glob("*.profraw"):
        path.unlink()


def capture_sharded_coverage(
    coverage: dict[str, object], shard_index: int, attempt_number: int
) -> int:
    profiles = sorted(Path(str(coverage["codecovDirectory"])).glob("*.profraw"))
    if not profiles or any(not path.is_file() or path.stat().st_size == 0 for path in profiles):
        raise QualityGateError(f"coverage shard {shard_index} produced no usable raw profiles")
    collected = coverage["profiles"]
    assert isinstance(collected, list)
    for index, profile in enumerate(profiles):
        target = Path(str(coverage["runDirectory"])) / (
            f"shard-{shard_index:04d}-attempt-{attempt_number}-{index:03d}.profraw"
        )
        shutil.copy2(profile, target)
        collected.append(str(target))
    coverage["profileCount"] = len(collected)
    coverage["collectedShardCount"] = int(coverage["collectedShardCount"]) + 1
    return len(profiles)


def export_coverage_profiles(
    root: Path, environment: dict[str, str], test_binary: Path,
    profiles: list[Path], coverage_path: Path,
) -> None:
    if not profiles:
        raise QualityGateError("cannot export coverage without raw profiles")
    xcrun = environment.get("XCRUN_BIN", "xcrun")
    merged_profile = coverage_path.with_suffix(".profdata")
    subprocess.run(
        [xcrun, "llvm-profdata", "merge", "-sparse", *map(str, profiles), "-o", str(merged_profile)],
        cwd=root, env=environment, check=True, timeout=120,
    )
    with coverage_path.open("w", encoding="utf-8") as coverage_file:
        subprocess.run(
            [xcrun, "llvm-cov", "export", f"-instr-profile={merged_profile}", str(test_binary)],
            cwd=root, env=environment, stdout=coverage_file, check=True, timeout=120,
        )


def finish_sharded_coverage(
    root: Path, coverage: dict[str, object], environment: dict[str, str]
) -> None:
    if coverage_source_digest(root) != coverage["sourceDigest"]:
        raise QualityGateError("build or test inputs changed while collecting coverage")
    coverage_path = Path(str(coverage["runDirectory"])) / "coverage.json"
    export_coverage_profiles(
        root, environment, Path(str(coverage["testBinary"])),
        [Path(str(path)) for path in coverage["profiles"]], coverage_path,
    )
    # Reject a successful tool invocation that did not actually export coverage.
    try:
        coverage_files(json.loads(coverage_path.read_text(encoding="utf-8")), root)
    except SystemExit as error:
        raise QualityGateError("LLVM export did not contain usable Sources coverage") from error
    if coverage_source_digest(root) != coverage["sourceDigest"]:
        raise QualityGateError("build or test inputs changed while exporting coverage")
    coverage.update({
        "status": "passed", "coverageJSON": str(coverage_path),
        "coverageJSONSHA256": file_digest(coverage_path),
    })
    # Raw .profraw files can total 6+ GiB per sharded run; remove them once the
    # verified coverage.json export and its SHA-256 digest have been persisted.
    run_dir = Path(str(coverage["runDirectory"])).resolve()
    for raw_profile in coverage.get("profiles", []):
        profile_path = Path(str(raw_profile))
        try:
            if profile_path.is_file() and profile_path.resolve().parent == run_dir:
                profile_path.unlink()
        except OSError:
            pass
    merged_profile = coverage_path.with_suffix(".profdata")
    try:
        if merged_profile.is_file() and merged_profile.resolve().parent == run_dir:
            merged_profile.unlink()
    except OSError:
        pass


def coverage_from_test_result(
    root: Path, path: Path, *, configuration: str = "debug"
) -> tuple[Path, Path, dict[str, object]]:
    """Reuse only a complete, matching run; never silently rerun missing tests."""
    try:
        result = json.loads(path.read_text(encoding="utf-8"))
        coverage = result.get("coverage")
        shards = result.get("shards")
        if (
            result.get("schemaVersion") != 1
            or result.get("status") != "passed" or result.get("returnCode") != 0
            or not isinstance(coverage, dict) or coverage.get("schemaVersion") != 1
            or coverage.get("enabled") is not True or coverage.get("status") != "passed"
            or not isinstance(coverage.get("runID"), str) or not coverage["runID"]
            or not isinstance(shards, list) or not shards
            or any(not isinstance(shard, dict) or shard.get("status") != "passed" for shard in shards)
            or coverage.get("collectedShardCount") != len(shards)
            or not all(type(shard.get("coverageProfileCount")) is int
                       and shard["coverageProfileCount"] > 0 for shard in shards)
            or coverage.get("profileCount") != sum(shard["coverageProfileCount"] for shard in shards)
        ):
            raise QualityGateError("test result lacks complete successful per-shard coverage")
        if configuration not in {"debug", "release"}:
            raise QualityGateError("SWIFT_TEST_CONFIGURATION must be debug or release")
        if (
            result.get("swiftTestConfiguration") != configuration
            or coverage.get("configuration") != configuration
        ):
            raise QualityGateError(
                f"test result and coverage configuration must both match requested {configuration}"
            )
        if coverage.get("workspaceRoot") != str(root.resolve()):
            raise QualityGateError("coverage was measured in a different workspace")
        if coverage.get("sourceDigest") != coverage_source_digest(root):
            raise QualityGateError("coverage build/test inputs no longer match the workspace")
        artifacts = []
        for key in ("coverageJSON", "swiftBuildDescription"):
            raw = coverage.get(key)
            if not isinstance(raw, str) or not raw:
                raise QualityGateError(f"test result is missing {key}")
            artifact = Path(raw).resolve()
            if not artifact.is_relative_to(path.resolve().parent):
                raise QualityGateError(f"{key} is outside the test result directory")
            if file_digest(artifact) != coverage.get(key + "SHA256"):
                raise QualityGateError(f"{key} has changed since the test run")
            artifacts.append(artifact)
        return artifacts[0], artifacts[1], coverage
    except (OSError, ValueError, TypeError, AttributeError, KeyError) as error:
        raise QualityGateError(f"cannot reuse test coverage: {error}") from error


def run_coverage(
    root: Path, *, configuration: str = "debug"
) -> tuple[Path, Path, dict[str, object]]:
    """Collect once through the authoritative complete-test runner, then validate."""
    if configuration not in {"debug", "release"}:
        raise QualityGateError("SWIFT_TEST_CONFIGURATION must be debug or release")
    environment = os.environ.copy()
    environment["SWIFT_TEST_CONFIGURATION"] = configuration
    environment["SWIFT_TEST_ENABLE_COVERAGE"] = "1"
    print("swift coverage gate: collecting coverage through the complete test runner", flush=True)
    try:
        subprocess.run(
            [sys.executable, str(Path(__file__).with_name("run_swift_test_process.py")),
             "--root", str(root)],
            cwd=root, env=environment, check=True,
        )
    except OSError as error:
        raise QualityGateError(f"cannot start the complete test runner: {error}") from error
    except subprocess.CalledProcessError as error:
        raise QualityGateError(
            f"complete test runner failed with status {error.returncode}"
        ) from error
    return coverage_from_test_result(
        root, root / ".build/swift-test-shards/result.json", configuration=configuration
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--baseline", type=Path, default=DEFAULT_BASELINES)
    parser.add_argument(
        "--coverage-json",
        type=Path,
        help="validate an existing SwiftPM coverage JSON instead of running tests",
    )
    parser.add_argument(
        "--swift-build-description",
        type=Path,
        help="SwiftPM description.json paired with --coverage-json; proves declaration-only files were compiled",
    )
    parser.add_argument(
        "--test-result", type=Path,
        default=os.environ.get("SWIFT_COVERAGE_TEST_RESULT"),
        help="reuse a successful instrumented sharded test run, without building or running tests",
    )
    parser.add_argument(
        "--diff-base",
        help="offline git commit/ref used for changed-line checks (defaults to QUALITY_DIFF_BASE, GITHUB_BASE_REF, then HEAD)",
    )
    parser.add_argument("--result-json", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    reused_run: dict[str, object] | None = None
    try:
        baseline_payload = load_quality_baseline(args.baseline)
        source_targets = target_directories(root, "Sources")
        target_minimums = baseline_payload["sourceLineCoveragePercentMinimumByTarget"]
        assert isinstance(target_minimums, dict)
        validate_target_mapping(
            target_minimums, source_targets, "sourceLineCoveragePercentMinimumByTarget"
        )
        require_base = os.environ.get("SWIFT_COVERAGE_REQUIRE_DIFF_BASE", "0").strip().lower()
        if require_base not in {"0", "1", "false", "true", "no", "yes", "off", "on"}:
            raise QualityGateError("SWIFT_COVERAGE_REQUIRE_DIFF_BASE must be a boolean value")
        explicit_base = args.diff_base or os.environ.get("QUALITY_DIFF_BASE")
        if require_base in {"1", "true", "yes", "on"} and not explicit_base:
            raise QualityGateError("coverage requires an explicit --diff-base or QUALITY_DIFF_BASE")
        diff_base = resolve_diff_base(root, args.diff_base)
        tested_commit = resolve_diff_base(root, "HEAD").resolved
        if require_base in {"1", "true", "yes", "on"} and diff_base.resolved == tested_commit:
            raise QualityGateError("coverage comparison base must not be the tested HEAD commit")
        changed = changed_lines(root, diff_base.resolved)
    except QualityGateError as error:
        fail(str(error))
    minimum = float(baseline_payload["sourceLineCoveragePercentMinimum"])
    changed_minimum = float(baseline_payload["changedExecutableSourceLineCoveragePercentMinimum"])

    configuration = os.environ.get("SWIFT_TEST_CONFIGURATION", "debug")
    if not args.coverage_json and configuration not in {"debug", "release"}:
        fail("SWIFT_TEST_CONFIGURATION must be debug or release")
    if args.test_result:
        if args.coverage_json or args.swift_build_description:
            fail("--test-result cannot be combined with raw coverage/build-description inputs")
        try:
            coverage_path, build_description_path, reused_run = coverage_from_test_result(
                root, args.test_result.resolve(), configuration=configuration)
        except QualityGateError as error:
            fail(str(error))
    elif args.coverage_json:
        coverage_path = args.coverage_json.resolve()
        build_description_path = (
            args.swift_build_description.resolve()
            if args.swift_build_description
            else None
        )
    else:
        if args.swift_build_description:
            fail("--swift-build-description is only valid with --coverage-json")
        if "SWIFT_COVERAGE_SCRATCH_PATH" in os.environ:
            print(
                "swift coverage gate: SWIFT_COVERAGE_SCRATCH_PATH is deprecated and ignored; "
                "the complete test runner writes .build/swift-test-shards",
                file=sys.stderr,
            )
        try:
            coverage_path, build_description_path, reused_run = coverage_from_test_result(
                root, root / ".build/swift-test-shards/result.json", configuration=configuration
            )
            print("swift coverage gate: reusing the completed instrumented test run", flush=True)
        except QualityGateError as error:
            print(f"swift coverage gate: existing test coverage is not reusable: {error}", flush=True)
            try:
                coverage_path, build_description_path, _collected_run = run_coverage(
                    root, configuration=configuration
                )
            except QualityGateError as error:
                fail(str(error))
    compiled_source_paths = (
        compiled_source_paths_from_build_description(build_description_path, root)
        if build_description_path is not None
        else None
    )
    try:
        coverage_payload = json.loads(coverage_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"cannot load coverage JSON {coverage_path}: {error}")
    by_target, evidence_by_path = source_coverage_by_target(coverage_payload, root)
    if compiled_source_paths is not None:
        coverage_sources_missing_from_build = sorted(
            path.relative_to(root).as_posix()
            for path in evidence_by_path
            if path not in compiled_source_paths
        )
        if coverage_sources_missing_from_build:
            fail(
                "SwiftPM build description does not match coverage Sources: "
                + ", ".join(coverage_sources_missing_from_build)
            )
    overall_covered = sum(int(bucket["covered"]) for bucket in by_target.values())
    overall_count = sum(int(bucket["count"]) for bucket in by_target.values())
    if overall_count == 0:
        fail("coverage JSON contains no executable lines under Sources")
    overall_percent = percent(overall_covered, overall_count)
    overall_meets_minimum = meets_minimum(overall_covered, overall_count, minimum)
    target_result: dict[str, dict[str, object]] = {}
    failed_targets: list[str] = []
    for target in sorted(source_targets):
        bucket = by_target.get(target, {"covered": 0, "count": 0, "percent": 0.0})
        target_covered = int(bucket["covered"])
        target_count = int(bucket["count"])
        target_percent = float(bucket["percent"])
        target_minimum = float(target_minimums[target])
        target_meets_minimum = target_count > 0 and meets_minimum(
            target_covered, target_count, target_minimum
        )
        target_result[target] = {
            "covered": target_covered,
            "count": target_count,
            "percent": target_percent,
            "minimumPercent": target_minimum,
            "meetsMinimum": target_meets_minimum,
        }
        if not target_meets_minimum:
            failed_targets.append(target)
    (
        changed_covered,
        changed_count,
        changed_files,
        unmatched_changed_files,
        no_executable_changed_line_files,
    ) = changed_source_line_coverage(
        root,
        changed,
        evidence_by_path,
        compiled_source_paths,
    )
    changed_percent = percent(changed_covered, changed_count)
    changed_meets_minimum = not unmatched_changed_files and meets_minimum(
        changed_covered, changed_count, changed_minimum
    )
    result = {
        "schemaVersion": 2,
        "sourceLines": {
            "covered": overall_covered,
            "count": overall_count,
            "percent": overall_percent,
            "minimumPercent": minimum,
            "meetsMinimum": overall_meets_minimum,
        },
        "targets": target_result,
        "changedExecutableSourceLines": {
            "covered": changed_covered,
            "count": changed_count,
            "percent": changed_percent,
            "minimumPercent": changed_minimum,
            "meetsMinimum": changed_meets_minimum,
            "files": changed_files,
            "unmatchedChangedSourceFiles": unmatched_changed_files,
            "noExecutableChangedLineFiles": no_executable_changed_line_files,
        },
        "diffBase": diff_base.resolved,
        "requestedDiffBase": diff_base.requested,
        "diffBaseSource": diff_base.source,
        "testedCommit": tested_commit,
        "usedAllZeroDiffBaseFallback": diff_base.used_all_zero_fallback,
        "coverageMode": "reused-test-run" if reused_run else "provided-json" if args.coverage_json else "standalone",
        "reusedTestRunID": reused_run["runID"] if reused_run else None,
        "coverageJSON": str(coverage_path),
        "swiftBuildDescription": (
            str(build_description_path) if build_description_path is not None else None
        ),
    }
    if args.result_json:
        args.result_json.parent.mkdir(parents=True, exist_ok=True)
        args.result_json.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    if not overall_meets_minimum:
        fail(f"Sources line coverage {overall_percent:.2f}% is below progressive baseline {minimum:.2f}%")
    if failed_targets:
        fail(f"Sources target coverage is below its progressive baseline (or has no executable lines): {', '.join(failed_targets)}")
    if unmatched_changed_files:
        fail(
            "coverage JSON contains no file entry for changed Sources Swift files: "
            + ", ".join(unmatched_changed_files)
        )
    if not changed_meets_minimum:
        fail(
            f"changed executable Sources line coverage {changed_percent:.2f}% is below required {changed_minimum:.2f}% "
            f"({changed_covered}/{changed_count} lines)"
        )
    print(
        f"swift coverage gate: passed ({overall_covered}/{overall_count} Sources lines, "
        f"{overall_percent:.2f}%; overall minimum {minimum:.2f}%; "
        f"changed executable lines {changed_covered}/{changed_count}, {changed_percent:.2f}% "
        f"minimum {changed_minimum:.2f}%)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
