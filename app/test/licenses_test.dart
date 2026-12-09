import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/legal/licenses.dart';

void main() {
  test('splits generated bundles into one entry per package', () {
    final text =
        'alpha 1.0\nLicense: MIT\n\nbody a\n'
        '\n${'=' * 78}\n'
        'beta 2.0\nLicense: Apache-2.0\n\nbody b\n';
    final entries = splitLicenseBundle(text).toList();
    expect(entries.map((e) => e.packages.single), ['alpha 1.0', 'beta 2.0']);
    final paragraphs = entries.first.paragraphs.map((p) => p.text).join('\n');
    expect(paragraphs, contains('body a'));
  });

  test('generated asset files are declared and non-empty', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    registerAppLicenses();
    final packages = <String>{};
    await for (final entry in LicenseRegistry.licenses) {
      packages.addAll(entry.packages);
    }
    expect(packages, contains('PDFのアプリ'));
    expect(packages.any((p) => p.startsWith('rusqlite ')), isTrue);
    expect(packages.any((p) => p.startsWith('PDFium')), isTrue);
  });
}
