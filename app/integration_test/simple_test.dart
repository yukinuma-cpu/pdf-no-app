import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/src/rust/api/core_api.dart' as core;
import 'package:pdf_no_app/src/rust/frb_generated.dart';

/// P03: 実機/エミュレータ上での FFI 往復確認。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  testWidgets('core_info is callable over FFI', (tester) async {
    expect(core.coreInfo(), startsWith('pdfapp_core'));
  });

  testWidgets('large buffer transfer (8MB RGBA)', (tester) async {
    final sw = Stopwatch()..start();
    final Uint8List px = await core.renderTestPattern(
      width: 2048,
      height: 1024,
      seed: 7,
    );
    sw.stop();
    expect(px.length, 2048 * 1024 * 4);
    // ignore: avoid_print
    print('P03 transfer 8MB: ${sw.elapsedMilliseconds} ms');
  });

  testWidgets('atomic save writes file and recover is clean', (tester) async {
    final dir = await Directory.systemTemp.createTemp('p03');
    final path = '${dir.path}/a.pdf';
    await core.safeWriteFile(path: path, bytes: [1, 2, 3]);
    expect(await File(path).readAsBytes(), [1, 2, 3]);
    expect(await core.recoverInterruptedSave(path: path), 'Clean');
  });
}
