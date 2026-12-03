#!/usr/bin/env python3
"""Synchronize app/extension localization and validate Core presentation resources.

This extracts compiler-checked app-target localization keys, supplements them
with literal and semantic keys, and validates explicit CoreL10n calls used by
the app and Publishing Core services.
App Intents source resources and named-token shortcut phrase sets share the same master.
Share extension presentation uses its own catalog from that reviewed master.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import tempfile
import uuid
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
SOURCE_ROOT = ROOT / "Sources" / "PersonalSitePublisherMac"
CORE_SOURCE_ROOT = ROOT / "Sources" / "PublishingWorkbenchCore"
PUBLISHING_CORE_SOURCE_ROOTS = tuple(
    sorted(
        source_root
        for source_root in (ROOT / "Sources").glob("Publishing*")
        if source_root.is_dir()
        and (
            source_root.name.endswith("Core")
            or source_root.name == "PublishingCoreSupport"
        )
    )
)
SCREENSHOT_SUPPORT_SOURCE_ROOT = CORE_SOURCE_ROOT / "DebugSupport"
UI_SOURCE_ROOTS = (SOURCE_ROOT, SCREENSHOT_SUPPORT_SOURCE_ROOT)
CORE_RESOURCE_ROOT = ROOT / "Sources" / "PublishingCoreSupport" / "Resources"
WORKSPACE_MODELS_PATH = ROOT / "Sources" / "PublishingDomainContracts" / "WorkspaceRouteContracts.swift"
CATALOG_PATH = SOURCE_ROOT / "Resources" / "Localizable.xcstrings"
_DEFAULT_SOURCE_ROOT = SOURCE_ROOT
BROWSER_CATALOG_PATH = SOURCE_ROOT / "Resources" / "workbench-en.json"
_DEFAULT_BROWSER_CATALOG_PATH = BROWSER_CATALOG_PATH
SHORTCUT_SOURCE_ROOT = ROOT / "ShortcutExtension"
SHORTCUT_CATALOG_PATHS = {
    table: SHORTCUT_SOURCE_ROOT / f"{table}.xcstrings"
    for table in ("Localizable", "AppShortcuts")
}
SHARE_SOURCE_ROOT = ROOT / "ShareExtension"
SHARE_CATALOG_PATH = SHARE_SOURCE_ROOT / "Localizable.xcstrings"
TRANSLATION_PATH = ROOT / "script" / "ui_localization_translations.json"
TRANSLATION_PATHS = (
    TRANSLATION_PATH,
    *tuple(
        sorted(
            path
            for path in (ROOT / "script").glob("ui_*translations*.json")
            if path != TRANSLATION_PATH
        )
    ),
)
TRANSLATION_ARCHIVE_PATH = ROOT / "script" / "archive" / "ui-translations"
DYNAMIC_KEYS_PATH = ROOT / "script" / "ui_localization_dynamic_keys.json"
DYNAMIC_KEY_GROUPS = ("runtime", "sourceLiterals")
FORMAT_PATTERN = re.compile(
    r"%(?:\d+\$)?(?:@|[-+0-9.#]*(?:hh|h|ll|l|z|t|j)?[a-zA-Z])"
)
INTEGER_FORMAT_PATTERN = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|i|u|f|g|e)")
ENGLISH_PLURAL_COUNT_NOUN_PATTERN = re.compile(
    r"\b(?:"
    r"annotations|archives|articles|assets|attachments|backlinks|backups|blockers|"
    r"branches|candidates|captions|changes|characters|choices|commands|completions|"
    r"conflicts|conversations|copies|credentials|days|deletions|diagnostics|"
    r"dimensions|documents|drafts|entries|errors|excerpts|feeds|fields|files|filters|"
    r"hunks|identifiers|images|issues|items|lines|mappings|markers|matches|messages|"
    r"minutes|models|notes|occurrences|passages|paths|points|records|redirects|"
    r"references|replacements|requests|resources|rules|settings|snippets|"
    r"subscriptions|updates|vectors|versions|warnings|words"
    r")\b",
    re.IGNORECASE,
)
CJK_PATTERN = re.compile(r"[\u3400-\u9fff]")
SUSPICIOUS_LITERAL_EXPRESSION_PATTERN = re.compile(
    r"\([a-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*"
    r"(?:\s*[-+*/]\s*\d+)?\)"
)
WORKSPACE_SECTION_PATTERN = re.compile(
    r"public enum WorkspaceSection\b.*?^\}",
    re.DOTALL | re.MULTILINE,
)
WORKSPACE_SECTION_CASE_PATTERN = re.compile(r"^\s*case\s+([A-Za-z][A-Za-z0-9_]*)\s*$", re.MULTILINE)
LITERAL_LOCALIZATION_CALL_PREFIX_PATTERN = re.compile(
    r'(?:String\s*\(\s*localized:\s*|LocalizedStringKey\s*\(\s*|'
    r'(?:Text|Label|Button|Toggle|Picker|Section|Menu|GroupBox|LabeledContent|TextField|SecureField)\s*\(\s*|'
    r'\.(?:navigationTitle|help|alert|confirmationDialog)\s*\(\s*|'
    r'\.accessibility(?:Label|Hint|Value)\s*\(\s*)'
    r'"'
)
DISPLAY_NAME_SEMANTIC_KEY_PATTERN = re.compile(r'"(display\.[a-z0-9.-]+)"')
DIRECT_DISPLAY_NAME_PATTERN = re.compile(r"\.displayName\b")
NAMED_COMPONENT_TITLE_PATTERN = re.compile(
    r"\b(?:MetricTile|InspectorStatRow|"
    r"PublishDrawerCard|PublishDrawerStat|PublishDrawerInfoRow|SettingsConfigurationHealthItem|EmptyStateView)"
    r"\s*\([\s\S]{0,240}?\btitle:\s*\"((?:\\.|[^\"\\])*)\""
)
POSITIONAL_COMPONENT_TITLE_PATTERN = re.compile(
    r"\b(?:InspectorSection|AIChatInspectorSection|releaseRecordActionLabel)\s*\(\s*\"((?:\\.|[^\"\\])*)\""
)
EMPTY_STATE_MESSAGE_PATTERN = re.compile(
    r"\bEmptyStateView\s*\([\s\S]{0,320}?\bmessage:\s*\"((?:\\.|[^\"\\])*)\""
)
EMPTY_STATE_ACTION_TITLE_PATTERN = re.compile(
    r"\bEmptyStateView\s*\([\s\S]{0,520}?\bactionTitle:\s*\"((?:\\.|[^\"\\])*)\""
)
LOCALIZED_STRING_KEY_PROPERTY_PATTERN = re.compile(
    r"\b(?:var|let)\s+[A-Za-z][A-Za-z0-9_]*\s*:\s*LocalizedStringKey\s*\{([\s\S]{0,4000}?)\n\s{2}\}",
    re.MULTILINE,
)
LOCALIZED_STRING_KEY_RETURN_PATTERN = re.compile(r'\breturn\s+"((?:\\.|[^"\\])*)"')
LOCALIZED_HELPER_NAMES = (
    "repositoryUnavailableToolCard",
    "workflowBanner",
    "repositoryOnboardingStep",
    "repositoryPathRule",
    "releaseHistoryMetadataRow",
)
LOCALIZED_HELPER_ARGUMENT_PATTERNS = tuple(
    re.compile(
        rf'(?=\b(?:{"|".join(LOCALIZED_HELPER_NAMES)})\s*\([\s\S]{{0,1200}}?\b{argument}:\s*"((?:\\.|[^"\\])*)")'
    )
    for argument in ("title", "detail", "actionTitle")
)
CORE_LOCALIZATION_CALL_PATTERN = re.compile(
    r'\bCoreL10n\.(?:text|format)\s*\(\s*"((?:\\.|[^"\\])*)"'
)
APP_INTENT_LITERAL_PREFIX_PATTERN = re.compile(
    r'(?:\b(?:let|var)\s+\w+\s*:\s*LocalizedStringResource\s*=\s*|'
    r'\b(?:LocalizedStringResource|IntentDescription|IntentDialog)\s*\(\s*|'
    r'\bString\s*\(\s*localized:\s*)"'
)
APP_INTENT_SUMMARY_PREFIX_PATTERN = re.compile(r'\bSummary\s*\(\s*"')
APP_INTENT_CALL_PATTERN = re.compile(r'(@Parameter|AppShortcut|\.result)\s*\(')
APP_SHORTCUT_PHRASES_PATTERN = re.compile(r'\bphrases\s*:\s*\[')
NAMED_TOKEN_PATTERN = re.compile(r'\$\{[A-Za-z_][A-Za-z0-9_]*\}')


def swift_interpolation_end(value: str, expression_start: int) -> int:
    """Return the balanced closing parenthesis for a Swift interpolation."""
    depth = 1
    index = expression_start
    in_string = False
    while index < len(value):
        character = value[index]
        if in_string:
            if character == "\\":
                index += 2
                continue
            if character == '"':
                in_string = False
            index += 1
            continue
        if character == '"':
            in_string = True
        elif character == "(":
            depth += 1
        elif character == ")":
            depth -= 1
            if depth == 0:
                return index
        index += 1
    raise ValueError("unterminated Swift string interpolation")


def swift_string_literal_content(source: str, opening_quote: int) -> str:
    """Read one ordinary Swift string literal, including balanced interpolations."""
    if opening_quote >= len(source) or source[opening_quote] != '"':
        raise ValueError("Swift string literal must start with a quote")
    index = opening_quote + 1
    while index < len(source):
        if source.startswith(r"\(", index):
            index = swift_interpolation_end(source, index + 2) + 1
            continue
        character = source[index]
        if character == "\\":
            index += 2
            continue
        if character == '"':
            return source[opening_quote + 1:index]
        index += 1
    raise ValueError("unterminated Swift string literal")


def normalized_swiftui_literal(raw_value: str) -> str:
    """Decode a Swift literal and normalize balanced LocalizedStringKey interpolation."""
    normalized: list[str] = []
    index = 0
    while index < len(raw_value):
        interpolation_start = raw_value.find(r"\(", index)
        if interpolation_start < 0:
            normalized.append(raw_value[index:])
            break
        normalized.append(raw_value[index:interpolation_start])
        expression_start = interpolation_start + 2
        interpolation_end = swift_interpolation_end(raw_value, expression_start)
        expression = raw_value[expression_start:interpolation_end]
        if re.search(r"(?:count|Count)\b", expression) or re.search(r"\bInt\s*\(", expression):
            normalized.append("%lld")
        else:
            normalized.append("%@")
        index = interpolation_end + 1

    return (
        "".join(normalized)
        .replace(r'\"', '"')
        .replace(r"\n", "\n")
        .replace(r"\t", "\t")
        .replace(r"\\", "\\")
    )


def validate_execution_options(
    *,
    sandboxed: bool,
    keep_work_directory: Path | None,
    prune_stale: bool = False,
    merge_reviewed_translations: bool = False,
    expected_keys: list[str] | tuple[str, ...] = (),
    expected_pruned_keys: list[str] | tuple[str, ...] = (),
) -> None:
    if sandboxed != (keep_work_directory is not None):
        raise ValueError("--sandboxed and --keep-work-directory must be used together")
    if sandboxed and (prune_stale or merge_reviewed_translations):
        raise ValueError("sandboxed retained runs cannot prune or merge translations")
    if expected_keys and not sandboxed:
        raise ValueError("--expected-key requires --sandboxed and --keep-work-directory")
    if any(not key.strip() for key in expected_keys):
        raise ValueError("--expected-key must not be empty")
    if expected_pruned_keys and not sandboxed:
        raise ValueError("--expected-pruned-key requires --sandboxed and --keep-work-directory")
    if any(not key.strip() for key in expected_pruned_keys):
        raise ValueError("--expected-pruned-key must not be empty")
    if set(expected_keys) & set(expected_pruned_keys):
        raise ValueError("a key cannot be both --expected-key and --expected-pruned-key")


def validate_retained_work_directory(path: Path) -> Path:
    root = ROOT.resolve()
    candidate = path if path.is_absolute() else root / path
    if ".." in candidate.parts:
        raise ValueError("retained work directory cannot contain ..")
    allowed = root / ".build" / "tmp"
    try:
        candidate.relative_to(allowed)
    except ValueError as error:
        raise ValueError("retained work directory must be inside the repository .build/tmp") from error
    current = root
    for part in candidate.relative_to(root).parts:
        current = current / part
        if current.is_symlink():
            raise ValueError(f"retained work directory cannot traverse a symbolic link: {current}")
    if not candidate.resolve().is_relative_to(allowed.resolve()):
        raise ValueError("retained work directory escapes the repository .build/tmp")
    return candidate


def create_retained_run_directory(path: Path) -> Path:
    base = validate_retained_work_directory(path)
    base.mkdir(parents=True, exist_ok=True)
    validate_retained_work_directory(base)
    run_directory = base / f"run-{uuid.uuid4().hex}"
    run_directory.mkdir()
    print(f"localization retained work directory: {run_directory}", flush=True)
    return run_directory


def run_retained_command(
    command: list[str], directory: Path, label: str, *, environment: dict[str, str] | None = None
) -> subprocess.CompletedProcess:
    (directory / f"{label}-command.json").write_text(
        json.dumps(command, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"localization retained step: {label}", flush=True)
    try:
        result = subprocess.run(
            command, cwd=ROOT, env=environment, capture_output=True, text=True, check=False
        )
    except OSError as error:
        (directory / f"{label}-stderr.log").write_text(str(error) + "\n", encoding="utf-8")
        raise RuntimeError(f"{label} could not start; retained evidence: {directory}") from error
    (directory / f"{label}-stdout.log").write_text(result.stdout, encoding="utf-8")
    (directory / f"{label}-stderr.log").write_text(result.stderr, encoding="utf-8")
    (directory / f"{label}-result.json").write_text(
        json.dumps({"returnCode": result.returncode}) + "\n", encoding="utf-8"
    )
    return result


def extract_swiftui_strings(*, work_directory: Path | None = None) -> dict[str, str]:
    """Keep genstrings coverage for source patterns outside compiler inference."""
    swift_files = sorted(
        str(path)
        for source_root in UI_SOURCE_ROOTS
        for path in source_root.rglob("*.swift")
    )
    if work_directory is not None:
        return extract_swiftui_strings_in(work_directory, swift_files, retained=True)
    with tempfile.TemporaryDirectory(prefix="psp-localization-") as temporary_directory:
        return extract_swiftui_strings_in(Path(temporary_directory), swift_files, retained=False)


def extract_swiftui_strings_in(directory: Path, swift_files: list[str], *, retained: bool) -> dict[str, str]:
    output_directory = directory / "genstrings"
    output_directory.mkdir()
    command = ["genstrings", "-SwiftUI", "-u", "-o", str(output_directory), *swift_files]
    result = (
        run_retained_command(command, directory, "genstrings")
        if retained else subprocess.run(command, cwd=ROOT, capture_output=True, text=True, check=False)
    )
    # genstrings diagnoses dynamic calls while still exporting supported literals.
    strings_path = output_directory / "Localizable.strings"
    if not strings_path.exists():
        raise RuntimeError(result.stderr.strip() or "genstrings produced no Localizable.strings")
    json_path = directory / "Localizable.json"
    command = ["plutil", "-convert", "json", "-o", str(json_path), str(strings_path)]
    if retained:
        result = run_retained_command(command, directory, "genstrings-plutil")
        if result.returncode != 0:
            raise RuntimeError(f"genstrings conversion failed; retained evidence: {directory}")
    else:
        subprocess.run(command, check=True)
    return json.loads(json_path.read_text(encoding="utf-8"))


def parse_compiler_localizations(export_directory: Path, source_root: Path) -> dict[str, str]:
    """Read Swift's per-source stringsdata and require every app source to be present."""
    expected_sources = {path.resolve() for path in source_root.rglob("*.swift")}
    seen_sources: set[Path] = set()
    extracted: dict[str, str] = {}
    for export_path in sorted(export_directory.glob("*.stringsdata")):
        payload = json.loads(export_path.read_text(encoding="utf-8"))
        raw_source = payload.get("source")
        if not isinstance(raw_source, str):
            raise RuntimeError(f"compiler localization export lacks source: {export_path}")
        source = Path(raw_source)
        if not source.is_absolute():
            source = ROOT / source
        source = source.resolve()
        if source not in expected_sources:
            continue
        if source in seen_sources:
            raise RuntimeError(f"duplicate compiler localization export: {source}")
        seen_sources.add(source)
        tables = payload.get("tables")
        if not isinstance(tables, dict):
            raise RuntimeError(f"compiler localization export lacks tables: {export_path}")
        entries = tables.get("Localizable", [])
        if not isinstance(entries, list):
            raise RuntimeError(f"invalid Localizable compiler export: {export_path}")
        for entry in entries:
            key = entry.get("key") if isinstance(entry, dict) else None
            if not isinstance(key, str):
                raise RuntimeError(f"invalid localization key in {export_path}")
            if key:
                extracted[key] = key

    missing_sources = sorted(expected_sources.difference(seen_sources))
    if missing_sources:
        examples = ", ".join(str(path) for path in missing_sources[:5])
        raise RuntimeError(
            f"compiler localization export missing {len(missing_sources)} app source(s): {examples}"
        )
    return extracted


