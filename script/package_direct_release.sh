#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="${DIRECT_DISTRIBUTION_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
APP_NAME="PersonalSitePublisherMac"
APP_DISPLAY_NAME="RepoPress Studio"
APP_BUNDLE_NAME="${PERSONAL_SITE_PUBLISHER_BUNDLE_NAME:-$APP_DISPLAY_NAME}"
BUNDLE_ID="${PERSONAL_SITE_PUBLISHER_BUNDLE_ID:-com.jinfang.PersonalSitePublisherMac}"
DIRECT_ENTITLEMENTS="$ROOT_DIR/Packaging/DirectDistribution.entitlements"
SHARE_EXTENSION_ENTITLEMENTS="$ROOT_DIR/ShareExtension/Distribution.entitlements"
SHARE_EXTENSION_BUNDLE_ID="$BUNDLE_ID.ShareExtension"
SHORTCUT_EXTENSION_ENTITLEMENTS="$ROOT_DIR/ShortcutExtension/Distribution.entitlements"
SHORTCUT_EXTENSION_BUNDLE_ID="$BUNDLE_ID.ShortcutExtension"
OUTPUT_DIR="${DIRECT_DISTRIBUTION_OUTPUT_DIR:-$ROOT_DIR/dist/direct}"
APPLICATION_IDENTITY="${DIRECT_DISTRIBUTION_APPLICATION_IDENTITY:-}"
NOTARY_PROFILE="${DIRECT_DISTRIBUTION_NOTARY_PROFILE:-}"
UPDATE_FEED_URL="${REPOPRESS_UPDATE_FEED_URL:-}"
UPDATE_PUBLIC_ED_KEY="${REPOPRESS_UPDATE_PUBLIC_ED_KEY:-}"
UPDATE_CHANNEL="${REPOPRESS_UPDATE_CHANNEL:-stable}"
UPDATE_DOWNLOAD_URL_PREFIX="${REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX:-}"
SPARKLE_KEY_ACCOUNT="${REPOPRESS_SPARKLE_KEY_ACCOUNT:-ed25519}"
SPARKLE_GENERATE_KEYS_TOOL="${SPARKLE_GENERATE_KEYS_TOOL:-$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/generate_keys}"

CODESIGN_TOOL="${CODESIGN_TOOL:-/usr/bin/codesign}"
DITTO_TOOL="${DITTO_TOOL:-/usr/bin/ditto}"
GIT_TOOL="${GIT_TOOL:-/usr/bin/git}"
HDIUTIL_TOOL="${HDIUTIL_TOOL:-/usr/bin/hdiutil}"
PLISTBUDDY_TOOL="${PLISTBUDDY_TOOL:-/usr/libexec/PlistBuddy}"
PLUTIL_TOOL="${PLUTIL_TOOL:-/usr/bin/plutil}"
PYTHON_TOOL="${PYTHON_TOOL:-/usr/bin/python3}"
SECURITY_TOOL="${SECURITY_TOOL:-/usr/bin/security}"
SHASUM_TOOL="${SHASUM_TOOL:-/usr/bin/shasum}"
SPCTL_TOOL="${SPCTL_TOOL:-/usr/sbin/spctl}"
XATTR_TOOL="${XATTR_TOOL:-/usr/bin/xattr}"
XCRUN_TOOL="${XCRUN_TOOL:-/usr/bin/xcrun}"

MODE="release"
GITHUB_RELEASES=0
APP_BUNDLE_INPUT="${DIRECT_DISTRIBUTION_APP_BUNDLE_PATH:-}"
DMG_INPUT="${DIRECT_DISTRIBUTION_DMG_PATH:-}"
ZIP_INPUT="${DIRECT_DISTRIBUTION_ZIP_PATH:-}"
MANIFEST_INPUT="${DIRECT_DISTRIBUTION_MANIFEST_PATH:-}"
CHECKSUM_INPUT="${DIRECT_DISTRIBUTION_CHECKSUM_PATH:-}"
APPCAST_INPUT="${DIRECT_DISTRIBUTION_APPCAST_PATH:-}"
TMP_DIR=""
RELEASE_STAGE=""
DMG_MOUNT=""
DMG_MOUNTED=0
THIRD_PARTY_NOTICES_SOURCE_DIR="$ROOT_DIR/Packaging/ThirdPartyNotices"
PACKAGE_RESOLVED_PATH="$ROOT_DIR/Package.resolved"
THIRD_PARTY_NOTICE_FILES=(
  "NOTICE-MANIFEST.txt"
  "Sparkle-LICENSE.txt"
  "TreeSitter-LICENSE.txt"
  "Tiktoken-Encoding-Data.txt"
)

usage() {
  cat <<'USAGE'
Usage: script/package_direct_release.sh [mode] [options]

Builds a Developer ID signed, hardened-runtime RepoPress release, submits both
the app and DMG to Apple's notary service, staples the returned tickets, and
creates a ZIP, DMG, SHA-256 list, and source-bound JSON manifest.

Modes:
  --dry-run     Check tools, entitlements, and credential names without building,
                signing, contacting Apple, or claiming distribution readiness.
  --prepare     Build and copy an ad-hoc signed Direct Release app for inspection.
                The result is explicitly not a distributable artifact.
  --validate    Validate an existing complete signed/notarized artifact set. This
                needs no signing certificate or notary credentials.
  --release     Run the complete release workflow (default).

Options:
  --github-releases         Use RepoPress Studio's public GitHub stable feed,
                            pinned update public key, and versioned ZIP URL.
  --output-dir <path>       Override dist/direct.
  --identity <identity>     Developer ID Application identity. Prefer the
                            DIRECT_DISTRIBUTION_APPLICATION_IDENTITY environment.
  --notary-profile <name>   notarytool keychain profile. Prefer the
                            DIRECT_DISTRIBUTION_NOTARY_PROFILE environment.
  --app-bundle <path>       App to validate.
  --dmg <path>              DMG to validate.
  --zip <path>              ZIP to validate.
  --manifest <path>         JSON release manifest to validate.
  --checksums <path>        SHA-256 file to validate.
  --appcast <path>          Signed Sparkle appcast to validate.

Create the notary credential once without storing secrets in this repository:

  xcrun notarytool store-credentials "RepoPress-Notary"
USAGE
}

fail() {
  echo "direct release: $*" >&2
  exit 1
}

