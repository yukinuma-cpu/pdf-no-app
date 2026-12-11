import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ocr/ocr_page.dart';

void main() {
  const ocr = MethodChannel('pdfnoapp/ocr');
  const model = MethodChannel('pdfnoapp/ocr/model');
  const codec = StandardMethodCodec();

  testWidgets('OCR waits for Download, then copies the page and full text', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var ready = false;
    var downloads = 0;
    final recognized = <int>[];
    final clipboard = <String>[];
    messenger.setMockMethodCallHandler(ocr, (call) async {
      switch (call.method) {
        case 'availability':
          return {'state': ready ? 'ready' : 'notDownloaded'};
        case 'recognize':
          final png = call.arguments as Uint8List;
          final page = png.single;
          recognized.add(page);
          return {
            'blocks': [
              {
                'text': '文$page',
                'corners': [],
                'confidence': 1.0,
                'direction': 'unknown',
              },
            ],
          };
      }
      fail('Unexpected method ${call.method}');
    });
    messenger.setMockMethodCallHandler(model, (call) async {
      if (call.method == 'listen') downloads++;
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(ocr, null);
      messenger.setMockMethodCallHandler(model, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: OcrPage(
          pageCount: 2,
          currentPage: 2,
          recognizePage: (page, adapter) =>
              adapter.recognize(Uint8List.fromList([page])),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(downloads, 0);
    expect(recognized, isEmpty);
    expect(find.text('表示中のページを認識'), findsNothing);

    await tester.tap(find.text('OCR モデルをダウンロード'));
    await tester.pump();
    expect(downloads, 1);
    ready = true;
    await messenger.handlePlatformMessage(
      model.name,
      codec.encodeSuccessEnvelope({'state': 'ready'}),
      (_) {},
    );
    await messenger.handlePlatformMessage(model.name, null, (_) {});
    await tester.pumpAndSettle();
    await tester.tap(find.text('表示中のページを認識'));
    await tester.pumpAndSettle();
    expect(recognized, [2]);
    expect(find.text('文2'), findsOneWidget);
    await tester.tap(find.text('ページをコピー'));
    await tester.pumpAndSettle();
    expect(clipboard, ['文2']);

    await tester.tap(find.text('全ページを認識'));
    await tester.pumpAndSettle();
    expect(recognized, [2, 1]);
    await tester.tap(find.text('全文をコピー'));
    await tester.pumpAndSettle();
    expect(clipboard, ['文2', '文1\n\n文2']);
  });

  testWidgets('unavailable Play services has an explanation without download', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ocr, (_) async {
      return {'state': 'unavailable', 'reason': 'noPlayServices'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ocr, null));

    await tester.pumpWidget(
      MaterialApp(
        home: OcrPage(
          pageCount: 1,
          currentPage: 1,
          recognizePage: (_, _) async =>
              fail('Cannot recognize on this device'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Google Play 開発者サービス'), findsOneWidget);
    expect(find.text('OCR モデルをダウンロード'), findsNothing);
  });
}