def extract_compiler_localizations(*, work_directory: Path | None = None) -> dict[str, str]:
    """Compile the app target so Swift determines interpolation placeholder types."""
    build_jobs = os.environ.get("SWIFT_BUILD_JOBS")
    if build_jobs is not None and (not build_jobs.isdecimal() or int(build_jobs) < 1):
        raise ValueError("SWIFT_BUILD_JOBS must be a positive integer")
    if work_directory is not None:
        export_directory = work_directory / "stringsdata"
        export_directory.mkdir()
        cache_root = work_directory / "cache"
        cache_root.mkdir()
        environment = os.environ.copy()
        environment.update({
            "CLANG_MODULE_CACHE_PATH": str(cache_root / "clang"),
            "SWIFT_MODULE_CACHE_PATH": str(cache_root / "swift"),
            "XDG_CACHE_HOME": str(cache_root / "xdg"),
        })
        command = [
            "swift", "build", "--build-system", "native",
            "--disable-automatic-resolution", "--skip-update", "--disable-keychain", "--disable-netrc",
            "--cache-path", str(cache_root / "swiftpm"),
            "--config-path", str(work_directory / "swiftpm-config"),
            "--security-path", str(work_directory / "swiftpm-security"),
            *(["--jobs", build_jobs] if build_jobs is not None else []),
            "--target", "PersonalSitePublisherMac",
            "-Xswiftc", "-emit-localized-strings",
            "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", str(export_directory),
        ]
        result = run_retained_command(command, work_directory, "compiler", environment=environment)
        if result.returncode != 0:
            diagnostics = [line for line in (result.stdout + "\n" + result.stderr).splitlines()
                           if "error:" in line.lower() or "sandbox" in line.lower()]
            raise RuntimeError(
                f"Sandboxed compiler localization export failed; retained evidence: {work_directory}\n"
                + "\n".join(diagnostics[:40])
            )
        return parse_compiler_localizations(export_directory, SOURCE_ROOT)
    temporary_root = ROOT / ".build" / "tmp"
    temporary_root.mkdir(parents=True, exist_ok=True)
    cache_root = temporary_root / "ui-localization-compiler-cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment.setdefault("CLANG_MODULE_CACHE_PATH", str(cache_root / "clang"))
    environment.setdefault("SWIFT_MODULE_CACHE_PATH", str(cache_root / "swift"))
    environment.setdefault("XDG_CACHE_HOME", str(cache_root / "xdg"))
    with tempfile.TemporaryDirectory(
        prefix="ui-localization-export-", dir=temporary_root
    ) as temporary_directory:
        export_directory = Path(temporary_directory) / "stringsdata"
        command = [
            # The native driver honors this per-invocation export directory.
            # Swift Build instead redirects stringsdata to its intermediates.
            "swift", "build", "--build-system", "native",
            "--disable-automatic-resolution", "--skip-update", "--disable-keychain", "--disable-netrc",
            *(["--jobs", build_jobs] if build_jobs is not None else []),
            "--target", "PersonalSitePublisherMac",
            "-Xswiftc", "-emit-localized-strings",
            "-Xswiftc", "-emit-localized-strings-path",
            "-Xswiftc", str(export_directory),
        ]
        result = subprocess.run(
            command, cwd=ROOT, env=environment, capture_output=True, text=True, check=False
        )
        if result.returncode != 0:
            output = result.stdout + "\n" + result.stderr
            log_path = cache_root / "last-build-failure.log"
            log_path.write_text(output, encoding="utf-8")
            lines = output.splitlines()
            diagnostics = [line for line in lines if "error:" in line.lower()]
            details = "\n".join(diagnostics[:40] + lines[-40:])
            raise RuntimeError(
                f"Swift compiler localization export failed; full log: {log_path}\n{details}"
            )
        return parse_compiler_localizations(export_directory, SOURCE_ROOT)


def extract_workspace_navigation_keys() -> dict[str, str]:
    """Collect model-driven navigation keys that genstrings cannot see."""
    source = WORKSPACE_MODELS_PATH.read_text(encoding="utf-8")
    section_match = WORKSPACE_SECTION_PATTERN.search(source)
    if not section_match:
        raise RuntimeError("could not find WorkspaceSection model")
    section_source = section_match.group(0)
    if CJK_PATTERN.search(section_source):
        raise RuntimeError("WorkspaceSection must expose localization keys, not CJK display text")

    sections = WORKSPACE_SECTION_CASE_PATTERN.findall(section_source)
    if not sections:
        raise RuntimeError("WorkspaceSection has no cases to localize")
    keys = {
        key: key
        for section in sections
        for key in (f"workspace.{section}", f"workspace.{section}.detail")
    }
    keys.update({key: key for key in re.findall(r'"(workspace\.[a-zA-Z.]+)"', section_source)})
    area_match = re.search(r"public enum WorkspaceArea\b.*?^\}", source, re.DOTALL | re.MULTILINE)
    if area_match:
        for area in WORKSPACE_SECTION_CASE_PATTERN.findall(area_match.group(0)):
            key = f"workspace.area.{area}"
            keys[key] = key
    return keys


def extract_literal_localization_calls() -> dict[str, str]:
    """Collect literal APIs that genstrings -SwiftUI does not discover."""
    extracted: dict[str, str] = {}
    for source_path in sorted(
        path
        for source_root in UI_SOURCE_ROOTS
        for path in source_root.rglob("*.swift")
    ):
        source = source_path.read_text(encoding="utf-8")
        for match in LITERAL_LOCALIZATION_CALL_PREFIX_PATTERN.finditer(source):
            raw_value = swift_string_literal_content(source, match.end() - 1)
            value = normalized_swiftui_literal(raw_value)
            if value:
                extracted[value] = value
    return extracted


def extract_component_localization_keys() -> dict[str, str]:
    """Collect static titles rendered by reusable components through LocalizedStringKey."""
    extracted: dict[str, str] = {}
    for source_path in sorted(
        path
        for source_root in UI_SOURCE_ROOTS
        for path in source_root.rglob("*.swift")
    ):
        source = source_path.read_text(encoding="utf-8")
        for pattern in (
            NAMED_COMPONENT_TITLE_PATTERN,
            POSITIONAL_COMPONENT_TITLE_PATTERN,
            EMPTY_STATE_MESSAGE_PATTERN,
            EMPTY_STATE_ACTION_TITLE_PATTERN,
            *LOCALIZED_HELPER_ARGUMENT_PATTERNS,
        ):
            for match in pattern.finditer(source):
                raw_value = match.group(1)
                value = normalized_swiftui_literal(raw_value)
                extracted[value] = value
        for property_match in LOCALIZED_STRING_KEY_PROPERTY_PATTERN.finditer(source):
            for raw_value in LOCALIZED_STRING_KEY_RETURN_PATTERN.findall(property_match.group(1)):
                if "\\(" in raw_value:
                    continue
                value = normalized_swiftui_literal(raw_value)
                extracted[value] = value
    return extracted