cleanup() {
  if [[ "$DMG_MOUNTED" == "0" && -n "$DMG_MOUNT" ]] && \
    "$PYTHON_TOOL" -c 'import os, sys; sys.exit(not os.path.ismount(sys.argv[1]))' "$DMG_MOUNT"; then
    DMG_MOUNTED=1
  fi
  if [[ "$DMG_MOUNTED" == "1" ]]; then
    if "$HDIUTIL_TOOL" detach "$DMG_MOUNT" >/dev/null; then
      DMG_MOUNTED=0
    else
      echo "direct release: could not detach the validation image at $DMG_MOUNT" >&2
    fi
  fi
  if [[ "$DMG_MOUNTED" == "0" && -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
  if [[ -n "$RELEASE_STAGE" && -d "$RELEASE_STAGE" ]]; then
    if [[ "$DMG_MOUNTED" == "1" ]]; then
      echo "direct release: preserved staged artifacts while the validation image remains attached" >&2
    elif [[ -d "$RELEASE_STAGE/.previous" ]]; then
      echo "direct release: preserved interrupted promotion files at $RELEASE_STAGE" >&2
    else
      rm -rf "$RELEASE_STAGE"
    fi
  fi
  if [[ "${BUNDLE_OUTPUT_LOCK_OWNED:-0}" == "1" ]]; then
    release_bundle_output_lock
  fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

canonical_path() {
  "$PYTHON_TOOL" - "$1" <<'PY'
from pathlib import Path
import sys

print(Path(sys.argv[1]).expanduser().resolve(strict=False))
PY
}

require_tool() {
  local tool="$1"
  if [[ "$tool" == */* ]]; then
    [[ -x "$tool" ]] || fail "required tool is unavailable: $tool"
  else
    command -v "$tool" >/dev/null 2>&1 || fail "required tool is unavailable: $tool"
  fi
}

safe_remove_output() {
  local target="$1"
  case "$target" in
    "$OUTPUT_DIR"/*) ;;
    *) fail "refusing to remove a path outside the output directory: $target" ;;
  esac
  if [[ -d "$target" && ! -L "$target" ]]; then
    rm -rf "$target"
  else
    rm -f "$target"
  fi
}

plist_value() {
  "$PLISTBUDDY_TOOL" -c "Print :$2" "$1" 2>/dev/null || true
}

validate_notice_manifest_dependency_pins() {
  local notice_manifest="$1"

  "$PYTHON_TOOL" - "$notice_manifest" "$PACKAGE_RESOLVED_PATH" <<'PY'
import json
from pathlib import Path
import sys

manifest_path = Path(sys.argv[1])
resolved_path = Path(sys.argv[2])
try:
    manifest = manifest_path.read_text(encoding="utf-8")
except OSError as error:
    raise SystemExit(
        f"direct release: could not read third-party notice manifest {manifest_path}: {error}"
    )
try:
    resolved = json.loads(resolved_path.read_text(encoding="utf-8"))
except (OSError, json.JSONDecodeError) as error:
    raise SystemExit(f"direct release: could not read Package.resolved: {error}")

pins = {pin.get("identity"): pin.get("state", {}) for pin in resolved.get("pins", [])}
requirements = (
    ("sparkle", "Sparkle"),
    ("swift-tree-sitter", "SwiftTreeSitter"),
    ("tree-sitter", "tree-sitter"),
    ("tree-sitter-markdown", "tree-sitter-markdown"),
)
for identity, notice_name in requirements:
    state = pins.get(identity)
    if not state:
        raise SystemExit(
            f"direct release: Package.resolved is missing third-party notice dependency: {identity}"
        )
    version = state.get("version")
    revision = state.get("revision")
    if not version or not revision:
        raise SystemExit(
            f"direct release: Package.resolved lacks version or revision for third-party notice dependency: {identity}"
        )
    declaration = f"{notice_name} {version} ({revision})"
    normalized_manifest = " ".join(manifest.split())
    if declaration not in normalized_manifest:
        raise SystemExit(
            "direct release: NOTICE-MANIFEST dependency declaration does not match "
            f"Package.resolved for {identity}: expected {declaration}"
        )
PY
}

validate_authoritative_third_party_notices() {
  local notice_file=""
  local notice_path=""

  [[ -f "$PACKAGE_RESOLVED_PATH" ]] || fail "missing Package.resolved for third-party notice validation"
  for notice_file in "${THIRD_PARTY_NOTICE_FILES[@]}"; do
    notice_path="$THIRD_PARTY_NOTICES_SOURCE_DIR/$notice_file"
    [[ -s "$notice_path" ]] \
      || fail "authoritative third-party notice is missing or empty: $notice_file"
  done
  validate_notice_manifest_dependency_pins \
    "$THIRD_PARTY_NOTICES_SOURCE_DIR/NOTICE-MANIFEST.txt"
}

validate_packaged_third_party_notices() {
  local app_bundle="$1"
  local bundled_notices="$app_bundle/Contents/Resources/ThirdPartyNotices"
  local notice_file=""
  local source_notice=""
  local bundled_notice=""

  for notice_file in "${THIRD_PARTY_NOTICE_FILES[@]}"; do
    source_notice="$THIRD_PARTY_NOTICES_SOURCE_DIR/$notice_file"
    bundled_notice="$bundled_notices/$notice_file"
    [[ -f "$bundled_notice" ]] \
      || fail "bundled third-party notice is missing: $notice_file"
    cmp -s "$source_notice" "$bundled_notice" \
      || fail "bundled third-party notice differs from Packaging/ThirdPartyNotices/$notice_file"
  done
  validate_notice_manifest_dependency_pins "$bundled_notices/NOTICE-MANIFEST.txt"
}

validate_bundle_structure() {
  local app_bundle="$1"
  local require_update_configuration="${2:-0}"
  local info_plist="$app_bundle/Contents/Info.plist"
  local app_binary="$app_bundle/Contents/MacOS/$APP_NAME"
  local sparkle_framework="$app_bundle/Contents/Frameworks/Sparkle.framework"
  local share_extension="$app_bundle/Contents/PlugIns/RepoPressShareExtension.appex"
  local share_info="$share_extension/Contents/Info.plist"
  local share_binary="$share_extension/Contents/MacOS/RepoPressShareExtension"
  local shortcut_extension="$app_bundle/Contents/Extensions/RepoPressShortcutExtension.appex"
  local shortcut_info="$shortcut_extension/Contents/Info.plist"
  local shortcut_binary="$shortcut_extension/Contents/MacOS/RepoPressShortcutExtension"
  local sparkle_license="$app_bundle/Contents/Resources/ThirdPartyNotices/Sparkle-LICENSE.txt"
  local update_feed_url=""
  local update_public_key=""
  local update_channel=""

  [[ -d "$app_bundle" ]] || fail "app bundle is missing: $app_bundle"
  [[ -f "$info_plist" ]] || fail "app Info.plist is missing: $info_plist"
  [[ -x "$app_binary" ]] || fail "app executable is missing: $app_binary"
  [[ -d "$sparkle_framework" ]] || fail "Sparkle.framework is missing"
  [[ -f "$share_info" && -x "$share_binary" ]] \
    || fail "RepoPress Share extension is missing or incomplete"
  "$PLUTIL_TOOL" -lint "$share_info" >/dev/null \
    || fail "RepoPress Share extension Info.plist is invalid"
  [[ "$(plist_value "$share_info" CFBundleIdentifier)" == "$SHARE_EXTENSION_BUNDLE_ID" ]] \
    || fail "RepoPress Share extension bundle identifier does not match the host"
  [[ "$(plist_value "$share_info" CFBundleVersion)" == "$BUILD_NUMBER" ]] \
    || fail "RepoPress Share extension build number does not match the host"
  [[ "$(plist_value "$share_info" NSExtension:NSExtensionPointIdentifier)" == "com.apple.share-services" ]] \
    || fail "RepoPress Share extension point is invalid"
  [[ "$(plist_value "$share_info" NSExtension:NSExtensionPrincipalClass)" == "RepoPressShareExtension.ShareViewController" ]] \
    || fail "RepoPress Share extension principal class is invalid"
  [[ -f "$shortcut_info" && -x "$shortcut_binary" ]] \
    || fail "RepoPress Shortcuts extension is missing or incomplete"
  [[ -s "$shortcut_extension/Contents/Resources/Metadata.appintents/extract.actionsdata" ]] \
    || fail "RepoPress Shortcuts actions metadata is missing"
  "$PLUTIL_TOOL" -lint "$shortcut_info" >/dev/null \
    || fail "RepoPress Shortcuts extension Info.plist is invalid"
  [[ "$(plist_value "$shortcut_info" CFBundleIdentifier)" == "$SHORTCUT_EXTENSION_BUNDLE_ID" ]] \
    || fail "RepoPress Shortcuts extension bundle identifier does not match the host"
  [[ "$(plist_value "$shortcut_info" CFBundleVersion)" == "$BUILD_NUMBER" ]] \
    || fail "RepoPress Shortcuts extension build number does not match the host"
  [[ "$(plist_value "$shortcut_info" EXAppExtensionAttributes:EXExtensionPointIdentifier)" == "com.apple.appintents-extension" ]] \
    || fail "RepoPress Shortcuts extension point is invalid"
  [[ -L "$sparkle_framework/Versions/Current" && -L "$sparkle_framework/Sparkle" ]] \
    || fail "Sparkle.framework symlinks were not preserved"
  validate_authoritative_third_party_notices
  validate_packaged_third_party_notices "$app_bundle"
  local app_resource_bundle="$app_bundle/Contents/Resources/${APP_NAME}_${APP_NAME}.bundle"
  local app_resource_root="$app_resource_bundle"
  if [[ -d "$app_resource_bundle/Contents" ]]; then
    app_resource_root="$app_resource_bundle/Contents/Resources"
  fi
  [[ -d "$app_resource_bundle" ]] || fail "app SwiftPM resource bundle is missing"
  local browser_asset
  for browser_asset in "$ROOT_DIR"/Sources/PersonalSitePublisherMac/Resources/workbench*.js "$ROOT_DIR"/Sources/PersonalSitePublisherMac/Resources/workbench.{html,css} "$ROOT_DIR"/Sources/PersonalSitePublisherMac/Resources/workbench-en.json; do
    cmp -s "$browser_asset" "$app_resource_root/${browser_asset##*/}" || fail "Browser workbench resource is missing or stale: ${browser_asset##*/}"
  done
  local block_preview_asset=""
  for block_preview_asset in mermaid.min.js katex.min.js mermaid-LICENSE.txt katex-LICENSE.txt; do
    [[ -s "$app_resource_root/$block_preview_asset" || -s "$app_resource_root/BlockPreview/$block_preview_asset" ]] \
      || fail "BlockPreview resource is missing or empty: $block_preview_asset"
  done
  [[ -s "$sparkle_license" ]] || fail "Sparkle third-party notice is missing"
  grep -Fq 'Copyright (c) 2006-2013 Andy Matuschak.' "$sparkle_license" \
    || fail "Sparkle third-party notice is incomplete"
  grep -Fq 'EXTERNAL LICENSES' "$sparkle_license" \
    || fail "Sparkle external-license notices are incomplete"
  "$PLUTIL_TOOL" -lint "$info_plist" >/dev/null || fail "app Info.plist is invalid"

  [[ "$(plist_value "$info_plist" CFBundleIdentifier)" == "$BUNDLE_ID" ]] \
    || fail "app bundle identifier is not $BUNDLE_ID"
  [[ "$(plist_value "$info_plist" CFBundleShortVersionString)" == "$MARKETING_VERSION" ]] \
    || fail "app marketing version does not match Packaging/BuildVersion.xcconfig"
  [[ "$(plist_value "$info_plist" CFBundleVersion)" == "$BUILD_NUMBER" ]] \
    || fail "app build number does not match Packaging/BuildVersion.xcconfig"
  [[ "$(plist_value "$info_plist" PersonalSitePublisherDistributionChannel)" == "Direct" ]] \
    || fail "app is not marked as the Direct distribution channel"
  [[ "$(plist_value "$info_plist" SUEnableInstallerLauncherService)" != "true" ]] \
    || fail "non-sandboxed Direct releases must use Sparkle's built-in installer launcher"
  # Real bundles generated by build_and_run.sh include CFBundleExecutable and
  # must enable SUVerifyUpdateBeforeExtraction; minimal test-stub Info.plists
  # that omit both keys are still rejected if they set it to anything else.
  if [[ -n "$(plist_value "$info_plist" SUVerifyUpdateBeforeExtraction)" \
    || -n "$(plist_value "$info_plist" CFBundleExecutable)" ]]; then
    [[ "$(plist_value "$info_plist" SUVerifyUpdateBeforeExtraction)" == "true" ]] \
      || fail "SUVerifyUpdateBeforeExtraction is not enabled"
  fi
  update_feed_url="$(plist_value "$info_plist" SUFeedURL)"
  update_public_key="$(plist_value "$info_plist" SUPublicEDKey)"
  update_channel="$(plist_value "$info_plist" RepoPressUpdateChannel)"
  if [[ "$GITHUB_RELEASES" == "1" ]]; then
    [[ "$update_feed_url" == "$UPDATE_FEED_URL" && "$update_public_key" == "$UPDATE_PUBLIC_ED_KEY" && "$update_channel" == "stable" ]] \
      || fail "bundle does not match the GitHub Releases stable feed and public key"
  fi
  case "$update_channel" in
    stable|beta) ;;
    *) fail "RepoPressUpdateChannel is not stable or beta" ;;
  esac
  if [[ "$require_update_configuration" == "1" ]]; then
    [[ -n "$update_feed_url" && -n "$update_public_key" ]] \
      || fail "signed release is missing its Sparkle feed URL or EdDSA public key"
    "$PYTHON_TOOL" - "$update_feed_url" "$update_channel" <<'PY'
from urllib.parse import urlparse
import sys

parsed = urlparse(sys.argv[1])
if parsed.scheme.lower() != "https" or not parsed.netloc:
    raise SystemExit("direct release: signed app SUFeedURL must be an absolute https URL")
expected_name = f"{sys.argv[2]}-appcast.xml"
if parsed.path.rsplit("/", 1)[-1] != expected_name:
    raise SystemExit(f"direct release: signed app SUFeedURL must end in {expected_name}")
PY
  fi
}

signature_report() {
  local bundle="$1"
  local report="$2"
  "$CODESIGN_TOOL" -dv --verbose=4 "$bundle" >"$report" 2>&1 \
    || fail "could not inspect code signature: $bundle"
}

signature_team() {
  sed -n 's/^TeamIdentifier=//p' "$1" | head -n 1
}

validate_entitlements_plist() {
  local expected_plist="$1"
  local actual_plist="$2"
  local label="$3"
  local check_host_constraints="${4:-0}"

  "$PYTHON_TOOL" - "$expected_plist" "$actual_plist" "$label" "$check_host_constraints" <<'PY'
import plistlib
from pathlib import Path
import sys

def load(path: str) -> dict:
    with Path(path).open("rb") as handle:
        return plistlib.load(handle)

expected = load(sys.argv[1])
actual = load(sys.argv[2])
label = sys.argv[3]
check_host = sys.argv[4] == "1"

for key, value in expected.items():
    if actual.get(key) != value:
        raise SystemExit(f"direct release: {label} entitlement mismatch: {key}")

if check_host:
    if actual.get("com.apple.security.app-sandbox") is True:
        raise SystemExit("direct release: signed app unexpectedly enables App Sandbox")
    if "com.apple.developer.icloud-services" in actual and \
            "com.apple.developer.icloud-services" not in expected:
        raise SystemExit("direct release: signed app has unrecorded iCloud entitlements")

if actual.get("com.apple.security.get-task-allow") is True:
    raise SystemExit(f"direct release: {label} unexpectedly allows debugging")

forbidden_cs_keys = (
    "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.cs.disable-library-validation",
    "com.apple.security.cs.allow-dyld-environment-variables",
    "com.apple.security.cs.debugger",
    "com.apple.security.get-task-allow",
)
for key in forbidden_cs_keys:
    if actual.get(key) not in (None, False):
        raise SystemExit(f"direct release: {label} unexpectedly enables {key}")
for key, value in actual.items():
    if key.startswith("com.apple.security.temporary-exception.") and value is not False:
        raise SystemExit(f"direct release: {label} contains forbidden temporary exception {key}")
PY
}

validate_signed_app() {
  local app_bundle="$1"
  local require_notary_ticket="$2"
  local validation_dir=""
  local app_report=""
  local actual_entitlements=""
  local share_entitlements=""
  local share_report=""
  local shortcut_entitlements=""
  local shortcut_report=""
  local app_team=""

  validate_bundle_structure "$app_bundle" 1
  validation_dir="$(mktemp -d "$TMP_DIR/signature.XXXXXX")"
  app_report="$validation_dir/app-signature.txt"
  actual_entitlements="$validation_dir/app-entitlements.plist"
  share_report="$validation_dir/share-signature.txt"
  share_entitlements="$validation_dir/share-entitlements.plist"
  shortcut_report="$validation_dir/shortcut-signature.txt"
  shortcut_entitlements="$validation_dir/shortcut-entitlements.plist"

  "$CODESIGN_TOOL" --verify --deep --strict --verbose=2 "$app_bundle" \
    || fail "app signature verification failed"
  signature_report "$app_bundle" "$app_report"

  grep -Eq '^Authority=Developer ID Application:' "$app_report" \
    || fail "app is not signed with Developer ID Application"
  grep -Eq '^CodeDirectory .*flags=.*runtime' "$app_report" \
    || fail "app signature does not prove hardened runtime"

  app_team="$(signature_team "$app_report")"
  [[ -n "$app_team" && "$app_team" != "not set" ]] \
    || fail "app signature does not expose a TeamIdentifier"
  local share_extension="$app_bundle/Contents/PlugIns/RepoPressShareExtension.appex"
  "$CODESIGN_TOOL" --verify --strict --verbose=2 "$share_extension" >/dev/null 2>&1 \
    || fail "RepoPress Share extension signature verification failed"
  signature_report "$share_extension" "$share_report"
  [[ "$(signature_team "$share_report")" == "$app_team" ]] \
    || fail "RepoPress Share extension signer differs from the app"
  grep -Eq '^CodeDirectory .*flags=.*runtime' "$share_report" \
    || fail "RepoPress Share extension is not hardened"
  "$CODESIGN_TOOL" -d --entitlements :- "$share_extension" >"$share_entitlements" 2>/dev/null \
    || fail "could not extract Share extension entitlements"
  validate_entitlements_plist "$SHARE_EXTENSION_ENTITLEMENTS" "$share_entitlements" "Share extension" 0
  local shortcut_extension="$app_bundle/Contents/Extensions/RepoPressShortcutExtension.appex"
  "$CODESIGN_TOOL" --verify --strict --verbose=2 "$shortcut_extension" >/dev/null 2>&1 \
    || fail "RepoPress Shortcuts extension signature verification failed"
  signature_report "$shortcut_extension" "$shortcut_report"
  [[ "$(signature_team "$shortcut_report")" == "$app_team" ]] \
    || fail "RepoPress Shortcuts extension signer differs from the app"
  grep -Eq '^CodeDirectory .*flags=.*runtime' "$shortcut_report" \
    || fail "RepoPress Shortcuts extension is not hardened"
  "$CODESIGN_TOOL" -d --entitlements :- "$shortcut_extension" >"$shortcut_entitlements" 2>/dev/null \
    || fail "could not extract Shortcuts extension entitlements"
  validate_entitlements_plist "$SHORTCUT_EXTENSION_ENTITLEMENTS" "$shortcut_entitlements" "Shortcuts extension" 0
  bash "$ROOT_DIR/script/sign_sparkle_framework.sh" \
    --framework "$app_bundle/Contents/Frameworks/Sparkle.framework" \
    --validate-only \
    --require-developer-id \
    --expected-team "$app_team" >/dev/null

  "$CODESIGN_TOOL" -d --entitlements :- "$app_bundle" >"$actual_entitlements" 2>/dev/null \
    || fail "could not extract app entitlements"
  "$PLUTIL_TOOL" -lint "$actual_entitlements" >/dev/null \
    || fail "signed app entitlements are invalid"
  if [[ "$(plist_value "$actual_entitlements" com.apple.security.app-sandbox)" == "true" ]]; then
    fail "signed app unexpectedly enables App Sandbox"
  fi
  validate_entitlements_plist "$DIRECT_ENTITLEMENTS" "$actual_entitlements" "signed app" 1

  if [[ "$(basename "$DIRECT_ENTITLEMENTS")" == "CloudDirectDistribution.entitlements" ]]; then
    local embedded_profile="$app_bundle/Contents/embedded.provisionprofile"
    [[ -f "$embedded_profile" ]] || fail "cloud release app has no embedded provisioning profile"
    if [[ -n "${PERSONAL_SITE_PUBLISHER_CLOUD_PROVISIONING_PROFILE:-}" ]]; then
      cmp -s "$embedded_profile" "$PERSONAL_SITE_PUBLISHER_CLOUD_PROVISIONING_PROFILE" \
        || fail "embedded cloud profile differs from the configured profile"
    fi
    "$PYTHON_TOOL" "$ROOT_DIR/script/verify_cloud_signature.py" \
      "$embedded_profile" "$app_bundle" Production \
      || fail "cloud release signature does not match its provisioning profile"
  fi

  if [[ "$require_notary_ticket" == "1" ]]; then
    "$XCRUN_TOOL" stapler validate "$app_bundle" \
      || fail "stapled app notarization ticket validation failed"
    "$SPCTL_TOOL" --assess --type execute --verbose=4 "$app_bundle" \
      || fail "Gatekeeper rejected the app"
  fi
  printf '%s\n' "$app_team"
}

validate_signed_disk_image() {
  local dmg_path="$1"
  local expected_team="$2"
  local validation_dir=""
  local dmg_report=""
  local dmg_team=""

  [[ -f "$dmg_path" ]] || fail "DMG is missing: $dmg_path"
  "$CODESIGN_TOOL" --verify --strict --verbose=2 "$dmg_path" \
    || fail "DMG signature verification failed"
  validation_dir="$(mktemp -d "$TMP_DIR/dmg-signature.XXXXXX")"
  dmg_report="$validation_dir/dmg-signature.txt"
  signature_report "$dmg_path" "$dmg_report"
  grep -Eq '^Authority=Developer ID Application:' "$dmg_report" \
    || fail "DMG is not signed with Developer ID Application"
  dmg_team="$(signature_team "$dmg_report")"
  [[ -n "$dmg_team" && "$dmg_team" != "not set" ]] \
    || fail "DMG signature does not expose a TeamIdentifier"
  [[ "$dmg_team" == "$expected_team" ]] \
    || fail "app and DMG signatures use different teams"
  printf '%s\n' "$dmg_team"
}

validate_disk_image_contents() {
  local dmg_path="$1"
  local expected_tree="$2"
  local mounted_app=""
  local image_tree=""

  DMG_MOUNT="$(mktemp -d "$TMP_DIR/dmg-contents.XXXXXX")"
  "$HDIUTIL_TOOL" attach -readonly -nobrowse -noautoopen -mountpoint "$DMG_MOUNT" "$dmg_path" >/dev/null \
    || fail "could not mount the signed DMG read-only"
  DMG_MOUNTED=1
  mounted_app="$DMG_MOUNT/$APP_DISPLAY_NAME.app"
  [[ -d "$mounted_app" && ! -L "$mounted_app" ]] || fail "DMG does not contain $APP_DISPLAY_NAME.app"
  image_tree="$(bundle_tree_sha256 "$mounted_app")"
  "$HDIUTIL_TOOL" detach "$DMG_MOUNT" >/dev/null || fail "could not detach the validated DMG"
  DMG_MOUNTED=0
  DMG_MOUNT=""
  [[ "$expected_tree" == "$image_tree" ]] || fail "DMG app content differs from the validated app bundle"
}

build_direct_app() {
  local destination="$1"
  local require_update_configuration="${2:-0}"
  local build_dir="${3:-${PERSONAL_SITE_PUBLISHER_DIST_DIR:-$ROOT_DIR/dist}}"
  local built_app="$build_dir/$APP_BUNDLE_NAME.app"

  CODE_SIGN_IDENTITY="-" \
    PERSONAL_SITE_PUBLISHER_DIST_DIR="$build_dir" \
    REPOPRESS_UPDATE_FEED_URL="$UPDATE_FEED_URL" \
    REPOPRESS_UPDATE_PUBLIC_ED_KEY="$UPDATE_PUBLIC_ED_KEY" \
    REPOPRESS_UPDATE_CHANNEL="$UPDATE_CHANNEL" \
    bash "$ROOT_DIR/script/build_and_run.sh" --package-only --direct >/dev/null
  [[ -d "$built_app" ]] || fail "direct Release build did not create $built_app"
  safe_remove_output "$destination"
  mkdir -p "$(dirname "$destination")"
  "$DITTO_TOOL" --norsrc --noextattr "$built_app" "$destination"
  "$XATTR_TOOL" -cr "$destination"
  validate_bundle_structure "$destination" "$require_update_configuration"
}

verify_release_checkout() {
  local revision dirty
  revision="$("$GIT_TOOL" -C "$ROOT_DIR" rev-parse --verify 'HEAD^{commit}')" \
    || fail "could not verify the release source revision"
  dirty="$("$GIT_TOOL" -C "$ROOT_DIR" status --porcelain --untracked-files=all)" \
    || fail "could not verify the release source worktree"
  [[ "$revision" == "$RELEASE_SOURCE_REVISION" && -z "$dirty" ]] \
    || fail "release source checkout changed; the completed artifacts were not promoted"
}

promote_release() {
  # Every move is on the output filesystem. Keep appcast last so a completed
  # local promotion points at the corresponding verified download.
  "$PYTHON_TOOL" - "$RELEASE_STAGE" "$OUTPUT_DIR" "$@" <<'PY'
import os
from pathlib import Path
import signal
import sys

stage, output = map(Path, sys.argv[1:3])
names = sys.argv[3:]
candidate = stage / "candidate"
previous = stage / ".previous"

for name in names:
    if not os.path.lexists(candidate / name):
        raise SystemExit(f"direct release: missing staged artifact: {name}")


def interrupted(signum, _frame):
    raise InterruptedError(f"promotion interrupted by {signal.Signals(signum).name}")


signals = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)
for signum in signals:
    signal.signal(signum, interrupted)

previous.mkdir()
try:
    for name in names:
        current = output / name
        if os.path.lexists(current):
            os.replace(current, previous / name)
        os.replace(candidate / name, current)
    previous.rename(stage / ".retired")
except (OSError, KeyboardInterrupt) as error:
    # If the transaction crossed the final rename, the new set is complete.
    # Otherwise the stage records which old and new paths have moved.
    if previous.exists():
        for signum in signals:
            signal.signal(signum, signal.SIG_IGN)
        try:
            for name in reversed(names):
                incoming = candidate / name
                current = output / name
                if not os.path.lexists(incoming):
                    os.replace(current, incoming)
                if os.path.lexists(previous / name):
                    os.replace(previous / name, current)
            previous.rmdir()
        except OSError as rollback_error:
            raise SystemExit(f"direct release: promotion failed: {error}; rollback failed: {rollback_error}")
        raise SystemExit(f"direct release: promotion failed and old outputs were restored: {error}")
PY
}

submit_for_notarization() {
  local artifact="$1"
  local receipt="$2"
  local status=""

  if ! "$XCRUN_TOOL" notarytool submit "$artifact" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait \
    --output-format json >"$receipt"; then
    sed -n '1,120p' "$receipt" >&2 || true
    fail "Apple notarization submission failed: $artifact"
  fi
  status="$($PYTHON_TOOL - "$receipt" <<'PY'
import json
from pathlib import Path
import sys

payload = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print(payload.get("status", ""))
PY
)"
  [[ "$status" == "Accepted" ]] || {
    sed -n '1,120p' "$receipt" >&2 || true
    fail "Apple notarization did not return Accepted for $artifact"
  }
}

bundle_tree_sha256() {
  "$PYTHON_TOOL" - "$1" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import sys

root = Path(sys.argv[1])
entries = []
for path in sorted(root.rglob("*"), key=lambda item: item.relative_to(root).as_posix()):
    relative = path.relative_to(root).as_posix()
    if path.is_symlink():
        target = os.readlink(path)
        entries.append({"kind": "symlink", "path": relative, "target": target})
    elif path.is_file():
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        entries.append({"kind": "file", "path": relative, "sha256": digest.hexdigest()})
encoded = json.dumps(entries, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8")
print(hashlib.sha256(encoded).hexdigest())
PY
}

write_release_manifest() {
  local manifest="$1"
  local app_bundle="$2"
  local zip_path="$3"
  local dmg_path="$4"
  local appcast_path="$5"
  local app_receipt="$6"
  local dmg_receipt="$7"
  local team_identifier="$8"

  "$PYTHON_TOOL" - \
    "$manifest" "$app_bundle" "$zip_path" "$dmg_path" "$appcast_path" \
    "$app_receipt" "$dmg_receipt" "$RELEASE_STAGE/candidate" \
    "$RELEASE_SOURCE_REVISION" "$RELEASE_SOURCE_TIMESTAMP" \
    "$MARKETING_VERSION" "$BUILD_NUMBER" "$BUNDLE_ID" "$team_identifier" \
    "$UPDATE_DOWNLOAD_URL_PREFIX" "$UPDATE_CHANNEL" "$DIRECT_ENTITLEMENTS" <<'PY'
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import os
import sys

(
    manifest_value,
    app_value,
    zip_value,
    dmg_value,
    appcast_value,
    app_receipt_value,
    dmg_receipt_value,
    output_value,
    source_revision,
    source_timestamp,
    version,
    build,
    bundle_id,
    team_identifier,
    download_url_prefix,
    update_channel,
    entitlements_path,
) = sys.argv[1:]
manifest = Path(manifest_value)
app = Path(app_value)
zip_path = Path(zip_value)
dmg_path = Path(dmg_value)
appcast_path = Path(appcast_value)
output = Path(output_value)

def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()

def bundle_digest(bundle: Path) -> str:
    entries = []
    for path in sorted(bundle.rglob("*"), key=lambda item: item.relative_to(bundle).as_posix()):
        relative = path.relative_to(bundle).as_posix()
        if path.is_symlink():
            entries.append({"kind": "symlink", "path": relative, "target": os.readlink(path)})
        elif path.is_file():
            entries.append({"kind": "file", "path": relative, "sha256": digest(path)})
    encoded = json.dumps(entries, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()

app_receipt = json.loads(Path(app_receipt_value).read_text(encoding="utf-8"))
dmg_receipt = json.loads(Path(dmg_receipt_value).read_text(encoding="utf-8"))
payload = {
    "schemaVersion": 1,
    "createdAt": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
    "product": {
        "name": "RepoPress Studio",
        "bundleIdentifier": bundle_id,
        "marketingVersion": version,
        "buildNumber": build,
        "minimumSystemVersion": "14.0",
        "distributionChannel": "Direct",
    },
    "source": {
        "commit": source_revision,
        "commitTimestamp": source_timestamp,
        "isDirty": False,
    },
    "signing": {
        "kind": "Developer ID Application",
        "teamIdentifier": team_identifier,
        "hardenedRuntime": True,
        "timestamped": True,
        "entitlements": "Packaging/" + Path(entitlements_path).name,
    },
    "notarization": {
        "app": {"id": app_receipt.get("id"), "status": app_receipt.get("status")},
        "dmg": {"id": dmg_receipt.get("id"), "status": dmg_receipt.get("status")},
        "appTicketStapled": True,
        "dmgTicketStapled": True,
    },
    "updates": {
        "channel": update_channel,
        "downloadURLPrefix": download_url_prefix.rstrip("/") + "/",
        "appcast": appcast_path.relative_to(output).as_posix(),
    },
    "artifacts": {
        "app": {
            "path": app.relative_to(output).as_posix(),
            "treeSha256": bundle_digest(app),
        },
        "zip": {
            "path": zip_path.relative_to(output).as_posix(),
            "sha256": digest(zip_path),
            "sizeBytes": zip_path.stat().st_size,
        },
        "dmg": {
            "path": dmg_path.relative_to(output).as_posix(),
            "sha256": digest(dmg_path),
            "sizeBytes": dmg_path.stat().st_size,
        },
        "appcast": {
            "path": appcast_path.relative_to(output).as_posix(),
            "sha256": digest(appcast_path),
            "sizeBytes": appcast_path.stat().st_size,
        },
    },
    "reproducibility": {
        "stableArtifactNames": True,
        "sourceAndArtifactHashesRecorded": True,
        "byteForByteReproducible": False,
        "reason": "Apple secure timestamps, notarization tickets, and disk-image metadata vary between releases.",
    },
}
manifest.write_text(
    json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY
}

validate_manifest_and_checksums() {
  local app_bundle="$1"
  local zip_path="$2"
  local dmg_path="$3"
  local manifest="$4"
  local checksums="$5"
  local appcast="$6"

  "$PYTHON_TOOL" - \
    "$app_bundle" "$zip_path" "$dmg_path" "$manifest" "$checksums" "$appcast" \
    "$MARKETING_VERSION" "$BUILD_NUMBER" "$BUNDLE_ID" "$DIRECT_ENTITLEMENTS" \
    "$GITHUB_RELEASES" "$UPDATE_DOWNLOAD_URL_PREFIX" <<'PY'
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import sys
from urllib.parse import urlparse
import xml.etree.ElementTree as ET

app, zip_path, dmg_path, manifest, checksums, appcast = map(Path, sys.argv[1:7])
version, build, bundle_id, entitlements_path = sys.argv[7:11]

def digest(path: Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()

def bundle_digest(bundle: Path) -> str:
    entries = []
    for path in sorted(bundle.rglob("*"), key=lambda item: item.relative_to(bundle).as_posix()):
        relative = path.relative_to(bundle).as_posix()
        if path.is_symlink():
            entries.append({"kind": "symlink", "path": relative, "target": os.readlink(path)})
        elif path.is_file():
            entries.append({"kind": "file", "path": relative, "sha256": digest(path)})
    encoded = json.dumps(entries, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()

payload = json.loads(manifest.read_text(encoding="utf-8"))
if payload.get("schemaVersion") != 1:
    raise SystemExit("direct release: unsupported direct release manifest schema")
product = payload.get("product", {})
expected_product = {
    "bundleIdentifier": bundle_id,
    "marketingVersion": version,
    "buildNumber": build,
    "distributionChannel": "Direct",
}
for key, expected in expected_product.items():
    if product.get(key) != expected:
        raise SystemExit(f"direct release: manifest product mismatch: {key}")
app_info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
source = payload.get("source")
revision = app_info.get("PersonalSitePublisherSourceRevision")
if (
    not isinstance(source, dict)
    or not isinstance(revision, str)
    or not re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", revision)
    or revision != source.get("commit")
    or app_info.get("PersonalSitePublisherSourceState") != "clean"
    or source.get("isDirty") is not False
):
    raise SystemExit("direct release: source manifest does not match the clean revision in the signed app")
if payload.get("signing", {}).get("kind") != "Developer ID Application":
    raise SystemExit("direct release: manifest does not record Developer ID signing")
if payload.get("signing", {}).get("hardenedRuntime") is not True:
    raise SystemExit("direct release: manifest does not record hardened runtime")
if payload.get("signing", {}).get("entitlements") != "Packaging/" + Path(entitlements_path).name:
    raise SystemExit("direct release: manifest does not match the validated signing entitlements")
for target in ("app", "dmg"):
    if payload.get("notarization", {}).get(target, {}).get("status") != "Accepted":
        raise SystemExit(f"direct release: manifest notarization status is not Accepted: {target}")
artifacts = payload.get("artifacts", {})
actual_values = {
    "app": bundle_digest(app),
    "zip": digest(zip_path),
    "dmg": digest(dmg_path),
    "appcast": digest(appcast),
}
if artifacts.get("app", {}).get("treeSha256") != actual_values["app"]:
    raise SystemExit("direct release: app tree hash does not match the manifest")
for target in ("zip", "dmg", "appcast"):
    if artifacts.get(target, {}).get("sha256") != actual_values[target]:
        raise SystemExit(f"direct release: {target} hash does not match the manifest")

entries = {}
for line in checksums.read_text(encoding="utf-8").splitlines():
    match = re.fullmatch(r"([0-9a-fA-F]{64})  (.+)", line)
    if not match:
        raise SystemExit("direct release: malformed SHA-256 checksum line")
    entries[match.group(2)] = match.group(1).lower()
for path in (zip_path, dmg_path, manifest, appcast):
    if entries.get(path.name) != digest(path):
        raise SystemExit(f"direct release: checksum mismatch or omission: {path.name}")

updates = payload.get("updates", {})
channel = updates.get("channel")
prefix = str(updates.get("downloadURLPrefix", ""))
if sys.argv[11] == "1" and (channel != "stable" or prefix.rstrip("/") != sys.argv[12]):
    raise SystemExit("direct release: manifest does not match the GitHub Releases tag for this build")
if channel not in {"stable", "beta"} or not prefix.startswith("https://"):
    raise SystemExit("direct release: manifest update channel or download prefix is invalid")
sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
if not re.fullmatch(r"[1-9][0-9]*", build):
    raise SystemExit(f"direct release: invalid release build number: {build!r}")
build_int = int(build)
items = ET.parse(appcast).getroot().findall("./channel/item")
if not items:
    raise SystemExit("direct release: appcast has no update items")
matches = []
for item in items:
    enclosure = item.find("enclosure")
    if enclosure is None:
        raise SystemExit("direct release: appcast item is missing an enclosure")
    url = enclosure.attrib.get("url", "")
    parsed = urlparse(url)
    if url != url.strip() or parsed.scheme.lower() != "https" or not parsed.netloc:
        raise SystemExit(f"direct release: appcast enclosure URL must be an absolute https URL: {url!r}")
    length_value = enclosure.attrib.get("length", "")
    if not re.fullmatch(r"[1-9][0-9]*", length_value):
        raise SystemExit(f"direct release: appcast enclosure length must be a positive integer: {length_value!r}")
    item_sig = (enclosure.attrib.get(f"{{{sparkle}}}edSignature") or "").strip()
    if not item_sig:
        raise SystemExit("direct release: appcast enclosure has no EdDSA signature")
    other_version = (
        enclosure.attrib.get(f"{{{sparkle}}}version")
        or (item.findtext(f"{{{sparkle}}}version") or "")
    ).strip()
    if not re.fullmatch(r"[1-9][0-9]*", other_version):
        raise SystemExit(f"direct release: appcast item version is invalid: {other_version!r}")
    if int(other_version) > build_int:
        raise SystemExit(
            f"direct release: appcast item version {other_version!r} exceeds current build {build!r}"
        )
    item_channel = item.find(f"{{{sparkle}}}channel")
    if channel == "stable":
        if item_channel is not None and (item_channel.text or "").strip():
            raise SystemExit("direct release: stable appcast item must not carry a channel")
    elif item_channel is None or (item_channel.text or "").strip() != "beta":
        raise SystemExit("direct release: beta appcast item is missing its beta channel")
    if url == prefix + zip_path.name:
        matches.append((item, enclosure))
if len(matches) != 1:
    raise SystemExit("direct release: appcast does not contain exactly one final ZIP enclosure")
item, enclosure = matches[0]
zip_size = zip_path.stat().st_size
if enclosure.attrib.get("length") != str(zip_size):
    raise SystemExit("direct release: appcast enclosure length does not match final ZIP size")
item_version = (
    enclosure.attrib.get(f"{{{sparkle}}}version")
    or (item.findtext(f"{{{sparkle}}}version") or "")
).strip()
if item_version != build:
    raise SystemExit("direct release: appcast item version does not match build number")
signature_b64 = (enclosure.attrib.get(f"{{{sparkle}}}edSignature") or "").strip()
if not signature_b64:
    raise SystemExit("direct release: appcast enclosure has no EdDSA signature")
public_key_b64 = str(app_info.get("SUPublicEDKey") or "").strip()
try:
    pub32 = base64.b64decode(public_key_b64, validate=True)
    sig64 = base64.b64decode(signature_b64, validate=True)
except Exception as error:
    raise SystemExit(f"direct release: malformed appcast EdDSA key or signature: {error}")
Q = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = (-121665 * pow(121666, Q - 2, Q)) % Q
I_SQRT = pow(2, (Q - 1) // 4, Q)
def _xr(y):
    xx = (y * y - 1) * pow(D * y * y + 1, Q - 2, Q) % Q
    x = pow(xx, (Q + 3) // 8, Q)
    if (x * x - xx) % Q: x = (x * I_SQRT) % Q
    if (x * x - xx) % Q: raise ValueError("point not on curve")
    return Q - x if x & 1 else x
_BY = 4 * pow(5, Q - 2, Q) % Q
_B = (_xr(_BY), _BY, 1, (_xr(_BY) * _BY) % Q)
def _ed_add(P, R):
    X1, Y1, Z1, T1 = P; X2, Y2, Z2, T2 = R
    A = (Y1 - X1) * (Y2 - X2) % Q; Bv = (Y1 + X1) * (Y2 + X2) % Q
    C = 2 * D * T1 * T2 % Q; Dv = 2 * Z1 * Z2 % Q
    E, F, G, H = (Bv - A) % Q, (Dv - C) % Q, (Dv + C) % Q, (Bv + A) % Q
    return (E * F % Q, G * H % Q, F * G % Q, E * H % Q)
def _mul(P, e):
    res = (0, 1, 1, 0); cur = P
    while e:
        if e & 1: res = _ed_add(res, cur)
        cur = _ed_add(cur, cur); e >>= 1
    return res
def _enc(P):
    X, Y, Z, _ = P; zi = pow(Z, Q - 2, Q); x, y = (X * zi) % Q, (Y * zi) % Q
    b = bytearray(y.to_bytes(32, "little"))
    if x & 1: b[31] |= 0x80
    return bytes(b)
def _dec(s):
    if len(s) != 32: raise ValueError("invalid key")
    y = int.from_bytes(s, "little") & ((1 << 255) - 1)
    if y >= Q: raise ValueError("non-canonical")
    x = _xr(y); sign = (s[31] >> 7) & 1
    if x == 0 and sign: raise ValueError("invalid sign")
    if (x & 1) != sign: x = Q - x
    return (x, y, 1, (x * y) % Q)
def _verify_ed25519(pk, msg, sig):
    if len(pk) != 32 or len(sig) != 64: return False
    S = int.from_bytes(sig[32:], "little")
    if S >= L: return False
    try:
        R = _dec(sig[:32]); A = _dec(pk)
    except ValueError:
        return False
    k = int.from_bytes(hashlib.sha512(sig[:32] + pk + msg).digest(), "little") % L
    return _enc(_mul(_B, S)) == _enc(_ed_add(R, _mul(A, k)))
if not _verify_ed25519(pub32, zip_path.read_bytes(), sig64):
    raise SystemExit("direct release: appcast EdDSA signature does not match SUPublicEDKey and final ZIP")
channel_element = item.find(f"{{{sparkle}}}channel")
if channel == "stable":
    if channel_element is not None and (channel_element.text or "").strip():
        raise SystemExit("direct release: stable appcast item must not carry a channel")
elif channel_element is None or (channel_element.text or "").strip() != "beta":
    raise SystemExit("direct release: beta appcast item is missing its beta channel")
PY
}

validate_complete_release() {
  local app_bundle="$1"
  local dmg_path="$2"
  local zip_path="$3"
  local manifest="$4"
  local checksums="$5"
  local appcast="$6"
  local extracted_app=""
  local app_team=""
  local extracted_team=""
  local output_tree=""
  local extracted_tree=""
  local extract_dir="$TMP_DIR/zip-validation"
  local recorded_entitlements=""

  for path in "$dmg_path" "$zip_path" "$manifest" "$checksums" "$appcast"; do
    [[ -f "$path" ]] || fail "release artifact is missing: $path"
  done
  recorded_entitlements="$("$PYTHON_TOOL" - "$manifest" <<'PY'
import json
from pathlib import Path
import sys
print(json.loads(Path(sys.argv[1]).read_text(encoding="utf-8")).get("signing", {}).get("entitlements", ""))
PY
)" || fail "could not read signing mode from release manifest"
  case "$recorded_entitlements" in
    Packaging/DirectDistribution.entitlements)
      [[ -z "${PERSONAL_SITE_PUBLISHER_CLOUD_PROVISIONING_PROFILE:-}" ]] \
        || fail "configured cloud profile conflicts with a non-cloud release manifest"
      DIRECT_ENTITLEMENTS="$ROOT_DIR/Packaging/DirectDistribution.entitlements"
      ;;
    Packaging/CloudDirectDistribution.entitlements)
      DIRECT_ENTITLEMENTS="$ROOT_DIR/Packaging/CloudDirectDistribution.entitlements"
      ;;
    *) fail "release manifest has an unknown signing entitlement set" ;;
  esac
  app_team="$(validate_signed_app "$app_bundle" 1 | tail -n 1)"
  validate_signed_disk_image "$dmg_path" "$app_team" >/dev/null
  "$XCRUN_TOOL" stapler validate "$dmg_path" \
    || fail "stapled DMG notarization ticket validation failed"
  "$SPCTL_TOOL" --assess --type open --context context:primary-signature \
    --verbose=4 "$dmg_path" || fail "Gatekeeper rejected the DMG"

  rm -rf "$extract_dir"
  mkdir -p "$extract_dir"
  "$DITTO_TOOL" -x -k "$zip_path" "$extract_dir"
  extracted_app="$extract_dir/$APP_DISPLAY_NAME.app"
  [[ -d "$extracted_app" ]] || fail "ZIP does not contain $APP_DISPLAY_NAME.app"
  extracted_team="$(validate_signed_app "$extracted_app" 1 | tail -n 1)"
  [[ "$extracted_team" == "$app_team" ]] \
    || fail "app and ZIP signatures use different teams"
  output_tree="$(bundle_tree_sha256 "$app_bundle")"
  extracted_tree="$(bundle_tree_sha256 "$extracted_app")"
  [[ "$output_tree" == "$extracted_tree" ]] \
    || fail "ZIP app content differs from the validated app bundle"
  validate_disk_image_contents "$dmg_path" "$output_tree"
  validate_manifest_and_checksums \
    "$app_bundle" "$zip_path" "$dmg_path" "$manifest" "$checksums" "$appcast"
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --dry-run)
      MODE="dry-run"
      shift
      ;;
    --prepare)
      MODE="prepare"
      shift
      ;;
    --validate)
      MODE="validate"
      shift
      ;;
    --release)
      MODE="release"
      shift
      ;;
    --github-releases)
      GITHUB_RELEASES=1
      shift
      ;;
    --output-dir)
      [[ "$#" -ge 2 ]] || fail "--output-dir requires a path"
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --identity)
      [[ "$#" -ge 2 ]] || fail "--identity requires a value"
      APPLICATION_IDENTITY="$2"
      shift 2
      ;;
    --notary-profile)
      [[ "$#" -ge 2 ]] || fail "--notary-profile requires a value"
      NOTARY_PROFILE="$2"
      shift 2
      ;;
    --app-bundle)
      [[ "$#" -ge 2 ]] || fail "--app-bundle requires a path"
      APP_BUNDLE_INPUT="$2"
      shift 2
      ;;
    --dmg)
      [[ "$#" -ge 2 ]] || fail "--dmg requires a path"
      DMG_INPUT="$2"
      shift 2
      ;;
    --zip)
      [[ "$#" -ge 2 ]] || fail "--zip requires a path"
      ZIP_INPUT="$2"
      shift 2
      ;;
    --manifest)
      [[ "$#" -ge 2 ]] || fail "--manifest requires a path"
      MANIFEST_INPUT="$2"
      shift 2
      ;;
    --checksums)
      [[ "$#" -ge 2 ]] || fail "--checksums requires a path"
      CHECKSUM_INPUT="$2"
      shift 2
      ;;
    --appcast)
      [[ "$#" -ge 2 ]] || fail "--appcast requires a path"
      APPCAST_INPUT="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown argument: $1"
      ;;
  esac
