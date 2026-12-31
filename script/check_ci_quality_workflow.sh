#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$ROOT_DIR/.github/workflows/quality.yml"
TOOLING_WORKFLOW="$ROOT_DIR/.github/workflows/tooling.yml"
SHARED_SWIFT_WORKFLOW="$ROOT_DIR/.github/workflows/shared-swift-core.yml"
PUBLIC_QUALITY_WORKFLOW="$ROOT_DIR/script/public-repository/quality.yml"
ACCESSIBILITY_RUNTIME_GATE="$ROOT_DIR/script/check_accessibility_runtime.sh"
RELEASE_CHECKS="$ROOT_DIR/script/release_checks.json"
CHECKOUT_ACTION="actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
UPLOAD_ARTIFACT_ACTION="actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9"

fail() {
  echo "CI quality workflow gate: $*" >&2
  exit 1
}

[[ -f "$WORKFLOW" ]] || fail "missing .github/workflows/quality.yml"
[[ -f "$TOOLING_WORKFLOW" ]] || fail "missing .github/workflows/tooling.yml"
[[ -f "$SHARED_SWIFT_WORKFLOW" ]] || fail "missing .github/workflows/shared-swift-core.yml"
[[ -f "$PUBLIC_QUALITY_WORKFLOW" ]] || fail "missing script/public-repository/quality.yml"
[[ -f "$ACCESSIBILITY_RUNTIME_GATE" ]] || fail "missing script/check_accessibility_runtime.sh"
[[ -f "$RELEASE_CHECKS" ]] || fail "missing script/release_checks.json"
grep -Eq '^[[:space:]]*push:' "$WORKFLOW" || fail "quality workflow must run on pushes"
grep -Fq -- '- main' "$WORKFLOW" || fail "quality workflow push trigger must be limited to main"
grep -Fq -- '- "v*"' "$WORKFLOW" \
  || fail "quality workflow must run the release layer for version tags"
grep -Eq '^[[:space:]]*push:' "$TOOLING_WORKFLOW" \
  || fail "release tooling must run for version tags"
grep -Fq -- '- "v*"' "$TOOLING_WORKFLOW" \
  || fail "release tooling push trigger must be limited to version tags"
if grep -Eq '^[[:space:]]*branches:' "$TOOLING_WORKFLOW"; then
  fail "path-heavy release tooling must not run on branch pushes"
fi
grep -Eq '^[[:space:]]*pull_request:' "$WORKFLOW" || fail "workflow must run on pull requests"
grep -Eq '^[[:space:]]*schedule:' "$WORKFLOW" \
  || fail "workflow must run on a scheduled nightly release cadence"
grep -Fq 'cron: "30 1 * * *"' "$WORKFLOW" \
  || fail "nightly release cadence must remain fixed at 01:30 UTC"
grep -Eq '^[[:space:]]*workflow_dispatch:' "$WORKFLOW" || fail "workflow must support manual runs"
grep -Fq 'risk_level:' "$WORKFLOW" \
  || fail "manual quality runs must expose a risk-level selector"
for risk_level in quick pr release; do
  grep -Fq -- "- $risk_level" "$WORKFLOW" \
    || fail "manual quality risk selector must include: $risk_level"
done
quality_concurrency="$(sed -n '/^concurrency:/,/^jobs:/p' "$WORKFLOW")"
grep -Fq 'github.event_name' <<<"$quality_concurrency" \
  || fail "quality concurrency must isolate different event types"
grep -Fq 'github.event.inputs.risk_level' <<<"$quality_concurrency" \
  || fail "quality concurrency must isolate different manual risk layers"
tooling_concurrency="$(sed -n '/^concurrency:/,/^jobs:/p' "$TOOLING_WORKFLOW")"
grep -Fq 'github.event_name' <<<"$tooling_concurrency" \
  || fail "release-tooling concurrency must isolate different event types"
grep -Fq 'contents: read' "$WORKFLOW" || fail "workflow token permissions must be read-only"
grep -Fq 'contents: read' "$TOOLING_WORKFLOW" \
  || fail "release-tooling workflow token permissions must be read-only"
for workflow in "$WORKFLOW" "$TOOLING_WORKFLOW" "$SHARED_SWIFT_WORKFLOW" "$ROOT_DIR/script/public-repository/quality.yml"; do
  if grep -Eq 'DEVELOPER_DIR:.*Xcode_[0-9]' "$workflow"; then
    fail "use the runner-selected Xcode instead of a version-specific path"
  fi
  grep -Fq "cancel-in-progress: \${{ github.event_name == 'pull_request' }}" "$workflow" \
    || fail "only superseded pull requests may be cancelled"
  awk '/uses: actions\/upload-artifact@/ { pending++ } /retention-days: 14$/ { pending-- } END { exit pending != 0 }' "$workflow" \
    || fail "each uploaded artifact must have bounded retention"
