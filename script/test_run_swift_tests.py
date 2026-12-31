#!/usr/bin/env python3
"""Contract tests for the isolated SwiftPM test process runner."""

from __future__ import annotations

import json
import os
import re
import runpy
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
RUNNER = ROOT / "script" / "run_swift_tests.sh"
HELPER = ROOT / "script" / "run_swift_test_process.py"
CACHE_MANAGER = ROOT / "script" / "manage_build_cache.py"
COVERAGE_GATE = ROOT / "script" / "check_swift_coverage.py"
QUALITY_COMMON = ROOT / "script" / "quality_gate_common.py"


FIXTURE_TEST_TARGETS = (
    "PublishingMarkdownCoreTests",
    "PublishingGitCoreTests",
    "PublishingDomainContractsTests",
    "PublishingAICoreTests",
    "PublishingCoreSupportTests",
    "PublishingKnowledgeCoreTests",
    "PublishingWorkbenchCoreTests",
    "PersonalSitePublisherMacTests",
)


PACKAGE_TEMPLATE = """\
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
  name: "Fixture",
  targets: [
    .target(name: "App"),
{test_targets}{extra_target}  ]
)
"""


FIXTURE_TEST_TARGET_TEMPLATE = """\
    .testTarget(name: "{target}", dependencies: ["App"]),
"""

FAKE_SWIFT = r'''#!/usr/bin/env python3
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

call_log = Path(os.environ["SWIFT_CALL_LOG"])
calls = json.loads(call_log.read_text(encoding="utf-8")) if call_log.exists() else []
calls.append(sys.argv[1:])
call_log.write_text(json.dumps(calls), encoding="utf-8")

environment_log = Path(os.environ["SWIFT_ENV_LOG"])
environment_calls = (
    json.loads(environment_log.read_text(encoding="utf-8"))
    if environment_log.exists()
    else []
)
entry = {
    key: os.environ.get(key)
    for key in (
        "HOME",
        "XDG_CACHE_HOME",
        "CLANG_MODULE_CACHE_PATH",
        "SWIFT_MODULE_CACHE_PATH",
    )
}
if "LLVM_PROFILE_FILE" in os.environ:
    entry["LLVM_PROFILE_FILE"] = os.environ["LLVM_PROFILE_FILE"]
environment_calls.append(entry)
environment_log.write_text(json.dumps(environment_calls), encoding="utf-8")

inventory = [line for line in Path(os.environ["SWIFT_INVENTORY"]).read_text(encoding="utf-8").splitlines() if line]
configuration = sys.argv[sys.argv.index("--configuration") + 1] if "--configuration" in sys.argv else "debug"
if sys.argv[1] == "build" and "--build-tests" in sys.argv:
    if os.environ.get("SWIFT_COVERAGE_BUILD_FAIL") == "1":
        raise SystemExit(int(os.environ.get("SWIFT_COVERAGE_BUILD_FAIL_CODE", "31")))
    build_root = Path.cwd() / ".build" / configuration
    binary = build_root / "Fixture.xctest" / "Contents" / "MacOS" / "Fixture"
    if os.environ.get("SWIFT_COVERAGE_BAD_BINARY") == "1":
        binary = build_root.parent / "other-debug" / "Fixture.xctest" / "Contents" / "MacOS" / "Fixture"
    if os.environ.get("SWIFT_COVERAGE_MISSING_DESCRIPTION") != "1":
        build_root.mkdir(parents=True, exist_ok=True)
        binary.parent.mkdir(parents=True, exist_ok=True)
        if os.environ.get("SWIFT_COVERAGE_MISSING_BINARY") != "1":
            binary.write_text("fixture executable\n", encoding="utf-8")
            binary.chmod(0o755)
        (build_root / "description.json").write_text(
            json.dumps({"builtTestProducts": [{"binaryPath": str(binary)}]}),
            encoding="utf-8",
        )
    raise SystemExit(0)

if sys.argv[1] == "test" and "list" in sys.argv[1:]:
    print("\n".join(inventory))
    raise SystemExit(0)

fail_at = int(os.environ.get("SWIFT_FAIL_AT", "0"))
if fail_at and len(calls) == fail_at:
    raise SystemExit(int(os.environ.get("SWIFT_FAIL_CODE", "19")))

instrumented = "--enable-code-coverage" in calls[0]
if sys.argv[1] == "test" and "--skip-build" in sys.argv and instrumented:
    try:
        filter_value = sys.argv[sys.argv.index("--filter") + 1]
    except (ValueError, IndexError):
        raise SystemExit(91)
    matched = [spec for spec in inventory if re.search(filter_value, spec)]
    # Coverage builds and lists precede shard calls; keep shard controls
    # one-based and independent of the two setup calls.
    shard_number = len(calls) - 2
    if os.environ.get("SWIFT_COVERAGE_FAIL_SHARD") == str(shard_number):
        raise SystemExit(int(os.environ.get("SWIFT_COVERAGE_FAIL_CODE", "23")))
    if os.environ.get("SWIFT_COVERAGE_BAD_COUNT") == str(shard_number):
        print("Executed 0 tests, with 0 failures (0 unexpected)")
        print("✔ Test run with 0 tests in 1 suite passed")
        raise SystemExit(0)
    if os.environ.get("SWIFT_COVERAGE_SOURCE_DRIFT") == str(shard_number):
        drift = Path.cwd() / "Sources" / "Fixture.swift"
        drift.parent.mkdir(parents=True, exist_ok=True)
        drift.write_text("public struct Fixture { let drifted = true }\n", encoding="utf-8")
    if os.environ.get("SWIFT_COVERAGE_NO_RAW") != str(shard_number):
        profile = os.environ["LLVM_PROFILE_FILE"].replace("%m", "Fixture").replace("%p", str(os.getpid()))
        Path(profile).write_text(
            f"shard={shard_number};tests={len(matched)}\n", encoding="utf-8"
        )

hang_at = int(os.environ.get("SWIFT_HANG_AT", "0"))
hang_always = os.environ.get("SWIFT_HANG_ALWAYS", "0") == "1"
hang_call = hang_at + 2 if instrumented else hang_at
if hang_at and (len(calls) == hang_call or (hang_always and len(calls) >= hang_call)):
    child = subprocess.Popen(
        [os.environ["FAKE_XCTEST"], "60"],
        start_new_session=True,
    )
    Path(os.environ["HANG_CHILD_PID"]).write_text(str(child.pid), encoding="utf-8")
    Path(os.environ["HANG_CHILD_PGID"]).write_text(str(os.getpgid(child.pid)), encoding="utf-8")
    Path(os.environ["HANG_ROOT_PGID"]).write_text(str(os.getpgrp()), encoding="utf-8")
    Path(os.environ["PROCESS_SNAPSHOT_PATH"]).write_text(
        "\n".join(
            (
                f"{os.getpid()} {os.getppid()} {os.getpgrp()} {sys.executable} {__file__}",
                f"{child.pid} {os.getpid()} {os.getpgid(child.pid)} "
                f"{os.environ['FAKE_XCTEST']}/Contents/MacOS/Fixture",
            )
        )
        + "\n",
        encoding="utf-8",
    )
    time.sleep(60)

detached_exit_at = int(os.environ.get("SWIFT_DETACHED_EXIT_AT", "0"))
if detached_exit_at and len(calls) == detached_exit_at:
    child = subprocess.Popen(
        [os.environ["FAKE_XCTEST"], "60"],
        start_new_session=True,
    )
    Path(os.environ["HANG_CHILD_PID"]).write_text(str(child.pid), encoding="utf-8")
    Path(os.environ["HANG_CHILD_PGID"]).write_text(str(os.getpgid(child.pid)), encoding="utf-8")
    Path(os.environ["HANG_ROOT_PGID"]).write_text(str(os.getpgrp()), encoding="utf-8")
    Path(os.environ["PROCESS_SNAPSHOT_PATH"]).write_text(
        "\n".join(
            (
                f"{os.getpid()} {os.getppid()} {os.getpgrp()} {sys.executable} {__file__}",
                f"{child.pid} {os.getpid()} {os.getpgid(child.pid)} "
                f"{os.environ['FAKE_XCTEST']}/Contents/MacOS/Fixture",
            )
        )
        + "\n",
        encoding="utf-8",
    )
    raise SystemExit(0)

pgid_escape_at = int(os.environ.get("SWIFT_PGID_ESCAPE_AT", "0"))
if pgid_escape_at and len(calls) == pgid_escape_at:
    # Keep a static pre-detach snapshot: the fixture proves that the runner
    # must retain the descendant PID, not merely its initial process group.
    child = subprocess.Popen(
        [os.environ["FAKE_PGID_ESCAPE_XCTEST"], "60"],
    )
    Path(os.environ["HANG_CHILD_PID"]).write_text(str(child.pid), encoding="utf-8")
    Path(os.environ["HANG_CHILD_PGID"]).write_text(str(os.getpgid(child.pid)), encoding="utf-8")
    Path(os.environ["HANG_ROOT_PGID"]).write_text(str(os.getpgrp()), encoding="utf-8")
    Path(os.environ["PROCESS_SNAPSHOT_PATH"]).write_text(
        "\n".join(
            (
                f"{os.getpid()} {os.getppid()} {os.getpgrp()} {sys.executable} {__file__}",
                f"{child.pid} {os.getpid()} {os.getpgid(child.pid)} "
                f"{os.environ['FAKE_PGID_ESCAPE_XCTEST']}",
            )
        )
        + "\n",
        encoding="utf-8",
    )
    time.sleep(60)

try:
    filter_value = sys.argv[sys.argv.index("--filter") + 1]
except (ValueError, IndexError):
    raise SystemExit(91)
matched = [spec for spec in inventory if re.search(filter_value, spec)]
is_swift_testing = lambda spec: re.search(r"\([^\r\n]*\)$", spec) is not None
xctest = sum(not is_swift_testing(spec) for spec in matched)
swift_testing = sum(is_swift_testing(spec) for spec in matched)
assert "--disable-swift-testing" not in sys.argv and "--disable-xctest" not in sys.argv
print(f"Executed {xctest} tests, with 0 failures (0 unexpected)")
print(f"✔ Test run with {swift_testing} tests in 1 suite passed")
'''


