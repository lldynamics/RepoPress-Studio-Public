#!/usr/bin/env python3
"""Reject tests that construct workbench persistence or credential stores with application defaults.

A production parameter whose default is ``KeychainTokenStore(...)`` reaches the
developer's login Keychain, so every test call of that initializer or method
must name the parameter, and every ``KeychainTokenStore(...)`` a test builds must
pass ``inMemory: true``. The defaulted parameters are discovered from each production source tree.
"""

from __future__ import annotations

import argparse
import re
import sys

sys.dont_write_bytecode = True
from collections.abc import Iterator
from pathlib import Path

from check_swift_safety import is_production_swift, mask_comments_and_strings, swift_files


ROOT = Path(__file__).resolve().parent.parent
BARE_CONSTRUCTOR = re.compile(
    r"\b(?:Workbench(?:Store|Persistence)|KnowledgeLibraryService|ManagedAttachmentFileStore|AIDataSharingConsentStore)(?:\s*\.\s*init)?\s*\(\s*\)"
)
WORKBENCH_STORE_CONSTRUCTOR = re.compile(r"\bWorkbenchStore(?:\s*\.\s*init)?\s*\(")
KEYCHAIN_DEFAULT_PARAMETER = re.compile(
    r"\b([A-Za-z_]\w*)\s*:\s*KeychainTokenStore\s*=\s*(?:KeychainTokenStore(?:\s*\.\s*init)?|\.\s*init)\s*\("
)
KEYCHAIN_CONSTRUCTOR = re.compile(
    r"\bKeychainTokenStore(?:\s*\.\s*init|\s*=\s*\.\s*init)?\s*\("
)
TYPE_DECLARATION = re.compile(r"\b(?:class|struct|actor|enum|extension)\s+([A-Za-z_]\w*)")
INITIALIZER_HEAD = re.compile(r"\binit[?!]?\s*(?:<[^{}()]*>)?$")
FUNCTION_HEAD = re.compile(r"\bfunc\s+([A-Za-z_]\w*)\s*(?:<[^{}()]*>)?$")
ARGUMENT_LABEL = re.compile(r"\s*([A-Za-z_]\w*)\s*:(?!:)")
DECLARATION_KEYWORDS = {"func", "var", "let", "case"}
OPENERS = "([{"
CLOSERS = ")]}"


def strip_swift_comments_and_strings(source: str) -> str:
    """Use the shared Swift lexer; interpolation expressions remain executable."""
    return mask_comments_and_strings(source)


def matching_close(text: str, open_index: int) -> int:
    depth = 0
    for index in range(open_index, len(text)):
        if text[index] in OPENERS:
            depth += 1
        elif text[index] in CLOSERS:
            depth -= 1
            if depth == 0:
                return index
    return -1


def enclosing_open(text: str, index: int) -> int:
    depth = 0
    for position in range(index - 1, -1, -1):
        if text[position] in CLOSERS:
            depth += 1
        elif text[position] in OPENERS:
            if depth == 0:
                return position
            depth -= 1
    return -1


def argument_labels(text: str, open_index: int, close_index: int) -> dict[str, str]:
    """Return the top-level ``label: value`` arguments of one call."""
    labels: dict[str, str] = {}
    depth = 0
    start = open_index + 1
    for position in range(open_index + 1, close_index + 1):
        char = text[position]
        if position < close_index and char in OPENERS:
            depth += 1
        elif position < close_index and char in CLOSERS:
            depth -= 1
        elif depth == 0 and (char == "," or position == close_index):
            argument = text[start:position]
            match = ARGUMENT_LABEL.match(argument)
            if match:
                labels[match.group(1)] = argument[match.end():].strip()
            start = position + 1
    return labels


def enclosing_type(text: str, index: int) -> str | None:
    innermost: str | None = None
    for match in TYPE_DECLARATION.finditer(text, 0, index):
        if match.group(1) in DECLARATION_KEYWORDS:
            continue
        brace = text.find("{", match.end())
        if not 0 <= brace < index:
            continue
        close = matching_close(text, brace)
        if close < 0 or close > index:
            innermost = match.group(1)
    return innermost