done

for tool in \
  "$CODESIGN_TOOL" "$DITTO_TOOL" "$GIT_TOOL" "$HDIUTIL_TOOL" \
  "$PLISTBUDDY_TOOL" "$PLUTIL_TOOL" "$PYTHON_TOOL" "$SECURITY_TOOL" \
  "$SHASUM_TOOL" "$SPCTL_TOOL" "$XATTR_TOOL" "$XCRUN_TOOL"; do
  require_tool "$tool"
done

ROOT_DIR="$(canonical_path "$ROOT_DIR")"
OUTPUT_DIR="$(canonical_path "$OUTPUT_DIR")"
DIRECT_ENTITLEMENTS="$ROOT_DIR/Packaging/DirectDistribution.entitlements"
if [[ -n "${PERSONAL_SITE_PUBLISHER_CLOUD_PROVISIONING_PROFILE:-}" ]]; then
  DIRECT_ENTITLEMENTS="$ROOT_DIR/Packaging/CloudDirectDistribution.entitlements"
fi
case "$OUTPUT_DIR" in
  /|"${HOME:-}"|"$ROOT_DIR"|"$ROOT_DIR/dist")
    fail "refusing unsafe output directory: $OUTPUT_DIR"
    ;;
esac

[[ -f "$ROOT_DIR/script/build_and_run.sh" ]] || fail "missing script/build_and_run.sh"
[[ -f "$ROOT_DIR/script/check_build_version.sh" ]] || fail "missing script/check_build_version.sh"
[[ -f "$ROOT_DIR/script/check_repository_source_boundary.sh" ]] \
  || fail "missing script/check_repository_source_boundary.sh"