FAKE_PGID_ESCAPE_XCTEST = r'''#!/usr/bin/env python3
import os
import time
from pathlib import Path

time.sleep(0.05)
try:
    os.setsid()
except PermissionError:
    os.setpgrp()
Path(os.environ["PGID_ESCAPE_READY"]).write_text(str(os.getpgrp()), encoding="utf-8")
time.sleep(60)
'''


FAKE_PS = r'''#!/usr/bin/env python3
import os
from pathlib import Path

snapshot = Path(os.environ["PROCESS_SNAPSHOT_PATH"])
if snapshot.exists():
    Path(os.environ["PROCESS_SNAPSHOT_OBSERVED"]).write_text("observed\n", encoding="utf-8")
    print(snapshot.read_text(encoding="utf-8"), end="")
'''


INVALID_UTF8_FAKE_PS = r'''#!/usr/bin/env python3
import sys

sys.stdout.buffer.write(
    b"101 1 7 /usr/bin/fixture\x95\n"
    b"202 101 7 /usr/bin/fixture-child\n"
)
'''


FAILING_FAKE_PS = r'''#!/usr/bin/env python3
raise SystemExit(1)
'''


SLOW_FAKE_PS = r'''#!/usr/bin/env python3
import os
import time
from pathlib import Path

Path(os.environ["SLOW_PS_STARTED"]).write_text("started\n", encoding="utf-8")
time.sleep(10)
'''


FAKE_SAMPLE = r'''#!/usr/bin/env python3
import json
import os
import sys
from pathlib import Path

log_path = Path(os.environ["SAMPLE_CALL_LOG"])
calls = json.loads(log_path.read_text(encoding="utf-8")) if log_path.exists() else []
calls.append(sys.argv[1:])
log_path.write_text(json.dumps(calls), encoding="utf-8")
if "-file" in sys.argv:
    Path(sys.argv[sys.argv.index("-file") + 1]).write_text("synthetic sample\n", encoding="utf-8")
'''


FAKE_XCRUN = r'''#!/usr/bin/env python3
import json
import os
import sys
from pathlib import Path

log_path = Path(os.environ["XCRUN_CALL_LOG"])
calls = json.loads(log_path.read_text(encoding="utf-8")) if log_path.exists() else []
calls.append(sys.argv[1:])
log_path.write_text(json.dumps(calls), encoding="utf-8")
if os.environ.get("XCRUN_FAIL") == "1":
    raise SystemExit(71)
if sys.argv[1:3] == ["llvm-cov", "export"]:
    print(json.dumps({"data": [{"files": [{"filename": "Sources/Fixture.swift", "summary": {"lines": {"count": 1, "covered": 1}}, "segments": [[1, 1, 1, 1, 0]]}]}]}))
    raise SystemExit(0)
if len(sys.argv) < 3 or sys.argv[1] != "llvm-profdata":
    raise SystemExit(72)
if sys.argv[1:3] == ["llvm-profdata", "merge"]:
    output = Path(sys.argv[sys.argv.index("-o") + 1])
    inputs = [Path(value) for value in sys.argv[3:] if value not in {"-sparse", "-o", str(output)}]
    log_path.with_suffix(".inputs").write_text("".join(path.read_text() for path in inputs))
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text("merged\n" + "\n".join(path.name for path in inputs), encoding="utf-8")
    raise SystemExit(0)
raise SystemExit(72)
'''


