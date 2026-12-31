#!/usr/bin/env python3
"""Create and validate the Release app artifact hand-off manifest."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
from pathlib import Path

APP_NAME = "PersonalSitePublisherMac"
BUNDLE_NAME = "RepoPress Studio.app"
BUNDLE_ID = "com.jinfang.PersonalSitePublisherMac"
BUILD_INPUTS = (
    "Package.swift",
    "Package.resolved",
    "Shared/RepoPressCoreContracts/swift/Package.swift",
    "Shared/RepoPressCoreContracts/swift/Sources",
    "Sources",
    "Packaging",
    "ShareExtension",
    "ShortcutExtension",
    "script/build_and_run.sh",
)


# The direct-release manifest has a stable JSON tree format distinct from build provenance.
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


def digest_paths(root: Path, paths: list[Path]) -> str:
    digest = hashlib.sha256()
    for path in sorted(paths, key=lambda item: str(item.relative_to(root))):
        relative = str(path.relative_to(root))
        mode = path.lstat().st_mode & 0o777
        digest.update(relative.encode())
        digest.update(b"\0")
        digest.update(f"{mode:o}".encode())
        digest.update(b"\0")
        if path.is_symlink():
            digest.update(b"symlink\0")
            digest.update(os.readlink(path).encode())
            continue
        digest.update(b"file\0")
        digest.update(path.read_bytes())
    return digest.hexdigest()


def files_under(root: Path) -> list[Path]:
    return [path for path in root.rglob("*") if path.is_file() or path.is_symlink()]


def digest_tree(root: Path) -> str:
    return digest_paths(root, files_under(root))


def build_input_digest(root: Path) -> str:
    files: list[Path] = []
    for relative in BUILD_INPUTS:
        path = root / relative
        if not path.exists() and not path.is_symlink():
            raise SystemExit(f"release artifact manifest: build input is missing: {relative}")
        if path.is_dir() and not path.is_symlink():
            files.extend(files_under(path))
        else:
            files.append(path)
    if not files:
        raise SystemExit("release artifact manifest: build input set is empty")
    return digest_paths(root, files)


def commit(root: Path) -> str:
    try:
        return subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"release artifact manifest: cannot resolve current commit: {error}")


def make(root: Path, bundle: Path, output: Path) -> None:
    info = bundle / "Contents" / "Info.plist"
    binary = bundle / "Contents" / "MacOS" / APP_NAME
    if not bundle.is_dir() or not binary.is_file() or not info.is_file():
        raise SystemExit("release artifact manifest: Release app bundle is incomplete")
    # PlistBuddy is intentionally kept in the shell gates; this manifest binds
    # the immutable path and content, while the shell gate checks plist fields.
    payload = {
        "schemaVersion": 1,
        "configuration": "Release",
        "bundle": str(bundle),
        "bundleName": BUNDLE_NAME,
        "bundleIdentifier": BUNDLE_ID,
        "executable": str(binary),
        "executableName": APP_NAME,
        "commit": commit(root),
        "buildInputSHA256": build_input_digest(root),
        "contentSHA256": digest_tree(bundle),
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(payload, sort_keys=True, indent=2) + "\n")
    print(f"release artifact manifest: wrote {output}")


def validate_launch_identity(root: Path, bundle: Path, version_config: Path) -> None:
    try:
        with (bundle / "Contents/Info.plist").open("rb") as handle:
            info = plistlib.load(handle)
        if (
            info.get("CFBundleIdentifier") != BUNDLE_ID
            or info.get("CFBundleExecutable") != APP_NAME
            or info.get("PersonalSitePublisherBuildConfiguration") != "Release"
            or info.get("PersonalSitePublisherScreenshotCaptureBuild") is not False
        ):
            raise ValueError("expected a non-screenshot Release application")
        versions = subprocess.check_output(
            ["bash", str(root / "script/check_build_version.sh"), "--config",
             str(version_config), "--print-values"],
            text=True,
        ).strip().split("\t")
        if versions != [info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")]:
            raise ValueError("application version differs from the build configuration")
        codesign = os.environ.get("CODESIGN_TOOL", "/usr/bin/codesign")
        subprocess.run([codesign, "--verify", "--deep", "--strict", str(bundle)],
                       check=True, capture_output=True)
        entitlements = subprocess.check_output(
            [codesign, "-d", "--entitlements", ":-", str(bundle)], stderr=subprocess.PIPE
        )
        if entitlements and plistlib.loads(entitlements).get("com.apple.security.app-sandbox"):
            raise ValueError("launch baseline requires the non-sandboxed Release artifact")
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        raise SystemExit(f"release artifact manifest: launch identity validation failed: {error}")


def validate(
    root: Path,
    manifest: Path,
    *,
    for_launch: bool = False,
    version_config: Path | None = None,
) -> None:
    try:
        data = json.loads(manifest.read_text())
    except (OSError, json.JSONDecodeError) as error:
        raise SystemExit(f"release artifact manifest: invalid or missing manifest: {error}")
    required = {
        "schemaVersion",
        "configuration",
        "bundle",
        "bundleName",
        "bundleIdentifier",
        "executable",
        "executableName",
        "commit",
        "buildInputSHA256",
        "contentSHA256",
    }
    if set(data) != required or data["schemaVersion"] != 1:
        raise SystemExit("release artifact manifest: schema or fields are invalid")
    bundle = Path(data["bundle"])
    expected_bundle = root / "dist" / BUNDLE_NAME
    if bundle != expected_bundle or data["bundleName"] != BUNDLE_NAME:
        raise SystemExit("release artifact manifest: bundle path drifted")
    if data["configuration"] != "Release" or data["bundleIdentifier"] != BUNDLE_ID or data["executableName"] != APP_NAME:
        raise SystemExit("release artifact manifest: Release identity drifted")
    executable = bundle / "Contents" / "MacOS" / APP_NAME
    if Path(data["executable"]) != executable or not executable.is_file():
        raise SystemExit("release artifact manifest: executable is missing or drifted")
    if data["commit"] != commit(root):
        raise SystemExit("release artifact manifest: current commit does not match artifact")
    if data["buildInputSHA256"] != build_input_digest(root):
        raise SystemExit("release artifact manifest: build inputs changed after packaging")
    actual = digest_tree(bundle)
    if data["contentSHA256"] != actual:
        raise SystemExit("release artifact manifest: artifact content digest changed")
    if for_launch:
        validate_launch_identity(
            root,
            bundle,
            version_config or root / "Packaging/BuildVersion.xcconfig",
        )
    print(f"release artifact manifest: validated {manifest}")


def candidate_dependency_gaps(root: Path) -> list[str]:
    """Read local lock metadata only. No resolving, fetching or executing."""
    try:
        pins = json.loads((root / "Package.resolved").read_text())["pins"]
        state = json.loads((root / ".build/workspace-state.json").read_text())["object"]
        entries, artifacts = state["dependencies"], state["artifacts"]
        if not isinstance(pins, list) or not pins or not isinstance(entries, list) or not isinstance(artifacts, list):
            raise ValueError("invalid collections")
        dependencies = {item["packageRef"]["identity"]: item for item in entries}
        if len(dependencies) != len(entries):
            raise ValueError("duplicate dependency")
        gaps = []
        def contained_directory(path, base):
            return path.is_absolute() and path != base and path.is_relative_to(base) and path.resolve() == path and path.is_dir()
        for pin in pins:
            identity = pin["identity"]
            if not isinstance(identity, str) or not isinstance(pin["state"], dict):
                raise ValueError("invalid pin")
            item = dependencies.get(identity, {})
            subpath = item.get("subpath")
            if not isinstance(subpath, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", subpath):
                gaps.append("missing original locked checkout: " + identity)
                continue
            checkout = root / ".build/checkouts" / subpath
            if item.get("state", {}).get("name") != "sourceControlCheckout" or item.get("state", {}).get("checkoutState") != pin["state"] or not contained_directory(checkout, root / ".build/checkouts"):
                gaps.append("missing original locked checkout: " + identity)
        for item in entries:
            if item["state"]["name"] == "fileSystem":
                if not contained_directory(Path(item["state"]["path"]), root):
                    gaps.append("local dependency is outside the original workspace")
        for artifact in artifacts:
            if not contained_directory(Path(artifact["path"]), root / ".build/artifacts"):
                gaps.append("missing original binary artifact: " + artifact["targetName"])
        if any(pin["identity"] == "sparkle" for pin in pins) and not any(item["packageRef"]["identity"] == "sparkle" for item in artifacts):
            gaps.append("missing locked Sparkle binary artifact")
        return gaps
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return ["original workspace has no complete locked dependency state"]


def candidate_input_digest(root: Path, include_tests: bool) -> str:
    parts = [build_input_digest(root), hashlib.sha256((root / "script/release_artifact_manifest.py").read_bytes()).hexdigest()]
    if include_tests:
        tests = root / "Tests"
        if not tests.is_dir() or tests.is_symlink():
            raise ValueError("candidate test inputs are missing or linked")
        paths = files_under(tests)
        shared = root / "Shared/RepoPressCoreContracts/swift/Tests"
        if shared.exists():
            if shared.is_symlink():
                raise ValueError("candidate shared test inputs are linked")
            paths += files_under(shared)
        parts.append(digest_paths(root, paths))
    return hashlib.sha256("\0".join(parts).encode()).hexdigest()


def candidate_plan(root: Path, config: dict) -> dict:
    """A read-only compilation recipe, not a signing, packaging or launch grant."""
    required = {"schemaVersion", "bundleIdentifier", "runDirectory"}
    if not isinstance(config, dict) or not required.issubset(config) or not set(config).issubset(required | {"compileTarget", "compileTestRunner"}) or type(config["schemaVersion"]) is not int or config["schemaVersion"] != 1:
        raise ValueError("invalid candidate configuration fields")
    runner = config.get("compileTestRunner", False)
    if type(runner) is not bool or ("compileTestRunner" in config and "compileTarget" in config):
        raise ValueError("candidate runner compilation must be an unambiguous boolean mode")
    target = config.get("compileTarget", APP_NAME)
    if not isinstance(target, str) or target not in {APP_NAME, "PublishingAICoreTests", "PersonalSitePublisherMacTests"}:
        raise ValueError("candidate compilation target is not allowlisted")
    identifier = config["bundleIdentifier"]
    if not isinstance(identifier, str) or not re.fullmatch(
        r"com\.jinfang\.PersonalSitePublisherMac\.exitrescue\.[A-Za-z0-9.-]+", identifier
    ):
        raise ValueError("candidate identity must be independent and explicit")
    relative = config["runDirectory"]
    if not isinstance(relative, str) or not re.fullmatch(r"\.build/tmp/[A-Za-z0-9][A-Za-z0-9.-]*", relative):
        raise ValueError("candidate run directory must be one owned .build/tmp child")
    if root.resolve() != root:
        raise ValueError("original workspace path must not resolve through symbolic links")
    run = root / relative
    if run.resolve() != run or any(p.is_symlink() for p in [run, *run.parents]):
        raise ValueError("candidate path must not resolve through symbolic links")
    cache = run / "cache"
    argv = ["swift", "build", "--build-system", "native", "--disable-automatic-resolution",
            "--skip-update", "--disable-keychain", "--disable-netrc", "--scratch-path", str(root / ".build"),
            "--cache-path", str(cache / "swiftpm"), "--config-path", str(run / "swiftpm-config"),
            "--security-path", str(run / "swiftpm-security"), "--jobs", "1", "--configuration", "debug"]
    argv += ["--build-tests"] if runner else ["--target", target]
    return {
        "schemaVersion": 1,
        "executionPermitted": False,
        "cacheScope": "original workspace .build; not an isolated build cache",
        "dependencyCheck": "local presence and lock metadata only; not an offline network guarantee",
        "purpose": "candidate-test-runner-compilation-only" if runner else "candidate-compilation-only",
        "workingDirectory": str(root), "runDirectory": str(run), "argv": argv,
        "sourceSHA256": candidate_input_digest(root, runner or target.endswith("Tests")),
        "environment": {"CLANG_MODULE_CACHE_PATH": str(cache / "clang"),
                        "SWIFTPM_MODULECACHE_OVERRIDE": str(cache / "swift")},
        "dependencyGaps": candidate_dependency_gaps(root),
        "bundleMetadata": {"CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL",
                           "CFBundleExecutable": APP_NAME,
                           "RepoPressSyntheticWorkspaceRoot": str(run / "synthetic-workspace")},
        "entitlements": {}, "embeddedExtensions": [],
        "syntheticWorkspaceCreated": False, "bundleCreated": False,
        "testRunnerBuildRequested": runner,
        "signing": "toolchain ad-hoc for temporary test build products only" if runner else "not performed",
        "testExecution": "not permitted by this entrypoint",
        "launch": "not permitted by this entrypoint",
    }


def validate_block_preview(root: Path, resources: Path, notices: Path | None) -> None:
    manifest = root / "Sources/PersonalSitePublisherMac/Resources/BlockPreview/dependencies.json"
    expected = {name + suffix for name in ("katex", "mermaid") for suffix in ("-LICENSE.txt", ".min.js")}
    for package in json.loads(manifest.read_text(encoding="utf-8")):
        for entry in package["files"]:
            name = entry["file"]
            if name not in expected:
                raise ValueError(f"unexpected or duplicate BlockPreview asset: {name}")
            expected.remove(name)
            candidates = [resources / name, resources / "BlockPreview" / name]
            if notices is not None and name.endswith("-LICENSE.txt"):
                notice = notices / name
                if notice.is_symlink() or not notice.is_file() or digest(notice) != entry["sha256"]:
                    raise ValueError(f"invalid BlockPreview notice: {name}")
            found = [path for path in candidates if path.exists() or path.is_symlink()]
            if len(found) != 1 or found[0].is_symlink() or found[0].parent.is_symlink() or not found[0].is_file():
                raise ValueError(f"missing, ambiguous or indirect BlockPreview asset: {name}")
            if digest(found[0]) != entry["sha256"]:
                raise ValueError(f"BlockPreview digest mismatch: {name}")
    if expected:
        raise ValueError(f"incomplete BlockPreview manifest: {sorted(expected)}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("create", "validate", "candidate-plan", "block-preview"))
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--candidate-config", type=Path)
    parser.add_argument("--for-launch", action="store_true",
                        help="also verify Release plist identity, version, signature and launch entitlements")
    parser.add_argument("--version-config", type=Path,
                        help="version xcconfig used by launch validation (defaults to the repository config)")
    parser.add_argument("--resources", type=Path)
    parser.add_argument("--notices", type=Path)
    args = parser.parse_args()
    if args.command == "block-preview":
        if not args.resources:
            parser.error("block-preview requires --resources")
        try:
            validate_block_preview(args.root, args.resources, args.notices)
        except (ValueError, OSError, TypeError, KeyError) as error:
            parser.error(str(error))
        return
    if args.for_launch and args.command != "validate":
        parser.error("--for-launch requires validate")
    if args.version_config is not None and (args.command != "validate" or not args.for_launch):
        parser.error("--version-config requires validate --for-launch")
    if args.command == "candidate-plan":
        if args.manifest is not None or args.candidate_config is None or not args.candidate_config.is_file() or args.candidate_config.is_symlink():
            parser.error("candidate-plan requires a regular config and no manifest")
        try:
            plan = candidate_plan(args.root.absolute(), json.loads(args.candidate_config.read_text()))
        except (OSError, ValueError, TypeError, KeyError) as error:
            parser.error(str(error))
        print(json.dumps(plan, indent=2, sort_keys=True))
        return
    if args.candidate_config is not None:
        parser.error("--candidate-config requires candidate-plan")
    if args.manifest is None:
        parser.error("--manifest is required for create/validate")
    # Use the same physical checkout as build_and_run.sh. Do not follow
    # aliases inside dist or relax candidate-plan's original workspace rules.
    root = args.root.resolve()
    if args.command == "create":
        make(root, root / "dist" / BUNDLE_NAME, args.manifest)
    else:
        validate(
            root,
            args.manifest,
            for_launch=args.for_launch,
            version_config=args.version_config,
        )


if __name__ == "__main__":
    main()
