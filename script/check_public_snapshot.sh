#!/usr/bin/env bash
set -euo pipefail

REMOTE_HISTORY_ONLY=0
if [[ "${1:-}" == "--remote-history" ]]; then
  REMOTE_HISTORY_ONLY=1
  shift
  [[ "$#" -eq 1 ]] || {
    echo "usage: check_public_snapshot.sh --remote-history <public-git-checkout>" >&2
    exit 2
  }
fi
ROOT_INPUT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
[[ -d "$ROOT_INPUT" ]] || {
  echo "public snapshot gate: directory is missing: $ROOT_INPUT" >&2
  exit 1
}
ROOT_DIR="$(cd "$ROOT_INPUT" && pwd -P)"

command -v python3 >/dev/null 2>&1 || {
  echo "public snapshot gate: python3 is required" >&2
  exit 1
}
command -v shasum >/dev/null 2>&1 || {
  echo "public snapshot gate: shasum is required" >&2
  exit 1
}

fail() {
  echo "public snapshot gate: $*" >&2
  exit 1
}

check_git_history() {
  local private_path=""
  local objects=""
  local object=""
  local object_path=""
  local historical_private_paths=()
  for private_path in \
    RELEASE_CHECKLIST.md \
    APP_STORE_CHECKLIST.md \
    README.public.md \
    BrowserExtension/release-ledger.json \
    docs/private-release \
    docs/release-screenshots \
    docs/app-store \
    docs/app-store-screenshots \
    docs/browser-extension-store-assets \
    docs/release-evidence; do
    objects="$(git -C "$ROOT_DIR" rev-list --objects --all -- "$private_path" 2>/dev/null)" \
      || fail "Git history traversal failed; history was not verified"
    while IFS= read -r object; do
      # Commit/tree refs can produce object IDs without a path even for an
      # absent pathspec. Only named objects prove that this path is reachable.
      [[ "$object" == *' '* ]] || continue
      object_path="${object#* }"
      if [[ "$object_path" == "$private_path" || "$object_path" == "$private_path/"* ]]; then
        historical_private_paths+=("$private_path")
        break
      fi
    done <<<"$objects"
  done
  if [[ "${#historical_private_paths[@]}" -gt 0 ]]; then
    printf 'public snapshot gate: private path is reachable from Git history:\n' >&2
    printf '  - %s\n' "${historical_private_paths[@]}" >&2
    return 1
  fi
}

if [[ "$REMOTE_HISTORY_ONLY" == "1" ]]; then
  ROOT_DIR="$(git -C "$ROOT_DIR" rev-parse --show-toplevel 2>/dev/null)" \
    || fail "public history preflight requires a Git checkout"
  git -C "$ROOT_DIR" rev-parse --verify HEAD >/dev/null 2>&1 \
    || fail "public history preflight requires a committed Git checkout"
  fetch_options=(--prune --no-tags --no-recurse-submodules)
  if [[ "$(git -C "$ROOT_DIR" rev-parse --is-shallow-repository)" == "true" ]]; then
    fetch_options+=(--unshallow)
  fi
  # Refresh every remote branch and tag, including histories absent from a
  # single-branch clone. Tags use a separate tracking namespace; local tags
  # and branch checkouts are not rewritten. Never change the remote history.
  git -C "$ROOT_DIR" fetch "${fetch_options[@]}" origin \
    '+refs/heads/*:refs/remotes/origin/*' \
    '+refs/tags/*:refs/remotes/public-snapshot-tags/*' >/dev/null 2>&1 \
    || fail "public remote refs could not be refreshed; history was not verified"
  [[ "$(git -C "$ROOT_DIR" rev-parse --is-shallow-repository)" == "false" ]] \
    || fail "public remote history remains shallow; history was not verified"
  check_git_history
  echo "public snapshot gate: all remote branch and tag histories passed"
  exit 0
fi

relative_path() {
  local file_name="$1"
  printf '%s' "${file_name#"$ROOT_DIR"/}"
}

reference_from_hit() {
  local hit="$1"
  local matched_file="${hit%%:*}"
  local remainder="${hit#*:}"
  local line_number="${remainder%%:*}"
  printf '%s:%s' "$(relative_path "$matched_file")" "$line_number"
}

required_paths=(
  .dockerignore
  .gitignore
  .swift-format
  .github/CODEOWNERS
  .github/dependabot.yml
  .github/workflows/quality.yml
  CONTRIBUTING.md
  LICENSE
  Package.resolved
  Package.swift
  README.md
  docs/README.md
  docs/quick-start.en.md
  docs/direct-release.md
  docs/release-versioning.md
  docs/performance-profiling.md
  docs/module-dependencies.md
  SECURITY.md
  TRADEMARKS.md
  Packaging/ThirdPartyNotices
  ShareExtension/RepoPressShareExtension.xcodeproj/project.pbxproj
  ShareExtension/Distribution.entitlements
  ShortcutExtension/RepoPressShortcutExtension.xcodeproj/project.pbxproj
  ShortcutExtension/Distribution.entitlements
  Sources
  Shared/RepoPressCoreContracts/swift/Package.swift
  Shared/RepoPressCoreContracts/swift/source-lock.json
  Shared/RepoPressCoreContracts/swift/verify-source.py
  Tests
  script/check_public_snapshot.sh
  script/public-scan-fixture-allowlist.txt
)

