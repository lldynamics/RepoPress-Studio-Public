# Share Extension lifecycle regression fixture

This fixture compiles alongside the actual extension source in one temporary Swift file so it can exercise private lifecycle boundaries without expanding the production API. It does not start the Share Sheet. It covers cancelled staging, rejection cleanup, the cancellation/publication lock, and mixed note/subscription metadata preservation and filtering. The host metadata import test is separately named `SharedInboxQuickSaveMetadataTests`.

Run from the repository root on macOS. This recipe replaces only App Group lookup and the distributed notification name in the temporary copy. It never opens the real App Group. The product source remains unchanged. Use an empty synthetic root for each run.

```bash
python3 - <<'PYTEST'
from pathlib import Path
import subprocess, tempfile
with tempfile.TemporaryDirectory(prefix="share-lifecycle-", dir=".build/tmp") as directory:
    root = Path(directory).resolve()
    source = Path("ShareExtension/ShareViewController.swift").read_text()
    for receiver in ("FileManager.default", "fileManager"):
        original = receiver + ".containerURL(\n        forSecurityApplicationGroupIdentifier: appGroupIdentifier\n      )"
        assert source.count(original) == 1
        source = source.replace(original, 'ProcessInfo.processInfo.environment["SHARE_SYNTHETIC_ROOT"].map({ URL(fileURLWithPath: $0) })')
    original = 'Notification.Name("com.jinfang.repopress.intake.ready")'
    assert source.count(original) == 1
    source = source.replace(original, 'Notification.Name("com.jinfang.repopress.synthetic-fixture-only")')
    combined = root / "combined.swift"
    combined.write_text(source + "\n" + Path("Tests/Fixtures/ShareExtensionLifecycle/main.swift").read_text())
    binary = root / "fixture"
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", str(combined), "ShareExtension/ShareExtensionLocalization.swift", "-o", str(binary)], check=True)
    import os
    subprocess.run([str(binary)], env=dict(os.environ, SHARE_SYNTHETIC_ROOT=str(root)), check=True)
PYTEST
```

The preparation loop additionally transfers each loaded payload into its local cleanup scope before checking cancellation; `defer` cleans early returns and ownership transfers to the form only on successful completion. Native provider timing, Share Sheet cancellation UI, and actual App Group entitlements still require native acceptance. Already atomically delivered inbox items are not rolled back.
