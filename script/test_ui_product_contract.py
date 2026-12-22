#!/usr/bin/env python3
"""Exercise the source UI gate with real current views and intentional regressions."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent


class UIProductContractTests(unittest.TestCase):
    def test_editor_surface_focus_contract_rejects_disconnected_chrome(self):
        with tempfile.TemporaryDirectory(prefix="repopress-editor-focus-contract-") as directory:
            fixture = Path(directory)
            scripts = fixture / "script"
            scripts.mkdir()
            views = fixture / "Sources/PersonalSitePublisherMac/Views/Editor"
            views.mkdir(parents=True)
            names = ("MacMarkdownFormattingToolbar.swift", "MarkdownEditorToolbarButtonStyle.swift")
            originals = {name: (ROOT / "Sources/PersonalSitePublisherMac/Views/Editor" / name).read_text()
                         for name in names}
            for name, source in originals.items():
                (views / name).write_text(source)
            source = (ROOT / "script/check_accessibility.sh").read_text()
            helpers = source.split("\nrequire_literal \\\n", 1)[0]
            start = source.index("# editor_toolbar_focus_contract_begin")
            end = source.index("# editor_toolbar_focus_contract_end", start)
            gate = scripts / "check_accessibility.sh"
            gate.write_text(helpers + "\n" + source[start:end])

            def run_gate():
                return subprocess.run(["bash", str(gate)], capture_output=True, text=True)

            result = run_gate()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for name, literal in (
                (names[0], ".buttonStyle(MarkdownEditorCompactToolbarButtonStyle())"),
                (names[1], "MarkdownEditorToolbarChrome("),
                (names[1], "isFocused: isFocused"),
                (names[1], "isFocused && isEnabled ? 2"),
            ):
                with self.subTest(missing_focus_contract=literal):
                    (views / name).write_text(originals[name].replace(literal, "RemovedFocusContract"))
                    self.assertNotEqual(run_gate().returncode, 0)
                    (views / name).write_text(originals[name])

    def test_accessibility_history_contract_rejects_missing_or_misplaced_calls(self):
        with tempfile.TemporaryDirectory(prefix="repopress-accessibility-contract-") as directory:
            fixture = Path(directory)
            scripts = fixture / "script"
            scripts.mkdir()
            history = fixture / "Sources/PersonalSitePublisherMac/Views/Publishing/ReleaseHistoryDetailView.swift"
            history.parent.mkdir(parents=True)
            for name in ("ReleaseHistoryDetailView.swift", "ReleaseHistoryRecordCardSection.swift"):
                shutil.copy2(ROOT / "Sources/PersonalSitePublisherMac/Views/Publishing" / name,
                             history.parent / name)
            original = history.read_text()
            gate = scripts / "check_accessibility.sh"
            # Exercise the actual scoped shell/Python contract without letting
            # unrelated current-worktree failures mask either mutation.
            source = (ROOT / "script/check_accessibility.sh").read_text()
            helpers = source.split("\nrequire_literal \\\n", 1)[0]
            start = source.index('release_history_file="Sources/')
            end = source.index("\nPY\n", start) + len("\nPY\n")
            gate.write_text(helpers + "\n" + source[start:end])

            def run_gate():
                return subprocess.run(["bash", str(gate)], capture_output=True, text=True)

            result = run_gate()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for literal, message in (
                ("releaseActionCommandDisclosure(item)", "release command details must remain in the record row"),
                ("DisclosureGroup(", "AssertionError"),
            ):
                for preserve_global_literal in (False, True):
                    with self.subTest(literal=literal, preserve_global_literal=preserve_global_literal):
                        self.assertIn(literal, original)
                        mutation = original.replace(literal, "RemovedContract(")
                        if preserve_global_literal:
                            mutation += "\n// Unrelated global occurrence: " + literal + "\n"
                        history.write_text(mutation)
                        result = run_gate()
                        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.assertIn(message, result.stderr)
            history.write_text(original)

    def test_accessibility_writing_progress_contract_rejects_disconnected_or_unlocalized_values(self):
        with tempfile.TemporaryDirectory(prefix="repopress-list-progress-contract-") as directory:
            fixture = Path(directory)
            scripts = fixture / "script"
            scripts.mkdir()
            relative_path = "Sources/PersonalSitePublisherMac/Views/Editor/WritingDraftList.swift"
            writing_list = fixture / relative_path
            writing_list.parent.mkdir(parents=True)
            original = (ROOT / relative_path).read_text()
            gate_source = (ROOT / "script/check_accessibility.sh").read_text()
            helpers = gate_source.split("\nrequire_literal \\\n", 1)[0]
            start = gate_source.index('writing_draft_list_file="Sources/')
            end = gate_source.index("\nPYCONTRACT\n", start) + len("\nPYCONTRACT\n")
            gate = scripts / "check_accessibility.sh"
            gate.write_text(helpers + "\n" + gate_source[start:end])

            def run_gate():
                return subprocess.run(["bash", str(gate)], capture_output=True, text=True)

            # Formatting and extraction names are not the localization contract.
            for source in (
                original,
                original.replace("draftListAccessibilityValue", "localizedListProgress")
                .replace("String(localized:", "String(\n      localized:")
                .replace("private var localizedListProgress: String {", "private var localizedListProgress: String {\n    return"),
                original.replace(
                    ".accessibilityValue(draftListAccessibilityValue)",
                    '.accessibilityValue(String(localized: "已显示 \\(paginatedDrafts.count) 篇，共 \\(filteredDraftCount) 篇"))',
                ),
            ):
                with self.subTest(valid_refactor=source != original):
                    writing_list.write_text(source)
                    result = run_gate()
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

            mutations = [
                (
                    'String(localized: "已显示 \\(paginatedDrafts.count) 篇，共 \\(filteredDraftCount) 篇")',
                    'String("已显示 \\(paginatedDrafts.count) 篇，共 \\(filteredDraftCount) 篇")',
                    "writing list progress must use localized visible and total counts",
                ),
                (
                    ".accessibilityValue(draftListAccessibilityValue)",
                    "",
                    "writing list progress must use localized visible and total counts",
                ),
                (
                    'String(localized: "当前显示 \\(paginatedDrafts.count) 篇，共 \\(filteredDraftCount) 篇")',
                    'String("当前显示 \\(paginatedDrafts.count) 篇，共 \\(filteredDraftCount) 篇")',
                    "writing list pagination progress must use localized visible and total counts",
                ),
                (
                    'String(localized: "每次再显示最多 \\(draftPageStep) 篇文章")',
                    'String("每次再显示最多 \\(draftPageStep) 篇文章")',
                    "writing list pagination hint must localize the page size",
                ),
                (
                    '      loadMoreDrafts()\n',
                    '      removedPaginationAction()\n',
                    "writing list pagination button must load more drafts",
                ),
                (
                    '.accessibilityLabel("显示更多文章")',
                    '',
                    "writing list pagination button must retain its accessible label",
                ),
                (
                    "    draftListBase\n",
                    '    Text("Disconnected list")\n',
                    "writing list accessibility must remain attached to the rendered list",
                ),
            ]
            for old, replacement, message in mutations:
                with self.subTest(missing_contract=message):
                    self.assertIn(old, original)
                    mutated = original.replace(old, replacement, 1)
                    # An unrelated occurrence cannot substitute for the actual
                    # list/control that lost its localization or wiring.
                    mutated += "\n// Unrelated global occurrence: " + old.replace("\n", " ") + "\n"
                    writing_list.write_text(mutated)
                    result = run_gate()
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn(message, result.stderr)
            for member in ("draftListBase", "recencySectionedDraftListContent", "folderDraftListContent"):
                with self.subTest(disconnected_pagination_member=member):
                    before, body = original.split("var " + member + ": some View {", 1)
                    body, after = body.split("\n  }", 1)
                    self.assertIn("loadMoreDraftsButton", body)
                    body = body.replace("loadMoreDraftsButton", "removedPaginationButton")
                    writing_list.write_text(before + "var " + member + ": some View {" + body + "\n  }" + after)
                    result = run_gate()
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn("writing list pagination must remain reachable in " + member, result.stderr)

    def test_publish_execution_history_keeps_pending_remote_results_reachable(self):
        history_view = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Publishing"
            / "ReleaseHistoryDetailView.swift"
        ).read_text()
        execution_section = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Publishing"
            / "PublishExecutionHistorySection.swift"
        ).read_text()
        observation_facade = (
            ROOT
            / "Sources/PublishingWorkbenchCore/Stores"
            / "FocusedStoreObservationFacades.swift"
        ).read_text()

        self.assertIn("PublishExecutionHistorySection(", history_view)
        self.assertIn("records: store.publishExecutionRecords", history_view)
        self.assertIn("$executionRecords", observation_facade)
        self.assertIn("$0.plan.target.profileID == activeProfileID", execution_section)
        self.assertIn("Array(matching.prefix(5))", execution_section)
        self.assertIn("state.needsVerification", execution_section)
        self.assertIn("await store.verifyPublishExecution(record.id)", execution_section)
        self.assertIn("本次发布的目标与文件", execution_section)
        self.assertIn("执行过程", execution_section)
        self.assertIn("record.plan.target.siteName", execution_section)
        self.assertIn("record.plan.target.apiBaseURL", execution_section)
        self.assertIn("store.isRemoteRepositoryPublishing", execution_section)
        self.assertIn("结果未知，请核对远端结果后再重试。", execution_section)

    def test_article_publish_repair_keeps_article_issues_out_of_site_navigation(self):
        core_policy = (
            ROOT
            / "Sources/PublishingDomainContracts"
            / "PublishReadinessContracts.swift"
        ).read_text()
        content_view = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Workspace"
            / "ContentView.swift"
        ).read_text()
        publishing_presentation = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Workspace"
            / "ContentView+PublishingPresentation.swift"
        ).read_text()
        repair_bar = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Workspace"
            / "ArticlePublishRepairBar.swift"
        ).read_text()
        inspector_tabs = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Workspace"
            / "ArticleInspectorPresentationState.swift"
        ).read_text()

        self.assertIn("public enum ArticlePublishRepairRoutePolicy", core_policy)
        self.assertIn("case article(PublishReadinessTarget)", core_policy)
        self.assertIn("return .writing", core_policy)
        self.assertIn("return .sync", core_policy)
        self.assertIn("case .body, .metadata, .images, .seo:", core_policy)
        self.assertIn("ArticlePublishRepairRoutePolicy.route(for: target)", publishing_presentation)
        self.assertIn("ArticlePublishRepairSession", content_view)
        self.assertIn("returnToPublishChecks(from: repairSession)", content_view)
        self.assertIn("publishSession.refreshDraftChecks(", publishing_presentation)
        self.assertIn("await store.runPreflight(for: draftID)", publishing_presentation)
        self.assertIn("await store.refreshPublishPreview(for: draftID)", publishing_presentation)
        self.assertNotIn("store.runPreflight()", publishing_presentation)
        self.assertIn("section: .writing", content_view)
        self.assertIn("article-publish-repair-return", repair_bar)
        self.assertIn("重新生成当前文章的发布预览，不会自动发布", repair_bar)
        self.assertIn("return [.metadata, .seo, .images, .knowledge]", inspector_tabs)

    def test_workspace_navigation_keeps_five_direct_primary_routes(self):
        core_models = (
            ROOT / "Sources/PublishingDomainContracts/WorkspaceRouteContracts.swift"
        ).read_text()
        descriptor = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Workspace"
            / "WorkspaceNavigationRouteDescriptor.swift"
        ).read_text()
        full_rail = (
            ROOT
            / "Sources/PersonalSitePublisherMac/Views/Workspace"
            / "WorkspaceRailView.swift"
        ).read_text()
        localizations = json.loads(
            (ROOT / "Sources/PersonalSitePublisherMac/Resources/Localizable.xcstrings").read_text()
        )["strings"]

        self.assertIn("public enum WorkspaceSection", core_models)
        self.assertIn("static let primarySections", descriptor)
        visibility = (
            ROOT / "Sources/PersonalSitePublisherMac/Support/WorkspaceModuleVisibility.swift"
        ).read_text()
        self.assertIn("WorkspaceNavigationRouteDescriptor.primarySections.filter(allows)", visibility)
        self.assertIn("let sections = moduleVisibility.primarySections", full_rail)
        self.assertIn(
            "sections.filter { $0.rawValue == pinned } + sections.filter { $0.rawValue != pinned }",
            full_rail,
        )
        self.assertIn("ForEach(ordered) { section in", full_rail)
        self.assertIn("sectionButton(section)", full_rail)
        self.assertIn('Button("置顶工作区")', full_rail)
        self.assertIn('Button("取消置顶")', full_rail)
        self.assertIn(
            '.accessibilityIdentifier("workspace-sidebar-\\(section.rawValue)")',
            full_rail,
        )
        layout_mode = (
            ROOT / "Sources/PersonalSitePublisherMac/Support/WorkbenchLayoutMode.swift"
        ).read_text()
        self.assertIn("primaryNavigationRailWidth: CGFloat = 62", layout_mode)
        self.assertIn("WorkbenchLayoutMode.primaryNavigationRailWidth", full_rail)
        self.assertFalse(
            (
                ROOT
                / "Sources/PersonalSitePublisherMac/Views/Workspace"
                / "WorkspaceCompactNavigationRail.swift"
            ).exists()
        )
        self.assertNotIn("WorkspaceArea", descriptor)
        self.assertNotIn("workspace-sidebar-area-", full_rail)

        for key in [
            "workspace.rss",
            "workspace.library",
            "workspace.sync",
            "workspace.contentHealth",
            "workspace.writing",
        ]:
            with self.subTest(localization_key=key):
                self.assertIn(key, localizations)
                self.assertIn("en", localizations[key]["localizations"])
                self.assertIn("zh-Hans", localizations[key]["localizations"])
        self.assertIn("displayNameLocalizationKey", descriptor)

    def test_primary_actions_and_secondary_disclosure_contract(self):
        with tempfile.TemporaryDirectory(prefix="repopress-ui-contract-") as directory:
            fixture = Path(directory)
            views = fixture / "Sources/PersonalSitePublisherMac/Views"
            shutil.copytree(ROOT / "Sources/PersonalSitePublisherMac/Views", views)
            scripts = fixture / "script"
            scripts.mkdir()
            gate = scripts / "check_ui_product_contract.sh"
            shutil.copy2(ROOT / "script/check_ui_product_contract.sh", gate)
            overview = views / "Repository/RepositoryWorkspaceOverviewSections.swift"
            original = overview.read_text()
            primary_actions = views / "Repository/RepositoryWorkspacePrimaryActions.swift"
            original_primary_actions = primary_actions.read_text()

            def run_gate():
                return subprocess.run(["bash", str(gate)], capture_output=True, text=True)

            self.assertEqual(run_gate().returncode, 0, "Current secondary disclosure must be permitted")
            disclosure_style = views / "Workspace/WorkbenchDisclosureGroupStyle.swift"
            original_style = disclosure_style.read_text()
            for missing_contract in [
                '.accessibilityIdentifier(toggleIdentifier)',
                '.accessibilityValue(configuration.isExpanded',
                'configuration.isExpanded.toggle()',
            ]:
                with self.subTest(missing_disclosure_contract=missing_contract):
                    disclosure_style.write_text(original_style.replace(missing_contract, ""))
                    self.assertNotEqual(run_gate().returncode, 0)
            disclosure_style.write_text(original_style)
            prefix, primary = original.split("  private var repositoryOverviewPrimaryColumn", 1)

            def mutate_primary(old, new):
                return prefix + "  private var repositoryOverviewPrimaryColumn" + primary.replace(old, new, 1)

            mutations = {
                "folded primary": mutate_primary(
                    "      repositoryScanProgress\n", "      DisclosureGroup { repositoryScanProgress } label: { Text(\"Hidden\") }\n"
                ),
                "missing direct publish": mutate_primary("      onlinePublishCenterSection\n", ""),
                "missing disclosure identity": original.replace('"repository-section-more-tools"', '"lost-more-tools"'),
            }
            for label, source in mutations.items():
                with self.subTest(label=label):
                    self.assertNotEqual(source, original, "Fixture mutation must actually modify the source")
                    overview.write_text(source)
                    result = run_gate()
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            overview.write_text(original)
            self.assertIn('repository-primary-actions', original_primary_actions)
            primary_actions.write_text(
                original_primary_actions.replace('repository-action-select-folder', 'missing-action', 1)
            )
            self.assertNotEqual(run_gate().returncode, 0, "extracted repository actions must remain covered")
            primary_actions.write_text(original_primary_actions)
            history = views / "Publishing/ReleaseHistoryDetailView.swift"
            original_history = history.read_text()
            self.assertIn("releaseActionCommandDisclosure(item)", original_history)
            self.assertIn("DisclosureGroup(", original_history)
            self.assertIn('@State private var expandedCommandActionIDs: Set<String> = []', original_history)
            self.assertIn('.accessibilityIdentifier("release-action-\\(item.id)-advanced-commands")', original_history)
            for label, mutation in {
                "missing command disclosure": original_history.replace(
                    "private func releaseActionCommandDisclosure(_ item: ReleaseLedgerActionItem) -> some View {\n    DisclosureGroup(",
                    "private func releaseActionCommandDisclosure(_ item: ReleaseLedgerActionItem) -> some View {\n    VStack(",
                    1,
                ),
                "missing command accessibility identity": original_history.replace(
                    '.accessibilityIdentifier("release-action-\\(item.id)-advanced-commands")', "", 1
                ),
                "hidden main record actions": original_history.replace("releaseActionButtons(item, entry: entry)", "", 1),
                "folded main record row": original_history.replace(
                    "private func releaseActionRow(_ item: ReleaseLedgerActionItem) -> some View {\n    VStack(",
                    "private func releaseActionRow(_ item: ReleaseLedgerActionItem) -> some View {\n    DisclosureGroup {\n      VStack(",
                    1,
                ),
            }.items():
                with self.subTest(label=label):
                    self.assertNotEqual(mutation, original_history, "Mutation must change the target section")
                    history.write_text(mutation)
                    self.assertNotEqual(run_gate().returncode, 0, label)
            history.write_text(original_history)

            state = views / "Shared/WorkbenchStateView.swift"
            original_state = state.read_text()
            self.assertIn(".frame(minHeight: 120)", original_state)
            compact = original_state.split("case .compactPane:", 1)[1].split("case .inline:", 1)[0]
            self.assertNotIn("maxHeight:", compact)
            state.write_text(original_state.replace(".frame(minHeight: 120)", ".frame(minHeight: 120, maxHeight: 140)", 1))
            self.assertNotEqual(run_gate().returncode, 0, "compact pane maximum height must be rejected")
            state.write_text(original_state)


if __name__ == "__main__":
    unittest.main()