def callable_name(text: str, open_index: int) -> str | None:
    """Name a declaration's parameter list: ``Type`` for an initializer, ``.method`` otherwise."""
    head = text[:open_index].rstrip()
    if INITIALIZER_HEAD.search(head):
        return enclosing_type(text, open_index)
    function = FUNCTION_HEAD.search(head)
    return f".{function.group(1)}" if function else None


def credential_parameters(root: Path) -> dict[str, set[str]]:
    """Map each production callable to its parameters that default to a Keychain store."""
    result: dict[str, set[str]] = {}
    for path in swift_files(root):
        if not is_production_swift(path.relative_to(root).as_posix()):
            continue
        source = path.read_text(encoding="utf-8")
        if "KeychainTokenStore" not in source:
            continue
        text = strip_swift_comments_and_strings(source)
        for match in KEYCHAIN_DEFAULT_PARAMETER.finditer(text):
            open_index = enclosing_open(text, match.start())
            name = callable_name(text, open_index) if open_index >= 0 else None
            if name:
                result.setdefault(name, set()).add(match.group(1))
    return result


def call_pattern(name: str) -> re.Pattern[str]:
    if name.startswith("."):
        return re.compile(r"\.\s*" + re.escape(name[1:]) + r"\s*\(")
    return re.compile(r"\b" + re.escape(name) + r"(?:\s*\.\s*init)?\s*\(")


def calls(
    text: str, pattern: re.Pattern[str]
) -> Iterator[tuple[re.Match[str], dict[str, str]]]:
    for match in pattern.finditer(text):
        open_index = match.end() - 1
        close_index = matching_close(text, open_index)
        if close_index >= 0:
            yield match, argument_labels(text, open_index, close_index)


def violations(root: Path) -> list[str]:
    credential_callables = credential_parameters(root)
    names = ["WorkbenchStore", "WorkbenchPersistence", "KeychainTokenStore"]
    names += ["KnowledgeLibraryService", "ManagedAttachmentFileStore", "AIDataSharingConsentStore"]
    names += [name.lstrip(".") for name in credential_callables]
    result: list[str] = []
    for path in swift_files(root):
        if not any(part in ("Tests", "UITests") for part in path.relative_to(root).parts):
            continue
        source = path.read_text(encoding="utf-8")
        if not any(name in source for name in names):
            continue
        sanitized = strip_swift_comments_and_strings(source)
        found: list[tuple[int, str]] = []

        def report(match: re.Match[str], message: str) -> None:
            found.append((match.start(), message))

        bare_starts = set()
        for match in BARE_CONSTRUCTOR.finditer(sanitized):
            bare_starts.add(match.start())
            report(match, f"bare {match.group().strip()} is not allowed")
        for match, labels in calls(sanitized, WORKBENCH_STORE_CONSTRUCTOR):
            if match.start() not in bare_starts and "persistence" not in labels:
                report(
                    match,
                    "WorkbenchStore(...) must pass an isolated persistence parameter",
                )
        for name, required in sorted(credential_callables.items()):
            for match, labels in calls(sanitized, call_pattern(name)):
                missing = sorted(required - labels.keys())
                if missing and match.start() not in bare_starts:
                    report(
                        match,
                        f"{name.lstrip('.')}(...) must pass in-memory credential stores for "
                        f"{', '.join(missing)}; the default uses the login Keychain",
                    )
        for match, labels in calls(sanitized, KEYCHAIN_CONSTRUCTOR):
            if labels.get("inMemory") != "true":
                report(match, "KeychainTokenStore(...) must pass inMemory: true")
        relative = path.relative_to(root)
        for start, message in sorted(found):
            result.append(f"{relative}:{sanitized.count(chr(10), 0, start) + 1}: {message}")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    args = parser.parse_args()
    found = violations(args.root.resolve())
    if found:
        print("Test isolation violations:", file=sys.stderr)
        print("\n".join(found), file=sys.stderr)
        return 1
    print(
        "Test isolation check passed: no default workbench persistence or login-Keychain "
        "credential stores in tests."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
