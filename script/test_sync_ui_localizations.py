#!/usr/bin/env python3

import importlib.util
import copy
import contextlib
import io
import json
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path
import tempfile
from typing import Optional
import unittest
from unittest.mock import MagicMock, patch
from types import SimpleNamespace


MODULE_PATH = Path(__file__).with_name("sync_ui_localizations.py")
SPEC = importlib.util.spec_from_file_location("sync_ui_localizations", MODULE_PATH)
assert SPEC is not None and SPEC.loader is not None
SYNC = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SYNC)


class CoreStringsDuplicateKeyTests(unittest.TestCase):
    def test_duplicate_keys_ignore_comments_and_values(self) -> None:
        source = '\n'.join([
            '/* "key" = "comment"; */',
            '"key" = "first";',
            '"other" = "key";',
            '// "other" = "comment";',
            '"key" = "second";',
        ])
        self.assertEqual(SYNC.duplicate_strings_keys(source), ["key"])

    def test_layout_whitespace_is_not_merged(self) -> None:
        self.assertEqual(SYNC.duplicate_strings_keys('"key" = "a"; " key" = "b";'), [])

    def test_duplicate_resource_fails_before_plutil_can_silently_override(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Localizable.strings"
            path.write_text('"key" = "first"; "key" = "second";', encoding="utf-8")
            with patch.object(SYNC.subprocess, "run") as run:
                with self.assertRaisesRegex(RuntimeError, "duplicate localization keys"):
                    SYNC.load_strings_file(path)
                run.assert_not_called()


class SwiftLocalizationExtractionTests(unittest.TestCase):
    def test_app_core_l10n_literals_join_core_resource_scope(self) -> None:
        previous_source_root = SYNC.SOURCE_ROOT
        previous_core_roots = SYNC.PUBLISHING_CORE_SOURCE_ROOTS
        with tempfile.TemporaryDirectory() as directory:
            app_root = Path(directory) / "App"
            core_root = Path(directory) / "Core"
            app_root.mkdir()
            core_root.mkdir()
            (app_root / "View.swift").write_text(
                'let label = CoreL10n.text("本次探测")', encoding="utf-8"
            )
            SYNC.SOURCE_ROOT = app_root
            SYNC.PUBLISHING_CORE_SOURCE_ROOTS = (core_root,)
            try:
                keys = SYNC.extract_core_localization_keys()
            finally:
                SYNC.SOURCE_ROOT = previous_source_root
                SYNC.PUBLISHING_CORE_SOURCE_ROOTS = previous_core_roots
        self.assertIn("本次探测", keys)

    def test_dynamic_literals_follow_leaf_module_moves_and_still_reject_removed_keys(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "App"
            workbench = root / "PublishingWorkbenchCore"
            leaf = root / "PublishingGitCore"
            for path in (app, workbench, leaf):
                path.mkdir()
            (app / "View.swift").write_text('let label = "App title"', encoding="utf-8")
            source = leaf / "Progress.swift"
            source.write_text('let label = CoreL10n.text("Leaf progress")', encoding="utf-8")
            (root / "Outside.swift").write_text('let label = "Outside title"', encoding="utf-8")
            groups = {"runtime": set(), "sourceLiterals": {"Leaf progress"}}
            with patch.multiple(
                SYNC, SOURCE_ROOT=app, CORE_SOURCE_ROOT=workbench,
                PUBLISHING_CORE_SOURCE_ROOTS=(workbench, leaf),
            ):
                literals = SYNC.extract_normalized_source_literals()
                self.assertIn("App title", literals)
                self.assertNotIn("Outside title", literals)
                self.assertEqual(SYNC.validate_dynamic_key_allowlist(groups, set(), literals), [])
                source.write_text("// The label has been removed.", encoding="utf-8")
                self.assertEqual(
                    SYNC.validate_dynamic_key_allowlist(
                        groups, set(), SYNC.extract_normalized_source_literals()),
                    ["Leaf progress: dynamic source literal no longer exists in Swift sources"],
                )

    def test_workspace_areas_do_not_become_atomic_section_keys(self) -> None:
        source = '''public enum WorkspaceSection {
  case writing
  var page: String { "workspace.writing.page" }
}
public enum WorkspaceArea {
  case writing
  case resources
  case site
}
public enum WorkspaceCenterSurface {
  case inspector
}
'''
        previous = SYNC.WORKSPACE_MODELS_PATH
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "WorkspaceModels.swift"
            path.write_text(source, encoding="utf-8")
            SYNC.WORKSPACE_MODELS_PATH = path
            try:
                keys = SYNC.extract_workspace_navigation_keys()
            finally:
                SYNC.WORKSPACE_MODELS_PATH = previous
        self.assertIn("workspace.writing.detail", keys)
        self.assertIn("workspace.writing.page", keys)
        self.assertIn("workspace.area.resources", keys)
        self.assertIn("workspace.area.site", keys)
        self.assertNotIn("workspace.resources", keys)
        self.assertNotIn("workspace.inspector", keys)

    def extracted_literal(self, source: str) -> Optional[str]:
        match = SYNC.LITERAL_LOCALIZATION_CALL_PREFIX_PATTERN.search(source)
        if match is None:
            return None
        raw_value = SYNC.swift_string_literal_content(source, match.end() - 1)
        return SYNC.normalized_swiftui_literal(raw_value)

    def test_balances_nested_function_calls(self) -> None:
        value = r"移除上下文 \(contextReferenceLabel(reference))"
        self.assertEqual(SYNC.normalized_swiftui_literal(value), "移除上下文 %@")

    def test_balances_string_literal_inside_interpolation(self) -> None:
        source = r'.accessibilityValue("引用片段：\(locator ?? "正文片段")。")'
        match = SYNC.LITERAL_LOCALIZATION_CALL_PREFIX_PATTERN.search(source)
        self.assertIsNotNone(match)
        raw_value = SYNC.swift_string_literal_content(source, match.end() - 1)
        self.assertEqual(
            SYNC.normalized_swiftui_literal(raw_value),
            "引用片段：%@。",
        )

    def test_int_interpolation_uses_integer_placeholder(self) -> None:
        value = r"\(Int(progress * 100))%"
        self.assertEqual(SYNC.normalized_swiftui_literal(value), "%lld%")

    def test_help_literal_is_in_offline_extraction_scope(self) -> None:
        source = '.help("Open details")'
        match = SYNC.LITERAL_LOCALIZATION_CALL_PREFIX_PATTERN.search(source)
        self.assertIsNotNone(match)
        raw_value = SYNC.swift_string_literal_content(source, match.end() - 1)
        self.assertEqual(SYNC.normalized_swiftui_literal(raw_value), "Open details")

    def test_help_interpolation_uses_balanced_extraction(self) -> None:
        source = r'.help("打开 \(label(item))")'
        match = SYNC.LITERAL_LOCALIZATION_CALL_PREFIX_PATTERN.search(source)
        self.assertIsNotNone(match)
        raw_value = SYNC.swift_string_literal_content(source, match.end() - 1)
        self.assertEqual(SYNC.normalized_swiftui_literal(raw_value), "打开 %@")

    def test_empty_swiftui_literals_are_not_catalog_keys(self) -> None:
        self.assertEqual(SYNC.normalized_swiftui_literal(""), "")

    def test_common_swiftui_first_argument_literals_are_extracted(self) -> None:
        calls = (
            'Text("Text title")',
            'Label("Label title", systemImage: "doc")',
            'Button("Button title") {}',
            'Toggle("Toggle title", isOn: $isOn)',
            'Picker("Picker title", selection: $selection) {}',
            'Section("Section title") {}',
            'Menu("Menu title") {}',
            'GroupBox("Group title") {}',
            'LabeledContent("Labeled content title", value: "Value")',
            'TextField("Text field title", text: $text)',
            'SecureField("Secure field title", text: $secret)',
        )
        for call in calls:
            with self.subTest(call=call):
                self.assertIsNotNone(self.extracted_literal(call))

    def test_common_title_modifiers_are_extracted(self) -> None:
        calls = (
            '.navigationTitle("Navigation title")',
            '.help("Help title")',
            '.alert("Alert title", isPresented: $isPresented) {}',
            '.confirmationDialog("Dialog title", isPresented: $isPresented) {}',
            '.accessibilityLabel("Accessibility label")',
            '.accessibilityHint("Accessibility hint")',
            '.accessibilityValue("Accessibility value")',
        )
        for call in calls:
            with self.subTest(call=call):
                self.assertIsNotNone(self.extracted_literal(call))

    def test_text_verbatim_is_not_extracted(self) -> None:
        self.assertIsNone(self.extracted_literal('Text(verbatim: "Do not localize")'))

    def test_validation_rejects_cjk_in_any_english_ui_value(self) -> None:
        catalog = {
            "strings": {
                "ordinary.key": SYNC.catalog_entry("中文", "English 中文"),
            }
        }
        self.assertIn(
            "ordinary.key: English value contains CJK text",
            SYNC.validate(catalog, {"ordinary.key": "ordinary.key"}, set()),
        )

    def test_unregistered_cjk_gate_reports_absent_ui_key(self) -> None:
        catalog = {"strings": {}}
        extracted = {
            "设置…": "设置…",
            "English only": "English only",
        }
        self.assertEqual(
            SYNC.unregistered_cjk_ui_keys(catalog, extracted),
            ["设置…"],
        )

    def test_unregistered_cjk_gate_accepts_registered_ui_key(self) -> None:
        catalog = {
            "strings": {
                "已返回文章：%@": SYNC.catalog_entry(
                    "已返回文章：%@",
                    "Returned to article: %@",
                )
            }
        }
        self.assertEqual(
            SYNC.unregistered_cjk_ui_keys(
                catalog,
                {"已返回文章：%@": "已返回文章：%@"},
            ),
            [],
        )

    def test_compiler_export_uses_native_driver_with_isolated_output(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_root = root / "Sources" / "PersonalSitePublisherMac"
            source_root.mkdir(parents=True)
            source = source_root / "View.swift"
            source.write_text('Text("测试")', encoding="utf-8")
            commands = []

            def compile_fixture(command, **kwargs):
                commands.append(command)
                output = Path(command[-1])
                output.mkdir(parents=True)
                (output / "View.stringsdata").write_text(json.dumps({
                    "source": str(source), "tables": {"Localizable": [{"key": "测试"}]},
                }), encoding="utf-8")
                return SimpleNamespace(returncode=0, stdout="", stderr="")

            with patch.object(SYNC, "ROOT", root), patch.object(SYNC, "SOURCE_ROOT", source_root), \
                    patch.object(SYNC.subprocess, "run", side_effect=compile_fixture), \
                    patch.dict(SYNC.os.environ, {"SWIFT_BUILD_JOBS": "1"}):
                self.assertEqual(SYNC.extract_compiler_localizations(), {"测试": "测试"})
            self.assertEqual(commands[0][2:4], ["--build-system", "native"])
            self.assertNotIn("--disable-sandbox", commands[0])
            for flag in ("--disable-automatic-resolution", "--skip-update", "--disable-keychain", "--disable-netrc"):
                self.assertIn(flag, commands[0])
            self.assertEqual(commands[0][commands[0].index("--jobs") + 1], "1")
            self.assertIn("-emit-localized-strings-path", commands[0])
            self.assertTrue(Path(commands[0][-1]).is_relative_to(root / ".build" / "tmp"))

    def test_compiler_export_rejects_invalid_job_limit(self) -> None:
        for value in ("0", "-1", "abc", ""):
            with self.subTest(value=value), patch.dict(SYNC.os.environ, {"SWIFT_BUILD_JOBS": value}), \
                    patch.object(SYNC.subprocess, "run") as run:
                with self.assertRaisesRegex(ValueError, "positive integer"):
                    SYNC.extract_compiler_localizations()
                run.assert_not_called()

    def test_compiler_failure_keeps_early_errors_and_complete_log(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stdout = "View.swift:12: error: missing member\n" + "compiled file\n" * 80
            stderr = "fetching dependency\n" * 80
            result = SimpleNamespace(returncode=1, stdout=stdout, stderr=stderr)
            with patch.object(SYNC, "ROOT", root), \
                    patch.object(SYNC.subprocess, "run", return_value=result):
                with self.assertRaisesRegex(RuntimeError, "error: missing member"):
                    SYNC.extract_compiler_localizations()
            log = root / ".build/tmp/ui-localization-compiler-cache/last-build-failure.log"
            self.assertEqual(log.read_text(encoding="utf-8"), stdout + "\n" + stderr)

    def test_compiler_export_preserves_integer_placeholder_type(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_root = root / "App"
            source_root.mkdir()
            source = source_root / "Status.swift"
            source.write_text(r'Text("已完成 \(3) 项")', encoding="utf-8")
            export_root = root / "export"
            export_root.mkdir()
            (export_root / "Status.stringsdata").write_text(
                json.dumps({
                    "source": str(source),
                    "tables": {"Localizable": [
                        {"key": "已完成 %lld 项"}, {"key": ""},
                    ]},
                    "version": 1,
                }),
                encoding="utf-8",
            )

            extracted = SYNC.parse_compiler_localizations(export_root, source_root)

        self.assertEqual(extracted, {"已完成 %lld 项": "已完成 %lld 项"})
        catalog = {
            "strings": {
                "已完成 %lld 项": SYNC.catalog_entry("已完成 %@ 项", "Completed %@ items")
            }
        }
        self.assertIn(
            "已完成 %lld 项: en placeholders differ",
            SYNC.validate(catalog, extracted, set()),
        )
        legacy_catalog = {
            "strings": {
                "已完成 %@ 项": SYNC.catalog_entry("已完成 %@ 项", "Completed %@ items")
            }
        }
        self.assertIn(
            "已完成 %lld 项: missing zh-Hans/en value",
            SYNC.validate(legacy_catalog, extracted, set()),
        )

    def test_compiler_export_rejects_missing_source_output(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_root = root / "App"
            source_root.mkdir()
            (source_root / "First.swift").write_text("", encoding="utf-8")
            (source_root / "Second.swift").write_text("", encoding="utf-8")
            export_root = root / "export"
            export_root.mkdir()
            (export_root / "First.stringsdata").write_text(
                json.dumps({
                    "source": str(source_root / "First.swift"),
                    "tables": {"Localizable": []},
                    "version": 1,
                }),
                encoding="utf-8",
            )

            with self.assertRaisesRegex(RuntimeError, "missing 1 app source"):
                SYNC.parse_compiler_localizations(export_root, source_root)

    def test_validation_rejects_literal_swift_expression_in_ui_copy(self) -> None:
        key = "定位到标题：(item.title)"
        catalog = {"strings": {key: SYNC.catalog_entry(key, "Locate heading")}}
        self.assertIn(
            f"{key}: looks like an unescaped Swift interpolation",
            SYNC.validate(catalog, {key: key}, set()),
        )

    def test_validation_accepts_normalized_swift_interpolation(self) -> None:
        key = "定位到标题：%@"
        catalog = {
            "strings": {
                key: SYNC.catalog_entry(key, "Jump to Heading: %@"),
            }
        }
        self.assertEqual(SYNC.validate(catalog, {key: key}, set()), [])

    def test_validation_requires_english_plural_variations_for_count_nouns(self) -> None:
        key = "%lld 篇文章"
        catalog = {"strings": {key: SYNC.catalog_entry(key, "%lld articles")}}
        self.assertIn(
            f"{key}: en count noun requires one/other plural variations",
            SYNC.validate(catalog, {key: key}, set()),
        )

    def test_validation_accepts_reviewed_english_plural_variations(self) -> None:
        key = "%lld 篇文章"
        catalog = {
            "strings": {
                key: SYNC.catalog_entry(
                    key,
                    {"one": "%lld article", "other": "%lld articles"},
                )
            }
        }
        self.assertEqual(SYNC.validate(catalog, {key: key}, set()), [])

    def test_validation_accepts_explicit_plural_substitution_for_multiple_counts(self) -> None:
        key = "%lld 篇文章，%lld 处引用"
        catalog = {
            "strings": {
                key: {
                    "localizations": {
                        "zh-Hans": {
                            "stringUnit": {"state": "translated", "value": key}
                        },
                        "en": {
                            "stringUnit": {
                                "state": "translated",
                                "value": "%#@articles@, %lld references",
                            },
                            "substitutions": {
                                "articles": {
                                    "argNum": 1,
                                    "formatSpecifier": "lld",
                                    "variations": {
                                        "plural": {
                                            "one": {
                                                "stringUnit": {
                                                    "state": "translated",
                                                    "value": "%arg article",
                                                }
                                            },
                                            "other": {
                                                "stringUnit": {
                                                    "state": "translated",
                                                    "value": "%arg articles",
                                                }
                                            },
                                        }
                                    },
                                }
                            },
                        },
                    }
                }
            }
        }
        self.assertEqual(
            SYNC.localized_value(catalog["strings"][key], "en"),
            "%lld articles, %lld references",
        )
        self.assertEqual(SYNC.validate(catalog, {key: key}, set()), [])

    def test_validation_rejects_literal_specifier_in_plural_substitution(self) -> None:
        # A literal %lld inside a substitution renders "(null)" at runtime.
        key = "%lld / %lld 篇"
        entry = {
            "localizations": {
                "zh-Hans": {"stringUnit": {"state": "translated", "value": key}},
                "en": {
                    "stringUnit": {"state": "translated", "value": "%lld / %#@article@"},
                    "substitutions": {
                        "article": {
                            "argNum": 2,
                            "formatSpecifier": "%lld",
                            "variations": {"plural": {
                                "one": {"stringUnit": {"state": "translated", "value": "%lld article"}},
                                "other": {"stringUnit": {"state": "translated", "value": "%lld articles"}},
                            }},
                        }
                    },
                },
            }
        }
        failures = SYNC.validate({"strings": {key: entry}}, {key: key}, set())
        self.assertTrue(any("formatSpecifier must omit %" in failure for failure in failures))
        self.assertTrue(any("must use %arg" in failure for failure in failures))

        SYNC.normalize_plural_substitutions(entry)
        self.assertEqual(SYNC.plural_substitution_format_errors(entry, "en"), [])
        self.assertEqual(
            SYNC.localized_effective_plural_values(entry, "en"),
            {"one": "%lld / %lld article", "other": "%lld / %lld articles"},
        )

    def test_synchronize_writes_reviewed_english_plural_variations(self) -> None:
        key = "%lld 篇文章"
        original_loader = SYNC.load_reviewed_translations
        try:
            SYNC.load_reviewed_translations = lambda: {
                key: {
                    "zh-Hans": key,
                    "en": {"one": "%lld article", "other": "%lld articles"},
                }
            }
            synchronized = SYNC.synchronize({"strings": {}}, {key: key})
        finally:
            SYNC.load_reviewed_translations = original_loader

        self.assertEqual(
            SYNC.localized_plural_values(synchronized["strings"][key], "en"),
            {"one": "%lld article", "other": "%lld articles"},
        )

    def test_synchronize_updates_existing_valid_value_from_master(self) -> None:
        key = "Mark as Handled"
        original_loader = SYNC.load_reviewed_translations
        try:
            SYNC.load_reviewed_translations = lambda: {key: "已处理"}
            catalog = {
                "strings": {
                    key: SYNC.catalog_entry("旧译文", "Record Processing")
                }
            }
            synchronized = SYNC.synchronize(catalog, {key: key})
        finally:
            SYNC.load_reviewed_translations = original_loader
        entry = synchronized["strings"][key]
        self.assertEqual(SYNC.localized_value(entry, "zh-Hans"), "已处理")
        self.assertEqual(SYNC.localized_value(entry, "en"), key)

    def test_check_reports_master_drift_while_ignoring_position_numbers(self) -> None:
        key = "定位到标题：%@"
        translations = {key: {"zh-Hans": key, "en": "Jump to Heading: %@"}}
        catalog = {
            "strings": {
                key: {
                    "localizations": {
                        "zh-Hans": {"stringUnit": {"state": "translated", "value": key}},
                        "en": {"stringUnit": {"state": "translated", "value": "Jump to Heading: %1$@"}},
                    }
                }
            }
        }
        self.assertEqual(
            SYNC.reviewed_translation_drift(catalog, {key: key}, translations), []
        )
        catalog["strings"][key]["localizations"]["en"]["stringUnit"]["value"] = "Other"
        self.assertEqual(
            SYNC.reviewed_translation_drift(catalog, {key: key}, translations),
            [f"{key}: en differs from reviewed translation"],
        )

    def test_synchronize_preserves_plural_substitution_metadata(self) -> None:
        key = "%lld 篇文章，%lld 处引用"
        original_loader = SYNC.load_reviewed_translations
        try:
            SYNC.load_reviewed_translations = lambda: {
                key: {"zh-Hans": key, "en": {"one": "%lld article, %lld reference", "other": "%lld articles, %lld references"}}
            }
            entry = {
                "comment": "keep this comment",
                "localizations": {
                    "zh-Hans": {"stringUnit": {"state": "translated", "value": key}},
                    "en": {
                        "stringUnit": {"state": "translated", "value": "%#@articles@, %#@references@"},
                        "substitutions": {
                            "articles": {
                                "argNum": 1,
                                "formatSpecifier": "%lld",
                                "variations": {"plural": {
                                    "one": {"stringUnit": {"state": "translated", "value": "old one"}},
                                    "other": {"stringUnit": {"state": "translated", "value": "old other"}},
                                }},
                            }
                            ,
                            "references": {
                                "argNum": 2,
                                "formatSpecifier": "%lld",
                                "variations": {"plural": {
                                    "one": {"stringUnit": {"state": "translated", "value": "old reference"}},
                                    "other": {"stringUnit": {"state": "translated", "value": "old references"}},
                                }},
                            }
                        },
                    },
                },
            }
            synchronized = SYNC.synchronize({"strings": {key: entry}}, {key: key})
        finally:
            SYNC.load_reviewed_translations = original_loader
        result = synchronized["strings"][key]
        self.assertEqual(result["comment"], "keep this comment")
        self.assertIn("substitutions", result["localizations"]["en"])
        self.assertEqual(
            SYNC.localized_plural_substitutions(result, "en")["articles"],
            {"one": "%lld article", "other": "%lld articles"},
        )
        articles = result["localizations"]["en"]["substitutions"]["articles"]
        self.assertEqual(articles["formatSpecifier"], "lld")
        self.assertEqual(
            articles["variations"]["plural"]["one"]["stringUnit"]["value"], "%arg article"
        )
        self.assertEqual(SYNC.plural_substitution_format_errors(result, "en"), [])

    def test_unmanaged_existing_translation_remains_compatible(self) -> None:
        key = "Unmanaged English key"
        catalog = {"strings": {key: SYNC.catalog_entry("自定义", "保留")}}
        original_loader = SYNC.load_reviewed_translations
        try:
            SYNC.load_reviewed_translations = lambda: {}
            synchronized = SYNC.synchronize(catalog, {key: key})
        finally:
            SYNC.load_reviewed_translations = original_loader
        self.assertEqual(SYNC.localized_value(synchronized["strings"][key], "en"), "保留")

    def test_validation_allows_parenthesized_product_acronyms(self) -> None:
        keys = [
            "API Key 使用 macOS 系统 Keychain (AES-256) 本地安全加密保存",
            "如何创建 GitHub 个人访问令牌 (PAT)？",
        ]
        catalog = {
            "strings": {
                key: SYNC.catalog_entry(key, "English")
                for key in keys
            }
        }
        self.assertEqual(
            SYNC.validate(catalog, {key: key for key in keys}, set()),
            [],
        )

    def test_reviewed_translation_loader_rejects_duplicate_json_keys(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "translations.json"
            path.write_text(
                '{"重复": "First", "重复": "Second"}',
                encoding="utf-8",
            )
            with self.assertRaisesRegex(RuntimeError, "duplicate JSON key"):
                SYNC.load_reviewed_translation_file(path)

    def test_translation_fragment_merge_archives_sources(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            master = root / "ui_localization_translations.json"
            fragment_a = root / "ui_feature_a_translations.json"
            fragment_b = root / "ui_feature_b_translations.json"
            archive = root / "archive"
            master.write_text('{"保留": "Keep"}', encoding="utf-8")
            fragment_a.write_text('{"新增 A": "New A"}', encoding="utf-8")
            fragment_b.write_text(
                '{"display.example": {"en": "Example", "zh-Hans": "示例"}}',
                encoding="utf-8",
            )

            fragment_count, entry_count = SYNC.merge_reviewed_translation_fragments(
                master_path=master,
                fragment_paths=(fragment_a, fragment_b),
                archive_directory=archive,
            )

            self.assertEqual((fragment_count, entry_count), (2, 3))
            self.assertEqual(
                json.loads(master.read_text(encoding="utf-8")),
                {
                    "保留": "Keep",
                    "新增 A": "New A",
                    "display.example": {"en": "Example", "zh-Hans": "示例"},
                },
            )
            self.assertFalse(fragment_a.exists())
            self.assertFalse(fragment_b.exists())
            self.assertTrue((archive / fragment_a.name).exists())
            self.assertTrue((archive / fragment_b.name).exists())

    def test_translation_fragment_merge_rejects_conflicts_before_writing(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            master = root / "ui_localization_translations.json"
            fragment = root / "ui_conflict_translations.json"
            archive = root / "archive"
            master.write_text('{"相同键": "First"}', encoding="utf-8")
            fragment.write_text('{"相同键": "Second"}', encoding="utf-8")

            with self.assertRaisesRegex(RuntimeError, "duplicate reviewed translation key"):
                SYNC.merge_reviewed_translation_fragments(
                    master_path=master,
                    fragment_paths=(fragment,),
                    archive_directory=archive,
                )

            self.assertEqual(
                json.loads(master.read_text(encoding="utf-8")),
                {"相同键": "First"},
            )
            self.assertTrue(fragment.exists())
            self.assertFalse(archive.exists())

    def test_translation_merge_retry_keeps_new_entries_after_identical_duplicates(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            master = root / "master.json"
            fragment = root / "fragment.json"
            master.write_text('{"已归并": "Merged"}', encoding="utf-8")
            fragment.write_text(
                '{"已归并": "Merged", "尚未归并": "Pending"}',
                encoding="utf-8",
            )

            merged = SYNC.merge_reviewed_translation_entries(
                (master, fragment),
                allow_identical_duplicates=True,
            )

            self.assertEqual(
                merged,
                {"已归并": "Merged", "尚未归并": "Pending"},
            )

    def test_dynamic_allowlist_rejects_duplicate_key_across_groups(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "dynamic.json"
            path.write_text(
                '{"runtime": ["app.name"], "sourceLiterals": ["app.name"]}',
                encoding="utf-8",
            )
            with self.assertRaisesRegex(RuntimeError, "duplicate dynamic localization key"):
                SYNC.load_dynamic_key_allowlist(path)

    def test_dynamic_allowlist_requires_source_backed_key_to_remain_live(self) -> None:
        failures = SYNC.validate_dynamic_key_allowlist(
            {"runtime": {"app.name"}, "sourceLiterals": {"Removed title"}},
            set(),
            {"Current title"},
        )
        self.assertEqual(
            failures,
            ["Removed title: dynamic source literal no longer exists in Swift sources"],
        )

    def test_dynamic_allowlist_rejects_key_now_covered_by_static_extraction(self) -> None:
        failures = SYNC.validate_dynamic_key_allowlist(
            {"runtime": set(), "sourceLiterals": {"Dynamic title"}},
            {"Dynamic title"},
            {"Dynamic title"},
        )
        self.assertEqual(
            failures,
            ["Dynamic title: dynamic allowlist entry is now statically extracted"],
        )

    def test_stale_entries_are_reported_and_pruned_without_touching_managed_keys(self) -> None:
        catalog = {
            "strings": {
                "managed": SYNC.catalog_entry("保留", "Keep"),
                "stale": SYNC.catalog_entry("移除", "Remove"),
            }
        }
        self.assertEqual(SYNC.stale_catalog_keys(catalog, {"managed"}), ["stale"])
        self.assertEqual(SYNC.prune_catalog(catalog, {"managed"}), ["stale"])
        self.assertEqual(set(catalog["strings"]), {"managed"})
        self.assertEqual(
            SYNC.stale_reviewed_translation_keys(
                {"managed": "Keep", "stale": "Remove"},
                {"managed"},
            ),
            ["stale"],
        )

    def test_positional_placeholders_match_source_types(self) -> None:
        self.assertEqual(
            SYNC.placeholders("%2$@ then %1$lld"),
            ["%@", "%lld"],
        )

    def test_reviewed_pruning_preserves_core_only_translations(self) -> None:
        original_paths = SYNC.TRANSLATION_PATHS
        with tempfile.TemporaryDirectory() as directory:
            master = Path(directory) / "translations.json"
            entries = {"app": "App", "core": "Core", "obsolete": "Old"}
            master.write_text(json.dumps(entries), encoding="utf-8")
            try:
                SYNC.TRANSLATION_PATHS = (master,)
                retained, removed = SYNC.pruned_reviewed_translation_files({"app"}, {"core"})
            finally:
                SYNC.TRANSLATION_PATHS = original_paths
            self.assertEqual(retained[master], {"app": "App", "core": "Core"})
            self.assertEqual(removed[master], ["obsolete"])
            self.assertEqual(json.loads(master.read_text()), entries)

    def test_translation_comparison_preserves_explicit_argument_identity(self) -> None:
        self.assertNotEqual(
            SYNC.canonical_translation_value("%2$@ then %1$@"),
            SYNC.canonical_translation_value("%1$@ then %2$@"),
        )
        self.assertEqual(
            SYNC.canonical_translation_value("%@ then %@"),
            SYNC.canonical_translation_value("%1$@ then %2$@"),
        )

    def test_format_only_percent_lld_key_is_not_treated_as_translatable_text(self) -> None:
        self.assertIsNone(
            SYNC.reviewed_translation_expectation("%lld", "%lld", "translated")
        )

    def test_synchronize_repairs_missing_plural_category_and_stale_state(self) -> None:
        key = "%lld 篇文章"
        original_loader = SYNC.load_reviewed_translations
        try:
            SYNC.load_reviewed_translations = lambda: {
                key: {"zh-Hans": key, "en": {"one": "%lld article", "other": "%lld articles"}}
            }
            catalog = {
                "strings": {
                    key: {
                        "localizations": {
                            "zh-Hans": {"stringUnit": {"state": "needs-review", "value": "旧"}},
                            "en": {"variations": {"plural": {
                                "other": {"stringUnit": {"state": "needs-review", "value": "old"}}
                            }}},
                        }
                    }
                }
            }
            result = SYNC.synchronize(catalog, {key: key})["strings"][key]
        finally:
            SYNC.load_reviewed_translations = original_loader
        self.assertEqual(SYNC.localized_value(result, "zh-Hans"), key)
        self.assertEqual(SYNC.localized_state(result, "zh-Hans"), "translated")
        self.assertEqual(
            SYNC.localized_plural_values(result, "en"),
            {"one": "%lld article", "other": "%lld articles"},
        )
        self.assertEqual(SYNC.localized_plural_states(result, "en"), {"one": "translated", "other": "translated"})

    def test_synchronize_rejects_unmatched_plural_substitution_template(self) -> None:
        key = "%lld 篇文章"
        original_loader = SYNC.load_reviewed_translations
        try:
            SYNC.load_reviewed_translations = lambda: {
                key: {"zh-Hans": key, "en": {"one": "%lld article", "other": "%lld articles"}}
            }
            catalog = {"strings": {key: {"localizations": {"en": {
                "stringUnit": {"state": "translated", "value": "%#@count@ suffix"},
                "substitutions": {"count": {"variations": {"plural": {
                    "other": {"stringUnit": {"state": "translated", "value": "old"}}
                }}}},
            }}}}}
            with self.assertRaisesRegex(RuntimeError, "reviewed plural template mismatch"):
                SYNC.synchronize(catalog, {key: key})
        finally:
            SYNC.load_reviewed_translations = original_loader


class SandboxedLocalizationTests(unittest.TestCase):
    """Pure contract tests for the sandboxed localization workflow."""

    SOURCE = "%d 个文件将提交，并推送 %d 个已有提交到 origin/%@"
    FORMAT = "%#@files@ will be committed, and %#@commits@ will be pushed to origin/%3$@"
    REVIEWED_ZH = SOURCE

    def _structured_value(self) -> dict:
        return {
            "format": self.FORMAT,
            "substitutions": {
                "files": {
                    "argNum": 1,
                    "formatSpecifier": "d",
                    "one": "%arg file",
                    "other": "%arg files",
                },
                "commits": {
                    "argNum": 2,
                    "formatSpecifier": "d",
                    "one": "%arg existing commit",
                    "other": "%arg existing commits",
                },
            },
        }

    def _translations(self) -> dict:
        return {self.SOURCE: {"zh-Hans": self.REVIEWED_ZH, "en": self._structured_value()}}

    def _entry(self, *, files: tuple[str, str] = ("%arg file", "%arg files"),
               commits: tuple[str, str] = ("%arg existing commit", "%arg existing commits")) -> dict:
        return {
            "localizations": {
                "zh-Hans": {"stringUnit": {"state": "translated", "value": self.SOURCE}},
                "en": {
                    "stringUnit": {"state": "translated", "value": self.FORMAT},
                    "substitutions": {
                        "files": {
                            "argNum": 1,
                            "formatSpecifier": "d",
                            "variations": {"plural": {
                                "one": {"stringUnit": {"state": "translated", "value": files[0]}},
                                "other": {"stringUnit": {"state": "translated", "value": files[1]}},
                            }},
                        },
                        "commits": {
                            "argNum": 2,
                            "formatSpecifier": "d",
                            "variations": {"plural": {
                                "one": {"stringUnit": {"state": "translated", "value": commits[0]}},
                                "other": {"stringUnit": {"state": "translated", "value": commits[1]}},
                            }},
                        },
                    },
                },
            }
        }

    def test_execution_options_reject_prune_and_merge_in_sandbox(self) -> None:
        with self.assertRaises(ValueError):
            SYNC.validate_execution_options(
                sandboxed=True, keep_work_directory=None
            )
        with self.assertRaises(ValueError):
            SYNC.validate_execution_options(
                sandboxed=False, keep_work_directory=Path("/repo/.build/tmp/run")
            )
        with self.assertRaises(ValueError):
            SYNC.validate_execution_options(
                sandboxed=True,
                keep_work_directory=Path("/repo/.build/tmp/run"),
                prune_stale=True,
            )
        with self.assertRaises(ValueError):
            SYNC.validate_execution_options(
                sandboxed=True,
                keep_work_directory=Path("/repo/.build/tmp/run"),
                merge_reviewed_translations=True,
            )
        SYNC.validate_execution_options(
            sandboxed=True, keep_work_directory=Path("/repo/.build/tmp/run"),
            expected_keys=["known.key"],
        )
        with self.assertRaises(ValueError):
            SYNC.validate_execution_options(
                sandboxed=False, keep_work_directory=None, expected_keys=["known.key"]
            )
        SYNC.validate_execution_options(
            sandboxed=False, keep_work_directory=None,
            prune_stale=True, merge_reviewed_translations=True,
        )

    def test_targeted_prune_options_require_sandbox_and_distinct_nonempty_keys(self) -> None:
        SYNC.validate_execution_options(
            sandboxed=True, keep_work_directory=Path("/repo/.build/tmp/run"),
            expected_pruned_keys=["old", "another old"],
        )
        for options in (
            dict(sandboxed=False, keep_work_directory=None, expected_pruned_keys=["old"]),
            dict(sandboxed=True, keep_work_directory=Path("/repo/.build/tmp/run"),
                 expected_pruned_keys=[" "]),
            dict(sandboxed=True, keep_work_directory=Path("/repo/.build/tmp/run"),
                 expected_keys=["old"], expected_pruned_keys=["old"]),
        ):
            with self.subTest(options=options), self.assertRaises(ValueError):
                SYNC.validate_execution_options(**options)

    def test_targeted_prune_option_rejects_check_before_extraction(self) -> None:
        with patch("sys.argv", ["sync", "--sandboxed", "--keep-work-directory",
                                str(SYNC.ROOT / ".build/tmp/review"), "--check",
                                "--expected-pruned-key", "old"]), \
                patch.object(SYNC, "extract_compiler_localizations") as extract, \
                contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                SYNC.main()
        extract.assert_not_called()

    def test_retained_work_directory_accepts_only_build_tmp_descendant(self) -> None:
        root = Path("/repo")
        accepted = root / ".build" / "tmp" / "localization"
        with patch.object(SYNC, "ROOT", root):
            self.assertEqual(SYNC.validate_retained_work_directory(accepted), accepted)
            for candidate in (root, root / ".build", root / "Sources", root / ".build" / "tmp" / ".."):
                with self.subTest(candidate=candidate), self.assertRaises(ValueError):
                    SYNC.validate_retained_work_directory(candidate)

    def test_retained_work_directory_rejects_symlink_without_touching_disk(self) -> None:
        candidate = Path("/repo/.build/tmp/link")
        with patch.object(SYNC, "ROOT", Path("/repo")), \
                patch.object(Path, "is_symlink", return_value=True):
            with self.assertRaises(ValueError):
                SYNC.validate_retained_work_directory(candidate)

    def test_compiler_extraction_uses_native_sandbox_and_does_not_retry(self) -> None:
        work_directory = Path("/repo/.build/tmp/localization")
        result = SimpleNamespace(returncode=0, stdout="", stderr="")
        with patch.object(SYNC, "ROOT", Path("/repo")), \
                patch.object(SYNC, "parse_compiler_localizations", return_value={"Key": "Key"}), \
                patch.object(SYNC.subprocess, "run", return_value=result) as run, \
                patch.object(SYNC.Path, "mkdir"), patch.object(SYNC.Path, "write_text"), \
                patch.object(SYNC.Path, "is_symlink", return_value=False), \
                patch.object(SYNC.tempfile, "TemporaryDirectory") as temporary:
            temporary.return_value.__enter__.return_value = str(work_directory)
            self.assertEqual(
                SYNC.extract_compiler_localizations(work_directory=work_directory),
                {"Key": "Key"},
            )
        command = run.call_args.args[0]
        self.assertIn("--build-system", command)
        self.assertIn("native", command)
        self.assertNotIn("--disable-sandbox", command)
        run.assert_called_once()

    def test_compiler_failure_preserves_log_and_does_not_retry(self) -> None:
        work_directory = Path("/repo/.build/tmp/localization")
        result = SimpleNamespace(returncode=1, stdout="compiler error", stderr="details")
        with patch.object(SYNC, "ROOT", Path("/repo")), \
                patch.object(SYNC.subprocess, "run", return_value=result) as run, \
                patch.object(SYNC.Path, "mkdir"), patch.object(SYNC.Path, "is_symlink", return_value=False), \
                patch.object(SYNC.Path, "write_text") as write_text, \
                patch.object(SYNC.tempfile, "TemporaryDirectory") as temporary:
            temporary.return_value.__enter__.return_value = str(work_directory)
            with self.assertRaises(RuntimeError):
                SYNC.extract_compiler_localizations(work_directory=work_directory)
        run.assert_called_once()
        self.assertTrue(any("compiler error" in call.args[0] for call in write_text.call_args_list))

    def test_retained_command_failure_records_logs_once_without_retry(self) -> None:
        directory = Path("/repo/.build/tmp/run")
        with patch.object(SYNC.Path, "write_text"), \
                patch.object(SYNC.subprocess, "run", side_effect=OSError("launch failed")) as run:
            with self.assertRaisesRegex(RuntimeError, "could not start"):
                SYNC.run_retained_command(["tool", "--check"], directory, "probe")
        run.assert_called_once()

    def test_retained_catalog_changes_reports_expected_string_change(self) -> None:
        before = {"sourceLanguage": "zh-Hans", "strings": {"known": {"value": "old"}}}
        after = copy.deepcopy(before)
        after["strings"]["known"]["value"] = "new"
        self.assertEqual(
            SYNC.retained_catalog_changes(before, after, {"known"}), ["known"]
        )

    def test_retained_catalog_changes_rejects_metadata_and_unexpected_key_drift(self) -> None:
        before = {"sourceLanguage": "zh-Hans", "strings": {"known": {"value": "old"}}}
        metadata = copy.deepcopy(before)
        metadata["sourceLanguage"] = "en"
        with self.assertRaises(RuntimeError):
            SYNC.retained_catalog_changes(before, metadata, {"known"})
        unexpected = copy.deepcopy(before)
        unexpected["strings"]["other"] = {"value": "new"}
        with self.assertRaises(RuntimeError):
            SYNC.retained_catalog_changes(before, unexpected, {"known"})
        null_entry = {"strings": {"unlisted": None}}
        with self.assertRaises(RuntimeError):
            SYNC.retained_catalog_changes(null_entry, {"strings": {}}, {"known"})

    def test_retained_catalog_set_allows_expected_app_key_change(self) -> None:
        before = {
            "app": {"strings": {"known": {"value": "old"}}},
            "shortcut-Localizable": {"strings": {}},
        }
        after = copy.deepcopy(before)
        after["app"]["strings"]["known"]["value"] = "new"
        SYNC.validate_retained_catalog_set(before, after, {"known"})

    def test_retained_catalog_set_rejects_shortcut_key_even_if_expected_for_app(self) -> None:
        before = {
            "app": {"strings": {}},
            "shortcut-Localizable": {"strings": {"known": {"value": "old"}}},
        }
        after = copy.deepcopy(before)
        after["shortcut-Localizable"]["strings"]["known"]["value"] = "new"
        with self.assertRaises(RuntimeError):
            SYNC.validate_retained_catalog_set(before, after, {"known"})

    def test_retained_catalog_set_rejects_catalog_tag_addition_or_removal(self) -> None:
        before = {"app": {"strings": {}}}
        with self.assertRaises(RuntimeError):
            SYNC.validate_retained_catalog_set(
                before, {"app": {"strings": {}}, "shortcut": {"strings": {}}}, set()
            )
        with self.assertRaises(RuntimeError):
            SYNC.validate_retained_catalog_set({}, before, set())

    def test_targeted_prune_preserves_unlisted_entries_and_input_objects(self) -> None:
        app = {"sourceLanguage": "zh-Hans", "strings": {
            "old": {"value": "old"}, "other stale": {"value": "keep"}}}
        master = {"old": "Old", "other stale": "Keep", "core": "Core"}
        app_before = copy.deepcopy(app)
        master_before = copy.deepcopy(master)
        after, translations = SYNC.targeted_retained_prune(app, master, {"old"}, {"core"})
        self.assertEqual(after["strings"], {"other stale": {"value": "keep"}})
        self.assertEqual(translations, {"other stale": "Keep", "core": "Core"})
        self.assertEqual(app, app_before)
        self.assertEqual(master, master_before)
        before_set = {"app": app, "shortcut-Localizable": {"strings": {"other stale": {}}}}
        after_set = dict(before_set, app=after)
        SYNC.validate_retained_pruning(before_set, after_set, master, translations,
                                       set(), {"old"}, {"core"})
        with_addition = copy.deepcopy(after_set)
        with_addition["app"]["strings"]["new"] = {"value": "New"}
        SYNC.validate_retained_pruning(before_set, with_addition, master, translations,
                                       {"new"}, {"old"}, {"core", "new"})

    def test_targeted_prune_rejects_used_or_unknown_targets_without_mutation(self) -> None:
        app = {"strings": {"old": {}}}
        master = {"old": "Old"}
        for targets, referenced in (({"old"}, {"old"}), ({"missing"}, set())):
            with self.subTest(targets=targets), self.assertRaises(RuntimeError):
                SYNC.targeted_retained_prune(app, master, targets, referenced)
            self.assertEqual(app, {"strings": {"old": {}}})
            self.assertEqual(master, {"old": "Old"})

    def test_targeted_prune_rejects_unlisted_master_or_catalog_changes(self) -> None:
        before = {"app": {"sourceLanguage": "zh-Hans", "strings": {"old": {}, "keep": {}}},
                  "shortcut-Localizable": {"strings": {"old": {}}}}
        master = {"old": "Old", "keep": "Keep"}
        after = copy.deepcopy(before)
        del after["app"]["strings"]["old"]
        cases = []
        unlisted = copy.deepcopy(after)
        del unlisted["app"]["strings"]["keep"]
        cases.append((unlisted, {"keep": "Keep"}))
        cases.append((after, {"keep": "Changed"}))
        metadata = copy.deepcopy(after)
        metadata["app"]["sourceLanguage"] = "en"
        cases.append((metadata, {"keep": "Keep"}))
        shortcut = copy.deepcopy(after)
        del shortcut["shortcut-Localizable"]["strings"]["old"]
        cases.append((shortcut, {"keep": "Keep"}))
        reintroduced = copy.deepcopy(after)
        reintroduced["app"]["strings"]["old"] = {"value": "new"}
        cases.append((reintroduced, {"keep": "Keep"}))
        for catalogs, translations in cases:
            with self.subTest(catalogs=catalogs), self.assertRaises(RuntimeError):
                SYNC.validate_retained_pruning(before, catalogs, master, translations,
                                               set(), {"old"}, set())

    @contextlib.contextmanager
    def _targeted_main_fixture(self, overrides: Optional[dict] = None):
        with tempfile.TemporaryDirectory() as directory, contextlib.ExitStack() as stack:
            root = Path(directory).resolve()
            app = root / "Sources/App/Resources/Localizable.xcstrings"
            master = root / "script/ui_localization_translations.json"
            share = root / "ShareExtension/Localizable.xcstrings"
            shortcuts = {name: root / "ShortcutExtension" / f"{name}.xcstrings"
                         for name in ("Localizable", "AppShortcuts")}
            catalog = {"sourceLanguage": "zh-Hans", "version": "1.0",
                       "strings": {"old": {}, "other stale": {}}}
            for path, value in ((app, catalog), (share, {"sourceLanguage": "zh-Hans", "strings": {}}),
                                (master, {"old": "Old", "other stale": "Keep"}),
                                *((path, {"sourceLanguage": "zh-Hans", "strings": {}})
                                  for path in shortcuts.values())):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(json.dumps(value), encoding="utf-8")
            constants = dict(ROOT=root, SOURCE_ROOT=app.parent.parent, CATALOG_PATH=app,
                             TRANSLATION_PATH=master, TRANSLATION_PATHS=(master,),
                             SHORTCUT_SOURCE_ROOT=root / "ShortcutExtension",
                             SHORTCUT_CATALOG_PATHS=shortcuts,
                             SHARE_SOURCE_ROOT=share.parent, SHARE_CATALOG_PATH=share,
                             CORE_RESOURCE_ROOT=root / "Sources/Core/Resources",
                             DYNAMIC_KEYS_PATH=root / "script/dynamic.json")
            for name, value in constants.items():
                stack.enter_context(patch.object(SYNC, name, value))
            returns = dict(
                direct_display_name_localization_gaps=[], extract_compiler_localizations={},
                extract_swiftui_strings={}, extract_literal_localization_calls={},
                extract_component_localization_keys={}, extract_workspace_navigation_keys={},
                extract_display_name_semantic_keys={}, extract_normalized_source_literals=set(),
                load_dynamic_key_allowlist={"runtime": set(), "sourceLiterals": set()},
                validate_dynamic_key_allowlist=[], extract_core_localization_keys={},
                validate_core_localizations=[], extract_shortcut_localizations=({}, {}),
                extract_share_localizations={}, validate_share_catalog=[],
                validate=[], validate_shortcut_catalogs=[],
            )
            returns.update(overrides or {})
            mocks = {name: stack.enter_context(patch.object(SYNC, name, return_value=value))
                     for name, value in returns.items()}
            stack.enter_context(patch.object(SYNC, "synchronize", side_effect=lambda value, _: value))
            stack.enter_context(patch.object(SYNC, "synchronize_shortcut_catalogs",
                                             side_effect=lambda value, *_: value))
            stack.enter_context(patch("sys.argv", ["sync", "--sandboxed", "--keep-work-directory",
                                                  str(root / ".build/tmp/review"),
                                                  "--expected-pruned-key", "old"]))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            yield root, app, master, shortcuts, mocks

    def test_targeted_prune_main_runs_full_extraction_and_only_removes_declared_key(self) -> None:
        with self._targeted_main_fixture() as (root, app, master, shortcuts, mocks):
            baseline_shortcuts = {path: path.read_bytes() for path in shortcuts.values()}
            self.assertEqual(SYNC.main(), 0)
            self.assertEqual(json.loads(app.read_text())["strings"], {"other stale": {}})
            self.assertEqual(json.loads(master.read_text()), {"other stale": "Keep"})
            for path, before in baseline_shortcuts.items():
                self.assertEqual(path.read_bytes(), before)
            for name in ("extract_compiler_localizations", "extract_swiftui_strings",
                         "extract_literal_localization_calls", "extract_component_localization_keys",
                         "extract_workspace_navigation_keys", "extract_display_name_semantic_keys",
                         "load_dynamic_key_allowlist", "extract_normalized_source_literals",
                         "extract_core_localization_keys", "extract_shortcut_localizations"):
                mocks[name].assert_called_once()
            run = next((root / ".build/tmp/review").iterdir())
            proposal = json.loads((run / "proposed-changes.json").read_text())
            self.assertEqual(proposal["app"], ["old"])
            self.assertEqual(proposal["master-translations"], ["old"])
            self.assertEqual(len(json.loads((run / "written-files.json").read_text())), 2)

    def test_targeted_prune_main_rejects_references_from_every_managed_source(self) -> None:
        cases = [{name: {"old": "old"}} for name in (
            "extract_compiler_localizations", "extract_swiftui_strings",
            "extract_literal_localization_calls", "extract_component_localization_keys",
            "extract_workspace_navigation_keys", "extract_display_name_semantic_keys",
            "extract_core_localization_keys", "extract_share_localizations")]
        cases.extend((
            {"load_dynamic_key_allowlist": {"runtime": {"old"}, "sourceLiterals": set()}},
            {"load_dynamic_key_allowlist": {"runtime": set(), "sourceLiterals": {"old"}}},
            {"extract_shortcut_localizations": ({"old": "old"}, {})},
            {"extract_shortcut_localizations": ({}, {"first": ["first", "old"]})},
        ))
        for overrides in cases:
            with self.subTest(source=overrides), self._targeted_main_fixture(overrides) as fixture:
                _, app, master, shortcuts, mocks = fixture
                baselines = {path: path.read_bytes() for path in (app, master, *shortcuts.values())}
                with self.assertRaisesRegex(RuntimeError, "still referenced"):
                    SYNC.main()
                for path, baseline in baselines.items():
                    self.assertEqual(path.read_bytes(), baseline)
                mocks["extract_compiler_localizations"].assert_called_once()
                mocks["extract_core_localization_keys"].assert_called_once()
                mocks["extract_shortcut_localizations"].assert_called_once()

    def test_targeted_prune_main_retains_rejected_unlisted_proposal_without_writes(self) -> None:
        with self._targeted_main_fixture() as (root, app, master, shortcuts, _):
            baselines = {path: path.read_bytes() for path in (app, master, *shortcuts.values())}
            def unexpected_edit(catalog, _):
                catalog["strings"]["other stale"] = {"value": "Unexpected"}
                return catalog
            with patch.object(SYNC, "synchronize", side_effect=unexpected_edit):
                with self.assertRaisesRegex(RuntimeError, "unexpected catalog key"):
                    SYNC.main()
            for path, baseline in baselines.items():
                self.assertEqual(path.read_bytes(), baseline)
            run = next((root / ".build/tmp/review").iterdir())
            self.assertTrue((run / "pending/master-translations.json").is_file())
            self.assertTrue((run / "pending/app.xcstrings").is_file())
            self.assertTrue((run / "proposed-changes.json").is_file())

    def test_targeted_prune_main_detects_source_edit_during_extraction(self) -> None:
        with self._targeted_main_fixture() as (root, app, master, shortcuts, _):
            source = root / "Sources/App/View.swift"
            source.write_text("before", encoding="utf-8")
            baselines = {path: path.read_bytes() for path in (app, master, *shortcuts.values())}
            def extraction(**_):
                source.write_text("concurrent edit", encoding="utf-8")
                return {}
            with patch.object(SYNC, "extract_compiler_localizations", side_effect=extraction):
                with self.assertRaisesRegex(RuntimeError, "inputs changed during extraction"):
                    SYNC.main()
            self.assertEqual(source.read_text(), "concurrent edit")
            for path, baseline in baselines.items():
                self.assertEqual(path.read_bytes(), baseline)

    def test_input_hashes_detect_translation_fragment_added_after_start(self) -> None:
        with self._targeted_main_fixture() as (root, *_):
            before = SYNC.localization_input_hashes()
            (root / "script/ui_new_translations.json").write_text("{}", encoding="utf-8")
            after = SYNC.localization_input_hashes()
            self.assertNotEqual(before, after)
            self.assertIn("script/ui_new_translations.json", after)

    def test_input_hashes_include_share_sources_and_catalog(self) -> None:
        with self._targeted_main_fixture() as (root, *_):
            source = root / "ShareExtension/Share.swift"
            source.write_text("before", encoding="utf-8")
            for path in (source, root / "ShareExtension/Localizable.xcstrings"):
                before = SYNC.localization_input_hashes()
                path.write_text(path.read_text() + " ", encoding="utf-8")
                with self.subTest(path=path.name):
                    self.assertNotEqual(before, SYNC.localization_input_hashes())

    def _retained_files_fixture(self, root: Path) -> tuple[dict, Path]:
        (root / "script").mkdir()
        run = root / ".build/tmp/run"
        run.mkdir(parents=True)
        app = root / "app.xcstrings"
        master = root / "script/ui_localization_translations.json"
        app.write_bytes(b'{"strings":{"old":{}}}')
        master.write_bytes(b'{"old":"Old"}')
        return {"app.xcstrings": (app, app.read_bytes(), b'{"strings":{}}'),
                "master-translations.json": (master, master.read_bytes(), b'{}')}, run

    def _fixture_hashes(self, files: dict) -> dict:
        return {str(path.relative_to(SYNC.ROOT)): SYNC.hashlib.sha256(path.read_bytes()).hexdigest()
                for path, _, _ in files.values()}

    def test_publish_retained_files_preserves_unchanged_file_bytes(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files, run = self._retained_files_fixture(root)
            files = {name: (path, baseline, baseline) for name, (path, baseline, _) in files.items()}
            with patch.object(SYNC, "ROOT", root), patch.object(SYNC.os, "replace") as replace:
                self.assertEqual(SYNC.publish_retained_files(files, run, {}), [])
            replace.assert_not_called()
            self.assertEqual(json.loads((run / "written-files.json").read_text()), [])

    def test_publish_retained_files_stages_all_backups_before_first_write(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files, run = self._retained_files_fixture(root)
            replace = SYNC.os.replace
            def inspect_and_replace(source, target):
                for name, (_, baseline, _) in files.items():
                    self.assertEqual((run / "original" / name).read_bytes(), baseline)
                replace(source, target)
            with patch.object(SYNC, "ROOT", root), \
                    patch.object(SYNC, "localization_input_hashes", side_effect=lambda: self._fixture_hashes(files)), \
                    patch.object(SYNC.os, "replace", side_effect=inspect_and_replace):
                written = SYNC.publish_retained_files(files, run, self._fixture_hashes(files))
            self.assertEqual(written, ["app.xcstrings", "script/ui_localization_translations.json"])
            for path, _, content in files.values():
                self.assertEqual(path.read_bytes(), content)
            self.assertEqual(json.loads((run / "written-files.json").read_text()), written)
            self.assertEqual(json.loads((run / "written-catalogs.json").read_text()), ["app.xcstrings"])

    def test_publish_retained_files_rejects_input_drift_before_any_replacement(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files, run = self._retained_files_fixture(root)
            with patch.object(SYNC, "ROOT", root), \
                    patch.object(SYNC, "localization_input_hashes", return_value={"changed": "hash"}), \
                    patch.object(SYNC.os, "replace") as replace:
                with self.assertRaisesRegex(RuntimeError, "inputs changed"):
                    SYNC.publish_retained_files(files, run, {})
            replace.assert_not_called()
            for name, (path, baseline, content) in files.items():
                self.assertEqual(path.read_bytes(), baseline)
                self.assertEqual((run / "original" / name).read_bytes(), baseline)
                self.assertEqual((run / "staging" / name).read_bytes(), content)
            self.assertEqual(json.loads((run / "written-files.json").read_text()), [])

    def test_publish_retained_files_detects_edit_after_first_replacement(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files, run = self._retained_files_fixture(root)
            replace = SYNC.os.replace
            master = files["master-translations.json"][0]
            def concurrent_edit(source, target):
                replace(source, target)
                master.write_bytes(b'"concurrent user edit"')
            with patch.object(SYNC, "ROOT", root), \
                    patch.object(SYNC, "localization_input_hashes", side_effect=lambda: self._fixture_hashes(files)), \
                    patch.object(SYNC.os, "replace", side_effect=concurrent_edit) as replace_mock:
                with self.assertRaisesRegex(RuntimeError, "inputs changed"):
                    SYNC.publish_retained_files(files, run, self._fixture_hashes(files))
            self.assertEqual(replace_mock.call_count, 1)
            self.assertEqual(master.read_bytes(), b'"concurrent user edit"')
            self.assertTrue((run / "staging/master-translations.json").exists())
            self.assertEqual(json.loads((run / "written-files.json").read_text()), ["app.xcstrings"])

    def test_publish_retained_files_rejects_modified_staging_without_writes(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files, run = self._retained_files_fixture(root)
            def change_staging():
                (run / "staging/app.xcstrings").write_bytes(b"unreviewed edit")
                return self._fixture_hashes(files)
            with patch.object(SYNC, "ROOT", root), \
                    patch.object(SYNC, "localization_input_hashes", side_effect=change_staging), \
                    patch.object(SYNC.os, "replace") as replace:
                with self.assertRaisesRegex(RuntimeError, "staging changed"):
                    SYNC.publish_retained_files(files, run, self._fixture_hashes(files))
            replace.assert_not_called()
            for path, baseline, _ in files.values():
                self.assertEqual(path.read_bytes(), baseline)
            self.assertEqual((run / "staging/app.xcstrings").read_bytes(), b"unreviewed edit")
            self.assertEqual(json.loads((run / "written-files.json").read_text()), [])

    def test_publish_retained_files_keeps_all_originals_and_remaining_staging_on_failure(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files, run = self._retained_files_fixture(root)
            replace = SYNC.os.replace
            def fail_second(source, target):
                if target == files["master-translations.json"][0]:
                    raise OSError("busy")
                replace(source, target)
            with patch.object(SYNC, "ROOT", root), \
                    patch.object(SYNC, "localization_input_hashes", side_effect=lambda: self._fixture_hashes(files)), \
                    patch.object(SYNC.os, "replace", side_effect=fail_second):
                with self.assertRaisesRegex(OSError, "busy"):
                    SYNC.publish_retained_files(files, run, self._fixture_hashes(files))
            for name, (_, baseline, _) in files.items():
                self.assertEqual((run / "original" / name).read_bytes(), baseline)
            self.assertEqual(files["master-translations.json"][0].read_bytes(), files["master-translations.json"][1])
            self.assertEqual((run / "staging/master-translations.json").read_bytes(), b'{}')
            self.assertEqual(json.loads((run / "written-files.json").read_text()), ["app.xcstrings"])

    def test_swiftui_extraction_uses_retained_genstrings_and_plutil(self) -> None:
        source = MagicMock()
        source.read_text.return_value = 'Text("Mocked title")'
        source.rglob.return_value = [source]
        run_results = [
            SimpleNamespace(returncode=0, stdout="", stderr=""),
            SimpleNamespace(returncode=0, stdout="", stderr=""),
        ]
        with patch.object(SYNC, "UI_SOURCE_ROOTS", (source,)), \
                patch.object(SYNC, "run_retained_command", side_effect=run_results) as run, \
                patch.object(SYNC.Path, "mkdir"), \
                patch.object(SYNC.Path, "exists", return_value=True), \
                patch.object(SYNC.Path, "read_text", return_value='{"Mocked title": "Mocked title"}'), \
                patch.object(SYNC.tempfile, "TemporaryDirectory") as temporary:
            extracted = SYNC.extract_swiftui_strings(
                work_directory=Path("/repo/.build/tmp/localization")
            )
        self.assertIn("Mocked title", extracted)
        self.assertEqual(run.call_count, 2)
        commands = [call.args[0] for call in run.call_args_list]
        self.assertEqual(commands[0][0:4], ["genstrings", "-SwiftUI", "-u", "-o"])
        self.assertEqual(commands[1][0:3], ["plutil", "-convert", "json"])
        temporary.assert_not_called()

    def test_structured_english_localization_accepts_two_distinct_arguments(self) -> None:
        entry = SYNC.structured_english_localization(self.SOURCE, self._structured_value())
        self.assertEqual(
            {name: value["argNum"] for name, value in entry["substitutions"].items()},
            {"files": 1, "commits": 2},
        )

    def test_structured_english_localization_rejects_schema_and_marker_errors(self) -> None:
        cases = []
        value = self._structured_value()
        malformed = copy.deepcopy(value)
        malformed["substitutions"]["files"]["argNum"] = 2
        cases.append(malformed)
        malformed = copy.deepcopy(value)
        malformed["format"] = "%#@files@ only"
        cases.append(malformed)
        malformed = copy.deepcopy(value)
        malformed["substitutions"]["files"]["one"] = "%arg file %arg"
        cases.append(malformed)
        malformed = copy.deepcopy(value)
        malformed["substitutions"]["files"]["formatSpecifier"] = "%d"
        cases.append(malformed)
        malformed = copy.deepcopy(value)
        malformed["unexpected"] = True
        cases.append(malformed)
        malformed = copy.deepcopy(value)
        malformed["format"] = "%#@files@ will be committed, and %#@commits@ will be pushed to origin/%@"
        cases.append(malformed)
        malformed = copy.deepcopy(value)
        malformed["substitutions"]["files"]["argNum"] = "1"
        cases.append(malformed)
        for malformed in cases:
            with self.subTest(malformed=malformed), self.assertRaises(RuntimeError):
                SYNC.structured_english_localization(self.SOURCE, malformed)

        with self.assertRaises(RuntimeError):
            SYNC.structured_english_localization(self.SOURCE, {"format": 42})
        with self.assertRaises(RuntimeError):
            SYNC.structured_english_localization(42, value)

    def test_synchronize_writes_both_substitutions_and_preserves_argument_identity(self) -> None:
        key = self.SOURCE
        catalog = {"strings": {key: self._entry()}}
        result = SYNC.synchronize(catalog, {key: key}, self._translations())
        entry = result["strings"][key]
        substitutions = entry["localizations"]["en"]["substitutions"]
        self.assertEqual(substitutions["files"]["argNum"], 1)
        self.assertEqual(substitutions["commits"]["argNum"], 2)
        self.assertEqual(
            {name: substitution["argNum"] for name, substitution in substitutions.items()},
            {"files": 1, "commits": 2},
        )

    def test_synchronize_builds_both_substitutions_from_empty_catalog(self) -> None:
        key = self.SOURCE
        result = SYNC.synchronize({"strings": {}}, {key: key}, self._translations())
        entry = result["strings"][key]
        substitutions = entry["localizations"]["en"]["substitutions"]
        self.assertEqual(set(substitutions), {"files", "commits"})
        self.assertEqual(
            {name: substitution["argNum"] for name, substitution in substitutions.items()},
            {"files": 1, "commits": 2},
        )

        counts_by_argument = {1: 0, 2: 0}
        for files_count, commits_count in ((1, 1), (1, 2), (2, 1), (2, 2)):
            counts_by_argument.update({1: files_count, 2: commits_count})
            rendered = {}
            for name, substitution in substitutions.items():
                count = counts_by_argument[substitution["argNum"]]
                category = "one" if count == 1 else "other"
                value = substitution["variations"]["plural"][category]["stringUnit"]["value"]
                rendered[name] = value.replace("%arg", str(count))
            with self.subTest(files=files_count, commits=commits_count):
                self.assertEqual(rendered["files"].split()[-1], "file" if files_count == 1 else "files")
                self.assertEqual(
                    rendered["commits"].split()[-1],
                    "commit" if commits_count == 1 else "commits",
                )

    def test_synchronize_migrates_old_top_level_plural_and_keeps_comment(self) -> None:
        key = self.SOURCE
        catalog = {
            "strings": {
                key: {
                    "comment": "retain this comment",
                    "localizations": {
                        "zh-Hans": {"stringUnit": {"state": "translated", "value": key}},
                        "en": {
                            "variations": {"plural": {
                                "one": {"stringUnit": {"state": "translated", "value": "old one"}},
                                "other": {"stringUnit": {"state": "translated", "value": "old other"}},
                            }}
                        },
                    },
                }
            }
        }
        entry = SYNC.synchronize(catalog, {key: key}, self._translations())["strings"][key]
        self.assertEqual(entry["comment"], "retain this comment")
        self.assertNotIn("variations", entry["localizations"]["en"])
        self.assertEqual(
            set(entry["localizations"]["en"]["substitutions"]), {"files", "commits"}
        )

    def test_four_argument_count_combinations_are_distinguished(self) -> None:
        entry = self._entry()
        substitutions = entry["localizations"]["en"]["substitutions"]
        counts_by_argument = {1: 0, 2: 0}
        for files_count, commits_count in ((1, 1), (1, 2), (2, 1), (2, 2)):
            counts_by_argument.update({1: files_count, 2: commits_count})
            rendered = {}
            for name, substitution in substitutions.items():
                count = counts_by_argument[substitution["argNum"]]
                category = "one" if count == 1 else "other"
                value = substitution["variations"]["plural"][category]["stringUnit"]["value"]
                rendered[name] = value.replace("%arg", str(count))
            with self.subTest(files=files_count, commits=commits_count):
                self.assertEqual(
                    rendered,
                    {
                        "files": f"{files_count} {'file' if files_count == 1 else 'files'}",
                        "commits": (
                            f"{commits_count} "
                            f"{'existing commit' if commits_count == 1 else 'existing commits'}"
                        ),
                    },
                )

    def test_reviewed_translation_drift_rejects_swapped_argument_numbers(self) -> None:
        key = self.SOURCE
        catalog = {"strings": {key: self._entry()}}
        substitutions = catalog["strings"][key]["localizations"]["en"]["substitutions"]
        substitutions["files"]["argNum"], substitutions["commits"]["argNum"] = 2, 1
        failures = SYNC.reviewed_translation_drift(catalog, {key: key}, self._translations())
        self.assertTrue(any("en" in failure for failure in failures))


class ShareExtensionLocalizationTests(unittest.TestCase):
    def extract(self, source):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Share.swift").write_text(source, encoding="utf-8")
            with patch.object(SYNC, "SHARE_SOURCE_ROOT", root):
                return SYNC.extract_share_localizations()

    def test_extracts_text_and_typed_formats_ignoring_comments(self):
        source = r'''
        let title = ShareL10n.text("完成")
        let detail = ShareL10n.format("已暂存 %1$lld 项：%2$@", count, error)
        // let title = "注释"
        /* ShareL10n.text("另一注释") */
        '''
        self.assertEqual(self.extract(source), {
            "完成": "完成", "已暂存 %1$lld 项：%2$@": "已暂存 %1$lld 项：%2$@"})

    def test_rejects_direct_chinese_dynamic_keys_and_interpolation(self):
        for source in ['let title = "未翻译"', 'ShareL10n.text(key)',
                       r'ShareL10n.text("已保存 \(count) 项")']:
            with self.subTest(source=source), self.assertRaises(RuntimeError):
                self.extract(source)

    def test_missing_language_master_placeholder_drift_and_stale_key_fail(self):
        key = "已暂存 %1$lld 项：%2$@"
        extracted = {key: key}
        translations = {key: {"zh-Hans": key, "en": "Saved: %1$lld. Error: %2$@"}}
        catalog = SYNC.synchronize({"sourceLanguage": "zh-Hans", "strings": {}}, extracted, translations)
        self.assertEqual(SYNC.validate_share_catalog(catalog, extracted, translations), [])
        mutations = [
            (lambda value: value["strings"][key]["localizations"].pop("en"), "missing zh-Hans/en"),
            (lambda value: value["strings"][key]["localizations"]["en"]["stringUnit"].update(value="Saved: %@"), "placeholders differ"),
            (lambda value: value["strings"][key]["localizations"]["en"]["stringUnit"].update(value="Saved: %2$lld. Error: %1$@"), "argument identities differ"),
            (lambda value: value["strings"][key]["localizations"]["en"]["stringUnit"].update(value="Other: %1$lld. %2$@"), "differs from reviewed"),
            (lambda value: value["strings"].update(obsolete={}), "stale Share"),
            (lambda value: value.update(sourceLanguage="en"), "sourceLanguage"),
        ]
        for mutate, expected in mutations:
            changed = copy.deepcopy(catalog)
            mutate(changed)
            with self.subTest(expected=expected):
                self.assertTrue(any(expected in error for error in
                    SYNC.validate_share_catalog(changed, extracted, translations)))
        self.assertTrue(any("missing reviewed Share" in error for error in
            SYNC.validate_share_catalog(catalog, extracted, {})))

    def test_target_membership_and_default_language_are_required(self):
        project = {"rootObject": "project", "objects": {
            "project": {"developmentRegion": "zh-Hans", "knownRegions": ["zh-Hans", "en"], "targets": ["target"]},
            "target": {"name": "RepoPressShareExtension", "buildPhases": ["resources", "sources"]},
            "resources": {"isa": "PBXResourcesBuildPhase", "files": ["catalog-build"]},
            "sources": {"isa": "PBXSourcesBuildPhase", "files": ["helper-build"]},
            "catalog-build": {"fileRef": "catalog"}, "catalog": {"path": "Localizable.xcstrings"},
            "helper-build": {"fileRef": "helper"}, "helper": {"path": "ShareExtensionLocalization.swift"},
        }}
        self.assertEqual(SYNC.validate_share_project(project), [])
        for identifier, field, value in (("resources", "files", []), ("sources", "files", []),
                                          ("project", "developmentRegion", "en"),
                                          ("project", "knownRegions", ["en"])):
            changed = copy.deepcopy(project)
            changed["objects"][identifier][field] = value
            with self.subTest(identifier=identifier, field=field):
                self.assertTrue(SYNC.validate_share_project(changed))

    def test_scoped_check_never_builds_app_or_rewrites_resources(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Localizable.xcstrings"
            baseline = '{"sourceLanguage":"zh-Hans","strings":{}}'
            path.write_text(baseline, encoding="utf-8")
            with patch.object(SYNC, "SHARE_CATALOG_PATH", path), \
                patch.object(SYNC, "extract_share_localizations", return_value={}), \
                patch.object(SYNC, "extract_compiler_localizations", side_effect=AssertionError("no app build")), \
                patch("sys.argv", ["sync", "--check", "--share-extension-only"]), \
                contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(SYNC.main(), 0)
            self.assertEqual(path.read_text(), baseline)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "requires macOS Foundation")
    def test_real_foundation_lookup_formatting_and_fallback_with_compiled_catalog(self):
        # Compile a tiny synthetic executable; never load or run an installed extension.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            bundle = root / "Fixture.bundle"
            resources = bundle / "Contents/Resources"
            resources.mkdir(parents=True)
            (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "invalid.example.ShareLocalizationFixture",
                "CFBundleDevelopmentRegion": "zh-Hans", "CFBundlePackageType": "BNDL",
            }))
            subprocess.run(["xcrun", "xcstringstool", "compile", str(SYNC.SHARE_CATALOG_PATH),
                            "--output-directory", str(resources)], check=True, capture_output=True, timeout=30)
            catalog = json.loads(SYNC.SHARE_CATALOG_PATH.read_text())
            expectations = root / "expected.json"
            expectations.write_text(json.dumps({key: {
                language: SYNC.localized_value(entry, language) for language in ("en", "zh-Hans")}
                for key, entry in catalog["strings"].items()}), encoding="utf-8")
            host_contents = root / "Host.app/Contents"
            executable = host_contents / "MacOS/check"
            executable.parent.mkdir(parents=True)
            (host_contents / "Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "invalid.example.ShareLocalizationHost",
                "CFBundleExecutable": "check", "CFBundleDevelopmentRegion": "zh-Hans",
                "CFBundleLocalizations": ["zh-Hans", "en"], "CFBundlePackageType": "APPL",
            }))
            subprocess.run(["swiftc", "-module-cache-path", str(root / "module-cache"),
                str(SYNC.SHARE_SOURCE_ROOT / "ShareExtensionLocalization.swift"),
                str(SYNC.ROOT / "Tests/Fixtures/ShareExtensionLocalization/main.swift"),
                "-o", str(executable)], check=True, capture_output=True, timeout=30)
            for language in ("en", "zh-Hans", "fr"):
                result = subprocess.run([str(executable), str(bundle), str(expectations), language,
                    "-AppleLanguages", f"({language})"], capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"{len(catalog['strings'])} keys; formatting and fallback passed", result.stdout)


class ShortcutLocalizationTests(unittest.TestCase):
    def fixture(self):
        localizable = {"保存网页": "保存网页"}
        phrases = {"用 ${applicationName} 保存网页": [
            "用 ${applicationName} 保存网页", "保存网页到 ${applicationName}",
        ]}
        translations = {
            "保存网页": "Save Webpage",
            "用 ${applicationName} 保存网页": "Save a webpage with ${applicationName}",
            "保存网页到 ${applicationName}": "Save a webpage to ${applicationName}",
        }
        catalogs = {table: {"sourceLanguage": "zh-Hans", "strings": {}, "version": "1.0"}
                    for table in ("Localizable", "AppShortcuts")}
        return catalogs, localizable, phrases, translations

    def extract(self, source):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "AppIntents.swift").write_text(source, encoding="utf-8")
            with patch.object(SYNC, "SHORTCUT_SOURCE_ROOT", root):
                return SYNC.extract_shortcut_localizations()

    def test_extracts_titles_descriptions_parameters_summary_dialog_and_phrase_groups(self):
        source = r'''
    static let title: LocalizedStringResource = "保存网页"
    static let description = IntentDescription("网页说明")
    @Parameter(title: "地址", description: "参数说明") var url: URL
    Summary("将 \(\.$url) 放入收件箱")
    .result(dialog: "已保存")
    let error = String(localized: "无效地址")
    AppShortcut(intent: Action(), phrases: [
      "用 \(.applicationName) 保存网页", "保存网页到 \(.applicationName)",
    ], shortTitle: "存网页", systemImageName: "safari")
    let unsupported = Metadata(title: "普通元数据")
    // IntentDescription("注释不是文案")
    /* @Parameter(title: "另一注释") */
    '''
        localizable, phrases = self.extract(source)
        self.assertEqual(set(localizable), {"保存网页", "网页说明", "地址", "参数说明",
            "将 ${url} 放入收件箱", "已保存", "无效地址", "存网页"})
        self.assertEqual(phrases, {"用 ${applicationName} 保存网页": [
            "用 ${applicationName} 保存网页", "保存网页到 ${applicationName}"]})
        self.assertNotIn("safari", localizable)

    def test_summary_retains_parameter_names_and_order(self):
        localizable, _ = self.extract(r'Summary("将 \(\.$title)：\(\.$text) 保存为笔记")')
        self.assertEqual(localizable, {"将 ${title}：${text} 保存为笔记": "将 ${title}：${text} 保存为笔记"})
        self.assertEqual(SYNC.placeholders("${title} ${text} %@"), ["%@", "${title}", "${text}"])

    def test_invalid_or_duplicate_invocation_phrase_is_rejected(self):
        for source in [
            'AppShortcut(phrases: ["保存网页"])',
            r'AppShortcut(phrases: ["用 \(.applicationName)", "用 \(.applicationName)"])',
            r'AppShortcut(phrases: ["用 \(someValue) 保存网页"])',
        ]:
            with self.subTest(source=source), self.assertRaises(RuntimeError):
                self.extract(source)

    def test_catalogs_use_apple_string_sets_and_keep_existing_comments(self):
        catalogs, localizable, phrases, translations = self.fixture()
        key = next(iter(phrases))
        catalogs["AppShortcuts"]["strings"][key] = {"comment": "Preserve reviewer context"}
        result = SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        entry = result["AppShortcuts"]["strings"][key]
        self.assertEqual(entry["comment"], "Preserve reviewer context")
        self.assertEqual(entry["extractionState"], "extracted_with_value")
        self.assertEqual(entry["localizations"]["en"], {"stringSet": {
            "state": "translated", "values": [translations[phrase] for phrase in phrases[key]],
        }})
        self.assertEqual(SYNC.validate_shortcut_catalogs(result, localizable, phrases, translations), [])

    def test_extension_requires_master_even_when_catalog_values_are_valid(self):
        catalogs, localizable, phrases, translations = self.fixture()
        SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        before = copy.deepcopy(catalogs)
        translations.pop("保存网页")
        with self.assertRaisesRegex(RuntimeError, "missing reviewed shortcut translation"):
            SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        self.assertEqual(catalogs, before)
        self.assertTrue(any("missing reviewed shortcut translation" in error
            for error in SYNC.validate_shortcut_catalogs(catalogs, localizable, phrases, translations)))

    def test_master_wrong_named_placeholder_rejects_sync_before_mutating_catalogs(self):
        catalogs, localizable, phrases, translations = self.fixture()
        before = copy.deepcopy(catalogs)
        translations[next(iter(phrases))] = "Save a webpage with %@"
        with self.assertRaisesRegex(RuntimeError, "shortcut placeholders differ"):
            SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        self.assertEqual(catalogs, before)

    def test_missing_key_wrong_placeholder_and_unreviewed_drift_are_rejected(self):
        catalogs, localizable, phrases, translations = self.fixture()
        SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        catalogs["Localizable"]["strings"].pop("保存网页")
        self.assertTrue(any("missing zh-Hans/en value" in error
            for error in SYNC.validate_shortcut_catalogs(catalogs, localizable, phrases, translations)))
        SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        key = next(iter(phrases))
        values = catalogs["AppShortcuts"]["strings"][key]["localizations"]["en"]["stringSet"]["values"]
        values[1] = "Save a webpage to ${wrongName}"
        failures = SYNC.validate_shortcut_catalogs(catalogs, localizable, phrases, translations)
        self.assertTrue(any("shortcut placeholders differ" in error for error in failures))
        values[1] = "A different phrase with ${applicationName}"
        failures = SYNC.validate_shortcut_catalogs(catalogs, localizable, phrases, translations)
        self.assertTrue(any("differs from reviewed shortcut translation" in error for error in failures))
        SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        self.assertEqual(SYNC.validate_shortcut_catalogs(catalogs, localizable, phrases, translations), [])

    def test_shortcut_phrase_state_count_and_stale_entries_are_rejected(self):
        catalogs, localizable, phrases, translations = self.fixture()
        SYNC.synchronize_shortcut_catalogs(catalogs, localizable, phrases, translations)
        key = next(iter(phrases))
        string_set = catalogs["AppShortcuts"]["strings"][key]["localizations"]["en"]["stringSet"]
        string_set["state"] = "needs_review"
        string_set["values"].pop()
        catalogs["AppShortcuts"]["strings"]["obsolete"] = {}
        failures = SYNC.validate_shortcut_catalogs(catalogs, localizable, phrases, translations)
        for expected in ("state must be translated", "phrase count differs", "stale catalog key"):
            self.assertTrue(any(expected in error for error in failures))

    def test_same_main_entrypoint_syncs_checks_and_prunes_extension_without_second_master(self):
        catalogs, localizable, phrases, translations = self.fixture()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app_catalog = root / "App.xcstrings"
            app_catalog.write_text(json.dumps({"strings": {}}), encoding="utf-8")
            share_catalog = root / "Share.xcstrings"
            share_catalog.write_text(json.dumps({"sourceLanguage": "zh-Hans", "strings": {}}), encoding="utf-8")
            paths = {table: root / f"{table}.xcstrings" for table in catalogs}
            for table, path in paths.items():
                path.write_text(json.dumps(catalogs[table]), encoding="utf-8")
            master = root / "translations.json"
            master.write_text(json.dumps({**translations, "obsolete": "Old"}), encoding="utf-8")
            with patch.multiple(SYNC,
                CATALOG_PATH=app_catalog, SHORTCUT_CATALOG_PATHS=paths, TRANSLATION_PATHS=(master,),
                SHARE_CATALOG_PATH=share_catalog, BROWSER_CATALOG_PATH=root / "workbench-en.json",
                extract_share_localizations=lambda: {},
                direct_display_name_localization_gaps=lambda: [],
                extract_compiler_localizations=lambda: {}, extract_swiftui_strings=lambda: {},
                extract_literal_localization_calls=lambda: {}, extract_component_localization_keys=lambda: {},
                extract_workspace_navigation_keys=lambda: {}, extract_display_name_semantic_keys=lambda: {},
                load_dynamic_key_allowlist=lambda: {"runtime": set(), "sourceLiterals": set()},
                extract_normalized_source_literals=lambda: set(), extract_core_localization_keys=lambda: {},
                validate_core_localizations=lambda _: [],
                extract_shortcut_localizations=lambda: (localizable, phrases)), \
                patch.object(SYNC.subprocess, "run", side_effect=AssertionError("no build allowed")), \
                contextlib.redirect_stdout(io.StringIO()):
                with patch("sys.argv", ["sync_ui_localizations.py", "--check"]):
                    self.assertEqual(SYNC.main(), 1)
                with patch("sys.argv", ["sync_ui_localizations.py", "--prune-stale"]):
                    self.assertEqual(SYNC.main(), 0)
                self.assertEqual(json.loads(master.read_text()), translations)
                with patch("sys.argv", ["sync_ui_localizations.py", "--check"]):
                    self.assertEqual(SYNC.main(), 0)
                result = json.loads(paths["AppShortcuts"].read_text())
                first = next(iter(phrases))
                result["strings"][first]["localizations"]["en"]["stringSet"]["values"][0] = "drift"
                paths["AppShortcuts"].write_text(json.dumps(result), encoding="utf-8")
                with patch("sys.argv", ["sync_ui_localizations.py", "--check"]):
                    self.assertEqual(SYNC.main(), 1)


class BrowserWorkbenchLocalizationTests(unittest.TestCase):
    @contextlib.contextmanager
    def _browser_main_fixture(
        self,
        *,
        browser_strings: Optional[dict] = None,
        translations: Optional[dict] = None,
        js_files: Optional[dict[str, str]] = None,
        create_browser_catalog: bool = True,
    ):
        with tempfile.TemporaryDirectory() as directory, contextlib.ExitStack() as stack:
            root = Path(directory).resolve()
            source_root = root / "Sources/App"
            resources = source_root / "Resources"
            resources.mkdir(parents=True, exist_ok=True)
            app = resources / "Localizable.xcstrings"
            browser = resources / "workbench-en.json"
            master = root / "script/ui_localization_translations.json"
            share = root / "ShareExtension/Localizable.xcstrings"
            shortcuts = {
                name: root / "ShortcutExtension" / f"{name}.xcstrings"
                for name in ("Localizable", "AppShortcuts")
            }
            for path, value in (
                (app, {"sourceLanguage": "zh-Hans", "version": "1.0", "strings": {}}),
                (share, {"sourceLanguage": "zh-Hans", "strings": {}}),
                (master, {} if translations is None else translations),
                *((path, {"sourceLanguage": "zh-Hans", "strings": {}}) for path in shortcuts.values()),
            ):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
            if create_browser_catalog:
                browser.write_text(
                    json.dumps({} if browser_strings is None else browser_strings, ensure_ascii=False),
                    encoding="utf-8",
                )
            for name, content in (js_files or {}).items():
                (resources / name).write_text(content, encoding="utf-8")

            constants = dict(
                ROOT=root,
                SOURCE_ROOT=source_root,
                CATALOG_PATH=app,
                TRANSLATION_PATH=master,
                TRANSLATION_PATHS=(master,),
                SHORTCUT_SOURCE_ROOT=root / "ShortcutExtension",
                SHORTCUT_CATALOG_PATHS=shortcuts,
                SHARE_SOURCE_ROOT=share.parent,
                SHARE_CATALOG_PATH=share,
                CORE_RESOURCE_ROOT=root / "Sources/Core/Resources",
                DYNAMIC_KEYS_PATH=root / "script/dynamic.json",
            )
            for name, value in constants.items():
                stack.enter_context(patch.object(SYNC, name, value))
            returns = dict(
                direct_display_name_localization_gaps=[],
                extract_compiler_localizations={},
                extract_swiftui_strings={},
                extract_literal_localization_calls={},
                extract_component_localization_keys={},
                extract_workspace_navigation_keys={},
                extract_display_name_semantic_keys={},
                extract_normalized_source_literals=set(),
                load_dynamic_key_allowlist={"runtime": set(), "sourceLiterals": set()},
                validate_dynamic_key_allowlist=[],
                extract_core_localization_keys={},
                validate_core_localizations=[],
                extract_shortcut_localizations=({}, {}),
                extract_share_localizations={},
                validate_share_catalog=[],
                validate=[],
                validate_shortcut_catalogs=[],
            )
            for name, value in returns.items():
                stack.enter_context(patch.object(SYNC, name, return_value=value))
            stack.enter_context(patch.object(SYNC, "synchronize", side_effect=lambda value, _: value))
            stack.enter_context(patch.object(SYNC, "synchronize_shortcut_catalogs", side_effect=lambda value, *_: value))
            output = io.StringIO()
            stack.enter_context(contextlib.redirect_stdout(output))
            yield root, browser, master, output

    def test_resolve_browser_catalog_path_respects_source_root_and_explicit_override(self) -> None:
        custom_source = Path("/tmp/custom-source")
        custom_browser = Path("/tmp/custom-browser.json")
        self.assertEqual(SYNC.resolve_browser_catalog_path(), SYNC._DEFAULT_BROWSER_CATALOG_PATH)
        with patch.object(SYNC, "SOURCE_ROOT", custom_source):
            self.assertEqual(SYNC.resolve_browser_catalog_path(), custom_source / "Resources" / "workbench-en.json")
            with patch.object(SYNC, "BROWSER_CATALOG_PATH", custom_browser):
                self.assertEqual(SYNC.resolve_browser_catalog_path(), custom_browser)

    def test_extract_browser_workbench_keys_skips_comments_and_extracts_literals(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            resources = Path(directory)
            (resources / "workbench.js").write_text(
                '\n'.join([
                    '// ui("行注释忽略")',
                    "/* ui('块注释忽略') */",
                    "// keep apostrophe's handling intact",
                    'const a = ui("保存");',
                    "const b = ui('取消');",
                    r'const c = ui("引号 \"示例\"\n");',
                    'const d = helper.ui("忽略成员方法");',
                    'const e = ui(dynamicKey);',
                    'const f = "https://example.com"; // ui("尾部注释忽略")',
                ]),
                encoding="utf-8",
            )
            (resources / "workbench-extra.js").write_text(
                "label.textContent = ui('已收藏');\n",
                encoding="utf-8",
            )
            (resources / "other.js").write_text('ui("非workbench文件忽略");\n', encoding="utf-8")
            self.assertEqual(
                SYNC.extract_browser_workbench_keys(resources),
                {"保存", "取消", '引号 "示例"\n', "已收藏"},
            )
            self.assertEqual(SYNC.extract_browser_workbench_keys(resources / "missing"), set())

    def test_missing_master_english_for_browser_workbench_reports_clean_failure(self) -> None:
        cases = [
            {"保存": "Save"},  # missing "取消" entirely
            {"保存": "Save", "取消": {"zh-Hans": "取消"}},  # dict lacking "en"
            {"保存": "Save", "取消": {"zh-Hans": "取消", "en": "  "}},  # blank "en"
        ]
        for translations in cases:
            with self.subTest(translations=translations), self._browser_main_fixture(
                browser_strings={"保存": "Save", "取消": "Cancel"},
                translations=translations,
            ) as (_, browser, _, output):
                baseline = browser.read_bytes()
                with patch("sys.argv", ["sync_ui_localizations.py", "--check"]):
                    self.assertEqual(SYNC.main(), 1)
                self.assertIn("取消: missing reviewed English translation for browser workbench", output.getvalue())
                with patch("sys.argv", ["sync_ui_localizations.py"]):
                    with self.assertRaisesRegex(RuntimeError, "missing reviewed English translation for browser workbench"):
                        SYNC.main()
                self.assertEqual(browser.read_bytes(), baseline)

    def test_browser_js_keys_checked_protected_from_prune_and_synced_atomically(self) -> None:
        with self._browser_main_fixture(
            browser_strings={"保存": "Save"},
            translations={"保存": "Save", "新按钮": "New Button", "废弃": "Obsolete"},
            js_files={"workbench.js": 'btn.textContent = ui("新按钮");\n'},
        ) as (root, browser, master, output):
            with patch("sys.argv", ["sync_ui_localizations.py", "--check"]):
                self.assertEqual(SYNC.main(), 1)
            self.assertIn("新按钮: missing browser workbench English entry", output.getvalue())

            with patch("sys.argv", ["sync_ui_localizations.py", "--prune-stale"]):
                self.assertEqual(SYNC.main(), 0)
            self.assertEqual(json.loads(browser.read_text(encoding="utf-8")), {"保存": "Save", "新按钮": "New Button"})
            self.assertEqual(json.loads(master.read_text(encoding="utf-8")), {"保存": "Save", "新按钮": "New Button"})

            with patch("sys.argv", ["sync_ui_localizations.py", "--check"]):
                self.assertEqual(SYNC.main(), 0)

    def test_sandboxed_mode_handles_browser_workbench_changes_and_rejects_unlisted(self) -> None:
        with self._browser_main_fixture(
            browser_strings={"保存": "Old Save"},
            translations={"保存": "Save", "新按钮": "New Button"},
            js_files={"workbench.js": 'btn.textContent = ui("新按钮");\n'},
        ) as (root, browser, _, _):
            baseline = browser.read_bytes()
            with patch("sys.argv", [
                "sync_ui_localizations.py", "--sandboxed",
                "--keep-work-directory", str(root / ".build/tmp/reject"),
                "--expected-key", "保存",
            ]):
                with self.assertRaisesRegex(RuntimeError, "unexpected browser catalog key changes"):
                    SYNC.main()
            self.assertEqual(browser.read_bytes(), baseline)
            rejected_run = next((root / ".build/tmp/reject").iterdir())
            self.assertTrue((rejected_run / "pending/browser.json").is_file())
            self.assertEqual(
                json.loads((rejected_run / "proposed-changes.json").read_text(encoding="utf-8"))["browser"],
                ["保存", "新按钮"],
            )

            with patch("sys.argv", [
                "sync_ui_localizations.py", "--sandboxed",
                "--keep-work-directory", str(root / ".build/tmp/accept"),
                "--expected-key", "保存",
                "--expected-key", "新按钮",
            ]):
                self.assertEqual(SYNC.main(), 0)
            self.assertEqual(json.loads(browser.read_text(encoding="utf-8")), {"保存": "Save", "新按钮": "New Button"})
            accepted_run = next((root / ".build/tmp/accept").iterdir())
            self.assertIn(
                str(browser.relative_to(root)),
                json.loads((accepted_run / "written-files.json").read_text(encoding="utf-8")),
            )


if __name__ == "__main__":
    unittest.main()