for path in "${required_paths[@]}"; do
  [[ -e "$ROOT_DIR/$path" ]] || fail "required public file is missing: $path"
done

python3 "$ROOT_DIR/Shared/RepoPressCoreContracts/swift/verify-source.py" \
  || fail "shared RepoPress Swift source snapshot digest does not verify"

expected_license_sha256="3f3d9e0024b1921b067d6f7f88deb4a60cbe7a78e76c64e3f1d7fc3b779b9d04"
actual_license_sha256="$(shasum -a 256 "$ROOT_DIR/LICENSE" | awk '{print $1}')"
[[ "$actual_license_sha256" == "$expected_license_sha256" ]] \
  || fail "LICENSE must be the unmodified Mozilla Public License 2.0 text"
grep -Fq 'RepoPress is open-source software under the Mozilla Public License 2.0 (`MPL-2.0`).' \
  "$ROOT_DIR/README.md" \
  || fail "README.md must identify MPL-2.0 as the project license"
grep -Fq '`TRADEMARKS.md`' "$ROOT_DIR/README.md" \
  || fail "README.md must link the trademark policy"

forbidden_paths=(
  RELEASE_CHECKLIST.md
  APP_STORE_CHECKLIST.md
  README.public.md
  BrowserExtension/release-ledger.json
  docs/private-release
  docs/release-screenshots
  docs/app-store
  docs/app-store-screenshots
  docs/browser-extension-store-assets
  docs/release-evidence
  dist
  audit
  output
  script/export_public_snapshot.sh
  script/test_public_snapshot_export.sh
  script/public-repository
  script/archive
)

for path in "${forbidden_paths[@]}"; do
  [[ ! -e "$ROOT_DIR/$path" ]] || fail "private or generated path is present: $path"
done

blocked_directories=()
while IFS= read -r -d '' directory; do
  blocked_directories+=("$(relative_path "$directory")")
done < <(
  find "$ROOT_DIR" -path "$ROOT_DIR/.git" -prune -o -type d \
    \( -name '.build' -o -name '.swiftpm' -o -name '.codex' -o -name '.codex-audit' \
       -o -name '.claude' -o -name '.vscode' -o -name 'DerivedData' \
       -o -name '.DerivedData' -o -name 'xcuserdata' -o -name '__pycache__' \
       -o -name 'node_modules' -o -name 'dist' -o -name 'audit' -o -name 'output' \
       -o -name '*.xcresult' -o -name '*.trace' \) -print0
)
if [[ "${#blocked_directories[@]}" -gt 0 ]]; then
  printf 'public snapshot gate: generated or private directory found:\n' >&2
  printf '  - %s\n' "${blocked_directories[@]}" >&2
  exit 1
fi

symlinks=()
while IFS= read -r -d '' link; do
  symlinks+=("$(relative_path "$link")")
done < <(find "$ROOT_DIR" -path "$ROOT_DIR/.git" -prune -o -type l -print0)
if [[ "${#symlinks[@]}" -gt 0 ]]; then
  printf 'public snapshot gate: symbolic links are not allowed:\n' >&2
  printf '  - %s\n' "${symlinks[@]}" >&2
  exit 1
fi

workflow_files=()
while IFS= read -r workflow; do
  [[ -n "$workflow" ]] && workflow_files+=("$(relative_path "$workflow")")
done < <(find "$ROOT_DIR/.github/workflows" -type f -print | LC_ALL=C sort)

if [[ "${#workflow_files[@]}" -ne 1 || "${workflow_files[0]}" != ".github/workflows/quality.yml" ]]; then
  fail "only the public quality workflow may be exported"
fi

if git -C "$ROOT_DIR" rev-parse --verify HEAD >/dev/null 2>&1; then
  check_git_history
fi

blocked_files=()
while IFS= read -r -d '' file; do
  blocked_files+=("$(relative_path "$file")")
done < <(
  find "$ROOT_DIR" -path "$ROOT_DIR/.git" -prune -o -type f \
    \( -name '.DS_Store' -o -name '._*' -o -name '.env' -o -name '.env.*' \
       -o -name '*.credentials' -o -name '*.pem' -o -name '*.key' -o -name '*.p8' \
       -o -name '*.p12' -o -name '*.cer' -o -name '*.crt' -o -name '*.der' \
       -o -name '*.mobileprovision' -o -name '*.provisionprofile' \
       -o -name '*.jks' -o -name '*.keystore' -o -name '*.sqlite*' \
       -o -name '*.db*' -o -name '*.log' -o -name '*.dump' -o -name '*.har' \
       -o -name '*.pyc' -o -name '*.pyo' -o -name '*.pyd' -o -name '*.xcuserstate' \
       -o -name '*.profraw' -o -name '*.xcarchive' -o -name '*.dSYM' \
       -o -name '*.xcresult' -o -name '*.trace' \
       -o -name '*.dmg' -o -name '*.zip' -o -name '*.xpi' \) \
    -print0
)
if [[ "${#blocked_files[@]}" -gt 0 ]]; then
  printf 'public snapshot gate: blocked file type found:\n' >&2
  printf '  - %s\n' "${blocked_files[@]}" >&2
  exit 1
