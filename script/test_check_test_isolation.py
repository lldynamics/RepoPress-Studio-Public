#!/usr/bin/env python3
"""Tests for the workbench test-isolation source gate."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_test_isolation import (
    credential_parameters,
    strip_swift_comments_and_strings,
    violations,
)


class TestCheckTestIsolation(unittest.TestCase):
    def test_explicit_init_and_extension_defaults(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "ShareExtension").mkdir()
            (root / "ShareExtension" / "Store.swift").write_text(
                "struct Provider { init(store: KeychainTokenStore = .init()) {} }")
            (root / "UITests").mkdir()
            (root / "UITests" / "Calls.swift").write_text(
                "let a = KeychainTokenStore.init(service: name)\n"
                "let b = WorkbenchStore .init(safeMode: true)\n"
                "let c = Provider.init()\n"
                "let d: KeychainTokenStore = .init()\n"
                "let e = KeychainTokenStore.init(inMemory: true)\n")
            found = violations(root)
            self.assertEqual(len(found), 4, found)

    def test_single_line_bare_calls_are_reported(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Tests").mkdir()
            (root / "Tests" / "Fixture.swift").write_text(
                "let store = WorkbenchStore()\nlet persistence = WorkbenchPersistence()\n"
                "let lib = KnowledgeLibraryService()\nlet files = ManagedAttachmentFileStore()\n"
                "let consent = AIDataSharingConsentStore()\nlet noPersistence = WorkbenchStore(safeMode: true)\n",
                encoding="utf-8",
            )
            found = violations(root)
            self.assertEqual(len(found), 6, found)

    def test_multiline_bare_call_is_reported(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Tests").mkdir()
            (root / "Tests" / "Fixture.swift").write_text(
                "let store = WorkbenchStore(\n  \n)\n", encoding="utf-8"
            )
            self.assertEqual(len(violations(root)), 1)

    def test_comments_and_strings_are_ignored(self) -> None:
        source = """
        // WorkbenchStore()
        /* WorkbenchPersistence() */
        let text = \"WorkbenchStore()\"
        """
        self.assertNotIn("WorkbenchStore()", strip_swift_comments_and_strings(source))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Tests").mkdir()
            (root / "Tests" / "Fixture.swift").write_text(source, encoding="utf-8")
            self.assertEqual(violations(root), [])

    def test_raw_and_multiline_literals_preserve_following_code(self) -> None:
        source = '\n'.join([
            'let raw = #"quoted "WorkbenchStore()" text"#',
            'let multi = """',
            'quoted "WorkbenchPersistence()" text',
            '"""',
            'WorkbenchStore()',
        ])
        masked = strip_swift_comments_and_strings(source)
        self.assertEqual(masked.count('WorkbenchStore()'), 1)
        self.assertNotIn('WorkbenchPersistence()', masked)
        self.assertEqual(masked.count('\n'), source.count('\n'))

    def test_executable_interpolation_is_checked(self) -> None:
        masked = strip_swift_comments_and_strings(r'let message = "value \(WorkbenchStore())"')
        self.assertIn('WorkbenchStore()', masked)

    def credential_root(self, directory: str, tests: str) -> Path:
        root = Path(directory)
        (root / "Sources").mkdir()
        (root / "Tests").mkdir()
        (root / "Sources" / "Stores.swift").write_text(
            """
            public final class WorkbenchStore {
              public init(
                persistence: WorkbenchPersistence = WorkbenchPersistence(),
                repositoryTokenStore: KeychainTokenStore = KeychainTokenStore(
                  service: KeychainCredentialServices.repository),
                // deploymentTokenStore: KeychainTokenStore = KeychainTokenStore(),
                note: String = "label: KeychainTokenStore = KeychainTokenStore()"
              ) {}
            }
            extension DeploymentStatusService {
              struct Nested {}
              func verify(profile: SiteProfile, tokenStore: KeychainTokenStore = KeychainTokenStore()) {}
            }
            func check(repositoryTokenStore: KeychainTokenStore? = nil) {}
            """,
            encoding="utf-8",
        )
        (root / "Tests" / "Fixture.swift").write_text(tests, encoding="utf-8")
        return root

    def test_credential_defaults_are_discovered_from_sources(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = self.credential_root(directory, "")
            self.assertEqual(
                credential_parameters(root),
                {"WorkbenchStore": {"repositoryTokenStore"}, ".verify": {"tokenStore"}},
            )

    def test_calls_must_name_defaulted_credential_parameters(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = self.credential_root(
                directory,
                """
                let leaked = WorkbenchStore(
                  persistence: WorkbenchPersistence(fileURL: url),
                  safeMode: makeFlag(repositoryTokenStore: tokens)
                )
                service.verify(profile: profile)
                let isolated = WorkbenchStore(
                  persistence: persistence, repositoryTokenStore: .inMemoryRepository())
                service.verify(profile: profile, tokenStore: tokens)
                """,
            )
            found = violations(root)
            self.assertEqual(len(found), 2)
            self.assertIn("Tests/Fixture.swift:2: WorkbenchStore(...)", found[0])
            self.assertIn("repositoryTokenStore", found[0])
            self.assertIn("Tests/Fixture.swift:6: verify(...)", found[1])

    def test_bare_workbench_store_is_reported_once(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = self.credential_root(directory, "let store = WorkbenchStore()\n")
            self.assertEqual(
                violations(root), ["Tests/Fixture.swift:1: bare WorkbenchStore() is not allowed"]
            )

    def test_test_keychain_stores_must_be_in_memory(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = self.credential_root(
                directory,
                """
                let real = KeychainTokenStore(service: "tests", accountPrefix: "p")
                let disabled = KeychainTokenStore(service: "tests", inMemory: false)
                let memory = KeychainTokenStore(
                  service: "tests.\\(UUID())", accountPrefix: "p", inMemory: true)
                // KeychainTokenStore(service: "comment")
                """,
            )
            found = violations(root)
            self.assertEqual(
                [entry.split(": ", 1)[0] for entry in found],
                ["Tests/Fixture.swift:2", "Tests/Fixture.swift:3"],
            )
            self.assertTrue(all("inMemory: true" in entry for entry in found))

    def test_explicit_arguments_are_accepted(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Tests").mkdir()
            (root / "Tests" / "Fixture.swift").write_text(
                """
                WorkbenchStore(persistence: WorkbenchPersistence(fileURL: url))
                WorkbenchPersistence(fileURL: url)
                """,
                encoding="utf-8",
            )
            self.assertEqual(violations(root), [])


if __name__ == "__main__":
    unittest.main()
