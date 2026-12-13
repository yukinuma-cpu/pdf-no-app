from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZIP_DEFLATED, ZipFile

from tool.release_audit import LICENSE_ASSETS, Report, audit_archive, parse_debuggable


class ReleaseArchiveTests(unittest.TestCase):
    def test_apk_and_aab_debug_libraries_and_sizes(self):
        for name, prefix in (("app-arm64-v8a-release.apk", ""), ("app-release.aab", "base/")):
            with self.subTest(package=name), TemporaryDirectory() as temp:
                package = Path(temp) / name
                normal = prefix + "lib/arm64-v8a/libapp.so"
                debug = prefix + "lib/arm64-v8a/libVkLayer_khronos_validation.so"
                with ZipFile(package, "w", compression=ZIP_DEFLATED) as archive:
                    archive.writestr(normal, b"a" * 1000)
                    archive.writestr(debug, b"b" * 500)
                    for asset in LICENSE_ASSETS:
                        archive.writestr(prefix + "assets/flutter_assets/" + asset, b"license")
                report = Report("Android")
                audit_archive(package, report)
                self.assertEqual(report.errors, [f"{name}: debug-only library {debug}"])
                self.assertIn(f"| Archive on disk | {package.stat().st_size} |", report.lines)
                self.assertIn("| Total uncompressed entries | 1535 |", report.lines)
                with ZipFile(package) as archive:
                    compressed = archive.getinfo(normal).compress_size
                self.assertIn(f"| {normal} | 1000 | {compressed} |", report.lines)

    def test_missing_and_empty_license_assets_fail(self):
        with TemporaryDirectory() as temp:
            package = Path(temp) / "app-release.aab"
            with ZipFile(package, "w") as archive:
                for asset in LICENSE_ASSETS:
                    if asset != "assets/licenses/pdfium.txt":
                        content = b"" if asset == "assets/licenses/NOTICE.txt" else b"license"
                        archive.writestr("base/assets/flutter_assets/" + asset, content)
            report = Report("Android")
            audit_archive(package, report)
            self.assertEqual(report.errors, [
                "Missing or empty license asset: assets/licenses/NOTICE.txt",
                "Missing or empty license asset: assets/licenses/pdfium.txt",
            ])

    def test_aapt2_debuggable_output(self):
        application = "  E: application (line=4)\n"
        modern = "    A: http://schemas.android.com/apk/res/android:debuggable(0x0101000f)="
        legacy = "    A: android:debuggable(0x0101000f)="
        self.assertFalse(parse_debuggable(application))
        self.assertFalse(parse_debuggable(application + modern + 'false (Raw: "false")'))
        self.assertTrue(parse_debuggable(application + modern + "true"))
        self.assertTrue(parse_debuggable(application + legacy + "(type 0x12)0xffffffff"))
        with self.assertRaises(ValueError):
            parse_debuggable(application + modern + "@0x7f010000")
