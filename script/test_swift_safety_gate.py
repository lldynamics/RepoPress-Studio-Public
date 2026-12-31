#!/usr/bin/env python3
"""Regression tests for check_swift_safety.py."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True


ROOT = Path(__file__).resolve().parent.parent
GATE = ROOT / "script" / "check_swift_safety.py"


def run_gate(root: Path, exceptions: dict[str, object]) -> subprocess.CompletedProcess[str]:
    exception_path = root / "exceptions.json"
    exception_path.write_text(json.dumps(exceptions), encoding="utf-8")
    return subprocess.run(
        ["python3", str(GATE), "--root", str(root), "--exceptions", str(exception_path)],
        text=True,
        capture_output=True,
        check=False,
    )


def main() -> int:
    # Synthetic-only cases run outside the checkout; no Swift compiler is used.
    conversion_cases = [
        ('let u = URL(string: value)!', 'dynamic URL!'),
        ('let u = Foundation.URL(\n string: makeURL(value)\n)!', 'dynamic URL!'),
        ('let u = URL(string: "http://localhost:\\(port)")!', 'dynamic URL!'),
        ('let u = URL(string: #"http://localhost:\\#(port)"#)!', 'dynamic URL!'),
        ('let u = URL(string: "https://" + host)!', 'dynamic URL!'),
        ('let r = Range(makeRange(value),\n in: text)!', 'Range conversion!'),
        ('let r = Swift.Range(range, in: text)!', 'Range conversion!'),
        ('let u = URL(string: "https://example.com")!', None),
        ('let u = URL(string: #"https://example.com"#)!', None),
        ('let u = URL(string: "https://example.com/\\\\(literal)")!', None),
        ('let u = URL(string: value) != nil', None),
        ('let r = Range(uncheckedBounds: (low, high))', None),
        ('let r = NSRange(location: 0, length: 2)', None),
        ('let r = object.Range(value, in: text)!', None),
        ('let value: URL!; let flag = !enabled', None),
        ('// URL(string: value)!\nlet s = "Range(r, in: text)!"', None),
        ('/* Range(r, in: text)! */ let u = URL(fileURLWithPath: path)', None),
    ]
    with tempfile.TemporaryDirectory(prefix="swift-conversion-gate.") as temporary:
        root = Path(temporary)
        source = root / "Sources" / "Fixture.swift"
        source.parent.mkdir(parents=True)
        empty = {
            "schemaVersion": 1, "uncheckedSendable": [], "forcedOperations": [],
            "optionalOperations": [], "optionalOperationRules": [],
        }
        for section in ("optionalOperations", "optionalOperationRules", "forcedOperations"):
            forced = section == "forcedOperations"
            op = "try!" if forced else "try?"
            rule = {"file": "Sources/Fixture.swift", "contains": "reviewedCall",
                    "rationale": "fixture", **({"kind": op} if forced else {"category": "parsing"})}
            exceptions = {**empty, section: [rule]}
            for suffix in (" // reviewedCall", " /* reviewedCall */", '; print("reviewedCall")'):
                source.write_text(f"{op} otherCall(){suffix}\n", encoding="utf-8")
                result = run_gate(root, exceptions)
                assert result.returncode and f"unreviewed {op}" in result.stderr, result.stderr
        for marker in ("removeItem", "moveItem", "replaceItem", "persist", "migrate"):
            rule = {"file": "Sources/*", "category": "parsing", "contains": "optionalCall",
                    "rationale": "Only non-mutating operations should be accepted."}
            source.write_text("try? optionalCall(\n" + " // wrap\n" * 10 + marker + "())\n")
            result = run_gate(root, {**empty, "optionalOperationRules": [rule]})
            assert result.returncode and "unreviewed try?" in result.stderr, result.stderr
        source.write_text("struct Clean {}\n")
        stale = run_gate(root, {**empty, "optionalOperationRules": [rule]})
        assert stale.returncode and "stale try? rule" in stale.stderr, stale.stderr
        exact = {"file": "Sources/Fixture.swift", "category": "temporaryCleanup",
                 "contains": "try? files.removeItem(at: temp)", "occurrences": 1, "rationale": "Fixture."}
        source.write_text((exact["contains"] + "\n") * 2)
        duplicate = run_gate(root, {**empty, "optionalOperations": [exact]})
        assert duplicate.returncode and "occurrence count changed" in duplicate.stderr, duplicate.stderr
        for content, expected in conversion_cases:
            source.write_text(content + "\n", encoding="utf-8")
            result = run_gate(root, empty)
            if expected is None:
                assert result.returncode == 0, (content, result.stderr)
            else:
                assert result.returncode != 0, content
                assert "unreviewed " + expected in result.stderr, (content, result.stderr)
        source.write_text("struct SafeValue {}\n", encoding="utf-8")
        test_source = root / "Tests" / "Synthetic.swift"
        test_source.parent.mkdir()
        test_source.write_text('let u = URL(string: "https://example.com/\\(index)")!\n', encoding="utf-8")
        assert run_gate(root, empty).returncode == 0, "conversion scope must stay production-only"
    with tempfile.TemporaryDirectory(prefix="swift-safety-gate.") as temporary:
        root = Path(temporary)
        source = root / "Sources" / "Fixture.swift"
        source.parent.mkdir(parents=True)
        source.write_text(
            "final class LockedBox:\n"
            "  @unchecked Sendable {}\n"
            "func decode(_ value: Any) { _ = value as! String }\n"
            "func optional() { _ = try? loadOptional() }\n"
            "func risky() { _ = try? publisher.commit() }\n"
            "// final class CommentOnly: @unchecked Sendable {}\n"
            "let text = \"try! should not be scanned\"\n"
            "let interpolated = \"\\(try! load())\"\n"
            "let block = \"\"\"\n"
            "extension String: @unchecked Sendable\n"
            "\"\"\"\n",
            encoding="utf-8",
        )
        empty = {
            "schemaVersion": 1,
            "uncheckedSendable": [],
            "forcedOperations": [],
            "optionalOperations": [],
            "optionalOperationRules": [],
        }
        unreviewed = run_gate(root, empty)
        assert unreviewed.returncode != 0, unreviewed
        assert "unreviewed @unchecked Sendable" in unreviewed.stderr, unreviewed.stderr
        assert "unreviewed as!" in unreviewed.stderr, unreviewed.stderr
        assert "unreviewed try!" in unreviewed.stderr, unreviewed.stderr
        assert "unreviewed try?" in unreviewed.stderr, unreviewed.stderr
        assert "CommentOnly" not in unreviewed.stderr, unreviewed.stderr
        assert "extension String" not in unreviewed.stderr, unreviewed.stderr

        reviewed = {
            "schemaVersion": 1,
            "uncheckedSendable": [
                {
                    "file": "Sources/Fixture.swift",
                    "declaration": "LockedBox",
                    "rationale": "Fixture lock protects all state.",
                }
            ],
            "forcedOperations": [
                {
                    "file": "Sources/Fixture.swift",
                    "kind": "as!",
                    "contains": "value as! String",
                    "rationale": "Fixture deliberately verifies the reviewed cast path.",
                },
                {
                    "file": "Sources/Fixture.swift",
                    "kind": "try!",
                    "contains": "try! load()",
                    "rationale": "Fixture deliberately verifies interpolation scanning.",
                }
            ],
            "optionalOperations": [
                {
                    "file": "Sources/Fixture.swift",
                    "category": "parsing",
                    "contains": "try? loadOptional()",
                    "rationale": "Fixture deliberately verifies try? classification.",
                },
                {
                    "file": "Sources/Fixture.swift",
                    "category": "mainOperation",
                    "contains": "try? publisher.commit()",
                    "rationale": "Fixture deliberately verifies exact registration for a risky operation.",
                },
            ],
            "optionalOperationRules": [],
        }
        accepted = run_gate(root, reviewed)
        assert accepted.returncode == 0, accepted.stderr
        assert "1 production and 0 test audited @unchecked Sendable" in accepted.stdout, accepted.stdout
        assert "2 classified try?" in accepted.stdout, accepted.stdout

        # An isolated checkout may itself live below a parent's .build directory.
        # Only generated directories inside this checkout are excluded.
        nested_root = root / ".build" / "checkout"
        nested_source = nested_root / "Sources" / "Fixture.swift"
        nested_source.parent.mkdir(parents=True)
        nested_source.write_text(source.read_text(), encoding="utf-8")
        generated = nested_root / "Sources" / ".build" / "Generated.swift"
        generated.parent.mkdir(parents=True)
        generated.write_text("func generated() { try! generatedOnly() }\n", encoding="utf-8")
        nested_unreviewed = run_gate(nested_root, empty)
        assert nested_unreviewed.returncode != 0, nested_unreviewed
        assert "unreviewed @unchecked Sendable" in nested_unreviewed.stderr
        assert "unreviewed try!" in nested_unreviewed.stderr
        nested_reviewed = run_gate(nested_root, reviewed)
        assert nested_reviewed.returncode == 0, nested_reviewed.stderr
        assert "1 production and 0 test audited @unchecked Sendable" in nested_reviewed.stdout

        optional_only_stale = json.loads(json.dumps(reviewed))
        optional_only_stale["optionalOperations"].append(
            {
                "file": "Sources/Fixture.swift",
                "category": "parsing",
                "contains": "try? removedOptional()",
                "rationale": "Fixture deliberately verifies optional-only stale detection.",
            }
        )
        stale_optional = run_gate(root, optional_only_stale)
        assert stale_optional.returncode != 0, stale_optional
        assert "stale try? exception" in stale_optional.stderr, stale_optional.stderr

        source.write_text("struct SafeValue: Sendable {}\n", encoding="utf-8")
        stale = run_gate(root, reviewed)
        assert stale.returncode != 0, stale
        assert "stale @unchecked Sendable exception" in stale.stderr, stale.stderr

        source.write_text(
            "func multilineRiskyCleanup() {\n"
            "  _ = try? fileManager.removeItem(\n"
            "    at: recoveryURL\n"
            "  )\n"
            "}\n",
            encoding="utf-8",
        )
        wildcard_only = {
            "schemaVersion": 1,
            "uncheckedSendable": [],
            "forcedOperations": [],
            "optionalOperations": [],
            "optionalOperationRules": [
                {
                    "file": "Sources/*",
                    "category": "temporaryCleanup",
                    "contains": "try? fileManager.removeItem",
                    "rationale": "Wildcard rule should not bypass multiline risky markers.",
                }
            ],
        }
        multiline_risky = run_gate(root, wildcard_only)
        assert multiline_risky.returncode != 0, multiline_risky
        assert "unreviewed try?" in multiline_risky.stderr, multiline_risky.stderr

        source.write_text("struct SafeValue: Sendable {}\n", encoding="utf-8")
        rss_source = root / "Sources" / "PersonalSitePublisherMac" / "Support" / "RSSInspectorContent.swift"
        rss_source.parent.mkdir(parents=True)
        rss_source.write_text(
            "func projectLinks() {\n"
            "  let linkXPath = \"//a[@href]\"\n"
            "  let nodes = try? document.nodes(forXPath: linkXPath)\n"
            "  _ = nodes\n"
            "}\n",
            encoding="utf-8",
        )
        rss_exception = {
            "schemaVersion": 1,
            "uncheckedSendable": [],
            "forcedOperations": [],
            "optionalOperations": [
                {
                    "file": "Sources/PersonalSitePublisherMac/Support/RSSInspectorContent.swift",
                    "category": "parsing",
                    "contains": "let nodes = try? document.nodes(forXPath: linkXPath)",
                    "rationale": "The bounded local projection returns no links when XPath parsing fails.",
                }
            ],
            "optionalOperationRules": [],
        }
        rss_reviewed = run_gate(root, rss_exception)
        assert rss_reviewed.returncode == 0, rss_reviewed.stderr
        assert "parsing=1" in rss_reviewed.stdout, rss_reviewed.stdout

        rss_source.write_text(
            "func projectImages() {\n"
            "  let imageXPath = \"//img[@src]\"\n"
            "  let nodes = try? document.nodes(forXPath: imageXPath)\n"
            "  _ = nodes\n"
            "}\n",
            encoding="utf-8",
        )
        rss_unmatched = run_gate(root, rss_exception)
        assert rss_unmatched.returncode != 0, rss_unmatched
        assert "unreviewed try?" in rss_unmatched.stderr, rss_unmatched.stderr

        rss_source.write_text("nonisolated(unsafe) var globalState = 0\n", encoding="utf-8")
        unsafe_result = run_gate(root, empty)
        assert unsafe_result.returncode != 0, unsafe_result
        assert "unreviewed nonisolated(unsafe)" in unsafe_result.stderr, unsafe_result.stderr
        rss_source.write_text("struct SafeExtensionHelper {}\n", encoding="utf-8")

        share_source = root / "ShareExtension" / "ShareExtensionFixture.swift"
        share_source.parent.mkdir(parents=True)
        share_source.write_text("func f() { _ = try? unreviewedCall() }\n", encoding="utf-8")
        share_result = run_gate(root, empty)
        assert share_result.returncode != 0, share_result
        assert "ShareExtension/ShareExtensionFixture.swift:1" in share_result.stderr, share_result.stderr

        # Verify extended and bare regex literal masking and division preservation,
        # plus production conversion/risky-try? enforcement across extensions and Shared.
        share_source.write_text("let safe = 1\n", encoding="utf-8")
        source.write_text(
            'let extRegex = #/"try!"/#\n'
            'let doubleExt = ##/try! "#"/##\n'
            'let bareRegex = /"try!"/\n'
            'let bareForce = /try!/\n'
            'let div1 = a / b\n'
            'let div2 = a/2 + b/2\n'
            'let afterRegex = "clean"\n',
            encoding="utf-8",
        )
        assert run_gate(root, empty).returncode == 0, "regex literals and division should not trigger false positives"

        source.write_text(
            'let ratio = a / b\n'
            'let stillScanned = value as! String\n',
            encoding="utf-8",
        )
        div_result = run_gate(root, empty)
        assert div_result.returncode != 0, "division must not mask subsequent lines"
        assert "unreviewed as!" in div_result.stderr, div_result.stderr

        source.write_text("struct Safe {}\n", encoding="utf-8")
        share_source.write_text("let u = URL(string: rawValue)!\n", encoding="utf-8")
        assert "unreviewed dynamic URL!" in run_gate(root, empty).stderr
        share_source.write_text("struct Safe {}\n", encoding="utf-8")

        shortcut_source = root / "ShortcutExtension" / "ShortcutFixture.swift"
        shortcut_source.parent.mkdir(parents=True)
        shortcut_source.write_text("let r = Range(nsRange, in: text)!\n", encoding="utf-8")
        assert "unreviewed Range conversion!" in run_gate(root, empty).stderr
        shortcut_source.write_text("struct Safe {}\n", encoding="utf-8")

        shared_source = root / "Shared" / "RepoPressCoreContracts" / "swift" / "Sources" / "RepoPressCore" / "SharedFixture.swift"
        shared_source.parent.mkdir(parents=True)
        shared_source.write_text("func f() { _ = try? publisher.commit() }\n", encoding="utf-8")
        shared_wildcard = {
            "schemaVersion": 1,
            "uncheckedSendable": [],
            "forcedOperations": [],
            "optionalOperations": [],
            "optionalOperationRules": [
                {
                    "file": "Shared/*",
                    "category": "parsing",
                    "contains": "try?",
                    "rationale": "Wildcard rule should not bypass risky markers in Shared production code.",
                }
            ],
        }
        assert "unreviewed try?" in run_gate(root, shared_wildcard).stderr

    print("swift safety gate test: passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