def fixture_inventory() -> list[str]:
    rows = [
        "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting1",
        "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting2",
        "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting3",
        "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting4",
        "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting5",
        "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting6",
    ]
    rows.extend(
        (
            "PersonalSitePublisherMacTests.WebContentNetworkSecurityTests/testContentRule",
            "PersonalSitePublisherMacTests.WebContentNetworkSecurityTests/testContentSecurityPolicy",
            "PersonalSitePublisherMacTests.WebContentNetworkSecurityTests/testNetworkImages",
        )
    )
    rows.extend(
        f"PersonalSitePublisherMacTests.MacSuite{index}/testValue"
        for index in range(1, 8)
    )
    rows.extend(
        f"PersonalSitePublisherMacTests.MacLarge/testValue{index}"
        for index in range(1, 62)
    )
    rows.extend(
        f"PublishingWorkbenchCoreTests.CoreSuite{index}/testValue"
        for index in range(1, 14)
    )
    rows.extend(
        f"PublishingWorkbenchCoreTests.RepositorySuite{suite}/testValue{index}"
        for suite in range(1, 5)
        for index in range(1, 22)
    )
    rows.extend(
        f"PublishingWorkbenchCoreTests.RepositoryLarge/testValue{index}"
        for index in range(1, 42)
    )
    rows.extend(
        (
            "PublishingWorkbenchCoreTests.AIModelDiscoveryServiceTests/testCatalog",
            "PublishingWorkbenchCoreTests.AIModelDiscoveryServiceTests/testProxy",
        )
    )
    rows.extend(
        f"PublishingWorkbenchCoreTests.CoreLarge/testValue{index}"
        for index in range(1, 152)
    )
    rows.append(
        "PublishingWorkbenchCoreTests.SwiftTestingSuite/"
        "valueContract(value: Int, expected: String)"
    )
    rows.extend(
        f"PublishingMarkdownCoreTests.MarkdownLarge/testValue{index}"
        for index in range(1, 202)
    )
    rows.extend(
        (
            "PublishingMarkdownCoreTests.MarkdownSuite/testParser",
            "PublishingMarkdownCoreTests.MarkdownSuite/testRenderer",
            "PublishingGitCoreTests.GitSuite/testRunner",
            "PublishingGitCoreTests.GitSuite/testRemote",
            "PublishingDomainContractsTests.DomainSuite/testContract",
            "PublishingAICoreTests.AISuite/testProvider",
            "PublishingCoreSupportTests.SupportSuite/testReader",
            "PublishingKnowledgeCoreTests.KnowledgeSuite/testSearch",
        )
    )
    return sorted(rows)


def make_fixture(
    *,
    coverage_minimal: bool = False,
    extra_target: bool = False,
    duplicate_inventory: bool = False,
    raise_baseline: bool = False,
    missing_suite: str | None = None,
    unknown_inventory: bool = False,
    missing_baseline_target: str | None = None,
    extra_baseline_target: str | None = None,
) -> tuple[tempfile.TemporaryDirectory[str], Path, dict[str, str]]:
    temporary = tempfile.TemporaryDirectory(prefix="swift-test-processes.")
    root = Path(temporary.name)
    script_dir = root / "script"
    bin_dir = root / "bin"
    script_dir.mkdir()
    bin_dir.mkdir()
    shutil.copy2(RUNNER, script_dir / RUNNER.name)
    shutil.copy2(HELPER, script_dir / HELPER.name)
    shutil.copy2(CACHE_MANAGER, script_dir / CACHE_MANAGER.name)
    shutil.copy2(COVERAGE_GATE, script_dir / COVERAGE_GATE.name)
    shutil.copy2(QUALITY_COMMON, script_dir / QUALITY_COMMON.name)
    (script_dir / RUNNER.name).chmod(0o755)
    (script_dir / HELPER.name).chmod(0o755)
    (root / "Package.swift").write_text(
        PACKAGE_TEMPLATE.format(
            test_targets="".join(
                FIXTURE_TEST_TARGET_TEMPLATE.format(target=target)
                for target in FIXTURE_TEST_TARGETS
            ),
            extra_target=(
                '    .testTarget(name: "FutureTests", dependencies: ["App"]),\n'
                if extra_target
                else ""
            )
        ),
        encoding="utf-8",
    )
    if coverage_minimal:
        (root / "Sources").mkdir()
        (root / "Sources" / "Fixture.swift").write_text(
            "public struct Fixture {}\n", encoding="utf-8"
        )

    inventory = fixture_inventory()
    if coverage_minimal:
        inventory = [
            "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting1",
            "PersonalSitePublisherMacTests.SettingsSearchAndSavePresentationTests/testSetting2",
            "PublishingWorkbenchCoreTests.CoreSuite1/testValue1",
            "PublishingWorkbenchCoreTests.CoreSuite1/testValue2",
            *[
                f"{target}.MinimalSuite/testValue"
                for target in FIXTURE_TEST_TARGETS
                if target not in {
                    "PersonalSitePublisherMacTests",
                    "PublishingWorkbenchCoreTests",
                }
            ],
        ]
    if missing_suite is not None:
        inventory = [
            row
            for row in inventory
            if f".{missing_suite}/" not in row
        ]
    if extra_target:
        inventory.append("FutureTests.FutureSuite/testFuture")
    if unknown_inventory:
        inventory.append("UnknownInventoryTests.UnknownSuite/testUnknown")
    if duplicate_inventory:
        inventory.append(inventory[0])
    inventory_path = root / "inventory-source.txt"
    inventory_path.write_text("\n".join(inventory) + "\n", encoding="utf-8")
    counts = {
        target: sum(row.startswith(f"{target}.") for row in inventory)
        for target in FIXTURE_TEST_TARGETS
    }
    if extra_target:
        counts["FutureTests"] = 1
    baseline_targets = dict(counts)
    baseline_targets["PersonalSitePublisherMacTests"] += int(raise_baseline)
    if missing_baseline_target is not None:
        baseline_targets.pop(missing_baseline_target, None)
    if extra_baseline_target is not None:
        baseline_targets[extra_baseline_target] = 1
    (script_dir / "quality_baselines.json").write_text(
        json.dumps(
            {
                "schemaVersion": 1,
                "swiftTestMinimumCountsByTarget": baseline_targets,
            }
        ),
        encoding="utf-8",
    )

    fake_swift = bin_dir / "swift"
    fake_swift.write_text(FAKE_SWIFT, encoding="utf-8")
    fake_swift.chmod(0o755)
    fake_ps = bin_dir / "ps"
    fake_ps.write_text(FAKE_PS, encoding="utf-8")
    fake_ps.chmod(0o755)
    invalid_utf8_ps = bin_dir / "invalid-utf8-ps"
    invalid_utf8_ps.write_text(INVALID_UTF8_FAKE_PS, encoding="utf-8")
    invalid_utf8_ps.chmod(0o755)
    failing_ps = bin_dir / "failing-ps"
    failing_ps.write_text(FAILING_FAKE_PS, encoding="utf-8")
    failing_ps.chmod(0o755)
    fake_sample = bin_dir / "sample"
    fake_sample.write_text(FAKE_SAMPLE, encoding="utf-8")
    fake_sample.chmod(0o755)
    fake_xcrun = bin_dir / "xcrun"
    fake_xcrun.write_text(FAKE_XCRUN, encoding="utf-8")
    fake_xcrun.chmod(0o755)
    fake_xctest = bin_dir / "Fixture.xctest"
    fake_xctest.symlink_to("/bin/sleep")
    fake_pgid_escape_xctest = bin_dir / "PGIDEscapeFixture.xctest"
    fake_pgid_escape_xctest.write_text(FAKE_PGID_ESCAPE_XCTEST, encoding="utf-8")
    fake_pgid_escape_xctest.chmod(0o755)

    paths = {
        "call_log": str(root / "calls.json"),
        "sample_call_log": str(root / "sample-calls.json"),
        "env_log": str(root / "swift-env.json"),
        "inventory": str(inventory_path),
        "hang_child_pid": str(root / "hang-child.pid"),
        "hang_child_pgid": str(root / "hang-child.pgid"),
        "hang_root_pgid": str(root / "hang-root.pgid"),
        "process_snapshot": str(root / "process-snapshot.txt"),
        "process_snapshot_observed": str(root / "process-snapshot-observed.txt"),
        "slow_ps_started": str(root / "slow-ps-started.txt"),
        "fake_swift": str(fake_swift),
        "fake_ps": str(fake_ps),
        "invalid_utf8_ps": str(invalid_utf8_ps),
        "failing_ps": str(failing_ps),
        "fake_sample": str(fake_sample),
        "fake_xcrun": str(fake_xcrun),
        "xcrun_call_log": str(root / "xcrun-calls.json"),
        "fake_xctest": str(fake_xctest),
        "fake_pgid_escape_xctest": str(fake_pgid_escape_xctest),
        "pgid_escape_ready": str(root / "pgid-escape-ready"),
    }
    return temporary, root, paths


