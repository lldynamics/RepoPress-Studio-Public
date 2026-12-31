#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/repopress-direct-release-test.XXXXXX" 2>/dev/null || mktemp -d "$ROOT_DIR/.build/tmp/repopress-direct-release-test.XXXXXX")"
FIXTURE_ROOT="$TMP_DIR/project"
BIN_DIR="$TMP_DIR/bin"

cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() {
  echo "direct release package test: $*" >&2
  exit 1
}

mkdir -p \
  "$FIXTURE_ROOT/Packaging/ThirdPartyNotices" \
  "$FIXTURE_ROOT/ShareExtension" \
  "$FIXTURE_ROOT/ShortcutExtension" \
  "$FIXTURE_ROOT/script" \
  "$BIN_DIR"
cp "$ROOT_DIR/Packaging/DirectDistribution.entitlements" "$FIXTURE_ROOT/Packaging/"
cp "$ROOT_DIR/ShareExtension/Distribution.entitlements" "$FIXTURE_ROOT/ShareExtension/"
cp "$ROOT_DIR/ShortcutExtension/Distribution.entitlements" "$FIXTURE_ROOT/ShortcutExtension/"
cp "$ROOT_DIR/Package.resolved" "$FIXTURE_ROOT/"
for notice_file in \
  NOTICE-MANIFEST.txt \
  Sparkle-LICENSE.txt \
  TreeSitter-LICENSE.txt \
  Tiktoken-Encoding-Data.txt; do
  cp "$ROOT_DIR/Packaging/ThirdPartyNotices/$notice_file" \
    "$FIXTURE_ROOT/Packaging/ThirdPartyNotices/$notice_file"
done
cp "$ROOT_DIR/script/release_artifact_manifest.py" "$FIXTURE_ROOT/script/"
cp "$ROOT_DIR/script/sign_sparkle_framework.sh" "$FIXTURE_ROOT/script/"
cp "$ROOT_DIR/script/generate_direct_appcast.sh" "$FIXTURE_ROOT/script/"
cp "$ROOT_DIR/script/bundle_output_lock.sh" "$FIXTURE_ROOT/script/"
cat >"$FIXTURE_ROOT/Packaging/Downloader.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.network.client</key><true/>
</dict></plist>
PLIST

cat >"$FIXTURE_ROOT/Packaging/BuildVersion.xcconfig" <<'CONFIG'
MARKETING_VERSION = 1.2
CURRENT_PROJECT_VERSION = 3
CONFIG

cat >"$FIXTURE_ROOT/script/check_build_version.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "--print-values" ]] || exit 2
printf '1.2\t3\n'
STUB

cat >"$FIXTURE_ROOT/script/check_repository_source_boundary.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "--release" ]] || exit 2
echo "fixture source boundary: clean"
STUB

mkdir -p "$FIXTURE_ROOT/Sources/PersonalSitePublisherMac/Resources"
cp -R "$ROOT_DIR/Sources/PersonalSitePublisherMac/Resources/BlockPreview" "$FIXTURE_ROOT/Sources/PersonalSitePublisherMac/Resources/"
cp "$ROOT_DIR"/Sources/PersonalSitePublisherMac/Resources/workbench* "$FIXTURE_ROOT/Sources/PersonalSitePublisherMac/Resources/"
cat >"$FIXTURE_ROOT/script/build_and_run.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ " $* " == *" --package-only "* ]] || exit 2
[[ " $* " == *" --direct "* ]] || exit 2
app="${PERSONAL_SITE_PUBLISHER_DIST_DIR:?}/RepoPress Studio.app"
rm -rf "$app"
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sparkle_version="$sparkle/Versions/B"
mkdir -p \
  "$app/Contents/MacOS" \
  "$app/Contents/Resources/ThirdPartyNotices" \
  "$app/Contents/Resources/PersonalSitePublisherMac_PersonalSitePublisherMac.bundle" \
  "$app/Contents/PlugIns/RepoPressShareExtension.appex/Contents/MacOS" \
  "$app/Contents/Extensions/RepoPressShortcutExtension.appex/Contents/MacOS" \
  "$app/Contents/Extensions/RepoPressShortcutExtension.appex/Contents/Resources/Metadata.appintents" \
  "$sparkle_version/XPCServices/Installer.xpc" \
  "$sparkle_version/XPCServices/Downloader.xpc" \
  "$sparkle_version/Updater.app"
for asset in "$DIRECT_TEST_ROOT"/Sources/PersonalSitePublisherMac/Resources/workbench*; do
  cp "$asset" "$app/Contents/Resources/PersonalSitePublisherMac_PersonalSitePublisherMac.bundle/"
done
for block_preview_asset in mermaid.min.js katex.min.js mermaid-LICENSE.txt katex-LICENSE.txt; do
  cp "$DIRECT_TEST_ROOT/Sources/PersonalSitePublisherMac/Resources/BlockPreview/$block_preview_asset" \
    "$app/Contents/Resources/PersonalSitePublisherMac_PersonalSitePublisherMac.bundle/"
  if [[ "$block_preview_asset" == *-LICENSE.txt ]]; then
    cp "$DIRECT_TEST_ROOT/Sources/PersonalSitePublisherMac/Resources/BlockPreview/$block_preview_asset" \
      "$app/Contents/Resources/ThirdPartyNotices/"
  fi
done
printf '#!/usr/bin/env bash\nexit 0\n' >"$app/Contents/MacOS/PersonalSitePublisherMac"
chmod +x "$app/Contents/MacOS/PersonalSitePublisherMac"
share_extension="$app/Contents/PlugIns/RepoPressShareExtension.appex"
printf '#!/usr/bin/env bash\nexit 0\n' >"$share_extension/Contents/MacOS/RepoPressShareExtension"
chmod +x "$share_extension/Contents/MacOS/RepoPressShareExtension"
cat >"$share_extension/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.jinfang.PersonalSitePublisherMac.ShareExtension</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>NSExtension</key><dict>
    <key>NSExtensionPointIdentifier</key><string>com.apple.share-services</string>
    <key>NSExtensionPrincipalClass</key><string>RepoPressShareExtension.ShareViewController</string>
  </dict>
