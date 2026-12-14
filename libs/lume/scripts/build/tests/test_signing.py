"""macOS signing checks using disposable binaries, without starting a VM."""

import plistlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


BUILD = Path(__file__).resolve().parents[1]
VERIFY = BUILD / "verify-virtualization-signature.sh"
ENTITLEMENT = "com.apple.security.virtualization"


@unittest.skipUnless(sys.platform == "darwin", "Requires macOS codesign and plutil")
class SigningTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="lume-signing-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.binary = self.root / "lume"
        # Copy, sign, and inspect only; never modify or run the system binary.
        shutil.copyfile("/usr/bin/true", self.binary)
        self.binary.chmod(0o755)

    def sign(self, target, entitlements=None):
        args = ["codesign", "--force", "--sign", "-"]
        if entitlements is not None:
            path = self.root / "entitlements.plist"
            path.write_bytes(plistlib.dumps(entitlements))
            args += ["--entitlements", str(path)]
        subprocess.run(args + [str(target)], capture_output=True, check=True)

    def verify(self, target):
        return subprocess.run(
            ["sh", str(VERIFY), str(target)], capture_output=True, text=True
        )

    def make_app(self):
        app = self.root / "lume.app"
        executable = app / "Contents/MacOS/lume"
        executable.parent.mkdir(parents=True)
        shutil.move(self.binary, executable)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.trycua.lume.signing-test",
            "CFBundleExecutable": "lume",
            "CFBundlePackageType": "APPL",
        }))
        return app

    def test_standalone_virtualization_entitlement(self):
        self.sign(self.binary, {ENTITLEMENT: True})
        result = self.verify(self.binary)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_bundle_signing_retains_entitlement_and_detects_stripping(self):
        app = self.make_app()
        self.sign(app, {ENTITLEMENT: True})
        result = self.verify(app)
        self.assertEqual(result.returncode, 0, result.stderr)

        # Reproduce the installation bug: signature verification still passes,
        # but signing the bundle again without entitlements removes VM access.
        self.sign(app)
        subprocess.run(
            ["codesign", "--verify", "--deep", "--strict", str(app)], check=True
        )
        result = self.verify(app)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"missing the {ENTITLEMENT} entitlement", result.stderr)

    def test_entitlement_must_be_boolean_true(self):
        for value in (False, "true"):
            with self.subTest(value=value):
                self.sign(self.binary, {ENTITLEMENT: value})
                result = self.verify(self.binary)
                self.assertEqual(result.returncode, 1)
                self.assertIn(ENTITLEMENT, result.stderr)


if __name__ == "__main__":
    unittest.main()