def fixture_environment(paths: dict[str, str], **extra: str) -> dict[str, str]:
    environment = os.environ.copy()
    for key in (
        "HOME",
        "SWIFT_BUILD_HOME",
        "SWIFT_TEST_HOME",
        "XDG_CACHE_HOME",
        "CLANG_MODULE_CACHE_PATH",
        "SWIFT_MODULE_CACHE_PATH",
        "SWIFT_TEST_WARNINGS_AS_ERRORS",
        "SWIFT_TEST_CONFIGURATION",
        "SWIFT_TEST_ENABLE_COVERAGE",
        "XCRUN_BIN",
    ):
        environment.pop(key, None)
    environment.pop("SWIFT_TEST_SHARD_TIMEOUT_SECONDS", None)
    environment.pop("SWIFT_TEST_SHARD_RETRIES", None)
    environment.pop("SWIFT_TEST_TERMINATION_GRACE_SECONDS", None)
    environment.update(
        {
            "PYTHONDONTWRITEBYTECODE": "1",
            "SWIFT_BIN": paths["fake_swift"],
            "SAMPLE_BIN": paths["fake_sample"],
            "SWIFT_CALL_LOG": paths["call_log"],
            "SAMPLE_CALL_LOG": paths["sample_call_log"],
            "SWIFT_ENV_LOG": paths["env_log"],
            "SWIFT_INVENTORY": paths["inventory"],
            "PS_BIN": paths["fake_ps"],
            "FAKE_XCTEST": paths["fake_xctest"],
            "FAKE_PGID_ESCAPE_XCTEST": paths["fake_pgid_escape_xctest"],
            "HANG_CHILD_PID": paths["hang_child_pid"],
            "HANG_CHILD_PGID": paths["hang_child_pgid"],
            "HANG_ROOT_PGID": paths["hang_root_pgid"],
            "PROCESS_SNAPSHOT_PATH": paths["process_snapshot"],
            "PROCESS_SNAPSHOT_OBSERVED": paths["process_snapshot_observed"],
            "SLOW_PS_STARTED": paths["slow_ps_started"],
            "PGID_ESCAPE_READY": paths["pgid_escape_ready"],
            "XCRUN_BIN": paths["fake_xcrun"],
            "XCRUN_CALL_LOG": paths["xcrun_call_log"],
            "SWIFT_TEST_LIST_TIMEOUT_SECONDS": "5",
            **extra,
        }
    )
    return environment


def run_fixture(root: Path, paths: dict[str, str], **extra: str) -> subprocess.CompletedProcess[str]:
    # The expanded inventory runs 45 child commands plus their process
    # snapshots. This watchdog covers the whole fixture, including interpreter
    # startup; per-child timeouts and cleanup deadlines remain independently
    # exercised by the failure-path tests.
    return subprocess.run(
        [str(root / "script" / RUNNER.name)],
        cwd=root,
        env=fixture_environment(paths, **extra),
        text=True,
        capture_output=True,
        timeout=60,
    )


def read_calls(paths: dict[str, str]) -> list[list[str]]:
    path = Path(paths["call_log"])
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else []


def read_environment_calls(paths: dict[str, str]) -> list[dict[str, str | None]]:
    path = Path(paths["env_log"])
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else []


def read_xcrun_calls(paths: dict[str, str]) -> list[list[str]]:
    path = Path(paths["xcrun_call_log"])
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else []


def read_result(root: Path) -> dict[str, object]:
    return json.loads(
        (root / ".build" / "swift-test-shards" / "result.json").read_text(encoding="utf-8")
    )