[[ -f "$ROOT_DIR/script/sign_sparkle_framework.sh" ]] \
  || fail "missing script/sign_sparkle_framework.sh"
[[ -f "$ROOT_DIR/script/generate_direct_appcast.sh" ]] \
  || fail "missing script/generate_direct_appcast.sh"
validate_authoritative_third_party_notices
[[ -f "$DIRECT_ENTITLEMENTS" ]] || fail "missing Packaging/DirectDistribution.entitlements"
"$PLUTIL_TOOL" -lint "$DIRECT_ENTITLEMENTS" >/dev/null \
  || fail "DirectDistribution.entitlements is invalid"
[[ -f "$SHARE_EXTENSION_ENTITLEMENTS" ]] || fail "missing Share extension distribution entitlements"
"$PLUTIL_TOOL" -lint "$SHARE_EXTENSION_ENTITLEMENTS" >/dev/null \
  || fail "Share extension distribution entitlements are invalid"
[[ -f "$SHORTCUT_EXTENSION_ENTITLEMENTS" ]] || fail "missing Shortcuts extension distribution entitlements"
"$PLUTIL_TOOL" -lint "$SHORTCUT_EXTENSION_ENTITLEMENTS" >/dev/null \
  || fail "Shortcuts extension distribution entitlements are invalid"
