#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESOURCE_DIR="$ROOT_DIR/Sources/PersonalSitePublisherMac/Resources"
CORE_RESOURCE_DIR="$ROOT_DIR/Sources/PublishingCoreSupport/Resources"
PACKAGE_FILE="$ROOT_DIR/Package.swift"
CATALOG_FILE="$RESOURCE_DIR/Localizable.xcstrings"
SHARE_ROOT="$ROOT_DIR/ShareExtension"

# Scope: compiler-exported app-target localization keys, supplemented source
# literals and semantic model keys, CoreL10n, and extension-local resources.

fail() {
  echo "localization gate: $*" >&2
  exit 1
}

[[ $# -eq 0 || ( $# -eq 1 && "$1" == "--share-extension-only" ) ]] \
  || fail "usage: check_localization_gate.sh [--share-extension-only]"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

python3 "$ROOT_DIR/script/sync_ui_localizations.py" --check --share-extension-only \
  || fail "Share extension localization validation failed"
plutil -convert json -o "$TMP_DIR/share-project.json" \
  "$SHARE_ROOT/RepoPressShareExtension.xcodeproj/project.pbxproj"
python3 - "$ROOT_DIR" "$TMP_DIR/share-project.json" <<'PY'
import json
from pathlib import Path
import sys
sys.path.insert(0, str(Path(sys.argv[1]) / "script"))
from sync_ui_localizations import validate_share_project
failures = validate_share_project(json.loads(Path(sys.argv[2]).read_text()))
if failures:
    raise SystemExit("\n".join(failures))
PY
xcrun xcstringstool compile "$SHARE_ROOT/Localizable.xcstrings" --output-directory "$TMP_DIR/share"
for language in zh-Hans en; do
  compiled_file="$TMP_DIR/share/$language.lproj/Localizable.strings"
  [[ -f "$compiled_file" ]] || fail "Share catalog did not produce $language Localizable.strings"
  plutil -lint "$compiled_file" >/dev/null || fail "Share $language Localizable.strings is invalid"
done
echo "localization gate: Share extension target includes reviewed zh-Hans/en resources; catalog compiles (no extension launch)"
if [[ "${1:-}" == "--share-extension-only" ]]; then
  exit 0
fi

for catalog in Localizable AppShortcuts; do
  output="$TMP_DIR/shortcut-$catalog"
  xcrun xcstringstool compile "$ROOT_DIR/ShortcutExtension/$catalog.xcstrings" --output-directory "$output"
  for language in zh-Hans en; do
    plutil -lint "$output/$language.lproj/$catalog.strings" >/dev/null \
      || fail "Shortcut $language $catalog.strings missing or invalid"
  done
done

[[ -f "$PACKAGE_FILE" ]] || fail "Package.swift is missing"
grep -q 'defaultLocalization: "zh-Hans"' "$PACKAGE_FILE" || fail "Package.swift must declare defaultLocalization: \"zh-Hans\""
[[ -f "$CATALOG_FILE" ]] || fail "Localizable.xcstrings is missing"
# String catalogs are JSON. `plutil -lint` rejects valid `.xcstrings` JSON on
# some macOS toolchain versions, so validate the catalog with the JSON parser.
python3 -m json.tool "$CATALOG_FILE" >/dev/null || fail "Localizable.xcstrings is invalid"

if grep -R -Fq 'Locale(identifier: "zh_Hans_CN")' "$ROOT_DIR/Sources/PersonalSitePublisherMac/Views"; then
  fail "user-facing dates must follow the current locale instead of forcing zh_Hans_CN"
fi
required_info_plist_keys=(CFBundleDisplayName CFBundleName)
required_localizable_keys=(
  app.name
  workspace.writing
  workspace.rss
  workspace.sync
  workspace.images
  workspace.contentHealth
)

for language in zh-Hans en; do
  info_plist_file="$RESOURCE_DIR/$language.lproj/InfoPlist.strings"
  [[ -f "$info_plist_file" ]] || fail "$language InfoPlist.strings is missing"
  plutil -lint "$info_plist_file" >/dev/null || fail "$info_plist_file has invalid .strings syntax"

  for required_key in "${required_info_plist_keys[@]}"; do
    grep -Eq "^[[:space:]]*\"$required_key\"[[:space:]]*=" "$info_plist_file" \
      || fail "$language InfoPlist.strings is missing $required_key"
  done

  core_strings_file="$CORE_RESOURCE_DIR/$language.lproj/Localizable.strings"
  [[ -f "$core_strings_file" ]] || fail "$language Core Localizable.strings is missing"
  plutil -lint "$core_strings_file" >/dev/null || fail "$core_strings_file has invalid .strings syntax"
done

catalog_key_count="$(python3 - "$CATALOG_FILE" "${required_localizable_keys[@]}" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    strings = json.load(handle).get("strings", {})

missing = []
for key in sys.argv[2:]:
    entry = strings.get(key, {})
    for language in ("zh-Hans", "en"):
        value = entry.get("localizations", {}).get(language, {}).get("stringUnit", {}).get("value", "")
        if not value.strip():
            missing.append(f"{key}:{language}")

if missing:
    print("missing catalog translations: " + ", ".join(missing), file=sys.stderr)
    raise SystemExit(1)

print(len(strings))
PY
)"
[[ "$catalog_key_count" -gt 0 ]] || fail "Localizable.xcstrings does not contain any source keys"

xcrun xcstringstool compile "$CATALOG_FILE" --output-directory "$TMP_DIR/compiled"
for language in zh-Hans en; do
  compiled_file="$TMP_DIR/compiled/$language.lproj/Localizable.strings"
  [[ -f "$compiled_file" ]] || fail "xcstringstool did not produce $language Localizable.strings"
  plutil -lint "$compiled_file" >/dev/null || fail "compiled $language Localizable.strings is invalid"
done

python3 "$ROOT_DIR/script/sync_ui_localizations.py" --check \
  || fail "UI-scope extraction or zh-Hans/en catalog verification failed; see diagnostics above"

echo "localization gate: UI scope has $catalog_key_count translated catalog keys and compiles for zh-Hans/en; InfoPlist metadata is valid"
echo "localization gate: publishing core presentation keys compile and have matching zh-Hans/en placeholders"