def process_exists(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def wait_for_path(path: Path, timeout: float = 4.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            return
        time.sleep(0.02)
    raise AssertionError(f"timed out waiting for {path}")


def test_successful_partition_and_exact_argv() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths)
        assert result.returncode == 0, result.stderr
        calls = read_calls(paths)
        assert calls[0] == [
            "test",
            "--build-system",
            "native",
            "--configuration",
            "debug",
            "-Xswiftc",
            "-strict-concurrency=complete",
            "-Xswiftc",
            "-warnings-as-errors",
            "list",
        ]
        assert all(
            call[:7] == ["test", "--build-system", "native", "--configuration", "debug", "--skip-build", "--filter"]
            and "--disable-sandbox" not in call
            and "--skip" not in call
            for call in calls[1:]
        )
        payload = read_result(root)
        assert payload["status"] == "passed", payload
        assert payload["swiftTestConfiguration"] == "debug", payload
        shards = payload["shards"]
        assert len(calls) == len(shards) + 1
        assigned = [test for shard in shards for test in shard["tests"]]
        assert sorted(assigned) == fixture_inventory()
        assert len(assigned) == len(set(assigned))
        settings = [shard for shard in shards if shard["slug"].startswith("settings-")]
        assert len(settings) == 6
        assert all(len(shard["tests"]) == 1 for shard in settings)
        cache = [shard for shard in shards if shard["slug"] == "cache"]
        assert not cache
        web_content_security = [
            shard for shard in shards if shard["slug"] == "web-content-security"
        ]
        assert len(web_content_security) == 1
        assert len(web_content_security[0]["tests"]) == 3
        assert web_content_security[0]["filter"] == (
            r"^PersonalSitePublisherMacTests\.(WebContentNetworkSecurityTests)/"
        )
        mac_cases = [
            shard
            for shard in shards
            if shard["slug"].startswith("settings-")
        ]
        assert len(mac_cases) == 6
        assert all(len(shard["tests"]) == 1 for shard in mac_cases)
        assert all(
            shard["filter"] == f"^{re.escape(shard['tests'][0])}$"
            for shard in mac_cases
        )
        mac_batches = [
            shard for shard in shards if shard["slug"].startswith("mac-batch-")
        ]
        assert len(mac_batches) == 4
        assert sum(len(shard["tests"]) for shard in mac_batches) == 68
        assert all(
            len({test.split("/", 1)[0] for test in shard["tests"]}) <= 4
            for shard in mac_batches
        )
        mac_large = [
            shard
            for shard in mac_batches
            if all(".MacLarge/" in test for test in shard["tests"])
        ]
        assert [len(shard["tests"]) for shard in mac_large] == [60, 1]
        assert [shard["slug"] for shard in mac_large] == [
            "mac-batch-01",
            "mac-batch-02",
        ]
        core_cases = [
            shard for shard in shards if shard["slug"].startswith("core-case-")
        ]
        assert len(core_cases) == 2
        assert all(len(shard["tests"]) == 1 for shard in core_cases)
        assert {
            test.split("/", 1)[0].rsplit(".", 1)[-1]
            for shard in core_cases
            for test in shard["tests"]
        } == {"AIModelDiscoveryServiceTests"}
        assert all(
            shard["filter"] == f"^{re.escape(shard['tests'][0])}$"
            for shard in core_cases
        )
        repository_batches = [
            shard for shard in shards if shard["slug"].startswith("core-repository-")
        ]
        assert [len(shard["tests"]) for shard in repository_batches] == [10, 10, 10, 10, 1] + [10, 10, 1] * 4
        assert all(
            len({test.split("/", 1)[0] for test in shard["tests"]}) <= 2
            for shard in repository_batches
        )
        assert all(
            ".Repository" not in test
            for shard in shards
            if not shard["slug"].startswith("core-repository-")
            for test in shard["tests"]
        )
        core = [
            shard
            for shard in shards
            if shard["slug"].startswith("core-")
            and not shard["slug"].startswith("core-case-")
            and not shard["slug"].startswith("core-repository-")
        ]
        assert len(core) == 4
        core_large = [
            shard
            for shard in core
            if all(".CoreLarge/" in test for test in shard["tests"])
        ]
        assert [len(shard["tests"]) for shard in core_large] == [150, 1]
        assert [shard["slug"] for shard in core_large] == ["core-01", "core-02"]
        leaf_targets = set(FIXTURE_TEST_TARGETS) - {
            "PersonalSitePublisherMacTests",
            "PublishingWorkbenchCoreTests",
        }
        inventory = payload["inventory"]
        assert set(inventory["targets"]) == set(FIXTURE_TEST_TARGETS)
        assert set(inventory["countsByTarget"]) == set(FIXTURE_TEST_TARGETS)
        assert set(inventory["shardsByTarget"]) == set(FIXTURE_TEST_TARGETS)
        assert all(inventory["shardsByTarget"][target] for target in FIXTURE_TEST_TARGETS)
        assert all(
            inventory["shardsByTarget"][target][0].startswith("leaf-")
            for target in leaf_targets
        )
        assert {
            test.split(".", 1)[0]
            for shard in shards
            if shard["slug"].startswith("leaf-")
            for test in shard["tests"]
        } == leaf_targets
        markdown_large = [
            shard
            for shard in shards
            if all(".MarkdownLarge/" in test for test in shard["tests"])
        ]
        assert [len(shard["tests"]) for shard in markdown_large] == [200, 1]
        assert [shard["slug"] for shard in markdown_large] == [
            "leaf-01-publishingmarkdowncoretests-01",
            "leaf-01-publishingmarkdowncoretests-02",
        ]
        oversized_suite_chunks = mac_large + core_large + markdown_large
        for shard in oversized_suite_chunks:
            assert shard["filter"].startswith("^(?:")
            assert shard["filter"].endswith(")$")
            matcher = re.compile(shard["filter"])
            assert {
                test for test in fixture_inventory() if matcher.search(test)
            } == set(shard["tests"])
        for shard in shards:
            target = shard["tests"][0].split(".", 1)[0]
            maximum_tests = (
                60
                if target == "PersonalSitePublisherMacTests"
                else 150
                if target == "PublishingWorkbenchCoreTests"
                else 200
            )
            assert len(shard["tests"]) <= maximum_tests
            if shard in core:
                suites = {test.split("/", 1)[0] for test in shard["tests"]}
                assert len(suites) <= 12
            if shard["slug"].startswith("mac-batch-"):
                suites = {test.split("/", 1)[0] for test in shard["tests"]}
                assert len(suites) <= 4
            assert shard["executedXCTestCount"] == shard["expectedXCTestCount"]
            assert shard["executedSwiftTestingCount"] == shard["expectedSwiftTestingCount"]
            assert "timeoutSeconds: 120.0" in Path(shard["logPath"]).read_text(encoding="utf-8")
            assert "terminationGraceSeconds: 2.0" in Path(shard["logPath"]).read_text(encoding="utf-8")
        assert payload["swiftTestBuildArguments"] == [
            "-Xswiftc",
            "-strict-concurrency=complete",
            "-Xswiftc",
            "-warnings-as-errors",
        ]


def test_process_snapshot_replaces_invalid_utf8_and_retains_ids() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        runner = runpy.run_path(str(root / "script" / HELPER.name))
        previous_ps = os.environ.get("PS_BIN")
        # A newly created executable can incur macOS first-launch assessment.
        # This fixture tests decoding, not cold executable startup latency.
        subprocess.run([paths["invalid_utf8_ps"]], check=True, capture_output=True, timeout=10)
        os.environ["PS_BIN"] = paths["invalid_utf8_ps"]
        try:
            rows = runner["process_snapshot"]()
        finally:
            if previous_ps is None:
                os.environ.pop("PS_BIN", None)
            else:
                os.environ["PS_BIN"] = previous_ps
        assert [row[:3] for row in rows] == [(101, 1, 7), (202, 101, 7)]
        assert rows[0][3].startswith("/usr/bin/fixture")
        assert "\ufffd" in rows[0][3]
        assert rows[1][3] == "/usr/bin/fixture-child"


def test_swift_cache_environment_is_local_and_explicit_values_are_preserved() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths, HOME="/inherited/user-home")
        assert result.returncode == 0, result.stderr
        environment_calls = read_environment_calls(paths)
        assert environment_calls
        expected_keys = {
            "HOME",
            "XDG_CACHE_HOME",
            "CLANG_MODULE_CACHE_PATH",
            "SWIFT_MODULE_CACHE_PATH",
        }
        assert all(set(call) == expected_keys for call in environment_calls)
        for key in expected_keys:
            values = {call[key] for call in environment_calls}
            assert len(values) == 1
            value = next(iter(values))
            assert value is not None
            assert value.startswith(str(root.resolve() / ".build" / "swift-test-shards"))
            assert Path(value).exists()

    temporary, root, paths = make_fixture()
    with temporary:
        build_home = root / "caller-build-home"
        result = run_fixture(root, paths, SWIFT_BUILD_HOME=str(build_home))
        assert result.returncode == 0, result.stderr
        environment_calls = read_environment_calls(paths)
        assert environment_calls
        assert all(call["HOME"] == str(build_home) for call in environment_calls)
        assert all(
            value is not None and value.startswith(str(build_home))
            for call in environment_calls
            for key, value in call.items()
            if key != "HOME"
        )

    temporary, root, paths = make_fixture()
    with temporary:
        explicit = {
            "SWIFT_BUILD_HOME": str(root / "lower-priority-build-home"),
            "SWIFT_TEST_HOME": str(root / "caller-home"),
            "XDG_CACHE_HOME": str(root / "caller-xdg-cache"),
            "CLANG_MODULE_CACHE_PATH": str(root / "caller-clang-cache"),
            "SWIFT_MODULE_CACHE_PATH": str(root / "caller-swift-cache"),
        }
        result = run_fixture(root, paths, **explicit)
        assert result.returncode == 0, result.stderr
        environment_calls = read_environment_calls(paths)
        assert environment_calls
        expected = {
            "HOME": explicit["SWIFT_TEST_HOME"],
            "XDG_CACHE_HOME": explicit["XDG_CACHE_HOME"],
            "CLANG_MODULE_CACHE_PATH": explicit["CLANG_MODULE_CACHE_PATH"],
            "SWIFT_MODULE_CACHE_PATH": explicit["SWIFT_MODULE_CACHE_PATH"],
        }
        assert all(call == expected for call in environment_calls)
        payload = read_result(root)
        assert payload["swiftCacheEnvironment"] == expected