def extract_display_name_semantic_keys() -> dict[str, str]:
    extracted: dict[str, str] = {}
    support_root = SOURCE_ROOT / "Support"
    for source_path in sorted(support_root.glob("WorkbenchDisplayNameLocalization*.swift")):
        source = source_path.read_text(encoding="utf-8")
        for key in DISPLAY_NAME_SEMANTIC_KEY_PATTERN.findall(source):
            extracted[key] = key
    return extracted


def extract_core_localization_keys() -> dict[str, str]:
    extracted: dict[str, str] = {}
    # CoreL10n is also used by the Mac presentation layer. Keep those calls in
    # the same resource check so a new app-side Core key cannot silently fall
    # back to its Chinese source text in English UI.
    for source_root in (*PUBLISHING_CORE_SOURCE_ROOTS, SOURCE_ROOT):
        for source_path in sorted(source_root.rglob("*.swift")):
            source = source_path.read_text(encoding="utf-8")
            for raw_value in CORE_LOCALIZATION_CALL_PATTERN.findall(source):
                value = (
                    raw_value
                    .replace(r'\"', '"')
                    .replace(r"\n", "\n")
                    .replace(r"\t", "\t")
                    .replace(r"\\", "\\")
                )
                extracted[value] = value
    return extracted


def shortcut_source_without_comments(source: str) -> str:
    """Skip comments without changing quoted content or its source offsets."""
    result = list(source)
    index = 0
    while index < len(source):
        if source[index] == '"':
            raw_value = swift_string_literal_content(source, index)
            index += len(raw_value) + 2
            continue
        end = index
        if source.startswith("//", index):
            end = source.find("\n", index)
            end = len(source) if end < 0 else end
        elif source.startswith("/*", index):
            end = index + 2
            depth = 1
            while end < len(source) and depth:
                if source.startswith("/*", end):
                    depth += 1
                    end += 2
                elif source.startswith("*/", end):
                    depth -= 1
                    end += 2
                else:
                    end += 1
            if depth:
                raise RuntimeError("unterminated App Intents source comment")
        if end > index:
            result[index:end] = ["\n" if char == "\n" else " " for char in source[index:end]]
            index = end
        else:
            index += 1
    return "".join(result)


def extract_share_localizations() -> dict[str, str]:
    """Require extension-owned lookups for every Chinese presentation literal."""
    extracted: dict[str, str] = {}
    sources = sorted(SHARE_SOURCE_ROOT.rglob("*.swift"))
    if not sources:
        raise RuntimeError(f"Share extension sources missing: {SHARE_SOURCE_ROOT}")
    for path in sources:
        source = shortcut_source_without_comments(path.read_text(encoding="utf-8"))
        localized_offsets: set[int] = set()
        for match in re.finditer(r'\bShareL10n\.(?:text|format)\s*\(\s*', source):
            offset = match.end()
            if source[offset:offset + 1] != '"':
                raise RuntimeError(f"{path.name}: ShareL10n requires a literal key")
            raw = swift_string_literal_content(source, offset)
            if r"\(" in raw:
                raise RuntimeError(f"{path.name}: ShareL10n keys cannot interpolate")
            value = normalized_swiftui_literal(raw)
            extracted[value] = value
            localized_offsets.add(offset)
        index = 0
        while index < len(source):
            if source[index] != '"':
                index += 1
                continue
            raw = swift_string_literal_content(source, index)
            if CJK_PATTERN.search(raw) and index not in localized_offsets:
                raise RuntimeError(f"{path.name}: unlocalized Share extension literal: {raw}")
            index += len(raw) + 2
    return extracted


def validate_share_catalog(
    catalog: dict, extracted: dict[str, str], translations: dict | None = None
) -> list[str]:
    translations = load_reviewed_translations() if translations is None else translations
    failures = validate(catalog, extracted, set())
    if catalog.get("sourceLanguage") != "zh-Hans":
        failures.append("Share extension sourceLanguage must be zh-Hans")
    for key, source in extracted.items():
        if reviewed_translation_expectation(key, source, translations.get(key)) is None:
            failures.append(f"{key}: missing reviewed Share extension translation")
        for language in ("zh-Hans", "en"):
            value = localized_value(catalog.get("strings", {}).get(key, {}), language)
            if value:
                try:
                    if format_argument_types(value) != format_argument_types(source):
                        failures.append(f"{key}: Share {language} format argument identities differ")
                except RuntimeError as error:
                    failures.append(f"{key}: Share {language} {error}")
    failures += reviewed_translation_drift(catalog, extracted, translations)
    failures += [f"{key}: stale Share extension catalog key"
                 for key in stale_catalog_keys(catalog, set(extracted))]
    return failures


def validate_share_project(project: dict) -> list[str]:
    """Validate target membership, rather than merely finding resource filenames."""
    objects = project.get("objects", {})
    root = objects.get(project.get("rootObject"), {})
    failures: list[str] = []
    if root.get("developmentRegion") != "zh-Hans":
        failures.append("Share extension developmentRegion must be zh-Hans")
    if not {"zh-Hans", "en"}.issubset(root.get("knownRegions", [])):
        failures.append("Share extension knownRegions must include zh-Hans/en")
    targets = [objects.get(identifier, {}) for identifier in root.get("targets", [])]
    target = next((item for item in targets if item.get("name") == "RepoPressShareExtension"), {})
    phases = [objects.get(identifier, {}) for identifier in target.get("buildPhases", [])]
    for kind, path in (("PBXResourcesBuildPhase", "Localizable.xcstrings"),
                       ("PBXSourcesBuildPhase", "ShareExtensionLocalization.swift")):
        paths = {
            objects.get(objects.get(file_id, {}).get("fileRef"), {}).get("path")
            for phase in phases if phase.get("isa") == kind
            for file_id in phase.get("files", [])
        }
        if path not in paths:
            failures.append(f"Share extension target is missing {path} in {kind}")
    return failures


def normalized_app_intent_named_literal(raw_value: str) -> str:
    """Preserve Apple parameter identity in Summary and invocation phrases."""
    normalized: list[str] = []
    index = 0
    while index < len(raw_value):
        start = raw_value.find(r"\(", index)
        if start < 0:
            normalized.append(raw_value[index:])
            break
        normalized.append(raw_value[index:start])
        end = swift_interpolation_end(raw_value, start + 2)
        expression = raw_value[start + 2:end].strip()
        if expression == ".applicationName":
            name = "applicationName"
        else:
            parameter = re.fullmatch(r"\\?\.\$([A-Za-z_][A-Za-z0-9_]*)", expression)
            if parameter is None:
                raise RuntimeError(f"unsupported App Intents named interpolation: {expression}")
            name = parameter.group(1)
        normalized.append("${" + name + "}")
        index = end + 1
    return normalized_swiftui_literal("".join(normalized))


def extract_shortcut_localizations() -> tuple[dict[str, str], dict[str, list[str]]]:
    """Extract extension-local resources and Apple's action-grouped phrase sets.

    Source extraction is independent from stale build artifacts. The special
    named-token form and stringSet grouping match App Intents stringsdata.
    """
    localizable: dict[str, str] = {}
    phrase_groups: dict[str, list[str]] = {}
    seen_phrases: set[str] = set()
    sources = sorted(SHORTCUT_SOURCE_ROOT.rglob("*.swift"))
    if not sources:
        raise RuntimeError(f"App Intents extension sources missing: {SHORTCUT_SOURCE_ROOT}")
    for source_path in sources:
        source = shortcut_source_without_comments(source_path.read_text(encoding="utf-8"))
        for match in APP_INTENT_LITERAL_PREFIX_PATTERN.finditer(source):
            value = normalized_swiftui_literal(swift_string_literal_content(source, match.end() - 1))
            if value:
                localizable[value] = value
        for match in APP_INTENT_SUMMARY_PREFIX_PATTERN.finditer(source):
            value = normalized_app_intent_named_literal(
                swift_string_literal_content(source, match.end() - 1))
            if value:
                localizable[value] = value
        for match in APP_INTENT_CALL_PATTERN.finditer(source):
            end = swift_interpolation_end(source, match.end())
            arguments = source[match.end():end]
            names = {"@Parameter": "title|description", "AppShortcut": "shortTitle", ".result": "dialog"}
            pattern = re.compile(rf'\b(?:{names[match.group(1)]})\s*:\s*"')
            for argument in pattern.finditer(arguments):
                value = normalized_swiftui_literal(
                    swift_string_literal_content(arguments, argument.end() - 1))
                if value:
                    localizable[value] = value
        for match in APP_SHORTCUT_PHRASES_PATTERN.finditer(source):
            index = match.end()
            phrases: list[str] = []
            while index < len(source):
                if source[index].isspace() or source[index] == ",":
                    index += 1
                    continue
                if source[index] == "]":
                    break
                if source[index] != '"':
                    raise RuntimeError(f"App Shortcut phrases must be literal strings: {source_path}")
                raw_value = swift_string_literal_content(source, index)
                index += len(raw_value) + 2
                value = normalized_app_intent_named_literal(raw_value)
                if "${applicationName}" not in NAMED_TOKEN_PATTERN.findall(value):
                    raise RuntimeError(f"App Shortcut phrase lacks applicationName: {value}")
                if value in seen_phrases:
                    raise RuntimeError(f"duplicate App Shortcut phrase: {value}")
                seen_phrases.add(value)
                phrases.append(value)
            if index >= len(source) or not phrases:
                raise RuntimeError(f"App Shortcut phrase array is empty or unterminated: {source_path}")
            phrase_groups[phrases[0]] = phrases
    return localizable, phrase_groups


def extract_normalized_source_literals() -> set[str]:
    """Collect ordinary Swift literals used to verify explicitly dynamic UI keys."""
    extracted: set[str] = set()
    source_paths = {
        path
        for source_root in (SOURCE_ROOT, *PUBLISHING_CORE_SOURCE_ROOTS)
        for path in source_root.rglob("*.swift")
    }
    for source_path in sorted(source_paths):
        source = source_path.read_text(encoding="utf-8")
        for quote_match in re.finditer(r'"', source):
            try:
                raw_value = swift_string_literal_content(source, quote_match.start())
                value = normalized_swiftui_literal(raw_value)
            except ValueError:
                continue
            if value:
                extracted.add(value)
    return extracted


