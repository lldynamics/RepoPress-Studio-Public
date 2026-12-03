#!/usr/bin/env python3
"""Offline contract tests for the final iCloud signing/profile check."""

from datetime import datetime, timedelta, timezone
import plistlib
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import verify_cloud_signature as cloud


class VerifyCloudSignatureTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = TemporaryDirectory(prefix="repopress-cloud-sign-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.app = self.root / "RepoPress Studio.app"
        contents = self.app / "Contents"
        contents.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(
            plistlib.dumps({"CFBundleIdentifier": cloud.BUNDLE})
        )
        self.profile = self.root / "embedded.provisionprofile"
        self.profile.write_bytes(b"fixture")
        self.rights = {
            "com.apple.application-identifier": f"{cloud.TEAM}.{cloud.BUNDLE}",
            "com.apple.developer.team-identifier": cloud.TEAM,
            "com.apple.developer.icloud-container-environment": "Production",
            "com.apple.developer.aps-environment": "production",
            "com.apple.developer.icloud-container-identifiers": [cloud.CONTAINER],
            "com.apple.developer.ubiquity-container-identifiers": [cloud.CONTAINER],
            "com.apple.developer.icloud-services": ["CloudKit", "CloudDocuments"],
        }
        self.profile_data = {
            "ExpirationDate": datetime.now(timezone.utc) + timedelta(days=7),
            "Entitlements": dict(self.rights),
            "DeveloperCertificates": [b"authorized-certificate"],
        }
        self.signer = b"authorized-certificate"

    def fake_output(self, *arguments: str) -> bytes:
        if arguments[:4] == ("/usr/bin/security", "cms", "-D", "-i"):
            return plistlib.dumps(self.profile_data)
        if arguments[:4] == ("/usr/bin/codesign", "-d", "--entitlements", ":-"):
            return plistlib.dumps(self.rights)
        if arguments[:3] == ("/usr/bin/codesign", "-d", "--extract-certificates"):
            Path(arguments[3] + "0").write_bytes(self.signer)
            return b""
        raise AssertionError(f"unexpected command: {arguments}")

    def verify(self) -> None:
        with patch.object(cloud, "output", side_effect=self.fake_output):
            cloud.verify(self.profile, self.app, "Production")

    def test_matching_profile_and_signer_pass(self) -> None:
        self.verify()

    def test_different_signing_certificate_fails(self) -> None:
        self.signer = b"another-team-certificate"
        with self.assertRaisesRegex(ValueError, "not authorized"):
            self.verify()

    def test_expired_profile_fails(self) -> None:
        self.profile_data["ExpirationDate"] = datetime.now(timezone.utc) - timedelta(days=1)
        with self.assertRaisesRegex(ValueError, "expired"):
            self.verify()

    def test_missing_signed_cloud_documents_fails(self) -> None:
        self.rights["com.apple.developer.icloud-services"] = ["CloudKit"]
        with self.assertRaisesRegex(ValueError, "CloudDocuments"):
            self.verify()

    def test_repository_signing_identity_consistency_passes(self) -> None:
        cloud.verify_repository_signing_identity(cloud.ROOT)

    def test_repository_signing_identity_rejects_drifted_team_and_inline_pbxproj(self) -> None:
        fixture = self.root / "repo"
        for rel in (
            "Packaging/SigningIdentity.xcconfig",
            "Packaging/LocalDevelopment.entitlements",
            "Packaging/DirectDistribution.entitlements",
            "Packaging/CloudDevelopment.entitlements",
            "Packaging/CloudDirectDistribution.entitlements",
            "ShareExtension/Development.entitlements",
            "ShareExtension/Distribution.entitlements",
            "ShortcutExtension/Development.entitlements",
            "ShortcutExtension/Distribution.entitlements",
            "ShareExtension/RepoPressShareExtension.xcodeproj/project.pbxproj",
            "ShortcutExtension/RepoPressShortcutExtension.xcodeproj/project.pbxproj",
            "Sources/PersonalSitePublisherMac/App/ExternalKnowledgeImportCoordinator.swift",
            "ShareExtension/ShareViewController.swift",
            "ShortcutExtension/AppIntents.swift",
        ):
            target = fixture / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes((cloud.ROOT / rel).read_bytes())
        cloud.verify_repository_signing_identity(fixture)

        pbx = fixture / "ShareExtension/RepoPressShareExtension.xcodeproj/project.pbxproj"
        original_pbx = pbx.read_text(encoding="utf-8")
        pbx.write_text(original_pbx + "\nDEVELOPMENT_TEAM = 3H8UVVUCP3;\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "hardcodes DEVELOPMENT_TEAM"):
            cloud.verify_repository_signing_identity(fixture)
        pbx.write_text(original_pbx, encoding="utf-8")

        ent = fixture / "Packaging/CloudDirectDistribution.entitlements"
        ent_data = plistlib.loads(ent.read_bytes())
        ent_data["com.apple.developer.team-identifier"] = "ZZZZZZZZZZ"
        ent.write_bytes(plistlib.dumps(ent_data))
        with self.assertRaisesRegex(ValueError, "team-identifier mismatches"):
            cloud.verify_repository_signing_identity(fixture)


if __name__ == "__main__":
    unittest.main()