def test_warnings_as_errors_can_be_explicitly_disabled() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths, SWIFT_TEST_WARNINGS_AS_ERRORS="0")
        assert result.returncode == 0, result.stderr
        calls = read_calls(paths)
        assert calls[0] == [
            "test",
            "--build-system",
            "native",
            "--configuration",
            "debug",
            "-Xswiftc",
            "-strict-concurrency=complete",
            "list",
        ]
        payload = read_result(root)
        assert payload["swiftTestBuildArguments"] == [
            "-Xswiftc",
            "-strict-concurrency=complete",
        ]


def test_release_configuration_reaches_inventory_and_every_shard() -> None:
    temporary, root, paths = make_fixture(coverage_minimal=True)
    with temporary:
        result = run_fixture(root, paths, SWIFT_TEST_CONFIGURATION="release")
        assert result.returncode == 0, result.stderr
        calls = read_calls(paths)
        payload = read_result(root)
        assert payload["swiftTestConfiguration"] == "release", payload
        assert payload["status"] == "passed", payload
        assert len(calls) == len(payload["shards"]) + 1
        assert calls[0][-1] == "list" and "--skip-build" not in calls[0]
        assert "-strict-concurrency=complete" in calls[0]
        assert "-warnings-as-errors" in calls[0]
        assert all(call[call.index("--configuration") + 1] == "release" for call in calls)
        assert all("--skip-build" in call for call in calls[1:])
        assigned = [test for shard in payload["shards"] for test in shard["tests"]]
        assert sorted(assigned) == sorted(Path(paths["inventory"]).read_text().splitlines())
        assert len(assigned) == len(set(assigned))


def test_invalid_build_configuration_fails_before_swift() -> None:
    temporary, root, paths = make_fixture(coverage_minimal=True)
    with temporary:
        result = run_fixture(root, paths, SWIFT_TEST_CONFIGURATION="Release")
        assert result.returncode == 2, result
        assert "SWIFT_TEST_CONFIGURATION must be debug or release" in result.stderr
        assert read_calls(paths) == []
        payload = read_result(root)
        assert payload["status"] == "failed", payload
        assert payload["swiftTestConfiguration"] is None, payload


def test_coverage_is_opt_in_and_merges_each_shard_profile(configuration: str = "debug") -> None:
    temporary, root, paths = make_fixture(coverage_minimal=True)
    with temporary:
        stale = root / ".build" / "debug" / "codecov" / "stale.profraw"
        stale.parent.mkdir(parents=True, exist_ok=True)
        stale.write_text("stale\n", encoding="utf-8")
        # A stale opposite-configuration description must never be selected.
        other_configuration = "debug" if configuration == "release" else "release"
        other_description = root / ".build" / other_configuration / "description.json"
        other_description.parent.mkdir(parents=True, exist_ok=True)
        other_description.write_text("{}\n", encoding="utf-8")
        result = run_fixture(root, paths, SWIFT_TEST_ENABLE_COVERAGE="1",
                             SWIFT_TEST_CONFIGURATION=configuration)
        assert result.returncode == 0, result.stderr
        calls = read_calls(paths)
        assert calls[0][0] == "build" and "--build-tests" in calls[0]
        assert all("--disable-sandbox" not in call for call in calls)
        assert "--enable-code-coverage" in calls[0]
        assert "-strict-concurrency=complete" in calls[0] and "-warnings-as-errors" in calls[0]
        assert ("-enable-testing" in calls[0]) == (configuration == "release")
        if configuration == "release":
            assert calls[0][calls[0].index("-enable-testing") - 1] == "-Xswiftc"
        assert sum(call[0] == "build" for call in calls) == 1
        assert calls[1][0] == "test" and calls[1][-1] == "list"
        assert "--skip-build" in calls[1]
        assert "--enable-code-coverage" not in calls[1]
        env_calls = read_environment_calls(paths)
        assert env_calls[1].get("LLVM_PROFILE_FILE") == os.devnull, env_calls[1]
        assert all(
            call[0:2] == ["test", "--build-system"]
            and "--skip-build" in call
            and "--enable-code-coverage" not in call
            for call in calls[2:]
        )
        profile = root.resolve() / ".build" / configuration / "codecov" / "%m-%p.profraw"
        assert all(env.get("LLVM_PROFILE_FILE") == str(profile) for env in env_calls[2:])
        payload = read_result(root)
        coverage = payload["coverage"]
        assert payload["swiftTestConfiguration"] == configuration, payload
        assert all(call[call.index("--configuration") + 1] == configuration for call in calls)
        assert coverage["configuration"] == configuration, payload
        assert Path(coverage["testBinary"]).parents[3] == root.resolve() / ".build" / configuration
        assert Path(coverage["codecovDirectory"]) == root.resolve() / ".build" / configuration / "codecov"
        assert len(calls) == len(payload["shards"]) + 2
        assert payload["coverageBuildCommand"][1:] == calls[0]
        assert payload["inventoryCommand"][1:] == calls[1]
        assert coverage["enabled"] is True
        assert coverage["status"] == "passed", payload
        assert coverage["profileCount"] == len(payload["shards"])
        assert coverage["collectedShardCount"] == len(payload["shards"])
        assert len(coverage["profiles"]) == coverage["profileCount"]
        assert len(set(coverage["profiles"])) == coverage["profileCount"]
        xcrun = read_xcrun_calls(paths)
        assert len(xcrun) == 2
        assert xcrun[0][:3] == ["llvm-profdata", "merge", "-sparse"]
        assert xcrun[1][:2] == ["llvm-cov", "export"]
        assert all(name not in " ".join(xcrun[0]) for name in ("stale.profraw",))
        assert all(profile in xcrun[0] for profile in coverage["profiles"])


def test_coverage_default_keeps_argv_and_reports_disabled() -> None:
    temporary, root, paths = make_fixture(coverage_minimal=True)
    with temporary:
        result = run_fixture(root, paths)
        assert result.returncode == 0, result.stderr
        calls = read_calls(paths)
        assert "--enable-code-coverage" not in " ".join(calls[0])
        assert all("--enable-code-coverage" not in " ".join(call) for call in calls[1:])
        assert read_result(root)["coverage"] == {"enabled": False, "status": "disabled"}
        assert read_xcrun_calls(paths) == []


def test_invalid_coverage_configuration_fails_before_swift() -> None:
    temporary, root, paths = make_fixture(coverage_minimal=True)
    with temporary:
        result = run_fixture(root, paths, SWIFT_TEST_ENABLE_COVERAGE="perhaps")
        assert result.returncode == 2, result
        assert "SWIFT_TEST_ENABLE_COVERAGE must be a boolean value" in result.stderr
        assert read_calls(paths) == []