"$XCRUN_TOOL" -f notarytool >/dev/null \
  || fail "Xcode does not provide notarytool"
"$XCRUN_TOOL" -f stapler >/dev/null \
  || fail "Xcode does not provide stapler"

if [[ "$MODE" == "release" ]]; then
  bash "$ROOT_DIR/script/check_repository_source_boundary.sh" --release >/dev/null \
    || fail "Developer ID release packaging requires a clean committed Git checkout"
  RELEASE_SOURCE_REVISION="$("$GIT_TOOL" -C "$ROOT_DIR" rev-parse --verify 'HEAD^{commit}')" \
    || fail "could not identify the release source revision"
  verify_release_checkout
  RELEASE_SOURCE_TIMESTAMP="$("$GIT_TOOL" -C "$ROOT_DIR" show -s --format=%cI "$RELEASE_SOURCE_REVISION")" \
    || fail "could not identify the release source commit timestamp"
fi
version_values="$(bash "$ROOT_DIR/script/check_build_version.sh" --print-values)"
IFS=$'\t' read -r MARKETING_VERSION BUILD_NUMBER <<<"$version_values"
[[ -n "$MARKETING_VERSION" && -n "$BUILD_NUMBER" ]] \
  || fail "build version values are unavailable"
if [[ "$GITHUB_RELEASES" == "1" ]]; then
  [[ "$UPDATE_CHANNEL" == "stable" ]] || fail "--github-releases uses the stable update channel"
  github_releases_url="https://github.com/lldynamics/RepoPress-Studio-Public/releases"
  UPDATE_FEED_URL="$github_releases_url/latest/download/stable-appcast.xml"
  UPDATE_DOWNLOAD_URL_PREFIX="$github_releases_url/download/v$MARKETING_VERSION-build$BUILD_NUMBER"
  # Pin the update key for stable builds starting with build 15.
  UPDATE_PUBLIC_ED_KEY="8JyukKi8EaTKEk1poKBmtMeCsnOh6zAlMhfJebGCQDI="
  SPARKLE_KEY_ACCOUNT="${REPOPRESS_SPARKLE_KEY_ACCOUNT:-RepoPress}"
  echo "direct release: GitHub stable feed $UPDATE_FEED_URL"
  echo "direct release: GitHub release downloads $UPDATE_DOWNLOAD_URL_PREFIX"
