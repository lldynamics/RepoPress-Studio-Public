#!/usr/bin/env bash
set -euo pipefail

private_files=(
  '.DS_Store' '._*' '.env' '.env.*' '*.credentials' '*.pem'
  '*.key' '*.p8' '*.p12' '*.cer' '*.crt' '*.der'
  '*.mobileprovision' '*.provisionprofile' '*.jks' '*.keystore' '*.sqlite*' '*.db*'
  '*.log' '*.dump' '*.har' '*.pyc' '*.pyo' '*.pyd'
  '*.xcuserstate' '*.profraw' '*.xcarchive' '*.dSYM' '*.xcresult' '*.trace'
  '*.dmg' '*.zip' '*.xpi' '*.sql' '*.sql.gz' 'id_rsa'
  'id_dsa' 'id_ed25519' 'id_ecdsa' '*.pfx' '*.kdbx'
)
private_directories=(
  '.build' '.swiftpm' '.codex*' '.claude' '.vscode' 'DerivedData'
  '.DerivedData' 'xcuserdata' '__pycache__' 'node_modules' 'dist' 'audit'
  'output' '*.xcarchive' '*.dSYM' '*.xcresult' '*.trace'
)
if [[ "${1:-}" == "--export-exclusions" ]]; then
  printf '%s\n' "${private_files[@]}" "${private_directories[@]/%//}"
  exit 0
fi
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
  local pattern tracked_private_file
  local private_specs=()
  for pattern in "${private_files[@]}"; do
    private_specs+=(":(glob,icase)**/$pattern")
  done
  for pattern in "${private_directories[@]}"; do
    private_specs+=(":(glob,icase)**/$pattern/**")
  done
  tracked_private_file="$(git -C "$ROOT_DIR" rev-list --full-history --all -1 -- "${private_specs[@]}")" \
    || fail "Git history traversal failed; file types were not verified"
  if [[ -n "$tracked_private_file" ]]; then
    historical_private_paths+=("restricted file type or generated directory at $tracked_private_file")
  fi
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

directory_predicate=()
for pattern in "${private_directories[@]}"; do
  if [[ "${#directory_predicate[@]}" -gt 0 ]]; then directory_predicate+=(-o); fi
  directory_predicate+=(-iname "$pattern")
done
blocked_directories=()
while IFS= read -r -d '' directory; do
  blocked_directories+=("$(relative_path "$directory")")
