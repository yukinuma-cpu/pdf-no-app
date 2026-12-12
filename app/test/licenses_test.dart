import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
    expect(packages.any((p) => p.startsWith('oslog ')), isTrue);
    expect(packages.any((p) => p.startsWith('PDFium')), isTrue);
    expect(packages, contains('Noto Sans JP Regular (Sans2.004)'));
  });

  testWidgets('Android ML Kit dependencies appear on the license page', (
    tester,
  ) async {
    // Flutter's own license collector uses isolates. Exercise the app's
    // collector with the real bundled assets and the standard license page.
    LicenseRegistry.reset();
    addTearDown(LicenseRegistry.reset);
    await tester.binding.setSurfaceSize(const Size(500, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() async {
      for (final file in const [
        'LICENSE.txt',
        'NOTICE.txt',
        'rust.txt',
        'pdfium.txt',
        'android_ml_kit.txt',
      ]) {
        await rootBundle.loadString('assets/licenses/$file');
      }
    });
    registerAppLicenses();
    await tester.pumpWidget(
      const MaterialApp(home: LicensePage(applicationName: 'PDFのアプリ')),
    );
    await tester.pumpAndSettle();

    for (final name in const [
      'com.google.android.gms:play-services-mlkit-document-scanner:16.0.0',
      'com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2',
    ]) {
      final entry = find.text(name);
      await tester.scrollUntilVisible(entry, 350);
      expect(entry, findsOneWidget);
    }
  });
}