done
if grep -Eq '"(Sources|Tests|UITests)/\*\*"' "$TOOLING_WORKFLOW"; then
  fail "product-only changes must not trigger tooling self-tests"
fi
grep -Fq 'ShareExtension/**' "$TOOLING_WORKFLOW" \
  || fail "release-tooling workflow must trigger on ShareExtension changes"
grep -Fq 'ShortcutExtension/**' "$TOOLING_WORKFLOW" \
  || fail "release-tooling workflow must trigger on ShortcutExtension changes"
for shared_workflow in \
  "$ROOT_DIR/.github/workflows/shared-contracts.yml" \
  "$ROOT_DIR/.github/workflows/shared-dotnet-core.yml" \
  "$SHARED_SWIFT_WORKFLOW"; do
  [[ -f "$shared_workflow" ]] || fail "missing shared workflow: $(basename "$shared_workflow")"
  grep -Eq '^concurrency:' "$shared_workflow" \
    || fail "$(basename "$shared_workflow") must declare a concurrency group"
  grep -Fq "uses: $CHECKOUT_ACTION" "$shared_workflow" \
    || fail "$(basename "$shared_workflow") must pin actions/checkout to the approved commit"
  if grep -Eq 'runs-on:[[:space:]]*(ubuntu|windows)-latest|-[[:space:]]*(ubuntu|windows)-latest' "$shared_workflow"; then
    fail "$(basename "$shared_workflow") must pin runner versions instead of floating *-latest labels"
  fi
done
if grep -Fq 'safari-web-extension-packager' "$WORKFLOW" \
  || grep -Fq 'safari-web-extension-packager' "$TOOLING_WORKFLOW"; then
  fail "CI still requires the removed Safari extension packager"
fi
for workflow_path in "$WORKFLOW" "$TOOLING_WORKFLOW" "$PUBLIC_QUALITY_WORKFLOW"; do
  grep -Fq "uses: $CHECKOUT_ACTION" "$workflow_path" \
    || fail "$(basename "$workflow_path") must pin actions/checkout to the approved commit"
  grep -Fq "uses: $UPLOAD_ARTIFACT_ACTION" "$workflow_path" \
    || fail "$(basename "$workflow_path") must pin actions/upload-artifact to the approved commit"