fi
# Public release names use the user-facing version only. The signed bundle and
# release manifest still retain BUILD_NUMBER for update and diagnostic identity.
artifact_base="RepoPress-Studio-$MARKETING_VERSION"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/repopress-direct-release.XXXXXX")"

if [[ "$MODE" == "dry-run" ]]; then
  missing=()
  [[ -n "$APPLICATION_IDENTITY" ]] || missing+=(DIRECT_DISTRIBUTION_APPLICATION_IDENTITY)
  [[ -n "$NOTARY_PROFILE" ]] || missing+=(DIRECT_DISTRIBUTION_NOTARY_PROFILE)
  [[ -n "$UPDATE_FEED_URL" ]] || missing+=(REPOPRESS_UPDATE_FEED_URL)
  [[ -n "$UPDATE_PUBLIC_ED_KEY" ]] || missing+=(REPOPRESS_UPDATE_PUBLIC_ED_KEY)
  [[ -n "$UPDATE_DOWNLOAD_URL_PREFIX" ]] || missing+=(REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX)
  if [[ -n "$APPLICATION_IDENTITY" ]]; then
    identity_output="$($SECURITY_TOOL find-identity -v -p codesigning 2>/dev/null || true)"
    if ! grep -F -- "$APPLICATION_IDENTITY" <<<"$identity_output" \
      | grep -F '"Developer ID Application:' >/dev/null; then
      echo "direct release: configured Developer ID identity is not available in the current keychain"
    fi
  fi
  if [[ "${#missing[@]}" -gt 0 ]]; then
    echo "direct release: workflow is installed; configure before release: ${missing[*]}"
  else
    echo "direct release: workflow and credential names are configured"
  fi
  echo "direct release: dry-run did not build, sign, contact Apple, or prove notarization"
  exit 0