</dict></plist>
PLIST
if [[ "${FIXTURE_SHARE_PRINCIPAL_CLASS:-}" == "__MISSING__" ]]; then
  /usr/libexec/PlistBuddy -c 'Delete :NSExtension:NSExtensionPrincipalClass' \
    "$share_extension/Contents/Info.plist"
elif [[ -n "${FIXTURE_SHARE_PRINCIPAL_CLASS:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :NSExtension:NSExtensionPrincipalClass $FIXTURE_SHARE_PRINCIPAL_CLASS" \
    "$share_extension/Contents/Info.plist"
fi
shortcut_extension="$app/Contents/Extensions/RepoPressShortcutExtension.appex"
printf '#!/usr/bin/env bash\nexit 0\n' >"$shortcut_extension/Contents/MacOS/RepoPressShortcutExtension"
chmod +x "$shortcut_extension/Contents/MacOS/RepoPressShortcutExtension"
printf 'fixture metadata\n' >"$shortcut_extension/Contents/Resources/Metadata.appintents/extract.actionsdata"
cat >"$shortcut_extension/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.jinfang.PersonalSitePublisherMac.ShortcutExtension</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>EXAppExtensionAttributes</key><dict>
    <key>EXExtensionPointIdentifier</key><string>com.apple.appintents-extension</string>
  </dict>
</dict></plist>
PLIST
if [[ -n "${FIXTURE_SHORTCUT_EXTENSION_POINT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :EXAppExtensionAttributes:EXExtensionPointIdentifier $FIXTURE_SHORTCUT_EXTENSION_POINT" \
    "$shortcut_extension/Contents/Info.plist"
fi
for notice_file in \
  NOTICE-MANIFEST.txt \
  Sparkle-LICENSE.txt \
  TreeSitter-LICENSE.txt \
  Tiktoken-Encoding-Data.txt; do
  cp "${DIRECT_TEST_ROOT:?}/Packaging/ThirdPartyNotices/$notice_file" \
    "$app/Contents/Resources/ThirdPartyNotices/$notice_file"
done
for executable in \
  "$sparkle_version/XPCServices/Installer.xpc/fixture" \
  "$sparkle_version/XPCServices/Downloader.xpc/fixture" \
  "$sparkle_version/Autoupdate" \
  "$sparkle_version/Updater.app/fixture" \
  "$sparkle_version/Sparkle"; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$executable"
  chmod +x "$executable"
done
ln -s B "$sparkle/Versions/Current"
ln -s Versions/Current/Sparkle "$sparkle/Sparkle"
ln -s Versions/Current/Autoupdate "$sparkle/Autoupdate"
ln -s Versions/Current/Updater.app "$sparkle/Updater.app"
ln -s Versions/Current/XPCServices "$sparkle/XPCServices"
revision="${FIXTURE_BUILT_SOURCE_REVISION:-$(git -C "$DIRECT_TEST_ROOT" rev-parse HEAD)}"
cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.jinfang.PersonalSitePublisherMac</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>PersonalSitePublisherSourceRevision</key><string>$revision</string>
  <key>PersonalSitePublisherSourceState</key><string>clean</string>
  <key>PersonalSitePublisherDistributionChannel</key><string>Direct</string>
  <key>SUFeedURL</key><string>${REPOPRESS_UPDATE_FEED_URL:-}</string>
  <key>SUPublicEDKey</key><string>${REPOPRESS_UPDATE_PUBLIC_ED_KEY:-}</string>
  <key>RepoPressUpdateChannel</key><string>${REPOPRESS_UPDATE_CHANNEL:-stable}</string>
</dict></plist>
PLIST
STUB

cat >"$BIN_DIR/codesign" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
arguments=" $* "
target="${!#}"
if [[ -n "${CODESIGN_LOG:-}" && "$arguments" == *" --sign "* ]]; then
  printf '%s\n' "$*" >>"$CODESIGN_LOG"
fi
if [[ "$arguments" == *" --sign "* && "$target" == *.dmg && -n "${DMG_SIGN_MARKER:-}" ]]; then
  : >"$DMG_SIGN_MARKER"
fi
if [[ "$arguments" == *" -d "* && "$arguments" == *" --entitlements "* ]]; then
  if [[ "$target" == *Downloader.xpc ]]; then
    cat "${DIRECT_TEST_ROOT:?}/Packaging/Downloader.entitlements"
  elif [[ "$target" == *.appex ]]; then
    if [[ "$target" == *RepoPressShortcutExtension.appex ]]; then
      cat "${DIRECT_TEST_ROOT:?}/ShortcutExtension/Distribution.entitlements"
    else
      cat "${DIRECT_TEST_ROOT:?}/ShareExtension/Distribution.entitlements"
    fi
  else
    if [[ "${FIXTURE_MAIN_APP_SANDBOX:-}" == "true" || -n "${FIXTURE_EXTRA_RIGHT:-}" ]]; then
      python3 - "${DIRECT_TEST_ROOT:?}/Packaging/DirectDistribution.entitlements" <<'PY'
import plistlib
from pathlib import Path
import sys

path = Path(sys.argv[1])
with path.open("rb") as handle:
    entitlements = plistlib.load(handle)
import os
entitlements[os.getenv("FIXTURE_EXTRA_RIGHT") or "com.apple.security.app-sandbox"] = True
plistlib.dump(entitlements, sys.stdout.buffer, fmt=plistlib.FMT_XML, sort_keys=False)
PY
    else
      cat "${DIRECT_TEST_ROOT:?}/Packaging/DirectDistribution.entitlements"
    fi
  fi
  exit 0
fi
if [[ "$arguments" == *" -dv "* ]]; then
  team="TEAM123456"
  if [[ "$target" == *.dmg ]]; then
    team="${DMG_TEAM_IDENTIFIER:-TEAM123456}"
  fi
  printf '%s\n' \
    'Executable=fixture' \
    'Identifier=fixture' \
    'CodeDirectory v=20500 size=123 flags=0x10000(runtime) hashes=1+1 location=embedded' \
    "Authority=Developer ID Application: Fixture ($team)" \
    "TeamIdentifier=$team" >&2
  exit 0
fi
exit 0
STUB

cat >"$BIN_DIR/security" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
echo '  1) FIXTUREHASH "Developer ID Application: Fixture (TEAM123456)"'
echo '     1 valid identities found'
STUB

cat >"$BIN_DIR/xcrun" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "-f" ]]; then
  echo "/fixture/${2:-tool}"
  exit 0
fi
if [[ "${1:-}" == "notarytool" && "${2:-}" == "submit" ]]; then
  artifact="${3:-unknown}"
  status="${NOTARY_STATUS:-Accepted}"
  if [[ "$artifact" == *.dmg ]]; then
    [[ -f "${DMG_SIGN_MARKER:?}" ]] || {
      echo "fixture DMG reached notarization before Developer ID signing" >&2
      exit 3
    }
    if [[ "${FIXTURE_NOTARY_CHECKOUT_DRIFT:-}" == "1" ]]; then
      printf 'changed after signing\n' >"$DIRECT_TEST_ROOT/late-checkout-change.txt"
    fi
    printf '{"id":"fixture-dmg-submission","status":"%s"}\n' "${FIXTURE_DMG_NOTARY_STATUS:-$status}"
  else
    printf '{"id":"fixture-app-submission","status":"%s"}\n' "$status"
  fi
  exit 0
fi
if [[ "${1:-}" == "stapler" ]]; then
  exit 0
fi
exit 2
STUB

cat >"$BIN_DIR/hdiutil" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  create)
    output="${!#}"
    while [[ "$1" != "-srcfolder" ]]; do shift; done
    folder="$2"
    if [[ "${FIXTURE_STALE_DMG:-}" == "1" ]]; then
      printf 'different same-team executable\n' >"$folder/RepoPress Studio.app/Contents/MacOS/PersonalSitePublisherMac"
    fi
    /usr/bin/ditto -c -k "$folder" "$output"
    ;;
  attach)
    [[ " $* " == *" -readonly "* ]] || exit 2
    archive="${!#}"
    while [[ "$1" != "-mountpoint" ]]; do shift; done
    /usr/bin/ditto -x -k "$archive" "$2"
    ;;
  detach)
    [[ "$2" == */dmg-contents.* ]] || exit 2
    ;;
  *) exit 2 ;;
