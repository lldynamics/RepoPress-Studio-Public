#!/usr/bin/env python3
"""Verify that a signed RepoPress Mac app is authorized by its embedded iCloud profile."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import plistlib
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parent.parent
SIGNING_IDENTITY_CONFIG = ROOT / "Packaging" / "SigningIdentity.xcconfig"


def load_signing_identity(config_path: Path = SIGNING_IDENTITY_CONFIG) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw_line in config_path.read_text(encoding="utf-8").splitlines():
        line = raw_line.split("//", 1)[0].strip()
        if not line or "=" not in line:
            continue
        key, value = (part.strip() for part in line.split("=", 1))
        if key in values:
            raise ValueError(f"{key} declared more than once in {config_path}")
        values[key] = value
    required = (
        "DEVELOPMENT_TEAM",
        "REPOPRESS_BUNDLE_IDENTIFIER",
        "REPOPRESS_APP_GROUP_IDENTIFIER",
        "REPOPRESS_ICLOUD_CONTAINER_IDENTIFIER",
    )
    for key in required:
        if not values.get(key):
            raise ValueError(f"{key} is missing from {config_path}")
    team = values["DEVELOPMENT_TEAM"]
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError(f"invalid DEVELOPMENT_TEAM in {config_path}: {team}")
    if not values["REPOPRESS_APP_GROUP_IDENTIFIER"].startswith(f"{team}."):
        raise ValueError("REPOPRESS_APP_GROUP_IDENTIFIER must start with DEVELOPMENT_TEAM.")
    return values


_IDENTITY_EXPORTS = {
    "TEAM": "DEVELOPMENT_TEAM",
    "BUNDLE": "REPOPRESS_BUNDLE_IDENTIFIER",
    "APP_GROUP": "REPOPRESS_APP_GROUP_IDENTIFIER",
    "CONTAINER": "REPOPRESS_ICLOUD_CONTAINER_IDENTIFIER",
}


def __getattr__(name: str) -> str:
    key = _IDENTITY_EXPORTS.get(name)
    if key is None:
        raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
    return load_signing_identity(ROOT / "Packaging" / "SigningIdentity.xcconfig")[key]


def verify_repository_signing_identity(root: Path = ROOT) -> None:
    identity = load_signing_identity(root / "Packaging" / "SigningIdentity.xcconfig")
    team = identity["DEVELOPMENT_TEAM"]
    bundle = identity["REPOPRESS_BUNDLE_IDENTIFIER"]
    app_group = identity["REPOPRESS_APP_GROUP_IDENTIFIER"]
    container = identity["REPOPRESS_ICLOUD_CONTAINER_IDENTIFIER"]

    entitlement_files = [
        root / "Packaging" / "LocalDevelopment.entitlements",
        root / "Packaging" / "DirectDistribution.entitlements",
        root / "Packaging" / "CloudDevelopment.entitlements",
        root / "Packaging" / "CloudDirectDistribution.entitlements",
        root / "ShareExtension" / "Development.entitlements",
        root / "ShareExtension" / "Distribution.entitlements",
        root / "ShortcutExtension" / "Development.entitlements",
        root / "ShortcutExtension" / "Distribution.entitlements",
    ]
    for path in entitlement_files:
        data = plistlib.loads(path.read_bytes())
        groups = data.get("com.apple.security.application-groups", [])
        if app_group not in groups:
            raise ValueError(f"{path.relative_to(root)} does not declare app group {app_group}")
        if "com.apple.developer.team-identifier" in data:
            if data["com.apple.developer.team-identifier"] != team:
                raise ValueError(f"{path.relative_to(root)} team-identifier mismatches {team}")
        if "com.apple.application-identifier" in data:
            if data["com.apple.application-identifier"] != f"{team}.{bundle}":
                raise ValueError(
                    f"{path.relative_to(root)} application-identifier mismatches {team}.{bundle}"
                )
        if "com.apple.developer.icloud-container-identifiers" in data:
            if container not in data["com.apple.developer.icloud-container-identifiers"]:
                raise ValueError(f"{path.relative_to(root)} lacks iCloud container {container}")

    pbxproj_files = [
        root / "ShareExtension" / "RepoPressShareExtension.xcodeproj" / "project.pbxproj",
        root / "ShortcutExtension" / "RepoPressShortcutExtension.xcodeproj" / "project.pbxproj",
    ]
    for path in pbxproj_files:
        text = path.read_text(encoding="utf-8")
        if "SigningIdentity.xcconfig" not in text:
            raise ValueError(f"{path.relative_to(root)} does not reference SigningIdentity.xcconfig")
        if re.search(r"\bDEVELOPMENT_TEAM\s*=", text):
            raise ValueError(
                f"{path.relative_to(root)} hardcodes DEVELOPMENT_TEAM instead of inheriting SigningIdentity.xcconfig"
            )

    swift_app_group_files = [
        root / "Sources" / "PersonalSitePublisherMac" / "App" / "ExternalKnowledgeImportCoordinator.swift",
        root / "ShareExtension" / "ShareViewController.swift",
        root / "ShortcutExtension" / "AppIntents.swift",
    ]
    expected_literal = f'appGroupIdentifier = "{app_group}"'
    contract = root / "Shared/RepoPressCoreContracts/swift/Sources/RepoPressCore/IntakeContract.swift"
    if expected_literal not in contract.read_text(encoding="utf-8"):
        raise ValueError(f"IntakeContract appGroupIdentifier mismatches {app_group}")
    for path in swift_app_group_files:
        policy = "WorkbenchIntakeContract" if path.name.startswith("External") else "IntakeContract"
        if f"appGroupIdentifier = {policy}.appGroupIdentifier" not in path.read_text(encoding="utf-8"):
            raise ValueError(f"{path.relative_to(root)} appGroupIdentifier mismatches {app_group}")


def output(*arguments: str) -> bytes:
    return subprocess.check_output(arguments, stderr=subprocess.DEVNULL)


def verify(profile_path: Path, app_path: Path, environment: str, root: Path = ROOT) -> None:
    if environment not in {"Development", "Production"}:
        raise ValueError("unsupported iCloud environment")
    identity = load_signing_identity(root / "Packaging" / "SigningIdentity.xcconfig")
    team = identity["DEVELOPMENT_TEAM"]
    bundle = identity["REPOPRESS_BUNDLE_IDENTIFIER"]
    container = identity["REPOPRESS_ICLOUD_CONTAINER_IDENTIFIER"]
    profile = plistlib.loads(output("/usr/bin/security", "cms", "-D", "-i", str(profile_path)))
    expiration = profile.get("ExpirationDate")
    if not isinstance(expiration, datetime):
        raise ValueError("provisioning profile has no expiration date")
    if expiration.replace(tzinfo=expiration.tzinfo or timezone.utc) <= datetime.now(timezone.utc):
        raise ValueError("provisioning profile has expired")

    profile_rights = profile.get("Entitlements", {})
    expected = {
        "com.apple.application-identifier": f"{team}.{bundle}",
        "com.apple.developer.team-identifier": team,
        "com.apple.developer.icloud-container-environment": environment,
        "com.apple.developer.aps-environment":
            "development" if environment == "Development" else "production",
    }
    for key, value in expected.items():
        if profile_rights.get(key) != value:
            raise ValueError(f"profile has the wrong {key}")
    for key in (
        "com.apple.developer.icloud-container-identifiers",
        "com.apple.developer.ubiquity-container-identifiers",
    ):
        if container not in profile_rights.get(key, []):
            raise ValueError(f"profile does not authorize {key}")
    if not {"CloudKit", "CloudDocuments"}.issubset(
        set(profile_rights.get("com.apple.developer.icloud-services", []))
    ):
        raise ValueError("profile does not authorize CloudKit and CloudDocuments")

    info_path = app_path / "Contents" / "Info.plist"
    with info_path.open("rb") as source:
        info = plistlib.load(source)
    if info.get("CFBundleIdentifier") != bundle:
        raise ValueError("signed app has the wrong bundle identifier")

    signature_rights = plistlib.loads(
        output("/usr/bin/codesign", "-d", "--entitlements", ":-", str(app_path))
    )
    for key, value in expected.items():
        if signature_rights.get(key) != value:
            raise ValueError(f"signed app has the wrong {key}")
    for key in (
        "com.apple.developer.icloud-container-identifiers",
        "com.apple.developer.ubiquity-container-identifiers",
    ):
        if container not in signature_rights.get(key, []):
            raise ValueError(f"signed app lacks {key}")
    if not {"CloudKit", "CloudDocuments"}.issubset(
        set(signature_rights.get("com.apple.developer.icloud-services", []))
    ):
        raise ValueError("signed app lacks CloudKit or CloudDocuments")
    signed_allowlist = {
        **expected,
        "com.apple.developer.icloud-container-identifiers": [container],
        "com.apple.developer.ubiquity-container-identifiers": [container],
        "com.apple.developer.icloud-services": ["CloudKit", "CloudDocuments"],
        "com.apple.security.application-groups": [identity["REPOPRESS_APP_GROUP_IDENTIFIER"]],
    }
    if environment == "Development":
        signed_allowlist["com.apple.security.get-task-allow"] = True
    if signature_rights.keys() != signed_allowlist.keys():
        difference = sorted(signature_rights.keys() ^ signed_allowlist.keys())
        raise ValueError(f"signed app entitlement key mismatch: {difference}")
    for key, value in signed_allowlist.items():
        if type(signature_rights[key]) is not type(value) or signature_rights[key] != value:
            raise ValueError(f"signed app entitlement value mismatch: {key}")
    forbidden_entitlements = [
        "com.apple.security.cs.allow-unsigned-executable-memory",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.debugger",
    ]
    if environment == "Production":
        forbidden_entitlements.append("com.apple.security.get-task-allow")
    for key in forbidden_entitlements:
        if signature_rights.get(key) not in (None, False):
            raise ValueError(f"signed app unexpectedly enables {key}")
    for key, value in signature_rights.items():
        if key.startswith("com.apple.security.temporary-exception.") and value is not False:
            raise ValueError(f"signed app contains forbidden temporary exception {key}")

    certificates = profile.get("DeveloperCertificates", [])
    if not certificates or not all(isinstance(value, bytes) for value in certificates):
        raise ValueError("provisioning profile has no signing certificates")
    with TemporaryDirectory(prefix="repopress-cloud-cert-") as temporary:
        prefix = str(Path(temporary) / "signer-")
        output("/usr/bin/codesign", "-d", "--extract-certificates", prefix, str(app_path))
        signer = Path(prefix + "0").read_bytes()
    if signer not in certificates:
        raise ValueError("app signing certificate is not authorized by its provisioning profile")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check-repo-consistency",
        action="store_true",
        help="Verify repository entitlements, Xcode projects, and app-group constants match Packaging/SigningIdentity.xcconfig.",
    )
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("profile", nargs="?", type=Path)
    parser.add_argument("app", nargs="?", type=Path)
    parser.add_argument("environment", nargs="?", choices=("Development", "Production"))
    args = parser.parse_args()
    try:
        if args.check_repo_consistency:
            verify_repository_signing_identity(args.root)
            print("signing identity consistency verified")
            return 0
        if args.profile is None or args.app is None or args.environment is None:
            parser.error("profile, app, and environment are required unless --check-repo-consistency is set")
        verify(args.profile, args.app, args.environment, root=args.root)
    except (OSError, subprocess.CalledProcessError, KeyError, TypeError, ValueError) as error:
        print(f"cloud signature verification failed: {error}", file=sys.stderr)
        return 1
    print("cloud signature and provisioning profile match")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