fi

if [[ "$MODE" == "prepare" ]]; then
  prepared_root="$OUTPUT_DIR/prepared-$artifact_base"
  prepared_app="$prepared_root/$APP_DISPLAY_NAME.app"
  safe_remove_output "$prepared_root"
  mkdir -p "$prepared_root"
  build_direct_app "$prepared_app" 0
  echo "direct release: prepared ad-hoc inspection app $prepared_app"
  echo "direct release: this app is not Developer ID signed, notarized, or ready to distribute"
  if [[ -z "$UPDATE_FEED_URL" || -z "$UPDATE_PUBLIC_ED_KEY" ]]; then
    echo "direct release: automatic updates are disabled in this prepared app"
  fi
  exit 0
fi

source "$ROOT_DIR/script/bundle_output_lock.sh"
output_lock_target="$OUTPUT_DIR/.repopress-direct"
if [[ "$MODE" == "release" || -w "$OUTPUT_DIR" ]]; then
  acquire_bundle_output_lock "$output_lock_target"
elif [[ -e "$(bundle_output_lock_path "$output_lock_target")" ]]; then
  fail "direct release output is locked by another process"
fi
for retained_stage in "$OUTPUT_DIR"/.repopress-release-build*; do
  [[ ! -d "$retained_stage/.previous" ]] \
    || fail "interrupted promotion requires inspection before reusing this output: $retained_stage"
done

if [[ "$MODE" == "validate" ]]; then
  [[ -n "$APP_BUNDLE_INPUT" ]] || fail "--validate requires --app-bundle or DIRECT_DISTRIBUTION_APP_BUNDLE_PATH"
  [[ -n "$DMG_INPUT" ]] || fail "--validate requires --dmg or DIRECT_DISTRIBUTION_DMG_PATH"
  [[ -n "$ZIP_INPUT" ]] || fail "--validate requires --zip or DIRECT_DISTRIBUTION_ZIP_PATH"
  [[ -n "$MANIFEST_INPUT" ]] || fail "--validate requires --manifest or DIRECT_DISTRIBUTION_MANIFEST_PATH"
  [[ -n "$CHECKSUM_INPUT" ]] || fail "--validate requires --checksums or DIRECT_DISTRIBUTION_CHECKSUM_PATH"
  [[ -n "$APPCAST_INPUT" ]] || fail "--validate requires --appcast or DIRECT_DISTRIBUTION_APPCAST_PATH"
  APP_BUNDLE_INPUT="$(canonical_path "$APP_BUNDLE_INPUT")"
  DMG_INPUT="$(canonical_path "$DMG_INPUT")"
  ZIP_INPUT="$(canonical_path "$ZIP_INPUT")"
  MANIFEST_INPUT="$(canonical_path "$MANIFEST_INPUT")"
  CHECKSUM_INPUT="$(canonical_path "$CHECKSUM_INPUT")"
  APPCAST_INPUT="$(canonical_path "$APPCAST_INPUT")"
  validate_complete_release \
    "$APP_BUNDLE_INPUT" "$DMG_INPUT" "$ZIP_INPUT" "$MANIFEST_INPUT" "$CHECKSUM_INPUT" "$APPCAST_INPUT"
  echo "direct release: signed, hardened, notarized, stapled artifacts and hashes validated"
  exit 0
fi

[[ -n "$APPLICATION_IDENTITY" ]] \
  || fail "DIRECT_DISTRIBUTION_APPLICATION_IDENTITY is required"
[[ -n "$NOTARY_PROFILE" ]] \
  || fail "DIRECT_DISTRIBUTION_NOTARY_PROFILE is required"
[[ -n "$UPDATE_FEED_URL" ]] || fail "REPOPRESS_UPDATE_FEED_URL is required"
[[ -n "$UPDATE_PUBLIC_ED_KEY" ]] || fail "REPOPRESS_UPDATE_PUBLIC_ED_KEY is required"
[[ -n "$UPDATE_DOWNLOAD_URL_PREFIX" ]] \
  || fail "REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX is required"