esac
STUB

cat >"$BIN_DIR/promotion-python" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$#" -ge 3 && "$2" == */.repopress-release-build* && -d "$2/candidate" ]]; then
  {
    cat <<'PY'
import os
from pathlib import Path
replace_file = os.replace


def fail_one_promotion(source, destination):
    path = Path(source)
    if path.parent.name == "candidate" and path.suffix == ".dmg":
        raise OSError("simulated failure installing the staged DMG")
    return replace_file(source, destination)


os.replace = fail_one_promotion
PY
    cat
  } | /usr/bin/python3 "$@"
else
  exec /usr/bin/python3 "$@"
fi
STUB

cat >"$BIN_DIR/spctl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
exit 0
STUB

cat >"$BIN_DIR/generate_appcast" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
output=""
prefix=""
channel="stable"
archive_dir="${!#}"
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --download-url-prefix) prefix="$2"; shift 2 ;;
    --channel) channel="$2"; shift 2 ;;
    -o) output="$2"; shift 2 ;;
    --account|--maximum-deltas) shift 2 ;;
    *) shift ;;
  esac
done
zip_path="$(find "$archive_dir" -maxdepth 1 -name '*.zip' -print -quit)"
zip_name="$(basename "$zip_path")"
zip_size="$(wc -c < "$zip_path" | tr -d ' ')"
[[ "$output" == /* ]] || {
  echo "generate_appcast output must be absolute" >&2
  exit 3
}
signature_b64="$(python3 - "$zip_path" <<'PY'
import base64, hashlib, sys
from pathlib import Path

Q = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = (-121665 * pow(121666, Q - 2, Q)) % Q
I = pow(2, (Q - 1) // 4, Q)
def xr(y):
    xx = (y*y - 1) * pow(D*y*y + 1, Q - 2, Q) % Q
    x = pow(xx, (Q + 3) // 8, Q)
    if (x*x - xx) % Q: x = (x * I) % Q
    return Q - x if x & 1 else x
BY = 4 * pow(5, Q - 2, Q) % Q
B = (xr(BY), BY, 1, xr(BY) * BY % Q)
def add(P, R):
    X1,Y1,Z1,T1=P; X2,Y2,Z2,T2=R
    A=(Y1-X1)*(Y2-X2)%Q; Bv=(Y1+X1)*(Y2+X2)%Q; C=2*D*T1*T2%Q; Dv=2*Z1*Z2%Q
    E,F,G,H=(Bv-A)%Q,(Dv-C)%Q,(Dv+C)%Q,(Bv+A)%Q
    return (E*F%Q,G*H%Q,F*G%Q,E*H%Q)
def mul(P, e):
    res=(0,1,1,0); cur=P
    while e:
        if e & 1: res=add(res,cur)
        cur=add(cur,cur); e>>=1
    return res
def enc(P):
    X,Y,Z,_=P; zi=pow(Z,Q-2,Q); x,y=(X*zi)%Q,(Y*zi)%Q
    b=bytearray(y.to_bytes(32,"little"))
    if x & 1: b[31]|=0x80
    return bytes(b)
msg = Path(sys.argv[1]).read_bytes()
h = bytearray(hashlib.sha512(b"\x42" * 32).digest())
h[0] &= 248; h[31] &= 127; h[31] |= 64
a = int.from_bytes(h[:32], "little")
pub = enc(mul(B, a))
r = int.from_bytes(hashlib.sha512(bytes(h[32:]) + msg).digest(), "little") % L
R_enc = enc(mul(B, r))
k = int.from_bytes(hashlib.sha512(R_enc + pub + msg).digest(), "little") % L
S = (r + k * a) % L
print(base64.b64encode(R_enc + S.to_bytes(32, "little")).decode())
PY
)"
if [[ "$channel" == "beta" ]]; then
  channel_xml='<sparkle:channel>beta</sparkle:channel>'
else
  channel_xml=''
fi
cat >"$output" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
<channel><item>${channel_xml}<enclosure url="${prefix}${zip_name}" length="${zip_size}" sparkle:version="3" sparkle:edSignature="${signature_b64}" /></item></channel>
</rss>
XML
STUB

cat >"$BIN_DIR/generate_keys" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ " $* " == *" -p "* ]] || exit 2
printf '%s\n' "${FIXTURE_SPARKLE_PUBLIC_KEY:-IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=}"
STUB

chmod +x "$FIXTURE_ROOT/script/"*.sh "$BIN_DIR/"*
cat >"$FIXTURE_ROOT/.gitignore" <<'IGNORE'
artifacts/
dist/
IGNORE
git -C "$FIXTURE_ROOT" init -q
git -C "$FIXTURE_ROOT" add .
git -C "$FIXTURE_ROOT" \
  -c user.name="Direct Release Fixture" \
  -c user.email="fixture@example.invalid" \
  commit -qm "fixture"

common_environment=(
  "DIRECT_DISTRIBUTION_ROOT=$FIXTURE_ROOT"
  "DIRECT_TEST_ROOT=$FIXTURE_ROOT"
  "CODESIGN_TOOL=$BIN_DIR/codesign"
  "HDIUTIL_TOOL=$BIN_DIR/hdiutil"
  "SECURITY_TOOL=$BIN_DIR/security"
  "SPCTL_TOOL=$BIN_DIR/spctl"
  "XCRUN_TOOL=$BIN_DIR/xcrun"
  "SPARKLE_GENERATE_APPCAST_TOOL=$BIN_DIR/generate_appcast"
  "SPARKLE_GENERATE_KEYS_TOOL=$BIN_DIR/generate_keys"
  "CODESIGN_LOG=$TMP_DIR/codesign.log"
  "DMG_SIGN_MARKER=$TMP_DIR/dmg-signed.marker"
)
identity="Developer ID Application: Fixture (TEAM123456)"

python3 - "$FIXTURE_ROOT/Packaging/DirectDistribution.entitlements" <<'PY'
import plistlib
from pathlib import Path
import sys

with Path(sys.argv[1]).open("rb") as handle:
    entitlements = plistlib.load(handle)
if entitlements.get("com.apple.security.app-sandbox") is True:
    raise SystemExit("fixture direct entitlements unexpectedly enable App Sandbox")
PY

dry_output="$(env "${common_environment[@]}" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
  --dry-run --output-dir "$FIXTURE_ROOT/artifacts/dry")"
grep -Fq "configure before release" <<<"$dry_output" \
  || fail "dry-run did not clearly report missing credentials"
grep -Fq "did not build, sign, contact Apple, or prove notarization" <<<"$dry_output" \
  || fail "dry-run overstated its evidence"

assert_notice_pin_rejected() {
  local identity="$1" field="$2" value="$3" diagnostic="$4" output
  python3 - "$ROOT_DIR/Package.resolved" "$FIXTURE_ROOT/Package.resolved" "$identity" "$field" "$value" <<'PY'
import json
from pathlib import Path
import sys

source, fixture, identity, field, value = sys.argv[1:]
payload = json.loads(Path(source).read_text(encoding="utf-8"))
state = next(pin["state"] for pin in payload["pins"] if pin["identity"] == identity)
if value:
    state[field] = value
else:
    del state[field]
Path(fixture).write_text(json.dumps(payload) + "\n", encoding="utf-8")
PY
  if output="$(env "${common_environment[@]}" bash "$ROOT_DIR/script/package_direct_release.sh" --dry-run 2>&1)"; then
    fail "accepted an invalid $identity $field pin"
  fi
  grep -Fq "$diagnostic" <<<"$output" || fail "unexpected $identity $field diagnostic: $output"
}
assert_notice_pin_rejected swift-tree-sitter revision 0000000000000000000000000000000000000000 \
  "NOTICE-MANIFEST dependency declaration does not match Package.resolved for swift-tree-sitter"
assert_notice_pin_rejected swift-tree-sitter revision 08ef81e "requires a full revision-only pin"
assert_notice_pin_rejected swift-tree-sitter branch main "requires a full revision-only pin"
assert_notice_pin_rejected swift-tree-sitter version 0.25.0 "requires a full revision-only pin"
assert_notice_pin_rejected tree-sitter version "" "lacks version or revision for third-party notice dependency: tree-sitter"
cp "$ROOT_DIR/Package.resolved" "$FIXTURE_ROOT/"

github_dry_output="$(env "${common_environment[@]}" bash "$ROOT_DIR/script/package_direct_release.sh" --github-releases --dry-run)"
grep -Fq '/releases/download/v1.2-build3' <<<"$github_dry_output" \
  || fail "GitHub ZIP directory must use the configured version and build"
if env "${common_environment[@]}" REPOPRESS_UPDATE_CHANNEL=beta \
  bash "$ROOT_DIR/script/package_direct_release.sh" --github-releases --dry-run >/dev/null 2>&1; then
  fail "GitHub latest feed accepted a beta release"
fi

if env "${common_environment[@]}" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --dry-run --output-dir "$FIXTURE_ROOT" >/dev/null 2>&1; then
  fail "unsafe output directory was accepted"
fi

env "${common_environment[@]}" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
  --prepare --output-dir "$FIXTURE_ROOT/artifacts/prepare" >/dev/null
prepared_app="$FIXTURE_ROOT/artifacts/prepare/prepared-RepoPress-Studio-1.2/RepoPress Studio.app"
prepare_lock="$FIXTURE_ROOT/artifacts/prepare/.repopress-direct.build-lock"
mkdir "$prepare_lock"
touch "$prepared_app/keep-while-locked"
if env "${common_environment[@]}" bash "$ROOT_DIR/script/package_direct_release.sh" \
  --prepare --output-dir "$FIXTURE_ROOT/artifacts/prepare" >"$TMP_DIR/locked-prepare.log" 2>&1; then
  fail "prepare ignored an active output lock"
fi
grep -Fq "packaging lock is busy" "$TMP_DIR/locked-prepare.log" || fail "unexpected lock failure"
rmdir "$prepare_lock"
if env "${common_environment[@]}" PERSONAL_SITE_PUBLISHER_CLOUD_PROVISIONING_PROFILE=fixture \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
  --prepare --output-dir "$FIXTURE_ROOT/artifacts/prepare" >"$TMP_DIR/cloud-prepare.log" 2>&1; then
  fail "prepare allowed ad-hoc CloudKit signing"
fi
grep -Fq 'CloudKit requires a signed release build' "$TMP_DIR/cloud-prepare.log" || fail "unexpected cloud failure"
[[ -f "$prepared_app/keep-while-locked" ]] || fail "rejected prepare replaced the existing app"
[[ -x "$prepared_app/Contents/MacOS/PersonalSitePublisherMac" ]] \
  || fail "prepare mode did not create the inspection app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :PersonalSitePublisherDistributionChannel' \
  "$prepared_app/Contents/Info.plist")" == "Direct" ]] \
  || fail "prepare mode did not preserve the Direct channel marker"
env "${common_environment[@]}" PERSONAL_SITE_PUBLISHER_DIST_DIR="$TMP_DIR/github-build" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
  --github-releases --prepare --output-dir "$FIXTURE_ROOT/artifacts/github" >/dev/null
github_info="$FIXTURE_ROOT/artifacts/github/prepared-RepoPress-Studio-1.2/RepoPress Studio.app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$github_info")" \
  == "https://github.com/lldynamics/RepoPress-Studio-Public/releases/latest/download/stable-appcast.xml" ]] \
  || fail "prepared app omitted the stable GitHub feed"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$github_info")" \
  == "8JyukKi8EaTKEk1poKBmtMeCsnOh6zAlMhfJebGCQDI=" ]] \
  || fail "GitHub release does not contain the stable build 15 update key"
for notice_file in \
  NOTICE-MANIFEST.txt \
  Sparkle-LICENSE.txt \
  TreeSitter-LICENSE.txt \
  Tiktoken-Encoding-Data.txt; do
  cmp -s "$FIXTURE_ROOT/Packaging/ThirdPartyNotices/$notice_file" \
    "$prepared_app/Contents/Resources/ThirdPartyNotices/$notice_file" \
    || fail "prepare mode omitted or altered the $notice_file third-party notice"
done

release_output="$FIXTURE_ROOT/artifacts/release"
if mismatch_output="$(env "${common_environment[@]}" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="wrong-public-key" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$FIXTURE_ROOT/artifacts/key-mismatch" 2>&1)"; then
  fail "release mode accepted a public key that does not match the Keychain account"
fi
grep -Fq "does not match the Keychain private key account" <<<"$mismatch_output" \
  || fail "public-key mismatch failed without an explicit diagnostic"

if share_principal_output="$(env "${common_environment[@]}" \
  FIXTURE_SHARE_PRINCIPAL_CLASS="__MISSING__" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$FIXTURE_ROOT/artifacts/rejected-share-principal" 2>&1)"; then
  fail "release mode accepted a Share extension without its principal class"
fi
grep -Fq "RepoPress Share extension principal class is invalid" <<<"$share_principal_output" \
  || fail "missing Share principal class failed without an explicit diagnostic"

if shortcut_extension_output="$(env "${common_environment[@]}" \
  FIXTURE_SHORTCUT_EXTENSION_POINT="com.example.fixture.wrong-extension" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$FIXTURE_ROOT/artifacts/rejected-shortcut-extension-point" 2>&1)"; then
  fail "release mode accepted a Shortcuts extension with the wrong extension point"
fi
grep -Fq "RepoPress Shortcuts extension point is invalid" <<<"$shortcut_extension_output" \
  || fail "wrong Shortcuts extension point failed without an explicit diagnostic"
[[ ! -s "$TMP_DIR/codesign.log" ]] \
  || fail "extension registration rejection reached signing"

env "${common_environment[@]}" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$release_output" >/dev/null

artifact_base="RepoPress-Studio-1.2"
signed_app="$release_output/$artifact_base/RepoPress Studio.app"
zip_path="$release_output/$artifact_base-macOS.zip"
dmg_path="$release_output/$artifact_base-macOS.dmg"
manifest_path="$release_output/$artifact_base-manifest.json"
checksum_path="$release_output/$artifact_base.sha256"
appcast_path="$release_output/stable-appcast.xml"
for artifact in "$signed_app" "$zip_path" "$dmg_path" "$manifest_path" "$checksum_path" "$appcast_path"; do
  [[ -e "$artifact" ]] || fail "release mode omitted $artifact"
done
for notice_file in \
  NOTICE-MANIFEST.txt \
  Sparkle-LICENSE.txt \
  TreeSitter-LICENSE.txt \
  Tiktoken-Encoding-Data.txt; do
  cmp -s "$FIXTURE_ROOT/Packaging/ThirdPartyNotices/$notice_file" \
    "$signed_app/Contents/Resources/ThirdPartyNotices/$notice_file" \
    || fail "release mode omitted or altered the $notice_file third-party notice"
done

sandbox_rejected_output="$FIXTURE_ROOT/artifacts/rejected-sandbox"
if sandbox_output="$(env "${common_environment[@]}" \
  FIXTURE_MAIN_APP_SANDBOX="true" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$sandbox_rejected_output" 2>&1)"; then
  fail "release mode accepted a main app with App Sandbox enabled"
fi
grep -Fq "signed app unexpectedly enables App Sandbox" <<<"$sandbox_output" \
  || fail "sandbox-enabled main app failed without an explicit diagnostic"

sandbox_rejected_output="$FIXTURE_ROOT/artifacts/rejected-extra-right"
if sandbox_output="$(env "${common_environment[@]}" \
  FIXTURE_EXTRA_RIGHT="com.apple.security.network.server" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$sandbox_rejected_output" 2>&1)"; then
  fail "release mode accepted a main app with an unrecorded permission"
fi
grep -Fq "signed app entitlement key mismatch" <<<"$sandbox_output" \
  || fail "main app with extra permission failed without an explicit diagnostic"

python3 - "$TMP_DIR/codesign.log" <<'PY'
from pathlib import Path
import sys

lines = [line for line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if " --sign " in f" {line} "]
targets = [line.split()[-1] for line in lines]
expected = ["Installer.xpc", "Downloader.xpc", "Autoupdate", "Updater.app", "Sparkle.framework"]
if len(targets) < len(expected) or any(not target.endswith(suffix) for target, suffix in zip(targets, expected)):
    raise SystemExit(f"unexpected Sparkle signing order: {targets}")
if "--entitlements" not in lines[1]:
    raise SystemExit("Downloader.xpc was re-signed without retained entitlements")
share_lines = [index for index, line in enumerate(lines) if line.endswith("RepoPressShareExtension.appex")]
shortcut_lines = [index for index, line in enumerate(lines) if line.endswith("RepoPressShortcutExtension.appex")]
host_lines = [index for index, line in enumerate(lines) if line.endswith("RepoPress Studio.app")]
if not share_lines or len(share_lines) != len(shortcut_lines) or len(shortcut_lines) != len(host_lines) or any(not (share < shortcut < host) for share, shortcut, host in zip(share_lines, shortcut_lines, host_lines)):
    raise SystemExit("both extensions must be independently signed before the host app")
if "--entitlements" not in lines[share_lines[0]] or "--options runtime" not in lines[share_lines[0]]:
    raise SystemExit("Share extension signing omitted hardened runtime or entitlements")
if "--entitlements" not in lines[shortcut_lines[0]] or "--options runtime" not in lines[shortcut_lines[0]]:
    raise SystemExit("Shortcuts extension signing omitted hardened runtime or entitlements")
if any("--deep" in line for line in lines):
    raise SystemExit("nested code was re-signed with --deep")
dmg_lines = [line for line in lines if line.split()[-1].endswith(".dmg")]
if len(dmg_lines) != 1:
    raise SystemExit(f"expected exactly one DMG signing operation: {dmg_lines}")
dmg_line = dmg_lines[0]
for required in ("--force", "--timestamp", "--sign"):
    if required not in dmg_line:
        raise SystemExit(f"DMG signing omitted {required}: {dmg_line}")
if "--options" in dmg_line or "--deep" in dmg_line:
    raise SystemExit(f"DMG signing used an inappropriate nested-code option: {dmg_line}")
PY

python3 - "$manifest_path" "$(git -C "$FIXTURE_ROOT" rev-parse HEAD)" <<'PY'
import json
from pathlib import Path
import sys

payload = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert payload["schemaVersion"] == 1, payload
assert payload["product"]["distributionChannel"] == "Direct", payload
assert payload["product"]["marketingVersion"] == "1.2", payload
assert payload["product"]["buildNumber"] == "3", payload
assert payload["signing"]["kind"] == "Developer ID Application", payload
assert payload["signing"]["teamIdentifier"] == "TEAM123456", payload
assert payload["signing"]["hardenedRuntime"] is True, payload
assert payload["notarization"]["app"]["status"] == "Accepted", payload
assert payload["notarization"]["dmg"]["status"] == "Accepted", payload
assert payload["updates"]["channel"] == "stable", payload
assert payload["artifacts"]["appcast"]["path"] == "stable-appcast.xml", payload
assert payload["source"]["commit"] == sys.argv[2], payload
assert payload["source"]["isDirty"] is False, payload
assert payload["reproducibility"]["byteForByteReproducible"] is False, payload
PY

env "${common_environment[@]}" \
  DIRECT_DISTRIBUTION_APP_BUNDLE_PATH="$signed_app" \
  DIRECT_DISTRIBUTION_DMG_PATH="$dmg_path" \
  DIRECT_DISTRIBUTION_ZIP_PATH="$zip_path" \
  DIRECT_DISTRIBUTION_MANIFEST_PATH="$manifest_path" \
  DIRECT_DISTRIBUTION_CHECKSUM_PATH="$checksum_path" \
  DIRECT_DISTRIBUTION_APPCAST_PATH="$appcast_path" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --validate --output-dir "$release_output" >/dev/null

snapshot_release() {
  python3 - "$release_output" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
entries = []
for path in sorted(root.rglob("*")):
    relative = path.relative_to(root).as_posix()
    if path.is_symlink():
        entries.append((relative, "symlink", str(path.readlink())))
    elif path.is_file():
        entries.append((relative, "file", hashlib.sha256(path.read_bytes()).hexdigest()))
    else:
        entries.append((relative, "directory"))
print(json.dumps(entries))
PY
}
release_snapshot="$(snapshot_release)"
expect_rebuild_failure() {
  local expected_diagnostic="$1"
  shift
  local output=""
  if output="$(env "${common_environment[@]}" \
    DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
    DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
    REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
    REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
    REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
    "$@" bash "$ROOT_DIR/script/package_direct_release.sh" --release --output-dir "$release_output" 2>&1)"; then
    fail "same-version rebuild unexpectedly accepted: $expected_diagnostic"
  fi
  grep -Fq "$expected_diagnostic" <<<"$output" || fail "wrong rebuild diagnostic: $output"
  [[ "$(snapshot_release)" == "$release_snapshot" ]] \
    || fail "failed rebuild changed the previous complete release"
}

expect_rebuild_failure "did not return Accepted" FIXTURE_DMG_NOTARY_STATUS=Invalid
expect_rebuild_failure "DMG app content differs" FIXTURE_STALE_DMG=1
expect_rebuild_failure "built app source identity differs" FIXTURE_BUILT_SOURCE_REVISION=1111111111111111111111111111111111111111
expect_rebuild_failure "promotion failed and old outputs were restored" PYTHON_TOOL="$BIN_DIR/promotion-python"
expect_rebuild_failure "release source checkout changed" FIXTURE_NOTARY_CHECKOUT_DRIFT=1
rm "$FIXTURE_ROOT/late-checkout-change.txt"

tampered_source="$FIXTURE_ROOT/artifacts/tampered-source"
mkdir "$tampered_source"
python3 - "$manifest_path" "$tampered_source/${manifest_path##*/}" "$tampered_source/sums.sha256" \
  "$zip_path" "$dmg_path" "$appcast_path" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

original, manifest, sums, zip_path, dmg_path, appcast = map(Path, sys.argv[1:])
payload = json.loads(original.read_text())
payload["source"]["commit"] = "2" * 40
manifest.write_text(json.dumps(payload))
sums.write_text("".join(
    f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n"
    for path in (manifest, zip_path, dmg_path, appcast)
))
PY
if tampered_source_output="$(env "${common_environment[@]}" \
  bash "$ROOT_DIR/script/package_direct_release.sh" --validate --output-dir "$release_output" \
    --app-bundle "$signed_app" --dmg "$dmg_path" --zip "$zip_path" --appcast "$appcast_path" \
    --manifest "$tampered_source/${manifest_path##*/}" --checksums "$tampered_source/sums.sha256" 2>&1)"; then
  fail "validate mode accepted a manifest claiming another source revision"
fi
grep -Fq "source manifest does not match the clean revision in the signed app" <<<"$tampered_source_output" \
  || fail "source identity mismatch failed without an explicit diagnostic"

for notice_file in \
  NOTICE-MANIFEST.txt \
  Sparkle-LICENSE.txt \
  TreeSitter-LICENSE.txt \
  Tiktoken-Encoding-Data.txt; do
  bundled_notice="$signed_app/Contents/Resources/ThirdPartyNotices/$notice_file"
  mv "$bundled_notice" "$bundled_notice.missing"
  if missing_notice_output="$(env "${common_environment[@]}" \
    DIRECT_DISTRIBUTION_APP_BUNDLE_PATH="$signed_app" \
    DIRECT_DISTRIBUTION_DMG_PATH="$dmg_path" \
    DIRECT_DISTRIBUTION_ZIP_PATH="$zip_path" \
    DIRECT_DISTRIBUTION_MANIFEST_PATH="$manifest_path" \
    DIRECT_DISTRIBUTION_CHECKSUM_PATH="$checksum_path" \
    DIRECT_DISTRIBUTION_APPCAST_PATH="$appcast_path" \
    bash "$ROOT_DIR/script/package_direct_release.sh" \
      --validate --output-dir "$release_output" 2>&1)"; then
    fail "validate mode accepted an app without $notice_file"
  fi
  grep -Fq "bundled third-party notice is missing: $notice_file" <<<"$missing_notice_output" \
    || fail "missing $notice_file failed without an explicit diagnostic"
  mv "$bundled_notice.missing" "$bundled_notice"

  printf '\nfixture notice tampering\n' >>"$bundled_notice"
  if tampered_notice_output="$(env "${common_environment[@]}" \
    DIRECT_DISTRIBUTION_APP_BUNDLE_PATH="$signed_app" \
    DIRECT_DISTRIBUTION_DMG_PATH="$dmg_path" \
    DIRECT_DISTRIBUTION_ZIP_PATH="$zip_path" \
    DIRECT_DISTRIBUTION_MANIFEST_PATH="$manifest_path" \
    DIRECT_DISTRIBUTION_CHECKSUM_PATH="$checksum_path" \
    DIRECT_DISTRIBUTION_APPCAST_PATH="$appcast_path" \
    bash "$ROOT_DIR/script/package_direct_release.sh" \
      --validate --output-dir "$release_output" 2>&1)"; then
    fail "validate mode accepted an app with altered $notice_file"
  fi
  grep -Fq "bundled third-party notice differs from Packaging/ThirdPartyNotices/$notice_file" \
    <<<"$tampered_notice_output" \
    || fail "altered $notice_file failed without an explicit diagnostic"
  cp "$FIXTURE_ROOT/Packaging/ThirdPartyNotices/$notice_file" "$bundled_notice"
done

if dmg_team_output="$(env "${common_environment[@]}" \
  DMG_TEAM_IDENTIFIER="OTHERTEAM1" \
  DIRECT_DISTRIBUTION_APP_BUNDLE_PATH="$signed_app" \
  DIRECT_DISTRIBUTION_DMG_PATH="$dmg_path" \
  DIRECT_DISTRIBUTION_ZIP_PATH="$zip_path" \
  DIRECT_DISTRIBUTION_MANIFEST_PATH="$manifest_path" \
  DIRECT_DISTRIBUTION_CHECKSUM_PATH="$checksum_path" \
  DIRECT_DISTRIBUTION_APPCAST_PATH="$appcast_path" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --validate --output-dir "$release_output" 2>&1)"; then
  fail "validate mode accepted a DMG signed by a different team"
fi
grep -Fq "app and DMG signatures use different teams" <<<"$dmg_team_output" \
  || fail "DMG team mismatch failed without an explicit diagnostic"

beta_appcast="$FIXTURE_ROOT/artifacts/beta-appcast.xml"
env "${common_environment[@]}" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_CHANNEL="beta" \
  bash "$ROOT_DIR/script/generate_direct_appcast.sh" \
    --archive "$zip_path" --output "$beta_appcast" >/dev/null
grep -Fq '<sparkle:channel>beta</sparkle:channel>' "$beta_appcast" \
  || fail "beta appcast omitted its beta channel"
if grep -Fq '<sparkle:channel>stable</sparkle:channel>' "$appcast_path"; then
  fail "stable appcast incorrectly carries a stable channel"
fi

rerun_appcast="$FIXTURE_ROOT/artifacts/rerun-appcast.xml"
cp "$appcast_path" "$rerun_appcast"
env "${common_environment[@]}" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  bash "$ROOT_DIR/script/generate_direct_appcast.sh" \
    --archive "$zip_path" --output "$rerun_appcast" >/dev/null

tampered_dir="$FIXTURE_ROOT/artifacts/tampered-appcast"
mkdir -p "$tampered_dir"
cp "$manifest_path" "$tampered_dir/manifest.json"
cp "$appcast_path" "$tampered_dir/appcast.xml"
python3 - "$tampered_dir/appcast.xml" "$tampered_dir/manifest.json" "$tampered_dir/sums.sha256" "$zip_path" "$dmg_path" <<'PY'
import base64, hashlib, json, re, sys
from pathlib import Path

appcast_p, manifest_p, sums_p, zip_p, dmg_p = [Path(a) for a in sys.argv[1:6]]
xml = appcast_p.read_text(encoding="utf-8")
bad_sig = base64.b64encode(b"\x00" * 64).decode()
xml = re.sub(r'sparkle:edSignature="[^"]+"', f'sparkle:edSignature="{bad_sig}"', xml)
appcast_p.write_text(xml, encoding="utf-8")
data = json.loads(manifest_p.read_text(encoding="utf-8"))
def h(p): return hashlib.sha256(p.read_bytes()).hexdigest()
data["artifacts"]["appcast"]["sha256"] = h(appcast_p)
data["artifacts"]["appcast"]["sizeBytes"] = appcast_p.stat().st_size
manifest_p.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
sums_p.write_text(
    "\n".join(f"{h(p)}  {p.name}" for p in (zip_p, dmg_p, manifest_p, appcast_p)) + "\n",
    encoding="utf-8",
)
PY
if tampered_output="$(env "${common_environment[@]}" \
  DIRECT_DISTRIBUTION_APP_BUNDLE_PATH="$signed_app" \
  DIRECT_DISTRIBUTION_DMG_PATH="$dmg_path" \
  DIRECT_DISTRIBUTION_ZIP_PATH="$zip_path" \
  DIRECT_DISTRIBUTION_MANIFEST_PATH="$tampered_dir/manifest.json" \
  DIRECT_DISTRIBUTION_CHECKSUM_PATH="$tampered_dir/sums.sha256" \
  DIRECT_DISTRIBUTION_APPCAST_PATH="$tampered_dir/appcast.xml" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --validate --output-dir "$release_output" 2>&1)"; then
  fail "validate mode accepted a tampered appcast EdDSA signature"
fi
grep -Fq "EdDSA signature does not match" <<<"$tampered_output" \
  || fail "tampered appcast signature failed without an explicit diagnostic"

invalid_output="$FIXTURE_ROOT/artifacts/rejected"
if rejection_output="$(env "${common_environment[@]}" \
  DIRECT_DISTRIBUTION_APPLICATION_IDENTITY="$identity" \
  DIRECT_DISTRIBUTION_NOTARY_PROFILE="Fixture-Notary" \
  REPOPRESS_UPDATE_FEED_URL="https://updates.example.invalid/stable-appcast.xml" \
  REPOPRESS_UPDATE_PUBLIC_ED_KEY="IVL40Zt5HSRFMkLhXy6rbLfP+ntqXtMAl5YOBpiB2xI=" \
  REPOPRESS_UPDATE_DOWNLOAD_URL_PREFIX="https://updates.example.invalid/downloads" \
  NOTARY_STATUS="Invalid" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --release --output-dir "$invalid_output" 2>&1)"; then
  fail "release mode accepted a rejected notarization result"
fi
grep -Fq "did not return Accepted" <<<"$rejection_output" \
  || fail "rejected notarization failed without an explicit status error"

if env "${common_environment[@]}" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --validate --output-dir "$release_output" >/dev/null 2>&1; then
  fail "validate mode accepted an omitted artifact set"
fi

python3 - "$FIXTURE_ROOT/Package.resolved" <<'PY'
import json
from pathlib import Path
import sys

path = Path(sys.argv[1])
payload = json.loads(path.read_text(encoding="utf-8"))
for pin in payload["pins"]:
    if pin["identity"] == "sparkle":
        pin["state"]["version"] = "9.9.9"
        break
else:
    raise SystemExit("fixture Package.resolved has no sparkle pin")
path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
PY
if package_pin_output="$(env "${common_environment[@]}" \
  DIRECT_DISTRIBUTION_APP_BUNDLE_PATH="$signed_app" \
  DIRECT_DISTRIBUTION_DMG_PATH="$dmg_path" \
  DIRECT_DISTRIBUTION_ZIP_PATH="$zip_path" \
  DIRECT_DISTRIBUTION_MANIFEST_PATH="$manifest_path" \
  DIRECT_DISTRIBUTION_CHECKSUM_PATH="$checksum_path" \
  DIRECT_DISTRIBUTION_APPCAST_PATH="$appcast_path" \
  bash "$ROOT_DIR/script/package_direct_release.sh" \
    --validate --output-dir "$release_output" 2>&1)"; then
  fail "validate mode accepted a NOTICE-MANIFEST pin that differs from Package.resolved"
fi
grep -Fq "NOTICE-MANIFEST dependency declaration does not match Package.resolved for sparkle" \
  <<<"$package_pin_output" \
  || fail "Package.resolved pin mismatch failed without an explicit dependency diagnostic"

python3 -B "$ROOT_DIR/script/test_verify_cloud_signature.py"
echo "direct release package test: passed"