def duplicate_strings_keys(source: str) -> list[str]:
    """Reject repeated quoted keys, not intentional whitespace-distinct messages."""
    tokens = re.findall(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|[=;]', source, re.DOTALL)
    tokens = [token for token in tokens if not token.startswith(("//", "/*"))]
    seen: set[str] = set()
    duplicates: set[str] = set()
    for index, token in enumerate(tokens[:-1]):
        if not token.startswith('"') or tokens[index + 1] != "=":
            continue
        try:
            key = json.loads(token)
        except json.JSONDecodeError:
            # plutil validates Apple-specific escapes; identical spellings still collide.
            key = token
        if key in seen:
            duplicates.add(key)
        seen.add(key)
    return sorted(duplicates)


def load_strings_file(path: Path) -> dict[str, str]:
    data = path.read_bytes()
    source = data.decode("utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig")
    duplicates = duplicate_strings_keys(source)
    if duplicates:
        raise RuntimeError(f"{path} contains duplicate localization keys: {duplicates}")
    result = subprocess.run(
        ["plutil", "-convert", "json", "-o", "-", str(path)],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or f"could not parse {path}")
    values = json.loads(result.stdout)
    if not isinstance(values, dict) or not all(isinstance(key, str) and isinstance(value, str) for key, value in values.items()):
        raise RuntimeError(f"{path} must contain string-to-string entries")
    return values


def validate_core_localizations(extracted: dict[str, str]) -> list[str]:
    localized_values = {
        language: load_strings_file(CORE_RESOURCE_ROOT / f"{language}.lproj" / "Localizable.strings")
        for language in ("zh-Hans", "en")
    }
    failures: list[str] = []
    for key, source_value in extracted.items():
        for language, values in localized_values.items():
            value = values.get(key, "")
            if not value.strip():
                failures.append(f"{key}: missing Core {language} value")
                continue
            if sorted(placeholders(value)) != sorted(placeholders(source_value)):
                failures.append(f"{key}: Core {language} placeholders differ")
            if language == "en" and CJK_PATTERN.search(value):
                failures.append(f"{key}: Core English value contains CJK text")
    return failures


def direct_display_name_localization_gaps() -> list[str]:
    gaps: list[str] = []
    for source_path in sorted(SOURCE_ROOT.rglob("*.swift")):
        if source_path.name.startswith("WorkbenchDisplayNameLocalization"):
            continue
        source = source_path.read_text(encoding="utf-8")
        for match in DIRECT_DISPLAY_NAME_PATTERN.finditer(source):
            line = source.count("\n", 0, match.start()) + 1
            gaps.append(f"{source_path.relative_to(ROOT)}:{line}")
    return gaps


def placeholders(value: str) -> list[str]:
    return [
        re.sub(r"^%\d+\$", "%", placeholder)
        for placeholder in FORMAT_PATTERN.findall(value)
    ] + NAMED_TOKEN_PATTERN.findall(value)


def format_argument_types(value: str) -> dict[int, str]:
    arguments: dict[int, str] = {}
    implicit = 1
    for match in FORMAT_PATTERN.finditer(value):
        token = match.group(0)
        position = re.match(r"%(\d+)\$", token)
        number = int(position.group(1)) if position else implicit
        if position is None:
            implicit += 1
        specifier = re.sub(r"^%(?:\d+\$)?", "", token)
        if number < 1 or (number in arguments and arguments[number] != specifier):
            raise RuntimeError("conflicting or invalid format argument identity")
        arguments[number] = specifier
    return arguments


def structured_english_localization(source_value: str, value: dict) -> dict:
    """Generate independent plural substitutions entirely from the reviewed master."""
    if not isinstance(source_value, str) or not source_value.strip():
        raise RuntimeError("structured English plural requires a nonempty source format")
    if not isinstance(value, dict) or set(value) != {"format", "substitutions"}:
        raise RuntimeError("structured English plural requires only format and substitutions")
    template = value["format"]
    substitutions = value["substitutions"]
    if not isinstance(template, str) or not template.strip() or not isinstance(substitutions, dict) or not substitutions:
        raise RuntimeError("structured English plural requires a nonempty format and substitutions")
    marker_pattern = re.compile(r"%#@([A-Za-z0-9_.-]+)@")
    markers = marker_pattern.findall(template)
    if set(markers) != set(substitutions) or len(markers) != len(substitutions):
        raise RuntimeError("structured plural markers must each occur once and match substitutions")
    if "%#@" in marker_pattern.sub("", template):
        raise RuntimeError("invalid structured plural marker")
    source_arguments = format_argument_types(source_value)
    used_arguments: set[int] = set()
    generated: dict[str, dict] = {}
    for name, substitution in substitutions.items():
        if not isinstance(substitution, dict) or set(substitution) != {"argNum", "formatSpecifier", "one", "other"}:
            raise RuntimeError("structured plural substitution has missing or unknown fields")
        number = substitution["argNum"]
        specifier = substitution["formatSpecifier"]
        if type(number) is not int or number < 1 or number in used_arguments:
            raise RuntimeError("structured plural argNum must be positive and unique")
        if not isinstance(specifier, str) or not specifier or "%" in specifier or source_arguments.get(number) != specifier:
            raise RuntimeError("structured plural formatSpecifier must match its source argument type")
        used_arguments.add(number)
        variations: dict[str, dict] = {}
        for category in ("one", "other"):
            fragment = substitution[category]
            if (not isinstance(fragment, str) or fragment.count("%arg") != 1
                    or FORMAT_PATTERN.search(fragment.replace("%arg", ""))
                    or "%#@" in fragment):
                raise RuntimeError("structured plural variation must contain exactly one %arg and no other arguments")
            variations[category] = {"stringUnit": {"state": "translated", "value": fragment}}
        generated[name] = {
            "argNum": number,
            "formatSpecifier": specifier,
            "variations": {"plural": variations},
        }
    for match in FORMAT_PATTERN.finditer(marker_pattern.sub("", template)):
        token = match.group(0)
        position = re.match(r"%(\d+)\$", token)
        if position is None:
            raise RuntimeError("remaining structured format arguments must have explicit positions")
        number = int(position.group(1))
        specifier = re.sub(r"^%\d+\$", "", token)
        if number in used_arguments or source_arguments.get(number) != specifier:
            raise RuntimeError("remaining structured format argument identity or type differs from source")
        used_arguments.add(number)
    if used_arguments != set(source_arguments):
        raise RuntimeError("structured plural must retain every source argument")
    return {
        "stringUnit": {"state": "translated", "value": template},
        "substitutions": generated,
    }


def is_structured_plural(value: object) -> bool:
    return isinstance(value, dict) and bool({"format", "substitutions"}.intersection(value))


def localized_value(entry: dict, language: str) -> str | None:
    direct_value = (
        entry.get("localizations", {})
        .get(language, {})
        .get("stringUnit", {})
        .get("value")
    )
    if isinstance(direct_value, str):
        substitutions = localized_plural_substitutions(entry, language)
        for name, values in substitutions.items():
            other = values.get("other")
            if isinstance(other, str):
                direct_value = direct_value.replace(f"%#@{name}@", other)
        return direct_value
    plural_values = localized_plural_values(entry, language)
    return plural_values.get("other") if plural_values else None


def localized_state(entry: dict, language: str) -> str | None:
    direct_state = (
        entry.get("localizations", {})
        .get(language, {})
        .get("stringUnit", {})
        .get("state")
    )
    if isinstance(direct_state, str):
        return direct_state
    return localized_plural_states(entry, language).get("other")


def localized_plural_values(entry: dict, language: str) -> dict[str, str]:
    plural = (
        entry.get("localizations", {})
        .get(language, {})
        .get("variations", {})
        .get("plural", {})
    )
    values: dict[str, str] = {}
    if not isinstance(plural, dict):
        return values
    for category, variation in plural.items():
        value = variation.get("stringUnit", {}).get("value") if isinstance(variation, dict) else None
        if isinstance(value, str):
            values[category] = value
    return values


def localized_plural_states(entry: dict, language: str) -> dict[str, str]:
    plural = (
        entry.get("localizations", {})
        .get(language, {})
        .get("variations", {})
        .get("plural", {})
    )
    states: dict[str, str] = {}
    if not isinstance(plural, dict):
        return states
    for category, variation in plural.items():
        state = variation.get("stringUnit", {}).get("state") if isinstance(variation, dict) else None
        if isinstance(state, str):
            states[category] = state
    return states


def substitution_format_specifier(substitution: dict) -> str:
    """Return the catalog specifier without its `%`, e.g. `lld`."""
    specifier = substitution.get("formatSpecifier") if isinstance(substitution, dict) else None
    return specifier.lstrip("%") if isinstance(specifier, str) else ""


def catalog_substitution_value(value: str, specifier: str) -> str:
    """Store a displayed plural fragment in String Catalog form.

    String Catalog substitutions refer to their own argument as `%arg`; a
    literal `%lld` inside the variation is read as an extra argument and
    renders `(null)` at runtime.
    """
    if not specifier or "%arg" in value:
        return value
    return re.sub(rf"%(?:\d+\$)?{re.escape(specifier)}", "%arg", value, count=1)


def localized_plural_substitutions(entry: dict, language: str) -> dict[str, dict[str, str]]:
    """Return plural fragments as displayed text, with `%arg` expanded."""
    substitutions = (
        entry.get("localizations", {})
        .get(language, {})
        .get("substitutions", {})
    )
    values: dict[str, dict[str, str]] = {}
    if not isinstance(substitutions, dict):
        return values
    for name, substitution in substitutions.items():
        plural = substitution.get("variations", {}).get("plural", {}) if isinstance(substitution, dict) else {}
        if not isinstance(plural, dict):
            continue
        specifier = substitution_format_specifier(substitution)
        categories = {
            category: variation["stringUnit"]["value"].replace("%arg", f"%{specifier}")
            for category, variation in plural.items()
            if isinstance(variation, dict)
            and isinstance(variation.get("stringUnit", {}).get("value"), str)
        }
        if categories:
            values[name] = categories
    return values


def plural_substitution_format_errors(entry: dict, language: str) -> list[str]:
    """Catalog substitutions must use a bare specifier and `%arg` fragments."""
    substitutions = (
        entry.get("localizations", {}).get(language, {}).get("substitutions", {})
    )
    errors: list[str] = []
    if not isinstance(substitutions, dict):
        return errors
    for name, substitution in substitutions.items():
        if not isinstance(substitution, dict):
            continue
        specifier = substitution.get("formatSpecifier")
        if not isinstance(specifier, str) or not specifier or specifier.startswith("%"):
            errors.append(f"{name}: formatSpecifier must omit %")
        plural = substitution.get("variations", {}).get("plural", {})
        for category, variation in (plural.items() if isinstance(plural, dict) else []):
            value = variation.get("stringUnit", {}).get("value") if isinstance(variation, dict) else None
            if isinstance(value, str) and "%arg" not in value:
                errors.append(f"{name}.{category}: variation must use %arg")
    return errors


def normalize_plural_substitutions(entry: dict) -> None:
    for localization in entry.get("localizations", {}).values():
        substitutions = localization.get("substitutions") if isinstance(localization, dict) else None
        if not isinstance(substitutions, dict):
            continue
        for substitution in substitutions.values():
            if not isinstance(substitution, dict):
                continue
            specifier = substitution_format_specifier(substitution)
            if not specifier:
                continue
            substitution["formatSpecifier"] = specifier
            plural = substitution.get("variations", {}).get("plural", {})
            for variation in (plural.values() if isinstance(plural, dict) else []):
                unit = variation.get("stringUnit") if isinstance(variation, dict) else None
                if isinstance(unit, dict) and isinstance(unit.get("value"), str):
                    unit["value"] = catalog_substitution_value(unit["value"], specifier)


def localized_effective_plural_values(entry: dict, language: str) -> dict[str, str]:
    """Expand catalog plural substitutions into the displayed one/other text."""
    localization = entry.get("localizations", {}).get(language, {})
    direct = localization.get("stringUnit", {}).get("value")
    substitutions = localized_plural_substitutions(entry, language)
    if not isinstance(direct, str) or not substitutions:
        return localized_plural_values(entry, language)
    categories = set().union(*(values.keys() for values in substitutions.values()))
    effective: dict[str, str] = {}
    for category in categories:
        value = direct
        for name, values in substitutions.items():
            replacement = values.get(category)
            if isinstance(replacement, str):
                value = value.replace(f"%#@{name}@", replacement)
        effective[category] = value
    return effective


def requires_english_plural_variation(value: str) -> bool:
    return bool(
        INTEGER_FORMAT_PATTERN.search(value)
        and ENGLISH_PLURAL_COUNT_NOUN_PATTERN.search(value)
    )


def validate(catalog: dict, extracted: dict[str, str], model_keys: set[str]) -> list[str]:
    missing: list[str] = []
    strings = catalog.get("strings", {})
    for key, source_value in extracted.items():
        if CJK_PATTERN.search(key) and SUSPICIOUS_LITERAL_EXPRESSION_PATTERN.search(key):
            missing.append(f"{key}: looks like an unescaped Swift interpolation")
            continue
        entry = strings.get(key, {})
        zh_value = localized_value(entry, "zh-Hans")
        en_value = localized_value(entry, "en")
        if not zh_value or not en_value:
            missing.append(f"{key}: missing zh-Hans/en value")
            continue
        if localized_state(entry, "zh-Hans") != "translated" or localized_state(entry, "en") != "translated":
            missing.append(f"{key}: zh-Hans/en state must be translated")
        source_placeholders = sorted(placeholders(source_value))
        if sorted(placeholders(zh_value)) != source_placeholders:
            missing.append(f"{key}: zh-Hans placeholders differ")
        if sorted(placeholders(en_value)) != source_placeholders:
            missing.append(f"{key}: en placeholders differ")
        if CJK_PATTERN.search(en_value):
            missing.append(f"{key}: English value contains CJK text")
        for error in plural_substitution_format_errors(entry, "en"):
            missing.append(f"{key}: en plural substitution {error}")
        if requires_english_plural_variation(en_value):
            substitution_values = localized_plural_substitutions(entry, "en")
            if substitution_values:
                if not all({"one", "other"}.issubset(values) for values in substitution_values.values()):
                    missing.append(f"{key}: en plural substitutions require one/other variations")
                continue
            plural_values = localized_plural_values(entry, "en")
            plural_states = localized_plural_states(entry, "en")
            required_categories = {"one", "other"}
            if set(plural_values).intersection(required_categories) != required_categories:
                missing.append(f"{key}: en count noun requires one/other plural variations")
            else:
                for category in sorted(required_categories):
                    plural_value = plural_values[category]
                    if plural_states.get(category) != "translated":
                        missing.append(f"{key}: en plural {category} state must be translated")
                    if sorted(placeholders(plural_value)) != source_placeholders:
                        missing.append(f"{key}: en plural {category} placeholders differ")
                    if CJK_PATTERN.search(plural_value):
                        missing.append(f"{key}: English plural {category} value contains CJK text")
    return missing


def unregistered_cjk_ui_keys(catalog: dict, extracted: dict[str, str]) -> list[str]:
    """Return every extracted Chinese UI key that is absent from the catalog."""
    registered_keys = set(catalog.get("strings", {}))
    return sorted(
        key
        for key in extracted
        if CJK_PATTERN.search(key) and key not in registered_keys
    )


def merge_reviewed_translation_entries(
    paths: tuple[Path, ...],
    *,
    allow_identical_duplicates: bool = False,
) -> dict:
    translations: dict = {}
    for translations_path in paths:
        if not translations_path.exists():
            continue
        entries = load_reviewed_translation_file(translations_path)
        duplicates = sorted(set(translations).intersection(entries))
        if duplicates:
            conflicting_duplicates = [
                key
                for key in duplicates
                if translations[key] != entries[key]
            ]
            if not (allow_identical_duplicates and not conflicting_duplicates):
                duplicate = (
                    conflicting_duplicates[0]
                    if conflicting_duplicates
                    else duplicates[0]
                )
                raise RuntimeError(
                    f"duplicate reviewed translation key in {translations_path.name}: {duplicate}"
                )
        translations.update(entries)
    return translations


def load_reviewed_translations() -> dict:
    return merge_reviewed_translation_entries(TRANSLATION_PATHS)


def write_json_atomically(path: Path, value: dict) -> None:
    """Replace one JSON dictionary without exposing a partially written file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=path.parent,
            prefix=f".{path.name}.",
            suffix=".tmp",
            delete=False,
        ) as temporary_file:
            temporary_file.write(
                json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
            )
            temporary_path = Path(temporary_file.name)
        temporary_path.chmod(
            path.stat().st_mode & 0o777 if path.exists() else 0o644
        )
        temporary_path.replace(path)
        temporary_path = None
    finally:
        if temporary_path is not None:
            temporary_path.unlink(missing_ok=True)


def merge_reviewed_translation_fragments(
    *,
    master_path: Path = TRANSLATION_PATH,
    fragment_paths: tuple[Path, ...] | None = None,
    archive_directory: Path = TRANSLATION_ARCHIVE_PATH,
) -> tuple[int, int]:
    """Merge root-level increments into the master and archive their source files."""
    fragments = tuple(
        path
        for path in (
            fragment_paths
            if fragment_paths is not None
            else TRANSLATION_PATHS
        )
        if path != master_path and path.exists()
    )
    if not fragments:
        entries = load_reviewed_translation_file(master_path)
        return 0, len(entries)

    duplicate_names = sorted(
        name
        for name in {path.name for path in fragments}
        if sum(path.name == name for path in fragments) > 1
    )
    if duplicate_names:
        raise RuntimeError(f"duplicate translation fragment filename: {duplicate_names[0]}")

    archive_targets = {
        path: archive_directory / path.name
        for path in fragments
    }
    collisions = sorted(
        target.name
        for target in archive_targets.values()
        if target.exists()
    )
    if collisions:
        raise RuntimeError(f"translation archive already contains: {collisions[0]}")

    merged_entries = merge_reviewed_translation_entries(
        (master_path, *fragments),
        allow_identical_duplicates=True,
    )
    archive_directory.mkdir(parents=True, exist_ok=True)
    write_json_atomically(master_path, merged_entries)
    for source, target in archive_targets.items():
        source.replace(target)
    return len(fragments), len(merged_entries)


def load_reviewed_translation_file(path: Path) -> dict:
    """Load one reviewed translation file without silently collapsing JSON keys."""
    duplicate_keys: list[str] = []

    def unique_object(pairs: list[tuple[str, object]]) -> dict:
        value: dict = {}
        for key, item in pairs:
            if key in value:
                duplicate_keys.append(key)
            value[key] = item
        return value

    entries = json.loads(
        path.read_text(encoding="utf-8"),
        object_pairs_hook=unique_object,
    )
    if duplicate_keys:
        raise RuntimeError(
            f"duplicate JSON key in {path.name}: {sorted(set(duplicate_keys))[0]}"
        )
    if not isinstance(entries, dict):
        raise RuntimeError(f"{path.name} must contain a JSON object")
    return entries


def load_dynamic_key_allowlist(path: Path = DYNAMIC_KEYS_PATH) -> dict[str, set[str]]:
    """Load runtime and source-backed keys that static extraction cannot discover."""
    entries = load_reviewed_translation_file(path)
    unknown_groups = sorted(set(entries).difference(DYNAMIC_KEY_GROUPS))
    if unknown_groups:
        raise RuntimeError(
            f"unknown dynamic localization key group in {path.name}: {unknown_groups[0]}"
        )

    groups: dict[str, set[str]] = {}
    seen: set[str] = set()
    for group in DYNAMIC_KEY_GROUPS:
        values = entries.get(group, [])
        if not isinstance(values, list) or not all(
            isinstance(value, str) and value.strip()
            for value in values
        ):
            raise RuntimeError(f"{path.name} {group} must be an array of non-empty strings")
        duplicates = sorted(seen.intersection(values))
        if len(set(values)) != len(values):
            duplicates = sorted(
                value for value in set(values) if values.count(value) > 1
            )
        if duplicates:
            raise RuntimeError(
                f"duplicate dynamic localization key in {path.name}: {duplicates[0]}"
            )
        groups[group] = set(values)
        seen.update(values)
    return groups


def validate_dynamic_key_allowlist(
    groups: dict[str, set[str]],
    statically_extracted_keys: set[str],
    source_literals: set[str],
) -> list[str]:
    failures: list[str] = []
    dynamic_keys = set().union(*groups.values())
    for key in sorted(dynamic_keys.intersection(statically_extracted_keys)):
        failures.append(f"{key}: dynamic allowlist entry is now statically extracted")
    for key in sorted(groups.get("sourceLiterals", set()).difference(source_literals)):
        failures.append(f"{key}: dynamic source literal no longer exists in Swift sources")
    return failures


def stale_catalog_keys(catalog: dict, managed_keys: set[str]) -> list[str]:
    return sorted(set(catalog.get("strings", {})).difference(managed_keys))


def stale_reviewed_translation_keys(
    translations: dict,
    managed_keys: set[str],
) -> list[str]:
    return sorted(set(translations).difference(managed_keys))


def reviewed_translation_expectation(
    key: str, source_value: str, reviewed_translation: object
) -> tuple[str, str | dict[str, str]] | None:
    """Return the reviewed zh-Hans/en values for one managed key."""
    # Format-only keys (for example "%@ · %@。%@") carry compiler-owned
    # punctuation and argument semantics; a legacy string master value is not
    # enough evidence to reinterpret either language.
    format_free_key = FORMAT_PATTERN.sub("", key)
    if not re.search(r"[A-Za-z\u3400-\u9fff]", format_free_key):
        return None
    if isinstance(reviewed_translation, dict):
        chinese_value = reviewed_translation.get("zh-Hans")
        english_value = reviewed_translation.get("en")
        if not isinstance(chinese_value, str) or not chinese_value.strip():
            raise RuntimeError(f"missing reviewed zh-Hans translation: {key}")
        if is_structured_plural(english_value):
            structured_english_localization(source_value, english_value)
            return chinese_value, english_value
        if isinstance(english_value, dict):
            plural = {
                category: value
                for category, value in english_value.items()
                if category in {"one", "other"}
                and isinstance(value, str)
                and value.strip()
            }
            if set(plural) != {"one", "other"}:
                raise RuntimeError(f"missing reviewed en plural translation: {key}")
            return chinese_value, plural
        if not isinstance(english_value, str) or not english_value.strip():
            raise RuntimeError(f"missing reviewed en translation: {key}")
        return chinese_value, english_value
    if isinstance(reviewed_translation, str) and reviewed_translation.strip():
        if key.startswith("display."):
            raise RuntimeError(
                f"semantic display-name key requires reviewed zh-Hans/en values: {key}"
            )
        if CJK_PATTERN.search(source_value):
            return source_value, reviewed_translation
        return reviewed_translation, source_value
    return None


def canonical_translation_value(value: str) -> str:
    """Normalize implicit arguments without discarding explicit argument identity."""
    next_implicit = 1

    def normalize(match: re.Match[str]) -> str:
        nonlocal next_implicit
        token = match.group(0)
        position = match.group(1)
        if position is None:
            position = str(next_implicit)
            next_implicit += 1
        return f"%{position}${match.group(2)}"

    return re.sub(
        r"%(?:(\d+)\$)?([-+0-9.#]*(?:hh|h|ll|l|z|t|j)?[a-zA-Z@])",
        normalize,
        value,
    )


def translation_value_matches(actual: str | None, expected: str) -> bool:
    return (
        isinstance(actual, str)
        and canonical_translation_value(actual) == canonical_translation_value(expected)
    )


def reviewed_translation_drift(
    catalog: dict, extracted: dict[str, str], translations: dict | None = None
) -> list[str]:
    """Report managed catalog values that differ from the reviewed master mapping."""
    translations = load_reviewed_translations() if translations is None else translations
    failures: list[str] = []
    strings = catalog.get("strings", {})
    for key, source_value in extracted.items():
        reviewed = translations.get(key)
        expectation = reviewed_translation_expectation(key, source_value, reviewed)
        if expectation is None:
            continue
        chinese_value, english_value = expectation
        entry = strings.get(key, {})
        if not translation_value_matches(localized_value(entry, "zh-Hans"), chinese_value):
            failures.append(f"{key}: zh-Hans differs from reviewed translation")
        if is_structured_plural(english_value):
            expected = structured_english_localization(source_value, english_value)
            actual = entry.get("localizations", {}).get("en", {})
            if (actual.get("stringUnit") != expected["stringUnit"]
                    or actual.get("substitutions") != expected["substitutions"]
                    or actual.get("variations")):
                failures.append(f"{key}: en structured plural differs from reviewed translation")
        elif isinstance(english_value, dict):
            actual = localized_effective_plural_values(entry, "en")
            for category, expected in sorted(english_value.items()):
                if not translation_value_matches(actual.get(category), expected):
                    failures.append(f"{key}: en {category} differs from reviewed translation")
        elif not translation_value_matches(localized_value(entry, "en"), english_value):
            failures.append(f"{key}: en differs from reviewed translation")
    return failures


def _localization(entry: dict, language: str) -> dict:
    localizations = entry.setdefault("localizations", {})
    value = localizations.setdefault(language, {})
    if not isinstance(value, dict):
        value = {}
        localizations[language] = value
    return value


def update_localization_string(entry: dict, language: str, value: str) -> None:
    """Update a direct value while retaining surrounding catalog metadata."""
    localization = _localization(entry, language)
    unit = localization.get("stringUnit")
    if isinstance(unit, dict):
        unit["value"] = value
        unit["state"] = "translated"
        return
    plural = localization.get("variations", {}).get("plural", {})
    if isinstance(plural, dict) and plural:
        for variation in plural.values():
            if isinstance(variation, dict):
                variation.setdefault("stringUnit", {})["value"] = value
                variation["stringUnit"]["state"] = "translated"
        return
    localization["stringUnit"] = {"state": "translated", "value": value}


def update_localization_plural(
    entry: dict, language: str, values: dict[str, str], *, key: str = ""
) -> None:
    """Update plural text in-place, retaining comments, substitutions and states."""
    localization = _localization(entry, language)
    substitutions = localization.get("substitutions")
    if isinstance(substitutions, dict) and substitutions:
        direct_unit = localization.get("stringUnit")
        direct = direct_unit.get("value") if isinstance(direct_unit, dict) else None
        if isinstance(direct_unit, dict):
            direct_unit["state"] = "translated"
        names = list(substitutions)
        updates: list[tuple[dict, str]] = []
        if isinstance(direct, str) and names:
            parts = re.split(r"(%#@[A-Za-z0-9_.-]+@)", direct)
            markers = [part[3:-1] for part in parts if part.startswith("%#@")]
            static = [part for part in parts if not part.startswith("%#@")]
            for category, expected in values.items():
                pattern = "^" + "(.*?)".join(re.escape(part) for part in static) + "$"
                match = re.match(pattern, expected)
                if not match or len(markers) != len(match.groups()):
                    raise RuntimeError(
                        f"reviewed plural template mismatch: {key or language}"
                    )
                captures = dict(zip(markers, match.groups()))
                for name, substitution in substitutions.items():
                    replacement = captures.get(name)
                    plural = substitution.get("variations", {}).get("plural", {})
                    if not isinstance(plural, dict) or not isinstance(replacement, str):
                        raise RuntimeError(
                            f"reviewed plural substitution mismatch: {key or language}"
                        )
                    variation = plural.get(category)
                    if not isinstance(variation, dict):
                        variation = {
                            "stringUnit": {"state": "translated", "value": replacement}
                        }
                        plural[category] = variation
                    updates.append((variation, replacement))
            for variation, replacement in updates:
                unit = variation.setdefault("stringUnit", {})
                unit["value"] = replacement
                unit["state"] = "translated"
            normalize_plural_substitutions(entry)
        elif not isinstance(direct, str):
            raise RuntimeError(f"reviewed plural template mismatch: {key or language}")
        return
    plural = localization.get("variations", {}).get("plural")
    if isinstance(plural, dict) and plural:
        for category, variation in plural.items():
            if category in values and isinstance(variation, dict):
                unit = variation.setdefault("stringUnit", {})
                unit["value"] = values[category]
                unit["state"] = "translated"
        for category, value in values.items():
            if category not in plural:
                plural[category] = {
                    "stringUnit": {"state": "translated", "value": value}
                }
        return
    localization.pop("stringUnit", None)
    localization.setdefault("variations", {}).setdefault("plural", {})
    for category, value in values.items():
        localization["variations"]["plural"][category] = {
            "stringUnit": {"state": "translated", "value": value}
        }


def prune_catalog(catalog: dict, managed_keys: set[str]) -> list[str]:
    strings = catalog.setdefault("strings", {})
    removed = sorted(set(strings).difference(managed_keys))
    for key in removed:
        del strings[key]
    return removed


def pruned_reviewed_translation_files(
    managed_keys: set[str],
    core_keys: set[str] | None = None,
) -> tuple[dict[Path, dict], dict[Path, list[str]]]:
    managed_keys = managed_keys | (core_keys or set())
    pruned_files: dict[Path, dict] = {}
    removed_by_path: dict[Path, list[str]] = {}
    for path in TRANSLATION_PATHS:
        entries = load_reviewed_translation_file(path)
        removed = sorted(set(entries).difference(managed_keys))
        pruned_files[path] = {
            key: value for key, value in entries.items() if key in managed_keys
        }
        removed_by_path[path] = removed
    return pruned_files, removed_by_path


def synchronize(
    catalog: dict, extracted: dict[str, str], translations: dict | None = None
) -> dict:
    strings = catalog.setdefault("strings", {})
    translations = load_reviewed_translations() if translations is None else translations

    for key, source_value in extracted.items():
        entry = strings.get(key, {})
        source_placeholders = sorted(placeholders(source_value))
        reviewed_translation = translations.get(key)
        expectation = reviewed_translation_expectation(
            key, source_value, reviewed_translation
        )
        if expectation is not None:
            chinese_value, english_value = expectation
            update_localization_string(entry, "zh-Hans", chinese_value)
            if is_structured_plural(english_value):
                localization = _localization(entry, "en")
                localization.pop("variations", None)
                localization.update(structured_english_localization(source_value, english_value))
            elif isinstance(english_value, dict):
                update_localization_plural(entry, "en", english_value, key=key)
            else:
                update_localization_string(entry, "en", english_value)
            strings[key] = entry
            continue
        existing_values_are_valid = (
            localized_value(entry, "zh-Hans")
            and localized_value(entry, "en")
            and localized_state(entry, "zh-Hans") == "translated"
            and localized_state(entry, "en") == "translated"
            and sorted(placeholders(localized_value(entry, "zh-Hans") or "")) == source_placeholders
            and sorted(placeholders(localized_value(entry, "en") or "")) == source_placeholders
        )
        if existing_values_are_valid:
            continue
        if expectation is None:
            raise RuntimeError(f"missing reviewed offline translation: {key}")
    for entry in strings.values():
        if isinstance(entry, dict):
            normalize_plural_substitutions(entry)
    return catalog


def shortcut_reviewed_keys(
    localizable: dict[str, str], phrase_groups: dict[str, list[str]]
) -> set[str]:
    return set(localizable) | {phrase for phrases in phrase_groups.values() for phrase in phrases}


def shortcut_reviewed_values(source: str, translations: dict) -> tuple[str, str]:
    """Extension catalogs never act as a second reviewed translation source."""
    expectation = reviewed_translation_expectation(source, source, translations.get(source))
    if expectation is None or not isinstance(expectation[1], str):
        raise RuntimeError(f"missing reviewed shortcut translation: {source}")
    for language, value in zip(("zh-Hans", "en"), expectation):
        if sorted(placeholders(value)) != sorted(placeholders(source)):
            raise RuntimeError(f"{source}: reviewed {language} shortcut placeholders differ")
        if language == "en" and CJK_PATTERN.search(value):
            raise RuntimeError(f"{source}: reviewed English shortcut value contains CJK text")
    return expectation


def synchronize_shortcut_catalogs(
    catalogs: dict[str, dict],
    localizable: dict[str, str],
    phrase_groups: dict[str, list[str]],
    translations: dict | None = None,
) -> dict[str, dict]:
    translations = load_reviewed_translations() if translations is None else translations
    # Validate every master value before mutating either catalog.
    reviewed = {
        key: shortcut_reviewed_values(key, translations)
        for key in shortcut_reviewed_keys(localizable, phrase_groups)
    }
    synchronize(catalogs["Localizable"], localizable, translations)
    strings = catalogs["AppShortcuts"].setdefault("strings", {})
    for key, phrases in phrase_groups.items():
        entry = strings.setdefault(key, {})
        entry["extractionState"] = "extracted_with_value"
        for index, language in enumerate(("zh-Hans", "en")):
            localization = _localization(entry, language)
            for old_representation in ("stringUnit", "variations", "substitutions"):
                localization.pop(old_representation, None)
            localization["stringSet"] = {
                "state": "translated", "values": [reviewed[phrase][index] for phrase in phrases],
            }
    return catalogs


def validate_shortcut_catalogs(
    catalogs: dict[str, dict],
    localizable: dict[str, str],
    phrase_groups: dict[str, list[str]],
    translations: dict | None = None,
    *,
    reject_stale: bool = True,
) -> list[str]:
    translations = load_reviewed_translations() if translations is None else translations
    failures: list[str] = []
    reviewed: dict[str, tuple[str, str]] = {}
    for source in sorted(shortcut_reviewed_keys(localizable, phrase_groups)):
        try:
            reviewed[source] = shortcut_reviewed_values(source, translations)
        except RuntimeError as error:
            failures.append(str(error))
    for table, catalog in catalogs.items():
        if catalog.get("sourceLanguage") != "zh-Hans":
            failures.append(f"ShortcutExtension/{table}: sourceLanguage must be zh-Hans")
        if reject_stale:
            managed = set(localizable) if table == "Localizable" else set(phrase_groups)
            failures.extend(f"ShortcutExtension/{table}/{key}: stale catalog key"
                for key in stale_catalog_keys(catalog, managed))
    failures.extend(f"ShortcutExtension/Localizable/{error}"
        for error in validate(catalogs["Localizable"], localizable, set()))
    failures.extend(f"ShortcutExtension/Localizable/{error}"
        for error in reviewed_translation_drift(catalogs["Localizable"], localizable, translations))
    strings = catalogs["AppShortcuts"].get("strings", {})
    for key, phrases in phrase_groups.items():
        entry = strings.get(key, {})
        for language_index, language in enumerate(("zh-Hans", "en")):
            string_set = entry.get("localizations", {}).get(language, {}).get("stringSet", {})
            values = string_set.get("values")
            if not isinstance(values, list) or not all(isinstance(value, str) and value for value in values):
                failures.append(f"ShortcutExtension/AppShortcuts/{key}: missing {language} stringSet")
                continue
            if string_set.get("state") != "translated":
                failures.append(f"ShortcutExtension/AppShortcuts/{key}: {language} state must be translated")
            if len(values) != len(phrases):
                failures.append(f"ShortcutExtension/AppShortcuts/{key}: {language} phrase count differs")
            for source, value in zip(phrases, values):
                if sorted(placeholders(value)) != sorted(placeholders(source)):
                    failures.append(f"{source}: {language} shortcut placeholders differ")
                if language == "en" and CJK_PATTERN.search(value):
                    failures.append(f"{source}: English shortcut phrase contains CJK text")
                if source in reviewed and not translation_value_matches(value, reviewed[source][language_index]):
                    failures.append(f"{source}: {language} differs from reviewed shortcut translation")
    return failures


def catalog_entry(chinese_value: str, english_value: str | dict[str, str]) -> dict:
    english_localization: dict
    if isinstance(english_value, dict):
        english_localization = {
            "variations": {
                "plural": {
                    category: {
                        "stringUnit": {"state": "translated", "value": value}
                    }
                    for category, value in sorted(english_value.items())
                }
            }
        }
    else:
        english_localization = {
            "stringUnit": {"state": "translated", "value": english_value}
        }
    return {
        "localizations": {
            "en": english_localization,
            "zh-Hans": {"stringUnit": {"state": "translated", "value": chinese_value}},
        }
    }


_BROWSER_WORKBENCH_UI_PATTERN = re.compile(
    r"""(?<![A-Za-z0-9_$.])ui\s*\(\s*(['"])((?:\\[\s\S]|(?!\1)[^\\\n])*)\1"""
)
_JS_ESCAPE_MAP = {
    "\\": "\\",
    '"': '"',
    "'": "'",
    "n": "\n",
    "r": "\r",
    "t": "\t",
    "b": "\b",
    "f": "\f",
    "/": "/",
}


def resolve_browser_catalog_path() -> Path:
    if BROWSER_CATALOG_PATH != _DEFAULT_BROWSER_CATALOG_PATH:
        return BROWSER_CATALOG_PATH
    if SOURCE_ROOT != _DEFAULT_SOURCE_ROOT:
        return SOURCE_ROOT / "Resources" / "workbench-en.json"
    return BROWSER_CATALOG_PATH


def _strip_js_comments(source: str) -> str:
    """Replace JS line and block comments with spaces while preserving string literals."""
    result = list(source)
    index = 0
    length = len(source)
    while index < length:
        character = source[index]
        if character in ('"', "'", "`"):
            quote = character
            index += 1
            while index < length:
                current = source[index]
                if current == "\\":
                    index += 2
                    continue
                if quote != "`" and current == "\n":
                    index += 1
                    break
                if current == quote:
                    index += 1
                    break
                index += 1
            continue
        if source.startswith("//", index):
            end = source.find("\n", index)
            end = length if end < 0 else end
            result[index:end] = [" "] * (end - index)
            index = end
            continue
        if source.startswith("/*", index):
            end = source.find("*/", index + 2)
            end = length if end < 0 else end + 2
            result[index:end] = ["\n" if c == "\n" else " " for c in source[index:end]]
            index = end
            continue
        index += 1
    return "".join(result)


def _decode_js_string_literal(raw: str) -> str:
    result: list[str] = []
    index = 0
    length = len(raw)
    while index < length:
        character = raw[index]
        if character != "\\" or index + 1 >= length:
            result.append(character)
            index += 1
            continue
        nxt = raw[index + 1]
        if nxt in _JS_ESCAPE_MAP:
            result.append(_JS_ESCAPE_MAP[nxt])
            index += 2
        elif nxt == "x" and index + 3 < length:
            hex_digits = raw[index + 2:index + 4]
            if all(ch in "0123456789abcdefABCDEF" for ch in hex_digits):
                result.append(chr(int(hex_digits, 16)))
                index += 4
                continue
            result.append(nxt)
            index += 2
        elif nxt == "u" and index + 2 < length:
            if raw[index + 2] == "{":
                end = raw.find("}", index + 3)
                if end > index + 3 and all(ch in "0123456789abcdefABCDEF" for ch in raw[index + 3:end]):
                    result.append(chr(int(raw[index + 3:end], 16)))
                    index = end + 1
                    continue
            elif index + 5 < length:
                hex_digits = raw[index + 2:index + 6]
                if all(ch in "0123456789abcdefABCDEF" for ch in hex_digits):
                    result.append(chr(int(hex_digits, 16)))
                    index += 6
                    continue
            result.append(nxt)
            index += 2
        else:
            result.append(nxt)
            index += 2
    return "".join(result)


def extract_browser_workbench_keys(resources_dir: Path) -> set[str]:
    """Extract literal ui(...) localization keys from browser workbench JS files."""
    if not resources_dir.is_dir():
        return set()
    keys: set[str] = set()
    for path in sorted(resources_dir.glob("workbench*.js")):
        if not path.is_file():
            continue
        stripped = _strip_js_comments(path.read_text(encoding="utf-8"))
        for match in _BROWSER_WORKBENCH_UI_PATTERN.finditer(stripped):
            value = _decode_js_string_literal(match.group(2))
            if value:
                keys.add(value)
    return keys


def localization_input_hashes() -> dict[str, str]:
    paths = set((ROOT / "Sources").rglob("*.swift"))
    paths.update(SHORTCUT_SOURCE_ROOT.rglob("*.swift"))
    paths.update(SHARE_SOURCE_ROOT.rglob("*.swift"))
    paths.update(CORE_RESOURCE_ROOT.rglob("*.strings"))
    paths.update(TRANSLATION_PATHS)
    # Detect fragments added after module import as well as edits/removals.
    paths.update((ROOT / "script").glob("ui_*translations*.json"))
    paths.update((CATALOG_PATH, SHARE_CATALOG_PATH, *SHORTCUT_CATALOG_PATHS.values(), DYNAMIC_KEYS_PATH,
                  ROOT / "Package.swift", ROOT / "Package.resolved"))
    browser_path = resolve_browser_catalog_path()
    if browser_path.exists():
        paths.add(browser_path)
    if browser_path.parent.is_dir():
        paths.update(browser_path.parent.glob("workbench*.js"))
    return {
        str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(paths) if path.is_file()
    }


def retained_catalog_changes(before: dict, after: dict, expected_keys: set[str]) -> list[str]:
    if ({key: value for key, value in before.items() if key != "strings"}
            != {key: value for key, value in after.items() if key != "strings"}):
        raise RuntimeError("unexpected catalog metadata changes; retained proposal was not published")
    old_strings = before.get("strings", {})
    new_strings = after.get("strings", {})
    changes = sorted(key for key in set(old_strings) | set(new_strings)
                     if key not in old_strings or key not in new_strings
                     or old_strings[key] != new_strings[key])
    unexpected = sorted(set(changes) - expected_keys)
    if unexpected:
        raise RuntimeError("unexpected catalog key changes; retained proposal was not published: "
                           + ", ".join(unexpected))
    return changes


def validate_retained_catalog_set(before: dict, after: dict, expected_keys: set[str]) -> None:
    if set(before) != set(after):
        raise RuntimeError("unexpected catalog set changes; retained proposal was not published")
    for tag, value in after.items():
        retained_catalog_changes(before[tag], value, expected_keys if tag == "app" else set())


def targeted_retained_prune(
    catalog: dict, translations: dict, targets: set[str], referenced_keys: set[str]
) -> tuple[dict, dict]:
    """Remove only explicitly approved keys proven unused across every managed source."""
    still_used = sorted(targets & referenced_keys)
    if still_used:
        raise RuntimeError("requested pruned key is still referenced: " + ", ".join(still_used))
    missing = sorted(targets - (set(catalog.get("strings", {})) | set(translations)))
    if missing:
        raise RuntimeError("requested pruned key does not exist in app catalog or master: "
                           + ", ".join(missing))
    # Keep callers' extracted/catalog evidence intact until all targets pass validation.
    result = dict(catalog)
    result["strings"] = {key: value for key, value in catalog.get("strings", {}).items()
                         if key not in targets}
    return result, {key: value for key, value in translations.items() if key not in targets}


def validate_retained_pruning(
    before: dict, after: dict, master_before: dict, master_after: dict,
    expected_keys: set[str], targets: set[str], referenced_keys: set[str],
) -> None:
    expected_app, expected_master = targeted_retained_prune(
        before["app"], master_before, targets, referenced_keys
    )
    # Pruning authorization permits deletion only, never editing/reintroducing a target.
    for key in targets:
        if key in after["app"].get("strings", {}):
            raise RuntimeError("requested pruned key remains in app catalog: " + key)
    if master_after != expected_master:
        raise RuntimeError("unexpected master translation changes; retained proposal was not published")
    validate_retained_catalog_set(before, after, expected_keys | targets)
    retained_catalog_changes(expected_app, after["app"], expected_keys)


def publish_retained_files(
    files: dict[str, tuple[Path, bytes, bytes]], run_directory: Path,
    initial_hashes: dict[str, str],
) -> list[str]:
    """Stage every output and backup before sequential, guarded file replacements.

    This is not a cross-file transaction: failures retain all originals, remaining
    staging files, and both the complete and catalog-only written-file records.
    """
    staging = run_directory / "staging"
    original = run_directory / "original"
    staging.mkdir(exist_ok=True)
    original.mkdir(exist_ok=True)
    changed = {name: item for name, item in files.items() if item[1] != item[2]}
    written: list[str] = []
    written_catalogs: list[str] = []
    expected_hashes = dict(initial_hashes)
    try:
        for name, (path, baseline, content) in changed.items():
            (original / name).write_bytes(baseline)
            (staging / name).write_bytes(content)
        for name, (path, baseline, content) in changed.items():
            if localization_input_hashes() != expected_hashes:
                raise RuntimeError(f"localization inputs changed before publication; retained evidence: {run_directory}")
            if path.read_bytes() != baseline:
                raise RuntimeError(f"localization file changed before replacement; retained staging: {staging / name}")
            if (staging / name).read_bytes() != content:
                raise RuntimeError(f"retained staging changed before replacement: {staging / name}")
            os.replace(staging / name, path)
            relative_path = str(path.relative_to(ROOT))
            written.append(relative_path)
            if name.endswith(".xcstrings"):
                written_catalogs.append(relative_path)
            expected_hashes[relative_path] = hashlib.sha256(content).hexdigest()
    finally:
        for name, values in (("written-files.json", written),
                             ("written-catalogs.json", written_catalogs)):
            (run_directory / name).write_text(
                json.dumps(values, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
            )
    return written


def main() -> int:
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--check",
        action="store_true",
        help="Validate the declared app, Core, shortcut, and Share extension scope without file changes.",
    )
    mode.add_argument(
        "--prune-stale",
        action="store_true",
        help="Synchronize managed keys and remove unreferenced catalog/translation entries.",
    )
    mode.add_argument(
        "--merge-reviewed-translations",
        action="store_true",
        help="Merge root-level reviewed translation fragments into the master dictionary and archive them.",
    )
    parser.add_argument("--sandboxed", action="store_true",
                        help="Keep SwiftPM sandboxing; requires --keep-work-directory.")
    parser.add_argument("--share-extension-only", action="store_true",
                        help="With --check, validate only Share extension sources and catalog without building the app.")
    parser.add_argument("--keep-work-directory", type=Path,
                        help="Retain a unique run under this repository .build/tmp directory.")
    parser.add_argument("--expected-key", action="append", default=[],
                        help="Allow this exact app catalog key to change in a sandboxed write run; repeat as needed.")
    parser.add_argument("--expected-pruned-key", action="append", default=[],
                        help="Remove this exact unused app/master key in a sandboxed write run; repeat as needed.")
    arguments = parser.parse_args()
    if arguments.share_extension_only:
        if not arguments.check or arguments.sandboxed or arguments.keep_work_directory \
                or arguments.expected_key or arguments.expected_pruned_key:
            parser.error("--share-extension-only requires --check and cannot use retained app options")
        extracted = extract_share_localizations()
        failures = validate_share_catalog(json.loads(SHARE_CATALOG_PATH.read_text(encoding="utf-8")), extracted)
        for failure in failures:
            print(f"- {failure}")
        if not failures:
            print(f"Share extension localization: {len(extracted)} reviewed zh-Hans/en keys; no app build or UI validation")
        return int(bool(failures))
    try:
        validate_execution_options(
            sandboxed=arguments.sandboxed, keep_work_directory=arguments.keep_work_directory,
            prune_stale=arguments.prune_stale,
            merge_reviewed_translations=arguments.merge_reviewed_translations,
            expected_keys=arguments.expected_key,
            expected_pruned_keys=arguments.expected_pruned_key,
        )
        if arguments.sandboxed:
            validate_retained_work_directory(arguments.keep_work_directory)
            if arguments.check and arguments.expected_pruned_key:
                raise ValueError("--expected-pruned-key cannot be combined with --check")
            if not arguments.check and not (arguments.expected_key or arguments.expected_pruned_key):
                raise ValueError("sandboxed synchronization requires --expected-key or --expected-pruned-key")
    except ValueError as error:
        parser.error(str(error))
    if arguments.merge_reviewed_translations:
        fragment_count, entry_count = merge_reviewed_translation_fragments()
        print(
            f"reviewed translations: merged and archived {fragment_count} fragment(s); "
            f"master dictionary contains {entry_count} entries"
        )
        return 0
    work_directory = (
        create_retained_run_directory(arguments.keep_work_directory) if arguments.sandboxed else None
    )
    browser_path = resolve_browser_catalog_path()
    browser_has_catalog = browser_path.exists()
    initial_hashes = localization_input_hashes() if work_directory is not None else None
    catalog_paths = {"app": CATALOG_PATH, "share": SHARE_CATALOG_PATH,
                     **{f"shortcut-{table}": path for table, path in SHORTCUT_CATALOG_PATHS.items()}}
    initial_catalogs = (
        {tag: path.read_bytes() for tag, path in catalog_paths.items()}
        if work_directory is not None else {}
    )
    initial_browser = browser_path.read_bytes() if (work_directory is not None and browser_has_catalog) else None
    initial_master = TRANSLATION_PATH.read_bytes() if arguments.expected_pruned_key else None
    if work_directory is not None:
        (work_directory / "input-hashes.json").write_text(
            json.dumps(initial_hashes, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
    display_name_gaps = direct_display_name_localization_gaps()
    if display_name_gaps:
        print(
            f"ui-scoped localization catalog: {len(display_name_gaps)} "
            "direct displayName use(s) bypass semantic localization"
        )
        for gap in display_name_gaps[:20]:
            print(f"- {gap}")
        return 1
    extraction_arguments = {"work_directory": work_directory} if work_directory is not None else {}
    compiler_extracted = extract_compiler_localizations(**extraction_arguments)
    statically_extracted = dict(compiler_extracted)
    statically_extracted.update(extract_swiftui_strings(**extraction_arguments))
    statically_extracted.update(extract_literal_localization_calls())
    statically_extracted.update(extract_component_localization_keys())
    workspace_navigation_keys = extract_workspace_navigation_keys()
    display_name_semantic_keys = extract_display_name_semantic_keys()
    statically_extracted.update(workspace_navigation_keys)
    statically_extracted.update(display_name_semantic_keys)
    dynamic_key_groups = load_dynamic_key_allowlist()
    dynamic_failures = validate_dynamic_key_allowlist(
        dynamic_key_groups,
        set(statically_extracted),
        extract_normalized_source_literals(),
    )
    if dynamic_failures:
        print(
            f"ui-scoped localization catalog: {len(dynamic_failures)} dynamic allowlist issue(s)"
        )
        for failure in dynamic_failures:
            print(f"- {failure}")
        return 1
    dynamic_keys = set().union(*dynamic_key_groups.values())
    extracted = dict(statically_extracted)
    extracted.update({key: key for key in dynamic_keys})
    catalog = json.loads(CATALOG_PATH.read_text(encoding="utf-8"))
    model_keys = set(workspace_navigation_keys) | set(display_name_semantic_keys)
    core_extracted = extract_core_localization_keys()
    core_failures = validate_core_localizations(core_extracted)
    shortcut_localizable, shortcut_phrases = extract_shortcut_localizations()
    shortcut_catalogs = {
        table: json.loads(path.read_text(encoding="utf-8"))
        for table, path in SHORTCUT_CATALOG_PATHS.items()
    }
    shortcut_keys = shortcut_reviewed_keys(shortcut_localizable, shortcut_phrases)
    share_extracted = extract_share_localizations()
    share_catalog = json.loads(SHARE_CATALOG_PATH.read_text(encoding="utf-8"))
    browser_strings = json.loads(browser_path.read_text(encoding="utf-8")) if browser_has_catalog else {}
    extracted_browser_keys = extract_browser_workbench_keys(browser_path.parent)
    browser_master = load_reviewed_translations() if (browser_has_catalog or extracted_browser_keys) else {}
    browser_values: dict[str, str] = {}
    browser_failures: list[str] = []
    for key in sorted(set(browser_strings) | extracted_browser_keys):
        entry = browser_master.get(key)
        english = entry if isinstance(entry, str) else entry.get("en") if isinstance(entry, dict) else None
        if not isinstance(english, str) or not english.strip():
            browser_failures.append(f"{key}: missing reviewed English translation for browser workbench")
        else:
            browser_values[key] = english
    reviewed_translation_keys = (
        set(browser_strings)
        | extracted_browser_keys
        | set(extracted)
        | set(core_extracted)
        | shortcut_keys
        | set(share_extracted)
    )
    if work_directory is not None and localization_input_hashes() != initial_hashes:
        raise RuntimeError(f"localization inputs changed during extraction; retained evidence: {work_directory}")

    if arguments.check:
        translations = load_reviewed_translations()
        stale_catalog = stale_catalog_keys(catalog, set(extracted))
        stale_translations = stale_reviewed_translation_keys(translations, reviewed_translation_keys)
        unregistered_cjk_keys = unregistered_cjk_ui_keys(catalog, extracted)
        unregistered_cjk_key_set = set(unregistered_cjk_keys)
        registered_or_non_cjk = {
            key: value
            for key, value in extracted.items()
            if key not in unregistered_cjk_key_set
        }
        failures = [
            f"{key}: unregistered CJK UI key"
            for key in unregistered_cjk_keys
        ]
        failures += validate(catalog, registered_or_non_cjk, model_keys) + core_failures + browser_failures
        if browser_has_catalog and browser_values != browser_strings:
            for key in sorted(browser_values):
                if key not in browser_strings:
                    failures.append(f"{key}: missing browser workbench English entry")
                elif browser_strings[key] != browser_values[key]:
                    failures.append(f"{key}: browser workbench English translation differs from reviewed dictionary")
        failures += reviewed_translation_drift(
            catalog, registered_or_non_cjk, translations
        )
        failures += validate_shortcut_catalogs(
            shortcut_catalogs, shortcut_localizable, shortcut_phrases, translations)
        failures += validate_share_catalog(share_catalog, share_extracted, translations)
        failures += [f"{key}: stale catalog key" for key in stale_catalog]
        failures += [f"{key}: stale reviewed translation key" for key in stale_translations]
        if failures:
            print(
                "ui-scoped localization catalog: "
                f"{len(unregistered_cjk_keys)} unregistered CJK UI key(s); "
                f"{len(failures)} total coverage issue(s)"
            )
            for failure in failures[:100]:
                print(f"- {failure}")
            if len(failures) > 100:
                print(f"- ... {len(failures) - 100} more issue(s)")
            return 1
        print(
            f"ui-scoped localization catalog: {len(compiler_extracted)} compiler-extracted keys, "
            f"{len(statically_extracted)} combined static keys, "
            f"{len(dynamic_keys)} reviewed dynamic keys, "
            f"{len(core_extracted)} migrated Core presentation keys, "
            f"{len(shortcut_keys)} shortcut keys, and {len(share_extracted)} Share extension keys have valid zh-Hans/en values; "
            "no extracted CJK UI key or stale managed entry remains"
        )
        return 0

    synchronized = synchronize(catalog, extracted)
    synchronized_shortcuts = synchronize_shortcut_catalogs(
        shortcut_catalogs, shortcut_localizable, shortcut_phrases)
    synchronized_share = synchronize(share_catalog, share_extracted)
    removed_catalog_keys: list[str] = []
    pruned_translation_files: dict[Path, dict] = {}
    removed_translation_keys: dict[Path, list[str]] = {}
    if arguments.prune_stale:
        removed_catalog_keys = prune_catalog(synchronized, set(extracted))
        removed_catalog_keys += prune_catalog(synchronized_shortcuts["Localizable"], set(shortcut_localizable))
        removed_catalog_keys += prune_catalog(synchronized_shortcuts["AppShortcuts"], set(shortcut_phrases))
        removed_catalog_keys += prune_catalog(synchronized_share, set(share_extracted))
        pruned_translation_files, removed_translation_keys = pruned_reviewed_translation_files(
            set(browser_strings) | extracted_browser_keys | set(extracted) | shortcut_keys | set(share_extracted),
            set(core_extracted),
        )
    targeted_master = None
    if arguments.expected_pruned_key:
        synchronized, targeted_master = targeted_retained_prune(
            synchronized, load_reviewed_translation_file(TRANSLATION_PATH),
            set(arguments.expected_pruned_key), reviewed_translation_keys,
        )
    failures = validate(synchronized, extracted, model_keys) + core_failures + browser_failures
    failures += validate_shortcut_catalogs(
        synchronized_shortcuts, shortcut_localizable, shortcut_phrases, reject_stale=arguments.prune_stale)
    failures += validate_share_catalog(synchronized_share, share_extracted)
    if failures:
        raise RuntimeError("; ".join(failures))
    browser_changed = browser_has_catalog and browser_values != browser_strings
    if work_directory is not None:
        generated = {"app": synchronized, "share": synchronized_share,
                     **{f"shortcut-{table}": value for table, value in synchronized_shortcuts.items()}}
        pending = work_directory / "pending"
        pending.mkdir()
        proposal = {}
        serialized = {}
        for tag, value in generated.items():
            serialized[tag] = (json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
            (pending / f"{tag}.xcstrings").write_bytes(serialized[tag])
            old = json.loads(initial_catalogs[tag])
            proposal[tag] = sorted(key for key in set(old.get("strings", {})) | set(value.get("strings", {}))
                                   if key not in old.get("strings", {}) or key not in value.get("strings", {})
                                   or old["strings"][key] != value["strings"][key])
        if targeted_master is not None:
            serialized["master-translations"] = (
                json.dumps(targeted_master, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
            ).encode("utf-8")
            (pending / "master-translations.json").write_bytes(serialized["master-translations"])
            proposal["master-translations"] = sorted(set(json.loads(initial_master)) - set(targeted_master))
        browser_bytes = b""
        if browser_changed:
            browser_bytes = (json.dumps(browser_values, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode("utf-8")
            (pending / "browser.json").write_bytes(browser_bytes)
            old_browser = json.loads(initial_browser)
            proposal["browser"] = sorted(
                key for key in set(old_browser) | set(browser_values)
                if old_browser.get(key) != browser_values.get(key)
            )
        (work_directory / "proposed-changes.json").write_text(
            json.dumps(proposal, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        if targeted_master is not None:
            validate_retained_pruning(
                {tag: json.loads(value) for tag, value in initial_catalogs.items()}, generated,
                json.loads(initial_master), targeted_master, set(arguments.expected_key),
                set(arguments.expected_pruned_key), reviewed_translation_keys,
            )
        else:
            validate_retained_catalog_set(
                {tag: json.loads(value) for tag, value in initial_catalogs.items()},
                generated, set(arguments.expected_key),
            )
        if browser_changed:
            unexpected_browser = sorted(set(proposal["browser"]) - set(arguments.expected_key))
            if unexpected_browser:
                raise RuntimeError(
                    "unexpected browser catalog key changes; retained proposal was not published: "
                    + ", ".join(unexpected_browser)
                )
        if localization_input_hashes() != initial_hashes:
            raise RuntimeError(f"localization inputs changed before publication; retained evidence: {work_directory}")
        files = {f"{tag}.xcstrings": (path, initial_catalogs[tag],
                                     (initial_catalogs[tag] if generated[tag] == json.loads(initial_catalogs[tag])
                                      else serialized[tag]))
                 for tag, path in catalog_paths.items()}
        if targeted_master is not None:
            files["master-translations.json"] = (
                TRANSLATION_PATH, initial_master,
                (initial_master if targeted_master == json.loads(initial_master)
                 else serialized["master-translations"])
            )
        if browser_changed:
            files["browser.json"] = (browser_path, initial_browser, browser_bytes)
        written = publish_retained_files(files, work_directory, initial_hashes)
        print(f"localization catalog: sandboxed synchronization wrote {len(written)} file(s); retained evidence: {work_directory}")
        return 0
    CATALOG_PATH.write_text(
        json.dumps(synchronized, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    for table, path in SHORTCUT_CATALOG_PATHS.items():
        write_json_atomically(path, synchronized_shortcuts[table])
    write_json_atomically(SHARE_CATALOG_PATH, synchronized_share)
    if browser_changed:
        write_json_atomically(browser_path, browser_values)
    for path, entries in pruned_translation_files.items():
        path.write_text(
            json.dumps(entries, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
    print(
        f"localization catalog: synchronized {len(compiler_extracted)} compiler-extracted keys "
        f"and {len(statically_extracted)} combined static keys "
        f"and {len(dynamic_keys)} reviewed dynamic keys; "
        f"validated {len(core_extracted)} migrated Core presentation keys "
        f"and synchronized {len(shortcut_keys)} shortcut keys and {len(share_extracted)} Share extension keys"
    )
    if arguments.prune_stale:
        removed_translation_count = sum(
            len(keys) for keys in removed_translation_keys.values()
        )
        print(
            f"localization catalog: pruned {len(removed_catalog_keys)} stale catalog keys "
            f"and {removed_translation_count} stale reviewed translation entries"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