fi

unexpected_images=()
while IFS= read -r -d '' file; do
  relative="$(relative_path "$file")"
  case "$relative" in
    Sources/PersonalSitePublisherMac/Resources/AppIcon.icns)
      ;;
    *)
      unexpected_images+=("$relative")
      ;;
  esac
done < <(
  find "$ROOT_DIR" -path "$ROOT_DIR/.git" -prune -o -type f \
    \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.gif' \
       -o -iname '*.heic' -o -iname '*.tiff' -o -iname '*.webp' -o -iname '*.icns' \) \
    -print0
)
if [[ "${#unexpected_images[@]}" -gt 0 ]]; then
  printf 'public snapshot gate: unreviewed image found outside the extension icon allowlist:\n' >&2
  printf '  - %s\n' "${unexpected_images[@]}" >&2
  exit 1
fi

scan_allowlist="$ROOT_DIR/script/public-scan-fixture-allowlist.txt"
python3 - "$ROOT_DIR" "$scan_allowlist" <<'PY' || exit 1
import hashlib
from pathlib import Path
import re
import sys

root = Path(sys.argv[1]).resolve()
allowlist_path = Path(sys.argv[2])
allowlist = set()
if allowlist_path.is_file():
    allowlist = {
        line.strip()
        for line in allowlist_path.read_text(encoding="utf-8", errors="replace").splitlines()
        if line.strip()
    }

secret_patterns = [
    re.compile(rb"(?<![A-Za-z0-9._/-])(?:/Users/|file:///Users/)[A-Za-z0-9._-]+(?:/|[\"']|$)"),
    re.compile(rb"(?<![A-Za-z0-9._/-])(?:/home/|file:///home/)[A-Za-z0-9._-]+/"),
    re.compile(rb"(?<![A-Za-z0-9._/-])(?:/Volumes/|file:///Volumes/)[A-Za-z0-9._ -]+/"),
    re.compile(rb"github_pat_[A-Za-z0-9_]{20,}"),
    re.compile(rb"gh[pousr]_[A-Za-z0-9]{20,}"),
    re.compile(rb"glpat-[A-Za-z0-9_-]{20,}"),
    re.compile(rb"sk-[A-Za-z0-9_-]{20,}"),
    re.compile(rb"AKIA[0-9A-Z]{16}"),
    re.compile(rb"AIza[0-9A-Za-z_-]{35}"),
    re.compile(rb"xox[baprs]-[0-9A-Za-z-]{20,}"),
    re.compile(rb"AGE-SECRET-KEY-[0-9A-Z]{20,}"),
    re.compile(rb"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"),
    re.compile(rb"Authorization:[ \t]*Bearer[ \t]+[A-Za-z0-9._-]{20,}"),
    re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED )?PRIVATE KEY-----"),
]
credential_url_pattern = re.compile(rb"https?://[^/@\s]+:[^/@\s]+@")
product_roots = {
    "Sources",
    "Packaging",
    "ShareExtension",
    "ShortcutExtension",
    "Shared",
    "UITests",
    "script",
    "docs",
    ".github",
}

unsafe_content_refs = []
credential_url_hits = []

for path in sorted(root.rglob("*")):
    if not path.is_file():
        continue
    relative = path.relative_to(root).as_posix()
    if relative == ".git" or relative.startswith(".git/"):
        continue
    in_product_scope = (
        ("/" not in relative or relative.split("/", 1)[0] in product_roots)
        and not relative.startswith("Shared/RepoPressCoreContracts/swift/Tests/")
    )
    data = path.read_bytes()
    for line_number, raw_line in enumerate(data.splitlines(), 1):
        line_hash = hashlib.sha256(raw_line).hexdigest()
        is_allowlisted = f"{relative}|{line_hash}" in allowlist
        if not is_allowlisted and any(pattern.search(raw_line) for pattern in secret_patterns):
            unsafe_content_refs.append(f"{relative}:{line_number}")
        if in_product_scope and not is_allowlisted and credential_url_pattern.search(raw_line):
            credential_url_hits.append(f"{relative}:{line_number}")

if unsafe_content_refs:
    sys.stderr.write("public snapshot gate: private path or credential-like content found:\n")
    for ref in unsafe_content_refs:
        sys.stderr.write(f"  - {ref}\n")
    raise SystemExit(1)

if credential_url_hits:
    sys.stderr.write("public snapshot gate: credential-bearing URL found in product source:\n")
    for ref in credential_url_hits:
        sys.stderr.write(f"  - {ref}\n")
    raise SystemExit(1)
PY

echo "public snapshot gate: public source boundary passed"
