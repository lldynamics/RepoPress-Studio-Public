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
        self.rights["com.apple.security.application-groups"] = [cloud.APP_GROUP]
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

    def test_signature_requires_exact_rights(self) -> None:
        for key in ("com.apple.security.cs.allow-jit", "com.apple.security.network.server",
                    "com.apple.developer.associated-domains", "com.apple.security.get-task-allow"):
            with self.subTest(key=key):
                self.rights[key] = False
                with self.assertRaisesRegex(ValueError, "key mismatch"):
                    self.verify()
                del self.rights[key]
        self.rights["com.apple.developer.icloud-container-identifiers"] = [cloud.CONTAINER, "extra"]
        with self.assertRaisesRegex(ValueError, "value mismatch"):
            self.verify()

    def test_development_requires_boolean_debug_permission(self) -> None:
        self.rights.update({"com.apple.developer.icloud-container-environment": "Development",
                            "com.apple.developer.aps-environment": "development",
                            "com.apple.security.get-task-allow": True})
        self.profile_data["Entitlements"] = dict(self.rights)
        with patch.object(cloud, "output", side_effect=self.fake_output):
            cloud.verify(self.profile, self.app, "Development")
            self.rights["com.apple.security.get-task-allow"] = 1
            with self.assertRaisesRegex(ValueError, "value mismatch"):
                cloud.verify(self.profile, self.app, "Development")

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
            "Shared/RepoPressCoreContracts/swift/Sources/RepoPressCore/IntakeContract.swift",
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

    def test_verify_honors_custom_root_signing_identity(self) -> None:
        custom_root = self.root / "custom-repo"
        config_dir = custom_root / "Packaging"
        config_dir.mkdir(parents=True)
        (config_dir / "SigningIdentity.xcconfig").write_text(
            "\n".join(
                [
                    "DEVELOPMENT_TEAM = ABCDE12345",
                    "REPOPRESS_BUNDLE_IDENTIFIER = com.example.CustomApp",
                    "REPOPRESS_APP_GROUP_IDENTIFIER = ABCDE12345.group.com.example.CustomApp",
                    "REPOPRESS_ICLOUD_CONTAINER_IDENTIFIER = iCloud.com.example.CustomApp",
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        custom_app = self.root / "CustomApp.app"
        contents = custom_app / "Contents"
        contents.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(
            plistlib.dumps({"CFBundleIdentifier": "com.example.CustomApp"})
        )
        self.rights = {
            "com.apple.application-identifier": "ABCDE12345.com.example.CustomApp",
            "com.apple.developer.team-identifier": "ABCDE12345",
            "com.apple.developer.icloud-container-environment": "Production",
            "com.apple.developer.aps-environment": "production",
            "com.apple.developer.icloud-container-identifiers": ["iCloud.com.example.CustomApp"],
            "com.apple.developer.ubiquity-container-identifiers": ["iCloud.com.example.CustomApp"],
            "com.apple.developer.icloud-services": ["CloudKit", "CloudDocuments"],
        }
        self.rights["com.apple.security.application-groups"] = ["ABCDE12345.group.com.example.CustomApp"]
        self.profile_data["Entitlements"] = dict(self.rights)
        with patch.object(cloud, "output", side_effect=self.fake_output):
            cloud.verify(self.profile, custom_app, "Production", root=custom_root)
            with self.assertRaisesRegex(ValueError, "application-identifier"):
                cloud.verify(self.profile, custom_app, "Production", root=cloud.ROOT)


if __name__ == "__main__":
    unittest.main()