[[ -n "$SPARKLE_KEY_ACCOUNT" ]] || fail "REPOPRESS_SPARKLE_KEY_ACCOUNT must not be empty"
[[ -x "$SPARKLE_GENERATE_KEYS_TOOL" ]] \
  || fail "Sparkle generate_keys is unavailable: $SPARKLE_GENERATE_KEYS_TOOL"
case "$UPDATE_CHANNEL" in
  stable|beta) ;;
  *) fail "REPOPRESS_UPDATE_CHANNEL must be stable or beta" ;;
esac
"$PYTHON_TOOL" - \
  "$UPDATE_FEED_URL" "$UPDATE_PUBLIC_ED_KEY" "$UPDATE_DOWNLOAD_URL_PREFIX" "$UPDATE_CHANNEL" <<'PY'
from urllib.parse import urlparse
import sys

feed_url, public_key, download_prefix, channel = sys.argv[1:]
parsed = urlparse(feed_url)
if feed_url != feed_url.strip() or parsed.scheme.lower() != "https" or not parsed.netloc:
    raise SystemExit("direct release: REPOPRESS_UPDATE_FEED_URL must be an absolute https URL")
if parsed.path.rsplit("/", 1)[-1] != f"{channel}-appcast.xml":
    raise SystemExit(f"direct release: REPOPRESS_UPDATE_FEED_URL must end in {channel}-appcast.xml")
if public_key != public_key.strip() or not public_key or any(character.isspace() for character in public_key):
    raise SystemExit("direct release: REPOPRESS_UPDATE_PUBLIC_ED_KEY must be a non-empty single-line EdDSA public key")
download = urlparse(download_prefix)
if download_prefix != download_prefix.strip() or download.scheme.lower() != "https" or not download.netloc:
    raise SystemExit("direct release: REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX must be an absolute https URL")
PY
actual_update_public_key="$($SPARKLE_GENERATE_KEYS_TOOL \
  --account "$SPARKLE_KEY_ACCOUNT" -p)" \
  || fail "could not read the existing Sparkle public key from the Keychain"
actual_update_public_key="$(printf '%s' "$actual_update_public_key" | tr -d '\r\n')"
[[ "$actual_update_public_key" == "$UPDATE_PUBLIC_ED_KEY" ]] \
  || fail "REPOPRESS_UPDATE_PUBLIC_ED_KEY does not match the Keychain private key account"
identity_output="$($SECURITY_TOOL find-identity -v -p codesigning 2>&1 || true)"
grep -F -- "$APPLICATION_IDENTITY" <<<"$identity_output" \
  | grep -F '"Developer ID Application:' >/dev/null \
  || fail "configured identity is not an available Developer ID Application certificate"

RELEASE_STAGE="$(mktemp -d "$OUTPUT_DIR/.repopress-release-build$BUILD_NUMBER.XXXXXX")"
candidate_dir="$RELEASE_STAGE/candidate"
release_root="$candidate_dir/$artifact_base"
signed_app="$release_root/$APP_DISPLAY_NAME.app"
zip_path="$candidate_dir/$artifact_base-macOS.zip"
dmg_path="$candidate_dir/$artifact_base-macOS.dmg"
manifest_path="$candidate_dir/$artifact_base-manifest.json"
checksum_path="$candidate_dir/$artifact_base.sha256"
appcast_path="$candidate_dir/$UPDATE_CHANNEL-appcast.xml"
mkdir -p "$release_root"
build_direct_app "$signed_app" 1 "$RELEASE_STAGE/build"
verify_release_checkout
[[ "$(plist_value "$signed_app/Contents/Info.plist" PersonalSitePublisherSourceRevision)" == "$RELEASE_SOURCE_REVISION" \
  && "$(plist_value "$signed_app/Contents/Info.plist" PersonalSitePublisherSourceState)" == "clean" ]] \
  || fail "built app source identity differs from the initial clean release checkout"

bash "$ROOT_DIR/script/sign_sparkle_framework.sh" \
  --framework "$signed_app/Contents/Frameworks/Sparkle.framework" \
  --identity "$APPLICATION_IDENTITY" \
  --timestamp >/dev/null
"$CODESIGN_TOOL" --force --options runtime --timestamp \
  --entitlements "$SHARE_EXTENSION_ENTITLEMENTS" \
  --sign "$APPLICATION_IDENTITY" \
  "$signed_app/Contents/PlugIns/RepoPressShareExtension.appex"
"$CODESIGN_TOOL" --force --options runtime --timestamp \
  --entitlements "$SHORTCUT_EXTENSION_ENTITLEMENTS" \
  --sign "$APPLICATION_IDENTITY" \
  "$signed_app/Contents/Extensions/RepoPressShortcutExtension.appex"
"$CODESIGN_TOOL" --force --options runtime --timestamp \
  --entitlements "$DIRECT_ENTITLEMENTS" \
  --sign "$APPLICATION_IDENTITY" "$signed_app"
team_identifier="$(validate_signed_app "$signed_app" 0 | tail -n 1)"

notary_upload_zip="$TMP_DIR/$artifact_base-notary-upload.zip"
app_notary_receipt="$TMP_DIR/app-notary-receipt.json"
"$DITTO_TOOL" -c -k --sequesterRsrc --keepParent "$signed_app" "$notary_upload_zip"
submit_for_notarization "$notary_upload_zip" "$app_notary_receipt"
"$XCRUN_TOOL" stapler staple "$signed_app" || fail "could not staple the app notarization ticket"
"$XCRUN_TOOL" stapler validate "$signed_app" || fail "could not validate the stapled app ticket"
"$SPCTL_TOOL" --assess --type execute --verbose=4 "$signed_app" \
  || fail "Gatekeeper rejected the notarized app"

"$DITTO_TOOL" -c -k --sequesterRsrc --keepParent "$signed_app" "$zip_path"
if [[ -f "$OUTPUT_DIR/${appcast_path##*/}" ]]; then
  cp -L "$OUTPUT_DIR/${appcast_path##*/}" "$appcast_path"
fi
REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="$UPDATE_DOWNLOAD_URL_PREFIX" \
REPOPRESS_UPDATE_PUBLIC_ED_KEY="$UPDATE_PUBLIC_ED_KEY" \
REPOPRESS_SPARKLE_KEY_ACCOUNT="$SPARKLE_KEY_ACCOUNT" \
REPOPRESS_UPDATE_CHANNEL="$UPDATE_CHANNEL" \
  bash "$ROOT_DIR/script/generate_direct_appcast.sh" \
    --archive "$zip_path" --output "$appcast_path" >/dev/null
dmg_staging="$TMP_DIR/dmg-root"
mkdir -p "$dmg_staging"
"$DITTO_TOOL" "$signed_app" "$dmg_staging/$APP_DISPLAY_NAME.app"
ln -s /Applications "$dmg_staging/Applications"
"$HDIUTIL_TOOL" create \
  -volname "$APP_DISPLAY_NAME" \
  -srcfolder "$dmg_staging" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$dmg_path" >/dev/null
[[ -f "$dmg_path" ]] || fail "hdiutil did not create the DMG"
"$CODESIGN_TOOL" --force --timestamp \
  --sign "$APPLICATION_IDENTITY" "$dmg_path"
validate_signed_disk_image "$dmg_path" "$team_identifier" >/dev/null

dmg_notary_receipt="$TMP_DIR/dmg-notary-receipt.json"
submit_for_notarization "$dmg_path" "$dmg_notary_receipt"
"$XCRUN_TOOL" stapler staple "$dmg_path" || fail "could not staple the DMG notarization ticket"
"$XCRUN_TOOL" stapler validate "$dmg_path" || fail "could not validate the stapled DMG ticket"
"$SPCTL_TOOL" --assess --type open --context context:primary-signature \
  --verbose=4 "$dmg_path" || fail "Gatekeeper rejected the notarized DMG"

write_release_manifest \
  "$manifest_path" "$signed_app" "$zip_path" "$dmg_path" "$appcast_path" \
  "$app_notary_receipt" "$dmg_notary_receipt" "$team_identifier"
(
  cd "$candidate_dir"
  "$SHASUM_TOOL" -a 256 \
    "$(basename "$zip_path")" \
    "$(basename "$dmg_path")" \
    "$(basename "$manifest_path")" \
    "$(basename "$appcast_path")" >"$(basename "$checksum_path")"
)
validate_complete_release \
  "$signed_app" "$dmg_path" "$zip_path" "$manifest_path" "$checksum_path" "$appcast_path"
verify_release_checkout
promote_release \
  "$artifact_base" "${zip_path##*/}" "${dmg_path##*/}" "${manifest_path##*/}" \
  "${checksum_path##*/}" "${appcast_path##*/}"

echo "direct release: Developer ID app $OUTPUT_DIR/$artifact_base/$APP_DISPLAY_NAME.app"
echo "direct release: notarized ZIP $OUTPUT_DIR/${zip_path##*/}"
echo "direct release: notarized and stapled DMG $OUTPUT_DIR/${dmg_path##*/}"
echo "direct release: manifest $OUTPUT_DIR/${manifest_path##*/}"
echo "direct release: SHA-256 $OUTPUT_DIR/${checksum_path##*/}"
echo "direct release: signed appcast $OUTPUT_DIR/${appcast_path##*/}"