def test_coverage_missing_profile_or_bad_count_fails_closed() -> None:
    for environment, expected in (
        ({"SWIFT_COVERAGE_NO_RAW": "1"}, "coverage"),
        ({"SWIFT_COVERAGE_BAD_COUNT": "1"}, "completed test counts"),
        ({"SWIFT_COVERAGE_FAIL_SHARD": "1"}, "failed"),
        ({"XCRUN_FAIL": "1"}, "coverage"),
        ({"SWIFT_COVERAGE_BUILD_FAIL": "1"}, "build"),
        ({"SWIFT_COVERAGE_MISSING_DESCRIPTION": "1"}, "description"),
        ({"SWIFT_COVERAGE_MISSING_BINARY": "1"}, "coverage test product"),
        ({"SWIFT_COVERAGE_BAD_BINARY": "1"}, "coverage test product"),
        ({"SWIFT_COVERAGE_SOURCE_DRIFT": "1"}, "inputs changed"),
    ):
        temporary, root, paths = make_fixture(coverage_minimal=True)
        with temporary:
            result = run_fixture(root, paths, SWIFT_TEST_ENABLE_COVERAGE="1", **environment)
            assert result.returncode != 0, (environment, result)
            payload = read_result(root)
            assert payload["status"] in {"failed", "timed_out"}, payload
            assert expected.lower() in result.stderr.lower() or expected.lower() in json.dumps(payload).lower()
            if "XCRUN_FAIL" not in environment:
                assert read_xcrun_calls(paths) == [], environment


def test_coverage_timeout_retry_collects_only_final_attempt() -> None:
    temporary, root, paths = make_fixture(coverage_minimal=True)
    with temporary:
        result = run_fixture(
            root,
            paths,
            SWIFT_TEST_ENABLE_COVERAGE="1",
            SWIFT_HANG_AT="2",
            # Keep the fixture's real 60-second hang well above the timeout,
            # while allowing isolated Python process startup on a loaded host.
            SWIFT_TEST_SHARD_TIMEOUT_SECONDS="2.0",
            SWIFT_TEST_TERMINATION_GRACE_SECONDS="0.2",
        )
        assert result.returncode == 0, result.stderr
        payload = read_result(root)
        coverage = payload["coverage"]
        assert coverage["status"] == "passed"
        assert coverage["profileCount"] == len(payload["shards"])
        assert coverage["collectedShardCount"] == len(payload["shards"])
        retried = [shard for shard in payload["shards"] if len(shard["attempts"]) == 2]
        assert len(retried) == 1, payload
        assert [attempt["status"] for attempt in retried[0]["attempts"]] == ["timed_out", "passed"]
        assert sum("-attempt-2-" in path for path in coverage["profiles"]) == 1
        assert all(not Path(path).exists() for path in coverage["profiles"])
        raw_text = Path(paths["xcrun_call_log"]).with_suffix(".inputs").read_text()
        assert "shard=2;" not in raw_text and "shard=3;" in raw_text


def test_invalid_warnings_as_errors_configuration_fails_closed() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths, SWIFT_TEST_WARNINGS_AS_ERRORS="maybe")
        assert result.returncode == 2, result
        assert "SWIFT_TEST_WARNINGS_AS_ERRORS must be a boolean value" in result.stderr
        assert read_calls(paths) == []
        assert read_result(root)["status"] == "failed"


def test_manifest_inventory_and_baseline_contracts() -> None:
    temporary, root, paths = make_fixture(extra_target=True)
    with temporary:
        result = run_fixture(root, paths)
        assert result.returncode == 0, result.stderr
        payload = read_result(root)
        assert payload["inventory"]["countsByTarget"]["FutureTests"] == 1
        assert payload["inventory"]["shardsByTarget"]["FutureTests"]

    for options, expected_message, expected_calls in (
        ({"unknown_inventory": True}, "unknown Swift test target", 1),
        ({"duplicate_inventory": True}, "duplicate test specifications", 1),
        ({"raise_baseline": True}, "fell below", 1),
        (
            {"missing_baseline_target": "PublishingMarkdownCoreTests"},
            "quality baselines must define every manifest Swift test target",
            0,
        ),
        (
            {"extra_baseline_target": "GhostTests"},
            "quality baselines must define every manifest Swift test target",
            0,
        ),
    ):
        temporary, root, paths = make_fixture(**options)
        with temporary:
            result = run_fixture(root, paths)
            assert result.returncode == 2, result
            assert expected_message in result.stderr
            assert len(read_calls(paths)) == expected_calls
            assert read_result(root)["status"] == "failed"

    for missing_suite in (
        "WorkbenchImageTwoTierCacheTests",
        "WebContentNetworkSecurityTests",
        "SettingsSearchAndSavePresentationTests",
    ):
        temporary, root, paths = make_fixture(missing_suite=missing_suite)
        with temporary:
            result = run_fixture(root, paths)
            assert result.returncode == 0, result.stderr


def test_shard_retry_configuration_is_bounded() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths, SWIFT_TEST_SHARD_RETRIES="2")
        assert result.returncode == 2, result
        assert "SWIFT_TEST_SHARD_RETRIES must be between 0 and 1" in result.stderr
        assert read_calls(paths) == []
        payload = read_result(root)
        assert payload["status"] == "failed"


def test_nonzero_shard_fails_fast_with_incremental_result() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths, SWIFT_FAIL_AT="4", SWIFT_FAIL_CODE="23")
        assert result.returncode == 23, result
        assert len(read_calls(paths)) == 4
        payload = read_result(root)
        assert payload["status"] == "failed"
        assert payload["returnCode"] == 23
        failed = next(shard for shard in payload["shards"] if shard["status"] == "failed")
        assert len(failed["attempts"]) == 1


def test_timeout_retries_once_then_passes_with_distinct_evidence() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(
            root,
            paths,
            SWIFT_HANG_AT="2",
            # The fake process still hangs for 60 seconds; this budget only
            # removes host startup jitter from the non-hanging retry shards.
            SWIFT_TEST_SHARD_TIMEOUT_SECONDS="2.0",
            SWIFT_TEST_TERMINATION_GRACE_SECONDS="0.2",
        )
        assert result.returncode == 0, result.stderr
        payload = read_result(root)
        assert payload["status"] == "passed"
        retried = next(
            shard for shard in payload["shards"] if shard["retryCount"] == 1
        )
        attempts = retried["attempts"]
        assert len(attempts) == 2, attempts
        assert attempts[0]["status"] == "timed_out", attempts
        assert attempts[0]["timedOut"] is True, attempts
        assert attempts[0]["retry"] is False, attempts
        assert attempts[1]["status"] == "passed", attempts
        assert attempts[1]["retry"] is True, attempts
        assert attempts[0]["logPath"] != attempts[1]["logPath"], attempts
        assert attempts[0]["samplePath"] != attempts[1]["samplePath"], attempts
        assert all(Path(attempt["logPath"]).exists() for attempt in attempts)
        assert Path(attempts[0]["samplePath"]).exists()
        assert retried["logPath"] == attempts[-1]["logPath"]
        assert retried["samplePath"] == attempts[-1]["samplePath"]