done < <(
  find "$ROOT_DIR" -path "$ROOT_DIR/.git" -prune -o -type d \
    \( "${directory_predicate[@]}" \) -print0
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

blocked_predicate=()
for pattern in "${private_files[@]}"; do
  if [[ "${#blocked_predicate[@]}" -gt 0 ]]; then blocked_predicate+=(-o); fi
  blocked_predicate+=(-iname "$pattern")
done
blocked_files=()
while IFS= read -r -d '' file; do
  blocked_files+=("$(relative_path "$file")")
done < <(
  find "$ROOT_DIR" -path "$ROOT_DIR/.git" -prune -o -type f \
    \( "${blocked_predicate[@]}" \) \
    -print0
)
if [[ "${#blocked_files[@]}" -gt 0 ]]; then
  printf 'public snapshot gate: blocked file type found:\n' >&2
  printf '  - %s\n' "${blocked_files[@]}" >&2
  exit 1
fi

# Images are reviewed individually, including their exact path and bytes.
python3 - "$ROOT_DIR" <<'PY' || exit 1
import hashlib
from pathlib import Path
import sys

root = Path(sys.argv[1])
resources = root / "Sources/PersonalSitePublisherMac/Resources"
artwork = resources / "StudioArtwork"
reviewed = {
    "studio-arch.jpg": "0454912aa208888599a05886774b9ffd94ea51bfa7cff1e21c28a14dbe8380d6",
    "studio-books.png": "862ee76c1b649c1dd4ddd940663c43e1a47be4afe13ff4fc8a7873681eefd900",
    "studio-box.png": "a14eebfad03575dc768de0a911be31004b52e322e8ab00b91ef0f57d0108670c",
    "studio-branches.jpg": "33ce1c4b5ccf6f78e7fd199102b0245416af5fe7f0893f5f3abaa30f4a9b13af",
    "studio-calendar.png": "4dc82a5866a7ba1507f1ae461b63c239fc414ccb677ac11a725b11fb3723669e",
    "studio-camera.jpg": "b4a833f39d934d67b407de82e06aa9df728b4ecaff811e7a9fed73096d644def",
    "studio-camp.jpg": "0378366386a464bc90d905ea37d4f826fcf14068a3ddd55368564c342d45c4e7",
    "studio-chat.png": "76395d77c22f2207a7732884dc430cf9e9345b20e7406628c6da296d21bc8280",
    "studio-check.png": "1f59b4a5662feb22f74d5d8695f6faca8c4dbfa915d29e670c8fb140be7e8222",
    "studio-cloud.jpg": "721a10e9900cefee8766623df1a3fbc705c724f51b69f118130c5ab7f16d69c2",
    "studio-coast.jpg": "2866b4bdf08e364c4e0ecffa7ebf70bcbfb20e837c41a00b1dfa84f6ac4a2387",
    "studio-compress.jpg": "6244ef07f496ab726021710104c36078c32b3c93bdd3072ea437d75f8c6bd15a",
    "studio-folder.png": "fd8a8e1fa13dbbc5c43cedf333caae6267b8314d230735d23f43718f8f5f345f",
    "studio-index.jpg": "d2bf287f8149e2bafe7a80680cd011363169a8b623eaabbbea2f26cfdfea1c09",
    "studio-journal.jpg": "143f07119d316fb7dac285f14912bd1742348430b1b7c56b0e8e528bee2ad6b0",
    "studio-lake.jpg": "5006d75c2bbb455eb2cf2ac0005d30b69e7b11403f86ab0ba9b64b62c78fedd0",
    "studio-lamp.jpg": "fad228969c94d6e5187b5d72f13ec2d97feb522acbd68422dba1e9be0555ae7b",
    "studio-layers.jpg": "99b6799b8a1cee5f8928cc0c17b094b6eb41abab795cf2b5708f98037d876b13",
    "studio-notebook.png": "7b1183eb2d5e3af4be655c540ac5e879425e20dce8583c876bd141196a02e5ce",
    "studio-paper.jpg": "b2190546f22bc3562cc96b56cd1c91bddd29906243c74087d07ccdf2a7f85be9",
    "studio-pictures.png": "ec998b2fe8b6dac2c251fb52592b613a38213a517c0f8e44d982ac4ebd5b14c9",
    "studio-publish.jpg": "201ee9a22714a19c00be77152bc07a548ac32490a2543b3b9cf5a142f3f7f5cd",
    "studio-radio.png": "dc8e99c65e180ccbaf85ce97480b317ce8f7878f7e00f88e23c4330e97e47784",
    "studio-search.png": "1c7c37eff60f2c759a2a9799fd8938d58ff56c254ed1a18529a014c5b2d51da4",
    "studio-typewriter.png": "17eb7a1fcc3baa7526e2bde4473e5dca2f20a4db3a96c7305b85b6e571526b54",
    "studio-world.png": "9dc77151f03c6f49773b061cdc27d92bf00b8b43a82be5eeebd4bd6f19609ab5",
}
expected = {artwork / name: digest for name, digest in reviewed.items()}
for path, digest in expected.items():
    if (path.is_symlink() or not path.is_file()
            or hashlib.sha256(path.read_bytes()).hexdigest() != digest):
        sys.exit(f"public snapshot gate: missing or changed artwork: {path.relative_to(root)}")
extensions = (".png", ".jpg", ".jpeg", ".gif", ".heic", ".tiff", ".webp", ".icns")
for path in root.rglob("*"):
    if path.relative_to(root).parts[0] == ".git" or not path.is_file():
        continue
    if path == resources / "AppIcon.icns" or path in expected:
        continue
    if path.name.lower().endswith(extensions) or artwork in path.parents:
        sys.exit(f"public snapshot gate: unreviewed image: {path.relative_to(root)}")
PY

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
    re.compile(rb"(?:AKIA|ASIA)[0-9A-Z]{16}"),
    re.compile(rb"(?:npm_|pypi-|hf_)[A-Za-z0-9_-]{20,}"),
    re.compile(rb"SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{20,}"),
    re.compile(rb"-----BEGIN PGP PRIVATE KEY[ ]BLOCK-----"),
    re.compile(rb"AIza[0-9A-Za-z_-]{35}"),
    re.compile(rb"xox[baprs]-[0-9A-Za-z-]{20,}"),
    re.compile(rb"AGE-SECRET-KEY-[0-9A-Z]{20,}"),
    re.compile(rb"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"),
    re.compile(rb"Authorization:[ \t]*Bearer[ \t]+[A-Za-z0-9._-]{20,}"),
    re.compile(rb"-----BEGIN (?:RSA |DSA |EC |OPENSSH |ENCRYPTED )?PRIVATE KEY-----"),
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