done
for workflow_path in "$WORKFLOW" "$TOOLING_WORKFLOW" "$PUBLIC_QUALITY_WORKFLOW" \
  "$ROOT_DIR/.github/workflows/shared-contracts.yml" "$ROOT_DIR/.github/workflows/shared-dotnet-core.yml" \
  "$SHARED_SWIFT_WORKFLOW"; do
  grep -Eq '^  contents:[[:space:]]+read[[:space:]]*$' "$workflow_path" \
    || fail "$(basename "$workflow_path") must limit repository contents to read access"
  if grep -Eq ':[[:space:]]*write(-all)?([[:space:],}]|$)' "$workflow_path"; then
    fail "$(basename "$workflow_path") must not grant write access"
  fi
  while IFS= read -r uses_line; do
    [[ "$uses_line" =~ @[0-9a-f]{40}([[:space:]]+#[[:space:]]*.*)?$ ]] \
      || fail "$(basename "$workflow_path") contains an unpinned third-party action: $uses_line"
  done < <(grep -E '^[[:space:]-]*uses:[[:space:]]+[A-Za-z0-9_.-]+/' "$workflow_path" || true)
done
grep -Fq 'runs-on: macos-15' "$WORKFLOW" || fail "workflow must use a macOS runner"
grep -Fq 'timeout-minutes:' "$WORKFLOW" || fail "workflow must have a job timeout"
grep -Fq 'timeout-minutes: 25' \
  < <(sed -n '/^  quality-quick:/,/^  quality-coverage:/p' "$WORKFLOW") \
  || fail "pull-request quick lane must keep a bounded independent timeout"
grep -Fq 'timeout-minutes: 45' \
  < <(sed -n '/^  quality-coverage:/,/^  quality-build:/p' "$WORKFLOW") \
  || fail "scheduled and manual coverage lane must keep its independent timeout"
grep -Fq 'timeout-minutes: 35' \
  < <(sed -n '/^  quality-build:/,/^  quality-runtime:/p' "$WORKFLOW") \
  || fail "pull-request build lane must keep a bounded independent timeout"
grep -Fq 'timeout-minutes: 75' \
  < <(sed -n '/^  quality-runtime:/,/^  quality:/p' "$WORKFLOW") \
  || fail "release runtime lane must reserve enough time for the complete UI suite"
grep -Fq 'timeout-minutes: 45' \
  < <(sed -n '/^  release-performance:/,$p' "$WORKFLOW") \
  || fail "release performance lane must tolerate hosted-runner variance"
for required_lane in quality-quick quality-coverage quality-build public-snapshot-boundary; do
  grep -Fq -- "- $required_lane" \
    < <(sed -n '/^  quality:/,/^  release-performance:/p' "$WORKFLOW") \
    || fail "final quality check must depend on $required_lane"
done
grep -Fq 'runs-on: ubuntu-24.04' \
  < <(sed -n '/^  quality:/,/^  release-performance:/p' "$WORKFLOW") \
  || fail "final quality aggregation must use the lightweight Linux runner"
grep -Fq 'name: Require every PR quality lane' "$WORKFLOW" \
  || fail "final quality check must fail closed when any independent lane fails"
for required_lane in quality-quick quality-coverage quality-runtime release-performance public-snapshot-boundary; do
  grep -Fq -- "- $required_lane" \
    < <(sed -n '/^  release-quality:/,$p' "$WORKFLOW") \
    || fail "final release check must depend on $required_lane"
done
grep -Fq 'name: Require every release quality lane' "$WORKFLOW" \
  || fail "final release check must fail closed when any release lane fails"
grep -Fq './script/check_release_gate.sh' "$WORKFLOW" \
  || fail "workflow must invoke the shared release gate"
ci_quality_manifest_line="$(grep -F '"id":"ci-quality","title":"GitHub Actions quality workflow"' "$RELEASE_CHECKS" || true)"
[[ -n "$ci_quality_manifest_line" ]] \
  || fail "the release manifest must retain the CI workflow contract"
if grep -Fq '"groups":["quick"]' <<<"$ci_quality_manifest_line"; then
  fail "the path-triggered CI workflow contract must not rerun inside every quick gate"
fi
grep -Fq 'bash script/check_ci_quality_workflow.sh' "$TOOLING_WORKFLOW" \
  || fail "release-tooling CI must execute the workflow contract directly"
grep -Fq 'fetch-depth: 0' "$TOOLING_WORKFLOW" \
  || fail "tooling dependency selection needs the PR comparison history"
grep -Fq 'if [[ "$GITHUB_EVENT_NAME" == "pull_request" ]]; then' "$TOOLING_WORKFLOW" \
  || fail "tooling dependency selection must be limited to pull requests"
grep -Fq 'tooling_selection+=(--changed-from "$TOOLING_DIFF_BASE")' "$TOOLING_WORKFLOW" \
  || fail "tooling selection must use the event PR base"
grep -Fq '"${tooling_selection[@]}"' "$TOOLING_WORKFLOW" \
  || fail "tooling selection arguments must reach the shared runner"
grep -Fq "if: github.event_name == 'push' && startsWith(github.ref, 'refs/heads/')" "$WORKFLOW" \
  || fail "main pushes must use a dedicated quick-only job"
pr_build_lane_body="$(sed -n '/^  quality-build:/,/^  quality-runtime:/p' "$WORKFLOW")"
grep -Fq "github.event_name == 'pull_request'" <<<"$pr_build_lane_body" \
  || fail "PR distribution build lane must run for pull requests"
grep -Fq "github.event.inputs.risk_level == 'pr'" <<<"$pr_build_lane_body" \
  || fail "PR distribution builds must be available only in the PR risk layer"
if grep -Fq "github.event_name == 'schedule'" <<<"$pr_build_lane_body"; then
  fail "PR distribution build lane must not duplicate nightly release execution"
fi
tag_push_condition="github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')"
for tag_lane in public-snapshot-boundary quality-quick quality-coverage quality-runtime release-performance release-quality; do
  tag_lane_body="$(sed -n "/^  $tag_lane:/,/^  [a-z]/p" "$WORKFLOW")"
  grep -Fq "$tag_push_condition" <<<"$tag_lane_body" \
    || fail "$tag_lane must run for version-tag pushes without treating tag dispatches as releases"
done
for nightly_lane in public-snapshot-boundary quality-quick quality-coverage quality-runtime release-performance; do
  nightly_lane_body="$(sed -n "/^  $nightly_lane:/,/^  [a-z]/p" "$WORKFLOW")"
  grep -Fq "github.event_name == 'schedule'" <<<"$nightly_lane_body" \
    || fail "$nightly_lane must run for the fixed nightly release schedule"
done
nightly_release_body="$(sed -n '/^  nightly-release-quality:/,$p' "$WORKFLOW")"
grep -Fq "always() && github.event_name == 'schedule'" <<<"$nightly_release_body" \
  || fail "nightly release aggregation must run even when a lane fails"
for required_lane in quality-quick quality-coverage quality-runtime release-performance public-snapshot-boundary; do
  grep -Fq -- "- $required_lane" <<<"$nightly_release_body" \
    || fail "nightly release check must depend on $required_lane"
done
if grep -Fq 'quality-build' <<<"$nightly_release_body"; then
  fail "nightly release aggregation must not require the PR distribution build lane"
fi
grep -Fq 'name: Require every nightly release quality lane' "$WORKFLOW" \
  || fail "nightly release check must fail closed when any lane fails"
grep -Fq '[[ "$PUBLIC_SNAPSHOT_RESULT" == "success" ]] || exit 1' \
  < <(sed -n '/^  release-quality:/,/^  nightly-release-quality:/p' "$WORKFLOW") \
  || fail "release check must enforce public-snapshot-boundary status"
grep -Fq '[[ "$PUBLIC_SNAPSHOT_RESULT" == "success" ]] || exit 1' <<<"$nightly_release_body" \
  || fail "nightly release check must enforce public-snapshot-boundary status"
for release_lane in quality-runtime release-performance; do
  release_lane_body="$(sed -n "/^  $release_lane:/,/^  [a-z]/p" "$WORKFLOW")"
  grep -Fq "github.event.inputs.risk_level == 'release'" <<<"$release_lane_body" \
    || fail "$release_lane must run only for manual release risk"
done
for deterministic_language_setting in \
  'name: Configure deterministic test language' \
  'defaults write NSGlobalDomain AppleLanguages -array "zh-Hans"' \
  'defaults write NSGlobalDomain AppleLocale "zh_CN"'; do
  setting_count="$(grep -Fc "$deterministic_language_setting" "$WORKFLOW" || true)"
  [[ "$setting_count" -eq 5 ]] \
    || fail "main push, PR code lanes, and release runtime must configure deterministic Simplified Chinese tests"
done
grep -Fq -- '--quick' "$WORKFLOW" \
  || fail "workflow must run the shared quick gate"
grep -Fq -- '--check swift-coverage' "$WORKFLOW" \
  || fail "scheduled, version-tag, and manual deep runs must enforce measured Swift coverage"
quick_lane_body="$(sed -n '/^  quality-quick:/,/^  quality-coverage:/p' "$WORKFLOW")"
grep -Fq "SWIFT_TEST_ENABLE_COVERAGE: \${{ github.event_name == 'pull_request' && '1' || '0' }}" \
  <<<"$quick_lane_body" \
  || fail "quality-quick must enable coverage instrumentation only for pull requests"
pr_coverage_step="$(awk '
  /^      - name: Enforce PR Swift coverage from the completed test run$/ { found=1 }
  found {
    if ($0 ~ /^      - name:/ && $0 !~ /Enforce PR Swift coverage from the completed test run/) exit
    print
  }
' <<<"$quick_lane_body")"
[[ -n "$pr_coverage_step" ]] || fail "quality-quick must define a PR coverage step"
[[ "$(grep -Fc "if: github.event_name == 'pull_request'" <<<"$pr_coverage_step" || true)" -eq 1 ]] \
  || fail "quality-quick PR coverage step must be gated exactly to pull requests"
grep -Fq 'SWIFT_COVERAGE_TEST_RESULT: .build/swift-test-shards/result.json' <<<"$pr_coverage_step" \
  || fail "PR coverage must consume the existing Swift shard result"
grep -Fq 'SWIFT_COVERAGE_REQUIRE_DIFF_BASE: "1"' <<<"$pr_coverage_step" \
  || fail "PR coverage must require an explicit diff base"
grep -Fq -- '--check swift-coverage' <<<"$pr_coverage_step" \
  || fail "PR coverage step must invoke the Swift coverage check"
if grep -Eq 'continue-on-error:|\|\|[[:space:]]*true' <<<"$pr_coverage_step"; then
  fail "PR coverage step must fail closed without ignored errors"
fi
grep -Fq -- '--result-json .build/pr-coverage-gate-result.json' <<<"$pr_coverage_step" \
  || fail "PR coverage must write its independent result"
grep -Fq -- '--summary-markdown .build/pr-coverage-gate-summary.md' <<<"$pr_coverage_step" \
  || fail "PR coverage must write its independent summary"
quick_step_line="$(grep -n 'Run quick quality gate (Swift 6 strict test inventory compilation and module boundaries)' <<<"$quick_lane_body" | head -n1 | cut -d: -f1)"
test_step_line="$(grep -n 'Build strictly and run complete test inventory' <<<"$quick_lane_body" | head -n1 | cut -d: -f1)"
[[ -n "$quick_step_line" && -n "$test_step_line" && "$test_step_line" -gt "$quick_step_line" ]] \
  || fail "complete behavior test gate must follow the lightweight quick gate"
coverage_step_line="$(grep -n 'Enforce PR Swift coverage from the completed test run' <<<"$quick_lane_body" | head -n1 | cut -d: -f1)"
[[ -n "$test_step_line" && -n "$coverage_step_line" && "$coverage_step_line" -gt "$test_step_line" ]] \
  || fail "PR coverage step must follow the complete behavior test run"
grep -Fq "github.event_name == 'pull_request' && github.event.pull_request.base.sha || (github.event_name == 'push' && github.event.before) || 'HEAD^'" \
  <<<"$quick_lane_body" \
  || fail "quality-quick must define an explicit event-specific coverage diff base"
coverage_lane_body="$(sed -n '/^  quality-coverage:/,/^  quality-build:/p' "$WORKFLOW")"
grep -Fq 'SWIFT_COVERAGE_REQUIRE_DIFF_BASE: "1"' <<<"$coverage_lane_body" \
  || fail "independent coverage lane must require an explicit diff base"
coverage_trigger="$(sed -n '/^    if:/,/^    runs-on:/p' <<<"$coverage_lane_body")"
if grep -Fq "github.event_name == 'pull_request'" <<<"$coverage_trigger"; then
  fail "PRs must not repeat the complete behavior suite in the coverage lane"
fi
grep -Fq "github.event.inputs.risk_level != 'quick'" <<<"$coverage_trigger" \
  || fail "manual PR and release runs must retain the coverage lane"
pr_aggregation_body="$(sed -n '/^  quality:/,/^  release-performance:/p' "$WORKFLOW")"
grep -Fq "COVERAGE_EXPECTED: \${{ github.event_name == 'pull_request' && 'skipped' || 'success' }}" \
  <<<"$pr_aggregation_body" \
  || fail "only automatic PR runs may expect skipped coverage"
grep -Fq '[[ "$COVERAGE_RESULT" == "$COVERAGE_EXPECTED" ]]' <<<"$pr_aggregation_body" \
  || fail "PR aggregation must reject unexpected coverage failures or skips"
if grep -E '^[[:space:]]*\[\[ .*_RESULT' "$WORKFLOW" | grep -Fv '|| exit 1' >/dev/null; then
  fail "quality result assertions must exit explicitly on failure across Bash versions"
fi
if grep -Fq 'swift6-migration' "$WORKFLOW"; then
  fail "workflow must not retain a duplicate standalone Swift 6 migration lane"
fi
grep -Fq 'Swift 6 strict test inventory compilation and module boundaries' "$WORKFLOW" \
  || fail "quick workflow must identify the authoritative Swift 6 test inventory build"
for lane in main-push-quick quality-quick quality-coverage; do
  grep -Fq 'SWIFT_TEST_WARNINGS_AS_ERRORS: "1"' < <(sed -n "/^  $lane:/,/^  [a-z]/p" "$WORKFLOW") \
    || fail "$lane must enforce strict compilation"
done
swift_tests_manifest_line="$(grep -F '"id":"swift-tests"' "$RELEASE_CHECKS" || true)"
[[ -n "$swift_tests_manifest_line" ]] \
  || fail "the release manifest must retain Swift test evidence"
for swift_tests_evidence in \
  'one authoritative compilation covers every manifest production and test target in Package.swift Swift 6 language modes with complete concurrency checking and warnings as errors; coverage inventory reuses the instrumented build'; do
  grep -Fq "$swift_tests_evidence" <<<"$swift_tests_manifest_line" \
    || fail "Swift tests must retain authoritative Swift 6 evidence: $swift_tests_evidence"
done
for full_test_check in swift-tests test-isolation-tests; do
  full_test_manifest_line="$(grep -F "\"id\":\"$full_test_check\"" "$RELEASE_CHECKS" || true)"
  [[ -n "$full_test_manifest_line" ]] || fail "release manifest must retain $full_test_check"
  if grep -Eq '"groups":\[[^]]*"quick"' <<<"$full_test_manifest_line"; then
    fail "lightweight quick mode must not include $full_test_check"
  fi
done
swift_strict_manifest_line="$(grep -F '"id":"swift-strict-build"' "$RELEASE_CHECKS" || true)"
[[ -n "$swift_strict_manifest_line" ]] \
  || fail "the release manifest must retain the targeted strict-build command"
if grep -Fq '"groups":["quick"]' <<<"$swift_strict_manifest_line"; then
  fail "quick mode must use the Swift test inventory build instead of a duplicate strict build"
fi
grep -Fq '"swift-strict-build"' < <(sed -n '/"direct": \[/,/\],/p' "$RELEASE_CHECKS") \
  || fail "targeted strict build must remain available to the direct release profile"
for swift6_evidence in \
  '.build/swift-module-boundaries.json' \
  '.build/swift-test-shards/'; do
  grep -Fq "$swift6_evidence" "$WORKFLOW" \
    || fail "workflow must retain Swift 6 evidence: $swift6_evidence"
done
grep -Fq -- '--summary-markdown .build/quality-gate-summary.md' "$WORKFLOW" \
  || fail "quality workflow must produce a readable quick-gate summary"
grep -Fq -- '--summary-markdown .build/distribution-gate-summary.md' "$WORKFLOW" \
  || fail "quality workflow must produce a readable distribution summary"
grep -Fq 'name: quality-quick-result' "$WORKFLOW" \
  || fail "quick quality lane must upload independent evidence"
grep -Fq 'name: quality-coverage-result' "$WORKFLOW" \
  || fail "coverage lane must upload independent evidence"
grep -Fq 'name: quality-build-result' "$WORKFLOW" \
  || fail "PR build lane must upload independent evidence"
grep -Fq 'name: release-runtime-result' "$WORKFLOW" \
  || fail "release runtime lane must upload independent evidence"
grep -Fq 'GITHUB_STEP_SUMMARY' "$WORKFLOW" \
  || fail "quality workflow must publish its readable summary"
swift_test_artifact_count="$(grep -Fc '.build/swift-test-shards/' "$WORKFLOW" || true)"
[[ "$swift_test_artifact_count" -eq 3 ]] \
  || fail "main-push and pull-request quality artifacts plus PR coverage input must retain Swift test shard evidence"
[[ "$(grep -Fc '.build/swift-format-result.json' "$WORKFLOW" || true)" -eq 2 ]] \
  || fail "main-push and pull-request quick artifacts must retain Swift format JSON"
[[ "$(grep -Fc '.build/swift-format-lint.log' "$WORKFLOW" || true)" -eq 2 ]] \
  || fail "main-push and pull-request quick artifacts must retain Swift format logs"
[[ "$(grep -Fc '.build/swift-coverage-result.json' "$WORKFLOW" || true)" -eq 2 ]] \
  || fail "PR and independent coverage artifacts must retain the measured Swift coverage result"
grep -Fq "github.event_name == 'pull_request' && github.event.pull_request.base.sha || (github.event_name == 'push' && github.event.before) || 'HEAD^'" \
  <<<"$coverage_lane_body" \
  || fail "independent coverage lane must define an explicit event-specific diff base"
public_quality_workflow="$ROOT_DIR/script/public-repository/quality.yml"
[[ -f "$public_quality_workflow" ]] || fail "missing public repository quality workflow"
public_quality_workflow_body="$(cat "$public_quality_workflow")"
grep -Fq "SWIFT_TEST_ENABLE_COVERAGE: \${{ github.event_name == 'pull_request' && '1' || '0' }}" \
  "$public_quality_workflow" \
  || fail "public PR quality workflow must enable coverage instrumentation"
grep -Fq 'name: Enforce PR Swift coverage from the completed test run' "$public_quality_workflow" \
  || fail "public PR quality workflow must consume coverage after its test run"
grep -Fq 'SWIFT_COVERAGE_TEST_RESULT: .build/swift-test-shards/result.json' "$public_quality_workflow" \
  || fail "public PR coverage must consume the existing Swift shard result"
grep -Fq 'SWIFT_COVERAGE_REQUIRE_DIFF_BASE: "1"' "$public_quality_workflow" \
  || fail "public PR coverage must require an explicit diff base"
public_pr_coverage_step="$(awk '
  /^      - name: Enforce PR Swift coverage from the completed test run$/ { found=1 }
  found {
    if ($0 ~ /^      - name:/ && $0 !~ /Enforce PR Swift coverage from the completed test run/) exit
    print
  }
' "$public_quality_workflow")"
[[ -n "$public_pr_coverage_step" ]] || fail "public quality workflow must define a PR coverage step"
[[ "$(grep -Fc "if: github.event_name == 'pull_request'" <<<"$public_pr_coverage_step" || true)" -eq 1 ]] \
  || fail "public PR coverage step must be gated exactly to pull requests"
grep -Fq -- '--check swift-coverage' <<<"$public_pr_coverage_step" \
  || fail "public PR coverage step must invoke the Swift coverage check"
if grep -Eq 'continue-on-error:|\|\|[[:space:]]*true' <<<"$public_pr_coverage_step"; then
  fail "public PR coverage step must fail closed without ignored errors"
fi
# All automatic source lanes must explicitly compose the full behavior suite.
# Keep this separate from --quick so local quick checks stay lightweight.
require_behavior_gate() {
  local lane_name="$1" lane_body="$2" behavior_step
  behavior_step="$(awk '
    /^      - name: Build strictly and run complete test inventory$/ { found=1 }
    found {
      if ($0 ~ /^      - name:/ && $0 !~ /Build strictly and run complete test inventory/) exit
      print
    }
  ' <<<"$lane_body")"
  [[ "$(grep -Fc '      - name: Build strictly and run complete test inventory' <<<"$lane_body" || true)" -eq 1 ]] \
    || fail "$lane_name must run the complete behavior inventory exactly once"
  grep -Fq './script/check_release_gate.sh' <<<"$behavior_step" \
    || fail "$lane_name behavior suite must use the shared release gate"
  [[ "$(grep -Fc -- '--check swift-tests' <<<"$behavior_step" || true)" -eq 1 ]] \
    || fail "$lane_name must explicitly select swift-tests"
  if [[ "$lane_name" == quality-quick ]]; then
    local selection="        if: github.event_name == 'pull_request' || (github.event_name == 'workflow_dispatch' && github.event.inputs.risk_level == 'quick')"
    [[ "$(grep -Fxc "$selection" <<<"$behavior_step")" == 1 ]] || fail "unexpected quick behavior selection"
    behavior_step="$(grep -Fvx "$selection" <<<"$behavior_step")"
    grep -Fq -- '--check swift-tests' <<<"$coverage_lane_body" || fail "deep coverage must run complete tests"
    grep -Fq -- 'SWIFT_TEST_WARNINGS_AS_ERRORS: "1"' <<<"$coverage_lane_body" || fail "deep builds must be strict"
  fi
  if grep -Eq '^[[:space:]]*if:|continue-on-error:|\|\|[[:space:]]*true|--quick|--skip|--filter|--changed-from' <<<"$behavior_step"; then
    fail "$lane_name complete behavior gate must run unconditionally and fail closed"
  fi
  for evidence_path in .build/behavior-gate-result.json .build/behavior-gate-summary.md; do
    [[ "$(grep -Fc "$evidence_path" <<<"$lane_body" || true)" -ge 2 ]] \
      || fail "$lane_name must write and retain behavior gate evidence: $evidence_path"
    grep -Fq "$evidence_path" <<<"$(sed -n '/uses: actions\/upload-artifact/,$p' <<<"$lane_body")" \
      || fail "$lane_name must upload behavior gate evidence: $evidence_path"
  done
}
main_quick_lane_body="$(sed -n '/^  main-push-quick:/,/^  public-snapshot-boundary:/p' "$WORKFLOW")"
require_behavior_gate main-push-quick "$main_quick_lane_body"
require_behavior_gate quality-quick "$quick_lane_body"
require_behavior_gate public-source "$public_quality_workflow_body"
main_quick_line="$(grep -n 'Run main push quick gate' <<<"$main_quick_lane_body" | head -n1 | cut -d: -f1)"
main_test_line="$(grep -n 'Build strictly and run complete test inventory' <<<"$main_quick_lane_body" | head -n1 | cut -d: -f1)"
[[ -n "$main_quick_line" && -n "$main_test_line" && "$main_test_line" -gt "$main_quick_line" ]] \
  || fail "main push behavior suite must follow the lightweight quick gate"
public_quick_line="$(grep -n 'Verify source quality' "$public_quality_workflow" | head -n1 | cut -d: -f1)"
public_test_line="$(grep -n 'Build strictly and run complete test inventory' "$public_quality_workflow" | head -n1 | cut -d: -f1)"
[[ -n "$public_quick_line" && -n "$public_test_line" && "$public_test_line" -gt "$public_quick_line" ]] \
  || fail "public behavior suite must follow source quality checks"
public_coverage_line="$(grep -n 'Enforce PR Swift coverage from the completed test run' "$public_quality_workflow" | head -n1 | cut -d: -f1)"
[[ -n "$public_test_line" && -n "$public_coverage_line" && "$public_coverage_line" -gt "$public_test_line" ]] \
  || fail "public PR coverage step must follow the complete test run"
grep -Fq "github.event_name == 'pull_request' && github.event.pull_request.base.sha || (github.event_name == 'push' && github.event.before) || 'HEAD^'" \
  "$public_quality_workflow" \
  || fail "public quality workflow must define an explicit event-specific diff base"
[[ "$(grep -Fc '.build/*.diagnostics/' "$WORKFLOW" || true)" -eq 7 ]] \
  || fail "every quality release-gate artifact must retain bounded failure diagnostics"
grep -Fq '.build/*.diagnostics/' "$TOOLING_WORKFLOW" \
  || fail "release-tooling artifacts must retain bounded failure diagnostics"
pr_build_body="$(sed -n '/^  quality-build:/,/^  quality-runtime:/p' "$WORKFLOW")"
release_runtime_body="$(sed -n '/^  quality-runtime:/,/^  quality:/p' "$WORKFLOW")"
for runtime_contract in \
  'RELEASE_ARTIFACT_MANIFEST: ${{ github.workspace }}/.build/release-artifact-manifest.json' \
  'bash script/check_ui_runtime.sh --launch' \
  'WORKBENCH_XCUI_APP_PATH="$PWD/dist/RepoPress Studio.app"' \
  'bash script/check_accessibility_runtime.sh --non-screenshot-regression' \
  'env -u RELEASE_GATE_PROFILE bash script/check_accessibility_runtime.sh' \
  'WORKBENCH_XCUI_RETRY_FAILURES: 1'; do
  grep -Fq "$runtime_contract" <<<"$release_runtime_body" \
    || fail "release runtime lane must retain UI contract: $runtime_contract"
  if grep -Fq "$runtime_contract" <<<"$pr_build_body"; then
    fail "PR build lane must not run release-only UI contract: $runtime_contract"
  fi
done
for retry_argument in \
  '-retry-tests-on-failure' \
  '-test-iterations 2' \
  '-test-repetition-relaunch-enabled YES'; do
  grep -Fq -- "$retry_argument" "$ACCESSIBILITY_RUNTIME_GATE" \
    || fail "accessibility runtime retry must include: $retry_argument"
done
grep -Fq 'name: release-ui-smoke-result' "$WORKFLOW" \
  || fail "release workflow must retain UI smoke logs and test evidence"
for release_check in direct-release-package-path ui-runtime ui-product-contract swift-release-build; do
  grep -Fq -- "--check $release_check" <<<"$pr_build_body" \
    || fail "PR build lane must exercise distribution check: $release_check"
  grep -Fq -- "--check $release_check" <<<"$release_runtime_body" \
    || fail "release runtime lane must exercise distribution check: $release_check"
done
for package_lane in "$pr_build_body" "$release_runtime_body"; do
  source_line="$(grep -nF -- './script/check_release_gate.sh --check ui-product-contract' <<<"$package_lane" | head -n1 | cut -d: -f1)"
  package_line="$(grep -nF -- '--check ui-runtime' <<<"$package_lane" | head -n1 | cut -d: -f1)"
  [[ -n "$source_line" && "$source_line" -lt "$package_line" ]] \
    || fail "standalone UI source contract must pass before packaging starts"
done
grep -Fq 'ui runtime artifact gate' "$ROOT_DIR/script/check_ui_runtime.sh" \
  || fail "UI runtime gate must identify the packaged-artifact responsibility"
grep -Fq 'ui product-contract gate' "$ROOT_DIR/script/check_ui_product_contract.sh" \
  || fail "UI product-contract gate must identify the static source-contract responsibility"
grep -Fq 'release_artifact_manifest.py' "$ROOT_DIR/script/check_swift_release_build.sh" \
  || fail "Swift Release gate must consume the shared artifact manifest"
if grep -Fq 'swift build' "$ROOT_DIR/script/check_ui_runtime.sh"; then
  fail "UI runtime artifact gate must delegate build/package work to build_and_run"
fi
grep -Fq -- '--summary-markdown .build/tooling-gate-summary.md' "$TOOLING_WORKFLOW" \
  || fail "release-tooling workflow must summarize tooling self-tests"
grep -Fq 'GITHUB_STEP_SUMMARY' "$TOOLING_WORKFLOW" \
  || fail "release-tooling workflow must publish its readable summary"

if grep -Fq 'brew install ripgrep' "$PUBLIC_QUALITY_WORKFLOW"; then
  fail "public quality workflow must not depend on Homebrew ripgrep installation"
fi
grep -Fq -- '--check browser-workbench' <<<"$quick_lane_body" \
  || fail "quality-quick on macOS must run --check browser-workbench to cover Darwin native modules"
grep -Fq -- '--check browser-workbench' <<<"$(sed -n '/^  build-and-test:/,$p' "$PUBLIC_QUALITY_WORKFLOW")" \
  || fail "public macOS build-and-test job must run --check browser-workbench to cover Darwin native modules"
for public_check in \
  ui-product-contract \
  accessibility-static \
  repository-source-boundary \
  build-version \
  shared-repopress-source-lock \
  signing-identity-consistency; do
  grep -Fq -- "--check $public_check" "$PUBLIC_QUALITY_WORKFLOW" \
    || fail "public quality workflow must run --check $public_check"
done
if grep -Eq '(github_pat_|ghp_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{20,}|Authorization:[[:space:]]*Bearer)' \
  "$WORKFLOW" "$TOOLING_WORKFLOW" "$PUBLIC_QUALITY_WORKFLOW"; then
  fail "workflow contains token-like content"
fi

echo "CI quality workflow gate: one instrumented PR behavior-suite run with mandatory reused coverage, explicit comparison bases, scheduled/version-tag/manual deep coverage, strict/module-boundary/Release-build checks, release runtime/performance/UI, fail-closed aggregators, pinned actions, read-only permissions, summaries, and evidence verified"
