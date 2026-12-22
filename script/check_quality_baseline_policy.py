#!/usr/bin/env python3
"""Reject quality-baseline changes that silently relax enforced thresholds."""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

from quality_gate_common import (
    QualityGateError,
    load_quality_baseline,
    resolve_diff_base,
    source_file_line_maximums,
)


ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BASELINE = Path("script/quality_baselines.json")


def fail(message: str) -> None:
    raise QualityGateError(message)


def git(root: Path, *arguments: str) -> str:
    try:
        completed = subprocess.run(
            ["git", *arguments],
            cwd=root,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
    except OSError as error:
        fail(f"[repository:git-unavailable] git is unavailable: {error}")
    if completed.returncode:
        detail = completed.stderr.strip() or "unknown git error"
        fail(f"[repository:invalid-diff-base] {detail}")
    return completed.stdout


def load_json_bytes(raw: str, description: str) -> dict[str, Any]:
    try:
        payload = json.loads(raw)
    except json.JSONDecodeError as error:
        fail(f"[configuration:invalid-baseline] cannot parse {description}: {error}")
    if not isinstance(payload, dict):
        fail(f"[configuration:invalid-baseline] {description} must be a JSON object")
    return payload


def positive_test_minimums(payload: dict[str, Any], description: str) -> dict[str, int]:
    mapping = payload.get("swiftTestMinimumCountsByTarget")
    if not isinstance(mapping, dict) or not mapping:
        fail(f"[configuration:invalid-baseline] {description}.swiftTestMinimumCountsByTarget must be a non-empty object")
    result: dict[str, int] = {}
    for target, value in mapping.items():
        if not isinstance(target, str) or not target:
            fail(f"[configuration:invalid-baseline] {description} test target names must be non-empty strings")
        if not isinstance(value, int) or isinstance(value, bool) or value <= 0:
            fail(f"[configuration:invalid-baseline] {description}.{target} must be a positive integer")
        result[target] = value
    return result


def format_buckets(payload: dict[str, Any], description: str) -> dict[str, int]:
    maximums = payload.get("swiftFormatWarningMaximums")
    if not isinstance(maximums, dict):
        fail(f"[configuration:invalid-baseline] {description}.swiftFormatWarningMaximums must be an object")
    result: dict[str, int] = {}
    for group in ("sourcesByTarget", "testsByTarget"):
        mapping = maximums.get(group)
        if not isinstance(mapping, dict):
            fail(f"[configuration:invalid-baseline] {description}.swiftFormatWarningMaximums.{group} must be an object")
        for target, value in mapping.items():
            if not isinstance(target, str) or not target:
                fail(f"[configuration:invalid-baseline] {description} format target names must be non-empty strings")
            if not isinstance(value, int) or isinstance(value, bool) or value < 0:
                fail(f"[configuration:invalid-baseline] {description} format maximum {group}.{target} must be non-negative")
            result[f"{group}.{target}"] = value
    for name in ("packageSwift", "changedLines"):
        value = maximums.get(name)
        if not isinstance(value, int) or isinstance(value, bool) or value < 0:
            fail(f"[configuration:invalid-baseline] {description} format maximum {name} must be non-negative")
        result[name] = value
    return result


def release_performance_policy(payload: dict[str, Any], description: str) -> dict[str, Any]:
    performance = payload.get("releasePerformance")
    if not isinstance(performance, dict):
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance must be an object")
    if performance.get("schemaVersion") != 1:
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.schemaVersion must be 1")
    if performance.get("configuration") != "release":
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.configuration must be release")
    minimum_samples = performance.get("minimumSampleCount")
    if not isinstance(minimum_samples, int) or isinstance(minimum_samples, bool) or minimum_samples < 3:
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.minimumSampleCount must be an integer at least 3")
    relation = performance.get("siteMaintenanceRelation")
    if not isinstance(relation, dict):
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.siteMaintenanceRelation must be an object")
    sizes = relation.get("sizes")
    if (
        not isinstance(sizes, list)
        or not sizes
        or not all(isinstance(size, int) and not isinstance(size, bool) and size > 0 for size in sizes)
        or sizes != sorted(set(sizes))
    ):
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.siteMaintenanceRelation.sizes must be unique ascending positive integers")
    label_group_size = relation.get("labelGroupSize")
    if not isinstance(label_group_size, int) or isinstance(label_group_size, bool) or label_group_size < 2:
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.siteMaintenanceRelation.labelGroupSize must be an integer at least 2")
    complexity = relation.get("complexity")
    if not isinstance(complexity, str) or not complexity:
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.siteMaintenanceRelation.complexity must be non-empty")
    wall_time = performance.get("wallTime")
    if not isinstance(wall_time, dict):
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.wallTime must be an object")
    wall_time_policy = wall_time.get("policy")
    wall_time_blocking = wall_time.get("blocking")
    if not isinstance(wall_time_policy, str) or not wall_time_policy:
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.wallTime.policy must be non-empty")
    if not isinstance(wall_time_blocking, bool):
        fail(f"[configuration:invalid-baseline] {description}.releasePerformance.wallTime.blocking must be boolean")
    return {
        "minimumSampleCount": minimum_samples,
        "sizes": sizes,
        "labelGroupSize": label_group_size,
        "complexity": complexity,
        "wallTimePolicy": wall_time_policy,
        "wallTimeBlocking": wall_time_blocking,
    }


def module_boundary_maximums(
    payload: dict[str, Any],
    description: str,
    *,
    required: bool,
) -> dict[str, int] | None:
    maximums = payload.get("swiftModuleBoundaryMaximums")
    if maximums is None and not required:
        return None
    if not isinstance(maximums, dict):
        fail(f"[configuration:invalid-baseline] {description}.swiftModuleBoundaryMaximums must be an object")
    imports = maximums.get("publishingWorkbenchCoreImportsByScope")
    if not isinstance(imports, dict) or set(imports) != {"Sources", "Tests"}:
        fail(
            f"[configuration:invalid-baseline] {description}.swiftModuleBoundaryMaximums."
            "publishingWorkbenchCoreImportsByScope must define Sources and Tests"
        )
    result: dict[str, int] = {}
    for scope in ("Sources", "Tests"):
        value = imports.get(scope)
        if not isinstance(value, int) or isinstance(value, bool) or value < 0:
            fail(f"[configuration:invalid-baseline] {description} Workbench import maximum for {scope} must be non-negative")
        result[scope] = value
    return result


def v1_baseline(payload: dict[str, Any]) -> tuple[float, int, dict[str, int]]:
    if payload.get("schemaVersion") != 1:
        fail("[configuration:invalid-base-schema] base quality baseline must use schemaVersion 1 or 2")
    coverage = payload.get("sourceLineCoveragePercentMinimum")
    warning_maximum = payload.get("swiftFormatWarningMaximum")
    if not isinstance(coverage, (int, float)) or isinstance(coverage, bool) or not 0 <= float(coverage) <= 100:
        fail("[configuration:invalid-baseline] base sourceLineCoveragePercentMinimum must be 0 through 100")
    if not isinstance(warning_maximum, int) or isinstance(warning_maximum, bool) or warning_maximum < 0:
        fail("[configuration:invalid-baseline] base swiftFormatWarningMaximum must be a non-negative integer")
    return float(coverage), warning_maximum, positive_test_minimums(payload, "base quality baseline")


def compare_no_decrease(label: str, current: float | int, base: float | int) -> None:
    if current < base:
        fail(f"[policy:threshold-relaxed] {label} decreased from {base} to {current}")


def compare_no_increase(label: str, current: int, base: int) -> None:
    if current > base:
        fail(f"[policy:threshold-relaxed] {label} increased from {base} to {current}")


def target_was_fully_retired(
    root: Path,
    resolved_base: str,
    *,
    parent: str,
    target: str,
) -> bool:
    """Accept a removed threshold only with its whole tracked target directory."""
    directory = f"{parent}/{target}"
    base_paths = [
        path for path in git(root, "ls-tree", "-r", "--name-only", resolved_base, "--", directory).splitlines()
        if path
    ]
    if not base_paths or (root / directory).exists():
        return False
    base_manifest = git(root, "show", f"{resolved_base}:Package.swift")
    current_manifest = (root / "Package.swift").read_text(encoding="utf-8")
    target_declaration = re.compile(rf'\bname\s*:\s*"{re.escape(target)}"')
    if not target_declaration.search(base_manifest) or target_declaration.search(current_manifest):
        return False
    changed_paths = git(
        root,
        "diff",
        "--name-status",
        "--no-renames",
        resolved_base,
        "--",
        directory,
    ).splitlines()
    deleted_paths = {
        fields[1]
        for line in changed_paths
        if (fields := line.split("\t")) and len(fields) == 2 and fields[0] == "D"
    }
    return deleted_paths == set(base_paths)


def retired_targets(
    root: Path,
    resolved_base: str,
    *,
    current_target_coverage: dict[str, Any],
    base_target_coverage: dict[str, Any],
    current_tests: dict[str, int],
    base_tests: dict[str, int],
    current_format: dict[str, int],
    base_format: dict[str, int],
) -> tuple[set[str], set[str]]:
    source_targets = set(base_target_coverage) - set(current_target_coverage)
    source_format_targets = {
        bucket.removeprefix("sourcesByTarget.")
        for bucket in set(base_format) - set(current_format)
        if bucket.startswith("sourcesByTarget.")
    }
    if source_targets != source_format_targets:
        fail("[policy:threshold-relaxed] source target retirement must remove matching coverage and format baselines")
    test_targets = set(base_tests) - set(current_tests)
    test_format_targets = {
        bucket.removeprefix("testsByTarget.")
        for bucket in set(base_format) - set(current_format)
        if bucket.startswith("testsByTarget.")
    }
    if test_targets != test_format_targets:
        fail("[policy:threshold-relaxed] Swift test target retirement must remove matching test and format baselines")
    for target in source_targets:
        if not target_was_fully_retired(
            root,
            resolved_base,
            parent="Sources",
            target=target,
        ):
            fail(f"[policy:threshold-relaxed] source coverage target baseline was removed without a full target retirement: {target}")
    for target in test_targets:
        if not target_was_fully_retired(
            root,
            resolved_base,
            parent="Tests",
            target=target,
        ):
            fail(f"[policy:threshold-relaxed] Swift test target baseline was removed without a full target retirement: {target}")
    return source_targets, test_targets


def compare_target_minimums(
    current: dict[str, Any],
    base: dict[str, Any],
    retired: set[str],
) -> None:
    for target, base_value in base.items():
        if target not in current:
            if target in retired:
                continue
            fail(f"[policy:threshold-relaxed] source coverage target baseline was removed: {target}")
        compare_no_decrease(
            f"source coverage target {target}", float(current[target]), float(base_value)
        )
    for target, current_value in current.items():
        if target not in base and float(current_value) <= 0:
            fail(f"[configuration:invalid-baseline] new source coverage target {target} must have a positive baseline")


def compare_test_minimums(
    current: dict[str, int],
    base: dict[str, int],
    retired: set[str],
) -> None:
    for target, base_value in base.items():
        if target not in current:
            if target in retired:
                continue
            fail(f"[policy:threshold-relaxed] Swift test target baseline was removed: {target}")
        compare_no_decrease(f"Swift test target {target}", current[target], base_value)


def compare_format(current: dict[str, int], base: dict[str, int], retired: set[str]) -> None:
    for bucket, base_value in base.items():
        if bucket not in current:
            if bucket in retired:
                continue
            fail(f"[policy:threshold-relaxed] Swift format bucket was removed: {bucket}")
        compare_no_increase(f"Swift format maximum {bucket}", current[bucket], base_value)
    compare_no_increase(
        "Swift format total maximum",
        sum(current.values()),
        sum(base.values()),
    )
    if current["changedLines"] != 0:
        fail("[policy:threshold-relaxed] Swift format changedLines maximum must remain 0")


def compare_release_performance(current: dict[str, Any], base: dict[str, Any]) -> None:
    compare_no_decrease(
        "release performance minimum sample count",
        current["minimumSampleCount"],
        base["minimumSampleCount"],
    )
    removed_sizes = sorted(set(base["sizes"]) - set(current["sizes"]))
    if removed_sizes:
        fail(f"[policy:threshold-relaxed] release performance relation sizes were removed: {removed_sizes}")
    for key, label in (
        ("labelGroupSize", "label group size"),
        ("complexity", "complexity policy"),
        ("wallTimePolicy", "wall-time policy"),
        ("wallTimeBlocking", "wall-time blocking policy"),
    ):
        if current[key] != base[key]:
            fail(
                f"[policy:threshold-relaxed] release performance {label} changed "
                f"from {base[key]!r} to {current[key]!r}; use a reviewed schema migration"
            )


def compare_module_boundary_maximums(current: dict[str, int], base: dict[str, int]) -> None:
    for scope, base_value in base.items():
        if scope not in current:
            fail(f"[policy:threshold-relaxed] Workbench import maximum was removed for {scope}")
        compare_no_increase(
            f"PublishingWorkbenchCore import maximum {scope}",
            current[scope],
            base_value,
        )


def source_swift_line_counts(root: Path) -> dict[str, int]:
    """Return logical line counts for every current production Swift source file."""
    source_root = root / "Sources"
    if not source_root.is_dir():
        fail("[configuration:source-file-lines] Sources directory is missing")
    result: dict[str, int] = {}
    for path in sorted(source_root.rglob("*.swift")):
        if not path.is_file():
            continue
        try:
            line_count = len(path.read_text(encoding="utf-8").splitlines())
        except OSError as error:
            fail(f"[configuration:source-file-lines] cannot read {path.relative_to(root)}: {error}")
        result[path.relative_to(root).as_posix()] = line_count
    return result


def enforce_source_file_line_maximums(
    root: Path,
    maximums: dict[str, Any],
) -> dict[str, int]:
    """Enforce the baseline against both tracked and newly-created source files."""
    default_maximum = maximums["defaultMaximum"]
    existing_maximums = maximums["existingFileMaximums"]
    counts = source_swift_line_counts(root)
    for path, maximum in existing_maximums.items():
        line_count = counts.get(path)
        if line_count is None:
            fail(
                f"[configuration:source-file-lines] existing-file maximum refers to missing source file: {path}"
            )
        if line_count <= default_maximum:
            fail(
                f"[configuration:source-file-lines] existing-file maximum is stale after {path} fell to "
                f"{line_count} lines; remove it from quality_baselines.json"
            )
        if line_count < maximum:
            fail(
                f"[configuration:source-file-lines] existing-file maximum for {path} is stale: "
                f"{line_count} lines below its {maximum}-line maximum; "
                "run check_quality_baseline_policy.py --tighten-source-lines"
            )
        if line_count > maximum:
            fail(
                f"[source-file-lines:maximum-exceeded] {path} has {line_count} lines, "
                f"above its baseline maximum {maximum}"
            )
    for path, line_count in counts.items():
        if line_count > default_maximum and path not in existing_maximums:
            fail(
                f"[source-file-lines:maximum-exceeded] {path} has {line_count} lines, "
                f"above the {default_maximum}-line limit without a reviewed existing-file maximum"
            )
    return counts


def tighten_source_file_line_maximums(root: Path, baseline_path: Path) -> int:
    """Persist only reductions to recorded source-file ceilings."""
    baseline = load_quality_baseline(baseline_path)
    maximums = source_file_line_maximums(baseline)
    assert maximums is not None
    default_maximum = maximums["defaultMaximum"]
    existing = baseline["sourceFileLineMaximums"]["existingFileMaximums"]
    counts = source_swift_line_counts(root)
    changed = 0
    for path, maximum in list(existing.items()):
        line_count = counts.get(path)
        if line_count is None:
            fail(f"[configuration:source-file-lines] existing-file maximum refers to missing source file: {path}")
        if line_count <= default_maximum:
            del existing[path]
            changed += 1
        elif line_count < maximum:
            existing[path] = line_count
            changed += 1
    if changed:
        baseline_path.write_text(json.dumps(baseline, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return changed


def renamed_source_paths(root: Path, resolved_base: str) -> dict[str, str]:
    """Map current source paths to their Git-recognized predecessors."""
    statuses = git(
        root,
        "diff",
        "--name-status",
        "--find-renames=50%",
        resolved_base,
        "--",
        "Sources",
    ).splitlines()
    result: dict[str, str] = {}
    for status in statuses:
        fields = status.split("\t")
        if len(fields) == 3 and fields[0].startswith("R"):
            old_path, new_path = fields[1:]
            result[new_path] = old_path
    return result


def exact_untracked_rename_predecessor(
    root: Path,
    resolved_base: str,
    path: str,
    candidates: set[str],
) -> str | None:
    """Recognize an unstaged exact rename, which git diff omits as an untracked add."""
    try:
        current_text = (root / path).read_text(encoding="utf-8")
    except OSError as error:
        fail(f"[configuration:source-file-lines] cannot read renamed source {path}: {error}")
    for candidate in sorted(candidates):
        try:
            base_text = git(root, "show", f"{resolved_base}:{candidate}")
        except QualityGateError:
            continue
        if current_text == base_text:
            return candidate
    return None


def compare_source_file_line_maximums(
    root: Path,
    resolved_base: str,
    current: dict[str, Any],
    base: dict[str, Any] | None,
    counts: dict[str, int],
) -> None:
    """Keep historical per-file ceilings monotonic while allowing deletion or rename."""
    default_maximum = current["defaultMaximum"]
    current_existing = current["existingFileMaximums"]
    if base is None:
        for path, maximum in current_existing.items():
            try:
                git(root, "cat-file", "-e", f"{resolved_base}:{path}")
            except QualityGateError as error:
                fail(
                    "[policy:threshold-relaxed] initial existing-file maximum requires a source file "
                    f"present at the comparison base: {path} ({error})"
                )
            if maximum != counts[path]:
                fail(
                    f"[configuration:source-file-lines] initial existing-file maximum for {path} "
                    f"must equal its current {counts[path]}-line count"
                )
        return

    if current["defaultMaximum"] > base["defaultMaximum"]:
        fail(
            "[policy:threshold-relaxed] Swift source default file maximum increased "
            f"from {base['defaultMaximum']} to {current['defaultMaximum']}"
        )
    base_existing = base["existingFileMaximums"]
    renamed = renamed_source_paths(root, resolved_base)
    removed = set(base_existing) - set(current_existing)
    for path in removed:
        line_count = counts.get(path)
        if line_count is not None and line_count > default_maximum:
            fail(
                "[policy:threshold-relaxed] existing-file maximum was removed while "
                f"{path} still has {line_count} lines"
            )
    for path, maximum in current_existing.items():
        if path in base_existing:
            compare_no_increase(
                f"Swift source file maximum {path}", maximum, base_existing[path]
            )
            continue
        predecessor = renamed.get(path)
        if predecessor is None:
            predecessor = exact_untracked_rename_predecessor(
                root,
                resolved_base,
                path,
                removed,
            )
        if predecessor not in removed:
            fail(
                "[policy:threshold-relaxed] new existing-file maximum requires a Git-recognized "
                f"rename from a removed baseline file: {path}"
            )
        compare_no_increase(
            f"renamed Swift source file maximum {path}", maximum, base_existing[predecessor]
        )


def check_workbench_sizes(root: Path, current: dict, base: dict | None = None) -> None:
    """Bound first-party web assets without counting bundled vendor code."""
    resources = root / "Sources/PersonalSitePublisherMac/Resources"
    server = root / "Sources/RepoPressWorkbenchServer"
    files = [*resources.glob("workbench*.js"), *resources.glob("workbench*.css"),
             *server.rglob("*.mjs"), *server.rglob("*.css")]
    field = "workbenchFileLineMaximums"
    limits = current.get(field)
    if not files and limits is None and not (base or {}).get(field):
        return
    if not isinstance(limits, dict) or limits.get("defaultMaximum") != 600:
        fail("[workbench-files] missing 600-line default")
    existing = limits.get("existingFileMaximums")
    if not isinstance(existing, dict):
        fail("[workbench-files] invalid existing file ceilings")
    counts = {file.relative_to(root).as_posix(): len(file.read_text(encoding="utf-8").splitlines())
              for file in files}
    for name, count in counts.items():
        limit = existing.get(name, limits["defaultMaximum"])
        if type(limit) is not int or count > limit:
            fail(f"[workbench-files] {name} has {count} lines, maximum {limit}")
    for name, limit in existing.items():
        if counts.get(name) != limit or limit <= limits["defaultMaximum"]:
            fail(f"[workbench-files] remove or tighten stale ceiling for {name}")
    if base and field in base:
        previous = base[field]["existingFileMaximums"]
        for name, limit in existing.items():
            if limit > previous.get(name, limits["defaultMaximum"]):
                fail(f"[workbench-files] cannot raise ceiling for {name}")


def enforce(root: Path, baseline_path: Path, requested_base: str | None) -> str:
    current = load_quality_baseline(baseline_path)
    check_workbench_sizes(root, current)
    current_tests = positive_test_minimums(current, "current quality baseline")
    current_format = format_buckets(current, "current quality baseline")
    current_performance = release_performance_policy(current, "current quality baseline")
    current_module_maximums = module_boundary_maximums(
        current,
        "current quality baseline",
        required=True,
    )
    assert current_module_maximums is not None
    current_source_file_maximums = source_file_line_maximums(current)
    assert current_source_file_maximums is not None
    current_source_line_counts = enforce_source_file_line_maximums(
        root,
        current_source_file_maximums,
    )
    current_target_coverage = current["sourceLineCoveragePercentMinimumByTarget"]
    assert isinstance(current_target_coverage, dict)
    if float(current["changedExecutableSourceLineCoveragePercentMinimum"]) != 100:
        fail("[policy:threshold-relaxed] changed executable source coverage minimum must remain 100")
    if current_format["changedLines"] != 0:
        fail("[policy:threshold-relaxed] Swift format changedLines maximum must remain 0")

    try:
        diff_base = resolve_diff_base(root, requested_base)
    except QualityGateError as error:
        raise QualityGateError(f"[repository:invalid-diff-base] {error}") from error
    resolved_base = diff_base.resolved
    try:
        relative = baseline_path.resolve().relative_to(root.resolve()).as_posix()
    except ValueError:
        fail("[configuration:invalid-baseline] baseline path must be inside the repository root")
    try:
        base_text = git(root, "show", f"{resolved_base}:{relative}")
    except QualityGateError as error:
        raise QualityGateError(
            f"[repository:base-baseline-missing] cannot load {relative} from {resolved_base}: {error}"
        ) from error
    base = load_json_bytes(base_text, f"base {relative}")

    if base.get("schemaVersion") == 1:
        base_coverage, base_format_total, base_tests = v1_baseline(base)
        compare_no_decrease(
            "source coverage global minimum",
            float(current["sourceLineCoveragePercentMinimum"]),
            base_coverage,
        )
        compare_test_minimums(current_tests, base_tests, set())
        current_format_total = sum(current_format.values())
        compare_no_increase("Swift format total migration maximum", current_format_total, base_format_total)
        compare_source_file_line_maximums(
            root,
            resolved_base,
            current_source_file_maximums,
            None,
            current_source_line_counts,
        )
        fallback = " via all-zero SHA fallback to HEAD^" if diff_base.used_all_zero_fallback else ""
        return f"schema v1→v2 migration against {resolved_base} accepted{fallback}"

    if base.get("schemaVersion") != 2:
        fail("[configuration:invalid-base-schema] base quality baseline must use schemaVersion 1 or 2")
    base = load_quality_baseline_from_payload(base)
    check_workbench_sizes(root, current, base)
    base_tests = positive_test_minimums(base, "base quality baseline")
    base_format = format_buckets(base, "base quality baseline")
    base_performance = release_performance_policy(base, "base quality baseline")
    base_module_maximums = module_boundary_maximums(
        base,
        "base quality baseline",
        required=False,
    )
    base_source_file_maximums = source_file_line_maximums(base, required=False)
    base_target_coverage = base["sourceLineCoveragePercentMinimumByTarget"]
    assert isinstance(base_target_coverage, dict)
    retired_source_targets, retired_test_targets = retired_targets(
        root,
        resolved_base,
        current_target_coverage=current_target_coverage,
        base_target_coverage=base_target_coverage,
        current_tests=current_tests,
        base_tests=base_tests,
        current_format=current_format,
        base_format=base_format,
    )
    compare_no_decrease(
        "source coverage global minimum",
        float(current["sourceLineCoveragePercentMinimum"]),
        float(base["sourceLineCoveragePercentMinimum"]),
    )
    compare_target_minimums(current_target_coverage, base_target_coverage, retired_source_targets)
    compare_test_minimums(current_tests, base_tests, retired_test_targets)
    retired_format_buckets = {
        *(f"sourcesByTarget.{target}" for target in retired_source_targets),
        *(f"testsByTarget.{target}" for target in retired_test_targets),
    }
    compare_format(current_format, base_format, retired_format_buckets)
    compare_release_performance(current_performance, base_performance)
    if base_module_maximums is not None:
        compare_module_boundary_maximums(current_module_maximums, base_module_maximums)
    compare_source_file_line_maximums(
        root,
        resolved_base,
        current_source_file_maximums,
        base_source_file_maximums,
        current_source_line_counts,
    )
    if float(base["changedExecutableSourceLineCoveragePercentMinimum"]) != 100:
        fail("[configuration:invalid-base-schema] base changed executable source coverage minimum must be 100")
    fallback = " via all-zero SHA fallback to HEAD^" if diff_base.used_all_zero_fallback else ""
    return f"schema v2 baseline monotonic against {resolved_base} accepted{fallback}"


def load_quality_baseline_from_payload(payload: dict[str, Any]) -> dict[str, Any]:
    """Validate an already-loaded base payload using the shared v2 loader."""
    # The shared loader intentionally takes a path so production gates report
    # filesystem failures consistently. A tiny temporary-free adapter keeps
    # policy validation pure and avoids writing into a checked-out repository.
    required = (
        "sourceLineCoveragePercentMinimum",
        "sourceLineCoveragePercentMinimumByTarget",
        "changedExecutableSourceLineCoveragePercentMinimum",
        "swiftFormatWarningMaximums",
        "releasePerformance",
    )
    if payload.get("schemaVersion") != 2 or any(key not in payload for key in required):
        fail("[configuration:invalid-baseline] base schema v2 quality baseline is incomplete")
    # Reuse the exact numeric/map validation by serializing nowhere: its checks
    # are deliberately mirrored here for the historical Git object.
    global_minimum = payload["sourceLineCoveragePercentMinimum"]
    if not isinstance(global_minimum, (int, float)) or isinstance(global_minimum, bool) or not 0 <= float(global_minimum) <= 100:
        fail("[configuration:invalid-baseline] base sourceLineCoveragePercentMinimum must be 0 through 100")
    targets = payload["sourceLineCoveragePercentMinimumByTarget"]
    if not isinstance(targets, dict) or not targets:
        fail("[configuration:invalid-baseline] base sourceLineCoveragePercentMinimumByTarget must be non-empty")
    for target, value in targets.items():
        if not isinstance(target, str) or not target or not isinstance(value, (int, float)) or isinstance(value, bool) or not 0 < float(value) <= 100:
            fail("[configuration:invalid-baseline] base source coverage target baselines must be positive percentages")
    changed = payload["changedExecutableSourceLineCoveragePercentMinimum"]
    if not isinstance(changed, (int, float)) or isinstance(changed, bool) or not 0 <= float(changed) <= 100:
        fail("[configuration:invalid-baseline] base changed executable source coverage minimum must be 0 through 100")
    format_buckets(payload, "base quality baseline")
    release_performance_policy(payload, "base quality baseline")
    source_file_line_maximums(payload, required=False)
    return payload


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--baseline", type=Path, default=DEFAULT_BASELINE)
    parser.add_argument("--diff-base", help="Git base, then QUALITY_DIFF_BASE, GITHUB_BASE_REF, or HEAD")
    parser.add_argument(
        "--tighten-source-lines",
        action="store_true",
        help="lower stale source-file ceilings to current line counts and remove entries at or below the default",
    )
    args = parser.parse_args()
    root = args.root.resolve()
    baseline = args.baseline if args.baseline.is_absolute() else root / args.baseline
    try:
        tightened = tighten_source_file_line_maximums(root, baseline) if args.tighten_source_lines else 0
        result = enforce(root, baseline, args.diff_base)
    except QualityGateError as error:
        print(f"quality baseline policy: {error}", file=sys.stderr)
        return 1
    print(f"quality baseline policy: {result}")
    if args.tighten_source_lines:
        print(f"source-file ceilings tightened: {tightened}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