def test_repeated_timeout_retries_once_then_fails_closed() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(
            root,
            paths,
            SWIFT_HANG_AT="2",
            SWIFT_HANG_ALWAYS="1",
            SWIFT_TEST_SHARD_TIMEOUT_SECONDS="0.5",
            SWIFT_TEST_TERMINATION_GRACE_SECONDS="0.2",
        )
        assert result.returncode == 124, result
        payload = read_result(root)
        assert payload["status"] == "timed_out"
        timed_out = next(shard for shard in payload["shards"] if shard["status"] == "timed_out")
        attempts = timed_out["attempts"]
        assert len(attempts) == 2, attempts
        assert all(attempt["status"] == "timed_out" for attempt in attempts), attempts
        assert all(attempt["timedOut"] is True for attempt in attempts), attempts
        assert attempts[0]["logPath"] != attempts[1]["logPath"], attempts
        assert attempts[0]["samplePath"] != attempts[1]["samplePath"], attempts
        assert all(Path(attempt["logPath"]).exists() for attempt in attempts)


def test_timeout_samples_and_removes_child_process_group() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(
            root,
            paths,
            SWIFT_HANG_AT="2",
            SWIFT_TEST_SHARD_RETRIES="0",
            SWIFT_TEST_SHARD_TIMEOUT_SECONDS="0.5",
            SWIFT_TEST_TERMINATION_GRACE_SECONDS="0.2",
        )
        assert result.returncode == 124, result
        wait_for_path(Path(paths["hang_child_pid"]))
        child_pid = int(Path(paths["hang_child_pid"]).read_text(encoding="utf-8"))
        child_pgid = int(Path(paths["hang_child_pgid"]).read_text(encoding="utf-8"))
        root_pgid = int(Path(paths["hang_root_pgid"]).read_text(encoding="utf-8"))
        assert child_pgid != root_pgid
        time.sleep(0.1)
        assert not process_exists(child_pid), child_pid
        payload = read_result(root)
        assert payload["status"] == "timed_out"
        timed_out = next(shard for shard in payload["shards"] if shard["status"] == "timed_out")
        assert len(timed_out["attempts"]) == 1
        assert Path(timed_out["samplePath"]).exists()
        sample_calls = json.loads(Path(paths["sample_call_log"]).read_text(encoding="utf-8"))
        assert sample_calls and sample_calls[0][0] == str(child_pid)


def test_timeout_kills_descendant_after_it_changes_process_group() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        try:
            result = run_fixture(
                root,
                paths,
                SWIFT_PGID_ESCAPE_AT="2",
                PS_BIN=paths["failing_ps"],
                SWIFT_TEST_SHARD_RETRIES="0",
                SWIFT_TEST_SHARD_TIMEOUT_SECONDS="0.5",
                SWIFT_TEST_TERMINATION_GRACE_SECONDS="0.2",
            )
            assert result.returncode == 124, result
            wait_for_path(Path(paths["pgid_escape_ready"]))
            child_pid = int(Path(paths["hang_child_pid"]).read_text(encoding="utf-8"))
            child_pgid = int(Path(paths["hang_child_pgid"]).read_text(encoding="utf-8"))
            escaped_pgid = int(
                Path(paths["pgid_escape_ready"]).read_text(encoding="utf-8")
            )
            root_pgid = int(Path(paths["hang_root_pgid"]).read_text(encoding="utf-8"))
            assert child_pgid == root_pgid
            assert escaped_pgid != root_pgid
            time.sleep(0.1)
            assert not process_exists(child_pid), child_pid
        finally:
            if Path(paths["hang_child_pid"]).exists():
                child_pid = int(Path(paths["hang_child_pid"]).read_text(encoding="utf-8"))
                if process_exists(child_pid):
                    try:
                        os.kill(child_pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass


def test_leader_exit_cleans_detached_child_and_fails_missing_counts() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        result = run_fixture(root, paths, SWIFT_DETACHED_EXIT_AT="2")
        assert result.returncode == 2, result
        wait_for_path(Path(paths["hang_child_pid"]))
        child_pid = int(Path(paths["hang_child_pid"]).read_text(encoding="utf-8"))
        child_pgid = int(Path(paths["hang_child_pgid"]).read_text(encoding="utf-8"))
        root_pgid = int(Path(paths["hang_root_pgid"]).read_text(encoding="utf-8"))
        assert child_pgid != root_pgid
        time.sleep(0.1)
        assert not process_exists(child_pid), child_pid
        payload = read_result(root)
        assert payload["status"] == "failed"
        failed = next(
            shard for shard in payload["shards"] if shard["slug"] == "web-content-security"
        )
        assert failed["status"] == "failed"
        assert "completed test counts" in failed["error"]


def test_external_sigterm_is_forwarded_to_active_shard() -> None:
    temporary, root, paths = make_fixture()
    with temporary:
        process = subprocess.Popen(
            [str(root / "script" / RUNNER.name)],
            cwd=root,
            env=fixture_environment(
                paths,
                SWIFT_HANG_AT="2",
                SWIFT_TEST_SHARD_TIMEOUT_SECONDS="60",
            ),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        wait_for_path(Path(paths["hang_child_pid"]))
        child_pid = int(Path(paths["hang_child_pid"]).read_text(encoding="utf-8"))
        # First prove the detached child group was recorded.  Then replace ps
        # with a deliberately blocked implementation so the signal handler
        # must rely only on its recorded groups and still beat the outer
        # release gate's five-second SIGKILL deadline.
        wait_for_path(Path(paths["process_snapshot_observed"]))
        slow_ps = Path(paths["fake_ps"]).with_suffix(".replacement")
        slow_ps.write_text(SLOW_FAKE_PS, encoding="utf-8")
        slow_ps.chmod(0o755)
        os.replace(slow_ps, paths["fake_ps"])
        wait_for_path(Path(paths["slow_ps_started"]))
        process.send_signal(signal.SIGTERM)
        started_at = time.monotonic()
        assert process.wait(timeout=5) == 128 + signal.SIGTERM
        assert time.monotonic() - started_at < 4.5
        time.sleep(0.1)
        assert not process_exists(child_pid), child_pid


def main() -> int:
    subprocess.run(
        [sys.executable, str(ROOT / "script" / "test_run_swift_test_process.py")],
        check=True,
    )
    test_successful_partition_and_exact_argv()
    test_process_snapshot_replaces_invalid_utf8_and_retains_ids()
    test_swift_cache_environment_is_local_and_explicit_values_are_preserved()
    test_warnings_as_errors_can_be_explicitly_disabled()
    test_release_configuration_reaches_inventory_and_every_shard()
    test_invalid_build_configuration_fails_before_swift()
    test_coverage_is_opt_in_and_merges_each_shard_profile()
    test_coverage_is_opt_in_and_merges_each_shard_profile("release")
    test_coverage_default_keeps_argv_and_reports_disabled()
    test_invalid_coverage_configuration_fails_before_swift()
    test_coverage_missing_profile_or_bad_count_fails_closed()
    test_coverage_timeout_retry_collects_only_final_attempt()
    test_invalid_warnings_as_errors_configuration_fails_closed()
    test_manifest_inventory_and_baseline_contracts()
    test_shard_retry_configuration_is_bounded()
    test_nonzero_shard_fails_fast_with_incremental_result()
    test_timeout_retries_once_then_passes_with_distinct_evidence()
    test_repeated_timeout_retries_once_then_fails_closed()
    test_timeout_samples_and_removes_child_process_group()
    test_timeout_kills_descendant_after_it_changes_process_group()
    test_leader_exit_cleans_detached_child_and_fails_missing_counts()
    test_external_sigterm_is_forwarded_to_active_shard()
    print("swift test process runner contract: passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
